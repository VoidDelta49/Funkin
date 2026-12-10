package funkin.ui.multiplayer;

#if sys
import flixel.FlxSprite;
import flixel.text.FlxText;
import flixel.util.FlxColor;
import flixel.util.FlxStringUtil;
import funkin.audio.FunkinSound;
import funkin.net.MatchSettings.MatchMode;
import funkin.net.MatchSettings.MatchSide;
import funkin.graphics.FunkinCamera;
import funkin.net.MultiplayerFlow;
import funkin.net.NetSession;
import funkin.ui.MusicBeatState;
import funkin.util.TouchUtil;

/**
 * Side-by-side results after a LAN match.
 * In Versus each player's column sits on the side of the screen they sang on (opponent left, Boyfriend right).
 */
class MultiplayerResultsState extends MusicBeatState
{
  static inline final WAIT_FOR_REMOTE_SEC:Float = 15;

  /**
   * How long to wait once the other player's song has ended, while they watch an ending cutscene.
   */
  static inline final WAIT_FOR_ENDING_SEC:Float = 120;

  var local:MatchResult;
  var remoteName:String;
  var opponentWasCpu:Bool;
  var mode:MatchMode;
  var localSide:MatchSide;

  var verdictText:FlxText;
  var localText:FlxText;
  var remoteText:FlxText;
  var continueText:FlxText;

  var waited:Float = 0;
  var remoteShown:Bool = false;
  var showedEndingWait:Bool = false;

  public function new(local:MatchResult, remoteName:String, opponentWasCpu:Bool, mode:MatchMode, localSide:MatchSide)
  {
    super();
    this.local = local;
    this.remoteName = remoteName;
    this.opponentWasCpu = opponentWasCpu;
    this.mode = mode;
    this.localSide = localSide;
  }

  /**
   * The heading over a player's column: their name and the side they sang.
   */
  function heading(name:String, isLocal:Bool):String
  {
    if (mode == BothBoyfriend) return '$name\n(Boyfriend)';
    var side:MatchSide = isLocal ? localSide : localSide.other();
    return '$name\n(${side.label()})';
  }

  override function create():Void
  {
    FlxG.cameras.reset(new FunkinCamera('multiplayerResults'));

    var bg:FlxSprite = new FlxSprite(Paths.image('menuDesat'));
    bg.color = 0xFF3B4F8F;
    bg.setGraphicSize(Std.int(FlxG.width * 1.1));
    bg.updateHitbox();
    bg.screenCenter();
    add(bg);

    verdictText = makeText(0, 50, FlxG.width, 72, CENTER);
    add(verdictText);

    var columnWidth:Int = Std.int(FlxG.width / 2) - 80;
    var leftX:Float = 60;
    var rightX:Float = FlxG.width / 2 + 20;
    // Match the stage in Versus: whoever sang the opponent is on the left.
    var localOnRight:Bool = mode == Versus && localSide == Boyfriend;
    localText = makeText(localOnRight ? rightX : leftX, 170, columnWidth, 26, CENTER);
    localText.color = 0xFFFFE066;
    add(localText);

    remoteText = makeText(localOnRight ? leftX : rightX, 170, columnWidth, 26, CENTER);
    add(remoteText);

    continueText = makeText(0, FlxG.height - 100, FlxG.width, 36, CENTER);
    continueText.text = #if mobile 'Tap to continue' #else 'Press ENTER to continue' #end;
    add(continueText);

    localText.text = describe(heading('You', true), local);
    remoteText.text = opponentWasCpu ? '$remoteName\n\nLeft the match.\n(The CPU played their side)' : '${heading(remoteName, false)}\n\nWaiting for their results...';
    verdictText.text = 'RESULTS';

    FunkinSound.playMusic('freakyMenu',
      {
        overrideExisting: true,
        restartTrack: false,
        persist: true
      });

    super.create();
    tryShowRemote();
  }

  override function update(elapsed:Float):Void
  {
    super.update(elapsed);

    waited += elapsed;
    if (!remoteShown) tryShowRemote();

    var backPressed:Bool = false;
    #if android
    backPressed = FlxG.android.justReleased.BACK;
    #end

    if (controls.ACCEPT_P || controls.BACK_P || backPressed || TouchUtil.pressAction())
    {
      FunkinSound.playOnce(Paths.sound('confirmMenu'));
      FlxG.switchState(() -> new MultiplayerMenuState());
    }
  }

  function tryShowRemote():Void
  {
    if (opponentWasCpu)
    {
      remoteShown = true;
      verdictText.text = 'SONG CLEARED';
      return;
    }

    var remote:Null<MatchResult> = MultiplayerFlow.remoteResult;
    if (remote == null)
    {
      var limit:Float = MultiplayerFlow.remoteFinishing ? WAIT_FOR_ENDING_SEC : WAIT_FOR_REMOTE_SEC;
      var gaveUp:Bool = waited > limit || !NetSession.instance.connected || MultiplayerFlow.remoteLeftMatch;
      if (!gaveUp && MultiplayerFlow.remoteFinishing && !showedEndingWait)
      {
        showedEndingWait = true;
        remoteText.text = '${heading(remoteName, false)}\n\nWatching the ending...';
      }
      if (gaveUp)
      {
        remoteShown = true;
        remoteText.text = '${heading(remoteName, false)}\n\nDidn\'t finish the song.';
        verdictText.text = 'YOU WIN!';
        verdictText.color = 0xFF9CFF9C;
      }
      return;
    }

    remoteShown = true;
    remoteText.text = describe(heading(remoteName, false), remote);

    var comparison:Int = compare(local, remote);
    if (comparison > 0)
    {
      verdictText.text = 'YOU WIN!';
      verdictText.color = 0xFF9CFF9C;
    }
    else if (comparison < 0)
    {
      verdictText.text = '${remoteName.toUpperCase()} WINS';
      verdictText.color = 0xFFFF9C9C;
    }
    else
    {
      verdictText.text = 'TIE!';
      verdictText.color = 0xFFFFE066;
    }
  }

  /**
   * Who did better: positive if `a`, negative if `b`, 0 for a tie.
   *
   * In Versus the players sang different charts, so raw scores aren't fair: the busier side scores more
   * just by having more notes. Each player is judged by their score over the most their side could give,
   * and raw score only breaks an exact tie. Both play Boyfriend is the same chart for both, so raw score decides.
   */
  function compare(a:MatchResult, b:MatchResult):Int
  {
    if (mode == Versus && a.maxScore > 0 && b.maxScore > 0)
    {
      // Compare to a hundredth of a percent, the precision shown on screen.
      var pa:Int = Math.round(performance(a) * 10000);
      var pb:Int = Math.round(performance(b) * 10000);
      if (pa != pb) return pa > pb ? 1 : -1;
    }
    return a.score > b.score ? 1 : (a.score < b.score ? -1 : 0);
  }

  static function performance(result:MatchResult):Float
  {
    return result.maxScore > 0 ? Math.max(0, result.score / result.maxScore) : 0;
  }

  function describe(name:String, result:MatchResult):String
  {
    var accuracy:Float = result.totalNotes > 0 ? (result.totalNotesHit / result.totalNotes) * 100 : 0;
    var performanceLine:String = (mode == Versus && result.maxScore > 0) ? 'Performance: ${Math.round(performance(result) * 10000) / 100}%\n' : '';
    return '$name\n\n'
      + performanceLine
      + 'Score: ${FlxStringUtil.formatMoney(result.score, false, true)}\n'
      + 'Notes hit: ${Math.round(accuracy * 10) / 10}%\n\n'
      + 'Sick: ${result.sick}\n'
      + 'Good: ${result.good}\n'
      + 'Bad: ${result.bad}\n'
      + 'Shit: ${result.shit}\n'
      + 'Missed: ${result.missed}\n\n'
      + 'Max combo: ${result.maxCombo}';
  }

  static function makeText(x:Float, y:Float, width:Int, size:Int, align:FlxTextAlign):FlxText
  {
    var text:FlxText = new FlxText(x, y, width, '', size);
    text.setFormat(Paths.font('vcr.ttf'), size, FlxColor.WHITE, align, OUTLINE, FlxColor.BLACK);
    text.borderSize = 2;
    return text;
  }
}
#end
