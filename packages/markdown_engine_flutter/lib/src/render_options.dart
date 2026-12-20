import 'dart:async' show scheduleMicrotask;

import 'package:flutter/foundation.dart'
    show precisionErrorTolerance, visibleForTesting;
import 'package:flutter/rendering.dart' show ScrollDirection;
import 'package:flutter/scheduler.dart' show SchedulerBinding, SchedulerPhase;
import 'package:flutter/widgets.dart';
import 'package:markdown_engine/markdown_engine.dart' show MarkdownTextStyle;

/// Scope of `Semantics(header: true)` annotations emitted for Markdown headings.
enum MarkdownHeadingSemantics {
  /// Emits no `Semantics(header: true)` wrapper on any heading.
  none,

  /// Emits `Semantics(header: true)` only on top-level document headings.
  topLevel,

  /// Emits `Semantics(header: true)` on every heading regardless of nesting
  /// depth.
  all,
}

/// Render-only configuration for Flutter Markdown views and slivers.
///
/// Toggling fields on [MarkdownRenderOptions] updates viewport, accessibility,
/// or presentation behavior without re-parsing the `MarkdownDocument`.
@immutable
final class MarkdownRenderOptions {
  /// Creates a [MarkdownRenderOptions] configuration.
  const MarkdownRenderOptions({
    this.headingSemantics = MarkdownHeadingSemantics.all,
    this.copyTextStyle = MarkdownTextStyle.source,
    this.virtualizeContainerItems = true,
    this.followStreamEnd = false,
    this.alignNestedBlocks = false,
    this.horizontalScrollbar = true,
    this.diagramViewer = true,
  });

  /// Controls which headings emit `Semantics(header: true)` nodes.
  ///
  /// Applies wherever headings are built as widgets: `MarkdownView`,
  /// `SliverMarkdownDocument`, settled hybrid-streaming prefixes, streaming
  /// views backed by a `MarkdownController`, and hybrid streaming views after
  /// `finish()`. Streaming views rendered on the single-canvas path expose
  /// their text as one semantics label without per-heading child nodes.
  ///
  /// Defaults to [MarkdownHeadingSemantics.all].
  final MarkdownHeadingSemantics headingSemantics;

  /// Plain-text projection used when copying selected text or Select All.
  ///
  /// [MarkdownTextStyle.source] copies as before: Select All is
  /// `MarkdownDocument.toPlainText()` and a drag copy is the selected leaves'
  /// text as Flutter joins it, so the two differ across blocks.
  ///
  /// [MarkdownTextStyle.rendered] copies the text as the browser's
  /// `innerText` reads it: soft breaks are spaces (or `\n` under
  /// `softBreakAsHardBreak`), an alert's title is copied, list markers and
  /// task checkboxes are not, footnote back-link arrows are, and blocks are
  /// joined by a blank line. The quotation marks a `<q>` draws are left out,
  /// and a selection over inline images, formulas and keycaps copies the
  /// rendered text of the selected range, from inside a keycap's own text
  /// too. Under `MarkdownView` a drag over the whole
  /// document and Select All copy the same text. Under a
  /// `SliverMarkdownDocument` alone each block copies its own rendered text,
  /// and joining blocks is left to the enclosing selection area. A block
  /// whose text leaves cannot be placed in its rendered text, for example
  /// because a consumer builder registers its own selectable, copies as under
  /// [MarkdownTextStyle.source]. A shown frontmatter card copies whole, as its
  /// rendered text, from any selection inside it, and a block drawn by an
  /// alert, definition-list or footnote-section builder copies whole when its
  /// leaves cannot be placed. The footnote number gutter is not selectable. The text of a closed `<details>` between the
  /// first and last selected block is copied, as Select All copies it.
  ///
  /// Does not apply to the single-canvas streaming path, which has no
  /// controller.
  ///
  /// Defaults to [MarkdownTextStyle.source].
  final MarkdownTextStyle copyTextStyle;

  /// Smallest item count at which a top-level list is virtualized by
  /// [virtualizeContainerItems].
  ///
  /// Below it, a selection container and a keep-alive per item cost more than
  /// building the list whole.
  static const int virtualizedListMinItems = 16;

  /// Builds each item of a top-level list with at least
  /// [virtualizedListMinItems] items as its own sliver child, on demand.
  ///
  /// A long list then lays out, paints and rebuilds item by item: the items
  /// entering the viewport are built as they scroll in, and an edit in one
  /// item rebuilds and repaints that item's row. Selection across items and
  /// across the list's edges copies the same text as the list built whole,
  /// and each item row has its own selection container. Each item is its own
  /// semantics subtree, read in item order. A reading place inside the list
  /// names its item (`MarkdownReadingPlace.itemId`, `itemIndex`), and line
  /// jumps, nested jumps, `initialPlace` and find reveal reach an item that is
  /// not built by building it.
  ///
  /// It also builds a long HTML container row by row: a `<div>` (an
  /// `AlignedBlockNode`) or an HTML block resolved when its document was
  /// parsed, whose children give at least [virtualizedListMinItems] rows,
  /// builds each child as its own row, and a long list or container among
  /// those children splits the same way, at any depth. Each row sits where
  /// the container built whole puts it, and a reading place inside it names
  /// its row. Blocks inside one HTML `<a>` stay one row, so the link keeps
  /// one target.
  ///
  /// Ignored by non-scrolling views, and by a streaming view until its
  /// stream has finished, after which it builds the rows a view of the
  /// finished document builds. A list or container nested in a list item, a
  /// quote or any block other than these containers is built whole inside
  /// its row.
  ///
  /// Defaults to `true`; pass `false` to build every list and container
  /// whole.
  final bool virtualizeContainerItems;

  /// Whether a scrollable view keeps its scroll offset pinned to
  /// `ScrollPosition.maxScrollExtent` as content grows, pausing while the user
  /// scrolls away from the trailing edge and resuming once scrolled back to the
  /// bottom.
  ///
  /// Defaults to `false`.
  final bool followStreamEnd;

  /// Whether jumps put a block nested inside another block at the top of the
  /// viewport, as they put a top-level block.
  ///
  /// When `true`, the view tracks the position of every block it builds
  /// inside another block (a heading or paragraph in a block quote, list
  /// item, alert, footnote, `<details>` body, figure, aligned block,
  /// definition, or resolved HTML block).
  /// `MarkdownController.scrollToLine` then puts the innermost block that
  /// holds the line at the viewport top, at the line's fraction of that
  /// block's lines, and reports a `MarkdownReadingPlace` whose
  /// `MarkdownReadingPlace.nestedBlockId` names it.
  /// `MarkdownController.jumpToPlace`, `initialPlace` and
  /// `MarkdownController.lineOfPlace` honour such a place, and
  /// `MarkdownController.scrollToAnchor` reports one for a nested target.
  ///
  /// A nested block that is not built (inside a closed `<details>`, or under
  /// a builder that leaves out the engine's body) is stood in for by the
  /// innermost enclosing block that is built: at the line's fraction of that
  /// block's lines, or at its top when it is a closed `<details>`.
  ///
  /// Takes effect on a view with a `MarkdownController`, and on the jump to
  /// the `initialPlace` of a scrolling `MarkdownView` that has none. Ignored
  /// by the single-canvas streaming path, which builds no block widgets.
  /// Each built nested block is wrapped in one layout-transparent render
  /// box, so a consumer builder whose result must be the direct child of a
  /// particular parent (a `ParentDataWidget` such as `Expanded`) does not
  /// apply there.
  ///
  /// Defaults to `false`. A line inside a nested block then places its
  /// top-level block, or its item of a virtualized list, at the line's
  /// fraction of that block's lines.
  final bool alignNestedBlocks;

  /// Whether overflowing tables, code blocks and deeply nested containers
  /// reserve a bottom scrollbar band and draw an interactive horizontal
  /// scrollbar.
  ///
  /// When `true` (default), any table, code block or deeply nested container
  /// wider than its available width reserves fixed clearance below its content
  /// and paints a proportional
  /// horizontal scrollbar across desktop and touch platforms, brightening on
  /// hover and while scrolling. When `false`, no scrollbar is painted and no
  /// bottom clearance is reserved while trackpad pan, touch drag, wheel,
  /// selection-handle, and reveal-match horizontal scrolling remain active.
  ///
  /// Keyboard `Tab` focus traversal (`ArrowLeft`/`ArrowRight`) and per-block
  /// horizontal scroll semantics apply wherever tables and code blocks are
  /// built as widgets (`MarkdownView`, `SliverMarkdownDocument`, settled
  /// hybrid-streaming prefixes, streaming views backed by a
  /// `MarkdownController`, and widget-path streaming views); the single-canvas
  /// streaming path keeps one flat semantics node without per-block focus nodes
  /// or horizontal scroll semantics actions.
  ///
  /// Defaults to `true`.
  final bool horizontalScrollbar;

  /// Whether built-in Mermaid diagrams enable the interactive zoom, pan, and
  /// expanded-view controls.
  ///
  /// Built-in Mermaid diagrams scale down to fit their column under every
  /// setting. Interaction with `MarkdownBuilderDelegates.onTapMermaid`:
  ///
  /// - `diagramViewer: true` (default) with `onTapMermaid == null`: enables
  ///   inline zoom, pan, reset, and copy controls (shown on hover, keyboard
  ///   focus, touch tap, or while the expanded view is open), keyboard focus
  ///   and shortcuts (`+`/`=`, `-`, `0`, arrows while zoomed, and Enter/Space),
  ///   zoom and pan semantics, and the built-in expanded view when a root
  ///   [Navigator] is present (tapping the diagram body does nothing).
  /// - `diagramViewer: true` with `onTapMermaid != null`: keeps all inline
  ///   viewer controls, keyboard shortcuts, and semantics while routing both
  ///   diagram taps and the Expand action to `onTapMermaid` in place of the
  ///   built-in expanded view.
  /// - `diagramViewer: false` with `onTapMermaid == null`: draws a static
  ///   diagram card fitted to its column with no toolbar, pad, keyboard focus
  ///   stop, or minimum control-row height.
  /// - `diagramViewer: false` with `onTapMermaid != null`: keeps tap-to-expand,
  ///   the Expand and Copy toolbar controls (with minimum control-row height),
  ///   and keyboard focus and Enter/Space activation without inline zoom or pan
  ///   controls or zoom shortcuts.
  ///
  /// Defaults to `true`.
  final bool diagramViewer;

  /// Returns a copy with selected fields replaced.
  MarkdownRenderOptions copyWith({
    MarkdownHeadingSemantics? headingSemantics,
    MarkdownTextStyle? copyTextStyle,
    bool? virtualizeContainerItems,
    bool? followStreamEnd,
    bool? alignNestedBlocks,
    bool? horizontalScrollbar,
    bool? diagramViewer,
  }) {
    return MarkdownRenderOptions(
      headingSemantics: headingSemantics ?? this.headingSemantics,
      copyTextStyle: copyTextStyle ?? this.copyTextStyle,
      virtualizeContainerItems:
          virtualizeContainerItems ?? this.virtualizeContainerItems,
      followStreamEnd: followStreamEnd ?? this.followStreamEnd,
      alignNestedBlocks: alignNestedBlocks ?? this.alignNestedBlocks,
      horizontalScrollbar: horizontalScrollbar ?? this.horizontalScrollbar,
      diagramViewer: diagramViewer ?? this.diagramViewer,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MarkdownRenderOptions &&
          headingSemantics == other.headingSemantics &&
          copyTextStyle == other.copyTextStyle &&
          virtualizeContainerItems == other.virtualizeContainerItems &&
          followStreamEnd == other.followStreamEnd &&
          alignNestedBlocks == other.alignNestedBlocks &&
          horizontalScrollbar == other.horizontalScrollbar &&
          diagramViewer == other.diagramViewer;

  @override
  int get hashCode => Object.hash(
    headingSemantics,
    copyTextStyle,
    virtualizeContainerItems,
    followStreamEnd,
    alignNestedBlocks,
    horizontalScrollbar,
    diagramViewer,
  );

  @override
  String toString() =>
      'MarkdownRenderOptions('
      'headingSemantics: $headingSemantics, '
      'copyTextStyle: $copyTextStyle, '
      'virtualizeContainerItems: $virtualizeContainerItems, '
      'followStreamEnd: $followStreamEnd'
      '${alignNestedBlocks ? ', alignNestedBlocks: true' : ''}'
      '${!horizontalScrollbar ? ', horizontalScrollbar: false' : ''}'
      '${!diagramViewer ? ', diagramViewer: false' : ''})';
}

/// Package-internal state machine keeping a scrollable Markdown viewport pinned
/// to its trailing edge (`ScrollPosition.maxScrollExtent`) as content grows,
/// pausing when the user scrolls away from the bottom and resuming when
/// scrolled back within the end band or reset.
final class MarkdownStreamEndFollower {
  static const double _pinTolerance = 2.0;
  static const int _maxConvergenceSteps = 8;

  ScrollController? _controller;
  ScrollPosition? _directPosition;
  bool _isPinnedToEnd = true;
  bool _isAutoJumping = false;
  bool _autoJumpedThisFrame = false;
  bool _postFrameScheduled = false;
  int _convergenceSteps = 0;
  double _lastObservedPixels = 0.0;
  bool _isDisposed = false;
  int _debugJumpCount = 0;

  /// Whether the follower currently keeps the viewport pinned to the end.
  @visibleForTesting
  bool get isPinnedToEnd => _isPinnedToEnd;

  /// Test-only count of auto-jumps executed by this follower.
  @visibleForTesting
  int get debugJumpCount => _debugJumpCount;

  ScrollPosition? _resolvePosition() {
    final ScrollPosition? direct = _directPosition;
    if (direct != null) {
      return direct;
    }
    final ScrollController? controller = _controller;
    if (controller != null &&
        controller.hasClients &&
        controller.positions.length == 1) {
      return controller.position;
    }
    return null;
  }

  void _seedObservedMetrics(ScrollPosition? pos) {
    _lastObservedPixels = pos != null && pos.hasPixels ? pos.pixels : 0.0;
  }

  /// Attaches to [controller], replacing any prior listener while preserving
  /// the current pin state.
  ///
  /// Returns `true` when the attached scroll target changed.
  bool attachController(ScrollController controller) {
    if (_isDisposed || identical(_controller, controller)) {
      return false;
    }
    detach();
    _controller = controller;
    controller.addListener(_handleScrollOffsetChanged);
    _seedObservedMetrics(_resolvePosition());
    return true;
  }

  /// Attaches directly to [position], replacing any prior listener while
  /// preserving the current pin state.
  ///
  /// Returns `true` when the attached scroll target changed.
  bool attachPosition(ScrollPosition position) {
    if (_isDisposed || identical(_directPosition, position)) {
      return false;
    }
    detach();
    _directPosition = position;
    position.addListener(_handleScrollOffsetChanged);
    _seedObservedMetrics(position);
    return true;
  }

  /// Removes any active scroll listener without marking the follower disposed.
  void detach() {
    _controller?.removeListener(_handleScrollOffsetChanged);
    _controller = null;
    _directPosition?.removeListener(_handleScrollOffsetChanged);
    _directPosition = null;
    _lastObservedPixels = 0.0;
  }

  /// Restores pinned-to-end state and clears convergence and metric baselines.
  void resetPin() {
    if (_isDisposed) {
      return;
    }
    _isPinnedToEnd = true;
    _convergenceSteps = 0;
    _seedObservedMetrics(_resolvePosition());
  }

  void _handleScrollOffsetChanged() {
    if (_isDisposed) {
      return;
    }
    final ScrollPosition? pos = _resolvePosition();
    if (pos == null || !pos.hasPixels || !pos.hasContentDimensions) {
      return;
    }
    final double pixels = pos.pixels;
    final double maxExtent = pos.maxScrollExtent;
    if (_isAutoJumping) {
      _lastObservedPixels = pixels;
      return;
    }
    final bool movedUpwardBelowEnd =
        pixels < _lastObservedPixels - precisionErrorTolerance &&
        pixels < maxExtent - precisionErrorTolerance;
    final bool atEnd = pixels >= maxExtent - _pinTolerance;
    final bool outsideLayout =
        SchedulerBinding.instance.schedulerPhase !=
        SchedulerPhase.persistentCallbacks;
    if (outsideLayout &&
        (movedUpwardBelowEnd ||
            (!atEnd && pos.userScrollDirection == ScrollDirection.forward))) {
      _isPinnedToEnd = false;
    } else if (atEnd) {
      _isPinnedToEnd = true;
    }
    _lastObservedPixels = pixels;
  }

  /// Schedules a post-frame scroll-to-end pass with a fresh convergence budget.
  void scheduleFollow() {
    if (_isDisposed || !_isPinnedToEnd) {
      return;
    }
    _schedulePostFrame(resetConvergence: true);
  }

  /// Schedules a post-frame scroll-to-end pass after a sliver layout extent
  /// increase without resetting the active convergence step budget.
  void scheduleFollowFromLayout() {
    if (_isDisposed ||
        !_isPinnedToEnd ||
        _convergenceSteps >= _maxConvergenceSteps) {
      return;
    }
    _schedulePostFrame(resetConvergence: false);
  }

  /// Handles a [ScrollMetricsNotification] from a vertical outer scrollable.
  ///
  /// Always returns `false` so ancestor listeners continue observing metrics.
  bool onMetricsNotification(ScrollMetricsNotification notification) {
    if (_isDisposed ||
        !_isPinnedToEnd ||
        notification.depth != 0 ||
        notification.metrics.axis != Axis.vertical) {
      return false;
    }
    if (SchedulerBinding.instance.schedulerPhase !=
        SchedulerPhase.persistentCallbacks) {
      _jumpToEndIfPinned(fromMetrics: true);
    } else if (_convergenceSteps < _maxConvergenceSteps) {
      _schedulePostFrame(resetConvergence: false);
    }
    return false;
  }

  void _schedulePostFrame({required bool resetConvergence}) {
    if (resetConvergence) {
      _convergenceSteps = 0;
    }
    if (_postFrameScheduled || _isDisposed) {
      return;
    }
    _postFrameScheduled = true;
    SchedulerBinding.instance.addPostFrameCallback((Duration _) {
      _postFrameScheduled = false;
      if (_isDisposed || !_isPinnedToEnd) {
        return;
      }
      if (_autoJumpedThisFrame) {
        if (_convergenceSteps < _maxConvergenceSteps) {
          _schedulePostFrame(resetConvergence: false);
        }
        return;
      }
      _jumpToEndIfPinned(fromMetrics: false);
    });
    SchedulerBinding.instance.ensureVisualUpdate();
  }

  void _jumpToEndIfPinned({required bool fromMetrics}) {
    if (_isDisposed || !_isPinnedToEnd) {
      return;
    }
    final ScrollPosition? pos = _resolvePosition();
    if (pos == null || !pos.hasPixels || !pos.hasContentDimensions) {
      return;
    }
    final double target = pos.maxScrollExtent;
    if (!target.isFinite) {
      return;
    }
    if ((target - pos.pixels).abs() <= precisionErrorTolerance ||
        (pos.pixels > target && _convergenceSteps == 0)) {
      if (!fromMetrics && !_autoJumpedThisFrame) {
        _convergenceSteps = 0;
      }
      _lastObservedPixels = pos.pixels;
      return;
    }
    if (_convergenceSteps >= _maxConvergenceSteps) {
      return;
    }
    _convergenceSteps++;
    _debugJumpCount++;
    if (!_autoJumpedThisFrame) {
      _autoJumpedThisFrame = true;
      scheduleMicrotask(() {
        _autoJumpedThisFrame = false;
      });
    }
    _isAutoJumping = true;
    try {
      pos.jumpTo(target);
    } finally {
      _isAutoJumping = false;
    }
    if (pos.hasPixels && pos.hasContentDimensions) {
      _lastObservedPixels = pos.pixels;
    }
    if (_convergenceSteps < _maxConvergenceSteps) {
      _schedulePostFrame(resetConvergence: false);
    }
  }

  /// Detaches scroll listeners and marks this follower disposed.
  void dispose() {
    _isDisposed = true;
    detach();
  }
}
