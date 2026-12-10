package funkin.net;

#if sys
import flixel.util.FlxSignal;
import flixel.util.FlxSignal.FlxTypedSignal;
import funkin.net.LanDiscovery.FoundHost;
import funkin.net.LanDiscovery.LowLatencyWifi;
import funkin.net.LanDiscovery.MulticastLock;
import funkin.net.LanTransport.TransportEvent;

enum abstract NetRole(Int)
{
  var NoRole = 0;
  var HostRole = 1;
  var GuestRole = 2;
}

/**
 * A two-player session on the local network, as the rest of the game sees it.
 *
 * - The host advertises a game; the guest finds it (or types its IP) and joins.
 * - All networking happens in `LanTransport`, on a background thread, with no firewall setup needed.
 * - Messages reach the game on the main thread at the start of each frame through `onMessage`.
 *
 * The guest keeps an estimate of the host's clock (NTP style) so both players can schedule
 * things like the song start for the same instant (`sharedNow()`).
 */
class NetSession
{
  public static inline final PROTOCOL_VERSION:Int = 4;

  public static var instance(get, never):NetSession;
  static var _instance:Null<NetSession> = null;

  static function get_instance():NetSession
  {
    if (_instance == null) _instance = new NetSession();
    return _instance;
  }

  public var role(default, null):NetRole = NoRole;
  public var isHost(get, never):Bool;
  public var isGuest(get, never):Bool;

  /**
   * True while connected to the other player.
   */
  public var connected(default, null):Bool = false;

  /**
   * True while a guest is trying to reach a host.
   */
  public var connecting(default, null):Bool = false;

  public var remoteName(default, null):String = '';
  public var remoteAddress(default, null):String = '';
  public var remotePlatform(default, null):String = '';

  /**
   * Round trip time to the other player, smoothed.
   */
  public var pingMs(default, null):Float = 0;

  /**
   * Games found on the network while browsing.
   */
  public var foundHosts(default, null):Array<FoundHost> = [];

  public final onMessage:FlxTypedSignal<NetMessage->Void> = new FlxTypedSignal<NetMessage->Void>();
  public final onConnected:FlxSignal = new FlxSignal();
  public final onDisconnected:FlxTypedSignal<String->Void> = new FlxTypedSignal<String->Void>();
  public final onConnectFailed:FlxTypedSignal<String->Void> = new FlxTypedSignal<String->Void>();

  var transport:LanTransport;
  var browsing:Bool = false;
  var clockOffset:Float = 0;

  function new()
  {
    transport = new LanTransport(PROTOCOL_VERSION, NetUtil.getDeviceName(), NetUtil.getPlatformName());
    FlxG.signals.preUpdate.add(update);
    lime.app.Application.current?.onExit.add(_ -> leave());
    MultiplayerFlow.init(this);
  }

  inline function get_isHost():Bool
    return role == HostRole;

  inline function get_isGuest():Bool
    return role == GuestRole;

  public static inline function now():Float
  {
    return NetUtil.now();
  }

  /**
   * The clock both players agree on (the host's clock), in milliseconds.
   */
  public function sharedNow():Float
  {
    return toSharedTime(now());
  }

  public function toSharedTime(localMs:Float):Float
  {
    return isGuest ? localMs + clockOffset : localMs;
  }

  public function toLocalTime(sharedMs:Float):Float
  {
    return isGuest ? sharedMs - clockOffset : sharedMs;
  }

  /**
   * This device's port, for showing alongside its IP.
   */
  public var localPort(get, never):Int;

  function get_localPort():Int
    return transport.boundPort;

  // ---------------------------------------------------------------------------
  // Hosting, browsing and joining
  // ---------------------------------------------------------------------------

  /**
   * Start hosting a game. Returns an error message, or null on success.
   */
  public function host():Null<String>
  {
    leave();
    var error:Null<String> = transport.open();
    if (error != null) return error;

    transport.startHosting();
    role = HostRole;
    updateMulticastLock();
    trace('[LAN] Hosting as ${NetUtil.getDeviceName()} on ${NetUtil.getLocalIP()}:${transport.boundPort}');
    return null;
  }

  /**
   * Look for games on the network. Results collect in `foundHosts`.
   */
  public function setBrowsing(value:Bool):Void
  {
    if (value == browsing) return;
    if (value)
    {
      var error:Null<String> = transport.open();
      if (error != null)
      {
        onConnectFailed.dispatch(error);
        return;
      }
      foundHosts = [];
    }
    browsing = value;
    transport.setBrowsing(value);
    updateMulticastLock();
  }

  /**
   * Connect to a host. `onConnected` or `onConnectFailed` fires when it's decided.
   * @param port A specific port, or null to try every game port.
   */
  public function join(address:String, ?port:Int):Void
  {
    leave();

    var error:Null<String> = transport.open() ?? transport.join(address, port);
    if (error != null)
    {
      onConnectFailed.dispatch(error);
      return;
    }

    role = GuestRole;
    connecting = true;
    remoteAddress = address;
    updateMulticastLock();
  }

  /**
   * Leave the session entirely: drop the other player and stop hosting or searching.
   */
  public function leave():Void
  {
    transport.stopAll();
    browsing = false;
    connected = false;
    connecting = false;
    role = NoRole;
    pingMs = 0;
    clockOffset = 0;
    updateMulticastLock();
  }

  /**
   * Send a message to the other player. It arrives, in order.
   * Returns false if there is nobody to send to.
   */
  public function send(type:String, ?args:Array<Dynamic>):Bool
  {
    if (!connected) return false;
    return transport.sendReliable(NetMessage.encode(type, args ?? []));
  }

  /**
   * Send a message where only the newest one matters, like a score update.
   */
  public function sendLatest(type:String, ?args:Array<Dynamic>):Bool
  {
    if (!connected) return false;
    return transport.sendUnreliable(NetMessage.encode(type, args ?? []));
  }

  // ---------------------------------------------------------------------------
  // Main thread
  // ---------------------------------------------------------------------------

  function update():Void
  {
    var event:Null<TransportEvent> = transport.events.pop(false);
    while (event != null)
    {
      handleEvent(event);
      event = transport.events.pop(false);
    }
  }

  function handleEvent(event:TransportEvent):Void
  {
    switch (event)
    {
      case HostFound(address, port, name, full, compatible, time):
        if (!browsing) return;
        var existing:Null<FoundHost> = null;
        for (h in foundHosts)
          if (h.address == address && h.port == port) existing = h;
        if (existing == null)
        {
          foundHosts.push({
            address: address,
            port: port,
            name: name,
            busy: full,
            compatible: compatible,
            lastSeen: time
          });
        }
        else
        {
          existing.name = name;
          existing.busy = full;
          existing.compatible = compatible;
          existing.lastSeen = time;
        }

      case Connected(address, name, platform):
        remoteAddress = address;
        remoteName = name.length > 0 ? name : 'Player';
        remotePlatform = platform;
        connected = true;
        connecting = false;
        pingMs = 0;
        clockOffset = 0;
        updateMulticastLock();
        trace('[LAN] Connected to $remoteName ($remotePlatform) at $remoteAddress');
        onConnected.dispatch();

      case ConnectFailed(reason):
        if (!connecting) return;
        connecting = false;
        role = NoRole;
        updateMulticastLock();
        trace('[LAN] Connect failed: $reason');
        onConnectFailed.dispatch(reason);

      case Disconnected(reason):
        if (!connected) return;
        connected = false;
        // The host keeps hosting so someone can join again.
        if (isGuest) role = NoRole;
        updateMulticastLock();
        trace('[LAN] Disconnected: $reason');
        onDisconnected.dispatch(reason);

      case Message(text, time):
        var message:Null<NetMessage> = NetMessage.parse(text, time);
        if (message != null && connected) onMessage.dispatch(message);

      case Stats(rtt, offset):
        pingMs = rtt;
        clockOffset = offset;
    }
  }

  function updateMulticastLock():Void
  {
    MulticastLock.set(browsing || connecting || (isHost && !connected));
    LowLatencyWifi.set(connected);
  }
}
#end
