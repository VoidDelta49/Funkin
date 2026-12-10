package funkin.play.multiplayer;

import flixel.FlxSprite;
import flixel.text.FlxText;
import flixel.util.FlxColor;
import flixel.util.FlxStringUtil;
import funkin.modding.events.ScriptEvent;
import funkin.play.character.BaseCharacter;
import funkin.play.cutscene.VideoCutscene;
import funkin.play.notes.NoteDirection;
import funkin.play.notes.NoteSprite;
import funkin.play.notes.Strumline;
import funkin.play.notes.SustainTrail;
import funkin.play.scoring.Scoring;
import funkin.net.MatchSettings.MatchMode;
import funkin.net.MatchSettings.MatchSide;
#if sys
import funkin.net.MultiplayerFlow;
import funkin.net.NetMessage;
import funkin.net.NetSession;
import funkin.ui.multiplayer.MultiplayerMenuState;
import funkin.ui.multiplayer.MultiplayerResultsState;
#end

typedef PendingRemoteHit =
{
  time:Float,
  dir:Int,
  applyAt:Float,
  judgement:String
}

/**
 * Runs a LAN match inside PlayState.
 *
 * Both players run the whole song locally, so their own notes feel exactly like single player.
 * Only small events cross the network: hits (with how early or late they were), misses, key presses,
 * and a score/health update ten times a second.
 *
 * Two modes (picked in the lobby, see `MatchMode`):
 * - Versus: each player sings one side, either one can be Boyfriend. On the player who sings the opponent,
 *   the chart's two sides are swapped, so `playerStrumline` is always the local player and `opponentStrumline`
 *   is always the other player. The health bar is a tug of war: the host owns its value and the guest
 *   predicts its own changes.
 * - Both play Boyfriend: both players play Boyfriend's notes, the opponent is the CPU on both devices,
 *   and only scores cross the network.
 *
 * Starting: song scripts may play a cutscene or dialogue before the countdown. Each player watches theirs,
 * and only when the countdown would actually begin does this hold it, tell the other player it's ready,
 * and start it at a shared instant once both are. So cutscenes of different lengths (or skipped ones)
 * never leave one player's song running ahead.
 *
 * Skipping cutscenes is a vote: a player's skip press votes, and the cutscene is skipped once both agree.
 * A player who is already past the cutscene (waiting at the countdown, or done with the song) counts as agreeing,
 * as does the CPU. Each device skips its own cutscene when it sees both votes, so no extra message is needed.
 *
 * The guest keeps its music in line with the host's: small drift is pulled in by playing a touch faster
 * or slower, big drift by a seek. See `updateMusicSync`.
 */
@:access(funkin.play.PlayState)
class MultiplayerHandler
{
  static inline final STAT_INTERVAL:Float = 0.1;
  static inline final START_DELAY_MS:Float = 700;
  /**
   * Music sync (see `updateMusicSync`). Drift under `SYNC_DEADBAND_MS` is left alone, drift up to
   * `SEEK_LIMIT_MS` is pulled in by playing slightly faster or slower, and anything bigger is a seek.
   */
  static inline final SYNC_DEADBAND_MS:Float = 6;

  static inline final SYNC_SETTLED_MS:Float = 2;
  static inline final SEEK_LIMIT_MS:Float = 100;
  static inline final SEEK_AFTER_MS:Float = 400;
  static inline final RESYNC_COOLDOWN_MS:Float = 3000;

  /**
   * How hard the speed nudge pulls: drift / this = speed change. 30ms of drift plays 1% faster or slower.
   */
  static inline final NUDGE_TIME_CONSTANT_MS:Float = 3000;

  /**
   * Largest speed change used to catch up. 1.5% is about a quarter of a semitone, hard to hear for a few seconds.
   */
  static inline final MAX_NUDGE:Float = 0.015;

  /**
   * About a second of frames: the median of these hides the jumpy music clock on some devices.
   */
  static inline final ORIGIN_SAMPLES:Int = 61;

  /**
   * The host's music position is ignored if no update arrived for this long.
   */
  static inline final HOST_ORIGIN_STALE_MS:Float = 1500;
  static inline final TAG_TIME_AFTER_START:Float = 3;
  static inline final LEAVE_CONFIRM_TIME:Float = 2.5;

  /**
   * Pause presses closer together than this count as one. The mobile pause button reports a press
   * every frame the finger is on it during cutscenes, which would otherwise confirm instantly.
   */
  static inline final PRESS_DEBOUNCE_MS:Float = 250;
  static inline final REMOTE_KEY:Int = -4242;

  public var isHost(default, null):Bool = true;
  public var isGuest(get, never):Bool;

  /**
   * How the players split this song.
   */
  public var mode(default, null):MatchMode = Versus;

  /**
   * The side this device sings in Versus. Always Boyfriend in `BothBoyfriend`.
   */
  public var localSide(default, null):MatchSide = Boyfriend;

  /**
   * True if this device sings the opponent's notes, so PlayState swaps the chart's sides.
   */
  public var localIsOpponent(get, never):Bool;

  /**
   * True while the other player (not the CPU) controls `opponentStrumline`.
   */
  public var remoteControlsOpponent(get, never):Bool;

  /**
   * True if the other player is gone and the CPU plays their side.
   */
  public var remoteIsCpu(default, null):Bool = false;

  /**
   * Becomes true when the countdown may start.
   */
  public var startAuthorized(default, null):Bool = false;

  public var remoteName(default, null):String = 'Opponent';
  public var remoteScore(default, null):Float = 0;
  public var remoteMisses(default, null):Int = 0;

  /**
   * The other player's performance (see `getPerformance`), from their latest update.
   */
  public var remotePerformance(default, null):Float = 0;

  /**
   * The most score this player's side of the chart can give: every scoreable note hit perfectly and every hold held to the end.
   */
  public var maxPossibleScore(default, null):Float = 0;

  /**
   * This player's scoreable notes as [time, hold length] pairs, in time order, to work out how much score was possible so far.
   */
  var possibleNotes:Array<Array<Float>> = [];

  var possibleNotesSorted:Bool = true;

  /**
   * Score possible from the notes before `possibleCursor` (they and their holds are fully in the past).
   */
  var possibleDone:Float = 0;

  var possibleCursor:Int = 0;

  var game:PlayState;

  var localReady:Bool = false;
  var remoteReady:Bool = false;
  var startAtLocal:Float = -1;
  var countdownStartPosition:Float = 0;

  /**
   * Set once the held countdown has been let go at the shared start time.
   */
  var countdownReleased:Bool = false;

  var lastResyncAt:Float = -1e9;

  var pendingHits:Array<PendingRemoteHit> = [];
  var remoteHeld:Array<Bool> = [false, false, false, false];

  var statTimer:Float = 0;
  var pendingHealthDelta:Float = 0;
  var lastStatSharedTime:Float = -1;

  /**
   * Recent estimates of when (on the shared clock) this device's music was at 0ms, one per frame.
   */
  var originSamples:Array<Float> = [];

  var originSampleIndex:Int = 0;

  /**
   * The median of `originSamples`, or NaN while there aren't enough.
   */
  var localOrigin:Float = Math.NaN;

  /**
   * Guest only: the host's music origin from its latest update, and when that arrived (local clock).
   */
  var hostOrigin:Float = Math.NaN;

  var hostOriginAt:Float = -1e9;

  /**
   * Guest only: the speed change currently applied to catch up with the host (0 = normal speed).
   */
  var musicNudge:Float = 0;

  /**
   * Guest only: when the drift first went over `SEEK_LIMIT_MS`, or -1.
   */
  var bigDriftSince:Float = -1;

  /**
   * The latest measured drift from the host, in ms of music (positive = this device is ahead).
   */
  public var musicDrift(default, null):Float = 0;

  var leaveConfirmTimer:Float = 0;
  /**
   * The cutscene phase ('start', 'mid' or 'end') this player voted to skip in, or null.
   */
  var localSkipVote:Null<String> = null;

  var remoteSkipVote:Null<String> = null;

  /**
   * Skips the local cutscene once the vote passes.
   */
  var pendingSkip:Null<Void->Void> = null;

  var remoteEnded:Bool = false;
  var wasWatchingCutscene:Bool = false;
  var skipHintTimer:Float = 0;
  var votePanel:Null<FlxText> = null;
  var votePanelBg:Null<FlxSprite> = null;
  var lastPausePressAt:Float = -1e9;
  var finished:Bool = false;
  var finishing:Bool = false;

  var statusText:Null<FlxText> = null;
  var toastTimer:Float = 0;

  var localTag:Null<FlxText> = null;
  var remoteTag:Null<FlxText> = null;
  var tagTimer:Float = TAG_TIME_AFTER_START;

  public function new(game:PlayState)
  {
    this.game = game;

    #if sys
    var session:NetSession = NetSession.instance;
    isHost = !session.isGuest;
    remoteName = session.remoteName.length > 0 ? session.remoteName : 'Opponent';
    mode = MultiplayerFlow.matchMode;
    localSide = mode == Versus ? (isHost ? MultiplayerFlow.matchHostSide : MultiplayerFlow.matchHostSide.other()) : Boyfriend;
    session.onMessage.add(onMessage);
    session.onDisconnected.add(onDisconnected);
    if (!session.connected || MultiplayerFlow.remoteLeftMatch) remoteIsCpu = true;
    // These can arrive while this side is still loading.
    remoteReady = MultiplayerFlow.remoteReady;
    #else
    remoteIsCpu = true;
    #end
  }

  inline function get_isGuest():Bool
    return !isHost;

  inline function get_localIsOpponent():Bool
    return mode == Versus && localSide == Opponent;

  inline function get_remoteControlsOpponent():Bool
    return mode == Versus && !remoteIsCpu;

  /**
   * Call once the HUD camera exists.
   */
  public function create():Void
  {
    statusText = new FlxText(0, FlxG.height * 0.4, FlxG.width, '', 28);
    statusText.setFormat(Paths.font('vcr.ttf'), 28, FlxColor.WHITE, CENTER, OUTLINE, FlxColor.BLACK);
    statusText.borderSize = 2;
    statusText.cameras = [game.camHUD];
    statusText.zIndex = 5000;
    statusText.visible = false;
    game.add(statusText);

    createTags();
    createVotePanel();

    #if sys
    if (MultiplayerFlow.remoteMissingSong) switchRemoteToCpu('$remoteName doesn\'t have this song installed.\nPlaying against the CPU.');
    else if (MultiplayerFlow.matchIsSoloSong) showToast('This song is made for one player,\nso you both play Boyfriend.', 4);
    #end
  }

  /**
   * Labels over each strumline saying who plays it, shown until a few seconds into the song.
   */
  function createTags():Void
  {
    localTag = makeTag(0xFFFFE066);
    remoteTag = makeTag(FlxColor.WHITE);
    updateTagText();
    updateTags(0);
  }

  function makeTag(color:FlxColor):FlxText
  {
    var tag:FlxText = new FlxText(0, 0, 360, '', 26);
    tag.setFormat(Paths.font('vcr.ttf'), 26, color, CENTER, OUTLINE, FlxColor.BLACK);
    tag.borderSize = 2;
    tag.cameras = [game.camHUD];
    tag.zIndex = 4999;
    game.add(tag);
    return tag;
  }

  function updateTagText():Void
  {
    if (localTag == null || remoteTag == null) return;
    var cpu:Bool = remoteIsCpu || mode == BothBoyfriend;
    localTag.text = mode == BothBoyfriend && !remoteIsCpu ? 'YOU + ${remoteName.toUpperCase()}' : 'YOU';
    remoteTag.text = cpu ? 'CPU' : remoteName.toUpperCase();
    remoteTag.color = cpu ? 0xFFB0B0B0 : FlxColor.WHITE;
  }

  function updateTags(elapsed:Float):Void
  {
    if (localTag == null || remoteTag == null) return;

    if (!game.startingSong) tagTimer -= elapsed;
    var alpha:Float = Math.max(0, Math.min(1, tagTimer / 0.5));
    placeTag(localTag, game.playerStrumline, alpha);
    placeTag(remoteTag, game.opponentStrumline, alpha);
  }

  function placeTag(tag:FlxText, strumline:Strumline, alpha:Float):Void
  {
    // Scripts (Blazin, for one) hide or move strumlines, so this follows them every frame.
    tag.visible = alpha > 0 && strumline.visible && strumline.alpha > 0.1;
    if (!tag.visible) return;
    tag.alpha = alpha;
    tag.x = strumline.x + strumline.width / 2 - tag.width / 2;
    var downscroll:Bool = strumline.y > FlxG.height / 2;
    tag.y = downscroll ? strumline.y - tag.height - 6 : strumline.y + Strumline.STRUMLINE_SIZE + 6;
  }

  public function destroy():Void
  {
    if (musicNudge != 0) setMusicNudge(0);
    #if sys
    NetSession.instance.onMessage.remove(onMessage);
    NetSession.instance.onDisconnected.remove(onDisconnected);
    #end
  }

  // ---------------------------------------------------------------------------
  // Helpers for PlayState
  // ---------------------------------------------------------------------------

  /**
   * The character the local player sings as (the one on `playerStrumline`).
   */
  public function getLocalCharacter():Null<BaseCharacter>
  {
    var stage = game.currentStage;
    if (stage == null) return null;
    return localIsOpponent ? stage.getDad() : stage.getBoyfriend();
  }

  /**
   * The character on `opponentStrumline`: the other player's in Versus, otherwise the CPU opponent.
   */
  public function getRemoteCharacter():Null<BaseCharacter>
  {
    var stage = game.currentStage;
    if (stage == null) return null;
    return localIsOpponent ? stage.getBoyfriend() : stage.getDad();
  }

  /**
   * Whether the other player is holding any note key. Keeps their character's sing pose up on long notes.
   */
  public function isRemoteHolding():Bool
  {
    if (!remoteControlsOpponent) return false;
    for (held in remoteHeld)
      if (held) return true;
    return false;
  }

  /**
   * Apply a health change earned by the local player.
   * Health is always from Boyfriend's side, so the opponent's gains push the bar the other way.
   * In Versus the host owns the bar, so the guest also sends its changes over.
   * When both play Boyfriend, each player has their own bar.
   */
  public function addLocalHealth(delta:Float):Void
  {
    if (mode == BothBoyfriend)
    {
      game.health += delta;
      return;
    }

    var signed:Float = localIsOpponent ? -delta : delta;
    game.health += signed;
    if (isGuest && !remoteIsCpu) pendingHealthDelta += signed;
  }

  /**
   * Where the countdown should be right now, from the shared clock. Null outside the synced countdown.
   */
  public function getCountdownPosition():Null<Float>
  {
    if (!countdownReleased || startAtLocal < 0) return null;
    return countdownStartPosition + (NetSession_now() - startAtLocal) * game.playbackRate;
  }

  public function getScoreText(localScore:Float):String
  {
    var localText:String = FlxStringUtil.formatMoney(localScore, false, true);
    if (mode == Versus)
    {
      // The two sides have different charts, so the raw scores can't be compared. Show how well each player
      // is doing on their own side instead.
      localText += ' (${formatPerformance(getPerformance())})';
      if (remoteIsCpu) return 'Score: $localText   |   $remoteName left (CPU playing)';
      return 'Score: $localText   |   $remoteName: ${FlxStringUtil.formatMoney(remoteScore, false, true)} (${formatPerformance(remotePerformance)})';
    }
    if (remoteIsCpu) return 'Score: $localText   |   $remoteName left (CPU playing)';
    return 'Score: $localText   |   $remoteName: ${FlxStringUtil.formatMoney(remoteScore, false, true)}';
  }

  public static function formatPerformance(fraction:Float):String
  {
    return '${Math.round(Math.max(0, fraction) * 10000) / 100}%';
  }

  // ---------------------------------------------------------------------------
  // Fair scoring
  //
  // In Versus the two players sing different charts, and one side often has far more notes or holds
  // than the other (the opponent side of many songs is much lighter or much heavier). Raw scores would
  // reward whoever got the busier side. So each player is judged by "performance": their score as a
  // share of the most their own side could give. A perfect run on either side is 100%.
  // ---------------------------------------------------------------------------

  /**
   * Called when PlayState rebuilds the chart's notes.
   */
  public function resetPossibleScore():Void
  {
    maxPossibleScore = 0;
    possibleNotes = [];
    possibleNotesSorted = true;
    possibleDone = 0;
    possibleCursor = 0;
  }

  /**
   * Called by PlayState for each scoreable note on the local player's side.
   */
  public function addPossibleScore(time:Float, holdLength:Float):Void
  {
    if (holdLength < 0 || Math.isNaN(holdLength)) holdLength = 0;
    maxPossibleScore += noteValue(holdLength);
    if (possibleNotes.length > 0 && possibleNotes[possibleNotes.length - 1][0] > time) possibleNotesSorted = false;
    possibleNotes.push([time, holdLength]);
  }

  static inline function noteValue(holdLength:Float):Float
  {
    return Scoring.PBOT1_MAX_SCORE + holdLength / 1000 * Constants.SCORE_HOLD_BONUS_PER_SECOND;
  }

  /**
   * The most score this player could have earned by `position` (ms in the song).
   */
  function possibleScoreAt(position:Float):Float
  {
    if (!possibleNotesSorted)
    {
      possibleNotes.sort((a, b) -> a[0] < b[0] ? -1 : (a[0] > b[0] ? 1 : 0));
      possibleNotesSorted = true;
      possibleDone = 0;
      possibleCursor = 0;
    }

    // A note counts once its hit window has passed, so a player isn't marked down for a note they can still hit.
    var judgedBefore:Float = position - Scoring.PBOT1_MISS_THRESHOLD;

    // Notes whose hold has also ended never change again.
    while (possibleCursor < possibleNotes.length)
    {
      var note:Array<Float> = possibleNotes[possibleCursor];
      if (note[0] > judgedBefore || note[0] + note[1] > position) break;
      possibleDone += noteValue(note[1]);
      possibleCursor++;
    }

    var total:Float = possibleDone;
    var i:Int = possibleCursor;
    while (i < possibleNotes.length)
    {
      var note:Array<Float> = possibleNotes[i];
      if (note[0] > position) break;
      // Hit or not, a note still being held only counts the part of the hold that has played.
      if (note[0] <= judgedBefore) total += Scoring.PBOT1_MAX_SCORE;
      total += Math.min(note[1], position - note[0]) / 1000 * Constants.SCORE_HOLD_BONUS_PER_SECOND;
      i++;
    }
    return total;
  }

  /**
   * How well this player is doing on their own side: score so far over the most they could have by now.
   * At the end of the song this is the score over `maxPossibleScore`. Notes hit early can push it a little over 1 mid-song.
   */
  public function getPerformance():Float
  {
    if (finished) return maxPossibleScore > 0 ? game.songScore / maxPossibleScore : 0;
    var possible:Float = possibleScoreAt(Conductor.instance.songPosition - Conductor.instance.combinedOffset);
    if (possible <= 0) return 0;
    return Math.min(1, game.songScore / possible);
  }

  /**
   * Called by `Countdown` when the countdown is about to begin (after any cutscene).
   * @return true if the countdown must wait: it starts later, at the same instant on both devices.
   */
  public function holdCountdown():Bool
  {
    if (countdownReleased) return false;
    requestStart();
    return true;
  }

  // ---------------------------------------------------------------------------
  // Local player events
  // ---------------------------------------------------------------------------

  public function onLocalHit(note:NoteSprite, noteDiff:Float, judgement:String):Void
  {
    if (note.noteData == null || mode != Versus) return;
    send('HIT', [note.noteData.time, note.noteData.getDirection(), Math.round(noteDiff), judgement]);
  }

  public function onLocalMiss(note:NoteSprite):Void
  {
    if (note.noteData == null || mode != Versus) return;
    send('MISS', [note.noteData.time, note.noteData.getDirection()]);
  }

  public function onLocalHoldDrop(holdNote:SustainTrail):Void
  {
    if (holdNote.noteData == null || mode != Versus) return;
    send('HOLDDROP', [holdNote.noteData.time, holdNote.noteData.getDirection()]);
  }

  public function onLocalPress(dir:NoteDirection):Void
  {
    if (mode != Versus) return;
    send('PRESS', [(dir : Int)]);
  }

  public function onLocalRelease(dir:NoteDirection):Void
  {
    if (mode != Versus) return;
    send('RELEASE', [(dir : Int)]);
  }

  /**
   * Pausing would desync the other player, so the pause button asks to leave the match instead.
   */
  public function onPausePressed():Void
  {
    if (finished || isRepeatPress()) return;

    if (leaveConfirmTimer > 0)
    {
      leaveMatch();
      return;
    }

    leaveConfirmTimer = LEAVE_CONFIRM_TIME;
    #if mobile
    showToast('Multiplayer can\'t be paused.\nTap pause again to leave the match.', LEAVE_CONFIRM_TIME);
    #else
    showToast('Multiplayer can\'t be paused.\nPress pause again to leave the match.', LEAVE_CONFIRM_TIME);
    #end
  }

  // ---------------------------------------------------------------------------
  // Skip voting
  // ---------------------------------------------------------------------------

  /**
   * The local player pressed skip during a cutscene. Votes to skip, or takes the vote back if already cast.
   * Video cutscenes and dialogue get here through the pause button; song scripts with their own skip call this too.
   * @param skip Skips this device's cutscene. Called once both players agree.
   */
  public function voteSkipCutscene(skip:Void->Void):Void
  {
    // Scripts check their skip key every frame, so ignore presses when no cutscene is playing.
    if (finished || !isWatchingCutscene() || isRepeatPress()) return;

    var phase:Null<String> = getSkipPhase();
    if (phase == null)
    {
      // Not in a part of the match where the other player matters.
      skip();
      return;
    }

    if (localSkipVote == phase)
    {
      clearLocalVote(true);
      return;
    }

    localSkipVote = phase;
    pendingSkip = skip;
    send('SKIPVOTE', [phase, 1]);
    checkSkipVote();
  }

  /**
   * Which cutscene a skip vote would be about. Both players are at the same point of the match for each one.
   */
  function getSkipPhase():Null<String>
  {
    if (finished) return null;
    if (!countdownReleased) return localReady ? null : 'start';
    return finishing ? 'end' : 'mid';
  }

  /**
   * Whether the other side agrees to skip this phase's cutscene, by voting or by already being past it.
   */
  function remoteAgrees(phase:String):Bool
  {
    if (remoteIsCpu) return true;
    if (remoteSkipVote == phase) return true;
    return remoteIsPastCutscene(phase);
  }

  function remoteIsPastCutscene(phase:String):Bool
  {
    if (remoteIsCpu) return false;
    return (phase == 'start' && remoteReady) || (phase == 'end' && remoteEnded);
  }

  function checkSkipVote():Void
  {
    if (localSkipVote == null || pendingSkip == null) return;
    if (localSkipVote != getSkipPhase())
    {
      clearLocalVote(false);
      return;
    }
    if (!remoteAgrees(localSkipVote)) return;

    var skip:Void->Void = pendingSkip;
    localSkipVote = null;
    pendingSkip = null;
    remoteSkipVote = null;
    skipHintTimer = 0;
    skip();
  }

  function clearLocalVote(tellRemote:Bool):Void
  {
    if (tellRemote && localSkipVote != null) send('SKIPVOTE', [localSkipVote, 0]);
    localSkipVote = null;
    pendingSkip = null;
  }

  public function isWatchingCutscene():Bool
  {
    return game.isInCutscene || VideoCutscene.isPlaying() || game.currentConversation != null;
  }

  function createVotePanel():Void
  {
    // On the cutscene camera, since cutscenes hide the HUD. Drawn over videos and dialogue.
    votePanelBg = new FlxSprite().makeGraphic(1, 1, FlxColor.BLACK);
    votePanelBg.alpha = 0.6;
    votePanelBg.cameras = [game.camCutscene];
    votePanelBg.zIndex = 2000000;
    votePanelBg.visible = false;
    game.add(votePanelBg);

    votePanel = new FlxText(0, 0, 760, '', 24);
    votePanel.setFormat(Paths.font('vcr.ttf'), 24, FlxColor.WHITE, CENTER, OUTLINE, FlxColor.BLACK);
    votePanel.borderSize = 2;
    votePanel.cameras = [game.camCutscene];
    votePanel.zIndex = 2000001;
    votePanel.visible = false;
    game.add(votePanel);
  }

  /**
   * The button that skips the current cutscene, for the panel's hints.
   */
  function skipButtonName():String
  {
    #if mobile
    return 'Tap pause';
    #else
    var token:String = (VideoCutscene.isPlaying() || game.currentConversation != null) ? 'PAUSE' : 'CUTSCENE_ADVANCE';
    var key:String = '';
    try
    {
      key = game.controls.getDialogueNameFromToken(token, true);
    }
    catch (_:Dynamic) {}
    return key.length > 0 ? 'Press [$key]' : 'Press skip';
    #end
  }

  function updateVotePanel(elapsed:Float):Void
  {
    if (votePanel == null || votePanelBg == null) return;

    var phase:Null<String> = getSkipPhase();
    var watching:Bool = phase != null && isWatchingCutscene();

    // A short hint when a cutscene starts, so both players know skipping is a vote.
    if (watching && !wasWatchingCutscene && !remoteIsCpu) skipHintTimer = 4;
    if (!watching && wasWatchingCutscene)
    {
      // The cutscene ended on its own: old votes shouldn't carry over to the next one.
      clearLocalVote(true);
      remoteSkipVote = null;
      skipHintTimer = 0;
    }
    wasWatchingCutscene = watching;
    if (skipHintTimer > 0) skipHintTimer -= elapsed;

    var text:String = '';
    if (watching)
    {
      var name:String = remoteName;
      var localVoted:Bool = localSkipVote == phase;
      var remoteVoted:Bool = remoteSkipVote == phase;
      var button:String = skipButtonName();

      if (localVoted)
      {
        text = 'SKIP VOTE  1/2\nYou voted to skip. Waiting for $name...\n($button again to take it back)';
      }
      else if (remoteVoted)
      {
        text = 'SKIP VOTE  1/2\n$name wants to skip this cutscene.\n$button to agree.';
      }
      else if (remoteIsPastCutscene(phase))
      {
        text = '$name is waiting for you.\n$button to skip.';
      }
      else if (skipHintTimer > 0)
      {
        text = remoteIsCpu ? '' : 'Skipping needs both players.\n$button to vote to skip.';
      }
    }

    var show:Bool = text.length > 0;
    if (show && !votePanel.visible) game.refresh(); // Stay on top of whatever the cutscene added.
    votePanel.visible = show;
    votePanelBg.visible = show;
    if (!show) return;

    if (votePanel.text != text)
    {
      votePanel.text = text;
      votePanel.x = (FlxG.width - votePanel.width) / 2;
      votePanel.y = FlxG.height - votePanel.height - 110;
      votePanelBg.setGraphicSize(Std.int(votePanel.width + 40), Std.int(votePanel.height + 20));
      votePanelBg.updateHitbox();
      votePanelBg.x = votePanel.x - 20;
      votePanelBg.y = votePanel.y - 10;
    }
  }

  function isRepeatPress():Bool
  {
    var now:Float = NetSession_now();
    var repeat:Bool = now - lastPausePressAt < PRESS_DEBOUNCE_MS;
    lastPausePressAt = now;
    return repeat;
  }

  /**
   * The song just ended (an ending cutscene may play before `onSongEnd`).
   * Tells the other player, so their results screen waits for ours.
   */
  public function onSongFinishing():Void
  {
    if (finishing) return;
    finishing = true;
    send('FINISHING');
  }

  /**
   * A random seed shared by both players for this match. Song scripts use it for random cutscene outcomes.
   */
  public function getMatchSeed():Int
  {
    #if sys
    return MultiplayerFlow.matchSeed;
    #else
    return 1;
    #end
  }

  /**
   * This player is ready for the countdown. Starts it once the other player is too.
   */
  function requestStart():Void
  {
    if (localReady) return;
    localReady = true;

    if (remoteIsCpu)
    {
      startAtLocal = NetSession_now();
      return;
    }

    showStatus('Waiting for $remoteName...');
    send('READY');
    if (isHost) tryScheduleStart();
  }

  /**
   * Called when the song ends. Sends final numbers and moves to the versus results.
   */
  public function onSongEnd():Void
  {
    if (finished) return;
    finished = true;

    var tallies = Highscore.tallies;
    #if sys
    var result:MatchResult = {
      name: 'You',
      score: Std.int(game.songScore),
      sick: tallies.sick,
      good: tallies.good,
      bad: tallies.bad,
      shit: tallies.shit,
      missed: tallies.missed,
      maxCombo: tallies.maxCombo,
      totalNotesHit: tallies.totalNotesHit,
      totalNotes: tallies.totalNotes,
      maxScore: Math.round(maxPossibleScore)
    };
    send('END', MultiplayerFlow.encodeResult(result));

    var opponentWasCpu:Bool = remoteIsCpu;
    var name:String = remoteName;
    var resultMode:MatchMode = mode;
    var resultSide:MatchSide = localSide;
    FlxG.switchState(() -> new MultiplayerResultsState(result, name, opponentWasCpu, resultMode, resultSide));
    #end
  }

  function leaveMatch():Void
  {
    finished = true;
    send('LEAVEMATCH');

    FlxG.sound.music?.stop();
    game.vocals?.stop();

    #if sys
    FlxG.switchState(() -> new MultiplayerMenuState());
    #end
  }

  // ---------------------------------------------------------------------------
  // Frame update
  // ---------------------------------------------------------------------------

  public function update(elapsed:Float):Void
  {
    if (leaveConfirmTimer > 0) leaveConfirmTimer -= elapsed;

    if (toastTimer > 0)
    {
      toastTimer -= elapsed;
      if (toastTimer <= 0 && statusText != null) statusText.visible = false;
    }

    // Start the held countdown on the agreed instant.
    if (!countdownReleased && localReady && startAtLocal >= 0 && NetSession_now() >= startAtLocal) releaseCountdown();

    updateTags(elapsed);
    checkSkipVote();
    updateVotePanel(elapsed);

    if (remoteIsCpu || finished)
    {
      if (musicNudge != 0) setMusicNudge(0);
      return;
    }

    updateMusicSync();

    if (mode == Versus)
    {
      applyPendingHits();
      cleanUpStaleRemoteNotes();
    }

    statTimer += elapsed;
    if (statTimer >= STAT_INTERVAL)
    {
      statTimer = 0;
      sendStat();
    }
  }

  function releaseCountdown():Void
  {
    countdownReleased = true;
    startAuthorized = true;
    if (toastTimer <= 0 && statusText != null) statusText.visible = false;

    // The COUNTDOWN_START event already went to scripts when the countdown was first asked for.
    Countdown.beginCountdown();
    countdownStartPosition = Conductor.instance.songPosition;

    game.isInCutscene = false;
    game.camHUD.visible = true;
  }

  function applyPendingHits():Void
  {
    if (pendingHits.length == 0) return;

    var position:Float = Conductor.instance.songPosition;
    var i:Int = 0;
    while (i < pendingHits.length)
    {
      var hit:PendingRemoteHit = pendingHits[i];

      // Wait until the note is as close to the strumline as it was when the other player hit it.
      if (position < hit.applyAt && !game.startingSong)
      {
        i++;
        continue;
      }

      var note:Null<NoteSprite> = findRemoteNote(hit.time, hit.dir);
      if (note != null)
      {
        applyRemoteHit(note, hit.judgement);
        pendingHits.splice(i, 1);
      }
      else if (position > hit.time + 1500)
      {
        pendingHits.splice(i, 1);
      }
      else
      {
        i++;
      }
    }
  }

  /**
   * Safety net in case an event never arrives: notes far past the strumline are let go.
   */
  function cleanUpStaleRemoteNotes():Void
  {
    var remote:Strumline = game.opponentStrumline;
    if (remote.notes?.members == null) return;

    var position:Float = Conductor.instance.songPosition;
    for (note in remote.notes.members)
    {
      if (note == null || !note.alive || note.hasBeenHit || note.handledMiss) continue;
      if (position > note.strumTime + 2500)
      {
        note.hasMissed = true;
        note.handledMiss = true;
        if (note.holdNoteSprite != null) note.holdNoteSprite.missedNote = true;
      }
    }
  }

  function sendStat():Void
  {
    var playing:Bool = !game.startingSong && (FlxG.sound.music?.playing ?? false) && !Math.isNaN(localOrigin);
    // Score updates may be dropped (the next one replaces them), but the guest's health changes add up,
    // so those go on the reliable channel.
    if (isGuest && pendingHealthDelta != 0)
    {
      send('HP', [pendingHealthDelta]);
      pendingHealthDelta = 0;
    }
    var healthField:Float = (isHost && mode == Versus) ? game.health : 0;

    sendLatest('STAT', [
      Std.int(game.songScore),
      Highscore.tallies.missed,
      playing ? Math.round(localOrigin * 10) / 10 : 0,
      Math.round(sharedNow()),
      playing ? 1 : 0,
      healthField,
      Math.round(getPerformance() * 100000) / 100000
    ]);
  }

  // ---------------------------------------------------------------------------
  // Network events
  // ---------------------------------------------------------------------------

  #if sys
  function onMessage(message:NetMessage):Void
  {
    // When both play Boyfriend, the other player's notes aren't shown anywhere.
    if (mode != Versus)
    {
      switch (message.type)
      {
        case 'HIT' | 'MISS' | 'HOLDDROP' | 'PRESS' | 'RELEASE' | 'HP':
          return;
        default:
      }
    }

    switch (message.type)
    {
      case 'READY':
        remoteReady = true;
        if (isHost) tryScheduleStart();

      case 'START':
        if (isGuest && startAtLocal < 0) startAtLocal = NetSession.instance.toLocalTime(message.float(0));

      case 'HIT':
        var time:Float = message.float(0);
        pendingHits.push(
          {
            time: time,
            dir: message.int(1),
            applyAt: time + message.float(2),
            judgement: message.str(3, 'good')
          });

      case 'MISS':
        onRemoteMiss(message.float(0), message.int(1));

      case 'HOLDDROP':
        onRemoteHoldDrop(message.float(0), message.int(1));

      case 'PRESS':
        onRemotePress(message.int(0));

      case 'RELEASE':
        onRemoteRelease(message.int(0));

      case 'STAT':
        onRemoteStat(message);

      case 'HP':
        // The guest's own health changes, already signed from Boyfriend's side.
        if (isHost) game.health += message.float(0);

      case 'LEAVEMATCH':
        switchRemoteToCpu('$remoteName left the match. The CPU takes over.');

      case 'SKIPVOTE':
        var phase:String = message.str(0);
        if (message.int(1) == 1) remoteSkipVote = phase;
        else if (remoteSkipVote == phase) remoteSkipVote = null;
        checkSkipVote();

      case 'FINISHING' | 'END':
        if (message.type == 'END') remoteEnded = true;
        checkSkipVote();
        // A script ended their song before it started (a cutscene outcome, for example).
        // Don't keep waiting for them at the countdown.
        if (!countdownReleased) switchRemoteToCpu('$remoteName\'s song ended early.\nThe CPU takes over.');

      case 'NOSONG':
        switchRemoteToCpu('$remoteName doesn\'t have this song installed.\nPlaying against the CPU.');

      default:
    }
  }

  function onDisconnected(reason:String):Void
  {
    switchRemoteToCpu('Lost connection to $remoteName.\nThe CPU takes over.');
  }
  #end

  function tryScheduleStart():Void
  {
    if (!isHost || !localReady || !remoteReady || startAtLocal >= 0) return;

    var startShared:Float = sharedNow() + START_DELAY_MS;
    send('START', [Math.round(startShared)]);
    startAtLocal = startShared;
  }

  function switchRemoteToCpu(message:String):Void
  {
    if (remoteIsCpu || finished) return;
    remoteIsCpu = true;
    pendingHits = [];
    if (musicNudge != 0) setMusicNudge(0);

    var remote:Strumline = game.opponentStrumline;
    for (dir in 0...4)
    {
      remoteHeld[dir] = false;
      remote.releaseKey(dir);
    }

    // If we were still waiting for them, start now.
    if (localReady && startAtLocal < 0) startAtLocal = NetSession_now();

    updateTagText();
    tagTimer = Math.max(tagTimer, 2);
    showToast(message, 4);
  }

  function findRemoteNote(time:Float, dir:Int):Null<NoteSprite>
  {
    var remote:Strumline = game.opponentStrumline;
    if (remote.notes?.members == null) return null;

    for (note in remote.notes.members)
    {
      if (note == null || !note.alive || note.hasBeenHit || note.noteData == null) continue;
      if (Math.abs(note.noteData.time - time) < 1 && (note.noteData.getDirection() : Int) == dir) return note;
    }
    return null;
  }

  function applyRemoteHit(note:NoteSprite, judgement:String):Void
  {
    var remote:Strumline = game.opponentStrumline;
    var event:HitNoteScriptEvent = new HitNoteScriptEvent(note, 0.0, 0, judgement, false, 0, 0, judgement == 'sick');
    game.dispatchEvent(event);
    if (event.eventCanceled) return;

    if (game.vocals != null) game.vocals.opponentVolume = game.opponentVocalsVolume;

    remote.hitNote(note);
    if (event.doesNotesplash) remote.playNoteSplash(note.noteData.getDirection());
    if (note.holdNoteSprite != null) remote.playNoteHoldCover(note.holdNoteSprite);
  }

  function onRemoteMiss(time:Float, dir:Int):Void
  {
    var note:Null<NoteSprite> = findRemoteNote(time, dir);
    if (note == null || note.handledMiss) return;

    note.hasMissed = true;
    note.handledMiss = true;
    note.mayHit = false;
    if (note.holdNoteSprite != null) note.holdNoteSprite.missedNote = true;

    var event:NoteScriptEvent = new NoteScriptEvent(NOTE_MISS, note, 0, 0, true);
    game.dispatchEvent(event);
    if (event.eventCanceled) return;

    if (game.vocals != null) game.vocals.opponentVolume = 0;
  }

  function onRemoteHoldDrop(time:Float, dir:Int):Void
  {
    var remote:Strumline = game.opponentStrumline;
    if (remote.holdNotes?.members == null) return;

    for (holdNote in remote.holdNotes.members)
    {
      if (holdNote == null || !holdNote.alive || holdNote.noteData == null) continue;
      if (Math.abs(holdNote.noteData.time - time) >= 1 || (holdNote.noteData.getDirection() : Int) != dir) continue;

      // PlayState's opponent hold-note loop plays the miss animation once it sees this.
      holdNote.missedNote = true;
      remote.playStatic(dir);
      if (game.vocals != null) game.vocals.opponentVolume = 0;
      return;
    }
  }

  function onRemotePress(dir:Int):Void
  {
    if (dir < 0 || dir > 3) return;
    var remote:Strumline = game.opponentStrumline;
    if (!remoteHeld[dir]) remote.pressKey(dir, REMOTE_KEY);
    remoteHeld[dir] = true;
    if (!remote.isConfirm(dir)) remote.playPress(dir);
  }

  function onRemoteRelease(dir:Int):Void
  {
    if (dir < 0 || dir > 3) return;
    var remote:Strumline = game.opponentStrumline;
    remoteHeld[dir] = false;
    remote.releaseKey(dir, REMOTE_KEY);
    if (!remote.isConfirm(dir)) remote.playStatic(dir);
  }

  #if sys
  function onRemoteStat(message:NetMessage):Void
  {
    var remoteOrigin:Float = message.float(2);
    var sentAtShared:Float = message.float(3);
    var remotePlaying:Bool = message.int(4) == 1;
    var healthField:Float = message.float(5);

    // Score updates can arrive out of order. Only the newest one counts.
    if (sentAtShared < lastStatSharedTime) return;
    lastStatSharedTime = sentAtShared;
    remoteScore = message.float(0);
    remoteMisses = message.int(1);
    remotePerformance = message.float(6);

    if (isGuest)
    {
      // The host owns the bar. Keep our not-yet-sent changes on top so it doesn't jitter.
      if (mode == Versus) game.health = healthField + pendingHealthDelta;
      hostOrigin = remotePlaying ? remoteOrigin : Math.NaN;
      hostOriginAt = NetSession_now();
    }
  }
  #end

  // ---------------------------------------------------------------------------
  // Music sync
  //
  // Each device works out its "music origin": the instant on the shared clock when its music was at 0ms.
  // Two devices playing in step have the same origin, so comparing origins gives the drift without
  // caring how long the message took to arrive or when in the frame it was read. The origin is the median
  // of about a second of per-frame estimates, because the music clock on some devices only moves in steps.
  //
  // The host is the reference. The guest removes small drift by playing up to 1.5% faster or slower
  // (inaudible for the few seconds it takes), and only seeks when the drift is too big for that.
  // Both devices measure the raw music clock, not the smoothed song position the notes use, so differences
  // in frame rate don't count as drift.
  // ---------------------------------------------------------------------------

  /**
   * Where the music should start, so a frame of lateness in noticing the countdown ended doesn't put this
   * device behind the other. The countdown runs on the shared clock, so this is the same on both.
   */
  public function getSongStartPosition(startTimestamp:Float):Float
  {
    var position:Null<Float> = getCountdownPosition();
    if (position == null) return startTimestamp;
    var musicPosition:Float = position - Conductor.instance.combinedOffset;
    return Math.max(startTimestamp, Math.min(startTimestamp + 500, musicPosition));
  }

  function updateMusicSync():Void
  {
    var music = FlxG.sound.music;
    if (game.startingSong || music == null || !music.playing)
    {
      clearOriginSamples();
      if (musicNudge != 0) setMusicNudge(0);
      bigDriftSince = -1;
      return;
    }

    var rate:Float = game.playbackRate;
    addOriginSample(sharedNow() - music.time / rate);
    if (!isGuest) return;

    var now:Float = NetSession_now();
    if (Math.isNaN(localOrigin) || Math.isNaN(hostOrigin) || now - hostOriginAt > HOST_ORIGIN_STALE_MS)
    {
      if (musicNudge != 0) setMusicNudge(0);
      bigDriftSince = -1;
      return;
    }

    // Positive: this device's music is ahead of the host's.
    var drift:Float = (hostOrigin - localOrigin) * rate;
    musicDrift = drift;
    var absDrift:Float = Math.abs(drift);

    if (absDrift > SEEK_LIMIT_MS)
    {
      // Only seek on drift that sticks around: a hiccup on one device shouldn't cause an audible skip.
      if (bigDriftSince < 0) bigDriftSince = now;
      if (now - bigDriftSince >= SEEK_AFTER_MS && now - lastResyncAt >= RESYNC_COOLDOWN_MS)
      {
        var expected:Float = (sharedNow() - hostOrigin) * rate;
        if (expected >= 0 && expected < music.length - 1000)
        {
          seekMusic(expected, drift);
          return;
        }
      }
    }
    else
    {
      bigDriftSince = -1;
    }

    var target:Float = musicNudge;
    if (absDrift < SYNC_SETTLED_MS)
    {
      target = 0;
    }
    else if (absDrift > SYNC_DEADBAND_MS || musicNudge != 0)
    {
      target = Math.max(-MAX_NUDGE, Math.min(MAX_NUDGE, -drift / NUDGE_TIME_CONSTANT_MS));
      // Steps of 0.05%, so the speed isn't changed every frame.
      target = Math.round(target * 2000) / 2000;
    }
    if (target != musicNudge) setMusicNudge(target);
  }

  function addOriginSample(origin:Float):Void
  {
    if (originSamples.length < ORIGIN_SAMPLES)
    {
      originSamples.push(origin);
    }
    else
    {
      originSamples[originSampleIndex] = origin;
      originSampleIndex = (originSampleIndex + 1) % ORIGIN_SAMPLES;
    }

    // Too few samples right after the music starts or seeks: the first ones are the least reliable.
    if (originSamples.length < 15)
    {
      localOrigin = Math.NaN;
      return;
    }
    var sorted:Array<Float> = originSamples.copy();
    sorted.sort((a, b) -> a < b ? -1 : (a > b ? 1 : 0));
    localOrigin = sorted[sorted.length >> 1];
  }

  function clearOriginSamples():Void
  {
    if (originSamples.length > 0) originSamples = [];
    originSampleIndex = 0;
    localOrigin = Math.NaN;
  }

  /**
   * Play the song (music and vocals together) a little faster or slower than normal.
   */
  function setMusicNudge(nudge:Float):Void
  {
    musicNudge = nudge;
    var pitch:Float = game.playbackRate * (1 + nudge);
    if (FlxG.sound.music != null) FlxG.sound.music.pitch = pitch;
    // Set each track directly: the group's own setter logs every change.
    game.vocals?.forEachAlive(sound -> sound.pitch = pitch);
  }

  function seekMusic(expected:Float, drift:Float):Void
  {
    var music = FlxG.sound.music;
    if (music == null) return;

    trace('[LAN] Music drifted ${Math.round(drift)}ms from the host, resyncing to ${Math.round(expected)}ms');
    lastResyncAt = NetSession_now();
    bigDriftSince = -1;
    setMusicNudge(0);

    music.pause();
    game.vocals?.pause();

    music.time = expected;
    music.play(false, expected);
    if (game.vocals != null)
    {
      game.vocals.time = expected;
      game.vocals.play(false, expected);
    }

    Conductor.instance.update(expected + Conductor.instance.combinedOffset, false);
    clearOriginSamples();
  }

  // ---------------------------------------------------------------------------
  // Text on screen
  // ---------------------------------------------------------------------------

  function showStatus(text:String):Void
  {
    if (statusText == null) return;
    statusText.text = text;
    statusText.visible = true;
    toastTimer = 0;
  }

  function showToast(text:String, duration:Float):Void
  {
    if (statusText == null) return;
    statusText.text = text;
    statusText.visible = true;
    toastTimer = duration;
  }

  // ---------------------------------------------------------------------------
  // Network wrappers (no-ops on targets without sockets)
  // ---------------------------------------------------------------------------

  function send(type:String, ?args:Array<Dynamic>):Void
  {
    #if sys
    if (!remoteIsCpu || type == 'END' || type == 'LEAVEMATCH') NetSession.instance.send(type, args);
    #end
  }

  function sendLatest(type:String, ?args:Array<Dynamic>):Void
  {
    #if sys
    if (!remoteIsCpu) NetSession.instance.sendLatest(type, args);
    #end
  }

  static inline function NetSession_now():Float
  {
    return haxe.Timer.stamp() * 1000.0;
  }

  inline function sharedNow():Float
  {
    #if sys
    return NetSession.instance.sharedNow();
    #else
    return NetSession_now();
    #end
  }
}
