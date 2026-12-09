package dev.superair.widgets

import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.ColorMatrixColorFilter
import android.graphics.Paint
import android.graphics.RectF
import android.hardware.GeomagneticField
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.location.Location
import android.location.LocationRequest
import android.location.LocationListener
import android.location.LocationManager
import android.os.Looper
import android.util.Log
import android.util.LruCache
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import java.net.HttpURLConnection
import java.net.URL
import java.util.Locale
import java.util.concurrent.Executors
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.floor
import kotlin.math.ln
import kotlin.math.log2
import kotlin.math.max
import kotlin.math.roundToInt
import kotlin.math.tan

/**
 * Where the phone is, for the Map widget, and the ground under it: OpenStreetMap's own tiles,
 * free and keyless, stitched into one raster and turned dark, as TheHud draws its map. Black is
 * see-through on the glasses and white glares, so roads are pale lines on black.
 *
 * The map turns with the Flip, as TheHud's turns with the iPhone: the way it faces is up. Held
 * flat it is the way its top points; held up in front, the way its back does, as a camera's would;
 * anything between is between. Everything here, the compass too, runs only while a Map widget is
 * on the desk.
 */
object MapData : SensorEventListener {
    private const val TAG = "SuperAirMap"

    /** Where the phone is, or null until the first fix. */
    var here by mutableStateOf<Location?>(null); internal set
    var place by mutableStateOf(""); internal set
    /** Metres a canvas point covers: the zoom. */
    var metresPerPoint by mutableFloatStateOf(0.64f); private set
    var ground by mutableStateOf<Ground?>(null); internal set
    /** Precise location is off: the map is only as good as a coarse fix. */
    var coarse by mutableStateOf(false); private set
    /**
     * The way the Flip faces, degrees clockwise from true north, unwrapped so that 359 to 1 turns
     * the map two degrees rather than all the way round. Read while drawing, so a turn redraws the
     * map without laying anything out again.
     */
    var heading by mutableFloatStateOf(0f); internal set
    /** How far above the horizon the Flip points, in degrees: for the Sky chart. */
    var pitch by mutableFloatStateOf(0f); internal set
    /** The compass has given a reading since the map came up. */
    var hasHeading by mutableStateOf(false); internal set

    /** A raster and what it covers: metres across, around a point. */
    class Ground(val image: ImageBitmap, val lat: Double, val lon: Double, val spanMetres: Double)

    private var app: Context? = null
    private var users = 0
    private var listening = false
    private var lastGeocode = 0L
    /** The largest map on the desk, in points, so one raster covers it. */
    private var wanted = 600f
    private var fetching = false
    private val io = Executors.newSingleThreadExecutor()
    private val tiles = LruCache<String, Bitmap>(48)

    private val listener = LocationListener { l -> moved(l) }

    /** A Map widget came onto the glasses. */
    fun use(context: Context) {
        app = context.applicationContext
        users++
        listen()
        compass(true)
    }

    fun release() {
        users = (users - 1).coerceAtLeast(0)
        if (users == 0) { stop(); compass(false) }
    }

    /** Precise location may have been allowed since: listen again with it. */
    fun recheck() {
        val context = app ?: return
        if (users > 0 && coarse &&
            context.checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED) permissionChanged()
    }

    // ------------------------------------------------------------------ compass

    private var compassOn = false
    private val rotation = FloatArray(9)

    private fun compass(on: Boolean) {
        val sensors = app?.getSystemService(SensorManager::class.java) ?: return
        if (on == compassOn) return
        compassOn = on
        if (on) {
            // The magnetometer and gyroscope fused; at the UI's rate, which a map needs and no more.
            val sensor = sensors.getDefaultSensor(Sensor.TYPE_ROTATION_VECTOR) ?: return
            hasHeading = false
            sensors.registerListener(this, sensor, SensorManager.SENSOR_DELAY_UI)
        } else sensors.unregisterListener(this)
    }

    override fun onSensorChanged(event: SensorEvent) {
        SensorManager.getRotationMatrixFromVector(rotation, event.values)
        // The device's top less its face, in the world: forward whether the Flip lies flat (its top
        // points ahead) or stands facing you (its back does). East is x, north is y.
        val east = rotation[1] - rotation[2]
        val north = rotation[4] - rotation[5]
        val up = rotation[7] - rotation[8]
        val elevation = Math.toDegrees(kotlin.math.atan2(up, kotlin.math.hypot(east, north)).toDouble()).toFloat()
        if (kotlin.math.abs(elevation - pitch) >= 0.5f) pitch += (elevation - pitch) * 0.5f
        if (kotlin.math.hypot(east, north) < 0.2f) return
        var degrees = Math.toDegrees(kotlin.math.atan2(east, north).toDouble())
        here?.let { degrees += GeomagneticField(it.latitude.toFloat(), it.longitude.toFloat(), it.altitude.toFloat(), it.time).declination }
        val facing = ((degrees % 360) + 360) % 360
        if (!hasHeading) { heading = facing.toFloat(); hasHeading = true; return }
        val current = ((heading % 360) + 360) % 360
        var delta = (facing - current).toFloat()
        if (delta > 180) delta -= 360
        if (delta < -180) delta += 360
        // A little smoothing against the hand's shiver, and nothing drawn for less than half a degree.
        if (kotlin.math.abs(delta) >= 0.5f) heading += delta * 0.5f
    }

    override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) = Unit

    /** "NE": the way it faces, in a word. */
    fun compassWord(): String = listOf("N", "NE", "E", "SE", "S", "SW", "W", "NW")[((((heading % 360) + 360) % 360 / 45).roundToInt()) % 8]

    /** The map panel's size in points, so the raster is big enough to fill it. */
    fun size(width: Float, height: Float) {
        val side = max(width, height)
        if (side > wanted * 1.05f || users <= 1 && side < wanted * 0.6f) { wanted = side; refetch() }
    }

    fun zoom(steps: Int) {
        metresPerPoint = (metresPerPoint * Math.pow(1.6, -steps.toDouble()).toFloat()).coerceIn(0.08f, 40f)
        refetch()
    }

    @SuppressLint("MissingPermission")
    private fun listen() {
        val context = app ?: return
        if (listening) return
        val fine = context.checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED
        val coarseOk = context.checkSelfPermission(Manifest.permission.ACCESS_COARSE_LOCATION) == PackageManager.PERMISSION_GRANTED
        coarse = !fine
        if (!fine && !coarseOk) return
        val manager = context.getSystemService(LocationManager::class.java) ?: return
        listening = runCatching {
            manager.getProviders(true).mapNotNull { runCatching { manager.getLastKnownLocation(it) }.getOrNull() }
                .maxByOrNull { it.time }?.let(::moved)
            // Every few seconds is enough for a map you glance at; accurate, since a street map
            // a block off is a wrong map.
            val provider = if (manager.isProviderEnabled(LocationManager.FUSED_PROVIDER)) LocationManager.FUSED_PROVIDER
                else if (fine && manager.isProviderEnabled(LocationManager.GPS_PROVIDER)) LocationManager.GPS_PROVIDER
                else LocationManager.NETWORK_PROVIDER
            val request = LocationRequest.Builder(4_000L).setMinUpdateDistanceMeters(3f)
                .setQuality(if (fine) LocationRequest.QUALITY_HIGH_ACCURACY else LocationRequest.QUALITY_BALANCED_POWER_ACCURACY).build()
            manager.requestLocationUpdates(provider, request, context.mainExecutor, listener)
            true
        }.getOrElse { Log.w(TAG, "no location", it); false }
    }

    /** The permission may have just been granted: listen again, with it. */
    fun permissionChanged() {
        if (users == 0) return
        stop()
        listen()
    }

    private fun stop() {
        if (!listening) return
        listening = false
        runCatching { app?.getSystemService(LocationManager::class.java)?.removeUpdates(listener) }
    }

    private fun moved(l: Location) {
        here = l
        geocode(l)
        val g = ground
        if (g == null) { refetch(); return }
        // Off the middle part of the raster: fetch one around where the phone is now.
        val out = FloatArray(1)
        Location.distanceBetween(g.lat, g.lon, l.latitude, l.longitude, out)
        if (out[0] > g.spanMetres * 0.18) refetch()
    }

    private fun geocode(l: Location) {
        val context = app ?: return
        val now = System.currentTimeMillis()
        if (now - lastGeocode < 60_000) return
        lastGeocode = now
        io.execute {
            @Suppress("DEPRECATION")
            val a = runCatching { android.location.Geocoder(context).getFromLocation(l.latitude, l.longitude, 1)?.firstOrNull() }.getOrNull()
            val name = a?.subLocality ?: a?.locality ?: a?.featureName ?: return@execute
            android.os.Handler(Looper.getMainLooper()).post { place = name.uppercase() }
        }
    }

    private fun refetch() {
        val l = here ?: return
        if (fetching || users == 0) return
        fetching = true
        // The raster covers more than the panel, so a few steps never show its edge.
        val span = (wanted * 1.7f * metresPerPoint).toDouble()
        val side = (wanted * 1.7f).toInt().coerceIn(256, 2600)
        val lat = l.latitude; val lon = l.longitude
        val asked = metresPerPoint
        io.execute {
            val bitmap = runCatching { raster(lat, lon, span, side) }.onFailure { Log.w(TAG, "map", it) }.getOrNull()
            android.os.Handler(Looper.getMainLooper()).post {
                fetching = false
                if (bitmap != null) ground = Ground(bitmap.asImageBitmap(), lat, lon, span)
                // The zoom changed while it was fetching: once more, at the new one.
                if (asked != metresPerPoint) refetch()
            }
        }
    }

    private const val EQUATOR_MPP = 156_543.03392

    internal fun raster(lat: Double, lon: Double, spanMetres: Double, side: Int): Bitmap? {
        val cosLat = cos(lat * PI / 180)
        // @2x the detail: 512 pixels' worth over 256 of the zoom's world.
        val z = floor(log2(EQUATOR_MPP * cosLat * side / (2 * spanMetres))).toInt().coerceIn(2, 19)
        val worldMpp = EQUATOR_MPP * cosLat / (1 shl z)
        val spanWorld = spanMetres / worldMpp
        val n = 1 shl z
        val cx = (lon + 180) / 360 * n * 256
        val latR = lat * PI / 180
        val cy = (1 - ln(tan(latR) + 1 / cos(latR)) / PI) / 2 * n * 256
        val left = cx - spanWorld / 2
        val top = cy - spanWorld / 2
        val tx0 = floor(left / 256).toInt(); val tx1 = floor((left + spanWorld) / 256).toInt()
        val ty0 = floor(top / 256).toInt(); val ty1 = floor((top + spanWorld) / 256).toInt()
        if ((tx1 - tx0 + 1) * (ty1 - ty0 + 1) > 100) return null
        val scale = side / spanWorld
        val out = Bitmap.createBitmap(side, side, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(out)
        canvas.drawColor(android.graphics.Color.BLACK)
        val dim = 0.62f
        val paint = Paint(Paint.FILTER_BITMAP_FLAG).apply {
            colorFilter = ColorMatrixColorFilter(floatArrayOf(
                -dim, 0f, 0f, 0f, 255f * dim,
                0f, -dim, 0f, 0f, 255f * dim,
                0f, 0f, -dim, 0f, 255f * dim,
                0f, 0f, 0f, 1f, 0f))
        }
        var any = false
        for (tx in tx0..tx1) for (ty in ty0..ty1) {
            if (ty < 0 || ty >= n) continue
            val x = ((tx % n) + n) % n
            val bmp = tile(z, x, ty) ?: continue
            any = true
            val dst = RectF(((tx * 256 - left) * scale).toFloat(), ((ty * 256 - top) * scale).toFloat(),
                (((tx + 1) * 256 - left) * scale).toFloat(), (((ty + 1) * 256 - top) * scale).toFloat())
            canvas.drawBitmap(bmp, null, dst, paint)
        }
        return if (any) out else { out.recycle(); null }
    }

    private fun tile(z: Int, x: Int, y: Int): Bitmap? {
        val key = "$z/$x/$y"
        tiles.get(key)?.let { return it }
        return runCatching {
            val c = URL("https://tile.openstreetmap.org/$key.png").openConnection() as HttpURLConnection
            // OSM's tile policy asks for an app's own name, and for tiles to be cached.
            c.setRequestProperty("User-Agent", "SuperAir/1.0 (Android)")
            c.useCaches = true
            c.connectTimeout = 10_000; c.readTimeout = 10_000
            if (c.responseCode != 200) null else c.inputStream.use { BitmapFactory.decodeStream(it) }
        }.getOrNull()?.also { tiles.put(key, it) }
    }

    /** "100 M", "2 KM": a round length about 80 points long, and its label. */
    fun scaleBar(): Pair<Float, String> {
        val steps = listOf(10, 20, 50, 100, 200, 500, 1000, 2000, 5000, 10_000, 20_000, 50_000)
        val metres = steps.firstOrNull { it / metresPerPoint >= 80 } ?: steps.last()
        return metres / metresPerPoint to if (metres >= 1000) "${metres / 1000} KM" else "$metres M"
    }

    fun speed(): String = here?.takeIf { it.hasSpeed() && it.speed > 0.5f }?.let { "%.1f KM/H".format(Locale.US, it.speed * 3.6) } ?: ""
}
