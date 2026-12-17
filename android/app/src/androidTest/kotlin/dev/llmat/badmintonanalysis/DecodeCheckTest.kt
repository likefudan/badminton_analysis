package dev.llmat.badmintonanalysis

import android.util.Log
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import dev.llmat.badmintonanalysis.engine.Native
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assume.assumeTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/** Decodes <external files>/videos/<video> (default clip.mov) and writes frames for comparing with ffmpeg on the Mac. */
@RunWith(AndroidJUnit4::class)
class DecodeCheckTest {
    @Test fun decode() {
        val ctx = InstrumentationRegistry.getInstrumentation().targetContext
        val args = InstrumentationRegistry.getArguments()
        val root = ctx.getExternalFilesDir(null)!!
        val video = File(root, "videos/" + (args.getString("video") ?: "clip.mov"))
        assumeTrue("no $video", video.exists())
        val out = File(root, "decoded").apply { mkdirs() }
        Native.init(ctx)
        val frames = JSONArray((args.getString("frames") ?: "0,1,300").split(",").map { it.trim().toInt() })
        val r = Native.call("decodeCheck", JSONObject().put("video", video.path).put("out", out.path).put("frames", frames))
        Log.i("DecodeCheck", r.toString())
    }
}
