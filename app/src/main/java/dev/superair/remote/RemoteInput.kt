package dev.superair.remote

import androidx.compose.ui.graphics.asAndroidBitmap
import android.os.Handler
import android.os.Looper
import android.view.KeyEvent
import dev.superair.Air
import dev.superair.Grid
import dev.superair.Pointer
import dev.superair.glasses.GlassesPresenter
import dev.superair.glasses.Battery
import dev.superair.glasses.Home
import dev.superair.glasses.Notes
import dev.superair.glasses.Weather
import dev.superair.glasses.roundIconPng
import dev.superair.hud.touchpad.PhysicsMomentumScroller
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import androidx.core.graphics.drawable.toBitmap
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
            // Answered at once too: the iPhone's miniature waits on it to settle what it drew.
            "panel" -> { panel(o); stateChanged() }
            // Answered at once, not at the next look: the iPhone draws the page it is turned to.
            "home" -> { home(o); stateChanged() }
            "icons" -> rounds(o.optJSONArray("pkgs"))
            // A widget onto the desk, from a widget+ picker elsewhere.
            "widget" -> dev.superair.widgets.Widgets.add(o.optString("kind"))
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
            // A tap on an empty cell of the miniature: Home, to open an app there.
            "apps" -> Air.launcherOpen = true
            // Home held: head tracking on or off.
            "head" -> dev.superair.head.HeadTracker.toggleFromShortcut()
            // Home tapped twice: the desk back in front.
            "recenter" -> dev.superair.head.HeadTracker.recenter()
            // Remote's MOVE: pick up the app under the cursor, and put it down again.
            "move" -> if (Pointer.carrying != null) Pointer.drop() else Pointer.grab()
            // The arrows beside the miniature: the desk's page to the left or the right.
            "prev" -> Air.turn(-1)
            "next" -> Air.turn(1)
        }
    }

    /**
     * The miniature, worked from the iPhone exactly as from the cover: a tap focuses (and ends a
     * fullscreen), a double tap toggles fullscreen, a drag places, a hold-drag sizes, and a drag
     * off the grid closes. The iPhone names the panel by the key it was sent in the state.
     */
    private fun panel(o: JSONObject) {
        val panel = Air.panels.firstOrNull { it.key == o.optLong("id", -1) } ?: return
        when (o.optString("a")) {
            "focus" -> Air.focus(panel)
            "tap" -> Air.tap(panel)
            "full" -> Air.toggleFullscreen(panel)
            // Carried onto an arrow: to the grid page that way.
            "turn" -> Air.moveToPage(panel, panel.page + o.optInt("by"))
            "close" -> Air.close(panel)
            "place" -> Air.place(panel, panel.place.copy(column = o.optInt("c"), row = o.optInt("r")))
            "size" -> Air.resizeTo(panel, o.optInt("w", 1).coerceAtLeast(1), o.optInt("h", 1).coerceAtLeast(1))
        }
    }

    /** The cover's APPS tab, worked from the iPhone: every tap the cover takes, with the same calls. */
    private fun home(o: JSONObject) {
        when (o.optString("a")) {
            "launch" -> Home.app(o.optString("key"))?.let { Home.launch(it) }
            "folder" -> o.optLong("id", -1).let { Home.openFolder = if (it < 0) null else it; if (it < 0) Home.renaming = null }
            "page" -> Home.page = o.optInt("n").coerceIn(0, (Home.shown().size - 1).coerceAtLeast(0))
            "search" -> if (Home.searching) Home.endSearch() else Home.startSearch()
            "sort" -> Home.nextSort()
            "settings" -> Home.toggleSettings()
            "notifications" -> Home.toggleNotifications()
            "clock" -> Home.toggleClock()
            "units" -> Home.toggleUnits()
            "labels" -> Home.toggleLabels()
            "head" -> dev.superair.head.HeadTracker.toggle()
            "reset" -> { Home.resetToDefault(); Home.settingsOpen = false }
            "off" -> { Home.settingsOpen = false; Home.turnOff() }
            "rename" -> o.optLong("id", -1).let { Home.renaming = if (it < 0) null else it }
            "drop" -> Home.drop(o.optInt("fp"), o.optInt("fs"), o.optInt("tp"), o.optInt("ts"), o.optBoolean("into"))
            "takeOut" -> Home.takeOut(o.optLong("id"), o.optString("key"))
            "addPage" -> { Home.addPage(); Home.page = Home.pages.size - 1 }
            "note" -> Notes.list.firstOrNull { it.key == o.optString("key") }?.let { Notes.open(it) }
            "dismiss" -> Notes.list.firstOrNull { it.key == o.optString("key") }?.let { Notes.dismiss(it) }
            "dismissAll" -> Notes.dismissAll()
        }
    }

    /** Home's round icons, for the packages the iPhone has not got yet. Drawn off the main thread. */
    private fun rounds(pkgs: JSONArray?, mac: Boolean = false) {
        val context = RemoteServer.context ?: return
        val wanted = (0 until (pkgs?.length() ?: 0)).map { pkgs!!.optString(it) }.filter { it.isNotEmpty() }
        if (wanted.isEmpty()) return
        Thread {
            for (pkg in wanted) {
                val png = roundIconPng(context, pkg) ?: continue
                val message = JSONObject().put("t", "round").put("pkg", pkg)
                    .put("png", android.util.Base64.encodeToString(png, android.util.Base64.NO_WRAP))
                if (mac) dev.superair.mac.MacScreen.desk(message) else RemoteServer.send(message)
            }
        }.start()
    }

    /** Home as the cover shows it: the pages as shown, what is open over them, and its settings. */
    private fun homeState(): JSONObject {
        val pages = JSONArray()
        for (page in Home.shown()) {
            val slots = JSONArray()
            for (item in page) slots.put(when (item) {
                is Home.Item.App -> JSONObject().put("a", item.key)
                is Home.Item.Folder -> JSONObject().put("f", item.id).put("n", item.name).put("apps", JSONArray(item.apps))
                null -> JSONObject.NULL
            })
            pages.put(slots)
        }
        val catalog = JSONArray()
        for (app in Air.apps) catalog.put(JSONArray().put(Home.key(app)).put(app.label).put(app.pkg))
        val notes = JSONArray()
        for (n in Notes.list) notes.put(JSONObject().put("key", n.key).put("pkg", n.pkg).put("app", n.app)
            .put("title", n.title).put("text", n.text).put("time", n.time).put("clearable", n.clearable))
        return JSONObject().put("t", "home")
            .put("pages", pages).put("page", Home.page).put("arranged", Home.arranged)
            .put("searching", Home.searching).put("query", Home.query).put("sort", Home.sort.name)
            .put("settings", Home.settingsOpen).put("notifications", Home.notificationsOpen)
            .put("folder", Home.openFolder ?: -1).put("renaming", Home.renaming ?: -1)
            .put("clock24", Home.clock24).put("fahrenheit", Home.fahrenheit).put("labels", Home.labels)
            .put("head", dev.superair.head.HeadTracker.enabled)
            .put("battery", Battery.level).put("charging", Battery.charging)
            .put("weather", Weather.now?.let { "${it.temperature}°  ${Weather.label(it.code)}" } ?: "")
            // The weather's code and whether it is day, for the Mac's Home to draw its icon.
            .put("weatherCode", Weather.now?.code ?: -1).put("day", Weather.now?.day ?: true)
            .put("apps", catalog).put("notes", notes)
    }

    fun connected() {
        held = false
        iconsSent.clear()
        watch()
    }

    fun disconnected() {
        momentum.stop()
        // A button the iPhone held when it went away must not stay down.
        if (held) { held = false; Pointer.up() }
        if (!macWatching) main.removeCallbacks(watcher)
        last = null
    }

    // ------------------------------------------------------------------ the Mac's menu-bar desk

    /**
     * The Mac's menu-bar icon opens the desk in miniature, as the iPhone draws it. It is sent the
     * same state, only while that is open: nothing is built or sent for it otherwise.
     */
    private var macWatching = false
    private var lastMac: String? = null
    private var lastMacHome: String? = null

    /** Home's round icons, for the Mac's menu-bar desk. */
    fun macRounds(pkgs: JSONArray?) = rounds(pkgs, mac = true)
    private val macIconsSent = HashSet<String>()

    fun macDesk(on: Boolean) {
        if (Looper.myLooper() != Looper.getMainLooper()) { main.post { macDesk(on) }; return }
        macWatching = on
        lastMac = null
        lastMacHome = null
        if (on) { main.removeCallbacks(watcher); main.post(watcher) }
        else if (RemoteServer.peer == null) main.removeCallbacks(watcher)
    }

    /** The Mac went away: its icons go again next time. */
    fun macGone() {
        if (Looper.myLooper() != Looper.getMainLooper()) { main.post { macGone() }; return }
        macDesk(false)
        macIconsSent.clear()
    }

    // ------------------------------------------------------------------ state for the iPhone

    private var last: String? = null
    private var lastHome: String? = null
    private val watcher = object : Runnable {
        override fun run() { stateChanged(); main.postDelayed(this, 500) }
    }

    private fun watch() {
        main.removeCallbacks(watcher)
        last = null
        lastHome = null
        main.post(watcher)
    }

    /**
     * What the iPhone draws from: whether the glasses are up, what is on them, which app has
     * focus, whether an app is being carried, and whether Home wants typing. Sent when it changes.
     */
    fun stateChanged() {
        if (Looper.myLooper() != Looper.getMainLooper()) { main.post { stateChanged() }; return }
        val phone = RemoteServer.peer != null
        if (!phone && !macWatching) return
        val apps = JSONArray()
        // The page in view: a fullscreen app fills the miniature.
        for (p in Air.onPage()) {
            // A Mac window's icon is its Mac app's, named by that app.
            val mac = dev.superair.mac.MacScreen.iconOf(p)
            val pkg = dev.superair.mac.MacScreen.bundleOf(p)?.let { "mac:$it" } ?: p.app.pkg
            // A widget's icon is drawn here, not the package manager's.
            val drawn = mac?.asAndroidBitmap() ?: dev.superair.widgets.Widgets.kindOf(p)?.let { dev.superair.widgets.Widgets.bitmap(it) }
            if (phone) sendIcon(pkg, drawn)
            // The Mac draws its own apps' icons; the Flip's go across once.
            if (macWatching && mac == null && !pkg.startsWith("mac:")) sendIcon(pkg, drawn, mac = true)
            apps.put(JSONObject().put("id", p.key).put("label", p.app.label).put("pkg", pkg)
                .put("focused", Air.focused == p).put("full", p.full).put("hidden", p.hidden)
                .apply {
                    if (p.full) put("x", 0).put("y", 0).put("w", Grid.COLUMNS).put("h", Grid.ROWS)
                    else put("x", p.place.column).put("y", p.place.row).put("w", p.place.spanX).put("h", p.place.spanY)
                })
        }
        val state = JSONObject().put("t", "state")
            .put("glasses", GlassesPresenter.attached)
            .put("home", Air.launcherOpen)
            .put("carrying", Pointer.carrying != null)
            .put("typing", Home.searching || Home.renaming != null)
            .put("apps", apps)
            .put("page", Air.page).put("pages", Air.pageCount).put("pageName", Air.pageName())
        if (macWatching) {
            // And, for the Mac's own circles: its screen and which of its windows are on the glasses.
            val macState = JSONObject(state.toString()).put("macShown", dev.superair.mac.MacScreen.shown)
                .put("macWindows", JSONArray(dev.superair.mac.MacScreen.openWindows()))
                .put("panels", Air.panels.size)
            val macText = macState.toString()
            if (macText != lastMac) { lastMac = macText; dev.superair.mac.MacScreen.desk(macState) }
        }
        // Home as the cover shows it, for the iPhone's APPS tab and for the Mac's desk while Home is up.
        val macHome = macWatching && Air.launcherOpen
        if (!phone && !macHome) return
        val home = homeState()
        val homeText = home.toString()
        if (macHome && homeText != lastMacHome) { lastMacHome = homeText; dev.superair.mac.MacScreen.desk(home) }
        if (!phone) return
        if (homeText != lastHome) { lastHome = homeText; RemoteServer.send(home) }
        val text = state.toString()
        if (text == last) return
        last = text
        RemoteServer.send(state)
    }

    private val iconsSent = HashSet<String>()

    /** Each app's icon goes across once a connection, before the first state that names it. */
    private fun sendIcon(pkg: String, given: android.graphics.Bitmap? = null, mac: Boolean = false) {
        if (!(if (mac) macIconsSent else iconsSent).add(pkg)) return
        val context = RemoteServer.context ?: return
        val png = runCatching {
            val bitmap = given ?: context.packageManager.getApplicationIcon(pkg).toBitmap(96, 96)
            java.io.ByteArrayOutputStream().also { bitmap.compress(android.graphics.Bitmap.CompressFormat.PNG, 100, it) }
                .toByteArray()
        }.getOrNull() ?: return
        val message = JSONObject().put("t", "icon").put("pkg", pkg)
            .put("png", android.util.Base64.encodeToString(png, android.util.Base64.NO_WRAP))
        if (mac) dev.superair.mac.MacScreen.desk(message) else RemoteServer.send(message)
    }

    /**
     * The iPhone's engine moves in points with its own acceleration; the cover's moves in its own
     * pixels (2.375 a point) times 1.6. The same product keeps a stroke the same length on both.
     */
    private const val MOVE_SCALE = 2.375f * 1.6f
    private const val FLING_SCALE = 2.375f
}
