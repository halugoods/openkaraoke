package com.nusa.nusa_karaoke

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.graphics.Typeface
import android.media.MediaMetadata
import android.media.session.MediaSession
import android.media.session.PlaybackState
import android.os.Build
import android.os.IBinder
import android.text.SpannableStringBuilder
import android.text.Spanned
import android.text.style.StyleSpan

/**
 * Keeps OpenKaraoke audio alive in background & renders a live 2-line synced lyrics
 * widget right inside the Android notification drawer:
 *   Line 1 (bold): currently playing lyric
 *   Line 2:        upcoming lyric
 */
class KaraokeForegroundService : Service() {

    companion object {
        const val CHANNEL_ID = "openkaraoke_playback_v1"
        const val NOTIF_ID = 7701

        const val ACTION_UPDATE = "com.nusa.nusa_karaoke.ACTION_UPDATE"
        const val ACTION_STOP = "com.nusa.nusa_karaoke.ACTION_STOP"
        const val ACTION_TOGGLE_PLAY = "com.nusa.nusa_karaoke.ACTION_TOGGLE_PLAY"
        const val ACTION_NEXT = "com.nusa.nusa_karaoke.ACTION_NEXT"

        const val EXTRA_TITLE = "title"
        const val EXTRA_ARTIST = "artist"
        const val EXTRA_CURRENT_LINE = "currentLine"
        const val EXTRA_NEXT_LINE = "nextLine"
        const val EXTRA_IS_PLAYING = "isPlaying"

        @Volatile
        var onMediaAction: ((String) -> Unit)? = null
    }

    private var mediaSession: MediaSession? = null

    override fun onCreate() {
        super.onCreate()
        ensureChannel()
        mediaSession = MediaSession(this, "OpenKaraokeSession").apply {
            setCallback(object : MediaSession.Callback() {
                override fun onPlay() {
                    onMediaAction?.invoke("togglePlay")
                }

                override fun onPause() {
                    onMediaAction?.invoke("togglePlay")
                }

                override fun onSkipToNext() {
                    onMediaAction?.invoke("next")
                }
            })
            isActive = true
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_STOP -> {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                    stopForeground(STOP_FOREGROUND_REMOVE)
                } else {
                    @Suppress("DEPRECATION")
                    stopForeground(true)
                }
                stopSelf()
                return START_NOT_STICKY
            }
            ACTION_TOGGLE_PLAY -> {
                onMediaAction?.invoke("togglePlay")
                return START_STICKY
            }
            ACTION_NEXT -> {
                onMediaAction?.invoke("next")
                return START_STICKY
            }
            else -> {
                val title = intent?.getStringExtra(EXTRA_TITLE)?.takeIf { it.isNotBlank() } ?: "OpenKaraoke"
                val artist = intent?.getStringExtra(EXTRA_ARTIST)?.takeIf { it.isNotBlank() } ?: "Sedang diputar"
                val currentLine = intent?.getStringExtra(EXTRA_CURRENT_LINE)?.trim().orEmpty()
                val nextLine = intent?.getStringExtra(EXTRA_NEXT_LINE)?.trim().orEmpty()
                val isPlaying = intent?.getBooleanExtra(EXTRA_IS_PLAYING, true) ?: true

                updateSessionState(title, artist, isPlaying)
                val notification = buildNotification(title, artist, currentLine, nextLine, isPlaying)

                try {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                        startForeground(
                            NOTIF_ID,
                            notification,
                            ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK
                        )
                    } else {
                        startForeground(NOTIF_ID, notification)
                    }
                } catch (_: Exception) {
                    val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
                    nm.notify(NOTIF_ID, notification)
                }
                return START_STICKY
            }
        }
    }

    private fun updateSessionState(title: String, artist: String, isPlaying: Boolean) {
        val session = mediaSession ?: return
        session.setMetadata(
            MediaMetadata.Builder()
                .putString(MediaMetadata.METADATA_KEY_TITLE, title)
                .putString(MediaMetadata.METADATA_KEY_ARTIST, artist)
                .build()
        )
        val actions = PlaybackState.ACTION_PLAY or PlaybackState.ACTION_PAUSE or
            PlaybackState.ACTION_PLAY_PAUSE or PlaybackState.ACTION_SKIP_TO_NEXT
        val state = if (isPlaying) PlaybackState.STATE_PLAYING else PlaybackState.STATE_PAUSED
        session.setPlaybackState(
            PlaybackState.Builder()
                .setActions(actions)
                .setState(state, PlaybackState.PLAYBACK_POSITION_UNKNOWN, if (isPlaying) 1f else 0f)
                .build()
        )
    }

    private fun buildNotification(
        title: String,
        artist: String,
        currentLine: String,
        nextLine: String,
        isPlaying: Boolean
    ): Notification {
        val openIntent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        val piFlags = PendingIntent.FLAG_UPDATE_CURRENT or
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) PendingIntent.FLAG_IMMUTABLE else 0
        val contentPi = PendingIntent.getActivity(this, 10, openIntent, piFlags)

        val togglePi = PendingIntent.getService(
            this,
            11,
            Intent(this, KaraokeForegroundService::class.java).setAction(ACTION_TOGGLE_PLAY),
            piFlags
        )
        val nextPi = PendingIntent.getService(
            this,
            12,
            Intent(this, KaraokeForegroundService::class.java).setAction(ACTION_NEXT),
            piFlags
        )

        val headerTitle = "$title · $artist"
        val line1 = if (currentLine.isNotEmpty()) "▶ $currentLine" else (if (isPlaying) "Sedang memutar karaoke..." else "Dijeda")
        val line2 = if (nextLine.isNotEmpty()) "↳ $nextLine" else ""

        val twoLineBody = SpannableStringBuilder().apply {
            append(line1)
            setSpan(StyleSpan(Typeface.BOLD), 0, line1.length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
            if (line2.isNotEmpty()) {
                append("\n")
                append(line2)
            }
        }

        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }

        val toggleIcon = if (isPlaying) android.R.drawable.ic_media_pause else android.R.drawable.ic_media_play
        val toggleLabel = if (isPlaying) "Jeda" else "Putar"

        builder
            .setSmallIcon(android.R.drawable.ic_media_play)
            .setContentTitle(headerTitle)
            .setContentText(line1)
            .setSubText("Lirik Live")
            .setStyle(Notification.BigTextStyle().bigText(twoLineBody).setBigContentTitle(headerTitle))
            .setContentIntent(contentPi)
            .setOngoing(isPlaying)
            .setOnlyAlertOnce(true)
            .setVisibility(Notification.VISIBILITY_PUBLIC)
            .addAction(
                Notification.Action.Builder(toggleIcon, toggleLabel, togglePi).build()
            )
            .addAction(
                Notification.Action.Builder(android.R.drawable.ic_media_next, "Lanjut", nextPi).build()
            )

        return builder.build()
    }

    private fun ensureChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            if (nm.getNotificationChannel(CHANNEL_ID) == null) {
                val ch = NotificationChannel(
                    CHANNEL_ID,
                    "Pemutar & Lirik Live OpenKaraoke",
                    NotificationManager.IMPORTANCE_LOW
                ).apply {
                    description = "Menjaga musik karaoke tetap berjalan di background dengan lirik 2 baris"
                    setShowBadge(false)
                    setSound(null, null)
                }
                nm.createNotificationChannel(ch)
            }
        }
    }

    override fun onDestroy() {
        mediaSession?.isActive = false
        mediaSession?.release()
        mediaSession = null
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null
}
