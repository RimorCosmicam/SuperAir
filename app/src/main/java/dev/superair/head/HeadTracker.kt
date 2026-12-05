package dev.superair.head

import android.content.Context
import android.os.SystemClock
import android.util.Log
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import kotlin.math.abs
import kotlin.math.asin
import kotlin.math.atan2
import kotlin.math.exp
import kotlin.math.sqrt

/**
 * Head tracking, three degrees of freedom: the desk stays where it is in the room and the head
 * turns past it.
 *
 * The glasses' gyro is integrated a thousand times a second and the accelerometer slowly pulls the
 * result towards gravity, so pitch never drifts; yaw has nothing to pull it, so the gyro's bias is
 * learned whenever the head is still, which is what keeps yaw from creeping. A quick nod upwards
 * brings the desk back to wherever you are looking, gliding rather than jumping.
 *
 * The scene only ever moves sideways and up and down, never rolls: the panels are SurfaceViews,
 * and a SurfaceView follows a translated layer but not a rotated one. Heading and elevation are
 * taken against gravity, so a tilted head turns the desk no differently from a level one.
 */
object HeadTracker {
    private const val TAG = "SuperAirHead"

    /** Display pixels per radian: 1920 pixels across the Air's 40.6° (46° diagonal). */
    private const val PX_PER_RAD = 2595f

    /** From the composite's present to the middle of the glasses' 120 Hz scan-out. */
    private const val SCANOUT_NANOS = 4_000_000L

    /** Whether tracking is on: the setting. The desk eases to the middle when it is turned off. */
    var enabled by mutableStateOf(true)
        private set

    /** The scene's offset on the glasses, in display pixels, set by [frame]. */
    var x = 0f
        private set
    var y = 0f
        private set

    /** Told when tracking comes on, so the scene starts asking for [frame] again. */
    @Volatile var onActive: (() -> Unit)? = null

    private var prefs: android.content.SharedPreferences? = null
    private var imu: XrealImu? = null

    fun init(context: Context) {
        if (prefs != null) return
        val p = context.getSharedPreferences("head", Context.MODE_PRIVATE)
        prefs = p
        enabled = p.getBoolean("on", true)
        biasX = p.getFloat("bx", 0f); biasY = p.getFloat("by", 0f); biasZ = p.getFloat("bz", 0f)
        knownBias = p.contains("bx")
        imu = XrealImu(context.applicationContext, ::sample)
    }

    /** The glasses are in use: read the IMU, if tracking is on. */
    fun start(context: Context) {
        init(context)
        running = true
        resetAsked = true
        if (enabled) imu?.start()
    }

    fun stop() {
        running = false
        imu?.stop()
    }

    @Volatile private var running = false

    fun toggle() = setOn(!enabled)

    fun setOn(on: Boolean) {
        if (on == enabled) return
        enabled = on
        prefs?.edit()?.putBoolean("on", on)?.apply()
        if (on) {
            // As at the start: the fusion begins again, and the desk comes up wherever the head is.
            resetAsked = true
            recenterNow = true
            if (running) imu?.start()
        } else imu?.stop()
        onActive?.invoke()
        Log.i(TAG, "head tracking ${if (on) "on" else "off"}")
        dev.superair.remote.RemoteInput.stateChanged()
    }

    /**
     * The shortcut: holding Home on the cover or on the iPhone. Says on the glasses what it did,
     * since nothing else there changes the moment it is switched.
     */
    fun toggleFromShortcut() {
        toggle()
        val text = if (enabled) "Head tracking on" else "Head tracking off"
        dev.superair.Air.message = text
        android.os.Handler(android.os.Looper.getMainLooper()).postDelayed({
            if (dev.superair.Air.message == text) dev.superair.Air.message = null
        }, 1600)
    }

    /** Brings the desk to where you are looking, eased: a nod, or Home tapped twice. */
    fun recenter() { if (enabled) recenterAsked = true }

    // ------------------------------------------------------------------ fusion (IMU thread)

    // Orientation, body to world, as a quaternion. World: Y up; heading is arbitrary.
    private var qw = 1f; private var qx = 0f; private var qy = 0f; private var qz = 0f
    private var biasX = 0f; private var biasY = 0f; private var biasZ = 0f
    private var lastNanos = 0L
    private var samples = 0L
    private var stillSince = 0L
    private var axLp = 0f; private var ayLp = 0f; private var azLp = 0f
    private var gyroLp = 0f
    private var shakeLp = 0f
    private var savedBiasAt = 0L
    private var stillTotal = 0f
    private var knownBias = false

    // What the frame reads.
    @Volatile private var heading = 0f
    @Volatile private var elevation = 0f
    @Volatile private var headingRate = 0f
    @Volatile private var elevationRate = 0f
    @Volatile private var sampleNanos = 0L
    @Volatile private var settled = false

    @Volatile private var recenterNow = true
    @Volatile private var resetAsked = true
    @Volatile private var recenterAsked = false

    // Nod detection: elevation and heading every 10 ms over the last second.
    private class Mark(val t: Long, val e: Float, val h: Float)
    private val history = ArrayDeque<Mark>()
    private var nodCooldown = 0L
    @Volatile private var nodTarget: FloatArray? = null


    private fun sample(now: Long, gx0: Float, gy0: Float, gz0: Float, ax: Float, ay: Float, az: Float) {
        if (resetAsked) {
            resetAsked = false
            settled = false
            qw = 1f; qx = 0f; qy = 0f; qz = 0f
            samples = 0; lastNanos = 0L; stillSince = 0L
            headingRate = 0f; elevationRate = 0f
            history.clear(); nodCooldown = 0L
        }
        val dt = if (lastNanos == 0L) 0.001f else ((now - lastNanos) / 1e9f).coerceIn(0.0002f, 0.02f)
        lastNanos = now
        samples++

        // Stillness: the accelerometer steady near 1 g and the corrected gyro quiet, for a while.
        val norm = sqrt(ax * ax + ay * ay + az * az)
        val k = 1f - exp(-dt / 0.15f)
        axLp += (ax - axLp) * k; ayLp += (ay - ayLp) * k; azLp += (az - azLp) * k
        shakeLp += (abs(ax - axLp) + abs(ay - ayLp) + abs(az - azLp) - shakeLp) * (1f - exp(-dt / 0.05f))
        val shake = shakeLp
        val cx = gx0 - biasX; val cy = gy0 - biasY; val cz = gz0 - biasZ
        gyroLp += (sqrt(cx * cx + cy * cy + cz * cz) - gyroLp) * (1f - exp(-dt / 0.08f))
        // Learning fast at first only when there is no bias from before to start from.
        val learning = samples < 4000 && !knownBias
        val quiet = abs(norm - 1f) < 0.05f && shake < 0.03f &&
            gyroLp < (if (learning) 0.06f else 0.025f) // 3.4°/s while learning, 1.4°/s after
        if (!quiet) stillSince = now else if (stillSince == 0L) stillSince = now
        val still = quiet && now - stillSince > 300_000_000L
        if (still) {
            val tau = if (learning) 0.4f else 3f
            val b = 1f - exp(-dt / tau)
            biasX += (gx0 - biasX) * b; biasY += (gy0 - biasY) * b; biasZ += (gz0 - biasZ) * b
            stillTotal += dt
            // Kept between runs: the glasses are often put on before SuperAir starts, and a head
            // is rarely still enough to learn the bias from nothing.
            if (stillTotal > 2f && now - savedBiasAt > 10_000_000_000L) {
                savedBiasAt = now
                val x = biasX; val y = biasY; val z = biasZ
                prefs?.edit()?.putFloat("bx", x)?.putFloat("by", y)?.putFloat("bz", z)?.apply()
            }
        }

        var wx = gx0 - biasX; var wy = gy0 - biasY; var wz = gz0 - biasZ
        // Held still, the head is still: what little the gyro still reads is bias not yet learned
        // and tremor, and integrating it is how a desk creeps sideways. Gravity keeps pitch true.
        if (still && gyroLp < HOLD) { wx = 0f; wy = 0f; wz = 0f }

        // Gravity: pull the estimate's "up" towards the measured one, only when the reading is
        // gravity alone. Hard at first, to settle, then gently, so the accelerometer's noise and
        // the head's own accelerations never show.
        if (norm > 0.85f && norm < 1.15f) {
            val mx = ax / norm; val my = ay / norm; val mz = az / norm
            // World up (0,1,0) in the body frame: the second row of the rotation matrix.
            val vx = 2f * (qx * qy + qw * qz)
            val vy = 1f - 2f * (qx * qx + qz * qz)
            val vz = 2f * (qy * qz - qw * qx)
            val ex = my * vz - mz * vy
            val ey = mz * vx - mx * vz
            val ez = mx * vy - my * vx
            // A worn head is never quite unaccelerated, and every hundredth of a g reads as half a
            // degree of tilt: so the pull is slow enough that it never shows as movement.
            val gain = if (samples < 600) 20f else if (still) 0.15f else 0.04f
            wx += gain * ex; wy += gain * ey; wz += gain * ez
        }

        // q = q * exp(w dt / 2)
        val hx = wx * dt * 0.5f; val hy = wy * dt * 0.5f; val hz = wz * dt * 0.5f
        val nw = qw - qx * hx - qy * hy - qz * hz
        val nx = qx + qw * hx + qy * hz - qz * hy
        val ny = qy + qw * hy - qx * hz + qz * hx
        val nz = qz + qw * hz + qx * hy - qy * hx
        val n = 1f / sqrt(nw * nw + nx * nx + ny * ny + nz * nz)
        qw = nw * n; qx = nx * n; qy = ny * n; qz = nz * n

        // Forward (0,0,-1) in the world: minus the third column of the rotation matrix.
        val fx = -(2f * (qx * qz + qw * qy))
        val fy = -(2f * (qy * qz - qw * qx))
        val fz = -(1f - 2f * (qx * qx + qy * qy))
        val h = atan2(fx, -fz)
        val e = asin(fy.coerceIn(-1f, 1f))
        if (settled) {
            val r = 1f - exp(-dt / 0.012f)
            headingRate += (wrap(h - heading) / dt - headingRate) * r
            elevationRate += (wrap(e - elevation) / dt - elevationRate) * r
        }
        heading = h
        elevation = e
        sampleNanos = now
        if (!settled && samples >= 1500) settled = true
        if (settled) nod(now)

    }

    /**
     * A nod up: the head tips up by a few degrees and comes back, all within about a second. By
     * its shape, not by its speed, so a comfortable nod counts as well as a sharp one. A look up
     * that stays up is not one, nor is a turn to the side with some lift in it.
     */
    private fun nod(now: Long) {
        if (history.isNotEmpty() && now - history.last().t < 10_000_000L) return
        history.addLast(Mark(now, elevation * DEG, heading * DEG))
        while (now - history.first().t > 1_100_000_000L) history.removeFirst()
        if (now < nodCooldown || history.size < 20) return

        // The highest point, which must already be behind us.
        var top = 0
        for (i in history.indices) if (history[i].e > history[top].e) top = i
        val peak = history[top]
        if (now - peak.t < 60_000_000L || now - peak.t > 600_000_000L) return
        // The lowest point in the 450 ms before it: where the nod started.
        var low = top
        for (i in top downTo 0) {
            if (peak.t - history[i].t > 450_000_000L) break
            if (history[i].e < history[low].e) low = i
        }
        val base = history[low]
        val rise = peak.e - base.e
        val rising = (peak.t - base.t) / 1e9f
        val back = peak.e - history.last().e
        if (rise < 5f || rise > 35f || rising < 0.03f) return
        if (rise / rising < 22f) return // a slow look up
        if (back < rise * 0.6f) return // still up there
        // Little turning while it happened.
        var hMin = Float.MAX_VALUE; var hMax = -Float.MAX_VALUE
        for (i in low until history.size) {
            val d = wrap((history[i].h - base.h) / DEG) * DEG
            hMin = minOf(hMin, d); hMax = maxOf(hMax, d)
        }
        if (hMax - hMin > maxOf(8f, rise)) return

        nodCooldown = now + 900_000_000L
        history.clear()
        nodTarget = floatArrayOf(heading, elevation)
        Log.i(TAG, "nod: up %.1f° in %.0f ms, back %.1f°, recentering".format(rise, rising * 1000, back))
    }

    // ------------------------------------------------------------------ the frame (main thread)

    private var centerHeading = 0f
    private var centerElevation = 0f
    private var easeFrom: FloatArray? = null
    private var easing = false
    private var easeStart = 0L
    private var amount = 0f
    private var lastFrame = 0L
    private var shownX = 0f
    private var shownY = 0f

    /** True while the scene has to be redrawn each frame. */
    val active: Boolean get() = enabled || amount > 0f

    /**
     * Called once a vsync with the vsync's time and when SurfaceFlinger expects to show what is
     * set now, both on System.nanoTime's clock; sets [x] and [y].
     */
    fun frame(frameNanos: Long, presentNanos: Long) {
        // The samples are stamped with elapsedRealtime.
        val presentAt = SystemClock.elapsedRealtimeNanos() + (presentNanos - System.nanoTime())
        val dt = if (lastFrame == 0L) 0.016f else ((frameNanos - lastFrame) / 1e9f).coerceIn(0f, 0.1f)
        lastFrame = frameNanos
        val live = enabled && settled && imu?.streaming == true
        amount = if (live) (amount + dt / 0.35f).coerceAtMost(1f) else (amount - dt / 0.45f).coerceAtLeast(0f)

        // Ahead to when this frame is on the glasses, along the current turn. A head held still
        // still sways a few degrees a second, and shown late that sway is the desk wobbling in
        // the room: so all of it is predicted, short of the gyro's own noise floor.
        val speed = sqrt(headingRate * headingRate + elevationRate * elevationRate) * DEG
        val gate = smooth(((speed - 0.8f) / 4f).coerceIn(0f, 1f))
        val ahead = ((presentAt - sampleNanos + SCANOUT_NANOS) / 1e9f).coerceIn(0f, 0.045f) * gate
        val h = heading + headingRate * ahead
        val e = elevation + elevationRate * ahead

        if (recenterNow || !live && amount == 0f) {
            recenterNow = false; easing = false
            centerHeading = heading; centerElevation = elevation
        }
        if (recenterAsked || nodTarget != null) {
            recenterAsked = false; nodTarget = null
            easeFrom = floatArrayOf(centerHeading, centerElevation); easing = true; easeStart = frameNanos
        }
        val from = easeFrom
        if (easing && from != null) {
            // Towards wherever the head is now, not where it was when the nod began: the head is
            // still settling as the desk comes, and the desk lands where it settles.
            val p = ((frameNanos - easeStart) / 1e9f / EASE_SECONDS).coerceIn(0f, 1f)
            val s = if (p < 0.5f) 4f * p * p * p else 1f - (-2f * p + 2f).let { it * it * it } / 2f
            centerHeading = from[0] + wrap(heading - from[0]) * s
            centerElevation = from[1] + (elevation - from[1]) * s
            if (p >= 1f) easing = false
        }

        val tx = -wrap(h - centerHeading) * PX_PER_RAD * smooth(amount)
        val ty = (e - centerElevation) * PX_PER_RAD * smooth(amount)
        // Whole pixels, and a pixel's change only once the head has moved most of a pixel past
        // it: a desk sitting on a pixel boundary must not flicker between the two.
        if (abs(tx - shownX) > 0.8f) shownX = kotlin.math.round(tx)
        if (abs(ty - shownY) > 0.8f) shownY = kotlin.math.round(ty)
        x = shownX
        y = shownY
    }

    private const val EASE_SECONDS = 0.55f
    /** Below this, held still, the head is taken as not turning at all: 0.6°/s. */
    private const val HOLD = 0.0105f
    private const val DEG = (180.0 / Math.PI).toFloat()

    private fun smooth(t: Float) = t * t * (3f - 2f * t)

    private fun wrap(a: Float): Float {
        var v = a
        while (v > Math.PI) v -= (2 * Math.PI).toFloat()
        while (v < -Math.PI) v += (2 * Math.PI).toFloat()
        return v
    }
}
