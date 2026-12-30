package app.alextran.immich.background

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.job.JobInfo
import android.app.job.JobScheduler
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.os.Build
import android.util.Log
import androidx.core.app.NotificationCompat
import app.alextran.immich.MainActivity
import app.alextran.immich.R
import io.flutter.plugin.common.BinaryMessenger

private const val TAG = "BackupHold"

/**
 * The backup that runs in the app itself. When the app is left it simply goes on, as long as something keeps the
 * process alive: a [BackgroundWorker] for a few minutes at a time, or, for a backup that somebody started with a tap, a
 * job with a notification ([BackupJobService], before Android 14 a foreground service). So app and worker never both
 * send. All of this happens on the main thread.
 */
object BackupHold {
  interface Holder {
    /** Whether Android lets it run for hours */
    val isLong: Boolean

    /** The backup is over, or, with [isAppGone], the app was closed in the middle of it. */
    fun onBackupEnded(isAppGone: Boolean)

    fun onProgress()
  }

  const val NOTIFICATION_CHANNEL_ID = "immich::background_worker::notif"

  /** Fewer are done in a few minutes, without a notification that stays */
  private const val ENOUGH = 10
  private const val JOB_ID = 8501

  private var messenger: BinaryMessenger? = null
  private val holders = LinkedHashSet<Holder>()
  private var done = 0
  private var total = 0
  private var text: String? = null

  /** Whether somebody started this backup with a tap */
  var isAsked = false
    private set

  val isRunning get() = messenger != null

  fun begin(ctx: Context, messenger: BinaryMessenger, isAsked: Boolean, left: Int) {
    this.messenger = messenger
    this.isAsked = isAsked && left >= ENOUGH
    done = 0
    total = left
    text = null
    if (this.isAsked) {
      startLong(ctx)
    }
  }

  fun progress(text: String, done: Int, total: Int) {
    this.text = text
    this.done = done
    this.total = total
    holders.toList().forEach { it.onProgress() }
  }

  fun end() = finish(false)

  /** The app was closed. What is left goes on in a worker of its own. */
  fun engineGone(messenger: BinaryMessenger) {
    if (this.messenger === messenger) {
      finish(true)
    }
  }

  private fun finish(isAppGone: Boolean) {
    if (messenger == null) {
      return
    }
    messenger = null
    isAsked = false
    val all = holders.toList()
    holders.clear()
    all.forEach { it.onBackupEnded(isAppGone) }
  }

  fun add(holder: Holder) {
    holders.add(holder)
  }

  fun remove(holder: Holder) {
    holders.remove(holder)
  }

  /** The app was left: what is still to be sent goes on now, not at the next hour. */
  fun leave(ctx: Context) {
    if (!isRunning || holders.none { it.isLong }) {
      BackgroundWorkerApiImpl.enqueueBackgroundWorker(ctx)
    }
  }

  fun stop(ctx: Context) {
    val messenger = messenger
    if (messenger != null) {
      BackupHoldFlutterApi(messenger).onStop { }
    } else {
      BackgroundWorkerApiImpl.cancelBackgroundWorker(ctx)
    }
  }

  private fun startLong(ctx: Context) {
    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
      BackgroundWorkerApiImpl.enqueueAskedWorker(ctx)
      return
    }
    try {
      val job = JobInfo.Builder(JOB_ID, ComponentName(ctx, BackupJobService::class.java))
        .setUserInitiated(true)
        .setRequiredNetworkType(JobInfo.NETWORK_TYPE_ANY)
        .build()
      val result = ctx.getSystemService(JobScheduler::class.java).schedule(job)
      Log.i(TAG, "Backup started by hand, job accepted: ${result == JobScheduler.RESULT_SUCCESS}")
    } catch (e: RuntimeException) {
      // the short runs are left
      Log.w(TAG, "Android does not allow the long job", e)
    }
  }

  fun notification(ctx: Context): Notification {
    ctx.getSystemService(NotificationManager::class.java).createNotificationChannel(
      NotificationChannel(
        NOTIFICATION_CHANNEL_ID,
        ctx.getString(R.string.background_worker_notification_channel_name),
        NotificationManager.IMPORTANCE_LOW
      )
    )
    val preferences = BackgroundWorkerPreferences(ctx)
    val (title, body) = preferences.getNotificationConfig()
    val flags = PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
    val open = Intent(ctx, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
    val stop = Intent(ctx, BackupStopReceiver::class.java)
    return NotificationCompat.Builder(ctx, NOTIFICATION_CHANNEL_ID)
      .setSmallIcon(R.drawable.notification_icon)
      .setOnlyAlertOnce(true)
      .setOngoing(true)
      .setTicker(title)
      .setContentTitle(title)
      .setContentText(if (isRunning) text ?: body else body)
      .setProgress(if (isRunning) total else 0, done, false)
      .setContentIntent(PendingIntent.getActivity(ctx, 0, open, flags))
      .addAction(0, preferences.getStopLabel(), PendingIntent.getBroadcast(ctx, 0, stop, flags))
      .build()
  }
}

/** "Stop" in the notification */
class BackupStopReceiver : BroadcastReceiver() {
  override fun onReceive(context: Context, intent: Intent) = BackupHold.stop(context.applicationContext)
}
