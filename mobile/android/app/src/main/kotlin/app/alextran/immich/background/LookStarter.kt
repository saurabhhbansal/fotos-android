package app.alextran.immich.background

import android.content.Context
import androidx.work.Worker
import androidx.work.WorkerParameters

/** Asks for time to look at pictures again and again while the phone charges. */
class LookStarter(context: Context, params: WorkerParameters) : Worker(context, params) {
  override fun doWork(): Result {
    BackgroundWorkerApiImpl.enqueueLookWorker(applicationContext)
    return Result.success()
  }
}
