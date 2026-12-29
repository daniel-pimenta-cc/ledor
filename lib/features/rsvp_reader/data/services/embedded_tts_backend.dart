import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart';

import 'embedded_voice/speech_audio.dart';
import 'embedded_voice/speech_encoder.dart';
import 'embedded_voice/speech_output.dart';
import 'embedded_voice/speech_script.dart';
import 'embedded_voice/speech_synthesizer.dart';
import 'tts_backend.dart';

/// The English voice that ships inside the app: the same on every device,
/// offline, nothing to install.
///
/// A single loop synthesises sentence by sentence ahead of the playhead and
/// writes to one gapless stream. A timer compares that stream's clock with
/// the timeline of words written to it, which is what drives [onProgress].
class EmbeddedTtsBackend implements TtsBackend {
  /// Prefix of the voice names, so a persisted or synced name says by itself
  /// that it is not a system voice.
  static const voicePrefix = 'ledor:';

  /// In the order of `voices.bin`; the first is the default.
  static const _voices = [
    ('Eleanor', 'female'), ('Martha', 'female'), ('Serena', 'female'), //
    ('Iris', 'female'), ('Grace', 'female'), ('Edith', 'female'),
    ('Otis', 'male'), ('Vincent', 'male'), ('Max', 'male'),
    ('Danny', 'male'),
  ];

  static final List<TtsVoice> voices = List.unmodifiable([
    for (final (name, gender) in _voices)
      TtsVoice(name: '$voicePrefix$name', locale: 'en-US', gender: gender),
  ]);

  /// Enough to ride out a slow stretch, such as a phone saving power in a
  /// pocket, without wasting much on a seek.
  static const _maxSecondsAhead = 60.0;

  /// Below this, sentences go out a clause at a time: a slow tablet needs
  /// four seconds for a long one, and the playhead would run dry.
  static const _lowSeconds = 3.0;
  static const _tick = Duration(milliseconds: 40);

  /// The loaded model holds ~100 MB; let it go when nobody is listening.
  static const _unloadAfter = Duration(minutes: 5);

  final SpeechSynthesizer _synthesizer;
  final SpeechOutput _output;

  EmbeddedTtsBackend({SpeechSynthesizer? synthesizer, SpeechOutput? output})
      : _synthesizer = synthesizer ?? OnnxSpeechSynthesizer(),
        _output = output ?? SoLoudSpeechOutput();

  int _voice = 0;
  double _rate = 1;

  final Queue<String> _waiting = Queue();
  final Queue<_Cue> _cues = Queue();
  Timer? _clock;
  Timer? _unloadTimer;

  /// Seconds written to the open stream.
  double _written = 0;
  bool _isOpen = false;

  /// Seconds written and not yet played.
  double get _ahead => _isOpen ? _written - _output.played : 0;

  bool _isSynthesizing = false;

  /// Made by [prepare] and not spoken yet.
  final _prepared = <_Prepared>[];

  /// Bumped by [stop]; whatever was in flight sees it and gives up.
  int _generation = 0;

  @override
  TtsProgressHandler? onProgress;
  @override
  VoidCallback? onCompletion;
  @override
  void Function(String error)? onError;

  @override
  Future<void> init() async {}

  @override
  Future<List<TtsVoice>> getVoices() async => voices;

  @override
  Future<List<TtsEngine>> getEngines() async => const [];

  @override
  Future<void> setEngine(String engineId) async {}

  @override
  Future<void> setLanguage(String iso) async {}

  @override
  Future<void> setPitch(double pitch) async {}

  @override
  Future<void> setRate(double rate) async => _rate = rate;

  /// Also starts loading the model, so that the first play doesn't have to
  /// wait for all of it. A failure is reported by [speak].
  @override
  Future<void> setVoice(TtsVoice? voice) async {
    final index = voices.indexWhere((v) => v.name == voice?.name);
    _voice = index < 0 ? 0 : index;
    _synthesizer.load().ignore();
    _scheduleUnload();
  }

  /// The first sentence, in the units [speak] will ask for.
  @override
  Future<void> prepare(String text) async {
    final piece = splitIntoPieces(text).firstOrNull;
    if (piece == null || _isSynthesizing || _isOpen) return;
    _scheduleUnload();
    final generation = ++_generation;
    final voice = _voice;
    final speed = speedsFor(_rate).model;
    _prepared.clear();
    try {
      final units = await _synthesizer.encode(
        text.substring(piece.start, piece.end),
        pause: piece.pause,
        quickStart: true,
      );
      for (final unit in units) {
        if (generation != _generation) return;
        final audio = _synthesizer.synthesize(unit, voice, speed);
        _prepared.add(_Prepared(unit, voice, speed, audio));
        await audio;
      }
    } catch (_) {
      // [speak] will run into it too, and report it.
      _prepared.clear();
    }
  }

  /// Takes what [prepare] made of [unit], even if it is still at it.
  Future<SpeechAudio> _audioOf(SpeechUnit unit, int voice, double speed) {
    final i = _prepared.indexWhere((p) =>
        p.voice == voice &&
        p.speed == speed &&
        p.unit.pause == unit.pause &&
        listEquals(p.unit.ids, unit.ids));
    return i < 0
        ? _synthesizer.synthesize(unit, voice, speed)
        : _prepared.removeAt(i).audio;
  }

  @override
  Future<void> speak(String text, {TtsQueueMode mode = TtsQueueMode.flush}) async {
    if (mode == TtsQueueMode.flush) await stop();
    _unloadTimer?.cancel();
    _waiting.add(text);
    if (!_isSynthesizing) unawaited(_synthesize());
  }

  @override
  Future<void> stop() async {
    _generation++;
    _isSynthesizing = false;
    _waiting.clear();
    _cues.clear();
    _clock?.cancel();
    _clock = null;
    _written = 0;
    _scheduleUnload();
    if (_isOpen) {
      _isOpen = false;
      await _output.close();
    }
  }

  @override
  Future<void> dispose() async {
    onProgress = null;
    onCompletion = null;
    onError = null;
    await stop();
    _unloadTimer?.cancel();
    await _synthesizer.unload();
  }

  Future<void> _synthesize() async {
    final generation = _generation;
    bool isStale() => generation != _generation;
    _isSynthesizing = true;
    final speeds = speedsFor(_rate);
    final voice = _voice;
    try {
      while (_waiting.isNotEmpty) {
        final text = _waiting.removeFirst();
        for (final piece in splitIntoPieces(text)) {
          final units = await _synthesizer.encode(
            text.substring(piece.start, piece.end),
            pause: piece.pause,
            quickStart: _ahead < _lowSeconds * speeds.stretch,
          );
          for (final unit in units) {
            while (!isStale() &&
                _ahead > _maxSecondsAhead * speeds.stretch) {
              await Future<void>.delayed(const Duration(milliseconds: 250));
            }
            if (isStale()) return;
            final audio = await _audioOf(unit, voice, speeds.model);
            if (isStale()) return;
            if (!_isOpen) {
              _isOpen = true;
              _written = 0;
              await _output.open(speeds.stretch);
              if (isStale()) return;
            }
            _output.write(audio.samples);
            for (final (at, offset) in audio.words) {
              final start = piece.start + offset;
              _cues.add(_Cue(_written + at, text, start));
            }
            _written += audio.seconds;
            _clock ??= Timer.periodic(_tick, (_) => _advance());
          }
          if (isStale()) return;
        }
        _cues.add(_Cue(_written, text, null));
        _clock ??= Timer.periodic(_tick, (_) => _advance());
      }
      _isSynthesizing = false;
    } catch (error) {
      if (isStale()) return;
      await stop();
      onError?.call('$error');
    }
  }

  void _advance() {
    final generation = _generation;
    // The end of the audio itself is never quite reached by the clock.
    final now = (_isOpen ? _output.played : _written) + 0.05;
    while (_cues.isNotEmpty && _cues.first.at <= now) {
      final cue = _cues.removeFirst();
      final start = cue.wordStart;
      if (start == null) {
        onCompletion?.call();
      } else {
        final end = cue.text.indexOf(_whitespace, start);
        final stop = end < 0 ? cue.text.length : end;
        onProgress?.call(start, stop, cue.text.substring(start, stop));
      }
      if (generation != _generation) return;
    }
    if (_cues.isEmpty && _waiting.isEmpty && !_isSynthesizing) {
      unawaited(stop());
    }
  }

  void _scheduleUnload() {
    _unloadTimer?.cancel();
    _unloadTimer = Timer(_unloadAfter, _synthesizer.unload);
  }
}

class _Prepared {
  final SpeechUnit unit;
  final int voice;
  final double speed;
  final Future<SpeechAudio> audio;
  const _Prepared(this.unit, this.voice, this.speed, this.audio);
}

/// Something to report once the playhead reaches [at]: a word, or the end of
/// the utterance when [wordStart] is null.
class _Cue {
  final double at;
  final String text;
  final int? wordStart;
  const _Cue(this.at, this.text, this.wordStart);
}

final _whitespace = RegExp(r'\s');
