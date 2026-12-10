import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import 'data/karaoke_db.dart';
import 'services/license_service.dart';
import 'services/lyrics_service.dart';
import 'services/qris_client.dart';
import 'services/quota_engine.dart';
import 'services/tv_mirror_server.dart';
import 'services/youtube_karaoke_service.dart';
import 'ui/activation_screen.dart';
import 'ui/karaoke_shell.dart';
import 'ui/liquid_theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Cap network thumbnail RAM cache on 4GB Android tablets so ExoPlayer memory stays generous
  PaintingBinding.instance.imageCache.maximumSize = 80;
  PaintingBinding.instance.imageCache.maximumSizeBytes = 28 << 20;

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
  final licenseService = LicenseService(storage);
  await licenseService.init();

  final engine = QuotaEngine(storage);
  await engine.init();

  final qrisClient = QrisClient(
    workerBaseUrl: engine.workerUrl,
    storeKey: engine.storeKey,
    wsToken: engine.wsToken,
    deviceId: licenseService.state?.deviceId ?? '',
  );
  if (engine.isQrisConfigured) {
    qrisClient.connect();
  }

  final youtube = YoutubeKaraokeService();
  final tvMirror = TvMirrorService();
  final lyrics = LyricsService();

  runApp(
    OpenKaraokeApp(
      licenseService: licenseService,
      engine: engine,
      qrisClient: qrisClient,
      youtube: youtube,
      tvMirror: tvMirror,
      lyrics: lyrics,
    ),
  );
}

class OpenKaraokeApp extends StatefulWidget {
  final LicenseService licenseService;
  final QuotaEngine engine;
  final QrisClient qrisClient;
  final YoutubeKaraokeService youtube;
  final TvMirrorService tvMirror;
  final LyricsService lyrics;

  const OpenKaraokeApp({
    super.key,
    required this.licenseService,
    required this.engine,
    required this.qrisClient,
    required this.youtube,
    required this.tvMirror,
    required this.lyrics,
  });

  @override
  State<OpenKaraokeApp> createState() => _OpenKaraokeAppState();
}

class _OpenKaraokeAppState extends State<OpenKaraokeApp> {
  late bool _activated;

  @override
  void initState() {
    super.initState();
    _activated = widget.licenseService.isReady;
    if (_activated) {
      // Silent online verification with offline grace tolerance
      widget.licenseService.verifyOnlineIfPossible(widget.engine.workerUrl).then((ok) {
        if (!ok && mounted) setState(() => _activated = false);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'OpenKaraoke',
      debugShowCheckedModeBanner: false,
      theme: buildLiquidKaraokeTheme(),
      home: _activated
          ? KaraokeShell(
              licenseService: widget.licenseService,
              engine: widget.engine,
              qrisClient: widget.qrisClient,
              youtube: widget.youtube,
              tvMirror: widget.tvMirror,
              lyrics: widget.lyrics,
              onLicenseLoggedOut: () => setState(() => _activated = false),
            )
          : ActivationScreen(
              licenseService: widget.licenseService,
              engine: widget.engine,
              onActivated: () {
                widget.qrisClient.updateConfig(
                  workerBaseUrl: widget.engine.workerUrl,
                  storeKey: widget.engine.storeKey,
                  wsToken: widget.engine.wsToken,
                  deviceId: widget.licenseService.state?.deviceId ?? '',
                );
                setState(() => _activated = true);
              },
            ),
    );
  }
}
