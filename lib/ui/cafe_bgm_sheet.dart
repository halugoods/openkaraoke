import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:video_player/video_player.dart';
import '../data/karaoke_db.dart';
import '../services/lyrics_service.dart';
import '../services/quota_engine.dart';
import '../services/youtube_karaoke_service.dart';
import 'liquid_theme.dart';
import 'widgets/liquid_player_bar.dart';

/// Holds background café music state & lightweight audio-only [VideoPlayerController] across navigation.
/// Strictly isolated from [QuotaEngine]: never consumes karaoke credits and never broadcasts lyrics/video.
/// Syncs with [KaraokeForegroundService] via [onMediaStateChanged] so audio keeps playing on Back & screen-off.
class CafeBgmController extends ChangeNotifier {
  static const _playlistSettingKey = 'cafe_bgm_playlist_json';
  static const _sysChannel = MethodChannel('com.nusa.karaoke/system');

  final YoutubeKaraokeService youtube;
  final KaraokeStorage? storage;
  final VoidCallback? onMediaStateChanged;

  VideoPlayerController? _player;
  KaraokeTrack? _nowPlaying;
  final List<KaraokeTrack> _queue = [];
  bool _loading = false;
  bool _isPlaying = false;
  bool _advancing = false;
  String? _error;
  Duration _resumePosition = Duration.zero;

  final ValueNotifier<double> progressNotifier = ValueNotifier<double>(0.0);
  final ValueNotifier<Duration> positionNotifier = ValueNotifier<Duration>(Duration.zero);
  final ValueNotifier<Duration> durationNotifier = ValueNotifier<Duration>(Duration.zero);

  CafeBgmController(this.youtube, {this.storage, this.onMediaStateChanged});

  KaraokeTrack? get nowPlaying => _nowPlaying;
  List<KaraokeTrack> get queue => List.unmodifiable(_queue);
  bool get loading => _loading;
  bool get isPlaying => _isPlaying;
  bool get hasActiveAudio => _nowPlaying != null && _isPlaying;
  String? get error => _error;

  Future<void> loadSavedPlaylist() async {
    final s = storage;
    if (s == null) return;
    try {
      final raw = await s.getSetting(_playlistSettingKey);
      if (raw == null || raw.isEmpty) return;
      final list = jsonDecode(raw) as List<dynamic>;
      final restored = <KaraokeTrack>[];
      for (final item in list) {
        if (item is Map<String, dynamic>) {
          final id = (item['id'] ?? '').toString();
          if (id.isEmpty) continue;
          restored.add(
            KaraokeTrack(
              id: id,
              title: (item['title'] ?? 'Musik Kafe').toString(),
              channel: (item['channel'] ?? 'YouTube').toString(),
              duration: Duration(seconds: (item['durationSec'] as num? ?? 210).toInt()),
              thumbnailUrl: (item['thumbnailUrl'] ?? '').toString(),
            ),
          );
        }
      }
      if (restored.isNotEmpty && _queue.isEmpty && _nowPlaying == null) {
        _queue.addAll(restored);
        notifyListeners();
      }
    } catch (_) {}
  }

  void _persistPlaylist() {
    final s = storage;
    if (s == null) return;
    final seen = <String>{};
    final all = <Map<String, dynamic>>[];
    for (final t in [if (_nowPlaying != null) _nowPlaying!, ..._queue]) {
      if (seen.add(t.id)) {
        all.add({
          'id': t.id,
          'title': t.title,
          'channel': t.channel,
          'durationSec': t.duration.inSeconds,
          'thumbnailUrl': t.thumbnailUrl,
        });
      }
    }
    unawaited(s.setSetting(_playlistSettingKey, jsonEncode(all)).catchError((_) {}));
  }

  void addToBgmPlaylist(KaraokeTrack track) {
    if (_nowPlaying?.id == track.id || _queue.any((q) => q.id == track.id)) return;
    if (_nowPlaying == null) {
      unawaited(playTrack(track));
    } else {
      _queue.add(track);
      _persistPlaylist();
      notifyListeners();
    }
  }

  Future<void> startSavedPlaylist() async {
    if (_nowPlaying != null) {
      await togglePlay();
      return;
    }
    if (_queue.isNotEmpty) {
      final first = _queue.removeAt(0);
      await playTrack(first);
    }
  }

  Future<void> playFromQueue(int index) async {
    if (index < 0 || index >= _queue.length) return;
    final selected = _queue.removeAt(index);
    final previous = _nowPlaying;
    if (previous != null && !_queue.any((q) => q.id == previous.id)) {
      _queue.add(previous);
    }
    await playTrack(selected);
  }

  void removeAt(int index) {
    if (index < 0 || index >= _queue.length) return;
    _queue.removeAt(index);
    _persistPlaylist();
    notifyListeners();
  }

  void prioritize(int index) {
    if (index <= 0 || index >= _queue.length) return;
    final item = _queue.removeAt(index);
    _queue.insert(0, item);
    _persistPlaylist();
    notifyListeners();
  }

  Future<void> playTrack(KaraokeTrack track, {Duration startAt = Duration.zero}) async {
    _nowPlaying = track;
    _resumePosition = startAt;
    _loading = true;
    _error = null;
    progressNotifier.value = 0.0;
    positionNotifier.value = startAt;
    durationNotifier.value = track.duration;
    _persistPlaylist();
    notifyListeners();
    onMediaStateChanged?.call();

    unawaited(_sysChannel.invokeMethod('prepareCleanAudioRoute').catchError((_) {}));
    await _disposePlayerOnly();

    final candidates = <KaraokeTrack>[track];
    for (int i = 0; i < candidates.length; i++) {
      final candidate = candidates[i];
      for (int attempt = 0; attempt < 2; attempt++) {
        VideoPlayerController? ctrl;
        try {
          final stream = await youtube.resolveAudioOnlyStream(
            candidate.id,
            forceRefresh: attempt > 0,
          );
          if (_nowPlaying?.id != track.id) return;
          ctrl = VideoPlayerController.networkUrl(
            stream.url,
            formatHint: stream.isDash
                ? VideoFormat.dash
                : (stream.isHls ? VideoFormat.hls : null),
            httpHeaders: stream.headers,
            videoPlayerOptions: VideoPlayerOptions(allowBackgroundPlayback: true),
          );
          await ctrl.initialize().timeout(const Duration(seconds: 8));
          if (startAt > const Duration(seconds: 1) && startAt < ctrl.value.duration) {
            await ctrl.seekTo(startAt);
          }
          ctrl.addListener(_onTick);
          await ctrl.play();
          if (_nowPlaying?.id != track.id) {
            await ctrl.dispose();
            return;
          }
          _nowPlaying = candidate;
          _player = ctrl;
          _isPlaying = true;
          _loading = false;
          if (ctrl.value.duration > Duration.zero) {
            durationNotifier.value = ctrl.value.duration;
          }
          _persistPlaylist();
          notifyListeners();
          onMediaStateChanged?.call();
          return;
        } catch (_) {
          if (ctrl != null) {
            unawaited(ctrl.dispose().catchError((_) {}));
          }
          youtube.invalidateStreamCache(candidate.id);
        }
      }
      if (i == 0) {
        try {
          final alts = await youtube.search(
            LyricsService.cleanYoutubeTitle(track.title),
            karaokeOnly: false,
            limit: 4,
          );
          for (final a in alts) {
            if (a.id != track.id && candidates.length < 3) {
              candidates.add(a);
            }
          }
        } catch (_) {}
      }
    }

    _loading = false;
    _isPlaying = false;
    _error = 'Audio latar gagal dimuat. Coba pilih lagu lain.';
    notifyListeners();
    onMediaStateChanged?.call();
  }

  void _onTick() {
    final p = _player;
    if (p == null || !p.value.isInitialized) return;
    final playing = p.value.isPlaying;
    if (playing != _isPlaying) {
      _isPlaying = playing;
      notifyListeners();
      onMediaStateChanged?.call();
    }
    final dur = p.value.duration;
    final pos = p.value.position;
    if (pos > Duration.zero) _resumePosition = pos;
    if (dur.inMilliseconds > 0) {
      final ratio = (pos.inMilliseconds / dur.inMilliseconds).clamp(0.0, 1.0);
      if ((ratio - progressNotifier.value).abs() >= 0.01) {
        progressNotifier.value = ratio;
      }
    }
    if (pos.inSeconds != positionNotifier.value.inSeconds) {
      positionNotifier.value = pos;
    }
    if (dur.inSeconds != durationNotifier.value.inSeconds && dur > Duration.zero) {
      durationNotifier.value = dur;
    }
    if (!_advancing && dur.inSeconds > 5 && pos >= dur - const Duration(milliseconds: 500)) {
      _advancing = true;
      unawaited(nextTrack().whenComplete(() => _advancing = false));
    }
  }

  Future<void> togglePlay() async {
    final p = _player;
    if (p == null || !p.value.isInitialized) {
      if (_nowPlaying != null) {
        await playTrack(_nowPlaying!, startAt: _resumePosition);
      } else if (_queue.isNotEmpty) {
        await playTrack(_queue.removeAt(0));
      }
      return;
    }
    if (p.value.isPlaying) {
      await p.pause();
      _isPlaying = false;
    } else {
      await p.play();
      _isPlaying = true;
    }
    notifyListeners();
    onMediaStateChanged?.call();
  }

  Future<void> nextTrack() async {
    if (_queue.isNotEmpty) {
      final finished = _nowPlaying;
      final next = _queue.removeAt(0);
      if (finished != null) {
        // Loop BGM playlist smoothly when café is idle
        _queue.add(finished);
      }
      await playTrack(next);
    } else if (_nowPlaying != null) {
      final p = _player;
      if (p != null && p.value.isInitialized) {
        await p.seekTo(Duration.zero);
        await p.play();
        _isPlaying = true;
        notifyListeners();
        onMediaStateChanged?.call();
      } else {
        await playTrack(_nowPlaying!);
      }
    }
  }

  /// Releases BGM ExoPlayer immediately when paid karaoke starts so low-end tablets
  /// never hold 2 active MediaCodec decoders at the same time.
  Future<void> pauseForKaraoke() async {
    final p = _player;
    if (p != null && p.value.isInitialized) {
      _resumePosition = p.value.position;
    }
    if (_player != null || _isPlaying) {
      await _disposePlayerOnly();
      _isPlaying = false;
      notifyListeners();
      onMediaStateChanged?.call();
    }
  }

  Future<void> stopAll() async {
    await _disposePlayerOnly();
    final current = _nowPlaying;
    if (current != null && !_queue.any((q) => q.id == current.id)) {
      _queue.insert(0, current);
    }
    _nowPlaying = null;
    _resumePosition = Duration.zero;
    _isPlaying = false;
    _error = null;
    progressNotifier.value = 0.0;
    positionNotifier.value = Duration.zero;
    _persistPlaylist();
    notifyListeners();
    onMediaStateChanged?.call();
  }

  Future<void> _disposePlayerOnly() async {
    final old = _player;
    _player = null;
    if (old != null) {
      old.removeListener(_onTick);
      await old.dispose();
    }
  }

  @override
  void dispose() {
    progressNotifier.dispose();
    positionNotifier.dispose();
    durationNotifier.dispose();
    unawaited(_disposePlayerOnly());
    super.dispose();
  }
}

/// PIN-gated Café BGM Console (Owner & Kasir access).
/// Closing this sheet returns to the 5 karaoke menus while keeping ONLY audio playing in the background,
/// even when the tablet is minimized or its screen is turned off.
class CafeBgmSheet extends StatefulWidget {
  final CafeBgmController bgm;
  final YoutubeKaraokeService youtube;

  const CafeBgmSheet({
    super.key,
    required this.bgm,
    required this.youtube,
  });

  @override
  State<CafeBgmSheet> createState() => _CafeBgmSheetState();
}

class _CafeBgmSheetState extends State<CafeBgmSheet> {
  static const _presets = [
    ('Keroncong', 'keroncong instrumental'),
    ('Keroncong Jawa', 'keroncong jawa instrumental'),
    ('Keroncong Pop', 'keroncong pop indonesia'),
    ('Gamelan Santai', 'gamelan sunda jawa instrumental'),
  ];

  final _searchCtrl = TextEditingController();
  int _selectedPreset = 0;
  bool _searching = false;
  String? _searchError;
  List<KaraokeTrack> _results = [];

  @override
  void initState() {
    super.initState();
    widget.bgm.addListener(_onChanged);
    _runSearch('keroncong instrumental');
  }

  @override
  void dispose() {
    widget.bgm.removeListener(_onChanged);
    _searchCtrl.dispose();
    super.dispose();
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _runSearch([String? overrideQuery]) async {
    final q = (overrideQuery ?? _searchCtrl.text).trim();
    if (q.isEmpty) return;
    setState(() {
      _searching = true;
      _searchError = null;
    });
    try {
      final list = await widget.youtube.search(q, karaokeOnly: false, limit: 14);
      if (!mounted) return;
      setState(() => _results = list);
    } catch (e) {
      if (!mounted) return;
      setState(() => _searchError = e.toString().replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => _searching = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final now = widget.bgm.nowPlaying;
    final queue = widget.bgm.queue;
    return Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 16),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 900, maxHeight: 700),
        child: LiquidGlassBox(
          borderRadius: 28,
          blur: 14,
          useSharedGroup: false,
          padding: const EdgeInsets.all(18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Container(
                    width: 42,
                    height: 42,
                    decoration: const BoxDecoration(shape: BoxShape.circle, color: LiquidColors.lime),
                    child: const Icon(Icons.music_note_rounded, color: LiquidColors.inkDark, size: 22),
                  ),
                  const SizedBox(width: 12),
                  const Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('Musik Kafe', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w900)),
                        Text(
                          'Audio latar tanpa kuota · Tetap jalan saat kembali & layar mati',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 11.5, color: LiquidColors.muted),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: () => Navigator.of(context).pop(),
                    style: FilledButton.styleFrom(
                      backgroundColor: const Color(0x26FFFFFF),
                      foregroundColor: LiquidColors.ink,
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(999)),
                    ),
                    child: const Text('Kembali', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800)),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              // Interactive Now-Playing Card with Cover Art + Live Progress & Timestamp
              _buildNowPlayingCard(now, queue),
              const SizedBox(height: 12),
              // Proportional 3px-margin Glass Capsule SearchBar (matches Home Screen 1:1)
              _buildProportionalSearchBar(),
              const SizedBox(height: 10),
              SizedBox(
                height: 32,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  itemCount: _presets.length,
                  separatorBuilder: (_, __) => const SizedBox(width: 8),
                  itemBuilder: (_, i) {
                    final active = _selectedPreset == i;
                    return GestureDetector(
                      onTap: () {
                        HapticFeedback.selectionClick();
                        setState(() => _selectedPreset = i);
                        _runSearch(_presets[i].$2);
                      },
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 160),
                        padding: const EdgeInsets.symmetric(horizontal: 14),
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(999),
                          color: active ? LiquidColors.lime : const Color(0x1AFFFFFF),
                          border: Border.all(color: active ? LiquidColors.lime : LiquidColors.glassBorderSoft),
                        ),
                        child: Text(
                          _presets[i].$1,
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w800,
                            color: active ? LiquidColors.inkDark : LiquidColors.ink,
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
              const SizedBox(height: 12),
              Expanded(
                child: LayoutBuilder(
                  builder: (context, box) {
                    final wide = box.maxWidth >= 600;
                    final searchCol = Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: Text(
                            'Katalog Keroncong & Kafe (${_results.length})',
                            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: LiquidColors.muted),
                          ),
                        ),
                        Expanded(child: _buildSearchResults()),
                      ],
                    );
                    final queueCol = Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: Row(
                            children: [
                              Expanded(
                                child: Text(
                                  'Playlist Tersimpan (${queue.length} Lagu)',
                                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: LiquidColors.lime),
                                ),
                              ),
                              if (now == null && queue.isNotEmpty)
                                GestureDetector(
                                  onTap: () {
                                    HapticFeedback.selectionClick();
                                    widget.bgm.startSavedPlaylist();
                                  },
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                                    decoration: BoxDecoration(
                                      color: LiquidColors.lime,
                                      borderRadius: BorderRadius.circular(999),
                                    ),
                                    child: const Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(Icons.play_arrow_rounded, size: 14, color: LiquidColors.inkDark),
                                        SizedBox(width: 2),
                                        Text('Putar Semua', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w900, color: LiquidColors.inkDark)),
                                      ],
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                        Expanded(child: _buildBgmQueue(queue)),
                      ],
                    );
                    if (wide) {
                      return Row(
                        children: [
                          Expanded(child: searchCol),
                          const SizedBox(width: 14),
                          Expanded(child: queueCol),
                        ],
                      );
                    }
                    return DefaultTabController(
                      length: 2,
                      child: Column(
                        children: [
                          TabBar(
                            indicatorColor: LiquidColors.lime,
                            labelColor: LiquidColors.lime,
                            unselectedLabelColor: LiquidColors.muted,
                            tabs: [
                              const Tab(text: 'Cari Lagu'),
                              Tab(text: 'Playlist (${queue.length})'),
                            ],
                          ),
                          const SizedBox(height: 8),
                          Expanded(child: TabBarView(children: [_buildSearchResults(), _buildBgmQueue(queue)])),
                        ],
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildNowPlayingCard(KaraokeTrack? now, List<KaraokeTrack> queue) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        gradient: now != null
            ? const LinearGradient(
                colors: [Color(0x2CD4FF1A), Color(0x16FFFFFF)],
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              )
            : null,
        color: now != null ? null : const Color(0x5A070905),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: now != null ? LiquidColors.lime : LiquidColors.glassBorderSoft),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              _buildTrackCover(
                now?.thumbnailUrl ?? '',
                size: 52,
                radius: 14,
                isPlaying: widget.bgm.isPlaying,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      now != null
                          ? LyricsService.cleanYoutubeTitle(now.title)
                          : (queue.isNotEmpty ? 'Playlist Tersimpan Siap Diputar' : 'Belum ada musik latar diputar'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w900),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      widget.bgm.loading
                          ? 'Memuat audio latar...'
                          : (widget.bgm.error ??
                              (now != null
                                  ? '${now.channel} · Otomatis jeda saat tamu karaoke'
                                  : (queue.isNotEmpty
                                      ? '${queue.length} lagu siap diputar · ketuk Putar'
                                      : 'Pilih lagu di bawah lalu tekan + Playlist'))),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11.5,
                        color: widget.bgm.error != null ? LiquidColors.danger : LiquidColors.muted,
                      ),
                    ),
                  ],
                ),
              ),
              if (now != null) ...[
                IconButton(
                  onPressed: widget.bgm.togglePlay,
                  icon: Icon(
                    widget.bgm.isPlaying ? Icons.pause_circle_filled_rounded : Icons.play_circle_filled_rounded,
                    color: LiquidColors.lime,
                    size: 34,
                  ),
                ),
                IconButton(
                  onPressed: widget.bgm.nextTrack,
                  tooltip: 'Lagu Berikutnya',
                  icon: const Icon(Icons.skip_next_rounded, color: LiquidColors.ink, size: 24),
                ),
                IconButton(
                  onPressed: widget.bgm.stopAll,
                  tooltip: 'Hentikan Musik Latar',
                  icon: const Icon(Icons.stop_circle_outlined, color: LiquidColors.danger, size: 22),
                ),
              ] else if (queue.isNotEmpty)
                FilledButton.icon(
                  onPressed: widget.bgm.startSavedPlaylist,
                  style: FilledButton.styleFrom(
                    backgroundColor: LiquidColors.lime,
                    foregroundColor: LiquidColors.inkDark,
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(999)),
                  ),
                  icon: const Icon(Icons.play_arrow_rounded, size: 18),
                  label: const Text('Putar', style: TextStyle(fontWeight: FontWeight.w900, fontSize: 12.5)),
                ),
            ],
          ),
          if (now != null) ...[
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(999),
                    child: ValueListenableBuilder<double>(
                      valueListenable: widget.bgm.progressNotifier,
                      builder: (_, val, __) => LinearProgressIndicator(
                        value: val.clamp(0.0, 1.0),
                        minHeight: 3.5,
                        backgroundColor: const Color(0x28FFFFFF),
                        valueColor: const AlwaysStoppedAnimation<Color>(LiquidColors.lime),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                ValueListenableBuilder<Duration>(
                  valueListenable: widget.bgm.positionNotifier,
                  builder: (_, pos, __) {
                    final dur = widget.bgm.durationNotifier.value > Duration.zero
                        ? widget.bgm.durationNotifier.value
                        : now.duration;
                    return Text(
                      '${LiquidPlayerBar.formatDuration(pos)} / ${LiquidPlayerBar.formatDuration(dur)}',
                      style: const TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w700,
                        color: LiquidColors.muted,
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    );
                  },
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildProportionalSearchBar() {
    return Container(
      height: 44,
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: const Color(0x66070905),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: LiquidColors.glassBorderSoft),
      ),
      child: Row(
        children: [
          const SizedBox(width: 10),
          const Icon(Icons.search_rounded, color: LiquidColors.lime, size: 19),
          const SizedBox(width: 8),
          Expanded(
            child: TextField(
              controller: _searchCtrl,
              onSubmitted: (_) => _runSearch(),
              style: const TextStyle(color: LiquidColors.ink, fontSize: 13.5),
              decoration: const InputDecoration.collapsed(
                hintText: 'Cari keroncong, instrumental, atau lagu kafe...',
                hintStyle: TextStyle(color: LiquidColors.muted, fontSize: 13),
              ),
            ),
          ),
          ValueListenableBuilder<TextEditingValue>(
            valueListenable: _searchCtrl,
            builder: (_, val, __) {
              final hasText = val.text.trim().isNotEmpty;
              if (!hasText) {
                return InkWell(
                  borderRadius: BorderRadius.circular(999),
                  onTap: _searching ? null : () => _runSearch(),
                  child: const SizedBox(
                    width: 36,
                    height: 36,
                    child: Icon(Icons.arrow_forward_rounded, color: LiquidColors.muted, size: 18),
                  ),
                );
              }
              return Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  InkWell(
                    borderRadius: BorderRadius.circular(999),
                    onTap: () {
                      _searchCtrl.clear();
                      _runSearch(_presets[_selectedPreset].$2);
                    },
                    child: const SizedBox(
                      width: 30,
                      height: 36,
                      child: Icon(Icons.close_rounded, color: LiquidColors.muted, size: 16),
                    ),
                  ),
                  GestureDetector(
                    onTap: _searching ? null : () => _runSearch(),
                    child: Container(
                      height: double.infinity,
                      alignment: Alignment.center,
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      decoration: BoxDecoration(
                        color: LiquidColors.lime,
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: const Text(
                        'Cari',
                        style: TextStyle(fontSize: 12, fontWeight: FontWeight.w900, color: LiquidColors.inkDark),
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _buildTrackCover(
    String url, {
    double size = 46,
    double radius = 12,
    bool isPlaying = false,
  }) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: Stack(
        alignment: Alignment.center,
        children: [
          Container(
            width: size,
            height: size,
            color: const Color(0x24FFFFFF),
            child: url.isNotEmpty
                ? Image.network(
                    url,
                    width: size,
                    height: size,
                    cacheWidth: 140,
                    cacheHeight: 140,
                    fit: BoxFit.cover,
                    errorBuilder: (_, __, ___) => const Icon(Icons.music_note_rounded, color: LiquidColors.lime, size: 22),
                  )
                : const Icon(Icons.music_note_rounded, color: LiquidColors.lime, size: 22),
          ),
          if (isPlaying)
            Container(
              width: size,
              height: size,
              color: const Color(0x66070905),
              child: const Icon(Icons.graphic_eq_rounded, color: LiquidColors.lime, size: 22),
            ),
        ],
      ),
    );
  }

  Widget _buildSearchResults() {
    if (_searching) {
      return const Center(child: CircularProgressIndicator(color: LiquidColors.lime));
    }
    if (_searchError != null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(_searchError!, textAlign: TextAlign.center, style: const TextStyle(color: LiquidColors.danger, fontSize: 12.5)),
            const SizedBox(height: 8),
            OutlinedButton(onPressed: () => _runSearch(), child: const Text('Coba Lagi')),
          ],
        ),
      );
    }
    if (_results.isEmpty) {
      return const Center(child: Text('Ketik judul lagu lalu tekan Cari.', style: TextStyle(color: LiquidColors.muted, fontSize: 12.5)));
    }
    return ListView.builder(
      itemCount: _results.length,
      itemBuilder: (context, i) {
        final t = _results[i];
        final isNow = widget.bgm.nowPlaying?.id == t.id;
        final added = isNow || widget.bgm.queue.any((q) => q.id == t.id);
        return Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: InkWell(
            borderRadius: BorderRadius.circular(16),
            onTap: () {
              HapticFeedback.selectionClick();
              if (added) {
                widget.bgm.playTrack(t);
              } else {
                widget.bgm.addToBgmPlaylist(t);
              }
            },
            child: Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(16),
                color: isNow ? LiquidColors.limeSoft : const Color(0x16FFFFFF),
                border: Border.all(color: isNow ? LiquidColors.lime : LiquidColors.glassBorderSoft),
              ),
              child: Row(
                children: [
                  _buildTrackCover(t.thumbnailUrl, size: 46, radius: 11, isPlaying: isNow && widget.bgm.isPlaying),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          LyricsService.cleanYoutubeTitle(t.title),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w800),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '${t.channel} · ${formatDuration(t.duration)}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 11, color: LiquidColors.muted),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton(
                    onPressed: added
                        ? null
                        : () {
                            HapticFeedback.selectionClick();
                            widget.bgm.addToBgmPlaylist(t);
                          },
                    style: OutlinedButton.styleFrom(
                      foregroundColor: LiquidColors.lime,
                      side: BorderSide(color: added ? LiquidColors.glassBorderSoft : LiquidColors.lime),
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                      minimumSize: const Size(0, 30),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(999)),
                    ),
                    child: Text(
                      isNow ? 'Diputar' : (added ? 'Di List' : '+ Playlist'),
                      style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w800),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildBgmQueue(List<KaraokeTrack> queue) {
    if (queue.isEmpty) {
      return const Center(
        child: Text(
          'Playlist Musik Kafe masih kosong.\nKetuk + Playlist di daftar sebelah.',
          textAlign: TextAlign.center,
          style: TextStyle(color: LiquidColors.muted, fontSize: 12.5),
        ),
      );
    }
    return ListView.builder(
      itemCount: queue.length,
      itemBuilder: (context, i) {
        final item = queue[i];
        return Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: InkWell(
            borderRadius: BorderRadius.circular(16),
            onTap: () {
              HapticFeedback.selectionClick();
              widget.bgm.playFromQueue(i);
            },
            child: Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(16),
                color: const Color(0x16FFFFFF),
                border: Border.all(color: LiquidColors.glassBorderSoft),
              ),
              child: Row(
                children: [
                  SizedBox(
                    width: 22,
                    child: Text(
                      '${i + 1}',
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: LiquidColors.lime, fontWeight: FontWeight.w900, fontSize: 12.5),
                    ),
                  ),
                  const SizedBox(width: 6),
                  _buildTrackCover(item.thumbnailUrl, size: 42, radius: 10),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          LyricsService.cleanYoutubeTitle(item.title),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '${item.channel} · ${formatDuration(item.duration)}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 11, color: LiquidColors.muted),
                        ),
                      ],
                    ),
                  ),
                  if (i > 0)
                    IconButton(
                      constraints: const BoxConstraints.tightFor(width: 30, height: 30),
                      padding: EdgeInsets.zero,
                      tooltip: 'Naikkan #1',
                      onPressed: () => widget.bgm.prioritize(i),
                      icon: const Icon(Icons.vertical_align_top_rounded, size: 17, color: LiquidColors.lime),
                    ),
                  IconButton(
                    constraints: const BoxConstraints.tightFor(width: 30, height: 30),
                    padding: EdgeInsets.zero,
                    tooltip: 'Hapus dari Playlist',
                    onPressed: () => widget.bgm.removeAt(i),
                    icon: const Icon(Icons.close_rounded, size: 17, color: LiquidColors.muted),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
