import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../services/license_service.dart';
import '../services/quota_engine.dart';
import 'liquid_theme.dart';
import 'widgets/liquid_pin_field.dart';

/// Commercial Onboarding & License Activation Gate for OpenKaraoke.
/// Enforces:
///  - Email + Luhn Mod-32 + Server-HMAC License Code (or 7-Day Demo Trial)
///  - Mandatory Custom Owner PIN Setup (ZERO hardcoded default PINs!)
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
  int _mode = 0; // 0 = Kode Lisensi, 1 = Mode Demo 7 Hari
  final _cafeCtrl = TextEditingController();
  final _emailCtrl = TextEditingController();
  final _codeCtrl = TextEditingController();
  final _ownerPinCtrl = LiquidPinController();
  final _confirmPinCtrl = LiquidPinController();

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
    _emailCtrl.dispose();
    _codeCtrl.dispose();
    _ownerPinCtrl.dispose();
    _confirmPinCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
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
      LicenseState lic;
      if (_mode == 0) {
        lic = await widget.licenseService.activateCommercial(
          workerUrl: widget.engine.workerUrl,
          email: _emailCtrl.text,
          licenseCode: _codeCtrl.text,
          cafeName: cafe,
        );
      } else {
        lic = await widget.licenseService.activateTrial(
          email: _emailCtrl.text,
          cafeName: cafe,
        );
      }

      await widget.engine.updateSettings(
        cafeName: cafe,
        storeKey: lic.storeKey,
        ownerPin: pin.length == 6 ? pin : null,
      );

      HapticFeedback.mediumImpact();
      widget.onActivated();
    } catch (e) {
      setState(() => _error = e.toString().replaceFirst('Exception: ', ''));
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
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Container(
                            width: 48,
                            height: 48,
                            decoration: const BoxDecoration(
                              shape: BoxShape.circle,
                              color: LiquidColors.lime,
                            ),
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
                                  'Aktivasi Perangkat Kafe',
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
                      LiquidFormField(
                        label: 'Nama Kafe / Outlet',
                        controller: _cafeCtrl,
                        hint: 'Contoh: Kopi Senja',
                      ),
                      const SizedBox(height: 12),
                      LiquidFormField(
                        label: _mode == 0 ? 'Email Terdaftar' : 'Email Owner (opsional)',
                        controller: _emailCtrl,
                        hint: 'owner@kafeanda.com',
                        keyboardType: TextInputType.emailAddress,
                      ),
                      if (_mode == 0) ...[
                        const SizedBox(height: 12),
                        LiquidFormField(
                          label: 'Kode Lisensi (OK-XXXX-XXXX-XXXX-C)',
                          controller: _codeCtrl,
                          hint: 'OK-P7A3-K9M2-P4X8-Q',
                        ),
                        if (_codeCtrl.text.trim().isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(top: 6),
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
                      ],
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
                        onPressed: _busy ? null : _submit,
                        style: FilledButton.styleFrom(
                          backgroundColor: LiquidColors.lime,
                          foregroundColor: LiquidColors.inkDark,
                          padding: const EdgeInsets.symmetric(vertical: 15),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                        ),
                        child: Text(
                          _busy
                              ? 'Memverifikasi...'
                              : (_mode == 0 ? 'Aktifkan OpenKaraoke' : 'Mulai Demo 7 Hari'),
                          style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w900),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
