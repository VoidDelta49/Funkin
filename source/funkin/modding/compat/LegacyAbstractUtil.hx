package funkin.modding.compat;

import flixel.util.FlxSignal;

/**
 * Stand-in for `funkin.util.AbstractUtil`, removed once Polymod could construct `FlxSignal` directly.
 * Scripts written for older game versions import the old path, which `PolymodHandler` aliases here.
 */
class LegacyAbstractUtil
{
  public static function createFlxSignal():FlxSignal
  {
    return new FlxSignal();
  }
}
