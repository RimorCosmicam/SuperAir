package dev.superair.widgets

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import java.text.SimpleDateFormat
import java.util.Calendar
import java.util.Date
import java.util.Locale

/**
 * Today's steps, for the Activity widget, from the phone's own step counter.
 *
 * The counter only counts since the phone started, so the day is kept here: each reading adds
 * what it moved since the one before to today and to its hour. It listens all the time SuperAir
 * runs, batched by the sensor hub, so it costs next to nothing and misses only what happens while
 * SuperAir is not running.
 */
object Steps : SensorEventListener {
    const val GOAL = 10_000
    /** A stride, for the distance: an adult's average. */
    private const val STRIDE_KM = 0.000_76

    var today by mutableIntStateOf(0)
        internal set
    var hourly by mutableStateOf(IntArray(24))
        internal set
    /** False until Physical activity is allowed. */
    var hasAccess by mutableStateOf(true)
        internal set
    /** False on a phone without a step counter. */
    var hasSensor by mutableStateOf(true)
        internal set

    val distanceKm: Float get() = today * STRIDE_KM.toFloat()
    val fraction: Float get() = today.toFloat() / GOAL

    private lateinit var app: Context
    private var listening = false
    private var day = ""
    private var last = -1L

    fun start(context: Context) {
        if (Widgets.still) return
        app = context.applicationContext
        load()
        if (listening) return
        hasAccess = app.checkSelfPermission(Manifest.permission.ACTIVITY_RECOGNITION) == PackageManager.PERMISSION_GRANTED
        if (!hasAccess) return
        val sensors = app.getSystemService(SensorManager::class.java)
        val counter = sensors.getDefaultSensor(Sensor.TYPE_STEP_COUNTER)
        hasSensor = counter != null
        if (counter == null) return
        // A reading every minute at most, kept in the hub between: the phone stays asleep for it.
        listening = sensors.registerListener(this, counter, SensorManager.SENSOR_DELAY_NORMAL, 60_000_000)
    }

    /** Sooner while the widget is on show: the hub hands over what it holds. */
    fun flush() {
        if (Widgets.still) return
        if (listening) runCatching { app.getSystemService(SensorManager::class.java).flush(this) }
        rollDay()
    }

    override fun onSensorChanged(event: SensorEvent) {
        val count = event.values[0].toLong()
        rollDay()
        if (last >= 0) {
            // Smaller than before: the phone restarted, and counts from nought again.
            val moved = if (count >= last) count - last else count
            if (moved in 1..50_000) {
                today += moved.toInt()
                val hour = Calendar.getInstance().get(Calendar.HOUR_OF_DAY)
                hourly = hourly.copyOf().also { it[hour] += moved.toInt() }
            }
        }
        last = count
        save()
    }

    override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) = Unit

    private fun dayKey() = SimpleDateFormat("yyyyMMdd", Locale.US).format(Date())

    private fun rollDay() {
        val key = dayKey()
        if (key != day) {
            day = key
            today = 0
            hourly = IntArray(24)
            if (::app.isInitialized) save()
        }
    }

    private fun prefs() = app.getSharedPreferences("steps", Context.MODE_PRIVATE)

    private fun load() {
        if (day.isNotEmpty()) return
        val p = prefs()
        last = p.getLong("last", -1L)
        day = p.getString("day", "") ?: ""
        if (day == dayKey()) {
            today = p.getInt("today", 0)
            hourly = (p.getString("hourly", "") ?: "").split(',').mapNotNull { it.toIntOrNull() }
                .let { list -> IntArray(24) { list.getOrElse(it) { 0 } } }
        } else rollDay()
    }

    private fun save() {
        prefs().edit().putString("day", day).putInt("today", today).putLong("last", last)
            .putString("hourly", hourly.joinToString(",")).apply()
    }
}
