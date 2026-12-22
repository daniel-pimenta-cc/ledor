import 'english_numbers.dart';
import 'unicode_folding.dart';

/// Expands written English into the words a reader would say, so the
/// phonemizer never sees dates, money, units or abbreviations.
///
/// Rule-for-rule port of `tts_norm.py` (KittenTTS, Apache-2.0): the voice was
/// trained on text normalised by those exact rules, in this exact order.
class TextNormalizer {
  final UnicodeFolding _unicode;

  const TextNormalizer(this._unicode);

  String call(String text) {
    var s = _unicode
        .nfkc(text)
        .replaceAll('’', "'")
        .replaceAll('‘', "'")
        .replaceAll('“', '"')
        .replaceAll('”', '"')
        .replaceAll('—', ' - ')
        .replaceAll('–', '-')
        .replaceAll('…', '...');
    s = s.replaceAll(_url, ' link ').replaceAll(_email, ' email address ');
    s = s
        .replaceAll(_eg, 'for example,')
        .replaceAll(_ie, 'that is,')
        .replaceAll(_etc, 'etcetera')
        .replaceAll(_vs, 'versus');
    s = _dates(s);
    s = s.replaceAllMapped(_time, _spokenTime);
    s = s.replaceAllMapped(_bareHour, _spokenHour);
    s = s.replaceAllMapped(_phone, _spokenPhone);
    s = s.replaceAllMapped(_money, _spokenMoney);
    s = s.replaceAllMapped(
      _version,
      (m) => [m[1]!, m[2]!, m[3]!].map(cardinalOf).join(' point '),
    );
    s = s.replaceAllMapped(_fraction, _spokenFraction);
    s = s.replaceAllMapped(
      _magnitude,
      (m) => '${_decimal(m[1]!)} ${_magnitudes[m[2]!.toLowerCase()]}',
    );
    s = _units(s);
    s = _abbreviations(s);
    s = s.replaceAllMapped(_roman, (m) {
      final n = _romans[m[2]!.toLowerCase()];
      return n == null ? m[0]! : '${m[1]} ${cardinal(n)}';
    });
    s = s.replaceAllMapped(_ordinalDigits, (m) => _ordinalOf(m[1]!));
    s = s.replaceAllMapped(
      _range,
      (m) => '${cardinalOf(m[1]!)} to ${cardinalOf(m[2]!)}',
    );
    s = s.replaceAllMapped(_symbol, (m) => _symbols[m[0]]!);
    s = s.replaceAllMapped(_negative, (m) => 'minus ${m[1]}');
    s = s.replaceAllMapped(_number, (m) {
      final digits = m[0]!;
      final isYear = digits.length == 4 && !digits.contains(RegExp('[,.]'));
      return isYear ? _year(int.parse(digits)) : _decimal(digits);
    });
    return s
        .replaceAll(':', ',')
        .replaceAll(_unspeakable, ' ')
        .replaceAllMapped(_spaceBeforePunctuation, (m) => m[1]!)
        .replaceAllMapped(_gluedPunctuation, (m) => '${m[1]} ')
        .replaceAll(_spaces, ' ')
        .trim();
  }

  // ---- Rules ----

  static String _dates(String s) => s
          .replaceAllMapped(_isoDate, (m) {
        final month = int.parse(m[2]!), day = int.parse(m[3]!);
        if (!_isDate(month, day)) return m[0]!;
        return _spokenDate(_months[month - 1], day, int.parse(m[1]!));
      }).replaceAllMapped(_slashDate, (m) {
        final month = int.parse(m[1]!), day = int.parse(m[2]!);
        var y = int.parse(m[3]!);
        if (!_isDate(month, day)) return m[0]!;
        if (y < 100) y += y < 50 ? 2000 : 1900;
        return _spokenDate(_months[month - 1], day, y);
      }).replaceAllMapped(
        _monthDate,
        (m) => _spokenDate(m[1]!, int.parse(m[2]!), int.parse(m[3]!)),
      );

  static bool _isDate(int month, int day) =>
      month >= 1 && month <= 12 && day >= 1 && day <= 31;

  static String _spokenDate(String month, int day, int y) =>
      '$month ${ordinal(day)}, ${_year(y)}';

  static String _year(int y) =>
      y >= 1100 && y <= 2099 ? year(y) : cardinal(y);

  static String _spokenTime(Match m) {
    final h = int.parse(m[1]!), minute = int.parse(m[2]!);
    if (h > 23 || minute > 59) return m[0]!;
    final marker = m[3]?.toLowerCase();
    final suffix = marker != null
        ? (marker.startsWith('a') ? ' AM' : ' PM')
        : h == 0
            ? ' AM'
            : '';
    final hour = marker == null && h == 0 ? 12 : h;
    final spokenHour =
        cardinal(suffix.isEmpty || hour <= 12 ? hour : hour - 12);
    final String spoken;
    if (minute == 0) {
      spoken = suffix.isEmpty ? "$spokenHour o'clock" : spokenHour;
    } else if (minute < 10) {
      spoken = '$spokenHour oh ${cardinal(minute)}';
    } else {
      spoken = '$spokenHour ${cardinal(minute)}';
    }
    return _keepFinalDot(m, spoken + suffix);
  }

  static String _spokenHour(Match m) {
    final h = int.parse(m[1]!);
    if (h < 1 || h > 12) return m[0]!;
    final half = m[2]!.toLowerCase() == 'a' ? 'AM' : 'PM';
    return _keepFinalDot(m, '${cardinal(h)} $half');
  }

  /// "p.m." swallows a sentence-final period; put it back when the match did
  /// end the sentence, or the voice loses the closing intonation.
  static String _keepFinalDot(Match m, String spoken) {
    if (!m[0]!.endsWith('.')) return spoken;
    final rest = m.input.substring(m.end);
    final next = rest.trimLeft();
    if (next.isEmpty) return '$spoken.';
    final startsSentence =
        next.length < rest.length && _upperStart.hasMatch(next);
    return startsSentence ? '$spoken.' : spoken;
  }

  static String _spokenPhone(Match m) {
    final digits = m[0]!.replaceAll(RegExp(r'\D'), '');
    if (digits.length < 7 || digits.length > 11) return m[0]!;
    final hasCountry = digits.length == 11 && digits.startsWith('1');
    final local = hasCountry ? digits.substring(1) : digits;
    return [
      if (hasCountry) 'one',
      spellDigits(local.substring(0, 3)),
      spellDigits(local.substring(3, 6)),
      if (local.length > 6) spellDigits(local.substring(6)),
    ].join(', ');
  }

  static String _spokenMoney(Match m) {
    final amount = m[1]!.replaceAll(',', '');
    final parts = amount.split('.');
    final whole = cardinalOf(parts[0]);
    final suffix = m[2]?.toLowerCase();
    if (suffix != null) {
      final cents = parts.length > 1 ? parts[1] : '';
      final isWhole = cents.replaceAll('0', '').isEmpty;
      final spoken = isWhole ? whole : '$whole point ${spellDigits(cents)}';
      return '$spoken ${_magnitudes[suffix]} dollars';
    }
    final dollars = '$whole dollar${int.tryParse(parts[0]) == 1 ? '' : 's'}';
    if (parts.length == 1) return dollars;
    final cents = int.parse('${parts[1]}00'.substring(0, 2));
    if (cents == 0) return dollars;
    return '$dollars and ${cardinal(cents)} cent${cents == 1 ? '' : 's'}';
  }

  static String _spokenFraction(Match m) {
    final a = int.parse(m[1]!), b = int.parse(m[2]!);
    final known = _fractions['$a/$b'];
    if (known != null) return known;
    if (b == 0) return m[0]!;
    return '${cardinal(a)} ${ordinal(b)}${a == 1 ? '' : 's'}';
  }

  static String _units(String s) => s.replaceAllMapped(_unit, (m) {
        var word = _unitNames[m[2]!.toLowerCase()]!;
        final amount = m[1]!.replaceAll(',', '');
        if (amount == '1' || amount == '1.0') {
          word = word.replaceFirst(RegExp(r's+$'), '');
        }
        return '${_decimal(m[1]!)} $word';
      }).replaceAllMapped(_degrees, (m) {
        final raw = m[1]!;
        final negative = raw.startsWith('-') || raw.startsWith('−');
        final value = _decimal(negative ? raw.substring(1) : raw);
        final scale = m[2]!.toUpperCase() == 'C' ? 'Celsius' : 'Fahrenheit';
        return '${negative ? 'minus ' : ''}$value degrees $scale';
      });

  static String _abbreviations(String s) => s
      // "St. Paul" is Saint, "Paul St." is Street.
      .replaceAll(_saint, 'Saint ')
      .replaceAll(_streetAtEnd, 'Street.')
      .replaceAll(_street, 'Street')
      .replaceAll(_avenue, 'Avenue')
      .replaceAll(_road, 'Road')
      .replaceAll(_boulevard, 'Boulevard')
      .replaceAll(_numero, 'number ')
      .replaceAll(_numeros, 'numbers ')
      .replaceAllMapped(_calendar, (m) => _calendarNames[m[1]]!)
      .replaceAllMapped(
        _abbreviation,
        (m) => _abbreviationNames[m[1]!.toLowerCase()]!,
      );

  static String _ordinalOf(String digits) {
    final n = int.tryParse(digits);
    return n == null ? spellDigits(digits) : ordinal(n);
  }

  static String _decimal(String token) {
    final t = token.replaceAll(',', '');
    if (!t.contains(RegExp(r'\d'))) return t;
    final dot = t.indexOf('.');
    if (dot < 0) return cardinalOf(t);
    final fraction = t.substring(dot + 1).replaceAll('.', '');
    return '${cardinalOf(t.substring(0, dot))} point ${spellDigits(fraction)}';
  }
}

// ---- Patterns ----

const _word = r'\p{L}\p{N}_';

/// Python's `\b` is Unicode-aware, Dart's is ASCII-only: "é9" would split.
RegExp _re(String pattern, {bool ignoreCase = false}) => RegExp(
      pattern.replaceAll(
        r'\b',
        '(?:(?<=[$_word])(?![$_word])|(?<![$_word])(?=[$_word]))',
      ),
      unicode: true,
      caseSensitive: !ignoreCase,
    );

String _anyOf(Iterable<String> words) =>
    (words.toList()..sort((a, b) => b.length - a.length)).join('|');

final _url = _re(r'https?:\/\/\S+|www\.\S+');
final _email = _re('\\b[$_word.+\\-]+@[$_word\\-]+\\.[$_word.]+\\b');
final _eg = _re(r'\be\.\s?g\.', ignoreCase: true);
final _ie = _re(r'\bi\.\s?e\.', ignoreCase: true);
final _etc = _re(r'\betc\.', ignoreCase: true);
final _vs = _re(r'\bvs\.?\b', ignoreCase: true);
final _isoDate = _re(r'\b(\d{4})-(\d{1,2})-(\d{1,2})\b');
final _slashDate = _re(r'\b(\d{1,2})\/(\d{1,2})\/(\d{2,4})\b');
final _monthDate = _re(
  '\\b(${_months.join('|')})\\s+(\\d{1,2}),?\\s+(\\d{4})\\b',
  ignoreCase: true,
);
final _time =
    _re(r'\b(\d{1,2}):(\d{2})(?:\s*([ap]\.?m\.?))?', ignoreCase: true);
final _bareHour =
    _re(r'\b(\d{1,2})\s*([ap])\.?m\.?(?![a-z])', ignoreCase: true);
final _phone = _re(
  r'\b(?:\+?1[\-.\s]?)?(?:\(\d{3}\)|\d{3})[\-.\s]\d{3}[\-.\s]?\d{0,4}\b',
);
final _money = _re(r'\$\s?(\d[\d,]*(?:\.\d+)?)(?:\s?([KkMmBbTt])\b)?');
final _version = _re(r'\b(\d+)\.(\d+)\.(\d+)\b');
final _fraction = _re(r'\b(\d{1,3})\/(\d{1,3})\b');
final _magnitude = _re(r'\b(\d[\d,]*(?:\.\d+)?)\s*([KMBT])\b');
final _unit = _re(
  '\\b(\\d[\\d,]*(?:\\.\\d+)?)\\s?(${_anyOf(_unitNames.keys)})\\b',
  ignoreCase: true,
);
final _degrees = _re(r'([\-−]?[\d.]+)\s?°\s?([CF])\b');
final _saint = _re(r'\bSt\.\s+(?=[A-Z])');
final _streetAtEnd = _re(r'''\bSt\.(?=\s*$|\s*["'\)])''');
final _street = _re(r'\bSt\.(?!\s+[A-Z])');
final _avenue = _re(r'\bAve\.');
final _road = _re(r'\bRd\.');
final _boulevard = _re(r'\bBlvd\.');
final _numero = _re(r'\bNo\.\s*(?=\d)');
final _numeros = _re(r'\bNos\.\s*(?=\d)');
final _calendar = _re('\\b(${_anyOf(_calendarNames.keys)})\\.');
final _abbreviation =
    _re('\\b(${_anyOf(_abbreviationNames.keys)})\\.', ignoreCase: true);
final _roman = _re(
  r'\b(chapter|section|part|volume|book|act|phase|appendix|world war|type|'
  r'class|figure|table|step|stage)\s+([IVX]{1,4})\b',
  ignoreCase: true,
);
final _ordinalDigits = _re(r'\b(\d+)(?:st|nd|rd|th)\b', ignoreCase: true);
final _range = _re(r'\b(\d+)\s?[\-–—]\s?(\d+)\b');
final _symbol = RegExp('[${_symbols.keys.join()}]');
final _negative = _re('(?<![$_word.])[\\-−](\\d)');
final _number = _re(r'\b\d[\d,]*(?:\.\d+)?\b');
final _unspeakable = RegExp(r'[_*`^|\\/\[\]{}<>]');
final _spaceBeforePunctuation = RegExp(r'\s+([.,!?;])');
final _gluedPunctuation = RegExp(r'''([.,!?;])(?=[^\s"',.!?;])''');
final _spaces = RegExp(r'\s{2,}');
final _upperStart = RegExp(r'^\p{Lu}', unicode: true);

// ---- Tables ----

const _months = [
  'January', 'February', 'March', 'April', 'May', 'June', 'July', //
  'August', 'September', 'October', 'November', 'December',
];
const _magnitudes = {
  'k': 'thousand', 'm': 'million', 'b': 'billion', 't': 'trillion', //
};
const _fractions = {
  '1/2': 'a half', '1/3': 'a third', '2/3': 'two thirds', //
  '1/4': 'a quarter', '3/4': 'three quarters', '1/8': 'an eighth',
};
const _unitNames = {
  'km': 'kilometres', 'mi': 'miles', 'cm': 'centimetres', //
  'mm': 'millimetres', 'kg': 'kilograms', 'lb': 'pounds', 'lbs': 'pounds',
  'oz': 'ounces', 'ml': 'millilitres', 'l': 'litres', 'ft': 'feet',
  'in': 'inches', 'hr': 'hours', 'hrs': 'hours', 'min': 'minutes',
  'mins': 'minutes', 'sec': 'seconds', 'secs': 'seconds',
  'ms': 'milliseconds', 'gb': 'gigabytes', 'mb': 'megabytes',
  'kb': 'kilobytes', 'tb': 'terabytes', 'hz': 'hertz', 'khz': 'kilohertz',
  'mhz': 'megahertz', 'ghz': 'gigahertz', 'kw': 'kilowatts',
  'mph': 'miles per hour', 'kph': 'kilometres per hour',
};
const _calendarNames = {
  'Mon': 'Monday', 'Tue': 'Tuesday', 'Tues': 'Tuesday', 'Wed': 'Wednesday', //
  'Weds': 'Wednesday', 'Thu': 'Thursday', 'Thur': 'Thursday',
  'Thurs': 'Thursday', 'Fri': 'Friday', 'Sat': 'Saturday', 'Sun': 'Sunday',
  'Jan': 'January', 'Feb': 'February', 'Mar': 'March', 'Apr': 'April',
  'Jun': 'June', 'Jul': 'July', 'Aug': 'August', 'Sep': 'September',
  'Sept': 'September', 'Oct': 'October', 'Nov': 'November',
  'Dec': 'December',
};
const _abbreviationNames = {
  'mr': 'Mister', 'mrs': 'Missus', 'ms': 'Miss', 'dr': 'Doctor', //
  'prof': 'Professor', 'rev': 'Reverend', 'hon': 'Honourable',
  'ext': 'extension', 'approx': 'approximately', 'vs': 'versus',
  'est': 'estimated', 'dept': 'department', 'univ': 'university',
  'fig': 'figure', 'eq': 'equation', 'ref': 'reference', 'vol': 'volume',
  'incl': 'including', 'excl': 'excluding', 'min': 'minimum',
  'max': 'maximum', 'avg': 'average', 'mt': 'mount', 'ft': 'fort',
  'appt': 'appointment', 'pp': 'pages', 'jr': 'Junior', 'sr': 'Senior',
  'inc': 'Incorporated', 'ltd': 'Limited', 'corp': 'Corporation',
  'mins': 'minutes', 'hrs': 'hours', 'wks': 'weeks', 'yrs': 'years',
};
const _symbols = {
  '%': ' percent ', '&': ' and ', '@': ' at ', '+': ' plus ', //
  '=': ' equals ', '×': ' times ', '÷': ' divided by ', '<': ' less than ',
  '>': ' greater than ', '~': ' about ', '°': ' degrees ', '€': ' euros ',
  '£': ' pounds ', '¥': ' yen ', '©': ' copyright ', '™': ' trademark ',
  '§': ' section ',
};
const _romans = {
  'i': 1, 'ii': 2, 'iii': 3, 'iv': 4, 'v': 5, 'vi': 6, 'vii': 7, //
  'viii': 8, 'ix': 9, 'x': 10, 'xi': 11, 'xii': 12,
};
