import 'package:flutter_test/flutter_test.dart';
import 'package:openkaraoke/data/karaoke_db.dart';
import 'package:openkaraoke/services/license_service.dart';
import 'package:openkaraoke/services/po_token_service.dart';
import 'package:openkaraoke/services/qris_client.dart';
import 'package:openkaraoke/services/quota_engine.dart';
import 'package:openkaraoke/services/youtube_karaoke_service.dart';
import 'package:openkaraoke/ui/cafe_bgm_sheet.dart';
import 'package:openkaraoke/ui/widgets/liquid_player_bar.dart';
import 'package:openkaraoke/ui/widgets/qris_scanner_sheet.dart';

void main() {
  test('Luhn Mod-32 validates correct Crockford license code and rejects typos', () {
    const body = 'P7A3K9M2P4X8';
    final check = LicenseService.computeLuhnMod32Check(body);
    final validCode = 'OK-P7A3-K9M2-P4X8-$check';

    expect(LicenseService.validateLuhnMod32(validCode), isTrue);

    // Tamper 1 character -> must fail Luhn check
    final badCode = 'OK-P7A4-K9M2-P4X8-$check';
    expect(LicenseService.validateLuhnMod32(badCode), isFalse);
  });

  test('Salted SHA-256 PIN hashing produces distinct hashes across salts', () {
    final h1 = LicenseService.hashPin('654321', 'salt-a');
    final h2 = LicenseService.hashPin('654321', 'salt-b');
    expect(h1, isNot(h2));
    expect(h1.length, 64);
  });

  test('EMVCo static QRIS parser extracts Merchant Name (Tag 59) and City (Tag 60)', () {
    const merchantInfo = '0016ID.CO.SHOPEE.WWW01189360091800012345670208123456780303UMI';
    final sample =
        '00020101021126${merchantInfo.length}$merchantInfo'
        '5204581253033605802ID5910KOPI SENJA6010YOGYAKARTA6304ABCD';
    final info = parseEmvQris(sample);
    expect(info, isNotNull);
    expect(info!.merchantName, 'KOPI SENJA');
    expect(info.merchantCity, 'YOGYAKARTA');
    expect(info.displayLabel, 'KOPI SENJA · YOGYAKARTA');
    expect(parseEmvQris('https://example.com'), isNull);
  });

  test('SongPackage calculates discount savings and percentages cleanly', () {
    const pkg = SongPackage(id: 'p10', label: 'Favorit 10', songs: 10, price: 25000);
    expect(pkg.savingsAgainst(3000), 5000);
    expect(pkg.discountPercentAgainst(3000), 17);
  });

  test('QrisValidatorStatus parses circuit breaker & multi-outlet JSON cleanly', () {
    final st = QrisValidatorStatus.fromJson({
      'validatorOk': false,
      'sessionStatus': 'expired',
      'hasStaticQris': true,
      'circuitOpen': true,
      'circuitReason': 'API berubah',
      'selectedStoreId': '22467742',
      'stores': [
        {'storeId': '22467742', 'storeName': 'Dimsum Sewu by Halu Goods'},
        {'storeId': '24218713', 'storeName': 'Dimsum Sewu - Eromoko'},
      ],
    });
    expect(st.validatorOk, isFalse);
    expect(st.circuitOpen, isTrue);
    expect(st.circuitReason, 'API berubah');
    expect(st.selectedStoreId, '22467742');
    expect(st.stores.length, 2);
  });

  test('QuotaEngine prevents duplicate songs in queue/nowPlaying and isolates guest QR songs', () async {
    final engine = QuotaEngine(MemoryKaraokeStorage());
    await engine.init();
    await engine.addCredits(songs: 3, method: 'cash', amount: 9000);

    const trackA = KaraokeTrack(
      id: 'yt-abc',
      title: 'Separuh Aku Karaoke',
      channel: 'Musik',
      duration: Duration(minutes: 4),
      thumbnailUrl: '',
    );
    expect(engine.enqueue(trackA), isTrue);
    // Second enqueue of same trackId must be rejected!
    expect(engine.enqueue(trackA), isFalse);
    expect(engine.queue.length, 1);

    // Start playing -> trackA is nowPlaying; still cannot re-add while playing!
    engine.startPlaylist();
    expect(engine.nowPlaying?.id, 'yt-abc');
    expect(engine.enqueue(trackA), isFalse);

    // Guest QR self-order track bypasses local kiosk pool and does not decrement local kiosk credits
    const guestTrack = KaraokeTrack(
      id: 'yt-guest-1',
      title: 'Hapus Aku',
      channel: 'Karaoke',
      duration: Duration(minutes: 4),
      thumbnailUrl: '',
      requestedBy: 'Meja 4 · Budi',
      fromGuestQr: true,
    );
    expect(engine.enqueue(guestTrack, bypassQuotaCheck: true), isTrue);
    expect(engine.availableToQueue, 2); // local kiosk still has 2 free slots (3 - 1 playing)

    // Complete local trackA (charges 1 credit -> 2 left, advances to guestTrack)
    await engine.onSongCompleted();
    expect(engine.remainingSongs, 2);
    expect(engine.nowPlaying?.id, 'yt-guest-1');

    // Complete guestTrack -> MUST NOT decrement local kiosk remainingSongs!
    await engine.onSongCompleted();
    expect(engine.remainingSongs, 2);
    // After trackA is gone from nowPlaying & queue, it can be queued again
    expect(engine.enqueue(trackA), isTrue);

    // clearRemainingQuota resets local credits to 0 & clears local queue
    await engine.clearRemainingQuota();
    expect(engine.remainingSongs, 0);
    expect(engine.queue, isEmpty);
    expect(engine.isLocked, isTrue);
  });

  test('CafeBgmController persists playlist template across app restarts', () async {
    final storage = MemoryKaraokeStorage();
    final yt = YoutubeKaraokeService();
    final bgm1 = CafeBgmController(yt, storage: storage);

    const k1 = KaraokeTrack(
      id: 'krc-1',
      title: 'Keroncong Kemayoran Instrumental',
      channel: 'Keroncong Nusantara',
      duration: Duration(minutes: 4),
      thumbnailUrl: '',
    );
    const k2 = KaraokeTrack(
      id: 'krc-2',
      title: 'Bengawan Solo Instrumental',
      channel: 'Keroncong Klasik',
      duration: Duration(minutes: 3, seconds: 40),
      thumbnailUrl: '',
    );
    bgm1.addToBgmPlaylist(k1);
    bgm1.addToBgmPlaylist(k2);
    await Future<void>.delayed(const Duration(milliseconds: 50));

    // Simulate app close & reopen with fresh CafeBgmController reading same storage
    final bgm2 = CafeBgmController(yt, storage: storage);
    await bgm2.loadSavedPlaylist();
    expect(bgm2.queue.length, 2);
    expect(bgm2.queue.first.id, 'krc-1');
    expect(bgm2.queue.last.id, 'krc-2');
    yt.dispose();
  });

  test('YoutubeKaraokeService.buildDashMpd escapes URLs and emits valid DASH MPD', () {
    final xml = YoutubeKaraokeService.buildDashMpd(
      videoFmt: {
        'itag': 135,
        'url': 'https://rr1.googlevideo.com/videoplayback?a=1&b=2',
        'mimeType': 'video/mp4; codecs="avc1.4d401f"',
        'bitrate': 900000,
        'width': 854,
        'height': 480,
        'initRange': {'start': '0', 'end': '738'},
        'indexRange': {'start': '739', 'end': '1370'},
      },
      audioFmt: {
        'itag': 140,
        'url': 'https://rr1.googlevideo.com/videoplayback?a=1&c=3',
        'mimeType': 'audio/mp4; codecs="mp4a.40.2"',
        'bitrate': 128000,
        'audioSampleRate': '44100',
        'initRange': {'start': '0', 'end': '731'},
        'indexRange': {'start': '732', 'end': '1075'},
      },
      durationMs: 256000,
      poToken: 'testPot123',
    );
    expect(xml, contains('mediaPresentationDuration="PT256.000S"'));
    expect(xml, contains('https://rr1.googlevideo.com/videoplayback?a=1&amp;b=2&amp;pot=testPot123'));
    expect(xml, contains('https://rr1.googlevideo.com/videoplayback?a=1&amp;c=3&amp;pot=testPot123'));
    expect(xml, contains('indexRange="739-1370"'));
    expect(xml, contains('<Initialization range="0-738"/>'));
  });

  test('LiquidPlayerBar.formatDuration formats mm:ss and h:mm:ss cleanly', () {
    expect(LiquidPlayerBar.formatDuration(Duration.zero), '00:00');
    expect(LiquidPlayerBar.formatDuration(const Duration(seconds: 65)), '01:05');
    expect(LiquidPlayerBar.formatDuration(const Duration(hours: 1, minutes: 2, seconds: 9)), '1:02:09');
  });

  test('PoTokenService strips MSE chunk params and rejects short pre-roll ad URLs', () {
    final cleaned = PoTokenService.stripChunkParams(
      'https://rr1.googlevideo.com/videoplayback?itag=135&range=0-65535&rn=1&rbuf=0&pot=abc',
    );
    expect(cleaned, isNot(contains('range=')));
    expect(cleaned, isNot(contains('rn=')));
    expect(cleaned, isNot(contains('rbuf=')));
    expect(cleaned, contains('pot=abc'));

    expect(PoTokenService.isAdOrShortUrl('https://rr1.googlevideo.com/videoplayback?dur=15.0'), isTrue);
    expect(PoTokenService.isAdOrShortUrl('https://rr1.googlevideo.com/videoplayback?dur=255.8'), isFalse);
  });
}
