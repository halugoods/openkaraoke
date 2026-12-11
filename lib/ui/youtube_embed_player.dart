import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';

/// Fallback YouTube IFrame WebView player used automatically whenever YouTube
/// blocks direct MP4 stream extraction (`403` / `LOGIN_REQUIRED` / PO-Token).
/// Exposes playback state, position, duration, seek, and ended events so
/// Lirik Live, Lirik Virtual (QR), and LiquidPlayerBar remain 100% synced.
class YoutubeEmbedController {
  final String videoId;
  final VoidCallback onStateUpdated;
  final VoidCallback onEnded;
  final void Function(String message) onError;

  WebViewController? _webCtrl;
  bool _disposed = false;
  bool isReady = false;
  bool isPlaying = false;
  Duration position = Duration.zero;
  Duration duration = Duration.zero;

  YoutubeEmbedController({
    required this.videoId,
    required this.onStateUpdated,
    required this.onEnded,
    required this.onError,
  });

  bool get isSupported => WebViewPlatform.instance != null;

  WebViewController? get webController => _webCtrl;

  Future<bool> init() async {
    if (!isSupported || _disposed) return false;
    try {
      final ctrl = WebViewController()
        ..setJavaScriptMode(JavaScriptMode.unrestricted)
        ..setBackgroundColor(const Color(0xFF06080F))
        ..addJavaScriptChannel(
          'OpenKaraokeYT',
          onMessageReceived: _handleJsMessage,
        );

      // Set media playback without user gesture on Android/WebKit if supported
      await ctrl.loadHtmlString(
        _buildEmbedHtml(videoId),
        baseUrl: 'https://www.youtube.com',
      );
      if (_disposed) return false;
      _webCtrl = ctrl;
      return true;
    } catch (_) {
      return false;
    }
  }

  void _handleJsMessage(JavaScriptMessage msg) {
    if (_disposed) return;
    try {
      final data = jsonDecode(msg.message) as Map<String, dynamic>;
      final type = data['type'] as String? ?? '';
      if (type == 'ready') {
        isReady = true;
        final durSec = (data['duration'] as num?)?.toDouble() ?? 0.0;
        if (durSec > 0) duration = Duration(milliseconds: (durSec * 1000).round());
        onStateUpdated();
      } else if (type == 'tick') {
        final tSec = (data['time'] as num?)?.toDouble() ?? 0.0;
        final dSec = (data['duration'] as num?)?.toDouble() ?? 0.0;
        final state = (data['state'] as num?)?.toInt() ?? -1;
        position = Duration(milliseconds: (tSec * 1000).round());
        if (dSec > 0) duration = Duration(milliseconds: (dSec * 1000).round());
        isPlaying = state == 1;
        onStateUpdated();
        if (state == 0) {
          onEnded();
        }
      } else if (type == 'error') {
        final code = data['code'];
        onError('Pemutar cadangan gagal memuat video (kode $code).');
      }
    } catch (_) {}
  }

  Future<void> play() async {
    if (_disposed || _webCtrl == null) return;
    isPlaying = true;
    await _webCtrl!.runJavaScript('window._okPlay && window._okPlay();');
    onStateUpdated();
  }

  Future<void> pause() async {
    if (_disposed || _webCtrl == null) return;
    isPlaying = false;
    await _webCtrl!.runJavaScript('window._okPause && window._okPause();');
    onStateUpdated();
  }

  Future<void> seekTo(Duration target) async {
    if (_disposed || _webCtrl == null) return;
    final sec = (target.inMilliseconds / 1000.0).toStringAsFixed(2);
    position = target;
    await _webCtrl!.runJavaScript('window._okSeek && window._okSeek($sec);');
    onStateUpdated();
  }

  void dispose() {
    _disposed = true;
    final ctrl = _webCtrl;
    _webCtrl = null;
    if (ctrl != null) {
      unawaited(ctrl.loadHtmlString('<html><body style="background:#06080F"></body></html>'));
    }
  }

  static String _buildEmbedHtml(String rawId) {
    final safeId = rawId.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '');
    return '''
<!DOCTYPE html>
<html>
<head>
<meta name="viewport" content="width=device-width, initial-scale=1.0, maximum-scale=1.0, user-scalable=no">
<style>
  html, body { margin:0; padding:0; width:100%; height:100%; background:#06080F; overflow:hidden; }
  #player { width:100%; height:100%; }
</style>
</head>
<body>
<div id="player"></div>
<script src="https://www.youtube.com/iframe_api"></script>
<script>
  var player;
  var lastState = -1;
  function post(obj) {
    try { OpenKaraokeYT.postMessage(JSON.stringify(obj)); } catch (e) {}
  }
  function onYouTubeIframeAPIReady() {
    player = new YT.Player('player', {
      videoId: '$safeId',
      width: '100%',
      height: '100%',
      playerVars: {
        autoplay: 1,
        controls: 0,
        disablekb: 1,
        fs: 0,
        modestbranding: 1,
        playsinline: 1,
        rel: 0,
        enablejsapi: 1,
        origin: 'https://www.youtube.com'
      },
      events: {
        onReady: function(e) {
          post({ type: 'ready', duration: e.target.getDuration() || 0 });
          e.target.playVideo();
        },
        onStateChange: function(e) {
          lastState = e.data;
          post({
            type: 'tick',
            state: e.data,
            time: (player && player.getCurrentTime) ? player.getCurrentTime() : 0,
            duration: (player && player.getDuration) ? player.getDuration() : 0
          });
        },
        onError: function(e) {
          post({ type: 'error', code: e.data });
        }
      }
    });
  }
  setInterval(function() {
    if (player && player.getCurrentTime && player.getPlayerState) {
      var st = player.getPlayerState();
      if (st === 1 || st !== lastState) {
        lastState = st;
        post({
          type: 'tick',
          state: st,
          time: player.getCurrentTime() || 0,
          duration: (player.getDuration ? player.getDuration() : 0) || 0
        });
      }
    }
  }, 250);
  window._okPlay = function() { if (player && player.playVideo) player.playVideo(); };
  window._okPause = function() { if (player && player.pauseVideo) player.pauseVideo(); };
  window._okSeek = function(sec) { if (player && player.seekTo) player.seekTo(sec, true); };
</script>
</body>
</html>
''';
  }
}

class YoutubeEmbedView extends StatelessWidget {
  final YoutubeEmbedController controller;

  const YoutubeEmbedView({super.key, required this.controller});

  @override
  Widget build(BuildContext context) {
    final wc = controller.webController;
    if (wc == null) {
      return const ColoredBox(color: Color(0xFF06080F));
    }
    return WebViewWidget(controller: wc);
  }
}
