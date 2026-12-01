// A block shifted left by an incremental parse keeps a valid span on every
// inline node, including a GFM autolink's child, whose span is
// `SourceSpan.zero`.
import 'package:markdown_engine/markdown_engine.dart';
import 'package:test/test.dart';

void main() {
  test(
    'a heading with a GFM autolink reads its inline children after an edit shifts it left',
    () {
      const MarkdownEngine engine = MarkdownEngine();
      const IncrementalMarkdownParser incremental = IncrementalMarkdownParser(
        engine: engine,
      );
      final MarkdownDocument before = engine.parse(
        'Lead xxxxx\n\n# www.w.org y\n',
      );
      final MarkdownDocument after = incremental
          .parseIncremental('Lead\n\n# www.w.org y\n', previousDocument: before)
          .document;
      final HeadingNode heading = after.blocks[1] as HeadingNode;
      final LinkNode link = heading.children.first as LinkNode;
      final SourceSpan fresh =
          ((engine.parse('Lead\n\n# www.w.org y\n').blocks[1] as HeadingNode)
                      .children
                      .first
                  as LinkNode)
              .children
              .first
              .span;
      expect(link.children.first.span, fresh);
      expect(after.renderedTextOf(heading).text, 'www.w.org y');
    },
    skip:
        'SourceSpan.shift moves the offsets of SourceSpan.zero, the span a '
        'GFM extended autolink gives its child, below 0 when its block '
        'shifts left; the span-shift fix makes this pass',
  );
}
