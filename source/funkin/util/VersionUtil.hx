package funkin.util;

import thx.semver.Version.Identifier.StringId;

/**
 * Utility functions for operating on semantic versions.
 *
 * Remember, increment the patch version (1.0.x) if you make a bugfix,
 * increment the minor version (1.x.0) if you make a new feature (but previous content is still compatible),
 * and increment the major version (x.0.0) if you make a breaking change (e.g. new API or reorganized file format).
 */
@:nullSafety
class VersionUtil
{
  /**
   * Checks that a given verison number satisisfies a given version rule.
   * Version rule can be complex, e.g. "1.0.x" or ">=1.0.0,<1.1.0", or anything NPM supports.
   * @param version The semantic version to validate.
   * @param versionRule The version rule to validate against.
   * @return `true` if the version satisfies the rule, `false` otherwise.
   */
  public static function validateVersion(version:thx.semver.Version, versionRule:thx.semver.VersionRule):Bool
  {
    try
    {
      return version.satisfies(versionRule);
    }
    catch (e)
    {
      trace('[VERSIONUTIL] Invalid semantic version: ${version}');
      return false;
    }
  }

  /**
   * Repair a potentially broken version object.
   * @param version The version to repair, if necessary.
   * @return The fixed version.
   */
  @:nullSafety(Off)
  public static function repairVersion(version:thx.semver.Version):thx.semver.Version
  {
    var versionData:thx.semver.Version.SemVer = version;

    if (thx.Types.isAnonymousObject(versionData.version))
    {
      // This is bad! versionData.version should be an array!
      trace(' SAVE '.bold().bg_note_down() + 'Version data repair required! (got ${versionData.version})');
      // Turn the objects back into arrays.
      // I'd use DynamicsT.values but IDK if it maintains order
      versionData.version = [versionData.version[0], versionData.version[1], versionData.version[2]];

      // This is so jank but it should work.
      var buildData:Dynamic<String> = cast versionData.build;
      var buildDataFixed:Array<thx.semver.Version.Identifier> = thx.Dynamics.DynamicsT.values(buildData).map((d:Dynamic) -> return StringId(d.toString()));
      versionData.build = buildDataFixed;

      var preData:Dynamic<String> = cast versionData.pre;
      var preDataFixed:Array<thx.semver.Version.Identifier> = thx.Dynamics.DynamicsT.values(preData).map((d:Dynamic) -> StringId(d.toString()));
      versionData.pre = preDataFixed;

      var fixedVersion:thx.semver.Version = versionData;
      trace(' SAVE '.bold().bg_note_down() + 'Resolved version: ${fixedVersion}');
      return fixedVersion;
    }
    else
    {
      trace(' SAVE '.bold().bg_note_down() + 'Save data migration/repair not required (got ${version})');
      // No need for repair.
      return version;
    }
  }

  /**
   * Checks that a given verison number satisisfies a given version rule.
   * Version rule can be complex, e.g. "1.0.x" or ">=1.0.0,<1.1.0", or anything NPM supports.
   * @param version The semantic version to validate.
   * @param versionRule The version rule to validate against.
   * @return `true` if the version satisfies the rule, `false` otherwise.
   */
  public static function validateVersionStr(version:String, versionRule:String):Bool
  {
    try
    {
      var version:thx.semver.Version = version;
      var versionRule:thx.semver.VersionRule = versionRule;
      return version.satisfies(versionRule);
    }
    catch (e)
    {
      trace('[VERSIONUTIL] Invalid semantic version: ${version}');
      return false;
    }
  }

  /**
   * Get and parse the semantic version from a JSON string.
   * @param input The JSON string to parse.
   * @return The semantic version, or null if it could not be parsed.
   */
  public static function getVersionFromJSON(input:Null<String>):Null<thx.semver.Version>
  {
    if (input == null) return null;
    var parsed:Dynamic = SerializerUtil.fromJSON(input);
    if (parsed == null) return null;
    if (parsed.version == null) return null;
    // Std.string handles mods that wrote the version as a number (e.g. `"version": 1`).
    var versionStr:String = normalizeVersionString(Std.string(parsed.version));
    try
    {
      var version:thx.semver.Version = versionStr; // Implicit, not explicit, cast.
      return version;
    }
    catch (e)
    {
      trace('[VERSIONUTIL] Could not parse version "${versionStr}" from JSON data.');
      return null;
    }
  }

  /**
   * Pad incomplete version strings that older or hand-written mod data often contains,
   * so `"1"` and `"1.0"` become `"1.0.0"`. Full semantic versions are returned untouched.
   * @param input The raw version string.
   * @return The normalized version string.
   */
  public static function normalizeVersionString(input:String):String
  {
    var trimmed:String = StringTools.trim(input);
    if (StringTools.startsWith(trimmed, 'v') || StringTools.startsWith(trimmed, 'V')) trimmed = trimmed.substr(1);
    var partial:EReg = ~/^(\d+)(?:\.(\d+))?$/;
    if (partial.match(trimmed))
    {
      var minor:Null<String> = partial.matched(2);
      return '${partial.matched(1)}.${minor ?? '0'}.0';
    }
    return trimmed;
  }

  /**
   * Find the lowest concrete version a version rule mentions, e.g. `1.0.0` for `"1.0.x"` or `">=1.0.0 <1.1.0"`.
   * Wildcards are treated as `0`.
   * @param versionRule The rule to inspect.
   * @return The base version, or `null` if the rule has no concrete version in it (like `"*"`).
   */
  public static function getRuleBaseVersion(versionRule:thx.semver.VersionRule):Null<thx.semver.Version>
  {
    var ruleStr:String = versionRule.toString();
    var firstVersion:EReg = ~/(\d+)\.(\d+|x|\*)(?:\.(\d+|x|\*))?/i;
    if (!firstVersion.match(ruleStr)) return null;

    inline function part(s:Null<String>):Int
    {
      var n:Null<Int> = s == null ? null : Std.parseInt(s);
      return n ?? 0;
    }

    try
    {
      var base:thx.semver.Version = '${part(firstVersion.matched(1))}.${part(firstVersion.matched(2))}.${part(firstVersion.matched(3))}';
      return base;
    }
    catch (e)
    {
      return null;
    }
  }

  /**
   * Whether a version that does NOT satisfy a rule is still worth a best-effort load.
   * Per semantic versioning, data that shares the rule's major version should only differ by
   * additive changes, so the current parser can usually read it (missing fields fall back to defaults).
   * @param version The version found in the data.
   * @param versionRule The rule the current parser expects.
   * @return `true` if the major versions match.
   */
  public static function isSameMajorVersion(version:thx.semver.Version, versionRule:thx.semver.VersionRule):Bool
  {
    var base:Null<thx.semver.Version> = getRuleBaseVersion(versionRule);
    if (base == null) return false;
    return version.major == base.major;
  }

  /**
   * Get and parse the semantic version from a JSON string.
   * @param input The JSON string to parse.
   * @return The semantic version, or null if it could not be parsed.
   */
  public static function parseVersion(input:Null<Dynamic>):Null<thx.semver.Version>
  {
    if (input == null) return null;

    if (Std.isOfType(input, String))
    {
      var inputStr:String = input;
      var version:thx.semver.Version = inputStr;
      return version;
    }
    else
    {
      var semVer:thx.semver.Version.SemVer = input;
      var version:thx.semver.Version = semVer;
      return version;
    }
  }
}
