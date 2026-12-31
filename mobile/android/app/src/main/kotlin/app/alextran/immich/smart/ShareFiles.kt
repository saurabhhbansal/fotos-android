package app.alextran.immich.smart

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.ImageDecoder
import android.net.Uri
import androidx.annotation.OptIn
import androidx.exifinterface.media.ExifInterface
import androidx.media3.common.MediaItem
import androidx.media3.common.MimeTypes
import androidx.media3.common.util.UnstableApi
import androidx.media3.transformer.Composition
import androidx.media3.transformer.EditedMediaItem
import androidx.media3.transformer.EditedMediaItemSequence
import androidx.media3.transformer.ExportException
import androidx.media3.transformer.ExportResult
import androidx.media3.transformer.Transformer
import java.io.File
import java.io.FileOutputStream
import kotlin.math.roundToInt
import kotlin.math.sqrt

/** Files that are shared in another form than they have */
object ShareFiles {
  /** Larger ones don't fit into the memory of an app. */
  private const val MOST_PIXELS = 64_000_000.0

  /**
   * Decoded and written anew into [folder], with only those details that may go along. What else is in the file (XMP, the
   * video of a motion photo) stays behind, because a place or a caption could be in there too. null: it can't be done.
   */
  fun picture(path: String, folder: String, location: Boolean, captions: Boolean, compatible: Boolean): String? {
    val options = BitmapFactory.Options().apply { inJustDecodeBounds = true }
    BitmapFactory.decodeFile(path, options)
    val mime = options.outMimeType
    if (mime == "image/gif") {
      // It moves, and opens everywhere. It has no place of its own, but notes can be in it.
      return if (location && captions || !holdsXmp(File(path))) path else null
    }
    if (mime == "image/jpeg" && location && captions) return path
    val (format, extension) = when {
      compatible -> Bitmap.CompressFormat.JPEG to "jpg"
      mime == "image/png" -> Bitmap.CompressFormat.PNG to "png"
      mime == "image/webp" -> Bitmap.CompressFormat.WEBP_LOSSY to "webp"
      else -> Bitmap.CompressFormat.JPEG to "jpg"
    }
    var bitmap = ImageDecoder.decodeBitmap(ImageDecoder.createSource(File(path))) { decoder, info, _ ->
      decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
      val pixels = info.size.width.toDouble() * info.size.height
      if (pixels > MOST_PIXELS) {
        val scale = sqrt(MOST_PIXELS / pixels)
        decoder.setTargetSize((info.size.width * scale).roundToInt(), (info.size.height * scale).roundToInt())
      }
    }
    if (format == Bitmap.CompressFormat.JPEG && bitmap.hasAlpha()) {
      val filled = Bitmap.createBitmap(bitmap.width, bitmap.height, Bitmap.Config.ARGB_8888)
      Canvas(filled).apply {
        drawColor(Color.WHITE)
        drawBitmap(bitmap, 0f, 0f, null)
      }
      bitmap = filled
    }
    val target = File(folder, "shared.$extension")
    val isWritten = FileOutputStream(target).use { bitmap.compress(format, 92, it) }
    bitmap.recycle()
    if (!isWritten) return null
    val from = try {
      ExifInterface(path)
    } catch (_: Exception) {
      return target.path // a kind of file without them
    }
    val to = ExifInterface(target.path)
    for (tag in SmartApiImpl.DETAILS + ExifInterface.TAG_USER_COMMENT) {
      if (!location && tag in PLACE || !captions && tag in CAPTIONS) continue
      from.getAttribute(tag)?.let { to.setAttribute(tag, it) }
    }
    to.setAttribute(ExifInterface.TAG_ORIENTATION, "1")
    to.saveAttributes()
    return target.path
  }

  private fun holdsXmp(file: File): Boolean = file.readBytes().toString(Charsets.ISO_8859_1).contains("XMP DataXMP")

  /** As H.264 and AAC in an MP4; what is that already is only copied. Has to be called on the main thread. */
  @OptIn(UnstableApi::class)
  fun video(context: Context, path: String, target: String, done: (Boolean) -> Unit) {
    val item = EditedMediaItem.Builder(MediaItem.fromUri(Uri.fromFile(File(path)))).build()
    val composition = Composition.Builder(EditedMediaItemSequence.Builder(item).build())
      .setHdrMode(Composition.HDR_MODE_TONE_MAP_HDR_TO_SDR_USING_OPEN_GL)
      .build()
    Transformer.Builder(context)
      .setVideoMimeType(MimeTypes.VIDEO_H264)
      .setAudioMimeType(MimeTypes.AUDIO_AAC)
      .addListener(object : Transformer.Listener {
        override fun onCompleted(composition: Composition, exportResult: ExportResult) = done(true)

        override fun onError(composition: Composition, exportResult: ExportResult, exportException: ExportException) =
          done(false)
      })
      .build()
      .start(composition, target)
  }

  private val PLACE = setOf(
    ExifInterface.TAG_GPS_LATITUDE, ExifInterface.TAG_GPS_LATITUDE_REF, ExifInterface.TAG_GPS_LONGITUDE,
    ExifInterface.TAG_GPS_LONGITUDE_REF, ExifInterface.TAG_GPS_ALTITUDE, ExifInterface.TAG_GPS_ALTITUDE_REF,
    ExifInterface.TAG_GPS_TIMESTAMP, ExifInterface.TAG_GPS_DATESTAMP,
  )
  private val CAPTIONS = setOf(ExifInterface.TAG_IMAGE_DESCRIPTION, ExifInterface.TAG_USER_COMMENT)
}
