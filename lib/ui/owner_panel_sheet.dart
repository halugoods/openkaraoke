import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../services/qris_client.dart';
import '../services/quota_engine.dart';
import '../services/tv_mirror_server.dart';
import 'liquid_theme.dart';

class OwnerPanelSheet extends StatefulWidget {
  final QuotaEngine engine;
  final QrisClient qrisClient;
  final TvMirrorService tvMirror;

  const OwnerPanelSheet({
    super.key,
    required this.engine,
    required this.qrisClient,
    required this.tvMirror,
  });

  @override
  State<OwnerPanelSheet> createState() => _OwnerPanelSheetState();
}

class _OwnerPanelSheetState extends State<OwnerPanelSheet> {
  bool _unlocked = false;
  int _tab = 0;

  final _pinCtrl = TextEditingController();
  String? _pinErr;

  late final TextEditingController _cafeCtrl;
  late final TextEditingController _priceCtrl;
  late final TextEditingController _cashierPinCtrl;
  late final TextEditingController _workerCtrl;
  late final TextEditingController _storeKeyCtrl;
  late final TextEditingController _wsTokenCtrl;
  late final TextEditingController _staticQrisCtrl;

  final _phoneCtrl = TextEditingController();
  final _passCtrl = TextEditingController();
  final _otpCtrl = TextEditingController();
  bool _otpSent = false;
  bool _busy = false;
  String? _statusMsg;

  @override
  void initState() {
    super.initState();
    _cafeCtrl = TextEditingController(text: widget.engine.cafeName);
    _priceCtrl = TextEditingController(text: '${widget.engine.songPrice}');
    _cashierPinCtrl = TextEditingController(text: widget.engine.cashierPin);
    _workerCtrl = TextEditingController(text: widget.engine.workerUrl);
    _storeKeyCtrl = TextEditingController(text: widget.engine.storeKey.isEmpty ? 'kafe-karaoke-01' : widget.engine.storeKey);
    _wsTokenCtrl = TextEditingController(text: widget.engine.wsToken);
    _staticQrisCtrl = TextEditingController(text: widget.engine.staticQris);
  }

  @override
  void dispose() {
    for (final c in [
      _pinCtrl, _cafeCtrl, _priceCtrl, _cashierPinCtrl,
      _workerCtrl, _storeKeyCtrl, _wsTokenCtrl, _staticQrisCtrl,
      _phoneCtrl, _passCtrl, _otpCtrl,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  void _checkOwnerPin() {
    if (_pinCtrl.text.trim() == widget.engine.ownerPin) {
      HapticFeedback.mediumImpact();
      setState(() {
        _unlocked = true;
        _pinErr = null;
      });
    } else {
      HapticFeedback.vibrate();
      setState(() => _pinErr = 'PIN Owner salah');
    }
  }

  Future<void> _saveGeneral() async {
    await widget.engine.updateSettings(
      cafeName: _cafeCtrl.text,
      songPrice: int.tryParse(_priceCtrl.text.trim()),
      cashierPin: _cashierPinCtrl.text.trim(),
    );
    HapticFeedback.mediumImpact();
    setState(() => _statusMsg = 'Pengaturan kafe tersimpan.');
  }

  Future<void> _saveQrisManual() async {
    setState(() { _busy = true; _statusMsg = null; });
    try {
      final wUrl = _workerCtrl.text.trim().replaceAll(RegExp(r'/$'), '');
      final sKey = _storeKeyCtrl.text.trim();
      var token = _wsTokenCtrl.text.trim();
      final qris = _staticQrisCtrl.text.trim();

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
      );
      widget.qrisClient.updateConfig(workerBaseUrl: wUrl, storeKey: sKey, wsToken: token);
      setState(() => _statusMsg = 'QRIS & Lirik Live tersimpan dan terhubung.');
    } catch (e) {
      setState(() => _statusMsg = 'Gagal: ${e.toString().replaceFirst('Exception: ', '')}');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _requestShopeeOtp() async {
    setState(() { _busy = true; _statusMsg = null; });
    try {
      widget.qrisClient.workerBaseUrl = _workerCtrl.text.trim().replaceAll(RegExp(r'/$'), '');
      await widget.qrisClient.requestOtp(
        storeKey: _storeKeyCtrl.text.trim(),
        phone: _phoneCtrl.text.trim(),
        password: _passCtrl.text,
      );
      setState(() {
        _otpSent = true;
        _statusMsg = 'OTP terkirim ke WhatsApp Shopee Partner.';
      });
    } catch (e) {
      setState(() => _statusMsg = 'Gagal OTP: ${e.toString().replaceFirst('Exception: ', '')}');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _verifyShopeeOtp() async {
    setState(() { _busy = true; _statusMsg = null; });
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
        constraints: const BoxConstraints(maxWidth: 640, maxHeight: 620),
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
    return SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Expanded(child: Text('Panel Owner', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w900))),
              GlassCircleButton(icon: Icons.close_rounded, size: 36, onTap: () => Navigator.pop(context)),
            ],
          ),
          const SizedBox(height: 14),
          LiquidFormField(
            label: 'PIN Owner',
            controller: _pinCtrl,
            hint: 'Masukkan PIN owner (default 000000)',
            obscureText: true,
            keyboardType: TextInputType.number,
          ),
          if (_pinErr != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(_pinErr!, style: const TextStyle(color: LiquidColors.danger, fontSize: 12.5)),
            ),
          const SizedBox(height: 16),
          FilledButton(
            onPressed: _checkOwnerPin,
            style: FilledButton.styleFrom(
              backgroundColor: LiquidColors.lime,
              foregroundColor: LiquidColors.inkDark,
              padding: const EdgeInsets.symmetric(vertical: 14),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
            ),
            child: const Text('Buka Pengaturan Owner', style: TextStyle(fontWeight: FontWeight.w900)),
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
            const Expanded(child: Text('Panel Owner & TV Cast', style: TextStyle(fontSize: 19, fontWeight: FontWeight.w900))),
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
              child: Text('Omzet & TV', style: TextStyle(fontWeight: FontWeight.w800, color: _tab == 0 ? LiquidColors.inkDark : LiquidColors.ink)),
            ),
            1: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text('Tarif & Kiosk', style: TextStyle(fontWeight: FontWeight.w800, color: _tab == 1 ? LiquidColors.inkDark : LiquidColors.ink)),
            ),
            2: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text('QRIS Shopee', style: TextStyle(fontWeight: FontWeight.w800, color: _tab == 2 ? LiquidColors.inkDark : LiquidColors.ink)),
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
                ? _buildRevenueAndTvTab()
                : _tab == 1
                    ? _buildGeneralTab()
                    : _buildQrisTab(),
          ),
        ),
      ],
    );
  }

  Widget _buildRevenueAndTvTab() {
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
              const Text('Output Layar TV / Mirroring', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800)),
              const SizedBox(height: 6),
              Text(
                widget.tvMirror.isRunning
                    ? 'Dual-Screen TV aktif. Buka di browser Smart TV kafe:\n${widget.tvMirror.tvUrl ?? '-'}'
                    : 'Aktifkan Dual-Screen LAN agar TV kafe hanya menampilkan video karaoke fullscreen, atau pakai Wireless Cast Android.',
                style: const TextStyle(fontSize: 12.5, color: LiquidColors.muted, height: 1.45),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.icon(
                    onPressed: () async {
                      if (widget.tvMirror.isRunning) {
                        await widget.tvMirror.stopLanServer();
                      } else {
                        await widget.tvMirror.startLanServer();
                      }
                      setState(() {});
                    },
                    style: FilledButton.styleFrom(backgroundColor: LiquidColors.lime, foregroundColor: LiquidColors.inkDark),
                    icon: Icon(widget.tvMirror.isRunning ? Icons.stop : Icons.tv_rounded),
                    label: Text(widget.tvMirror.isRunning ? 'Matikan TV LAN' : 'Aktifkan Dual-Screen TV', style: const TextStyle(fontWeight: FontWeight.w800)),
                  ),
                  OutlinedButton.icon(
                    onPressed: () => TvMirrorService.openCastSettings(),
                    style: OutlinedButton.styleFrom(side: const BorderSide(color: LiquidColors.glassBorder), foregroundColor: LiquidColors.ink),
                    icon: const Icon(Icons.cast_rounded),
                    label: const Text('Cast / Miracast'),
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
      width: 138,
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

  Widget _buildGeneralTab() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        LiquidFormField(label: 'Nama Kafe', controller: _cafeCtrl),
        const SizedBox(height: 12),
        LiquidFormField(label: 'Tarif per Lagu (Rupiah)', controller: _priceCtrl, keyboardType: TextInputType.number),
        const SizedBox(height: 12),
        LiquidFormField(label: 'PIN Kasir (untuk isi kuota tunai)', controller: _cashierPinCtrl, keyboardType: TextInputType.number),
        const SizedBox(height: 16),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            FilledButton(
              onPressed: _saveGeneral,
              style: FilledButton.styleFrom(backgroundColor: LiquidColors.lime, foregroundColor: LiquidColors.inkDark, padding: const EdgeInsets.symmetric(vertical: 13, horizontal: 18)),
              child: const Text('Simpan', style: TextStyle(fontWeight: FontWeight.w900)),
            ),
            OutlinedButton.icon(
              onPressed: () async {
                await TvMirrorService.startKiosk();
                setState(() => _statusMsg = 'Mode Kiosk aktif.');
              },
              style: OutlinedButton.styleFrom(side: const BorderSide(color: LiquidColors.glassBorder), foregroundColor: LiquidColors.ink, padding: const EdgeInsets.symmetric(vertical: 13, horizontal: 14)),
              icon: const Icon(Icons.lock_outline, size: 18),
              label: const Text('Kunci Kiosk'),
            ),
            OutlinedButton(
              onPressed: () async {
                await TvMirrorService.stopKiosk();
                setState(() => _statusMsg = 'Mode Kiosk dilepas.');
              },
              style: OutlinedButton.styleFrom(side: const BorderSide(color: LiquidColors.glassBorderSoft), foregroundColor: LiquidColors.muted, padding: const EdgeInsets.symmetric(vertical: 13, horizontal: 14)),
              child: const Text('Lepas Kiosk'),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildQrisTab() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        LiquidFormField(label: 'URL Serverless Worker (QRIS & Lirik)', controller: _workerCtrl),
        const SizedBox(height: 10),
        LiquidFormField(label: 'Kode Toko / Room Lirik (storeKey)', controller: _storeKeyCtrl),
        const SizedBox(height: 10),
        LiquidFormField(label: 'String QRIS Statis Toko', controller: _staticQrisCtrl, hint: '00020101021126...', maxLines: 2),
        const SizedBox(height: 12),
        FilledButton(
          onPressed: _busy ? null : _saveQrisManual,
          style: FilledButton.styleFrom(backgroundColor: LiquidColors.lime, foregroundColor: LiquidColors.inkDark, padding: const EdgeInsets.symmetric(vertical: 13)),
          child: Text(_busy ? 'Menyimpan...' : 'Simpan QRIS & Sambungkan', style: const TextStyle(fontWeight: FontWeight.w900)),
        ),
        const Divider(height: 26, color: LiquidColors.glassBorderSoft),
        const Text('Hubungkan Shopee Partner (OTP Serverless)', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800)),
        const SizedBox(height: 10),
        LiquidFormField(label: 'Nomor HP Shopee Partner', controller: _phoneCtrl, hint: '0812xxxxxxxx', keyboardType: TextInputType.phone),
        const SizedBox(height: 10),
        LiquidFormField(label: 'Password (kosongkan jika tanpa password)', controller: _passCtrl, obscureText: true),
        if (_otpSent) ...[
          const SizedBox(height: 10),
          LiquidFormField(label: 'Kode OTP WhatsApp', controller: _otpCtrl, keyboardType: TextInputType.number),
        ],
        const SizedBox(height: 12),
        OutlinedButton(
          onPressed: _busy ? null : (_otpSent ? _verifyShopeeOtp : _requestShopeeOtp),
          style: OutlinedButton.styleFrom(side: const BorderSide(color: LiquidColors.lime), foregroundColor: LiquidColors.lime, padding: const EdgeInsets.symmetric(vertical: 13)),
          child: Text(_otpSent ? 'Verifikasi OTP & Aktifkan' : 'Kirim OTP Shopee Partner'),
        ),
      ],
    );
  }
}
