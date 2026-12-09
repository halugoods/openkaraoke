import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:webview_flutter/webview_flutter.dart';
import '../../services/qris_client.dart';
import '../liquid_theme.dart';

/// Official In-App Shopee Partner WebView Login.
/// Lets the owner complete Shopee's official Phone + OTP + Captcha verification cleanly,
/// then reads the authenticated session cookies via native Android CookieManager and imports
/// them into the 24/7 serverless nusa-qris Cloudflare Worker.
class ShopeeLoginSheet extends StatefulWidget {
  final QrisClient qrisClient;
  final String storeKey;

  const ShopeeLoginSheet({
    super.key,
    required this.qrisClient,
    required this.storeKey,
  });

  @override
  State<ShopeeLoginSheet> createState() => _ShopeeLoginSheetState();
}

class _ShopeeLoginSheetState extends State<ShopeeLoginSheet> {
  static const _sysChannel = MethodChannel('com.nusa.karaoke/system');
  static const _partnerUrl = 'https://partner.shopee.co.id/';

  late final WebViewController _webCtrl;
  Timer? _cookiePoll;
  bool _pageLoading = true;
  bool _syncing = false;
  bool _imported = false;
  String? _statusMsg;
  String? _errorMsg;

  @override
  void initState() {
    super.initState();
    _webCtrl = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(const Color(0xFF0A0E08))
      ..setUserAgent(
        'Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 '
        '(KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36',
      )
      ..setNavigationDelegate(
        NavigationDelegate(
          onPageStarted: (_) {
            if (mounted) setState(() => _pageLoading = true);
          },
          onPageFinished: (_) {
            if (mounted) setState(() => _pageLoading = false);
            _checkAndImportCookies(silent: true);
          },
          onWebResourceError: (err) {
            if (mounted && err.isForMainFrame == true) {
              setState(() => _errorMsg = 'Halaman gagal dimuat (${err.description}). Pastikan koneksi internet aktif.');
            }
          },
        ),
      )
      ..loadRequest(Uri.parse(_partnerUrl));

    // Gently poll native CookieManager every 2 seconds while owner logs in (handles SPA login without reload)
    _cookiePoll = Timer.periodic(const Duration(seconds: 2), (_) {
      _checkAndImportCookies(silent: true);
    });
  }

  @override
  void dispose() {
    _cookiePoll?.cancel();
    super.dispose();
  }

  Future<void> _checkAndImportCookies({required bool silent}) async {
    if (_syncing || _imported || !mounted) return;
    try {
      final raw = await _sysChannel.invokeMethod<dynamic>('getWebViewCookies');
      final map = raw is Map ? Map<String, dynamic>.from(raw) : const <String, dynamic>{};
      final partnerCookies = (map['partnerCookies'] as String? ?? '').trim();
      final payCookies = (map['payCookies'] as String? ?? '').trim();

      final hasToken = partnerCookies.contains('__shopee_partner_website_x_token_live=');
      if (!hasToken) {
        if (!silent && mounted) {
          setState(() {
            _errorMsg = 'Sesi login Shopee Partner belum terdeteksi. Selesaikan login Nomor HP & OTP di halaman atas terlebih dulu.';
          });
        }
        return;
      }

      _cookiePoll?.cancel();
      setState(() {
        _syncing = true;
        _errorMsg = null;
        _statusMsg = 'Sesi Shopee Partner terdeteksi! Menghubungkan ke server 24/7...';
      });

      final res = await widget.qrisClient.importShopeeSession(
        storeKey: widget.storeKey,
        partnerCookies: partnerCookies,
        payCookies: payCookies,
      );

      _imported = true;
      HapticFeedback.heavyImpact();
      if (!mounted) return;
      Navigator.of(context).pop(res);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _syncing = false;
        _statusMsg = null;
        _errorMsg = 'Gagal sinkronisasi sesi: ${e.toString().replaceFirst('Exception: ', '')}';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.of(context).size;
    return Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
      child: SizedBox(
        width: (size.width - 24).clamp(320.0, 680.0),
        height: (size.height - 28).clamp(420.0, 780.0),
        child: LiquidGlassBox(
          borderRadius: 26,
          blur: 28,
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Container(
                    width: 34,
                    height: 34,
                    decoration: const BoxDecoration(
                      shape: BoxShape.circle,
                      color: LiquidColors.lime,
                    ),
                    child: const Icon(Icons.storefront_rounded, size: 18, color: LiquidColors.inkDark),
                  ),
                  const SizedBox(width: 10),
                  const Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Login Shopee Partner',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w900),
                        ),
                        Text(
                          'Masuk dengan Nomor HP & OTP — otomatis tersinkron 24/7',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 11, color: LiquidColors.muted),
                        ),
                      ],
                    ),
                  ),
                  GlassCircleButton(
                    icon: Icons.refresh_rounded,
                    size: 34,
                    onTap: () => _webCtrl.reload(),
                    tooltip: 'Muat Ulang',
                  ),
                  const SizedBox(width: 6),
                  GlassCircleButton(
                    icon: Icons.close_rounded,
                    size: 34,
                    onTap: () => Navigator.of(context).pop(null),
                  ),
                ],
              ),
              const SizedBox(height: 10),

              if (_statusMsg != null)
                Container(
                  margin: const EdgeInsets.only(bottom: 8),
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                  decoration: BoxDecoration(
                    color: LiquidColors.limeSoft,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: LiquidColors.lime),
                  ),
                  child: Row(
                    children: [
                      const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2, color: LiquidColors.lime),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          _statusMsg!,
                          style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: LiquidColors.lime),
                        ),
                      ),
                    ],
                  ),
                ),

              if (_errorMsg != null)
                Container(
                  margin: const EdgeInsets.only(bottom: 8),
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                    color: const Color(0x28FB7185),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: LiquidColors.danger),
                  ),
                  child: Text(
                    _errorMsg!,
                    style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: LiquidColors.danger),
                  ),
                ),

              Expanded(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(18),
                  child: Stack(
                    children: [
                      WebViewWidget(controller: _webCtrl),
                      if (_pageLoading)
                        const Positioned(
                          top: 0,
                          left: 0,
                          right: 0,
                          child: LinearProgressIndicator(
                            minHeight: 3,
                            color: LiquidColors.lime,
                            backgroundColor: Color(0x44000000),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 10),
              FilledButton.icon(
                onPressed: _syncing ? null : () => _checkAndImportCookies(silent: false),
                style: FilledButton.styleFrom(
                  backgroundColor: LiquidColors.lime,
                  foregroundColor: LiquidColors.inkDark,
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                ),
                icon: Icon(_syncing ? Icons.sync_rounded : Icons.verified_user_outlined, size: 18),
                label: Text(
                  _syncing ? 'Menyinkronkan Sesi...' : 'Sudah Masuk? Sinkronkan Sesi Sekarang',
                  style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 13),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
