package app.alextran.immich.widget

import android.content.Context
import android.graphics.Bitmap
import android.util.Log
import androidx.datastore.preferences.core.Preferences
import androidx.glance.*
import androidx.glance.appwidget.GlanceAppWidgetManager
import androidx.glance.appwidget.state.updateAppWidgetState
import androidx.work.*
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.File
import java.io.FileOutputStream
import java.util.UUID
import java.util.concurrent.TimeUnit
import androidx.glance.appwidget.state.getAppWidgetState
import androidx.glance.state.PreferencesGlanceStateDefinition
import app.alextran.immich.R
import app.alextran.immich.widget.model.*
import java.time.LocalDate

class ImageDownloadWorker(
  private val context: Context,
  workerParameters: WorkerParameters
) : CoroutineWorker(context, workerParameters) {

  companion object {

    private val uniqueWorkName = ImageDownloadWorker::class.java.simpleName

    private fun buildInputData(appWidgetId: Int, widgetType: WidgetType): Data {
      return Data.Builder()
        .putString(kWorkerWidgetType, widgetType.toString())
        .putInt(kWorkerWidgetID, appWidgetId)
        .build()
    }

    fun enqueuePeriodic(context: Context, appWidgetId: Int, widgetType: WidgetType) {
      val manager = WorkManager.getInstance(context)

      val workRequest = PeriodicWorkRequestBuilder<ImageDownloadWorker>(
        20, TimeUnit.MINUTES
      )
        .setInputData(buildInputData(appWidgetId, widgetType))
        .addTag(appWidgetId.toString())
        .build()

      manager.enqueueUniquePeriodicWork(
        "$uniqueWorkName-$appWidgetId",
        ExistingPeriodicWorkPolicy.UPDATE,
        workRequest
      )
    }

    fun singleShot(context: Context, appWidgetId: Int, widgetType: WidgetType) {
      val manager = WorkManager.getInstance(context)

      val workRequest = OneTimeWorkRequestBuilder<ImageDownloadWorker>()
        .setInputData(buildInputData(appWidgetId, widgetType))
        .addTag(appWidgetId.toString())
        .build()

      manager.enqueueUniqueWork(
        "$uniqueWorkName-$appWidgetId-singleShot",
        ExistingWorkPolicy.REPLACE,
        workRequest
      )
    }

    suspend fun cancel(context: Context, appWidgetId: Int) {
      WorkManager.getInstance(context).cancelAllWorkByTag(appWidgetId.toString())

      // delete cached image
      val glanceId = GlanceAppWidgetManager(context).getGlanceIdBy(appWidgetId)
      val widgetConfig = getAppWidgetState(context, PreferencesGlanceStateDefinition, glanceId)
      val currentImgUUID = widgetConfig[kImageUUID]

      if (!currentImgUUID.isNullOrEmpty()) {
        val file = File(context.cacheDir, imageFilename(currentImgUUID))
        file.delete()
      }
    }
  }

  override suspend fun doWork(): Result {
    return try {
      val widgetType = WidgetType.valueOf(inputData.getString(kWorkerWidgetType) ?: "")
      val widgetId = inputData.getInt(kWorkerWidgetID, -1)
      val glanceId = GlanceAppWidgetManager(context).getGlanceIdBy(widgetId)
      val widgetConfig = getAppWidgetState(context, PreferencesGlanceStateDefinition, glanceId)
      val currentImgUUID = widgetConfig[kImageUUID]

      val pack = WidgetPack.load(context)
      val entry = when (widgetType) {
        WidgetType.RANDOM -> pack?.let { random(it, widgetConfig) }
        WidgetType.MEMORIES -> pack?.let(::memory)
      }

      if (entry == null) {
        // signed out, or nothing is left that may be shown
        currentImgUUID?.let { deleteImage(it) }
        updateWidget(glanceId, "", "", "fotos://home", if (pack == null) WidgetState.LOG_IN else WidgetState.EMPTY)
        return Result.success()
      }

      // clear current image if it exists
      if (!currentImgUUID.isNullOrEmpty()) {
        deleteImage(currentImgUUID)
      }

      // save a new image
      val imgUUID = UUID.randomUUID().toString()
      saveImage(entry.image, imgUUID)

      // trigger the update routine with new image uuid
      updateWidget(glanceId, imgUUID, entry.subtitle, entry.deeplink)

      Result.success()
    } catch (e: Exception) {
      Log.e(uniqueWorkName, "Error while loading image", e)
      if (runAttemptCount < 10) {
        Result.retry()
      } else {
        Result.failure()
      }
    }
  }

  private suspend fun updateWidget(
    glanceId: GlanceId,
    imageUUID: String,
    subtitle: String?,
    deeplink: String?,
    widgetState: WidgetState = WidgetState.SUCCESS
  ) {
    updateAppWidgetState(context, glanceId) { prefs ->
      prefs[kNow] = System.currentTimeMillis()
      prefs[kImageUUID] = imageUUID
      prefs[kWidgetState] = widgetState.toString()
      prefs[kSubtitleText] = subtitle ?: ""
      prefs[kDeeplinkURL] = deeplink ?: ""
    }

    PhotoWidget().update(context,glanceId)
  }

  private fun random(pack: WidgetPack, widgetConfig: Preferences): WidgetEntry? {
    val album = widgetConfig[kSelectedAlbum].orEmpty()
    val name = if (widgetConfig[kShowAlbumName] == true) widgetConfig[kSelectedAlbumName] else null
    // an album that was just chosen has no pictures here before the app was used once more
    val (chosen, subtitle) = pack.any(album)?.let { it to name } ?: ((pack.any(WidgetPack.START) ?: pack.any(WidgetPack.ALL)) to null)
    val (id, image) = chosen ?: return null
    return WidgetEntry(image, subtitle, assetDeeplink(id))
  }

  private fun memory(pack: WidgetPack): WidgetEntry? {
    val today = LocalDate.now()
    pack.memory(today)?.let { (memory, image) ->
      val years = today.year - memory.year
      return WidgetEntry(
        image,
        context.resources.getQuantityString(R.plurals.widget_years_ago, years, years),
        assetDeeplink(memory.id)
      )
    }
    val (id, image) = pack.any(WidgetPack.START) ?: pack.any(WidgetPack.ALL) ?: return null
    return WidgetEntry(image, null, assetDeeplink(id))
  }

  private suspend fun deleteImage(uuid: String) = withContext(Dispatchers.IO) {
    val file = File(context.cacheDir, imageFilename(uuid))
    file.delete()
  }

  private suspend fun saveImage(bitmap: Bitmap, uuid: String) = withContext(Dispatchers.IO) {
    val file = File(context.cacheDir, imageFilename(uuid))
    FileOutputStream(file).use { out ->
      bitmap.compress(Bitmap.CompressFormat.JPEG, 90, out)
    }
  }
}
