package app.alextran.immich.smart

import android.content.ContentUris
import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.ColorMatrixColorFilter
import android.graphics.Matrix
import android.graphics.Paint
import android.media.MediaMetadataRetriever
import android.net.Uri
import android.os.BatteryManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.provider.MediaStore
import android.util.Log
import androidx.exifinterface.media.ExifInterface
import com.bumptech.glide.Glide
import com.bumptech.glide.load.DecodeFormat
import com.bumptech.glide.load.engine.DiskCacheStrategy
import com.bumptech.glide.load.resource.bitmap.DownsampleStrategy
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileNotFoundException
import java.io.FileOutputStream
import java.nio.ByteBuffer
import java.util.concurrent.Executors
import kotlin.math.max
import kotlin.math.roundToInt

/** What looking at pictures needs from the phone: their pixels, the models, and whether it is a good moment. */
class SmartApiImpl(context: Context) : SmartApi {
  private val ctx = context.applicationContext
  private val handler = Handler(Looper.getMainLooper())

  private fun <T> work(callback: (Result<T?>) -> Unit, make: () -> T?) {
    executor.execute {
      val result = try {
        make()
      } catch (e: Exception) {
        // the message can hold a name or an address, so only the kind of failure
        Log.w("Smart", "No picture: ${e.javaClass.simpleName}")
        null
      } catch (e: OutOfMemoryError) {
        Log.w("Smart", "No picture: too large")
        null
      }
      handler.post { callback(Result.success(result)) }
    }
  }

  override fun pixels(source: PictureSource, edge: Long, callback: (Result<PixelData?>) -> Unit) = work(callback) {
    val decoded = decode(source, edge.toInt()) ?: return@work null
    val bitmap = if (decoded.config == Bitmap.Config.ARGB_8888) decoded else decoded.copy(Bitmap.Config.ARGB_8888, false)
    val buffer = ByteBuffer.allocate(4 * bitmap.width * bitmap.height)
    bitmap.copyPixelsToBuffer(buffer)
    PixelData(bitmap.width.toLong(), bitmap.height.toLong(), buffer.array())
  }

  override fun jpeg(
    source: PictureSource,
    size: Long,
    part: List<Double>?,
    callback: (Result<ByteArray?>) -> Unit,
  ) = work(callback) {
    var bitmap = decode(source, if (part == null) size.toInt() else 1600) ?: return@work null
    if (part != null) {
      val left = (part[0] * bitmap.width).roundToInt().coerceIn(0, bitmap.width - 1)
      val top = (part[1] * bitmap.height).roundToInt().coerceIn(0, bitmap.height - 1)
      val right = (part[2] * bitmap.width).roundToInt().coerceIn(left + 1, bitmap.width)
      val bottom = (part[3] * bitmap.height).roundToInt().coerceIn(top + 1, bitmap.height)
      bitmap = Bitmap.createBitmap(bitmap, left, top, right - left, bottom - top)
    }
    ByteArrayOutputStream().use {
      small(bitmap, size.toInt()).compress(Bitmap.CompressFormat.JPEG, 85, it)
      it.toByteArray()
    }
  }

  private fun small(bitmap: Bitmap, edge: Int): Bitmap {
    val scale = edge.toFloat() / max(bitmap.width, bitmap.height)
    return if (scale >= 1) bitmap else Bitmap.createScaledBitmap(
      bitmap,
      max(1, (bitmap.width * scale).roundToInt()),
      max(1, (bitmap.height * scale).roundToInt()),
      true,
    )
  }

  private fun decode(source: PictureSource, edge: Int): Bitmap? {
    source.localId?.let {
      val all = if (source.isVideo) MediaStore.Video.Media.EXTERNAL_CONTENT_URI else MediaStore.Images.Media.EXTERNAL_CONTENT_URI
      val uri = ContentUris.withAppendedId(all, it.toLong())
      return if (source.isVideo) frame(edge) { setDataSource(ctx, uri) } else image(uri, edge)
    }
    source.path?.let { return image(File(it), edge) }
    source.bytes?.let { return image(it, edge) }
    source.url?.let { return frame(edge) { setDataSource(it, source.headers ?: emptyMap()) } }
    return null
  }

  private fun image(from: Any, edge: Int): Bitmap {
    val request = Glide.with(ctx).asBitmap().load(from)
      .disallowHardwareConfig()
      .format(DecodeFormat.PREFER_ARGB_8888)
      .diskCacheStrategy(DiskCacheStrategy.NONE)
      .skipMemoryCache(true)
      .downsample(DownsampleStrategy.CENTER_INSIDE)
      .submit(edge, edge)
    return request.get()
  }

  /** Reads only the parts of the video that the picture needs. */
  private fun frame(edge: Int, open: MediaMetadataRetriever.() -> Unit): Bitmap? {
    val retriever = MediaMetadataRetriever()
    try {
      retriever.open()
      return retriever.getFrameAtTime(0, MediaMetadataRetriever.OPTION_CLOSEST_SYNC)?.let { small(it, edge) }
    } finally {
      retriever.release()
    }
  }

  override fun edit(source: PictureSource, edit: PictureEdit, path: String, callback: (Result<Boolean>) -> Unit) {
    editor.execute {
      val isDone = try {
        write(source, edit, path)
      } catch (e: Exception) {
        Log.w("Smart", "No edited picture: ${e.javaClass.simpleName}")
        false
      } catch (e: OutOfMemoryError) {
        Log.w("Smart", "No edited picture: too large")
        false
      }
      handler.post { callback(Result.success(isDone)) }
    }
  }

  private fun write(source: PictureSource, edit: PictureEdit, path: String): Boolean {
    // Larger ones don't fit into the memory of an app: 48 megapixels are 190 MB. Four sides to three is usual.
    var picture = decode(source, 8000) ?: return false
    val (left, top, right, bottom) = edit.crop
    val x = (left * picture.width).roundToInt().coerceIn(0, picture.width - 1)
    val y = (top * picture.height).roundToInt().coerceIn(0, picture.height - 1)
    val width = ((right - left) * picture.width).roundToInt().coerceIn(1, picture.width - x)
    val height = ((bottom - top) * picture.height).roundToInt().coerceIn(1, picture.height - y)
    val turn = Matrix().apply {
      if (edit.mirrored) postScale(-1f, 1f)
      postRotate(edit.rotation.toFloat())
    }
    picture = Bitmap.createBitmap(picture, x, y, width, height, turn, false)
    if (edit.colors.isNotEmpty()) {
      val colored = Bitmap.createBitmap(picture.width, picture.height, Bitmap.Config.ARGB_8888)
      val paint = Paint().apply {
        colorFilter = ColorMatrixColorFilter(FloatArray(20) { edit.colors[it].toFloat() })
      }
      Canvas(colored).drawBitmap(picture, 0f, 0f, paint)
      picture = colored
    }
    FileOutputStream(path).use { picture.compress(Bitmap.CompressFormat.JPEG, 95, it) }
    copyDetails(source, path)
    return true
  }

  private fun copyDetails(source: PictureSource, path: String) {
    val from = try {
      source.localId?.let { id ->
        var uri = ContentUris.withAppendedId(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, id.toLong())
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) uri = MediaStore.setRequireOriginal(uri)
        ctx.contentResolver.openInputStream(uri)?.use { ExifInterface(it) }
      } ?: source.path?.let { ExifInterface(it) } ?: return
    } catch (_: Exception) {
      return // a kind of file without them, or no right to see the place
    }
    val to = ExifInterface(path)
    for (tag in DETAILS) from.getAttribute(tag)?.let { to.setAttribute(tag, it) }
    to.setAttribute(ExifInterface.TAG_ORIENTATION, "1")
    to.saveAttributes()
  }

  override fun phoneState(): PhoneState {
    val battery = ctx.getSystemService(Context.BATTERY_SERVICE) as BatteryManager
    val power = ctx.getSystemService(Context.POWER_SERVICE) as PowerManager
    val isHot = Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q &&
      power.currentThermalStatus >= PowerManager.THERMAL_STATUS_MODERATE
    return PhoneState(battery.isCharging, power.isPowerSaveMode, isHot)
  }

  override fun model(name: String): PackedFile? = try {
    ctx.assets.openFd("models/$name").use {
      // the package lies in one file, or in several when a store delivered it in parts
      val info = ctx.applicationInfo
      val files = listOf(info.sourceDir) + (info.splitSourceDirs ?: emptyArray())
      val path = files.firstOrNull { file -> holds(file, it.startOffset, it.length, name) }
      path?.let { file -> PackedFile(file, it.startOffset, it.length) }
    }
  } catch (_: FileNotFoundException) {
    null
  }

  private fun holds(file: String, offset: Long, length: Long, name: String): Boolean =
    java.util.zip.ZipFile(file).use {
      val entry = it.getEntry("assets/models/$name") ?: return false
      entry.method == java.util.zip.ZipEntry.STORED && entry.size == length && offset > 0
    }

  private companion object {
    val executor = Executors.newFixedThreadPool(2)!!

    /** One at a time, as a whole photo takes a lot of memory */
    val editor = Executors.newSingleThreadExecutor()!!

    val DETAILS = listOf(
      ExifInterface.TAG_DATETIME, ExifInterface.TAG_DATETIME_ORIGINAL, ExifInterface.TAG_DATETIME_DIGITIZED,
      ExifInterface.TAG_OFFSET_TIME, ExifInterface.TAG_OFFSET_TIME_ORIGINAL, ExifInterface.TAG_OFFSET_TIME_DIGITIZED,
      ExifInterface.TAG_SUBSEC_TIME, ExifInterface.TAG_SUBSEC_TIME_ORIGINAL, ExifInterface.TAG_SUBSEC_TIME_DIGITIZED,
      ExifInterface.TAG_MAKE, ExifInterface.TAG_MODEL, ExifInterface.TAG_LENS_MAKE, ExifInterface.TAG_LENS_MODEL,
      ExifInterface.TAG_EXPOSURE_TIME, ExifInterface.TAG_F_NUMBER, ExifInterface.TAG_PHOTOGRAPHIC_SENSITIVITY,
      ExifInterface.TAG_FOCAL_LENGTH, ExifInterface.TAG_FOCAL_LENGTH_IN_35MM_FILM, ExifInterface.TAG_FLASH,
      ExifInterface.TAG_GPS_LATITUDE, ExifInterface.TAG_GPS_LATITUDE_REF, ExifInterface.TAG_GPS_LONGITUDE,
      ExifInterface.TAG_GPS_LONGITUDE_REF, ExifInterface.TAG_GPS_ALTITUDE, ExifInterface.TAG_GPS_ALTITUDE_REF,
      ExifInterface.TAG_GPS_TIMESTAMP, ExifInterface.TAG_GPS_DATESTAMP,
      ExifInterface.TAG_ARTIST, ExifInterface.TAG_COPYRIGHT, ExifInterface.TAG_IMAGE_DESCRIPTION,
    )
  }
}
