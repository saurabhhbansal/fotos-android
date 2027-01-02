package app.alextran.immich.widget

import android.content.Context
import android.text.format.DateUtils
import app.alextran.immich.R
import app.alextran.immich.widget.model.BackupStatus
import com.google.gson.Gson
import java.io.File
import java.text.NumberFormat

/** What the widget "Backup" shows of the file that the app writes, see `backup_glance.dart`. */
class BackupGlance(val icon: Int, val tint: Long, val title: String, val lines: List<String>) {
  companion object {
    private const val GREEN = 0xFF2E9E4F
    private const val BLUE = 0xFF2F7DE1
    private const val ORANGE = 0xFFE08600
    private const val GRAY = 0xFF8A8A8E

    /** "Backing Up" holds only while the app says so again and again: without news it is what is left that counts. */
    const val WORKS_FOR = 15 * DateUtils.MINUTE_IN_MILLIS

    /** Nobody knows about the photos taken since: that is not up to date any more. */
    const val KNOWN_FOR = 2 * DateUtils.DAY_IN_MILLIS

    fun load(context: Context): BackupStatus? {
      val file = File(context.filesDir, "backup-status.json")
      return runCatching { Gson().fromJson(file.readText(), BackupStatus::class.java) }.getOrNull()
    }

    /** The state as it can still be claimed */
    fun stateOf(status: BackupStatus, now: Long): String {
      val isOver = status.state == "working" && now - status.told > WORKS_FOR
      val state = if (isOver) (if (status.left > 0) "waiting" else "upToDate") else status.state
      return if (state == "upToDate" && now - (status.checked ?: 0) > KNOWN_FOR) "old" else state
    }

    fun of(context: Context, now: Long = System.currentTimeMillis()): BackupGlance {
      val status = load(context)
        ?: return BackupGlance(
          R.drawable.glance_off, GRAY, context.getString(R.string.glance_open),
          listOf(context.getString(R.string.glance_open_detail)),
        )
      val left = NumberFormat.getIntegerInstance().format(status.left)
      val saved = context.getString(R.string.glance_saved, NumberFormat.getIntegerInstance().format(status.saved))
      // the time itself: "5 minutes ago" would be wrong until the widget is drawn again
      val checked = status.checked?.let {
        val flags = DateUtils.FORMAT_ABBREV_ALL or DateUtils.FORMAT_SHOW_TIME or
          if (DateUtils.isToday(it)) 0 else DateUtils.FORMAT_SHOW_DATE
        context.getString(R.string.glance_checked, DateUtils.formatDateTime(context, it, flags))
      }
      return when (stateOf(status, now)) {
        "working" -> BackupGlance(
          R.drawable.glance_working, BLUE,
          context.resources.getQuantityString(R.plurals.glance_working, status.left, left), listOf(saved),
        )
        "waiting" -> BackupGlance(
          R.drawable.glance_waiting, ORANGE,
          context.resources.getQuantityString(R.plurals.glance_left, status.left, left),
          listOfNotNull(
            context.getString(
              when (status.reason) {
                "wifi" -> R.string.glance_wifi
                "charger" -> R.string.glance_charger
                "connection" -> R.string.glance_connection
                "paused" -> R.string.glance_paused
                else -> R.string.glance_continue
              }
            ),
            checked,
          ),
        )
        "problem" -> BackupGlance(
          R.drawable.glance_problem, ORANGE, context.getString(R.string.glance_stopped),
          listOfNotNull(context.getString(R.string.glance_sign_in), checked),
        )
        "off" -> BackupGlance(
          R.drawable.glance_off, GRAY,
          context.getString(if (status.reason == "nothingChosen") R.string.glance_nothing_chosen else R.string.glance_off),
          listOf(saved),
        )
        "old" -> BackupGlance(
          R.drawable.glance_waiting, GRAY, context.getString(R.string.glance_not_checked), listOfNotNull(saved, checked),
        )
        else -> BackupGlance(
          R.drawable.glance_up_to_date, GREEN, context.getString(R.string.glance_up_to_date), listOfNotNull(saved, checked),
        )
      }
    }
  }
}
