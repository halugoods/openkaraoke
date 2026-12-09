import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openkaraoke/data/karaoke_db.dart';
import 'package:openkaraoke/services/lyrics_service.dart';
import 'package:openkaraoke/services/qris_client.dart';
import 'package:openkaraoke/services/quota_engine.dart';
import 'package:openkaraoke/services/tv_mirror_server.dart';
import 'package:openkaraoke/services/youtube_karaoke_service.dart';
import 'package:openkaraoke/ui/karaoke_shell.dart';
import 'package:openkaraoke/ui/liquid_theme.dart';

void main() {
  Future<void> verifyAll5TabsAtSize(WidgetTester tester, Size size) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final engine = QuotaEngine(MemoryKaraokeStorage());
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

    // Tab 0: Beranda
    expect(find.text('Lagu Populer Kafe'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // Tab 1: Pemutar (No Cover 3D!)
    await tester.tap(find.byIcon(Icons.play_circle_outline_rounded));
    await tester.pump(const Duration(milliseconds: 150));
    expect(find.text('Cover 3D'), findsNothing);
    expect(tester.takeException(), isNull);

    // Tab 2: Antrean
    await tester.tap(find.byIcon(Icons.queue_music_rounded).first);
    await tester.pump(const Duration(milliseconds: 150));
    expect(find.text('Antrean Lagu'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // Tab 3: Lirik QR (Standalone page)
    await tester.tap(find.byIcon(Icons.qr_code_rounded).first);
    await tester.pump(const Duration(milliseconds: 150));
    expect(find.text('Lirik di HP Pengunjung'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // Tab 4: Kuota & Pengaturan (Standalone page)
    await tester.tap(find.byIcon(Icons.account_balance_wallet_outlined));
    await tester.pump(const Duration(milliseconds: 150));
    expect(find.text('Kuota & Pengaturan'), findsOneWidget);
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
}
