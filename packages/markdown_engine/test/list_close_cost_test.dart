// Counted cost of closing a list: a list closes and opens again at each of
// its items, so what one close looks at must not grow with the list.
import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/block_parser.dart'
    show debugCountListItemChecks;
import 'package:test/test.dart';

const MarkdownEngine _engine = MarkdownEngine();

ListNode _listOf(MarkdownDocument document) =>
    document.blocks.single as ListNode;

void main() {
  const int items = 2000;
  final Map<String, String> tight = <String, String>{
    'bullets': '- a\n' * items,
    'numbers': '1. a\n' * items,
    'tasks': '- [ ] a\n' * items,
    'empty items': '-\n' * items,
    'items of two lines': '- a\n  b\n' * items,
    'items that hold a list': '- a\n  - b\n' * items,
    'a list inside one item':
        '- top\n${List<String>.filled(items, '  - a\n').join()}',
  };
  for (final MapEntry<String, String>(key: name, value: source)
      in tight.entries) {
    test('a tight list of $name looks at each item a few times', () {
      final (MarkdownDocument document, int checks) = debugCountListItemChecks(
        () => _engine.parse(source),
      );
      expect(_listOf(document).tight, isTrue);
      expect(checks, greaterThanOrEqualTo(items));
      expect(checks, lessThanOrEqualTo(8 * items));
    });
  }

  // Each of these is loose by its last two items alone, which the closes
  // before them could not have seen.
  final Map<String, String> loose = <String, String>{
    'a blank line before the last item': '\n- z\n',
    'an item with a blank line between its blocks': '- y\n\n  z\n',
    'an item with a blank line between its blocks, then another':
        '- y\n\n  z\n- z\n',
    'an empty item, a blank line and another': '-\n\n- z\n',
    'an item whose inner list ends in a blank line, then another':
        '- y\n  - x\n\n- z\n',
  };
  for (final MapEntry<String, String>(key: name, value: tail)
      in loose.entries) {
    test('a long tight run is loose after $name', () {
      expect(_listOf(_engine.parse('- a\n' * 50)).tight, isTrue);
      expect(_listOf(_engine.parse('${'- a\n' * 50}$tail')).tight, isFalse);
    });
  }
}
