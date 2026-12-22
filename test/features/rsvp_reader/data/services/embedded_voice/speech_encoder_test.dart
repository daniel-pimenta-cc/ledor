import 'package:english_phonemizer/english_phonemizer.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ledor/features/rsvp_reader/data/services/embedded_voice/speech_encoder.dart';

/// Through the asset bundle, as in the app.
Future<PhonemizerData> _load() async {
  Future<Uint8List> read(String name) async => Uint8List.sublistView(
        await rootBundle.load('packages/english_phonemizer/data/$name'),
      );
  return (
    gold: await read('gold.txt'),
    silver: await read('silver.txt'),
    cmu: await read('cmu.txt'),
    tagger: await read('tagger.bin'),
    speller: await read('speller.bin'),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late PhonemizerData data;
  late EnglishPhonemizer phonemizer;

  setUpAll(() async {
    data = await _load();
    phonemizer = EnglishPhonemizer(data);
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
    final encoder = await SpeechEncoder.spawn(data);
    addTearDown(encoder.close);
    final units = await encoder.encode('A quiet morning.', pause: 0.1);
    final direct = encodeSpeech(phonemizer, 'A quiet morning.', pause: 0.1);
    expect(units.single.ids, direct.single.ids);
  });
}
