import 'package:flutter_test/flutter_test.dart';
import 'package:openkaraoke/data/karaoke_db.dart';
import 'package:openkaraoke/services/quota_engine.dart';

KaraokeTrack _track(String id) => KaraokeTrack(
      id: id,
      title: 'Lagu $id',
      channel: 'Karaoke ID',
      duration: const Duration(minutes: 4),
      thumbnailUrl: 'https://img.youtube.com/vi/$id/mqdefault.jpg',
    );

void main() {
  test('starts locked with 0 credits and blocks enqueue', () async {
    final engine = QuotaEngine(MemoryKaraokeStorage());
    await engine.init();

    expect(engine.remainingSongs, 0);
    expect(engine.isLocked, true);
    expect(engine.enqueue(_track('a')), false);
  });

  test('adds QRIS credits, deduplicates repeat txId, and tracks daily revenue', () async {
    final engine = QuotaEngine(MemoryKaraokeStorage());
    await engine.init();

    final ok1 = await engine.addCredits(songs: 10, method: 'qris', amount: 30000, txId: 'SP-001');
    final dup = await engine.addCredits(songs: 10, method: 'qris', amount: 30000, txId: 'SP-001');
    final cash = await engine.addCredits(songs: 3, method: 'cash', amount: 9000);

    expect(ok1, true);
    expect(dup, false);
    expect(cash, true);
    expect(engine.remainingSongs, 13);
    expect(engine.todayQrisRevenue, 30000);
    expect(engine.todayCashRevenue, 9000);
    expect(engine.todayTotalRevenue, 39000);
    expect(engine.todaySongsSold, 13);
  });

  test('auto-locks strictly when remaining songs hit 0 after playback completion', () async {
    final engine = QuotaEngine(MemoryKaraokeStorage());
    await engine.init();

    await engine.addCredits(songs: 2, method: 'qris', amount: 6000, txId: 'SP-002');
    expect(engine.enqueue(_track('1')), true);
    expect(engine.enqueue(_track('2')), true);
    // 3rd song must be blocked because only 2 credits exist
    expect(engine.enqueue(_track('3')), false);

    // Finish song 1 -> advances to song 2, 1 credit left
    final next = await engine.onSongCompleted();
    expect(next?.id, '2');
    expect(engine.remainingSongs, 1);
    expect(engine.isLocked, false);

    // Finish song 2 -> 0 credits left -> strictly locked
    final afterLast = await engine.onSongCompleted();
    expect(afterLast, isNull);
    expect(engine.remainingSongs, 0);
    expect(engine.isLocked, true);
  });

  test('skip charges credit if played >= 45s, free if skipped immediately (<45s)', () async {
    final engine = QuotaEngine(MemoryKaraokeStorage());
    await engine.init();

    await engine.addCredits(songs: 2, method: 'cash', amount: 6000);
    engine.enqueue(_track('1'));
    engine.enqueue(_track('2'));

    // Quick accidental click skip at 10s -> does not burn credit
    await engine.skipCurrentSong(played: const Duration(seconds: 10));
    expect(engine.remainingSongs, 2);

    // Skip after 60s of singing -> charges 1 credit
    await engine.skipCurrentSong(played: const Duration(seconds: 60));
    expect(engine.remainingSongs, 1);
  });
}
