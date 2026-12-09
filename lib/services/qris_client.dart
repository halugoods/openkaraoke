import 'dart:async';
import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:web_socket_channel/web_socket_channel.dart';

class QrisInvoice {
  final String orderId;
  final int baseAmount;
  final int totalAmount;
  final int uniqueCode;
  final String qrisString;
  final int expiresAtMs;

  const QrisInvoice({
    required this.orderId,
    required this.baseAmount,
    required this.totalAmount,
    required this.uniqueCode,
    required this.qrisString,
    required this.expiresAtMs,
  });

  factory QrisInvoice.fromJson(Map<String, dynamic> j) => QrisInvoice(
        orderId: j['orderId'] as String,
        baseAmount: (j['baseAmount'] as num).toInt(),
        totalAmount: (j['totalAmount'] as num).toInt(),
        uniqueCode: (j['uniqueCode'] as num? ?? 0).toInt(),
        qrisString: j['qrisString'] as String,
        expiresAtMs: (j['expiresAt'] as num).toInt(),
      );
}

class IncomingQrisPayment {
  final String transactionId;
  final int amount;
  final int baseAmount;
  final String? matchedOrderId;
  final Map<String, dynamic>? metadata;
  final String paymentMethod;

  const IncomingQrisPayment({
    required this.transactionId,
    required this.amount,
    required this.baseAmount,
    this.matchedOrderId,
    this.metadata,
    required this.paymentMethod,
  });
}

/// Connects to the standalone nusa-qris Cloudflare Worker (REST + WSS).
class QrisClient {
  String workerBaseUrl;
  String storeKey;
  String wsToken;

  WebSocketChannel? _channel;
  StreamSubscription? _sub;
  Timer? _pingTimer;
  Timer? _reconnectTimer;
  int _backoffSec = 1;
  bool _disposed = false;
  bool _connected = false;

  final _paymentController = StreamController<IncomingQrisPayment>.broadcast();
  final _statusController = StreamController<bool>.broadcast();

  QrisClient({
    required this.workerBaseUrl,
    required this.storeKey,
    required this.wsToken,
  });

  Stream<IncomingQrisPayment> get onPayment => _paymentController.stream;
  Stream<bool> get onConnectionChange => _statusController.stream;
  bool get isConnected => _connected;

  void updateConfig({
    required String workerBaseUrl,
    required String storeKey,
    required String wsToken,
  }) {
    this.workerBaseUrl = workerBaseUrl.trim().replaceAll(RegExp(r'/$'), '');
    this.storeKey = storeKey.trim();
    this.wsToken = wsToken.trim();
    reconnect();
  }

  void connect() {
    if (_disposed || workerBaseUrl.isEmpty || storeKey.isEmpty || wsToken.isEmpty) {
      return;
    }
    _disconnectSocketOnly();

    final wsScheme = workerBaseUrl.startsWith('https://')
        ? workerBaseUrl.replaceFirst('https://', 'wss://')
        : workerBaseUrl.replaceFirst('http://', 'ws://');
    final uri = Uri.parse(
      '$wsScheme/api/qris/ws?storeKey=${Uri.encodeQueryComponent(storeKey)}&token=${Uri.encodeQueryComponent(wsToken)}',
    );

    try {
      _channel = WebSocketChannel.connect(uri);
      _setConnected(true);
      _backoffSec = 1;

      _pingTimer = Timer.periodic(const Duration(seconds: 25), (_) {
        try {
          _channel?.sink.add('ping');
        } catch (_) {}
      });

      _sub = _channel!.stream.listen(
        (raw) {
          if (raw is! String || raw == 'pong') return;
          try {
            final data = jsonDecode(raw) as Map<String, dynamic>;
            if (data['event'] == 'qris_payment_received') {
              _paymentController.add(
                IncomingQrisPayment(
                  transactionId: data['transactionId'] as String,
                  amount: (data['amount'] as num).toInt(),
                  baseAmount: (data['baseAmount'] as num? ?? data['amount'] as num).toInt(),
                  matchedOrderId: data['matchedOrderId'] as String?,
                  metadata: data['metadata'] as Map<String, dynamic>?,
                  paymentMethod: (data['paymentMethod'] as String?) ?? 'QRIS',
                ),
              );
            }
          } catch (_) {}
        },
        onError: (_) => _scheduleReconnect(),
        onDone: () => _scheduleReconnect(),
      );
    } catch (_) {
      _scheduleReconnect();
    }
  }

  void reconnect() {
    _reconnectTimer?.cancel();
    _backoffSec = 1;
    connect();
  }

  void _setConnected(bool val) {
    if (_connected == val) return;
    _connected = val;
    if (!_statusController.isClosed) _statusController.add(val);
  }

  void _scheduleReconnect() {
    _disconnectSocketOnly();
    _setConnected(false);
    if (_disposed) return;
    _reconnectTimer?.cancel();
    _reconnectTimer = Timer(Duration(seconds: _backoffSec), connect);
    _backoffSec = (_backoffSec * 2).clamp(1, 30);
  }

  void _disconnectSocketOnly() {
    _pingTimer?.cancel();
    _pingTimer = null;
    _sub?.cancel();
    _sub = null;
    try {
      _channel?.sink.close();
    } catch (_) {}
    _channel = null;
  }

  Future<Map<String, dynamic>> _post(String path, Map<String, dynamic> body) async {
    Exception? lastErr;
    for (int attempt = 0; attempt < 2; attempt++) {
      try {
        final res = await http
            .post(
              Uri.parse('$workerBaseUrl$path'),
              headers: {'Content-Type': 'application/json'},
              body: jsonEncode(body),
            )
            .timeout(const Duration(seconds: 10));
        final parsed = jsonDecode(res.body) as Map<String, dynamic>;
        if (res.statusCode < 200 || res.statusCode >= 300 || parsed['error'] != null) {
          throw Exception(parsed['error'] ?? 'HTTP ${res.statusCode}');
        }
        return parsed;
      } on TimeoutException {
        lastErr = Exception('Koneksi ke server QRIS lambat — silakan coba lagi');
        if (attempt == 0) await Future<void>.delayed(const Duration(milliseconds: 500));
      } catch (e) {
        if (e is Exception) rethrow;
        throw Exception(e.toString());
      }
    }
    throw lastErr ?? Exception('Gagal menghubungi server QRIS');
  }

  Future<Map<String, dynamic>> requestOtp({
    required String storeKey,
    required String phone,
    String password = '',
  }) =>
      _post('/api/qris/auth/request-otp', {
        'storeKey': storeKey,
        'phone': phone,
        'password': password,
      });

  Future<Map<String, dynamic>> verifyOtp({
    required String storeKey,
    required String otp,
  }) =>
      _post('/api/qris/auth/verify-otp', {'storeKey': storeKey, 'otp': otp});

  Future<Map<String, dynamic>> completeLogin({
    required String storeKey,
    required String merchantId,
  }) =>
      _post('/api/qris/auth/complete-login', {
        'storeKey': storeKey,
        'merchantId': merchantId,
      });

  Future<Map<String, dynamic>> importShopeeSession({
    required String storeKey,
    required String partnerCookies,
    String payCookies = '',
    int? storeId,
  }) =>
      _post('/api/qris/auth/import-session', {
        'storeKey': storeKey,
        'partnerCookies': partnerCookies,
        if (payCookies.isNotEmpty) 'payCookies': payCookies,
        if (storeId != null) 'storeId': storeId,
      });

  Future<Map<String, dynamic>> configureStore({
    required String storeKey,
    required String staticQris,
    String? storeName,
  }) =>
      _post('/api/qris/auth/configure', {
        'storeKey': storeKey,
        'staticQris': staticQris,
        if (storeName != null) 'storeName': storeName,
      });

  Future<QrisInvoice> createKaraokeInvoice({
    required int amount,
    required int songs,
    String? staticQris,
  }) async {
    final res = await _post('/api/qris/invoice/create', {
      'storeKey': storeKey,
      'amount': amount,
      'source': 'karaoke',
      if (staticQris != null && staticQris.isNotEmpty) 'staticQris': staticQris,
      'metadata': {'songs': songs},
    });
    return QrisInvoice.fromJson(res['invoice'] as Map<String, dynamic>);
  }

  /// Active HTTP status check (dual-channel fallback alongside WebSocket).
  /// When [force] is true, asks the Worker to immediately poll Shopee Partner.
  Future<Map<String, dynamic>?> checkInvoiceStatus(
    String orderId, {
    bool force = false,
  }) async {
    if (workerBaseUrl.isEmpty || storeKey.isEmpty || orderId.isEmpty) return null;
    try {
      final uri = Uri.parse(
        '$workerBaseUrl/api/qris/invoice/status'
        '?storeKey=${Uri.encodeQueryComponent(storeKey)}'
        '&orderId=${Uri.encodeQueryComponent(orderId)}'
        '${force ? '&force=1' : ''}',
      );
      final res = await http.get(uri).timeout(const Duration(seconds: 10));
      if (res.statusCode < 200 || res.statusCode >= 300) return null;
      final parsed = jsonDecode(res.body) as Map<String, dynamic>;
      return parsed['invoice'] as Map<String, dynamic>?;
    } catch (_) {
      return null;
    }
  }

  void dispose() {
    _disposed = true;
    _reconnectTimer?.cancel();
    _disconnectSocketOnly();
    _paymentController.close();
    _statusController.close();
  }
}
