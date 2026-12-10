package funkin.net;

/**
 * One line of the LAN multiplayer protocol.
 * Messages are plain text with fields separated by tabs: `TYPE\tfield\tfield...`
 * Text stays readable in packet captures and costs nothing to parse at these message rates.
 */
class NetMessage
{
  public var type(default, null):String;
  public var args(default, null):Array<String>;

  /**
   * When the message arrived, in local `NetSession.now()` milliseconds.
   * Stamped on the network thread so it doesn't include frame delay.
   */
  public var receivedAt(default, null):Float;

  public function new(type:String, args:Array<String>, receivedAt:Float)
  {
    this.type = type;
    this.args = args;
    this.receivedAt = receivedAt;
  }

  public static function parse(line:String, receivedAt:Float):Null<NetMessage>
  {
    if (line == null || line.length == 0) return null;
    var parts:Array<String> = line.split('\t');
    var type:String = parts.shift() ?? '';
    if (type.length == 0) return null;
    return new NetMessage(type, parts, receivedAt);
  }

  public static function encode(type:String, args:Array<Dynamic>):String
  {
    var buf:StringBuf = new StringBuf();
    buf.add(type);
    for (arg in args)
    {
      buf.add('\t');
      buf.add(sanitize(Std.string(arg)));
    }
    return buf.toString();
  }

  static function sanitize(value:String):String
  {
    // Tabs split fields; 0x1E and 0x1F frame messages inside a LanTransport bundle.
    return value.split('\t').join(' ').split('\n').join(' ').split('\r').join(' ').split(String.fromCharCode(0x1E)).join(' ').split(String.fromCharCode(0x1F))
      .join(' ');
  }

  public inline function str(index:Int, fallback:String = ''):String
  {
    return args[index] ?? fallback;
  }

  public function float(index:Int, fallback:Float = 0.0):Float
  {
    var v:Float = Std.parseFloat(args[index] ?? '');
    return Math.isNaN(v) ? fallback : v;
  }

  public function int(index:Int, fallback:Int = 0):Int
  {
    return Std.parseInt(args[index] ?? '') ?? fallback;
  }

  public function toString():String
  {
    return '$type(${args.join(', ')})';
  }
}
