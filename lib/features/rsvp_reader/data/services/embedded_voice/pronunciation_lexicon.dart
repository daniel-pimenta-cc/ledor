import 'english_numbers.dart';
import 'lexicon_file.dart';
import 'unicode_folding.dart';

const primaryStress = 'ˈ';
const secondaryStress = 'ˌ';
const _vowels = 'AIOQWYaiuæɑɒɔəɛɜɪʊʌᵻ';
const _consonants = 'bdfhjklmnpstvwzðŋɡɹɾʃʒʤʧθ';
const _pausePunctuation = ';:,.!?—…';

/// What the words *after* the current one sound like. English needs it to
/// choose "thuh" or "thee", "used" or "used to".
class SpeechContext {
  final bool? nextIsVowel;
  final bool nextIsTo;
  const SpeechContext({this.nextIsVowel, this.nextIsTo = false});

  /// The context seen by the word before one that sounds like [phonemes].
  SpeechContext before(String? phonemes, String text, String tag) {
    var vowel = nextIsVowel;
    for (final c in (phonemes ?? '').split('')) {
      if (c.isEmpty) break;
      if (_pausePunctuation.contains(c)) {
        vowel = null;
        break;
      }
      if (_vowels.contains(c) || _consonants.contains(c)) {
        vowel = _vowels.contains(c);
        break;
      }
    }
    return SpeechContext(
      nextIsVowel: vowel,
      nextIsTo: text == 'to' ||
          text == 'To' ||
          (text == 'TO' && (tag == 'TO' || tag == 'IN')),
    );
  }
}

/// Dictionary pronunciations with English inflection, stress and number rules.
/// Port of misaki's American `Lexicon` (Apache-2.0).
class PronunciationLexicon {
  final LexiconFile _gold;
  final LexiconFile _silver;
  final UnicodeFolding _unicode;
  final _cache = <String, String?>{};

  PronunciationLexicon(this._gold, this._silver, this._unicode);

  /// Phonemes for [text], or null when neither dictionary nor rules know it.
  String? call(
    String text,
    String tag,
    SpeechContext context, {
    required bool isHead,
  }) {
    final word = _unicode
        .nfkc(text.replaceAll('‘', "'").replaceAll('’', "'"));
    final double? stress = word == word.toLowerCase()
        ? null
        : word == word.toUpperCase()
            ? 2
            : 0.5;
    final phonemes = _word(word, tag, stress, context);
    if (phonemes != null) return phonemes;
    return _isNumber(word, isHead: isHead)
        ? _number(word, isHead: isHead)
        : null;
  }

  // ---- Dictionaries ----

  /// Dictionary words also match with a capital first letter, and proper
  /// names without it.
  String? _find(LexiconFile file, String prefix, String word) =>
      _cache.putIfAbsent('$prefix$word', () {
        final exact = file[word];
        if (exact != null || word.length < 2) return exact;
        final lower = word.toLowerCase();
        final capitalised = _capitalise(lower);
        if (lower == capitalised) return null;
        if (word == capitalised) return file[lower];
        if (word == lower) return file[capitalised];
        return null;
      });

  String? _inGold(String word) => _find(_gold, 'g', word);
  String? _inSilver(String word) => _find(_silver, 's', word);

  static String _capitalise(String s) => s[0].toUpperCase() + s.substring(1);

  /// Picks the reading of a heteronym: `DEFAULT=bˈO|VERB=bˈW`.
  static String? _reading(String? entry, String? tag, SpeechContext? context) {
    if (entry == null || !entry.contains('=')) return entry;
    final readings = {
      for (final part in entry.split('|'))
        part.substring(0, part.indexOf('=')):
            part.substring(part.indexOf('=') + 1),
    };
    final String? key;
    if (context != null &&
        context.nextIsVowel == null &&
        readings.containsKey('None')) {
      key = 'None';
    } else {
      key = readings.containsKey(tag) ? tag : _parentTag(tag);
    }
    final reading = readings[key] ?? readings['DEFAULT']!;
    return reading.isEmpty ? null : reading;
  }

  static String? _parentTag(String? tag) {
    if (tag == null) return null;
    if (tag.startsWith('VB')) return 'VERB';
    if (tag.startsWith('NN')) return 'NOUN';
    if (tag.startsWith('ADV') || tag.startsWith('RB')) return 'ADV';
    if (tag.startsWith('ADJ') || tag.startsWith('JJ')) return 'ADJ';
    return tag;
  }

  bool _isKnown(String word) {
    if (_inGold(word) != null ||
        _symbolNames.containsKey(word) ||
        _inSilver(word) != null) {
      return true;
    }
    if (!_asciiWord.hasMatch(word)) return false;
    if (word.length == 1) return true;
    if (word == word.toUpperCase() && _inGold(word.toLowerCase()) != null) {
      return true;
    }
    return word.substring(1) == word.substring(1).toUpperCase();
  }

  String? _lookup(
    String word,
    String? tag,
    double? stress,
    SpeechContext? context,
  ) {
    var key = word;
    var isName = false;
    if (word == word.toUpperCase() && _inGold(word) == null) {
      key = word.toLowerCase();
      isName = tag == 'NNP';
    }
    final entry = _inGold(key) ?? (isName ? null : _inSilver(key));
    final phonemes = _reading(entry, tag, context);
    if (phonemes == null || (isName && !phonemes.contains(primaryStress))) {
      final spelled = _spellOut(key);
      if (spelled != null) return spelled;
    }
    return phonemes == null ? null : applyStress(phonemes, stress);
  }

  /// Reads the letters one by one, stressing the last: "FBI".
  String? _spellOut(String word) {
    final letters = StringBuffer();
    for (final m in _letter.allMatches(word)) {
      final name = _inGold(m[0]!.toUpperCase());
      if (name == null) return null;
      letters.write(name);
    }
    final phonemes = applyStress(letters.toString(), 0);
    final last = phonemes.lastIndexOf(secondaryStress);
    return last < 0
        ? phonemes
        : phonemes.replaceRange(last, last + 1, primaryStress);
  }

  // ---- Words ----

  String? _word(
    String word,
    String tag,
    double? stress,
    SpeechContext context,
  ) {
    final special = _special(word, tag, stress, context);
    if (special != null) return special;

    var key = word;
    final lower = word.toLowerCase();
    if (word.length > 1 &&
        _lettersOnly.hasMatch(word.replaceAll("'", '')) &&
        word != lower &&
        (tag != 'NNP' || word.length > 7) &&
        _inGold(word) == null &&
        _inSilver(word) == null &&
        (word == word.toUpperCase() ||
            word.substring(1) == lower.substring(1)) &&
        (_inGold(lower) != null ||
            _inSilver(lower) != null ||
            _inflected(lower, tag, stress, stress, context) != null)) {
      key = lower;
    }
    if (_isKnown(key)) return _lookup(key, tag, stress, context);
    if (key.endsWith("s'")) {
      final possessive = "${key.substring(0, key.length - 2)}'s";
      if (_isKnown(possessive)) {
        return _lookup(possessive, tag, stress, context);
      }
    }
    if (key.endsWith("'")) {
      final bare = key.substring(0, key.length - 1);
      if (_isKnown(bare)) return _lookup(bare, tag, stress, context);
    }
    return _inflected(key, tag, stress, stress ?? 0.5, context);
  }

  String? _special(
    String word,
    String tag,
    double? stress,
    SpeechContext context,
  ) {
    if (tag == 'ADD' && _addressSymbols.containsKey(word)) {
      return _lookup(_addressSymbols[word]!, null, -0.5, context);
    }
    if (_symbolNames.containsKey(word)) {
      return _lookup(_symbolNames[word]!, null, null, context);
    }
    if (word.replaceAll(_outerDots, '').contains('.') &&
        _lettersOnly.hasMatch(word.replaceAll('.', '')) &&
        word.split('.').every((part) => part.length < 3)) {
      return _spellOut(word);
    }
    final atEnd = context.nextIsVowel == null;
    switch (word) {
      case 'a' || 'A':
        return tag == 'DT' ? 'ɐ' : 'ˈA';
      case 'am' || 'Am' || 'AM':
        if (tag.startsWith('NN')) return _spellOut(word);
        final stressed = atEnd || word != 'am' || (stress ?? 0) > 0;
        return stressed ? _inGold('am') : 'ɐm';
      case 'an' || 'An' || 'AN':
        return word == 'AN' && tag.startsWith('NN') ? _spellOut(word) : 'ɐn';
      case 'I' when tag == 'PRP':
        return '${secondaryStress}I';
      case 'by' || 'By' || 'BY' when _parentTag(tag) == 'ADV':
        return 'bˈI';
      case 'to' || 'To':
      case 'TO' when tag == 'TO' || tag == 'IN':
        return switch (context.nextIsVowel) {
          null => _inGold('to'),
          false => 'tə',
          true => 'tʊ',
        };
      case 'in' || 'In':
      case 'IN' when tag != 'NNP':
        return atEnd || tag != 'IN' ? '$primaryStressɪn' : 'ɪn';
      case 'the' || 'The':
      case 'THE' when tag == 'DT':
        return context.nextIsVowel == true ? 'ði' : 'ðə';
      case 'used' || 'Used' || 'USED':
        return _reading(
          _inGold('used'),
          (tag == 'VBD' || tag == 'JJ') && context.nextIsTo
              ? 'VBD'
              : 'DEFAULT',
          null,
        );
    }
    if (tag == 'IN' && _versus.hasMatch(word)) {
      return _lookup('versus', null, null, context);
    }
    return null;
  }

  // ---- Inflections ----

  String? _inflected(
    String word,
    String tag,
    double? stress,
    double? ingStress,
    SpeechContext context,
  ) =>
      _plural(word, tag, stress, context) ??
      _past(word, tag, stress, context) ??
      _gerund(word, tag, ingStress, context);

  String? _plural(String w, String? tag, double? stress, SpeechContext? ctx) {
    if (w.length < 3 || !w.endsWith('s')) return null;
    String cut(int n) => w.substring(0, w.length - n);
    final String stem;
    if (!w.endsWith('ss') && _isKnown(cut(1))) {
      stem = cut(1);
    } else if ((w.endsWith("'s") ||
            (w.length > 4 && w.endsWith('es') && !w.endsWith('ies'))) &&
        _isKnown(cut(2))) {
      stem = cut(2);
    } else if (w.length > 4 && w.endsWith('ies') && _isKnown('${cut(3)}y')) {
      stem = '${cut(3)}y';
    } else {
      return null;
    }
    return withS(_lookup(stem, tag, stress, ctx));
  }

  String? _past(String w, String tag, double? stress, SpeechContext ctx) {
    if (w.length < 4 || !w.endsWith('d')) return null;
    String cut(int n) => w.substring(0, w.length - n);
    final String stem;
    if (!w.endsWith('dd') && _isKnown(cut(1))) {
      stem = cut(1);
    } else if (w.length > 4 &&
        w.endsWith('ed') &&
        !w.endsWith('eed') &&
        _isKnown(cut(2))) {
      stem = cut(2);
    } else {
      return null;
    }
    return _withEd(_lookup(stem, tag, stress, ctx));
  }

  String? _gerund(String w, String tag, double? stress, SpeechContext ctx) {
    if (w.length < 5 || !w.endsWith('ing')) return null;
    String cut(int n) => w.substring(0, w.length - n);
    final String stem;
    if (w.length > 5 && _isKnown(cut(3))) {
      stem = cut(3);
    } else if (_isKnown('${cut(3)}e')) {
      stem = '${cut(3)}e';
    } else if (w.length > 5 &&
        _doubledConsonant.hasMatch(w) &&
        _isKnown(cut(4))) {
      stem = cut(4);
    } else {
      return null;
    }
    return _withIng(_lookup(stem, tag, stress, ctx));
  }

  /// Adds the "-s" sound: cats, dogs, horses.
  static String? withS(String? stem) {
    if (stem == null || stem.isEmpty) return null;
    final last = stem[stem.length - 1];
    if ('ptkfθ'.contains(last)) return '${stem}s';
    return 'szʃʒʧʤ'.contains(last) ? '$stemᵻz' : '${stem}z';
  }

  static String? _withEd(String? stem) {
    if (stem == null || stem.isEmpty) return null;
    final last = stem[stem.length - 1];
    if ('pkfθʃsʧ'.contains(last)) return '${stem}t';
    if (last == 'd') return '$stemᵻd';
    if (last != 't') return '${stem}d';
    if (stem.length < 2) return '$stemɪd';
    return _flaps(stem)
        ? '${stem.substring(0, stem.length - 1)}ɾᵻd'
        : '$stemᵻd';
  }

  static String? _withIng(String? stem) {
    if (stem == null || stem.isEmpty) return null;
    return _flaps(stem)
        ? '${stem.substring(0, stem.length - 1)}ɾɪŋ'
        : '$stemɪŋ';
  }

  /// Whether a final "t" softens before a vowel, as in "waiting".
  static bool _flaps(String stem) =>
      stem.length > 1 &&
      stem.endsWith('t') &&
      'AIOWYiuæɑəɛɪɹʊʌ'.contains(stem[stem.length - 2]);

  // ---- Numbers ----

  static bool _isNumber(String word, {required bool isHead}) {
    if (!word.contains(_digit)) return false;
    final digits = word.replaceFirst(_numberSuffix, '');
    return (isHead ? _signedNumber : _plainNumber).hasMatch(digits);
  }

  /// The normaliser already spelled out plain numbers, so what reaches this is
  /// glued to letters: "1980s", "B2", "MP3".
  String? _number(String word, {required bool isHead}) {
    final suffix = RegExp(r"[a-z']+$").firstMatch(word)?[0];
    var digits = suffix == null
        ? word
        : word.substring(0, word.length - suffix.length);
    final out = <String>[];
    void say(String words) {
      for (final w in words.split(RegExp('[^a-z]+'))) {
        if (w.isEmpty || w == 'and') continue;
        final spoken = _lookup(w, null, w == 'point' ? -2 : null, null);
        if (spoken != null) out.add(spoken);
      }
    }

    void sayEach(String s) => s.split('').forEach((d) => say(cardinalOf(d)));

    if (digits.startsWith('-')) {
      say('minus');
      digits = digits.substring(1);
    }
    final plain = digits.replaceAll(',', '');
    final isDigits = _digitsOnly.hasMatch(digits);
    final isOrdinal = const {'st', 'nd', 'rd', 'th'}.contains(suffix);
    if (isDigits && isOrdinal) {
      say(ordinal(int.parse(digits)));
    } else if (isDigits && digits.length == 4 && out.isEmpty) {
      say(year(int.parse(digits)));
    } else if (!isHead && !digits.contains('.')) {
      if (plain.startsWith('0') || plain.length > 3) {
        sayEach(plain);
      } else if (plain.length == 3 && !plain.endsWith('00')) {
        sayEach(plain[0]);
        if (plain[1] == '0') {
          out.add(_lookup('O', null, -2, null)!);
          sayEach(plain[2]);
        } else {
          say(cardinalOf(plain.substring(1)));
        }
      } else {
        say(cardinalOf(plain));
      }
    } else if (!isHead || '.'.allMatches(digits).length > 1) {
      for (final part in plain.split('.')) {
        if (part.isEmpty) continue;
        final eachDigit = part.startsWith('0') ||
            (part.length != 2 && part.substring(1).contains(RegExp('[^0]')));
        eachDigit ? sayEach(part) : say(cardinalOf(part));
      }
    } else if (!digits.contains('.')) {
      say(isOrdinal ? ordinal(int.parse(plain)) : cardinalOf(plain));
    } else {
      final dot = plain.indexOf('.');
      if (dot > 0) say(cardinalOf(plain.substring(0, dot)));
      say('point');
      sayEach(plain.substring(dot + 1));
    }
    if (out.isEmpty) return null;
    final phonemes = out.join(' ');
    return switch (suffix) {
      's' || "'s" => withS(phonemes),
      'ed' || "'d" => _withEd(phonemes),
      'ing' => _withIng(phonemes),
      _ => phonemes,
    };
  }
}

/// Re-stresses [phonemes]. [stress] runs from -2 (remove every mark) to 2
/// (force a primary one); null leaves them alone.
String applyStress(String phonemes, double? stress) {
  if (stress == null) return phonemes;
  final hasPrimary = phonemes.contains(primaryStress);
  final hasSecondary = phonemes.contains(secondaryStress);
  if (stress < -1) {
    return phonemes
        .replaceAll(primaryStress, '')
        .replaceAll(secondaryStress, '');
  }
  if (stress == -1 || ((stress == 0 || stress == -0.5) && hasPrimary)) {
    return phonemes
        .replaceAll(secondaryStress, '')
        .replaceAll(primaryStress, secondaryStress);
  }
  if (stress >= 0 && !hasPrimary && !hasSecondary) {
    final vowel = phonemes.indexOf(_vowel);
    return vowel < 0
        ? phonemes
        : phonemes.replaceRange(
            vowel,
            vowel,
            stress > 1 ? primaryStress : secondaryStress,
          );
  }
  if (stress >= 1 && !hasPrimary) {
    return phonemes.replaceAll(secondaryStress, primaryStress);
  }
  return phonemes;
}

const _addressSymbols = {'.': 'dot', '/': 'slash'};
const _symbolNames = {'%': 'percent', '&': 'and', '+': 'plus', '@': 'at'};

final _vowel = RegExp('[$_vowels]');
final _asciiWord = RegExp(r'^[A-Za-z]+$');
final _letter = RegExp(r'\p{L}', unicode: true);
final _lettersOnly = RegExp(r'^\p{L}+$', unicode: true);
final _outerDots = RegExp(r'^\.+|\.+$');
final _versus = RegExp(r'^vs\.?$', caseSensitive: false);
final _doubledConsonant = RegExp(r'([bcdgklmnprstvxz])\1ing$|cking$');
final _digit = RegExp('[0-9]');
final _digitsOnly = RegExp(r'^[0-9]+$');
final _numberSuffix = RegExp(r"(?:ing|'d|ed|'s|st|nd|rd|th|s)$");
final _plainNumber = RegExp(r'^[0-9,.]*$');
final _signedNumber = RegExp(r'^-?[0-9,.]*$');
