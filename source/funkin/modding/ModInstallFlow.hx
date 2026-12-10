package funkin.modding;

#if sys
import funkin.modding.ModInstaller.ModInstallResult;
import funkin.util.FileUtil;
import funkin.util.FileUtil.SelectedFileData;
import funkin.util.WindowUtil;

/**
 * The player-facing side of installing mods: picking a file, dropping one onto the window,
 * reporting what happened, and reloading so the new mod shows up right away.
 *
 * - Desktop: Options > INSTALL MOD (pick a .zip), INSTALL MOD FOLDER, or drag a .zip/folder onto the game window.
 * - Android: Options > INSTALL MOD opens the system file picker.
 */
class ModInstallFlow
{
  static var dragAndDropReady:Bool = false;

  /**
   * Let the player pick a mod `.zip` and install it.
   */
  public static function browseForModArchive():Void
  {
    #if android
    funkin.external.android.ModPickerUtil.pickModArchive(function(path:Null<String>):Void
    {
      if (path == null) return;
      installAndReport(path, true);
    });
    #elseif desktop
    FileUtil.browseForFile('Select a mod (.zip)', [FileUtil.FILE_FILTER_ZIP], function(file:SelectedFileData):Void
    {
      installAndReport(file.fullPath);
    });
    #else
    WindowUtil.showInformation('Install Mod', 'Copy the mod folder into:\n${sys.FileSystem.fullPath(PolymodHandler.modFolder)}');
    #end
  }

  /**
   * Let the player pick an already extracted mod folder and install it.
   */
  public static function browseForModFolder():Void
  {
    #if desktop
    FileUtil.browseForDirectory('Select a mod folder', function(path:String):Void
    {
      installAndReport(path);
    });
    #end
  }

  /**
   * Install mods dropped onto the game window (desktop only).
   * Ignored in the editors, which use drag-and-drop for their own files, and during gameplay.
   */
  public static function initDragAndDrop():Void
  {
    #if desktop
    if (dragAndDropReady) return;
    dragAndDropReady = true;

    FlxG.stage.window.onDropFile.add(function(path:String, source:String, x:Float, y:Float):Void
    {
      if (!canHandleDropsNow()) return;
      installAndReport(path);
    });
    #end
  }

  /**
   * Install a mod from a path and tell the player how it went.
   * @param path The `.zip` or folder to install.
   * @param deleteSource Delete `path` afterwards (used for temporary copies, e.g. from the Android file picker).
   */
  public static function installAndReport(path:String, deleteSource:Bool = false):ModInstallResult
  {
    var result:ModInstallResult = ModInstaller.install(path);

    if (deleteSource)
    {
      try
      {
        if (sys.FileSystem.exists(path) && !sys.FileSystem.isDirectory(path)) sys.FileSystem.deleteFile(path);
      }
      catch (_) {}
    }

    var message:String = ModInstaller.describeResult(result);
    if (result.installed.length == 0)
    {
      WindowUtil.showWarning('Mod Not Installed', message);
      return result;
    }

    if (canReloadNow())
    {
      WindowUtil.showInformation('Mod Installed', message + '\n\nThe game will reload now to load it.');
      PolymodHandler.reloadModsFromDisk();
      FlxG.resetState();
    }
    else
    {
      WindowUtil.showInformation('Mod Installed', message + '\n\nIt will be loaded the next time you return to the menus.');
      pendingReload = true;
    }

    return result;
  }

  /**
   * Set when a mod was installed somewhere a reload wasn't safe; applied on the next menu.
   */
  public static var pendingReload:Bool = false;

  /**
   * Call when entering a menu state; reloads mods if one was installed while that wasn't safe.
   */
  public static function applyPendingReload():Void
  {
    if (!pendingReload || !canReloadNow()) return;
    pendingReload = false;
    PolymodHandler.reloadModsFromDisk();
    FlxG.resetState();
  }

  /**
   * Reloading swaps every registry entry out, so only do it from menus that rebuild cleanly.
   */
  static function canReloadNow():Bool
  {
    var state = FlxG.state;
    if (state == null) return false;
    return Std.isOfType(state, funkin.ui.options.OptionsState) || Std.isOfType(state, funkin.ui.mainmenu.MainMenuState)
      || Std.isOfType(state, funkin.ui.title.TitleState);
  }

  static function canHandleDropsNow():Bool
  {
    var state = FlxG.state;
    if (state == null) return false;
    if (Std.isOfType(state, funkin.play.PlayState)) return false;
    #if FEATURE_CHART_EDITOR
    if (Std.isOfType(state, funkin.ui.debug.charting.ChartEditorState)) return false;
    #end
    #if FEATURE_STAGE_EDITOR
    if (Std.isOfType(state, funkin.ui.debug.stageeditor.StageEditorState)) return false;
    #end
    return true;
  }
}
#end
