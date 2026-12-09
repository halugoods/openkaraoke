import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import '../liquid_theme.dart';

class ParsedQrisInfo {
  final String rawPayload;
  final String merchantName;
  final String merchantCity;

  const ParsedQrisInfo({
    required this.rawPayload,
    required this.merchantName,
    required this.merchantCity,
  });

  String get displayLabel =>
      merchantCity.isNotEmpty ? '$merchantName · $merchantCity' : merchantName;
}

/// Validates and extracts Merchant Name (Tag 59) & City (Tag 60) from an EMVCo QRIS string.
ParsedQrisInfo? parseEmvQris(String raw) {
  final s = raw.trim();
  if (!s.startsWith('000201') || s.length < 40) return null;
  // Walk top-level TLV fields to extract Tag 59 & Tag 60 safely
  int i = 0;
  String name = '';
  String city = '';
  bool sawCrc = false;
  while (i + 4 <= s.length) {
    final tag = s.substring(i, i + 2);
    final len = int.tryParse(s.substring(i + 2, i + 4));
    if (len == null || len < 0 || i + 4 + len > s.length) return null;
    final val = s.substring(i + 4, i + 4 + len);
    if (tag == '59') name = val.trim();
    if (tag == '60') city = val.trim();
    if (tag == '63' && len == 4) sawCrc = true;
    i += 4 + len;
  }
  if (!sawCrc) return null;
  return ParsedQrisInfo(
    rawPayload: s,
    merchantName: name.isNotEmpty ? name : 'Merchant QRIS',
    merchantCity: city,
  );
}

/// Picks a QRIS image from gallery and extracts the static EMVCo QRIS string automatically.
Future<ParsedQrisInfo?> pickQrisFromGallery(BuildContext context) async {
  final picker = ImagePicker();
  final picked = await picker.pickImage(source: ImageSource.gallery);
  if (picked == null) return null;

  final ctrl = MobileScannerController();
  try {
    final capture = await ctrl.analyzeImage(picked.path);
    if (capture != null) {
      for (final barcode in capture.barcodes) {
        final raw = barcode.rawValue;
        if (raw != null) {
          final parsed = parseEmvQris(raw);
          if (parsed != null) return parsed;
        }
      }
    }
  } finally {
    await ctrl.dispose();
  }
  return null;
}

/// Live Camera QRIS Scanner Modal in Apple Liquid Glass × Neon Green.
class QrisScannerSheet extends StatefulWidget {
  const QrisScannerSheet({super.key});

  @override
  State<QrisScannerSheet> createState() => _QrisScannerSheetState();
}

class _QrisScannerSheetState extends State<QrisScannerSheet> {
  final _ctrl = MobileScannerController(
    detectionSpeed: DetectionSpeed.noDuplicates,
    formats: const [BarcodeFormat.qrCode],
  );
  bool _done = false;
  String? _err;

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _onDetect(BarcodeCapture capture) {
    if (_done) return;
    for (final b in capture.barcodes) {
      final raw = b.rawValue;
      if (raw == null) continue;
      final parsed = parseEmvQris(raw);
      if (parsed != null) {
        _done = true;
        HapticFeedback.mediumImpact();
        Navigator.of(context).pop(parsed);
        return;
      } else {
        setState(() => _err = 'QR terdeteksi bukan format QRIS yang valid.');
      }
    }
  }

  Future<void> _pickGallery() async {
    final parsed = await pickQrisFromGallery(context);
    if (!mounted) return;
    if (parsed != null) {
      _done = true;
      HapticFeedback.mediumImpact();
      Navigator.of(context).pop(parsed);
    } else {
      setState(() => _err = 'Tidak ditemukan QRIS valid pada gambar tersebut.');
    }
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 20),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460, maxHeight: 620),
        child: LiquidGlassBox(
          borderRadius: 28,
          blur: 28,
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const Expanded(
                    child: Text(
                      'Scan QRIS Statis Toko',
                      style: TextStyle(fontSize: 18, fontWeight: FontWeight.w900),
                    ),
                  ),
                  GlassCircleButton(
                    icon: Icons.close_rounded,
                    size: 36,
                    onTap: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              const Text(
                'Arahkan kamera ke papan/gambar QRIS toko atau pilih langsung dari galeri.',
                style: TextStyle(fontSize: 12.5, color: LiquidColors.muted),
              ),
              const SizedBox(height: 14),
              Expanded(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(20),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      MobileScanner(controller: _ctrl, onDetect: _onDetect),
                      Center(
                        child: Container(
                          width: 220,
                          height: 220,
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(22),
                            border: Border.all(color: LiquidColors.lime, width: 2.5),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              if (_err != null) ...[
                const SizedBox(height: 10),
                Text(
                  _err!,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: LiquidColors.danger, fontSize: 12.5),
                ),
              ],
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: _pickGallery,
                style: OutlinedButton.styleFrom(
                  foregroundColor: LiquidColors.lime,
                  side: const BorderSide(color: LiquidColors.lime),
                  padding: const EdgeInsets.symmetric(vertical: 13),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                ),
                icon: const Icon(Icons.photo_library_outlined, size: 18),
                label: const Text('Pilih Gambar QRIS dari Galeri', style: TextStyle(fontWeight: FontWeight.w800)),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
