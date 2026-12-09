package dev.superair.widgets

import android.content.ComponentName
import android.content.Context
import android.graphics.Bitmap
import android.media.MediaMetadata
import android.media.session.MediaController
import android.media.session.MediaSessionManager
import android.media.session.PlaybackState
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import dev.superair.Air
import dev.superair.NotificationFeed

/**
 * What the phone is playing, for the Music widget: whichever app's media session is playing (or
 * last was), its title, artist, artwork and place, and its three buttons. Read through SuperAir's
 * notification listener, which is what lets an app see other apps' sessions.
 */
object NowPlaying {
    data class Track(
        val title: String,
        val artist: String,
        val album: String,
        val app: String,
        val duration: Long,
        /** The position when the state last changed, and when that was (elapsed realtime). */
        val position: Long,
        val updated: Long,
        val speed: Float,
        val playing: Boolean,
        val art: ImageBitmap?,
    ) {
        fun elapsed(now: Long = SystemClock.elapsedRealtime()): Long {
            val moved = if (playing) ((now - updated) * speed).toLong() else 0L
            return (position + moved).coerceIn(0L, if (duration > 0) duration else Long.MAX_VALUE)
        }

        fun progress(now: Long = SystemClock.elapsedRealtime()): Float =
            if (duration <= 0) 0f else elapsed(now).toFloat() / duration
    }

    enum class Control { PREVIOUS, PLAY_PAUSE, NEXT }

    var track by mutableStateOf<Track?>(null)
        internal set
    /** False when the notification listener is off, so no sessions can be seen. */
    var hasAccess by mutableStateOf(true)
        internal set

    private lateinit var app: Context
    private var users = 0
    private val main = Handler(Looper.getMainLooper())
    private var controller: MediaController? = null
    private var artFor: Bitmap? = null
    private var art: ImageBitmap? = null

    private val sessions = MediaSessionManager.OnActiveSessionsChangedListener { pick(it.orEmpty()) }
    private val callback = object : MediaController.Callback() {
        override fun onMetadataChanged(metadata: MediaMetadata?) = read()
        override fun onPlaybackStateChanged(state: PlaybackState?) {
            read()
            // Another app may have started while this one paused.
            if (state?.state != PlaybackState.STATE_PLAYING) main.postDelayed({ repick() }, 500)
        }
        override fun onSessionDestroyed() = repick()
    }

    private val manager get() = app.getSystemService(MediaSessionManager::class.java)
    private val component get() = ComponentName(app, NotificationFeed::class.java)

    fun use(context: Context) {
        if (Widgets.still) return
        app = context.applicationContext
        if (users++ > 0) return
        runCatching {
            manager.addOnActiveSessionsChangedListener(sessions, component, main)
            hasAccess = true
            repick()
        }.onFailure { hasAccess = false }
    }

    fun release() {
        if (Widgets.still) return
        if (--users > 0) return
        users = 0
        runCatching { manager.removeOnActiveSessionsChangedListener(sessions) }
        controller?.unregisterCallback(callback)
        controller = null
    }

    fun control(control: Control) {
        if (::app.isInitialized && users == 0) runCatching { repick() }
        val c = controller ?: return
        val t = c.transportControls
        when (control) {
            Control.PREVIOUS -> t.skipToPrevious()
            Control.NEXT -> t.skipToNext()
            Control.PLAY_PAUSE -> if (c.playbackState?.state == PlaybackState.STATE_PLAYING) t.pause() else t.play()
        }
    }

    private fun repick() {
        if (!::app.isInitialized) return
        runCatching { pick(manager.getActiveSessions(component)) }.onFailure { hasAccess = false }
    }

    /** The session playing, or else the one most recently active. */
    private fun pick(list: List<MediaController>) {
        val chosen = list.firstOrNull { it.playbackState?.state == PlaybackState.STATE_PLAYING } ?: list.firstOrNull()
        if (chosen?.sessionToken != controller?.sessionToken) {
            controller?.unregisterCallback(callback)
            controller = chosen
            chosen?.registerCallback(callback, main)
        }
        read()
    }

    private fun read() {
        val c = controller
        val m = c?.metadata
        if (c == null || m == null) { track = null; return }
        val bitmap = m.getBitmap(MediaMetadata.METADATA_KEY_ALBUM_ART) ?: m.getBitmap(MediaMetadata.METADATA_KEY_ART)
            ?: m.getBitmap(MediaMetadata.METADATA_KEY_DISPLAY_ICON)
        if (bitmap !== artFor) {
            artFor = bitmap
            art = bitmap?.let { runCatching { it.asImageBitmap() }.getOrNull() }
        }
        val s = c.playbackState
        val label = Air.apps.firstOrNull { it.pkg == c.packageName }?.label ?: ""
        track = Track(
            title = m.getString(MediaMetadata.METADATA_KEY_TITLE) ?: m.getString(MediaMetadata.METADATA_KEY_DISPLAY_TITLE) ?: "",
            artist = m.getString(MediaMetadata.METADATA_KEY_ARTIST) ?: m.getString(MediaMetadata.METADATA_KEY_ALBUM_ARTIST)
                ?: m.getString(MediaMetadata.METADATA_KEY_DISPLAY_SUBTITLE) ?: "",
            album = m.getString(MediaMetadata.METADATA_KEY_ALBUM) ?: "",
            app = label,
            duration = m.getLong(MediaMetadata.METADATA_KEY_DURATION),
            position = s?.position ?: 0L,
            updated = s?.lastPositionUpdateTime?.takeIf { it > 0 } ?: SystemClock.elapsedRealtime(),
            speed = s?.playbackSpeed?.takeIf { it > 0f } ?: 1f,
            playing = s?.state == PlaybackState.STATE_PLAYING,
            art = art,
        )
    }

    fun time(ms: Long): String {
        val s = (ms / 1000).coerceAtLeast(0)
        return if (s >= 3600) "%d:%02d:%02d".format(s / 3600, s / 60 % 60, s % 60) else "%d:%02d".format(s / 60, s % 60)
    }
}
