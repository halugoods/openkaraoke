import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:http/http.dart' as http;
import 'package:youtube_explode_dart/youtube_explode_dart.dart';
import 'lyrics_service.dart';
import 'po_token_service.dart';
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
  final bool isDash;
  final bool isHls;
  const ResolvedVideoStream(
    this.url, {
    this.headers = const {},
    this.isDash = false,
    this.isHls = false,
  });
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
  final PoTokenService poTokenService = PoTokenService();
  final Map<String, _CachedStream> _streamCache = {};
  final Map<String, Future<ResolvedVideoStream>> _inflight = {};
  final Map<String, String> _mpdCache = {};
  HttpServer? _dashServer;
  int? _dashPort;

  String _visionOsVisitorData = '';
  String _visionOsApiKey = '';
  DateTime? _visionOsSessionAt;

  static const String _visionOsUa =
      'com.google.ios.youtube/20.10.4 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)';

  void warmUpPoToken() {
    unawaited(poTokenService.getOrMintToken().catchError((_) => null));
  }

  static const String _defaultEdgeSearchBase = 'https://nusa-qris.nusabyhalugoods.workers.dev';
  String edgeBaseUrl = _defaultEdgeSearchBase;
  bool lowEndDeviceMode = false;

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
    _mpdCache.remove(videoId);
  }

  Future<int> _ensureDashServerPort() async {
    if (_dashPort != null && _dashServer != null) return _dashPort!;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _dashServer = server;
    _dashPort = server.port;
    server.listen((req) async {
      final path = req.uri.path;
      if (path.startsWith('/dash/') && path.endsWith('.mpd')) {
        final vid = path.substring(6, path.length - 4);
        final xml = _mpdCache[vid];
        if (xml != null) {
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.contentType = ContentType('application', 'dash+xml', charset: 'utf-8');
          req.response.headers.set('Cache-Control', 'no-store');
          req.response.write(xml);
          await req.response.close();
          return;
        }
      }
      req.response.statusCode = HttpStatus.notFound;
      await req.response.close();
    });
    return server.port;
  }

  static String _xmlEscape(String s) => s
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;');

  static String _extractCodecs(String mimeType, String fallback) {
    final m = RegExp(r'codecs="([^"]+)"').firstMatch(mimeType);
    return m?.group(1) ?? fallback;
  }

  static String _appendPotIfNeeded(String rawUrl, String? poToken) {
    if (poToken == null || poToken.isEmpty || rawUrl.isEmpty) return rawUrl;
    if (rawUrl.contains('pot=')) return rawUrl;
    final sep = rawUrl.contains('?') ? '&' : '?';
    return '$rawUrl${sep}pot=${Uri.encodeQueryComponent(poToken)}';
  }

  static String _extractBaseMime(String mimeType, String fallback) {
    final base = mimeType.split(';').first.trim();
    return base.isNotEmpty ? base : fallback;
  }

  /// Builds a standard MPEG-DASH MPD manifest combining YouTube video (MP4/WebM) + audio (M4A/Opus)
  /// so Android ExoPlayer plays both streams hardware-synced with 0% ads.
  static String buildDashMpd({
    required Map<String, dynamic> videoFmt,
    required Map<String, dynamic> audioFmt,
    required int durationMs,
    String? poToken,
  }) {
    final durSec = (durationMs > 0 ? durationMs : 210000) / 1000.0;
    final vUrl = _xmlEscape(_appendPotIfNeeded((videoFmt['url'] ?? '').toString(), poToken));
    final aUrl = _xmlEscape(_appendPotIfNeeded((audioFmt['url'] ?? '').toString(), poToken));
    final vMimeRaw = (videoFmt['mimeType'] ?? '').toString();
    final aMimeRaw = (audioFmt['mimeType'] ?? '').toString();
    final vMime = _xmlEscape(_extractBaseMime(vMimeRaw, 'video/mp4'));
    final aMime = _xmlEscape(_extractBaseMime(aMimeRaw, 'audio/mp4'));
    final vCodec = _xmlEscape(_extractCodecs(vMimeRaw, vMime.contains('webm') ? 'vp9' : 'avc1.4d401f'));
    final aCodec = _xmlEscape(_extractCodecs(aMimeRaw, aMime.contains('webm') ? 'opus' : 'mp4a.40.2'));
    final vBitrate = (videoFmt['bitrate'] as num? ?? 800000).toInt();
    final aBitrate = (audioFmt['bitrate'] as num? ?? 128000).toInt();
    final vW = (videoFmt['width'] as num? ?? 640).toInt();
    final vH = (videoFmt['height'] as num? ?? 360).toInt();
    final vInit = videoFmt['initRange'] as Map? ?? const {};
    final vIdx = videoFmt['indexRange'] as Map? ?? const {};
    final aInit = audioFmt['initRange'] as Map? ?? const {};
    final aIdx = audioFmt['indexRange'] as Map? ?? const {};
    final aRate = (audioFmt['audioSampleRate'] ?? '44100').toString();

    return '''<?xml version="1.0" encoding="UTF-8"?>
<MPD xmlns="urn:mpeg:dash:schema:mpd:2011" profiles="urn:mpeg:dash:profile:isoff-on-demand:2011" type="static" mediaPresentationDuration="PT${durSec.toStringAsFixed(3)}S" minBufferTime="PT3.0S">
  <Period>
    <AdaptationSet mimeType="$vMime" codecs="$vCodec" subsegmentAlignment="true">
      <Representation id="${videoFmt['itag'] ?? '135'}" bandwidth="$vBitrate" width="$vW" height="$vH">
        <BaseURL>$vUrl</BaseURL>
        <SegmentBase indexRange="${vIdx['start'] ?? 0}-${vIdx['end'] ?? 1200}">
          <Initialization range="${vInit['start'] ?? 0}-${vInit['end'] ?? 700}"/>
        </SegmentBase>
      </Representation>
    </AdaptationSet>
    <AdaptationSet mimeType="$aMime" codecs="$aCodec" subsegmentAlignment="true">
      <Representation id="${audioFmt['itag'] ?? '140'}" bandwidth="$aBitrate" audioSamplingRate="$aRate">
        <BaseURL>$aUrl</BaseURL>
        <SegmentBase indexRange="${aIdx['start'] ?? 0}-${aIdx['end'] ?? 1000}">
          <Initialization range="${aInit['start'] ?? 0}-${aInit['end'] ?? 700}"/>
        </SegmentBase>
      </Representation>
    </AdaptationSet>
  </Period>
</MPD>''';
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

  Future<ResolvedVideoStream?> _resolveDirectInnerTube(
    String videoId,
    YoutubeApiClient client, {
    YouTubePoToken? token,
  }) async {
    final payload = jsonDecode(jsonEncode(client.payload)) as Map<String, dynamic>;
    payload['videoId'] = videoId;
    payload['contentCheckOk'] = true;
    payload['racyCheckOk'] = true;
    if (token != null && token.poToken.isNotEmpty) {
      if (token.visitorData.isNotEmpty) {
        final ctxClient = (payload['context'] as Map<String, dynamic>?)?['client'] as Map<String, dynamic>?;
        if (ctxClient != null) ctxClient['visitorData'] = token.visitorData;
      }
      payload['serviceIntegrityDimensions'] = {'poToken': token.poToken};
    }
    final ua = client.payload['context']?['client']?['userAgent'] as String?;
    final headers = ua != null && ua.isNotEmpty ? {'User-Agent': ua} : const <String, String>{};

    final res = await http
        .post(
          Uri.parse(client.apiUrl),
          headers: {
            'Content-Type': 'application/json',
            ...headers,
          },
          body: jsonEncode(payload),
        )
        .timeout(const Duration(seconds: 6));
    if (res.statusCode < 200 || res.statusCode >= 300) return null;

    final data = jsonDecode(res.body) as Map<String, dynamic>;
    final status = ((data['playabilityStatus'] as Map?)?['status'] ?? '').toString();
    if (status != 'OK') return null;

    final sd = data['streamingData'] as Map<String, dynamic>?;
    if (sd == null) return null;

    // 1. Direct muxed MP4 if present
    final formats = ((sd['formats'] as List?) ?? const [])
        .whereType<Map<String, dynamic>>()
        .where((f) => f['url'] != null && (f['mimeType'] ?? '').toString().contains('video/mp4'))
        .toList();
    if (formats.isNotEmpty) {
      formats.sort((a, b) => ((b['bitrate'] as num?) ?? 0).compareTo((a['bitrate'] as num?) ?? 0));
      final efficient = formats.where((f) => ((f['bitrate'] as num?) ?? 0) <= 2200000);
      final chosen = efficient.isNotEmpty ? efficient.first : formats.last;
      return ResolvedVideoStream(
        Uri.parse(_appendPotIfNeeded(chosen['url'].toString(), token?.poToken)),
        headers: headers,
      );
    }

    // 2. Direct HLS manifest if present
    final hls = sd['hlsManifestUrl'] as String?;
    if (hls != null && hls.isNotEmpty) {
      return ResolvedVideoStream(Uri.parse(_appendPotIfNeeded(hls, token?.poToken)), headers: headers);
    }

    // 3. Adaptive DASH (H.264 MP4 video + M4A audio served via local loopback MPD)
    final adaptive = ((sd['adaptiveFormats'] as List?) ?? const []).whereType<Map<String, dynamic>>().toList();
    final h264 = adaptive
        .where(
          (f) =>
              f['url'] != null &&
              f['initRange'] is Map &&
              f['indexRange'] is Map &&
              (f['mimeType'] ?? '').toString().contains('video/mp4') &&
              (f['mimeType'] ?? '').toString().contains('avc1'),
        )
        .toList();
    final m4a = adaptive
        .where(
          (f) =>
              f['url'] != null &&
              f['initRange'] is Map &&
              f['indexRange'] is Map &&
              (f['mimeType'] ?? '').toString().contains('audio/mp4'),
        )
        .toList();

    if (h264.isNotEmpty && m4a.isNotEmpty) {
      final maxH = lowEndDeviceMode ? 480 : 720;
      final maxBr = lowEndDeviceMode ? 1050000 : 2200000;
      // Pick best H.264 within device tier for smooth tablet hardware decoding
      h264.sort((a, b) => ((b['bitrate'] as num?) ?? 0).compareTo((a['bitrate'] as num?) ?? 0));
      final smooth = h264.where((f) => ((f['height'] as num?) ?? 0) <= maxH && ((f['bitrate'] as num?) ?? 0) <= maxBr);
      final chosenVideo = smooth.isNotEmpty ? smooth.first : h264.last;

      m4a.sort((a, b) => ((b['bitrate'] as num?) ?? 0).compareTo((a['bitrate'] as num?) ?? 0));
      final chosenAudio = m4a.first;

      final vDur = int.tryParse((chosenVideo['approxDurationMs'] ?? '0').toString()) ?? 0;
      final aDur = int.tryParse((chosenAudio['approxDurationMs'] ?? '0').toString()) ?? 0;
      final metaSec = int.tryParse(((data['videoDetails'] as Map?)?['lengthSeconds'] ?? '0').toString()) ?? 0;
      final durMs = [vDur, aDur, metaSec * 1000, 210000].reduce((a, b) => a > b ? a : b);
      final mpd = buildDashMpd(
        videoFmt: chosenVideo,
        audioFmt: chosenAudio,
        durationMs: durMs,
        poToken: token?.poToken,
      );
      _mpdCache[videoId] = mpd;
      final port = await _ensureDashServerPort();
      return ResolvedVideoStream(
        Uri.parse('http://127.0.0.1:$port/dash/$videoId.mpd'),
        headers: headers,
        isDash: true,
      );
    }

    return null;
  }

  Future<({String visitorData, String apiKey})> _ensureVisionOsSession(
    String seedVideoId, {
    bool forceRefresh = false,
  }) async {
    final fresh = !forceRefresh &&
        _visionOsVisitorData.isNotEmpty &&
        _visionOsApiKey.isNotEmpty &&
        _visionOsSessionAt != null &&
        DateTime.now().difference(_visionOsSessionAt!) < const Duration(hours: 3);
    if (fresh) {
      return (visitorData: _visionOsVisitorData, apiKey: _visionOsApiKey);
    }
    final watch = await http.get(
      Uri.parse('https://www.youtube.com/watch?v=$seedVideoId'),
      headers: const {
        'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 Chrome/126.0.0.0 Safari/537.36',
      },
    ).timeout(const Duration(seconds: 7));
    final vd = RegExp(r'"VISITOR_DATA":"([^"]+)"').firstMatch(watch.body)?.group(1) ?? '';
    final key = RegExp(r'"INNERTUBE_API_KEY":"([^"]+)"').firstMatch(watch.body)?.group(1) ?? '';
    if (vd.isNotEmpty && key.isNotEmpty) {
      _visionOsVisitorData = vd;
      _visionOsApiKey = key;
      _visionOsSessionAt = DateTime.now();
    }
    return (visitorData: vd, apiKey: key);
  }

  /// Resolves a lightweight audio-only M4A stream (single HTTP stream, zero video decoding)
  /// specifically for Café BGM background playback.
  Future<ResolvedVideoStream> resolveAudioOnlyStream(String videoId, {bool forceRefresh = false}) async {
    try {
      final audio = await _resolveVisionOs(videoId, forceRefresh: forceRefresh, audioOnly: true);
      if (audio != null) return audio;
    } catch (_) {}
    return resolveStream(videoId, forceRefresh: forceRefresh);
  }

  Future<ResolvedVideoStream?> _resolveVisionOs(
    String videoId, {
    bool forceRefresh = false,
    bool audioOnly = false,
  }) async {
    final sess = await _ensureVisionOsSession(videoId, forceRefresh: forceRefresh);
    if (sess.apiKey.isEmpty) return null;

    final headers = <String, String>{
      'User-Agent': _visionOsUa,
    };
    final res = await http
        .post(
          Uri.parse('https://www.youtube.com/youtubei/v1/player?key=${sess.apiKey}&prettyPrint=false'),
          headers: {
            'Content-Type': 'application/json',
            'User-Agent': _visionOsUa,
            'X-YouTube-Client-Name': '101',
            'X-YouTube-Client-Version': '0.1',
            if (sess.visitorData.isNotEmpty) 'X-Goog-Visitor-Id': sess.visitorData,
          },
          body: jsonEncode({
            'context': {
              'client': {
                'clientName': 'VISIONOS',
                'clientVersion': '0.1',
                'deviceMake': 'Apple',
                'deviceModel': 'RealityDevice14,1',
                'osName': 'visionOS',
                'osVersion': '2.0',
                'hl': 'en',
                'gl': 'US',
                if (sess.visitorData.isNotEmpty) 'visitorData': sess.visitorData,
                'utcOffsetMinutes': 0,
              },
            },
            'videoId': videoId,
            'contentCheckOk': true,
            'racyCheckOk': true,
          }),
        )
        .timeout(const Duration(seconds: 7));
    if (res.statusCode < 200 || res.statusCode >= 300) return null;

    final data = jsonDecode(res.body) as Map<String, dynamic>;
    final status = ((data['playabilityStatus'] as Map?)?['status'] ?? '').toString();
    if (status != 'OK') return null;

    final sd = data['streamingData'] as Map<String, dynamic>?;
    if (sd == null) return null;

    final adaptive = ((sd['adaptiveFormats'] as List?) ?? const []).whereType<Map<String, dynamic>>().toList();
    final h264 = adaptive
        .where(
          (f) =>
              f['url'] != null &&
              f['initRange'] is Map &&
              f['indexRange'] is Map &&
              (f['mimeType'] ?? '').toString().contains('video/mp4') &&
              (f['mimeType'] ?? '').toString().contains('avc1'),
        )
        .toList();
    final m4a = adaptive
        .where(
          (f) =>
              f['url'] != null &&
              f['initRange'] is Map &&
              f['indexRange'] is Map &&
              (f['mimeType'] ?? '').toString().contains('audio/mp4'),
        )
        .toList();

    if (audioOnly && m4a.isNotEmpty) {
      m4a.sort((a, b) => ((b['bitrate'] as num?) ?? 0).compareTo((a['bitrate'] as num?) ?? 0));
      final chosenAudio = m4a.first;
      return ResolvedVideoStream(Uri.parse(chosenAudio['url'].toString()), headers: headers);
    }

    if (h264.isNotEmpty && m4a.isNotEmpty) {
      final maxH = lowEndDeviceMode ? 480 : 720;
      final maxBr = lowEndDeviceMode ? 1050000 : 2200000;
      h264.sort((a, b) => ((b['bitrate'] as num?) ?? 0).compareTo((a['bitrate'] as num?) ?? 0));
      final smooth = h264.where((f) => ((f['height'] as num?) ?? 0) <= maxH && ((f['bitrate'] as num?) ?? 0) <= maxBr);
      final chosenVideo = smooth.isNotEmpty ? smooth.first : h264.last;

      m4a.sort((a, b) => ((b['bitrate'] as num?) ?? 0).compareTo((a['bitrate'] as num?) ?? 0));
      final chosenAudio = m4a.first;

      final vDur = int.tryParse((chosenVideo['approxDurationMs'] ?? '0').toString()) ?? 0;
      final aDur = int.tryParse((chosenAudio['approxDurationMs'] ?? '0').toString()) ?? 0;
      final metaSec = int.tryParse(((data['videoDetails'] as Map?)?['lengthSeconds'] ?? '0').toString()) ?? 0;
      final durMs = [vDur, aDur, metaSec * 1000, 210000].reduce((a, b) => a > b ? a : b);

      final mpd = buildDashMpd(videoFmt: chosenVideo, audioFmt: chosenAudio, durationMs: durMs);
      _mpdCache[videoId] = mpd;
      final port = await _ensureDashServerPort();
      return ResolvedVideoStream(
        Uri.parse('http://127.0.0.1:$port/dash/$videoId.mpd'),
        headers: headers,
        isDash: true,
      );
    }

    final hls = sd['hlsManifestUrl'] as String?;
    if (hls != null && hls.isNotEmpty) {
      return ResolvedVideoStream(Uri.parse(hls), headers: headers, isHls: true);
    }

    return null;
  }

  Future<ResolvedVideoStream> _resolveStreamUncached(String videoId, {int startTier = 0}) async {
    // 1. Primary path: VISIONOS InnerTube + visitorData (verified 5/5 HTTP 206 past 50%/75%, 0% ads)
    try {
      final vision = await _resolveVisionOs(videoId, forceRefresh: startTier > 0);
      if (vision != null) return vision;
    } catch (_) {}

    // 2. Fallback: direct InnerTube androidSdkless -> ios
    if (startTier == 0) {
      for (final client in [YoutubeApiClient.androidSdkless, YoutubeApiClient.ios]) {
        try {
          final direct = await _resolveDirectInnerTube(videoId, client);
          if (direct != null) return direct;
        } catch (_) {}
      }
    }

    final clientTiers = <List<YoutubeApiClient>>[
      [YoutubeApiClient.androidVr],
      [YoutubeApiClient.tv],
    ];

    StreamManifest? manifest;
    for (int i = (startTier > 0 ? startTier - 1 : 0); i < clientTiers.length; i++) {
      try {
        final m = await _yt.videos.streamsClient
            .getManifest(
              videoId,
              ytClients: clientTiers[i],
              requireWatchPage: i > 0,
            )
            .timeout(const Duration(seconds: 5));
        if (m.muxed.isNotEmpty || m.hls.isNotEmpty) {
          manifest = m;
          break;
        }
      } catch (_) {}
    }

    manifest ??= await _yt.videos.streamsClient.getManifest(videoId).timeout(const Duration(seconds: 6));

    final muxed = manifest.muxed.where((s) => s.container.name == 'mp4').toList();
    if (muxed.isNotEmpty) {
      muxed.sort((a, b) => b.bitrate.bitsPerSecond.compareTo(a.bitrate.bitsPerSecond));
      final efficient = muxed.where((s) => s.bitrate.bitsPerSecond <= 2200000);
      final chosen = efficient.isNotEmpty ? efficient.first : muxed.last;
      return ResolvedVideoStream(chosen.url);
    }

    if (manifest.muxed.isNotEmpty) {
      return ResolvedVideoStream(manifest.muxed.withHighestBitrate().url);
    }

    if (manifest.hls.isNotEmpty) {
      return ResolvedVideoStream(manifest.hls.withHighestBitrate().url);
    }

    throw Exception('Stream video tidak tersedia untuk lagu ini');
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
    _dashServer?.close(force: true);
    _dashServer = null;
    poTokenService.dispose();
    _yt.close();
  }
}
