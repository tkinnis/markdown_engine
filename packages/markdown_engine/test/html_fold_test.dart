// The fold of the document stream under `resolveHtml`: the Markdown layer
// (the top-level blocks the block parser and the inline resolver produce)
// folded into the fold layer through one HTML5 tree builder fed the parse
// form cmark-gfm writes. Base, runs and their index, the home of a run whose
// raw end tags close Markdown containers, the mapping of Markdown parts under
// a wrapper chain, bare items under an inline element, the footnote section
// fed last, the rest of a run a budget stopped, and the spans of mapped
// nodes.
import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/ast.dart'
    show HtmlWrapperEntry, HtmlWrapperKind, htmlInheritedContextOf;
import 'package:markdown_engine/src/document.dart' show documentRunIndex;
import 'package:markdown_engine/src/html_fold.dart';
import 'package:test/test.dart';

const List<({String name, MarkdownOptions options})> _presets =
    <({String name, MarkdownOptions options})>[
      (name: '.github()', options: MarkdownOptions.github()),
      (name: '.githubComment()', options: MarkdownOptions.githubComment()),
    ];

/// The Markdown layer of [source] under [options], as the block parser and
/// the inline resolver produce it: raw tags stay inline nodes, and raw HTML
/// blocks stay blocks of their own.
List<MarkdownBlockNode> _markdownLayer(
  String source,
  MarkdownOptions options,
) => const MarkdownEngine()
    .parse(
      source,
      options: options.copyWith(
        resolveHtml: false,
        alignedBlocks: false,
        detailsBlocks: false,
        figureBlocks: false,
      ),
    )
    .blocks;

/// Whether [block] holds raw HTML: an HTML block, or an inline raw tag
/// anywhere inside it.
bool _holdsRawHtml(MarkdownBlockNode block) {
  bool inlines(List<MarkdownInlineNode> nodes) => nodes.any(
    (MarkdownInlineNode node) => switch (node) {
      RawHtmlInlineNode() => true,
      EmphasisNode() => inlines(node.children),
      StrongNode() => inlines(node.children),
      StrikethroughNode() => inlines(node.children),
      LinkNode() => inlines(node.children),
      _ => false,
    },
  );
  bool blocks(List<MarkdownBlockNode> list) => list.any(_holdsRawHtml);
  return switch (block) {
    HtmlBlockNode() => true,
    ParagraphNode() => inlines(block.children),
    HeadingNode() => inlines(block.children),
    TableNode() =>
      block.headers.any((TableCellNode c) => inlines(c.children)) ||
          block.rows.any(
            (List<TableCellNode> r) =>
                r.any((TableCellNode c) => inlines(c.children)),
          ),
    ListNode() => block.items.any((ListItemNode i) => blocks(i.children)),
    BlockQuoteNode() => blocks(block.children),
    AlertNode() => blocks(block.children),
    FootnoteSectionNode() => block.definitions.any(
      (FootnoteDefinitionNode d) => blocks(d.children),
    ),
    _ => false,
  };
}

typedef _Fold = ({
  List<MarkdownBlockNode> layer,
  List<MarkdownBlockNode> blocks,
  HtmlRunIndex runIndex,
});

_Fold _fold(String source, MarkdownOptions options) {
  final List<MarkdownBlockNode> layer = _markdownLayer(source, options);
  int next = 0;
  final ({List<MarkdownBlockNode> blocks, HtmlRunIndex runIndex}) folded =
      foldMarkdownLayer(
        layer,
        options: options,
        source: source,
        holdsRawHtml: (int i) => _holdsRawHtml(layer[i]),
        nextId: () => 'fold-${next++}',
      );
  return (layer: layer, blocks: folded.blocks, runIndex: folded.runIndex);
}

/// The plain text of the one paragraph [block], an [HtmlBlockNode] a run
/// gathers other content into, resolves to.
String _htmlBlockText(MarkdownBlockNode block) {
  expect(block, isA<HtmlBlockNode>());
  final List<MarkdownBlockNode> resolved =
      (block as HtmlBlockNode).resolvedBlocks;
  expect(resolved, hasLength(1));
  return resolved.single.toPlainText().trim();
}

void main() {
  for (final ({String name, MarkdownOptions options}) preset in _presets) {
    final MarkdownOptions options = preset.options;
    group('${preset.name} base', () {
      test('a document with no raw HTML folds to its own Markdown layer', () {
        const String source = '# Title\n\n- a\n- b\n\n> q\n\n```\ncode\n```\n';
        final _Fold fold = _fold(source, options);
        expect(identical(fold.blocks, fold.layer), isTrue);
        expect(fold.runIndex.isEmpty, isTrue);
      });

      test('a well-formed div across blank lines is one run mapping to one '
          'aligned block whose children are the inner blocks', () {
        const String source = '<div align="center">\n\na\n\nb\n\n</div>\n';
        final _Fold fold = _fold(source, options);
        expect(fold.layer, hasLength(4));
        expect(fold.runIndex.runs, hasLength(1));
        final HtmlFoldRun run = fold.runIndex.runs.single;
        expect(
          (run.markdownStart, run.markdownEnd, run.foldStart, run.foldEnd),
          (0, 4, 0, 1),
        );
        expect(fold.blocks, hasLength(1));
        final AlignedBlockNode aligned = fold.blocks.single as AlignedBlockNode;
        expect(aligned.alignment, TableAlignment.center);
        expect(aligned.children, hasLength(2));
        expect(identical(aligned.children[0], fold.layer[1]), isTrue);
        expect(identical(aligned.children[1], fold.layer[2]), isTrue);
      });

      test('at base a block whose raw-HTML bit is clear is not walked, and a '
          'well-formed open block maps back to its own node', () {
        const String source = 'a\n\nb <span>c</span> d\n\ne\n\nf\n';
        final ((_Fold fold), int walked) = countFoldWalkedBlocks(
          () => _fold(source, options),
        );
        expect(walked, 1);
        expect(identical(fold.blocks, fold.layer), isTrue);
        expect(fold.runIndex.isEmpty, isTrue);
      });
    });

    group('${preset.name} home', () {
      test('a raw </blockquote> closes the quote before its Markdown end: '
          'the quote holds q, still follows at the top level', () {
        const String source = '> q\n> </blockquote>\n> still\n\nafter\n';
        final _Fold fold = _fold(source, options);
        expect(fold.blocks, hasLength(3));
        final BlockQuoteNode quote = fold.blocks[0] as BlockQuoteNode;
        final BlockQuoteNode markdownQuote = fold.layer[0] as BlockQuoteNode;
        expect(quote.blockId, markdownQuote.blockId);
        expect(quote.span.startOffset, markdownQuote.span.startOffset);
        expect(quote.children, hasLength(1));
        expect(
          identical(quote.children.single, markdownQuote.children[0]),
          isTrue,
        );
        expect(_htmlBlockText(fold.blocks[1]), 'still');
        // `still` waits for a block to end it, so the run takes in `after`,
        // which maps to itself: a node that stands for it, with its id and
        // content, and the run's attachment.
        expect(fold.blocks[2].blockId, fold.layer[1].blockId);
        expect(fold.blocks[2], fold.layer[1]);
        expect(fold.blocks[2].contentHash, fold.layer[1].contentHash);
      });

      test('a raw </li> closes the item: still attaches to the first item, '
          'next stays in the same list', () {
        const String source = '- q\n  </li>\n  still\n- next\n\nafter\n';
        final _Fold fold = _fold(source, options);
        expect(fold.blocks, hasLength(2));
        final ListNode list = fold.blocks[0] as ListNode;
        expect(list.blockId, fold.layer[0].blockId);
        expect(list.items, hasLength(2));
        final List<MarkdownBlockNode> first = list.items[0].children;
        expect(first, hasLength(2));
        expect(first[0].toPlainText().trim(), 'q');
        expect(_htmlBlockText(first[1]), 'still');
        expect(list.items[1].children.single.toPlainText().trim(), 'next');
        expect(identical(fold.blocks[1], fold.layer[1]), isTrue);
      });

      test('a raw </ul> closes the inner list: the outer list holds outer, '
          'the inner list and still, next is a one-item bullet list at the '
          'top level, then after', () {
        const String source =
            '- outer\n  - inner\n    </ul>\n    still\n- next\n\nafter\n';
        final _Fold fold = _fold(source, options);
        expect(fold.blocks, hasLength(3));
        final ListNode outer = fold.blocks[0] as ListNode;
        expect(outer.blockId, fold.layer[0].blockId);
        expect(outer.items, hasLength(1));
        final List<MarkdownBlockNode> held = outer.items.single.children;
        expect(held, hasLength(3));
        expect(held[0].toPlainText().trim(), 'outer');
        expect(held[1], isA<ListNode>());
        expect(held[1].toPlainText().trim(), 'inner');
        expect(_htmlBlockText(held[2]), 'still');
        final ListNode next = fold.blocks[1] as ListNode;
        expect(next.ordered, isFalse);
        expect(next.items, hasLength(1));
        expect(next.items.single.children.single.toPlainText().trim(), 'next');
        expect(fold.blocks[2].toPlainText().trim(), 'after');
      });

      test('a raw </blockquote> as the quote\'s last block: the div after it '
          'reaches the top level, so the home is the top level', () {
        const String source = '> q\n> </blockquote>\n> <div>x</div>\n\nafter\n';
        final _Fold fold = _fold(source, options);
        expect(fold.blocks, hasLength(3));
        final BlockQuoteNode quote = fold.blocks[0] as BlockQuoteNode;
        final BlockQuoteNode markdownQuote = fold.layer[0] as BlockQuoteNode;
        expect(quote.blockId, markdownQuote.blockId);
        expect(quote.children, hasLength(1));
        expect(
          identical(quote.children.single, markdownQuote.children[0]),
          isTrue,
        );
        expect(fold.blocks[1], isA<AlignedBlockNode>());
        expect(fold.blocks[1].toPlainText().trim(), 'x');
        expect(identical(fold.blocks[2], fold.layer[1]), isTrue);
        final HtmlFoldRun run = fold.runIndex.runs.single;
        expect(run.homePath, isEmpty);
        expect(
          (run.markdownStart, run.markdownEnd, run.foldStart, run.foldEnd),
          (0, 1, 0, 2),
        );
      });

      test('a run that is at base again inside an item has the item\'s '
          'child list as its home, and the items after it are not fed', () {
        const String source =
            '- a\n- <div>\n\n  x\n\n  </div>\n- c\n- d\n\nafter\n';
        final ((_Fold fold), int walked) = countFoldWalkedBlocks(
          () => _fold(source, options),
        );
        expect(walked, 1);
        final HtmlFoldRun run = fold.runIndex.runs.single;
        expect(run.homePath, <int>[0, 1]);
        expect(run.foldHomePath, <int>[0, 1]);
        expect(
          (run.markdownStart, run.markdownEnd, run.foldStart, run.foldEnd),
          (0, 3, 0, 1),
        );
        expect(fold.blocks, hasLength(2));
        final ListNode list = fold.blocks[0] as ListNode;
        final ListNode markdownList = fold.layer[0] as ListNode;
        expect(list.blockId, markdownList.blockId);
        expect(list.items, hasLength(4));
        for (final int k in <int>[0, 2, 3]) {
          expect(identical(list.items[k], markdownList.items[k]), isTrue);
        }
        final ListItemNode item = list.items[1];
        expect(item.blockId, markdownList.items[1].blockId);
        final AlignedBlockNode aligned =
            item.children.single as AlignedBlockNode;
        expect(
          identical(aligned.children.single, markdownList.items[1].children[1]),
          isTrue,
        );
        expect(identical(fold.blocks[1], fold.layer[1]), isTrue);
      });

      test('a run that the item\'s own end tag brings to base has that item\'s '
          'child list as its home', () {
        const String source = '- <div>\n\n  x\n- c\n';
        final _Fold fold = _fold(source, options);
        final HtmlFoldRun run = fold.runIndex.runs.single;
        expect(run.homePath, <int>[0, 0]);
        expect(
          (run.markdownStart, run.markdownEnd, run.foldStart, run.foldEnd),
          (0, 2, 0, 1),
        );
        final ListNode list = fold.blocks.single as ListNode;
        final ListNode markdownList = fold.layer.single as ListNode;
        expect(identical(list.items[1], markdownList.items[1]), isTrue);
        final AlignedBlockNode aligned =
            list.items[0].children.single as AlignedBlockNode;
        expect(
          identical(aligned.children.single, markdownList.items[0].children[1]),
          isTrue,
        );
      });

      test('two runs in one block quote each have the quote as their home', () {
        const String source =
            '> <div>\n>\n> x\n> </div>\n>\n> mid\n>\n> <div>\n>\n> y\n> </div>\n';
        final _Fold fold = _fold(source, options);
        final List<HtmlFoldRun> runs = fold.runIndex.runs;
        expect(runs, hasLength(2));
        expect(runs[0].homePath, <int>[0]);
        expect(runs[1].homePath, <int>[0]);
        expect((runs[0].markdownStart, runs[0].markdownEnd), (0, 3));
        expect((runs[0].foldStart, runs[0].foldEnd), (0, 1));
        expect((runs[1].foldStart, runs[1].foldEnd), (2, 3));
        final BlockQuoteNode quote = fold.blocks.single as BlockQuoteNode;
        final BlockQuoteNode markdownQuote =
            fold.layer.single as BlockQuoteNode;
        expect(quote.children, hasLength(3));
        expect(quote.children[0], isA<AlignedBlockNode>());
        expect(identical(quote.children[1], markdownQuote.children[3]), isTrue);
        expect(quote.children[2], isA<AlignedBlockNode>());
      });

      test('a later run whose home is above a block quote encloses an '
          'earlier run inside the quote: the quote keeps the earlier run\'s '
          'nodes', () {
        const String source =
            '> <div>\n>\n> x\n> </div>\n>\n> </blockquote>\n> still\n';
        final _Fold fold = _fold(source, options);
        final HtmlFoldRun run = fold.runIndex.runs.single;
        expect(run.homePath, isEmpty);
        expect(fold.blocks, hasLength(2));
        final BlockQuoteNode quote = fold.blocks[0] as BlockQuoteNode;
        expect(quote.blockId, fold.layer[0].blockId);
        final AlignedBlockNode aligned =
            quote.children.single as AlignedBlockNode;
        expect(aligned.toPlainText().trim(), 'x');
        expect(_htmlBlockText(fold.blocks[1]), 'still');
      });

      test(
        'a div with a stray </div>: two follows the div at the top level',
        () {
          const String source =
              '<div align="center">\n\none\n</div>\ntwo\n\n</div>\n\nafter\n';
          final _Fold fold = _fold(source, options);
          expect(fold.blocks, hasLength(3));
          final AlignedBlockNode aligned = fold.blocks[0] as AlignedBlockNode;
          expect(aligned.children.single.toPlainText().trim(), 'one');
          expect(_htmlBlockText(fold.blocks[1]), 'two');
          expect(fold.blocks[2].toPlainText().trim(), 'after');
        },
      );
    });

    group('${preset.name} distribution over parts', () {
      test('a <b> left open above a heading, a list, a fence, a quote, a GFM '
          'table and two paragraphs: each is its own fresh node holding the '
          'b wrapper', () {
        const String source =
            '<b>\nbold text\n\n## Heading after\n\n- item one\n- item two\n\n'
            '```\ncode line\n```\n\n> quoted line\n\n'
            '| h1 | h2 |\n|----|----|\n| c1 | c2 |\n\n'
            'A plain paragraph.\n\nTail paragraph.\n';
        final _Fold fold = _fold(source, options);
        expect(fold.layer, hasLength(8));
        expect(fold.blocks, hasLength(8));
        expect(_htmlBlockText(fold.blocks[0]), 'bold text');
        for (int i = 1; i < 8; i++) {
          final MarkdownBlockNode node = fold.blocks[i];
          final MarkdownBlockNode part = fold.layer[i];
          expect(node.runtimeType, part.runtimeType, reason: '$i');
          expect(node.blockId, part.blockId, reason: '$i');
          expect(
            identical(node.contentIdentity, part.contentIdentity),
            isFalse,
            reason: 'block $i is a fresh instance',
          );
          final List<HtmlWrapperKind> kinds = <HtmlWrapperKind>[
            for (final HtmlWrapperEntry entry
                in htmlInheritedContextOf(node)?.wrappers ??
                    const <HtmlWrapperEntry>[])
              entry.kind,
          ];
          expect(kinds, <HtmlWrapperKind>[HtmlWrapperKind.bold], reason: '$i');
        }
        final CodeBlockNode fence = fold.blocks[3] as CodeBlockNode;
        expect(fence.literal, (fold.layer[3] as CodeBlockNode).literal);
        expect(fence.contentHash, isNot(fold.layer[3].contentHash));
        final ParagraphNode tail = fold.blocks[7] as ParagraphNode;
        expect(tail.children.single, isA<StrongNode>());
      });
    });

    group('${preset.name} bare items under an inline element', () {
      for (final bool ordered in <bool>[false, true]) {
        test('<b> open above ${ordered ? '1.' : '-'} items: one list of two '
            'items, the second bold, the paragraph after it bold', () {
          final String source = ordered
              ? '1. <b>x\n2. y\n\nAfter list.\n'
              : '- <b>x\n- y\n\nAfter list.\n';
          final _Fold fold = _fold(source, options);
          expect(fold.blocks, hasLength(2));
          final ListNode list = fold.blocks[0] as ListNode;
          expect(list.blockId, fold.layer[0].blockId);
          expect(list.ordered, ordered);
          expect(list.start, 1);
          expect(list.items, hasLength(2));
          final ParagraphNode markdownFirst =
              (fold.layer[0] as ListNode).items[0].children.single
                  as ParagraphNode;
          final ParagraphNode first =
              list.items[0].children.single as ParagraphNode;
          // The paragraph's own node and block id, its raw <b> paired with
          // its text as the paragraph of a loose item pairs it.
          expect(first.blockId, markdownFirst.blockId);
          expect((first.children.first as RawHtmlInlineNode).html, '<b>');
          expect(first.toPlainText(), 'x');
          final ParagraphNode second =
              list.items[1].children.single as ParagraphNode;
          expect(second.children.single, isA<StrongNode>());
          expect(second.toPlainText(), 'y');
          final ParagraphNode after = fold.blocks[1] as ParagraphNode;
          expect(after.children.single, isA<StrongNode>());
          expect(
            htmlInheritedContextOf(after)?.wrappers.single.kind,
            HtmlWrapperKind.bold,
          );
        });
      }
    });

    group('${preset.name} an item split at an over-deep list', () {
      test('the Markdown item GitHub\'s list nesting splits at a raw list '
          'inside ten lists keeps its own node and block id', () {
        final StringBuffer source = StringBuffer('<b>\n\n');
        for (int depth = 0; depth < 9; depth++) {
          source.write('${'  ' * depth}- l$depth\n');
        }
        // The raw list left open keeps the paragraph's content from being
        // gathered, so the list is a child of the item itself.
        source.write('${'  ' * 9}- x<ul><li>y\n');
        final _Fold fold = _fold(source.toString(), options);
        // The innermost list and its first item, down the first item of
        // each list.
        (ListNode, ListItemNode) innermostOf(MarkdownBlockNode block) {
          ListNode list = block as ListNode;
          while (list.items.first.children.length > 1) {
            list = list.items.first.children[1] as ListNode;
          }
          return (list, list.items.first);
        }

        final (_, ListItemNode markdownItem) = innermostOf(fold.layer.last);
        final (ListNode list, ListItemNode item) = innermostOf(
          fold.blocks.last,
        );
        expect(item.blockId, markdownItem.blockId);
        expect(item.toPlainText().trim(), 'x');
        // The raw item the split moves out of it follows it in its list.
        expect(list.items, hasLength(2));
        expect(list.items[1].toPlainText().trim(), 'y');
      });
    });

    group('${preset.name} the paragraph of a tight item', () {
      test('a tight item\'s paragraph that leaves a <b> open keeps its own '
          'node and block id, mapped as the loose item\'s paragraph is', () {
        ParagraphNode firstOf(String source) {
          final _Fold fold = _fold(source, options);
          final ListNode list = fold.blocks.single as ListNode;
          final ParagraphNode markdownFirst =
              (fold.layer.single as ListNode).items[0].children.single
                  as ParagraphNode;
          final ParagraphNode first =
              list.items[0].children.single as ParagraphNode;
          expect(first.blockId, markdownFirst.blockId, reason: source);
          return first;
        }

        final ParagraphNode tight = firstOf('- a <b>x\n- y\n');
        final ParagraphNode loose = firstOf('- a <b>x\n\n- y\n');
        expect(tight.toPlainText(), 'a x');
        expect(tight.children, loose.children);
      });

      test('a tight item\'s paragraph a raw <p> splits maps its first '
          'fragment to its own node', () {
        const String source = '- a <p><b>x</p> z\n- y\n';
        final _Fold fold = _fold(source, options);
        final ListNode list = fold.blocks.single as ListNode;
        final ParagraphNode markdownFirst =
            (fold.layer.single as ListNode).items[0].children.single
                as ParagraphNode;
        final List<MarkdownBlockNode> children = list.items[0].children;
        expect(children.first, isA<ParagraphNode>());
        expect(children.first.blockId, markdownFirst.blockId);
        expect(children.first.toPlainText().trim(), 'a');
        expect(
          children.skip(1).map((MarkdownBlockNode b) => b.blockId),
          isNot(contains(markdownFirst.blockId)),
        );
      });
    });

    group('${preset.name} footnote section', () {
      test('an unclosed <div> takes in the footnote section, fed after the '
          'main body', () {
        const String source = '[^1]: note\n\n<div>\n\na[^1]\n';
        final _Fold fold = _fold(source, options);
        expect(fold.layer.last, isA<FootnoteSectionNode>());
        expect(fold.blocks, hasLength(1));
        final AlignedBlockNode aligned = fold.blocks.single as AlignedBlockNode;
        expect(aligned.children, hasLength(2));
        expect(identical(aligned.children.last, fold.layer.last), isTrue);
      });
    });

    group('${preset.name} rest of a run', () {
      MarkdownOptions limited(int maxHtmlBlocks) => options.copyWith(
        budgets: options.budgets.copyWith(maxHtmlBlocks: maxHtmlBlocks),
      );

      test('maxHtmlBlocks: 3 cuts a div over raw paragraphs: the aligned '
          'block keeps the admitted prefix and carries the rest', () {
        const String source =
            '<span>\nlead</span>\n\n<div>\n\n<p>1</p>\n\n<p>2</p>\n\n'
            '<p>3</p>\n\nmd\n\n<p>4</p>\n\n<p>5</p>\n\n</div>\n';
        final _Fold fold = _fold(source, limited(3));
        expect(fold.runIndex.runs.single.restOmitted, isTrue);
        expect(fold.blocks, hasLength(2));
        expect(_htmlBlockText(fold.blocks[0]), 'lead');
        expect(fold.blocks[0].omissions, isEmpty);
        final AlignedBlockNode aligned = fold.blocks[1] as AlignedBlockNode;
        expect(
          aligned.children.map((MarkdownBlockNode b) => b.toPlainText()),
          <String>['1'],
        );
        expect(aligned.omissions.last.kind, MarkdownOmissionKind.htmlBlockRest);
      });

      test('a run cut to nothing maps to one HTML block that carries the '
          'rest', () {
        const String source = '<div>\n\nmd\n\n</div>\n';
        final _Fold fold = _fold(source, limited(0));
        expect(fold.blocks, hasLength(1));
        final HtmlBlockNode block = fold.blocks.single as HtmlBlockNode;
        expect(block.resolvedBlocks, isEmpty);
        expect(block.omissions.single.kind, MarkdownOmissionKind.htmlBlockRest);
        expect(block.span.startOffset, 0);
        expect(block.span.endOffset, source.length);
      });
    });

    group('${preset.name} spans', () {
      test('every fold-layer node of a div run spans its source', () {
        const String source = '<div align="center">\n\na\n\nb\n\n</div>\n';
        final _Fold fold = _fold(source, options);
        final AlignedBlockNode aligned = fold.blocks.single as AlignedBlockNode;
        expect(aligned.span.startOffset, 0);
        expect(aligned.span.endOffset, source.indexOf('</div>') + 6);
        expect((aligned.span.startLine, aligned.span.endLine), (1, 7));
        for (int i = 0; i < 2; i++) {
          expect(aligned.children[i].span, fold.layer[i + 1].span);
        }
      });

      test('an unclosed div spans to its last content', () {
        const String source = '<div>\n\na\n\nb\n';
        final _Fold fold = _fold(source, options);
        final AlignedBlockNode aligned = fold.blocks.single as AlignedBlockNode;
        expect(aligned.span.startOffset, 0);
        expect(aligned.span.endOffset, fold.layer.last.span.endOffset);
      });

      test('an HTML block inside a block quote maps its offsets through its '
          'literal map', () {
        const String source =
            '> <div>\n>\n> x\n>\n> <p>\n> z\n> </div>\n\nafter\n';
        final _Fold fold = _fold(source, options);
        final BlockQuoteNode quote = fold.blocks.first as BlockQuoteNode;
        final AlignedBlockNode aligned =
            quote.children.single as AlignedBlockNode;
        expect(aligned.span.startOffset, source.indexOf('<div>'));
        expect(aligned.span.endOffset, source.indexOf('</div>') + 6);
        expect((aligned.span.startLine, aligned.span.endLine), (1, 7));
        expect(aligned.children.first.toPlainText().trim(), 'x');
      });
    });
  }

  // A run holding `Term` and `: def` with definition lists on gives a
  // definition list part, and the identity of the node the run maps reads
  // the part: a link definition outside the run that the part's link
  // reads changes it, so a reconcile does not keep the node of the
  // previous definition. Mutation: hash and compare an HTML block a run
  // maps by its literal only (red: the table's group node hashes and
  // compares equal under both definitions).
  test('a run node\'s identity follows its definition list part', () {
    final MarkdownOptions options = const MarkdownOptions.github().copyWith(
      definitionLists: true,
    );
    MarkdownDocument parse(String source) =>
        const MarkdownEngine().parse(source, options: options);
    DefinitionListNode? partOf(MarkdownBlockNode node) {
      if (node is DefinitionListNode) {
        return node;
      }
      final List<MarkdownBlockNode> children = switch (node) {
        HtmlBlockNode() => node.resolvedBlocks,
        AlignedBlockNode() => node.children,
        TableNode() => <MarkdownBlockNode>[
          for (final List<TableCellNode> row in node.rows)
            for (final TableCellNode cell in row) ...cell.blocks,
        ],
        _ => const <MarkdownBlockNode>[],
      };
      for (final MarkdownBlockNode child in children) {
        final DefinitionListNode? found = partOf(child);
        if (found != null) {
          return found;
        }
      }
      return null;
    }

    for (final String run in <String>[
      '<table><tr><td>\n\nTerm\n: def [x]\n\n</td></tr></table>\n',
      '<div>\n\nTerm\n: def [x]\n\n</div>\n',
    ]) {
      final MarkdownDocument a = parse('$run\n[x]: /a\n');
      final MarkdownDocument b = parse('$run\n[x]: /b\n');
      final MarkdownBlockNode nodeA = a.blocks.single;
      final MarkdownBlockNode nodeB = b.blocks.single;
      expect(partOf(nodeA), isNotNull, reason: run);
      expect(nodeA.contentHash, isNot(nodeB.contentHash), reason: run);
      expect(nodeA == nodeB, isFalse, reason: run);
      final MarkdownDocument reconciled = reconcileBlockIds(a, b);
      expect(
        identical(
          reconciled.blocks.single.contentIdentity,
          nodeA.contentIdentity,
        ),
        isFalse,
        reason: run,
      );
      expect(reconciled.toHtml(), b.toHtml(), reason: run);
      expect(reconciled.toHtml(), contains('href="/b"'), reason: run);
    }
  });

  group('a parse under resolveHtml', () {
    MarkdownDocument parse(String source, MarkdownOptions options) =>
        const MarkdownEngine().parse(source, options: options);

    // A raw `<div>` inside a paragraph closes the paragraph's `p`, so the
    // `p` holds the text before it and the rest of the paragraph goes into
    // the `div`; the `p` stands for that text alone, not for the whole
    // paragraph. Mutation: let an element that holds only Markdown text
    // stand for its block whatever closed it (red: the first paragraph
    // reads `a b`, and the export writes `b` twice).
    test('a paragraph a raw div closes stands for the text before the div', () {
      const String source = 'a <div>\nb\n</div> c\n';
      for (final ({String name, MarkdownOptions options}) preset in _presets) {
        final MarkdownDocument doc = parse(source, preset.options);
        final ParagraphNode first = doc.blocks.first as ParagraphNode;
        expect(first.toPlainText(), 'a ', reason: preset.name);
        expect(
          doc.toHtml(),
          preset.options.githubSurface != MarkdownGithubSurface.comment
              ? '<p>a </p><div>\nb<p></p>\n</div> c\n'
              : '<p>a </p><div><br />\nb<p></p>\n</div> c\n',
          reason: preset.name,
        );
      }
    });

    // The footnote section is fed as the `section` cmark-gfm writes, so a
    // raw `</div>` inside a definition closes nothing, and a run inside a
    // definition is written from its tree, with the definition's
    // indentation left out as cmark-gfm leaves it out. Mutations: feed the
    // section as a `div` (red: the `</div>` closes the section and starts
    // a run); write a definition's blocks one by one (red: the HTML block
    // a run maps writes its source, `    d`).
    test('a raw div end tag inside a footnote definition leaves the section '
        'open, and a run inside a definition writes its own text', () {
      for (final ({String name, MarkdownOptions options}) preset in _presets) {
        final MarkdownDocument stray = parse(
          '[^n]: x\n\n    </div>\n\nCite [^n].\n',
          preset.options,
        );
        expect(documentRunIndex(stray).isEmpty, isTrue, reason: preset.name);
        expect(stray.blocks.last, isA<FootnoteSectionNode>());

        final MarkdownDocument split = parse(
          '[^n]: intro\n\n    a <div>\n    b\n    </div> c\n    d\n\n'
          'Cite [^n].\n',
          preset.options,
        );
        expect(split.blocks, hasLength(2), reason: preset.name);
        final String html = split.toHtml();
        expect(html, contains('</div> c\nd\n<a href="#fnref-n"'));
        expect(html, isNot(contains('    d')), reason: preset.name);
        expect(
          html.indexOf('</div> c'),
          lessThan(html.indexOf('</li>')),
          reason: preset.name,
        );
      }
    });

    // The last step of the pipeline gives an image left at the root a
    // paragraph of its own, so it is no inline content a later block
    // joins: a root image alone is no run, and the HTML block after it
    // stays a block of its own. Mutation: count a root image as pending
    // inline content (red: one run maps both blocks to one HTML block).
    test('a root image keeps the stream at base', () {
      for (final ({String name, MarkdownOptions options}) preset in _presets) {
        final MarkdownDocument alone = parse(
          '<img src="a.png">\n',
          preset.options,
        );
        expect(documentRunIndex(alone).isEmpty, isTrue, reason: preset.name);
        final MarkdownDocument doc = parse(
          '<img src="a.png">\n\n<span>\nb</span>\n',
          preset.options,
        );
        expect(doc.blocks, hasLength(2), reason: preset.name);
        expect(doc.blocks, everyElement(isA<HtmlBlockNode>()));
        expect(
          doc.toHtml(),
          startsWith('<p><img src="a.png"></p>\n<span>\nb</span>'),
          reason: preset.name,
        );
      }
    });

    // A run inside a quote, a footnote definition or a loose item is
    // written from its tree after the container's start tag and the
    // children before the run, each of which the export ends with its own
    // line feed, so the line feed the parse form wrote after the
    // container's start tag is not written again. Mutations: write a run
    // from its home's first child (red: a blank line before the run);
    // drop a line feed that starts a tight item's run (red: the item's
    // text loses the line feed its character reference writes).
    test('a run inside a container starts on the line after the block '
        'before it', () {
      const String div = '<div>\n<p>b</p>\n</div>\n';
      for (final ({String name, MarkdownOptions options}) preset in _presets) {
        expect(
          parse(
            '> x\n>\n> <div>\n>\n> b\n>\n> </div>\n',
            preset.options,
          ).toHtml(),
          '<blockquote>\n<p>x</p>\n$div</blockquote>\n',
          reason: preset.name,
        );
        expect(
          parse('> <div>\n>\n> b\n>\n> </div>\n', preset.options).toHtml(),
          '<blockquote>\n$div</blockquote>\n',
          reason: preset.name,
        );
        expect(
          parse('- x\n\n  <div>\n\n  b\n\n  </div>\n', preset.options).toHtml(),
          '<ul>\n<li>\n<p>x</p>\n$div</li>\n</ul>\n',
          reason: preset.name,
        );
        expect(
          parse(
            '[^n]: intro\n\n    a <div>\n    b\n    </div> c\n\nCite [^n].\n',
            preset.options,
          ).toHtml(),
          contains('<li id="fn-n">\n<p>intro</p>\n<p>a </p><div>'),
          reason: preset.name,
        );
        // A tight item whose first block is a paragraph writes it on the
        // item's line, with no line feed after the start tag: the run
        // starts with the paragraph's own text, here a line feed a
        // character reference writes, which stays.
        expect(
          parse(
            '- &#10;a <div>\n  b\n  </div>\n- d\n',
            preset.options,
          ).toHtml(),
          startsWith('<ul>\n<li>\na <div>'),
          reason: preset.name,
        );
      }
    });

    // A raw `</section>` inside a definition closes the footnote section,
    // so the text after it lands after the section, as GitHub draws it.
    // The definition keeps the text before it alone: in the fold layer,
    // in the document's footnotes, which read the section through its
    // holder, and in the export, where the back references follow the text
    // that ended up outside it.
    // Mutations: write the section a run took in from the Markdown layer
    // (red: the definition writes `a  b`); look for the section in the
    // last block alone (red: the footnotes read `a  b`).
    test('a raw section end tag inside a footnote definition leaves the '
        'text after it outside the section', () {
      for (final ({String name, MarkdownOptions options}) preset in _presets) {
        final MarkdownDocument doc = parse(
          'Cite [^n].\n\n[^n]: a </section> b\n',
          preset.options,
        );
        final FootnoteSectionNode section =
            doc.blocks[1] as FootnoteSectionNode;
        final ParagraphNode held =
            section.definitions.single.children.single as ParagraphNode;
        expect(held.toPlainText(), 'a ', reason: preset.name);
        expect(
          doc.footnotes.single.children.single.toPlainText(),
          'a ',
          reason: preset.name,
        );
        expect(doc.blocks.last.toPlainText(), contains('b'));
        final String html = doc.toHtml();
        expect(
          html,
          contains('<p>a </p></li></ol></section> b <a href="#fnref-n"'),
          reason: preset.name,
        );
        expect(html, contains('</a><p></p>'), reason: preset.name);
        expect(' b'.allMatches(html), hasLength(1), reason: preset.name);
      }
    });

    // A definition after the one that holds a raw `</section>` lands after
    // the section, where the HTML parser keeps its item: GitHub writes it
    // with its id and back references, so every reference to it still
    // reaches it. The fold layer keeps it a definition, and the export
    // writes it as the export writes any definition. Mutations: map a
    // definition's element outside the section to its children (red: no
    // definition after the section, and the item has no id); write that
    // element from its parse form (red: `<li>` with no id).
    test('a definition a raw section end tag moves out of the section keeps '
        'its id and back references', () {
      const Map<String, String> bodies = <String, String>{
        'paragraph': 'a </section> b',
        'quote': '> a </section> b',
      };
      for (final ({String name, MarkdownOptions options}) preset in _presets) {
        for (final MapEntry<String, String> body in bodies.entries) {
          final String reason = '${preset.name}, ${body.key}';
          final MarkdownDocument doc = parse(
            'Cite [^n] and [^m].\n\n[^n]: ${body.value}\n\n[^m]: second\n\n'
            'See [^m].\n',
            preset.options,
          );
          final FootnoteSectionNode section = doc.blocks
              .whereType<FootnoteSectionNode>()
              .single;
          expect(
            section.definitions.map((FootnoteDefinitionNode d) => d.label),
            <String>['n'],
            reason: reason,
          );
          final FootnoteDefinitionNode moved =
              doc.blocks.last as FootnoteDefinitionNode;
          expect(moved.label, 'm', reason: reason);
          expect(moved.toPlainText(), 'second', reason: reason);
          expect(
            doc.footnotes.map((FootnoteDefinitionNode d) => d.label),
            <String>['n', 'm'],
            reason: reason,
          );
          final String html = doc.toHtml();
          final int sectionEnd = html.indexOf('</section>');
          final int item = html.indexOf(
            '<li id="fn-m">\n<p>second <a href="#fnref-m" ',
          );
          expect(item, greaterThan(sectionEnd), reason: reason);
          expect(
            html.indexOf('<a href="#fnref-m-2" ', item),
            greaterThan(item),
            reason: reason,
          );
          expect('second'.allMatches(html), hasLength(1), reason: reason);
          expect(
            html.substring(item).trimRight(),
            endsWith('</a></p>\n</li>'),
            reason: reason,
          );
        }
      }
    });
  });

  // GitHub draws an alert only from a blockquote its HTML leaves at the
  // top level. Inside a raw `<details>` or `<div>` the alert is a
  // blockquote whose first paragraph starts with the marker line as
  // written; a `<figure>` the tag set removes leaves it at the top level,
  // an alert. Mutations: keep every alert the Markdown layer read (red:
  // the details hold an alert); leave the marker out of the blockquote
  // (red: its paragraph reads `Inside.` alone); write an alert a run's
  // tree holds as its parse-form blockquote (red: the figure's alert is
  // written as a blockquote); read one trailing space as a hard break
  // (red: `[!TIP]<hard>` after one space).
  group('an alert under raw HTML', () {
    String inlinesOf(MarkdownBlockNode block) => <String>[
      for (final MarkdownInlineNode node in (block as ParagraphNode).children)
        switch (node) {
          TextNode(:final String text) => text,
          SoftBreakNode() => '<soft>',
          HardBreakNode() => '<hard>',
          _ => node.runtimeType.toString(),
        },
    ].join();
    const String quoteHtml =
        '<blockquote>\n<p>[!NOTE]\nInside.</p>\n</blockquote>\n';
    const String noteHtml =
        '<div class="markdown-alert markdown-alert-note">\n'
        '<p class="markdown-alert-title">Note</p>\n<p>Inside.</p>\n</div>\n';

    for (final ({String name, MarkdownOptions options}) preset in _presets) {
      final MarkdownOptions options = preset.options;
      test('${preset.name}: inside details or a div it is a blockquote', () {
        final MarkdownDocument details = const MarkdownEngine().parse(
          '<details>\n<summary>S</summary>\n\n> [!NOTE]\n> Inside.\n\n'
          '</details>\n',
          options: options,
        );
        final BlockQuoteNode inDetails =
            (details.blocks.single as DetailsBlockNode).children.single
                as BlockQuoteNode;
        expect(inlinesOf(inDetails.children.single), '[!NOTE]<soft>Inside.');
        final String soft = options.softBreakAsHardBreak ? '<br />\n' : '\n';
        expect(
          details.toHtml(),
          contains(quoteHtml.replaceFirst('\n', soft, 15)),
        );

        final MarkdownDocument div = const MarkdownEngine().parse(
          '<div>\n\n> [!note]\n>\n> Inside.\n\n</div>\n',
          options: options,
        );
        final BlockQuoteNode inDiv =
            (div.blocks.single as AlignedBlockNode).children.single
                as BlockQuoteNode;
        expect(
          <String>[
            for (final MarkdownBlockNode b in inDiv.children) inlinesOf(b),
          ],
          <String>['[!note]', 'Inside.'],
        );
        expect(
          div.toHtml(),
          '<div>\n<blockquote>\n<p>[!note]</p>\n<p>Inside.</p>\n'
          '</blockquote>\n</div>\n',
        );

        final MarkdownDocument hard = const MarkdownEngine().parse(
          '<div>\n\n> [!TIP]  \n> Inside.\n\n</div>\n',
          options: options,
        );
        final BlockQuoteNode hardQuote =
            (hard.blocks.single as AlignedBlockNode).children.single
                as BlockQuoteNode;
        expect(inlinesOf(hardQuote.children.single), '[!TIP]<hard>Inside.');

        // One trailing space is no hard break: the marker line ends in a
        // soft one, as GitHub reads it.
        final MarkdownDocument oneSpace = const MarkdownEngine().parse(
          '<div>\n\n> [!TIP] \n> Inside.\n\n</div>\n',
          options: options,
        );
        final BlockQuoteNode oneSpaceQuote =
            (oneSpace.blocks.single as AlignedBlockNode).children.single
                as BlockQuoteNode;
        expect(inlinesOf(oneSpaceQuote.children.single), '[!TIP]<soft>Inside.');
      });

      test('${preset.name}: inside a removed figure it stays an alert', () {
        final MarkdownDocument doc = const MarkdownEngine().parse(
          '<figure>\n\n> [!NOTE]\n> Inside.\n\n</figure>\n',
          options: options,
        );
        expect(doc.blocks.first, isA<AlertNode>());
        expect(doc.toHtml(), contains(noteHtml));
      });
    }

    // Mutations: give the break after the marker no span (red: the soft
    // and hard breaks span nothing); span the blockquote of a marker line
    // with no paragraph after it from its element alone (red: the quote
    // ends before the marker paragraph it holds).
    test('the marker line spans the source it is read from', () {
      for (final (String source, String breakText) in <(String, String)>[
        ('<div>\n\n> [!NOTE]\n> Inside.\n\n</div>\n', '\n'),
        ('<div>\n\n> [!TIP]  \n> Inside.\n\n</div>\n', '\n'),
        ('<div>\n\n> [!NOTE]\n\n> Next.\n\n</div>\n', ''),
      ]) {
        final MarkdownDocument doc = const MarkdownEngine().parse(
          source,
          options: const MarkdownOptions.github(),
        );
        final BlockQuoteNode quote =
            (doc.blocks.single as AlignedBlockNode).children.first
                as BlockQuoteNode;
        final int markerAt = source.indexOf('[!');
        final ParagraphNode first = quote.children.first as ParagraphNode;
        final MarkdownInlineNode marker = first.children.first;
        expect(marker.span.startOffset, markerAt, reason: source);
        if (breakText.isNotEmpty) {
          final MarkdownInlineNode lineBreak = first.children[1];
          final int lineFeed = source.indexOf('\n', markerAt);
          expect(lineBreak.span.startOffset, lineFeed, reason: source);
          expect(lineBreak.span.endOffset, lineFeed + 1, reason: source);
        }
        for (final MarkdownBlockNode child in quote.children) {
          expect(
            quote.span.startOffset,
            lessThanOrEqualTo(child.span.startOffset),
            reason: source,
          );
          expect(
            quote.span.endOffset,
            greaterThanOrEqualTo(child.span.endOffset),
            reason: source,
          );
        }
      }
    });

    test('anyDepth keeps the alert inside a div', () {
      final MarkdownDocument doc = const MarkdownEngine().parse(
        '<div>\n\n> [!NOTE]\n> Inside.\n\n</div>\n',
        options: const MarkdownOptions.github().copyWith(
          alertPlacement: MarkdownAlertPlacement.anyDepth,
        ),
      );
      expect(
        (doc.blocks.single as AlignedBlockNode).children.single,
        isA<AlertNode>(),
      );
    });

    /// The export of [source] under [options], read from a parse, through
    /// the render options, after a stream that ends its chunks inside the
    /// raw elements, and after an edit that types the last character.
    String exported(String source, MarkdownOptions options) {
      final MarkdownDocument doc = const MarkdownEngine().parse(
        source,
        options: options,
      );
      final String html = doc.toHtml();
      expect(
        doc.toHtml(render: const MarkdownHtmlRenderOptions()),
        html,
        reason: 'through render options: $source',
      );
      final StreamingMarkdownController stream = StreamingMarkdownController(
        options: options,
      );
      for (int at = 0; at < source.length; at += 7) {
        final int end = at + 7 < source.length ? at + 7 : source.length;
        stream.append(source.substring(at, end));
      }
      expect(stream.finish().toHtml(), html, reason: 'streamed: $source');
      final int cut = source.lastIndexOf('Inside') + 3;
      final MarkdownDocument before = const MarkdownEngine().parse(
        source.replaceRange(cut, cut + 1, ''),
        options: options,
      );
      expect(
        const IncrementalMarkdownParser()
            .parseIncremental(
              source,
              previousDocument: before,
              options: options,
            )
            .document
            .toHtml(),
        html,
        reason: 'edited: $source',
      );
      return html;
    }

    // Mutation: write an alert a run's tree holds with no marker line as
    // its parse-form blockquote (red: every anyDepth export).
    test('anyDepth exports the alert inside the elements the tag set keeps, '
        'and topLevel the blockquote', () {
      const MarkdownOptions engine = MarkdownOptions(
        resolveHtml: true,
        htmlTagSet: MarkdownHtmlTagSet.engine,
      );
      const String quote = '> [!NOTE]\n> Inside.\n';
      for (final (String source, String before, String after)
          in <(String, String, String)>[
            ('<center>\n\n$quote\n</center>\n', '<center>\n', '</center>\n'),
            ('<div>\n\n$quote\n</div>\n', '<div>\n', '</div>\n'),
            (
              '<details>\n<summary>S</summary>\n\n$quote\n</details>\n',
              '<details>\n<summary>S</summary>\n',
              '</details>\n',
            ),
            ('<figure>\n\n$quote\n</figure>\n', '<figure>\n', '</figure>\n'),
            (
              '<table><tr><td>\n\n$quote\n</td></tr></table>\n',
              '<table><tbody><tr><td>\n',
              '</td></tr></tbody></table>\n',
            ),
            (
              '<center>\n\n<div>\n\n$quote\n</div>\n\n</center>\n',
              '<center>\n<div>\n',
              '</div>\n</center>\n',
            ),
            (
              '- <center>\n\n  > [!NOTE]\n  > Inside.\n\n  </center>\n',
              '<ul>\n<li>\n<center>\n',
              '</center>\n</li>\n</ul>\n',
            ),
          ]) {
        expect(
          exported(source, engine),
          '$before$noteHtml$after',
          reason: source,
        );
        expect(
          exported(
            source,
            engine.copyWith(alertPlacement: MarkdownAlertPlacement.topLevel),
          ),
          '$before$quoteHtml$after',
          reason: source,
        );
      }
    });

    // Mutation: as above (red: both alerts of each are blockquotes).
    test('anyDepth exports an alert inside an alert, a quote or a list the '
        'raw element holds', () {
      const MarkdownOptions engine = MarkdownOptions(
        resolveHtml: true,
        htmlTagSet: MarkdownHtmlTagSet.engine,
      );
      const String tipStart =
          '<div class="markdown-alert markdown-alert-tip">\n'
          '<p class="markdown-alert-title">Tip</p>\n';
      expect(
        exported(
          '<center>\n\n> [!TIP]\n> Out.\n>\n> > [!NOTE]\n> > Inside.\n\n'
          '</center>\n',
          engine,
        ),
        '<center>\n$tipStart<p>Out.</p>\n$noteHtml</div>\n</center>\n',
      );
      expect(
        exported('<center>\n\n> > [!NOTE]\n> > Inside.\n\n</center>\n', engine),
        '<center>\n<blockquote>\n$noteHtml</blockquote>\n</center>\n',
      );
      expect(
        exported('<center>\n\n- > [!NOTE]\n  > Inside.\n\n</center>\n', engine),
        '<center>\n<ul>\n<li>\n$noteHtml</li>\n</ul>\n</center>\n',
      );
    });

    // A raw tag that starts inside an alert and stays open past it seeds
    // the run with the alert, whose children before the tag the run's tree
    // does not hold. Mutation: write the alert's element without the
    // children its node keeps (red: `First.` is missing).
    test('an alert an element inside it leaves open keeps the blocks before '
        'that element in the export', () {
      const String source =
          '> [!NOTE]\n> First.\n>\n> - item\n>\n> <b>\n>\n> Inside.\n\nafter\n';
      const String html =
          '<div class="markdown-alert markdown-alert-note">\n'
          '<p class="markdown-alert-title">Note</p>\n<p>First.</p>\n'
          '<ul>\n<li>item</li>\n</ul>\n<b>\n<p>Inside.</p>\n</b></div>';
      for (final MarkdownOptions options in <MarkdownOptions>[
        const MarkdownOptions(resolveHtml: true),
        const MarkdownOptions.github(),
        const MarkdownOptions.githubComment(),
      ]) {
        final MarkdownDocument doc = const MarkdownEngine().parse(
          source,
          options: options,
        );
        expect((doc.blocks.first as AlertNode).children, hasLength(3));
        expect(exported(source, options), startsWith(html));
      }
      expect(
        exported(
          '- > [!NOTE]\n  > First.\n  >\n  > <b>\n  >\n  > Inside.\n\nafter\n',
          const MarkdownOptions(resolveHtml: true),
        ),
        startsWith(
          '<ul>\n<li>\n<div class="markdown-alert markdown-alert-note">\n'
          '<p class="markdown-alert-title">Note</p>\n<p>First.</p>\n'
          '<b>\n<p>Inside.</p>\n</b></div>',
        ),
      );
    });

    // The blocks a container keeps from before a run are the nodes of the
    // fold layer, where an earlier closed raw element holds the blocks
    // between its tags. Mutation: write them one at a time from the Markdown
    // layer (red: the element is closed before `hidden`).
    test('a container an element inside it leaves open keeps an earlier '
        'closed raw element whole in the export', () {
      const String alertStart =
          '<div class="markdown-alert markdown-alert-note">\n'
          '<p class="markdown-alert-title">Note</p>\n';
      for (final (String open, String held) in <(String, String)>[
        (
          '<details>\n<summary>S</summary>',
          '<details>\n<summary>S</summary>\n<p>hidden</p>\n</details>\n',
        ),
        ('<div>', '<div>\n<p>hidden</p>\n</div>\n'),
      ]) {
        final String close = open.startsWith('<div') ? '</div>' : '</details>';
        final String body =
            'First.\n\n$open\n\nhidden\n\n$close\n\nmid\n\n<b>\n\nInside.\n';
        String prefixed(String first, String rest) =>
            '$first${body.trimRight().split('\n').join('\n$rest')}\n\nafter\n';
        final String kept =
            '<p>First.</p>\n$held<p>mid</p>\n<b>\n<p>Inside.</p>\n</b>';
        for (final MarkdownOptions options in <MarkdownOptions>[
          const MarkdownOptions(resolveHtml: true),
          const MarkdownOptions.github(),
          const MarkdownOptions.githubComment(),
        ]) {
          for (final (String source, String html) in <(String, String)>[
            (prefixed('> [!NOTE]\n> ', '> '), '$alertStart$kept</div>'),
            (prefixed('> ', '> '), '<blockquote>\n$kept</blockquote>'),
            (prefixed('- ', '  '), '<ul>\n<li>\n$kept</li>'),
          ]) {
            expect(exported(source, options), startsWith(html), reason: source);
            final MarkdownBlockNode first = const MarkdownEngine()
                .parse(source, options: options)
                .blocks
                .first;
            final List<MarkdownBlockNode> children = switch (first) {
              AlertNode() => first.children,
              BlockQuoteNode() => first.children,
              ListNode() => first.items.single.children,
              _ => const <MarkdownBlockNode>[],
            };
            // `First.`, the element with `hidden` in it, `mid`, `Inside.`.
            expect(children, hasLength(4), reason: source);
          }
        }
      }
    });

    // A raw element the tag set drops before the one left open: the tree
    // the export reads is then filtered into new elements. Each source nests
    // a container in one of its own kind, each with blocks before the run.
    // Mutation: read a seeded container's node as the outermost one's (red:
    // the inner container holds `Outer.` and `Kept.` is missing).
    test('a container inside one of its kind exports its own blocks before '
        'an element left open after a dropped one', () {
      String alertStart(String kind, String title) =>
          '<div class="markdown-alert markdown-alert-$kind">\n'
          '<p class="markdown-alert-title">$title</p>\n';
      for (final String dropped in <String>[
        '<center>',
        '<section>',
        '<x-foo>',
      ]) {
        for (final (String source, String html) in <(String, String)>[
          (
            '> Outer.\n>\n> > Kept.\n> >\n> > $dropped\n> >\n> > <b>\n> >\n'
                '> > Inside.\n\nafter\n',
            '<blockquote>\n<p>Outer.</p>\n<blockquote>\n<p>Kept.</p>\n',
          ),
          (
            '- Outer.\n- second\n\n  - Kept.\n  - $dropped\n\n    <b>\n\n'
                '    Inside.\n\nafter\n',
            '<ul>\n<li>\n<p>Outer.</p>\n</li>\n<li>\n<p>second</p>\n'
                '<ul>\n<li>\n<p>Kept.</p>\n</li>\n<li>',
          ),
          (
            '1. Outer.\n2. second\n\n   1. Kept.\n   2. $dropped\n\n'
                '      <b>\n\n      Inside.\n\nafter\n',
            '<ol>\n<li>\n<p>Outer.</p>\n</li>\n<li>\n<p>second</p>\n'
                '<ol>\n<li>\n<p>Kept.</p>\n</li>\n<li>',
          ),
        ]) {
          for (final MarkdownOptions options in <MarkdownOptions>[
            const MarkdownOptions(resolveHtml: true),
            const MarkdownOptions.github(),
            const MarkdownOptions.githubComment(),
          ]) {
            final String out = exported(source, options);
            expect(out, startsWith(html), reason: source);
            expect('Outer.'.allMatches(out), hasLength(1), reason: source);
          }
        }
        const String kept = '<p>Kept.</p>\n';
        final String nested =
            '> [!NOTE]\n> Outer.\n>\n> > [!TIP]\n> > Kept.\n> >\n'
            '> > $dropped\n> >\n> > <b>\n> >\n> > Inside.\n\nafter\n';
        for (final MarkdownOptions options in <MarkdownOptions>[
          const MarkdownOptions(resolveHtml: true),
          const MarkdownOptions.github().copyWith(
            alertPlacement: MarkdownAlertPlacement.anyDepth,
          ),
        ]) {
          expect(
            exported(nested, options),
            startsWith(
              '${alertStart('note', 'Note')}<p>Outer.</p>\n'
              '${alertStart('tip', 'Tip')}$kept',
            ),
          );
        }
        expect(
          exported(nested, const MarkdownOptions.github()),
          startsWith(
            '${alertStart('note', 'Note')}<p>Outer.</p>\n'
            '<blockquote>\n<p>[!TIP]\nKept.</p>\n',
          ),
        );
      }
    });

    // Mutation: as above (red: the element is closed before `hidden`, and
    // the tight item's text is in a paragraph).
    test('a list item exports an earlier closed raw element whole before an '
        'element left open after a dropped one', () {
      for (final (String open, String held) in <(String, String)>[
        (
          '<details>',
          '<details><summary>Details</summary>\n<p>hidden</p>\n</details>\n',
        ),
        ('<div>', '<div>\n<p>hidden</p>\n</div>\n'),
      ]) {
        final String close = open.replaceFirst('<', '</');
        for (final MarkdownOptions options in <MarkdownOptions>[
          const MarkdownOptions(resolveHtml: true),
          const MarkdownOptions.github(),
          const MarkdownOptions.githubComment(),
        ]) {
          final String loose =
              '- $open\n\n  hidden\n\n  $close\n\n  <center>\n\n  <b>\n\n'
              '  Inside.\n\nafter\n';
          expect(
            exported(loose, options),
            startsWith('<ul>\n<li>\n$held'),
            reason: loose,
          );
          final String inner =
              '- Outer.\n- second\n\n'
              '  - Kept.\n\n    $open\n\n    hidden\n\n    $close\n\n'
              '    <center>\n\n    <b>\n\n    Inside.\n\nafter\n';
          expect(
            exported(inner, options),
            startsWith(
              '<ul>\n<li>\n<p>Outer.</p>\n</li>\n<li>\n<p>second</p>\n'
              '<ul>\n<li>\n<p>Kept.</p>\n$held',
            ),
            reason: inner,
          );
          const String tight =
              '- kept\n  # Title\n  <center>\n  <b>\n\nafter\n\nInside.\n';
          expect(
            exported(tight, options),
            startsWith('<ul>\n<li>kept\n<h1'),
            reason: tight,
          );
        }
      }
    });

    // The parse form writes one line feed after a container's start tag,
    // which joins the text after it. Mutation: skip the first text only
    // where it is that line feed alone (red: a second line feed).
    test('an alert whose first text goes on past its start line feed writes '
        'that line feed once', () {
      const String body = '>\n> </li></ul>';
      const MarkdownOptions engine = MarkdownOptions(
        resolveHtml: true,
        htmlTagSet: MarkdownHtmlTagSet.engine,
      );
      String inside(String source, String start, String end) {
        final String html = const MarkdownEngine()
            .parse(source, options: engine)
            .toHtml();
        final int from = html.indexOf(start) + start.length;
        return html.substring(from, html.indexOf(end, from));
      }

      expect(
        inside('<i>\n\n> [!NOTE]\n$body', 'Note</p>\n', '</div>'),
        inside('<i>\n\n$body', '<blockquote>\n', '</blockquote>'),
      );
    });
  });
}
