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

/// Holds background café music state & audio-only [VideoPlayerController] across navigation.
/// Strictly isolated from [QuotaEngine]: never consumes karaoke credits and never broadcasts lyrics/video.
class CafeBgmController extends ChangeNotifier {
  static const _playlistSettingKey = 'cafe_bgm_playlist_json';

  final YoutubeKaraokeService youtube;
  final KaraokeStorage? storage;

  VideoPlayerController? _player;
  KaraokeTrack? _nowPlaying;
  final List<KaraokeTrack> _queue = [];
  bool _loading = false;
  bool _isPlaying = false;
  bool _advancing = false;
  String? _error;

  CafeBgmController(this.youtube, {this.storage});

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

  KaraokeTrack? get nowPlaying => _nowPlaying;
  List<KaraokeTrack> get queue => List.unmodifiable(_queue);
  bool get loading => _loading;
  bool get isPlaying => _isPlaying;
  bool get hasActiveAudio => _nowPlaying != null && _isPlaying;
  String? get error => _error;

  void addToBgmPlaylist(KaraokeTrack track) {
    if (_nowPlaying?.id == track.id || _queue.any((q) => q.id == track.id)) return;
    if (_nowPlaying == null) {
      unawaited(playTrack(track));
    } else {
      _queue.add(track);
      unawaited(youtube.prefetchStreamUrl(track.id));
      _persistPlaylist();
      notifyListeners();
    }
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

  Future<void> playTrack(KaraokeTrack track) async {
    _nowPlaying = track;
    _loading = true;
    _error = null;
    _persistPlaylist();
    notifyListeners();

    await _disposePlayerOnly();
    final candidates = <KaraokeTrack>[track];
    for (int i = 0; i < candidates.length; i++) {
      final candidate = candidates[i];
      for (int tier = 0; tier < 2; tier++) {
        VideoPlayerController? ctrl;
        try {
          final stream = await youtube.resolveStream(
            candidate.id,
            forceRefresh: tier > 0,
            clientTier: tier,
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
          await ctrl.initialize().timeout(const Duration(seconds: 7));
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
          _persistPlaylist();
          notifyListeners();
          if (_queue.isNotEmpty) {
            unawaited(youtube.prefetchStreamUrl(_queue.first.id));
          }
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
    _error = 'Lagu latar gagal dimuat. Coba pilih lagu lain.';
    notifyListeners();
  }

  void _onTick() {
    final p = _player;
    if (p == null || !p.value.isInitialized) return;
    final playing = p.value.isPlaying;
    if (playing != _isPlaying) {
      _isPlaying = playing;
      notifyListeners();
    }
    final dur = p.value.duration;
    final pos = p.value.position;
    if (!_advancing && dur.inSeconds > 5 && pos >= dur - const Duration(milliseconds: 500)) {
      _advancing = true;
      unawaited(nextTrack().whenComplete(() => _advancing = false));
    }
  }

  Future<void> togglePlay() async {
    final p = _player;
    if (p == null || !p.value.isInitialized) {
      if (_nowPlaying != null) {
        await playTrack(_nowPlaying!);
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
      }
    }
  }

  Future<void> pauseForKaraoke() async {
    final p = _player;
    if (p != null && p.value.isInitialized && p.value.isPlaying) {
      await p.pause();
      _isPlaying = false;
      notifyListeners();
    }
  }

  Future<void> stopAll() async {
    await _disposePlayerOnly();
    _nowPlaying = null;
    _isPlaying = false;
    _error = null;
    notifyListeners();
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
    unawaited(_disposePlayerOnly());
    super.dispose();
  }
}

/// PIN-gated Café BGM Console (Owner & Kasir access).
/// Closing this sheet returns to the 5 karaoke menus while keeping ONLY audio playing in the background.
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
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 18),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 880, maxHeight: 680),
        child: LiquidGlassBox(
          borderRadius: 28,
          blur: 14,
          useSharedGroup: false,
          padding: const EdgeInsets.all(20),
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
                        Text('Musik Kafe (Mode Latar)', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w900)),
                        Text(
                          'Bebas kuota · Saat ditutup, audio tetap berputar di latar belakang',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 12, color: LiquidColors.muted),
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
                    child: const Text('Kembali (Audio Jalan)', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800)),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              // Active BGM Now-Playing Card
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                decoration: BoxDecoration(
                  gradient: now != null
                      ? const LinearGradient(
                          colors: [Color(0x2AD4FF1A), Color(0x14FFFFFF)],
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                        )
                      : null,
                  color: now != null ? null : const Color(0x55070905),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: now != null ? LiquidColors.lime : LiquidColors.glassBorderSoft),
                ),
                child: Row(
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(12),
                      child: Container(
                        width: 44,
                        height: 44,
                        color: const Color(0x22FFFFFF),
                        child: now != null && now.thumbnailUrl.isNotEmpty
                            ? Image.network(
                                now.thumbnailUrl,
                                fit: BoxFit.cover,
                                errorBuilder: (_, __, ___) => const Icon(Icons.music_note_rounded, color: LiquidColors.lime),
                              )
                            : Icon(
                                widget.bgm.isPlaying ? Icons.graphic_eq_rounded : Icons.library_music_rounded,
                                color: LiquidColors.lime,
                                size: 22,
                              ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            now != null ? LyricsService.cleanYoutubeTitle(now.title) : 'Belum ada musik latar diputar',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800),
                          ),
                          Text(
                            widget.bgm.loading
                                ? 'Memuat audio latar...'
                                : (widget.bgm.error ??
                                    (now != null ? '${now.channel} · Otomatis jeda saat tamu karaoke' : 'Cari lagu di bawah lalu tekan + Playlist')),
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
                        icon: Icon(widget.bgm.isPlaying ? Icons.pause_circle_filled_rounded : Icons.play_circle_filled_rounded, color: LiquidColors.lime, size: 30),
                      ),
                      IconButton(
                        onPressed: widget.bgm.nextTrack,
                        icon: const Icon(Icons.skip_next_rounded, color: LiquidColors.ink, size: 24),
                      ),
                      IconButton(
                        onPressed: widget.bgm.stopAll,
                        tooltip: 'Matikan Musik Latar',
                        icon: const Icon(Icons.stop_circle_outlined, color: LiquidColors.danger, size: 22),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 12),
              // Proportional Search Bar matching Home Screen
              TextField(
                controller: _searchCtrl,
                onSubmitted: (_) => _runSearch(),
                style: const TextStyle(color: LiquidColors.ink, fontSize: 13.5),
                decoration: InputDecoration(
                  hintText: 'Cari keroncong, instrumental, atau lagu kafe...',
                  hintStyle: const TextStyle(color: LiquidColors.muted, fontSize: 13),
                  prefixIcon: const Icon(Icons.search_rounded, color: LiquidColors.lime, size: 19),
                  prefixIconConstraints: const BoxConstraints(minWidth: 38),
                  suffixIconConstraints: const BoxConstraints(minHeight: 36, minWidth: 36),
                  suffixIcon: ValueListenableBuilder<TextEditingValue>(
                    valueListenable: _searchCtrl,
                    builder: (_, val, __) {
                      final hasText = val.text.trim().isNotEmpty;
                      if (!hasText) {
                        return IconButton(
                          onPressed: _searching ? null : () => _runSearch(),
                          tooltip: 'Cari',
                          icon: const Icon(Icons.arrow_forward_rounded, color: LiquidColors.muted, size: 18),
                        );
                      }
                      return Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            constraints: const BoxConstraints.tightFor(width: 28, height: 28),
                            padding: EdgeInsets.zero,
                            onPressed: () {
                              _searchCtrl.clear();
                              _runSearch(_presets[_selectedPreset].$2);
                            },
                            icon: const Icon(Icons.close_rounded, color: LiquidColors.muted, size: 16),
                          ),
                          Padding(
                            padding: const EdgeInsets.fromLTRB(2, 4, 5, 4),
                            child: GestureDetector(
                              onTap: _searching ? null : () => _runSearch(),
                              child: Container(
                                alignment: Alignment.center,
                                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                                decoration: BoxDecoration(
                                  color: LiquidColors.lime,
                                  borderRadius: BorderRadius.circular(999),
                                ),
                                child: const Text(
                                  'Cari',
                                  style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w900, color: LiquidColors.inkDark),
                                ),
                              ),
                            ),
                          ),
                        ],
                      );
                    },
                  ),
                  filled: true,
                  fillColor: const Color(0x66070905),
                  isDense: true,
                  contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(999),
                    borderSide: const BorderSide(color: LiquidColors.glassBorderSoft),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(999),
                    borderSide: const BorderSide(color: LiquidColors.lime, width: 1.4),
                  ),
                ),
              ),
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
                    final searchList = _buildSearchResults();
                    final queueList = _buildBgmQueue(queue);
                    if (wide) {
                      return Row(
                        children: [
                          Expanded(child: searchList),
                          const SizedBox(width: 14),
                          Expanded(child: queueList),
                        ],
                      );
                    }
                    return DefaultTabController(
                      length: 2,
                      child: Column(
                        children: [
                          const TabBar(
                            indicatorColor: LiquidColors.lime,
                            labelColor: LiquidColors.lime,
                            unselectedLabelColor: LiquidColors.muted,
                            tabs: [Tab(text: 'Hasil Cari'), Tab(text: 'Playlist Latar')],
                          ),
                          const SizedBox(height: 8),
                          Expanded(child: TabBarView(children: [searchList, queueList])),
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
        final added = widget.bgm.nowPlaying?.id == t.id || widget.bgm.queue.any((q) => q.id == t.id);
        return Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              color: const Color(0x16FFFFFF),
              border: Border.all(color: LiquidColors.glassBorderSoft),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(LyricsService.cleanYoutubeTitle(t.title), maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
                      Text('${t.channel} · ${formatDuration(t.duration)}', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11, color: LiquidColors.muted)),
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
                  ),
                  child: Text(added ? 'Ada' : '+ Playlist', style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800)),
                ),
              ],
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
          'Playlist Musik Kafe masih kosong.\nTambahkan lagu dari daftar sebelah.',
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
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              color: const Color(0x16FFFFFF),
              border: Border.all(color: LiquidColors.glassBorderSoft),
            ),
            child: Row(
              children: [
                Text('${i + 1}', style: const TextStyle(color: LiquidColors.lime, fontWeight: FontWeight.w900)),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(LyricsService.cleanYoutubeTitle(item.title), maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
                      Text(item.channel, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11, color: LiquidColors.muted)),
                    ],
                  ),
                ),
                if (i > 0)
                  IconButton(
                    constraints: const BoxConstraints.tightFor(width: 32, height: 32),
                    padding: EdgeInsets.zero,
                    onPressed: () => widget.bgm.prioritize(i),
                    icon: const Icon(Icons.vertical_align_top_rounded, size: 17, color: LiquidColors.lime),
                  ),
                IconButton(
                  constraints: const BoxConstraints.tightFor(width: 32, height: 32),
                  padding: EdgeInsets.zero,
                  onPressed: () => widget.bgm.removeAt(i),
                  icon: const Icon(Icons.close_rounded, size: 17, color: LiquidColors.muted),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
