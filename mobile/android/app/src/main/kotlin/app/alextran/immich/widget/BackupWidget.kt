package app.alextran.immich.widget

import android.content.Context
import android.content.Intent
import androidx.compose.runtime.Composable
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.net.toUri
import androidx.glance.ColorFilter
import androidx.glance.GlanceId
import androidx.glance.GlanceModifier
import androidx.glance.GlanceTheme
import androidx.glance.Image
import androidx.glance.ImageProvider
import androidx.glance.action.clickable
import androidx.glance.appwidget.GlanceAppWidget
import androidx.glance.appwidget.GlanceAppWidgetManager
import androidx.glance.appwidget.action.actionStartActivity
import androidx.glance.appwidget.provideContent
import androidx.glance.appwidget.state.updateAppWidgetState
import androidx.glance.background
import androidx.glance.currentState
import androidx.glance.layout.Column
import androidx.glance.layout.Spacer
import androidx.glance.layout.fillMaxSize
import androidx.glance.layout.padding
import androidx.glance.layout.size
import androidx.glance.text.FontWeight
import androidx.glance.text.Text
import androidx.glance.text.TextStyle
import androidx.glance.unit.ColorProvider
import app.alextran.immich.MainActivity
import app.alextran.immich.widget.model.kNow

/** Whether the photos are safe in Drime, on the home screen. Numbers only: anybody can see it. */
class BackupWidget : GlanceAppWidget() {
  companion object {
    suspend fun redraw(context: Context) {
      val widget = BackupWidget()
      for (id in GlanceAppWidgetManager(context).getGlanceIds(BackupWidget::class.java)) {
        updateAppWidgetState(context, id) { it[kNow] = System.currentTimeMillis() }
        widget.update(context, id)
      }
    }
  }

  override suspend fun provideGlance(context: Context, id: GlanceId) {
    provideContent {
      // changes with every update, so that the file is read again
      currentState(kNow)
      GlanceTheme { Content(context, BackupGlance.of(context)) }
    }
  }

  @Composable
  private fun Content(context: Context, glance: BackupGlance) {
    val open = Intent(Intent.ACTION_VIEW, "fotos://backup".toUri(), context, MainActivity::class.java)
    Column(
      modifier = GlanceModifier
        .fillMaxSize()
        .background(GlanceTheme.colors.widgetBackground)
        .padding(14.dp)
        .clickable(actionStartActivity(open)),
    ) {
      Image(
        provider = ImageProvider(glance.icon),
        contentDescription = null,
        colorFilter = ColorFilter.tint(ColorProvider(Color(glance.tint))),
        modifier = GlanceModifier.size(34.dp),
      )
      Spacer(GlanceModifier.defaultWeight())
      Text(
        glance.title,
        maxLines = 2,
        style = TextStyle(color = GlanceTheme.colors.onSurface, fontSize = 16.sp, fontWeight = FontWeight.Bold),
      )
      for (line in glance.lines) {
        Text(line, maxLines = 2, style = TextStyle(color = GlanceTheme.colors.onSurfaceVariant, fontSize = 12.sp))
      }
    }
  }
}
