import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:ledor/features/rsvp_reader/data/services/embedded_voice/speech_audio.dart';
import 'package:ledor/features/rsvp_reader/data/services/embedded_voice/speech_encoder.dart';
import 'package:ledor/features/rsvp_reader/data/services/embedded_voice/speech_script.dart';

List<String> _split(String text) => [
      for (final p in splitIntoPieces(text)) text.substring(p.start, p.end),
    ];

void main() {
  group('splitIntoPieces', () {
    test('breaks at sentence ends, not at abbreviations or initials', () {
      expect(
        _split('She thanked Dr. Hale and J. R. Moss for the help. '
            'Then they all went back to the old harbour.'),
        [
          'She thanked Dr. Hale and J. R. Moss for the help.',
          'Then they all went back to the old harbour.',
        ],
      );
    });

    test('a quote the sentence continues after is not an end', () {
      expect(
        _split('"Bring the lantern over here!" he shouted from the pier.'),
        hasLength(1),
      );
    });

    test('short sentences ride with the next one', () {
      expect(_split('Yes. No. We should leave before the tide.'), hasLength(1));
    });

    test('paragraphs always break, and headings pause longer', () {
      final pieces = splitIntoPieces('The Storm\nIt began at noon.\nThen rain.');
      expect(pieces, hasLength(3));
      expect(pieces[0].pause, greaterThan(pieces[1].pause));
      expect(pieces[1].pause, greaterThan(pieces[2].pause));
    });
  });

  test('alignWords spreads rewritten words over what they replaced', () {
    const source = 'In 1912, he paid \$3 today';
    const spoken = 'In nineteen twelve, he paid three dollars today';
    final aligned = alignWords(source, spoken);
    String wordAt(String s, int i) => s.substring(i).split(' ').first;
    expect(
      {
        for (final e in aligned.entries)
          wordAt(spoken, e.key): wordAt(source, e.value),
      },
      {
        'In': 'In', 'nineteen': '1912,', 'twelve,': '1912,', 'he': 'he', //
        'paid': 'paid', 'three': r'$3', 'dollars': r'$3', 'today': 'today',
      },
    );
  });

  test('finishSpeech trims silence and times words from the durations', () {
    // start token, three phonemes, closing token, end token.
    final durations = [3, 10, 10, 10, 1, 4];
    final waveform = Float32List(38 * 600);
    waveform.fillRange(3 * 600, 33 * 600, 0.5);
    final audio = finishSpeech(
      SpeechUnit(Int64List(6), 3, const [(0, 0), (2, 5)], 0.5),
      waveform,
      durations,
    );
    // 30 frames of speech, 30 ms kept on each side, half a second after.
    expect(audio.seconds, closeTo(0.75 + 0.06 + 0.5, 0.001));
    expect(audio.words.first.$1, closeTo(0.03, 0.001));
    expect(audio.words.last.$1, closeTo(0.53, 0.001));
  });

  test('speedsFor reaches every rate the reader offers', () {
    expect(speedsFor(1), (model: 1.0, stretch: 1.0));
    for (var rate = 0.5; rate <= 3; rate += 0.25) {
      final speeds = speedsFor(rate);
      expect(speeds.model, inInclusiveRange(0.5, 2.0));
      expect(speeds.stretch, greaterThanOrEqualTo(1 - 1e-9));
      if (rate < 1.9) expect(speeds.stretch, closeTo(1, 1e-9));
    }
    expect(speedsFor(3).stretch, closeTo(3 / 1.93, 1e-9));
  });
}
