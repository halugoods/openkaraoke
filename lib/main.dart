import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import 'data/karaoke_db.dart';
import 'services/lyrics_service.dart';
import 'services/qris_client.dart';
import 'services/quota_engine.dart';
import 'services/tv_mirror_server.dart';
import 'services/youtube_karaoke_service.dart';
import 'ui/karaoke_shell.dart';
import 'ui/liquid_theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Support ALL orientations smoothly (Portrait & Landscape on Phone & Tablet)
  await SystemChrome.setPreferredOrientations([
    DeviceOrientation.portraitUp,
    DeviceOrientation.landscapeLeft,
    DeviceOrientation.landscapeRight,
  ]);
  await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.light,
      systemNavigationBarColor: Colors.transparent,
      systemNavigationBarIconBrightness: Brightness.light,
    ),
  );
  await WakelockPlus.enable();

  final storage = SqliteKaraokeStorage();
  final engine = QuotaEngine(storage);
  await engine.init();

  final qrisClient = QrisClient(
    workerBaseUrl: engine.workerUrl,
    storeKey: engine.storeKey,
    wsToken: engine.wsToken,
  );
  if (engine.isQrisConfigured) {
    qrisClient.connect();
  }

  final youtube = YoutubeKaraokeService();
  final tvMirror = TvMirrorService();
  final lyrics = LyricsService();

  runApp(
    OpenKaraokeApp(
      engine: engine,
      qrisClient: qrisClient,
      youtube: youtube,
      tvMirror: tvMirror,
      lyrics: lyrics,
    ),
  );
}

class OpenKaraokeApp extends StatelessWidget {
  final QuotaEngine engine;
  final QrisClient qrisClient;
  final YoutubeKaraokeService youtube;
  final TvMirrorService tvMirror;
  final LyricsService lyrics;

  const OpenKaraokeApp({
    super.key,
    required this.engine,
    required this.qrisClient,
    required this.youtube,
    required this.tvMirror,
    required this.lyrics,
  });

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'OpenKaraoke',
      debugShowCheckedModeBanner: false,
      theme: buildLiquidKaraokeTheme(),
      home: KaraokeShell(
        engine: engine,
        qrisClient: qrisClient,
        youtube: youtube,
        tvMirror: tvMirror,
        lyrics: lyrics,
      ),
    );
  }
}
