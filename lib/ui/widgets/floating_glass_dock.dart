import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../liquid_theme.dart';

/// Reference 1 — Floating Liquid Glass Navigation Bar (Bottom Pill in Portrait, Left Rail in Landscape).
/// 5 strictly standalone destinations: Beranda, Pemutar, Antrean, Lirik QR, Kuota.
class FloatingGlassDock extends StatelessWidget {
  final int currentIndex;
  final int queueCount;
  final int remainingSongs;
  final bool vertical;
  final ValueChanged<int> onSelect;

  const FloatingGlassDock({
    super.key,
    required this.currentIndex,
    required this.queueCount,
    required this.remainingSongs,
    required this.onSelect,
    this.vertical = false,
  });

  static const _items = [
    (Icons.home_rounded, 'Beranda'),
    (Icons.play_circle_outline_rounded, 'Pemutar'),
    (Icons.queue_music_rounded, 'Antrean'),
    (Icons.qr_code_rounded, 'Lirik QR'),
    (Icons.account_balance_wallet_outlined, 'Kuota'),
  ];

  @override
  Widget build(BuildContext context) {
    final children = List.generate(_items.length, (i) {
      final active = currentIndex == i;
      final (icon, label) = _items[i];
      final badgeText = i == 2 && queueCount > 0 && !active
          ? '$queueCount'
          : (i == 4 && remainingSongs > 0 && !active ? '$remainingSongs' : null);

      return Tooltip(
        message: label,
        child: GestureDetector(
          onTap: () {
            HapticFeedback.selectionClick();
            onSelect(i);
          },
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOutCubic,
            width: vertical ? 48 : 52,
            height: vertical ? 48 : 52,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: active ? LiquidColors.lime : Colors.transparent,
              boxShadow: active
                  ? [
                      BoxShadow(
                        color: LiquidColors.lime.withValues(alpha: 0.35),
                        blurRadius: 18,
                        offset: const Offset(0, 4),
                      ),
                    ]
                  : null,
            ),
            child: Stack(
              alignment: Alignment.center,
              children: [
                Icon(
                  icon,
                  size: vertical ? 22 : 24,
                  color: active ? LiquidColors.inkDark : LiquidColors.ink,
                ),
                if (badgeText != null)
                  Positioned(
                    top: 7,
                    right: 7,
                    child: Container(
                      constraints: const BoxConstraints(minWidth: 16, minHeight: 16),
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      decoration: BoxDecoration(
                        color: LiquidColors.lime,
                        borderRadius: BorderRadius.circular(999),
                      ),
                      alignment: Alignment.center,
                      child: Text(
                        badgeText,
                        style: const TextStyle(
                          fontSize: 9.5,
                          fontWeight: FontWeight.w900,
                          color: LiquidColors.inkDark,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      );
    });

    if (vertical) {
      return LiquidGlassBox(
        borderRadius: 999,
        blur: 28,
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 10),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            for (int i = 0; i < children.length; i++) ...[
              children[i],
              if (i != children.length - 1) const SizedBox(height: 8),
            ],
          ],
        ),
      );
    }

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 380),
        child: LiquidGlassBox(
          borderRadius: 999,
          blur: 28,
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: children,
          ),
        ),
      ),
    );
  }
}
