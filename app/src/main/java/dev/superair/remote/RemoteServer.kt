package dev.superair.remote

import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.Base64
import android.util.Log
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import org.json.JSONObject
import java.io.BufferedReader
import java.io.BufferedWriter
import java.net.Inet4Address
import java.net.ServerSocket
import java.net.Socket
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.concurrent.Executors
import javax.crypto.Cipher
import javax.crypto.Mac
import javax.crypto.spec.IvParameterSpec
import javax.crypto.spec.SecretKeySpec
import kotlin.concurrent.thread

/**
 * The iPhone remote: SuperAir Remote on an iPhone working the glasses over the local network.
 *
 * Taken from TheHud's Remote Connect. The cover shows a QR code holding this phone's id, its
 * address and a secret key. The iPhone connects, answers a random challenge with an HMAC of it
 * under the key, and from then on sends what its own screen did: touchpad gestures, the air mouse,
 * buttons and typing. The service is on DNS-SD as `_superair._tcp`, named by the id, so the iPhone
 * finds the phone again when its address changes.
 *
 * One thing TheHud does not do: after the challenge, every line both ways is sealed with
 * ChaCha20-Poly1305 under keys derived from the secret and both sides' nonces. This link can type
 * into any app on the phone, passwords included, so nothing it carries goes over the air in clear.
 *
 * It runs only while AirService does, which is only while the glasses are plugged in.
 */
object RemoteServer {
    /** The paired iPhone's name while it is connected, for the cover to show. */
    var peer: String? by mutableStateOf(null)
        private set

    private lateinit var app: Context
    private val prefs by lazy { app.getSharedPreferences("remote", Context.MODE_PRIVATE) }
    private val main = Handler(Looper.getMainLooper())
    private val out = Executors.newSingleThreadExecutor()
    private val random = SecureRandom()
    @Volatile private var server: ServerSocket? = null
    @Volatile private var client: Socket? = null
    @Volatile private var channel: Channel? = null
    private var registration: NsdManager.RegistrationListener? = null

    /** The app's context, once `init` has run. */
    val context: Context? get() = if (::app.isInitialized) app else null

    fun init(context: Context) {
        if (!::app.isInitialized) app = context.applicationContext
    }

    val id: String
        get() = prefs.getString("id", null) ?: ByteArray(4).also(random::nextBytes)
            .joinToString("") { "%02x".format(it) }.also { prefs.edit().putString("id", it).apply() }

    /** The pairing key, which the Mac's link (MacScreen) answers its challenge with too. */
    internal val pairingKey: ByteArray get() = key

    private val key: ByteArray
        get() = prefs.getString("key", null)?.let { Base64.decode(it, Base64.NO_WRAP) } ?: newKey()

    private fun newKey(): ByteArray = ByteArray(32).also {
        random.nextBytes(it)
        prefs.edit().putString("key", Base64.encodeToString(it, Base64.NO_WRAP)).apply()
    }

    /** The port in use, or the one that will be tried first. */
    var port = PORT
        private set

    fun start(context: Context) {
        init(context)
        if (server != null) return
        thread(name = "remote-server", isDaemon = true) {
            val socket = runCatching { ServerSocket(PORT) }.getOrNull()
                ?: runCatching { ServerSocket(0) }.getOrNull() ?: return@thread
            server = socket
            port = socket.localPort
            Log.i(TAG, "listening on $port")
            main.post { advertise() }
            while (!socket.isClosed) {
                val s = runCatching { socket.accept() }.getOrNull() ?: break
                thread(name = "remote-peer", isDaemon = true) { serve(s) }
            }
        }
    }

    /** Nothing listening and nothing advertised: the glasses are gone, or SuperAir is off. */
    fun stop() {
        registration?.let { l -> runCatching { app.getSystemService(NsdManager::class.java)?.unregisterService(l) } }
        registration = null
        runCatching { client?.close() }
        runCatching { server?.close() }
        server = null
    }

    /**
     * What the QR code says: `superair://pair?id=…&k=…&h=…&p=…`, the key in unpadded base64url.
     * The address is a first guess; DNS-SD finds the phone after that.
     */
    fun pairingLink(): String {
        val k = Base64.encodeToString(key, Base64.NO_WRAP or Base64.URL_SAFE or Base64.NO_PADDING)
        return "superair://pair?id=$id&k=$k&h=${wifiAddress() ?: ""}&p=$port"
    }

    /** A new key: the iPhone paired with the old one is cut off and has to scan again. */
    fun newCode() {
        newKey()
        runCatching { client?.close() }
    }

    val paired: Boolean get() = prefs.getString("peer", null) != null
    val lastPeer: String? get() = prefs.getString("peer", null)

    /** One message to the iPhone, if one is connected. */
    fun send(message: JSONObject) {
        val c = channel ?: return
        out.execute { runCatching { c.write(message.toString()) }.onFailure { runCatching { client?.close() } } }
    }

    private fun serve(s: Socket) {
        val previous = client
        try {
            s.tcpNoDelay = true
            s.keepAlive = true
            s.soTimeout = 10_000
            val input = s.getInputStream().bufferedReader()
            val writer = s.getOutputStream().bufferedWriter()
            val nonce = ByteArray(16).also(random::nextBytes)
            writer.write(JSONObject().put("t", "hello").put("v", 1).put("id", id).put("name", Build.MODEL)
                .put("nonce", b64(nonce)).toString())
            writer.write("\n"); writer.flush()

            val auth = JSONObject(input.readLine() ?: return)
            val secret = key
            val expected = hmac(secret, nonce)
            val given = runCatching { Base64.decode(auth.optString("mac"), Base64.NO_WRAP) }.getOrNull() ?: ByteArray(0)
            val theirs = runCatching { Base64.decode(auth.optString("nonce"), Base64.NO_WRAP) }.getOrNull() ?: ByteArray(0)
            if (auth.optString("t") != "auth" || theirs.size != 16 || !MessageDigest.isEqual(expected, given)) {
                Log.w(TAG, "a phone without the key tried to connect")
                return
            }
            val salt = nonce + theirs
            val c = Channel(input, writer,
                send = hkdf(secret, salt, "superair s2c"), receive = hkdf(secret, salt, "superair c2s"))

            // One iPhone at a time: the newest wins.
            runCatching { previous?.close() }
            s.soTimeout = 0
            client = s
            channel = c
            val name = auth.optString("name").ifEmpty { "iPhone" }
            prefs.edit().putString("peer", name).apply()
            main.post { peer = name; RemoteInput.connected() }
            Log.i(TAG, "$name connected")
            send(JSONObject().put("t", "welcome").put("name", Build.MODEL))
            RemoteInput.stateChanged()

            while (true) {
                val text = c.read() ?: break
                val message = runCatching { JSONObject(text) }.getOrNull() ?: continue
                main.post { RemoteInput.handle(message) }
            }
        } catch (e: Exception) {
            Log.i(TAG, "connection ended: ${e.message}")
        } finally {
            runCatching { s.close() }
            if (client === s) {
                client = null
                channel = null
                main.post { peer = null; RemoteInput.disconnected() }
            }
        }
    }

    /**
     * The sealed lines after the challenge. Each is base64 of ChaCha20-Poly1305's ciphertext and
     * tag; the nonce is never sent, because it is a counter both ends keep, one per direction.
     * A line that does not open ends the connection: it was tampered with, replayed or reordered.
     */
    private class Channel(
        private val input: BufferedReader,
        private val writer: BufferedWriter,
        private val send: ByteArray,
        private val receive: ByteArray,
    ) {
        private var sent = 0L
        private var received = 0L

        @Synchronized fun write(text: String) {
            val sealed = cipher(Cipher.ENCRYPT_MODE, send, sent++).doFinal(text.toByteArray())
            writer.write(Base64.encodeToString(sealed, Base64.NO_WRAP))
            writer.write("\n")
            writer.flush()
        }

        fun read(): String? {
            val line = input.readLine() ?: return null
            val sealed = Base64.decode(line, Base64.NO_WRAP)
            return String(cipher(Cipher.DECRYPT_MODE, receive, received++).doFinal(sealed))
        }

        private fun cipher(mode: Int, key: ByteArray, counter: Long): Cipher {
            val nonce = ByteArray(12)
            for (i in 0 until 8) nonce[4 + i] = (counter ushr (56 - 8 * i)).toByte()
            return Cipher.getInstance("ChaCha20/Poly1305/NoPadding").apply {
                init(mode, SecretKeySpec(key, "ChaCha20"), IvParameterSpec(nonce))
            }
        }
    }

    private fun hmac(key: ByteArray, data: ByteArray): ByteArray =
        Mac.getInstance("HmacSHA256").apply { init(SecretKeySpec(key, "HmacSHA256")) }.doFinal(data)

    /** HKDF-SHA256 (RFC 5869) for 32 bytes, which is one block of expand: what CryptoKit derives. */
    private fun hkdf(secret: ByteArray, salt: ByteArray, info: String): ByteArray {
        val prk = hmac(salt, secret)
        return hmac(prk, info.toByteArray() + byteArrayOf(1))
    }

    private fun b64(bytes: ByteArray) = Base64.encodeToString(bytes, Base64.NO_WRAP)

    private fun advertise() {
        val nsd = app.getSystemService(NsdManager::class.java) ?: return
        val info = NsdServiceInfo().apply {
            serviceName = "SuperAir-$id"
            serviceType = SERVICE
            port = this@RemoteServer.port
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

    /** The phone's address on Wi-Fi: where the iPhone, on the same network, can reach it. */
    fun wifiAddress(): String? {
        if (!::app.isInitialized) return null
        val cm = app.getSystemService(ConnectivityManager::class.java) ?: return null
        @Suppress("DEPRECATION")
        for (network in cm.allNetworks) {
            val caps = cm.getNetworkCapabilities(network) ?: continue
            if (!caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) && !caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)) continue
            val address = cm.getLinkProperties(network)?.linkAddresses?.map { it.address }
                ?.firstOrNull { it is Inet4Address && !it.isLoopbackAddress }
            if (address != null) return address.hostAddress
        }
        return null
    }

    /** TheHud's Remote Connect is on 47825; one apart, so both can run on the same phone. */
    const val PORT = 47826
    const val SERVICE = "_superair._tcp."
    private const val TAG = "SuperAirRemote"
}
