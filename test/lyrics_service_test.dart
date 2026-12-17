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

  test('rejects Hindi Devanagari YouTube ASR garbage ([संगीत]) on Indonesian songs', () {
    const hindiAsr = [
      LyricLine(timeMs: 7140, text: 'जय जय'),
      LyricLine(timeMs: 13100, text: '[संगीत]'),
      LyricLine(timeMs: 18995, text: '[संगीत]'),
      LyricLine(timeMs: 32750, text: '[संगीत]'),
      LyricLine(timeMs: 40610, text: '[संगीत]'),
      LyricLine(timeMs: 52400, text: '[संगीत]'),
    ];
    expect(LyricsService.isGarbageOrCorruptLyrics('Mahalini - Sisa Rasa', hindiAsr), isTrue);

    const cleanIndo = [
      LyricLine(timeMs: 8790, text: 'Ha-ah-ah-ah'),
      LyricLine(timeMs: 16770, text: 'Melihatmu bahagia, satu hal yang terindah'),
      LyricLine(timeMs: 24680, text: "Anug'rah cinta yang pernah kupunya"),
      LyricLine(timeMs: 32280, text: 'Kau buatku percaya ketulusan cinta'),
    ];
    expect(LyricsService.isGarbageOrCorruptLyrics('Mahalini - Sisa Rasa', cleanIndo), isFalse);
  });

  test('rejects TJ Karaoke channel promo descriptions and preserves Hangul song titles', () {
    expect(
      LyricsService.cleanYoutubeTitle('그대란정원 - 정은지 TJ 노래방'),
      '그대란정원 - 정은지',
    );
    const tjPromo = '''
그대란정원(힘쎈여자도봉순OST) -- 정은지
TJ 노래방 곡번호.48711
가요, 팝송, 발라드, 댄스, 힙합, 트로트, 노래방 인기곡 등 다양한 장르의 반주와
매일매일 업데이트되는 따끈따끈한 최신곡을 이용할 수 있습니다.
반주 / 반주곡 / 노래방 / MR / 엠알 / INST / instrumental
▶ ZillerSong Mobile : Android / IOS
''';
    expect(LyricsService.extractLyricsFromDescription(tjPromo, songTitle: '그대란정원 - 정은지'), '');
    expect(
      LyricsService.isGarbageOrCorruptLyrics('그대란정원 - 정은지', const [], plainLyrics: tjPromo),
      isTrue,
    );
  });
}
