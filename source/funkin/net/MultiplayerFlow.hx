package funkin.net;

#if sys
import flixel.util.FlxSignal;
import funkin.data.song.SongRegistry;
import funkin.net.MatchSettings.MatchMode;
import funkin.net.MatchSettings.MatchSide;
import funkin.play.PlayState.PlayStateParams;
import funkin.play.PlayStatePlaylist;
import funkin.play.song.Song;
import funkin.ui.transition.LoadingState;

/**
 * Final numbers for one player, sent at the end of a match.
 */
typedef MatchResult =
{
  name:String,
  score:Int,
  sick:Int,
  good:Int,
  bad:Int,
  shit:Int,
  missed:Int,
  maxCombo:Int,
  totalNotesHit:Int,
  totalNotes:Int,

  /**
   * The most score this player's side of the chart could give. Versus is decided by score over this,
   * so the side with more notes doesn't win just for having more notes.
   */
  maxScore:Int
}

/**
 * Multiplayer handling that doesn't belong to any one screen:
 * the lobby settings (mode and sides), the guest following the host into songs,
 * and match results arriving between screens.
 *
 * The host owns the lobby settings. Either player can change them: the guest asks the host (`LOBBYREQ`),
 * and the host applies the change and sends the result back (`LOBBY`).
 */
class MultiplayerFlow
{
  /**
   * Songs whose scripts only work with one player side (Blazin hides the opponent's notes, for example).
   * Matches on these always use `BothBoyfriend`. Charts with almost no notes on one side count too.
   */
  static final SOLO_SONGS:Array<String> = ['blazin', 'spaghetti'];

  /**
   * The mode picked in the lobby.
   */
  public static var lobbyMode(default, null):MatchMode = Versus;

  /**
   * The side the host plays in Versus, as picked in the lobby. The guest plays the other one.
   */
  public static var lobbyHostSide(default, null):MatchSide = Boyfriend;

  /**
   * Fires when the lobby settings change, from either player.
   */
  public static final onLobbyChanged:FlxSignal = new FlxSignal();

  /**
   * The mode of the current match. Can differ from the lobby's for songs made for one player.
   */
  public static var matchMode(default, null):MatchMode = Versus;

  /**
   * The side the host plays in the current match.
   */
  public static var matchHostSide(default, null):MatchSide = Boyfriend;

  /**
   * The lobby asked for Versus, but this song only works with one player side.
   */
  public static var matchIsSoloSong(default, null):Bool = false;

  /**
   * A random seed both players share for the current match, so song scripts that roll dice
   * (like the Pico Mix Philly cutscene) can pick the same outcome on both devices.
   */
  public static var matchSeed(default, null):Int = 0;

  /**
   * The other player's song ended and they may be watching an ending cutscene before their results arrive.
   */
  public static var remoteFinishing:Bool = false;

  /**
   * The other player's results for the current match, once they arrive.
   */
  public static var remoteResult:Null<MatchResult> = null;

  /**
   * Set when the other player finished or left the current match.
   */
  public static var remoteLeftMatch:Bool = false;

  /**
   * The other player finished loading the current song.
   * Kept here because it can arrive before our own PlayState exists.
   */
  public static var remoteReady:Bool = false;

  /**
   * The guest doesn't have the song the host picked.
   */
  public static var remoteMissingSong:Bool = false;

  /**
   * A message for the multiplayer lobby to show, like why a song couldn't start.
   */
  public static var notice:String = '';

  static var initialized:Bool = false;

  public static function init(session:NetSession):Void
  {
    if (initialized) return;
    initialized = true;

    session.onMessage.add(onMessage);
    session.onConnected.add(onConnected);
  }

  /**
   * The side this device plays in Versus, from the lobby settings.
   */
  public static function lobbyLocalSide():MatchSide
  {
    return NetSession.instance.isGuest ? lobbyHostSide.other() : lobbyHostSide;
  }

  /**
   * Change the lobby settings. Either player may call this.
   * @param localSide The side this device wants to play in Versus.
   */
  public static function setLobby(mode:MatchMode, localSide:MatchSide):Void
  {
    var session:NetSession = NetSession.instance;
    var hostSide:MatchSide = session.isGuest ? localSide.other() : localSide;

    // Shown right away on this device. The guest's copy is replaced by whatever the host answers.
    applyLobby(mode, hostSide);

    if (session.isGuest) session.send('LOBBYREQ', [(mode : Int), (hostSide : Int)]);
    else
      sendLobby();
  }

  static function applyLobby(mode:MatchMode, hostSide:MatchSide):Void
  {
    if (mode != Versus && mode != BothBoyfriend) mode = Versus;
    if (hostSide != Boyfriend && hostSide != Opponent) hostSide = Boyfriend;
    if (mode == lobbyMode && hostSide == lobbyHostSide) return;
    lobbyMode = mode;
    lobbyHostSide = hostSide;
    onLobbyChanged.dispatch();
  }

  static function sendLobby():Void
  {
    if (NetSession.instance.isHost) NetSession.instance.send('LOBBY', [(lobbyMode : Int), (lobbyHostSide : Int)]);
  }

  static function onConnected():Void
  {
    // The host's settings win; tell the new guest what they are.
    sendLobby();
  }

  /**
   * Whether this chart needs to be played with `BothBoyfriend`, because the song is made for one player.
   */
  public static function isSoloSong(song:Song, difficulty:String, variation:String):Bool
  {
    if (SOLO_SONGS.contains(song.id)) return true;

    var chart = song.getDifficulty(difficulty, variation);
    if (chart == null || chart.notes == null) return false;

    var playerNotes:Int = 0;
    var opponentNotes:Int = 0;
    for (note in chart.notes)
    {
      switch (note.getStrumlineIndex())
      {
        case 0:
          playerNotes++;
        case 1:
          opponentNotes++;
        default:
      }
    }

    // One side has (next to) nothing to play.
    return playerNotes < opponentNotes * 0.2 || opponentNotes < playerNotes * 0.2;
  }

  static function setMatch(mode:MatchMode, hostSide:MatchSide, soloSong:Bool, seed:Int):Void
  {
    matchSeed = seed;
    matchMode = mode;
    matchHostSide = hostSide;
    matchIsSoloSong = soloSong;
  }

  /**
   * Host only: tell the guest which song to load, then load it.
   */
  public static function hostStartSong(params:PlayStateParams, ?levelId:String):Void
  {
    resetMatch();

    var difficulty:String = params.targetDifficulty ?? Constants.DEFAULT_DIFFICULTY;
    var variation:String = params.targetVariation ?? Constants.DEFAULT_VARIATION;

    var solo:Bool = lobbyMode == Versus && isSoloSong(params.targetSong, difficulty, variation);
    setMatch(solo ? BothBoyfriend : lobbyMode, lobbyHostSide, solo, FlxG.random.int(1, 0x7FFFFFFE));

    NetSession.instance.send('SONG', [
      params.targetSong.id,
      difficulty,
      variation,
      params.targetInstrumental ?? '',
      levelId ?? '',
      (matchMode : Int),
      (matchHostSide : Int),
      matchIsSoloSong ? 1 : 0,
      matchSeed
    ]);
  }

  public static function resetMatch():Void
  {
    remoteResult = null;
    remoteLeftMatch = false;
    remoteReady = false;
    remoteMissingSong = false;
    remoteFinishing = false;
  }

  static function onMessage(message:NetMessage):Void
  {
    switch (message.type)
    {
      case 'SONG':
        if (NetSession.instance.isGuest) guestStartSong(message);

      case 'LOBBY':
        if (NetSession.instance.isGuest) applyLobby(message.int(0), message.int(1));

      case 'LOBBYREQ':
        if (NetSession.instance.isHost)
        {
          applyLobby(message.int(0), message.int(1));
          // Always answer, so the guest ends up with the host's view even if nothing changed.
          sendLobby();
        }

      case 'END':
        remoteResult = parseResult(message);

      case 'LEAVEMATCH':
        remoteLeftMatch = true;

      case 'FINISHING':
        remoteFinishing = true;

      case 'READY':
        remoteReady = true;

      case 'NOSONG':
        remoteMissingSong = true;

      default:
    }
  }

  static function guestStartSong(message:NetMessage):Void
  {
    var songId:String = message.str(0);
    var difficulty:String = message.str(1, Constants.DEFAULT_DIFFICULTY);
    var variation:String = message.str(2, Constants.DEFAULT_VARIATION);
    var instrumental:String = message.str(3);
    var levelId:String = message.str(4);

    resetMatch();
    setMatch(message.int(5, Versus), message.int(6, Boyfriend), message.int(7) == 1, message.int(8, 1));

    var song:Null<Song> = SongRegistry.instance.fetchEntry(songId, {variation: variation});
    if (song == null || song.getDifficulty(difficulty, variation) == null)
    {
      trace('[LAN] Host picked a song we don\'t have: $songId ($difficulty, $variation)');
      notice = 'The host picked "$songId", which isn\'t available here. Multiplayer only uses the base game\'s songs.';
      NetSession.instance.send('NOSONG', [songId]);
      return;
    }

    notice = '';
    PlayStatePlaylist.isStoryMode = false;
    PlayStatePlaylist.campaignId = levelId.length > 0 ? levelId : null;
    if (levelId.length > 0) Paths.setCurrentLevel(levelId);

    LoadingState.loadPlayState(
      {
        targetSong: song,
        targetDifficulty: difficulty,
        targetVariation: variation,
        targetInstrumental: instrumental.length > 0 ? instrumental : null,
        practiceMode: false,
        botPlayMode: false,
        minimalMode: false,
        multiplayer: true
      }, true);
  }

  public static function encodeResult(result:MatchResult):Array<Dynamic>
  {
    return [
      result.score,
      result.sick,
      result.good,
      result.bad,
      result.shit,
      result.missed,
      result.maxCombo,
      result.totalNotesHit,
      result.totalNotes,
      result.maxScore
    ];
  }

  static function parseResult(message:NetMessage):MatchResult
  {
    return {
      name: NetSession.instance.remoteName,
      score: message.int(0),
      sick: message.int(1),
      good: message.int(2),
      bad: message.int(3),
      shit: message.int(4),
      missed: message.int(5),
      maxCombo: message.int(6),
      totalNotesHit: message.int(7),
      totalNotes: message.int(8),
      maxScore: message.int(9)
    };
  }
}
#end
