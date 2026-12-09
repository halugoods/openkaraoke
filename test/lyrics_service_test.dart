import 'package:flutter_test/flutter_test.dart';
import 'package:openkaraoke/services/lyrics_service.dart';

void main() {
  test('cleans YouTube karaoke noise tags cleanly', () {
    expect(
      LyricsService.cleanYoutubeTitle('NOAH - Separuh Aku (Official Karaoke Lirik HD) [No Vocal]'),
      'NOAH - Separuh Aku',
    );
    expect(
      LyricsService.cleanYoutubeTitle('Dewa 19 - Kangen | Karaoke Tanpa Vokal 4K'),
      'Dewa 19 - Kangen',
    );
  });

  test('parses timestamped LRC lines sorted by timeMs', () {
    const sample = '''
[00:12.50] Dengar laraku
[00:16.00] Suara hati ini memanggil namamu
[00:08.25] Karena separuh aku dirimu
''';
    final lines = LyricsService.parseLrc(sample);
    expect(lines.length, 3);
    expect(lines[0].timeMs, 8250);
    expect(lines[0].text, 'Karena separuh aku dirimu');
    expect(lines[1].timeMs, 12500);
    expect(lines[2].timeMs, 16000);
  });
}
