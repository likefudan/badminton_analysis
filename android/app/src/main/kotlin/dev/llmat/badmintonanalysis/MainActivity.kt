package dev.llmat.badmintonanalysis

import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.darkColorScheme
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import dev.llmat.badmintonanalysis.engine.SelfTest
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setContent {
            MaterialTheme(colorScheme = darkColorScheme()) {
                Surface(Modifier.fillMaxSize()) { EngineCheck() }
            }
        }
    }
}

@androidx.compose.runtime.Composable
private fun EngineCheck() {
    val context = LocalContext.current
    var text by remember { mutableStateOf("…") }
    LaunchedEffect(Unit) {
        text = withContext(Dispatchers.Default) {
            runCatching { SelfTest.run(context).toString(2) }.getOrElse { "失败：${it.message}" }
        }
    }
    Column(Modifier.padding(24.dp)) {
        Text("分析引擎自检", style = MaterialTheme.typography.titleLarge)
        Text(text, Modifier.padding(top = 16.dp))
    }
}
