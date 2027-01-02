package app.alextran.immich.viewintent

import android.app.Activity
import android.content.ContentUris
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.provider.DocumentsContract
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.util.Log
import android.webkit.MimeTypeMap
import androidx.core.content.pm.ShortcutInfoCompat
import androidx.core.content.pm.ShortcutManagerCompat
import androidx.core.graphics.drawable.IconCompat
import app.alextran.immich.MainActivity
import app.alextran.immich.R
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.PluginRegistry
import java.io.File
import java.io.FileOutputStream
import java.security.MessageDigest
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch

private const val TAG = "ViewIntentPlugin"

/** The system's file picker for the gallery, whose documents are named like "image:123" */
private const val MEDIA_DOCUMENTS = "com.android.providers.media.documents"

class ViewIntentPlugin : FlutterPlugin, ActivityAware, PluginRegistry.NewIntentListener, ViewIntentHostApi {
  private var context: Context? = null
  private var activity: Activity? = null
  private var unconsumedIntent: Intent? = null
  private val ioScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

  override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
    context = binding.applicationContext
    ViewIntentHostApi.setUp(binding.binaryMessenger, this)
  }

  override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
    ViewIntentHostApi.setUp(binding.binaryMessenger, null)
    ioScope.cancel()
    context = null
  }

  override fun setShortcuts(shortcuts: List<AppShortcut>) {
    val ctx = context ?: return
    val entries = shortcuts.take(ShortcutManagerCompat.getMaxShortcutCountPerActivity(ctx)).mapIndexed { rank, entry ->
      ShortcutInfoCompat.Builder(ctx, entry.id)
        .setShortLabel(entry.label)
        .setRank(rank)
        .setIcon(
          IconCompat.createWithResource(ctx, if (entry.isSearch) R.drawable.shortcut_search else R.drawable.shortcut_album)
        )
        .setIntent(Intent(Intent.ACTION_VIEW, Uri.parse(entry.link)).setClass(ctx, MainActivity::class.java))
        .build()
    }
    // one that somebody dragged to the home screen stays there: without its album it must not work any more
    val gone = ShortcutManagerCompat.getShortcuts(ctx, ShortcutManagerCompat.FLAG_MATCH_PINNED).map { it.id } -
      entries.map { it.id }.toSet()
    if (gone.isNotEmpty()) {
      ShortcutManagerCompat.disableShortcuts(ctx, gone, null)
    }
    ShortcutManagerCompat.enableShortcuts(ctx, entries)
    ShortcutManagerCompat.setDynamicShortcuts(ctx, entries)
  }

  override fun onAttachedToActivity(binding: ActivityPluginBinding) {
    activity = binding.activity
    unconsumedIntent = binding.activity.intent
    binding.addOnNewIntentListener(this)
  }

  override fun onDetachedFromActivityForConfigChanges() {
    activity = null
  }

  override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) {
    onAttachedToActivity(binding)
  }

  override fun onDetachedFromActivity() {
    activity = null
  }

  override fun onNewIntent(intent: Intent): Boolean {
    unconsumedIntent = intent
    return false
  }

  override fun consumeViewIntent(callback: (Result<ViewIntentPayload?>) -> Unit) {
    val context = context ?: run {
      callback(Result.success(null))
      return
    }
    val intent = unconsumedIntent ?: activity?.intent

    if (intent?.action != Intent.ACTION_VIEW) {
      callback(Result.success(null))
      return
    }

    val uri = intent.data
    if (uri == null) {
      callback(Result.success(null))
      return
    }

    ioScope.launch {
      try {
        val mimeType = context.contentResolver.getType(uri) ?: intent.type
        if (mimeType == null || (!mimeType.startsWith("image/") && !mimeType.startsWith("video/"))) {
          callback(Result.success(null))
          return@launch
        }

        val localAssetId = extractLocalAssetId(context, uri, mimeType)
        val tempFilePath = if (localAssetId == null) copyUriToTempFile(context, uri, mimeType)?.absolutePath else null
        val payload = ViewIntentPayload(
          path = tempFilePath,
          mimeType = mimeType,
          localAssetId = localAssetId,
          uri = uri.toString(),
          name = nameOf(context, uri),
        )
        consumeViewIntent(intent)
        callback(Result.success(payload))
      } catch (e: Exception) {
        // the other app doesn't let the file be read: that is said once, not each time the app comes to the front
        Log.w(TAG, "Failed to read a viewed file: ${e.javaClass.simpleName}")
        consumeViewIntent(intent)
        callback(Result.success(ViewIntentPayload(mimeType = intent.type ?: "", uri = uri.toString())))
      }
    }
  }

  private fun nameOf(context: Context, uri: Uri): String? = try {
    context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use {
      if (it.moveToFirst()) it.getString(0)?.takeIf { name -> name.isNotBlank() } else null
    } ?: uri.takeIf { it.scheme == "file" }?.lastPathSegment
  } catch (e: Exception) {
    null
  }

  override fun copyViewedFile(uri: String, mimeType: String, callback: (Result<String?>) -> Unit) {
    val context = context ?: run {
      callback(Result.success(null))
      return
    }
    ioScope.launch {
      callback(Result.success(copyUriToTempFile(context, Uri.parse(uri), mimeType)?.absolutePath))
    }
  }

  private fun consumeViewIntent(currentIntent: Intent) {
    unconsumedIntent = Intent(currentIntent).apply {
      action = null
      data = null
      type = null
    }
    activity?.intent = unconsumedIntent
  }

  /** The photo of this phone's gallery that the address stands for, if it is one of them */
  private fun extractLocalAssetId(context: Context, uri: Uri, mimeType: String): String? {
    return galleryId(context, uri) ?: findSameFileInGallery(context, uri, mimeType)
  }

  /**
   * The number at the end of the address, only where the gallery itself gave the address: other apps number their
   * files too, and their numbers stand for other photos here.
   */
  private fun galleryId(context: Context, uri: Uri): String? {
    val number = try {
      when {
        // the photo picker's addresses are numbered on their own
        uri.authority == MediaStore.AUTHORITY && uri.pathSegments.firstOrNull() != "picker" -> uri.lastPathSegment
        uri.authority == MEDIA_DOCUMENTS && DocumentsContract.isDocumentUri(context, uri) -> {
          val document = DocumentsContract.getDocumentId(uri)
          document.substringAfter(':').takeIf { document.substringBefore(':') in setOf("image", "video") }
        }
        else -> null
      }
    } catch (e: Exception) {
      Log.w(TAG, "Failed to read the address of a viewed file: ${e.javaClass.simpleName}")
      null
    }
    return number?.toLongOrNull()?.takeIf { it >= 0 }?.toString()
  }

  private fun copyUriToTempFile(context: Context, uri: Uri, mimeType: String): File? {
    return try {
      val extension = MimeTypeMap.getSingleton().getExtensionFromMimeType(mimeType)?.let { ".$it" }
      val tempFile = File.createTempFile("view_intent_", extension, context.cacheDir)
      context.contentResolver.openInputStream(uri)?.use { inputStream ->
        FileOutputStream(tempFile).use { outputStream ->
          inputStream.copyTo(outputStream)
        }
      } ?: return null
      tempFile
    } catch (_: Exception) {
      null
    }
  }

  /** A photo of the gallery with the same name, size and content: then it is that one, and can be acted on */
  private fun findSameFileInGallery(context: Context, uri: Uri, mimeType: String): String? {
    val table = when {
      mimeType.startsWith("image/") -> MediaStore.Images.Media.EXTERNAL_CONTENT_URI
      mimeType.startsWith("video/") -> MediaStore.Video.Media.EXTERNAL_CONTENT_URI
      else -> return null
    }
    return try {
      val (name, size) = nameAndSize(context, uri) ?: return null
      val candidates = context.contentResolver
        .query(
          table,
          arrayOf(MediaStore.MediaColumns._ID),
          "${MediaStore.MediaColumns.DISPLAY_NAME}=? AND ${MediaStore.MediaColumns.SIZE}=?",
          arrayOf(name, size.toString()),
          "${MediaStore.MediaColumns.DATE_MODIFIED} DESC",
        )?.use { cursor -> generateSequence { if (cursor.moveToNext()) cursor.getLong(0) else null }.toList() }
        .orEmpty()
      if (candidates.isEmpty()) {
        return null
      }
      val content = digest(context, uri) ?: return null
      candidates.firstOrNull { digest(context, ContentUris.withAppendedId(table, it))?.contentEquals(content) == true }
        ?.toString()
    } catch (e: Exception) {
      // the message can hold the file's name, so only the kind of failure
      Log.w(TAG, "Failed to look for a viewed file in the gallery: ${e.javaClass.simpleName}")
      null
    }
  }

  private fun nameAndSize(context: Context, uri: Uri): Pair<String, Long>? {
    val columns = arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE)
    return context.contentResolver.query(uri, columns, null, null, null)?.use { cursor ->
      if (!cursor.moveToFirst()) return null
      val nameColumn = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
      val sizeColumn = cursor.getColumnIndex(OpenableColumns.SIZE)
      val name = if (nameColumn >= 0) cursor.getString(nameColumn) else null
      val size = if (sizeColumn >= 0) cursor.getLong(sizeColumn) else -1L
      if (name.isNullOrBlank() || size < 0) null else name to size
    }
  }

  private fun digest(context: Context, uri: Uri): ByteArray? {
    return context.contentResolver.openInputStream(uri)?.use { input ->
      val digest = MessageDigest.getInstance("SHA-256")
      val part = ByteArray(DEFAULT_BUFFER_SIZE)
      while (true) {
        val read = input.read(part)
        if (read < 0) break
        digest.update(part, 0, read)
      }
      digest.digest()
    }
  }
}
