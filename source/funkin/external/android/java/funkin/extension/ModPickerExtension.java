package funkin.extensions;

import android.app.Activity;
import android.content.Intent;
import android.database.Cursor;
import android.net.Uri;
import android.provider.OpenableColumns;
import android.util.Log;

import funkin.extensions.CallbackUtil;

import java.io.File;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;

import org.haxe.extension.Extension;

/**
 * Opens the system file picker so players can choose a mod archive,
 * then copies it into the app cache where the game's installer can read it.
 *
 * Reports back through `CallbackUtil.onModPicked` with the copied file's path,
 * or an empty string if the player cancelled or the copy failed.
 */
public class ModPickerExtension extends Extension
{
  public static final String LOG_TAG = "ModPickerExtension";

  /** Arbitrary request code, chosen to not clash with other extensions. */
  public static final int REQUEST_PICK_MOD = 0x4D4F44; // "MOD"

  public static void openPicker()
  {
    Intent intent = new Intent(Intent.ACTION_OPEN_DOCUMENT);
    intent.addCategory(Intent.CATEGORY_OPENABLE);
    intent.setType("*/*");
    // Some file managers label zips differently; accept the common ones but allow anything.
    intent.putExtra(Intent.EXTRA_MIME_TYPES, new String[] {"application/zip", "application/x-zip-compressed", "application/octet-stream", "*/*"});

    try
    {
      mainActivity.startActivityForResult(intent, REQUEST_PICK_MOD);
    }
    catch (Throwable t)
    {
      Log.e(LOG_TAG, "Could not open the file picker: " + t.getMessage());
      CallbackUtil.callMethod("onModPicked", "");
    }
  }

  @Override
  public boolean onActivityResult(int requestCode, int resultCode, Intent data)
  {
    if (requestCode != REQUEST_PICK_MOD) return true;

    String path = "";
    if (resultCode == Activity.RESULT_OK && data != null && data.getData() != null)
    {
      String copied = copyToCache(data.getData());
      if (copied != null) path = copied;
    }

    CallbackUtil.callMethod("onModPicked", path);
    return true;
  }

  private static String copyToCache(Uri uri)
  {
    File output = null;
    try
    {
      File dir = new File(mainContext.getCacheDir(), "mod-import");
      if (!dir.exists() && !dir.mkdirs()) throw new IOException("Failed to create " + dir.getAbsolutePath());

      output = new File(dir, safeName(displayName(uri)));

      try (InputStream in = mainContext.getContentResolver().openInputStream(uri); OutputStream out = new FileOutputStream(output))
      {
        if (in == null) throw new IOException("No input stream for " + uri);
        byte[] buffer = new byte[64 * 1024];
        int read;
        while ((read = in.read(buffer)) != -1)
          out.write(buffer, 0, read);
        out.flush();
      }

      if (output.length() <= 0) throw new IOException("Copied file is empty");
      return output.getAbsolutePath();
    }
    catch (Throwable t)
    {
      Log.e(LOG_TAG, "Failed to copy picked mod: " + t.getMessage());
      if (output != null) output.delete();
      return null;
    }
  }

  private static String displayName(Uri uri)
  {
    try (Cursor cursor = mainContext.getContentResolver().query(uri, new String[] {OpenableColumns.DISPLAY_NAME}, null, null, null))
    {
      if (cursor != null && cursor.moveToFirst())
      {
        String name = cursor.getString(0);
        if (name != null && !name.isEmpty()) return name;
      }
    }
    catch (Throwable ignored) {}
    return "mod.zip";
  }

  private static String safeName(String name)
  {
    String cleaned = name.replaceAll("[^A-Za-z0-9._ -]", "_");
    return cleaned.isEmpty() ? "mod.zip" : cleaned;
  }
}
