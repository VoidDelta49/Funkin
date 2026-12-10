package funkin.util;

import flixel.tweens.FlxTween;
import flixel.util.FlxTimer;
#if FEATURE_HAPTICS
import extension.haptics.Haptic;
#end
#if (FEATURE_HAPTICS && android)
import funkin.external.android.RichHaptics;
#end

/**
 * Utility class for extra vibration functions.
 */
class HapticUtil
{
  /**
   * Tween that is used in increasingVibrate function for tweening vibration amplitude.
   */
  public static var amplitudeTween:FlxTween;

  /**
   * A default vibration preset.
   */
  public static var defaultVibrationPreset(get, never):VibrationPreset;

  /**
   * Indicates if haptics are available.
   */
  public static var hapticsAvailable(get, never):Bool;

  /**
   * Triggers vibration.
   *
   * @param period The time for one complete vibration in seconds.
   * @param duration The time taken for a complete cycle in seconds.
   * @param amplitude The intensity of the vibration (0.0 to 1.0).
   * @param sharpness Controls the feel of vibration.
   */
  public static function vibrate(period:Float = Constants.DEFAULT_VIBRATION_PERIOD, duration:Float = Constants.DEFAULT_VIBRATION_DURATION,
      amplitude:Float = Constants.DEFAULT_VIBRATION_AMPLITUDE, sharpness:Float = Constants.DEFAULT_VIBRATION_SHARPNESS,
      ?targetHapticsModes:Array<HapticsMode>):Void
  {
    #if FEATURE_HAPTICS
    if (!canVibrate(targetHapticsModes)) return;

    final amplitudeValue = scaleIntensity(amplitude);

    #if android
    // Phones with rich haptics (Xiaomi MiHaptic, Android 16 envelopes, Android 11 primitives)
    // play the same request as crisp taps, distinct pulses or a shaped buzz.
    if (RichHaptics.available)
    {
      final played:Bool = if (period > 0)
      {
        RichHaptics.playPulses(amplitudeValue, sharpness, period, Std.int(Math.max(1, Math.round(duration / period))), amplitude);
      }
      else if (duration <= RICH_TAP_MAX_DURATION)
      {
        RichHaptics.playTransient(amplitudeValue, sharpness, amplitude);
      }
      else
      {
        RichHaptics.playContinuous(amplitudeValue, amplitudeValue, sharpness, duration);
      }

      if (played) return;
    }
    #end

    if (period > 0)
    {
      final durations:Array<Float> = [];
      final amplitudes:Array<Float> = [];
      final sharpnesses:Array<Float> = [];

      final durationPeriod:Float = period / 2;

      for (i in 0...Math.ceil(duration / durationPeriod))
      {
        durations[i] = durationPeriod;
        amplitudes[i] = amplitudeValue;
        sharpnesses[i] = sharpness;
      }

      Haptic.vibratePattern(durations, amplitudes, sharpnesses);
    }
    else
    {
      Haptic.vibrateOneShot(duration, amplitudeValue, sharpness);
    }
    #end
  }

  /**
   * Plays a single short tap. On phones with rich haptics this is a crisp click or a dull thump depending on `sharpness`;
   * elsewhere it's a short vibration.
   *
   * @param intensity Strength of the tap (0.0 to 1.0).
   * @param sharpness 0.0 is a dull thump, 1.0 is a crisp click.
   * @param targetHapticsModes The haptics settings this tap plays under (default: only when all haptics are on).
   */
  public static function tap(intensity:Float, sharpness:Float = 1, ?targetHapticsModes:Array<HapticsMode>):Void
  {
    #if FEATURE_HAPTICS
    if (!canVibrate(targetHapticsModes)) return;

    #if android
    if (RichHaptics.available && RichHaptics.playTransient(scaleIntensity(intensity), sharpness, intensity)) return;
    #end

    vibrate(0, 0.01, intensity, sharpness, targetHapticsModes);
    #end
  }

  /**
   * Plays a vibration whose strength moves smoothly from `startIntensity` to `endIntensity`:
   * rising for a build-up, falling for an impact that fades out.
   * Phones without rich haptics play a steady vibration at the stronger of the two values instead.
   *
   * @param startIntensity Strength at the start (0.0 to 1.0).
   * @param endIntensity Strength at the end (0.0 to 1.0).
   * @param duration Length in seconds.
   * @param sharpness How crisp the vibration feels (0.0 to 1.0).
   * @param targetHapticsModes The haptics settings this plays under (default: only when all haptics are on).
   */
  public static function ramp(startIntensity:Float, endIntensity:Float, duration:Float, sharpness:Float = 0.5,
      ?targetHapticsModes:Array<HapticsMode>):Void
  {
    #if FEATURE_HAPTICS
    if (!canVibrate(targetHapticsModes)) return;

    #if android
    if (RichHaptics.available)
    {
      // Apply the intensity setting without flattening the shape: if it would push the peak past full strength,
      // scale both ends down together so a build-up still builds and a fade still fades.
      var start:Float = Math.max(startIntensity * Preferences.hapticsIntensityMultiplier, 0);
      var end:Float = Math.max(endIntensity * Preferences.hapticsIntensityMultiplier, 0);
      final peak:Float = Math.max(start, end);

      if (peak > Constants.MAX_VIBRATION_AMPLITUDE)
      {
        start *= Constants.MAX_VIBRATION_AMPLITUDE / peak;
        end *= Constants.MAX_VIBRATION_AMPLITUDE / peak;
      }

      if (RichHaptics.playContinuous(start, end, sharpness, duration)) return;
    }
    #end

    vibrate(0, duration, Math.max(startIntensity, endIntensity), sharpness, targetHapticsModes);
    #end
  }

  /**
   * Plays a pop, like letting go of a held button. Elsewhere it's a short vibration.
   *
   * @param intensity Strength (0.0 to 1.0).
   * @param targetHapticsModes The haptics settings this plays under (default: only when all haptics are on).
   */
  public static function pop(intensity:Float, ?targetHapticsModes:Array<HapticsMode>):Void
  {
    #if FEATURE_HAPTICS
    if (!canVibrate(targetHapticsModes)) return;

    #if android
    if (RichHaptics.available && RichHaptics.playPop(scaleIntensity(intensity))) return;
    #end

    tap(intensity, 0.6, targetHapticsModes);
    #end
  }

  /**
   * Plays something big passing by, like a train: it swells in, rumbles past with a double clack every `clackPeriod`
   * seconds, then fades out. Phones without rich haptics play a steady vibration for the whole pass instead.
   *
   * @param peak Strength while passing (0.0 to 1.0).
   * @param arrive Seconds of swell before it reaches the player.
   * @param pass Seconds of passing.
   * @param leave Seconds of fade after it has passed.
   * @param clackPeriod Seconds between double clacks while passing (0 for none).
   * @param targetHapticsModes The haptics settings this plays under (default: only when all haptics are on).
   */
  public static function passBy(peak:Float, arrive:Float, pass:Float, leave:Float, clackPeriod:Float = 0,
      ?targetHapticsModes:Array<HapticsMode>):Void
  {
    #if FEATURE_HAPTICS
    if (!canVibrate(targetHapticsModes)) return;

    #if android
    if (RichHaptics.available && RichHaptics.playPassBy(scaleIntensity(peak), arrive, pass, leave, clackPeriod)) return;
    #end

    vibrate(0, arrive + pass + leave, peak, 0, targetHapticsModes);
    #end
  }

  /**
   * Whether this phone plays rich haptics (Xiaomi MiHaptic, Android 16 envelopes or Android 11 primitives).
   */
  public static var richHapticsAvailable(get, never):Bool;

  /**
   * Durations up to this many seconds are played as a single tap on phones with rich haptics.
   */
  static inline final RICH_TAP_MAX_DURATION:Float = 0.06;

  /**
   * Checks the haptics setting against the modes a vibration plays under.
   */
  static function canVibrate(?targetHapticsModes:Array<HapticsMode>):Bool
  {
    if (!HapticUtil.hapticsAvailable) return false;

    final hapticsModes:Array<HapticsMode> = targetHapticsModes ?? [HapticsMode.ALL];
    return hapticsModes.contains(Preferences.hapticsMode);
  }

  /**
   * Applies the player's haptics intensity setting.
   */
  static function scaleIntensity(intensity:Float):Float
  {
    return (intensity * Preferences.hapticsIntensityMultiplier).clamp(0, Constants.MAX_VIBRATION_AMPLITUDE);
  }

  static function get_richHapticsAvailable():Bool
  {
    #if (FEATURE_HAPTICS && android)
    return RichHaptics.available;
    #else
    return false;
    #end
  }

  /**
   * Triggers vibration using a preset.
   *
   * @param vibrationPreset Vibration's data.
   */
  public static function vibrateByPreset(?vibrationPreset:VibrationPreset):Void
  {
    if (!HapticUtil.hapticsAvailable) return;

    var preset:VibrationPreset = (vibrationPreset != null) ? vibrationPreset : defaultVibrationPreset;

    vibrate(preset.period, preset.duration, preset.amplitude, preset.sharpness);
  }

  /**
   * Triggers a queue of small vibrations with increasing amplitude.
   * When the amplitudeTween is finished, triggers a single strong vibration.
   * @param startAmplitude Start amplitude value.
   * @param targetAmplitude Target amplitude value.
   * @param tweenDuration Duration of the tween.
   */
  public static function increasingVibrate(startAmplitude:Float, targetAmplitude:Float, tweenDuration:Float = 1):Void
  {
    if (!HapticUtil.hapticsAvailable) return;

    if (amplitudeTween != null) amplitudeTween.cancel();

    if (richHapticsAvailable)
    {
      // One smooth swell, then a hard hit when it peaks.
      ramp(startAmplitude, targetAmplitude, tweenDuration, 0.3);
      new FlxTimer().start(tweenDuration, (_) -> tap(Math.min(targetAmplitude * 2, Constants.MAX_VIBRATION_AMPLITUDE), 0.8));
      return;
    }

    amplitudeTween = FlxTween.num(startAmplitude, targetAmplitude, tweenDuration, {
      onComplete: (_) ->
      {
        var finalAmplitude:Float = targetAmplitude * 2;

        vibrate(Constants.DEFAULT_VIBRATION_PERIOD, Constants.DEFAULT_VIBRATION_DURATION, finalAmplitude);
      }
    }, (currentAmplitude:Float) ->
      {
        vibrate(0, Constants.DEFAULT_VIBRATION_DURATION / 10, currentAmplitude);
      });
  }

  static function get_defaultVibrationPreset():VibrationPreset
  {
    return {
      period: Constants.DEFAULT_VIBRATION_PERIOD,
      duration: Constants.DEFAULT_VIBRATION_DURATION,
      amplitude: Constants.DEFAULT_VIBRATION_AMPLITUDE,
      sharpness: Constants.DEFAULT_VIBRATION_SHARPNESS
    };
  }

  static function get_hapticsAvailable():Bool
  {
    #if FEATURE_HAPTICS
    if (Preferences.hapticsMode != HapticsMode.NONE) return true;
    #end

    return false;
  }
}

/**
 * A typedef containing data needed for vibrate function call.
 */
typedef VibrationPreset =
{
  /**
   * The time for one complete vibration.
   */
  var period:Float;

  /**
   * The time taken for a complete cycle.
   */
  var duration:Float;

  /**
   * The distance of movement of the wave from its original position.
   */
  var amplitude:Float;

  /**
   * Controls the feel of vibration.
   */
  var sharpness:Float;
}

/**
 * An abstract for vibrations preference.
 */
enum abstract HapticsMode(Int) from Int to Int
{
  /**
   * Haptics are completely disabled.
   */
  public var NONE:Int = 0;

  /**
   * Only note haptics are enabled.
   */
  public var NOTES_ONLY:Int = 1;

  /**
   * All the haptics are enabled.
   */
  public var ALL:Int = 2;
}
