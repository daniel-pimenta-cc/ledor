import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:ledor/features/rsvp_reader/data/services/embedded_voice/english_phonemizer.dart';
import 'package:ledor/features/rsvp_reader/data/services/embedded_voice/speech_encoder.dart';

Uint8List _asset(String name) =>
    File('assets/voice/$name').readAsBytesSync();

PhonemizerData _data() => (
      gold: _asset('gold.txt'),
      silver: _asset('silver.txt'),
      cmu: _asset('cmu.txt'),
      tagger: _asset('tagger.bin'),
      speller: _asset('speller.bin'),
    );

void main() {
  final phonemizer = EnglishPhonemizer(_data());

  group('matches the Python pipeline the voice was trained with', () {
    // Written by KittenTTS' own front end. The sentences are ours.
    final cases = jsonDecode(
      File('test/fixtures/english_phonemes.json').readAsStringSync(),
    ) as List;
    for (final c in cases.cast<Map<String, dynamic>>()) {
      test(c['text'] as String, () {
        final result = phonemizer(c['text'] as String);
        expect(result.text, c['spoken']);
        expect(result.phonemes, c['phonemes']);
      });
    }
  });

  test('text without anything to say yields no phonemes', () {
    expect(phonemizer('').phonemes, isEmpty);
    expect(phonemizer('* * *').phonemes, isEmpty);
    expect(phonemizer('Привет 漢字').phonemes, isEmpty);
  });

  group('encodeSpeech', () {
    test('keeps every unit within what the model accepts', () {
      final text = List.filled(40, 'the river turned slowly').join(' ');
      final units = encodeSpeech(phonemizer, text, pause: 0.3);
      expect(units.length, greaterThan(1));
      for (final unit in units) {
        expect(unit.phonemeCount, lessThanOrEqualTo(maxPhonemes));
        expect(unit.ids.length, unit.phonemeCount + 3);
      }
      expect(units.last.pause, 0.3);
    });

    test('quick start sends the first clause ahead of a long sentence', () {
      const text = 'When the storm finally reached the northern coast of the '
          'island, nobody in the village was still awake to see the boats '
          'break loose from the pier and drift away.';
      final whole = encodeSpeech(phonemizer, text, pause: 0.3);
      final quick =
          encodeSpeech(phonemizer, text, pause: 0.3, quickStart: true);
      expect(whole, hasLength(1));
      expect(quick, hasLength(2));
      expect(
        quick.expand((u) => u.words.map((w) => w.$2)),
        whole.single.words.map((w) => w.$2),
      );
    });

    test('an absurdly long ordinal is spelled out, not a crash', () {
      final units = encodeSpeech(phonemizer, 'x${'9' * 20}th', pause: 0);
      expect(units.single.words, isNotEmpty);
    });

    test('words point at where they start in the source', () {
      const text = "In 1912, Dr. Hale didn't leave.";
      final unit = encodeSpeech(phonemizer, text, pause: 0).single;
      expect(
        [for (final (_, offset) in unit.words) text.substring(offset).split(' ').first],
        ['In', '1912,', 'Dr.', 'Hale', "didn't", 'leave.'],
      );
    });
  });

  test('the isolate answers like a direct call', () async {
    final encoder = await SpeechEncoder.spawn(_data());
    addTearDown(encoder.close);
    final units = await encoder.encode('A quiet morning.', pause: 0.1);
    final direct = encodeSpeech(phonemizer, 'A quiet morning.', pause: 0.1);
    expect(units.single.ids, direct.single.ids);
  });
}
