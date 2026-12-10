package funkin.modding.compat;

import flixel.util.FlxColor;

/**
 * Stand-in for `funkin.util.FlxColorUtil`, removed once Polymod gained `FlxColor` support.
 * Scripts written for older game versions import the old path, which `PolymodHandler` aliases here.
 */
@:nullSafety
class LegacyFlxColorUtil
{
  public static function interpolate(Color1:FlxColor, Color2:FlxColor, Factor:Float = 0.5):FlxColor
  {
    return FlxColor.interpolate(Color1, Color2, Factor);
  }
}
