package app.alextran.immich.widget.configure

import android.appwidget.AppWidgetManager
import android.content.Context
import android.content.Intent
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Check
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import androidx.glance.GlanceId
import androidx.glance.appwidget.GlanceAppWidgetManager
import androidx.glance.appwidget.state.getAppWidgetState
import androidx.glance.appwidget.state.updateAppWidgetState
import androidx.glance.state.PreferencesGlanceStateDefinition
import app.alextran.immich.R
import app.alextran.immich.widget.ImageDownloadWorker
import app.alextran.immich.widget.PhotoWidget
import app.alextran.immich.widget.WidgetPack
import app.alextran.immich.widget.model.*
import es.antonborri.home_widget.HomeWidgetPlugin
import kotlinx.coroutines.launch

class RandomConfigure : ComponentActivity() {
  override fun onCreate(savedInstanceState: Bundle?) {
    super.onCreate(savedInstanceState)

    // Get widget ID from intent
    val appWidgetId = intent?.getIntExtra(AppWidgetManager.EXTRA_APPWIDGET_ID,
      AppWidgetManager.INVALID_APPWIDGET_ID)
      ?: AppWidgetManager.INVALID_APPWIDGET_ID

    if (appWidgetId == AppWidgetManager.INVALID_APPWIDGET_ID) {
      finish()
      return
    }

    val glanceId = GlanceAppWidgetManager(applicationContext)
      .getGlanceIdBy(appWidgetId)

    setContent {
      LightDarkTheme {
        RandomConfiguration(applicationContext, appWidgetId, glanceId, onDone = {
          // without this, older versions of Android take the new widget away again
          setResult(RESULT_OK, Intent().putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, appWidgetId))
          finish()
        })
      }
    }
  }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun RandomConfiguration(context: Context, appWidgetId: Int, glanceId: GlanceId, onDone: () -> Unit) {

  var selectedAlbum by remember { mutableStateOf<DropdownItem?>(null) }
  var showAlbumName by remember { mutableStateOf(false) }
  var availableAlbums by remember { mutableStateOf<List<DropdownItem>>(listOf()) }
  var state by remember { mutableStateOf(WidgetConfigState.LOADING) }

  val scope = rememberCoroutineScope()

  LaunchedEffect(Unit) {
    val pack = WidgetPack.load(context)
    if (pack == null) {
      state = WidgetConfigState.LOG_IN
      return@LaunchedEffect
    }

    val currentState = getAppWidgetState(context, PreferencesGlanceStateDefinition, glanceId)
    val currentAlbumId = currentState[kSelectedAlbum]
    availableAlbums = listOf(
      DropdownItem(context.getString(R.string.widget_start), WidgetPack.START),
      DropdownItem(context.getString(R.string.widget_all_photos), WidgetPack.ALL),
      DropdownItem(context.getString(R.string.widget_favorites), "FAVORITES")
    ) + pack.albums.map { DropdownItem(it.name, it.id) }
    state = WidgetConfigState.SUCCESS

    // load selected configuration
    val albumEntity = availableAlbums.firstOrNull { it.id == currentAlbumId }
    selectedAlbum = albumEntity ?: availableAlbums.first()

    // load showAlbumName
    showAlbumName = currentState[kShowAlbumName] == true
  }

  suspend fun saveConfiguration() {
    updateAppWidgetState(context, glanceId) { prefs ->
      prefs[kSelectedAlbum] = selectedAlbum?.id ?: ""
      prefs[kSelectedAlbumName] = selectedAlbum?.label ?: ""
      prefs[kShowAlbumName] = showAlbumName
    }

    // the app lays out pictures of these albums the next time it is used
    val manager = GlanceAppWidgetManager(context)
    val albums = manager.getGlanceIds(PhotoWidget::class.java)
      .mapNotNull { getAppWidgetState(context, PreferencesGlanceStateDefinition, it)[kSelectedAlbum] }
      .filter { it.contains('-') }
      .toSet()
    HomeWidgetPlugin.getData(context).edit().putString(kChosenAlbums, albums.joinToString(",")).apply()

    ImageDownloadWorker.singleShot(context, appWidgetId, WidgetType.RANDOM)
  }

  Scaffold(
    topBar = {
      TopAppBar (
        title = { Text(stringResource(R.string.random_widget_title)) },
        actions = {
          IconButton(onClick = {
            scope.launch {
              saveConfiguration()
              onDone()
            }
          }) {
            Icon(Icons.Default.Check, contentDescription = stringResource(R.string.widget_done), tint = MaterialTheme.colorScheme.primary)
          }
        }
      )
    }
  ) { innerPadding ->
    Surface(
      modifier = Modifier
        .fillMaxSize()
        .padding(innerPadding), // Respect the top bar
      color = MaterialTheme.colorScheme.background
    ) {
      Box(modifier = Modifier.fillMaxSize(), contentAlignment = Alignment.TopCenter) {
        when (state) {
          WidgetConfigState.LOADING -> CircularProgressIndicator(modifier = Modifier.size(48.dp))
          WidgetConfigState.LOG_IN -> Text(stringResource(R.string.widget_sign_in))
          else -> {
            Column(modifier = Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
              Text(stringResource(R.string.widget_album_note), style = MaterialTheme.typography.bodyMedium)

              Column(
                modifier = Modifier
                  .clip(RoundedCornerShape(12.dp))
                  .background(MaterialTheme.colorScheme.surfaceContainer)
                  .padding(16.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp)
              ) {
                Text(stringResource(R.string.widget_album))
                Dropdown(
                  items = availableAlbums,
                  selectedItem = selectedAlbum,
                  onItemSelected = { selectedAlbum = it },
                  enabled = true
                )

                Row(
                  verticalAlignment = Alignment.CenterVertically,
                  horizontalArrangement = Arrangement.SpaceBetween,
                  modifier = Modifier.fillMaxWidth()
                ) {
                  Text(text = stringResource(R.string.widget_show_album))
                  Switch(
                    checked = showAlbumName,
                    onCheckedChange = { showAlbumName = it },
                    enabled = true
                  )
                }
              }
            }
          }
        }
      }
    }
  }
}

