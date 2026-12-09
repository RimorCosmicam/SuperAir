package dev.superair.widgets

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.media.AudioFormat
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.ParcelFileDescriptor
import android.os.SystemClock
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import dev.superair.Air
import android.util.Log

/**
 * Live captions from the glasses' microphone, for the Captions widget.
 *
 * The host records the glasses' mic (the phone's own when the glasses have none) into a pipe, and
 * the phone's speech recogniser reads that pipe in one long segmented session, on the device when
 * it can. A click starts and stops it.
 */
object Captions {
    private const val RATE = 16_000

    var listening by mutableStateOf(false)
        internal set
    /** Finished lines, oldest first, and the one still being heard. */
    var lines by mutableStateOf<List<String>>(emptyList())
        internal set
    var partial by mutableStateOf("")
        internal set
    /** "LISTENING", "ON THE PHONE", or what went wrong. */
    var status by mutableStateOf("OFF")
        internal set
    var startedAt by mutableLongStateOf(0L)
        internal set

    private lateinit var app: Context
    private val main = Handler(Looper.getMainLooper())
    private var recognizer: SpeechRecognizer? = null
    private var source: ParcelFileDescriptor? = null
    private var restarts = 0

    fun init(context: Context) { app = context.applicationContext }

    fun toggle() = if (listening) stop() else start()

    fun elapsed(now: Long = SystemClock.elapsedRealtime()): String {
        val s = ((now - startedAt) / 1000).coerceAtLeast(0)
        return "%d:%02d".format(s / 60, s % 60)
    }

    fun start() {
        if (!::app.isInitialized || listening) return
        if (app.checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
            status = "ALLOW THE MICROPHONE ON THE COVER"
            dev.superair.MainActivity.askFor(Widgets.Kind.CAPTIONS)
            return
        }
        if (!SpeechRecognizer.isRecognitionAvailable(app)) { status = "NO SPEECH RECOGNITION ON THIS PHONE"; return }
        listening = true
        startedAt = SystemClock.elapsedRealtime()
        lines = emptyList()
        partial = ""
        restarts = 0
        session()
    }

    fun stop() {
        listening = false
        main.removeCallbacksAndMessages(null)
        end()
        if (partial.isNotBlank()) lines = (lines + partial).takeLast(40)
        partial = ""
        status = "OFF"
    }

    /** One recogniser on a fresh pipe from the host's microphone. */
    private fun session() {
        end()
        val host = Air.host
        if (host == null) { status = "SUPERAIR IS NOT RUNNING"; listening = false; return }
        val (read, write) = ParcelFileDescriptor.createPipe()
        runCatching { host.openMic(write, RATE) }.onFailure {
            Log.e("SuperAir", "captions mic", it)
            status = "NO MICROPHONE"
            listening = false
            read.close(); write.close()
            return
        }
        write.close()
        source = read
        val onDevice = SpeechRecognizer.isOnDeviceRecognitionAvailable(app)
        val r = if (onDevice) SpeechRecognizer.createOnDeviceSpeechRecognizer(app) else SpeechRecognizer.createSpeechRecognizer(app)
        recognizer = r
        r.setRecognitionListener(listener)
        val intent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
            putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
            putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, true)
            putExtra(RecognizerIntent.EXTRA_PREFER_OFFLINE, true)
            putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE, read)
            putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE_CHANNEL_COUNT, 1)
            putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE_ENCODING, AudioFormat.ENCODING_PCM_16BIT)
            putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE_SAMPLING_RATE, RATE)
            // One session for as long as the pipe runs, a result for each stretch of speech.
            putExtra(RecognizerIntent.EXTRA_SEGMENTED_SESSION, RecognizerIntent.EXTRA_AUDIO_SOURCE)
        }
        status = if (onDevice) "LISTENING · ON THE PHONE" else "LISTENING"
        runCatching { r.startListening(intent) }.onFailure { Log.e("SuperAir", "captions", it); again("COULD NOT START") }
    }

    private fun end() {
        recognizer?.let { runCatching { it.cancel() }; runCatching { it.destroy() } }
        recognizer = null
        runCatching { Air.host?.closeMic() }
        source?.let { runCatching { it.close() } }
        source = null
    }

    private fun heard(results: Bundle?, final: Boolean) {
        val text = results?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)?.firstOrNull()?.trim().orEmpty()
        if (!final) { partial = text; return }
        if (text.isNotEmpty()) lines = (lines + text).takeLast(40)
        partial = ""
        restarts = 0
    }

    /** The session ended or failed while still wanted: a new one shortly, a few times running. */
    private fun again(why: String) {
        if (!listening) return
        if (++restarts > 5) { stop(); status = why; return }
        main.postDelayed({ if (listening) session() }, 400L * restarts)
    }

    private val listener = object : RecognitionListener {
        override fun onReadyForSpeech(params: Bundle?) = Unit
        override fun onBeginningOfSpeech() = Unit
        override fun onRmsChanged(rmsdB: Float) = Unit
        override fun onBufferReceived(buffer: ByteArray?) = Unit
        override fun onEndOfSpeech() = Unit
        override fun onEvent(eventType: Int, params: Bundle?) = Unit
        override fun onPartialResults(partialResults: Bundle?) = heard(partialResults, false)
        override fun onSegmentResults(segmentResults: Bundle) = heard(segmentResults, true)
        override fun onResults(results: Bundle?) { heard(results, true); again("STOPPED") }
        override fun onEndOfSegmentedSession() = again("STOPPED")
        override fun onError(error: Int) {
            val why = when (error) {
                SpeechRecognizer.ERROR_NO_MATCH, SpeechRecognizer.ERROR_SPEECH_TIMEOUT -> null
                SpeechRecognizer.ERROR_INSUFFICIENT_PERMISSIONS -> "ALLOW THE MICROPHONE ON THE COVER"
                SpeechRecognizer.ERROR_NETWORK, SpeechRecognizer.ERROR_NETWORK_TIMEOUT -> "NO NETWORK"
                SpeechRecognizer.ERROR_LANGUAGE_NOT_SUPPORTED, SpeechRecognizer.ERROR_LANGUAGE_UNAVAILABLE -> "LANGUAGE NOT ON THE PHONE"
                else -> "RECOGNISER ERROR $error"
            }
            Log.d("SuperAir", "captions: error $error")
            if (why != null && error == SpeechRecognizer.ERROR_INSUFFICIENT_PERMISSIONS) { stop(); status = why; return }
            again(why ?: "STOPPED")
        }
    }
}
