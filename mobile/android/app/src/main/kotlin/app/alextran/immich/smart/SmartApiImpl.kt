package app.alextran.immich.smart

import android.app.ActivityManager
import android.annotation.SuppressLint
import android.content.ClipData
import android.content.ClipboardManager
import android.content.ContentUris
import android.content.ContentValues
import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.ColorMatrixColorFilter
import android.graphics.Matrix
import android.graphics.Paint
import android.media.MediaMetadataRetriever
import android.media.MediaScannerConnection
import android.net.Uri
import android.os.BatteryManager
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.os.PersistableBundle
import android.os.PowerManager
import android.os.StatFs
import android.provider.MediaStore
import android.provider.Settings
import android.util.Log
import android.webkit.MimeTypeMap
import androidx.exifinterface.media.ExifInterface
import app.alextran.immich.sync.SmallCopies
import com.bumptech.glide.Glide
import com.bumptech.glide.load.DecodeFormat
import com.bumptech.glide.load.engine.DiskCacheStrategy
import com.bumptech.glide.load.resource.bitmap.DownsampleStrategy
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileNotFoundException
import java.io.FileOutputStream
import java.nio.ByteBuffer
import java.security.MessageDigest
import java.util.concurrent.Executors
import java.util.concurrent.SynchronousQueue
import java.util.concurrent.TimeUnit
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
    val hasCode = if (source.isVideo) null else try {
      PictureCodes.find(buffer.array(), bitmap.width, bitmap.height).isNotEmpty()
    } catch (_: Exception) {
      null
    }
    PixelData(bitmap.width.toLong(), bitmap.height.toLong(), buffer.array(), hasCode)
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

  override fun codes(pixels: ByteArray, width: Long, height: Long, callback: (Result<List<PictureCode>>) -> Unit) {
    executor.execute {
      val found = try {
        PictureCodes.find(pixels, width.toInt(), height.toInt())
      } catch (e: Exception) {
        Log.w("Smart", "No codes: ${e.javaClass.simpleName}")
        emptyList()
      }
      handler.post { callback(Result.success(found)) }
    }
  }

  override fun edit(source: PictureSource, edit: PictureEdit, path: String, edge: Long?, callback: (Result<Boolean>) -> Unit) {
    editor.execute {
      val isDone = try {
        write(source, edit, path, edge?.toInt())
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

  private fun write(source: PictureSource, edit: PictureEdit, path: String, edge: Int?): Boolean {
    // Larger ones don't fit into the memory of an app: 48 megapixels are 190 MB. Four sides to three is usual.
    var picture = decode(source, edge ?: 8000) ?: return false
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
    FileOutputStream(path).use { picture.compress(Bitmap.CompressFormat.JPEG, if (edge == null) 95 else 82, it) }
    copyDetails(source, path)
    return true
  }

  override fun sharePicture(
    path: String,
    folder: String,
    location: Boolean,
    captions: Boolean,
    compatible: Boolean,
    callback: (Result<String?>) -> Unit,
  ) {
    editor.execute {
      val shared = try {
        ShareFiles.picture(path, folder, location, captions, compatible)
      } catch (e: Exception) {
        Log.w("Smart", "Not made for sharing: ${e.javaClass.simpleName}")
        null
      } catch (e: OutOfMemoryError) {
        Log.w("Smart", "Not made for sharing: too large")
        null
      }
      handler.post { callback(Result.success(shared)) }
    }
  }

  override fun shareVideo(path: String, target: String, callback: (Result<Boolean>) -> Unit) {
    handler.post {
      try {
        ShareFiles.video(ctx, path, target) { callback(Result.success(it)) }
      } catch (e: Exception) {
        Log.w("Smart", "Not made for sharing: ${e.javaClass.simpleName}")
        callback(Result.success(false))
      }
    }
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

  override fun save(path: String, name: String, taken: Long, folder: String, callback: (Result<String?>) -> Unit) {
    editor.execute {
      val id = try {
        store(File(path), name, taken, folder)?.also { if (name.contains(SMALL_COPY)) seals.edit().putString(it, seal(File(path))).apply() }
      } catch (e: Exception) {
        Log.w("Smart", "Not saved: ${e.javaClass.simpleName}")
        null
      }
      handler.post { callback(Result.success(id)) }
    }
  }

  private fun store(file: File, name: String, taken: Long, folder: String): String? {
    val extension = name.substringAfterLast('.', "").lowercase()
    val mime = MimeTypeMap.getSingleton().getMimeTypeFromExtension(extension) ?: return null
    val isVideo = mime.startsWith("video/")
    if (!isVideo && !mime.startsWith("image/")) return null
    val values = ContentValues().apply {
      put(MediaStore.MediaColumns.DISPLAY_NAME, name)
      put(MediaStore.MediaColumns.MIME_TYPE, mime)
    }
    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return storeOld(file, name, mime, taken, folder)

    val all = if (isVideo) {
      MediaStore.Video.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
    } else {
      MediaStore.Images.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
    }
    values.put(MediaStore.MediaColumns.RELATIVE_PATH, folder)
    values.put(MediaStore.MediaColumns.DATE_TAKEN, taken)
    // nobody sees it before it is whole
    values.put(MediaStore.MediaColumns.IS_PENDING, 1)
    val resolver = ctx.contentResolver
    val uri = resolver.insert(all, values) ?: return null
    try {
      resolver.openOutputStream(uri)!!.use { out -> file.inputStream().use { it.copyTo(out, 1 shl 20) } }
      // Android takes the time from the picture; one that says nothing gets that of the file
      resolver.query(uri, arrayOf(MediaStore.MediaColumns.DATA), null, null, null)?.use {
        if (it.moveToFirst()) it.getString(0)?.let { stored -> File(stored).setLastModified(taken) }
      }
      resolver.update(uri, ContentValues().apply { put(MediaStore.MediaColumns.IS_PENDING, 0) }, null, null)
    } catch (e: Exception) {
      resolver.delete(uri, null, null)
      throw e
    }
    return ContentUris.parseId(uri).toString()
  }

  /** Android 8 and 9 */
  @Suppress("DEPRECATION")
  private fun storeOld(file: File, name: String, mime: String, taken: Long, path: String): String? {
    val folder = File(Environment.getExternalStorageDirectory(), path).apply { mkdirs() }
    val stem = name.substringBeforeLast('.')
    val extension = name.substringAfterLast('.')
    val stored = generateSequence(0) { it + 1 }
      .map { File(folder, if (it == 0) name else "$stem ($it).$extension") }
      .first { !it.exists() }
    file.copyTo(stored)
    stored.setLastModified(taken)
    val found = SynchronousQueue<Uri>()
    MediaScannerConnection.scanFile(ctx, arrayOf(stored.path), arrayOf(mime)) { _, uri ->
      found.offer(uri ?: Uri.EMPTY, 5, TimeUnit.SECONDS)
    }
    val uri = found.poll(30, TimeUnit.SECONDS)
    return if (uri == null || uri == Uri.EMPTY) null else ContentUris.parseId(uri).toString()
  }

  /** Work with the phone's photos, one after the other; [failed] when Android refuses all of it */
  private fun <T> change(callback: (Result<T>) -> Unit, failed: T, work: () -> T) {
    editor.execute {
      val result = try {
        work()
      } catch (e: Exception) {
        Log.w("Smart", "Small copies: ${e.javaClass.simpleName}")
        failed
      }
      handler.post { callback(Result.success(result)) }
    }
  }

  override fun folderOf(id: String, callback: (Result<String?>) -> Unit) = change(callback, null) {
    val column = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
      MediaStore.MediaColumns.RELATIVE_PATH
    } else {
      MediaStore.MediaColumns.DATA
    }
    ctx.contentResolver.query(uriOf(id), arrayOf(column), null, null, null)?.use {
      val value = if (it.moveToFirst()) it.getString(0) else null
      val folder = when {
        value == null -> null
        column == MediaStore.MediaColumns.DATA ->
          File(value).parent?.removePrefix("${Environment.getExternalStorageDirectory().path}/")
        else -> value.trimEnd('/')
      }
      folder?.takeIf { path -> path.substringBefore('/') in PICTURE_FOLDERS }
    }
  }

  override fun smallCopies(callback: (Result<List<SmallCopyFile>>) -> Unit) =
    change(callback, emptyList()) {
      val found = mutableListOf<SmallCopyFile>()
      ctx.contentResolver.query(
        MediaStore.Images.Media.EXTERNAL_CONTENT_URI,
        arrayOf(
          MediaStore.MediaColumns._ID, MediaStore.MediaColumns.DATA, MediaStore.MediaColumns.DISPLAY_NAME,
          MediaStore.MediaColumns.SIZE, MediaStore.MediaColumns.DATE_TAKEN, MediaStore.MediaColumns.DATE_MODIFIED,
        ),
        "${MediaStore.MediaColumns.DISPLAY_NAME} LIKE ?",
        arrayOf("%$SMALL_COPY%"),
        null,
      )?.use {
        while (it.moveToNext()) {
          val name = it.getString(2) ?: continue
          // not one that another app received and put elsewhere
          val path = it.getString(1) ?: continue
          if (PICTURE_FOLDERS.none { folder -> path.contains("/$folder/") }) continue
          // (as the app reads the date of every photo: MessagesImplBase)
          val taken = it.getLong(4).takeIf { time -> time > 0 } ?: (it.getLong(5) * 1000)
          found.add(SmallCopyFile(it.getLong(0).toString(), name, it.getLong(3), taken))
        }
      }
      found
    }

  override fun copyStates(copies: List<SmallCopyFile>, callback: (Result<List<SmallCopyState>>) -> Unit) =
    change(callback, copies.map { SmallCopyState.FAILED }) { copies.map { look(it).first } }

  override fun removeCopies(
    copies: List<SmallCopyFile>,
    trash: Boolean,
    callback: (Result<List<SmallCopyState>>) -> Unit,
  ) = change(callback, copies.map { SmallCopyState.FAILED }) {
    copies.map { copy ->
      try {
        val (state, file) = look(copy)
        val uri = uriOf(copy.id)
        when (state) {
          SmallCopyState.EDITED -> makePhoto(uri, file!!, file.name)
          SmallCopyState.OWN -> return@map remove(uri, trash).also {
            if (it == SmallCopyState.REMOVED && !trash) seals.edit().remove(copy.id).apply()
          }
          else -> {}
        }
        state
      } catch (e: Exception) {
        Log.w("Smart", "Not removed: ${e.javaClass.simpleName}")
        SmallCopyState.FAILED
      }
    }
  }

  override fun showCopies(ids: List<String>, callback: (Result<Boolean>) -> Unit) =
    change(callback, false) { SmallCopies.show(ctx, ids) }

  override fun restoreCopies(ids: List<String>, callback: (Result<List<String>>) -> Unit) =
    change(callback, emptyList()) {
      ids.filter { id ->
        try {
          if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return@filter false
          val from = Bundle().apply { putInt(MediaStore.QUERY_ARG_MATCH_TRASHED, MediaStore.MATCH_ONLY) }
          val values = ContentValues().apply { put(MediaStore.MediaColumns.IS_TRASHED, 0) }
          ctx.contentResolver.update(uriOf(id), values, from) > 0
        } catch (e: Exception) {
          Log.w("Smart", "Not restored: ${e.javaClass.simpleName}")
          false
        }
      }
    }

  private fun uriOf(id: String): Uri =
    ContentUris.withAppendedId(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, id.toLong())

  /** Android numbers its photos anew after a repair, so the ID alone is not enough: the name has to fit, too. */
  private fun look(copy: SmallCopyFile): Pair<SmallCopyState, File?> {
    val columns = mutableListOf(
      MediaStore.MediaColumns.DATA, MediaStore.MediaColumns.DISPLAY_NAME, MediaStore.MediaColumns.DATE_ADDED,
    )
    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) columns.add(MediaStore.MediaColumns.OWNER_PACKAGE_NAME)
    ctx.contentResolver.query(uriOf(copy.id), columns.toTypedArray(), null, null, null)?.use {
      if (!it.moveToFirst()) return SmallCopyState.GONE to null
      val name = it.getString(1)
      val path = it.getString(0)
      if (name == null || path == null || !isNamed(name, copy.name)) {
        return SmallCopyState.GONE to null
      }
      val file = File(path)
      return when {
        !file.exists() -> SmallCopyState.GONE
        isEdited(copy.id.toLong(), file, it.getLong(2)) -> SmallCopyState.EDITED
        columns.size > 3 && it.getString(3) != ctx.packageName -> SmallCopyState.FOREIGN
        else -> SmallCopyState.OWN
      } to file
    }
    return SmallCopyState.FAILED to null
  }

  /** Android adds " (1)" to a name that is taken already. */
  private fun isNamed(name: String, given: String): Boolean {
    val stem = name.substringBeforeLast('.')
    return stem == given.substringBeforeLast('.') ||
      stem.replaceFirst(COUNTER, "") == given.substringBeforeLast('.').replaceFirst(COUNTER, "")
  }

  private fun remove(uri: Uri, trash: Boolean): SmallCopyState {
    val count = if (trash && Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
      ctx.contentResolver.update(uri, ContentValues().apply { put(MediaStore.MediaColumns.IS_TRASHED, 1) }, null, null)
    } else {
      ctx.contentResolver.delete(uri, null, null)
    }
    return if (count > 0) SmallCopyState.REMOVED else SmallCopyState.FAILED
  }

  /**
   * Another app wrote over it: that is somebody's work, and only there. For copies made before their content was noted, the
   * time tells: store() gives a file the time of its picture, which lies before the day it came to the phone.
   */
  private fun isEdited(id: Long, file: File, addedSeconds: Long): Boolean {
    val before = seals.getString(id.toString(), null) ?: return file.lastModified() / 1000 > addedSeconds + 60
    return seal(file) != before
  }

  /** What was edited is a photo like any other from now on: without the marker it is shown in the app and backed up. */
  private fun makePhoto(uri: Uri, file: File, name: String) {
    try {
      val photo = name.replace(SMALL_COPY, " (edited)")
      if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
        ctx.contentResolver.update(uri, ContentValues().apply { put(MediaStore.MediaColumns.DISPLAY_NAME, photo) }, null, null)
      } else {
        val target = File(file.parentFile, photo)
        if (target.exists() || !file.renameTo(target)) return
        MediaScannerConnection.scanFile(ctx, arrayOf(file.path, target.path), null, null)
      }
    } catch (e: Exception) {
      Log.w("Smart", "Keeps its name: ${e.javaClass.simpleName}") // the editor made it its own
    }
  }

  /** Small copies as this app saved them: ID in the phone's photos, then size and SHA-256 */
  private val seals by lazy { ctx.getSharedPreferences("small-copies", Context.MODE_PRIVATE) }

  private fun seal(file: File): String {
    val digest = MessageDigest.getInstance("SHA-256")
    file.inputStream().use {
      val part = ByteArray(1 shl 16)
      while (true) {
        val read = it.read(part)
        if (read < 0) break
        digest.update(part, 0, read)
      }
    }
    return "${file.length()} ${digest.digest().joinToString("") { b -> "%02x".format(b) }}"
  }

  override fun freeSpace(): Long = StatFs(Environment.getExternalStorageDirectory().path).availableBytes

  override fun copySecret(text: String) {
    val clip = ClipData.newPlainText(null, text)
    // ClipDescription.EXTRA_IS_SENSITIVE, which older phones know by the same words
    clip.description.extras = PersistableBundle().apply { putBoolean("android.content.extra.IS_SENSITIVE", true) }
    (ctx.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager).setPrimaryClip(clip)
  }

  override fun phoneState(): PhoneState {
    val battery = ctx.getSystemService(Context.BATTERY_SERVICE) as BatteryManager
    val power = ctx.getSystemService(Context.POWER_SERVICE) as PowerManager
    val isHot = Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q &&
      power.currentThermalStatus >= PowerManager.THERMAL_STATUS_MODERATE
    val process = ActivityManager.RunningAppProcessInfo().also(ActivityManager::getMyMemoryState)
    val isOpen = process.importance == ActivityManager.RunningAppProcessInfo.IMPORTANCE_FOREGROUND
    return PhoneState(battery.isCharging, power.isPowerSaveMode, isHot, isOpen)
  }

  @SuppressLint("HardwareIds") // the app's own one, not that of the phone
  override fun androidId(): String? = Settings.Secure.getString(ctx.contentResolver, Settings.Secure.ANDROID_ID)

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

  internal companion object {
    private const val SMALL_COPY = SmallCopies.MARKER

    /** The folders of the phone's storage that apps may put pictures into */
    private val PICTURE_FOLDERS = listOf(Environment.DIRECTORY_DCIM, Environment.DIRECTORY_PICTURES)
    private val COUNTER = Regex(" \\(\\d+\\)$")

    private val executor = Executors.newFixedThreadPool(2)!!

    /** One at a time, as a whole photo takes a lot of memory */
    private val editor = Executors.newSingleThreadExecutor()!!

    /** What is taken over from a picture that is written anew */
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
