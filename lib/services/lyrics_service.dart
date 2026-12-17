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

/// 4-Tier Server-First Bulletproof Lyrics Engine (v2.9.3):
///  Tier 1: Edge Multi-Source Server (/api/lyrics/lookup -> LRCLIB + NetEase + Lyrics.ovh + Learned Offset)
///          Remotely controllable & fixable anytime from Cloudflare Workers without rebuilding APK!
///  Tier 2: Direct On-Device LRCLIB fallback (with strict artist/title relevance + anti-garbage filter)
///  Tier 3: Human-Uploaded Manual YouTube Closed Captions ONLY (ZERO auto-generated ASR captions!)
///  Tier 4: Lyrics.ovh + Strict Clean YouTube Description fallback (blocks promo/TJ/channel spam!)
class LyricsService {
  static final _bracketNoise = RegExp(r'(\[[^\]]*\]|\([^)]*\))');
  static final _wordNoise = RegExp(
    r'\b(karaoke|lirik|lyrics|lyric|no vocal|tanpa vokal|minus one|minusone|official music video|official video|official audio|official lyric video|official|music video|musik video|video klip|mv|clip|hd|4k|full hd|piano|akustik|acoustic|gitar|guitar|organ|koplo|dangdut|remix|jazz|rock|pop|cover|version|versi|nada pria|nada wanita|nada cowok|nada cewek|nada tinggi|nada rendah|nada asli|nada original|original|ori|key|instrumental|instrument|backing track|full|teks|text|live|feat|ft|by|with|tj|ky|mr|inst)\b',
    caseSensitive: false,
  );
  static final _cjkKaraokeNoise = RegExp(r'(?:tj\s*노래방|금영\s*노래방|노래방|반주곡|반주|가사)', caseSensitive: false);

  // Covers Greek, Cyrillic, Hebrew, Arabic, Devanagari/Indic (Hindi!), Thai, Lao, Myanmar, Khmer, CJK, Hangul
  static final _nonLatinRe = RegExp(
    r'[\u0370-\u03ff\u0400-\u04ff\u0590-\u06ff\u0900-\u0d7f\u0e00-\u0eff\u1000-\u109f\u1780-\u17ff\u3040-\u30ff\u3400-\u9fff\uac00-\ud7af]',
  );

  // Pure non-lyric caption tags across ALL languages ([Music], [Musik], [संगीत], [音楽], [음악], (Applause), ♪)
  static final _noiseLineRe = RegExp(
    r'^(?:[\[\(（【].{0,28}[\]\)）】]|♪+|♫+|🎵+|\s*(?:musik|music|applause|tepuk tangan|instrumental|intro|outro)\s*)+$',
    caseSensitive: false,
  );

  // Channel promo/metadata lines leaked by karaoke descriptions (TJ Karaoke, ZillerSong, socials, etc.)
  static final _promoLineRe = RegExp(
    r'(?:tj\s*노래방|곡번호|zillersong|android\s*\/\s*ios|반주\s*\/\s*반주곡|노래방\s*인기곡|업데이트되는|구독|https?://|www\.|subscribe|instagram|tiktok|facebook|whatsapp|saweria|donasi|▶|★)',
    caseSensitive: false,
  );

  static String cleanYoutubeTitle(String rawTitle) {
    var s = rawTitle.replaceAll(_bracketNoise, ' ');
    s = s.replaceAll(RegExp(r'[–—]'), ' - ');
    s = s.replaceAll(_cjkKaraokeNoise, ' ');
    s = s.replaceAll(_wordNoise, ' ');
    s = s.replaceAll(RegExp(r'[+\-]\d+\b'), ' '); // strip +2 / -1 key shift
    s = s.replaceAll(RegExp(r'[|•·/\\,;_~*#]+'), ' ');
    s = s.replaceAll(RegExp(r'\s+-\s+'), ' - ');
    s = s.replaceAll(RegExp(r'\s+'), ' ').trim();
    s = s.replaceAll(RegExp(r'^[-–—\s]+|[-–—\s]+$'), '');
    return s;
  }

  static bool isScriptMismatch(String query, String candidateLyrics) {
    if (_nonLatinRe.hasMatch(query)) return false; // User explicitly plays non-Latin (K-Pop/J-Pop/etc.) song
    final sample = candidateLyrics.length > 600 ? candidateLyrics.substring(0, 600) : candidateLyrics;
    if (sample.trim().isEmpty) return false;
    final nonLatinCount = _nonLatinRe.allMatches(sample).length;
    final totalVisible = sample.replaceAll(RegExp(r'\s+'), '').length;
    if (totalVisible == 0) return false;
    return (nonLatinCount / totalVisible) > 0.25;
  }

  static List<LyricLine> sanitizeLyricLines(List<LyricLine> lines) {
    final out = <LyricLine>[];
    for (final ln in lines) {
      final text = ln.text.replaceAll(RegExp(r'\s+'), ' ').trim();
      if (text.length < 2) continue;
      if (_noiseLineRe.hasMatch(text)) continue;
      out.add(LyricLine(timeMs: ln.timeMs, text: text));
    }
    return out;
  }

  /// Universal anti-garbage validator: blocks Hindi/foreign ASR captions ([संगीत]),
  /// bracket noise spam, TJ Karaoke / channel promo descriptions, and hallucination loops.
  static bool isGarbageOrCorruptLyrics(
    String titleOrQuery,
    List<LyricLine> lines, {
    String plainLyrics = '',
  }) {
    final sample = lines.isNotEmpty
        ? lines.map((l) => l.text).join('\n')
        : plainLyrics;
    final trimmed = sample.trim();
    if (trimmed.isEmpty) return true;

    if (isScriptMismatch(titleOrQuery, trimmed)) return true;

    final allTexts = lines.isNotEmpty
        ? lines.map((l) => l.text.trim()).where((t) => t.isNotEmpty).toList()
        : trimmed.split(RegExp(r'\r?\n')).map((l) => l.trim()).where((t) => t.isNotEmpty).toList();
    if (allTexts.isEmpty) return true;

    final noiseCount = allTexts.where((t) => _noiseLineRe.hasMatch(t)).length;
    final cleanCount = allTexts.length - noiseCount;
    if (cleanCount < 4) return true;
    if ((noiseCount / allTexts.length) >= 0.35) return true;

    final promoCount = allTexts.where((t) => _promoLineRe.hasMatch(t)).length;
    if (promoCount >= 2 || (promoCount / allTexts.length) >= 0.2) return true;

    final cleanTexts = allTexts
        .where((t) => !_noiseLineRe.hasMatch(t))
        .map((t) => t.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}]', unicode: true), ''))
        .where((t) => t.isNotEmpty)
        .toList();
    if (cleanTexts.length >= 8) {
      final uniq = cleanTexts.toSet().length;
      if ((uniq / cleanTexts.length) < 0.25) return true;
    }

    return false;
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
  static String extractLyricsFromDescription(String description, {String songTitle = ''}) {
    if (description.trim().length < 80) return '';
    final badLine = RegExp(
      r'(https?://|www\.|@|#|subscribe|instagram|tiktok|facebook|whatsapp|youtube|copyright|credit|pencipta|arranger|chord|transpose|karaoke|download|email|business|contact|donasi|saweria|support|playlist|terima kasih|jangan lupa|like|comment|share|aktifkan lonceng|tj\s*노래방|곡번호|zillersong|android\s*\/\s*ios|반주곡|반주\s*\/|노래방|구독|업데이트되는|최신곡|▶|★|\bmr\b|\binst\b)',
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
    final joined = kept.take(90).join('\n');
    if (songTitle.isNotEmpty && isGarbageOrCorruptLyrics(songTitle, const [], plainLyrics: joined)) {
      return '';
    }
    return joined;
  }

  Future<LyricsResult> fetchLyrics(
    String rawTitle,
    String channel, {
    Duration videoDuration = Duration.zero,
    List<LyricLine> youtubeCaptions = const [],
    String youtubeDescription = '',
    Future<(List<LyricLine>, String, Duration)> Function()? fetchYoutubeHintsFallback,
    String workerUrl = '',
    String storeKey = '',
    String videoId = '',
  }) async {
    final cleaned = cleanYoutubeTitle(rawTitle);
    final pairs = extractPairs(cleaned);

    // ── TIER 1 (PRIMARY): Server-Controlled Edge Lookup (LRCLIB + NetEase + Lyrics.ovh + Learned Offset) ──
    // Remotely upgradeable from Cloudflare Workers anytime without rebuilding APK!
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

    // ── TIER 2: Direct On-Device LRCLIB Multi-Query Fallback (with strict relevance & anti-garbage) ──
    final lrcHit = await _searchLrclib(cleaned, pairs, videoDuration);
    if (lrcHit != null && lrcHit.hasAny) {
      return lrcHit;
    }

    // Lazily fetch manual YouTube captions + description ONLY when Tiers 1 & 2 missed (saves 1-3s per song!)
    var ytCaps = youtubeCaptions;
    var ytDesc = youtubeDescription;
    var effectiveDur = videoDuration;
    if (ytCaps.isEmpty && ytDesc.isEmpty && fetchYoutubeHintsFallback != null) {
      try {
        final (caps, desc, hintDur) = await fetchYoutubeHintsFallback();
        ytCaps = caps;
        ytDesc = desc;
        if (effectiveDur == Duration.zero && hintDur > Duration.zero) {
          effectiveDur = hintDur;
        }
      } catch (_) {}
    }

    // ── TIER 3: Human-Uploaded Manual YouTube Captions ONLY (strictly validated against garbage/Hindi ASR) ──
    final cleanCaps = sanitizeLyricLines(ytCaps);
    if (cleanCaps.length >= 6 && !isGarbageOrCorruptLyrics(cleaned.isNotEmpty ? cleaned : rawTitle, cleanCaps)) {
      return LyricsResult(
        syncedLines: cleanCaps,
        plainLyrics: cleanCaps.map((e) => e.text).join('\n'),
        source: 'youtube_cc',
        hasRealSync: true,
        isAutoTimed: false,
        initialOffsetMs: 0,
      );
    }

    // ── TIER 4A: Lyrics.ovh Free Public API Fallback ──
    for (final (artist, title) in pairs) {
      final ovh = await _fetchLyricsOvh(artist, title);
      if (ovh.isNotEmpty && !isGarbageOrCorruptLyrics(cleaned, const [], plainLyrics: ovh)) {
        return LyricsResult(
          syncedLines: synthesizeTimedLines(ovh, effectiveDur),
          plainLyrics: ovh,
          source: 'lyrics_ovh',
          hasRealSync: false,
          isAutoTimed: true,
        );
      }
    }

    // ── TIER 4B: Strict Clean YouTube Description Lyrics Extractor ──
    final fromDesc = extractLyricsFromDescription(ytDesc, songTitle: cleaned.isNotEmpty ? cleaned : rawTitle);
    if (fromDesc.isNotEmpty) {
      return LyricsResult(
        syncedLines: synthesizeTimedLines(fromDesc, effectiveDur),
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

      final lines = sanitizeLyricLines(
        rawSynced
            .map((e) => LyricLine(
                  timeMs: ((e as Map)['timeMs'] as num).toInt(),
                  text: (e['text'] as String?) ?? '',
                ))
            .where((e) => e.text.isNotEmpty)
            .toList(),
      );

      if (lines.isEmpty && plain.isEmpty) return null;
      if (isGarbageOrCorruptLyrics(cleaned, lines, plainLyrics: plain)) return null;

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
          if (map['instrumental'] == true) continue;
          final synced = (map['syncedLyrics'] as String?) ?? '';
          final plain = (map['plainLyrics'] as String?) ?? '';
          final sample = synced.trim().isNotEmpty ? synced : plain;
          if (sample.trim().isEmpty) continue;
          if (isScriptMismatch(cleaned, sample)) continue;
          // Guard against wrong artist when pairs are known
          if (pairs.isNotEmpty) {
            final candMeta = '${map['artistName'] ?? ''} ${map['trackName'] ?? ''}'.toLowerCase();
            final pA = pairs.first.$1.toLowerCase();
            final pB = pairs.first.$2.toLowerCase();
            final hasA = pA.split(' ').where((w) => w.length >= 2).any((w) => candMeta.contains(w));
            final hasB = pB.split(' ').where((w) => w.length >= 2).any((w) => candMeta.contains(w));
            if (!hasA || !hasB) continue;
          }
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

          for (final best in syncedCandidates.take(3)) {
            final parsed = sanitizeLyricLines(parseLrc((best['syncedLyrics'] as String?) ?? ''));
            if (parsed.length >= 4 && !isGarbageOrCorruptLyrics(cleaned, parsed)) {
              // Auto-calibrate intro gap if YouTube karaoke video is slightly longer than studio track
              int autoOffsetMs = 0;
              final lrcDur = (best['duration'] as num?)?.toInt() ?? 0;
              if (videoSec > 0 && lrcDur > 0) {
                final diffSec = videoSec - lrcDur;
                if (diffSec >= 2 && diffSec <= 16) {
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
        }
      } catch (_) {}
    }

    // Fallback to plainLyrics from LRCLIB with smart auto-timing!
    if (bestPlain != null) {
      final plain = (bestPlain['plainLyrics'] as String?) ?? '';
      if (plain.trim().isNotEmpty && !isGarbageOrCorruptLyrics(cleaned, const [], plainLyrics: plain)) {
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
