import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_soloud/flutter_soloud.dart';

import 'speech_audio.dart';

/// Gapless playback of PCM that is still being generated.
abstract class SpeechOutput {
  /// Starts a new, empty stream. [stretch] speeds it up, keeping the pitch.
  Future<void> open(double stretch);

  void write(Float32List samples);

  /// Seconds of written audio already played.
  double get played;

  Future<void> close();
}

class SoLoudSpeechOutput implements SpeechOutput {
  static Future<void>? _starting;

  AudioSource? _stream;
  SoundHandle? _handle;
  double _stretch = 1;

  @override
  Future<void> open(double stretch) async {
    final player = SoLoud.instance;
    if (!player.isInitialized) {
      // Shared: a second init would restart the engine under the first one's
      // stream (play, pause, play while it is starting).
      await (_starting ??= player
          .init(
            // The system resamples it well. SoLoud would draw straight lines
            // up to 48 kHz, adding a hiss above 12 kHz that takes the few bits
            // some Bluetooth headphones get away from the voice.
            sampleRate: speechSampleRate,
            channels: Channels.mono,
            // The default suits games: on Android it must be fed every few
            // milliseconds, too often for a phone saving power in a pocket
            // with the model running. This one buffers like a music player.
            lowLatency: false,
          )
          .whenComplete(() => _starting = null));
    }
    while (_stream != null) {
      await close();
    }
    _stretch = stretch;
    _stream = player.setBufferStream(
      // A cap, not an allocation; what was played is released.
      maxBufferSizeDuration: const Duration(minutes: 5),
      bufferingType: BufferingType.released,
      // Audio arrives a sentence at a time: resume as soon as there is some.
      bufferingTimeNeeds: 0.1,
      sampleRate: speechSampleRate,
      format: BufferType.f32le,
    );
  }

  @override
  void write(Float32List samples) {
    final player = SoLoud.instance;
    final stream = _stream;
    if (stream == null) return;
    player.addAudioDataStream(stream, Uint8List.sublistView(samples));
    _handle ??= player.play(
      stream,
      scale: _stretch,
      preservePitch: _stretch == 1 ? null : PreservePitchMode.speech,
    );
  }

  @override
  double get played {
    final stream = _stream;
    if (stream == null || _handle == null) return 0;
    return SoLoud.instance.getStreamTimeConsumed(stream).inMicroseconds / 1e6;
  }

  @override
  Future<void> close() async {
    final stream = _stream, handle = _handle;
    _stream = null;
    _handle = null;
    if (stream == null) return;
    if (handle != null) {
      await SoLoud.instance
          .stop(handle, fadeOut: const Duration(milliseconds: 15));
    }
    await SoLoud.instance.disposeSource(stream);
  }
}
