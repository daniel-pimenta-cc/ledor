/// When the narration stops by itself.
enum SleepTimer {
  off,
  minutes5(minutes: 5),
  minutes15(minutes: 15),
  minutes30(minutes: 30),
  minutes45(minutes: 45),
  minutes60(minutes: 60),
  endOfChapter;

  final int? minutes;
  const SleepTimer({this.minutes});
}
