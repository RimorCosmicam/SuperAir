package dev.superair.mac

import android.content.Context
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
import dev.superair.Air
import dev.superair.AppEntry
import dev.superair.PanelState
import dev.superair.Place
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

    private fun open() {
        if (panel() != null) return
        val panel = Air.open(entry, listOf(6 to 3, 4 to 3, 3 to 3, 2 to 3, 2 to 2), lastPlace) ?: return
        Air.focus(panel)
        waiting = true
        note = null
    }

    fun owns(panel: PanelState) = panel.app.pkg == PKG
    private fun panel(): PanelState? = Air.panels.firstOrNull(::owns)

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

    // ------------------------------------------------------------------ the server

    fun start(context: Context) {
        app = context.applicationContext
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
            // The panel stayed up while the Mac was away: ask for its picture again.
            main.post {
                val size = lastSize
                if (panel() != null && size != null) {
                    waiting = true
                    decoder.restart()
                    send(JSONObject().put("t", "want").put("w", size.first).put("h", size.second))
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
                }
            }
        } catch (e: Exception) {
            Log.i(TAG, "connection ended: ${e.message}")
        } finally {
            runCatching { s.close() }
            if (client === s) {
                client = null
                link = null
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
        }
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

    /** The panel's surface exists or changed size: decode into it, and ask the Mac for its pixels. */
    fun surface(panel: PanelState, surface: Surface, width: Int, height: Int) {
        lastPlace = panel.place
        lastSize = width to height
        decoder.attach(surface)
        send(JSONObject().put("t", "want").put("w", width).put("h", height))
    }

    fun surfaceGone() = decoder.detach()

    /** The panel was closed on the glasses or the cover: the Mac stops sending, its display stays. */
    fun closed(panel: PanelState) {
        lastPlace = panel.place
        lastSize = null
        waiting = false
        note = null
        decoder.detach()
        if (!closingForMac) send(JSONObject().put("t", "closed"))
    }

    // ------------------------------------------------------------------ input, in the panel's 0..1

    fun mouse(phase: String, x: Float, y: Float) =
        send(JSONObject().put("t", "mouse").put("p", phase).put("x", x.toDouble()).put("y", y.toDouble()))

    fun rightClick(x: Float, y: Float) =
        send(JSONObject().put("t", "right").put("x", x.toDouble()).put("y", y.toDouble()))

    fun scroll(x: Float, y: Float, dx: Float, dy: Float) =
        send(JSONObject().put("t", "scroll").put("x", x.toDouble()).put("y", y.toDouble())
            .put("dx", dx.toDouble()).put("dy", dy.toDouble()))

    fun text(text: String) = send(JSONObject().put("t", "text").put("s", text))

    /** An Android key code and meta state; the Mac maps them to its own. */
    fun key(code: Int, meta: Int) = send(JSONObject().put("t", "key").put("code", code).put("meta", meta))

    // ------------------------------------------------------------------ the decoder

    private val decoder = Decoder()

    /**
     * H.264 into the panel's surface. MediaCodec in its asynchronous mode: free input buffers wait
     * in a queue for the socket's thread, and every decoded frame is shown the moment it is out.
     * A new surface or a new size (the Mac changed its display) makes a new codec, which then
     * waits for a key frame; the Mac is asked for one.
     */
    private class Decoder {
        private val thread = HandlerThread("mac-decoder").also { it.start() }
        private val handler = Handler(thread.looper)
        private val free = LinkedBlockingQueue<Int>()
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
            val index = free.poll(200, TimeUnit.MILLISECONDS) ?: run { askForKey(); return }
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
            return runCatching {
                val c = MediaCodec.createDecoderByType(MediaFormat.MIMETYPE_VIDEO_AVC)
                c.setCallback(object : MediaCodec.Callback() {
                    override fun onInputBufferAvailable(codec: MediaCodec, index: Int) { free.offer(index) }
                    override fun onOutputBufferAvailable(codec: MediaCodec, index: Int, info: MediaCodec.BufferInfo) {
                        runCatching { codec.releaseOutputBuffer(index, true) }
                        if (waiting) main.post { waiting = false }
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
            free.clear()
            runCatching { c.stop() }
            runCatching { c.release() }
        }

        private fun askForKey() = send(JSONObject().put("t", "keyframe"))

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
