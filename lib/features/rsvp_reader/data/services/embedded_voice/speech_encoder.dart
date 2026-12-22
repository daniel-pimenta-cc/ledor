import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';

import 'english_phonemizer.dart';
import 'speech_script.dart';
import 'voice_vocabulary.dart';

/// One model run: at most [maxPhonemes] phonemes, already as input ids.
class SpeechUnit {
  final Int64List ids;
  final int phonemeCount;

  /// Where each word begins: `(phoneme index, offset in the source text)`.
  final List<(int, int)> words;

  /// Silence to leave after it, in seconds.
  final double pause;

  const SpeechUnit(this.ids, this.phonemeCount, this.words, this.pause);
}

/// The longest input the model was trained on.
const maxPhonemes = 350;

/// A first unit this short starts playing in under two seconds on a slow
/// tablet; a whole long sentence would take twice that.
const _quickStartMin = 40;

/// Turns [text] into model inputs. With [quickStart], the first clause goes
/// out on its own so that playback can begin sooner.
List<SpeechUnit> encodeSpeech(
  EnglishPhonemizer phonemizer,
  String text, {
  required double pause,
  bool quickStart = false,
}) {
  final spoken = phonemizer(text);
  final sources = alignWords(text, spoken.text);
  final p = spoken.phonemes;
  final units = <SpeechUnit>[];
  var start = 0;
  while (start < p.length) {
    var end = p.length;
    final isQuick =
        quickStart && start == 0 && p.length > _quickStartMin * 2.5;
    if (isQuick || end - start > maxPhonemes) {
      final from = start + (isQuick ? _quickStartMin : maxPhonemes ~/ 2);
      final limit = end - start > maxPhonemes ? start + maxPhonemes : end;
      final clause = p.indexOf(_clauseEnd, from);
      if (clause >= 0 && clause + 1 < limit) {
        end = clause + 1;
      } else if (end - start > maxPhonemes) {
        final space = p.lastIndexOf(' ', limit);
        end = space > start ? space : limit;
      }
    }
    while (start < end && p[start] == ' ') {
      start++;
    }
    if (start >= end) continue;

    final words = <(int, int)>[];
    for (var i = start; i < end; i++) {
      final source = _sourceOf(sources, spoken.textOffsets[i], spoken.text);
      if (source == null) continue;
      if (words.isEmpty || source > words.last.$2) {
        words.add((i - start, source));
      }
    }
    units.add(SpeechUnit(
      Int64List.fromList([
        0,
        for (var i = start; i < end; i++) voiceVocabulary[p[i]]!,
        10,
        0,
      ]),
      end - start,
      words,
      end == p.length ? pause : 0.05,
    ));
    start = end;
  }
  return units;
}

/// Offsets may point inside a word ("don't" is two tokens): walk back to
/// where it begins.
int? _sourceOf(Map<int, int> sources, int offset, String text) {
  var start = offset;
  while (start > 0 && text[start - 1] != ' ') {
    start--;
  }
  return sources[start];
}

final _clauseEnd = RegExp('[,;:—.!?]');

/// [encodeSpeech] in an isolate of its own: ~15 ms a sentence on a desktop,
/// several frames on a phone.
class SpeechEncoder {
  final Isolate _isolate;
  final SendPort _requests;
  final ReceivePort _replies;
  final _waiting = <int, Completer<List<SpeechUnit>>>{};
  var _nextId = 0;

  SpeechEncoder._(this._isolate, this._requests, this._replies);

  static Future<SpeechEncoder> spawn(PhonemizerData data) async {
    final replies = ReceivePort();
    final ready = Completer<SendPort>();
    late final SpeechEncoder encoder;
    replies.listen((message) {
      switch (message) {
        case SendPort():
          ready.complete(message);
        case (final int id, final List<SpeechUnit> units):
          encoder._waiting.remove(id)?.complete(units);
        case (final int id, final String error):
          encoder._waiting.remove(id)?.completeError(StateError(error));
        // Uncaught error while starting: [error, stack trace].
        case [final Object? error, _]:
          if (!ready.isCompleted) ready.completeError(StateError('$error'));
      }
    });
    final isolate = await Isolate.spawn(
      _run,
      (replies.sendPort, data),
      onError: replies.sendPort,
      debugName: 'speech-encoder',
    );
    try {
      return encoder =
          SpeechEncoder._(isolate, await ready.future, replies);
    } catch (_) {
      replies.close();
      rethrow;
    }
  }

  Future<List<SpeechUnit>> encode(
    String text, {
    required double pause,
    bool quickStart = false,
  }) {
    final id = _nextId++;
    final reply = _waiting[id] = Completer();
    _requests.send((id, text, pause, quickStart));
    return reply.future;
  }

  void close() {
    _isolate.kill(priority: Isolate.immediate);
    _replies.close();
    for (final reply in _waiting.values) {
      reply.completeError(StateError('Speech encoder closed'));
    }
    _waiting.clear();
  }

  static void _run((SendPort, PhonemizerData) start) {
    final (replies, data) = start;
    final phonemizer = EnglishPhonemizer(data);
    final requests = ReceivePort();
    replies.send(requests.sendPort);
    requests.listen((message) {
      final (id, text, pause, quickStart) =
          message as (int, String, double, bool);
      try {
        replies.send((
          id,
          encodeSpeech(phonemizer, text, pause: pause, quickStart: quickStart),
        ));
      } catch (e) {
        replies.send((id, '$e'));
      }
    });
  }
}
