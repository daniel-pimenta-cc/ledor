/// Returns `true` when [text] ends a sentence — terminal punctuation that
/// the RSVP engine treats as a structural pause point. Shared by:
///   - `rsvp_engine_provider.computeWordIntervalMultiplier` (sentencePause)
///   - `context_scroll_view` (velocity-based sentence-skip on scroll)
///
/// Narration needs the stricter [sentenceEndsBetween].
bool wordEndsSentence(String text) {
  if (text.endsWith('…') || text.endsWith('...')) return true;
  return text.endsWith('.') || text.endsWith('!') || text.endsWith('?');
}

/// Whether [word] closes with terminal punctuation, counting `over."` and the
/// note stuck to "the century.14".
bool hasSentencePunctuation(String word) => _sentenceEnd.hasMatch(word);

/// Whether one sentence ends at [word] and another begins at [next]. Tells an
/// end from "Dr. Hale", "the U.S. Army", "(c. 428 BC)" and `"Stop!" he said`.
bool sentenceEndsBetween(String word, String next) =>
    hasSentencePunctuation(word) &&
    !_abbreviation.hasMatch(word) &&
    !_startsLowercase.hasMatch(next) &&
    !(_shortWord.hasMatch(word) && _startsWithDigit.hasMatch(next));

final _sentenceEnd = RegExp(
  r'''[.!?…]["'”’»)\]]*(?:\[\d{1,3}\])*$|'''
  r'''\p{L}["'”’»)\]]*[.!?…]["'”’»)\]]*\d{1,3}(?:[,–-]\d{1,3})*$''',
  unicode: true,
);
final _abbreviation = RegExp(
  r'^["“‘(\[]*(?:(?:\p{Lu}\.)*\p{Lu}|Mr|Mrs|Ms|Dr|Prof|Rev|Hon|St|Mt|Jr|Sr|'
  r'Gen|Col|Capt|Lt|Sgt|vs|e\.g|i\.e|cf|etc|No|Nos|Vol|Fig|pp|p)\.$',
  unicode: true,
);
final _startsLowercase = RegExp(r'^\p{Ll}', unicode: true);

/// "no. 39", "ca. 1800", "et al. 2004".
final _shortWord = RegExp(r'^["“‘(\[]*\p{L}{1,4}\.$', unicode: true);
final _startsWithDigit = RegExp(r'^[(\[]?\d');
