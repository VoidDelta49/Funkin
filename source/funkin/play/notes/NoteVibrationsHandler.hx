package funkin.play.notes;

import funkin.util.HapticUtil;
import funkin.util.HapticUtil.HapticsMode;

/**
 * Handles vibrations on note presses.
 */
class NoteVibrationsHandler
{
  /**
   * Left note's status.
   */
  var leftNoteStatus:NoteStatus;

  /**
   * Down note's status.
   */
  var downNoteStatus:NoteStatus;

  /**
   * Up note's status.
   */
  var upNoteStatus:NoteStatus;

  /**
   * Right note's status.
   */
  var rightNoteStatus:NoteStatus;

  /**
   * An array of each note status.
   * Made for use in other classes.
   */
  public var noteStatuses:Array<NoteStatus>;

  /**
   * How much further through a hold the rumble aims for by the end of each step.
   */
  static inline final HOLD_PROGRESS_PER_STEP:Float = 0.12;

  /**
   * Rumble strength part-way through a hold: 15% of `peak` at the start, rising slowly then faster to `peak` at the end.
   */
  static function holdRumbleLevel(peak:Float, progress:Float):Float
  {
    return peak * (0.15 + 0.85 * Math.pow(progress.clamp(0, 1), 1.6));
  }

  /**
   * Creates a new NoteVibrationsHandler instance.
   */
  public function new()
  {
    noteStatuses = [leftNoteStatus, downNoteStatus, upNoteStatus, rightNoteStatus];
  }

  /**
   * Checks if any note status is equal to NoteStatus.isJustPressed.
   * If yes, then vibration is being triggered, amplitude value is stacked depending on how much notes are pressed.
   */
  public function tryNoteVibration():Void
  {
    if (noteStatuses == null || !HapticUtil.hapticsAvailable) return;

    var stackingAmplitude:Float = 0;

    for (currentNoteStatus in noteStatuses)
    {
      if (currentNoteStatus != NoteStatus.confirm) continue;

      stackingAmplitude += Constants.MAX_VIBRATION_AMPLITUDE / 4;
    }

    if (stackingAmplitude > Constants.MAX_VIBRATION_AMPLITUDE) stackingAmplitude = Constants.MAX_VIBRATION_AMPLITUDE;

    // A crisp click per hit; chords hit harder.
    if (stackingAmplitude > 0) HapticUtil.tap(stackingAmplitude * 2.5, 1, [HapticsMode.ALL, HapticsMode.NOTES_ONLY]);
  }

  /**
   * Checks if any note status is equal to NoteStatus.isHoldNotePressed.
   * If yes, then vibration is being triggered, amplitude value is stacked depending on how much hold notes are pressed.
   */
  public function tryHoldNoteVibration(holdNoteEnded:Bool = false, holdProgress:Float = 1):Void
  {
    if (noteStatuses == null || !HapticUtil.hapticsAvailable) return;

    var stackingAmplitude:Float = 0;

    for (currentNoteStatus in noteStatuses)
    {
      if (currentNoteStatus != NoteStatus.holdConfirm) continue;

      var amplitudeDivider:Float = holdNoteEnded ? 4 : 10;
      stackingAmplitude += Constants.MAX_VIBRATION_AMPLITUDE / amplitudeDivider;
    }

    if (stackingAmplitude > Constants.MAX_VIBRATION_AMPLITUDE) stackingAmplitude = Constants.MAX_VIBRATION_AMPLITUDE;

    if (stackingAmplitude > 0)
    {
      final modes:Array<HapticsMode> = [HapticsMode.ALL, HapticsMode.NOTES_ONLY];

      if (holdNoteEnded)
      {
        // Hold finished: a pop.
        HapticUtil.pop(stackingAmplitude * 2.5, modes);
      }
      else if (HapticUtil.richHapticsAvailable)
      {
        // Holding: a smooth rumble that lasts until the next step, so it feels continuous.
        // It starts weak and builds to full strength as the hold nears its end. More holds rumble harder.
        final stepSeconds:Float = Conductor.instance.stepLengthMs / 1000 * 1.1;
        final peak:Float = Math.min(0.3 + stackingAmplitude * 1.5, 1);
        final nextProgress:Float = Math.min(holdProgress + HOLD_PROGRESS_PER_STEP, 1);
        HapticUtil.ramp(holdRumbleLevel(peak, holdProgress), holdRumbleLevel(peak, nextProgress), stepSeconds, 0.15, modes);
      }
      else
      {
        HapticUtil.tap(stackingAmplitude * 2.5, 0.2, modes);
      }
    }

    for (currentNoteStatus in noteStatuses)
    {
      if (currentNoteStatus == NoteStatus.holdConfirm && holdNoteEnded) currentNoteStatus == NoteStatus.pressed;
    }
  }
}

/**
 * An abstract that represents the note status for NoteVibrationsHandler.
 */
enum abstract NoteStatus(Int) from Int to Int
{
  public var idle = 0;
  public var pressed = 1;
  public var confirm = 2;
  public var holdConfirm = 3;
}
