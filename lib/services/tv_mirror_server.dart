import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart';

/// Native Android Kiosk & Wireless Cast bridge + Lightweight LAN Dual-Screen TV Server.
class TvMirrorService {
  static const _channel = MethodChannel('com.nusa.karaoke/system');
  static const int defaultPort = 8899;

  HttpServer? _server;
  final List<WebSocket> _tvSockets = [];
  String? _localIp;
  Map<String, dynamic> _lastState = {'type': 'lock', 'remaining': 0};

  bool get isRunning => _server != null;
  int get connectedTvCount => _tvSockets.length;
  String? get tvUrl => _localIp != null ? 'http://$_localIp:$defaultPort/tv' : null;

  static Future<bool> startKiosk() async {
    try {
      return (await _channel.invokeMethod<bool>('startKiosk')) ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<void> stopKiosk() async {
    try {
      await _channel.invokeMethod('stopKiosk');
    } catch (_) {}
  }

  static Future<void> openCastSettings() async {
    try {
      await _channel.invokeMethod('openCastSettings');
    } catch (_) {}
  }

  Future<String?> startLanServer() async {
    if (_server != null) return tvUrl;
    _localIp = await _detectLanIp();
    _server = await HttpServer.bind(InternetAddress.anyIPv4, defaultPort, shared: true);
    _server!.listen((HttpRequest req) async {
      if (req.uri.path == '/ws' && WebSocketTransformer.isUpgradeRequest(req)) {
        final ws = await WebSocketTransformer.upgrade(req);
        _tvSockets.add(ws);
        ws.add(jsonEncode(_lastState));
        ws.done.then((_) => _tvSockets.remove(ws));
        return;
      }
      if (req.uri.path == '/' || req.uri.path == '/tv') {
        req.response.headers.contentType = ContentType.html;
        req.response.write(_tvReceiverHtml);
        await req.response.close();
        return;
      }
      req.response.statusCode = HttpStatus.notFound;
      await req.response.close();
    });
    return tvUrl;
  }

  Future<void> stopLanServer() async {
    for (final ws in List<WebSocket>.from(_tvSockets)) {
      await ws.close();
    }
    _tvSockets.clear();
    await _server?.close(force: true);
    _server = null;
  }

  void pushPlay({
    required String streamUrl,
    required String title,
    required int remainingSongs,
  }) {
    _broadcast({
      'type': 'play',
      'url': streamUrl,
      'title': title,
      'remaining': remainingSongs,
    });
  }

  void pushControl(String action) => _broadcast({'type': action});

  void pushLock(int remainingSongs) =>
      _broadcast({'type': 'lock', 'remaining': remainingSongs});

  void _broadcast(Map<String, dynamic> msg) {
    _lastState = msg;
    final raw = jsonEncode(msg);
    for (final ws in List<WebSocket>.from(_tvSockets)) {
      try {
        ws.add(raw);
      } catch (_) {
        _tvSockets.remove(ws);
      }
    }
  }

  Future<String?> _detectLanIp() async {
    try {
      final ifaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      for (final iface in ifaces) {
        for (final addr in iface.addresses) {
          if (!addr.isLoopback && !addr.address.startsWith('169.254.')) {
            return addr.address;
          }
        }
      }
    } catch (_) {}
    return '127.0.0.1';
  }
}

const String _tvReceiverHtml = '''
<!doctype html>
<html lang="id">
<head>
<meta charset="utf-8"/>
<meta name="viewport" content="width=device-width,initial-scale=1"/>
<title>Karaoke Stage TV</title>
<style>
  *{box-sizing:border-box;margin:0;padding:0}
  html,body{width:100%;height:100%;background:#090d16;color:#f8fafc;font-family:system-ui,-apple-system,sans-serif;overflow:hidden}
  #vid{width:100vw;height:100vh;object-fit:contain;background:#000;display:none}
  #idle{position:fixed;inset:0;display:flex;flex-direction:column;align-items:center;justify-content:center;gap:14px;text-align:center;padding:32px}
  #idle h1{font-size:44px;font-weight:900;letter-spacing:-0.03em}
  #idle p{font-size:20px;color:#94a3b8}
  #hud{position:fixed;top:20px;right:24px;background:rgba(15,23,42,0.82);border:1px solid #1e293b;padding:10px 18px;border-radius:12px;font-weight:700;font-size:15px;color:#10b981}
</style>
</head>
<body>
  <video id="vid" autoplay playsinline controls></video>
  <div id="idle">
    <h1>Siap Bernyanyi</h1>
    <p>Pilih lagu &amp; bayar QRIS lewat tablet karaoke di meja.</p>
  </div>
  <div id="hud">Sisa Kuota: 0 Lagu</div>
  <script>
    const vid = document.getElementById('vid');
    const idle = document.getElementById('idle');
    const hud = document.getElementById('hud');
    function connect() {
      const ws = new WebSocket((location.protocol==='https:'?'wss://':'ws://') + location.host + '/ws');
      ws.onmessage = (e) => {
        const m = JSON.parse(e.data);
        if (typeof m.remaining === 'number') hud.textContent = 'Sisa Kuota: ' + m.remaining + ' Lagu';
        if (m.type === 'play' && m.url) {
          idle.style.display = 'none';
          vid.style.display = 'block';
          vid.src = m.url;
          vid.play().catch(()=>{});
        } else if (m.type === 'pause') {
          vid.pause();
        } else if (m.type === 'resume') {
          vid.play().catch(()=>{});
        } else if (m.type === 'lock') {
          vid.pause();
          vid.removeAttribute('src');
          vid.style.display = 'none';
          idle.style.display = 'flex';
        }
      };
      ws.onclose = () => setTimeout(connect, 2000);
    }
    connect();
  </script>
</body>
</html>
''';
