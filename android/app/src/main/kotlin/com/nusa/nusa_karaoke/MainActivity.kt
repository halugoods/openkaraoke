package com.nusa.nusa_karaoke

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.webkit.CookieManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private val channelName = "com.nusa.karaoke/system"
    private var methodChannel: MethodChannel? = null
    private val mainHandler = Handler(Looper.getMainLooper())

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
                else -> result.notImplemented()
            }
        }
    }

    override fun onDestroy() {
        KaraokeForegroundService.onMediaAction = null
        super.onDestroy()
    }
}
