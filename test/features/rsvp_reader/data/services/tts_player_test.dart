import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ledor/features/epub_import/domain/entities/chapter.dart';
import 'package:ledor/features/epub_import/domain/entities/word_token.dart';
import 'package:ledor/features/rsvp_reader/data/services/tts_backend.dart';
import 'package:ledor/features/rsvp_reader/data/services/tts_player.dart';
import 'package:ledor/features/rsvp_reader/domain/entities/display_settings.dart';

WordToken _token(String text, int globalIdx) => WordToken(
      text: text,
      orpIndex: 0,
      timingMultiplier: 1.0,
      globalIndex: globalIdx,
      chapterIndex: 0,
      paragraphIndex: 0,
    );

Chapter _chapter(String title, List<String> words, int startGlobal) =>
    Chapter(
      title: title,
      tokens: [
        for (var i = 0; i < words.length; i++)
          _token(words[i], startGlobal + i),
      ],
    );

Chapter _pictures(String title, int startGlobal) => Chapter(
      title: title,
      tokens: [
        WordToken(
          text: '',
          orpIndex: 0,
          timingMultiplier: 1.0,
          globalIndex: startGlobal,
          chapterIndex: 0,
          paragraphIndex: 0,
          isImage: true,
          imageRelativePath: 'picture.png',
        ),
      ],
    );

class _RecorderBackend implements TtsBackend {
  final List<String> prepared = [];
  final List<String> speakTexts = [];
  final List<TtsQueueMode> speakModes = [];
  int setRateCount = 0;
  int setLanguageCount = 0;
  int setEngineCount = 0;
  bool stopCalled = false;
  Completer<void>? stopGate;

  TtsProgressHandler? _onProgress;
  VoidCallback? _onCompletion;

  void emitProgress(int offset, int end, String word) =>
      _onProgress?.call(offset, end, word);
  void emitCompletion() => _onCompletion?.call();

  @override
  Future<void> init() async {}

  @override
  Future<List<TtsVoice>> getVoices() async => const [];

  @override
  Future<List<TtsEngine>> getEngines() async => const [];

  @override
  Future<void> setEngine(String id) async {
    setEngineCount++;
  }

  @override
  Future<void> setVoice(TtsVoice? v) async {}

  @override
  Future<void> setLanguage(String iso) async {
    setLanguageCount++;
  }

  @override
  Future<void> setRate(double r) async {
    setRateCount++;
  }

  @override
  Future<void> setPitch(double p) async {}

  @override
  Future<void> prepare(String text) async => prepared.add(text);

  @override
  Future<void> speak(
    String text, {
    TtsQueueMode mode = TtsQueueMode.flush,
  }) async {
    speakTexts.add(text);
    speakModes.add(mode);
  }

  @override
  Future<void> stop() async {
    stopCalled = true;
    await stopGate?.future;
  }

  @override
  Future<void> dispose() async {}

  @override
  set onProgress(TtsProgressHandler? cb) => _onProgress = cb;
  @override
  set onCompletion(VoidCallback? cb) => _onCompletion = cb;
  // These tests never emit errors; we accept the setter to satisfy the
  // TtsBackend contract.
  @override
  set onError(void Function(String)? cb) {}
}

Future<void> _pump([int n = 30]) async {
  for (var i = 0; i < n; i++) {
    await Future<void>.value();
  }
}

void main() {
  group('TtsPlayer lookahead', () {
    test('pre-queues 2 segments (flush + add)', () async {
      final backend = _RecorderBackend();
      final player = TtsPlayer(backend);
      await player.init();
      player.setContent(
        [
          _chapter('one', ['alpha'], 0),
          _chapter('two', ['beta'], 1),
        ],
        2,
      );

      await player.play(fromGlobalIndex: 0);
      await _pump();

      expect(backend.speakTexts, hasLength(2));
      expect(backend.speakModes, [TtsQueueMode.flush, TtsQueueMode.add]);
    });
  });

  test('prepares what play will say first, with the settings applied',
      () async {
    final backend = _RecorderBackend();
    final player = TtsPlayer(backend);
    player.setContent([
      _chapter('one', ['alpha', 'beta', 'gamma'], 0),
    ], 3);
    await player.prepare(fromGlobalIndex: 1);
    expect(backend.prepared, isEmpty, reason: 'nothing to prepare it yet');

    await player.init();
    await player.prepare(fromGlobalIndex: 1);
    expect(backend.setLanguageCount, 1);

    await player.play(fromGlobalIndex: 1);
    expect(backend.speakTexts, backend.prepared);

    await player.prepare(fromGlobalIndex: 0);
    expect(backend.prepared, hasLength(1), reason: 'playing');
  });

  group('TtsPlayer settings dedup', () {
    test('setRate with same value does not double-call backend', () async {
      final backend = _RecorderBackend();
      final player = TtsPlayer(backend);
      await player.init();
      // Push initial settings — sets rate once.
      player.setSettings(const DisplaySettings(ttsRate: 1.0));
      await player.applySettings();
      final after1 = backend.setRateCount;

      // Same rate again — no extra backend call.
      await player.setRate(1.0);
      expect(backend.setRateCount, after1);

      // Different rate — exactly one extra call.
      await player.setRate(1.5);
      expect(backend.setRateCount, after1 + 1);
    });

    test('applySettings does not re-push fields that already match', () async {
      final backend = _RecorderBackend();
      final player = TtsPlayer(backend);
      await player.init();

      player.setSettings(const DisplaySettings(ttsLanguage: 'en-US'));
      await player.applySettings();
      final lang1 = backend.setLanguageCount;

      // Same snapshot a second time — backend shouldn't see another
      // setLanguage call.
      player.setSettings(const DisplaySettings(ttsLanguage: 'en-US'));
      await player.applySettings();
      expect(backend.setLanguageCount, lang1);

      // Genuine change → one call.
      player.setSettings(const DisplaySettings(ttsLanguage: 'pt-BR'));
      await player.applySettings();
      expect(backend.setLanguageCount, lang1 + 1);
    });

    test('engine change re-pushes voice/language/pitch/rate', () async {
      final backend = _RecorderBackend();
      final player = TtsPlayer(backend);
      await player.init();

      player.setSettings(const DisplaySettings(ttsEngineId: 'engine.a'));
      await player.applySettings();
      final lang1 = backend.setLanguageCount;
      final rate1 = backend.setRateCount;
      expect(backend.setEngineCount, 1);

      // Switching engines resets the platform client to its defaults, so
      // the unchanged language/rate must be re-applied anyway.
      player.setSettings(const DisplaySettings(ttsEngineId: 'engine.b'));
      await player.applySettings();
      expect(backend.setEngineCount, 2);
      expect(backend.setLanguageCount, lang1 + 1);
      expect(backend.setRateCount, rate1 + 1);
    });
  });

  group('TtsPlayer end-of-book handling', () {
    test('onBookFinished fires on completion of the last segment', () async {
      final backend = _RecorderBackend();
      final player = TtsPlayer(backend);
      bool finished = false;
      player.onBookFinished = () => finished = true;
      await player.init();
      player.setContent([_chapter('only', ['alpha'], 0)], 1);

      await player.play(fromGlobalIndex: 0);
      await _pump();
      backend.emitCompletion();
      await _pump();

      expect(finished, isTrue);

      // Player must have stopped: a late completion is a no-op (the internal
      // isPlaying flag guards it), so onBookFinished doesn't fire again.
      finished = false;
      backend.emitCompletion();
      await _pump();
      expect(finished, isFalse);
    });
  });

  group('TtsPlayer images', () {
    test('chapters of pictures are skipped, however many', () async {
      final backend = _RecorderBackend();
      final player = TtsPlayer(backend);
      final positions = <int>[];
      player.onWordAdvance = (index, _) => positions.add(index);
      player.setContent([
        _chapter('one', ['alpha'], 0),
        for (var i = 1; i <= 5000; i++) _pictures('p$i', i),
        _chapter('last', ['omega'], 5001),
      ], 5002);

      await player.play(fromGlobalIndex: 0);
      expect(backend.speakTexts, ['alpha', 'omega']);
      expect(positions, isEmpty, reason: 'alpha is still being spoken');

      backend.emitCompletion();
      backend.emitProgress(0, 5, 'omega');
      expect(positions.last, 5001);
    });

    test('a book that ends in a picture still finishes', () async {
      final backend = _RecorderBackend();
      final player = TtsPlayer(backend);
      var finished = 0;
      player.onBookFinished = () => finished++;
      player.setContent([_chapter('one', ['alpha'], 0), _pictures('p', 1)], 2);

      await player.play(fromGlobalIndex: 0);
      expect(finished, 0);
      backend.emitCompletion();
      expect(finished, 1);
    });
  });

  testWidgets('a new rate restarts from the current word, once',
      (tester) async {
    final backend = _RecorderBackend();
    final player = TtsPlayer(backend);
    player.setContent([
      _chapter('one', ['alpha', 'beta', 'gamma'], 0),
    ], 3);
    await player.play(fromGlobalIndex: 0);
    backend.emitProgress(6, 10, 'beta');

    await player.setRate(1.25);
    await player.setRate(1.5);
    await tester.pump(const Duration(seconds: 1));
    expect(backend.speakTexts, ['alpha beta gamma', 'beta gamma']);
    expect(backend.setRateCount, 2);
    await player.dispose();
  });

  group('while a seek waits for the backend to stop', () {
    late _RecorderBackend backend;
    late TtsPlayer player;

    setUp(() async {
      backend = _RecorderBackend();
      player = TtsPlayer(backend);
      player.setContent([
        _chapter('one', ['a', 'b', 'c', 'd'], 0),
      ], 4);
      await player.play(fromGlobalIndex: 0);
      backend.speakTexts.clear();
      backend.stopGate = Completer();
      unawaited(player.seek(1));
    });

    test('a pause keeps it silent', () async {
      unawaited(player.pause());
      backend.stopGate!.complete();
      await _pump();
      expect(backend.speakTexts, isEmpty);
    });

    test('so does closing the book', () async {
      unawaited(player.dispose());
      backend.stopGate!.complete();
      await _pump();
      expect(backend.speakTexts, isEmpty);
    });

    test('a second seek wins', () async {
      unawaited(player.seek(2));
      backend.stopGate!.complete();
      await _pump();
      expect(backend.speakTexts, ['c d']);
    });
  });

  test('closing a book leaves the callbacks of the next one alone', () async {
    final backend = _RecorderBackend();
    final chapters = [
      _chapter('one', ['alpha', 'beta'], 0),
    ];
    final old = TtsPlayer(backend)..setContent(chapters, 2);
    await old.play(fromGlobalIndex: 0);
    backend.stopGate = Completer();
    unawaited(old.dispose());

    var index = 0;
    final next = TtsPlayer(backend)..setContent(chapters, 2);
    next.onWordAdvance = (i, _) => index = i;
    await next.init();
    backend.stopGate!.complete();
    await _pump();
    await next.play(fromGlobalIndex: 0);
    backend.emitProgress(6, 10, 'beta');
    expect(index, 1);
  });

  test('waits from play until the voice is heard, or the user pauses',
      () async {
    final backend = _RecorderBackend();
    final player = TtsPlayer(backend);
    final waiting = <bool>[];
    player.onWaitingChanged = waiting.add;
    player.setContent([
      _chapter('one', ['alpha', 'beta'], 0),
    ], 2);

    await player.play(fromGlobalIndex: 0);
    expect(waiting, [true]);
    backend.emitProgress(0, 5, 'alpha');
    backend.emitProgress(6, 10, 'beta');
    expect(waiting, [true, false]);

    await player.seek(0);
    expect(waiting, [true, false, true]);
    await player.pause();
    expect(waiting, [true, false, true, false]);
  });

  group('TtsPlayer pause clears heartbeat', () {
    test('pause resets _lastProgressAt so a stale heartbeat does not trigger',
        () async {
      // We can't directly observe _lastProgressAt; instead we verify the
      // invariant via restartIfStalled: after pause + play, a stall has
      // not occurred yet, so restartIfStalled is a no-op.
      final backend = _RecorderBackend();
      final player = TtsPlayer(backend);
      await player.init();
      player.setContent(
        [_chapter('only', ['alpha', 'beta'], 0)],
        2,
      );

      await player.play(fromGlobalIndex: 0);
      await _pump();
      backend.emitProgress(0, 5, 'alpha'); // heartbeat at "now"
      await _pump();

      await player.pause();
      await player.play(fromGlobalIndex: 0);
      await _pump();
      final speaksBeforeStallCheck = backend.speakTexts.length;

      await player.restartIfStalled();
      // No restart issued: the heartbeat was nulled by pause(), and play()
      // hasn't yet received a progress callback (none was emitted), but
      // the queue isn't empty either. The function should bail without
      // issuing additional speaks.
      expect(backend.speakTexts.length, speaksBeforeStallCheck);
    });
  });
}
