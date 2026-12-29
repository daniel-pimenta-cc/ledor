import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ledor/features/rsvp_reader/data/services/embedded_tts_backend.dart';
import 'package:ledor/features/rsvp_reader/data/services/embedded_voice/speech_audio.dart';
import 'package:ledor/features/rsvp_reader/data/services/embedded_voice/speech_encoder.dart';
import 'package:ledor/features/rsvp_reader/data/services/embedded_voice/speech_output.dart';
import 'package:ledor/features/rsvp_reader/data/services/embedded_voice/speech_synthesizer.dart';
import 'package:ledor/features/rsvp_reader/data/services/routing_tts_backend.dart';
import 'package:ledor/features/rsvp_reader/data/services/tts_backend.dart';

/// Speaks each word for exactly one second.
class _FakeSynthesizer implements SpeechSynthesizer {
  final spoken = <String>[];
  final quick = <bool>[];
  final made = <String>[];
  Completer<void>? gate;
  Object? failure;
  int unloads = 0;

  @override
  Future<void> load() async {}

  @override
  Future<List<SpeechUnit>> encode(
    String text, {
    required double pause,
    bool quickStart = false,
  }) async {
    if (failure != null) throw failure!;
    spoken.add(text);
    quick.add(quickStart);
    final words = RegExp(r'\S+').allMatches(text).toList();
    return [
      SpeechUnit(
        Int64List.fromList(text.codeUnits),
        words.length,
        [for (var i = 0; i < words.length; i++) (i, words[i].start)],
        pause,
      ),
    ];
  }

  @override
  Future<SpeechAudio> synthesize(
    SpeechUnit unit,
    int voice,
    double speed,
  ) async {
    made.add(String.fromCharCodes(unit.ids));
    await gate?.future;
    return SpeechAudio(
      Float32List(unit.phonemeCount * speechSampleRate),
      [for (final (i, offset) in unit.words) (i.toDouble(), offset)],
    );
  }

  @override
  Future<void> unload() async => unloads++;
}

class _FakeOutput implements SpeechOutput {
  double written = 0;
  int opens = 0, closes = 0;

  @override
  double played = 0;

  @override
  Future<void> open(double stretch) async {
    opens++;
    written = played = 0;
  }

  @override
  void write(Float32List samples) =>
      written += samples.length / speechSampleRate;

  @override
  Future<void> close() async => closes++;
}

void main() {
  late _FakeSynthesizer synthesizer;
  late _FakeOutput output;
  late EmbeddedTtsBackend backend;
  late List<String> events;

  setUp(() {
    synthesizer = _FakeSynthesizer();
    output = _FakeOutput();
    events = [];
    backend = EmbeddedTtsBackend(synthesizer: synthesizer, output: output)
      ..onProgress = ((start, end, word) => events.add('$start:$word'))
      ..onCompletion = (() => events.add('done'))
      ..onError = ((error) => events.add(error));
  });

  testWidgets('reports words as they are heard, across utterances',
      (tester) async {
    await backend.speak('one two');
    await backend.speak('three', mode: TtsQueueMode.add);
    await tester.pump(const Duration(milliseconds: 50));
    expect(events, ['0:one']);

    output.played = 1;
    await tester.pump(const Duration(milliseconds: 50));
    expect(events, ['0:one', '4:two']);

    output.played = 2;
    await tester.pump(const Duration(milliseconds: 50));
    expect(events.skip(2), ['done', '0:three']);
    expect(output.opens, 1, reason: 'one gapless stream');

    output.played = 3;
    await tester.pump(const Duration(milliseconds: 100));
    expect(events.last, 'done');
    expect(output.closes, 1);
    await backend.dispose();
  });

  testWidgets('stops synthesising a minute ahead of the playhead',
      (tester) async {
    await backend.speak(List.generate(
      20,
      (i) => 'Sentence $i goes on for a while.',
    ).join(' '));
    await tester.pump(const Duration(seconds: 1));
    final ahead = output.written;
    expect(ahead, inInclusiveRange(60, 70));

    output.played = 10;
    await tester.pump(const Duration(seconds: 1));
    expect(output.written, inInclusiveRange(70, 80));
    await backend.dispose();
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('hurries while little audio is ready, not only at the start',
      (tester) async {
    await backend.speak('Heading\nOne two three four five six seven eight nine. '
        'Then ten eleven twelve thirteen fourteen fifteen sixteen.');
    await tester.pump(const Duration(seconds: 1));
    expect(synthesizer.quick, [true, true, false]);
    await backend.dispose();
  });

  testWidgets('stop silences everything that was pending', (tester) async {
    await backend.speak('one two. three four.');
    await backend.stop();
    output.played = 100;
    await tester.pump(const Duration(seconds: 1));
    expect(events, isEmpty);
    await backend.dispose();
  });

  testWidgets('a failure to load is reported once', (tester) async {
    synthesizer.failure = StateError('no model');
    await backend.speak('one');
    await tester.pump(const Duration(seconds: 1));
    expect(events, ['Bad state: no model']);
    await backend.dispose();
  });

  testWidgets('frees the model after a while without use', (tester) async {
    await backend.speak('one');
    await tester.pump(const Duration(minutes: 6));
    expect(synthesizer.unloads, 0, reason: 'still speaking');
    await backend.stop();
    await tester.pump(const Duration(minutes: 6));
    expect(synthesizer.unloads, 1);
    await backend.dispose();
  });

  group('prepare', () {
    testWidgets('makes the first sentence, silently and only once',
        (tester) async {
      const text = 'One two three four five six. Seven eight.';
      await backend.prepare(text);
      expect(synthesizer.made, ['One two three four five six.']);
      expect(output.opens, 0);

      await backend.speak(text);
      await tester.pump(const Duration(milliseconds: 50));
      expect(synthesizer.made, ['One two three four five six.', 'Seven eight.']);
      expect(output.written, 8);
      expect(events, ['0:One']);
      await backend.dispose();
    });

    testWidgets('a play that comes first waits for the same audio',
        (tester) async {
      synthesizer.gate = Completer();
      unawaited(backend.prepare('One two.'));
      await tester.pump();
      await backend.speak('One two.');
      await tester.pump();
      expect(output.written, 0);

      synthesizer.gate!.complete();
      await tester.pump(const Duration(milliseconds: 50));
      expect(synthesizer.made, ['One two.']);
      expect(events, ['0:One']);
      await backend.dispose();
    });

    testWidgets('is of no use for another voice, rate or sentence',
        (tester) async {
      Future<int> madeAfter(Future<void> Function() change, String text) async {
        await backend.setVoice(null);
        await backend.setRate(1);
        await backend.prepare('One two.');
        synthesizer.made.clear();
        await change();
        await backend.speak(text);
        await tester.pump(const Duration(milliseconds: 50));
        await backend.stop();
        return synthesizer.made.length;
      }

      expect(await madeAfter(() async {}, 'One two.'), 0);
      expect(
        await madeAfter(
            () => backend.setVoice(EmbeddedTtsBackend.voices[3]), 'One two.'),
        1,
      );
      expect(await madeAfter(() => backend.setRate(1.5), 'One two.'), 1);
      expect(await madeAfter(() async {}, 'Three four.'), 1);
      await backend.dispose();
    });

    testWidgets('frees the model it loaded if no play follows', (tester) async {
      await backend.prepare('One two.');
      await tester.pump(const Duration(minutes: 6));
      expect(synthesizer.unloads, 1);
      await backend.dispose();
    });

    testWidgets('leaves a failure for speak to report', (tester) async {
      synthesizer.failure = 'no model';
      await backend.prepare('One two.');
      expect(events, isEmpty);
      await backend.speak('One two.');
      await tester.pump();
      expect(events, ['no model']);
      await backend.dispose();
    });
  });

  group('RoutingTtsBackend', () {
    late _SystemBackend system;
    late RoutingTtsBackend router;

    setUp(() {
      system = _SystemBackend();
      router = RoutingTtsBackend(embedded: backend, system: system);
    });

    testWidgets('English with no voice chosen uses the bundled one',
        (tester) async {
      await router.setLanguage('en-US');
      await router.setVoice(null);
      await router.speak('one');
      await tester.pump();
      expect(synthesizer.spoken, ['one']);
      expect(system.calls, isEmpty, reason: 'not even started');
      await router.dispose();
    });

    testWidgets('another language goes to the system, fully set up',
        (tester) async {
      await router.setRate(1.5);
      await router.setLanguage('pt-BR');
      await router.setVoice(null);
      await router.speak('olá');
      expect(system.calls, [
        'init', 'language pt-BR', 'voice null', 'pitch 1.0', 'rate 1.5', //
        'speak olá',
      ]);
      expect(synthesizer.spoken, isEmpty);
      await router.dispose();
    });

    test('a chosen system engine or voice wins over the default', () {
      bool embedded({String? voice, String? engine}) =>
          RoutingTtsBackend.usesEmbeddedVoice(
            voiceName: voice,
            language: 'en-US',
            engineId: engine,
          );
      expect(embedded(), isTrue);
      expect(embedded(engine: 'com.google.android.tts'), isFalse);
      expect(embedded(voice: 'en-us-x-iol-local'), isFalse);
      expect(
        embedded(voice: 'ledor:Otis', engine: 'com.google.android.tts'),
        isTrue,
      );
    });

    testWidgets('clearing the engine goes back to the bundled voice',
        (tester) async {
      await router.setEngine('piper');
      await router.setLanguage('en-US');
      await router.setVoice(null);
      await router.speak('one');
      expect(system.calls.last, 'speak one');

      await router.setEngine('');
      await router.setVoice(null);
      await router.speak('two');
      await tester.pump();
      expect(synthesizer.spoken, ['two']);
      await router.dispose();
    });

    test('lists the bundled voices even without a system engine', () async {
      system.unavailable = true;
      final voices = await router.getVoices();
      expect(voices, EmbeddedTtsBackend.voices);
    });
  });
}

class _SystemBackend implements TtsBackend {
  final calls = <String>[];
  bool unavailable = false;

  @override
  Future<void> init() async {
    if (unavailable) throw const TtsUnavailableException('missing');
    calls.add('init');
  }

  @override
  Future<List<TtsVoice>> getVoices() async => const [];
  @override
  Future<List<TtsEngine>> getEngines() async => const [];
  @override
  Future<void> setEngine(String id) async => calls.add('engine $id');
  @override
  Future<void> setVoice(TtsVoice? voice) async =>
      calls.add('voice ${voice?.name}');
  @override
  Future<void> setLanguage(String iso) async => calls.add('language $iso');
  @override
  Future<void> setRate(double rate) async => calls.add('rate $rate');
  @override
  Future<void> setPitch(double pitch) async => calls.add('pitch $pitch');
  @override
  Future<void> prepare(String text) async => calls.add('prepare $text');
  @override
  Future<void> speak(
    String text, {
    TtsQueueMode mode = TtsQueueMode.flush,
  }) async =>
      calls.add('speak $text');
  @override
  Future<void> stop() async => calls.add('stop');
  @override
  Future<void> dispose() async {}
  @override
  set onProgress(TtsProgressHandler? cb) {}
  @override
  set onCompletion(VoidCallback? cb) {}
  @override
  set onError(void Function(String error)? cb) {}
}
