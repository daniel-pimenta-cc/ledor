import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

/// Reader for the `.bin` files written by `tool/build_voice_assets.py`:
/// `[u32 header size][JSON header][raw tensors]`. Large tensors are int8 with
/// one scale per row and expand to float32 on load.
class TensorFile {
  final Map<String, dynamic> header;
  final Map<String, Float32List> tensors;

  TensorFile._(this.header, this.tensors);

  factory TensorFile.parse(Uint8List file) {
    // Copy when the asset view isn't aligned: typed views below need it.
    final bytes = file.offsetInBytes % 4 == 0 ? file : Uint8List.fromList(file);
    final data = ByteData.sublistView(bytes);
    final headerSize = data.getUint32(0, Endian.little);
    final header = jsonDecode(
      utf8.decode(Uint8List.sublistView(bytes, 4, 4 + headerSize)),
    ) as Map<String, dynamic>;
    final base = bytes.offsetInBytes + 4 + headerSize;

    final tensors = <String, Float32List>{};
    (header['tensors'] as Map<String, dynamic>).forEach((name, value) {
      final entry = value as Map<String, dynamic>;
      final shape = (entry['shape'] as List).cast<int>();
      final size = shape.fold(1, (a, b) => a * b);
      if (entry['f32'] case final int offset) {
        tensors[name] = bytes.buffer.asFloat32List(base + offset, size);
        return;
      }
      final rows = shape.first;
      final width = size ~/ rows;
      final raw = bytes.buffer.asInt8List(base + (entry['int8'] as int), size);
      final scale =
          bytes.buffer.asFloat32List(base + (entry['scale'] as int), rows);
      final out = Float32List(size);
      for (var r = 0, i = 0; r < rows; r++) {
        final s = scale[r];
        for (var c = 0; c < width; c++, i++) {
          out[i] = raw[i] * s;
        }
      }
      tensors[name] = out;
    });
    return TensorFile._(header, tensors);
  }

  Float32List operator [](String name) => tensors[name]!;
}

/// `weights` is row-major `[bias.length, x.length]`; returns `W·x + b`.
Float32List affine(Float32List weights, Float32List bias, Float32List x) {
  final width = x.length;
  final out = Float32List(bias.length);
  for (var r = 0, w = 0; r < out.length; r++) {
    var sum = bias[r];
    for (var c = 0; c < width; c++, w++) {
      sum += weights[w] * x[c];
    }
    out[r] = sum;
  }
  return out;
}

/// Layer normalisation over [x], in place.
void layerNorm(
  Float32List x,
  Float32List gain,
  Float32List bias, {
  required double epsilon,
}) {
  var mean = 0.0;
  for (final v in x) {
    mean += v;
  }
  mean /= x.length;
  var variance = 0.0;
  for (final v in x) {
    variance += (v - mean) * (v - mean);
  }
  final scale = 1 / math.sqrt(variance / x.length + epsilon);
  for (var i = 0; i < x.length; i++) {
    x[i] = (x[i] - mean) * scale * gain[i] + bias[i];
  }
}

int argMax(Float32List x) {
  var best = 0;
  for (var i = 1; i < x.length; i++) {
    if (x[i] > x[best]) best = i;
  }
  return best;
}
