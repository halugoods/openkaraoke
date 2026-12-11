import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';

class YouTubePoToken {
  final String visitorData;
  final String poToken;
  final DateTime mintedAt;

  const YouTubePoToken({
    required this.visitorData,
    required this.poToken,
    required this.mintedAt,
  });

  bool get isFresh =>
      poToken.isNotEmpty &&
      DateTime.now().difference(mintedAt) < const Duration(hours: 3);
}

class MwebExtractedStreams {
  final Map<String, dynamic> videoFmt;
  final Map<String, dynamic> audioFmt;
  final int durationMs;
  final String userAgent;
  final String poToken;

  const MwebExtractedStreams({
    required this.videoFmt,
    required this.audioFmt,
    required this.durationMs,
    required this.userAgent,
    required this.poToken,
  });
}

/// On-device silent WebView BotGuard PO-Token minter & matched-MWEB stream extractor.
/// Runs offscreen (never shown to the user -> 0% ads), uses the venue's own WiFi IP,
/// and strips MSE chunk query params (`range`, `rn`, `rbuf`) + short ad URLs (`dur < 45`)
/// so ExoPlayer plays full 3–5+ minute songs cleanly without hitting the 1-min HTTP 403 cap.
class PoTokenService {
  static const String mwebUserAgent =
      'Mozilla/5.0 (Linux; Android 13; Mobile) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Mobile Safari/537.36';

  YouTubePoToken? _cached;
  Future<YouTubePoToken?>? _inflight;
  final ValueNotifier<WebViewController?> activeController = ValueNotifier<WebViewController?>(null);

  YouTubePoToken? get currentToken => (_cached != null && _cached!.isFresh) ? _cached : null;

  bool get isSupported => WebViewPlatform.instance != null;

  /// Removes MSE-specific chunk params (`range`, `rn`, `rbuf`) from captured `googlevideo.com` URLs
  /// so ExoPlayer's `DefaultHttpDataSource` can issue its own clean byte-range requests.
  static String stripChunkParams(String rawUrl) {
    final uri = Uri.tryParse(rawUrl);
    if (uri == null || uri.queryParameters.isEmpty) return rawUrl;
    final filtered = Map<String, String>.from(uri.queryParameters)
      ..remove('range')
      ..remove('rn')
      ..remove('rbuf');
    return uri.replace(queryParameters: filtered).toString();
  }

  /// Rejects short pre-roll ad streams (`dur < 45s`) when capturing MWEB playback URLs.
  static bool isAdOrShortUrl(String rawUrl, {int minDurSec = 45}) {
    final uri = Uri.tryParse(rawUrl);
    if (uri == null) return true;
    final dur = double.tryParse(uri.queryParameters['dur'] ?? '');
    if (dur == null) return false;
    return dur < minDurSec;
  }

  Future<YouTubePoToken?> getOrMintToken({bool forceRefresh = false}) {
    if (!isSupported) return Future.value(null);
    if (!forceRefresh && _cached != null && _cached!.isFresh) {
      return Future.value(_cached);
    }
    if (!forceRefresh && _inflight != null) {
      return _inflight!;
    }
    final future = _mintViaWebView().then((tok) {
      if (tok != null) _cached = tok;
      return tok;
    }).whenComplete(() {
      _inflight = null;
    });
    _inflight = future;
    return future;
  }

  /// Loads `m.youtube.com/watch?v=$videoId` silently offscreen, extracts adaptiveFormats metadata
  /// (`initRange`, `indexRange`, `codecs`, `duration`) + live `googlevideo.com` video/audio URLs
  /// that already carry a valid matched `c=MWEB` `pot=` and solved `n`-signature.
  Future<MwebExtractedStreams?> extractMwebDashStreams(String videoId) async {
    if (!isSupported || videoId.isEmpty) return null;

    final completer = Completer<MwebExtractedStreams?>();
    WebViewController? ctrl;
    Timer? pollTimer;
    Timer? timeoutTimer;

    String? videoUrl;
    String? videoItag;
    String? audioUrl;
    String? audioItag;
    String capturedPot = '';
    int durationMs = 0;
    final Map<String, Map<String, dynamic>> fmtMetaByItag = {};

    void tryComplete() {
      if (completer.isCompleted) return;
      if (videoUrl == null || audioUrl == null) return;
      final vMeta = fmtMetaByItag[videoItag ?? ''] ?? const <String, dynamic>{};
      final aMeta = fmtMetaByItag[audioItag ?? ''] ?? const <String, dynamic>{};
      // Require initRange & indexRange from player metadata so DASH MPD is 100% valid
      if (vMeta['initRange'] is! Map || aMeta['initRange'] is! Map) return;

      final vFmt = Map<String, dynamic>.from(vMeta)..['url'] = stripChunkParams(videoUrl!);
      final aFmt = Map<String, dynamic>.from(aMeta)..['url'] = stripChunkParams(audioUrl!);
      final res = MwebExtractedStreams(
        videoFmt: vFmt,
        audioFmt: aFmt,
        durationMs: durationMs > 0 ? durationMs : 210000,
        userAgent: mwebUserAgent,
        poToken: capturedPot,
      );
      pollTimer?.cancel();
      timeoutTimer?.cancel();
      completer.complete(res);
      final c = ctrl;
      ctrl = null;
      if (c != null) {
        if (activeController.value == c) activeController.value = null;
        unawaited(c.loadHtmlString('<html></html>').catchError((_) {}));
      }
    }

    void finishNull() {
      pollTimer?.cancel();
      timeoutTimer?.cancel();
      if (!completer.isCompleted) completer.complete(null);
      final c = ctrl;
      ctrl = null;
      if (c != null) {
        if (activeController.value == c) activeController.value = null;
        unawaited(c.loadHtmlString('<html></html>').catchError((_) {}));
      }
    }

    try {
      ctrl = WebViewController()
        ..setJavaScriptMode(JavaScriptMode.unrestricted)
        ..setUserAgent(mwebUserAgent);
      if (ctrl!.platform is AndroidWebViewController) {
        await (ctrl!.platform as AndroidWebViewController).setMediaPlaybackRequiresUserGesture(false);
      }
      activeController.value = ctrl;
      ctrl!
        ..addJavaScriptChannel(
          'OkMwebBridge',
          onMessageReceived: (msg) {
            if (completer.isCompleted) return;
            try {
              final j = jsonDecode(msg.message) as Map<String, dynamic>;
              final kind = (j['kind'] ?? '').toString();
              if (kind == 'meta') {
                final vd = (j['visitorData'] ?? '').toString().trim();
                final dur = (j['durationMs'] as num?)?.toInt() ?? 0;
                if (dur > durationMs) durationMs = dur;
                final list = (j['formats'] as List?) ?? const [];
                for (final item in list) {
                  if (item is Map) {
                    final m = Map<String, dynamic>.from(item);
                    final itag = (m['itag'] ?? '').toString();
                    if (itag.isNotEmpty) fmtMetaByItag[itag] = m;
                  }
                }
                if (vd.isNotEmpty && capturedPot.isNotEmpty) {
                  _cached = YouTubePoToken(
                    visitorData: vd,
                    poToken: capturedPot,
                    mintedAt: DateTime.now(),
                  );
                }
                tryComplete();
              } else if (kind == 'media') {
                final u = (j['url'] ?? '').toString();
                if (u.isEmpty || !u.contains('googlevideo.com') || !u.contains('pot=')) return;
                if (isAdOrShortUrl(u)) return;
                final uri = Uri.tryParse(u);
                if (uri == null) return;
                final mime = uri.queryParameters['mime'] ?? '';
                final itag = uri.queryParameters['itag'] ?? '';
                final pot = uri.queryParameters['pot'] ?? '';
                if (pot.isNotEmpty) capturedPot = pot;

                if (mime.contains('video/mp4') || mime.contains('video/webm')) {
                  videoUrl ??= u;
                  videoItag ??= itag;
                } else if (mime.contains('audio/mp4') || mime.contains('audio/webm')) {
                  audioUrl ??= u;
                  audioItag ??= itag;
                }
                tryComplete();
              }
            } catch (_) {}
          },
        )
        ..setNavigationDelegate(
          NavigationDelegate(
            onPageFinished: (_) async {
              final c = ctrl;
              if (c == null || completer.isCompleted) return;
              await c.runJavaScript(_mwebHookJs).catchError((_) {});
            },
          ),
        );

      timeoutTimer = Timer(const Duration(seconds: 13), finishNull);
      await ctrl!.loadRequest(Uri.parse('https://m.youtube.com/watch?v=$videoId&hl=en'));
      pollTimer = Timer.periodic(const Duration(milliseconds: 400), (_) async {
        final c = ctrl;
        if (c == null || completer.isCompleted) return;
        await c.runJavaScript(_mwebProbeJs).catchError((_) {});
      });
    } catch (_) {
      finishNull();
    }

    return completer.future;
  }

  Future<YouTubePoToken?> _mintViaWebView() async {
    final completer = Completer<YouTubePoToken?>();
    WebViewController? ctrl;
    Timer? pollTimer;
    Timer? timeoutTimer;
    String foundVisitor = '';
    String foundPot = '';

    void finish([YouTubePoToken? result]) {
      pollTimer?.cancel();
      timeoutTimer?.cancel();
      if (!completer.isCompleted) {
        completer.complete(result);
      }
      final c = ctrl;
      ctrl = null;
      if (c != null) {
        if (activeController.value == c) activeController.value = null;
        unawaited(c.loadHtmlString('<html></html>').catchError((_) {}));
      }
    }

    try {
      ctrl = WebViewController()
        ..setJavaScriptMode(JavaScriptMode.unrestricted)
        ..setUserAgent(mwebUserAgent);
      if (ctrl!.platform is AndroidWebViewController) {
        await (ctrl!.platform as AndroidWebViewController).setMediaPlaybackRequiresUserGesture(false);
      }
      activeController.value = ctrl;
      ctrl!
        ..addJavaScriptChannel(
          'OkPotBridge',
          onMessageReceived: (msg) {
            try {
              final j = jsonDecode(msg.message) as Map<String, dynamic>;
              final vd = (j['visitorData'] ?? '').toString().trim();
              final pt = (j['poToken'] ?? '').toString().trim();
              if (vd.isNotEmpty) foundVisitor = vd;
              if (pt.isNotEmpty) foundPot = pt;
              if (foundPot.isNotEmpty) {
                finish(
                  YouTubePoToken(
                    visitorData: foundVisitor,
                    poToken: foundPot,
                    mintedAt: DateTime.now(),
                  ),
                );
              }
            } catch (_) {}
          },
        )
        ..setNavigationDelegate(
          NavigationDelegate(
            onPageFinished: (_) async {
              final c = ctrl;
              if (c == null || completer.isCompleted) return;
              await c.runJavaScript(_hookJs).catchError((_) {});
            },
          ),
        );

      timeoutTimer = Timer(const Duration(seconds: 9), () {
        if (foundPot.isNotEmpty) {
          finish(
            YouTubePoToken(
              visitorData: foundVisitor,
              poToken: foundPot,
              mintedAt: DateTime.now(),
            ),
          );
        } else {
          finish(null);
        }
      });

      await ctrl!.loadRequest(
        Uri.parse('https://m.youtube.com/watch?v=jNQXAC9IVRw&hl=en'),
      );

      pollTimer = Timer.periodic(const Duration(milliseconds: 450), (_) async {
        final c = ctrl;
        if (c == null || completer.isCompleted) return;
        await c.runJavaScript(_probeJs).catchError((_) {});
      });
    } catch (_) {
      finish(null);
    }

    return completer.future;
  }

  static const String _mwebHookJs = r'''
(function(){
  if (window.__okMwebHooked) return;
  window.__okMwebHooked = true;
  function send(obj) {
    try { if (window.OkMwebBridge) OkMwebBridge.postMessage(JSON.stringify(obj)); } catch(e) {}
  }
  function pushPlayerJson(pr) {
    try {
      if (!pr || !pr.streamingData) return;
      var af = pr.streamingData.adaptiveFormats || [];
      var sec = parseInt((pr.videoDetails && pr.videoDetails.lengthSeconds) || '0', 10) || 0;
      var vd = (window.ytcfg && window.ytcfg.get && window.ytcfg.get('VISITOR_DATA')) || '';
      var out = [];
      for (var i = 0; i < af.length; i++) {
        var f = af[i];
        if (!f || !f.initRange || !f.indexRange) continue;
        out.push({
          itag: f.itag,
          mimeType: f.mimeType || '',
          bitrate: f.bitrate || 0,
          width: f.width || 0,
          height: f.height || 0,
          initRange: f.initRange,
          indexRange: f.indexRange,
          approxDurationMs: f.approxDurationMs || 0,
          audioSampleRate: f.audioSampleRate || '44100'
        });
      }
      if (out.length > 0) {
        send({ kind: 'meta', visitorData: vd, durationMs: sec * 1000, formats: out });
      }
    } catch(e) {}
  }
  if (window.ytInitialPlayerResponse) pushPlayerJson(window.ytInitialPlayerResponse);

  var origFetch = window.fetch;
  if (origFetch) {
    window.fetch = function(input, init) {
      var u = typeof input === 'string' ? input : (input && input.url);
      if (u && u.indexOf('googlevideo.com') !== -1) send({ kind: 'media', url: u });
      var p = origFetch.apply(this, arguments);
      if (u && u.indexOf('/youtubei/v1/player') !== -1) {
        p.then(function(r){ return r.clone().json(); }).then(pushPlayerJson).catch(function(){});
      }
      return p;
    };
  }
  var origOpen = XMLHttpRequest.prototype.open;
  XMLHttpRequest.prototype.open = function(m, u) {
    if (u && u.indexOf('googlevideo.com') !== -1) send({ kind: 'media', url: u });
    return origOpen.apply(this, arguments);
  };
})();
''';

  static const String _mwebProbeJs = r'''
(function(){
  try {
    var skip = document.querySelector('.ytp-ad-skip-button, .ytp-skip-ad-button, .ytp-ad-skip-button-modern');
    if (skip) skip.click();
    var v = document.querySelector('video');
    if (v) { v.muted = true; if (v.paused) { v.play().catch(function(){}); } }
    if (window.ytInitialPlayerResponse && !window.__okSentInitPr) {
      window.__okSentInitPr = true;
      if (window.OkMwebBridge && window.ytInitialPlayerResponse.streamingData) {
        var pr = window.ytInitialPlayerResponse;
        var af = pr.streamingData.adaptiveFormats || [];
        var sec = parseInt((pr.videoDetails && pr.videoDetails.lengthSeconds) || '0', 10) || 0;
        var vd = (window.ytcfg && window.ytcfg.get && window.ytcfg.get('VISITOR_DATA')) || '';
        var out = [];
        for (var i = 0; i < af.length; i++) {
          var f = af[i];
          if (!f || !f.initRange || !f.indexRange) continue;
          out.push({
            itag: f.itag, mimeType: f.mimeType || '', bitrate: f.bitrate || 0,
            width: f.width || 0, height: f.height || 0, initRange: f.initRange,
            indexRange: f.indexRange, approxDurationMs: f.approxDurationMs || 0,
            audioSampleRate: f.audioSampleRate || '44100'
          });
        }
        if (out.length > 0) OkMwebBridge.postMessage(JSON.stringify({ kind: 'meta', visitorData: vd, durationMs: sec * 1000, formats: out }));
      }
    }
    var entries = (window.performance && performance.getEntriesByType) ? performance.getEntriesByType('resource') : [];
    for (var i = 0; i < entries.length; i++) {
      var n = entries[i].name || '';
      if (n.indexOf('googlevideo.com') !== -1 && n.indexOf('pot=') !== -1) {
        OkMwebBridge.postMessage(JSON.stringify({ kind: 'media', url: n }));
      }
    }
  } catch(e) {}
})();
''';

  static const String _hookJs = r'''
(function(){
  if (window.__okPotHooked) return;
  window.__okPotHooked = true;
  function emit(vd, pt) {
    try {
      if (window.OkPotBridge && (vd || pt)) {
        OkPotBridge.postMessage(JSON.stringify({ visitorData: vd || '', poToken: pt || '' }));
      }
    } catch(e) {}
  }
  function getVd() {
    try { return (window.ytcfg && window.ytcfg.get && window.ytcfg.get('VISITOR_DATA')) || ''; } catch(e) { return ''; }
  }
  function inspectUrl(u) {
    try {
      if (!u || typeof u !== 'string') return;
      if (u.indexOf('googlevideo.com') !== -1 && u.indexOf('pot=') !== -1) {
        var m = /[?&]pot=([^&]+)/.exec(u);
        if (m && m[1]) emit(getVd(), decodeURIComponent(m[1]));
      }
    } catch(e) {}
  }
  function inspectBody(b) {
    try {
      if (!b || typeof b !== 'string') return;
      if (b.indexOf('poToken') !== -1) {
        var j = JSON.parse(b);
        var pt = j && j.serviceIntegrityDimensions && j.serviceIntegrityDimensions.poToken;
        var vd = (j && j.context && j.context.client && j.context.client.visitorData) || getVd();
        if (pt) emit(vd, pt);
      }
    } catch(e) {}
  }
  var origFetch = window.fetch;
  if (origFetch) {
    window.fetch = function(input, init) {
      try {
        inspectUrl(typeof input === 'string' ? input : (input && input.url));
        if (init && init.body) inspectBody(init.body);
      } catch(e) {}
      return origFetch.apply(this, arguments);
    };
  }
  var origOpen = XMLHttpRequest.prototype.open;
  XMLHttpRequest.prototype.open = function(m, u) {
    try { inspectUrl(u); } catch(e) {}
    return origOpen.apply(this, arguments);
  };
  var origSend = XMLHttpRequest.prototype.send;
  XMLHttpRequest.prototype.send = function(b) {
    try { inspectBody(b); } catch(e) {}
    return origSend.apply(this, arguments);
  };
})();
''';

  static const String _probeJs = r'''
(function(){
  try {
    var v = document.querySelector('video');
    if (v) { v.muted = true; if (v.paused) { v.play().catch(function(){}); } }
    var vd = (window.ytcfg && window.ytcfg.get && window.ytcfg.get('VISITOR_DATA')) || '';
    var entries = (window.performance && performance.getEntriesByType) ? performance.getEntriesByType('resource') : [];
    for (var i = 0; i < entries.length; i++) {
      var n = entries[i].name || '';
      if (n.indexOf('googlevideo.com') !== -1 && n.indexOf('pot=') !== -1) {
        var m = /[?&]pot=([^&]+)/.exec(n);
        if (m && m[1]) {
          OkPotBridge.postMessage(JSON.stringify({ visitorData: vd, poToken: decodeURIComponent(m[1]) }));
          return;
        }
      }
    }
  } catch(e) {}
})();
''';

  void dispose() {
    _cached = null;
    activeController.value = null;
    activeController.dispose();
  }
}
