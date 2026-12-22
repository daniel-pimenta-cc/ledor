import 'dart:math' as math;
import 'dart:typed_data';

import 'tensor_file.dart';

/// Guesses the pronunciation of a word no lexicon has, character by character.
///
/// Greedy decoding of a one-layer, one-head BART
/// (PeterReid/graphemes_to_phonemes_en_us, Apache-2.0). At 0.75M parameters it
/// takes a few milliseconds per word in plain Dart, so it needs no runtime.
class WordSpeller {
  final TensorFile _model;
  final Map<String, int> _graphemeIds;
  final String _phonemes;
  final _memo = <String, String>{};

  static const _dim = 128;
  static const _maxLength = 64;
  static const _start = 1, _end = 2;

  /// The alphabets open with four placeholders for the special tokens.
  static const _specials = 4;

  WordSpeller(this._model)
      : _phonemes = _model.header['phonemes'] as String,
        _graphemeIds = {
          for (final (i, c) in (_model.header['graphemes'] as String)
              .split('')
              .indexed)
            if (i >= _specials) c: i,
        };

  bool canSpell(String character) => _graphemeIds.containsKey(character);

  String call(String word) => _memo[word] ??= _spell(word);

  String _spell(String word) {
    final out = StringBuffer();
    for (var i = 0; i < word.length; i += _maxLength - 2) {
      final piece =
          word.substring(i, math.min(word.length, i + _maxLength - 2));
      _decode([
        _start,
        for (final c in piece.split('')) _graphemeIds[c]!,
        _end,
      ], out);
    }
    return out.toString();
  }

  void _decode(List<int> input, StringBuffer out) {
    final encoded = _encode(input);
    final crossKeys = _project('decoder.layers.0.encoder_attn.k_proj', encoded);
    final crossValues =
        _project('decoder.layers.0.encoder_attn.v_proj', encoded);
    final keys = <Float32List>[], values = <Float32List>[];

    var token = _start;
    // The last slot is reserved for the end token.
    for (var position = 0; position < _maxLength - 2; position++) {
      var h = _embed('decoder', token, position);
      const layer = 'decoder.layers.0';
      keys.add(_linear('$layer.self_attn.k_proj', h));
      values.add(_linear('$layer.self_attn.v_proj', h));
      h = _attend('$layer.self_attn', h, keys, values);
      h = _attend('$layer.encoder_attn', h, crossKeys, crossValues);
      h = _feedForward(layer, h);
      token = argMax(affine(
        _model['shared.weight'],
        _model['final_logits_bias'],
        h,
      ));
      if (token == _end) return;
      if (token >= _specials) out.write(_phonemes[token]);
    }
  }

  List<Float32List> _encode(List<int> input) {
    const layer = 'encoder.layers.0';
    final h = [
      for (var i = 0; i < input.length; i++) _embed('encoder', input[i], i),
    ];
    final keys = _project('$layer.self_attn.k_proj', h);
    final values = _project('$layer.self_attn.v_proj', h);
    return [
      for (final x in h)
        _feedForward(layer, _attend('$layer.self_attn', x, keys, values)),
    ];
  }

  Float32List _embed(String side, int token, int position) {
    final tokens = _model['shared.weight'];
    final positions = _model['$side.embed_positions.weight'];
    final out = Float32List(_dim);
    for (var i = 0; i < _dim; i++) {
      // BART offsets its learned positions by 2.
      out[i] = tokens[token * _dim + i] + positions[(position + 2) * _dim + i];
    }
    return _norm('$side.layernorm_embedding', out);
  }

  Float32List _attend(
    String name,
    Float32List x,
    List<Float32List> keys,
    List<Float32List> values,
  ) {
    final query = _linear('$name.q_proj', x);
    final scores = [
      for (final key in keys) _dot(query, key) / math.sqrt(_dim),
    ];
    final top = scores.reduce(math.max);
    final weights = [for (final s in scores) math.exp(s - top)];
    final total = weights.reduce((a, b) => a + b);
    final mixed = Float32List(_dim);
    for (var k = 0; k < values.length; k++) {
      final w = weights[k] / total;
      for (var i = 0; i < _dim; i++) {
        mixed[i] += values[k][i] * w;
      }
    }
    return _addAndNorm(
      '${name}_layer_norm',
      x,
      _linear('$name.out_proj', mixed),
    );
  }

  Float32List _feedForward(String layer, Float32List x) {
    final h = _linear('$layer.fc1', x);
    for (var i = 0; i < h.length; i++) {
      h[i] = 0.5 * h[i] * (1 + _erf(h[i] / math.sqrt2));
    }
    return _addAndNorm(
      '$layer.final_layer_norm',
      x,
      _linear('$layer.fc2', h),
    );
  }

  Float32List _addAndNorm(String name, Float32List x, Float32List delta) {
    for (var i = 0; i < _dim; i++) {
      delta[i] += x[i];
    }
    return _norm(name, delta);
  }

  Float32List _norm(String name, Float32List x) {
    layerNorm(x, _model['$name.weight'], _model['$name.bias'], epsilon: 1e-5);
    return x;
  }

  Float32List _linear(String name, Float32List x) =>
      affine(_model['$name.weight'], _model['$name.bias'], x);

  List<Float32List> _project(String name, List<Float32List> rows) =>
      [for (final row in rows) _linear(name, row)];

  static double _dot(Float32List a, Float32List b) {
    var sum = 0.0;
    for (var i = 0; i < a.length; i++) {
      sum += a[i] * b[i];
    }
    return sum;
  }

  /// Abramowitz & Stegun 7.1.26, |error| < 1.5e-7.
  static double _erf(double x) {
    final t = 1 / (1 + 0.3275911 * x.abs());
    final y = 1 -
        t *
            (0.254829592 +
                t *
                    (-0.284496736 +
                        t *
                            (1.421413741 +
                                t * (-1.453152027 + t * 1.061405429)))) *
            math.exp(-x * x);
    return x < 0 ? -y : y;
  }
}
