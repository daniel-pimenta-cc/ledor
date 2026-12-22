import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/services/embedded_tts_backend.dart';
import '../../data/services/tts_backend.dart';
import 'display_settings_provider.dart';
import 'tts_backend_provider.dart';

/// Loads the list of voices the platform backend reports **for the engine
/// the user selected** — the provider watches `ttsEngineId` and applies it
/// to the backend before listing, so an engine switch in the picker refaces
/// this list immediately (getVoices only sees the backend's active engine).
///
/// May complete with an empty list when the engine has no voices
/// installed (rare on Android, common on a stripped-down Linux), and may
/// complete with an error when the backend's `init()` fails (e.g.
/// `speech-dispatcher` missing). UI handles both via AsyncValue.when.
final ttsVoicesProvider = FutureProvider<List<TtsVoice>>((ref) async {
  final backend = ref.watch(ttsBackendProvider);
  final engineId = ref.watch(
    displaySettingsProvider.select((s) => s.ttsEngineId),
  );
  await backend.init();
  if (engineId != null && engineId.isNotEmpty) {
    await backend.setEngine(engineId);
  }
  final voices = await backend.getVoices();
  // Stable ordering: the bundled voices in their own order, then locale
  // (so the picker can group), then name.
  bool isBundled(TtsVoice v) =>
      v.name.startsWith(EmbeddedTtsBackend.voicePrefix);
  final system = voices.where((v) => !isBundled(v)).toList();
  system.sort((a, b) {
    final byLocale = a.locale.compareTo(b.locale);
    if (byLocale != 0) return byLocale;
    return a.name.compareTo(b.name);
  });
  return [...voices.where(isBundled), ...system];
});

/// Loads the list of TTS engines the platform backend can switch between.
///
/// Returns an empty list on platforms without engine selection (iOS,
/// macOS, Windows — all bundle a single synthesiser). On Android this
/// surfaces every installed `TTS_SERVICE` (Google TTS, Samsung TTS, Pico,
/// …); on Linux it surfaces the `speech-dispatcher` output modules
/// (`espeak-ng`, `festival`, …).
///
/// The UI hides the engine picker when this list has 0–1 entries since
/// there'd be nothing to pick between.
final ttsEnginesProvider = FutureProvider<List<TtsEngine>>((ref) async {
  final backend = ref.watch(ttsBackendProvider);
  final List<TtsEngine> engines;
  try {
    await backend.init();
    engines = [...await backend.getEngines()];
  } on TtsUnavailableException {
    return const [];
  }
  engines.sort((a, b) => a.displayName.compareTo(b.displayName));
  return engines;
});
