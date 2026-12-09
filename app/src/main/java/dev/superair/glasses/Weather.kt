package dev.superair.glasses

import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.content.pm.PackageManager
import android.location.Location
import android.location.LocationManager
import android.os.Handler
import android.os.Looper
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import org.json.JSONArray
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL
import java.text.SimpleDateFormat
import java.util.Locale
import kotlin.math.roundToInt

/**
 * The weather under the clock and in the Weather widget, from Open-Meteo as in TheHud: no key,
 * and nothing sent but the phone's last known coarse position, rounded to two decimals. No
 * permission, no weather.
 */
object Weather {
    data class Now(val temperature: Int, val code: Int, val day: Boolean)

    /** All the widget shows: now, the next hours, the week, and the air. */
    data class Report(
        val place: String,
        val temperature: Int,
        val code: Int,
        val day: Boolean,
        val high: Int,
        val low: Int,
        val hours: List<Hour>,
        val days: List<Day>,
        val feelsLike: Int?,
        val humidity: Int?,
        val wind: Int?,
        val sunrise: String?,
        val sunset: String?,
        val air: Air?,
    ) {
        /** TheHud's words for it, which say more than the one under Home's clock. */
        val condition: String get() = when (code) {
            0 -> "CLEAR"; 1 -> "MAINLY CLEAR"; 2 -> "PARTLY CLOUDY"; 3 -> "OVERCAST"
            45, 48 -> "FOG"; 51, 53, 55 -> "DRIZZLE"; 56, 57 -> "FREEZING DRIZZLE"; 61 -> "LIGHT RAIN"; 63 -> "RAIN"; 65 -> "HEAVY RAIN"
            66, 67 -> "FREEZING RAIN"; 71, 73, 75, 77 -> "SNOW"; 80, 81, 82 -> "SHOWERS"; 85, 86 -> "SNOW SHOWERS"
            95 -> "THUNDERSTORM"; 96, 99 -> "HAIL"
            else -> ""
        }
    }
    data class Hour(val label: String, val code: Int, val day: Boolean, val temperature: Int, val rain: Int)
    data class Day(val label: String, val code: Int, val high: Int, val low: Int, val rain: Int)
    data class Air(val index: Int, val label: String, val uv: Double, val uvLabel: String, val pm25: Double?, val pollen: String?)

    var now by mutableStateOf<Now?>(null); private set
    var report by mutableStateOf<Report?>(null); internal set
    private var app: Context? = null
    private var fetchedAt = 0L
    private val main = Handler(Looper.getMainLooper())

    fun start(context: Context) {
        if (app != null) return
        app = context.applicationContext
        refresh()
        main.postDelayed(object : Runnable {
            // Only while the glasses are up: nobody reads the weather in a drawer.
            override fun run() { if (GlassesPresenter.running) refresh(); main.postDelayed(this, 10 * 60_000L) }
        }, 10 * 60_000L)
    }

    @SuppressLint("MissingPermission")
    fun refresh(force: Boolean = false) {
        val context = app ?: return
        if (!force && System.currentTimeMillis() - fetchedAt < 25 * 60_000L && now != null) return
        if (context.checkSelfPermission(Manifest.permission.ACCESS_COARSE_LOCATION) != PackageManager.PERMISSION_GRANTED) return
        val manager = context.getSystemService(LocationManager::class.java)
        val location = manager.getProviders(true)
            .mapNotNull { runCatching { manager.getLastKnownLocation(it) }.getOrNull() }
            .maxByOrNull { it.time } ?: return
        val fahrenheit = Home.fahrenheit
        val clock24 = Home.clock24
        Thread {
            runCatching {
                val result = fetch(context, location, fahrenheit, clock24)
                main.post { now = Now(result.temperature, result.code, result.day); report = result; fetchedAt = System.currentTimeMillis() }
            }
        }.start()
    }

    private fun fetch(context: Context, location: Location, fahrenheit: Boolean, clock24: Boolean): Report {
        val at = "latitude=%.2f&longitude=%.2f".format(Locale.US, location.latitude, location.longitude)
        val unit = if (fahrenheit) "&temperature_unit=fahrenheit&wind_speed_unit=mph" else ""
        val body = get("https://api.open-meteo.com/v1/forecast?$at" +
            "&current=temperature_2m,apparent_temperature,relative_humidity_2m,wind_speed_10m,weather_code,is_day" +
            "&hourly=temperature_2m,weather_code,precipitation_probability,is_day" +
            "&daily=weather_code,temperature_2m_max,temperature_2m_min,precipitation_probability_max,sunrise,sunset" +
            "&timezone=auto&forecast_days=7$unit")!!
        val r = JSONObject(body)
        val current = r.getJSONObject("current")
        val parse = SimpleDateFormat("yyyy-MM-dd'T'HH:mm", Locale.US)
        val dayParse = SimpleDateFormat("yyyy-MM-dd", Locale.US)
        val hourLabel = SimpleDateFormat(if (clock24) "HH" else "ha", Locale.US)
        val clockLabel = SimpleDateFormat(if (clock24) "H:mm" else "h:mm", Locale.US)
        val dayLabel = SimpleDateFormat("EEE", Locale.US)

        val hours = r.optJSONObject("hourly")?.let { h ->
            val time = h.getJSONArray("time")
            val nowHour = current.getString("time").take(13)
            val start = (0 until time.length()).firstOrNull { time.getString(it).take(13) >= nowHour } ?: 0
            (start until minOf(start + 12, time.length())).map { i ->
                Hour(if (i == start) "NOW" else runCatching { hourLabel.format(parse.parse(time.getString(i))!!).uppercase() }.getOrDefault(""),
                    h.getJSONArray("weather_code").optInt(i, -1), h.optJSONArray("is_day")?.optInt(i, 1) != 0,
                    h.getJSONArray("temperature_2m").optDouble(i).roundToInt(), h.optJSONArray("precipitation_probability").int(i))
            }
        } ?: emptyList()
        val d = r.getJSONObject("daily")
        val dayTimes = d.getJSONArray("time")
        val days = (0 until dayTimes.length()).map { i ->
            Day(if (i == 0) "TODAY" else runCatching { dayLabel.format(dayParse.parse(dayTimes.getString(i))!!).uppercase() }.getOrDefault(""),
                d.optJSONArray("weather_code")?.optInt(i, -1) ?: -1,
                d.getJSONArray("temperature_2m_max").optDouble(i).roundToInt(), d.getJSONArray("temperature_2m_min").optDouble(i).roundToInt(),
                d.optJSONArray("precipitation_probability_max").int(i))
        }
        fun clock(a: JSONArray?) = a?.optString(0)?.let { runCatching { clockLabel.format(parse.parse(it)!!) }.getOrNull() }
        return Report(
            place = placeName(context, location),
            temperature = current.getDouble("temperature_2m").roundToInt(),
            code = current.getInt("weather_code"),
            day = current.optInt("is_day", 1) == 1,
            high = days.firstOrNull()?.high ?: 0,
            low = days.firstOrNull()?.low ?: 0,
            hours = hours, days = days,
            feelsLike = current.optDouble("apparent_temperature").takeIf { !it.isNaN() }?.roundToInt(),
            humidity = current.optDouble("relative_humidity_2m").takeIf { !it.isNaN() }?.roundToInt(),
            wind = current.optDouble("wind_speed_10m").takeIf { !it.isNaN() }?.roundToInt(),
            sunrise = clock(d.optJSONArray("sunrise")),
            sunset = clock(d.optJSONArray("sunset")),
            air = runCatching { air(at) }.getOrNull(),
        )
    }

    private fun JSONArray?.int(i: Int): Int = this?.takeIf { !it.isNull(i) }?.optInt(i, 0) ?: 0

    private val pollenKeys = listOf("alder_pollen", "birch_pollen", "grass_pollen", "mugwort_pollen", "olive_pollen", "ragweed_pollen")

    /** Air quality, UV and pollen, from the same provider and on the same terms. */
    private fun air(at: String): Air? {
        val body = get("https://air-quality-api.open-meteo.com/v1/air-quality?$at&current=european_aqi,pm2_5,uv_index," +
            pollenKeys.joinToString(",") + "&timezone=auto") ?: return null
        val c = JSONObject(body).getJSONObject("current")
        fun value(key: String) = c.optDouble(key).takeIf { !it.isNaN() }
        val index = (value("european_aqi") ?: 0.0).roundToInt()
        val uv = value("uv_index") ?: 0.0
        // Pollen is only measured in Europe; elsewhere it is missing, and so is the line.
        val pollen = pollenKeys.mapNotNull { k -> value(k)?.let { k to it } }.maxByOrNull { it.second }
            ?.let { (k, g) -> k.removeSuffix("_pollen").uppercase() + " · " + when { g < 1 -> "NONE"; g < 20 -> "LOW"; g < 100 -> "MODERATE"; else -> "HIGH" } }
        val label = when { index < 20 -> "GOOD"; index < 40 -> "FAIR"; index < 60 -> "MODERATE"; index < 80 -> "POOR"; index < 100 -> "VERY POOR"; else -> "EXTREMELY POOR" }
        val uvLabel = when { uv < 3 -> "LOW"; uv < 6 -> "MODERATE"; uv < 8 -> "HIGH"; uv < 11 -> "VERY HIGH"; else -> "EXTREME" }
        return Air(index, label, uv, uvLabel, value("pm2_5"), pollen)
    }

    @Suppress("DEPRECATION")
    private fun placeName(context: Context, location: Location): String = runCatching {
        val a = android.location.Geocoder(context).getFromLocation(location.latitude, location.longitude, 1)?.firstOrNull()
        a?.locality ?: a?.subAdminArea ?: a?.adminArea
    }.getOrNull()?.uppercase() ?: ""

    private fun get(url: String): String? {
        val connection = URL(url).openConnection() as HttpURLConnection
        connection.setRequestProperty("User-Agent", "SuperAir")
        connection.connectTimeout = 12_000
        connection.readTimeout = 12_000
        if (connection.responseCode !in 200..299) return null
        return connection.inputStream.bufferedReader().use { it.readText() }
    }

    /** WMO weather codes, in a word. */
    fun label(code: Int): String = when (code) {
        0 -> "Clear"
        1 -> "Mostly clear"
        2 -> "Partly cloudy"
        3 -> "Cloudy"
        45, 48 -> "Fog"
        in 51..57 -> "Drizzle"
        in 61..67, in 80..82 -> "Rain"
        in 71..77, 85, 86 -> "Snow"
        in 95..99 -> "Storm"
        else -> ""
    }
}
