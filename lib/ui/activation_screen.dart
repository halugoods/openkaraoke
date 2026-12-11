import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import '../services/license_service.dart';
import '../services/quota_engine.dart';
import 'liquid_theme.dart';
import 'widgets/liquid_pin_field.dart';

/// Commercial Onboarding & License Activation Gate for OpenKaraoke.
/// Step 1: Simple License Code entry OR Scan QR Barcode (no redundant email/cafe fields).
/// Step 2: Cafe Name & mandatory 6-digit Owner PIN setup after license is validated.
class ActivationScreen extends StatefulWidget {
  final LicenseService licenseService;
  final QuotaEngine engine;
  final VoidCallback onActivated;

  const ActivationScreen({
    super.key,
    required this.licenseService,
    required this.engine,
    required this.onActivated,
  });

  @override
  State<ActivationScreen> createState() => _ActivationScreenState();
}

class _ActivationScreenState extends State<ActivationScreen> {
  int _step = 0; // 0 = Validasi Lisensi, 1 = Setup Nama Kafe & PIN Owner
  int _mode = 0; // 0 = Kode Lisensi, 1 = Demo 7 Hari
  final _cafeCtrl = TextEditingController();
  final _codeCtrl = TextEditingController();
  final _ownerPinCtrl = LiquidPinController();
  final _confirmPinCtrl = LiquidPinController();

  LicenseState? _validatedLicense;
  bool _busy = false;
  String? _error;
  bool _luhnOk = false;

  @override
  void initState() {
    super.initState();
    _cafeCtrl.text = widget.engine.cafeName == 'OpenKaraoke' ? '' : widget.engine.cafeName;
    _codeCtrl.addListener(() {
      final ok = LicenseService.validateLuhnMod32(_codeCtrl.text);
      if (ok != _luhnOk) setState(() => _luhnOk = ok);
    });
  }

  @override
  void dispose() {
    _cafeCtrl.dispose();
    _codeCtrl.dispose();
    _ownerPinCtrl.dispose();
    _confirmPinCtrl.dispose();
    super.dispose();
  }

  Future<void> _scanLicenseQr() async {
    bool handled = false;
    final scanned = await showDialog<String>(
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.85),
      builder: (ctx) => Dialog(
        backgroundColor: Colors.transparent,
        insetPadding: const EdgeInsets.all(20),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420, maxHeight: 460),
          child: LiquidGlassBox(
            borderRadius: 26,
            blur: 20,
            useSharedGroup: false,
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    const Icon(Icons.qr_code_scanner_rounded, color: LiquidColors.lime, size: 22),
                    const SizedBox(width: 8),
                    const Expanded(
                      child: Text(
                        'Scan QR Kode Lisensi',
                        style: TextStyle(fontSize: 16, fontWeight: FontWeight.w900),
                      ),
                    ),
                    IconButton(
                      onPressed: () => Navigator.of(ctx).pop(),
                      icon: const Icon(Icons.close_rounded, color: LiquidColors.muted),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Expanded(
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(18),
                    child: MobileScanner(
                      onDetect: (capture) {
                        if (handled) return;
                        for (final b in capture.barcodes) {
                          final raw = (b.rawValue ?? '').trim().toUpperCase();
                          if (raw.isNotEmpty) {
                            handled = true;
                            Navigator.of(ctx).pop(raw);
                            return;
                          }
                        }
                      },
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                const Text(
                  'Arahkan kamera ke QR Lisensi dari OpenKaraoke Admin',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 12, color: LiquidColors.muted),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (scanned != null && scanned.isNotEmpty && mounted) {
      HapticFeedback.mediumImpact();
      setState(() {
        _mode = 0;
        _codeCtrl.text = scanned;
        _error = null;
      });
      if (LicenseService.validateLuhnMod32(scanned)) {
        await _validateLicenseStep();
      }
    }
  }

  Future<void> _validateLicenseStep() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final lic = _mode == 0
          ? await widget.licenseService.activateCommercial(
              workerUrl: widget.engine.workerUrl,
              licenseCode: _codeCtrl.text,
            )
          : await widget.licenseService.activateTrial(
              email: '',
              cafeName: 'OpenKaraoke',
            );
      if (!mounted) return;
      HapticFeedback.mediumImpact();
      setState(() {
        _validatedLicense = lic;
        _step = 1;
        _error = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = e.toString().replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _completeSetupStep() async {
    final cafe = _cafeCtrl.text.trim().isEmpty ? 'OpenKaraoke' : _cafeCtrl.text.trim();
    final pin = _ownerPinCtrl.text.trim();
    final confirm = _confirmPinCtrl.text.trim();

    if (!widget.engine.hasOwnerPinSet) {
      if (pin.length != 6) {
        _ownerPinCtrl.triggerError('PIN Owner wajib tepat 6 digit.');
        return;
      }
      if (pin != confirm) {
        _confirmPinCtrl.triggerError('Konfirmasi PIN tidak cocok — ulangi 6 digit.');
        return;
      }
    }

    setState(() {
      _busy = true;
      _error = null;
    });

    try {
      final lic = _validatedLicense;
      await widget.engine.updateSettings(
        cafeName: cafe,
        storeKey: lic?.storeKey,
        ownerPin: pin.length == 6 ? pin : null,
      );
      HapticFeedback.mediumImpact();
      widget.onActivated();
    } catch (e) {
      if (mounted) setState(() => _error = e.toString().replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: LiquidColors.bg,
      body: NeonAmbientBackground(
        child: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(22),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 460),
                child: LiquidGlassBox(
                  borderRadius: 28,
                  blur: 28,
                  padding: const EdgeInsets.all(24),
                  child: _step == 0 ? _buildLicenseStep() : _buildSetupStep(),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildLicenseStep() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Container(
              width: 48,
              height: 48,
              decoration: const BoxDecoration(shape: BoxShape.circle, color: LiquidColors.lime),
              child: const Icon(Icons.mic_rounded, color: LiquidColors.inkDark, size: 25),
            ),
            const SizedBox(width: 12),
            const Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'OpenKaraoke',
                    style: TextStyle(fontSize: 23, fontWeight: FontWeight.w900, letterSpacing: -0.6),
                  ),
                  Text(
                    'Langkah 1 · Validasi Lisensi Perangkat',
                    style: TextStyle(fontSize: 12.5, color: LiquidColors.muted),
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 18),
        Center(
          child: LiquidSegmentedSwitch<int>(
            value: _mode,
            options: const [
              (0, 'Kode Lisensi', Icons.verified_outlined),
              (1, 'Demo 7 Hari', Icons.play_circle_outline_rounded),
            ],
            onChanged: (v) => setState(() {
              _mode = v;
              _error = null;
            }),
          ),
        ),
        const SizedBox(height: 18),
        if (_mode == 0) ...[
          LiquidFormField(
            label: 'Kode Lisensi',
            controller: _codeCtrl,
            hint: 'OK-P7A3-K9M2-P4X8-Q',
          ),
          const SizedBox(height: 10),
          OutlinedButton.icon(
            onPressed: _busy ? null : _scanLicenseQr,
            style: OutlinedButton.styleFrom(
              foregroundColor: LiquidColors.lime,
              side: const BorderSide(color: LiquidColors.lime),
              padding: const EdgeInsets.symmetric(vertical: 12),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
            ),
            icon: const Icon(Icons.qr_code_scanner_rounded, size: 19),
            label: const Text('Scan Barcode / QR Lisensi', style: TextStyle(fontWeight: FontWeight.w800)),
          ),
          if (_codeCtrl.text.trim().isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Row(
                children: [
                  Icon(
                    _luhnOk ? Icons.check_circle_rounded : Icons.info_outline_rounded,
                    size: 15,
                    color: _luhnOk ? LiquidColors.lime : LiquidColors.muted,
                  ),
                  const SizedBox(width: 6),
                  Text(
                    _luhnOk
                        ? 'Format & checksum Luhn valid'
                        : 'Periksa format kode lisensi (13 karakter Crockford)',
                    style: TextStyle(
                      fontSize: 11.5,
                      color: _luhnOk ? LiquidColors.lime : LiquidColors.muted,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
        ] else
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: const Color(0x55070905),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: LiquidColors.glassBorderSoft),
            ),
            child: const Text(
              'Uji coba penuh OpenKaraoke selama 7 hari di perangkat ini sebelum mengaktifkan lisensi komersial.',
              style: TextStyle(fontSize: 12.5, color: LiquidColors.muted, height: 1.4),
            ),
          ),
        if (_error != null) ...[
          const SizedBox(height: 12),
          Text(
            _error!,
            style: const TextStyle(color: LiquidColors.danger, fontSize: 12.5, fontWeight: FontWeight.w600),
          ),
        ],
        const SizedBox(height: 18),
        FilledButton(
          onPressed: _busy ? null : _validateLicenseStep,
          style: FilledButton.styleFrom(
            backgroundColor: LiquidColors.lime,
            foregroundColor: LiquidColors.inkDark,
            padding: const EdgeInsets.symmetric(vertical: 15),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          ),
          child: Text(
            _busy
                ? 'Memvalidasi Lisensi...'
                : (_mode == 0 ? 'Validasi & Lanjut' : 'Mulai Demo 7 Hari'),
            style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w900),
          ),
        ),
      ],
    );
  }

  Widget _buildSetupStep() {
    final lic = _validatedLicense;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Container(
              width: 44,
              height: 44,
              decoration: const BoxDecoration(shape: BoxShape.circle, color: LiquidColors.lime),
              child: const Icon(Icons.verified_rounded, color: LiquidColors.inkDark, size: 22),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Lisensi Tervalidasi',
                    style: TextStyle(fontSize: 19, fontWeight: FontWeight.w900),
                  ),
                  Text(
                    lic == null || lic.isTrial
                        ? 'Mode Demo 7 Hari · Langkah 2: Setup Kafe'
                        : '${lic.maskedCode} · Langkah 2: Setup Kafe',
                    style: const TextStyle(fontSize: 12, color: LiquidColors.lime, fontWeight: FontWeight.w700),
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 18),
        LiquidFormField(
          label: 'Nama Kafe / Outlet',
          controller: _cafeCtrl,
          hint: 'Contoh: Kopi Senja',
        ),
        if (!widget.engine.hasOwnerPinSet) ...[
          const SizedBox(height: 14),
          const Divider(color: LiquidColors.glassBorderSoft),
          const SizedBox(height: 10),
          LiquidPinField(
            label: 'Buat PIN Owner Baru (tepat 6 digit)',
            helperText: 'Rahasia — hanya diketahui Owner',
            controller: _ownerPinCtrl,
          ),
          const SizedBox(height: 12),
          LiquidPinField(
            label: 'Ulangi PIN Owner (6 digit)',
            controller: _confirmPinCtrl,
            onCompleted: (val) {
              if (_ownerPinCtrl.text.length == 6 && val != _ownerPinCtrl.text) {
                _confirmPinCtrl.triggerError('PIN tidak cocok — masukkan ulang 6 digit');
              }
            },
          ),
        ],
        if (_error != null) ...[
          const SizedBox(height: 12),
          Text(
            _error!,
            style: const TextStyle(color: LiquidColors.danger, fontSize: 12.5, fontWeight: FontWeight.w600),
          ),
        ],
        const SizedBox(height: 18),
        FilledButton(
          onPressed: _busy ? null : _completeSetupStep,
          style: FilledButton.styleFrom(
            backgroundColor: LiquidColors.lime,
            foregroundColor: LiquidColors.inkDark,
            padding: const EdgeInsets.symmetric(vertical: 15),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          ),
          child: Text(
            _busy ? 'Menyimpan...' : 'Simpan & Masuk OpenKaraoke',
            style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w900),
          ),
        ),
      ],
    );
  }
}
