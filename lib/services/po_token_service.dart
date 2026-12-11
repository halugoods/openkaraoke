import 'dart:async';
import 'dart:convert';
import 'package:webview_flutter/webview_flutter.dart';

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

/// Mints a genuine BotGuard PO-Token (`pot`) + `visitorData` on-device using a
/// silent, offscreen Android WebView (`webview_flutter`) on the venue's own WiFi IP.
/// Never plays video to the user (0% ads) and requires $0 external server infrastructure.
class PoTokenService {
  YouTubePoToken? _cached;
  Future<YouTubePoToken?>? _inflight;

  YouTubePoToken? get currentToken => (_cached != null && _cached!.isFresh) ? _cached : null;

  bool get isSupported => WebViewPlatform.instance != null;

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
        unawaited(c.loadHtmlString('<html></html>').catchError((_) {}));
      }
    }

    try {
      ctrl = WebViewController()
        ..setJavaScriptMode(JavaScriptMode.unrestricted)
        ..setUserAgent(
          'Mozilla/5.0 (Linux; Android 13; Mobile) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Mobile Safari/537.36',
        )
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
              // Hook fetch & XHR + scan performance entries for &pot= and serviceIntegrityDimensions.poToken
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

      // Load lightweight mobile watch page (muted via JS hook) purely to mint BotGuard poToken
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
  }
}
