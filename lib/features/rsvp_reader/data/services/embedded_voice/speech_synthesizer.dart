import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_onnxruntime/flutter_onnxruntime.dart';

import 'speech_audio.dart';
import 'speech_encoder.dart';

/// Text to audio with the bundled KittenTTS 2 Nano model.
abstract class SpeechSynthesizer {
  /// Loads the model and lexicons. Safe to call again once loaded.
  Future<void> load();

  Future<List<SpeechUnit>> encode(
    String text, {
    required double pause,
    bool quickStart = false,
  });

  /// [voice] is a row of `voices.bin`; [speed] is the model's speed input.
  Future<SpeechAudio> synthesize(SpeechUnit unit, int voice, double speed);

  /// Frees the model. The next call to [load] brings it back.
  Future<void> unload();
}

class OnnxSpeechSynthesizer implements SpeechSynthesizer {
  static const _assets = 'assets/voice';
  static const _phonemizer = 'packages/english_phonemizer/data';

  /// The plugin caches the extracted model by file name: rename the asset
  /// when the model changes, or updated apps keep running the old one.
  static const _model = '$_assets/kitten_nano.onnx';
  static const _styleRows = 354;
  static const _styleWidth = 256;

  Future<_Loaded>? _loading;

  @override
  Future<void> load() => _ensureLoaded();

  Future<_Loaded> _ensureLoaded() {
    final loading = _loading ??= _load();
    return loading.onError((Object error, StackTrace stack) {
      if (identical(_loading, loading)) _loading = null;
      Error.throwWithStackTrace(error, stack);
    });
  }

  static Future<_Loaded> _load() async {
    Future<Uint8List> asset(String name) async => Uint8List.sublistView(
          // Not cached: these megabytes live on in the isolate, not here.
          await PlatformAssetBundle().load(name),
        );
    final files = await Future.wait([
      asset('$_phonemizer/gold.txt'),
      asset('$_phonemizer/silver.txt'),
      asset('$_phonemizer/cmu.txt'),
      asset('$_phonemizer/tagger.bin'),
      asset('$_phonemizer/speller.bin'),
      asset('$_assets/voices.bin'),
    ]);
    final encoder = await SpeechEncoder.spawn((
      gold: files[0],
      silver: files[1],
      cmu: files[2],
      tagger: files[3],
      speller: files[4],
    ));
    try {
      final session = await OnnxRuntime().createSessionFromAsset(
        _model,
        options: OrtSessionOptions(
          intraOpNumThreads: 4,
          // Threads that spin while they wait for each other take the cores
          // the others need. With fewer cores than threads, as an app in the
          // background may find, the model gets up to twice as slow.
          sessionConfigs: {'session.intra_op.allow_spinning': '0'},
        ),
      );
      final styles = Uint8List.fromList(files[5]).buffer.asFloat32List();
      return _Loaded(encoder, session, styles);
    } catch (_) {
      encoder.close();
      rethrow;
    }
  }

  @override
  Future<List<SpeechUnit>> encode(
    String text, {
    required double pause,
    bool quickStart = false,
  }) async {
    final loaded = await _ensureLoaded();
    return loaded.encoder.encode(text, pause: pause, quickStart: quickStart);
  }

  @override
  Future<SpeechAudio> synthesize(
    SpeechUnit unit,
    int voice,
    double speed,
  ) async {
    final loaded = await _ensureLoaded();
    final row = voice * _styleRows +
        math.min<int>(unit.ids.length - 1, _styleRows - 1);
    final values = <String, OrtValue>{};
    var outputs = const <String, OrtValue>{};
    try {
      values['input_ids'] =
          await OrtValue.fromList(unit.ids, [1, unit.ids.length]);
      values['style'] = await OrtValue.fromList(
        Float32List.fromList(Float32List.sublistView(
          loaded.styles,
          row * _styleWidth,
          (row + 1) * _styleWidth,
        )),
        [1, _styleWidth],
      );
      values['speed'] =
          await OrtValue.fromList(Float32List.fromList([speed]), [1]);
      outputs = await loaded.session.run(values);
      final List<dynamic> waveform =
          await outputs['waveform']!.asFlattenedList();
      final List<dynamic> durations =
          await outputs['durations']!.asFlattenedList();
      return finishSpeech(
        unit,
        waveform is Float32List
            ? waveform
            : Float32List.fromList(waveform.cast<double>()),
        [for (final frames in durations) (frames as num).toInt()],
        speed: speed,
      );
    } finally {
      for (final value in [...values.values, ...outputs.values]) {
        await value.dispose();
      }
    }
  }

  @override
  Future<void> unload() async {
    final loading = _loading;
    _loading = null;
    if (loading == null) return;
    try {
      final loaded = await loading;
      loaded.encoder.close();
      await loaded.session.close();
    } catch (_) {
      // It never finished loading, so there is nothing to free.
    }
  }
}

class _Loaded {
  final SpeechEncoder encoder;
  final OrtSession session;
  final Float32List styles;
  const _Loaded(this.encoder, this.session, this.styles);
}
