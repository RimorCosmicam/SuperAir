package dev.superair.glasses

import android.content.Context
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.util.Log
import android.view.Choreographer
import android.view.Display
import android.view.SurfaceControl
import android.view.SurfaceControlViewHost
import android.view.View
import androidx.compose.ui.platform.ComposeView
import androidx.lifecycle.setViewTreeLifecycleOwner
import androidx.savedstate.setViewTreeSavedStateRegistryOwner
import dev.superair.head.HeadTracker

/**
 * The scene in a surface of its own, so that turning the head moves it without drawing it again.
 *
 * Drawn into the glasses' window, every head movement was a new frame of the whole window, and on
 * a Flip the glasses are a follower display: SurfaceFlinger composites them on the cover's 60 Hz
 * beat, takes two frames in three, and a window that draws every vsync queues up behind itself,
 * about 75 ms behind the head. Here the scene draws only when it changes, like any window, and
 * head tracking is a position on its layer, set once a vsync in a transaction SurfaceFlinger
 * applies at its next composite: no buffer, no queue. The panels are child surfaces of the scene,
 * so they move with it, and the scene's own coordinates, the cursor's, never change.
 */
/** The density the glasses' scene is drawn at: one pixel a dp, as it was designed. */
internal const val GLASSES_DPI = 160

internal class SceneHost(context: Context, display: Display) {
    private val owner = AlwaysOn()
    private fun compose(context: Context, content: @androidx.compose.runtime.Composable () -> Unit) = ComposeView(context).apply {
        setViewTreeLifecycleOwner(owner)
        setViewTreeSavedStateRegistryOwner(owner)
        setContent {
            // The glasses at the scale the scene was made for, whatever Android reports for them:
            // it has told them apart as 100 and as 160 dpi from one day to the next, and at 100
            // everything on them is drawn at under two thirds of its size.
            val system = androidx.compose.ui.platform.LocalDensity.current
            androidx.compose.runtime.CompositionLocalProvider(
                androidx.compose.ui.platform.LocalDensity provides androidx.compose.ui.unit.Density(GLASSES_DPI / 160f, system.fontScale),
                content = content,
            )
        }
    }
    // The desk, which the head moves, and above it the view, which it does not: Home lives there.
    private val host = SurfaceControlViewHost(context, display, null as IBinder?)
    private val viewHost = SurfaceControlViewHost(context, display, null as IBinder?)
    private val layer: SurfaceControl
    private val viewLayer: SurfaceControl
    private val main = Handler(Looper.getMainLooper())
    private var root: View? = null
    private var placed = false
    private var released = false
    private var looping = false
    private var shownX = Float.NaN
    private var shownY = Float.NaN
    private val wake: () -> Unit = { main.post { loop() } }

    init {
        owner.resume()
        val size = android.graphics.Point().also { @Suppress("DEPRECATION") display.getRealSize(it) }
        val w = size.x.coerceAtLeast(1); val h = size.y.coerceAtLeast(1)
        host.setView(compose(context) { AirScene() }, w, h)
        viewHost.setView(compose(context) { ViewScene() }, w, h)
        layer = host.surfacePackage!!.surfaceControl
        viewLayer = viewHost.surfacePackage!!.surfaceControl
        HeadTracker.onActive = wake
    }

    /** Hangs the scene under [root]'s window, once that window has a surface. */
    fun attachTo(root: View) {
        this.root = root
        tryPlace(0)
    }

    private fun tryPlace(attempt: Int) {
        if (released || placed) return
        val surface = root?.rootSurfaceControl
        val t = surface?.buildReparentTransaction(layer)
        val v = surface?.buildReparentTransaction(viewLayer)
        if (t == null || v == null) {
            if (attempt < 50) main.postDelayed({ tryPlace(attempt + 1) }, 40)
            else Log.w("SuperAir", "the scene found no window to hang under")
            return
        }
        t.merge(v)
        t.setVisibility(layer, true).setLayer(layer, 1).setPosition(layer, 0f, 0f)
            .setVisibility(viewLayer, true).setLayer(viewLayer, 2).apply()
        placed = true
        shownX = 0f; shownY = 0f
        loop()
    }

    private val callback = Choreographer.VsyncCallback { data ->
        looping = false
        if (released || !placed) return@VsyncCallback
        val timeline = data.preferredFrameTimeline
        HeadTracker.frame(data.frameTimeNanos, timeline.expectedPresentationTimeNanos)
        val x = HeadTracker.x
        val y = HeadTracker.y
        if (x != shownX || y != shownY) {
            shownX = x; shownY = y
            SurfaceControl.Transaction().setPosition(layer, x, y).apply()
        }
        loop()
    }

    /** One callback a vsync while tracking is on or still easing off; none at all otherwise. */
    private fun loop() {
        if (released || !placed || looping || !HeadTracker.active) return
        looping = true
        Choreographer.getInstance().postVsyncCallback(callback)
    }

    fun release() {
        released = true
        if (HeadTracker.onActive === wake) HeadTracker.onActive = null
        Choreographer.getInstance().removeVsyncCallback(callback)
        runCatching { host.release() }
        runCatching { viewHost.release() }
        owner.destroy()
    }
}
