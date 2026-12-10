package funkin.external.android;

#if android
/**
 * Haxe side of `funkin.util.RichHaptics` (Java): sharp taps, smooth ramps and pulse trains
 * through Xiaomi MiHaptic, Android 16 envelope effects, Android 11 vibration primitives or Android predefined effects.
 *
 * Every play function returns `false` when the phone can't play the effect richly,
 * so the caller can fall back to plain vibration.
 */
class RichHaptics
{
  static inline final CLASS_NAME:String = 'funkin/util/RichHaptics';

  /**
   * `ENGINE_*` bit flags for what this phone supports. `0` means only plain vibration.
   */
  public static var engines(default, null):Int = 0;

  /**
   * Whether any rich engine is available.
   */
  public static var available(get, never):Bool;

  /**
   * Xiaomi MiHaptic (HyperOS / MIUI with an X-axis linear motor).
   */
  public static inline final ENGINE_MIHAPTIC:Int = 1;

  /**
   * Android 16+ envelope effects.
   */
  public static inline final ENGINE_ENVELOPES:Int = 2;

  /**
   * Android 11+ composition primitives.
   */
  public static inline final ENGINE_PRIMITIVES:Int = 4;

  /**
   * Android predefined effects (click, tick, heavy click), for phones without primitives.
   */
  public static inline final ENGINE_PREDEFINED:Int = 8;

  /**
   * Xiaomi's tuned linear-motor effects (the ones HyperOS / MIUI itself uses).
   */
  public static inline final ENGINE_XIAOMI_EFFECTS:Int = 16;

  /**
   * Shaped rumbles built from amplitude waveforms.
   */
  public static inline final ENGINE_AMPLITUDE:Int = 32;

  /**
   * Detects the phone's haptics engines. Call once at startup.
   */
  public static function initialize():Void
  {
    final initializeJNI:Null<Dynamic> = JNIUtil.createStaticMethod(CLASS_NAME, 'initialize', '()I');
    if (initializeJNI != null) engines = initializeJNI();

    trace('Rich haptics engines: ${describeEngines()}');
  }

  /**
   * @return A readable list of the engines in use.
   */
  public static function describeEngines():String
  {
    final describeJNI:Null<Dynamic> = JNIUtil.createStaticMethod(CLASS_NAME, 'describeEngines', '()Ljava/lang/String;');
    return describeJNI != null ? describeJNI() : 'none';
  }

  /**
   * Plays a single short tap.
   * @param intensity Strength (0 to 1), after the player's intensity setting.
   * @param sharpness 0 is a dull thump, 1 is a crisp click.
   * @param weight The strength the game asked for, before the player's intensity setting. It picks the kind of tap.
   */
  public static function playTransient(intensity:Float, sharpness:Float, weight:Float):Bool
  {
    if (!available) return false;
    final playJNI:Null<Dynamic> = JNIUtil.createStaticMethod(CLASS_NAME, 'playTransient', '(FFF)Z');
    return playJNI != null && playJNI(intensity, sharpness, weight);
  }

  /**
   * Plays a continuous vibration that moves from `startIntensity` to `endIntensity`.
   * @param startIntensity Strength at the start (0 to 1).
   * @param endIntensity Strength at the end (0 to 1).
   * @param sharpness How crisp the buzz feels (0 to 1).
   * @param duration Length in seconds.
   */
  public static function playContinuous(startIntensity:Float, endIntensity:Float, sharpness:Float, duration:Float):Bool
  {
    if (!available) return false;
    final playJNI:Null<Dynamic> = JNIUtil.createStaticMethod(CLASS_NAME, 'playContinuous', '(FFFF)Z');
    return playJNI != null && playJNI(startIntensity, endIntensity, sharpness, duration);
  }

  /**
   * Plays evenly spaced taps.
   * @param intensity Strength of each tap (0 to 1).
   * @param sharpness Crispness of each tap (0 to 1).
   * @param period Time between taps, in seconds.
   * @param count Number of taps.
   * @param weight The strength the game asked for, before the player's intensity setting. It picks the kind of tap.
   */
  public static function playPulses(intensity:Float, sharpness:Float, period:Float, count:Int, weight:Float):Bool
  {
    if (!available) return false;
    final playJNI:Null<Dynamic> = JNIUtil.createStaticMethod(CLASS_NAME, 'playPulses', '(FFFIF)Z');
    return playJNI != null && playJNI(intensity, sharpness, period, count, weight);
  }

  /**
   * Plays a pop, like letting go of a held button.
   * @param intensity Strength (0 to 1).
   */
  public static function playPop(intensity:Float):Bool
  {
    if (!available) return false;
    final playJNI:Null<Dynamic> = JNIUtil.createStaticMethod(CLASS_NAME, 'playPop', '(F)Z');
    return playJNI != null && playJNI(intensity);
  }

  /**
   * Plays something big passing by: a swell, a rumble with a double clack every `clackPeriod`, then a fade.
   * @param peak Strength while passing (0 to 1).
   * @param arrive Seconds of swell.
   * @param pass Seconds of passing.
   * @param leave Seconds of fade.
   * @param clackPeriod Seconds between double clacks (0 for none).
   */
  public static function playPassBy(peak:Float, arrive:Float, pass:Float, leave:Float, clackPeriod:Float):Bool
  {
    if (!available) return false;
    final playJNI:Null<Dynamic> = JNIUtil.createStaticMethod(CLASS_NAME, 'playPassBy', '(FFFFF)Z');
    return playJNI != null && playJNI(peak, arrive, pass, leave, clackPeriod);
  }

  /**
   * Stops any rich effect that is playing.
   */
  public static function stop():Void
  {
    if (!available) return;
    final stopJNI:Null<Dynamic> = JNIUtil.createStaticMethod(CLASS_NAME, 'stop', '()V');
    if (stopJNI != null) stopJNI();
  }

  static function get_available():Bool
  {
    return engines != 0;
  }
}
#end
