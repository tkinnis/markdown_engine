// What the limits leave out and how the result says so: under maxBlocks
// the document is a prefix of the source and its omitted rest spans the
// remainder from the first line the budget left out; past the HTML depth
// bounds the HTML tree builder applies the past-limit rule, with skipped
// entries on the one ordered stack, their markers, and the entries removed
// together with their content; the HTML table, list and frontmatter limits
// count what they leave out on the node they cut, and each node lists those
// counts as its omissions.
//
// Each test names the mutation that fails it.
import 'dart:typed_data';

import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/ast.dart'
    show
        blockContentEqualsNoHash,
        createFrozenListNode,
        detailsDefaultSummaryLabel,
        rawAlignedAnchorId,
        rawPreResolvedHtmlFragment,
        rebindFrozenListNode,
        rebindFrozenTable,
        rebindMatchedBlock,
        resolveHtmlBlockFragmentTransient;
import 'package:markdown_engine/src/block_parser.dart'
    show
        IncrementalBlockConvergenceResult,
        Phase1Result,
        RawDefinitionList,
        ReusableNormalizedBlockParser,
        countLinesRecordedForRefusal,
        parseBlocksWithConvergence,
        parseNormalizedBlocks;
import 'package:markdown_engine/src/document.dart'
    show
        cachedResumableBoundaries,
        createFrozenDocument,
        documentTotalBlockCount,
        replaceDocumentBlocks;
import 'package:markdown_engine/src/html_block_parser.dart'
    show
        HtmlBuilderFacts,
        HtmlElement,
        HtmlNode,
        HtmlText,
        HtmlTokenProfile,
        HtmlTree,
        ResolvedHtmlFragment,
        buildHtmlTree,
        debugHtmlConversionSteps,
        debugHtmlFragmentParseCount,
        debugHtmlSkippedTagOf,
        debugResetHtmlConversionSteps,
        debugResetHtmlFragmentParseCount,
        htmlRestFollowsFragment,
        htmlTagNameOf,
        omissionsOfFragment,
        rebindResolvedHtmlFragmentIds,
        shiftResolvedHtmlFragment,
        withResolvedHtmlFragmentBlocks;
import 'package:markdown_engine/src/resumable_boundaries.dart'
    show ResumableBoundaryTable, boundaryRecordStride;
import 'package:markdown_engine/src/streaming.dart'
    show
        debugHasStopRest,
        debugResetStreamingCounters,
        debugStreamingRestartsAfterStop,
        debugStreamingStopRestUnits,
        debugStreamingTailParses;
import 'package:test/test.dart';

import 'support/html_tree_dump.dart';

/// The tree of [html] under [profile], with the builder row and tag filter
/// the view gives that profile ([gfmTagFilter] for the html5 one) and no
/// surface under the legacy profile.
HtmlTree _tree(
  String html, {
  required HtmlTokenProfile profile,
  MarkdownBudgets budgets = const MarkdownBudgets(),
  MarkdownGithubSurface surface = MarkdownGithubSurface.fileView,
  bool gfmTagFilter = true,
}) {
  final bool html5 = profile == HtmlTokenProfile.html5;
  return buildHtmlTree(
    html,
    profile: profile,
    gfmTagFilter: html5 && gfmTagFilter,
    facts: html5 ? HtmlBuilderFacts.github : HtmlBuilderFacts.legacy,
    budgets: budgets,
    surface: html5 ? surface : null,
    trackLines: true,
  );
}

const List<HtmlTokenProfile> _profiles = <HtmlTokenProfile>[
  HtmlTokenProfile.html5,
  HtmlTokenProfile.legacy,
];

String _open(String tag, int n) => '<$tag>' * n;
String _close(String tag, int n) => '</$tag>' * n;

/// The element [n] levels down [from], following the first child element
/// named [tag] at each level.
HtmlElement _nth(HtmlElement from, HtmlTree tree, String tag, int n) {
  HtmlElement at = from;
  for (int i = 0; i < n; i++) {
    at = at.children.whereType<HtmlElement>().firstWhere(
      (HtmlElement e) => htmlTagNameOf(e.tagId, tree.names) == tag,
    );
  }
  return at;
}

/// [element]'s children, one entry each: `<tag>` for an element, `"text"`
/// for a text, `[<tag>]` and `[</tag>]` for markers.
List<String> _kids(HtmlElement element, HtmlTree tree) => <String>[
  for (final HtmlNode node in element.children)
    switch (node) {
      HtmlElement() => '<${htmlTagNameOf(node.tagId, tree.names)}>',
      HtmlText() => '"${node.text}"',
      _ => () {
        final marker = debugHtmlSkippedTagOf(node)!;
        final String name = htmlTagNameOf(marker.tagId, tree.names);
        return marker.isEnd ? '[</$name>]' : '[<$name>]';
      }(),
    },
];

/// Every text of [tree] in document order, joined by single spaces.
String _words(HtmlTree tree) {
  final List<String> texts = <String>[];
  void walk(HtmlElement element) {
    for (final HtmlNode node in element.children) {
      if (node is HtmlText) {
        texts.add(node.text);
      } else if (node is HtmlElement) {
        walk(node);
      }
    }
  }

  walk(tree.root);
  return texts
      .join(' ')
      .split(RegExp(r'\s+'))
      .where((String w) {
        return w.isNotEmpty;
      })
      .join(' ');
}

/// The elements whose children hold a marker with no partner: a start
/// marker no later end marker of its tag in the same children closes, or
/// an end marker that closes no start marker there.
List<String> _unbalanced(HtmlTree tree) {
  final List<String> problems = <String>[];
  void walk(HtmlElement element) {
    final List<int> open = <int>[];
    for (final HtmlNode node in element.children) {
      final marker = debugHtmlSkippedTagOf(node);
      if (marker != null) {
        if (!marker.isEnd) {
          open.add(marker.tagId);
        } else if (open.isEmpty || open.removeLast() != marker.tagId) {
          problems.add(
            'stray </${htmlTagNameOf(marker.tagId, tree.names)}> in '
            '<${htmlTagNameOf(element.tagId, tree.names)}>',
          );
        }
      } else if (node is HtmlElement) {
        walk(node);
      }
    }
    for (final int tagId in open) {
      problems.add(
        'unclosed <${htmlTagNameOf(tagId, tree.names)}> in '
        '<${htmlTagNameOf(element.tagId, tree.names)}>',
      );
    }
  }

  walk(tree.root);
  return problems;
}

/// The literal offsets of [node], a marker.
(int, int) _span(HtmlNode node) {
  final marker = debugHtmlSkippedTagOf(node)!;
  return (marker.literalStart, marker.literalEnd);
}

/// Whether some text of [tree] holds [word].
bool _holds(HtmlTree tree, String word) => _words(tree).contains(word);

MarkdownEngine _engine(int maxBlocks) => MarkdownEngine(
  defaultOptions: MarkdownOptions(
    budgets: MarkdownBudgets(maxBlocks: maxBlocks),
  ),
);

String _rendered(MarkdownDocument doc) =>
    doc.toPlainText(style: MarkdownTextStyle.rendered);

/// The source line number (1-based) that starts at normalized offset
/// [offset] of [normalized].
int _lineAt(String normalized, int offset) =>
    '\n'.allMatches(normalized.substring(0, offset)).length + 1;

/// The normalized text of [source]: CRLF and lone CR read as LF.
String _normalized(String source) =>
    source.replaceAll('\r\n', '\n').replaceAll('\r', '\n');

/// The line of the last character of [normalized]: the end line of a span
/// that reaches its end.
int _endLineOf(String normalized) {
  final int newlines = '\n'.allMatches(normalized).length;
  return normalized.endsWith('\n') ? newlines : newlines + 1;
}

/// The block children of [block], list items included, in document order.
List<MarkdownBlockNode> _childBlocks(MarkdownBlockNode block) =>
    switch (block) {
      BlockQuoteNode() => block.children,
      AlertNode() => block.children,
      ListNode() => block.items,
      ListItemNode() => block.children,
      DetailsBlockNode() => block.children,
      AlignedBlockNode() => block.children,
      FigureBlockNode() => block.children,
      FootnoteDefinitionNode() => block.children,
      FootnoteSectionNode() => block.definitions,
      DefinitionListNode() => <MarkdownBlockNode>[
        for (final DefinitionGroup group in block.groups)
          for (final List<MarkdownBlockNode> body in group.definitions) ...body,
      ],
      _ => const <MarkdownBlockNode>[],
    };

/// One line per block of [blocks], nested blocks after their container:
/// its depth, type, id and span.
List<String> _blockTree(List<MarkdownBlockNode> blocks) {
  final List<String> out = <String>[];
  void walk(List<MarkdownBlockNode> list, int depth) {
    for (final MarkdownBlockNode block in list) {
      final SourceSpan s = block.span;
      out.add(
        '$depth ${block.runtimeType} ${block.blockId} '
        '${s.startOffset}..${s.endOffset} L${s.startLine}..L${s.endLine}',
      );
      walk(_childBlocks(block), depth + 1);
    }
  }

  walk(blocks, 0);
  return out;
}

/// The boundary records of [doc] that start before [limit], each as its
/// offset, line and the blocks opened before it.
List<(int, int, int)> _recordsBefore(MarkdownDocument doc, int limit) {
  final ResumableBoundaryTable? table = cachedResumableBoundaries(doc);
  return <(int, int, int)>[
    if (table != null)
      for (int q = 0; q < table.length; q++)
        if (table.offsetAt(q) < limit)
          (table.offsetAt(q), table.lineAt(q), table.blocksBeforeAt(q)),
  ];
}

/// Expects [doc] to be the parse of its raw source cut where its omitted
/// rest starts: the same blocks, ids and spans at every depth, the same
/// HTML and rendered text with the one document notice after them, the
/// same count of blocks opened and the same boundary records, with none at
/// or after the rest. No kept block reaches the rest.
///
/// A [streamed] document numbers its blocks as the stream settled them
/// and keeps no block count or boundary records, so the cut parse takes
/// its ids through `reconcileBlockIds` and those two are not compared.
void _expectPrefixOracle(
  MarkdownEngine engine,
  MarkdownDocument doc, {
  bool streamed = false,
  String why = '',
}) {
  final SourceSpan rest = doc.omittedRest!;
  final String prefix = doc.source.substring(
    0,
    doc.sourceOffsetOf(rest.startOffset),
  );
  final MarkdownDocument parsed = engine.parse(prefix);
  final MarkdownDocument cut = streamed
      ? reconcileBlockIds(doc, parsed)
      : parsed;
  final String reason =
      '${why}the document is the parse of the source before its rest';
  expect(_blockTree(doc.blocks), _blockTree(cut.blocks), reason: reason);
  const String notice = '\u2026 the rest of the document is omitted';
  expect(
    doc.toHtml(),
    '${cut.toHtml()}<p class="markdown-omitted">$notice</p>\n',
    reason: reason,
  );
  final String cutText = _rendered(cut);
  expect(
    _rendered(doc),
    cutText.isEmpty ? notice : '$cutText\n\n$notice',
    reason: reason,
  );
  if (!streamed) {
    expect(
      documentTotalBlockCount(doc),
      documentTotalBlockCount(cut),
      reason: reason,
    );
    expect(
      _recordsBefore(doc, doc.source.length + 1),
      _recordsBefore(cut, rest.startOffset),
      reason: reason,
    );
  }
  for (final String line in _blockTree(doc.blocks)) {
    final int end = int.parse(RegExp(r'\.\.(\d+) L').firstMatch(line)![1]!);
    expect(end, lessThanOrEqualTo(rest.startOffset), reason: line);
  }
}

/// Expects [doc]'s omitted rest to start at normalized [offset] on [line]
/// and to end at the end of the normalized source.
void _expectRest(
  MarkdownDocument doc, {
  required int offset,
  required int line,
}) {
  final String norm = _normalized(doc.source);
  expect(
    doc.omittedRest,
    SourceSpan(
      startOffset: offset,
      endOffset: norm.length,
      startLine: line,
      endLine: _endLineOf(norm),
    ),
  );
}

/// One line-loop case: [source] under `maxBlocks: [maxBlocks]`, its rest
/// starting at the line that begins with [restLine].
final class _Case {
  const _Case(this.name, this.source, this.maxBlocks, this.restLine);

  final String name;
  final String source;
  final int maxBlocks;
  final String restLine;
}

// Each refusal-site case refuses inside an open container (or, for the
// list, two blocks at one slot left), so the loop never stops on the block
// count before the refused line. Recording the line where the loop stops
// instead of the refused line moves every start one line or more on.
const List<_Case> _siteCases = <_Case>[
  _Case('block quote', '> a\n> > b\n> c\n\nafter\n', 2, '> > b'),
  _Case('ATX heading', '> a\n> # H\n\nafter\n', 2, '> # H'),
  _Case('indented code', '> a\n>\n>     code\n\nafter\n', 2, '>     code'),
  _Case('paragraph', '> a\n>\n> b\n\nafter\n', 2, '> b'),
  _Case('fenced code', '> a\n> ```\n> x\n> ```\n\nafter\n', 2, '> ```'),
  _Case('footnote definition', '> a\n> [^1]: note\n\nafter\n', 2, '> [^1]'),
  _Case('thematic break', '> a\n> ***\n\nafter\n', 2, '> ***'),
  _Case(
    'list (two blocks, one slot left)',
    'p1\n- a\n- b\n\nafter\n',
    2,
    '- a',
  ),
  _Case(
    'setext heading text refused as a paragraph',
    '> a\n>\n> Title\n> =====\n\nafter\n',
    2,
    '> Title',
  ),
  _Case('HTML block', '> a\n> <div>\n> x\n> </div>\n\nafter\n', 2, '> <div>'),
  _Case('display math', '> a\n>\n> \$\$\n> x\n> \$\$\n\nafter\n', 2, '> \$\$'),
];

// A refused line drops whatever it opened before the refusal and leaves
// the containers it continued as they were before it. Mutation: keep the
// blocks the refused line opened, or the ends it gave the containers it
// continued, or the block count and ids it took (the definition pass then
// refuses the list, or numbers it past the parse of the source before the
// line); each case's block tree or HTML reddens against that parse.
const List<_Case> _droppedLineCases = <_Case>[
  _Case('a quote the refused line opened', 'p\n> # h\n\nafter\n', 2, '> # h'),
  _Case('a list the refused line opened', 'p\n- x\n\nafter\n', 3, '- x'),
  _Case(
    'a footnote definition the refused line opened',
    'p[^1]\n\n[^1]: > # h\n\nafter\n',
    3,
    '[^1]: >',
  ),
  _Case(
    'a lazy line before the refused line',
    '> a\nb\n> # h\n\nafter\n',
    2,
    '> # h',
  ),
  _Case(
    'a list item the refused line added to its list',
    '- a\n\n- > # h\n\nafter\n',
    5,
    '- > # h',
  ),
  _Case(
    'a quote the refused line opened after a blank line in an item',
    '- a\n\n  > # h\n\nafter\n',
    4,
    '  > # h',
  ),
  _Case(
    'a definition list before the refused line',
    'Term\n: d1\n: d2\n\n> # h\n\nafter\n',
    2,
    '> # h',
  ),
  _Case(
    'a list item continued past a blank line',
    '- a\n\n  b\n\n  c\n\nafter\n',
    3,
    '  b',
  ),
];

// The sources of the line-loop, table-split, frontmatter, top-level slot
// and definition-list cases above that are not in [_siteCases] or
// [_droppedLineCases], each with its `maxBlocks`, streamed by the
// streaming group below.
const List<(String, int)> _streamedSources = <(String, int)>[
  ('# H\n\np1\n\np2\n\np3\n', 3),
  ('> q1\n>\n> q2\n>\n> q3\n\nafter\n', 3),
  ('# H\n\np1\n\np2\n\n\n \t\n', 3),
  ('# H\n\np1\n\np2\n\n\n  x\n', 3),
  ('# H\r\n\r\np1\r\n\r\np2\r\n\r\np3\r\n', 3),
  ('\uFEFF# H\n\np1\n\np2\n\np3\n', 3),
  ('\uFEFF# H\r\n\r\np1\r\n\r\np2\r\n\r\np3', 3),
  ('a\n\nx\n| h |\n|---|\n| c |\n\nmore\n', 2),
  ('---\na: 1\n---\n# H\n', 0),
  ('\uFEFF---\na: 1\n---\n# H\n', 0),
  ('---\na: 1\n---\n# H\n\np1\n', 2),
  ('Term\n: def1\n: def2\n\nafter\n', 2),
  ('Term\n: def1\n: def2\n\nafter\n\nmore\n', 3),
  ('Term\n: def1\n\n: def2\n: def3\n\n    code\n\n: def4\n', 3),
  ('Term\n: def1\n\n: def2\n: def3\n\n    code\n\n: def4\n', 4),
  ('Term\n: def1\n    > q\n: def2\n', 3),
  ('Term\n: > q\n: def2\n', 2),
  ('Term\n: ABBR\n: def2\n\n*[OTHER]: x\n', 2),
  ('Term\n: def1\n\n    code\n', 2),
  ('Term\n: def1\n\n    a\n\n    b\n', 2),
  ('Term\n: def1\n\n    a\n\n    b\n\nafter\n', 2),
  ('Term\n: def1\n\n    > # h\n\nafter\n', 2),
  ('Term\n: def1\n\n    a\n    > # h\n\nafter\n', 3),
  ('Term\n: def1\n\n  : def2\n  : def3\n\nafter\n', 2),
  ('[r]: /u\nTerm\n: def1\n: def2\n\nafter\n', 2),
  ('Term\n: def1\n*[ABBR]: Full\n: def2\n\nafter\n', 2),
  ('Term\n: d\n*[A]: T\n    - s\n', 1),
  ('Term\n: d\n*[A]: T\n    - s\n\nafter\n', 2),
  ('<details>\n\nTerm\n: def1\n: def2\n\n</details>\n', 3),
  ('Term\n: > # h\n\nafter\n', 1),
  ('Term\n: d1\n: > # h\n', 2),
  ('Term\n: d1\n\n[x]: /u\n: > # h\n', 2),
  ('T1\n: a\n\nT2\n: b\n: c\n\nafter\n', 3),
  ('T1\n: a\n\np\n\nT2\n: b\n: c\n\nafter\n', 4),
  ('T1\n:\n\np\n\nT2\n: b\n: c\n\nafter\n\nmore\n', 4),
  ('---\na: 1\n---\nTerm\n: d\n\np1\n', 2),
  ('Term\n: [x] [^1] ABBR\n: def2\n\n[x]: /u\n\n[^1]: n\n\n*[ABBR]: Full\n', 5),
  ('*[ABBR]: One\n\nTerm\n: ABBR\n: def2\n\n*[ABBR]: Two\n', 3),
];

/// [source] cut into chunks of one character each.
List<String> _byCharacter(String source) => <String>[
  for (int i = 0; i < source.length; i++) source[i],
];

/// [source] cut after each line feed.
List<String> _byLine(String source) => <String>[
  for (final Match m in RegExp(r'[^\n]*\n|[^\n]+$').allMatches(source)) m[0]!,
];

/// Expects [doc], published by a stream over [source], to equal the full
/// parse of [source] under [engine]: the whole document once the stream's
/// block ids are given to that parse, its omitted rest (start and end,
/// offsets and lines) and its JSON for it, and its HTML; a document with
/// a rest is also the parse of the source before it.
void _expectStreamedEqualsFull(
  MarkdownEngine engine,
  MarkdownDocument doc,
  String source,
  String why,
) {
  final MarkdownDocument full = engine.parse(source);
  expect(doc.source, source, reason: why);
  expect(doc.omittedRest, full.omittedRest, reason: why);
  expect(
    doc.toJson()['omittedRest'],
    full.toJson()['omittedRest'],
    reason: why,
  );
  expect(doc.toHtml(), full.toHtml(), reason: why);
  expect(doc == reconcileBlockIds(doc, full), isTrue, reason: why);
  if (full.omittedRest != null) {
    _expectPrefixOracle(engine, doc, streamed: true, why: '$why: ');
  }
}

/// Streams [chunks] under [engine], expecting every published document
/// and the finished one to equal the full parse of the buffer.
void _expectStreamEqualsFull(
  MarkdownEngine engine,
  List<String> chunks,
  String why,
) {
  final StreamingMarkdownController c = StreamingMarkdownController(
    engine: engine,
  );
  for (int i = 0; i < chunks.length; i++) {
    c.append(chunks[i]);
    _expectStreamedEqualsFull(engine, c.currentDocument, c.buffer, '$why #$i');
  }
  _expectStreamedEqualsFull(engine, c.finish(), c.buffer, '$why finish');
}

// X past a bound, whichever way the element model classes it: inside
// `<div><div><b><i>` under block and inline bounds of 1, and after 32 `div`s
// and 64 `<b>` at the defaults.
String _small(String x) => '<div><div><b><i>$x</i></b></div></div><p>after</p>';
String _deep(String x) =>
    '${_open('div', 32)}${_open('b', 64)}$x'
    '${_close('b', 64)}${_close('div', 32)}<p>after</p>';
final List<(String, MarkdownBudgets, String Function(String))> _places =
    <(String, MarkdownBudgets, String Function(String))>[
      (
        'bounds of 1',
        const MarkdownBudgets(maxHtmlBlockDepth: 1, maxHtmlInlineDepth: 1),
        _small,
      ),
      ('the defaults', const MarkdownBudgets(), _deep),
    ];

/// The two readings every output case runs under: `resolveHtml` off, where
/// a `div` is transparent, and GitHub's file view, where each kept `div` is
/// an [AlignedBlockNode].
const List<(String, MarkdownOptions)> _readings = <(String, MarkdownOptions)>[
  ('resolveHtml off', MarkdownOptions()),
  ('github', MarkdownOptions.github()),
];

/// [options] with [budgets] in place of its own.
MarkdownOptions _withBudgets(
  MarkdownOptions options,
  MarkdownBudgets budgets,
) => options.copyWith(budgets: budgets);

/// The parse of [html] (one HTML block) under [options].
MarkdownDocument _parseHtml(String html, MarkdownOptions options) =>
    const MarkdownEngine().parse('$html\n', options: options);

/// The blocks [doc]'s one HTML block resolves to.
List<MarkdownBlockNode> _resolvedOf(MarkdownDocument doc) =>
    (doc.blocks.single as HtmlBlockNode).resolvedBlocks;

/// The rendered text of [doc]'s one HTML block.
String _blockText(MarkdownDocument doc) =>
    doc.renderedTextOf(doc.blocks.single).text;

/// The blocks inside [levels] nested [T] blocks from [blocks], each the
/// only block of its list.
List<MarkdownBlockNode> _inside<T extends MarkdownBlockNode>(
  List<MarkdownBlockNode> blocks,
  int levels, {
  required String reason,
}) {
  List<MarkdownBlockNode> at = blocks;
  for (int i = 0; i < levels; i++) {
    expect(at, hasLength(1), reason: '$reason: level ${i + 1}');
    expect(at.single, isA<T>(), reason: '$reason: level ${i + 1}');
    at = _childBlocks(at.single);
  }
  return at;
}

/// [doc]'s blocks with each raw HTML block's resolved blocks in its place.
List<MarkdownBlockNode> _convertedBlocks(MarkdownDocument doc) =>
    <MarkdownBlockNode>[
      for (final MarkdownBlockNode block in doc.blocks)
        if (block is HtmlBlockNode) ...block.resolvedBlocks else block,
    ];

/// [blocks] and every block inside them, in tree order.
List<MarkdownBlockNode> _descendants(List<MarkdownBlockNode> blocks) =>
    <MarkdownBlockNode>[
      for (final MarkdownBlockNode block in blocks) ...<MarkdownBlockNode>[
        block,
        ..._descendants(_childBlocks(block)),
      ],
    ];

/// The anchor ids [blocks] hold in tree order: an aligned block's own, and
/// each anchor inline directly inside a paragraph.
List<String> _anchorIds(List<MarkdownBlockNode> blocks) => <String>[
  for (final MarkdownBlockNode block in _descendants(blocks))
    if (block is AlignedBlockNode && rawAlignedAnchorId(block) != null)
      rawAlignedAnchorId(block)!
    else if (block is ParagraphNode)
      for (final MarkdownInlineNode inline in block.children)
        if (inline is AnchorInlineNode) inline.id,
];

/// The rendered plain text of the whole of [doc].
String _allText(MarkdownDocument doc) =>
    doc.toPlainText(style: MarkdownTextStyle.rendered);

/// The elements HTML writes with a start tag alone.
const Set<String> _voidElements = <String>{
  'area',
  'base',
  'br',
  'col',
  'embed',
  'hr',
  'img',
  'input',
  'link',
  'meta',
  'source',
  'track',
  'wbr',
};

/// Where [html], an export, fails to nest: an end tag that closes no open
/// start tag, an end tag that closes a start tag other than the innermost
/// open one (a start tag closed outside its parent), and a start tag still
/// open at the end. Empty when every start tag closes inside its parent.
List<String> _nestingErrors(String html) {
  final List<String> problems = <String>[];
  final List<String> open = <String>[];
  for (final RegExpMatch tag in RegExp(
    r'<(/?)([A-Za-z][A-Za-z0-9-]*)[^>]*>',
  ).allMatches(html)) {
    final String name = tag[2]!.toLowerCase();
    if (_voidElements.contains(name)) {
      continue;
    }
    if (tag[1]!.isEmpty) {
      open.add(name);
    } else if (open.isEmpty) {
      problems.add('</$name> at ${tag.start} closes nothing');
    } else if (open.last != name) {
      problems.add('</$name> at ${tag.start} closes <${open.last}>');
      open.removeLast();
    } else {
      open.removeLast();
    }
  }
  for (final String name in open) {
    problems.add('<$name> never closes');
  }
  return problems;
}

/// The texts of [inlines], each `**text**` where a [StrongNode] holds it.
List<String> _styledTexts(List<MarkdownInlineNode> inlines) => <String>[
  for (final MarkdownInlineNode inline in inlines)
    inline is StrongNode ? '**${inline.toPlainText()}**' : inline.toPlainText(),
];

void main() {
  group('past-limit rule, tree', () {
    // An outer real `<ul><li>` opened inside 30 `div`s fills the block
    // bound, so everything inside the outer item is past it.
    final String outer = '${_open('div', 30)}<ul><li>';
    const String outerEnd = '</li><li>outer2</li></ul>';

    // Mutations: per-name unordered counts in place of the ordered stack,
    // which find a skipped entry of the tag whatever stands between (red:
    // the outer list gains an item); a close rule that ignores skipped
    // entries (red: the inner `<li>` closes the outer real `li`).
    test('skipped lists close in order inside a real item', () {
      for (final HtmlTokenProfile profile in _profiles) {
        for (final (String inner, List<String> markers)
            in <(String, List<String>)>[
              (
                '<ul><li>a<li>b</ul>',
                <String>[
                  '[<ul>]',
                  '[<li>]',
                  '"a"',
                  '[</li>]',
                  '[<li>]',
                  '"b"',
                  '[</li>]',
                  '[</ul>]',
                ],
              ),
              (
                '<ul><li>a<ul><li>b</li></ul></li></ul>',
                <String>[
                  '[<ul>]',
                  '[<li>]',
                  '"a"',
                  '[<ul>]',
                  '[<li>]',
                  '"b"',
                  '[</li>]',
                  '[</ul>]',
                  '[</li>]',
                  '[</ul>]',
                ],
              ),
            ]) {
          final HtmlTree tree = _tree(
            '$outer$inner$outerEnd${_close('div', 30)}',
            profile: profile,
          );
          final HtmlElement ul = _nth(
            _nth(tree.root, tree, 'div', 30),
            tree,
            'ul',
            1,
          );
          expect(_kids(ul, tree), <String>['<li>', '<li>'], reason: inner);
          final HtmlElement first = _nth(ul, tree, 'li', 1);
          expect(_kids(first, tree), markers, reason: inner);
          expect(_words(tree), contains('a b outer2'), reason: inner);
          expect(_unbalanced(tree), isEmpty, reason: inner);
        }
      }
    });

    // Mutation: clear skipped entries only at the fragment end (red: the
    // skipped `div`s and `td` stay open across the `<tr>`, so `x` follows
    // the first cell's markers and the end markers come after it).
    test('a <tr> after deep content in a cell closes the cell', () {
      for (final HtmlTokenProfile profile in _profiles) {
        // The table and its parts past the bound, inside the outer item.
        final HtmlTree skipped = _tree(
          '$outer<table><tr><td>${_open('div', 32)}<tr><td>x</table>'
          '$outerEnd${_close('div', 30)}',
          profile: profile,
        );
        final HtmlElement item = _nth(
          _nth(_nth(skipped.root, skipped, 'div', 30), skipped, 'ul', 1),
          skipped,
          'li',
          1,
        );
        expect(_kids(item, skipped), <String>[
          '[<table>]',
          '[<tr>]',
          '[<td>]',
          ...List<String>.filled(32, '[<div>]'),
          ...List<String>.filled(32, '[</div>]'),
          '[</td>]',
          '[</tr>]',
          '[<tr>]',
          '[<td>]',
          '"x"',
          '[</td>]',
          '[</tr>]',
          '[</table>]',
        ]);
        expect(_unbalanced(skipped), isEmpty);

        // A real table whose cell holds 28 real and 4 skipped `div`s: the
        // `<tr>` closes the skipped entries, then the cell, and `x` is in a
        // new real row.
        final HtmlTree real = _tree(
          '<table><tr><td>${_open('div', 32)}<tr><td>x</table>',
          profile: profile,
        );
        final HtmlElement body = _nth(
          _nth(real.root, real, 'table', 1),
          real,
          'tbody',
          1,
        );
        expect(_kids(body, real), <String>['<tr>', '<tr>']);
        final HtmlElement cell = _nth(_nth(body, real, 'tr', 1), real, 'td', 1);
        expect(_kids(_nth(cell, real, 'div', 28), real), <String>[
          ...List<String>.filled(4, '[<div>]'),
          ...List<String>.filled(4, '[</div>]'),
        ]);
        final HtmlElement second = body.children[1] as HtmlElement;
        expect(_kids(_nth(second, real, 'td', 1), real), <String>['"x"']);
        expect(_unbalanced(real), isEmpty);
      }
    });

    // Mutations: push the skipped entry above the open phrasing element
    // (red: the adoption agency pops it, `</div>` closes the 32nd `div` and
    // `z` lands one level up); reconstruct no formatting element above the
    // skipped entry (red: `x` is not in a `b`).
    test('a real <b> before a skipped <div>', () {
      for (final HtmlTokenProfile profile in _profiles) {
        final HtmlTree tree = _tree(
          '${_open('div', 32)}<b><div>x</b>y</div>z${_close('div', 32)}',
          profile: profile,
        );
        final HtmlElement deep = _nth(tree.root, tree, 'div', 32);
        expect(_kids(deep, tree), <String>[
          '<b>',
          '[<div>]',
          '<b>',
          '"y"',
          '[</div>]',
          '"z"',
        ]);
        expect(_kids(deep.children[0] as HtmlElement, tree), isEmpty);
        expect(_kids(deep.children[2] as HtmlElement, tree), <String>['"x"']);
        expect(_words(tree), 'x y z');
        expect(_unbalanced(tree), isEmpty);
      }
    });

    // Mutation: push the skipped entry above the open phrasing element
    // (red: the markers land in the `span`).
    test('a real <span dir="rtl"> before a skipped <div>', () {
      for (final HtmlTokenProfile profile in _profiles) {
        final HtmlTree tree = _tree(
          '${_open('div', 32)}<span dir="rtl"><div>x</div>y</span>'
          '${_close('div', 32)}',
          profile: profile,
        );
        final HtmlElement deep = _nth(tree.root, tree, 'div', 32);
        expect(_kids(deep, tree), <String>[
          '<span>',
          '[<div>]',
          '"x"',
          '[</div>]',
          '"y"',
        ]);
        expect(_kids(deep.children.first as HtmlElement, tree), isEmpty);
        expect(_words(tree), 'x y');
        expect(_unbalanced(tree), isEmpty);
      }
    });

    // Mutations: pop only real phrasing elements before a skipped block tag
    // (red: the skipped `span` stays above the 64th `b` and the `div`'s
    // markers land inside it); pop a skipped entry without its end marker
    // (red: the `span`'s start marker has no partner); write a marker for
    // an end tag that matches no open entry (red: a stray `</span>`).
    test('a skipped <span> before a skipped <div> at both bounds', () {
      for (final HtmlTokenProfile profile in _profiles) {
        final String html =
            '${_open('div', 32)}${_open('b', 64)}'
            '<span><div>x</div>y</span>z'
            '${_close('b', 64)}${_close('div', 32)}';
        final HtmlTree tree = _tree(html, profile: profile);
        final HtmlElement deep = _nth(tree.root, tree, 'div', 32);
        expect(_kids(deep, tree), <String>[
          '<b>',
          '[<div>]',
          '<b>',
          '[</div>]',
          '<b>',
        ]);
        final HtmlElement first = _nth(deep, tree, 'b', 64);
        expect(_kids(first, tree), <String>['[<span>]', '[</span>]']);
        final int divAt = html.indexOf('<span><div>') + '<span>'.length;
        expect(_span(first.children.last), (divAt, divAt));
        // The `b`s reconstructed above the skipped `div` and after it: the
        // list of active formatting elements holds three entries of one tag
        // with the same attributes (Noah's Ark), so three are rebuilt.
        HtmlElement chain(int child) {
          HtmlElement at = deep.children[child] as HtmlElement;
          for (int i = 1; i < 3; i++) {
            expect(_kids(at, tree), <String>['<b>']);
            at = at.children.single as HtmlElement;
          }
          return at;
        }

        expect(_kids(chain(2), tree), <String>['"x"']);
        expect(_kids(chain(4), tree), <String>['"yz"']);
        expect(_words(tree), 'x yz');
        expect(_unbalanced(tree), isEmpty);
      }
    });

    // The adoption agency's common ancestor is the skipped entry below a
    // formatting element reconstructed above it: the furthest block goes
    // where the entry's content goes. Mutation: append the furthest block
    // to the skipped entry itself (red: the `p`, `y` and `z` leave the
    // tree).
    test('a furthest block moves out to where a skipped entry\'s content '
        'goes', () {
      for (final HtmlTokenProfile profile in _profiles) {
        final HtmlTree tree = _tree(
          '${_open('div', 32)}<b><div>x<p>y</b>z</p></div>${_close('div', 32)}',
          profile: profile,
        );
        final HtmlElement deep = _nth(tree.root, tree, 'div', 32);
        expect(_kids(deep, tree), <String>[
          '<b>',
          '[<div>]',
          '<b>',
          '<p>',
          '[</div>]',
        ]);
        final HtmlElement p = deep.children[3] as HtmlElement;
        expect(_kids(p, tree), <String>['<b>', '"z"']);
        expect(_kids(p.children.first as HtmlElement, tree), <String>['"y"']);
        expect(_words(tree), 'x y z');
        expect(_unbalanced(tree), isEmpty);
      }
    });

    // Mutations: as the case before; every phrasing element is skipped
    // here.
    test('an inline bound of 0 skips every phrasing element', () {
      for (final HtmlTokenProfile profile in _profiles) {
        final HtmlTree tree = _tree(
          '${_open('div', 32)}<span><div>x</div>y</span>${_close('div', 32)}',
          profile: profile,
          budgets: const MarkdownBudgets(maxHtmlInlineDepth: 0),
        );
        expect(_kids(_nth(tree.root, tree, 'div', 32), tree), <String>[
          '[<span>]',
          '[</span>]',
          '[<div>]',
          '"x"',
          '[</div>]',
          '"y"',
        ]);
        expect(_unbalanced(tree), isEmpty);
      }
    });

    // Under the legacy profile `/>` makes an element that is not void hold
    // nothing, and a skipped entry in its place as well, wherever the bound
    // falls; under the html5 profile the `/>` is ignored. Mutation: close a
    // skipped entry written with `/>` only where "in body" inserts it,
    // which no start tag inside a skipped region reaches (red: inside the
    // skipped `section` the `div`'s markers enclose `x`).
    test('a skipped entry written with /> holds nothing under the legacy '
        'profile', () {
      const MarkdownBudgets one = MarkdownBudgets(maxHtmlBlockDepth: 1);
      for (final HtmlTokenProfile profile in _profiles) {
        final bool legacy = profile == HtmlTokenProfile.legacy;
        const String html = '<div><section><div/>x</section></div>';
        final HtmlTree tree = _tree(html, profile: profile, budgets: one);
        final HtmlElement div = _nth(tree.root, tree, 'div', 1);
        expect(
          _kids(div, tree),
          legacy
              ? <String>[
                  '[<section>]',
                  '[<div>]',
                  '[</div>]',
                  '"x"',
                  '[</section>]',
                ]
              : <String>[
                  '[<section>]',
                  '[<div>]',
                  '"x"',
                  '[</div>]',
                  '[</section>]',
                ],
          reason: '$profile',
        );
        if (legacy) {
          final int end = html.indexOf('x');
          expect(_span(div.children[2]), (end, end));
        }
        expect(_unbalanced(tree), isEmpty, reason: '$profile');

        // The same tag at the first skipped level, and inside the bound.
        final HtmlTree first = _tree(
          '<div><div/>x</div>',
          profile: profile,
          budgets: one,
        );
        expect(
          _kids(_nth(first.root, first, 'div', 1), first),
          legacy
              ? <String>['[<div>]', '[</div>]', '"x"']
              : <String>['[<div>]', '"x"', '[</div>]'],
          reason: '$profile',
        );
        final HtmlTree inside = _tree('<div><div/>x</div>', profile: profile);
        expect(
          _kids(_nth(inside.root, inside, 'div', 1), inside),
          legacy ? <String>['<div>', '"x"'] : <String>['<div>'],
          reason: '$profile',
        );
      }
    });

    // An SVG `foreignObject` past the inline bound bounds scope as its
    // element would: the `<div>` at it closes no `p` below the `svg`, and
    // opens where the entry's content goes. Under the legacy profile the
    // tokenizer drops the `svg` with its content. Mutation: let no skipped
    // SVG or MathML entry bound a scope (red: the `<div>` closes the `p`
    // and the `div` leaves the `svg`).
    test('a skipped SVG scope boundary bounds scope', () {
      // 63 `b`s leave the inline bound room for the `svg` alone.
      final String html =
          '<p>${_open('b', 63)}'
          '<svg><foreignObject><div>x</div></foreignObject></svg>y</p>';
      for (final HtmlTokenProfile profile in _profiles) {
        final HtmlTree tree = _tree(html, profile: profile);
        expect(_kids(tree.root, tree), <String>['<p>']);
        final HtmlElement b63 = _nth(
          _nth(tree.root, tree, 'p', 1),
          tree,
          'b',
          63,
        );
        if (profile == HtmlTokenProfile.legacy) {
          expect(_kids(b63, tree), <String>['"y"']);
          continue;
        }
        expect(_kids(b63, tree), <String>['<svg>', '"y"']);
        final HtmlElement svg = b63.children.first as HtmlElement;
        expect(_kids(svg, tree), <String>[
          '[<foreignObject>]',
          '<div>',
          '[</foreignObject>]',
        ]);
        expect(_unbalanced(tree), isEmpty);
      }
    });

    // An end tag in SVG content matches the SVG entries above the nearest
    // HTML entry and no others, as HTML5's walk down the stack stops there:
    // `</g>` in the inner `svg` passes the skipped `i` and is ignored.
    // Mutation: match a skipped SVG entry of the end tag's name wherever it
    // stands (red: `</g>` closes the inner `svg`, the `i`, the
    // `foreignObject` and the `g`, and `x` follows their end markers).
    test('an end tag in SVG content stops at the nearest HTML entry', () {
      final String html =
          '<div>${_open('b', 63)}'
          '<svg><g><foreignObject><i><svg></g>x</svg>y';
      final HtmlTree tree = _tree(html, profile: HtmlTokenProfile.html5);
      final HtmlElement b63 = _nth(
        _nth(tree.root, tree, 'div', 1),
        tree,
        'b',
        63,
      );
      final HtmlElement svg = b63.children.single as HtmlElement;
      expect(_kids(svg, tree), <String>[
        '[<g>]',
        '[<foreignObject>]',
        '[<i>]',
        '[<svg>]',
        '"x"',
        '[</svg>]',
        '"y"',
        '[</i>]',
        '[</foreignObject>]',
        '[</g>]',
      ]);
      expect(_unbalanced(tree), isEmpty);
    });

    // Mutation: pop a skipped entry without its end marker (red: the
    // `section` has no end marker).
    test('an entry open at the fragment end closes there', () {
      for (final HtmlTokenProfile profile in _profiles) {
        final String html = '${_open('div', 32)}<section>a';
        final HtmlTree tree = _tree(html, profile: profile);
        final HtmlElement deep = _nth(tree.root, tree, 'div', 32);
        expect(_kids(deep, tree), <String>[
          '[<section>]',
          '"a"',
          '[</section>]',
        ]);
        expect(_span(deep.children.last), (html.length, html.length));
        expect(_unbalanced(tree), isEmpty);
      }
    });

    // Mutations: treat a removing tag past a bound like any skipped tag
    // (red: a marker and `secret`); read the predicate without the surface
    // (red: the `fileView` video keeps `secret`, or the `comment` one
    // loses it); skip the tokenizer state for a skipped `script` (red:
    // `</div>` in its body pops the skipped and real `div`s, and `secret`
    // is kept); discard tags inside a removing entry without pushing them
    // (red: the inner `</video>` closes the outer one and `secret` is
    // kept); let an end tag inside a removing entry imply its element (red:
    // `</p>` and `</br>` create a `p` and a `br` there, and the build
    // throws placing them in the entry); read the predicate for HTML
    // elements alone (red: an SVG `title`, `script` or `style` keeps
    // `secret`).
    test('entries removed together with their content past a bound', () {
      for (final (
            String where,
            MarkdownBudgets budgets,
            String Function(String) at,
          )
          in _places) {
        // The axis: a non-removing tag in X's place is a skipped entry.
        final HtmlTree control = _tree(
          at('<span>secret</span>'),
          profile: HtmlTokenProfile.html5,
          budgets: budgets,
        );
        expect(
          dumpHtmlTree(control),
          contains('[skipped <span>]'),
          reason: where,
        );
        expect(_holds(control, 'secret'), isTrue, reason: where);

        for (final String name in <String>['iframe', 'script']) {
          for (final String body in <String>['secret', '</div></b>secret']) {
            final String input = at('<$name>$body</$name>');
            final HtmlTree html5 = _tree(
              input,
              profile: HtmlTokenProfile.html5,
              budgets: budgets,
              gfmTagFilter: false,
            );
            final String dump = dumpHtmlTree(html5);
            expect(_holds(html5, 'secret'), isFalse, reason: '$where $name');
            expect(dump, isNot(contains('<$name>')), reason: '$where $name');
            expect(
              dump,
              dumpHtmlTree(
                _tree(
                  at(''),
                  profile: HtmlTokenProfile.html5,
                  budgets: budgets,
                ),
              ),
              reason: '$where $name $body: nothing of X is left',
            );
            expect(_words(html5), 'after', reason: '$where $name');
            expect(
              _kids(html5.root, html5).last,
              '<p>',
              reason: '$where $name: after is in the outermost context',
            );
            // The legacy tokenizer drops the element with its content.
            final HtmlTree legacy = _tree(
              input,
              profile: HtmlTokenProfile.legacy,
              budgets: budgets,
            );
            expect(_holds(legacy, 'secret'), isFalse, reason: '$where $name');
            expect(_words(legacy), 'after', reason: '$where $name');
          }
          // Inside the bounds the element is created, for the sanitizer.
          expect(
            dumpHtmlTree(
              _tree(
                at('<$name>secret</$name>'),
                profile: HtmlTokenProfile.html5,
                budgets: const MarkdownBudgets(
                  maxHtmlBlockDepth: 1 << 20,
                  maxHtmlInlineDepth: 1 << 20,
                ),
                gfmTagFilter: false,
              ),
            ),
            contains('<$name>'),
            reason: where,
          );
        }

        const String video = '<video src="https://example.com/v.mp4">';
        for (final String x in <String>[
          '${video}secret</video>',
          '$video<video></video>secret</video>',
        ]) {
          final HtmlTree fileView = _tree(
            at(x),
            profile: HtmlTokenProfile.html5,
            budgets: budgets,
          );
          expect(_holds(fileView, 'secret'), isFalse, reason: '$where $x');
          expect(dumpHtmlTree(fileView), isNot(contains('video')));
          expect(_words(fileView), 'after', reason: '$where $x');
          for (final HtmlTree kept in <HtmlTree>[
            _tree(
              at(x),
              profile: HtmlTokenProfile.html5,
              budgets: budgets,
              surface: MarkdownGithubSurface.comment,
            ),
            _tree(at(x), profile: HtmlTokenProfile.legacy, budgets: budgets),
          ]) {
            expect(
              dumpHtmlTree(kept),
              matches(
                RegExp(
                  r'\[skipped <video>\]\n\| +src="https://example\.com/v\.mp4"',
                ),
              ),
              reason: '$where $x',
            );
            expect(_words(kept), 'secret after', reason: '$where $x');
            expect(_unbalanced(kept), isEmpty, reason: '$where $x');
          }
        }

        // An end tag that implies its element where none is open implies
        // none inside a removing entry.
        final String nothing = dumpHtmlTree(
          _tree(at(''), profile: HtmlTokenProfile.html5, budgets: budgets),
        );
        for (final String end in <String>['</p>', '</br>']) {
          final HtmlTree tree = _tree(
            at('$video${end}secret</video>'),
            profile: HtmlTokenProfile.html5,
            budgets: budgets,
          );
          expect(dumpHtmlTree(tree), nothing, reason: '$where $end');
          expect(_words(tree), 'after', reason: '$where $end');
        }

        // The predicate names an element in any namespace: an SVG element
        // named like a member is removed with its content as well.
        for (final String name in <String>['title', 'script', 'style']) {
          final HtmlTree tree = _tree(
            at('<svg><$name>secret</$name></svg>'),
            profile: HtmlTokenProfile.html5,
            budgets: budgets,
            gfmTagFilter: false,
          );
          expect(_holds(tree, 'secret'), isFalse, reason: '$where svg $name');
          expect(_words(tree), 'after', reason: '$where svg $name');
          expect(_unbalanced(tree), isEmpty, reason: '$where svg $name');
        }
      }
    });

    // Mutation: put `template` in the removing set (red: its row loses
    // `secret`).
    test('template, select and audio past a bound keep their content', () {
      for (final (
            String where,
            MarkdownBudgets budgets,
            String Function(String) at,
          )
          in _places) {
        for (final String name in <String>['template', 'select', 'audio']) {
          for (final MarkdownGithubSurface surface
              in MarkdownGithubSurface.values) {
            final HtmlTree tree = _tree(
              at('<$name>secret</$name>'),
              profile: HtmlTokenProfile.html5,
              budgets: budgets,
              surface: surface,
              gfmTagFilter: false,
            );
            final String dump = dumpHtmlTree(tree);
            expect(dump, contains('[skipped <$name>]'), reason: '$where $name');
            expect(
              dump,
              contains('[skipped </$name>]'),
              reason: '$where $name',
            );
            expect(_words(tree), 'secret after', reason: '$where $name');
            expect(_unbalanced(tree), isEmpty, reason: '$where $name');
          }
          // The legacy tokenizer drops `template` and `select` with their
          // content, and keeps `audio`.
          final HtmlTree legacy = _tree(
            at('<$name>secret</$name>'),
            profile: HtmlTokenProfile.legacy,
            budgets: budgets,
          );
          expect(
            _words(legacy),
            name == 'audio' ? 'secret after' : 'after',
            reason: '$where $name',
          );
        }
      }
    });
  });

  group('past-limit rule, outputs', () {
    // Mutation: count the root toward the block bound (red: 32 quotes keep
    // 31 levels).
    test('15, 32 and 40 nested blockquotes keep 15, 32 and 32 levels with '
        'the text in the deepest', () {
      for (final (String name, MarkdownOptions options) in _readings) {
        for (final (int n, int levels) in <(int, int)>[
          (15, 15),
          (32, 32),
          (40, 32),
        ]) {
          final String why = '$name, $n quotes';
          final String html =
              '${_open('blockquote', n)}deep${_close('blockquote', n)}';
          final MarkdownDocument doc = _parseHtml(html, options);
          final List<MarkdownBlockNode> deepest = _inside<BlockQuoteNode>(
            _resolvedOf(doc),
            levels,
            reason: why,
          );
          expect(deepest, hasLength(1), reason: why);
          expect(deepest.single, isA<ParagraphNode>(), reason: why);
          expect(deepest.single.toPlainText(), 'deep', reason: why);
          expect(_blockText(doc), 'deep', reason: why);
          if (options.resolveHtml) {
            // GitHub's file view writes every level the author wrote.
            expect(doc.toHtml(), '$html\n', reason: why);
          }
        }
      }
    });

    // Mutation: send start tags inside a skipped region to the insertion
    // mode, so a skipped table's rows and cells are ignored (red: the cells
    // join as `c1c2` in one paragraph).
    test('a table opens inside 28 divs; inside 29 to 32 each cell is a '
        'paragraph', () {
      const String table = '<table><tr><td>c1</td><td>c2</td></tr></table>';
      for (final (String name, MarkdownOptions options) in _readings) {
        int kept(int n) => options.resolveHtml ? n : 0;
        final MarkdownDocument open = _parseHtml(
          '${_open('div', 28)}$table${_close('div', 28)}',
          options,
        );
        final List<MarkdownBlockNode> inOpen = _inside<AlignedBlockNode>(
          _resolvedOf(open),
          kept(28),
          reason: '$name, 28',
        );
        expect(inOpen.single, isA<TableNode>(), reason: '$name, 28');
        expect(_blockText(open), 'c1\tc2', reason: '$name, 28');
        for (int n = 29; n <= 32; n++) {
          final String why = '$name, $n';
          final String html = '${_open('div', n)}$table${_close('div', n)}';
          final MarkdownDocument doc = _parseHtml(html, options);
          final List<MarkdownBlockNode> inner = _inside<AlignedBlockNode>(
            _resolvedOf(doc),
            kept(n),
            reason: why,
          );
          expect(inner.map((MarkdownBlockNode b) => b.runtimeType), <Type>[
            ParagraphNode,
            ParagraphNode,
          ], reason: why);
          expect(inner.map((MarkdownBlockNode b) => b.toPlainText()), <String>[
            'c1',
            'c2',
          ], reason: why);
          expect(_blockText(doc), 'c1\n\nc2', reason: why);
          if (options.resolveHtml) {
            expect(doc.toHtml(), '$html\n', reason: why);
          }
        }
      }
    });

    // Mutation: drop the leaf rule so `pre`, `p` and `h2` past the bound
    // are skipped like any block (red: the code text is a paragraph and the
    // heading is no heading).
    test('pre, p and h2 open inside 32 and 33 divs', () {
      for (final (String name, MarkdownOptions options) in _readings) {
        for (final int n in <int>[32, 33]) {
          for (final (String leaf, Type type, String text)
              in <(String, Type, String)>[
                ('<pre>a\nb</pre>', CodeBlockNode, 'a\nb'),
                ('<p>leaf</p>', ParagraphNode, 'leaf'),
                ('<h2>Head</h2>', HeadingNode, 'Head'),
              ]) {
            final String why = '$name, $n, $leaf';
            final MarkdownDocument doc = _parseHtml(
              '${_open('div', n)}$leaf${_close('div', n)}',
              options,
            );
            final List<MarkdownBlockNode> inner = _inside<AlignedBlockNode>(
              _resolvedOf(doc),
              options.resolveHtml ? 32 : 0,
              reason: why,
            );
            expect(inner, hasLength(1), reason: why);
            expect(inner.single.runtimeType, type, reason: why);
            expect(_blockText(doc), text, reason: why);
          }
        }
      }
    });

    // Mutation: give `ul` two levels of room for its items (red: inside 30
    // `div`s the list does not open).
    test('a list opens inside 30 divs; inside 31 and 32 each item is a '
        'paragraph', () {
      const String list = '<ul><li>one</li><li>two</li></ul>';
      for (final (String name, MarkdownOptions options) in _readings) {
        int kept(int n) => options.resolveHtml ? n : 0;
        final MarkdownDocument open = _parseHtml(
          '${_open('div', 30)}$list${_close('div', 30)}',
          options,
        );
        final List<MarkdownBlockNode> inOpen = _inside<AlignedBlockNode>(
          _resolvedOf(open),
          kept(30),
          reason: '$name, 30',
        );
        expect(inOpen.single, isA<ListNode>(), reason: '$name, 30');
        expect((inOpen.single as ListNode).items, hasLength(2));
        for (final int n in <int>[31, 32]) {
          final String why = '$name, $n';
          final String html = '${_open('div', n)}$list${_close('div', n)}';
          final MarkdownDocument doc = _parseHtml(html, options);
          final List<MarkdownBlockNode> inner = _inside<AlignedBlockNode>(
            _resolvedOf(doc),
            kept(n),
            reason: why,
          );
          expect(inner.map((MarkdownBlockNode b) => b.runtimeType), <Type>[
            ParagraphNode,
            ParagraphNode,
          ], reason: why);
          expect(_blockText(doc), 'one\n\ntwo', reason: why);
          if (options.resolveHtml) {
            expect(doc.toHtml(), '$html\n', reason: why);
          }
        }
      }
    });

    // Mutations: drop the sticky rule so a skipped table's rows and cells
    // open or are ignored (red: the cells join in fewer paragraphs); keep
    // an empty leaf for each skipped part (red: more blocks than cells).
    test('a 2x2 table, bare, with a tbody and with a thead, opens inside '
        '28 divs; inside 29 to 32 its cells are four paragraphs', () {
      const String rows =
          '<tr><td>1</td><td>2</td></tr><tr><td>3</td><td>4</td></tr>';
      const String bare = '<table>$rows</table>';
      for (final (String name, MarkdownOptions options) in _readings) {
        int kept(int n) => options.resolveHtml ? n : 0;
        for (final (String table, List<int> depths) in <(String, List<int>)>[
          (bare, <int>[28, 29, 30, 31, 32]),
          ('<table><tbody>$rows</tbody></table>', <int>[28, 29]),
          (
            '<table><thead><tr><th>1</th><th>2</th></tr></thead>'
                '<tr><td>3</td><td>4</td></tr></table>',
            <int>[28, 29],
          ),
        ]) {
          for (final int n in depths) {
            final String why = '$name, $n, $table';
            final String html = '${_open('div', n)}$table${_close('div', n)}';
            final MarkdownDocument doc = _parseHtml(html, options);
            final List<MarkdownBlockNode> inner = _inside<AlignedBlockNode>(
              _resolvedOf(doc),
              kept(n),
              reason: why,
            );
            if (n == 28) {
              expect(inner.single, isA<TableNode>(), reason: why);
              expect(_blockText(doc), '1\t2\n3\t4', reason: why);
              continue;
            }
            expect(
              inner.map((MarkdownBlockNode b) => b.runtimeType),
              List<Type>.filled(4, ParagraphNode),
              reason: why,
            );
            expect(
              inner.map((MarkdownBlockNode b) => b.toPlainText()),
              <String>['1', '2', '3', '4'],
              reason: why,
            );
            expect(_blockText(doc), '1\n\n2\n\n3\n\n4', reason: why);
            if (options.resolveHtml) {
              expect(doc.toHtml(), '$html\n', reason: why);
            }
          }
        }
      }
    });

    // Mutation: drop the room rule for `details` (k = 0) (red: inside 31
    // the `details` opens). A summary past the bound is a paragraph of its
    // own, so no default summary label is drawn.
    test('a ul of three items and a details open inside 30 divs; inside 31 '
        'and 32 each item, the summary and the body are paragraphs', () {
      const String list = '<ul><li>a</li><li>b</li><li>c</li></ul>';
      const String details = '<details><summary>s</summary>body</details>';
      for (final (String name, MarkdownOptions options) in _readings) {
        int kept(int n) => options.resolveHtml ? n : 0;
        for (final (String html, Type type, List<String> texts)
            in <(String, Type, List<String>)>[
              (list, ListNode, <String>['a', 'b', 'c']),
              (details, DetailsBlockNode, <String>['s', 'body']),
            ]) {
          final MarkdownDocument open = _parseHtml(
            '${_open('div', 30)}$html${_close('div', 30)}',
            options,
          );
          expect(
            _inside<AlignedBlockNode>(
              _resolvedOf(open),
              kept(30),
              reason: '$name, 30, $html',
            ).single.runtimeType,
            type,
            reason: '$name, 30, $html',
          );
          for (final int n in <int>[31, 32]) {
            final String why = '$name, $n, $html';
            final String wrapped = '${_open('div', n)}$html${_close('div', n)}';
            final MarkdownDocument doc = _parseHtml(wrapped, options);
            final List<MarkdownBlockNode> inner = _inside<AlignedBlockNode>(
              _resolvedOf(doc),
              kept(n),
              reason: why,
            );
            expect(
              inner.map((MarkdownBlockNode b) => b.runtimeType),
              List<Type>.filled(texts.length, ParagraphNode),
              reason: why,
            );
            expect(
              inner.map((MarkdownBlockNode b) => b.toPlainText()),
              texts,
              reason: why,
            );
            expect(_blockText(doc), texts.join('\n\n'), reason: why);
            expect(
              _allText(doc),
              isNot(contains(detailsDefaultSummaryLabel)),
              reason: why,
            );
            if (options.resolveHtml) {
              expect(doc.toHtml(), '$wrapped\n', reason: why);
            }
          }
        }
      }
    });

    // Mutation: `dl` k = 1 (red: inside 30 the `dl` opens and its term and
    // definition are a definition list).
    test('a dl, with and without div groups, opens inside 29 divs; inside '
        '30 to 32 each term and definition is a paragraph', () {
      for (final (String name, MarkdownOptions options) in _readings) {
        int kept(int n) => options.resolveHtml ? n : 0;
        for (final String dl in <String>[
          '<dl><dt>t</dt><dd>d</dd></dl>',
          '<dl><div><dt>t</dt><dd>d</dd></div></dl>',
        ]) {
          final MarkdownDocument open = _parseHtml(
            '${_open('div', 29)}$dl${_close('div', 29)}',
            options,
          );
          expect(
            _inside<AlignedBlockNode>(
              _resolvedOf(open),
              kept(29),
              reason: '$name, 29, $dl',
            ).single,
            isA<DefinitionListNode>(),
            reason: '$name, 29, $dl',
          );
          for (final int n in <int>[30, 31, 32]) {
            final String why = '$name, $n, $dl';
            final String html = '${_open('div', n)}$dl${_close('div', n)}';
            final MarkdownDocument doc = _parseHtml(html, options);
            final List<MarkdownBlockNode> inner = _inside<AlignedBlockNode>(
              _resolvedOf(doc),
              kept(n),
              reason: why,
            );
            expect(inner.map((MarkdownBlockNode b) => b.runtimeType), <Type>[
              ParagraphNode,
              ParagraphNode,
            ], reason: why);
            expect(
              inner.map((MarkdownBlockNode b) => b.toPlainText()),
              <String>['t', 'd'],
              reason: why,
            );
            expect(_blockText(doc), 't\n\nd', reason: why);
            if (options.resolveHtml) {
              expect(doc.toHtml(), '$html\n', reason: why);
            }
          }
        }
      }
    });

    // Mutation: write a skipped region's text after the blocks around it
    // (red: `deep` after `after`).
    test('text before, inside and after 40 nested divs keeps its order', () {
      final String html =
          '<div>top${_open('div', 40)}deep${_close('div', 40)}after</div>';
      for (final (String name, MarkdownOptions options) in _readings) {
        final MarkdownDocument doc = _parseHtml(html, options);
        final List<MarkdownBlockNode> inner = _inside<AlignedBlockNode>(
          _resolvedOf(doc),
          options.resolveHtml ? 1 : 0,
          reason: name,
        );
        expect(inner.map((MarkdownBlockNode b) => b.runtimeType), <Type>[
          ParagraphNode,
          if (options.resolveHtml) AlignedBlockNode else ParagraphNode,
          ParagraphNode,
        ], reason: name);
        expect(_blockText(doc), 'top\n\ndeep\n\nafter', reason: name);
        if (options.resolveHtml) {
          expect(doc.toHtml(), '$html\n', reason: name);
        }
      }
    });

    // Mutation: count phrasing elements toward the block bound (red: the
    // link and the bold are plain text).
    test('a link and a bold inside 32 divs keep their elements', () {
      final String html =
          '${_open('div', 32)}<a href="https://example.com/">link</a> '
          '<b>bold</b>${_close('div', 32)}';
      for (final (String name, MarkdownOptions options) in _readings) {
        final MarkdownDocument doc = _parseHtml(html, options);
        final ParagraphNode paragraph =
            _inside<AlignedBlockNode>(
                  _resolvedOf(doc),
                  options.resolveHtml ? 32 : 0,
                  reason: name,
                ).single
                as ParagraphNode;
        expect(paragraph.children.first, isA<LinkNode>(), reason: name);
        expect(
          (paragraph.children.first as LinkNode).destination,
          'https://example.com/',
          reason: name,
        );
        expect(_styledTexts(paragraph.children), <String>[
          'link',
          ' ',
          '**bold**',
        ], reason: name);
        expect(_blockText(doc), 'link bold', reason: name);
        if (options.resolveHtml) {
          expect(doc.toHtml(), '$html\n', reason: name);
        }
      }
    });

    // Under a block bound of 4, `<b>` takes no block level: a list inside a
    // quote and a bold paragraph inside four `div`s keep their structure,
    // and a list inside three `div`s, which needs a level for its items,
    // gives a bold paragraph per item.
    // Mutation: open a phrasing element only below the block bound (red:
    // the paragraph inside four `div`s loses its bold).
    test('phrasing elements take no level of the block bound', () {
      const MarkdownBudgets four = MarkdownBudgets(maxHtmlBlockDepth: 4);
      List<String> boldTexts(List<MarkdownBlockNode> blocks) => <String>[
        for (final MarkdownBlockNode b in blocks)
          ((b as ParagraphNode).children.single as StrongNode).children
              .map((MarkdownInlineNode i) => (i as TextNode).text)
              .join(),
      ];

      const String quoted =
          '<blockquote><b><ul><li>one</li><li>two</li></ul></b></blockquote>';
      final MarkdownDocument quote = _parseHtml(
        quoted,
        _withBudgets(const MarkdownOptions.github(), four),
      );
      final ListNode list =
          _inside<BlockQuoteNode>(_resolvedOf(quote), 1, reason: 'quote').single
              as ListNode;
      expect(
        boldTexts(<MarkdownBlockNode>[
          for (final ListItemNode item in list.items) item.children.single,
        ]),
        <String>['one', 'two'],
      );
      expect(quote.toHtml(), '$quoted\n');

      for (final (String name, MarkdownOptions options) in _readings) {
        final MarkdownOptions bounded = _withBudgets(options, four);
        final MarkdownDocument items = _parseHtml(
          '<div><div><div><b><ul><li>one</li><li>two</li></ul></b>'
          '</div></div></div>',
          bounded,
        );
        final List<MarkdownBlockNode> inItems = _inside<AlignedBlockNode>(
          _resolvedOf(items),
          options.resolveHtml ? 3 : 0,
          reason: '$name, list',
        );
        expect(boldTexts(inItems), <String>['one', 'two'], reason: name);
        expect(_blockText(items), 'one\n\ntwo', reason: name);

        const String leafHtml =
            '<div><div><div><div><b><p>leaf</p></b></div></div></div></div>';
        final MarkdownDocument leaf = _parseHtml(leafHtml, bounded);
        final List<MarkdownBlockNode> inLeaf = _inside<AlignedBlockNode>(
          _resolvedOf(leaf),
          options.resolveHtml ? 4 : 0,
          reason: '$name, leaf',
        );
        expect(boldTexts(inLeaf), <String>['leaf'], reason: name);

        if (options.resolveHtml) {
          // The `b` closes before the skipped list and reopens in each item.
          expect(
            items.toHtml(),
            '<div><div><div><b></b><ul><li><b>one</b></li><li><b>two</b>'
            '</li></ul></div></div></div>\n',
          );
          expect(leaf.toHtml(), '$leafHtml\n');
        }
      }
    });

    // The ordered stack past the bounds, written out: each skipped entry
    // the builder closes, by an implied close, an end tag or the fragment
    // end, writes its end marker, so every export nests. Mutations: pop a
    // skipped entry without its end marker (red: the nesting check of every
    // case, and the `span` of the case at both bounds is never closed);
    // write a marker for an end tag that matches no open entry (red: a
    // stray `</span>`).
    test('exports past the bounds nest', () {
      const MarkdownOptions github = MarkdownOptions.github();
      final String outer = '${_open('div', 30)}<ul><li>';
      final String outerEnd = '</li><li>outer2</li></ul>${_close('div', 30)}';
      final String b64 = _open('b', 64);
      final String b64End = _close('b', 64);
      final String div32 = _open('div', 32);
      final String div32End = _close('div', 32);
      for (final (
            String name,
            String html,
            MarkdownBudgets budgets,
            String text,
          )
          in <(String, String, MarkdownBudgets, String)>[
            (
              'skipped items in a real item',
              '$outer<ul><li>a<li>b</ul>$outerEnd',
              const MarkdownBudgets(),
              'a\n\nb\nouter2',
            ),
            (
              'a skipped list in a skipped item in a real item',
              '$outer<ul><li>a<ul><li>b</li></ul></li></ul>$outerEnd',
              const MarkdownBudgets(),
              'a\n\nb\nouter2',
            ),
            (
              'a <tr> after deep content in a skipped cell',
              '$outer<table><tr><td>$div32<tr><td>x</table>$outerEnd',
              const MarkdownBudgets(),
              'x\nouter2',
            ),
            (
              'a <tr> after deep content in a real cell',
              '<table><tr><td>$div32<tr><td>x</table>',
              const MarkdownBudgets(),
              '\nx',
            ),
            (
              'a real <b> before a skipped <div>',
              '$div32<b><div>x</b>y</div>z$div32End',
              const MarkdownBudgets(),
              'xy\n\nz',
            ),
            (
              'a real <span dir="rtl"> before a skipped <div>',
              '$div32<span dir="rtl"><div>x</div>y</span>$div32End',
              const MarkdownBudgets(),
              'x\n\ny',
            ),
            (
              'a skipped <span> before a skipped <div> at both bounds',
              '$div32$b64<span><div>x</div>y</span>z$b64End$div32End',
              const MarkdownBudgets(),
              'x\n\nyz',
            ),
            (
              'an inline bound of 0',
              '$div32<span><div>x</div>y</span>$div32End',
              const MarkdownBudgets(maxHtmlInlineDepth: 0),
              'x\n\ny',
            ),
            (
              'an entry open at the fragment end',
              '$div32<blockquote>a',
              const MarkdownBudgets(),
              'a',
            ),
          ]) {
        final MarkdownDocument doc = _parseHtml(
          html,
          _withBudgets(github, budgets),
        );
        expect(_blockText(doc), text, reason: name);
        expect(_nestingErrors(doc.toHtml()), isEmpty, reason: name);
      }

      // The adoption agency repairs the real `b` around the skipped `div`:
      // `x` bold, `y` and `z` not, `z` in the 32nd `div`.
      final MarkdownDocument repaired = _parseHtml(
        '$div32<b><div>x</b>y</div>z$div32End',
        github,
      );
      expect(
        repaired.toHtml(),
        '$div32<b></b><div><b>x</b>y</div>z$div32End\n',
      );
      final List<MarkdownBlockNode> deepest = _inside<AlignedBlockNode>(
        _resolvedOf(repaired),
        32,
        reason: 'repaired',
      );
      expect(
        deepest.map(
          (MarkdownBlockNode b) => _styledTexts((b as ParagraphNode).children),
        ),
        <List<String>>[
          <String>['**x**', 'y'],
          <String>['z'],
        ],
      );

      // At both bounds the `span` is skipped and closes before the skipped
      // `div`; HTML5's reconstruction rebuilds three of the 64 `b`s (Noah's
      // Ark) above the `div`'s content and after it.
      final MarkdownDocument both = _parseHtml(
        '$div32$b64<span><div>x</div>y</span>z$b64End$div32End',
        github,
      );
      final String b3 = _open('b', 3);
      final String b3End = _close('b', 3);
      expect(
        both.toHtml(),
        '$div32$b64<span></span>$b64End<div>${b3}x$b3End</div>'
        '${b3}yz$b3End$div32End\n',
      );

      // An inline bound of 0 skips the `span`, which closes before the
      // skipped `div`.
      expect(
        _parseHtml(
          '$div32<span><div>x</div>y</span>$div32End',
          _withBudgets(github, const MarkdownBudgets(maxHtmlInlineDepth: 0)),
        ).toHtml(),
        '$div32<span></span><div>x</div>y$div32End\n',
      );

      // An entry open at the fragment end closes there, inside the 32nd
      // `div`; GitHub's tag set drops a `section`, keeping its text.
      expect(
        _parseHtml('$div32<blockquote>a', github).toHtml(),
        '$div32<blockquote>a\n</blockquote>$div32End\n',
      );
      expect(
        _parseHtml('$div32<section>a', github).toHtml(),
        '${div32}a\n$div32End\n',
      );
    });

    // Mutation: treat a removing element past a bound like any skipped
    // element (red: `secret` is drawn and exported).
    test('elements removed with their content past a bound leave no text '
        'in any output', () {
      for (final (
            String where,
            MarkdownBudgets budgets,
            String Function(String) at,
          )
          in _places) {
        for (final MarkdownOptions options in <MarkdownOptions>[
          MarkdownOptions(budgets: budgets),
          MarkdownOptions(
            resolveHtml: true,
            gfmTagFilter: false,
            htmlTagSet: MarkdownHtmlTagSet.engine,
            budgets: budgets,
          ),
          _withBudgets(
            const MarkdownOptions.github(),
            budgets,
          ).copyWith(gfmTagFilter: false),
        ]) {
          for (final String name in <String>['iframe', 'script']) {
            for (final String body in <String>['secret', '</div></b>secret']) {
              final String why =
                  '$where, resolveHtml ${options.resolveHtml}, '
                  '${options.htmlTagSet.name}, <$name>$body';
              final MarkdownDocument doc = _parseHtml(
                at('<$name>$body</$name>'),
                options,
              );
              expect(_allText(doc), isNot(contains('secret')), reason: why);
              if (options.resolveHtml) {
                // With resolveHtml off the export is the source's, escaped.
                expect(doc.toHtml(), isNot(contains('secret')), reason: why);
              }
              // `after` stays in the context it was written in, outside
              // every `div`.
              final MarkdownBlockNode last = _resolvedOf(doc).last;
              expect(last, isA<ParagraphNode>(), reason: why);
              expect(last.toPlainText(), 'after', reason: why);
            }
          }
        }

        const String video = '<video src="https://example.com/v.mp4">';
        for (final String x in <String>[
          '${video}secret</video>',
          '$video<video></video>secret</video>',
        ]) {
          final MarkdownDocument fileView = _parseHtml(
            at(x),
            _withBudgets(const MarkdownOptions.github(), budgets),
          );
          expect(_allText(fileView), isNot(contains('secret')), reason: x);
          expect(fileView.toHtml(), isNot(contains('secret')), reason: x);
          expect(fileView.toHtml(), isNot(contains('<video')), reason: x);
          expect(_allText(fileView), contains('after'), reason: x);

          final MarkdownDocument comment = _parseHtml(
            at(x),
            _withBudgets(const MarkdownOptions.githubComment(), budgets),
          );
          expect(_allText(comment), contains('secret'), reason: x);
          expect(_allText(comment), contains('after'), reason: x);
          final String html = comment.toHtml();
          final int start = html.indexOf(video);
          final int text = html.indexOf('secret');
          final int end = html.lastIndexOf('</video>');
          expect(start, isNonNegative, reason: '$where $x: $html');
          expect(text, greaterThan(start), reason: '$where $x: $html');
          expect(end, greaterThan(text), reason: '$where $x: $html');
        }
      }
    });

    // Mutation: build no tree when the block bound is 0 (red: the fragment
    // resolves to no block).
    test('a block bound of 0 opens leaf blocks at the root and keeps every '
        'word', () {
      const MarkdownBudgets zero = MarkdownBudgets(
        maxHtmlBlockDepth: 0,
        maxHtmlInlineDepth: 0,
      );
      for (final (String name, MarkdownOptions options) in _readings) {
        const String html = '<div><b>hello</b><p>world</p></div>';
        final MarkdownDocument doc = _parseHtml(
          html,
          _withBudgets(options, zero),
        );
        final List<MarkdownBlockNode> blocks = _resolvedOf(doc);
        expect(blocks.map((MarkdownBlockNode b) => b.runtimeType), <Type>[
          ParagraphNode,
          ParagraphNode,
        ], reason: name);
        // Plain text: the `b` past the inline bound adds no element.
        expect(
          blocks.map(
            (MarkdownBlockNode b) =>
                ((b as ParagraphNode).children.single as TextNode).text,
          ),
          <String>['hello', 'world'],
          reason: name,
        );
        expect(_blockText(doc), 'hello\n\nworld', reason: name);
        if (options.resolveHtml) {
          expect(doc.toHtml(), '$html\n', reason: name);
        }

        final MarkdownDocument para = _parseHtml(
          '<div><p>x</p></div>',
          _withBudgets(options, const MarkdownBudgets(maxHtmlBlockDepth: 0)),
        );
        expect(_resolvedOf(para), hasLength(1), reason: name);
        expect(_resolvedOf(para).single, isA<ParagraphNode>(), reason: name);
        expect(_blockText(para), 'x', reason: name);
      }
    });

    // Mutation: admit the first block without a check (red: `x` is
    // drawn).
    test('a fragment whose first block the block budget refuses draws no '
        'text', () {
      for (final (String name, MarkdownOptions options) in _readings) {
        const String html = '<div><p>x</p></div>';
        final MarkdownDocument doc = _parseHtml(
          html,
          _withBudgets(options, const MarkdownBudgets(maxHtmlBlocks: 0)),
        );
        expect(_resolvedOf(doc), isEmpty, reason: name);
        expect(_blockText(doc), isEmpty, reason: name);
        if (options.resolveHtml) {
          // The block budget never changes the export.
          expect(doc.toHtml(), '$html\n', reason: name);
        }
      }
    });
  });

  group('maxBlocks rest', () {
    // Mutation: record where the loop stops instead of the refused line;
    // (b) reddens, since the loop stops on the blank line 6 and the first
    // text past it is `after` on line 7, while the refused `> q3` is line 5.
    test('a top-level stop and a refusal inside a quote', () {
      final MarkdownEngine three = _engine(3);
      const String a = '# H\n\np1\n\np2\n\np3\n';
      final MarkdownDocument docA = three.parse(a);
      expect(docA.blocks.length, 3);
      expect(
        _rendered(docA),
        '${_rendered(three.parse('# H\n\np1\n\np2\n'))}\n\n'
        '\u2026 the rest of the document is omitted',
      );
      _expectRest(docA, offset: 13, line: 7);
      expect(docA.omittedRest!.endOffset, a.length);
      expect(docA.omittedRest!.endLine, 7);
      _expectPrefixOracle(three, docA);

      const String b = '> q1\n>\n> q2\n>\n> q3\n\nafter\n';
      final MarkdownDocument docB = three.parse(b);
      expect(docB.blocks.single, isA<BlockQuoteNode>());
      _expectRest(docB, offset: 14, line: 5);
      expect(docB.omittedRest!.endLine, 7);
      _expectPrefixOracle(three, docB);
    });

    // Mutation: derive the fact from the budget flag, which a stop sets
    // whatever follows; (c) reddens, since only blank lines follow.
    test('only blank lines past the stop omit nothing', () {
      final MarkdownDocument doc = _engine(
        3,
      ).parse('# H\n\np1\n\np2\n\n\n \t\n');
      expect(doc.blocks.length, 3);
      expect(doc.omittedRest, isNull);
    });

    // Mutation: record the stop line (line 6, blank) instead of scanning to
    // the first line with text; the start reddens.
    test('blank lines then text: the rest starts at the line of the text', () {
      final MarkdownEngine three = _engine(3);
      const String source = '# H\n\np1\n\np2\n\n\n  x\n';
      final MarkdownDocument doc = three.parse(source);
      _expectRest(doc, offset: 14, line: 8);
      _expectPrefixOracle(three, doc);
    });

    for (final _Case c in _siteCases) {
      // Mutation: record the stop line instead of the refused line; every
      // case reddens, since the loop stops on the line after the refusal.
      test('refusal site: ${c.name}', () {
        final MarkdownEngine engine = _engine(c.maxBlocks);
        final MarkdownDocument doc = engine.parse(c.source);
        final int offset = c.source.indexOf(c.restLine);
        expect(offset, greaterThan(0));
        _expectRest(doc, offset: offset, line: _lineAt(c.source, offset));
        _expectPrefixOracle(engine, doc);
      });
    }

    for (final _Case c in _droppedLineCases) {
      test('refused line: ${c.name}', () {
        final MarkdownEngine engine = _engine(c.maxBlocks);
        final MarkdownDocument doc = engine.parse(c.source);
        final int offset = c.source.indexOf(c.restLine);
        expect(offset, greaterThan(0));
        _expectRest(doc, offset: offset, line: _lineAt(c.source, offset));
        _expectPrefixOracle(engine, doc);
        expect(
          doc.blockPathAtLine(doc.omittedRest!.startLine),
          isNot(
            contains(
              predicate<MarkdownBlockNode>(
                (MarkdownBlockNode b) =>
                    b.span.endLine >= doc.omittedRest!.startLine,
              ),
            ),
          ),
        );
      });
    }

    // Each line loop records the rest itself: the loop that records no
    // boundaries, the one that does, and the one an incremental edit runs
    // to convergence. Mutations: drop the first-text-line scan at one
    // loop's stop, or the line position one loop sets before it
    // incorporates a line; that loop's stop case or refusal case reddens
    // (a refusal with no position recorded falls to the stop scan, which
    // names `after` on line 7).
    test('every line loop records the rest', () {
      const String stop = '# H\n\np1\n\np2\n\n\n  x\n';
      const String refusal = '> q1\n>\n> q2\n>\n> q3\n\nafter\n';
      final MarkdownOptions options = MarkdownOptions(
        budgets: MarkdownBudgets(maxBlocks: 3),
      );
      final Map<String, Phase1Result Function(String)> loops =
          <String, Phase1Result Function(String)>{
            'no boundaries': (String source) =>
                parseNormalizedBlocks(source, options, recordBoundaries: false),
            'boundaries': (String source) =>
                parseNormalizedBlocks(source, options),
            'convergence': (String source) => parseBlocksWithConvergence(
              newNorm: source,
              options: options,
              resumeOffset: 0,
              resumeLine: 1,
              minConvergeNewOffset: 0,
              offsetDelta: 0,
              prevBoundaries: ResumableBoundaryTable.flat(Int32List(0), 0),
              idPrefix: '',
            ).phase1,
          };
      for (final MapEntry<String, Phase1Result Function(String)> loop
          in loops.entries) {
        expect(loop.value(stop).omittedFrom, (
          offset: 14,
          line: 8,
          lineCount: 8,
        ), reason: loop.key);
        expect(loop.value(refusal).omittedFrom, (
          offset: 14,
          line: 5,
          lineCount: 7,
        ), reason: loop.key);
      }
    });

    // A line loop records a line for a refusal, its start and the ends of
    // the open blocks, only from where the budget is within reach: a line
    // charges at most two blocks per container it opens below
    // maxNestingDepth, plus one leaf. Forty paragraphs under maxBlocks 20
    // and maxNestingDepth 2 record the lines that start with at least 14
    // blocks opened, lines 28 to 40, and stop at line 41; a default parse
    // of nested containers records none. Mutations: record every line in
    // one loop (40 lines there); leave the nesting term out of the reach
    // (19 blocks on: 3 lines); record no line (the refusal cases below
    // assert, and the rest falls to the stop scan).
    test('a line loop records lines for a refusal only within reach of the '
        'budget', () {
      final String source = <String>[
        for (int k = 1; k <= 40; k++) 'p$k\n',
      ].join('\n');
      final MarkdownOptions options = MarkdownOptions(
        budgets: MarkdownBudgets(maxBlocks: 20, maxNestingDepth: 2),
      );
      final Map<String, Phase1Result Function()> loops =
          <String, Phase1Result Function()>{
            'no boundaries': () =>
                parseNormalizedBlocks(source, options, recordBoundaries: false),
            'boundaries': () => parseNormalizedBlocks(source, options),
            'convergence': () => parseBlocksWithConvergence(
              newNorm: source,
              options: options,
              resumeOffset: 0,
              resumeLine: 1,
              minConvergeNewOffset: 0,
              offsetDelta: 0,
              prevBoundaries: ResumableBoundaryTable.flat(Int32List(0), 0),
              idPrefix: '',
            ).phase1,
          };
      for (final MapEntry<String, Phase1Result Function()> loop
          in loops.entries) {
        final (Phase1Result result, int recorded) =
            countLinesRecordedForRefusal(loop.value);
        expect(recorded, 13, reason: loop.key);
        expect(result.omittedFrom, (
          offset: source.indexOf('p21'),
          line: 41,
          lineCount: 79,
        ), reason: loop.key);
      }
      final (MarkdownDocument doc, int recorded) = countLinesRecordedForRefusal(
        () => MarkdownEngine().parse(
          '> - a\n>   > b\n\n1. x\n   - y\n\n[^f]: z\n',
        ),
      );
      expect(recorded, 0);
      expect(doc.omittedRest, isNull);
    });

    // A refused line that starts within reach of the budget, after lines
    // that started out of reach, gets back what it changed: the quote it
    // continued ends where it ended when the line started, the list it
    // reopened is tight again, and the item it added a quote to has no
    // blank line between children again. Mutations: restore no container
    // ends (the quote keeps the end the refused line gave it, line 15,
    // past the rest); take no first-open note at the list reopen or at a
    // child's add (that list turns loose).
    test('a refusal on a line within reach restores what the line '
        'changed', () {
      MarkdownEngine engine(int maxBlocks, int maxNestingDepth) =>
          MarkdownEngine(
            defaultOptions: MarkdownOptions(
              budgets: MarkdownBudgets(
                maxBlocks: maxBlocks,
                maxNestingDepth: maxNestingDepth,
              ),
            ),
          );
      const String paragraphs = 'p1\n\np2\n\np3\n\np4\n\np5\n\n';

      final MarkdownEngine quoteEngine = engine(8, 2);
      const String quote = '$paragraphs> q1\n>\n> q2\n>\n> q3\n\nafter\n';
      final MarkdownDocument quoted = quoteEngine.parse(quote);
      _expectRest(quoted, offset: quote.indexOf('> q3'), line: 15);
      expect(quoted.blocks.last.span.endLine, 14);
      _expectPrefixOracle(quoteEngine, quoted);

      final MarkdownEngine reopenEngine = engine(9, 2);
      const String reopened = 'p1\n\np2\n\np3\n\n- a\n- b\n\n- c\n';
      final MarkdownDocument relisted = reopenEngine.parse(reopened);
      _expectRest(relisted, offset: reopened.indexOf('- c'), line: 10);
      expect((relisted.blocks.last as ListNode).tight, isTrue);
      _expectPrefixOracle(reopenEngine, relisted);

      final MarkdownEngine itemEngine = engine(9, 3);
      const String item = '$paragraphs- a\n\n  > b\n';
      final MarkdownDocument itemDoc = itemEngine.parse(item);
      _expectRest(itemDoc, offset: item.indexOf('  > b'), line: 13);
      expect((itemDoc.blocks.last as ListNode).tight, isTrue);
      _expectPrefixOracle(itemEngine, itemDoc);
    });

    // The definition-list pass runs after each of those loops and records
    // its own refusals, with no loop line. Mutation: drop the reset of the
    // loop line position after one loop, or on the convergence loop's
    // early exit at a previous record; the pass then runs with that loop's
    // last line, which it asserts against, and that loop's case reddens.
    test('every line loop leaves no line position for the definition-list '
        'pass', () {
      const String source = 'Term\n: def1\n: def2\n\nafter\n';
      final MarkdownOptions options = MarkdownOptions(
        budgets: MarkdownBudgets(maxBlocks: 2),
      );
      final Map<String, Phase1Result Function()> loops =
          <String, Phase1Result Function()>{
            'no boundaries': () =>
                parseNormalizedBlocks(source, options, recordBoundaries: false),
            'boundaries': () => parseNormalizedBlocks(source, options),
            'convergence': () => parseBlocksWithConvergence(
              newNorm: source,
              options: options,
              resumeOffset: 0,
              resumeLine: 1,
              minConvergeNewOffset: 0,
              offsetDelta: 0,
              prevBoundaries: ResumableBoundaryTable.flat(Int32List(0), 0),
              idPrefix: '',
            ).phase1,
          };
      for (final MapEntry<String, Phase1Result Function()> loop
          in loops.entries) {
        final Phase1Result result = loop.value();
        expect(result.omittedFrom, (
          offset: source.indexOf(': def2'),
          line: 3,
          lineCount: 5,
        ), reason: loop.key);
        expect(
          result.blocks.single,
          isA<RawDefinitionList>(),
          reason: loop.key,
        );
      }

      // The convergence loop's early exit at a previous record: the dirty
      // parse meets the record at `more` idle, the list and `after` having
      // closed, and the pass refuses `: def3` in the partial result.
      const String converging =
          'Term\n: def1\n: def2\n: def3\n\nafter\n\nmore\n';
      final int more = converging.indexOf('more');
      final Int32List record = Int32List(boundaryRecordStride)
        ..[0] = more
        ..[1] = 8;
      final IncrementalBlockConvergenceResult early =
          parseBlocksWithConvergence(
            newNorm: converging,
            options: MarkdownOptions(budgets: MarkdownBudgets(maxBlocks: 3)),
            resumeOffset: 0,
            resumeLine: 1,
            minConvergeNewOffset: 0,
            offsetDelta: 0,
            prevBoundaries: ResumableBoundaryTable.flat(record, 1),
            idPrefix: '',
          );
      expect(early.converged, isTrue);
      expect(early.convergedNewOffset, more);
      expect(early.phase1.omittedFrom, (
        offset: converging.indexOf(': def3'),
        line: 4,
        lineCount: 8,
      ));
      expect(early.phase1.blocks.single, isA<RawDefinitionList>());
    });

    // Mutation: slice the raw source with the normalized offset; the CRLF
    // oracle reddens (the cut lands six units early, inside `p2`).
    test('CRLF and BOM sources count the rest as spans count offsets', () {
      final MarkdownEngine three = _engine(3);
      const String crlf = '# H\r\n\r\np1\r\n\r\np2\r\n\r\np3\r\n';
      final MarkdownDocument crlfDoc = three.parse(crlf);
      _expectRest(crlfDoc, offset: 13, line: 7);
      expect(crlfDoc.sourceOffsetOf(crlfDoc.omittedRest!.startOffset), 19);
      _expectPrefixOracle(three, crlfDoc);

      const String bom = '﻿# H\n\np1\n\np2\n\np3\n';
      final MarkdownDocument bomDoc = three.parse(bom);
      _expectRest(bomDoc, offset: 14, line: 7);
      _expectPrefixOracle(three, bomDoc);

      const String both = '﻿# H\r\n\r\np1\r\n\r\np2\r\n\r\np3';
      final MarkdownDocument bothDoc = three.parse(both);
      _expectRest(bothDoc, offset: 14, line: 7);
      expect(bothDoc.omittedRest!.endOffset, 16);
      _expectPrefixOracle(three, bothDoc);
    });

    // Mutation: keep the split's fall-through (return false on the
    // refusal), so the delimiter row joins the paragraph: its span reaches
    // line 5 and the oracle text gains `|---|`.
    test('a refused table split leaves the paragraph before the delimiter '
        'row', () {
      final MarkdownEngine two = _engine(2);
      const String source = 'a\n\nx\n| h |\n|---|\n| c |\n\nmore\n';
      final MarkdownDocument doc = two.parse(source);
      expect(doc.blocks.length, 2);
      final MarkdownBlockNode para = doc.blocks[1];
      expect(para, isA<ParagraphNode>());
      expect(para.span.startLine, 3);
      expect(para.span.endLine, 4);
      expect(para.span.endOffset, 11);
      _expectRest(doc, offset: 11, line: 5);
      _expectPrefixOracle(two, doc);
    });

    // Mutation: record nothing where the frontmatter is dropped; the loop
    // stop then records line 4 (`# H`), not the frontmatter's start.
    test('a frontmatter dropped at maxBlocks 0 starts the rest', () {
      final MarkdownEngine none = _engine(0);
      const String source = '---\na: 1\n---\n# H\n';
      final MarkdownDocument doc = none.parse(source);
      expect(doc.blocks, isEmpty);
      _expectRest(doc, offset: 0, line: 1);
      _expectPrefixOracle(none, doc);

      final MarkdownDocument bomDoc = none.parse('﻿$source');
      expect(bomDoc.blocks, isEmpty);
      expect(bomDoc.omittedRest!.startLine, 1);
      _expectPrefixOracle(none, bomDoc);
    });

    // Mutation: record nothing at the top-level slot cut; the line loop
    // admits both blocks (the frontmatter takes no block count), so no
    // other site records and the fact is null.
    test('the first top-level slot past the budget starts the rest', () {
      final MarkdownEngine two = _engine(2);
      const String source = '---\na: 1\n---\n# H\n\np1\n';
      final MarkdownDocument doc = two.parse(source);
      expect(doc.blocks.length, 2);
      _expectRest(doc, offset: source.indexOf('p1'), line: 6);
      _expectPrefixOracle(two, doc);
    });

    // Mutation: pass no fact at the incremental fallback's full parse;
    // every edit whose result has a rest reddens.
    test('incremental edits across maxBlocks equal a full parse', () {
      final MarkdownEngine three = _engine(3);
      final IncrementalMarkdownParser incremental = IncrementalMarkdownParser(
        engine: three,
      );
      // [sameIds]: the edit kept every block id a full parse gives, so the
      // documents compare equal as a whole; an edit that removes a block
      // carries the later blocks' ids, which a full parse numbers afresh.
      void expectSame(
        IncrementalParseResult result,
        String source, {
        bool sameIds = true,
      }) {
        final MarkdownDocument full = three.parse(source);
        expect(result.document.omittedRest, full.omittedRest, reason: source);
        expect(
          result.document.toJson()['omittedRest'],
          full.toJson()['omittedRest'],
          reason: source,
        );
        expect(result.document.toHtml(), full.toHtml(), reason: source);
        expect(_rendered(result.document), _rendered(full), reason: source);
        if (sameIds) {
          expect(result.document, full, reason: source);
        }
      }

      const String fits = '# H\n\np1\n\np2\n';
      final IncrementalParseResult r0 = incremental.parseIncremental(fits);
      expect(r0.document.omittedRest, isNull);

      // Adding the block past the budget.
      const String over = '# H\n\np1\n\np2\n\np3\n';
      final IncrementalParseResult r1 = incremental.parseIncremental(
        over,
        previousResult: r0,
        edit: const MarkdownTextEdit(
          startOffset: fits.length,
          oldEndOffset: fits.length,
          newEndOffset: over.length,
        ),
      );
      expect(r1.document.omittedRest, isNotNull);
      expectSame(r1, over);

      // Removing a block so the rest fits.
      const String fitsAgain = '# H\n\np2\n\np3\n';
      final IncrementalParseResult r2 = incremental.parseIncremental(
        fitsAgain,
        previousResult: r1,
        edit: const MarkdownTextEdit(
          startOffset: 5,
          oldEndOffset: 9,
          newEndOffset: 5,
        ),
      );
      expect(r2.document.omittedRest, isNull);
      expectSame(r2, fitsAgain, sameIds: false);

      // A list, two blocks, with one slot left.
      const String two = 'p1\n\np2\n';
      final IncrementalParseResult r3 = incremental.parseIncremental(two);
      const String listed = 'p1\n\np2\n\n- a\n';
      final IncrementalParseResult r4 = incremental.parseIncremental(
        listed,
        previousResult: r3,
        edit: const MarkdownTextEdit(
          startOffset: two.length,
          oldEndOffset: two.length,
          newEndOffset: listed.length,
        ),
      );
      expect(r4.document.omittedRest!.startLine, 5);
      expectSame(r4, listed);

      // An edit before the rest of a document that keeps it.
      const String edited = '# Heading\n\np1\n\np2\n\np3\n';
      final IncrementalParseResult r5 = incremental.parseIncremental(
        edited,
        previousResult: r1,
        edit: const MarkdownTextEdit(
          startOffset: 3,
          oldEndOffset: 3,
          newEndOffset: 9,
        ),
      );
      expect(r5.document.omittedRest!.startOffset, 19);
      expectSame(r5, edited);

      // An edit that leaves the normalized source as it is (a line feed
      // written as CRLF) keeps the previous document's rest. Mutation: pass
      // no fact where the unchanged document is rewrapped; this reddens.
      const String crlf = '# H\r\n\np1\n\np2\n\np3\n';
      final IncrementalParseResult r6 = incremental.parseIncremental(
        crlf,
        previousResult: r1,
        edit: const MarkdownTextEdit(
          startOffset: 3,
          oldEndOffset: 3,
          newEndOffset: 4,
        ),
      );
      expect(r6.document.omittedRest!.startOffset, 13);
      expectSame(r6, crlf);
    });

    // Mutation: write `omittedRest` always (null when unset); the document
    // with no rest reddens.
    test('toJson writes the rest exactly when it is set', () {
      final MarkdownEngine three = _engine(3);
      final Map<String, Object?> cut = three
          .parse('# H\n\np1\n\np2\n\np3\n')
          .toJson();
      expect(cut['omittedRest'], <String, Object?>{
        'startOffset': 13,
        'startLine': 7,
      });
      final Map<String, Object?> whole = three
          .parse('# H\n\np1\n\np2\n')
          .toJson();
      expect(whole.containsKey('omittedRest'), isFalse);
    });

    // Mutation: leave the rest out of `==`; the two documents compare
    // equal.
    test('documents that differ only in the rest are not equal', () {
      final MarkdownEngine three = _engine(3);
      const String source = '# H\n\np1\n\np2\n\np3\n';
      final MarkdownDocument cut = three.parse(source);
      MarkdownDocument build({required bool withRest}) => createFrozenDocument(
        source: source,
        options: cut.options,
        blocks: cut.blocks,
        normalizedSource: source,
        omittedFrom: withRest ? (offset: 13, line: 7, lineCount: 7) : null,
      );
      final MarkdownDocument withRest = build(withRest: true);
      final MarkdownDocument without = build(withRest: false);
      expect(withRest.omittedRest, cut.omittedRest);
      expect(without.omittedRest, isNull);
      expect(withRest == without, isFalse);
      expect(withRest, build(withRest: true));
      expect(withRest.hashCode, build(withRest: true).hashCode);

      // Mutation: pass no fact where a document's blocks are replaced; the
      // copy loses its rest.
      final MarkdownDocument copy = replaceDocumentBlocks(
        cut,
        blocks: List<MarkdownBlockNode>.of(cut.blocks),
      );
      expect(identical(copy, cut), isFalse);
      expect(copy.omittedRest, cut.omittedRest);
      expect(copy, cut);
    });
  });

  group('maxBlocks rest, definition lists', () {
    // [source] under `maxBlocks: [maxBlocks]` keeps the definition list of
    // [term] with the definitions [kept] (each one body's rendered text),
    // and its rest starts at the start of the line that holds [restLine]
    // (the first such line at or after [from]), the document being the
    // parse of the source before that line.
    void expectListCut(
      String source,
      int maxBlocks, {
      required String restLine,
      int from = 0,
      required List<String> kept,
    }) {
      final MarkdownEngine engine = _engine(maxBlocks);
      final MarkdownDocument doc = engine.parse(source);
      final int at = source.indexOf(restLine, from);
      expect(at, greaterThan(0), reason: source);
      final int lineStart = source.lastIndexOf('\n', at - 1) + 1;
      _expectRest(doc, offset: lineStart, line: _lineAt(source, lineStart));
      _expectPrefixOracle(engine, doc);
      final DefinitionListNode list = doc.blocks.last as DefinitionListNode;
      expect(
        <String>[
          for (final List<MarkdownBlockNode> body
              in list.groups.last.definitions)
            body.map((MarkdownBlockNode b) => b.toPlainText().trim()).join('|'),
        ],
        kept,
        reason: source,
      );
    }

    // Mutation: refuse in the line reader without the cut; `after` stays
    // as a paragraph past the rest and the oracle reddens.
    test('a refused definition ends the list and the blocks after it', () {
      const String source = 'Term\n: def1\n: def2\n\nafter\n';
      expectListCut(source, 2, restLine: ': def2', kept: <String>['def1']);
      final MarkdownDocument doc = _engine(2).parse(source);
      expect(doc.blocks.single, isA<DefinitionListNode>());
      expect(doc.omittedRest!.startLine, 3);
    });

    // The cut leaves the block count and the boundary records of the
    // parse of the source before the rest (the oracle compares both); the
    // line loop records `more`, idle after `after` closed the list's run.
    // Mutations: keep the line loop's charges for `after` and `more`,
    // which the cut removes (the count is 3, the prefix's 1); keep the
    // boundary record at `more` (a record past the rest).
    test('the cut returns the charges and records past the rest', () {
      const String source = 'Term\n: def1\n: def2\n\nafter\n\nmore\n';
      final MarkdownDocument doc = _engine(3).parse(source);
      expect(documentTotalBlockCount(doc), 1);
      final ResumableBoundaryTable table = cachedResumableBoundaries(doc)!;
      expect(
        table.offsetAt(table.length - 1),
        lessThan(source.indexOf(': def2')),
      );
      expectListCut(source, 3, restLine: ': def2', kept: <String>['def1']);
    });

    // Once a definition is refused the pass takes no further block: the
    // indented code block and the `:` paragraph after the refused line go
    // in the cut. Mutation: keep taking blocks after the refusal (drop the
    // refusal test from the taking loop); the code block continues def2's
    // body past the rest, and def4 comes back.
    test(
      'a refused definition in a follow-up paragraph takes nothing more',
      () {
        const String source =
            'Term\n: def1\n\n: def2\n: def3\n\n    code\n\n: def4\n';
        for (final int maxBlocks in <int>[3, 4]) {
          expectListCut(
            source,
            maxBlocks,
            restLine: ': def3',
            kept: <String>['def1', 'def2'],
          );
        }
      },
    );

    // A body cut by its parse drops the definitions after it with their
    // charges; the count is the prefix parse's (the oracle compares it).
    // Mutations: return no charge for the dropped definitions (a count of
    // 2 where the prefix has 1, both cases); return one charge fewer when
    // no definition is kept (`kept` in place of at least one; the count is
    // 0 in the second case).
    test('a body cut drops the later definitions with their charges', () {
      expectListCut(
        'Term\n: def1\n    > q\n: def2\n',
        3,
        restLine: '    > q',
        kept: <String>['def1'],
      );
      final MarkdownEngine two = _engine(2);
      const String source = 'Term\n: > q\n: def2\n';
      final MarkdownDocument doc = two.parse(source);
      expect(doc.blocks.single, isA<ParagraphNode>());
      _expectRest(doc, offset: 5, line: 2);
      expect(documentTotalBlockCount(doc), 1);
      _expectPrefixOracle(two, doc);
    });

    // One reusable parser parses two documents: the second is cut at a
    // refused definition and uses an abbreviation only the first defined,
    // with an abbreviation definition past its rest. Mutation: keep the
    // log of the abbreviation definitions across parses; the cut takes the
    // first document's definition back into the second.
    test('a reused parser logs only its own abbreviation definitions', () {
      final MarkdownOptions options = MarkdownOptions(
        budgets: MarkdownBudgets(maxBlocks: 2),
      );
      final ReusableNormalizedBlockParser parser =
          ReusableNormalizedBlockParser(options);
      expect(
        parser.parse('*[ABBR]: First\n\nTerm\n: ABBR\n').abbreviations,
        <String, String>{'ABBR': 'First'},
      );
      const String source = 'Term\n: ABBR\n: def2\n\n*[OTHER]: x\n';
      final Phase1Result second = parser.parse(source);
      expect(second.omittedFrom?.offset, source.indexOf(': def2'));
      expect(second.abbreviations, isEmpty);
      expect(
        second.abbreviations,
        parseNormalizedBlocks(source, options).abbreviations,
      );
    });

    // Mutation: keep the line loop's charge for the absorbed code block as
    // well as the body's; the body's second block is refused and the
    // document gains a rest. The sub-parse's one-block allowance is not
    // reachable once charges match (a body is parsed with at least one
    // slot), which an assertion in the body parse guards.
    test('an absorbed code block returns its slot to its body', () {
      const String source = 'Term\n: def1\n\n    code\n';
      final MarkdownDocument doc = _engine(2).parse(source);
      expect(doc.omittedRest, isNull);
      final MarkdownDocument whole = MarkdownEngine().parse(source);
      expect(_blockTree(doc.blocks), _blockTree(whole.blocks));
      expect(doc.toHtml(), whole.toHtml());
      expect(
        (doc.blocks.single as DefinitionListNode)
            .groups
            .single
            .definitions
            .single
            .length,
        2,
      );
    });

    // The body's sub-parse stops with nothing refused, text after it.
    // Mutation: record the mapped first character of the line instead of
    // its start; the offset lands four columns into the line.
    test('a code body cut by its sub-parse starts the rest at its line', () {
      expectListCut(
        'Term\n: def1\n\n    a\n\n    b\n',
        2,
        restLine: '    b',
        kept: <String>['def1|a'],
      );
      expectListCut(
        'Term\n: def1\n\n    a\n\n    b\n\nafter\n',
        2,
        restLine: '    b',
        kept: <String>['def1|a'],
      );
    });

    // The body's sub-parse refuses a line (its mapped loop position).
    // Mutation: record the mapped first character of the line instead of
    // its start; the offset lands four columns into the line.
    test('a code body refused by its sub-parse starts the rest at its '
        'line', () {
      expectListCut(
        'Term\n: def1\n\n    > # h\n\nafter\n',
        2,
        restLine: '    > # h',
        kept: <String>['def1'],
      );
      expectListCut(
        'Term\n: def1\n\n    a\n    > # h\n\nafter\n',
        3,
        restLine: '    > # h',
        kept: <String>['def1|a'],
      );
    });

    // Mutation: record the mapped first character of the refused line
    // instead of its start; the offset lands after the two spaces.
    test('a refused line of a follow-up paragraph with leading spaces', () {
      expectListCut(
        'Term\n: def1\n\n  : def2\n  : def3\n\nafter\n',
        2,
        restLine: '  : def3',
        kept: <String>['def1', 'def2'],
      );
    });

    // Mutation: count the lines of the paragraph's text from its start
    // line; the text lost a line before the refused one, so the rest
    // starts at line 3.
    test('a term paragraph whose text lost lines', () {
      expectListCut(
        '[r]: /u\nTerm\n: def1\n: def2\n\nafter\n',
        2,
        restLine: ': def2',
        kept: <String>['def1'],
      );
      expectListCut(
        'Term\n: def1\n*[ABBR]: Full\n: def2\n\nafter\n',
        2,
        restLine: ': def2',
        kept: <String>['def1'],
      );
      expect(
        _engine(2)
            .parse('[r]: /u\nTerm\n: def1\n: def2\n\nafter\n')
            .omittedRest!
            .startLine,
        4,
      );
    });

    // A body line refused inside the paragraph that holds the body: the
    // body ends where the paragraph's text ends before that line, which
    // leaves out the abbreviation definition the paragraph removed.
    // Mutation: parse the body again to the refused line's start; the body
    // paragraph then spans the definition line.
    test('a body cut inside its paragraph ends with the paragraph text', () {
      expectListCut(
        'Term\n: d\n*[A]: T\n    - s\n',
        1,
        restLine: '    - s',
        kept: <String>['d'],
      );
      expectListCut(
        'Term\n: d\n*[A]: T\n    - s\n\nafter\n',
        2,
        restLine: '    - s',
        kept: <String>['d'],
      );
    });

    // Mutation: cut after the container pass; the `<details>` closes over
    // the list and its span reaches past the rest.
    test('the cut runs before the container pass', () {
      const String source = '<details>\n\nTerm\n: def1\n: def2\n\n</details>\n';
      final MarkdownEngine engine = _engine(3);
      final MarkdownDocument doc = engine.parse(source);
      expect(doc.blocks.whereType<DetailsBlockNode>(), isEmpty);
      _expectRest(doc, offset: source.indexOf(': def2'), line: 5);
      _expectPrefixOracle(engine, doc);
    });

    // A body refused at its first line drops its definition and returns
    // its charge; with no definition kept the term lines stay a paragraph.
    // Mutation: keep the refused definition with an empty body (the list
    // keeps a definition the prefix does not hold).
    test('a body refused at its first line drops its definition', () {
      final MarkdownEngine one = _engine(1);
      const String alone = 'Term\n: > # h\n\nafter\n';
      final MarkdownDocument doc = one.parse(alone);
      expect(doc.blocks.single, isA<ParagraphNode>());
      _expectRest(doc, offset: 5, line: 2);
      _expectPrefixOracle(one, doc);

      expectListCut(
        'Term\n: d1\n: > # h\n',
        2,
        restLine: ': > # h',
        kept: <String>['d1'],
      );
      expectListCut(
        'Term\n: d1\n\n[x]: /u\n: > # h\n',
        2,
        restLine: ': > # h',
        kept: <String>['d1'],
      );
    });

    // The blocks the pass builds before a refusal take the ids the parse
    // of the source before the rest gives them. Mutation: leave the ids
    // the line loop gave the blocks past the rest counted; every list
    // takes an id past the prefix parse's.
    test('lists before a refusal take the ids of the parse before the '
        'rest', () {
      expectListCut(
        'T1\n: a\n\nT2\n: b\n: c\n\nafter\n',
        3,
        restLine: ': c',
        kept: <String>['b'],
      );
      expectListCut(
        'T1\n: a\n\np\n\nT2\n: b\n: c\n\nafter\n',
        4,
        restLine: ': c',
        kept: <String>['b'],
      );
      expectListCut(
        'T1\n:\n\np\n\nT2\n: b\n: c\n\nafter\n\nmore\n',
        4,
        restLine: ': c',
        kept: <String>['b'],
      );
    });

    // The ids and blocks before the rest are read from the top-level blocks
    // the line loop opened: a setext heading took an id and a block for the
    // paragraph it replaced, and a table a paragraph became in place took a
    // second id. Mutations: count one id and block for the setext heading
    // (the list takes `b-5`, one below the prefix parse's `b-6`); count no
    // id for the table's conversion (the same); count the conversion as a
    // block too (the cut leaves 3 blocks counted, the prefix's 4).
    test('the counts before the rest take a setext heading and a table a '
        'paragraph became', () {
      const String source =
          'Setext\n===\n\n| a |\n| - |\n\nT1\n: a\n: b\n\nafter\n\nmore\n';
      for (final int maxBlocks in <int>[4, 6]) {
        expectListCut(source, maxBlocks, restLine: ': b', kept: <String>['a']);
        final MarkdownDocument doc = _engine(maxBlocks).parse(source);
        expect(
          <String>[
            for (final MarkdownBlockNode block in doc.blocks) block.blockId,
          ],
          <String>['b-2', 'b-4', 'b-6'],
        );
        expect(documentTotalBlockCount(doc), 4);
      }
    });

    // Mutation: leave the ids of the dropped top-level slots counted; the
    // list takes an id past the prefix parse's.
    test('a top-level slot cut returns the ids of the slots it drops', () {
      final MarkdownEngine two = _engine(2);
      const String source = '---\na: 1\n---\nTerm\n: d\n\np1\n';
      final MarkdownDocument doc = two.parse(source);
      _expectRest(doc, offset: source.indexOf('p1'), line: 7);
      _expectPrefixOracle(two, doc);
    });

    // Definitions past the rest define nothing. Mutations: keep the link,
    // footnote or abbreviation definitions past the rest (the kept
    // definition renders a link, a footnote or an abbreviation the prefix
    // does not); rebuild the abbreviations without the earlier definition
    // a later one replaced (the abbreviation loses its title).
    test('definitions past the rest define nothing', () {
      expectListCut(
        'Term\n: [x] [^1] ABBR\n: def2\n\n[x]: /u\n\n[^1]: n\n\n'
        '*[ABBR]: Full\n',
        5,
        restLine: ': def2',
        kept: <String>['[x] [^1] ABBR'],
      );
      expectListCut(
        '*[ABBR]: One\n\nTerm\n: ABBR\n: def2\n\n*[ABBR]: Two\n',
        3,
        restLine: ': def2',
        kept: <String>['ABBR'],
      );
      final MarkdownDocument doc = _engine(
        3,
      ).parse('*[ABBR]: One\n\nTerm\n: ABBR\n: def2\n\n*[ABBR]: Two\n');
      expect(doc.toHtml(), contains('title="One"'));
    });

    // Mutation: pass no fact at the incremental fallback's full parse; the
    // edit that makes the list cross the budget loses its rest.
    test('an incremental edit that makes a list cross maxBlocks', () {
      final MarkdownEngine two = _engine(2);
      final IncrementalMarkdownParser incremental = IncrementalMarkdownParser(
        engine: two,
      );
      const String fits = 'Term\n: def1\n\nafter\n';
      final IncrementalParseResult r0 = incremental.parseIncremental(fits);
      expect(r0.document.omittedRest, isNull);
      const String over = 'Term\n: def1\n: def2\n\nafter\n';
      final IncrementalParseResult r1 = incremental.parseIncremental(
        over,
        previousResult: r0,
        edit: const MarkdownTextEdit(
          startOffset: 12,
          oldEndOffset: 12,
          newEndOffset: 19,
        ),
      );
      final MarkdownDocument full = two.parse(over);
      expect(r1.document.omittedRest, full.omittedRest);
      expect(r1.document.omittedRest!.startLine, 3);
      expect(r1.document.toJson()['omittedRest'], full.toJson()['omittedRest']);
      expect(r1.document.toHtml(), full.toHtml());
      expect(_rendered(r1.document), _rendered(full));
      // The edit keeps the list's identity, so its id is the one the
      // previous document gave it; everything else is the full parse's.
      List<String> withoutIds(MarkdownDocument doc) => <String>[
        for (final String line in _blockTree(doc.blocks))
          line.replaceFirst(RegExp(r' \S+ (?=\d+\.\.)'), ' '),
      ];
      expect(withoutIds(r1.document), withoutIds(full));
    });

    // The boundary records after a list count the blocks the parse of the
    // source before each record opens, with a list whose absorbed code
    // block adds no block to its body (a net change of -1). Mutation:
    // credit only a positive net change; the records after the list count
    // the absorbed block's slot.
    test('boundary block counts after a list whose body absorbed a code '
        'block', () {
      final MarkdownEngine engine = MarkdownEngine();
      for (final String source in <String>[
        'Term\n: ~~~\n\n    y\n\nafter\n\nmore\n',
        'Term\n: def\n\n    code\n\nafter\n\nmore\n',
        'Term\n: - a\n\n      b\n\nafter\n\nmore\n',
      ]) {
        final MarkdownDocument doc = engine.parse(source);
        final ResumableBoundaryTable table = cachedResumableBoundaries(doc)!;
        expect(table.length, greaterThan(1), reason: source);
        for (int q = 0; q < table.length; q++) {
          final int offset = table.offsetAt(q);
          expect(
            table.blocksBeforeAt(q),
            documentTotalBlockCount(engine.parse(source.substring(0, offset))),
            reason: '$source record at $offset',
          );
        }
      }
    });
  });

  group('maxBlocks rest, streamed', () {
    // A streamed document carries the rest a full parse of the buffer
    // gives after every append and after finish: from a tail parse's own
    // refusal, or, once a stop at a terminated line leaves appends
    // unparsed, from the first text appended after it. A CRLF source's
    // finished document defers its normalized source, so its rest's end
    // is mapped from the raw length. Mutations: pass no rest where the
    // tail document is published (every case with a rest reddens); pass
    // none where finish publishes the parsed tail (the finished cases
    // redden); map the deferred end to 0 (the CRLF cases' finished
    // documents redden).
    final List<(String, int)> sources = <(String, int)>[
      for (final _Case c in _siteCases) (c.source, c.maxBlocks),
      for (final _Case c in _droppedLineCases) (c.source, c.maxBlocks),
      ..._streamedSources,
    ];
    for (final (String source, int maxBlocks) in sources) {
      final String name = source
          .replaceAll('\r', r'\r')
          .replaceAll('\n', r'\n');
      test('streamed by character and by line: $name ($maxBlocks)', () {
        final MarkdownEngine engine = _engine(maxBlocks);
        _expectStreamEqualsFull(engine, _byCharacter(source), 'by character');
        _expectStreamEqualsFull(engine, _byLine(source), 'by line');
      });
    }

    // The stop on a blank line after `p2` leaves the appends after it unparsed;
    // blank chunks add nothing, and the chunk that brings `x` sets the
    // rest at the start of its line, whose spaces arrived in an earlier
    // chunk. Mutations: end the rest where the stop's tail ends (the end
    // offset reddens); count no line end in the appended text (the start
    // and end lines redden).
    test('a stop, blank chunks, then text', () {
      final MarkdownEngine three = _engine(3);
      final StreamingMarkdownController c = StreamingMarkdownController(
        engine: three,
      );
      c.append('# H\n\np1\n\np2\n\n\n');
      expect(c.currentDocument.omittedRest, isNull);
      debugResetStreamingCounters();
      final List<(String, SourceSpan?)> steps = <(String, SourceSpan?)>[
        (' \t\n', null),
        ('  ', null),
        (
          ' x',
          const SourceSpan(
            startOffset: 17,
            endOffset: 21,
            startLine: 9,
            endLine: 9,
          ),
        ),
        (
          '\n',
          const SourceSpan(
            startOffset: 17,
            endOffset: 22,
            startLine: 9,
            endLine: 9,
          ),
        ),
        (
          'more\n',
          const SourceSpan(
            startOffset: 17,
            endOffset: 27,
            startLine: 9,
            endLine: 10,
          ),
        ),
      ];
      for (final (String chunk, SourceSpan? rest) in steps) {
        c.append(chunk);
        final String why = 'after ${chunk.replaceAll('\n', r'\n')}';
        expect(c.currentDocument.omittedRest, rest, reason: why);
        _expectStreamedEqualsFull(three, c.currentDocument, c.buffer, why);
      }
      expect(debugStreamingTailParses, 0, reason: 'the appends are unparsed');
      _expectStreamedEqualsFull(three, c.finish(), c.buffer, 'finish');
    });

    // The spaces of the line open when the stop is recorded belong to the
    // omitted line that `x` completes. Mutation: start the open line where
    // the tail ends; the rest starts at `x`, two units on.
    test('the open line at the stop starts the rest', () {
      final MarkdownEngine one = _engine(1);
      final StreamingMarkdownController c = StreamingMarkdownController(
        engine: one,
      );
      c.append('# H\n   \n  ');
      expect(c.currentDocument.omittedRest, isNull);
      debugResetStreamingCounters();
      c.append('x');
      expect(debugStreamingTailParses, 0, reason: 'the append is unparsed');
      expect(
        c.currentDocument.omittedRest,
        const SourceSpan(
          startOffset: 8,
          endOffset: 11,
          startLine: 3,
          endLine: 3,
        ),
      );
      _expectStreamedEqualsFull(one, c.currentDocument, c.buffer, 'x');
    });

    // The chunk that records the stop also holds the refused line and ends
    // inside it, so the rest's start comes from the tail parse's refusal
    // and its end line is the line the chunk ends on. Mutation: take the
    // end line as `lineAtEnd: phase1.lineCount + 1` for a refusal recorded
    // with the stop (the first span ends on line 5, and after `w` on line
    // 6).
    test('a stop recorded with a refusal on an unterminated line', () {
      final MarkdownEngine one = _engine(1);
      final StreamingMarkdownController c = StreamingMarkdownController(
        engine: one,
      );
      final List<(String, SourceSpan)> steps = <(String, SourceSpan)>[
        (
          '# H\n\nx\ny',
          const SourceSpan(
            startOffset: 5,
            endOffset: 8,
            startLine: 3,
            endLine: 4,
          ),
        ),
        (
          'z',
          const SourceSpan(
            startOffset: 5,
            endOffset: 9,
            startLine: 3,
            endLine: 4,
          ),
        ),
        (
          '\n',
          const SourceSpan(
            startOffset: 5,
            endOffset: 10,
            startLine: 3,
            endLine: 4,
          ),
        ),
        (
          'w',
          const SourceSpan(
            startOffset: 5,
            endOffset: 11,
            startLine: 3,
            endLine: 5,
          ),
        ),
      ];
      for (final (String chunk, SourceSpan rest) in steps) {
        c.append(chunk);
        final String why = 'after ${chunk.replaceAll('\n', r'\n')}';
        expect(c.currentDocument.omittedRest, rest, reason: why);
        _expectStreamedEqualsFull(one, c.currentDocument, c.buffer, why);
      }
      _expectStreamedEqualsFull(one, c.finish(), c.buffer, 'finish');
    });

    // A frontmatter closer appended after a stop restarts the stream at
    // the document start, and the rest is the restarted parse's: the stop
    // under the unclosed opener leaves `p1` out, the closer makes the
    // lines before it frontmatter with nothing left out, and `more` takes
    // a top-level slot past the budget. Mutation: keep the bookkeeping of
    // the discarded stop across the restart (the closer chunk keeps the
    // rest at `p1`).
    test('a frontmatter restart after a stop', () {
      final MarkdownEngine two = _engine(2);
      const String source = '---\na: 1\n\np1\n\np2\n\np3\n---\nafter\n\nmore\n';
      for (final (String mode, List<String> chunks) in <(String, List<String>)>[
        (
          'chunks',
          <String>[
            '---\na: 1\n\np1\n\np2\n\n',
            'p3\n',
            '---\n',
            'after\n',
            '\nmore\n',
          ],
        ),
        ('by character', _byCharacter(source)),
        ('by line', _byLine(source)),
      ]) {
        debugResetStreamingCounters();
        _expectStreamEqualsFull(two, chunks, mode);
        expect(debugStreamingRestartsAfterStop, 1, reason: mode);
      }
    });

    // `replaceText`, `reset` and `finish` after a stop each publish the
    // rest a full parse gives. Mutations: keep the bookkeeping of the
    // discarded stop when `replaceText` or `reset` clears it (the replaced
    // or reset text reports the old rest); end the finished rest where the
    // stop's tail ends.
    test('replaceText, reset and finish after a stop', () {
      final MarkdownEngine three = _engine(3);
      final StreamingMarkdownController c = StreamingMarkdownController(
        engine: three,
      );
      void check(String why) =>
          _expectStreamedEqualsFull(three, c.currentDocument, c.buffer, why);

      c.append('# H\n\np1\n\np2\n\n\n');
      check('stopped');
      c.append('  x\n');
      expect(c.currentDocument.omittedRest, isNotNull);
      check('text after the stop');
      c.replaceText('# H\n\np1\n\np2\n\n\nmore\n\nlast\n');
      expect(c.currentDocument.omittedRest!.startLine, 8);
      check('replaced with a longer rest');
      c.replaceText('# H\n\np2\n\n\n');
      expect(c.currentDocument.omittedRest, isNull);
      check('replaced with no rest');
      c.append('p3\n\n');
      check('appended to the replaced text');
      c.append('p4\n');
      expect(c.currentDocument.omittedRest, isNotNull);
      check('appended past the budget');

      c.reset();
      expect(c.currentDocument.omittedRest, isNull);
      check('reset');
      for (final String chunk in _byCharacter('# H\n\np1\n\np2\n\np3\n')) {
        c.append(chunk);
        check('after reset, ${chunk.replaceAll('\n', r'\n')}');
      }

      c.reset();
      c.append('# H\r\n\r\np1\r\n\r\np2\r\n\r\n\r\n');
      c.append('  x\r\n');
      c.append('more');
      check('CRLF text after the stop');
      final MarkdownDocument finished = c.finish();
      expect(finished.omittedRest, isNotNull);
      _expectStreamedEqualsFull(three, finished, c.buffer, 'finish');
      c.append('\nlast\n');
      check('append after finish');
    });

    // The bookkeeping exists only after a stop. Mutations: hold the
    // bookkeeping from the stream's start (the no-stop stream holds it);
    // start it on every tail parse (the no-stop stream reads its tails).
    test('a stream with no stop keeps no rest bookkeeping', () {
      const String source =
          '# Title\n\nSome *text* here.\n\n- a\n- b\n\n```\ncode\n```\n\n'
          '> quote\n\nTerm\n: def\n';
      debugResetStreamingCounters();
      final StreamingMarkdownController plain = StreamingMarkdownController(
        engine: const MarkdownEngine(),
      );
      expect(debugHasStopRest(plain), isFalse, reason: 'new');
      for (final String chunk in _byCharacter(source)) {
        plain.append(chunk);
        expect(debugHasStopRest(plain), isFalse, reason: plain.buffer);
      }
      plain.finish();
      expect(debugHasStopRest(plain), isFalse, reason: 'finish');
      _expectStreamEqualsFull(
        const MarkdownEngine(),
        _byCharacter(source),
        'no stop',
      );
      expect(debugStreamingStopRestUnits, 0);

      // The stopped stream reads the tail once and each appended chunk.
      final StreamingMarkdownController c = StreamingMarkdownController(
        engine: _engine(1),
      );
      c.append('# H\n\n');
      expect(debugHasStopRest(c), isTrue);
      final int atStop = debugStreamingStopRestUnits;
      expect(atStop, greaterThan(0));
      c.append('x\n');
      expect(debugStreamingStopRestUnits, atStop + 2);
    });
  });

  group('heading ids from bound HeadingNodes', () {
    // Mutations:
    // (a) generate slugs inside `serializeResolvedHtml` from `<h1>`'s text
    //     instead of reading `boundHeading.slug` via `resolveHeadingAtPath` ->
    //     duplicate `# Foo` deduplication and incremental edit above the HTML
    //     block fail.
    // (b) write no `id=` on a heading inside `<td>` -> the outline's slug for a
    //     table-cell heading has no element to lead to.
    // (c) strip author `id` under `MarkdownHtmlHeadingIds.none` -> author id
    //     disappears.
    test(
      'deduplicates across Markdown and HTML blocks and updates on incremental edit',
      () {
        const MarkdownEngine engine = MarkdownEngine();
        const IncrementalMarkdownParser inc = IncrementalMarkdownParser();
        const MarkdownOptions github = MarkdownOptions.github();
        const String source = '# Foo\n\n<div><h1>Foo</h1></div>\n\n# Foo\n';

        final IncrementalParseResult first = inc.parseIncremental(
          source,
          options: github,
        );
        final String firstHtml = first.document.toHtml();
        expect(firstHtml, contains('<h1 id="user-content-foo">Foo</h1>'));
        expect(
          firstHtml,
          contains('<div><h1 id="user-content-foo-1">Foo</h1></div>'),
        );
        expect(firstHtml, contains('<h1 id="user-content-foo-2">Foo</h1>'));

        const String edited = '# Foo\n\n$source';
        final IncrementalParseResult second = inc.parseIncremental(
          edited,
          previousResult: first,
          options: github,
        );
        final MarkdownDocument fullEdited = engine.parse(
          edited,
          options: github,
        );
        expect(second.document.toHtml(), fullEdited.toHtml());
        expect(
          second.document.toHtml(),
          contains('<div><h1 id="user-content-foo-2">Foo</h1></div>'),
        );
        final HtmlBlockNode firstHtmlBlock = first.document.blocks
            .whereType<HtmlBlockNode>()
            .single;
        final HtmlBlockNode secondHtmlBlock = second.document.blocks
            .whereType<HtmlBlockNode>()
            .single;
        expect(identical(secondHtmlBlock, firstHtmlBlock), isFalse);

        // Incremental edit above `<details><summary>s</summary><h2>A</h2></details>`.
        const String detailsSrc =
            '<details><summary>s</summary><h2>A</h2></details>\n';
        final IncrementalParseResult d1 = inc.parseIncremental(
          detailsSrc,
          options: github,
        );
        expect(d1.document.toHtml(), contains('id="user-content-a"'));
        final IncrementalParseResult d2 = inc.parseIncremental(
          '# A\n\n$detailsSrc',
          previousResult: d1,
          options: github,
        );
        expect(
          d2.document.toHtml(),
          engine.parse('# A\n\n$detailsSrc', options: github).toHtml(),
        );
        expect(d2.document.toHtml(), contains('id="user-content-a-1"'));
        expect(
          identical(d2.document.blocks.last, d1.document.blocks.single),
          isFalse,
        );
      },
    );

    // Mutations:
    // (a) make `rebindCarriedHtmlFragmentHeadings` return its input unchanged
    //     -> inserting or removing `# Foo` before a carried HTML block keeps
    //     the stale heading slug `user-content-foo-1`.
    // (b) make `rebindResolvedHtmlFragmentIds` return its input unchanged ->
    //     `reconcileBlockIds` leaves the carried HTML block's child block IDs
    //     prefixed with the old block ID instead of the reconciled block ID.
    test(
      'rebinds carried HTML fragment headings and resolved fragment block IDs',
      () {
        const MarkdownEngine engine = MarkdownEngine();
        const IncrementalMarkdownParser inc = IncrementalMarkdownParser();
        const MarkdownOptions github = MarkdownOptions.github();

        // Presence of a footnote routes `parseIncremental` through the windowed
        // fallback path where `FallbackIdCarryOver` carries the unchanged
        // `HtmlBlockNode` and calls `rebindCarriedHtmlFragmentHeadings`.
        const String baseWithFootnote =
            '# Foo\n\n<div><h1>Foo</h1></div>\n\nRef[^1].\n\n[^1]: Note.\n';
        final IncrementalParseResult first = inc.parseIncremental(
          baseWithFootnote,
          options: github,
        );
        expect(
          first.document.toHtml(),
          contains('<div><h1 id="user-content-foo-1">Foo</h1></div>'),
        );

        const String withExtraHeading = '# Foo\n\n$baseWithFootnote';
        final IncrementalParseResult second = inc.parseIncremental(
          withExtraHeading,
          previousResult: first,
          options: github,
        );
        expect(second.reusedBlockCount, 0);
        expect(
          second.document.toHtml(),
          contains('<div><h1 id="user-content-foo-2">Foo</h1></div>'),
        );
        final HtmlBlockNode firstHtml = first.document.blocks
            .whereType<HtmlBlockNode>()
            .single;
        final HtmlBlockNode secondHtml = second.document.blocks
            .whereType<HtmlBlockNode>()
            .single;
        expect(secondHtml.blockId, firstHtml.blockId);
        expect(identical(secondHtml, firstHtml), isFalse);

        final IncrementalParseResult third = inc.parseIncremental(
          baseWithFootnote,
          previousResult: second,
          options: github,
        );
        expect(third.reusedBlockCount, 0);
        expect(
          third.document.toHtml(),
          contains('<div><h1 id="user-content-foo-1">Foo</h1></div>'),
        );

        void expectUniqueAndPrefixed(
          MarkdownDocument doc,
          HtmlBlockNode htmlBlock,
        ) {
          final List<String> allIds = <String>[];
          void collectIds(List<MarkdownBlockNode> list) {
            for (final MarkdownBlockNode b in list) {
              allIds.add(b.blockId);
              switch (b) {
                case HtmlBlockNode():
                  collectIds(b.resolvedBlocks);
                case AlignedBlockNode():
                  collectIds(b.children);
                case BlockQuoteNode():
                  collectIds(b.children);
                case DetailsBlockNode():
                  collectIds(b.children);
                default:
                  break;
              }
            }
          }

          collectIds(doc.blocks);
          expect(allIds.toSet().length, allIds.length);
          final String expectedPrefix = '${htmlBlock.blockId}-';
          final List<String> childIds = <String>[];
          void collectChildIds(List<MarkdownBlockNode> list) {
            for (final MarkdownBlockNode b in list) {
              childIds.add(b.blockId);
              if (b is AlignedBlockNode) {
                collectChildIds(b.children);
              }
            }
          }

          collectChildIds(htmlBlock.resolvedBlocks);
          expect(childIds, isNotEmpty);
          for (final String id in childIds) {
            expect(id, startsWith(expectedPrefix));
          }
        }

        // `reconcileBlockIds` pairs an `HtmlBlockNode` whose heading slugs stay
        // equal across a block-ID shift and calls `rebindResolvedHtmlFragmentIds`
        // to re-prefix its child IDs onto the preserved `prevHtml.blockId`.
        final MarkdownDocument prevDoc = engine.parse(
          '<div><h1>Foo</h1></div>\n',
          options: github,
        );
        final MarkdownDocument matchedNextDoc = engine.parse(
          '# Bar\n\n<div><h1>Foo</h1></div>\n',
          options: github,
        );
        final HtmlBlockNode prevHtml = prevDoc.blocks.single as HtmlBlockNode;
        final HtmlBlockNode matchedNextHtml =
            matchedNextDoc.blocks[1] as HtmlBlockNode;
        expect(prevHtml.blockId, isNot(matchedNextHtml.blockId));

        final MarkdownDocument reconciledMatched = reconcileBlockIds(
          prevDoc,
          matchedNextDoc,
        );
        final HtmlBlockNode reconciledMatchedHtml =
            reconciledMatched.blocks[1] as HtmlBlockNode;
        expect(reconciledMatchedHtml.blockId, prevHtml.blockId);
        expect(identical(reconciledMatchedHtml, prevHtml), isFalse);
        expect(identical(reconciledMatchedHtml, matchedNextHtml), isFalse);
        expect(
          reconciledMatched.toHtml(),
          contains('<div><h1 id="user-content-foo">Foo</h1></div>'),
        );
        expectUniqueAndPrefixed(reconciledMatched, reconciledMatchedHtml);

        // When an earlier duplicate `# Foo` shifts the HTML heading slug,
        // `reconcileBlockIds` assigns a fresh block ID to the unmatched
        // `HtmlBlockNode` and still calls `rebindResolvedHtmlFragmentIds` to
        // re-prefix its child IDs onto that fresh ID.
        final MarkdownDocument shiftedNextDoc = engine.parse(
          '# Foo\n\n<div><h1>Foo</h1></div>\n',
          options: github,
        );
        final HtmlBlockNode shiftedNextHtml =
            shiftedNextDoc.blocks[1] as HtmlBlockNode;
        expect(prevHtml.blockId, isNot(shiftedNextHtml.blockId));

        final MarkdownDocument reconciledShifted = reconcileBlockIds(
          prevDoc,
          shiftedNextDoc,
        );
        final HtmlBlockNode reconciledShiftedHtml =
            reconciledShifted.blocks[1] as HtmlBlockNode;
        // Only the number in its heading's anchor differs: it is the block the
        // heading before it moved.
        expect(reconciledShiftedHtml.blockId, prevHtml.blockId);
        expect(reconciledShiftedHtml.blockId, isNot(shiftedNextHtml.blockId));
        expect(identical(reconciledShiftedHtml, prevHtml), isFalse);
        expect(identical(reconciledShiftedHtml, shiftedNextHtml), isFalse);
        expect(
          reconciledShifted.toHtml(),
          contains('<div><h1 id="user-content-foo-1">Foo</h1></div>'),
        );
        expectUniqueAndPrefixed(reconciledShifted, reconciledShiftedHtml);
      },
    );

    test(
      'preserves heading-group slugs, author ids, headingIds: none, table-cell '
      'ids, custom idPrefix, and past-bound no-shift',
      () {
        const MarkdownEngine engine = MarkdownEngine();
        const MarkdownOptions github = MarkdownOptions.github();

        // Heading group: slug combines heading and inner table cell text.
        final String groupHtml = engine.renderToHtml(
          '<div><h1>Head <table><tr><td>Cell</td></tr></table></h1></div>\n',
          options: github,
        );
        expect(groupHtml, contains('<h1 id="user-content-head-cell">'));

        // Author-id heading: lowercased under github, case-preserved under
        // gfm slug style, and retained under MarkdownHtmlHeadingIds.none while
        // generated slug ids are stripped.
        const String authorHeading =
            '<div><h2 id="Custom_ID">Ignored Text</h2></div>\n';
        final MarkdownDocument authorGithubDoc = engine.parse(
          authorHeading,
          options: github,
        );
        expect(
          authorGithubDoc.toHtml(),
          '<div><h2 id="user-content-custom_id">Ignored Text</h2></div>\n',
        );
        expect(
          engine.renderToHtml(
            authorHeading,
            options: const MarkdownOptions(resolveHtml: true),
          ),
          '<div><h2 id="user-content-Custom_ID">Ignored Text</h2></div>\n',
        );
        expect(
          authorGithubDoc.toHtml(
            render: const MarkdownHtmlRenderOptions(
              headingIds: MarkdownHtmlHeadingIds.none,
            ),
          ),
          '<div><h2 id="user-content-custom_id">Ignored Text</h2></div>\n',
        );

        final MarkdownDocument generatedDoc = engine.parse(
          '<div><h2>Generated</h2></div>\n',
          options: github,
        );
        expect(
          generatedDoc.toHtml(),
          '<div><h2 id="user-content-generated">Generated</h2></div>\n',
        );
        expect(
          generatedDoc.toHtml(
            render: const MarkdownHtmlRenderOptions(
              headingIds: MarkdownHtmlHeadingIds.none,
            ),
          ),
          '<div><h2>Generated</h2></div>\n',
        );

        // A heading inside a table cell takes its id as any other does.
        final String cellHeadingHtml = engine.renderToHtml(
          '<table><tr><td><h1>In Cell</h1></td></tr></table>\n',
          options: github,
        );
        expect(
          cellHeadingHtml,
          contains('<td><h1 id="user-content-in-cell">In Cell</h1></td>'),
        );

        // Custom idPrefix applies to bound heading ids.
        final MarkdownDocument prefixDoc = engine.parse(
          '# Foo\n\n<div><h1>Foo</h1></div>\n',
          options: github,
        );
        final String prefixedHtml = prefixDoc.toHtml(
          render: const MarkdownHtmlRenderOptions(idPrefix: 'p-'),
        );
        expect(prefixedHtml, contains('<h1 id="p-foo">Foo</h1>'));
        expect(prefixedHtml, contains('<div><h1 id="p-foo-1">Foo</h1></div>'));

        // A table-cell heading and the heading after the table each take their
        // own id.
        final String cellThenTopHtml = engine.renderToHtml(
          '<table><tr><td><h2>In Cell</h2></td></tr></table><h2>Top</h2>\n',
          options: github,
        );
        expect(
          cellThenTopHtml,
          contains('<td><h2 id="user-content-in-cell">In Cell</h2></td>'),
        );
        expect(cellThenTopHtml, contains('<h2 id="user-content-top">Top</h2>'));

        // At maxHtmlBlockDepth, leaf headings still bind to their own
        // HeadingNodes without shifting later headings; past maxHtmlBlocks,
        // unconverted headings emit no id.
        final MarkdownDocument deepHeadingDoc = engine.parse(
          '<div>${'<div>' * 31}<h2>Deep</h2>${'</div>' * 31}'
          '<h2>Top</h2></div>\n',
          options: github,
        );
        final String deepHeadingHtml = deepHeadingDoc.toHtml();
        expect(
          deepHeadingHtml,
          contains('<h2 id="user-content-deep">Deep</h2>'),
        );
        expect(deepHeadingHtml, contains('<h2 id="user-content-top">Top</h2>'));
        expect(
          deepHeadingDoc.outline
              .map((MarkdownOutlineItem item) => item.slug)
              .toList(),
          <String>['deep', 'top'],
        );

        final String cappedBlocksHtml = engine.renderToHtml(
          '<h2>A</h2><h2>B</h2>\n',
          options: const MarkdownOptions.github(
            budgets: MarkdownBudgets(maxHtmlBlocks: 1),
          ),
        );
        expect(cappedBlocksHtml, '<h2 id="user-content-a">A</h2><h2>B</h2>\n');
      },
    );
  });

  group('the omission model', () {
    // Mutations: swap the singular and plural words of any counted kind;
    // drop the ellipsis from notice; leave count out of == or hashCode.
    test('each kind names what it left out, singular and plural', () {
      const Map<MarkdownOmissionKind, (String, String)> counted =
          <MarkdownOmissionKind, (String, String)>{
            MarkdownOmissionKind.htmlTableRows: (
              '1 more row omitted',
              '2 more rows omitted',
            ),
            MarkdownOmissionKind.htmlTableColumns: (
              '1 more column omitted',
              '2 more columns omitted',
            ),
            MarkdownOmissionKind.htmlListItems: (
              '1 more item omitted',
              '2 more items omitted',
            ),
            MarkdownOmissionKind.frontmatterEntries: (
              '1 more frontmatter entry omitted',
              '2 more frontmatter entries omitted',
            ),
          };
      for (final MapEntry<MarkdownOmissionKind, (String, String)> entry
          in counted.entries) {
        final MarkdownOmission one = MarkdownOmission(
          kind: entry.key,
          count: 1,
        );
        final MarkdownOmission two = MarkdownOmission(
          kind: entry.key,
          count: 2,
        );
        expect(one.description, entry.value.$1);
        expect(two.description, entry.value.$2);
        expect(one.notice, '\u2026 ${entry.value.$1}');
        expect(two.notice, '\u2026 ${entry.value.$2}');
      }
      const MarkdownOmission blockRest = MarkdownOmission(
        kind: MarkdownOmissionKind.htmlBlockRest,
      );
      const MarkdownOmission documentRest = MarkdownOmission(
        kind: MarkdownOmissionKind.documentRest,
      );
      expect(blockRest.count, 0);
      expect(blockRest.description, 'the rest of this HTML block is omitted');
      expect(blockRest.notice, '\u2026 the rest of this HTML block is omitted');
      expect(documentRest.description, 'the rest of the document is omitted');
      expect(documentRest.notice, '\u2026 the rest of the document is omitted');
      expect(MarkdownOmissionKind.values, <MarkdownOmissionKind>[
        MarkdownOmissionKind.htmlTableRows,
        MarkdownOmissionKind.htmlTableColumns,
        MarkdownOmissionKind.htmlListItems,
        MarkdownOmissionKind.htmlBlockRest,
        MarkdownOmissionKind.frontmatterEntries,
        MarkdownOmissionKind.documentRest,
      ]);

      const MarkdownOmission rows2 = MarkdownOmission(
        kind: MarkdownOmissionKind.htmlTableRows,
        count: 2,
      );
      expect(
        rows2,
        const MarkdownOmission(
          kind: MarkdownOmissionKind.htmlTableRows,
          count: 2,
        ),
      );
      expect(
        rows2.hashCode,
        const MarkdownOmission(
          kind: MarkdownOmissionKind.htmlTableRows,
          count: 2,
        ).hashCode,
      );
      expect(
        rows2,
        isNot(
          const MarkdownOmission(
            kind: MarkdownOmissionKind.htmlTableRows,
            count: 3,
          ),
        ),
      );
      expect(
        rows2.hashCode,
        isNot(
          const MarkdownOmission(
            kind: MarkdownOmissionKind.htmlTableRows,
            count: 3,
          ).hashCode,
        ),
      );
      expect(
        rows2,
        isNot(
          const MarkdownOmission(
            kind: MarkdownOmissionKind.htmlTableColumns,
            count: 2,
          ),
        ),
      );
      expect(rows2.toString(), contains('htmlTableRows'));
      expect(rows2.toString(), contains('2'));
      String words(MarkdownOmission o) => 'cut ${o.count}';
      final MarkdownOmissionText text = words;
      expect(text(rows2), 'cut 2');
    });

    // Mutation: give the base getter a non-empty default, or return a
    // growable list from a counting override.
    test('blocks that leave nothing out report no omissions', () {
      final MarkdownDocument doc = const MarkdownEngine().parse(
        '---\na: 1\n---\n\n# H\n\npara\n\n- item\n\n| a |\n|---|\n| b |\n\n'
        '<p>html</p>\n',
      );
      expect(doc.blocks, hasLength(6));
      for (final MarkdownBlockNode block in doc.blocks) {
        expect(block.omissions, isEmpty, reason: block.runtimeType.toString());
      }
      expect((doc.blocks[0] as FrontmatterNode).omittedEntryCount, 0);
      expect((doc.blocks[3] as ListNode).omittedItemCount, 0);
      expect((doc.blocks[4] as TableNode).omittedColumnCount, 0);
      expect(const ParagraphNode(blockId: 'p').omissions, isEmpty);
      expect(const TableNode(blockId: 't').omittedColumnCount, 0);
      expect(const ListNode(blockId: 'l', ordered: false).omittedItemCount, 0);
      final TableNode capped =
          _convertedBlocks(
                _parseHtml(
                  '<table><tr><td>a</td><td>b</td></tr></table>',
                  const MarkdownOptions(
                    budgets: MarkdownBudgets(maxHtmlTableColumns: 1),
                  ),
                ),
              ).single
              as TableNode;
      expect(
        () => capped.omissions.add(
          const MarkdownOmission(kind: MarkdownOmissionKind.documentRest),
        ),
        throwsUnsupportedError,
      );
    });
  });

  group('counted table omissions', () {
    TableNode tableOf(String html, MarkdownOptions options) => _convertedBlocks(
      _parseHtml(html, options),
    ).whereType<TableNode>().single;

    // Mutations: count the cells the cap skips instead of grid columns ((a)
    // gives 2); sum over rows instead of the widest row ((a) gives 4); count
    // after the clamp to the columns left ((b) gives 0); take the width
    // without the slots a rowspan covers ((e) gives 0); drop the cells past
    // the cap before the grid places them ((a), (b) and (e) give 0).
    test('omittedColumnCount is the widest placed row past the cap', () {
      for (final (String name, MarkdownOptions base) in _readings) {
        final MarkdownOptions cap3 = _withBudgets(
          base,
          const MarkdownBudgets(maxHtmlTableColumns: 3),
        );
        final TableNode a = tableOf(
          '<table><tr><td colspan="3">a</td><td>b</td><td colspan="2">c</td>'
          '</tr><tr><td>1</td><td>2</td><td>3</td><td>4</td></tr></table>',
          cap3,
        );
        expect(a.alignments, hasLength(3), reason: name);
        expect(a.rows, hasLength(2), reason: name);
        for (final List<TableCellNode> row in a.rows) {
          expect(row, hasLength(3), reason: name);
        }
        expect(a.omittedColumnCount, 3, reason: name);
        expect(a.omittedRowCount, 0, reason: name);
        expect(a.omissions, const <MarkdownOmission>[
          MarkdownOmission(
            kind: MarkdownOmissionKind.htmlTableColumns,
            count: 3,
          ),
        ], reason: name);

        final TableNode b = tableOf(
          '<table><tr><td>a</td><td colspan="5">b</td></tr></table>',
          cap3,
        );
        expect(b.omittedColumnCount, 3, reason: name);

        final TableNode e = tableOf(
          '<table><tr><td rowspan="2">A</td><td>B</td><td>C</td></tr>'
          '<tr><td>D</td><td>E</td><td>F</td></tr></table>',
          cap3,
        );
        expect(e.omittedColumnCount, 1, reason: name);
        expect(e.toPlainText(), isNot(contains('F')), reason: name);

        final StringBuffer grid = StringBuffer('<table>');
        for (int r = 0; r < 5; r++) {
          grid.write('<tr>');
          for (int c = 0; c < 6; c++) {
            grid.write('<td>$r$c</td>');
          }
          grid.write('</tr>');
        }
        grid.write('</table>');
        final TableNode both = tableOf(
          grid.toString(),
          _withBudgets(
            base,
            const MarkdownBudgets(maxHtmlTableRows: 3, maxHtmlTableColumns: 4),
          ),
        );
        expect(both.omittedRowCount, 2, reason: name);
        expect(both.omittedColumnCount, 2, reason: name);
        expect(both.omissions, const <MarkdownOmission>[
          MarkdownOmission(kind: MarkdownOmissionKind.htmlTableRows, count: 2),
          MarkdownOmission(
            kind: MarkdownOmissionKind.htmlTableColumns,
            count: 2,
          ),
        ], reason: name);
      }
    });

    // Mutations: return null for a table whose caps leave no cell (c, d
    // red); keep the early false of the row test at a column cap of 0 (the
    // both-zero case counts no row).
    test('a table whose caps leave no cell is kept with its counts', () {
      const String twoByTwo =
          '<table><tr><td>a</td><td>b</td></tr><tr><td>c</td><td>d</td></tr>'
          '</table>';
      for (final (String name, MarkdownOptions base) in _readings) {
        for (final (MarkdownBudgets budgets, int rows, int columns)
            in <(MarkdownBudgets, int, int)>[
              (const MarkdownBudgets(maxHtmlTableColumns: 0), 0, 2),
              (const MarkdownBudgets(maxHtmlTableRows: 0), 2, 0),
              (
                const MarkdownBudgets(
                  maxHtmlTableRows: 0,
                  maxHtmlTableColumns: 0,
                ),
                2,
                0,
              ),
            ]) {
          final String reason = '$name $budgets';
          final MarkdownOptions options = _withBudgets(base, budgets);
          final MarkdownDocument doc = _parseHtml(twoByTwo, options);
          final TableNode table = tableOf(twoByTwo, options);
          expect(table.headers, isEmpty, reason: reason);
          expect(table.rows, isEmpty, reason: reason);
          expect(table.alignments, isEmpty, reason: reason);
          expect(table.omittedRowCount, rows, reason: reason);
          expect(table.omittedColumnCount, columns, reason: reason);
          expect(table.omissions, <MarkdownOmission>[
            if (rows > 0)
              MarkdownOmission(
                kind: MarkdownOmissionKind.htmlTableRows,
                count: rows,
              ),
            if (columns > 0)
              MarkdownOmission(
                kind: MarkdownOmissionKind.htmlTableColumns,
                count: columns,
              ),
          ], reason: reason);
          expect(doc.toHtml, returnsNormally, reason: reason);
          expect(_rendered(doc), isNot(contains('a')), reason: reason);
          expect(doc.renderedTextOf(doc.blocks.single).text, '');
          expect(doc.blockPathAtLine(1), isNotEmpty, reason: reason);
          final MarkdownDocument moved = const MarkdownEngine().parse(
            'Lead\n\n$twoByTwo\n',
            options: options,
          );
          final MarkdownDocument reconciled = reconcileBlockIds(doc, moved);
          final TableNode reconciledTable = _convertedBlocks(
            reconciled,
          ).whereType<TableNode>().single;
          expect(reconciledTable.omittedRowCount, rows, reason: reason);
          expect(reconciledTable.omittedColumnCount, columns, reason: reason);
        }
        final MarkdownDocument empty = _parseHtml(
          '<table></table>',
          _withBudgets(
            base,
            const MarkdownBudgets(maxHtmlTableRows: 0, maxHtmlTableColumns: 0),
          ),
        );
        expect(
          _convertedBlocks(empty).whereType<TableNode>(),
          isEmpty,
          reason: name,
        );
      }
    });

    // Mutations: drop the column count from a shifted copy, from
    // rebindFrozenTable, from reconcile's rebind, or from the content hash
    // or ==.
    test('every copy keeps the counts, and they are content', () {
      for (final (String name, MarkdownOptions base) in _readings) {
        final MarkdownOptions options = _withBudgets(
          base,
          const MarkdownBudgets(maxHtmlTableRows: 1, maxHtmlTableColumns: 1),
        );
        const String html =
            '<table id="t"><tr><td>a</td><td>b</td></tr><tr><td>c</td></tr>'
            '</table>';
        final MarkdownDocument doc = _parseHtml(html, options);
        final TableNode table = tableOf(html, options);
        expect(table.omittedRowCount, 1, reason: name);
        expect(table.omittedColumnCount, 1, reason: name);

        final TableNode shifted = table.shiftSpan(7, 2);
        expect(shifted.omittedRowCount, 1, reason: name);
        expect(shifted.omittedColumnCount, 1, reason: name);
        expect(shifted.omissions, table.omissions, reason: name);
        expect(shifted.contentHash, table.contentHash, reason: name);

        final TableNode rebound = rebindFrozenTable(shifted, blockId: 'x');
        expect(rebound.omittedColumnCount, 1, reason: name);
        expect(rebound.omittedRowCount, 1, reason: name);
        final TableNode reboundCells = rebindFrozenTable(
          table,
          rows: table.rows,
        );
        expect(reboundCells.omittedColumnCount, 1, reason: name);

        final MarkdownDocument moved = const MarkdownEngine().parse(
          'Lead\n\n$html\n',
          options: options,
        );
        final TableNode movedTable = _convertedBlocks(
          reconcileBlockIds(doc, moved),
        ).whereType<TableNode>().single;
        expect(movedTable.omittedColumnCount, 1, reason: name);
        expect(movedTable.omittedRowCount, 1, reason: name);

        // The same cells and span, one column more past the cap.
        const String spanning =
            '<table><tr><td>a</td><td colspan="2">b</td></tr></table>';
        final TableNode narrow = tableOf(
          spanning,
          _withBudgets(
            base,
            const MarkdownBudgets(maxHtmlTableColumns: 2, maxHtmlColspan: 1),
          ),
        );
        final TableNode wide = tableOf(
          spanning,
          _withBudgets(
            base,
            const MarkdownBudgets(maxHtmlTableColumns: 2, maxHtmlColspan: 2),
          ),
        );
        expect(narrow.omittedColumnCount, 0, reason: name);
        expect(wide.omittedColumnCount, 1, reason: name);
        expect(narrow.toPlainText(), wide.toPlainText(), reason: name);
        expect(narrow, isNot(wide), reason: name);
        expect(narrow.contentHash, isNot(wide.contentHash), reason: name);
      }
    });

    // Mutations: leave the column count out of the content hash, ==,
    // hashCode or the no-hash content comparison; drop the counts from either
    // early return of the matched-block rebind (the rebind keeps the
    // previous count).
    test('tables that differ only in a non-zero column count differ', () {
      for (final (String name, MarkdownOptions base) in _readings) {
        for (final String kept in <String>['a', '<p>a</p>']) {
          final String reason = '$name $kept';
          // The same kept cell and span; the spanning cell past the cap
          // reaches one column further under the wider colspan cap.
          final String html =
              '<table><tr><td>$kept</td><td colspan="3">b</td></tr>'
              '<tr><td>c</td></tr></table>';
          TableNode underColspan(int maxHtmlColspan) => tableOf(
            html,
            _withBudgets(
              base,
              MarkdownBudgets(
                maxHtmlTableRows: 1,
                maxHtmlTableColumns: 1,
                maxHtmlColspan: maxHtmlColspan,
              ),
            ),
          );
          final TableNode narrow = underColspan(2);
          final TableNode wide = underColspan(3);
          expect(narrow.omittedRowCount, 1, reason: reason);
          expect(wide.omittedRowCount, 1, reason: reason);
          expect(narrow.omittedColumnCount, 2, reason: reason);
          expect(wide.omittedColumnCount, 3, reason: reason);
          expect(narrow.span, wide.span, reason: reason);
          expect(narrow.rows, wide.rows, reason: reason);
          expect(narrow.headers, wide.headers, reason: reason);

          expect(narrow, isNot(wide), reason: reason);
          expect(narrow.hashCode, isNot(wide.hashCode), reason: reason);
          expect(narrow.contentHash, isNot(wide.contentHash), reason: reason);
          expect(
            blockContentEqualsNoHash(narrow, wide),
            isFalse,
            reason: reason,
          );

          final TableNode toWide =
              rebindMatchedBlock(narrow, wide) as TableNode;
          expect(toWide.blockId, narrow.blockId, reason: reason);
          expect(toWide.omittedRowCount, 1, reason: reason);
          expect(toWide.omittedColumnCount, 3, reason: reason);
          final TableNode toNarrow =
              rebindMatchedBlock(wide, narrow) as TableNode;
          expect(toNarrow.omittedColumnCount, 2, reason: reason);
        }
      }
    });

    // Mutation: convert every recorded cell rather than the placed ones
    // (the cell past the cap spends the block and inline budgets, `after`
    // is dropped and the ids differ).
    test('a cell past the column cap takes no budget and no id', () {
      for (final (String name, MarkdownOptions base) in _readings) {
        // Three blocks and three inlines hold the kept table and `after`.
        final MarkdownOptions options = _withBudgets(
          base,
          const MarkdownBudgets(
            maxHtmlTableColumns: 1,
            maxHtmlBlocks: 3,
            maxHtmlInlines: 3,
          ),
        );
        List<String> idsOf(List<MarkdownBlockNode> blocks) => <String>[
          for (final MarkdownBlockNode block in _descendants(
            blocks,
          )) ...<String>[
            block.blockId,
            if (block is TableNode)
              for (final List<TableCellNode> row in <List<TableCellNode>>[
                block.headers,
                ...block.rows,
              ])
                for (final TableCellNode cell in row)
                  for (final MarkdownBlockNode inner in _descendants(
                    cell.blocks,
                  ))
                    inner.blockId,
          ],
        ];
        final List<MarkdownBlockNode> alone = _convertedBlocks(
          _parseHtml(
            '<table><tr><td><p>a</p></td></tr></table><p>after</p>',
            options,
          ),
        );
        final MarkdownDocument cutDoc = _parseHtml(
          '<table><tr><td><p>a</p></td>'
          '<td><p>x</p><p><b>y</b> <i>z</i></p></td></tr></table>'
          '<p>after</p>',
          options,
        );
        final List<MarkdownBlockNode> cut = _convertedBlocks(cutDoc);
        expect(cut, hasLength(2), reason: name);
        final TableNode table = cut.first as TableNode;
        expect(table.omittedColumnCount, 1, reason: name);
        expect(table.toPlainText(), 'a', reason: name);
        expect(cut.last.toPlainText(), 'after', reason: name);
        expect(_rendered(cutDoc), isNot(contains('x')), reason: name);
        expect(idsOf(cut), idsOf(alone), reason: name);
        expect(idsOf(cut), hasLength(greaterThan(2)), reason: name);
      }
    });
  });

  group('counted list omissions', () {
    ListNode listOf(String html, MarkdownOptions options) => _convertedBlocks(
      _parseHtml(html, options),
    ).whereType<ListNode>().single;

    // Mutations: break at the cap without counting (counts 0); return no
    // node for a list whose items were all omitted (the second list
    // vanishes); count bare content as an item ((b) counts 3).
    test('items past the fragment-wide cap are counted on their list', () {
      for (final (String name, MarkdownOptions base) in _readings) {
        final MarkdownDocument doc = _parseHtml(
          '<ul><li>1</li><li>2</li><li>3</li><li>4</li><li>5</li></ul>'
          '<a id="x"></a><ol><li>6</li></ol><p>after</p>',
          _withBudgets(base, const MarkdownBudgets(maxHtmlListItems: 3)),
        );
        final List<MarkdownBlockNode> blocks = _convertedBlocks(doc);
        final List<ListNode> lists = blocks.whereType<ListNode>().toList();
        expect(lists, hasLength(2), reason: name);
        expect(lists[0].items, hasLength(3), reason: name);
        expect(lists[0].omittedItemCount, 2, reason: name);
        expect(lists[0].omissions, const <MarkdownOmission>[
          MarkdownOmission(kind: MarkdownOmissionKind.htmlListItems, count: 2),
        ], reason: name);
        expect(lists[1].items, isEmpty, reason: name);
        expect(lists[1].ordered, isTrue, reason: name);
        expect(lists[1].omittedItemCount, 1, reason: name);
        expect(_anchorIds(blocks), <String>['x'], reason: name);
        expect(blocks.last.toPlainText(), 'after', reason: name);
        expect(_rendered(doc), isNot(contains('6')), reason: name);

        final ListNode tail = listOf(
          '<ul><li>1</li><li>2</li><li>3</li><li>4</li>tail<li>5</li></ul>',
          _withBudgets(base, const MarkdownBudgets(maxHtmlListItems: 3)),
        );
        expect(tail.items, hasLength(3), reason: name);
        expect(tail.omittedItemCount, 2, reason: name);
        expect(tail.toPlainText(), isNot(contains('tail')), reason: name);

        for (final (int cap, int secondItems, int secondCount)
            in <(int, int, int)>[(3, 1, 1), (2, 0, 2)]) {
          final List<ListNode> siblings = _convertedBlocks(
            _parseHtml(
              '<ul><li>1</li><li>2</li></ul><ul><li>3</li><li>4</li></ul>',
              _withBudgets(base, MarkdownBudgets(maxHtmlListItems: cap)),
            ),
          ).whereType<ListNode>().toList();
          expect(siblings, hasLength(2), reason: '$name cap $cap');
          expect(siblings[0].items, hasLength(2), reason: '$name cap $cap');
          expect(siblings[0].omittedItemCount, 0, reason: '$name cap $cap');
          expect(siblings[1].items, hasLength(secondItems));
          expect(siblings[1].omittedItemCount, secondCount);
        }
      }
    });

    // Mutation: return no node for a list item outside a list past the cap
    // (the second item leaves no count).
    test('an item outside a list past the cap is counted on its own list', () {
      for (final (String name, MarkdownOptions base) in _readings) {
        final MarkdownDocument doc = _parseHtml(
          '<div><li>a</li><li>b</li></div>',
          _withBudgets(base, const MarkdownBudgets(maxHtmlListItems: 1)),
        );
        final List<ListNode> lists = _descendants(
          _convertedBlocks(doc),
        ).whereType<ListNode>().toList();
        expect(lists, hasLength(2), reason: name);
        expect(lists[0].items.single.toPlainText(), 'a', reason: name);
        expect(lists[0].omittedItemCount, 0, reason: name);
        expect(lists[1].items, isEmpty, reason: name);
        expect(lists[1].omittedItemCount, 1, reason: name);
        expect(_rendered(doc), isNot(contains('b')), reason: name);
      }
    });

    // Mutation: convert the bare content attached to an omitted item, or
    // attach it to the last kept item (the tail's inlines exhaust
    // maxHtmlInlines and `after` is dropped, or `bare` joins `kept`).
    test('bare content after an omitted item is omitted with it', () {
      for (final (String name, MarkdownOptions base) in _readings) {
        final MarkdownDocument doc = _parseHtml(
          '<ul><li>kept</li><li>cut</li><span>bare</span> <b>tail</b></ul>'
          '<p>after</p>',
          _withBudgets(
            base,
            const MarkdownBudgets(maxHtmlListItems: 1, maxHtmlInlines: 2),
          ),
        );
        final List<MarkdownBlockNode> blocks = _convertedBlocks(doc);
        final ListNode list = blocks.whereType<ListNode>().single;
        expect(list.items, hasLength(1), reason: name);
        expect(list.items.single.toPlainText(), 'kept', reason: name);
        expect(list.omittedItemCount, 1, reason: name);
        expect(_rendered(doc), isNot(contains('bare')), reason: name);
        expect(_rendered(doc), isNot(contains('tail')), reason: name);
        expect(blocks.last.toPlainText(), 'after', reason: name);
      }
    });

    // Mutations: return no node for an item-less list (the anchor has no
    // list after it, the count is lost); convert the omitted item (its
    // anchor `cut` appears).
    test('a zero-item list keeps an anchor before it and none inside it', () {
      for (final (String name, MarkdownOptions base) in _readings) {
        final MarkdownOptions zero = _withBudgets(
          base,
          const MarkdownBudgets(maxHtmlListItems: 0),
        );
        // The engine reading keeps no anchor for a div id, cap or no cap.
        const String wrappedHtml =
            '<div id=" target "><ul><li>a</li></ul></div>';
        final MarkdownDocument wrapped = _parseHtml(wrappedHtml, zero);
        final List<MarkdownBlockNode> wrappedBlocks = _convertedBlocks(wrapped);
        expect(
          _anchorIds(wrappedBlocks),
          _anchorIds(_convertedBlocks(_parseHtml(wrappedHtml, base))),
          reason: name,
        );
        if (base.resolveHtml) {
          expect(_anchorIds(wrappedBlocks), <String>['target'], reason: name);
        }
        expect(
          _descendants(wrappedBlocks).whereType<ListNode>().single,
          isA<ListNode>()
              .having((ListNode l) => l.items, 'items', isEmpty)
              .having((ListNode l) => l.omittedItemCount, 'count', 1),
          reason: name,
        );

        final MarkdownDocument cut = _parseHtml(
          '<ul><li id="cut">a</li></ul>',
          zero,
        );
        final List<MarkdownBlockNode> cutBlocks = _convertedBlocks(cut);
        expect(_anchorIds(cutBlocks), isEmpty, reason: name);
        final ListNode empty = cutBlocks.single as ListNode;
        expect(empty.items, isEmpty, reason: name);
        expect(empty.omittedItemCount, 1, reason: name);
        expect(cut.toHtml, returnsNormally, reason: name);
        expect(_rendered(cut), '\u2026 1 more item omitted', reason: name);
        expect(cut.blockPathAtLine(1), isNotEmpty, reason: name);
        final MarkdownDocument moved = const MarkdownEngine().parse(
          'Lead\n\n<ul><li id="cut">a</li></ul>\n',
          options: zero,
        );
        expect(
          _convertedBlocks(
            reconcileBlockIds(cut, moved),
          ).whereType<ListNode>().single.omittedItemCount,
          1,
          reason: name,
        );
      }
    });

    // Mutations: drop the count from rebindFrozenListNode, from a shifted
    // copy, from reconcile's rebind or from the re-identification rebuild.
    test('every copy keeps the item count', () {
      for (final (String name, MarkdownOptions base) in _readings) {
        final MarkdownOptions options = _withBudgets(
          base,
          const MarkdownBudgets(maxHtmlListItems: 1),
        );
        const String html = '<ul><li>a</li><li>b</li><li>c</li></ul>';
        final MarkdownDocument doc = _parseHtml(html, options);
        final ListNode list = listOf(html, options);
        expect(list.omittedItemCount, 2, reason: name);

        final ListNode shifted = list.shiftSpan(5, 1);
        expect(shifted.omittedItemCount, 2, reason: name);
        expect(shifted.contentHash, list.contentHash, reason: name);
        expect(
          rebindFrozenListNode(shifted, blockId: 'x').omittedItemCount,
          2,
          reason: name,
        );
        expect(
          rebindFrozenListNode(list, items: list.items).omittedItemCount,
          2,
          reason: name,
        );

        final MarkdownDocument moved = const MarkdownEngine().parse(
          'Lead\n\n$html\n',
          options: options,
        );
        expect(
          _convertedBlocks(
            reconcileBlockIds(doc, moved),
          ).whereType<ListNode>().single.omittedItemCount,
          2,
          reason: name,
        );

        final ListNode three = listOf(
          html,
          _withBudgets(base, const MarkdownBudgets(maxHtmlListItems: 2)),
        );
        expect(three.omittedItemCount, 1, reason: name);
        final ListNode oneKept = rebindFrozenListNode(
          three,
          items: <ListItemNode>[three.items.first],
        );
        expect(oneKept.omittedItemCount, 1, reason: name);
      }
    });

    // Mutations: leave the item count out of ==, hashCode, the content hash
    // or the no-hash content comparison; drop it from the early return of
    // the matched-block rebind (the rebind keeps the previous count) or
    // rebuild the matched list with no count.
    test('lists that differ only in a non-zero item count differ', () {
      for (final (String name, MarkdownOptions base) in _readings) {
        final ListNode source = listOf(
          '<ul><li>a</li><li>b</li></ul>',
          _withBudgets(base, const MarkdownBudgets(maxHtmlListItems: 1)),
        );
        ListNode counted(int omittedItemCount) => createFrozenListNode(
          blockId: source.blockId,
          ordered: source.ordered,
          start: source.start,
          tight: source.tight,
          delimiter: source.delimiter,
          items: source.items,
          span: source.span,
          omittedItemCount: omittedItemCount,
        );
        final ListNode one = counted(1);
        final ListNode two = counted(2);
        expect(one, source, reason: name);
        expect(one, isNot(two), reason: name);
        expect(one.hashCode, isNot(two.hashCode), reason: name);
        expect(one.contentHash, isNot(two.contentHash), reason: name);
        expect(blockContentEqualsNoHash(one, two), isFalse, reason: name);

        final ListNode toTwo = rebindMatchedBlock(one, two) as ListNode;
        expect(toTwo.items, one.items, reason: name);
        expect(toTwo.omittedItemCount, 2, reason: name);
        final ListNode toOne = rebindMatchedBlock(two, one) as ListNode;
        expect(toOne.omittedItemCount, 1, reason: name);
      }
    });

    // A list holds its ordered and tight facts and its item count in one
    // field. Mutations: let the count reach the ordered or tight bit, keep
    // the frozen bit in what ==, hashCode or the content comparison
    // compare, or drop a fact from a shifted copy or a rebind.
    test('ordered, tight and the item count stay apart in every copy', () {
      const String html = '<ul><li>a</li><li>b</li></ul>';
      final ListNode source = listOf(html, const MarkdownOptions.github());
      final List<ListNode> lists = <ListNode>[];
      for (final bool ordered in <bool>[false, true]) {
        for (final bool tight in <bool>[false, true]) {
          for (final int count in <int>[0, 1, 2, 3, 1 << 27]) {
            final ListNode list = createFrozenListNode(
              blockId: source.blockId,
              ordered: ordered,
              start: source.start,
              tight: tight,
              delimiter: source.delimiter,
              items: source.items,
              span: source.span,
              omittedItemCount: count,
            );
            final String reason = '$ordered $tight $count';
            for (final ListNode copy in <ListNode>[
              list,
              list.shiftSpan(3, 1),
              list.shiftSpan(3, 1).shiftSpan(-3, -1),
              rebindFrozenListNode(list.shiftSpan(3, 1), blockId: 'x'),
              rebindFrozenListNode(list, items: list.items),
              rebindMatchedBlock(source, list) as ListNode,
            ]) {
              expect(copy.ordered, ordered, reason: reason);
              expect(copy.tight, tight, reason: reason);
              expect(copy.omittedItemCount, count, reason: reason);
            }
            // The shifted-back copy is not frozen; the list it came from is.
            final ListNode back = list.shiftSpan(3, 1).shiftSpan(-3, -1);
            expect(back, list, reason: reason);
            expect(back.hashCode, list.hashCode, reason: reason);
            expect(back.contentHash, list.contentHash, reason: reason);
            expect(blockContentEqualsNoHash(back, list), isTrue);
            lists.add(list);
          }
        }
      }
      for (int i = 0; i < lists.length; i++) {
        for (int j = 0; j < lists.length; j++) {
          expect(lists[i] == lists[j], i == j, reason: '$i $j');
          expect(
            blockContentEqualsNoHash(lists[i], lists[j]),
            i == j,
            reason: '$i $j',
          );
        }
      }
    });

    // The nesting rule moves the items past the tenth level onto the tenth
    // list, and the cap counts them where they land. Mutation: test the cap
    // after admitting an item (`y` is kept and no list holds a count).
    test('GitHub list nesting counts an item on the list that holds it', () {
      final StringBuffer html = StringBuffer();
      for (int i = 1; i <= 11; i++) {
        html.write('<ul><li>$i');
      }
      html.write('<ul><li>x</li><li>y</li></ul>');
      for (int i = 1; i <= 11; i++) {
        html.write('</li></ul>');
      }
      final List<ListNode> lists = _descendants(
        _convertedBlocks(
          _parseHtml(
            html.toString(),
            const MarkdownOptions.github(
              budgets: MarkdownBudgets(maxHtmlListItems: 12),
            ),
          ),
        ),
      ).whereType<ListNode>().toList();
      final List<ListNode> counted = lists
          .where((ListNode l) => l.omittedItemCount != 0)
          .toList();
      expect(counted, hasLength(1));
      expect(counted.single.omittedItemCount, 1);
      expect(counted.single.items.last.toPlainText(), 'x');
      expect(
        _rendered(
          _parseHtml(
            html.toString(),
            const MarkdownOptions.github(
              budgets: MarkdownBudgets(maxHtmlListItems: 12),
            ),
          ),
        ),
        isNot(contains('y')),
      );
    });
  });

  group('counted frontmatter omissions', () {
    String yamlKeys(int count, {String extra = ''}) {
      final StringBuffer out = StringBuffer('---\n');
      for (int i = 0; i < count; i++) {
        out.write('k$i: $i\n');
      }
      out.write(extra);
      out.write('---\n\nbody\n');
      return out.toString();
    }

    MarkdownFrontmatter frontmatterOf(String source) =>
        const MarkdownEngine().parse(source).frontmatter!;

    // Mutations: skip the count at a refusal site (the key, sequence or
    // TOML counts read 0); count an overwrite of an accepted key (the
    // duplicate case counts 10).
    test(
      'entries past the budget are counted where the budget refuses them',
      () {
        final MarkdownDocument keys = const MarkdownEngine().parse(
          yamlKeys(1030),
        );
        expect(keys.frontmatter!.entries, hasLength(1024));
        expect(keys.frontmatter!.omittedEntryCount, 6);
        final FrontmatterNode node = keys.blocks.first as FrontmatterNode;
        expect(node.omittedEntryCount, 6);
        expect(node.omissions, const <MarkdownOmission>[
          MarkdownOmission(
            kind: MarkdownOmissionKind.frontmatterEntries,
            count: 6,
          ),
        ]);
        expect(keys.toJson()['frontmatter'], isA<Map<String, Object?>>());
        expect(
          (keys.toJson()['frontmatter']! as Map<String, Object?>).keys,
          <String>['format', 'entries'],
        );

        final StringBuffer sequence = StringBuffer('---\nitems:\n');
        for (int i = 0; i < 1030; i++) {
          sequence.write('  - $i\n');
        }
        sequence.write('---\n');
        final MarkdownFrontmatter items = frontmatterOf(sequence.toString());
        expect(items['items'], hasLength(1023));
        expect(items.omittedEntryCount, 7);

        final StringBuffer toml = StringBuffer('+++\n');
        for (int i = 0; i < 1025; i++) {
          toml.write('k$i = $i\n');
        }
        toml.write('+++\n');
        final MarkdownDocument tomlDoc = const MarkdownEngine().parse(
          toml.toString(),
        );
        expect(tomlDoc.frontmatter!.entries, hasLength(1024));
        expect(tomlDoc.frontmatter!.omittedEntryCount, 1);
        expect(
          (tomlDoc.blocks.first as FrontmatterNode).omissions.single.notice,
          '\u2026 1 more frontmatter entry omitted',
        );

        final StringBuffer overwrites = StringBuffer();
        for (int i = 0; i < 10; i++) {
          overwrites.write('k$i: 99\n');
        }
        final MarkdownFrontmatter duplicates = frontmatterOf(
          yamlKeys(1024, extra: overwrites.toString()),
        );
        expect(duplicates.entries, hasLength(1024));
        expect(duplicates['k0'], 99);
        expect(duplicates.omittedEntryCount, 0);
      },
    );

    // Mutation: keep the refused count when the parse falls back to no
    // entries (each case counts 6).
    test('a parse that falls back to no entries counts none', () {
      final StringBuffer deep = StringBuffer();
      for (int i = 0; i < 17; i++) {
        deep.write('${'  ' * i}d$i:\n');
      }
      deep.write('${'  ' * 17}leaf: 1\n');
      for (final String extra in <String>[
        'not a mapping line\n',
        deep.toString(),
      ]) {
        final MarkdownFrontmatter failed = frontmatterOf(
          yamlKeys(1030, extra: extra),
        );
        expect(failed.entries, isEmpty, reason: extra);
        expect(failed.omittedEntryCount, 0, reason: extra);
      }
      final StringBuffer toml = StringBuffer('+++\n');
      for (int i = 0; i < 1030; i++) {
        toml.write('k$i = $i\n');
      }
      toml.write('= broken\n+++\n');
      final MarkdownFrontmatter tomlFailed = frontmatterOf(toml.toString());
      expect(tomlFailed.entries, isEmpty);
      expect(tomlFailed.omittedEntryCount, 0);
    });

    // Mutation: leave the count out of ==, hashCode or the content hash.
    test('the entry count is part of the frontmatter value', () {
      const MarkdownFrontmatter none = MarkdownFrontmatter(raw: 'a: 1');
      const MarkdownFrontmatter some = MarkdownFrontmatter(
        raw: 'a: 1',
        omittedEntryCount: 3,
      );
      expect(none.omittedEntryCount, 0);
      expect(some, isNot(none));
      expect(some.hashCode, isNot(none.hashCode));
      expect(
        some,
        const MarkdownFrontmatter(raw: 'a: 1', omittedEntryCount: 3),
      );
      expect(some.toString(), contains('3'));
      expect(none.toString(), 'MarkdownFrontmatter(format: yaml, entries: 0)');
      const FrontmatterNode noneNode = FrontmatterNode(
        blockId: 'f',
        frontmatter: none,
      );
      const FrontmatterNode someNode = FrontmatterNode(
        blockId: 'f',
        frontmatter: some,
      );
      expect(someNode.omittedEntryCount, 3);
      expect(noneNode.omissions, isEmpty);
      expect(someNode, isNot(noneNode));
      expect(someNode.contentHash, isNot(noneNode.contentHash));
      expect(someNode.shiftSpan(4, 1).omittedEntryCount, 3);
    });
  });

  group('HTML fragment admission', () {
    const MarkdownOmission rest = MarkdownOmission(
      kind: MarkdownOmissionKind.htmlBlockRest,
    );
    const List<MarkdownOmission> restOnly = <MarkdownOmission>[rest];

    HtmlBlockNode htmlOf(MarkdownDocument doc) =>
        doc.blocks.single as HtmlBlockNode;

    List<String> textsOf(List<MarkdownBlockNode> blocks) => <String>[
      for (final MarkdownBlockNode block in blocks) block.toPlainText(),
    ];

    MarkdownOptions blocksCap(MarkdownOptions base, int cap) =>
        _withBudgets(base, MarkdownBudgets(maxHtmlBlocks: cap));

    MarkdownOptions inlinesCap(MarkdownOptions base, int cap) =>
        _withBudgets(base, MarkdownBudgets(maxHtmlInlines: cap));

    // Mutation: admit a container after its children (red: the list the
    // budget cuts in its second item is dropped with the item it kept).
    test('a list cut in its items keeps the items before the cut', () {
      for (final (String name, MarkdownOptions base) in _readings) {
        final MarkdownDocument doc = _parseHtml(
          '<ul><li>1</li><li>2</li><li>3</li></ul><p>after</p>',
          blocksCap(base, 3),
        );
        final HtmlBlockNode html = htmlOf(doc);
        final ListNode list = html.resolvedBlocks.single as ListNode;
        expect(textsOf(list.items), <String>['1'], reason: name);
        expect(html.resolvedRestOmitted, isTrue, reason: name);
        expect(html.omissions, restOnly, reason: name);
        // Under resolveHtml the last block of the cut fragment carries the
        // rest itself; with it off the HTML block alone reports it.
        expect(
          list.omissions,
          base.resolveHtml ? restOnly : isEmpty,
          reason: name,
        );
        expect(_rendered(doc), isNot(contains('after')), reason: name);
        expect(_rendered(doc), isNot(contains('2')), reason: name);
      }
    });

    // Mutations: give the aligned block no slot of its own (red: a third
    // paragraph is kept); record the rest on the HTML block alone (red: the
    // aligned block reports nothing); leave the rest out of the content
    // hash (red: the cut and the whole block hash alike).
    test('a div cut inside keeps its paragraphs and carries the rest', () {
      for (final (int cap, String html, List<String> kept)
          in <(int, String, List<String>)>[
            (
              3,
              '<div><p>1</p><p>2</p><p>3</p><p>4</p><p>5</p></div>',
              <String>['1', '2'],
            ),
            (2, '<div><p>one</p><p>two</p></div>', <String>['one']),
          ]) {
        final MarkdownOptions github = blocksCap(
          const MarkdownOptions.github(),
          cap,
        );
        final HtmlBlockNode cutHtml = htmlOf(_parseHtml(html, github));
        final HtmlBlockNode wholeHtml = htmlOf(
          _parseHtml(
            '<div>${<String>[for (final String t in kept) '<p>$t</p>'].join()}'
            '</div>',
            github,
          ),
        );
        final AlignedBlockNode cut =
            cutHtml.resolvedBlocks.single as AlignedBlockNode;
        final AlignedBlockNode whole =
            wholeHtml.resolvedBlocks.single as AlignedBlockNode;
        expect(textsOf(cut.children), kept, reason: html);
        expect(textsOf(whole.children), kept, reason: html);
        expect(cutHtml.resolvedRestOmitted, isTrue, reason: html);
        expect(wholeHtml.resolvedRestOmitted, isFalse, reason: html);
        expect(cut.omissions, restOnly, reason: html);
        expect(whole.omissions, isEmpty, reason: html);
        expect(wholeHtml.omissions, isEmpty, reason: html);
        for (int i = 0; i < kept.length; i++) {
          expect(
            cut.children[i].contentHash,
            whole.children[i].contentHash,
            reason: html,
          );
        }
        expect(blockContentEqualsNoHash(cut, whole), isFalse, reason: html);
        expect(cut.contentHash, isNot(whole.contentHash), reason: html);
        expect(cut, isNot(whole), reason: html);
      }
    });

    // Mutations: admit the first block without a check (red: `x` is kept);
    // record a rest when nothing was refused (red: the comment has a rest).
    test('a block cut to nothing keeps no block and reports the rest', () {
      for (final (String name, MarkdownOptions base) in _readings) {
        final MarkdownOptions zero = blocksCap(base, 0);
        final HtmlBlockNode cut = htmlOf(
          _parseHtml('<div><p>x</p></div>', zero),
        );
        expect(cut.resolvedBlocks, isEmpty, reason: name);
        expect(cut.resolvedRestOmitted, isTrue, reason: name);
        expect(cut.omissions, restOnly, reason: name);
        final HtmlBlockNode comment = htmlOf(
          _parseHtml('<!-- only comment -->', zero),
        );
        expect(comment.resolvedBlocks, isEmpty, reason: name);
        expect(comment.resolvedRestOmitted, isFalse, reason: name);
        expect(comment.omissions, isEmpty, reason: name);
      }
    });

    // Mutation: skip a refused inline and carry on (red: the rule and the
    // code block after the cut are kept).
    test('the first refused inline ends the conversion', () {
      for (final (String name, MarkdownOptions base) in _readings) {
        final HtmlBlockNode html = htmlOf(
          _parseHtml(
            '<p>a b</p><p>c</p><hr><pre>code</pre>',
            inlinesCap(base, 1),
          ),
        );
        final List<MarkdownBlockNode> blocks = html.resolvedBlocks;
        expect(blocks, hasLength(1), reason: name);
        expect(blocks.single, isA<ParagraphNode>(), reason: name);
        expect(blocks.single.toPlainText(), 'a b', reason: name);
        expect(html.resolvedRestOmitted, isTrue, reason: name);
        expect(html.omissions, restOnly, reason: name);
      }
    });

    // Mutation: admit a quote or a details block after its children (red:
    // the quote is dropped with the paragraphs it kept, and the details
    // block takes no slot so it keeps both paragraphs).
    test('a quote or details block cut inside keeps what came before', () {
      for (final (String name, MarkdownOptions base) in _readings) {
        final HtmlBlockNode quoteHtml = htmlOf(
          _parseHtml(
            '<blockquote><p>a</p><p>b</p><p>c</p></blockquote>',
            blocksCap(base, 3),
          ),
        );
        final BlockQuoteNode quote =
            quoteHtml.resolvedBlocks.single as BlockQuoteNode;
        expect(textsOf(quote.children), <String>['a', 'b'], reason: name);
        expect(quoteHtml.resolvedRestOmitted, isTrue, reason: name);

        final HtmlBlockNode detailsHtml = htmlOf(
          _parseHtml(
            '<details><summary>S</summary><p>a</p><p>b</p></details>',
            blocksCap(base, 2),
          ),
        );
        final DetailsBlockNode details =
            detailsHtml.resolvedBlocks.single as DetailsBlockNode;
        expect(details.summary, 'S', reason: name);
        expect(textsOf(details.children), <String>['a'], reason: name);
        expect(detailsHtml.resolvedRestOmitted, isTrue, reason: name);
        expect(detailsHtml.omissions, restOnly, reason: name);
      }
    });

    // Mutations: test the budget in a loop guard before the node is known
    // to be non-empty (red: the white space, the comment or the empty quote
    // after the last paragraph records a rest); admit a container when it
    // opens rather than with its first kept child (red: the empty quote
    // records a rest).
    test('a block budget used up exactly by the last block leaves no rest', () {
      for (final (String name, MarkdownOptions base) in _readings) {
        for (final String tail in <String>[
          '  \n<!-- c -->',
          '<!-- trailing -->',
          '<blockquote></blockquote>',
          '<blockquote><!-- c --> </blockquote>',
        ]) {
          final String source = '<p>1</p><p>2</p>$tail';
          final String why = '$name: $tail';
          final HtmlBlockNode fit = htmlOf(
            _parseHtml(source, blocksCap(base, 2)),
          );
          expect(textsOf(fit.resolvedBlocks), <String>['1', '2'], reason: why);
          expect(fit.resolvedRestOmitted, isFalse, reason: why);
          expect(fit.omissions, isEmpty, reason: why);
          for (final MarkdownBlockNode block in fit.resolvedBlocks) {
            expect(block.omissions, isEmpty, reason: why);
          }
          final HtmlBlockNode cut = htmlOf(
            _parseHtml(source, blocksCap(base, 1)),
          );
          expect(textsOf(cut.resolvedBlocks), <String>['1'], reason: why);
          expect(cut.resolvedRestOmitted, isTrue, reason: why);
          expect(cut.omissions, restOnly, reason: why);
        }
      }
    });

    // Mutation: refuse an inline that fills the budget exactly (red: the
    // exact fit records a rest).
    test('an inline budget used up exactly leaves no rest', () {
      const String source = '<p><b>one</b> <i>two</i> <u>three</u></p>';
      for (final (String name, MarkdownOptions base) in _readings) {
        // The bold, its text, a space, the italic, its text, then a space,
        // the underline's two raw tags and its text; GitHub's sanitizer
        // drops `u`, so there the text joins the space before it.
        final int exact = base.resolveHtml ? 6 : 9;
        final HtmlBlockNode fit = htmlOf(
          _parseHtml(source, inlinesCap(base, exact)),
        );
        expect(
          fit.resolvedBlocks.single.toPlainText(),
          'one two three',
          reason: name,
        );
        expect(fit.resolvedRestOmitted, isFalse, reason: name);
        final HtmlBlockNode short = htmlOf(
          _parseHtml(source, inlinesCap(base, exact - 1)),
        );
        expect(
          short.resolvedBlocks.single.toPlainText(),
          'one two',
          reason: name,
        );
        expect(short.resolvedRestOmitted, isTrue, reason: name);
        final HtmlBlockNode three = htmlOf(
          _parseHtml(source, inlinesCap(base, 3)),
        );
        final ParagraphNode first =
            three.resolvedBlocks.single as ParagraphNode;
        expect(first.toPlainText().trim(), 'one', reason: name);
        expect(first.children.first, isA<StrongNode>(), reason: name);
        expect(three.resolvedRestOmitted, isTrue, reason: name);
      }
    });

    // Mutation: drop restOmitted from any fragment rebuild (red at that
    // rebuild).
    test('every fragment rebuild keeps the rest', () {
      for (final (String name, MarkdownOptions base) in _readings) {
        final HtmlBlockNode html = htmlOf(
          _parseHtml('<p>a</p><p>b</p>', blocksCap(base, 1)),
        );
        expect(html.resolvedRestOmitted, isTrue, reason: name);
        final ResolvedHtmlFragment fragment =
            rawPreResolvedHtmlFragment(html) ??
            resolveHtmlBlockFragmentTransient(
              html,
              options: blocksCap(base, 1),
              trackSpans: true,
            );
        expect(fragment.restOmitted, isTrue, reason: name);
        expect(omissionsOfFragment(fragment), restOnly, reason: name);
        expect(
          shiftResolvedHtmlFragment(fragment, 3, 1).restOmitted,
          isTrue,
          reason: name,
        );
        expect(
          withResolvedHtmlFragmentBlocks(fragment, fragment.blocks).restOmitted,
          isTrue,
          reason: name,
        );
        expect(
          rebindResolvedHtmlFragmentIds(
            fragment,
            html.blockId,
            '${html.blockId}x',
          ).restOmitted,
          isTrue,
          reason: name,
        );
        final HtmlBlockNode shifted = html.shiftSpan(3, 1);
        expect(shifted.resolvedRestOmitted, isTrue, reason: name);
        expect(shifted.omissions, restOnly, reason: name);
        expect(
          shifted.resolvedBlocks.single.omissions,
          base.resolveHtml ? restOnly : isEmpty,
          reason: name,
        );
      }
    });

    // Mutation: drop the context carry of the HTML block slug recompute's
    // rebuilds (red: the aligned block rebuilt for its heading's new slug
    // loses the rest).
    test('the rest survives the rebuild that gives a heading its slug', () {
      const MarkdownEngine engine = MarkdownEngine();
      const MarkdownOptions github = MarkdownOptions.github(
        budgets: MarkdownBudgets(maxHtmlBlocks: 3),
      );
      AlignedBlockNode alignedOf(MarkdownDocument doc) =>
          (doc.blocks.last as HtmlBlockNode).resolvedBlocks.single
              as AlignedBlockNode;

      final MarkdownDocument doc = engine.parse(
        '# Dup\n\n<div>\n<h1>Dup</h1>\n<p>kept</p>\n<p>cut</p>\n</div>\n',
        options: github,
      );
      expect(
        doc.outline.map((MarkdownOutlineItem item) => item.slug).toList(),
        <String>['dup', 'dup-1'],
      );
      expect((doc.blocks[1] as HtmlBlockNode).resolvedRestOmitted, isTrue);
      final AlignedBlockNode aligned = alignedOf(doc);
      expect((aligned.children.first as HeadingNode).slug, 'dup-1');
      expect(textsOf(aligned.children), <String>['Dup', 'kept']);
      expect(aligned.omissions, restOnly);
      final AlignedBlockNode uncut = alignedOf(
        engine.parse(
          '# Dup\n\n<div>\n<h1>Dup</h1>\n<p>kept</p>\n</div>\n',
          options: github,
        ),
      );
      expect((uncut.children.first as HeadingNode).slug, 'dup-1');
      expect(uncut.omissions, isEmpty);
      expect(aligned.contentHash, isNot(uncut.contentHash));

      // An edit above the block moves its heading's slug; the paragraph
      // between keeps the HTML block out of the reparsed blocks, so the
      // slug recompute rebuilds the aligned block it holds.
      const IncrementalMarkdownParser incremental = IncrementalMarkdownParser();
      const String before = 'x\n\n<div><h2>A</h2><p>2</p><p>3</p></div>\n';
      const String after = '# A\n\n$before';
      final IncrementalParseResult first = incremental.parseIncremental(
        before,
        options: github,
      );
      expect(alignedOf(first.document).omissions, restOnly);
      final IncrementalParseResult edited = incremental.parseIncremental(
        after,
        options: github,
        previousResult: first,
        edit: const MarkdownTextEdit(
          startOffset: 0,
          oldEndOffset: 0,
          newEndOffset: 5,
        ),
      );
      final MarkdownDocument full = engine.parse(after, options: github);
      final AlignedBlockNode rebuilt = alignedOf(edited.document);
      expect(textsOf(rebuilt.children), <String>['A', '2']);
      expect((rebuilt.children.first as HeadingNode).slug, 'a-1');
      expect(rebuilt.omissions, restOnly);
      expect(blockContentEqualsNoHash(rebuilt, alignedOf(full)), isTrue);
      expect(rebuilt.contentHash, alignedOf(full).contentHash);
      expect(
        (edited.document.blocks.last as HtmlBlockNode).resolvedRestOmitted,
        isTrue,
      );
      final String exported = edited.document.toHtml();
      expect(exported, contains('<h2 id="user-content-a-1">A</h2>'));
      expect(exported, full.toHtml());
    });

    // Mutation: record the rest only where spans are tracked (red: the
    // untracked conversion reports no rest).
    test('tracked and untracked conversions agree on every fact', () {
      for (final (String name, MarkdownOptions base) in _readings) {
        for (final (String html, MarkdownBudgets budgets)
            in <(String, MarkdownBudgets)>[
              (
                '<ul><li>1</li><li>2</li></ul><p>after</p>',
                const MarkdownBudgets(maxHtmlBlocks: 3),
              ),
              (
                '<blockquote><p>a</p><p>b</p></blockquote>',
                const MarkdownBudgets(maxHtmlBlocks: 2),
              ),
              ('<div><p>x</p></div>', const MarkdownBudgets(maxHtmlBlocks: 0)),
              (
                '<p>a b</p><p>c</p><hr>',
                const MarkdownBudgets(maxHtmlInlines: 1),
              ),
              (
                '<p>1</p><p>2</p><!-- c -->',
                const MarkdownBudgets(maxHtmlBlocks: 2),
              ),
            ]) {
          final String why = '$name: $html';
          final MarkdownOptions options = _withBudgets(base, budgets);
          final HtmlBlockNode block = htmlOf(_parseHtml(html, options));
          final ResolvedHtmlFragment tracked =
              resolveHtmlBlockFragmentTransient(
                block,
                options: options,
                trackSpans: true,
              );
          final ResolvedHtmlFragment untracked =
              resolveHtmlBlockFragmentTransient(
                block,
                options: options,
                trackSpans: false,
              );
          expect(tracked.restOmitted, block.resolvedRestOmitted, reason: why);
          expect(untracked.restOmitted, tracked.restOmitted, reason: why);
          expect(
            textsOf(untracked.blocks),
            textsOf(tracked.blocks),
            reason: why,
          );
          expect(
            <List<MarkdownOmission>>[
              for (final MarkdownBlockNode b in untracked.blocks) b.omissions,
            ],
            <List<MarkdownOmission>>[
              for (final MarkdownBlockNode b in tracked.blocks) b.omissions,
            ],
            reason: why,
          );
        }
      }
    });

    // Mutation: keep walking the fragment's nodes after a refusal (red: the
    // converter steps onto each omitted paragraph).
    test('a refusal ends the walk over the rest of the fragment', () {
      final String source = '<p>first</p>${'<p>more</p>' * 10000}';
      for (final (String name, MarkdownOptions base) in _readings) {
        debugResetHtmlConversionSteps();
        final HtmlBlockNode html = htmlOf(
          _parseHtml(source, blocksCap(base, 2)),
        );
        expect(textsOf(html.resolvedBlocks), <String>[
          'first',
          'more',
        ], reason: name);
        expect(html.resolvedRestOmitted, isTrue, reason: name);
        expect(debugHtmlConversionSteps, lessThan(10), reason: name);
      }
    });

    // Mutation: keep a container the stop left empty (red: an empty
    // heading follows the cut).
    test('nothing is admitted after the stop', () {
      final String source = '<h2>A</h2><p>a b</p>${'<h2>Late</h2><hr>' * 3}';
      for (final (String name, MarkdownOptions base) in _readings) {
        final MarkdownDocument doc = _parseHtml(source, inlinesCap(base, 2));
        final HtmlBlockNode html = htmlOf(doc);
        expect(textsOf(html.resolvedBlocks), <String>[
          'A',
          'a b',
        ], reason: name);
        expect(html.resolvedRestOmitted, isTrue, reason: name);
        if (base.resolveHtml) {
          expect(
            doc.outline.map((MarkdownOutlineItem item) => item.slug).toList(),
            <String>['a'],
            reason: name,
          );
        }
      }
    });

    // Mutations: admit white-space text when it is built, before the build
    // knows whether it ends the build (red: each exact fit reports a rest,
    // and the paragraph after trailing white space is refused); give a
    // container holding only white space no slot (red: `x y` fits three
    // inlines); read a character reference to a space as content under
    // resolveHtml (red: the quote holding one refuses the last paragraph).
    test('white space that ends an inline build takes no slot', () {
      for (final (String name, MarkdownOptions base) in _readings) {
        for (final (String html, MarkdownBudgets budgets, List<String> kept)
            in <(String, MarkdownBudgets, List<String>)>[
              (
                '<p>x <b>y</b>\n</p>',
                const MarkdownBudgets(maxHtmlInlines: 3),
                <String>['x y'],
              ),
              (
                '<p>x <b>y</b> </p>',
                const MarkdownBudgets(maxHtmlInlines: 3),
                <String>['x y'],
              ),
              (
                '<p>a <span>b</span> </p>',
                const MarkdownBudgets(maxHtmlInlines: 2),
                <String>['a b'],
              ),
              (
                '<h2>T <a href="https://e.com">l</a> </h2>',
                const MarkdownBudgets(maxHtmlInlines: 3),
                <String>['T l'],
              ),
              (
                '<p>1</p><p>2</p><span></span>',
                const MarkdownBudgets(maxHtmlBlocks: 2),
                <String>['1', '2'],
              ),
              (
                '<p>1</p><p>2</p><b></b>',
                const MarkdownBudgets(maxHtmlBlocks: 2),
                <String>['1', '2'],
              ),
              (
                '<p>1</p><p>2</p><a href="https://e.com"></a>',
                const MarkdownBudgets(maxHtmlBlocks: 2),
                <String>['1', '2'],
              ),
              (
                '<p><b>x</b> </p><p>y</p>',
                const MarkdownBudgets(maxHtmlInlines: 3),
                <String>['x', 'y'],
              ),
              (
                '<p>1</p><span></span>\n<p>a</p>',
                const MarkdownBudgets(maxHtmlInlines: 2),
                <String>['1', 'a'],
              ),
            ]) {
          final String why = '$name: $html';
          final HtmlBlockNode fit = htmlOf(
            _parseHtml(html, _withBudgets(base, budgets)),
          );
          expect(textsOf(fit.resolvedBlocks), kept, reason: why);
          expect(fit.resolvedRestOmitted, isFalse, reason: why);
          expect(fit.omissions, isEmpty, reason: why);
          for (final MarkdownBlockNode block in fit.resolvedBlocks) {
            expect(block.omissions, isEmpty, reason: why);
          }
        }
        // Under resolveHtml a character reference to a space is white
        // space too; with it off the reference is kept as written.
        if (base.resolveHtml) {
          final HtmlBlockNode entity = htmlOf(
            _parseHtml(
              '<p>1</p><blockquote>&#32;</blockquote><p>2</p>',
              blocksCap(base, 2),
            ),
          );
          expect(textsOf(entity.resolvedBlocks), <String>['1', '2']);
          expect(entity.resolvedRestOmitted, isFalse);
        }
        // White space between kept content takes its slot.
        final HtmlBlockNode cut = htmlOf(
          _parseHtml('<p>x<b> </b>y</p>', inlinesCap(base, 3)),
        );
        expect(textsOf(cut.resolvedBlocks), <String>['x'], reason: name);
        expect(cut.resolvedRestOmitted, isTrue, reason: name);
        final HtmlBlockNode whole = htmlOf(
          _parseHtml('<p>x<b> </b>y</p>', inlinesCap(base, 4)),
        );
        expect(textsOf(whole.resolvedBlocks), <String>['x y'], reason: name);
        expect(whole.resolvedRestOmitted, isFalse, reason: name);
      }
    });

    // Mutations: let a rowspan reach past the kept rows (red: the cell
    // spans three rows of two); stop trimming at the last row (red: an
    // empty row follows the cut); keep a cell the stop cut before its
    // first node (red: an empty row follows the cut). Breaking out of the
    // cell conversions at the stop is an optimisation alone: every later
    // conversion refuses its first node.
    test('a table cut inside keeps its rows up to the cut', () {
      const String inlineTable =
          '<table><tr><th>h1</th><th>h2</th></tr>'
          '<tr><td rowspan="3">a</td><td>b</td></tr>'
          '<tr><td>c</td></tr><tr><td>d</td></tr></table>';
      const String blockTable =
          '<table><caption>C</caption>'
          '<tr><td><p>a</p></td><td rowspan="3"><p>b</p></td></tr>'
          '<tr><td><p>c</p></td></tr><tr><td><p>d</p></td></tr></table>';
      String cellText(TableCellNode cell) => cell.toPlainText();
      List<List<(String, int)>> rowsOf(TableNode table) =>
          <List<(String, int)>>[
            for (final List<TableCellNode> row in table.rows)
              <(String, int)>[
                for (final TableCellNode cell in row)
                  (cellText(cell), cell.rowspan),
              ],
          ];
      TableNode tableOf(HtmlBlockNode html) =>
          html.resolvedBlocks.whereType<TableNode>().single;

      for (final (String name, MarkdownOptions base) in _readings) {
        for (final (int cap, List<List<(String, int)>> rows, bool rest)
            in <(int, List<List<(String, int)>>, bool)>[
              (2, <List<(String, int)>>[], true),
              (
                4,
                <List<(String, int)>>[
                  <(String, int)>[('a', 1), ('b', 1)],
                ],
                true,
              ),
              (
                5,
                <List<(String, int)>>[
                  <(String, int)>[('a', 2), ('b', 1)],
                  <(String, int)>[('', 1), ('c', 1)],
                ],
                true,
              ),
              (
                6,
                <List<(String, int)>>[
                  <(String, int)>[('a', 3), ('b', 1)],
                  <(String, int)>[('', 1), ('c', 1)],
                  <(String, int)>[('', 1), ('d', 1)],
                ],
                false,
              ),
            ]) {
          final String why = '$name: inlines $cap';
          final HtmlBlockNode html = htmlOf(
            _parseHtml(inlineTable, inlinesCap(base, cap)),
          );
          final TableNode table = tableOf(html);
          expect(table.headers.map(cellText), <String>[
            'h1',
            'h2',
          ], reason: why);
          expect(rowsOf(table), rows, reason: why);
          expect(html.resolvedRestOmitted, rest, reason: why);
          expect(
            table.omissions,
            rest && base.resolveHtml ? restOnly : isEmpty,
            reason: why,
          );
        }

        // GitHub's sanitizer lifts the caption out of the table, as a
        // paragraph before it.
        for (final (int cap, List<List<String>> rows, bool rest)
            in <(int, List<List<String>>, bool)>[
              (
                3,
                <List<String>>[
                  <String>['a', ''],
                ],
                true,
              ),
              (
                5,
                <List<String>>[
                  <String>['a', 'b'],
                  <String>['c', ''],
                ],
                true,
              ),
              (
                6,
                <List<String>>[
                  <String>['a', 'b'],
                  <String>['c', ''],
                  <String>['d', ''],
                ],
                false,
              ),
            ]) {
          final String why = '$name: blocks $cap';
          final HtmlBlockNode html = htmlOf(
            _parseHtml(blockTable, blocksCap(base, cap)),
          );
          final TableNode table = tableOf(html);
          final List<String> captions = base.resolveHtml
              ? textsOf(html.resolvedBlocks.whereType<ParagraphNode>().toList())
              : <String>[
                  for (final List<MarkdownBlockNode> caption in table.captions)
                    ...textsOf(caption),
                ];
          expect(captions, <String>['C'], reason: why);
          expect(
            <List<String>>[
              for (final List<TableCellNode> row in table.rows)
                <String>[
                  for (final TableCellNode cell in row)
                    textsOf(cell.blocks).join(),
                ],
            ],
            rows,
            reason: why,
          );
          expect(
            table.rows.first[1].rowspan,
            rows.length == 1 ? 1 : rows.length,
            reason: why,
          );
          expect(html.resolvedRestOmitted, rest, reason: why);
        }
      }
    });

    // Mutation: keep every definition group the stop closes (red: an
    // empty group follows the cut).
    test('a definition list cut in a term keeps the groups before it', () {
      for (final (String name, MarkdownOptions base) in _readings) {
        final HtmlBlockNode html = htmlOf(
          _parseHtml(
            '<dl><dt>A</dt><dd>a</dd><dt>B</dt><dd>b</dd></dl>',
            inlinesCap(base, 2),
          ),
        );
        final DefinitionListNode list =
            html.resolvedBlocks.single as DefinitionListNode;
        expect(list.groups, hasLength(1), reason: name);
        expect(
          <String>[
            for (final MarkdownInlineNode node in list.groups.single.term)
              node.toPlainText(),
          ].join(),
          'A',
          reason: name,
        );
        expect(textsOf(list.groups.single.definitions.single), <String>[
          'a',
        ], reason: name);
        expect(html.resolvedRestOmitted, isTrue, reason: name);
      }
    });

    // Mutations: report the stop of a split paragraph's or a GFM table
    // cell's conversion on no node (red: nothing reports the omitted tail
    // or paragraphs); drop the context carry of the document-wide slug
    // recompute's rebuilds (red: the rebuilt aligned block loses the rest).
    test('a split paragraph or table cell cut inside reports the rest', () {
      const MarkdownEngine engine = MarkdownEngine();
      MarkdownOptions github(int cap) =>
          blocksCap(const MarkdownOptions.github(), cap);
      const String split = 'para <div><p>a</p><p>b</p><p>c</p></div> tail\n';
      for (final (int cap, List<String> kept) in <(int, List<String>)>[
        (3, <String>['a']),
        (5, <String>['a', 'b', 'c']),
      ]) {
        final MarkdownDocument doc = engine.parse(split, options: github(cap));
        expect(doc.blocks, hasLength(2), reason: '$cap');
        expect(doc.blocks.first.toPlainText().trim(), 'para', reason: '$cap');
        expect(doc.blocks.first.omissions, isEmpty, reason: '$cap');
        final AlignedBlockNode aligned = doc.blocks.last as AlignedBlockNode;
        expect(textsOf(aligned.children), kept, reason: '$cap');
        expect(aligned.omissions, restOnly, reason: '$cap');
        expect(_rendered(doc), isNot(contains('tail')), reason: '$cap');
      }
      final MarkdownDocument whole = engine.parse(split, options: github(100));
      for (final MarkdownBlockNode block in whole.blocks) {
        expect(block.omissions, isEmpty);
      }
      expect(_rendered(whole), contains('tail'));

      // An edit above the split block moves its heading's slug; the
      // paragraph between keeps the split blocks out of the reparse, so the
      // document-wide slug recompute rebuilds the aligned block it cut.
      const IncrementalMarkdownParser incremental = IncrementalMarkdownParser();
      const String before =
          'x\n\npara <div><h2>A</h2><p>2</p><p>3</p></div> tail\n';
      const String after = '# A\n\n$before';
      final IncrementalParseResult first = incremental.parseIncremental(
        before,
        options: github(4),
      );
      expect(
        (first.document.blocks.last as AlignedBlockNode).omissions,
        restOnly,
      );
      final IncrementalParseResult edited = incremental.parseIncremental(
        after,
        options: github(4),
        previousResult: first,
        edit: const MarkdownTextEdit(
          startOffset: 0,
          oldEndOffset: 0,
          newEndOffset: 5,
        ),
      );
      final AlignedBlockNode rebuilt =
          edited.document.blocks.last as AlignedBlockNode;
      final AlignedBlockNode full =
          engine.parse(after, options: github(4)).blocks.last
              as AlignedBlockNode;
      expect((rebuilt.children.first as HeadingNode).slug, 'a-1');
      expect(textsOf(rebuilt.children), <String>['A', '2']);
      expect(rebuilt.omissions, restOnly);
      expect(rebuilt.contentHash, full.contentHash);

      const String cellTable = '| h |\n| - |\n| <p>a</p><p>b</p><p>c</p> |\n';
      final TableNode cut =
          engine.parse(cellTable, options: github(1)).blocks.single
              as TableNode;
      final List<MarkdownBlockNode> cutBlocks = cut.rows.single.single.blocks;
      expect(textsOf(cutBlocks), <String>['a']);
      expect(cutBlocks.single.omissions, restOnly);
      final TableNode fits =
          engine.parse(cellTable, options: github(3)).blocks.single
              as TableNode;
      final List<MarkdownBlockNode> fitBlocks = fits.rows.single.single.blocks;
      expect(textsOf(fitBlocks), <String>['a', 'b', 'c']);
      for (final MarkdownBlockNode block in fitBlocks) {
        expect(block.omissions, isEmpty);
      }
    });

    // A cell whose conversion the budget stops before it keeps a block has
    // no block to carry the rest, so the table carries it; a cell that kept
    // a block carries it on that block, and the table does not. An edit
    // above the table carries the table's identity and the rest with it.
    // Mutation: write the bit only on a block cell's last block (red: the
    // table cut to an empty cell reports nothing).
    test('a GFM table cell cut to no block reports the rest on the table', () {
      const IncrementalMarkdownParser incremental = IncrementalMarkdownParser();
      for (final MarkdownOptions base in const <MarkdownOptions>[
        MarkdownOptions.github(),
        MarkdownOptions.githubComment(),
      ]) {
        final MarkdownOptions zero = blocksCap(base, 0);
        for (final String source in <String>[
          '| a |\n| - |\n| <p>a</p> |\n',
          '| a |\n| - |\n| x <p>a</p> |\n',
        ]) {
          final MarkdownDocument doc = const MarkdownEngine().parse(
            source,
            options: zero,
          );
          final TableNode table = doc.blocks.single as TableNode;
          expect(table.rows.single.single.blocks, isEmpty, reason: source);
          expect(table.omissions, restOnly, reason: source);
          expect(doc.omittedRest, isNull, reason: source);

          final String after = 'Intro.\n\n$source';
          final IncrementalParseResult first = incremental.parseIncremental(
            source,
            options: zero,
          );
          final IncrementalParseResult edited = incremental.parseIncremental(
            after,
            options: zero,
            previousResult: first,
            edit: const MarkdownTextEdit(
              startOffset: 0,
              oldEndOffset: 0,
              newEndOffset: 8,
            ),
          );
          final TableNode carried = edited.document.blocks.last as TableNode;
          expect(carried.omissions, restOnly, reason: source);
          final MarkdownDocument full = const MarkdownEngine().parse(
            after,
            options: zero,
          );
          expect(
            edited.document == reconcileBlockIds(edited.document, full),
            isTrue,
            reason: source,
          );
        }
        final TableNode kept =
            const MarkdownEngine()
                    .parse(
                      '| a |\n| - |\n| x <p>a</p> |\n',
                      options: blocksCap(base, 1),
                    )
                    .blocks
                    .single
                as TableNode;
        expect(kept.omissions, isEmpty);
        expect(kept.rows.single.single.blocks.single.omissions, restOnly);
        final TableNode whole =
            const MarkdownEngine()
                    .parse('| a |\n| - |\n| <p>a</p> |\n', options: base)
                    .blocks
                    .single
                as TableNode;
        expect(whole.omissions, isEmpty);
        expect(whole.rows.single.single.blocks.single.omissions, isEmpty);
      }
    });

    // A run is one fragment for the HTML budgets: the stop inside the div
    // ends the run's conversion, so the Markdown paragraph the div holds
    // is left out with the rest, the div's aligned block carries it, and
    // the paragraph after the run is kept. A stream fed one block per chunk
    // and an edit above the run each equal the full parse, the rest carrier
    // and the kept blocks included; the edit, and edits inside the run on
    // either side of the stop, reparse their own block alone. A stream
    // whose run settles Markdown-layer blocks before the stop goes on from
    // the fold cursor, whose snapshot holds no admission state: each fold
    // converts the run's tree whole, admitting from the run's start, and a
    // run the budget stopped keeps no snapshots, so the stop falls where
    // the full parse puts it. That stream pins the equality those give; no
    // mutation of the cursor alone reaches it, since a full parse converts
    // through the same fold. Mutations: keep converting parts after the
    // stop, past the loop and the part alike (red: the inner paragraph is
    // kept); reparse in full when the previous document holds a run (red:
    // the reparsed-block counts).
    test('a run the budget stops leaves its later parts out with the rest', () {
      const String run =
          '<div>\n<p>a</p><p>b</p>\n\nInner *para*.\n\n</div>\n\nAfter.\n';
      const String source = '# Top\n\n$run';
      const IncrementalMarkdownParser incremental = IncrementalMarkdownParser();
      for (final MarkdownOptions base in const <MarkdownOptions>[
        MarkdownOptions.github(),
        MarkdownOptions.githubComment(),
      ]) {
        final MarkdownOptions options = blocksCap(base, 2);
        final MarkdownEngine engine = MarkdownEngine(defaultOptions: options);
        final MarkdownDocument doc = engine.parse(source);
        expect(doc.blocks, hasLength(3));
        final AlignedBlockNode aligned = doc.blocks[1] as AlignedBlockNode;
        expect(textsOf(aligned.children), <String>['a']);
        expect(aligned.omissions, restOnly);
        expect(doc.blocks.last.toPlainText(), 'After.');
        expect(doc.blocks.last.omissions, isEmpty);
        expect(_rendered(doc), isNot(contains('Inner')));
        final MarkdownDocument fits = engine.parse(
          source,
          options: blocksCap(base, 3),
        );
        expect(textsOf((fits.blocks[1] as AlignedBlockNode).children), <String>[
          'a',
          'b',
          'Inner para.',
        ]);

        _expectStreamEqualsFull(engine, const <String>[
          '# Top\n\n',
          '<div>\n<p>a</p><p>b</p>\n\n',
          'Inner *para*.\n\n',
          '</div>\n\n',
          'After.\n',
        ], 'one block per chunk');
        _expectStreamEqualsFull(
          MarkdownEngine(defaultOptions: blocksCap(base, 4)),
          const <String>[
            '<div>\n\n',
            '<p>1</p>\n\n',
            '<p>2</p>\n\n',
            '<p>3</p>\n\n',
            '<p>4</p>\n\n',
            '</div>\n\n',
            'After.\n',
          ],
          'the stop after settled blocks',
        );

        const String after = '# Top\n\nIntro.\n\n$run';
        final IncrementalParseResult first = incremental.parseIncremental(
          source,
          options: options,
        );
        final IncrementalParseResult edited = incremental.parseIncremental(
          after,
          options: options,
          previousResult: first,
          edit: const MarkdownTextEdit(
            startOffset: 7,
            oldEndOffset: 7,
            newEndOffset: 15,
          ),
        );
        final MarkdownDocument full = engine.parse(after);
        final AlignedBlockNode editedAligned =
            edited.document.blocks[2] as AlignedBlockNode;
        expect(textsOf(editedAligned.children), <String>['a']);
        expect(editedAligned.omissions, restOnly);
        expect(
          edited.document == reconcileBlockIds(edited.document, full),
          isTrue,
        );
        expect(edited.document.toHtml(), full.toHtml());
        // The edit above the run reparses its own block alone, and the run
        // moves past it whole, its stop and rest with it.
        expect(edited.reparsedBlockCount, 1);

        // An edit inside the run, above the stop and after it, refolds the
        // run around the edited block alone.
        for (final (String from, String to) in const <(String, String)>[
          ('<p>a</p>', '<p>A</p>'),
          ('Inner *para*.', 'Inner *paragraph*.'),
        ]) {
          final String inside = after.replaceFirst(from, to);
          final int at = after.indexOf(from);
          final IncrementalParseResult insideEdit = incremental
              .parseIncremental(
                inside,
                options: options,
                previousResult: edited,
                edit: MarkdownTextEdit(
                  startOffset: at,
                  oldEndOffset: at + from.length,
                  newEndOffset: at + to.length,
                ),
              );
          final MarkdownDocument insideFull = engine.parse(inside);
          expect(insideEdit.reparsedBlockCount, 1, reason: to);
          expect(
            insideEdit.document ==
                reconcileBlockIds(insideEdit.document, insideFull),
            isTrue,
            reason: to,
          );
          expect(
            (insideEdit.document.blocks[2] as AlignedBlockNode).omissions,
            restOnly,
            reason: to,
          );
          expect(insideEdit.document.toHtml(), insideFull.toHtml(), reason: to);
        }
      }
    });

    // Mutation: drop the content of a link the budget refuses (red: the
    // paragraph loses its text).
    test('a distributed link the budget refuses leaves its content', () {
      const String source = '<div><a href="https://e.com"><p>x</p></a></div>';
      ParagraphNode paragraphOf(HtmlBlockNode html) {
        final MarkdownBlockNode first = html.resolvedBlocks.single;
        return (first is AlignedBlockNode ? first.children.single : first)
            as ParagraphNode;
      }

      for (final (String name, MarkdownOptions base) in _readings) {
        final HtmlBlockNode cut = htmlOf(
          _parseHtml(source, inlinesCap(base, 1)),
        );
        final ParagraphNode cutParagraph = paragraphOf(cut);
        expect(cutParagraph.toPlainText(), 'x', reason: name);
        expect(cutParagraph.children.single, isA<TextNode>(), reason: name);
        expect(cut.resolvedRestOmitted, isTrue, reason: name);
        final HtmlBlockNode linked = htmlOf(
          _parseHtml(source, inlinesCap(base, 2)),
        );
        expect(
          paragraphOf(linked).children.single,
          isA<LinkNode>(),
          reason: name,
        );
        expect(linked.resolvedRestOmitted, isFalse, reason: name);
      }
    });

    // Mutation: answer whether the fragment reports an omission alone (red:
    // the github reading of the cut list, whose last kept block carries the
    // rest itself).
    test('the rest follows a fragment only when no kept block carries it', () {
      const String restNotice = '… the rest of this HTML block is omitted';
      for (final (String name, MarkdownOptions base) in _readings) {
        for (final (
              String html,
              MarkdownOptions options,
              bool follows,
              String text,
            )
            in <(String, MarkdownOptions, bool, String)>[
              (
                '<ul><li>1</li><li>2</li><li>3</li></ul><p>after</p>',
                blocksCap(base, 3),
                !base.resolveHtml,
                '1\n\n$restNotice',
              ),
              ('<div><p>x</p></div>', blocksCap(base, 0), true, restNotice),
              (
                '<ul><li>1</li><li>2</li></ul><p>after</p>',
                base,
                false,
                '1\n2\n\nafter',
              ),
            ]) {
          final String why = '$name: $html';
          final MarkdownDocument doc = _parseHtml(html, options);
          final HtmlBlockNode block = htmlOf(doc);
          final ResolvedHtmlFragment fragment =
              rawPreResolvedHtmlFragment(block) ??
              resolveHtmlBlockFragmentTransient(
                block,
                options: options,
                trackSpans: true,
              );
          expect(htmlRestFollowsFragment(fragment), follows, reason: why);
          expect(_rendered(doc), text, reason: why);
        }
      }
    });
  });

  group('omission notices in the export', () {
    const MarkdownEngine engine = MarkdownEngine();
    const String docNotice = '\u2026 the rest of the document is omitted';
    const String marker = '<p class="markdown-omitted">$docNotice</p>\n';

    int markers(String html) =>
        'class="markdown-omitted"'.allMatches(html).length;

    MarkdownDocument cut(String source, {int? maxBlocks}) => engine.parse(
      source,
      options: MarkdownOptions(
        budgets: MarkdownBudgets(
          maxBlocks: maxBlocks ?? MarkdownBudgets.defaultMaxBlocks,
        ),
      ),
    );

    // Mutation: drop omittedRest at toHtml's no-argument path (the first
    // expectation red); write the marker before the footnote section (the
    // footnote case red).
    test('a document cut by maxBlocks ends its export with one marker', () {
      final MarkdownDocument doc = cut('# H\n\np1\n\np2\n\np3\n', maxBlocks: 3);
      expect(doc.toHtml(), '<h1>H</h1>\n<p>p1</p>\n<p>p2</p>\n$marker');
      expect(
        doc.toHtml(render: const MarkdownHtmlRenderOptions()),
        doc.toHtml(),
      );
      expect(doc.toHtml(sanitizeHtml: true), doc.toHtml());

      final MarkdownDocument footnoted = cut(
        'a[^1]\n\n[^1]: n\n\nb\n\nc\n',
        maxBlocks: 4,
      );
      final String html = footnoted.toHtml();
      expect(html, endsWith('</section>\n$marker'));
      expect(markers(html), 1);
      expect(_nestingErrors(html), isEmpty);

      final MarkdownDocument whole = cut('# H\n\np1\n');
      expect(whole.omittedRest, isNull);
      expect(markers(whole.toHtml()), 0);
    });

    // Mutation: return '' for an empty block list without reading
    // omittedRest (the non-empty source red).
    test('maxBlocks 0 on a non-empty source exports the marker alone', () {
      expect(cut('# One\n', maxBlocks: 0).toHtml(), marker);
      expect(cut('', maxBlocks: 0).toHtml(), '');
      expect(cut('', maxBlocks: 0).omittedRest, isNull);
      final MarkdownDocument none = cut('# One\n', maxBlocks: 0);
      final MarkdownHtmlResult result = const HtmlRenderer().renderWithResult(
        none.blocks,
        omittedRest: none.omittedRest,
      );
      expect(result.html, marker);
      expect(result.truncated, isFalse);
      expect(
        const HtmlRenderer().renderDocument(
          none.blocks,
          omittedRest: none.omittedRest,
        ),
        endsWith('<body>\n$marker</body>\n</html>\n'),
      );
      expect(
        const HtmlRenderer().renderDocument(none.blocks),
        endsWith('<body>\n</body>\n</html>\n'),
      );
    });

    // Mutation: test the output budget before writing the marker (every
    // case red: the marker is itself cut); write the marker where the
    // budget trips (red: it lands inside the open table, list or link).
    test('an output budget cut closes every element and ends with the '
        'marker', () {
      final String table =
          '| a | b |\n| - | - |\n'
          '${List<String>.filled(30, '| 1 | 2 |').join('\n')}\n';
      final String list =
          '${List<String>.generate(30, (int i) => '- item $i').join('\n')}\n';
      const String link = '[a *b* c **d** e](/u) f g\n';
      for (final (String source, int budget, String closing)
          in <(String, int, String)>[
            (table, 60, '</tbody>\n</table>\n'),
            (list, 60, '</ul>\n'),
            (link, 20, '</a></p>\n'),
          ]) {
        final MarkdownDocument doc = engine.parse(source);
        final HtmlRenderer renderer = HtmlRenderer(
          options: MarkdownOptions(
            budgets: MarkdownBudgets(maxOutputBytes: budget),
          ),
        );
        final MarkdownHtmlResult result = renderer.renderWithResult(doc.blocks);
        expect(result.truncated, isTrue, reason: source);
        expect(result.html, endsWith('$closing$marker'), reason: source);
        expect(markers(result.html), 1, reason: source);
        expect(_nestingErrors(result.html), isEmpty, reason: source);
        expect(renderer.render(doc.blocks), result.html, reason: source);
      }

      final MarkdownDocument exact = engine.parse('a');
      final MarkdownHtmlResult fit = const HtmlRenderer(
        options: MarkdownOptions(budgets: MarkdownBudgets(maxOutputBytes: 9)),
      ).renderWithResult(exact.blocks);
      expect(fit.html, '<p>a</p>\n');
      expect(fit.truncated, isFalse);
    });

    // Mutation: write the marker for the document rest and for the output
    // budget separately (red: two markers).
    test('a rest and an output budget cut write one marker', () {
      final String source =
          '${List<String>.generate(40, (int i) => 'p$i').join('\n\n')}\n';
      final MarkdownDocument doc = engine.parse(
        source,
        options: const MarkdownOptions(
          budgets: MarkdownBudgets(maxBlocks: 30, maxOutputBytes: 40),
        ),
      );
      expect(doc.omittedRest, isNotNull);
      final String html = doc.toHtml();
      expect(markers(html), 1);
      expect(html, endsWith('</p>\n$marker'));
      final MarkdownHtmlResult result = HtmlRenderer(
        options: doc.options,
      ).renderWithResult(doc.blocks, omittedRest: doc.omittedRest);
      expect(result.truncated, isTrue);
      expect(result.html, html);
    });

    test('a render of blocks writes the marker only when given the rest', () {
      final MarkdownDocument doc = cut('# H\n\np1\n\np2\n\np3\n', maxBlocks: 3);
      const HtmlRenderer renderer = HtmlRenderer();
      expect(markers(renderer.render(doc.blocks)), 0);
      expect(
        renderer.render(doc.blocks, omittedRest: doc.omittedRest),
        doc.toHtml(),
      );
      final MarkdownHtmlResult with_ = renderer.renderDocumentWithResult(
        doc.blocks,
        omittedRest: doc.omittedRest,
      );
      expect(with_.html, contains('<p>p2</p>\n$marker</body>'));
      expect(with_.truncated, isFalse);
      expect(markers(renderer.renderDocumentWithResult(doc.blocks).html), 0);
    });

    // Mutation: write the custom text unescaped (red: a raw `<` in the
    // marker).
    test('omissionText words the marker, escaped', () {
      final MarkdownDocument doc = cut('# One\n\nTwo\n', maxBlocks: 1);
      String words(MarkdownOmission o) => 'CUT:${o.kind.name}:${o.count}&<>';
      final MarkdownHtmlRenderOptions render = MarkdownHtmlRenderOptions(
        omissionText: words,
      );
      expect(
        doc.toHtml(render: render),
        '<h1>One</h1>\n'
        '<p class="markdown-omitted">CUT:documentRest:0&amp;&lt;&gt;</p>\n',
      );
      expect(render, MarkdownHtmlRenderOptions(omissionText: words));
      expect(
        render.hashCode,
        MarkdownHtmlRenderOptions(omissionText: words).hashCode,
      );
      expect(render, isNot(const MarkdownHtmlRenderOptions()));
      expect(render.toString(), contains('omissionText: true'));
    });

    // The export writes raw HTML in full, so the HTML budgets leave nothing
    // out of it and it carries no marker for them.
    test('the HTML limits and the frontmatter budget write no marker', () {
      const String table =
          '<table><tr><td>a</td><td>b</td></tr><tr><td>c</td><td>d</td></tr>'
          '<tr><td>e</td></tr></table>\n';
      const String list = '<ul><li>a</li><li>b</li><li>c</li></ul>\n';
      const String div = '<div><p>1</p><p>2</p><p>3</p></div>\n';
      const MarkdownBudgets caps = MarkdownBudgets(
        maxHtmlTableRows: 1,
        maxHtmlTableColumns: 1,
        maxHtmlListItems: 1,
        maxHtmlBlocks: 2,
      );
      for (final (String name, MarkdownOptions base) in _readings) {
        final MarkdownOptions options = _withBudgets(base, caps);
        for (final (String source, List<String> words)
            in <(String, List<String>)>[
              (table, <String>['a', 'b', 'c', 'd', 'e']),
              (list, <String>['a', 'b', 'c']),
              (div, <String>['1', '2', '3']),
            ]) {
          final MarkdownDocument doc = engine.parse(source, options: options);
          expect(
            <MarkdownOmission>[
              ...doc.blocks.single.omissions,
              ..._resolvedOf(doc).expand((MarkdownBlockNode b) => b.omissions),
            ],
            isNotEmpty,
            reason: '$name: the case omits content',
          );
          final String html = doc.toHtml();
          expect(markers(html), 0, reason: '$name: $source');
          for (final String word in words) {
            expect(html, contains('>$word<'), reason: '$name: $source');
          }
        }
      }
      final StringBuffer frontmatter = StringBuffer('---\n');
      for (int i = 0; i < 1025; i++) {
        frontmatter.write('k$i: $i\n');
      }
      frontmatter.write('---\n\nHello\n');
      final MarkdownDocument doc = engine.parse(frontmatter.toString());
      expect(doc.frontmatter!.omittedEntryCount, 1);
      expect(doc.toHtml(), '<p>Hello</p>\n');
    });
  });

  group('omission notices in plain text', () {
    const MarkdownEngine engine = MarkdownEngine();
    const String docNotice = '\u2026 the rest of the document is omitted';
    const String restNotice = '\u2026 the rest of this HTML block is omitted';

    String rendered(MarkdownDocument doc, {MarkdownOmissionText? words}) =>
        doc.toPlainText(style: MarkdownTextStyle.rendered, omissionText: words);

    /// Expects no block of [doc], at any depth inside an HTML block's
    /// resolved blocks too, to hold a notice in its rendered text.
    void expectNoNoticeInRenderedTextOf(MarkdownDocument doc, String why) {
      for (final MarkdownBlockNode block in <MarkdownBlockNode>[
        ...doc.blocks,
        ..._descendants(_convertedBlocks(doc)),
      ]) {
        expect(
          doc.renderedTextOf(block).text,
          isNot(contains('\u2026')),
          reason: '$why: ${block.runtimeType}',
        );
      }
    }

    // Mutations: write the notices in renderedTextOf too (the
    // renderedTextOf expectations red); read HtmlBlockNode.omissions in
    // the walk (red: the fragment is parsed and memoized); write the HTML
    // notices in source style (the source expectations red).
    test('each HTML notice is its own paragraph where its content is '
        'missing', () {
      const MarkdownBudgets caps = MarkdownBudgets(
        maxHtmlTableRows: 1,
        maxHtmlTableColumns: 1,
        maxHtmlListItems: 1,
      );
      const String table =
          'before\n\n<table><tr><td>a</td><td>b</td></tr>'
          '<tr><td>c</td><td>d</td></tr><tr><td>e</td></tr></table>\n\n'
          'after\n';
      const String list =
          '> <ul><li>a</li><li>b</li><li>c</li></ul>\n\nafter\n';
      for (final (String name, MarkdownOptions base) in _readings) {
        final MarkdownOptions options = _withBudgets(base, caps);
        final MarkdownDocument tableDoc = engine.parse(table, options: options);
        debugResetHtmlFragmentParseCount();
        expect(
          rendered(tableDoc),
          'before\n\na\n\n\u2026 2 more rows omitted\n\n'
          '\u2026 1 more column omitted\n\nafter',
          reason: name,
        );
        expect(tableDoc.toPlainText(), isNot(contains('\u2026')), reason: name);
        if (!options.resolveHtml) {
          expect(debugHtmlFragmentParseCount, 0, reason: name);
        }
        expectNoNoticeInRenderedTextOf(tableDoc, name);

        final MarkdownDocument listDoc = engine.parse(list, options: options);
        expect(
          rendered(listDoc),
          'a\n\n\u2026 2 more items omitted\n\nafter',
          reason: name,
        );
        expect(listDoc.toPlainText(), isNot(contains('\u2026')), reason: name);
        expectNoNoticeInRenderedTextOf(listDoc, name);
      }
    });

    // Mutations: write the fragment's rest when the last resolved block
    // carries it (the github reading red: two notices); never write the
    // fragment's rest (the resolveHtml-off reading red).
    test('the rest of an HTML block is written once, after its kept '
        'blocks', () {
      const String aligned =
          '<div align="center"><p>1</p><p>2</p><p>3</p><p>4</p></div>\n\n'
          'after\n';
      const String nested =
          '<div><table><tr><td>r1</td></tr><tr><td>r2</td></tr></table>'
          '<p>cut</p></div>\n';
      for (final (String name, MarkdownOptions base) in _readings) {
        final MarkdownDocument alignedDoc = engine.parse(
          aligned,
          options: _withBudgets(base, const MarkdownBudgets(maxHtmlBlocks: 3)),
        );
        expect(
          rendered(alignedDoc),
          '1\n\n2\n\n$restNotice\n\nafter',
          reason: name,
        );
        expectNoNoticeInRenderedTextOf(alignedDoc, name);

        // Under the github reading the div is an aligned block, which
        // takes a block of the budget.
        final MarkdownDocument nestedDoc = engine.parse(
          nested,
          options: _withBudgets(
            base,
            MarkdownBudgets(
              maxHtmlTableRows: 1,
              maxHtmlBlocks: base.resolveHtml ? 2 : 1,
            ),
          ),
        );
        debugResetHtmlFragmentParseCount();
        final String text = rendered(nestedDoc);
        expect(text, contains('r1'), reason: name);
        expect(text, isNot(contains('cut')), reason: name);
        expect(
          '\u2026 1 more row omitted'.allMatches(text),
          hasLength(1),
          reason: name,
        );
        expect(restNotice.allMatches(text), hasLength(1), reason: name);
        expect(text, endsWith(restNotice), reason: name);
        if (!base.resolveHtml) {
          expect(debugHtmlFragmentParseCount, 0, reason: name);
        }
        expect(nestedDoc.toPlainText(), isNot(contains('\u2026')));
        expectNoNoticeInRenderedTextOf(nestedDoc, name);

        final MarkdownDocument noneKept = engine.parse(
          'before\n\n$nested\nafter\n',
          options: _withBudgets(base, const MarkdownBudgets(maxHtmlBlocks: 0)),
        );
        expect(
          rendered(noneKept),
          'before\n\n$restNotice\n\nafter',
          reason: name,
        );
      }
    });

    // Mutation: write the entries notice whether or not the frontmatter is
    // shown (the hidden case red).
    test('the frontmatter notice follows the frontmatter when it is shown', () {
      final StringBuffer source = StringBuffer('---\n');
      for (int i = 0; i < 1025; i++) {
        source.write('k$i: $i\n');
      }
      source.write('---\n\nHello\n');
      final MarkdownDocument doc = engine.parse(source.toString());
      final String shown = rendered(doc);
      expect(
        shown,
        endsWith(
          'k1024: 1024\n\n\u2026 1 more frontmatter entry omitted\n\nHello',
        ),
      );
      expect(
        doc.toPlainText(
          style: MarkdownTextStyle.rendered,
          showFrontmatter: false,
        ),
        'Hello',
      );
      expect(doc.toPlainText(), 'Hello');
      expectNoNoticeInRenderedTextOf(doc, 'frontmatter');
    });

    // Mutation: return '' for an empty block list without reading
    // omittedRest (the maxBlocks 0 case red).
    test('the document notice comes last in both styles', () {
      MarkdownOptions blocks(int n) =>
          MarkdownOptions(budgets: MarkdownBudgets(maxBlocks: n));
      final MarkdownDocument doc = engine.parse(
        '# H\n\np1\n\np2\n\np3\n',
        options: blocks(3),
      );
      expect(rendered(doc), 'H\n\np1\n\np2\n\n$docNotice');
      expect(doc.toPlainText(), 'H\n\np1\n\np2\n\n$docNotice');
      expectNoNoticeInRenderedTextOf(doc, 'maxBlocks');

      final MarkdownDocument none = engine.parse('# One\n', options: blocks(0));
      expect(rendered(none), docNotice);
      expect(none.toPlainText(), docNotice);
      final MarkdownDocument empty = engine.parse('', options: blocks(0));
      expect(rendered(empty), '');
      expect(empty.toPlainText(), '');

      final MarkdownDocument whole = engine.parse('# H\n\np1\n');
      expect(rendered(whole), 'H\n\np1');
      expect(whole.toPlainText(), 'H\n\np1');
    });

    // Mutation: drop omissionText at MarkdownEngine.toPlainText's rendered
    // or source branch (red).
    test('omissionText words every notice', () {
      String words(MarkdownOmission o) => '[${o.kind.name} ${o.count}]';
      const String source =
          '<ul><li>a</li><li>b</li></ul>\n\n# H\n\np1\n\np2\n';
      const MarkdownOptions options = MarkdownOptions(
        budgets: MarkdownBudgets(maxHtmlListItems: 1, maxBlocks: 2),
      );
      final MarkdownDocument doc = engine.parse(source, options: options);
      const String expected = 'a\n\n[htmlListItems 1]\n\nH\n\n[documentRest 0]';
      expect(rendered(doc, words: words), expected);
      expect(
        engine.toPlainText(
          source,
          options: options,
          style: MarkdownTextStyle.rendered,
          omissionText: words,
        ),
        expected,
      );
      expect(
        doc.toPlainText(omissionText: words),
        endsWith('\n\nH\n\n[documentRest 0]'),
      );
      expect(
        engine.toPlainText(source, options: options, omissionText: words),
        doc.toPlainText(omissionText: words),
      );
    });
  });

  group('empty omission words', () {
    const MarkdownEngine engine = MarkdownEngine();
    const String docNotice = '\u2026 the rest of the document is omitted';
    const String marker = '<p class="markdown-omitted">$docNotice</p>\n';
    String none(MarkdownOmission omission) => '';

    // Mutations: write a notice for empty words in the rendered walk, in the
    // document notice of plain text, or in the export marker (each red: a
    // blank line closing the plain text, or an empty marker).
    test('leave the notice out of every output', () {
      const String source = '<ul><li>a</li><li>b</li></ul>\n\n# H\n\np1\n';
      const MarkdownOptions options = MarkdownOptions(
        budgets: MarkdownBudgets(maxHtmlListItems: 1, maxBlocks: 2),
      );
      final MarkdownDocument doc = engine.parse(source, options: options);
      expect(
        doc.toPlainText(style: MarkdownTextStyle.rendered, omissionText: none),
        'a\n\nH',
      );
      expect(
        engine.toPlainText(
          source,
          options: options,
          style: MarkdownTextStyle.rendered,
          omissionText: none,
        ),
        'a\n\nH',
      );
      final String sourceText = doc.toPlainText();
      expect(sourceText, endsWith('H\n\n$docNotice'));
      final String sourceBody = sourceText.substring(
        0,
        sourceText.length - '\n\n$docNotice'.length,
      );
      expect(doc.toPlainText(omissionText: none), sourceBody);
      expect(
        engine.toPlainText(source, options: options, omissionText: none),
        sourceBody,
      );
      final String html = doc.toHtml();
      expect(html, endsWith(marker));
      expect(
        doc.toHtml(render: MarkdownHtmlRenderOptions(omissionText: none)),
        html.substring(0, html.length - marker.length),
      );

      final MarkdownDocument cutAll = engine.parse(
        '# One\n',
        options: const MarkdownOptions(budgets: MarkdownBudgets(maxBlocks: 0)),
      );
      expect(
        cutAll.toPlainText(
          style: MarkdownTextStyle.rendered,
          omissionText: none,
        ),
        '',
      );
      expect(cutAll.toPlainText(omissionText: none), '');
      expect(
        cutAll.toHtml(render: MarkdownHtmlRenderOptions(omissionText: none)),
        '',
      );

      final MarkdownDocument long = engine.parse('p1\n\np2\n\np3\n');
      final MarkdownHtmlResult truncated =
          HtmlRenderer(
            options: const MarkdownOptions(
              budgets: MarkdownBudgets(maxOutputBytes: 4),
            ),
          ).renderWithResult(
            long.blocks,
            render: MarkdownHtmlRenderOptions(omissionText: none),
          );
      expect(truncated.truncated, isTrue);
      expect(truncated.html, isNot(contains('markdown-omitted')));
    });
  });
}
