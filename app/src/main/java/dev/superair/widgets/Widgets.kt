package dev.superair.widgets

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.toArgb
import dev.superair.Air
import dev.superair.AppEntry
import dev.superair.PanelState
import dev.superair.glasses.Home
import dev.superair.hud.HudTheme

/**
 * Widgets: SuperAir's own panels on the desk, drawn on the glasses rather than run in a display —
 * a clock, the weather, a map, as TheHud has them. Each sits in the grid like an app, moves and
 * sizes like one, and goes fullscreen like one, where it becomes TheHud's full app.
 *
 * A widget is a panel whose app is one of ours: [PREFIX] and its kind. Its remoteId stays -1, so
 * nothing the cursor does on it reaches the host.
 */
object Widgets {
    const val PREFIX = "dev.superair.widget."

    enum class Kind(val id: String, val title: String, val shapes: List<Pair<Int, Int>>) {
        CLOCK("clock", "Clock", listOf(2 to 1, 1 to 1)),
        WEATHER("weather", "Weather", listOf(2 to 2, 2 to 1, 1 to 1)),
        MAP("map", "Map", listOf(2 to 2, 2 to 1, 1 to 1)),
        CALENDAR("calendar", "Calendar", listOf(2 to 2, 2 to 1, 1 to 1)),
        MUSIC("music", "Music", listOf(2 to 1, 1 to 1, 2 to 2)),
        ACTIVITY("activity", "Activity", listOf(2 to 1, 1 to 1, 2 to 2)),
        SKY("sky", "Sky", listOf(1 to 1, 2 to 1, 2 to 2)),
        NOTE("note", "Note", listOf(1 to 1, 2 to 1, 2 to 2)),
        CAPTIONS("captions", "Captions", listOf(2 to 1, 2 to 2, 1 to 1));

        val pkg: String get() = PREFIX + id
    }

    /** Pictures of the widgets in tests: the data is staged, so nothing reads the phone. */
    internal var still = false

    /** The widget+ picker is up, on Home on the glasses and on the cover. */
    var picking by mutableStateOf(false)

    fun kindOf(panel: PanelState): Kind? = kindOf(panel.app.pkg)
    fun kindOf(pkg: String): Kind? = if (pkg.startsWith(PREFIX)) Kind.entries.firstOrNull { it.pkg == pkg } else null
    fun owns(panel: PanelState) = panel.app.pkg.startsWith(PREFIX)

    fun toggle() {
        picking = !picking
        if (picking) {
            Home.settingsOpen = false
            Home.notificationsOpen = false
            Home.openFolder = null
            dev.superair.mac.MacScreen.picking = false
        }
    }

    /** What each needs allowed on the phone, asked for on the cover when it is added. */
    fun permissions(kind: Kind): List<String> = when (kind) {
        Kind.MAP, Kind.SKY -> listOf(android.Manifest.permission.ACCESS_FINE_LOCATION, android.Manifest.permission.ACCESS_COARSE_LOCATION)
        Kind.CALENDAR -> listOf(android.Manifest.permission.READ_CALENDAR)
        Kind.ACTIVITY -> listOf(android.Manifest.permission.ACTIVITY_RECOGNITION)
        Kind.CAPTIONS -> listOf(android.Manifest.permission.RECORD_AUDIO)
        else -> emptyList()
    }

    /** One on the desk, in the first free cells of its shape, on the page in view. */
    fun add(kind: Kind): PanelState? {
        picking = false
        dev.superair.MainActivity.askFor(kind)
        return Air.open(AppEntry(kind.title, kind.pkg, kind.id), kind.shapes)
    }

    /** A permission was answered: whatever needs it looks again. */
    fun permissionsChanged() {
        MapData.permissionChanged()
        Agenda.refresh()
        if (::appContext.isInitialized) Steps.start(appContext)
    }

    private lateinit var appContext: android.content.Context

    /** The data that runs while SuperAir does, not only while a widget is drawn. */
    fun init(context: android.content.Context) {
        appContext = context.applicationContext
        Steps.start(appContext)
        NoteData.init(appContext)
        Captions.init(appContext)
    }

    /** Typing while the note is being written goes to it. */
    fun type(text: String): Boolean {
        if (!writingNote()) return false
        NoteData.type(text)
        return true
    }

    fun key(code: Int): Boolean = writingNote() && NoteData.key(code)

    private fun writingNote(): Boolean {
        if (!NoteData.writing) return false
        if (Air.panels.none { kindOf(it) == Kind.NOTE }) { NoteData.writing = false; return false }
        return true
    }

    fun add(id: String): PanelState? = Kind.entries.firstOrNull { it.id == id }?.let(::add)

    /** A click on a widget, at a point inside it in canvas pixels. */
    fun click(panel: PanelState, x: Float, y: Float, width: Float, height: Float) {
        val kind = kindOf(panel)
        if (kind != Kind.NOTE) NoteData.writing = false
        val d = design(panel, width, height)
        val p = d.point(x, y)
        when (kind) {
            Kind.MAP -> MapZoom.hit(panel, x, y, width, height)?.let { MapData.zoom(it) }
            Kind.WEATHER -> dev.superair.glasses.Weather.refresh(force = true)
            Kind.CALENDAR -> Agenda.refresh()
            Kind.ACTIVITY -> Steps.flush()
            Kind.MUSIC -> MusicLayout.buttons(d.width, d.height, d.large).firstOrNull { it.second.contains(p) }?.let { NowPlaying.control(it.first) }
            Kind.CAPTIONS -> Captions.toggle()
            Kind.NOTE -> if (!d.large) NoteData.writing = !NoteData.writing else when (NoteLayout.buttons().firstOrNull { it.second.contains(p) }?.first) {
                NoteLayout.Button.WRITE -> NoteData.writing = !NoteData.writing
                NoteLayout.Button.RESTART -> NoteData.restart()
                NoteLayout.Button.SLOWER -> NoteData.faster(-1)
                NoteLayout.Button.PLAY -> NoteData.toggleRunning()
                NoteLayout.Button.FASTER -> NoteData.faster(1)
                null -> Unit
            }
            else -> Unit
        }
    }

    /** A scroll on a widget: the map zooms; the rest have nothing to scroll. */
    fun scroll(panel: PanelState, dy: Float) {
        if (dy == 0f) return
        // The teleprompter moves with the wheel, in the app's points.
        if (kindOf(panel) == Kind.NOTE) {
            val b = Air.boundsOf(panel)
            val d = design(panel, b.width.toFloat(), b.height.toFloat())
            if (d.large) NoteData.scrollBy(dy / d.scale)
            return
        }
        if (kindOf(panel) != Kind.MAP) return
        // A two-finger stroke arrives as many small steps: a zoom step for each stretch of it.
        val now = System.currentTimeMillis()
        if (now - lastScroll > 400) scrolled = 0f
        lastScroll = now
        scrolled += dy
        while (kotlin.math.abs(scrolled) >= SCROLL_STEP) {
            MapData.zoom(if (scrolled < 0) 1 else -1)
            scrolled -= kotlin.math.sign(scrolled) * SCROLL_STEP
        }
    }

    private var scrolled = 0f
    private var lastScroll = 0L
    private const val SCROLL_STEP = 60f

    // ------------------------------------------------------------------ icons

    private val icons = HashMap<Kind, Bitmap>()

    /**
     * Each widget's round icon: the theme's colour with a black glyph, so it reads as one of
     * SuperAir's own beside the apps' icons, on the miniatures and on the Mac.
     */
    fun bitmap(kind: Kind, size: Int = 128): Bitmap = icons.getOrPut(kind) {
        val b = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888)
        val c = Canvas(b)
        val s = size.toFloat()
        val fill = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = HudTheme.accent.toArgb() }
        c.drawCircle(s / 2, s / 2, s / 2, fill)
        val ink = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = android.graphics.Color.BLACK; style = Paint.Style.STROKE; strokeWidth = s * 0.07f
            strokeCap = Paint.Cap.ROUND; strokeJoin = Paint.Join.ROUND
        }
        val solid = Paint(ink).apply { style = Paint.Style.FILL }
        when (kind) {
            Kind.CLOCK -> {
                c.drawCircle(s / 2, s / 2, s * 0.28f, ink)
                c.drawLine(s / 2, s / 2, s / 2, s * 0.32f, ink)
                c.drawLine(s / 2, s / 2, s * 0.63f, s * 0.57f, ink)
            }
            Kind.WEATHER -> {
                // A sun behind a cloud.
                c.drawCircle(s * 0.6f, s * 0.4f, s * 0.13f, ink)
                val cloud = Path().apply {
                    addRoundRect(RectF(s * 0.22f, s * 0.5f, s * 0.72f, s * 0.7f), s * 0.1f, s * 0.1f, Path.Direction.CW)
                    addCircle(s * 0.4f, s * 0.5f, s * 0.12f, Path.Direction.CW)
                    addCircle(s * 0.55f, s * 0.53f, s * 0.09f, Path.Direction.CW)
                }
                c.drawPath(cloud, solid)
            }
            Kind.MAP -> {
                // A pin.
                val pin = Path().apply {
                    moveTo(s / 2, s * 0.78f)
                    cubicTo(s * 0.3f, s * 0.55f, s * 0.3f, s * 0.42f, s * 0.3f, s * 0.42f)
                    arcTo(RectF(s * 0.3f, s * 0.22f, s * 0.7f, s * 0.62f), 180f, 180f)
                    cubicTo(s * 0.7f, s * 0.42f, s * 0.7f, s * 0.55f, s / 2, s * 0.78f)
                    close()
                }
                c.drawPath(pin, solid)
                c.drawCircle(s / 2, s * 0.42f, s * 0.08f, fill)
            }
            Kind.CALENDAR -> {
                // A page with its top bar and two rings.
                c.drawRoundRect(RectF(s * 0.27f, s * 0.3f, s * 0.73f, s * 0.72f), s * 0.06f, s * 0.06f, ink)
                c.drawRect(RectF(s * 0.27f, s * 0.3f, s * 0.73f, s * 0.42f), solid)
                c.drawLine(s * 0.38f, s * 0.24f, s * 0.38f, s * 0.33f, ink)
                c.drawLine(s * 0.62f, s * 0.24f, s * 0.62f, s * 0.33f, ink)
                c.drawCircle(s * 0.42f, s * 0.56f, s * 0.035f, solid)
                c.drawCircle(s * 0.58f, s * 0.56f, s * 0.035f, solid)
            }
            Kind.MUSIC -> {
                // A quaver.
                c.drawCircle(s * 0.42f, s * 0.66f, s * 0.09f, solid)
                c.drawLine(s * 0.5f, s * 0.66f, s * 0.5f, s * 0.27f, ink)
                c.drawLine(s * 0.5f, s * 0.27f, s * 0.66f, s * 0.36f, ink)
            }
            Kind.ACTIVITY -> {
                // A ring, mostly closed.
                c.drawArc(RectF(s * 0.28f, s * 0.28f, s * 0.72f, s * 0.72f), -90f, 290f, false, ink)
                c.drawCircle(s / 2, s / 2, s * 0.07f, solid)
            }
            Kind.SKY -> {
                // A crescent and a star.
                val moon = Path().apply {
                    addCircle(s * 0.46f, s * 0.54f, s * 0.2f, Path.Direction.CW)
                    op(Path().apply { addCircle(s * 0.56f, s * 0.46f, s * 0.17f, Path.Direction.CW) }, Path.Op.DIFFERENCE)
                }
                c.drawPath(moon, solid)
                c.drawCircle(s * 0.68f, s * 0.32f, s * 0.04f, solid)
            }
            Kind.NOTE -> {
                // Three lines of writing.
                for ((i, w) in listOf(0.46f, 0.46f, 0.3f).withIndex()) {
                    val y = s * (0.38f + i * 0.12f)
                    c.drawLine(s * 0.27f, y, s * (0.27f + w), y, ink)
                }
            }
            Kind.CAPTIONS -> {
                // A speech bubble with two lines in it.
                val bubble = Path().apply {
                    addRoundRect(RectF(s * 0.22f, s * 0.28f, s * 0.78f, s * 0.64f), s * 0.08f, s * 0.08f, Path.Direction.CW)
                    moveTo(s * 0.34f, s * 0.6f); lineTo(s * 0.32f, s * 0.76f); lineTo(s * 0.48f, s * 0.62f); close()
                }
                c.drawPath(bubble, solid)
                val gap = Paint(ink).apply { color = fill.color; strokeWidth = s * 0.05f }
                c.drawLine(s * 0.32f, s * 0.41f, s * 0.68f, s * 0.41f, gap)
                c.drawLine(s * 0.32f, s * 0.52f, s * 0.56f, s * 0.52f, gap)
            }
        }
        b
    }

    private val images = HashMap<Kind, ImageBitmap>()
    fun icon(kind: Kind): ImageBitmap = images.getOrPut(kind) { bitmap(kind).asImageBitmap() }
    fun icon(panel: PanelState): ImageBitmap? = kindOf(panel)?.let(::icon)
}
