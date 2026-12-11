import 'dart:async';
import 'dart:convert';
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
  bool _qrisValidatorBlocked = false;
  bool _paidSuccess = false;
  bool _checkingNow = false;
  StreamSubscription<IncomingQrisPayment>? _paySub;
  StreamSubscription<String>? _brokenSub;
  Timer? _countdownTimer;
  Timer? _statusPollTimer;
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
    _brokenSub = widget.qrisClient.onValidatorBroken.listen((reason) {
      if (!mounted || _paidSuccess) return;
      _statusPollTimer?.cancel();
      _countdownTimer?.cancel();
      setState(() {
        _invoice = null;
        _loadingQris = false;
        _qrisValidatorBlocked = true;
        _error = reason;
      });
    });
    if (_tab == 0 && widget.engine.isQrisConfigured) {
      _restoreOrGenerateQris();
    }
  }

  @override
  void dispose() {
    _paySub?.cancel();
    _brokenSub?.cancel();
    _countdownTimer?.cancel();
    _statusPollTimer?.cancel();
    _pinController.dispose();
    super.dispose();
  }

  static const _sysChannel = MethodChannel('com.nusa.karaoke/system');

  Future<void> _completePaidPayment(String txId) async {
    if (_invoice == null || _paidSuccess) return;
    _statusPollTimer?.cancel();
    _countdownTimer?.cancel();
    unawaited(widget.engine.storage.setSetting('active_qris_invoice_json', ''));

    final added = await widget.engine.addCredits(
      songs: _effectiveSongs,
      method: 'qris',
      amount: _invoice!.baseAmount,
      txId: txId,
    );
    if (!mounted) return;

    if (added) {
      unawaited(
        _sysChannel.invokeMethod('playPaymentSuccessSound', {
          'songs': _effectiveSongs,
          'amount': _invoice!.totalAmount,
        }).catchError((_) {}),
      );
    }
    HapticFeedback.heavyImpact();
    setState(() => _paidSuccess = true);
    Future.delayed(const Duration(milliseconds: 2200), () {
      if (mounted) Navigator.of(context).pop(true);
    });
  }

  void _handleIncomingPayment(IncomingQrisPayment payment) {
    if (_invoice == null || _paidSuccess) return;
    final orderMatch = payment.matchedOrderId == _invoice!.orderId;
    final amountMatch = payment.amount == _invoice!.totalAmount;
    if (!orderMatch && !amountMatch) return;
    _completePaidPayment(payment.transactionId);
  }

  Future<void> _pollInvoiceOnce({bool force = false}) async {
    final inv = _invoice;
    if (inv == null || _paidSuccess || !mounted) return;
    if (force) setState(() => _checkingNow = true);
    try {
      final latest = await widget.qrisClient.checkInvoiceStatus(inv.orderId, force: force);
      if (!mounted || latest == null) return;
      if (latest['status'] == 'paid') {
        final txId = (latest['transactionId'] as String?) ?? 'qris-${inv.orderId}';
        await _completePaidPayment(txId);
      }
    } finally {
      if (force && mounted) setState(() => _checkingNow = false);
    }
  }

  static const _activeInvoiceKey = 'active_qris_invoice_json';

  Future<void> _restoreOrGenerateQris() async {
    try {
      final raw = await widget.engine.storage.getSetting(_activeInvoiceKey);
      if (raw != null && raw.isNotEmpty) {
        final j = jsonDecode(raw) as Map<String, dynamic>;
        final savedSongs = (j['songs'] as num?)?.toInt() ?? 0;
        final savedStore = (j['storeKey'] ?? '').toString();
        final inv = QrisInvoice.fromJson(Map<String, dynamic>.from(j['invoice'] as Map));
        final nowMs = DateTime.now().millisecondsSinceEpoch;
        if (savedSongs == _effectiveSongs &&
            inv.baseAmount == _effectivePrice &&
            savedStore == widget.engine.storeKey &&
            inv.expiresAtMs > nowMs + 5000) {
          if (!mounted) return;
          _activateInvoice(inv);
          unawaited(_pollInvoiceOnce(force: false));
          return;
        }
      }
    } catch (_) {}
    await _generateQris();
  }

  void _activateInvoice(QrisInvoice inv) {
    _countdownTimer?.cancel();
    _statusPollTimer?.cancel();
    setState(() {
      _invoice = inv;
      _remainingSec = ((inv.expiresAtMs - DateTime.now().millisecondsSinceEpoch) ~/ 1000).clamp(0, 600);
      _loadingQris = false;
    });
    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) return;
      if (_remainingSec <= 1) {
        t.cancel();
        _statusPollTimer?.cancel();
        unawaited(widget.engine.storage.setSetting(_activeInvoiceKey, ''));
        setState(() => _remainingSec = 0);
      } else {
        setState(() => _remainingSec -= 1);
      }
    });
    // Active dual-channel HTTP polling every 3s alongside WebSocket push
    _statusPollTimer = Timer.periodic(const Duration(seconds: 3), (_) {
      _pollInvoiceOnce(force: false);
    });
  }

  Future<void> _generateQris() async {
    setState(() {
      _loadingQris = true;
      _error = null;
      _qrisValidatorBlocked = false;
      _invoice = null;
    });
    _countdownTimer?.cancel();
    _statusPollTimer?.cancel();
    try {
      final inv = await widget.qrisClient.createKaraokeInvoice(
        amount: _effectivePrice,
        songs: _effectiveSongs,
        staticQris: widget.engine.staticQris,
      );
      if (!mounted) return;
      unawaited(
        widget.engine.storage.setSetting(
          _activeInvoiceKey,
          jsonEncode({
            'songs': _effectiveSongs,
            'storeKey': widget.engine.storeKey,
            'invoice': inv.toJson(),
          }),
        ),
      );
      _activateInvoice(inv);
    } on QrisCircuitException catch (e) {
      if (!mounted) return;
      setState(() {
        _loadingQris = false;
        _qrisValidatorBlocked = true;
        _error = e.message;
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
    unawaited(widget.qrisClient.syncOmzetDelta(cashAmountDelta: _effectivePrice, cashCountDelta: 1));
    unawaited(
      _sysChannel.invokeMethod('playPaymentSuccessSound', {
        'songs': _effectiveSongs,
        'amount': _effectivePrice,
        'text': 'Pembayaran tunai berhasil, $_effectiveSongs lagu telah aktif',
      }).catchError((_) {}),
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
      _restoreOrGenerateQris();
    }
  }

  @override
  Widget build(BuildContext context) {
    final isBundle = _selectedPackage != null;
    final pkg = _selectedPackage;

    return Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 18),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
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
                    Expanded(
                      child: Text(
                        _tab == 0 ? 'Pembayaran QRIS' : 'Pembayaran Tunai',
                        style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w900, letterSpacing: -0.4),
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

                // Focused checkout header:
                // - Discount bundle -> compact order summary pill only (NO package re-selection)
                // - Satuan Bebas -> compact stepper so user can still adjust qty directly
                if (isBundle && pkg != null)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(18),
                      color: LiquidColors.limeSoft,
                      border: Border.all(color: LiquidColors.lime),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                pkg.label,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w900),
                              ),
                              const SizedBox(height: 4),
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(999),
                                  color: const Color(0x33070905),
                                ),
                                child: Text(
                                  '${pkg.songs} Lagu',
                                  style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w900, color: LiquidColors.lime),
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 10),
                        Text(
                          formatRupiah(pkg.price),
                          style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w900, color: LiquidColors.lime),
                        ),
                      ],
                    ),
                  )
                else
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(18),
                      color: LiquidColors.limeSoft,
                      border: Border.all(color: LiquidColors.lime),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text('Satuan Bebas', style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800)),
                              Text(
                                '${formatRupiah(widget.engine.songPrice)} / lagu',
                                style: const TextStyle(fontSize: 11.5, color: LiquidColors.muted),
                              ),
                            ],
                          ),
                        ),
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
                      ],
                    ),
                  ),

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

    if (_qrisValidatorBlocked) {
      return Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: const Color(0x28FB7185),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: LiquidColors.danger),
        ),
        child: Column(
          children: [
            const Icon(Icons.shield_outlined, color: LiquidColors.danger, size: 34),
            const SizedBox(height: 8),
            const Text(
              'QRIS Otomatis Sedang Nonaktif',
              textAlign: TextAlign.center,
              style: TextStyle(fontWeight: FontWeight.w900, fontSize: 14.5),
            ),
            const SizedBox(height: 5),
            Text(
              _error ?? 'Sistem validasi Shopee Partner sedang tidak terhubung. Pembayaran QRIS ditahan otomatis demi keamanan.',
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 12, color: LiquidColors.muted, height: 1.4),
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: _generateQris,
                    style: OutlinedButton.styleFrom(
                      foregroundColor: LiquidColors.ink,
                      side: const BorderSide(color: LiquidColors.glassBorder),
                      padding: const EdgeInsets.symmetric(vertical: 11),
                    ),
                    child: const Text('Cek Ulang', style: TextStyle(fontWeight: FontWeight.w800)),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: FilledButton.icon(
                    onPressed: () => setState(() => _tab = 1),
                    style: FilledButton.styleFrom(
                      backgroundColor: LiquidColors.lime,
                      foregroundColor: LiquidColors.inkDark,
                      padding: const EdgeInsets.symmetric(vertical: 11),
                    ),
                    icon: const Icon(Icons.payments_outlined, size: 17),
                    label: const Text('Bayar Tunai', style: TextStyle(fontWeight: FontWeight.w900)),
                  ),
                ),
              ],
            ),
          ],
        ),
      );
    }

    if (_error != null) {
      return Column(
        children: [
          Text(_error!, textAlign: TextAlign.center, style: const TextStyle(color: LiquidColors.danger, fontSize: 13)),
          const SizedBox(height: 12),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              OutlinedButton(
                onPressed: _generateQris,
                style: OutlinedButton.styleFrom(foregroundColor: LiquidColors.lime, side: const BorderSide(color: LiquidColors.lime)),
                child: const Text('Coba Lagi'),
              ),
              const SizedBox(width: 10),
              FilledButton(
                onPressed: () => setState(() => _tab = 1),
                style: FilledButton.styleFrom(backgroundColor: LiquidColors.lime, foregroundColor: LiquidColors.inkDark),
                child: const Text('Bayar Tunai', style: TextStyle(fontWeight: FontWeight.w900)),
              ),
            ],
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
        const SizedBox(height: 4),
        if (inv.uniqueCode > 0)
          Container(
            margin: const EdgeInsets.only(bottom: 4),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(999),
              color: LiquidColors.limeSoft,
              border: Border.all(color: LiquidColors.lime),
            ),
            child: Text(
              'Termasuk kode unik +Rp ${inv.uniqueCode} · otomatis terverifikasi',
              style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: LiquidColors.lime),
            ),
          )
        else
          Text(
            '$_effectiveSongs Lagu · Nominal unik terverifikasi otomatis',
            style: const TextStyle(fontSize: 12, color: LiquidColors.muted),
          ),
        const SizedBox(height: 12),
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
        const SizedBox(height: 10),
        OutlinedButton.icon(
          onPressed: _checkingNow ? null : () => _pollInvoiceOnce(force: true),
          style: OutlinedButton.styleFrom(
            foregroundColor: LiquidColors.lime,
            side: const BorderSide(color: LiquidColors.glassBorder),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(999)),
          ),
          icon: _checkingNow
              ? const SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 2, color: LiquidColors.lime),
                )
              : const Icon(Icons.sync_rounded, size: 16),
          label: Text(
            _checkingNow ? 'Memeriksa Shopee Partner...' : 'Cek Pembayaran Sekarang',
            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800),
          ),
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
