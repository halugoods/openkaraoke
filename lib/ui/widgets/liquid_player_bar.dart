import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../services/lyrics_service.dart';
import '../../services/quota_engine.dart';
import '../liquid_theme.dart';

/// Reference 2 — Floating Apple Liquid Glass Media Control Pill.
class LiquidPlayerBar extends StatelessWidget {
  final KaraokeTrack? track;
  final bool isPlaying;
  final double progress; // 0..1 fallback
  final ValueListenable<double>? progressListenable;
  final ValueListenable<Duration>? positionListenable;
  final ValueListenable<Duration>? durationListenable;
  final VoidCallback onTogglePlay;
  final VoidCallback onSkip;
  final VoidCallback onRestart;
  final VoidCallback onOpenQrLyrics;
  final VoidCallback onOpenQueue;
  final VoidCallback onToggleVideoFullscreen;

  const LiquidPlayerBar({
    super.key,
    required this.track,
    required this.isPlaying,
    this.progress = 0.0,
    this.progressListenable,
    this.positionListenable,
    this.durationListenable,
    required this.onTogglePlay,
    required this.onSkip,
    required this.onRestart,
    required this.onOpenQrLyrics,
    required this.onOpenQueue,
    required this.onToggleVideoFullscreen,
  });

  static String formatDuration(Duration d) {
    final totalSec = d.inSeconds < 0 ? 0 : d.inSeconds;
    final h = totalSec ~/ 3600;
    final m = (totalSec % 3600) ~/ 60;
    final s = totalSec % 60;
    final mm = m.toString().padLeft(2, '0');
    final ss = s.toString().padLeft(2, '0');
    return h > 0 ? '$h:$mm:$ss' : '$mm:$ss';
  }

  @override
  Widget build(BuildContext context) {
    final cleanTitle = track != null ? LyricsService.cleanYoutubeTitle(track!.title) : 'Pilih Lagu Karaoke';
    final sub = track?.channel ?? 'Bayar QRIS atau pilih dari daftar';

    return LayoutBuilder(
      builder: (context, box) {
        final compact = box.maxWidth < 490;
        return LiquidGlassBox(
          borderRadius: 999,
          blur: 11,
          useSharedGroup: false,
          padding: EdgeInsets.symmetric(horizontal: compact ? 10 : 16, vertical: 8),
          child: Row(
            children: [
              if (!compact)
                _ctrlBtn(Icons.fast_rewind_rounded, onRestart),
              _ctrlBtn(
                isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
                onTogglePlay,
                size: 26,
                color: LiquidColors.lime,
              ),
              _ctrlBtn(Icons.fast_forward_rounded, onSkip),
              const SizedBox(width: 6),
              // Embedded Dark-Glass Now Playing Mini Pill (Reference 2 centerpiece!)
              Expanded(
                child: Container(
                  padding: const EdgeInsets.fromLTRB(8, 7, 10, 7),
                  decoration: BoxDecoration(
                    color: const Color(0xB8070905),
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(color: const Color(0x26FFFFFF)),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        children: [
                          ClipRRect(
                            borderRadius: BorderRadius.circular(8),
                            child: track != null
                                ? Image.network(
                                    track!.thumbnailUrl,
                                    width: 32,
                                    height: 32,
                                    cacheWidth: 96,
                                    cacheHeight: 96,
                                    filterQuality: FilterQuality.low,
                                    fit: BoxFit.cover,
                                    errorBuilder: (_, __, ___) => _miniFallbackArt(),
                                  )
                                : _miniFallbackArt(),
                          ),
                          const SizedBox(width: 9),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  cleanTitle.isEmpty ? (track?.title ?? 'Siap Bernyanyi') : cleanTitle,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w800,
                                    color: Colors.white,
                                  ),
                                ),
                                Text(
                                  sub,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 10.5,
                                    color: LiquidColors.muted,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          if (track != null && positionListenable != null) ...[
                            const SizedBox(width: 8),
                            ValueListenableBuilder<Duration>(
                              valueListenable: positionListenable!,
                              builder: (_, pos, __) {
                                final dur = (durationListenable != null && durationListenable!.value > Duration.zero)
                                    ? durationListenable!.value
                                    : track!.duration;
                                return Text.rich(
                                  TextSpan(
                                    children: [
                                      TextSpan(
                                        text: formatDuration(pos),
                                        style: const TextStyle(
                                          fontSize: 10.5,
                                          fontWeight: FontWeight.w800,
                                          color: LiquidColors.lime,
                                          fontFeatures: [FontFeature.tabularFigures()],
                                        ),
                                      ),
                                      TextSpan(
                                        text: ' / ${formatDuration(dur)}',
                                        style: const TextStyle(
                                          fontSize: 10.5,
                                          fontWeight: FontWeight.w600,
                                          color: LiquidColors.muted,
                                          fontFeatures: [FontFeature.tabularFigures()],
                                        ),
                                      ),
                                    ],
                                  ),
                                );
                              },
                            ),
                          ],
                          if (!compact) ...[
                            const SizedBox(width: 6),
                            Icon(
                              Icons.graphic_eq_rounded,
                              size: 18,
                              color: isPlaying ? LiquidColors.lime : LiquidColors.muted,
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 5),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(4),
                        child: progressListenable != null
                            ? ValueListenableBuilder<double>(
                                valueListenable: progressListenable!,
                                builder: (_, val, __) => LinearProgressIndicator(
                                  value: val.clamp(0.0, 1.0),
                                  minHeight: 2.5,
                                  backgroundColor: const Color(0x26FFFFFF),
                                  valueColor: const AlwaysStoppedAnimation<Color>(LiquidColors.lime),
                                ),
                              )
                            : LinearProgressIndicator(
                                value: progress.clamp(0.0, 1.0),
                                minHeight: 2.5,
                                backgroundColor: const Color(0x26FFFFFF),
                                valueColor: const AlwaysStoppedAnimation<Color>(LiquidColors.lime),
                              ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 6),
              _ctrlBtn(Icons.qr_code_rounded, onOpenQrLyrics, tooltip: 'QR Lirik di HP'),
              if (!compact)
                _ctrlBtn(Icons.queue_music_rounded, onOpenQueue, tooltip: 'Antrean'),
              _ctrlBtn(Icons.fullscreen_rounded, onToggleVideoFullscreen, tooltip: 'Video Layar Penuh'),
            ],
          ),
        );
      },
    );
  }

  Widget _miniFallbackArt() {
    return Container(
      width: 32,
      height: 32,
      color: LiquidColors.limeSoft,
      child: const Icon(Icons.mic_rounded, size: 18, color: LiquidColors.lime),
    );
  }

  Widget _ctrlBtn(IconData icon, VoidCallback onTap, {double size = 21, Color? color, String? tooltip}) {
    final btn = InkWell(
      borderRadius: BorderRadius.circular(999),
      onTap: () {
        HapticFeedback.selectionClick();
        onTap();
      },
      child: Padding(
        padding: const EdgeInsets.all(7),
        child: Icon(icon, size: size, color: color ?? LiquidColors.ink),
      ),
    );
    return tooltip != null ? Tooltip(message: tooltip, child: btn) : btn;
  }
}
