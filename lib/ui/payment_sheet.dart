import 'dart:async';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';
import '../services/qris_client.dart';
import '../services/quota_engine.dart';
import 'liquid_theme.dart';

class PaymentSheet extends StatefulWidget {
  final QuotaEngine engine;
  final QrisClient qrisClient;
  final int initialSongs;
  final int initialTab;

  const PaymentSheet({
    super.key,
    required this.engine,
    required this.qrisClient,
    this.initialSongs = 5,
    this.initialTab = 0,
  });

  @override
  State<PaymentSheet> createState() => _PaymentSheetState();
}

class _PaymentSheetState extends State<PaymentSheet> {
  int _tab = 0;
  int _selectedSongs = 5;
  final List<int> _packages = const [3, 5, 10, 15];

  QrisInvoice? _invoice;
  bool _loadingQris = false;
  String? _error;
  bool _paidSuccess = false;
  StreamSubscription<IncomingQrisPayment>? _paySub;
  Timer? _countdownTimer;
  int _remainingSec = 0;

  final _pinController = TextEditingController();
  String? _pinError;

  @override
  void initState() {
    super.initState();
    _selectedSongs = widget.initialSongs;
    _tab = widget.initialTab;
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
      songs: _selectedSongs,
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
        amount: _selectedSongs * widget.engine.songPrice,
        songs: _selectedSongs,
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

  Future<void> _submitCash() async {
    if (_pinController.text.trim() != widget.engine.cashierPin) {
      HapticFeedback.vibrate();
      setState(() => _pinError = 'PIN Kasir salah');
      return;
    }
    await widget.engine.addCredits(
      songs: _selectedSongs,
      method: 'cash',
      amount: _selectedSongs * widget.engine.songPrice,
    );
    HapticFeedback.mediumImpact();
    if (mounted) Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    final totalRp = _selectedSongs * widget.engine.songPrice;

    return Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 18),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 580),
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
                Text(
                  'Pilih paket (${formatRupiah(widget.engine.songPrice)} / lagu)',
                  style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: LiquidColors.muted),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: _packages.map((count) {
                    final sel = _selectedSongs == count;
                    return GestureDetector(
                      onTap: () {
                        HapticFeedback.selectionClick();
                        setState(() => _selectedSongs = count);
                        if (_tab == 0 && widget.engine.isQrisConfigured) {
                          _generateQris();
                        }
                      },
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 180),
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(16),
                          color: sel ? LiquidColors.lime : const Color(0x18FFFFFF),
                          border: Border.all(color: sel ? LiquidColors.lime : LiquidColors.glassBorderSoft),
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              '$count Lagu',
                              style: TextStyle(
                                fontSize: 14.5,
                                fontWeight: FontWeight.w900,
                                color: sel ? LiquidColors.inkDark : LiquidColors.ink,
                              ),
                            ),
                            Text(
                              formatRupiah(count * widget.engine.songPrice),
                              style: TextStyle(
                                fontSize: 11,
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
                const SizedBox(height: 16),
                CupertinoSlidingSegmentedControl<int>(
                  backgroundColor: const Color(0x66070905),
                  thumbColor: LiquidColors.lime,
                  groupValue: _tab,
                  children: {
                    0: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 9),
                      child: Text(
                        'QRIS Otomatis',
                        style: TextStyle(
                          fontWeight: FontWeight.w800,
                          color: _tab == 0 ? LiquidColors.inkDark : LiquidColors.ink,
                        ),
                      ),
                    ),
                    1: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 9),
                      child: Text(
                        'Bayar Tunai',
                        style: TextStyle(
                          fontWeight: FontWeight.w800,
                          color: _tab == 1 ? LiquidColors.inkDark : LiquidColors.ink,
                        ),
                      ),
                    ),
                  },
                  onValueChanged: (v) {
                    if (v == null) return;
                    HapticFeedback.selectionClick();
                    setState(() => _tab = v);
                    if (v == 0 && _invoice == null && widget.engine.isQrisConfigured) {
                      _generateQris();
                    }
                  },
                ),
                const SizedBox(height: 16),
                if (_paidSuccess)
                  Container(
                    padding: const EdgeInsets.symmetric(vertical: 30),
                    decoration: BoxDecoration(
                      color: LiquidColors.limeSoft,
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(color: LiquidColors.lime),
                    ),
                    child: Column(
                      children: [
                        const Icon(Icons.check_circle_rounded, color: LiquidColors.lime, size: 52),
                        const SizedBox(height: 10),
                        const Text('Pembayaran Diterima!', style: TextStyle(fontSize: 19, fontWeight: FontWeight.w900)),
                        const SizedBox(height: 4),
                        Text('+$_selectedSongs Lagu otomatis aktif', style: const TextStyle(color: LiquidColors.lime, fontWeight: FontWeight.w700)),
                      ],
                    ),
                  )
                else if (_tab == 0)
                  _buildQrisBody(totalRp)
                else
                  _buildCashBody(totalRp),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildQrisBody(int totalRp) {
    if (!widget.engine.isQrisConfigured) {
      return Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: const Color(0x66070905),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: LiquidColors.glassBorderSoft),
        ),
        child: const Text(
          'QRIS otomatis belum dihubungkan. Buka menu Owner untuk menyambungkan Shopee Partner & QRIS toko, atau gunakan tab Bayar Tunai.',
          style: TextStyle(color: LiquidColors.muted, height: 1.45),
        ),
      );
    }

    if (_loadingQris) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 36),
        child: Center(child: CircularProgressIndicator(color: LiquidColors.lime)),
      );
    }

    if (_error != null) {
      return Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: const Color(0x66070905),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: LiquidColors.danger),
        ),
        child: Column(
          children: [
            Text(_error!, style: const TextStyle(color: LiquidColors.danger)),
            const SizedBox(height: 10),
            FilledButton(
              onPressed: _generateQris,
              style: FilledButton.styleFrom(backgroundColor: LiquidColors.lime, foregroundColor: LiquidColors.inkDark),
              child: const Text('Buat QRIS Lagi', style: TextStyle(fontWeight: FontWeight.w800)),
            ),
          ],
        ),
      );
    }

    final inv = _invoice!;
    final mm = (_remainingSec ~/ 60).toString().padLeft(2, '0');
    final ss = (_remainingSec % 60).toString().padLeft(2, '0');

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: const Color(0x66070905),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: LiquidColors.glassBorderSoft),
      ),
      child: Wrap(
        spacing: 18,
        runSpacing: 14,
        alignment: WrapAlignment.center,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(18)),
            child: QrImageView(data: inv.qrisString, size: 176, backgroundColor: Colors.white),
          ),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 260),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Scan QRIS untuk Bayar', style: TextStyle(fontSize: 13, color: LiquidColors.muted, fontWeight: FontWeight.w600)),
                const SizedBox(height: 4),
                Text(formatRupiah(inv.totalAmount), style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w900, color: LiquidColors.lime)),
                if (inv.uniqueCode > 0)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text('Termasuk kode unik +Rp ${inv.uniqueCode}', style: const TextStyle(fontSize: 12, color: LiquidColors.limePale)),
                  ),
                const SizedBox(height: 10),
                Text('Berlaku $mm:$ss · Kuota $_selectedSongs lagu otomatis aktif begitu pembayaran masuk.', style: const TextStyle(fontSize: 12.5, color: LiquidColors.muted, height: 1.45)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCashBody(int totalRp) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: const Color(0x66070905),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: LiquidColors.glassBorderSoft),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text('Total Tunai ke Kasir', style: TextStyle(color: LiquidColors.muted, fontSize: 14)),
              Text(formatRupiah(totalRp), style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w900, color: LiquidColors.lime)),
            ],
          ),
          const SizedBox(height: 14),
          LiquidFormField(
            label: 'PIN Kasir (diisi staf kafe setelah terima tunai)',
            controller: _pinController,
            hint: 'Masukkan PIN kasir',
            obscureText: true,
            keyboardType: TextInputType.number,
          ),
          if (_pinError != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(_pinError!, style: const TextStyle(color: LiquidColors.danger, fontSize: 12.5)),
            ),
          const SizedBox(height: 16),
          FilledButton(
            onPressed: _submitCash,
            style: FilledButton.styleFrom(
              backgroundColor: LiquidColors.lime,
              foregroundColor: LiquidColors.inkDark,
              padding: const EdgeInsets.symmetric(vertical: 15),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
            ),
            child: Text('Aktifkan $_selectedSongs Lagu', style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w900)),
          ),
        ],
      ),
    );
  }
}
