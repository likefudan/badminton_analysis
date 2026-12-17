package dev.llmat.badmintonanalysis.engine

import android.graphics.Bitmap
import java.io.File
import java.io.FileOutputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder

/**
 * Pictures the Swift side writes raw (`<target>.rawbgr`: "BGR1", width, height as little-endian
 * UInt32, then BGR rows): the NDK has no image encoders, so the app turns each into <target>
 * (PNG or JPEG by its extension) and removes the raw file.
 */
object RawPictures {
    fun read(f: File): Bitmap {
        val b = f.readBytes()
        require(b.size >= 12 && String(b, 0, 4) == "BGR1") { "not a BGR1 file: ${f.name}" }
        val bb = ByteBuffer.wrap(b, 4, 8).order(ByteOrder.LITTLE_ENDIAN)
        val w = bb.int
        val h = bb.int
        val px = IntArray(w * h)
        var o = 12
        for (i in 0 until w * h) {
            px[i] = (0xff shl 24) or ((b[o + 2].toInt() and 0xff) shl 16) or ((b[o + 1].toInt() and 0xff) shl 8) or (b[o].toInt() and 0xff)
            o += 3
        }
        return Bitmap.createBitmap(px, w, h, Bitmap.Config.ARGB_8888)
    }

    fun save(bmp: Bitmap, target: File, quality: Int = 90) {
        val tmp = File(target.path + ".tmp")
        FileOutputStream(tmp).use {
            if (target.name.endsWith(".png")) bmp.compress(Bitmap.CompressFormat.PNG, 100, it)
            else bmp.compress(Bitmap.CompressFormat.JPEG, quality, it)
        }
        tmp.renameTo(target)
    }

    /** Every *.rawbgr in [dir] (not its subfolders) to its picture. */
    fun flush(dir: File) {
        dir.listFiles { f -> f.name.endsWith(".rawbgr") }?.forEach { raw ->
            val target = File(raw.path.removeSuffix(".rawbgr"))
            save(read(raw), target)
            raw.delete()
        }
    }
}
