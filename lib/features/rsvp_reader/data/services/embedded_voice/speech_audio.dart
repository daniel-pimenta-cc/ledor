import 'dart:math' as math;
import 'dart:typed_data';

import 'speech_encoder.dart';

const speechSampleRate = 24000;
const _samplesPerFrame = 600;

/// Synthesised audio plus when each word of it is heard.
class SpeechAudio {
  final Float32List samples;

  /// `(seconds from the start, offset in the source text)`.
  final List<(double, int)> words;

  const SpeechAudio(this.samples, this.words);

  double get seconds => samples.length / speechSampleRate;
}

/// Cuts the silence the model leaves around the speech, replaces it with
/// [SpeechUnit.pause] and times the words from the predicted [durations]
/// (frames per input id). Pauses shrink with [speed], like the speech did.
SpeechAudio finishSpeech(
  SpeechUnit unit,
  Float32List waveform,
  List<int> durations, {
  double speed = 1,
}) {
  const threshold = 0.004;
  const margin = speechSampleRate * 30 ~/ 1000;
  const fade = speechSampleRate * 5 ~/ 1000;

  // The boundary tokens can carry a stray breath; keep one frame of each.
  var start = math.max(0, durations.first - 1) * _samplesPerFrame;
  var end =
      waveform.length - math.max(0, durations.last - 1) * _samplesPerFrame;
  while (start < end && waveform[start].abs() < threshold) {
    start++;
  }
  while (end > start && waveform[end - 1].abs() < threshold) {
    end--;
  }
  start = math.max(0, start - margin);
  end = math.min(waveform.length, end + margin);

  final length = end - start;
  final silence = (unit.pause / speed * speechSampleRate).round();
  final samples = Float32List(length + silence);
  for (var i = 0; i < length; i++) {
    final edge = math.min(i, length - 1 - i);
    final gain = edge < fade ? edge / fade : 1.0;
    samples[i] = waveform[start + i].clamp(-1.0, 1.0) * gain;
  }

  final words = <(double, int)>[];
  var frames = 0, id = 0;
  for (final (phoneme, offset) in unit.words) {
    // Input ids open with a start token, hence the + 1.
    while (id < phoneme + 1) {
      frames += durations[id++];
    }
    final at = (frames * _samplesPerFrame - start) / speechSampleRate;
    words.add((math.max(0, at), offset));
  }
  return SpeechAudio(samples, words);
}

/// How to reach a playback [rate]: the model's own speed input, which sounds
/// natural but tops out near 2x, then time-stretching for the rest.
({double model, double stretch}) speedsFor(double rate) {
  final reachable = math.min(rate, _measuredSpeeds.last.$2);
  for (var i = 1; i < _measuredSpeeds.length; i++) {
    final (inputA, rateA) = _measuredSpeeds[i - 1];
    final (inputB, rateB) = _measuredSpeeds[i];
    if (reachable <= rateB) {
      final t = math.max(0.0, (reachable - rateA) / (rateB - rateA));
      return (
        model: inputA + (inputB - inputA) * t,
        stretch: rate / reachable,
      );
    }
  }
  throw StateError('unreachable');
}

/// `(speed input, resulting rate)`, measured on the Nano model.
const _measuredSpeeds = [
  (0.5, 0.5), (0.75, 0.72), (1.0, 1.0), (1.25, 1.19), (1.5, 1.64), //
  (1.75, 1.77), (2.0, 1.93),
];
