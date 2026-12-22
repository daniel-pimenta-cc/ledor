import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:ledor/core/di/providers.dart';
import 'package:ledor/core/utils/text_tokenizer.dart';
import 'package:ledor/database/app_database.dart';
import 'package:ledor/features/book_library/data/services/book_persistence.dart';
import 'package:ledor/features/epub_import/domain/entities/chapter.dart';
import 'package:ledor/features/epub_import/domain/entities/parsed_book.dart';
import 'package:ledor/features/library_sync/presentation/providers/library_sync_provider.dart';
import 'package:ledor/features/rsvp_reader/domain/entities/rsvp_state.dart';
import 'package:ledor/features/rsvp_reader/presentation/providers/rsvp_engine_provider.dart';
import 'package:ledor/features/rsvp_reader/presentation/screens/rsvp_reader_screen.dart';
import 'package:ledor/l10n/generated/app_localizations.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

class _StubLibrarySyncNotifier extends LibrarySyncNotifier {
  _StubLibrarySyncNotifier(super.ref);

  @override
  void schedulePush() {}
}

/// google_fonts throws in the background when a font is missing, which fails
/// any test that lets real time pass: serve one local file for all of them.
void _mockGoogleFonts() {
  const fonts = [
    'fonts/RobotoMono-Regular.ttf',
    'fonts/RobotoMono-SemiBold.ttf',
    'fonts/RobotoMono-Bold.ttf',
  ];
  final font = File(
    '${Platform.environment['FLUTTER_ROOT']}'
    '/bin/cache/artifacts/material_fonts/Roboto-Regular.ttf',
  ).readAsBytesSync();
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMessageHandler('flutter/assets', (message) async {
    final key = utf8.decode(Uint8List.sublistView(message!));
    if (key == 'AssetManifest.bin') {
      return const StandardMessageCodec().encodeMessage({
        for (final f in fonts)
          f: [
            {'asset': f},
          ],
      });
    }
    return fonts.contains(key) ? ByteData.sublistView(font) : null;
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late ProviderContainer container;
  late String bookId;

  setUp(() {
    GoogleFonts.config.allowRuntimeFetching = false;
    _mockGoogleFonts();
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
    db = AppDatabase(NativeDatabase.memory());
    container = ProviderContainer(overrides: [
      appDatabaseProvider.overrideWithValue(db),
      librarySyncProvider.overrideWith(_StubLibrarySyncNotifier.new),
    ]);
  });

  tearDown(() async {
    container.dispose();
    await db.close();
  });

  RsvpState state() => container.read(rsvpEngineProvider(bookId));

  Future<void> settle(WidgetTester tester, {int rounds = 4}) async {
    for (var i = 0; i < rounds; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
    }
  }

  Future<void> openReader(WidgetTester tester) async {
    final text = [
      for (var p = 0; p < 60; p++)
        List.generate(40, (w) => 'word${p * 40 + w}').join(' '),
    ].join('\n\n');
    final tokens =
        TextTokenizer.tokenize(text, chapterIndex: 0, globalOffset: 0);
    bookId = (await tester.runAsync(
      () => persistParsedBook(
        booksDao: db.booksDao,
        tokensDao: db.cachedTokensDao,
        book: ParsedBook(
          title: 'Book',
          author: '',
          coverImage: null,
          chapters: [Chapter(title: 'One', tokens: tokens)],
          totalWords: tokens.length,
        ),
      ),
    ))!;
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: RsvpReaderScreen(bookId: bookId),
      ),
    ));
    for (var i = 0; i < 40 && state().isLoading; i++) {
      await settle(tester, rounds: 1);
    }
  }

  testWidgets('Space and the arrows turn pages in the e-reader', (tester) async {
    await openReader(tester);
    container.read(rsvpEngineProvider(bookId).notifier).enterEreaderMode();
    await tester.pumpAndSettle();
    final wpm = state().wpm;

    Future<int> press(LogicalKeyboardKey key) async {
      await tester.sendKeyEvent(key);
      await tester.pumpAndSettle();
      expect(state().mode, ReaderMode.ereader);
      expect(state().isPlaying, isFalse);
      return state().globalWordIndex;
    }

    final first = await press(LogicalKeyboardKey.space);
    final second = await press(LogicalKeyboardKey.arrowRight);
    final back = await press(LogicalKeyboardKey.arrowLeft);
    await press(LogicalKeyboardKey.arrowDown);

    expect(first, greaterThan(0));
    expect(second, greaterThan(first));
    expect(back, first);
    expect(state().wpm, wpm);

    // Lets the debounced save run.
    await tester.pump(const Duration(milliseconds: 300));
    await settle(tester);
  });

  testWidgets('leaving while playing stops the engine and keeps the place',
      (tester) async {
    await openReader(tester);
    final engine = container.read(rsvpEngineProvider(bookId).notifier)..play();
    for (var i = 0; i < 60; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    final reached = state().globalWordIndex;
    expect(reached, inInclusiveRange(5, 90));

    // Gone without a pause, as with Android's back gesture.
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: const SizedBox(),
    ));
    await settle(tester);

    expect(tester.takeException(), isNull);
    expect(engine.mounted, isFalse);
    final saved = await tester.runAsync(
      () => db.readingProgressDao.getProgressForBook(bookId),
    );
    expect(saved?.wordIndex, reached);
  });
}
