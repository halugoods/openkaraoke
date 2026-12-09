package com.nusa.nusa_karaoke

import android.content.Intent
import android.os.Build
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private val channelName = "com.nusa.karaoke/system"

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
            .setMethodCallHandler { call, result ->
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
                        // Smart multi-OEM Cast TV fallback (Google Cast -> Miracast/WiFi Display -> Display Settings)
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
                    else -> result.notImplemented()
                }
            }
    }
}
