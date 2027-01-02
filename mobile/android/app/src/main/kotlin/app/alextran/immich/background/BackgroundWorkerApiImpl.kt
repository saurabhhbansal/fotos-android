package app.alextran.immich.background

import android.content.Context
import android.os.BatteryManager
import android.provider.MediaStore
import android.util.Log
import androidx.work.BackoffPolicy
import androidx.work.Constraints
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.ExistingWorkPolicy
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import io.flutter.embedding.engine.FlutterEngineCache
import io.flutter.plugin.common.BinaryMessenger
import java.util.concurrent.TimeUnit

private const val TAG = "BackgroundWorkerApiImpl"

class BackgroundWorkerApiImpl(context: Context, private val messenger: BinaryMessenger) :
  BackgroundWorkerFgHostApi {
  private val ctx: Context = context.applicationContext

  override fun enable(isBackupOn: Boolean) {
    BackgroundWorkerPreferences(ctx).isBackupOn = isBackupOn
    if (isBackupOn) {
      enqueueMediaObserver(ctx)
      enqueuePeriodicWorker(ctx)
    } else {
      cancelBackup()
    }
    enqueueLookStarter(ctx)
  }

  override fun saveNotificationMessage(title: String, body: String, stopLabel: String) {
    BackgroundWorkerPreferences(ctx).updateNotificationConfig(title, body, stopLabel)
  }

  override fun configure(settings: BackgroundWorkerSettings) {
    BackgroundWorkerPreferences(ctx).updateSettings(settings)
    if (BackgroundWorkerPreferences(ctx).isBackupOn) {
      enqueueMediaObserver(ctx)
      enqueuePeriodicWorker(ctx)
    }
  }

  private fun cancelBackup() {
    WorkManager.getInstance(ctx).apply {
      cancelUniqueWork(OBSERVER_WORKER_NAME)
      cancelUniqueWork(BACKGROUND_WORKER_NAME)
      cancelUniqueWork(RETRY_WORKER_NAME)
      cancelUniqueWork(ASKED_WORKER_NAME)
      cancelUniqueWork(PERIODIC_WORKER_NAME)
    }
  }

  override fun disable() {
    BackgroundWorkerPreferences(ctx).isBackupOn = false
    cancelBackup()
    WorkManager.getInstance(ctx).apply {
      cancelUniqueWork(LOOK_STARTER_NAME)
      cancelUniqueWork(LOOK_WORKER_NAME)
    }
    Log.i(TAG, "Cancelled background upload tasks")
  }

  override fun wasLaunchedInBackground(): Boolean {
    // iOS only
    return false
  }

  override fun backupBegan(isAsked: Boolean, left: Long) =
    BackupHold.begin(ctx, messenger, isAsked, left.toInt())

  override fun backupProgress(text: String, done: Long, total: Long) =
    BackupHold.progress(text, done.toInt(), total.toInt())

  override fun backupEnded() = BackupHold.end()

  override fun restoreBegan(title: String, stopLabel: String) =
    BackupHold.beginRestore(ctx, messenger, title, stopLabel)

  override fun backUpAfterLeaving() = BackupHold.leave(ctx)

  override fun isCharging(): Boolean = ctx.getSystemService(BatteryManager::class.java).isCharging

  companion object {
    private const val ASKED_WORKER_NAME = "immich/BackgroundWorkerAskedV1"
    private const val BACKGROUND_WORKER_NAME = "immich/BackgroundWorkerV1"
    private const val RETRY_WORKER_NAME = "immich/BackgroundWorkerRetryV1"
    private const val OBSERVER_WORKER_NAME = "immich/MediaObserverV1"
    private const val PERIODIC_WORKER_NAME = "immich/PeriodicBackgroundWorkerV1"
    private const val LOOK_STARTER_NAME = "fotos/LookStarterV1"
    private const val LOOK_WORKER_NAME = "fotos/LookWorkerV1"
    const val ENGINE_CACHE_KEY = "immich::background_worker::engine"
    const val RETRY_TAG = "immich/retryWhenConnected"
    const val LOOK_TAG = "fotos/look"


    fun enqueueMediaObserver(ctx: Context) {
      val settings = BackgroundWorkerPreferences(ctx).getSettings()
      val constraints = Constraints.Builder().apply {
        addContentUriTrigger(MediaStore.Images.Media.INTERNAL_CONTENT_URI, true)
        addContentUriTrigger(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, true)
        addContentUriTrigger(MediaStore.Video.Media.INTERNAL_CONTENT_URI, true)
        addContentUriTrigger(MediaStore.Video.Media.EXTERNAL_CONTENT_URI, true)
        setTriggerContentUpdateDelay(settings.minimumDelaySeconds, TimeUnit.SECONDS)
        setTriggerContentMaxDelay(settings.minimumDelaySeconds * 10, TimeUnit.SECONDS)
        setRequiresCharging(settings.requiresCharging)
      }.build()

      val work = OneTimeWorkRequestBuilder<MediaObserver>()
        .setConstraints(constraints)
        .build()
      WorkManager.getInstance(ctx)
        .enqueueUniqueWork(OBSERVER_WORKER_NAME, ExistingWorkPolicy.REPLACE, work)

      Log.i(
        TAG,
        "Enqueued media observer worker with name: $OBSERVER_WORKER_NAME and settings: $settings"
      )
    }

    fun enqueuePeriodicWorker(ctx: Context) {
      val settings = BackgroundWorkerPreferences(ctx).getSettings()
      val constraints = Constraints.Builder().apply {
        setRequiresCharging(settings.requiresCharging)
      }.build()

      val work =
        PeriodicWorkRequestBuilder<PeriodicWorker>(
          1,
          TimeUnit.HOURS,
          15,
          TimeUnit.MINUTES
        ).setConstraints(constraints)
          .build()

      WorkManager.getInstance(ctx)
        .enqueueUniquePeriodicWork(PERIODIC_WORKER_NAME, ExistingPeriodicWorkPolicy.UPDATE, work)

      Log.i(TAG, "Enqueued periodic background worker with name: $PERIODIC_WORKER_NAME")
    }

    /** Search and people: the pictures are looked at on the charger, whether or not there is a backup or a connection. */
    fun enqueueLookStarter(ctx: Context) {
      val constraints = Constraints.Builder().setRequiresCharging(true).build()
      WorkManager.getInstance(ctx).enqueueUniquePeriodicWork(
        LOOK_STARTER_NAME,
        ExistingPeriodicWorkPolicy.KEEP,
        PeriodicWorkRequestBuilder<LookStarter>(1, TimeUnit.HOURS).setConstraints(constraints).build()
      )
    }

    /** [isNext]: right after the one that is ending now, as Android lets each run for ten minutes only */
    fun enqueueLookWorker(ctx: Context, isNext: Boolean = false) {
      val constraints = Constraints.Builder().setRequiresCharging(true).build()
      WorkManager.getInstance(ctx).enqueueUniqueWork(
        LOOK_WORKER_NAME,
        if (isNext) ExistingWorkPolicy.APPEND_OR_REPLACE else ExistingWorkPolicy.KEEP,
        OneTimeWorkRequestBuilder<BackgroundWorker>().setConstraints(constraints).addTag(LOOK_TAG).build()
      )
    }

    /** Before Android 14: started while the app is in front, so that it may show itself as a foreground service */
    fun enqueueAskedWorker(ctx: Context) {
      WorkManager.getInstance(ctx).enqueueUniqueWork(
        ASKED_WORKER_NAME,
        ExistingWorkPolicy.KEEP,
        OneTimeWorkRequestBuilder<BackgroundWorker>().build()
      )
    }

    /** [isNext]: right after the one that is ending now */
    fun enqueueBackgroundWorker(ctx: Context, isNext: Boolean = false) {
      if (!BackgroundWorkerPreferences(ctx).isBackupOn) {
        return
      }
      val constraints = Constraints.Builder().setRequiresBatteryNotLow(true).build()
      val work = OneTimeWorkRequestBuilder<BackgroundWorker>()
        .setConstraints(constraints)
        .setBackoffCriteria(BackoffPolicy.EXPONENTIAL, 1, TimeUnit.MINUTES)
        .build()
      WorkManager.getInstance(ctx)
        .enqueueUniqueWork(
          BACKGROUND_WORKER_NAME,
          if (isNext) ExistingWorkPolicy.APPEND_OR_REPLACE else ExistingWorkPolicy.KEEP,
          work
        )

      Log.i(TAG, "Enqueued background worker with name: $BACKGROUND_WORKER_NAME")
    }

    fun enqueueBackgroundWorkerWhenConnected(ctx: Context) {
      if (!BackgroundWorkerPreferences(ctx).isBackupOn) {
        return
      }
      val settings = BackgroundWorkerPreferences(ctx).getSettings()
      val constraints = Constraints.Builder().apply {
        setRequiredNetworkType(NetworkType.CONNECTED)
        setRequiresBatteryNotLow(true)
        setRequiresCharging(settings.requiresCharging)
      }.build()
      val work = OneTimeWorkRequestBuilder<BackgroundWorker>()
        .setConstraints(constraints)
        .setBackoffCriteria(BackoffPolicy.EXPONENTIAL, 1, TimeUnit.MINUTES)
        .addTag(RETRY_TAG)
        .build()
      WorkManager.getInstance(ctx)
        .enqueueUniqueWork(RETRY_WORKER_NAME, ExistingWorkPolicy.KEEP, work)

      Log.i(TAG, "Enqueued background worker to run once connected")
    }

    fun isBackgroundWorkerRunning(): Boolean {
      // Easier to check if the engine is cached as we always cache the engine when starting the worker
      // and remove it when the worker is finished
      return FlutterEngineCache.getInstance().get(ENGINE_CACHE_KEY) != null
    }

    fun cancelBackgroundWorker(ctx: Context) {
      WorkManager.getInstance(ctx).cancelUniqueWork(BACKGROUND_WORKER_NAME)
      WorkManager.getInstance(ctx).cancelUniqueWork(RETRY_WORKER_NAME)
      WorkManager.getInstance(ctx).cancelUniqueWork(LOOK_WORKER_NAME)
      FlutterEngineCache.getInstance().remove(ENGINE_CACHE_KEY)

      Log.i(TAG, "Cancelled background upload task")
    }
  }
}
