import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart';

import '../../../epub_import/domain/entities/chapter.dart';
import '../../domain/entities/display_settings.dart';
import '../../domain/entities/sentence_segment.dart';
import '../../domain/utils/sentence_extractor.dart';
import 'tts_backend.dart';

/// Pipelined wrapper around a [TtsBackend].
///
/// Pre-extracts the next [_lookahead] segments and enqueues them on the
/// backend with [TtsQueueMode.add] so the platform engine plays them
/// back-to-back with no audible gap. Without this, every chunk boundary
/// introduced a ~200–500ms IPC gap on Android (the time between the
/// completion handler firing and the next `speak()` being processed).
///
/// Responsibilities (vs the engine notifier):
/// - Owns the queue of in-flight + queued segments.
/// - Owns the cursor inside the spoken text (the engine subscribes via
///   [onWordAdvance] to keep `RsvpState.globalWordIndex` in sync).
/// - Owns the backend's progress / completion / error callbacks.
/// - Does **not** manage reading sessions, persistence, or display state —
///   those stay with the engine.
class TtsPlayer {
  final TtsBackend _backend;

  // ---- Content + settings ----
  List<Chapter> _chapters = const [];
  int _totalWords = 0;
  DisplaySettings _settings = const DisplaySettings();

  // Per-field snapshot of what the backend last accepted. Sentinel "_unset"
  // strings would be neater but the platform APIs never return null and
  // these getters are read on every settings push, so the extra
  // wrapping isn't worth it. Each field advances independently inside
  // [_applySettingsIfChanged] so a half-applied snapshot doesn't force
  // every later call to re-push everything.
  String? _appliedEngineId;
  String? _appliedLanguage;
  String? _appliedVoiceName;
  double? _appliedPitch;
  double? _appliedRate;
  bool _hasAppliedAny = false;

  // ---- Callbacks the owner subscribes to ----

  /// Fires whenever the cursor advances inside the spoken text.
  /// [newGlobalIndex] is the latest word index; [wordsAdvanced] is the
  /// number of words crossed since the previous call (≥ 1 for normal
  /// progress, larger for image-only ranges that were skipped silently).
  void Function(int newGlobalIndex, int wordsAdvanced)? onWordAdvance;

  /// Fires when the player starts and stops waiting for the backend to make a
  /// sound: synthesis takes a moment, more so while a voice is loading.
  void Function(bool isWaiting)? onWaitingChanged;

  /// Fires once when the last segment of the book finishes playing.
  VoidCallback? onBookFinished;

  /// Fires when the backend reports a fatal error. The player has already
  /// stopped + cleared its queue by the time this callback runs.
  void Function(String error)? onError;

  // ---- Internal state ----
  final Queue<_QueuedSegment> _queue = Queue();
  int _currentGlobalIndex = 0;

  /// Where the segment after the last queued one starts.
  int _nextStart = 0;
  Timer? _restart;
  bool _isPlaying = false;
  bool _isWaiting = false;
  bool _initialised = false;

  /// Bumped on every action that should invalidate in-flight callbacks
  /// (`pause`, `stop`, `seek`, `dispose`, `play`). Each queued segment
  /// captures the generation in which it was enqueued; stale completion /
  /// progress callbacks compare against the live counter and bail.
  int _generation = 0;

  /// Lookahead depth: 2 = one segment playing + one pre-queued so the
  /// platform engine (flutter_tts queueMode=1 / speech-dispatcher daemon
  /// socket) stitches them gap-free. Deeper helps nothing (the gap appears
  /// at every queue boundary, not just the second) and makes `stop()` slower.
  static const int _lookahead = 2;

  /// Wall-clock timestamp of the last progress callback we received from
  /// the backend. Used by [restartIfStalled] to detect a backend that
  /// went silent (e.g. Android killed the synth while the foreground
  /// service was misconfigured). `null` until the first callback fires.
  DateTime? _lastProgressAt;

  /// Threshold for [restartIfStalled]: after this long without a progress
  /// callback while `_isPlaying`, assume the backend is dead.
  static const _stallThreshold = Duration(seconds: 10);

  /// Wait before a settings change restarts the speech, so that dragging a
  /// slider or tapping "+" repeatedly restarts it once.
  static const _restartDelay = Duration(milliseconds: 400);

  TtsPlayer(this._backend);

  /// Lazily wires up the backend and subscribes to its callbacks. Safe to
  /// call multiple times. Re-throws any [TtsUnavailableException] the
  /// backend raises so the caller can show a user-actionable message.
  Future<void> init() async {
    if (_initialised) return;
    await _backend.init();
    _backend.onProgress = _onProgress;
    _backend.onCompletion = _onCompletion;
    _backend.onError = _onErrorInternal;
    _initialised = true;
  }

  /// Replaces the book content the player will read.
  void setContent(List<Chapter> chapters, int totalWords) {
    _chapters = chapters;
    _totalWords = totalWords;
  }

  /// Replaces the player's settings snapshot. While playing, a change that
  /// affects the speech restarts it from the current word: what is already
  /// queued was synthesised with the old voice and rate, and would otherwise
  /// go on for a minute or more.
  void setSettings(DisplaySettings settings) {
    final previous = _settings;
    _settings = settings;
    if (!_isPlaying) return;
    if (previous.ttsRate == settings.ttsRate &&
        previous.ttsPitch == settings.ttsPitch &&
        previous.ttsVoiceName == settings.ttsVoiceName &&
        previous.ttsLanguage == settings.ttsLanguage &&
        previous.ttsEngineId == settings.ttsEngineId) {
      return;
    }
    _restart?.cancel();
    _restart = Timer(_restartDelay, () => seek(_currentGlobalIndex));
  }

  /// Pushes the current settings snapshot to the backend right now.
  /// Useful right after init / mode entry so a subsequent voice preview
  /// (or the engine's own first speak) starts with the user's choices
  /// already in place — no need to wait for [play] to fire `setEngine` /
  /// `setLanguage` etc.
  ///
  /// No-op when the backend isn't initialised yet.
  Future<void> applySettings() async {
    if (!_initialised) return;
    await _applySettingsIfChanged();
  }

  /// Applies the settings and makes the first words ready, so that a [play]
  /// from [fromGlobalIndex] is heard right away.
  Future<void> prepare({required int fromGlobalIndex}) async {
    final myGen = _generation;
    await applySettings();
    if (!_initialised || _isPlaying || myGen != _generation) return;
    final segment = extractSentenceFrom(_chapters, fromGlobalIndex);
    if (segment == null || segment.isEmpty) return;
    await _backend.prepare(segment.spokenText);
  }

  /// Updates only the speech rate. The rest of the settings are unchanged.
  Future<void> setRate(double rate) async {
    setSettings(_settings.copyWith(ttsRate: rate));
    // While playing, the restart above applies it.
    if (!_initialised || _isPlaying) return;
    // Dedup via _appliedRate so a slider that re-emits the same value
    // (common with the capsule's stepper) doesn't burn IPC.
    if (_appliedRate == rate) return;
    await _backend.setRate(rate);
    _appliedRate = rate;
  }

  /// Starts playback from [fromGlobalIndex]. Applies the current settings
  /// to the backend before issuing the first `speak()`, then fills the
  /// pipeline with [_lookahead] queued segments so the platform engine
  /// stitches them together seamlessly.
  ///
  /// `_isPlaying` is set to `true` **synchronously** before any `await`
  /// so a `pause()` issued in the same tick (typical when the user taps
  /// pause right after play) sees the right state and actually stops the
  /// backend.
  Future<void> play({required int fromGlobalIndex}) async {
    if (_isPlaying) return;
    if (_totalWords == 0 || _chapters.isEmpty) return;

    _isPlaying = true;
    _generation++;
    final myGen = _generation;
    _currentGlobalIndex = fromGlobalIndex.clamp(0, _totalWords - 1);
    _nextStart = _currentGlobalIndex;
    _setWaiting(true);

    try {
      await init();
      if (myGen != _generation) return;
      await _applySettingsIfChanged();
      if (myGen != _generation) return;
      for (var i = 0; i < _lookahead; i++) {
        final more = await _enqueueNext();
        if (myGen != _generation) return;
        if (!more) break;
      }
    } catch (e) {
      if (myGen != _generation) return;
      _isPlaying = false;
      _setWaiting(false);
      _queue.clear();
      onError?.call(e.toString());
    }
  }

  /// Stops the backend and drains the local queue. Idempotent.
  Future<void> pause() async {
    // Even when idle: a [seek] or a restart may be about to play again.
    _generation++;
    if (!_isPlaying) return;
    _isPlaying = false;
    _setWaiting(false);
    _restart?.cancel();
    _queue.clear();
    // Clear the heartbeat so a subsequent restartIfStalled doesn't fire
    // because of a stale "no progress for 10s" reading from before the
    // pause.
    _lastProgressAt = null;
    if (_initialised) {
      try {
        await _backend.stop();
      } catch (_) {
        // stop() failures don't have a clean recovery — log and move on.
      }
    }
  }

  /// Moves the cursor to [globalIndex]. If the player was playing, the
  /// pipeline is rebuilt from the new position; if paused, only the cursor
  /// moves and the next [play] will pick up the new index.
  Future<void> seek(int globalIndex) async {
    _currentGlobalIndex =
        globalIndex.clamp(0, _totalWords == 0 ? 0 : _totalWords - 1);
    if (!_isPlaying) return;
    final stopped = pause();
    final myGen = _generation;
    await stopped;
    if (myGen != _generation) return;
    // Not the argument: another seek may have come in meanwhile.
    await play(fromGlobalIndex: _currentGlobalIndex);
  }

  /// Restarts playback from the current cursor when the backend has fallen
  /// silent unexpectedly (e.g. Android killed the synthesiser while the
  /// app was backgrounded without a foreground service). Detects stalls
  /// via lack of recent progress callbacks rather than queue depth — a
  /// killed backend can leave the queue full but never fire completion.
  /// Idempotent — safe to call when the player is healthy.
  Future<void> restartIfStalled() async {
    if (!_isPlaying) return;
    final last = _lastProgressAt;
    // Restart only when we've actually heard progress before AND it's
    // gone silent for too long. `last == null` means either the backend
    // hasn't started speaking yet (give it more time) or pause() just
    // cleared the heartbeat — neither warrants a restart.
    if (last == null) return;
    if (DateTime.now().difference(last) < _stallThreshold) return;

    _isPlaying = false; // play() refuses when already playing
    final myGen = ++_generation;
    _queue.clear();
    // A stall usually means the OS killed and recreated the native synth,
    // which comes back with default voice/language/rate — force a full
    // settings re-push instead of trusting the _applied* snapshot.
    _hasAppliedAny = false;
    try {
      await _backend.stop();
    } catch (_) {}
    if (myGen != _generation) return;
    await play(fromGlobalIndex: _currentGlobalIndex);
  }

  Future<void> dispose() async {
    _restart?.cancel();
    _isPlaying = false;
    _generation++;
    _queue.clear();
    if (_initialised) {
      // Before the await: the next book's player shares this backend and may
      // attach its own callbacks meanwhile.
      _backend.onProgress = null;
      _backend.onCompletion = null;
      _backend.onError = null;
      try {
        await _backend.stop();
      } catch (_) {}
    }
  }

  // ---- Internals ----

  /// Pushes every setting that differs from the per-field `_applied*`
  /// snapshot to the backend, advancing each snapshot field after its
  /// `await` succeeds. Each `await` checks the generation counter so a
  /// concurrent [pause] / [seek] / [dispose] aborts cleanly.
  ///
  /// The per-field snapshot (vs a single struct) means a half-applied
  /// state doesn't force every later call to re-push everything — only
  /// the fields that genuinely differ get an IPC roundtrip.
  Future<void> _applySettingsIfChanged() async {
    final s = _settings;
    final myGen = _generation;
    final firstApply = !_hasAppliedAny;

    // Switching engines (Android: flutter_tts tears down and rebuilds the
    // platform TTS client) silently resets voice/language/pitch/rate to the
    // new engine's defaults, so a change here forces every later block to
    // re-push even when the `_applied*` snapshot says the value is current.
    var engineChanged = false;
    if (firstApply || _appliedEngineId != s.ttsEngineId) {
      // Empty means none. Said out loud, since the backend outlives this
      // player and may still hold an engine chosen earlier.
      await _backend.setEngine(s.ttsEngineId ?? '');
      if (myGen != _generation) return;
      engineChanged = !firstApply;
      _appliedEngineId = s.ttsEngineId;
    }
    if (firstApply || engineChanged || _appliedLanguage != s.ttsLanguage) {
      await _backend.setLanguage(s.ttsLanguage);
      if (myGen != _generation) return;
      _appliedLanguage = s.ttsLanguage;
    }
    if (firstApply || engineChanged || _appliedVoiceName != s.ttsVoiceName) {
      final name = s.ttsVoiceName;
      if (name == null || name.isEmpty) {
        await _backend.setVoice(null);
      } else {
        await _backend.setVoice(TtsVoice(name: name, locale: s.ttsLanguage));
      }
      if (myGen != _generation) return;
      _appliedVoiceName = s.ttsVoiceName;
    }
    if (firstApply || engineChanged || _appliedPitch != s.ttsPitch) {
      await _backend.setPitch(s.ttsPitch);
      if (myGen != _generation) return;
      _appliedPitch = s.ttsPitch;
    }
    if (firstApply || engineChanged || _appliedRate != s.ttsRate) {
      await _backend.setRate(s.ttsRate);
      if (myGen != _generation) return;
      _appliedRate = s.ttsRate;
    }
    _hasAppliedAny = true;
  }

  /// Pulls the next speakable segment off the book and pushes it onto the
  /// backend's queue. Returns false when there is nothing left to queue, and
  /// finishes the book if nothing is playing either.
  Future<bool> _enqueueNext() async {
    SentenceSegment? segment;
    do {
      segment = _nextStart < _totalWords
          ? extractSentenceFrom(_chapters, _nextStart)
          : null;
      if (segment == null) {
        if (_queue.isEmpty) _finishBook();
        return false;
      }
      _nextStart = segment.endGlobalIndexExcl;
      // All-image ranges have nothing to say: move on. The highlight
      // follows when the next spoken word is reached.
    } while (segment.isEmpty);

    _queue.add(_QueuedSegment(segment, _generation));

    // First in the queue → flush; subsequent → add (pipelined). Settings
    // were applied via _applySettingsIfChanged earlier in [play], and a
    // change mid-flight restarts the pipeline (see [setSettings]).
    final mode = _queue.length == 1 ? TtsQueueMode.flush : TtsQueueMode.add;
    await _backend.speak(segment.spokenText, mode: mode);
    return true;
  }

  void _setWaiting(bool value) {
    if (_isWaiting == value) return;
    _isWaiting = value;
    onWaitingChanged?.call(value);
  }

  void _advanceTo(int globalIndex) {
    final target = globalIndex.clamp(0, _totalWords - 1);
    if (target <= _currentGlobalIndex) return;
    final advance = target - _currentGlobalIndex;
    _currentGlobalIndex = target;
    onWordAdvance?.call(target, advance);
  }

  void _finishBook() {
    _isPlaying = false;
    _setWaiting(false);
    _restart?.cancel();
    _advanceTo(_totalWords - 1);
    onBookFinished?.call();
  }

  void _onProgress(int charOffset, int charEnd, String word) {
    if (!_isPlaying) return;
    // Heartbeat for restartIfStalled — record even when the line below
    // bails out, since a too-early or out-of-range callback still proves
    // the backend is alive.
    _lastProgressAt = DateTime.now();
    if (_queue.isEmpty) return;
    final active = _queue.first;
    if (active.generation != _generation) return;
    _setWaiting(false);

    final segment = active.segment;
    final localIdx =
        charOffsetToTokenIndex(segment.tokenCharOffsets, charOffset);
    if (localIdx < 0) return;
    _advanceTo(segment.tokenGlobalIndices[localIdx]);
  }

  void _onCompletion() {
    if (!_isPlaying) return;
    if (_queue.isEmpty) return;
    final finished = _queue.removeFirst();
    if (finished.generation != _generation) return;

    // Cursor may still be inside the just-finished segment if the engine
    // didn't fire a progress callback on the final token (some engines
    // skip the last word). Align it to the segment end so the next
    // segment starts with a clean handoff.
    _advanceTo(finished.segment.endGlobalIndexExcl);
    // The owner may have paused on hearing that (sleep timer).
    if (finished.generation != _generation) return;

    // Refill the pipeline so the next segment is queued ahead of time.
    unawaited(_enqueueNext());
  }

  void _onErrorInternal(String error) {
    _restart?.cancel();
    _isPlaying = false;
    _setWaiting(false);
    _queue.clear();
    onError?.call(error);
  }
}

class _QueuedSegment {
  final SentenceSegment segment;
  final int generation;
  _QueuedSegment(this.segment, this.generation);
}
