package funkin.ui.multiplayer;

#if sys
import flixel.FlxSprite;
import flixel.group.FlxGroup.FlxTypedGroup;
import flixel.text.FlxText;
import flixel.util.FlxColor;
import funkin.audio.FunkinSound;
import funkin.graphics.FunkinCamera;
import funkin.net.LanDiscovery;
import funkin.net.MatchSettings.MatchMode;
import funkin.net.MatchSettings.MatchSide;
import funkin.net.MultiplayerFlow;
import funkin.net.NetSession;
import funkin.net.NetUtil;
import funkin.ui.MusicBeatState;
import funkin.ui.freeplay.FreeplayState;
import funkin.ui.mainmenu.MainMenuState;
import funkin.util.TouchUtil;

private enum MenuScreen
{
  Home;
  Hosting;
  Browsing;
  ManualIP;
  Connecting;
  Lobby;
}

private typedef MenuButton =
{
  text:FlxText,
  callback:Void->Void
}

/**
 * Host or join a versus match on the local network.
 * Works with keyboard, controller, mouse and touch.
 */
class MultiplayerMenuState extends MusicBeatState
{
  static inline final BUTTON_SIZE:Int = 36;
  static inline final LOBBY_BUTTON_SIZE:Int = 32;
  static inline final KEYPAD_SIZE:Int = 44;

  static inline final CARD_WIDTH:Int = 420;
  static inline final CARD_HEIGHT:Int = 140;
  static inline final CARD_GAP:Int = 40;
  static inline final CARD_Y:Float = 172;

  static inline final COLOR_YOU:FlxColor = 0xFFFFE066;
  static inline final COLOR_THEM:FlxColor = 0xFF8FD3FF;
  static inline final COLOR_CPU:FlxColor = 0xFF8A8A8A;

  static var lastManualIP:String = '';

  var session:NetSession;
  var discovery:LanDiscovery = new LanDiscovery();

  var screen:MenuScreen = Home;
  var titleText:FlxText;
  var infoText:FlxText;
  var noticeText:FlxText;
  var buttonGroup:FlxTypedGroup<FlxText> = new FlxTypedGroup<FlxText>();
  var buttons:Array<MenuButton> = [];
  var selected:Int = 0;
  var columns:Int = 1;

  var manualIP:String = '';
  var hostListSignature:String = '';

  // Lobby: one card per side of the chart, laid out like the stage (opponent left, Boyfriend right).
  var lobbyGroup:FlxTypedGroup<FlxSprite> = new FlxTypedGroup<FlxSprite>();
  var opponentCard:Null<SideCard> = null;
  var boyfriendCard:Null<SideCard> = null;
  var modeText:Null<FlxText> = null;

  public function new()
  {
    super();
    session = NetSession.instance;
  }

  override function create():Void
  {
    // Matches run on the base game only: mods (songs, characters, scripts, replaced assets) could differ
    // between the two devices, so they're switched off until the player goes back to the main menu.
    if (funkin.modding.PolymodHandler.suspendMods())
    {
      // Restart the menu music below in case a mod replaced it.
      FlxG.sound.music?.stop();
    }

    FlxG.cameras.reset(new FunkinCamera('multiplayerMenu'));

    var bg:FlxSprite = new FlxSprite(Paths.image('menuDesat'));
    bg.color = 0xFF5C3B8F;
    bg.setGraphicSize(Std.int(FlxG.width * 1.1));
    bg.updateHitbox();
    bg.screenCenter();
    bg.scrollFactor.set();
    add(bg);

    titleText = makeText(0, 40, FlxG.width, 56);
    titleText.text = 'LAN MULTIPLAYER';
    add(titleText);

    infoText = makeText(60, 130, FlxG.width - 120, 26);
    add(infoText);

    noticeText = makeText(60, FlxG.height - 110, FlxG.width - 120, 22);
    noticeText.color = 0xFFFFD0D0;
    add(noticeText);

    add(buttonGroup);

    createLobbyCards();
    add(lobbyGroup);
    lobbyGroup.visible = false;

    FunkinSound.playMusic('freakyMenu',
      {
        overrideExisting: false,
        restartTrack: false,
        persist: true
      });

    session.onConnected.add(onConnected);
    session.onDisconnected.add(onDisconnected);
    session.onConnectFailed.add(onConnectFailed);
    MultiplayerFlow.onLobbyChanged.add(onLobbyChanged);

    if (session.connected) showLobby();
    else if (session.isHost) showHosting();
    else if (session.connecting) showConnecting(session.remoteAddress);
    else
      showHome();

    if (MultiplayerFlow.notice.length > 0)
    {
      setNotice(MultiplayerFlow.notice);
      MultiplayerFlow.notice = '';
    }

    super.create();
  }

  override function destroy():Void
  {
    discovery.stop();
    session.onConnected.remove(onConnected);
    session.onDisconnected.remove(onDisconnected);
    session.onConnectFailed.remove(onConnectFailed);
    MultiplayerFlow.onLobbyChanged.remove(onLobbyChanged);
    super.destroy();
  }

  // ---------------------------------------------------------------------------
  // Screens
  // ---------------------------------------------------------------------------

  function showHome():Void
  {
    discovery.stop();
    screen = Home;
    infoText.text = 'Play with someone on the same Wi-Fi. Works between PC and phone.\n'
      + 'Once connected, you pick who sings Boyfriend and who sings the opponent,\nor both play Boyfriend\'s notes.';
    setButtons([
      {label: 'Host a game', callback: startHosting},
      {label: 'Join a game', callback: showBrowsing},
      {label: 'Back', callback: goBack}
    ]);
  }

  function startHosting():Void
  {
    var error:Null<String> = session.host();
    if (error != null)
    {
      setNotice(error);
      return;
    }
    showHosting();
  }

  function showHosting():Void
  {
    discovery.stop();
    screen = Hosting;
    var ip:String = NetUtil.getLocalIP();
    var text:String = 'Hosting as ${NetUtil.getDeviceName()}\n'
      + (ip.length > 0 ? 'Your IP: $ip\n\n' : '\n')
      + 'Waiting for a player on the same Wi-Fi to join...';
    #if windows
    text += '\n\nIf Windows asks about network access, either choice works.';
    #end
    infoText.text = text;
    setButtons([{label: 'Stop hosting', callback: stopAndGoHome}]);
  }

  function showBrowsing():Void
  {
    screen = Browsing;
    hostListSignature = '?';
    discovery.start();
    refreshBrowseButtons();
  }

  function refreshBrowseButtons():Void
  {
    var signature:String = [for (h in discovery.hosts) '${h.address}:${h.port}:${h.busy}:${h.compatible}'].join(',');
    if (signature == hostListSignature) return;
    hostListSignature = signature;

    infoText.text = discovery.hosts.length == 0 ? 'Looking for games on your Wi-Fi...\nAsk the other player to pick "Host a game".' : 'Games found on your Wi-Fi:';

    var list:Array<{label:String, callback:Void->Void}> = [];
    for (host in discovery.hosts)
    {
      var address:String = host.address;
      var port:Int = host.port;
      var label:String = '${host.name}  (${host.address})';
      if (!host.compatible) label += '  - different version';
      else if (host.busy) label += '  - full';
      list.push({label: label, callback: () -> connectTo(address, port)});
    }
    list.push({label: 'Enter IP address', callback: showManualIP});
    list.push({label: 'Back', callback: showHome});

    var previous:Int = selected;
    setButtons(list);
    selectButton(Std.int(Math.min(previous, buttons.length - 1)), false);
  }

  function showManualIP():Void
  {
    discovery.stop();
    screen = ManualIP;
    manualIP = lastManualIP.length > 0 ? lastManualIP : NetUtil.getSubnetPrefix();
    updateManualIPText();

    var keys:Array<{label:String, callback:Void->Void}> = [];
    for (key in ['1', '2', '3', '4', '5', '6', '7', '8', '9', '.', '0'])
    {
      keys.push({label: key, callback: () -> typeIP(key)});
    }
    keys.push({label: 'DEL', callback: deleteIP});
    keys.push({label: 'Connect', callback: connectManual});
    keys.push({label: 'Clear', callback: clearIP});
    keys.push({label: 'Back', callback: showBrowsing});

    setButtons(keys, 3);
  }

  function showConnecting(address:String):Void
  {
    discovery.stop();
    screen = Connecting;
    infoText.text = 'Connecting to $address...';
    setButtons([{label: 'Cancel', callback: stopAndGoHome}]);
  }

  function showLobby():Void
  {
    discovery.stop();
    screen = Lobby;
    refreshLobby();
  }

  /**
   * Rebuild the lobby for the current settings. Keeps the selected button where it was.
   */
  function refreshLobby():Void
  {
    if (screen != Lobby) return;

    var previous:Int = selected;
    var versus:Bool = MultiplayerFlow.lobbyMode == Versus;

    var list:Array<{label:String, callback:Void->Void}> = [];
    list.push({label: 'Mode: ${MultiplayerFlow.lobbyMode.label()}', callback: toggleMode});
    if (versus) list.push({label: 'Swap sides', callback: swapSides});
    if (session.isHost) list.push({label: 'Pick a song', callback: pickSong});
    list.push({label: 'Disconnect', callback: stopAndGoHome});

    setButtons(list, 1, 400, 52, LOBBY_BUTTON_SIZE);
    selectButton(Std.int(Math.min(previous, buttons.length - 1)), false);

    updateLobbyText();
    updateLobbyCards();
  }

  function updateLobbyText():Void
  {
    var ping:String = session.pingMs > 0 ? '${Math.round(session.pingMs)} ms' : '...';
    var platform:String = session.remotePlatform.length > 0 ? ' (${session.remotePlatform})' : '';
    infoText.text = 'Connected to ${session.remoteName}$platform  -  ping $ping';
  }

  function createLobbyCards():Void
  {
    var left:Float = (FlxG.width - CARD_WIDTH * 2 - CARD_GAP) / 2;
    opponentCard = new SideCard(left, CARD_Y, CARD_WIDTH, CARD_HEIGHT, 'OPPONENT SIDE', lobbyGroup);
    boyfriendCard = new SideCard(left + CARD_WIDTH + CARD_GAP, CARD_Y, CARD_WIDTH, CARD_HEIGHT, 'BOYFRIEND SIDE', lobbyGroup);

    modeText = makeText(40, CARD_Y + CARD_HEIGHT + 10, FlxG.width - 80, 20);
    lobbyGroup.add(modeText);
  }

  function updateLobbyCards():Void
  {
    if (opponentCard == null || boyfriendCard == null || modeText == null) return;

    var them:String = session.remoteName;
    var hostNote:String = session.isHost ? 'You pick the song.' : '${session.remoteName} picks the song.';

    if (MultiplayerFlow.lobbyMode == Versus)
    {
      var localSide:MatchSide = MultiplayerFlow.lobbyLocalSide();
      var mine:SideCard = localSide == Boyfriend ? boyfriendCard : opponentCard;
      var theirs:SideCard = localSide == Boyfriend ? opponentCard : boyfriendCard;
      mine.set('YOU', 'Your notes are on the ${localSide == Opponent ? 'left' : 'right'}', COLOR_YOU);
      theirs.set(them.toUpperCase(), 'Their notes are on the ${localSide == Opponent ? 'right' : 'left'}', COLOR_THEM);

      modeText.text = 'VERSUS: you sing against each other and the health bar is a tug of war.\n'
        + #if mobile 'Tap a side to sing it.' #else 'Tap a side, or press LEFT / RIGHT, to sing it.' #end
        + '  $hostNote';
    }
    else
    {
      opponentCard.set('CPU', 'The computer sings this side', COLOR_CPU);
      boyfriendCard.set('YOU + ${them.toUpperCase()}', 'You both play these notes', COLOR_YOU);

      modeText.text = 'BOTH PLAY BOYFRIEND: you each play the same notes on your own screen.\n'
        + 'Highest score wins.  $hostNote';
    }
  }

  function setLobbyVisible(value:Bool):Void
  {
    lobbyGroup.visible = value;
  }

  // ---------------------------------------------------------------------------
  // Actions
  // ---------------------------------------------------------------------------

  function connectTo(address:String, ?port:Int):Void
  {
    setNotice('');
    session.join(address, port);
    showConnecting(address);
  }

  function connectManual():Void
  {
    var parts:Array<String> = manualIP.split('.');
    var valid:Bool = parts.length == 4;
    for (part in parts)
    {
      var n:Null<Int> = Std.parseInt(part);
      if (part.length == 0 || n == null || n < 0 || n > 255) valid = false;
    }

    if (!valid)
    {
      setNotice('Enter the host\'s IP, like 192.168.1.23. It\'s shown on the host\'s screen.');
      FunkinSound.playOnce(Paths.sound('cancelMenu'));
      return;
    }

    lastManualIP = manualIP;
    connectTo(manualIP);
  }

  function typeIP(char:String):Void
  {
    if (manualIP.length >= 15) return;
    manualIP += char;
    updateManualIPText();
  }

  function deleteIP():Void
  {
    if (manualIP.length > 0) manualIP = manualIP.substr(0, manualIP.length - 1);
    updateManualIPText();
  }

  function clearIP():Void
  {
    manualIP = '';
    updateManualIPText();
  }

  function updateManualIPText():Void
  {
    infoText.text = 'Host IP address (shown on the host\'s screen):\n\n> $manualIP' + '_';
  }

  function toggleMode():Void
  {
    var next:MatchMode = MultiplayerFlow.lobbyMode == Versus ? BothBoyfriend : Versus;
    MultiplayerFlow.setLobby(next, MultiplayerFlow.lobbyLocalSide());
  }

  function swapSides():Void
  {
    MultiplayerFlow.setLobby(Versus, MultiplayerFlow.lobbyLocalSide().other());
  }

  /**
   * Sing the given side in Versus (the other player gets the other one).
   */
  function pickSide(side:MatchSide):Void
  {
    if (MultiplayerFlow.lobbyMode != Versus || MultiplayerFlow.lobbyLocalSide() == side) return;
    FunkinSound.playOnce(Paths.sound('scrollMenu'));
    MultiplayerFlow.setLobby(Versus, side);
  }

  function onLobbyChanged():Void
  {
    refreshLobby();
  }

  function pickSong():Void
  {
    FunkinSound.playOnce(Paths.sound('confirmMenu'));
    FlxG.switchState(() -> FreeplayState.build());
  }

  function stopAndGoHome():Void
  {
    session.leave();
    setNotice('');
    showHome();
  }

  function goBack():Void
  {
    FunkinSound.playOnce(Paths.sound('cancelMenu'));
    FlxG.switchState(() -> new MainMenuState(true));
  }

  function onBackPressed():Void
  {
    switch (screen)
    {
      case Home:
        goBack();
      case Browsing:
        showHome();
      case ManualIP:
        showBrowsing();
      case Hosting | Connecting | Lobby:
        stopAndGoHome();
    }
  }

  // ---------------------------------------------------------------------------
  // Session events
  // ---------------------------------------------------------------------------

  function onConnected():Void
  {
    FunkinSound.playOnce(Paths.sound('confirmMenu'));
    setNotice('');
    showLobby();
  }

  function onDisconnected(reason:String):Void
  {
    setNotice(reason);
    // The host keeps hosting so the guest can rejoin.
    if (session.isHost) showHosting();
    else
      showHome();
  }

  function onConnectFailed(reason:String):Void
  {
    setNotice(reason);
    FunkinSound.playOnce(Paths.sound('cancelMenu'));
    showBrowsing();
  }

  // ---------------------------------------------------------------------------
  // Update and input
  // ---------------------------------------------------------------------------

  override function update(elapsed:Float):Void
  {
    super.update(elapsed);

    switch (screen)
    {
      case Browsing:
        discovery.update();
        refreshBrowseButtons();
      case Lobby:
        updateLobbyText();
      default:
    }

    setLobbyVisible(screen == Lobby);
    handleInput();
  }

  function handleInput():Void
  {
    if (buttons.length == 0) return;

    for (i in 0...buttons.length)
    {
      if (TouchUtil.pressAction(buttons[i].text))
      {
        selectButton(i, false);
        activate(i);
        return;
      }
    }

    if (screen == ManualIP && handleIPTyping()) return;

    if (screen == Lobby)
    {
      if (opponentCard != null && TouchUtil.pressAction(opponentCard.border)) pickSide(Opponent);
      else if (boyfriendCard != null && TouchUtil.pressAction(boyfriendCard.border)) pickSide(Boyfriend);
      else if (controls.UI_LEFT_P) pickSide(Opponent);
      else if (controls.UI_RIGHT_P) pickSide(Boyfriend);
    }

    if (controls.UI_UP_P) selectButton(selected - columns);
    if (controls.UI_DOWN_P) selectButton(selected + columns);
    if (columns > 1 && controls.UI_LEFT_P) selectButton(selected - 1);
    if (columns > 1 && controls.UI_RIGHT_P) selectButton(selected + 1);

    if (controls.ACCEPT_P) activate(selected);

    var backPressed:Bool = controls.BACK_P;
    #if android
    backPressed = backPressed || FlxG.android.justReleased.BACK;
    #end
    if (backPressed) onBackPressed();
  }

  function handleIPTyping():Bool
  {
    var keys = FlxG.keys;
    var digits = [
      keys.justPressed.ZERO || keys.justPressed.NUMPADZERO,
      keys.justPressed.ONE || keys.justPressed.NUMPADONE,
      keys.justPressed.TWO || keys.justPressed.NUMPADTWO,
      keys.justPressed.THREE || keys.justPressed.NUMPADTHREE,
      keys.justPressed.FOUR || keys.justPressed.NUMPADFOUR,
      keys.justPressed.FIVE || keys.justPressed.NUMPADFIVE,
      keys.justPressed.SIX || keys.justPressed.NUMPADSIX,
      keys.justPressed.SEVEN || keys.justPressed.NUMPADSEVEN,
      keys.justPressed.EIGHT || keys.justPressed.NUMPADEIGHT,
      keys.justPressed.NINE || keys.justPressed.NUMPADNINE
    ];
    for (i in 0...digits.length)
    {
      if (digits[i])
      {
        typeIP(Std.string(i));
        return true;
      }
    }
    if (keys.justPressed.PERIOD || keys.justPressed.NUMPADPERIOD)
    {
      typeIP('.');
      return true;
    }
    if (keys.justPressed.BACKSPACE)
    {
      deleteIP();
      return true;
    }
    if (keys.justPressed.ENTER)
    {
      connectManual();
      return true;
    }
    return false;
  }

  function activate(index:Int):Void
  {
    if (index < 0 || index >= buttons.length) return;
    var callback = buttons[index].callback;
    if (screen != ManualIP) FunkinSound.playOnce(Paths.sound('scrollMenu'));
    callback();
  }

  // ---------------------------------------------------------------------------
  // Buttons
  // ---------------------------------------------------------------------------

  function setButtons(list:Array<{label:String, callback:Void->Void}>, columns:Int = 1, ?top:Float, ?rowHeight:Float, ?fontSize:Int):Void
  {
    for (button in buttons)
    {
      buttonGroup.remove(button.text, true);
      button.text.destroy();
    }
    buttons = [];
    this.columns = columns;

    var size:Int = fontSize ?? (columns > 1 ? KEYPAD_SIZE : BUTTON_SIZE);
    var top:Float = top ?? (columns > 1 ? 290 : 330);
    var rowHeight:Float = rowHeight ?? (columns > 1 ? 64 : 60);
    var columnWidth:Float = 180;

    for (i in 0...list.length)
    {
      var text:FlxText = makeText(0, 0, columns > 1 ? Std.int(columnWidth) : FlxG.width, size);
      text.text = list[i].label;

      if (columns > 1)
      {
        var row:Int = Std.int(i / columns);
        var column:Int = i % columns;
        var left:Float = (FlxG.width - columnWidth * columns) / 2;
        text.x = left + column * columnWidth;
        text.y = top + row * rowHeight;
      }
      else
      {
        text.x = 0;
        text.y = top + i * rowHeight;
      }

      buttonGroup.add(text);
      buttons.push({text: text, callback: list[i].callback});
    }

    selectButton(0, false);
  }

  function selectButton(index:Int, playSound:Bool = true):Void
  {
    if (buttons.length == 0) return;
    if (index < 0) index = 0;
    if (index >= buttons.length) index = buttons.length - 1;
    if (playSound && index != selected) FunkinSound.playOnce(Paths.sound('scrollMenu'));
    selected = index;

    for (i in 0...buttons.length)
    {
      var text:FlxText = buttons[i].text;
      var isSelected:Bool = i == selected;
      text.color = isSelected ? 0xFFFFE066 : FlxColor.WHITE;
      text.alpha = isSelected ? 1.0 : 0.75;
    }
  }

  function setNotice(text:String):Void
  {
    noticeText.text = text;
  }

  function makeText(x:Float, y:Float, width:Int, size:Int):FlxText
  {
    var text:FlxText = new FlxText(x, y, width, '', size);
    text.setFormat(Paths.font('vcr.ttf'), size, FlxColor.WHITE, CENTER, OUTLINE, FlxColor.BLACK);
    text.borderSize = 2;
    text.scrollFactor.set();
    return text;
  }
}
/**
 * One side of the chart in the lobby: a framed box saying who sings it.
 */
private class SideCard
{
  public var border(default, null):FlxSprite;

  var fill:FlxSprite;
  var header:FlxText;
  var nameText:FlxText;
  var detail:FlxText;

  public function new(x:Float, y:Float, width:Int, height:Int, title:String, group:FlxTypedGroup<FlxSprite>)
  {
    final borderSize:Int = 4;

    border = new FlxSprite(x, y).makeGraphic(width, height, FlxColor.WHITE);
    border.scrollFactor.set();
    group.add(border);

    fill = new FlxSprite(x + borderSize, y + borderSize).makeGraphic(width - borderSize * 2, height - borderSize * 2, 0xE0181028);
    fill.scrollFactor.set();
    group.add(fill);

    header = makeLabel(x, y + 12, width, 20, 0xFFB8B8D0);
    header.text = title;
    group.add(header);

    nameText = makeLabel(x, y + 46, width, 34, FlxColor.WHITE);
    group.add(nameText);

    detail = makeLabel(x, y + 100, width, 20, 0xFFD8D8E8);
    group.add(detail);
  }

  public function set(name:String, info:String, color:FlxColor):Void
  {
    // Long device names would overflow the box.
    nameText.text = name.length > 18 ? name.substr(0, 17) + '.' : name;
    nameText.color = color;
    detail.text = info;
    border.color = color;
  }

  static function makeLabel(x:Float, y:Float, width:Int, size:Int, color:FlxColor):FlxText
  {
    var text:FlxText = new FlxText(x, y, width, '', size);
    text.setFormat(Paths.font('vcr.ttf'), size, color, CENTER, OUTLINE, FlxColor.BLACK);
    text.borderSize = 2;
    text.scrollFactor.set();
    return text;
  }
}
#end
