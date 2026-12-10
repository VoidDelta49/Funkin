package funkin.modding;

#if sys
import haxe.io.Bytes;
import haxe.io.Path;
import sys.FileSystem;
import sys.io.File;
import funkin.util.VersionUtil;

/**
 * One mod that `ModInstaller` placed into the mods folder.
 */
typedef InstalledModInfo =
{
  /**
   * The mod's title from its metadata.
   */
  var title:String;

  /**
   * The folder name inside the mods folder.
   */
  var dirName:String;

  /**
   * Whether an existing copy of the mod was replaced (the old copy is kept in `mod-backups/`).
   */
  var replaced:Bool;

  /**
   * Whether the mod targets an older game version and runs in backwards compatibility mode.
   */
  var legacy:Bool;
}

/**
 * The outcome of an install attempt.
 */
typedef ModInstallResult =
{
  var installed:Array<InstalledModInfo>;

  /**
   * Problems that stopped a mod (or the whole file) from being installed.
   */
  var errors:Array<String>;
}

/**
 * Installs mods into the mods folder from a `.zip` archive or a folder,
 * so players don't have to find the mods folder and get the folder structure right by hand.
 *
 * Handles the common ways mods are packaged:
 * - `_polymod_meta.json` at the archive root
 * - everything wrapped in one (or more) folders, e.g. `MyMod-v2/MyMod/_polymod_meta.json`
 * - several mods in one archive
 *
 * Existing copies are moved to `mod-backups/` rather than deleted.
 * Script access is blocked in `PolymodHandler.buildImports()`.
 */
@:nullSafety
class ModInstaller
{
  static final METADATA_FILE:String = '_polymod_meta.json';

  /**
   * Where replaced mods are moved to. Outside the mods folder so they don't get loaded.
   */
  static final BACKUP_FOLDER:String = 'mod-backups';

  /**
   * Scratch space while extracting, so a failed install never leaves a half-written mod in the mods folder.
   */
  static final STAGING_FOLDER:String = 'mod-backups/.installing';

  /**
   * Install every mod found in a `.zip` file or folder.
   * @param path Absolute or relative path to the archive or folder.
   */
  public static function install(path:String):ModInstallResult
  {
    var result:ModInstallResult = {installed: [], errors: []};

    if (!FileSystem.exists(path))
    {
      result.errors.push('Could not find "$path".');
      return result;
    }

    try
    {
      if (FileSystem.isDirectory(path))
      {
        installFromDirectory(path, result);
      }
      else if (isZip(path))
      {
        installFromZip(path, result);
      }
      else
      {
        var ext:String = Path.extension(path).toLowerCase();
        if (ext == 'rar' || ext == '7z')
        {
          result.errors.push('.$ext archives can\'t be opened by the game. Extract it first, then install the extracted folder (or re-pack it as a .zip).');
        }
        else if (ext == 'fnfc')
        {
          result.errors.push('"${Path.withoutDirectory(path)}" is a chart file, not a mod. Open it from the Chart Editor instead.');
        }
        else
        {
          result.errors.push('"${Path.withoutDirectory(path)}" isn\'t a .zip file or a folder.');
        }
      }
    }
    catch (e)
    {
      result.errors.push('Install failed: ${e}');
    }

    cleanStaging();
    return result;
  }

  /**
   * Turn an install result into a short message for the player.
   */
  public static function describeResult(result:ModInstallResult):String
  {
    var lines:Array<String> = [];
    for (mod in result.installed)
    {
      var line:String = '${mod.replaced ? 'Updated' : 'Installed'} "${mod.title}"';
      if (mod.legacy) line += ' (made for an older game version, so some parts may not work)';
      lines.push(line);
    }
    for (error in result.errors)
      lines.push(error);
    return lines.join('\n');
  }

  //
  // ZIP
  //

  static function isZip(path:String):Bool
  {
    if (Path.extension(path).toLowerCase() == 'zip') return true;

    // Some downloads lose their extension; check the "PK" signature too.
    try
    {
      var input = File.read(path, true);
      var b0:Int = input.readByte();
      var b1:Int = input.readByte();
      input.close();
      return b0 == 0x50 && b1 == 0x4B;
    }
    catch (_)
    {
      return false;
    }
  }

  static function installFromZip(zipPath:String, result:ModInstallResult):Void
  {
    var input = File.read(zipPath, true);
    var entries:List<haxe.zip.Entry>;
    try
    {
      entries = haxe.zip.Reader.readZip(input);
    }
    catch (e)
    {
      input.close();
      result.errors.push('"${Path.withoutDirectory(zipPath)}" is not a valid .zip file, or it is damaged.');
      return;
    }
    input.close();

    // Index the archive by normalized path, skipping macOS metadata.
    var files:Map<String, haxe.zip.Entry> = [];
    for (entry in entries)
    {
      var name:String = normalizeEntryPath(entry.fileName);
      if (name == '' || name.endsWith('/')) continue;
      if (name.startsWith('__MACOSX/') || Path.withoutDirectory(name) == '.DS_Store') continue;
      files.set(name, entry);
    }

    var roots:Array<String> = findModRoots([for (name in files.keys()) name]);
    if (roots.length == 0)
    {
      result.errors.push(describeMissingMetadata(Path.withoutDirectory(zipPath), [for (name in files.keys()) name]));
      return;
    }

    var fallbackName:String = Path.withoutExtension(Path.withoutDirectory(zipPath));

    for (root in roots)
    {
      var metadata:Null<ParsedMetadata> = null;
      var metaEntry:Null<haxe.zip.Entry> = files.get(root + METADATA_FILE);
      if (metaEntry != null) metadata = parseMetadata(readEntry(metaEntry).toString(), result);
      if (metadata == null) continue;

      var dirName:String = chooseDirName(metadata, root, fallbackName);

      var staging:String = prepareStaging(dirName);
      var unsafe:Bool = false;
      for (name => entry in files)
      {
        if (!name.startsWith(root)) continue;
        var relative:String = name.substr(root.length);
        if (!isSafeRelativePath(relative))
        {
          unsafe = true;
          break;
        }
        var target:String = Path.join([staging, relative]);
        FileSystem.createDirectory(Path.directory(target));
        File.saveBytes(target, readEntry(entry));
      }

      if (unsafe)
      {
        result.errors.push('"${metadata.title}" was not installed: the archive contains file paths that point outside the mod folder.');
        continue;
      }

      commitStaging(staging, dirName, metadata, result);
    }
  }

  static function readEntry(entry:haxe.zip.Entry):Bytes
  {
    if (entry.compressed)
    {
      // Decompress once and cache it on the entry (the metadata file gets read twice).
      entry.data = haxe.zip.Reader.unzip(entry);
      entry.compressed = false;
    }
    return entry.data ?? Bytes.alloc(0);
  }

  static function normalizeEntryPath(name:String):String
  {
    var normalized:String = name.replace('\\', '/');
    while (normalized.startsWith('./'))
      normalized = normalized.substr(2);
    return normalized;
  }

  //
  // FOLDER
  //

  static function installFromDirectory(dirPath:String, result:ModInstallResult):Void
  {
    var allFiles:Array<String> = [];
    listFilesRecursive(dirPath, '', allFiles, 0);

    var roots:Array<String> = findModRoots(allFiles);
    if (roots.length == 0)
    {
      result.errors.push(describeMissingMetadata(Path.withoutDirectory(Path.removeTrailingSlashes(dirPath)), allFiles));
      return;
    }

    var fallbackName:String = Path.withoutDirectory(Path.removeTrailingSlashes(dirPath));
    var modsFolder:String = FileSystem.fullPath(PolymodHandler.modFolder);

    for (root in roots)
    {
      var sourceRoot:String = Path.join([dirPath, root]);

      // Installing a folder that is already inside the mods folder would copy it onto itself.
      var sourceFull:String = Path.normalize(FileSystem.fullPath(Path.removeTrailingSlashes(sourceRoot)));
      if (sourceFull.startsWith(Path.addTrailingSlash(Path.normalize(modsFolder))))
      {
        result.errors.push('"${Path.withoutDirectory(Path.removeTrailingSlashes(sourceRoot))}" is already in the mods folder.');
        continue;
      }

      var metadata:Null<ParsedMetadata> = parseMetadata(File.getContent(Path.join([sourceRoot, METADATA_FILE])), result);
      if (metadata == null) continue;

      var dirName:String = chooseDirName(metadata, root, fallbackName);
      var staging:String = prepareStaging(dirName);

      for (file in allFiles)
      {
        if (!file.startsWith(root)) continue;
        var relative:String = file.substr(root.length);
        var target:String = Path.join([staging, relative]);
        FileSystem.createDirectory(Path.directory(target));
        File.copy(Path.join([dirPath, file]), target);
      }

      commitStaging(staging, dirName, metadata, result);
    }
  }

  static function listFilesRecursive(base:String, relative:String, out:Array<String>, depth:Int):Void
  {
    // Guard against symlink loops and absurdly deep trees.
    if (depth > 32) return;
    var full:String = relative == '' ? base : Path.join([base, relative]);
    for (name in FileSystem.readDirectory(full))
    {
      if (name == '.DS_Store' || name == '__MACOSX') continue;
      var childRelative:String = relative == '' ? name : '$relative/$name';
      if (FileSystem.isDirectory(Path.join([base, childRelative])))
        listFilesRecursive(base, childRelative, out, depth + 1);
      else
        out.push(childRelative);
    }
  }

  //
  // SHARED
  //

  /**
   * Find the folders (as path prefixes ending in `/`, or `''` for the top level) that directly contain mod metadata.
   * A metadata file nested inside another mod is treated as part of that mod.
   */
  static function findModRoots(paths:Array<String>):Array<String>
  {
    var roots:Array<String> = [];
    for (path in paths)
    {
      if (Path.withoutDirectory(path) != METADATA_FILE) continue;
      roots.push(path.substr(0, path.length - METADATA_FILE.length));
    }
    // Shallowest first, then drop any root that lives inside another one.
    roots.sort((a, b) -> a.length - b.length);
    var result:Array<String> = [];
    for (root in roots)
    {
      var nested:Bool = false;
      for (outer in result)
        if (root.startsWith(outer)) nested = true;
      if (!nested) result.push(root);
    }
    return result;
  }

  static function describeMissingMetadata(sourceName:String, paths:Array<String>):String
  {
    for (path in paths)
    {
      var file:String = Path.withoutDirectory(path).toLowerCase();
      if (file == 'pack.json' || path.toLowerCase().contains('mods/') || file.endsWith('.lua'))
        return '"$sourceName" looks like a mod for a different engine (such as Psych Engine). Only mods made for this game (with a $METADATA_FILE file) can be installed.';
    }
    return '"$sourceName" doesn\'t contain a $METADATA_FILE file, so it isn\'t a mod this game can load.';
  }

  static function parseMetadata(contents:String, result:ModInstallResult):Null<ParsedMetadata>
  {
    var json:Dynamic = null;
    try
    {
      json = haxe.Json.parse(contents);
    }
    catch (e)
    {
      result.errors.push('A mod\'s $METADATA_FILE could not be read (${e}). Ask the mod\'s author to fix it.');
      return null;
    }

    var title:String = json.title != null ? Std.string(json.title) : 'Untitled mod';
    var id:Null<String> = json.id != null && Std.string(json.id) != '' ? Std.string(json.id) : null;
    var apiVersionStr:Null<String> = json.api_version != null ? VersionUtil.normalizeVersionString(Std.string(json.api_version)) : null;

    var legacy:Bool = false;
    if (apiVersionStr != null)
    {
      var apiVersion:Null<thx.semver.Version> = null;
      try
      {
        apiVersion = apiVersionStr;
      }
      catch (_) {}

      if (apiVersion == null)
      {
        result.errors.push('"$title" has an unreadable api_version ("$apiVersionStr"), so the game can\'t load it.');
        return null;
      }
      if (!VersionUtil.validateVersion(apiVersion, PolymodHandler.COMPATIBLE_API_VERSION_RULE))
      {
        var base:Null<thx.semver.Version> = VersionUtil.getRuleBaseVersion(PolymodHandler.COMPATIBLE_API_VERSION_RULE);
        var newer:Bool = base != null && apiVersion > base;
        result.errors.push(newer ? '"$title" needs a newer version of the game (made for v$apiVersionStr). Update the game to use it.' : '"$title" was made for v$apiVersionStr, which is too old to load.');
        return null;
      }
      legacy = !VersionUtil.validateVersion(apiVersion, PolymodHandler.API_VERSION_RULE);
    }

    return {title: title, id: id, legacy: legacy};
  }

  static function chooseDirName(metadata:ParsedMetadata, root:String, fallbackName:String):String
  {
    // Prefer the mod's own ID, then the folder it was packed in, then the archive name.
    var rootName:String = root == '' ? '' : Path.withoutDirectory(Path.removeTrailingSlashes(root));
    var candidate:String = metadata.id ?? (rootName != '' ? rootName : fallbackName);
    var sanitized:String = ~/[^A-Za-z0-9_\-. ]/g.replace(candidate, '_').trim();
    while (sanitized.startsWith('.'))
      sanitized = sanitized.substr(1);
    return sanitized == '' ? 'mod' : sanitized;
  }

  static function isSafeRelativePath(relative:String):Bool
  {
    if (relative == '' || relative.startsWith('/') || relative.contains(':')) return false;
    for (part in relative.split('/'))
      if (part == '..') return false;
    return true;
  }

  static function prepareStaging(dirName:String):String
  {
    var staging:String = Path.join([STAGING_FOLDER, dirName]);
    if (FileSystem.exists(staging)) deleteRecursive(staging);
    FileSystem.createDirectory(staging);
    return staging;
  }

  /**
   * Move a fully extracted mod from staging into the mods folder, backing up any copy it replaces.
   */
  static function commitStaging(staging:String, dirName:String, metadata:ParsedMetadata, result:ModInstallResult):Void
  {
    PolymodHandler.createModRoot();
    var target:String = Path.join([PolymodHandler.modFolder, dirName]);
    var replaced:Bool = false;

    if (FileSystem.exists(target))
    {
      FileSystem.createDirectory(BACKUP_FOLDER);
      var stamp:String = DateTools.format(Date.now(), '%Y-%m-%d_%H-%M-%S');
      var backup:String = Path.join([BACKUP_FOLDER, '$dirName-$stamp']);
      FileSystem.rename(target, backup);
      replaced = true;
    }

    FileSystem.rename(staging, target);
    result.installed.push({
      title: metadata.title,
      dirName: dirName,
      replaced: replaced,
      legacy: metadata.legacy
    });
    trace('[ModInstaller] ${replaced ? 'Updated' : 'Installed'} "${metadata.title}" into $target');
  }

  static function cleanStaging():Void
  {
    try
    {
      if (FileSystem.exists(STAGING_FOLDER)) deleteRecursive(STAGING_FOLDER);
    }
    catch (_) {}
  }

  static function deleteRecursive(path:String):Void
  {
    if (FileSystem.isDirectory(path))
    {
      for (child in FileSystem.readDirectory(path))
        deleteRecursive(Path.join([path, child]));
      FileSystem.deleteDirectory(path);
    }
    else
    {
      FileSystem.deleteFile(path);
    }
  }
}

private typedef ParsedMetadata =
{
  var title:String;
  var id:Null<String>;
  var legacy:Bool;
}
#end
