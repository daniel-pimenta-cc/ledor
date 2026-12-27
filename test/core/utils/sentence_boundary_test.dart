import 'package:flutter_test/flutter_test.dart';
import 'package:ledor/core/utils/sentence_boundary.dart';

void main() {
  test('sentenceEndsBetween finds the ends', () {
    for (final (word, next) in [
      ('over.', 'Then'),
      ('over."', 'He'),
      ('really?!”', '“No.'),
      ('wait…', 'Then'),
      ('1945.', 'The'),
      // With the marker of a note.
      ('century.14', 'Wealth'),
      ('described’.8', 'As'),
      ('1945.[3][4]', 'Peace'),
    ]) {
      expect(sentenceEndsBetween(word, next), isTrue, reason: '$word $next');
    }
  });

  test('sentenceEndsBetween is not fooled by other periods', () {
    for (final (word, next) in [
      ('Dr.', 'Hale'),
      ('J.', 'Moss'),
      ('U.S.', 'Army'),
      ('(c.', '428–348'),
      ('no.', '39'),
      ('al.', '2004'),
      ('3.14', 'Then'),
      ('over!”', 'he'),
      ('and', 'Then'),
    ]) {
      expect(sentenceEndsBetween(word, next), isFalse, reason: '$word $next');
    }
  });
}
