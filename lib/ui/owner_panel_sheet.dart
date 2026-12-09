import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../services/license_service.dart';
import '../services/qris_client.dart';
import '../services/quota_engine.dart';
import '../services/tv_mirror_server.dart';
import 'liquid_theme.dart';
import 'widgets/liquid_pin_field.dart';
import 'widgets/qris_scanner_sheet.dart';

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

  // Custom Discount Bundle creation controllers
  final _pkgSongsCtrl = TextEditingController();
  final _pkgPriceCtrl = TextEditingController();
  final _pkgLabelCtrl = TextEditingController();

  final _phoneCtrl = TextEditingController();
  final _otpCtrl = TextEditingController();
  bool _otpSent = false;
  bool _showManualQris = false;
  bool _busy = false;
  String? _statusMsg;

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
      _pkgSongsCtrl,
      _pkgPriceCtrl,
      _pkgLabelCtrl,
      _phoneCtrl,
      _otpCtrl,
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

  Future<void> _saveGeneral() async {
    await widget.engine.updateSettings(
      cafeName: _cafeCtrl.text,
      songPrice: int.tryParse(_priceCtrl.text.trim()),
    );
    HapticFeedback.mediumImpact();
    setState(() => _statusMsg = 'Nama kafe & tarif satuan tersimpan.');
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
    final songs = int.tryParse(_pkgSongsCtrl.text.trim()) ?? 0;
    final price = int.tryParse(_pkgPriceCtrl.text.trim()) ?? 0;
    if (songs < 2 || price < 500) {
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

  Future<void> _requestShopeeOtp() async {
    final phone = _phoneCtrl.text.trim();
    if (phone.length < 9) {
      setState(() => _statusMsg = 'Masukkan nomor HP Shopee Partner yang valid (contoh: 0812xxxxxxxx).');
      return;
    }
    setState(() {
      _busy = true;
      _statusMsg = null;
    });
    try {
      widget.qrisClient.workerBaseUrl = _workerCtrl.text.trim().replaceAll(RegExp(r'/$'), '');
      await widget.qrisClient.requestOtp(
        storeKey: _storeKeyCtrl.text.trim(),
        phone: phone,
        password: '',
      );
      setState(() {
        _otpSent = true;
        _statusMsg = 'OTP terkirim ke WhatsApp / SMS nomor $phone. Masukkan kode OTP di bawah.';
      });
    } catch (e) {
      setState(() => _statusMsg = 'Gagal OTP: ${e.toString().replaceFirst('Exception: ', '')}');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _verifyShopeeOtp() async {
    setState(() {
      _busy = true;
      _statusMsg = null;
    });
    try {
      final res = await widget.qrisClient.verifyOtp(
        storeKey: _storeKeyCtrl.text.trim(),
        otp: _otpCtrl.text.trim(),
      );
      Map<String, dynamic> done = res;
      if (res['status'] != 'complete') {
        final list = (res['merchants'] as List?) ?? [];
        if (list.isNotEmpty) {
          done = await widget.qrisClient.completeLogin(
            storeKey: _storeKeyCtrl.text.trim(),
            merchantId: list.first['id'] as String,
          );
        }
      }
      final token = done['wsToken'] as String;
      _wsTokenCtrl.text = token;
      await widget.engine.updateSettings(
        workerUrl: _workerCtrl.text.trim(),
        storeKey: _storeKeyCtrl.text.trim(),
        wsToken: token,
      );
      widget.qrisClient.updateConfig(
        workerBaseUrl: _workerCtrl.text.trim(),
        storeKey: _storeKeyCtrl.text.trim(),
        wsToken: token,
      );
      setState(() {
        _otpSent = false;
        _statusMsg = 'Shopee Partner (${done['merchantName'] ?? ''}) terhubung 24/7!';
      });
    } catch (e) {
      setState(() => _statusMsg = 'Verifikasi gagal: ${e.toString().replaceFirst('Exception: ', '')}');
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
        CupertinoSlidingSegmentedControl<int>(
          backgroundColor: const Color(0x66070905),
          thumbColor: LiquidColors.lime,
          groupValue: _tab,
          children: {
            0: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text('Omzet & Akun', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: _tab == 0 ? LiquidColors.inkDark : LiquidColors.ink)),
            ),
            1: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text('Tarif & Paket', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: _tab == 1 ? LiquidColors.inkDark : LiquidColors.ink)),
            ),
            2: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text('QRIS Shopee', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: _tab == 2 ? LiquidColors.inkDark : LiquidColors.ink)),
            ),
          },
          onValueChanged: (v) {
            if (v != null) setState(() => _tab = v);
          },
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
        const Text('Hubungkan Shopee Partner (Login Nomor HP)', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800)),
        const SizedBox(height: 4),
        const Text(
          'Cukup masukkan nomor HP akun Shopee Partner — kode OTP dikirim langsung ke WhatsApp atau SMS (tanpa password).',
          style: TextStyle(fontSize: 12, color: LiquidColors.muted, height: 1.4),
        ),
        const SizedBox(height: 10),
        LiquidFormField(label: 'Nomor HP Shopee Partner', controller: _phoneCtrl, hint: '0812xxxxxxxx', keyboardType: TextInputType.phone),
        if (_otpSent) ...[
          const SizedBox(height: 10),
          LiquidFormField(label: 'Kode OTP (WhatsApp / SMS)', controller: _otpCtrl, hint: 'Masukkan 6 digit OTP', keyboardType: TextInputType.number),
        ],
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: FilledButton(
                onPressed: _busy ? null : (_otpSent ? _verifyShopeeOtp : _requestShopeeOtp),
                style: FilledButton.styleFrom(
                  backgroundColor: LiquidColors.lime,
                  foregroundColor: LiquidColors.inkDark,
                  padding: const EdgeInsets.symmetric(vertical: 13),
                ),
                child: Text(
                  _busy
                      ? 'Memproses...'
                      : (_otpSent ? 'Verifikasi OTP & Aktifkan' : 'Kirim Kode OTP'),
                  style: const TextStyle(fontWeight: FontWeight.w900),
                ),
              ),
            ),
            if (_otpSent) ...[
              const SizedBox(width: 8),
              OutlinedButton(
                onPressed: _busy ? null : _requestShopeeOtp,
                style: OutlinedButton.styleFrom(
                  foregroundColor: LiquidColors.ink,
                  side: const BorderSide(color: LiquidColors.glassBorder),
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 13),
                ),
                child: const Text('Kirim Ulang'),
              ),
            ],
          ],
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
