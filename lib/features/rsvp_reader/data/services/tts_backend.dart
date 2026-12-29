import 'package:flutter/foundation.dart';

/// Engine-facing voice descriptor. Backends translate this to whatever shape
/// the underlying TTS engine expects (Map for `flutter_tts`, an SSIP
/// `SET SELF SYNTHESIS_VOICE` name for speech-dispatcher).
class TtsVoice {
  final String name;
  final String locale;
  final String? gender;

  const TtsVoice({
    required this.name,
    required this.locale,
    this.gender,
  });
}

/// Engine-facing descriptor for a TTS engine the user can switch between.
///
/// On Android this maps 1:1 to the installed TTS engines listed in system
/// settings (Google TTS, Samsung TTS, Pico, etc.). On Linux it maps to the
/// `speech-dispatcher` output modules (`espeak-ng`, `festival`, `flite`,
/// `rhvoice`, …). iOS / macOS / Windows have a single bundled synthesiser
/// and report an empty list.
class TtsEngine {
  /// Stable identifier used by the backend's `setEngine` call.
  final String id;

  /// Display name shown in the picker. Falls back to [id] when the
  /// backend can't provide a friendlier label.
  final String displayName;

  const TtsEngine({required this.id, required this.displayName});
}

/// Determines how a new `speak()` call interacts with utterances the
/// backend is already speaking or has queued.
enum TtsQueueMode {
  /// Cancel any in-flight utterance and play this one immediately.
  /// Default; matches the historical behaviour of `flutter_tts.speak`.
  flush,

  /// Append this utterance after the in-flight one. The native engine
  /// stitches them together, eliminating the IPC gap between segments.
  /// Used by [TtsPlayer] to pipeline lookahead segments.
  add,
}

/// Thrown by `TtsBackend.init` when the platform's TTS stack is missing or
/// not configured (e.g. `speech-dispatcher` not installed on Linux). The
/// reader UI catches this to show a user-actionable message rather than
/// crashing.
class TtsUnavailableException implements Exception {
  final String message;
  const TtsUnavailableException(this.message);

  @override
  String toString() => 'TtsUnavailableException: $message';
}

/// Callback signature for TTS progress events.
///
/// [charOffset] / [charEnd] are character positions inside the string passed
/// to [TtsBackend.speak]. The exact unit depends on the engine — Android
/// reports UTF-16 code units, iOS reports characters; for ASCII / common
/// Latin text they coincide. The engine implementation normalises this
/// where possible.
typedef TtsProgressHandler = void Function(
  int charOffset,
  int charEnd,
  String word,
);

/// Common interface for every TTS engine the reader knows about. Backends
/// are stateful (callbacks set via setters); a single instance is reused
/// for the whole life of the engine notifier and disposed when the
/// notifier disposes.
abstract class TtsBackend {
  /// Lazily wires up the underlying engine. Safe to call multiple times.
  /// Throws [TtsUnavailableException] when the platform stack isn't ready.
  Future<void> init();

  /// Returns the voices the engine knows about. May be empty (degraded
  /// path) — UI shows a "no voices available" message.
  Future<List<TtsVoice>> getVoices();

  /// Returns the TTS engines the user can switch between. Empty when the
  /// platform has only one engine (iOS / macOS / Windows).
  Future<List<TtsEngine>> getEngines();

  /// Switches the active engine. Caller passes the [TtsEngine.id], or an
  /// empty string to go back to not having chosen one. No-op when the backend
  /// doesn't support engine selection.
  Future<void> setEngine(String engineId);

  /// Selects the voice for subsequent [speak] calls. Pass `null` to clear
  /// (fall back to default for the current language).
  Future<void> setVoice(TtsVoice? voice);

  /// Sets the BCP-47 / ISO locale.
  Future<void> setLanguage(String iso);

  /// Speech rate on the audiobook scale: 1.0 = normal, range `[0.5, 3.0]`
  /// (`DisplaySettings.ttsRate`). Implementations map to platform-specific
  /// units — `flutter_tts` treats 0.5 as normal so [FlutterTtsBackend]
  /// halves the value; the Linux backend maps to SSIP's `[-100, +100]`.
  Future<void> setRate(double rate);

  /// Voice pitch. Caller passes `[0.5, 2.0]`.
  Future<void> setPitch(double pitch);

  /// Makes the start of [text] ready, so that a [speak] of it with the same
  /// voice and rate is heard right away. No-op when the backend has nothing to
  /// gain from it.
  Future<void> prepare(String text);

  /// Speaks [text] with the requested queue [mode].
  ///
  /// Returns once the request has been accepted; emission of the audio
  /// happens asynchronously and is observable through [onCompletion] /
  /// [onError] / [onProgress].
  Future<void> speak(String text, {TtsQueueMode mode = TtsQueueMode.flush});

  /// Cancels any in-flight speech AND drops every queued utterance from
  /// the native queue. Safe to call when idle.
  Future<void> stop();

  /// Releases native resources and detaches every callback. Safe to call
  /// after the backend is no longer needed; in practice today the
  /// backend is a singleton owned by `ttsBackendProvider` and only
  /// disposed when the app exits. Implementations may still allow a
  /// subsequent `init()` to re-attach handlers (they just shouldn't
  /// rely on it).
  Future<void> dispose();

  set onProgress(TtsProgressHandler? cb);
  set onCompletion(VoidCallback? cb);
  set onError(void Function(String error)? cb);
}
