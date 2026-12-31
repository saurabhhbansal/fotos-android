package app.alextran.immich.background

import android.app.NotificationManager
import android.app.job.JobParameters
import android.app.job.JobService
import android.os.Build
import android.util.Log
import androidx.annotation.RequiresApi

private const val TAG = "BackupJobService"
private const val NOTIFICATION_ID = 101

/** Keeps the backup that somebody started with a tap going after the app is left, for as long as Android allows. */
@RequiresApi(Build.VERSION_CODES.UPSIDE_DOWN_CAKE)
class BackupJobService : JobService(), BackupHold.Holder {
  private var params: JobParameters? = null

  override val isLong = true

  override fun onStartJob(params: JobParameters): Boolean {
    setNotification(
      params, NOTIFICATION_ID, BackupHold.notification(this), JOB_END_NOTIFICATION_POLICY_REMOVE
    )
    if (!BackupHold.isRunning) {
      // the app was closed meanwhile
      BackgroundWorkerApiImpl.enqueueBackgroundWorker(this)
      return false
    }
    this.params = params
    BackupHold.add(this)
    return true
  }

  override fun onStopJob(params: JobParameters): Boolean {
    Log.i(TAG, "Android ends the job, reason ${params.stopReason}")
    this.params = null
    BackupHold.remove(this)
    if (params.stopReason == JobParameters.STOP_REASON_USER) {
      BackupHold.stop(this)
      return false
    }
    // the short runs go on with what is left
    if (BackupHold.isRunning) {
      BackupHold.leave(this)
    }
    return false
  }

  override fun onBackupEnded(isAppGone: Boolean) {
    val params = params ?: return
    this.params = null
    if (isAppGone) {
      BackgroundWorkerApiImpl.enqueueBackgroundWorker(this)
    }
    jobFinished(params, false)
  }

  override fun onProgress() {
    if (params != null) {
      getSystemService(NotificationManager::class.java)
        .notify(NOTIFICATION_ID, BackupHold.notification(this))
    }
  }

  override fun onDestroy() {
    BackupHold.remove(this)
    super.onDestroy()
  }
}
