import 'dart:math' as math;

import 'package:flutter/foundation.dart' show immutable;
import 'package:markdown_engine/markdown_engine.dart';
// ignore: implementation_imports
import 'package:markdown_engine/src/ast.dart'
    show
        htmlBlockResolutionOptions,
        htmlInheritedContextOf,
        isAnonymousParagraph,
        isEmptyParagraphNode,
        leadsHeadingGroup;
// ignore: implementation_imports
import 'package:markdown_engine/src/drawn_inline.dart'
    show firstStepDraws, inlinesDrawLine;
// ignore: implementation_imports
import 'package:markdown_engine/src/html_block_parser.dart'
    show ResolvedHtmlFragment;

import 'block_renderer.dart'
    show VisibleBlocks, canBeVisuallyEmptyBlock, resolveHtmlBlockForRender;
import 'theme.dart';

/// Vertical edge of a [MarkdownBlockNode] inspected for margin collapse and
/// container edge transparency.
enum BlockEdge {
  /// Top edge of the block.
  top,

  /// Bottom edge of the block.
  bottom,
}

/// Returns whether a child's vertical margin at [edge] reaches through [block]
/// to its enclosing container.
///
/// The switch over [MarkdownBlockNode] is intentionally exhaustive so any new
/// block subtype must be classified explicitly before compilation succeeds.
bool marginTransparentAt(MarkdownBlockNode block, BlockEdge edge) =>
    switch (block) {
      ListNode() ||
      ListItemNode() ||
      AlignedBlockNode() ||
      HtmlBlockNode() => true,
      DefinitionListNode() => edge == BlockEdge.bottom,
      FootnoteDefinitionNode() => edge == BlockEdge.top,
      FrontmatterNode() ||
      HeadingNode() ||
      ParagraphNode() ||
      CodeBlockNode() ||
      BlockQuoteNode() ||
      AlertNode() ||
      TableNode() ||
      ThematicBreakNode() ||
      DetailsBlockNode() ||
      FigureBlockNode() ||
      MathBlockNode() ||
      FootnoteSectionNode() => false,
    };

/// Returns `[block]` followed by its first (for [BlockEdge.top]) or last (for
/// [BlockEdge.bottom]) visible child recursively while each visited block
/// satisfies [marginTransparentAt] at [edge].
///
/// Child visibility is resolved through [VisibleBlocks] so edge chains and
/// block columns agree on which children occupy layout space.
List<MarkdownBlockNode> blockEdgeChain(
  MarkdownBlockNode block,
  BlockEdge edge, {
  required bool showFrontmatter,
  MarkdownOptions? fallbackOptions,
}) {
  final List<MarkdownBlockNode> chain = <MarkdownBlockNode>[block];
  MarkdownBlockNode current = block;
  MarkdownOptions? effectiveOptions = fallbackOptions;

  while (marginTransparentAt(current, edge)) {
    final List<MarkdownBlockNode> children;
    switch (current) {
      case ListNode():
        children = current.items;
      case ListItemNode():
        children = current.children;
      case AlignedBlockNode():
        children = current.children;
      case FootnoteDefinitionNode():
        children = current.children;
      case DefinitionListNode():
        if (edge != BlockEdge.bottom ||
            current.groups.isEmpty ||
            current.groups.last.definitions.isEmpty) {
          return chain;
        }
        children = current.groups.last.definitions.last;
      case HtmlBlockNode():
        final ResolvedHtmlFragment fragment = resolveHtmlBlockForRender(
          current,
          fallbackOptions: effectiveOptions,
        );
        children = fragment.blocks;
        effectiveOptions = htmlBlockResolutionOptions(
          current,
          effectiveOptions ?? const MarkdownOptions(),
        );
      case FrontmatterNode():
      case HeadingNode():
      case ParagraphNode():
      case CodeBlockNode():
      case BlockQuoteNode():
      case AlertNode():
      case TableNode():
      case ThematicBreakNode():
      case DetailsBlockNode():
      case FigureBlockNode():
      case MathBlockNode():
      case FootnoteSectionNode():
        return chain;
    }

    if (children.isEmpty) {
      break;
    }
    final VisibleBlocks visible = VisibleBlocks(
      children,
      showFrontmatter: false,
      fallbackOptions: effectiveOptions,
    );
    final int idx = edge == BlockEdge.top
        ? visible.firstVisibleIndex
        : visible.lastVisibleIndex;
    if (idx < 0) {
      break;
    }
    current = children[idx];
    chain.add(current);
  }
  return chain;
}

/// Counts explicit empty `<p></p>` paragraphs in [slice], descending into
/// resolved [HtmlBlockNode] fragments, [AlignedBlockNode] children, and
/// [ListItemNode] children.
///
/// Anchor-only or whitespace-only paragraphs where [isEmptyParagraphNode] is
/// `false` do not increment the count.
int countEmptyParagraphsIn(
  List<MarkdownBlockNode> slice, {
  MarkdownOptions? fallbackOptions,
}) => _countEmptyParagraphsInRange(
  slice,
  0,
  slice.length,
  fallbackOptions: fallbackOptions,
);

int _countEmptyParagraphsInRange(
  List<MarkdownBlockNode> blocks,
  int start,
  int end, {
  MarkdownOptions? fallbackOptions,
  int? stopAt,
}) {
  if (stopAt != null && stopAt <= 0) {
    return 0;
  }
  int count = 0;
  for (int i = start; i < end; i++) {
    final int? remaining = stopAt == null ? null : stopAt - count;
    if (remaining != null && remaining <= 0) {
      return count;
    }
    final MarkdownBlockNode block = blocks[i];
    switch (block) {
      case ParagraphNode():
        if (isEmptyParagraphNode(block)) {
          count++;
        }
      case HtmlBlockNode():
        final ResolvedHtmlFragment fragment = resolveHtmlBlockForRender(
          block,
          fallbackOptions: fallbackOptions,
        );
        if (fragment.blocks.isNotEmpty) {
          final MarkdownOptions effectiveOptions = htmlBlockResolutionOptions(
            block,
            fallbackOptions ?? const MarkdownOptions(),
          );
          count += _countEmptyParagraphsInRange(
            fragment.blocks,
            0,
            fragment.blocks.length,
            fallbackOptions: effectiveOptions,
            stopAt: remaining,
          );
        }
      case AlignedBlockNode():
        if (block.children.isNotEmpty) {
          count += _countEmptyParagraphsInRange(
            block.children,
            0,
            block.children.length,
            fallbackOptions: fallbackOptions,
            stopAt: remaining,
          );
        }
      case ListItemNode():
        if (block.children.isNotEmpty) {
          count += _countEmptyParagraphsInRange(
            block.children,
            0,
            block.children.length,
            fallbackOptions: fallbackOptions,
            stopAt: remaining,
          );
        }
      case FrontmatterNode():
      case HeadingNode():
      case CodeBlockNode():
      case BlockQuoteNode():
      case AlertNode():
      case ListNode():
      case TableNode():
      case ThematicBreakNode():
      case DetailsBlockNode():
      case FigureBlockNode():
      case MathBlockNode():
      case DefinitionListNode():
      case FootnoteDefinitionNode():
      case FootnoteSectionNode():
        break;
    }
    if (stopAt != null && count >= stopAt) {
      return count;
    }
  }
  return count;
}

enum _BlockGapKind { blockContainer, listItemChild, listItemBoundary }

/// Spacing context describing the container rules and floor passed to
/// [blockGap].
@immutable
final class BlockGapContext {
  const BlockGapContext._(
    this._kind, {
    required this.unitSpacing,
    required this.looseItemSpacing,
    required this.floor,
    required this.emptyParagraphMargin,
    required this.previousItemTight,
    required this.nextItemTight,
  });

  /// Context for a top-level document, blockquote, alert, details body,
  /// aligned block, HTML block fallback, table block cell, table caption,
  /// definition body, or footnote definition using [unitSpacing].
  BlockGapContext.blockContainer(
    double unitSpacing, {
    required MarkdownThemeData theme,
  }) : this._(
         _BlockGapKind.blockContainer,
         unitSpacing: unitSpacing,
         looseItemSpacing: theme.listMetrics.looseItemSpacing,
         floor: 0.0,
         emptyParagraphMargin: unitSpacing,
         previousItemTight: false,
         nextItemTight: false,
       );

  /// Context for spacing child blocks inside one [ListItemNode] whose
  /// effective tightness is [itemTight].
  ///
  /// Every gap between an item's children is the list's child spacing,
  /// [MarkdownListMetrics.tightChildSpacing] in a tight item and
  /// `blockSpacing * looseChildSpacingFactor` in a loose one: a `<p>`-written
  /// paragraph or loose block inside the item takes that spacing as its
  /// margin, as two paragraphs of one loose Markdown item are spaced, while
  /// [MarkdownListMetrics.looseItemSpacing] spaces it from the neighbouring
  /// items. An explicit empty `<p></p>` between two children still adds
  /// [MarkdownListMetrics.looseItemSpacing].
  BlockGapContext.listItemChild({
    required bool itemTight,
    required MarkdownThemeData theme,
  }) : this._(
         _BlockGapKind.listItemChild,
         unitSpacing: theme.blockSpacing,
         looseItemSpacing: _listChildSpacing(
           itemTight: itemTight,
           theme: theme,
         ),
         floor: _listChildSpacing(itemTight: itemTight, theme: theme),
         emptyParagraphMargin: theme.listMetrics.looseItemSpacing,
         previousItemTight: itemTight,
         nextItemTight: itemTight,
       );

  /// Context for spacing between consecutive [ListItemNode]s `i` (with
  /// tightness [previousItemTight]) and `i + 1` (with tightness
  /// [nextItemTight]).
  BlockGapContext.listItemBoundary({
    required bool previousItemTight,
    required bool nextItemTight,
    required MarkdownThemeData theme,
  }) : this._(
         _BlockGapKind.listItemBoundary,
         unitSpacing: theme.blockSpacing,
         looseItemSpacing: theme.listMetrics.looseItemSpacing,
         floor: theme.listMetrics.tightItemSpacing,
         emptyParagraphMargin: theme.listMetrics.looseItemSpacing,
         previousItemTight: previousItemTight,
         nextItemTight: nextItemTight,
       );

  static double _listChildSpacing({
    required bool itemTight,
    required MarkdownThemeData theme,
  }) => itemTight
      ? theme.listMetrics.tightChildSpacing
      : theme.blockSpacing * theme.listMetrics.looseChildSpacingFactor;

  final _BlockGapKind _kind;

  /// Unit vertical spacing for block containers.
  final double unitSpacing;

  /// Margin applied to loose list-item paragraphs and blocks.
  final double looseItemSpacing;

  /// Minimum vertical gap enforced between facing blocks in this context.
  final double floor;

  /// Collapsed margin contributed by an explicit empty `<p></p>` paragraph.
  final double emptyParagraphMargin;

  /// Effective tightness of the preceding list item when in a list-item
  /// context.
  final bool previousItemTight;

  /// Effective tightness of the following list item when in a list-item
  /// context.
  final bool nextItemTight;
}

double _edgeMargin(
  MarkdownBlockNode block,
  BlockEdge edge,
  BlockGapContext context, {
  required bool startInListItem,
  required bool startItemTight,
  required bool showFrontmatter,
  MarkdownOptions? fallbackOptions,
}) {
  final List<MarkdownBlockNode> chain = blockEdgeChain(
    block,
    edge,
    showFrontmatter: showFrontmatter,
    fallbackOptions: fallbackOptions,
  );
  bool inListItem = startInListItem;
  bool itemTight = startItemTight;
  ListNode? parentList;
  double maxMargin = 0.0;

  for (int k = 0; k < chain.length; k++) {
    final MarkdownBlockNode node = chain[k];
    final double margin;
    if (!inListItem) {
      switch (node) {
        case HeadingNode():
        case ThematicBreakNode():
          margin = context.unitSpacing;
        case ParagraphNode():
          if (isAnonymousParagraph(node)) {
            margin = 0.0;
          } else {
            margin = edge == BlockEdge.bottom ? context.unitSpacing : 0.0;
          }
        case AlignedBlockNode():
          margin = 0.0;
        case HtmlBlockNode():
          margin = k + 1 < chain.length
              ? 0.0
              : (edge == BlockEdge.bottom ? context.unitSpacing : 0.0);
        case ListNode():
          margin = edge == BlockEdge.bottom ? context.unitSpacing : 0.0;
          parentList = node;
        case ListItemNode():
          margin = 0.0;
          inListItem = true;
          itemTight = node.tight ?? (parentList?.tight ?? false);
        case DefinitionListNode():
        case FootnoteDefinitionNode():
        case FrontmatterNode():
        case CodeBlockNode():
        case BlockQuoteNode():
        case AlertNode():
        case TableNode():
        case DetailsBlockNode():
        case FigureBlockNode():
        case MathBlockNode():
        case FootnoteSectionNode():
          margin = edge == BlockEdge.bottom ? context.unitSpacing : 0.0;
      }
    } else {
      switch (node) {
        case ParagraphNode():
          if (isAnonymousParagraph(node)) {
            margin = 0.0;
          } else if (isEmptyParagraphNode(node)) {
            margin = context.looseItemSpacing;
          } else {
            margin = itemTight ? 0.0 : context.looseItemSpacing;
          }
        case ListNode():
          margin = 0.0;
          parentList = node;
        case ListItemNode():
          margin = 0.0;
          itemTight = node.tight ?? (parentList?.tight ?? false);
        case AlignedBlockNode():
          margin = 0.0;
        case HtmlBlockNode():
          margin = k + 1 < chain.length
              ? 0.0
              : (itemTight ? 0.0 : context.looseItemSpacing);
        case DefinitionListNode():
        case FootnoteDefinitionNode():
        case FrontmatterNode():
        case HeadingNode():
        case CodeBlockNode():
        case BlockQuoteNode():
        case AlertNode():
        case TableNode():
        case ThematicBreakNode():
        case DetailsBlockNode():
        case FigureBlockNode():
        case MathBlockNode():
        case FootnoteSectionNode():
          margin = itemTight ? 0.0 : context.looseItemSpacing;
      }
    }
    if (margin > maxMargin) {
      maxMargin = margin;
    }
  }
  return maxMargin;
}

/// Whether [a] ends in a heading that draws no line and leads the group [b]
/// goes on with: the opening tag of an HTML `<h1>` or `<h2>` with nothing
/// before its first block. That heading draws only the space above the
/// heading's first line, which [b] draws.
bool opensHeadingOf(
  MarkdownBlockNode a,
  MarkdownBlockNode b, {
  bool showFrontmatter = false,
  MarkdownOptions? fallbackOptions,
}) {
  if (a is! HtmlBlockNode && a is! HeadingNode) {
    return false;
  }
  final MarkdownBlockNode last = blockEdgeChain(
    a,
    BlockEdge.bottom,
    showFrontmatter: showFrontmatter,
    fallbackOptions: fallbackOptions,
  ).last;
  return last is HeadingNode &&
      last.level <= 2 &&
      leadsHeadingGroup(last) &&
      !inlinesDrawLine(
        last.children,
        resolveHtml: fallbackOptions?.resolveHtml ?? false,
        softBreakAsHardBreak: fallbackOptions?.softBreakAsHardBreak ?? false,
      ) &&
      blockEdgeChain(
        b,
        BlockEdge.top,
        showFrontmatter: showFrontmatter,
        fallbackOptions: fallbackOptions,
      ).any(
        (MarkdownBlockNode block) =>
            htmlInheritedContextOf(block)?.headingLevel == last.level,
      );
}

/// Computes the collapsed vertical gap in [context] between facing visible
/// blocks [a] and [b] separated by visually empty blocks [between].
///
/// For [BlockGapContext.blockContainer] and [BlockGapContext.listItemChild]:
/// - When both [a] and [b] are non-null (interior), returns the maximum of
///   `bottom(a)`, `top(b)`, [BlockGapContext.floor], and
///   [BlockGapContext.emptyParagraphMargin] when [between] contains any
///   explicit empty `<p></p>`, or `0.0` when [a] ends in the opening of the
///   heading that [b] goes on with ([opensHeadingOf]).
/// - When [a] is `null` and [b] is non-null (leading), returns
///   [BlockGapContext.emptyParagraphMargin] when [between] contains any
///   explicit empty `<p></p>`, otherwise `0.0`.
/// - When [b] is `null` (trailing), the container's final child contributes no
///   bottom margin while earlier empty paragraphs retain theirs: one trailing
///   `<p></p>` adds `0.0` and two or more add one
///   [BlockGapContext.emptyParagraphMargin].
///
/// For [BlockGapContext.listItemBoundary], [a] and [b] are the facing visible
/// children of consecutive list items (`null` when an item has no visible
/// children), and the interior formula applies with
/// [MarkdownListMetrics.tightItemSpacing] as the floor.
double blockGap(
  BlockGapContext context,
  MarkdownBlockNode? a,
  List<MarkdownBlockNode> between,
  MarkdownBlockNode? b, {
  bool showFrontmatter = false,
  MarkdownOptions? fallbackOptions,
}) {
  if (context._kind == _BlockGapKind.listItemBoundary ||
      (a != null && b != null)) {
    if (a != null &&
        b != null &&
        opensHeadingOf(
          a,
          b,
          showFrontmatter: showFrontmatter,
          fallbackOptions: fallbackOptions,
        )) {
      return 0.0;
    }
    final bool inListItem = context._kind != _BlockGapKind.blockContainer;
    final double bottomA = a == null
        ? 0.0
        : _edgeMargin(
            a,
            BlockEdge.bottom,
            context,
            startInListItem: inListItem,
            startItemTight: context.previousItemTight,
            showFrontmatter: showFrontmatter,
            fallbackOptions: fallbackOptions,
          );
    final double topB = b == null
        ? 0.0
        : _edgeMargin(
            b,
            BlockEdge.top,
            context,
            startInListItem: inListItem,
            startItemTight: context.nextItemTight,
            showFrontmatter: showFrontmatter,
            fallbackOptions: fallbackOptions,
          );
    final double betweenMargin =
        between.isNotEmpty &&
            _countEmptyParagraphsInRange(
                  between,
                  0,
                  between.length,
                  fallbackOptions: fallbackOptions,
                  stopAt: 1,
                ) >
                0
        ? context.emptyParagraphMargin
        : 0.0;
    return math.max(
      math.max(bottomA, topB),
      math.max(context.floor, betweenMargin),
    );
  }

  if (a == null && b != null) {
    if (between.isNotEmpty &&
        _countEmptyParagraphsInRange(
              between,
              0,
              between.length,
              fallbackOptions: fallbackOptions,
              stopAt: 1,
            ) >
            0) {
      return context.emptyParagraphMargin;
    }
    return 0.0;
  }

  // Trailing (b == null): one trailing <p></p> adds 0.0, two or more add one
  // emptyParagraphMargin.
  if (between.isNotEmpty &&
      _countEmptyParagraphsInRange(
            between,
            0,
            between.length,
            fallbackOptions: fallbackOptions,
            stopAt: 2,
          ) >=
          2) {
    return context.emptyParagraphMargin;
  }
  return 0.0;
}

bool _looseItemEdgeGuaranteesLooseMargin(ListItemNode item, BlockEdge edge) {
  final List<MarkdownBlockNode> children = item.children;
  if (children.isEmpty) {
    return false;
  }
  final MarkdownBlockNode edgeChild = edge == BlockEdge.top
      ? children.first
      : children.last;
  if (edgeChild is ParagraphNode) {
    return !isAnonymousParagraph(edgeChild) &&
        !isEmptyParagraphNode(edgeChild) &&
        firstStepDraws(edgeChild.children);
  }
  return !marginTransparentAt(edgeChild, edge) &&
      !canBeVisuallyEmptyBlock(edgeChild, false);
}

bool _tightSubtreeCanProduceLooseMargin(MarkdownBlockNode block) {
  switch (block) {
    case ParagraphNode():
      return isEmptyParagraphNode(block);
    case ListNode():
      if (!block.tight) {
        return true;
      }
      final List<ListItemNode> items = block.items;
      for (int i = 0; i < items.length; i++) {
        final ListItemNode item = items[i];
        if (item.tight == false) {
          return true;
        }
        final List<MarkdownBlockNode> children = item.children;
        for (int j = 0; j < children.length; j++) {
          if (_tightSubtreeCanProduceLooseMargin(children[j])) {
            return true;
          }
        }
      }
      return false;
    case HtmlBlockNode():
    case AlignedBlockNode():
      return true;
    case ListItemNode():
      if (block.tight == false) {
        return true;
      }
      for (int j = 0; j < block.children.length; j++) {
        if (_tightSubtreeCanProduceLooseMargin(block.children[j])) {
          return true;
        }
      }
      return false;
    case DefinitionListNode():
      if (block.groups.isEmpty || block.groups.last.definitions.isEmpty) {
        return false;
      }
      final List<MarkdownBlockNode> lastDefinition =
          block.groups.last.definitions.last;
      for (int j = 0; j < lastDefinition.length; j++) {
        if (_tightSubtreeCanProduceLooseMargin(lastDefinition[j])) {
          return true;
        }
      }
      return false;
    case FootnoteDefinitionNode():
      for (int j = 0; j < block.children.length; j++) {
        if (_tightSubtreeCanProduceLooseMargin(block.children[j])) {
          return true;
        }
      }
      return false;
    case FrontmatterNode():
    case HeadingNode():
    case CodeBlockNode():
    case BlockQuoteNode():
    case AlertNode():
    case TableNode():
    case ThematicBreakNode():
    case DetailsBlockNode():
    case FigureBlockNode():
    case MathBlockNode():
    case FootnoteSectionNode():
      return false;
  }
}

/// Returns whether every adjacent pair of items in [list] shares the uniform
/// list-level scalar gap (`list.tight ? tightItemSpacing : looseItemSpacing`).
///
/// Standard Markdown tight and loose lists whose items all leave
/// [ListItemNode.tight] as `null` and have no facing nested-list or empty-item
/// pairs return `true` without allocating a per-index gap table.
bool listUsesScalarItemGap(ListNode list, {MarkdownOptions? fallbackOptions}) {
  final List<ListItemNode> items = list.items;
  if (items.length <= 1) {
    return true;
  }
  for (int i = 0; i < items.length; i++) {
    if (items[i].tight != null) {
      return false;
    }
  }
  if (list.tight) {
    for (int i = 0; i < items.length; i++) {
      final List<MarkdownBlockNode> children = items[i].children;
      for (int j = 0; j < children.length; j++) {
        if (_tightSubtreeCanProduceLooseMargin(children[j])) {
          return false;
        }
      }
    }
    return true;
  }
  for (int i = 0; i < items.length - 1; i++) {
    if (!_looseItemEdgeGuaranteesLooseMargin(items[i], BlockEdge.bottom) &&
        !_looseItemEdgeGuaranteesLooseMargin(items[i + 1], BlockEdge.top)) {
      return false;
    }
  }
  return true;
}

/// Computes the vertical gap between `list.items[index]` and
/// `list.items[index + 1]` via [blockGap].
double listItemGapAfter(
  ListNode list,
  int index,
  MarkdownThemeData theme, {
  MarkdownOptions? fallbackOptions,
}) {
  final ListItemNode itemA = list.items[index];
  final ListItemNode itemB = list.items[index + 1];
  final BlockGapContext gapContext = BlockGapContext.listItemBoundary(
    previousItemTight: list.isItemTight(index),
    nextItemTight: list.isItemTight(index + 1),
    theme: theme,
  );

  final VisibleBlocks visibleA = VisibleBlocks(
    itemA.children,
    showFrontmatter: false,
    fallbackOptions: fallbackOptions,
  );
  final int lastA = visibleA.lastVisibleIndex;
  final MarkdownBlockNode? a = lastA >= 0 ? itemA.children[lastA] : null;

  final VisibleBlocks visibleB = VisibleBlocks(
    itemB.children,
    showFrontmatter: false,
    fallbackOptions: fallbackOptions,
  );
  final int firstB = visibleB.firstVisibleIndex;
  final MarkdownBlockNode? b = firstB >= 0 ? itemB.children[firstB] : null;

  final int trailingStartA = lastA >= 0 ? lastA + 1 : 0;
  final int leadingEndB = firstB >= 0 ? firstB : itemB.children.length;
  final bool hasTrailingA = trailingStartA < itemA.children.length;
  final bool hasLeadingB = leadingEndB > 0;
  final List<MarkdownBlockNode> between;
  if (!hasTrailingA && !hasLeadingB) {
    between = const <MarkdownBlockNode>[];
  } else if (hasTrailingA && !hasLeadingB) {
    between = trailingStartA == 0
        ? itemA.children
        : itemA.children.sublist(trailingStartA);
  } else if (!hasTrailingA && hasLeadingB) {
    between = leadingEndB == itemB.children.length
        ? itemB.children
        : itemB.children.sublist(0, leadingEndB);
  } else {
    between = <MarkdownBlockNode>[
      ...itemA.children.sublist(trailingStartA),
      ...itemB.children.sublist(0, leadingEndB),
    ];
  }
  return blockGap(gapContext, a, between, b, fallbackOptions: fallbackOptions);
}

/// Computes the bottom spacing of the top-level block at [index] in [blocks],
/// preserving [VisibleBlocks]'s lazy visibility checks on standard prose
/// documents.
double topLevelBlockBottomSpacing(
  List<MarkdownBlockNode> blocks,
  int index, {
  required VisibleBlocks visible,
  required MarkdownThemeData theme,
  required bool trailingSpacing,
  required bool showFrontmatter,
  MarkdownOptions? fallbackOptions,
}) {
  final double blockSpacing = theme.blockSpacing;
  final MarkdownBlockNode block = blocks[index];

  // Asks whether the block takes a gap of its own before whether it is
  // empty, so a block that draws is read once.
  if (!visible.takesGapAfter(index, trailingSpacing: true)) {
    if (!visible.isEmptyAt(index)) {
      // A visible block that takes no gap of its own wherever it lies: one
      // whose only content is floats, after a visible block.
      return 0.0;
    }
    final int firstVis = visible.firstVisibleIndex;
    if (firstVis < 0) {
      if (index == blocks.length - 1) {
        return blockGap(
          BlockGapContext.blockContainer(blockSpacing, theme: theme),
          null,
          blocks,
          null,
          showFrontmatter: showFrontmatter,
          fallbackOptions: fallbackOptions,
        );
      }
      return 0.0;
    }
    if (index == firstVis - 1) {
      return blockGap(
        BlockGapContext.blockContainer(blockSpacing, theme: theme),
        null,
        blocks.sublist(0, firstVis),
        blocks[firstVis],
        showFrontmatter: showFrontmatter,
        fallbackOptions: fallbackOptions,
      );
    }
    return 0.0;
  }

  final bool fastFullBottom =
      block is! AlignedBlockNode &&
      block is! HtmlBlockNode &&
      block is! ListItemNode &&
      !(block is HeadingNode && leadsHeadingGroup(block)) &&
      !(block is ParagraphNode && isAnonymousParagraph(block)) &&
      theme.listMetrics.looseItemSpacing <= blockSpacing;

  if (fastFullBottom) {
    if (trailingSpacing || index < visible.lastVisibleIndex) {
      return blockSpacing;
    }
    if (index + 1 >= blocks.length) {
      return 0.0;
    }
    return blockGap(
      BlockGapContext.blockContainer(blockSpacing, theme: theme),
      block,
      blocks.sublist(index + 1),
      null,
      showFrontmatter: showFrontmatter,
      fallbackOptions: fallbackOptions,
    );
  }

  final BlockGapContext gapContext = BlockGapContext.blockContainer(
    blockSpacing,
    theme: theme,
  );
  final int nextVis = visible.nextVisibleIndex(index);
  if (nextVis < blocks.length) {
    return blockGap(
      gapContext,
      block,
      nextVis > index + 1
          ? blocks.sublist(index + 1, nextVis)
          : const <MarkdownBlockNode>[],
      blocks[nextVis],
      showFrontmatter: showFrontmatter,
      fallbackOptions: fallbackOptions,
    );
  }
  if (trailingSpacing) {
    return blockSpacing;
  }
  if (index + 1 >= blocks.length) {
    return 0.0;
  }
  return blockGap(
    gapContext,
    block,
    blocks.sublist(index + 1),
    null,
    showFrontmatter: showFrontmatter,
    fallbackOptions: fallbackOptions,
  );
}

/// Sparse cache of non-default top-level row bottom spacings keyed by block id.
///
/// Rows whose spacing equals `0.0` or the theme's standard `blockSpacing` are
/// reconstructed from a row cache entry's boolean flag without allocating map
/// storage.
final class RowBottomSpacingCache {
  Map<String, double>? _nonStandard;

  /// Returns the cached bottom spacing for [blockId], falling back to
  /// [blockSpacing] when [hasBottomSpacing] is `true` and `0.0` otherwise.
  double spacingFor(
    String blockId, {
    required bool hasBottomSpacing,
    required double blockSpacing,
  }) => _nonStandard?[blockId] ?? (hasBottomSpacing ? blockSpacing : 0.0);

  /// Records [spacing] for [blockId], storing a map entry only when [spacing]
  /// differs from both `0.0` and [blockSpacing].
  void record(String blockId, double spacing, double blockSpacing) {
    if (spacing == 0.0 || spacing == blockSpacing) {
      _nonStandard?.remove(blockId);
    } else {
      (_nonStandard ??= <String, double>{})[blockId] = spacing;
    }
  }

  /// Removes every cached entry whose block id does not satisfy [keep].
  void retainWhere(bool Function(String blockId) keep) {
    _nonStandard?.removeWhere((String id, double _) => !keep(id));
  }

  /// Clears all cached spacing overrides.
  void clear() {
    _nonStandard?.clear();
  }
}
