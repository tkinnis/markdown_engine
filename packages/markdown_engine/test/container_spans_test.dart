import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/inline_parser.dart'
    show
        ReusableParagraphInlineResolver,
        countGithubInlineRuleSteps,
        countInlineSpanAllocations,
        countMappedSpans;
import 'package:markdown_engine/src/text_source_map.dart'
    show TextSourceMap, TextSourceMapBuilder, countMappedSpanSteps;
import 'package:test/test.dart';

/// The children of [node], or an empty list for a leaf.
List<MarkdownInlineNode> _inlineChildren(MarkdownInlineNode node) =>
    switch (node) {
      StrongNode(:final List<MarkdownInlineNode> children) ||
      EmphasisNode(:final List<MarkdownInlineNode> children) ||
      StrikethroughNode(:final List<MarkdownInlineNode> children) ||
      HighlightNode(:final List<MarkdownInlineNode> children) ||
      SubscriptNode(:final List<MarkdownInlineNode> children) ||
      SuperscriptNode(:final List<MarkdownInlineNode> children) ||
      LinkNode(:final List<MarkdownInlineNode> children) ||
      ImageNode(:final List<MarkdownInlineNode> children) ||
      KbdInlineNode(:final List<MarkdownInlineNode> children) ||
      AbbrInlineNode(:final List<MarkdownInlineNode> children) ||
      AnchorInlineNode(:final List<MarkdownInlineNode> children) => children,
      _ => const <MarkdownInlineNode>[],
    };

/// Describes [nodes] in pre-order, one entry per node: a `.` per nesting
/// level, the node's type, a colon and the slice of [source] its span covers.
List<String> _sourceSlices(List<MarkdownInlineNode> nodes, String source) {
  final List<String> out = <String>[];
  void walk(List<MarkdownInlineNode> level, int depth) {
    for (final MarkdownInlineNode node in level) {
      final SourceSpan span = node.span;
      out.add(
        '${'.' * depth}${node.runtimeType}:'
        '${source.substring(span.startOffset, span.endOffset)}',
      );
      walk(_inlineChildren(node), depth + 1);
    }
  }

  walk(nodes, 0);
  return out;
}

/// Every span in [nodes] and their descendants carries [startLine] and
/// [endLine].
void _expectLines(List<MarkdownInlineNode> nodes, int startLine, int endLine) {
  for (final MarkdownInlineNode node in nodes) {
    expect(node.span.startLine, startLine, reason: '$node');
    expect(node.span.endLine, endLine, reason: '$node');
    _expectLines(_inlineChildren(node), startLine, endLine);
  }
}

Set<SourceSpan> _collectDistinctInlineSpans(MarkdownDocument doc) {
  final Set<SourceSpan> spans = Set<SourceSpan>.identity();

  void walkInlines(List<MarkdownInlineNode> nodes) {
    for (final MarkdownInlineNode node in nodes) {
      spans.add(node.span);
      switch (node) {
        case StrongNode(:final List<MarkdownInlineNode> children):
        case EmphasisNode(:final List<MarkdownInlineNode> children):
        case StrikethroughNode(:final List<MarkdownInlineNode> children):
        case HighlightNode(:final List<MarkdownInlineNode> children):
        case SubscriptNode(:final List<MarkdownInlineNode> children):
        case SuperscriptNode(:final List<MarkdownInlineNode> children):
        case LinkNode(:final List<MarkdownInlineNode> children):
        case ImageNode(:final List<MarkdownInlineNode> children):
        case KbdInlineNode(:final List<MarkdownInlineNode> children):
        case AbbrInlineNode(:final List<MarkdownInlineNode> children):
        case AnchorInlineNode(:final List<MarkdownInlineNode> children):
          walkInlines(children);
        case TextNode():
        case SoftBreakNode():
        case HardBreakNode():
        case CodeSpanNode():
        case MathInlineNode():
        case FootnoteRefNode():
        case PictureInlineNode():
        case InlineBreakNode():
        case RawHtmlInlineNode():
          break;
      }
    }
  }

  void walkBlocks(List<MarkdownBlockNode> blocks) {
    for (final MarkdownBlockNode block in blocks) {
      switch (block) {
        case ParagraphNode(:final List<MarkdownInlineNode> children):
        case HeadingNode(:final List<MarkdownInlineNode> children):
          walkInlines(children);
        case BlockQuoteNode(:final List<MarkdownBlockNode> children):
        case AlertNode(:final List<MarkdownBlockNode> children):
        case ListItemNode(:final List<MarkdownBlockNode> children):
        case FootnoteDefinitionNode(:final List<MarkdownBlockNode> children):
        case AlignedBlockNode(:final List<MarkdownBlockNode> children):
          walkBlocks(children);
        case ListNode(:final List<ListItemNode> items):
          walkBlocks(items);
        case TableNode(
          :final List<TableCellNode> headers,
          :final List<List<TableCellNode>> rows,
        ):
          for (final TableCellNode cell in headers) {
            walkInlines(cell.children);
          }
          for (final List<TableCellNode> row in rows) {
            for (final TableCellNode cell in row) {
              walkInlines(cell.children);
            }
          }
        case DefinitionListNode(:final List<DefinitionGroup> groups):
          for (final DefinitionGroup group in groups) {
            walkInlines(group.term);
            for (final List<MarkdownBlockNode> def in group.definitions) {
              walkBlocks(def);
            }
          }
        case FootnoteSectionNode(
          :final List<FootnoteDefinitionNode> definitions,
        ):
          walkBlocks(definitions);
        case DetailsBlockNode(
          :final List<MarkdownInlineNode> summaryInlines,
          :final List<MarkdownBlockNode> children,
        ):
          walkInlines(summaryInlines);
          walkBlocks(children);
        case FigureBlockNode(
          :final List<MarkdownInlineNode> captionInlines,
          :final List<MarkdownBlockNode> children,
        ):
          walkInlines(captionInlines);
          walkBlocks(children);
        case HtmlBlockNode():
          if (doc.options.resolveHtml) {
            walkBlocks(block.resolvedBlocks);
          }
        case FrontmatterNode():
        case CodeBlockNode():
        case ThematicBreakNode():
        case MathBlockNode():
          break;
      }
    }
  }

  walkBlocks(doc.blocks);
  walkBlocks(doc.footnotes);
  return spans;
}

void main() {
  group('CT20 scanner on text positions', () {
    test('delimiter items allocate no span and scanner allocations stay within '
        'published inline spans', () {
      const MarkdownEngine engine = MarkdownEngine();
      final (MarkdownDocument doc, int allocated) = countInlineSpanAllocations(
        () => engine.parse(
          '**a** _b_ ~~c~~',
          options: const MarkdownOptions.gfm(),
        ),
      );
      final int publishedDistinct = _collectDistinctInlineSpans(doc).length;
      // Traced count for '**a** _b_ ~~c~~' under MarkdownOptions.gfm():
      // 5 plain-text scans ('a', ' ', 'b', ' ', 'c') + 3 emphasis/strike
      // wraps ('**a**', '_b_', '~~c~~') = 8 scanner allocations, matching
      // the 8 distinct published inline SourceSpan instances. The 6
      // delimiter items allocate 0 spans (with delimiter-item span
      // allocation kept, allocated rises by 6 to 14).
      expect(publishedDistinct, 8);
      expect(allocated, lessThanOrEqualTo(publishedDistinct));
      expect(allocated, 8);
    });

    test('coalesced text and leftover delimiters count union spans', () {
      const MarkdownEngine engine = MarkdownEngine();
      final (MarkdownDocument doc, int allocated) = countInlineSpanAllocations(
        () => engine.parse('a * b * c'),
      );
      // Traced count for 'a * b * c' under const MarkdownOptions():
      // - 3 plain-text scans: 'a ' (0..2), ' b ' (3..6), ' c' (7..9) -> 3
      // - 2 delimiter scans: '*' (2..3) and '*' (6..7) -> 0
      // - _collectActiveSliceCoalesced over the 5 active items:
      //   1. 'a ' seeds pending (0..2) -> 0
      //   2. first leftover '*' allocates _span(2, 3) (+1) and merges via
      //      the `pending != null` union branch into 0..3 (+1) -> 2
      //   3. ' b ' merges via the `buf != null` union branch into 0..6 -> 1
      //   4. second leftover '*' allocates _span(6, 7) (+1) and merges via
      //      the `buf != null` union branch into 0..7 (+1) -> 2
      //   5. ' c' merges via the `buf != null` union branch into 0..9 -> 1
      // Total = 3 + 2 + 1 + 2 + 1 = 9 scanner allocations.
      // Mutation: deleting _countInlineSpanAllocation() in `pending != null`
      // drops allocated to 8; deleting it in `buf != null` drops it to 6.
      expect(allocated, 9);
      expect(_collectDistinctInlineSpans(doc), hasLength(1));
      final ParagraphNode para = doc.blocks.single as ParagraphNode;
      final TextNode only = para.children.single as TextNode;
      expect(only.text, 'a * b * c');
      expect(only.span.startOffset, 0);
      expect(only.span.endOffset, 9);
    });
  });

  group('CT20 whitespace cache', () {
    const MarkdownEngine engine = MarkdownEngine();
    const MarkdownOptions tight = MarkdownOptions(
      subscriptRule: MarkdownSubscriptRule.tight,
    );
    const MarkdownOptions tightNoStrike = MarkdownOptions(
      subscriptRule: MarkdownSubscriptRule.tight,
      gfmStrikethrough: false,
    );

    int countSteps(String source, MarkdownOptions options) {
      final (MarkdownDocument _, int steps) = countGithubInlineRuleSteps(
        () => engine.parse(source, options: options),
      );
      return steps;
    }

    String renderHtml(String source, MarkdownOptions options) =>
        engine.parse(source, options: options).toHtml().trim();

    // Mutation: skip the whitespace-free subscript lookup at the top of
    // `_nodeHasDecodedWhitespace`; every enclosing level rescans the text
    // inside the nested emphasis.
    test('nested emphasis and nested links stay linear', () {
      final String nestedEm = '(~a(*a' * 60 + 'x' * 10000 + 'a*)a~)' * 60;
      expect(
        countSteps(nestedEm, tight),
        inInclusiveRange(1, 3 * nestedEm.length),
      );
      expect(
        renderHtml('(~a(*a(~a(*axa*)a~)a*)a~)', tight),
        '<p>(<sub>a(<em>a(<sub>a(<em>axa</em>)a</sub>)a</em>)a</sub>)</p>',
      );

      final String nestedLink = '~[~' + 'x' * 10000 + '~](u)~';
      expect(
        countSteps(nestedLink, tight),
        inInclusiveRange(1, 3 * nestedLink.length),
      );
      expect(
        renderHtml('~[~x~](u)~', tight),
        '<p><sub><a href="u"><sub>x</sub></a></sub></p>',
      );

      final String linkLevels =
          '[~a' * 60 + '*a' * 64 + 'x' * 10000 + 'a*' * 64 + 'a~](u)' * 60;
      expect(
        countSteps(linkLevels, tightNoStrike),
        inInclusiveRange(1, 3 * linkLevels.length),
      );
      expect(
        renderHtml('[~a[~a*a*axa*a*a~](u)a~](u)', tightNoStrike),
        '<p>[<sub>a<a href="u"><sub>a<em>a</em>axa<em>a</em>a</sub></a>'
        'a</sub>](u)</p>',
      );
    });

    // Mutation: omit adding a tight subscript to the whitespace-free set
    // when it forms; the outer check rescans the coalesced text inside it.
    test('coalesced text inside a nested tight subscript scans once', () {
      final String coalesced = r'~[~\*' + 'x' * 10000 + '~](u)~';
      expect(
        countSteps(coalesced, tight),
        inInclusiveRange(1, coalesced.length + 50),
      );
      expect(
        renderHtml(r'~[~\*x~](u)~', tight),
        '<p><sub><a href="u"><sub>*x</sub></a></sub></p>',
      );
    });
  });

  group('CT20 span guard', () {
    const MarkdownEngine engine = MarkdownEngine();

    void expectSpan(
      MarkdownInlineNode node,
      Type type,
      int startOffset,
      int endOffset,
      int startLine,
      int endLine,
    ) {
      expect(node.runtimeType, type);
      expect(node.span.startOffset, startOffset);
      expect(node.span.endOffset, endOffset);
      expect(node.span.startLine, startLine);
      expect(node.span.endLine, endLine);
    }

    List<MarkdownInlineNode> paragraphInlines(
      String source, {
      MarkdownOptions? options,
      int blockIndex = 0,
    }) {
      final MarkdownDocument doc = engine.parse(source, options: options);
      final ParagraphNode para = doc.blocks[blockIndex] as ParagraphNode;
      return para.children;
    }

    test('partly used and nested delimiter runs span their used and '
        'unused delimiters apart', () {
      final List<MarkdownInlineNode> leftExtra = paragraphInlines('foo **a*');
      expect(leftExtra, hasLength(2));
      expectSpan(leftExtra[0], TextNode, 0, 5, 1, 1);
      expectSpan(leftExtra[1], EmphasisNode, 5, 8, 1, 1);
      final List<MarkdownInlineNode> leftKids =
          (leftExtra[1] as EmphasisNode).children;
      expect(leftKids, hasLength(1));
      expectSpan(leftKids[0], TextNode, 6, 7, 1, 1);

      final List<MarkdownInlineNode> rightExtra = paragraphInlines('*a** bar');
      expect(rightExtra, hasLength(2));
      expectSpan(rightExtra[0], EmphasisNode, 0, 3, 1, 1);
      final List<MarkdownInlineNode> rightKids =
          (rightExtra[0] as EmphasisNode).children;
      expect(rightKids, hasLength(1));
      expectSpan(rightKids[0], TextNode, 1, 2, 1, 1);
      expectSpan(rightExtra[1], TextNode, 3, 8, 1, 1);

      final List<MarkdownInlineNode> triple = paragraphInlines('***a* b**');
      expect(triple, hasLength(1));
      expectSpan(triple[0], StrongNode, 0, 9, 1, 1);
      final List<MarkdownInlineNode> strongKids =
          (triple[0] as StrongNode).children;
      expect(strongKids, hasLength(2));
      expectSpan(strongKids[0], EmphasisNode, 2, 5, 1, 1);
      final List<MarkdownInlineNode> innerKids =
          (strongKids[0] as EmphasisNode).children;
      expect(innerKids, hasLength(1));
      expectSpan(innerKids[0], TextNode, 3, 4, 1, 1);
      expectSpan(strongKids[1], TextNode, 5, 7, 1, 1);
    });

    test('trimmed text before a hard break ends at its last kept unit', () {
      final List<MarkdownInlineNode> nodes = paragraphInlines('a  \nb');
      expect(nodes, hasLength(3));
      expectSpan(nodes[0], TextNode, 0, 1, 1, 2);
      expectSpan(nodes[1], HardBreakNode, 3, 4, 1, 2);
      expectSpan(nodes[2], TextNode, 4, 5, 1, 2);
    });

    test('x^2^ y and H~2~O under GitHub presets and tight subscript', () {
      for (final MarkdownOptions preset in <MarkdownOptions>[
        const MarkdownOptions.github(),
        const MarkdownOptions.githubComment(),
      ]) {
        final List<MarkdownInlineNode> caret = paragraphInlines(
          'x^2^ y',
          options: preset,
        );
        expect(caret, hasLength(1));
        expectSpan(caret[0], TextNode, 0, 6, 1, 1);

        final List<MarkdownInlineNode> tilde = paragraphInlines(
          'H~2~O',
          options: preset,
        );
        expect(tilde, hasLength(3));
        expectSpan(tilde[0], TextNode, 0, 1, 1, 1);
        expectSpan(tilde[1], StrikethroughNode, 1, 4, 1, 1);
        final List<MarkdownInlineNode> strikeKids =
            (tilde[1] as StrikethroughNode).children;
        expect(strikeKids, hasLength(1));
        expectSpan(strikeKids[0], TextNode, 2, 3, 1, 1);
        expectSpan(tilde[2], TextNode, 4, 5, 1, 1);
      }

      final List<MarkdownInlineNode> sup = paragraphInlines('x^2^ y');
      expect(sup, hasLength(3));
      expectSpan(sup[0], TextNode, 0, 1, 1, 1);
      expectSpan(sup[1], SuperscriptNode, 1, 4, 1, 1);
      expectSpan(
        (sup[1] as SuperscriptNode).children.single,
        TextNode,
        2,
        3,
        1,
        1,
      );
      expectSpan(sup[2], TextNode, 4, 6, 1, 1);

      const MarkdownOptions tightOpts = MarkdownOptions(
        subscriptRule: MarkdownSubscriptRule.tight,
      );
      final List<MarkdownInlineNode> tight = paragraphInlines(
        'p\n\nH~2~O ~a b~ ~*c*~',
        options: tightOpts,
        blockIndex: 1,
      );
      expect(tight, hasLength(6));
      expectSpan(tight[0], TextNode, 3, 4, 3, 3);
      expectSpan(tight[1], SubscriptNode, 4, 7, 3, 3);
      expectSpan(
        (tight[1] as SubscriptNode).children.single,
        TextNode,
        5,
        6,
        3,
        3,
      );
      expectSpan(tight[2], TextNode, 7, 9, 3, 3);
      expectSpan(tight[3], StrikethroughNode, 9, 14, 3, 3);
      expectSpan(
        (tight[3] as StrikethroughNode).children.single,
        TextNode,
        10,
        13,
        3,
        3,
      );
      expectSpan(tight[4], TextNode, 14, 15, 3, 3);
      expectSpan(tight[5], SubscriptNode, 15, 20, 3, 3);
      final EmphasisNode nestedEm =
          (tight[5] as SubscriptNode).children.single as EmphasisNode;
      expectSpan(nestedEm, EmphasisNode, 16, 19, 3, 3);
      expectSpan(nestedEm.children.single, TextNode, 17, 18, 3, 3);
    });

    test('GitHub dollar, backtick and paren math passes', () {
      final List<MarkdownInlineNode> ghMath = paragraphInlines(
        r'$a$ b $$c$$',
        options: const MarkdownOptions.github(),
      );
      expect(ghMath, hasLength(3));
      expectSpan(ghMath[0], MathInlineNode, 0, 3, 1, 1);
      expectSpan(ghMath[1], TextNode, 3, 6, 1, 1);
      expectSpan(ghMath[2], MathInlineNode, 6, 11, 1, 1);

      final List<MarkdownInlineNode> ghOffset = paragraphInlines(
        'p\n\nx \$`k`\$ \$m\$\$',
        options: const MarkdownOptions.github(),
        blockIndex: 1,
      );
      expect(ghOffset, hasLength(5));
      expectSpan(ghOffset[0], TextNode, 3, 5, 3, 3);
      expectSpan(ghOffset[1], MathInlineNode, 5, 10, 3, 3);
      expectSpan(ghOffset[2], TextNode, 10, 11, 3, 3);
      expectSpan(ghOffset[3], MathInlineNode, 11, 14, 3, 3);
      expectSpan(ghOffset[4], TextNode, 14, 15, 3, 3);

      final List<MarkdownInlineNode> parenEngine = paragraphInlines(r'\(x\)');
      expect(parenEngine, hasLength(1));
      expectSpan(parenEngine[0], MathInlineNode, 0, 5, 1, 1);

      final List<MarkdownInlineNode> parenBoth = paragraphInlines(
        'p\n\n\\(x\\)',
        options: const MarkdownOptions(mathSyntax: MarkdownMathSyntax.both),
        blockIndex: 1,
      );
      expect(parenBoth, hasLength(1));
      expectSpan(parenBoth[0], MathInlineNode, 3, 8, 3, 3);
    });

    test('links and raw inline HTML with emphasis', () {
      final List<MarkdownInlineNode> link = paragraphInlines('[t](u) *e*');
      expect(link, hasLength(3));
      expectSpan(link[0], LinkNode, 0, 6, 1, 1);
      expectSpan((link[0] as LinkNode).children.single, TextNode, 1, 2, 1, 1);
      expectSpan(link[1], TextNode, 6, 7, 1, 1);
      expectSpan(link[2], EmphasisNode, 7, 10, 1, 1);
      expectSpan(
        (link[2] as EmphasisNode).children.single,
        TextNode,
        8,
        9,
        1,
        1,
      );

      final List<MarkdownInlineNode> html = paragraphInlines('<b>x</b> *y*');
      expect(html, hasLength(5));
      expectSpan(html[0], RawHtmlInlineNode, 0, 3, 1, 1);
      expectSpan(html[1], TextNode, 3, 4, 1, 1);
      expectSpan(html[2], RawHtmlInlineNode, 4, 8, 1, 1);
      expectSpan(html[3], TextNode, 8, 9, 1, 1);
      expectSpan(html[4], EmphasisNode, 9, 12, 1, 1);
      expectSpan(
        (html[4] as EmphasisNode).children.single,
        TextNode,
        10,
        11,
        1,
        1,
      );
    });

    // Mutation: the bracket item's text start read as 0.
    test('images with emphasis and non-zero bracket offsets', () {
      final List<MarkdownInlineNode> img = paragraphInlines('![a](u) *e*');
      expect(img, hasLength(3));
      expectSpan(img[0], ImageNode, 0, 7, 1, 1);
      expectSpan((img[0] as ImageNode).children.single, TextNode, 2, 3, 1, 1);
      expectSpan(img[1], TextNode, 7, 8, 1, 1);
      expectSpan(img[2], EmphasisNode, 8, 11, 1, 1);
      expectSpan(
        (img[2] as EmphasisNode).children.single,
        TextNode,
        9,
        10,
        1,
        1,
      );

      final List<MarkdownInlineNode> shifted = paragraphInlines(
        'p\n\nx ![a](u) ![r] *e*\n\n[r]: u',
        blockIndex: 1,
      );
      expect(shifted, hasLength(6));
      expectSpan(shifted[0], TextNode, 3, 5, 3, 3);
      expectSpan(shifted[1], ImageNode, 5, 12, 3, 3);
      expectSpan(
        (shifted[1] as ImageNode).children.single,
        TextNode,
        7,
        8,
        3,
        3,
      );
      expectSpan(shifted[2], TextNode, 12, 13, 3, 3);
      expectSpan(shifted[3], ImageNode, 13, 17, 3, 3);
      expectSpan(
        (shifted[3] as ImageNode).children.single,
        TextNode,
        15,
        16,
        3,
        3,
      );
      expectSpan(shifted[4], TextNode, 17, 18, 3, 3);
      expectSpan(shifted[5], EmphasisNode, 18, 21, 3, 3);
      expectSpan(
        (shifted[5] as EmphasisNode).children.single,
        TextNode,
        19,
        20,
        3,
        3,
      );
    });
  });

  group('CS2 emphasis edges', () {
    const MarkdownEngine engine = MarkdownEngine();
    const List<(String, MarkdownOptions)> presets = <(String, MarkdownOptions)>[
      ('gfm', MarkdownOptions.gfm()),
      ('default', MarkdownOptions()),
    ];

    List<MarkdownInlineNode> inlinesOf(
      String source,
      MarkdownOptions options,
    ) => (engine.parse(source, options: options).blocks.single as ParagraphNode)
        .children;

    for (final (String name, MarkdownOptions options) in presets) {
      test('$name: a match uses delimiters from the inner edge of each run '
          '(mutation: the emphasis spans its runs\' outer edges, so the '
          'leftover and the emphasis overlap)', () {
        const String leftExtra = 'foo **a*';
        final List<MarkdownInlineNode> left = inlinesOf(leftExtra, options);
        expect(_sourceSlices(left, leftExtra), <String>[
          'TextNode:foo *',
          'EmphasisNode:*a*',
          '.TextNode:a',
        ]);
        // The leftover `*` is the run's first byte [4, 5), coalesced with
        // the text before it; the emphasis is the last three bytes.
        expect(left[0].span.endOffset, 5);
        expect(left[1].span.startOffset, 5);
        expect(left[1].span.endOffset, 8);

        const String rightExtra = '*a** bar';
        final List<MarkdownInlineNode> right = inlinesOf(rightExtra, options);
        expect(_sourceSlices(right, rightExtra), <String>[
          'EmphasisNode:*a*',
          '.TextNode:a',
          'TextNode:* bar',
        ]);
        expect(right[0].span.endOffset, right[1].span.startOffset);

        const String triple = '***a* b**';
        final List<MarkdownInlineNode> nested = inlinesOf(triple, options);
        expect(_sourceSlices(nested, triple), <String>[
          'StrongNode:***a* b**',
          '.EmphasisNode:*a*',
          '..TextNode:a',
          '.TextNode: b',
        ]);
        _expectLines(left + right + nested, 1, 1);
      });
    }
  });

  group('CS2 trimmed text', () {
    const MarkdownEngine engine = MarkdownEngine();

    // Mutation: the trimmed text node keeps the untrimmed item's span.
    test('text before a line end ends at its last kept unit (mutation: the '
        'trimmed node keeps the untrimmed span)', () {
      const String soft = 'a \nb';
      final List<MarkdownInlineNode> softNodes =
          (engine.parse(soft).blocks.single as ParagraphNode).children;
      expect(_sourceSlices(softNodes, soft), <String>[
        'TextNode:a',
        'SoftBreakNode:\n',
        'TextNode:b',
      ]);

      const String hard = 'a  \nb';
      final List<MarkdownInlineNode> hardNodes =
          (engine.parse(hard).blocks.single as ParagraphNode).children;
      expect(_sourceSlices(hardNodes, hard), <String>[
        'TextNode:a',
        'HardBreakNode:\n',
        'TextNode:b',
      ]);
      _expectLines(softNodes + hardNodes, 1, 2);
    });
  });

  group('CS2 mapped _span', () {
    final ReusableParagraphInlineResolver resolver =
        ReusableParagraphInlineResolver(const MarkdownOptions.gfm());

    test('every leaf of a scanned text slices its own construct through the '
        'map (mutation: _span adds positions to the block start)', () {
      const String source = '> a *b*\n> c `d`';
      const String text = 'a *b*\nc `d`';
      final TextSourceMap map =
          (TextSourceMapBuilder()
                ..copy(2, 6)
                ..copy(10, 5))
              .build(relativeTo: 0);
      expect(map.segs, isNotNull);
      final List<MarkdownInlineNode> nodes = resolver.parse(
        text,
        const SourceSpan(
          startOffset: 0,
          endOffset: 15,
          startLine: 1,
          endLine: 2,
        ),
        sourceMap: map,
      );
      expect(_sourceSlices(nodes, source), <String>[
        'TextNode:a ',
        'EmphasisNode:*b*',
        '.TextNode:b',
        'SoftBreakNode:\n',
        'TextNode:c ',
        'CodeSpanNode:`d`',
      ]);
      _expectLines(nodes, 1, 2);
    });

    test('the backtick fast paths map every node (mutation: the backtick '
        'fast path keeps blockSpan.startOffset + position)', () {
      const SourceSpan blockSpan = SourceSpan(
        startOffset: 0,
        endOffset: 9,
        startLine: 1,
        endLine: 1,
      );
      TextSourceMap quoted(int length) =>
          (TextSourceMapBuilder()..copy(2, length)).build(
            relativeTo: 0,
            identityBase: 0,
          );

      const String single = '> c `d` e';
      final TextSourceMap singleMap = quoted(7);
      expect(singleMap.segs, isNotNull);
      final List<MarkdownInlineNode> singleNodes = resolver.parse(
        single.substring(2),
        blockSpan,
        sourceMap: singleMap,
      );
      expect(_sourceSlices(singleNodes, single), <String>[
        'TextNode:c ',
        'CodeSpanNode:`d`',
        'TextNode: e',
      ]);

      const String multi = '> c `d` `f` g';
      final List<MarkdownInlineNode> multiNodes = resolver.parse(
        multi.substring(2),
        const SourceSpan(
          startOffset: 0,
          endOffset: 13,
          startLine: 1,
          endLine: 1,
        ),
        sourceMap: quoted(11),
      );
      expect(_sourceSlices(multiNodes, multi), <String>[
        'TextNode:c ',
        'CodeSpanNode:`d`',
        'TextNode: ',
        'CodeSpanNode:`f`',
        'TextNode: g',
      ]);
      _expectLines(singleNodes + multiNodes, 1, 1);
    });

    test('a whole-input code span maps through the map (mutation: the '
        'whole-input code span keeps blockSpan)', () {
      // The second paragraph of a quote: `> `x`` on its third line.
      const String source = '> a\n>\n> `x`';
      const SourceSpan blockSpan = SourceSpan(
        startOffset: 6,
        endOffset: 11,
        startLine: 3,
        endLine: 3,
      );
      final TextSourceMap map = (TextSourceMapBuilder()..copy(8, 3)).build(
        relativeTo: 6,
        identityBase: 6,
      );
      expect(map.segs, isNotNull);
      final List<MarkdownInlineNode> nodes = resolver.parse(
        '`x`',
        blockSpan,
        sourceMap: map,
      );
      expect(_sourceSlices(nodes, source), <String>['CodeSpanNode:`x`']);
      expect(nodes.single.span.startOffset, 8);
      expect(nodes.single.span.endOffset, 11);
      _expectLines(nodes, 3, 3);
    });

    test('an empty range at a segment boundary maps both ends to the start '
        'of the later segment (mutation: the empty range maps its end by '
        'sourceEndOf)', () {
      // The text `<kbd></kbd>` read from `<kbd>XY</kbd>` in two copy
      // pieces that meet between the tags.
      const String source = '<kbd>XY</kbd>';
      final TextSourceMap map =
          (TextSourceMapBuilder()
                ..copy(0, 5)
                ..copy(7, 6))
              .build(relativeTo: 0);
      expect(map.segs, isNotNull);
      final List<MarkdownInlineNode> nodes =
          ReusableParagraphInlineResolver(const MarkdownOptions()).parse(
            '<kbd></kbd>',
            const SourceSpan(
              startOffset: 0,
              endOffset: 13,
              startLine: 1,
              endLine: 1,
            ),
            sourceMap: map,
          );
      final KbdInlineNode kbd = nodes.single as KbdInlineNode;
      final SourceSpan inner = kbd.children.single.span;
      expect(inner.startOffset, 7);
      expect(inner.endOffset, 7);
      expect(_sourceSlices(nodes, source), <String>[
        'KbdInlineNode:<kbd>XY</kbd>',
        '.TextNode:',
      ]);
    });

    test('a top-level document takes no mapped lookup (mutation: the '
        'identity case binds a table and takes the mapped path)', () {
      const MarkdownEngine engine = MarkdownEngine();
      final String source = List<String>.generate(
        200,
        (int i) => 'para $i *e* `c` [l](u)\nline **two** www.x.com',
      ).join('\n\n');
      final (
        (MarkdownDocument doc, int mapped),
        int steps,
      ) = countMappedSpanSteps(
        () => countMappedSpans(
          () => engine.parse(source, options: const MarkdownOptions.gfm()),
        ),
      );
      expect(doc.blocks, hasLength(200));
      expect(mapped, 0);
      expect(steps, 0);
    });
  });
}
