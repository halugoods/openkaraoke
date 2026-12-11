import 'dart:convert';
import 'package:http/http.dart' as http;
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

class ResolvedVideoStream {
  final Uri url;
  final Map<String, String> headers;
  const ResolvedVideoStream(this.url, {this.headers = const {}});
}

class _CachedStream {
  final ResolvedVideoStream stream;
  final DateTime cachedAt;
  const _CachedStream(this.stream, this.cachedAt);
  bool get isFresh => DateTime.now().difference(cachedAt) < const Duration(minutes: 45);
}

/// Resilient YouTube search (InnerTube JSON + youtube_explode_dart + Worker edge fallback)
/// and multi-client ExoPlayer-friendly stream resolver with cache invalidation & auto-retry.
class YoutubeKaraokeService {
  final YoutubeExplode _yt = YoutubeExplode();
  final Map<String, _CachedStream> _streamCache = {};
  final Map<String, Future<ResolvedVideoStream>> _inflight = {};

  static const String _defaultEdgeSearchBase = 'https://nusa-qris.nusabyhalugoods.workers.dev';
  String edgeBaseUrl = _defaultEdgeSearchBase;

  Future<List<KaraokeTrack>> search(
    String rawQuery, {
    bool karaokeOnly = true,
    int limit = 18,
  }) async {
    final trimmed = rawQuery.trim();
    if (trimmed.isEmpty) return [];

    final hasKeyword = trimmed.toLowerCase().contains('karaoke');
    final query = (karaokeOnly && !hasKeyword) ? '$trimmed karaoke' : trimmed;

    // Tier 1: Direct InnerTube WEB JSON (fast, avoids HTML scraper breakage)
    try {
      final direct = await _searchInnerTubeWeb(query, limit: limit).timeout(const Duration(seconds: 6));
      if (direct.isNotEmpty) return direct;
    } catch (_) {}

    // Tier 2: youtube_explode_dart search client
    try {
      final results = await _yt.search.search(query).timeout(const Duration(seconds: 7));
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
      if (tracks.isNotEmpty) return tracks;
    } catch (_) {}

    // Tier 3: Cloudflare Worker edge search proxy (resilient when tablet ISP/IP is throttled)
    final edge = await _searchViaEdgeProxy(query, limit: limit);
    if (edge.isNotEmpty) return edge;

    throw Exception('Koneksi pencarian gagal. Periksa internet lalu coba lagi.');
  }

  Future<List<KaraokeTrack>> _searchInnerTubeWeb(String query, {int limit = 18}) async {
    final res = await http.post(
      Uri.parse('https://www.youtube.com/youtubei/v1/search?prettyPrint=false'),
      headers: const {
        'Content-Type': 'application/json',
        'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 Chrome/124.0.0.0 Safari/537.36',
      },
      body: jsonEncode({
        'context': {
          'client': {
            'clientName': 'WEB',
            'clientVersion': '2.20250101.00.00',
            'hl': 'id',
            'gl': 'ID',
          },
        },
        'query': query,
      }),
    );
    if (res.statusCode < 200 || res.statusCode >= 300) return const [];
    final data = jsonDecode(res.body) as Map<String, dynamic>;
    final contents = data['contents'] as Map?;
    final twoCol = contents?['twoColumnSearchResultsRenderer'] as Map?;
    final primary = twoCol?['primaryContents'] as Map?;
    final secList = primary?['sectionListRenderer'] as Map?;
    final sections = (secList?['contents'] as List?) ?? const [];

    final tracks = <KaraokeTrack>[];
    for (final sec in sections) {
      if (sec is! Map) continue;
      final itemSec = sec['itemSectionRenderer'] as Map?;
      final items = (itemSec?['contents'] as List?) ?? const [];
      for (final it in items) {
        if (it is! Map) continue;
        final v = it['videoRenderer'] as Map?;
        if (v == null) continue;
        final id = (v['videoId'] ?? '').toString().trim();
        if (id.isEmpty) continue;
        final durText = ((v['lengthText'] as Map?)?['simpleText'] ?? '').toString();
        final dur = _parseDurationText(durText);
        if (dur.inSeconds < 45 || dur.inMinutes > 18) continue;

        final runs = ((v['title'] as Map?)?['runs'] as List?) ?? const [];
        final title = runs.whereType<Map>().map((r) => (r['text'] ?? '').toString()).join();
        final ownerRuns = ((v['ownerText'] as Map?)?['runs'] as List?) ?? const [];
        final channel = ownerRuns.whereType<Map>().map((r) => (r['text'] ?? '').toString()).join();
        final thumbs = ((v['thumbnail'] as Map?)?['thumbnails'] as List?) ?? const [];
        final thumb = thumbs.whereType<Map>().isNotEmpty
            ? (thumbs.whereType<Map>().last['url'] ?? '').toString()
            : 'https://i.ytimg.com/vi/$id/mqdefault.jpg';

        tracks.add(
          KaraokeTrack(
            id: id,
            title: title.isEmpty ? 'Karaoke Track' : title,
            channel: channel.isEmpty ? 'YouTube' : channel,
            duration: dur,
            thumbnailUrl: thumb,
          ),
        );
        if (tracks.length >= limit) return tracks;
      }
    }
    return tracks;
  }

  Future<List<KaraokeTrack>> _searchViaEdgeProxy(String query, {int limit = 18}) async {
    final base = edgeBaseUrl.trim().replaceAll(RegExp(r'/$'), '');
    if (base.isEmpty) return const [];
    try {
      final res = await http
          .get(Uri.parse('$base/api/lyrics/guest/search?q=${Uri.encodeQueryComponent(query)}'))
          .timeout(const Duration(seconds: 7));
      if (res.statusCode < 200 || res.statusCode >= 300) return const [];
      final data = jsonDecode(res.body) as Map<String, dynamic>;
      final raw = (data['tracks'] as List?) ?? const [];
      return raw.whereType<Map>().take(limit).map((m) {
        final sec = (m['durationSec'] as num? ?? 210).toInt();
        return KaraokeTrack(
          id: (m['id'] ?? '').toString(),
          title: (m['title'] ?? 'Karaoke Track').toString(),
          channel: (m['channel'] ?? 'Karaoke').toString(),
          duration: Duration(seconds: sec),
          thumbnailUrl: (m['thumbnailUrl'] ?? '').toString(),
        );
      }).where((t) => t.id.isNotEmpty).toList();
    } catch (_) {
      return const [];
    }
  }

  static Duration _parseDurationText(String text) {
    final parts = text.split(':').map((s) => int.tryParse(s.trim())).toList();
    if (parts.any((p) => p == null)) return Duration.zero;
    if (parts.length == 2) return Duration(minutes: parts[0]!, seconds: parts[1]!);
    if (parts.length == 3) return Duration(hours: parts[0]!, minutes: parts[1]!, seconds: parts[2]!);
    return Duration.zero;
  }

  void invalidateStreamCache(String videoId) {
    _streamCache.remove(videoId);
    _inflight.remove(videoId);
  }

  /// Silently pre-resolves a queued track's MP4 URL in the background so playback starts instantaneously.
  Future<void> prefetchStreamUrl(String videoId) async {
    if (videoId.isEmpty) return;
    final cached = _streamCache[videoId];
    if (cached != null && cached.isFresh) return;
    try {
      await resolveStream(videoId);
    } catch (_) {}
  }

  Future<Uri> resolveStreamUrl(String videoId, {bool forceRefresh = false}) async {
    final r = await resolveStream(videoId, forceRefresh: forceRefresh);
    return r.url;
  }

  /// Resolves a playable MP4 stream URL + compatible User-Agent header with multi-client fallback.
  Future<ResolvedVideoStream> resolveStream(
    String videoId, {
    bool forceRefresh = false,
    int clientTier = 0,
  }) {
    if (!forceRefresh && clientTier == 0) {
      final cached = _streamCache[videoId];
      if (cached != null && cached.isFresh) {
        return Future.value(cached.stream);
      }
      final existing = _inflight[videoId];
      if (existing != null) return existing;
    } else {
      _streamCache.remove(videoId);
    }

    final future = _resolveStreamUncached(videoId, startTier: clientTier).then((stream) {
      _streamCache[videoId] = _CachedStream(stream, DateTime.now());
      return stream;
    }).whenComplete(() {
      _inflight.remove(videoId);
    });
    if (clientTier == 0) _inflight[videoId] = future;
    return future;
  }

  Future<ResolvedVideoStream> _resolveStreamUncached(String videoId, {int startTier = 0}) async {
    final clientTiers = <List<YoutubeApiClient>>[
      [YoutubeApiClient.androidVr, YoutubeApiClient.android],
      [YoutubeApiClient.tv],
      [YoutubeApiClient.mweb, YoutubeApiClient.safari],
      [YoutubeApiClient.ios],
    ];

    StreamManifest? manifest;
    for (int i = startTier; i < clientTiers.length; i++) {
      try {
        final m = await _yt.videos.streamsClient
            .getManifest(
              videoId,
              ytClients: clientTiers[i],
              requireWatchPage: false,
            )
            .timeout(const Duration(seconds: 6));
        if (m.muxed.isNotEmpty) {
          manifest = m;
          break;
        }
      } catch (_) {}
    }

    manifest ??= await _yt.videos.streamsClient.getManifest(videoId).timeout(const Duration(seconds: 8));

    final muxed = manifest.muxed.where((s) => s.container.name == 'mp4').toList();
    if (muxed.isEmpty) {
      if (manifest.muxed.isEmpty) {
        throw Exception('Stream video tidak tersedia untuk lagu ini');
      }
      return ResolvedVideoStream(manifest.muxed.withHighestBitrate().url);
    }
    // Prefer H.264/MP4 <= 2.2 Mbps for smooth hardware decoding without frame-drop lag on entry-level tablets
    muxed.sort((a, b) => b.bitrate.bitsPerSecond.compareTo(a.bitrate.bitsPerSecond));
    final efficient = muxed.where((s) => s.bitrate.bitsPerSecond <= 2200000);
    final chosen = efficient.isNotEmpty ? efficient.first : muxed.last;
    return ResolvedVideoStream(
      chosen.url,
      headers: const {
        'User-Agent': 'com.google.android.youtube/19.29.37 (Linux; U; Android 11) gzip',
      },
    );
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
