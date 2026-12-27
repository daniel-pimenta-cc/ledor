import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ledor/features/rsvp_reader/domain/entities/rsvp_state.dart';
import 'package:ledor/features/rsvp_reader/domain/entities/sleep_timer.dart';
import 'package:ledor/features/rsvp_reader/presentation/widgets/sleep_timer_button.dart';
import 'package:ledor/l10n/generated/app_localizations.dart';

void main() {
  testWidgets('offers the timers and says how long is left', (tester) async {
    final chosen = <SleepTimer>[];
    Future<void> show(RsvpState state) => tester.pumpWidget(MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: SleepTimerButton(state: state, onSelected: chosen.add),
          ),
        ));

    await show(const RsvpState(bookId: 'book'));
    expect(find.textContaining('min'), findsNothing);
    await tester.tap(find.byIcon(Icons.bedtime_outlined));
    await tester.pumpAndSettle();
    expect(find.byType(PopupMenuItem<SleepTimer>), findsNWidgets(7));
    await tester.tap(find.text('End of chapter'));
    await tester.pumpAndSettle();
    expect(chosen, [SleepTimer.endOfChapter]);

    await show(RsvpState(
      bookId: 'book',
      sleepTimer: SleepTimer.minutes30,
      sleepAt: DateTime.now().add(const Duration(minutes: 12, seconds: 30)),
    ));
    expect(find.text('13 min'), findsOneWidget);
  });
}
