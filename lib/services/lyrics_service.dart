import 'dart:convert';
import 'package:http/http.dart' as http;

class LyricLine {
  final int timeMs;
  final String text;

  const LyricLine({required this.timeMs, required this.text});

  Map<String, dynamic> toJson() => {'timeMs': timeMs, 'text': text};
}

class LyricsResult {
  final List<LyricLine> syncedLines;
  final String plainLyrics;
  final String source; // 'youtube_cc' | 'lrclib' | 'netease' | 'lyrics_ovh' | 'youtube_desc' | 'none'
  final bool hasRealSync;
  final bool isAutoTimed;
  final int initialOffsetMs;
  final bool offsetWasLearned;

  const LyricsResult({
    this.syncedLines = const [],
    this.plainLyrics = '',
    this.source = 'none',
    this.hasRealSync = false,
    this.isAutoTimed = false,
    this.initialOffsetMs = 0,
    this.offsetWasLearned = false,
  });

  bool get hasSynced => syncedLines.isNotEmpty;
  bool get hasAny => syncedLines.isNotEmpty || plainLyrics.trim().isNotEmpty;
}

/// 4-Tier Bulletproof Lyrics Engine:
///  Tier 1: YouTube native timed closed captions (100% synced to the exact karaoke video!)
///  Tier 2: LRCLIB multi-query (cleaned title + split artist/track + duration matching)
///  Tier 3: Lyrics.ovh public fallback + YouTube description lyric extractor
///  Tier 4: Smart proportional auto-timing for plain lyrics so EVERY found song scrolls live!
class LyricsService {
  static final _bracketNoise = RegExp(r'(\[[^\]]*\]|\([^)]*\))');
  static final _wordNoise = RegExp(
    r'\b(karaoke|lirik|lyrics|lyric|no vocal|tanpa vokal|minus one|minusone|official music video|official video|official audio|official lyric video|official|music video|musik video|video klip|mv|clip|hd|4k|full hd|piano|akustik|acoustic|gitar|guitar|organ|koplo|dangdut|remix|jazz|rock|pop|cover|version|versi|nada pria|nada wanita|nada cowok|nada cewek|nada tinggi|nada rendah|nada asli|nada original|original|ori|key|instrumental|instrument|backing track|full|teks|text|live|feat|ft|by|with)\b',
    caseSensitive: false,
  );

  static String cleanYoutubeTitle(String rawTitle) {
    var s = rawTitle.replaceAll(_bracketNoise, ' ');
    s = s.replaceAll(RegExp(r'[–—]'), ' - ');
    s = s.replaceAll(_wordNoise, ' ');
    s = s.replaceAll(RegExp(r'[+\-]\d+\b'), ' '); // strip +2 / -1 key shift
    s = s.replaceAll(RegExp(r'[|•·/\\,;_~*#]+'), ' ');
    s = s.replaceAll(RegExp(r'\s+-\s+'), ' - ');
    s = s.replaceAll(RegExp(r'\s+'), ' ').trim();
    s = s.replaceAll(RegExp(r'^[-–—\s]+|[-–—\s]+$'), '');
    return s;
  }

  /// Splits `"Artist - Title"` or `"Title - Artist"` cleanly into pairs to try.
  static List<(String a, String b)> extractPairs(String cleaned) {
    final pairs = <(String, String)>[];
    if (cleaned.contains(' - ')) {
      final parts = cleaned
          .split(' - ')
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toList();
      if (parts.length >= 2) {
        pairs.add((parts[0], parts[1]));
        pairs.add((parts[1], parts[0]));
      }
    }
    return pairs;
  }

  static List<LyricLine> parseLrc(String lrc) {
    final lines = <LyricLine>[];
    final tagRegex = RegExp(r'\[(\d{1,2}):(\d{2})(?:\.(\d{1,3}))?\]');
    for (final rawLine in lrc.split(RegExp(r'\r?\n'))) {
      final matches = tagRegex.allMatches(rawLine).toList();
      if (matches.isEmpty) continue;
      final text = rawLine.replaceAll(tagRegex, '').trim();
      if (text.isEmpty) continue;
      for (final m in matches) {
        final min = int.parse(m.group(1)!);
        final sec = int.parse(m.group(2)!);
        final fracRaw = m.group(3) ?? '0';
        final ms = fracRaw.length == 2
            ? int.parse(fracRaw) * 10
            : fracRaw.length == 1
                ? int.parse(fracRaw) * 100
                : int.parse(fracRaw.padRight(3, '0').substring(0, 3));
        lines.add(LyricLine(timeMs: (min * 60 + sec) * 1000 + ms, text: text));
      }
    }
    lines.sort((a, b) => a.timeMs.compareTo(b.timeMs));
    return lines;
  }

  /// Converts plain lyrics into smoothly timed lines across 10%..88% of song duration.
  static List<LyricLine> synthesizeTimedLines(String plainLyrics, Duration duration) {
    final rawLines = plainLyrics
        .split(RegExp(r'\r?\n'))
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty && !RegExp(r'^\[.*\]$').hasMatch(e))
        .toList();
    if (rawLines.isEmpty) return const [];

    final totalMs = duration.inMilliseconds > 30000 ? duration.inMilliseconds : 210000;
    final startMs = (totalMs * 0.10).round();
    final spanMs = (totalMs * 0.78).round();
    final totalWeight = rawLines.fold<int>(0, (sum, l) => sum + l.length.clamp(8, 80));

    final result = <LyricLine>[];
    int accWeight = 0;
    for (final line in rawLines) {
      final t = startMs + ((accWeight / totalWeight) * spanMs).round();
      result.add(LyricLine(timeMs: t, text: line));
      accWeight += line.length.clamp(8, 80);
    }
    return result;
  }

  /// Extracts lyrics from Indonesian karaoke YouTube video descriptions when external DBs miss.
  static String extractLyricsFromDescription(String description) {
    if (description.trim().length < 80) return '';
    final badLine = RegExp(
      r'(https?://|www\.|@|#|subscribe|instagram|tiktok|facebook|whatsapp|youtube|copyright|credit|pencipta|arranger|chord|transpose|karaoke|download|email|business|contact|donasi|saweria|support|playlist|terima kasih|jangan lupa|like|comment|share|aktifkan lonceng)',
      caseSensitive: false,
    );
    final lines = description.split(RegExp(r'\r?\n'));
    final kept = <String>[];
    for (final raw in lines) {
      final line = raw.trim();
      if (line.isEmpty) continue;
      if (badLine.hasMatch(line)) continue;
      if (line.length < 4 || line.length > 95) continue;
      if (RegExp(r'^\d{1,2}:\d{2}').hasMatch(line)) continue;
      if (RegExp(r'^[=\-_~*•·]+$').hasMatch(line)) continue;
      kept.add(line);
    }
    // Need at least 8 lyric-like lines to be confident it's actually song lyrics
    if (kept.length < 8) return '';
    return kept.take(90).join('\n');
  }

  Future<LyricsResult> fetchLyrics(
    String rawTitle,
    String channel, {
    Duration videoDuration = Duration.zero,
    List<LyricLine> youtubeCaptions = const [],
    String youtubeDescription = '',
    String workerUrl = '',
    String storeKey = '',
    String videoId = '',
  }) async {
    // ── TIER 1: YouTube Native Timed Captions (0ms drift, 100% locked to this video!) ──
    if (youtubeCaptions.length >= 6) {
      return LyricsResult(
        syncedLines: youtubeCaptions,
        plainLyrics: youtubeCaptions.map((e) => e.text).join('\n'),
        source: 'youtube_cc',
        hasRealSync: true,
        isAutoTimed: false,
        initialOffsetMs: 0,
      );
    }

    final cleaned = cleanYoutubeTitle(rawTitle);
    final pairs = extractPairs(cleaned);

    // ── TIER 2: Edge Multi-Source Lookup (LRCLIB + NetEase + Lyrics.ovh + Auto-Learn Offset!) ──
    if (workerUrl.isNotEmpty && cleaned.isNotEmpty) {
      final edgeHit = await _lookupViaWorker(
        workerUrl: workerUrl,
        storeKey: storeKey,
        videoId: videoId,
        cleaned: cleaned,
        artist: pairs.isNotEmpty ? pairs.first.$1 : '',
        title: pairs.isNotEmpty ? pairs.first.$2 : cleaned,
        videoDuration: videoDuration,
      );
      if (edgeHit != null && edgeHit.hasAny) {
        return edgeHit;
      }
    }

    // ── TIER 3A: Direct LRCLIB Smart Multi-Query Fallback ──
    final lrcHit = await _searchLrclib(cleaned, pairs, videoDuration);
    if (lrcHit != null && lrcHit.hasAny) {
      return lrcHit;
    }

    // ── TIER 3B: Lyrics.ovh Free Public API Fallback ──
    for (final (artist, title) in pairs) {
      final ovh = await _fetchLyricsOvh(artist, title);
      if (ovh.isNotEmpty) {
        return LyricsResult(
          syncedLines: synthesizeTimedLines(ovh, videoDuration),
          plainLyrics: ovh,
          source: 'lyrics_ovh',
          hasRealSync: false,
          isAutoTimed: true,
        );
      }
    }

    // ── TIER 3C: YouTube Description Lyrics Extractor (great for rare Indo koplo/dangdut!) ──
    final fromDesc = extractLyricsFromDescription(youtubeDescription);
    if (fromDesc.isNotEmpty) {
      return LyricsResult(
        syncedLines: synthesizeTimedLines(fromDesc, videoDuration),
        plainLyrics: fromDesc,
        source: 'youtube_desc',
        hasRealSync: false,
        isAutoTimed: true,
      );
    }

    return const LyricsResult();
  }

  Future<LyricsResult?> _lookupViaWorker({
    required String workerUrl,
    required String storeKey,
    required String videoId,
    required String cleaned,
    required String artist,
    required String title,
    required Duration videoDuration,
  }) async {
    try {
      final base = workerUrl.trim().replaceAll(RegExp(r'/$'), '');
      final uri = Uri.parse('$base/api/lyrics/lookup').replace(
        queryParameters: {
          'q': cleaned,
          if (artist.isNotEmpty) 'artist': artist,
          if (title.isNotEmpty) 'title': title,
          if (videoDuration.inSeconds > 0) 'duration': '${videoDuration.inSeconds}',
          if (videoId.isNotEmpty) 'videoId': videoId,
          if (storeKey.isNotEmpty) 'storeKey': storeKey,
        },
      );
      final res = await http
          .get(uri, headers: {'User-Agent': 'OpenKaraoke/2.1'})
          .timeout(const Duration(seconds: 7));
      if (res.statusCode != 200) return null;
      final d = jsonDecode(res.body) as Map<String, dynamic>;
      final rawSynced = (d['syncedLines'] as List<dynamic>? ?? const []);
      final plain = (d['plainLyrics'] as String? ?? '').trim();
      final hasRealSync = d['hasRealSync'] == true && rawSynced.isNotEmpty;
      final learned = (d['learnedOffsetMs'] as num?)?.toInt();
      final suggested = (d['suggestedOffsetMs'] as num? ?? 0).toInt();

      final lines = rawSynced
          .map((e) => LyricLine(
                timeMs: ((e as Map)['timeMs'] as num).toInt(),
                text: (e['text'] as String?) ?? '',
              ))
          .where((e) => e.text.isNotEmpty)
          .toList();

      if (lines.isEmpty && plain.isEmpty) return null;

      return LyricsResult(
        syncedLines: lines.isNotEmpty ? lines : synthesizeTimedLines(plain, videoDuration),
        plainLyrics: plain.isNotEmpty ? plain : lines.map((e) => e.text).join('\n'),
        source: (d['source'] as String?) ?? 'lrclib',
        hasRealSync: hasRealSync,
        isAutoTimed: !hasRealSync,
        initialOffsetMs: learned ?? suggested,
        offsetWasLearned: learned != null,
      );
    } catch (_) {
      return null;
    }
  }

  Future<LyricsResult?> _searchLrclib(
    String cleaned,
    List<(String, String)> pairs,
    Duration videoDuration,
  ) async {
    final uris = <Uri>[];

    // Structured track_name + artist_name queries first (highest hit rate!)
    for (final (a, b) in pairs) {
      uris.add(Uri.https('lrclib.net', '/api/search', {'artist_name': a, 'track_name': b}));
    }
    if (cleaned.isNotEmpty) {
      uris.add(Uri.https('lrclib.net', '/api/search', {'q': cleaned}));
      // Relaxed query: first 3 significant words (catches messy karaoke titles!)
      final words = cleaned.replaceAll(' - ', ' ').split(' ').where((w) => w.length > 1).toList();
      if (words.length > 3) {
        uris.add(Uri.https('lrclib.net', '/api/search', {'q': words.take(3).join(' ')}));
      }
      if (pairs.isNotEmpty) {
        // Also search just the track part alone in case artist spelling differs
        uris.add(Uri.https('lrclib.net', '/api/search', {'track_name': pairs.first.$2}));
        uris.add(Uri.https('lrclib.net', '/api/search', {'track_name': pairs.first.$1}));
      }
    }

    Map<String, dynamic>? bestPlain;
    final videoSec = videoDuration.inSeconds;

    for (final uri in uris) {
      try {
        final res = await http
            .get(uri, headers: {'User-Agent': 'OpenKaraoke/2.0'})
            .timeout(const Duration(seconds: 6));
        if (res.statusCode != 200) continue;
        final list = jsonDecode(res.body) as List<dynamic>;
        if (list.isEmpty) continue;

        final syncedCandidates = <Map<String, dynamic>>[];
        for (final item in list) {
          final map = item as Map<String, dynamic>;
          final synced = (map['syncedLyrics'] as String?) ?? '';
          final plain = (map['plainLyrics'] as String?) ?? '';
          if (synced.trim().isNotEmpty) {
            syncedCandidates.add(map);
          } else if (bestPlain == null && plain.trim().isNotEmpty) {
            bestPlain = map;
          }
        }

        if (syncedCandidates.isNotEmpty) {
          // Pick candidate whose duration matches the YouTube video duration most closely!
          syncedCandidates.sort((a, b) {
            if (videoSec <= 0) return 0;
            final da = ((a['duration'] as num?)?.toInt() ?? videoSec) - videoSec;
            final db = ((b['duration'] as num?)?.toInt() ?? videoSec) - videoSec;
            return da.abs().compareTo(db.abs());
          });

          final best = syncedCandidates.first;
          final parsed = parseLrc((best['syncedLyrics'] as String?) ?? '');
          if (parsed.isNotEmpty) {
            // Auto-calibrate intro gap if YouTube karaoke video is slightly longer than studio track
            int autoOffsetMs = 0;
            final lrcDur = (best['duration'] as num?)?.toInt() ?? 0;
            if (videoSec > 0 && lrcDur > 0) {
              final diffSec = videoSec - lrcDur;
              if (diffSec >= 2 && diffSec <= 16) {
                // Karaoke videos typically add channel intro before beat 1 -> delay lyrics by ~half diff
                autoOffsetMs = -(diffSec * 500);
              }
            }
            return LyricsResult(
              syncedLines: parsed,
              plainLyrics: (best['plainLyrics'] as String?) ?? '',
              source: 'lrclib',
              hasRealSync: true,
              isAutoTimed: false,
              initialOffsetMs: autoOffsetMs,
            );
          }
        }
      } catch (_) {}
    }

    // Fallback to plainLyrics from LRCLIB with smart auto-timing!
    if (bestPlain != null) {
      final plain = (bestPlain['plainLyrics'] as String?) ?? '';
      if (plain.trim().isNotEmpty) {
        return LyricsResult(
          syncedLines: synthesizeTimedLines(plain, videoDuration),
          plainLyrics: plain,
          source: 'lrclib',
          hasRealSync: false,
          isAutoTimed: true,
        );
      }
    }
    return null;
  }

  Future<String> _fetchLyricsOvh(String artist, String title) async {
    try {
      final uri = Uri.https(
        'api.lyrics.ovh',
        '/v1/${Uri.encodeComponent(artist)}/${Uri.encodeComponent(title)}',
      );
      final res = await http.get(uri, headers: {'User-Agent': 'OpenKaraoke/2.0'}).timeout(const Duration(seconds: 5));
      if (res.statusCode == 200) {
        final map = jsonDecode(res.body) as Map<String, dynamic>;
        final text = (map['lyrics'] as String?)?.trim() ?? '';
        if (text.length > 40) return text;
      }
    } catch (_) {}
    return '';
  }

  Future<int> pushLiveState({
    required String workerUrl,
    required String storeKey,
    required String wsToken,
    required Map<String, dynamic>? state,
    bool saveOffset = false,
  }) async {
    if (workerUrl.isEmpty || storeKey.isEmpty) return 0;
    try {
      final base = workerUrl.trim().replaceAll(RegExp(r'/$'), '');
      final res = await http
          .post(
            Uri.parse('$base/api/lyrics/update?storeKey=${Uri.encodeQueryComponent(storeKey)}'),
            headers: {
              'Content-Type': 'application/json',
              if (wsToken.isNotEmpty) 'Authorization': 'Bearer $wsToken',
            },
            body: jsonEncode({
              'storeKey': storeKey,
              'state': state,
              if (saveOffset) 'saveOffset': true,
            }),
          )
          .timeout(const Duration(seconds: 5));
      if (res.statusCode == 200) {
        final d = jsonDecode(res.body) as Map<String, dynamic>;
        return (d['guestListeners'] as num? ?? 0).toInt();
      }
    } catch (_) {}
    return 0;
  }
}
