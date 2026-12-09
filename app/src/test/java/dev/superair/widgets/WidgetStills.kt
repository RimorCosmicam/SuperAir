package dev.superair.widgets

import android.location.Location
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.unit.dp
import com.github.takahirom.roborazzi.captureRoboImage
import dev.superair.AppEntry
import dev.superair.Grid
import dev.superair.PanelState
import dev.superair.Place
import dev.superair.glasses.Weather
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/**
 * The widgets as the glasses draw them, in their cells on the 6 x 3 grid and fullscreen, to PNG
 * in out/. Weather and the map are from a stand-in reading over Lisbon, not the phone's.
 */
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(sdk = [34], qualifiers = "w1920dp-h1080dp-land-mdpi")
class WidgetStills {
    @get:Rule val compose = createComposeRule()

    private val grid = Grid(1920, 1080)

    private fun panel(kind: Widgets.Kind, place: Place, full: Boolean = false) =
        PanelState(AppEntry(kind.title, kind.pkg, kind.id), place).also { it.full = full }

    @Composable
    private fun At(panel: PanelState) {
        val b = if (panel.full) dev.superair.Rect(0, 0, 1920, 1080) else grid.bounds(panel.place)
        Box(Modifier.offset(b.x.dp, b.y.dp).size(b.width.dp, b.height.dp)) { WidgetPanel(panel, b.width, b.height) }
    }

    private fun shot(name: String, vararg panels: PanelState, mapSide: Int = 600) {
        stage(mapSide)
        compose.setContent {
            Box(Modifier.size(1920.dp, 1080.dp).background(Color.Black)) { for (p in panels) At(p) }
        }
        compose.mainClock.advanceTimeBy(100)
        compose.onRoot().captureRoboImage("../out/widgets/$name.png")
    }

    private fun stageMore() {
        Widgets.still = true
        val e = { t: String, a: String, b: String, s: Int, en: Int, loc: String, tint: Int, all: Boolean ->
            Agenda.Entry(t, if (all) "ALL DAY" else a, b, s, en, all, loc, tint) }
        val today = listOf(
            e("Ana's birthday", "", "", 0, 1440, "", 2, true),
            e("Stand-up", "09:00", "09:15", 540, 555, "", 0, false),
            e("Design review", "10:30", "11:30", 630, 690, "Room 4", 1, false),
            e("Lunch with Rui", "13:00", "14:00", 780, 840, "Time Out Market", 3, false),
            e("Ship the widgets", "16:00", "17:30", 960, 1050, "", 0, false),
            e("Flight to Porto", "18:40", "19:40", 1120, 1180, "Gate B32", 4, false),
        )
        val sample = mapOf(3 to listOf("Dentist"), 7 to listOf("Market"), 10 to listOf("Review", "Gym"),
            9 to listOf("Design review", "Lunch with Rui", "Ship the widgets", "Porto"), 18 to listOf("Porto"), 19 to listOf("Porto"),
            21 to listOf("Dinner"), 24 to listOf("Christmas Eve"), 25 to listOf("Christmas"), 31 to listOf("New Year's Eve"))
        Agenda.state = Agenda.State(
            hasAccess = true, dayTitle = "WEDNESDAY  ·  9 DECEMBER", today = today, nowMinute = 9 * 60 + 41,
            next = today[2], nextIn = "IN 49 MIN", later = today.subList(3, 6), monthTitle = "DECEMBER 2026",
            weekdays = listOf("MON", "TUE", "WED", "THU", "FRI", "SAT", "SUN"),
            days = (0 until 35).map { cell ->
                val n = cell - 1
                if (n < 1) Agenda.Day(30 + cell, false, false, emptyList(), 0)
                else if (n > 31) Agenda.Day(n - 31, false, false, emptyList(), 0)
                else { val t = sample[n].orEmpty(); Agenda.Day(n, true, n == 9, t.take(3), (t.size - 3).coerceAtLeast(0)) }
            })

        val art = android.graphics.Bitmap.createBitmap(400, 400, android.graphics.Bitmap.Config.ARGB_8888).also {
            val c = android.graphics.Canvas(it)
            c.drawPaint(android.graphics.Paint().apply {
                shader = android.graphics.LinearGradient(0f, 0f, 400f, 400f, 0xFF3A1C71.toInt(), 0xFFD76D77.toInt(), android.graphics.Shader.TileMode.CLAMP) })
            c.drawCircle(200f, 200f, 90f, android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply { color = 0xFFFFAF7B.toInt() })
        }
        NowPlaying.hasAccess = true
        NowPlaying.track = NowPlaying.Track("Midnight City", "M83", "Hurry Up, We're Dreaming", "Spotify", 243_000, 98_000,
            android.os.SystemClock.elapsedRealtime(), 1f, false, art.asImageBitmap())

        Steps.hasAccess = true
        Steps.hasSensor = true
        Steps.today = 7342
        Steps.hourly = intArrayOf(0, 0, 0, 0, 0, 0, 0, 340, 1210, 420, 180, 260, 980, 1430, 300, 410, 520, 1292, 0, 0, 0, 0, 0, 0)

        java.util.TimeZone.setDefault(java.util.TimeZone.getTimeZone("Europe/Lisbon"))
        SkyData.app = org.robolectric.RuntimeEnvironment.getApplication()
        // 9 December 2026, 21:30 in Lisbon.
        SkyData.sky = SkyData.compute(1_797_197_400_000L, 38.7116, -9.1300, full = true)
        SkyData.hasLocation = true
        MapData.pitch = 18f
        MapData.heading = 120f

        NoteData.text = "Thank you all for coming.\nToday I want to show you how the desk on the glasses became a place to work: " +
            "apps in a grid, the Mac beside them, and now widgets of its own.\nFirst, the clock and the weather."
        NoteData.writing = false

        Captions.listening = true
        Captions.status = "LISTENING · ON THE PHONE"
        Captions.startedAt = android.os.SystemClock.elapsedRealtime() - 83_000
        Captions.lines = listOf("so the plan for this afternoon is simple", "we test the widgets on the glasses first",
            "and then we ship them if nothing breaks", "the calendar already reads the phone's events")
        Captions.partial = "and the captions come from the glasses' own mic"
    }

    private fun stage(mapSide: Int) {
        stageMore()
        val icons = listOf(3, 3, 61, 3, 2, 2, 3, 3, 1, 0, 0, 0)
        val temps = listOf(12, 12, 13, 14, 14, 13, 12, 11, 10, 10, 9, 9)
        Weather.report = Weather.Report(
            place = "LISBON", temperature = 12, code = 61, day = true, high = 14, low = 7,
            hours = (0 until 12).map { Weather.Hour(if (it == 0) "NOW" else "${10 + it}", icons[it], it < 8, temps[it], listOf(70, 60, 55, 30, 10, 5, 0, 0, 0, 0, 0, 0)[it]) },
            days = listOf(Weather.Day("TODAY", 61, 14, 7, 70), Weather.Day("THU", 2, 16, 8, 10), Weather.Day("FRI", 0, 19, 10, 0),
                Weather.Day("SAT", 0, 20, 11, 0), Weather.Day("SUN", 3, 17, 11, 20), Weather.Day("MON", 63, 13, 9, 90), Weather.Day("TUE", 61, 12, 6, 60)),
            feelsLike = 10, humidity = 82, wind = 18, sunrise = "7:24", sunset = "17:21",
            air = Weather.Air(24, "FAIR", 2.1, "LOW", 8.2, "GRASS · LOW"))
        MapData.here = Location("stills").apply { latitude = 38.7116; longitude = -9.1300; accuracy = 8f }
        MapData.place = "ALFAMA"
        MapData.heading = 34f
        MapData.hasHeading = true
        if (MapData.ground == null || MapData.ground!!.spanMetres < mapSide * 1.6 * MapData.metresPerPoint) {
            val span = mapSide * 1.7 * MapData.metresPerPoint
            MapData.raster(38.7116, -9.1300, span, (mapSide * 1.7).toInt().coerceAtMost(2600))?.let { MapData.ground = MapData.Ground(it.asImageBitmap(), 38.7116, -9.1300, span) }
        }
    }

    @Test fun desk() = shot("widgets-desk",
        panel(Widgets.Kind.CLOCK, Place(0, 0, 2, 1)),
        panel(Widgets.Kind.WEATHER, Place(0, 1, 2, 2)),
        panel(Widgets.Kind.MAP, Place(2, 0, 2, 2)),
        panel(Widgets.Kind.CLOCK, Place(4, 0, 1, 1)),
        panel(Widgets.Kind.WEATHER, Place(5, 0, 1, 1)),
        panel(Widgets.Kind.MAP, Place(4, 1, 2, 1)),
    )

    @Test fun more() = shot("widgets-more",
        panel(Widgets.Kind.CALENDAR, Place(0, 0, 2, 2)),
        panel(Widgets.Kind.MUSIC, Place(2, 0, 2, 1)),
        panel(Widgets.Kind.ACTIVITY, Place(2, 1, 2, 1)),
        panel(Widgets.Kind.SKY, Place(4, 0, 1, 1)),
        panel(Widgets.Kind.NOTE, Place(5, 0, 1, 1)),
        panel(Widgets.Kind.CAPTIONS, Place(4, 1, 2, 1)),
        panel(Widgets.Kind.MUSIC, Place(0, 2, 1, 1)),
        panel(Widgets.Kind.ACTIVITY, Place(1, 2, 1, 1)),
        panel(Widgets.Kind.SKY, Place(2, 2, 2, 1)),
        panel(Widgets.Kind.NOTE, Place(4, 2, 2, 1)),
    )

    @Test fun calendarFull() = shot("widgets-calendar-full", panel(Widgets.Kind.CALENDAR, Place(0, 0, 2, 2), full = true))
    @Test fun musicFull() = shot("widgets-music-full", panel(Widgets.Kind.MUSIC, Place(0, 0, 2, 2), full = true))
    @Test fun activityFull() = shot("widgets-activity-full", panel(Widgets.Kind.ACTIVITY, Place(0, 0, 2, 2), full = true))
    @Test fun skyFull() = shot("widgets-sky-full", panel(Widgets.Kind.SKY, Place(0, 0, 2, 2), full = true))
    @Test fun noteFull() = shot("widgets-note-full", panel(Widgets.Kind.NOTE, Place(0, 0, 2, 2), full = true))
    @Test fun captionsFull() = shot("widgets-captions-full", panel(Widgets.Kind.CAPTIONS, Place(0, 0, 2, 2), full = true))

    @Test fun clockFull() = shot("widgets-clock-full", panel(Widgets.Kind.CLOCK, Place(0, 0, 2, 1), full = true))
    @Test fun weatherFull() = shot("widgets-weather-full", panel(Widgets.Kind.WEATHER, Place(0, 0, 2, 2), full = true))
    @Test fun mapFull() = shot("widgets-map-full", panel(Widgets.Kind.MAP, Place(0, 0, 2, 2), full = true), mapSide = 1920)
}
