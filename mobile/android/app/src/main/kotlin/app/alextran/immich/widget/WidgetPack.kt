package app.alextran.immich.widget

import android.content.ContentUris
import android.content.Context
import android.graphics.Bitmap
import android.os.Build
import android.provider.MediaStore
import android.util.Size
import app.alextran.immich.widget.model.Album
import app.alextran.immich.widget.model.PackIndex
import app.alextran.immich.widget.model.PackMemory
import com.google.gson.Gson
import java.io.File
import java.time.LocalDate

/// The pictures the app laid out for the widgets, see `widget_feeder.dart`. Nothing is there before signing in.
class WidgetPack private constructor(private val context: Context, private val directory: File, private val index: PackIndex) {
  companion object {
    const val ALL = "ALL"

    /// What a widget shows before anything was chosen: favorites, and others where there are few
    const val START = "START"
    private const val SIZE = 700

    fun load(context: Context): WidgetPack? {
      val directory = File(context.filesDir, "widget")
      val file = File(directory, "pictures.json")
      if (!file.exists()) {
        return null
      }
      return WidgetPack(context, directory, Gson().fromJson(file.readText(), PackIndex::class.java))
    }
  }

  val albums: List<Album> get() = index.albums

  /// The first one of the set, in any order, that can be read
  fun any(set: String): Pair<String, Bitmap>? =
    index.sets[set].orEmpty().shuffled().firstNotNullOfOrNull { id -> picture(id)?.let { id to it } }

  fun memory(day: LocalDate): Pair<PackMemory, Bitmap>? =
    index.memories[day.toString()].orEmpty().shuffled()
      .firstNotNullOfOrNull { memory -> picture(memory.id)?.let { memory to it } }

  private fun picture(id: String): Bitmap? {
    val picture = index.pictures[id] ?: return null
    return onPhone(picture.local) ?: loadScaledBitmap(File(directory, picture.file), SIZE, SIZE)
  }

  /// The picture on the phone is sharper than the small one from Drime. It may be gone since.
  private fun onPhone(local: String?): Bitmap? {
    val id = local?.toLongOrNull()
    if (id == null || Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
      return null
    }
    val uri = ContentUris.withAppendedId(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, id)
    return runCatching { context.contentResolver.loadThumbnail(uri, Size(SIZE, SIZE), null) }.getOrNull()
  }
}
