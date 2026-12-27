import 'package:collection/collection.dart';

import '../../../../core/utils/sentence_boundary.dart';
import '../../../epub_import/domain/entities/chapter.dart';
import '../../../epub_import/domain/entities/word_token.dart';
import '../entities/sentence_segment.dart';

/// Default chunk cap handed to the TTS engine in one go.
///
/// `TtsPlayer` pipelines two of these via the backend's queue, so the
/// platform engine stitches them together with no audible gap. We still
/// cap the individual chunk so a single `stop()` (pause/seek) is fast and
/// the queue stays manageable on slow devices.
///
/// 200 tokens at ~6 chars/token ≈ 1200 chars per `speak()`, well below
/// the platform limits (Android: 4000, iOS: no hard limit).
const int kSentenceMaxTokens = 200;

/// Extracts the next chunk of speakable tokens starting at [startGlobalIndex].
///
/// Stops on:
///
/// - The next token would start a new chapter (the chapter title lands at
///   the start of the next call, giving the chapter pause a natural seam).
/// - [maxTokens] tokens have been accumulated (safety cap). The chunk then
///   ends at its last complete sentence, so that no sentence is read in two
///   halves.
///
/// Other sentence and paragraph ends don't stop it: chunking there would
/// re-introduce the per-`speak()` latency the larger chunks are meant to
/// avoid. Paragraphs are separated by a line break, which engines read as a
/// pause; without it, a heading runs into the text below.
///
/// Image tokens are part of the range (`endGlobalIndexExcl` includes them)
/// but never enter [SentenceSegment.spokenText] — they're silent.
///
/// Returns `null` when [startGlobalIndex] is past the end of the book or
/// the (chapterIndex, wordIndex) resolution lands on nothing speakable AND
/// no further tokens exist.
///
/// The name still says "sentence" for historical reasons (the engine was
/// originally one-speak-per-sentence); the unit is now a chapter chunk.
SentenceSegment? extractSentenceFrom(
  List<Chapter> chapters,
  int startGlobalIndex, {
  int maxTokens = kSentenceMaxTokens,
}) {
  if (chapters.isEmpty) return null;
  final start = _globalToLocal(chapters, startGlobalIndex);
  if (start == null) return null;

  int chapterIdx = start.$1;
  int wordIdx = start.$2;
  int globalIdx = startGlobalIndex;

  final buffer = StringBuffer();
  final tokenCharOffsets = <int>[];
  final tokenGlobalIndices = <int>[];

  int collected = 0;

  // The chunk as it was at the end of its last complete sentence.
  var sentenceEnd = (globalIdx: 0, chars: 0, tokens: 0);

  while (chapterIdx < chapters.length) {
    final tokens = chapters[chapterIdx].tokens;

    // Stop at chapter seam (the seam belongs to the NEXT segment so the
    // chapter title reads first after the pause).
    final isFirstTokenOfChapter = wordIdx == 0;
    if (isFirstTokenOfChapter && collected > 0) break;

    if (wordIdx >= tokens.length) {
      chapterIdx++;
      wordIdx = 0;
      continue;
    }

    final token = tokens[wordIdx];

    if (token.isImage) {
      // Image: included in the range, skipped in spokenText.
      collected++;
      globalIdx++;
      wordIdx++;
      continue;
    }

    if (token.isParagraphStart &&
        buffer.isNotEmpty &&
        !_continuesLine.hasMatch(token.text)) {
      buffer.write('\n');
    } else if (buffer.isNotEmpty &&
        !_continuesHyphenated(tokens[wordIdx - 1].text, token.text)) {
      buffer.write(' ');
    }
    tokenCharOffsets.add(buffer.length);
    tokenGlobalIndices.add(globalIdx);
    buffer.write(token.text);

    collected++;
    globalIdx++;
    wordIdx++;

    final next = wordIdx < tokens.length ? tokens[wordIdx].text : '';
    if (sentenceEndsBetween(token.text, next)) {
      sentenceEnd = (
        globalIdx: globalIdx,
        chars: buffer.length,
        tokens: tokenCharOffsets.length,
      );
    }
    if (collected >= maxTokens) {
      if (sentenceEnd.tokens == 0) break;
      return SentenceSegment(
        startGlobalIndex: startGlobalIndex,
        endGlobalIndexExcl: sentenceEnd.globalIdx,
        spokenText: buffer.toString().substring(0, sentenceEnd.chars),
        tokenCharOffsets:
            List.unmodifiable(tokenCharOffsets.take(sentenceEnd.tokens)),
        tokenGlobalIndices:
            List.unmodifiable(tokenGlobalIndices.take(sentenceEnd.tokens)),
      );
    }
  }

  if (collected == 0) return null;

  return SentenceSegment(
    startGlobalIndex: startGlobalIndex,
    endGlobalIndexExcl: globalIdx,
    spokenText: buffer.toString(),
    tokenCharOffsets: List.unmodifiable(tokenCharOffsets),
    tokenGlobalIndices: List.unmodifiable(tokenGlobalIndices),
  );
}

/// The tokenizer splits "well-known" after the hyphen so that RSVP can show
/// it in two steps; spoken, it is one word. Not so in "pre- and post-war".
bool _continuesHyphenated(String previous, String next) =>
    _openHyphen.hasMatch(previous) && !_conjunction.hasMatch(next);

/// EPUBs made from PDFs have one paragraph per printed line. One that opens
/// in lowercase is the rest of the sentence above.
final _continuesLine = RegExp(r'^\p{Ll}', unicode: true);

final _openHyphen = RegExp(r'[\p{L}\p{N}]-$', unicode: true);
final _conjunction = RegExp(r'^(?:and|or|to|e|ou|y|o|und|oder|et)$');

/// The start of the sentence holding [globalIndex].
int sentenceStart(List<Chapter> chapters, int globalIndex) {
  final at = _globalToLocal(chapters, globalIndex);
  if (at == null) return globalIndex;
  final tokens = chapters[at.$1].tokens;
  var i = at.$2;
  while (!_startsSentence(tokens, i)) {
    i--;
  }
  return globalIndex - (at.$2 - i);
}

/// The start of the sentence after the one holding [globalIndex], or null in
/// the last sentence of the book.
int? nextSentenceStart(List<Chapter> chapters, int globalIndex) {
  final at = _globalToLocal(chapters, globalIndex);
  if (at == null) return null;
  final tokens = chapters[at.$1].tokens;
  var i = at.$2 + 1;
  while (i < tokens.length && !_startsSentence(tokens, i)) {
    i++;
  }
  final next = globalIndex + (i - at.$2);
  return _globalToLocal(chapters, next) == null ? null : next;
}

bool _startsSentence(List<WordToken> tokens, int i) {
  if (i == 0) return true;
  final token = tokens[i], previous = tokens[i - 1];
  if (token.isImage) return false;
  return previous.isImage ||
      (token.isParagraphStart && !_continuesLine.hasMatch(token.text)) ||
      sentenceEndsBetween(previous.text, token.text);
}

/// Converts a book-level [globalIndex] into `(chapterIndex, wordIndex)`.
/// Returns `null` when the index is at or past the end of the book.
(int, int)? _globalToLocal(List<Chapter> chapters, int globalIndex) {
  if (globalIndex < 0) return null;
  int remaining = globalIndex;
  for (int c = 0; c < chapters.length; c++) {
    final len = chapters[c].tokens.length;
    if (remaining < len) {
      return (c, remaining);
    }
    remaining -= len;
  }
  return null;
}

/// Lower bound for [target] in a sorted [offsets] list.
///
/// Returns the index `i` such that `offsets[i] <= target < offsets[i+1]`
/// (or `offsets.length - 1` when [target] is past the last entry, or `-1`
/// when [target] is below the first entry).
///
/// Used by the TTS progress callback to map a charOffset reported by the
/// engine to the matching speakable-token index inside a [SentenceSegment].
int charOffsetToTokenIndex(List<int> offsets, int target) =>
    lowerBound(offsets, target + 1) - 1;
