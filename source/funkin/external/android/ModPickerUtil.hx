package funkin.external.android;

#if android
import lime.system.JNI;

/**
 * Haxe side of `funkin.extensions.ModPickerExtension` (Java): opens the system file picker for a mod archive.
 */
class ModPickerUtil
{
  static inline final CLASS_NAME:String = 'funkin/extensions/ModPickerExtension';

  static var pendingCallback:Null<Null<String>->Void> = null;
  static var listening:Bool = false;

  /**
   * Ask the player to pick a mod archive.
   * @param onPicked Receives the path of a temporary copy of the file, or `null` if nothing was picked.
   *   The caller should delete the copy once it's done with it.
   */
  public static function pickModArchive(onPicked:Null<String>->Void):Void
  {
    if (!listening)
    {
      listening = true;
      CallbackUtil.onModPicked.add(function(path:String):Void
      {
        var callback = pendingCallback;
        pendingCallback = null;
        if (callback != null) callback(path == null || path == '' ? null : path);
      });
    }

    pendingCallback = onPicked;

    final method:Null<Dynamic> = JNIUtil.createStaticMethod(CLASS_NAME, 'openPicker', '()V');
    if (method != null)
    {
      JNI.callStatic(method, []);
    }
    else
    {
      pendingCallback = null;
      onPicked(null);
    }
  }
}
#end
