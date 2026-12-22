/// Spells numbers the way the voice was trained to hear them:
/// `1234` → "one thousand, two hundred and thirty-four".
library;

const _small = [
  'zero', 'one', 'two', 'three', 'four', 'five', 'six', 'seven', 'eight', //
  'nine', 'ten', 'eleven', 'twelve', 'thirteen', 'fourteen', 'fifteen',
  'sixteen', 'seventeen', 'eighteen', 'nineteen',
];
const _tens = [
  '', '', 'twenty', 'thirty', 'forty', 'fifty', 'sixty', 'seventy', 'eighty', //
  'ninety',
];
const _scales = [
  '', 'thousand', 'million', 'billion', 'trillion', 'quadrillion', //
  'quintillion',
];
const _irregularOrdinals = {
  'one': 'first', 'two': 'second', 'three': 'third', 'five': 'fifth', //
  'eight': 'eighth', 'nine': 'ninth', 'twelve': 'twelfth',
};

String cardinal(int n) {
  if (n < 0) return 'minus ${cardinal(-n)}';
  if (n < 1000) return _belowThousand(n);
  final groups = <String>[];
  var rest = n;
  for (var scale = 0; rest > 0; scale++, rest ~/= 1000) {
    final group = rest % 1000;
    if (group == 0) continue;
    final words = _belowThousand(group);
    groups.insert(0, scale == 0 ? words : '$words ${_scales[scale]}');
  }
  // "one thousand and five", but "one thousand, two hundred and five".
  final last = n % 1000;
  if (last > 0 && last < 100) {
    final tail = groups.removeLast();
    return '${groups.join(', ')} and $tail';
  }
  return groups.join(', ');
}

String _belowThousand(int n) {
  if (n < 20) return _small[n];
  if (n < 100) {
    final unit = n % 10;
    return unit == 0 ? _tens[n ~/ 10] : '${_tens[n ~/ 10]}-${_small[unit]}';
  }
  final rest = n % 100;
  final hundreds = '${_small[n ~/ 100]} hundred';
  return rest == 0 ? hundreds : '$hundreds and ${_belowThousand(rest)}';
}

String ordinal(int n) {
  final words = cardinal(n);
  final cut = words.lastIndexOf(RegExp('[ -]')) + 1;
  final last = words.substring(cut);
  final spoken = _irregularOrdinals[last] ??
      (last.endsWith('y')
          ? '${last.substring(0, last.length - 1)}ieth'
          : last.endsWith('t')
              ? '${last}h'
              : '${last}th');
  return words.substring(0, cut) + spoken;
}

/// `1912` → "nineteen twelve", `1905` → "nineteen oh-five".
String year(int n) {
  final high = n ~/ 100, low = n % 100;
  if (high == 0 || (high % 10 == 0 && low < 10) || high >= 100) {
    return cardinal(n);
  }
  final tail = low == 0
      ? 'hundred'
      : low < 10
          ? 'oh-${cardinal(low)}'
          : cardinal(low);
  return '${cardinal(high)} $tail';
}

/// Digit strings too long for an [int] are read one digit at a time.
String cardinalOf(String digits) {
  if (digits.isEmpty) return cardinal(0);
  final n = digits.length > 18 ? null : int.tryParse(digits);
  return n == null ? spellDigits(digits) : cardinal(n);
}

String ordinalOf(String digits) =>
    digits.length > 18 ? spellDigits(digits) : ordinal(int.parse(digits));

String spellDigits(String digits) =>
    digits.split('').map((d) => cardinal(int.parse(d))).join(' ');
