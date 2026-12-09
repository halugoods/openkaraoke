import 'package:flutter/foundation.dart';
import '../data/karaoke_db.dart';

class KaraokeTrack {
  final String id;
  final String title;
  final String channel;
  final Duration duration;
  final String thumbnailUrl;

  const KaraokeTrack({
    required this.id,
    required this.title,
    required this.channel,
    required this.duration,
    required this.thumbnailUrl,
  });
}

/// Manages paid song credits, queue, auto-lock state, and daily revenue.
class QuotaEngine extends ChangeNotifier {
  static const int skipChargeThresholdSec = 45;

  final KaraokeStorage storage;

  int _remainingSongs = 0;
  int _songPrice = 3000;
  String _cafeName = 'OpenKaraoke';
  String _cashierPin = '123456';
  String _ownerPin = '000000';
  String _workerUrl = 'https://nusa-qris.nusabyhalugoods.workers.dev';
  String _storeKey = 'kafe-karaoke-01';
  String _wsToken = '';
  String _staticQris = '';

  KaraokeTrack? _nowPlaying;
  final List<KaraokeTrack> _queue = [];
  List<RevenueEntry> _todayLogs = [];
  final Set<String> _appliedTxIds = {};

  QuotaEngine(this.storage);

  int get remainingSongs => _remainingSongs;
  int get songPrice => _songPrice;
  String get cafeName => _cafeName;
  String get cashierPin => _cashierPin;
  String get ownerPin => _ownerPin;
  String get workerUrl => _workerUrl;
  String get storeKey => _storeKey;
  String get wsToken => _wsToken;
  String get staticQris => _staticQris;
  bool get isQrisConfigured => _workerUrl.isNotEmpty && _storeKey.isNotEmpty && _wsToken.isNotEmpty;

  KaraokeTrack? get nowPlaying => _nowPlaying;
  List<KaraokeTrack> get queue => List.unmodifiable(_queue);
  List<RevenueEntry> get todayLogs => List.unmodifiable(_todayLogs);

  /// Locked whenever credits hit 0 and no active paid track is still playing.
  bool get isLocked => _remainingSongs <= 0 && _nowPlaying == null;

  /// How many additional songs can still be queued with remaining credits.
  int get availableToQueue {
    final committed = (_nowPlaying != null ? 1 : 0) + _queue.length;
    final free = _remainingSongs - committed;
    return free > 0 ? free : 0;
  }

  int get todayTotalRevenue => _todayLogs.fold(0, (s, e) => s + e.amount);
  int get todayQrisRevenue =>
      _todayLogs.where((e) => e.method == 'qris').fold(0, (s, e) => s + e.amount);
  int get todayCashRevenue =>
      _todayLogs.where((e) => e.method == 'cash').fold(0, (s, e) => s + e.amount);
  int get todaySongsSold => _todayLogs.fold(0, (s, e) => s + e.songs);

  Future<void> init() async {
    _remainingSongs = int.tryParse(await storage.getSetting('remaining_songs') ?? '0') ?? 0;
    _songPrice = int.tryParse(await storage.getSetting('song_price') ?? '3000') ?? 3000;
    _cafeName = (await storage.getSetting('cafe_name')) ?? 'OpenKaraoke';
    _cashierPin = (await storage.getSetting('cashier_pin')) ?? '123456';
    _ownerPin = (await storage.getSetting('owner_pin')) ?? '000000';
    _workerUrl = (await storage.getSetting('worker_url')) ?? 'https://nusa-qris.nusabyhalugoods.workers.dev';
    _storeKey = (await storage.getSetting('store_key')) ?? 'kafe-karaoke-01';
    _wsToken = (await storage.getSetting('ws_token')) ?? '';
    _staticQris = (await storage.getSetting('static_qris')) ?? '';
    await refreshTodayLogs();
    notifyListeners();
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

  /// Adds track to play immediately or queue. Returns false if no credits left.
  bool enqueue(KaraokeTrack track) {
    if (availableToQueue <= 0) return false;
    if (_nowPlaying == null) {
      _nowPlaying = track;
    } else {
      _queue.add(track);
    }
    notifyListeners();
    return true;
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

    if (chargeCredit && _remainingSongs > 0) {
      _remainingSongs -= 1;
      await storage.setSetting('remaining_songs', '$_remainingSongs');
    }

    if (_remainingSongs <= 0) {
      _nowPlaying = null;
      _queue.clear();
      notifyListeners();
      return null;
    }

    _nowPlaying = _queue.isNotEmpty ? _queue.removeAt(0) : null;
    notifyListeners();
    return _nowPlaying;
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
  }) async {
    if (cafeName != null && cafeName.trim().isNotEmpty) {
      _cafeName = cafeName.trim();
      await storage.setSetting('cafe_name', _cafeName);
    }
    if (songPrice != null && songPrice >= 500) {
      _songPrice = songPrice;
      await storage.setSetting('song_price', '$_songPrice');
    }
    if (cashierPin != null && cashierPin.length >= 4) {
      _cashierPin = cashierPin;
      await storage.setSetting('cashier_pin', _cashierPin);
    }
    if (ownerPin != null && ownerPin.length >= 4) {
      _ownerPin = ownerPin;
      await storage.setSetting('owner_pin', _ownerPin);
    }
    if (workerUrl != null) {
      _workerUrl = workerUrl.trim().replaceAll(RegExp(r'/$'), '');
      await storage.setSetting('worker_url', _workerUrl);
    }
    if (storeKey != null) {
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
    notifyListeners();
  }
}
