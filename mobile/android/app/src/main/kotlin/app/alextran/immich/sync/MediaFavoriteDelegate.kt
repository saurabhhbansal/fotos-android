package app.alextran.immich.sync

import android.app.Activity
import android.content.ContentUris
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.MediaStore
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.PluginRegistry

/** Sets favorites in the phone's gallery. Android grants this without asking, but only through an activity. */
class MediaFavoriteDelegate(
  context: Context,
  private val favoriteRequestCode: Int = 1003,
) : PluginRegistry.ActivityResultListener {
  private val ctx = context.applicationContext
  private var activityBinding: ActivityPluginBinding? = null
  private var pendingResult: ((Result<Boolean>) -> Unit)? = null

  fun setFavorites(
    images: List<String>,
    videos: List<String>,
    isFavorite: Boolean,
    callback: (Result<Boolean>) -> Unit,
  ) {
    val uris = urisOf(images, MediaStore.Images.Media.EXTERNAL_CONTENT_URI) +
      urisOf(videos, MediaStore.Video.Media.EXTERNAL_CONTENT_URI)
    val activity = activityBinding?.activity
    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R || activity == null || pendingResult != null || uris.isEmpty()) {
      callback(Result.success(false))
      return
    }

    try {
      val pendingIntent = MediaStore.createFavoriteRequest(ctx.contentResolver, uris, isFavorite)
      pendingResult = callback
      activity.startIntentSenderForResult(pendingIntent.intentSender, favoriteRequestCode, null, 0, 0, 0)
    } catch (e: Exception) {
      pendingResult = null
      callback(Result.failure(FlutterError("FAVORITE_ERROR", "Error creating or starting favorite request", e.toString())))
    }
  }

  private fun urisOf(ids: List<String>, collection: Uri): List<Uri> =
    ids.mapNotNull { it.toLongOrNull() }.map { ContentUris.withAppendedId(collection, it) }

  fun onAttachedToActivity(binding: ActivityPluginBinding) {
    activityBinding = binding
    binding.addActivityResultListener(this)
  }

  fun onDetachedFromActivity() {
    finish(false)
    activityBinding?.removeActivityResultListener(this)
    activityBinding = null
  }

  override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
    if (requestCode != favoriteRequestCode) {
      return false
    }
    finish(resultCode == Activity.RESULT_OK)
    return true
  }

  private fun finish(isDone: Boolean) {
    val callback = pendingResult ?: return
    pendingResult = null
    callback(Result.success(isDone))
  }
}
