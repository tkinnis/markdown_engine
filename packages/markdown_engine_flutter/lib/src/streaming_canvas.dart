import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data' show Int32List;
import 'dart:ui' as ui show LineMetrics, Picture, PictureRecorder, TextBox;

import 'package:flutter/foundation.dart'
    show ValueListenable, precisionErrorTolerance, visibleForTesting;
import 'package:flutter/gestures.dart'
    show
        GestureBinding,
        PointerCancelEvent,
        PointerDeviceKind,
        PointerDownEvent,
        PointerEvent,
        PointerHoverEvent,
        PointerMoveEvent,
        PointerPanZoomStartEvent,
        PointerScrollEvent,
        PointerSignalEvent,
        PointerUpEvent,
        kPrimaryMouseButton;
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart' show SchedulerBinding, SchedulerPhase;
import 'package:flutter/services.dart'
    show
        Clipboard,
        ClipboardData,
        MouseCursor,
        MouseTrackerAnnotation,
        PointerEnterEventListener,
        PointerExitEventListener,
        SystemMouseCursors;
import 'package:flutter/widgets.dart';
import 'package:markdown_engine/markdown_engine.dart';
// ignore: implementation_imports
import 'package:markdown_engine/src/ast.dart'
    show
        HtmlInheritedContext,
        forEachActiveTableCell,
        htmlInheritedContextOf,
        isAnonymousParagraph,
        isEmptyParagraphNode,
        rawTableCellIsHtmlHeader,
        tableColumnCount,
        tableHasColspan,
        tableHasRowspan,
        tableHoldsBlocks;
// ignore: implementation_imports
import 'package:markdown_engine/src/drawn_inline.dart'
    show inlinesDrawLine, isMermaidFence;

import 'block_gap.dart'
    show BlockGapContext, blockGap, listItemGapAfter, listUsesScalarItemGap;
import 'block_renderer.dart'
    show
        ListItemBranch,
        NestedInsetMemo,
        VisibleBlocks,
        blockquoteVerticalPadding,
        containerHorizontalInsets,
        listItemBranchFor,
        nestedInsetMemoFor,
        resolveCanvasNestedContainerOverflow;
import 'block_scope.dart'
    show MarkdownStreamIdentity, listItemBranchId, streamedBlockId;
import 'code_tab_stops.dart'
    show
        applyMarkdownCodeTabStops,
        layoutCodeTabStopsText,
        layoutInlineCodeTabs;
import 'delegates.dart';
import 'design_values.dart';
import 'fast_text.dart';
import 'find_highlight.dart' show markdownTableRowFill;
import 'inline_renderer.dart';
import 'list_bullet.dart'
    show
        BulletGeometry,
        MarkdownBulletShape,
        bulletShapeForDepth,
        measureBodyAlphabeticBaseline,
        paintMarkdownBullet,
        scaledBodyLineHeight,
        taskCheckboxTopOffset;
import 'render_options.dart';
import 'row_repaint.dart' show alignBaselinePair;
import 'table_auto_layout.dart' show SpanningCell, resolveAutoTableColumnWidths;
import 'theme.dart';

/// Immutable snapshot delivered to [MarkdownStreamingCanvasLeaf] during
/// high-frequency plain/formatted streaming sessions.
@immutable
final class MarkdownStreamingCanvasPayload {
  /// Creates a [MarkdownStreamingCanvasPayload].
  const MarkdownStreamingCanvasPayload({
    required this.document,
    required this.themeOverride,
    required this.padding,
    required this.showFrontmatter,
    this.renderOptions = const MarkdownRenderOptions(),
    required this.revision,
    this.startBlockIndex = 0,
    this.includeTopPadding = true,
    this.includeBottomPadding = true,
    this.settledPrefixCount = 0,
    this.stream = const MarkdownStreamIdentity(
      AlwaysStoppedAnimation<bool>(true),
    ),
  });

  /// Latest parsed Markdown document.
  final MarkdownDocument document;

  /// Optional theme override passed on `MarkdownView`.
  final MarkdownThemeData? themeOverride;

  /// Outer viewport padding around the streamed blocks.
  final EdgeInsetsGeometry padding;

  /// Whether leading frontmatter nodes should be displayed (always `false` in
  /// canvas mode since visible frontmatter cards use widget layout).
  final bool showFrontmatter;

  /// Render-only options supplied by the enclosing view.
  final MarkdownRenderOptions renderOptions;

  /// Monotonic payload revision for fast equality short-circuiting.
  final int revision;

  /// Inclusive starting block index inside `document.blocks` for tail-only
  /// hybrid streaming.
  final int startBlockIndex;

  /// Whether [padding]'s top inset is applied above the first rendered block.
  ///
  /// Set to `false` when mounted below a settled prefix sliver.
  final bool includeTopPadding;

  /// Whether [padding]'s bottom inset is applied below the last rendered
  /// block, and so is part of the height when no block is laid out.
  ///
  /// Set to `false` when a sliver after this one draws the bottom padding.
  final bool includeBottomPadding;

  /// Number of leading blocks in `document.blocks` verified as settled by the
  /// streaming controller so layout sync can skip re-scanning them.
  final int settledPrefixCount;

  /// The stream [document] is read from, which the canvas keeps the state of
  /// its blocks under.
  final MarkdownStreamIdentity stream;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MarkdownStreamingCanvasPayload &&
          identical(stream, other.stream) &&
          revision == other.revision &&
          startBlockIndex == other.startBlockIndex &&
          includeTopPadding == other.includeTopPadding &&
          includeBottomPadding == other.includeBottomPadding &&
          settledPrefixCount == other.settledPrefixCount &&
          showFrontmatter == other.showFrontmatter &&
          renderOptions == other.renderOptions &&
          identical(document, other.document) &&
          themeOverride == other.themeOverride &&
          padding == other.padding;

  @override
  int get hashCode => Object.hash(
    revision,
    identityHashCode(stream),
    startBlockIndex,
    includeTopPadding,
    includeBottomPadding,
    settledPrefixCount,
    showFrontmatter,
    renderOptions,
    identityHashCode(document),
    themeOverride,
    padding,
  );
}

/// List items laid out from scratch in `_layoutList` (excluding shared
/// `prefixItems`) since the last [debugResetStreamingCanvasCounters]. Counted
/// only while asserts are enabled. Package-internal.
@visibleForTesting
int debugCanvasListItemLayouts = 0;

/// [ListItemNode]s visited in [isCanvasSupportedBlock] since the last
/// [debugResetStreamingCanvasCounters]. Counted only while asserts are
/// enabled. Package-internal.
@visibleForTesting
int debugCanvasSupportItemChecks = 0;

/// List items visited during [RenderMarkdownStreamingCanvas] painting since
/// the last [debugResetStreamingCanvasCounters]. Counted only while asserts
/// are enabled. Package-internal.
@visibleForTesting
int debugCanvasPaintedListItems = 0;

/// [ListItemNode] pairs compared in `_sameCanvasBlock` since the last
/// [debugResetStreamingCanvasCounters]. Counted only while asserts are
/// enabled. Package-internal.
@visibleForTesting
int debugCanvasSameListItemChecks = 0;

/// Selectable-slice rebuilds performed by [RenderMarkdownStreamingCanvas]
/// since the last [debugResetStreamingCanvasCounters]. Counted only while
/// asserts are enabled. Package-internal.
@visibleForTesting
int debugCanvasSliceBuilds = 0;

/// Table cell [InlineSpan] builds performed in `_layoutTable` since the last
/// [debugResetStreamingCanvasCounters]. Counted only while asserts are
/// enabled. Package-internal.
@visibleForTesting
int debugCanvasTableSpanBuilds = 0;

/// Table cell [TextPainter.layout] re-layouts performed in Pass 3 of
/// `_layoutTable` when a cell's target wrap width changes since the last
/// [debugResetStreamingCanvasCounters]. Counted only while asserts are
/// enabled. Package-internal.
@visibleForTesting
int debugCanvasTablePainterRelayouts = 0;

/// Per-row background fill decisions made by `_resolveCanvasTableRowFill`
/// since the last [debugResetStreamingCanvasCounters]. Counted only while
/// asserts are enabled. Package-internal.
@visibleForTesting
int debugCanvasTableRowFillCalls = 0;

/// Resets all streaming canvas debug counters to `0`. Package-internal.
@visibleForTesting
void debugResetStreamingCanvasCounters() {
  debugCanvasSliceBuilds = 0;
  debugCanvasListItemLayouts = 0;
  debugCanvasSupportItemChecks = 0;
  debugCanvasPaintedListItems = 0;
  debugCanvasSameListItemChecks = 0;
  debugCanvasTableSpanBuilds = 0;
  debugCanvasTablePainterRelayouts = 0;
  debugCanvasTableRowFillCalls = 0;
}

/// Resolves the background fill color for row [rowIndex] of a canvas table
/// under [theme], returning `null` when the row carries no background fill.
Color? _resolveCanvasTableRowFill(
  MarkdownThemeData theme, {
  required bool hasHeaderRow,
  required int rowIndex,
}) {
  assert(() {
    debugCanvasTableRowFillCalls++;
    return true;
  }());
  return markdownTableRowFill(
    header: theme.effectiveTableHeaderBackground,
    stripe: theme.effectiveTableStripeBackground,
    isHeader: hasHeaderRow && rowIndex == 0,
    bodyRow: rowIndex - (hasHeaderRow ? 1 : 0),
  );
}

/// Returns the length of the leading prefix of [prev] and [next] whose
/// [ListItemNode] elements are `identical`, in `O(1)` when
/// `StreamingMarkdownController` freezes leading list items.
int sharedListItemPrefix(List<ListItemNode> prev, List<ListItemNode> next) {
  final int minLen = math.min(prev.length, next.length);
  if (minLen == 0 || !identical(prev[0], next[0])) {
    return 0;
  }
  int p = minLen - 1;
  while (p > 0 && !identical(prev[p], next[p])) {
    p--;
  }
  return p + 1;
}

/// Returns `true` when [delegates] defines no custom block or inline widget
/// builders that bypass direct canvas painting.
bool canUseStreamingCanvasDelegates(MarkdownBuilderDelegates delegates) =>
    delegates.diagramBuilder == null &&
    delegates.codeBlockBuilder == null &&
    delegates.mathBlockBuilder == null &&
    delegates.mathInlineBuilder == null &&
    !delegates.hasImageBuilder;

/// Returns `true` when [block] and all of its descendants can be rendered
/// directly on [RenderMarkdownStreamingCanvas] with exact visual fidelity.
bool isCanvasSupportedBlock(
  MarkdownBlockNode block,
  MarkdownBuilderDelegates delegates, {
  bool showFrontmatter = true,
  bool allowHeadings = true,
  int startItemIndex = 0,
  MarkdownOptions? options,
}) {
  // A block that carries the rest of an HTML conversion draws its notice on
  // the widget path; the context is not empty then.
  final HtmlInheritedContext? inherited = htmlInheritedContextOf(block);
  if (inherited != null && !inherited.isEmpty) {
    return false;
  }
  switch (block) {
    case FrontmatterNode():
      // Hidden frontmatter draws no notice, so its omitted entries keep it
      // on the canvas.
      return !showFrontmatter;
    case HeadingNode():
      return allowHeadings && canBuildFastSimpleInlines(block.children);
    case ParagraphNode():
      return canBuildFastSimpleInlines(block.children);
    case ThematicBreakNode():
      return true;
    case BlockQuoteNode():
      for (int i = 0; i < block.children.length; i++) {
        if (!isCanvasSupportedBlock(
          block.children[i],
          delegates,
          showFrontmatter: showFrontmatter,
          allowHeadings: allowHeadings,
          options: options,
        )) {
          return false;
        }
      }
      return true;
    case ListNode():
      // A list that left items out draws its notice on the widget path.
      if (block.omissions.isNotEmpty) {
        return false;
      }
      final int start = startItemIndex.clamp(0, block.items.length);
      for (int i = start; i < block.items.length; i++) {
        assert(() {
          debugCanvasSupportItemChecks++;
          return true;
        }());
        if (!isCanvasSupportedBlock(
          block.items[i],
          delegates,
          showFrontmatter: showFrontmatter,
          allowHeadings: allowHeadings,
          options: options,
        )) {
          return false;
        }
      }
      return true;
    case ListItemNode():
      for (int i = 0; i < block.children.length; i++) {
        if (!isCanvasSupportedBlock(
          block.children[i],
          delegates,
          showFrontmatter: showFrontmatter,
          allowHeadings: allowHeadings,
          options: options,
        )) {
          return false;
        }
      }
      return true;
    case CodeBlockNode():
      if (delegates.diagramBuilder != null ||
          delegates.codeBlockBuilder != null) {
        return false;
      }
      if (delegates.enableBuiltInMermaid &&
          isMermaidFence(block, options: options)) {
        return false;
      }
      return true;
    case TableNode():
      // A table that left rows or columns out draws its notices on the
      // widget path.
      if (block.omissions.isNotEmpty) {
        return false;
      }
      if (tableHasRowspan(block) ||
          tableHoldsBlocks(block) ||
          block.captions.isNotEmpty) {
        return false;
      }
      // A cell whose code text holds a tab is drawn by the widget path,
      // whose cell leaves draw each such tab to the stop of its line at the
      // column's width; the canvas measures a cell once with no width limit.
      for (int i = 0; i < block.headers.length; i++) {
        final List<MarkdownInlineNode> cell = block.headers[i].children;
        if (!canBuildFastSimpleInlines(cell) || _holdsCodeTab(cell)) {
          return false;
        }
      }
      for (int r = 0; r < block.rows.length; r++) {
        final List<TableCellNode> row = block.rows[r];
        for (int c = 0; c < row.length; c++) {
          final List<MarkdownInlineNode> cell = row[c].children;
          if (!canBuildFastSimpleInlines(cell) || _holdsCodeTab(cell)) {
            return false;
          }
        }
      }
      return true;
    case AlertNode():
    case HtmlBlockNode():
    case DetailsBlockNode():
    case AlignedBlockNode():
    case FigureBlockNode():
    case MathBlockNode():
    case DefinitionListNode():
    case FootnoteDefinitionNode():
    case FootnoteSectionNode():
      return false;
  }
}

/// Whether a code span in [nodes], inlines [canBuildFastSimpleInlines]
/// accepts, holds a tab.
bool _holdsCodeTab(List<MarkdownInlineNode> nodes) {
  for (int i = 0; i < nodes.length; i++) {
    final MarkdownInlineNode node = nodes[i];
    switch (node) {
      case CodeSpanNode():
        if (node.literal.contains('\t')) {
          return true;
        }
      case EmphasisNode(:final List<MarkdownInlineNode> children):
      case StrongNode(:final List<MarkdownInlineNode> children):
      case StrikethroughNode(:final List<MarkdownInlineNode> children):
      case HighlightNode(:final List<MarkdownInlineNode> children):
        if (_holdsCodeTab(children)) {
          return true;
        }
      default:
        break;
    }
  }
  return false;
}

/// Direct leaf widget rendering streamed Markdown blocks on
/// [RenderMarkdownStreamingCanvas] without an intermediate [StatefulWidget]
/// shell.
final class MarkdownStreamingCanvasLeaf extends LeafRenderObjectWidget {
  /// Creates a [MarkdownStreamingCanvasLeaf].
  const MarkdownStreamingCanvasLeaf({
    super.key,
    required this.listenable,
    required this.ambientTheme,
    required this.environment,
    this.includePadding = true,
  });

  /// Streaming payload listenable driving direct `RenderBox` relayout.
  final ValueListenable<MarkdownStreamingCanvasPayload> listenable;

  /// Ambient theme resolved from enclosing `MarkdownTheme`.
  final MarkdownThemeData ambientTheme;

  /// Ambient text/selection/directionality environment.
  final MarkdownRenderEnvironment environment;

  /// Whether the payload's padding is laid out around the blocks; `false`
  /// when the host lays the padding out around this leaf itself.
  final bool includePadding;

  @override
  RenderMarkdownStreamingCanvas createRenderObject(BuildContext context) {
    return RenderMarkdownStreamingCanvas(
      listenable,
      ambientTheme,
      environment,
      includePadding: includePadding,
    );
  }

  @override
  void updateRenderObject(
    BuildContext context,
    RenderMarkdownStreamingCanvas renderObject,
  ) {
    renderObject.updateConfig(
      listenable: listenable,
      ambientTheme: ambientTheme,
      environment: environment,
      includePadding: includePadding,
    );
  }
}

/// Sliver adapter forwarding exact [SliverConstraints.scrollOffset] and
/// [SliverConstraints.remainingPaintExtent] to [RenderMarkdownStreamingCanvas]
/// so off-screen blocks are skipped during `paint()`.
final class MarkdownStreamingSliverAdapter
    extends SingleChildRenderObjectWidget {
  /// Creates a [MarkdownStreamingSliverAdapter].
  const MarkdownStreamingSliverAdapter({super.key, super.child});

  @override
  RenderSliverSingleBoxAdapter createRenderObject(BuildContext context) =>
      _RenderMarkdownStreamingSliver();
}

final class _RenderMarkdownStreamingSliver
    extends RenderSliverSingleBoxAdapter {
  @override
  void performLayout() {
    final RenderBox? c = child;
    if (c == null) {
      geometry = SliverGeometry.zero;
      return;
    }
    final SliverConstraints slConstraints = constraints;
    c.layout(slConstraints.asBoxConstraints(), parentUsesSize: true);
    final double childExtent = switch (slConstraints.axis) {
      Axis.horizontal => c.size.width,
      Axis.vertical => c.size.height,
    };
    final double paintedChildSize = calculatePaintOffset(
      slConstraints,
      from: 0.0,
      to: childExtent,
    );
    final double cacheExtent = calculateCacheOffset(
      slConstraints,
      from: 0.0,
      to: childExtent,
    );
    geometry = SliverGeometry(
      scrollExtent: childExtent,
      paintExtent: paintedChildSize,
      cacheExtent: cacheExtent,
      maxPaintExtent: childExtent,
      hitTestExtent: paintedChildSize,
      hasVisualOverflow:
          childExtent > slConstraints.remainingPaintExtent ||
          slConstraints.scrollOffset > 0.0,
    );
    setChildParentData(c, slConstraints, geometry!);
    if (c is RenderMarkdownStreamingCanvas) {
      c.updateViewportClipBand(
        slConstraints.scrollOffset,
        slConstraints.scrollOffset + slConstraints.remainingPaintExtent,
      );
    }
  }
}

final class _CanvasTextRun {
  const _CanvasTextRun({
    required this.painter,
    required this.dx,
    required this.dy,
    required this.plainText,
    this.overflowBlockId,
    this.outerOverflowBlockId,
  });

  final TextPainter painter;
  final double dx;
  final double dy;
  final String plainText;
  final String? overflowBlockId;
  final String? outerOverflowBlockId;

  double get width => painter.width;
  double get height => painter.height;
}

final class _HorizontalScrollRegion {
  const _HorizontalScrollRegion({
    required this.blockId,
    required this.slotIndex,
    required this.blockRect,
    required this.viewportLeft,
    required this.viewportWidth,
    required this.maxScrollOffset,
    required this.scrollbarRect,
    required this.bandTop,
    required this.bandBottom,
    this.isContainer = false,
  });

  final String blockId;
  final int slotIndex;
  final Rect blockRect;
  final double viewportLeft;
  final double viewportWidth;
  final double maxScrollOffset;
  final Rect scrollbarRect;
  final double bandTop;
  final double bandBottom;
  final bool isContainer;
}

final class _CanvasBlockScrollState {
  double scrollOffset = 0.0;
  bool isPanning = false;
  bool isThumbDragging = false;
  HorizontalOverflowPanRecognizer? panRecognizer;
  ScrollbarThumbDragRecognizer? thumbRecognizer;

  int get recognizerCount =>
      (panRecognizer != null ? 1 : 0) + (thumbRecognizer != null ? 1 : 0);

  void dispose() {
    isPanning = false;
    isThumbDragging = false;
    panRecognizer?.dispose();
    panRecognizer = null;
    thumbRecognizer?.dispose();
    thumbRecognizer = null;
  }
}

final class _CopyButtonTarget {
  const _CopyButtonTarget({
    required this.rect,
    required this.codeText,
    required this.blockId,
  });

  final Rect rect;
  final String codeText;
  final String blockId;
}

sealed class _CanvasNodeLayout {
  const _CanvasNodeLayout({
    required this.height,
    required this.totalRunCount,
    required this.totalCharCount,
  });

  final double height;
  final int totalRunCount;
  final int totalCharCount;

  /// Alphabetic baseline of this node's first leading text line in local
  /// coordinates, or `null` when the node has no leading text baseline.
  double? get firstBaseline => null;

  /// Whether this node or any descendant inside it overflows horizontally.
  bool get hasHorizontalOverflow => false;

  List<_CanvasTextRun> get textRuns;

  /// Appends the plain text of every text run, in [textRuns] order, to [out]
  /// without materialising run objects.
  void collectRunTexts(List<String> out) {
    final List<_CanvasTextRun> runs = textRuns;
    for (int i = 0; i < runs.length; i++) {
      out.add(runs[i].plainText);
    }
  }
}

final class _CanvasHeadingLayout extends _CanvasNodeLayout {
  _CanvasHeadingLayout({
    required super.height,
    required this.textRuns,
    required this.level,
    required this.painter,
    required this.width,
    required this.topPad,
    required this.dividerY,
    required this.dividerThickness,
  }) : super(
         totalRunCount: textRuns.length,
         totalCharCount: _CanvasTopBlockEntry._sumRunChars(textRuns),
       );

  @override
  final List<_CanvasTextRun> textRuns;
  final int level;
  final TextPainter? painter;
  final double width;
  final double topPad;

  /// The top of the heading rule, or null when the heading draws none.
  final double? dividerY;

  /// The rule's thickness, from the same heading chrome that reserves its
  /// height, so the painted rule fills exactly the room the layout gave it.
  final double dividerThickness;

  @override
  double? get firstBaseline {
    final TextPainter? tp = painter;
    return tp == null
        ? null
        : topPad + tp.computeDistanceToActualBaseline(TextBaseline.alphabetic);
  }
}

final class _CanvasParagraphLayout extends _CanvasNodeLayout {
  _CanvasParagraphLayout({
    required super.height,
    required this.textRuns,
    required this.painter,
  }) : super(
         totalRunCount: textRuns.length,
         totalCharCount: _CanvasTopBlockEntry._sumRunChars(textRuns),
       );

  @override
  final List<_CanvasTextRun> textRuns;
  final TextPainter? painter;

  @override
  double? get firstBaseline {
    final TextPainter? tp = painter;
    return (tp == null || textRuns.isEmpty)
        ? null
        : tp.computeDistanceToActualBaseline(TextBaseline.alphabetic);
  }
}

final class _CanvasThematicBreakLayout extends _CanvasNodeLayout {
  const _CanvasThematicBreakLayout({
    required super.height,
    required this.width,
    required this.topPadding,
    required this.thickness,
  }) : super(totalRunCount: 0, totalCharCount: 0);

  final double width;
  final double topPadding;
  final double thickness;

  @override
  List<_CanvasTextRun> get textRuns => const <_CanvasTextRun>[];
}

final class _CanvasBlockQuoteLayout extends _CanvasNodeLayout {
  _CanvasBlockQuoteLayout({
    required super.height,
    required this.textRuns,
    required this.blockId,
    required this.width,
    required this.contentWidth,
    required this.contentHeight,
    required this.childDx,
    required this.childMaxW,
    required this.childInMemoMode,
    required this.childOffsetsY,
    required this.children,
    required this.firstVisibleChildIndex,
    required this.backgroundColor,
    required this.borderColor,
    required this.hasHorizontalOverflow,
  }) : super(
         totalRunCount: textRuns.length,
         totalCharCount: _CanvasTopBlockEntry._sumRunChars(textRuns),
       );

  @override
  final List<_CanvasTextRun> textRuns;
  final String blockId;
  final double width;
  final double contentWidth;
  final double contentHeight;
  final double childDx;
  final double childMaxW;
  final bool childInMemoMode;
  final List<double> childOffsetsY;
  final List<_CanvasNodeLayout> children;
  final int firstVisibleChildIndex;
  final Color backgroundColor;
  final Color borderColor;

  @override
  final bool hasHorizontalOverflow;

  bool get overflowsHorizontally =>
      horizontalOverflowExtent(contentWidth, width) > 0.0;

  @override
  double? get firstBaseline {
    if (firstVisibleChildIndex < 0 ||
        firstVisibleChildIndex >= children.length) {
      return null;
    }
    final double? childBase = children[firstVisibleChildIndex].firstBaseline;
    return childBase == null
        ? null
        : childOffsetsY[firstVisibleChildIndex] + childBase;
  }
}

final class _CanvasListItemLayout {
  const _CanvasListItemLayout({
    required this.offsetY,
    required this.height,
    required this.isTaskItem,
    required this.taskChecked,
    required this.checkboxSize,
    required this.checkboxTop,
    required this.bulletShape,
    required this.bulletGeometry,
    required this.bulletCenterY,
    required this.markerPainter,
    required this.markerDx,
    this.markerDy = 0.0,
    required this.contentDx,
    required this.childOffsetsY,
    required this.children,
    required this.firstVisibleChildIndex,
    required this.runCount,
    required this.charCount,
    this.alignedBaseline,
    this.hasHorizontalOverflow = false,
    this.branch,
  });

  /// An item that starts a deep branch of its own, held whole by [layout],
  /// its list of one, which draws its marker and scrolls it sideways.
  _CanvasListItemLayout.branch(
    _CanvasListLayout layout, {
    required double offsetY,
  }) : this(
         offsetY: offsetY,
         height: layout.height,
         isTaskItem: false,
         taskChecked: false,
         checkboxSize: 0.0,
         checkboxTop: 0.0,
         bulletShape: null,
         bulletGeometry: null,
         bulletCenterY: 0.0,
         markerPainter: null,
         markerDx: 0.0,
         contentDx: 0.0,
         childOffsetsY: const <double>[0.0],
         children: <_CanvasNodeLayout>[layout],
         firstVisibleChildIndex: 0,
         runCount: layout.totalRunCount,
         charCount: layout.totalCharCount,
         alignedBaseline: layout.firstBaseline,
         hasHorizontalOverflow: layout.hasHorizontalOverflow,
         branch: layout,
       );

  /// This item at [offsetY] in its list.
  _CanvasListItemLayout movedTo(double offsetY) => offsetY == this.offsetY
      ? this
      : _CanvasListItemLayout(
          offsetY: offsetY,
          height: height,
          isTaskItem: isTaskItem,
          taskChecked: taskChecked,
          checkboxSize: checkboxSize,
          checkboxTop: checkboxTop,
          bulletShape: bulletShape,
          bulletGeometry: bulletGeometry,
          bulletCenterY: bulletCenterY,
          markerPainter: markerPainter,
          markerDx: markerDx,
          markerDy: markerDy,
          contentDx: contentDx,
          childOffsetsY: childOffsetsY,
          children: children,
          firstVisibleChildIndex: firstVisibleChildIndex,
          runCount: runCount,
          charCount: charCount,
          alignedBaseline: alignedBaseline,
          hasHorizontalOverflow: hasHorizontalOverflow,
          branch: branch,
        );

  /// The list of one that draws an item which starts a deep branch, or `null`
  /// for an item that draws its own marker beside [children].
  final _CanvasListLayout? branch;

  final double offsetY;
  final double height;
  final bool isTaskItem;
  final bool taskChecked;
  final double checkboxSize;
  final double checkboxTop;
  final MarkdownBulletShape? bulletShape;
  final BulletGeometry? bulletGeometry;
  final double bulletCenterY;
  final TextPainter? markerPainter;
  final double markerDx;
  final double markerDy;
  final double contentDx;
  final List<double> childOffsetsY;
  final List<_CanvasNodeLayout> children;
  final int firstVisibleChildIndex;
  final int runCount;
  final int charCount;
  final double? alignedBaseline;
  final bool hasHorizontalOverflow;
}

final class _CanvasListLayout extends _CanvasNodeLayout {
  _CanvasListLayout({
    required super.height,
    required this.prefixItems,
    required this.prefixCount,
    required this.prefixRunCount,
    required this.prefixCharCount,
    this.prefixHasHorizontalOverflow = false,
    required this.tailItems,
    this.orderedMarkerWidth = 0.0,
    this.blockId = '',
    this.viewportWidth = 0.0,
    this.contentWidth = 0.0,
    this.contentHeight = 0.0,
    this.isRtl = false,
    this.hasHorizontalOverflow = false,
    required super.totalRunCount,
    required super.totalCharCount,
  });

  static final _CanvasListLayout empty = _CanvasListLayout(
    height: 0.0,
    prefixItems: const <_CanvasListItemLayout>[],
    prefixCount: 0,
    prefixRunCount: 0,
    prefixCharCount: 0,
    tailItems: const <_CanvasListItemLayout>[],
    orderedMarkerWidth: 0.0,
    totalRunCount: 0,
    totalCharCount: 0,
  );

  final List<_CanvasListItemLayout> prefixItems;
  final int prefixCount;
  final int prefixRunCount;
  final int prefixCharCount;
  final bool prefixHasHorizontalOverflow;
  final List<_CanvasListItemLayout> tailItems;
  final double orderedMarkerWidth;
  final String blockId;
  final double viewportWidth;
  final double contentWidth;
  final double contentHeight;
  final bool isRtl;
  @override
  final bool hasHorizontalOverflow;
  List<_CanvasTextRun>? _cachedTextRuns;

  bool get overflowsHorizontally =>
      horizontalOverflowExtent(contentWidth, viewportWidth) > 0.0;

  @override
  double? get firstBaseline {
    if (itemCount == 0) {
      return null;
    }
    final _CanvasListItemLayout first = itemAt(0);
    return first.alignedBaseline == null
        ? null
        : first.offsetY + first.alignedBaseline!;
  }

  int get itemCount => prefixCount + tailItems.length;

  @pragma('vm:prefer-inline')
  _CanvasListItemLayout itemAt(int index) =>
      index < prefixCount ? prefixItems[index] : tailItems[index - prefixCount];

  @override
  void collectRunTexts(List<String> out) {
    final List<_CanvasTextRun>? cached = _cachedTextRuns;
    if (cached != null) {
      for (int i = 0; i < cached.length; i++) {
        out.add(cached[i].plainText);
      }
      return;
    }
    final int count = itemCount;
    for (int i = 0; i < count; i++) {
      final List<_CanvasNodeLayout> children = itemAt(i).children;
      for (int j = 0; j < children.length; j++) {
        children[j].collectRunTexts(out);
      }
    }
  }

  @override
  List<_CanvasTextRun> get textRuns {
    final List<_CanvasTextRun>? cached = _cachedTextRuns;
    if (cached != null) {
      return cached;
    }
    final int count = itemCount;
    if (count == 0) {
      return _cachedTextRuns = const <_CanvasTextRun>[];
    }
    final List<_CanvasTextRun> runs = <_CanvasTextRun>[];
    final bool overflows = overflowsHorizontally;
    final double baseShiftX = (overflows && isRtl)
        ? (viewportWidth - contentWidth)
        : 0.0;
    for (int i = 0; i < count; i++) {
      final _CanvasListItemLayout item = itemAt(i);
      for (int j = 0; j < item.children.length; j++) {
        final _CanvasNodeLayout cl = item.children[j];
        final double cy = item.childOffsetsY[j];
        final List<_CanvasTextRun> childRuns = cl.textRuns;
        for (int r = 0; r < childRuns.length; r++) {
          final _CanvasTextRun run = childRuns[r];
          final String? innerOverflow = run.overflowBlockId;
          runs.add(
            _CanvasTextRun(
              painter: run.painter,
              dx: baseShiftX + item.contentDx + run.dx,
              dy: item.offsetY + cy + run.dy,
              plainText: run.plainText,
              overflowBlockId: overflows
                  ? (innerOverflow ?? blockId)
                  : innerOverflow,
              outerOverflowBlockId: overflows && innerOverflow != null
                  ? blockId
                  : run.outerOverflowBlockId,
            ),
          );
        }
      }
    }
    return _cachedTextRuns = runs;
  }
}

final class _CanvasCodeBlockLayout extends _CanvasNodeLayout {
  _CanvasCodeBlockLayout({
    required super.height,
    required this.textRuns,
    required this.blockId,
    required this.width,
    required this.headerHeight,
    required this.badgeText,
    required this.badgePainter,
    required this.badgePillRect,
    required this.copyPainter,
    required this.copiedPainter,
    required this.copyRect,
    required this.codePainter,
    required this.codeText,
    required this.codeDx,
    required this.codeTop,
    required this.clipCode,
    required this.viewportWidth,
    required this.maxScrollOffset,
  }) : super(
         totalRunCount: textRuns.length,
         totalCharCount: _CanvasTopBlockEntry._sumRunChars(textRuns),
       );

  @override
  final List<_CanvasTextRun> textRuns;

  final String blockId;
  final double width;
  final double headerHeight;
  final String badgeText;
  final TextPainter badgePainter;
  final RRect badgePillRect;
  final TextPainter copyPainter;
  final TextPainter copiedPainter;
  final Rect copyRect;
  final TextPainter codePainter;
  final String codeText;
  final double codeDx;
  final double codeTop;
  final bool clipCode;
  final double viewportWidth;
  final double maxScrollOffset;

  @override
  bool get hasHorizontalOverflow => clipCode && maxScrollOffset > 0.0;
}

final class _CanvasTableCellLayout {
  const _CanvasTableCellLayout({
    required this.painter,
    required this.dx,
    required this.dy,
  });

  final TextPainter? painter;
  final double dx;
  final double dy;
}

final class _CanvasTableRowLayout {
  const _CanvasTableRowLayout({
    required this.top,
    required this.height,
    required this.fill,
    required this.cells,
    this.skipVerticalBorder = const <bool>[],
  });

  final double top;
  final double height;
  final Color? fill;
  final List<_CanvasTableCellLayout> cells;
  final List<bool> skipVerticalBorder;
}

final class _TableCellCache {
  _TableCellCache({
    required this.node,
    required this.col,
    required this.colspan,
    required this.isHeader,
    required this.alignment,
    required this.theme,
    required this.span,
    required this.plainText,
    required this.painter,
    required this.minW,
    required this.maxW,
    this.wrapWidth = double.infinity,
  });

  final TableCellNode node;
  final int col;
  final int colspan;
  final bool isHeader;
  final TableAlignment alignment;
  final MarkdownThemeData theme;
  final InlineSpan span;
  final String plainText;
  final TextPainter? painter;
  final double minW;
  final double maxW;
  double wrapWidth;
}

final class _CanvasTableLayout extends _CanvasNodeLayout {
  _CanvasTableLayout({
    required super.height,
    required this.blockId,
    required this.gridHeight,
    required this.textRuns,
    required this.totalWidth,
    required this.maxAvailableWidth,
    required this.colWidths,
    required this.rows,
    required this.cellCaches,
    this.tableStartX = 0.0,
    this.hasColspan = false,
  }) : super(
         totalRunCount: textRuns.length,
         totalCharCount: _CanvasTopBlockEntry._sumRunChars(textRuns),
       );

  @override
  final List<_CanvasTextRun> textRuns;
  final String blockId;
  final double gridHeight;
  final double totalWidth;
  final double maxAvailableWidth;
  final List<double> colWidths;
  final List<_CanvasTableRowLayout> rows;
  final List<List<_TableCellCache>> cellCaches;
  final double tableStartX;
  final bool hasColspan;

  @override
  bool get hasHorizontalOverflow =>
      horizontalOverflowExtent(totalWidth, maxAvailableWidth) > 0.0;
}

final class _CanvasTopBlockEntry {
  _CanvasTopBlockEntry({
    required this.id,
    required this.block,
    required this.top,
    required this.layout,
    required this.cumulativeEndChars,
    required this.slotIndex,
  }) : runCount = layout.totalRunCount,
       charCount = layout.totalCharCount;

  static int _sumRunChars(List<_CanvasTextRun> runs) {
    int total = 0;
    for (int i = 0; i < runs.length; i++) {
      if (i > 0) {
        total++;
      }
      total += runs[i].plainText.length;
    }
    return total;
  }

  static int nextCumulativeChars(int prevTotal, int runCount, int charCount) {
    if (runCount == 0) {
      return prevTotal;
    }
    return prevTotal > 0 ? prevTotal + 1 + charCount : charCount;
  }

  /// The [_ResolvedCanvasStyles.idOf] of [block].
  String id;
  MarkdownBlockNode block;
  double top;
  _CanvasNodeLayout layout;
  int runCount;
  int charCount;
  int cumulativeEndChars;
  int slotIndex;
}

final class _SelectableSlice {
  const _SelectableSlice({
    required this.painter,
    required this.offset,
    required this.plainText,
    required this.startOffset,
    required this.endOffset,
    required this.top,
    required this.bottom,
    this.overflowBlockId,
    this.outerOverflowBlockId,
  });

  final TextPainter painter;
  final Offset offset;
  final String plainText;
  final int startOffset;
  final int endOffset;
  final double top;
  final double bottom;
  final String? overflowBlockId;
  final String? outerOverflowBlockId;
}

/// High-speed leaf [RenderBox] painting plain and formatted Markdown streaming
/// documents directly from cached [TextPainter] block layouts with single
/// [Selectable] integration and zero widget-tree churn per chunk.
final class RenderMarkdownStreamingCanvas extends RenderBox
    implements MouseTrackerAnnotation {
  /// Creates a [RenderMarkdownStreamingCanvas].
  RenderMarkdownStreamingCanvas(
    this._listenable,
    this._ambientTheme,
    this._environment, {
    this._includePadding = true,
  }) {
    _registrar = _environment.selectionRegistrar;
    if (_registrar != null) {
      _selectable = _StreamingCanvasSelectable(this);
    }
  }

  ValueListenable<MarkdownStreamingCanvasPayload> _listenable;
  MarkdownThemeData _ambientTheme;
  MarkdownRenderEnvironment _environment;

  /// Whether the payload's padding is laid out around the blocks.
  bool _includePadding;
  SelectionRegistrar? _registrar;
  _StreamingCanvasSelectable? _selectable;

  final List<_CanvasTopBlockEntry> _entries = <_CanvasTopBlockEntry>[];
  final Map<String, _CanvasTopBlockEntry> _entriesById =
      <String, _CanvasTopBlockEntry>{};
  final List<_SelectableSlice> _slices = <_SelectableSlice>[];
  final List<_CopyButtonTarget> _copyTargets = <_CopyButtonTarget>[];
  final List<_HorizontalScrollRegion> _hScrollRegions =
      <_HorizontalScrollRegion>[];
  final Map<String, _HorizontalScrollRegion> _hScrollRegionsById =
      <String, _HorizontalScrollRegion>{};
  Map<String, _CanvasBlockScrollState>? _hScrollStates;
  String? _hoveredOverflowBlockId;
  String? _hoveredScrollbarBlockId;
  Set<int>? _dirtyPictureSlots;
  int _pictureBandReuseDepth = 0;
  final Set<String> _copiedBlockIds = <String>{};
  final Map<String, Timer> _copyTimers = <String, Timer>{};
  bool _pendingSemanticsUpdate = false;

  bool _slicesDirty = true;
  bool _copyTargetsDirty = true;
  bool _hScrollRegionsDirty = true;
  int _overflowingEntryCount = 0;

  /// Number of `_entries` walks performed by [_ensureHorizontalScrollRegions]
  /// in debug builds.
  @visibleForTesting
  int debugHorizontalScrollRegionScanCount = 0;
  int _totalSelectableLength = 0;
  String? _cachedPlainText;
  String? _cachedSemanticsLabel;
  String? _activeCopyPointerBlockId;

  double? _laidOutContentWidth;
  EdgeInsets? _laidOutPadding;
  MarkdownThemeData? _laidOutTheme;
  MarkdownRenderEnvironment? _laidOutEnv;
  bool? _laidOutSoftBreakAsHardBreak;
  bool? _laidOutHorizontalScrollbar;
  _ResolvedCanvasStyles? _styles;
  double _totalHeight = 0.0;
  bool _hasViewportBand = false;
  double _viewportClipTop = 0.0;
  double _viewportClipBottom = double.infinity;
  ui.Picture? _viewportPic;
  double _viewportPicClipTop = double.nan;
  double _viewportPicClipBottom = double.nan;
  double _viewportPicMaxBottom = -1.0;
  double _viewportPicPadLeft = double.nan;
  int _stablePaintHits = 0;
  int _debugViewportPictureFullRecordCount = 0;
  int _debugViewportPictureBandReuseCount = 0;
  int _debugLastPaintedBlockCount = 0;
  bool _pendingPaintAfterDrySync = false;
  bool _needsLayoutFlag = true;
  int _verifiedSettledStartIdx = 0;
  int _verifiedSettledRawEnd = 0;
  int _verifiedSettledVisibleEnd = 0;
  int _verifiedFirstVisibleRawIdx = -1;
  int _verifiedLastVisibleRawIdx = -1;
  bool _verifiedShowFrontmatter = false;

  /// Internal selectable handle exposed for package widget tests.
  @visibleForTesting
  Selectable? get debugSelectable => _selectable;

  /// Internal total selectable length exposed for package widget tests.
  @visibleForTesting
  int get debugTotalSelectableLength => _totalSelectableLength;

  /// Internal copy-button rects exposed for package widget tests.
  @visibleForTesting
  List<Rect> get debugCopyTargetRects {
    _ensureCopyTargets();
    return <Rect>[for (final _CopyButtonTarget t in _copyTargets) t.rect];
  }

  /// Overflowing horizontal scroll regions exposed for package widget tests.
  @visibleForTesting
  List<
    ({
      String blockId,
      Rect blockRect,
      Rect scrollbarRect,
      double maxScrollOffset,
      double scrollOffset,
    })
  >
  get debugHorizontalScrollRegions {
    _ensureHorizontalScrollRegions();
    return <
      ({
        String blockId,
        Rect blockRect,
        Rect scrollbarRect,
        double maxScrollOffset,
        double scrollOffset,
      })
    >[
      for (final _HorizontalScrollRegion r in _hScrollRegions)
        (
          blockId: r.blockId,
          blockRect: r.blockRect,
          scrollbarRect: r.scrollbarRect,
          maxScrollOffset: r.maxScrollOffset,
          scrollOffset: _scrollOffsetOf(r.blockId),
        ),
    ];
  }

  /// Current horizontal scroll offset for [blockId] exposed for package tests.
  @visibleForTesting
  double debugHorizontalScrollOffsetOf(String blockId) =>
      _scrollOffsetOf(blockId);

  /// Total lazily allocated horizontal scroll recognizers across all blocks.
  @visibleForTesting
  int get debugHorizontalScrollRecognizerCount {
    final Map<String, _CanvasBlockScrollState>? states = _hScrollStates;
    if (states == null || states.isEmpty) {
      return 0;
    }
    int total = 0;
    for (final _CanvasBlockScrollState s in states.values) {
      total += s.recognizerCount;
    }
    return total;
  }

  /// Number of tracked per-block horizontal scroll state entries.
  @visibleForTesting
  int get debugHorizontalScrollStateCount => _hScrollStates?.length ?? 0;

  /// Whether a cached viewport `ui.Picture` is currently populated.
  @visibleForTesting
  bool get debugHasViewportPicture => _viewportPic != null;

  /// Count of full viewport `ui.Picture` recordings performed.
  @visibleForTesting
  int get debugViewportPictureFullRecordCount =>
      _debugViewportPictureFullRecordCount;

  /// Count of band-reused viewport `ui.Picture` updates performed.
  @visibleForTesting
  int get debugViewportPictureBandReuseCount =>
      _debugViewportPictureBandReuseCount;

  /// Number of top-level blocks painted via `_paintLayout` on the last paint.
  @visibleForTesting
  int get debugLastPaintedBlockCount => _debugLastPaintedBlockCount;

  /// Number of pending dirty picture slots awaiting band-reuse repaint.
  @visibleForTesting
  int get debugDirtyPictureSlotCount => _dirtyPictureSlots?.length ?? 0;

  /// Whether the start touch selection handle `LeaderLayer` is active.
  @visibleForTesting
  bool get debugHasStartHandleLayer =>
      _selectable?._startHandleLayer.layer != null;

  /// Whether the end touch selection handle `LeaderLayer` is active.
  @visibleForTesting
  bool get debugHasEndHandleLayer => _selectable?._endHandleLayer.layer != null;

  /// List-item marker baseline metrics collected across laid-out canvas lists,
  /// exposed for package widget tests.
  @visibleForTesting
  List<
    ({
      double markerDy,
      double contentDy,
      double markerBaseline,
      double? firstBlockBaseline,
      double checkboxTop,
      double bulletCenterY,
      MarkdownBulletShape? bulletShape,
      BulletGeometry? bulletGeometry,
      double height,
      bool isTaskItem,
      bool isOrdered,
      String? markerText,
    })
  >
  get debugListItemBaselines {
    final List<
      ({
        double markerDy,
        double contentDy,
        double markerBaseline,
        double? firstBlockBaseline,
        double checkboxTop,
        double bulletCenterY,
        MarkdownBulletShape? bulletShape,
        BulletGeometry? bulletGeometry,
        double height,
        bool isTaskItem,
        bool isOrdered,
        String? markerText,
      })
    >
    out =
        <
          ({
            double markerDy,
            double contentDy,
            double markerBaseline,
            double? firstBlockBaseline,
            double checkboxTop,
            double bulletCenterY,
            MarkdownBulletShape? bulletShape,
            BulletGeometry? bulletGeometry,
            double height,
            bool isTaskItem,
            bool isOrdered,
            String? markerText,
          })
        >[];
    final _ResolvedCanvasStyles? styles = _styles;
    final double baseBodyBaseline = styles?.bodyBaseline ?? 0.0;
    void visit(_CanvasNodeLayout layout) {
      if (layout is _CanvasBlockQuoteLayout) {
        for (int i = 0; i < layout.children.length; i++) {
          visit(layout.children[i]);
        }
      } else if (layout is _CanvasListLayout) {
        final int count = layout.itemCount;
        for (int i = 0; i < count; i++) {
          final _CanvasListItemLayout item = layout.itemAt(i);
          final _CanvasListLayout? branch = item.branch;
          if (branch != null) {
            visit(branch);
            continue;
          }
          final int firstVis = item.firstVisibleChildIndex;
          final double contentDy =
              firstVis >= 0 && firstVis < item.childOffsetsY.length
              ? item.childOffsetsY[firstVis]
              : (item.childOffsetsY.isEmpty ? 0.0 : item.childOffsetsY.first);
          final double? childBase =
              firstVis >= 0 && firstVis < item.children.length
              ? item.children[firstVis].firstBaseline
              : null;
          final double? firstBase = childBase == null
              ? null
              : contentDy + childBase;
          final double mBase = item.isTaskItem
              ? item.markerDy + baseBodyBaseline
              : (item.markerPainter != null
                    ? item.markerDy +
                          item.markerPainter!.computeDistanceToActualBaseline(
                            TextBaseline.alphabetic,
                          )
                    : item.markerDy +
                          (item.bulletGeometry?.baseline ?? baseBodyBaseline));
          out.add((
            markerDy: item.markerDy,
            contentDy: contentDy,
            markerBaseline: mBase,
            firstBlockBaseline: firstBase,
            checkboxTop: item.checkboxTop,
            bulletCenterY: item.bulletCenterY,
            bulletShape: item.bulletShape,
            bulletGeometry: item.bulletGeometry,
            height: item.height,
            isTaskItem: item.isTaskItem,
            isOrdered: item.markerPainter != null,
            markerText: item.markerPainter?.plainText,
          ));
          for (int j = 0; j < item.children.length; j++) {
            visit(item.children[j]);
          }
        }
      }
    }

    for (int i = 0; i < _entries.length; i++) {
      visit(_entries[i].layout);
    }
    return out;
  }

  /// Paints every laid-out entry directly onto [canvas] at [Offset.zero]
  /// without picture caching, for inspecting painted geometry in package tests.
  @visibleForTesting
  void debugPaintDirect(Canvas canvas) {
    final _ResolvedCanvasStyles? styles = _styles;
    if (styles == null) {
      return;
    }
    final EdgeInsets pad =
        _laidOutPadding ?? _paddingFor(_listenable.value, _textDirection);
    for (int i = 0; i < _entries.length; i++) {
      final _CanvasTopBlockEntry entry = _entries[i];
      _paintLayout(
        canvas,
        entry.layout,
        Offset(pad.left, entry.top),
        styles,
        0.0,
        _totalHeight,
      );
    }
  }

  /// The painted box of every blockquote in the laid-out block at top-level
  /// [slotIndex], in layout order (each quote before the quotes inside it),
  /// relative to that block's top-left corner and before any horizontal
  /// scroll, or an empty list when [slotIndex] is out of range.
  @visibleForTesting
  List<Rect> debugBlockQuoteRects(int slotIndex) {
    if (slotIndex < 0 || slotIndex >= _entries.length) {
      return const <Rect>[];
    }
    final List<Rect> out = <Rect>[];
    void visit(_CanvasNodeLayout layout, Offset origin) {
      if (layout is _CanvasBlockQuoteLayout) {
        final bool overflows = layout.overflowsHorizontally;
        out.add(
          origin &
              Size(
                overflows ? layout.contentWidth : layout.width,
                overflows ? layout.contentHeight : layout.height,
              ),
        );
        for (int i = 0; i < layout.children.length; i++) {
          visit(
            layout.children[i],
            origin + Offset(layout.childDx, layout.childOffsetsY[i]),
          );
        }
      } else if (layout is _CanvasListLayout) {
        for (int i = 0; i < layout.itemCount; i++) {
          final _CanvasListItemLayout item = layout.itemAt(i);
          for (int j = 0; j < item.children.length; j++) {
            visit(
              item.children[j],
              origin +
                  Offset(item.contentDx, item.offsetY + item.childOffsetsY[j]),
            );
          }
        }
      }
    }

    visit(_entries[slotIndex].layout, Offset.zero);
    return out;
  }

  /// Resolved column widths of the laid-out table at top-level [slotIndex], or
  /// an empty list when [slotIndex] is out of range or does not hold a table.
  @visibleForTesting
  List<double> debugTableColumnWidths(int slotIndex) {
    if (slotIndex < 0 || slotIndex >= _entries.length) {
      return const <double>[];
    }
    final _CanvasNodeLayout layout = _entries[slotIndex].layout;
    if (layout is! _CanvasTableLayout) {
      return const <double>[];
    }
    return List<double>.unmodifiable(layout.colWidths);
  }

  /// Resolved row heights of the laid-out table at top-level [slotIndex], or
  /// an empty list when [slotIndex] is out of range or does not hold a table.
  @visibleForTesting
  List<double> debugTableRowHeights(int slotIndex) {
    if (slotIndex < 0 || slotIndex >= _entries.length) {
      return const <double>[];
    }
    final _CanvasNodeLayout layout = _entries[slotIndex].layout;
    if (layout is! _CanvasTableLayout) {
      return const <double>[];
    }
    return List<double>.unmodifiable(<double>[
      for (final _CanvasTableRowLayout row in layout.rows) row.height,
    ]);
  }

  /// Laid-out table summary metrics at top-level [slotIndex], or `null` when
  /// [slotIndex] is out of range or does not hold a table.
  @visibleForTesting
  ({
    double totalWidth,
    double gridHeight,
    double height,
    bool hasHorizontalOverflow,
  })?
  debugTableMetrics(int slotIndex) {
    if (slotIndex < 0 || slotIndex >= _entries.length) {
      return null;
    }
    final _CanvasNodeLayout layout = _entries[slotIndex].layout;
    if (layout is! _CanvasTableLayout) {
      return null;
    }
    return (
      totalWidth: layout.totalWidth,
      gridHeight: layout.gridHeight,
      height: layout.height,
      hasHorizontalOverflow: layout.hasHorizontalOverflow,
    );
  }

  /// Laid-out per-cell painter widths and target wrap widths for each row of
  /// the table at top-level [slotIndex], or an empty list when [slotIndex] is
  /// out of range or does not hold a table.
  @visibleForTesting
  List<List<({double painterWidth, double wrapWidth, int col, int colspan})>>
  debugTableCellLayoutMetrics(int slotIndex) {
    if (slotIndex < 0 || slotIndex >= _entries.length) {
      return const <
        List<({double painterWidth, double wrapWidth, int col, int colspan})>
      >[];
    }
    final _CanvasNodeLayout layout = _entries[slotIndex].layout;
    if (layout is! _CanvasTableLayout) {
      return const <
        List<({double painterWidth, double wrapWidth, int col, int colspan})>
      >[];
    }
    return <
      List<({double painterWidth, double wrapWidth, int col, int colspan})>
    >[
      for (final List<_TableCellCache> row in layout.cellCaches)
        <({double painterWidth, double wrapWidth, int col, int colspan})>[
          for (final _TableCellCache cell in row)
            (
              painterWidth: cell.painter?.width ?? 0.0,
              wrapWidth: cell.wrapWidth,
              col: cell.col,
              colspan: cell.colspan,
            ),
        ],
    ];
  }

  /// The painter of the first text run whose plain text is [plainText],
  /// exposed for package widget tests.
  @visibleForTesting
  TextPainter debugTextRunPainter(String plainText) {
    _ensureSlices();
    return _slices
        .firstWhere((_SelectableSlice s) => s.plainText == plainText)
        .painter;
  }

  /// Internal text runs (plain text, span, canvas offset, width, and line
  /// count) exposed for package widget tests.
  @visibleForTesting
  List<
    ({
      String plainText,
      InlineSpan? span,
      Offset offset,
      double width,
      int lineCount,
    })
  >
  get debugTextRuns {
    _ensureSlices();
    return <
      ({
        String plainText,
        InlineSpan? span,
        Offset offset,
        double width,
        int lineCount,
      })
    >[
      for (final _SelectableSlice s in _slices)
        (
          plainText: s.plainText,
          span: s.painter.text,
          offset: s.offset,
          width: s.painter.width,
          lineCount: s.painter.computeLineMetrics().length,
        ),
    ];
  }

  /// The insets laid out around [payload]'s blocks: none when the host lays
  /// the padding out itself, otherwise the payload's padding with its top
  /// and bottom as the payload's flags include them.
  EdgeInsets _paddingFor(
    MarkdownStreamingCanvasPayload payload,
    TextDirection direction,
  ) {
    if (!_includePadding) {
      return EdgeInsets.zero;
    }
    final EdgeInsetsGeometry padding = payload.padding;
    final EdgeInsets resolved = padding is EdgeInsets
        ? padding
        : padding.resolve(direction);
    if (payload.includeTopPadding && payload.includeBottomPadding) {
      return resolved;
    }
    return EdgeInsets.fromLTRB(
      resolved.left,
      payload.includeTopPadding ? resolved.top : 0.0,
      resolved.right,
      payload.includeBottomPadding ? resolved.bottom : 0.0,
    );
  }

  static void _collectLiveNodePainters(
    _CanvasNodeLayout layout,
    Set<TextPainter> out,
  ) {
    switch (layout) {
      case _CanvasHeadingLayout():
        final TextPainter? tp = layout.painter;
        if (tp != null) {
          out.add(tp);
        }
      case _CanvasParagraphLayout():
        final TextPainter? tp = layout.painter;
        if (tp != null) {
          out.add(tp);
        }
      case _CanvasThematicBreakLayout():
        return;
      case _CanvasBlockQuoteLayout():
        for (int i = 0; i < layout.children.length; i++) {
          _collectLiveNodePainters(layout.children[i], out);
        }
      case _CanvasListLayout():
        final int count = layout.itemCount;
        for (int i = 0; i < count; i++) {
          final List<_CanvasNodeLayout> children = layout.itemAt(i).children;
          for (int j = 0; j < children.length; j++) {
            _collectLiveNodePainters(children[j], out);
          }
        }
      case _CanvasCodeBlockLayout():
        out.add(layout.codePainter);
      case _CanvasTableLayout():
        for (int r = 0; r < layout.cellCaches.length; r++) {
          final List<_TableCellCache> row = layout.cellCaches[r];
          for (int c = 0; c < row.length; c++) {
            final TextPainter? tp = row[c].painter;
            if (tp != null) {
              out.add(tp);
            }
          }
        }
    }
  }

  static void _disposeNodeLayout(
    _CanvasNodeLayout layout, {
    Set<TextPainter>? keep,
  }) {
    switch (layout) {
      case _CanvasHeadingLayout():
        final TextPainter? tp = layout.painter;
        if (tp != null && (keep == null || keep.add(tp))) {
          tp.dispose();
        }
      case _CanvasParagraphLayout():
        final TextPainter? tp = layout.painter;
        if (tp != null && (keep == null || keep.add(tp))) {
          tp.dispose();
        }
      case _CanvasThematicBreakLayout():
        return;
      case _CanvasBlockQuoteLayout():
        for (int i = 0; i < layout.children.length; i++) {
          _disposeNodeLayout(layout.children[i], keep: keep);
        }
      case _CanvasListLayout():
        final int count = layout.itemCount;
        for (int i = 0; i < count; i++) {
          final List<_CanvasNodeLayout> children = layout.itemAt(i).children;
          for (int j = 0; j < children.length; j++) {
            _disposeNodeLayout(children[j], keep: keep);
          }
        }
      case _CanvasCodeBlockLayout():
        if (keep == null || keep.add(layout.codePainter)) {
          layout.codePainter.dispose();
        }
      case _CanvasTableLayout():
        for (int r = 0; r < layout.cellCaches.length; r++) {
          final List<_TableCellCache> row = layout.cellCaches[r];
          for (int c = 0; c < row.length; c++) {
            final TextPainter? tp = row[c].painter;
            if (tp != null && (keep == null || keep.add(tp))) {
              tp.dispose();
            }
          }
        }
    }
  }

  static void _disposeSupersededListTail(
    _CanvasListLayout oldLayout,
    _CanvasListLayout nextLayout,
  ) {
    if (oldLayout.tailItems.isEmpty) {
      return;
    }
    final Set<TextPainter> liveTailPainters = Set<TextPainter>.identity();
    for (int g = oldLayout.prefixCount; g < nextLayout.prefixCount; g++) {
      final List<_CanvasNodeLayout> children =
          nextLayout.prefixItems[g].children;
      for (int j = 0; j < children.length; j++) {
        _collectLiveNodePainters(children[j], liveTailPainters);
      }
    }
    for (int t = 0; t < nextLayout.tailItems.length; t++) {
      final List<_CanvasNodeLayout> children = nextLayout.tailItems[t].children;
      for (int j = 0; j < children.length; j++) {
        _collectLiveNodePainters(children[j], liveTailPainters);
      }
    }
    for (int t = 0; t < oldLayout.tailItems.length; t++) {
      final List<_CanvasNodeLayout> children = oldLayout.tailItems[t].children;
      for (int j = 0; j < children.length; j++) {
        _disposeNodeLayout(children[j], keep: liveTailPainters);
      }
    }
  }

  void _resetVerifiedSettledPrefix() {
    _verifiedSettledStartIdx = 0;
    _verifiedSettledRawEnd = 0;
    _verifiedSettledVisibleEnd = 0;
    _verifiedFirstVisibleRawIdx = -1;
    _verifiedLastVisibleRawIdx = -1;
    _verifiedShowFrontmatter = false;
  }

  void _disposeAllEntries() {
    if (_entries.isNotEmpty) {
      final Set<TextPainter> seen = Set<TextPainter>.identity();
      for (int i = 0; i < _entries.length; i++) {
        _disposeNodeLayout(_entries[i].layout, keep: seen);
      }
      _entries.clear();
    }
    _overflowingEntryCount = 0;
    _resetVerifiedSettledPrefix();
  }

  @override
  void markNeedsLayout() {
    _needsLayoutFlag = true;
    super.markNeedsLayout();
  }

  void _invalidateViewportPicture() {
    _viewportPic?.dispose();
    _viewportPic = null;
    _viewportPicMaxBottom = -1.0;
    _stablePaintHits = 0;
    _pictureBandReuseDepth = 0;
    _dirtyPictureSlots?.clear();
  }

  /// Updates exact visible vertical band from enclosing sliver constraints so
  /// off-screen blocks are culled cleanly during `paint()`.
  void updateViewportClipBand(double top, double bottom) {
    _hasViewportBand = true;
    _viewportClipTop = top;
    _viewportClipBottom = bottom;
  }

  MarkdownThemeData get _effectiveTheme =>
      _listenable.value.themeOverride ?? _ambientTheme;

  TextDirection get _textDirection => _environment.textDirection;

  Color get _effectiveSelectionColor =>
      _environment.selectionColor ?? const Color(0x6633B5E5);

  /// Updates constructor-delivered dependencies from `_MarkdownStreamingCanvasLeaf`.
  void updateConfig({
    required ValueListenable<MarkdownStreamingCanvasPayload> listenable,
    required MarkdownThemeData ambientTheme,
    required MarkdownRenderEnvironment environment,
    bool includePadding = true,
  }) {
    final bool listenableChanged = !identical(_listenable, listenable);
    final bool paddingChanged = _includePadding != includePadding;
    _includePadding = includePadding;
    final bool themeChanged = _ambientTheme != ambientTheme;
    final bool envChanged = _environment != environment;
    final bool registrarChanged = !identical(
      _registrar,
      environment.selectionRegistrar,
    );

    if (listenableChanged) {
      if (attached) {
        _listenable.removeListener(_onPayloadChanged);
      }
      _listenable = listenable;
      if (attached) {
        _listenable.addListener(_onPayloadChanged);
      }
    }

    _ambientTheme = ambientTheme;
    _environment = environment;

    if (registrarChanged) {
      _registrar = environment.selectionRegistrar;
      if (_registrar == null) {
        _selectable?.registrar = null;
        _selectable?.dispose();
        _selectable = null;
        markNeedsCompositingBitsUpdate();
      } else {
        final _StreamingCanvasSelectable selectable = _selectable ??=
            _StreamingCanvasSelectable(this);
        if (attached) {
          selectable.registrar = _registrar;
        }
      }
    }

    if (listenableChanged || themeChanged || envChanged || paddingChanged) {
      markNeedsLayout();
    }
  }

  void _onPayloadChanged() {
    if (attached) {
      markNeedsLayout();
    }
  }

  bool _hasActiveThumbDrag() {
    final Map<String, _CanvasBlockScrollState>? states = _hScrollStates;
    if (states == null || states.isEmpty) {
      return false;
    }
    for (final _CanvasBlockScrollState s in states.values) {
      if (s.isThumbDragging) {
        return true;
      }
    }
    return false;
  }

  @override
  MouseCursor get cursor {
    if (_hoveredScrollbarBlockId != null || _hasActiveThumbDrag()) {
      return SystemMouseCursors.basic;
    }
    return _registrar != null ? SystemMouseCursors.text : MouseCursor.defer;
  }

  @override
  PointerEnterEventListener? get onEnter => null;

  @override
  PointerExitEventListener? get onExit => _handleMouseExit;

  void _handleMouseExit(PointerEvent event) {
    final String? prevOverflow = _hoveredOverflowBlockId;
    final String? prevScrollbar = _hoveredScrollbarBlockId;
    if (prevOverflow == null && prevScrollbar == null) {
      return;
    }
    _hoveredOverflowBlockId = null;
    _hoveredScrollbarBlockId = null;
    if (prevOverflow != null) {
      _markBlockPictureSlotDirty(prevOverflow);
    }
    if (prevScrollbar != null && prevScrollbar != prevOverflow) {
      _markBlockPictureSlotDirty(prevScrollbar);
    }
    if (attached) {
      markNeedsPaint();
    }
  }

  @override
  bool get validForMouseTracker => attached;

  @override
  bool get alwaysNeedsCompositing => _selectable?.hasHandleLayers ?? false;

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _listenable.addListener(_onPayloadChanged);
    PaintingBinding.instance.systemFonts.addListener(_handleSystemFontsChange);
    if (_registrar != null) {
      (_selectable ??= _StreamingCanvasSelectable(this)).registrar = _registrar;
    }
  }

  @override
  void detach() {
    _listenable.removeListener(_onPayloadChanged);
    PaintingBinding.instance.systemFonts.removeListener(
      _handleSystemFontsChange,
    );
    _hoveredOverflowBlockId = null;
    _hoveredScrollbarBlockId = null;
    _selectable?.registrar = null;
    _selectable?.clearHandleLayers();
    super.detach();
  }

  @override
  void dispose() {
    _invalidateViewportPicture();
    _disposeHorizontalScrollStates();
    _hScrollRegions.clear();
    _hScrollRegionsById.clear();
    _dirtyPictureSlots = null;
    for (final Timer timer in _copyTimers.values) {
      timer.cancel();
    }
    _copyTimers.clear();
    _copiedBlockIds.clear();
    _selectable?.dispose();
    _selectable = null;
    _disposeAllEntries();
    _styles?.dispose();
    _styles = null;
    _entriesById.clear();
    _slices.clear();
    _copyTargets.clear();
    super.dispose();
  }

  void _disposeHorizontalScrollStates() {
    final Map<String, _CanvasBlockScrollState>? states = _hScrollStates;
    if (states != null) {
      for (final _CanvasBlockScrollState s in states.values) {
        s.dispose();
      }
      states.clear();
      _hScrollStates = null;
    }
    _hoveredOverflowBlockId = null;
    _hoveredScrollbarBlockId = null;
  }

  void _handleSystemFontsChange() {
    _laidOutTheme = null;
    markNeedsLayout();
  }

  void _ensureLayoutSynced(double maxWidth) {
    final MarkdownStreamingCanvasPayload payload = _listenable.value;
    final MarkdownThemeData theme = payload.themeOverride ?? _ambientTheme;
    final MarkdownRenderEnvironment env = _environment;
    final EdgeInsets pad = _paddingFor(payload, env.textDirection);
    final double availWidth = maxWidth.isFinite ? maxWidth : 800.0;
    final double contentWidth = math.max(0.0, availWidth - pad.horizontal);
    final List<MarkdownBlockNode> rawBlocks = payload.document.blocks;
    final int count = rawBlocks.length;
    final int startIdx = payload.startBlockIndex.clamp(0, count);
    final bool softBreakAsHardBreak =
        payload.document.options.softBreakAsHardBreak;
    final bool horizontalScrollbar = payload.renderOptions.horizontalScrollbar;

    final bool stylesInvalid =
        _laidOutTheme != theme ||
        !identical(_styles?.stream, payload.stream) ||
        _laidOutEnv != env ||
        _laidOutSoftBreakAsHardBreak != softBreakAsHardBreak ||
        _laidOutHorizontalScrollbar != horizontalScrollbar;
    final bool configInvalid =
        stylesInvalid ||
        _laidOutContentWidth != contentWidth ||
        _laidOutPadding != pad;

    final MarkdownStreamIdentity? drawnStream = _styles?.stream;
    if (drawnStream != null &&
        !identical(drawnStream.activity, payload.stream.activity)) {
      _disposeHorizontalScrollStates();
    }
    if (stylesInvalid || _styles == null) {
      _styles?.dispose();
      _styles = _ResolvedCanvasStyles(
        theme: theme,
        env: env,
        stream: payload.stream,
        softBreakAsHardBreak: softBreakAsHardBreak,
        horizontalScrollbar: horizontalScrollbar,
      );
    }

    _laidOutContentWidth = contentWidth;
    _laidOutPadding = pad;
    _laidOutTheme = theme;
    _laidOutEnv = env;
    _laidOutSoftBreakAsHardBreak = softBreakAsHardBreak;
    _laidOutHorizontalScrollbar = horizontalScrollbar;

    if (startIdx >= count) {
      final bool hadContent =
          _entries.isNotEmpty || _totalSelectableLength != 0;
      _disposeAllEntries();
      _disposeHorizontalScrollStates();
      _entriesById.clear();
      _invalidateViewportPicture();
      _totalHeight = pad.vertical;
      _totalSelectableLength = 0;
      _slices.clear();
      _copyTargets.clear();
      _hScrollRegions.clear();
      _hScrollRegionsById.clear();
      _slicesDirty = false;
      _copyTargetsDirty = false;
      _hScrollRegionsDirty = false;
      _cachedPlainText = '';
      _cachedSemanticsLabel = '';
      if (hadContent) {
        _selectable?.didUpdateContent();
        _pendingPaintAfterDrySync = true;
        _pendingSemanticsUpdate = true;
      }
      return;
    }

    if (stylesInvalid) {
      _disposeAllEntries();
      _entriesById.clear();
      _invalidateViewportPicture();
    } else if (configInvalid) {
      _resetVerifiedSettledPrefix();
      _invalidateViewportPicture();
    }

    final int settledEnd = payload.settledPrefixCount.clamp(startIdx, count);
    int firstDirty = 0;
    int firstDirtyRawIdx = startIdx;
    if (!configInvalid) {
      if (_verifiedSettledRawEnd > startIdx &&
          settledEnd >= _verifiedSettledRawEnd &&
          startIdx == _verifiedSettledStartIdx &&
          payload.showFrontmatter == _verifiedShowFrontmatter &&
          _verifiedSettledVisibleEnd > 0 &&
          _verifiedSettledVisibleEnd <= _entries.length &&
          _verifiedFirstVisibleRawIdx >= startIdx &&
          _verifiedLastVisibleRawIdx < _verifiedSettledRawEnd &&
          identical(
            _entries[0].block,
            rawBlocks[_verifiedFirstVisibleRawIdx],
          ) &&
          identical(
            _entries[_verifiedSettledVisibleEnd - 1].block,
            rawBlocks[_verifiedLastVisibleRawIdx],
          )) {
        firstDirty = _verifiedSettledVisibleEnd;
        firstDirtyRawIdx = _verifiedSettledRawEnd;
      }
      int visibleIdx = firstDirty;
      for (int i = firstDirtyRawIdx; i < count; i++) {
        final MarkdownBlockNode b = rawBlocks[i];
        if (!payload.showFrontmatter && b is FrontmatterNode) {
          firstDirtyRawIdx = i + 1;
          continue;
        }
        if (visibleIdx < _entries.length &&
            identical(_entries[visibleIdx].block, b)) {
          visibleIdx++;
          firstDirtyRawIdx = i + 1;
          continue;
        }
        break;
      }
      firstDirty = visibleIdx;
    }

    if (!configInvalid &&
        firstDirtyRawIdx == count &&
        firstDirty == _entries.length) {
      _syncVerifiedSettledPrefix(
        rawBlocks: rawBlocks,
        startIdx: startIdx,
        settledEnd: settledEnd,
        showFrontmatter: payload.showFrontmatter,
      );
      return;
    }

    final double blockSpacing = theme.blockSpacing;
    final BlockGapContext topGapContext = BlockGapContext.blockContainer(
      blockSpacing,
      theme: theme,
    );
    final VisibleBlocks visible = VisibleBlocks(
      rawBlocks,
      showFrontmatter: payload.showFrontmatter,
      fallbackOptions: payload.document.options,
    );
    final int prevEntriesLen = _entries.length;
    double y = firstDirty == 0
        ? pad.top
        : _entries[firstDirty - 1].top + _entries[firstDirty - 1].layout.height;
    int lastVisibleRawIdx = -1;
    if (firstDirty > 0) {
      for (int k = firstDirtyRawIdx - 1; k >= startIdx; k--) {
        if (!payload.showFrontmatter && rawBlocks[k] is FrontmatterNode) {
          continue;
        }
        if (!visible.isEmptyAt(k)) {
          lastVisibleRawIdx = k;
          break;
        }
      }
    }
    int totalLen = firstDirty == 0
        ? 0
        : _entries[firstDirty - 1].cumulativeEndChars;

    final _ResolvedCanvasStyles styles = _styles!;
    bool anyVisualChange = configInvalid;
    double dirtyMinTop = configInvalid ? 0.0 : double.infinity;
    List<_CanvasNodeLayout>? supersededLayouts;

    int visibleIdx = firstDirty;
    for (int i = firstDirtyRawIdx; i < count; i++) {
      final MarkdownBlockNode b = rawBlocks[i];
      if (!payload.showFrontmatter && b is FrontmatterNode) {
        continue;
      }
      final bool isEmpty = visible.isEmptyAt(i);
      if (!isEmpty) {
        if (lastVisibleRawIdx >= 0) {
          y += blockGap(
            topGapContext,
            rawBlocks[lastVisibleRawIdx],
            i > lastVisibleRawIdx + 1
                ? rawBlocks.sublist(lastVisibleRawIdx + 1, i)
                : const <MarkdownBlockNode>[],
            b,
            showFrontmatter: payload.showFrontmatter,
            fallbackOptions: payload.document.options,
          );
        } else if (i > startIdx) {
          y += blockGap(
            topGapContext,
            null,
            rawBlocks.sublist(startIdx, i),
            b,
            showFrontmatter: payload.showFrontmatter,
            fallbackOptions: payload.document.options,
          );
        }
      }
      final _CanvasTopBlockEntry? oldSlot = visibleIdx < prevEntriesLen
          ? _entries[visibleIdx]
          : null;
      final String id = styles.idOf(b);
      final _CanvasTopBlockEntry? rawPrev = _entriesById[id];
      final _CanvasTopBlockEntry? prev =
          rawPrev != null && rawPrev.slotIndex >= visibleIdx && rawPrev.id == id
          ? rawPrev
          : null;
      final _CanvasNodeLayout layout;
      if (!configInvalid &&
          prev != null &&
          (identical(prev.block, b) ||
              (prev.block.span.length == b.span.length &&
                  _sameCanvasBlock(prev.block, b)))) {
        layout = prev.layout;
      } else {
        layout = styles.layoutBlock(
          b,
          contentWidth,
          listDepth: 0,
          previousNode: stylesInvalid ? null : prev?.block,
          previousLayout: stylesInvalid ? null : prev?.layout,
        );
      }

      if (oldSlot != null &&
          identical(layout, oldSlot.layout) &&
          oldSlot.top == y &&
          oldSlot.id == id) {
        oldSlot
          ..block = b
          ..slotIndex = visibleIdx;
        totalLen = oldSlot.cumulativeEndChars;
        _entriesById[id] = oldSlot;
      } else {
        anyVisualChange = true;
        if (y < dirtyMinTop) {
          dirtyMinTop = y;
        }
        final int runCount = layout.totalRunCount;
        final int charCount = layout.totalCharCount;
        totalLen = _CanvasTopBlockEntry.nextCumulativeChars(
          totalLen,
          runCount,
          charCount,
        );
        if (oldSlot != null) {
          if (!identical(layout, oldSlot.layout)) {
            if (oldSlot.layout.hasHorizontalOverflow) {
              _overflowingEntryCount--;
              assert(_overflowingEntryCount >= 0);
            }
            if (layout.hasHorizontalOverflow) {
              _overflowingEntryCount++;
            }
            final _CanvasNodeLayout oldLayout = oldSlot.layout;
            if (identical(prev, oldSlot) &&
                oldLayout is _CanvasListLayout &&
                layout is _CanvasListLayout &&
                identical(oldLayout.prefixItems, layout.prefixItems) &&
                layout.prefixCount >= oldLayout.prefixCount) {
              _disposeSupersededListTail(oldLayout, layout);
            } else {
              final bool reusedLeafPainter =
                  identical(prev, oldSlot) &&
                  ((oldLayout is _CanvasParagraphLayout &&
                          layout is _CanvasParagraphLayout &&
                          (oldLayout.painter == null ||
                              identical(oldLayout.painter, layout.painter))) ||
                      (oldLayout is _CanvasHeadingLayout &&
                          layout is _CanvasHeadingLayout &&
                          (oldLayout.painter == null ||
                              identical(oldLayout.painter, layout.painter))) ||
                      (oldLayout is _CanvasCodeBlockLayout &&
                          layout is _CanvasCodeBlockLayout &&
                          identical(
                            oldLayout.codePainter,
                            layout.codePainter,
                          )));
              if (!reusedLeafPainter) {
                (supersededLayouts ??= <_CanvasNodeLayout>[]).add(oldLayout);
              }
            }
          }
          oldSlot
            ..id = id
            ..block = b
            ..top = y
            ..layout = layout
            ..runCount = runCount
            ..charCount = charCount
            ..cumulativeEndChars = totalLen
            ..slotIndex = visibleIdx;
          _entriesById[id] = oldSlot;
        } else {
          final _CanvasTopBlockEntry entry = _CanvasTopBlockEntry(
            id: id,
            block: b,
            top: y,
            layout: layout,
            cumulativeEndChars: totalLen,
            slotIndex: visibleIdx,
          );
          if (layout.hasHorizontalOverflow) {
            _overflowingEntryCount++;
          }
          _entries.add(entry);
          _entriesById[id] = entry;
        }
      }
      y += layout.height;
      if (!isEmpty) {
        lastVisibleRawIdx = i;
      }
      visibleIdx++;
    }

    if (visibleIdx < _entries.length) {
      anyVisualChange = true;
      final double removedTop = _entries[visibleIdx].top;
      if (removedTop < dirtyMinTop) {
        dirtyMinTop = removedTop;
      }
      for (int k = visibleIdx; k < _entries.length; k++) {
        final _CanvasNodeLayout removedLayout = _entries[k].layout;
        if (removedLayout.hasHorizontalOverflow) {
          _overflowingEntryCount--;
          assert(_overflowingEntryCount >= 0);
        }
        (supersededLayouts ??= <_CanvasNodeLayout>[]).add(removedLayout);
      }
      _entries.length = visibleIdx;
    }

    if (supersededLayouts != null) {
      final Set<TextPainter> livePainters = Set<TextPainter>.identity();
      for (int i = firstDirty; i < _entries.length; i++) {
        _collectLiveNodePainters(_entries[i].layout, livePainters);
      }
      for (int i = 0; i < supersededLayouts.length; i++) {
        _disposeNodeLayout(supersededLayouts[i], keep: livePainters);
      }
    }

    if (_entries.length < prevEntriesLen ||
        _entriesById.length > _entries.length + 16) {
      _entriesById.clear();
      for (int i = 0; i < _entries.length; i++) {
        final _CanvasTopBlockEntry entry = _entries[i];
        _entriesById[entry.id] = entry;
      }
    }

    _syncVerifiedSettledPrefix(
      rawBlocks: rawBlocks,
      startIdx: startIdx,
      settledEnd: settledEnd,
      showFrontmatter: payload.showFrontmatter,
    );

    final int trailingStart = lastVisibleRawIdx >= 0
        ? lastVisibleRawIdx + 1
        : startIdx;
    final double trailingGap = trailingStart < count
        ? blockGap(
            topGapContext,
            lastVisibleRawIdx >= 0 ? rawBlocks[lastVisibleRawIdx] : null,
            rawBlocks.sublist(trailingStart, count),
            null,
            showFrontmatter: payload.showFrontmatter,
            fallbackOptions: payload.document.options,
          )
        : 0.0;
    if (_entries.isEmpty || (lastVisibleRawIdx < 0 && trailingGap <= 0.0)) {
      _totalHeight = pad.vertical;
      _totalSelectableLength = 0;
    } else {
      _totalHeight = y + trailingGap + pad.bottom;
      _totalSelectableLength = totalLen;
    }

    if (anyVisualChange) {
      _slicesDirty = true;
      _copyTargetsDirty = true;
      _hScrollRegionsDirty = true;
      _cachedPlainText = null;
      _cachedSemanticsLabel = null;
      if (_viewportPic != null && dirtyMinTop <= _viewportPicMaxBottom) {
        _invalidateViewportPicture();
      }
      if (_hScrollStates != null && _hScrollStates!.isNotEmpty) {
        _ensureHorizontalScrollRegions();
      }
      _selectable?.didUpdateContent();
      _pendingPaintAfterDrySync = true;
      _pendingSemanticsUpdate = true;
    }
  }

  void _syncVerifiedSettledPrefix({
    required List<MarkdownBlockNode> rawBlocks,
    required int startIdx,
    required int settledEnd,
    required bool showFrontmatter,
  }) {
    if (settledEnd <= startIdx) {
      _resetVerifiedSettledPrefix();
      return;
    }
    if (_verifiedSettledRawEnd == settledEnd &&
        _verifiedSettledStartIdx == startIdx &&
        _verifiedShowFrontmatter == showFrontmatter) {
      return;
    }
    int vis = 0;
    int firstVis = -1;
    int lastVis = -1;
    for (int i = startIdx; i < settledEnd; i++) {
      if (!showFrontmatter && rawBlocks[i] is FrontmatterNode) {
        continue;
      }
      if (firstVis == -1) {
        firstVis = i;
      }
      lastVis = i;
      vis++;
    }
    _verifiedSettledStartIdx = startIdx;
    _verifiedSettledRawEnd = settledEnd;
    _verifiedSettledVisibleEnd = vis;
    _verifiedFirstVisibleRawIdx = firstVis;
    _verifiedLastVisibleRawIdx = lastVis;
    _verifiedShowFrontmatter = showFrontmatter;
  }

  void _ensureSlices() {
    if (!_slicesDirty) {
      return;
    }
    _slicesDirty = false;
    assert(() {
      debugCanvasSliceBuilds++;
      return true;
    }());
    _slices.clear();
    final EdgeInsets pad =
        _laidOutPadding ?? _paddingFor(_listenable.value, _textDirection);
    final double baseX = pad.left;
    int offset = 0;
    for (int i = 0; i < _entries.length; i++) {
      final _CanvasTopBlockEntry entry = _entries[i];
      final List<_CanvasTextRun> runs = entry.layout.textRuns;
      for (int r = 0; r < runs.length; r++) {
        final _CanvasTextRun run = runs[r];
        if (offset > 0) {
          offset++;
        }
        final int len = run.plainText.length;
        final double runTop = entry.top + run.dy;
        final String? overflowId = run.overflowBlockId;
        final String? outerOverflowId = run.outerOverflowBlockId;
        double shiftDx = 0.0;
        if (_hScrollStates != null) {
          if (overflowId != null) {
            final double scrollX = _scrollOffsetOf(overflowId);
            shiftDx += _textDirection == TextDirection.rtl ? scrollX : -scrollX;
          }
          if (outerOverflowId != null) {
            final double outerScrollX = _scrollOffsetOf(outerOverflowId);
            shiftDx += _textDirection == TextDirection.rtl
                ? outerScrollX
                : -outerScrollX;
          }
        }
        _slices.add(
          _SelectableSlice(
            painter: run.painter,
            offset: Offset(baseX + run.dx + shiftDx, runTop),
            plainText: run.plainText,
            startOffset: offset,
            endOffset: offset + len,
            top: runTop,
            bottom: runTop + run.height,
            overflowBlockId: overflowId,
            outerOverflowBlockId: outerOverflowId,
          ),
        );
        offset += len;
      }
    }
    _totalSelectableLength = offset;
  }

  void _ensureCopyTargets() {
    if (!_copyTargetsDirty) {
      return;
    }
    _copyTargetsDirty = false;
    _copyTargets.clear();
    final EdgeInsets pad =
        _laidOutPadding ?? _paddingFor(_listenable.value, _textDirection);
    final double baseX = pad.left;
    for (int i = 0; i < _entries.length; i++) {
      final _CanvasTopBlockEntry entry = _entries[i];
      final _CanvasNodeLayout layout = entry.layout;
      if (layout is _CanvasCodeBlockLayout) {
        _copyTargets.add(
          _CopyButtonTarget(
            rect: layout.copyRect.shift(Offset(baseX, entry.top)),
            codeText: layout.codeText,
            blockId: layout.blockId,
          ),
        );
      } else {
        _collectCopyTargetsRecursive(layout, baseX, entry.top);
      }
    }
  }

  void _collectCopyTargetsRecursive(
    _CanvasNodeLayout layout,
    double dx,
    double dy, {
    double? clipLeft,
    double? clipRight,
  }) {
    if (layout is _CanvasCodeBlockLayout) {
      Rect rect = layout.copyRect.shift(Offset(dx, dy));
      if (clipLeft != null && clipRight != null) {
        final double l = math.max(rect.left, clipLeft);
        final double r = math.min(rect.right, clipRight);
        if (r <= l) {
          return;
        }
        rect = Rect.fromLTRB(l, rect.top, r, rect.bottom);
      }
      _copyTargets.add(
        _CopyButtonTarget(
          rect: rect,
          codeText: layout.codeText,
          blockId: layout.blockId,
        ),
      );
      return;
    }
    if (layout is _CanvasBlockQuoteLayout) {
      final bool overflows = layout.overflowsHorizontally;
      final double shiftDx;
      final double? childClipLeft;
      final double? childClipRight;
      if (overflows) {
        final double scrollX = _scrollOffsetOf(layout.blockId);
        shiftDx = _textDirection == TextDirection.rtl
            ? (layout.width - layout.contentWidth + scrollX)
            : -scrollX;
        childClipLeft = clipLeft == null ? dx : math.max(clipLeft, dx);
        childClipRight = clipRight == null
            ? dx + layout.width
            : math.min(clipRight, dx + layout.width);
      } else {
        shiftDx = 0.0;
        childClipLeft = clipLeft;
        childClipRight = clipRight;
      }
      for (int i = 0; i < layout.children.length; i++) {
        _collectCopyTargetsRecursive(
          layout.children[i],
          dx + shiftDx + layout.childDx,
          dy + layout.childOffsetsY[i],
          clipLeft: childClipLeft,
          clipRight: childClipRight,
        );
      }
      return;
    }
    if (layout is _CanvasListLayout) {
      final bool overflows = layout.overflowsHorizontally;
      final double shiftDx;
      final double? childClipLeft;
      final double? childClipRight;
      if (overflows) {
        final double scrollX = _scrollOffsetOf(layout.blockId);
        shiftDx = _textDirection == TextDirection.rtl
            ? (layout.viewportWidth - layout.contentWidth + scrollX)
            : -scrollX;
        childClipLeft = clipLeft == null ? dx : math.max(clipLeft, dx);
        childClipRight = clipRight == null
            ? dx + layout.viewportWidth
            : math.min(clipRight, dx + layout.viewportWidth);
      } else {
        shiftDx = 0.0;
        childClipLeft = clipLeft;
        childClipRight = clipRight;
      }
      final int count = layout.itemCount;
      for (int i = 0; i < count; i++) {
        final _CanvasListItemLayout item = layout.itemAt(i);
        for (int j = 0; j < item.children.length; j++) {
          _collectCopyTargetsRecursive(
            item.children[j],
            dx + shiftDx + item.contentDx,
            dy + item.offsetY + item.childOffsetsY[j],
            clipLeft: childClipLeft,
            clipRight: childClipRight,
          );
        }
      }
    }
  }

  bool get _hasAnyHorizontalOverflowWork =>
      _overflowingEntryCount > 0 ||
      _hScrollRegions.isNotEmpty ||
      (_hScrollStates != null && _hScrollStates!.isNotEmpty) ||
      _hoveredOverflowBlockId != null ||
      _hoveredScrollbarBlockId != null;

  void _ensureHorizontalScrollRegions() {
    if (!_hScrollRegionsDirty) {
      return;
    }
    _hScrollRegionsDirty = false;
    if (!_hasAnyHorizontalOverflowWork) {
      return;
    }
    assert(() {
      debugHorizontalScrollRegionScanCount++;
      return true;
    }());
    _hScrollRegions.clear();
    _hScrollRegionsById.clear();
    final EdgeInsets pad =
        _laidOutPadding ?? _paddingFor(_listenable.value, _textDirection);
    final double baseX = pad.left;
    final MarkdownThemeData theme = _effectiveTheme;
    final MarkdownChromeMetrics cm = theme.chromeMetrics;
    final double bandExtent =
        cm.scrollbarTopSpacing +
        cm.scrollbarThickness +
        cm.scrollbarCrossAxisMargin;
    final bool showScrollbar =
        _laidOutHorizontalScrollbar ??
        _listenable.value.renderOptions.horizontalScrollbar;
    for (int i = 0; i < _entries.length; i++) {
      final _CanvasTopBlockEntry entry = _entries[i];
      _collectHorizontalScrollRegionsRecursive(
        entry.layout,
        baseX,
        entry.top,
        slotIndex: i,
        bandTop: entry.top,
        bandBottom: entry.top + entry.layout.height,
        cardBorderWidth: cm.cardBorderWidth,
        codeBodyPadding: cm.codeBodyPadding,
        bandExtent: bandExtent,
        showScrollbar: showScrollbar,
      );
    }
    final Map<String, _CanvasBlockScrollState>? states = _hScrollStates;
    if (states != null && states.isNotEmpty) {
      List<String>? toRemove;
      for (final MapEntry<String, _CanvasBlockScrollState> e
          in states.entries) {
        final _HorizontalScrollRegion? region = _hScrollRegionsById[e.key];
        if (region == null || region.maxScrollOffset <= 0.0) {
          e.value.dispose();
          (toRemove ??= <String>[]).add(e.key);
        } else if (e.value.scrollOffset > region.maxScrollOffset) {
          e.value.scrollOffset = region.maxScrollOffset;
        }
      }
      if (toRemove != null) {
        for (int i = 0; i < toRemove.length; i++) {
          states.remove(toRemove[i]);
        }
        if (states.isEmpty) {
          _hScrollStates = null;
        }
      }
    }
    if (_hoveredOverflowBlockId != null &&
        !_hScrollRegionsById.containsKey(_hoveredOverflowBlockId)) {
      _hoveredOverflowBlockId = null;
    }
    if (_hoveredScrollbarBlockId != null &&
        !_hScrollRegionsById.containsKey(_hoveredScrollbarBlockId)) {
      _hoveredScrollbarBlockId = null;
    }
  }

  void _collectHorizontalScrollRegionsRecursive(
    _CanvasNodeLayout layout,
    double dx,
    double dy, {
    required int slotIndex,
    required double bandTop,
    required double bandBottom,
    required double cardBorderWidth,
    required double codeBodyPadding,
    required double bandExtent,
    required bool showScrollbar,
    double? clipLeft,
    double? clipRight,
  }) {
    if (layout is _CanvasCodeBlockLayout) {
      if (layout.clipCode && layout.maxScrollOffset > 0.0) {
        final double bw = cardBorderWidth;
        Rect blockRect = Rect.fromLTWH(dx, dy, layout.width, layout.height);
        double vpLeft = dx + bw + codeBodyPadding;
        double vpRight = vpLeft + layout.viewportWidth;
        Rect barRect = showScrollbar
            ? Rect.fromLTWH(
                dx + bw,
                dy + layout.height - bw - bandExtent,
                math.max(0.0, layout.width - bw * 2.0),
                bandExtent,
              )
            : Rect.zero;
        if (clipLeft != null && clipRight != null) {
          final double bl = math.max(blockRect.left, clipLeft);
          final double br = math.min(blockRect.right, clipRight);
          if (br <= bl) {
            return;
          }
          blockRect = Rect.fromLTRB(bl, blockRect.top, br, blockRect.bottom);
          vpLeft = math.max(vpLeft, clipLeft);
          vpRight = math.min(vpRight, clipRight);
          if (!barRect.isEmpty) {
            final double sbl = math.max(barRect.left, clipLeft);
            final double sbr = math.min(barRect.right, clipRight);
            barRect = sbr > sbl
                ? Rect.fromLTRB(sbl, barRect.top, sbr, barRect.bottom)
                : Rect.zero;
          }
        }
        final _HorizontalScrollRegion region = _HorizontalScrollRegion(
          blockId: layout.blockId,
          slotIndex: slotIndex,
          blockRect: blockRect,
          viewportLeft: vpLeft,
          viewportWidth: math.max(0.0, vpRight - vpLeft),
          maxScrollOffset: layout.maxScrollOffset,
          scrollbarRect: barRect,
          bandTop: bandTop,
          bandBottom: bandBottom,
        );
        _hScrollRegions.add(region);
        _hScrollRegionsById[layout.blockId] = region;
      }
      return;
    }
    if (layout is _CanvasTableLayout) {
      final double maxScroll = horizontalOverflowExtent(
        layout.totalWidth,
        layout.maxAvailableWidth,
      );
      if (maxScroll > 0.0) {
        Rect blockRect = Rect.fromLTWH(
          dx,
          dy,
          layout.maxAvailableWidth,
          layout.height,
        );
        double vpLeft = dx;
        double vpRight = dx + layout.maxAvailableWidth;
        Rect barRect = showScrollbar
            ? Rect.fromLTWH(
                dx,
                dy + layout.gridHeight,
                layout.maxAvailableWidth,
                bandExtent,
              )
            : Rect.zero;
        if (clipLeft != null && clipRight != null) {
          final double bl = math.max(blockRect.left, clipLeft);
          final double br = math.min(blockRect.right, clipRight);
          if (br <= bl) {
            return;
          }
          blockRect = Rect.fromLTRB(bl, blockRect.top, br, blockRect.bottom);
          vpLeft = math.max(vpLeft, clipLeft);
          vpRight = math.min(vpRight, clipRight);
          if (!barRect.isEmpty) {
            final double sbl = math.max(barRect.left, clipLeft);
            final double sbr = math.min(barRect.right, clipRight);
            barRect = sbr > sbl
                ? Rect.fromLTRB(sbl, barRect.top, sbr, barRect.bottom)
                : Rect.zero;
          }
        }
        final _HorizontalScrollRegion region = _HorizontalScrollRegion(
          blockId: layout.blockId,
          slotIndex: slotIndex,
          blockRect: blockRect,
          viewportLeft: vpLeft,
          viewportWidth: math.max(0.0, vpRight - vpLeft),
          maxScrollOffset: maxScroll,
          scrollbarRect: barRect,
          bandTop: bandTop,
          bandBottom: bandBottom,
        );
        _hScrollRegions.add(region);
        _hScrollRegionsById[layout.blockId] = region;
      }
      return;
    }
    if (layout is _CanvasBlockQuoteLayout) {
      final bool overflows = layout.overflowsHorizontally;
      final double shiftDx;
      final double? childClipLeft;
      final double? childClipRight;
      if (overflows) {
        final double scrollX = _scrollOffsetOf(layout.blockId);
        shiftDx = _textDirection == TextDirection.rtl
            ? (layout.width - layout.contentWidth + scrollX)
            : -scrollX;
        childClipLeft = clipLeft == null ? dx : math.max(clipLeft, dx);
        childClipRight = clipRight == null
            ? dx + layout.width
            : math.min(clipRight, dx + layout.width);
      } else {
        shiftDx = 0.0;
        childClipLeft = clipLeft;
        childClipRight = clipRight;
      }
      for (int i = 0; i < layout.children.length; i++) {
        _collectHorizontalScrollRegionsRecursive(
          layout.children[i],
          dx + shiftDx + layout.childDx,
          dy + layout.childOffsetsY[i],
          slotIndex: slotIndex,
          bandTop: bandTop,
          bandBottom: bandBottom,
          cardBorderWidth: cardBorderWidth,
          codeBodyPadding: codeBodyPadding,
          bandExtent: bandExtent,
          showScrollbar: showScrollbar,
          clipLeft: childClipLeft,
          clipRight: childClipRight,
        );
      }
      if (overflows) {
        final double maxScroll = horizontalOverflowExtent(
          layout.contentWidth,
          layout.width,
        );
        final Rect blockRect = Rect.fromLTWH(
          dx,
          dy,
          layout.width,
          layout.height,
        );
        final Rect barRect = showScrollbar
            ? Rect.fromLTWH(
                dx,
                dy + layout.contentHeight,
                layout.width,
                bandExtent,
              )
            : Rect.zero;
        final _HorizontalScrollRegion region = _HorizontalScrollRegion(
          blockId: layout.blockId,
          slotIndex: slotIndex,
          blockRect: blockRect,
          viewportLeft: dx,
          viewportWidth: layout.width,
          maxScrollOffset: maxScroll,
          scrollbarRect: barRect,
          bandTop: bandTop,
          bandBottom: bandBottom,
          isContainer: true,
        );
        _hScrollRegions.add(region);
        _hScrollRegionsById[layout.blockId] = region;
      }
      return;
    }
    if (layout is _CanvasListLayout) {
      final bool overflows = layout.overflowsHorizontally;
      final double shiftDx;
      final double? childClipLeft;
      final double? childClipRight;
      if (overflows) {
        final double scrollX = _scrollOffsetOf(layout.blockId);
        shiftDx = _textDirection == TextDirection.rtl
            ? (layout.viewportWidth - layout.contentWidth + scrollX)
            : -scrollX;
        childClipLeft = clipLeft == null ? dx : math.max(clipLeft, dx);
        childClipRight = clipRight == null
            ? dx + layout.viewportWidth
            : math.min(clipRight, dx + layout.viewportWidth);
      } else {
        shiftDx = 0.0;
        childClipLeft = clipLeft;
        childClipRight = clipRight;
      }
      final int count = layout.itemCount;
      for (int i = 0; i < count; i++) {
        final _CanvasListItemLayout item = layout.itemAt(i);
        for (int j = 0; j < item.children.length; j++) {
          _collectHorizontalScrollRegionsRecursive(
            item.children[j],
            dx + shiftDx + item.contentDx,
            dy + item.offsetY + item.childOffsetsY[j],
            slotIndex: slotIndex,
            bandTop: bandTop,
            bandBottom: bandBottom,
            cardBorderWidth: cardBorderWidth,
            codeBodyPadding: codeBodyPadding,
            bandExtent: bandExtent,
            showScrollbar: showScrollbar,
            clipLeft: childClipLeft,
            clipRight: childClipRight,
          );
        }
      }
      if (overflows) {
        final double maxScroll = horizontalOverflowExtent(
          layout.contentWidth,
          layout.viewportWidth,
        );
        final Rect blockRect = Rect.fromLTWH(
          dx,
          dy,
          layout.viewportWidth,
          layout.height,
        );
        final Rect barRect = showScrollbar
            ? Rect.fromLTWH(
                dx,
                dy + layout.contentHeight,
                layout.viewportWidth,
                bandExtent,
              )
            : Rect.zero;
        final _HorizontalScrollRegion region = _HorizontalScrollRegion(
          blockId: layout.blockId,
          slotIndex: slotIndex,
          blockRect: blockRect,
          viewportLeft: dx,
          viewportWidth: layout.viewportWidth,
          maxScrollOffset: maxScroll,
          scrollbarRect: barRect,
          bandTop: bandTop,
          bandBottom: bandBottom,
          isContainer: true,
        );
        _hScrollRegions.add(region);
        _hScrollRegionsById[layout.blockId] = region;
      }
    }
  }

  _HorizontalScrollRegion? _regionAt(Offset localPosition) {
    for (int i = 0; i < _hScrollRegions.length; i++) {
      final _HorizontalScrollRegion r = _hScrollRegions[i];
      if (r.blockRect.contains(localPosition)) {
        return r;
      }
    }
    return null;
  }

  bool _hasRegionTravelInDirection(
    _HorizontalScrollRegion region,
    double signedDelta,
  ) {
    if (region.maxScrollOffset <= 0.0) {
      return false;
    }
    final double current = _scrollOffsetOf(region.blockId);
    if (signedDelta > 0.0) {
      return current < region.maxScrollOffset - precisionErrorTolerance;
    }
    if (signedDelta < 0.0) {
      return current > precisionErrorTolerance;
    }
    return false;
  }

  bool _hasOuterScrollableRegion(String blockId) {
    final _HorizontalScrollRegion? inner = _hScrollRegionsById[blockId];
    if (inner == null) {
      return false;
    }
    bool passedInner = false;
    for (int i = 0; i < _hScrollRegions.length; i++) {
      final _HorizontalScrollRegion candidate = _hScrollRegions[i];
      if (!passedInner) {
        if (candidate.blockId == blockId) {
          passedInner = true;
        }
        continue;
      }
      if (candidate.slotIndex == inner.slotIndex &&
          candidate.maxScrollOffset > 0.0 &&
          candidate.blockRect.overlaps(inner.blockRect)) {
        return true;
      }
    }
    return false;
  }

  _HorizontalScrollRegion? _regionAtForScrollDelta(
    Offset localPosition,
    double signedDelta,
  ) {
    _HorizontalScrollRegion? fallback;
    for (int i = 0; i < _hScrollRegions.length; i++) {
      final _HorizontalScrollRegion r = _hScrollRegions[i];
      if (!r.blockRect.contains(localPosition)) {
        continue;
      }
      if (_hasRegionTravelInDirection(r, signedDelta)) {
        return r;
      }
      fallback = r;
    }
    return fallback;
  }

  _HorizontalScrollRegion? _regionForY(double localY) {
    _ensureHorizontalScrollRegions();
    for (int i = 0; i < _hScrollRegions.length; i++) {
      final _HorizontalScrollRegion r = _hScrollRegions[i];
      if (localY >= r.blockRect.top && localY <= r.blockRect.bottom) {
        return r;
      }
    }
    return null;
  }

  double _scrollOffsetOf(String blockId) =>
      _hScrollStates?[blockId]?.scrollOffset ?? 0.0;

  _CanvasBlockScrollState _ensureScrollState(String blockId) {
    final Map<String, _CanvasBlockScrollState> states = _hScrollStates ??=
        <String, _CanvasBlockScrollState>{};
    return states[blockId] ??= _CanvasBlockScrollState();
  }

  void _markBlockPictureSlotDirty(String blockId) {
    _ensureHorizontalScrollRegions();
    final _HorizontalScrollRegion? region = _hScrollRegionsById[blockId];
    if (region == null) {
      return;
    }
    (_dirtyPictureSlots ??= <int>{}).add(region.slotIndex);
  }

  bool _setBlockScrollOffset(String blockId, double nextOffset) {
    _ensureHorizontalScrollRegions();
    final _HorizontalScrollRegion? region = _hScrollRegionsById[blockId];
    if (region == null || region.maxScrollOffset <= 0.0) {
      return false;
    }
    final _CanvasBlockScrollState state = _ensureScrollState(blockId);
    final double clamped = nextOffset.clamp(0.0, region.maxScrollOffset);
    if (clamped == state.scrollOffset) {
      return false;
    }
    state.scrollOffset = clamped;
    _slicesDirty = true;
    if (region.isContainer) {
      _copyTargetsDirty = true;
      _hScrollRegionsDirty = true;
    }
    (_dirtyPictureSlots ??= <int>{}).add(region.slotIndex);
    if (_selectable?.hasSelection ?? false) {
      _selectable!.didChangeLayout();
    }
    if (attached) {
      markNeedsPaint();
    }
    return true;
  }

  bool _scrollBlockBy(String blockId, double delta) {
    return _setBlockScrollOffset(blockId, _scrollOffsetOf(blockId) + delta);
  }

  bool _revealCaretInRegion(_HorizontalScrollRegion region, double caretX) {
    final double visLeft = region.viewportLeft;
    final double visRight = region.viewportLeft + region.viewportWidth;
    double shiftX = 0.0;
    if (_textDirection == TextDirection.rtl) {
      if (caretX > visRight + precisionErrorTolerance) {
        shiftX = visRight - caretX;
      } else if (caretX < visLeft - precisionErrorTolerance) {
        shiftX = visLeft - caretX;
      }
      if (shiftX == 0.0) {
        return false;
      }
      return _scrollBlockBy(region.blockId, shiftX);
    }
    if (caretX < visLeft - precisionErrorTolerance) {
      shiftX = visLeft - caretX;
    } else if (caretX > visRight + precisionErrorTolerance) {
      shiftX = visRight - caretX;
    }
    if (shiftX == 0.0) {
      return false;
    }
    return _scrollBlockBy(region.blockId, -shiftX);
  }

  HorizontalOverflowPanRecognizer _createCanvasPanRecognizer(String blockId) {
    return HorizontalOverflowPanRecognizer(
      canClaimHorizontal: (double panDeltaDx) {
        _ensureHorizontalScrollRegions();
        final _HorizontalScrollRegion? region = _hScrollRegionsById[blockId];
        if (region == null || region.maxScrollOffset <= 0.0) {
          return false;
        }
        final double signedDelta = _textDirection == TextDirection.rtl
            ? panDeltaDx
            : -panDeltaDx;
        if (_hasRegionTravelInDirection(region, signedDelta)) {
          return true;
        }
        return !_hasOuterScrollableRegion(blockId);
      },
      onPanDelta: (double dx) {
        final double signedDelta = _textDirection == TextDirection.rtl
            ? dx
            : -dx;
        _scrollBlockBy(blockId, signedDelta);
      },
      onPanActiveChanged: (bool active) {
        final _CanvasBlockScrollState? state = _hScrollStates?[blockId];
        if (state != null && state.isPanning != active) {
          state.isPanning = active;
          _markBlockPictureSlotDirty(blockId);
          if (attached) {
            markNeedsPaint();
          }
        }
      },
    );
  }

  ScrollbarThumbDragRecognizer _createCanvasThumbRecognizer(String blockId) {
    return ScrollbarThumbDragRecognizer(
      onDown: (Offset localPosition) {
        _ensureHorizontalScrollRegions();
        final _HorizontalScrollRegion? region = _hScrollRegionsById[blockId];
        if (region == null ||
            region.maxScrollOffset <= 0.0 ||
            region.scrollbarRect.isEmpty) {
          return false;
        }
        final double currentOffset = _scrollOffsetOf(blockId);
        final HorizontalScrollbarMetrics metrics =
            HorizontalScrollbarMetrics.compute(
              bandRect: region.scrollbarRect,
              viewportWidth: region.viewportWidth,
              maxScrollOffset: region.maxScrollOffset,
              scrollOffset: currentOffset,
              textDirection: _textDirection,
              chromeMetrics: _effectiveTheme.chromeMetrics,
            );
        final double localX = localPosition.dx;
        if (localX >= metrics.thumbLeft && localX <= metrics.thumbRight) {
          final _CanvasBlockScrollState state = _ensureScrollState(blockId);
          if (!state.isThumbDragging) {
            state.isThumbDragging = true;
            _markBlockPictureSlotDirty(blockId);
            if (attached) {
              markNeedsPaint();
            }
          }
          return true;
        }
        final bool isRtl = _textDirection == TextDirection.rtl;
        final bool moveThumbRight = localX > metrics.thumbRight;
        final double pageStep = 0.8 * region.viewportWidth;
        final double delta = (isRtl ? !moveThumbRight : moveThumbRight)
            ? pageStep
            : -pageStep;
        _scrollBlockBy(blockId, delta);
        return false;
      },
      onThumbDragDelta: (double dx) {
        _ensureHorizontalScrollRegions();
        final _HorizontalScrollRegion? region = _hScrollRegionsById[blockId];
        if (region == null ||
            region.maxScrollOffset <= 0.0 ||
            region.scrollbarRect.isEmpty) {
          return;
        }
        final HorizontalScrollbarMetrics metrics =
            HorizontalScrollbarMetrics.compute(
              bandRect: region.scrollbarRect,
              viewportWidth: region.viewportWidth,
              maxScrollOffset: region.maxScrollOffset,
              scrollOffset: _scrollOffsetOf(blockId),
              textDirection: _textDirection,
              chromeMetrics: _effectiveTheme.chromeMetrics,
            );
        if (metrics.thumbTravel <= 0.0) {
          return;
        }
        final double rawDelta =
            (dx / metrics.thumbTravel) * region.maxScrollOffset;
        final double signedDelta = _textDirection == TextDirection.rtl
            ? -rawDelta
            : rawDelta;
        _scrollBlockBy(blockId, signedDelta);
      },
      onThumbDragEnd: () {
        final _CanvasBlockScrollState? state = _hScrollStates?[blockId];
        if (state != null && state.isThumbDragging) {
          state.isThumbDragging = false;
          _markBlockPictureSlotDirty(blockId);
          if (attached) {
            markNeedsPaint();
          }
        }
      },
    );
  }

  void _updateHoverForPosition(Offset localPosition) {
    final _HorizontalScrollRegion? region = _regionAt(localPosition);
    final String? nextOverflow = region?.blockId;
    final String? nextScrollbar =
        (region != null &&
            !region.scrollbarRect.isEmpty &&
            region.scrollbarRect.contains(localPosition))
        ? region.blockId
        : null;
    if (nextOverflow == _hoveredOverflowBlockId &&
        nextScrollbar == _hoveredScrollbarBlockId) {
      return;
    }
    final String? prevOverflow = _hoveredOverflowBlockId;
    final String? prevScrollbar = _hoveredScrollbarBlockId;
    _hoveredOverflowBlockId = nextOverflow;
    _hoveredScrollbarBlockId = nextScrollbar;
    if (prevOverflow != null) {
      _markBlockPictureSlotDirty(prevOverflow);
    }
    if (prevScrollbar != null && prevScrollbar != prevOverflow) {
      _markBlockPictureSlotDirty(prevScrollbar);
    }
    if (nextOverflow != null) {
      _markBlockPictureSlotDirty(nextOverflow);
    }
    if (nextScrollbar != null && nextScrollbar != nextOverflow) {
      _markBlockPictureSlotDirty(nextScrollbar);
    }
    if (attached) {
      markNeedsPaint();
    }
  }

  /// The text exposed as the single semantics label: every text run's plain
  /// text joined by newlines, identical to [_getPlainText]. Built straight from
  /// the block layouts so a content change does not rebuild the selectable
  /// slices that only selection and copy read.
  String _getSemanticsLabel() {
    final String? cached = _cachedSemanticsLabel;
    if (cached != null) {
      return cached;
    }
    final List<String> texts = <String>[];
    for (int i = 0; i < _entries.length; i++) {
      final _CanvasTopBlockEntry entry = _entries[i];
      if (entry.runCount > 0) {
        entry.layout.collectRunTexts(texts);
      }
    }
    return _cachedSemanticsLabel = texts.join('\n');
  }

  String _getPlainText() {
    final String? cached = _cachedPlainText;
    if (cached != null) {
      return cached;
    }
    _ensureSlices();
    if (_slices.isEmpty) {
      return _cachedPlainText = '';
    }
    final StringBuffer sb = StringBuffer();
    for (int i = 0; i < _slices.length; i++) {
      if (i > 0) {
        sb.write('\n');
      }
      sb.write(_slices[i].plainText);
    }
    return _cachedPlainText = sb.toString();
  }

  @override
  bool hitTestSelf(Offset position) => true;

  @override
  void handleEvent(PointerEvent event, BoxHitTestEntry entry) {
    assert(debugHandleEvent(event, entry));
    if (event is PointerHoverEvent) {
      if (_hasAnyHorizontalOverflowWork) {
        _ensureHorizontalScrollRegions();
        _updateHoverForPosition(event.localPosition);
      }
      return;
    }
    if (event is PointerPanZoomStartEvent) {
      if (!_hasAnyHorizontalOverflowWork) {
        return;
      }
      _ensureHorizontalScrollRegions();
      for (int i = 0; i < _hScrollRegions.length; i++) {
        final _HorizontalScrollRegion region = _hScrollRegions[i];
        if (!region.blockRect.contains(event.localPosition)) {
          continue;
        }
        final _CanvasBlockScrollState state = _ensureScrollState(
          region.blockId,
        );
        final HorizontalOverflowPanRecognizer rec = state.panRecognizer ??=
            _createCanvasPanRecognizer(region.blockId);
        rec.addPointerPanZoom(event);
      }
      return;
    }
    if (event is PointerScrollEvent) {
      if (!_hasAnyHorizontalOverflowWork) {
        return;
      }
      _ensureHorizontalScrollRegions();
      final ({double dx, double dy}) eff = resolveEffectiveWheelDelta(
        event.scrollDelta,
      );
      if (eff.dx != 0.0 && eff.dx.abs() >= eff.dy.abs()) {
        final double signedDelta = _textDirection == TextDirection.rtl
            ? -eff.dx
            : eff.dx;
        final _HorizontalScrollRegion? region = _regionAtForScrollDelta(
          event.localPosition,
          signedDelta,
        );
        if (region != null) {
          final String blockId = region.blockId;
          GestureBinding.instance.pointerSignalResolver.register(event, (
            PointerSignalEvent resolved,
          ) {
            if (!attached) {
              return;
            }
            _scrollBlockBy(blockId, signedDelta);
          });
        }
      }
      return;
    }
    if (event is PointerDownEvent) {
      _ensureCopyTargets();
      _activeCopyPointerBlockId = null;
      for (int i = 0; i < _copyTargets.length; i++) {
        if (_copyTargets[i].rect.inflate(4.0).contains(event.localPosition)) {
          _activeCopyPointerBlockId = _copyTargets[i].blockId;
          break;
        }
      }
      if (_activeCopyPointerBlockId != null) {
        return;
      }
      if (!_hasAnyHorizontalOverflowWork) {
        return;
      }
      _ensureHorizontalScrollRegions();
      _updateHoverForPosition(event.localPosition);
      final _HorizontalScrollRegion? region = _regionAt(event.localPosition);
      if (region != null) {
        if (!region.scrollbarRect.isEmpty &&
            region.scrollbarRect.contains(event.localPosition)) {
          if (event.kind != PointerDeviceKind.mouse ||
              event.buttons == kPrimaryMouseButton) {
            final _CanvasBlockScrollState state = _ensureScrollState(
              region.blockId,
            );
            final ScrollbarThumbDragRecognizer rec = state.thumbRecognizer ??=
                _createCanvasThumbRecognizer(region.blockId);
            rec.addPointer(event);
          }
          return;
        }
        if (event.kind == PointerDeviceKind.touch ||
            event.kind == PointerDeviceKind.stylus ||
            event.kind == PointerDeviceKind.invertedStylus) {
          for (int i = 0; i < _hScrollRegions.length; i++) {
            final _HorizontalScrollRegion candidate = _hScrollRegions[i];
            if (!candidate.blockRect.contains(event.localPosition)) {
              continue;
            }
            final _CanvasBlockScrollState state = _ensureScrollState(
              candidate.blockId,
            );
            final HorizontalOverflowPanRecognizer rec = state.panRecognizer ??=
                _createCanvasPanRecognizer(candidate.blockId);
            rec.addPointer(event);
          }
        }
      }
    } else if (event is PointerMoveEvent) {
      if (event.kind == PointerDeviceKind.mouse &&
          _hasAnyHorizontalOverflowWork) {
        _ensureHorizontalScrollRegions();
        _updateHoverForPosition(event.localPosition);
      }
    } else if (event is PointerUpEvent) {
      if (event.kind == PointerDeviceKind.mouse &&
          _hasAnyHorizontalOverflowWork) {
        _ensureHorizontalScrollRegions();
        _updateHoverForPosition(event.localPosition);
      }
      final String? pressedId = _activeCopyPointerBlockId;
      _activeCopyPointerBlockId = null;
      if (pressedId != null) {
        _ensureCopyTargets();
        for (int i = 0; i < _copyTargets.length; i++) {
          final _CopyButtonTarget target = _copyTargets[i];
          if (target.blockId == pressedId &&
              target.rect.inflate(4.0).contains(event.localPosition)) {
            _copyCode(target.blockId, target.codeText);
            break;
          }
        }
      }
    } else if (event is PointerCancelEvent) {
      _activeCopyPointerBlockId = null;
    }
  }

  void _copyCode(String blockId, String text) {
    unawaited(Clipboard.setData(ClipboardData(text: text)));
    _copyTimers[blockId]?.cancel();
    _copiedBlockIds.add(blockId);
    _invalidateViewportPicture();
    _copyTimers[blockId] = Timer(
      _effectiveTheme.chromeMetrics.codeCopyFeedbackDuration,
      () {
        _copyTimers.remove(blockId);
        if (_copiedBlockIds.remove(blockId) && attached) {
          _invalidateViewportPicture();
          markNeedsPaint();
        }
      },
    );
    markNeedsPaint();
  }

  @override
  double computeMinIntrinsicWidth(double height) {
    final double avail = hasSize && constraints.maxWidth.isFinite
        ? constraints.maxWidth
        : 800.0;
    return math.min(avail, 200.0);
  }

  @override
  double computeMaxIntrinsicWidth(double height) {
    return hasSize && constraints.maxWidth.isFinite
        ? constraints.maxWidth
        : 800.0;
  }

  @override
  double computeMinIntrinsicHeight(double width) {
    _ensureLayoutSynced(width);
    return _totalHeight;
  }

  @override
  double computeMaxIntrinsicHeight(double width) {
    return computeMinIntrinsicHeight(width);
  }

  @override
  Size computeDryLayout(covariant BoxConstraints constraints) {
    _ensureLayoutSynced(constraints.maxWidth);
    final double w = constraints.maxWidth.isFinite
        ? constraints.maxWidth
        : (_laidOutContentWidth ?? 800.0) +
              (_laidOutPadding?.horizontal ?? 0.0);
    return constraints.constrain(Size(w, _totalHeight));
  }

  @override
  void performLayout() {
    _ensureLayoutSynced(constraints.maxWidth);
    final double w = constraints.maxWidth.isFinite
        ? constraints.maxWidth
        : (_laidOutContentWidth ?? 800.0) +
              (_laidOutPadding?.horizontal ?? 0.0);
    final Size prevSize = hasSize ? size : Size.zero;
    final Size nextSize = constraints.constrain(Size(w, _totalHeight));
    size = nextSize;
    _needsLayoutFlag = false;
    if (_pendingPaintAfterDrySync) {
      _pendingPaintAfterDrySync = false;
      if (prevSize == nextSize) {
        markNeedsPaint();
      }
    }
    if (_pendingSemanticsUpdate) {
      _pendingSemanticsUpdate = false;
      markNeedsSemanticsUpdate();
    }
    _selectable?.didChangeLayout();
  }

  @override
  void describeSemanticsConfiguration(SemanticsConfiguration config) {
    super.describeSemanticsConfiguration(config);
    if (_entries.isEmpty) {
      return;
    }
    config.isSemanticBoundary = true;
    config.textDirection = _textDirection;
    config.label = _getSemanticsLabel();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (_entries.isEmpty) {
      _selectable?.pushLeaderLayers(context, offset);
      return;
    }

    final Canvas canvas = context.canvas;
    final EdgeInsets pad =
        _laidOutPadding ?? _paddingFor(_listenable.value, _textDirection);
    final _ResolvedCanvasStyles styles =
        _styles ??
        (_styles = _ResolvedCanvasStyles(
          theme: _effectiveTheme,
          env: _environment,
          stream: _listenable.value.stream,
          softBreakAsHardBreak:
              _listenable.value.document.options.softBreakAsHardBreak,
          horizontalScrollbar:
              _listenable.value.renderOptions.horizontalScrollbar,
        ));
    final double leftX = offset.dx + pad.left;

    final double clipTop;
    final double clipBottom;
    if (_hasViewportBand) {
      clipTop = _viewportClipTop;
      clipBottom = _viewportClipBottom;
    } else {
      final Rect clipLocal = canvas.getLocalClipBounds();
      clipTop = clipLocal.top - offset.dy;
      clipBottom = clipLocal.bottom - offset.dy;
    }

    final bool hasSelection = _selectable?.hasSelection ?? false;
    final int? selStart = hasSelection
        ? math.min(_selectable!._start!, _selectable!._end!)
        : null;
    final int? selEnd = hasSelection
        ? math.max(_selectable!._start!, _selectable!._end!)
        : null;
    if (hasSelection) {
      _ensureSlices();
    }

    final bool canUsePictureCache =
        _hasViewportBand &&
        !hasSelection &&
        _copiedBlockIds.isEmpty &&
        clipBottom.isFinite &&
        _entries.last.top > clipBottom;

    if (canUsePictureCache) {
      final ui.Picture? cachedPic = _viewportPic;
      final Set<int>? dirtySlots = _dirtyPictureSlots;
      final bool hasDirtySlots = dirtySlots != null && dirtySlots.isNotEmpty;
      final bool picMatchesBand =
          cachedPic != null &&
          _viewportPicClipTop == clipTop &&
          _viewportPicClipBottom == clipBottom &&
          _viewportPicPadLeft == pad.left;
      if (picMatchesBand &&
          (_dirtyPictureSlots == null || _dirtyPictureSlots!.isEmpty)) {
        _debugLastPaintedBlockCount = 0;
        _drawBoxLocalPicture(canvas, offset, cachedPic);
        _selectable?.pushLeaderLayers(context, offset);
        return;
      }
      if (picMatchesBand && hasDirtySlots && _pictureBandReuseDepth < 32) {
        final List<int> sortedSlots = dirtySlots.toList()..sort();
        final double halfBw = math.min(
          styles.theme.chromeMetrics.cardBorderWidth * 0.5,
          styles.theme.blockSpacing * 0.5,
        );
        final ui.PictureRecorder recorder = ui.PictureRecorder();
        final Canvas picCanvas = Canvas(recorder);
        double cleanTop = clipTop;
        int paintedBlocks = 0;
        for (int k = 0; k < sortedSlots.length; k++) {
          final int slot = sortedSlots[k];
          if (slot < 0 || slot >= _entries.length) {
            continue;
          }
          final _CanvasTopBlockEntry entry = _entries[slot];
          final double dTop = (entry.top - halfBw).clamp(clipTop, clipBottom);
          final double dBottom = (entry.top + entry.layout.height + halfBw)
              .clamp(clipTop, clipBottom);
          if (dBottom <= dTop) {
            continue;
          }
          if (dTop > cleanTop) {
            picCanvas.save();
            picCanvas.clipRect(Rect.fromLTRB(-1e6, cleanTop, 1e6, dTop));
            picCanvas.drawPicture(cachedPic);
            picCanvas.restore();
          }
          picCanvas.save();
          picCanvas.clipRect(Rect.fromLTRB(-1e6, dTop, 1e6, dBottom));
          _paintLayout(
            picCanvas,
            entry.layout,
            Offset(pad.left, entry.top),
            styles,
            clipTop,
            clipBottom,
          );
          picCanvas.restore();
          paintedBlocks++;
          if (dBottom > cleanTop) {
            cleanTop = dBottom;
          }
        }
        if (cleanTop < clipBottom) {
          picCanvas.save();
          picCanvas.clipRect(Rect.fromLTRB(-1e6, cleanTop, 1e6, clipBottom));
          picCanvas.drawPicture(cachedPic);
          picCanvas.restore();
        }
        final ui.Picture nextPic = recorder.endRecording();
        cachedPic.dispose();
        _viewportPic = nextPic;
        _pictureBandReuseDepth++;
        _debugViewportPictureBandReuseCount++;
        _debugLastPaintedBlockCount = paintedBlocks;
        dirtySlots.clear();
        _drawBoxLocalPicture(canvas, offset, nextPic);
        _selectable?.pushLeaderLayers(context, offset);
        return;
      }
      _stablePaintHits++;
      if (_stablePaintHits >= 1) {
        final ui.PictureRecorder recorder = ui.PictureRecorder();
        final Canvas picCanvas = Canvas(recorder);
        int paintedBlocks = 0;
        for (int i = 0; i < _entries.length; i++) {
          final _CanvasTopBlockEntry entry = _entries[i];
          final double top = entry.top;
          if (top > clipBottom) {
            break;
          }
          if (top + entry.layout.height < clipTop) {
            continue;
          }
          _paintLayout(
            picCanvas,
            entry.layout,
            Offset(pad.left, top),
            styles,
            clipTop,
            clipBottom,
          );
          paintedBlocks++;
        }
        final ui.Picture pic = recorder.endRecording();
        _viewportPic?.dispose();
        _viewportPic = pic;
        _viewportPicClipTop = clipTop;
        _viewportPicClipBottom = clipBottom;
        _viewportPicMaxBottom = clipBottom;
        _viewportPicPadLeft = pad.left;
        _pictureBandReuseDepth = 0;
        _debugViewportPictureFullRecordCount++;
        _debugLastPaintedBlockCount = paintedBlocks;
        _dirtyPictureSlots?.clear();
        _drawBoxLocalPicture(canvas, offset, pic);
        _selectable?.pushLeaderLayers(context, offset);
        return;
      }
    }

    int directPainted = 0;
    final double directClipTop = offset.dy + clipTop;
    final double directClipBottom = offset.dy + clipBottom;
    for (int i = 0; i < _entries.length; i++) {
      final _CanvasTopBlockEntry entry = _entries[i];
      final double top = entry.top;
      final double bottom = top + entry.layout.height;
      if (bottom < clipTop) {
        continue;
      }
      if (top > clipBottom) {
        break;
      }
      _paintLayout(
        canvas,
        entry.layout,
        Offset(leftX, offset.dy + top),
        styles,
        directClipTop,
        directClipBottom,
      );
      directPainted++;
    }
    _debugLastPaintedBlockCount = directPainted;

    if (hasSelection &&
        selStart != null &&
        selEnd != null &&
        selStart < selEnd) {
      final Paint selPaint = Paint()..color = _effectiveSelectionColor;
      for (int i = 0; i < _slices.length; i++) {
        final _SelectableSlice slice = _slices[i];
        if (slice.endOffset <= selStart || slice.startOffset >= selEnd) {
          continue;
        }
        if (slice.bottom < clipTop) {
          continue;
        }
        if (slice.top > clipBottom) {
          break;
        }
        final int localStart = math.max(0, selStart - slice.startOffset);
        final int localEnd = math.min(
          slice.plainText.length,
          selEnd - slice.startOffset,
        );
        if (localStart < localEnd) {
          final String? overflowId = slice.overflowBlockId;
          final String? outerOverflowId = slice.outerOverflowBlockId;
          _HorizontalScrollRegion? clipRegion;
          _HorizontalScrollRegion? outerClipRegion;
          if (overflowId != null || outerOverflowId != null) {
            _ensureHorizontalScrollRegions();
            clipRegion = overflowId != null
                ? _hScrollRegionsById[overflowId]
                : null;
            outerClipRegion = outerOverflowId != null
                ? _hScrollRegionsById[outerOverflowId]
                : null;
          }
          final bool clipped = clipRegion != null || outerClipRegion != null;
          if (clipped) {
            canvas.save();
            if (outerClipRegion != null) {
              canvas.clipRect(
                Rect.fromLTWH(
                  offset.dx + outerClipRegion.viewportLeft,
                  offset.dy + outerClipRegion.blockRect.top,
                  outerClipRegion.viewportWidth,
                  outerClipRegion.blockRect.height,
                ),
              );
            }
            if (clipRegion != null) {
              canvas.clipRect(
                Rect.fromLTWH(
                  offset.dx + clipRegion.viewportLeft,
                  offset.dy + clipRegion.blockRect.top,
                  clipRegion.viewportWidth,
                  clipRegion.blockRect.height,
                ),
              );
            }
          }
          final List<ui.TextBox> boxes = slice.painter.getBoxesForSelection(
            TextSelection(baseOffset: localStart, extentOffset: localEnd),
          );
          for (int b = 0; b < boxes.length; b++) {
            canvas.drawRect(
              boxes[b].toRect().shift(offset + slice.offset),
              selPaint,
            );
          }
          if (clipped) {
            canvas.restore();
          }
        }
      }
    }

    _selectable?.pushLeaderLayers(context, offset);
  }

  void _drawBoxLocalPicture(Canvas canvas, Offset offset, ui.Picture picture) {
    if (offset == Offset.zero) {
      canvas.drawPicture(picture);
      return;
    }
    canvas.save();
    canvas.translate(offset.dx, offset.dy);
    canvas.drawPicture(picture);
    canvas.restore();
  }

  void _paintLayout(
    Canvas canvas,
    _CanvasNodeLayout layout,
    Offset topLeft,
    _ResolvedCanvasStyles styles,
    double canvasClipTop,
    double canvasClipBottom,
  ) {
    switch (layout) {
      case _CanvasHeadingLayout():
        final TextPainter? tp = layout.painter;
        if (tp != null) {
          tp.paint(canvas, Offset(topLeft.dx, topLeft.dy + layout.topPad));
        }
        final double? divY = layout.dividerY;
        if (divY != null) {
          final double width = tp?.width ?? layout.width;
          final double thickness = layout.dividerThickness;
          if (thickness > 0.0) {
            canvas.drawRect(
              Rect.fromLTWH(topLeft.dx, topLeft.dy + divY, width, thickness),
              styles.borderFillPaint,
            );
          }
        }
      case _CanvasParagraphLayout():
        layout.painter?.paint(canvas, topLeft);
      case _CanvasThematicBreakLayout():
        if (layout.thickness > 0.0) {
          canvas.drawRect(
            Rect.fromLTWH(
              topLeft.dx,
              topLeft.dy + layout.topPadding,
              layout.width,
              layout.thickness,
            ),
            styles.borderFillPaint,
          );
        }
      case _CanvasBlockQuoteLayout():
        final double barW = styles.theme.blockMetrics.blockquoteBorderWidth;
        final bool overflows = layout.overflowsHorizontally;
        final double scrollX = overflows
            ? _scrollOffsetOf(layout.blockId)
            : 0.0;
        final double shiftDx = overflows
            ? (_textDirection == TextDirection.rtl
                  ? (layout.width - layout.contentWidth + scrollX)
                  : -scrollX)
            : 0.0;
        final double drawW = overflows ? layout.contentWidth : layout.width;
        final double drawH = overflows ? layout.contentHeight : layout.height;
        if (overflows) {
          canvas.save();
          canvas.clipRect(
            Rect.fromLTWH(topLeft.dx, topLeft.dy, layout.width, drawH),
          );
        }
        final double originX = topLeft.dx + shiftDx;
        final Rect outerRect = Rect.fromLTWH(originX, topLeft.dy, drawW, drawH);
        canvas.drawRect(outerRect, styles.quoteBgPaint);
        if (themeDrawsLine(barW)) {
          final double barX = _textDirection == TextDirection.rtl
              ? originX + drawW - barW
              : originX;
          canvas.drawRect(
            Rect.fromLTWH(barX, topLeft.dy, barW, drawH),
            styles.quoteBorderPaint,
          );
        }
        for (int i = 0; i < layout.children.length; i++) {
          _paintLayout(
            canvas,
            layout.children[i],
            Offset(
              originX + layout.childDx,
              topLeft.dy + layout.childOffsetsY[i],
            ),
            styles,
            canvasClipTop,
            canvasClipBottom,
          );
        }
        if (overflows) {
          canvas.restore();
          if (styles.horizontalScrollbar) {
            final MarkdownChromeMetrics cm = styles.theme.chromeMetrics;
            final double bandExtent =
                cm.scrollbarTopSpacing +
                cm.scrollbarThickness +
                cm.scrollbarCrossAxisMargin;
            final Rect bandRect = Rect.fromLTWH(
              topLeft.dx,
              topLeft.dy + drawH,
              layout.width,
              bandExtent,
            );
            _paintCanvasScrollbar(
              canvas: canvas,
              blockId: layout.blockId,
              bandRect: bandRect,
              viewportWidth: layout.width,
              maxScrollOffset: horizontalOverflowExtent(
                layout.contentWidth,
                layout.width,
              ),
              scrollOffset: scrollX,
              theme: styles.theme,
            );
          }
        }
      case _CanvasListLayout():
        final int count = layout.itemCount;
        if (count == 0) {
          break;
        }
        final double localClipTop = canvasClipTop - topLeft.dy;
        final double localClipBottom = canvasClipBottom - topLeft.dy;
        if (localClipBottom < 0.0 || localClipTop > layout.height) {
          break;
        }
        final bool overflows = layout.overflowsHorizontally;
        final double scrollX = overflows
            ? _scrollOffsetOf(layout.blockId)
            : 0.0;
        final double shiftDx = overflows
            ? (_textDirection == TextDirection.rtl
                  ? (layout.viewportWidth - layout.contentWidth + scrollX)
                  : -scrollX)
            : 0.0;
        final double itemOriginX = topLeft.dx + shiftDx;
        if (overflows) {
          canvas.save();
          canvas.clipRect(
            Rect.fromLTWH(
              topLeft.dx,
              topLeft.dy,
              layout.viewportWidth,
              layout.contentHeight,
            ),
          );
        }
        final MarkdownListMetrics lm = styles.theme.listMetrics;
        final double listScale = lm.scaleFactorFor(styles.theme.fontSize);
        final double checkboxRadius = lm.checkboxBorderRadius * listScale;
        int lo = 0;
        int hi = count;
        if (localClipTop > 0.0) {
          while (lo < hi) {
            final int mid = (lo + hi) >> 1;
            final _CanvasListItemLayout midItem = layout.itemAt(mid);
            if (midItem.offsetY + midItem.height < localClipTop) {
              lo = mid + 1;
            } else {
              hi = mid;
            }
          }
        }
        for (int i = lo; i < count; i++) {
          final _CanvasListItemLayout item = layout.itemAt(i);
          if (item.offsetY > localClipBottom) {
            break;
          }
          assert(() {
            if (item.branch == null) {
              debugCanvasPaintedListItems++;
            }
            return true;
          }());
          final double itemY = topLeft.dy + item.offsetY;
          if (item.isTaskItem) {
            final double bx = itemOriginX + item.markerDx;
            final double by = itemY + item.checkboxTop;
            final RRect rrect = RRect.fromRectAndRadius(
              Rect.fromLTWH(bx, by, item.checkboxSize, item.checkboxSize),
              Radius.circular(checkboxRadius),
            );
            if (item.taskChecked) {
              canvas.drawRRect(rrect, styles.accentFillPaint);
            }
            final Paint? boxStroke = item.taskChecked
                ? styles.accentStrokePaint
                : styles.mutedStrokePaint;
            if (boxStroke != null) {
              canvas.drawRRect(rrect, boxStroke);
            }
            final Paint? checkStroke = styles.checkmarkStrokePaint;
            if (item.taskChecked && checkStroke != null) {
              final double s = item.checkboxSize / 16.0;
              final Path checkPath = Path()
                ..moveTo(bx + 4.0 * s, by + 8.3 * s)
                ..lineTo(bx + 6.9 * s, by + 11.2 * s)
                ..lineTo(bx + 12.2 * s, by + 5.2 * s);
              canvas.drawPath(checkPath, checkStroke);
            }
          } else if (item.bulletShape != null) {
            final BulletGeometry geometry = item.bulletGeometry!;
            paintMarkdownBullet(
              canvas,
              item.bulletShape!,
              geometry,
              Offset(
                itemOriginX + item.markerDx + geometry.width * 0.5,
                itemY + item.bulletCenterY,
              ),
              styles.bulletPaint,
            );
          } else if (item.markerPainter != null) {
            item.markerPainter!.paint(
              canvas,
              Offset(itemOriginX + item.markerDx, itemY + item.markerDy),
            );
          }

          for (int j = 0; j < item.children.length; j++) {
            _paintLayout(
              canvas,
              item.children[j],
              Offset(
                itemOriginX + item.contentDx,
                itemY + item.childOffsetsY[j],
              ),
              styles,
              canvasClipTop,
              canvasClipBottom,
            );
          }
        }
        if (overflows) {
          canvas.restore();
          if (styles.horizontalScrollbar) {
            final MarkdownChromeMetrics cm = styles.theme.chromeMetrics;
            final double bandExtent =
                cm.scrollbarTopSpacing +
                cm.scrollbarThickness +
                cm.scrollbarCrossAxisMargin;
            final Rect bandRect = Rect.fromLTWH(
              topLeft.dx,
              topLeft.dy + layout.contentHeight,
              layout.viewportWidth,
              bandExtent,
            );
            _paintCanvasScrollbar(
              canvas: canvas,
              blockId: layout.blockId,
              bandRect: bandRect,
              viewportWidth: layout.viewportWidth,
              maxScrollOffset: horizontalOverflowExtent(
                layout.contentWidth,
                layout.viewportWidth,
              ),
              scrollOffset: scrollX,
              theme: styles.theme,
            );
          }
        }
      case _CanvasCodeBlockLayout():
        final MarkdownChromeMetrics cm = styles.theme.chromeMetrics;
        final double bw = cm.cardBorderWidth;
        final double bodyPad = cm.codeBodyPadding;
        final bool isRtl = _textDirection == TextDirection.rtl;
        final Rect outerRect = Rect.fromLTWH(
          topLeft.dx,
          topLeft.dy,
          layout.width,
          layout.height,
        );
        final RRect outerRRect = RRect.fromRectAndRadius(
          outerRect,
          Radius.circular(cm.cardBorderRadius),
        );
        canvas.drawRRect(outerRRect, styles.codeBgPaint);
        final Paint? cardStroke = styles.borderStrokePaint;
        if (cardStroke != null) {
          canvas.drawRRect(outerRRect, cardStroke);
        }

        canvas.drawRRect(
          layout.badgePillRect.shift(topLeft),
          styles.badgeBgPaint,
        );
        layout.badgePainter.paint(
          canvas,
          Offset(
            topLeft.dx +
                layout.badgePillRect.left +
                cm.codeBadgePaddingHorizontal,
            topLeft.dy + layout.badgePillRect.top + cm.codeBadgePaddingVertical,
          ),
        );

        final bool copied = _copiedBlockIds.contains(layout.blockId);
        final TextPainter copyTp = copied
            ? layout.copiedPainter
            : layout.copyPainter;
        final double copyTextX = isRtl
            ? topLeft.dx + layout.copyRect.left + cm.codeBadgePaddingHorizontal
            : topLeft.dx +
                  layout.copyRect.right -
                  cm.codeBadgePaddingHorizontal -
                  copyTp.width;
        copyTp.paint(
          canvas,
          Offset(
            copyTextX,
            topLeft.dy + layout.copyRect.top + cm.codeBadgePaddingVertical,
          ),
        );

        final double headerLineY = topLeft.dy + bw + layout.headerHeight;
        if (themeDrawsLine(bw)) {
          canvas.drawRect(
            Rect.fromLTWH(
              topLeft.dx + bw,
              headerLineY,
              math.max(0.0, layout.width - bw * 2.0),
              bw,
            ),
            styles.borderFillPaint,
          );
        }

        final double scrollX = layout.clipCode
            ? _scrollOffsetOf(layout.blockId)
            : 0.0;
        final double shiftDx = isRtl ? scrollX : -scrollX;
        if (layout.clipCode) {
          canvas.save();
          canvas.clipRect(
            Rect.fromLTWH(
              topLeft.dx + bw + bodyPad,
              topLeft.dy + layout.codeTop,
              math.max(0.0, layout.width - (bw + bodyPad) * 2.0),
              layout.codePainter.height,
            ),
          );
        }
        layout.codePainter.paint(
          canvas,
          Offset(
            topLeft.dx + layout.codeDx + shiftDx,
            topLeft.dy + layout.codeTop,
          ),
        );
        if (layout.clipCode) {
          canvas.restore();
          if (styles.horizontalScrollbar && layout.maxScrollOffset > 0.0) {
            final double bandExtent =
                cm.scrollbarTopSpacing +
                cm.scrollbarThickness +
                cm.scrollbarCrossAxisMargin;
            final Rect bandRect = Rect.fromLTWH(
              topLeft.dx + bw,
              topLeft.dy + layout.height - bw - bandExtent,
              math.max(0.0, layout.width - bw * 2.0),
              bandExtent,
            );
            _paintCanvasScrollbar(
              canvas: canvas,
              blockId: layout.blockId,
              bandRect: bandRect,
              viewportWidth: layout.viewportWidth,
              maxScrollOffset: layout.maxScrollOffset,
              scrollOffset: scrollX,
              theme: styles.theme,
            );
          }
        }
      case _CanvasTableLayout():
        final bool isRtl = _textDirection == TextDirection.rtl;
        final double maxScroll = horizontalOverflowExtent(
          layout.totalWidth,
          layout.maxAvailableWidth,
        );
        final bool clipH = maxScroll > 0.0;
        final double scrollX = clipH ? _scrollOffsetOf(layout.blockId) : 0.0;
        final double shiftDx = isRtl ? scrollX : -scrollX;
        final double gridH = layout.gridHeight;
        if (clipH) {
          canvas.save();
          canvas.clipRect(
            Rect.fromLTWH(
              topLeft.dx,
              topLeft.dy,
              layout.maxAvailableWidth,
              gridH,
            ),
          );
        }
        final double tx = topLeft.dx + layout.tableStartX + shiftDx;
        final Paint? borderPaint = styles.tableBorderStrokePaint;

        for (int r = 0; r < layout.rows.length; r++) {
          final _CanvasTableRowLayout row = layout.rows[r];
          final Color? fill = row.fill;
          if (fill != null) {
            final Rect rowRect = Rect.fromLTWH(
              tx,
              topLeft.dy + row.top,
              layout.totalWidth,
              row.height,
            );
            final Paint fillPaint = styles.tableRowFillPaint..color = fill;
            canvas.drawRect(rowRect, fillPaint);
          }
          for (int c = 0; c < row.cells.length; c++) {
            final _CanvasTableCellLayout cell = row.cells[c];
            cell.painter?.paint(
              canvas,
              Offset(topLeft.dx + cell.dx + shiftDx, topLeft.dy + cell.dy),
            );
          }
        }

        if (borderPaint != null) {
          final double bw = borderPaint.strokeWidth;
          final double halfBw = bw * 0.5;
          canvas.drawRect(
            Rect.fromLTWH(
              tx + halfBw,
              topLeft.dy + halfBw,
              math.max(0.0, layout.totalWidth - bw),
              math.max(0.0, gridH - bw),
            ),
            borderPaint,
          );
          if (layout.colWidths.length > 1) {
            if (!layout.hasColspan) {
              double colX = 0.0;
              for (int k = 0; k < layout.colWidths.length - 1; k++) {
                final int colIdx = isRtl ? layout.colWidths.length - 1 - k : k;
                colX += layout.colWidths[colIdx];
                canvas.drawLine(
                  Offset(tx + colX, topLeft.dy),
                  Offset(tx + colX, topLeft.dy + gridH),
                  borderPaint,
                );
              }
            } else {
              final int dividerCols = layout.colWidths.length - 1;
              final List<double> dividerXs = List<double>.filled(
                dividerCols,
                0.0,
              );
              double acc = 0.0;
              for (int k = 0; k < dividerCols; k++) {
                acc += layout.colWidths[k];
                dividerXs[k] = isRtl
                    ? (tx + layout.totalWidth - acc)
                    : (tx + acc);
              }
              for (int r = 0; r < layout.rows.length; r++) {
                final _CanvasTableRowLayout row = layout.rows[r];
                final double rowTop = topLeft.dy + row.top;
                final double rowBottom = rowTop + row.height;
                for (int k = 0; k < dividerCols; k++) {
                  if (!row.skipVerticalBorder[k]) {
                    final double dividerX = dividerXs[k];
                    canvas.drawLine(
                      Offset(dividerX, rowTop),
                      Offset(dividerX, rowBottom),
                      borderPaint,
                    );
                  }
                }
              }
            }
          }
          for (int r = 1; r < layout.rows.length; r++) {
            final double lineY = topLeft.dy + layout.rows[r].top;
            canvas.drawLine(
              Offset(tx, lineY),
              Offset(tx + layout.totalWidth, lineY),
              borderPaint,
            );
          }
        }

        if (clipH) {
          canvas.restore();
          if (styles.horizontalScrollbar) {
            final MarkdownChromeMetrics cm = styles.theme.chromeMetrics;
            final double bandExtent =
                cm.scrollbarTopSpacing +
                cm.scrollbarThickness +
                cm.scrollbarCrossAxisMargin;
            final Rect bandRect = Rect.fromLTWH(
              topLeft.dx,
              topLeft.dy + gridH,
              layout.maxAvailableWidth,
              bandExtent,
            );
            _paintCanvasScrollbar(
              canvas: canvas,
              blockId: layout.blockId,
              bandRect: bandRect,
              viewportWidth: layout.maxAvailableWidth,
              maxScrollOffset: maxScroll,
              scrollOffset: scrollX,
              theme: styles.theme,
            );
          }
        }
    }
  }

  void _paintCanvasScrollbar({
    required Canvas canvas,
    required String blockId,
    required Rect bandRect,
    required double viewportWidth,
    required double maxScrollOffset,
    required double scrollOffset,
    required MarkdownThemeData theme,
  }) {
    final _CanvasBlockScrollState? state = _hScrollStates?[blockId];
    final bool isHovered = _hoveredOverflowBlockId == blockId;
    final bool isBarHovered = _hoveredScrollbarBlockId == blockId;
    final bool isPanning = state?.isPanning ?? false;
    final bool isDragging = state?.isThumbDragging ?? false;
    paintHorizontalScrollbar(
      canvas: canvas,
      bandRect: bandRect,
      viewportWidth: viewportWidth,
      maxScrollOffset: maxScrollOffset,
      scrollOffset: scrollOffset,
      textDirection: _textDirection,
      theme: theme,
      isActive: isHovered || isPanning,
      isTrackVisible: isBarHovered || isDragging,
      isDragging: isDragging,
    );
  }
}

bool _sameSimpleInlines(
  List<MarkdownInlineNode> a,
  List<MarkdownInlineNode> b,
) {
  if (identical(a, b)) {
    return true;
  }
  if (a.length != b.length) {
    return false;
  }
  for (int i = 0; i < a.length; i++) {
    final MarkdownInlineNode x = a[i];
    final MarkdownInlineNode y = b[i];
    if (x.runtimeType != y.runtimeType) {
      return false;
    }
    switch (x) {
      case TextNode():
        if (x.text != (y as TextNode).text) {
          return false;
        }
      case CodeSpanNode():
        if (x.literal != (y as CodeSpanNode).literal) {
          return false;
        }
      case SoftBreakNode():
      case HardBreakNode():
      case InlineBreakNode():
        continue;
      case EmphasisNode():
        if (!_sameSimpleInlines(x.children, (y as EmphasisNode).children)) {
          return false;
        }
      case StrongNode():
        if (!_sameSimpleInlines(x.children, (y as StrongNode).children)) {
          return false;
        }
      case StrikethroughNode():
        if (!_sameSimpleInlines(
          x.children,
          (y as StrikethroughNode).children,
        )) {
          return false;
        }
      case HighlightNode():
        if (!_sameSimpleInlines(x.children, (y as HighlightNode).children)) {
          return false;
        }
      case SubscriptNode():
      case SuperscriptNode():
      case LinkNode():
      case ImageNode():
      case PictureInlineNode():
      case MathInlineNode():
      case FootnoteRefNode():
      case KbdInlineNode():
      case AbbrInlineNode():
      case AnchorInlineNode():
      case RawHtmlInlineNode():
        return false;
    }
  }
  return true;
}

bool _sameCanvasBlockList(
  List<MarkdownBlockNode> a,
  List<MarkdownBlockNode> b,
) {
  if (identical(a, b)) {
    return true;
  }
  if (a.length != b.length) {
    return false;
  }
  for (int i = 0; i < a.length; i++) {
    if (!_sameCanvasBlock(a[i], b[i])) {
      return false;
    }
  }
  return true;
}

bool _sameCanvasBlock(MarkdownBlockNode a, MarkdownBlockNode b) {
  if (identical(a, b)) {
    return true;
  }
  if (a.runtimeType != b.runtimeType) {
    return false;
  }
  switch (a) {
    case HeadingNode():
      final HeadingNode other = b as HeadingNode;
      return a.level == other.level &&
          _sameSimpleInlines(a.children, other.children);
    case ParagraphNode():
      final ParagraphNode other = b as ParagraphNode;
      return isAnonymousParagraph(a) == isAnonymousParagraph(other) &&
          isEmptyParagraphNode(a) == isEmptyParagraphNode(other) &&
          _sameSimpleInlines(a.children, other.children);
    case ThematicBreakNode():
      return true;
    case CodeBlockNode():
      final CodeBlockNode other = b as CodeBlockNode;
      return a.language == other.language && a.literal == other.literal;
    case BlockQuoteNode():
      return _sameCanvasBlockList(a.children, (b as BlockQuoteNode).children);
    case ListNode():
      final ListNode other = b as ListNode;
      if (a.ordered != other.ordered ||
          a.start != other.start ||
          a.delimiter != other.delimiter ||
          a.tight != other.tight ||
          a.items.length != other.items.length) {
        return false;
      }
      final int start = sharedListItemPrefix(a.items, other.items);
      for (int i = start; i < a.items.length; i++) {
        assert(() {
          debugCanvasSameListItemChecks++;
          return true;
        }());
        if (!_sameCanvasBlock(a.items[i], other.items[i])) {
          return false;
        }
      }
      return true;
    case ListItemNode():
      final ListItemNode other = b as ListItemNode;
      return a.tight == other.tight &&
          a.isTaskItem == other.isTaskItem &&
          a.taskState == other.taskState &&
          _sameCanvasBlockList(a.children, other.children);
    case TableNode():
      final TableNode other = b as TableNode;
      if (a.headers.length != other.headers.length ||
          a.rows.length != other.rows.length ||
          a.alignments.length != other.alignments.length) {
        return false;
      }
      for (int i = 0; i < a.alignments.length; i++) {
        if (a.alignments[i] != other.alignments[i]) {
          return false;
        }
      }
      for (int c = 0; c < a.headers.length; c++) {
        if (a.headers[c].alignment != other.headers[c].alignment ||
            a.headers[c].colspan != other.headers[c].colspan ||
            rawTableCellIsHtmlHeader(a.headers[c]) !=
                rawTableCellIsHtmlHeader(other.headers[c]) ||
            !_sameSimpleInlines(
              a.headers[c].children,
              other.headers[c].children,
            )) {
          return false;
        }
      }
      for (int r = 0; r < a.rows.length; r++) {
        final List<TableCellNode> ra = a.rows[r];
        final List<TableCellNode> rb = other.rows[r];
        if (ra.length != rb.length) {
          return false;
        }
        for (int c = 0; c < ra.length; c++) {
          if (ra[c].alignment != rb[c].alignment ||
              ra[c].colspan != rb[c].colspan ||
              rawTableCellIsHtmlHeader(ra[c]) !=
                  rawTableCellIsHtmlHeader(rb[c]) ||
              !_sameSimpleInlines(ra[c].children, rb[c].children)) {
            return false;
          }
        }
      }
      return true;
    case FrontmatterNode():
    case AlertNode():
    case HtmlBlockNode():
    case DetailsBlockNode():
    case AlignedBlockNode():
    case FigureBlockNode():
    case MathBlockNode():
    case DefinitionListNode():
    case FootnoteDefinitionNode():
    case FootnoteSectionNode():
      return false;
  }
}

final class _ResolvedCanvasStyles {
  _ResolvedCanvasStyles({
    required this.theme,
    required this.env,
    required this.stream,
    required this.softBreakAsHardBreak,
    required this.horizontalScrollbar,
  });

  static const MarkdownOptions _softBreakHardOptions = MarkdownOptions(
    softBreakAsHardBreak: true,
  );

  final MarkdownThemeData theme;
  final MarkdownRenderEnvironment env;

  /// The stream the blocks are read from.
  final MarkdownStreamIdentity stream;
  final bool softBreakAsHardBreak;
  final bool horizontalScrollbar;

  /// The id the canvas keeps the scroll offset and the copy state of [node]
  /// under.
  String idOf(MarkdownBlockNode node) => streamedBlockId(node, stream: stream);

  TextStyle? _bodyStyle;
  TextStyle get bodyStyle =>
      _bodyStyle ??= env.resolveTextStyle(theme.bodyTextStyle());

  TextStyle? _bodyCodeSpanStyle;
  TextStyle get bodyCodeSpanStyle => _bodyCodeSpanStyle ??= inlineCodeRunStyle(
    bodyStyle,
    theme,
    keepForeground: false,
  );

  final List<TextStyle?> _headingStyles = List<TextStyle?>.filled(6, null);
  TextStyle headingStyleFor(int level) {
    final int idx = (level - 1).clamp(0, 5);
    return _headingStyles[idx] ??= env.resolveTextStyle(
      theme.headingTextStyle(level),
    );
  }

  MarkdownThemeData? _quoteTheme;
  MarkdownThemeData get quoteTheme => _quoteTheme ??= markdownContainerTheme(
    theme,
    foreground: theme.effectiveBlockquoteForeground,
  );

  TextStyle? _quoteBodyStyle;
  TextStyle get quoteBodyStyle =>
      _quoteBodyStyle ??= env.resolveTextStyle(quoteTheme.bodyTextStyle());

  TextStyle? _quoteCodeSpanStyle;
  TextStyle get quoteCodeSpanStyle => _quoteCodeSpanStyle ??=
      inlineCodeRunStyle(quoteBodyStyle, quoteTheme, keepForeground: false);

  TextStyle? _markerStyle;
  TextStyle get markerStyle => _markerStyle ??= env.resolveTextStyle(
    theme.bodyTextStyle(color: theme.muted),
  );

  TextStyle? _codeStyle;
  TextStyle get codeStyle =>
      _codeStyle ??= env.resolveTextStyle(theme.codeTextStyle());

  TextStyle? _badgeStyle;
  TextStyle get badgeStyle => _badgeStyle ??= env.resolveTextStyle(
    TextStyle(
      color: theme.muted,
      fontSize: theme.codeFontSize * theme.chromeMetrics.codeBadgeFontScale,
      fontWeight: codeBadgeFontWeight,
      fontFamily: theme.effectiveCodeFontFamily,
      fontFamilyFallback: MarkdownThemeData.defaultCodeFontFallback,
    ),
  );

  TextStyle? _tableHeaderStyle;
  TextStyle get tableHeaderStyle => _tableHeaderStyle ??= env.resolveTextStyle(
    theme.bodyTextStyle().copyWith(fontWeight: tableHeaderFontWeight),
  );

  TextStyle? _tableHeaderCodeSpanStyle;
  TextStyle get tableHeaderCodeSpanStyle => _tableHeaderCodeSpanStyle ??=
      inlineCodeRunStyle(tableHeaderStyle, theme, keepForeground: false);

  TextStyle? _tableBodyStyle;
  TextStyle get tableBodyStyle => _tableBodyStyle ??= env.resolveTextStyle(
    theme.bodyTextStyle().copyWith(fontWeight: bodyRunFontWeight),
  );

  TextStyle? _tableBodyCodeSpanStyle;
  TextStyle get tableBodyCodeSpanStyle => _tableBodyCodeSpanStyle ??=
      inlineCodeRunStyle(tableBodyStyle, theme, keepForeground: false);

  TextStyle? _quoteTableHeaderStyle;
  TextStyle get quoteTableHeaderStyle =>
      _quoteTableHeaderStyle ??= env.resolveTextStyle(
        quoteTheme.bodyTextStyle().copyWith(fontWeight: tableHeaderFontWeight),
      );

  TextStyle? _quoteTableHeaderCodeSpanStyle;
  TextStyle get quoteTableHeaderCodeSpanStyle =>
      _quoteTableHeaderCodeSpanStyle ??= inlineCodeRunStyle(
        quoteTableHeaderStyle,
        quoteTheme,
        keepForeground: false,
      );

  TextStyle? _quoteTableBodyStyle;
  TextStyle get quoteTableBodyStyle =>
      _quoteTableBodyStyle ??= env.resolveTextStyle(
        quoteTheme.bodyTextStyle().copyWith(fontWeight: bodyRunFontWeight),
      );

  TextStyle? _quoteTableBodyCodeSpanStyle;
  TextStyle get quoteTableBodyCodeSpanStyle =>
      _quoteTableBodyCodeSpanStyle ??= inlineCodeRunStyle(
        quoteTableBodyStyle,
        quoteTheme,
        keepForeground: false,
      );

  Paint? _borderFillPaint;
  Paint get borderFillPaint => _borderFillPaint ??= Paint()
    ..color = theme.border
    ..isAntiAlias = false;

  Paint? _borderStrokePaint;

  /// The stroke of a card's border, or null when the card border width
  /// draws no line.
  Paint? get borderStrokePaint {
    final double width = theme.chromeMetrics.cardBorderWidth;
    if (themeDrawsLine(width)) {
      return _borderStrokePaint ??= Paint()
        ..color = theme.border
        ..style = PaintingStyle.stroke
        ..isAntiAlias = false
        ..strokeWidth = width;
    }
    return null;
  }

  Paint? _tableBorderStrokePaint;

  /// The stroke of a table's grid, or null when the table border width
  /// draws no line.
  Paint? get tableBorderStrokePaint {
    final double width = theme.tableMetrics.borderWidth;
    if (themeDrawsLine(width)) {
      return _tableBorderStrokePaint ??= Paint()
        ..color = theme.effectiveTableBorder
        ..style = PaintingStyle.stroke
        ..isAntiAlias = false
        ..strokeWidth = width;
    }
    return null;
  }

  Paint? _codeBgPaint;
  Paint get codeBgPaint =>
      _codeBgPaint ??= Paint()..color = theme.codeBackground;

  Paint? _badgeBgPaint;
  Paint get badgeBgPaint => _badgeBgPaint ??= Paint()
    ..color = theme.border.withValues(
      alpha: theme.chromeMetrics.codeBadgeFillAlpha,
    );

  Paint? _quoteBgPaint;
  Paint get quoteBgPaint => _quoteBgPaint ??= Paint()
    ..color = theme.effectiveBlockquoteBackground
    ..isAntiAlias = false;

  Paint? _quoteBorderPaint;
  Paint get quoteBorderPaint => _quoteBorderPaint ??= Paint()
    ..color = theme.effectiveBlockquoteBorder
    ..isAntiAlias = false;

  Paint? _accentFillPaint;
  Paint get accentFillPaint =>
      _accentFillPaint ??= Paint()..color = theme.accent;

  double get _checkboxBorderWidth =>
      theme.listMetrics.checkboxBorderWidth *
      theme.listMetrics.scaleFactorFor(theme.fontSize);

  Paint? _accentStrokePaint;

  /// The border stroke of a checked task box, or null when the checkbox
  /// border width draws no line.
  Paint? get accentStrokePaint {
    final double width = _checkboxBorderWidth;
    if (themeDrawsLine(width)) {
      return _accentStrokePaint ??= Paint()
        ..color = theme.accent
        ..style = PaintingStyle.stroke
        ..strokeWidth = width;
    }
    return null;
  }

  Paint? _mutedStrokePaint;

  /// The border stroke of an unchecked task box, or null when the checkbox
  /// border width draws no line.
  Paint? get mutedStrokePaint {
    final double width = _checkboxBorderWidth;
    if (themeDrawsLine(width)) {
      return _mutedStrokePaint ??= Paint()
        ..color = theme.muted
        ..style = PaintingStyle.stroke
        ..strokeWidth = width;
    }
    return null;
  }

  Paint? _bulletPaint;

  /// The paint of unordered list markers, kept for them alone, as
  /// `paintMarkdownBullet` sets its style and stroke width.
  Paint get bulletPaint => _bulletPaint ??= Paint()..color = theme.muted;

  Paint? _checkmarkStrokePaint;

  /// The stroke of a checked task box's mark, or null when the checkmark
  /// stroke width draws no line.
  Paint? get checkmarkStrokePaint {
    final double width =
        theme.listMetrics.checkboxStrokeWidth *
        theme.listMetrics.scaleFactorFor(theme.fontSize);
    if (themeDrawsLine(width)) {
      return _checkmarkStrokePaint ??= Paint()
        ..color = theme.effectiveTaskCheckColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = width
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round;
    }
    return null;
  }

  Paint? _tableRowFillPaint;
  Paint get tableRowFillPaint =>
      _tableRowFillPaint ??= Paint()..isAntiAlias = false;

  TextStyle? _copyTextStyle;
  TextStyle get _resolvedCopyStyle => _copyTextStyle ??= env.resolveTextStyle(
    TextStyle(
      color: theme.muted,
      fontSize: theme.fontSize * theme.chromeMetrics.codeCopyFontScale,
      fontWeight: codeCopyFontWeight,
      fontFamily: theme.fontFamily,
    ),
  );

  TextPainter? _copyPainter;
  TextPainter get copyPainter => _copyPainter ??= TextPainter(
    text: TextSpan(text: 'Copy', style: _resolvedCopyStyle),
    textDirection: env.textDirection,
    textScaler: env.textScaler,
    locale: env.locale,
  )..layout();

  TextPainter? _copiedPainter;
  TextPainter get copiedPainter => _copiedPainter ??= TextPainter(
    text: TextSpan(
      text: 'Copied',
      style: _resolvedCopyStyle.copyWith(color: theme.accent),
    ),
    textDirection: env.textDirection,
    textScaler: env.textScaler,
    locale: env.locale,
  )..layout();

  final Map<String, TextPainter> _badgePainters = <String, TextPainter>{};
  final Map<(String, double), TextPainter> _orderedMarkerPainters =
      <(String, double), TextPainter>{};

  TextPainter badgePainterFor(String badgeText) =>
      _badgePainters[badgeText] ??= TextPainter(
        text: TextSpan(text: badgeText, style: badgeStyle),
        textDirection: env.textDirection,
        textScaler: env.textScaler,
        locale: env.locale,
      )..layout();

  TextPainter orderedMarkerPainterFor(String label, double markerWidth) =>
      _orderedMarkerPainters[(label, markerWidth)] ??= TextPainter(
        text: TextSpan(text: label, style: markerStyle),
        textAlign: TextAlign.end,
        textDirection: env.textDirection,
        textScaler: env.textScaler,
        locale: env.locale,
      )..layout(minWidth: markerWidth, maxWidth: markerWidth);

  void dispose() {
    _copyPainter?.dispose();
    _copyPainter = null;
    _copiedPainter?.dispose();
    _copiedPainter = null;
    for (final TextPainter tp in _badgePainters.values) {
      tp.dispose();
    }
    _badgePainters.clear();
    for (final TextPainter tp in _orderedMarkerPainters.values) {
      tp.dispose();
    }
    _orderedMarkerPainters.clear();
  }

  TextPainter _newPainter({
    required InlineSpan span,
    TextAlign textAlign = TextAlign.start,
  }) {
    return TextPainter(
      text: span,
      textAlign: textAlign,
      textDirection: env.textDirection,
      textScaler: env.textScaler,
      locale: env.locale,
    );
  }

  /// Lays [painter] out at exactly [width] with [span], a paragraph's or a
  /// heading's fast span, drawing each tab its code spans hold at
  /// [codeTabOffsets] to the next tab stop of its line through
  /// [layoutInlineCodeTabs]; a span with no such tab is laid out as it is.
  static void _layoutInlineText(
    TextPainter painter, {
    required InlineSpan span,
    required Int32List? codeTabOffsets,
    required double width,
  }) {
    if (codeTabOffsets == null) {
      painter
        ..text = span
        ..layout(minWidth: width, maxWidth: width);
      return;
    }
    layoutInlineCodeTabs(
      painter,
      content: span as TextSpan,
      tabOffsets: codeTabOffsets,
      minWidth: width,
      maxWidth: width,
    );
  }

  double? _bodyBaseline;
  double get bodyBaseline => _bodyBaseline ??= measureBodyAlphabeticBaseline(
    style: bodyStyle,
    textDirection: env.textDirection,
    textScaler: env.textScaler,
    locale: env.locale,
  );

  double get scrollbarBandExtent {
    final MarkdownChromeMetrics cm = theme.chromeMetrics;
    return cm.scrollbarTopSpacing +
        cm.scrollbarThickness +
        cm.scrollbarCrossAxisMargin;
  }

  _CanvasNodeLayout layoutBlock(
    MarkdownBlockNode node,
    double maxWidth, {
    required int listDepth,
    MarkdownBlockNode? previousNode,
    _CanvasNodeLayout? previousLayout,
    TextAlign textAlign = TextAlign.start,
    TextStyle? paragraphStyleOverride,
    MarkdownThemeData? themeOverride,
    bool insideContainerHScroll = false,
    NestedInsetMemo? nestedInsetMemo,
    bool nestedInsetChecked = false,
  }) {
    final MarkdownThemeData activeTheme = themeOverride ?? theme;
    switch (node) {
      case HeadingNode():
        final MarkdownBlockMetrics bm = activeTheme.blockMetrics;
        final FastTextChrome chrome = headingChromeOf(
          node.level,
          bm,
          activeTheme,
        );
        final double topPad = chrome.topPadding;
        final bool hasDivider = chrome.dividerColor != null;
        if (!inlinesDrawLine(
          node.children,
          softBreakAsHardBreak: softBreakAsHardBreak,
        )) {
          final double? dividerY = hasDivider
              ? topPad + chrome.dividerSpacing
              : null;
          final double totalHeight =
              topPad +
              (hasDivider
                  ? chrome.dividerSpacing + chrome.dividerThickness
                  : 0.0);
          return _CanvasHeadingLayout(
            height: totalHeight,
            textRuns: const <_CanvasTextRun>[],
            level: node.level,
            painter: null,
            width: maxWidth,
            topPad: topPad,
            dividerY: dividerY,
            dividerThickness: chrome.dividerThickness,
          );
        }
        final TextStyle effectiveStyle = themeOverride == null
            ? headingStyleFor(node.level)
            : env.resolveTextStyle(activeTheme.headingTextStyle(node.level));
        final ({InlineSpan span, String plainText, Int32List? codeTabOffsets})
        built = buildFastSimpleInlineSpan(
          node.children,
          effectiveStyle,
          activeTheme,
          softBreakAsHardBreak: softBreakAsHardBreak,
        );
        final TextPainter? prevPainter = previousLayout is _CanvasHeadingLayout
            ? previousLayout.painter
            : null;
        final TextPainter tp =
            prevPainter ?? _newPainter(span: built.span, textAlign: textAlign);
        tp.textAlign = textAlign;
        _layoutInlineText(
          tp,
          span: built.span,
          codeTabOffsets: built.codeTabOffsets,
          width: maxWidth,
        );
        final double? dividerY = hasDivider
            ? topPad + tp.height + chrome.dividerSpacing
            : null;
        final double totalHeight =
            topPad +
            tp.height +
            (hasDivider
                ? chrome.dividerSpacing + chrome.dividerThickness
                : 0.0);
        return _CanvasHeadingLayout(
          height: totalHeight,
          textRuns: <_CanvasTextRun>[
            _CanvasTextRun(
              painter: tp,
              dx: 0.0,
              dy: topPad,
              plainText: built.plainText,
            ),
          ],
          level: node.level,
          painter: tp,
          width: maxWidth,
          topPad: topPad,
          dividerY: dividerY,
          dividerThickness: chrome.dividerThickness,
        );

      case ParagraphNode():
        if (!inlinesDrawLine(
          node.children,
          softBreakAsHardBreak: softBreakAsHardBreak,
        )) {
          return _CanvasParagraphLayout(
            height: 0.0,
            textRuns: const <_CanvasTextRun>[],
            painter: null,
          );
        }
        final TextStyle effStyle =
            paragraphStyleOverride ??
            (identical(activeTheme, theme) || activeTheme == theme
                ? bodyStyle
                : env.resolveTextStyle(activeTheme.bodyTextStyle()));
        final TextStyle? cachedCodeStyle =
            (identical(effStyle, _bodyStyle) &&
                (identical(activeTheme, theme) || activeTheme == theme))
            ? bodyCodeSpanStyle
            : (identical(effStyle, _quoteBodyStyle)
                  ? quoteCodeSpanStyle
                  : null);
        final ({InlineSpan span, String plainText, Int32List? codeTabOffsets})
        built = buildFastSimpleInlineSpan(
          node.children,
          effStyle,
          activeTheme,
          cachedCodeSpanStyle: cachedCodeStyle,
          softBreakAsHardBreak: softBreakAsHardBreak,
        );
        final TextPainter? prevPainter =
            previousLayout is _CanvasParagraphLayout
            ? previousLayout.painter
            : null;
        final TextPainter tp =
            prevPainter ?? _newPainter(span: built.span, textAlign: textAlign);
        tp.textAlign = textAlign;
        _layoutInlineText(
          tp,
          span: built.span,
          codeTabOffsets: built.codeTabOffsets,
          width: maxWidth,
        );
        return _CanvasParagraphLayout(
          height: tp.height,
          textRuns: <_CanvasTextRun>[
            _CanvasTextRun(
              painter: tp,
              dx: 0.0,
              dy: 0.0,
              plainText: built.plainText,
            ),
          ],
          painter: tp,
        );

      case ThematicBreakNode():
        final MarkdownBlockMetrics bm = activeTheme.blockMetrics;
        return _CanvasThematicBreakLayout(
          height:
              bm.thematicBreakVerticalPadding * 2.0 + bm.thematicBreakThickness,
          width: maxWidth,
          topPadding: bm.thematicBreakVerticalPadding,
          thickness: bm.thematicBreakThickness,
        );

      case BlockQuoteNode():
        final MarkdownBlockMetrics bm = activeTheme.blockMetrics;
        final MarkdownThemeData quoteThemeResolved = themeOverride == null
            ? quoteTheme
            : markdownContainerTheme(
                activeTheme,
                foreground: activeTheme.effectiveBlockquoteForeground,
              );
        final TextStyle quoteBodyResolved = themeOverride == null
            ? quoteBodyStyle
            : env.resolveTextStyle(quoteThemeResolved.bodyTextStyle());
        final bool isRtl = env.textDirection == TextDirection.rtl;
        final MarkdownOptions? fallbackOptions = softBreakAsHardBreak
            ? _softBreakHardOptions
            : null;
        final NestedInsetMemo? branchMemo =
            nestedInsetMemo ??
            ((!nestedInsetChecked && !insideContainerHScroll)
                ? nestedInsetMemoFor(
                    node,
                    theme: activeTheme,
                    textScaler: env.textScaler,
                    fallbackOptions: fallbackOptions,
                  )
                : null);
        final ({double fixed, double yieldable}) ownInsets =
            containerHorizontalInsets(
              node,
              activeTheme,
              activeTheme.fontSize,
              env.textScaler,
            );
        final ({bool overflows, double layoutWidth}) overflowPlan =
            resolveCanvasNestedContainerOverflow(
              node: node,
              availableWidth: maxWidth,
              insideContainerHScroll: insideContainerHScroll,
              nestedInsetMemo: branchMemo,
              ownFixed: ownInsets.fixed,
            );
        final bool startsHScroll = overflowPlan.overflows;
        final double contentWidth = overflowPlan.layoutWidth;
        final bool childInsideHScroll = insideContainerHScroll || startsHScroll;
        final bool childInMemoMode = branchMemo != null;
        final double childMaxW;
        final bool keepsEnd;
        if (branchMemo != null) {
          final ({double childWidth, bool keepsEnd}) insetPlan =
              resolveNestedInset(
                width: contentWidth,
                fixed: ownInsets.fixed,
                yieldable: ownInsets.yieldable,
                requiredBelow: branchMemo.requiredBelow(
                  node,
                  ownFixed: ownInsets.fixed,
                ),
              );
          childMaxW = insetPlan.childWidth;
          keepsEnd = insetPlan.keepsEnd;
        } else {
          childMaxW = math.max(
            0.0,
            contentWidth - ownInsets.fixed - ownInsets.yieldable,
          );
          keepsEnd = true;
        }
        final double childDx = isRtl
            ? (keepsEnd ? ownInsets.yieldable : 0.0)
            : ownInsets.fixed;
        final double gap =
            quoteThemeResolved.blockSpacing * bm.nestedBlockSpacingFactor;
        final List<_CanvasNodeLayout> childLayouts = <_CanvasNodeLayout>[];
        final List<double> childOffsetsY = <double>[];
        final List<_CanvasTextRun> allRuns = <_CanvasTextRun>[];
        final BlockQuoteNode? prevQuote = previousNode is BlockQuoteNode
            ? previousNode
            : null;
        final _CanvasBlockQuoteLayout? prevQuoteLayout =
            previousLayout is _CanvasBlockQuoteLayout &&
                previousLayout.contentWidth == contentWidth &&
                previousLayout.width == maxWidth &&
                previousLayout.childMaxW == childMaxW &&
                previousLayout.childInMemoMode == childInMemoMode
            ? previousLayout
            : null;
        final double baseShiftX = (startsHScroll && isRtl)
            ? (maxWidth - contentWidth)
            : 0.0;
        final BlockGapContext quoteGapContext = BlockGapContext.blockContainer(
          gap,
          theme: quoteThemeResolved,
        );
        final VisibleBlocks visible = VisibleBlocks(
          node.children,
          showFrontmatter: true,
          fallbackOptions: fallbackOptions,
        );
        final ({double top, double bottom}) quotePadding =
            blockquoteVerticalPadding(
              node,
              bm,
              showFrontmatter: true,
              fallbackOptions: fallbackOptions,
              visible: visible,
            );
        double cy = quotePadding.top;
        int lastVisibleIdx = -1;
        for (int i = 0; i < node.children.length; i++) {
          final bool isEmpty = visible.isEmptyAt(i);
          final MarkdownBlockNode child = node.children[i];
          if (!isEmpty) {
            if (lastVisibleIdx >= 0) {
              cy += blockGap(
                quoteGapContext,
                node.children[lastVisibleIdx],
                i > lastVisibleIdx + 1
                    ? node.children.sublist(lastVisibleIdx + 1, i)
                    : const <MarkdownBlockNode>[],
                child,
                fallbackOptions: fallbackOptions,
              );
            } else if (i > 0) {
              cy += blockGap(
                quoteGapContext,
                null,
                node.children.sublist(0, i),
                child,
                fallbackOptions: fallbackOptions,
              );
            }
          }
          final _CanvasNodeLayout cl;
          if (prevQuote != null &&
              prevQuoteLayout != null &&
              i < prevQuote.children.length &&
              i < prevQuoteLayout.children.length &&
              (identical(prevQuote.children[i], child) ||
                  (prevQuote.children[i].span.length == child.span.length &&
                      _sameCanvasBlock(prevQuote.children[i], child)))) {
            cl = prevQuoteLayout.children[i];
          } else {
            cl = layoutBlock(
              child,
              childMaxW,
              listDepth: listDepth,
              previousNode: prevQuote != null && i < prevQuote.children.length
                  ? prevQuote.children[i]
                  : null,
              previousLayout:
                  prevQuoteLayout != null && i < prevQuoteLayout.children.length
                  ? prevQuoteLayout.children[i]
                  : null,
              textAlign: textAlign,
              paragraphStyleOverride: quoteBodyResolved,
              themeOverride: quoteThemeResolved,
              insideContainerHScroll: childInsideHScroll,
              nestedInsetMemo: branchMemo,
              nestedInsetChecked: true,
            );
          }
          childOffsetsY.add(cy);
          childLayouts.add(cl);
          for (int r = 0; r < cl.textRuns.length; r++) {
            final _CanvasTextRun run = cl.textRuns[r];
            final String? innerOverflow = run.overflowBlockId;
            allRuns.add(
              _CanvasTextRun(
                painter: run.painter,
                dx: baseShiftX + childDx + run.dx,
                dy: cy + run.dy,
                plainText: run.plainText,
                overflowBlockId: startsHScroll
                    ? (innerOverflow ?? idOf(node))
                    : innerOverflow,
                outerOverflowBlockId: startsHScroll && innerOverflow != null
                    ? idOf(node)
                    : run.outerOverflowBlockId,
              ),
            );
          }
          cy += cl.height;
          if (!isEmpty) {
            lastVisibleIdx = i;
          }
        }
        final int quoteTrailingStart = lastVisibleIdx >= 0
            ? lastVisibleIdx + 1
            : 0;
        if (quoteTrailingStart < node.children.length) {
          cy += blockGap(
            quoteGapContext,
            lastVisibleIdx >= 0 ? node.children[lastVisibleIdx] : null,
            node.children.sublist(quoteTrailingStart),
            null,
            fallbackOptions: fallbackOptions,
          );
        }
        final double contentHeight = math.max(
          quotePadding.top + quotePadding.bottom,
          cy + quotePadding.bottom,
        );
        final double barExtent = (startsHScroll && horizontalScrollbar)
            ? scrollbarBandExtent
            : 0.0;
        final double totalHeight = contentHeight + barExtent;
        bool hasChildOverflow = false;
        for (int i = 0; i < childLayouts.length; i++) {
          if (childLayouts[i].hasHorizontalOverflow) {
            hasChildOverflow = true;
            break;
          }
        }
        return _CanvasBlockQuoteLayout(
          height: totalHeight,
          textRuns: allRuns,
          blockId: idOf(node),
          width: maxWidth,
          contentWidth: contentWidth,
          contentHeight: contentHeight,
          childDx: childDx,
          childMaxW: childMaxW,
          childInMemoMode: childInMemoMode,
          childOffsetsY: childOffsetsY,
          children: childLayouts,
          firstVisibleChildIndex: visible.firstVisibleIndex,
          backgroundColor: activeTheme.effectiveBlockquoteBackground,
          borderColor: activeTheme.effectiveBlockquoteBorder,
          hasHorizontalOverflow:
              horizontalOverflowExtent(contentWidth, maxWidth) > 0.0 ||
              hasChildOverflow,
        );

      case ListNode():
        return _layoutList(
          node,
          maxWidth,
          listDepth: listDepth,
          activeTheme: activeTheme,
          textAlign: textAlign,
          previousNode: previousNode is ListNode ? previousNode : null,
          previousLayout: previousLayout is _CanvasListLayout
              ? previousLayout
              : null,
          insideContainerHScroll: insideContainerHScroll,
          nestedInsetMemo: nestedInsetMemo,
          nestedInsetChecked: nestedInsetChecked,
        );

      case ListItemNode():
        return _layoutList(
          ListNode(
            blockId: node.blockId,
            items: <ListItemNode>[node],
            ordered: false,
            tight: node.tight ?? false,
          ),
          maxWidth,
          listDepth: listDepth,
          activeTheme: activeTheme,
          textAlign: textAlign,
          insideContainerHScroll: insideContainerHScroll,
          nestedInsetMemo: nestedInsetMemo,
          nestedInsetChecked: nestedInsetChecked,
        );

      case CodeBlockNode():
        return _layoutCodeBlock(
          node,
          maxWidth,
          previousLayout: previousLayout is _CanvasCodeBlockLayout
              ? previousLayout
              : null,
        );

      case TableNode():
        return _layoutTable(
          node,
          maxWidth,
          activeTheme: activeTheme,
          previousNode: previousNode is TableNode ? previousNode : null,
          previousLayout: previousLayout is _CanvasTableLayout
              ? previousLayout
              : null,
        );

      case FrontmatterNode():
      case AlertNode():
      case HtmlBlockNode():
      case DetailsBlockNode():
      case AlignedBlockNode():
      case FigureBlockNode():
      case MathBlockNode():
      case DefinitionListNode():
      case FootnoteDefinitionNode():
      case FootnoteSectionNode():
        return _CanvasParagraphLayout(
          height: 0.0,
          textRuns: const <_CanvasTextRun>[],
          painter: _newPainter(span: const TextSpan(text: ''))..layout(),
        );
    }
  }

  /// Item [index] of [list] as a list of one with the item's own number.
  ListNode _listOfItem(ListNode list, int index) => ListNode(
    blockId: listItemBranchId(list, index, stream: stream),
    items: <ListItemNode>[list.items[index]],
    ordered: list.ordered,
    start: list.start + index,
    delimiter: list.delimiter,
    tight: list.tight,
  );

  _CanvasListLayout _layoutList(
    ListNode node,
    double maxWidth, {
    required int listDepth,
    required MarkdownThemeData activeTheme,
    required TextAlign textAlign,
    ListNode? previousNode,
    _CanvasListLayout? previousLayout,
    bool insideContainerHScroll = false,
    NestedInsetMemo? nestedInsetMemo,
    bool nestedInsetChecked = false,
    ({ListItemBranch branch, double orderedMarkerWidth})? itemBranch,
  }) {
    final List<ListItemNode> items = node.items;
    if (items.isEmpty) {
      return _CanvasListLayout.empty;
    }

    final MarkdownOptions? fallbackOptions = softBreakAsHardBreak
        ? _softBreakHardOptions
        : null;
    // The items of a list that is the outermost container each start a deep
    // branch of their own when they nest deeply enough, so an item is laid
    // out from itself alone and leaves the items beside it as they are.
    final bool itemsStartBranches =
        nestedInsetMemo == null &&
        !nestedInsetChecked &&
        !insideContainerHScroll;
    final NestedInsetMemo? branchMemo = nestedInsetMemo;
    final MarkdownListMetrics lm = activeTheme.listMetrics;
    final double orderedWidth = itemBranch != null
        ? itemBranch.orderedMarkerWidth
        : (node.ordered
              ? lm.orderedMarkerWidth(
                  start: node.start,
                  itemCount: items.length,
                  delimiterLength: node.delimiter.length,
                  fontSize: activeTheme.fontSize,
                  textScaler: env.textScaler,
                )
              : 0.0);
    final ({bool overflows, double layoutWidth}) overflowPlan =
        itemBranch != null
        ? resolveNestedContainerOverflowWidth(
            availableWidth: maxWidth,
            triggerWidth: itemBranch.branch.triggerWidth,
            expandedChildWidth: itemBranch.branch.expandedChildWidth,
          )
        : resolveCanvasNestedContainerOverflow(
            node: node,
            availableWidth: maxWidth,
            insideContainerHScroll: insideContainerHScroll,
            nestedInsetMemo: branchMemo,
            ownFixed: branchMemo == null
                ? 0.0
                : containerHorizontalInsets(
                    node,
                    activeTheme,
                    activeTheme.fontSize,
                    env.textScaler,
                  ).fixed,
          );
    final bool startsHScroll = overflowPlan.overflows;
    final double layoutWidth = overflowPlan.layoutWidth;
    final bool childInsideHScroll = insideContainerHScroll || startsHScroll;
    // An item is reused by its width alone: in an outermost list it is its own
    // branch, and in a list inside a container an item that holds a container
    // is three levels deep whatever lies beside it.
    final bool canReuseItems =
        previousNode != null &&
        previousLayout != null &&
        previousNode.ordered == node.ordered &&
        previousNode.start == node.start &&
        previousNode.delimiter == node.delimiter &&
        previousNode.tight == node.tight &&
        previousLayout.contentWidth == layoutWidth &&
        previousLayout.viewportWidth == maxWidth &&
        (!node.ordered || previousLayout.orderedMarkerWidth == orderedWidth);

    final bool scalarItemGaps = listUsesScalarItemGap(
      node,
      fallbackOptions: fallbackOptions,
    );
    final double itemGap = node.tight
        ? lm.tightItemSpacing
        : lm.looseItemSpacing;
    final double lineHeightPx = scaledBodyLineHeight(
      fontSize: activeTheme.fontSize,
      lineHeight: activeTheme.lineHeight,
      textScaler: env.textScaler,
    );
    final double baseBodyBaseline = bodyBaseline;
    final double checkboxSize = lm.effectiveCheckboxSize(activeTheme.fontSize);
    final double effMarkerGap = lm.effectiveMarkerGap(activeTheme.fontSize);
    final bool isRtl = env.textDirection == TextDirection.rtl;
    final bool isRootTheme =
        identical(activeTheme, theme) || activeTheme == theme;
    final bool isQuoteTheme =
        !isRootTheme &&
        (identical(activeTheme, _quoteTheme) || activeTheme == quoteTheme);
    final TextStyle itemParagraphStyle = isRootTheme
        ? bodyStyle
        : (isQuoteTheme
              ? quoteBodyStyle
              : env.resolveTextStyle(activeTheme.bodyTextStyle()));
    final MarkdownThemeData? childThemeOverride = isRootTheme
        ? null
        : activeTheme;
    final MarkdownBulletShape? sharedShape = node.ordered
        ? null
        : bulletShapeForDepth(listDepth);
    final BulletGeometry? sharedGeometry = sharedShape == null
        ? null
        : BulletGeometry.of(sharedShape, lm, itemParagraphStyle, env);

    final int shared = canReuseItems
        ? sharedListItemPrefix(previousNode.items, items)
        : 0;

    final List<_CanvasListItemLayout> nextPrefix;
    int prefixRuns = 0;
    int prefixChars = 0;
    bool prefixHasOverflow = false;
    double y = 0.0;

    if (shared > 0 && previousLayout != null) {
      if (shared >= previousLayout.prefixCount &&
          previousLayout.prefixCount == previousLayout.prefixItems.length) {
        nextPrefix = previousLayout.prefixItems;
        prefixRuns = previousLayout.prefixRunCount;
        prefixChars = previousLayout.prefixCharCount;
        prefixHasOverflow = previousLayout.prefixHasHorizontalOverflow;
        for (int g = previousLayout.prefixCount; g < shared; g++) {
          final _CanvasListItemLayout grad = previousLayout.itemAt(g);
          nextPrefix.add(grad);
          if (grad.hasHorizontalOverflow) {
            prefixHasOverflow = true;
          }
          if (grad.runCount > 0) {
            prefixChars = prefixRuns > 0
                ? prefixChars + 1 + grad.charCount
                : grad.charCount;
            prefixRuns += grad.runCount;
          }
        }
      } else {
        nextPrefix = <_CanvasListItemLayout>[];
        for (int g = 0; g < shared; g++) {
          final _CanvasListItemLayout grad = previousLayout.itemAt(g);
          nextPrefix.add(grad);
          if (grad.hasHorizontalOverflow) {
            prefixHasOverflow = true;
          }
          if (grad.runCount > 0) {
            prefixChars = prefixRuns > 0
                ? prefixChars + 1 + grad.charCount
                : grad.charCount;
            prefixRuns += grad.runCount;
          }
        }
      }
      final _CanvasListItemLayout lastPrefix = nextPrefix[shared - 1];
      y = lastPrefix.offsetY + lastPrefix.height;
    } else {
      nextPrefix = <_CanvasListItemLayout>[];
    }

    final List<_CanvasListItemLayout> tailItems = <_CanvasListItemLayout>[];
    int tailRuns = 0;
    int tailChars = 0;
    bool tailHasOverflow = false;

    for (int i = shared; i < items.length; i++) {
      if (i > 0) {
        y += scalarItemGaps
            ? itemGap
            : listItemGapAfter(
                node,
                i - 1,
                activeTheme,
                fallbackOptions: fallbackOptions,
              );
      }
      final ListItemNode item = items[i];
      final bool hasPrevItem =
          canReuseItems &&
          i < previousNode.items.length &&
          i < previousLayout.itemCount;
      if (hasPrevItem &&
          (identical(previousNode.items[i], item) ||
              (previousNode.items[i].span.length == item.span.length &&
                  _sameCanvasBlock(previousNode.items[i], item)))) {
        final _CanvasListItemLayout reused = previousLayout
            .itemAt(i)
            .movedTo(y);
        tailItems.add(reused);
        if (reused.hasHorizontalOverflow) {
          tailHasOverflow = true;
        }
        if (reused.runCount > 0) {
          tailChars = tailRuns > 0
              ? tailChars + 1 + reused.charCount
              : reused.charCount;
          tailRuns += reused.runCount;
        }
        y += reused.height;
        continue;
      }

      final ListItemNode? prevItemNode = hasPrevItem
          ? previousNode.items[i]
          : null;
      final _CanvasListItemLayout? prevItemLayout = hasPrevItem
          ? previousLayout.itemAt(i)
          : null;
      final ListItemBranch? branch = itemsStartBranches
          ? listItemBranchFor(
              item,
              gutterWidth:
                  (item.isTaskItem
                      ? checkboxSize
                      : (node.ordered ? orderedWidth : sharedGeometry!.width)) +
                  effMarkerGap,
              theme: activeTheme,
              textScaler: env.textScaler,
              fallbackOptions: fallbackOptions,
            )
          : null;
      if (branch != null) {
        final _CanvasListLayout? prevBranch = prevItemLayout?.branch;
        final _CanvasListItemLayout branchItem = _CanvasListItemLayout.branch(
          _layoutList(
            _listOfItem(node, i),
            maxWidth,
            listDepth: listDepth,
            activeTheme: activeTheme,
            textAlign: textAlign,
            previousNode: prevBranch == null
                ? null
                : _listOfItem(previousNode!, i),
            previousLayout: prevBranch,
            nestedInsetMemo: branch.memo,
            nestedInsetChecked: true,
            itemBranch: (branch: branch, orderedMarkerWidth: orderedWidth),
          ),
          offsetY: y,
        );
        tailItems.add(branchItem);
        if (branchItem.hasHorizontalOverflow) {
          tailHasOverflow = true;
        }
        if (branchItem.runCount > 0) {
          tailChars = tailRuns > 0
              ? tailChars + 1 + branchItem.charCount
              : branchItem.charCount;
          tailRuns += branchItem.runCount;
        }
        y += branchItem.height;
        continue;
      }

      assert(() {
        debugCanvasListItemLayouts++;
        return true;
      }());

      final double markerWidth;
      TextPainter? markerPainter;
      MarkdownBulletShape? bulletShape;
      BulletGeometry? bulletGeometry;
      final bool isTask = item.isTaskItem;
      final bool checked = item.taskState ?? false;
      final double checkboxTop = taskCheckboxTopOffset(
        lineHeightPx: lineHeightPx,
        checkboxSize: checkboxSize,
      );

      if (isTask) {
        markerWidth = checkboxSize;
      } else if (node.ordered) {
        markerWidth = orderedWidth;
        markerPainter = orderedMarkerPainterFor(
          '${node.start + i}${node.delimiter}',
          orderedWidth,
        );
      } else {
        bulletShape = sharedShape;
        bulletGeometry = sharedGeometry;
        markerWidth = sharedGeometry!.width;
      }

      final double gutterW = markerWidth + effMarkerGap;
      final double markerDx = isRtl
          ? math.max(0.0, layoutWidth - markerWidth)
          : 0.0;
      final double contentDx = isRtl ? 0.0 : gutterW;
      final double childMaxW = math.max(0.0, layoutWidth - gutterW);
      final List<_CanvasNodeLayout> childLayouts = <_CanvasNodeLayout>[];
      final List<double> childOffsetsY = <double>[];
      // The children of an item that was a branch of its own lie in its list
      // of one, laid out under other widths.
      final bool reusesChildren = prevItemLayout?.branch == null;
      final bool itemTight = node.isItemTight(i);
      final BlockGapContext itemChildGapContext = BlockGapContext.listItemChild(
        itemTight: itemTight,
        theme: activeTheme,
      );
      final VisibleBlocks visible = VisibleBlocks(
        item.children,
        showFrontmatter: true,
        fallbackOptions: fallbackOptions,
      );
      double cy = 0.0;
      int lastVisibleChildIdx = -1;
      int itemRuns = 0;
      int itemChars = 0;

      for (int j = 0; j < item.children.length; j++) {
        final bool isEmpty = visible.isEmptyAt(j);
        if (!isEmpty) {
          if (lastVisibleChildIdx >= 0) {
            cy += blockGap(
              itemChildGapContext,
              item.children[lastVisibleChildIdx],
              j > lastVisibleChildIdx + 1
                  ? item.children.sublist(lastVisibleChildIdx + 1, j)
                  : const <MarkdownBlockNode>[],
              item.children[j],
              fallbackOptions: fallbackOptions,
            );
          } else if (j > 0) {
            cy += blockGap(
              itemChildGapContext,
              null,
              item.children.sublist(0, j),
              item.children[j],
              fallbackOptions: fallbackOptions,
            );
          }
        }
        final _CanvasNodeLayout cl = layoutBlock(
          item.children[j],
          childMaxW,
          listDepth: listDepth + 1,
          previousNode:
              reusesChildren &&
                  prevItemNode != null &&
                  j < prevItemNode.children.length
              ? prevItemNode.children[j]
              : null,
          previousLayout:
              reusesChildren &&
                  prevItemLayout != null &&
                  j < prevItemLayout.children.length
              ? prevItemLayout.children[j]
              : null,
          textAlign: textAlign,
          paragraphStyleOverride: itemParagraphStyle,
          themeOverride: childThemeOverride,
          insideContainerHScroll: childInsideHScroll,
          nestedInsetMemo: branchMemo,
          nestedInsetChecked: true,
        );
        childOffsetsY.add(cy);
        childLayouts.add(cl);
        if (cl.totalRunCount > 0) {
          itemChars = itemRuns > 0
              ? itemChars + 1 + cl.totalCharCount
              : cl.totalCharCount;
          itemRuns += cl.totalRunCount;
        }
        cy += cl.height;
        if (!isEmpty) {
          lastVisibleChildIdx = j;
        }
      }
      final int itemTrailingStart = lastVisibleChildIdx >= 0
          ? lastVisibleChildIdx + 1
          : 0;
      if (itemTrailingStart < item.children.length) {
        cy += blockGap(
          itemChildGapContext,
          lastVisibleChildIdx >= 0 ? item.children[lastVisibleChildIdx] : null,
          item.children.sublist(itemTrailingStart),
          null,
          fallbackOptions: fallbackOptions,
        );
      }

      final int firstVis = visible.firstVisibleIndex;
      final double? rawChild0Baseline = firstVis < 0
          ? null
          : childLayouts[firstVis].firstBaseline;
      final double? child0Baseline = rawChild0Baseline == null
          ? null
          : childOffsetsY[firstVis] + rawChild0Baseline;
      final double markerBaseline = markerPainter != null
          ? markerPainter.computeDistanceToActualBaseline(
              TextBaseline.alphabetic,
            )
          : (bulletGeometry?.baseline ?? baseBodyBaseline);
      final double minMarkerH = isTask
          ? checkboxTop + checkboxSize
          : (markerPainter?.height ?? bulletGeometry?.height ?? lineHeightPx);
      final double markerDy;
      final double contentDy;
      final double alignedBaseline;
      final double itemHeight;
      if (child0Baseline != null) {
        final ({
          double markerDy,
          double contentDy,
          double alignedBaseline,
          double rowHeight,
        })
        aligned = alignBaselinePair(
          markerBaseline: markerBaseline,
          contentBaseline: child0Baseline,
          markerHeight: minMarkerH,
          contentHeight: cy,
        );
        markerDy = aligned.markerDy;
        contentDy = aligned.contentDy;
        alignedBaseline = aligned.alignedBaseline;
        itemHeight = aligned.rowHeight;
      } else {
        markerDy = 0.0;
        contentDy = 0.0;
        alignedBaseline = markerBaseline;
        itemHeight = math.max(minMarkerH, cy);
      }
      if (contentDy > 0.0) {
        for (int j = 0; j < childOffsetsY.length; j++) {
          childOffsetsY[j] += contentDy;
        }
      }
      final double itemCheckboxTop = checkboxTop + markerDy;
      final double itemBulletCenterY =
          (bulletGeometry?.centreDy ?? 0.0) + markerDy;
      bool itemHasOverflow = false;
      for (int j = 0; j < childLayouts.length; j++) {
        if (childLayouts[j].hasHorizontalOverflow) {
          itemHasOverflow = true;
          break;
        }
      }
      if (itemHasOverflow) {
        tailHasOverflow = true;
      }
      tailItems.add(
        _CanvasListItemLayout(
          offsetY: y,
          height: itemHeight,
          isTaskItem: isTask,
          taskChecked: checked,
          checkboxSize: checkboxSize,
          checkboxTop: itemCheckboxTop,
          bulletShape: bulletShape,
          bulletGeometry: bulletGeometry,
          bulletCenterY: itemBulletCenterY,
          markerPainter: markerPainter,
          markerDx: markerDx,
          markerDy: markerDy,
          contentDx: contentDx,
          childOffsetsY: childOffsetsY,
          children: childLayouts,
          firstVisibleChildIndex: firstVis,
          runCount: itemRuns,
          charCount: itemChars,
          alignedBaseline: alignedBaseline,
          hasHorizontalOverflow: itemHasOverflow,
        ),
      );
      if (itemRuns > 0) {
        tailChars = tailRuns > 0 ? tailChars + 1 + itemChars : itemChars;
        tailRuns += itemRuns;
      }
      y += itemHeight;
    }

    final int totalRuns = prefixRuns + tailRuns;
    final int totalChars = prefixRuns == 0
        ? tailChars
        : (tailRuns == 0 ? prefixChars : prefixChars + 1 + tailChars);
    final double barExtent = (startsHScroll && horizontalScrollbar)
        ? scrollbarBandExtent
        : 0.0;
    return _CanvasListLayout(
      height: y + barExtent,
      prefixItems: nextPrefix,
      prefixCount: shared,
      prefixRunCount: prefixRuns,
      prefixCharCount: prefixChars,
      prefixHasHorizontalOverflow: prefixHasOverflow,
      tailItems: tailItems,
      orderedMarkerWidth: orderedWidth,
      blockId: idOf(node),
      viewportWidth: maxWidth,
      contentWidth: layoutWidth,
      contentHeight: y,
      isRtl: isRtl,
      hasHorizontalOverflow:
          horizontalOverflowExtent(layoutWidth, maxWidth) > 0.0 ||
          prefixHasOverflow ||
          tailHasOverflow,
      totalRunCount: totalRuns,
      totalCharCount: totalChars,
    );
  }

  _CanvasCodeBlockLayout _layoutCodeBlock(
    CodeBlockNode node,
    double maxWidth, {
    _CanvasCodeBlockLayout? previousLayout,
  }) {
    final MarkdownChromeMetrics cm = theme.chromeMetrics;
    final bool isRtl = env.textDirection == TextDirection.rtl;
    final String? lang = node.language;
    final String badgeText = (lang != null && lang.isNotEmpty) ? lang : 'code';
    final String trimmed = node.literal.endsWith('\n')
        ? node.literal.substring(0, node.literal.length - 1)
        : node.literal;

    final TextPainter badgePainter = badgePainterFor(badgeText);
    final TextPainter copyTp = copyPainter;
    final TextPainter copiedTp = copiedPainter;

    final double bw = cm.cardBorderWidth;
    final double hPadH = cm.codeHeaderPaddingHorizontal;
    final double hPadV = cm.codeHeaderPaddingVertical;
    final double bPadH = cm.codeBadgePaddingHorizontal;
    final double bPadV = cm.codeBadgePaddingVertical;
    final double bodyPad = cm.codeBodyPadding;

    final double badgePillW = badgePainter.width + bPadH * 2.0;
    final double badgePillH = badgePainter.height + bPadV * 2.0;
    final double copyW = copyTp.width + bPadH * 2.0;
    final double copyPillH = copyTp.height + bPadV * 2.0;
    final double headerContentH = math.max(badgePillH, copyPillH);
    final double headerHeight = headerContentH + hPadV * 2.0;

    final double headerLeftInset = bw + hPadH;
    final double badgeLeft = isRtl
        ? math.max(headerLeftInset, maxWidth - headerLeftInset - badgePillW)
        : headerLeftInset;
    final double copyLeft = isRtl
        ? headerLeftInset
        : math.max(headerLeftInset, maxWidth - headerLeftInset - copyW);

    final RRect badgePillRect = RRect.fromRectAndRadius(
      Rect.fromLTWH(badgeLeft, bw + hPadV, badgePillW, badgePillH),
      Radius.circular(cm.codeBadgeBorderRadius),
    );
    final Rect copyRect = Rect.fromLTWH(
      copyLeft,
      bw + hPadV + (headerContentH - copyPillH) * 0.5,
      copyW,
      copyPillH,
    );

    // The resolved code style holds the text-spacing overrides, so the tab
    // stops count them. The code does not wrap, so the painter is laid out
    // with no width limit, wide enough for a line that starts with a tab.
    final TextSpan codeSpan = applyMarkdownCodeTabStops(
      TextSpan(text: trimmed, style: codeStyle),
      textScaler: env.textScaler,
      textDirection: env.textDirection,
    );
    final TextPainter codePainter = previousLayout != null
        ? (previousLayout.codePainter..text = codeSpan)
        : _newPainter(span: codeSpan);
    layoutCodeTabStopsText(codePainter);

    final double codeTop = bw + headerHeight + bw + bodyPad;
    final double innerCodeLeft = bw + bodyPad;
    final double innerCodeW = math.max(0.0, maxWidth - innerCodeLeft * 2.0);
    final double codeMaxScroll = horizontalOverflowExtent(
      codePainter.width,
      innerCodeW,
    );
    final bool clipCode = codeMaxScroll > 0.0;
    final double bandExtent =
        cm.scrollbarTopSpacing +
        cm.scrollbarThickness +
        cm.scrollbarCrossAxisMargin;
    final double extraBottom = (clipCode && horizontalScrollbar)
        ? math.max(0.0, bandExtent - bodyPad)
        : 0.0;
    final double totalHeight =
        codeTop + codePainter.height + bodyPad + extraBottom + bw;
    final double codeDx = isRtl
        ? innerCodeLeft + innerCodeW - codePainter.width
        : innerCodeLeft;

    return _CanvasCodeBlockLayout(
      height: totalHeight,
      textRuns: <_CanvasTextRun>[
        _CanvasTextRun(
          painter: codePainter,
          dx: codeDx,
          dy: codeTop,
          plainText: trimmed,
          overflowBlockId: clipCode ? idOf(node) : null,
        ),
      ],
      blockId: idOf(node),
      width: maxWidth,
      headerHeight: headerHeight,
      badgeText: badgeText,
      badgePainter: badgePainter,
      badgePillRect: badgePillRect,
      copyPainter: copyTp,
      copiedPainter: copiedTp,
      copyRect: copyRect,
      codePainter: codePainter,
      codeText: node.literal,
      codeDx: codeDx,
      codeTop: codeTop,
      clipCode: clipCode,
      viewportWidth: innerCodeW,
      maxScrollOffset: codeMaxScroll,
    );
  }

  _CanvasTableLayout _layoutTable(
    TableNode node,
    double maxWidth, {
    required MarkdownThemeData activeTheme,
    TableNode? previousNode,
    _CanvasTableLayout? previousLayout,
  }) {
    final List<TableCellNode> headers = node.headers;
    final List<List<TableCellNode>> rows = node.rows;
    final List<TableAlignment> alignments = node.alignments;
    final bool hasColspan = tableHasColspan(node);
    final int columnCount;
    if (hasColspan) {
      columnCount = tableColumnCount(node);
    } else {
      int maxCols = headers.length;
      for (int r = 0; r < rows.length; r++) {
        if (rows[r].length > maxCols) {
          maxCols = rows[r].length;
        }
      }
      columnCount = maxCols;
    }
    final bool hasHeaderRow = headers.isNotEmpty;
    final int totalRows = (hasHeaderRow ? 1 : 0) + rows.length;
    if (columnCount == 0 || totalRows == 0) {
      return _CanvasTableLayout(
        height: 0.0,
        blockId: idOf(node),
        gridHeight: 0.0,
        textRuns: const <_CanvasTextRun>[],
        totalWidth: 0.0,
        maxAvailableWidth: maxWidth,
        colWidths: const <double>[],
        rows: const <_CanvasTableRowLayout>[],
        cellCaches: const <List<_TableCellCache>>[],
      );
    }

    final MarkdownTableMetrics tm = activeTheme.tableMetrics;
    final double cellPadH = tm.cellPaddingHorizontal;
    final double cellPadV = tm.cellPaddingVertical;
    final double twoCellPadH = cellPadH * 2.0;
    final double twoCellPadV = cellPadV * 2.0;
    final double minColW = math.max(0.0, tm.minColumnWidth);
    final bool isRtl = env.textDirection == TextDirection.rtl;

    final List<double> columnMin = List<double>.filled(columnCount, minColW);
    final List<double> columnMax = List<double>.filled(columnCount, minColW);
    final List<bool> anchored = List<bool>.filled(columnCount, false);
    final List<({int col, int span, double minW, double maxW})> rawSpanning =
        <({int col, int span, double minW, double maxW})>[];
    final List<List<_TableCellCache>> nextCaches = <List<_TableCellCache>>[];
    final List<List<_TableCellCache>>? prevCaches =
        (previousNode != null && previousLayout != null)
        ? previousLayout.cellCaches
        : null;

    TableAlignment resolveAlign(TableCellNode cell, int col, int span) {
      if (cell.alignment != TableAlignment.none) {
        return cell.alignment;
      }
      if (span > 1) {
        return rawTableCellIsHtmlHeader(cell)
            ? TableAlignment.center
            : TableAlignment.none;
      }
      return col < alignments.length ? alignments[col] : TableAlignment.none;
    }

    TextAlign textAlignFor(TableAlignment align) {
      switch (align) {
        case TableAlignment.left:
          return TextAlign.left;
        case TableAlignment.center:
          return TextAlign.center;
        case TableAlignment.right:
          return TextAlign.right;
        case TableAlignment.none:
          return TextAlign.start;
      }
    }

    final bool isRootTheme =
        identical(activeTheme, theme) || activeTheme == theme;
    final bool isQuoteTheme =
        !isRootTheme &&
        (identical(activeTheme, _quoteTheme) || activeTheme == quoteTheme);
    final TextStyle resolvedHeaderStyle = isRootTheme
        ? tableHeaderStyle
        : (isQuoteTheme
              ? quoteTableHeaderStyle
              : env.resolveTextStyle(
                  activeTheme.bodyTextStyle().copyWith(
                    fontWeight: tableHeaderFontWeight,
                  ),
                ));
    final TextStyle resolvedBodyStyle = isRootTheme
        ? tableBodyStyle
        : (isQuoteTheme
              ? quoteTableBodyStyle
              : env.resolveTextStyle(
                  activeTheme.bodyTextStyle().copyWith(
                    fontWeight: bodyRunFontWeight,
                  ),
                ));
    final TextStyle resolvedHeaderCodeSpanStyle = isRootTheme
        ? tableHeaderCodeSpanStyle
        : (isQuoteTheme
              ? quoteTableHeaderCodeSpanStyle
              : inlineCodeRunStyle(
                  resolvedHeaderStyle,
                  activeTheme,
                  keepForeground: false,
                ));
    final TextStyle resolvedBodyCodeSpanStyle = isRootTheme
        ? tableBodyCodeSpanStyle
        : (isQuoteTheme
              ? quoteTableBodyCodeSpanStyle
              : inlineCodeRunStyle(
                  resolvedBodyStyle,
                  activeTheme,
                  keepForeground: false,
                ));

    // Pass 1: reuse width-independent cell caches or build & measure unbounded.
    for (int r = 0; r < totalRows; r++) {
      final bool isHeaderRow = hasHeaderRow && r == 0;
      final List<TableCellNode> sourceRow = isHeaderRow
          ? headers
          : rows[r - (hasHeaderRow ? 1 : 0)];
      final TextStyle style = isHeaderRow
          ? resolvedHeaderStyle
          : resolvedBodyStyle;
      final TextStyle codeSpanStyle = isHeaderRow
          ? resolvedHeaderCodeSpanStyle
          : resolvedBodyCodeSpanStyle;
      final List<_TableCellCache>? prevRow =
          (prevCaches != null && r < prevCaches.length) ? prevCaches[r] : null;
      final List<_TableCellCache> rowCache = <_TableCellCache>[];
      int cellSlot = 0;

      void measureCell(TableCellNode cell, int col, int span) {
        final TableAlignment align = resolveAlign(cell, col, span);
        final _TableCellCache? cached =
            (prevRow != null && cellSlot < prevRow.length)
            ? prevRow[cellSlot]
            : null;
        cellSlot++;

        final _TableCellCache entry;
        if (cached != null &&
            cached.col == col &&
            cached.colspan == span &&
            cached.isHeader == isHeaderRow &&
            cached.alignment == align &&
            (identical(cached.theme, activeTheme) ||
                cached.theme == activeTheme) &&
            (identical(cached.node, cell) ||
                _sameSimpleInlines(cached.node.children, cell.children))) {
          entry = cached;
        } else if (!inlinesDrawLine(
          cell.children,
          softBreakAsHardBreak: softBreakAsHardBreak,
        )) {
          entry = _TableCellCache(
            node: cell,
            col: col,
            colspan: span,
            isHeader: isHeaderRow,
            alignment: align,
            theme: activeTheme,
            span: const TextSpan(),
            plainText: '',
            painter: null,
            minW: twoCellPadH,
            maxW: twoCellPadH,
          );
        } else {
          assert(() {
            debugCanvasTableSpanBuilds++;
            return true;
          }());
          final ({InlineSpan span, String plainText, Int32List? codeTabOffsets})
          built = buildFastSimpleInlineSpan(
            cell.children,
            style,
            activeTheme,
            cachedCodeSpanStyle: codeSpanStyle,
            softBreakAsHardBreak: softBreakAsHardBreak,
          );
          final TextPainter? cachedPainter = cached?.painter;
          final TextPainter tp;
          if (cached != null &&
              cached.alignment == align &&
              cachedPainter != null) {
            tp = cachedPainter
              ..text = built.span
              ..layout();
          } else {
            tp = _newPainter(span: built.span, textAlign: textAlignFor(align))
              ..layout();
          }
          final double minW = tp.minIntrinsicWidth + twoCellPadH;
          final double maxW = tp.maxIntrinsicWidth + twoCellPadH;
          entry = _TableCellCache(
            node: cell,
            col: col,
            colspan: span,
            isHeader: isHeaderRow,
            alignment: align,
            theme: activeTheme,
            span: built.span,
            plainText: built.plainText,
            painter: tp,
            minW: minW,
            maxW: maxW,
            wrapWidth: double.infinity,
          );
        }

        rowCache.add(entry);
        if (span == 1) {
          anchored[col] = true;
          if (entry.minW > columnMin[col]) {
            columnMin[col] = entry.minW;
          }
          if (entry.maxW > columnMax[col]) {
            columnMax[col] = entry.maxW;
          }
        } else {
          rawSpanning.add((
            col: col,
            span: span,
            minW: entry.minW,
            maxW: entry.maxW,
          ));
        }
      }

      int nextCol = 0;
      forEachActiveTableCell(sourceRow, (
        TableCellNode cell,
        int col,
        int span,
      ) {
        measureCell(cell, col, span);
        nextCol = col + span;
      }, maxColumns: columnCount);
      while (nextCol < columnCount) {
        final TableAlignment fallbackAlign = nextCol < alignments.length
            ? alignments[nextCol]
            : TableAlignment.none;
        measureCell(TableCellNode(alignment: fallbackAlign), nextCol, 1);
        nextCol++;
      }
      nextCaches.add(rowCache);
    }

    // Pass 2: resolve automatic column widths.
    final List<SpanningCell> spanningCells = rawSpanning.isEmpty
        ? const <SpanningCell>[]
        : <SpanningCell>[
            for (final ({int col, int span, double minW, double maxW}) cell
                in rawSpanning)
              SpanningCell(
                firstColumn: cell.col,
                columnCount: cell.span,
                minContentWidth: cell.minW,
                maxContentWidth: cell.maxW,
                anchoredColumns: <bool>[
                  for (int k = cell.col; k < cell.col + cell.span; k++)
                    anchored[k],
                ],
              ),
          ];
    final List<double> colWidths = resolveAutoTableColumnWidths(
      columnMin: columnMin,
      columnMax: columnMax,
      spanning: spanningCells,
      available: maxWidth,
    );

    double totalWidth = 0.0;
    for (int c = 0; c < columnCount; c++) {
      totalWidth += colWidths[c];
    }
    final List<double> colStarts = List<double>.filled(columnCount, 0.0);
    final List<double> colEnds = List<double>.filled(columnCount, 0.0);
    double ltrX = 0.0;
    double rtlX = totalWidth;
    for (int c = 0; c < columnCount; c++) {
      colStarts[c] = ltrX;
      ltrX += colWidths[c];
      colEnds[c] = rtlX;
      rtlX -= colWidths[c];
    }
    final double tableStartX = isRtl ? maxWidth - totalWidth : 0.0;
    final double maxScroll = horizontalOverflowExtent(totalWidth, maxWidth);
    final bool tableOverflows = maxScroll > 0.0;
    final String? overflowBlockId = tableOverflows ? idOf(node) : null;

    // Pass 3: update cell painter wrap widths only when targetWrapW changes,
    // position cells, record skipped interior borders, and resolve one fill
    // per row.
    final List<_CanvasTableRowLayout> rowLayouts = <_CanvasTableRowLayout>[];
    final List<_CanvasTextRun> allRuns = <_CanvasTextRun>[];
    final int dividerCols = columnCount > 1 ? columnCount - 1 : 0;
    double y = 0.0;

    for (int r = 0; r < totalRows; r++) {
      final List<_TableCellCache> rowCache = nextCaches[r];
      final List<double> cellSpanWidths = List<double>.filled(
        rowCache.length,
        0.0,
      );
      final List<bool> skipVerticalBorder = (hasColspan && dividerCols > 0)
          ? List<bool>.filled(dividerCols, false)
          : const <bool>[];
      double maxCellH = 0.0;

      for (int i = 0; i < rowCache.length; i++) {
        final _TableCellCache entry = rowCache[i];
        final int col = entry.col;
        final int span = entry.colspan;
        double spanW = 0.0;
        for (int k = col; k < col + span; k++) {
          spanW += colWidths[k];
        }
        cellSpanWidths[i] = spanW;
        if (hasColspan && span > 1) {
          for (int k = col; k < col + span - 1; k++) {
            skipVerticalBorder[k] = true;
          }
        }
        final double innerW = math.max(0.0, spanW - twoCellPadH);
        final double unwrappedTextW = entry.maxW - twoCellPadH;
        final double targetWrapW = innerW >= unwrappedTextW
            ? double.infinity
            : innerW;
        final TextPainter? tp = entry.painter;
        if (tp == null) {
          continue;
        }
        if (targetWrapW != entry.wrapWidth) {
          tp.layout(maxWidth: targetWrapW);
          entry.wrapWidth = targetWrapW;
          assert(() {
            debugCanvasTablePainterRelayouts++;
            return true;
          }());
        }
        if (tp.height > maxCellH) {
          maxCellH = tp.height;
        }
      }

      final double rowHeight = maxCellH + twoCellPadV;
      final List<_CanvasTableCellLayout> rowCells = <_CanvasTableCellLayout>[];
      for (int i = 0; i < rowCache.length; i++) {
        final _TableCellCache entry = rowCache[i];
        final double spanW = cellSpanWidths[i];
        final double colLeft =
            tableStartX +
            (isRtl ? colEnds[entry.col] - spanW : colStarts[entry.col]);
        final TextPainter? tp = entry.painter;
        if (tp == null) {
          rowCells.add(
            _CanvasTableCellLayout(
              painter: null,
              dx: colLeft + cellPadH,
              dy: y + cellPadV,
            ),
          );
          continue;
        }
        final double innerW = math.max(0.0, spanW - twoCellPadH);
        final double alignOffsetX = switch (entry.alignment) {
          TableAlignment.center => math.max(0.0, (innerW - tp.width) * 0.5),
          TableAlignment.right => math.max(0.0, innerW - tp.width),
          TableAlignment.left => 0.0,
          TableAlignment.none => isRtl ? math.max(0.0, innerW - tp.width) : 0.0,
        };
        final double dx = colLeft + cellPadH + alignOffsetX;
        final double dy = y + cellPadV;
        rowCells.add(_CanvasTableCellLayout(painter: tp, dx: dx, dy: dy));
        allRuns.add(
          _CanvasTextRun(
            painter: tp,
            dx: dx,
            dy: dy,
            plainText: entry.plainText,
            overflowBlockId: overflowBlockId,
          ),
        );
      }

      final Color? rowFill = _resolveCanvasTableRowFill(
        activeTheme,
        hasHeaderRow: hasHeaderRow,
        rowIndex: r,
      );
      rowLayouts.add(
        _CanvasTableRowLayout(
          top: y,
          height: rowHeight,
          fill: rowFill,
          cells: rowCells,
          skipVerticalBorder: skipVerticalBorder,
        ),
      );
      y += rowHeight;
    }

    final MarkdownChromeMetrics cm = activeTheme.chromeMetrics;
    final double bandExtent =
        cm.scrollbarTopSpacing +
        cm.scrollbarThickness +
        cm.scrollbarCrossAxisMargin;
    final double extraBottom = (tableOverflows && horizontalScrollbar)
        ? bandExtent
        : 0.0;

    return _CanvasTableLayout(
      height: y + extraBottom,
      blockId: idOf(node),
      gridHeight: y,
      textRuns: allRuns,
      totalWidth: totalWidth,
      maxAvailableWidth: maxWidth,
      colWidths: colWidths,
      rows: rowLayouts,
      cellCaches: nextCaches,
      tableStartX: tableStartX,
      hasColspan: hasColspan,
    );
  }
}

final class _StreamingCanvasSelectable extends ChangeNotifier
    with Selectable, SelectionRegistrant
    implements MarkdownLayoutAwareSelectable {
  _StreamingCanvasSelectable(this._box);

  final RenderMarkdownStreamingCanvas _box;
  int? _start;
  int? _end;
  LayerLink? _startHandleLink;
  LayerLink? _endHandleLink;
  final LayerHandle<LeaderLayer> _startHandleLayer = LayerHandle<LeaderLayer>();
  final LayerHandle<LeaderLayer> _endHandleLayer = LayerHandle<LeaderLayer>();
  SelectionGeometry _geometry = const SelectionGeometry(
    status: SelectionStatus.none,
    hasContent: false,
  );
  bool _geometryNotifyScheduled = false;
  bool _disposed = false;

  bool get hasSelection => _start != null && _end != null;
  bool get hasHandleLayers =>
      (_startHandleLink != null && _geometry.startSelectionPoint != null) ||
      (_endHandleLink != null && _geometry.endSelectionPoint != null);

  @override
  bool get isLayoutReady =>
      _box.attached &&
      _box.hasSize &&
      !_box._needsLayoutFlag &&
      !_box.debugNeedsLayout;

  @override
  SelectionGeometry get value => _geometry;

  @override
  int get contentLength => _box._totalSelectableLength;

  @override
  Size get size => _box.hasSize ? _box.size : Size.zero;

  @override
  List<Rect> get boundingBoxes =>
      _box.hasSize ? <Rect>[_box.paintBounds] : const <Rect>[Rect.zero];

  @override
  Matrix4 getTransformTo(RenderObject? ancestor) =>
      _box.attached ? _box.getTransformTo(ancestor) : Matrix4.identity();

  void clearHandleLayers() {
    _startHandleLink = null;
    _endHandleLink = null;
    _startHandleLayer.layer = null;
    _endHandleLayer.layer = null;
  }

  @override
  void dispose() {
    _disposed = true;
    clearHandleLayers();
    super.dispose();
  }

  void _notifyGeometryChanged() {
    if (_disposed) {
      return;
    }
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      if (_geometryNotifyScheduled) {
        return;
      }
      _geometryNotifyScheduled = true;
      SchedulerBinding.instance.addPostFrameCallback((Duration _) {
        _geometryNotifyScheduled = false;
        if (!_disposed && _box.attached) {
          notifyListeners();
        }
      });
      return;
    }
    notifyListeners();
  }

  void didUpdateContent() {
    final int len = _box._totalSelectableLength;
    if (!hasSelection) {
      final SelectionGeometry next = SelectionGeometry(
        status: SelectionStatus.none,
        hasContent: len > 0,
      );
      if (_geometry != next) {
        _geometry = next;
        _notifyGeometryChanged();
      }
      return;
    }
    _start = _start!.clamp(0, len);
    _end = _end!.clamp(0, len);
  }

  void didChangeLayout() {
    if (hasSelection) {
      _updateGeometry();
    }
  }

  void _updateGeometry() {
    final bool hadHandles = hasHandleLayers;
    final SelectionGeometry next = _computeGeometry();
    if (_geometry != next) {
      _geometry = next;
      if (hadHandles != hasHandleLayers) {
        _box.markNeedsCompositingBitsUpdate();
      }
      _notifyGeometryChanged();
    }
  }

  int _offsetForLocal(Offset local) {
    _box._ensureSlices();
    final List<_SelectableSlice> slices = _box._slices;
    if (slices.isEmpty) {
      return 0;
    }
    if (local.dy <= slices.first.top) {
      final _SelectableSlice first = slices.first;
      return first.startOffset +
          first.painter
              .getPositionForOffset(local - first.offset)
              .offset
              .clamp(0, first.plainText.length);
    }
    if (local.dy >= slices.last.bottom) {
      final _SelectableSlice last = slices.last;
      return last.startOffset +
          last.painter
              .getPositionForOffset(local - last.offset)
              .offset
              .clamp(0, last.plainText.length);
    }
    _SelectableSlice best = slices.first;
    double bestDist = double.infinity;
    for (int i = 0; i < slices.length; i++) {
      final _SelectableSlice s = slices[i];
      final double dyDist = local.dy < s.top
          ? s.top - local.dy
          : (local.dy > s.bottom ? local.dy - s.bottom : 0.0);
      final double right = s.offset.dx + s.painter.width;
      final double dxDist = local.dx < s.offset.dx
          ? s.offset.dx - local.dx
          : (local.dx > right ? local.dx - right : 0.0);
      final double dist = dyDist * 1024.0 + dxDist;
      if (dist < bestDist) {
        bestDist = dist;
        best = s;
        if (dist == 0.0) {
          break;
        }
      }
    }
    return best.startOffset +
        best.painter
            .getPositionForOffset(local - best.offset)
            .offset
            .clamp(0, best.plainText.length);
  }

  int _sliceIndexForOffset(int offset) {
    final List<_SelectableSlice> slices = _box._slices;
    int lo = 0;
    int hi = slices.length - 1;
    while (lo <= hi) {
      final int mid = (lo + hi) >> 1;
      final _SelectableSlice s = slices[mid];
      if (offset < s.startOffset) {
        hi = mid - 1;
      } else if (offset > s.endOffset) {
        lo = mid + 1;
      } else {
        return mid;
      }
    }
    return lo.clamp(0, slices.length - 1);
  }

  _SelectableSlice? _sliceForOffset(int offset) {
    _box._ensureSlices();
    if (_box._slices.isEmpty) {
      return null;
    }
    return _box._slices[_sliceIndexForOffset(offset)];
  }

  static double _horizontalDist(_SelectableSlice slice, double localDx) {
    final double left = slice.offset.dx;
    final double right = left + slice.painter.width;
    if (localDx < left) {
      return left - localDx;
    }
    if (localDx > right) {
      return localDx - right;
    }
    return 0.0;
  }

  static _SelectableSlice _closestSliceOnRow(
    List<_SelectableSlice> slices,
    int seedIdx,
    double localDx,
  ) {
    final double targetTop = slices[seedIdx].top;
    _SelectableSlice best = slices[seedIdx];
    double bestDist = _horizontalDist(best, localDx);
    for (int k = seedIdx - 1; k >= 0 && slices[k].top == targetTop; k--) {
      final double d = _horizontalDist(slices[k], localDx);
      if (d < bestDist) {
        bestDist = d;
        best = slices[k];
      }
    }
    for (
      int k = seedIdx + 1;
      k < slices.length && slices[k].top == targetTop;
      k++
    ) {
      final double d = _horizontalDist(slices[k], localDx);
      if (d < bestDist) {
        bestDist = d;
        best = slices[k];
      }
    }
    return best;
  }

  static int _offsetInSliceAt(
    _SelectableSlice slice,
    double localDx,
    double localY,
  ) {
    return slice.startOffset +
        slice.painter
            .getPositionForOffset(Offset(localDx - slice.offset.dx, localY))
            .offset
            .clamp(0, slice.plainText.length);
  }

  Offset _caretForOffset(int offset, {required double lineHeightFallback}) {
    final _SelectableSlice? slice = _sliceForOffset(offset);
    if (slice == null) {
      return Offset(0.0, lineHeightFallback);
    }
    final int localOff = (offset - slice.startOffset).clamp(
      0,
      slice.plainText.length,
    );
    final Offset caret = slice.painter.getOffsetForCaret(
      TextPosition(offset: localOff),
      Rect.zero,
    );
    return slice.offset +
        caret +
        Offset(0.0, slice.painter.preferredLineHeight);
  }

  double _lineHeightAtOffset(int offset) {
    final _SelectableSlice? slice = _sliceForOffset(offset);
    if (slice == null) {
      return 16.0;
    }
    return slice.painter.preferredLineHeight;
  }

  SelectionGeometry _computeGeometry() {
    final int len = _box._totalSelectableLength;
    final bool hasContent = len > 0;
    if (!hasSelection) {
      return SelectionGeometry(
        status: SelectionStatus.none,
        hasContent: hasContent,
      );
    }
    final int start = _start!.clamp(0, len);
    final int end = _end!.clamp(0, len);
    final bool collapsed = start == end;
    final bool isReversed = start > end;
    final bool flipHandles =
        isReversed != (_box._textDirection == TextDirection.rtl);
    final (
      TextSelectionHandleType startType,
      TextSelectionHandleType endType,
    ) = switch ((collapsed, flipHandles)) {
      (true, _) => (
        TextSelectionHandleType.collapsed,
        TextSelectionHandleType.collapsed,
      ),
      (false, true) => (
        TextSelectionHandleType.right,
        TextSelectionHandleType.left,
      ),
      (false, false) => (
        TextSelectionHandleType.left,
        TextSelectionHandleType.right,
      ),
    };
    if (!hasContent || !_box.hasSize || !_box.attached) {
      return SelectionGeometry(
        startSelectionPoint: SelectionPoint(
          localPosition: Offset.zero,
          lineHeight: 0.0,
          handleType: startType,
        ),
        endSelectionPoint: SelectionPoint(
          localPosition: Offset.zero,
          lineHeight: 0.0,
          handleType: endType,
        ),
        status: collapsed
            ? SelectionStatus.collapsed
            : SelectionStatus.uncollapsed,
        hasContent: hasContent,
      );
    }

    final double startLh = _lineHeightAtOffset(start);
    final double endLh = _lineHeightAtOffset(end);
    final Offset startCaret = _caretForOffset(
      start,
      lineHeightFallback: startLh,
    );
    final Offset endCaret = _caretForOffset(end, lineHeightFallback: endLh);

    final List<Rect> rects = <Rect>[];
    if (!collapsed) {
      _box._ensureSlices();
      final int selA = math.min(start, end);
      final int selB = math.max(start, end);
      // Avoid enumerating all line boxes for Select All over large streams.
      final bool isSelectAll =
          selA == 0 && selB == len && _box._slices.length > 24;
      if (isSelectAll) {
        rects.add(_box.paintBounds);
      } else {
        for (int i = 0; i < _box._slices.length; i++) {
          final _SelectableSlice s = _box._slices[i];
          if (s.endOffset <= selA || s.startOffset >= selB) {
            continue;
          }
          final int la = math.max(0, selA - s.startOffset);
          final int lb = math.min(s.plainText.length, selB - s.startOffset);
          if (la < lb) {
            final List<ui.TextBox> boxes = s.painter.getBoxesForSelection(
              TextSelection(baseOffset: la, extentOffset: lb),
            );
            for (int b = 0; b < boxes.length; b++) {
              rects.add(boxes[b].toRect().shift(s.offset));
            }
          }
        }
      }
    }

    return SelectionGeometry(
      startSelectionPoint: SelectionPoint(
        localPosition: startCaret,
        lineHeight: startLh,
        handleType: startType,
      ),
      endSelectionPoint: SelectionPoint(
        localPosition: endCaret,
        lineHeight: endLh,
        handleType: endType,
      ),
      selectionRects: rects,
      status: collapsed
          ? SelectionStatus.collapsed
          : SelectionStatus.uncollapsed,
      hasContent: hasContent,
    );
  }

  @override
  void pushHandleLayers(LayerLink? startHandle, LayerLink? endHandle) {
    if (identical(_startHandleLink, startHandle) &&
        identical(_endHandleLink, endHandle)) {
      return;
    }
    final bool hadHandles = hasHandleLayers;
    _startHandleLink = startHandle;
    _endHandleLink = endHandle;
    if (hadHandles != hasHandleLayers) {
      _box.markNeedsCompositingBitsUpdate();
    }
    _box.markNeedsPaint();
  }

  static void _paintNothing(PaintingContext context, Offset offset) {}

  bool _isEndpointInHorizontalBand(int? textOffset, SelectionPoint pt) {
    if (textOffset == null) {
      return true;
    }
    final _SelectableSlice? slice = _sliceForOffset(textOffset);
    final String? overflowId = slice?.overflowBlockId;
    final String? outerOverflowId = slice?.outerOverflowBlockId;
    if (overflowId == null && outerOverflowId == null) {
      return true;
    }
    _box._ensureHorizontalScrollRegions();
    if (outerOverflowId != null) {
      final _HorizontalScrollRegion? outer =
          _box._hScrollRegionsById[outerOverflowId];
      if (outer != null) {
        final double minX = outer.viewportLeft - precisionErrorTolerance;
        final double maxX =
            outer.viewportLeft + outer.viewportWidth + precisionErrorTolerance;
        if (pt.localPosition.dx < minX || pt.localPosition.dx > maxX) {
          return false;
        }
      }
    }
    if (overflowId != null) {
      final _HorizontalScrollRegion? region =
          _box._hScrollRegionsById[overflowId];
      if (region != null) {
        final double minX = region.viewportLeft - precisionErrorTolerance;
        final double maxX =
            region.viewportLeft +
            region.viewportWidth +
            precisionErrorTolerance;
        if (pt.localPosition.dx < minX || pt.localPosition.dx > maxX) {
          return false;
        }
      }
    }
    return true;
  }

  void pushLeaderLayers(PaintingContext context, Offset offset) {
    final LayerLink? startLink = _startHandleLink;
    final SelectionPoint? startPt = _geometry.startSelectionPoint;
    if (startLink != null &&
        startPt != null &&
        _isEndpointInHorizontalBand(_start, startPt)) {
      final LeaderLayer layer = _startHandleLayer.layer ??= LeaderLayer(
        link: startLink,
        offset: offset + startPt.localPosition,
      );
      layer
        ..link = startLink
        ..offset = offset + startPt.localPosition;
      context.pushLayer(layer, _paintNothing, Offset.zero);
    } else {
      _startHandleLayer.layer = null;
    }

    final LayerLink? endLink = _endHandleLink;
    final SelectionPoint? endPt = _geometry.endSelectionPoint;
    if (endLink != null &&
        endPt != null &&
        _isEndpointInHorizontalBand(_end, endPt)) {
      final LeaderLayer layer = _endHandleLayer.layer ??= LeaderLayer(
        link: endLink,
        offset: offset + endPt.localPosition,
      );
      layer
        ..link = endLink
        ..offset = offset + endPt.localPosition;
      context.pushLayer(layer, _paintNothing, Offset.zero);
    } else {
      _endHandleLayer.layer = null;
    }
  }

  @override
  SelectedContent? getSelectedContent() {
    if (!hasSelection) {
      return null;
    }
    final String text = _box._getPlainText();
    final int a = math.min(_start!, _end!).clamp(0, text.length);
    final int b = math.max(_start!, _end!).clamp(0, text.length);
    return SelectedContent(plainText: text.substring(a, b));
  }

  @override
  SelectedContentRange? getSelection() {
    if (!hasSelection) {
      return null;
    }
    return SelectedContentRange(startOffset: _start!, endOffset: _end!);
  }

  @override
  SelectionResult dispatchSelectionEvent(SelectionEvent event) {
    final int? prevStart = _start;
    final int? prevEnd = _end;
    final int len = _box._totalSelectableLength;
    late final SelectionResult result;

    if (event is SelectAllSelectionEvent) {
      _start = 0;
      _end = len;
      result = SelectionResult.none;
    } else if (event is ClearSelectionEvent) {
      _start = null;
      _end = null;
      result = SelectionResult.none;
    } else if (!_box.hasSize || !_box.attached) {
      switch (event.type) {
        case SelectionEventType.selectAll:
        case SelectionEventType.clear:
        case SelectionEventType.selectWord:
        case SelectionEventType.startEdgeUpdate:
        case SelectionEventType.endEdgeUpdate:
          result = SelectionResult.none;
        case SelectionEventType.selectParagraph:
          final SelectParagraphSelectionEvent paraEvent =
              event as SelectParagraphSelectionEvent;
          result = paraEvent.absorb
              ? SelectionResult.next
              : SelectionResult.none;
        case SelectionEventType.granularlyExtendSelection:
          result = SelectionResult.end;
        case SelectionEventType.directionallyExtendSelection:
          final DirectionallyExtendSelectionEvent ext =
              event as DirectionallyExtendSelectionEvent;
          result = switch (ext.direction) {
            SelectionExtendDirection.previousLine => SelectionResult.previous,
            SelectionExtendDirection.nextLine => SelectionResult.next,
            SelectionExtendDirection.forward ||
            SelectionExtendDirection.backward => SelectionResult.end,
          };
      }
    } else {
      switch (event.type) {
        case SelectionEventType.selectAll:
          _start = 0;
          _end = len;
          result = SelectionResult.none;
        case SelectionEventType.clear:
          _start = null;
          _end = null;
          result = SelectionResult.none;
        case SelectionEventType.selectWord:
          final SelectWordSelectionEvent wordEvent =
              event as SelectWordSelectionEvent;
          final Offset local = _box.globalToLocal(wordEvent.globalPosition);
          final int globalOff = _offsetForLocal(local);
          final _SelectableSlice? slice = _sliceForOffset(globalOff);
          if (slice != null &&
              _start != null &&
              _end != null &&
              _start != _end) {
            final int selStart = math.min(_start!, _end!);
            final int selEnd = math.max(_start!, _end!);
            final TextPosition slicePos = slice.painter.getPositionForOffset(
              local - slice.offset,
            );
            final int posGlobal =
                slice.startOffset +
                slicePos.offset.clamp(0, slice.plainText.length);
            final bool withinSelection =
                (posGlobal > selStart && posGlobal < selEnd) ||
                (posGlobal == selStart &&
                    slicePos.affinity == TextAffinity.downstream) ||
                (posGlobal == selEnd &&
                    slicePos.affinity == TextAffinity.upstream);
            if (withinSelection) {
              result = SelectionResult.end;
              break;
            }
          }
          if (slice == null) {
            _start = 0;
            _end = 0;
          } else {
            final int localOff = (globalOff - slice.startOffset).clamp(
              0,
              slice.plainText.length,
            );
            final TextRange word = slice.painter.getWordBoundary(
              TextPosition(offset: localOff),
            );
            _start = slice.startOffset + word.start;
            _end = slice.startOffset + word.end;
          }
          result = SelectionResult.end;
        case SelectionEventType.selectParagraph:
          final SelectParagraphSelectionEvent paraEvent =
              event as SelectParagraphSelectionEvent;
          final Offset local = _box.globalToLocal(paraEvent.globalPosition);
          final int globalOff = _offsetForLocal(local);
          final _SelectableSlice? slice = _sliceForOffset(globalOff);
          if (slice == null) {
            _start = 0;
            _end = len;
          } else {
            _start = slice.startOffset;
            _end = slice.endOffset;
          }
          result = paraEvent.absorb
              ? SelectionResult.next
              : SelectionResult.end;
        case SelectionEventType.startEdgeUpdate:
        case SelectionEventType.endEdgeUpdate:
          final SelectionEdgeUpdateEvent edgeEvent =
              event as SelectionEdgeUpdateEvent;
          final bool isEnd = edgeEvent.type == SelectionEventType.endEdgeUpdate;
          final Offset local = _box.globalToLocal(edgeEvent.globalPosition);
          final _HorizontalScrollRegion? hitRegion =
              (local.dy >= _box.paintBounds.top &&
                  local.dy <= _box.paintBounds.bottom)
              ? _box._regionForY(local.dy)
              : null;
          final SelectionResult edgeResult = hitRegion != null
              ? SelectionResult.end
              : SelectionUtils.getResultBasedOnRect(_box.paintBounds, local);
          final int targetOffset;
          switch (edgeResult) {
            case SelectionResult.previous:
              targetOffset = 0;
            case SelectionResult.next:
              targetOffset = len;
            case SelectionResult.end:
            case SelectionResult.pending:
            case SelectionResult.none:
              final Offset adjusted = hitRegion != null
                  ? Offset(
                      local.dx,
                      local.dy.clamp(
                        _box.paintBounds.top,
                        _box.paintBounds.bottom,
                      ),
                    )
                  : SelectionUtils.adjustDragOffset(
                      _box.paintBounds,
                      local,
                      direction: _box._textDirection,
                    );
              final int globalOff = _offsetForLocal(adjusted);
              switch (edgeEvent.granularity) {
                case TextGranularity.word:
                  final _SelectableSlice? slice = _sliceForOffset(globalOff);
                  if (slice == null) {
                    targetOffset = globalOff;
                  } else {
                    final int localOff = (globalOff - slice.startOffset).clamp(
                      0,
                      slice.plainText.length,
                    );
                    final TextRange word = slice.painter.getWordBoundary(
                      TextPosition(offset: localOff),
                    );
                    final int wStart = slice.startOffset + word.start;
                    final int wEnd = slice.startOffset + word.end;
                    final int? other = isEnd ? _start : _end;
                    if (other != null && globalOff < other) {
                      targetOffset = wStart;
                    } else if (other != null && globalOff > other) {
                      targetOffset = wEnd;
                    } else {
                      targetOffset = (globalOff - wStart) <= (wEnd - globalOff)
                          ? wStart
                          : wEnd;
                    }
                  }
                case TextGranularity.paragraph:
                  final _SelectableSlice? slice = _sliceForOffset(globalOff);
                  if (slice == null) {
                    targetOffset = globalOff;
                  } else {
                    final int? other = isEnd ? _start : _end;
                    targetOffset = (other != null && globalOff < other)
                        ? slice.startOffset
                        : slice.endOffset;
                  }
                case TextGranularity.character:
                case TextGranularity.line:
                case TextGranularity.document:
                  targetOffset = globalOff.clamp(0, len);
              }
          }
          if (isEnd) {
            _end = targetOffset;
            _start ??= targetOffset;
          } else {
            _start = targetOffset;
            _end ??= targetOffset;
          }
          result = edgeResult;
        case SelectionEventType.granularlyExtendSelection:
          final GranularlyExtendSelectionEvent ext =
              event as GranularlyExtendSelectionEvent;
          final int current =
              (ext.isEnd ? _end : _start) ?? (ext.forward ? 0 : len);
          final int next = (ext.forward ? current + 1 : current - 1).clamp(
            0,
            len,
          );
          if (ext.isEnd) {
            _end = next;
            _start ??= next;
          } else {
            _start = next;
            _end ??= next;
          }
          result = (ext.forward && next == len)
              ? SelectionResult.next
              : (!ext.forward && next == 0)
              ? SelectionResult.previous
              : SelectionResult.end;
        case SelectionEventType.directionallyExtendSelection:
          final DirectionallyExtendSelectionEvent ext =
              event as DirectionallyExtendSelectionEvent;
          _box._ensureSlices();
          final List<_SelectableSlice> slices = _box._slices;
          if (len == 0 || slices.isEmpty) {
            if (ext.isEnd) {
              _end = 0;
              _start ??= 0;
            } else {
              _start = 0;
              _end ??= 0;
            }
            result = switch (ext.direction) {
              SelectionExtendDirection.previousLine => SelectionResult.previous,
              SelectionExtendDirection.nextLine => SelectionResult.next,
              SelectionExtendDirection.forward ||
              SelectionExtendDirection.backward => SelectionResult.end,
            };
          } else {
            final double rawLocalDx = ext.dx.isFinite
                ? _box.globalToLocal(Offset(ext.dx, 0.0)).dx
                : 0.0;
            final double localDx = rawLocalDx.isFinite ? rawLocalDx : 0.0;
            final int next;
            switch (ext.direction) {
              case SelectionExtendDirection.forward:
              case SelectionExtendDirection.backward:
                final bool isForward =
                    ext.direction == SelectionExtendDirection.forward;
                final int current =
                    (ext.isEnd ? _end : _start) ?? (isForward ? 0 : len);
                final _SelectableSlice slice =
                    slices[_sliceIndexForOffset(current)];
                final int localOff = (current - slice.startOffset).clamp(
                  0,
                  slice.plainText.length,
                );
                final Offset caret = slice.painter.getOffsetForCaret(
                  TextPosition(offset: localOff),
                  Rect.zero,
                );
                next = _offsetInSliceAt(
                  slice,
                  localDx,
                  caret.dy + slice.painter.preferredLineHeight * 0.5,
                );
                result = SelectionResult.end;
              case SelectionExtendDirection.previousLine:
              case SelectionExtendDirection.nextLine:
                final bool below =
                    ext.direction == SelectionExtendDirection.nextLine;
                final int current =
                    (ext.isEnd ? _end : _start) ?? (below ? 0 : len);
                final int sliceIdx = _sliceIndexForOffset(current);
                final _SelectableSlice slice = slices[sliceIdx];
                final int localOff = (current - slice.startOffset).clamp(
                  0,
                  slice.plainText.length,
                );
                final Offset caret = slice.painter.getOffsetForCaret(
                  TextPosition(offset: localOff),
                  Rect.zero,
                );
                final List<ui.LineMetrics> lines = slice.painter
                    .computeLineMetrics();
                int currentLine = lines.isEmpty ? 0 : lines.length - 1;
                for (int l = 0; l < lines.length; l++) {
                  if (lines[l].baseline > caret.dy) {
                    currentLine = l;
                    break;
                  }
                }
                if (!below) {
                  if (currentLine > 0) {
                    next = _offsetInSliceAt(
                      slice,
                      localDx,
                      lines[currentLine - 1].baseline,
                    );
                    result = SelectionResult.end;
                  } else {
                    int prevRowIdx = -1;
                    for (int k = sliceIdx - 1; k >= 0; k--) {
                      if (slices[k].top < slice.top) {
                        prevRowIdx = k;
                        break;
                      }
                    }
                    if (prevRowIdx != -1) {
                      final _SelectableSlice target = _closestSliceOnRow(
                        slices,
                        prevRowIdx,
                        localDx,
                      );
                      final List<ui.LineMetrics> prevLines = target.painter
                          .computeLineMetrics();
                      final double targetY = prevLines.isEmpty
                          ? math.max(
                              0.0,
                              target.painter.height -
                                  target.painter.preferredLineHeight * 0.5,
                            )
                          : prevLines.last.baseline;
                      next = _offsetInSliceAt(target, localDx, targetY);
                      result = SelectionResult.end;
                    } else {
                      next = 0;
                      result = SelectionResult.previous;
                    }
                  }
                } else {
                  if (currentLine + 1 < lines.length) {
                    next = _offsetInSliceAt(
                      slice,
                      localDx,
                      lines[currentLine + 1].baseline,
                    );
                    result = SelectionResult.end;
                  } else {
                    int nextRowIdx = -1;
                    for (int k = sliceIdx + 1; k < slices.length; k++) {
                      if (slices[k].top > slice.top) {
                        nextRowIdx = k;
                        break;
                      }
                    }
                    if (nextRowIdx != -1) {
                      final _SelectableSlice target = _closestSliceOnRow(
                        slices,
                        nextRowIdx,
                        localDx,
                      );
                      final List<ui.LineMetrics> nextLines = target.painter
                          .computeLineMetrics();
                      final double targetY = nextLines.isEmpty
                          ? math.min(
                              target.painter.height,
                              target.painter.preferredLineHeight * 0.5,
                            )
                          : nextLines.first.baseline;
                      next = _offsetInSliceAt(target, localDx, targetY);
                      result = SelectionResult.end;
                    } else {
                      next = len;
                      result = SelectionResult.next;
                    }
                  }
                }
            }
            if (ext.isEnd) {
              _end = next;
              _start ??= next;
            } else {
              _start = next;
              _end ??= next;
            }
          }
      }
    }

    final bool selectionChanged = prevStart != _start || prevEnd != _end;
    if (selectionChanged ||
        (event is SelectionEdgeUpdateEvent && hasSelection)) {
      bool scrolled = false;
      if (event is SelectionEdgeUpdateEvent ||
          event is GranularlyExtendSelectionEvent ||
          event is DirectionallyExtendSelectionEvent) {
        final bool isEnd = switch (event) {
          final SelectionEdgeUpdateEvent e =>
            e.type == SelectionEventType.endEdgeUpdate,
          final GranularlyExtendSelectionEvent e => e.isEnd,
          final DirectionallyExtendSelectionEvent e => e.isEnd,
          _ => true,
        };
        final int? movedOffset = isEnd ? _end : _start;
        if (movedOffset != null) {
          final _SelectableSlice? slice = _sliceForOffset(movedOffset);
          final String? overflowId = slice?.overflowBlockId;
          final String? outerOverflowId = slice?.outerOverflowBlockId;
          bool scrolledInner = false;
          if (overflowId != null) {
            _box._ensureHorizontalScrollRegions();
            final _HorizontalScrollRegion? region =
                _box._hScrollRegionsById[overflowId];
            if (region != null) {
              final Offset caret = _caretForOffset(
                movedOffset,
                lineHeightFallback: slice!.painter.preferredLineHeight,
              );
              if (_box._revealCaretInRegion(region, caret.dx)) {
                scrolled = true;
                scrolledInner = true;
              }
            }
          }
          bool scrolledOuter = false;
          if (outerOverflowId != null) {
            _box._ensureHorizontalScrollRegions();
            final _HorizontalScrollRegion? outer =
                _box._hScrollRegionsById[outerOverflowId];
            if (outer != null) {
              final Offset caret = _caretForOffset(
                movedOffset,
                lineHeightFallback: slice!.painter.preferredLineHeight,
              );
              if (_box._revealCaretInRegion(outer, caret.dx)) {
                scrolled = true;
                scrolledOuter = true;
              }
            }
          }
          if (overflowId != null && !scrolledInner && scrolledOuter) {
            _box._ensureHorizontalScrollRegions();
            final _HorizontalScrollRegion? region =
                _box._hScrollRegionsById[overflowId];
            if (region != null) {
              final Offset caret = _caretForOffset(
                movedOffset,
                lineHeightFallback: slice!.painter.preferredLineHeight,
              );
              if (_box._revealCaretInRegion(region, caret.dx)) {
                scrolled = true;
              }
            }
          }
        }
      }
      if (selectionChanged || scrolled) {
        _box.markNeedsPaint();
        _updateGeometry();
      }
    }
    return result;
  }
}
