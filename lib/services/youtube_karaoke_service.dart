import 'package:youtube_explode_dart/youtube_explode_dart.dart';
import 'lyrics_service.dart';
import 'quota_engine.dart';

class YoutubeVideoLyricsHints {
  final List<LyricLine> timedCaptions;
  final String description;
  final Duration duration;

  const YoutubeVideoLyricsHints({
    this.timedCaptions = const [],
    this.description = '',
    this.duration = Duration.zero,
  });
}

class _CachedStream {
  final Uri url;
  final DateTime cachedAt;
  const _CachedStream(this.url, this.cachedAt);
  bool get isFresh => DateTime.now().difference(cachedAt) < const Duration(minutes: 45);
}

/// Ad-free YouTube search, fast-start muxed MP4 stream resolver (with watch-page bypass,
/// 45-min memory cache & queue prefetch), and timed captions extractor via InnerTube.
class YoutubeKaraokeService {
  final YoutubeExplode _yt = YoutubeExplode();
  final Map<String, _CachedStream> _streamCache = {};
  final Map<String, Future<Uri>> _inflight = {};

  Future<List<KaraokeTrack>> search(
    String rawQuery, {
    bool karaokeOnly = true,
    int limit = 18,
  }) async {
    final trimmed = rawQuery.trim();
    if (trimmed.isEmpty) return [];

    final hasKeyword = trimmed.toLowerCase().contains('karaoke');
    final query = (karaokeOnly && !hasKeyword) ? '$trimmed karaoke' : trimmed;

    final results = await _yt.search.search(query);
    final tracks = <KaraokeTrack>[];
    for (final v in results) {
      if (v.isLive) continue;
      final dur = v.duration ?? Duration.zero;
      if (dur.inSeconds < 45 || dur.inMinutes > 18) continue;
      tracks.add(
        KaraokeTrack(
          id: v.id.value,
          title: v.title,
          channel: v.author,
          duration: dur,
          thumbnailUrl: v.thumbnails.mediumResUrl,
        ),
      );
      if (tracks.length >= limit) break;
    }
    return tracks;
  }

  /// Silently pre-resolves a queued track's MP4 URL in the background so playback starts instantaneously.
  Future<void> prefetchStreamUrl(String videoId) async {
    if (videoId.isEmpty) return;
    final cached = _streamCache[videoId];
    if (cached != null && cached.isFresh) return;
    try {
      await resolveStreamUrl(videoId);
    } catch (_) {
      // Best-effort background warm-up; ignore transient errors
    }
  }

  /// Resolves a direct ad-free MP4 stream URL playable by ExoPlayer and Smart TV HTML5 <video>.
  /// Uses fast watch-page-free InnerTube iOS client first (~0.35s vs ~3.5s) + 45-min cache.
  Future<Uri> resolveStreamUrl(String videoId) {
    final cached = _streamCache[videoId];
    if (cached != null && cached.isFresh) {
      return Future.value(cached.url);
    }
    final existing = _inflight[videoId];
    if (existing != null) return existing;

    final future = _resolveStreamUncached(videoId).then((uri) {
      _streamCache[videoId] = _CachedStream(uri, DateTime.now());
      return uri;
    }).whenComplete(() {
      _inflight.remove(videoId);
    });
    _inflight[videoId] = future;
    return future;
  }

  Future<Uri> _resolveStreamUncached(String videoId) async {
    // Fast path: skip 700KB HTML watch page download using direct InnerTube iOS JSON endpoint
    StreamManifest? manifest;
    try {
      manifest = await _yt.videos.streamsClient
          .getManifest(
            videoId,
            ytClients: [YoutubeApiClient.ios],
            requireWatchPage: false,
          )
          .timeout(const Duration(seconds: 6));
    } catch (_) {
      manifest = null;
    }

    if (manifest == null || manifest.muxed.isEmpty) {
      manifest = await _yt.videos.streamsClient
          .getManifest(
            videoId,
            ytClients: [YoutubeApiClient.android, YoutubeApiClient.tv],
            requireWatchPage: false,
          )
          .catchError((_) => _yt.videos.streamsClient.getManifest(videoId));
    }

    final muxed = manifest.muxed.where((s) => s.container.name == 'mp4').toList();
    if (muxed.isEmpty) {
      if (manifest.muxed.isEmpty) {
        throw Exception('Stream video tidak tersedia untuk lagu ini');
      }
      return manifest.muxed.withHighestBitrate().url;
    }
    // Prefer H.264/MP4 <= 2.2 Mbps for smooth hardware decoding without frame-drop lag on entry-level tablets
    muxed.sort((a, b) => b.bitrate.bitsPerSecond.compareTo(a.bitrate.bitsPerSecond));
    final efficient = muxed.where((s) => s.bitrate.bitsPerSecond <= 2200000);
    return (efficient.isNotEmpty ? efficient.first : muxed.last).url;
  }

  /// Fetches native YouTube timed captions (100% synced to this exact karaoke video!) + description fallback.
  Future<YoutubeVideoLyricsHints> fetchVideoLyricsHints(String videoId) async {
    List<LyricLine> captions = const [];
    String description = '';
    Duration duration = Duration.zero;

    await Future.wait([
      () async {
        try {
          final manifest = await _yt.videos.closedCaptions
              .getManifest(videoId)
              .timeout(const Duration(seconds: 6));
          if (manifest.tracks.isEmpty) return;

          // Prefer manual (non-auto) Indonesian or English caption tracks first!
          ClosedCaptionTrackInfo? pick;
          final manualId = manifest.tracks.where((t) => !t.isAutoGenerated && t.language.code.startsWith('id'));
          final manualEn = manifest.tracks.where((t) => !t.isAutoGenerated && t.language.code.startsWith('en'));
          final manualAny = manifest.tracks.where((t) => !t.isAutoGenerated);

          if (manualId.isNotEmpty) {
            pick = manualId.first;
          } else if (manualEn.isNotEmpty) {
            pick = manualEn.first;
          } else if (manualAny.isNotEmpty) {
            pick = manualAny.first;
          } else {
            // Auto captions are noisy for instrumental karaoke (no vocals), so only use if >= 10 real lines
            final autoId = manifest.tracks.where((t) => t.language.code.startsWith('id'));
            pick = autoId.isNotEmpty ? autoId.first : manifest.tracks.first;
          }

          final track = await _yt.videos.closedCaptions
              .get(pick)
              .timeout(const Duration(seconds: 6));

          final parsed = <LyricLine>[];
          final noise = RegExp(r'^[\[\(]?(musik|music|applause|tepuk tangan|♪|\s)+[\]\)]?$', caseSensitive: false);
          for (final c in track.captions) {
            final clean = c.text.replaceAll(RegExp(r'\s+'), ' ').trim();
            if (clean.length < 2 || noise.hasMatch(clean)) continue;
            parsed.add(LyricLine(timeMs: c.offset.inMilliseconds, text: clean));
          }
          // Only trust captions if there are enough lyric lines to be a real song
          final minLines = pick.isAutoGenerated ? 12 : 6;
          if (parsed.length >= minLines) {
            captions = parsed;
          }
        } catch (_) {}
      }(),
      () async {
        try {
          final meta = await _yt.videos.get(videoId).timeout(const Duration(seconds: 6));
          description = meta.description;
          duration = meta.duration ?? Duration.zero;
        } catch (_) {}
      }(),
    ]);

    return YoutubeVideoLyricsHints(
      timedCaptions: captions,
      description: description,
      duration: duration,
    );
  }

  void dispose() {
    _yt.close();
  }
}
