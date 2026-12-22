import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'tensor_file.dart';

class TaggedToken {
  final String text;
  final String tag;

  /// Whether a space follows the token in the source text.
  final bool spaceAfter;

  const TaggedToken(this.text, this.tag, {required this.spaceAfter});
}

/// Splits a sentence and labels each token with its Penn Treebank tag, which
/// is what tells "I read it yesterday" from "I read every day".
///
/// Pure-Dart port of spaCy's English tokenizer and `en_core_web_sm` tagger
/// (MIT). It has to agree with spaCy token by token: the pronunciation
/// lexicon is keyed by these exact tags.
class PosTagger {
  final TensorFile _model;
  final List<String> _labels;
  final List<int> _seeds;
  final Map<String, List<_Lexeme>> _rules;
  final Map<int, String> _norms;
  final Map<String, int> _symbols;

  PosTagger(this._model)
      : _labels = (_model.header['labels'] as List).cast(),
        _seeds = (_model.header['seeds'] as List).cast(),
        _symbols = (_model.header['symbols'] as Map).cast(),
        _norms = (_model.header['norms'] as Map<String, dynamic>)
            .map((id, norm) => MapEntry(int.parse(id), norm as String)),
        _rules = (_model.header['rules'] as Map<String, dynamic>).map(
          (text, parts) => MapEntry(text, [
            for (final part in parts as List)
              _Lexeme((part as List)[0] as String, part[1] as String?),
          ]),
        );

  List<TaggedToken> call(String text) {
    final tokens = <_Lexeme>[];
    final spaces = <bool>[];
    final chunks = text.split(' ');
    for (var i = 0; i < chunks.length; i++) {
      if (chunks[i].isEmpty) continue;
      _tokenize(chunks[i], tokens);
      while (spaces.length < tokens.length - 1) {
        spaces.add(false);
      }
      spaces.add(i < chunks.length - 1);
    }
    if (tokens.isEmpty) return const [];
    final tags = _tag(tokens, spaces);
    return [
      for (var i = 0; i < tokens.length; i++)
        TaggedToken(tokens[i].text, tags[i], spaceAfter: spaces[i]),
    ];
  }

  // ---- Tokenizer ----

  void _tokenize(String chunk, List<_Lexeme> out) {
    var rest = chunk;
    final suffixes = <String>[];
    while (rest.isNotEmpty && !_rules.containsKey(rest)) {
      final prefix = _prefix.matchAsPrefix(rest)?[0] ?? '';
      final withoutPrefix = rest.substring(prefix.length);
      if (prefix.isNotEmpty && _rules.containsKey(withoutPrefix)) {
        out.add(_Lexeme(prefix));
        rest = withoutPrefix;
        break;
      }
      final suffix = _suffix.firstMatch(withoutPrefix)?[0] ?? '';
      if (suffix.isNotEmpty) {
        final withoutSuffix = rest.substring(0, rest.length - suffix.length);
        if (_rules.containsKey(withoutSuffix)) {
          suffixes.add(suffix);
          rest = withoutSuffix;
          break;
        }
      }
      if (prefix.isEmpty && suffix.isEmpty) break;
      if (prefix.isNotEmpty) out.add(_Lexeme(prefix));
      if (suffix.isNotEmpty) suffixes.add(suffix);
      rest = rest.substring(prefix.length, rest.length - suffix.length);
    }
    if (rest.isNotEmpty) {
      final rule = _rules[rest];
      if (rule != null) {
        out.addAll(rule);
      } else {
        _splitInfixes(rest, out);
      }
    }
    out.addAll(suffixes.reversed.map(_Lexeme.new));
  }

  void _splitInfixes(String text, List<_Lexeme> out) {
    var start = 0;
    for (final m in _infix.allMatches(text)) {
      if (m.start == 0) continue;
      if (m.start != start) out.add(_Lexeme(text.substring(start, m.start)));
      out.add(_Lexeme(m[0]!));
      start = m.end;
    }
    if (start < text.length) out.add(_Lexeme(text.substring(start)));
  }

  // ---- Tagger ----

  static const _width = 96;
  static const _pieces = 3;
  static const _depth = 4;

  List<String> _tag(List<_Lexeme> tokens, List<bool> spaces) {
    // The encoder runs with [_depth] blank rows on each side, as in spaCy:
    // they stop being zero after the first layer, so they do matter.
    var rows = List.generate(
      tokens.length + 2 * _depth,
      (i) => i < _depth || i >= tokens.length + _depth
          ? Float32List(_width)
          : _maxout(0, _embed(tokens[i - _depth], spaces[i - _depth])),
    );
    final blank = Float32List(_width);
    for (var layer = 1; layer <= _depth; layer++) {
      rows = List.generate(rows.length, (i) {
        final window = Float32List(_width * 3)
          ..setAll(0, i > 0 ? rows[i - 1] : blank)
          ..setAll(_width, rows[i])
          ..setAll(_width * 2, i < rows.length - 1 ? rows[i + 1] : blank);
        final out = _maxout(layer, window);
        for (var c = 0; c < _width; c++) {
          out[c] += rows[i][c];
        }
        return out;
      });
    }
    return [
      for (var i = 0; i < tokens.length; i++)
        _labels[argMax(
          affine(_model['wOut'], _model['bOut'], rows[i + _depth]),
        )],
    ];
  }

  Float32List _embed(_Lexeme token, bool spaceAfter) {
    final runes = token.text.runes.toList();
    final norm = token.norm ??
        _norms[_stringId(token.text)] ??
        token.text.toLowerCase();
    final features = [
      _stringId(norm),
      _stringId(String.fromCharCode(runes.first)),
      _stringId(
        String.fromCharCodes(runes.sublist(math.max(0, runes.length - 3))),
      ),
      _stringId(_shape(runes)),
      spaceAfter ? 1 : 0,
      0, // IS_SPACE: the normaliser never leaves a whitespace token.
    ];
    final out = Float32List(_width * features.length);
    for (var f = 0; f < features.length; f++) {
      final table = _model['embed$f'];
      final size = table.length ~/ _width;
      for (final key in _hashKeys(features[f], _seeds[f])) {
        final row = key % size * _width;
        for (var c = 0; c < _width; c++) {
          out[f * _width + c] += table[row + c];
        }
      }
    }
    return out;
  }

  Float32List _maxout(int layer, Float32List input) {
    final y = affine(_model['w$layer'], _model['b$layer'], input);
    final out = Float32List(_width);
    for (var i = 0, p = 0; i < _width; i++, p += _pieces) {
      out[i] = math.max(y[p], math.max(y[p + 1], y[p + 2]));
    }
    layerNorm(out, _model['g$layer'], _model['h$layer'], epsilon: 1e-8);
    return out;
  }

  static String _shape(List<int> runes) {
    if (runes.length >= 100) return 'LONG';
    final out = StringBuffer();
    String? last;
    var run = 0;
    for (final rune in runes) {
      final c = String.fromCharCode(rune);
      final kind = _letter.hasMatch(c)
          ? (_upper.hasMatch(c) ? 'X' : 'x')
          : _digit.hasMatch(c)
              ? 'd'
              : c;
      run = kind == last ? run + 1 : 0;
      last = kind;
      if (run < 4) out.write(kind);
    }
    return out.toString();
  }

  int _stringId(String s) => _symbols[s] ?? _murmur64A(utf8.encode(s));
}

class _Lexeme {
  final String text;
  final String? norm;
  const _Lexeme(this.text, [this.norm]);
}

// ---- Hashes (spaCy's vocabulary ids and embedding rows) ----

int _murmur64A(List<int> data) {
  const m = 0xc6a4a7935bd1e995;
  var h = 1 ^ (data.length * m);
  final whole = data.length & ~7;
  for (var i = 0; i < whole; i += 8) {
    var k = 0;
    for (var b = 7; b >= 0; b--) {
      k = (k << 8) | data[i + b];
    }
    k *= m;
    k ^= k >>> 47;
    k *= m;
    h = (h ^ k) * m;
  }
  if (whole < data.length) {
    for (var i = data.length - 1; i >= whole; i--) {
      h ^= data[i] << (8 * (i - whole));
    }
    h *= m;
  }
  h ^= h >>> 47;
  h *= m;
  return h ^ (h >>> 47);
}

List<int> _hashKeys(int id, int seed) {
  int mix(int k) {
    k ^= k >>> 33;
    k *= 0xff51afd7ed558ccd;
    k ^= k >>> 33;
    k *= 0xc4ceb9fe1a85ec53;
    return k ^ (k >>> 33);
  }

  var h1 = id * 0x87c37b91114253d5;
  h1 = (h1 << 31) | (h1 >>> 33);
  h1 *= 0x4cf5ad432745937f;
  h1 ^= seed ^ 8;
  var h2 = seed ^ 8;
  h1 += h2;
  h2 += h1;
  h1 = mix(h1);
  h2 = mix(h2);
  h1 += h2;
  h2 += h1;
  return [h1 & 0xffffffff, h1 >>> 32, h2 & 0xffffffff, h2 >>> 32];
}

// ---- Patterns (spacy/lang/punctuation.py) ----

final _letter = RegExp(r'\p{L}', unicode: true);
final _upper = RegExp(r'\p{Lu}', unicode: true);
final _digit = RegExp(r'\p{Nd}', unicode: true);

const _quotes = '\'"”“`‘´’‚,„»«「」『』（）〔〕【】《》〈〉⟦⟧';
const _punct = r'…,:;!?¿؟¡()\[\]{}<>_#*&。？！，、；：～·।،۔؛٪';
const _currency = r'(?:US|C|A)?\$|[£€¥฿₽﷼₠-₿]';
const _units = 'km²|km³|km|m²|m³|dm²|dm³|dm|cm²|cm³|cm|mm²|mm³|mm|ha|µm|nm|'
    'yd|in|ft|kg|mg|µg|lb|oz|m/s|km/h|kmh|mph|hPa|Pa|mbar|mb|MB|kb|KB|gb|GB|'
    'tb|TB|m|g|t|T|G|M|K|%';
// Scripts without case (`Lo`) count as both upper and lower in spaCy.
const _lowerClass = r'\p{Ll}\p{Lo}';
const _upperClass = r'\p{Lu}\p{Lo}';

final _prefix = RegExp(
  '[§%=—–]|\\+(?![0-9])|\\.\\.+|[$_punct$_quotes]|$_currency|\\p{So}',
  unicode: true,
);
final _suffix = RegExp(
  "(?:\\.\\.+|[$_punct$_quotes]|\\p{So}|['’][sS]|[—–]|(?<=[0-9])\\+|"
  '(?<=°[FfCcKk])\\.|(?<=[0-9])(?:$_currency)|(?<=[0-9])(?:$_units)|'
  '(?<=[0-9$_lowerClass%²\\-+$_punct$_quotes|])\\.|'
  '(?<=[$_upperClass][$_upperClass])\\.)\$',
  unicode: true,
);
final _infix = RegExp(
  '\\.\\.+|…|\\p{So}|(?<=[0-9])[+\\-*^](?=[0-9\\-])|'
  '(?<=[$_lowerClass$_quotes])\\.(?=[$_upperClass$_quotes])|'
  r'(?<=\p{L}),(?=\p{L})|(?<=[\p{L}0-9])(?:---|--|——|[\-–—~])(?=\p{L})|'
  r'(?<=[\p{L}0-9])[:<>=\/](?=\p{L})',
  unicode: true,
);
