package app.alextran.immich.images

import android.graphics.Bitmap
import android.media.MediaMetadataRetriever
import android.os.Handler
import android.os.Looper
import android.util.Log
import java.io.ByteArrayOutputStream
import java.util.concurrent.Executors
import kotlin.math.max
import kotlin.math.roundToInt

/** Drime makes no pictures of videos: takes one from the beginning, reading only the parts of the file it needs. */
class VideoPictures : VideoPictureApi {
  private val handler = Handler(Looper.getMainLooper())

  override fun picture(
    url: String,
    headers: Map<String, String>,
    size: Long,
    callback: (Result<ByteArray?>) -> Unit,
  ) {
    executor.execute {
      val picture = try {
        make(url, headers, size.toInt())
      } catch (e: Exception) {
        // the address says which photo it is, so only the kind of failure
        Log.w("VideoPictures", "No picture: ${e.javaClass.simpleName}")
        null
      }
      handler.post { callback(Result.success(picture)) }
    }
  }

  private fun make(url: String, headers: Map<String, String>, size: Int): ByteArray? {
    val retriever = MediaMetadataRetriever()
    try {
      retriever.setDataSource(url, headers)
      val frame = retriever.getFrameAtTime(0, MediaMetadataRetriever.OPTION_CLOSEST_SYNC) ?: return null
      val scale = size.toFloat() / max(frame.width, frame.height)
      val small = if (scale >= 1) frame else Bitmap.createScaledBitmap(
        frame,
        max(1, (frame.width * scale).roundToInt()),
        max(1, (frame.height * scale).roundToInt()),
        true,
      )
      return ByteArrayOutputStream().use {
        small.compress(Bitmap.CompressFormat.JPEG, 82, it)
        it.toByteArray()
      }
    } finally {
      retriever.release()
    }
  }

  private companion object {
    val executor = Executors.newFixedThreadPool(2)!!
  }
}
