package funkin.util;

import android.content.Context;
import android.net.wifi.WifiManager;
import android.os.Build;
import android.util.Log;

import org.haxe.extension.Extension;

/**
 * Wi-Fi helpers for LAN multiplayer.
 *
 * - A multicast lock keeps Wi-Fi from filtering out broadcast packets while looking for (or hosting) a game.
 *   Many phones drop broadcasts to save battery unless an app holds one.
 * - A low-latency Wi-Fi lock keeps the radio out of power-save mode while connected. In power save the
 *   router holds packets for a sleeping phone until its next wake-up, which adds 100 ms or more of lag.
 */
public class LanNetworkUtil
{
  private static WifiManager.MulticastLock lock = null;
  private static WifiManager.WifiLock latencyLock = null;

  private static WifiManager getWifi()
  {
    if (Extension.mainContext == null) return null;
    return (WifiManager) Extension.mainContext.getApplicationContext().getSystemService(Context.WIFI_SERVICE);
  }

  @SuppressWarnings("deprecation")
  public static void acquireLowLatencyLock()
  {
    try
    {
      if (latencyLock == null)
      {
        WifiManager wifi = getWifi();
        if (wifi == null) return;
        // FULL_LOW_LATENCY (Android 10+) also turns off power save; HIGH_PERF is the older equivalent.
        int mode = Build.VERSION.SDK_INT >= 29 ? WifiManager.WIFI_MODE_FULL_LOW_LATENCY : WifiManager.WIFI_MODE_FULL_HIGH_PERF;
        latencyLock = wifi.createWifiLock(mode, "funkin-lan-low-latency");
        latencyLock.setReferenceCounted(false);
      }
      if (!latencyLock.isHeld()) latencyLock.acquire();
    }
    catch (Exception e)
    {
      Log.w("LanNetworkUtil", "Could not acquire low-latency Wi-Fi lock", e);
    }
  }

  public static void releaseLowLatencyLock()
  {
    try
    {
      if (latencyLock != null && latencyLock.isHeld()) latencyLock.release();
    }
    catch (Exception e)
    {
      Log.w("LanNetworkUtil", "Could not release low-latency Wi-Fi lock", e);
    }
  }

  public static void acquireMulticastLock()
  {
    try
    {
      if (lock == null)
      {
        WifiManager wifi = getWifi();
        if (wifi == null) return;
        lock = wifi.createMulticastLock("funkin-lan-multiplayer");
        lock.setReferenceCounted(false);
      }
      if (!lock.isHeld()) lock.acquire();
    }
    catch (Exception e)
    {
      Log.w("LanNetworkUtil", "Could not acquire multicast lock", e);
    }
  }

  public static void releaseMulticastLock()
  {
    try
    {
      if (lock != null && lock.isHeld()) lock.release();
    }
    catch (Exception e)
    {
      Log.w("LanNetworkUtil", "Could not release multicast lock", e);
    }
  }
}
