/// The slice of Unicode normalisation the text front end needs, driven by
/// tables exported from Python's `unicodedata` (Dart ships no normaliser).
class UnicodeFolding {
  final Map<String, String> _nfkc;
  final Map<String, String> _base;
  final Map<String, String> _compose;

  UnicodeFolding(Map<String, dynamic> tables)
      : _nfkc = (tables['nfkc'] as Map).cast(),
        _base = (tables['base'] as Map).cast(),
        _compose = (tables['compose'] as Map).cast();

  static bool _isMark(int rune) => rune >= 0x300 && rune < 0x370;
  static bool _isAscii(String s) => s.codeUnits.every((c) => c < 0x80);

  /// Compatibility composition: `ﬁ` → `fi`, `e` + acute → `é`.
  String nfkc(String text) {
    if (_isAscii(text)) return text;
    final out = <String>[];
    for (final rune in text.runes) {
      final c = String.fromCharCode(rune);
      if (_isMark(rune) && out.isNotEmpty) {
        final composed = _compose[out.last + c];
        if (composed != null) {
          out.last = composed;
          continue;
        }
      }
      out.add(_nfkc[c] ?? c);
    }
    return out.join();
  }

  /// `café` → `cafe`.
  String stripAccents(String text) {
    if (_isAscii(text)) return text;
    final out = StringBuffer();
    for (final rune in text.runes) {
      if (_isMark(rune)) continue;
      final c = String.fromCharCode(rune);
      out.write(_base[c] ?? c);
    }
    return out.toString();
  }
}
