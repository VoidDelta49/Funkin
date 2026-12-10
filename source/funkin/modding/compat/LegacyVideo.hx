package funkin.modding.compat;

#if hxvlc
import flixel.FlxSprite;
import flixel.graphics.FlxGraphic;
import flixel.util.FlxColor;
import funkin.play.PlayState;
import hxvlc.flixel.FlxInternalVideo;
import lime.app.Event;
import openfl.display.BitmapData;

/**
 * Video classes for mods written against older video libraries.
 *
 * Old mods use two APIs that no longer exist as-is:
 * - **hxvlc 2.0 - 2.2** (game 0.6.x - 0.8.x): `new FlxVideoSprite(x, y)` and `new FlxVideo(smoothing)`.
 *   hxvlc 2.3 added an `instance` parameter in front, so those calls now pass `x` as the instance.
 *   Compiled Haxe skips the optional argument by type, but scripts can't, so they break.
 * - **hxCodec** (game 0.3.x - 0.5.x): `hxcodec.flixel.FlxVideoSprite`, with `play(path, loop)`,
 *   `bitmap.onTextureSetup` and friends.
 *
 * `PolymodHandler.buildLegacyImportAliases()` points the old import paths at these classes.
 */
class LegacyVideo
{
  static inline final LOOP_OPTION:String = ':input-repeat=65535';

  /**
   * Load and start a video the way hxCodec's `play(location, shouldLoop)` did.
   * @return `0` on success and `-1` on failure, matching hxCodec.
   */
  public static function playLegacy(video:Null<FlxInternalVideo>, location:String, shouldLoop:Bool):Int
  {
    if (video == null || location == null) return -1;
    var options:Array<String> = shouldLoop ? [LOOP_OPTION] : [];
    return (video.load(location, options) && video.play()) ? 0 : -1;
  }

  /**
   * hxvlc 2.3 constructors take `(?instance, ...)`; older ones started with a number or a Bool.
   * Returns the instance argument if the first value really is one.
   */
  public static function pickInstance(first:Dynamic):Null<hxvlc.impl.Instance>
  {
    if (first == null || Std.isOfType(first, Float) || Std.isOfType(first, Int) || Std.isOfType(first, Bool)) return null;
    return cast first;
  }

  /**
   * Keep a video's playback rate in sync with the song's, like `FunkinVideoSprite` does.
   */
  public static function matchSongRate(video:Null<FlxInternalVideo>):Void
  {
    if (video == null) return;
    video.onOpening.add(function():Void
    {
      if (PlayState.instance != null) video.rate = PlayState.instance.playbackRate;
    });
  }
}

/**
 * `hxvlc.flixel.FlxVideoSprite` for mods written against hxvlc 2.0 - 2.2, accepting both
 * `new FlxVideoSprite(x, y)` (old) and `new FlxVideoSprite(instance, x, y)` (current).
 */
class LegacyFlxVideoSprite extends hxvlc.flixel.FlxVideoSprite
{
  public function new(?a:Dynamic, ?b:Dynamic, ?c:Dynamic)
  {
    var current:Bool = LegacyVideo.pickInstance(a) != null;
    super(LegacyVideo.pickInstance(a), toFloat(current ? b : a), toFloat(current ? c : b));
    LegacyVideo.matchSongRate(bitmap);
  }

  static function toFloat(value:Dynamic):Float
  {
    return (value == null || !(Std.isOfType(value, Float) || Std.isOfType(value, Int))) ? 0 : value;
  }

  /**
   * hxvlc 2.0 kept the volume multiplier on the sprite; it lives on `bitmap` now.
   */
  public var volumeAdjust(get, set):Float;

  function get_volumeAdjust():Float
    return bitmap?.volumeAdjust ?? 1.0;

  function set_volumeAdjust(value:Float):Float
  {
    if (bitmap != null) bitmap.volumeAdjust = value;
    return value;
  }
}

/**
 * `hxvlc.flixel.FlxVideo` for mods written against hxvlc 2.0 - 2.2, accepting both
 * `new FlxVideo(smoothing)` (old) and `new FlxVideo(instance, smoothing)` (current).
 */
class LegacyFlxVideo extends hxvlc.flixel.FlxVideo
{
  public function new(?a:Dynamic, ?b:Dynamic)
  {
    var current:Bool = LegacyVideo.pickInstance(a) != null;
    var smoothing:Dynamic = current ? b : a;
    super(LegacyVideo.pickInstance(a), Std.isOfType(smoothing, Bool) ? smoothing : true);
    LegacyVideo.matchSongRate(this);
  }
}

/**
 * The `bitmap` of a hxCodec-style video sprite: an hxvlc video with hxCodec's event names added.
 */
class LegacyHxCodecVideoBitmap extends FlxInternalVideo
{
  /**
   * hxCodec's name for `onFormatSetup` (fires once the video texture exists).
   */
  public var onTextureSetup(get, never):Event<Void->Void>;

  function get_onTextureSetup():Event<Void->Void>
    return onFormatSetup;

  /**
   * hxCodec's `videoWidth` / `videoHeight`.
   */
  public var videoWidth(get, never):Int;

  function get_videoWidth():Int
    return bitmapData?.width ?? 0;

  public var videoHeight(get, never):Int;

  function get_videoHeight():Int
    return bitmapData?.height ?? 0;
}

/**
 * `hxcodec.flixel.FlxVideoSprite` (game 0.3.x - 0.5.x), rebuilt on hxvlc.
 */
class LegacyHxCodecVideoSprite extends FlxSprite
{
  public var bitmap(default, null):Null<LegacyHxCodecVideoBitmap>;

  /**
   * Kept for compatibility; hxvlc already pauses videos when the window loses focus.
   */
  public var autoPause:Bool = FlxG.autoPause;

  public function new(x:Float = 0, y:Float = 0)
  {
    super(x, y);

    makeGraphic(1, 1, FlxColor.TRANSPARENT);

    bitmap = new LegacyHxCodecVideoBitmap(null, antialiasing);
    bitmap.onFormatSetup.add(function():Void
    {
      final videoBitmapData:Null<BitmapData> = bitmap?.bitmapData;
      if (videoBitmapData != null) loadGraphic(FlxGraphic.fromBitmapData(videoBitmapData, false, null, false));
    });
    bitmap.visible = false;
    LegacyVideo.matchSongRate(bitmap);
    FlxG.game.addChild(bitmap);
  }

  public function play(location:String, shouldLoop:Bool = false):Int
    return LegacyVideo.playLegacy(bitmap, location, shouldLoop);

  public function stop():Void
    bitmap?.stop();

  public function pause():Void
    bitmap?.pause();

  public function resume():Void
    bitmap?.resume();

  public function togglePaused():Void
    bitmap?.togglePaused();

  override public function kill():Void
  {
    pause();
    super.kill();
  }

  override public function revive():Void
  {
    super.revive();
    resume();
  }

  override public function destroy():Void
  {
    super.destroy();
    if (bitmap != null)
    {
      FlxG.game.removeChild(bitmap);
      bitmap.dispose();
      bitmap = null;
    }
  }
}

/**
 * `hxcodec.flixel.FlxVideo` / `hxcodec.openfl.Video` (game 0.3.x - 0.5.x): a full-screen video
 * drawn above the game, rebuilt on hxvlc.
 */
class LegacyHxCodecVideo
{
  var video:Null<hxvlc.flixel.FlxVideo>;

  /**
   * Kept for compatibility; hxvlc already pauses videos when the window loses focus.
   */
  public var autoPause:Bool = FlxG.autoPause;

  /**
   * Stretch the video to the game window (hxCodec's default).
   */
  public var autoResize(get, set):Bool;

  public function new()
  {
    video = new hxvlc.flixel.FlxVideo();
    LegacyVideo.matchSongRate(video);
    FlxG.addChildBelowMouse(video);
  }

  public function play(location:String, shouldLoop:Bool = false):Int
    return LegacyVideo.playLegacy(video, location, shouldLoop);

  public function stop():Void
    video?.stop();

  public function pause():Void
    video?.pause();

  public function resume():Void
    video?.resume();

  public function togglePaused():Void
    video?.togglePaused();

  public function dispose():Void
  {
    if (video == null) return;
    FlxG.removeChild(video);
    video.dispose();
    video = null;
  }

  function get_autoResize():Bool
    return video != null && (video.resizeMode.x || video.resizeMode.y);

  function set_autoResize(value:Bool):Bool
  {
    if (video != null) video.resizeMode = value ? flixel.util.FlxAxes.XY : flixel.util.FlxAxes.NONE;
    return value;
  }

  // hxCodec events, forwarded to hxvlc's.

  public var onOpening(get, never):Event<Void->Void>;

  function get_onOpening()
    return video?.onOpening;

  public var onPlaying(get, never):Event<Void->Void>;

  function get_onPlaying()
    return video?.onPlaying;

  public var onStopped(get, never):Event<Void->Void>;

  function get_onStopped()
    return video?.onStopped;

  public var onPaused(get, never):Event<Void->Void>;

  function get_onPaused()
    return video?.onPaused;

  public var onEndReached(get, never):Event<Void->Void>;

  function get_onEndReached()
    return video?.onEndReached;

  public var onEncounteredError(get, never):Event<String->Void>;

  function get_onEncounteredError()
    return video?.onEncounteredError;

  public var onTextureSetup(get, never):Event<Void->Void>;

  function get_onTextureSetup()
    return video?.onFormatSetup;

  // hxCodec properties.

  public var isPlaying(get, never):Bool;

  function get_isPlaying():Bool
    return video?.isPlaying ?? false;

  public var rate(get, set):Float;

  function get_rate():Float
    return video?.rate ?? 1.0;

  function set_rate(value:Float):Float
  {
    if (video != null) video.rate = value;
    return value;
  }

  public var position(get, set):Float;

  function get_position():Float
    return video?.position ?? 0.0;

  function set_position(value:Float):Float
  {
    if (video != null) video.position = value;
    return value;
  }

  /**
   * hxCodec volume was 0 - 100; it maps onto hxvlc's volume multiplier (master volume still applies).
   */
  public var volume(get, set):Int;

  function get_volume():Int
    return Std.int((video?.volumeAdjust ?? 1.0) * 100);

  function set_volume(value:Int):Int
  {
    if (video != null) video.volumeAdjust = value / 100;
    return value;
  }

  public var visible(get, set):Bool;

  function get_visible():Bool
    return video?.visible ?? false;

  function set_visible(value:Bool):Bool
  {
    if (video != null) video.visible = value;
    return value;
  }

  public var alpha(get, set):Float;

  function get_alpha():Float
    return video?.alpha ?? 0.0;

  function set_alpha(value:Float):Float
  {
    if (video != null) video.alpha = value;
    return value;
  }
}
#end
