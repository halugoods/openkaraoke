import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../services/license_service.dart';
import '../services/qris_client.dart';
import '../services/quota_engine.dart';
import '../services/tv_mirror_server.dart';
import 'liquid_theme.dart';
import 'widgets/liquid_pin_field.dart';
import 'widgets/qris_scanner_sheet.dart';
import 'widgets/shopee_login_sheet.dart';

class OwnerPanelSheet extends StatefulWidget {
  final QuotaEngine engine;
  final QrisClient qrisClient;
  final TvMirrorService tvMirror;
  final LicenseService licenseService;
  final VoidCallback? onLicenseLoggedOut;

  const OwnerPanelSheet({
    super.key,
    required this.engine,
    required this.qrisClient,
    required this.tvMirror,
    required this.licenseService,
    this.onLicenseLoggedOut,
  });

  @override
  State<OwnerPanelSheet> createState() => _OwnerPanelSheetState();
}

class _OwnerPanelSheetState extends State<OwnerPanelSheet> {
  bool _unlocked = false;
  int _tab = 0;

  final _pinCtrl = LiquidPinController();

  late final TextEditingController _cafeCtrl;
  late final TextEditingController _priceCtrl;
  late final TextEditingController _workerCtrl;
  late final TextEditingController _storeKeyCtrl;
  late final TextEditingController _wsTokenCtrl;
  late final TextEditingController _staticQrisCtrl;
  late final TextEditingController _ownerPhoneCtrl;
  late final TextEditingController _tgChatCtrl;
  late final TextEditingController _waWebhookCtrl;

  // Custom Discount Bundle creation controllers
  final _pkgSongsCtrl = TextEditingController();
  final _pkgPriceCtrl = TextEditingController();
  final _pkgLabelCtrl = TextEditingController();

  bool _showManualQris = false;
  bool _busy = false;
  bool _notifOsGranted = false;
  bool _notifBridgeActive = false;
  String? _statusMsg;
  QrisValidatorStatus? _validatorStatus;
  List<ShopeeOutletInfo> _outlets = const [];
  String _selectedOutletId = 'ALL';

  static const _sysChannel = MethodChannel('com.nusa.karaoke/system');

  @override
  void initState() {
    super.initState();
    _cafeCtrl = TextEditingController(text: widget.engine.cafeName);
    _priceCtrl = TextEditingController(text: '${widget.engine.songPrice}');
    _workerCtrl = TextEditingController(text: widget.engine.workerUrl);
    _storeKeyCtrl = TextEditingController(
      text: widget.engine.storeKey.isEmpty ? 'kafe-karaoke-01' : widget.engine.storeKey,
    );
    _wsTokenCtrl = TextEditingController(text: widget.engine.wsToken);
    _staticQrisCtrl = TextEditingController(text: widget.engine.staticQris);
    _ownerPhoneCtrl = TextEditingController(text: widget.engine.ownerPhone);
    _tgChatCtrl = TextEditingController(text: widget.engine.telegramChatId);
    _waWebhookCtrl = TextEditingController(text: widget.engine.waWebhookUrl);
    _refreshValidatorStatus();
    _refreshNotifBridgeStatus();
  }

  Future<void> _refreshNotifBridgeStatus() async {
    try {
      final res = await _sysChannel.invokeMethod<Map>('isNotifListenerEnabled');
      if (!mounted || res == null) return;
      setState(() {
        _notifOsGranted = res['osGranted'] == true;
        _notifBridgeActive = res['bridgeActive'] == true;
      });
    } catch (_) {}
  }

  Future<void> _toggleNotifBridge(bool next) async {
    try {
      await _sysChannel.invokeMethod('configureNotifBridge', {
        'enabled': next,
        'workerUrl': widget.engine.workerUrl,
        'storeKey': widget.engine.storeKey,
        'wsToken': widget.engine.wsToken,
      });
      await _refreshNotifBridgeStatus();
      if (mounted) {
        setState(() {
          _statusMsg = next
              ? (_notifOsGranted
                  ? 'Listener Notifikasi QRIS cadangan aktif.'
                  : 'Aktif! Ketuk "Izinkan Akses Notifikasi" agar Android membaca notif masuk.')
              : 'Listener Notifikasi cadangan dimatikan.';
        });
      }
    } catch (_) {}
  }

  Future<void> _refreshValidatorStatus() async {
    final st = await widget.qrisClient.fetchValidatorStatus();
    if (!mounted || st == null) return;
    setState(() {
      _validatorStatus = st;
      if (st.stores.isNotEmpty) _outlets = st.stores;
      _selectedOutletId = st.selectedStoreId;
    });
  }

  @override
  void dispose() {
    _pinCtrl.dispose();
    for (final c in [
      _cafeCtrl,
      _priceCtrl,
      _workerCtrl,
      _storeKeyCtrl,
      _wsTokenCtrl,
      _staticQrisCtrl,
      _ownerPhoneCtrl,
      _tgChatCtrl,
      _waWebhookCtrl,
      _pkgSongsCtrl,
      _pkgPriceCtrl,
      _pkgLabelCtrl,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  void _checkOwnerPin([String? submitted]) {
    final entered = (submitted ?? _pinCtrl.text).trim();
    if (!widget.engine.hasOwnerPinSet) {
      if (entered.length != 6) {
        _pinCtrl.triggerError('PIN Owner baru wajib tepat 6 digit');
        return;
      }
      widget.engine.setOwnerPin(entered);
      HapticFeedback.mediumImpact();
      setState(() => _unlocked = true);
      return;
    }

    if (widget.engine.verifyOwnerPin(entered)) {
      HapticFeedback.mediumImpact();
      setState(() => _unlocked = true);
    } else {
      _pinCtrl.triggerError('PIN Owner salah — coba lagi');
    }
  }

  int? _parseDigits(String raw) {
    final clean = raw.replaceAll(RegExp(r'[^0-9]'), '');
    if (clean.isEmpty) return null;
    return int.tryParse(clean);
  }

  Future<void> _saveGeneral() async {
    final parsedPrice = _parseDigits(_priceCtrl.text);
    if (parsedPrice == null || parsedPrice < 1) {
      setState(() => _statusMsg = 'Masukkan tarif satuan yang valid (minimal Rp 1).');
      return;
    }
    await widget.engine.updateSettings(
      cafeName: _cafeCtrl.text,
      songPrice: parsedPrice,
    );
    if (widget.engine.storeKey.isNotEmpty) {
      unawaited(
        widget.qrisClient
            .configureStore(
              storeKey: widget.engine.storeKey,
              storeName: widget.engine.cafeName,
              songPrice: widget.engine.songPrice,
            )
            .catchError((_) => <String, dynamic>{}),
      );
    }
    _priceCtrl.text = '${widget.engine.songPrice}';
    HapticFeedback.mediumImpact();
    setState(
      () => _statusMsg = 'Tersimpan: ${widget.engine.cafeName} · ${formatRupiah(widget.engine.songPrice)} / lagu.',
    );
  }

  Future<void> _openChangePinDialog({required bool isOwnerPin}) async {
    final changed = await showDialog<bool>(
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.72),
      builder: (_) => _ChangePinDialog(
        title: isOwnerPin ? 'Ubah PIN Owner' : 'Ubah PIN Kasir',
        verifyOldPin: (oldPin) => isOwnerPin
            ? widget.engine.verifyOwnerPin(oldPin)
            : oldPin == widget.engine.cashierPin,
        onSaveNewPin: (newPin) async {
          await widget.engine.updateSettings(
            ownerPin: isOwnerPin ? newPin : null,
            cashierPin: isOwnerPin ? null : newPin,
          );
        },
      ),
    );
    if (changed == true && mounted) {
      setState(() => _statusMsg = isOwnerPin ? 'PIN Owner berhasil diperbarui.' : 'PIN Kasir berhasil diperbarui.');
    }
  }

  Future<void> _addCustomPackage() async {
    final songs = _parseDigits(_pkgSongsCtrl.text) ?? 0;
    final price = _parseDigits(_pkgPriceCtrl.text) ?? 0;
    if (songs < 2 || price < 1) {
      setState(() => _statusMsg = 'Isi minimal 2 lagu dan harga paket yang valid.');
      return;
    }
    final label = _pkgLabelCtrl.text.trim().isEmpty
        ? 'Paket $songs Lagu'
        : _pkgLabelCtrl.text.trim();
    final next = [
      ...widget.engine.packages,
      SongPackage(
        id: 'pkg-${DateTime.now().millisecondsSinceEpoch}',
        label: label,
        songs: songs,
        price: price,
      ),
    ];
    await widget.engine.updatePackages(next);
    _pkgSongsCtrl.clear();
    _pkgPriceCtrl.clear();
    _pkgLabelCtrl.clear();
    HapticFeedback.selectionClick();
    setState(() => _statusMsg = 'Paket diskon "$label" ditambahkan.');
  }

  Future<void> _deletePackage(String id) async {
    final next = widget.engine.packages.where((p) => p.id != id).toList();
    await widget.engine.updatePackages(next);
    setState(() {});
  }

  Future<void> _scanQrisCamera() async {
    final parsed = await showDialog<ParsedQrisInfo>(
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.78),
      builder: (_) => const QrisScannerSheet(),
    );
    if (parsed == null || !mounted) return;
    await _applyScannedQris(parsed);
  }

  Future<void> _scanQrisGallery() async {
    final parsed = await pickQrisFromGallery(context);
    if (!mounted) return;
    if (parsed == null) {
      setState(() => _statusMsg = 'QRIS valid tidak ditemukan pada gambar yang dipilih.');
      return;
    }
    await _applyScannedQris(parsed);
  }

  Future<void> _applyScannedQris(ParsedQrisInfo info) async {
    _staticQrisCtrl.text = info.rawPayload;
    await widget.engine.updateSettings(
      staticQris: info.rawPayload,
      qrisMerchantName: info.displayLabel,
    );
    await _saveQrisManual();
    if (mounted) {
      setState(() => _statusMsg = 'QRIS terdeteksi: ${info.displayLabel} & langsung aktif!');
    }
  }

  Future<void> _saveQrisManual() async {
    setState(() {
      _busy = true;
      _statusMsg = null;
    });
    try {
      final wUrl = _workerCtrl.text.trim().replaceAll(RegExp(r'/$'), '');
      final sKey = _storeKeyCtrl.text.trim();
      var token = _wsTokenCtrl.text.trim();
      final qris = _staticQrisCtrl.text.trim();
      final parsed = parseEmvQris(qris);

      widget.qrisClient.workerBaseUrl = wUrl;
      final resp = await widget.qrisClient.configureStore(
        storeKey: sKey,
        staticQris: qris,
        storeName: widget.engine.cafeName,
      );
      token = (resp['wsToken'] as String?) ?? token;
      _wsTokenCtrl.text = token;

      await widget.engine.updateSettings(
        workerUrl: wUrl,
        storeKey: sKey,
        wsToken: token,
        staticQris: qris,
        qrisMerchantName: parsed?.displayLabel,
      );
      widget.qrisClient.updateConfig(workerBaseUrl: wUrl, storeKey: sKey, wsToken: token);
      setState(() => _statusMsg = 'QRIS & Lirik Virtual tersimpan dan terhubung.');
    } catch (e) {
      setState(() => _statusMsg = 'Gagal: ${e.toString().replaceFirst('Exception: ', '')}');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _openShopeeWebViewLogin() async {
    final wUrl = _workerCtrl.text.trim().replaceAll(RegExp(r'/$'), '');
    final sKey = _storeKeyCtrl.text.trim();
    widget.qrisClient.workerBaseUrl = wUrl;

    final res = await showDialog<Map<String, dynamic>>(
      context: context,
      barrierDismissible: false,
      barrierColor: Colors.black.withValues(alpha: 0.78),
      builder: (_) => ShopeeLoginSheet(
        qrisClient: widget.qrisClient,
        storeKey: sKey,
      ),
    );
    if (res == null || !mounted) return;

    final token = (res['wsToken'] as String? ?? '').trim();
    if (token.isEmpty) return;

    _wsTokenCtrl.text = token;
    await widget.engine.updateSettings(
      workerUrl: wUrl,
      storeKey: sKey,
      wsToken: token,
    );
    widget.qrisClient.updateConfig(
      workerBaseUrl: wUrl,
      storeKey: sKey,
      wsToken: token,
    );
    final label = (res['storeName'] ?? res['merchantName'] ?? 'Aktif').toString();
    final rawStores = (res['stores'] as List?) ?? const [];
    final parsedOutlets = rawStores
        .whereType<Map>()
        .map((m) => ShopeeOutletInfo.fromJson(Map<String, dynamic>.from(m)))
        .toList();
    setState(() {
      if (parsedOutlets.isNotEmpty) _outlets = parsedOutlets;
      _selectedOutletId = (res['selectedStoreId'] as String?) ?? 'ALL';
      _statusMsg = 'Shopee Partner ($label) terhubung 24/7! Notifikasi QRIS aktif.';
    });
    _refreshValidatorStatus();
  }

  Future<void> _selectShopeeOutlet(String outletId) async {
    setState(() {
      _selectedOutletId = outletId;
      _busy = true;
    });
    try {
      await widget.qrisClient.configureStore(
        storeKey: _storeKeyCtrl.text.trim(),
        selectedStoreId: outletId,
      );
      if (!mounted) return;
      final pickedName = outletId == 'ALL'
          ? 'Semua Outlet'
          : _outlets.firstWhere((o) => o.storeId == outletId, orElse: () => const ShopeeOutletInfo(storeId: '', storeName: '')).storeName;
      setState(() => _statusMsg = 'Filter mutasi Shopee diset ke: $pickedName');
    } catch (e) {
      if (mounted) {
        setState(() => _statusMsg = 'Gagal mengubah outlet: ${e.toString().replaceFirst('Exception: ', '')}');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 18),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 640, maxHeight: 660),
        child: LiquidGlassBox(
          borderRadius: 28,
          blur: 30,
          padding: const EdgeInsets.all(22),
          child: _unlocked ? _buildUnlocked() : _buildPinGate(),
        ),
      ),
    );
  }

  Widget _buildPinGate() {
    final needsSetup = !widget.engine.hasOwnerPinSet;
    return SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  needsSetup ? 'Buat PIN Owner' : 'Panel Owner',
                  style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w900),
                ),
              ),
              GlassCircleButton(icon: Icons.close_rounded, size: 36, onTap: () => Navigator.pop(context)),
            ],
          ),
          const SizedBox(height: 16),
          // SECURITY: Strict 6-digit PIN — auto-verifies on 6th digit, vibrates & resets on wrong PIN, zero default hint
          LiquidPinField(
            label: needsSetup ? 'Buat PIN Owner Baru (6 digit)' : 'Masukkan 6 Digit PIN Owner',
            helperText: needsSetup
                ? 'Otomatis tersimpan saat 6 digit terisi'
                : 'Otomatis terbuka saat 6 digit benar',
            controller: _pinCtrl,
            autofocus: true,
            onCompleted: (pin) => _checkOwnerPin(pin),
          ),
          const SizedBox(height: 18),
          FilledButton(
            onPressed: () => _checkOwnerPin(),
            style: FilledButton.styleFrom(
              backgroundColor: LiquidColors.lime,
              foregroundColor: LiquidColors.inkDark,
              padding: const EdgeInsets.symmetric(vertical: 14),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
            ),
            child: Text(
              needsSetup ? 'Simpan PIN & Masuk' : 'Buka Pengaturan Owner',
              style: const TextStyle(fontWeight: FontWeight.w900),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildUnlocked() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            const Expanded(child: Text('Panel Owner', style: TextStyle(fontSize: 19, fontWeight: FontWeight.w900))),
            GlassCircleButton(icon: Icons.close_rounded, size: 36, onTap: () => Navigator.pop(context)),
          ],
        ),
        const SizedBox(height: 12),
        // Distinct thick frosted Liquid Glass 3-tab segmented switch
        Container(
          padding: const EdgeInsets.all(5),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            color: const Color(0x24FFFFFF),
            border: Border.all(color: const Color(0x46FFFFFF), width: 1.25),
            boxShadow: const [
              BoxShadow(
                color: Color(0x3D000000),
                blurRadius: 16,
                offset: Offset(0, 6),
              ),
            ],
          ),
          child: Row(
            children: [
              _buildOwnerTabPill(0, 'Omzet & Akun'),
              const SizedBox(width: 4),
              _buildOwnerTabPill(1, 'Tarif & Paket'),
              const SizedBox(width: 4),
              _buildOwnerTabPill(2, 'QRIS Shopee'),
            ],
          ),
        ),
        const SizedBox(height: 14),
        if (_statusMsg != null)
          Container(
            margin: const EdgeInsets.only(bottom: 12),
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: LiquidColors.limeSoft,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: LiquidColors.lime),
            ),
            child: Text(_statusMsg!, style: const TextStyle(color: LiquidColors.lime, fontSize: 12.5, fontWeight: FontWeight.w700)),
          ),
        Expanded(
          child: SingleChildScrollView(
            child: _tab == 0
                ? _buildRevenueAndLicenseTab()
                : _tab == 1
                    ? _buildPricingAndPackagesTab()
                    : _buildQrisTab(),
          ),
        ),
      ],
    );
  }

  Widget _buildOwnerTabPill(int idx, String label) {
    final active = _tab == idx;
    return Expanded(
      child: GestureDetector(
        onTap: () {
          if (!active) {
            HapticFeedback.selectionClick();
            setState(() => _tab = idx);
          }
        },
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOutCubic,
          padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 6),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(13),
            color: active ? LiquidColors.lime : Colors.transparent,
            boxShadow: active
                ? [
                    BoxShadow(
                      color: LiquidColors.lime.withValues(alpha: 0.28),
                      blurRadius: 12,
                      offset: const Offset(0, 3),
                    ),
                  ]
                : null,
          ),
          alignment: Alignment.center,
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w900,
              color: active ? LiquidColors.inkDark : LiquidColors.ink,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildRevenueAndLicenseTab() {
    final lic = widget.licenseService.state;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            _metric('Omzet Hari Ini', formatRupiah(widget.engine.todayTotalRevenue), LiquidColors.lime),
            _metric('QRIS', formatRupiah(widget.engine.todayQrisRevenue), Colors.white),
            _metric('Tunai', formatRupiah(widget.engine.todayCashRevenue), Colors.white),
            _metric('Lagu Terjual', '${widget.engine.todaySongsSold} lagu', LiquidColors.limePale),
          ],
        ),
        const SizedBox(height: 14),

        // Commercial License & Account Identity Card
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: const Color(0x66070905),
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: LiquidColors.glassBorderSoft),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Expanded(
                    child: Text('Identitas Lisensi OpenKaraoke', style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w800)),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(
                      color: LiquidColors.limeSoft,
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(color: LiquidColors.lime),
                    ),
                    child: Text(
                      (lic?.plan ?? 'trial').toUpperCase(),
                      style: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.w900, color: LiquidColors.lime),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text('Email: ${lic?.email ?? '-'}', style: const TextStyle(fontSize: 12.5, color: LiquidColors.muted)),
              Text('Kode: ${lic?.maskedCode ?? '-'}', style: const TextStyle(fontSize: 12.5, color: LiquidColors.muted)),
              Text('ID Ruang Lirik Virtual: ${widget.engine.storeKey}', style: const TextStyle(fontSize: 12.5, color: LiquidColors.lime)),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  OutlinedButton.icon(
                    onPressed: () async {
                      await widget.licenseService.deactivateLocal();
                      if (!mounted) return;
                      Navigator.pop(context);
                      widget.onLicenseLoggedOut?.call();
                    },
                    style: OutlinedButton.styleFrom(
                      foregroundColor: LiquidColors.danger,
                      side: const BorderSide(color: LiquidColors.danger),
                    ),
                    icon: const Icon(Icons.logout_rounded, size: 17),
                    label: const Text('Ganti Akun / Aktivasi Lisensi Baru', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700)),
                  ),
                  if (widget.engine.remainingSongs > 0)
                    OutlinedButton.icon(
                      onPressed: () async {
                        final ok = await showDialog<bool>(
                          context: context,
                          builder: (ctx) => AlertDialog(
                            backgroundColor: LiquidColors.bgElevated,
                            title: const Text('Hapus Sisa Kuota Lagu?'),
                            content: Text('Sisa ${widget.engine.remainingSongs} lagu akan di-reset ke 0 dan antrean lokal dikosongkan.'),
                            actions: [
                              TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Batal')),
                              FilledButton(
                                onPressed: () => Navigator.pop(ctx, true),
                                style: FilledButton.styleFrom(backgroundColor: LiquidColors.danger, foregroundColor: Colors.white),
                                child: const Text('Hapus Kuota'),
                              ),
                            ],
                          ),
                        );
                        if (ok == true) {
                          await widget.engine.clearRemainingQuota();
                          if (!mounted) return;
                          setState(() => _statusMsg = 'Sisa kuota lagu berhasil di-reset ke 0.');
                        }
                      },
                      style: OutlinedButton.styleFrom(
                        foregroundColor: LiquidColors.danger,
                        side: BorderSide(color: LiquidColors.danger.withValues(alpha: 0.7)),
                      ),
                      icon: const Icon(Icons.delete_sweep_rounded, size: 17),
                      label: Text('Hapus Sisa Kuota (${widget.engine.remainingSongs})', style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800)),
                    ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),

        // Daily Omzet Report Targets (WhatsApp 1-Tap & Serverless Cron Telegram/whatsmeow)
        Container(
          padding: const EdgeInsets.all(15),
          decoration: BoxDecoration(
            color: const Color(0x52070905),
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: LiquidColors.glassBorderSoft),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Laporan Omzet Harian (WA / Telegram)', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800)),
              const SizedBox(height: 10),
              LiquidFormField(
                label: 'No. WhatsApp Owner',
                controller: _ownerPhoneCtrl,
                hint: '628123456789',
                keyboardType: TextInputType.phone,
              ),
              const SizedBox(height: 8),
              LiquidFormField(
                label: 'Telegram Chat ID (opsional)',
                controller: _tgChatCtrl,
                hint: 'Contoh: 512345678',
              ),
              const SizedBox(height: 8),
              LiquidFormField(
                label: 'Webhook WA / whatsmeow (opsional)',
                controller: _waWebhookCtrl,
                hint: 'https://server-wa-anda/send',
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.icon(
                    onPressed: () async {
                      await widget.engine.updateSettings(
                        ownerPhone: _ownerPhoneCtrl.text,
                        telegramChatId: _tgChatCtrl.text,
                        waWebhookUrl: _waWebhookCtrl.text,
                      );
                      if (widget.engine.storeKey.isNotEmpty) {
                        unawaited(
                          widget.qrisClient
                              .configureStore(
                                storeKey: widget.engine.storeKey,
                                ownerPhone: widget.engine.ownerPhone,
                                telegramChatId: widget.engine.telegramChatId,
                                waWebhookUrl: widget.engine.waWebhookUrl,
                              )
                              .catchError((_) => <String, dynamic>{}),
                        );
                      }
                      final phone = widget.engine.ownerPhone;
                      final summary = [
                        'Rekap Omzet OpenKaraoke (${widget.engine.cafeName})',
                        'QRIS: ${formatRupiah(widget.engine.todayQrisRevenue)}',
                        'Tunai: ${formatRupiah(widget.engine.todayCashRevenue)}',
                        'Total: ${formatRupiah(widget.engine.todayTotalRevenue)} (${widget.engine.todaySongsSold} lagu)',
                      ].join('\n');
                      if (phone.isNotEmpty) {
                        final waUrl = 'https://wa.me/$phone?text=${Uri.encodeComponent(summary)}';
                        await _sysChannel.invokeMethod('openExternalUrl', {'url': waUrl}).catchError((_) {});
                      }
                      final autoRes = await widget.qrisClient.sendDailyOmzetNow();
                      if (!mounted) return;
                      setState(() {
                        _statusMsg = phone.isNotEmpty
                            ? 'Target laporan disimpan & WhatsApp dibuka.'
                            : (autoRes?['sentTg'] == true || autoRes?['sentWa'] == true
                                ? 'Rekap otomatis berhasil dikirim!'
                                : 'Target laporan disimpan.');
                      });
                    },
                    style: FilledButton.styleFrom(
                      backgroundColor: LiquidColors.lime,
                      foregroundColor: LiquidColors.inkDark,
                    ),
                    icon: const Icon(Icons.send_rounded, size: 17),
                    label: const Text('Kirim Rekap Omzet', style: TextStyle(fontWeight: FontWeight.w900)),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),

        // Kiosk / App Pinning Control Card (plain-language explanation)
        Container(
          padding: const EdgeInsets.all(15),
          decoration: BoxDecoration(
            color: const Color(0x52070905),
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: LiquidColors.glassBorderSoft),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Kunci Layar Tablet (Mode Kiosk)', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800)),
              const SizedBox(height: 4),
              const Text(
                'Mengunci tablet kafe agar pengunjung hanya bisa memakai OpenKaraoke — tombol Home & Back dinonaktifkan supaya tidak bisa keluar ke aplikasi lain.',
                style: TextStyle(fontSize: 12, color: LiquidColors.muted, height: 1.45),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  OutlinedButton.icon(
                    onPressed: () async {
                      await TvMirrorService.startKiosk();
                      setState(() => _statusMsg = 'Layar tablet dikunci di OpenKaraoke.');
                    },
                    style: OutlinedButton.styleFrom(side: const BorderSide(color: LiquidColors.glassBorder), foregroundColor: LiquidColors.ink),
                    icon: const Icon(Icons.lock_outline, size: 17),
                    label: const Text('Kunci Layar'),
                  ),
                  OutlinedButton.icon(
                    onPressed: () async {
                      await TvMirrorService.stopKiosk();
                      setState(() => _statusMsg = 'Kunci layar tablet dilepas.');
                    },
                    style: OutlinedButton.styleFrom(side: const BorderSide(color: LiquidColors.glassBorderSoft), foregroundColor: LiquidColors.muted),
                    icon: const Icon(Icons.lock_open_rounded, size: 17),
                    label: const Text('Lepas Kunci'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _metric(String label, String val, Color color) {
    return Container(
      width: 136,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0x66070905),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: LiquidColors.glassBorderSoft),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: const TextStyle(fontSize: 11, color: LiquidColors.muted)),
          const SizedBox(height: 4),
          Text(val, style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w900, color: color)),
        ],
      ),
    );
  }

  Widget _buildPricingAndPackagesTab() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        LiquidFormField(label: 'Nama Kafe', controller: _cafeCtrl),
        const SizedBox(height: 10),
        LiquidFormField(label: 'Harga Satuan per Lagu (Rp)', controller: _priceCtrl, keyboardType: TextInputType.number),
        const SizedBox(height: 12),
        FilledButton(
          onPressed: _saveGeneral,
          style: FilledButton.styleFrom(
            backgroundColor: LiquidColors.lime,
            foregroundColor: LiquidColors.inkDark,
            padding: const EdgeInsets.symmetric(vertical: 13),
          ),
          child: const Text('Simpan Nama & Tarif', style: TextStyle(fontWeight: FontWeight.w900)),
        ),
        const SizedBox(height: 14),
        const Text('Keamanan PIN (6 Digit)', style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800)),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                onPressed: () => _openChangePinDialog(isOwnerPin: true),
                style: OutlinedButton.styleFrom(
                  foregroundColor: LiquidColors.ink,
                  side: const BorderSide(color: LiquidColors.glassBorder),
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                ),
                icon: const Icon(Icons.lock_reset_rounded, size: 17, color: LiquidColors.lime),
                label: const Text('Ubah PIN Owner', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800)),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: OutlinedButton.icon(
                onPressed: () => _openChangePinDialog(isOwnerPin: false),
                style: OutlinedButton.styleFrom(
                  foregroundColor: LiquidColors.ink,
                  side: const BorderSide(color: LiquidColors.glassBorder),
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                ),
                icon: const Icon(Icons.pin_outlined, size: 17, color: LiquidColors.lime),
                label: const Text('Ubah PIN Kasir', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800)),
              ),
            ),
          ],
        ),
        const Divider(height: 28, color: LiquidColors.glassBorderSoft),

        const Text('Paket Diskon Custom (Bebas Atur)', style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w900)),
        const SizedBox(height: 4),
        const Text(
          'Pengunjung tetap bisa beli bebas mulai 1 lagu; paket di bawah tampil sebagai pilihan diskon hemat.',
          style: TextStyle(fontSize: 12, color: LiquidColors.muted),
        ),
        const SizedBox(height: 10),

        ...widget.engine.packages.map((p) {
          final save = p.savingsAgainst(widget.engine.songPrice);
          return Container(
            margin: const EdgeInsets.only(bottom: 8),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: const Color(0x66070905),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: LiquidColors.glassBorderSoft),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('${p.label} · ${p.songs} Lagu', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5)),
                      Text(
                        '${formatRupiah(p.price)}${save > 0 ? ' (Hemat ${formatRupiah(save)})' : ''}',
                        style: const TextStyle(fontSize: 12, color: LiquidColors.lime),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  onPressed: () => _deletePackage(p.id),
                  icon: const Icon(Icons.delete_outline_rounded, color: LiquidColors.danger, size: 20),
                ),
              ],
            ),
          );
        }),

        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: LiquidFormField(label: 'Jml Lagu', controller: _pkgSongsCtrl, hint: '10', keyboardType: TextInputType.number),
            ),
            const SizedBox(width: 8),
            Expanded(
              flex: 2,
              child: LiquidFormField(label: 'Harga Diskon (Rp)', controller: _pkgPriceCtrl, hint: '25000', keyboardType: TextInputType.number),
            ),
          ],
        ),
        const SizedBox(height: 8),
        LiquidFormField(label: 'Nama Paket (opsional)', controller: _pkgLabelCtrl, hint: 'Contoh: Paket Ramean'),
        const SizedBox(height: 10),
        OutlinedButton.icon(
          onPressed: _addCustomPackage,
          style: OutlinedButton.styleFrom(
            foregroundColor: LiquidColors.lime,
            side: const BorderSide(color: LiquidColors.lime),
            padding: const EdgeInsets.symmetric(vertical: 12),
          ),
          icon: const Icon(Icons.add_rounded, size: 18),
          label: const Text('Tambah Paket Diskon', style: TextStyle(fontWeight: FontWeight.w800)),
        ),
      ],
    );
  }

  Widget _buildQrisTab() {
    final hasQris = widget.engine.staticQris.isNotEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Scan / Pick QRIS Image Card (ZERO manual EMV string copy-paste needed!)
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: hasQris ? LiquidColors.limeSoft : const Color(0x66070905),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: hasQris ? LiquidColors.lime : LiquidColors.glassBorderSoft),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    hasQris ? Icons.verified_rounded : Icons.qr_code_scanner_rounded,
                    color: LiquidColors.lime,
                    size: 20,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      hasQris
                          ? 'QRIS Aktif: ${widget.engine.qrisMerchantName.isNotEmpty ? widget.engine.qrisMerchantName : 'Terhubung'}'
                          : 'Scan Gambar QRIS Statis Kafe',
                      style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              const Text(
                'Scan langsung papan QRIS lewat kamera atau pilih foto QRIS dari galeri — sistem otomatis membaca data merchant.',
                style: TextStyle(fontSize: 12, color: LiquidColors.muted),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: _busy ? null : _scanQrisCamera,
                      style: FilledButton.styleFrom(
                        backgroundColor: LiquidColors.lime,
                        foregroundColor: LiquidColors.inkDark,
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
                      ),
                      icon: const Icon(Icons.camera_alt_outlined, size: 18),
                      label: const Text('Scan Kamera', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontWeight: FontWeight.w900)),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _busy ? null : _scanQrisGallery,
                      style: OutlinedButton.styleFrom(
                        foregroundColor: LiquidColors.ink,
                        side: const BorderSide(color: LiquidColors.glassBorder),
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
                      ),
                      icon: const Icon(Icons.photo_library_outlined, size: 18, color: LiquidColors.lime),
                      label: const Text('Dari Galeri', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontWeight: FontWeight.w800)),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        GestureDetector(
          onTap: () => setState(() => _showManualQris = !_showManualQris),
          child: Text(
            _showManualQris ? 'Sembunyikan pengaturan lanjutan ▲' : 'Pengaturan lanjutan / input manual ▼',
            style: const TextStyle(fontSize: 12, color: LiquidColors.muted, fontWeight: FontWeight.w600),
          ),
        ),
        if (_showManualQris) ...[
          const SizedBox(height: 10),
          LiquidFormField(label: 'URL Serverless Worker', controller: _workerCtrl),
          const SizedBox(height: 8),
          LiquidFormField(label: 'ID Ruang (storeKey)', controller: _storeKeyCtrl),
          const SizedBox(height: 8),
          LiquidFormField(label: 'String QRIS Statis (opsional)', controller: _staticQrisCtrl, maxLines: 2),
          const SizedBox(height: 10),
          FilledButton(
            onPressed: _busy ? null : _saveQrisManual,
            style: FilledButton.styleFrom(backgroundColor: LiquidColors.lime, foregroundColor: LiquidColors.inkDark, padding: const EdgeInsets.symmetric(vertical: 12)),
            child: Text(_busy ? 'Menyimpan...' : 'Simpan Pengaturan Manual', style: const TextStyle(fontWeight: FontWeight.w900)),
          ),
        ],
        const Divider(height: 26, color: LiquidColors.glassBorderSoft),
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: widget.engine.wsToken.isNotEmpty ? LiquidColors.limeSoft : const Color(0x66070905),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: widget.engine.wsToken.isNotEmpty ? LiquidColors.lime : LiquidColors.glassBorderSoft,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    (_validatorStatus?.circuitOpen == true || _validatorStatus?.sessionStatus == 'expired')
                        ? Icons.warning_amber_rounded
                        : widget.engine.wsToken.isNotEmpty
                            ? Icons.cloud_done_rounded
                            : Icons.storefront_rounded,
                    color: (_validatorStatus?.circuitOpen == true || _validatorStatus?.sessionStatus == 'expired')
                        ? LiquidColors.danger
                        : LiquidColors.lime,
                    size: 20,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      (_validatorStatus?.circuitOpen == true || _validatorStatus?.sessionStatus == 'expired')
                          ? 'Sesi Shopee Perlu Login Ulang'
                          : (_validatorStatus?.validatorOk == true || widget.engine.wsToken.isNotEmpty)
                              ? 'Shopee Partner Terhubung 24/7'
                              : 'Hubungkan Shopee Partner',
                      style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 5),
              Text(
                (_validatorStatus?.circuitOpen == true && _validatorStatus?.circuitReason != null)
                    ? _validatorStatus!.circuitReason!
                    : 'Login langsung lewat halaman resmi Shopee Partner menggunakan Nomor HP & OTP (tanpa password). Jika koneksi terganggu/expired, QRIS otomatis nonaktif demi keamanan.',
                style: const TextStyle(fontSize: 12, color: LiquidColors.muted, height: 1.4),
              ),
              if (_outlets.length <= 1 && _validatorStatus?.sessionStatus == 'connected') ...[
                const SizedBox(height: 8),
                const Text(
                  'Mode Outlet: Merchant Utama (otomatis mendeteksi seluruh pembayaran masuk)',
                  style: TextStyle(fontSize: 11, color: LiquidColors.lime, fontWeight: FontWeight.w700),
                ),
              ],
              if (_outlets.length > 1) ...[
                const SizedBox(height: 10),
                const Text('Outlet Shopee Dipantau:', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800, color: LiquidColors.ink)),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    ChoiceChip(
                      label: const Text('Semua Outlet'),
                      selected: _selectedOutletId == 'ALL',
                      onSelected: _busy ? null : (_) => _selectShopeeOutlet('ALL'),
                      selectedColor: LiquidColors.lime,
                      labelStyle: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w800,
                        color: _selectedOutletId == 'ALL' ? LiquidColors.inkDark : LiquidColors.ink,
                      ),
                      backgroundColor: const Color(0x44070905),
                    ),
                    ..._outlets.map((o) {
                      final active = _selectedOutletId == o.storeId;
                      return ChoiceChip(
                        label: Text(o.storeName.isNotEmpty ? o.storeName : o.storeId),
                        selected: active,
                        onSelected: _busy ? null : (_) => _selectShopeeOutlet(o.storeId),
                        selectedColor: LiquidColors.lime,
                        labelStyle: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w800,
                          color: active ? LiquidColors.inkDark : LiquidColors.ink,
                        ),
                        backgroundColor: const Color(0x44070905),
                      );
                    }),
                  ],
                ),
              ],
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: _busy ? null : _openShopeeWebViewLogin,
                  style: FilledButton.styleFrom(
                    backgroundColor: LiquidColors.lime,
                    foregroundColor: LiquidColors.inkDark,
                    padding: const EdgeInsets.symmetric(vertical: 13),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                  ),
                  icon: const Icon(Icons.login_rounded, size: 18),
                  label: Text(
                    widget.engine.wsToken.isNotEmpty
                        ? 'Hubungkan Ulang Shopee Partner'
                        : 'Login Shopee Partner (Nomor HP + OTP)',
                    style: const TextStyle(fontWeight: FontWeight.w900),
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),

        // Dual-Source Backup: Built-in NotificationListenerService + External HP Bridge
        Container(
          padding: const EdgeInsets.all(15),
          decoration: BoxDecoration(
            color: const Color(0x52070905),
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: LiquidColors.glassBorderSoft),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Expanded(
                    child: Text('Cadangan Pembaca Notifikasi HP', style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800)),
                  ),
                  Switch.adaptive(
                    value: _notifBridgeActive,
                    activeTrackColor: LiquidColors.lime,
                    onChanged: _toggleNotifBridge,
                  ),
                ],
              ),
              const Text(
                'Jika aplikasi Shopee/QRIS terinstal di perangkat ini, aktifkan izin notifikasi agar nominal masuk langsung terbaca < 1 detik. Jika notif masuk di HP lain, salin Endpoint & Token untuk forwarder HP tersebut.',
                style: TextStyle(fontSize: 11.5, color: LiquidColors.muted, height: 1.4),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  OutlinedButton.icon(
                    onPressed: () async {
                      await _sysChannel.invokeMethod('openNotifListenerSettings').catchError((_) {});
                      await Future.delayed(const Duration(milliseconds: 600));
                      await _refreshNotifBridgeStatus();
                    },
                    style: OutlinedButton.styleFrom(side: const BorderSide(color: LiquidColors.glassBorder), foregroundColor: LiquidColors.ink),
                    icon: Icon(_notifOsGranted ? Icons.check_circle_rounded : Icons.notifications_active_outlined, size: 17, color: _notifOsGranted ? LiquidColors.lime : LiquidColors.ink),
                    label: Text(_notifOsGranted ? 'Izin Notifikasi Aktif' : 'Izinkan Akses Notifikasi'),
                  ),
                  OutlinedButton.icon(
                    onPressed: () {
                      final ingestUrl = '${widget.engine.workerUrl}/api/qris/ingest?storeKey=${Uri.encodeComponent(widget.engine.storeKey)}';
                      Clipboard.setData(ClipboardData(text: 'URL: $ingestUrl\nAuthorization: Bearer ${widget.engine.wsToken}'));
                      HapticFeedback.selectionClick();
                      setState(() => _statusMsg = 'Ingest URL & Bearer Token disalin untuk HP Kasir.');
                    },
                    style: OutlinedButton.styleFrom(side: const BorderSide(color: LiquidColors.glassBorderSoft), foregroundColor: LiquidColors.lime),
                    icon: const Icon(Icons.copy_rounded, size: 16),
                    label: const Text('Salin Bridge HP Kasir'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Clean 3-step Change PIN modal:
/// Step 0: Verify Old PIN (6 digits) -> Step 1: Enter New PIN (6 digits) -> Step 2: Confirm New PIN (6 digits).
class _ChangePinDialog extends StatefulWidget {
  final String title;
  final bool Function(String oldPin) verifyOldPin;
  final Future<void> Function(String newPin) onSaveNewPin;

  const _ChangePinDialog({
    required this.title,
    required this.verifyOldPin,
    required this.onSaveNewPin,
  });

  @override
  State<_ChangePinDialog> createState() => _ChangePinDialogState();
}

class _ChangePinDialogState extends State<_ChangePinDialog> {
  final _ctrl = LiquidPinController();
  int _step = 0; // 0 = old PIN, 1 = new PIN, 2 = confirm new PIN
  String _newPin = '';

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  Future<void> _onCompleted(String pin) async {
    if (_step == 0) {
      if (!widget.verifyOldPin(pin)) {
        _ctrl.triggerError('PIN lama salah — coba lagi');
        return;
      }
      HapticFeedback.selectionClick();
      _ctrl.clear();
      setState(() => _step = 1);
    } else if (_step == 1) {
      _newPin = pin;
      HapticFeedback.selectionClick();
      _ctrl.clear();
      setState(() => _step = 2);
    } else {
      if (pin != _newPin) {
        _ctrl.triggerError('Konfirmasi PIN baru tidak cocok — ulangi');
        return;
      }
      await widget.onSaveNewPin(pin);
      HapticFeedback.mediumImpact();
      if (mounted) Navigator.of(context).pop(true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final stepTitle = switch (_step) {
      0 => 'Langkah 1/3 · Masukkan PIN Lama (6 digit)',
      1 => 'Langkah 2/3 · Masukkan PIN Baru (6 digit)',
      _ => 'Langkah 3/3 · Ulangi PIN Baru (6 digit)',
    };

    return Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: const EdgeInsets.symmetric(horizontal: 22),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 400),
        child: LiquidGlassBox(
          borderRadius: 24,
          blur: 30,
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(widget.title, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w900)),
                  ),
                  GlassCircleButton(
                    icon: Icons.close_rounded,
                    size: 34,
                    onTap: () => Navigator.of(context).pop(false),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              LiquidPinField(
                key: ValueKey(_step),
                label: stepTitle,
                controller: _ctrl,
                autofocus: true,
                onCompleted: _onCompleted,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
