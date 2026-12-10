package funkin.data.stage;

import funkin.play.stage.Stage;
import funkin.play.stage.ScriptedStage;
import funkin.util.tools.ISingleton;
import funkin.data.DefaultRegistryImpl;

@:nullSafety
class StageRegistry extends BaseRegistry<Stage, StageData, StageEntryParams> implements ISingleton implements DefaultRegistryImpl
{
  // ===== Legacy mod API (backwards compatibility) =====
  // Members removed or renamed since 0.5.0, kept so scripts written for older game versions still run.
  // See `PolymodHandler.buildLegacyImportAliases()` for class-level aliases.

  @:deprecated('Use listBaseGameEntryIds() instead.')
  public function listBaseGameStageIds():Array<String>
    return listBaseGameEntryIds();

  @:deprecated('Use listModdedEntryIds() instead.')
  public function listModdedStageIds():Array<String>
    return listModdedEntryIds();

  /**
   * The current version string for the stage data format.
   * Handle breaking changes by incrementing this value
   * and adding migration to the `migrateStageData()` function.
   */
  public static final STAGE_DATA_VERSION:thx.semver.Version = '1.0.2';

  public static final STAGE_DATA_VERSION_RULE:thx.semver.VersionRule = '>=1.0.0 <1.1.0';

  public function new()
  {
    super('STAGE', 'stages', STAGE_DATA_VERSION_RULE);
  }
}

typedef StageEntryParams =
{
}
