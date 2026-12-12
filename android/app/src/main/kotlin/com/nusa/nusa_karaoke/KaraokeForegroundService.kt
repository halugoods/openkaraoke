package com.nusa.nusa_karaoke

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.media.MediaMetadata
import android.media.session.MediaSession
import android.media.session.PlaybackState
import android.net.wifi.WifiManager
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import android.view.View
import android.widget.RemoteViews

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
    private var wakeLock: PowerManager.WakeLock? = null
    private var wifiLock: WifiManager.WifiLock? = null
    private var foregroundStarted = false
    private var lastSessionTitle = ""
    private var lastSessionArtist = ""
    private var lastSessionPlaying: Boolean? = null

    private fun acquirePlaybackLocks() {
        try {
            if (wakeLock == null) {
                val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
                wakeLock = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "OpenKaraoke::PlaybackWakeLock").apply {
                    setReferenceCounted(false)
                }
            }
            if (wakeLock?.isHeld == false) {
                wakeLock?.acquire(4 * 60 * 60 * 1000L) // max 4h safety cap per playback session
            }
        } catch (_: Exception) {}

        try {
            if (wifiLock == null) {
                val wm = applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
                val mode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    WifiManager.WIFI_MODE_FULL_LOW_LATENCY
                } else {
                    @Suppress("DEPRECATION")
                    WifiManager.WIFI_MODE_FULL_HIGH_PERF
                }
                wifiLock = wm.createWifiLock(mode, "OpenKaraoke::PlaybackWifiLock").apply {
                    setReferenceCounted(false)
                }
            }
            if (wifiLock?.isHeld == false) {
                wifiLock?.acquire()
            }
        } catch (_: Exception) {}
    }

    private fun releasePlaybackLocks() {
        try {
            if (wakeLock?.isHeld == true) wakeLock?.release()
        } catch (_: Exception) {}
        try {
            if (wifiLock?.isHeld == true) wifiLock?.release()
        } catch (_: Exception) {}
    }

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
                releasePlaybackLocks()
                foregroundStarted = false
                lastSessionPlaying = null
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

                if (isPlaying) {
                    acquirePlaybackLocks()
                } else {
                    releasePlaybackLocks()
                }

                // Only update Bluetooth AVRCP / MediaSession when track or play state actually changes
                if (title != lastSessionTitle || artist != lastSessionArtist || isPlaying != lastSessionPlaying) {
                    lastSessionTitle = title
                    lastSessionArtist = artist
                    lastSessionPlaying = isPlaying
                    updateSessionState(title, artist, isPlaying)
                }

                val notification = buildNotification(title, artist, currentLine, nextLine, isPlaying)
                val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager

                if (!foregroundStarted) {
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
                        foregroundStarted = true
                    } catch (_: Exception) {
                        nm.notify(NOTIF_ID, notification)
                    }
                } else {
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

        val line1 = if (currentLine.isNotEmpty()) currentLine else (if (isPlaying) "Sedang memutar karaoke..." else "Dijeda · Ketuk Putar untuk lanjut")
        val line2 = nextLine
        val toggleIconRes = if (isPlaying) R.drawable.ic_ok_pause_dark else R.drawable.ic_ok_play_dark

        val collapsedView = RemoteViews(packageName, R.layout.notif_karaoke_collapsed).apply {
            setTextViewText(R.id.tv_title, title)
            setTextViewText(R.id.tv_lyric_current, line1)
            setImageViewResource(R.id.btn_toggle, toggleIconRes)
            setOnClickPendingIntent(R.id.btn_toggle, togglePi)
            setOnClickPendingIntent(R.id.btn_next, nextPi)
        }

        val expandedView = RemoteViews(packageName, R.layout.notif_karaoke_expanded).apply {
            setTextViewText(R.id.tv_badge, if (isPlaying) "OPENKARAOKE · LIRIK LIVE" else "OPENKARAOKE · DIJEDA")
            setTextViewText(R.id.tv_title, title)
            setTextViewText(R.id.tv_artist, artist)
            setTextViewText(R.id.tv_lyric_current, line1)
            if (line2.isNotEmpty()) {
                setViewVisibility(R.id.tv_lyric_next, View.VISIBLE)
                setTextViewText(R.id.tv_lyric_next, line2)
            } else {
                setViewVisibility(R.id.tv_lyric_next, View.GONE)
            }
            setImageViewResource(R.id.btn_toggle, toggleIconRes)
            setOnClickPendingIntent(R.id.btn_toggle, togglePi)
            setOnClickPendingIntent(R.id.btn_next, nextPi)
        }

        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }

        builder
            .setSmallIcon(R.drawable.ic_ok_mic_status)
            .setContentTitle(title)
            .setContentText(line1)
            .setContentIntent(contentPi)
            .setOngoing(isPlaying)
            .setOnlyAlertOnce(true)
            .setShowWhen(false)
            .setVisibility(Notification.VISIBILITY_PUBLIC)

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            builder
                .setCustomContentView(collapsedView)
                .setCustomBigContentView(expandedView)
                .setCustomHeadsUpContentView(collapsedView)
        } else {
            @Suppress("DEPRECATION")
            builder.setContent(collapsedView)
        }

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
        releasePlaybackLocks()
        foregroundStarted = false
        mediaSession?.isActive = false
        mediaSession?.release()
        mediaSession = null
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null
}
