package dev.llmat.badmintonanalysis

import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import dev.llmat.badmintonanalysis.engine.SelfTest
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class NativeSelfTest {
    /** AnalysisKit inside the app: the synthetic match's rallies equal the golden ones, resources load. */
    @Test fun goldenMatch() {
        val r = SelfTest.run(InstrumentationRegistry.getInstrumentation().targetContext)
        println("selfTest: $r")
        assertTrue(r.toString(), r.getBoolean("ok"))
    }
}
