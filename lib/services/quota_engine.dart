import 'dart:convert';
import 'package:flutter/foundation.dart';
import '../data/karaoke_db.dart';
import 'license_service.dart';

class KaraokeTrack {
  final String id;
  final String title;
  final String channel;
  final Duration duration;
  final String thumbnailUrl;
  final String? requestedBy;
  final bool fromGuestQr;

  const KaraokeTrack({
    required this.id,
    required this.title,
    required this.channel,
    required this.duration,
    required this.thumbnailUrl,
    this.requestedBy,
    this.fromGuestQr = false,
  });
}

/// Customizable discount bundle configurable freely by the café owner.
class SongPackage {
  final String id;
  final String label;
  final int songs;
  final int price;
  final bool enabled;

  const SongPackage({
    required this.id,
    required this.label,
    required this.songs,
    required this.price,
    this.enabled = true,
  });

  int savingsAgainst(int basePricePerSong) {
    final normal = songs * basePricePerSong;
    return normal > price ? normal - price : 0;
  }

  int discountPercentAgainst(int basePricePerSong) {
    final normal = songs * basePricePerSong;
    if (normal <= 0 || price >= normal) return 0;
    return (((normal - price) / normal) * 100).round();
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'label': label,
        'songs': songs,
        'price': price,
        'enabled': enabled,
      };

  factory SongPackage.fromJson(Map<String, dynamic> j) => SongPackage(
        id: (j['id'] as String?) ?? 'pkg-${j['songs']}',
        label: (j['label'] as String?) ?? 'Paket ${j['songs']} Lagu',
        songs: (j['songs'] as num? ?? 5).toInt().clamp(1, 200),
        price: (j['price'] as num? ?? 15000).toInt().clamp(1, 10000000),
        enabled: j['enabled'] != false,
      );
}

/// Manages paid song credits, playlist queue, customizable discount bundles,
/// salted SHA-256 Owner PIN security, auto-lock state, and daily revenue.
class QuotaEngine extends ChangeNotifier {
  static const int skipChargeThresholdSec = 45;

  static const List<SongPackage> defaultPackages = [
    SongPackage(id: 'pkg-5', label: 'Paket Hemat', songs: 5, price: 14000),
    SongPackage(id: 'pkg-10', label: 'Paket Favorit', songs: 10, price: 25000),
    SongPackage(id: 'pkg-15', label: 'Paket Ramean', songs: 15, price: 35000),
  ];

  final KaraokeStorage storage;

  int _remainingSongs = 0;
  int _songPrice = 3000;
  String _cafeName = 'OpenKaraoke';
  String _cashierPin = '123456';
  String _ownerPinHash = '';
  String _ownerPinSalt = '';
  String _workerUrl = 'https://nusa-qris.nusabyhalugoods.workers.dev';
  String _storeKey = 'kafe-karaoke-01';
  String _wsToken = '';
  String _staticQris = '';
  String _qrisMerchantName = '';
  String _ownerPhone = '';
  String _telegramChatId = '';
  String _waWebhookUrl = '';
  List<SongPackage> _packages = List.of(defaultPackages);

  KaraokeTrack? _nowPlaying;
  final List<KaraokeTrack> _queue = [];
  List<RevenueEntry> _todayLogs = [];
  final Set<String> _appliedTxIds = {};

  QuotaEngine(this.storage);

  int get remainingSongs => _remainingSongs;
  int get songPrice => _songPrice;
  String get cafeName => _cafeName;
  String get cashierPin => _cashierPin;
  bool get hasOwnerPinSet => _ownerPinHash.isNotEmpty;
  String get workerUrl => _workerUrl;
  String get storeKey => _storeKey;
  String get wsToken => _wsToken;
  String get staticQris => _staticQris;
  String get qrisMerchantName => _qrisMerchantName;
  String get ownerPhone => _ownerPhone;
  String get telegramChatId => _telegramChatId;
  String get waWebhookUrl => _waWebhookUrl;
  bool get isQrisConfigured => _workerUrl.isNotEmpty && _storeKey.isNotEmpty && _wsToken.isNotEmpty;
  List<SongPackage> get packages => List.unmodifiable(_packages);
  List<SongPackage> get activePackages => _packages.where((p) => p.enabled).toList();

  KaraokeTrack? get nowPlaying => _nowPlaying;
  List<KaraokeTrack> get queue => List.unmodifiable(_queue);
  List<RevenueEntry> get todayLogs => List.unmodifiable(_todayLogs);

  /// Locked whenever credits hit 0, nothing is playing, and no guest-paid track is queued.
  bool get isLocked => _remainingSongs <= 0 && _nowPlaying == null && _queue.isEmpty;

  /// How many additional local-kiosk songs can still be queued with remaining credits.
  int get availableToQueue {
    final localCommitted = ((_nowPlaying != null && !_nowPlaying!.fromGuestQr) ? 1 : 0) +
        _queue.where((q) => !q.fromGuestQr).length;
    final free = _remainingSongs - localCommitted;
    return free > 0 ? free : 0;
  }

  /// Checks whether [trackId] is already playing or queued to prevent duplicate selection.
  bool containsTrack(String trackId) {
    if (_nowPlaying?.id == trackId) return true;
    return _queue.any((q) => q.id == trackId);
  }

  int get todayTotalRevenue => _todayLogs.fold(0, (s, e) => s + e.amount);
  int get todayQrisRevenue =>
      _todayLogs.where((e) => e.method == 'qris').fold(0, (s, e) => s + e.amount);
  int get todayCashRevenue =>
      _todayLogs.where((e) => e.method == 'cash').fold(0, (s, e) => s + e.amount);
  int get todaySongsSold => _todayLogs.fold(0, (s, e) => s + e.songs);

  /// Calculates price for a given song count (uses active discount bundle if exact match, else base unit price).
  int priceForSongs(int songs, {SongPackage? explicitPackage}) {
    if (explicitPackage != null) return explicitPackage.price;
    return songs.clamp(1, 200) * _songPrice;
  }

  Future<void> init() async {
    _remainingSongs = int.tryParse(await storage.getSetting('remaining_songs') ?? '0') ?? 0;
    _songPrice = int.tryParse(await storage.getSetting('song_price') ?? '3000') ?? 3000;
    _cafeName = (await storage.getSetting('cafe_name')) ?? 'OpenKaraoke';
    _cashierPin = (await storage.getSetting('cashier_pin')) ?? '123456';
    _ownerPinHash = (await storage.getSetting('owner_pin_hash')) ?? '';
    _ownerPinSalt = (await storage.getSetting('owner_pin_salt')) ?? '';

    // Seamless migration if legacy plaintext owner_pin existed on an existing device
    if (_ownerPinHash.isEmpty) {
      final legacy = await storage.getSetting('owner_pin');
      if (legacy != null && legacy.length >= 4) {
        await setOwnerPin(legacy);
        await storage.setSetting('owner_pin', '');
      }
    }

    _workerUrl = (await storage.getSetting('worker_url')) ?? 'https://nusa-qris.nusabyhalugoods.workers.dev';
    _storeKey = (await storage.getSetting('store_key')) ?? 'kafe-karaoke-01';
    _wsToken = (await storage.getSetting('ws_token')) ?? '';
    _staticQris = (await storage.getSetting('static_qris')) ?? '';
    _qrisMerchantName = (await storage.getSetting('qris_merchant_name')) ?? '';
    _ownerPhone = (await storage.getSetting('owner_phone')) ?? '';
    _telegramChatId = (await storage.getSetting('telegram_chat_id')) ?? '';
    _waWebhookUrl = (await storage.getSetting('wa_webhook_url')) ?? '';

    final pkgRaw = await storage.getSetting('packages_json');
    if (pkgRaw != null && pkgRaw.isNotEmpty) {
      try {
        final decoded = jsonDecode(pkgRaw) as List<dynamic>;
        _packages = decoded
            .map((e) => SongPackage.fromJson(e as Map<String, dynamic>))
            .toList();
      } catch (_) {
        _packages = List.of(defaultPackages);
      }
    }

    await refreshTodayLogs();
    notifyListeners();
  }

  Future<void> setOwnerPin(String rawPin) async {
    final pin = rawPin.trim();
    if (pin.length < 4) throw ArgumentError('PIN Owner minimal 4 digit');
    final salt = 'ok-${DateTime.now().microsecondsSinceEpoch}';
    _ownerPinSalt = salt;
    _ownerPinHash = LicenseService.hashPin(pin, salt);
    await storage.setSetting('owner_pin_salt', salt);
    await storage.setSetting('owner_pin_hash', _ownerPinHash);
    notifyListeners();
  }

  bool verifyOwnerPin(String input) {
    final trimmed = input.trim();
    if (trimmed.isEmpty) return false;
    if (_ownerPinHash.isEmpty) return false;
    return LicenseService.hashPin(trimmed, _ownerPinSalt) == _ownerPinHash;
  }

  Future<void> refreshTodayLogs() async {
    final now = DateTime.now();
    final startOfDay = DateTime(now.year, now.month, now.day).millisecondsSinceEpoch ~/ 1000;
    _todayLogs = await storage.listRevenueSince(startOfDay);
    for (final e in _todayLogs) {
      if (e.txId != null && e.txId!.isNotEmpty) _appliedTxIds.add(e.txId!);
    }
    notifyListeners();
  }

  Future<bool> addCredits({
    required int songs,
    required String method,
    required int amount,
    String? txId,
  }) async {
    if (songs <= 0) return false;
    if (txId != null && txId.isNotEmpty && _appliedTxIds.contains(txId)) {
      return false; // Prevent duplicate credit on reconnect/replay
    }

    _remainingSongs += songs;
    if (txId != null && txId.isNotEmpty) _appliedTxIds.add(txId);
    await storage.setSetting('remaining_songs', '$_remainingSongs');

    final entry = RevenueEntry(
      method: method,
      songs: songs,
      amount: amount,
      txId: txId,
      createdAt: DateTime.now().millisecondsSinceEpoch ~/ 1000,
    );
    await storage.insertRevenue(entry);
    _todayLogs = [entry, ..._todayLogs];
    notifyListeners();
    return true;
  }

  /// Adds track to Playlist queue, strictly rejecting duplicate [track.id].
  /// When [bypassQuotaCheck] is true (e.g. guest paid via QR Self-Order), skips local kiosk credit check.
  bool enqueue(KaraokeTrack track, {bool autoPlay = false, bool bypassQuotaCheck = false}) {
    if (containsTrack(track.id)) return false;
    if (!bypassQuotaCheck && availableToQueue <= 0) return false;
    if (autoPlay && _nowPlaying == null) {
      _nowPlaying = track;
    } else {
      _queue.add(track);
    }
    notifyListeners();
    return true;
  }

  /// Starts playing the first queued track in Playlist when nothing is currently playing.
  KaraokeTrack? startPlaylist() {
    if (_nowPlaying != null) return _nowPlaying;
    if (_queue.isEmpty) return null;
    if (_remainingSongs <= 0 && !_queue.first.fromGuestQr) return null;
    _nowPlaying = _queue.removeAt(0);
    notifyListeners();
    return _nowPlaying;
  }

  void removeFromQueue(int index) {
    if (index < 0 || index >= _queue.length) return;
    _queue.removeAt(index);
    notifyListeners();
  }

  void prioritizeInQueue(int index) {
    if (index <= 0 || index >= _queue.length) return;
    final item = _queue.removeAt(index);
    _queue.insert(0, item);
    notifyListeners();
  }

  /// Called when the active song reaches natural completion -> strictly consumes 1 credit.
  Future<KaraokeTrack?> onSongCompleted() async {
    return _consumeAndAdvance(chargeCredit: true);
  }

  /// Called on manual skip -> consumes 1 credit if played >= 45s to prevent free-play abuse.
  Future<KaraokeTrack?> skipCurrentSong({required Duration played}) async {
    final shouldCharge = played.inSeconds >= skipChargeThresholdSec;
    return _consumeAndAdvance(chargeCredit: shouldCharge);
  }

  Future<KaraokeTrack?> _consumeAndAdvance({required bool chargeCredit}) async {
    if (_nowPlaying == null) return null;

    if (chargeCredit && !_nowPlaying!.fromGuestQr && _remainingSongs > 0) {
      _remainingSongs -= 1;
      await storage.setSetting('remaining_songs', '$_remainingSongs');
    }

    if (_remainingSongs <= 0) {
      _queue.removeWhere((q) => !q.fromGuestQr);
      if (_queue.isEmpty) {
        _nowPlaying = null;
        notifyListeners();
        return null;
      }
    }

    _nowPlaying = _queue.isNotEmpty ? _queue.removeAt(0) : null;
    notifyListeners();
    return _nowPlaying;
  }

  /// Resets remaining local kiosk song credits to 0 (e.g. when a guest leaves early).
  Future<void> clearRemainingQuota({bool stopActive = true}) async {
    _remainingSongs = 0;
    await storage.setSetting('remaining_songs', '0');
    _queue.removeWhere((q) => !q.fromGuestQr);
    if (stopActive && _nowPlaying != null && !_nowPlaying!.fromGuestQr) {
      _nowPlaying = _queue.isNotEmpty ? _queue.removeAt(0) : null;
    }
    notifyListeners();
  }

  Future<void> updatePackages(List<SongPackage> next) async {
    _packages = List.of(next);
    await storage.setSetting('packages_json', jsonEncode(_packages.map((e) => e.toJson()).toList()));
    notifyListeners();
  }

  Future<void> updateSettings({
    String? cafeName,
    int? songPrice,
    String? cashierPin,
    String? ownerPin,
    String? workerUrl,
    String? storeKey,
    String? wsToken,
    String? staticQris,
    String? qrisMerchantName,
    String? ownerPhone,
    String? telegramChatId,
    String? waWebhookUrl,
  }) async {
    if (cafeName != null && cafeName.trim().isNotEmpty) {
      _cafeName = cafeName.trim();
      await storage.setSetting('cafe_name', _cafeName);
    }
    if (songPrice != null && songPrice >= 1) {
      _songPrice = songPrice;
      await storage.setSetting('song_price', '$_songPrice');
    }
    if (cashierPin != null && cashierPin.length >= 4) {
      _cashierPin = cashierPin;
      await storage.setSetting('cashier_pin', _cashierPin);
    }
    if (ownerPin != null && ownerPin.length >= 4) {
      await setOwnerPin(ownerPin);
    }
    if (workerUrl != null) {
      _workerUrl = workerUrl.trim().replaceAll(RegExp(r'/$'), '');
      await storage.setSetting('worker_url', _workerUrl);
    }
    if (storeKey != null && storeKey.trim().isNotEmpty) {
      _storeKey = storeKey.trim();
      await storage.setSetting('store_key', _storeKey);
    }
    if (wsToken != null) {
      _wsToken = wsToken.trim();
      await storage.setSetting('ws_token', _wsToken);
    }
    if (staticQris != null) {
      _staticQris = staticQris.trim();
      await storage.setSetting('static_qris', _staticQris);
    }
    if (qrisMerchantName != null) {
      _qrisMerchantName = qrisMerchantName.trim();
      await storage.setSetting('qris_merchant_name', _qrisMerchantName);
    }
    if (ownerPhone != null) {
      _ownerPhone = ownerPhone.replaceAll(RegExp(r'[^0-9]'), '');
      await storage.setSetting('owner_phone', _ownerPhone);
    }
    if (telegramChatId != null) {
      _telegramChatId = telegramChatId.trim();
      await storage.setSetting('telegram_chat_id', _telegramChatId);
    }
    if (waWebhookUrl != null) {
      _waWebhookUrl = waWebhookUrl.trim();
      await storage.setSetting('wa_webhook_url', _waWebhookUrl);
    }
    notifyListeners();
  }
}
