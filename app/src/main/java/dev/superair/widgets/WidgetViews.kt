package dev.superair.widgets

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.requiredSize
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicText
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Add
import androidx.compose.material.icons.rounded.NightsStay
import androidx.compose.material.icons.rounded.Remove
import androidx.compose.material.icons.rounded.WbSunny
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ColorFilter
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.rotate
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.drawText
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import dev.superair.PanelState
import dev.superair.glasses.Home
import dev.superair.glasses.Weather
import dev.superair.hud.HudTheme
import kotlinx.coroutines.delay
import java.text.SimpleDateFormat
import java.util.Calendar
import java.util.Date
import java.util.Locale
import java.util.TimeZone
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/** TheHud's full apps are laid out on its safe frame: the canvas less 64 points all round. */
internal const val APP_W = 1792f
internal const val APP_H = 952f

/** Big enough for the full app rather than the widget: fullscreen, or most of the grid. */
fun isLarge(panel: PanelState, width: Float, height: Float) = panel.full || (width >= 1100f && height >= 620f)

/**
 * A widget on the glasses, at its cells' pixels. Small, it is TheHud's widget; fullscreen (or
 * given most of the grid) it is TheHud's app. Either is laid out at the size it was designed for
 * and scaled into the cells, so it looks the same at every size, only larger.
 */
@Composable
fun WidgetPanel(panel: PanelState, width: Int, height: Int) {
    val kind = Widgets.kindOf(panel) ?: return
    val w = width.toFloat(); val h = height.toFloat()
    val large = isLarge(panel, w, h)
    if (kind == Widgets.Kind.MAP) { MapView(w, h, large); return }
    // Held up large the sky is the whole panel, as the map is: no card round it.
    if (kind == Widgets.Kind.SKY && large) { SkyChart(w, h); return }
    val design = design(panel, w, h)
    val shape = RoundedCornerShape(10.dp)
    // Pure black and no edge: on the glasses a widget is only its content, floating in the room.
    Box(Modifier.fillMaxSize().clip(shape).background(Color.Black),
        contentAlignment = Alignment.Center) {
        if (large) {
            // The canvas less the safe inset, fullscreen; elsewhere, the app scaled to fit.
            Scaled(APP_W, APP_H, design.scale) {
                androidx.compose.runtime.CompositionLocalProvider(LocalDesign provides (panel to design)) {
                    when (kind) {
                        Widgets.Kind.CLOCK -> ClockApp()
                        Widgets.Kind.WEATHER -> WeatherApp()
                        else -> LargeWidget(kind)
                    }
                }
            }
        } else {
            Scaled(design.width, design.height, design.scale) {
                androidx.compose.runtime.CompositionLocalProvider(LocalDesign provides (panel to design)) {
                    when (kind) {
                        Widgets.Kind.CLOCK -> ClockWidget(design.width, design.height)
                        Widgets.Kind.WEATHER -> WeatherWidget(design.width, design.height)
                        else -> SmallWidget(kind, design.width, design.height)
                    }
                }
            }
        }
    }
}

/**
 * Where a widget's design sits in its panel: the size it is laid out at, the scale it is drawn
 * at, and its top left, so a click in the panel's pixels can be found in the design's points.
 */
class Design(val large: Boolean, val width: Float, val height: Float, val scale: Float, val left: Float, val top: Float) {
    fun point(x: Float, y: Float) = Offset((x - left) / scale, (y - top) / scale)
}

fun design(panel: PanelState, w: Float, h: Float): Design {
    if (isLarge(panel, w, h)) {
        // The canvas less the safe inset, fullscreen; elsewhere, the app scaled to fit.
        val inner = if (panel.full) 64f else 0f
        val s = min((w - 2 * inner) / APP_W, (h - 2 * inner) / APP_H)
        return Design(true, APP_W, APP_H, s, (w - APP_W * s) / 2, (h - APP_H * s) / 2)
    }
    val s = min(w / 400f, h / 330f).coerceIn(0.55f, 1.6f)
    return Design(false, w / s, h / s, s, 0f, 0f)
}

/** The panel and design being drawn, for the cursor's hover on a widget's buttons. */
val LocalDesign = androidx.compose.runtime.staticCompositionLocalOf<Pair<PanelState, Design>?> { null }

/** The cursor over a rectangle of the design in front, in the design's points. */
internal fun hoveredIn(r: Rect, at: Pair<PanelState, Design>?): Boolean {
    val (panel, d) = at ?: return false
    if (dev.superair.Pointer.overPanel() != panel) return false
    val b = dev.superair.Air.boundsOf(panel)
    return r.contains(d.point(dev.superair.Pointer.x - b.x, dev.superair.Pointer.y - b.y))
}

/** Content laid out at a design size, drawn scaled. */
@Composable
internal fun Scaled(width: Float, height: Float, scale: Float, content: @Composable () -> Unit) {
    Box(Modifier.size((width * scale).dp, (height * scale).dp), contentAlignment = Alignment.Center) {
        // Laid out at its own size, centred over the smaller box, and scaled about its centre to fill it.
        Box(Modifier.requiredSize(width.dp, height.dp).graphicsLayer { scaleX = scale; scaleY = scale }) { content() }
    }
}

internal fun Modifier.at(r: Rect) = offset(r.left.dp, r.top.dp).size(r.width.dp, r.height.dp)

@Composable
internal fun Label(text: String, accent: Boolean = false) =
    BasicText(text, style = HudTheme.mont(15f, tracking = 3f, color = if (accent) HudTheme.accent else HudTheme.inkDim), maxLines = 1)

@Composable
internal fun Icon(vector: ImageVector, size: Float, color: Color = HudTheme.ink) =
    Image(vector, null, Modifier.size(size.dp), colorFilter = ColorFilter.tint(color))

/** The time, ticking each second or each minute, on the boundary. */
@Composable
internal fun rememberNow(everyMs: Long): Long {
    var now by remember { mutableLongStateOf(System.currentTimeMillis()) }
    LaunchedEffect(everyMs) {
        while (true) {
            now = System.currentTimeMillis()
            delay(everyMs - now % everyMs + 5)
        }
    }
    return now
}

// ------------------------------------------------------------------ clock

internal fun format(pattern: String, at: Long, zone: TimeZone? = null): String =
    SimpleDateFormat(pattern, Locale.US).apply { zone?.let { timeZone = it } }.format(Date(at))

internal fun timeOf(at: Long, zone: TimeZone? = null) = format(if (Home.clock24) "H:mm" else "h:mm", at, zone)

@Composable
private fun ClockWidget(width: Float, height: Float) {
    val now = rememberNow(60_000)
    val narrow = width < 520
    Column(Modifier.fillMaxSize().padding(26.dp)) {
        Row(verticalAlignment = Alignment.Bottom, horizontalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.offset(y = (-12).dp)) {
            BasicText(timeOf(now), style = HudTheme.mont(min(112f, (width - 52) / 3.1f), tracking = -4f), maxLines = 1)
            if (!Home.clock24) BasicText(format("a", now), style = HudTheme.mont(30f), modifier = Modifier.padding(bottom = 22.dp))
        }
        BasicText(format(if (narrow) "EEE  ·  d MMM" else "EEEE  ·  d MMMM", now).uppercase(),
            style = HudTheme.mont(19f, tracking = 2.5f, color = HudTheme.inkDim), maxLines = 1, overflow = TextOverflow.Ellipsis,
            modifier = Modifier.offset(y = (-12).dp))
        Spacer(Modifier.weight(1f))
        // Elsewhere, only on a clock bigger than two cells: the same three cities as the full clock.
        val cells = LocalDesign.current?.first?.place?.let { it.spanX * it.spanY } ?: 1
        if (cells > 2 && height >= 300) {
            val cities = worldClocks(now).take(if (narrow) 2 else 3)
            Row(Modifier.fillMaxWidth()) {
                for (c in cities) Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    BasicText(c.city, style = HudTheme.mont(13f, tracking = 2f, color = HudTheme.inkDim), maxLines = 1)
                    BasicText(c.time, style = HudTheme.mont(26f), maxLines = 1)
                }
            }
        }
    }
}

private class City(val city: String, val time: String, val offset: String, val day: Boolean)

/** Three cities, none in the wearer's own time. */
private fun worldClocks(now: Long): List<City> {
    val here = TimeZone.getDefault().getOffset(now)
    return listOf("NEW YORK" to "America/New_York", "LONDON" to "Europe/London", "TOKYO" to "Asia/Tokyo",
        "SYDNEY" to "Australia/Sydney", "LOS ANGELES" to "America/Los_Angeles")
        .map { (name, id) -> name to TimeZone.getTimeZone(id) }
        .filter { it.second.getOffset(now) != here }
        .take(3)
        .map { (name, zone) ->
            val diff = (zone.getOffset(now) - here) / 3_600_000.0
            val hour = Calendar.getInstance(zone).apply { timeInMillis = now }.get(Calendar.HOUR_OF_DAY)
            val sign = if (diff >= 0) "+" else "−"
            val amount = kotlin.math.abs(diff).let { if (it % 1.0 == 0.0) "${it.toInt()}" else "%.1f".format(Locale.US, it) }
            City(name, timeOf(now, zone), "$sign${amount}H", hour in 7..18)
        }
}

@Composable
private fun ClockApp() {
    val now = rememberNow(1_000)
    Box(Modifier.fillMaxSize()) {
        Box(Modifier.at(Rect(72f, 56f, 400f, 80f))) { Label("CLOCK") }
        ClockDial(now, Modifier.at(Rect(Offset(60f, 126f), Size(700f, 700f))))
        Column(Modifier.at(Rect(Offset(824f, 0f), Size(916f, 340f))), verticalArrangement = Arrangement.Bottom) {
            Row(verticalAlignment = Alignment.Bottom, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                BasicText(timeOf(now), style = HudTheme.mont(176f, tracking = -6f), maxLines = 1)
                Column(Modifier.padding(bottom = 34.dp)) {
                    if (!Home.clock24) BasicText(format("a", now), style = HudTheme.mont(34f))
                    BasicText(format("ss", now), style = HudTheme.mont(64f, color = HudTheme.accent))
                }
            }
            BasicText(format("EEEE  ·  d MMMM", now).uppercase(), style = HudTheme.mont(28f, tracking = 4f, color = HudTheme.inkDim), maxLines = 1)
        }
        Row(Modifier.at(Rect(Offset(824f, 440f), Size(916f, 170f))), verticalAlignment = Alignment.CenterVertically) {
            worldClocks(now).forEachIndexed { i, c ->
                if (i > 0) Box(Modifier.width(1.dp).height(110.dp).background(Color.White.copy(alpha = 0.1f)))
                Column(Modifier.weight(1f).padding(horizontal = 28.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        Icon(if (c.day) Icons.Rounded.WbSunny else Icons.Rounded.NightsStay, 16f, HudTheme.inkDim)
                        BasicText(c.city, style = HudTheme.mont(16f, tracking = 3f, color = HudTheme.inkDim), maxLines = 1)
                    }
                    BasicText(c.time, style = HudTheme.mont(48f), maxLines = 1)
                    BasicText(c.offset, style = HudTheme.mont(16f, tracking = 2f, color = HudTheme.inkFaint))
                }
            }
        }
        // The day's light, from the weather, when there is a reading.
        Weather.report?.let { r ->
            if (r.sunrise != null && r.sunset != null) {
                Row(Modifier.at(Rect(Offset(852f, 700f), Size(860f, 120f))), horizontalArrangement = Arrangement.spacedBy(80.dp)) {
                    for ((label, value) in listOf("SUNRISE" to r.sunrise, "SUNSET" to r.sunset)) Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                        Label(label)
                        BasicText(value, style = HudTheme.mont(40f), maxLines = 1)
                    }
                }
            }
        }
    }
}

/** An analogue face, as TheHud's: ticks, four numbers, three hands. */
@Composable
private fun ClockDial(now: Long, modifier: Modifier) {
    val cal = Calendar.getInstance().apply { timeInMillis = now }
    val sec = cal.get(Calendar.SECOND).toDouble()
    val min = cal.get(Calendar.MINUTE) + sec / 60
    val hour = cal.get(Calendar.HOUR) + min / 60
    val accent = HudTheme.accent
    Box(modifier) {
        Canvas(Modifier.fillMaxSize()) {
            val c = Offset(size.width / 2, size.height / 2)
            val r = size.minDimension / 2
            drawCircle(Color.White.copy(alpha = 0.12f), r - 2, c, style = Stroke(2f))
            val outer = r - 22
            for (i in 0 until 60) {
                val major = i % 5 == 0
                rotate(i * 6f, c) {
                    drawLine(if (major) Color.White else Color.White.copy(alpha = 0.35f), Offset(c.x, c.y - outer),
                        Offset(c.x, c.y - outer + if (major) 40f else 14f), if (major) 7f else 2.5f, StrokeCap.Round)
                }
            }
            fun hand(turns: Double, length: Float, width: Float, color: Color, tail: Float = 0f) {
                rotate((turns * 360).toFloat(), c) {
                    drawLine(Color.Black.copy(alpha = 0.6f), Offset(c.x, c.y + tail), Offset(c.x, c.y - length), width + 6, StrokeCap.Round)
                    drawLine(color, Offset(c.x, c.y + tail), Offset(c.x, c.y - length), width, StrokeCap.Round)
                }
            }
            hand(hour / 12, r * 0.52f, 16f, Color.White)
            hand(min / 60, r * 0.76f, 10f, Color.White)
            hand(sec / 60, r * 0.84f, 4f, accent, 56f)
            drawCircle(accent, 14f, c)
            drawCircle(Color.Black, 5f, c)
        }
        BoxWithConstraints(Modifier.fillMaxSize()) {
            val r = maxWidth.value / 2
            for ((n, dx, dy) in listOf(Triple("12", 0f, -1f), Triple("3", 1f, 0f), Triple("6", 0f, 1f), Triple("9", -1f, 0f))) {
                Box(Modifier.offset((r + dx * (r - 112) - 50).dp, (r + dy * (r - 112) - 30).dp).size(100.dp, 60.dp), contentAlignment = Alignment.Center) {
                    BasicText(n, style = HudTheme.mont(46f, color = HudTheme.inkDim))
                }
            }
        }
    }
}

// ------------------------------------------------------------------ weather

/**
 * The weather in a line drawing, as TheHud draws it on the iPhone: a cloud from three puffs and a
 * flat base, with what falls from it under it. Lines, not fills, so it stays light on the glasses.
 */
@Composable
fun WeatherGlyph(code: Int, day: Boolean, size: Float, color: Color = HudTheme.ink) {
    Canvas(Modifier.size(size.dp)) {
        val u = this.size.width
        val sw = u * 0.055f
        val line = Stroke(sw, cap = StrokeCap.Round, join = androidx.compose.ui.graphics.StrokeJoin.Round)
        fun p(x: Float, y: Float) = Offset(x * u, y * u)
        fun sun(cx: Float, cy: Float, r: Float) {
            drawCircle(color, r * u, p(cx, cy), style = line)
            for (i in 0 until 8) {
                val a = Math.toRadians(i * 45.0)
                val (c, s) = cos(a).toFloat() to kotlin.math.sin(a).toFloat()
                drawLine(color, p(cx + c * r * 1.55f, cy + s * r * 1.55f), p(cx + c * r * 2.1f, cy + s * r * 2.1f), sw, StrokeCap.Round)
            }
        }
        fun moon(cx: Float, cy: Float, r: Float) {
            val disc = Path().apply { addOval(Rect(p(cx, cy), r * u)) }
            val bite = Path().apply { addOval(Rect(p(cx + r * 0.55f, cy - r * 0.45f), r * 0.85f * u)) }
            drawPath(Path.combine(androidx.compose.ui.graphics.PathOperation.Difference, disc, bite), color, style = line)
        }
        fun cloud(dx: Float = 0f, dy: Float = 0f, k: Float = 1f) {
            fun q(x: Float, y: Float) = p(dx + 0.5f + (x - 0.5f) * k, dy + 0.5f + (y - 0.5f) * k)
            var shape = Path().apply { addOval(Rect(q(0.31f, 0.56f), 0.15f * k * u)) }
            for ((c, r) in listOf(q(0.52f, 0.44f) to 0.21f, q(0.73f, 0.57f) to 0.14f)) {
                shape = Path.combine(androidx.compose.ui.graphics.PathOperation.Union, shape, Path().apply { addOval(Rect(c, r * k * u)) })
            }
            shape = Path.combine(androidx.compose.ui.graphics.PathOperation.Union, shape,
                Path().apply { addRect(Rect(q(0.31f, 0.56f), q(0.73f, 0.71f))) })
            // Black inside, so a sun behind it is hidden by it, then its outline.
            drawPath(shape, Color.Black)
            drawPath(shape, color, style = line)
        }
        fun falling(xs: List<Float>, long: Float) {
            for (x in xs) drawLine(color, p(x, 0.8f), p(x - long * 0.4f, 0.8f + long), sw, StrokeCap.Round)
        }
        when (code) {
            0, 1 -> if (day) sun(0.5f, 0.5f, 0.17f) else moon(0.5f, 0.5f, 0.28f)
            2 -> { if (day) sun(0.36f, 0.36f, 0.12f) else moon(0.36f, 0.34f, 0.18f); cloud(0.08f, 0.1f, 0.85f) }
            45, 48 -> for ((i, y) in listOf(0.38f, 0.52f, 0.66f).withIndex()) {
                drawLine(color, p(0.2f + i * 0.06f, y), p(0.8f - (2 - i) * 0.06f, y), sw, StrokeCap.Round)
            }
            in 51..57 -> { cloud(0f, -0.06f); for (x in listOf(0.38f, 0.52f, 0.66f)) drawCircle(color, sw * 0.7f, p(x, 0.84f)) }
            61, 63, 80, 81 -> { cloud(0f, -0.06f); falling(listOf(0.4f, 0.54f, 0.68f), 0.12f) }
            65, 66, 67, 82 -> { cloud(0f, -0.06f); falling(listOf(0.34f, 0.46f, 0.58f, 0.7f), 0.16f) }
            in 71..77, 85, 86 -> {
                cloud(0f, -0.06f)
                for ((x, y) in listOf(0.38f to 0.82f, 0.52f to 0.88f, 0.66f to 0.82f)) drawCircle(color, sw * 0.9f, p(x, y), style = Stroke(sw * 0.6f))
            }
            in 95..99 -> {
                cloud(0f, -0.06f)
                drawPath(Path().apply {
                    moveTo(0.55f * u, 0.72f * u); lineTo(0.45f * u, 0.85f * u); lineTo(0.55f * u, 0.85f * u); lineTo(0.47f * u, 0.97f * u)
                }, color, style = line)
            }
            else -> cloud()
        }
    }
}

@Composable
private fun Waiting(size: Float) {
    val context = LocalContext.current
    val located = context.checkSelfPermission(android.Manifest.permission.ACCESS_COARSE_LOCATION) ==
        android.content.pm.PackageManager.PERMISSION_GRANTED
    BasicText(if (located) "Waiting for a reading" else "Needs location, to know where",
        style = HudTheme.mont(size, FontWeight.SemiBold, color = HudTheme.inkDim))
}

@Composable
private fun WeatherWidget(width: Float, height: Float) {
    val r = Weather.report
    Column(Modifier.fillMaxSize().padding(26.dp)) {
        if (r == null) {
            Label("WEATHER")
            Spacer(Modifier.height(10.dp))
            Waiting(24f)
            return@Column
        }
        Row(Modifier.fillMaxWidth()) {
            Row(verticalAlignment = Alignment.Top, modifier = Modifier.offset(y = (-10).dp)) {
                BasicText("${r.temperature}", style = HudTheme.mont(84f, tracking = -3f))
                BasicText("°", style = HudTheme.mont(50f))
            }
            Spacer(Modifier.weight(1f))
            WeatherGlyph(r.code, r.day, 58f)
        }
        BasicText(r.condition, style = HudTheme.mont(20f, tracking = 3f), maxLines = 1, overflow = TextOverflow.Ellipsis)
        BasicText("H ${r.high}°  L ${r.low}°" + if (r.place.isNotEmpty()) "  ·  ${r.place}" else "",
            style = HudTheme.mont(15f, tracking = 2f, color = HudTheme.inkDim), maxLines = 1, overflow = TextOverflow.Ellipsis,
            modifier = Modifier.padding(top = 4.dp))
        Spacer(Modifier.weight(1f))
        // One cell: the weather as it is now, and nothing of what is to come.
        val cells = LocalDesign.current?.first?.place?.let { it.spanX * it.spanY } ?: 1
        if (cells <= 1) {
            val wind = if (Home.fahrenheit) "MPH" else "KM/H"
            val details = listOfNotNull(r.feelsLike?.let { "FEELS" to "$it°" }, r.humidity?.let { "HUMIDITY" to "$it%" },
                r.wind?.let { "WIND" to "$it ${if (width < 460) "" else wind}".trim() })
            Row(Modifier.fillMaxWidth()) {
                for ((label, value) in details) Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    BasicText(label, style = HudTheme.mont(13f, tracking = 2f, color = HudTheme.inkDim), maxLines = 1)
                    BasicText(value, style = HudTheme.mont(26f), maxLines = 1)
                }
            }
            return@Column
        }
        // Tall enough: the next days too, as the full app's week.
        if (height >= 420) {
            Column(verticalArrangement = Arrangement.spacedBy(6.dp), modifier = Modifier.padding(bottom = 22.dp)) {
                for (d in r.days.drop(1).take(3)) Row(verticalAlignment = Alignment.CenterVertically) {
                    BasicText(d.label, style = HudTheme.mont(17f), modifier = Modifier.width(70.dp))
                    WeatherGlyph(d.code, true, 28f)
                    Spacer(Modifier.weight(1f))
                    BasicText("${d.low}°", style = HudTheme.mont(17f, color = HudTheme.inkDim), modifier = Modifier.padding(end = 14.dp))
                    BasicText("${d.high}°", style = HudTheme.mont(17f))
                }
            }
        }
        // The next hours, so the widget answers "will it rain on the way".
        Row(Modifier.fillMaxWidth()) {
            for (hour in r.hours.drop(1).take(if (width >= 560) 6 else 4)) {
                Column(Modifier.weight(1f), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    BasicText(hour.label, style = HudTheme.mont(14f, tracking = 1f, color = HudTheme.inkDim))
                    WeatherGlyph(hour.code, hour.day, 28f)
                    BasicText("${hour.temperature}°", style = HudTheme.mont(20f))
                }
            }
        }
    }
}

@Composable
private fun Divider() = Box(Modifier.width(1.dp).height(40.dp).background(Color.White.copy(alpha = 0.12f)))

@Composable
private fun WeatherApp() {
    val r = Weather.report
    if (r == null) {
        Column(Modifier.padding(52.dp), verticalArrangement = Arrangement.spacedBy(20.dp)) {
            Label("WEATHER")
            Waiting(40f)
        }
        return
    }
    val wind = if (Home.fahrenheit) "MPH" else "KM/H"
    Row(Modifier.fillMaxSize().padding(52.dp), horizontalArrangement = Arrangement.spacedBy(60.dp)) {
        Column(Modifier.width(900.dp).fillMaxHeight(), verticalArrangement = Arrangement.SpaceBetween) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Column {
                    if (r.place.isNotEmpty()) Label(r.place)
                    Row(verticalAlignment = Alignment.Top) {
                        BasicText("${r.temperature}", style = HudTheme.mont(200f, tracking = -8f), maxLines = 1)
                        BasicText("°", style = HudTheme.mont(120f))
                    }
                    BasicText(r.condition, style = HudTheme.mont(34f, tracking = 4f), maxLines = 1)
                    BasicText("H ${r.high}°   L ${r.low}°", style = HudTheme.mont(26f, tracking = 3f, color = HudTheme.inkDim))
                }
                Spacer(Modifier.weight(1f))
                WeatherGlyph(r.code, r.day, 190f)
            }
            Row(verticalAlignment = Alignment.CenterVertically) {
                val details = listOfNotNull(r.feelsLike?.let { "FEELS LIKE" to "$it°" }, r.humidity?.let { "HUMIDITY" to "$it%" },
                    r.wind?.let { "WIND" to "$it $wind" }, r.sunrise?.let { "SUNRISE" to it }, r.sunset?.let { "SUNSET" to it })
                details.forEachIndexed { i, (label, value) ->
                    if (i > 0) Divider()
                    Column(Modifier.weight(1f).padding(horizontal = 14.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                        BasicText(label, style = HudTheme.mont(15f, tracking = 2.5f, color = HudTheme.inkDim), maxLines = 1)
                        BasicText(value, style = HudTheme.mont(30f), maxLines = 1)
                    }
                }
            }
            r.air?.let { air ->
                Row(verticalAlignment = Alignment.CenterVertically) {
                    val items = listOfNotNull(
                        Triple("AIR", "${air.index}", air.label), Triple("UV", "%.0f".format(Locale.US, air.uv), air.uvLabel),
                        air.pm25?.let { Triple("PM2.5", "%.0f".format(Locale.US, it), "µG/M³") }, air.pollen?.let { Triple("POLLEN", null, it) })
                    items.forEachIndexed { i, (label, value, detail) ->
                        if (i > 0) Divider()
                        Column(Modifier.weight(1f).padding(horizontal = 14.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                            BasicText(label, style = HudTheme.mont(15f, tracking = 2.5f, color = HudTheme.inkDim))
                            Row(verticalAlignment = Alignment.Bottom, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                if (value != null) {
                                    BasicText(value, style = HudTheme.mont(30f))
                                    BasicText(detail, style = HudTheme.mont(16f, tracking = 2f, color = HudTheme.accent), maxLines = 1,
                                        modifier = Modifier.padding(bottom = 4.dp))
                                } else BasicText(detail, style = HudTheme.mont(22f), maxLines = 1)
                            }
                        }
                    }
                }
            }
            Column(verticalArrangement = Arrangement.spacedBy(14.dp)) {
                Label("NEXT HOURS")
                Row(Modifier.fillMaxWidth().clip(RoundedCornerShape(22.dp)).background(Color.White.copy(alpha = 0.05f)).padding(vertical = 16.dp, horizontal = 8.dp)) {
                    for (hour in r.hours.take(12)) {
                        Column(Modifier.weight(1f), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(6.dp)) {
                            BasicText(hour.label, style = HudTheme.mont(16f, tracking = 1f, color = HudTheme.inkDim), maxLines = 1)
                            WeatherGlyph(hour.code, hour.day, 34f)
                            BasicText("${hour.temperature}°", style = HudTheme.mont(24f))
                            BasicText(if (hour.rain >= 20) "${hour.rain}%" else " ", style = HudTheme.mont(14f, color = HudTheme.accent))
                        }
                    }
                }
            }
        }
        Column(Modifier.weight(1f).fillMaxHeight()) {
            Label("THIS WEEK")
            Spacer(Modifier.height(10.dp))
            val lowest = r.days.minOfOrNull { it.low } ?: 0
            val highest = r.days.maxOfOrNull { it.high } ?: 1
            r.days.take(7).forEachIndexed { i, d ->
                if (i > 0) Box(Modifier.fillMaxWidth().height(1.dp).background(Color.White.copy(alpha = 0.1f)))
                Row(Modifier.weight(1f).fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    BasicText(d.label, style = HudTheme.mont(26f), maxLines = 1, modifier = Modifier.width(140.dp))
                    WeatherGlyph(d.code, true, 40f)
                    BasicText(if (d.rain >= 20) "${d.rain}%" else "", style = HudTheme.mont(18f, color = HudTheme.accent),
                        modifier = Modifier.width(90.dp).padding(start = 20.dp))
                    BasicText("${d.low}°", style = HudTheme.mont(26f, color = HudTheme.inkDim), modifier = Modifier.width(64.dp))
                    TempBar(d.low, d.high, lowest, highest, Modifier.weight(1f).height(6.dp))
                    BasicText("${d.high}°", style = HudTheme.mont(26f), modifier = Modifier.padding(start = 24.dp))
                }
            }
        }
    }
}

/** A day's range on the week's: where its low and high sit between the coldest and warmest. */
@Composable
private fun TempBar(low: Int, high: Int, lowest: Int, highest: Int, modifier: Modifier) {
    val accent = HudTheme.accent
    Canvas(modifier.clip(RoundedCornerShape(50)).background(Color.White.copy(alpha = 0.1f))) {
        val span = max(highest - lowest, 1).toFloat()
        val a = (low - lowest) / span * size.width
        val b = (high - lowest) / span * size.width
        drawRoundRect(Brush.horizontalGradient(listOf(Color.White.copy(alpha = 0.55f), accent), startX = a, endX = b),
            Offset(a, 0f), Size(max(b - a, size.height), size.height), androidx.compose.ui.geometry.CornerRadius(size.height / 2))
    }
}

// ------------------------------------------------------------------ map

/** Where the full map's zoom buttons are, in its own pixels, for the cursor to press. */
object MapZoom {
    private const val SIDE = 76f
    private const val MARGIN = 28f

    fun plus(w: Float, h: Float) = Rect(Offset(w - MARGIN - SIDE, h / 2 - SIDE - 8), Size(SIDE, SIDE))
    fun minus(w: Float, h: Float) = Rect(Offset(w - MARGIN - SIDE, h / 2 + 8), Size(SIDE, SIDE))

    /** +1 or -1 for a press on a zoom button of a large map, or null. */
    fun hit(panel: PanelState, x: Float, y: Float, w: Float, h: Float): Int? {
        if (!isLarge(panel, w, h)) return null
        val p = Offset(x, y)
        return when { plus(w, h).contains(p) -> 1; minus(w, h).contains(p) -> -1; else -> null }
    }
}

@Composable
private fun MapView(w: Float, h: Float, large: Boolean) {
    val context = LocalContext.current
    DisposableEffect(Unit) {
        MapData.use(context)
        onDispose { MapData.release() }
    }
    LaunchedEffect(w, h) { MapData.size(w, h) }
    // Precise location may be allowed while the map is up: it is picked up within a few seconds.
    LaunchedEffect(Unit) { while (true) { delay(5_000); MapData.recheck() } }
    val text = rememberTextMeasurer()
    val here = MapData.here
    val ground = MapData.ground
    val mpp = MapData.metresPerPoint
    val accent = HudTheme.accent
    // Small, the type is scaled with the widget as the others are; large, it is at its size.
    val k = if (large) 1f else min(w / 400f, h / 330f).coerceIn(0.55f, 1.6f)
    val shape = RoundedCornerShape(10.dp)
    Box(Modifier.fillMaxSize().clip(shape).background(Color.Black)) {
        Canvas(Modifier.fillMaxSize()) {
            val c = Offset(size.width / 2, size.height / 2)
            // Read here, while drawing: turning the Flip redraws the map and lays nothing out.
            val facing = if (MapData.hasHeading) MapData.heading else 0f
            if (here != null && ground != null) rotate(-facing, c) {
                val ppm = 1f / mpp
                val east = (here.longitude - ground.lon) * 111_320.0 * cos(Math.toRadians(here.latitude))
                val north = (here.latitude - ground.lat) * 110_540.0
                val side = (ground.spanMetres * ppm).toFloat()
                val gx = c.x - (east * ppm).toFloat() - side / 2
                val gy = c.y + (north * ppm).toFloat() - side / 2
                drawImage(ground.image, IntOffset.Zero, IntSize(ground.image.width, ground.image.height),
                    IntOffset(gx.roundToInt(), gy.roundToInt()), IntSize(side.roundToInt(), side.roundToInt()))
            } else drawRect(Color.White.copy(alpha = 0.04f))
            if (here != null && ground != null) drawRect(Color.Black.copy(alpha = 0.3f))
            // The edge fades to black, so the map has no hard border on the glasses.
            drawRect(Brush.radialGradient(0.6f to Color.Transparent, 1f to Color.Black.copy(alpha = 0.75f),
                center = c, radius = max(size.width, size.height) * 0.75f))
            if (here != null) {
                // A coarse fix is a place somewhere in a circle: draw the circle.
                if (here.hasAccuracy() && here.accuracy / mpp > 24) {
                    drawCircle(accent.copy(alpha = 0.12f), here.accuracy / mpp, c)
                    drawCircle(accent.copy(alpha = 0.45f), here.accuracy / mpp, c, style = Stroke(2f))
                }
                // The way you face: up, since the map turns with the Flip.
                if (MapData.hasHeading) {
                    val cone = Path().apply { moveTo(c.x, c.y); lineTo(c.x - 30 * k, c.y - 66 * k); lineTo(c.x + 30 * k, c.y - 66 * k); close() }
                    drawPath(cone, Brush.verticalGradient(listOf(Color.White.copy(alpha = 0.42f), Color.Transparent),
                        startY = c.y, endY = c.y - 66 * k))
                }
                drawCircle(Color.White, 11f * k, c)
                drawCircle(accent, 17f * k, c, style = Stroke(3f * k))
            }
            // The scale and the north needle, bottom right.
            val (length, label) = MapData.scaleBar()
            val barY = size.height - 30 * k
            val n = Offset(size.width - 48 * k, size.height - 48 * k)
            val barX = n.x - 56 * k - length * k.coerceAtMost(1f)
            val bar = length * k.coerceAtMost(1f)
            val ink = Color.White.copy(alpha = 0.65f)
            drawLine(ink, Offset(barX, barY), Offset(barX + bar, barY), 3f)
            for (x in listOf(barX, barX + bar)) drawLine(ink, Offset(x, barY - 6), Offset(x, barY + 6), 3f)
            val measured = text.measure(label, HudTheme.mont(15f * k, color = HudTheme.inkDim))
            drawText(measured, topLeft = Offset(barX + bar / 2 - measured.size.width / 2, barY - 20 * k - measured.size.height / 2))
            drawCircle(Color.White.copy(alpha = 0.22f), 24f * k, n, style = Stroke(2f))
            // The needle points north on the turned map; under it, the way you face in a word.
            rotate(-facing, n) {
                drawPath(Path().apply { moveTo(n.x, n.y - 19 * k); lineTo(n.x - 7 * k, n.y + 3 * k); lineTo(n.x + 7 * k, n.y + 3 * k); close() },
                    Color.White.copy(alpha = 0.85f))
            }
            val nl = text.measure(if (MapData.hasHeading) MapData.compassWord() else "N", HudTheme.mont(12f * k, color = HudTheme.inkDim))
            drawText(nl, topLeft = Offset(n.x - nl.size.width / 2, n.y + 30 * k - nl.size.height / 2))
        }
        val status = when {
            here == null && context.checkSelfPermission(android.Manifest.permission.ACCESS_COARSE_LOCATION) !=
                android.content.pm.PackageManager.PERMISSION_GRANTED -> "NEEDS LOCATION"
            here == null -> "LOCATING"
            ground == null -> "LOADING THE MAP"
            else -> null
        }
        status?.let {
            BasicText(it, style = HudTheme.mont(18f * k, tracking = 3f * k, color = HudTheme.inkDim), modifier = Modifier.align(Alignment.Center).offset(y = (44 * k).dp))
        }
        val place = MapData.place.ifEmpty { if (here == null) "" else "HERE" }
        val speed = MapData.speed()
        val coarse = MapData.coarse && here != null
        if (large) {
            // As TheHud holds it up: the place on a card, top right, and the zoom on the right edge.
            Column(Modifier.align(Alignment.TopEnd).padding(28.dp).mapCard().padding(horizontal = 24.dp, vertical = 14.dp),
                horizontalAlignment = Alignment.End) {
                BasicText(place, style = HudTheme.mont(24f, tracking = 3f), maxLines = 1)
                if (speed.isNotEmpty()) BasicText(speed, style = HudTheme.mont(18f, tracking = 2f, color = HudTheme.inkDim))
                if (coarse) BasicText("PRECISE LOCATION IS OFF", style = HudTheme.mont(14f, tracking = 2f, color = HudTheme.accent))
            }
            ZoomButton(MapZoom.plus(w, h), Icons.Rounded.Add, w, h)
            ZoomButton(MapZoom.minus(w, h), Icons.Rounded.Remove, w, h)
        } else {
            Row(Modifier.fillMaxWidth()
                .background(Brush.verticalGradient(listOf(Color.Black.copy(alpha = 0.85f), Color.Transparent)))
                .padding(start = (22 * k).dp, end = (22 * k).dp, top = (16 * k).dp, bottom = (30 * k).dp),
                verticalAlignment = Alignment.CenterVertically) {
                BasicText(place, style = HudTheme.mont(17f * k, tracking = 2.5f * k), maxLines = 1, modifier = Modifier.weight(1f))
                BasicText(if (coarse) "APPROXIMATE" else speed, style = HudTheme.mont(16f * k, tracking = 2f * k,
                    color = if (coarse) HudTheme.accent else HudTheme.inkDim), maxLines = 1)
            }
        }
    }
}

/** Its own scope, so the cursor moving lights it without drawing the map again. */
@Composable
private fun ZoomButton(r: Rect, icon: ImageVector, w: Float, h: Float) {
    Box(Modifier.at(r).mapCard(hoverIn(r, w, h)), contentAlignment = Alignment.Center) { Icon(icon, 30f) }
}

/** The cursor over a rectangle of the map under it. */
private fun hoverIn(r: Rect, w: Float, h: Float): Boolean {
    val panel = dev.superair.Pointer.overPanel() ?: return false
    val b = dev.superair.Air.boundsOf(panel)
    if (b.width.toFloat() != w || b.height.toFloat() != h) return false
    return r.contains(Offset(dev.superair.Pointer.x - b.x, dev.superair.Pointer.y - b.y))
}

private fun Modifier.mapCard(highlighted: Boolean = false): Modifier {
    val shape = RoundedCornerShape(22.dp)
    return clip(shape).background(Color.Black.copy(alpha = if (highlighted) 0.9f else 0.8f))
        .border(if (highlighted) 2.dp else 1.dp, if (highlighted) HudTheme.accent.copy(alpha = 0.7f) else HudTheme.edge, shape)
}
