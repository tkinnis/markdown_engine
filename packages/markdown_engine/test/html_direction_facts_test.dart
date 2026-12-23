import 'dart:io';
import 'dart:typed_data';

import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/ast.dart';
import 'package:markdown_engine/src/ast_walkers.dart'
    show recomputeSlugsAndOutline;
import 'package:markdown_engine/src/block_direction.dart';
import 'package:markdown_engine/src/html_block_parser.dart'
    show
        HtmlElement,
        ResolvedHtmlFragment,
        parseHtmlBlockFragment,
        rebindCarriedHtmlFragmentHeadings;
import 'package:markdown_engine/src/reconcile.dart' show pairSingleWindowBlock;
import 'package:test/test.dart';

import 'support/repo_root.dart';

// The direction values an HTML `dir` attribute gives, the one reading of an
// `align` value, and the packed fields that hold a direction on list items,
// aligned blocks, figures, disclosure blocks, definition groups, definition
// lists, HTML tables and HTML cells. The first groups build their nodes by
// hand through the package-internal creators and check that every rebuild
// function carries the bits; the converter groups read the directions the
// HTML converter writes from a parse, and check that every rebuild of a
// parsed tree keeps them.

const SourceSpan _itemSpan = SourceSpan(
  startOffset: 10,
  endOffset: 30,
  startLine: 2,
  endLine: 4,
);

const SourceSpan _bodySpan = SourceSpan(
  startOffset: 12,
  endOffset: 20,
  startLine: 2,
  endLine: 3,
);

ParagraphNode _para(String id, String text) => createFrozenParagraphNode(
  blockId: id,
  children: freezeFreshList(<MarkdownInlineNode>[TextNode(text)]),
  span: _bodySpan,
);

ListItemNode _item({
  String id = 'li',
  bool? taskState = true,
  HtmlDirection direction = HtmlDirection.rtl,
  List<MarkdownBlockNode>? children,
}) => createFrozenListItemNode(
  blockId: id,
  taskState: taskState,
  children: children ?? freezeFreshList(<MarkdownBlockNode>[_para('p', 'a')]),
  span: _itemSpan,
  direction: direction,
);

AlignedBlockNode _aligned({
  String id = 'ab',
  AlignedBlockScope scope = AlignedBlockScope.presentation,
  HtmlDirection direction = HtmlDirection.rtl,
  bool isCenterTag = true,
  bool hasExplicitAlign = true,
  String? anchorId = 'top',
  List<MarkdownBlockNode>? children,
}) => createFrozenAlignedBlockNode(
  blockId: id,
  alignment: TableAlignment.right,
  children: children ?? freezeFreshList(<MarkdownBlockNode>[_para('p', 'a')]),
  anchorId: anchorId,
  isCenterTag: isCenterTag,
  hasExplicitAlign: hasExplicitAlign,
  scope: scope,
  direction: direction,
  span: _itemSpan,
);

FigureBlockNode _figure({
  String id = 'fg',
  HtmlDirection captionDirection = HtmlDirection.rtl,
  List<MarkdownBlockNode>? children,
}) => createFrozenFigureBlockNode(
  blockId: id,
  children: children ?? freezeFreshList(<MarkdownBlockNode>[_para('p', 'a')]),
  caption: 'cap',
  captionInlines: freezeFreshList(<MarkdownInlineNode>[TextNode('cap')]),
  captionIndex: 0,
  captionDirection: captionDirection,
  span: _itemSpan,
);

/// The [HtmlDirection] codes of [directions], one byte each.
Uint8List _codes(List<HtmlDirection> directions) => Uint8List.fromList(<int>[
  for (final HtmlDirection d in directions) d.index,
]);

/// The packed `(first, count, direction)` triples of [triples].
Int32List _scopes(List<(int, int, HtmlDirection)> triples) =>
    Int32List.fromList(<int>[
      for (final (int first, int count, HtmlDirection d) in triples) ...<int>[
        first,
        count,
        d.index,
      ],
    ]);

/// The `div` scopes `[(0, 1, rtl), (1, 1, auto)]` over two groups.
final Int32List _twoDivScopes = _scopes(<(int, int, HtmlDirection)>[
  (0, 1, HtmlDirection.rtl),
  (1, 1, HtmlDirection.auto),
]);

/// Two row scopes: the header row rtl, then both body rows auto.
final Int32List _twoRowScopes = _scopes(<(int, int, HtmlDirection)>[
  (0, 1, HtmlDirection.rtl),
  (1, 2, HtmlDirection.auto),
]);

DetailsBlockNode _details({
  String id = 'dd',
  bool hasSummaryElement = true,
  HtmlDirection summaryDirection = HtmlDirection.rtl,
  List<MarkdownBlockNode>? children,
}) => createFrozenDetailsBlockNode(
  blockId: id,
  summary: 'sum',
  summaryInlines: freezeFreshList(<MarkdownInlineNode>[TextNode('sum')]),
  initiallyOpen: true,
  children: children ?? freezeFreshList(<MarkdownBlockNode>[_para('p', 'a')]),
  hasSummaryElement: hasSummaryElement,
  summaryDirection: summaryDirection,
  span: _itemSpan,
);

/// A group whose term is rtl and whose two definitions are ltr and none,
/// unless told otherwise.
DefinitionGroup _group({
  String suffix = '',
  HtmlDirection termDirection = HtmlDirection.rtl,
  List<HtmlDirection>? definitionDirections = const <HtmlDirection>[
    HtmlDirection.ltr,
    HtmlDirection.none,
  ],
  List<MarkdownBlockNode>? first,
}) => createFrozenDefinitionGroup(
  term: freezeFreshList(<MarkdownInlineNode>[TextNode('term$suffix')]),
  definitions: freezeFreshList(<List<MarkdownBlockNode>>[
    first ?? freezeFreshList(<MarkdownBlockNode>[_para('d1$suffix', 'one')]),
    freezeFreshList(<MarkdownBlockNode>[_para('d2$suffix', 'two')]),
  ]),
  termDirection: termDirection,
  definitionDirections: definitionDirections == null
      ? null
      : _codes(definitionDirections),
  span: _bodySpan,
);

/// A definition list from an HTML `dl` with [_twoDivScopes] over two groups,
/// unless told otherwise.
DefinitionListNode _defList({
  String id = 'dl',
  bool fromHtml = true,
  bool scoped = true,
  Int32List? divScopes,
  List<DefinitionGroup>? groups,
}) => createFrozenDefinitionListNode(
  blockId: id,
  groups:
      groups ??
      freezeFreshList(<DefinitionGroup>[
        _group(),
        _group(suffix: 'b', termDirection: HtmlDirection.none),
      ]),
  fromHtml: fromHtml,
  divScopes: scoped ? (divScopes ?? _twoDivScopes) : null,
  span: _itemSpan,
);

TableCellNode _cell(String text) => createFrozenTableCellNode(
  children: freezeFreshList(<MarkdownInlineNode>[TextNode(text)]),
  alignment: TableAlignment.none,
  span: _bodySpan,
);

/// An HTML table with [_twoRowScopes] over a header row and two body rows,
/// unless told otherwise; with [html] false, the plain table with the same
/// cells.
TableNode _table({
  String id = 'tb',
  bool html = true,
  bool scoped = true,
  Int32List? rowScopes,
}) {
  final List<TableAlignment> alignments = freezeFreshList(<TableAlignment>[
    TableAlignment.none,
  ]);
  final List<TableCellNode> headers = freezeFreshList(<TableCellNode>[
    _cell('h'),
  ]);
  final List<List<TableCellNode>> rows = freezeFreshList(<List<TableCellNode>>[
    freezeFreshList(<TableCellNode>[_cell('a')]),
    freezeFreshList(<TableCellNode>[_cell('b')]),
  ]);
  if (!html) {
    return createFrozenTableNode(
      blockId: id,
      alignments: alignments,
      headers: headers,
      rows: rows,
      span: _itemSpan,
    );
  }
  return createHtmlTableNode(
    blockId: id,
    alignments: alignments,
    headers: headers,
    rows: rows,
    span: _itemSpan,
    rowScopes: scoped ? (rowScopes ?? _twoRowScopes) : null,
  );
}

/// Every direction fact of a group, read through the raw accessors.
List<Object?> _groupFacts(DefinitionGroup g) => <Object?>[
  rawDefinitionTermDirection(g),
  rawDefinitionDirections(g)?.toList(),
];

/// Every fact of a definition list and its groups.
List<Object?> _defListFacts(DefinitionListNode n) => <Object?>[
  rawDefinitionListFromHtml(n),
  rawDefinitionListDivScopes(n)?.toList(),
  for (final DefinitionGroup g in n.groups) ..._groupFacts(g),
];

/// Every fact of a table's class and row scopes.
List<Object?> _tableFacts(TableNode n) => <Object?>[
  rawTableIsHtml(n),
  rawTableRowScopes(n)?.toList(),
  n.omittedRowCount,
];

/// Every fact of an aligned block, read through the raw accessors.
List<Object?> _alignedFacts(AlignedBlockNode n) => <Object?>[
  n.alignment,
  rawAlignedAnchorId(n),
  rawAlignedIsCenterTag(n),
  rawAlignedHasExplicitAlign(n),
  rawAlignedScope(n),
  rawAlignedDirection(n),
];

/// The alignment the converter gives a `div` with the attribute text
/// [attrs]: the aligned block's alignment, or `null` when the `div` is not
/// kept as one.
TableAlignment? _convertedDivAlign(
  String attrs, {
  MarkdownOptions options = const MarkdownOptions(),
}) {
  final MarkdownBlockNode only = parseHtmlBlockFragment(
    '<div $attrs><p>x</p></div>',
    parentBlockId: 'b',
    options: options,
  ).blocks.single;
  return only is AlignedBlockNode ? only.alignment : null;
}

const MarkdownEngine _engine = MarkdownEngine();

/// The engine tag set over the GitHub file-view preset.
final MarkdownOptions _engineSet = const MarkdownOptions.github().copyWith(
  htmlTagSet: MarkdownHtmlTagSet.engine,
);

/// The blocks the one HTML block of [source] resolves to under [options].
List<MarkdownBlockNode> _resolvedOf(String source, MarkdownOptions options) =>
    (_engine.parse(source, options: options).blocks.single as HtmlBlockNode)
        .resolvedBlocks;

/// The one block the HTML block [source] resolves to under [options].
T _onlyBlock<T extends MarkdownBlockNode>(
  String source, [
  MarkdownOptions options = const MarkdownOptions.github(),
]) => _resolvedOf(source, options).single as T;

/// Every direction home of [blocks] and the kind of every other block, in
/// tree order, read through the public getters, so a shifted node is read
/// through its shifted view.
List<String> _homes(List<MarkdownBlockNode> blocks) {
  final List<String> out = <String>[];
  void walk(List<MarkdownBlockNode> list) {
    for (final MarkdownBlockNode b in list) {
      switch (b) {
        case AlignedBlockNode():
          out.add(
            'aligned ${rawAlignedScope(b).name} ${rawAlignedDirection(b).name} '
            '${b.alignment.name} center ${rawAlignedIsCenterTag(b)}',
          );
          walk(b.children);
        case ListNode():
          out.add('list');
          walk(b.items);
        case ListItemNode():
          out.add('item ${rawListItemDirection(b).name}');
          walk(b.children);
        case TableNode():
          out.add('table html ${rawTableIsHtml(b)} ${rawTableRowScopes(b)}');
          for (final List<MarkdownBlockNode> caption in b.captions) {
            out.add('caption');
            walk(caption);
          }
          for (final List<TableCellNode> row in <List<TableCellNode>>[
            b.headers,
            ...b.rows,
          ]) {
            for (final TableCellNode cell in row) {
              out.add(
                'cell ${cell.toPlainText()} '
                '${rawTableCellDirection(cell).name}',
              );
              walk(cell.blocks);
            }
          }
        case DetailsBlockNode():
          out.add('details ${rawDetailsSummaryDirection(b).name}');
          walk(b.children);
        case DefinitionListNode():
          out.add('dl ${rawDefinitionListDivScopes(b)}');
          for (final DefinitionGroup g in b.groups) {
            out.add(
              'group ${rawDefinitionTermDirection(g).name} '
              '${rawDefinitionDirections(g)}',
            );
            for (final List<MarkdownBlockNode> body in g.definitions) {
              walk(body);
            }
          }
        case FigureBlockNode():
          out.add('figure ${rawFigureCaptionDirection(b).name}');
          walk(b.children);
        case BlockQuoteNode():
          out.add('quote');
          walk(b.children);
        case HtmlBlockNode():
          out.add('html');
          walk(b.resolvedBlocks);
        default:
          out.add('${b.runtimeType} ${b.toPlainText()}');
      }
    }
  }

  walk(blocks);
  return out;
}

/// The child of [wrapper], a `presentation` scope with [direction] and no
/// alignment, after checking the wrapper's facts.
MarkdownBlockNode _presented(
  MarkdownBlockNode wrapper,
  HtmlDirection direction, {
  String reason = '',
}) {
  expect(wrapper, isA<AlignedBlockNode>(), reason: reason);
  final AlignedBlockNode aligned = wrapper as AlignedBlockNode;
  expect(
    rawAlignedScope(aligned),
    AlignedBlockScope.presentation,
    reason: reason,
  );
  expect(rawAlignedDirection(aligned), direction, reason: reason);
  expect(aligned.alignment, TableAlignment.none, reason: reason);
  expect(rawAlignedHasExplicitAlign(aligned), isFalse, reason: reason);
  return aligned.children.single;
}

/// Every input the converter groups parse, for the check that
/// `resolveHtml: false` writes no direction home.
const List<String> _directionInputs = <String>[
  '<div dir="rtl">x</div>',
  '<p dir="rtl">Hello.</p>',
  '<p dir="rtl" align="center">x</p>',
  '<ul dir="rtl"><li dir="rtl">a</li></ul>',
  '<li dir="ltr">a</li>',
  '<table dir="rtl"><caption dir="rtl">c</caption><thead dir="ltr"><tr>'
      '<th>h</th></tr></thead><tbody dir="auto"><tr dir="rtl">'
      '<td dir="ltr">x</td><td>y</td></tr></tbody></table>',
  '<pre dir="rtl">x</pre>',
  '<blockquote dir="rtl">q</blockquote>',
  '<details dir="rtl"><summary dir="rtl">s</summary>b</details>',
  '<dl dir="rtl"><dt dir="rtl">t</dt><dd dir="ltr">d</dd><dd>e</dd></dl>',
  '<dl><div dir="rtl"><dt>a</dt><dd>b</dd></div>'
      '<div><dt>c</dt><dd>d</dd></div></dl>',
  '<hr dir="rtl">',
  '<h2 dir="rtl">t</h2>',
  '<h2 dir="rtl">t<p>x</p></h2>',
  '<center dir="rtl">x</center>',
  '<div><figure dir="rtl"><img src="a.png"><figcaption dir="rtl">c'
      '</figcaption></figure></div>',
  '- <div dir="rtl">مرحبا\n- English\n',
];

/// One HTML block holding every direction home the converter writes under
/// the GitHub preset, with a heading inside each container so a slug walk
/// rebuilds it.
const String _rebuildSource =
    '<ul dir="rtl"><li dir="rtl"><h3>Item</h3></li></ul>\n'
    '<table><thead dir="ltr"><tr><th dir="rtl">h</th></tr></thead>'
    '<tbody dir="auto"><tr dir="rtl"><td dir="ltr"><h3>Cell</h3></td>'
    '<td>y</td></tr></tbody></table>\n'
    '<details><summary dir="rtl">s</summary><h3>Body</h3></details>\n'
    '<dl><div dir="rtl"><dt dir="ltr">t</dt><dd dir="rtl"><h3>Def</h3></dd>'
    '<dd>e</dd></div></dl>\n'
    '<div dir="rtl"><p dir="ltr">p</p></div>';

/// The homes of [_rebuildSource]'s blocks under the GitHub preset.
const List<String> _rebuildHomes = <String>[
  'aligned presentation rtl none center false',
  'list',
  'item rtl',
  'HeadingNode Item',
  'table html true [0, 1, 1, 1, 1, 3, 1, 1, 2]',
  'cell h rtl',
  'cell  none',
  'cell Cell ltr',
  'HeadingNode Cell',
  'cell y none',
  'details rtl',
  'HeadingNode Body',
  'dl [0, 1, 2]',
  'group ltr [2, 0]',
  'HeadingNode Def',
  'ParagraphNode e',
  'aligned div rtl none center false',
  'aligned presentation ltr none center false',
  'ParagraphNode p',
];

/// [inlines] as short strings: a raw token's HTML, a text's text, and the
/// kind and plain text of any other node.
List<String> _shape(List<MarkdownInlineNode> inlines) => <String>[
  for (final MarkdownInlineNode n in inlines)
    switch (n) {
      RawHtmlInlineNode(:final String html) => html,
      TextNode(:final String text) => text,
      LinkNode() => 'link ${n.destination} (${n.toPlainText()})',
      KbdInlineNode() => 'kbd (${n.toPlainText()})',
      AnchorInlineNode() => 'anchor ${n.id} (${n.toPlainText()})',
      StrongNode() => 'strong (${n.toPlainText()})',
      SubscriptNode() => 'sub (${n.toPlainText()})',
      _ => '${n.runtimeType} (${n.toPlainText()})',
    },
];

/// The inlines of the one paragraph the HTML block [source] resolves to.
List<MarkdownInlineNode> _htmlInlines(
  String source, [
  MarkdownOptions options = const MarkdownOptions.github(),
]) => _onlyBlock<ParagraphNode>(source, options).children;

/// The inlines of the Markdown paragraph [source].
List<MarkdownInlineNode> _paragraphInlines(
  String source, [
  MarkdownOptions options = const MarkdownOptions.github(),
]) => (_engine.parse(source, options: options).blocks.single as ParagraphNode)
    .children;

/// The blocks the HTML block text [source] converts to under the GitHub
/// preset.
List<MarkdownBlockNode> _fragmentOf(String source) => parseHtmlBlockFragment(
  source,
  parentBlockId: 'b',
  options: const MarkdownOptions.github(),
).blocks;

/// [inner] inside the scope tokens of an inline element with `dir="rtl"`.
List<String> _inRtl(List<String> inner) => <String>[
  '<span dir="rtl">',
  ...inner,
  '</span>',
];

/// Every inline scope and distributed wrapper input of the converter
/// groups, each a closed block.
const List<String> _scopeInputs = <String>[
  '<p><span dir="rtl">x</span> y</p>',
  '<p><a href="/x" dir="rtl">t</a></p>',
  '<p><kbd dir="rtl">k</kbd></p>',
  '<p><a dir="rtl">t</a></p>',
  '<p><a id="x" dir="rtl">t</a></p>',
  '<p><b dir="rtl">x</b></p>',
  '<p><sub dir="rtl">x</sub></p>',
  '<p><u dir="rtl">x</u></p>',
  'Text <a href="/x" dir="rtl">t</a> and <kbd dir="rtl">k</kbd>',
  'Text <span dir="rtl">s</span> <b dir="rtl">b</b>',
  '<bdi>x</bdi>',
  '<p><bdi>x</bdi></p>',
  '<bdo dir="rtl">x</bdo>',
  '<p><bdo dir="rtl">x</bdo></p>',
  '<div><bdi>x</bdi> <span dir="rtl">y</span></div>',
  '<span dir="rtl">\n<p>x</p>\n</span>',
  '<a id="n" dir="rtl">\n<p>x</p>\n</a>',
  '<p><span dir="rtl">x</p>',
  '- <span dir="rtl"><ul><li>a</li><li>b</li></ul></span>',
  '<p>between</p>',
  '- <span dir="rtl"><ul><li>a<ul><li>x</li></ul></li></ul></span>',
  _anchorAroundLinks,
  '<a id="n" dir="rtl">\n<p>see https://example.com/x and \$x\$ and '
      'www.example.com</p>\n</a>',
  '<p><font dir="rtl">x</font> <span dir="rtl">y</span></p>',
  'Text <kbd dir="rtl">k',
  '<p><b\ndir="rtl">x</b\n></p>',
];

/// An `<a>` that names an anchor and links nowhere, around a paragraph
/// holding a URL, dollar math and a `www.` autolink.
const String _anchorAroundLinks =
    '<a id="n">\n<p>see https://example.com/x and \$x\$ and '
    'www.example.com</p>\n</a>';

/// An aligned block of [scope] over [children] (or [child], or one
/// paragraph), with the explicit-align bit set when [alignment] is not none
/// and the block is not a `<center>`, as the converter sets it.
AlignedBlockNode _exportDiv({
  AlignedBlockScope scope = AlignedBlockScope.div,
  TableAlignment alignment = TableAlignment.none,
  HtmlDirection direction = HtmlDirection.none,
  bool center = false,
  MarkdownBlockNode? child,
  List<MarkdownBlockNode>? children,
}) => createFrozenAlignedBlockNode(
  blockId: 'ab',
  alignment: alignment,
  children: freezeFreshList(
    children ?? <MarkdownBlockNode>[child ?? _para('p', 'a')],
  ),
  anchorId: null,
  isCenterTag: center,
  hasExplicitAlign: !center && alignment != TableAlignment.none,
  scope: scope,
  direction: direction,
  span: _itemSpan,
);

/// A loose bullet list of [items], one plain item unless told otherwise.
ListNode _exportList({List<ListItemNode>? items}) => createFrozenListNode(
  blockId: 'ls',
  ordered: false,
  start: 1,
  tight: false,
  delimiter: '-',
  items: freezeFreshList(
    items ??
        <ListItemNode>[_item(taskState: null, direction: HtmlDirection.none)],
  ),
  span: _itemSpan,
);

/// An HTML table with [headers] (header `h` unless told otherwise) over
/// [rows] (rows `a` and `b` unless told otherwise, `b` a cell holding a
/// paragraph when [rich] holds), with [rowScopes] and [captions].
TableNode _exportTable({
  List<TableCellNode>? headers,
  List<List<TableCellNode>>? rows,
  Int32List? rowScopes,
  List<List<MarkdownBlockNode>> captions = const <List<MarkdownBlockNode>>[],
  bool rich = false,
}) {
  final List<List<TableCellNode>> body =
      rows ??
      <List<TableCellNode>>[
        <TableCellNode>[_cell('a')],
        <TableCellNode>[
          if (rich)
            createHtmlTableCellNode(
              children: emptyFrozenInlineList,
              blocks: freezeFreshList(<MarkdownBlockNode>[_para('b', 'b')]),
              alignment: TableAlignment.none,
              span: _bodySpan,
              direction: HtmlDirection.none,
            )
          else
            _cell('b'),
        ],
      ];
  return createHtmlTableNode(
    blockId: 'tb',
    alignments: freezeFreshList(<TableAlignment>[TableAlignment.none]),
    headers: freezeFreshList(headers ?? <TableCellNode>[_cell('h')]),
    rows: freezeFreshList(<List<TableCellNode>>[
      for (final List<TableCellNode> row in body) freezeFreshList(row),
    ]),
    captions: freezeFreshList(<List<MarkdownBlockNode>>[
      for (final List<MarkdownBlockNode> c in captions) freezeFreshList(c),
    ]),
    span: _itemSpan,
    rowScopes: rowScopes,
    holdsBlocks:
        captions.isNotEmpty ||
        body.any(
          (List<TableCellNode> row) =>
              row.any((TableCellNode c) => rawTableCellBlocks(c).isNotEmpty),
        ),
  );
}

void main() {
  group('values and packed fields', () {
    test('parseHtmlDirValue matches the keywords in any ASCII case, '
        'untrimmed', () {
      // Mutation: trim the value (" rtl" and "rtl " read rtl).
      expect(parseHtmlDirValue('RTL'), HtmlDirection.rtl);
      expect(parseHtmlDirValue('AUTO'), HtmlDirection.auto);
      expect(parseHtmlDirValue('ltr'), HtmlDirection.ltr);
      expect(parseHtmlDirValue('Auto'), HtmlDirection.auto);
      expect(parseHtmlDirValue(' rtl'), HtmlDirection.none);
      expect(parseHtmlDirValue('rtl '), HtmlDirection.none);
      expect(parseHtmlDirValue(''), HtmlDirection.none);
      expect(parseHtmlDirValue('rtl;'), HtmlDirection.none);
      expect(parseHtmlDirValue('right'), HtmlDirection.none);
      expect(HtmlDirection.none.index, 0);
    });

    test('parseHtmlAlignValue is the converter reading of align', () {
      // Mutation: drop the trim (" Center " reads null, and the converter,
      // which calls it, keeps no aligned block).
      const Map<String, TableAlignment?> expected = <String, TableAlignment?>{
        'center': TableAlignment.center,
        ' Center ': TableAlignment.center,
        'end': TableAlignment.right,
        'start': TableAlignment.left,
        'RIGHT': TableAlignment.right,
        'justify': null,
      };
      expected.forEach((String value, TableAlignment? alignment) {
        expect(parseHtmlAlignValue(value), alignment, reason: value);
        expect(
          _convertedDivAlign('align="$value"'),
          alignment,
          reason: 'converted <div align="$value">',
        );
      });
    });

    test('the converter reads a text-align style only without resolveHtml', () {
      // Mutation: drop the style fallback from the converter's reading.
      expect(
        _convertedDivAlign('style="text-align: center"'),
        TableAlignment.center,
      );
      expect(
        _convertedDivAlign('style="color: red; text-align: END !important"'),
        TableAlignment.right,
      );
      expect(
        _convertedDivAlign(
          'style="text-align: center"',
          options: const MarkdownOptions(resolveHtml: true),
        ),
        TableAlignment.none,
      );
    });

    test('a frozen list item packs direction in bits 5-6 beside its task '
        'state and frozen flag', () {
      // Mutations: store the direction in bits 3-4 (the tightness bits read
      // non-zero); `_frozen => _state >= 4` (the shifted-back item below,
      // which has a direction and no frozen bit, returns its stored list).
      final List<MarkdownBlockNode> body = <MarkdownBlockNode>[_para('p', 'a')];
      final ListItemNode item = _item(children: body);
      expect(item.taskState, isTrue);
      expect(rawListItemDirection(item), HtmlDirection.rtl);
      expect(identical(item.children, body), isTrue);
      final int state = rawListItemState(item);
      expect(state, lessThan(128));
      expect(state & 3, 3, reason: 'task bits: checked');
      expect(state & 4, 4, reason: 'frozen bit');
      expect(state & 0x18, 0, reason: 'tightness bits stay zero');
      expect((state >> 5) & 3, HtmlDirection.rtl.index);

      for (final HtmlDirection direction in HtmlDirection.values) {
        for (final bool? task in <bool?>[null, false, true]) {
          final ListItemNode n = _item(taskState: task, direction: direction);
          expect(n.taskState, task);
          expect(rawListItemDirection(n), direction);
          expect(rawListItemState(n), lessThan(128));
          final ListItemNode shifted = n.shiftSpan(3, 1);
          expect(shifted.taskState, task);
          expect(rawListItemDirection(shifted), direction);
          expect(rawListItemState(shifted) & 4, 0);
        }
      }

      final ListItemNode back = item.shiftSpan(7, 1).shiftSpan(-7, -1);
      expect(rawListItemDirection(back), HtmlDirection.rtl);
      expect(rawListItemState(back) & 4, 0);
      expect(identical(back.children, body), isFalse);
      expect(() => back.children.add(_para('q', 'b')), throwsUnsupportedError);
    });

    test('nodes differing only in direction are unequal; frozen and unfrozen '
        'nodes with equal fields are equal', () {
      // Mutations: leave the direction out of `==` (or out of hashCode and
      // the content hash); compare the frozen bit in `==`.
      final List<(MarkdownBlockNode, MarkdownBlockNode)> differing =
          <(MarkdownBlockNode, MarkdownBlockNode)>[
            (_item(), _item(direction: HtmlDirection.ltr)),
            (_item(), _item(direction: HtmlDirection.none)),
            (_aligned(), _aligned(direction: HtmlDirection.auto)),
            (_aligned(), _aligned(direction: HtmlDirection.none)),
            (_figure(), _figure(captionDirection: HtmlDirection.ltr)),
            (_figure(), _figure(captionDirection: HtmlDirection.none)),
          ];
      for (final (MarkdownBlockNode a, MarkdownBlockNode b) in differing) {
        expect(a, isNot(equals(b)), reason: '${a.runtimeType} ==');
        expect(a.hashCode, isNot(b.hashCode), reason: '${a.runtimeType} hash');
        expect(
          a.contentHash,
          isNot(b.contentHash),
          reason: '${a.runtimeType} content hash',
        );
      }
      for (final MarkdownBlockNode frozen in <MarkdownBlockNode>[
        _item(),
        _aligned(),
        _figure(),
      ]) {
        final MarkdownBlockNode unfrozen = frozen
            .shiftSpan(5, 2)
            .shiftSpan(-5, -2);
        expect(unfrozen, equals(frozen), reason: '${frozen.runtimeType} ==');
        expect(unfrozen.hashCode, frozen.hashCode);
        expect(unfrozen.contentHash, frozen.contentHash);
      }
    });

    test('a div scope and a presentation scope over one paragraph differ', () {
      // Mutation: leave the scope out of `==` and hashCode (or out of the
      // content hash).
      final AlignedBlockNode div = _aligned(
        scope: AlignedBlockScope.div,
        isCenterTag: false,
      );
      final AlignedBlockNode presentation = _aligned(isCenterTag: false);
      expect(rawAlignedScope(div), AlignedBlockScope.div);
      expect(rawAlignedScope(presentation), AlignedBlockScope.presentation);
      expect(div, isNot(equals(presentation)));
      expect(div.hashCode, isNot(presentation.hashCode));
      expect(div.contentHash, isNot(presentation.contentHash));
      final AlignedBlockNode container = _aligned(
        scope: AlignedBlockScope.container,
      );
      expect(rawAlignedScope(container), AlignedBlockScope.container);
      expect(rawAlignedIsCenterTag(container), isTrue);
      expect(rawAlignedDirection(container), HtmlDirection.rtl);
    });

    test('the content equality reconcile pairs on tells a direction or a '
        'scope apart, and a one-block window takes the next one', () {
      // Mutations: in the content-equality arm, compare the list item's task
      // code in place of its state facts; mask the aligned block's flag facts
      // to its low three bits; leave the figure's flag facts out. Each
      // pairs an item, scope or caption edited only in its direction as
      // equal, so the window keeps the previous node and its stale facts.
      final List<(MarkdownBlockNode, MarkdownBlockNode)> differing =
          <(MarkdownBlockNode, MarkdownBlockNode)>[
            (_item(), _item(direction: HtmlDirection.none)),
            (_item(), _item(direction: HtmlDirection.ltr)),
            (_aligned(), _aligned(direction: HtmlDirection.none)),
            (
              _aligned(scope: AlignedBlockScope.div, isCenterTag: false),
              _aligned(isCenterTag: false),
            ),
            (
              _aligned(scope: AlignedBlockScope.container),
              _aligned(scope: AlignedBlockScope.presentation),
            ),
            (_figure(), _figure(captionDirection: HtmlDirection.none)),
          ];
      for (final (MarkdownBlockNode a, MarkdownBlockNode b) in differing) {
        final String kind = '${a.runtimeType}';
        expect(blockContentEqualsNoHash(a, b), isFalse, reason: kind);
        expect(
          blockContentEqualsNoHash(a, b, compareHeadingSlugs: false),
          isFalse,
          reason: kind,
        );
        expect(debugBlockStructuralContentEquals(a, b), isFalse, reason: kind);
        expect(blockContentEquals(a, b), isFalse, reason: kind);
      }
      for (final MarkdownBlockNode frozen in <MarkdownBlockNode>[
        _item(),
        _aligned(),
        _figure(),
      ]) {
        final MarkdownBlockNode unfrozen = frozen
            .shiftSpan(5, 2)
            .shiftSpan(-5, -2);
        expect(blockContentEqualsNoHash(frozen, unfrozen), isTrue);
        expect(debugBlockStructuralContentEquals(frozen, unfrozen), isTrue);
      }

      String allocate(String id) => 'fresh-$id';
      final MarkdownBlockNode item = pairSingleWindowBlock(
        _item(),
        _item(direction: HtmlDirection.none),
        allocate,
      );
      expect(item.blockId, 'li');
      expect(rawListItemDirection(item as ListItemNode), HtmlDirection.none);
      final MarkdownBlockNode aligned = pairSingleWindowBlock(
        _aligned(),
        _aligned(direction: HtmlDirection.ltr, scope: AlignedBlockScope.div),
        allocate,
      );
      expect(aligned.blockId, 'ab');
      expect(
        rawAlignedDirection(aligned as AlignedBlockNode),
        HtmlDirection.ltr,
      );
      expect(rawAlignedScope(aligned), AlignedBlockScope.div);
      final MarkdownBlockNode figure = pairSingleWindowBlock(
        _figure(),
        _figure(captionDirection: HtmlDirection.auto),
        allocate,
      );
      expect(figure.blockId, 'fg');
      expect(
        rawFigureCaptionDirection(figure as FigureBlockNode),
        HtmlDirection.auto,
      );
    });

    test('a public aligned block equals the parsed node for every element '
        'whose align a parser reads', () {
      // Mutations: the public constructor leaves the explicit-align bit off;
      // the converter's one wrapper for an element's own align (a heading
      // and a paragraph with resolveHtml off, and a div, reach it) or either
      // fold of a `<div align>` around Markdown blocks leaves the bit off.
      // Under resolveHtml a heading's and a paragraph's own align is a
      // `presentation` scope, which the converter groups pin.
      const MarkdownOptions resolve = MarkdownOptions(resolveHtml: true);
      for (final (String source, MarkdownOptions options)
          in <(String, MarkdownOptions)>[
            ('<div align="center">\n\nx\n\n</div>\n', const MarkdownOptions()),
            ('<div align="center">\n\nx\n\n</div>\n', MarkdownOptions.github()),
            (
              '<div align="center">\n\nx\n\ny\n\n</div>\n',
              const MarkdownOptions(),
            ),
            (
              '<div align="center">\n\nx\n\ny\n\n</div>\n',
              MarkdownOptions.github(),
            ),
            ('<div align="center"><p>x</p></div>\n', resolve),
            ('<div align="center"><p>x</p><p>y</p></div>\n', resolve),
            ('<h1 align="center">x</h1>\n', const MarkdownOptions()),
            ('<p align="center">x</p>\n', const MarkdownOptions()),
          ]) {
        final MarkdownBlockNode top = const MarkdownEngine()
            .parse(source, options: options)
            .blocks
            .single;
        final AlignedBlockNode parsed = top is HtmlBlockNode
            ? top.resolvedBlocks.single as AlignedBlockNode
            : top as AlignedBlockNode;
        expect(rawAlignedHasExplicitAlign(parsed), isTrue, reason: source);
        expect(rawAlignedScope(parsed), AlignedBlockScope.div);
        expect(rawAlignedDirection(parsed), HtmlDirection.none);
        final AlignedBlockNode public = AlignedBlockNode(
          blockId: parsed.blockId,
          alignment: TableAlignment.center,
          children: parsed.children,
          span: parsed.span,
        );
        expect(public, equals(parsed), reason: source);
        expect(public.hashCode, parsed.hashCode);
        expect(public.contentHash, parsed.contentHash);
      }
      const AlignedBlockNode none = AlignedBlockNode(
        blockId: 'n',
        alignment: TableAlignment.none,
      );
      expect(rawAlignedHasExplicitAlign(none), isFalse);
    });

    test('the rebind helpers keep every field', () {
      // Mutations: leave `_flags` out of `rebindFrozenFigure`; drop the
      // flags in `rebindFrozenAlignedBlock`; drop the state in
      // `rebindFrozenListItem`.
      final FigureBlockNode figure = _figure();
      final AlignedBlockNode aligned = _aligned();
      final ListItemNode item = _item();
      final List<MarkdownBlockNode> body = freezeFreshList(<MarkdownBlockNode>[
        _para('p2', 'b'),
      ]);
      for (final FigureBlockNode source in <FigureBlockNode>[
        figure,
        figure.shiftSpan(4, 1),
      ]) {
        for (final FigureBlockNode copy in <FigureBlockNode>[
          rebindFrozenFigure(source, blockId: 'renamed'),
          rebindFrozenFigure(source, children: body),
        ]) {
          expect(rawFigureCaptionDirection(copy), HtmlDirection.rtl);
          expect(copy.captionIndex, 0);
          expect(copy.caption, 'cap');
        }
      }
      for (final AlignedBlockNode source in <AlignedBlockNode>[
        aligned,
        aligned.shiftSpan(4, 1),
      ]) {
        final AlignedBlockNode renamed = rebindFrozenAlignedBlock(
          source,
          blockId: 'renamed',
        );
        expect(renamed.blockId, 'renamed');
        expect(_alignedFacts(renamed), _alignedFacts(aligned));
        expect(renamed.children, source.children);
        expect(renamed.span, source.span);
        final AlignedBlockNode rebuilt = rebindFrozenAlignedBlock(
          source,
          children: body,
        );
        expect(_alignedFacts(rebuilt), _alignedFacts(aligned));
        expect(identical(rebuilt.children, body), isTrue);
        final AlignedBlockNode anchored = rebindFrozenAlignedBlock(
          source,
          anchorId: 'other',
        );
        expect(rawAlignedAnchorId(anchored), 'other');
        expect(rawAlignedDirection(anchored), HtmlDirection.rtl);
        expect(rawAlignedScope(anchored), AlignedBlockScope.presentation);
      }
      for (final ListItemNode source in <ListItemNode>[
        item,
        item.shiftSpan(4, 1),
      ]) {
        for (final ListItemNode copy in <ListItemNode>[
          rebindFrozenListItem(source, blockId: 'renamed'),
          rebindFrozenListItem(source, children: body),
          rebindFrozenListItem(source, span: _bodySpan),
        ]) {
          expect(copy.taskState, isTrue);
          expect(rawListItemDirection(copy), HtmlDirection.rtl);
          expect(rawListItemState(copy) & 0x18, 0);
        }
      }
    });

    test('a public aligned block without an alignment still exports '
        'align="none"', () {
      // Mutation: write `align` on a `div` only when the explicit-align bit
      // is set.
      final String html = const HtmlRenderer().render(<MarkdownBlockNode>[
        AlignedBlockNode(
          blockId: 'a',
          alignment: TableAlignment.none,
          children: <MarkdownBlockNode>[_para('p', 'x')],
        ),
      ]);
      expect(html, contains('<div align="none">'));
    });

    test('details, definition groups, definition lists and HTML tables read '
        'back each direction home', () {
      // Mutations, one per home, each in its factory: drop the summary
      // direction, the term direction, the definition directions, the
      // from-HTML bit, the div scopes or the row scopes (the value then
      // reads none, false or null).
      for (final HtmlDirection direction in HtmlDirection.values) {
        for (final bool hasSummary in <bool>[true, false]) {
          final DetailsBlockNode details = _details(
            hasSummaryElement: hasSummary,
            summaryDirection: direction,
          );
          for (final DetailsBlockNode n in <DetailsBlockNode>[
            details,
            details.shiftSpan(3, 1),
          ]) {
            expect(rawDetailsSummaryDirection(n), direction);
            expect(rawDetailsHasSummaryElement(n), hasSummary);
          }
        }
      }

      final DefinitionGroup group = _group();
      expect(rawDefinitionTermDirection(group), HtmlDirection.rtl);
      expect(rawDefinitionDirections(group), <int>[
        HtmlDirection.ltr.index,
        HtmlDirection.none.index,
      ]);
      expect(_groupFacts(group.shiftSpan(3, 1)), _groupFacts(group));
      expect(
        _groupFacts(
          _group(
            termDirection: HtmlDirection.auto,
            definitionDirections: <HtmlDirection>[
              HtmlDirection.none,
              HtmlDirection.rtl,
            ],
          ),
        ),
        <Object?>[
          HtmlDirection.auto,
          <int>[0, HtmlDirection.rtl.index],
        ],
      );
      expect(
        _groupFacts(
          _group(termDirection: HtmlDirection.none, definitionDirections: null),
        ),
        <Object?>[HtmlDirection.none, null],
      );

      final DefinitionListNode list = _defList();
      expect(rawDefinitionListFromHtml(list), isTrue);
      expect(rawDefinitionListDivScopes(list), <int>[
        0,
        1,
        HtmlDirection.rtl.index,
        1,
        1,
        HtmlDirection.auto.index,
      ]);
      expect(_defListFacts(list.shiftSpan(3, 1)), _defListFacts(list));
      final DefinitionListNode markdownList = _defList(
        fromHtml: false,
        scoped: false,
      );
      expect(rawDefinitionListFromHtml(markdownList), isFalse);
      expect(rawDefinitionListDivScopes(markdownList), isNull);

      final TableNode table = _table();
      expect(rawTableIsHtml(table), isTrue);
      expect(rawTableRowScopes(table), <int>[
        0,
        1,
        HtmlDirection.rtl.index,
        1,
        2,
        HtmlDirection.auto.index,
      ]);
      expect(_tableFacts(_table(scoped: false)), <Object?>[true, null, 0]);
      expect(_tableFacts(_table(html: false)), <Object?>[false, null, 0]);

      // The public constructors build nodes that carry no direction.
      const DetailsBlockNode publicDetails = DetailsBlockNode(
        blockId: 'pd',
        summary: 's',
      );
      expect(rawDetailsHasSummaryElement(publicDetails), isTrue);
      expect(rawDetailsSummaryDirection(publicDetails), HtmlDirection.none);
      expect(_groupFacts(const DefinitionGroup()), <Object?>[
        HtmlDirection.none,
        null,
      ]);
      const DefinitionListNode publicList = DefinitionListNode(blockId: 'pl');
      expect(rawDefinitionListFromHtml(publicList), isFalse);
      expect(rawDefinitionListDivScopes(publicList), isNull);
      expect(_tableFacts(const TableNode(blockId: 'pt')), <Object?>[
        false,
        null,
        0,
      ]);
    });

    test('details, groups, lists and HTML tables differing only in a '
        'direction home are unequal; frozen and unfrozen nodes are equal', () {
      // Mutations: leave the summary flags, a group's flags or definition
      // directions, the list's flags or div scopes, or the table's row
      // scopes out of `==` (or out of hashCode and the content hash).
      final List<DefinitionGroup> plainGroups = <DefinitionGroup>[
        _group(suffix: 'b', termDirection: HtmlDirection.none),
      ];
      DefinitionListNode listWith(DefinitionGroup first) => _defList(
        groups: freezeFreshList(<DefinitionGroup>[first, ...plainGroups]),
      );
      final List<(MarkdownBlockNode, MarkdownBlockNode)> differing =
          <(MarkdownBlockNode, MarkdownBlockNode)>[
            (_details(), _details(summaryDirection: HtmlDirection.ltr)),
            (_details(), _details(summaryDirection: HtmlDirection.none)),
            (
              _details(hasSummaryElement: false),
              _details(
                hasSummaryElement: false,
                summaryDirection: HtmlDirection.none,
              ),
            ),
            (
              listWith(_group()),
              listWith(_group(termDirection: HtmlDirection.ltr)),
            ),
            (
              listWith(_group()),
              listWith(
                _group(
                  definitionDirections: <HtmlDirection>[
                    HtmlDirection.rtl,
                    HtmlDirection.none,
                  ],
                ),
              ),
            ),
            (listWith(_group()), listWith(_group(definitionDirections: null))),
            (_defList(), _defList(fromHtml: false)),
            (_defList(), _defList(scoped: false)),
            (
              _defList(),
              _defList(
                divScopes: _scopes(<(int, int, HtmlDirection)>[
                  (0, 2, HtmlDirection.rtl),
                ]),
              ),
            ),
            (_table(), _table(scoped: false)),
            (
              _table(),
              _table(
                rowScopes: _scopes(<(int, int, HtmlDirection)>[
                  (0, 3, HtmlDirection.rtl),
                ]),
              ),
            ),
          ];
      for (final (MarkdownBlockNode a, MarkdownBlockNode b) in differing) {
        expect(a, isNot(equals(b)), reason: '${a.runtimeType} ==');
        expect(b, isNot(equals(a)), reason: '${a.runtimeType} == reversed');
        expect(a.hashCode, isNot(b.hashCode), reason: '${a.runtimeType} hash');
        expect(
          a.contentHash,
          isNot(b.contentHash),
          reason: '${a.runtimeType} content hash',
        );
      }
      for (final (DefinitionGroup a, DefinitionGroup b)
          in <(DefinitionGroup, DefinitionGroup)>[
            (_group(), _group(termDirection: HtmlDirection.auto)),
            (_group(), _group(definitionDirections: null)),
          ]) {
        expect(a, isNot(equals(b)));
        expect(a.hashCode, isNot(b.hashCode));
      }

      for (final MarkdownBlockNode frozen in <MarkdownBlockNode>[
        _details(),
        _defList(),
        _table(),
        _table(html: false),
      ]) {
        final MarkdownBlockNode unfrozen = frozen
            .shiftSpan(5, 2)
            .shiftSpan(-5, -2);
        expect(unfrozen, equals(frozen), reason: '${frozen.runtimeType} ==');
        expect(unfrozen.hashCode, frozen.hashCode);
        expect(unfrozen.contentHash, frozen.contentHash);
      }
      final DefinitionGroup group = _group();
      final DefinitionGroup unfrozenGroup = group
          .shiftSpan(5, 2)
          .shiftSpan(-5, -2);
      expect(unfrozenGroup, equals(group));
      expect(unfrozenGroup.hashCode, group.hashCode);

      // A public node, which is not frozen, equals the frozen node that
      // carries no direction.
      final DefinitionGroup plain = _group(
        termDirection: HtmlDirection.none,
        definitionDirections: null,
      );
      final DefinitionGroup public = DefinitionGroup(
        term: plain.term,
        definitions: plain.definitions,
        span: plain.span,
      );
      expect(public, equals(plain));
      expect(public.hashCode, plain.hashCode);
      final DetailsBlockNode plainDetails = _details(
        summaryDirection: HtmlDirection.none,
      );
      final DetailsBlockNode publicDetails = DetailsBlockNode(
        blockId: plainDetails.blockId,
        summary: plainDetails.summary,
        summaryInlines: plainDetails.summaryInlines,
        initiallyOpen: plainDetails.initiallyOpen,
        children: plainDetails.children,
        span: plainDetails.span,
      );
      expect(publicDetails, equals(plainDetails));
      expect(publicDetails.hashCode, plainDetails.hashCode);
      expect(publicDetails.contentHash, plainDetails.contentHash);
      final DefinitionListNode plainList = _defList(
        fromHtml: false,
        scoped: false,
        groups: freezeFreshList(<DefinitionGroup>[plain]),
      );
      final DefinitionListNode publicList = DefinitionListNode(
        blockId: plainList.blockId,
        groups: <DefinitionGroup>[public],
        span: plainList.span,
      );
      expect(publicList, equals(plainList));
      expect(publicList.hashCode, plainList.hashCode);
      expect(publicList.contentHash, plainList.contentHash);
    });

    test('the content equality reconcile pairs on tells each direction home '
        'apart, and a one-block window takes the next one', () {
      // Mutations: leave the summary flags, the group facts or the list
      // facts out of the content-equality arm, or the row scopes out of the
      // table arm. Each pairs a node edited only in a direction as equal,
      // so the window keeps the previous node and its stale facts.
      final List<(MarkdownBlockNode, MarkdownBlockNode)> differing =
          <(MarkdownBlockNode, MarkdownBlockNode)>[
            (_details(), _details(summaryDirection: HtmlDirection.none)),
            (
              _defList(),
              _defList(
                groups: freezeFreshList(<DefinitionGroup>[
                  _group(termDirection: HtmlDirection.none),
                  _group(suffix: 'b', termDirection: HtmlDirection.none),
                ]),
              ),
            ),
            (
              _defList(),
              _defList(
                groups: freezeFreshList(<DefinitionGroup>[
                  _group(definitionDirections: null),
                  _group(suffix: 'b', termDirection: HtmlDirection.none),
                ]),
              ),
            ),
            (_defList(), _defList(fromHtml: false)),
            (_defList(), _defList(scoped: false)),
            (_table(), _table(scoped: false)),
            (_table(), _table(html: false)),
          ];
      for (final (MarkdownBlockNode a, MarkdownBlockNode b) in differing) {
        final String kind = '${a.runtimeType}';
        expect(blockContentEqualsNoHash(a, b), isFalse, reason: kind);
        expect(
          blockContentEqualsNoHash(a, b, compareHeadingSlugs: false),
          isFalse,
          reason: kind,
        );
        expect(debugBlockStructuralContentEquals(a, b), isFalse, reason: kind);
        expect(blockContentEquals(a, b), isFalse, reason: kind);
      }
      for (final MarkdownBlockNode frozen in <MarkdownBlockNode>[
        _details(),
        _defList(),
        _table(),
      ]) {
        final MarkdownBlockNode unfrozen = frozen
            .shiftSpan(5, 2)
            .shiftSpan(-5, -2);
        expect(blockContentEqualsNoHash(frozen, unfrozen), isTrue);
        expect(debugBlockStructuralContentEquals(frozen, unfrozen), isTrue);
        expect(blockContentEquals(frozen, unfrozen), isTrue);
      }

      String allocate(String id) => 'fresh-$id';
      final MarkdownBlockNode details = pairSingleWindowBlock(
        _details(),
        _details(summaryDirection: HtmlDirection.auto),
        allocate,
      );
      expect(details.blockId, 'dd');
      expect(
        rawDetailsSummaryDirection(details as DetailsBlockNode),
        HtmlDirection.auto,
      );
      final DefinitionListNode nextList = _defList(
        divScopes: _scopes(<(int, int, HtmlDirection)>[
          (0, 2, HtmlDirection.ltr),
        ]),
        groups: freezeFreshList(<DefinitionGroup>[
          _group(termDirection: HtmlDirection.auto),
          _group(suffix: 'b', definitionDirections: null),
        ]),
      );
      final MarkdownBlockNode list = pairSingleWindowBlock(
        _defList(),
        nextList,
        allocate,
      );
      expect(list.blockId, 'dl');
      expect(
        _defListFacts(list as DefinitionListNode),
        _defListFacts(nextList),
      );
      final MarkdownBlockNode table = pairSingleWindowBlock(
        _table(),
        _table(
          rowScopes: _scopes(<(int, int, HtmlDirection)>[
            (2, 1, HtmlDirection.ltr),
          ]),
        ),
        allocate,
      );
      expect(table.blockId, 'tb');
      expect(rawTableIsHtml(table as TableNode), isTrue);
      expect(rawTableRowScopes(table), <int>[2, 1, HtmlDirection.ltr.index]);
    });

    test('the HTML table class survives shiftSpan, rebindBlockIdsWithAllocator '
        'and rebindChangedBlock, and equals only an HTML table with the same '
        'row scopes', () {
      // Mutation: `shiftSpan` returns a plain `TableNode` (the base class's
      // shifted copy), which drops the class and its row scopes.
      final TableNode table = _table();
      final TableNode plain = _table(html: false);
      expect(table, isNot(equals(plain)));
      expect(plain, isNot(equals(table)));
      expect(table.hashCode, isNot(plain.hashCode));
      expect(blockContentEquals(table, plain), isFalse);
      expect(table, equals(_table()));
      expect(table.hashCode, _table().hashCode);

      final TableNode shifted = table.shiftSpan(4, 1);
      expect(rawTableIsHtml(shifted), isTrue);
      expect(rawTableRowScopes(shifted), _twoRowScopes);
      expect(shifted.span.startOffset, _itemSpan.startOffset + 4);
      expect(shifted.rows.first.single.span.startOffset, 16);
      expect(shifted.shiftSpan(-4, -1), equals(table));
      expect(shifted.shiftSpan(-4, -1), isNot(equals(plain)));

      for (final TableNode source in <TableNode>[table, shifted]) {
        final MarkdownBlockNode rebound = rebindBlockIdsWithAllocator(
          source,
          (String id) => 'new-$id',
        );
        expect(rebound.blockId, 'new-tb');
        expect(_tableFacts(rebound as TableNode), _tableFacts(table));
        expect(rebound.span, source.span);
        expect(rebound.rows.first.single.span, source.rows.first.single.span);
        final MarkdownBlockNode changed = rebindChangedBlock(
          _table(id: 'prev', scoped: false),
          source,
          children: (List<MarkdownBlockNode> p, List<MarkdownBlockNode> n) => n,
          allocateId: (String id) => id,
        );
        expect(changed.blockId, 'prev');
        expect(_tableFacts(changed as TableNode), _tableFacts(table));
        expect(changed.span, source.span);
      }
    });

    test('HTML tables with the same row scopes differ by their cells, id '
        'and span as plain tables do', () {
      // Mutations: drop `super == other` from the HTML table's `==` (any
      // two HTML tables with equal scopes compare equal), hash only the
      // row scopes in its `hashCode`, or hash only the scopes in its
      // content hash (dropping the base table hash). Each makes a table
      // whose one body cell differs read as equal or hash alike.
      TableNode htmlTable({
        String id = 'tb',
        String body = 'b',
        SourceSpan span = _itemSpan,
      }) => createHtmlTableNode(
        blockId: id,
        alignments: freezeFreshList(<TableAlignment>[TableAlignment.none]),
        headers: freezeFreshList(<TableCellNode>[_cell('h')]),
        rows: freezeFreshList(<List<TableCellNode>>[
          freezeFreshList(<TableCellNode>[_cell('a')]),
          freezeFreshList(<TableCellNode>[_cell(body)]),
        ]),
        span: span,
        rowScopes: _twoRowScopes,
      );
      final TableNode table = htmlTable();
      expect(table, equals(_table()));
      final TableNode otherCell = htmlTable(body: 'c');
      for (final TableNode other in <TableNode>[
        otherCell,
        htmlTable(id: 'tb2'),
        htmlTable(
          span: const SourceSpan(
            startOffset: 10,
            endOffset: 31,
            startLine: 2,
            endLine: 4,
          ),
        ),
      ]) {
        expect(table, isNot(equals(other)), reason: other.blockId);
        expect(other, isNot(equals(table)), reason: other.blockId);
        expect(table.hashCode, isNot(other.hashCode), reason: other.blockId);
      }
      expect(table.contentHash, isNot(otherCell.contentHash));
      expect(blockContentEqualsNoHash(table, otherCell), isFalse);
      expect(blockContentEquals(table, otherCell), isFalse);
      // The id and span are not content.
      expect(htmlTable(id: 'tb2').contentHash, table.contentHash);
    });

    test('the rebind helpers of details, groups, lists and tables keep every '
        'field', () {
      // Mutations: leave the summary flags out of
      // `rebindFrozenDetailsBlock`, the flags or definition directions out
      // of `rebindFrozenDefinitionGroup`, the flags or div scopes out of
      // `rebindFrozenDefinitionList`, or the class out of
      // `rebindFrozenTable`.
      final List<MarkdownBlockNode> body = freezeFreshList(<MarkdownBlockNode>[
        _para('p2', 'b'),
      ]);
      final DetailsBlockNode details = _details();
      for (final DetailsBlockNode source in <DetailsBlockNode>[
        details,
        details.shiftSpan(4, 1),
      ]) {
        for (final DetailsBlockNode copy in <DetailsBlockNode>[
          rebindFrozenDetailsBlock(source, blockId: 'renamed'),
          rebindFrozenDetailsBlock(source, children: body),
          rebindFrozenDetailsBlock(
            source,
            summaryInlines: freezeFreshList(<MarkdownInlineNode>[
              TextNode('x'),
            ]),
          ),
          rebindFrozenDetailsBlock(source, span: _bodySpan),
        ]) {
          expect(rawDetailsSummaryDirection(copy), HtmlDirection.rtl);
          expect(rawDetailsHasSummaryElement(copy), isTrue);
          expect(copy.summary, 'sum');
          expect(copy.initiallyOpen, isTrue);
        }
        expect(
          rawDetailsHasSummaryElement(
            rebindFrozenDetailsBlock(
              _details(hasSummaryElement: false),
              children: body,
            ),
          ),
          isFalse,
        );
      }

      final DefinitionGroup group = _group();
      for (final DefinitionGroup source in <DefinitionGroup>[
        group,
        group.shiftSpan(4, 1),
      ]) {
        for (final DefinitionGroup copy in <DefinitionGroup>[
          rebindFrozenDefinitionGroup(source),
          rebindFrozenDefinitionGroup(source, span: _itemSpan),
          rebindFrozenDefinitionGroup(
            source,
            term: freezeFreshList(<MarkdownInlineNode>[TextNode('t')]),
          ),
          rebindFrozenDefinitionGroup(
            source,
            definitions: freezeFreshList(<List<MarkdownBlockNode>>[body, body]),
          ),
        ]) {
          expect(_groupFacts(copy), _groupFacts(group));
        }
      }

      final DefinitionListNode list = _defList();
      for (final DefinitionListNode source in <DefinitionListNode>[
        list,
        list.shiftSpan(4, 1),
      ]) {
        for (final DefinitionListNode copy in <DefinitionListNode>[
          rebindFrozenDefinitionList(source, blockId: 'renamed'),
          rebindFrozenDefinitionList(source, span: _bodySpan),
          rebindFrozenDefinitionList(source, groups: rawDefinitionGroups(list)),
        ]) {
          expect(_defListFacts(copy), _defListFacts(list));
        }
      }

      final TableNode table = _table();
      for (final TableNode source in <TableNode>[
        table,
        table.shiftSpan(4, 1),
      ]) {
        for (final TableNode copy in <TableNode>[
          rebindFrozenTable(source, blockId: 'renamed'),
          rebindFrozenTable(source, span: _bodySpan),
          rebindFrozenTable(source, rows: rawTableRows(table)),
          rebindFrozenTable(source, headers: rawTableHeaders(table)),
        ]) {
          expect(_tableFacts(copy), _tableFacts(table));
        }
        expect(
          _tableFacts(rebindFrozenTable(_table(html: false), blockId: 'p')),
          <Object?>[false, null, 0],
        );
      }
    });
  });

  group('rebuilds', () {
    // Hand-built frozen nodes carrying a direction (and a presentation
    // scope) go through every package-internal rebuild function. The
    // converter's own rebuilds need parsed directions and are pinned where
    // the converter writes them.

    /// A presentation scope (rtl) over a list whose item (auto) holds a
    /// figure whose caption is ltr.
    /// With [heading], the figure holds a heading with no slug in place of
    /// the paragraph, so a slug walk rebuilds every level above it.
    AlignedBlockNode tree({
      String suffix = '',
      String text = 'a',
      bool heading = false,
    }) {
      final MarkdownBlockNode body = heading
          ? createFrozenHeadingNode(
              blockId: 'h$suffix',
              level: 2,
              text: text,
              children: freezeFreshList(<MarkdownInlineNode>[TextNode(text)]),
              isSetext: false,
              span: _bodySpan,
            )
          : _para('p$suffix', text);
      final FigureBlockNode figure = _figure(
        id: 'fg$suffix',
        captionDirection: HtmlDirection.ltr,
        children: freezeFreshList(<MarkdownBlockNode>[body]),
      );
      final ListItemNode item = _item(
        id: 'li$suffix',
        direction: HtmlDirection.auto,
        children: freezeFreshList(<MarkdownBlockNode>[figure]),
      );
      final ListNode list = createFrozenListNode(
        blockId: 'ls$suffix',
        ordered: false,
        start: 1,
        tight: true,
        delimiter: '-',
        items: freezeFreshList(<ListItemNode>[item]),
        span: _itemSpan,
      );
      return _aligned(
        id: 'ab$suffix',
        children: freezeFreshList(<MarkdownBlockNode>[list]),
      );
    }

    void expectTreeFacts(MarkdownBlockNode node, String reason) {
      final AlignedBlockNode aligned = node as AlignedBlockNode;
      expect(rawAlignedDirection(aligned), HtmlDirection.rtl, reason: reason);
      expect(
        rawAlignedScope(aligned),
        AlignedBlockScope.presentation,
        reason: reason,
      );
      expect(rawAlignedIsCenterTag(aligned), isTrue, reason: reason);
      expect(rawAlignedHasExplicitAlign(aligned), isTrue, reason: reason);
      final ListNode list = aligned.children.single as ListNode;
      final ListItemNode item = list.items.single;
      expect(rawListItemDirection(item), HtmlDirection.auto, reason: reason);
      expect(item.taskState, isTrue, reason: reason);
      final FigureBlockNode figure = item.children.single as FigureBlockNode;
      expect(
        rawFigureCaptionDirection(figure),
        HtmlDirection.ltr,
        reason: reason,
      );
    }

    test('shiftSpan keeps every fact, read through the shifted view', () {
      // Mutation: drop the packed field in a `shiftSpan` (`flags: 0` or
      // `state: _state & 7`).
      final AlignedBlockNode shifted = tree().shiftSpan(9, 3);
      expect(shifted.span.startOffset, _itemSpan.startOffset + 9);
      expectTreeFacts(shifted, 'shifted');
      expectTreeFacts(shifted.shiftSpan(2, 1), 'shifted twice');
      final ListItemNode item = _item();
      final ListItemNode shiftedItem = item.shiftSpan(1, 0);
      expect(rawListItemDirection(shiftedItem), HtmlDirection.rtl);
      expect(shiftedItem.children.single.span.startOffset, 13);
      final FigureBlockNode shiftedFigure = _figure().shiftSpan(1, 0);
      expect(rawFigureCaptionDirection(shiftedFigure), HtmlDirection.rtl);
    });

    test('rebindBlockIdsWithAllocator keeps every fact', () {
      // Mutations: drop the bits in a `rebindFrozen…` helper; give
      // `createFrozenListItemNode`'s direction a `none` default and build
      // the list item arm of `rebindBlockIdsWithAllocator` through it.
      final MarkdownBlockNode rebound = rebindBlockIdsWithAllocator(
        tree(),
        (String id) => 'new-$id',
      );
      expect(rebound.blockId, 'new-ab');
      final ListItemNode item =
          ((rebound as AlignedBlockNode).children.single as ListNode)
              .items
              .single;
      expect(item.blockId, 'new-li');
      expectTreeFacts(rebound, 'rebindBlockIdsWithAllocator');
      expectTreeFacts(
        rebindBlockIdsWithAllocator(tree().shiftSpan(4, 1), (String id) => id),
        'rebindBlockIdsWithAllocator, shifted',
      );
    });

    test('rebindChangedBlock keeps the next node facts', () {
      // Mutation: drop the bits in a `rebindFrozen…` helper.
      final AlignedBlockNode prev = _aligned(
        direction: HtmlDirection.none,
        scope: AlignedBlockScope.div,
      );
      final MarkdownBlockNode rebound = rebindChangedBlock(
        prev,
        tree(suffix: '-next', text: 'b'),
        children: (List<MarkdownBlockNode> p, List<MarkdownBlockNode> n) => n,
        allocateId: (String id) => id,
      );
      expect(rebound.blockId, prev.blockId);
      expectTreeFacts(rebound, 'rebindChangedBlock');
      for (final (MarkdownBlockNode p, MarkdownBlockNode n)
          in <(MarkdownBlockNode, MarkdownBlockNode)>[
            (_item(direction: HtmlDirection.none), _item(id: 'li2')),
            (_figure(captionDirection: HtmlDirection.none), _figure(id: 'fg2')),
          ]) {
        final MarkdownBlockNode r = rebindChangedBlock(
          p,
          n,
          children: (List<MarkdownBlockNode> a, List<MarkdownBlockNode> b) => b,
          allocateId: (String id) => id,
        );
        expect(r.blockId, p.blockId);
        expect(switch (r) {
          ListItemNode() => rawListItemDirection(r),
          FigureBlockNode() => rawFigureCaptionDirection(r),
          _ => null,
        }, HtmlDirection.rtl);
      }
    });

    test('rebindMatchedBlock keeps every fact when each level rebuilds', () {
      // Mutations: build the list item arm of `rebindMatchedBlock` with
      // `createFrozenListItemNode(direction: none)`, or its aligned block
      // arm with `createFrozenAlignedBlockNode(scope: div, direction:
      // none)`, or its figure arm without the caption direction. The next
      // tree's spans differ at every level, so no arm returns the previous
      // node.
      final AlignedBlockNode prev = tree();
      for (final AlignedBlockNode next in <AlignedBlockNode>[
        tree(suffix: '-y').shiftSpan(5, 1),
        tree().shiftSpan(5, 1),
      ]) {
        final MarkdownBlockNode rebound = rebindMatchedBlock(prev, next);
        expect(identical(rebound, prev), isFalse);
        expect(rebound.blockId, 'ab');
        expect(rebound.span, next.span);
        final ListItemNode item =
            ((rebound as AlignedBlockNode).children.single as ListNode)
                .items
                .single;
        expect(item.blockId, 'li');
        expect(identical(item, prev.children.single), isFalse);
        expectTreeFacts(rebound, 'rebindMatchedBlock');
      }
    });

    test('rebindMatchedBlock takes the next facts of a list item, scope or '
        'figure whose children and span are unchanged', () {
      // Mutation: leave the packed facts out of the list item or figure arm's
      // early return, which then hands back the previous node and its
      // direction.
      final List<MarkdownBlockNode> body = freezeFreshList(<MarkdownBlockNode>[
        _para('p', 'a'),
      ]);
      final MarkdownBlockNode item = rebindMatchedBlock(
        _item(children: body),
        _item(children: body, direction: HtmlDirection.none),
      );
      expect(rawListItemDirection(item as ListItemNode), HtmlDirection.none);
      final MarkdownBlockNode aligned = rebindMatchedBlock(
        _aligned(children: body),
        _aligned(children: body, scope: AlignedBlockScope.div),
      );
      expect(
        rawAlignedScope(aligned as AlignedBlockNode),
        AlignedBlockScope.div,
      );
      final MarkdownBlockNode figure = rebindMatchedBlock(
        _figure(children: body),
        _figure(children: body, captionDirection: HtmlDirection.none),
      );
      expect(
        rawFigureCaptionDirection(figure as FigureBlockNode),
        HtmlDirection.none,
      );
    });

    test('the heading-slug walk keeps every fact, at the top level and '
        'inside a resolved HTML block', () {
      // Mutation: build either list item, aligned block or figure rebuild
      // of `recomputeSlugsAndOutline` (the top-level walk or the walk over
      // a resolved HTML block's children) without its direction. The
      // heading has no slug, so the walk rebuilds every level above it.
      final AlignedBlockNode top = tree(heading: true, text: 'Title');
      final HtmlBlockNode html = createFrozenHtmlBlockNode(
        blockId: 'html',
        literal: '<div></div>',
        span: _itemSpan,
        literalMap: null,
        options: const MarkdownOptions(resolveHtml: true),
        preResolved: ResolvedHtmlFragment(
          blocks: freezeFreshList(<MarkdownBlockNode>[
            tree(suffix: '-h', heading: true, text: 'Inner'),
          ]),
          hasHeadings: true,
          headingBindings: const <({HtmlElement element, List<int> path})>[],
          restOmitted: false,
        ),
      );
      final ({
        List<MarkdownBlockNode> blocks,
        List<MarkdownOutlineItem> outline,
      })
      result = recomputeSlugsAndOutline(<MarkdownBlockNode>[
        top,
        html,
      ], const MarkdownOptions());
      expect(result.outline.map((MarkdownOutlineItem o) => o.slug), <String>[
        'title',
        'inner',
      ]);
      final MarkdownBlockNode walkedTop = result.blocks.first;
      expect(identical(walkedTop, top), isFalse);
      expectTreeFacts(walkedTop, 'top-level walk');
      final MarkdownBlockNode walkedInner = rawPreResolvedHtmlFragment(
        result.blocks.last as HtmlBlockNode,
      )!.blocks.single;
      expectTreeFacts(walkedInner, 'resolved HTML walk');
      final HeadingNode heading =
          (((walkedInner as AlignedBlockNode).children.single as ListNode)
                          .items
                          .single
                          .children
                          .single
                      as FigureBlockNode)
                  .children
                  .single
              as HeadingNode;
      expect(heading.slug, 'inner');
    });

    test('reconcileBlockIds keeps every fact beside an unchanged '
        'neighbour', () {
      // Mutation: drop the bits in a `rebindFrozen…` helper.
      final ParagraphNode neighbour = _para('n', 'same');
      final MarkdownDocument previous = MarkdownDocument(
        source: '',
        blocks: <MarkdownBlockNode>[neighbour, tree()],
      );
      for (final AlignedBlockNode changed in <AlignedBlockNode>[
        tree(suffix: '-x', text: 'b'),
        tree(suffix: '-y'),
      ]) {
        final MarkdownDocument next = MarkdownDocument(
          source: '',
          blocks: <MarkdownBlockNode>[_para('n2', 'same'), changed],
        );
        final MarkdownDocument reconciled = reconcileBlockIds(previous, next);
        expect(reconciled.blocks.first.blockId, 'n');
        expect(reconciled.blocks.last.blockId, 'ab');
        expectTreeFacts(reconciled.blocks.last, 'reconcileBlockIds');
      }
    });

    /// An HTML definition list ([_twoDivScopes]) whose first group (term
    /// rtl, definitions ltr and none) holds a disclosure block (summary ltr)
    /// over a paragraph or heading and an HTML table ([_twoRowScopes]); its
    /// second group's term is auto and its definitions none and rtl.
    /// With [heading], the paragraph is a heading with [slug], so a slug walk
    /// that gives it another one rebuilds the group, the disclosure block and
    /// the list.
    DefinitionListNode dlTree({
      String suffix = '',
      String text = 'a',
      bool heading = false,
      String? slug,
    }) {
      final MarkdownBlockNode body = heading
          ? createFrozenHeadingNode(
              blockId: 'h$suffix',
              level: 2,
              text: text,
              children: freezeFreshList(<MarkdownInlineNode>[TextNode(text)]),
              isSetext: false,
              slug: slug,
              span: _bodySpan,
            )
          : _para('p$suffix', text);
      final DetailsBlockNode details = _details(
        id: 'dt$suffix',
        summaryDirection: HtmlDirection.ltr,
        children: freezeFreshList(<MarkdownBlockNode>[
          body,
          _table(id: 'tb$suffix'),
        ]),
      );
      return _defList(
        id: 'dl$suffix',
        groups: freezeFreshList(<DefinitionGroup>[
          _group(
            suffix: suffix,
            first: freezeFreshList(<MarkdownBlockNode>[details]),
          ),
          _group(
            suffix: '$suffix-b',
            termDirection: HtmlDirection.auto,
            definitionDirections: <HtmlDirection>[
              HtmlDirection.none,
              HtmlDirection.rtl,
            ],
          ),
        ]),
      );
    }

    void expectDlTreeFacts(MarkdownBlockNode node, String reason) {
      final DefinitionListNode list = node as DefinitionListNode;
      expect(rawDefinitionListFromHtml(list), isTrue, reason: reason);
      expect(rawDefinitionListDivScopes(list), _twoDivScopes, reason: reason);
      final List<DefinitionGroup> groups = list.groups;
      expect(_groupFacts(groups[0]), <Object?>[
        HtmlDirection.rtl,
        <int>[HtmlDirection.ltr.index, 0],
      ], reason: reason);
      expect(_groupFacts(groups[1]), <Object?>[
        HtmlDirection.auto,
        <int>[0, HtmlDirection.rtl.index],
      ], reason: reason);
      final DetailsBlockNode details =
          groups[0].definitions.first.single as DetailsBlockNode;
      expect(
        rawDetailsSummaryDirection(details),
        HtmlDirection.ltr,
        reason: reason,
      );
      expect(rawDetailsHasSummaryElement(details), isTrue, reason: reason);
      expect(_tableFacts(details.children.last as TableNode), <Object?>[
        true,
        _twoRowScopes.toList(),
        0,
      ], reason: reason);
    }

    test('shiftSpan keeps every fact of details, groups, lists and tables', () {
      // Mutation: drop the packed field in a `shiftSpan` (`flags: 0`,
      // `summaryFlags: 1`, `divScopes: null` or `definitionDirections:
      // null`).
      final DefinitionListNode shifted = dlTree().shiftSpan(9, 3);
      expect(shifted.span.startOffset, _itemSpan.startOffset + 9);
      expectDlTreeFacts(shifted, 'shifted');
      expectDlTreeFacts(shifted.shiftSpan(2, 1), 'shifted twice');
    });

    test('rebindBlockIdsWithAllocator keeps every fact of details, groups, '
        'lists and tables', () {
      // Mutation: construct `DefinitionGroup._frozen` in
      // `rebindBlockIdsWithAllocator` with a default `_flags` (made by
      // giving the parameter a default of `0`), or drop a field in a
      // `rebindFrozen…` helper.
      final MarkdownBlockNode rebound = rebindBlockIdsWithAllocator(
        dlTree(),
        (String id) => 'new-$id',
      );
      expect(rebound.blockId, 'new-dl');
      final DetailsBlockNode details =
          (rebound as DefinitionListNode).groups.first.definitions.first.single
              as DetailsBlockNode;
      expect(details.blockId, 'new-dt');
      expect(details.children.last.blockId, 'new-tb');
      expectDlTreeFacts(rebound, 'rebindBlockIdsWithAllocator');
      expectDlTreeFacts(
        rebindBlockIdsWithAllocator(
          dlTree().shiftSpan(4, 1),
          (String id) => 'shifted-$id',
        ),
        'rebindBlockIdsWithAllocator, shifted',
      );
    });

    test('rebindChangedBlock keeps the next node facts of details, groups, '
        'lists and tables', () {
      // Mutation: drop a field in a `rebindFrozen…` helper.
      final DefinitionListNode prev = _defList(fromHtml: false, scoped: false);
      final MarkdownBlockNode rebound = rebindChangedBlock(
        prev,
        dlTree(suffix: '-next', text: 'b'),
        children: (List<MarkdownBlockNode> p, List<MarkdownBlockNode> n) => n,
        allocateId: (String id) => id,
      );
      expect(rebound.blockId, prev.blockId);
      expectDlTreeFacts(rebound, 'rebindChangedBlock');
      final MarkdownBlockNode details = rebindChangedBlock(
        _details(summaryDirection: HtmlDirection.none),
        _details(id: 'dd2', summaryDirection: HtmlDirection.auto),
        children: (List<MarkdownBlockNode> p, List<MarkdownBlockNode> n) => n,
        allocateId: (String id) => id,
      );
      expect(details.blockId, 'dd');
      expect(
        rawDetailsSummaryDirection(details as DetailsBlockNode),
        HtmlDirection.auto,
      );
    });

    test('rebindMatchedBlock keeps every fact of details, groups, lists and '
        'tables when each level rebuilds', () {
      // Mutations: build the details arm of `rebindMatchedBlock` without
      // its summary direction, a rebuilt group without its flags or
      // definition directions, the list without its flags or div scopes,
      // or the table arm through `TableNode._frozen`. The next tree's spans
      // differ at every level, so no arm returns the previous node.
      final DefinitionListNode prev = dlTree();
      for (final DefinitionListNode next in <DefinitionListNode>[
        dlTree(suffix: '-y').shiftSpan(5, 1),
        dlTree().shiftSpan(5, 1),
      ]) {
        final MarkdownBlockNode rebound = rebindMatchedBlock(prev, next);
        expect(identical(rebound, prev), isFalse);
        expect(rebound.blockId, 'dl');
        expect(rebound.span, next.span);
        expectDlTreeFacts(rebound, 'rebindMatchedBlock');
      }
    });

    test('rebindMatchedBlock takes the next facts of details, groups, lists '
        'and tables whose children and span are unchanged', () {
      // Mutations, one per case below, each case varying one fact: leave
      // the summary flags out of the details arm's early return, the list's
      // flags or its div scopes out of the list's early return, the group's
      // flags or its definition directions out of the group rebuild check,
      // or the row scopes out of the table arm's early return. The arm then
      // hands back the previous node and its directions.
      final List<MarkdownBlockNode> body = freezeFreshList(<MarkdownBlockNode>[
        _para('p', 'a'),
      ]);
      final MarkdownBlockNode details = rebindMatchedBlock(
        _details(children: body),
        _details(children: body, summaryDirection: HtmlDirection.none),
      );
      expect(
        rawDetailsSummaryDirection(details as DetailsBlockNode),
        HtmlDirection.none,
      );
      final List<DefinitionGroup> groups = rawDefinitionGroups(_defList());
      for (final DefinitionListNode nextList in <DefinitionListNode>[
        _defList(fromHtml: false, groups: groups),
        _defList(scoped: false, groups: groups),
      ]) {
        expect(
          _defListFacts(
            rebindMatchedBlock(_defList(groups: groups), nextList)
                as DefinitionListNode,
          ),
          _defListFacts(nextList),
        );
      }
      final List<MarkdownBlockNode> first = freezeFreshList(<MarkdownBlockNode>[
        _para('d1', 'one'),
      ]);
      DefinitionListNode singleGroupList(DefinitionGroup group) => _defList(
        scoped: false,
        groups: freezeFreshList(<DefinitionGroup>[group]),
      );
      for (final DefinitionListNode nextGroups in <DefinitionListNode>[
        singleGroupList(
          _group(first: first, termDirection: HtmlDirection.none),
        ),
        singleGroupList(_group(first: first, definitionDirections: null)),
      ]) {
        expect(
          _defListFacts(
            rebindMatchedBlock(
                  singleGroupList(_group(first: first)),
                  nextGroups,
                )
                as DefinitionListNode,
          ),
          _defListFacts(nextGroups),
        );
      }
      final MarkdownBlockNode table = rebindMatchedBlock(
        _table(),
        _table(scoped: false),
      );
      expect(_tableFacts(table as TableNode), <Object?>[true, null, 0]);
    });

    test('the heading-slug walk keeps every fact of details, groups, lists '
        'and tables, at the top level and inside a resolved HTML block', () {
      // Mutation: build the details, group or list rebuild of
      // `recomputeSlugsAndOutline` (the top-level walk or the walk over a
      // resolved HTML block's children) without its packed field. The
      // heading has no slug, so the walk rebuilds every level above it.
      final DefinitionListNode top = dlTree(heading: true, text: 'Title');
      final HtmlBlockNode html = createFrozenHtmlBlockNode(
        blockId: 'html',
        literal: '<dl></dl>',
        span: _itemSpan,
        literalMap: null,
        options: const MarkdownOptions(resolveHtml: true),
        preResolved: ResolvedHtmlFragment(
          blocks: freezeFreshList(<MarkdownBlockNode>[
            dlTree(suffix: '-h', heading: true, text: 'Inner'),
          ]),
          hasHeadings: true,
          headingBindings: const <({HtmlElement element, List<int> path})>[],
          restOmitted: false,
        ),
      );
      final ({
        List<MarkdownBlockNode> blocks,
        List<MarkdownOutlineItem> outline,
      })
      result = recomputeSlugsAndOutline(<MarkdownBlockNode>[
        top,
        html,
      ], const MarkdownOptions());
      expect(result.outline.map((MarkdownOutlineItem o) => o.slug), <String>[
        'title',
        'inner',
      ]);
      final MarkdownBlockNode walkedTop = result.blocks.first;
      expect(identical(walkedTop, top), isFalse);
      expectDlTreeFacts(walkedTop, 'top-level walk');
      final MarkdownBlockNode walkedInner = rawPreResolvedHtmlFragment(
        result.blocks.last as HtmlBlockNode,
      )!.blocks.single;
      expectDlTreeFacts(walkedInner, 'resolved HTML walk');
      final HeadingNode heading =
          ((walkedInner as DefinitionListNode)
                          .groups
                          .first
                          .definitions
                          .first
                          .single
                      as DetailsBlockNode)
                  .children
                  .first
              as HeadingNode;
      expect(heading.slug, 'inner');
    });

    test('the carried HTML heading walk keeps every fact of details, groups, '
        'lists and tables', () {
      // Mutation: build the details, group or list rebuild of
      // `rebindCarriedHtmlFragmentHeadings` without its packed field (a
      // factory call passing none, false or null). The carried heading is
      // rebuilt, so the walk rebuilds every level above it.
      final ResolvedHtmlFragment fragment = ResolvedHtmlFragment(
        blocks: freezeFreshList(<MarkdownBlockNode>[
          dlTree(heading: true, text: 'Carried', slug: 'earlier'),
        ]),
        hasHeadings: true,
        headingBindings: const <({HtmlElement element, List<int> path})>[],
        restOmitted: false,
      );
      for (final MarkdownOptions options in const <MarkdownOptions>[
        MarkdownOptions(),
        MarkdownOptions(headingSlugs: false),
      ]) {
        final HeadingSlugBatch batch = HeadingSlugBatch();
        int created = 0;
        final ({ResolvedHtmlFragment fragment, bool allHeadingsSlugSafe})
        result = rebindCarriedHtmlFragmentHeadings(
          fragment,
          options: options,
          headingsStable: true,
          obtainSlugBatch: () => batch,
          onHeadingCreated: () => created++,
        );
        final String reason = 'headingSlugs: ${options.headingSlugs}';
        expect(created, 1, reason: reason);
        final MarkdownBlockNode walked = result.fragment.blocks.single;
        expect(identical(walked, fragment.blocks.single), isFalse);
        expectDlTreeFacts(walked, reason);
      }
    });

    test('reconcileBlockIds keeps every fact of details, groups, lists and '
        'tables beside an unchanged neighbour', () {
      // Mutation: drop a field in a `rebindFrozen…` helper.
      final ParagraphNode neighbour = _para('n', 'same');
      final MarkdownDocument previous = MarkdownDocument(
        source: '',
        blocks: <MarkdownBlockNode>[neighbour, dlTree()],
      );
      for (final DefinitionListNode changed in <DefinitionListNode>[
        dlTree(suffix: '-x', text: 'b'),
        dlTree(suffix: '-y'),
      ]) {
        final MarkdownDocument next = MarkdownDocument(
          source: '',
          blocks: <MarkdownBlockNode>[_para('n2', 'same'), changed],
        );
        final MarkdownDocument reconciled = reconcileBlockIds(previous, next);
        expect(reconciled.blocks.first.blockId, 'n');
        expect(reconciled.blocks.last.blockId, 'dl');
        expectDlTreeFacts(reconciled.blocks.last, 'reconcileBlockIds');
      }
    });
  });

  group('converter block homes', () {
    test('a div with no dir is a div scope with no direction', () {
      // Guard. Mutation: the reader gives auto to an element with no `dir`.
      for (final String source in <String>[
        '<div>مرحبا.</div>',
        '<div title="t">مرحبا.</div>',
      ]) {
        final AlignedBlockNode div = _onlyBlock(source);
        expect(rawAlignedScope(div), AlignedBlockScope.div, reason: source);
        expect(rawAlignedDirection(div), HtmlDirection.none, reason: source);
        expect(
          isAnonymousParagraph(div.children.single as ParagraphNode),
          isTrue,
          reason: source,
        );
      }
    });

    test('a div records its dir in any ASCII case', () {
      // Mutation: the div site passes `HtmlDirection.none`.
      for (final String source in <String>[
        '<div dir="rtl">x</div>',
        '<div dir="RTL">x</div>',
      ]) {
        final AlignedBlockNode div = _onlyBlock(source);
        expect(rawAlignedScope(div), AlignedBlockScope.div, reason: source);
        expect(rawAlignedDirection(div), HtmlDirection.rtl, reason: source);
      }
    });

    test('a div records its dir with alignedBlocks off', () {
      // Mutation: gate the direction write on `options.alignedBlocks`.
      final AlignedBlockNode div = _onlyBlock(
        '<div dir="rtl">x</div>',
        const MarkdownOptions.github().copyWith(alignedBlocks: false),
      );
      expect(rawAlignedDirection(div), HtmlDirection.rtl);
    });

    test('each div that groups terms in a dl records a scope', () {
      // Mutations: skip the triple at the `dl` walk; write none for a `div`
      // with no `dir`; count only the groups flushed inside the `div` (red:
      // the two-group `div` records one).
      final DefinitionListNode dl = _onlyBlock(
        '<dl><div dir="rtl"><dt>a</dt><dd>b</dd></div>'
        '<div><dt>c</dt><dd>d</dd></div></dl>',
      );
      expect(dl.groups, hasLength(2));
      expect(rawDefinitionListDivScopes(dl), _twoDivScopes);
      final DefinitionListNode two = _onlyBlock(
        '<dl><div dir="rtl"><dt>a</dt><dd>b</dd><dt>c</dt><dd>d</dd></div>'
        '<dt>e</dt><dd>f</dd></dl>',
      );
      expect(two.groups, hasLength(3));
      expect(
        rawDefinitionListDivScopes(two),
        _scopes(<(int, int, HtmlDirection)>[(0, 2, HtmlDirection.rtl)]),
      );
      final DefinitionListNode none = _onlyBlock(
        '<dl><dt>a</dt><dd>b</dd></dl>',
      );
      expect(rawDefinitionListDivScopes(none), isNull);
    });

    test('a group opened by bare content or a lone dd counts toward the '
        'div scopes after it', () {
      // Mutation: bare content opening a group does not count it (red: the
      // rtl `div` records group 1, the bare text's group).
      final DefinitionListNode bare = _onlyBlock(
        '<dl><div><dt>a</dt><dd>b</dd></div>text'
        '<div dir="rtl"><dt>c</dt><dd>d</dd></div></dl>',
      );
      expect(bare.groups, hasLength(3));
      expect(
        rawDefinitionListDivScopes(bare),
        _scopes(<(int, int, HtmlDirection)>[
          (0, 1, HtmlDirection.auto),
          (2, 1, HtmlDirection.rtl),
        ]),
      );
      // Mutation: a `dd` with no open term opening a group does not count
      // it (red: the rtl `div` records group 0, the lone `dd`'s group).
      final DefinitionListNode lone = _onlyBlock(
        '<dl><dd>z</dd><div dir="rtl"><dt>c</dt><dd>d</dd></div></dl>',
      );
      expect(lone.groups, hasLength(2));
      expect(
        rawDefinitionListDivScopes(lone),
        _scopes(<(int, int, HtmlDirection)>[(1, 1, HtmlDirection.rtl)]),
      );
    });

    test('a div scope past the groups a budget keeps is dropped', () {
      // Mutation: keep a scope whose first group is past the kept ones (red:
      // the list records `(1, 0, rtl)` for the group the stop dropped).
      final DefinitionListNode dl = _onlyBlock(
        '<dl><div><dt>a</dt><dd><p>b</p></dd></div>'
        '<div dir="rtl"><dd><p>d</p></dd></div></dl>',
        const MarkdownOptions.github().copyWith(
          budgets: const MarkdownBudgets(maxHtmlBlocks: 2),
        ),
      );
      expect(dl.groups, hasLength(1));
      expect(
        rawDefinitionListDivScopes(dl),
        _scopes(<(int, int, HtmlDirection)>[(0, 1, HtmlDirection.auto)]),
      );
    });

    test('a div opened in a list item ends with the item', () {
      // Mutation: write the div's direction on the enclosing list item as
      // well.
      const String source = '- <div dir="rtl">مرحبا\n- English\n';
      final MarkdownDocument github = _engine.parse(
        source,
        options: const MarkdownOptions.github(),
      );
      final MarkdownDocument comment = _engine.parse(
        source,
        options: const MarkdownOptions.githubComment(),
      );
      expect(github.blocks, comment.blocks);
      final ListNode list = github.blocks.single as ListNode;
      // The div maps to an aligned block at its home, the item's child list.
      expect(_homes(<MarkdownBlockNode>[list]), <String>[
        'list',
        'item none',
        'aligned div rtl none center false',
        'ParagraphNode مرحبا',
        'item none',
        'ParagraphNode English',
      ]);
    });

    test('a p with dir is a presentation scope over its paragraph', () {
      // Mutation: `p` ignores `dir`.
      final MarkdownBlockNode child = _presented(
        _onlyBlock('<p dir="rtl">Hello.</p>'),
        HtmlDirection.rtl,
      );
      expect(child, isA<ParagraphNode>());
      expect(child.toPlainText(), 'Hello.');
    });

    test('a p with dir and align takes one wrapper', () {
      // Mutation: build a second wrapper for the `dir`.
      final AlignedBlockNode wrapper = _onlyBlock(
        '<p dir="rtl" align="center">x</p>',
      );
      expect(rawAlignedScope(wrapper), AlignedBlockScope.presentation);
      expect(wrapper.alignment, TableAlignment.center);
      expect(rawAlignedHasExplicitAlign(wrapper), isTrue);
      expect(rawAlignedDirection(wrapper), HtmlDirection.rtl);
      expect(wrapper.children.single, isA<ParagraphNode>());
    });

    test('every block element with dir is a presentation scope over its '
        'node', () {
      // Mutation: leave one element kind out of the wrapper rule (each kind
      // reddens its own row).
      final List<(String, MarkdownOptions, Matcher)> rows =
          <(String, MarkdownOptions, Matcher)>[
            (
              '<ul dir="rtl"><li>a</li></ul>',
              const MarkdownOptions.github(),
              isA<ListNode>(),
            ),
            (
              '<ol dir="rtl"><li>a</li></ol>',
              const MarkdownOptions.github(),
              isA<ListNode>(),
            ),
            (
              '<table dir="rtl"><tr><td>x</td></tr></table>',
              const MarkdownOptions.github(),
              isA<TableNode>(),
            ),
            (
              '<pre dir="rtl">x</pre>',
              const MarkdownOptions.github(),
              isA<CodeBlockNode>(),
            ),
            (
              '<blockquote dir="rtl">q</blockquote>',
              const MarkdownOptions.github(),
              isA<BlockQuoteNode>(),
            ),
            (
              '<details dir="rtl"><summary>s</summary>b</details>',
              const MarkdownOptions.github(),
              isA<DetailsBlockNode>(),
            ),
            (
              '<dl dir="rtl"><dt>t</dt><dd>d</dd></dl>',
              const MarkdownOptions.github(),
              isA<DefinitionListNode>(),
            ),
            (
              '<hr dir="rtl">',
              const MarkdownOptions.github(),
              isA<ThematicBreakNode>(),
            ),
            (
              '<h2 dir="rtl">t</h2>',
              const MarkdownOptions.github(),
              isA<HeadingNode>(),
            ),
            (
              '<figure dir="rtl"><img src="a.png"></figure>',
              _engineSet,
              isA<FigureBlockNode>(),
            ),
          ];
      for (final (String source, MarkdownOptions options, Matcher kind)
          in rows) {
        // The figure extension folds a `<figure>` that starts a block, so
        // the figure row sits inside a `div`, where the HTML converter
        // reads it.
        final MarkdownBlockNode wrapper = source.startsWith('<figure')
            ? _onlyBlock<AlignedBlockNode>(
                '<div>$source</div>',
                options,
              ).children.single
            : _onlyBlock(source, options);
        final MarkdownBlockNode child = _presented(
          wrapper,
          HtmlDirection.rtl,
          reason: source,
        );
        expect(child, kind, reason: source);
      }
    });

    test('a figure that starts a block records its dir and its caption dir '
        'as the converter records them inside a div', () {
      // Mutations: the figure extension records no figure direction (red:
      // no wrapper); it records no caption direction (red: the caption is
      // none); it reads either direction with `resolveHtml` off.
      const String figure =
          '<figure dir="rtl">\n<img src="a.png">\n'
          '<figcaption dir="ltr">c</figcaption>\n</figure>';
      final MarkdownDocument folded = _engine.parse(
        figure,
        options: _engineSet,
      );
      // The figure's HTML block is balanced, so it keeps its own node, and
      // its resolution holds the wrapper the converter writes.
      final AlignedBlockNode fromExtension =
          (folded.blocks.single as HtmlBlockNode).resolvedBlocks.single
              as AlignedBlockNode;
      final AlignedBlockNode fromConverter =
          _onlyBlock<AlignedBlockNode>(
                '<div>$figure</div>',
                _engineSet,
              ).children.single
              as AlignedBlockNode;
      for (final AlignedBlockNode wrapper in <AlignedBlockNode>[
        fromExtension,
        fromConverter,
      ]) {
        expect(rawAlignedScope(wrapper), AlignedBlockScope.presentation);
        expect(rawAlignedDirection(wrapper), HtmlDirection.rtl);
        expect(wrapper.alignment, TableAlignment.none);
        expect(rawAlignedHasExplicitAlign(wrapper), isFalse);
        expect(rawAlignedIsCenterTag(wrapper), isFalse);
        final FigureBlockNode node = wrapper.children.single as FigureBlockNode;
        expect(wrapper.span, node.span);
        expect(node.caption, 'c');
        expect(rawFigureCaptionDirection(node), HtmlDirection.ltr);
      }
      expect(fromExtension.span.startOffset, 0);
      expect(fromExtension.span.endOffset, figure.length);
      // The export writes the block's tree: the image is the figure's
      // inline content.
      expect(
        folded.toHtml(),
        '<figure dir="rtl">\n<img src="a.png">\n'
        '<figcaption dir="ltr">c</figcaption>\n</figure>\n',
      );
      final String converted = HtmlRenderer(
        options: _engineSet,
      ).render(<MarkdownBlockNode>[fromConverter]);
      expect(converted, startsWith('<figure dir="rtl">\n'));
      expect(converted, contains('<figcaption dir="ltr">c</figcaption>'));
      for (final MarkdownOptions off in <MarkdownOptions>[
        const MarkdownOptions(),
        _engineSet.copyWith(resolveHtml: false),
      ]) {
        final FigureBlockNode plain =
            _engine.parse(figure, options: off).blocks.single
                as FigureBlockNode;
        expect(rawFigureCaptionDirection(plain), HtmlDirection.none);
      }
      // A caption that is an HTML block of its own, between blank lines,
      // records its dir the same way. Mutation: that caption takes no
      // direction (red: the caption is none).
      const String apart =
          '<figure dir="rtl">\n<img src="a.png">\n\n'
          '<figcaption dir="ltr">c</figcaption>\n\n</figure>';
      final MarkdownDocument split = _engine.parse(apart, options: _engineSet);
      final AlignedBlockNode splitWrapper =
          split.blocks.single as AlignedBlockNode;
      expect(rawAlignedDirection(splitWrapper), HtmlDirection.rtl);
      final FigureBlockNode splitFigure =
          splitWrapper.children.single as FigureBlockNode;
      expect(splitFigure.caption, 'c');
      expect(rawFigureCaptionDirection(splitFigure), HtmlDirection.ltr);
      expect(
        split.toHtml(),
        '<figure dir="rtl">\n<img src="a.png">\n'
        '<figcaption dir="ltr">c</figcaption>\n</figure>\n',
      );
    });

    test('an incremental parse of a figure that starts a block carries it '
        'only while its directions are unchanged', () {
      // A link definition added in the same edit sends the parse through the
      // block carry, which pairs each new block with the previous one: an
      // unchanged figure is carried with its id and identity, and an edited
      // one is built anew. Mutation: the carried aligned block takes no
      // direction (red: the carried figure's homes lose its rtl).
      const String before =
          'Lead.\n\n<figure dir="rtl">\n<img src="a.png">\n'
          '<figcaption dir="ltr">c</figcaption>\n</figure>\n\nTail.\n';
      const String definition = '\n[ref]: https://example.com\n';
      final MarkdownDocument previous = _engine.parse(
        before,
        options: _engineSet,
      );
      MarkdownDocument reparse(String after) =>
          const IncrementalMarkdownParser(engine: _engine)
              .parseIncremental(
                after,
                previousDocument: previous,
                options: _engineSet,
              )
              .document;
      final MarkdownDocument same = reparse('$before$definition');
      expect(
        _homes(same.blocks),
        _homes(_engine.parse('$before$definition', options: _engineSet).blocks),
      );
      expect(same.blocks[1].blockId, previous.blocks[1].blockId);
      expect(
        identical(
          same.blocks[1].contentIdentity,
          previous.blocks[1].contentIdentity,
        ),
        isTrue,
      );
      for (final String edited in <String>[
        before.replaceFirst('figure dir="rtl"', 'figure dir="ltr"'),
        before.replaceFirst('figcaption dir="ltr"', 'figcaption dir="rtl"'),
        before.replaceFirst('figure dir="rtl"', 'figure'),
      ]) {
        final String after = '$edited$definition';
        final MarkdownDocument next = reparse(after);
        final MarkdownDocument fresh = _engine.parse(
          after,
          options: _engineSet,
        );
        expect(_homes(next.blocks), _homes(fresh.blocks), reason: after);
        expect(next.toHtml(), fresh.toHtml(), reason: after);
        expect(
          identical(
            next.blocks[1].contentIdentity,
            previous.blocks[1].contentIdentity,
          ),
          isFalse,
          reason: after,
        );
      }
    });

    test('an element with dir that converts to nodes other than its own is '
        'one container scope over them', () {
      // Mutations: the wrapper is a presentation scope whenever it holds one
      // node (red: a list with no item gives a presentation scope over a
      // paragraph); the wrapper is a presentation scope over any count (red:
      // the leading text and the list are two nodes).
      for (final (String source, List<Type> kinds) in <(String, List<Type>)>[
        (
          '<dl dir="rtl">lead<dt>t</dt><dd>d</dd></dl>',
          <Type>[ParagraphNode, DefinitionListNode],
        ),
        ('<ul dir="rtl">lead<li>a</li></ul>', <Type>[ParagraphNode, ListNode]),
        ('<dl dir="rtl">only text</dl>', <Type>[ParagraphNode]),
        ('<ul dir="rtl">only text</ul>', <Type>[ParagraphNode]),
      ]) {
        final AlignedBlockNode wrapper = _onlyBlock(source);
        expect(
          rawAlignedScope(wrapper),
          AlignedBlockScope.container,
          reason: source,
        );
        expect(rawAlignedDirection(wrapper), HtmlDirection.rtl, reason: source);
        expect(wrapper.alignment, TableAlignment.none, reason: source);
        expect(
          wrapper.children.map((MarkdownBlockNode b) => b.runtimeType),
          kinds,
          reason: source,
        );
      }
    });

    test('a wrapper an inline element distributes over keeps that '
        "element's context", () {
      // Mutations: attach no inherited context to the presentation wrapper;
      // attach none to the caption wrapper.
      final AlignedBlockNode pre =
          _onlyBlock<AlignedBlockNode>(
                '<div><b><pre dir="rtl">x</pre></b></div>',
              ).children.single
              as AlignedBlockNode;
      expect(rawAlignedScope(pre), AlignedBlockScope.presentation);
      expect(
        htmlInheritedContextOf(
          pre,
        )?.wrappers.map((HtmlWrapperEntry w) => w.tagName),
        <String>['b'],
      );
      final TableNode table =
          _onlyBlock<AlignedBlockNode>(
                '<div><b><table><caption dir="rtl">c</caption>'
                '<tr><td>x</td></tr></table></b></div>',
                _engineSet,
              ).children.single
              as TableNode;
      final AlignedBlockNode caption =
          table.captions.single.single as AlignedBlockNode;
      expect(rawAlignedScope(caption), AlignedBlockScope.container);
      expect(
        htmlInheritedContextOf(
          caption,
        )?.wrappers.map((HtmlWrapperEntry w) => w.tagName),
        <String>['b'],
      );
    });

    test('a heading group with dir is one container scope over the group', () {
      // Mutation: wrap only the heading.
      final AlignedBlockNode wrapper = _onlyBlock(
        '<h2 dir="rtl">t<p>x</p></h2>',
      );
      expect(rawAlignedScope(wrapper), AlignedBlockScope.container);
      expect(rawAlignedDirection(wrapper), HtmlDirection.rtl);
      expect(
        wrapper.children.map((MarkdownBlockNode b) => b.runtimeType),
        <Type>[HeadingNode, ParagraphNode],
      );
    });

    test('a center and a table caption with dir are container scopes under '
        'the engine tag set', () {
      // Mutation: drop the `dir` at each site.
      final AlignedBlockNode center = _onlyBlock(
        '<center dir="rtl">x</center>',
        _engineSet,
      );
      expect(rawAlignedScope(center), AlignedBlockScope.container);
      expect(rawAlignedDirection(center), HtmlDirection.rtl);
      expect(rawAlignedIsCenterTag(center), isTrue);
      expect(center.alignment, TableAlignment.center);
      final TableNode table = _onlyBlock(
        '<table><caption dir="rtl">c</caption><tr><td>x</td></tr></table>',
        _engineSet,
      );
      final AlignedBlockNode caption =
          table.captions.single.single as AlignedBlockNode;
      expect(rawAlignedScope(caption), AlignedBlockScope.container);
      expect(rawAlignedDirection(caption), HtmlDirection.rtl);
      expect(caption.children.single, isA<ParagraphNode>());
      expect(caption.children.single.toPlainText(), 'c');
      final TableNode plain = _onlyBlock(
        '<table><caption>c</caption><tr><td>x</td></tr></table>',
        _engineSet,
      );
      expect(plain.captions.single.single, isA<ParagraphNode>());
    });

    test('a div anchor is the converted author id', () {
      // Guard over the div mapping. Mutation: read the raw `id` attribute.
      const String source = '<div id="Setup">x</div>';
      expect(rawAlignedAnchorId(_onlyBlock(source)), 'setup');
      expect(
        rawAlignedAnchorId(
          _onlyBlock(source, const MarkdownOptions(resolveHtml: true)),
        ),
        'Setup',
      );
    });

    test('a div and a presentation scope span their elements', () {
      // Mutations: give a wrapper the HTML block's span; end an unclosed
      // div at the end of the element that closes it.
      const String closed = '<p>a</p>\n<div dir="rtl">x</div>';
      final AlignedBlockNode div =
          _resolvedOf(closed, const MarkdownOptions.github()).last
              as AlignedBlockNode;
      expect(div.span.startOffset, closed.indexOf('<div'));
      expect(div.span.endOffset, closed.length);
      const String unclosed = '<blockquote><div dir="rtl">x</blockquote>';
      final AlignedBlockNode inner =
          _onlyBlock<BlockQuoteNode>(unclosed).children.single
              as AlignedBlockNode;
      expect(inner.span.startOffset, unclosed.indexOf('<div'));
      expect(inner.span.endOffset, unclosed.indexOf('x') + 1);
      const String presented = '<p>a</p>\n<pre dir="rtl">x</pre>';
      final AlignedBlockNode wrapper =
          _resolvedOf(presented, const MarkdownOptions.github()).last
              as AlignedBlockNode;
      expect(wrapper.span.startOffset, presented.indexOf('<pre'));
      expect(wrapper.span.endOffset, presented.length);
      expect(wrapper.span, wrapper.children.single.span);
    });

    test('resolveHtml off writes no direction home and no wrapper', () {
      // Guard. Mutation: drop the `resolveHtml` guard from the converter's
      // block direction reading.
      for (final String source in _directionInputs) {
        final List<String> homes = _homes(
          _engine.parse(source, options: const MarkdownOptions()).blocks,
        );
        for (final String line in homes) {
          for (final String fact in const <String>[
            ' rtl',
            ' ltr',
            ' auto',
            'presentation',
            'container',
            'html true',
            '[',
          ]) {
            expect(line, isNot(contains(fact)), reason: '$source: $line');
          }
        }
      }
    });
  });

  group('converter part homes', () {
    test('list items record their dir and keep their tightness', () {
      // Mutations: the list conversion passes none; the standalone item
      // conversion passes none.
      final ListNode list = _onlyBlock(
        '<ul><li dir="rtl">a</li><li><p>b</p></li></ul>',
      );
      expect(list.items.map(rawListItemDirection), <HtmlDirection>[
        HtmlDirection.rtl,
        HtmlDirection.none,
      ]);
      expect(list.isItemTight(0), isTrue);
      expect(list.isItemTight(1), isFalse);
      final ListNode standalone = _onlyBlock('<li dir="ltr">a</li>');
      expect(rawListItemDirection(standalone.items.single), HtmlDirection.ltr);
    });

    test('a shifted item keeps its dir and gives an unmodifiable children '
        'view', () {
      // Guard: a parsed item's children are frozen, so the frozen bit is
      // read the same either way here; the hand-built case above pins
      // `_frozen`. Mutation: `_shifted` keeps only the low bits of the
      // state (`state & 7`).
      final ListItemNode item = _onlyBlock<ListNode>(
        '<ul><li dir="rtl">a</li></ul>',
      ).items.single;
      for (final ListItemNode shifted in <ListItemNode>[
        item.shiftSpan(5, 1),
        item.shiftSpan(5, 1).shiftSpan(-5, -1),
      ]) {
        expect(rawListItemDirection(shifted), HtmlDirection.rtl);
        expect(
          () => shifted.children.add(
            createEmptyParagraphNode(blockId: 'e', span: SourceSpan.zero),
          ),
          throwsUnsupportedError,
        );
      }
    });

    test('row groups, rows and cells record their dir in grid row indices', () {
      // Mutations: fold the row's `dir` into each cell; build through
      // `createFrozenTableNode`; count rows from the first body row.
      final TableNode table = _onlyBlock(
        '<table><thead dir="ltr"><tr><th>h</th></tr></thead>'
        '<tbody dir="auto"><tr dir="rtl"><td dir="ltr">x</td><td>y</td></tr>'
        '</tbody></table>',
      );
      expect(rawTableIsHtml(table), isTrue);
      expect(
        rawTableRowScopes(table),
        _scopes(<(int, int, HtmlDirection)>[
          (0, 1, HtmlDirection.ltr),
          (1, 1, HtmlDirection.auto),
          (1, 1, HtmlDirection.rtl),
        ]),
      );
      expect(rawTableCellDirection(table.headers.first), HtmlDirection.none);
      final TableCellNode x = table.rows.single[0];
      final TableCellNode y = table.rows.single[1];
      expect(rawTableCellDirection(x), HtmlDirection.ltr);
      expect(x.runtimeType, isNot(TableCellNode));
      expect(x.blocks, isEmpty);
      expect(rawTableCellDirection(y), HtmlDirection.none);
      expect(y.runtimeType, TableCellNode);
    });

    test('a table with no dir is the HTML table class under resolveHtml '
        'alone', () {
      // Mutation: build the HTML table class with resolveHtml off.
      const String source = '<table><tr><td>x</td></tr></table>';
      final TableNode github = _onlyBlock(source);
      expect(rawTableIsHtml(github), isTrue);
      expect(rawTableRowScopes(github), isNull);
      final TableNode plain = _onlyBlock(source, const MarkdownOptions());
      expect(rawTableIsHtml(plain), isFalse);
    });

    test('a row scope past the kept rows is clamped to them', () {
      // Mutation: keep the unclamped count (red: the stopped table keeps a
      // scope of three rows).
      final TableNode capped = _onlyBlock(
        '<table><tbody dir="rtl"><tr><td>a</td></tr><tr><td>b</td></tr>'
        '<tr><td>c</td></tr></tbody></table>',
        const MarkdownOptions.github().copyWith(
          budgets: const MarkdownBudgets(maxHtmlTableRows: 1),
        ),
      );
      expect(capped.rows, hasLength(1));
      expect(
        rawTableRowScopes(capped),
        _scopes(<(int, int, HtmlDirection)>[(0, 1, HtmlDirection.rtl)]),
      );
      final TableNode stopped = _onlyBlock(
        '<table><tbody dir="rtl"><tr><td><p>a</p></td></tr>'
        '<tr><td><p>b</p></td></tr><tr><td><p>c</p></td></tr></tbody>'
        '</table>',
        const MarkdownOptions.github().copyWith(
          budgets: const MarkdownBudgets(maxHtmlBlocks: 2),
        ),
      );
      expect(stopped.rows, hasLength(1));
      expect(
        rawTableRowScopes(stopped),
        _scopes(<(int, int, HtmlDirection)>[(0, 1, HtmlDirection.rtl)]),
      );
    });

    test('a table a column cap leaves with no cell is the HTML table class '
        'with no row scope', () {
      // Mutations: build the table with no cell through
      // `createFrozenTableNode` (red: the base class); give it the scopes of
      // rows it does not keep (red: `(0, 1, rtl)` over no row).
      final TableNode table = _onlyBlock(
        '<table><tbody dir="rtl"><tr><td>a</td></tr></tbody></table>',
        const MarkdownOptions.github().copyWith(
          budgets: const MarkdownBudgets(maxHtmlTableColumns: 0),
        ),
      );
      expect(table.headers, isEmpty);
      expect(table.rows, isEmpty);
      expect(table.omittedColumnCount, 1);
      expect(rawTableIsHtml(table), isTrue);
      expect(rawTableRowScopes(table), isNull);
    });

    test('a table an inline element at the start of a paragraph distributes '
        'over keeps the HTML table class and its row scopes', () {
      // Mutation: the run-tree copy of a table builds the base class (red:
      // the table loses its class and row scopes).
      final List<MarkdownBlockNode> blocks = _engine
          .parse(
            '<b><table><tr dir="rtl"><td dir="ltr">x</td></tr></table></b>',
            options: const MarkdownOptions.github(),
          )
          .blocks;
      final TableNode table = blocks.whereType<TableNode>().single;
      expect(rawTableIsHtml(table), isTrue);
      expect(
        rawTableRowScopes(table),
        _scopes(<(int, int, HtmlDirection)>[(0, 1, HtmlDirection.rtl)]),
      );
      expect(
        rawTableCellDirection(table.rows.single.single),
        HtmlDirection.ltr,
      );
    });

    test('a shifted HTML cell rebound with its own content keeps its '
        'direction', () {
      // Mutation: the shifted branch of `rebindFrozenTableCell` writes no
      // direction (red: none).
      final TableNode table = _onlyBlock(
        '<table><tr><td dir="ltr">x</td></tr></table>',
      );
      final TableCellNode shifted = table.rows.single.single.shiftSpan(5, 1);
      final TableCellNode rebound = rebindFrozenTableCell(
        shifted,
        alignment: TableAlignment.center,
      );
      expect(rebound.alignment, TableAlignment.center);
      expect(rebound.span, shifted.span);
      expect(rawTableCellDirection(rebound), HtmlDirection.ltr);
      expect(rebound.runtimeType, shifted.runtimeType);
    });

    test('summaries, terms, definitions and engine-set captions record their '
        'dir', () {
      // Mutation: drop each `dir` (one per home).
      final DetailsBlockNode details = _onlyBlock(
        '<details><summary dir="rtl">s</summary>b</details>',
      );
      expect(rawDetailsSummaryDirection(details), HtmlDirection.rtl);
      final DefinitionGroup group = _onlyBlock<DefinitionListNode>(
        '<dl><dt dir="rtl">t</dt><dd dir="ltr">d</dd><dd>e</dd></dl>',
      ).groups.single;
      expect(rawDefinitionTermDirection(group), HtmlDirection.rtl);
      expect(
        rawDefinitionDirections(group),
        _codes(<HtmlDirection>[HtmlDirection.ltr, HtmlDirection.none]),
      );
      expect(
        rawDefinitionDirections(
          _onlyBlock<DefinitionListNode>(
            '<dl><dt>t</dt><dd>d</dd></dl>',
          ).groups.single,
        ),
        isNull,
      );
      final FigureBlockNode figure =
          _onlyBlock<AlignedBlockNode>(
                '<div><figure><img src="a.png">'
                '<figcaption dir="rtl">c</figcaption></figure></div>',
                _engineSet,
              ).children.single
              as FigureBlockNode;
      expect(rawFigureCaptionDirection(figure), HtmlDirection.rtl);
    });

    test('the GitHub tag set keeps no figure and no caption direction', () {
      // Guard. Mutation: keep `figure` and `figcaption` under the GitHub
      // tag set (`resolvedHtmlAllowedTags` gives the engine set for both).
      final List<MarkdownBlockNode> blocks = _resolvedOf(
        '<div><figure><img src="a.png"><figcaption dir="rtl">c</figcaption>'
        '</figure></div>',
        const MarkdownOptions.github(),
      );
      for (final String line in _homes(blocks)) {
        expect(line, isNot(startsWith('figure')));
        expect(line, isNot(contains('rtl')));
      }
    });
  });

  group('converter rebuilds', () {
    test('a parsed tree holds every home', () {
      // Mutations: drop `rowScopes` in `rebindFrozenTable` (the top-level
      // rename rebuilds every table); drop the cell direction in
      // `rebindFrozenTableCell`.
      expect(
        _homes(_resolvedOf(_rebuildSource, const MarkdownOptions.github())),
        _rebuildHomes,
      );
    });

    test('shiftSpan keeps every home', () {
      // Mutation: drop the cell direction in `_HtmlTableCellNode.shiftSpan`.
      final MarkdownDocument doc = _engine.parse(
        _rebuildSource,
        options: const MarkdownOptions.github(),
      );
      final HtmlBlockNode html = doc.blocks.single as HtmlBlockNode;
      expect(_homes(<MarkdownBlockNode>[html.shiftSpan(5, 1)]), <String>[
        'html',
        ..._rebuildHomes,
      ]);
      expect(
        _homes(<MarkdownBlockNode>[
          for (final MarkdownBlockNode b in html.resolvedBlocks)
            b.shiftSpan(5, 1),
        ]),
        _rebuildHomes,
      );
    });

    test('reconcileBlockIds keeps every home of an unchanged block', () {
      // Mutation: drop the cell direction in `rebindFrozenTableCell`.
      final MarkdownDocument previous = _engine.parse(
        'para\n\n$_rebuildSource',
        options: const MarkdownOptions.github(),
      );
      final MarkdownDocument next = _engine.parse(
        'a longer para\n\n$_rebuildSource',
        options: const MarkdownOptions.github(),
      );
      final MarkdownDocument reconciled = reconcileBlockIds(previous, next);
      expect(reconciled.blocks.last.blockId, previous.blocks.last.blockId);
      expect(reconciled.blocks.last.span.startOffset, 15);
      expect(_homes(<MarkdownBlockNode>[reconciled.blocks.last]), <String>[
        'html',
        ..._rebuildHomes,
      ]);
    });

    test('the converter anchor rebuilds keep every home', () {
      // Mutations: drop the cell direction in `rebindFrozenTableCell`; drop
      // `rowScopes` in `rebindFrozenTable`; drop the summary, term or
      // definition directions in their rebind helpers.
      for (final String element in <String>[
        '<table><thead dir="ltr"><tr><th dir="rtl">h</th></tr></thead>'
            '<tbody dir="auto"><tr dir="rtl"><td dir="ltr">x</td></tr>'
            '</tbody></table>',
        '<details><summary dir="rtl">s</summary>b</details>',
        '<dl><div dir="rtl"><dt dir="ltr">t</dt><dd dir="rtl">d</dd>'
            '<dd>e</dd></div></dl>',
        '<ul><li dir="rtl">a</li></ul>',
      ]) {
        final List<MarkdownBlockNode> plain = _resolvedOf(
          '<div>$element</div>',
          const MarkdownOptions.github(),
        );
        final List<MarkdownBlockNode> anchored = _resolvedOf(
          '<div><a id="k">$element</a></div>',
          const MarkdownOptions.github(),
        );
        expect(anchored, isNot(plain), reason: element);
        expect(_homes(anchored), _homes(plain), reason: element);
      }
    });

    test('the heading-slug rebinds and walks keep every home', () {
      // Mutations: drop the cell direction in `rebindFrozenTableCell`; drop
      // `rowScopes` in `rebindFrozenTable`.
      final MarkdownOptions noSlugs = const MarkdownOptions.github().copyWith(
        headingSlugs: false,
      );
      final MarkdownDocument doc = _engine.parse(
        _rebuildSource,
        options: noSlugs,
      );
      final HtmlBlockNode html = doc.blocks.single as HtmlBlockNode;
      expect(_homes(html.resolvedBlocks), _rebuildHomes);
      final ({
        List<MarkdownBlockNode> blocks,
        List<MarkdownOutlineItem> outline,
      })
      walked = recomputeSlugsAndOutline(
        doc.blocks,
        const MarkdownOptions.github(),
      );
      expect(walked.outline, hasLength(4));
      expect(_homes(walked.blocks), <String>['html', ..._rebuildHomes]);
      final ResolvedHtmlFragment fragment = rawPreResolvedHtmlFragment(html)!;
      final HeadingSlugBatch batch = HeadingSlugBatch();
      final ({ResolvedHtmlFragment fragment, bool allHeadingsSlugSafe})
      carried = rebindCarriedHtmlFragmentHeadings(
        fragment,
        options: const MarkdownOptions.github(),
        headingsStable: true,
        obtainSlugBatch: () => batch,
        onHeadingCreated: () {},
      );
      expect(
        identical(carried.fragment.blocks.first, fragment.blocks.first),
        isFalse,
      );
      expect(_homes(carried.fragment.blocks), _rebuildHomes);
    });

    test('rebindBlockIdsWithAllocator and rebindChangedBlock keep every '
        'home', () {
      // Mutations: drop the cell direction in `rebindFrozenTableCell`; drop
      // `rowScopes` in `rebindFrozenTable`.
      final List<MarkdownBlockNode> blocks = _resolvedOf(
        _rebuildSource,
        const MarkdownOptions.github(),
      );
      expect(
        _homes(<MarkdownBlockNode>[
          for (final MarkdownBlockNode b in blocks)
            rebindBlockIdsWithAllocator(b, (String id) => 'n-$id'),
        ]),
        _rebuildHomes,
      );
      final List<MarkdownBlockNode> next = _resolvedOf(
        _rebuildSource.replaceAll('<h3>', '<h4>').replaceAll('</h3>', '</h4>'),
        const MarkdownOptions.github(),
      );
      expect(next, hasLength(blocks.length));
      expect(
        _homes(<MarkdownBlockNode>[
          for (int i = 0; i < blocks.length; i++)
            rebindChangedBlock(
              blocks[i],
              next[i],
              children:
                  (List<MarkdownBlockNode> p, List<MarkdownBlockNode> n) => n,
              allocateId: (String id) => id,
            ),
        ]),
        _homes(next),
      );
    });

    test('an item hoisted past ten lists keeps its dir', () {
      // The over-deep `ul` moves in the HTML tree before conversion, its
      // `li` with its attributes, and the converter builds the hoisted
      // item. Mutation: the list conversion passes none.
      final String source =
          '${'<ul><li>x' * 11}<ul><li dir="rtl"><p>deep</p></li></ul>'
          '${'</li></ul>' * 11}';
      final List<MarkdownBlockNode> blocks = _engine
          .parse(source, options: const MarkdownOptions.github())
          .blocks;
      int depth = 0;
      ListItemNode? deep;
      void walk(List<MarkdownBlockNode> list, int lists) {
        for (final MarkdownBlockNode b in list) {
          switch (b) {
            case ListNode():
              if (lists + 1 > depth) {
                depth = lists + 1;
              }
              walk(b.items, lists + 1);
            case ListItemNode():
              if (b.toPlainText() == 'deep') {
                deep = b;
              }
              walk(b.children, lists);
            case HtmlBlockNode():
              walk(b.resolvedBlocks, lists);
            default:
          }
        }
      }

      walk(blocks, 0);
      expect(depth, 10);
      expect(rawListItemDirection(deep!), HtmlDirection.rtl);
    });
  });

  group('converter budgets', () {
    test('10,000 sibling divs with dir keep a source prefix of 500', () {
      // Mutations: let the direction write open a second container slot
      // (fewer divs kept); skip `_admitBlock` for the aligned block (1,000
      // divs kept).
      const String one = '<div dir="rtl">x</div>';
      final String source = List<String>.filled(10000, one).join('\n');
      final HtmlBlockNode html =
          _engine
                  .parse(source, options: const MarkdownOptions.github())
                  .blocks
                  .single
              as HtmlBlockNode;
      final List<MarkdownBlockNode> kept = html.resolvedBlocks;
      expect(kept, hasLength(500));
      const MarkdownOmission rest = MarkdownOmission(
        kind: MarkdownOmissionKind.htmlBlockRest,
      );
      for (int i = 0; i < kept.length; i++) {
        final AlignedBlockNode div = kept[i] as AlignedBlockNode;
        expect(rawAlignedDirection(div), HtmlDirection.rtl, reason: '$i');
        expect(div.span.startOffset, i * (one.length + 1), reason: '$i');
        expect(div.children.single.toPlainText(), 'x', reason: '$i');
        expect(
          div.omissions.contains(rest),
          i == kept.length - 1,
          reason: '$i',
        );
      }
      expect(kept.last.omissions.last, rest);
      expect(html.resolvedRestOmitted, isTrue);
    });

    test('10,000 sibling divs with dir flatten to a prefix of paragraphs '
        'with resolveHtml off', () {
      // Guard: resolveHtml off writes no div scope, and each flattened div
      // is one paragraph taking one `maxHtmlBlocks` slot. Mutation: keep an
      // unaligned div as an aligned block with resolveHtml off (red: 500
      // kept).
      const String one = '<div dir="rtl">x</div>';
      final String source = List<String>.filled(10000, one).join('\n');
      final HtmlBlockNode html =
          _engine.parse(source).blocks.single as HtmlBlockNode;
      final List<MarkdownBlockNode> kept = html.resolvedBlocks;
      expect(kept, hasLength(const MarkdownBudgets().maxHtmlBlocks));
      int previous = -1;
      for (final MarkdownBlockNode block in kept) {
        expect(block, isA<ParagraphNode>());
        expect(block.toPlainText(), 'x');
        expect(block.span.startOffset, greaterThan(previous));
        previous = block.span.startOffset;
      }
      expect(html.resolvedRestOmitted, isTrue);
    });

    test('40 nested divs with dir keep 32 scopes, each with its dir', () {
      // Mutation: the tree skips the block depth bound for `div`.
      final String source = '${'<div dir="rtl">' * 40}x${'</div>' * 40}';
      MarkdownBlockNode node = _onlyBlock(source);
      for (int depth = 0; depth < 32; depth++) {
        expect(node, isA<AlignedBlockNode>(), reason: '$depth');
        final AlignedBlockNode div = node as AlignedBlockNode;
        expect(rawAlignedDirection(div), HtmlDirection.rtl, reason: '$depth');
        node = div.children.single;
      }
      expect(node, isA<ParagraphNode>());
      expect(node.toPlainText(), 'x');
    });
  });

  group('converter inline scopes', () {
    test('a span with dir becomes scope tokens around its content', () {
      // Mutation: the generic path unwraps a `span` with a `dir`.
      expect(
        _shape(_htmlInlines('<p><span dir="rtl">x</span> y</p>')),
        <String>[
          ..._inRtl(<String>['x']),
          ' y',
        ],
      );
    });

    test('a link, a keycap and an anchor with dir sit inside scope tokens', () {
      // Mutation: write the tokens for `span` only.
      const String linked = '<p><a href="/x" dir="rtl">t</a></p>';
      final List<MarkdownInlineNode> link = _htmlInlines(linked);
      expect(_shape(link), _inRtl(<String>['link /x (t)']));
      expect(
        (link[1].span.startOffset, link[1].span.endOffset),
        (linked.indexOf('<a'), linked.indexOf('</p>')),
      );
      expect(
        _shape(_htmlInlines('<p><kbd dir="rtl">k</kbd></p>')),
        _inRtl(<String>['kbd (k)']),
      );
      // An `<a>` with no `href`, `id` or `name` is unwrapped under
      // `resolveHtml`, with its `dir`, as GitHub unwraps it; with
      // `resolveHtml` off it is kept, and its content stands alone inside
      // the scope.
      expect(_shape(_htmlInlines('<p><a dir="rtl">t</a></p>')), <String>['t']);
      expect(
        _shape(
          _htmlInlines('<p><a dir="rtl">t</a></p>', const MarkdownOptions()),
        ),
        _inRtl(<String>['t']),
      );
      expect(
        _shape(_htmlInlines('<p><a id="x" dir="rtl">t</a></p>')),
        _inRtl(<String>['anchor x (t)']),
      );
    });

    test('a formatting element and a raw pair with dir sit inside scope '
        'tokens', () {
      // Mutation: the typed branches ignore `dir`.
      expect(
        _shape(_htmlInlines('<p><b dir="rtl">x</b></p>')),
        _inRtl(<String>['strong (x)']),
      );
      expect(
        _shape(_htmlInlines('<p><sub dir="rtl">x</sub></p>')),
        _inRtl(<String>['sub (x)']),
      );
      expect(
        _shape(_htmlInlines('<p><u dir="rtl">x</u></p>', _engineSet)),
        _inRtl(<String>['<u>', 'x', '</u>']),
      );
    });

    test('a Markdown paragraph puts scope tokens around a link and a keycap '
        'with dir', () {
      // Mutation: the open-block walk ignores `dir`.
      expect(
        _shape(
          _paragraphInlines(
            'Text <a href="/x" dir="rtl">t</a> and <kbd dir="rtl">k</kbd>',
          ),
        ),
        <String>[
          'Text ',
          ..._inRtl(<String>['link /x (t)']),
          ' and ',
          ..._inRtl(<String>['kbd (k)']),
        ],
      );
    });

    test('a Markdown paragraph scope token spans the tag it stands for', () {
      // Mutations: give both tokens the element's span; give an implicit
      // close the start tag's span.
      const String linked = 'Text <a href="/x" dir="rtl">t</a> end';
      final List<MarkdownInlineNode> link = _paragraphInlines(linked);
      expect(_shape(link.sublist(1, 4)), _inRtl(<String>['link /x (t)']));
      expect(
        (link[1].span.startOffset, link[1].span.endOffset),
        (linked.indexOf('<a'), linked.indexOf('t</a>')),
      );
      expect(
        (link[3].span.startOffset, link[3].span.endOffset),
        (linked.indexOf('</a>'), linked.indexOf(' end')),
      );
      const String unclosed = 'Text <kbd dir="rtl">k';
      final List<MarkdownInlineNode> kbd = _paragraphInlines(unclosed);
      expect(_shape(kbd), <String>[
        'Text ',
        ..._inRtl(<String>['kbd (k)']),
      ]);
      expect(
        (kbd[1].span.startOffset, kbd[1].span.endOffset),
        (unclosed.indexOf('<kbd'), unclosed.length - 1),
      );
      expect(
        (kbd.last.span.startOffset, kbd.last.span.endOffset),
        (unclosed.length, unclosed.length),
      );
    });

    test('a Markdown paragraph keeps the author raw pairs that carry dir '
        'and adds no scope', () {
      // Guard. Mutation: wrap a raw pair that carries `dir` in a second
      // scope.
      expect(
        _shape(
          _paragraphInlines('Text <span dir="rtl">s</span> <b dir="rtl">b</b>'),
        ),
        <String>[
          'Text ',
          '<span dir="rtl">',
          's',
          '</span>',
          ' ',
          '<b dir="rtl">',
          'b',
          '</b>',
        ],
      );
    });

    test('bdi and bdo are kept as their own scope under the engine tag set '
        'only', () {
      // Mutations: leave `bdi` out of `engineHtmlPhrasingTags` (the engine
      // set is red); add it to `_githubAllowedHtmlTags` (the GitHub set is
      // red).
      expect(_shape(_paragraphInlines('<bdi>x</bdi>')), <String>['x']);
      expect(_shape(_htmlInlines('<p><bdi>x</bdi></p>')), <String>['x']);
      expect(_shape(_paragraphInlines('<bdi>x</bdi>', _engineSet)), <String>[
        '<bdi>',
        'x',
        '</bdi>',
      ]);
      expect(_shape(_htmlInlines('<p><bdi>x</bdi></p>', _engineSet)), <String>[
        '<bdi>',
        'x',
        '</bdi>',
      ]);
      for (final List<MarkdownInlineNode> bdo in <List<MarkdownInlineNode>>[
        _paragraphInlines('<bdo dir="rtl">x</bdo>', _engineSet),
        _htmlInlines('<p><bdo dir="rtl">x</bdo></p>', _engineSet),
      ]) {
        expect(_shape(bdo), <String>['<bdo dir="rtl">', 'x', '</bdo>']);
      }
    });

    test('resolveHtml off writes the scope tokens in an HTML block', () {
      // Mutation: gate the inline tokens on `_resolveHtml`.
      expect(
        _shape(
          _htmlInlines(
            '<div><bdi>x</bdi> <span dir="rtl">y</span></div>',
            const MarkdownOptions(),
          ),
        ),
        <String>[
          '<bdi>',
          'x',
          '</bdi>',
          ' ',
          ..._inRtl(<String>['y']),
        ],
      );
    });

    test('resolveHtml off scopes an element in an HTML block only where the '
        'engine tag set keeps it', () {
      // Mutation: scope every element with `dir` when `resolveHtml` is off.
      expect(
        _shape(
          _htmlInlines(
            '<p><font dir="rtl">x</font> <span dir="rtl">y</span></p>',
            const MarkdownOptions(),
          ),
        ),
        <String>[
          'x ',
          ..._inRtl(<String>['y']),
        ],
      );
    });

    test('a scope token takes the lines of the paragraph that holds it', () {
      // Every inline of a paragraph carries the paragraph's lines, a token
      // whose tag spans a line feed included. Mutation: give the tokens the
      // lines of their own tags.
      const String source = '<p><b\ndir="rtl">x</b\n></p>';
      final ParagraphNode paragraph = _onlyBlock<ParagraphNode>(source);
      final List<MarkdownInlineNode> bold = paragraph.children;
      expect(_shape(bold), _inRtl(<String>['strong (x)']));
      expect((paragraph.span.startLine, paragraph.span.endLine), (1, 3));
      for (final MarkdownInlineNode token in <MarkdownInlineNode>[
        bold.first,
        bold.last,
      ]) {
        expect((token.span.startLine, token.span.endLine), (1, 3));
      }
      expect(
        (bold.first.span.startOffset, bold.first.span.endOffset),
        (source.indexOf('<b'), source.indexOf('x')),
      );
      expect(
        (bold.last.span.startOffset, bold.last.span.endOffset),
        (source.indexOf('</b'), source.indexOf('</p>')),
      );
    });

    test('a scope token spans the tag it stands for', () {
      // Mutations: give both tokens the element's span; give an implicit
      // close the paragraph end's span.
      const String closed = '<p><b dir="rtl">x</b></p>';
      final List<MarkdownInlineNode> bold = _htmlInlines(closed);
      expect(_shape(bold), _inRtl(<String>['strong (x)']));
      expect(
        (bold.first.span.startOffset, bold.first.span.endOffset),
        (closed.indexOf('<b'), closed.indexOf('x')),
      );
      expect(
        (bold.last.span.startOffset, bold.last.span.endOffset),
        (closed.indexOf('</b>'), closed.indexOf('</p>')),
      );
      const String unclosed = '<p><span dir="rtl">x</p>';
      final List<MarkdownInlineNode> span = _htmlInlines(unclosed);
      expect(_shape(span), _inRtl(<String>['x']));
      expect(
        (span.first.span.startOffset, span.first.span.endOffset),
        (unclosed.indexOf('<span'), unclosed.indexOf('x')),
      );
      expect(
        (span.last.span.startOffset, span.last.span.endOffset),
        (unclosed.indexOf('</p>'), unclosed.indexOf('</p>')),
      );
    });

    test('scope tokens take inline slots, so 2,001 spans with dir keep a '
        'source prefix', () {
      // Mutation: the tokens skip admission (all 2,001 kept).
      const String one = '<span dir="rtl">x</span>';
      final String source = '<p>${one * 2001}</p>';
      final HtmlBlockNode html =
          _engine
                  .parse(source, options: const MarkdownOptions.github())
                  .blocks
                  .single
              as HtmlBlockNode;
      final ParagraphNode paragraph =
          html.resolvedBlocks.single as ParagraphNode;
      final List<MarkdownInlineNode> kept = paragraph.children;
      final int spans = kept.length ~/ 3;
      expect(kept, hasLength(spans * 3));
      expect(spans, const MarkdownBudgets().maxHtmlInlines ~/ 3);
      for (int i = 0; i < spans; i++) {
        expect(
          _shape(kept.sublist(i * 3, i * 3 + 3)),
          _inRtl(<String>['x']),
          reason: '$i',
        );
        expect(
          kept[i * 3].span.startOffset,
          '<p>'.length + i * one.length,
          reason: '$i',
        );
      }
      expect(
        paragraph.omissions.last,
        const MarkdownOmission(kind: MarkdownOmissionKind.htmlBlockRest),
      );
      expect(html.resolvedRestOmitted, isTrue);
    });

    test('the byte-identity corpus holds every converter input', () {
      // Mutation: leave an input out of `corpus/extensions/html_direction.md`.
      final String corpus = readCorpusFile('extensions/html_direction.md');
      for (final String input in <String>[
        ..._directionInputs,
        _rebuildSource,
        ..._scopeInputs,
      ]) {
        expect(corpus, contains(input), reason: input);
      }
    });
  });

  group('converter distributed wrappers', () {
    test('a distributed span with dir records its direction in the chain, '
        'not as inline tokens', () {
      // Mutation: apply the direction as inline tokens in
      // `_applyActiveWrappers`.
      final ParagraphNode paragraph =
          _fragmentOf('<span dir="rtl"><p>x</p></span>').single
              as ParagraphNode;
      expect(paragraph.children.whereType<RawHtmlInlineNode>(), isEmpty);
      final HtmlWrapperEntry entry = htmlInheritedContextOf(
        paragraph,
      )!.wrappers.single;
      expect(entry.kind, HtmlWrapperKind.span);
      expect(entry.direction, HtmlDirection.rtl);
    });

    test('an a with dir and no link records a span entry', () {
      // An `<a>` around a block is kept only with an `href`, `id` or
      // `name`; this one names an anchor and links nowhere. Mutation: drop
      // the entry of an `<a>` with no link context.
      final ParagraphNode paragraph =
          _fragmentOf('<a id="n" dir="rtl"><p>x</p></a>').single
              as ParagraphNode;
      expect(_shape(paragraph.children), <String>['anchor n ()', 'x']);
      final HtmlWrapperEntry entry = htmlInheritedContextOf(
        paragraph,
      )!.wrappers.single;
      expect(
        (entry.kind, entry.tagName, entry.direction),
        (HtmlWrapperKind.span, 'a', HtmlDirection.rtl),
      );
    });

    test('an a with dir and no link keeps the autolinks and math of the '
        'blocks it holds', () {
      // The entry an `<a>` adds for its direction alone is no link, so the
      // blocks it holds read autolinks and math as they do without it.
      // Mutation: count that entry as an `<a>` that skips autolinks and
      // math.
      List<String> inlines(String source) => _shape(
        _resolvedOf(
          source,
          const MarkdownOptions.github(),
        ).whereType<ParagraphNode>().single.children,
      );
      final List<String> plain = inlines(_anchorAroundLinks);
      expect(plain, <String>[
        'anchor n ()',
        'see ',
        'link https://example.com/x (https://example.com/x)',
        ' and ',
        'MathInlineNode (x)',
        ' and ',
        'link http://www.example.com (www.example.com)',
      ]);
      expect(
        inlines(_anchorAroundLinks.replaceFirst('id="n"', 'id="n" dir="rtl"')),
        plain,
      );
    });

    test('entries and contexts that differ only in direction are unequal', () {
      // Mutation: leave `direction` out of `==` (or `hashCode`).
      const HtmlWrapperEntry none = HtmlWrapperEntry(
        kind: HtmlWrapperKind.span,
        tagName: 'span',
      );
      const HtmlWrapperEntry rtl = HtmlWrapperEntry(
        kind: HtmlWrapperKind.span,
        tagName: 'span',
        direction: HtmlDirection.rtl,
      );
      expect(rtl, isNot(none));
      expect(rtl.hashCode, isNot(none.hashCode));
      const HtmlInheritedContext noneContext = HtmlInheritedContext(
        wrappers: <HtmlWrapperEntry>[none],
      );
      const HtmlInheritedContext rtlContext = HtmlInheritedContext(
        wrappers: <HtmlWrapperEntry>[rtl],
      );
      expect(rtlContext, isNot(noneContext));
      expect(rtlContext.hashCode, isNot(noneContext.hashCode));
    });

    test('a partially reconciled list keeps the chain entry', () {
      // In a Markdown list item the span holds the list (no implied `p`
      // closes it), and the list is a block of the item, which the list
      // reconcile pairs. Mutation: skip `carryRunAttachment`'s context write
      // at `_PendingListReconcile.materialize`'s exit.
      const String before =
          '- <span dir="rtl"><ul><li>a</li><li>b</li></ul></span>\n';
      final String after = before.replaceFirst('<li>b', '<li>c');
      final MarkdownDocument previous = _engine.parse(
        before,
        options: const MarkdownOptions.github(),
      );
      final MarkdownDocument next = _engine.parse(
        after,
        options: const MarkdownOptions.github(),
      );
      ListNode inner(MarkdownDocument doc) =>
          ((doc.blocks.single as ListNode).items.single.children.single
              as ListNode);
      final ListNode reconciled = inner(reconcileBlockIds(previous, next));
      // The partial-list path: the list is rebuilt keeping its id, the
      // unchanged item is the previous one, and the edited item is new.
      expect(reconciled.blockId, inner(previous).blockId);
      expect(
        identical(reconciled.contentIdentity, inner(previous).contentIdentity),
        isFalse,
      );
      expect(
        identical(reconciled.contentIdentity, inner(next).contentIdentity),
        isFalse,
      );
      expect(
        identical(
          reconciled.items.first.contentIdentity,
          inner(previous).items.first.contentIdentity,
        ),
        isTrue,
      );
      expect(
        identical(
          reconciled.items.last.contentIdentity,
          inner(previous).items.last.contentIdentity,
        ),
        isFalse,
      );
      expect(reconciled.items.last.toPlainText(), 'c');
      final HtmlInheritedContext context = htmlInheritedContextOf(reconciled)!;
      expect(context.wrappers.single.direction, HtmlDirection.rtl);
      expect(context, htmlInheritedContextOf(inner(next)));
      // The list's direction role reads the chain entry. Mutation: the role
      // ignores `HtmlInheritedContext`.
      const DirectionSlot inItem = DirectionSlot(inTightItem: true);
      expect(
        directionRoleOf(
          reconciled,
          inItem,
          options: const MarkdownOptions.github(),
        ),
        DirectionRole.explicit(HtmlDirection.rtl),
      );
      expect(
        directionRoleOf(
          reconciled,
          inItem,
          options: const MarkdownOptions.github(),
        ),
        directionRoleOf(
          inner(next),
          inItem,
          options: const MarkdownOptions.github(),
        ),
      );
    });

    test('a list reconciled inside a nested item keeps the chain entry', () {
      // Mutation: skip `carryRunAttachment`'s context write at
      // `_PendingListReconcile.materialize`'s exit, which the nested list
      // reaches through `_PendingItemNestedReconcile.materialize`.
      const String before =
          '- <span dir="rtl"><ul><li>a<ul><li>x</li></ul></li></ul></span>\n';
      final String after = before.replaceFirst('<li>x', '<li>y');
      final MarkdownDocument previous = _engine.parse(
        before,
        options: const MarkdownOptions.github(),
      );
      final MarkdownDocument next = _engine.parse(
        after,
        options: const MarkdownOptions.github(),
      );
      ({ListNode outer, ListItemNode item, ListNode nested}) parts(
        MarkdownDocument doc,
      ) {
        final ListNode outer =
            (doc.blocks.single as ListNode).items.single.children.single
                as ListNode;
        final ListItemNode item = outer.items.single;
        return (
          outer: outer,
          item: item,
          nested: item.children.last as ListNode,
        );
      }

      final ({ListNode outer, ListItemNode item, ListNode nested}) reconciled =
          parts(reconcileBlockIds(previous, next));
      final ({ListNode outer, ListItemNode item, ListNode nested}) fresh =
          parts(next);
      expect(reconciled.item.blockId, parts(previous).item.blockId);
      expect(reconciled.nested.toPlainText(), 'y');
      // A list item holds no wrapper context, so the item-nested exit
      // carries none and only the list exits are on this axis.
      expect(htmlInheritedContextOf(fresh.item), isNull);
      for (final (MarkdownBlockNode got, MarkdownBlockNode want)
          in <(MarkdownBlockNode, MarkdownBlockNode)>[
            (reconciled.outer, fresh.outer),
            (reconciled.item, fresh.item),
            (reconciled.nested, fresh.nested),
          ]) {
        expect(
          identical(got.contentIdentity, want.contentIdentity),
          isFalse,
          reason: want.blockId,
        );
        expect(
          htmlInheritedContextOf(got),
          htmlInheritedContextOf(want),
          reason: want.blockId,
        );
      }
      expect(
        htmlInheritedContextOf(reconciled.nested)!.wrappers.single.direction,
        HtmlDirection.rtl,
      );
      // Each reconciled list's direction role reads its chain entry, as a
      // fresh parse's does. Mutation: the role ignores
      // `HtmlInheritedContext`.
      for (final (ListNode got, ListNode want) in <(ListNode, ListNode)>[
        (reconciled.outer, fresh.outer),
        (reconciled.nested, fresh.nested),
      ]) {
        final DirectionRole role = directionRoleOf(
          got,
          DirectionSlot.root,
          options: const MarkdownOptions.github(),
        );
        expect(role, DirectionRole.explicit(HtmlDirection.rtl));
        expect(
          role,
          directionRoleOf(
            want,
            DirectionSlot.root,
            options: const MarkdownOptions.github(),
          ),
        );
      }
    });
  });

  // A `<div dir="rtl">` across blank lines is one aligned block of the
  // document stream whatever `alignedBlocks` says: its scope carries rtl
  // from its start tag to its end tag. Mutation: fold only when
  // `alignedBlocks` is on (red: with it off the div is no aligned block).
  test('a div with dir across blank lines is one rtl aligned block, '
      'alignedBlocks off too', () {
    for (final MarkdownOptions options in <MarkdownOptions>[
      const MarkdownOptions.github(),
      const MarkdownOptions.github().copyWith(alignedBlocks: false),
      const MarkdownOptions.githubComment().copyWith(alignedBlocks: false),
    ]) {
      for (final String source in <String>[
        '<div dir="rtl">\n\nx\n\n</div>\n',
        '<div dir="rtl">\n\nx\n\ny\n\n</div>\n\nafter\n',
      ]) {
        final MarkdownDocument doc = _engine.parse(source, options: options);
        final AlignedBlockNode div = doc.blocks.first as AlignedBlockNode;
        expect(rawAlignedScope(div), AlignedBlockScope.div, reason: source);
        expect(rawAlignedDirection(div), HtmlDirection.rtl, reason: source);
        expect(div.span.startOffset, 0, reason: source);
        expect(
          div.span.endOffset,
          source.indexOf('</div>') + '</div>'.length,
          reason: source,
        );
        expect(
          div.children.map((MarkdownBlockNode b) => b.toPlainText()),
          source.contains('y') ? <String>['x', 'y'] : <String>['x'],
          reason: source,
        );
      }
    }
  });

  group('export', () {
    const HtmlRenderer github = HtmlRenderer(options: MarkdownOptions.github());
    final HtmlRenderer engineSet = HtmlRenderer(options: _engineSet);

    test('a div in one HTML block exports its attributes as written, once', () {
      // Mutation: write the HTML block's resolved blocks through the AST
      // arms.
      final String html = _engine
          .parse(
            '<div title="t" dir="rtl" lang="ar">\n<p>x</p>\n</div>\n',
            options: const MarkdownOptions.github(),
          )
          .toHtml();
      expect(html, startsWith('<div title="t" dir="rtl" lang="ar">'));
      expect('dir='.allMatches(html), hasLength(1));
    });

    test('a pre in an HTML block exports its dir keyword in its own case', () {
      // Mutation: write the dir keyword lower case on the serializer path.
      final String html = _engine
          .parse(
            '<pre dir="AUTO">x</pre>\n',
            options: const MarkdownOptions.github(),
          )
          .toHtml();
      expect(html, contains('<pre dir="AUTO">'));
      expect('dir='.allMatches(html), hasLength(1));
    });

    test('a div, a center and a presentation wrapper write align only when '
        'the source has it and dir on their element', () {
      // Mutations: write `align` unconditionally under `resolveHtml`; a
      // presentation wrapper writes a `<div>`; drop the dir writer of the
      // div and center branch.
      expect(
        github.render(<MarkdownBlockNode>[_exportDiv()]),
        '<div>\n<p>a</p>\n</div>\n',
      );
      expect(
        github.render(<MarkdownBlockNode>[
          _exportDiv(
            alignment: TableAlignment.center,
            direction: HtmlDirection.rtl,
          ),
        ]),
        '<div align="center" dir="rtl">\n<p>a</p>\n</div>\n',
      );
      expect(
        engineSet.render(<MarkdownBlockNode>[
          _exportDiv(
            scope: AlignedBlockScope.container,
            alignment: TableAlignment.center,
            center: true,
            direction: HtmlDirection.rtl,
          ),
        ]),
        '<center dir="rtl">\n<p>a</p>\n</center>\n',
      );
      expect(
        github.render(<MarkdownBlockNode>[
          _exportDiv(
            scope: AlignedBlockScope.presentation,
            alignment: TableAlignment.center,
            direction: HtmlDirection.rtl,
          ),
        ]),
        '<p align="center" dir="rtl">a</p>\n',
      );
      final List<(MarkdownBlockNode, String)> presented =
          <(MarkdownBlockNode, String)>[
            (_exportList(), '<ul dir="rtl">\n'),
            (_table(scoped: false), '<table dir="rtl">\n'),
            (
              createFrozenCodeBlockNode(
                blockId: 'c',
                literal: 'x\n',
                span: _bodySpan,
              ),
              '<pre dir="rtl"><code>x\n</code></pre>\n',
            ),
            (
              createFrozenThematicBreakNode(blockId: 'h', span: _bodySpan),
              '<hr dir="rtl" />\n',
            ),
          ];
      for (final (MarkdownBlockNode child, String opening) in presented) {
        final String html = github.render(<MarkdownBlockNode>[
          _exportDiv(
            scope: AlignedBlockScope.presentation,
            direction: HtmlDirection.rtl,
            child: child,
          ),
        ]);
        expect(html, startsWith(opening), reason: child.runtimeType.toString());
        expect('dir='.allMatches(html), hasLength(1));
        expect(html, isNot(contains('<div')));
      }
    });

    test('a presentation wrapper over display math or an alert writes its '
        'align and dir on the element the renderer writes for it', () {
      // Mutation: take the child's opening tag from the file view's element
      // table, which names a `p` for display math and a `blockquote` for an
      // alert.
      final List<MarkdownBlockNode> math = _resolvedOf(
        '<p dir="rtl" align="right">\$\$x\$\$</p>\n',
        const MarkdownOptions.github(),
      );
      expect(math.single, isA<AlignedBlockNode>());
      expect(
        rawAlignedChildren(math.single as AlignedBlockNode).single,
        isA<MathBlockNode>(),
      );
      expect(
        github.render(math),
        '<div align="right" dir="rtl" class="math math-display">'
        '\$\$\nx\n\$\$</div>\n',
      );
      final String alert = github.render(<MarkdownBlockNode>[
        _exportDiv(
          scope: AlignedBlockScope.presentation,
          alignment: TableAlignment.center,
          direction: HtmlDirection.rtl,
          child: createFrozenAlertNode(
            blockId: 'al',
            kind: AlertKind.note,
            title: 'Note',
            children: freezeFreshList(<MarkdownBlockNode>[_para('p', 'a')]),
            span: _bodySpan,
          ),
        ),
      ]);
      expect(
        alert,
        startsWith(
          '<div align="center" dir="rtl" class="markdown-alert '
          'markdown-alert-note">',
        ),
      );
      expect('dir='.allMatches(alert), hasLength(1));
    });

    test('a presentation wrapper whose child writes no opening tag of its '
        'own keeps its align and dir on a div around it', () {
      // Mutation: write the child's HTML alone when its opening tag is not
      // found.
      final MarkdownHtmlResult hooked = github.renderWithResult(
        _resolvedOf(
          '<p dir="rtl" align="right">\$\$x\$\$</p>\n',
          const MarkdownOptions.github(),
        ),
        render: MarkdownHtmlRenderOptions(
          mathHtml: (String latex, {required bool display}) =>
              '<span class="k">$latex</span>\n',
        ),
      );
      expect(
        hooked.html,
        '<div align="right" dir="rtl">\n<span class="k">x</span>\n</div>\n',
      );
    });

    test('a list item writes its own dir in every item form', () {
      // Mutation: the `li` writer ignores its home.
      for (final bool tight in <bool>[true, false]) {
        for (final bool? task in <bool?>[null, true]) {
          for (final bool empty in <bool>[false, true]) {
            final String html = github.render(<MarkdownBlockNode>[
              createFrozenListItemNode(
                blockId: 'li',
                taskState: task,
                children: empty
                    ? emptyFrozenBlockList
                    : freezeFreshList(<MarkdownBlockNode>[_para('p', 'a')]),
                span: _itemSpan,
                direction: HtmlDirection.rtl,
                tight: tight,
              ),
            ]);
            expect(
              html,
              startsWith('<li dir="rtl">'),
              reason: 'tight $tight task $task empty $empty',
            );
            expect('dir='.allMatches(html), hasLength(1));
          }
        }
      }
    });

    test('a heading group writes its align and dir on the heading', () {
      // Mutation: the container branch writes its blocks with no
      // attributes.
      final String html = github.render(<MarkdownBlockNode>[
        _exportDiv(
          scope: AlignedBlockScope.container,
          alignment: TableAlignment.center,
          direction: HtmlDirection.rtl,
          children: <MarkdownBlockNode>[
            createFrozenHeadingNode(
              blockId: 'h',
              level: 2,
              text: 't',
              children: freezeFreshList(<MarkdownInlineNode>[TextNode('t')]),
              isSetext: false,
              span: _bodySpan,
            ),
            _para('p', 'x'),
          ],
        ),
      ]);
      expect(html, '<h2 align="center" dir="rtl">t</h2>\n<p>x</p>\n');
    });

    test('a container scope whose first block is no heading writes a div '
        'that carries its align and dir', () {
      // Mutation: the container branch writes its blocks with no element
      // unless the first is a heading (red: the dir is lost).
      for (final (String source, String inner) in <(String, String)>[
        (
          '<ul dir="rtl">lead<li>a</li></ul>',
          'lead\n<ul>\n<li>a</li>\n</ul>\n',
        ),
        (
          '<dl dir="rtl">lead<dt>t</dt><dd>d</dd></dl>',
          'lead\n<dl>\n<dt>t</dt>\n<dd>d</dd>\n</dl>\n',
        ),
      ]) {
        final List<MarkdownBlockNode> blocks = _resolvedOf(
          source,
          const MarkdownOptions.github(),
        );
        expect(
          rawAlignedScope(blocks.single as AlignedBlockNode),
          AlignedBlockScope.container,
          reason: source,
        );
        expect(
          github.render(blocks),
          '<div dir="rtl">\n$inner</div>\n',
          reason: source,
        );
      }
      final List<MarkdownBlockNode> two = <MarkdownBlockNode>[
        _para('p', 'a'),
        _para('q', 'b'),
      ];
      expect(
        github.render(<MarkdownBlockNode>[
          _exportDiv(
            scope: AlignedBlockScope.container,
            direction: HtmlDirection.ltr,
            children: two,
          ),
        ]),
        '<div dir="ltr">\n<p>a</p>\n<p>b</p>\n</div>\n',
      );
      expect(
        github.render(<MarkdownBlockNode>[
          _exportDiv(
            scope: AlignedBlockScope.container,
            alignment: TableAlignment.right,
            children: two,
          ),
        ]),
        '<div align="right">\n<p>a</p>\n<p>b</p>\n</div>\n',
      );
      // A container with neither writes its blocks alone.
      expect(
        github.render(<MarkdownBlockNode>[
          _exportDiv(scope: AlignedBlockScope.container, children: two),
        ]),
        '<p>a</p>\n<p>b</p>\n',
      );
    });

    test('cells, rows, summaries, terms, definitions, figure captions and '
        'table captions write their own dir', () {
      // Mutations, one per site: drop the dir writer call of the pipe-table
      // cell, the placed cell, the pipe-table row, the placed row, the
      // summary, the term, the definition, the figure caption and the table
      // caption.
      final TableCellNode ltrCell = createHtmlTableCellNode(
        children: freezeFreshList(<MarkdownInlineNode>[TextNode('c')]),
        blocks: emptyFrozenBlockList,
        alignment: TableAlignment.none,
        span: _bodySpan,
        direction: HtmlDirection.ltr,
      );
      final TableCellNode blockCell = createHtmlTableCellNode(
        children: emptyFrozenInlineList,
        blocks: freezeFreshList(<MarkdownBlockNode>[_para('q', 'q')]),
        alignment: TableAlignment.none,
        span: _bodySpan,
        direction: HtmlDirection.rtl,
      );
      expect(
        github.render(<MarkdownBlockNode>[
          _exportTable(
            rows: <List<TableCellNode>>[
              <TableCellNode>[ltrCell],
            ],
          ),
        ]),
        contains('<td dir="ltr">c</td>'),
      );
      expect(
        github.render(<MarkdownBlockNode>[
          _exportTable(
            rows: <List<TableCellNode>>[
              <TableCellNode>[blockCell],
            ],
          ),
        ]),
        contains('<td dir="rtl">\n<p>q</p>\n</td>'),
      );
      // The innermost scope covering a row wins: rows 0 and 2 are rtl,
      // row 1 ltr.
      final Int32List nested = _scopes(<(int, int, HtmlDirection)>[
        (0, 3, HtmlDirection.rtl),
        (1, 1, HtmlDirection.ltr),
      ]);
      for (final bool rich in <bool>[false, true]) {
        final String firstOnly = github.render(<MarkdownBlockNode>[
          _exportTable(
            rowScopes: _scopes(<(int, int, HtmlDirection)>[
              (0, 1, HtmlDirection.rtl),
            ]),
            rich: rich,
          ),
        ]);
        expect(firstOnly, contains('<thead>\n<tr dir="rtl">\n'));
        expect('<tr dir='.allMatches(firstOnly), hasLength(1));
        final String inner = github.render(<MarkdownBlockNode>[
          _exportTable(
            rows: <List<TableCellNode>>[
              <TableCellNode>[_cell('a')],
              <TableCellNode>[
                if (rich)
                  createHtmlTableCellNode(
                    children: emptyFrozenInlineList,
                    blocks: freezeFreshList(<MarkdownBlockNode>[
                      _para('b', 'b'),
                    ]),
                    alignment: TableAlignment.none,
                    span: _bodySpan,
                    direction: HtmlDirection.none,
                  )
                else
                  _cell('b'),
              ],
            ],
            rowScopes: nested,
          ),
        ]);
        expect(
          RegExp('<tr[^>]*>').allMatches(inner).map((Match m) => m[0]),
          <String>['<tr dir="rtl">', '<tr dir="ltr">', '<tr dir="rtl">'],
          reason: 'rich $rich',
        );
      }
      // A table with no header row: its first body row is grid row 0.
      for (final bool rich in <bool>[false, true]) {
        final String headerless = github.render(<MarkdownBlockNode>[
          _exportTable(
            headers: <TableCellNode>[],
            rowScopes: _scopes(<(int, int, HtmlDirection)>[
              (0, 1, HtmlDirection.rtl),
            ]),
            rich: rich,
          ),
        ]);
        expect(
          RegExp('<tr[^>]*>').allMatches(headerless).map((Match m) => m[0]),
          <String>[if (!rich) '<tr>', '<tr dir="rtl">', '<tr>'],
          reason: 'rich $rich',
        );
        expect(headerless, contains('<tbody>\n<tr dir="rtl">\n'));
      }
      expect(
        github.render(<MarkdownBlockNode>[_details()]),
        contains('<summary dir="rtl">sum</summary>'),
      );
      final String dl = github.render(<MarkdownBlockNode>[
        _defList(
          scoped: false,
          groups: freezeFreshList(<DefinitionGroup>[_group()]),
        ),
      ]);
      expect(
        dl,
        '<dl>\n<dt dir="rtl">term</dt>\n<dd dir="ltr">one</dd>\n'
        '<dd>two</dd>\n</dl>\n',
      );
      expect(
        engineSet.render(<MarkdownBlockNode>[_figure()]),
        contains('<figcaption dir="rtl">cap</figcaption>'),
      );
      final String caption = engineSet.render(<MarkdownBlockNode>[
        _exportTable(
          captions: <List<MarkdownBlockNode>>[
            <MarkdownBlockNode>[
              _exportDiv(
                scope: AlignedBlockScope.container,
                direction: HtmlDirection.rtl,
                child: _para('cp', 'c'),
              ),
            ],
          ],
        ),
      ]);
      expect(caption, contains('<caption dir="rtl">c</caption>'));
      expect(caption, isNot(contains('<div')));
    });

    test(
      'inline scope tokens of an HTML block write as their sanitized tags',
      () {
        // Guard over the token writer. Mutation: skip the raw tokens whose
        // text starts with `<span dir`.
        final String html = engineSet.render(
          _resolvedOf('<p><bdi>x</bdi> <b dir="rtl">y</b></p>\n', _engineSet),
        );
        expect(html, contains('<bdi>x</bdi>'));
        expect(html, contains('<span dir="rtl"><strong>y</strong></span>'));
      },
    );

    test('a public aligned block with no alignment writes align="none" with '
        'resolveHtml off and no align with it on', () {
      // Mutation: gate `align` on the explicit-align bit in both modes.
      final AlignedBlockNode node = AlignedBlockNode(
        blockId: 'a',
        alignment: TableAlignment.none,
        children: <MarkdownBlockNode>[_para('p', 'x')],
      );
      expect(
        const HtmlRenderer().render(<MarkdownBlockNode>[node]),
        '<div align="none">\n<p>x</p>\n</div>\n',
      );
      expect(
        github.render(<MarkdownBlockNode>[node]),
        '<div>\n<p>x</p>\n</div>\n',
      );
    });

    test('the same nodes write no dir with resolveHtml off', () {
      // Mutation: drop the `resolveHtml` guard of the dir writer.
      const HtmlRenderer plain = HtmlRenderer();
      final List<MarkdownBlockNode> nodes = <MarkdownBlockNode>[
        _exportDiv(direction: HtmlDirection.rtl),
        _exportDiv(
          scope: AlignedBlockScope.presentation,
          direction: HtmlDirection.rtl,
        ),
        _exportList(
          items: <ListItemNode>[
            _item(taskState: null, direction: HtmlDirection.rtl),
          ],
        ),
        _exportTable(
          rows: <List<TableCellNode>>[
            <TableCellNode>[
              createHtmlTableCellNode(
                children: freezeFreshList(<MarkdownInlineNode>[TextNode('c')]),
                blocks: emptyFrozenBlockList,
                alignment: TableAlignment.none,
                span: _bodySpan,
                direction: HtmlDirection.ltr,
              ),
            ],
          ],
          rowScopes: _twoRowScopes,
        ),
        _details(),
        _defList(
          scoped: false,
          groups: freezeFreshList(<DefinitionGroup>[_group()]),
        ),
        _figure(),
      ];
      for (final MarkdownBlockNode node in nodes) {
        expect(
          plain.render(<MarkdownBlockNode>[node]),
          isNot(contains('dir=')),
          reason: node.runtimeType.toString(),
        );
      }
    });

    test('[difference: export-dir-auto] the file view marks blocks '
        'dir="auto" and the export writes none', () {
      // Mutation: write `dir="auto"` on every paragraph.
      final Set<String> marked = <String>{};
      for (final String name in <String>['rtl-dir-blocks', 'rtl-dir-author']) {
        final String expected = File(
          corpusPath('github/expected/$name.html'),
        ).readAsStringSync();
        for (final Match m in RegExp(
          r'<([a-z0-9]+)\b[^>]*\bdir="auto"',
        ).allMatches(expected)) {
          marked.add(m[1]!);
        }
        final String html = _engine
            .parse(
              File(corpusPath('github/inputs/$name.md')).readAsStringSync(),
              options: const MarkdownOptions.github(),
            )
            .toHtml();
        expect(html, isNot(contains('dir="auto"')), reason: name);
      }
      expect(marked, containsAll(<String>['p', 'ol', 'ul', 'h2', 'div']));
    });
  });
}
