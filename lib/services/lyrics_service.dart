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

  const LyricsResult({
    this.syncedLines = const [],
    this.plainLyrics = '',
  });

  bool get hasSynced => syncedLines.isNotEmpty;
  bool get hasAny => syncedLines.isNotEmpty || plainLyrics.trim().isNotEmpty;
}

/// Fetches time-synced LRC lyrics from LRCLIB and relays live playback state
/// to the serverless Cloudflare Worker so café guests can follow lyrics on their phones via QR.
class LyricsService {
  static final _noisePattern = RegExp(
    r'(\[[^\]]*\]|\([^)]*(karaoke|lirik|lyric|official|video|audio|hd|4k|no vocal|minus one|cover|mv|clip|instrumental)[^)]*\)|\b(karaoke|lirik|lyrics|no vocal|tanpa vokal|minus one|official music video|official video|official audio|musik video|hd|4k|full hd|vers[i]?|cover)\b)',
    caseSensitive: false,
  );

  static String cleanYoutubeTitle(String rawTitle) {
    var s = rawTitle.replaceAll(_noisePattern, ' ');
    s = s.replaceAll(RegExp(r'[|•·/]+'), ' ');
    s = s.replaceAll(RegExp(r'\s+-\s+'), ' - ');
    s = s.replaceAll(RegExp(r'\s+'), ' ').trim();
    s = s.replaceAll(RegExp(r'^[-–—\s]+|[-–—\s]+$'), '');
    return s;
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

  Future<LyricsResult> fetchLyrics(String rawTitle, String channel) async {
    final cleaned = cleanYoutubeTitle(rawTitle);
    if (cleaned.isEmpty) return const LyricsResult();

    // Try searching LRCLIB with cleaned title first
    final queries = <String>[cleaned];
    if (cleaned.contains(' - ')) {
      final parts = cleaned.split(' - ');
      if (parts.length >= 2) {
        queries.add('${parts[1].trim()} ${parts[0].trim()}');
      }
    }

    for (final q in queries) {
      try {
        final uri = Uri.https('lrclib.net', '/api/search', {'q': q});
        final res = await http.get(
          uri,
          headers: {'User-Agent': 'OpenKaraoke/2.0'},
        ).timeout(const Duration(seconds: 7));
        if (res.statusCode != 200) continue;
        final list = jsonDecode(res.body) as List<dynamic>;
        if (list.isEmpty) continue;

        // Prefer first item with syncedLyrics
        Map<String, dynamic>? best;
        for (final item in list) {
          final map = item as Map<String, dynamic>;
          final synced = (map['syncedLyrics'] as String?) ?? '';
          if (synced.trim().isNotEmpty) {
            best = map;
            break;
          }
          best ??= map;
        }
        if (best != null) {
          final syncedRaw = (best['syncedLyrics'] as String?) ?? '';
          final plain = (best['plainLyrics'] as String?) ?? '';
          final parsed = syncedRaw.isNotEmpty ? parseLrc(syncedRaw) : const <LyricLine>[];
          if (parsed.isNotEmpty || plain.trim().isNotEmpty) {
            return LyricsResult(syncedLines: parsed, plainLyrics: plain);
          }
        }
      } catch (_) {}
    }
    return const LyricsResult();
  }

  Future<int> pushLiveState({
    required String workerUrl,
    required String storeKey,
    required String wsToken,
    required Map<String, dynamic>? state,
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
            body: jsonEncode({'storeKey': storeKey, 'state': state}),
          )
          .timeout(const Duration(seconds: 6));
      if (res.statusCode == 200) {
        final d = jsonDecode(res.body) as Map<String, dynamic>;
        return (d['guestListeners'] as num? ?? 0).toInt();
      }
    } catch (_) {}
    return 0;
  }
}
