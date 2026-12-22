import 'dart:async';

import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';

/// Tells the OS that the app is narrating, so that other players pause, and
/// reports when something else needs the speaker. Mobile only.
class TtsAudioFocus {
  /// Something took the audio: for a moment (a notification, a call), or for
  /// good (another player, unplugged headphones).
  final void Function({required bool isTemporary}) onInterrupted;

  /// A temporary interruption is over.
  final void Function({required bool mayResume}) onInterruptionEnded;

  AudioSession? _session;
  final _subscriptions = <StreamSubscription<void>>[];

  TtsAudioFocus({
    required this.onInterrupted,
    required this.onInterruptionEnded,
  });

  Future<void> acquire() async {
    var session = _session;
    if (session == null) {
      session = _session = await AudioSession.instance;
      await session.configure(const AudioSessionConfiguration.speech());
      _subscriptions
        ..add(session.interruptionEventStream.listen(handleInterruption))
        ..add(session.becomingNoisyEventStream
            .listen((_) => onInterrupted(isTemporary: false)));
    }
    await session.setActive(true);
  }

  @visibleForTesting
  void handleInterruption(AudioInterruptionEvent event) {
    final isUnknown = event.type == AudioInterruptionType.unknown;
    if (!event.begin) {
      onInterruptionEnded(mayResume: !isUnknown);
      return;
    }
    // On Android "unknown" is a loss for good. iOS only says when it ends.
    onInterrupted(
      isTemporary:
          !isUnknown || defaultTargetPlatform == TargetPlatform.iOS,
    );
  }

  Future<void> release() async => _session?.setActive(false);

  void dispose() {
    unawaited(release());
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
  }
}
