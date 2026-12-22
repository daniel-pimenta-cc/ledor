/// A stretch of text spoken in one breath, as offsets into its source.
class SpeechPiece {
  final int start;
  final int end;

  /// Silence that follows it, in seconds.
  final double pause;

  const SpeechPiece(this.start, this.end, this.pause);
}

const _sentencePause = 0.28;
const _paragraphPause = 0.58;

/// Paragraphs that end without punctuation are headings.
const _headingPause = 0.7;

/// "Yes." alone comes out flat, so short sentences ride with the next one.
const _minLength = 25;

/// Splits [text] into sentences. Line breaks are paragraph breaks.
List<SpeechPiece> splitIntoPieces(String text) {
  final words = _word.allMatches(text).toList();
  final pieces = <SpeechPiece>[];
  int? start;
  for (var i = 0; i < words.length; i++) {
    start ??= words[i].start;
    final end = words[i].end;
    final word = words[i][0]!;
    final isSentenceEnd = _sentenceEnd.hasMatch(word);
    final endsParagraph = i == words.length - 1 ||
        text.substring(end, words[i + 1].start).contains('\n');
    if (endsParagraph) {
      final isLast = i == words.length - 1;
      pieces.add(SpeechPiece(
        start,
        end,
        !isSentenceEnd && !isLast
            ? _headingPause
            : isLast
                ? _sentencePause
                : _paragraphPause,
      ));
      start = null;
    } else if (isSentenceEnd &&
        end - start >= _minLength &&
        !_abbreviation.hasMatch(word) &&
        !_continuation.hasMatch(words[i + 1][0]!)) {
      pieces.add(SpeechPiece(start, end, _sentencePause));
      start = null;
    }
  }
  return pieces;
}

/// Maps each word of [spoken] (the normalised text) back to the word of
/// [source] it came from: `{offset in spoken: offset in source}`.
///
/// "In 1912," becomes "In nineteen twelve,": words that survived anchor the
/// alignment, and whatever changed between two anchors is spread evenly.
Map<int, int> alignWords(String source, String spoken) {
  final a = _word.allMatches(source).toList();
  final b = _word.allMatches(spoken).toList();
  String key(Match m) => m[0]!.toLowerCase().replaceAll(_notAlphanumeric, '');
  final keysA = a.map(key).toList(), keysB = b.map(key).toList();

  // Longest common subsequence, by suffixes. Sentences are short.
  final common =
      List.generate(a.length + 1, (_) => List.filled(b.length + 1, 0));
  for (var i = a.length - 1; i >= 0; i--) {
    for (var j = b.length - 1; j >= 0; j--) {
      common[i][j] = keysA[i] == keysB[j]
          ? common[i + 1][j + 1] + 1
          : common[i + 1][j] > common[i][j + 1]
              ? common[i + 1][j]
              : common[i][j + 1];
    }
  }

  final out = <int, int>{};
  void spread(int fromA, int toA, int fromB, int toB) {
    for (var j = fromB; j < toB; j++) {
      final i = toA > fromA
          ? fromA + (j - fromB) * (toA - fromA) ~/ (toB - fromB)
          : fromA - 1;
      if (i >= 0) out[b[j].start] = a[i].start;
    }
  }

  var i = 0, j = 0, gapA = 0, gapB = 0;
  while (i < a.length && j < b.length) {
    if (keysA[i] == keysB[j]) {
      spread(gapA, i, gapB, j);
      out[b[j].start] = a[i].start;
      gapA = ++i;
      gapB = ++j;
    } else if (common[i + 1][j] >= common[i][j + 1]) {
      i++;
    } else {
      j++;
    }
  }
  spread(gapA, a.length, gapB, b.length);
  return out;
}

final _word = RegExp(r'\S+');
final _notAlphanumeric = RegExp(r'[^\p{L}\p{N}]', unicode: true);
final _sentenceEnd = RegExp(r'''[.!?…]["'”’»)\]]*$''');
final _abbreviation = RegExp(
  r'^["“‘(\[]?(?:\p{Lu}|Mr|Mrs|Ms|Dr|Prof|Rev|Hon|St|Mt|Jr|Sr|Gen|Col|Capt|'
  r'Lt|Sgt|vs|e\.g|i\.e|cf|etc|No|Nos|Vol|Fig|pp|p)\.$',
  unicode: true,
);

/// `"Stop!" he said`: the sentence goes on.
final _continuation = RegExp(r'^\p{Ll}', unicode: true);
