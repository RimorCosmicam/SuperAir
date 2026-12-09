package dev.superair.widgets

import android.content.Context
import android.location.LocationManager
import android.os.Handler
import android.os.Looper
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import dev.superair.glasses.Home
import io.github.cosinekitty.astronomy.Aberration
import io.github.cosinekitty.astronomy.Direction
import io.github.cosinekitty.astronomy.EquatorEpoch
import io.github.cosinekitty.astronomy.Observer
import io.github.cosinekitty.astronomy.Refraction
import io.github.cosinekitty.astronomy.Time
import io.github.cosinekitty.astronomy.equator
import io.github.cosinekitty.astronomy.horizon
import io.github.cosinekitty.astronomy.illumination
import io.github.cosinekitty.astronomy.moonPhase
import io.github.cosinekitty.astronomy.searchAltitude
import io.github.cosinekitty.astronomy.searchRiseSet
import org.json.JSONArray
import org.json.JSONObject
import java.text.SimpleDateFormat
import java.util.Calendar
import java.util.Locale
import java.util.concurrent.Executors

/**
 * The sky over the phone, as TheHud works it out: the sun's day and the moon's phase for the
 * widget, and every star, figure and planet above the horizon for the chart. Positions come from
 * Astronomy Engine; the stars and figures from d3-celestial's catalogue (assets/sky).
 */
object SkyData {
    enum class Kind { SUN, MOON, PLANET }
    class Body(val kind: Kind, val name: String, val az: Double, val alt: Double, val mag: Double)
    class Label(val az: Float, val alt: Float, val name: String)
    class Band(val level: Int, val points: FloatArray)

    class Sky(
        val sunrise: String?,
        val sunset: String?,
        val goldenHour: String?,
        /** 0 at sunrise, 1 at sunset; null at night. */
        val dayProgress: Float?,
        val sunAltitude: Double,
        val moonPhase: String,
        /** The moon's angle from the sun, 0 new, 180 full. */
        val moonAngle: Double,
        val moonIllumination: Int,
        val moonrise: String?,
        val moonset: String?,
        val bodies: List<Body>,
        /** Az, alt, magnitude and colour index, four to a star, the chart's only. */
        val stars: FloatArray,
        /** Each figure's points, az and alt in pairs. */
        val lines: List<FloatArray>,
        val constellations: List<Label>,
        val starNames: List<Label>,
        val milkyWay: List<Band>,
    )

    var sky by mutableStateOf<Sky?>(null)
        internal set
    var hasLocation by mutableStateOf(false)
        internal set

    internal lateinit var app: Context
    private var users = 0
    private var charts = 0
    private val main = Handler(Looper.getMainLooper())
    private val work = Executors.newSingleThreadExecutor()
    private val tick = object : Runnable {
        override fun run() {
            refresh()
            main.postDelayed(this, if (charts > 0) 30_000 else 60_000)
        }
    }

    /** While a Sky widget is drawn; [chart] while it is the full chart, which needs the stars. */
    fun use(context: Context, chart: Boolean) {
        if (Widgets.still) return
        app = context.applicationContext
        if (chart) charts++
        if (users++ == 0) main.post(tick) else if (chart) refresh()
    }

    fun release(chart: Boolean) {
        if (Widgets.still) return
        if (chart) charts = (charts - 1).coerceAtLeast(0)
        if (--users > 0) return
        users = 0
        main.removeCallbacks(tick)
    }

    private fun refresh() {
        val place = MapData.here ?: runCatching {
            val lm = app.getSystemService(LocationManager::class.java)
            lm.getLastKnownLocation(LocationManager.FUSED_PROVIDER) ?: lm.getLastKnownLocation(LocationManager.PASSIVE_PROVIDER)
        }.getOrNull()
        if (place == null) { hasLocation = false; return }
        val full = charts > 0
        work.execute {
            val next = runCatching { compute(System.currentTimeMillis(), place.latitude, place.longitude, full) }.getOrNull()
            main.post { if (next != null) { sky = next; hasLocation = true } }
        }
    }

    fun compute(at: Long, latitude: Double, longitude: Double, full: Boolean): Sky {
        val observer = Observer(latitude, longitude, 0.0)
        val time = Time.fromMillisecondsSince1970(at)
        val clock = SimpleDateFormat(if (Home.clock24) "HH:mm" else "h:mm", Locale.getDefault())
        fun text(t: Time?) = t?.let { clock.format(it.toMillisecondsSince1970()) }

        // The day: searched from local midnight, so it is today's sunrise even after it.
        val midnight = Time.fromMillisecondsSince1970(Calendar.getInstance().apply {
            timeInMillis = at; set(Calendar.HOUR_OF_DAY, 0); set(Calendar.MINUTE, 0); set(Calendar.SECOND, 0); set(Calendar.MILLISECOND, 0)
        }.timeInMillis)
        val rise = runCatching { searchRiseSet(io.github.cosinekitty.astronomy.Body.Sun, observer, Direction.Rise, midnight, 1.0) }.getOrNull()
        val set = runCatching { searchRiseSet(io.github.cosinekitty.astronomy.Body.Sun, observer, Direction.Set, midnight, 1.0) }.getOrNull()
        val golden = runCatching { searchAltitude(io.github.cosinekitty.astronomy.Body.Sun, observer, Direction.Set, midnight, 1.0, 6.0) }.getOrNull()
        val progress = if (rise != null && set != null) ((time.ut - rise.ut) / (set.ut - rise.ut)).takeIf { it in 0.0..1.0 }?.toFloat() else null

        val angle = moonPhase(time)
        val lit = (illumination(io.github.cosinekitty.astronomy.Body.Moon, time).phaseFraction * 100).toInt()
        val moonrise = runCatching { searchRiseSet(io.github.cosinekitty.astronomy.Body.Moon, observer, Direction.Rise, time, 1.0) }.getOrNull()
        val moonset = runCatching { searchRiseSet(io.github.cosinekitty.astronomy.Body.Moon, observer, Direction.Set, time, 1.0) }.getOrNull()

        val list = listOf(
            Triple(io.github.cosinekitty.astronomy.Body.Sun, "SUN", Kind.SUN), Triple(io.github.cosinekitty.astronomy.Body.Moon, "MOON", Kind.MOON),
            Triple(io.github.cosinekitty.astronomy.Body.Mercury, "MERCURY", Kind.PLANET), Triple(io.github.cosinekitty.astronomy.Body.Venus, "VENUS", Kind.PLANET),
            Triple(io.github.cosinekitty.astronomy.Body.Mars, "MARS", Kind.PLANET), Triple(io.github.cosinekitty.astronomy.Body.Jupiter, "JUPITER", Kind.PLANET),
            Triple(io.github.cosinekitty.astronomy.Body.Saturn, "SATURN", Kind.PLANET),
        )
        var sunAltitude = 0.0
        val bodies = list.mapNotNull { (body, name, kind) ->
            runCatching {
                val eq = equator(body, time, observer, EquatorEpoch.OfDate, Aberration.Corrected)
                val h = horizon(time, observer, eq.ra, eq.dec, Refraction.Normal)
                if (kind == Kind.SUN) sunAltitude = h.altitude
                Body(kind, name, h.azimuth, h.altitude, runCatching { illumination(body, time).mag }.getOrDefault(0.0))
            }.getOrNull()
        }

        var stars = FloatArray(0)
        var lines = emptyList<FloatArray>()
        var labels = emptyList<Label>()
        var names = emptyList<Label>()
        var milky = emptyList<Band>()
        val catalogue = if (full) catalogue() else null
        if (catalogue != null) {
            // The catalogue's positions are for the year 2000; the drift since is a few tenths of
            // a degree, far below what a chart this size shows.
            val out = FloatArray(2)
            fun local(ra: Float, dec: Float): FloatArray {
                val h = horizon(time, observer, ra / 15.0, dec.toDouble(), Refraction.Normal)
                out[0] = h.azimuth.toFloat(); out[1] = h.altitude.toFloat()
                return out
            }
            val s = ArrayList<Float>(catalogue.stars.size * 2)
            var i = 0
            while (i < catalogue.stars.size) {
                val p = local(catalogue.stars[i], catalogue.stars[i + 1])
                if (p[1] > -1) { s += p[0]; s += p[1]; s += catalogue.stars[i + 2]; s += catalogue.stars[i + 3] }
                i += 4
            }
            stars = s.toFloatArray()
            lines = catalogue.lines.mapNotNull { line ->
                val pts = FloatArray(line.size)
                var up = false
                for (j in line.indices step 2) {
                    val p = local(line[j], line[j + 1]); pts[j] = p[0]; pts[j + 1] = p[1]; if (p[1] > 0) up = true
                }
                pts.takeIf { up }
            }
            labels = catalogue.labels.mapNotNull { (ra, dec, name) ->
                val p = local(ra, dec); if (p[1] > 2) Label(p[0], p[1], name) else null
            }
            names = catalogue.names.mapNotNull { (ra, dec, name) ->
                val p = local(ra, dec); if (p[1] > 2) Label(p[0], p[1], name) else null
            }
            milky = catalogue.milkyWay.mapNotNull { (level, ring) ->
                val pts = ArrayList<Float>()
                for (j in ring.indices step 2) {
                    val p = local(ring[j], ring[j + 1]); if (p[1] > -3) { pts += p[0]; pts += p[1] }
                }
                if (pts.isEmpty()) null else Band(level, pts.toFloatArray())
            }
        }
        return Sky(text(rise), text(set), text(golden), progress, sunAltitude, phaseName(angle), angle, lit,
            text(moonrise), text(moonset), bodies, stars, lines, labels, names, milky)
    }

    /** The eight phases by the moon's angle from the sun, each a quarter's half wide. */
    fun phaseName(angle: Double): String = listOf("NEW MOON", "WAXING CRESCENT", "FIRST QUARTER", "WAXING GIBBOUS",
        "FULL MOON", "WANING GIBBOUS", "LAST QUARTER", "WANING CRESCENT")[(((angle % 360 + 360 + 22.5) / 45).toInt()) % 8]

    fun compass(azimuth: Double): String =
        listOf("N", "NE", "E", "SE", "S", "SW", "W", "NW")[(((azimuth % 360 + 360 + 22.5) / 45).toInt()) % 8]

    // ------------------------------------------------------------------ the catalogue

    private class Catalogue(
        /** Ra (degrees), dec, magnitude, colour index: four to a star. */
        val stars: FloatArray,
        val lines: List<FloatArray>,
        val labels: List<Triple<Float, Float, String>>,
        val names: List<Triple<Float, Float, String>>,
        val milkyWay: List<Pair<Int, FloatArray>>,
    )

    @Volatile private var loaded: Catalogue? = null

    private fun catalogue(): Catalogue? = loaded ?: runCatching {
        val o = JSONObject(app.assets.open("sky/sky.json").bufferedReader().use { it.readText() })
        val starRows = o.getJSONArray("stars")
        val stars = FloatArray(starRows.length() * 4)
        for (i in 0 until starRows.length()) {
            val r = starRows.getJSONArray(i)
            for (k in 0 until 4) stars[i * 4 + k] = r.optDouble(k, 0.0).toFloat()
        }
        fun points(rows: JSONArray): FloatArray {
            val out = FloatArray(rows.length() * 2)
            for (i in 0 until rows.length()) {
                val p = rows.getJSONArray(i); out[i * 2] = p.getDouble(0).toFloat(); out[i * 2 + 1] = p.getDouble(1).toFloat()
            }
            return out
        }
        val lineRows = o.getJSONArray("lines")
        val lines = (0 until lineRows.length()).map { points(lineRows.getJSONObject(it).getJSONArray("p")) }
        fun labels(rows: JSONArray) = (0 until rows.length()).map {
            val r = rows.getJSONArray(it); Triple(r.getDouble(0).toFloat(), r.getDouble(1).toFloat(), r.getString(2))
        }
        val milkyRows = o.getJSONArray("milkyWay")
        val milky = (0 until milkyRows.length()).map { val r = milkyRows.getJSONArray(it); r.getInt(0) to points(r.getJSONArray(1)) }
        Catalogue(stars, lines, labels(o.getJSONArray("labels")), labels(o.getJSONArray("names")), milky)
    }.getOrNull()?.also { loaded = it }
}
