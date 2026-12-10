package funkin.util;

import android.content.Context;
import android.os.Build;
import android.os.Handler;
import android.os.Looper;
import android.os.VibrationEffect;
import android.os.Vibrator;
import android.os.VibratorManager;
import android.util.Log;

import java.lang.reflect.Constructor;
import java.lang.reflect.Method;

import org.haxe.extension.Extension;

/**
 * Plays "rich" haptics (sharp taps, smooth ramps, pulse trains) using the best engine the phone has.
 * Xiaomi's classes live in its system framework, so they are looked up by reflection and the game ships no Xiaomi code.
 *
 * 0. Xiaomi tuned linear-motor effects (miui.util.HapticFeedbackUtil, the effects HyperOS / MIUI itself uses:
 *    TAP_LIGHT, TAP_NORMAL, MESH_HEAVY, ...). Used first for taps and pulses. Strength is passed through
 *    performExtHapticFeedback(id, strength, reason), which Xiaomi's vibrator service reads ("infinite level").
 * 1. Xiaomi MiHaptic (android.os.DynamicEffect / android.os.HapticPlayer), for true shaped effects.
 *    Reference: https://dev.mi.com/xiaomihyperos/documentation/detail?pId=1526
 *    Not used on Android 16+: there DynamicEffect.adapt() returns null, so the system rejects every effect
 *    ("effect must not be null", IGNORED_UNSUPPORTED), seen on a Redmi Note 13 Pro 5G with HyperOS 3.
 * 2. Android 16+ envelope effects (VibrationEffect.BasicEnvelopeBuilder), for smooth ramps with sharpness.
 * 3. Android 11+ composition primitives (CLICK, TICK, THUD, QUICK_RISE, ...).
 * 4. Android predefined effects (EFFECT_CLICK, EFFECT_TICK, EFFECT_HEAVY_CLICK), for phones with tuned effects
 *    but no primitives. Xiaomi phones are like this: the Redmi Note 13 Pro 5G on HyperOS 3 reports no primitives.
 * 5. Amplitude waveforms, for rumbles, swells and decays on phones with amplitude control but no envelopes
 *    or primitives. Combined with the best available tap as an accent (see playAmplitudeShape).
 *
 * MiHaptic's API differs between versions: Xiaomi's 2021 docs name the empty-effect factory startCompose(),
 * while HyperOS 3 names it create(). Both are tried.
 *
 * Every play method returns false when it could not play the effect,
 * so the caller can fall back to the plain vibration it used before.
 *
 * Intensity and sharpness are 0..1, durations and periods are in seconds.
 */
public class RichHaptics
{
	private static final String TAG = "RichHaptics";

	/** Bit flags returned by initialize(). */
	public static final int ENGINE_MIHAPTIC = 1;
	public static final int ENGINE_ENVELOPES = 2;
	public static final int ENGINE_PRIMITIVES = 4;
	public static final int ENGINE_PREDEFINED = 8;
	public static final int ENGINE_XIAOMI_EFFECTS = 16;
	public static final int ENGINE_AMPLITUDE = 32;

	/*
	 * Xiaomi tuned effects. HyperOS / MIUI names its UI haptics (tap.normal, mesh.heavy, ...) and each phone maps
	 * every name to one of its motor's predefined effect IDs in a "sys.haptic.<name>" property ("effectId,strength").
	 * performExtHapticFeedback() takes those raw effect IDs, not the named MiuiHapticFeedbackConstants.
	 * The defaults are the values read from a Redmi Note 13 Pro 5G (HyperOS 3).
	 */
	private static final int XIAOMI_CRISP_LIGHT = 0; // Menu ticks.
	private static final int XIAOMI_CRISP = 1; // Note hits, selections.
	private static final int XIAOMI_CRISP_STRONG = 2; // Chords, big selections.
	private static final int XIAOMI_MEDIUM = 3;
	private static final int XIAOMI_DULL_HEAVY = 4; // Impacts.
	private static final int XIAOMI_DULL_SOFT = 5; // Hold-note rumble.

	private static final String[] XIAOMI_KEYS = {"popup.light", "tap.normal", "switch", "mesh.normal", "mesh.heavy", "hold"};
	private static final int[] XIAOMI_DEFAULT_IDS = {6, 3, 9, 5, 8, 4};
	private static final int[] xiaomiEffectIds = XIAOMI_DEFAULT_IDS.clone();

	/** Android's EFFECT_POP (hidden constant 4), played through Xiaomi's helper for hold-note releases. -1 if unsupported. */
	private static final int EFFECT_POP_ID = 4;
	private static int xiaomiPopId = -1;

	// Xiaomi tuned effects, resolved by reflection.
	private static Object xiaomiUtil;
	private static Method xiaomiPerformWithStrength, xiaomiPerform;

	/** The tap sequence (pulses, build-ups) currently scheduled, so a new effect can cancel it. */
	private static Runnable pendingSequence;

	private static boolean initialized = false;
	private static int engines = 0;

	private static Vibrator vibrator;
	private static final Handler mainHandler = new Handler(Looper.getMainLooper());

	// Android composition primitives this phone supports.
	private static boolean hasClick, hasTick, hasLowTick, hasThud, hasQuickRise, hasSlowRise, hasQuickFall;

	// Android predefined effects this phone supports (CLICK is required for the engine).
	private static boolean hasEffectTick, hasEffectHeavyClick, hasEffectDoubleClick;

	// MiHaptic, resolved by reflection.
	private static final int MI_INTENSITY = 0; // DynamicEffect.INTENSITY
	private static Method miStartCompose, miCreateTransient, miCreateContinuous, miCreateParameter;
	private static Method miAddPrimitive, miPrimitiveAddParameter, miPlayerStart, miPlayerStop;
	private static Object miPlayer;

	/**
	 * MiHaptic blocks other vibrations until stop() is called, so stop() is always scheduled after an effect ends.
	 */
	private static final Runnable miStopRunnable = new Runnable()
	{
		@Override
		public void run()
		{
			try
			{
				if (miPlayer != null)
					miPlayerStop.invoke(miPlayer);
			}
			catch (Throwable e)
			{
				Log.w(TAG, "MiHaptic stop failed", e);
			}
		}
	};

	/**
	 * Detects which engines this phone supports. Safe to call more than once.
	 *
	 * @return A combination of the ENGINE_* flags, or 0 if only plain vibration is available.
	 */
	@SuppressWarnings("deprecation")
	public static int initialize()
	{
		if (initialized)
			return engines;

		initialized = true;

		try
		{
			Context context = Extension.mainContext;

			if (Build.VERSION.SDK_INT >= 31)
			{
				VibratorManager manager = (VibratorManager) context.getSystemService(Context.VIBRATOR_MANAGER_SERVICE);
				if (manager != null)
					vibrator = manager.getDefaultVibrator();
			}
			else
				vibrator = (Vibrator) context.getSystemService(Context.VIBRATOR_SERVICE);

			if (vibrator == null || !vibrator.hasVibrator())
			{
				Log.i(TAG, "No vibrator, rich haptics disabled");
				return engines;
			}

			if (initXiaomiEffects())
				engines |= ENGINE_XIAOMI_EFFECTS;

			// Shaped rumbles from amplitude waveforms (most linear motors, including Xiaomi's).
			if (vibrator.hasAmplitudeControl())
				engines |= ENGINE_AMPLITUDE;

			if (Build.VERSION.SDK_INT < 36 && initMiHaptic())
				engines |= ENGINE_MIHAPTIC;

			if (Build.VERSION.SDK_INT >= 36 && vibrator.areEnvelopeEffectsSupported())
				engines |= ENGINE_ENVELOPES;

			if (Build.VERSION.SDK_INT >= 30)
			{
				hasClick = vibrator.areAllPrimitivesSupported(VibrationEffect.Composition.PRIMITIVE_CLICK);
				hasTick = vibrator.areAllPrimitivesSupported(VibrationEffect.Composition.PRIMITIVE_TICK);
				hasQuickRise = vibrator.areAllPrimitivesSupported(VibrationEffect.Composition.PRIMITIVE_QUICK_RISE);
				hasSlowRise = vibrator.areAllPrimitivesSupported(VibrationEffect.Composition.PRIMITIVE_SLOW_RISE);
				hasQuickFall = vibrator.areAllPrimitivesSupported(VibrationEffect.Composition.PRIMITIVE_QUICK_FALL);

				if (Build.VERSION.SDK_INT >= 31)
				{
					hasLowTick = vibrator.areAllPrimitivesSupported(VibrationEffect.Composition.PRIMITIVE_LOW_TICK);
					hasThud = vibrator.areAllPrimitivesSupported(VibrationEffect.Composition.PRIMITIVE_THUD);
				}

				// CLICK is the one every rich effect can be built from.
				if (hasClick)
					engines |= ENGINE_PRIMITIVES;
			}

			// Many phones (including Xiaomi's) have no primitives but do have tuned predefined effects.
			if (Build.VERSION.SDK_INT >= 30)
			{
				int[] support = vibrator.areEffectsSupported(VibrationEffect.EFFECT_CLICK, VibrationEffect.EFFECT_TICK,
					VibrationEffect.EFFECT_HEAVY_CLICK, VibrationEffect.EFFECT_DOUBLE_CLICK);

				if (support[0] == Vibrator.VIBRATION_EFFECT_SUPPORT_YES)
				{
					engines |= ENGINE_PREDEFINED;
					hasEffectTick = support[1] == Vibrator.VIBRATION_EFFECT_SUPPORT_YES;
					hasEffectHeavyClick = support[2] == Vibrator.VIBRATION_EFFECT_SUPPORT_YES;
					hasEffectDoubleClick = support[3] == Vibrator.VIBRATION_EFFECT_SUPPORT_YES;
				}
			}
		}
		catch (Throwable e)
		{
			Log.w(TAG, "Rich haptics detection failed", e);
		}

		Log.i(TAG, "Rich haptics engines: " + describeEngines());
		return engines;
	}

	/**
	 * @return A readable list of the engines in use, for logs and debug displays.
	 */
	public static String describeEngines()
	{
		if (engines == 0)
			return "none";

		StringBuilder sb = new StringBuilder();
		if ((engines & ENGINE_XIAOMI_EFFECTS) != 0) sb.append("XiaomiEffects ");
		if ((engines & ENGINE_MIHAPTIC) != 0) sb.append("MiHaptic ");
		if ((engines & ENGINE_ENVELOPES) != 0) sb.append("Envelopes ");
		if ((engines & ENGINE_PRIMITIVES) != 0) sb.append("Primitives ");
		if ((engines & ENGINE_PREDEFINED) != 0) sb.append("Predefined ");
		if ((engines & ENGINE_AMPLITUDE) != 0) sb.append("Amplitude");
		return sb.toString().trim();
	}

	/**
	 * Plays a single short tap.
	 *
	 * @param intensity How strong the tap is (0..1).
	 * @param sharpness How crisp it is: 0 is a dull thump, 1 is a sharp click.
	 */
	public static boolean playTransient(float intensity, float sharpness)
	{
		return playTransient(intensity, sharpness, intensity);
	}

	/**
	 * Plays a single short tap.
	 *
	 * @param intensity How strong the tap is (0..1), after the player's intensity setting.
	 * @param sharpness How crisp it is: 0 is a dull thump, 1 is a sharp click.
	 * @param weight The strength the game asked for before the player's intensity setting (0..1).
	 *               It picks the kind of tap (light tick, normal, strong), so turning the setting up
	 *               makes every tap stronger without turning them all into the same strongest one.
	 */
	private static boolean playTransientNow(float intensity, float sharpness, float weight)
	{
		weight = clamp01(weight);
		intensity = clamp01(intensity);
		sharpness = clamp01(sharpness);

		if (intensity <= 0)
			return true;

		cancelSequence();

		try
		{
			if ((engines & ENGINE_XIAOMI_EFFECTS) != 0 && xiaomiTap(intensity, sharpness, weight))
				return true;

			if ((engines & ENGINE_MIHAPTIC) != 0)
			{
				Object effect = miStartCompose.invoke(null);
				miAddPrimitive.invoke(effect, 0f, miCreateTransient.invoke(null, intensity, sharpness));
				return miPlay(effect, 0.05f);
			}

			if ((engines & ENGINE_PRIMITIVES) != 0)
			{
				VibrationEffect.Composition composition = VibrationEffect.startComposition();
				composition.addPrimitive(primitiveForTap(weight, sharpness), intensity);
				vibrator.vibrate(composition.compose());
				return true;
			}

			if ((engines & ENGINE_PREDEFINED) != 0)
			{
				vibrator.vibrate(VibrationEffect.createPredefined(effectForTap(weight, sharpness)));
				return true;
			}
		}
		catch (Throwable e)
		{
			Log.w(TAG, "playTransient failed", e);
		}

		return false;
	}

	/**
	 * Plays a continuous vibration whose strength moves from startIntensity to endIntensity.
	 * Use equal values for a steady buzz, rising values for a build-up and falling values for a fade-out.
	 *
	 * @param startIntensity Strength at the start (0..1).
	 * @param endIntensity Strength at the end (0..1).
	 * @param sharpness How crisp the buzz feels (0..1).
	 * @param duration Length in seconds.
	 */
	private static boolean playContinuousNow(float startIntensity, float endIntensity, float sharpness, float duration)
	{
		startIntensity = clamp01(startIntensity);
		endIntensity = clamp01(endIntensity);
		sharpness = clamp01(sharpness);

		if (duration <= 0 || (startIntensity <= 0 && endIntensity <= 0))
			return true;

		cancelSequence();

		try
		{
			if ((engines & ENGINE_MIHAPTIC) != 0)
			{
				// Parameter values multiply the primitive's own intensity, so build at peak strength and scale down.
				float peak = Math.max(startIntensity, endIntensity);
				Object primitive = miCreateContinuous.invoke(null, peak, sharpness, duration);

				if (startIntensity != endIntensity)
				{
					Object ramp = miCreateParameter.invoke(null, MI_INTENSITY, new float[] {0f, duration},
						new float[] {startIntensity / peak, endIntensity / peak});
					miPrimitiveAddParameter.invoke(primitive, ramp);
				}

				Object effect = miStartCompose.invoke(null);
				miAddPrimitive.invoke(effect, 0f, primitive);
				return miPlay(effect, duration);
			}

			if ((engines & ENGINE_ENVELOPES) != 0 && Build.VERSION.SDK_INT >= 36)
			{
				long totalMs = Math.max(30, Math.round(duration * 1000));
				long attackMs = Math.max(5, Math.min(20, totalMs / 5));
				long releaseMs = Math.max(5, Math.min(30, totalMs / 5));
				long bodyMs = Math.max(1, totalMs - attackMs - releaseMs);

				VibrationEffect effect = new VibrationEffect.BasicEnvelopeBuilder()
					.setInitialSharpness(sharpness)
					.addControlPoint(Math.max(startIntensity, 0.01f), sharpness, attackMs)
					.addControlPoint(Math.max(endIntensity, 0.01f), sharpness, bodyMs)
					.addControlPoint(0f, sharpness, releaseMs)
					.build();

				vibrator.vibrate(effect);
				return true;
			}

			if ((engines & ENGINE_PRIMITIVES) != 0)
			{
				VibrationEffect.Composition composition = VibrationEffect.startComposition();
				boolean rising = endIntensity > startIntensity + 0.15f;
				boolean falling = startIntensity > endIntensity + 0.15f;

				if (rising && (hasSlowRise || hasQuickRise))
				{
					// A swell that lands on a click.
					composition.addPrimitive(duration >= 0.3f && hasSlowRise ? VibrationEffect.Composition.PRIMITIVE_SLOW_RISE
						: (hasQuickRise ? VibrationEffect.Composition.PRIMITIVE_QUICK_RISE : VibrationEffect.Composition.PRIMITIVE_SLOW_RISE),
						Math.max(endIntensity, 0.1f));
					composition.addPrimitive(VibrationEffect.Composition.PRIMITIVE_CLICK, endIntensity);
				}
				else if (falling)
				{
					// A hit that dies away.
					composition.addPrimitive(primitiveForTap(startIntensity, sharpness), startIntensity);
					if (hasQuickFall)
						composition.addPrimitive(VibrationEffect.Composition.PRIMITIVE_QUICK_FALL, Math.max(startIntensity * 0.8f, 0.1f));
				}
				if (rising || falling)
				{
					vibrator.vibrate(composition.compose());
					return true;
				}

				// Primitives have no steady buzz: fall through to the amplitude engine.
			}

			if ((engines & ENGINE_AMPLITUDE) != 0)
				return playAmplitudeShape(startIntensity, endIntensity, sharpness, duration);
		}
		catch (Throwable e)
		{
			Log.w(TAG, "playContinuous failed", e);
		}

		return false;
	}

	/**
	 * Plays a train of taps, evenly spaced.
	 *
	 * @param intensity Strength of each tap (0..1).
	 * @param sharpness Crispness of each tap (0..1).
	 * @param period Time between taps, in seconds.
	 * @param count Number of taps.
	 */
	public static boolean playPulses(float intensity, float sharpness, float period, int count)
	{
		return playPulses(intensity, sharpness, period, count, intensity);
	}

	/**
	 * Plays a train of taps, evenly spaced. See playTransient for what weight does.
	 */
	private static boolean playPulsesNow(float intensity, float sharpness, float period, int count, float weight)
	{
		weight = clamp01(weight);
		intensity = clamp01(intensity);
		sharpness = clamp01(sharpness);
		count = Math.max(1, Math.min(count, 32));

		if (intensity <= 0)
			return true;

		cancelSequence();

		try
		{
			if ((engines & ENGINE_XIAOMI_EFFECTS) != 0)
			{
				float[] taps = new float[count];
				java.util.Arrays.fill(taps, intensity);
				return xiaomiSequence(taps, sharpness, Math.round(period * 1000), weight);
			}

			if ((engines & ENGINE_MIHAPTIC) != 0)
			{
				Object effect = miStartCompose.invoke(null);
				for (int i = 0; i < count; i++)
					miAddPrimitive.invoke(effect, i * period, miCreateTransient.invoke(null, intensity, sharpness));
				return miPlay(effect, count * period);
			}

			if ((engines & ENGINE_PRIMITIVES) != 0)
			{
				int primitive = primitiveForTap(weight, sharpness);
				int primitiveMs = 12;

				if (Build.VERSION.SDK_INT >= 31)
				{
					int[] durations = vibrator.getPrimitiveDurations(primitive);
					if (durations != null && durations.length > 0 && durations[0] > 0)
						primitiveMs = durations[0];
				}

				// The delay is the gap after the previous primitive finishes.
				int gapMs = Math.max(0, Math.round(period * 1000) - primitiveMs);

				VibrationEffect.Composition composition = VibrationEffect.startComposition();
				for (int i = 0; i < count; i++)
					composition.addPrimitive(primitive, intensity, i == 0 ? 0 : gapMs);

				vibrator.vibrate(composition.compose());
				return true;
			}
		}
		catch (Throwable e)
		{
			Log.w(TAG, "playPulses failed", e);
		}

		return false;
	}

	public static boolean playTransient(float intensity, float sharpness, float weight)
	{
		return resumeBackgroundAfter(playTransientNow(intensity, sharpness, weight), FOREGROUND_TAP_MS);
	}

	public static boolean playContinuous(float startIntensity, float endIntensity, float sharpness, float duration)
	{
		return resumeBackgroundAfter(playContinuousNow(startIntensity, endIntensity, sharpness, duration), Math.round(duration * 1000) + 20);
	}

	public static boolean playPulses(float intensity, float sharpness, float period, int count, float weight)
	{
		return resumeBackgroundAfter(playPulsesNow(intensity, sharpness, period, count, weight), Math.round(period * 1000 * count) + 20);
	}

	public static boolean playPop(float intensity)
	{
		return resumeBackgroundAfter(playPopNow(intensity), FOREGROUND_TAP_MS + 20);
	}

	/*
	 * Background effects (playPassBy). A phone has one motor, so any new vibration cuts off the one playing.
	 * When a tap, pop or rumble plays during a background effect, the background waveform is restarted
	 * right after it, from where it would be by then, so a train keeps rolling under the note hits.
	 */
	private static final int FOREGROUND_TAP_MS = 50;
	private static volatile long[] backgroundTimings;
	private static volatile int[] backgroundAmplitudes;
	private static volatile long backgroundStart;
	private static volatile long backgroundEnd;

	private static final Runnable resumeBackground = new Runnable()
	{
		@Override
		public void run()
		{
			if (backgroundAmplitudes == null)
				return;

			long now = android.os.SystemClock.uptimeMillis();
			if (now >= backgroundEnd - SLOT_MS * 2)
			{
				backgroundAmplitudes = null;
				return;
			}

			int from = (int) ((now - backgroundStart) / SLOT_MS);
			int count = backgroundAmplitudes.length - from;
			if (from < 0 || count < 2)
				return;

			long[] timings = new long[count];
			int[] amplitudes = new int[count];
			System.arraycopy(backgroundTimings, from, timings, 0, count);
			System.arraycopy(backgroundAmplitudes, from, amplitudes, 0, count);

			try
			{
				vibrator.vibrate(VibrationEffect.createWaveform(timings, amplitudes, -1));
			}
			catch (Throwable e)
			{
				Log.w(TAG, "Resuming background effect failed", e);
			}
		}
	};

	private static boolean resumeBackgroundAfter(boolean played, int delayMs)
	{
		if (played && backgroundAmplitudes != null && android.os.SystemClock.uptimeMillis() < backgroundEnd)
		{
			mainHandler.removeCallbacks(resumeBackground);
			mainHandler.postDelayed(resumeBackground, Math.max(10, delayMs));
		}

		return played;
	}

	private static void startBackground(long[] timings, int[] amplitudes)
	{
		backgroundTimings = timings;
		backgroundAmplitudes = amplitudes;
		backgroundStart = android.os.SystemClock.uptimeMillis();
		backgroundEnd = backgroundStart + (long) amplitudes.length * SLOT_MS;
		mainHandler.removeCallbacks(resumeBackground);
	}

	/**
	 * Plays a pop: a bouncy release, like letting go of a held button.
	 *
	 * @param intensity Strength (0..1).
	 */
	private static boolean playPopNow(float intensity)
	{
		intensity = clamp01(intensity);

		if (intensity <= 0)
			return true;

		cancelSequence();

		try
		{
			if ((engines & ENGINE_XIAOMI_EFFECTS) != 0 && xiaomiPopId >= 0 && xiaomiPlay(xiaomiPopId, intensity))
				return true;

			if ((engines & ENGINE_PRIMITIVES) != 0)
			{
				// A click that springs back.
				VibrationEffect.Composition composition = VibrationEffect.startComposition();
				composition.addPrimitive(VibrationEffect.Composition.PRIMITIVE_CLICK, intensity);
				if (hasQuickFall)
					composition.addPrimitive(VibrationEffect.Composition.PRIMITIVE_QUICK_FALL, intensity * 0.6f);
				vibrator.vibrate(composition.compose());
				return true;
			}
		}
		catch (Throwable e)
		{
			Log.w(TAG, "playPop failed", e);
		}

		return playTransientNow(intensity, 0.6f, intensity);
	}

	/**
	 * Plays something big passing by: it swells in, rumbles past with a "ka-chunk" double clack every clackPeriod
	 * (like a train's cars crossing rail joints), then fades out. One continuous waveform, so nothing interrupts it.
	 *
	 * A phone has one vibration motor, so this can't move from one side of the phone to the other;
	 * it follows the object's approach, passing and departure in time instead.
	 *
	 * @param peak Strength while passing (0..1).
	 * @param arrive Seconds of swell before it reaches you.
	 * @param pass Seconds of passing, with clacks.
	 * @param leave Seconds of fade after it has passed.
	 * @param clackPeriod Seconds between double clacks while passing (0 for none).
	 */
	public static boolean playPassBy(float peak, float arrive, float pass, float leave, float clackPeriod)
	{
		peak = clamp01(peak);

		if (peak <= 0)
			return false;

		// Phones with Xiaomi's tuned effects get a train made of distinct hits, which feel far crisper
		// than an amplitude waveform (on a linear motor, quick amplitude spikes blur into a rumble).
		if ((engines & ENGINE_XIAOMI_EFFECTS) != 0)
			return playPassByTaps(peak, arrive, pass, leave, clackPeriod);

		if ((engines & ENGINE_AMPLITUDE) == 0)
			return false;

		cancelSequence();

		try
		{
			int arriveSlots = Math.max(1, Math.round(arrive * 1000 / SLOT_MS));
			int passSlots = Math.max(1, Math.round(pass * 1000 / SLOT_MS));
			int leaveSlots = Math.max(1, Math.round(leave * 1000 / SLOT_MS));
			int clackSlots = clackPeriod > 0 ? Math.max(4, Math.round(clackPeriod * 1000 / SLOT_MS)) : 0;
			int total = arriveSlots + passSlots + leaveSlots;

			long[] timings = new long[total];
			int[] amplitudes = new int[total];
			float base = peak * 0.55f;

			for (int i = 0; i < total; i++)
			{
				float level;

				if (i < arriveSlots)
				{
					// Swell in, slowly then quickly, with a faint flutter as it nears.
					float t = (float) (i + 1) / arriveSlots;
					level = base * t * t * ((i % 3 == 0) ? 0.8f : 1f);
				}
				else if (i < arriveSlots + passSlots)
				{
					// Passing: a steady rumble, with a hard "ka" then a softer "chunk" at each rail joint.
					int j = i - arriveSlots;
					int phase = clackSlots > 0 ? j % clackSlots : -1;
					if (phase == 0)
						level = peak;
					else if (phase == 3)
						level = peak * 0.8f;
					else if (phase == 1 || phase == 4)
						level = base * 0.4f; // A short dip makes each clack stand out.
					else
						level = base;
				}
				else
				{
					// Fade away, quickly at first and then lingering.
					float t = (float) (i - arriveSlots - passSlots + 1) / leaveSlots;
					level = base * (float) Math.pow(1 - t, 2);
				}

				timings[i] = SLOT_MS;
				amplitudes[i] = toAmplitude(level);
			}

			vibrator.vibrate(VibrationEffect.createWaveform(timings, amplitudes, -1));
			startBackground(timings, amplitudes);
			return true;
		}
		catch (Throwable e)
		{
			Log.w(TAG, "playPassBy failed", e);
			return false;
		}
	}

	/** Token for the scheduled hits of a tapped pass-by, so they can be cancelled together. */
	private static final Object PASS_BY_TOKEN = new Object();

	/**
	 * A pass-by built from Xiaomi's tuned hits, scheduled in the background so note taps don't cancel it:
	 * - Arriving: light ticks that get stronger and closer together.
	 * - The front arriving: one big hit.
	 * - Each car: a heavy "ka", then a crisp "chunk" 45 ms later.
	 * - Leaving: crisp ticks that get weaker and further apart.
	 */
	private static boolean playPassByTaps(float peak, float arrive, float pass, float leave, float clackPeriod)
	{
		mainHandler.removeCallbacksAndMessages(PASS_BY_TOKEN);
		long start = android.os.SystemClock.uptimeMillis();

		int arriveMs = Math.round(arrive * 1000);
		int passMs = Math.round(pass * 1000);
		int leaveMs = Math.round(leave * 1000);
		int carMs = clackPeriod > 0 ? Math.max(70, Math.round(clackPeriod * 1000)) : 125;

		// Arriving: the gap shrinks from 90 ms to 45 ms while the strength rises from 25% to 70%.
		int t = 0;
		while (t < arriveMs - 30)
		{
			float progress = (float) t / Math.max(1, arriveMs);
			scheduleHit(start + t, XIAOMI_CRISP_LIGHT, peak * (0.25f + 0.45f * progress * progress));
			t += Math.round(90 - 45 * progress);
		}

		// The front arrives.
		scheduleHit(start + arriveMs, XIAOMI_CRISP_STRONG, peak);

		// Each car: "ka-chunk".
		for (int car = 0; car * carMs < passMs; car++)
		{
			long at = start + arriveMs + 40 + (long) car * carMs;
			scheduleHit(at, XIAOMI_DULL_HEAVY, peak);
			scheduleHit(at + 45, XIAOMI_CRISP, peak * 0.75f);
		}

		// Leaving: the gap grows from 60 ms while the strength fades from 60% to 15%.
		t = 0;
		int leaveStart = arriveMs + 40 + passMs;
		while (t < leaveMs)
		{
			float progress = (float) t / Math.max(1, leaveMs);
			scheduleHit(start + leaveStart + t, XIAOMI_CRISP, peak * (0.6f - 0.45f * progress));
			t += Math.round(60 + 60 * progress);
		}

		return true;
	}

	private static void scheduleHit(long uptimeMs, final int kind, final float strength)
	{
		mainHandler.postAtTime(new Runnable()
		{
			@Override
			public void run()
			{
				xiaomiPlay(xiaomiEffectIds[kind], clamp01(strength));
			}
		}, PASS_BY_TOKEN, uptimeMs);
	}

	/**
	 * Stops any rich effect that is playing.
	 */
	public static void stop()
	{
		cancelSequence();
		mainHandler.removeCallbacksAndMessages(PASS_BY_TOKEN);
		backgroundAmplitudes = null;
		mainHandler.removeCallbacks(resumeBackground);
		mainHandler.removeCallbacks(miStopRunnable);

		if ((engines & ENGINE_MIHAPTIC) != 0)
			miStopRunnable.run();
		else if (vibrator != null)
			vibrator.cancel();
	}

	/**
	 * Picks the Android primitive that best matches a tap's strength and sharpness.
	 */
	private static int primitiveForTap(float intensity, float sharpness)
	{
		if (sharpness < 0.4f)
		{
			if (hasThud && intensity >= 0.5f) return VibrationEffect.Composition.PRIMITIVE_THUD;
			if (hasLowTick) return VibrationEffect.Composition.PRIMITIVE_LOW_TICK;
		}

		if (intensity < 0.4f && hasTick)
			return VibrationEffect.Composition.PRIMITIVE_TICK;

		return VibrationEffect.Composition.PRIMITIVE_CLICK;
	}

	/**
	 * Builds a rumble out of a 10 ms amplitude waveform, for phones whose motor has amplitude control
	 * but no envelope or primitive support (Xiaomi's linear-motor phones among them).
	 *
	 * - Falling: a heavy accent hit, then a rumble that decays away.
	 * - Rising: a smooth swell that lands on a crisp accent hit.
	 * - Steady: a rumble at a constant level.
	 *
	 * Sharpness sets the texture: below 0.3 a smooth, rolling rumble; 0.3 to 0.6 a wobbling one;
	 * above 0.6 a gritty buzz that pulses on and off (faster the sharper it is).
	 */
	private static boolean playAmplitudeShape(final float startIntensity, final float endIntensity, final float sharpness, float duration)
	{
		final boolean rising = endIntensity > startIntensity + 0.15f;
		final boolean falling = startIntensity > endIntensity + 0.15f;
		final int totalMs = Math.max(20, Math.round(duration * 1000));

		if (falling)
		{
			// Hit first; the decay starts once the hit has landed (starting a vibration cuts off the one playing).
			if (accentTap(startIntensity, 0.1f))
			{
				final int tailMs = totalMs - ACCENT_MS;
				if (tailMs >= 30)
					schedule(new Runnable()
					{
						@Override
						public void run()
						{
							playWaveform(startIntensity * 0.7f, endIntensity, sharpness, tailMs, CURVE_DECAY);
						}
					}, ACCENT_MS);
				return true;
			}

			return playWaveform(startIntensity, endIntensity, sharpness, totalMs, CURVE_DECAY);
		}

		if (rising)
		{
			if (!playWaveform(startIntensity, endIntensity, sharpness, totalMs, CURVE_SWELL))
				return false;

			schedule(new Runnable()
			{
				@Override
				public void run()
				{
					accentTap(endIntensity, 0.9f);
				}
			}, totalMs);
			return true;
		}

		return playWaveform(startIntensity, endIntensity, sharpness, totalMs, CURVE_LINEAR);
	}

	private static final int CURVE_LINEAR = 0;
	private static final int CURVE_DECAY = 1; // Drops fast, then lingers.
	private static final int CURVE_SWELL = 2; // Builds slowly, then rushes to the peak.

	/** How long an accent hit is given before a waveform starts after it. */
	private static final int ACCENT_MS = 60;

	/** Waveform resolution. */
	private static final int SLOT_MS = 10;

	private static boolean playWaveform(float startIntensity, float endIntensity, float sharpness, int totalMs, int curve)
	{
		int slots = Math.max(2, totalMs / SLOT_MS);
		long[] timings = new long[slots];
		int[] amplitudes = new int[slots];

		// Texture: pulse length in slots for gritty buzzes, 0 for smooth.
		int pulseSlots = sharpness > 0.85f ? 1 : (sharpness > 0.6f ? 2 : 0);
		boolean wobble = pulseSlots == 0 && sharpness >= 0.3f;

		for (int i = 0; i < slots; i++)
		{
			float t = slots == 1 ? 1 : (float) i / (slots - 1);
			// Fraction of the way from start to end.
			float shaped;
			if (curve == CURVE_DECAY)
				shaped = 1 - (float) Math.pow(1 - t, 2.5);
			else if (curve == CURVE_SWELL)
				shaped = t * t;
			else
				shaped = t;

			float level = startIntensity + (endIntensity - startIntensity) * shaped;

			if (pulseSlots > 0 && (i / pulseSlots) % 2 == 1)
				level = 0;
			else if (wobble)
				level *= (i / 4) % 2 == 0 ? 1f : 0.6f;

			timings[i] = SLOT_MS;
			amplitudes[i] = toAmplitude(level);
		}

		vibrator.vibrate(VibrationEffect.createWaveform(timings, amplitudes, -1));
		return true;
	}

	/**
	 * Maps a 0..1 intensity to a motor amplitude. Linear motors barely move at the bottom of the range,
	 * so any non-zero intensity starts at a level you can feel.
	 */
	private static int toAmplitude(float intensity)
	{
		if (intensity <= 0.01f)
			return 0;

		return Math.max(1, Math.min(255, Math.round(255 * (0.15f + 0.85f * intensity))));
	}

	/**
	 * Plays the best single hit this phone has, for the start or end of a shaped effect.
	 */
	private static boolean accentTap(float intensity, float sharpness)
	{
		try
		{
			if ((engines & ENGINE_XIAOMI_EFFECTS) != 0 && xiaomiTap(intensity, sharpness, intensity))
				return true;

			if ((engines & ENGINE_PRIMITIVES) != 0)
			{
				VibrationEffect.Composition composition = VibrationEffect.startComposition();
				composition.addPrimitive(primitiveForTap(intensity, sharpness), intensity);
				vibrator.vibrate(composition.compose());
				return true;
			}

			if ((engines & ENGINE_PREDEFINED) != 0)
			{
				vibrator.vibrate(VibrationEffect.createPredefined(effectForTap(intensity, sharpness)));
				return true;
			}
		}
		catch (Throwable e)
		{
			Log.w(TAG, "accentTap failed", e);
		}

		return false;
	}

	/**
	 * Runs part of an effect later. A new effect cancels it, like it cancels a tap sequence.
	 */
	private static void schedule(Runnable runnable, int delayMs)
	{
		final Runnable[] holder = new Runnable[1];
		final Runnable inner = runnable;

		holder[0] = new Runnable()
		{
			@Override
			public void run()
			{
				if (pendingSequence != holder[0])
					return;

				pendingSequence = null;
				inner.run();
			}
		};

		pendingSequence = holder[0];
		mainHandler.postDelayed(holder[0], delayMs);
	}

	/**
	 * Plays the Xiaomi tuned effect that best matches a tap, at the given strength.
	 */
	private static boolean xiaomiTap(float intensity, float sharpness, float weight)
	{
		int kind;

		if (sharpness < 0.4f)
			kind = weight >= 0.5f ? XIAOMI_DULL_HEAVY : XIAOMI_DULL_SOFT;
		else if (sharpness < 0.7f)
			kind = XIAOMI_MEDIUM;
		else if (weight <= 0.5f)
			kind = XIAOMI_CRISP_LIGHT;
		else if (weight < 0.9f)
			kind = XIAOMI_CRISP;
		else
			kind = XIAOMI_CRISP_STRONG;

		return xiaomiPlay(xiaomiEffectIds[kind], intensity);
	}

	/**
	 * Plays one of the motor's raw effect IDs through Xiaomi's helper, at the given strength.
	 */
	private static boolean xiaomiPlay(int id, float intensity)
	{
		try
		{
			Object played = xiaomiPerformWithStrength != null
				? xiaomiPerformWithStrength.invoke(xiaomiUtil, id, (double) intensity, "funkin")
				: xiaomiPerform.invoke(xiaomiUtil, id);

			if (!Boolean.TRUE.equals(played))
				Log.d(TAG, "Xiaomi effect " + id + " not played (strength " + intensity + ")");

			return Boolean.TRUE.equals(played);
		}
		catch (Throwable e)
		{
			Log.w(TAG, "Xiaomi effect failed", e);
			return false;
		}
	}

	/**
	 * Plays Xiaomi tuned taps one after another, intervalMs apart. The first plays immediately.
	 */
	private static boolean xiaomiSequence(final float[] intensities, final float sharpness, final int intervalMs, final float weight)
	{
		if (!xiaomiTap(intensities[0], sharpness, weight))
			return false;

		if (intensities.length > 1)
		{
			final Runnable[] step = new Runnable[1];
			final int[] index = {1};

			step[0] = new Runnable()
			{
				@Override
				public void run()
				{
					if (pendingSequence != step[0])
						return;

					xiaomiTap(intensities[index[0]], sharpness, weight);
					index[0]++;

					if (index[0] < intensities.length)
						mainHandler.postDelayed(this, Math.max(10, intervalMs));
					else
						pendingSequence = null;
				}
			};

			pendingSequence = step[0];
			mainHandler.postDelayed(step[0], Math.max(10, intervalMs));
		}

		return true;
	}

	private static void cancelSequence()
	{
		if (pendingSequence != null)
		{
			mainHandler.removeCallbacks(pendingSequence);
			pendingSequence = null;
		}
	}

	/**
	 * Looks up Xiaomi's tuned linear-motor effects (miui.util.HapticFeedbackUtil).
	 */
	private static boolean initXiaomiEffects()
	{
		try
		{
			Class<?> util = Class.forName("miui.util.HapticFeedbackUtil");

			Method isLinear = util.getMethod("isSupportLinearMotorVibrate");
			if (!(Boolean) isLinear.invoke(null))
			{
				Log.i(TAG, "Xiaomi effects present but no linear motor");
				return false;
			}

			xiaomiUtil = util.getConstructor(Context.class, boolean.class).newInstance(Extension.mainContext, false);

			// Use this phone's own effect for each name, keeping the defaults if a property can't be read.
			try
			{
				Method getProp = Class.forName("android.os.SystemProperties").getMethod("get", String.class);
				for (int i = 0; i < XIAOMI_KEYS.length; i++)
				{
					String value = (String) getProp.invoke(null, "sys.haptic." + XIAOMI_KEYS[i]);
					if (value != null && !value.isEmpty())
						xiaomiEffectIds[i] = Integer.parseInt(value.split(",")[0].trim());
				}
			}
			catch (Throwable e)
			{
				Log.i(TAG, "Using default Xiaomi effect IDs (" + e + ")");
			}

			// Keep only effects the motor reports as supported.
			Method isSupported = util.getMethod("isSupportExtHapticFeedback", int.class);
			StringBuilder sb = new StringBuilder("Xiaomi effects:");
			int supported = 0;
			for (int i = 0; i < XIAOMI_KEYS.length; i++)
			{
				boolean ok = Boolean.TRUE.equals(isSupported.invoke(xiaomiUtil, xiaomiEffectIds[i]));
				sb.append(' ').append(XIAOMI_KEYS[i]).append('=').append(xiaomiEffectIds[i]).append(ok ? "" : "(unsupported)");
				if (ok) supported++;
			}
			if (Boolean.TRUE.equals(isSupported.invoke(xiaomiUtil, EFFECT_POP_ID)))
				xiaomiPopId = EFFECT_POP_ID;
			sb.append(" pop=").append(xiaomiPopId >= 0 ? EFFECT_POP_ID : "(unsupported)");

			Log.i(TAG, sb.toString());

			if (supported == 0)
				return false;

			try
			{
				xiaomiPerformWithStrength = util.getMethod("performExtHapticFeedback", int.class, double.class, String.class);
			}
			catch (NoSuchMethodException e)
			{
				xiaomiPerform = util.getMethod("performExtHapticFeedback", int.class);
			}

			return true;
		}
		catch (ClassNotFoundException e)
		{
			return false; // Not a Xiaomi phone.
		}
		catch (Throwable e)
		{
			Log.w(TAG, "Xiaomi effects lookup failed", e);
			return false;
		}
	}

	/**
	 * Picks the Android predefined effect that best matches a tap. Predefined effects have a fixed strength.
	 */
	private static int effectForTap(float intensity, float sharpness)
	{
		if (hasEffectHeavyClick && (sharpness < 0.4f || intensity >= 0.9f))
			return VibrationEffect.EFFECT_HEAVY_CLICK;

		if (hasEffectTick && intensity < 0.4f)
			return VibrationEffect.EFFECT_TICK;

		return VibrationEffect.EFFECT_CLICK;
	}

	/**
	 * Looks up Xiaomi's MiHaptic classes and checks HapticPlayer.isAvailable().
	 */
	private static boolean initMiHaptic()
	{
		// The documentation places these classes in android.os; an older SDK jar was labelled miui.os.
		for (String pkg : new String[] {"android.os.", "miui.os."})
		{
			try
			{
				Class<?> dynamicEffect = Class.forName(pkg + "DynamicEffect");
				Class<?> hapticPlayer = Class.forName(pkg + "HapticPlayer");

				Method isAvailable = hapticPlayer.getMethod("isAvailable");
				if (!(Boolean) isAvailable.invoke(null))
				{
					Log.i(TAG, "MiHaptic present but not available on this phone");
					return false;
				}

				// Xiaomi's 2021 docs call the empty-effect factory startCompose(); HyperOS 3 (Android 16) names it create().
				try
				{
					miStartCompose = dynamicEffect.getMethod("startCompose");
				}
				catch (NoSuchMethodException e)
				{
					miStartCompose = dynamicEffect.getMethod("create");
				}
				miCreateTransient = dynamicEffect.getMethod("createTransient", float.class, float.class);
				miCreateContinuous = dynamicEffect.getMethod("createContinuous", float.class, float.class, float.class);
				miCreateParameter = dynamicEffect.getMethod("createParameter", int.class, float[].class, float[].class);

				Class<?> primitiveEffect = miCreateTransient.getReturnType();
				Class<?> parameter = miCreateParameter.getReturnType();

				miAddPrimitive = dynamicEffect.getMethod("addPrimitive", float.class, primitiveEffect);
				miPrimitiveAddParameter = primitiveEffect.getMethod("addParameter", parameter);

				Constructor<?> playerConstructor = hapticPlayer.getConstructor();
				miPlayer = playerConstructor.newInstance();
				miPlayerStart = hapticPlayer.getMethod("start", dynamicEffect);
				miPlayerStop = hapticPlayer.getMethod("stop");

				try
				{
					Method getVersion = hapticPlayer.getMethod("getVersion");
					Log.i(TAG, "MiHaptic version: " + getVersion.invoke(null));
				}
				catch (Throwable ignored)
				{
					// getVersion() is marked as "supported in a later version" in Xiaomi's docs.
				}

				return true;
			}
			catch (ClassNotFoundException e)
			{
				// Not a Xiaomi phone, or no MiHaptic in this package: try the next one.
			}
			catch (Throwable e)
			{
				Log.w(TAG, "MiHaptic lookup failed", e);
				return false;
			}
		}

		return false;
	}

	/**
	 * Plays a MiHaptic effect and schedules the stop() call Xiaomi requires once it has finished.
	 */
	private static boolean miPlay(Object effect, float durationSeconds) throws Exception
	{
		mainHandler.removeCallbacks(miStopRunnable);
		miPlayerStart.invoke(miPlayer, effect);
		mainHandler.postDelayed(miStopRunnable, Math.round(durationSeconds * 1000) + 50);
		return true;
	}

	private static float clamp01(float value)
	{
		return value < 0 ? 0 : (value > 1 ? 1 : value);
	}
}
