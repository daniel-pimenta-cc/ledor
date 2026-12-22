import 'dart:math' as math;
import 'dart:typed_data';

import 'lexicon_file.dart';
import 'pos_tagger.dart';
import 'pronunciation_lexicon.dart';
import 'tensor_file.dart';
import 'text_normalizer.dart';
import 'unicode_folding.dart';
import 'voice_vocabulary.dart';
import 'word_speller.dart';

/// The files under `assets/voice/` that [EnglishPhonemizer] reads.
typedef PhonemizerData = ({
  Uint8List gold,
  Uint8List silver,
  Uint8List cmu,
  Uint8List tagger,
  Uint8List speller,
});

class PhonemizedText {
  /// [text] as it will be spoken, dates and numbers written out.
  final String text;
  final String phonemes;

  /// For each character of [phonemes], where in [text] its word starts.
  final List<int> textOffsets;

  const PhonemizedText(this.text, this.phonemes, this.textOffsets);
}

/// English text → the phoneme alphabet the embedded voice was trained on.
///
/// Mirrors the training pipeline (KittenTTS front end over misaki) step by
/// step: normaliser → tagger → gold/silver lexicons → CMUdict → speller. Any
/// deviation is audible as a wrong word, so
/// `test/.../english_phonemizer_test.dart` pins it to the Python reference.
class EnglishPhonemizer {
  final TextNormalizer _normalize;
  final PosTagger _tagger;
  final PronunciationLexicon _lexicon;
  final LexiconFile _cmu;
  final WordSpeller _speller;
  final UnicodeFolding _unicode;

  EnglishPhonemizer._(
    this._tagger,
    this._lexicon,
    this._cmu,
    this._speller,
    this._unicode,
  ) : _normalize = TextNormalizer(_unicode);

  factory EnglishPhonemizer(PhonemizerData data) {
    final tagger = TensorFile.parse(data.tagger);
    final unicode =
        UnicodeFolding(tagger.header['unicode'] as Map<String, dynamic>);
    return EnglishPhonemizer._(
      PosTagger(tagger),
      PronunciationLexicon(
        LexiconFile(data.gold),
        LexiconFile(data.silver),
        unicode,
      ),
      LexiconFile(data.cmu),
      WordSpeller(TensorFile.parse(data.speller)),
      unicode,
    );
  }

  PhonemizedText call(String source) {
    final text = _normalize(source);
    final words = _groupIntoWords(_tagger(text));
    var context = const SpeechContext();
    for (final word in words.reversed) {
      context = word.length == 1
          ? _sayToken(word.single, context)
          : _sayCompound(word, context);
    }
    return _render(text, words);
  }

  // ---- Grouping ----

  static List<List<_Piece>> _groupIntoWords(List<TaggedToken> tokens) {
    final words = <List<_Piece>>[];
    var offset = 0;
    var joinsPrevious = false;
    for (final token in tokens) {
      final parts = [
        for (final m in _subword.allMatches(token.text)) (m.start, m[0]!),
      ];
      for (var i = 0; i < parts.length; i++) {
        final (start, text) = parts[i];
        final isLast = i == parts.length - 1;
        final piece = _Piece(
          text,
          token.tag,
          offset + start,
          spaceAfter: isLast && token.spaceAfter,
        );
        if (token.tag == ':' && text == '-') {
          piece.phonemes = '—';
        } else if (_punctuationTags.contains(token.tag) &&
            !_asciiWord.hasMatch(text)) {
          piece.phonemes = _bracketPhonemes[token.tag] ??
              text.replaceAll(_notPunctuation, '');
        } else if (i > 0 &&
            !isLast &&
            text == '2' &&
            _letterAtEnd.hasMatch(parts[i - 1].$2) &&
            _letterAtStart.hasMatch(parts[i + 1].$2)) {
          piece.alias = 'to'; // "B2B"
        }
        if (piece.phonemes != null || piece.alias != null) {
          words.add([piece]);
          joinsPrevious = false;
        } else if (joinsPrevious) {
          piece.isHead = false;
          words.last.add(piece);
          joinsPrevious = !piece.spaceAfter;
        } else {
          words.add([piece]);
          joinsPrevious = !piece.spaceAfter;
        }
      }
      offset += token.text.length + (token.spaceAfter ? 1 : 0);
    }
    return words;
  }

  // ---- Pronunciation ----

  SpeechContext _sayToken(_Piece piece, SpeechContext context) {
    piece.phonemes ??= _lexicon(
          piece.alias ?? piece.text,
          piece.tag,
          context,
          isHead: piece.isHead,
        ) ??
        _fallback(piece.text);
    return context.before(piece.phonemes, piece.text, piece.tag);
  }

  /// Finds the longest dictionary matches inside a word made of several
  /// pieces ("well-worn", "don't"), from the end backwards.
  SpeechContext _sayCompound(List<_Piece> word, SpeechContext context) {
    var left = 0, right = word.length;
    while (left < right) {
      final span = word.sublist(left, right);
      String? phonemes;
      if (span.every((p) => p.phonemes == null)) {
        final text = _textOf(span), tag = _tagOf(span);
        phonemes = _lexicon(text, tag, context, isHead: span.first.isHead);
        if (phonemes != null) {
          span.first.phonemes = phonemes;
          for (final p in span.skip(1)) {
            p.phonemes = '';
          }
          context = context.before(phonemes, text, tag);
          right = left;
          left = 0;
          continue;
        }
      }
      if (left + 1 < right) {
        left++;
        continue;
      }
      right--;
      left = 0;
      final last = word[right];
      if (last.phonemes != null) continue;
      if (_junkOnly.hasMatch(last.text)) {
        last.phonemes = '';
        continue;
      }
      for (final p in word) {
        p.phonemes = '';
      }
      word.first.phonemes = _fallback(_textOf(word));
      return context;
    }
    _settleStress(word);
    return context;
  }

  /// Keeps one main stress per compound and decides where its parts are
  /// spoken as separate words.
  static void _settleStress(List<_Piece> word) {
    final text = _textOf(word);
    final kinds = {
      for (final rune in text.runes)
        if (!_junk.contains(String.fromCharCode(rune)))
          _anyLetter.hasMatch(String.fromCharCode(rune))
              ? 0
              : rune >= 0x30 && rune <= 0x39
                  ? 1
                  : 2,
    };
    final separate = text.contains('/') || kinds.length > 1;
    for (var i = 0; i < word.length; i++) {
      final piece = word[i];
      if (piece.phonemes == null) {
        if (i == word.length - 1 && _pause.hasMatch(piece.text)) {
          piece.phonemes = piece.text;
        }
      } else if (i > 0) {
        piece.spaceBefore = separate;
      }
    }
    if (separate) return;

    final spoken = [
      for (final p in word)
        if (p.phonemes?.isNotEmpty ?? false) p,
    ];
    if (spoken.length == 2 && spoken.first.text.length == 1) {
      spoken.last.phonemes = applyStress(spoken.last.phonemes!, -0.5);
      return;
    }
    bool stressed(_Piece p) => p.phonemes!.contains(primaryStress);
    if (spoken.length < 2 ||
        spoken.where(stressed).length <= (spoken.length + 1) ~/ 2) {
      return;
    }
    int weight(_Piece p) => p.phonemes!
        .split('')
        .fold(0, (sum, c) => sum + ('AIOQWYʤʧ'.contains(c) ? 2 : 1));
    final order = [for (var i = 0; i < spoken.length; i++) i]
      ..sort((a, b) {
        final byStress =
            (stressed(spoken[a]) ? 1 : 0) - (stressed(spoken[b]) ? 1 : 0);
        if (byStress != 0) return byStress;
        final byWeight = weight(spoken[a]) - weight(spoken[b]);
        return byWeight != 0 ? byWeight : a - b;
      });
    for (final i in order.take(spoken.length ~/ 2)) {
      spoken[i].phonemes = applyStress(spoken[i].phonemes!, -0.5);
    }
  }

  static String _textOf(List<_Piece> pieces) =>
      pieces.map((p) => p.text).join();

  /// The tag of the piece with the most (and most capitalised) letters.
  static String _tagOf(List<_Piece> pieces) {
    int weight(_Piece p) => p.text
        .split('')
        .fold(0, (sum, c) => sum + (c == c.toLowerCase() ? 1 : 2));
    return pieces.reduce((a, b) => weight(b) > weight(a) ? b : a).tag;
  }

  // ---- Words outside the lexicon ----

  String? _fallback(String text) {
    final folded = _unicode.stripAccents(
      text.replaceAllMapped(_ligature, (m) => _ligatures[m[0]]!),
    );
    final out = <String>[];
    final letters = StringBuffer();
    void flush() {
      final word = letters.toString().replaceAll(_edgePunctuation, '');
      letters.clear();
      if (word.isNotEmpty) out.add(_sayUnknown(word));
    }

    for (final c in folded.split('')) {
      final digit = int.tryParse(c);
      if (digit == null && _speller.canSpell(c)) {
        letters.write(c);
        continue;
      }
      flush();
      if (digit != null) out.add(_sayUnknown(_digitNames[digit]));
    }
    flush();
    final phonemes = out.where((p) => p.isNotEmpty).join(' ');
    return phonemes.isEmpty ? null : phonemes;
  }

  String _sayUnknown(String word) {
    final lower = word.toLowerCase();
    var known = _cmu[lower];
    if (known == null && lower.endsWith("'s")) {
      known = PronunciationLexicon.withS(
        _cmu[lower.substring(0, lower.length - 2)],
      );
    }
    if (known != null) return known;
    if (word.contains('-')) {
      return word
          .split('-')
          .where((part) => part.isNotEmpty)
          .map(_sayUnknown)
          .join(' ');
    }
    return _speller(word);
  }

  // ---- Output ----

  static PhonemizedText _render(String text, List<List<_Piece>> words) {
    final out = StringBuffer();
    final offsets = <int>[];
    void write(String s, int offset) {
      for (final c in s.split('')) {
        final symbol = _foldedSymbols[c] ?? c;
        if (symbol.isEmpty || !voiceVocabulary.containsKey(symbol)) continue;
        out.write(symbol);
        offsets.add(offset);
      }
    }

    for (final word in words) {
      var wordHasSound = false;
      for (final piece in word) {
        final phonemes = piece.phonemes ?? '';
        if (piece.spaceBefore && wordHasSound && phonemes.isNotEmpty) {
          write(' ', piece.offset);
        }
        if (phonemes.isNotEmpty) wordHasSound = true;
        write(phonemes, piece.offset);
      }
      if (word.last.spaceAfter) write(' ', word.last.offset);
    }
    final phonemes = out.toString();
    final start = phonemes.length - phonemes.trimLeft().length;
    final end = math.max(start, phonemes.trimRight().length);
    return PhonemizedText(
      text,
      phonemes.substring(start, end),
      offsets.sublist(start, end),
    );
  }
}

class _Piece {
  final String text;
  final String tag;
  final int offset;
  final bool spaceAfter;
  String? alias;
  String? phonemes;
  bool isHead = true;
  bool spaceBefore = false;

  _Piece(this.text, this.tag, this.offset, {required this.spaceAfter});
}

const _junk = "',-._‘’/";
const _punctuationTags = {
  '.', ',', '-LRB-', '-RRB-', '``', '""', "''", ':', r'$', '#', 'NFP', //
};
const _bracketPhonemes = {
  '-LRB-': '(', '-RRB-': ')', '``': '“', '""': '”', "''": '”', //
};
const _digitNames = [
  'zero', 'one', 'two', 'three', 'four', 'five', 'six', 'seven', 'eight', //
  'nine',
];
const _ligatures = {
  'ø': 'o', 'Ø': 'O', 'ß': 'ss', 'æ': 'ae', 'Æ': 'AE', 'œ': 'oe', //
  'Œ': 'OE', 'ł': 'l', 'Ł': 'L', 'đ': 'd', 'Đ': 'D', '’': "'",
};

/// Symbols the lexicons use and the voice hears under another name.
const _foldedSymbols = {'ɾ': 'T', 'ʔ': 't'};

/// misaki's sub-token split: camelCase, digits, apostrophes and separators.
final _subword = RegExp(
  r"^['‘’]+|\p{Lu}(?=\p{Lu}\p{Ll})|(?:^-)?(?:[0-9]?[,.]?[0-9])+|[-_]+|"
  r"['‘’]{2,}|\p{L}*?(?:['‘’]\p{L})*?\p{Ll}(?=\p{Lu})|\p{L}+(?:['‘’]\p{L})*|"
  r"[^-_\p{L}'‘’0-9]|['‘’]+$",
  unicode: true,
);
final _asciiWord = RegExp(r'^[A-Za-z]+$');
final _anyLetter = RegExp(r'\p{L}', unicode: true);
final _letterAtEnd = RegExp(r'\p{L}$', unicode: true);
final _letterAtStart = RegExp(r'^\p{L}', unicode: true);
final _notPunctuation = RegExp('[^;:,.!?—…"“”]');
final _junkOnly = RegExp('^[$_junk]+\$');
final _pause = RegExp(r'^[;:,.!?—…]$');
final _ligature = RegExp('[${_ligatures.keys.join()}]');
final _edgePunctuation = RegExp(r"^['\-.]+|['\-.]+$");
