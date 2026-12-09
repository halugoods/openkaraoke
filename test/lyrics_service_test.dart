import 'package:flutter_test/flutter_test.dart';
import 'package:openkaraoke/services/lyrics_service.dart';

void main() {
  test('cleans YouTube karaoke noise tags aggressively (piano, nada wanita, +2, etc.)', () {
    expect(
      LyricsService.cleanYoutubeTitle('NOAH - Separuh Aku (Karaoke No Vocal + Lirik) [HD]'),
      'NOAH - Separuh Aku',
    );
    expect(
      LyricsService.cleanYoutubeTitle('Repvblik - Sandiwara Cinta Piano Nada Wanita +2 Karaoke'),
      'Repvblik - Sandiwara Cinta',
    );
    expect(
      LyricsService.cleanYoutubeTitle('Dewa 19 – Kangen | Official Music Video'),
      'Dewa 19 - Kangen',
    );
  });

  test('extracts artist/title pairs in both orders', () {
    final pairs = LyricsService.extractPairs('Mahalini - Sisa Rasa');
    expect(pairs.length, 2);
    expect(pairs[0], ('Mahalini', 'Sisa Rasa'));
    expect(pairs[1], ('Sisa Rasa', 'Mahalini'));
  });

  test('parses timestamped LRC lines sorted by timeMs', () {
    const raw = '''
[00:15.50] Baris kedua
[00:05.20] Baris pertama
[01:02.100] Baris ketiga
''';
    final lines = LyricsService.parseLrc(raw);
    expect(lines.length, 3);
    expect(lines[0].timeMs, 5200);
    expect(lines[0].text, 'Baris pertama');
    expect(lines[1].timeMs, 15500);
    expect(lines[2].timeMs, 62100);
  });

  test('synthesizes timed lines proportionally from plain lyrics', () {
    const plain = 'Baris satu\nBaris dua lebih panjang sedikit\nBaris tiga\nBaris empat';
    final lines = LyricsService.synthesizeTimedLines(plain, const Duration(seconds: 200));
    expect(lines.length, 4);
    expect(lines.first.timeMs, 20000);
    expect(lines.last.timeMs, greaterThan(lines.first.timeMs));
  });

  test('extracts clean lyrics block from YouTube karaoke description', () {
    const desc = '''
Jangan lupa like comment share dan subscribe!
https://instagram.com/karaokekafe

Dan terjadi lagi
Kisah lama yang terulang kembali
Kau terluka lagi
Dari cinta rumit yang kau jalani
Aku ingin kau merasa
Kamu mengerti aku mengerti kamu
Aku ingin kau sadari
Cintamu bukanlah dia
Dengar laraku suara hati ini
Karena separuh aku dirimu
''';
    final extracted = LyricsService.extractLyricsFromDescription(desc);
    expect(extracted.contains('Dan terjadi lagi'), isTrue);
    expect(extracted.contains('subscribe'), isFalse);
    expect(extracted.contains('instagram'), isFalse);
  });
}
