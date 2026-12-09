package dev.superair.widgets

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.wrapContentHeight
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicText
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Add
import androidx.compose.material.icons.rounded.DirectionsWalk
import androidx.compose.material.icons.rounded.Edit
import androidx.compose.material.icons.rounded.MusicNote
import androidx.compose.material.icons.rounded.Pause
import androidx.compose.material.icons.rounded.PlayArrow
import androidx.compose.material.icons.rounded.Remove
import androidx.compose.material.icons.rounded.Replay
import androidx.compose.material.icons.rounded.SkipNext
import androidx.compose.material.icons.rounded.SkipPrevious
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameMillis
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.BlurEffect
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.PathFillType
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.TileMode
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.rotate
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.TextMeasurer
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.drawText
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.superair.hud.HudTheme
import java.text.NumberFormat
import kotlin.math.abs
import kotlin.math.asin
import kotlin.math.atan
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin
import kotlin.math.sqrt
import kotlin.math.tan

// The newer widgets, ported from TheHud: Calendar, Music, Activity, Sky, Note and Captions. Small,
// each is laid out at its width and height in points (about 400 × 330 a cell); large, on the app
// canvas of 1792 × 952, as TheHud holds its apps up.

@Composable
internal fun SmallWidget(kind: Widgets.Kind, w: Float, h: Float) {
    when (kind) {
        Widgets.Kind.CALENDAR -> CalendarSmall(w, h)
        Widgets.Kind.MUSIC -> MusicSmall(w, h)
        Widgets.Kind.ACTIVITY -> ActivitySmall(w, h)
        Widgets.Kind.SKY -> SkySmall(w, h)
        Widgets.Kind.NOTE -> NoteSmall(w, h)
        Widgets.Kind.CAPTIONS -> CaptionsSmall(w, h)
        else -> Unit
    }
}

@Composable
internal fun LargeWidget(kind: Widgets.Kind) {
    when (kind) {
        Widgets.Kind.CALENDAR -> CalendarLarge()
        Widgets.Kind.MUSIC -> MusicLarge()
        Widgets.Kind.ACTIVITY -> ActivityLarge()
        Widgets.Kind.NOTE -> NoteLarge()
        Widgets.Kind.CAPTIONS -> CaptionsLarge()
        else -> Unit
    }
}

private fun mont(size: Float, weight: FontWeight = FontWeight.Black, tracking: Float = 0f, color: Color = HudTheme.ink): TextStyle =
    HudTheme.mont(size, weight, tracking, color)

@Composable
private fun Faint(text: String, size: Float = 24f, modifier: Modifier = Modifier) =
    BasicText(text, style = mont(size, FontWeight.SemiBold, color = HudTheme.inkFaint), modifier = modifier)

// ------------------------------------------------------------------ calendar

@Composable
private fun UsingAgenda() {
    val context = LocalContext.current
    DisposableEffect(Unit) {
        Agenda.use(context)
        onDispose { Agenda.release() }
    }
}

private val tints = listOf(Color(0xFF73B8FF), Color(0xFFF27373), Color(0xFF73D98C), Color(0xFFBF8CFF), Color.White.copy(alpha = 0.7f))
private fun tint(i: Int): Color = if (i % (tints.size + 1) == 0) HudTheme.accent else tints[(i % (tints.size + 1)) - 1]

@Composable
private fun CalendarSmall(w: Float, h: Float) {
    UsingAgenda()
    val a = Agenda.state
    Column(Modifier.fillMaxSize().padding(26.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Label("CALENDAR")
            Spacer(Modifier.weight(1f))
            BasicText(a.nextIn, style = mont(16f, tracking = 2f, color = HudTheme.accent), maxLines = 1)
        }
        val next = a.next
        when {
            !a.hasAccess -> Box(Modifier.weight(1f), contentAlignment = Alignment.CenterStart) { Faint("Allow Calendars on the cover") }
            next != null -> {
                Spacer(Modifier.weight(1f))
                BasicText(next.title, style = mont(if (w < 520) 34f else 40f), maxLines = 2, overflow = TextOverflow.Ellipsis)
                BasicText("${next.time} – ${next.endTime}" + if (next.location.isEmpty()) "" else "  ·  ${next.location.uppercase()}",
                    style = mont(18f, tracking = 2f, color = HudTheme.inkDim), maxLines = 1, overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.padding(top = 6.dp))
                Spacer(Modifier.weight(1f))
                for (e in a.later.take(if (h >= 420) 4 else 2)) EntryRow(e)
            }
            else -> {
                Spacer(Modifier.weight(1f))
                BasicText("Nothing else today", style = mont(30f, color = HudTheme.inkDim), maxLines = 1)
                BasicText(a.dayTitle, style = mont(16f, tracking = 2f, color = HudTheme.inkFaint), maxLines = 1, modifier = Modifier.padding(top = 8.dp))
                Spacer(Modifier.weight(1f))
            }
        }
    }
}

@Composable
private fun EntryRow(e: Agenda.Entry) {
    Row(Modifier.padding(top = 6.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        Box(Modifier.width(4.dp).height(26.dp).background(tint(e.tint), RoundedCornerShape(1.dp)))
        BasicText(e.title, style = mont(22f, FontWeight.SemiBold), maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
        BasicText(e.time, style = mont(22f, color = HudTheme.inkDim), maxLines = 1)
    }
}

/** Large: the day as a timeline on the left, the month on the right. */
@Composable
private fun CalendarLarge() {
    UsingAgenda()
    val a = Agenda.state
    Row(Modifier.fillMaxSize().padding(48.dp), horizontalArrangement = Arrangement.spacedBy(48.dp)) {
        Column(Modifier.width(600.dp).fillMaxHeight()) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Label("TODAY")
                Spacer(Modifier.weight(1f))
                BasicText(a.nextIn, style = mont(18f, tracking = 2f, color = HudTheme.accent))
            }
            BasicText(a.dayTitle, style = mont(34f), maxLines = 1, modifier = Modifier.padding(top = 8.dp))
            val allDay = a.today.filter { it.allDay }
            if (allDay.isNotEmpty()) Row(Modifier.padding(top = 14.dp), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                for (e in allDay.take(3)) BasicText(e.title, style = mont(18f, color = Color.Black), maxLines = 1,
                    modifier = Modifier.background(tint(e.tint), RoundedCornerShape(18.dp)).padding(horizontal = 14.dp, vertical = 6.dp))
            }
            if (a.hasAccess) Timeline(a, Modifier.padding(top = 20.dp).weight(1f).fillMaxWidth())
            else Box(Modifier.weight(1f).fillMaxWidth(), contentAlignment = Alignment.Center) { Faint("Allow Calendars on the cover", 28f) }
        }
        Month(a, Modifier.weight(1f).fillMaxHeight())
    }
}

/** The day: the hours down the side, events as blocks, and a line at now. */
@Composable
private fun Timeline(a: Agenda.State, modifier: Modifier) {
    val timed = a.today.filter { !it.allDay }
    val first = min(timed.minOfOrNull { it.startMinute } ?: a.nowMinute, a.nowMinute) / 60
    val last = (max(timed.maxOfOrNull { it.endMinute } ?: a.nowMinute, a.nowMinute) + 59) / 60
    val start = (min(first, 23) - 1).coerceAtLeast(0)
    var end = min(24, max(last + 1, start + 6))
    if (end - start > 14) end = start + 14
    val text = rememberTextMeasurer()
    val accent = HudTheme.accent
    Canvas(modifier) {
        val perMinute = size.height / ((end - start) * 60f)
        fun y(minute: Int) = (minute - start * 60) * perMinute
        val gutter = 80f
        for (hour in start..end) {
            val yy = y(hour * 60)
            val label = text.measure("%02d".format(hour % 24), mont(18f, color = HudTheme.inkFaint))
            drawText(label, topLeft = Offset(gutter - 14 - label.size.width, yy - label.size.height / 2))
            drawLine(Color.White.copy(alpha = 0.08f), Offset(gutter, yy), Offset(size.width, yy), 1f)
        }
        for (e in timed) {
            if (e.endMinute <= start * 60 || e.startMinute >= end * 60) continue
            val top = y(e.startMinute.coerceAtLeast(start * 60))
            val height = max(y(e.endMinute.coerceAtMost(end * 60)) - top, 30f)
            val past = e.endMinute <= a.nowMinute
            drawRoundRect(Color.White.copy(alpha = if (past) 0.04f else 0.09f), Offset(gutter, top), Size(size.width - gutter, height),
                androidx.compose.ui.geometry.CornerRadius(10f))
            drawRect(tint(e.tint), Offset(gutter, top), Size(6f, height))
            val title = text.measure(e.title, mont(if (height > 64) 24f else 18f, color = if (past) HudTheme.inkDim else HudTheme.ink),
                maxLines = 1, overflow = TextOverflow.Ellipsis, constraints = androidx.compose.ui.unit.Constraints(maxWidth = (size.width - gutter - 30).toInt()))
            drawText(title, topLeft = Offset(gutter + 18, top + 6))
            if (height > 64) {
                val sub = text.measure("${e.time} – ${e.endTime}" + if (e.location.isEmpty()) "" else "  ·  ${e.location}",
                    mont(16f, FontWeight.SemiBold, color = HudTheme.inkDim), maxLines = 1, overflow = TextOverflow.Ellipsis,
                    constraints = androidx.compose.ui.unit.Constraints(maxWidth = (size.width - gutter - 30).toInt()))
                drawText(sub, topLeft = Offset(gutter + 18, top + 8 + title.size.height))
            }
        }
        if (a.nowMinute in start * 60..end * 60) {
            val yy = y(a.nowMinute)
            drawCircle(accent, 7f, Offset(gutter, yy))
            drawLine(accent, Offset(gutter, yy), Offset(size.width, yy), 3f)
        }
    }
}

@Composable
private fun Month(a: Agenda.State, modifier: Modifier) {
    Column(modifier, verticalArrangement = Arrangement.spacedBy(14.dp)) {
        BasicText(a.monthTitle, style = mont(44f), maxLines = 1)
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            for (d in a.weekdays) BasicText(d, style = mont(16f, tracking = 3f, color = HudTheme.inkDim), modifier = Modifier.weight(1f))
        }
        val weeks = max(a.days.size / 7, 1)
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            for (week in 0 until weeks) Row(Modifier.weight(1f), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                for (col in 0 until 7) {
                    val day = a.days.getOrNull(week * 7 + col) ?: continue
                    DayCell(day, Modifier.weight(1f).fillMaxHeight())
                }
            }
        }
    }
}

@Composable
private fun DayCell(day: Agenda.Day, modifier: Modifier) {
    val shape = RoundedCornerShape(12.dp)
    Column(modifier.clip(shape).background(Color.White.copy(alpha = if (day.inMonth) 0.05f else 0.02f))
        .border(2.dp, if (day.isToday) HudTheme.accent.copy(alpha = 0.6f) else Color.Transparent, shape).padding(8.dp)) {
        Box(Modifier.size(40.dp, 34.dp).background(if (day.isToday) HudTheme.accent else Color.Transparent, RoundedCornerShape(17.dp)),
            contentAlignment = Alignment.Center) {
            BasicText("${day.number}", style = mont(22f, color = if (day.isToday) Color.Black else if (day.inMonth) HudTheme.ink else HudTheme.inkFaint))
        }
        for (t in day.titles) BasicText(t, style = mont(14f, FontWeight.SemiBold, color = if (day.inMonth) HudTheme.ink.copy(alpha = 0.85f) else HudTheme.inkFaint),
            maxLines = 1, overflow = TextOverflow.Ellipsis)
        if (day.more > 0) BasicText("+${day.more}", style = mont(13f, color = HudTheme.inkDim))
    }
}

// ------------------------------------------------------------------ music

/** Where Now Playing's three buttons are, for drawing and for clicks, in the design's points. */
object MusicLayout {
    fun buttons(w: Float, h: Float, large: Boolean): List<Pair<NowPlaying.Control, Rect>> {
        val bw = if (large) 150f else 76f
        val bh = if (large) 110f else 56f
        val gap = if (large) 28f else 12f
        val total = bw * 3 + gap * 2
        // Held up large the buttons sit under the title, beside the artwork; small, centred along the bottom.
        val x0 = if (large) 700f else (w - total) / 2
        val y = if (large) 640f else h - 26f - bh
        return NowPlaying.Control.entries.mapIndexed { i, c -> c to Rect(Offset(x0 + i * (bw + gap), y), Size(bw, bh)) }
    }
}

@Composable
private fun UsingMusic() {
    val context = LocalContext.current
    DisposableEffect(Unit) {
        NowPlaying.use(context)
        onDispose { NowPlaying.release() }
    }
}

/** The time, each frame while playing, so the progress line moves smoothly. */
@Composable
private fun rememberPlayingClock(playing: Boolean): Long {
    var now by remember { mutableLongStateOf(android.os.SystemClock.elapsedRealtime()) }
    LaunchedEffect(playing) {
        while (playing) {
            kotlinx.coroutines.delay(250)
            now = android.os.SystemClock.elapsedRealtime()
        }
    }
    return now
}

@Composable
private fun Artwork(track: NowPlaying.Track?, corner: Float, modifier: Modifier) {
    val shape = RoundedCornerShape(corner.dp)
    Box(modifier.clip(shape).background(Color.White.copy(alpha = 0.07f)), contentAlignment = Alignment.Center) {
        val art = track?.art
        if (art != null) Image(art, null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop)
        else Icon(Icons.Rounded.MusicNote, 44f, HudTheme.inkDim)
    }
}

@Composable
private fun MusicButton(control: NowPlaying.Control, r: Rect, playing: Boolean, large: Boolean) {
    val hovered = hoveredIn(r, LocalDesign.current)
    val shape = RoundedCornerShape((if (large) 30 else 16).dp)
    val main = control == NowPlaying.Control.PLAY_PAUSE
    Box(Modifier.at(r).clip(shape).background(if (main) HudTheme.accent else Color.White.copy(alpha = if (hovered) 0.2f else 0.08f))
        .border(2.dp, if (hovered) Color.White.copy(alpha = 0.7f) else Color.Transparent, shape), contentAlignment = Alignment.Center) {
        val icon = when (control) {
            NowPlaying.Control.PREVIOUS -> Icons.Rounded.SkipPrevious
            NowPlaying.Control.NEXT -> Icons.Rounded.SkipNext
            NowPlaying.Control.PLAY_PAUSE -> if (playing) Icons.Rounded.Pause else Icons.Rounded.PlayArrow
        }
        Icon(icon, if (large) 64f else 32f, if (main) Color.Black else HudTheme.ink)
    }
}

@Composable
private fun ProgressLine(progress: Float, modifier: Modifier) {
    Box(modifier.clip(RoundedCornerShape(50)).background(Color.White.copy(alpha = 0.14f))) {
        Box(Modifier.fillMaxHeight().fillMaxWidth(progress.coerceIn(0f, 1f)).background(HudTheme.ink, RoundedCornerShape(50)))
    }
}

@Composable
private fun MusicSmall(w: Float, h: Float) {
    UsingMusic()
    val t = NowPlaying.track
    val now = rememberPlayingClock(t?.playing == true)
    Box(Modifier.fillMaxSize()) {
        Row(Modifier.padding(26.dp), horizontalArrangement = Arrangement.spacedBy(18.dp)) {
            Artwork(t, 14f, Modifier.size(112.dp))
            Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Label(if (t?.playing == true) "NOW PLAYING" else "MUSIC", accent = t?.playing == true)
                BasicText(t?.title?.ifEmpty { null } ?: "Nothing playing", style = mont(24f), maxLines = 2, overflow = TextOverflow.Ellipsis)
                BasicText(when {
                    !NowPlaying.hasAccess -> "Allow SuperAir's notification access"
                    t == null -> "Play something on the phone"
                    else -> t.artist.ifEmpty { t.app }
                }, style = mont(18f, FontWeight.SemiBold, color = HudTheme.inkDim), maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
        }
        if (t != null && t.duration > 0) ProgressLine(t.progress(now), Modifier.offset(26.dp, (h - 26 - 56 - 22).dp).width((w - 52).dp).height(4.dp))
        for ((c, r) in MusicLayout.buttons(w, h, false)) MusicButton(c, r, t?.playing == true, false)
    }
}

@Composable
private fun MusicLarge() {
    UsingMusic()
    val t = NowPlaying.track
    val now = rememberPlayingClock(t?.playing == true)
    Box(Modifier.fillMaxSize()) {
        Artwork(t, 36f, Modifier.at(Rect(72f, 136f, 632f, 696f)))
        Column(Modifier.at(Rect(700f, 140f, 1720f, 500f)), verticalArrangement = Arrangement.spacedBy(14.dp, Alignment.Bottom)) {
            BasicText(if (t?.playing == true) "NOW PLAYING" else "MUSIC", style = mont(20f, tracking = 4f,
                color = if (t?.playing == true) HudTheme.accent else HudTheme.inkDim))
            BasicText(t?.title?.ifEmpty { null } ?: "Nothing playing", style = mont(68f), maxLines = 2, overflow = TextOverflow.Ellipsis)
            BasicText(when {
                !NowPlaying.hasAccess -> "Allow SuperAir's notification access"
                t == null -> "Play something on the phone"
                else -> t.artist.ifEmpty { t.app }
            }, style = mont(36f, FontWeight.SemiBold, color = HudTheme.ink.copy(alpha = 0.85f)), maxLines = 1, overflow = TextOverflow.Ellipsis)
            if (t != null && t.album.isNotEmpty()) BasicText(t.album, style = mont(26f, FontWeight.SemiBold, color = HudTheme.inkDim), maxLines = 1,
                overflow = TextOverflow.Ellipsis)
        }
        if (t != null && t.duration > 0) Column(Modifier.at(Rect(700f, 540f, 1720f, 600f)), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            ProgressLine(t.progress(now), Modifier.fillMaxWidth().height(8.dp))
            Row {
                BasicText(NowPlaying.time(t.elapsed(now)), style = mont(22f, color = HudTheme.inkDim))
                Spacer(Modifier.weight(1f))
                BasicText("−" + NowPlaying.time(t.duration - t.elapsed(now)), style = mont(22f, color = HudTheme.inkDim))
            }
        }
        for ((c, r) in MusicLayout.buttons(APP_W, APP_H, true)) MusicButton(c, r, t?.playing == true, true)
        if (t != null && t.app.isNotEmpty()) BasicText(t.app.uppercase(), style = mont(16f, tracking = 3f, color = HudTheme.inkFaint),
            modifier = Modifier.at(Rect(72f, 740f, 632f, 780f)))
    }
}

// ------------------------------------------------------------------ activity

@Composable
private fun UsingSteps() {
    val context = LocalContext.current
    LaunchedEffect(Unit) {
        Steps.start(context)
        while (true) { Steps.flush(); kotlinx.coroutines.delay(20_000) }
    }
}

@Composable
private fun Ring(fraction: Float, line: Float, modifier: Modifier) {
    val accent = HudTheme.accent
    Canvas(modifier) {
        val inset = line / 2
        val box = Size(size.width - line, size.height - line)
        drawArc(Color.White.copy(alpha = 0.1f), 0f, 360f, false, Offset(inset, inset), box, style = Stroke(line))
        drawArc(accent, -90f, 360f * fraction.coerceIn(0.001f, 1f), false, Offset(inset, inset), box, style = Stroke(line, cap = StrokeCap.Round))
    }
}

private fun count(n: Int): String = NumberFormat.getIntegerInstance().format(n)

@Composable
private fun NoSteps(size: Float) {
    Faint(if (!Steps.hasSensor) "This phone has no step counter" else "Allow Physical activity on the cover", size)
}

@Composable
private fun ActivitySmall(w: Float, h: Float) {
    UsingSteps()
    if (!Steps.hasAccess || !Steps.hasSensor) {
        Column(Modifier.fillMaxSize().padding(26.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) { Label("ACTIVITY"); NoSteps(22f) }
        return
    }
    val side = min(160f, min(h - 52f, w * 0.4f))
    Row(Modifier.fillMaxSize().padding(26.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(26.dp)) {
        Box(Modifier.size(side.dp), contentAlignment = Alignment.Center) {
            Ring(Steps.fraction, 18f, Modifier.fillMaxSize())
            Column(horizontalAlignment = Alignment.CenterHorizontally) {
                Icon(Icons.Rounded.DirectionsWalk, 34f)
                BasicText("${(Steps.fraction * 100).toInt()}%", style = mont(22f))
            }
        }
        Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Label("STEPS")
            BasicText(count(Steps.today), style = mont(48f, tracking = -1f), maxLines = 1)
            Row(verticalAlignment = Alignment.Bottom, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                BasicText("%.1f".format(Steps.distanceKm), style = mont(26f))
                BasicText("KM", style = mont(15f, tracking = 2f, color = HudTheme.inkDim), modifier = Modifier.padding(bottom = 4.dp))
            }
        }
    }
}

@Composable
private fun ActivityLarge() {
    UsingSteps()
    if (!Steps.hasAccess || !Steps.hasSensor) {
        Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) { NoSteps(34f) }
        return
    }
    Box(Modifier.fillMaxSize()) {
        Box(Modifier.at(Rect(Offset(90f, 156f), Size(640f, 640f))), contentAlignment = Alignment.Center) {
            Ring(Steps.fraction, 44f, Modifier.fillMaxSize())
            Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(6.dp)) {
                BasicText(count(Steps.today), style = mont(110f, tracking = -3f), maxLines = 1)
                BasicText("OF ${count(Steps.GOAL)} STEPS", style = mont(24f, tracking = 3f, color = HudTheme.inkDim))
            }
        }
        Row(Modifier.at(Rect(Offset(820f, 150f), Size(900f, 120f)))) {
            for ((label, value) in listOf("DISTANCE" to "%.1f KM".format(Steps.distanceKm), "GOAL" to "${(Steps.fraction * 100).toInt()}%",
                "LEFT" to count((Steps.GOAL - Steps.today).coerceAtLeast(0)))) {
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Label(label)
                    BasicText(value, style = mont(56f), maxLines = 1)
                }
            }
        }
        Column(Modifier.at(Rect(Offset(820f, 420f), Size(900f, 400f))), verticalArrangement = Arrangement.spacedBy(16.dp)) {
            Label("BY THE HOUR")
            val hourly = Steps.hourly
            val peak = max(hourly.maxOrNull() ?: 1, 1)
            val hourNow = java.util.Calendar.getInstance().get(java.util.Calendar.HOUR_OF_DAY)
            Row(Modifier.fillMaxWidth().height(270.dp), verticalAlignment = Alignment.Bottom, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                for (hour in 0 until 24) {
                    val steps = hourly[hour]
                    Box(Modifier.weight(1f).height(max(steps.toFloat() / peak * 260f, 6f).dp)
                        .background(if (hour == hourNow) HudTheme.accent else Color.White.copy(alpha = if (steps > 0) 0.55f else 0.1f), RoundedCornerShape(5.dp)))
                }
            }
            Row(Modifier.fillMaxWidth()) {
                for ((i, l) in listOf("0", "6", "12", "18", "24").withIndex()) {
                    BasicText(l, style = mont(18f, color = HudTheme.inkFaint))
                    if (i < 4) Spacer(Modifier.weight(1f))
                }
            }
        }
    }
}

// ------------------------------------------------------------------ sky

@Composable
private fun UsingSky(chart: Boolean) {
    val context = LocalContext.current
    DisposableEffect(chart) {
        SkyData.use(context, chart)
        if (chart) MapData.use(context)
        onDispose {
            SkyData.release(chart)
            if (chart) MapData.release()
        }
    }
}

/** The moon as it is lit: the bright part between its edge and the line where the light stops. */
@Composable
private fun MoonGlyph(angle: Double, modifier: Modifier) {
    Canvas(modifier) {
        val r = min(size.width, size.height) / 2
        val c = Offset(size.width / 2, size.height / 2)
        drawCircle(Color.White.copy(alpha = 0.14f), r, c)
        drawCircle(Color.White.copy(alpha = 0.35f), r, c, style = Stroke(1.5f))
        val a = Math.toRadians(angle % 360)
        val waxing = angle % 360 < 180
        val k = cos(a).toFloat()
        val lit = Path()
        val steps = 40
        for (i in 0..steps) {
            val t = -Math.PI / 2 + Math.PI * i / steps
            val x = r * cos(t).toFloat(); val y = r * sin(t).toFloat()
            if (i == 0) lit.moveTo(c.x + (if (waxing) x else -x), c.y + y) else lit.lineTo(c.x + (if (waxing) x else -x), c.y + y)
        }
        for (i in steps downTo 0) {
            val t = -Math.PI / 2 + Math.PI * i / steps
            val x = k * r * cos(t).toFloat(); val y = r * sin(t).toFloat()
            lit.lineTo(c.x + (if (waxing) x else -x), c.y + y)
        }
        lit.close()
        drawPath(lit, Color.White.copy(alpha = 0.92f))
    }
}

/** The sun's path from sunrise to sunset as an arc over the horizon, with the sun on it. */
@Composable
private fun DayArc(progress: Float?, sunAltitude: Double, modifier: Modifier) {
    val accent = HudTheme.accent
    Canvas(modifier) {
        val horizon = size.height - 8
        val left = Offset(8f, horizon); val right = Offset(size.width - 8, horizon)
        val peak = Offset(size.width / 2, horizon - (size.height - 20) * 2)
        fun point(t: Float): Offset {
            val a = (1 - t) * (1 - t); val b = 2 * (1 - t) * t; val c = t * t
            return Offset(a * left.x + b * peak.x + c * right.x, a * left.y + b * peak.y + c * right.y)
        }
        val arc = Path().apply { moveTo(left.x, left.y); quadraticTo(peak.x, peak.y, right.x, right.y) }
        drawPath(arc, Color.White.copy(alpha = 0.25f), style = Stroke(2f, pathEffect = PathEffect.dashPathEffect(floatArrayOf(4f, 6f))))
        drawLine(Color.White.copy(alpha = 0.35f), Offset(0f, horizon), Offset(size.width, horizon), 1.5f)
        if (progress != null) {
            val done = Path().apply { moveTo(left.x, left.y); for (s in 1..40) point(progress * s / 40).let { lineTo(it.x, it.y) } }
            drawPath(done, accent.copy(alpha = 0.8f), style = Stroke(3f))
            drawCircle(accent, 13f, point(progress))
        } else {
            // Night: the sun is under the horizon, and as deep as it is.
            val depth = (min(max(-sunAltitude, 0.0), 18.0) / 18).toFloat()
            drawCircle(accent.copy(alpha = 0.5f), 9f, Offset(size.width / 2, horizon + 4 + depth * 6), style = Stroke(2f))
        }
    }
}

@Composable
private fun SkySmall(w: Float, h: Float) {
    UsingSky(false)
    val sky = SkyData.sky
    Column(Modifier.fillMaxSize().padding(26.dp)) {
        Row(verticalAlignment = Alignment.Top) {
            Label(if (sky?.dayProgress == null) "TONIGHT" else "TODAY")
            Spacer(Modifier.weight(1f))
            Column(horizontalAlignment = Alignment.End, verticalArrangement = Arrangement.spacedBy(4.dp)) {
                MoonGlyph(sky?.moonAngle ?: 90.0, Modifier.size(40.dp))
                BasicText("${sky?.moonIllumination ?: 0}%", style = mont(16f, color = HudTheme.inkDim))
            }
        }
        DayArc(sky?.dayProgress, sky?.sunAltitude ?: -10.0, Modifier.fillMaxWidth().height(104.dp).offset(y = (-24).dp))
        Row(Modifier.fillMaxWidth().offset(y = (-14).dp), horizontalArrangement = Arrangement.SpaceBetween) {
            SunTime("↑", sky?.sunrise)
            SunTime("◐", sky?.goldenHour, accent = true)
            SunTime("↓", sky?.sunset)
        }
        Spacer(Modifier.weight(1f))
        BasicText(if (sky != null) sky.moonPhase else if (SkyData.hasLocation) "" else "WAITING FOR A LOCATION",
            style = mont(16f, tracking = 2.5f, color = HudTheme.inkDim), maxLines = 1)
    }
}

@Composable
private fun SunTime(mark: String, time: String?, accent: Boolean = false) {
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
        BasicText(mark, style = mont(15f, color = if (accent) HudTheme.accent else HudTheme.inkDim))
        BasicText(time ?: "--", style = mont(20f), maxLines = 1)
    }
}

/**
 * The sky as it is seen: the horizon low across the panel in the direction the Flip faces, the sky
 * above it, in a stereographic projection, which keeps the constellations' shapes even at the edges.
 * Pointing the Flip up looks up.
 */
private class Projection(val facing: Double, fov: Double, pitch: Double, val width: Float, val height: Float) {
    val scale: Double = width / 2.0 / (2 * tan(fov * Math.PI / 720))
    /** Straight ahead, the horizon sits a sixth of the way up: most of the panel is sky. */
    val centreAlt: Double = run {
        val base = 2 * atan(height * 0.34 / (2 * scale)) * 180 / Math.PI
        min(max(base, pitch), 89.0)
    }

    fun project(az: Double, alt: Double): Offset? {
        val d = (az - facing) * Math.PI / 180; val f = alt * Math.PI / 180; val f0 = centreAlt * Math.PI / 180
        val cosc = sin(f0) * sin(f) + cos(f0) * cos(f) * cos(d)
        if (cosc <= -0.6) return null
        val k = 2 / (1 + cosc)
        val x = k * cos(f) * sin(d)
        val y = k * (cos(f0) * sin(f) - sin(f0) * cos(f) * cos(d))
        return Offset((width / 2 + scale * x).toFloat(), (height / 2 - scale * y).toFloat())
    }

    fun visible(p: Offset, margin: Float = 40f) = p.x > -margin && p.x < width + margin && p.y > -margin && p.y < height + margin

    /** The horizon, which this projection draws as a circle, and whether the ground is inside it. */
    fun horizon(): Triple<Offset, Float, Boolean>? {
        val a = project(facing - 90, 0.0) ?: return null
        val b = project(facing, 0.0) ?: return null
        val c = project(facing + 90, 0.0) ?: return null
        val d = 2 * (a.x * (b.y - c.y) + b.x * (c.y - a.y) + c.x * (a.y - b.y))
        if (abs(d) < 1e-6) return null
        val a2 = a.x * a.x + a.y * a.y; val b2 = b.x * b.x + b.y * b.y; val c2 = c.x * c.x + c.y * c.y
        val centre = Offset((a2 * (b.y - c.y) + b2 * (c.y - a.y) + c2 * (a.y - b.y)) / d, (a2 * (c.x - b.x) + b2 * (a.x - c.x) + c2 * (b.x - a.x)) / d)
        val radius = hypot(a.x - centre.x, a.y - centre.y)
        val below = project(facing, -20.0) ?: return null
        return Triple(centre, radius, hypot(below.x - centre.x, below.y - centre.y) < radius)
    }
}

private fun starColour(bv: Float): Color {
    val t = ((bv + 0.3f) / 2f).coerceIn(0f, 1f)
    return Color(0.78f + 0.22f * t, 0.86f - 0.06f * t, 1f - 0.4f * t)
}

private fun planetColour(name: String) = when (name) {
    "MARS" -> Color(1f, 0.55f, 0.42f)
    "JUPITER" -> Color(1f, 0.88f, 0.7f)
    "SATURN" -> Color(0.95f, 0.8f, 0.5f)
    "VENUS" -> Color(1f, 1f, 0.9f)
    else -> Color(0.85f, 0.85f, 0.85f)
}

@Composable
internal fun SkyChart(w: Float, h: Float) {
    UsingSky(true)
    val sky = SkyData.sky
    val text = rememberTextMeasurer()
    val accent = HudTheme.accent
    val fov = 110.0
    Box(Modifier.fillMaxSize().background(Color.Black).clipToBounds()) {
        if (sky != null && sky.stars.isNotEmpty()) {
            // The galaxy as soft light, blurred on a layer of its own.
            Canvas(Modifier.fillMaxSize().graphicsLayer { renderEffect = BlurEffect(18f, 18f, TileMode.Decal) }) {
                val pr = Projection(if (MapData.hasHeading) MapData.heading.toDouble() else 180.0, fov, MapData.pitch.toDouble(), size.width, size.height)
                val light = if (sky.sunAltitude < -6) 1f else if (sky.sunAltitude < 0) 0.6f else 0.35f
                val r = (pr.scale * 1.25 * Math.PI / 180).toFloat()
                val strength = floatArrayOf(0.07f, 0.1f, 0.13f, 0.17f, 0.22f)
                for (band in sky.milkyWay) {
                    val colour = Color(0.8f, 0.86f, 1f, strength[(band.level - 1).coerceIn(0, 4)] * light)
                    for (i in band.points.indices step 2) {
                        val p = pr.project(band.points[i].toDouble(), band.points[i + 1].toDouble()) ?: continue
                        if (pr.visible(p, r * 2)) drawCircle(colour, r, p)
                    }
                }
            }
        }
        Canvas(Modifier.fillMaxSize()) {
            // Read while drawing: turning the Flip redraws the sky and lays nothing out.
            val facing = if (MapData.hasHeading) MapData.heading.toDouble() else 180.0
            val pr = Projection(facing, fov, MapData.pitch.toDouble(), size.width, size.height)
            if (sky != null) drawSky(sky, pr, text, accent)
            ground(pr, text, accent)
        }
        // The way you face, and the sun and moon, top left over a shade.
        Box(Modifier.size(1100.dp, 700.dp).background(Brush.radialGradient(listOf(Color.Black.copy(alpha = 0.85f), Color.Transparent),
            center = Offset.Zero, radius = 640f)))
        Column(Modifier.padding(start = 72.dp, top = 52.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Row(verticalAlignment = Alignment.Bottom, horizontalArrangement = Arrangement.spacedBy(14.dp)) {
                Heading()
            }
            if (sky != null) Row(horizontalArrangement = Arrangement.spacedBy(26.dp), verticalAlignment = Alignment.CenterVertically) {
                val sunText = if (sky.sunset != null && sky.sunAltitude > -1) "SETS ${sky.sunset}" else sky.sunrise?.let { "RISES $it" }
                if (sunText != null) BasicText(sunText, style = mont(17f, tracking = 2.5f, color = HudTheme.inkDim))
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    MoonGlyph(sky.moonAngle, Modifier.size(22.dp))
                    BasicText("${sky.moonPhase} · ${sky.moonIllumination}%", style = mont(17f, tracking = 2.5f, color = HudTheme.inkDim))
                }
            } else BasicText(if (SkyData.hasLocation) "READING THE SKY" else "WAITING FOR A LOCATION", style = mont(17f, tracking = 2.5f, color = HudTheme.inkDim))
            if (!MapData.hasHeading) BasicText("NO COMPASS YET · FACING SOUTH", style = mont(14f, tracking = 2.5f, color = HudTheme.accent))
        }
    }
}

/** Its own scope, so the heading changing redraws only these words. */
@Composable
private fun Heading() {
    val facing = if (MapData.hasHeading) MapData.heading.toDouble() else 180.0
    val f = ((facing % 360) + 360) % 360
    BasicText(SkyData.compass(f), style = mont(64f))
    BasicText("${f.toInt()}°", style = mont(30f, color = HudTheme.inkDim), modifier = Modifier.padding(bottom = 8.dp))
}

private fun DrawScope.drawSky(sky: SkyData.Sky, pr: Projection, text: TextMeasurer, accent: Color) {
    val light = if (sky.sunAltitude < -6) 1f else if (sky.sunAltitude < 0) 0.6f else 0.35f
    // The figures.
    for (line in sky.lines) {
        val path = Path()
        var last: Offset? = null
        for (i in line.indices step 2) {
            val p = pr.project(line[i].toDouble(), line[i + 1].toDouble())
            if (p == null) { last = null; continue }
            if (last != null && hypot(p.x - last.x, p.y - last.y) < 400) path.lineTo(p.x, p.y) else path.moveTo(p.x, p.y)
            last = p
        }
        drawPath(path, Color.White.copy(alpha = 0.2f * light), style = Stroke(1.2f))
    }
    // The stars.
    val s = sky.stars
    for (i in s.indices step 4) {
        val p = pr.project(s[i].toDouble(), s[i + 1].toDouble()) ?: continue
        if (!pr.visible(p, 10f)) continue
        val mag = s[i + 2]
        val r = (4.6f - 0.8f * mag).coerceIn(0.8f, 6.5f)
        val colour = starColour(s[i + 3])
        if (mag < 1.8f) drawCircle(Brush.radialGradient(listOf(colour.copy(alpha = 0.28f * light), Color.Transparent), p, r * 4.5f), r * 4.5f, p)
        drawCircle(colour.copy(alpha = min(1f, 0.45f + light * 0.55f)), r, p)
    }
    // The names.
    for (l in sky.constellations) {
        val p = pr.project(l.az.toDouble(), l.alt.toDouble()) ?: continue
        if (!pr.visible(p)) continue
        val m = text.measure(l.name, mont(13f, tracking = 3.5f, color = Color.White.copy(alpha = 0.3f * light)))
        drawText(m, topLeft = Offset(p.x - m.size.width / 2, p.y - m.size.height / 2))
    }
    for (l in sky.starNames) {
        val p = pr.project(l.az.toDouble(), l.alt.toDouble()) ?: continue
        if (!pr.visible(p)) continue
        val m = text.measure(l.name, mont(15f, FontWeight.SemiBold, color = Color.White.copy(alpha = 0.62f * light)))
        drawText(m, topLeft = Offset(p.x + 12, p.y - 12 - m.size.height / 2))
    }
    // The sun, the moon and the planets.
    for (b in sky.bodies) {
        val p = pr.project(b.az, b.alt) ?: continue
        if (!pr.visible(p, 80f)) continue
        val (colour, r) = when (b.kind) {
            SkyData.Kind.SUN -> accent to 20f
            SkyData.Kind.MOON -> Color.White to 20f
            SkyData.Kind.PLANET -> planetColour(b.name) to (5f - 0.7f * b.mag.toFloat()).coerceIn(4f, 8f)
        }
        val glow = if (b.kind == SkyData.Kind.SUN) 90f else r * 4f
        drawCircle(Brush.radialGradient(listOf(colour.copy(alpha = if (b.kind == SkyData.Kind.MOON) 0.16f else 0.35f), Color.Transparent), p, glow), glow, p)
        drawCircle(colour, r, p)
        if (b.name == "SATURN") drawOval(colour.copy(alpha = 0.8f), Offset(p.x - r * 2.1f, p.y - r * 0.7f), Size(r * 4.2f, r * 1.4f), style = Stroke(1.4f))
        val m = text.measure(b.name, mont(16f, tracking = 3f, color = colour))
        drawText(m, topLeft = Offset(p.x + r + 10, p.y - m.size.height / 2))
    }
}

/** Below the horizon is the ground: black (clear, on the glasses), a line, and the compass along it. */
private fun DrawScope.ground(pr: Projection, text: TextMeasurer, accent: Color) {
    val (c, r, inside) = pr.horizon() ?: return
    val circle = Path().apply { addOval(Rect(c, r)) }
    if (inside) {
        drawPath(circle, Color.Black)
    } else {
        val earth = Path().apply {
            fillType = PathFillType.EvenOdd
            addRect(Rect(-2000f, -2000f, size.width + 2000f, size.height + 2000f))
            addOval(Rect(c, r))
        }
        drawPath(earth, Color.Black)
    }
    drawCircle(Color.White.copy(alpha = 0.4f), r, c, style = Stroke(1.6f))
    for (az in 0 until 360 step 5) {
        val p = pr.project(az.toDouble(), 0.0) ?: continue
        if (!pr.visible(p)) continue
        val major = az % 45 == 0; val mid = az % 15 == 0
        var ox = p.x - c.x; var oy = p.y - c.y
        val len = max(hypot(ox, oy), 0.001f); ox /= len; oy /= len
        if (inside) { ox = -ox; oy = -oy }
        val reach = if (major) 18f else if (mid) 11f else 6f
        drawLine(Color.White.copy(alpha = if (major) 0.7f else 0.35f), p, Offset(p.x + ox * reach, p.y + oy * reach), if (major) 2f else 1.2f)
        if (major) {
            val name = SkyData.compass(az.toDouble())
            val m = text.measure(name, mont(if (name.length == 1) 30f else 20f, color = if (name == "N") accent else Color.White.copy(alpha = 0.8f)))
            drawText(m, topLeft = Offset(p.x + ox * 42 - m.size.width / 2, p.y + oy * 42 - m.size.height / 2))
        } else if (mid) {
            val m = text.measure("$az", mont(12f, color = Color.White.copy(alpha = 0.35f)))
            drawText(m, topLeft = Offset(p.x + ox * 26 - m.size.width / 2, p.y + oy * 26 - m.size.height / 2))
        }
    }
}

// ------------------------------------------------------------------ note

/** The teleprompter's buttons along the bottom, in the app's points. */
object NoteLayout {
    enum class Button { WRITE, RESTART, SLOWER, PLAY, FASTER }

    fun buttons(): List<Pair<Button, Rect>> {
        val y = APP_H - 56f - 84f
        val out = ArrayList<Pair<Button, Rect>>()
        out += Button.WRITE to Rect(Offset(72f, y), Size(230f, 84f))
        var x = APP_W - 72f
        for ((b, width) in listOf(Button.FASTER to 110f, Button.PLAY to 170f, Button.SLOWER to 110f, Button.RESTART to 110f)) {
            x -= width
            out += b to Rect(Offset(x, y), Size(width, 84f))
            x -= 16f
        }
        return out
    }
}

@Composable
private fun UsingNote() {
    val context = LocalContext.current
    LaunchedEffect(Unit) { NoteData.init(context) }
}

@Composable
private fun NoteText(size: Float, lines: Int?) {
    val text = NoteData.text
    if (text.isEmpty() && !NoteData.writing) { Faint("Click, then type on the cover", size); return }
    // The end of it, where the writing is: the start gives way when it runs long.
    val shown = if (lines == null) text else text.lines().takeLast(lines).joinToString("\n")
    val caret = if (NoteData.writing) "|" else ""
    BasicText(androidx.compose.ui.text.buildAnnotatedString {
        append(shown)
        pushStyle(androidx.compose.ui.text.SpanStyle(color = HudTheme.accent)); append(caret); pop()
    }, style = mont(size, FontWeight.SemiBold).copy(lineHeight = androidx.compose.ui.unit.TextUnit(size * 1.25f, androidx.compose.ui.unit.TextUnitType.Sp)))
}

@Composable
private fun NoteSmall(w: Float, h: Float) {
    UsingNote()
    Column(Modifier.fillMaxSize().padding(26.dp).clipToBounds(), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        Label(if (NoteData.writing) "WRITING" else "NOTE", accent = NoteData.writing)
        Box(Modifier.weight(1f).clipToBounds(), contentAlignment = Alignment.BottomStart) {
            NoteText(24f, ((h - 100) / 32).toInt().coerceAtLeast(2))
        }
    }
}

@Composable
private fun NoteLarge() {
    UsingNote()
    var now by remember { mutableLongStateOf(android.os.SystemClock.uptimeMillis()) }
    LaunchedEffect(NoteData.running) {
        while (NoteData.running) withFrameMillis { now = android.os.SystemClock.uptimeMillis() }
    }
    Box(Modifier.fillMaxSize()) {
        Box(Modifier.at(Rect(72f, 56f, 900f, 90f))) {
            Label(if (NoteData.writing) "WRITING" else if (NoteData.running) "PROMPTER" else "NOTE", accent = NoteData.writing || NoteData.running)
        }
        // The text, scrolled: a line across the middle third marks where to read.
        Box(Modifier.at(Rect(116f, 110f, APP_W - 116f, APP_H - 170f)).clipToBounds()) {
            Box(Modifier.fillMaxWidth().wrapContentHeight(Alignment.Top, unbounded = true).offset(y = (-NoteData.offset(now)).dp)) {
                NoteText(64f, null)
            }
        }
        Box(Modifier.at(Rect(72f, 340f, 92f, 344f)).background(HudTheme.accent.copy(alpha = 0.6f)))
        for ((b, r) in NoteLayout.buttons()) NoteButton(b, r)
    }
}

@Composable
private fun NoteButton(b: NoteLayout.Button, r: Rect) {
    val hovered = hoveredIn(r, LocalDesign.current)
    val lit = (b == NoteLayout.Button.WRITE && NoteData.writing) || (b == NoteLayout.Button.PLAY && NoteData.running)
    val shape = RoundedCornerShape(26.dp)
    Row(Modifier.at(r).clip(shape).background(if (lit) HudTheme.accent else Color.White.copy(alpha = if (hovered) 0.2f else 0.08f))
        .border(2.dp, if (hovered) Color.White.copy(alpha = 0.7f) else Color.Transparent, shape),
        horizontalArrangement = Arrangement.spacedBy(10.dp, Alignment.CenterHorizontally), verticalAlignment = Alignment.CenterVertically) {
        val ink = if (lit) Color.Black else HudTheme.ink
        when (b) {
            NoteLayout.Button.WRITE -> { Icon(Icons.Rounded.Edit, 30f, ink); BasicText(if (NoteData.writing) "DONE" else "WRITE", style = mont(20f, tracking = 2f, color = ink)) }
            NoteLayout.Button.RESTART -> Icon(Icons.Rounded.Replay, 38f, ink)
            NoteLayout.Button.SLOWER -> Icon(Icons.Rounded.Remove, 38f, ink)
            NoteLayout.Button.PLAY -> Icon(if (NoteData.running) Icons.Rounded.Pause else Icons.Rounded.PlayArrow, 48f, ink)
            NoteLayout.Button.FASTER -> Icon(Icons.Rounded.Add, 38f, ink)
        }
    }
}

// ------------------------------------------------------------------ captions

@Composable
private fun UsingCaptions() {
    val context = LocalContext.current
    LaunchedEffect(Unit) { Captions.init(context) }
}

@Composable
private fun CaptionLines(size: Float, count: Int, modifier: Modifier) {
    val partial = Captions.partial
    val lines = Captions.lines.takeLast(if (partial.isEmpty()) count else count - 1)
    Column(modifier, verticalArrangement = Arrangement.spacedBy((size * 0.3f).dp, Alignment.Bottom)) {
        for ((i, line) in lines.withIndex()) {
            val age = lines.size - i
            BasicText(line, style = mont(size, FontWeight.SemiBold, color = Color.White.copy(alpha = max(0.95f - age * 0.15f, 0.35f))),
                maxLines = 2, overflow = TextOverflow.Ellipsis)
        }
        if (partial.isNotEmpty()) BasicText(partial, style = mont(size, FontWeight.SemiBold, color = HudTheme.accent), maxLines = 2, overflow = TextOverflow.Ellipsis)
    }
}

@Composable
private fun CaptionsHeader(size: Float) {
    rememberNow(1000) // ticks the elapsed time
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(14.dp)) {
        Label("CAPTIONS")
        Spacer(Modifier.weight(1f))
        if (Captions.listening) BasicText(Captions.elapsed(), style = mont(size + 2, color = HudTheme.inkDim))
        BasicText(if (Captions.listening) Captions.status else "${Captions.status} · CLICK TO START", style = mont(size, tracking = 2f,
            color = if (Captions.listening) HudTheme.accent else HudTheme.inkFaint), maxLines = 1, overflow = TextOverflow.Ellipsis)
    }
}

@Composable
private fun CaptionsSmall(w: Float, h: Float) {
    UsingCaptions()
    Column(Modifier.fillMaxSize().padding(26.dp)) {
        CaptionsHeader(13f)
        Spacer(Modifier.height(8.dp))
        if (Captions.listening || Captions.lines.isNotEmpty()) CaptionLines(23f, ((h - 90) / 36).toInt().coerceIn(2, 8), Modifier.weight(1f).fillMaxWidth())
        else Box(Modifier.weight(1f), contentAlignment = Alignment.CenterStart) { Faint("Click to start listening") }
    }
}

@Composable
private fun CaptionsLarge() {
    UsingCaptions()
    Box(Modifier.fillMaxSize()) {
        Box(Modifier.at(Rect(72f, 52f, APP_W - 72f, 92f))) { CaptionsHeader(20f) }
        CaptionLines(54f, 7, Modifier.at(Rect(120f, 120f, APP_W - 120f, APP_H - 72f)))
    }
}
