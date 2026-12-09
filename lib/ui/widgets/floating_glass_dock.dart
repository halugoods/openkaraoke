import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../liquid_theme.dart';

/// Symmetric Top-Lit Liquid Glass Navigation Bar (Bottom Bar in Portrait, Left Rail in Landscape).
/// 5 strictly standalone destinations with crystal-clear icons + labels:
///  0: Beranda | 1: Pemutar | 2: Playlist | 3: Lirik | 4: Kuota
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
    (Icons.queue_music_rounded, 'Playlist'),
    (Icons.qr_code_rounded, 'Lirik'),
    (Icons.account_balance_wallet_outlined, 'Kuota'),
  ];

  @override
  Widget build(BuildContext context) {
    if (vertical) {
      return LiquidGlassBox(
        borderRadius: 28,
        blur: 28,
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 10),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: List.generate(_items.length, (i) {
            final active = currentIndex == i;
            final (icon, label) = _items[i];
            final badgeText = i == 2 && queueCount > 0 && !active
                ? '$queueCount'
                : (i == 4 && remainingSongs > 0 && !active ? '$remainingSongs' : null);

            return Padding(
              padding: EdgeInsets.only(bottom: i == _items.length - 1 ? 0 : 6),
              child: GestureDetector(
                onTap: () {
                  HapticFeedback.selectionClick();
                  onSelect(i);
                },
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 200),
                  curve: Curves.easeOutCubic,
                  width: 56,
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(18),
                    color: active ? LiquidColors.lime : Colors.transparent,
                  ),
                  child: Stack(
                    clipBehavior: Clip.none,
                    alignment: Alignment.center,
                    children: [
                      Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            icon,
                            size: 21,
                            color: active ? LiquidColors.inkDark : LiquidColors.ink,
                          ),
                          const SizedBox(height: 2),
                          Text(
                            label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 9.5,
                              fontWeight: FontWeight.w800,
                              color: active ? LiquidColors.inkDark : LiquidColors.muted,
                            ),
                          ),
                        ],
                      ),
                      if (badgeText != null)
                        Positioned(
                          top: -4,
                          right: 6,
                          child: _badge(badgeText),
                        ),
                    ],
                  ),
                ),
              ),
            );
          }),
        ),
      );
    }

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: LiquidGlassBox(
          borderRadius: 26,
          blur: 28,
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
          child: Row(
            children: List.generate(_items.length, (i) {
              final active = currentIndex == i;
              final (icon, label) = _items[i];
              final badgeText = i == 2 && queueCount > 0 && !active
                  ? '$queueCount'
                  : (i == 4 && remainingSongs > 0 && !active ? '$remainingSongs' : null);

              return Expanded(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () {
                    HapticFeedback.selectionClick();
                    onSelect(i);
                  },
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 200),
                    curve: Curves.easeOutCubic,
                    padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(20),
                      color: active ? LiquidColors.lime : Colors.transparent,
                    ),
                    child: Stack(
                      clipBehavior: Clip.none,
                      alignment: Alignment.center,
                      children: [
                        Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              icon,
                              size: 21,
                              color: active ? LiquidColors.inkDark : LiquidColors.ink,
                            ),
                            const SizedBox(height: 2),
                            Text(
                              label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w800,
                                color: active ? LiquidColors.inkDark : LiquidColors.muted,
                              ),
                            ),
                          ],
                        ),
                        if (badgeText != null)
                          Positioned(
                            top: -4,
                            right: 8,
                            child: _badge(badgeText),
                          ),
                      ],
                    ),
                  ),
                ),
              );
            }),
          ),
        ),
      ),
    );
  }

  Widget _badge(String text) {
    return Container(
      constraints: const BoxConstraints(minWidth: 16, minHeight: 16),
      padding: const EdgeInsets.symmetric(horizontal: 4),
      decoration: BoxDecoration(
        color: LiquidColors.lime,
        borderRadius: BorderRadius.circular(999),
      ),
      alignment: Alignment.center,
      child: Text(
        text,
        style: const TextStyle(
          fontSize: 9.5,
          fontWeight: FontWeight.w900,
          color: LiquidColors.inkDark,
        ),
      ),
    );
  }
}
