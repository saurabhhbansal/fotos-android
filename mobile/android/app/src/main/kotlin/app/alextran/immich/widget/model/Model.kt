package app.alextran.immich.widget.model

import android.graphics.Bitmap
import androidx.datastore.preferences.core.*

data class Album(
  val id: String,
  val name: String
)

// `pictures.json` of the app. Read by the names of the fields, which only stay the same in this package (proguard-rules.pro)

data class PackPicture(val file: String, val local: String?)

data class PackMemory(val id: String, val year: Int)

data class PackIndex(
  val albums: List<Album>,
  val sets: Map<String, List<String>>,
  val memories: Map<String, List<PackMemory>>,
  val pictures: Map<String, PackPicture>
)

// MARK: Widget Specific

enum class WidgetType {
  RANDOM, MEMORIES;
}

enum class WidgetState {
  LOADING, SUCCESS, LOG_IN, EMPTY;
}

enum class WidgetConfigState {
  LOADING, SUCCESS, LOG_IN
}

data class WidgetEntry (
  val image: Bitmap,
  val subtitle: String?,
  val deeplink: String?
)

/// The albums that widgets show, for the app (`kWidgetAlbums`)
const val kChosenAlbums = "widget_albums"

// MARK: Widget State Keys
val kImageUUID = stringPreferencesKey("uuid")
val kSubtitleText = stringPreferencesKey("subtitle")
val kNow = longPreferencesKey("now")
val kWidgetState = stringPreferencesKey("state")
val kSelectedAlbum = stringPreferencesKey("albumID")
val kSelectedAlbumName = stringPreferencesKey("albumName")
val kShowAlbumName = booleanPreferencesKey("showAlbumName")
val kDeeplinkURL = stringPreferencesKey("deeplink")

const val kWorkerWidgetType = "widgetType"
const val kWorkerWidgetID = "widgetId"
const val kTriggeredFromApp = "triggeredFromApp"

fun imageFilename(id: String): String {
  return "widget_image_$id.jpg"
}

fun assetDeeplink(id: String): String {
  return "fotos://asset?id=$id"
}

/** How the backup stands, written by the app. Times are in milliseconds since 1970. */
data class BackupStatus(
  val state: String = "off",
  val reason: String? = null,
  val left: Int = 0,
  val saved: Int = 0,
  val checked: Long? = null,
  val told: Long = 0,
)
