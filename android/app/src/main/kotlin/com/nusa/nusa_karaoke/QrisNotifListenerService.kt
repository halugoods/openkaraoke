package com.nusa.nusa_karaoke

import android.app.Notification
import android.content.Context
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification
import org.json.JSONObject
import java.io.OutputStreamWriter
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.Executors
import java.util.regex.Pattern

/**
 * Optional built-in Dual-Source QRIS fallback listener.
 * Activated ONLY if the café owner grants Notification Access and enables it on a device
 * that also receives Shopee Partner / QRIS wallet push notifications.
 */
class QrisNotifListenerService : NotificationListenerService() {

    companion object {
        const val PREFS_NAME = "openkaraoke_notif_bridge"
        private val ALLOWED_PACKAGES = setOf(
            "com.shopee.partner.id",
            "com.shopee.id",
            "com.shopeepay.id",
            "com.gojek.partner",
            "id.dana",
            "com.ovo.merchant",
            "com.bca",
            "id.co.bri.brimo",
            "com.bankmandiri.mandirionline",
        )
        private val AMOUNT_PATTERN = Pattern.compile(
            "(?:rp\\.?\\s*|idr\\s*)([0-9]{1,3}(?:[.,][0-9]{3})+|[0-9]{4,9})",
            Pattern.CASE_INSENSITIVE,
        )
    }

    private val executor = Executors.newSingleThreadExecutor()

    override fun onNotificationPosted(sbn: StatusBarNotification?) {
        if (sbn == null) return
        val pkg = sbn.packageName ?: return
        if (pkg == packageName) return

        val prefs = getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        if (!prefs.getBoolean("enabled", false)) return
        val workerUrl = prefs.getString("workerUrl", "")?.trim().orEmpty()
        val storeKey = prefs.getString("storeKey", "")?.trim().orEmpty()
        val wsToken = prefs.getString("wsToken", "")?.trim().orEmpty()
        if (workerUrl.isEmpty() || storeKey.isEmpty() || wsToken.isEmpty()) return

        val extras = sbn.notification?.extras ?: return
        val title = extras.getCharSequence(Notification.EXTRA_TITLE)?.toString().orEmpty()
        val text = extras.getCharSequence(Notification.EXTRA_TEXT)?.toString().orEmpty()
        val bigText = extras.getCharSequence(Notification.EXTRA_BIG_TEXT)?.toString().orEmpty()
        val combined = "$title $text $bigText".trim()
        if (combined.isEmpty()) return

        val lower = combined.lowercase()
        val isKnownWallet = ALLOWED_PACKAGES.contains(pkg)
        val looksLikePayment = lower.contains("qris") ||
            lower.contains("pembayaran") ||
            lower.contains("terima") ||
            lower.contains("masuk") ||
            lower.contains("berhasil") ||
            lower.contains("shopee")
        if (!isKnownWallet && !looksLikePayment) return

        val m = AMOUNT_PATTERN.matcher(combined)
        if (!m.find()) return
        val digits = m.group(1)?.replace(Regex("[^0-9]"), "").orEmpty()
        val amount = digits.toIntOrNull() ?: return
        if (amount < 500) return

        val txId = "notif-${sbn.postTime}-$amount"
        executor.execute {
            postIngest(workerUrl, storeKey, wsToken, txId, amount, sbn.postTime / 1000L, pkg)
        }
    }

    private fun postIngest(
        workerUrl: String,
        storeKey: String,
        wsToken: String,
        txId: String,
        amount: Int,
        paidAtSec: Long,
        pkg: String,
    ) {
        try {
            val base = workerUrl.trimEnd('/')
            val url = URL("$base/api/qris/ingest?storeKey=${java.net.URLEncoder.encode(storeKey, "UTF-8")}")
            val conn = (url.openConnection() as HttpURLConnection).apply {
                requestMethod = "POST"
                connectTimeout = 5000
                readTimeout = 5000
                doOutput = true
                setRequestProperty("Content-Type", "application/json")
                setRequestProperty("Authorization", "Bearer $wsToken")
            }
            val payload = JSONObject().apply {
                put("transactionId", txId)
                put("amount", amount)
                put("paidAt", paidAtSec)
                put("paymentMethod", "QRIS ($pkg)")
            }.toString()
            OutputStreamWriter(conn.outputStream).use { it.write(payload) }
            conn.responseCode
            conn.disconnect()
        } catch (_: Exception) {
        }
    }

    override fun onDestroy() {
        executor.shutdownNow()
        super.onDestroy()
    }
}
