import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/ast.dart';
import 'package:markdown_engine/src/ast_walkers.dart'
    show recomputeSlugsAndOutline;
import 'package:markdown_engine/src/block_direction.dart';
import 'package:markdown_engine/src/html_block_parser.dart'
    show ResolvedHtmlFragment, parseHtmlBlockFragment;
import 'package:markdown_engine/src/reconcile.dart' show pairSingleWindowBlock;
import 'package:test/test.dart';

// The direction values an HTML `dir` attribute gives, the one reading of an
// `align` value, and the packed fields that hold a direction on list items,
// aligned blocks and figures. Nothing writes a direction from a parse here,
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
        isNull,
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
  });
}
