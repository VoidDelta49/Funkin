package funkin.graphics.video;

#if hxvlc
import funkin.play.PlayState;
import hxvlc.flixel.FlxVideoSprite;

/**
 * Not to be confused with FlxVideo, this is a hxvlc based video class.
 */
@:nullSafety
class FunkinVideoSprite extends FlxVideoSprite
{
  // ===== Legacy mod API (backwards compatibility) =====

  /**
   * Volume multiplier for this video (0.5.x API). Forwards to hxvlc's `bitmap.volumeAdjust`,
   * which already applies the game's master volume and mute state.
   */
  @:deprecated('Use bitmap.volumeAdjust instead.')
  public var volume(get, set):Float;

  function get_volume():Float
    return bitmap?.volumeAdjust ?? 1.0;

  function set_volume(value:Float):Float
  {
    if (bitmap != null) bitmap.volumeAdjust = value;
    return value;
  }

  public function new(x:Float = 0, y:Float = 0)
  {
    super(x, y);

    if (bitmap != null)
    {
      bitmap.onOpening.add(function():Void
      {
        if (bitmap != null)
        {
          if (PlayState.instance != null)
          {
            bitmap.rate = PlayState.instance.playbackRate;
          }
        }
      });
    }
  }
}
#end
