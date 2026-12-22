import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ledor/features/rsvp_reader/domain/entities/rsvp_state.dart';
import 'package:ledor/features/rsvp_reader/presentation/widgets/controls_transport_row.dart';
import 'package:ledor/l10n/generated/app_localizations.dart';

void main() {
  testWidgets('play spins while the voice starts, and still pauses',
      (tester) async {
    var taps = 0;
    Future<void> show({required bool starting}) => tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Builder(
              builder: (context) => ControlsTransportRow(
                state: RsvpState(
                  bookId: 'book',
                  isPlaying: true,
                  isVoiceStarting: starting,
                ),
                l10n: AppLocalizations.of(context)!,
                speedControl: const SizedBox(),
                onPlayPause: () => taps++,
                onSkipBack: () {},
                onSkipForward: () {},
              ),
            ),
          ),
        );

    await show(starting: true);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    await tester.tap(find.byIcon(Icons.pause_rounded));
    expect(taps, 1);

    await show(starting: false);
    await tester.pumpAndSettle();
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });
}
