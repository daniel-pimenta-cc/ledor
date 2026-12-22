import 'dart:convert';
import 'dart:typed_data';

/// A `word<TAB>phonemes` file sorted by UTF-8 bytes, searched in place.
/// Parsing the three lexicons into maps would cost ~60 MB of heap.
class LexiconFile {
  static const _tab = 0x09, _newline = 0x0a;

  final Uint8List _bytes;
  const LexiconFile(this._bytes);

  String? operator [](String word) {
    final key = utf8.encode(word);
    var low = 0, high = _bytes.length;
    while (low < high) {
      var line = (low + high) >> 1;
      while (line > low && _bytes[line - 1] != _newline) {
        line--;
      }
      final order = _compare(key, line);
      if (order == 0) {
        final start = line + key.length + 1;
        return utf8.decode(
          Uint8List.sublistView(_bytes, start, _bytes.indexOf(_newline, start)),
        );
      }
      if (order < 0) {
        high = line;
      } else {
        low = _bytes.indexOf(_newline, line) + 1;
      }
    }
    return null;
  }

  int _compare(List<int> key, int line) {
    for (var i = 0; i < key.length; i++) {
      final byte = _bytes[line + i];
      if (byte == _tab) return 1;
      if (key[i] != byte) return key[i] - byte;
    }
    return _bytes[line + key.length] == _tab ? 0 : -1;
  }
}
