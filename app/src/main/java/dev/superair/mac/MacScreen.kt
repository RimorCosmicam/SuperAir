package dev.superair.mac

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioDeviceInfo
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioTrack
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaFormat
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.util.Base64
import android.util.Log
import android.view.Surface
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.graphics.asImageBitmap
import dev.superair.Air
import dev.superair.AppEntry
import dev.superair.PanelState
import dev.superair.Place
import dev.superair.glasses.Battery
import dev.superair.remote.RemoteInput
import dev.superair.remote.RemoteServer
import org.json.JSONObject
import java.io.DataInputStream
import java.io.DataOutputStream
import java.net.ServerSocket
import java.net.Socket
import java.nio.ByteBuffer
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.concurrent.Executors
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import javax.crypto.Cipher
import javax.crypto.Mac
import javax.crypto.spec.IvParameterSpec
import javax.crypto.spec.SecretKeySpec
import kotlin.concurrent.thread

/**
 * The MacBook on the glasses: one panel on the desk whose pixels come from a Mac over Wi-Fi.
 *
 * SuperAir on the Mac is a menu-bar icon. It makes a display of its own, captures it, encodes it
 * as H.264 and sends it here, where it is decoded straight into the panel's surface, the same
 * surface an Android app would draw into. The panel's size goes back the other way, and the Mac
 * sets its display to exactly those pixels, so the Mac is never scaled either. The cursor and the
 * keyboard go back too: over the Mac panel, the cover's touchpad is the Mac's trackpad.
 *
 * The Mac pairs with the same link as the iPhone (it pastes it), answers the same challenge, and
 * everything after is sealed with ChaCha20-Poly1305: a Mac's screen holds as much as its keyboard.
 *
 * Framing, both ways: a 4-byte big-endian length, then the bytes. The challenge is plain JSON;
 * after it each frame is sealed, and its first byte says what it is: 'J' JSON, 'V' video.
 */
object MacScreen {
    const val PKG = "dev.superair.mac"
    /** The iPhone remote is on 47826; the Mac on the next port. */
    const val PORT = 47827
    const val SERVICE = "_superairmac._tcp."
    private const val TAG = "SuperAirMac"

    val entry = AppEntry("MacBook", PKG, "")
    /** A window of the Mac's: its id is the entry's activity. */
    const val WINDOW_PKG = "dev.superair.mac.window"

    /** The Mac's name while it is connected. */
    var peer: String? by mutableStateOf(null)
        private set

    /** The panel is up and no picture has come yet. */
    var waiting: Boolean by mutableStateOf(false)
        private set
    /** What the Mac says stands in the way (a permission to give), shown on its panel. */
    var note: String? by mutableStateOf(null)
        private set

    /** The Mac is on the glasses. */
    val shown: Boolean get() = panel() != null

    /** Home's Mac tool: the Mac onto the desk, or off it. Its display on the Mac stays either way. */
    fun toggle() {
        val panel = panel()
        if (panel != null) { Air.close(panel); return }
        open()
    }

    /** The fewest cells the Mac's panel takes: below this a Mac's screen is too cramped to use. */
    val SMALLEST = 2 to 2

    /**
     * Where it was last, or four columns by three in the middle: a column free on each side for
     * apps beside it.
     */
    private fun open() {
        if (panel() != null) return
        val panel = Air.open(entry, listOf(4 to 3, 3 to 3, 2 to 3, 2 to 2), lastPlace ?: Place(1, 0, 4, 3)) ?: return
        Air.focus(panel)
        waiting = true
        note = null
    }

    /** The Mac's screen, or one of its windows. */
    fun owns(panel: PanelState) = panel.app.pkg == PKG || panel.app.pkg == WINDOW_PKG
    fun isScreen(panel: PanelState) = panel.app.pkg == PKG
    private fun windowOf(panel: PanelState): Int? = if (panel.app.pkg == WINDOW_PKG) panel.app.activity.toIntOrNull() else null
    private fun windowPanel(id: Int) = Air.panels.firstOrNull { windowOf(it) == id }

    // ------------------------------------------------------------------ the Mac's windows

    /** A window on the Mac, as it lists them. */
    data class Window(val id: Int, val app: String, val title: String, val bundle: String)

    /** The Mac's windows, as it last listed them, while the list is open on Home. */
    var windows: List<Window> by mutableStateOf(emptyList())
        private set
    /** Its apps' icons, by bundle id. */
    val icons = androidx.compose.runtime.mutableStateMapOf<String, androidx.compose.ui.graphics.ImageBitmap>()
    /** The list of the Mac's windows is open on Home. */
    var picking: Boolean by mutableStateOf(false)
    /** Asked for, not yet come. */
    var listing: Boolean by mutableStateOf(false)
        private set

    /** Home's windows tool: the list of the Mac's windows, fresh from the Mac. */
    fun pickWindow() {
        dev.superair.widgets.Widgets.picking = false
        picking = true
        listing = true
        send(JSONObject().put("t", "windows"))
    }

    /** A window onto the desk, an app of its own; one already there is brought forward instead. */
    fun openWindow(window: Window) {
        picking = false
        windowPanel(window.id)?.let { Air.focus(it); Air.launcherOpen = false; return }
        val label = window.title.ifEmpty { window.app }
        val panel = Air.open(AppEntry(label, WINDOW_PKG, window.id.toString()), listOf(3 to 3, 2 to 3, 2 to 2, 1 to 1)) ?: return
        Air.focus(panel)
        bundles[window.id] = window.bundle
    }

    /** Which app each open window is, for its icon on the cover. */
    private val bundles = HashMap<Int, String>()
    fun iconOf(panel: PanelState) = bundleOf(panel)?.let { icons[it] }
    fun bundleOf(panel: PanelState) = windowOf(panel)?.let { bundles[it] }

    private fun listed(message: JSONObject) {
        message.optJSONObject("icons")?.let { icons ->
            for (bundle in icons.keys()) {
                val bytes = runCatching { Base64.decode(icons.getString(bundle), Base64.DEFAULT) }.getOrNull() ?: continue
                android.graphics.BitmapFactory.decodeByteArray(bytes, 0, bytes.size)?.let {
                    this.icons[bundle] = it.asImageBitmap()
                }
            }
        }
        val list = message.optJSONArray("list") ?: org.json.JSONArray()
        windows = (0 until list.length()).mapNotNull { i ->
            val w = list.optJSONObject(i) ?: return@mapNotNull null
            Window(w.optInt("id"), w.optString("app"), w.optString("title"), w.optString("bundle"))
        }
        listing = false
    }

    /** Each window panel's decoder and the size it asked for, by window id. */
    private val windowDecoders = java.util.concurrent.ConcurrentHashMap<Int, Decoder>()
    private val windowSizes = HashMap<Int, Pair<Int, Int>>()

    private fun windowDecoder(id: Int) = windowDecoders.getOrPut(id) { Decoder(id) }

    // ------------------------------------------------------------------ which window input is for

    /** The window the next input is for, or 0 for the Mac's screen. */
    @Volatile private var aimed = 0

    /** Input is about to go to this panel: the Mac's screen, or one of its windows. */
    fun aim(panel: PanelState) { aimed = windowOf(panel) ?: 0 }

    private fun aimedAt(message: JSONObject): JSONObject = if (aimed != 0) message.put("win", aimed) else message
    private fun panel(): PanelState? = Air.panels.firstOrNull(::isScreen)

    private val main = Handler(Looper.getMainLooper())
    private val out = Executors.newSingleThreadExecutor()
    private val random = SecureRandom()
    private var app: Context? = null
    @Volatile private var server: ServerSocket? = null
    @Volatile private var client: Socket? = null
    @Volatile private var link: Link? = null
    private var registration: NsdManager.RegistrationListener? = null

    /** Where the Mac's panel was, so it comes back to the same cells after a reconnect. */
    private var lastPlace: Place? = null
    /** The panel's surface size, asked for again when the Mac comes back. */
    private var lastSize: Pair<Int, Int>? = null
    /** Set while the Mac itself is taking its panel away, so closing it is not echoed back. */
    private var closingForMac = false
    private var watchingBattery = false

    // ------------------------------------------------------------------ the server

    fun start(context: Context) {
        app = context.applicationContext
        if (lastPlace == null) lastPlace = prefs()?.getString("place", null)?.split(",")?.mapNotNull { it.toIntOrNull() }
            ?.takeIf { it.size == 4 }?.let { Place(it[0], it[1], it[2], it[3]) }
        // The Flip's battery, under the glasses in the Mac's menu bar.
        Battery.start(context)
        if (!watchingBattery) { watchingBattery = true; Battery.watch { sendBattery() } }
        if (server != null) return
        thread(name = "mac-server", isDaemon = true) {
            val socket = runCatching { ServerSocket(PORT) }.getOrNull() ?: return@thread
            server = socket
            main.post { advertise() }
            while (!socket.isClosed) {
                val s = runCatching { socket.accept() }.getOrNull() ?: break
                thread(name = "mac-peer", isDaemon = true) { serve(s) }
            }
        }
    }

    fun stop() {
        registration?.let { l -> runCatching { app?.getSystemService(NsdManager::class.java)?.unregisterService(l) } }
        registration = null
        runCatching { client?.close() }
        runCatching { server?.close() }
        server = null
    }

    private fun serve(s: Socket) {
        val previous = client
        try {
            s.tcpNoDelay = true
            s.keepAlive = true
            s.soTimeout = 10_000
            s.receiveBufferSize = 1 shl 20
            val input = DataInputStream(s.getInputStream().buffered(1 shl 16))
            val output = DataOutputStream(s.getOutputStream().buffered(1 shl 14))
            val nonce = ByteArray(16).also(random::nextBytes)
            writeFrame(output, JSONObject().put("t", "hello").put("v", 1).put("id", RemoteServer.id)
                .put("name", Build.MODEL).put("nonce", b64(nonce)).toString().toByteArray())

            val auth = JSONObject(String(readFrame(input) ?: return))
            val secret = RemoteServer.pairingKey
            val given = runCatching { Base64.decode(auth.optString("mac"), Base64.NO_WRAP) }.getOrNull() ?: ByteArray(0)
            val theirs = runCatching { Base64.decode(auth.optString("nonce"), Base64.NO_WRAP) }.getOrNull() ?: ByteArray(0)
            if (auth.optString("t") != "auth" || theirs.size != 16 || !MessageDigest.isEqual(hmac(secret, nonce), given)) {
                Log.w(TAG, "a Mac without the key tried to connect")
                return
            }
            val salt = nonce + theirs
            val l = Link(input, output, send = hkdf(secret, salt, "superair mac s2c"),
                receive = hkdf(secret, salt, "superair mac c2s"))

            // One Mac at a time: the newest wins.
            runCatching { previous?.close() }
            s.soTimeout = 0
            client = s
            link = l
            val name = auth.optString("name").ifEmpty { "Mac" }
            main.post { peer = name }
            Log.i(TAG, "$name connected")
            send(JSONObject().put("t", "welcome").put("name", Build.MODEL))
            main.post { sendBattery() }
            // The panel stayed up while the Mac was away: ask for its picture again.
            main.post {
                val size = lastSize
                if (panel() != null && size != null) {
                    waiting = true
                    decoder.restart()
                    send(want(size.first, size.second))
                }
                // And each window's.
                for ((id, s) in windowSizes) {
                    if (windowPanel(id) == null) continue
                    windowDecoders[id]?.restart()
                    send(JSONObject().put("t", "window").put("id", id).put("w", s.first).put("h", s.second))
                }
            }

            while (true) {
                val frame = l.read() ?: break
                if (frame.isEmpty()) continue
                when (frame[0]) {
                    'J'.code.toByte() -> {
                        val message = runCatching { JSONObject(String(frame, 1, frame.size - 1)) }.getOrNull() ?: continue
                        main.post { handle(message) }
                    }
                    'V'.code.toByte() -> decoder.frame(frame)
                    'W'.code.toByte() -> if (frame.size > 5) {
                        val id = ByteBuffer.wrap(frame, 1, 4).int
                        windowDecoders[id]?.frame(frame.copyOfRange(5, frame.size))
                    }
                    'A'.code.toByte() -> sound.frame(frame)
                }
            }
        } catch (e: Exception) {
            Log.i(TAG, "connection ended: ${e.message}")
        } finally {
            runCatching { s.close() }
            if (client === s) {
                client = null
                link = null
                RemoteInput.macGone()
                sound.stop()
                main.post { micOff() }
                main.post {
                    peer = null
                    // The Mac went away. Its panel stays, saying so, and fills again when it is back.
                    if (panel() != null) { waiting = true; note = null }
                }
            }
        }
    }

    private fun handle(message: JSONObject) {
        when (message.optString("t")) {
            "show" -> open()
            "hide" -> panel()?.let { closingForMac = true; Air.close(it); closingForMac = false }
            "status" -> note = message.optString("text").ifEmpty { null }
            "windows" -> listed(message)
            "gone" -> windowPanel(message.optInt("id"))?.let { closingForMac = true; Air.close(it); closingForMac = false }
            "mic" -> if (message.optBoolean("on")) micOn() else micOff()
            // The menu-bar desk: open or shut, and what is done on it, as the iPhone's miniature.
            "desk" -> RemoteInput.macDesk(message.optBoolean("on"))
            "action", "panel", "home", "widget" -> RemoteInput.handle(message)
            // Typing into Home's search, only while it is open: anything else would go to a panel.
            "text", "key" -> if (dev.superair.glasses.Home.searching) RemoteInput.handle(message)
            "icons" -> RemoteInput.macRounds(message.optJSONArray("pkgs"))
            // The menu's Screenshot of the Glasses: what they show now, back to the Mac as a PNG.
            "shot" -> shot()
            // Its Mac App circle: the window in front on the Mac onto the glasses, or off them.
            "toggleWindow" -> {
                val id = message.optInt("id")
                message.optString("icon").takeIf { it.isNotEmpty() }?.let { icon ->
                    val bytes = runCatching { Base64.decode(icon, Base64.DEFAULT) }.getOrNull()
                    bytes?.let { android.graphics.BitmapFactory.decodeByteArray(it, 0, it.size) }
                        ?.let { icons[message.optString("bundle")] = it.asImageBitmap() }
                }
                val open = windowPanel(id)
                if (open != null) Air.close(open)
                else openWindow(Window(id, message.optString("app"), message.optString("title"), message.optString("bundle")))
                RemoteInput.stateChanged()
            }
        }
    }

    private fun shot() {
        val host = Air.host ?: return send(JSONObject().put("t", "shot").put("error", "SuperAir is not running on the Flip"))
        Thread {
            val png = runCatching {
                val (read, write) = android.os.ParcelFileDescriptor.createPipe()
                host.glassesShot(write)
                write.close()
                android.os.ParcelFileDescriptor.AutoCloseInputStream(read).use { it.readBytes() }
            }.getOrNull()
            send(if (png == null || png.isEmpty()) JSONObject().put("t", "shot").put("error", "The glasses are not plugged in")
                else JSONObject().put("t", "shot").put("png", Base64.encodeToString(png, Base64.NO_WRAP)))
        }.start()
    }

    /** The menu-bar desk's state, or an icon for it. */
    fun desk(message: JSONObject) = send(message)

    /** The ids of the Mac's windows on the glasses, every page. */
    fun openWindows(): List<Int> = Air.panels.mapNotNull(::windowOf)

    private fun sendBattery() {
        if (Battery.level >= 0) send(JSONObject().put("t", "battery").put("level", Battery.level).put("charging", Battery.charging))
    }

    /** One message to the Mac, if one is connected. */
    private fun send(message: JSONObject) {
        val l = link ?: return
        out.execute {
            runCatching { l.write(byteArrayOf('J'.code.toByte()) + message.toString().toByteArray()) }
                .onFailure { runCatching { client?.close() } }
        }
    }

    // ------------------------------------------------------------------ the panel

    /**
     * The panel's surface exists or changed size: decode into it, and ask the Mac for its pixels.
     * Every size the panel could take goes along, so the Mac's display is made once with all of
     * them and a resize only switches between them, as a monitor changes resolution: remaking the
     * display would send its windows back to the MacBook's own screen.
     */
    fun surface(panel: PanelState, surface: Surface, width: Int, height: Int) {
        windowOf(panel)?.let { id ->
            windowSizes[id] = width to height
            windowDecoder(id).attach(surface)
            send(JSONObject().put("t", "window").put("id", id).put("w", width).put("h", height))
            return
        }
        remember(panel.place)
        lastSize = width to height
        decoder.attach(surface)
        send(want(width, height))
    }

    private fun want(width: Int, height: Int): JSONObject {
        val sizes = org.json.JSONArray()
        for (x in SMALLEST.first..dev.superair.Grid.COLUMNS) for (y in SMALLEST.second..dev.superair.Grid.ROWS) {
            val r = Air.grid.bounds(Place(0, 0, x, y))
            sizes.put(org.json.JSONArray().put(r.width).put(r.height))
        }
        // And fullscreen: the whole canvas.
        sizes.put(org.json.JSONArray().put(Air.canvas.first).put(Air.canvas.second))
        return JSONObject().put("t", "want").put("w", width).put("h", height).put("sizes", sizes)
    }

    private fun prefs() = app?.getSharedPreferences("mac", Context.MODE_PRIVATE)

    private fun remember(place: Place) {
        lastPlace = place
        prefs()?.edit()?.putString("place", "${place.column},${place.row},${place.spanX},${place.spanY}")?.apply()
    }

    fun surfaceGone(panel: PanelState) {
        val id = windowOf(panel)
        if (id != null) windowDecoders[id]?.detach() else decoder.detach()
    }

    /** The panel was closed on the glasses or the cover: the Mac stops sending, its display stays. */
    fun closed(panel: PanelState) {
        windowOf(panel)?.let { id ->
            windowSizes.remove(id)
            bundles.remove(id)
            windowDecoders.remove(id)?.dispose()
            if (!closingForMac) send(JSONObject().put("t", "unwindow").put("id", id))
            return
        }
        remember(panel.place)
        lastSize = null
        waiting = false
        note = null
        decoder.detach()
        if (!closingForMac) send(JSONObject().put("t", "closed"))
    }

    // ------------------------------------------------------------------ input, in the panel's 0..1

    fun mouse(phase: String, x: Float, y: Float) =
        send(aimedAt(JSONObject().put("t", "mouse").put("p", phase).put("x", x.toDouble()).put("y", y.toDouble())))

    fun rightClick(x: Float, y: Float) =
        send(aimedAt(JSONObject().put("t", "right").put("x", x.toDouble()).put("y", y.toDouble())))

    fun scroll(x: Float, y: Float, dx: Float, dy: Float) =
        send(aimedAt(JSONObject().put("t", "scroll").put("x", x.toDouble()).put("y", y.toDouble())
            .put("dx", dx.toDouble()).put("dy", dy.toDouble())))

    fun text(text: String) = send(aimedAt(JSONObject().put("t", "text").put("s", text)))

    /** An Android key code and meta state; the Mac maps them to its own. */
    fun key(code: Int, meta: Int) = send(aimedAt(JSONObject().put("t", "key").put("code", code).put("meta", meta)))

    // ------------------------------------------------------------------ the decoder

    private val decoder = Decoder()

    /**
     * H.264 into the panel's surface. MediaCodec in its asynchronous mode: free input buffers wait
     * in a queue for the socket's thread, and every decoded frame is shown the moment it is out.
     * A new surface or a new size (the Mac changed its display) makes a new codec, which then
     * waits for a key frame; the Mac is asked for one.
     */
    private val sound = Sound()

    // ------------------------------------------------------------------ the glasses' microphone

    /** The pipe the shell host records the glasses' microphone into, while the Mac wants it. */
    private var micPipe: android.os.ParcelFileDescriptor? = null

    /**
     * Something on the Mac records from "SuperAir Glasses Mic": the shell host records the
     * glasses' microphone (it may, folded and in the background, where the app may not) into a
     * pipe, and each hundredth of a second goes to the Mac as an 'M' frame: 'M', the rate, then
     * 16-bit mono.
     */
    private fun micOn() {
        if (micPipe != null) return
        val host = Air.host ?: return
        val (read, write) = android.os.ParcelFileDescriptor.createPipe()
        runCatching { host.openMic(write, MIC_RATE) }.onFailure {
            Log.w(TAG, "no mic", it); read.close(); write.close(); return
        }
        write.close()
        micPipe = read
        thread(name = "mac-mic", isDaemon = true) {
            val head = ByteBuffer.allocate(5).put('M'.code.toByte()).putInt(MIC_RATE).array()
            // Forty milliseconds a frame: a quarter as many packets as a hundredth of a second each,
            // so the radio rests between them. The Mac's driver plays it out of a 60 ms cushion.
            val chunk = ByteArray(MIC_RATE / 25 * 2)
            runCatching {
                android.os.ParcelFileDescriptor.AutoCloseInputStream(read).use { input ->
                    while (true) {
                        var got = 0
                        while (got < chunk.size) {
                            val n = input.read(chunk, got, chunk.size - got)
                            if (n < 0) return@use
                            got += n
                        }
                        val l = link ?: return@use
                        val frame = head + chunk
                        out.execute { runCatching { l.write(frame) } }
                    }
                }
            }
            main.post { if (micPipe === read) micPipe = null }
        }
        Log.i(TAG, "the Mac is listening to the glasses")
    }

    private fun micOff() {
        val pipe = micPipe ?: return
        micPipe = null
        runCatching { Air.host?.closeMic() }
        runCatching { pipe.close() }
    }

    private const val MIC_RATE = 48_000

    /**
     * The Mac's sound, played on the glasses (a USB audio device while they are plugged in): the
     * glasses as the Mac's headphones.
     *
     * Each 'A' frame is channels, sample rate and 16-bit PCM, up to 40 ms of it. A
     * thread writes them to an AudioTrack after a short cushion against Wi-Fi's unevenness; if the
     * sound ever falls further behind than that, the oldest is dropped, so it stays with the picture.
     */
    private class Sound {
        private val queue = LinkedBlockingQueue<ByteArray>()
        private val queued = java.util.concurrent.atomic.AtomicInteger()
        @Volatile private var format = 0 to 0
        private var track: AudioTrack? = null
        private var player: Thread? = null

        fun frame(frame: ByteArray) {
            if (frame.size < 7) return
            val b = ByteBuffer.wrap(frame)
            b.get()
            val channels = b.get().toInt().coerceIn(1, 2)
            val rate = b.int
            if (rate !in 8_000..192_000) return
            val pcm = frame.copyOfRange(6, frame.size)
            synchronized(this) {
                if (format != channels to rate || player == null) start(channels, rate)
            }
            queue.offer(pcm)
            queued.addAndGet(pcm.size)
            // More than about 200 ms waiting: drop from the front.
            val most = rate * channels * 2 * 200 / 1000
            while (queued.get() > most) queue.poll()?.let { queued.addAndGet(-it.size) } ?: break
        }

        @Synchronized private fun start(channels: Int, rate: Int) {
            stop()
            format = channels to rate
            val mask = if (channels == 2) AudioFormat.CHANNEL_OUT_STEREO else AudioFormat.CHANNEL_OUT_MONO
            val min = AudioTrack.getMinBufferSize(rate, mask, AudioFormat.ENCODING_PCM_16BIT)
            val t = runCatching {
                AudioTrack.Builder()
                    .setAudioAttributes(AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA)
                        .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC).build())
                    .setAudioFormat(AudioFormat.Builder().setSampleRate(rate).setChannelMask(mask)
                        .setEncoding(AudioFormat.ENCODING_PCM_16BIT).build())
                    .setBufferSizeInBytes(maxOf(min * 2, rate * channels * 2 / 25))
                    // Not the low-latency path: it keeps the audio hardware at its busiest, and the
                    // 60 ms cushion is longer than what the ordinary one adds.
                    .setPerformanceMode(AudioTrack.PERFORMANCE_MODE_NONE)
                    .setTransferMode(AudioTrack.MODE_STREAM)
                    .build()
            }.getOrElse { Log.w(TAG, "no audio track", it); return }
            glasses()?.let { t.setPreferredDevice(it) }
            track = t
            // About 60 ms gathered before it starts, a frame and a half of the Mac's 40 ms ones:
            // enough for Wi-Fi's unevenness, not enough to hear.
            val cushion = rate * channels * 2 * 60 / 1000
            player = thread(name = "mac-sound", isDaemon = true) {
                Thread.currentThread().priority = Thread.MAX_PRIORITY
                try {
                    while (queued.get() < cushion) Thread.sleep(5)
                    t.play()
                    Log.i(TAG, "playing the Mac's sound, ${rate} Hz ${channels} ch")
                    while (true) {
                        val pcm = queue.take()
                        queued.addAndGet(-pcm.size)
                        if (t.write(pcm, 0, pcm.size) < 0) break
                    }
                } catch (_: InterruptedException) {
                } catch (e: Exception) {
                    Log.w(TAG, "sound stopped", e)
                }
            }
        }

        /** The glasses' own speakers, if they are a USB audio device here. */
        private fun glasses(): AudioDeviceInfo? {
            val audio = app?.getSystemService(AudioManager::class.java) ?: return null
            return audio.getDevices(AudioManager.GET_DEVICES_OUTPUTS).firstOrNull {
                it.type == AudioDeviceInfo.TYPE_USB_HEADSET || it.type == AudioDeviceInfo.TYPE_USB_DEVICE
            }
        }

        @Synchronized fun stop() {
            player?.interrupt()
            player = null
            track?.let { runCatching { it.pause(); it.flush(); it.release() } }
            track = null
            queue.clear()
            queued.set(0)
            format = 0 to 0
        }
    }

    /** One picture's decoder: the Mac's screen (window 0), or one of its windows. */
    private class Decoder(private val window: Int = 0) {
        private val thread = HandlerThread("mac-decoder").also { it.start() }
        private val handler = Handler(thread.looper)
        /** Input buffers the codec has handed over, each with the codec's generation: a buffer from
         *  a codec since released must never reach the next one. */
        private val free = LinkedBlockingQueue<Long>()
        @Volatile private var generation = 0
        @Volatile private var codec: MediaCodec? = null
        @Volatile private var surface: Surface? = null
        private var size = 0 to 0
        private var sps: ByteArray? = null
        @Volatile private var waitingForKey = true

        @Synchronized fun attach(next: Surface) {
            if (next === surface && codec != null) return
            val running = codec
            if (running != null && surface != null) {
                // Same stream, a new surface: hand it over without starting again.
                if (runCatching { running.setOutputSurface(next) }.isSuccess) { surface = next; return }
            }
            release()
            surface = next
            askForKey()
        }

        /** The Mac came back: whatever it sends starts from its next key frame. */
        @Synchronized fun restart() {
            val target = surface ?: return
            release()
            surface = target
        }

        @Synchronized fun detach() {
            release()
            surface = null
        }

        /** Done with for good: its window's panel was closed. */
        fun dispose() {
            detach()
            thread.quitSafely()
        }

        /** One 'V' frame: flags, width, height, presentation time, then Annex B. */
        fun frame(frame: ByteArray) {
            if (frame.size < 14) return
            val b = ByteBuffer.wrap(frame)
            b.get()
            val key = b.get().toInt() and 1 == 1
            val w = b.short.toInt() and 0xFFFF
            val h = b.short.toInt() and 0xFFFF
            val pts = b.long
            val data = frame.copyOfRange(b.position(), frame.size)
            synchronized(this) {
                if (key) {
                    val newSps = nal(data, 7)
                    if (codec == null || w to h != size || !newSps.contentEquals(sps)) {
                        if (!start(w, h, data)) return
                    }
                    waitingForKey = false
                } else if (waitingForKey || codec == null) return
            }
            val c = codec ?: return
            var index = -1
            while (index < 0) {
                val tagged = free.poll(200, TimeUnit.MILLISECONDS) ?: run { askForKey(); return }
                if ((tagged ushr 32).toInt() == generation && codec === c) index = tagged.toInt()
            }
            runCatching {
                val buffer = c.getInputBuffer(index) ?: return
                buffer.clear()
                buffer.put(data)
                c.queueInputBuffer(index, 0, data.size, pts, if (key) MediaCodec.BUFFER_FLAG_KEY_FRAME else 0)
            }.onFailure { Log.w(TAG, "queue failed", it); synchronized(this) { release() }; askForKey() }
        }

        private fun start(w: Int, h: Int, keyFrame: ByteArray): Boolean {
            val target = surface ?: return false
            val spsNal = nal(keyFrame, 7) ?: return false
            val ppsNal = nal(keyFrame, 8) ?: return false
            release()
            val format = MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_AVC, w, h).apply {
                setByteBuffer("csd-0", ByteBuffer.wrap(START + spsNal))
                setByteBuffer("csd-1", ByteBuffer.wrap(START + ppsNal))
                setInteger(MediaFormat.KEY_LOW_LATENCY, 1)
                setInteger(MediaFormat.KEY_PRIORITY, 0)
                setInteger(MediaFormat.KEY_COLOR_FORMAT, MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface)
            }
            val mine = ++generation
            return runCatching {
                val c = MediaCodec.createDecoderByType(MediaFormat.MIMETYPE_VIDEO_AVC)
                c.setCallback(object : MediaCodec.Callback() {
                    override fun onInputBufferAvailable(codec: MediaCodec, index: Int) {
                        if (mine == generation) free.offer((mine.toLong() shl 32) or index.toLong())
                    }
                    override fun onOutputBufferAvailable(codec: MediaCodec, index: Int, info: MediaCodec.BufferInfo) {
                        runCatching { codec.releaseOutputBuffer(index, true) }
                        if (window == 0 && waiting) main.post { waiting = false }
                    }
                    override fun onError(codec: MediaCodec, e: MediaCodec.CodecException) {
                        Log.w(TAG, "decoder error", e)
                        askForKey()
                    }
                    override fun onOutputFormatChanged(codec: MediaCodec, format: MediaFormat) = Unit
                }, handler)
                c.configure(format, target, null, 0)
                c.setVideoScalingMode(MediaCodec.VIDEO_SCALING_MODE_SCALE_TO_FIT)
                c.start()
                codec = c
                size = w to h
                sps = spsNal
                Log.i(TAG, "decoding ${w}x$h")
                true
            }.getOrElse { Log.w(TAG, "could not start the decoder", it); false }
        }

        private fun release() {
            val c = codec ?: return
            codec = null
            sps = null
            waitingForKey = true
            generation++
            free.clear()
            runCatching { c.stop() }
            runCatching { c.release() }
        }

        private fun askForKey() = send(JSONObject().put("t", "keyframe").apply { if (window != 0) put("win", window) })

        companion object {
            val START = byteArrayOf(0, 0, 0, 1)

            /** The first NAL unit of this type in Annex B, without its start code. */
            fun nal(data: ByteArray, type: Int): ByteArray? {
                var i = 0
                var start = -1
                while (i + 3 <= data.size) {
                    val code = if (data[i] == 0.toByte() && data[i + 1] == 0.toByte() && data[i + 2] == 1.toByte()) 3
                    else if (i + 4 <= data.size && data[i] == 0.toByte() && data[i + 1] == 0.toByte() &&
                        data[i + 2] == 0.toByte() && data[i + 3] == 1.toByte()) 4 else 0
                    if (code > 0) {
                        if (start >= 0) return data.copyOfRange(start, i)
                        val at = i + code
                        if (at < data.size && (data[at].toInt() and 0x1F) == type) start = at
                        i = at
                    } else i++
                }
                return if (start >= 0) data.copyOfRange(start, data.size) else null
            }
        }
    }

    // ------------------------------------------------------------------ the sealed frames

    private class Link(
        private val input: DataInputStream,
        private val output: DataOutputStream,
        private val send: ByteArray,
        private val receive: ByteArray,
    ) {
        private var sent = 0L
        private var received = 0L

        @Synchronized fun write(bytes: ByteArray) {
            writeFrame(output, cipher(Cipher.ENCRYPT_MODE, send, sent++).doFinal(bytes))
        }

        fun read(): ByteArray? {
            val sealed = readFrame(input) ?: return null
            return cipher(Cipher.DECRYPT_MODE, receive, received++).doFinal(sealed)
        }

        private fun cipher(mode: Int, key: ByteArray, counter: Long): Cipher {
            val nonce = ByteArray(12)
            for (i in 0 until 8) nonce[4 + i] = (counter ushr (56 - 8 * i)).toByte()
            return Cipher.getInstance("ChaCha20/Poly1305/NoPadding").apply {
                init(mode, SecretKeySpec(key, "ChaCha20"), IvParameterSpec(nonce))
            }
        }
    }

    private fun writeFrame(output: DataOutputStream, bytes: ByteArray) {
        output.writeInt(bytes.size)
        output.write(bytes)
        output.flush()
    }

    /** One frame, or null at the end. Over 16 MB is not a frame: the connection is wrong. */
    private fun readFrame(input: DataInputStream): ByteArray? {
        val size = runCatching { input.readInt() }.getOrNull() ?: return null
        if (size < 0 || size > (16 shl 20)) return null
        return ByteArray(size).also { input.readFully(it) }
    }

    private fun hmac(key: ByteArray, data: ByteArray): ByteArray =
        Mac.getInstance("HmacSHA256").apply { init(SecretKeySpec(key, "HmacSHA256")) }.doFinal(data)

    private fun hkdf(secret: ByteArray, salt: ByteArray, info: String): ByteArray {
        val prk = hmac(salt, secret)
        return hmac(prk, info.toByteArray() + byteArrayOf(1))
    }

    private fun b64(bytes: ByteArray) = Base64.encodeToString(bytes, Base64.NO_WRAP)

    private fun advertise() {
        val nsd = app?.getSystemService(NsdManager::class.java) ?: return
        val info = NsdServiceInfo().apply {
            serviceName = "SuperAir-${RemoteServer.id}"
            serviceType = SERVICE
            port = PORT
        }
        val listener = object : NsdManager.RegistrationListener {
            override fun onServiceRegistered(info: NsdServiceInfo) { Log.i(TAG, "on DNS-SD as ${info.serviceName}") }
            override fun onRegistrationFailed(info: NsdServiceInfo, code: Int) { Log.w(TAG, "DNS-SD failed: $code") }
            override fun onServiceUnregistered(info: NsdServiceInfo) {}
            override fun onUnregistrationFailed(info: NsdServiceInfo, code: Int) {}
        }
        registration = listener
        runCatching { nsd.registerService(info, NsdManager.PROTOCOL_DNS_SD, listener) }
    }
}
