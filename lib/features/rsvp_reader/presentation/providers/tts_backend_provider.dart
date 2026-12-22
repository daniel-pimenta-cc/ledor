import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/utils/platform_capabilities.dart';
import '../../data/services/embedded_tts_backend.dart';
import '../../data/services/flutter_tts_backend.dart';
import '../../data/services/routing_tts_backend.dart';
import '../../data/services/speechd_socket_backend.dart';
import '../../data/services/tts_backend.dart';
import '../../domain/entities/display_settings.dart';

/// Provides the single [TtsBackend] instance the engine uses. Selection by
/// platform:
///
/// - **Linux desktop**: [SpeechdSocketBackend] (persistent SSIP socket to
///   `speech-dispatcher`). When the daemon isn't running yet, the backend's
///   `init()` spawns it.
/// - **Everywhere else**: [FlutterTtsBackend].
///
/// Where the bundled English voice is available, [RoutingTtsBackend] puts it
/// in front of either.
///
/// The provider is `Provider` (not `autoDispose`) so the backend survives
/// reader re-mounts. The TTS player calls `dispose()` only when the app
/// shuts down — per-reader state lives on the engine notifier, not on the
/// backend.
final ttsBackendProvider = Provider<TtsBackend>((ref) {
  final TtsBackend system = PlatformCapabilities.isLinux
      ? SpeechdSocketBackend()
      : FlutterTtsBackend();
  final backend = PlatformCapabilities.supportsEmbeddedVoice
      ? RoutingTtsBackend(embedded: EmbeddedTtsBackend(), system: system)
      : system;
  ref.onDispose(backend.dispose);
  return backend;
});

/// Bumped when a voice preview is about to use the backend. The preview's
/// events would otherwise pass for the narration's.
final ttsPreviewTicketProvider = StateProvider<int>((_) => 0);

/// The voice that will actually speak under [settings]: the chosen one, or
/// the bundled default when nothing was chosen and it covers the language.
String? effectiveVoiceName(DisplaySettings settings) {
  final chosen = settings.ttsVoiceName;
  if (chosen != null && chosen.isNotEmpty) return chosen;
  return usesEmbeddedVoice(settings)
      ? EmbeddedTtsBackend.voices.first.name
      : null;
}

bool usesEmbeddedVoice(DisplaySettings settings) =>
    PlatformCapabilities.supportsEmbeddedVoice &&
    RoutingTtsBackend.usesEmbeddedVoice(
      voiceName: settings.ttsVoiceName,
      language: settings.ttsLanguage,
      engineId: settings.ttsEngineId,
    );
