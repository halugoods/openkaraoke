package com.nusa.nusa_karaoke

import android.Manifest
import android.app.ActivityManager
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.media.AudioAttributes
import android.media.AudioDeviceInfo
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioTrack
import android.media.MediaPlayer
import android.net.Uri
import android.os.BatteryManager
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.webkit.CookieManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import kotlin.math.PI
import kotlin.math.exp
import kotlin.math.sin

class MainActivity : FlutterActivity() {
    private val channelName = "com.nusa.karaoke/system"
    private var methodChannel: MethodChannel? = null
    private val mainHandler = Handler(Looper.getMainLooper())
    private var paymentVoPlayer: MediaPlayer? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // Request notification permission on Android 13+ so live 2-line lyrics notification displays
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            if (checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
                requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 401)
            }
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val ch = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
        methodChannel = ch

        KaraokeForegroundService.onMediaAction = { action ->
            mainHandler.post {
                methodChannel?.invokeMethod("mediaAction", action)
            }
        }

        ch.setMethodCallHandler { call, result ->
            when (call.method) {
                "startKiosk" -> {
                    try {
                        startLockTask()
                        result.success(true)
                    } catch (_: Exception) {
                        result.success(false)
                    }
                }
                "stopKiosk" -> {
                    try {
                        stopLockTask()
                    } catch (_: Exception) {}
                    result.success(true)
                }
                "openCastSettings" -> {
                    val candidates = listOf(
                        Intent(Settings.ACTION_CAST_SETTINGS),
                        Intent("android.settings.WIFI_DISPLAY_SETTINGS"),
                        Intent(Settings.ACTION_DISPLAY_SETTINGS),
                    )
                    var opened = false
                    for (intent in candidates) {
                        try {
                            startActivity(intent)
                            opened = true
                            break
                        } catch (_: Exception) {}
                    }
                    result.success(opened)
                }
                "getDeviceFingerprint" -> {
                    val androidId = Settings.Secure.getString(contentResolver, Settings.Secure.ANDROID_ID) ?: ""
                    val hw = "$androidId|${Build.BRAND}|${Build.MODEL}|${Build.BOARD}"
                    result.success(hw)
                }
                "moveToBackground" -> {
                    moveTaskToBack(true)
                    result.success(true)
                }
                "updateMediaNotification" -> {
                    val args = call.arguments as? Map<*, *>
                    val intent = Intent(this, KaraokeForegroundService::class.java).apply {
                        action = KaraokeForegroundService.ACTION_UPDATE
                        putExtra(KaraokeForegroundService.EXTRA_TITLE, args?.get("title")?.toString() ?: "")
                        putExtra(KaraokeForegroundService.EXTRA_ARTIST, args?.get("artist")?.toString() ?: "")
                        putExtra(KaraokeForegroundService.EXTRA_CURRENT_LINE, args?.get("currentLine")?.toString() ?: "")
                        putExtra(KaraokeForegroundService.EXTRA_NEXT_LINE, args?.get("nextLine")?.toString() ?: "")
                        putExtra(KaraokeForegroundService.EXTRA_IS_PLAYING, args?.get("isPlaying") as? Boolean ?: true)
                    }
                    try {
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                            startForegroundService(intent)
                        } else {
                            startService(intent)
                        }
                        result.success(true)
                    } catch (_: Exception) {
                        result.success(false)
                    }
                }
                "stopMediaNotification" -> {
                    val intent = Intent(this, KaraokeForegroundService::class.java).apply {
                        action = KaraokeForegroundService.ACTION_STOP
                    }
                    try {
                        startService(intent)
                    } catch (_: Exception) {}
                    result.success(true)
                }
                "getWebViewCookies" -> {
                    try {
                        val cm = CookieManager.getInstance()
                        cm.flush()
                        val partnerCookies = cm.getCookie("https://partner.shopee.co.id") ?: ""
                        val payCookies = cm.getCookie("https://shopeepay.shopee.co.id") ?: ""
                        result.success(
                            mapOf(
                                "partnerCookies" to partnerCookies,
                                "payCookies" to payCookies
                            )
                        )
                    } catch (_: Exception) {
                        result.success(mapOf("partnerCookies" to "", "payCookies" to ""))
                    }
                }
                "configureNotifBridge" -> {
                    val args = call.arguments as? Map<*, *>
                    val prefs = getSharedPreferences(QrisNotifListenerService.PREFS_NAME, Context.MODE_PRIVATE)
                    prefs.edit()
                        .putBoolean("enabled", args?.get("enabled") as? Boolean ?: false)
                        .putString("workerUrl", args?.get("workerUrl")?.toString() ?: "")
                        .putString("storeKey", args?.get("storeKey")?.toString() ?: "")
                        .putString("wsToken", args?.get("wsToken")?.toString() ?: "")
                        .apply()
                    result.success(true)
                }
                "isNotifListenerEnabled" -> {
                    val flat = Settings.Secure.getString(contentResolver, "enabled_notification_listeners") ?: ""
                    val enabled = flat.contains(packageName)
                    val prefs = getSharedPreferences(QrisNotifListenerService.PREFS_NAME, Context.MODE_PRIVATE)
                    result.success(mapOf(
                        "osGranted" to enabled,
                        "bridgeActive" to prefs.getBoolean("enabled", false),
                    ))
                }
                "openNotifListenerSettings" -> {
                    try {
                        startActivity(Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS))
                        result.success(true)
                    } catch (_: Exception) {
                        result.success(false)
                    }
                }
                "openExternalUrl" -> {
                    val url = (call.arguments as? Map<*, *>)?.get("url")?.toString().orEmpty()
                    if (url.isNotEmpty()) {
                        try {
                            startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url)))
                            result.success(true)
                        } catch (_: Exception) {
                            result.success(false)
                        }
                    } else {
                        result.success(false)
                    }
                }
                "playPaymentSuccessSound" -> {
                    playSuccessChimeAndElevenLabsVo()
                    result.success(true)
                }
                "prepareCleanAudioRoute" -> {
                    prepareCleanAudioRoute()
                    result.success(true)
                }
                "getDeviceAudioDiagnostics" -> {
                    result.success(collectDeviceAudioDiagnostics())
                }
                else -> result.notImplemented()
            }
        }
    }

    /**
     * Plays a crisp 3-note harmonic bell chime over STREAM_MUSIC (audible even on silent/vibrate
     * or Bluetooth café speakers), followed seamlessly by the custom ElevenLabs studio VO
     * (`res/raw/payment_success.mp3`).
     */
    private fun playSuccessChimeAndElevenLabsVo() {
        Thread {
            try {
                val sampleRate = 44100
                val durationSec = 0.56
                val totalSamples = (sampleRate * durationSec).toInt()
                val pcm = ShortArray(totalSamples)

                // Ascending crystalline bell triad: E6 -> G#6 -> B6 (Apple Pay / POS chime feel)
                val notes = listOf(
                    Triple(0.00, 0.22, 1318.51),
                    Triple(0.10, 0.28, 1661.22),
                    Triple(0.20, 0.36, 1975.53)
                )

                for (i in 0 until totalSamples) {
                    val t = i.toDouble() / sampleRate
                    var mix = 0.0
                    for ((start, dur, freq) in notes) {
                        val dt = t - start
                        if (dt >= 0.0 && dt <= dur) {
                            val attack = if (dt < 0.008) dt / 0.008 else 1.0
                            val decay = exp(-dt * 9.8)
                            val env = attack * decay
                            val wave = sin(2.0 * PI * freq * dt) * 0.78 +
                                sin(2.0 * PI * (freq * 2.0) * dt) * 0.22
                            mix += wave * env * 0.52
                        }
                    }
                    val clamped = mix.coerceIn(-0.95, 0.95)
                    pcm[i] = (clamped * Short.MAX_VALUE).toInt().toShort()
                }

                val attrs = AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_MEDIA)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                    .build()
                val format = AudioFormat.Builder()
                    .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                    .setSampleRate(sampleRate)
                    .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
                    .build()

                val track = AudioTrack.Builder()
                    .setAudioAttributes(attrs)
                    .setAudioFormat(format)
                    .setBufferSizeInBytes(pcm.size * 2)
                    .setTransferMode(AudioTrack.MODE_STATIC)
                    .build()

                track.write(pcm, 0, pcm.size)
                track.play()
                Thread.sleep(520)
                track.stop()
                track.release()
            } catch (_: Exception) {
            }

            mainHandler.post {
                try {
                    paymentVoPlayer?.release()
                    paymentVoPlayer = null
                    val mp = MediaPlayer()
                    mp.setAudioAttributes(
                        AudioAttributes.Builder()
                            .setUsage(AudioAttributes.USAGE_MEDIA)
                            .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                            .build()
                    )
                    val afd = resources.openRawResourceFd(R.raw.payment_success)
                    mp.setDataSource(afd.fileDescriptor, afd.startOffset, afd.length)
                    afd.close()
                    mp.setVolume(1.0f, 1.0f)
                    mp.setOnCompletionListener { player ->
                        try {
                            player.release()
                        } catch (_: Exception) {}
                        if (paymentVoPlayer === player) paymentVoPlayer = null
                    }
                    mp.setOnErrorListener { player, _, _ ->
                        try {
                            player.release()
                        } catch (_: Exception) {}
                        if (paymentVoPlayer === player) paymentVoPlayer = null
                        true
                    }
                    mp.prepare()
                    paymentVoPlayer = mp
                    mp.start()
                } catch (_: Exception) {
                }
            }
        }.start()
    }

    private fun prepareCleanAudioRoute() {
        try {
            val am = getSystemService(Context.AUDIO_SERVICE) as AudioManager
            if (am.mode != AudioManager.MODE_NORMAL) {
                am.mode = AudioManager.MODE_NORMAL
            }
            @Suppress("DEPRECATION")
            if (am.isBluetoothScoOn) {
                am.stopBluetoothSco()
                am.isBluetoothScoOn = false
            }
        } catch (_: Exception) {}
    }

    private fun collectDeviceAudioDiagnostics(): Map<String, Any> {
        var totalRamMb = 0L
        try {
            val actMgr = getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
            val memInfo = ActivityManager.MemoryInfo()
            actMgr.getMemoryInfo(memInfo)
            totalRamMb = memInfo.totalMem / (1024L * 1024L)
        } catch (_: Exception) {}

        var isCharging = false
        var batteryPct = -1
        try {
            val batt = registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
            val status = batt?.getIntExtra(BatteryManager.EXTRA_STATUS, -1) ?: -1
            isCharging = status == BatteryManager.BATTERY_STATUS_CHARGING ||
                status == BatteryManager.BATTERY_STATUS_FULL
            val level = batt?.getIntExtra(BatteryManager.EXTRA_LEVEL, -1) ?: -1
            val scale = batt?.getIntExtra(BatteryManager.EXTRA_SCALE, 100) ?: 100
            if (level >= 0 && scale > 0) batteryPct = (level * 100) / scale
        } catch (_: Exception) {}

        var audioOutput = "SPEAKER"
        var audioMode = "NORMAL"
        var volumePct = 0
        try {
            val am = getSystemService(Context.AUDIO_SERVICE) as AudioManager
            audioMode = when (am.mode) {
                AudioManager.MODE_NORMAL -> "NORMAL"
                AudioManager.MODE_IN_CALL -> "IN_CALL"
                AudioManager.MODE_IN_COMMUNICATION -> "IN_COMMUNICATION"
                AudioManager.MODE_RINGTONE -> "RINGTONE"
                else -> "OTHER_${am.mode}"
            }
            val cur = am.getStreamVolume(AudioManager.STREAM_MUSIC)
            val max = am.getStreamMaxVolume(AudioManager.STREAM_MUSIC).coerceAtLeast(1)
            volumePct = (cur * 100) / max

            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                val outs = am.getDevices(AudioManager.GET_DEVICES_OUTPUTS)
                audioOutput = when {
                    outs.any { it.type == AudioDeviceInfo.TYPE_BLUETOOTH_A2DP } -> "BT_A2DP"
                    outs.any { it.type == AudioDeviceInfo.TYPE_BLUETOOTH_SCO } -> "BT_SCO"
                    outs.any { it.type == AudioDeviceInfo.TYPE_WIRED_HEADSET || it.type == AudioDeviceInfo.TYPE_WIRED_HEADPHONES } -> "AUX_WIRED"
                    outs.any { it.type == AudioDeviceInfo.TYPE_USB_HEADSET || it.type == AudioDeviceInfo.TYPE_USB_DEVICE } -> "USB_AUDIO"
                    else -> "SPEAKER"
                }
            }
        } catch (_: Exception) {}

        val hwLower = "${Build.HARDWARE} ${Build.BOARD} ${Build.BRAND} ${Build.MODEL}".lowercase()
        val isUnisocOrAdvan = hwLower.contains("unisoc") || hwLower.contains("ums") ||
            hwLower.contains("sp9") || hwLower.contains("advan")
        val isLowEnd = isUnisocOrAdvan || (totalRamMb in 1..4300)

        return mapOf(
            "model" to "${Build.BRAND} ${Build.MODEL}".trim(),
            "hardware" to Build.HARDWARE,
            "sdkInt" to Build.VERSION.SDK_INT,
            "totalRamMb" to totalRamMb,
            "isLowEndDevice" to isLowEnd,
            "isCharging" to isCharging,
            "batteryPct" to batteryPct,
            "audioOutput" to audioOutput,
            "audioMode" to audioMode,
            "volumePct" to volumePct,
        )
    }

    override fun onDestroy() {
        KaraokeForegroundService.onMediaAction = null
        try {
            paymentVoPlayer?.release()
        } catch (_: Exception) {}
        paymentVoPlayer = null
        super.onDestroy()
    }
}
