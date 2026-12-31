package app.alextran.immich.widget

import android.appwidget.AppWidgetManager
import android.content.Context
import androidx.glance.appwidget.GlanceAppWidgetReceiver
import androidx.work.CoroutineWorker
import androidx.work.ExistingWorkPolicy
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import java.util.concurrent.TimeUnit

class BackupReceiver : GlanceAppWidgetReceiver() {
  override val glanceAppWidget = BackupWidget()

  /** Drawn anew each half hour, and whenever the app has told something. */
  override fun onUpdate(context: Context, appWidgetManager: AppWidgetManager, appWidgetIds: IntArray) {
    super.onUpdate(context, appWidgetManager, appWidgetIds)
    CoroutineScope(Dispatchers.Default).launch { BackupWidget.redraw(context) }
    if (BackupGlance.load(context)?.state == "working") {
      // "Backing Up" ends by itself when nothing is heard any more
      val look = OneTimeWorkRequestBuilder<BackupLookWorker>()
        .setInitialDelay(BackupGlance.WORKS_FOR + 1000, TimeUnit.MILLISECONDS)
        .build()
      WorkManager.getInstance(context).enqueueUniqueWork("backup-widget", ExistingWorkPolicy.REPLACE, look)
    }
  }
}

class BackupLookWorker(private val context: Context, parameters: WorkerParameters) : CoroutineWorker(context, parameters) {
  override suspend fun doWork(): Result {
    BackupWidget.redraw(context)
    return Result.success()
  }
}
