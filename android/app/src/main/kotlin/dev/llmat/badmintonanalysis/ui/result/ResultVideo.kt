package dev.llmat.badmintonanalysis.ui.result

import android.content.Context
import android.net.Uri
import android.os.Looper
import android.view.ViewGroup
import androidx.annotation.OptIn
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableDoubleStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.viewinterop.AndroidView
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.util.UnstableApi
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.PlayerMessage
import androidx.media3.exoplayer.SeekParameters
import androidx.media3.ui.PlayerView
import kotlinx.coroutines.delay
import java.io.File

/**
 * One result video (the iPhone's AVPlayer in ResultModel.player): an ExoPlayer for one file, times in seconds.
 * `stopAt` pauses at a time (AVPlayer's boundary time observer).
 */
@OptIn(UnstableApi::class)
class ResultPlayer(ctx: Context, val file: File) {
    val exo: ExoPlayer = ExoPlayer.Builder(ctx).build().apply {
        setMediaItem(MediaItem.fromUri(Uri.fromFile(file)))
        prepare()
    }
    private var stopper: PlayerMessage? = null

    val positionS: Double get() = exo.currentPosition / 1000.0
    /** The video's length, 0 until it is read. */
    val durationS: Double get() = exo.duration.let { if (it == C.TIME_UNSET || it <= 0) 0.0 else it / 1000.0 }
    val isPlaying: Boolean get() = exo.playWhenReady

    /** `exact`: to the frame; else the nearest keyframe within 0.15 s (dragging). */
    fun seek(t: Double, exact: Boolean = true) {
        exo.setSeekParameters(if (exact) SeekParameters.EXACT else SeekParameters(150_000, 150_000))
        exo.seekTo((maxOf(0.0, t) * 1000).toLong())
    }

    fun play() { if (exo.playbackState == ExoPlayer.STATE_ENDED) exo.seekTo(0); exo.play() }
    fun pause() = exo.pause()

    /** Pause when playback reaches t. */
    fun stopAt(t: Double) {
        clearStop()
        stopper = exo.createMessage { _, _ -> exo.pause() }
            .setPosition((t * 1000).toLong()).setLooper(Looper.getMainLooper()).setDeleteAfterDelivery(true).send()
    }

    fun clearStop() { stopper?.cancel(); stopper = null }

    fun release() { clearStop(); exo.release() }
}

/** A player for this file while the page shows it (a new one when the file is written again), released after. */
@Composable
fun rememberResultPlayer(file: File?): ResultPlayer? {
    val ctx = LocalContext.current
    val key = file?.let { "${it.path}:${it.length()}:${it.lastModified()}" }
    val p = remember(key) { file?.let { ResultPlayer(ctx, it) } }
    DisposableEffect(p) { onDispose { p?.release() } }
    return p
}

/** The video with the system's controls, 16:9, on black. */
@OptIn(UnstableApi::class)
@Composable
fun ResultVideoView(player: ResultPlayer, modifier: Modifier = Modifier) {
    AndroidView(
        factory = { c ->
            PlayerView(c).apply {
                layoutParams = ViewGroup.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT)
                setShowNextButton(false); setShowPreviousButton(false)
                setShowFastForwardButton(false); setShowRewindButton(false)
                this.player = player.exo
            }
        },
        update = { if (it.player !== player.exo) it.player = player.exo },
        onRelease = { it.player = null },
        modifier = modifier.fillMaxWidth().aspectRatio(16f / 9f).background(Color.Black),
    )
}

/** Where the player is and how long the video is, read 15 times a second (the iPhone's PlayerClock). */
class PlayerClock {
    var time by mutableDoubleStateOf(0.0)
    var duration by mutableDoubleStateOf(0.0)
}

@Composable
fun rememberPlayerClock(player: ResultPlayer): PlayerClock {
    val clock = remember(player) { PlayerClock() }
    LaunchedEffect(player) {
        while (true) {
            clock.time = player.positionS
            player.durationS.let { if (it > 0 && it != clock.duration) clock.duration = it }
            delay(66)
        }
    }
    return clock
}
