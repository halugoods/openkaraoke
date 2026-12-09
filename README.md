# OpenKaraoke

Pay-per-song cafe & lounge karaoke app built with **Flutter**, styled in **Apple Liquid Glass × Neon Green (`#D4FF1A`)**, supporting **Portrait & Landscape** on phones and tablets.

## Features

- **5 Standalone Navigation Pages** (Floating Liquid Glass Bottom Dock in Portrait, Left Rail in Landscape):
  1. **Beranda** — Curated cafe karaoke catalog, instant YouTube search (karaoke-filtered or vocal), genre chips, and clean borderless song list.
  2. **Pemutar** — Ad-free HD karaoke video player with synchronized live lyrics toggle, Cinema Split view in Landscape, and floating Liquid Glass media controls.
  3. **Antrean** — Now Playing card with quick skip, numbered Up Next queue, move-to-top priority (`prioritizeInQueue`), and remove actions.
  4. **Lirik QR** — Dedicated Guest Phone Live Lyrics hub: scannable high-contrast QR Code (works over 4G/5G cellular or cafe WiFi via serverless WebSocket), live connected phone counter, plus Wireless Cast & LAN Smart TV mirror controls.
  5. **Kuota & Pengaturan** — Song credit wallet, quick package top-up (`3 / 5 / 10 / 15` songs) via dynamic **QRIS Auto-Verify** or **Cashier PIN**, and PIN-protected Owner Panel (pricing, serverless QRIS setup, Android Kiosk Lock, and daily revenue summary).
- **Strict Pay-per-Song Quota Engine**:
  - Automatically locks playback when remaining credits reach `0`.
  - Deduplicates QRIS transactions by `txId`.
  - Anti-abuse skip rule (charges credit after 45s played; free immediate skip).
- **Live Guest Phone Lyrics**:
  - Automatic `.lrc` timestamped lyrics fetching via LRCLIB + live WebSocket broadcast to a matching Liquid Glass mobile web view.

## Getting Started

```bash
flutter pub get
dart analyze
flutter test
flutter build apk --debug --target-platform android-arm64
```

## Default PINs (Change in Owner Panel)

- **Owner PIN:** `000000`
- **Cashier PIN:** `123456`
