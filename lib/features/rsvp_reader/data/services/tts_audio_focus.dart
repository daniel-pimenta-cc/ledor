import 'dart:async';

import 'package:audio_session/audio_session.dart';

/// Tells the OS that the app is narrating: other players pause, and a call
/// or unplugged headphones stop the narration. Mobile only.
class TtsAudioFocus {
  final void Function() _onInterrupted;
  AudioSession? _session;
  final _subscriptions = <StreamSubscription<void>>[];

  TtsAudioFocus({required void Function() onInterrupted})
      : _onInterrupted = onInterrupted;

  Future<void> acquire() async {
    var session = _session;
    if (session == null) {
      session = _session = await AudioSession.instance;
      await session.configure(const AudioSessionConfiguration.speech());
      _subscriptions
        ..add(session.interruptionEventStream.listen((event) {
          if (event.begin) _onInterrupted();
        }))
        ..add(session.becomingNoisyEventStream.listen((_) => _onInterrupted()));
    }
    await session.setActive(true);
  }

  Future<void> release() async => _session?.setActive(false);

  void dispose() {
    unawaited(release());
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
  }
}
