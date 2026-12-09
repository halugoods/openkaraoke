import 'package:youtube_explode_dart/youtube_explode_dart.dart';
import 'quota_engine.dart';

/// Ad-free YouTube search and direct muxed MP4 stream resolver via InnerTube.
class YoutubeKaraokeService {
  final YoutubeExplode _yt = YoutubeExplode();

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

  /// Resolves a direct ad-free MP4 stream URL playable by ExoPlayer and Smart TV HTML5 <video>.
  Future<Uri> resolveStreamUrl(String videoId) async {
    final manifest = await _yt.videos.streamsClient.getManifest(videoId);
    final muxed = manifest.muxed.where((s) => s.container.name == 'mp4').toList();
    if (muxed.isEmpty) {
      if (manifest.muxed.isEmpty) {
        throw Exception('Stream video tidak tersedia untuk lagu ini');
      }
      return manifest.muxed.withHighestBitrate().url;
    }
    muxed.sort((a, b) => b.bitrate.bitsPerSecond.compareTo(a.bitrate.bitsPerSecond));
    return muxed.first.url;
  }

  void dispose() {
    _yt.close();
  }
}
