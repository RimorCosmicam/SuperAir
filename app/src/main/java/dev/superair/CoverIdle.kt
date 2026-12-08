package dev.superair

import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import dev.superair.glasses.GlassesPresenter

/**
 * The cover goes dark when it is left alone with the glasses on.
 *
 * Nobody looks at the cover while the glasses are on; it is lit only to be touched. Lit and
 * drawing the whole time, it was SuperAir's largest single drain and a good part of the phone's
 * heat. So after [IDLE_MS] without a touch the host switches its panel off, keeping the phone
 * awake for the glasses, and a double tap switches it back on (and does nothing else): a
 * single brush, in a pocket, does not.
 * The power button's own dark, the phone in a pocket, is apart from this and unchanged.
 */
object CoverIdle {
    private const val IDLE_MS = 30_000L
    private val main = Handler(Looper.getMainLooper())
    @Volatile private var lastTouch = SystemClock.uptimeMillis()
    private var started = false

    fun touched() { lastTouch = SystemClock.uptimeMillis() }

    fun start() {
        if (started) return
        started = true
        touched()
        main.post(check)
    }

    private val check = object : Runnable {
        override fun run() {
            val host = Air.host
            val glasses = GlassesPresenter.attached
            when {
                // The glasses went: the cover is all there is again.
                Air.coverIdle && !glasses -> runCatching { host?.wakeCover() }
                !Air.coverDark && glasses && SystemClock.uptimeMillis() - lastTouch > IDLE_MS ->
                    runCatching { host?.dimCover() }
            }
            main.postDelayed(this, 5_000)
        }
    }
}
