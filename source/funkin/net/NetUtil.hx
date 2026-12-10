package funkin.net;

#if sys
import sys.net.Host;
import sys.net.UdpSocket;

/**
 * Small helpers for LAN multiplayer: clock, local address and a friendly device name.
 */
class NetUtil
{
  /**
   * A monotonic-enough clock in milliseconds. Only differences and offsets between devices are used.
   */
  public static inline function now():Float
  {
    return haxe.Timer.stamp() * 1000.0;
  }

  static var cachedLocalIP:Null<String> = null;

  /**
   * This device's address on the local network, like `192.168.1.23`.
   * Found by "connecting" a UDP socket, which only picks a route and sends nothing.
   */
  public static function getLocalIP(refresh:Bool = false):String
  {
    if (cachedLocalIP != null && !refresh) return cachedLocalIP;

    var result:String = '';
    try
    {
      var probe:UdpSocket = new UdpSocket();
      probe.connect(new Host('10.254.254.254'), 9);
      var ip:String = probe.host().host.toString();
      probe.close();
      if (ip != '0.0.0.0' && !ip.startsWith('127.')) result = ip;
    }
    catch (_:Dynamic) {}

    if (result.length == 0)
    {
      try
      {
        var ip:String = new Host(Host.localhost()).toString();
        if (!ip.startsWith('127.')) result = ip;
      }
      catch (_:Dynamic) {}
    }

    cachedLocalIP = result;
    return result;
  }

  /**
   * The first three parts of this device's address, like `192.168.1.`, to pre-fill manual IP entry.
   */
  public static function getSubnetPrefix():String
  {
    var parts:Array<String> = getLocalIP().split('.');
    if (parts.length != 4) return '';
    parts.pop();
    return parts.join('.') + '.';
  }

  static var cachedName:Null<String> = null;

  public static function getDeviceName():String
  {
    if (cachedName != null) return cachedName;

    var name:String = '';
    try
    {
      name = Host.localhost();
    }
    catch (_:Dynamic) {}

    if (name == null || name.length == 0 || name == 'localhost' || name.startsWith('127.'))
    {
      name = '${getPlatformName()} player';
    }

    // Strip the domain from names like "my-pc.local".
    if (name.indexOf('.') > 0) name = name.substr(0, name.indexOf('.'));
    if (name.length > 20) name = name.substr(0, 20);

    cachedName = name;
    return name;
  }

  public static function getPlatformName():String
  {
    #if android
    return 'Android';
    #elseif ios
    return 'iOS';
    #elseif windows
    return 'Windows';
    #elseif mac
    return 'Mac';
    #elseif linux
    return 'Linux';
    #else
    return 'Unknown';
    #end
  }
}
#end
