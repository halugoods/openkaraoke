import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';
import '../services/qris_client.dart';
import '../services/quota_engine.dart';
import 'liquid_theme.dart';
import 'widgets/liquid_pin_field.dart';

class PaymentSheet extends StatefulWidget {
  final QuotaEngine engine;
  final QrisClient qrisClient;
  final int initialSongs;
  final SongPackage? initialPackage;
  final int initialTab; // 0 = QRIS, 1 = Tunai

  const PaymentSheet({
    super.key,
    required this.engine,
    required this.qrisClient,
    this.initialSongs = 1,
    this.initialPackage,
    this.initialTab = 0,
  });

  @override
  State<PaymentSheet> createState() => _PaymentSheetState();
}

class _PaymentSheetState extends State<PaymentSheet> {
  int _tab = 0;
  int _selectedSongs = 1;
  SongPackage? _selectedPackage;

  QrisInvoice? _invoice;
  bool _loadingQris = false;
  String? _error;
  bool _paidSuccess = false;
  StreamSubscription<IncomingQrisPayment>? _paySub;
  Timer? _countdownTimer;
  int _remainingSec = 0;

  final _pinController = LiquidPinController();

  int get _effectiveSongs => _selectedPackage?.songs ?? _selectedSongs;
  int get _effectivePrice =>
      _selectedPackage?.price ?? (_selectedSongs * widget.engine.songPrice);

  @override
  void initState() {
    super.initState();
    _tab = widget.initialTab;
    _selectedPackage = widget.initialPackage;
    _selectedSongs = widget.initialPackage?.songs ?? widget.initialSongs.clamp(1, 50);
    _paySub = widget.qrisClient.onPayment.listen(_handleIncomingPayment);
    if (_tab == 0 && widget.engine.isQrisConfigured) {
      _generateQris();
    }
  }

  @override
  void dispose() {
    _paySub?.cancel();
    _countdownTimer?.cancel();
    _pinController.dispose();
    super.dispose();
  }

  void _handleIncomingPayment(IncomingQrisPayment payment) async {
    if (_invoice == null || _paidSuccess) return;
    final orderMatch = payment.matchedOrderId == _invoice!.orderId;
    final amountMatch = payment.amount == _invoice!.totalAmount;
    if (!orderMatch && !amountMatch) return;

    final added = await widget.engine.addCredits(
      songs: _effectiveSongs,
      method: 'qris',
      amount: _invoice!.baseAmount,
      txId: payment.transactionId,
    );
    if (!added || !mounted) return;

    HapticFeedback.heavyImpact();
    setState(() => _paidSuccess = true);
    Future.delayed(const Duration(milliseconds: 1400), () {
      if (mounted) Navigator.of(context).pop(true);
    });
  }

  Future<void> _generateQris() async {
    setState(() {
      _loadingQris = true;
      _error = null;
      _invoice = null;
    });
    _countdownTimer?.cancel();
    try {
      final inv = await widget.qrisClient.createKaraokeInvoice(
        amount: _effectivePrice,
        songs: _effectiveSongs,
        staticQris: widget.engine.staticQris,
      );
      if (!mounted) return;
      setState(() {
        _invoice = inv;
        _remainingSec = ((inv.expiresAtMs - DateTime.now().millisecondsSinceEpoch) ~/ 1000).clamp(0, 600);
        _loadingQris = false;
      });
      _countdownTimer = Timer.periodic(const Duration(seconds: 1), (t) {
        if (!mounted) return;
        if (_remainingSec <= 1) {
          t.cancel();
          setState(() => _remainingSec = 0);
        } else {
          setState(() => _remainingSec -= 1);
        }
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loadingQris = false;
        _error = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  Future<void> _submitCash([String? submitted]) async {
    final pin = (submitted ?? _pinController.text).trim();
    if (pin != widget.engine.cashierPin) {
      _pinController.triggerError('PIN Kasir salah — coba lagi');
      return;
    }
    await widget.engine.addCredits(
      songs: _effectiveSongs,
      method: 'cash',
      amount: _effectivePrice,
    );
    HapticFeedback.mediumImpact();
    if (mounted) Navigator.of(context).pop(true);
  }

  void _changeQty(int next) {
    final clamped = next.clamp(1, 50);
    HapticFeedback.selectionClick();
    setState(() {
      _selectedPackage = null;
      _selectedSongs = clamped;
    });
    if (_tab == 0 && widget.engine.isQrisConfigured) {
      _generateQris();
    }
  }

  void _pickPackage(SongPackage pkg) {
    HapticFeedback.selectionClick();
    setState(() {
      _selectedPackage = pkg;
      _selectedSongs = pkg.songs;
    });
    if (_tab == 0 && widget.engine.isQrisConfigured) {
      _generateQris();
    }
  }

  @override
  Widget build(BuildContext context) {
    final bundles = widget.engine.activePackages;

    return Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 18),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: LiquidGlassBox(
          borderRadius: 28,
          blur: 30,
          padding: const EdgeInsets.all(22),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    const Expanded(
                      child: Text(
                        'Tambah Kuota Lagu',
                        style: TextStyle(fontSize: 20, fontWeight: FontWeight.w900, letterSpacing: -0.4),
                      ),
                    ),
                    GlassCircleButton(
                      icon: Icons.close_rounded,
                      size: 36,
                      onTap: () => Navigator.of(context).pop(false),
                    ),
                  ],
                ),
                const SizedBox(height: 14),

                // Free Stepper: shows "Pilih" button when bundle is active; reveals stepper when chosen
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(18),
                    color: _selectedPackage == null ? LiquidColors.limeSoft : const Color(0x52070905),
                    border: Border.all(
                      color: _selectedPackage == null ? LiquidColors.lime : LiquidColors.glassBorderSoft,
                    ),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text('Beli Satuan', style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800)),
                            Text(
                              '${formatRupiah(widget.engine.songPrice)} / lagu',
                              style: const TextStyle(fontSize: 11.5, color: LiquidColors.muted),
                            ),
                          ],
                        ),
                      ),
                      if (_selectedPackage == null) ...[
                        GlassCircleButton(
                          icon: Icons.remove_rounded,
                          size: 34,
                          onTap: () => _changeQty(_selectedSongs - 1),
                        ),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          child: Text(
                            '$_selectedSongs',
                            style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w900, color: LiquidColors.lime),
                          ),
                        ),
                        GlassCircleButton(
                          icon: Icons.add_rounded,
                          size: 34,
                          highlighted: true,
                          onTap: () => _changeQty(_selectedSongs + 1),
                        ),
                      ] else
                        OutlinedButton(
                          onPressed: () => _changeQty(1),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: LiquidColors.lime,
                            side: const BorderSide(color: LiquidColors.lime),
                            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                            minimumSize: Size.zero,
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(999)),
                          ),
                          child: const Text('Pilih', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800)),
                        ),
                    ],
                  ),
                ),

                if (bundles.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  const Text('Atau Pilih Paket Hemat', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: LiquidColors.muted)),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: bundles.map((pkg) {
                      final sel = _selectedPackage?.id == pkg.id;
                      final save = pkg.savingsAgainst(widget.engine.songPrice);
                      return GestureDetector(
                        onTap: () => _pickPackage(pkg),
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 180),
                          padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 10),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(14),
                            color: sel ? LiquidColors.lime : const Color(0x18FFFFFF),
                            border: Border.all(color: sel ? LiquidColors.lime : LiquidColors.glassBorderSoft),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                pkg.label,
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w900,
                                  color: sel ? LiquidColors.inkDark : Colors.white,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(999),
                                  color: sel ? const Color(0x26070905) : LiquidColors.limeSoft,
                                ),
                                child: Text(
                                  '${pkg.songs} Lagu',
                                  style: TextStyle(
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.w900,
                                    color: sel ? LiquidColors.inkDark : LiquidColors.lime,
                                  ),
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                formatRupiah(pkg.price),
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w900,
                                  color: sel ? LiquidColors.inkDark : LiquidColors.lime,
                                ),
                              ),
                              if (save > 0)
                                Text(
                                  'Hemat ${formatRupiah(save)}',
                                  style: TextStyle(
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.w700,
                                    color: sel ? const Color(0xCC070905) : LiquidColors.muted,
                                  ),
                                ),
                            ],
                          ),
                        ),
                      );
                    }).toList(),
                  ),
                ],

                const SizedBox(height: 14),
                Center(
                  child: LiquidSegmentedSwitch<int>(
                    value: _tab,
                    options: const [
                      (0, 'QRIS Otomatis', Icons.qr_code_2_rounded),
                      (1, 'Tunai Kasir', Icons.payments_outlined),
                    ],
                    onChanged: (v) {
                      setState(() => _tab = v);
                      if (v == 0 && widget.engine.isQrisConfigured && _invoice == null) {
                        _generateQris();
                      }
                    },
                  ),
                ),
                const SizedBox(height: 16),

                if (_paidSuccess)
                  _buildPaidSuccess()
                else if (_tab == 0)
                  _buildQrisBody()
                else
                  _buildCashBody(),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildPaidSuccess() {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 28),
      child: Column(
        children: [
          Container(
            width: 72,
            height: 72,
            decoration: const BoxDecoration(shape: BoxShape.circle, color: LiquidColors.lime),
            child: const Icon(Icons.check_rounded, color: LiquidColors.inkDark, size: 42),
          ),
          const SizedBox(height: 14),
          const Text('Pembayaran Lunas!', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w900)),
          const SizedBox(height: 4),
          Text(
            '+$_effectiveSongs lagu ditambahkan ke kuota',
            style: const TextStyle(color: LiquidColors.lime, fontWeight: FontWeight.w700),
          ),
        ],
      ),
    );
  }

  Widget _buildQrisBody() {
    if (!widget.engine.isQrisConfigured) {
      return Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: const Color(0x70070905),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: LiquidColors.glassBorderSoft),
        ),
        child: const Column(
          children: [
            Icon(Icons.qr_code_2_rounded, color: LiquidColors.lime, size: 36),
            SizedBox(height: 8),
            Text('QRIS Otomatis Belum Disambungkan', style: TextStyle(fontWeight: FontWeight.w800)),
            SizedBox(height: 4),
            Text(
              'Owner cukup scan gambar QRIS di Panel Owner → QRIS Shopee, atau gunakan pembayaran Tunai Kasir.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 12.5, color: LiquidColors.muted, height: 1.45),
            ),
          ],
        ),
      );
    }

    if (_loadingQris) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 38),
        child: Center(child: CircularProgressIndicator(color: LiquidColors.lime)),
      );
    }

    if (_error != null) {
      return Column(
        children: [
          Text(_error!, textAlign: TextAlign.center, style: const TextStyle(color: LiquidColors.danger, fontSize: 13)),
          const SizedBox(height: 12),
          OutlinedButton(
            onPressed: _generateQris,
            style: OutlinedButton.styleFrom(foregroundColor: LiquidColors.lime, side: const BorderSide(color: LiquidColors.lime)),
            child: const Text('Coba Lagi'),
          ),
        ],
      );
    }

    final inv = _invoice;
    if (inv == null) {
      return FilledButton(
        onPressed: _generateQris,
        style: FilledButton.styleFrom(
          backgroundColor: LiquidColors.lime,
          foregroundColor: LiquidColors.inkDark,
          padding: const EdgeInsets.symmetric(vertical: 14),
        ),
        child: Text('Buat QRIS ${formatRupiah(_effectivePrice)}', style: const TextStyle(fontWeight: FontWeight.w900)),
      );
    }

    final min = _remainingSec ~/ 60;
    final sec = (_remainingSec % 60).toString().padLeft(2, '0');

    return Column(
      children: [
        Text(
          formatRupiah(inv.totalAmount),
          style: const TextStyle(fontSize: 30, fontWeight: FontWeight.w900, color: LiquidColors.lime, letterSpacing: -0.8),
        ),
        Text(
          '$_effectiveSongs Lagu · Nominal unik terverifikasi otomatis',
          style: const TextStyle(fontSize: 12, color: LiquidColors.muted),
        ),
        const SizedBox(height: 14),
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(22),
            boxShadow: [BoxShadow(color: LiquidColors.lime.withValues(alpha: 0.24), blurRadius: 28)],
          ),
          child: QrImageView(data: inv.qrisString, size: 210, backgroundColor: Colors.white),
        ),
        const SizedBox(height: 12),
        Text(
          _remainingSec > 0 ? 'Menunggu pembayaran · $min:$sec' : 'QRIS kedaluwarsa — buat ulang',
          style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: LiquidColors.muted),
        ),
      ],
    );
  }

  Widget _buildCashBody() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: const Color(0x70070905),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: LiquidColors.glassBorderSoft),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text('$_effectiveSongs Lagu (Tunai)', style: const TextStyle(fontWeight: FontWeight.w700)),
              Text(formatRupiah(_effectivePrice), style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w900, color: LiquidColors.lime)),
            ],
          ),
        ),
        const SizedBox(height: 14),
        LiquidPinField(
          label: 'PIN Kasir (6 digit)',
          helperText: 'Otomatis konfirmasi saat 6 digit benar',
          controller: _pinController,
          onCompleted: (pin) => _submitCash(pin),
        ),
        const SizedBox(height: 16),
        FilledButton(
          onPressed: () => _submitCash(),
          style: FilledButton.styleFrom(
            backgroundColor: LiquidColors.lime,
            foregroundColor: LiquidColors.inkDark,
            padding: const EdgeInsets.symmetric(vertical: 14),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          ),
          child: Text('Aktifkan $_effectiveSongs Lagu', style: const TextStyle(fontWeight: FontWeight.w900)),
        ),
      ],
    );
  }
}
