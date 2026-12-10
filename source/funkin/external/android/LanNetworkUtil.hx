package funkin.external.android;

#if android
import lime.system.JNI;

/**
 * Haxe side of `funkin.util.LanNetworkUtil` (Java), used by LAN multiplayer discovery.
 */
class LanNetworkUtil
{
  static inline final CLASS_NAME:String = 'funkin/util/LanNetworkUtil';

  public static function acquireMulticastLock():Void
  {
    final method:Null<Dynamic> = JNIUtil.createStaticMethod(CLASS_NAME, 'acquireMulticastLock', '()V');
    if (method != null) JNI.callStatic(method, []);
  }

  public static function acquireLowLatencyLock():Void
  {
    final method:Null<Dynamic> = JNIUtil.createStaticMethod(CLASS_NAME, 'acquireLowLatencyLock', '()V');
    if (method != null) JNI.callStatic(method, []);
  }

  public static function releaseLowLatencyLock():Void
  {
    final method:Null<Dynamic> = JNIUtil.createStaticMethod(CLASS_NAME, 'releaseLowLatencyLock', '()V');
    if (method != null) JNI.callStatic(method, []);
  }

  public static function releaseMulticastLock():Void
  {
    final method:Null<Dynamic> = JNIUtil.createStaticMethod(CLASS_NAME, 'releaseMulticastLock', '()V');
    if (method != null) JNI.callStatic(method, []);
  }
}
#end
