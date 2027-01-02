package app.alextran.immich.background

import android.app.NotificationManager
import android.content.Context
import android.content.pm.ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.Log
import androidx.work.ForegroundInfo
import androidx.work.ListenableWorker
import androidx.work.WorkerParameters
import app.alextran.immich.MainActivity
import com.google.common.util.concurrent.Futures
import com.google.common.util.concurrent.ListenableFuture
import com.google.common.util.concurrent.SettableFuture
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterEngineCache
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.embedding.engine.loader.FlutterLoader
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference

private const val TAG = "BackgroundWorker"

class BackgroundWorker(context: Context, params: WorkerParameters) :
  ListenableWorker(context, params), BackgroundWorkerBgHostApi, BackupHold.Holder {
  private val ctx: Context = context.applicationContext

  /// The Flutter loader that loads the native Flutter library and resources.
  /// This must be initialized before starting the Flutter engine.
  private var loader: FlutterLoader = FlutterInjector.instance().flutterLoader()

  /// The Flutter engine created specifically for background execution.
  /// This is a separate instance from the main Flutter engine that handles the UI.
  /// It operates in its own isolate and doesn't share memory with the main engine.
  /// Must be properly started, registered, and torn down during background execution.
  private var engine: FlutterEngine? = null

  // Used to call methods on the flutter side
  private var flutterApi: BackgroundWorkerFlutterApi? = null

  /// Result returned when the background task completes. This is used to signal
  /// to the WorkManager that the task has finished, either successfully or with failure.
  private val completionHandler: SettableFuture<Result> = SettableFuture.create()

  /// Flag to track whether the background task has completed to prevent duplicate completions
  private var isComplete = false

  private val notificationManager =
    ctx.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager

  private var foregroundFuture: ListenableFuture<Void>? = null

  companion object {
    private const val NOTIFICATION_ID = 100

    /// How long Android lets ordinary work run
    private const val RUN_MINUTES = 10L
    private val activeWorker = AtomicReference<BackgroundWorker?>(null)
  }

  /// Only looks at pictures. A backup goes first.
  private val isLook = tags.contains(BackgroundWorkerApiImpl.LOOK_TAG)

  override fun startWork(): ListenableFuture<Result> {
    if (BackupHold.isRunning) {
      return if (isLook) Futures.immediateFuture(Result.success()) else hold()
    }

    val active = activeWorker.get()
    if (!isLook && active != null && active.isLook) {
      Log.i(TAG, "Pictures are being looked at, taking over in a moment")
      active.close()
      return Futures.immediateFuture(Result.retry())
    }

    if (!activeWorker.compareAndSet(null, this)) {
      Log.i(TAG, "Another background worker is running, skipping")
      return Futures.immediateFuture(Result.success())
    }

    if (BackgroundWorkerPreferences(ctx).isLocked() && BackgroundEngineLock.connectEngines > 0) {
      Log.i(TAG, "Foreground engine active, skipping background worker")
      activeWorker.compareAndSet(this, null)
      return Futures.immediateFuture(Result.success())
    }

    try {
      Log.i(TAG, "Starting background upload worker")

      if (!loader.initialized()) {
        loader.startInitialization(ctx)
      }

      loader.ensureInitializationCompleteAsync(ctx, null, Handler(Looper.getMainLooper())) {
        if (isStopped || isComplete) {
          return@ensureInitializationCompleteAsync
        }

        engine = FlutterEngine(ctx)
        FlutterEngineCache.getInstance().put(BackgroundWorkerApiImpl.ENGINE_CACHE_KEY, engine!!)

        // Register custom plugins
        MainActivity.registerPlugins(ctx, engine!!)
        flutterApi =
          BackgroundWorkerFlutterApi(binaryMessenger = engine!!.dartExecutor.binaryMessenger)
        BackgroundWorkerBgHostApi.setUp(
          binaryMessenger = engine!!.dartExecutor.binaryMessenger,
          api = this
        )

        engine!!.dartExecutor.executeDartEntrypoint(
          DartExecutor.DartEntrypoint(
            loader.findAppBundlePath(),
            "package:immich_mobile/domain/services/background_worker.service.dart",
            "backgroundSyncNativeEntrypoint"
          )
        )
      }

      return completionHandler
    } catch (error: Throwable) {
      activeWorker.compareAndSet(this, null)
      throw error
    }
  }

  /**
   * Called by the Flutter side when it has finished initialization and is ready to receive commands.
   * Routes the appropriate task type (refresh or processing) to the corresponding Flutter method.
   * This method acts as a bridge between the native Android background task system and Flutter.
   */
  override fun onInitialized() {
    if (isLook) {
      flutterApi?.onAndroidLook(maxMinutesArg = RUN_MINUTES) { handleHostResult(it) }
    } else {
      flutterApi?.onAndroidUpload(maxMinutesArg = RUN_MINUTES) { handleHostResult(it) }
    }
  }

  /** The notification of a run of its own, once something is sent. It goes away when the run ends. */
  override fun showProgress(text: String, done: Long, total: Long) {
    if (!isComplete) {
      val notification = BackupHold.notification(ctx, text, done.toInt(), total.toInt())
      notificationManager.notify(NOTIFICATION_ID, notification)
    }
  }

  /** As a foreground service only for a backup that somebody started with a tap (Google Play) */
  private fun showNotification() {
    val notification = BackupHold.notification(ctx)
    if (!isLong) {
      notificationManager.notify(NOTIFICATION_ID, notification)
      return
    }
    foregroundFuture =
      setForegroundAsync(ForegroundInfo(NOTIFICATION_ID, notification, FOREGROUND_SERVICE_TYPE_DATA_SYNC))
  }

  // The app sends by itself and is only kept alive

  override val isLong: Boolean
    get() = isHolding && isAskedWork && Build.VERSION.SDK_INT < Build.VERSION_CODES.UPSIDE_DOWN_CAKE

  private var isHolding = false
  private var isAskedWork = false
  private val mainHandler = Handler(Looper.getMainLooper())

  /** Android ends ordinary work after ten minutes. A new one takes over just before. */
  private val passOn = object : Runnable {
    override fun run() {
      if (!isHolding) {
        return
      }
      val isForeground = foregroundFuture?.let { future ->
        future.isDone && runCatching { future.get() }.isSuccess
      } ?: false
      if (isForeground) {
        return
      }
      BackupHold.remove(this@BackgroundWorker)
      // (while the app is in front nothing needs to keep it alive)
      if (!BackgroundWorkerPreferences(ctx).isLocked()) {
        BackgroundWorkerApiImpl.enqueueBackgroundWorker(ctx, isNext = true)
      }
      letGo()
    }
  }

  private fun hold(): ListenableFuture<Result> {
    Log.i(TAG, "The app is backing up, keeping it alive")
    isHolding = true
    isAskedWork = BackupHold.isAsked
    BackupHold.add(this)
    showNotification()
    mainHandler.postDelayed(passOn, TimeUnit.MINUTES.toMillis(RUN_MINUTES - 1))
    return completionHandler
  }

  private fun letGo() {
    isHolding = false
    isComplete = true
    mainHandler.removeCallbacks(passOn)
    waitForForegroundPromotion()
    notificationManager.cancel(NOTIFICATION_ID)
    completionHandler.set(Result.success())
  }

  override fun onBackupEnded(isAppGone: Boolean) {
    if (!isHolding) {
      return
    }
    if (isAppGone) {
      BackgroundWorkerApiImpl.enqueueBackgroundWorker(ctx, isNext = true)
    }
    letGo()
  }

  override fun onProgress() {
    if (isHolding) {
      notificationManager.notify(NOTIFICATION_ID, BackupHold.notification(ctx))
    }
  }

  override fun close() {
    if (isComplete) {
      return
    }

    val api = flutterApi
    if (api == null) {
      Handler(Looper.getMainLooper()).postAtFrontOfQueue {
        complete(Result.failure())
      }
      return
    }

    Handler(Looper.getMainLooper()).postAtFrontOfQueue {
      api.cancel {
        complete(Result.failure())
      }
    }

    waitForForegroundPromotion()

    Handler(Looper.getMainLooper()).postDelayed({
      complete(Result.failure())
    }, 5000)
  }

  /**
   * Called when the system has to stop this worker because constraints are
   * no longer met or the system needs resources for more important tasks
   * This is also called when the worker has been explicitly cancelled or replaced
   */
  override fun onStopped() {
    Log.d(TAG, "About to stop BackupWorker")
    if (isHolding) {
      mainHandler.post {
        BackupHold.remove(this)
        if (isHolding) {
          letGo()
        }
      }
      return
    }
    close()
  }

  private fun handleHostResult(result: kotlin.Result<BackgroundRun>) {
    if (isComplete) {
      return
    }

    result.fold(
      onSuccess = { run ->
        val needsRetry = run == BackgroundRun.RETRY
        if (run == BackgroundRun.MORE) {
          if (isLook) {
            BackgroundWorkerApiImpl.enqueueLookWorker(ctx, isNext = true)
          } else {
            BackgroundWorkerApiImpl.enqueueBackgroundWorker(ctx, isNext = true)
          }
        }
        // The connected worker cannot enqueue itself while it is running, so it retries in place
        if (needsRetry && !tags.contains(BackgroundWorkerApiImpl.RETRY_TAG)) {
          BackgroundWorkerApiImpl.enqueueBackgroundWorkerWhenConnected(ctx)
          complete(Result.success())
        } else {
          complete(if (needsRetry) Result.retry() else Result.success())
        }
      },
      onFailure = { _ -> onStopped() }
    )
  }

  /**
   * Cleans up resources by destroying the Flutter engine context and invokes the completion handler.
   * This method ensures that the background task is marked as complete, releases the Flutter engine,
   * and notifies the caller of the task's success or failure. This is the final step in the
   * background task lifecycle and should only be called once per task instance.
   *
   * - Parameter success: Indicates whether the background task completed successfully
   */
  private fun complete(success: Result) {
    Log.d(TAG, "About to complete BackupWorker with result: $success")
    isComplete = true
    if (engine != null) {
      MainActivity.cancelPlugins(engine!!)
    }
    engine?.destroy()
    engine = null
    flutterApi = null
    notificationManager.cancel(NOTIFICATION_ID)
    FlutterEngineCache.getInstance().remove(BackgroundWorkerApiImpl.ENGINE_CACHE_KEY)
    activeWorker.compareAndSet(this, null)
    waitForForegroundPromotion()
    completionHandler.set(success)
  }

  /**
   *  Calls to setForegroundAsync() that do not complete before completion of a ListenableWorker will signal an IllegalStateException
   * https://android-review.googlesource.com/c/platform/frameworks/support/+/1262743
   * Wait for a short period of time for the foreground promotion to complete before completing the worker
   */
  private fun waitForForegroundPromotion() {
    val foregroundFuture = this.foregroundFuture
    if (foregroundFuture != null && !foregroundFuture.isCancelled && !foregroundFuture.isDone) {
      try {
        foregroundFuture.get(500, TimeUnit.MILLISECONDS)
      } catch (e: Exception) {
        // ignored, there is nothing to be done
      }
    }
  }
}
