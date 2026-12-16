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

// The direction values an HTML `dir` attribute gives, the one reading of an
// `align` value, and the packed fields that hold a direction on list items,
// aligned blocks, figures, disclosure blocks, definition groups, definition
// lists and HTML tables. Nothing writes a direction from a parse here,
// so every node below is built by hand through the package-internal
// creators, and every rebuild function is checked to carry the bits.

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
      // the converter's one wrapper for an element's own align (a heading,
      // a paragraph and a div reach it) or either fold of a `<div align>`
      // around Markdown blocks leaves the bit off.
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
            ('<h1 align="center">x</h1>\n', resolve),
            ('<p align="center">x</p>\n', resolve),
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
          fallbackPlainText: 'Inner',
          hasHeadings: true,
          headingBindings: const <({HtmlElement element, List<int> path})>[],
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
    /// With [heading], the paragraph is a heading with no slug, so a slug
    /// walk rebuilds the group, the disclosure block and the list.
    DefinitionListNode dlTree({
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
          fallbackPlainText: 'Inner',
          hasHeadings: true,
          headingBindings: const <({HtmlElement element, List<int> path})>[],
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
          dlTree(heading: true, text: 'Carried'),
        ]),
        fallbackPlainText: 'Carried',
        hasHeadings: true,
        headingBindings: const <({HtmlElement element, List<int> path})>[],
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
}
