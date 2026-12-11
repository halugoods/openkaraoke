import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import '../data/karaoke_db.dart';

/// Client-side Luhn Mod-32 (Crockford Base32) + Server-Verified Commercial License Manager.
/// Zero HMAC secrets are ever stored in the client APK — prevents keygen reverse-engineering!
class LicenseState {
  final bool isActivated;
  final bool isTrial;
  final String email;
  final String code;
  final String plan; // 'trial' | 'lifetime' | 'monthly' | 'yearly'
  final String storeKey;
  final int? expiresAtMs;
  final String deviceId;

  const LicenseState({
    required this.isActivated,
    required this.isTrial,
    required this.email,
    required this.code,
    required this.plan,
    required this.storeKey,
    required this.deviceId,
    this.expiresAtMs,
  });

  bool get isExpired =>
      expiresAtMs != null && DateTime.now().millisecondsSinceEpoch > expiresAtMs!;

  String get maskedCode {
    if (code.length < 10) return code;
    return '${code.substring(0, 7)}-****-${code.substring(code.length - 4)}';
  }
}

class LicenseService {
  static const String crockfordAlpha = '0123456789ABCDEFGHJKMNPQRSTVWXYZ';
  static const _channel = MethodChannel('com.nusa.karaoke/system');

  final KaraokeStorage storage;
  LicenseState? _state;

  LicenseService(this.storage);

  LicenseState? get state => _state;
  bool get isReady => _state != null && _state!.isActivated && !_state!.isExpired;

  /// Mathematical Luhn Mod-32 check digit validation (catches typos & random bogus codes immediately).
  static String computeLuhnMod32Check(String body12) {
    const base = 32;
    int factor = 2;
    int sum = 0;
    for (int i = body12.length - 1; i >= 0; i--) {
      final cp = crockfordAlpha.indexOf(body12[i]);
      if (cp < 0) throw FormatException('Invalid char ${body12[i]}');
      int addend = factor * cp;
      factor = factor == 2 ? 1 : 2;
      addend = (addend ~/ base) + (addend % base);
      sum += addend;
    }
    final checkPoint = (base - (sum % base)) % base;
    return crockfordAlpha[checkPoint];
  }

  static bool validateLuhnMod32(String rawCode) {
    final clean = rawCode.toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');
    final stripped = clean.startsWith('OK') ? clean.substring(2) : clean;
    if (stripped.length != 13) return false;
    for (int i = 0; i < stripped.length; i++) {
      if (!crockfordAlpha.contains(stripped[i])) return false;
    }
    final body = stripped.substring(0, 12);
    return computeLuhnMod32Check(body) == stripped[12];
  }

  static String hashPin(String pin, String salt) {
    final bytes = utf8.encode('openkaraoke-pin-v1:$salt:$pin');
    return sha256.convert(bytes).toString();
  }

  Future<String> getOrCreateDeviceId() async {
    final existing = await storage.getSetting('device_id_hash');
    if (existing != null && existing.length >= 12) return existing;
    String rawHw = '';
    try {
      rawHw = (await _channel
              .invokeMethod<String>('getDeviceFingerprint')
              .timeout(const Duration(seconds: 2))) ??
          '';
    } catch (_) {}
    final seed = rawHw.isNotEmpty
        ? rawHw
        : 'ok-fallback-${DateTime.now().microsecondsSinceEpoch}';
    final hashed = sha256.convert(utf8.encode('ok-dev:$seed')).toString().substring(0, 24);
    await storage.setSetting('device_id_hash', hashed);
    return hashed;
  }

  Future<LicenseState> init() async {
    final deviceId = await getOrCreateDeviceId();
    final mode = await storage.getSetting('license_mode') ?? '';
    final email = await storage.getSetting('license_email') ?? '';
    final code = await storage.getSetting('license_code') ?? '';
    final plan = await storage.getSetting('license_plan') ?? 'trial';
    final storeKey = await storage.getSetting('store_key') ?? '';
    final exp = int.tryParse(await storage.getSetting('license_expires_at') ?? '');

    _state = LicenseState(
      isActivated: mode == 'licensed' || mode == 'trial',
      isTrial: mode == 'trial',
      email: email,
      code: code,
      plan: plan,
      storeKey: storeKey,
      expiresAtMs: exp,
      deviceId: deviceId,
    );
    return _state!;
  }

  Future<LicenseState> activateCommercial({
    required String workerUrl,
    required String licenseCode,
    String email = '',
    String cafeName = '',
  }) async {
    final trimmedEmail = email.trim().toLowerCase();
    final trimmedCode = licenseCode.trim().toUpperCase();
    if (!validateLuhnMod32(trimmedCode)) {
      throw Exception('Format atau checksum kode lisensi tidak valid. Periksa kembali kode OK-XXXX-XXXX-XXXX-C.');
    }

    final deviceId = await getOrCreateDeviceId();
    final base = workerUrl.trim().replaceAll(RegExp(r'/$'), '');
    final res = await http
        .post(
          Uri.parse('$base/api/license/activate'),
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode({
            if (trimmedEmail.isNotEmpty) 'email': trimmedEmail,
            'code': trimmedCode,
            'deviceId': deviceId,
            if (cafeName.trim().isNotEmpty) 'cafeName': cafeName.trim(),
          }),
        )
        .timeout(const Duration(seconds: 12));

    final data = jsonDecode(res.body) as Map<String, dynamic>;
    if (res.statusCode != 200 || data['success'] != true) {
      throw Exception((data['error'] as String?) ?? 'Aktivasi lisensi gagal');
    }

    final lic = data['license'] as Map<String, dynamic>;
    final resolvedEmail = (lic['email'] as String?)?.trim().isNotEmpty == true
        ? (lic['email'] as String).trim().toLowerCase()
        : trimmedEmail;
    final storeKey = (lic['storeKey'] as String?) ?? 'ok-kafe-${deviceId.substring(0, 6)}';
    final plan = (lic['plan'] as String?) ?? 'lifetime';
    final expMs = (lic['expiresAt'] as num?)?.toInt();

    await storage.setSetting('license_mode', 'licensed');
    await storage.setSetting('license_email', resolvedEmail);
    await storage.setSetting('license_code', (lic['code'] as String?) ?? trimmedCode);
    await storage.setSetting('license_plan', plan);
    await storage.setSetting('license_expires_at', expMs?.toString() ?? '');
    await storage.setSetting('license_sig', (lic['signature'] as String?) ?? '');
    await storage.setSetting('store_key', storeKey);

    _state = LicenseState(
      isActivated: true,
      isTrial: false,
      email: resolvedEmail,
      code: (lic['code'] as String?) ?? trimmedCode,
      plan: plan,
      storeKey: storeKey,
      expiresAtMs: expMs,
      deviceId: deviceId,
    );
    return _state!;
  }

  /// Starts a 7-day Trial/Demo session with a unique isolated storeKey per device.
  Future<LicenseState> activateTrial({
    required String email,
    required String cafeName,
  }) async {
    final deviceId = await getOrCreateDeviceId();
    final cleanEmail = email.trim().isEmpty ? 'demo@openkaraoke.app' : email.trim().toLowerCase();
    final slug = cafeName
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
        .replaceAll(RegExp(r'^-|-$'), '');
    final prefix = slug.isEmpty ? 'kafe' : slug.substring(0, slug.length > 12 ? 12 : slug.length);
    final uniqueStoreKey = 'ok-$prefix-${deviceId.substring(0, 6)}';
    final expMs = DateTime.now().add(const Duration(days: 7)).millisecondsSinceEpoch;

    await storage.setSetting('license_mode', 'trial');
    await storage.setSetting('license_email', cleanEmail);
    await storage.setSetting('license_code', 'TRIAL-7D');
    await storage.setSetting('license_plan', 'trial');
    await storage.setSetting('license_expires_at', '$expMs');
    await storage.setSetting('store_key', uniqueStoreKey);

    _state = LicenseState(
      isActivated: true,
      isTrial: true,
      email: cleanEmail,
      code: 'TRIAL-7D',
      plan: 'trial',
      storeKey: uniqueStoreKey,
      expiresAtMs: expMs,
      deviceId: deviceId,
    );
    return _state!;
  }

  /// Silent background check when online; tolerates offline periods cleanly.
  Future<bool> verifyOnlineIfPossible(String workerUrl) async {
    final s = _state;
    if (s == null || !s.isActivated || s.isTrial || s.code.isEmpty) return true;
    try {
      final base = workerUrl.trim().replaceAll(RegExp(r'/$'), '');
      final res = await http
          .post(
            Uri.parse('$base/api/license/verify'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({'code': s.code, 'deviceId': s.deviceId}),
          )
          .timeout(const Duration(seconds: 7));
      if (res.statusCode == 200) {
        final d = jsonDecode(res.body) as Map<String, dynamic>;
        if (d['valid'] == false) {
          await storage.setSetting('license_mode', '');
          _state = LicenseState(
            isActivated: false,
            isTrial: false,
            email: s.email,
            code: s.code,
            plan: s.plan,
            storeKey: s.storeKey,
            deviceId: s.deviceId,
          );
          return false;
        }
      }
    } catch (_) {
      // Offline grace period: keep working cleanly
    }
    return true;
  }

  Future<void> deactivateLocal() async {
    await storage.setSetting('license_mode', '');
    await storage.setSetting('license_code', '');
    await storage.setSetting('license_sig', '');
    await init();
  }
}
