// Atomic element tokens of the document stream: a closed Markdown block fed
// as one element token, processed as its outer start tag and then its outer
// end tag, builds the same tree and maps to the same fold layer as the same
// block fed as its full parse form, wherever the builder's four conditions
// allow the token. Random runs from a fixed seed list, and the cases each
// condition stands for.
import 'dart:math';

import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/html_block_parser.dart'
    show
        HtmlElement,
        HtmlNode,
        HtmlTagNames,
        HtmlText,
        HtmlTree,
        countAtomicBlockFeeds,
        htmlTagNameOf,
        markdownBlockOfHtmlElement;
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

({List<MarkdownBlockNode> blocks, HtmlRunIndex runIndex}) _fold(
  List<MarkdownBlockNode> layer,
  String source,
  MarkdownOptions options, {
  required bool atomic,
}) {
  int next = 0;
  return foldMarkdownLayer(
    layer,
    options: options,
    source: source,
    holdsRawHtml: (int i) => _holdsRawHtml(layer[i]),
    nextId: () => 'fold-${next++}',
    atomicFeeding: atomic,
  );
}

/// The shape of [tree]: each element by name, an element that stands for a
/// Markdown block whole as that block's id, and text as written.
String _shapeOf(HtmlTree tree) {
  final StringBuffer out = StringBuffer();
  final HtmlTagNames names = tree.names;
  void write(HtmlNode node) {
    if (node is HtmlText) {
      out.write(node.text);
      return;
    }
    if (node is! HtmlElement) {
      out.write('<!marker>');
      return;
    }
    final String name = htmlTagNameOf(node.tagId, names);
    final ({MarkdownBlockNode block, bool carrier})? part =
        markdownBlockOfHtmlElement(node);
    if (part != null && part.carrier) {
      out.write('<$name =${part.block.blockId}/>');
      return;
    }
    out.write('<$name${part == null ? '' : ' @${part.block.blockId}'}>');
    node.children.forEach(write);
    out.write('</$name>');
  }

  tree.root.children.forEach(write);
  return out.toString();
}

/// What feeding atomically and feeding as tokens must agree on for
/// [source] under [options].
void _expectAtomicEqualsTokens(String source, MarkdownOptions options) {
  final List<MarkdownBlockNode> layer = _markdownLayer(source, options);
  final ({List<MarkdownBlockNode> blocks, HtmlRunIndex runIndex}) atomic =
      _fold(layer, source, options, atomic: true);
  final ({List<MarkdownBlockNode> blocks, HtmlRunIndex runIndex}) tokens =
      _fold(layer, source, options, atomic: false);
  final List<HtmlFoldRun> atomicRuns = atomic.runIndex.runs;
  final List<HtmlFoldRun> tokenRuns = tokens.runIndex.runs;
  String rangesOf(List<HtmlFoldRun> runs) => <String>[
    for (final HtmlFoldRun run in runs)
      '${run.homePath} ${run.foldHomePath} '
          '${run.markdownStart}-${run.markdownEnd} '
          '${run.foldStart}-${run.foldEnd}',
  ].join('; ');
  expect(rangesOf(tokenRuns), rangesOf(atomicRuns), reason: source);
  for (int i = 0; i < atomicRuns.length; i++) {
    expect(
      _shapeOf(tokenRuns[i].tree),
      _shapeOf(atomicRuns[i].tree),
      reason: source,
    );
  }
  expect(tokens.blocks, atomic.blocks, reason: source);
}

/// The blocks the random runs are drawn from: raw elements left open, some
/// closed again, white space alone, and closed and open Markdown blocks.
const List<String> _parts = <String>[
  '<p><b>open',
  '<h2><em>open',
  '<em>',
  '<strong>',
  '<code>',
  '<b>',
  '<a href="https://example.com/u">',
  '<table>',
  '<select>',
  '<svg>',
  '<div>',
  '<span>\npending</span>',
  '<i>\n</i>',
  '</em>',
  '</b>',
  '</div>',
  '</table>',
  '</a>',
  '*a _b *c* d_ e*',
  '**a __b **c** d__ e**',
  '**s** and *e* and `c`',
  'plain words',
  'a [link](https://example.com/v) here',
  '## A heading',
  '```\ncode\n```',
  '---',
  '| h | i |\n|---|---|\n| c | d |',
  '- x\n- y',
  '1. one\n\n2. two',
  '> quoted *em*',
  '> <em>\n>\n> *a _b *c* d_ e*',
  '> <strong>\n>\n> **a __b **c** d__ e**',
  '<table>\n\n| h | i |\n|---|---|\n| c | d |',
  '<a href="https://example.com/x">\n\na [link](https://example.com/y) here',
  '- <b>x\n- y',
  'open <b>bold',
  'open <em>em',
  'open <a href="https://example.com/w">link',
];

const List<int> _seeds = <int>[
  1, 2, 3, 5, 8, 13, 21, 34, 55, 89, 144, 233, 377, 610, 987, 1597, //
  2584, 4181, 6765, 10946, 17711, 28657, 46368, 75025, 121393, 196418,
  317811, 514229, 832040, 1346269, 2178309, 3524578, 5702887, 9227465,
  14930352, 24157817, 39088169, 63245986, 102334155, 165580141,
  267914296, 433494437, 701408733, 1134903170, 1836311903, 4, 6, 7, 9, 10, //
  11, 12, 14, 15, 16, 17, 18, 19, 20, 22,
];

String _randomRun(int seed) {
  final Random random = Random(seed);
  final int count = 2 + random.nextInt(6);
  return <String>[
    for (int i = 0; i < count; i++) _parts[random.nextInt(_parts.length)],
  ].join('\n\n');
}

void main() {
  for (final ({String name, MarkdownOptions options}) preset in _presets) {
    final MarkdownOptions options = preset.options;
    group('${preset.name} atomic element tokens', () {
      test('random runs: feeding closed blocks atomically equals feeding '
          'every block as tokens', () {
        int atomicFeeds = 0;
        for (final int seed in _seeds) {
          final String source = '${_randomRun(seed)}\n';
          atomicFeeds += countAtomicBlockFeeds(
            () => _expectAtomicEqualsTokens(source, options),
          ).$2;
        }
        // The runs feed blocks atomically, not only as tokens.
        expect(atomicFeeds, greaterThanOrEqualTo(10));
      });

      // Each case stands for one condition: without it, the atomic token
      // builds another tree than the parse form.
      for (final ({String condition, String source}) entry
          in <({String condition, String source})>[
            (
              condition:
                  'in body, in cell or in caption: a paragraph under '
                  'an open <select>',
              source: '<select>\n\nx\n\nafter\n',
            ),
            (
              condition:
                  'every formatting entry on the stack: a <b> a '
                  'paragraph closed waits to be reconstructed',
              source: 'x <b>y\n\nz\n',
            ),
            (
              condition:
                  'every formatting entry on the stack after the block\'s '
                  'start tag: a <p> closing a raw <p> pops the <b> inside it',
              source: '<p><b>open\n\nz\n\n## h\n\n```\ncode\n```\n',
            ),
            (
              condition: 'no a entry: a link under an open <a>',
              source:
                  '<a href="https://example.com/u">\n\n'
                  'a [link](https://example.com/v) here\n\nafter\n',
            ),
            (
              condition:
                  'no em, strong or code entry: *a _b *c* d_ e* '
                  'under one outer raw <em>',
              source: '> <em>\n>\n> *a _b *c* d_ e*\n\nnext\n',
            ),
            (
              condition:
                  'no em, strong or code entry: **a __b **c** d__ e** '
                  'under one outer raw <strong>',
              source: '> <strong>\n>\n> **a __b **c** d__ e**\n\nnext\n',
            ),
            (
              condition:
                  'in body, in cell or in caption: a GFM table under an '
                  'open <table>',
              source: '<table>\n\n| h | i |\n|---|---|\n| c | d |\n',
            ),
            (
              condition:
                  'in body, in cell or in caption: a GFM table in an open '
                  '<td>',
              source:
                  '<table><tr><td>\n\n| h | i |\n|---|---|\n| c | d |\n'
                  '\nafter\n',
            ),
          ]) {
        test('${entry.condition}: the same tree either way', () {
          _expectAtomicEqualsTokens(entry.source, options);
        });
      }

      test('no foreign content: a paragraph after an open <svg> is fed as '
          'tokens, one after an open <b> as one token', () {
        int atomicFeedsOf(String source) {
          final List<MarkdownBlockNode> layer = _markdownLayer(source, options);
          return countAtomicBlockFeeds(
            () => _fold(layer, source, options, atomic: true),
          ).$2;
        }

        expect(atomicFeedsOf('<svg>\n\nx\n'), 0);
        expect(atomicFeedsOf('<b>\n\nx\n'), 1);
      });

      test('Noah\'s Ark evicts an outer <em> from the list of active '
          'formatting elements when the block after it nests three em '
          'elements', () {
        const String source = '> <em>\n>\n> *a _b *c* d_ e*\n\nnext\n';
        final List<MarkdownBlockNode> layer = _markdownLayer(source, options);
        final List<MarkdownBlockNode> blocks = _fold(
          layer,
          source,
          options,
          atomic: true,
        ).blocks;
        // Noah's Ark evicts the outer <em> while the block's own three are
        // pushed, so nothing reconstructs it around `next`.
        expect(blocks.last.toPlainText().trim(), 'next');
        expect(
          (blocks.last as ParagraphNode).children.whereType<EmphasisNode>(),
          isEmpty,
        );
      });
    });
  }
}
