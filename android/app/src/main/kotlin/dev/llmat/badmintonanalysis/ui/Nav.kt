package dev.llmat.badmintonanalysis.ui

import androidx.compose.runtime.mutableStateListOf

/** The pages, as a back stack (the iPhone's NavigationStack + sheets). */
sealed interface Screen {
    data object Home : Screen
    data object Analyze : Screen                       // 新分析: pick recordings, preview, start
    data object Me : Screen                            // 「我」: language, storage, models, help
    data class Recording(val id: String) : Screen      // a job: the progress page until done, then the result page
    data class ManualCourt(val id: String) : Screen    // place the court corners by hand
    data class RallyLabel(val id: String) : Screen     // 判谁赢: go through the rallies
    data class RallyEdit(val id: String, val rowStartS: Double? = null, val missedAtS: Double? = null,
                         val afterS: Double? = null, val beforeS: Double? = null) : Screen  // 调整起止 / 补回合
}

class Nav {
    val stack = mutableStateListOf<Screen>(Screen.Home)
    val top: Screen get() = stack.last()
    fun push(s: Screen) { stack.add(s) }
    fun pop() { if (stack.size > 1) stack.removeAt(stack.size - 1) }
    /** Replace the top page (e.g. the analysis sheet → the first new job). */
    fun replace(s: Screen) { pop(); push(s) }
}
