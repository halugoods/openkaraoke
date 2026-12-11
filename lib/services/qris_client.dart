import 'dart:async';
import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:web_socket_channel/web_socket_channel.dart';

class QrisCircuitException implements Exception {
  final String message;
  final String errorCode;
  const QrisCircuitException(this.message, {this.errorCode = 'QRIS_VALIDATOR_UNAVAILABLE'});
  @override
  String toString() => message;
}

class ShopeeOutletInfo {
  final String storeId;
  final String storeName;
  const ShopeeOutletInfo({required this.storeId, required this.storeName});

  factory ShopeeOutletInfo.fromJson(Map<String, dynamic> j) {
    final id = (j['storeId'] ?? '').toString().trim();
    final name = (j['storeName'] ?? '').toString().trim();
    return ShopeeOutletInfo(
      storeId: id,
      storeName: name.isNotEmpty ? name : (id.isNotEmpty ? id : 'Merchant Utama'),
    );
  }
}

class QrisValidatorStatus {
  final bool validatorOk;
  final String sessionStatus;
  final bool hasStaticQris;
  final bool circuitOpen;
  final String? circuitReason;
  final String selectedStoreId;
  final List<ShopeeOutletInfo> stores;

  const QrisValidatorStatus({
    required this.validatorOk,
    required this.sessionStatus,
    required this.hasStaticQris,
    required this.circuitOpen,
    this.circuitReason,
    this.selectedStoreId = 'ALL',
    this.stores = const [],
  });

  factory QrisValidatorStatus.fromJson(Map<String, dynamic> j) => QrisValidatorStatus(
        validatorOk: j['validatorOk'] == true,
        sessionStatus: (j['sessionStatus'] as String?) ?? 'unconfigured',
        hasStaticQris: j['hasStaticQris'] == true,
        circuitOpen: j['circuitOpen'] == true,
        circuitReason: j['circuitReason'] as String?,
        selectedStoreId: (j['selectedStoreId'] as String?) ?? 'ALL',
        stores: ((j['stores'] as List?) ?? const [])
            .whereType<Map>()
            .map((m) => ShopeeOutletInfo.fromJson(Map<String, dynamic>.from(m)))
            .toList(),
      );
}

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

  Map<String, dynamic> toJson() => {
        'orderId': orderId,
        'baseAmount': baseAmount,
        'totalAmount': totalAmount,
        'uniqueCode': uniqueCode,
        'qrisString': qrisString,
        'expiresAt': expiresAtMs,
      };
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

class GuestSongOrderEvent {
  final String guestSessionId;
  final String id;
  final String title;
  final String channel;
  final int durationSec;
  final String thumbnailUrl;
  final String requestedBy;

  const GuestSongOrderEvent({
    required this.guestSessionId,
    required this.id,
    required this.title,
    required this.channel,
    required this.durationSec,
    required this.thumbnailUrl,
    required this.requestedBy,
  });

  factory GuestSongOrderEvent.fromJson(Map<String, dynamic> j) {
    final t = (j['track'] as Map?)?.cast<String, dynamic>() ?? const <String, dynamic>{};
    return GuestSongOrderEvent(
      guestSessionId: (j['guestSessionId'] ?? '').toString(),
      id: (t['id'] ?? '').toString(),
      title: (t['title'] ?? 'Karaoke Track').toString(),
      channel: (t['channel'] ?? 'Karaoke').toString(),
      durationSec: (t['durationSec'] as num? ?? 210).toInt(),
      thumbnailUrl: (t['thumbnailUrl'] ?? '').toString(),
      requestedBy: (t['requestedBy'] ?? 'Tamu QR').toString(),
    );
  }
}

/// Connects to the standalone nusa-qris Cloudflare Worker (REST + WSS).
class QrisClient {
  String workerBaseUrl;
  String storeKey;
  String wsToken;
  String deviceId;

  WebSocketChannel? _channel;
  StreamSubscription? _sub;
  Timer? _pingTimer;
  Timer? _reconnectTimer;
  int _backoffSec = 1;
  bool _disposed = false;
  bool _connected = false;

  final _paymentController = StreamController<IncomingQrisPayment>.broadcast();
  final _statusController = StreamController<bool>.broadcast();
  final _validatorBrokenController = StreamController<String>.broadcast();
  final _guestOrderController = StreamController<GuestSongOrderEvent>.broadcast();

  QrisClient({
    required this.workerBaseUrl,
    required this.storeKey,
    required this.wsToken,
    this.deviceId = '',
  });

  Stream<IncomingQrisPayment> get onPayment => _paymentController.stream;
  Stream<bool> get onConnectionChange => _statusController.stream;
  Stream<String> get onValidatorBroken => _validatorBrokenController.stream;
  Stream<GuestSongOrderEvent> get onGuestSongOrder => _guestOrderController.stream;
  bool get isConnected => _connected;

  void updateConfig({
    required String workerBaseUrl,
    required String storeKey,
    required String wsToken,
    String? deviceId,
  }) {
    this.workerBaseUrl = workerBaseUrl.trim().replaceAll(RegExp(r'/$'), '');
    this.storeKey = storeKey.trim();
    this.wsToken = wsToken.trim();
    if (deviceId != null) this.deviceId = deviceId.trim();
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
            final ev = data['event'];
            if (ev == 'qris_payment_received') {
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
            } else if (ev == 'qris_validator_unavailable' || ev == 'shopee_session_expired') {
              final msg = (data['message'] as String?) ?? 'Validasi QRIS Shopee sedang tidak aktif';
              if (!_validatorBrokenController.isClosed) {
                _validatorBrokenController.add(msg);
              }
            } else if (ev == 'guest_song_request') {
              if (!_guestOrderController.isClosed) {
                _guestOrderController.add(GuestSongOrderEvent.fromJson(data));
              }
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
          final code = parsed['errorCode'] as String?;
          final msg = (parsed['error'] as String?) ?? 'HTTP ${res.statusCode}';
          if (res.statusCode == 503 || code == 'QRIS_VALIDATOR_UNAVAILABLE' || code == 'QRIS_CIRCUIT_OPEN') {
            throw QrisCircuitException(msg, errorCode: code ?? 'QRIS_VALIDATOR_UNAVAILABLE');
          }
          throw Exception(msg);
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
    String? staticQris,
    String? storeName,
    String? selectedStoreId,
    int? songPrice,
    String? ownerPhone,
    String? telegramChatId,
    String? waWebhookUrl,
  }) =>
      _post('/api/qris/auth/configure', {
        'storeKey': storeKey,
        if (staticQris != null && staticQris.isNotEmpty) 'staticQris': staticQris,
        if (storeName != null) 'storeName': storeName,
        if (selectedStoreId != null) 'selectedStoreId': selectedStoreId,
        if (songPrice != null && songPrice >= 500) 'songPrice': songPrice,
        if (ownerPhone != null) 'ownerPhone': ownerPhone,
        if (telegramChatId != null) 'telegramChatId': telegramChatId,
        if (waWebhookUrl != null) 'waWebhookUrl': waWebhookUrl,
      });

  Future<void> syncOmzetDelta({
    int cashAmountDelta = 0,
    int cashCountDelta = 0,
    int songsPlayedDelta = 0,
  }) async {
    if (workerBaseUrl.isEmpty || storeKey.isEmpty || wsToken.isEmpty) return;
    try {
      await http
          .post(
            Uri.parse('$workerBaseUrl/api/qris/omzet/sync?storeKey=${Uri.encodeQueryComponent(storeKey)}'),
            headers: {
              'Content-Type': 'application/json',
              'Authorization': 'Bearer $wsToken',
            },
            body: jsonEncode({
              'cashAmountDelta': cashAmountDelta,
              'cashCountDelta': cashCountDelta,
              'songsPlayedDelta': songsPlayedDelta,
            }),
          )
          .timeout(const Duration(seconds: 6));
    } catch (_) {}
  }

  Future<Map<String, dynamic>?> sendDailyOmzetNow() async {
    if (workerBaseUrl.isEmpty || storeKey.isEmpty || wsToken.isEmpty) return null;
    try {
      final res = await http
          .post(
            Uri.parse('$workerBaseUrl/api/qris/omzet/send-now?storeKey=${Uri.encodeQueryComponent(storeKey)}'),
            headers: {
              'Content-Type': 'application/json',
              'Authorization': 'Bearer $wsToken',
            },
          )
          .timeout(const Duration(seconds: 8));
      if (res.statusCode < 200 || res.statusCode >= 300) return null;
      return jsonDecode(res.body) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  Future<QrisValidatorStatus?> fetchValidatorStatus({bool probe = false}) async {
    if (workerBaseUrl.isEmpty || storeKey.isEmpty) return null;
    try {
      final uri = Uri.parse(
        '$workerBaseUrl/api/qris/auth/status'
        '?storeKey=${Uri.encodeQueryComponent(storeKey)}'
        '${probe ? '&probe=1' : ''}',
      );
      final res = await http.get(uri).timeout(const Duration(seconds: 10));
      if (res.statusCode < 200 || res.statusCode >= 300) return null;
      return QrisValidatorStatus.fromJson(jsonDecode(res.body) as Map<String, dynamic>);
    } catch (_) {
      return null;
    }
  }

  Future<QrisInvoice> createKaraokeInvoice({
    required int amount,
    required int songs,
    String? staticQris,
  }) async {
    final res = await _post('/api/qris/invoice/create', {
      'storeKey': storeKey,
      'amount': amount,
      'source': 'karaoke',
      if (wsToken.isNotEmpty) 'wsToken': wsToken,
      if (staticQris != null && staticQris.isNotEmpty) 'staticQris': staticQris,
      'metadata': {
        'songs': songs,
        if (deviceId.isNotEmpty) 'deviceId': deviceId,
      },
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
    _validatorBrokenController.close();
    _guestOrderController.close();
  }
}
