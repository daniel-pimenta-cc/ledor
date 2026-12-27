import 'package:flutter/material.dart';

import '../../../../core/theme/app_spacing.dart';
import '../../../../l10n/generated/app_localizations.dart';
import '../../domain/entities/rsvp_state.dart';
import '../../domain/entities/sleep_timer.dart';

/// Opens the sleep timer menu; once one is set, also says how long is left.
class SleepTimerButton extends StatelessWidget {
  final RsvpState state;
  final ValueChanged<SleepTimer> onSelected;

  const SleepTimerButton({
    required this.state,
    required this.onSelected,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final settings = state.displaySettings;
    final isOn = state.sleepTimer != SleepTimer.off;
    final color = isOn ? settings.orpColor : settings.wordColor.withAlpha(200);
    final left = _timeLeft(l10n);

    return PopupMenuButton<SleepTimer>(
      tooltip: l10n.sleepTimer,
      color: Color.lerp(settings.backgroundColor, Colors.white, 0.08),
      onSelected: onSelected,
      itemBuilder: (_) => [
        for (final timer in SleepTimer.values)
          PopupMenuItem(
            value: timer,
            child: Text(
              _labelOf(timer, l10n),
              style: TextStyle(
                color: timer == state.sleepTimer
                    ? settings.orpColor
                    : settings.wordColor,
              ),
            ),
          ),
      ],
      child: ConstrainedBox(
        constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                isOn ? Icons.bedtime_rounded : Icons.bedtime_outlined,
                size: 20,
                color: color,
              ),
              if (left != null) ...[
                const SizedBox(width: AppSpacing.xs),
                Text(
                  left,
                  style: TextStyle(
                    color: color,
                    fontSize: 12,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  String? _timeLeft(AppLocalizations l10n) {
    final sleepAt = state.sleepAt;
    if (state.sleepTimer.minutes == null || sleepAt == null) return null;
    final seconds = sleepAt.difference(DateTime.now()).inSeconds;
    return l10n.sleepTimerMinutes((seconds / 60).ceil());
  }

  static String _labelOf(SleepTimer timer, AppLocalizations l10n) =>
      switch (timer) {
        SleepTimer.off => l10n.sleepTimerOff,
        SleepTimer.endOfChapter => l10n.sleepTimerEndOfChapter,
        _ => l10n.sleepTimerMinutes(timer.minutes!),
      };
}
