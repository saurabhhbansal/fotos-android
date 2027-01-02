package app.alextran.immich.sync

import android.content.Context
import android.provider.MediaStore

/**
 * The small copies this app leaves for photos that are only in Drime (`SmallCopies` in Dart). They are not photos of their
 * own, except for those whose original is nowhere any more.
 */
object SmallCopies {
  /** In the name of every one of them (`SmallCopies.marker`) */
  const val MARKER = " (Drime preview)"
  /** Their names in a query, also as other apps rename them (`_` stands for the space or the "_") */
  private const val NAME_PATTERN = "%(Drime_preview)%"
  private const val ALONE = "alone"

  private fun prefs(context: Context) = context.getSharedPreferences("small-copies-shown", Context.MODE_PRIVATE)

  /** true: these are not the ones that were shown before. */
  fun show(context: Context, ids: Collection<String>): Boolean {
    val wanted = ids.mapNotNull { it.toLongOrNull()?.toString() }.toSet()
    if (wanted == prefs(context).getStringSet(ALONE, emptySet())) return false
    return prefs(context).edit().putStringSet(ALONE, wanted).commit()
  }

  /** What of the phone's files counts as a photo or video, as part of a selection */
  fun selection(context: Context): String {
    val name = MediaStore.MediaColumns.DISPLAY_NAME
    val alone = prefs(context).getStringSet(ALONE, emptySet()).orEmpty()
    val shown = if (alone.isEmpty()) "" else " OR ${MediaStore.MediaColumns._ID} IN (${alone.joinToString(",")})"
    return "($name IS NULL OR $name NOT LIKE '$NAME_PATTERN'$shown)"
  }
}
