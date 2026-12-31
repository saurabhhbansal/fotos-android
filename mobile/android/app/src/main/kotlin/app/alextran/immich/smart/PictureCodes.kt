package app.alextran.immich.smart

import com.google.zxing.BarcodeFormat
import com.google.zxing.BinaryBitmap
import com.google.zxing.DecodeHintType
import com.google.zxing.LuminanceSource
import com.google.zxing.NotFoundException
import com.google.zxing.PlanarYUVLuminanceSource
import com.google.zxing.common.HybridBinarizer
import com.google.zxing.multi.qrcode.QRCodeMultiReader

/** Finds QR codes on a picture, on this phone. */
object PictureCodes {
  private val hints = mapOf(DecodeHintType.TRY_HARDER to true, DecodeHintType.POSSIBLE_FORMATS to listOf(BarcodeFormat.QR_CODE))

  /** [pixels]: red, green, blue and alpha */
  fun find(pixels: ByteArray, width: Int, height: Int): List<PictureCode> {
    require(width > 0 && height > 0 && pixels.size >= 4 * width * height)
    val gray = ByteArray(width * height) {
      val at = 4 * it
      val r = pixels[at].toInt() and 0xFF
      val g = pixels[at + 1].toInt() and 0xFF
      val b = pixels[at + 2].toInt() and 0xFF
      ((306 * r + 601 * g + 117 * b) shr 10).toByte()
    }
    val source = PlanarYUVLuminanceSource(gray, width, height, 0, 0, width, height, false)
    // light ones on a dark ground are the other way round
    return read(source).ifEmpty { read(source.invert()) }
  }

  private fun read(source: LuminanceSource): List<PictureCode> = try {
    QRCodeMultiReader().decodeMultiple(BinaryBitmap(HybridBinarizer(source)), hints)
      .filter { !it.text.isNullOrBlank() }
      .map { code ->
        PictureCode(code.text, code.resultPoints.orEmpty().filterNotNull().take(3).flatMap { listOf(it.x.toDouble(), it.y.toDouble()) })
      }
  } catch (_: NotFoundException) {
    emptyList()
  }
}
