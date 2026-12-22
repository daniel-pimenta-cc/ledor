import 'package:audio_session/audio_session.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ledor/features/rsvp_reader/data/services/tts_audio_focus.dart';

void main() {
  test('only another player taking over is for good on Android', () {
    final events = <String>[];
    final focus = TtsAudioFocus(
      onInterrupted: ({required isTemporary}) =>
          events.add(isTemporary ? 'moment' : 'good'),
      onInterruptionEnded: ({required mayResume}) =>
          events.add(mayResume ? 'resume' : 'stay'),
    );
    void send(bool begin, AudioInterruptionType type) =>
        focus.handleInterruption(AudioInterruptionEvent(begin, type));

    send(true, AudioInterruptionType.pause);
    send(false, AudioInterruptionType.pause);
    send(true, AudioInterruptionType.unknown);
    expect(events, ['moment', 'resume', 'good']);
  });
}
