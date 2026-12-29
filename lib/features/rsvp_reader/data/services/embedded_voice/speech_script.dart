import '../../../../../core/utils/sentence_boundary.dart';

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
    final endsParagraph = i == words.length - 1 ||
        text.substring(end, words[i + 1].start).contains('\n');
    if (endsParagraph) {
      final isLast = i == words.length - 1;
      pieces.add(SpeechPiece(
        start,
        end,
        !hasSentencePunctuation(word) && !isLast
            ? _headingPause
            : isLast
                ? _sentencePause
                : _paragraphPause,
      ));
      start = null;
    } else if (end - start >= _minLength &&
        sentenceEndsBetween(word, words[i + 1][0]!)) {
      pieces.add(SpeechPiece(start, end, _sentencePause));
      start = null;
    }
  }
  return pieces;
}

final _word = RegExp(r'\S+');
