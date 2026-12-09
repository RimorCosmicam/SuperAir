package dev.superair

import android.os.IBinder
import android.util.Log
import android.view.Surface
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.runtime.toMutableStateList

/** One app on the glasses: a placement in the grid, and the display behind it. */
class PanelState(
    val app: AppEntry,
    place: Place,
) {
    /** The host's id for this panel, or -1 until its surface exists and the app has been opened. */
    var remoteId: Int by mutableStateOf(-1)
    var place: Place by mutableStateOf(place)
    var error: String? by mutableStateOf(null)
    /** The grid page it is on: Air.LEFT, Air.HOME or Air.RIGHT. Kept while it is fullscreen. */
    var page: Int by mutableStateOf(1)
    /** Fullscreen: a page of its own, after the grid pages. Its cells are kept for its return. */
    var full: Boolean by mutableStateOf(false)
    /** Off the glasses for now, kept on the miniature (dimmed) and in its cells: a tap there brings it back. */
    var hidden: Boolean by mutableStateOf(false)
    /** Set while the panel is being dragged, so the scene can draw it leaving its cell. */
    var dragging: Boolean by mutableStateOf(false)
    val key: Long = nextKey++

    private companion object { var nextKey = 1L }
}

data class AppEntry(val label: String, val pkg: String, val activity: String) {
    companion object {
        /** Label, package and activity, as the host sends them. */
        fun parse(line: String): AppEntry? {
            val parts = line.split('\t')
            return if (parts.size == 3) AppEntry(parts[0], parts[1], parts[2]) else null
        }
    }
}

/**
 * The desk: what is on the glasses, and the one binder that puts it there.
 *
 * A single object rather than a view model because both screens read it — the glasses draw it and
 * the folded phone in your hand drives it, and they are different windows on different displays.
 */
object Air {
    private const val TAG = "SuperAir"

    var host: IAirHost? by mutableStateOf(null)
        private set
    var apps: List<AppEntry> by mutableStateOf(emptyList())
        private set

    val panels = mutableStateListOf<PanelState>()

    /** The panel the cover screen's input goes to. */
    var focused: PanelState? by mutableStateOf(null)
        private set

    // Open from the start: an empty desk with nothing to pick is the one state that must never be shown.
    /** The cover's screen is off while the phone stays awake for the glasses. */
    @Volatile var coverDark = false
    /** Off for being left alone, not by the power button: a touch on it wakes it. */
    @Volatile var coverIdle = false

    private var launcherShown: Boolean by mutableStateOf(true)

    /**
     * Home on the glasses. Home is in the view and the panels are on the desk, so the cursor
     * moves between the two with it, staying where it is on the glasses as it goes.
     */
    var launcherOpen: Boolean
        get() = launcherShown
        set(value) {
            if (value == launcherShown) return
            Pointer.changeSpace(toView = value)
            launcherShown = value
        }
    var message: String? by mutableStateOf(null)

    /** The pixel size of the glasses, as the scene measured it. */
    var canvas: Pair<Int, Int> by mutableStateOf(1920 to 1080)

    val grid: Grid get() = Grid(canvas.first, canvas.second)

    private val client = object : IAirClient.Stub() {
        override fun panelGone(panelId: Int) {
            post { panels.firstOrNull { it.remoteId == panelId }?.let(::forget) }
        }

        override fun panelResized(panelId: Int, width: Int, height: Int) = Unit

        override fun coverDark(dark: Boolean, idle: Boolean) { coverDark = dark; coverIdle = dark && idle }
    }

    fun attach(binder: IBinder, context: android.content.Context) {
        // The host hands its binder over every few seconds, so a restarted app finds it again.
        // The same live binder again is not news: setting everything up again each time was.
        if (host?.asBinder() == binder && binder.isBinderAlive) return
        val host = IAirHost.Stub.asInterface(binder) ?: return
        runCatching { binder.linkToDeath({ post { detach() } }, 0) }
        // Hello first: the host closes any panels left from before, and nothing may open a new
        // one until it has, so the host is only published here after.
        runCatching { host.hello(client) }.onFailure { Log.w(TAG, "hello failed", it) }
        this.host = host
        runCatching { apps = host.apps().mapNotNull(AppEntry::parse) }
            .onFailure { Log.w(TAG, "could not list apps", it) }
        Log.i(TAG, "host attached, ${apps.size} apps")
        post { dev.superair.glasses.Home.reconcile() }
        // The scene may have looked for a screen before there was a host to ask. A stand-in can
        // only exist once the binder does, so the search is worth repeating now.
        dev.superair.glasses.GlassesPresenter.refresh()
        dev.superair.glasses.GlassesPresenter.ensureService(context)
        allowNotifications()
    }

    /** Home's notification list needs the listener; the host can switch it on without Settings. */
    private fun allowNotifications() {
        val context = dev.superair.glasses.GlassesPresenter.appContext ?: return
        val component = android.content.ComponentName(context, NotificationFeed::class.java)
        val nm = context.getSystemService(android.app.NotificationManager::class.java)
        if (nm.isNotificationListenerAccessGranted(component)) return
        val host = host ?: return
        Thread { runCatching { host.allowNotificationListener(component.flattenToString()) } }.start()
    }

    private fun detach() {
        Log.w(TAG, "the host went away")
        host = null
        panels.clear()
        fulls.clear()
        page = HOME
        lastGrid = HOME
        focused = null
    }

    /**
     * Put an app on the desk at the first free two-by-three, or wherever there is room: `shapes`
     * in order of preference, or `at` if it is still free.
     */
    fun open(
        app: AppEntry,
        // Two columns by all three rows: a phone app's natural shape, and three of them fill the desk.
        shapes: List<Pair<Int, Int>> = listOf(2 to 3, 2 to 2, 1 to 1),
        at: Place? = null,
    ): PanelState? {
        // The page in view first (Home, from a fullscreen page), then Home, then the others.
        val order = listOf(gridPage, HOME, LEFT, RIGHT).distinct()
        var spot: Pair<Int, Place>? = null
        for (g in order) {
            val taken = panels.filter { it.page == g }.map { it.place }
            val place = (if (g == gridPage) at?.takeIf { wanted -> taken.none { it overlaps wanted } } else null)
                ?: shapes.firstNotNullOfOrNull { (w, h) -> grid.freeSpot(taken, w, h) }
                ?: grid.freeSpot(taken, 1, 1)
            if (place != null) { spot = g to place; break }
        }
        val (onPage, place) = spot ?: run { say("No room on the desk"); return null }
        val panel = PanelState(app, place)
        panel.page = onPage
        panels.add(panel)
        if (page != onPage) goTo(onPage)
        focused = panel
        launcherOpen = false
        dev.superair.glasses.Home.endSearch()
        return panel
    }

    /**
     * The panel's SurfaceView has a surface: open the app on it, or follow it to a new size.
     *
     * Everything about a panel's geometry flows through here. The scene lays the SurfaceView out in
     * its grid cell, the view reports the size it actually got, and that size becomes the display's
     * — so an app is always laid out at exactly the pixels it occupies, and never scaled.
     */
    fun surfaceReady(panel: PanelState, surface: Surface, width: Int, height: Int, dpi: Int) {
        if (dev.superair.mac.MacScreen.owns(panel)) { dev.superair.mac.MacScreen.surface(panel, surface, width, height); return }
        val host = host ?: return
        if (panel.remoteId < 0) {
            runCatching {
                host.openPanel(panel.app.pkg, panel.app.activity, panel.app.label, surface, width, height, dpi)
            }.onSuccess {
                panel.remoteId = it
                panel.error = null
            }.onFailure {
                panel.error = it.message ?: "could not open ${panel.app.label}"
                Log.w(TAG, "openPanel failed", it)
            }
        } else {
            runCatching { host.resizePanel(panel.remoteId, surface, width, height, dpi) }
                .onFailure { Log.w(TAG, "resizePanel failed", it) }
        }
    }

    fun surfaceGone(panel: PanelState) {
        if (dev.superair.mac.MacScreen.owns(panel)) { dev.superair.mac.MacScreen.surfaceGone(panel); return }
        val host = host ?: return
        if (panel.remoteId < 0) return
        // Null parks the display on a tiny reader. Never leave it with no surface at all.
        runCatching { host.setPanelSurface(panel.remoteId, null) }
    }

    fun close(panel: PanelState) {
        if (dev.superair.mac.MacScreen.owns(panel)) dev.superair.mac.MacScreen.closed(panel)
        else if (dev.superair.widgets.Widgets.owns(panel)) Unit
        else runCatching { host?.closePanel(panel.remoteId) }
        forget(panel)
    }

    /** Off the desk: its fullscreen page goes, and the page in view stays the one it was. */
    private fun forget(panel: PanelState) {
        val fullAt = fulls.indexOf(panel)
        if (fullAt >= 0) {
            val viewing = page == GRID_PAGES + fullAt
            fulls.removeAt(fullAt)
            if (viewing) goTo(panel.page, announce = false) else if (page > GRID_PAGES + fullAt) page -= 1
        }
        panels.remove(panel)
        if (focused == panel) focused = onPage().lastOrNull { !it.hidden }
        if (panels.isEmpty()) launcherOpen = true
    }

    /**
     * A tap on the miniature, on the cover or the iPhone: a hidden app comes back and takes focus,
     * the focused one hides (not a fullscreen one), and any other takes focus.
     */
    fun tap(panel: PanelState) {
        when {
            panel.hidden -> focus(panel)
            focused == panel && !panel.full -> hide(panel)
            else -> focus(panel)
        }
    }

    /** Off the glasses, still on the desk: focus moves to the app shown last. */
    fun hide(panel: PanelState) {
        if (panel.full) return
        panel.hidden = true
        if (focused == panel) focused = onPage().lastOrNull { !it.hidden }
    }

    /** Focus, shown, and its page in view. */
    fun focus(panel: PanelState) {
        panel.hidden = false
        val its = pageOf(panel)
        if (page != its) goTo(its)
        focused = panel
        if (panel.remoteId >= 0) runCatching { host?.focusPanel(panel.remoteId) }
        // Draw it last, so a panel you just picked up is the one on top.
        if (panels.lastOrNull() != panel && panels.remove(panel)) panels.add(panel)
    }

    // ------------------------------------------------------------------ pages

    /**
     * The desk's pages: three grids, Left, Home and Right, then a page for each fullscreen app,
     * in the order they were made fullscreen. The glasses show one page at a time; the apps on
     * the others keep running, out of sight.
     */
    const val LEFT = 0
    const val HOME = 1
    const val RIGHT = 2
    const val GRID_PAGES = 3

    /** The page in view. */
    var page: Int by mutableStateOf(HOME)
        private set
    /** The fullscreen apps, each a page after the grid pages. */
    val fulls = mutableStateListOf<PanelState>()
    /** The grid page last in view: where new apps go from a fullscreen page. */
    private var lastGrid = HOME
    val gridPage: Int get() = if (page < GRID_PAGES) page else lastGrid

    val pageCount: Int get() = GRID_PAGES + fulls.size

    fun pageName(i: Int = page): String = when (i) {
        LEFT -> "Left"
        HOME -> "Home"
        RIGHT -> "Right"
        else -> fulls.getOrNull(i - GRID_PAGES)?.app?.label ?: ""
    }

    /** The fullscreen app whose page is in view, if one is. */
    val fullscreen: PanelState? get() = fulls.getOrNull(page - GRID_PAGES)

    private fun pageOf(panel: PanelState) = if (panel.full) GRID_PAGES + fulls.indexOf(panel) else panel.page

    /** The apps on the page in view, hidden ones too (the miniature shows them, dimmed). */
    fun onPage(): List<PanelState> = fullscreen?.let { listOf(it) } ?: panels.filter { it.page == page && !it.full }

    /** What the glasses show: the page's apps that are not hidden. */
    fun shown(): List<PanelState> = onPage().filter { !it.hidden }

    fun goTo(target: Int, announce: Boolean = true) {
        val to = target.coerceIn(0, pageCount - 1)
        if (to < GRID_PAGES) lastGrid = to
        if (to == page) return
        page = to
        focused = shown().lastOrNull()
        if (announce) say(pageName(to))
    }

    /** The arrows beside the miniature. */
    fun turn(by: Int) = goTo(page + by)

    /**
     * An app carried onto an arrow: to the grid page that way, which comes into view with it. It
     * keeps its cells if they are free there, or takes the first free ones of its size; with none
     * free it keeps its cells anyway, over what is there, as a drag would leave it.
     */
    fun moveToPage(panel: PanelState, target: Int): Boolean {
        if (panel.full || target !in 0 until GRID_PAGES || target == panel.page) return false
        val taken = panels.filter { it.page == target && it != panel && !it.full }.map { it.place }
        if (taken.any { it overlaps panel.place }) {
            grid.freeSpot(taken, panel.place.spanX, panel.place.spanY)?.let { panel.place = it }
        }
        panel.page = target
        panel.hidden = false
        goTo(target)
        focused = panel
        return true
    }

    /** Where a panel is drawn: its cells, or the whole canvas while it is fullscreen. */
    fun boundsOf(panel: PanelState): Rect =
        if (panel.full) Rect(0, 0, canvas.first, canvas.second) else grid.bounds(panel.place)

    /** Fullscreen on a page of its own, and there; or back to its cells, and its page. */
    fun toggleFullscreen(panel: PanelState) {
        panel.hidden = false
        if (panel.full) {
            val at = fulls.indexOf(panel)
            fulls.remove(panel)
            panel.full = false
            if (page > GRID_PAGES + at) page -= 1
            page = panel.page.also { lastGrid = it }
        } else {
            panel.full = true
            fulls.add(panel)
            page = GRID_PAGES + fulls.size - 1
        }
        focused = panel
        focus(panel)
    }

    fun place(panel: PanelState, place: Place) {
        panel.place = grid.clamp(place)
        makeRoom(panel)
    }

    /** Set a panel's footprint outright, which is what the size chooser asks for. */
    fun resizeTo(panel: PanelState, spanX: Int, spanY: Int) {
        val (minX, minY) = smallest(panel)
        panel.place = grid.clamp(panel.place.copy(spanX = spanX.coerceAtLeast(minX), spanY = spanY.coerceAtLeast(minY)))
        makeRoom(panel)
    }

    /** The panel being moved or sized, and when: one drag is one run of these. */
    private var mover: PanelState? = null
    private var lastMove = 0L
    /** Where the panels this drag pushed aside were, to go back to once it moves on. */
    private val pushed = HashMap<PanelState, Place>()

    /**
     * Nothing ends up under a panel that is moved or sized: whatever it now covers slides to the
     * nearest free cells of its own size on that page. A drag passes over the desk cell by cell,
     * so a panel pushed aside goes back to where it was as soon as the drag has moved on from it.
     * With no room anywhere for it, it stays where it is.
     */
    private fun makeRoom(panel: PanelState) {
        if (panel.full) return
        val now = System.currentTimeMillis()
        if (mover != panel || now - lastMove > 1_500) pushed.clear()
        mover = panel
        lastMove = now
        val others = panels.filter { it != panel && it.page == panel.page && !it.full }
        for ((p, home) in pushed.toList()) {
            if (p !in others) { pushed.remove(p); continue }
            if (!(home overlaps panel.place) && others.none { it != p && it.place overlaps home }) {
                p.place = home
                pushed.remove(p)
            }
        }
        for (p in others) {
            if (!(p.place overlaps panel.place)) continue
            val taken = others.filter { it != p }.map { it.place } + panel.place
            val spot = grid.nearestFreeSpot(taken, p.place.spanX, p.place.spanY, pushed[p] ?: p.place) ?: continue
            pushed.putIfAbsent(p, p.place)
            p.place = spot
        }
    }

    /** The fewest cells a panel can have: one, or more for the Mac, whose screen needs the room. */
    fun smallest(panel: PanelState): Pair<Int, Int> =
        if (dev.superair.mac.MacScreen.isScreen(panel)) dev.superair.mac.MacScreen.SMALLEST else 1 to 1

    /** Grow or shrink the focused panel inside the grid. */
    fun resize(panel: PanelState, dx: Int, dy: Int) {
        val current = panel.place
        panel.place = grid.clamp(current.copy(
            spanX = (current.spanX + dx).coerceIn(smallest(panel).first, Grid.COLUMNS),
            spanY = (current.spanY + dy).coerceIn(smallest(panel).second, Grid.ROWS),
        ))
        makeRoom(panel)
    }

    /** A line at the bottom of the view for a few seconds. */
    fun say(text: String) {
        message = text
        android.os.Handler(android.os.Looper.getMainLooper()).postDelayed({ if (message == text) message = null }, 3_000)
    }

    private fun post(block: () -> Unit) {
        android.os.Handler(android.os.Looper.getMainLooper()).post(block)
    }
}
