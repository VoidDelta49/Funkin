package funkin.net;

#if sys
import haxe.io.Bytes;
import sys.net.Address;
import sys.net.Host;
import sys.net.Socket;
import sys.net.UdpSocket;
import sys.thread.Deque;
import sys.thread.Mutex;
import sys.thread.Thread;

enum TransportEvent
{
  HostFound(address:String, port:Int, name:String, full:Bool, compatible:Bool, time:Float);
  Connected(address:String, name:String, platform:String);
  ConnectFailed(reason:String);
  Disconnected(reason:String);
  Message(text:String, time:Float);
  Stats(rttMs:Float, clockOffsetMs:Float);
}

private typedef PendingMessage =
{
  seq:Int,
  text:String,
  lastSent:Float
}

/**
 * Peer-to-peer UDP transport for the local network that needs no firewall setup on either side.
 *
 * Firewalls (ufw, Windows Defender, macOS) block packets nobody asked for, but let through replies to
 * packets the device sent itself. So while a game is being set up, both sides send small packets to
 * every address on their /24 subnet at the known game ports ("sweeping"). Once the host has sent to the
 * guest and the guest has sent to the host, each side's firewall sees the other's packets as replies.
 * Broadcasts are sent too, for networks where they get through.
 *
 * On top of plain UDP there is a small reliable, ordered channel (sequence numbers, cumulative acks,
 * retransmits after about 1.5x the round trip), plus unreliable messages for things where only the
 * newest value matters. Every reliable packet also carries the messages the other side hasn't acknowledged
 * yet, so on a lossy Wi-Fi link a dropped packet is usually covered by the very next one instead of
 * waiting for a retransmit.
 *
 * One background thread receives packets, acks, retransmits and pings, so the connection stays alive
 * while the game is busy loading. Sends from the game go out immediately on the calling thread.
 */
class LanTransport
{
  public static final PORTS:Array<Int> = [45821, 45823, 45825];

  static inline final MAGIC:String = 'FNF';
  static inline final BROADCAST_INTERVAL_MS:Float = 1500;
  static inline final SWEEP_PACKETS_PER_SEC:Float = 120;
  static inline final JOIN_RETRY_MS:Float = 200;
  static inline final JOIN_TIMEOUT_MS:Float = 8000;
  static inline final PING_INTERVAL_MS:Float = 200;
  static inline final PING_BURST_INTERVAL_MS:Float = 60;
  static inline final PING_BURST_COUNT:Int = 12;
  static inline final TIMEOUT_MS:Float = 6000;
  static inline final MAX_CLOCK_SAMPLES:Int = 24;
  static inline final RECEIVE_TIMEOUT_SEC:Float = 0.01;

  /**
   * Biggest reliable bundle, kept well under a Wi-Fi frame so it never gets split into IP fragments.
   */
  static inline final MAX_BUNDLE_CHARS:Int = 1100;

  /**
   * Separate messages inside a reliable bundle, and a message's sequence number from its text.
   * `NetMessage` strips both from message fields.
   */
  static final RECORD_SEPARATOR:String = String.fromCharCode(0x1E);

  static final UNIT_SEPARATOR:String = String.fromCharCode(0x1F);

  public var events(default, null):Deque<TransportEvent> = new Deque<TransportEvent>();
  public var boundPort(default, null):Int = 0;

  var version:Int;
  var localName:String;
  var localPlatform:String;

  var socket:Null<UdpSocket> = null;

  /**
   * Holds the port on desktop Linux/Mac/mobile, where the socket library lets several sockets share a UDP port.
   * Bound to loopback only, so it never triggers a firewall prompt.
   */
  var portLock:Null<Socket> = null;
  var lock:Mutex = new Mutex();

  // Everything below is shared between threads and only touched while holding `lock`.
  var hosting:Bool = false;
  var browsing:Bool = false;
  var joining:Bool = false;
  var joinTargets:Array<Address> = [];
  var joinStartedAt:Float = 0;
  var nextJoinAt:Float = 0;
  var joinAddressText:String = '';

  var peer:Null<Address> = null;
  var sendSeq:Int = 0;
  var unacked:Array<PendingMessage> = [];
  var receiveNext:Int = 1;
  var receiveBuffer:Map<Int, String> = [];
  var lastHeardAt:Float = 0;
  var nextPingAt:Float = 0;
  var pingsSent:Int = 0;
  var smoothedRtt:Float = 0;
  var clockSamples:Array<{rtt:Float, offset:Float}> = [];

  var nextBroadcastAt:Float = 0;
  var sweepIndex:Int = 0;
  var sweepBudget:Float = 0;
  var lastTickAt:Float = 0;
  var sweepTargets:Array<Address> = [];
  var broadcastTargets:Array<Address> = [];
  var localIP:String = '';

  public function new(version:Int, localName:String, localPlatform:String)
  {
    this.version = version;
    this.localName = clean(localName);
    this.localPlatform = clean(localPlatform);
  }

  /**
   * Open the socket and start the network thread. Safe to call again. Returns an error, or null.
   */
  public function open():Null<String>
  {
    if (socket != null) return null;

    for (port in PORTS)
    {
      #if !windows
      var lockSocket:Socket = new Socket();
      try
      {
        lockSocket.bind(new Host('127.0.0.1'), port);
        lockSocket.listen(1);
      }
      catch (_:Dynamic)
      {
        // Another copy of the game has this port.
        try
          lockSocket.close()
        catch (_:Dynamic) {}
        continue;
      }
      #end

      var s:UdpSocket = new UdpSocket();
      try
      {
        s.bind(new Host('0.0.0.0'), port);
        s.setBroadcast(true);
        // Never block: a full send buffer just drops a sweep packet, it doesn't stall the connection.
        s.setBlocking(false);
        socket = s;
        boundPort = port;
        #if !windows
        portLock = lockSocket;
        #end
        break;
      }
      catch (e:Dynamic)
      {
        try
          s.close()
        catch (_:Dynamic) {}
        #if !windows
        try
          lockSocket.close()
        catch (_:Dynamic) {}
        #end
      }
    }

    if (socket == null) return 'Couldn\'t open a network port. Close other copies of the game and try again.';

    trace('[LAN] Listening on UDP port $boundPort');
    Thread.create(networkLoop);
    return null;
  }

  // ---------------------------------------------------------------------------
  // Game thread API
  // ---------------------------------------------------------------------------

  public function startHosting():Void
  {
    lock.acquire();
    stopEverythingLocked(null);
    hosting = true;
    refreshTargetsLocked();
    nextBroadcastAt = 0;
    lock.release();
  }

  public function setBrowsing(value:Bool):Void
  {
    lock.acquire();
    if (value && !browsing) refreshTargetsLocked();
    browsing = value;
    nextBroadcastAt = 0;
    lock.release();
  }

  /**
   * Try to join the game at `address`. If `port` is null, every game port is tried.
   */
  public function join(address:String, ?port:Int):Null<String>
  {
    var target:Null<Host> = null;
    try
    {
      target = new Host(address);
    }
    catch (_:Dynamic) {}
    if (target == null || target.ip == 0) return 'That address doesn\'t look right.';

    lock.acquire();
    stopEverythingLocked(null);
    joining = true;
    joinAddressText = address;
    joinTargets = [];
    for (p in (port != null ? [port] : PORTS))
    {
      joinTargets.push(makeAddress(target.ip, p));
    }
    joinStartedAt = NetUtil.now();
    nextJoinAt = 0;
    refreshTargetsLocked();
    nextBroadcastAt = 0;
    lock.release();
    return null;
  }

  /**
   * Stop hosting, browsing and joining, and say goodbye to the other player.
   */
  public function stopAll():Void
  {
    lock.acquire();
    stopEverythingLocked('The other player left.');
    lock.release();
  }

  /**
   * Send a message that must arrive, in order. Returns false if nobody is connected.
   */
  public function sendReliable(text:String):Bool
  {
    lock.acquire();
    var target:Null<Address> = peer;
    if (target == null)
    {
      lock.release();
      return false;
    }

    sendSeq++;
    unacked.push({seq: sendSeq, text: text, lastSent: 0});
    sendBundleLocked(target, NetUtil.now());
    lock.release();
    return true;
  }

  /**
   * Send a message where only the newest one matters. It may be lost or arrive out of order.
   */
  public function sendUnreliable(text:String):Bool
  {
    lock.acquire();
    var target:Null<Address> = peer;
    if (target != null) sendTextLocked('U\t$text', target);
    lock.release();
    return target != null;
  }

  // ---------------------------------------------------------------------------
  // Network thread
  // ---------------------------------------------------------------------------

  function networkLoop():Void
  {
    var buffer:Bytes = Bytes.alloc(4096);
    var from:Address = new Address();
    var s:UdpSocket = socket;

    var waitList:Array<Socket> = [s];

    while (true)
    {
      try
      {
        Socket.select(waitList, null, null, RECEIVE_TIMEOUT_SEC);
      }
      catch (_:Dynamic)
      {
        Sys.sleep(RECEIVE_TIMEOUT_SEC);
      }

      lock.acquire();
      try
      {
        // Drain everything that arrived.
        for (_ in 0...128)
        {
          var length:Int = -1;
          try
          {
            length = s.readFrom(buffer, 0, buffer.length, from);
          }
          catch (_:Dynamic)
          {
            // Nothing left, or an ICMP error from a sweep (Windows reports those here).
            length = -1;
          }
          if (length <= 0) break;
          handlePacketLocked(buffer.getString(0, length), from.clone(), NetUtil.now());
        }

        tickLocked(NetUtil.now());
      }
      catch (e:Dynamic)
      {
        trace('[LAN] Network error: $e');
      }
      lock.release();
    }
  }

  function handlePacketLocked(text:String, from:Address, nowMs:Float):Void
  {
    var parts:Array<String> = text.split('\t');
    if (parts.length < 3 || parts[0] != MAGIC) return;
    var theirVersion:Int = Std.parseInt(parts[1]) ?? -1;
    var kind:String = parts[2];

    switch (kind)
    {
      case 'FIND':
        if (hosting && peer == null) sendTextLocked('HERE\t$localName\t0', from);

      case 'HERE':
        if (browsing && parts.length >= 5)
        {
          events.add(HostFound(addressText(from), from.port, parts[3], parts[4] == '1', theirVersion == version, nowMs));
        }

      case 'JOIN':
        if (!hosting) return;
        if (theirVersion != version)
        {
          sendTextLocked('REJECT\tThe host is running a different version of the game. Update both to the same version.', from);
          return;
        }
        if (peer != null && !isPeer(from))
        {
          sendTextLocked('REJECT\tThat game is already full.', from);
          return;
        }
        if (peer == null)
        {
          setPeerLocked(from, nowMs);
          events.add(Connected(addressText(from), clean(parts[3] ?? 'Player'), clean(parts[4] ?? '')));
        }
        // Answer every JOIN, in case an earlier WELCOME was lost.
        sendTextLocked('WELCOME\t$localName\t$localPlatform', from);

      case 'WELCOME':
        if (!joining || !isJoinTarget(from)) return;
        joining = false;
        setPeerLocked(from, nowMs);
        events.add(Connected(addressText(from), clean(parts[3] ?? 'Host'), clean(parts[4] ?? '')));

      case 'REJECT':
        if (!joining || !isJoinTarget(from)) return;
        joining = false;
        events.add(ConnectFailed(parts[3] ?? 'The host refused the connection.'));

      case 'R':
        // R, their ack, then a bundle of `seq<US>text` entries separated by <RS>.
        if (!isPeer(from) || parts.length < 5) return;
        lastHeardAt = nowMs;
        handleAckLocked(Std.parseInt(parts[3]) ?? 0);

        for (entry in parts.slice(4).join('\t').split(RECORD_SEPARATOR))
        {
          var split:Int = entry.indexOf(UNIT_SEPARATOR);
          if (split <= 0) continue;
          var seq:Int = Std.parseInt(entry.substr(0, split)) ?? 0;
          if (seq == receiveNext)
          {
            events.add(Message(entry.substr(split + 1), nowMs));
            receiveNext++;
            while (receiveBuffer.exists(receiveNext))
            {
              events.add(Message(receiveBuffer.get(receiveNext), nowMs));
              receiveBuffer.remove(receiveNext);
              receiveNext++;
            }
          }
          else if (seq > receiveNext)
          {
            receiveBuffer.set(seq, entry.substr(split + 1));
          }
        }
        // Acknowledge right away, including duplicates (our earlier ack may have been lost).
        sendTextLocked('A\t${receiveNext - 1}', from);

      case 'A':
        if (!isPeer(from)) return;
        lastHeardAt = nowMs;
        handleAckLocked(Std.parseInt(parts[3]) ?? 0);

      case 'U':
        if (!isPeer(from) || parts.length < 4) return;
        lastHeardAt = nowMs;
        switch (parts[3])
        {
          case 'PING':
            // Answer on this thread so the round trip doesn't include the game's frame time.
            sendTextLocked('U\tPONG\t${parts[4]}\t$nowMs\t${NetUtil.now()}', from);
          case 'PONG':
            handlePongLocked(parts, nowMs);
          default:
            deliver(parts, 3, nowMs);
        }

      case 'BYE':
        if (!isPeer(from)) return;
        dropPeerLocked(parts[3] ?? 'The other player left.', false);

      default:
    }
  }

  function tickLocked(nowMs:Float):Void
  {
    if (peer != null)
    {
      if (nowMs - lastHeardAt > TIMEOUT_MS)
      {
        dropPeerLocked('The other player stopped responding.', false);
        return;
      }

      var rto:Float = Math.min(400, Math.max(20, smoothedRtt * 1.5 + 10));
      if (unacked.length > 0 && nowMs - unacked[0].lastSent >= rto) sendBundleLocked(peer, nowMs);

      if (nowMs >= nextPingAt)
      {
        pingsSent++;
        nextPingAt = nowMs + (pingsSent < PING_BURST_COUNT ? PING_BURST_INTERVAL_MS : PING_INTERVAL_MS);
        sendTextLocked('U\tPING\t$nowMs', peer);
      }
    }

    var elapsed:Float = lastTickAt > 0 ? Math.min(nowMs - lastTickAt, 100) : 0;
    lastTickAt = nowMs;

    var sweeping:Bool = (hosting && peer == null) || browsing || joining;
    if (sweeping)
    {
      var packet:Bytes = hosting ? makePacket('HERE\t$localName\t0') : makePacket('FIND');

      if (nowMs >= nextBroadcastAt)
      {
        nextBroadcastAt = nowMs + BROADCAST_INTERVAL_MS;
        for (target in broadcastTargets)
          sendBytesLocked(packet, target);
      }

      // Spread the sweep out: packets to addresses nobody uses wait for address resolution and fill the send buffer.
      sweepBudget = Math.min(sweepBudget + elapsed / 1000 * SWEEP_PACKETS_PER_SEC, 16);
      while (sweepBudget >= 1 && sweepTargets.length > 0)
      {
        sweepBudget -= 1;
        sweepIndex = (sweepIndex + 1) % sweepTargets.length;
        sendBytesLocked(packet, sweepTargets[sweepIndex]);
      }
    }

    if (joining)
    {
      if (nowMs - joinStartedAt > JOIN_TIMEOUT_MS)
      {
        joining = false;
        events.add(ConnectFailed('No game answered at $joinAddressText. Make sure the host picked "Host a game" and is on the same Wi-Fi.'));
      }
      else if (nowMs >= nextJoinAt)
      {
        nextJoinAt = nowMs + JOIN_RETRY_MS;
        var packet:Bytes = makePacket('JOIN\t$localName\t$localPlatform');
        for (target in joinTargets)
          sendBytesLocked(packet, target);
      }
    }
  }

  function handleAckLocked(ack:Int):Void
  {
    if (unacked.length == 0) return;
    while (unacked.length > 0 && unacked[0].seq <= ack)
      unacked.shift();
  }

  /**
   * Send every unacknowledged message, oldest first, in one packet (as many as fit).
   */
  function sendBundleLocked(target:Address, nowMs:Float):Void
  {
    if (unacked.length == 0) return;

    var buf:StringBuf = new StringBuf();
    buf.add('$MAGIC\t$version\tR\t${receiveNext - 1}\t');
    var size:Int = 0;
    var first:Bool = true;
    for (pending in unacked)
    {
      var entry:String = '${pending.seq}$UNIT_SEPARATOR${pending.text}';
      if (!first && size + entry.length > MAX_BUNDLE_CHARS) break;
      if (!first) buf.add(RECORD_SEPARATOR);
      buf.add(entry);
      size += entry.length + 1;
      first = false;
      pending.lastSent = nowMs;
    }
    sendBytesLocked(Bytes.ofString(buf.toString()), target);
  }

  /**
   * Four-timestamp clock sync, as in NTP. The sample with the lowest round trip is the most trustworthy.
   */
  function handlePongLocked(parts:Array<String>, receivedAt:Float):Void
  {
    if (parts.length < 7) return;
    var sentAt:Float = Std.parseFloat(parts[4]);
    var remoteReceivedAt:Float = Std.parseFloat(parts[5]);
    var remoteSentAt:Float = Std.parseFloat(parts[6]);
    if (Math.isNaN(sentAt) || Math.isNaN(remoteReceivedAt) || Math.isNaN(remoteSentAt)) return;

    var rtt:Float = Math.max(0, (receivedAt - sentAt) - (remoteSentAt - remoteReceivedAt));
    var offset:Float = ((remoteReceivedAt - sentAt) + (remoteSentAt - receivedAt)) / 2;

    smoothedRtt = smoothedRtt <= 0 ? rtt : smoothedRtt * 0.85 + rtt * 0.15;

    clockSamples.push({rtt: rtt, offset: offset});
    if (clockSamples.length > MAX_CLOCK_SAMPLES) clockSamples.shift();
    var best = clockSamples[0];
    for (sample in clockSamples)
      if (sample.rtt < best.rtt) best = sample;

    events.add(Stats(smoothedRtt, best.offset));
  }

  function deliver(parts:Array<String>, from:Int, nowMs:Float):Void
  {
    events.add(Message(parts.slice(from).join('\t'), nowMs));
  }

  function setPeerLocked(address:Address, nowMs:Float):Void
  {
    peer = address;
    sendSeq = 0;
    unacked = [];
    receiveNext = 1;
    receiveBuffer = [];
    lastHeardAt = nowMs;
    nextPingAt = 0;
    pingsSent = 0;
    smoothedRtt = 0;
    clockSamples = [];
  }

  function dropPeerLocked(reason:String, notify:Bool):Void
  {
    var target:Null<Address> = peer;
    if (target == null) return;

    if (notify)
    {
      // Said a few times, since it's not worth waiting for an ack on the way out.
      var bye:Bytes = makePacket('BYE\t$reason');
      for (_ in 0...3)
        sendBytesLocked(bye, target);
    }

    peer = null;
    unacked = [];
    receiveBuffer = [];
    nextBroadcastAt = 0;
    if (!notify) events.add(Disconnected(reason));
  }

  function stopEverythingLocked(byeReason:Null<String>):Void
  {
    if (peer != null) dropPeerLocked(byeReason ?? 'The other player left.', true);
    hosting = false;
    browsing = false;
    joining = false;
    joinTargets = [];
  }

  /**
   * Work out who to sweep: every address on this /24 subnet, on every game port, plus broadcasts.
   */
  function refreshTargetsLocked():Void
  {
    var ip:String = NetUtil.getLocalIP(true);
    if (ip == localIP && sweepTargets.length > 0) return;
    localIP = ip;

    sweepTargets = [];
    broadcastTargets = [];
    for (port in PORTS)
      broadcastTargets.push(makeAddress(0xFFFFFFFF, port));

    var parts:Array<String> = ip.split('.');
    if (parts.length != 4) return;
    var prefix:String = '${parts[0]}.${parts[1]}.${parts[2]}.';

    try
    {
      var subnetBroadcast:Int = new Host(prefix + '255').ip;
      for (port in PORTS)
        broadcastTargets.push(makeAddress(subnetBroadcast, port));

      for (i in 1...255)
      {
        var hostIp:Int = new Host(prefix + i).ip;
        if ((prefix + i) == ip)
        {
          // Other copies of the game on this device may be on any of the ports.
          for (port in PORTS)
            if (port != boundPort) sweepTargets.push(makeAddress(hostIp, port));
        }
        else
        {
          sweepTargets.push(makeAddress(hostIp, PORTS[0]));
        }
      }
    }
    catch (e:Dynamic)
    {
      trace('[LAN] Could not build sweep list: $e');
    }
  }

  function isPeer(address:Address):Bool
  {
    var p:Null<Address> = peer;
    return p != null && p.host == address.host && p.port == address.port;
  }

  function isJoinTarget(address:Address):Bool
  {
    for (target in joinTargets)
      if (target.host == address.host) return true;
    return false;
  }

  inline function makePacket(body:String):Bytes
  {
    return Bytes.ofString('$MAGIC\t$version\t$body');
  }

  function sendTextLocked(body:String, target:Address):Void
  {
    sendBytesLocked(makePacket(body), target);
  }

  function sendBytesLocked(packet:Bytes, target:Address):Void
  {
    var s:Null<UdpSocket> = socket;
    if (s == null) return;
    try
    {
      s.sendTo(packet, 0, packet.length, target);
    }
    catch (_:Dynamic) {}
  }

  static function makeAddress(host:Int, port:Int):Address
  {
    var address:Address = new Address();
    address.host = host;
    address.port = port;
    return address;
  }

  static function addressText(address:Address):String
  {
    return address.getHost().toString();
  }

  static function clean(text:String):String
  {
    return text.split('\t').join(' ').split('\n').join(' ').split(RECORD_SEPARATOR).join(' ').split(UNIT_SEPARATOR).join(' ');
  }
}
#end
