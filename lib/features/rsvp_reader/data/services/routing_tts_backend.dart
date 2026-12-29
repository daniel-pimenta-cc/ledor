import 'package:flutter/foundation.dart';

import 'embedded_tts_backend.dart';
import 'tts_backend.dart';

/// Presents the bundled voice and the platform's voices as one backend.
///
/// The voice name decides who speaks. With none chosen, English goes to the
/// bundled voice unless the user picked a system engine. The system backend
/// is only started when it is needed, so a Linux box without
/// speech-dispatcher can still read English books.
class RoutingTtsBackend implements TtsBackend {
  final TtsBackend _embedded;
  final TtsBackend _system;

  RoutingTtsBackend({required TtsBackend embedded, required TtsBackend system})
      : _embedded = embedded,
        _system = system;

  String? _engineId;
  String _language = 'en-US';
  TtsVoice? _voice;
  double _pitch = 1;
  double _rate = 1;
  TtsBackend? _active;

  static bool usesEmbeddedVoice({
    required String? voiceName,
    required String language,
    required String? engineId,
  }) {
    if (voiceName != null && voiceName.isNotEmpty) {
      return voiceName.startsWith(EmbeddedTtsBackend.voicePrefix);
    }
    return (engineId == null || engineId.isEmpty) &&
        language.toLowerCase().startsWith('en');
  }

  /// Hands over to the right backend if the settings now call for another
  /// one, bringing it up to date. Returns whether it did.
  Future<bool> _route() async {
    final target = usesEmbeddedVoice(
      voiceName: _voice?.name,
      language: _language,
      engineId: _engineId,
    )
        ? _embedded
        : _system;
    if (identical(target, _active)) return false;
    await target.init();
    await _active?.stop();
    _active = target;
    final engineId = _engineId;
    if (engineId != null && engineId.isNotEmpty) {
      await target.setEngine(engineId);
    }
    await target.setLanguage(_language);
    await target.setVoice(_voice);
    await target.setPitch(_pitch);
    await target.setRate(_rate);
    return true;
  }

  Future<void> _apply(Future<void> Function(TtsBackend) change) async {
    final active = _active;
    if (active != null) await change(active);
  }

  @override
  Future<void> init() async {}

  @override
  Future<List<TtsVoice>> getVoices() async {
    var system = const <TtsVoice>[];
    try {
      await _system.init();
      system = await _system.getVoices();
    } on TtsUnavailableException {
      // The bundled voices don't depend on it.
    }
    return [...await _embedded.getVoices(), ...system];
  }

  @override
  Future<List<TtsEngine>> getEngines() async {
    await _system.init();
    return _system.getEngines();
  }

  @override
  Future<void> setEngine(String engineId) async {
    _engineId = engineId;
    if (engineId.isEmpty) return _system.setEngine(engineId);
    // Also when idle: the voice list is read right after this call.
    try {
      await _system.init();
    } on TtsUnavailableException {
      return;
    }
    await _system.setEngine(engineId);
  }

  // Language and voice are pushed one after the other. Routing waits for
  // [setVoice], or a change of language would briefly pick the wrong side.
  @override
  Future<void> setLanguage(String iso) async {
    _language = iso;
    await _apply((backend) => backend.setLanguage(iso));
  }

  @override
  Future<void> setVoice(TtsVoice? voice) async {
    _voice = voice;
    if (!await _route()) await _active!.setVoice(voice);
  }

  @override
  Future<void> setPitch(double pitch) async {
    _pitch = pitch;
    await _apply((backend) => backend.setPitch(pitch));
  }

  @override
  Future<void> setRate(double rate) async {
    _rate = rate;
    await _apply((backend) => backend.setRate(rate));
  }

  @override
  Future<void> prepare(String text) =>
      _apply((backend) => backend.prepare(text));

  @override
  Future<void> speak(
    String text, {
    TtsQueueMode mode = TtsQueueMode.flush,
  }) async {
    await _route();
    await _active!.speak(text, mode: mode);
  }

  @override
  Future<void> stop() => _apply((backend) => backend.stop());

  @override
  Future<void> dispose() async {
    await _embedded.dispose();
    await _system.dispose();
  }

  @override
  set onProgress(TtsProgressHandler? cb) {
    _embedded.onProgress = cb;
    _system.onProgress = cb;
  }

  @override
  set onCompletion(VoidCallback? cb) {
    _embedded.onCompletion = cb;
    _system.onCompletion = cb;
  }

  @override
  set onError(void Function(String error)? cb) {
    _embedded.onError = cb;
    _system.onError = cb;
  }
}
