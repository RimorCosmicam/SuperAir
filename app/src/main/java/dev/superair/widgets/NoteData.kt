package dev.superair.widgets

import android.content.Context
import android.os.SystemClock
import android.view.KeyEvent
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue

/**
 * The Note widget's note, kept on the phone: written from the cover's keyboard or the iPhone's
 * while it is being written (a click starts and ends that), and, held up large, a teleprompter
 * that scrolls by itself or with the wheel.
 */
object NoteData {
    var text by mutableStateOf("")
        internal set
    var writing by mutableStateOf(false)

    /** The teleprompter: running, its speed in points a second, and where it was when last set. */
    var running by mutableStateOf(false)
        internal set
    var speed by mutableFloatStateOf(60f)
        private set
    private var anchor by mutableFloatStateOf(0f)
    private var anchorTime by mutableLongStateOf(0L)

    const val MIN_SPEED = 20f
    const val MAX_SPEED = 300f

    private var app: Context? = null

    fun init(context: Context) {
        if (app != null || Widgets.still) return
        app = context.applicationContext
        text = prefs()?.getString("text", "") ?: ""
    }

    private fun prefs() = app?.getSharedPreferences("note", Context.MODE_PRIVATE)
    private fun save() { prefs()?.edit()?.putString("text", text)?.apply() }

    fun type(s: String) {
        text += s
        save()
    }

    /** Keys while writing: delete, return and escape; true when taken. */
    fun key(code: Int): Boolean {
        when (code) {
            KeyEvent.KEYCODE_DEL -> if (text.isNotEmpty()) { text = text.dropLast(Character.charCount(text.codePointBefore(text.length))); save() }
            KeyEvent.KEYCODE_ENTER, KeyEvent.KEYCODE_NUMPAD_ENTER -> type("\n")
            KeyEvent.KEYCODE_ESCAPE -> writing = false
            else -> return false
        }
        return true
    }

    fun clear() { text = ""; save() }

    /** How far the teleprompter has scrolled, now. */
    fun offset(now: Long = SystemClock.uptimeMillis()): Float =
        if (running) anchor + (now - anchorTime) / 1000f * speed else anchor

    fun toggleRunning() {
        anchor = offset()
        anchorTime = SystemClock.uptimeMillis()
        running = !running
        if (running) writing = false
    }

    fun scrollBy(points: Float) {
        anchor = (offset() + points).coerceAtLeast(0f)
        anchorTime = SystemClock.uptimeMillis()
    }

    fun restart() { anchor = 0f; anchorTime = SystemClock.uptimeMillis() }

    fun faster(by: Int) {
        anchor = offset()
        anchorTime = SystemClock.uptimeMillis()
        speed = (speed * if (by > 0) 1.25f else 0.8f).coerceIn(MIN_SPEED, MAX_SPEED)
    }
}
