package dev.llmat.badmintonanalysis.engine

import android.content.Context
import org.json.JSONObject
import java.io.File

/** AnalysisKit's golden check inside the app (Native "selfTest" on the bundled synthetic.json). */
object SelfTest {
    fun run(context: Context): JSONObject {
        Native.init(context)
        val f = File(context.cacheDir, "selftest/synthetic.json")
        if (!f.exists()) Native.copyAssets(context, "selftest/synthetic.json", f)
        return Native.call("selfTest", JSONObject().put("fixture", f.absolutePath))
    }
}
