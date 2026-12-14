// A block an incremental parse reuses and shifts gives its extended
// autolinks and their labels, cut from the text around them, the spans a
// fresh parse of the edited source gives them; SourceSpan.zero, the span of
// a node built with none, stays unchanged when its block is shifted.
import 'package:markdown_engine/markdown_engine.dart';
import 'package:test/test.dart';

const MarkdownEngine engine = MarkdownEngine();
const IncrementalMarkdownParser incremental = IncrementalMarkdownParser(
  engine: engine,
);

/// The spans of every extended autolink in [nodes] and of its label, in
/// document order, each checked to cover the label's text in [source].
List<SourceSpan> autolinkSpans(List<MarkdownInlineNode> nodes, String source) {
  final List<SourceSpan> out = <SourceSpan>[];
  for (final MarkdownInlineNode n in nodes) {
    if (n is LinkNode && n.isAutolink) {
      final TextNode label = n.children.single as TextNode;
      expect(
        source.substring(label.span.startOffset, label.span.endOffset),
        label.text,
      );
      expect(n.span, label.span);
      out
        ..add(n.span)
        ..add(label.span);
    }
    if (n is EmphasisNode) out.addAll(autolinkSpans(n.children, source));
    if (n is StrongNode) out.addAll(autolinkSpans(n.children, source));
  }
  return out;
}

List<MarkdownInlineNode> inlinesOf(MarkdownBlockNode b) => switch (b) {
  HeadingNode() => b.children,
  ParagraphNode() => b.children,
  ListNode() => inlinesOf(b.items.first.children.first),
  BlockQuoteNode() => inlinesOf(b.children.first),
  TableNode() => b.rows.first.first.children,
  DefinitionListNode() => b.groups.first.term,
  _ => const <MarkdownInlineNode>[],
};

/// Checks that the block at [blockIndex], reused and shifted by the edit from
/// [before] to [after], gives its autolinks and their labels the spans a
/// fresh parse gives them.
void expectShiftedLikeFresh(String before, String after, int blockIndex) {
  final MarkdownDocument prev = engine.parse(before);
  final IncrementalParseResult result = incremental.parseIncremental(
    after,
    previousDocument: prev,
  );
  // The block must be reused, not reparsed, or the shift is never exercised.
  expect(result.reusedBlockCount, greaterThan(0));
  final MarkdownDocument inc = result.document;
  expect(
    identical(
      inc.blocks[blockIndex].contentIdentity,
      prev.blocks[blockIndex].contentIdentity,
    ),
    isTrue,
    reason: 'block $blockIndex is the previous block, shifted',
  );
  final MarkdownDocument fresh = engine.parse(after);
  final List<SourceSpan> incSpans = autolinkSpans(
    inlinesOf(inc.blocks[blockIndex]),
    after,
  );
  final List<SourceSpan> freshSpans = autolinkSpans(
    inlinesOf(fresh.blocks[blockIndex]),
    after,
  );
  expect(freshSpans, isNotEmpty);
  expect(incSpans, freshSpans);
}

void main() {
  test('left shift: www autolink child in a heading', () {
    expectShiftedLikeFresh(
      'Lead xxxxx\n\n# www.w.org y\n',
      'Lead\n\n# www.w.org y\n',
      1,
    );
  });
  test('right shift: scheme and email autolink children in a paragraph', () {
    expectShiftedLikeFresh(
      'Lead\n\nsee https://a.org/x and a@b.org\n',
      'Lead xxxxx yyyyy\n\nsee https://a.org/x and a@b.org\n',
      1,
    );
  });
  test(
    'line shift: autolink children in a reused list item, table cell and definition term',
    () {
      // The middle paragraph keeps the edit from dirtying the shifted block,
      // so the block is reused and shifted, not reparsed.
      for (final String tail in <String>[
        '- item www.a.org\n',
        '| a |\n|---|\n| www.a.org |\n',
        'Term www.a.org\n: d\n',
      ]) {
        final MarkdownDocument prev = engine.parse('Lead\n\nmid\n\n$tail');
        final MarkdownDocument inc = incremental
            .parseIncremental(
              'Lead\nmore\n\nmid\n\n$tail',
              previousDocument: prev,
            )
            .document;
        expect(
          identical(
            inc.blocks[2].contentIdentity,
            prev.blocks[2].contentIdentity,
          ),
          isTrue,
        );
        expectShiftedLikeFresh(
          'Lead\n\nmid\n\n$tail',
          'Lead\nmore\n\nmid\n\n$tail',
          2,
        );
      }
    },
  );
  group('SourceSpan.shift', () {
    test('SourceSpan.zero is returned unchanged', () {
      expect(identical(SourceSpan.zero.shift(5, 2), SourceSpan.zero), isTrue);
      expect(identical(SourceSpan.zero.shift(-5, -2), SourceSpan.zero), isTrue);
    });
    test('a span built at run time with all four fields 0 is unchanged', () {
      final int z = int.parse('0');
      final SourceSpan built = SourceSpan(
        startOffset: z,
        endOffset: z,
        startLine: z,
        endLine: z,
      );
      expect(identical(built, SourceSpan.zero), isFalse);
      expect(built.shift(-3, 1), SourceSpan.zero);
    });
    test('an empty span at offset 0 on line 1 shifts', () {
      const SourceSpan s = SourceSpan(
        startOffset: 0,
        endOffset: 0,
        startLine: 1,
        endLine: 1,
      );
      expect(
        s.shift(5, 1),
        const SourceSpan(
          startOffset: 5,
          endOffset: 5,
          startLine: 2,
          endLine: 2,
        ),
      );
    });
    test('a line-0 span with offsets shifts its offsets and keeps line 0', () {
      const SourceSpan s = SourceSpan(
        startOffset: 3,
        endOffset: 4,
        startLine: 0,
        endLine: 0,
      );
      expect(
        s.shift(2, 1),
        const SourceSpan(
          startOffset: 5,
          endOffset: 6,
          startLine: 0,
          endLine: 0,
        ),
      );
    });
    test('a line-0 span from offset 0 with a length shifts', () {
      const SourceSpan s = SourceSpan(
        startOffset: 0,
        endOffset: 5,
        startLine: 0,
        endLine: 0,
      );
      expect(
        s.shift(2, 1),
        const SourceSpan(
          startOffset: 2,
          endOffset: 7,
          startLine: 0,
          endLine: 0,
        ),
      );
    });
    test('an empty span at offset 0 from line 0 to line 1 shifts', () {
      const SourceSpan s = SourceSpan(
        startOffset: 0,
        endOffset: 0,
        startLine: 0,
        endLine: 1,
      );
      expect(
        s.shift(2, 1),
        const SourceSpan(
          startOffset: 2,
          endOffset: 2,
          startLine: 0,
          endLine: 2,
        ),
      );
    });
  });
}
