import 'package:flutter_test/flutter_test.dart';
import 'package:openkaraoke/data/karaoke_db.dart';
import 'package:openkaraoke/services/quota_engine.dart';

KaraokeTrack _track(String id) => KaraokeTrack(
      id: id,
      title: 'Lagu $id Karaoke',
      channel: 'Karaoke Channel',
      duration: const Duration(minutes: 4),
      thumbnailUrl: 'https://example.com/$id.jpg',
    );

void main() {
  test('starts locked with 0 credits and blocks enqueue', () async {
    final engine = QuotaEngine(MemoryKaraokeStorage());
    await engine.init();

    expect(engine.isLocked, isTrue);
    expect(engine.remainingSongs, 0);
    expect(engine.enqueue(_track('a')), isFalse);
  });

  test('adds QRIS credits, deduplicates repeat txId, and tracks daily revenue', () async {
    final engine = QuotaEngine(MemoryKaraokeStorage());
    await engine.init();

    final ok1 = await engine.addCredits(songs: 3, method: 'qris', amount: 9000, txId: 'TX-1');
    final ok2 = await engine.addCredits(songs: 3, method: 'qris', amount: 9000, txId: 'TX-1');

    expect(ok1, isTrue);
    expect(ok2, isFalse);
    expect(engine.remainingSongs, 3);
    expect(engine.todayTotalRevenue, 9000);
    expect(engine.todayQrisRevenue, 9000);
  });

  test('deferred enqueue adds to Playlist until startPlaylist() is tapped', () async {
    final engine = QuotaEngine(MemoryKaraokeStorage());
    await engine.init();
    await engine.addCredits(songs: 2, method: 'cash', amount: 6000);

    expect(engine.enqueue(_track('t1')), isTrue);
    expect(engine.nowPlaying, isNull); // waits for Play tap!
    expect(engine.queue.length, 1);

    final started = engine.startPlaylist();
    expect(started?.id, 't1');
    expect(engine.nowPlaying?.id, 't1');
    expect(engine.queue, isEmpty);
  });

  test('auto-locks strictly when remaining songs hit 0 after playback completion', () async {
    final engine = QuotaEngine(MemoryKaraokeStorage());
    await engine.init();
    await engine.addCredits(songs: 2, method: 'cash', amount: 6000);

    expect(engine.enqueue(_track('1')), isTrue);
    expect(engine.enqueue(_track('2')), isTrue);
    expect(engine.enqueue(_track('3')), isFalse); // Max 2 songs

    engine.startPlaylist();
    expect(engine.nowPlaying?.id, '1');
    expect(engine.queue.length, 1);

    await engine.onSongCompleted();
    expect(engine.remainingSongs, 1);
    expect(engine.nowPlaying?.id, '2');

    await engine.onSongCompleted();
    expect(engine.remainingSongs, 0);
    expect(engine.nowPlaying, isNull);
    expect(engine.isLocked, isTrue);
  });

  test('next/skip song consumes 1 credit immediately by default, unless waived on video error', () async {
    final engine = QuotaEngine(MemoryKaraokeStorage());
    await engine.init();
    await engine.addCredits(songs: 2, method: 'cash', amount: 6000);

    engine.enqueue(_track('a'), autoPlay: true);
    engine.enqueue(_track('b'));

    await engine.skipCurrentSong(played: const Duration(seconds: 5));
    expect(engine.remainingSongs, 1);
    expect(engine.nowPlaying?.id, 'b');

    await engine.skipCurrentSong(played: Duration.zero, chargeCredit: false);
    expect(engine.remainingSongs, 1);
  });
}
