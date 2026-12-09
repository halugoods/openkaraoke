import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart';

/// Native Android Kiosk, Smart Cast TV fallback & 1:1 Liquid Glass Dual-Screen TV WiFi Stage Server.
class TvMirrorService {
  static const _channel = MethodChannel('com.nusa.karaoke/system');
  static const int defaultPort = 8899;

  HttpServer? _server;
  final List<WebSocket> _tvSockets = [];
  String? _localIp;
  Map<String, dynamic> _lastState = {
    'type': 'lock',
    'cafeName': 'OpenKaraoke',
    'remaining': 0,
    'queue': <String>[],
  };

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

  static Future<bool> openCastSettings() async {
    try {
      return (await _channel.invokeMethod<bool>('openCastSettings')) ?? false;
    } catch (_) {
      return false;
    }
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
    String cafeName = 'OpenKaraoke',
    List<String> queue = const [],
  }) {
    _broadcast({
      'type': 'play',
      'url': streamUrl,
      'title': title,
      'cafeName': cafeName,
      'remaining': remainingSongs,
      'queue': queue,
    });
  }

  void pushControl(String action) => _broadcast({'type': action});

  void pushLock(int remainingSongs, {String cafeName = 'OpenKaraoke', List<String> queue = const []}) =>
      _broadcast({
        'type': 'lock',
        'cafeName': cafeName,
        'remaining': remainingSongs,
        'queue': queue,
      });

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

/// 1:1 Apple Liquid Glass × Neon Green (#D4FF1A) Cinema Stage Receiver for Smart TV / Proyektor.
const String _tvReceiverHtml = '''
<!doctype html>
<html lang="id">
<head>
<meta charset="utf-8"/>
<meta name="viewport" content="width=device-width,initial-scale=1"/>
<title>OpenKaraoke · Cinema Stage TV</title>
<style>
  *{box-sizing:border-box;margin:0;padding:0}
  html,body{
    width:100%;height:100%;background:#070905;color:#f8fafc;
    font-family:-apple-system,BlinkMacSystemFont,'SF Pro Display','Inter',system-ui,sans-serif;
    overflow:hidden;-webkit-font-smoothing:antialiased;
  }
  .ambient{
    position:fixed;inset:0;pointer-events:none;z-index:0;
    background:
      radial-gradient(ellipse 80% 42% at 50% 0%, rgba(212,255,26,0.24) 0%, rgba(194,250,12,0.07) 48%, rgba(7,9,5,0) 78%),
      linear-gradient(180deg, rgba(7,9,5,0.16) 0%, rgba(7,9,5,0.75) 60%, rgba(7,9,5,0.96) 100%);
  }
  .glass{
    background:linear-gradient(180deg, rgba(255,255,255,0.13) 0%, rgba(18,22,14,0.64) 48%, rgba(10,12,8,0.82) 100%);
    backdrop-filter:blur(26px) saturate(180%);
    -webkit-backdrop-filter:blur(26px) saturate(180%);
    border:1px solid rgba(255,255,255,0.20);
    box-shadow:inset 0 1px 0 rgba(255,255,255,0.25), 0 24px 60px rgba(0,0,0,0.55);
  }
  #vid{position:fixed;inset:0;width:100vw;height:100vh;object-fit:contain;background:#000;display:none;z-index:2}
  #hud-bar{
    position:fixed;top:24px;left:28px;right:28px;z-index:10;
    display:flex;align-items:center;justify-content:space-between;gap:16px;pointer-events:none;
  }
  .pill{border-radius:999px;padding:11px 22px;display:inline-flex;align-items:center;gap:12px}
  .mic-dot{
    width:32px;height:32px;border-radius:999px;background:#d4ff1a;color:#070905;
    display:flex;align-items:center;justify-content:center;font-weight:900;font-size:15px;
  }
  .brand-name{font-size:17px;font-weight:900;letter-spacing:-0.02em}
  .quota-val{font-size:15px;font-weight:800;color:#d4ff1a}
  #idle{
    position:fixed;inset:0;z-index:5;display:flex;align-items:center;justify-content:center;padding:40px;
  }
  .idle-card{
    max-width:680px;width:100%;border-radius:36px;padding:48px 44px;text-align:center;
    display:flex;flex-direction:column;align-items:center;gap:18px;
  }
  .idle-ico{
    width:92px;height:92px;border-radius:28px;background:#d4ff1a;color:#070905;
    display:flex;align-items:center;justify-content:center;
    box-shadow:0 0 54px rgba(212,255,26,0.34);
  }
  .idle-card h1{font-size:44px;font-weight:900;letter-spacing:-0.03em}
  .idle-card p{font-size:19px;color:rgba(248,250,252,0.62);line-height:1.5;max-width:520px}
  #now-banner{
    position:fixed;left:28px;right:28px;bottom:24px;z-index:10;display:none;
    border-radius:24px;padding:16px 24px;align-items:center;justify-content:space-between;gap:20px;
  }
  .now-t{font-size:20px;font-weight:900;color:#fff}
  .now-q{font-size:14px;color:rgba(248,250,252,0.65)}
</style>
</head>
<body>
  <div class="ambient"></div>
  <video id="vid" autoplay playsinline></video>

  <header id="hud-bar">
    <div class="glass pill">
      <div class="mic-dot">&#9835;</div>
      <div class="brand-name" id="cafe-name">OpenKaraoke</div>
    </div>
    <div class="glass pill">
      <div class="quota-val" id="hud">Sisa Kuota: 0 Lagu</div>
    </div>
  </header>

  <section id="idle">
    <div class="glass idle-card">
      <div class="idle-ico">
        <svg width="46" height="46" viewBox="0 0 24 24" fill="currentColor"><path d="M12 14c1.66 0 3-1.34 3-3V5c0-1.66-1.34-3-3-3S9 3.34 9 5v6c0 1.66 1.34 3 3 3zm5.91-3c-.49 0-.9.36-.98.85C16.52 14.2 14.47 16 12 16s-4.52-1.8-4.93-4.15c-.08-.49-.49-.85-.98-.85-.61 0-1.09.54-1 1.14.49 3 2.89 5.35 5.91 5.78V20c0 .55.45 1 1 1s1-.45 1-1v-2.08c3.02-.43 5.42-2.78 5.91-5.78.1-.6-.39-1.14-1-1.14z"/></svg>
      </div>
      <h1>Siap Bernyanyi</h1>
      <p>Pilih lagu favorit ke Playlist dan bayar QRIS langsung lewat tablet OpenKaraoke di meja.</p>
    </div>
  </section>

  <footer class="glass" id="now-banner">
    <div class="now-t" id="now-title">Sedang Diputar</div>
    <div class="now-q" id="now-next">Playlist berikutnya</div>
  </footer>

  <script>
    const vid = document.getElementById('vid');
    const idle = document.getElementById('idle');
    const hud = document.getElementById('hud');
    const cafeName = document.getElementById('cafe-name');
    const nowBanner = document.getElementById('now-banner');
    const nowTitle = document.getElementById('now-title');
    const nowNext = document.getElementById('now-next');

    function connect() {
      const ws = new WebSocket((location.protocol==='https:'?'wss://':'ws://') + location.host + '/ws');
      ws.onmessage = (e) => {
        const m = JSON.parse(e.data);
        if (m.cafeName) cafeName.textContent = m.cafeName;
        if (typeof m.remaining === 'number') hud.textContent = 'Sisa Kuota: ' + m.remaining + ' Lagu';
        if (Array.isArray(m.queue)) {
          nowNext.textContent = m.queue.length ? ('Berikutnya: ' + m.queue[0]) : 'Tambahkan lagu lewat tablet';
        }
        if (m.type === 'play' && m.url) {
          idle.style.display = 'none';
          vid.style.display = 'block';
          nowBanner.style.display = 'flex';
          nowTitle.textContent = m.title || 'Sedang Diputar';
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
          nowBanner.style.display = 'none';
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
