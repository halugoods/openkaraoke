import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openkaraoke/data/karaoke_db.dart';
import 'package:openkaraoke/services/license_service.dart';
import 'package:openkaraoke/services/lyrics_service.dart';
import 'package:openkaraoke/services/qris_client.dart';
import 'package:openkaraoke/services/quota_engine.dart';
import 'package:openkaraoke/services/tv_mirror_server.dart';
import 'package:openkaraoke/services/youtube_karaoke_service.dart';
import 'package:openkaraoke/ui/karaoke_shell.dart';
import 'package:openkaraoke/ui/liquid_theme.dart';

void main() {
  const sysChannel = MethodChannel('com.nusa.karaoke/system');

  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(sysChannel, (call) async {
      if (call.method == 'getDeviceFingerprint') return 'test-device-hw-001';
      return true;
    });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(sysChannel, null);
  });

  Future<void> verifyAll5TabsAtSize(WidgetTester tester, Size size) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final storage = MemoryKaraokeStorage();
    final licenseService = LicenseService(storage);
    await licenseService.init();

    final engine = QuotaEngine(storage);
    await engine.init();

    final qrisClient = QrisClient(
      workerBaseUrl: engine.workerUrl,
      storeKey: engine.storeKey,
      wsToken: engine.wsToken,
    );
    final youtube = YoutubeKaraokeService();
    final tvMirror = TvMirrorService();
    final lyrics = LyricsService();

    await tester.pumpWidget(
      MaterialApp(
        theme: buildLiquidKaraokeTheme(),
        home: KaraokeShell(
          licenseService: licenseService,
          engine: engine,
          qrisClient: qrisClient,
          youtube: youtube,
          tvMirror: tvMirror,
          lyrics: lyrics,
          autoLoad: false,
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 150));

    // Tab 0: Beranda (Karaoke|Vokal segmented switch + Lagu Populer)
    expect(find.text('Lagu Populer Kafe'), findsOneWidget);
    expect(find.text('Karaoke'), findsOneWidget);
    expect(find.text('Vokal'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // Tab 1: Pemutar
    await tester.tap(find.byIcon(Icons.play_circle_outline_rounded));
    await tester.pump(const Duration(milliseconds: 150));
    expect(tester.takeException(), isNull);

    // Tab 2: Playlist
    await tester.tap(find.byIcon(Icons.queue_music_rounded).first);
    await tester.pump(const Duration(milliseconds: 150));
    expect(find.text('Playlist'), findsWidgets);
    expect(tester.takeException(), isNull);

    // Tab 3: Lirik Virtual
    await tester.tap(find.byIcon(Icons.qr_code_rounded).first);
    await tester.pump(const Duration(milliseconds: 150));
    expect(find.text('Lirik Virtual'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // Tab 4: Kuota & Pengaturan (Stepper 1 lagu + Paket Hemat)
    await tester.tap(find.byIcon(Icons.account_balance_wallet_outlined));
    await tester.pump(const Duration(milliseconds: 150));
    expect(find.text('Kuota & Pengaturan'), findsOneWidget);
    expect(find.text('Satuan Bebas'), findsOneWidget);
    expect(tester.takeException(), isNull);

    addTearDown(() async {
      qrisClient.dispose();
      youtube.dispose();
    });
  }

  testWidgets('Portrait phone (360x780) renders all 5 standalone tabs with zero overflow', (tester) async {
    await verifyAll5TabsAtSize(tester, const Size(360, 780));
  });

  testWidgets('Landscape phone (844x390) renders all 5 standalone tabs with zero overflow', (tester) async {
    await verifyAll5TabsAtSize(tester, const Size(844, 390));
  });

  testWidgets('Portrait tablet (768x1024) renders all 5 standalone tabs with zero overflow', (tester) async {
    await verifyAll5TabsAtSize(tester, const Size(768, 1024));
  });

  testWidgets('Landscape tablet (1180x740) renders all 5 standalone tabs with zero overflow', (tester) async {
    await verifyAll5TabsAtSize(tester, const Size(1180, 740));
  });

  testWidgets('Landscape idle shows locked Playlist card on left and Portrait Pemutar uses 1 unified card', (tester) async {
    final storage = MemoryKaraokeStorage();
    final licenseService = LicenseService(storage);
    await licenseService.init();

    final engine = QuotaEngine(storage);
    await engine.init();
    await engine.addCredits(songs: 3, method: 'cash', amount: 9000);
    engine.enqueue(const KaraokeTrack(
      id: 'q1',
      title: 'Separuh Aku',
      channel: 'NOAH',
      duration: Duration(minutes: 4),
      thumbnailUrl: '',
    ));

    final qrisClient = QrisClient(
      workerBaseUrl: engine.workerUrl,
      storeKey: engine.storeKey,
      wsToken: engine.wsToken,
    );
    final youtube = YoutubeKaraokeService();
    final tvMirror = TvMirrorService();
    final lyrics = LyricsService();

    // Landscape 1180x740 idle with queued song -> shows Playlist Terkunci (1 Lagu) on left!
    tester.view.physicalSize = const Size(1180, 740);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        theme: buildLiquidKaraokeTheme(),
        home: KaraokeShell(
          licenseService: licenseService,
          engine: engine,
          qrisClient: qrisClient,
          youtube: youtube,
          tvMirror: tvMirror,
          lyrics: lyrics,
          autoLoad: false,
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 150));
    expect(find.text('Playlist Terkunci (1 Lagu)'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // Portrait 390x844 Tab 1 Pemutar -> unified 1 card without Video | Lirik Live switch
    tester.view.physicalSize = const Size(390, 844);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.byIcon(Icons.play_circle_outline_rounded));
    await tester.pump(const Duration(milliseconds: 150));
    expect(find.text('Video'), findsNothing);
    expect(tester.takeException(), isNull);

    // Tab 0 Beranda typing shows explicit "Cari" button inside search bar
    await tester.tap(find.byIcon(Icons.home_rounded));
    await tester.pump(const Duration(milliseconds: 150));
    await tester.enterText(find.byType(TextField).first, 'separuh');
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Cari'), findsOneWidget);

    // Tab 4 Kuota shows Musik Kafe (PIN) & Hapus Sisa Kuota (3 Lagu)
    await tester.tap(find.byIcon(Icons.account_balance_wallet_outlined));
    await tester.pump(const Duration(milliseconds: 150));
    await tester.scrollUntilVisible(
      find.text('Musik Kafe (PIN)'),
      250,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Musik Kafe (PIN)'), findsOneWidget);
    expect(find.text('Hapus Sisa Kuota (3 Lagu)'), findsOneWidget);
    expect(tester.takeException(), isNull);

    qrisClient.dispose();
    youtube.dispose();
  });
}
