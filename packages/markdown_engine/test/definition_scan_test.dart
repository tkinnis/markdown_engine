import 'package:markdown_engine/src/ast_walkers.dart';
import 'package:test/test.dart';

void main() {
  group('mightContainDefinitionInRange', () {
    test('finds an opening bracket followed by "]:" inside the range', () {
      const String text = 'Intro.\n\n[ref]: https://example.com\n';
      expect(mightContainDefinitionInRange(text, 0, text.length), isTrue);
      expect(mightContainDefinitionInRange(text, 8, 14), isTrue);
    });

    // Mutation: search for "[" or "]:" from `start` to the end of `text`
    // instead of stopping at `end`; the definition after the range then
    // reports a match.
    test('ignores a definition that starts or closes after the range', () {
      const String text = 'Plain paragraph.\n\n[ref]: https://example.com\n';
      final int defStart = text.indexOf('[ref]');
      expect(mightContainDefinitionInRange(text, 0, defStart), isFalse);
      expect(
        mightContainDefinitionInRange(text, 0, text.indexOf(']:') + 1),
        isFalse,
      );
      expect(
        mightContainDefinitionInRange(text, 0, text.indexOf(']:') + 2),
        isTrue,
      );
    });

    test('ignores a "]:" that comes before every opening bracket', () {
      const String text = 'a]: b [c';
      expect(mightContainDefinitionInRange(text, 0, text.length), isFalse);
    });

    test('ignores an opening bracket before the range start', () {
      const String text = '[ref]: x';
      expect(mightContainDefinitionInRange(text, 1, text.length), isFalse);
    });
  });
}
