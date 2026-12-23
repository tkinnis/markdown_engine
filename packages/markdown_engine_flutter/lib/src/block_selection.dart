import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data' show Int32List;

import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:markdown_engine/markdown_engine.dart';
// ignore: implementation_imports
import 'package:markdown_engine/src/ast.dart'
    show rawTableCellBlocks, tableHoldsBlocks;
// ignore: implementation_imports
import 'package:markdown_engine/src/drawn_inline.dart' show AtomKind;
// ignore: implementation_imports
import 'package:markdown_engine/src/html_block_parser.dart'
    show ResolvedHtmlFragment;
// ignore: implementation_imports
import 'package:markdown_engine/src/rendered_text.dart'
    show renderedAtomsOf, renderedCopyText;

import 'block_renderer.dart';
import 'delegates.dart';
import 'fast_text.dart';
import 'flow_transparent.dart' show MarkdownFlowTransparent;
import 'render_options.dart';
import 'rendered_alignment.dart';

/// What a block's selection container needs to copy rendered text: the
/// block's id, a provider of its rendered text (with the atoms it records),
/// and how a selection inside it maps to that text.
///
/// An `atomic` block copies the whole rendered text from any non-empty
/// selection. A `wholeOnMiss` block copies the aligned slice when its leaves
/// can be placed in the rendered text and the whole rendered text otherwise.
/// Every copy leaves out the quotation marks a `<q>` draws
/// ([renderedCopyText]).
typedef MarkdownCopyBinding = ({
  String blockId,
  MarkdownRenderedText Function() renderedText,
  bool atomic,
  bool wholeOnMiss,
});

/// The copy of a whole block whose rendered text is [rendered] when
/// `copyTextStyle` is rendered: the text without the quotation marks a `<q>`
/// draws ([renderedCopyText]).
String renderedBlockCopy(MarkdownRenderedText rendered) =>
    renderedCopyText(rendered.text, renderedAtomsOf(rendered));

/// The copy binding for [block] when `copyTextStyle` is rendered.
///
/// A shown frontmatter card is atomic: its drawn text (badge, rows, chips) is
/// not a slice of its rendered text. An alert, definition list or footnote
/// section drawn by a consumer builder is `wholeOnMiss`:
/// the builder's subtree is unknown, so its leaves may not be placeable.
MarkdownCopyBinding markdownCopyBindingFor(
  MarkdownBlockNode block,
  MarkdownRenderedText Function() renderedText,
  MarkdownBuilderDelegates delegates,
) => (
  blockId: block.blockId,
  renderedText: renderedText,
  atomic: block is FrontmatterNode,
  wholeOnMiss:
      (block is AlertNode && delegates.alertBuilder != null) ||
      (block is DefinitionListNode &&
          delegates.definitionListBuilder != null) ||
      (block is FootnoteSectionNode &&
          delegates.footnoteSectionBuilder != null),
);

/// Returns whether [block] can register two or more [Selectable]s, or invokes
/// a consumer widget builder whose subtree is unknown, and so mounts under its
/// own [SelectionContainer].
///
/// A block that answers `false` registers at most one [Selectable] with the
/// enclosing registrar, so it needs no container of its own. An alert with an
/// [MarkdownBuilderDelegates.alertBuilder] always needs one, and so does an
/// alert with a title and any body, since its title is a text leaf of its own.
///
/// A block that holds state has one whatever it draws, so the part of it that
/// stays keeps its state as text joins or leaves: a container that nests
/// deeply keeps its scroll offset, and a details block its open state.
bool blockNeedsOwnSelectionContainer(
  MarkdownBlockNode block,
  MarkdownBuilderDelegates delegates, {
  required bool showFrontmatter,
  MarkdownOptions? fallbackOptions,
}) {
  if (containerNestsDeeply(block, fallbackOptions: fallbackOptions)) {
    return true;
  }
  return switch (block) {
    FrontmatterNode() => showFrontmatter,
    ThematicBreakNode() => false,
    HeadingNode() => false,
    ParagraphNode() =>
      delegates.hasImageBuilder && _isStandaloneMediaParagraph(block),
    CodeBlockNode() =>
      delegates.diagramBuilder != null || delegates.codeBlockBuilder != null,
    MathBlockNode() => delegates.mathBlockBuilder != null,
    BlockQuoteNode() => _blockListNeedsContainer(
      block.children,
      delegates,
      showFrontmatter,
      fallbackOptions: fallbackOptions,
    ),
    AlertNode() =>
      delegates.alertBuilder != null ||
          (block.title.isEmpty
              ? _blockListNeedsContainer(
                  block.children,
                  delegates,
                  showFrontmatter,
                  fallbackOptions: fallbackOptions,
                )
              : block.children.isNotEmpty),
    ListNode() =>
      block.items.length > 1 ||
          (block.items.length == 1 &&
              blockNeedsOwnSelectionContainer(
                block.items.first,
                delegates,
                showFrontmatter: showFrontmatter,
                fallbackOptions: fallbackOptions,
              )),
    ListItemNode() => _blockListNeedsContainer(
      block.children,
      delegates,
      showFrontmatter,
      fallbackOptions: fallbackOptions,
    ),
    TableNode() => _tableNeedsContainer(
      block,
      delegates,
      showFrontmatter,
      fallbackOptions: fallbackOptions,
    ),
    DetailsBlockNode() => true,
    AlignedBlockNode() => _blockListNeedsContainer(
      block.children,
      delegates,
      showFrontmatter,
      fallbackOptions: fallbackOptions,
    ),
    FigureBlockNode() => _figureNeedsContainer(
      block,
      delegates,
      showFrontmatter,
      fallbackOptions: fallbackOptions,
    ),
    DefinitionListNode() => block.groups.isNotEmpty,
    FootnoteSectionNode() => block.definitions.isNotEmpty,
    FootnoteDefinitionNode() => true,
    HtmlBlockNode() => _htmlNeedsContainer(
      block,
      delegates,
      showFrontmatter,
      fallbackOptions: fallbackOptions,
    ),
  };
}

/// The rule that decides whether a block mounts under its own
/// [SelectionContainer].
typedef MarkdownSelectionContainerRule = bool Function(
  MarkdownBlockNode block,
  MarkdownBuilderDelegates delegates, {
  required bool showFrontmatter,
  MarkdownOptions? fallbackOptions,
});

/// Returns whether [block] mounts under its own [SelectionContainer] when
/// `copyTextStyle` is rendered: every block that registers a [Selectable]
/// does, so its copy can be composed from its rendered text.
bool blockNeedsRenderedCopyContainer(
  MarkdownBlockNode block,
  MarkdownBuilderDelegates delegates, {
  required bool showFrontmatter,
  MarkdownOptions? fallbackOptions,
}) => !_blockRegistersNothing(block, delegates, showFrontmatter);

/// The container rule for [options], chosen once per options change.
MarkdownSelectionContainerRule selectionContainerRuleFor(
  MarkdownRenderOptions options,
) => options.copyTextStyle == MarkdownTextStyle.rendered
    ? blockNeedsRenderedCopyContainer
    : blockNeedsOwnSelectionContainer;

int _addRowCells(int sum, List<TableCellNode> row) => sum + row.length;

bool _isStandaloneMediaParagraph(ParagraphNode block) =>
    block.children.length == 1 &&
    (block.children.first is ImageNode ||
        block.children.first is PictureInlineNode);

/// Whether [block] registers no [Selectable] at all.
bool _blockRegistersNothing(
  MarkdownBlockNode block,
  MarkdownBuilderDelegates delegates,
  bool showFrontmatter,
) {
  return switch (block) {
    ThematicBreakNode() => true,
    FrontmatterNode() => !showFrontmatter,
    ParagraphNode() =>
      !delegates.hasImageBuilder && _isStandaloneMediaParagraph(block),
    _ => false,
  };
}

bool _blockListNeedsContainer(
  List<MarkdownBlockNode> children,
  MarkdownBuilderDelegates delegates,
  bool showFrontmatter, {
  MarkdownOptions? fallbackOptions,
}) {
  MarkdownBlockNode? only;
  for (final MarkdownBlockNode child in children) {
    if (_blockRegistersNothing(child, delegates, showFrontmatter)) {
      continue;
    }
    if (only != null) {
      return true;
    }
    only = child;
  }
  return only != null &&
      blockNeedsOwnSelectionContainer(
        only,
        delegates,
        showFrontmatter: showFrontmatter,
        fallbackOptions: fallbackOptions,
      );
}

bool _figureNeedsContainer(
  FigureBlockNode block,
  MarkdownBuilderDelegates delegates,
  bool showFrontmatter, {
  MarkdownOptions? fallbackOptions,
}) {
  int selectables =
      block.captionInlines.isNotEmpty || (block.caption?.isNotEmpty ?? false)
      ? 1
      : 0;
  for (final MarkdownBlockNode child in block.children) {
    if (_blockRegistersNothing(child, delegates, showFrontmatter)) {
      continue;
    }
    if (blockNeedsOwnSelectionContainer(
          child,
          delegates,
          showFrontmatter: showFrontmatter,
          fallbackOptions: fallbackOptions,
        ) ||
        ++selectables > 1) {
      return true;
    }
  }
  return false;
}

bool _tableNeedsContainer(
  TableNode block,
  MarkdownBuilderDelegates delegates,
  bool showFrontmatter, {
  MarkdownOptions? fallbackOptions,
}) {
  final int cellCount =
      block.headers.length + block.rows.fold<int>(0, _addRowCells);
  if (cellCount >= 2) {
    return true;
  }
  if (block.captions.isEmpty) {
    if (cellCount == 1 && tableHoldsBlocks(block)) {
      final TableCellNode singleCell = block.headers.isNotEmpty
          ? block.headers.single
          : block.rows
                .firstWhere((List<TableCellNode> r) => r.isNotEmpty)
                .single;
      final List<MarkdownBlockNode> cellBlocks = rawTableCellBlocks(singleCell);
      if (cellBlocks.isNotEmpty) {
        return _blockListNeedsContainer(
          cellBlocks,
          delegates,
          showFrontmatter,
          fallbackOptions: fallbackOptions,
        );
      }
    }
    return false;
  }
  if (cellCount > 0 || block.captions.length > 1) {
    return true;
  }
  return _blockListNeedsContainer(
    block.captions.single,
    delegates,
    showFrontmatter,
    fallbackOptions: fallbackOptions,
  );
}

bool _htmlNeedsContainer(
  HtmlBlockNode block,
  MarkdownBuilderDelegates delegates,
  bool showFrontmatter, {
  MarkdownOptions? fallbackOptions,
}) {
  final ResolvedHtmlFragment fragment = resolveHtmlBlockForRender(
    block,
    fallbackOptions: fallbackOptions,
  );
  return _blockListNeedsContainer(
    fragment.blocks,
    delegates,
    showFrontmatter,
    fallbackOptions: fallbackOptions,
  );
}

/// [StaticSelectionContainerDelegate] grouping every [Selectable] of one
/// top-level block behind a single registration in the enclosing registrar.
///
/// Adding or editing a leaf inside the block re-sorts only this block's
/// selectables; the enclosing registrar sees one [Selectable] per block no
/// matter how many leaves the block holds.
final class MarkdownBlockSelectionContainerDelegate
    extends StaticSelectionContainerDelegate {
  _RenderBlockSelectionBox? _box;
  bool _disposed = false;
  bool _reannouncing = false;
  bool _needsReorderAfterLayout = false;
  bool _pendingSelectAll = false;
  bool _needsSyncAfterLayout = false;
  bool _postFrameFlushScheduled = false;
  int _registeredCount = 0;
  int _nextRegistrationOrder = 0;
  Map<Selectable, int>? _registrationOrder;
  Map<Selectable, Rect>? _cachedOrderRects;
  MarkdownBlockRenderContext? _cachedBaseContext;
  MarkdownBlockRenderContext? _cachedDerivedContext;

  /// Whether [dispose] has run.
  bool get isDisposed => _disposed;

  /// Set when `copyTextStyle` is rendered: the block's id and a provider of
  /// its rendered text, from which [getSelectedContent] composes the copy.
  MarkdownCopyBinding? copyBinding;

  /// The text leaves under this delegate in order, each with the selectable
  /// that selects it and the leaves its placeholders draw, or `null` when a
  /// selectable of another kind is registered, whose text this delegate
  /// cannot map.
  List<_CopyLeaf>? _flattenLeaves() {
    final List<_CopyLeaf> out = <_CopyLeaf>[];
    for (final Selectable s in selectables) {
      final List<_CopyLeaf>? leaves = _copyLeavesOf(s);
      if (leaves == null) {
        return null;
      }
      out.addAll(leaves);
    }
    return out;
  }

  /// The text leaves [selectable] selects: its own leaf, with the leaves each
  /// placeholder of a paragraph host (a rich paragraph or a flow text)
  /// draws, or the leaves of a nested block container; `null` for a
  /// selectable of another kind.
  ///
  /// A placeholder's leaves are the nested selectables the paragraph assigns
  /// to it ([placeholderSelectablesOf]); a placeholder that draws a
  /// selectable of another kind has none, so its text is the placeholder's
  /// whole run.
  static List<_CopyLeaf>? _copyLeavesOf(Selectable selectable) {
    final MarkdownTextLeaf? leaf = markdownTextLeafOf(selectable);
    if (leaf != null) {
      final List<MarkdownPlaceholderSelectables>? placeholders =
          placeholderSelectablesOf(selectable);
      return <_CopyLeaf>[
        _CopyLeaf(leaf, selectable, <_CopySlot>[
          for (final MarkdownPlaceholderSelectables p
              in placeholders ?? const <MarkdownPlaceholderSelectables>[])
            _slotOf(p),
        ]),
      ];
    }
    if (selectable case final State state) {
      final Widget widget = state.widget;
      if (widget is SelectionContainer &&
          widget.delegate is MarkdownBlockSelectionContainerDelegate) {
        return (widget.delegate! as MarkdownBlockSelectionContainerDelegate)
            ._flattenLeaves();
      }
    }
    return null;
  }

  static _CopySlot _slotOf(MarkdownPlaceholderSelectables placeholder) {
    final Element? child = placeholder.child;
    final AtomKind kind = child == null
        ? AtomKind.none
        : atomKindOfPlaceholder(child);
    final List<_CopyLeaf> leaves = <_CopyLeaf>[];
    for (final Selectable s in placeholder.selectables) {
      final List<_CopyLeaf>? nested = _copyLeavesOf(s);
      if (nested == null) {
        return (kind: kind, leaves: const <_CopyLeaf>[]);
      }
      leaves.addAll(nested);
    }
    return (kind: kind, leaves: leaves);
  }

  @override
  SelectedContent? getSelectedContent() {
    final MarkdownCopyBinding? binding = copyBinding;
    if (binding == null) {
      return super.getSelectedContent();
    }
    if (binding.atomic) {
      final SelectedContent? own = super.getSelectedContent();
      return own == null || own.plainText.isEmpty
          ? own
          : SelectedContent(
              plainText: renderedBlockCopy(binding.renderedText()),
            );
    }
    final MarkdownRenderedText rendered = binding.renderedText();
    final String? text = _renderedSelection(rendered);
    if (text != null) {
      return SelectedContent(plainText: text);
    }
    final SelectedContent? own = super.getSelectedContent();
    return binding.wholeOnMiss && own != null && own.plainText.isNotEmpty
        ? SelectedContent(plainText: renderedBlockCopy(rendered))
        : own;
  }

  /// The copy of the slice of [rendered], the block's rendered text, that
  /// this delegate's selection covers, or `null` when it cannot be placed.
  ///
  /// Each leaf's selection is read in its content offsets: a paragraph
  /// host's (a rich paragraph's or a flow text's) through
  /// [selectedBaseRangeOf], any other leaf's through its selectable. The
  /// leaves are placed in the rendered text with the leaves their
  /// placeholders draw ([placeNestedPieces], with the block's recorded
  /// atoms), so an edge inside a nested leaf maps to that leaf's own
  /// rendered offset; with no nested leaf, or when the nested placement
  /// fails, they are placed flat ([alignLeavesToRenderedText]), and an edge
  /// inside a placeholder maps to the start or end of its run. The copy
  /// leaves out the quotation marks a `<q>` draws ([renderedCopyText]).
  String? _renderedSelection(MarkdownRenderedText rendered) {
    final List<_CopyLeaf>? leaves = _flattenLeaves();
    if (leaves == null || leaves.isEmpty) {
      return null;
    }
    final String text = rendered.text;
    final Int32List atoms = renderedAtomsOf(rendered);
    final List<PlacedPiece?>? placed =
        leaves.any((_CopyLeaf l) => l.holdsNestedLeaf)
        ? placeNestedPieces(
            text,
            0,
            text.length,
            <LeafPiece>[for (final _CopyLeaf l in leaves) l.piece],
            const <GraphicAnchor>[],
            atoms: atoms,
          )
        : null;
    final RenderedAlignment? alignment;
    if (placed == null || placed.contains(null)) {
      alignment = alignLeavesToRenderedText(
        text,
        <String>[for (final _CopyLeaf l in leaves) l.leaf.leafText],
        placeholderOffsets: <List<int>?>[
          for (final _CopyLeaf l in leaves) l.leaf.leafPlaceholders,
        ],
      );
      if (alignment == null) {
        return null;
      }
    } else {
      alignment = null;
    }
    int? start;
    int? end;
    for (int i = 0; i < leaves.length; i++) {
      final _CopyLeaf leaf = leaves[i];
      final PlacedPiece? piece = alignment == null ? placed![i] : null;
      final _Edges? edges = _edgesOf(
        leaf,
        (int offset, {required bool isEnd}) => piece != null
            ? piece.toRendered(offset, isEnd: isEnd)
            : alignment!.toRendered(i, offset, isEnd: isEnd),
        piece?.perPlaceholder,
        startsBlock: i == 0 ? 0 : null,
        endsBlock: i == leaves.length - 1 ? text.length : null,
      );
      if (edges == null) {
        return null;
      }
      final (int? from, int? to) = edges;
      if (from != null) {
        start = start == null ? from : math.min(start, from);
      }
      if (to != null) {
        end = end == null ? to : math.max(end, to);
      }
    }
    if (start == null || end == null || end <= start) {
      return null;
    }
    return renderedCopyText(text, atoms, start: start, end: end);
  }

  /// The rendered offsets of the start and end of [leaf]'s selection and of
  /// the selections of the leaves its placeholders draw, each `null` when
  /// nothing there is selected, or `null` when a selection lies outside its
  /// leaf's text.
  ///
  /// [toRendered] maps a content offset of [leaf] to a rendered offset, and
  /// [perPlaceholder] gives the placement of each placeholder's leaves, or
  /// is `null` when they are not placed. An edge of [leaf]'s own selection
  /// at a placeholder whose placed leaves hold a selection is left to those
  /// leaves, so a selection that starts or ends inside a nested leaf maps to
  /// that leaf's own offset. [startsBlock] and [endsBlock], when set, are
  /// the rendered offsets a selection from the start or to the end of
  /// [leaf]'s text maps to.
  static _Edges? _edgesOf(
    _CopyLeaf leaf,
    int Function(int offset, {required bool isEnd}) toRendered,
    List<List<PlacedPiece>?>? perPlaceholder, {
    int? startsBlock,
    int? endsBlock,
  }) {
    int? start;
    int? end;
    final List<int>? nestedStart = perPlaceholder == null
        ? null
        : List<int>.filled(perPlaceholder.length, -1);
    final List<int>? nestedEnd = perPlaceholder == null
        ? null
        : List<int>.filled(perPlaceholder.length, -1);
    for (int k = 0; k < (perPlaceholder?.length ?? 0); k++) {
      final List<PlacedPiece>? pieces = perPlaceholder![k];
      if (pieces == null || k >= leaf.slots.length) {
        continue;
      }
      final List<_CopyLeaf> nested = leaf.slots[k].leaves;
      if (pieces.length != nested.length) {
        continue;
      }
      for (int j = 0; j < nested.length; j++) {
        final PlacedPiece piece = pieces[j];
        final _Edges? edges = _edgesOf(
          nested[j],
          piece.toRendered,
          piece.perPlaceholder,
        );
        if (edges == null) {
          return null;
        }
        final (int? from, int? to) = edges;
        if (from != null) {
          nestedStart![k] = nestedStart[k] < 0
              ? from
              : math.min(nestedStart[k], from);
          start = start == null ? from : math.min(start, from);
        }
        if (to != null) {
          nestedEnd![k] = math.max(nestedEnd[k], to);
          end = end == null ? to : math.max(end, to);
        }
      }
    }
    final (int, int)? range = leaf.selectedRange();
    if (range == null) {
      return (start, end);
    }
    final (int lo, int hi) = range;
    final String text = leaf.leaf.leafText;
    if (hi > text.length) {
      return null;
    }
    final List<int> placeholders = leaf.leaf.leafPlaceholders;
    final int startAt = placeholders.indexOf(lo);
    final int endAt = placeholders.indexOf(hi - 1);
    if (startAt < 0 || nestedStart == null || nestedStart[startAt] < 0) {
      final int from = startsBlock != null && lo == 0
          ? startsBlock
          : toRendered(lo, isEnd: false);
      start = start == null ? from : math.min(start, from);
    }
    if (endAt < 0 || nestedEnd == null || nestedEnd[endAt] < 0) {
      final int to = endsBlock != null && hi == text.length
          ? endsBlock
          : toRendered(hi, isEnd: true);
      end = end == null ? to : math.max(end, to);
    }
    return (start, end);
  }

  /// Returns [base] with its selection registrar replaced by this delegate, so
  /// leaves built outside this block's [SelectionContainer] register here.
  ///
  /// The derived context is cached while [base] stays equal.
  MarkdownBlockRenderContext deriveRenderContext(
    MarkdownBlockRenderContext base,
  ) {
    final MarkdownBlockRenderContext? cachedBase = _cachedBaseContext;
    if (cachedBase != null &&
        (identical(cachedBase, base) || cachedBase == base)) {
      return _cachedDerivedContext!;
    }
    _cachedBaseContext = base;
    return _cachedDerivedContext = base.withSelectionRegistrar(this);
  }

  @override
  bool get hasSize {
    final _RenderBlockSelectionBox? box = _box;
    return !_disposed && box != null && box.attached && box.hasSize;
  }

  @override
  Size get containerSize => hasSize ? _box!.size : Size.zero;

  void _resetDetachedSelectionState() {
    clearInternalSelectionState();
    currentSelectionStartIndex = -1;
    currentSelectionEndIndex = -1;
    _pendingSelectAll = false;
    _needsSyncAfterLayout = false;
    _needsReorderAfterLayout = false;
    _cachedOrderRects?.clear();
  }

  @override
  void add(Selectable selectable) {
    if (_disposed) {
      return;
    }
    (_registrationOrder ??= Map<Selectable, int>.identity())[selectable] =
        _nextRegistrationOrder++;
    _registeredCount += 1;
    super.add(selectable);
  }

  @override
  void remove(Selectable selectable) {
    if (_disposed) {
      return;
    }
    if (_registeredCount > 0) {
      _registeredCount -= 1;
    }
    _registrationOrder?.remove(selectable);
    _cachedOrderRects?.remove(selectable);
    super.remove(selectable);
    if (_registeredCount == 0) {
      _resetDetachedSelectionState();
      if (value.hasContent) {
        layoutDidChange();
      }
    }
  }

  /// Leaves and rejoins the enclosing registrar without unmounting the block,
  /// so the enclosing registrar re-sorts this block at its current position.
  void reannounceToParent() {
    if (_disposed || !hasSize || _registeredCount == 0) {
      return;
    }
    _reannouncing = true;
    layoutDidChange();
    _reannouncing = false;
    layoutDidChange();
  }

  @override
  SelectionGeometry getSelectionGeometry() {
    if (_disposed || _reannouncing || !hasSize) {
      return const SelectionGeometry(
        status: SelectionStatus.none,
        hasContent: false,
      );
    }
    final SelectionGeometry computed = super.getSelectionGeometry();
    if (!computed.hasContent && _registeredCount > 0) {
      return const SelectionGeometry(
        status: SelectionStatus.none,
        hasContent: true,
      );
    }
    return computed;
  }

  int _compareByRegistrationOrder(Selectable a, Selectable b) {
    if (identical(a, b)) {
      return 0;
    }
    final Map<Selectable, int>? order = _registrationOrder;
    return (order?[a] ?? 0).compareTo(order?[b] ?? 0);
  }

  Rect? _screenRectFor(Selectable s) {
    final Rect? cached = _cachedOrderRects?[s];
    if (cached != null) {
      return cached;
    }
    if (!isSelectableLayoutReady(s)) {
      return null;
    }
    final List<Rect> boxes = s.boundingBoxes;
    final Rect local;
    if (boxes.isEmpty) {
      local = Offset.zero & s.size;
    } else {
      Rect union = boxes.first;
      for (int i = 1; i < boxes.length; i++) {
        union = union.expandToInclude(boxes[i]);
      }
      local = union;
    }
    final Rect transformed = MatrixUtils.transformRect(
      s.getTransformTo(null),
      local,
    );
    if (!transformed.isFinite) {
      return null;
    }
    return (_cachedOrderRects ??= Map<Selectable, Rect>.identity())[s] =
        transformed;
  }

  @override
  Comparator<Selectable> get compareOrder => _compareCachedOrder;

  /// Orders every selectable whose layout is not ready before every ready one
  /// (by registration order among themselves), so the comparison stays a
  /// strict weak ordering while some leaves are still dirty.
  int _compareCachedOrder(Selectable a, Selectable b) {
    if (identical(a, b)) {
      return 0;
    }
    final Rect? rectA = _screenRectFor(a);
    final Rect? rectB = _screenRectFor(b);
    if (rectA == null || rectB == null) {
      _needsReorderAfterLayout = true;
      if (hasSize) {
        _schedulePostFrameFlush();
      }
      if (rectA == null && rectB == null) {
        return _compareByRegistrationOrder(a, b);
      }
      return rectA == null ? -1 : 1;
    }
    final int order = compareScreenOrderRects(rectA, rectB);
    return order != 0 ? order : _compareByRegistrationOrder(a, b);
  }

  @override
  SelectionResult handleSelectAll(SelectAllSelectionEvent event) {
    final bool hasUnready =
        _registeredCount > selectables.length ||
        selectables.any((Selectable s) => !isSelectableLayoutReady(s));
    if (!hasUnready) {
      _pendingSelectAll = false;
      return super.handleSelectAll(event);
    }
    _pendingSelectAll = true;
    for (final Selectable s in selectables) {
      if (isSelectableLayoutReady(s)) {
        dispatchSelectionEventToChild(s, event);
      }
    }
    currentSelectionStartIndex = selectables.isEmpty ? -1 : 0;
    currentSelectionEndIndex = selectables.isEmpty
        ? -1
        : selectables.length - 1;
    didReceiveSelectionBoundaryEvents();
    if (hasSize) {
      _schedulePostFrameFlush();
    }
    layoutDidChange();
    return SelectionResult.none;
  }

  @override
  void didChangeSelectables() {
    if (_disposed) {
      return;
    }
    _cachedOrderRects?.clear();
    if (_needsReorderAfterLayout) {
      _resortIfNeeded();
    }
    if (_pendingSelectAll &&
        selectables.isNotEmpty &&
        _registeredCount == selectables.length &&
        selectables.every(isSelectableLayoutReady)) {
      _pendingSelectAll = false;
      super.handleSelectAll(const SelectAllSelectionEvent());
    }
    super.didChangeSelectables();
  }

  @override
  void ensureChildUpdated(Selectable selectable) {
    if (!isSelectableLayoutReady(selectable)) {
      _needsSyncAfterLayout = true;
      if (hasSize) {
        _schedulePostFrameFlush();
      }
      return;
    }
    super.ensureChildUpdated(selectable);
  }

  @override
  SelectionResult dispatchSelectionEventToChild(
    Selectable selectable,
    SelectionEvent event,
  ) {
    if (event is! ClearSelectionEvent && !isSelectableLayoutReady(selectable)) {
      _needsSyncAfterLayout = true;
      if (hasSize) {
        _schedulePostFrameFlush();
      }
      return event is DirectionallyExtendSelectionEvent ||
              event is GranularlyExtendSelectionEvent
          ? SelectionResult.end
          : SelectionResult.none;
    }
    return super.dispatchSelectionEventToChild(selectable, event);
  }

  @override
  SelectionResult dispatchSelectionEvent(SelectionEvent event) {
    if (_disposed) {
      return SelectionResult.none;
    }
    if (event is ClearSelectionEvent) {
      _pendingSelectAll = false;
      _needsSyncAfterLayout = false;
    } else if (event is! SelectAllSelectionEvent) {
      _pendingSelectAll = false;
    }
    _cachedOrderRects?.clear();
    try {
      return super.dispatchSelectionEvent(event);
    } finally {
      _cachedOrderRects?.clear();
    }
  }

  void _handleBoxDidLayout() {
    if (_disposed || _reannouncing) {
      return;
    }
    if (_registeredCount > 0 && !value.hasContent && hasSize) {
      layoutDidChange();
    }
    if (_needsReorderAfterLayout ||
        _pendingSelectAll ||
        _needsSyncAfterLayout) {
      _schedulePostFrameFlush();
    }
  }

  void _schedulePostFrameFlush() {
    if (_postFrameFlushScheduled || _disposed) {
      return;
    }
    _postFrameFlushScheduled = true;
    SchedulerBinding.instance.addPostFrameCallback((Duration _) {
      _postFrameFlushScheduled = false;
      if (_disposed) {
        return;
      }
      _flushDeferredUpdatesAfterLayout();
    });
  }

  void _flushDeferredUpdatesAfterLayout() {
    _cachedOrderRects?.clear();
    if (_needsReorderAfterLayout) {
      _resortIfNeeded();
    }
    if (!selectables.every(isSelectableLayoutReady)) {
      if (hasSize) {
        _schedulePostFrameFlush();
      }
      return;
    }
    final bool runSelectAll = _pendingSelectAll;
    _pendingSelectAll = false;
    final bool runSync = _needsSyncAfterLayout;
    _needsSyncAfterLayout = false;
    if (runSelectAll) {
      if (selectables.isNotEmpty) {
        super.handleSelectAll(const SelectAllSelectionEvent());
      }
    } else if (runSync) {
      super.didChangeSelectables();
    }
    _cachedOrderRects?.clear();
    layoutDidChange();
  }

  void _resortIfNeeded() {
    if (!selectables.every(isSelectableLayoutReady)) {
      return;
    }
    _needsReorderAfterLayout = false;
    if (selectables.length < 2) {
      return;
    }
    final Selectable? startSel =
        currentSelectionStartIndex >= 0 &&
            currentSelectionStartIndex < selectables.length
        ? selectables[currentSelectionStartIndex]
        : null;
    final Selectable? endSel =
        currentSelectionEndIndex >= 0 &&
            currentSelectionEndIndex < selectables.length
        ? selectables[currentSelectionEndIndex]
        : null;
    selectables.sort(compareOrder);
    if (startSel != null) {
      currentSelectionStartIndex = selectables.indexOf(startSel);
    }
    if (endSel != null) {
      currentSelectionEndIndex = selectables.indexOf(endSel);
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _box = null;
    _registeredCount = 0;
    _registrationOrder?.clear();
    _cachedOrderRects?.clear();
    _cachedBaseContext = null;
    _cachedDerivedContext = null;
    super.dispose();
  }
}

/// Mounts [child] under a [SelectionContainer] driven by [delegate] and tells
/// the delegate when its box is laid out.
///
/// Changing [selectionEpoch] makes the block leave and rejoin its enclosing
/// registrar without remounting [child], so the registrar re-sorts the block
/// at its current screen position.
final class MarkdownBlockSelectionHost extends SingleChildRenderObjectWidget {
  /// Creates a [MarkdownBlockSelectionHost].
  MarkdownBlockSelectionHost({
    super.key,
    required this.delegate,
    this.selectionEpoch = 0,
    required Widget child,
  }) : super(
         child: SelectionContainer(delegate: delegate, child: child),
       );

  /// Delegate collecting the block's selectables.
  final MarkdownBlockSelectionContainerDelegate delegate;

  /// Reorder generation of the block among its mounted siblings.
  final int selectionEpoch;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderBlockSelectionBox(delegate, selectionEpoch);

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) {
    (renderObject as _RenderBlockSelectionBox).updateBinding(
      delegate,
      selectionEpoch,
    );
  }
}

final class _RenderBlockSelectionBox extends RenderProxyBox
    implements MarkdownFlowTransparent {
  _RenderBlockSelectionBox(this._delegate, this._selectionEpoch) {
    _delegate._box = this;
  }

  MarkdownBlockSelectionContainerDelegate _delegate;
  int _selectionEpoch;

  void updateBinding(
    MarkdownBlockSelectionContainerDelegate nextDelegate,
    int nextEpoch,
  ) {
    if (!identical(_delegate, nextDelegate)) {
      if (identical(_delegate._box, this)) {
        _delegate._box = null;
      }
      _delegate = nextDelegate;
      _delegate._box = this;
      _selectionEpoch = nextEpoch;
      return;
    }
    if (_selectionEpoch != nextEpoch) {
      _selectionEpoch = nextEpoch;
      _delegate.reannounceToParent();
    }
  }

  @override
  void detach() {
    if (identical(_delegate._box, this)) {
      _delegate._box = null;
    }
    super.detach();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _delegate._box = this;
  }

  @override
  void performLayout() {
    super.performLayout();
    _delegate._handleBoxDidLayout();
  }
}

/// Retires [MarkdownBlockSelectionContainerDelegate]s whose block left the
/// document, disposing them after the frame so the block's still-mounted
/// [SelectionContainer] never reaches a disposed delegate.
///
/// A delegate whose `blockId` returns before the post-frame flush is revived
/// with [take] instead of disposed.
final class RetiredSelectionDelegateTracker {
  final Map<String, MarkdownBlockSelectionContainerDelegate> _pending =
      <String, MarkdownBlockSelectionContainerDelegate>{};
  bool _flushScheduled = false;
  bool _disposed = false;

  /// Whether no delegate is pending disposal.
  bool get isEmpty => _pending.isEmpty;

  /// Revives and removes the pending delegate for [blockId], if any.
  MarkdownBlockSelectionContainerDelegate? take(String blockId) {
    final MarkdownBlockSelectionContainerDelegate? delegate = _pending.remove(
      blockId,
    );
    return delegate != null && !delegate.isDisposed ? delegate : null;
  }

  /// Retires [delegate] for [blockId].
  void retire(
    String blockId,
    MarkdownBlockSelectionContainerDelegate delegate,
  ) {
    if (_disposed) {
      delegate.dispose();
      return;
    }
    final MarkdownBlockSelectionContainerDelegate? previous = _pending[blockId];
    if (previous != null && !identical(previous, delegate)) {
      previous.dispose();
    }
    _pending[blockId] = delegate;
    _scheduleFlush();
  }

  void _scheduleFlush() {
    if (_flushScheduled) {
      return;
    }
    _flushScheduled = true;
    SchedulerBinding.instance.addPostFrameCallback((Duration _) {
      _flushScheduled = false;
      if (_pending.isEmpty) {
        return;
      }
      final List<MarkdownBlockSelectionContainerDelegate> batch = _pending
          .values
          .toList(growable: false);
      _pending.clear();
      scheduleMicrotask(() {
        for (final MarkdownBlockSelectionContainerDelegate delegate in batch) {
          delegate.dispose();
        }
      });
    });
  }

  /// Disposes every pending delegate immediately.
  void dispose() {
    if (_disposed) {
      return;
    }
    _disposed = true;
    for (final MarkdownBlockSelectionContainerDelegate delegate
        in _pending.values) {
      delegate.dispose();
    }
    _pending.clear();
  }
}

/// Retires a single delegate owned by one widget state: it is disposed after
/// the frame, once the texts the frame unmounts have left its registrar.
void retireSingleSelectionDelegate(StaticSelectionContainerDelegate delegate) {
  SchedulerBinding.instance.addPostFrameCallback((Duration _) {
    scheduleMicrotask(delegate.dispose);
  });
}

/// Per-host owner of block selection state: one
/// [MarkdownBlockSelectionContainerDelegate] per container block, the retired
/// delegates awaiting disposal, and each mounted block's position and reorder
/// epoch.
///
/// The state is allocated lazily, so a host whose selection is off, or whose
/// blocks all register at most one selectable, holds nothing here.
final class MarkdownBlockSelectionBook {
  Map<String, MarkdownBlockSelectionContainerDelegate>? _delegates;
  RetiredSelectionDelegateTracker? _retired;
  Map<String, ({int blockIndex, int epoch})>? _order;

  /// Whether the book holds no delegate, retired delegate or block position.
  bool get isEmpty =>
      (_delegates?.isEmpty ?? true) &&
      (_retired?.isEmpty ?? true) &&
      (_order?.isEmpty ?? true);

  /// Returns the delegate of [blockId] when [needsContainer], creating or
  /// reviving it, and retires the delegate of a block that has stopped needing one.
  MarkdownBlockSelectionContainerDelegate? delegateFor(
    String blockId, {
    required bool needsContainer,
  }) {
    final Map<String, MarkdownBlockSelectionContainerDelegate>? delegates =
        _delegates;
    if (!needsContainer) {
      final MarkdownBlockSelectionContainerDelegate? stale = delegates?.remove(
        blockId,
      );
      if (stale != null) {
        stale.copyBinding = null;
        (_retired ??= RetiredSelectionDelegateTracker()).retire(blockId, stale);
      }
      return null;
    }
    final MarkdownBlockSelectionContainerDelegate? existing =
        delegates?[blockId];
    if (existing != null) {
      return existing;
    }
    final MarkdownBlockSelectionContainerDelegate delegate =
        _retired?.take(blockId) ?? MarkdownBlockSelectionContainerDelegate();
    return (_delegates ??=
            <String, MarkdownBlockSelectionContainerDelegate>{})[blockId] =
        delegate;
  }

  /// Clears the rendered-copy binding of every live delegate.
  void clearCopyBindings() {
    final Map<String, MarkdownBlockSelectionContainerDelegate>? delegates =
        _delegates;
    if (delegates == null) {
      return;
    }
    for (final MarkdownBlockSelectionContainerDelegate d in delegates.values) {
      d.copyBinding = null;
    }
  }

  /// Records that [blockId] is mounted at [index] and returns its reorder
  /// epoch.
  int epochFor(String blockId, int index) {
    final Map<String, ({int blockIndex, int epoch})> order = _order ??=
        <String, ({int blockIndex, int epoch})>{};
    final int epoch = order[blockId]?.epoch ?? 0;
    order[blockId] = (blockIndex: index, epoch: epoch);
    return epoch;
  }

  /// Follows blocks to their new indices after the visible block list changed.
  ///
  /// [resolveNewIndex] maps a block id and its old index to its new index, or
  /// `null` once the block left the list. Blocks whose old and new indices both
  /// lie inside the changed window `[prefix, prevDirtyEnd)` to
  /// `[prefix, nextDirtyEnd)` and whose relative order inverted gain one epoch,
  /// which [epochFor] then reports.
  void reconcile({
    required int? Function(String id, int oldIndex) resolveNewIndex,
    required int prefix,
    required int prevDirtyEnd,
    required int nextDirtyEnd,
  }) {
    final Map<String, MarkdownBlockSelectionContainerDelegate>? delegates =
        _delegates;
    if (delegates != null && delegates.isNotEmpty) {
      List<String>? removed;
      for (final String id in delegates.keys) {
        final ({int blockIndex, int epoch})? known = _order?[id];
        if (known != null && resolveNewIndex(id, known.blockIndex) == null) {
          (removed ??= <String>[]).add(id);
        }
      }
      if (removed != null) {
        for (final String id in removed) {
          final MarkdownBlockSelectionContainerDelegate delegate = delegates
              .remove(id)!;
          delegate.copyBinding = null;
          (_retired ??= RetiredSelectionDelegateTracker()).retire(id, delegate);
        }
      }
    }
    final Map<String, ({int blockIndex, int epoch})>? order = _order;
    if (order == null || order.isEmpty) {
      return;
    }
    final bool windowCanReorder =
        prevDirtyEnd - prefix > 1 && nextDirtyEnd - prefix > 1;
    List<(String, int, int)>? survivors;
    List<String>? gone;
    for (final MapEntry<String, ({int blockIndex, int epoch})> entry
        in order.entries) {
      final int oldIndex = entry.value.blockIndex;
      final int? newIndex = resolveNewIndex(entry.key, oldIndex);
      if (newIndex == null) {
        (gone ??= <String>[]).add(entry.key);
        continue;
      }
      if (windowCanReorder &&
          oldIndex >= prefix &&
          oldIndex < prevDirtyEnd &&
          newIndex >= prefix &&
          newIndex < nextDirtyEnd) {
        (survivors ??= <(String, int, int)>[]).add((
          entry.key,
          oldIndex,
          newIndex,
        ));
      }
      order[entry.key] = (blockIndex: newIndex, epoch: entry.value.epoch);
    }
    if (gone != null) {
      for (final String id in gone) {
        order.remove(id);
      }
    }
    if (survivors == null || survivors.length < 2) {
      return;
    }
    survivors.sort(
      ((String, int, int) a, (String, int, int) b) => a.$3.compareTo(b.$3),
    );
    int maxOldIndex = -1;
    for (final (String id, int oldIndex, int _) in survivors) {
      if (oldIndex < maxOldIndex) {
        final ({int blockIndex, int epoch}) current = order[id]!;
        order[id] = (blockIndex: current.blockIndex, epoch: current.epoch + 1);
      } else {
        maxOldIndex = oldIndex;
      }
    }
  }

  /// Retires every delegate and forgets every block position, once the host
  /// stops selecting.
  void clear() {
    final Map<String, MarkdownBlockSelectionContainerDelegate>? delegates =
        _delegates;
    if (delegates != null && delegates.isNotEmpty) {
      final RetiredSelectionDelegateTracker retired = _retired ??=
          RetiredSelectionDelegateTracker();
      for (final MapEntry<String, MarkdownBlockSelectionContainerDelegate> e
          in delegates.entries) {
        retired.retire(e.key, e.value);
      }
      delegates.clear();
    }
    _order?.clear();
  }

  /// Disposes every delegate.
  ///
  /// Safe during [State.dispose]: the framework unmounts the block containers
  /// before it disposes their owning state.
  void dispose() {
    _delegates?.values.forEach(
      (MarkdownBlockSelectionContainerDelegate d) => d.dispose(),
    );
    _delegates = null;
    _retired?.dispose();
    _retired = null;
    _order = null;
  }
}

/// Wraps the cached [inner] widget of a top-level block for selection.
///
/// A block with a [delegate] mounts under its container host. A block without
/// one that has been reordered ([epoch] above zero) remounts under a key
/// derived from [epoch], so it re-registers at its new position. Every other
/// block is returned unchanged.
Widget wrapBlockForSelection(
  Widget inner,
  MarkdownBlockSelectionContainerDelegate? delegate,
  int epoch,
) {
  if (delegate != null) {
    return MarkdownBlockSelectionHost(
      delegate: delegate,
      selectionEpoch: epoch,
      child: inner,
    );
  }
  if (epoch > 0) {
    return KeyedSubtree(key: ValueKey<int>(epoch), child: inner);
  }
  return inner;
}

/// The rendered offsets of a selection's start and end, each `null` when
/// nothing is selected.
typedef _Edges = (int?, int?);

/// One placeholder of a [_CopyLeaf]: its atom kind
/// ([atomKindOfPlaceholder]) and the leaves its inline widget draws.
typedef _CopySlot = ({AtomKind kind, List<_CopyLeaf> leaves});

/// A text leaf under a block's selection delegate, the selectable that
/// selects it, and one slot for each of its placeholders (none when the
/// leaf is not a paragraph host).
final class _CopyLeaf {
  _CopyLeaf(this.leaf, this.selectable, this.slots);

  final MarkdownTextLeaf leaf;
  final Selectable selectable;
  final List<_CopySlot> slots;

  /// Whether a placeholder of this leaf draws a text leaf.
  bool get holdsNestedLeaf =>
      slots.any((_CopySlot slot) => slot.leaves.isNotEmpty);

  /// The leaf and the leaves its placeholders draw, for [placeNestedPieces];
  /// a leaf whose slots do not number its placeholders places flat.
  LeafPiece get piece => LeafPiece(
    leaf.leafText,
    slots.length == leaf.leafPlaceholders.length
        ? <PlaceholderSlot>[
            for (final _CopySlot slot in slots)
              PlaceholderSlot(slot.kind, <LeafPiece>[
                for (final _CopyLeaf nested in slot.leaves) nested.piece,
              ]),
          ]
        : <PlaceholderSlot>[
            for (int i = 0; i < leaf.leafPlaceholders.length; i++)
              const PlaceholderSlot(AtomKind.none, <LeafPiece>[]),
          ],
    placeholderOffsets: leaf.leafPlaceholders,
  );

  /// The leaf's selection in its content offsets as `(start, end)` with
  /// `start < end`, or `null` when nothing in it is selected: a paragraph
  /// host's (a rich paragraph's or a flow text's) through
  /// [selectedBaseRangeOf], any other leaf's through its selectable.
  ///
  /// A paragraph host registers the state of its selection container, whose
  /// own selection is not in content offsets; a fast leaf registers a
  /// selectable that reports content offsets.
  (int, int)? selectedRange() {
    if (selectable is State) {
      return selectedBaseRangeOf(selectable);
    }
    final SelectedContentRange? range = selectable.getSelection();
    if (range == null) {
      return null;
    }
    final int lo = math.min(range.startOffset, range.endOffset);
    final int hi = math.max(range.startOffset, range.endOffset);
    return lo < hi ? (lo, hi) : null;
  }
}
