package funkin.net;

#if sys
typedef FoundHost =
{
  address:String,
  port:Int,
  name:String,
  busy:Bool,
  compatible:Bool,
  lastSeen:Float
}

/**
 * Lists games on the local network. The searching itself happens in `LanTransport`.
 */
class LanDiscovery
{
  /**
   * Hosts heard from in the last few seconds, kept up to date by `update()`.
   */
  public var hosts(default, null):Array<FoundHost> = [];

  var running:Bool = false;

  public function new() {}

  public function start():Void
  {
    if (running) return;
    running = true;
    hosts = [];
    NetSession.instance.setBrowsing(true);
  }

  public function stop():Void
  {
    if (!running) return;
    running = false;
    NetSession.instance.setBrowsing(false);
  }

  /**
   * Call once per frame while searching. Hosts that stopped answering for 5 seconds are dropped.
   */
  public function update():Void
  {
    if (!running) return;
    var nowMs:Float = NetUtil.now();
    hosts = NetSession.instance.foundHosts.filter(h -> nowMs - h.lastSeen < 5000);
  }
}

/**
 * Some Android phones drop broadcast packets to save battery unless the app holds a multicast lock.
 */
class MulticastLock
{
  static var held:Bool = false;

  public static function set(active:Bool):Void
  {
    if (active == held) return;
    held = active;
    #if android
    if (active) funkin.external.android.LanNetworkUtil.acquireMulticastLock();
    else
      funkin.external.android.LanNetworkUtil.releaseMulticastLock();
    #end
  }
}
/**
 * Keeps a phone's Wi-Fi out of power-save mode while connected, so packets aren't held back between wake-ups.
 */
class LowLatencyWifi
{
  static var held:Bool = false;

  public static function set(active:Bool):Void
  {
    if (active == held) return;
    held = active;
    #if android
    if (active) funkin.external.android.LanNetworkUtil.acquireLowLatencyLock();
    else
      funkin.external.android.LanNetworkUtil.releaseLowLatencyLock();
    #end
  }
}
#end
