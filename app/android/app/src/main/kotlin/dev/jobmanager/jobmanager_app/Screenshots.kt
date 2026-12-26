package dev.jobmanager.jobmanager_app

import android.content.ContentResolver
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import java.io.ByteArrayOutputStream

/** Makes screenshots small enough to send. Long scrolling ones are cut into overlapping pieces, because shrinking them whole would blur the text. */
object Screenshots {
    private const val WIDTH = 900
    private const val HEIGHT = 1500
    private const val OVERLAP = 80
    private const val MOST = 12

    fun read(resolver: ContentResolver, uris: List<Uri>): List<ByteArray> {
        val out = mutableListOf<ByteArray>()
        for (uri in uris.filter { it.scheme == ContentResolver.SCHEME_CONTENT }.take(MOST)) {
            try {
                val whole = open(resolver, uri) ?: continue
                for ((top, height) in pieces(whole.width, whole.height)) {
                    if (out.size == MOST) return out
                    val piece = Bitmap.createBitmap(whole, 0, top, whole.width, height)
                    val scale = minOf(1.0, WIDTH.toDouble() / piece.width)
                    val small = Bitmap.createScaledBitmap(piece, (piece.width * scale).toInt().coerceAtLeast(1), (piece.height * scale).toInt().coerceAtLeast(1), true)
                    out.add(ByteArrayOutputStream().also { small.compress(Bitmap.CompressFormat.JPEG, 82, it) }.toByteArray())
                }
            } catch (e: Exception) {
                continue // the rest may still be readable
            } catch (e: OutOfMemoryError) {
                continue
            }
        }
        return out
    }

    private fun open(resolver: ContentResolver, uri: Uri): Bitmap? {
        val size = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        resolver.openInputStream(uri)?.use { BitmapFactory.decodeStream(it, null, size) }
        if (size.outWidth <= 0) return null
        val options = BitmapFactory.Options().apply {
            inPreferredConfig = Bitmap.Config.RGB_565
            inSampleSize = 1
            while (size.outWidth / (inSampleSize * 2) >= WIDTH) inSampleSize *= 2
        }
        return resolver.openInputStream(uri)?.use { BitmapFactory.decodeStream(it, null, options) }
    }

    /** Where to cut a picture of this size: the top and height of each piece, in its own pixels. */
    fun pieces(width: Int, height: Int): List<Pair<Int, Int>> {
        val scale = maxOf(1.0, width.toDouble() / WIDTH)
        val tall = (HEIGHT * scale).toInt()
        val step = tall - (OVERLAP * scale).toInt()
        if (height <= tall * 4 / 3) return listOf(0 to height) // an ordinary screenshot stays whole
        val out = mutableListOf<Pair<Int, Int>>()
        var top = 0
        while (true) {
            out.add(top to minOf(tall, height - top))
            if (top + tall >= height) return out
            top += step
        }
    }
}
