package dev.superair.remote

import android.os.Handler
import android.os.Looper
import android.view.KeyEvent
import dev.superair.Air
import dev.superair.Pointer
import dev.superair.glasses.GlassesPresenter
import dev.superair.glasses.Home
import dev.superair.hud.touchpad.PhysicsMomentumScroller
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import org.json.JSONArray
import org.json.JSONObject

/**
 * What the iPhone's screen did, done here exactly as the cover would have done it.
 *
 * The iPhone runs TheHud's touchpad engine itself and sends what it recognised (moves, taps,
 * scrolls, flings), so the feel of the pad is the iPhone's own and none of it waits on the
 * network. Here those become the same `Pointer` calls the cover's touchpad and Remote make.
 * Everything runs on the main thread.
 */
object RemoteInput {
    private val main = Handler(Looper.getMainLooper())
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    private val momentum = PhysicsMomentumScroller(scope) { v, h -> Pointer.scroll(-h.toFloat(), -v.toFloat()) }

    /** CLICK on Remote, or the click corner, held down: moving drags. */
    private var held = false

    fun handle(o: JSONObject) {
        when (o.optString("t")) {
            "gesture" -> gesture(o)
            // Remote: the iPhone pointed, as whole glasses pixels.
            "air" -> move(o.optDouble("dx").toFloat(), o.optDouble("dy").toFloat(), drag = false)
            "button" -> if (o.optBoolean("down")) { held = true; Pointer.down() } else { held = false; Pointer.up() }
            "text" -> o.optString("s").takeIf { it.isNotEmpty() }?.let { Pointer.type(it) }
            "key" -> when (o.optString("k")) {
                "enter" -> Pointer.key(KeyEvent.KEYCODE_ENTER)
                "delete" -> Pointer.key(KeyEvent.KEYCODE_DEL)
            }
            "action" -> action(o.optString("a"))
        }
        stateChanged()
    }

    private fun gesture(o: JSONObject) {
        when (o.optString("g")) {
            "move" -> {
                momentum.stop()
                move(o.optDouble("dx").toFloat() * MOVE_SCALE, o.optDouble("dy").toFloat() * MOVE_SCALE, o.optBoolean("drag"))
            }
            "tap" -> Pointer.tap()
            "right" -> Pointer.rightClick()
            "scroll" -> { momentum.stop(); Pointer.scroll(-o.optInt("h").toFloat(), -o.optInt("v").toFloat()) }
            "fling" -> momentum.startFling(o.optDouble("vy").toFloat() * FLING_SCALE, o.optDouble("vx").toFloat() * FLING_SCALE)
            "dragStart" -> Pointer.down()
            "dragEnd" -> Pointer.up()
            "click" -> if (o.optInt("button") == 2) {
                if (o.optBoolean("down")) Pointer.rightClick()
            } else if (o.optBoolean("down")) { held = true; Pointer.down() } else { held = false; Pointer.up() }
            "centre" -> { val (w, h) = Air.canvas; Pointer.moveTo(w / 2f, h / 2f) }
        }
    }

    private fun move(dx: Float, dy: Float, drag: Boolean) {
        if (drag || held) Pointer.moveWhilePressed(dx, dy) else Pointer.moveBy(dx, dy)
    }

    private fun action(a: String) {
        when (a) {
            // As the cover's Home button: Home over the apps, or back to them.
            "home" -> if (Air.launcherOpen && Air.panels.isNotEmpty()) {
                Air.launcherOpen = false; Home.endSearch(); Home.settingsOpen = false; Home.openFolder = null
            } else Air.launcherOpen = true
            "back" -> Air.focused?.takeIf { it.remoteId >= 0 }?.let { runCatching { Air.host?.back(it.remoteId) } }
            // Remote's MOVE: pick up the app under the cursor, and put it down again.
            "move" -> if (Pointer.carrying != null) Pointer.drop() else Pointer.grab()
        }
    }

    fun connected() {
        held = false
        watch()
    }

    fun disconnected() {
        momentum.stop()
        // A button the iPhone held when it went away must not stay down.
        if (held) { held = false; Pointer.up() }
        main.removeCallbacks(watcher)
        last = null
    }

    // ------------------------------------------------------------------ state for the iPhone

    private var last: String? = null
    private val watcher = object : Runnable {
        override fun run() { stateChanged(); main.postDelayed(this, 500) }
    }

    private fun watch() {
        main.removeCallbacks(watcher)
        last = null
        main.post(watcher)
    }

    /**
     * What the iPhone draws from: whether the glasses are up, what is on them, which app has
     * focus, whether an app is being carried, and whether Home wants typing. Sent when it changes.
     */
    fun stateChanged() {
        if (Looper.myLooper() != Looper.getMainLooper()) { main.post { stateChanged() }; return }
        if (RemoteServer.peer == null) return
        val apps = JSONArray()
        for (p in Air.panels) apps.put(JSONObject().put("label", p.app.label).put("focused", Air.focused == p)
            .put("x", p.place.column).put("y", p.place.row).put("w", p.place.spanX).put("h", p.place.spanY))
        val state = JSONObject().put("t", "state")
            .put("glasses", GlassesPresenter.attached)
            .put("home", Air.launcherOpen)
            .put("carrying", Pointer.carrying != null)
            .put("typing", Home.searching || Home.renaming != null)
            .put("apps", apps)
        val text = state.toString()
        if (text == last) return
        last = text
        RemoteServer.send(state)
    }

    /**
     * The iPhone's engine moves in points with its own acceleration; the cover's moves in its own
     * pixels (2.375 a point) times 1.6. The same product keeps a stroke the same length on both.
     */
    private const val MOVE_SCALE = 2.375f * 1.6f
    private const val FLING_SCALE = 2.375f
}
