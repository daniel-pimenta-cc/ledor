# Changelog

All notable changes to Ledor are documented here.

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and the project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

Release notes on GitHub are taken verbatim from the section matching the tag,
so each version heading below must stay in the `## [x.y.z]` shape.

## [Unreleased]

### Added

- Skip by sentence while listening, from the reader, the lock screen, a headset's
  next/previous buttons and the arrow keys on Linux. Playing again after a pause
  starts the sentence over (#62).
- Sleep timer: stop the narration after a while or at the end of the chapter
  (#63).

### Changed

- The bundled voice keeps up better on a slow phone with the screen off: it takes
  about 40% less CPU, prepares a minute ahead and has a larger audio buffer.
- The bundled voice makes its first sentence when the book opens and whenever you
  pause, so playing no longer waits for it.
- On Linux, the up and down arrows change the speech rate while listening. They
  changed the RSVP speed.

### Fixed

- The bundled voice reads what books are full of and it used to mangle: life
  dates and other spans of years ("(1755–1804)" came out as a phone number),
  Roman numerals ("Louis XIV" was spelled out), amounts such as "$15 million",
  and years B.C. It no longer reads footnote numbers aloud.
- The bundled voice slurred or skipped words between parentheses.
- The bundled voice carried a faint hiss that isn't in it, worst on Bluetooth
  headphones with a low bitrate.
- Sentences were cut in two at "U.S.", "no. 39" or "c. 428 BC".

## [0.4.0]

### Added

- A natural English voice built into the app, the same on Android and Linux:
  ten speakers, offline, nothing to install. It is the default for English;
  system voices are still there for every other language.
- The play button spins while the voice gets ready.
- Narration pauses for calls and notifications and picks up again after them. It
  stays paused when headphones are unplugged, and other players pause for it.

### Changed

- Changing the speed or the voice while listening takes effect right away, from
  the current word.
- Android downloads are now one APK per architecture. Pick `arm64-v8a` unless
  your phone is an old 32-bit one (`armeabi-v7a`).
- In RSVP, a dash on its own (dialogue lines) is shown together with the next
  word instead of flashing by itself. Thanks @bezig01 (#54).
- iOS builds now require iOS 16.

### Fixed

- Books converted from FB2 failed to import as if they were empty. Thanks
  @bezig01 (#50).
- The focus letter and its marks no longer drift apart on long words. Thanks
  @bezig01 (#52).
- Books with chapters made only of images could crash the narration, and books
  that end in an image never counted as finished.
- Hyphenated words were read in two pieces, headings ran into the text below,
  and long chapters were cut in the middle of a sentence.
- On Linux, the highlight for speech-dispatcher voices followed the words of the
  next chunk instead of the one being spoken. It is still an estimate.
- Leaving the reader with Android's back gesture while playing lost your place and
  could leave the narration running. Progress is now also saved every 100 words,
  so a killed app doesn't lose it either.
- On Linux, `Space` and the arrow keys scroll the text in e-reader mode instead
  of starting RSVP and changing the speed.
- Deleting a book now deletes its bookmarks too, on every synced device (#58).
- Moving around the text with the narration paused didn't save the new position.
- Pausing or closing the book right after a skip could leave the voice talking,
  and switching books mid-narration could freeze the highlight.
- Previewing a voice during the narration made it skip text.

## [0.3.1]

### Added

- Import several EPUBs at once, from the file picker or by dropping them onto
  the window on Linux. The import button counts progress and a summary says
  how many made it; a broken file no longer stops the rest. Thanks
  @guty3rrez (#42).
- Offline indicator. A cloud icon in the library shows when sync can't reach
  Drive; tapping it retries right away.

### Fixed

- The screen dimmed and locked while RSVP was playing on Android, since there
  is no touch input during playback. It now stays on while RSVP plays and goes
  back to the normal timeout on pause. Closes #43.
- The focus line and ORP marks jumped up and down whenever a long word shrank
  the font to fit. They now stay put; only the word itself shrinks.
  Closes #44.
- Reading offline popped a "Sync failed" message every time you paused. Losing
  the connection is no longer an error: sync retries every minute and pushes
  whatever is pending once you're back online. Settings changed offline are
  kept until they reach Drive, even across restarts. Closes #45.
- On Linux, the theme mode (System / Light / Dark) didn't survive a restart.
  Thanks @guty3rrez (#41).
- On Linux without zenity or kdialog, importing showed a generic error; it now
  says what to install. Thanks @guty3rrez (#42).

## [0.3.0]

### Added

- Floating mode switcher in the reader. The reading mode used to live behind an
  unlabelled glyph in the top bar; it is now a pill in the bottom-left corner
  that expands into named options, hides during playback, and steps aside as
  you scroll down.
- The chapter title in the top bar opens the chapter list, in every reading
  mode. Before, the only way in was a 14px glyph inside the playback dock —
  which e-reader mode hides entirely, leaving that mode with no chapter
  navigation at all. Closes #39.

### Changed

- The reader's settings sheet now carries only the settings that affect the
  mode you are reading in (3 rows in e-reader, 7 in RSVP, down from 22), with
  "All settings" opening the full page for everything else.
- The chapter list opens scrolled to the chapter you are in, and skips EPUB
  plumbing entries — split fragments and empty anchors under five words.
- The chapter title is no longer printed twice; the dock's status line now
  reads progress, time remaining and chapter counter on a single row.

### Fixed

- Text showed through the reader's floating pills when the background colour
  carried opacity, which the colour picker allows.
- The chapter list and side panel headings were hardcoded in English.

## [0.2.2]

### Fixed

- Reading progress synced between devices could land in the wrong place. The
  sync payload carried a `(chapterIndex, wordIndex)` pair, which only means
  something inside the tokenization that produced it — the same EPUB imported
  under a newer parser build splits into a different number of chapters, so
  chapter 8 on one device was chapter 11 on the other. Progress now travels as
  a book-global word cursor and is re-anchored onto the local chapter split on
  arrival. Books whose caches were built by different app versions can still
  land a few words off (same sentence); identical caches are exact.
- The reading percentage on library cards did not refresh when progress arrived
  from sync. The library derives it from the progress table but only recomputed
  when the books table changed, which sync does not always touch.

## [0.2.1]

### Fixed

- Folder-creation race in Drive sync that could produce duplicate `library/`
  folders.
- Linux desktop entry.

## [0.2.0]

### Added

- Google Drive sync in release builds, with a dedicated desktop OAuth loopback
  flow and its own landing page.

### Changed

- Repository audit: ~2k lines and 6 dependencies removed, plus sync and TTS
  fixes and the project website.
- CI test gate; coverage raised from 63% to 78%.

## [0.1.0]

### Added

- First tagged release: signed Android APK and Linux x64 bundle built on tag
  push.
- Bookmarks — named save points inside books and articles.
- Settings panel reorganised into categorised sections that reorder by the
  active reader mode.

### Changed

- Renamed from RSVP Reader to Ledor.
- Faster Android startup and book opening.
