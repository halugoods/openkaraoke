import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:video_player/video_player.dart';
import '../services/license_service.dart';
import '../services/lyrics_service.dart';
import '../services/qris_client.dart';
import '../services/quota_engine.dart';
import '../services/tv_mirror_server.dart';
import '../services/youtube_karaoke_service.dart';
import 'cafe_bgm_sheet.dart';
import 'liquid_theme.dart';
import 'owner_panel_sheet.dart';
import 'payment_sheet.dart';
import 'widgets/floating_glass_dock.dart';
import 'widgets/liquid_pin_field.dart';
import 'widgets/liquid_player_bar.dart';

/// OpenKaraoke v2.2 — Symmetric Apple Liquid Glass × Neon Green.
/// 5 strictly standalone destinations:
///  0: Beranda (Katalog, Search, Karaoke|Vokal switch + Add to Playlist + Floating Playlist Card)
///  1: Pemutar (Video Karaoke HD + Lirik Auto|Manual + Liquid Glass Bar)
///  2: Playlist (Mulai Putar, Sedang Diputar, Naikkan #1, Hapus)
///  3: Lirik Virtual (QR HP Pengunjung + Cast TV + 1:1 TV WiFi Stage)
///  4: Kuota (Stepper 1..50 Lagu + Paket Diskon Custom + Panel Owner)
class KaraokeShell extends StatefulWidget {
  final LicenseService licenseService;
  final QuotaEngine engine;
  final QrisClient qrisClient;
  final YoutubeKaraokeService youtube;
  final TvMirrorService tvMirror;
  final LyricsService lyrics;
  final VoidCallback? onLicenseLoggedOut;
  final bool autoLoad;

  const KaraokeShell({
    super.key,
    required this.licenseService,
    required this.engine,
    required this.qrisClient,
    required this.youtube,
    required this.tvMirror,
    required this.lyrics,
    this.onLicenseLoggedOut,
    this.autoLoad = true,
  });

  @override
  State<KaraokeShell> createState() => _KaraokeShellState();
}

class _KaraokeShellState extends State<KaraokeShell> {
  static const _sysChannel = MethodChannel('com.nusa.karaoke/system');

  // 0=Beranda, 1=Pemutar, 2=Playlist, 3=Lirik Virtual, 4=Kuota
  int _navIndex = 0;
  bool _unitSelected = false; // Reveals stepper only after user taps "Pilih"
  int _unitQty = 1;
  SongPackage? _selectedBundle;
  bool _fullscreen = false;
  bool _miniPlayerExpanded = false;
  String _lastNotifKey = '';
  final BackdropKey _glassGroupKey = BackdropKey();

  // Discovery / Search state
  final _searchCtrl = TextEditingController();
  final _searchFocus = FocusNode();
  bool _searchFocused = false;
  bool _karaokeOnly = true; // Segmented Switch: true=Karaoke, false=Vokal
  bool _searching = false;
  String? _searchError;
  List<KaraokeTrack> _tracks = [];
  int _selectedGenre = 0;
  KaraokeTrack? _lastAddedTrack;

  static const _genres = [
    ('Semua', 'lagu indonesia populer'),
    ('Pop Indo', 'pop indonesia hits'),
    ('Galau', 'lagu galau indonesia'),
    ('90-an', 'dewa 19 peterpan sheila on 7'),
    ('Dangdut', 'dangdut koplo populer'),
    ('Barat', 'pop english hits'),
  ];

  // Video & Live Synced Lyrics state
  VideoPlayerController? _player;
  String? _loadedTrackId;

  bool get _hasActiveMedia => _player != null && _player!.value.isInitialized;
  bool get _isMediaPlaying =>
      _player != null && _player!.value.isInitialized && _player!.value.isPlaying;
  Duration get _mediaPosition =>
      _player != null && _player!.value.isInitialized ? _player!.value.position : Duration.zero;
  Duration get _mediaDuration =>
      _player != null && _player!.value.isInitialized ? _player!.value.duration : Duration.zero;
  bool _loadingVideo = false;
  String? _videoError;
  bool _advancing = false;
  String? _activeStreamVideoId;
  bool _recoveringStream = false;
  int _midSongRecoveries = 0;
  Duration _lastGoodPos = Duration.zero;
  bool _mirrorActive = false;
  String _mirrorUrl = '';

  LyricsResult _currentLyrics = const LyricsResult();
  bool _loadingLyrics = false;
  int _lyricOffsetMs = 0;
  bool _manualLyricMode = false; // false = Auto, true = Manual
  Timer? _syncTimer;
  late final CafeBgmController _bgm;
  StreamSubscription<IncomingQrisPayment>? _globalPaySub;
  StreamSubscription<GuestSongOrderEvent>? _guestOrderSub;
  final ValueNotifier<double> _progressNotifier = ValueNotifier<double>(0.0);
  final ValueNotifier<Duration> _positionNotifier = ValueNotifier<Duration>(Duration.zero);
  final ValueNotifier<Duration> _durationNotifier = ValueNotifier<Duration>(Duration.zero);
  final ValueNotifier<int> _activeLyricNotifier = ValueNotifier<int>(-1);
  final ValueNotifier<int> _guestListenersNotifier = ValueNotifier<int>(0);
  int get _activeLyricIdx => _activeLyricNotifier.value;
  final _lyricScrollCtrl = ScrollController();
  final _manualLyricCtrl = TextEditingController();
  List<GlobalKey> _lyricKeys = const [];
  Map<String, dynamic> _deviceDiagnostics = const {};
  DateTime _lastLyricsPushAt = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime _lastDiagRefreshAt = DateTime.fromMillisecondsSinceEpoch(0);

  String get _lyricsPublicUrl {
    final base = widget.engine.workerUrl.trim().replaceAll(RegExp(r'/$'), '');
    final key = widget.engine.storeKey.isEmpty ? 'kafe-karaoke-01' : widget.engine.storeKey;
    return '$base/lyrics/${Uri.encodeComponent(key)}';
  }

  @override
  void initState() {
    super.initState();
    _searchFocus.addListener(() {
      if (mounted && _searchFocused != _searchFocus.hasFocus) {
        setState(() => _searchFocused = _searchFocus.hasFocus);
      }
    });
    _bgm = CafeBgmController(
      widget.youtube,
      storage: widget.engine.storage,
      onMediaStateChanged: _syncMediaNotification,
    );
    unawaited(_bgm.loadSavedPlaylist());
    unawaited(_initAudioShieldAndDiagnostics());
    if (widget.engine.workerUrl.isNotEmpty) {
      widget.youtube.edgeBaseUrl = widget.engine.workerUrl;
    }
    widget.engine.addListener(_onEngineChanged);
    _sysChannel.setMethodCallHandler(_handleNativeMediaAction);
    final myDevice = widget.licenseService.state?.deviceId ?? '';
    if (myDevice.isNotEmpty && widget.qrisClient.deviceId != myDevice) {
      widget.qrisClient.deviceId = myDevice;
    }
    if (widget.engine.storeKey.isNotEmpty && widget.qrisClient.storeKey != widget.engine.storeKey) {
      widget.qrisClient.updateConfig(
        workerBaseUrl: widget.engine.workerUrl,
        storeKey: widget.engine.storeKey,
        wsToken: widget.engine.wsToken,
        deviceId: myDevice,
      );
    }
    _globalPaySub = widget.qrisClient.onPayment.listen(_onGlobalQrisPayment);
    _guestOrderSub = widget.qrisClient.onGuestSongOrder.listen(_onGuestSongOrder);
    if (widget.autoLoad) {
      _loadGenre(0);
    }
    _syncPlayerWithNowPlaying();
    // Adaptive sync cadence: 2.5s realtime when guests scan QR lyrics, 15s idle heartbeat when 0 listeners
    // so 2.4GHz WiFi/Bluetooth combo chips (e.g. Unisoc tablets) suffer zero periodic radio spikes!
    _syncTimer = Timer.periodic(const Duration(milliseconds: 2500), (_) {
      if (!_isMediaPlaying) return;
      final hasGuests = _guestListenersNotifier.value > 0;
      if (hasGuests ||
          DateTime.now().difference(_lastLyricsPushAt) >= const Duration(seconds: 15)) {
        _pushLiveLyrics();
      }
    });
  }

  Future<void> _initAudioShieldAndDiagnostics() async {
    try {
      await _sysChannel.invokeMethod('prepareCleanAudioRoute');
    } catch (_) {}
    await _refreshDeviceDiagnostics();
  }

  Future<void> _refreshDeviceDiagnostics() async {
    try {
      final raw = await _sysChannel.invokeMethod<dynamic>('getDeviceAudioDiagnostics');
      if (raw is Map) {
        final diag = raw.map((k, v) => MapEntry(k.toString(), v));
        _deviceDiagnostics = diag;
        _lastDiagRefreshAt = DateTime.now();
        widget.youtube.lowEndDeviceMode = diag['isLowEndDevice'] == true;
      }
    } catch (_) {}
  }

  Future<void> _onGlobalQrisPayment(IncomingQrisPayment payment) async {
    // Guest QR Self-Order payments credit the guest's isolated server session (NOT the tablet kiosk pool!)
    final guestSessionId = payment.metadata?['guestSessionId']?.toString() ?? '';
    if (guestSessionId.isNotEmpty) {
      final gName = payment.metadata?['guestName']?.toString() ?? 'Tamu QR';
      if (mounted) {
        _showToast('QRIS $gName (${formatRupiah(payment.amount)}) lunas · siap pesan lagu');
      }
      return;
    }

    // STRICT MULTI-TABLET ISOLATION: In a 2+ tablet café sharing one storeKey, only credit the
    // originating tablet whose deviceId created the invoice!
    final targetDev = payment.metadata?['deviceId']?.toString() ?? '';
    final myDev = widget.licenseService.state?.deviceId ?? '';
    if (targetDev.isNotEmpty && myDev.isNotEmpty && targetDev != myDev) {
      return;
    }
    final songsFromMeta = (payment.metadata?['songs'] as num?)?.toInt();
    final songs = (songsFromMeta != null && songsFromMeta > 0)
        ? songsFromMeta
        : (widget.engine.songPrice > 0 ? (payment.baseAmount ~/ widget.engine.songPrice).clamp(1, 50) : 1);
    final added = await widget.engine.addCredits(
      songs: songs,
      method: 'qris',
      amount: payment.baseAmount,
      txId: payment.transactionId,
    );
    if (!added || !mounted) return;
    unawaited(
      _sysChannel.invokeMethod('playPaymentSuccessSound', {
        'songs': songs,
        'amount': payment.amount,
      }).catchError((_) {}),
    );
    HapticFeedback.heavyImpact();
    _showToast('Pembayaran QRIS Lunas (${formatRupiah(payment.amount)}) · +$songs lagu masuk kuota!');
  }

  void _onGuestSongOrder(GuestSongOrderEvent ev) {
    if (!mounted || ev.id.isEmpty) return;
    final track = KaraokeTrack(
      id: ev.id,
      title: ev.title,
      channel: ev.channel,
      duration: Duration(seconds: ev.durationSec),
      thumbnailUrl: ev.thumbnailUrl,
      requestedBy: ev.requestedBy,
      fromGuestQr: true,
    );
    final ok = widget.engine.enqueue(track, bypassQuotaCheck: true);
    if (ok) {
      unawaited(widget.youtube.prefetchStreamUrl(track.id));
      _pushLiveLyrics();
      _showToast('Pesanan ${ev.requestedBy}: ${LyricsService.cleanYoutubeTitle(ev.title)}');
    }
  }

  Future<dynamic> _handleNativeMediaAction(MethodCall call) async {
    if (!mounted) return null;
    if (call.method == 'mediaAction') {
      final act = call.arguments?.toString();
      if (widget.engine.nowPlaying == null && _bgm.nowPlaying != null) {
        if (act == 'togglePlay') {
          await _bgm.togglePlay();
        } else if (act == 'next') {
          await _bgm.nextTrack();
        }
        return null;
      }
      if (act == 'togglePlay') {
        _togglePlay();
      } else if (act == 'next') {
        await _skipSong();
      }
    }
    return null;
  }

  void _syncMediaNotification() {
    final track = widget.engine.nowPlaying;
    if (track == null) {
      final bgmTrack = _bgm.nowPlaying;
      if (bgmTrack != null) {
        final bgmPlaying = _bgm.isPlaying;
        final bgmTitle = LyricsService.cleanYoutubeTitle(bgmTrack.title);
        final nextBgm = _bgm.queue.isNotEmpty
            ? 'Berikutnya: ${LyricsService.cleanYoutubeTitle(_bgm.queue.first.title)}'
            : 'Audio latar aktif · layar mati tetap menyala';
        final key = 'bgm|${bgmTrack.id}|$bgmPlaying|$nextBgm';
        if (key == _lastNotifKey) return;
        _lastNotifKey = key;
        unawaited(
          _sysChannel.invokeMethod('updateMediaNotification', {
            'title': bgmTitle.isEmpty ? bgmTrack.title : bgmTitle,
            'artist': 'Musik Kafe · ${bgmTrack.channel}',
            'currentLine': bgmPlaying ? 'Musik Kafe · Berputar di latar belakang' : 'Musik Kafe · Dijeda',
            'nextLine': nextBgm,
            'isPlaying': bgmPlaying,
          }).catchError((_) {}),
        );
        return;
      }
      if (_lastNotifKey.isNotEmpty) {
        _lastNotifKey = '';
        unawaited(_sysChannel.invokeMethod('stopMediaNotification').catchError((_) {}));
      }
      return;
    }
    final isPlaying = _isMediaPlaying;
    final cleanTitle = LyricsService.cleanYoutubeTitle(track.title);
    String currentLine = '';
    String nextLine = '';
    if (_currentLyrics.syncedLines.isNotEmpty) {
      final idx = _activeLyricIdx;
      if (idx >= 0 && idx < _currentLyrics.syncedLines.length) {
        currentLine = _currentLyrics.syncedLines[idx].text;
        if (idx + 1 < _currentLyrics.syncedLines.length) {
          nextLine = _currentLyrics.syncedLines[idx + 1].text;
        }
      } else {
        currentLine = _currentLyrics.syncedLines.first.text;
        if (_currentLyrics.syncedLines.length > 1) {
          nextLine = _currentLyrics.syncedLines[1].text;
        }
      }
    }
    final key = '${track.id}|$isPlaying|$currentLine|$nextLine';
    if (key == _lastNotifKey) return;
    _lastNotifKey = key;
    unawaited(
      _sysChannel.invokeMethod('updateMediaNotification', {
        'title': cleanTitle.isEmpty ? track.title : cleanTitle,
        'artist': track.channel,
        'currentLine': currentLine,
        'nextLine': nextLine,
        'isPlaying': isPlaying,
      }).catchError((_) {}),
    );
  }

  @override
  void dispose() {
    _sysChannel.setMethodCallHandler(null);
    unawaited(_sysChannel.invokeMethod('stopMediaNotification').catchError((_) {}));
    _syncTimer?.cancel();
    _bgm.dispose();
    _globalPaySub?.cancel();
    _guestOrderSub?.cancel();
    _progressNotifier.dispose();
    _positionNotifier.dispose();
    _durationNotifier.dispose();
    _activeLyricNotifier.dispose();
    _guestListenersNotifier.dispose();
    widget.engine.removeListener(_onEngineChanged);
    _disposePlayer();
    _searchFocus.dispose();
    _searchCtrl.dispose();
    _lyricScrollCtrl.dispose();
    _manualLyricCtrl.dispose();
    super.dispose();
  }

  void _onEngineChanged() {
    if (!mounted) return;
    setState(() {});
    _syncPlayerWithNowPlaying();
  }

  Future<void> _loadGenre(int index) async {
    setState(() {
      _selectedGenre = index;
      _searching = true;
      _searchError = null;
    });
    try {
      final baseQ = _genres[index].$2;
      final res = await widget.youtube.search(baseQ, karaokeOnly: _karaokeOnly);
      if (!mounted) return;
      setState(() => _tracks = res);
    } catch (_) {
      if (!mounted) return;
      setState(() => _searchError = 'Gagal memuat katalog lagu. Cek koneksi internet.');
    } finally {
      if (mounted) setState(() => _searching = false);
    }
  }

  Future<void> _runSearch() async {
    final q = _searchCtrl.text.trim();
    if (q.isEmpty) {
      await _loadGenre(_selectedGenre);
      return;
    }
    setState(() {
      _searching = true;
      _searchError = null;
    });
    try {
      final res = await widget.youtube.search(q, karaokeOnly: _karaokeOnly);
      if (!mounted) return;
      setState(() => _tracks = res);
    } catch (e) {
      if (!mounted) return;
      setState(() => _searchError = 'Pencarian gagal: $e');
    } finally {
      if (mounted) setState(() => _searching = false);
    }
  }

  Future<void> _syncPlayerWithNowPlaying() async {
    final track = widget.engine.nowPlaying;
    if (track == null) {
      if (_loadedTrackId != null) {
        await _disposePlayer();
        _loadedTrackId = null;
        _currentLyrics = const LyricsResult();
        _activeLyricNotifier.value = -1;
        _updateMirrorState();
        _pushLiveLyrics();
        _syncMediaNotification();
      }
      return;
    }
    if (track.id == _loadedTrackId) {
      _updateMirrorState();
      return;
    }

    unawaited(_bgm.pauseForKaraoke());
    _loadedTrackId = track.id;
    _activeStreamVideoId = track.id;
    _midSongRecoveries = 0;
    _recoveringStream = false;
    _lastGoodPos = Duration.zero;
    _activeLyricNotifier.value = -1;
    _currentLyrics = const LyricsResult();
    setState(() {
      _loadingVideo = true;
      _loadingLyrics = true;
      _videoError = null;
    });

    // Run old player disposal, stream resolution, and lyrics loading IN PARALLEL.
    // Video waits for lyrics before calling play() so A/V and lyrics start 100% synced at 00:00!
    final disposeFuture = _disposePlayer();
    final initialLyricsFuture = _loadLyricsForTrack(track).timeout(
      const Duration(seconds: 7),
      onTimeout: () {},
    );
    try {
      await disposeFuture;
      final candidates = <KaraokeTrack>[track];
      for (int cIdx = 0; cIdx < candidates.length; cIdx++) {
        final candidate = candidates[cIdx];
        for (int tier = 0; tier < 2; tier++) {
          VideoPlayerController? ctrl;
          try {
            final stream = await widget.youtube.resolveStream(
              candidate.id,
              forceRefresh: tier > 0,
              clientTier: tier,
            );
            if (!mounted || widget.engine.nowPlaying?.id != track.id) return;

            ctrl = VideoPlayerController.networkUrl(
              stream.url,
              formatHint: stream.isDash
                  ? VideoFormat.dash
                  : (stream.isHls ? VideoFormat.hls : null),
              httpHeaders: stream.headers,
              videoPlayerOptions: VideoPlayerOptions(allowBackgroundPlayback: true),
            );
            await ctrl.initialize().timeout(const Duration(seconds: 8));
            // Wait for lyrics to finish loading BEFORE starting playback so song & lyrics stay synced from 0:00!
            if (cIdx == 0) {
              await initialLyricsFuture;
            } else {
              await _loadLyricsForTrack(track, overrideVideoId: candidate.id).timeout(
                const Duration(seconds: 6),
                onTimeout: () {},
              );
            }
            if (!mounted || widget.engine.nowPlaying?.id != track.id) {
              await ctrl.dispose();
              return;
            }
            _activeStreamVideoId = candidate.id;
            unawaited(_sysChannel.invokeMethod('prepareCleanAudioRoute').catchError((_) {}));
            ctrl.addListener(_onPlayerTick);
            await ctrl.play();
            if (!mounted) {
              await ctrl.dispose();
              return;
            }
            setState(() {
              _player = ctrl;
              _loadingVideo = false;
            });
            if (candidate.id != track.id) {
              _showToast('Dialihkan ke versi karaoke bebas iklan');
            }
            unawaited(widget.qrisClient.syncOmzetDelta(songsPlayedDelta: 1));
            widget.tvMirror.pushPlay(
              streamUrl: stream.url.toString(),
              title: LyricsService.cleanYoutubeTitle(track.title),
              remainingSongs: widget.engine.remainingSongs,
              cafeName: widget.engine.cafeName,
              queue: widget.engine.queue.map((e) => LyricsService.cleanYoutubeTitle(e.title)).toList(),
            );
            _pushLiveLyrics();
            _syncMediaNotification();

            // Pre-warm NEXT queued track only on devices with generous RAM/WiFi headroom
            // (skip on low-end tablets during active playback to avoid 2.4GHz BT/WiFi jitter!)
            if (widget.engine.queue.isNotEmpty && !widget.youtube.lowEndDeviceMode) {
              unawaited(widget.youtube.prefetchStreamUrl(widget.engine.queue.first.id));
            }
            return;
          } catch (_) {
            if (ctrl != null) {
              unawaited(ctrl.dispose().catchError((_) {}));
            }
            widget.youtube.invalidateStreamCache(candidate.id);
          }
        }

        // If primary track failed direct ad-free ExoPlayer, automatically find & try alternate karaoke uploads
        if (cIdx == 0) {
          try {
            final cleanQ = LyricsService.cleanYoutubeTitle(track.title);
            final alts = await widget.youtube.search(cleanQ, karaokeOnly: _karaokeOnly, limit: 6);
            for (final a in alts) {
              if (a.id != track.id && candidates.length < 4) {
                candidates.add(a);
              }
            }
          } catch (_) {}
        }
      }
      throw Exception('All ad-free stream candidates failed');
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loadingVideo = false;
        _videoError = 'Video tidak dapat diputar. Pilih versi lagu lain atau coba ulang.';
      });
    }
  }

  Future<void> _loadLyricsForTrack(KaraokeTrack track, {String? customQuery, String? overrideVideoId}) async {
    try {
      final activeVid = overrideVideoId ?? track.id;
      YoutubeVideoLyricsHints hints = const YoutubeVideoLyricsHints();
      if (customQuery == null) {
        hints = await widget.youtube.fetchVideoLyricsHints(activeVid);
      }
      final dur = track.duration.inSeconds > 0 ? track.duration : hints.duration;
      final res = await widget.lyrics.fetchLyrics(
        customQuery ?? track.title,
        track.channel,
        videoDuration: dur,
        youtubeCaptions: customQuery == null ? hints.timedCaptions : const [],
        youtubeDescription: customQuery == null ? hints.description : '',
        workerUrl: widget.engine.workerUrl,
        storeKey: widget.engine.storeKey,
        videoId: activeVid,
      );
      if (!mounted || widget.engine.nowPlaying?.id != track.id) return;
      setState(() {
        _currentLyrics = res;
        _lyricOffsetMs = res.initialOffsetMs;
        _manualLyricMode = !res.hasRealSync;
        _lyricKeys = List.generate(res.syncedLines.length, (_) => GlobalKey());
        _loadingLyrics = false;
      });
      _activeLyricNotifier.value = -1;
      _pushLiveLyrics();
      _syncMediaNotification();
    } catch (_) {
      if (mounted) setState(() => _loadingLyrics = false);
    }
  }

  void _syncToLyricLine(int idx) {
    if (!_hasActiveMedia || idx < 0 || idx >= _currentLyrics.syncedLines.length) return;
    HapticFeedback.mediumImpact();
    final targetLineMs = _currentLyrics.syncedLines[idx].timeMs;
    final currentPosMs = _mediaPosition.inMilliseconds;
    setState(() {
      _lyricOffsetMs = (targetLineMs - currentPosMs).clamp(-90000, 90000);
    });
    _activeLyricNotifier.value = idx;
    _scrollToActiveLyric(idx);
    _pushLiveLyrics(saveOffset: true);
    _showToast('Sinkronisasi tersimpan otomatis');
  }

  void _scrollToActiveLyric(int idx) {
    if (idx < 0 || idx >= _lyricKeys.length) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final ctx = _lyricKeys[idx].currentContext;
      if (ctx != null) {
        Scrollable.ensureVisible(
          ctx,
          alignment: 0.36,
          duration: const Duration(milliseconds: 340),
          curve: Curves.easeOutCubic,
        );
      }
    });
  }

  void _onPlayerTick() {
    final p = _player;
    if (p == null || !mounted) return;
    if (p.value.hasError && !_recoveringStream && _midSongRecoveries < 2) {
      unawaited(_recoverMidSongStream());
      return;
    }
    if (!p.value.isInitialized) return;
    if (p.value.isPlaying && p.value.position > Duration.zero) {
      _lastGoodPos = p.value.position;
    }
    _handlePositionAndLyricsTick(p.value.position, p.value.duration);
  }

  Future<void> _recoverMidSongStream() async {
    final track = widget.engine.nowPlaying;
    final vid = _activeStreamVideoId ?? track?.id;
    if (track == null || vid == null || _recoveringStream) return;
    _recoveringStream = true;
    _midSongRecoveries += 1;
    final resumeAt = _lastGoodPos;
    try {
      widget.youtube.invalidateStreamCache(vid);
      final stream = await widget.youtube.resolveStream(vid, forceRefresh: true);
      if (!mounted || widget.engine.nowPlaying?.id != track.id) return;
      final ctrl = VideoPlayerController.networkUrl(
        stream.url,
        formatHint: stream.isDash
            ? VideoFormat.dash
            : (stream.isHls ? VideoFormat.hls : null),
        httpHeaders: stream.headers,
        videoPlayerOptions: VideoPlayerOptions(allowBackgroundPlayback: true),
      );
      await ctrl.initialize().timeout(const Duration(seconds: 8));
      if (resumeAt > const Duration(seconds: 1)) {
        await ctrl.seekTo(resumeAt);
      }
      ctrl.addListener(_onPlayerTick);
      await ctrl.play();
      if (!mounted || widget.engine.nowPlaying?.id != track.id) {
        await ctrl.dispose();
        return;
      }
      final old = _player;
      _player = ctrl;
      if (old != null) {
        old.removeListener(_onPlayerTick);
        unawaited(old.dispose().catchError((_) {}));
      }
      setState(() {});
    } catch (_) {
      // Leave current state; user can tap Coba Ulang if recovery fails twice
    } finally {
      _recoveringStream = false;
    }
  }

  void _handlePositionAndLyricsTick(Duration pos, Duration dur) {
    if (!mounted) return;

    if (_currentLyrics.hasSynced && !_manualLyricMode) {
      final posMs = (pos.inMilliseconds + _lyricOffsetMs + 180).clamp(0, 9999999);
      int idx = -1;
      for (int i = 0; i < _currentLyrics.syncedLines.length; i++) {
        if (_currentLyrics.syncedLines[i].timeMs <= posMs) {
          idx = i;
        } else {
          break;
        }
      }
      if (idx != _activeLyricIdx) {
        _activeLyricNotifier.value = idx;
        _scrollToActiveLyric(idx);
        _syncMediaNotification();
      }
    }

    if (dur.inMilliseconds > 0) {
      final ratio = (pos.inMilliseconds / dur.inMilliseconds).clamp(0.0, 1.0);
      if ((ratio - _progressNotifier.value).abs() >= 0.008) {
        _progressNotifier.value = ratio;
      }
    }
    if (pos.inSeconds != _positionNotifier.value.inSeconds) {
      _positionNotifier.value = pos;
    }
    if (dur.inSeconds != _durationNotifier.value.inSeconds && dur > Duration.zero) {
      _durationNotifier.value = dur;
    }
    if (!_advancing && dur.inSeconds > 5 && pos >= dur - const Duration(milliseconds: 500)) {
      _advancing = true;
      widget.engine.onSongCompleted().whenComplete(() {
        _advancing = false;
        _updateMirrorState();
        _pushLiveLyrics();
      });
    }
    // Zero full-tree setState(() {}) per second during playback — ValueListenableBuilder updates progress bar at 0 overhead!
  }

  Future<void> _pushLiveLyrics({bool saveOffset = false}) async {
    _lastLyricsPushAt = DateTime.now();
    if (DateTime.now().difference(_lastDiagRefreshAt) >= const Duration(seconds: 60)) {
      unawaited(_refreshDeviceDiagnostics());
    }
    final track = widget.engine.nowPlaying;
    final queueList = widget.engine.queue
        .take(8)
        .map((t) => {'title': LyricsService.cleanYoutubeTitle(t.title), 'artist': t.channel})
        .toList();

    final Map<String, dynamic> payload = track == null
        ? {
            'trackId': '',
            'remainingSongs': widget.engine.remainingSongs,
            'queue': queueList,
            if (_deviceDiagnostics.isNotEmpty) 'deviceDiag': _deviceDiagnostics,
          }
        : {
            'trackId': track.id,
            'title': LyricsService.cleanYoutubeTitle(track.title),
            'artist': track.channel,
            'thumbnailUrl': track.thumbnailUrl,
            'lrcLines': _currentLyrics.syncedLines.map((e) => e.toJson()).toList(),
            'plainLyrics': _currentLyrics.plainLyrics,
            'hasRealSync': _currentLyrics.hasRealSync,
            'positionMs': _hasActiveMedia ? _mediaPosition.inMilliseconds : 0,
            'offsetMs': _lyricOffsetMs,
            'durationMs': _hasActiveMedia && _mediaDuration.inMilliseconds > 0
                ? _mediaDuration.inMilliseconds
                : track.duration.inMilliseconds,
            'isPlaying': _isMediaPlaying,
            'updatedAt': DateTime.now().millisecondsSinceEpoch,
            'remainingSongs': widget.engine.remainingSongs,
            'queue': queueList,
            if (_deviceDiagnostics.isNotEmpty) 'deviceDiag': _deviceDiagnostics,
          };

    final listeners = await widget.lyrics.pushLiveState(
      workerUrl: widget.engine.workerUrl,
      storeKey: widget.engine.storeKey,
      wsToken: widget.engine.wsToken,
      state: payload,
      saveOffset: saveOffset,
    );
    if (mounted && listeners != _guestListenersNotifier.value) {
      _guestListenersNotifier.value = listeners;
    }
  }

  Future<void> _disposePlayer() async {
    _progressNotifier.value = 0.0;
    _positionNotifier.value = Duration.zero;
    _durationNotifier.value = Duration.zero;
    final old = _player;
    _player = null;
    if (old != null) {
      old.removeListener(_onPlayerTick);
      await old.dispose();
    }
  }

  void _updateMirrorState() {
    if (widget.engine.isLocked || widget.engine.nowPlaying == null) {
      widget.tvMirror.pushLock(
        widget.engine.remainingSongs,
        cafeName: widget.engine.cafeName,
        queue: widget.engine.queue.map((e) => LyricsService.cleanYoutubeTitle(e.title)).toList(),
      );
    }
  }

  Future<void> _toggleLanMirror() async {
    if (_mirrorActive) {
      await widget.tvMirror.stopLanServer();
      setState(() {
        _mirrorActive = false;
        _mirrorUrl = '';
      });
    } else {
      final url = await widget.tvMirror.startLanServer();
      _updateMirrorState();
      setState(() {
        _mirrorActive = url != null;
        _mirrorUrl = url ?? '';
      });
    }
  }

  Future<void> _openCastTv() async {
    final ok = await TvMirrorService.openCastSettings();
    if (!ok && mounted) {
      _showToast('Buka Pengaturan Layar / Smart View, atau pakai TV WiFi 1:1 di samping');
    }
  }

  /// Adds track strictly to Playlist (deferred play — prevents duplicate selection!).
  void _onAddToPlaylist(KaraokeTrack track) {
    if (widget.engine.containsTrack(track.id)) {
      HapticFeedback.lightImpact();
      _showToast('Lagu ini sudah ada di Playlist');
      return;
    }
    HapticFeedback.selectionClick();
    if (widget.engine.availableToQueue <= 0) {
      setState(() => _navIndex = 4);
      _showToast('Kuota lagu habis — tambah kuota dulu');
      return;
    }
    final ok = widget.engine.enqueue(track, autoPlay: false);
    if (ok) {
      setState(() => _lastAddedTrack = track);
      // Pre-resolve direct MP4 URL immediately so tapping Play starts near-instantly!
      unawaited(widget.youtube.prefetchStreamUrl(track.id));
      _pushLiveLyrics();
    }
  }

  /// Starts playing from the Playlist and opens Pemutar tab cleanly.
  void _startPlaylistAndOpenPlayer() {
    HapticFeedback.mediumImpact();
    if (widget.engine.nowPlaying == null) {
      final started = widget.engine.startPlaylist();
      if (started == null) {
        _showToast('Tambahkan lagu ke Playlist terlebih dahulu');
        return;
      }
    }
    setState(() {
      _navIndex = 1;
    });
    _pushLiveLyrics();
  }

  Future<void> _skipSong({bool chargeCredit = true}) async {
    final played = _mediaPosition;
    await widget.engine.skipCurrentSong(played: played, chargeCredit: chargeCredit);
    _pushLiveLyrics();
  }

  void _togglePlay() {
    final p = _player;
    if (p == null || !p.value.isInitialized) {
      if (widget.engine.queue.isNotEmpty) _startPlaylistAndOpenPlayer();
      return;
    }
    final Future<void> op;
    if (p.value.isPlaying) {
      op = p.pause();
      widget.tvMirror.pushControl('pause');
    } else {
      op = p.play();
      widget.tvMirror.pushControl('resume');
    }
    unawaited(
      op.then((_) {
        if (!mounted) return;
        setState(() {});
        _pushLiveLyrics();
        _syncMediaNotification();
      }),
    );
  }

  void _restartSong() {
    final p = _player;
    if (p == null || !p.value.isInitialized) return;
    p.seekTo(Duration.zero);
    p.play();
    setState(() {});
    _pushLiveLyrics();
  }

  Future<void> _openPayment({int? songs, SongPackage? package, int tab = 0}) async {
    await showDialog(
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.72),
      builder: (_) => PaymentSheet(
        engine: widget.engine,
        qrisClient: widget.qrisClient,
        initialSongs: songs ?? _unitQty,
        initialPackage: package,
        initialTab: tab,
      ),
    );
  }

  Future<void> _openOwnerPanel() async {
    await showDialog(
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.72),
      builder: (_) => OwnerPanelSheet(
        engine: widget.engine,
        qrisClient: widget.qrisClient,
        tvMirror: widget.tvMirror,
        licenseService: widget.licenseService,
        onLicenseLoggedOut: widget.onLicenseLoggedOut,
      ),
    );
  }

  /// Verifies 6-digit Owner OR Kasir PIN before granting access to BGM Mode or Quota Reset.
  Future<bool> _verifyStaffPinDialog({required String title, required String subtitle}) async {
    final pinCtrl = LiquidPinController();
    final ok = await showDialog<bool>(
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.76),
      builder: (ctx) => Dialog(
        backgroundColor: Colors.transparent,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 400),
          child: LiquidGlassBox(
            borderRadius: 24,
            blur: 14,
            useSharedGroup: false,
            padding: const EdgeInsets.all(20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(title, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w900)),
                const SizedBox(height: 4),
                Text(subtitle, style: const TextStyle(fontSize: 12, color: LiquidColors.muted)),
                const SizedBox(height: 14),
                LiquidPinField(
                  label: 'PIN Owner / Kasir',
                  controller: pinCtrl,
                  onCompleted: (val) {
                    final valid = widget.engine.verifyOwnerPin(val) || val == widget.engine.cashierPin;
                    if (valid) {
                      HapticFeedback.mediumImpact();
                      Navigator.of(ctx).pop(true);
                    } else {
                      pinCtrl.triggerError('PIN salah — masukkan PIN Owner atau Kasir');
                    }
                  },
                ),
                const SizedBox(height: 12),
                TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Batal')),
              ],
            ),
          ),
        ),
      ),
    );
    pinCtrl.dispose();
    return ok == true;
  }

  Future<void> _openCafeBgm() async {
    final granted = await _verifyStaffPinDialog(
      title: 'Akses Musik Kafe',
      subtitle: 'Masukkan 6 digit PIN Owner atau Kasir untuk mengatur musik latar kafe.',
    );
    if (!granted || !mounted) return;
    await showDialog(
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.78),
      builder: (_) => CafeBgmSheet(bgm: _bgm, youtube: widget.youtube),
    );
    if (mounted) setState(() {});
  }

  Future<void> _confirmClearQuota() async {
    final remaining = widget.engine.remainingSongs;
    if (remaining <= 0) return;
    final granted = await _verifyStaffPinDialog(
      title: 'Hapus Sisa Kuota ($remaining Lagu)?',
      subtitle: 'Masukkan PIN Owner atau Kasir untuk mereset sisa kuota ke 0.',
    );
    if (!granted || !mounted) return;
    await widget.engine.clearRemainingQuota();
    _loadedTrackId = null;
    _updateMirrorState();
    _pushLiveLyrics();
    _syncMediaNotification();
    _showToast('Sisa kuota ($remaining lagu) berhasil dihapus');
  }

  void _showToast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).clearSnackBars();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg, style: const TextStyle(fontWeight: FontWeight.w700, color: LiquidColors.inkDark)),
        backgroundColor: LiquidColors.lime,
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  double get _progressRatio {
    final dur = _mediaDuration;
    if (!_hasActiveMedia || dur.inMilliseconds <= 0) return 0;
    return (_mediaPosition.inMilliseconds / dur.inMilliseconds).clamp(0.0, 1.0);
  }

  bool get _hasFloatingPlaylistCard =>
      _navIndex == 0 && (widget.engine.queue.isNotEmpty || widget.engine.nowPlaying != null);

  @override
  Widget build(BuildContext context) {
    final activeArt = widget.engine.nowPlaying?.thumbnailUrl;

    if (_fullscreen && _hasActiveMedia) {
      return Scaffold(
        backgroundColor: Colors.black,
        body: Stack(
          fit: StackFit.expand,
          children: [
            Center(
              child: AspectRatio(
                aspectRatio: _player!.value.aspectRatio,
                child: VideoPlayer(_player!),
              ),
            ),
            Positioned(
              top: 20,
              right: 20,
              child: SafeArea(
                child: Row(
                  children: [
                    GlassCircleButton(
                      icon: Icons.qr_code_rounded,
                      onTap: () => setState(() {
                        _fullscreen = false;
                        _navIndex = 3;
                      }),
                      tooltip: 'Lirik Virtual',
                    ),
                    const SizedBox(width: 10),
                    GlassCircleButton(
                      icon: Icons.fullscreen_exit_rounded,
                      highlighted: true,
                      onTap: () => setState(() => _fullscreen = false),
                      tooltip: 'Keluar Layar Penuh',
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      );
    }

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_fullscreen) {
          setState(() => _fullscreen = false);
          return;
        }
        // Move cleanly to background so ExoPlayer + 2-line live lyrics notification keep running!
        unawaited(_sysChannel.invokeMethod('moveToBackground').catchError((_) {}));
      },
      child: Scaffold(
        backgroundColor: LiquidColors.bg,
        body: NeonAmbientBackground(
          artworkUrl: activeArt,
          child: BackdropGroup(
            backdropKey: _glassGroupKey,
            child: SafeArea(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final isLandscape = constraints.maxWidth >= 680 && constraints.maxWidth > constraints.maxHeight;
                  return isLandscape
                      ? _buildLandscapeLayout(constraints)
                      : _buildPortraitLayout(constraints);
                },
              ),
            ),
          ),
        ),
      ),
    );
  }

  // ===========================================================================
  // PORTRAIT SHELL (Floating Liquid Glass Navbar + Interactive Floating Playlist Card)
  // ===========================================================================
  Widget _buildPortraitLayout(BoxConstraints box) {
    final showMiniLyricBar = _navIndex != 1 && widget.engine.nowPlaying != null;
    final showPlaylistCard = !showMiniLyricBar && _hasFloatingPlaylistCard;
    final extraBottom = showMiniLyricBar
        ? (_miniPlayerExpanded ? 310.0 : 172.0)
        : (showPlaylistCard ? 172.0 : 98.0);
    return Stack(
      children: [
        Positioned.fill(
          child: switch (_navIndex) {
            0 => _buildDiscoverPage(bottomPad: extraBottom),
            1 => _buildPlayerPage(bottomPad: 96),
            2 => _buildPlaylistPage(bottomPad: extraBottom),
            3 => _buildVirtualLyricsPage(bottomPad: extraBottom),
            _ => _buildQuotaAndOwnerPage(bottomPad: extraBottom),
          },
        ),
        if (showPlaylistCard)
          Positioned(
            left: 16,
            right: 16,
            bottom: 84,
            child: _buildFloatingPlaylistCard(),
          )
        else if (showMiniLyricBar)
          Positioned(
            left: 16,
            right: 16,
            bottom: 84,
            child: _buildPortraitMiniLiveLyricBar(),
          ),
        Positioned(
          left: 14,
          right: 14,
          bottom: 10,
          child: FloatingGlassDock(
            currentIndex: _navIndex,
            queueCount: widget.engine.queue.length,
            remainingSongs: widget.engine.remainingSongs,
            onSelect: (idx) => setState(() => _navIndex = idx),
          ),
        ),
      ],
    );
  }

  /// Expandable floating Live Lyric + Now-Playing card for Portrait when browsing other tabs.
  Widget _buildPortraitMiniLiveLyricBar() {
    final track = widget.engine.nowPlaying!;
    final isPlaying = _isMediaPlaying;
    final cleanTitle = LyricsService.cleanYoutubeTitle(track.title);

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460),
        child: ValueListenableBuilder<int>(
          valueListenable: _activeLyricNotifier,
          builder: (context, activeIdx, _) {
            final lines = _currentLyrics.syncedLines;
            final liveLine = (activeIdx >= 0 && activeIdx < lines.length) ? lines[activeIdx].text : cleanTitle;

            return LiquidGlassBox(
              borderRadius: 22,
              blur: 11,
              useSharedGroup: false,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              child: AnimatedSize(
                duration: const Duration(milliseconds: 220),
                curve: Curves.easeOutCubic,
                alignment: Alignment.bottomCenter,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () {
                        HapticFeedback.selectionClick();
                        setState(() => _navIndex = 1);
                      },
                      child: Row(
                        children: [
                          ClipRRect(
                            borderRadius: BorderRadius.circular(10),
                            child: Image.network(
                              track.thumbnailUrl,
                              width: 40,
                              height: 40,
                              cacheWidth: 120,
                              cacheHeight: 120,
                              filterQuality: FilterQuality.low,
                              fit: BoxFit.cover,
                              errorBuilder: (_, __, ___) => Container(
                                width: 40,
                                height: 40,
                                color: LiquidColors.bgElevated,
                                child: const Icon(Icons.music_note_rounded, color: LiquidColors.lime, size: 20),
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  _miniPlayerExpanded ? cleanTitle : liveLine,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w800,
                                    color: _miniPlayerExpanded ? Colors.white : LiquidColors.lime,
                                  ),
                                ),
                                const SizedBox(height: 1),
                                Text(
                                  _miniPlayerExpanded ? track.channel : '$cleanTitle · ${track.channel}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(fontSize: 11, color: LiquidColors.muted),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 4),
                          GlassCircleButton(
                            icon: _miniPlayerExpanded
                                ? Icons.keyboard_arrow_down_rounded
                                : Icons.keyboard_arrow_up_rounded,
                            size: 34,
                            onTap: () {
                              HapticFeedback.selectionClick();
                              setState(() => _miniPlayerExpanded = !_miniPlayerExpanded);
                            },
                            tooltip: _miniPlayerExpanded ? 'Perkecil Lirik' : 'Perbesar Lirik',
                          ),
                          const SizedBox(width: 6),
                          GlassCircleButton(
                            icon: isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
                            size: 36,
                            highlighted: true,
                            onTap: _togglePlay,
                          ),
                        ],
                      ),
                    ),
                    if (_miniPlayerExpanded) ...[
                      const SizedBox(height: 10),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                        decoration: BoxDecoration(
                          color: const Color(0x8A070905),
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(color: LiquidColors.glassBorderSoft),
                        ),
                        child: lines.isNotEmpty
                            ? Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                mainAxisSize: MainAxisSize.min,
                                children: _buildExpandedMiniLyricWindow(lines, activeIdx),
                              )
                            : Text(
                                _currentLyrics.plainLyrics.trim().isNotEmpty
                                    ? _currentLyrics.plainLyrics.trim().split('\n').take(4).join('\n')
                                    : 'Lirik berjalan di layar pemutar utama.',
                                maxLines: 4,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: LiquidColors.ink, height: 1.45),
                              ),
                      ),
                    ],
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  List<Widget> _buildExpandedMiniLyricWindow(List<LyricLine> lines, int activeIdx) {
    final center = activeIdx < 0 ? 0 : activeIdx;
    final start = (center - 1).clamp(0, lines.length - 1);
    final end = (start + 4).clamp(0, lines.length);
    return List.generate(end - start, (offset) {
      final i = start + offset;
      final isActive = i == activeIdx;
      final isPast = i < activeIdx;
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 2.5),
        child: Text(
          lines[i].text,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: isActive ? 15.5 : 13,
            fontWeight: isActive ? FontWeight.w900 : FontWeight.w700,
            color: isActive
                ? LiquidColors.lime
                : (isPast ? const Color(0x44FFFFFF) : const Color(0x99FFFFFF)),
          ),
        ),
      );
    });
  }

  Widget _buildFloatingPlaylistCard() {
    final count = widget.engine.queue.length + (widget.engine.nowPlaying != null ? 1 : 0);
    final preview = _lastAddedTrack ??
        (widget.engine.queue.isNotEmpty ? widget.engine.queue.last : widget.engine.nowPlaying);
    final isIdle = widget.engine.nowPlaying == null;

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: GestureDetector(
          onTap: () {
            HapticFeedback.selectionClick();
            setState(() => _navIndex = 2);
          },
          child: LiquidGlassBox(
            borderRadius: 22,
            blur: 11,
            useSharedGroup: false,
            border: Border.all(color: LiquidColors.lime.withValues(alpha: 0.72), width: 1.2),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: Row(
              children: [
                if (preview != null)
                  ClipRRect(
                    borderRadius: BorderRadius.circular(11),
                    child: Image.network(
                      preview.thumbnailUrl,
                      width: 44,
                      height: 44,
                      cacheWidth: 120,
                      cacheHeight: 120,
                      filterQuality: FilterQuality.low,
                      fit: BoxFit.cover,
                      errorBuilder: (_, __, ___) => Container(
                        width: 44,
                        height: 44,
                        color: LiquidColors.bgElevated,
                        child: const Icon(Icons.queue_music_rounded, color: LiquidColors.lime, size: 22),
                      ),
                    ),
                  ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        'Playlist ($count lagu) · Ketuk untuk kelola',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800, color: LiquidColors.lime),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        preview != null ? LyricsService.cleanYoutubeTitle(preview.title) : 'Siap diputar',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800, color: Colors.white),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                GestureDetector(
                  onTap: isIdle
                      ? _startPlaylistAndOpenPlayer
                      : () => setState(() => _navIndex = 2),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
                    decoration: BoxDecoration(
                      color: LiquidColors.lime,
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          isIdle ? Icons.play_arrow_rounded : Icons.queue_music_rounded,
                          size: 17,
                          color: LiquidColors.inkDark,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          isIdle ? 'Putar' : 'Lihat',
                          style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w900, color: LiquidColors.inkDark),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // ===========================================================================
  // LANDSCAPE SHELL (Left Liquid Glass Rail + Full Cinema or Split Monitor)
  // ===========================================================================
  Widget _buildLandscapeLayout(BoxConstraints box) {
    final compactH = box.maxHeight < 460;

    return Padding(
      padding: EdgeInsets.fromLTRB(12, compactH ? 8 : 14, 14, compactH ? 8 : 14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Center(
            child: SingleChildScrollView(
              child: FloatingGlassDock(
                currentIndex: _navIndex,
                queueCount: widget.engine.queue.length,
                remainingSongs: widget.engine.remainingSongs,
                vertical: true,
                onSelect: (idx) => setState(() => _navIndex = idx),
              ),
            ),
          ),
          const SizedBox(width: 14),

          if (_navIndex == 1)
            Expanded(child: _buildLandscapeCinemaPlayer(compactH: compactH))
          else ...[
            Expanded(
              flex: 44,
              child: Column(
                children: [
                  if (widget.engine.nowPlaying != null)
                    // ONE unified Liquid Glass card containing the floating rounded exact-aspect-ratio
                    // mini video preview neatly inset at the top + Live Synced Lyrics directly underneath!
                    Expanded(
                      child: LiquidGlassBox(
                        borderRadius: 24,
                        padding: EdgeInsets.all(compactH ? 10 : 14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Center(
                              child: GestureDetector(
                                onTap: () => setState(() => _navIndex = 1),
                                child: ConstrainedBox(
                                  constraints: BoxConstraints(
                                    maxHeight: compactH ? 124 : 196,
                                  ),
                                  child: AspectRatio(
                                    aspectRatio: (_player != null &&
                                            _player!.value.isInitialized &&
                                            _player!.value.aspectRatio > 0)
                                        ? _player!.value.aspectRatio
                                        : (16 / 9),
                                    child: Container(
                                      decoration: BoxDecoration(
                                        borderRadius: BorderRadius.circular(16),
                                        border: Border.all(color: LiquidColors.glassBorder, width: 1.0),
                                        boxShadow: const [
                                          BoxShadow(
                                            color: Color(0x5A000000),
                                            blurRadius: 18,
                                            offset: Offset(0, 6),
                                          ),
                                        ],
                                      ),
                                      child: ClipRRect(
                                        borderRadius: BorderRadius.circular(15),
                                        child: Stack(
                                          fit: StackFit.expand,
                                          children: [
                                            _buildVideoInner(widget.engine.nowPlaying, compact: true),
                                            Positioned(
                                              top: 8,
                                              right: 8,
                                              child: Container(
                                                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                                decoration: BoxDecoration(
                                                  color: const Color(0x99070905),
                                                  borderRadius: BorderRadius.circular(999),
                                                  border: Border.all(color: LiquidColors.glassBorderSoft),
                                                ),
                                                child: const Row(
                                                  mainAxisSize: MainAxisSize.min,
                                                  children: [
                                                    Icon(Icons.open_in_full_rounded, size: 11, color: LiquidColors.lime),
                                                    SizedBox(width: 4),
                                                    Text('Layar Penuh', style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700)),
                                                  ],
                                                ),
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
                            SizedBox(height: compactH ? 8 : 12),
                            Expanded(child: _buildLiveLyricsPanel()),
                          ],
                        ),
                      ),
                    )
                  else if (widget.engine.queue.isNotEmpty)
                    Expanded(
                      child: LiquidGlassBox(
                        borderRadius: 24,
                        padding: EdgeInsets.all(compactH ? 12 : 16),
                        child: _buildLandscapeIdlePlaylistCard(compactH: compactH),
                      ),
                    )
                  else
                    Expanded(
                      child: LiquidGlassBox(
                        borderRadius: 24,
                        padding: EdgeInsets.zero,
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(23),
                          child: _buildVideoInner(null, compact: compactH),
                        ),
                      ),
                    ),
                  SizedBox(height: compactH ? 8 : 10),
                  LiquidPlayerBar(
                    track: widget.engine.nowPlaying,
                    isPlaying: _isMediaPlaying,
                    progress: _progressRatio,
                    progressListenable: _progressNotifier,
                    positionListenable: _positionNotifier,
                    durationListenable: _durationNotifier,
                    onTogglePlay: _togglePlay,
                    onSkip: _skipSong,
                    onRestart: _restartSong,
                    onOpenQrLyrics: () => setState(() => _navIndex = 3),
                    onOpenQueue: () => setState(() => _navIndex = 2),
                    onToggleVideoFullscreen: () {
                      if (_hasActiveMedia) {
                        setState(() => _fullscreen = true);
                      } else {
                        setState(() => _navIndex = 1);
                      }
                    },
                  ),
                ],
              ),
            ),
            const SizedBox(width: 14),

            Expanded(
              flex: 55,
              child: Stack(
                children: [
                  Positioned.fill(
                    child: LiquidGlassBox(
                      borderRadius: 26,
                      blur: 24,
                      padding: EdgeInsets.zero,
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(25),
                        child: switch (_navIndex) {
                          0 => _buildDiscoverPage(
                              bottomPad: _hasFloatingPlaylistCard ? 90 : 16,
                              compact: compactH,
                              inPanel: true,
                            ),
                          2 => _buildPlaylistPage(bottomPad: 16, inPanel: true),
                          3 => _buildVirtualLyricsPage(bottomPad: 16, inPanel: true),
                          _ => _buildQuotaAndOwnerPage(bottomPad: 16, inPanel: true),
                        },
                      ),
                    ),
                  ),
                  if (_hasFloatingPlaylistCard)
                    Positioned(
                      left: 12,
                      right: 12,
                      bottom: 10,
                      child: _buildFloatingPlaylistCard(),
                    ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildLandscapeIdlePlaylistCard({required bool compactH}) {
    final queue = widget.engine.queue;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Playlist Terkunci (${queue.length} Lagu)',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: compactH ? 14.5 : 16.5, fontWeight: FontWeight.w900, color: LiquidColors.lime),
                  ),
                  const SizedBox(height: 2),
                  const Text(
                    'Urutan lagu yang sudah dipilih — siap diputar',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11.5, color: LiquidColors.muted),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            FilledButton.icon(
              onPressed: _startPlaylistAndOpenPlayer,
              style: FilledButton.styleFrom(
                backgroundColor: LiquidColors.lime,
                foregroundColor: LiquidColors.inkDark,
                padding: EdgeInsets.symmetric(horizontal: compactH ? 12 : 16, vertical: compactH ? 8 : 11),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(999)),
              ),
              icon: const Icon(Icons.play_arrow_rounded, size: 19),
              label: const Text('Putar', style: TextStyle(fontWeight: FontWeight.w900)),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Expanded(
          child: ListView.builder(
            itemCount: queue.length,
            itemBuilder: (context, i) => _buildQueueItemTile(i, queue[i], dense: true),
          ),
        ),
      ],
    );
  }

  Widget _buildLandscapeCinemaPlayer({required bool compactH}) {
    final track = widget.engine.nowPlaying;
    final queue = widget.engine.queue;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Left Column (~54%): Full-height Ambient Cinema Card (Centered 16:9 Video + Direct Floating Next-Up Cards) + Tucked Player Bar
        Expanded(
          flex: 54,
          child: Column(
            children: [
              Expanded(
                child: Container(
                  decoration: BoxDecoration(
                    color: const Color(0xFF070905),
                    borderRadius: BorderRadius.circular(24),
                    border: Border.all(color: LiquidColors.glassBorder, width: 1.0),
                    boxShadow: const [
                      BoxShadow(color: Color(0x55000000), blurRadius: 20, offset: Offset(0, 8)),
                    ],
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(23),
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        if (track != null && track.thumbnailUrl.isNotEmpty)
                          RepaintBoundary(
                            child: Opacity(
                              opacity: 0.32,
                              child: Image.network(
                                track.thumbnailUrl,
                                cacheWidth: 36,
                                cacheHeight: 36,
                                filterQuality: FilterQuality.low,
                                fit: BoxFit.cover,
                                errorBuilder: (_, __, ___) => const SizedBox.shrink(),
                              ),
                            ),
                          ),
                        const DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: [Color(0x55070905), Color(0x99070905)],
                            ),
                          ),
                        ),
                        Padding(
                          padding: EdgeInsets.all(compactH ? 12 : 16),
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Flexible(
                                flex: 3,
                                child: Center(
                                  child: AspectRatio(
                                    aspectRatio: 16 / 9,
                                    child: Container(
                                      decoration: BoxDecoration(
                                        color: Colors.black,
                                        borderRadius: BorderRadius.circular(18),
                                        border: Border.all(color: LiquidColors.glassBorderSoft),
                                        boxShadow: const [
                                          BoxShadow(color: Color(0x88000000), blurRadius: 24, offset: Offset(0, 10)),
                                        ],
                                      ),
                                      child: ClipRRect(
                                        borderRadius: BorderRadius.circular(17),
                                        child: _buildVideoInner(track, compact: compactH),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                              if (track != null && queue.isNotEmpty) ...[
                                SizedBox(height: compactH ? 8 : 12),
                                Padding(
                                  padding: const EdgeInsets.symmetric(horizontal: 2),
                                  child: Row(
                                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                    children: [
                                      const Text(
                                        'Berikutnya',
                                        style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800, color: LiquidColors.lime),
                                      ),
                                      Text(
                                        '${queue.length} lagu',
                                        style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: LiquidColors.muted),
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(height: 6),
                                Flexible(
                                  flex: 2,
                                  child: ListView.builder(
                                    shrinkWrap: true,
                                    itemCount: queue.length,
                                    itemBuilder: (context, i) => _buildQueueItemTile(i, queue[i], dense: true),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              SizedBox(height: compactH ? 8 : 10),
              LiquidPlayerBar(
                track: track,
                isPlaying: _isMediaPlaying,
                progress: _progressRatio,
                progressListenable: _progressNotifier,
                positionListenable: _positionNotifier,
                durationListenable: _durationNotifier,
                onTogglePlay: _togglePlay,
                onSkip: _skipSong,
                onRestart: _restartSong,
                onOpenQrLyrics: () => setState(() => _navIndex = 3),
                onOpenQueue: () => setState(() => _navIndex = 2),
                onToggleVideoFullscreen: () {
                  if (_hasActiveMedia) {
                    setState(() => _fullscreen = true);
                  }
                },
              ),
            ],
          ),
        ),
        const SizedBox(width: 14),
        // Right Column (~46%): Roomier & Full-Height Live Lyrics Card
        Expanded(
          flex: 46,
          child: LiquidGlassBox(
            borderRadius: 26,
            padding: EdgeInsets.all(compactH ? 12 : 18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Lirik Live',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w900),
                ),
                const SizedBox(height: 8),
                Expanded(child: _buildLiveLyricsPanel()),
              ],
            ),
          ),
        ),
      ],
    );
  }

  // ===========================================================================
  // TAB 0 — BERANDA (Katalog, Search, Karaoke|Vokal Segmented Switch, Add to Playlist)
  // ===========================================================================
  Widget _buildDiscoverPage({required double bottomPad, bool compact = false, bool inPanel = false}) {
    final hPad = inPanel ? 16.0 : 20.0;
    return CustomScrollView(
      slivers: [
        SliverPadding(
          padding: EdgeInsets.fromLTRB(hPad, inPanel ? 14 : 12, hPad, 0),
          sliver: SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Container(
                      width: compact ? 36 : 44,
                      height: compact ? 36 : 44,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: LiquidColors.lime,
                        boxShadow: [
                          BoxShadow(color: LiquidColors.lime.withValues(alpha: 0.28), blurRadius: 14),
                        ],
                      ),
                      child: Icon(Icons.mic_rounded, color: LiquidColors.inkDark, size: compact ? 18 : 22),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            widget.engine.cafeName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: compact ? 20 : 25,
                              fontWeight: FontWeight.w900,
                              letterSpacing: -0.7,
                            ),
                          ),
                          Text(
                            widget.engine.remainingSongs > 0
                                ? 'Kuota aktif ${widget.engine.remainingSongs} lagu · tambah ke Playlist'
                                : '${formatRupiah(widget.engine.songPrice)} / lagu · bayar QRIS langsung aktif',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 12.5, color: LiquidColors.muted),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                SizedBox(height: compact ? 10 : 14),
                // Inline Compact Search Bar + Karaoke | Vokal Segmented Switch on ONE clean spacious row!
                Row(
                  children: [
                    Expanded(child: _buildSearchInputRow(compact: true)),
                    const SizedBox(width: 8),
                    LiquidSegmentedSwitch<bool>(
                      value: _karaokeOnly,
                      compact: true,
                      options: const [
                        (true, 'Karaoke', null),
                        (false, 'Vokal', null),
                      ],
                      onChanged: (v) {
                        setState(() => _karaokeOnly = v);
                        if (_searchCtrl.text.trim().isNotEmpty) {
                          _runSearch();
                        } else {
                          _loadGenre(_selectedGenre);
                        }
                      },
                    ),
                  ],
                ),
                SizedBox(height: compact ? 10 : 12),
                _buildGenreChips(compact: compact),
                if (!inPanel) ...[
                  const SizedBox(height: 20),
                  const Text(
                    'Pilihan Malam Ini',
                    style: TextStyle(fontSize: 19, fontWeight: FontWeight.w800, letterSpacing: -0.4),
                  ),
                  const SizedBox(height: 10),
                  _buildHeroFeatureCard(),
                ],
                SizedBox(height: compact ? 12 : 20),
                const Text(
                  'Lagu Populer Kafe',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 19, fontWeight: FontWeight.w800, letterSpacing: -0.4),
                ),
                const SizedBox(height: 10),
              ],
            ),
          ),
        ),
        if (_searching)
          const SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.symmetric(vertical: 36),
              child: Center(child: CircularProgressIndicator(color: LiquidColors.lime, strokeWidth: 2.5)),
            ),
          )
        else if (_searchError != null)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 28, horizontal: 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(_searchError!, textAlign: TextAlign.center, style: const TextStyle(color: LiquidColors.danger)),
                  const SizedBox(height: 10),
                  OutlinedButton.icon(
                    onPressed: _runSearch,
                    style: OutlinedButton.styleFrom(foregroundColor: LiquidColors.lime, side: const BorderSide(color: LiquidColors.lime)),
                    icon: const Icon(Icons.refresh_rounded, size: 18),
                    label: const Text('Coba Lagi'),
                  ),
                ],
              ),
            ),
          )
        else if (_tracks.isEmpty)
          const SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.symmetric(vertical: 28),
              child: Center(child: Text('Belum ada hasil lagu.', style: TextStyle(color: LiquidColors.muted))),
            ),
          )
        else
          SliverPadding(
            padding: EdgeInsets.fromLTRB(hPad, 0, hPad, bottomPad),
            sliver: SliverList.builder(
              itemCount: _tracks.length,
              itemBuilder: (context, index) => RepaintBoundary(
                child: _buildSongItemRow(_tracks[index]),
              ),
            ),
          ),
        if (_searching || _searchError != null || _tracks.isEmpty)
          SliverToBoxAdapter(child: SizedBox(height: bottomPad)),
      ],
    );
  }

  Widget _buildHeroFeatureCard() {
    final previewArt = _tracks.isNotEmpty ? _tracks.first.thumbnailUrl : null;
    final hasCredits = widget.engine.remainingSongs > 0;
    final bundles = widget.engine.activePackages;
    final featured = bundles.isNotEmpty ? bundles.first : null;

    return GestureDetector(
      onTap: () => setState(() => _navIndex = hasCredits ? 2 : 4),
      child: Container(
        height: 156,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(26),
          color: LiquidColors.lime,
          boxShadow: [
            BoxShadow(
              color: LiquidColors.lime.withValues(alpha: 0.16),
              blurRadius: 24,
              offset: const Offset(0, 10),
            ),
          ],
        ),
        clipBehavior: Clip.antiAlias,
        child: Stack(
          children: [
            if (previewArt != null)
              Positioned(
                right: 16,
                top: 20,
                bottom: 20,
                width: 108,
                child: Container(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(color: const Color(0x99FFFFFF), width: 1.4),
                    boxShadow: const [
                      BoxShadow(color: Color(0x44070905), blurRadius: 18, offset: Offset(0, 8)),
                    ],
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(16.5),
                    child: Image.network(
                      previewArt,
                      cacheWidth: 240,
                      cacheHeight: 240,
                      filterQuality: FilterQuality.low,
                      fit: BoxFit.cover,
                      errorBuilder: (_, __, ___) => Container(
                        color: LiquidColors.inkDark,
                        child: const Icon(Icons.mic_rounded, color: LiquidColors.lime, size: 34),
                      ),
                    ),
                  ),
                ),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 18, 136, 18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        hasCredits
                            ? 'Kuota Siap Dipakai'
                            : (featured != null ? featured.label : 'Mulai 1 Lagu'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 21,
                          fontWeight: FontWeight.w900,
                          color: LiquidColors.inkDark,
                          letterSpacing: -0.6,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        hasCredits
                            ? 'Sisa ${widget.engine.remainingSongs} lagu · pilih lagu ke Playlist'
                            : (featured != null
                                ? '${featured.songs} lagu cuma ${formatRupiah(featured.price)} · atau satuan'
                                : 'Cuma ${formatRupiah(widget.engine.songPrice)} / lagu · scan QRIS'),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: Color(0xCC070905),
                          height: 1.35,
                        ),
                      ),
                    ],
                  ),
                  Row(
                    children: [
                      Flexible(
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 9),
                          decoration: BoxDecoration(
                            color: LiquidColors.inkDark,
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                hasCredits ? Icons.queue_music_rounded : Icons.qr_code_2_rounded,
                                color: LiquidColors.lime,
                                size: 17,
                              ),
                              const SizedBox(width: 6),
                              Flexible(
                                child: Text(
                                  hasCredits ? 'Buka Playlist' : 'Isi Kuota',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    color: LiquidColors.lime,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ===========================================================================
  // TAB 1 — PEMUTAR PORTRAIT (1 Unified Card: Mini Video 16:9 + Live Lirik + Player Bar)
  // ===========================================================================
  Widget _buildPlayerPage({required double bottomPad}) {
    final track = widget.engine.nowPlaying;
    final cleanTitle = track != null ? LyricsService.cleanYoutubeTitle(track.title) : 'Pemutar Karaoke';

    return Padding(
      padding: EdgeInsets.fromLTRB(16, 10, 16, bottomPad),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      cleanTitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w900, letterSpacing: -0.3),
                    ),
                    if (track != null)
                      Text(
                        track.requestedBy != null ? '${track.channel} · ${track.requestedBy}' : track.channel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 11.5, color: LiquidColors.muted),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              if (track != null)
                GlassCircleButton(
                  icon: Icons.fullscreen_rounded,
                  size: 38,
                  onTap: () {
                    if (_hasActiveMedia) {
                      setState(() => _fullscreen = true);
                    }
                  },
                  tooltip: 'Layar Penuh',
                ),
            ],
          ),
          const SizedBox(height: 10),
          Expanded(
            child: LiquidGlassBox(
              borderRadius: 24,
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (track != null) ...[
                    Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxHeight: 196),
                        child: AspectRatio(
                          aspectRatio: 16 / 9,
                          child: Container(
                            decoration: BoxDecoration(
                              color: const Color(0xFF070905),
                              borderRadius: BorderRadius.circular(16),
                              border: Border.all(color: LiquidColors.glassBorderSoft),
                            ),
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(15),
                              child: Stack(
                                fit: StackFit.expand,
                                children: [
                                  _buildVideoInner(track, compact: true),
                                  Positioned(
                                    top: 8,
                                    right: 8,
                                    child: GestureDetector(
                                      onTap: () {
                                        if (_hasActiveMedia) {
                                          setState(() => _fullscreen = true);
                                        }
                                      },
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                        decoration: BoxDecoration(
                                          color: const Color(0x99070905),
                                          borderRadius: BorderRadius.circular(999),
                                          border: Border.all(color: LiquidColors.glassBorderSoft),
                                        ),
                                        child: const Icon(Icons.open_in_full_rounded, size: 13, color: LiquidColors.lime),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                    Expanded(child: _buildLiveLyricsPanel()),
                  ] else
                    Expanded(child: _buildVideoInner(null)),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          LiquidPlayerBar(
            track: track,
            isPlaying: _isMediaPlaying,
            progress: _progressRatio,
            progressListenable: _progressNotifier,
            positionListenable: _positionNotifier,
            durationListenable: _durationNotifier,
            onTogglePlay: _togglePlay,
            onSkip: _skipSong,
            onRestart: _restartSong,
            onOpenQrLyrics: () => setState(() => _navIndex = 3),
            onOpenQueue: () => setState(() => _navIndex = 2),
            onToggleVideoFullscreen: () {
              if (_hasActiveMedia) {
                setState(() => _fullscreen = true);
              }
            },
          ),
        ],
      ),
    );
  }

  // ===========================================================================
  // TAB 2 — PLAYLIST (Mulai Putar, Sedang Diputar, Prioritas #1, Hapus)
  // ===========================================================================
  Widget _buildPlaylistPage({required double bottomPad, bool inPanel = false}) {
    final hPad = inPanel ? 16.0 : 20.0;
    final now = widget.engine.nowPlaying;

    return ListView(
      padding: EdgeInsets.fromLTRB(hPad, 14, hPad, bottomPad),
      children: [
        Row(
          children: [
            const Expanded(
              child: Text(
                'Playlist',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 24, fontWeight: FontWeight.w900, letterSpacing: -0.6),
              ),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              decoration: BoxDecoration(
                color: LiquidColors.limeSoft,
                borderRadius: BorderRadius.circular(999),
                border: Border.all(color: LiquidColors.lime),
              ),
              child: Text(
                'Slot tersisa: ${widget.engine.availableToQueue}',
                style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: LiquidColors.lime),
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),

        // Prominent Play Playlist button when tracks are queued & waiting to play!
        if (now == null && widget.engine.queue.isNotEmpty) ...[
          FilledButton.icon(
            onPressed: _startPlaylistAndOpenPlayer,
            style: FilledButton.styleFrom(
              backgroundColor: LiquidColors.lime,
              foregroundColor: LiquidColors.inkDark,
              padding: const EdgeInsets.symmetric(vertical: 16),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
            ),
            icon: const Icon(Icons.play_arrow_rounded, size: 24),
            label: Text(
              'Mulai Putar Playlist (${widget.engine.queue.length} Lagu)',
              style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w900),
            ),
          ),
          const SizedBox(height: 18),
        ],

        if (now != null) ...[
          const Text('SEDANG DIPUTAR', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, letterSpacing: 1.0, color: LiquidColors.lime)),
          const SizedBox(height: 8),
          LiquidGlassBox(
            borderRadius: 20,
            padding: const EdgeInsets.all(12),
            border: Border.all(color: LiquidColors.lime),
            child: Row(
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: Image.network(
                    now.thumbnailUrl,
                    width: 56,
                    height: 56,
                    cacheWidth: 140,
                    cacheHeight: 140,
                    filterQuality: FilterQuality.low,
                    fit: BoxFit.cover,
                    errorBuilder: (_, __, ___) => Container(
                      width: 56,
                      height: 56,
                      color: LiquidColors.bgElevated,
                      child: const Icon(Icons.music_note_rounded, color: LiquidColors.lime),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        LyricsService.cleanYoutubeTitle(now.title),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800, color: Colors.white),
                      ),
                      const SizedBox(height: 3),
                      Text(now.channel, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12, color: LiquidColors.muted)),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                GlassCircleButton(icon: Icons.skip_next_rounded, size: 38, highlighted: true, onTap: _skipSong, tooltip: 'Lewati Lagu'),
              ],
            ),
          ),
          const SizedBox(height: 20),
        ],

        Text(
          'DAFTAR PUTAR (${widget.engine.queue.length})',
          style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w800, letterSpacing: 1.0, color: LiquidColors.muted),
        ),
        const SizedBox(height: 10),

        if (widget.engine.queue.isEmpty)
          LiquidGlassBox(
            borderRadius: 22,
            padding: const EdgeInsets.all(24),
            child: Column(
              children: [
                const Icon(Icons.queue_music_rounded, color: LiquidColors.lime, size: 38),
                const SizedBox(height: 10),
                const Text('Playlist Masih Kosong', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
                const SizedBox(height: 4),
                const Text(
                  'Ketuk lagu favorit di Beranda untuk menambahkan ke Playlist, lalu tekan Putar.',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 12.5, color: LiquidColors.muted, height: 1.45),
                ),
                const SizedBox(height: 14),
                FilledButton(
                  onPressed: () => setState(() => _navIndex = 0),
                  style: FilledButton.styleFrom(
                    backgroundColor: LiquidColors.lime,
                    foregroundColor: LiquidColors.inkDark,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(999)),
                  ),
                  child: const Text('Pilih Lagu di Beranda', style: TextStyle(fontWeight: FontWeight.w900)),
                ),
              ],
            ),
          )
        else
          ...List.generate(
            widget.engine.queue.length,
            (i) => _buildQueueItemTile(i, widget.engine.queue[i]),
          ),
      ],
    );
  }

  // ===========================================================================
  // TAB 3 — LIRIK VIRTUAL (QR HP Pengunjung + Cast TV + 1:1 TV WiFi Stage)
  // ===========================================================================
  Widget _buildVirtualLyricsPage({required double bottomPad, bool inPanel = false}) {
    final hPad = inPanel ? 16.0 : 20.0;
    final now = widget.engine.nowPlaying;

    return ListView(
      padding: EdgeInsets.fromLTRB(hPad, 14, hPad, bottomPad),
      children: [
        const Text(
          'Lirik Virtual',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: 24, fontWeight: FontWeight.w900, letterSpacing: -0.6),
        ),
        const SizedBox(height: 6),
        const Text(
          'Scan QR lewat kamera HP (4G/5G maupun WiFi kafe) untuk menampilkan lirik live di layar HP masing-masing.',
          style: TextStyle(fontSize: 12.5, color: LiquidColors.muted, height: 1.45),
        ),
        const SizedBox(height: 16),

        LiquidGlassBox(
          borderRadius: 26,
          padding: const EdgeInsets.all(20),
          child: Column(
            children: [
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(22),
                  boxShadow: [BoxShadow(color: LiquidColors.lime.withValues(alpha: 0.22), blurRadius: 28)],
                ),
                child: QrImageView(
                  data: _lyricsPublicUrl,
                  size: inPanel ? 176 : 210,
                  backgroundColor: Colors.white,
                ),
              ),
              const SizedBox(height: 14),
              Text(
                now != null
                    ? 'Sedang diputar: ${LyricsService.cleanYoutubeTitle(now.title)}'
                    : 'Menunggu lagu diputar di tablet karaoke',
                textAlign: TextAlign.center,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w800, color: LiquidColors.lime),
              ),
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(
                  color: const Color(0x70070905),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: LiquidColors.glassBorderSoft),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        _lyricsPublicUrl,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 11.5, color: LiquidColors.muted),
                      ),
                    ),
                    const SizedBox(width: 8),
                    GestureDetector(
                      onTap: () {
                        Clipboard.setData(ClipboardData(text: _lyricsPublicUrl));
                        HapticFeedback.selectionClick();
                        _showToast('Link Lirik Virtual disalin');
                      },
                      child: const Icon(Icons.copy_rounded, size: 18, color: LiquidColors.lime),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),

        LiquidGlassBox(
          borderRadius: 22,
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Layar TV & Proyektor', style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w800)),
              const SizedBox(height: 4),
              const Text(
                'Sambungkan ke Smart TV via Wireless Cast atau aktifkan TV WiFi (tampilan 1:1 Cinema Stage).',
                style: TextStyle(fontSize: 12, color: LiquidColors.muted, height: 1.4),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _openCastTv,
                      style: OutlinedButton.styleFrom(
                        foregroundColor: LiquidColors.ink,
                        side: const BorderSide(color: LiquidColors.glassBorder),
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                      ),
                      icon: const Icon(Icons.cast_rounded, size: 17, color: LiquidColors.lime),
                      label: const Text('Cast TV', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontWeight: FontWeight.w700, fontSize: 12.5)),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: _toggleLanMirror,
                      style: FilledButton.styleFrom(
                        backgroundColor: _mirrorActive ? LiquidColors.lime : const Color(0x22FFFFFF),
                        foregroundColor: _mirrorActive ? LiquidColors.inkDark : LiquidColors.ink,
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                      ),
                      icon: Icon(_mirrorActive ? Icons.tv_rounded : Icons.tv_off_rounded, size: 17),
                      label: Text(
                        _mirrorActive ? 'TV Aktif' : 'TV WiFi',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 12.5),
                      ),
                    ),
                  ),
                ],
              ),
              if (_mirrorActive && _mirrorUrl.isNotEmpty) ...[
                const SizedBox(height: 10),
                Text(
                  'Buka di browser Smart TV: $_mirrorUrl',
                  style: const TextStyle(fontSize: 12, color: LiquidColors.lime, fontWeight: FontWeight.w700),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  // ===========================================================================
  // TAB 4 — KUOTA & PENGATURAN (Stepper 1..50 + Paket Diskon + Panel Owner)
  // ===========================================================================
  Widget _buildQuotaAndOwnerPage({required double bottomPad, bool inPanel = false}) {
    final hPad = inPanel ? 16.0 : 20.0;
    final bundles = widget.engine.activePackages;
    final hasSelection = _selectedBundle != null || _unitSelected;
    final effectiveQty = _selectedBundle?.songs ?? (_unitSelected ? _unitQty : 0);
    final effectiveTotal = _selectedBundle?.price ?? (_unitSelected ? _unitQty * widget.engine.songPrice : 0);

    return ListView(
      padding: EdgeInsets.fromLTRB(hPad, 14, hPad, bottomPad),
      children: [
        const Text(
          'Kuota & Pengaturan',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: 24, fontWeight: FontWeight.w900, letterSpacing: -0.6),
        ),
        const SizedBox(height: 14),

        // Clean Neon Green Quota Wallet Card (zero gradient band)
        Container(
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(26),
            color: LiquidColors.lime,
            boxShadow: [
              BoxShadow(color: LiquidColors.lime.withValues(alpha: 0.16), blurRadius: 24, offset: const Offset(0, 10)),
            ],
          ),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'SISA KUOTA LAGU',
                      style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, letterSpacing: 1.0, color: Color(0xAA070905)),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '${widget.engine.remainingSongs} Lagu',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 30, fontWeight: FontWeight.w900, color: LiquidColors.inkDark, letterSpacing: -1.0),
                    ),
                    Text(
                      'Tarif satuan ${formatRupiah(widget.engine.songPrice)} / lagu',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: Color(0xCC070905)),
                    ),
                  ],
                ),
              ),
              Container(
                width: 54,
                height: 54,
                decoration: const BoxDecoration(shape: BoxShape.circle, color: LiquidColors.inkDark),
                child: const Icon(Icons.mic_external_on_rounded, color: LiquidColors.lime, size: 26),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),

        // Beli Kuota: "Pilih" first -> reveals stepper; Paket Hemat uses distinct song-count badge!
        LiquidGlassBox(
          borderRadius: 24,
          padding: const EdgeInsets.all(18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text('Beli Kuota Lagu', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
              const SizedBox(height: 12),

              // Satuan Bebas — shows "Pilih" button first; reveals stepper once tapped
              AnimatedContainer(
                duration: const Duration(milliseconds: 180),
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(18),
                  color: _unitSelected ? LiquidColors.limeSoft : const Color(0x40070905),
                  border: Border.all(
                    color: _unitSelected ? LiquidColors.lime : LiquidColors.glassBorderSoft,
                  ),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text('Satuan Bebas', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800)),
                          const SizedBox(height: 2),
                          Text(
                            '${formatRupiah(widget.engine.songPrice)} / lagu',
                            style: const TextStyle(fontSize: 12, color: LiquidColors.muted),
                          ),
                        ],
                      ),
                    ),
                    if (_unitSelected) ...[
                      GlassCircleButton(
                        icon: Icons.remove_rounded,
                        size: 34,
                        onTap: () {
                          HapticFeedback.selectionClick();
                          setState(() {
                            if (_unitQty <= 1) {
                              _unitSelected = false;
                            } else {
                              _unitQty -= 1;
                            }
                          });
                        },
                      ),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        child: Text(
                          '$_unitQty',
                          style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w900, color: LiquidColors.lime),
                        ),
                      ),
                      GlassCircleButton(
                        icon: Icons.add_rounded,
                        size: 34,
                        highlighted: true,
                        onTap: () {
                          HapticFeedback.selectionClick();
                          setState(() => _unitQty = (_unitQty + 1).clamp(1, 50));
                        },
                      ),
                    ] else
                      FilledButton(
                        onPressed: () {
                          HapticFeedback.selectionClick();
                          setState(() {
                            _selectedBundle = null;
                            _unitSelected = true;
                            _unitQty = 1;
                          });
                        },
                        style: FilledButton.styleFrom(
                          backgroundColor: LiquidColors.lime,
                          foregroundColor: LiquidColors.inkDark,
                          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                          minimumSize: Size.zero,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(999)),
                        ),
                        child: const Text('Pilih', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w900)),
                      ),
                  ],
                ),
              ),

              if (bundles.isNotEmpty) ...[
                const SizedBox(height: 14),
                const Text('Paket Hemat Diskon', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: LiquidColors.muted)),
                const SizedBox(height: 8),
                Column(
                  children: bundles.map((pkg) {
                    final sel = _selectedBundle?.id == pkg.id;
                    final normal = pkg.songs * widget.engine.songPrice;
                    final save = pkg.savingsAgainst(widget.engine.songPrice);
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 9),
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 180),
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(18),
                          color: sel ? LiquidColors.limeSoft : const Color(0x16FFFFFF),
                          border: Border.all(color: sel ? LiquidColors.lime : LiquidColors.glassBorderSoft),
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
                                    style: const TextStyle(
                                      fontSize: 14.5,
                                      fontWeight: FontWeight.w900,
                                      color: Colors.white,
                                    ),
                                  ),
                                  const SizedBox(height: 5),
                                  Wrap(
                                    spacing: 6,
                                    runSpacing: 4,
                                    crossAxisAlignment: WrapCrossAlignment.center,
                                    children: [
                                      Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2.5),
                                        decoration: BoxDecoration(
                                          color: sel ? LiquidColors.lime : LiquidColors.limeSoft,
                                          borderRadius: BorderRadius.circular(999),
                                        ),
                                        child: Text(
                                          '${pkg.songs} Lagu',
                                          style: TextStyle(
                                            fontSize: 11,
                                            fontWeight: FontWeight.w900,
                                            color: sel ? LiquidColors.inkDark : LiquidColors.lime,
                                          ),
                                        ),
                                      ),
                                      if (save > 0)
                                        Text(
                                          'Hemat ${pkg.discountPercentAgainst(widget.engine.songPrice)}%',
                                          style: const TextStyle(
                                            fontSize: 11.5,
                                            fontWeight: FontWeight.w700,
                                            color: LiquidColors.muted,
                                          ),
                                        ),
                                    ],
                                  ),
                                  const SizedBox(height: 6),
                                  Wrap(
                                    spacing: 7,
                                    runSpacing: 2,
                                    crossAxisAlignment: WrapCrossAlignment.center,
                                    children: [
                                      Text(
                                        formatRupiah(pkg.price),
                                        style: const TextStyle(
                                          fontSize: 15,
                                          fontWeight: FontWeight.w900,
                                          color: LiquidColors.lime,
                                        ),
                                      ),
                                      if (save > 0)
                                        Text(
                                          formatRupiah(normal),
                                          style: const TextStyle(
                                            fontSize: 11.5,
                                            decoration: TextDecoration.lineThrough,
                                            color: LiquidColors.muted,
                                          ),
                                        ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 10),
                            if (sel)
                              GestureDetector(
                                onTap: () {
                                  HapticFeedback.selectionClick();
                                  setState(() => _selectedBundle = null);
                                },
                                child: Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 7),
                                  decoration: BoxDecoration(
                                    color: LiquidColors.lime,
                                    borderRadius: BorderRadius.circular(999),
                                  ),
                                  child: const Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(Icons.check_rounded, size: 15, color: LiquidColors.inkDark),
                                      SizedBox(width: 4),
                                      Text('Dipilih', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w900, color: LiquidColors.inkDark)),
                                    ],
                                  ),
                                ),
                              )
                            else
                              OutlinedButton(
                                onPressed: () {
                                  HapticFeedback.selectionClick();
                                  setState(() {
                                    _unitSelected = false;
                                    _selectedBundle = pkg;
                                  });
                                },
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: LiquidColors.ink,
                                  side: const BorderSide(color: LiquidColors.glassBorder),
                                  padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 7),
                                  minimumSize: Size.zero,
                                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(999)),
                                ),
                                child: const Text('Pilih', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800)),
                              ),
                          ],
                        ),
                      ),
                    );
                  }).toList(),
                ),
              ],

              if (hasSelection) ...[
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Total ($effectiveQty Lagu)',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 13.5, color: LiquidColors.muted),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      formatRupiah(effectiveTotal),
                      style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w900, color: LiquidColors.lime),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                Row(
                  children: [
                    Expanded(
                      child: FilledButton.icon(
                        onPressed: () => _openPayment(songs: effectiveQty, package: _selectedBundle, tab: 0),
                        style: FilledButton.styleFrom(
                          backgroundColor: LiquidColors.lime,
                          foregroundColor: LiquidColors.inkDark,
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 14),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                        ),
                        icon: const Icon(Icons.qr_code_scanner_rounded, size: 18),
                        label: const Text('QRIS', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontWeight: FontWeight.w900)),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: () => _openPayment(songs: effectiveQty, package: _selectedBundle, tab: 1),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: LiquidColors.ink,
                          side: const BorderSide(color: LiquidColors.glassBorder),
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 14),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                        ),
                        icon: const Icon(Icons.payments_outlined, size: 18, color: LiquidColors.lime),
                        label: const Text('Tunai', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontWeight: FontWeight.w800)),
                      ),
                    ),
                  ],
                ),
              ] else
                const Padding(
                  padding: EdgeInsets.only(top: 6),
                  child: Text(
                    'Tekan "Pilih" pada Satuan Bebas atau Paket Hemat untuk lanjut bayar.',
                    style: TextStyle(fontSize: 12, color: LiquidColors.muted),
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 16),

        LiquidGlassBox(
          borderRadius: 24,
          padding: const EdgeInsets.all(18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(
                      color: LiquidColors.limeSoft,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: LiquidColors.lime),
                    ),
                    child: const Icon(Icons.admin_panel_settings_outlined, color: LiquidColors.lime, size: 22),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text('Panel Owner & Kasir', style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w800)),
                        Text(
                          widget.engine.isQrisConfigured
                              ? 'QRIS aktif · ${widget.engine.todaySongsSold} lagu terjual hari ini'
                              : 'Scan QRIS toko, atur paket diskon & lisensi kafe',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 12, color: LiquidColors.muted),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _openCafeBgm,
                      style: OutlinedButton.styleFrom(
                        foregroundColor: LiquidColors.lime,
                        side: const BorderSide(color: LiquidColors.lime),
                        backgroundColor: _bgm.hasActiveAudio ? LiquidColors.limeSoft : null,
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 13),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                      ),
                      icon: Icon(_bgm.hasActiveAudio ? Icons.graphic_eq_rounded : Icons.music_note_rounded, size: 18),
                      label: Text(
                        _bgm.hasActiveAudio ? 'Musik Kafe (Aktif)' : 'Musik Kafe (PIN)',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontWeight: FontWeight.w800),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _openOwnerPanel,
                      style: OutlinedButton.styleFrom(
                        foregroundColor: LiquidColors.ink,
                        side: const BorderSide(color: LiquidColors.glassBorder),
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 13),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                      ),
                      icon: const Icon(Icons.lock_open_rounded, size: 18),
                      label: const Text('Panel Owner (PIN)', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontWeight: FontWeight.w800)),
                    ),
                  ),
                ],
              ),
              if (widget.engine.remainingSongs > 0) ...[
                const SizedBox(height: 10),
                OutlinedButton.icon(
                  onPressed: _confirmClearQuota,
                  style: OutlinedButton.styleFrom(
                    foregroundColor: LiquidColors.danger,
                    side: BorderSide(color: LiquidColors.danger.withValues(alpha: 0.65)),
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                  ),
                  icon: const Icon(Icons.delete_sweep_rounded, size: 18),
                  label: Text(
                    'Hapus Sisa Kuota (${widget.engine.remainingSongs} Lagu)',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.w800),
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  // ===========================================================================
  // SHARED COMPOSABLES
  // ===========================================================================
  Widget _buildVideoInner(KaraokeTrack? track, {bool compact = false}) {
    if (widget.engine.isLocked) {
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: compact ? 44 : 56,
                height: compact ? 44 : 56,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: LiquidColors.limeSoft,
                  border: Border.all(color: LiquidColors.lime),
                ),
                child: Icon(Icons.lock_rounded, color: LiquidColors.lime, size: compact ? 22 : 28),
              ),
              const SizedBox(height: 10),
              Text('Kuota Lagu Habis', style: TextStyle(fontSize: compact ? 16 : 20, fontWeight: FontWeight.w900)),
              const SizedBox(height: 4),
              Text(
                '${formatRupiah(widget.engine.songPrice)} / lagu · bayar QRIS atau tunai di kasir',
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 12.5, color: LiquidColors.muted),
              ),
              const SizedBox(height: 14),
              FilledButton.icon(
                onPressed: () => setState(() => _navIndex = 4),
                style: FilledButton.styleFrom(
                  backgroundColor: LiquidColors.lime,
                  foregroundColor: LiquidColors.inkDark,
                  padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(999)),
                ),
                icon: const Icon(Icons.qr_code_scanner_rounded, size: 18),
                label: const Text('Isi Kuota Lagu', style: TextStyle(fontWeight: FontWeight.w900)),
              ),
            ],
          ),
        ),
      );
    }

    if (track == null) {
      final hasQueued = widget.engine.queue.isNotEmpty;
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.music_note_rounded, color: LiquidColors.lime, size: 42),
              const SizedBox(height: 10),
              Text(
                hasQueued
                    ? '${widget.engine.queue.length} Lagu Siap di Playlist'
                    : 'Kuota Aktif: ${widget.engine.remainingSongs} Lagu',
                style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w900),
              ),
              const SizedBox(height: 4),
              Text(
                hasQueued
                    ? 'Tekan tombol Putar untuk memulai lagu pertama di Playlist.'
                    : 'Tambahkan lagu dari Beranda ke Playlist untuk mulai bernyanyi.',
                textAlign: TextAlign.center,
                style: const TextStyle(color: LiquidColors.muted, fontSize: 12.5),
              ),
              const SizedBox(height: 14),
              FilledButton.icon(
                onPressed: hasQueued ? _startPlaylistAndOpenPlayer : () => setState(() => _navIndex = 0),
                style: FilledButton.styleFrom(
                  backgroundColor: LiquidColors.lime,
                  foregroundColor: LiquidColors.inkDark,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(999)),
                ),
                icon: Icon(hasQueued ? Icons.play_arrow_rounded : Icons.search_rounded, size: 19),
                label: Text(hasQueued ? 'Mulai Putar Playlist' : 'Pilih Lagu', style: const TextStyle(fontWeight: FontWeight.w900)),
              ),
            ],
          ),
        ),
      );
    }

    if (_loadingVideo) {
      return const Center(child: CircularProgressIndicator(color: LiquidColors.lime));
    }

    if (_videoError != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.error_outline_rounded, color: LiquidColors.danger, size: 36),
              const SizedBox(height: 8),
              Text(_videoError!, textAlign: TextAlign.center, style: const TextStyle(color: LiquidColors.danger, fontSize: 13)),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  FilledButton.icon(
                    onPressed: () {
                      _loadedTrackId = null;
                      _syncPlayerWithNowPlaying();
                    },
                    style: FilledButton.styleFrom(backgroundColor: LiquidColors.lime, foregroundColor: LiquidColors.inkDark),
                    icon: const Icon(Icons.refresh_rounded, size: 17),
                    label: const Text('Coba Ulang', style: TextStyle(fontWeight: FontWeight.w900)),
                  ),
                  OutlinedButton(
                    onPressed: () => _skipSong(chargeCredit: false),
                    style: OutlinedButton.styleFrom(foregroundColor: LiquidColors.lime, side: const BorderSide(color: LiquidColors.lime)),
                    child: const Text('Lewati Lagu'),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    }

    final p = _player;
    if (p == null || !p.value.isInitialized) {
      return const Center(child: CircularProgressIndicator(color: LiquidColors.lime));
    }

    return RepaintBoundary(
      child: Container(
        color: Colors.black,
        alignment: Alignment.center,
        child: AspectRatio(
          aspectRatio: p.value.aspectRatio,
          child: VideoPlayer(p),
        ),
      ),
    );
  }

  Widget _buildGenreChips({bool compact = false}) {
    return SizedBox(
      height: compact ? 34 : 40,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        itemCount: _genres.length,
        separatorBuilder: (_, __) => const SizedBox(width: 8),
        itemBuilder: (_, i) {
          final active = _selectedGenre == i;
          return GestureDetector(
            onTap: () {
              HapticFeedback.selectionClick();
              _loadGenre(i);
            },
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 180),
              padding: EdgeInsets.symmetric(horizontal: compact ? 14 : 18),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(999),
                color: active ? LiquidColors.lime : const Color(0x1AFFFFFF),
                border: Border.all(
                  color: active ? LiquidColors.lime : LiquidColors.glassBorderSoft,
                ),
              ),
              child: Text(
                _genres[i].$1,
                style: TextStyle(
                  fontSize: compact ? 12 : 13.5,
                  fontWeight: FontWeight.w800,
                  color: active ? LiquidColors.inkDark : LiquidColors.ink,
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildSearchInputRow({bool compact = false}) {
    final h = compact ? 40.0 : 44.0;
    return Container(
      height: h,
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: const Color(0x66070905),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(
          color: _searchFocused ? LiquidColors.lime : LiquidColors.glassBorderSoft,
          width: _searchFocused ? 1.35 : 1.0,
        ),
      ),
      child: ValueListenableBuilder<TextEditingValue>(
        valueListenable: _searchCtrl,
        builder: (_, val, __) {
          final hasText = val.text.trim().isNotEmpty;
          return Row(
            children: [
              SizedBox(width: compact && hasText ? 10 : 9),
              if (!(compact && hasText)) ...[
                const Icon(Icons.search_rounded, color: LiquidColors.lime, size: 18),
                const SizedBox(width: 6),
              ],
              Expanded(
                child: TextField(
                  controller: _searchCtrl,
                  focusNode: _searchFocus,
                  onSubmitted: (_) => _runSearch(),
                  style: const TextStyle(color: LiquidColors.ink, fontSize: 13.5),
                  decoration: const InputDecoration.collapsed(
                    hintText: 'Cari lagu atau artis...',
                    hintStyle: TextStyle(color: LiquidColors.muted, fontSize: 13),
                  ),
                ),
              ),
              if (!hasText)
                InkWell(
                  borderRadius: BorderRadius.circular(999),
                  onTap: _runSearch,
                  child: SizedBox(
                    width: h - 6,
                    height: double.infinity,
                    child: const Icon(Icons.arrow_forward_rounded, color: LiquidColors.muted, size: 18),
                  ),
                )
              else
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    InkWell(
                      borderRadius: BorderRadius.circular(999),
                      onTap: () {
                        _searchCtrl.clear();
                        _loadGenre(_selectedGenre);
                      },
                      child: SizedBox(
                        width: compact ? 24 : 28,
                        height: double.infinity,
                        child: const Icon(Icons.close_rounded, color: LiquidColors.muted, size: 15),
                      ),
                    ),
                    GestureDetector(
                      onTap: _runSearch,
                      child: Container(
                        height: double.infinity,
                        alignment: Alignment.center,
                        padding: EdgeInsets.symmetric(horizontal: compact ? 11 : 16),
                        decoration: BoxDecoration(
                          color: LiquidColors.lime,
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: const Text(
                          'Cari',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w900,
                            color: LiquidColors.inkDark,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildQueueItemTile(int i, KaraokeTrack item, {bool dense = false}) {
    final clean = LyricsService.cleanYoutubeTitle(item.title);
    final sub = item.requestedBy != null && item.requestedBy!.isNotEmpty
        ? '${item.requestedBy} · ${item.channel}'
        : item.channel;
    return Padding(
      padding: EdgeInsets.only(bottom: dense ? 7 : 10),
      child: Container(
        padding: EdgeInsets.symmetric(horizontal: dense ? 10 : 12, vertical: dense ? 7 : 10),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(dense ? 14 : 18),
          color: const Color(0x16FFFFFF),
          border: Border.all(color: LiquidColors.glassBorderSoft),
        ),
        child: Row(
          children: [
            Container(
              width: dense ? 24 : 28,
              height: dense ? 24 : 28,
              decoration: BoxDecoration(color: LiquidColors.limeSoft, borderRadius: BorderRadius.circular(dense ? 7 : 9)),
              alignment: Alignment.center,
              child: Text('${i + 1}', style: TextStyle(color: LiquidColors.lime, fontWeight: FontWeight.w900, fontSize: dense ? 11.5 : 12.5)),
            ),
            SizedBox(width: dense ? 9 : 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    clean.isEmpty ? item.title : clean,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: dense ? 12.5 : 14, fontWeight: FontWeight.w700),
                  ),
                  Text(
                    sub,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: dense ? 10.5 : 11.5,
                      color: item.requestedBy != null ? LiquidColors.limePale : LiquidColors.muted,
                    ),
                  ),
                ],
              ),
            ),
            if (i > 0)
              IconButton(
                constraints: dense ? const BoxConstraints.tightFor(width: 32, height: 32) : null,
                padding: dense ? EdgeInsets.zero : null,
                onPressed: () {
                  HapticFeedback.selectionClick();
                  widget.engine.prioritizeInQueue(i);
                  _pushLiveLyrics();
                },
                tooltip: 'Naikkan ke #1',
                icon: Icon(Icons.vertical_align_top_rounded, size: dense ? 17 : 19, color: LiquidColors.lime),
              ),
            IconButton(
              constraints: dense ? const BoxConstraints.tightFor(width: 32, height: 32) : null,
              padding: dense ? EdgeInsets.zero : null,
              onPressed: () {
                HapticFeedback.selectionClick();
                widget.engine.removeFromQueue(i);
                _pushLiveLyrics();
              },
              tooltip: 'Hapus',
              icon: Icon(Icons.close_rounded, size: dense ? 17 : 19, color: LiquidColors.muted),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSongItemRow(KaraokeTrack t) {
    final clean = LyricsService.cleanYoutubeTitle(t.title);
    final isPlayingNow = widget.engine.nowPlaying?.id == t.id;
    final inPlaylist = isPlayingNow || widget.engine.queue.any((q) => q.id == t.id);
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: () => _onAddToPlaylist(t),
        child: Container(
          padding: EdgeInsets.symmetric(horizontal: inPlaylist ? 10 : 2, vertical: inPlaylist ? 9 : 4),
          decoration: inPlaylist
              ? BoxDecoration(
                  borderRadius: BorderRadius.circular(18),
                  color: LiquidColors.limeSoft,
                  border: Border.all(color: LiquidColors.lime),
                )
              : null,
          child: Row(
            children: [
              Container(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(15),
                  border: Border.all(color: const Color(0x28FFFFFF), width: 1),
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(14),
                  child: Image.network(
                    t.thumbnailUrl,
                    width: 60,
                    height: 60,
                    cacheWidth: 160,
                    cacheHeight: 160,
                    filterQuality: FilterQuality.low,
                    fit: BoxFit.cover,
                    errorBuilder: (_, __, ___) => Container(
                      width: 60,
                      height: 60,
                      color: LiquidColors.bgElevated,
                      child: const Icon(Icons.music_note_rounded, color: LiquidColors.lime),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      clean.isEmpty ? t.title : clean,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w800,
                        color: Colors.white,
                        letterSpacing: -0.2,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            '${t.channel} · ${formatDuration(t.duration)}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 12.5, color: LiquidColors.muted),
                          ),
                        ),
                        if (inPlaylist) ...[
                          const SizedBox(width: 6),
                          Text(
                            isPlayingNow ? 'Diputar' : 'Di Playlist',
                            style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w900, color: LiquidColors.lime),
                          ),
                        ],
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: inPlaylist ? LiquidColors.lime : const Color(0x1EFFFFFF),
                  border: Border.all(
                    color: inPlaylist ? LiquidColors.lime : const Color(0x22FFFFFF),
                  ),
                ),
                child: Icon(
                  widget.engine.availableToQueue > 0 || inPlaylist
                      ? (inPlaylist ? Icons.playlist_add_check_rounded : Icons.playlist_add_rounded)
                      : Icons.lock_rounded,
                  size: 20,
                  color: inPlaylist ? LiquidColors.inkDark : LiquidColors.ink,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildLiveLyricsPanel() {
    if (_loadingLyrics) {
      return const Center(child: CircularProgressIndicator(color: LiquidColors.lime));
    }
    if (widget.engine.nowPlaying == null) {
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.lyrics_outlined, color: LiquidColors.lime, size: 42),
              const SizedBox(height: 10),
              const Text('Lirik Live', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
              const SizedBox(height: 4),
              const Text(
                'Begitu lagu mulai diputar, lirik akan tampil otomatis di sini dan tersinkron ke Lirik Virtual di HP pengunjung.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12.5, color: LiquidColors.muted, height: 1.45),
              ),
              const SizedBox(height: 14),
              OutlinedButton.icon(
                onPressed: () => setState(() => _navIndex = 3),
                style: OutlinedButton.styleFrom(side: const BorderSide(color: LiquidColors.lime), foregroundColor: LiquidColors.lime),
                icon: const Icon(Icons.qr_code_2_rounded, size: 18),
                label: const Text('Buka Lirik Virtual'),
              ),
            ],
          ),
        ),
      );
    }

    if (_currentLyrics.hasAny) {
      final fullText = _currentLyrics.plainLyrics.trim().isNotEmpty
          ? _currentLyrics.plainLyrics.trim()
          : _currentLyrics.syncedLines.map((e) => e.text).join('\n');

      return Column(
        children: [
          // Clean Segmented Switch ONLY: Auto | Manual (no cluttered -0.5d/+0.5d buttons!)
          Center(
            child: LiquidSegmentedSwitch<bool>(
              value: _manualLyricMode,
              compact: true,
              options: const [
                (false, 'Auto', Icons.auto_awesome_rounded),
                (true, 'Manual', Icons.subject_rounded),
              ],
              onChanged: (v) => setState(() => _manualLyricMode = v),
            ),
          ),
          const SizedBox(height: 8),
          Expanded(
            child: _manualLyricMode
                ? SingleChildScrollView(
                    padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 8),
                    child: Text(
                      fullText,
                      style: const TextStyle(
                        fontSize: 17.5,
                        fontWeight: FontWeight.w700,
                        height: 1.7,
                        color: Color(0xECFFFFFF),
                      ),
                    ),
                  )
                : ValueListenableBuilder<int>(
                    valueListenable: _activeLyricNotifier,
                    builder: (context, activeIdx, _) => SingleChildScrollView(
                      controller: _lyricScrollCtrl,
                      padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 6),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: List.generate(_currentLyrics.syncedLines.length, (i) {
                          final active = i == activeIdx;
                          final past = i < activeIdx;
                          final key = i < _lyricKeys.length ? _lyricKeys[i] : null;
                          return GestureDetector(
                            key: key,
                            onTap: () => _syncToLyricLine(i),
                            child: AnimatedDefaultTextStyle(
                              duration: const Duration(milliseconds: 240),
                              style: TextStyle(
                                fontSize: active ? 21.5 : 16.5,
                                fontWeight: FontWeight.w800,
                                height: 1.42,
                                color: active
                                    ? LiquidColors.lime
                                    : past
                                        ? const Color(0x44FFFFFF)
                                        : const Color(0x88FFFFFF),
                              ),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(vertical: 7),
                                child: Text(_currentLyrics.syncedLines[i].text),
                              ),
                            ),
                          );
                        }),
                      ),
                    ),
                  ),
          ),
        ],
      );
    }

    final track = widget.engine.nowPlaying!;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(14),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.search_rounded, color: LiquidColors.lime, size: 36),
            const SizedBox(height: 8),
            const Text('Lirik Belum Otomatis Cocok', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800)),
            const SizedBox(height: 4),
            const Text(
              'Ketik judul lagu asli (misal: NOAH - Separuh Aku) untuk memuat lirik live:',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 12, color: LiquidColors.muted),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _manualLyricCtrl,
                    style: const TextStyle(color: LiquidColors.ink, fontSize: 13.5),
                    decoration: InputDecoration(
                      hintText: LyricsService.cleanYoutubeTitle(track.title),
                      hintStyle: const TextStyle(color: LiquidColors.muted, fontSize: 12.5),
                      filled: true,
                      fillColor: const Color(0x70070905),
                      isDense: true,
                      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: const BorderSide(color: LiquidColors.glassBorderSoft),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: const BorderSide(color: LiquidColors.lime),
                      ),
                    ),
                    onSubmitted: (q) {
                      if (q.trim().isEmpty) return;
                      setState(() => _loadingLyrics = true);
                      _loadLyricsForTrack(track, customQuery: q.trim());
                    },
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: () {
                    final q = _manualLyricCtrl.text.trim();
                    if (q.isEmpty) return;
                    setState(() => _loadingLyrics = true);
                    _loadLyricsForTrack(track, customQuery: q);
                  },
                  style: FilledButton.styleFrom(
                    backgroundColor: LiquidColors.lime,
                    foregroundColor: LiquidColors.inkDark,
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  ),
                  child: const Text('Cari', style: TextStyle(fontWeight: FontWeight.w900)),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
