// Footnote numbers and occurrences come from the citation positions: a key's
// number is the rank of its first position among every cited key's first
// position, and a citation's occurrence counts the key's positions before it.
// A full parse registers its main-body citations at their source offsets,
// with a details block's summary placed before its children as they resolve,
// and its footnote bodies' citations after every main-body position, in the
// order the footnote step walks the bodies.
import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/footnote_citation_order.dart';
import 'package:test/test.dart';

const MarkdownEngine _engine = MarkdownEngine();

/// Every citation of [doc] in document order (main body, then the bodies in
/// section order, then the uncited bodies) as `label#number.occurrence`.
List<String> _citations(MarkdownDocument doc) {
  final List<String> out = <String>[];
  void visit(Object? node) {
    if (node is FootnoteRefNode) {
      out.add('${node.label}#${node.index}.${node.occurrenceIndex}');
    } else if (node is MarkdownBlockNode || node is MarkdownInlineNode) {
      for (final Object child in _childrenOf(node!)) {
        visit(child);
      }
    }
  }

  for (final MarkdownBlockNode b in doc.blocks) {
    if (b is! FootnoteSectionNode) {
      visit(b);
    }
  }
  for (final FootnoteDefinitionNode d in doc.footnotes) {
    visit(d);
  }
  return out;
}

Iterable<Object> _childrenOf(Object node) sync* {
  if (node is FootnoteDefinitionNode) {
    yield* node.children;
  } else if (node is ParagraphNode) {
    yield* node.children;
  } else if (node is HeadingNode) {
    yield* node.children;
  } else if (node is BlockQuoteNode) {
    yield* node.children;
  } else if (node is ListNode) {
    for (final ListItemNode item in node.items) {
      yield* item.children;
    }
  } else if (node is EmphasisNode) {
    yield* node.children;
  } else if (node is StrongNode) {
    yield* node.children;
  } else if (node is LinkNode) {
    yield* node.children;
  } else if (node is DetailsBlockNode) {
    yield* node.summaryInlines;
    yield* node.children;
  }
}

/// The section's definitions as `label#number/referenceCount`, then the
/// uncited ones as `label#0/0`.
List<String> _footnotes(MarkdownDocument doc) => <String>[
  for (final FootnoteDefinitionNode d in doc.footnotes)
    '${d.label}#${d.index}/${d.referenceCount}',
];

void main() {
  group('FootnoteCitationOrder', () {
    test('ascending registration numbers keys in order of first citation', () {
      final FootnoteCitationOrder order = FootnoteCitationOrder();
      expect(order.register('b', 3), (number: 1, occurrence: 1));
      expect(order.register('a', 9), (number: 2, occurrence: 1));
      expect(order.register('b', 12), (number: 1, occurrence: 2));
      expect(order.register('c', 20), (number: 3, occurrence: 1));
      expect(order.citedCount, 3);
      expect(
        <String>[for (int i = 0; i < order.citedCount; i++) order.keyAt(i)],
        <String>['b', 'a', 'c'],
      );
      expect(order.numberOf('a'), 2);
      expect(order.referenceCount('b'), 2);
      expect(order.isCited('c'), isTrue);
      expect(order.isCited('d'), isFalse);
      expect(order.numberOf('d'), 0);
      expect(order.referenceCount('d'), 0);
    });

    test('a key first cited before every other key takes number 1', () {
      final FootnoteCitationOrder order = FootnoteCitationOrder();
      order.register('b', 30);
      order.register('a', 40);
      expect(order.register('c', 10), (number: 1, occurrence: 1));
      expect(order.numberOf('b'), 2);
      expect(order.numberOf('a'), 3);
      expect(
        <String>[for (int i = 0; i < order.citedCount; i++) order.keyAt(i)],
        <String>['c', 'b', 'a'],
      );
    });

    test('a citation counts the key\'s positions before it', () {
      final FootnoteCitationOrder order = FootnoteCitationOrder();
      order.register('a', 50);
      order.register('a', 70);
      expect(order.register('a', 60), (number: 1, occurrence: 2));
      expect(order.register('a', 5), (number: 1, occurrence: 1));
      expect(order.referenceCount('a'), 4);
    });

    test('a registered citation reads its occurrence back', () {
      final FootnoteCitationOrder order = FootnoteCitationOrder();
      order.register('a', 50);
      order.register('a', 70);
      expect(order.occurrenceOf('a', 70), 2);
      order.register('a', 60);
      expect(order.occurrenceOf('a', 70), 3);
      expect(order.occurrenceOf('a', 50), 1);
      expect(order.occurrenceOf('a', 55), 0);
      expect(order.occurrenceOf('b', 50), 0);
    });

    test('an earlier citation of a cited key moves its number', () {
      final FootnoteCitationOrder order = FootnoteCitationOrder();
      order.register('a', 10);
      order.register('b', 20);
      expect(order.register('b', 5), (number: 1, occurrence: 1));
      expect(order.numberOf('a'), 2);
      expect(order.keyAt(0), 'b');
    });

    test('a citation at a position already held counts after it', () {
      final FootnoteCitationOrder order = FootnoteCitationOrder();
      order.register('a', 10);
      expect(order.register('a', 10), (number: 1, occurrence: 2));
    });

    test('removing a citation restores the order without it', () {
      final FootnoteCitationOrder order = FootnoteCitationOrder();
      order.register('a', 10);
      order.register('b', 20);
      order.register('a', 30);
      order.remove('a', 10);
      expect(order.numberOf('b'), 1);
      expect(order.numberOf('a'), 2);
      expect(order.referenceCount('a'), 1);
      order.remove('b', 20);
      expect(order.isCited('b'), isFalse);
      expect(order.numberOf('a'), 1);
      expect(order.citedCount, 1);
      order.remove('a', 30);
      expect(order.citedCount, 0);
      expect(order.isCited('a'), isFalse);
    });

    test('removing a later citation of a key keeps its first', () {
      final FootnoteCitationOrder order = FootnoteCitationOrder();
      order.register('a', 10);
      order.register('b', 15);
      order.register('a', 20);
      order.register('a', 30);
      order.remove('a', 20);
      expect(order.referenceCount('a'), 2);
      expect(order.numberOf('a'), 1);
      expect(order.numberOf('b'), 2);
      expect(order.register('a', 25), (number: 1, occurrence: 2));
    });

    test('removing a position or a key not held changes nothing', () {
      final FootnoteCitationOrder order = FootnoteCitationOrder();
      order.register('a', 10);
      order.register('a', 30);
      order.register('b', 20);
      order.remove('a', 20);
      order.remove('a', 40);
      order.remove('a', 5);
      order.remove('c', 10);
      expect(order.referenceCount('a'), 2);
      expect(order.referenceCount('b'), 1);
      expect(order.citedCount, 2);
      expect(order.numberOf('a'), 1);
      expect(order.numberOf('b'), 2);
      expect(order.isCited('c'), isFalse);
    });

    test('a body position follows every source offset', () {
      expect(FootnoteCitationOrder.bodyPosition(0), greaterThan(1 << 40));
      expect(
        FootnoteCitationOrder.bodyPosition(1),
        greaterThan(FootnoteCitationOrder.bodyPosition(0)),
      );
    });

    test('clear forgets every citation', () {
      final FootnoteCitationOrder order = FootnoteCitationOrder();
      order.register('a', 1);
      order.clear();
      expect(order.citedCount, 0);
      expect(order.register('b', 2), (number: 1, occurrence: 1));
    });
  });

  group('a full parse', () {
    const MarkdownOptions extended = MarkdownOptions.extended();

    test('numbers a key first cited in a body after the main body\'s keys', () {
      final MarkdownDocument doc = _engine.parse(
        'x[^b] y[^a]\n\n[^a]: A cites [^c]\n\n[^b]: B\n\n[^c]: C\n',
        options: extended,
      );
      expect(_citations(doc), <String>['b#1.1', 'a#2.1', 'c#3.1']);
      expect(_footnotes(doc), <String>['b#1/1', 'a#2/1', 'c#3/1']);
    });

    test(
      'places body citations after the main body whatever their offsets',
      () {
        // The definitions come first, so the body citations of `a` lie before
        // every main-body citation in the source.
        final MarkdownDocument doc = _engine.parse(
          '[^a]: A cites [^c] and [^b]\n\n[^b]: B\n\n[^c]: C\n\nx[^b] y[^a]\n',
          options: extended,
        );
        expect(_citations(doc), <String>['b#1.1', 'a#2.1', 'c#3.1', 'b#1.2']);
        expect(_footnotes(doc), <String>['b#1/2', 'a#2/1', 'c#3/1']);
      },
    );

    test('orders the section by number with definitions in reverse', () {
      final MarkdownDocument doc = _engine.parse(
        'x[^a] y[^b] z[^c] w[^a]\n\n[^c]: C\n\n[^b]: B\n\n[^a]: A\n',
        options: extended,
      );
      expect(_citations(doc), <String>['a#1.1', 'b#2.1', 'c#3.1', 'a#1.2']);
      expect(_footnotes(doc), <String>['a#1/2', 'b#2/1', 'c#3/1']);
    });

    test(
      'lists an uncited body after the section, its citations counted on',
      () {
        final MarkdownDocument doc = _engine.parse(
          'x[^a]\n\n[^a]: A\n\n[^u]: U cites [^a]\n',
          options: extended,
        );
        expect(_footnotes(doc), <String>['a#1/1', 'u#0/0']);
        expect(_citations(doc), <String>['a#1.1', 'a#1.2']);
      },
    );

    test(
      'with no main-body citation lists every body, one cited by another',
      () {
        final MarkdownDocument doc = _engine.parse(
          'x\n\n[^u]: U cites [^k]\n\n[^k]: K\n',
          options: extended,
        );
        expect(_footnotes(doc), <String>['u#0/0', 'k#0/0']);
      },
    );

    for (final (String name, MarkdownOptions options)
        in <(String, MarkdownOptions)>[
          ('default', const MarkdownOptions()),
          ('extended', extended),
        ]) {
      group('under $name options, a details block whose summary follows '
          'its body', () {
        test('numbers the summary\'s citations first, as it resolves', () {
          final MarkdownDocument doc = _engine.parse(
            '<details>\n\nbody [^a]\n\n<summary>S [^b]</summary>\n\n'
            'more [^a]\n\n</details>\n\n[^a]: A\n\n[^b]: B\n',
            options: options,
          );
          expect(_citations(doc), <String>['b#1.1', 'a#2.1', 'a#2.2']);
          expect(_footnotes(doc), <String>['b#1/1', 'a#2/2']);
        });

        test('counts the summary\'s citation of a key before the body\'s', () {
          final MarkdownDocument doc = _engine.parse(
            '<details>\n\nbody [^a]\n\n<summary>S [^a]</summary>\n\n'
            '</details>\n\n[^a]: A\n',
            options: options,
          );
          expect(_citations(doc), <String>['a#1.1', 'a#1.2']);
          expect(_footnotes(doc), <String>['a#1/2']);
          final String html = doc.toHtml();
          expect('id="fnref-a"'.allMatches(html).length, 1);
          expect('id="fnref-a-2"'.allMatches(html).length, 1);
        });

        test('numbers the summary first when it is longer than the text '
            'before the body\'s first citation', () {
          final MarkdownDocument doc = _engine.parse(
            '<details>\n\n[^a] x\n\n<summary>A summary longer than the '
            'opening tag [^b]</summary>\n\n</details>\n\n[^a]: A\n\n'
            '[^b]: B\n',
            options: options,
          );
          expect(_citations(doc), <String>['b#1.1', 'a#2.1']);
          expect(_footnotes(doc), <String>['b#1/1', 'a#2/1']);
        });
      });
    }
  });
}
