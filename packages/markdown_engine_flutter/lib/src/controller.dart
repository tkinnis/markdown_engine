import 'dart:async' show unawaited;
import 'dart:math' as math;

import 'package:flutter/foundation.dart'
    show
        BindingBase,
        ChangeNotifier,
        ValueListenable,
        ValueNotifier,
        kDebugMode,
        listEquals,
        precisionErrorTolerance,
        visibleForTesting;
import 'package:flutter/rendering.dart'
    show
        RenderAbstractViewport,
        RenderSliver,
        RenderSliverMultiBoxAdaptor,
        RevealedOffset,
        SliverGeometry;
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:markdown_engine/markdown_engine.dart';

// The anchor search reads pre-resolved HTML fragments and raw anchor
// attributes without parsing, the open-state reconciliation compares block
// content, and a nested place finds its block by id; all are
// package-internal.
// ignore: implementation_imports
import 'package:markdown_engine/src/ast.dart'
    show
        blockContentEquals,
        forEachChildBlockList,
        forEachFigurePart,
        rawAlignedAnchorId,
        rawAnchorHasExplicitId,
        rawLinkAnchorId,
        rawLinkAnchorName,
        rawPreResolvedHtmlFragment,
        resolveBlockPathToId,
        tableHoldsBlocks;
// The find target walk reads each placeholder's atom kind, and placement
// reads the block's recorded rendered atoms.
// ignore: implementation_imports
import 'package:markdown_engine/src/drawn_inline.dart' show AtomKind;
// The lookup reads the author-id rule the parser applies.
// ignore: implementation_imports
import 'package:markdown_engine/src/raw_inline_directive.dart'
    show parseRawInlineDirective;
// ignore: implementation_imports
import 'package:markdown_engine/src/rendered_text.dart'
    show RenderedBlockRange, renderedAtomsOf, renderedBlockRangesOf;
// ignore: implementation_imports
import 'package:markdown_engine/src/security.dart'
    show githubAuthorIdOf, lowercasesAuthorIds;

import 'block_anchor_registry.dart';
import 'block_renderer.dart'
    show
        MarkdownContainerItemWidget,
        MarkdownTopLevelBlockWidget,
        rebuildDetailsBlock;
import 'container_rows.dart';
import 'fast_text.dart' show MarkdownTextLeaf, hasOverflowingHorizontalAncestor;
import 'find_highlight.dart'
    show MarkdownFindPass, MarkdownFindPaint, resolveMarkdownSurface;
import 'find_text.dart';
import 'inline_controls.dart' show MarkdownAnchorRectSource;
import 'inline_renderer.dart' show rawAnchorDirectiveSlug;
import 'rendered_alignment.dart';
import 'theme.dart' show MarkdownTheme, MarkdownThemeData;

/// Immutable reading position inside a rendered [MarkdownDocument].
@immutable
final class MarkdownReadingPlace {
  /// Creates a [MarkdownReadingPlace].
  const MarkdownReadingPlace({
    required this.blockIndex,
    this.blockId,
    this.offsetFraction = 0.0,
    this.itemId,
    this.itemIndex,
    this.nestedBlockId,
  }) : assert(blockIndex >= 0, 'blockIndex must be non-negative'),
       assert(
         offsetFraction >= 0.0 && offsetFraction <= 1.0,
         'offsetFraction must be between 0.0 and 1.0',
       ),
       assert(
         itemIndex == null || itemIndex >= 0,
         'itemIndex must be non-negative',
       );

  /// Initial reading position at the start of the first block.
  static const MarkdownReadingPlace start = MarkdownReadingPlace(blockIndex: 0);

  /// Zero-based index of the active top-level block in the document.
  final int blockIndex;

  /// Optional stable [MarkdownBlockNode.blockId] of the active block.
  final String? blockId;

  /// Fractional scroll progression within the active block (`0.0` to `1.0`).
  ///
  /// When [itemIndex] is set, the fraction is measured inside that item.
  /// When [nestedBlockId] is set, the fraction is measured inside that nested
  /// block.
  final double offsetFraction;

  /// Stable [MarkdownBlockNode.blockId] of the active item of a virtualized
  /// list or row of a split HTML container, or `null`.
  ///
  /// A row of a split container names the block it builds, at any depth: a
  /// child of a `<div>` or of a resolved HTML block, or an item of a list
  /// inside one. Looked up before [itemIndex], the order [blockId] has over
  /// [blockIndex]. Only a block rendered row by row with
  /// `MarkdownRenderOptions.virtualizeContainerItems` reports it; a place that
  /// names an item of any other block is read as a fraction of that block.
  final String? itemId;

  /// Zero-based position of the active item of a virtualized list or row of
  /// a split HTML container among the rows of the place's block, or `null`.
  ///
  /// For a row inside a split container this counts every row of the
  /// top-level block before it, not the item's index in its own list: in a
  /// `<div>` holding a paragraph and two 20-item lists, the second list's
  /// first item is row 21.
  final int? itemIndex;

  /// Stable [MarkdownBlockNode.blockId] of a block nested inside the place's
  /// block (or inside its item of a virtualized list), or `null`.
  ///
  /// When set, [offsetFraction] is measured inside that nested block.
  /// [MarkdownController.scrollToLine] and [MarkdownController.scrollToAnchor]
  /// set it on a view built with `MarkdownRenderOptions.alignNestedBlocks`.
  /// A view without that option reads the place as `scrollToLine` reads the
  /// line [MarkdownController.lineOfPlace] gives for it. A place whose nested
  /// block is not inside its block, or whose [blockId] names no block, reads
  /// as the start of the block it is read against, or of that item.
  final String? nestedBlockId;

  /// Returns a copy with selected fields replaced.
  ///
  /// A copy that moves to another block through [blockIndex] or [blockId]
  /// keeps neither [itemId] nor [itemIndex] of this place, because they name
  /// items of the previous block. A copy that moves to another block or
  /// another item does not keep [nestedBlockId].
  MarkdownReadingPlace copyWith({
    int? blockIndex,
    String? blockId,
    double? offsetFraction,
    String? itemId,
    int? itemIndex,
    String? nestedBlockId,
  }) {
    final bool blockChanged =
        (blockIndex != null && blockIndex != this.blockIndex) ||
        (blockId != null && blockId != this.blockId);
    final bool itemChanged =
        blockChanged ||
        (itemId != null && itemId != this.itemId) ||
        (itemIndex != null && itemIndex != this.itemIndex);
    return MarkdownReadingPlace(
      blockIndex: blockIndex ?? this.blockIndex,
      blockId: blockId ?? this.blockId,
      offsetFraction: offsetFraction ?? this.offsetFraction,
      itemId: itemId ?? (blockChanged ? null : this.itemId),
      itemIndex: itemIndex ?? (blockChanged ? null : this.itemIndex),
      nestedBlockId: nestedBlockId ?? (itemChanged ? null : this.nestedBlockId),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MarkdownReadingPlace &&
          blockIndex == other.blockIndex &&
          blockId == other.blockId &&
          offsetFraction == other.offsetFraction &&
          itemId == other.itemId &&
          itemIndex == other.itemIndex &&
          nestedBlockId == other.nestedBlockId;

  @override
  int get hashCode => Object.hash(
    blockIndex,
    blockId,
    offsetFraction,
    itemId,
    itemIndex,
    nestedBlockId,
  );

  @override
  String toString() =>
      'MarkdownReadingPlace(blockIndex: $blockIndex, blockId: $blockId, '
      'offsetFraction: ${offsetFraction.toStringAsFixed(2)}'
      '${itemIndex == null ? '' : ', itemId: $itemId, itemIndex: $itemIndex'}'
      '${nestedBlockId == null ? '' : ', nestedBlockId: $nestedBlockId'})';
}

/// Half-open index range `[startBlockIndex, endBlockIndex)` of top-level blocks
/// in [MarkdownDocument.blocks] that intersect the viewport.
@immutable
final class MarkdownBlockRange {
  /// Creates a [MarkdownBlockRange] covering `[startBlockIndex, endBlockIndex)`.
  const MarkdownBlockRange({
    required this.startBlockIndex,
    required this.endBlockIndex,
  }) : assert(startBlockIndex >= 0, 'startBlockIndex must be non-negative'),
       assert(
         endBlockIndex >= startBlockIndex,
         'endBlockIndex must be greater than or equal to startBlockIndex',
       );

  /// Range `[0, 0)` reported when no block is in view.
  static const MarkdownBlockRange empty = MarkdownBlockRange(
    startBlockIndex: 0,
    endBlockIndex: 0,
  );

  /// Inclusive zero-based index of the first block in the range.
  final int startBlockIndex;

  /// Exclusive zero-based index one past the last block in the range.
  final int endBlockIndex;

  /// Whether no block is in the range.
  bool get isEmpty => startBlockIndex >= endBlockIndex;

  /// Whether at least one block is in the range.
  bool get isNotEmpty => startBlockIndex < endBlockIndex;

  /// Number of blocks in the range.
  int get length => endBlockIndex - startBlockIndex;

  /// Whether the block at [blockIndex] lies inside the range.
  bool contains(int blockIndex) =>
      blockIndex >= startBlockIndex && blockIndex < endBlockIndex;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MarkdownBlockRange &&
          startBlockIndex == other.startBlockIndex &&
          endBlockIndex == other.endBlockIndex;

  @override
  int get hashCode => Object.hash(startBlockIndex, endBlockIndex);

  @override
  String toString() =>
      'MarkdownBlockRange(startBlockIndex: $startBlockIndex, '
      'endBlockIndex: $endBlockIndex)';
}

/// One find match, as a range of the find text of a top-level block.
///
/// Offsets are UTF-16 code units in `controller.findTextOf(blockId)` for the
/// top-level block with [blockId] (equal to `document.renderedTextOf(block).text`
/// on plain prose blocks).
@immutable
final class MarkdownTextMatch {
  /// Creates a [MarkdownTextMatch].
  const MarkdownTextMatch({
    required this.blockId,
    required this.start,
    required this.end,
  });

  /// The [MarkdownBlockNode.blockId] of the top-level block holding the match.
  final String blockId;

  /// Inclusive start offset in the block's find text.
  final int start;

  /// Exclusive end offset in the block's find text.
  final int end;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MarkdownTextMatch &&
          blockId == other.blockId &&
          start == other.start &&
          end == other.end;

  @override
  int get hashCode => Object.hash(blockId, start, end);

  @override
  String toString() => 'MarkdownTextMatch($blockId, $start..$end)';
}

/// The matches a [MarkdownController] paints, and the one marked as current.
@immutable
final class MarkdownHighlights {
  /// Creates a [MarkdownHighlights] over [matches] with [current] marked.
  const MarkdownHighlights({
    this.matches = const <MarkdownTextMatch>[],
    this.current,
  });

  /// No highlights.
  static const MarkdownHighlights none = MarkdownHighlights();

  /// The highlighted matches, in document order.
  final List<MarkdownTextMatch> matches;

  /// The match painted with `currentFindMatchColor`, or `null`; one element of
  /// [matches] otherwise.
  final MarkdownTextMatch? current;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MarkdownHighlights &&
          current == other.current &&
          listEquals(matches, other.matches);

  @override
  int get hashCode => Object.hash(current, Object.hashAll(matches));

  @override
  String toString() =>
      'MarkdownHighlights(${matches.length} matches, current: $current)';
}

/// How far [MarkdownController.revealMatch] got.
enum MarkdownRevealResult {
  /// The block is not in the document, or the match range is stale.
  notFound,

  /// A newer navigation or the disposal of the controller ended the reveal.
  cancelled,

  /// The block was scrolled to and its top is in view, but the match's own
  /// rectangle could not be placed, for example because the block's text
  /// cannot be matched to its rendered text unambiguously.
  blockReached,

  /// The rectangle of the match was shown on screen.
  matchShown,
}

/// Controller coordinating parsed document state, heading outline navigation,
/// parse telemetry, and reading position across Markdown widgets.
final class MarkdownController extends ChangeNotifier {
  /// Creates a [MarkdownController], optionally seeded with [initialDocument]
  /// and an [initialPlace] restored once an attached view has laid out the
  /// target block.
  ///
  /// Until the place is jumped to, [readingPlace] is the given place, with
  /// its item and nested fields, resolved against the document's top-level
  /// blocks.
  MarkdownController({
    MarkdownDocument? initialDocument,
    MarkdownReadingPlace? initialPlace,
  }) : this._(
         initialDocument ?? const MarkdownDocument(source: ''),
         initialPlace,
       );

  MarkdownController._(this._document, MarkdownReadingPlace? initialPlace)
    : _pendingInitialPlace = initialPlace,
      _readingPlace = _resolvePlaceAgainstBlocks(
        _document.blocks,
        initialPlace,
        fallbackOptions: _document.options,
      ) {
    _readingPlaceNotifier = ValueNotifier<MarkdownReadingPlace>(_readingPlace);
  }

  MarkdownDocument _document;
  int _parseCount = 0;
  MarkdownReadingPlace _readingPlace;
  late final ValueNotifier<MarkdownReadingPlace> _readingPlaceNotifier;
  ScrollController? _scrollController;
  Object? _scrollOwner;
  bool _showFrontmatter = true;
  final Map<String, List<BuildContext>> _anchorContexts =
      <String, List<BuildContext>>{};

  /// Slugs each mounted context registered, as given to [registerAnchor], so
  /// [_anchorContexts] can be keyed again when the document's
  /// [MarkdownOptions.resolveHtml] changes how slugs normalize.
  final Map<BuildContext, Set<String>> _anchorSlugsByContext =
      <BuildContext, Set<String>>{};
  final Map<String, List<BuildContext>> _blockContexts =
      <String, List<BuildContext>>{};
  Map<String, int>? _blockIdToIndexCache;
  List<int>? _visibleDocIndicesCache;
  Map<int, int>? _docIndexToVisibleIndexCache;
  bool _isDisposed = false;
  bool _pendingPostFrameNotify = false;
  bool _pendingPostFramePlaceNotify = false;
  bool _pendingPostFrameScrollSync = false;
  int _debugPostFrameScrollSyncs = 0;

  /// Item position of each mounted context that renders one item of a
  /// virtualized list, or `null` while no such context is mounted.
  Map<BuildContext, ({String itemId, int itemIndex})>? _itemOfContext;

  /// The row table of each host that splits blocks into rows, or `null`
  /// when none does.
  Map<BlockVisibilitySource, MarkdownRowTable>? _rowTables;

  /// The rows the top-level block [top] is split into by the attached host
  /// that shows it, or `null` when that host builds [top] as one row or no
  /// attached host splits blocks.
  _SplitRows? _splitOf(MarkdownBlockNode top) {
    final Map<BlockVisibilitySource, MarkdownRowTable>? tables = _rowTables;
    if (tables == null) {
      return null;
    }
    final String id = top.blockId;
    for (final MarkdownRowTable table in tables.values) {
      final int? row = table.rowOfId(id);
      if (row == null) {
        continue;
      }
      final MarkdownRowDescriptor first = table.rows[row];
      if (first.path.first.blockId != id) {
        continue;
      }
      if (first.rowInBlock == null) {
        return null;
      }
      return _SplitRows(table, row, table.rowCountOfBlock(first.visibleIndex));
    }
    return null;
  }

  /// The rows a virtualizing view would split the top-level block [top]
  /// into, read with no host table, or `null` when it is one row.
  _SplitRows? _hostFreeRowsOf(MarkdownBlockNode top) {
    final MarkdownRowTable? table = splitRowsOf(
      top,
      fallbackOptions: _document.options,
    );
    return table == null ? null : _SplitRows(table, 0, table.rowCount);
  }

  /// The split row [path] passes through, or `null` when [path]'s top block
  /// is one row.
  MarkdownRowDescriptor? _rowOfPath(List<MarkdownBlockNode> path) =>
      path.length < 2 ? null : _splitOf(path.first)?.rowOfPath(path);

  /// Depth of the row that holds the last block of [path]: the length of
  /// that row's path, `1` when [path]'s top block is one row.
  int _rowDepthOf(List<MarkdownBlockNode> path) =>
      _rowOfPath(path)?.path.length ?? 1;

  /// Anchor registries of the hosts that align nested blocks, or `null` when
  /// none does.
  Set<MarkdownBlockAnchorRegistry>? _nestedHosts;

  bool get _alignNested => _nestedHosts != null;

  // The last path [_nestedPathOf] resolved: a found path, or `null` for a
  // cached miss, valid for [_nestedPathDocument] and the two ids.
  MarkdownDocument? _nestedPathDocument;
  String? _nestedPathTopId;
  String? _nestedPathId;
  List<MarkdownBlockNode>? _nestedPath;
  int _debugNestedPathWalks = 0;

  /// Walks by nested block id this controller has made.
  @visibleForTesting
  int get debugNestedPathWalks => _debugNestedPathWalks;

  MarkdownReadingPlace? _pendingInitialPlace;
  bool _initialPlaceCallbackScheduled = false;
  int _initialPlaceAttempts = 0;
  VoidCallback? _initialPlaceSettled;
  bool _isStreamingActive = false;
  int _navigationEpoch = 0;
  MarkdownReadingPlace? _lockedPlace;
  double _lockedPixels = 0.0;
  _JumpHold? _hold;
  bool _holdCheckScheduled = false;

  MarkdownFindDrawing _findDrawing = MarkdownFindDrawing.defaultDrawing;
  int _findRevision = 0;
  ValueNotifier<int>? _findTextRevisionNotifier;
  ValueNotifier<MarkdownHighlights>? _highlightsNotifier;
  MarkdownHighlights _highlightState = MarkdownHighlights.none;
  Map<String, List<MarkdownTextMatch>>? _matchesByBlock;
  Map<String, Object?>? _highlightIdentity;
  int _highlightRevision = 0;
  Set<String>? _pendingHighlightBlocks;

  Map<String, bool>? _detailsOpenByBlockId;
  Map<String, Object>? _detailsContexts;
  Set<String>? _pendingDetailsDirtyIds;

  List<BlockVisibilitySource>? _hostSources;
  _VisibleBlocksListenable? _visibleBlocksListenable;
  Set<ScrollPosition>? _trackedPositions;
  bool _visibleRecomputeScheduled = false;

  /// Most recent [MarkdownDocument] attached to this controller.
  MarkdownDocument get document => _document;

  /// Heading outline entries extracted from [document].
  List<MarkdownOutlineItem> get outline => _document.outline;

  /// Cumulative number of full parses performed by the attached view.
  int get parseCount => _parseCount;

  /// Current tracked reading position inside [document].
  MarkdownReadingPlace get readingPlace => _readingPlace;

  /// Dedicated listenable emitting updates only when [readingPlace] changes,
  /// avoiding document/outline rebuilds during scrolling.
  ValueListenable<MarkdownReadingPlace> get readingPlaceNotifier =>
      _readingPlaceNotifier;

  /// Currently attached [ScrollController], if any.
  ScrollController? get scrollController => _scrollController;

  /// Whether leading [FrontmatterNode] blocks are visible in the attached view.
  bool get showFrontmatter => _showFrontmatter;

  /// Attaches a [ScrollController] to enable programmatic scrolling and reading
  /// progress synchronization.
  ///
  /// Passing a distinct [owner] token prevents an unmounting widget from
  /// detaching a replacement widget's shared [ScrollController] listener.
  void attachScrollController(
    ScrollController controller, {
    Object? owner,
    bool? showFrontmatter,
  }) {
    final Object effectiveOwner = owner ?? controller;
    if (showFrontmatter != null && _showFrontmatter != showFrontmatter) {
      _showFrontmatter = showFrontmatter;
      _visibleDocIndicesCache = null;
      _docIndexToVisibleIndexCache = null;
    }
    if (!identical(_scrollController, controller)) {
      _scrollController?.removeListener(_handleScrollChange);
      _scrollController = controller;
      _scrollController!.addListener(_handleScrollChange);
    }
    _scrollOwner = effectiveOwner;
    if (_pendingInitialPlace != null) {
      _initialPlaceAttempts = 0;
      _maybeScheduleInitialPlaceJump();
    }
  }

  /// Detaches a previously attached [ScrollController] when owned by [owner].
  void detachScrollController(ScrollController controller, {Object? owner}) {
    if (!identical(_scrollController, controller)) {
      return;
    }
    final Object effectiveOwner = owner ?? controller;
    if (!identical(_scrollOwner, effectiveOwner)) {
      return;
    }
    _endHold();
    _scrollController?.removeListener(_handleScrollChange);
    _scrollController = null;
    _scrollOwner = null;
  }

  /// Records a new [document] snapshot and optionally increments [parseCount].
  void updateDocument(
    MarkdownDocument document, {
    bool incrementParseCount = false,
    bool? showFrontmatter,
  }) {
    if (_isDisposed) {
      return;
    }
    final bool docChanged = !identical(_document, document);
    final bool frontmatterChanged =
        showFrontmatter != null && _showFrontmatter != showFrontmatter;
    final MarkdownDocument previousDocument = _document;
    _document = document;
    if (previousDocument.options.resolveHtml != document.options.resolveHtml) {
      _rekeyAnchorContexts();
    }
    if (showFrontmatter != null) {
      _showFrontmatter = showFrontmatter;
    }
    if (docChanged) {
      _blockIdToIndexCache = null;
      _visibleDocIndicesCache = null;
      _docIndexToVisibleIndexCache = null;
      if (_nestedPathDocument != null) {
        _clearNestedPath();
      }
    } else if (frontmatterChanged) {
      _visibleDocIndicesCache = null;
      _docIndexToVisibleIndexCache = null;
    }
    final Map<String, bool>? openMap = _detailsOpenByBlockId;
    if (docChanged && openMap != null && openMap.isNotEmpty) {
      _reconcileDetailsState(previousDocument, document, openMap);
    }
    if (docChanged && _matchesByBlock != null) {
      _pruneHighlights();
    }
    if ((docChanged || frontmatterChanged) &&
        _visibleBlocksListenable != null) {
      _visibleBlocksListenable!.clampTo(_document.blocks.length);
    }
    final MarkdownReadingPlace? pending = _pendingInitialPlace;
    if (pending != null) {
      _setReadingPlace(_pendingPlaceForReading(pending));
      _initialPlaceAttempts = 0;
      _maybeScheduleInitialPlaceJump();
    } else if (docChanged &&
        document.blocks.isNotEmpty &&
        _readingPlace.blockIndex >= document.blocks.length) {
      // The place names a block the document does not have. Where the view
      // then is need not be reported by a scroll.
      _lockedPlace = null;
      _schedulePostFrameScrollSync();
    }
    if (incrementParseCount) {
      _parseCount++;
    }
    if (docChanged || incrementParseCount || frontmatterChanged) {
      _notifySafely();
    }
  }

  /// Registers a mounted [BuildContext] for an anchor slug or ID (headings,
  /// `<a id="...">`, or footnote anchors).
  void registerAnchor(String slug, BuildContext context) {
    if (_isDisposed || slug.isEmpty) {
      return;
    }
    final String key = _anchorKey(slug);
    if (key.isEmpty) {
      return;
    }
    _anchorSlugsByContext.putIfAbsent(context, () => <String>{}).add(slug);
    _registerContext(_anchorContexts, key, context);
  }

  /// Unregisters a previously registered anchor [BuildContext].
  void unregisterAnchor(String slug, BuildContext context) {
    final String key = _anchorKey(slug);
    if (key.isEmpty) {
      return;
    }
    final Set<String>? slugs = _anchorSlugsByContext[context];
    if (slugs != null) {
      slugs.remove(slug);
      if (slugs.isEmpty) {
        _anchorSlugsByContext.remove(context);
      }
    }
    _unregisterContext(_anchorContexts, key, context);
  }

  /// Keys [_anchorContexts] again under the current document's anchor
  /// normalization, from the slugs each mounted context registered.
  void _rekeyAnchorContexts() {
    _anchorContexts.clear();
    _anchorSlugsByContext.removeWhere(
      (BuildContext context, Set<String> _) => !context.mounted,
    );
    _anchorSlugsByContext.forEach((BuildContext context, Set<String> slugs) {
      for (final String slug in slugs) {
        final String key = _anchorKey(slug);
        if (key.isNotEmpty) {
          _registerContext(_anchorContexts, key, context);
        }
      }
    });
  }

  /// The registry and lookup key of [raw] under the current document's
  /// [MarkdownOptions.resolveHtml].
  String _anchorKey(String raw) => normalizeMarkdownAnchorKey(
    raw,
    resolveHtml: _document.options.resolveHtml,
  );

  /// Registers a mounted [BuildContext] for a top-level block [blockId].
  void registerBlock(String blockId, BuildContext context) {
    if (_isDisposed || blockId.isEmpty) {
      return;
    }
    _registerContext(_blockContexts, blockId, context);
    if (_visibleBlocksListenable != null) {
      _scheduleVisibleRecompute();
    }
    final Map<String, List<MarkdownTextMatch>>? highlighted = _matchesByBlock;
    if (highlighted != null && highlighted.containsKey(blockId)) {
      _queueHighlight(blockId);
    }
    if (_pendingInitialPlace != null) {
      _maybeScheduleInitialPlaceJump();
    }
  }

  /// Unregisters a previously registered top-level block [BuildContext].
  void unregisterBlock(String blockId, BuildContext context) {
    _unregisterContext(_blockContexts, blockId, context);
    if (_visibleBlocksListenable != null) {
      _scheduleVisibleRecompute();
    }
  }

  /// Live half-open range of top-level blocks in [document] that currently
  /// intersect the viewport, notifying only when a block enters or leaves
  /// view.
  ///
  /// Reading this getter starts the tracking; a controller whose
  /// [visibleBlocks] is never read does no visibility work.
  ValueListenable<MarkdownBlockRange> get visibleBlocks {
    final _VisibleBlocksListenable? existing = _visibleBlocksListenable;
    if (existing != null) {
      return existing;
    }
    final _VisibleBlocksListenable created = _VisibleBlocksListenable(
      _computeVisibleRange(),
    );
    _visibleBlocksListenable = created;
    _syncLayoutSettledCallbacks();
    _syncTrackedPositions();
    return created;
  }

  /// Returns whether the `<details>` disclosure with [blockId] is open.
  ///
  /// The state set by [setDetailsOpen], by a tap on the disclosure or by
  /// `revealCollapsed` navigation wins; without one the answer is
  /// [DetailsBlockNode.initiallyOpen] of the matching node in [document], or
  /// `false` when no node matches.
  bool isDetailsOpen(String blockId) {
    if (blockId.isEmpty) {
      return false;
    }
    final bool? explicit = _detailsOpenByBlockId?[blockId];
    if (explicit != null) {
      return explicit;
    }
    return _findDetailsInitiallyOpen(_document.blocks, blockId) ?? false;
  }

  /// Opens or closes the `<details>` disclosure with [blockId], rebuilding the
  /// mounted disclosure.
  ///
  /// The state is dropped once the disclosure leaves [document]; a state set
  /// before the first document attaches is kept for the disclosures it names.
  void setDetailsOpen(String blockId, bool isOpen) {
    if (_isDisposed || blockId.isEmpty) {
      return;
    }
    final bool? hadExplicit = _detailsOpenByBlockId?[blockId];
    if (hadExplicit != null && hadExplicit == isOpen) {
      return;
    }
    _endHold();
    final bool previous =
        hadExplicit ??
        (_findDetailsInitiallyOpen(_document.blocks, blockId) ?? false);
    (_detailsOpenByBlockId ??= <String, bool>{})[blockId] = isOpen;
    _markDetailsElementsDirty(blockId);
    if (_matchesByBlock != null) {
      for (final String id in _matchesByBlock!.keys) {
        _queueHighlight(id, afterNextFrame: true);
      }
    }
    if (previous != isOpen) {
      _notifySafely();
    }
  }

  /// Maps [place] back to a 1-based normalized source line in [document], the
  /// inverse of [scrollToLine].
  ///
  /// A place naming a nested block maps through that block's lines.
  int lineOfPlace(MarkdownReadingPlace place) {
    final List<MarkdownBlockNode> blocks = _document.blocks;
    if (blocks.isEmpty) {
      return 1;
    }
    final String? id = place.blockId;
    final int? idIndex = id != null ? _indexForBlockId(id) : null;
    final MarkdownBlockNode block =
        blocks[_placeBlockIndex(blocks, place, idIndex)];
    final bool named = _placeNamesBlock(blocks, place, idIndex);
    double fraction = _placeFractionOn(place, named: named);
    final String? nestedId = named ? place.nestedBlockId : null;
    if (nestedId != null) {
      final List<MarkdownBlockNode>? path = _nestedPathOf(block, nestedId);
      if (path != null) {
        return _document.lineOf(path, fraction);
      }
      fraction = 0.0;
    }
    if (rowChildrenOf(block, fallbackOptions: _document.options) != null) {
      final _ItemPlace resolved = _itemFraction(block, place, fraction);
      final MarkdownRowDescriptor? row = resolved.row;
      if (row != null) {
        return _document.lineOf(row.path, resolved.fraction);
      }
      fraction = resolved.fraction;
    }
    if (block is FootnoteSectionNode && block.definitions.isNotEmpty) {
      final int count = block.definitions.length;
      final int k = count == 1
          ? 0
          : (fraction * count + _footnoteBinTolerance).floor().clamp(
              0,
              count - 1,
            );
      final double definitionFraction = count == 1
          ? fraction
          : (fraction * count - k).clamp(0.0, 1.0);
      return _document.lineOf(<MarkdownBlockNode>[
        block,
        block.definitions[k],
      ], definitionFraction);
    }
    return _document.lineOf(<MarkdownBlockNode>[block], fraction);
  }

  /// Scrolls to the heading, inline anchor (`<a id="...">`), or footnote
  /// matching [slug].
  ///
  /// Anchors match case-sensitively after a leading `#` is removed and, when
  /// the document was parsed with [MarkdownOptions.resolveHtml], a lowercase
  /// `user-content-` prefix; the first match in document order
  /// wins. Where author `id` and `name` values are lowercased
  /// ([MarkdownOptions.resolveHtml] with [MarkdownSlugStyle.github], as
  /// [MarkdownOptions.github] and [MarkdownOptions.githubComment] set), a
  /// [slug] no anchor answers to is tried again lowercased the same way, so
  /// `Setup` reaches the anchor `<a id="Setup">` names. When the match sits
  /// inside a closed `<details>` disclosure, the
  /// call returns `false` without scrolling, unless [revealCollapsed] is
  /// `true`: then every closed enclosing disclosure is opened with
  /// [setDetailsOpen] before scrolling.
  ///
  /// Returns `true` only when a matching target was located and reached
  /// cleanly in the viewport.
  ///
  /// A [document] that changes while the scroll waits for a frame or
  /// animates (an edit, a background parse result or a new document)
  /// resolves [slug] again in the new document and the scroll continues to
  /// wherever the anchor is in it. When the anchor has left the document, or
  /// a closed `<details>` in the new document hides it, the scroll stops where
  /// it is and returns `false`. A document that changes during every one of
  /// four consecutive final scrolls also returns `false`.
  ///
  /// The anchor is at the top of the viewport when the scroll ends, or as near
  /// to it as the end of the content allows, and stays there while content
  /// above it changes height, such as a Mermaid diagram that finishes
  /// compiling: the view scrolls by as much after the frame that draws the
  /// change. This ends as soon as the view scrolls for any other reason (the
  /// reader, a [ScrollController], another navigation), a `<details>` is
  /// opened or closed, an edit changes the anchor's own top-level block, or
  /// the scroll view gets another [ScrollPosition], as when its window moves to
  /// a display with another pixel ratio. A `MarkdownView` with
  /// `scrollable: false` inside another scroll view checks its anchor once,
  /// after the frame that ends the scroll, and does not follow later changes.
  ///
  /// A target nested inside another block is put at the top of the viewport
  /// whether or not `MarkdownRenderOptions.alignNestedBlocks` is set, because
  /// the anchor's own widget is scrolled. With the option, [readingPlace]
  /// names the nested block that holds the target.
  Future<bool> scrollToAnchor(
    String slug, {
    Duration duration = const Duration(milliseconds: 220),
    Curve curve = Curves.easeOutCubic,
    bool revealCollapsed = false,
  }) async {
    if (_isDisposed) {
      return false;
    }
    final String given = _anchorKey(slug);
    if (given.isEmpty) {
      return false;
    }
    final String key = _resolvingAnchorKey(given);
    final int navEpoch = _beginNavigation();

    /// Reveals [anchor] at the viewport top, using [MarkdownAnchorRectSource]
    /// when [anchor] is backed by an inline control scope so an anchor inside a
    /// tall wrapped paragraph aligns its exact line rectangle to the top.
    Future<void> revealAnchorContext(
      BuildContext anchor, {
      required String anchorKey,
    }) async {
      final State? state = anchor is StatefulElement ? anchor.state : null;
      if (state case final MarkdownAnchorRectSource rectSource) {
        final ({RenderBox box, Rect rect})? targetRect = rectSource
            .anchorRectFor(anchorKey);
        if (targetRect != null &&
            targetRect.box.attached &&
            targetRect.box.hasSize) {
          final ScrollableState? scrollable = Scrollable.maybeOf(anchor);
          final RenderAbstractViewport? viewport =
              RenderAbstractViewport.maybeOf(targetRect.box);
          if (scrollable != null && viewport != null) {
            final ScrollPosition position = scrollable.position;
            if (position.hasViewportDimension &&
                position.hasContentDimensions) {
              if (hasOverflowingHorizontalAncestor(targetRect.box)) {
                targetRect.box.showOnScreen(
                  descendant: targetRect.box,
                  rect: targetRect.rect,
                  duration: duration,
                  curve: curve,
                );
              }
              final double rawOffset = viewport
                  .getOffsetToReveal(targetRect.box, 0.0, rect: targetRect.rect)
                  .offset;
              if (rawOffset.isFinite) {
                final double clamped = rawOffset.clamp(
                  position.minScrollExtent,
                  position.maxScrollExtent,
                );
                if (duration == Duration.zero) {
                  position.jumpTo(clamped);
                } else {
                  await position.animateTo(
                    clamped,
                    duration: duration,
                    curve: curve,
                  );
                }
                return;
              }
            }
          }
        }
      }
      await Scrollable.ensureVisible(
        anchor,
        duration: duration,
        curve: curve,
        alignment: 0.0,
      );
    }

    final _AnchorTarget? resolved = _resolveAnchorTarget(key);
    if (resolved == null) {
      final BuildContext? anchor = _selectEarliestAnchorContext(key);
      if (anchor == null) {
        return false;
      }
      await revealAnchorContext(anchor, anchorKey: key);
      return !_isDisposed && _navigationEpoch == navEpoch;
    }
    _AnchorTarget target = resolved;

    /// Whether the jump may go on after an await: it was neither disposed
    /// nor superseded, and its anchor is still in [document], resolved again
    /// into `target` when the document changed.
    bool stillTargeted() {
      if (_isDisposed || _navigationEpoch != navEpoch) {
        return false;
      }
      if (identical(target.document, _document)) {
        return true;
      }
      final _AnchorTarget? next = _resolveAnchorTarget(
        _resolvingAnchorKey(given),
      );
      if (next == null || next.enclosingDetails.any(_isClosedNode)) {
        return false;
      }
      target = next;
      return true;
    }

    BuildContext? anchorInTarget() => _selectEarliestAnchorContext(
      target.key,
      topBlockId: target.topBlockId,
      detailsBlockId: target.enclosingDetails.lastOrNull?.blockId,
    );

    /// Where the anchor of `target` is, and the position that scrolls it.
    ({ScrollPosition position, double offset})? measureAnchor() {
      final BuildContext? anchor = anchorInTarget();
      if (anchor == null) {
        return null;
      }
      final State? state = anchor is StatefulElement ? anchor.state : null;
      final ({RenderBox box, Rect rect})? line =
          state is MarkdownAnchorRectSource
          ? (state as MarkdownAnchorRectSource).anchorRectFor(target.key)
          : null;
      final RenderObject? box = line?.box ?? anchor.findRenderObject();
      return box is RenderBox
          ? _offsetInBlock(target.topBlockId, box, line?.rect)
          : null;
    }

    /// Scrolls [anchor] to the viewport top: `true` once it is there in the
    /// document it was found in, `false` when the jump was disposed,
    /// superseded or lost its anchor, and `null` when the document changed
    /// during the scroll and the anchor, resolved again, needs another pass.
    Future<bool?> showAnchor(BuildContext anchor) async {
      _lockedPlace = null;
      final ({ScrollPosition position, double offset})? start = measureAnchor();
      final double? sentTo = start == null
          ? null
          : _clampToExtents(start.position, start.offset);
      await revealAnchorContext(anchor, anchorKey: target.key);
      if (_isDisposed || _navigationEpoch != navEpoch) {
        return false;
      }
      if (identical(target.document, _document)) {
        if (!_lockNestedAnchorPlace(target)) {
          _syncAnchorReadingPlace(anchor, target);
        }
        if (start != null && sentTo != null) {
          final ScrollPosition position = start.position;
          final String blockId = target.topBlockId;
          _beginHold(
            position,
            offset: start.offset,
            sentTo: sentTo,
            blockIndex: target.topBlockIndex,
            row: _anchorVirtualItem(target)?.itemIndex,
            offsetOf: () {
              final ({ScrollPosition position, double offset})? measured =
                  stillTargeted() && target.topBlockId == blockId
                  ? measureAnchor()
                  : null;
              return identical(measured?.position, position)
                  ? measured?.offset
                  : null;
            },
          );
        }
        return true;
      }
      return stillTargeted() ? null : false;
    }

    /// Shows the anchor once the whole-block context [block] of its
    /// top-level block is in view; the result is [showAnchor]'s.
    Future<bool?> revealThroughBlock(BuildContext block) async {
      await Scrollable.ensureVisible(
        block,
        duration: duration,
        curve: curve,
        alignment: 0.0,
      );
      if (!stillTargeted()) {
        return false;
      }
      final BuildContext? revealedAnchor = anchorInTarget();
      if (revealedAnchor == null) {
        return false;
      }
      return showAnchor(revealedAnchor);
    }

    /// One pass from wherever the viewport is to the anchor of `target`;
    /// the result is [showAnchor]'s.
    Future<bool?> reachAnchor() async {
      final MarkdownRowDescriptor? row = _rowOfPath(target.path);
      if (row != null && anchorInTarget() == null) {
        final bool mounted = await _mountVirtualItem(
          target.path.first,
          target.topBlockIndex,
          row,
          navEpoch,
        );
        if (!mounted || !stillTargeted()) {
          return false;
        }
      }
      final BuildContext? mountedAnchor = anchorInTarget();
      if (mountedAnchor != null) {
        _setReadingPlace(_anchorReadingPlace(target));
        return showAnchor(mountedAnchor);
      }

      int? targetVisibleIdx = _visibleIndexForDocIndex(target.topBlockIndex);
      if (targetVisibleIdx == null) {
        return false;
      }

      final BuildContext? mountedBlock = _wholeBlockContext(target.topBlockId);
      if (mountedBlock != null) {
        return revealThroughBlock(mountedBlock);
      }

      final ScrollPosition? pos = _resolveActiveScrollPosition();
      if (pos == null || !pos.hasContentDimensions) {
        return false;
      }
      if (_visibleDocIndices().isEmpty) {
        return false;
      }

      _BlockSearch search = _BlockSearch(
        visibleCount: _visibleDocIndices().length,
        targetVisibleIdx: targetVisibleIdx,
        regionOf: () => _hostScrollRegion(pos),
        position: pos,
      );
      double nextOffset =
          _startAtBlock(pos, target.path.first, null) ??
          search.initialOffset(0.0);

      const int maxHops = 12;
      for (int hop = 0; hop < maxHops; hop++) {
        pos.jumpTo(nextOffset);
        await WidgetsBinding.instance.endOfFrame;
        if (!stillTargeted() || !pos.hasContentDimensions) {
          return false;
        }
        final int? visibleIdx = _visibleIndexForDocIndex(target.topBlockIndex);
        if (visibleIdx == null) {
          return false;
        }
        final int visibleCount = _visibleDocIndices().length;
        if (!search.steersToward(visibleIdx, visibleCount)) {
          targetVisibleIdx = visibleIdx;
          search = _BlockSearch(
            visibleCount: visibleCount,
            targetVisibleIdx: visibleIdx,
            regionOf: () => _hostScrollRegion(pos),
            position: pos,
          );
        }

        final BuildContext? postJumpAnchor = anchorInTarget();
        if (postJumpAnchor != null) {
          return showAnchor(postJumpAnchor);
        }

        final BuildContext? postJumpBlock = _wholeBlockContext(
          target.topBlockId,
        );
        if (postJumpBlock != null) {
          return revealThroughBlock(postJumpBlock);
        }

        final double? stepped =
            _startAtBlock(pos, target.path.first, null) ??
            search.step(_measureMountedBlocks(pos), 0.0);
        if (stepped == null) {
          break;
        }
        nextOffset = stepped;
      }

      final BuildContext? finalAnchor = anchorInTarget();
      if (finalAnchor == null) {
        return false;
      }
      return showAnchor(finalAnchor);
    }

    final List<DetailsBlockNode> closed = <DetailsBlockNode>[
      ...target.enclosingDetails.where(_isClosedNode),
    ];
    if (closed.isNotEmpty) {
      if (!revealCollapsed) {
        return false;
      }
      for (final DetailsBlockNode d in closed) {
        setDetailsOpen(d.blockId, true);
      }
      await WidgetsBinding.instance.endOfFrame;
      if (!stillTargeted()) {
        return false;
      }
    }

    const int maxPasses = 4;
    for (int pass = 0; pass < maxPasses; pass++) {
      final bool? reached = await reachAnchor();
      if (reached != null) {
        return reached;
      }
    }
    return false;
  }

  /// Id and row position of the split row [target] sits in, or `null` when
  /// its top block is one row.
  ({String itemId, int itemIndex})? _anchorVirtualItem(_AnchorTarget target) {
    final MarkdownRowDescriptor? row = _rowOfPath(target.path);
    if (row == null) {
      return null;
    }
    return (itemId: row.path.last.blockId, itemIndex: row.rowInBlock!);
  }

  /// Target reading place for [target], preserving virtualized list item
  /// identity when the anchor lives inside an item of a virtualized list.
  MarkdownReadingPlace _anchorReadingPlace(_AnchorTarget target) {
    final ({String itemId, int itemIndex})? item = _anchorVirtualItem(target);
    if (item != null) {
      return MarkdownReadingPlace(
        blockIndex: target.topBlockIndex,
        blockId: target.topBlockId,
        itemId: item.itemId,
        itemIndex: item.itemIndex,
      );
    }
    return MarkdownReadingPlace(
      blockIndex: target.topBlockIndex,
      blockId: target.topBlockId,
    );
  }

  /// Refines [readingPlace] after `Scrollable.ensureVisible` finishes on
  /// [anchor] using [_measuredReadingPlaceAt], keeping the target's place when
  /// the viewport clamped above it and scheduling a post-frame sync when the
  /// position is not yet measured.
  void _syncAnchorReadingPlace(BuildContext anchor, _AnchorTarget target) {
    final ScrollPosition? pos =
        (anchor.mounted ? Scrollable.maybeOf(anchor)?.position : null) ??
        _resolveActiveScrollPosition();
    if (pos == null || !pos.hasContentDimensions) {
      return;
    }
    final List<int> visibleIndices = _visibleDocIndices();
    if (visibleIndices.isEmpty) {
      return;
    }
    final List<_MountedBlockMetrics> mounted = _measureMountedBlocks(pos);
    final MarkdownReadingPlace? measured = _measuredReadingPlaceAt(
      pos,
      mounted: mounted,
      visibleIndices: visibleIndices,
    );
    if (measured == null) {
      if (mounted.isNotEmpty) {
        _schedulePostFrameScrollSync();
      }
      return;
    }
    final String? wantItemId = _anchorVirtualItem(target)?.itemId;
    if (measured.blockId == target.topBlockId &&
        (wantItemId == null || measured.itemId == wantItemId)) {
      _setReadingPlace(measured);
    }
  }

  /// On a view that aligns nested blocks, sets and locks the place of the
  /// nested block that ends [target]'s path, measured from its anchor at the
  /// present scroll offset, when that anchor is mounted. [target] is resolved
  /// against the current [document]. Returns whether a nested place was locked.
  bool _lockNestedAnchorPlace(_AnchorTarget target) {
    if (_nestedHosts == null || target.path.length <= 1) {
      return false;
    }
    final int topIndex = target.topBlockIndex;
    final List<MarkdownBlockNode> path = target.path;
    final MarkdownBlockNode top = _document.blocks[topIndex];
    int containerDepth = 1;
    int? itemIndex;
    String? itemId;
    final _SplitRows? split = _splitOf(top);
    if (split != null) {
      final MarkdownRowDescriptor? row = split.rowOfPath(path);
      if (row == null) {
        return false;
      }
      containerDepth = row.path.length;
      itemIndex = row.rowInBlock;
      itemId = row.path.last.blockId;
    }
    if (path.length <= containerDepth) {
      return false;
    }
    final BuildContext? container = _nestedContainerContext(
      top.blockId,
      itemIndex,
    );
    final ScrollPosition? pos = container == null
        ? null
        : Scrollable.maybeOf(container)?.position;
    final ({double topOffset, double height, int depth})? nested =
        _nestedTargetIn(path, containerDepth, itemIndex);
    if (pos == null || nested == null || nested.depth != path.length - 1) {
      return false;
    }
    final double fraction = nested.height > 0.0
        ? ((pos.pixels - nested.topOffset) / nested.height).clamp(0.0, 1.0)
        : 0.0;
    final MarkdownReadingPlace place = MarkdownReadingPlace(
      blockIndex: topIndex,
      blockId: top.blockId,
      offsetFraction: fraction,
      itemId: itemId,
      itemIndex: itemIndex,
      nestedBlockId: path.last.blockId,
    );
    _setReadingPlace(place);
    _lockedPlace = place;
    _lockedPixels = pos.pixels;
    return true;
  }

  /// Scrolls so the split row [row] of the top-level block [top] at
  /// [topIndex] is mounted, and waits for the frame that mounts it.
  Future<bool> _mountVirtualItem(
    MarkdownBlockNode top,
    int topIndex,
    MarkdownRowDescriptor row,
    int navEpoch,
  ) async {
    final ScrollPosition? pos = _resolveActiveScrollPosition();
    if (pos == null || !pos.hasContentDimensions) {
      return false;
    }
    final MarkdownReadingPlace place = MarkdownReadingPlace(
      blockIndex: topIndex,
      blockId: top.blockId,
      itemId: row.path.last.blockId,
      itemIndex: row.rowInBlock,
    );
    final bool reached = await _convergeViewportToPlace(
      pos,
      place,
      Duration.zero,
      Curves.linear,
      navEpoch,
    );
    if (_isDisposed || _navigationEpoch != navEpoch) {
      return false;
    }
    await WidgetsBinding.instance.endOfFrame;
    return reached && !_isDisposed;
  }

  /// Scrolls to the block path containing 1-based normalized source [line],
  /// nested blocks and footnote definitions included.
  ///
  /// When [revealCollapsed] is `true`, every closed `<details>` disclosure
  /// that encloses [line] below its summary is opened with [setDetailsOpen]
  /// before positioning; a line inside a summary leaves its disclosure
  /// closed.
  ///
  /// Returns `true` when [document] contains at least one block and the
  /// target position was reached.
  ///
  /// A line inside an item of a list built item by item (see
  /// [jumpToPlace]) moves to that item, mounting it first when needed.
  ///
  /// The line stays where the scroll put it while content above it changes
  /// height, as [scrollToAnchor] describes.
  ///
  /// The target is the block that held [line] when the call was made. A
  /// [document] that changes while the scroll waits for a frame finds that
  /// block again by its [MarkdownBlockNode.blockId], as [jumpToPlace] does;
  /// once the block has left the document the scroll returns `false`.
  ///
  /// On a view built with `MarkdownRenderOptions.alignNestedBlocks`, the
  /// innermost block that holds [line] is put at the top of the viewport, at
  /// the line's fraction of that block's lines, and [readingPlace] names it.
  Future<bool> scrollToLine(
    int line, {
    Duration duration = const Duration(milliseconds: 220),
    Curve curve = Curves.easeOutCubic,
    bool revealCollapsed = false,
  }) async {
    final MarkdownDocument document = _document;
    if (_isDisposed || document.blocks.isEmpty) {
      return false;
    }
    final int clampedLine = line < 1 ? 1 : line;
    final List<MarkdownBlockNode> path = document.blockPathAtLine(clampedLine);
    if (path.isEmpty) {
      return false;
    }

    if (revealCollapsed) {
      bool openedAny = false;
      for (int i = 0; i < path.length; i++) {
        final MarkdownBlockNode node = path[i];
        if (node is! DetailsBlockNode) {
          continue;
        }
        final bool encloses =
            i < path.length - 1 ||
            clampedLine > _summaryEndLine(document, node);

        if (encloses && !_isNodeOpen(node)) {
          setDetailsOpen(node.blockId, true);
          openedAny = true;
        }
      }
      if (openedAny) {
        final int navEpoch = _navigationEpoch;
        await WidgetsBinding.instance.endOfFrame;
        if (_isDisposed || _navigationEpoch != navEpoch) {
          return false;
        }
      }
    }

    final bool documentChanged = !identical(document, _document);
    if (documentChanged && _indexForBlockId(path.first.blockId) == null) {
      return false;
    }
    final MarkdownBlockNode leaf = path.last;
    final double leafFraction = _lineFractionInSpan(clampedLine, leaf.span);
    final int resolvedLine = document.lineOf(path, leafFraction);
    final MarkdownReadingPlace approach = _placeOfPath(path, resolvedLine);
    if (_nestedHosts == null || path.length <= _rowDepthOf(path)) {
      return jumpToPlace(approach, duration: duration, curve: curve);
    }
    if (!documentChanged) {
      _seedNestedPath(path);
    }
    return jumpToPlace(
      MarkdownReadingPlace(
        blockIndex: approach.blockIndex,
        blockId: approach.blockId,
        offsetFraction: leafFraction,
        itemId: approach.itemId,
        itemIndex: approach.itemIndex,
        nestedBlockId: leaf.blockId,
      ),
      duration: duration,
      curve: curve,
    );
  }

  /// The one owner of where a line lands without nested alignment: the
  /// top-level block of [path] (or its item of a virtualized list, or its
  /// footnote definition's share of the section) at [resolvedLine]'s
  /// fraction of that block's lines.
  MarkdownReadingPlace _placeOfPath(
    List<MarkdownBlockNode> path,
    int resolvedLine,
  ) {
    final MarkdownBlockNode topBlock = path.first;
    final int targetIndex = _indexForBlockId(topBlock.blockId) ?? 0;
    final MarkdownRowDescriptor? row = _rowOfPath(path);
    final double fraction;
    if (row != null) {
      final MarkdownBlockNode rowBlock = path[row.path.length - 1];
      return MarkdownReadingPlace(
        blockIndex: targetIndex,
        blockId: topBlock.blockId,
        offsetFraction: _lineFractionInSpan(resolvedLine, rowBlock.span),
        itemId: rowBlock.blockId,
        itemIndex: row.rowInBlock,
      );
    } else if (topBlock is FootnoteSectionNode &&
        topBlock.definitions.isNotEmpty) {
      final FootnoteDefinitionNode definition =
          path.length >= 2 && path[1] is FootnoteDefinitionNode
          ? path[1] as FootnoteDefinitionNode
          : topBlock.definitions.first;
      final int count = topBlock.definitions.length;
      final int k = math.max(0, topBlock.definitions.indexOf(definition));
      final double definitionFraction = _lineFractionInSpan(
        resolvedLine,
        definition.span,
      );
      fraction = count == 1
          ? definitionFraction
          : ((k + definitionFraction) / count).clamp(0.0, 1.0);
    } else {
      fraction = _lineFractionInSpan(resolvedLine, topBlock.span);
    }
    return MarkdownReadingPlace(
      blockIndex: targetIndex,
      blockId: topBlock.blockId,
      offsetFraction: fraction,
    );
  }

  /// Moves the attached scroll view and [readingPlace] to [place], so that
  /// the mounted block sits at `blockTop + place.offsetFraction * blockHeight`
  /// at the viewport top.
  ///
  /// A block that is not mounted is reached over several frames, stepping by
  /// the extents of the blocks that are. A [document] that changes during
  /// those frames (an edit, a background parse result or a new document)
  /// finds the place's block again by its [MarkdownBlockNode.blockId], so
  /// the move ends on that block wherever it sits in the new document; once
  /// the block has left the document the move stops where it is and returns
  /// `false`.
  ///
  /// The place stays where the move put it while content above it changes
  /// height, as [scrollToAnchor] describes.
  ///
  /// Inside a list that the attached view builds item by item
  /// (`MarkdownRenderOptions.virtualizeContainerItems`), the place names an
  /// item and `offsetFraction` is measured inside it: `itemId` is looked up
  /// first, then `itemIndex`, and a place with neither bins its fraction by
  /// item count. A view that does not virtualise reads an item place as the
  /// fraction `(itemIndex + offsetFraction) / itemCount` of the list.
  ///
  /// A place with [MarkdownReadingPlace.nestedBlockId] puts that nested block
  /// at `nestedTop + offsetFraction * nestedHeight` when the view aligns
  /// nested blocks (`MarkdownRenderOptions.alignNestedBlocks`). Otherwise it
  /// is placed as [scrollToLine] places its line.
  Future<bool> jumpToPlace(
    MarkdownReadingPlace place, {
    Duration duration = Duration.zero,
    Curve curve = Curves.easeOutCubic,
  }) async {
    final List<MarkdownBlockNode> blocks = _document.blocks;
    if (_isDisposed || blocks.isEmpty) {
      return false;
    }
    final int navEpoch = _beginNavigation();

    final MarkdownReadingPlace resolvedPlace = _resolvePlaceWithItems(
      blocks,
      place,
    );
    _setReadingPlace(resolvedPlace);
    if (_visibleDocIndices().isEmpty) {
      return true;
    }

    final ScrollPosition? pos = _resolveActiveScrollPosition();
    if (pos == null || !pos.hasContentDimensions) {
      return !_isDisposed;
    }
    return _convergeViewportToPlace(
      pos,
      resolvedPlace,
      duration,
      curve,
      navEpoch,
    );
  }

  /// The visible block a jump to [place], resolved against the current
  /// document, scrolls to and the fraction of that block to bring to the
  /// viewport top: the place's own block and fraction, or the top of the
  /// first visible block after a hidden one. `null` when no block is visible.
  ({int docIndex, double fraction})? _scrollTargetOf(
    MarkdownReadingPlace place,
  ) {
    if (_visibleIndexForDocIndex(place.blockIndex) != null) {
      return (docIndex: place.blockIndex, fraction: place.offsetFraction);
    }
    final List<int> visible = _visibleDocIndices();
    if (visible.isEmpty) {
      return null;
    }
    for (final int docIndex in visible) {
      if (docIndex >= place.blockIndex) {
        return (docIndex: docIndex, fraction: 0.0);
      }
    }
    return (docIndex: visible.first, fraction: 0.0);
  }

  /// The share of the top-level block [block] above a jump's target: the
  /// row [wantItem] of a block that splits into rows at [fraction] of that
  /// row, or [fraction] of the whole block.
  double _searchFractionOf(
    MarkdownBlockNode block,
    int? wantItem,
    double fraction,
  ) {
    if (wantItem == null) {
      return fraction;
    }
    final int? count =
        _splitOf(block)?.count ??
        splitRowsOf(block, fallbackOptions: _document.options)?.rowCount;
    return count == null
        ? fraction
        : ((wantItem + fraction) / count).clamp(0.0, 1.0);
  }

  /// Plans the move of [pos] to [place], resolved against the current
  /// document, keeping [search] while it [_BlockSearch.steersToward] the
  /// target's visible index among the current visible blocks. `null` when no
  /// block is visible.
  ///
  /// A place with a [MarkdownReadingPlace.nestedBlockId] inside its visible
  /// block plans the path to that nested block, and the line its
  /// [MarkdownReadingPlace.offsetFraction] falls on, so the move can measure
  /// the nested block once its container is mounted; until then the move
  /// steps toward the place [scrollToLine] gives for that line.
  _PlaceJump? _planPlaceJump(
    ScrollPosition pos,
    MarkdownReadingPlace place, {
    _BlockSearch? search,
  }) {
    final ({int docIndex, double fraction})? target = _scrollTargetOf(place);
    if (target == null) {
      return null;
    }
    final int docIndex = target.docIndex;
    final int targetVisibleIdx = _visibleIndexForDocIndex(docIndex)!;
    final int visibleCount = _visibleDocIndices().length;
    final int? wantItem = docIndex == place.blockIndex ? place.itemIndex : null;
    final MarkdownBlockNode targetBlock = _document.blocks[docIndex];
    double fraction = target.fraction;
    List<MarkdownBlockNode>? nestedPath;
    int? nestedLine;
    final String? nestedId = place.nestedBlockId;
    if (nestedId != null && docIndex == place.blockIndex) {
      nestedPath = _nestedPathOf(targetBlock, nestedId);
      if (nestedPath != null) {
        nestedLine = _document.lineOf(nestedPath, place.offsetFraction);
        fraction = _placeOfPath(nestedPath, nestedLine).offsetFraction;
      }
    }
    return _PlaceJump(
      document: _document,
      place: place,
      docIndex: docIndex,
      fraction: fraction,
      wantItem: wantItem,
      searchFraction: _searchFractionOf(targetBlock, wantItem, fraction),
      nestedPath: nestedPath,
      nestedLine: nestedLine,
      search:
          search != null && search.steersToward(targetVisibleIdx, visibleCount)
          ? search
          : _BlockSearch(
              visibleCount: visibleCount,
              targetVisibleIdx: targetVisibleIdx,
              regionOf: () => _hostScrollRegion(pos),
              position: pos,
            ),
    );
  }

  /// [jump] itself while the document is the one it was planned against;
  /// otherwise [jump] planned again against the current document, with its
  /// place found by the place's [MarkdownReadingPlace.blockId], or `null`
  /// when that block has left the document.
  _PlaceJump? _currentPlaceJump(ScrollPosition pos, _PlaceJump jump) {
    if (identical(jump.document, _document)) {
      return jump;
    }
    final String? id = jump.place.blockId;
    if (id == null || _indexForBlockId(id) == null) {
      return null;
    }
    return _planPlaceJump(
      pos,
      _resolvePlaceWithItems(_document.blocks, jump.place),
      search: jump.search,
    );
  }

  // ---- find and highlights -----------------------------------------------

  /// Monotonically increasing revision counter that increments whenever the
  /// find text searched by [find] changes independently of [document], for
  /// example when an attached view's builder configuration changes which
  /// graphics are drawn.
  ///
  /// Callers holding [MarkdownTextMatch] results from [find] should re-run
  /// [find] when this listenable notifies. Allocated lazily on first read.
  ValueListenable<int> get findTextRevision =>
      _findTextRevisionNotifier ??= ValueNotifier<int>(_findRevision);

  /// Returns the find text of the top-level block with [blockId] in
  /// [document], or `null` when no top-level block has that id.
  ///
  /// [MarkdownTextMatch.start] and [MarkdownTextMatch.end] returned by [find]
  /// are UTF-16 code unit offsets into this string.
  String? findTextOf(String blockId) {
    final int? index = _indexForBlockId(blockId);
    if (index == null) {
      return null;
    }
    return _findTextFor(_document.blocks[index]).text;
  }

  MarkdownFindText _findTextForRendered(MarkdownRenderedText rendered) =>
      buildFindText(rendered, _findDrawing);

  MarkdownFindText _findTextFor(MarkdownBlockNode block) =>
      _findTextForRendered(_document.renderedTextOf(block));

  void _recordFindDrawing(MarkdownFindDrawing drawing) {
    if (_isDisposed || _findDrawing == drawing) {
      return;
    }
    _findDrawing = drawing;
    _findRevision++;
    clearHighlights();
    _publishFindTextRevision();
  }

  void _publishFindTextRevision() {
    final ValueNotifier<int>? notifier = _findTextRevisionNotifier;
    if (notifier == null || notifier.value == _findRevision) {
      return;
    }
    final SchedulerBinding? binding = _safeSchedulerBinding();
    if (binding != null) {
      final SchedulerPhase phase = binding.schedulerPhase;
      if (phase == SchedulerPhase.persistentCallbacks ||
          phase == SchedulerPhase.midFrameMicrotasks) {
        binding.addPostFrameCallback((Duration _) {
          if (!_isDisposed && notifier.value != _findRevision) {
            notifier.value = _findRevision;
          }
        });
        return;
      }
    }
    notifier.value = _findRevision;
  }

  /// Finds [pattern] in the find text ([findTextOf]) of every top-level block
  /// of [document], mounted or not and including the content of closed
  /// `<details>`, in document order.
  ///
  /// Each block's find text starts from `document.renderedTextOf(block).text`
  /// (so soft breaks are spaces, alert titles are included, and list markers
  /// are omitted), drops image and `<picture>` alt text regardless of image
  /// builder configuration, omits raw `<q>` quotation marks without adding an
  /// edge, and drops raw source text for inline math, display math, and
  /// Mermaid fences drawn by the built-in renderers (falling back to rendered
  /// source text when the corresponding built-in renderer is disabled or a
  /// custom math or diagram builder is configured).
  ///
  /// Matches never cross the boundary edges of `<kbd>` keycaps, images,
  /// formulas, or diagrams, never span two top-level blocks, and skip
  /// zero-length matches. Returned [MarkdownTextMatch] offsets are UTF-16
  /// offsets into [findTextOf]. A [String] pattern matches literally and
  /// case-sensitively; use a [RegExp] with `caseSensitive: false` to ignore
  /// case. Frontmatter is searched only while [showFrontmatter] is `true`.
  ///
  /// When a controller is attached to multiple views with different builder
  /// configurations, [find] follows the last recorded drawing choice. Sets no
  /// highlights; pass the result to [setHighlights] to paint it.
  List<MarkdownTextMatch> find(Pattern pattern) {
    final List<MarkdownTextMatch> out = <MarkdownTextMatch>[];
    for (final MarkdownBlockNode block in _document.blocks) {
      if (block is FrontmatterNode && !_showFrontmatter) {
        continue;
      }
      final MarkdownFindText findText = _findTextFor(block);
      final String text = findText.text;
      if (text.isEmpty) {
        continue;
      }
      for (final Match m in pattern.allMatches(text)) {
        if (m.end > m.start &&
            !findText.hasEdgeStrictlyInside(m.start, m.end)) {
          out.add(
            MarkdownTextMatch(
              blockId: block.blockId,
              start: m.start,
              end: m.end,
            ),
          );
        }
      }
    }
    return out;
  }

  /// The matches painted behind the text of mounted blocks, starting at
  /// [MarkdownHighlights.none].
  ///
  /// Changes through [setHighlights], [clearHighlights], when
  /// [updateDocument] removes the matches of an edited block, and when an
  /// attached view's drawing choice changes [findTextRevision]. Reading this
  /// getter allocates the notifier; a controller that never highlights
  /// allocates nothing.
  ValueListenable<MarkdownHighlights> get highlights => _highlightsNotifier ??=
      ValueNotifier<MarkdownHighlights>(_highlightState);

  /// Replaces the highlighted matches with [matches] and marks [current].
  ///
  /// Matches that do not lie inside the find text ([findTextOf]) of a block of
  /// [document] are dropped, and [current] is dropped unless it is one of the
  /// remaining matches. The highlights are painted on mounted blocks and on
  /// blocks that mount later.
  ///
  /// Matches are painted in every text leaf the view draws for the block,
  /// including the text inside keycaps, abbreviation labels an `abbrBuilder`
  /// wraps and inline math chips. Text a builder draws is painted where it
  /// draws engine text leaves (`MarkdownRichText`) whose text places in the
  /// block's rendered text. A block whose text leaves cannot be placed in its
  /// rendered text unambiguously is not painted.
  void setHighlights(
    Iterable<MarkdownTextMatch> matches, {
    MarkdownTextMatch? current,
  }) {
    if (_isDisposed) {
      return;
    }
    final Map<String, List<MarkdownTextMatch>> byBlock =
        <String, List<MarkdownTextMatch>>{};
    final Map<String, Object?> identity = <String, Object?>{};
    final Map<String, String> texts = <String, String>{};
    final Map<String, int> order = <String, int>{};
    final List<MarkdownTextMatch> kept = <MarkdownTextMatch>[];
    for (final MarkdownTextMatch m in matches) {
      final int? index = _indexForBlockId(m.blockId);
      if (index == null) {
        continue;
      }
      final MarkdownBlockNode block = _document.blocks[index];
      final String text = texts[m.blockId] ??= _findTextFor(block).text;
      if (m.start < 0 || m.end <= m.start || m.end > text.length) {
        continue;
      }
      identity[m.blockId] = block.contentIdentity;
      order[m.blockId] = index;
      byBlock.putIfAbsent(m.blockId, () => <MarkdownTextMatch>[]).add(m);
      kept.add(m);
    }
    kept.sort((MarkdownTextMatch a, MarkdownTextMatch b) {
      final int byIndex = order[a.blockId]!.compareTo(order[b.blockId]!);
      return byIndex != 0 ? byIndex : a.start.compareTo(b.start);
    });
    for (final List<MarkdownTextMatch> list in byBlock.values) {
      list.sort(
        (MarkdownTextMatch a, MarkdownTextMatch b) => a.start - b.start,
      );
    }
    final MarkdownTextMatch? effectiveCurrent =
        current != null && kept.contains(current) ? current : null;
    _installHighlights(
      byBlock,
      identity,
      MarkdownHighlights(
        matches: List<MarkdownTextMatch>.unmodifiable(kept),
        current: effectiveCurrent,
      ),
    );
  }

  /// Removes every highlight.
  void clearHighlights() {
    if (_isDisposed || _matchesByBlock == null) {
      return;
    }
    _installHighlights(null, null, MarkdownHighlights.none);
  }

  /// Stores [byBlock] as the matches per block and applies again only the
  /// blocks whose painting changes: a block that gained or lost matches or
  /// whose match list differs, and the blocks of the old and the new current
  /// match when the current match changes.
  void _installHighlights(
    Map<String, List<MarkdownTextMatch>>? byBlock,
    Map<String, Object?>? identity,
    MarkdownHighlights next,
  ) {
    final Map<String, List<MarkdownTextMatch>>? stored = _matchesByBlock;
    final Set<String> affected = <String>{};
    if (stored != null) {
      for (final MapEntry<String, List<MarkdownTextMatch>> entry
          in stored.entries) {
        if (!listEquals(entry.value, byBlock?[entry.key])) {
          affected.add(entry.key);
        }
      }
    }
    if (byBlock != null) {
      for (final String id in byBlock.keys) {
        if (stored == null || !stored.containsKey(id)) {
          affected.add(id);
        }
      }
    }
    final MarkdownTextMatch? oldCurrent = _highlightState.current;
    final MarkdownTextMatch? newCurrent = next.current;
    if (oldCurrent != newCurrent) {
      if (oldCurrent != null) {
        affected.add(oldCurrent.blockId);
      }
      if (newCurrent != null) {
        affected.add(newCurrent.blockId);
      }
    }
    final bool hasAny = byBlock != null && byBlock.isNotEmpty;
    _matchesByBlock = hasAny ? byBlock : null;
    _highlightIdentity = hasAny ? identity : null;
    _highlightRevision = hasAny ? _findRevision : 0;
    _publishHighlights(next);
    affected.forEach(_queueHighlight);
  }

  void _publishHighlights(MarkdownHighlights next) {
    if (next == _highlightState) {
      return;
    }
    _highlightState = next;
    final ValueNotifier<MarkdownHighlights>? notifier = _highlightsNotifier;
    if (notifier == null) {
      return;
    }
    final SchedulerBinding? binding = _safeSchedulerBinding();
    if (binding != null) {
      final SchedulerPhase phase = binding.schedulerPhase;
      if (phase == SchedulerPhase.persistentCallbacks ||
          phase == SchedulerPhase.midFrameMicrotasks) {
        binding.addPostFrameCallback((Duration _) {
          if (!_isDisposed) {
            notifier.value = _highlightState;
          }
        });
        return;
      }
    }
    notifier.value = next;
  }

  /// Drops the matches of blocks that left [document] or whose content
  /// identity changed, and applies those blocks again.
  ///
  /// A block's rendered text is a function of its content and of the
  /// document's options; an option change reparses every block, so an
  /// unchanged content identity means unchanged rendered text. The blocks
  /// that keep their matches need nothing: their match lists are unchanged,
  /// the current match stays or was in a dropped block, a leaf whose span
  /// changes reports it through [MarkdownTextLeaf.onHighlightDropped], and a
  /// block that mounts applies its matches when it registers.
  void _pruneHighlights() {
    final Map<String, List<MarkdownTextMatch>>? byBlock = _matchesByBlock;
    if (byBlock == null) {
      return;
    }
    final Map<String, Object?> identity = _highlightIdentity!;
    final Set<String> dropped = <String>{};
    for (final String id in byBlock.keys) {
      final int? index = _indexForBlockId(id);
      final MarkdownBlockNode? block = index == null
          ? null
          : _document.blocks[index];
      if (block == null ||
          !identical(block.contentIdentity, identity[id]) ||
          _highlightRevision != _findRevision) {
        dropped.add(id);
      }
    }
    if (dropped.isNotEmpty) {
      for (final String id in dropped) {
        byBlock.remove(id);
        identity.remove(id);
      }
      final MarkdownHighlights previous = _highlightState;
      final MarkdownTextMatch? current =
          previous.current != null &&
              !dropped.contains(previous.current!.blockId)
          ? previous.current
          : null;
      final List<MarkdownTextMatch> remaining = <MarkdownTextMatch>[
        for (final MarkdownTextMatch m in previous.matches)
          if (!dropped.contains(m.blockId)) m,
      ];
      if (byBlock.isEmpty) {
        _matchesByBlock = null;
        _highlightIdentity = null;
      }
      _publishHighlights(
        remaining.isEmpty
            ? MarkdownHighlights.none
            : MarkdownHighlights(
                matches: List<MarkdownTextMatch>.unmodifiable(remaining),
                current: current,
              ),
      );
    }
    dropped.forEach(_queueHighlight);
  }

  /// Applies the highlights of [blockId] to its mounted leaves: at once when
  /// no frame is being built, otherwise (or when [afterNextFrame] is set,
  /// because the block is about to rebuild) after the frame.
  void _queueHighlight(String blockId, {bool afterNextFrame = false}) {
    final SchedulerBinding? binding = _safeSchedulerBinding();
    if (binding != null) {
      final SchedulerPhase phase = binding.schedulerPhase;
      if (afterNextFrame ||
          phase == SchedulerPhase.persistentCallbacks ||
          phase == SchedulerPhase.midFrameMicrotasks) {
        final Set<String> pending = _pendingHighlightBlocks ??= <String>{};
        final bool wasEmpty = pending.isEmpty;
        pending.add(blockId);
        if (wasEmpty) {
          binding.addPostFrameCallback((Duration _) {
            final Set<String>? ids = _pendingHighlightBlocks;
            _pendingHighlightBlocks = null;
            if (ids == null || _isDisposed) {
              return;
            }
            ids.forEach(_applyHighlight);
          });
          if (afterNextFrame) {
            binding.scheduleFrame();
          }
        }
        return;
      }
    }
    _applyHighlight(blockId);
  }

  /// The find targets under [host], a block host: its mounted content
  /// leaves in tree order, each with the targets its inline widgets draw.
  ///
  /// The element child k of a content leaf draws the leaf's k-th placeholder
  /// ([MarkdownTextLeaf.leafPlaceholders]), and [atomKindOfPlaceholder] of
  /// that child is the slot's kind. A leaf whose element children do not
  /// number its placeholders (a run built outside the engine's inline
  /// builders, whose every U+FFFC stands for one) gets one empty
  /// [AtomKind.none] slot per placeholder and no nested targets. A leaf that
  /// is not a content leaf is skipped with its subtree.
  List<_LeafTarget> _findTargetsOf(BuildContext host) {
    void visit(Element element, List<_LeafTarget> into) {
      if (element is RenderObjectElement) {
        final RenderObject renderObject = element.renderObject;
        if (renderObject is MarkdownTextLeaf) {
          final MarkdownTextLeaf leaf = renderObject as MarkdownTextLeaf;
          if (leaf.isContentLeaf) {
            into.add(_leafTargetOf(element, leaf, visit));
          }
          return;
        }
      }
      element.visitChildren((Element child) => visit(child, into));
    }

    final List<_LeafTarget> targets = <_LeafTarget>[];
    (host as Element).visitChildren((Element child) => visit(child, targets));
    return targets;
  }

  /// The target of [leaf], drawn by [element], with the slots of its
  /// placeholders filled by [visit] over the element's children.
  _LeafTarget _leafTargetOf(
    Element element,
    MarkdownTextLeaf leaf,
    void Function(Element element, List<_LeafTarget> into) visit,
  ) {
    final String text = leaf.leafText;
    final List<int> placeholders = leaf.leafPlaceholders;
    if (placeholders.isEmpty) {
      return _LeafTarget(leaf, text, placeholders, const <_TargetSlot>[]);
    }
    final List<Element> children = <Element>[];
    element.visitChildren(children.add);
    if (children.length != placeholders.length) {
      return _LeafTarget(
        leaf,
        text,
        placeholders,
        List<_TargetSlot>.filled(placeholders.length, (
          kind: AtomKind.none,
          targets: const <_LeafTarget>[],
        )),
      );
    }
    final List<_TargetSlot> slots = <_TargetSlot>[];
    for (final Element child in children) {
      final List<_LeafTarget> nested = <_LeafTarget>[];
      visit(child, nested);
      slots.add((kind: atomKindOfPlaceholder(child), targets: nested));
    }
    return _LeafTarget(leaf, text, placeholders, slots);
  }

  int _debugHighlightApplications = 0;
  int _debugSurfaceResolutions = 0;

  /// Number of times highlights were applied to a mounted block.
  @visibleForTesting
  int get debugHighlightApplications => _debugHighlightApplications;

  /// Whether any highlight state, or the [highlights] notifier, is allocated.
  @visibleForTesting
  bool get debugHighlightStateAllocated =>
      _highlightsNotifier != null ||
      _matchesByBlock != null ||
      _highlightIdentity != null ||
      _pendingHighlightBlocks != null;

  void _applyHighlight(String blockId) {
    if (_isDisposed) {
      return;
    }
    final BuildContext? context = _activeContext(_blockContexts, blockId);
    if (context == null) {
      return;
    }
    _debugHighlightApplications++;
    final int? index = _indexForBlockId(blockId);
    final MarkdownBlockNode? block = index == null
        ? null
        : _document.blocks[index];
    final List<MarkdownTextMatch>? matches = _matchesByBlock?[blockId];
    final MarkdownRenderedText? rendered = block == null
        ? null
        : _document.renderedTextOf(block);
    final List<_LeafGroup> groups = _targetGroupsOf(blockId, block, rendered);
    if (groups.isEmpty) {
      return;
    }
    final MarkdownFindText? findText = rendered == null || matches == null
        ? null
        : _findTextForRendered(rendered);
    final Widget host = (context as Element).widget;
    final MarkdownThemeData theme = switch (host) {
      MarkdownTopLevelBlockWidget() => host.renderContext.theme,
      MarkdownContainerItemWidget() => host.renderContext.theme,
      _ => MarkdownTheme.of(context),
    };
    final Color page = theme.effectivePageBackground;
    final MarkdownFindPass pass = MarkdownFindPass();
    final MarkdownTextMatch? current = _highlightState.current;
    for (final _LeafGroup group in groups) {
      final List<PlacedPiece?>? placements = matches == null
          ? null
          : group.placements;
      if (placements == null || findText == null) {
        for (final MarkdownTextLeaf leaf in group.leaves) {
          leaf.clearHighlightRanges();
          leaf.onHighlightDropped = null;
        }
        continue;
      }
      RenderObject? host;
      for (int i = 0; i < group.leaves.length; i++) {
        final List<(int, int)> normal = <(int, int)>[];
        final List<(int, int)> marked = <(int, int)>[];
        final PlacedPiece? placed = placements[i];
        if (placed != null) {
          for (final MarkdownTextMatch m in matches!) {
            final List<(int, int)> target = m == current ? marked : normal;
            findText.forEachTextRenderedRange(m.start, m.end, (
              int rStart,
              int rEnd,
            ) {
              target.addAll(placed.toLeafRanges(rStart, rEnd));
            });
          }
        }
        final MarkdownTextLeaf leaf = group.leaves[i];
        if (normal.isEmpty && marked.isEmpty) {
          leaf.clearHighlightRanges();
          leaf.onHighlightDropped = null;
          continue;
        }
        leaf.onHighlightDropped = () => _queueHighlight(blockId);
        leaf.setHighlightRanges(
          <(int, int)>[...normal, ...marked],
          normal.length,
          MarkdownFindPaint(
            match: theme.findMatchColor,
            current: theme.currentFindMatchColor,
            surface: resolveMarkdownSurface(
              leaf.leafBox,
              stopAt: host ??= group.hostContext.findRenderObject()!,
              page: page,
              pass: pass,
            ),
          ),
        );
      }
    }
    _debugSurfaceResolutions += pass.resolutions;
  }

  /// The mounted find targets of block [blockId], grouped by the stretch of
  /// the block's rendered text, [rendered], that each group sits in.
  ///
  /// A block built as one widget is a single group over the whole rendered
  /// text, with the block's host as its row host. A block split into rows is
  /// a group for each mounted row, with the row's host as its row host, over
  /// the range the rendered-text walk recorded for the blocks the row builds
  /// ([renderedBlockRangesOf], read by block id): from the start of the first
  /// of them with a range to the end of the last. A row none of whose blocks
  /// has a range draws no text, and its group has no placements, as has a
  /// group whose targets cannot be placed. Rows that are not mounted cost
  /// nothing.
  List<_LeafGroup> _targetGroupsOf(
    String blockId,
    MarkdownBlockNode? block,
    MarkdownRenderedText? rendered,
  ) {
    final List<BuildContext>? contexts = _blockContexts[blockId];
    final Map<BuildContext, ({String itemId, int itemIndex})>? itemOf =
        _itemOfContext;
    if (contexts == null || contexts.isEmpty) {
      return const <_LeafGroup>[];
    }
    final _SplitRows? split = block == null ? null : _splitOf(block);
    if (itemOf == null ||
        split == null ||
        rendered == null ||
        !contexts.any(itemOf.containsKey)) {
      final BuildContext? context = _activeContext(_blockContexts, blockId);
      if (context == null) {
        return const <_LeafGroup>[];
      }
      final _LeafGroup? group = _leafGroupOf(
        context,
        rendered,
        0,
        rendered?.text.length ?? 0,
      );
      return group == null ? const <_LeafGroup>[] : <_LeafGroup>[group];
    }
    final List<({MarkdownRowDescriptor row, BuildContext context})> mounted =
        <({MarkdownRowDescriptor row, BuildContext context})>[];
    final Map<String, (int, int)?> ranges = <String, (int, int)?>{};
    for (final BuildContext c in contexts) {
      final int? itemIndex = c.mounted ? itemOf[c]?.itemIndex : null;
      if (itemIndex == null || itemIndex >= split.count) {
        continue;
      }
      final MarkdownRowDescriptor row = split.rowAt(itemIndex);
      mounted.add((row: row, context: c));
      for (final MarkdownBlockNode b in row.blocks) {
        ranges[b.blockId] = null;
      }
    }
    int unread = ranges.length;
    for (final RenderedBlockRange range in renderedBlockRangesOf(rendered)) {
      if (unread == 0) {
        break;
      }
      final String id = range.node.blockId;
      if (ranges.containsKey(id) && ranges[id] == null) {
        ranges[id] = (range.start, range.end);
        unread--;
      }
    }
    final List<_LeafGroup> groups = <_LeafGroup>[];
    for (final ({MarkdownRowDescriptor row, BuildContext context}) entry
        in mounted) {
      int from = -1;
      int to = -1;
      for (final MarkdownBlockNode b in entry.row.blocks) {
        final (int, int)? range = ranges[b.blockId];
        if (range != null) {
          if (from < 0) {
            from = range.$1;
          }
          to = range.$2;
        }
      }
      final _LeafGroup? group = from < 0
          ? _leafGroupOf(entry.context, null, 0, 0)
          : _leafGroupOf(entry.context, rendered, from, to);
      if (group != null) {
        groups.add(group);
      }
    }
    return groups;
  }

  /// The group of the find targets under [host] over `[from, to)` of
  /// [rendered], placed there with the block's recorded atoms, or `null`
  /// when [host] draws no content leaf.
  ///
  /// The group has no placements when [rendered] is `null` or its targets do
  /// not place; a nested level that does not place leaves only its own
  /// leaves without a placement.
  _LeafGroup? _leafGroupOf(
    BuildContext host,
    MarkdownRenderedText? rendered,
    int from,
    int to,
  ) {
    final List<_LeafTarget> targets = _findTargetsOf(host);
    if (targets.isEmpty) {
      return null;
    }
    final List<PlacedPiece?>? top = rendered == null
        ? null
        : placeNestedPieces(
            rendered.text,
            from,
            to,
            <LeafPiece>[for (final _LeafTarget t in targets) t.piece],
            const <GraphicAnchor>[],
            atoms: renderedAtomsOf(rendered),
          );
    final List<MarkdownTextLeaf> leaves = <MarkdownTextLeaf>[];
    final List<PlacedPiece?>? placements = top == null
        ? null
        : <PlacedPiece?>[];
    void flatten(List<_LeafTarget> level, List<PlacedPiece?>? placedLevel) {
      for (int i = 0; i < level.length; i++) {
        final _LeafTarget target = level[i];
        final PlacedPiece? placed = placedLevel?[i];
        leaves.add(target.leaf);
        placements?.add(placed);
        for (int k = 0; k < target.slots.length; k++) {
          flatten(target.slots[k].targets, placed?.perPlaceholder[k]);
        }
      }
    }

    flatten(targets, top);
    return _LeafGroup(leaves, placements, from, to, host);
  }

  /// Id of the block of the row [path] passes through: the split row the
  /// attached host builds, or, with no such host, the child of a top block
  /// that may split into rows; `null` when [path]'s top block has no rows.
  String? _rowIdOfPath(List<MarkdownBlockNode> path) {
    if (path.length < 2) {
      return null;
    }
    final MarkdownRowDescriptor? row =
        _rowOfPath(path) ?? _hostFreeRowsOf(path.first)?.rowOfPath(path);
    if (row != null) {
      return row.path.last.blockId;
    }
    return rowChildrenOf(path.first, fallbackOptions: _document.options) == null
        ? null
        : path[1].blockId;
  }

  /// Brings [match] into view: opens the closed `<details>` that hide its
  /// text (never the one whose summary holds it), scrolls its block to the
  /// top of the viewport and then shows the match's rectangle.
  ///
  /// The match stays where the scroll put it while content above it changes
  /// height, as [scrollToAnchor] describes.
  ///
  /// Does not change [highlights] and does not reveal anything for
  /// [scrollToAnchor]. The result tells how far the reveal got; see
  /// [MarkdownRevealResult].
  ///
  /// A [document] that changes while the reveal waits for a frame finds the
  /// match's block again by its id. The match's range belongs to the
  /// content it was found in, so the reveal ends with
  /// [MarkdownRevealResult.notFound] once that block has left the document
  /// or its content has changed. A navigation ([scrollToAnchor],
  /// [jumpToPlace], [scrollToLine]) started while the reveal runs, its first
  /// frame included, ends it with [MarkdownRevealResult.cancelled].
  Future<MarkdownRevealResult> revealMatch(
    MarkdownTextMatch match, {
    Duration duration = const Duration(milliseconds: 220),
    Curve curve = Curves.easeOutCubic,
  }) async {
    if (_isDisposed) {
      return MarkdownRevealResult.cancelled;
    }
    final int? index = _indexForBlockId(match.blockId);
    if (index == null) {
      return MarkdownRevealResult.notFound;
    }
    MarkdownBlockNode block = _document.blocks[index];
    MarkdownRenderedText rendered = _document.renderedTextOf(block);
    MarkdownFindText findText = _findTextForRendered(rendered);
    if (match.start < 0 ||
        match.end <= match.start ||
        match.end > findText.text.length) {
      return MarkdownRevealResult.notFound;
    }
    List<MarkdownBlockNode> path = rendered.blockPathAt(
      findText.toRendered(match.start),
    );
    for (int i = 0; i + 1 < path.length; i++) {
      final MarkdownBlockNode node = path[i];
      if (node is DetailsBlockNode && !isDetailsOpen(node.blockId)) {
        setDetailsOpen(node.blockId, true);
      }
    }
    final int initialRevision = _findRevision;
    MarkdownDocument located = _document;
    int blockIndex = index;

    /// Finds the match's block again after a change of document: by its
    /// id, and only while it has the content and find revision the match's
    /// range was taken from.
    bool relocate() {
      if (_findRevision != initialRevision) {
        return false;
      }
      if (identical(located, _document)) {
        return true;
      }
      final int? now = _indexForBlockId(match.blockId);
      if (now == null ||
          !identical(
            _document.blocks[now].contentIdentity,
            block.contentIdentity,
          )) {
        return false;
      }
      located = _document;
      blockIndex = now;
      block = _document.blocks[now];
      rendered = _document.renderedTextOf(block);
      findText = _findTextForRendered(rendered);
      path = rendered.blockPathAt(findText.toRendered(match.start));
      return true;
    }

    final int openedEpoch = _navigationEpoch;
    await SchedulerBinding.instance.endOfFrame;
    if (_isDisposed || openedEpoch != _navigationEpoch) {
      return MarkdownRevealResult.cancelled;
    }
    if (!relocate()) {
      return MarkdownRevealResult.notFound;
    }
    final Future<bool> jump = jumpToPlace(
      MarkdownReadingPlace(
        blockIndex: blockIndex,
        blockId: match.blockId,
        itemId: _rowIdOfPath(path),
      ),
    );
    final int epoch = _navigationEpoch;
    await jump;
    await SchedulerBinding.instance.endOfFrame;
    if (_isDisposed || epoch != _navigationEpoch) {
      return MarkdownRevealResult.cancelled;
    }
    if (!relocate()) {
      return MarkdownRevealResult.notFound;
    }
    final BuildContext? context = _activeContext(_blockContexts, match.blockId);
    if (context == null) {
      return MarkdownRevealResult.blockReached;
    }

    /// The leaf that draws the match and the match's rectangle in it.
    ({MarkdownTextLeaf leaf, Rect rect})? shownMatch() {
      for (final _LeafGroup group in _targetGroupsOf(
        match.blockId,
        block,
        rendered,
      )) {
        final List<PlacedPiece?>? placements = group.placements;
        if (placements == null) {
          continue;
        }
        ({MarkdownTextLeaf leaf, Rect rect})? shown;
        findText.forEachTextRenderedRange(match.start, match.end, (
          int rStart,
          int rEnd,
        ) {
          if (shown != null) {
            return;
          }
          for (int i = 0; i < group.leaves.length; i++) {
            final List<(int, int)> ranges =
                placements[i]?.toLeafRanges(rStart, rEnd) ??
                const <(int, int)>[];
            if (ranges.isEmpty) {
              continue;
            }
            final Rect? rect = group.leaves[i].textRangeRect(
              ranges.first.$1,
              ranges.first.$2,
            );
            if (rect != null) {
              shown = (leaf: group.leaves[i], rect: rect);
              return;
            }
          }
        });
        if (shown != null) {
          return shown;
        }
      }
      return null;
    }

    final ({MarkdownTextLeaf leaf, Rect rect})? shown = shownMatch();
    if (shown == null) {
      return MarkdownRevealResult.blockReached;
    }
    final ({ScrollPosition position, double offset})? start = _offsetInBlock(
      match.blockId,
      shown.leaf.leafBox,
      shown.rect,
    );
    final double? sentTo = start == null
        ? null
        : _offsetShowing(
            start.position,
            RenderAbstractViewport.of(context.findRenderObject()),
            shown.leaf.leafBox,
            shown.rect,
          );
    shown.leaf.leafBox.showOnScreen(
      rect: shown.rect,
      duration: duration,
      curve: curve,
    );
    if (start != null && sentTo != null) {
      final ScrollPosition position = start.position;
      final ValueNotifier<bool> scrolling = position.isScrollingNotifier;
      void holdMatch() {
        if (scrolling.value) {
          return;
        }
        scrolling.removeListener(holdMatch);
        if (_isDisposed || epoch != _navigationEpoch || !relocate()) {
          return;
        }
        _beginHold(
          position,
          offset: start.offset,
          sentTo: sentTo,
          blockIndex: blockIndex,
          row: _rowOfPath(path)?.rowInBlock,
          offsetOf: () {
            final ({MarkdownTextLeaf leaf, Rect rect})? shown = relocate()
                ? shownMatch()
                : null;
            final ({ScrollPosition position, double offset})? measured =
                shown == null
                ? null
                : _offsetInBlock(match.blockId, shown.leaf.leafBox, shown.rect);
            return identical(measured?.position, position)
                ? measured?.offset
                : null;
          },
        );
      }

      scrolling.addListener(holdMatch);
      holdMatch();
    }
    return MarkdownRevealResult.matchShown;
  }

  /// Moves [pos] to [place], resolved against the current document, over as
  /// many frames as the target block needs to mount.
  ///
  /// For a place planned with a nested path (see [_planPlaceJump]), the hop
  /// that finds the place's block, or its item, measures the deepest mounted
  /// block of the path below it instead: the nested block at the place's own
  /// fraction, or a built ancestor standing in at the nested line's fraction
  /// of its lines.
  ///
  /// A document that changes during one of those frames plans the move again
  /// for the place's block, found by its [MarkdownReadingPlace.blockId]; the
  /// move is abandoned, returning `false`, once that block has left the
  /// document.
  Future<bool> _convergeViewportToPlace(
    ScrollPosition pos,
    MarkdownReadingPlace place,
    Duration duration,
    Curve curve,
    int navEpoch,
  ) async {
    final _PlaceJump? planned = _planPlaceJump(pos, place);
    if (planned == null) {
      return !_isDisposed;
    }
    _PlaceJump jump = planned;

    /// Whether the move may go on after an await, planning it again into
    /// `jump` when the document changed.
    bool stillTargeted() {
      if (_isDisposed ||
          _navigationEpoch != navEpoch ||
          !pos.hasContentDimensions) {
        return false;
      }
      final _PlaceJump? current = _currentPlaceJump(pos, jump);
      if (current == null) {
        return false;
      }
      jump = current;
      return true;
    }

    /// Ends the move that was sent to [sentTo] for the place at [offset],
    /// measured by the nested block at [nestedDepth].
    bool finish(double offset, double sentTo, int? nestedDepth) {
      if (!_isDisposed && _navigationEpoch == navEpoch) {
        _setReadingPlace(jump.place);
        _lockedPlace = jump.place;
        _lockedPixels = pos.pixels;
        if (_visibleBlocksListenable != null) {
          _scheduleVisibleRecompute();
        }
        _beginHold(
          pos,
          offset: offset,
          sentTo: sentTo,
          blockIndex: jump.docIndex,
          row: jump.wantItem,
          offsetOf: () {
            if (!stillTargeted()) {
              return null;
            }
            final ({double? offset, double? itemHop, int? nestedDepth}) now =
                _measurePlace(pos, jump, _measureMountedBlocks(pos));
            // An ancestor that stands in for the nested block is measured
            // elsewhere without anything having moved.
            return now.nestedDepth == nestedDepth ? now.offset : null;
          },
        );
      }
      return !_isDisposed;
    }

    const int maxHops = 16;
    bool verified = false;
    for (int hop = 0; hop < maxHops; hop++) {
      if (!stillTargeted()) {
        return false;
      }
      final List<_MountedBlockMetrics> mounted = _measureMountedBlocks(pos);
      final ({double? offset, double? itemHop, int? nestedDepth}) measured =
          _measurePlace(pos, jump, mounted);
      final double? raw = measured.offset;
      final double? start = raw == null
          ? _startAtBlock(pos, _document.blocks[jump.docIndex], jump.wantItem)
          : null;
      final double? itemHop = start ?? measured.itemHop;
      if (itemHop != null) {
        pos.jumpTo(itemHop);
        await WidgetsBinding.instance.endOfFrame;
        continue;
      }
      if (raw != null) {
        final double clamped = _clampToExtents(pos, raw);
        if ((clamped - pos.pixels).abs() <= 0.5) {
          if (clamped != pos.pixels) {
            pos.jumpTo(clamped);
          }
          return finish(raw, clamped, measured.nestedDepth);
        }
        if (duration == Duration.zero) {
          pos.jumpTo(clamped);
          if (hop == 0 || verified) {
            return finish(raw, clamped, measured.nestedDepth);
          }
          verified = true;
          await WidgetsBinding.instance.endOfFrame;
          continue;
        }
        final MarkdownDocument animatedIn = _document;
        await pos.animateTo(clamped, duration: duration, curve: curve);
        if (identical(animatedIn, _document)) {
          return finish(raw, clamped, measured.nestedDepth);
        }
        continue;
      }

      final double? nextOffset = hop == 0
          ? jump.search.initialOffset(jump.searchFraction)
          : jump.search.step(mounted, jump.searchFraction);

      if (nextOffset == null) {
        break;
      }
      pos.jumpTo(nextOffset);
      await WidgetsBinding.instance.endOfFrame;
    }
    if (!_isDisposed && _navigationEpoch == navEpoch) {
      final _PlaceJump? current = _currentPlaceJump(pos, jump);
      if (current == null) {
        return false;
      }
      _setReadingPlace(current.place);
    }
    return !_isDisposed;
  }

  /// Where the target of [jump] is among the [mounted] blocks of [pos]: the
  /// scroll offset that brings it to the viewport top, or, when its row is
  /// not mounted but others of its block are, the offset of a step to it.
  /// `nestedDepth` is the depth in [_PlaceJump.nestedPath] of the block that
  /// was measured, or `null` when that was the top-level block or its row.
  ({double? offset, double? itemHop, int? nestedDepth}) _measurePlace(
    ScrollPosition pos,
    _PlaceJump jump,
    List<_MountedBlockMetrics> mounted,
  ) {
    final int docIndex = jump.docIndex;
    final int? wantItem = jump.wantItem;
    final MarkdownRowDescriptor? wantRow =
        wantItem == null || docIndex >= _document.blocks.length
        ? null
        : _splitOf(_document.blocks[docIndex])?.rowAt(wantItem);
    ({double topOffset, double height})? target;
    int containerDepth = 1;
    for (final _MountedBlockMetrics item in mounted) {
      if (item.blockIndex == docIndex) {
        if (wantItem != null &&
            wantRow != null &&
            item is _MountedListMetrics) {
          final _MountedItemMetrics? row = item.itemAt(wantItem);
          if (row == null) {
            return (
              offset: null,
              itemHop: item.stepToward(wantItem, pos),
              nestedDepth: null,
            );
          }
          target = (topOffset: row.topOffset, height: row.height);
          containerDepth = wantRow.path.length;
        } else {
          target = (topOffset: item.topOffset, height: item.height);
        }
        break;
      }
    }
    if (target == null) {
      return (offset: null, itemHop: null, nestedDepth: null);
    }
    double targetFraction = jump.fraction;
    int? nestedDepth;
    final List<MarkdownBlockNode>? nestedPath = jump.nestedPath;
    if (nestedPath != null) {
      final ({double topOffset, double height, int depth})? nested =
          _nestedTargetIn(
            nestedPath,
            containerDepth,
            containerDepth > 1 ? wantItem : null,
          );
      if (nested != null) {
        nestedDepth = nested.depth;
        target = (topOffset: nested.topOffset, height: nested.height);
        targetFraction = nested.depth == nestedPath.length - 1
            ? jump.place.offsetFraction
            : _standInFraction(nestedPath[nested.depth], jump.nestedLine!);
      }
    }
    return (
      offset: target.topOffset + targetFraction * target.height,
      itemHop: null,
      nestedDepth: nestedDepth,
    );
  }

  // ---- the hold after a jump -------------------------------------------------

  /// Starts a navigation: ends the one before it and what it held, and
  /// returns the epoch that tells whether another has started since.
  int _beginNavigation() {
    _pendingInitialPlace = null;
    _endHold();
    return ++_navigationEpoch;
  }

  /// Keeps the target of a finished jump where the jump put it while the
  /// layout around it changes, until [position] scrolls for any other reason
  /// or [_endHold] is called.
  ///
  /// The target was at [offset] when the jump was sent to it, in the row
  /// [row] of the top-level block at [blockIndex], and [offsetOf] measures
  /// where it is, or is `null` while it is not mounted. The scroll was sent to
  /// [sentTo], within the scroll extents of that moment; nothing is held when
  /// it did not come to rest there, or as near as the extents it ended in
  /// allow, as when the reader took it over.
  ///
  /// A list built lazily estimates where its content ends, so a scroll can
  /// reach [sentTo] past the end that the next layout finds. The physics then
  /// spring [position] back, which is the layout moving it and not the reader.
  /// That starts from [sentTo] exactly, where a finished scroll leaves
  /// [position]; one running from anywhere else belongs to the reader.
  void _beginHold(
    ScrollPosition position, {
    required double offset,
    required double sentTo,
    required int blockIndex,
    required int? row,
    required double? Function() offsetOf,
  }) {
    _endHold();
    bool isNear(double a, double b) => (a - b).abs() <= 0.5;
    final double pixels = position.pixels;
    final bool cameToRest =
        !position.isScrollingNotifier.value ||
        (position.outOfRange && pixels == sentTo);
    if (_isDisposed ||
        !cameToRest ||
        !isNear(
          _clampToExtents(position, pixels),
          _clampToExtents(position, sentTo),
        )) {
      return;
    }
    final MarkdownBlockNode block = _document.blocks[blockIndex];
    final _JumpHold hold = _JumpHold(
      position: position,
      blockId: block.blockId,
      contentIdentity: block.contentIdentity,
      row: row,
      lead: offset - sentTo,
      offsetOf: offsetOf,
      onScrolled: _endHold,
    );
    _hold = hold;
    position.addListener(hold.handleScroll);
    position.isScrollingNotifier.addListener(hold.handleScrolling);
    _syncLayoutSettledCallbacks();
    _scheduleHoldCheck();
  }

  void _endHold() {
    final _JumpHold? hold = _hold;
    if (hold == null) {
      return;
    }
    _hold = null;
    hold.position.removeListener(hold.handleScroll);
    hold.position.isScrollingNotifier.removeListener(hold.handleScrolling);
    _syncLayoutSettledCallbacks();
  }

  void _scheduleHoldCheck() {
    final SchedulerBinding? binding = _safeSchedulerBinding();
    if (binding == null || _holdCheckScheduled) {
      return;
    }
    _holdCheckScheduled = true;
    binding.addPostFrameCallback((Duration _) {
      _holdCheckScheduled = false;
      _checkHold();
    });
  }

  /// Scrolls the held target back to where its jump put it when the layout
  /// moved it, stepping toward it when the move took it out of the built
  /// range.
  void _checkHold() {
    final _JumpHold? hold = _hold;
    if (hold == null) {
      return;
    }
    final ScrollPosition position = hold.position;
    final int? index = _indexForBlockId(hold.blockId);
    if (index == null ||
        !identical(
          _document.blocks[index].contentIdentity,
          hold.contentIdentity,
        )) {
      _endHold();
      return;
    }
    final double? offset = hold.offsetOf();
    final double? next;
    if (offset != null) {
      hold.steps = 0;
      hold.search = null;
      next = _clampToExtents(position, offset - hold.lead);
      if (!position.outOfRange && (next - position.pixels).abs() <= 0.5) {
        // A list can correct the offset and move its rows with it: the target
        // is in place, at another offset.
        _lockedPixels = position.pixels;
        return;
      }
    } else {
      next = hold.steps++ < _JumpHold.maxSteps
          ? _stepToHeld(hold, index)
          : null;
      if (next == null) {
        _endHold();
        return;
      }
    }
    // A place set by the jump stays the reading place at the new offset.
    _lockedPixels = next;
    hold.moveTo(next);
  }

  /// The next offset on the way to the target of [hold], in the top-level
  /// block at [docIndex], that is not mounted, or `null` when there is none.
  double? _stepToHeld(_JumpHold hold, int docIndex) {
    final ScrollPosition position = hold.position;
    final int? row = hold.row;
    final List<_MountedBlockMetrics> mounted = _measureMountedBlocks(position);
    for (final _MountedBlockMetrics item in mounted) {
      if (item.blockIndex == docIndex) {
        return row != null &&
                item is _MountedListMetrics &&
                item.itemAt(row) == null
            ? _startAtBlock(position, _document.blocks[docIndex], row) ??
                  item.stepToward(row, position)
            : null;
      }
    }
    final int? visibleIndex = _visibleIndexForDocIndex(docIndex);
    if (mounted.isEmpty || visibleIndex == null) {
      return null;
    }
    final double? start = _startAtBlock(
      position,
      _document.blocks[docIndex],
      row,
    );
    if (start != null) {
      return start;
    }
    final int visibleCount = _visibleDocIndices().length;
    _BlockSearch? search = hold.search;
    if (search == null || !search.steersToward(visibleIndex, visibleCount)) {
      search = hold.search = _BlockSearch(
        visibleCount: visibleCount,
        targetVisibleIdx: visibleIndex,
        regionOf: () => _hostScrollRegion(position),
        position: position,
      );
    }
    return search.step(
      mounted,
      _searchFractionOf(_document.blocks[docIndex], row, 0.0),
    );
  }

  /// Where [rect] of [box] is in the scroll view that holds the top-level
  /// block [blockId], as the offset that brings its top to the viewport top.
  /// `null` when the box is not laid out in that scroll view.
  ({ScrollPosition position, double offset})? _offsetInBlock(
    String blockId,
    RenderBox box,
    Rect? rect,
  ) {
    final BuildContext? context = _activeContext(_blockContexts, blockId);
    final ScrollPosition? position = context == null
        ? null
        : Scrollable.maybeOf(context)?.position;
    final RenderAbstractViewport? viewport = RenderAbstractViewport.maybeOf(
      context?.findRenderObject(),
    );
    if (position == null ||
        viewport == null ||
        !position.hasContentDimensions ||
        !box.attached ||
        !box.hasSize) {
      return null;
    }
    RenderObject? node = box.parent;
    while (node != null && !identical(node, viewport)) {
      node = node.parent;
    }
    if (node == null || !_isActiveInViewport(box, viewport)) {
      return null;
    }
    final double offset = viewport
        .getOffsetToReveal(box, 0.0, rect: rect)
        .offset;
    return offset.isFinite ? (position: position, offset: offset) : null;
  }

  /// Where [RenderObject.showOnScreen] leaves [position], which scrolls
  /// [viewport], for [rect] of [box]: the nearest offset that has all of it
  /// in view.
  static double _offsetShowing(
    ScrollPosition position,
    RenderAbstractViewport viewport,
    RenderBox box,
    Rect rect,
  ) => _clampToExtents(
    position,
    RevealedOffset.clampOffset(
          leadingEdgeOffset: viewport.getOffsetToReveal(box, 0.0, rect: rect),
          trailingEdgeOffset: viewport.getOffsetToReveal(box, 1.0, rect: rect),
          currentOffset: position.pixels,
        )?.offset ??
        position.pixels,
  );

  static double _clampToExtents(ScrollPosition position, double offset) =>
      offset.clamp(position.minScrollExtent, position.maxScrollExtent);

  void _handleScrollChange() {
    if (_isDisposed || _pendingInitialPlace != null) {
      return;
    }
    final ScrollController? sc = _scrollController;
    if (sc == null || !sc.hasClients) {
      return;
    }
    _syncReadingPlaceFromPosition(sc.position);
  }

  /// The one owner of reading-place finality at `pos.pixels`: returns the
  /// measured [MarkdownReadingPlace] when the block or virtualized list item
  /// that owns `pos.pixels` was measured at that offset, or `null` when an
  /// unmounted or extrapolated block or item may own it.
  MarkdownReadingPlace? _measuredReadingPlaceAt(
    ScrollPosition pos, {
    required List<_MountedBlockMetrics> mounted,
    required List<int> visibleIndices,
  }) {
    if (mounted.isEmpty || visibleIndices.isEmpty) {
      return null;
    }
    final double offset = pos.pixels;
    _MountedBlockMetrics? bestBefore;
    _MountedBlockMetrics? bestAfter;
    for (final _MountedBlockMetrics item in mounted) {
      if (item.topOffset <= offset + 0.5) {
        if (bestBefore == null ||
            item.topOffset > bestBefore.topOffset ||
            (item.topOffset == bestBefore.topOffset &&
                item.blockIndex > bestBefore.blockIndex)) {
          bestBefore = item;
        }
      } else {
        if (bestAfter == null ||
            item.topOffset < bestAfter.topOffset ||
            (item.topOffset == bestAfter.topOffset &&
                item.blockIndex < bestAfter.blockIndex)) {
          bestAfter = item;
        }
      }
    }

    final ({int first, int last}) bounds = _hostVisibleBounds(
      pos,
      visibleIndices.length,
    );

    if (bestBefore != null) {
      final bool listMeasured =
          bestBefore is! _MountedListMetrics || bestBefore.coversOffset(offset);
      if (listMeasured) {
        final bool isLastHostBlock = bestBefore.visibleIndex == bounds.last;
        final bool nextBlockMeasured =
            bestAfter != null &&
            bestAfter.visibleIndex == bestBefore.visibleIndex + 1 &&
            (bestAfter is! _MountedListMetrics || bestAfter.hasFirstItem);
        final double bottom = bestBefore.bottomOffset;
        final bool trailingCovered =
            isLastHostBlock ||
            (nextBlockMeasured
                ? offset <= bottom + 0.5
                : offset < bottom - 0.5);
        if (trailingCovered) {
          final double height = bestBefore.height > 1.0
              ? bestBefore.height
              : 1.0;
          final double fraction = ((offset - bestBefore.topOffset) / height)
              .clamp(0.0, 1.0);
          return _placeFromMetrics(bestBefore, offset, fraction);
        }
      }
    }

    if (bestBefore == null &&
        bestAfter != null &&
        bestAfter.visibleIndex == bounds.first &&
        (bestAfter is! _MountedListMetrics || bestAfter.hasFirstItem)) {
      return _placeFromMetrics(bestAfter, offset, 0.0);
    }

    return null;
  }

  void _syncReadingPlaceFromPosition(ScrollPosition pos) {
    final MarkdownReadingPlace? locked = _lockedPlace;
    if (locked != null) {
      if ((pos.pixels - _lockedPixels).abs() < 0.01) {
        return;
      }
      _lockedPlace = null;
    }
    final List<MarkdownBlockNode> blocks = _document.blocks;
    if (!pos.hasContentDimensions || blocks.isEmpty) {
      return;
    }

    final List<_MountedBlockMetrics> mounted = _measureMountedBlocks(pos);
    final List<int> visibleIndices = _visibleDocIndices();
    if (visibleIndices.isEmpty) {
      return;
    }
    if (mounted.isNotEmpty) {
      final MarkdownReadingPlace? measured = _measuredReadingPlaceAt(
        pos,
        mounted: mounted,
        visibleIndices: visibleIndices,
      );
      if (measured != null) {
        _setReadingPlace(measured);
        return;
      }

      // Mounted blocks do not yet measure the block or item that owns this
      // offset; refine once this frame finishes laying out the target sliver
      // region.
      _schedulePostFrameScrollSync();
    }

    final double maxExtent = pos.maxScrollExtent;
    final double progress = maxExtent <= 0.0
        ? 0.0
        : (pos.pixels / maxExtent).clamp(0.0, 1.0);
    final double scaled = progress * visibleIndices.length;
    final int visiblePos = scaled.floor().clamp(0, visibleIndices.length - 1);
    final int docIndex = visibleIndices[visiblePos];
    final double fraction = (scaled - visiblePos).clamp(0.0, 1.0);
    _setReadingPlace(
      MarkdownReadingPlace(
        blockIndex: docIndex,
        blockId: blocks[docIndex].blockId,
        offsetFraction: fraction,
      ),
    );
  }

  List<_MountedBlockMetrics> _measureMountedBlocks(ScrollPosition position) {
    if (_blockContexts.isEmpty || !position.hasContentDimensions) {
      return const <_MountedBlockMetrics>[];
    }
    final ScrollPosition targetPosition = position;
    final List<_MountedBlockMetrics> measured = <_MountedBlockMetrics>[];
    final List<String> keys = List<String>.of(_blockContexts.keys);
    final Map<BuildContext, ({String itemId, int itemIndex})>? itemOf =
        _itemOfContext;

    for (final String blockId in keys) {
      final int? docIndex = _indexForBlockId(blockId);
      if (docIndex == null) {
        continue;
      }
      final int? visibleIndex = _visibleIndexForDocIndex(docIndex);
      if (visibleIndex == null) {
        continue;
      }
      if (itemOf != null && _holdsItems(blockId, itemOf)) {
        final _MountedListMetrics? list = _measureVirtualList(
          blockId,
          docIndex,
          visibleIndex,
          targetPosition,
          itemOf,
        );
        if (list != null) {
          measured.add(list);
        }
        continue;
      }
      final BuildContext? ctx = _activeContext(_blockContexts, blockId);
      if (ctx == null) {
        continue;
      }
      final RenderObject? ro = ctx.findRenderObject();
      if (ro is! RenderBox || !ro.attached || !ro.hasSize) {
        continue;
      }
      final ScrollableState? scrollable = Scrollable.maybeOf(ctx);
      if (scrollable == null ||
          !identical(scrollable.position, targetPosition)) {
        continue;
      }
      final RenderAbstractViewport? viewport = RenderAbstractViewport.maybeOf(
        ro,
      );
      if (viewport == null || !_isActiveInViewport(ro, viewport)) {
        continue;
      }
      final RevealedOffset revealed = viewport.getOffsetToReveal(ro, 0.0);
      if (!revealed.offset.isFinite) {
        continue;
      }
      measured.add(
        _MountedBlockMetrics(
          blockIndex: docIndex,
          visibleIndex: visibleIndex,
          blockId: blockId,
          topOffset: revealed.offset,
          height: ro.size.height,
        ),
      );
    }
    return measured;
  }

  bool _holdsItems(
    String blockId,
    Map<BuildContext, ({String itemId, int itemIndex})> itemOf,
  ) {
    final List<BuildContext>? contexts = _blockContexts[blockId];
    return contexts != null && contexts.any(itemOf.containsKey);
  }

  /// Measures the mounted rows of the split block [blockId] and derives the
  /// extent of the whole block from them.
  ///
  /// The block's top and bottom are exact when its first and last row are
  /// mounted; otherwise they extend the nearest mounted row by the mean row
  /// pitch times the number of rows between.
  _MountedListMetrics? _measureVirtualList(
    String blockId,
    int docIndex,
    int visibleIndex,
    ScrollPosition position,
    Map<BuildContext, ({String itemId, int itemIndex})> itemOf,
  ) {
    final _SplitRows? split = _splitOf(_document.blocks[docIndex]);
    final List<BuildContext>? contexts = _blockContexts[blockId];
    if (split == null || contexts == null) {
      return null;
    }
    final List<_MountedItemMetrics> items = <_MountedItemMetrics>[];
    for (final BuildContext ctx in contexts) {
      final ({String itemId, int itemIndex})? info = itemOf[ctx];
      if (info == null || !ctx.mounted) {
        continue;
      }
      final RenderObject? ro = ctx.findRenderObject();
      if (ro is! RenderBox || !ro.attached || !ro.hasSize) {
        continue;
      }
      final ScrollableState? scrollable = Scrollable.maybeOf(ctx);
      if (scrollable == null || !identical(scrollable.position, position)) {
        continue;
      }
      final RenderAbstractViewport? viewport = RenderAbstractViewport.maybeOf(
        ro,
      );
      if (viewport == null || !_isActiveInViewport(ro, viewport)) {
        continue;
      }
      final RevealedOffset revealed = viewport.getOffsetToReveal(ro, 0.0);
      if (!revealed.offset.isFinite) {
        continue;
      }
      items.add(
        _MountedItemMetrics(
          itemId: info.itemId,
          itemIndex: info.itemIndex,
          topOffset: revealed.offset,
          height: ro.size.height,
        ),
      );
    }
    if (items.isEmpty) {
      return null;
    }
    items.sort(
      (_MountedItemMetrics a, _MountedItemMetrics b) =>
          a.itemIndex.compareTo(b.itemIndex),
    );
    double heightSum = 0.0;
    for (final _MountedItemMetrics item in items) {
      heightSum += item.height;
    }
    final double pitch = heightSum / items.length;
    final _MountedItemMetrics first = items.first;
    final _MountedItemMetrics last = items.last;
    final double top = first.topOffset - first.itemIndex * pitch;
    final double bottom =
        last.topOffset +
        last.height +
        (split.count - 1 - last.itemIndex) * pitch;
    return _MountedListMetrics(
      blockIndex: docIndex,
      visibleIndex: visibleIndex,
      blockId: blockId,
      topOffset: top,
      height: bottom - top,
      items: items,
      pitch: pitch,
      hasLastItem: last.itemIndex == split.count - 1,
    );
  }

  /// The context whose render box holds the nested blocks of a jump: the
  /// top-level block [blockId], or its item [itemIndex] of a virtualized list.
  BuildContext? _nestedContainerContext(String blockId, int? itemIndex) {
    if (itemIndex == null) {
      return _activeContext(_blockContexts, blockId);
    }
    final Map<BuildContext, ({String itemId, int itemIndex})>? itemOf =
        _itemOfContext;
    final List<BuildContext>? contexts = _blockContexts[blockId];
    if (itemOf == null || contexts == null) {
      return null;
    }
    for (final BuildContext context in contexts) {
      if (context.mounted && itemOf[context]?.itemIndex == itemIndex) {
        return context;
      }
    }
    return null;
  }

  /// The deepest block of [path] at or below depth [fromDepth] whose anchor
  /// is mounted under the container of the jump (`path[fromDepth - 1]`, or
  /// item [itemIndex] of `path.first`) in that container's viewport, measured
  /// as [_measureMountedBlocks] measures a top-level block; `null` when none
  /// is.
  ///
  /// An anchor of another host that shares this controller is never below
  /// the container's render box, so it is never used.
  ({double topOffset, double height, int depth})? _nestedTargetIn(
    List<MarkdownBlockNode> path,
    int fromDepth,
    int? itemIndex,
  ) {
    final Set<MarkdownBlockAnchorRegistry>? hosts = _nestedHosts;
    if (hosts == null) {
      return null;
    }
    final RenderObject? containerBox = _nestedContainerContext(
      path.first.blockId,
      itemIndex,
    )?.findRenderObject();
    if (containerBox is! RenderBox || !containerBox.attached) {
      return null;
    }
    final RenderAbstractViewport? viewport = RenderAbstractViewport.maybeOf(
      containerBox,
    );
    if (viewport == null) {
      return null;
    }
    bool accept(RenderBox anchor) {
      if (!anchor.attached ||
          !anchor.hasSize ||
          !identical(RenderAbstractViewport.maybeOf(anchor), viewport)) {
        return false;
      }
      RenderObject? node = anchor.parent;
      while (node != null &&
          !identical(node, containerBox) &&
          !identical(node, viewport)) {
        node = node.parent;
      }
      return identical(node, containerBox) &&
          _isActiveInViewport(anchor, viewport) &&
          viewport.getOffsetToReveal(anchor, 0.0).offset.isFinite;
    }

    for (int i = path.length - 1; i >= fromDepth; i--) {
      for (final MarkdownBlockAnchorRegistry registry in hosts) {
        final RenderBox? anchor = registry.firstAnchor(path[i].blockId, accept);
        if (anchor != null) {
          return (
            topOffset: viewport.getOffsetToReveal(anchor, 0.0).offset,
            height: anchor.size.height,
            depth: i,
          );
        }
      }
    }
    return null;
  }

  /// The fraction at which [standIn], a built ancestor of an unbuilt nested
  /// target, places [line]: the line's fraction of its lines, or its top
  /// when it is a closed `<details>`, whose body is not drawn.
  double _standInFraction(MarkdownBlockNode standIn, int line) =>
      standIn is DetailsBlockNode && !_isNodeOpen(standIn)
      ? 0.0
      : _lineFractionInSpan(line, standIn.span);

  /// The path from the top-level [top] to its nested block [id], or `null`
  /// when [id] is not inside [top]; the last answer is kept for the current
  /// document.
  List<MarkdownBlockNode>? _nestedPathOf(MarkdownBlockNode top, String id) {
    if (identical(_nestedPathDocument, _document) &&
        _nestedPathTopId == top.blockId &&
        _nestedPathId == id) {
      return _nestedPath;
    }
    _debugNestedPathWalks++;
    final List<MarkdownBlockNode>? path = resolveBlockPathToId(top, id);
    _nestedPathDocument = _document;
    _nestedPathTopId = top.blockId;
    _nestedPathId = id;
    _nestedPath = path;
    return path;
  }

  /// Records [path], already resolved for the current document, as the
  /// answer for its last block.
  void _seedNestedPath(List<MarkdownBlockNode> path) {
    _nestedPathDocument = _document;
    _nestedPathTopId = path.first.blockId;
    _nestedPathId = path.last.blockId;
    _nestedPath = path;
  }

  void _clearNestedPath() {
    _nestedPathDocument = null;
    _nestedPathTopId = null;
    _nestedPathId = null;
    _nestedPath = null;
  }

  /// The reading place at [offset] inside the block measured as [metrics]:
  /// the item crossing [offset] for a virtualized list, the block otherwise.
  MarkdownReadingPlace _placeFromMetrics(
    _MountedBlockMetrics metrics,
    double offset,
    double blockFraction,
  ) {
    if (metrics is _MountedListMetrics) {
      final _MountedItemMetrics item = metrics.itemAtOffset(offset);
      final double height = item.height > 1.0 ? item.height : 1.0;
      return MarkdownReadingPlace(
        blockIndex: metrics.blockIndex,
        blockId: metrics.blockId,
        offsetFraction: ((offset - item.topOffset) / height).clamp(0.0, 1.0),
        itemId: item.itemId,
        itemIndex: item.itemIndex,
      );
    }
    return MarkdownReadingPlace(
      blockIndex: metrics.blockIndex,
      blockId: metrics.blockId,
      offsetFraction: blockFraction,
    );
  }

  /// Whole-block context of [blockId], or `null` when the block is a
  /// virtualized list, which has no context that spans it.
  BuildContext? _wholeBlockContext(String blockId) {
    final BuildContext? context = _activeContext(_blockContexts, blockId);
    final Map<BuildContext, ({String itemId, int itemIndex})>? itemOf =
        _itemOfContext;
    if (context != null && itemOf != null && itemOf.containsKey(context)) {
      return null;
    }
    return context;
  }

  /// The one owner of how a place's item fields map onto the rows of
  /// [block].
  ///
  /// A host that splits [block] into rows resolves a place to a row: the row
  /// of the given `itemId`, else the given `itemIndex`, else the row the
  /// block fraction bins into by row count. Any other view reads an item
  /// place as the equivalent fraction of the whole block, over the rows the
  /// block splits into, so a place saved under one mode restores under the
  /// other. A block below the split bound keeps its fraction.
  _ItemPlace _itemFraction(
    MarkdownBlockNode block,
    MarkdownReadingPlace place,
    double fraction,
  ) {
    final _SplitRows? split = _splitOf(block);
    final int? count = split?.count ?? _hostFreeRowsOf(block)?.count;
    if (count == null) {
      return (row: null, fraction: fraction);
    }
    int? given;
    final String? id = place.itemId;
    if (id != null) {
      given = (split ?? _hostFreeRowsOf(block))!.rowInBlockOf(id);
    }
    final int? index = place.itemIndex;
    if (given == null && index != null) {
      given = index.clamp(0, count - 1);
    }
    if (split == null) {
      return (
        row: null,
        fraction: given == null
            ? fraction
            : ((given + fraction) / count).clamp(0.0, 1.0),
      );
    }
    if (given != null) {
      return (row: split.rowAt(given), fraction: fraction);
    }
    final int bin = (fraction * count + _footnoteBinTolerance).floor().clamp(
      0,
      count - 1,
    );
    return (
      row: split.rowAt(bin),
      fraction: (fraction * count - bin).clamp(0.0, 1.0),
    );
  }

  /// The host-aware owner of what this controller's views make of a place's
  /// item and nested fields.
  ///
  /// A nested place resolves first: through its nested block's lines to the
  /// place [scrollToLine] lands on for that line, keeping the nested block
  /// when a view aligns nested blocks. A nested block that is not inside the
  /// place's block reads as the start of that block, or of its item. Item
  /// fields then resolve through [_itemFraction].
  MarkdownReadingPlace _resolvePlaceWithItems(
    List<MarkdownBlockNode> blocks,
    MarkdownReadingPlace place,
  ) {
    MarkdownReadingPlace base = _resolvePlaceAgainstBlocks(
      blocks,
      place,
      fallbackOptions: _document.options,
    );
    final MarkdownBlockNode block = blocks[base.blockIndex];
    final String? nestedId = base.nestedBlockId;
    if (nestedId != null) {
      final List<MarkdownBlockNode>? path = _nestedPathOf(block, nestedId);
      if (path != null) {
        final MarkdownReadingPlace approach = _placeOfPath(
          path,
          _document.lineOf(path, base.offsetFraction),
        );
        if (!_alignNested || path.length <= _rowDepthOf(path)) {
          return approach;
        }
        return MarkdownReadingPlace(
          blockIndex: approach.blockIndex,
          blockId: approach.blockId,
          offsetFraction: base.offsetFraction,
          itemId: approach.itemId,
          itemIndex: approach.itemIndex,
          nestedBlockId: nestedId,
        );
      }
      base = MarkdownReadingPlace(
        blockIndex: base.blockIndex,
        blockId: base.blockId,
        itemId: base.itemId,
        itemIndex: base.itemIndex,
      );
    }
    if (rowChildrenOf(block, fallbackOptions: _document.options) == null) {
      return base;
    }
    final _ItemPlace resolved = _itemFraction(
      block,
      place,
      base.offsetFraction,
    );
    final MarkdownRowDescriptor? row = resolved.row;
    if (row == null) {
      if (base.itemId == null &&
          base.itemIndex == null &&
          resolved.fraction == base.offsetFraction) {
        return base;
      }
      return MarkdownReadingPlace(
        blockIndex: base.blockIndex,
        blockId: base.blockId,
        offsetFraction: resolved.fraction,
      );
    }
    return MarkdownReadingPlace(
      blockIndex: base.blockIndex,
      blockId: base.blockId,
      offsetFraction: resolved.fraction,
      itemId: row.path.last.blockId,
      itemIndex: row.rowInBlock,
    );
  }

  static bool _isActiveInViewport(
    RenderObject target,
    RenderAbstractViewport viewport,
  ) {
    RenderObject child = target;
    while (child.parent != null && !identical(child.parent, viewport)) {
      final RenderObject parent = child.parent!;
      if (parent is RenderSliverMultiBoxAdaptor &&
          child is RenderBox &&
          !parent.paintsChild(child)) {
        return false;
      }
      if (parent is RenderSliver && parent.childScrollOffset(child) == null) {
        return false;
      }
      child = parent;
    }
    return identical(child.parent, viewport);
  }

  void _registerContext(
    Map<String, List<BuildContext>> map,
    String key,
    BuildContext context,
  ) {
    final List<BuildContext> list = map.putIfAbsent(
      key,
      () => <BuildContext>[],
    );
    list.removeWhere((BuildContext c) => !c.mounted);
    if (!list.any((BuildContext c) => identical(c, context))) {
      list.add(context);
    }
  }

  void _unregisterContext(
    Map<String, List<BuildContext>> map,
    String key,
    BuildContext context,
  ) {
    final List<BuildContext>? list = map[key];
    if (list == null) {
      return;
    }
    list.removeWhere((BuildContext c) => identical(c, context) || !c.mounted);
    if (list.isEmpty) {
      map.remove(key);
    }
  }

  BuildContext? _activeContext(
    Map<String, List<BuildContext>> map,
    String key,
  ) {
    final List<BuildContext>? list = map[key];
    if (list == null || list.isEmpty) {
      return null;
    }
    for (int i = list.length - 1; i >= 0; i--) {
      final BuildContext candidate = list[i];
      if (candidate.mounted) {
        return candidate;
      }
      list.removeAt(i);
    }
    if (list.isEmpty) {
      map.remove(key);
    }
    return null;
  }

  int? _indexForBlockId(String blockId) {
    Map<String, int>? cache = _blockIdToIndexCache;
    if (cache == null) {
      final List<MarkdownBlockNode> blocks = _document.blocks;
      cache = <String, int>{
        for (int i = 0; i < blocks.length; i++) blocks[i].blockId: i,
      };
      _blockIdToIndexCache = cache;
    }
    return cache[blockId];
  }

  List<int> _visibleDocIndices() {
    final List<int>? cached = _visibleDocIndicesCache;
    if (cached != null) {
      return cached;
    }
    final List<MarkdownBlockNode> blocks = _document.blocks;
    final List<int> indices = <int>[];
    final Map<int, int> reverse = <int, int>{};
    for (int i = 0; i < blocks.length; i++) {
      if (!_showFrontmatter && blocks[i] is FrontmatterNode) {
        continue;
      }
      reverse[i] = indices.length;
      indices.add(i);
    }
    _visibleDocIndicesCache = indices;
    _docIndexToVisibleIndexCache = reverse;
    return indices;
  }

  int? _visibleIndexForDocIndex(int docIndex) {
    if (_docIndexToVisibleIndexCache == null) {
      _visibleDocIndices();
    }
    return _docIndexToVisibleIndexCache![docIndex];
  }

  SchedulerBinding? _safeSchedulerBinding() {
    SchedulerBinding? binding;
    assert(() {
      if (BindingBase.debugBindingType() != null) {
        binding = SchedulerBinding.instance;
      }
      return true;
    }());
    if (!kDebugMode) {
      try {
        binding = SchedulerBinding.instance;
      } on Object {
        binding = null;
      }
    }
    return binding;
  }

  void _setReadingPlace(MarkdownReadingPlace next) {
    if (_readingPlace == next) {
      return;
    }
    _readingPlace = next;
    final SchedulerBinding? binding = _safeSchedulerBinding();
    if (binding != null) {
      final SchedulerPhase phase = binding.schedulerPhase;
      if (phase == SchedulerPhase.persistentCallbacks ||
          phase == SchedulerPhase.midFrameMicrotasks) {
        if (_pendingPostFramePlaceNotify) {
          return;
        }
        _pendingPostFramePlaceNotify = true;
        binding.addPostFrameCallback((Duration _) {
          _pendingPostFramePlaceNotify = false;
          if (!_isDisposed) {
            _readingPlaceNotifier.value = _readingPlace;
          }
        });
        return;
      }
    }
    _readingPlaceNotifier.value = next;
  }

  void _schedulePostFrameScrollSync() {
    if (_isDisposed || _pendingPostFrameScrollSync) {
      return;
    }
    final SchedulerBinding? binding = _safeSchedulerBinding();
    if (binding == null) {
      return;
    }
    _pendingPostFrameScrollSync = true;
    _debugPostFrameScrollSyncs++;
    binding.addPostFrameCallback((Duration _) {
      _pendingPostFrameScrollSync = false;
      _handleScrollChange();
    });
  }

  void _notifySafely() {
    if (_isDisposed || !hasListeners) {
      return;
    }
    final SchedulerBinding? binding = _safeSchedulerBinding();
    if (binding != null) {
      final SchedulerPhase phase = binding.schedulerPhase;
      if (phase == SchedulerPhase.persistentCallbacks ||
          phase == SchedulerPhase.midFrameMicrotasks) {
        if (_pendingPostFrameNotify) {
          return;
        }
        _pendingPostFrameNotify = true;
        binding.addPostFrameCallback((Duration _) {
          _pendingPostFrameNotify = false;
          if (!_isDisposed && hasListeners) {
            notifyListeners();
          }
        });
        return;
      }
    }
    notifyListeners();
  }

  // ---- anchors -----------------------------------------------------------

  /// The lookup key under which the normalized [key] names an anchor of the
  /// current [document]: [key] itself when a mounted anchor registered it or
  /// a block of the document defines it; otherwise, where
  /// [lowercasesAuthorIds] holds for the document's options, [key]
  /// lowercased as author ids are lowercased ([githubAuthorIdOf]), when an
  /// anchor answers to that. When neither resolves it is [key], so the
  /// lookup fails as an exact one does.
  String _resolvingAnchorKey(String key) {
    if (!lowercasesAuthorIds(_document.options) || _anchorKeyResolves(key)) {
      return key;
    }
    final String lowered = githubAuthorIdOf(key, lowercase: true);
    return lowered != key && _anchorKeyResolves(lowered) ? lowered : key;
  }

  /// Whether a mounted anchor registered [key] or a block of the current
  /// [document] defines it.
  bool _anchorKeyResolves(String key) =>
      _selectEarliestAnchorContext(key) != null ||
      _findAnchorPathInDocument(key) != null;

  /// The anchor [key] resolved against the current [document], or `null`
  /// when no block of the document defines it.
  _AnchorTarget? _resolveAnchorTarget(String key) {
    final ({int topBlockIndex, List<MarkdownBlockNode> path})? found =
        _findAnchorPathInDocument(key);
    if (found == null) {
      return null;
    }
    final List<MarkdownBlockNode> path = found.path;
    return _AnchorTarget(
      document: _document,
      key: key,
      topBlockIndex: found.topBlockIndex,
      path: path,
      enclosingDetails: <DetailsBlockNode>[
        for (int i = 0; i < path.length - 1; i++)
          if (path[i] case final DetailsBlockNode details) details,
      ],
    );
  }

  ({int topBlockIndex, List<MarkdownBlockNode> path})?
  _findAnchorPathInDocument(String key) {
    final List<MarkdownBlockNode> blocks = _document.blocks;
    for (int i = 0; i < blocks.length; i++) {
      if (!_showFrontmatter && blocks[i] is FrontmatterNode) {
        continue;
      }
      final List<MarkdownBlockNode>? path = _anchorPathInBlock(blocks[i], key);
      if (path != null) {
        return (topBlockIndex: i, path: path);
      }
    }
    return null;
  }

  List<MarkdownBlockNode>? _anchorPathInBlock(
    MarkdownBlockNode block,
    String key,
  ) {
    List<MarkdownBlockNode>? within(List<MarkdownBlockNode> children) {
      for (final MarkdownBlockNode child in children) {
        final List<MarkdownBlockNode>? path = _anchorPathInBlock(child, key);
        if (path != null) {
          return <MarkdownBlockNode>[block, ...path];
        }
      }
      return null;
    }

    final List<MarkdownBlockNode> self = <MarkdownBlockNode>[block];
    switch (block) {
      case HeadingNode():
        for (final String slug in headingAnchorSlugs(
          block,
          _document.options.headingSlugStyle,
        )) {
          if (_anchorKey(slug) == key) {
            return self;
          }
        }
        return _inlinesMatchAnchor(block.children, key) ? self : null;
      case ParagraphNode():
        return _inlinesMatchAnchor(block.children, key) ? self : null;
      case BlockQuoteNode():
        return within(block.children);
      case AlertNode():
        return within(block.children);
      case ListNode():
        return within(block.items);
      case ListItemNode():
        return within(block.children);
      case TableNode():
        if (tableHoldsBlocks(block)) {
          for (final List<MarkdownBlockNode> caption in block.captions) {
            final List<MarkdownBlockNode>? path = within(caption);
            if (path != null) {
              return path;
            }
          }
          for (final TableCellNode cell in block.headers) {
            final List<MarkdownBlockNode> cellBlocks = cell.blocks;
            if (cellBlocks.isNotEmpty) {
              final List<MarkdownBlockNode>? path = within(cellBlocks);
              if (path != null) {
                return path;
              }
            }
            if (_inlinesMatchAnchor(cell.children, key)) {
              return self;
            }
          }
          for (final List<TableCellNode> row in block.rows) {
            for (final TableCellNode cell in row) {
              final List<MarkdownBlockNode> cellBlocks = cell.blocks;
              if (cellBlocks.isNotEmpty) {
                final List<MarkdownBlockNode>? path = within(cellBlocks);
                if (path != null) {
                  return path;
                }
              }
              if (_inlinesMatchAnchor(cell.children, key)) {
                return self;
              }
            }
          }
          return null;
        }
        for (final TableCellNode cell in block.headers) {
          if (_inlinesMatchAnchor(cell.children, key)) {
            return self;
          }
        }
        for (final List<TableCellNode> row in block.rows) {
          for (final TableCellNode cell in row) {
            if (_inlinesMatchAnchor(cell.children, key)) {
              return self;
            }
          }
        }
        return null;
      case DetailsBlockNode():
        if (_inlinesMatchAnchor(block.summaryInlines, key)) {
          return self;
        }
        return within(block.children);
      case AlignedBlockNode():
        if (_document.options.resolveHtml) {
          final String? anchorId = rawAlignedAnchorId(block);
          if (anchorId != null &&
              anchorId.isNotEmpty &&
              _anchorKey(anchorId) == key) {
            return self;
          }
        }
        return within(block.children);
      case FigureBlockNode():
        // The parts are searched in source order, so the first part that
        // defines the anchor answers. The walk visits the stored children;
        // the path holds the figure's children at the same indices.
        final List<MarkdownBlockNode> children = block.children;
        List<MarkdownBlockNode>? found;
        int index = 0;
        forEachFigurePart(
          block,
          onChild: (MarkdownBlockNode _) {
            final MarkdownBlockNode child = children[index++];
            if (found == null) {
              final List<MarkdownBlockNode>? path = _anchorPathInBlock(
                child,
                key,
              );
              if (path != null) {
                found = <MarkdownBlockNode>[block, ...path];
              }
            }
          },
          onCaption: () {
            if (found == null &&
                _inlinesMatchAnchor(block.captionInlines, key)) {
              found = self;
            }
          },
        );
        return found;
      case DefinitionListNode():
        for (final DefinitionGroup g in block.groups) {
          if (_inlinesMatchAnchor(g.term, key)) {
            return self;
          }
          for (final List<MarkdownBlockNode> def in g.definitions) {
            final List<MarkdownBlockNode>? path = within(def);
            if (path != null) {
              return path;
            }
          }
        }
        return null;
      case FootnoteDefinitionNode():
        if (_anchorKey('fn-${block.label}') == key) {
          return self;
        }
        return within(block.children);
      case FootnoteSectionNode():
        return within(block.definitions);
      case HtmlBlockNode():
        if (!_document.options.resolveHtml) {
          return null;
        }
        final fragment = rawPreResolvedHtmlFragment(block);
        return fragment == null ? null : within(fragment.blocks);
      case FrontmatterNode():
      case CodeBlockNode():
      case ThematicBreakNode():
      case MathBlockNode():
        return null;
    }
  }

  bool _inlinesMatchAnchor(List<MarkdownInlineNode> inlines, String key) {
    for (final MarkdownInlineNode node in inlines) {
      switch (node) {
        case AnchorInlineNode():
          if (rawAnchorHasExplicitId(node) &&
              node.id.isNotEmpty &&
              _anchorKey(node.id) == key) {
            return true;
          }
          final String? name = node.name;
          if (name != null && name.isNotEmpty && _anchorKey(name) == key) {
            return true;
          }
          if (_inlinesMatchAnchor(node.children, key)) {
            return true;
          }
        case FootnoteRefNode():
          final String suffix = node.occurrenceIndex > 1
              ? '-${node.occurrenceIndex}'
              : '';
          if (_anchorKey('fnref-${node.label}$suffix') == key) {
            return true;
          }
        case EmphasisNode():
          if (_inlinesMatchAnchor(node.children, key)) {
            return true;
          }
        case StrongNode():
          if (_inlinesMatchAnchor(node.children, key)) {
            return true;
          }
        case StrikethroughNode():
          if (_inlinesMatchAnchor(node.children, key)) {
            return true;
          }
        case HighlightNode():
          if (_inlinesMatchAnchor(node.children, key)) {
            return true;
          }
        case SubscriptNode():
          if (_inlinesMatchAnchor(node.children, key)) {
            return true;
          }
        case SuperscriptNode():
          if (_inlinesMatchAnchor(node.children, key)) {
            return true;
          }
        case LinkNode():
          if (_document.options.resolveHtml) {
            final String? anchorId = rawLinkAnchorId(node);
            if (anchorId != null &&
                anchorId.isNotEmpty &&
                _anchorKey(anchorId) == key) {
              return true;
            }
            final String? anchorName = rawLinkAnchorName(node);
            if (anchorName != null &&
                anchorName.isNotEmpty &&
                _anchorKey(anchorName) == key) {
              return true;
            }
          }
          if (_inlinesMatchAnchor(node.children, key)) {
            return true;
          }
        case KbdInlineNode():
          if (_inlinesMatchAnchor(node.children, key)) {
            return true;
          }
        case AbbrInlineNode():
          if (_inlinesMatchAnchor(node.children, key)) {
            return true;
          }
        case ImageNode():
        case TextNode():
        case SoftBreakNode():
        case HardBreakNode():
        case InlineBreakNode():
        case CodeSpanNode():
        case MathInlineNode():
        case PictureInlineNode():
          break;
        case RawHtmlInlineNode():
          final String? rawSlug = rawAnchorDirectiveSlug(
            parseRawInlineDirective(
              node.html,
              resolveHtml: _document.options.resolveHtml,
            ),
            resolveHtml: _document.options.resolveHtml,
            lowercaseAuthorIds: lowercasesAuthorIds(_document.options),
          );
          if (rawSlug != null && _anchorKey(rawSlug) == key) {
            return true;
          }
      }
    }
    return false;
  }

  /// Returns the mounted anchor context for [key] that comes first in the
  /// element tree, restricted to the top-level block [topBlockId] and the
  /// `<details>` disclosure [detailsBlockId] when given.
  BuildContext? _selectEarliestAnchorContext(
    String key, {
    String? topBlockId,
    String? detailsBlockId,
  }) {
    final List<BuildContext>? list = _anchorContexts[key];
    if (list == null || list.isEmpty) {
      return null;
    }
    list.removeWhere((BuildContext c) => !c.mounted);
    if (list.isEmpty) {
      _anchorContexts.remove(key);
      return null;
    }
    BuildContext? topContext;
    List<BuildContext>? topContexts;
    if (topBlockId != null) {
      topContext = _activeContext(_blockContexts, topBlockId);
      if (topContext == null) {
        return null;
      }
      final Map<BuildContext, ({String itemId, int itemIndex})>? itemOf =
          _itemOfContext;
      if (itemOf != null && itemOf.containsKey(topContext)) {
        topContexts = _blockContexts[topBlockId];
      }
    }
    BuildContext? detailsContext;
    if (detailsBlockId != null) {
      detailsContext = _firstMountedDetailsContext(detailsBlockId);
      if (detailsContext == null) {
        return null;
      }
    }
    BuildContext? best;
    for (final BuildContext candidate in list) {
      final RenderObject? ro = candidate.findRenderObject();
      if (ro == null || !ro.attached) {
        continue;
      }
      if (topContext != null &&
          !(topContexts == null
              ? _isDescendantOf(candidate, topContext)
              : topContexts.any(
                  (BuildContext c) => _isDescendantOf(candidate, c),
                ))) {
        continue;
      }
      if (detailsContext != null &&
          !_isDescendantOf(candidate, detailsContext)) {
        continue;
      }
      if (best == null ||
          _compareElementsInTreeOrder(candidate as Element, best as Element) <
              0) {
        best = candidate;
      }
    }
    return best;
  }

  static bool _isDescendantOf(BuildContext context, BuildContext ancestor) {
    if (identical(context, ancestor)) {
      return true;
    }
    bool found = false;
    context.visitAncestorElements((Element element) {
      if (identical(element, ancestor)) {
        found = true;
        return false;
      }
      return true;
    });
    return found;
  }

  static int _compareElementsInTreeOrder(Element a, Element b) {
    if (identical(a, b)) {
      return 0;
    }
    List<Element> chainOf(Element element) {
      final List<Element> chain = <Element>[element];
      element.visitAncestorElements((Element ancestor) {
        chain.add(ancestor);
        return true;
      });
      return chain.reversed.toList(growable: false);
    }

    final List<Element> chainA = chainOf(a);
    final List<Element> chainB = chainOf(b);
    int i = 0;
    while (i < chainA.length &&
        i < chainB.length &&
        identical(chainA[i], chainB[i])) {
      i++;
    }
    if (i == chainA.length) {
      return -1;
    }
    if (i == chainB.length) {
      return 1;
    }
    int result = 0;
    chainA[i - 1].visitChildren((Element child) {
      if (result != 0) {
        return;
      }
      if (identical(child, chainA[i])) {
        result = -1;
      } else if (identical(child, chainB[i])) {
        result = 1;
      }
    });
    return result;
  }

  // ---- details state -------------------------------------------------------

  bool _isNodeOpen(DetailsBlockNode node) =>
      _detailsOpenByBlockId?[node.blockId] ?? node.initiallyOpen;

  bool _isClosedNode(DetailsBlockNode node) => !_isNodeOpen(node);

  void _registerDetailsBlock(String blockId, BuildContext context) {
    final Map<String, Object> contexts = _detailsContexts ??=
        <String, Object>{};
    final Object? existing = contexts[blockId];
    if (existing == null) {
      contexts[blockId] = context;
    } else if (existing is List<BuildContext>) {
      if (!existing.any((BuildContext c) => identical(c, context))) {
        existing.add(context);
      }
    } else if (!identical(existing, context)) {
      contexts[blockId] = <BuildContext>[existing as BuildContext, context];
    }
  }

  void _unregisterDetailsBlock(String blockId, BuildContext context) {
    final Map<String, Object>? contexts = _detailsContexts;
    final Object? existing = contexts?[blockId];
    if (existing == null) {
      return;
    }
    if (existing is List<BuildContext>) {
      existing.removeWhere((BuildContext c) => identical(c, context));
      if (existing.length == 1) {
        contexts![blockId] = existing.first;
      } else if (existing.isEmpty) {
        contexts!.remove(blockId);
      }
    } else if (identical(existing, context)) {
      contexts!.remove(blockId);
    }
  }

  BuildContext? _firstMountedDetailsContext(String blockId) {
    final Object? existing = _detailsContexts?[blockId];
    if (existing == null) {
      return null;
    }
    if (existing is List<BuildContext>) {
      for (final BuildContext c in existing) {
        if (c.mounted) {
          return c;
        }
      }
      return null;
    }
    final BuildContext c = existing as BuildContext;
    return c.mounted ? c : null;
  }

  void _markDetailsElementsDirty(String blockId) {
    if (_detailsContexts?[blockId] == null) {
      return;
    }
    final SchedulerBinding? binding = _safeSchedulerBinding();
    if (binding != null) {
      final SchedulerPhase phase = binding.schedulerPhase;
      if (phase == SchedulerPhase.persistentCallbacks ||
          phase == SchedulerPhase.midFrameMicrotasks) {
        final Set<String> pending = _pendingDetailsDirtyIds ??= <String>{};
        final bool wasEmpty = pending.isEmpty;
        pending.add(blockId);
        if (wasEmpty) {
          binding.addPostFrameCallback((Duration _) {
            final Set<String>? ids = _pendingDetailsDirtyIds;
            _pendingDetailsDirtyIds = null;
            if (ids == null || _isDisposed) {
              return;
            }
            ids.forEach(_markDetailsElementsDirtyNow);
          });
        }
        return;
      }
    }
    _markDetailsElementsDirtyNow(blockId);
  }

  void _markDetailsElementsDirtyNow(String blockId) {
    final Object? entry = _detailsContexts?[blockId];
    if (entry == null) {
      return;
    }
    if (entry is List<BuildContext>) {
      entry.toList(growable: false).forEach(rebuildDetailsBlock);
    } else {
      rebuildDetailsBlock(entry as BuildContext);
    }
  }

  /// Visits every `<details>` node in [blocks] in document order with its
  /// nesting depth until [visit] returns `true`.
  ///
  /// HTML blocks are searched through their pre-resolved fragment; an HTML
  /// block without one is parsed only when its literal contains `<details`
  /// and, for a lookup by [lookupId], when [lookupId] was derived from it.
  bool _visitDetails(
    List<MarkdownBlockNode> blocks,
    int depth,
    bool Function(DetailsBlockNode node, int depth) visit, {
    String? lookupId,
  }) {
    bool inBlocks(List<MarkdownBlockNode> children, int childDepth) =>
        _visitDetails(children, childDepth, visit, lookupId: lookupId);

    for (final MarkdownBlockNode block in blocks) {
      switch (block) {
        case DetailsBlockNode():
          if (visit(block, depth) || inBlocks(block.children, depth + 1)) {
            return true;
          }
        case BlockQuoteNode():
          if (inBlocks(block.children, depth)) {
            return true;
          }
        case AlertNode():
          if (inBlocks(block.children, depth)) {
            return true;
          }
        case ListNode():
          if (inBlocks(block.items, depth)) {
            return true;
          }
        case ListItemNode():
          if (inBlocks(block.children, depth)) {
            return true;
          }
        case AlignedBlockNode():
          if (inBlocks(block.children, depth)) {
            return true;
          }
        case FigureBlockNode():
          if (inBlocks(block.children, depth)) {
            return true;
          }
        case DefinitionListNode():
          for (final DefinitionGroup g in block.groups) {
            for (final List<MarkdownBlockNode> def in g.definitions) {
              if (inBlocks(def, depth)) {
                return true;
              }
            }
          }
        case FootnoteSectionNode():
          if (inBlocks(block.definitions, depth)) {
            return true;
          }
        case FootnoteDefinitionNode():
          if (inBlocks(block.children, depth)) {
            return true;
          }
        case HtmlBlockNode():
          final fragment = rawPreResolvedHtmlFragment(block);
          final List<MarkdownBlockNode>? inner;
          if (fragment != null) {
            inner = fragment.blocks;
          } else if (_containsAsciiIgnoreCase(block.literal, '<details') &&
              (lookupId == null || lookupId.startsWith('${block.blockId}-'))) {
            inner = block.resolvedBlocks;
          } else {
            inner = null;
          }
          if (inner != null && inBlocks(inner, depth)) {
            return true;
          }
        case TableNode():
          if (tableHoldsBlocks(block)) {
            bool found = false;
            forEachChildBlockList(block, (List<MarkdownBlockNode> children) {
              if (!found && inBlocks(children, depth)) {
                found = true;
              }
            });
            if (found) {
              return true;
            }
          }
        case HeadingNode():
        case ParagraphNode():
        case FrontmatterNode():
        case CodeBlockNode():
        case ThematicBreakNode():
        case MathBlockNode():
          break;
      }
    }
    return false;
  }

  bool? _findDetailsInitiallyOpen(
    List<MarkdownBlockNode> blocks,
    String blockId,
  ) {
    bool? result;
    _visitDetails(blocks, 0, (DetailsBlockNode node, int depth) {
      if (node.blockId == blockId) {
        result = node.initiallyOpen;
        return true;
      }
      return false;
    }, lookupId: blockId);
    return result;
  }

  static bool _containsAsciiIgnoreCase(String text, String needle) {
    final int n = needle.length;
    outer:
    for (int i = 0; i + n <= text.length; i++) {
      for (int j = 0; j < n; j++) {
        int c = text.codeUnitAt(i + j);
        if (c >= 0x41 && c <= 0x5a) {
          c += 0x20;
        }
        if (c != needle.codeUnitAt(j)) {
          continue outer;
        }
      }
      return true;
    }
    return false;
  }

  List<_DetailsEntry> _collectDetails(MarkdownDocument document) {
    final List<_DetailsEntry> entries = <_DetailsEntry>[];
    _visitDetails(document.blocks, 0, (DetailsBlockNode node, int depth) {
      entries.add(_DetailsEntry(node, depth));
      return false;
    });
    return entries;
  }

  /// Carries the open state of every disclosure that survives from
  /// [previous] to [next] over to its new block id and drops the rest.
  ///
  /// Block ids are reissued when a streamed block settles and when an
  /// incremental parse edits a block, so disclosures are paired by id and
  /// content, then by content, then by id, then by depth and summary.
  void _reconcileDetailsState(
    MarkdownDocument previous,
    MarkdownDocument next,
    Map<String, bool> openMap,
  ) {
    if (previous.blocks.isEmpty && next.blocks.isEmpty) {
      return;
    }
    final List<_DetailsEntry> prev = _collectDetails(previous);
    final List<_DetailsEntry> nxt = _collectDetails(next);
    final List<int> matchPrevForNext = List<int>.filled(nxt.length, -1);
    final List<bool> prevUsed = List<bool>.filled(prev.length, false);

    void pair(bool Function(_DetailsEntry p, _DetailsEntry n) test) {
      for (int n = 0; n < nxt.length; n++) {
        if (matchPrevForNext[n] >= 0) {
          continue;
        }
        for (int p = 0; p < prev.length; p++) {
          if (!prevUsed[p] && test(prev[p], nxt[n])) {
            prevUsed[p] = true;
            matchPrevForNext[n] = p;
            break;
          }
        }
      }
    }

    pair(
      (_DetailsEntry p, _DetailsEntry n) =>
          p.node.blockId == n.node.blockId &&
          blockContentEquals(p.node, n.node),
    );
    pair(
      (_DetailsEntry p, _DetailsEntry n) => blockContentEquals(p.node, n.node),
    );
    pair(
      (_DetailsEntry p, _DetailsEntry n) => p.node.blockId == n.node.blockId,
    );
    int lastPaired = -1;
    for (int n = 0; n < nxt.length; n++) {
      if (matchPrevForNext[n] >= 0) {
        lastPaired = math.max(lastPaired, matchPrevForNext[n]);
        continue;
      }
      for (int p = lastPaired + 1; p < prev.length; p++) {
        if (!prevUsed[p] &&
            prev[p].depth == nxt[n].depth &&
            prev[p].node.summary == nxt[n].node.summary) {
          prevUsed[p] = true;
          matchPrevForNext[n] = p;
          lastPaired = p;
          break;
        }
      }
    }
    final List<int> unmatchedNext = <int>[
      for (int n = 0; n < nxt.length; n++)
        if (matchPrevForNext[n] < 0) n,
    ];
    final List<int> unmatchedPrev = <int>[
      for (int p = 0; p < prev.length; p++)
        if (!prevUsed[p]) p,
    ];
    if (unmatchedNext.length == 1 && unmatchedPrev.length == 1) {
      final _DetailsEntry p = prev[unmatchedPrev.single];
      final _DetailsEntry n = nxt[unmatchedNext.single];
      final bool sharesChild =
          p.depth == n.depth &&
          p.node.children.any(
            (MarkdownBlockNode a) => n.node.children.any(
              (MarkdownBlockNode b) => blockContentEquals(a, b),
            ),
          );
      if (sharesChild) {
        matchPrevForNext[unmatchedNext.single] = unmatchedPrev.single;
      }
    }

    final Map<String, bool> nextMap = <String, bool>{};
    for (int n = 0; n < nxt.length; n++) {
      final int p = matchPrevForNext[n];
      if (p < 0) {
        continue;
      }
      final bool? value = openMap[prev[p].node.blockId];
      if (value != null) {
        nextMap[nxt[n].node.blockId] = value;
      }
    }
    if (previous.blocks.isEmpty || _isStreamingActive) {
      final Set<String> prevIds = <String>{
        for (final _DetailsEntry e in prev) e.node.blockId,
      };
      for (final MapEntry<String, bool> entry in openMap.entries) {
        if (!prevIds.contains(entry.key)) {
          nextMap.putIfAbsent(entry.key, () => entry.value);
        }
      }
    }
    _detailsOpenByBlockId = nextMap.isEmpty ? null : nextMap;
  }

  // ---- initial place -------------------------------------------------------

  bool _hasPlaceTargetArrived(MarkdownReadingPlace place) {
    final List<MarkdownBlockNode> blocks = _document.blocks;
    final String? id = place.blockId;
    final int? idIndex = id != null ? _indexForBlockId(id) : null;
    if (!_placeNamesBlock(blocks, place, idIndex)) {
      return false;
    }
    final String? nestedId = place.nestedBlockId;
    final String? itemId = place.itemId;
    final int? itemIndex = place.itemIndex;
    if (nestedId == null && itemId == null && itemIndex == null) {
      return true;
    }
    final MarkdownBlockNode block =
        blocks[_placeBlockIndex(blocks, place, idIndex)];
    if (nestedId != null && _nestedPathOf(block, nestedId) == null) {
      return false;
    }
    final List<MarkdownBlockNode>? children = rowChildrenOf(
      block,
      fallbackOptions: _document.options,
    );
    if (children != null) {
      final _SplitRows? rows = _hostFreeRowsOf(block);
      if (itemId != null) {
        return rows != null
            ? rows.rowInBlockOf(itemId) != null
            : children.any((MarkdownBlockNode c) => c.blockId == itemId);
      }
      if (itemIndex != null) {
        return itemIndex < (rows?.count ?? children.length);
      }
    }
    return true;
  }

  /// The reading place to report while [pending] waits: the place itself
  /// while no block is visible yet or a streamed document has not produced
  /// its target block.
  MarkdownReadingPlace _pendingPlaceForReading(MarkdownReadingPlace pending) =>
      (_isStreamingActive && !_hasPlaceTargetArrived(pending)) ||
          _visibleDocIndices().isEmpty
      ? pending
      : _resolvePlaceAgainstBlocks(
          _document.blocks,
          pending,
          fallbackOptions: _document.options,
        );

  void _setPendingInitialPlace(MarkdownReadingPlace place) {
    if (_isDisposed) {
      return;
    }
    _pendingInitialPlace = place;
    _setReadingPlace(_pendingPlaceForReading(place));
    _initialPlaceAttempts = 0;
    _maybeScheduleInitialPlaceJump();
  }

  void _setStreamingActive(bool active) {
    if (_isStreamingActive == active) {
      return;
    }
    _isStreamingActive = active;
    if (!active && _pendingInitialPlace != null) {
      _initialPlaceAttempts = 0;
      _maybeScheduleInitialPlaceJump();
    }
  }

  void _maybeScheduleInitialPlaceJump() {
    if (_isDisposed ||
        _pendingInitialPlace == null ||
        _initialPlaceCallbackScheduled) {
      return;
    }
    final SchedulerBinding? binding = _safeSchedulerBinding();
    if (binding == null) {
      return;
    }
    _initialPlaceCallbackScheduled = true;
    binding.addPostFrameCallback((Duration _) {
      _initialPlaceCallbackScheduled = false;
      _tryExecutePendingInitialPlace();
    });
    binding.ensureVisualUpdate();
  }

  void _tryExecutePendingInitialPlace() {
    final MarkdownReadingPlace? place = _pendingInitialPlace;
    if (_isDisposed || place == null) {
      return;
    }
    void retry() {
      if (_initialPlaceAttempts++ < 4) {
        _maybeScheduleInitialPlaceJump();
      }
    }

    if (_visibleDocIndices().isEmpty) {
      retry();
      return;
    }
    if (_isStreamingActive && !_hasPlaceTargetArrived(place)) {
      return;
    }
    final ScrollPosition? pos = _resolveActiveScrollPosition();
    final bool scrollReady =
        pos != null && pos.hasContentDimensions && pos.hasViewportDimension;
    final bool nonScrolling = pos == null && _blockContexts.isNotEmpty;
    if (!scrollReady && !nonScrolling) {
      retry();
      return;
    }
    _pendingInitialPlace = null;
    unawaited(
      jumpToPlace(place).whenComplete(() {
        final VoidCallback? settled = _initialPlaceSettled;
        if (!_isDisposed && settled != null) {
          settled();
        }
      }),
    );
  }

  // ---- scroll position and regions ------------------------------------------

  ScrollPosition? _resolveActiveScrollPosition() {
    final ScrollController? sc = _scrollController;
    if (sc != null && sc.hasClients) {
      return sc.position;
    }
    for (final List<BuildContext> contexts in _blockContexts.values) {
      for (final BuildContext context in contexts) {
        if (!context.mounted) {
          continue;
        }
        final ScrollPosition? position = Scrollable.maybeOf(context)?.position;
        if (position != null) {
          return position;
        }
      }
    }
    final List<BlockVisibilitySource>? sources = _hostSources;
    if (sources != null) {
      for (final BlockVisibilitySource source in sources) {
        final BuildContext? context = source.hostContext;
        if (context != null && context.mounted) {
          final ScrollPosition? position = Scrollable.maybeOf(context)
              ?.position;
          if (position != null) {
            return position;
          }
        }
      }
    }
    return null;
  }

  /// Scroll-offset extent covered by the attached sliver hosts that scroll in
  /// [position], or `null` when no host is attached.
  ({double low, double high})? _hostScrollRegion(ScrollPosition position) {
    final List<BlockVisibilitySource>? sources = _hostSources;
    if (sources == null || sources.isEmpty) {
      return null;
    }
    double? low;
    double? high;
    for (final BlockVisibilitySource source in sources) {
      final BuildContext? context = source.hostContext;
      if (context == null || !context.mounted) {
        continue;
      }
      if (!identical(Scrollable.maybeOf(context)?.position, position)) {
        continue;
      }
      final RenderObject? ro = context.findRenderObject();
      if (ro is! RenderSliver || !ro.attached) {
        continue;
      }
      final SliverGeometry? geometry = ro.geometry;
      if (geometry == null) {
        continue;
      }
      final double start = ro.constraints.precedingScrollExtent;
      final double end = start + geometry.scrollExtent;
      low = low == null ? start : math.min(low, start);
      high = high == null ? end : math.max(high, end);
    }
    if (low == null || high == null) {
      return null;
    }
    final double clampedLow = low.clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    final double clampedHigh = high.clamp(clampedLow, position.maxScrollExtent);
    return (low: clampedLow, high: clampedHigh);
  }

  /// The offset to scroll [position] to so that the top-level block [block],
  /// or its row [row], which is not mounted, is at the top of the viewport
  /// after one layout, or `null` when no host in [position] can start one
  /// there. Where a host lays such a block out is an estimate that differs
  /// from frame to frame, so a search by offsets need not find it.
  double? _startAtBlock(
    ScrollPosition position,
    MarkdownBlockNode block,
    int? row,
  ) {
    final String id = row == null
        ? block.blockId
        : _splitOf(block)?.rowAt(row).path.last.blockId ?? block.blockId;
    for (final BlockVisibilitySource source
        in _hostSources ?? const <BlockVisibilitySource>[]) {
      final BuildContext? context = source.hostContext;
      if (context == null ||
          !context.mounted ||
          !identical(Scrollable.maybeOf(context)?.position, position)) {
        continue;
      }
      final double? offset = source.startAtBlock(id);
      if (offset != null) {
        return _clampToExtents(position, offset);
      }
    }
    return null;
  }

  /// Inclusive visible-index range `[first, last]` covered by the sliver hosts
  /// attached to [position], defaulting to `[0, visibleCount - 1]` when no
  /// attached host reports slice bounds.
  ({int first, int last}) _hostVisibleBounds(
    ScrollPosition position,
    int visibleCount,
  ) {
    final List<BlockVisibilitySource>? sources = _hostSources;
    if (sources == null || sources.isEmpty) {
      return (first: 0, last: visibleCount - 1);
    }
    int? minVisible;
    int? maxVisible;
    for (final BlockVisibilitySource source in sources) {
      final BuildContext? context = source.hostContext;
      if (context == null || !context.mounted) {
        continue;
      }
      if (!identical(Scrollable.maybeOf(context)?.position, position)) {
        continue;
      }
      final String? firstId = source.firstRenderedBlockId;
      if (firstId != null) {
        final int? docIdx = _indexForBlockId(firstId);
        final int? visIdx = docIdx == null
            ? null
            : _visibleIndexForDocIndex(docIdx);
        if (visIdx != null) {
          minVisible = minVisible == null
              ? visIdx
              : math.min(minVisible, visIdx);
        }
      }
      final String? lastId = source.lastRenderedBlockId;
      if (lastId != null) {
        final int? docIdx = _indexForBlockId(lastId);
        final int? visIdx = docIdx == null
            ? null
            : _visibleIndexForDocIndex(docIdx);
        if (visIdx != null) {
          maxVisible = maxVisible == null
              ? visIdx
              : math.max(maxVisible, visIdx);
        }
      }
    }
    return (first: minVisible ?? 0, last: maxVisible ?? visibleCount - 1);
  }

  void _attachHostSource(BlockVisibilitySource source) {
    if (_isDisposed) {
      return;
    }
    final List<BlockVisibilitySource> sources = _hostSources ??=
        <BlockVisibilitySource>[];
    if (sources.any((BlockVisibilitySource s) => identical(s, source))) {
      return;
    }
    sources.add(source);
    if (_visibleBlocksListenable != null || _hold != null) {
      source.setLayoutSettledCallback(_handleLayoutSettled);
      _handleLayoutSettled();
    }
    if (_pendingInitialPlace != null) {
      _initialPlaceAttempts = 0;
      _maybeScheduleInitialPlaceJump();
    }
  }

  void _detachHostSource(BlockVisibilitySource source) {
    final List<BlockVisibilitySource>? sources = _hostSources;
    if (sources == null) {
      return;
    }
    sources.removeWhere((BlockVisibilitySource s) => identical(s, source));
    _rowTables?.remove(source);
    if (_rowTables?.isEmpty ?? false) {
      _rowTables = null;
    }
    source.setLayoutSettledCallback(null);
    if (sources.isEmpty) {
      _hostSources = null;
    }
  }

  /// Has the attached hosts report their layouts exactly while something
  /// reads them: [visibleBlocks], or a held jump target.
  void _syncLayoutSettledCallbacks() {
    final VoidCallback? callback =
        _visibleBlocksListenable != null || _hold != null
        ? _handleLayoutSettled
        : null;
    for (final BlockVisibilitySource source
        in _hostSources ?? const <BlockVisibilitySource>[]) {
      source.setLayoutSettledCallback(callback);
    }
  }

  void _handleLayoutSettled() {
    if (_hold != null) {
      _scheduleHoldCheck();
    }
    if (_visibleBlocksListenable != null) {
      _scheduleVisibleRecompute();
    }
  }

  // ---- visible blocks --------------------------------------------------------

  MarkdownBlockRange _computeVisibleRange() {
    if (_isDisposed || _blockContexts.isEmpty || _document.blocks.isEmpty) {
      return MarkdownBlockRange.empty;
    }
    int first = -1;
    int last = -1;
    for (final String blockId in List<String>.of(_blockContexts.keys)) {
      final int? docIndex = _indexForBlockId(blockId);
      if (docIndex == null) {
        continue;
      }
      final BuildContext? context = _activeContext(_blockContexts, blockId);
      if (context == null) {
        continue;
      }
      final Map<BuildContext, ({String itemId, int itemIndex})>? itemOf =
          _itemOfContext;
      final bool visible = itemOf != null && itemOf.containsKey(context)
          ? _blockContexts[blockId]!.any(_isContextInViewport)
          : _isContextInViewport(context);
      if (!visible) {
        continue;
      }
      if (first < 0 || docIndex < first) {
        first = docIndex;
      }
      if (docIndex > last) {
        last = docIndex;
      }
    }
    if (first < 0) {
      return MarkdownBlockRange.empty;
    }
    return MarkdownBlockRange(startBlockIndex: first, endBlockIndex: last + 1);
  }

  /// Whether the render box of [context] mounts and intersects the viewport of
  /// its scroll position, or sits outside any scroll position.
  bool _isContextInViewport(BuildContext context) {
    if (!context.mounted) {
      return false;
    }
    final RenderObject? ro = context.findRenderObject();
    if (ro is! RenderBox || !ro.attached || !ro.hasSize) {
      return false;
    }
    final ScrollPosition? position = Scrollable.maybeOf(context)?.position;
    if (position != null &&
        position.hasContentDimensions &&
        position.hasViewportDimension) {
      final RenderAbstractViewport? viewport = RenderAbstractViewport.maybeOf(
        ro,
      );
      if (viewport != null) {
        if (!_isActiveInViewport(ro, viewport)) {
          return false;
        }
        final double top = viewport.getOffsetToReveal(ro, 0.0).offset;
        final double bottom = top + ro.size.height;
        final double viewStart = position.pixels;
        final double viewEnd = viewStart + position.viewportDimension;
        return ro.size.height > 0.0
            ? bottom > viewStart + precisionErrorTolerance &&
                  top < viewEnd - precisionErrorTolerance
            : top >= viewStart && top <= viewEnd;
      }
    }
    return true;
  }

  void _scheduleVisibleRecompute() {
    if (_isDisposed || _visibleRecomputeScheduled) {
      return;
    }
    final SchedulerBinding? binding = _safeSchedulerBinding();
    if (binding == null) {
      return;
    }
    _visibleRecomputeScheduled = true;
    binding.addPostFrameCallback((Duration _) {
      _visibleRecomputeScheduled = false;
      final _VisibleBlocksListenable? listenable = _visibleBlocksListenable;
      if (_isDisposed || listenable == null) {
        return;
      }
      _syncTrackedPositions();
      listenable.update(_computeVisibleRange());
    });
  }

  void _syncTrackedPositions() {
    final Set<ScrollPosition> next = <ScrollPosition>{};
    for (final List<BuildContext> contexts in _blockContexts.values) {
      for (final BuildContext context in contexts) {
        if (!context.mounted) {
          continue;
        }
        final ScrollPosition? position = Scrollable.maybeOf(context)?.position;
        if (position != null) {
          next.add(position);
        }
      }
    }
    final Set<ScrollPosition>? current = _trackedPositions;
    if (current != null) {
      for (final ScrollPosition position in current) {
        if (!next.contains(position)) {
          position.removeListener(_scheduleVisibleRecompute);
        }
      }
    }
    for (final ScrollPosition position in next) {
      if (current == null || !current.contains(position)) {
        position.addListener(_scheduleVisibleRecompute);
      }
    }
    _trackedPositions = next.isEmpty ? null : next;
  }

  @override
  void dispose() {
    _endHold();
    _isDisposed = true;
    _navigationEpoch++;
    _pendingInitialPlace = null;
    _scrollController?.removeListener(_handleScrollChange);
    _scrollController = null;
    _scrollOwner = null;
    _anchorContexts.clear();
    _anchorSlugsByContext.clear();
    _blockContexts.clear();
    _itemOfContext = null;
    _rowTables = null;
    _nestedHosts = null;
    _clearNestedPath();
    _blockIdToIndexCache = null;
    _visibleDocIndicesCache = null;
    _docIndexToVisibleIndexCache = null;
    _detailsContexts = null;
    _detailsOpenByBlockId = null;
    _pendingDetailsDirtyIds = null;
    _matchesByBlock = null;
    _highlightIdentity = null;
    _pendingHighlightBlocks = null;
    _highlightsNotifier?.dispose();
    _highlightsNotifier = null;
    _findTextRevisionNotifier?.dispose();
    _findTextRevisionNotifier = null;
    final Set<ScrollPosition>? tracked = _trackedPositions;
    if (tracked != null) {
      for (final ScrollPosition position in tracked) {
        position.removeListener(_scheduleVisibleRecompute);
      }
      _trackedPositions = null;
    }
    final List<BlockVisibilitySource>? sources = _hostSources;
    if (sources != null) {
      for (final BlockVisibilitySource source in sources) {
        source.setLayoutSettledCallback(null);
      }
      _hostSources = null;
    }
    _visibleBlocksListenable?.dispose();
    _visibleBlocksListenable = null;
    _readingPlaceNotifier.dispose();
    super.dispose();
  }
}

/// Registered by a sliver host so the controller can bound scroll estimates
/// to the host's extent and track layout changes for [MarkdownController.visibleBlocks].
abstract interface class BlockVisibilitySource {
  /// Context of the host's sliver, or `null` when it is not mounted.
  BuildContext? get hostContext;

  /// Block id of the first visible block this host renders, or `null` when
  /// the host renders no blocks.
  String? get firstRenderedBlockId;

  /// Block id of the last visible block this host renders, or `null` when
  /// the host renders no blocks.
  String? get lastRenderedBlockId;

  /// Has the host's next layout start with the block, or the row of a split
  /// block, named [blockId] at the top of the viewport, and returns the
  /// scroll offset to jump to for that, or `null` when the host cannot: it
  /// does not render the block, or has measured nothing to place it by.
  double? startAtBlock(String blockId);

  /// Sets the callback run after the host's sliver finishes a layout, or
  /// removes it when [callback] is `null`.
  void setLayoutSettledCallback(VoidCallback? callback);
}

/// Records the active view's [MarkdownFindDrawing] on [controller].
void recordFindDrawing(
  MarkdownController controller,
  MarkdownFindDrawing drawing,
) {
  controller._recordFindDrawing(drawing);
}

/// Tells [controller] that the theme of the host of block [blockId] changed,
/// so the block's highlights are applied again after the frame that builds
/// the new theme: the find fills and the colour of the text drawn over them
/// read the theme and the fills behind each leaf. Block hosts call it from
/// `didUpdateWidget`, during build, where a queued block already waits for
/// the frame's end; `afterNextFrame` keeps that wait for a call made outside
/// a frame.
void markdownBlockAppearanceChanged(
  MarkdownController controller,
  String blockId,
) {
  if (controller._isDisposed ||
      controller._matchesByBlock?.containsKey(blockId) != true) {
    return;
  }
  controller._queueHighlight(blockId, afterNextFrame: true);
}

/// The number of surfaces [controller] has resolved behind the leaves it
/// painted find matches on, one per leaf per application of highlights.
@visibleForTesting
int debugMarkdownSurfaceResolutions(MarkdownController controller) =>
    controller._debugSurfaceResolutions;

/// Records that [context], registered under the list [blockId], renders item
/// [itemId] at [itemIndex] of that list.
void registerControllerContainerItem(
  MarkdownController controller,
  String blockId,
  String itemId,
  int itemIndex,
  BuildContext context,
) {
  if (controller._isDisposed) {
    return;
  }
  (controller._itemOfContext ??=
      Map<
        BuildContext,
        ({String itemId, int itemIndex})
      >.identity())[context] = (
    itemId: itemId,
    itemIndex: itemIndex,
  );
}

/// Removes the record made by [registerControllerContainerItem].
void unregisterControllerContainerItem(
  MarkdownController controller,
  BuildContext context,
) {
  final Map<BuildContext, ({String itemId, int itemIndex})>? map =
      controller._itemOfContext;
  if (map == null) {
    return;
  }
  map.remove(context);
  if (map.isEmpty) {
    controller._itemOfContext = null;
  }
}

/// Adds [registry], the anchor registry of a host that aligns nested blocks,
/// to the registries [controller] measures nested jump targets in, or removes
/// it when [enabled] is `false`.
void setControllerAnchorRegistry(
  MarkdownController controller,
  MarkdownBlockAnchorRegistry registry, {
  required bool enabled,
}) {
  if (enabled) {
    if (controller._isDisposed) {
      return;
    }
    (controller._nestedHosts ??= Set<MarkdownBlockAnchorRegistry>.identity())
        .add(registry);
    return;
  }
  final Set<MarkdownBlockAnchorRegistry>? hosts = controller._nestedHosts;
  if (hosts == null) {
    return;
  }
  hosts.remove(registry);
  if (hosts.isEmpty) {
    controller._nestedHosts = null;
  }
}

/// Normalized anchor keys currently registered on [controller].
@visibleForTesting
Set<String> debugControllerRegisteredAnchorKeys(
  MarkdownController controller,
) => Set<String>.unmodifiable(controller._anchorContexts.keys);

/// Number of anchor registries [controller] measures nested jump targets in.
@visibleForTesting
int debugControllerAnchorRegistryCount(MarkdownController controller) =>
    controller._nestedHosts?.length ?? 0;

/// Number of post-frame reading-place syncs [controller] has scheduled.
@visibleForTesting
int debugControllerPostFrameScrollSyncs(MarkdownController controller) =>
    controller._debugPostFrameScrollSyncs;

/// Gives [controller] the row [table] the host [source] builds its rows
/// from, when some block of it splits into rows, or takes the table of
/// [source] back when [table] is `null`; [controller] resolves places inside
/// split blocks through that table.
void setControllerRowTable(
  MarkdownController controller,
  BlockVisibilitySource source,
  MarkdownRowTable? table,
) {
  if (controller._isDisposed) {
    return;
  }
  if (table != null) {
    (controller._rowTables ??=
            Map<BlockVisibilitySource, MarkdownRowTable>.identity())[source] =
        table;
    return;
  }
  final Map<BlockVisibilitySource, MarkdownRowTable>? tables =
      controller._rowTables;
  if (tables == null) {
    return;
  }
  tables.remove(source);
  if (tables.isEmpty) {
    controller._rowTables = null;
  }
}

/// The row tables of the hosts attached to [controller] that split blocks
/// into rows.
@visibleForTesting
List<MarkdownRowTable> debugControllerRowTables(
  MarkdownController controller,
) => List<MarkdownRowTable>.unmodifiable(
  controller._rowTables?.values ?? const <MarkdownRowTable>[],
);

/// Registers [context] as a mounted disclosure for [blockId] on [controller].
void registerControllerDetailsBlock(
  MarkdownController controller,
  String blockId,
  BuildContext context,
) => controller._registerDetailsBlock(blockId, context);

/// Removes the registration made by [registerControllerDetailsBlock].
void unregisterControllerDetailsBlock(
  MarkdownController controller,
  String blockId,
  BuildContext context,
) => controller._unregisterDetailsBlock(blockId, context);

/// Whether [node] is open according to [controller]'s state, falling back to
/// [DetailsBlockNode.initiallyOpen].
bool resolveControllerDetailsNodeOpen(
  MarkdownController controller,
  DetailsBlockNode node,
) => controller._isNodeOpen(node);

/// Attaches the sliver host [source] to [controller].
void attachControllerHostSource(
  MarkdownController controller,
  BlockVisibilitySource source,
) => controller._attachHostSource(source);

/// Detaches the sliver host [source] from [controller].
void detachControllerHostSource(
  MarkdownController controller,
  BlockVisibilitySource source,
) => controller._detachHostSource(source);

/// Sets the reading place [controller] restores once its view has laid out.
void setControllerPendingInitialPlace(
  MarkdownController controller,
  MarkdownReadingPlace place,
) => controller._setPendingInitialPlace(place);

/// Sets the callback run once [controller] has restored its initial place.
void setControllerInitialPlaceSettledCallback(
  MarkdownController controller,
  VoidCallback? callback,
) => controller._initialPlaceSettled = callback;

/// Whether [controller] still waits to restore an initial place.
bool controllerHasPendingInitialPlace(MarkdownController controller) =>
    controller._pendingInitialPlace != null;

/// Whether [controller] restores an initial place for the view that made it:
/// its settled callback is set while that view still wants the jump.
bool controllerRestoresInitialPlace(MarkdownController controller) =>
    controller._initialPlaceSettled != null;

/// Tells [controller] whether its document is still being streamed.
void setControllerStreamingActive(MarkdownController controller, bool active) =>
    controller._setStreamingActive(active);

/// Strips a leading `#` from [raw] and, under [resolveHtml]
/// ([MarkdownOptions.resolveHtml]), the lowercase `user-content-` namespace
/// GitHub gives author-written ids; with the option off the prefix is part of
/// the slug.
///
/// The remaining text keeps its case: anchors differing only in case are
/// different anchors.
String normalizeMarkdownAnchorKey(String raw, {required bool resolveHtml}) {
  final String trimmed = raw.trim();
  if (trimmed.isEmpty) {
    return '';
  }
  final String withoutHash = trimmed.codeUnitAt(0) == 0x23
      ? trimmed.substring(1)
      : trimmed;
  if (resolveHtml &&
      withoutHash.length > 13 &&
      withoutHash.startsWith('user-content-')) {
    return withoutHash.substring(13);
  }
  return withoutHash;
}

/// Anchor slugs a heading answers to: its resolved slug, its explicit id, and
/// the slug of its text only when no resolved slug exists.
List<String> headingAnchorSlugs(HeadingNode node, MarkdownSlugStyle style) {
  final String? resolved = node.slug;
  final String? explicit = node.explicitId;
  final String? fallback = resolved == null
      ? slugifyHeadingText(node.text, style: style)
      : null;
  return <String>[
    if (resolved != null && resolved.isNotEmpty) resolved,
    if (explicit != null && explicit.isNotEmpty && explicit != resolved)
      explicit,
    if (fallback != null && fallback.isNotEmpty && fallback != explicit)
      fallback,
  ];
}

/// Tolerance added before flooring a footnote section's fraction to a bin, so
/// the rounding error of a fraction read back from a scroll position never
/// moves a definition's first line into the preceding bin.
const double _footnoteBinTolerance = 1e-9;

/// The one owner of which top-level block of [blocks] a place reads
/// against, given [idIndex], the index of the block whose id is the place's
/// [MarkdownReadingPlace.blockId] (`null` when it has none or no block has
/// it): that block, else the block at its clamped
/// [MarkdownReadingPlace.blockIndex].
int _placeBlockIndex(
  List<MarkdownBlockNode> blocks,
  MarkdownReadingPlace place,
  int? idIndex,
) => idIndex ?? place.blockIndex.clamp(0, blocks.length - 1);

/// Whether the block [_placeBlockIndex] gives for the same arguments is the
/// block [place] named: its id matched, or it has no id and its index is in
/// range. A place's nested block, and for a list its item fields, hold only
/// on the block it named.
bool _placeNamesBlock(
  List<MarkdownBlockNode> blocks,
  MarkdownReadingPlace place,
  int? idIndex,
) => place.blockId != null ? idIndex != null : place.blockIndex < blocks.length;

/// The fraction [place] reads at on its block: its
/// [MarkdownReadingPlace.offsetFraction] clamped to `0.0..1.0`, or the
/// block's start when the fraction was measured inside a nested block of a
/// block the place does not name ([named] is `false`).
double _placeFractionOn(MarkdownReadingPlace place, {required bool named}) =>
    place.offsetFraction.isNaN || (!named && place.nestedBlockId != null)
    ? 0.0
    : place.offsetFraction.clamp(0.0, 1.0);

/// [place] matched to a top-level block of [blocks] by [_placeBlockIndex],
/// with the fields [_placeNamesBlock] and [_placeFractionOn] keep: the
/// nested block and, for a block that may split into rows, the item fields
/// stay when the matched block is the block the place named, and are
/// dropped otherwise, as [MarkdownReadingPlace.copyWith] drops them when the
/// block changes.
MarkdownReadingPlace _resolvePlaceAgainstBlocks(
  List<MarkdownBlockNode> blocks,
  MarkdownReadingPlace? place, {
  required MarkdownOptions fallbackOptions,
}) {
  if (place == null) {
    return MarkdownReadingPlace.start;
  }
  if (blocks.isEmpty) {
    return place;
  }
  final String? id = place.blockId;
  int? idIndex;
  if (id != null) {
    for (int i = 0; i < blocks.length; i++) {
      if (blocks[i].blockId == id) {
        idIndex = i;
        break;
      }
    }
  }
  final int index = _placeBlockIndex(blocks, place, idIndex);
  final bool named = _placeNamesBlock(blocks, place, idIndex);
  final bool keepsItem =
      named &&
      rowChildrenOf(blocks[index], fallbackOptions: fallbackOptions) != null;
  return MarkdownReadingPlace(
    blockIndex: index,
    blockId: blocks[index].blockId,
    offsetFraction: _placeFractionOn(place, named: named),
    itemId: keepsItem ? place.itemId : null,
    itemIndex: keepsItem ? place.itemIndex : null,
    nestedBlockId: named ? place.nestedBlockId : null,
  );
}

/// Fraction of a multi-line [span] at which [line] sits, keeping the last
/// line strictly inside the span so it stays in view.
double _lineFractionInSpan(int line, SourceSpan span) {
  if (span.startLine <= 0 || span.endLine <= span.startLine) {
    return 0.0;
  }
  if (line <= span.startLine) {
    return 0.0;
  }
  final int spanLines = span.endLine - span.startLine;
  if (line >= span.endLine) {
    return 1.0 - 0.25 / spanLines;
  }
  return (line - span.startLine) / spanLines;
}

/// Line holding the closing `</summary>` of [node], or the line `<details>`
/// opens on when the source does not show one.
int _summaryEndLine(MarkdownDocument document, DetailsBlockNode node) {
  final SourceSpan span = node.span;
  if (span.startLine <= 0) {
    return span.startLine;
  }
  final String source = document.source;
  final int start = document
      .sourceOffsetOf(span.startOffset)
      .clamp(0, source.length);
  final int end = document
      .sourceOffsetOf(span.endOffset)
      .clamp(start, source.length);
  final String closing = '</summary';
  int close = -1;
  for (int i = start; i + closing.length <= end && close < 0; i++) {
    bool matches = true;
    for (int j = 0; j < closing.length && matches; j++) {
      int c = source.codeUnitAt(i + j);
      if (c >= 0x41 && c <= 0x5a) {
        c += 0x20;
      }
      matches = c == closing.codeUnitAt(j);
    }
    if (matches) {
      close = i;
    }
  }
  if (close < 0) {
    return span.startLine;
  }
  int line = span.startLine;
  for (int i = start; i < close; i++) {
    final int c = source.codeUnitAt(i);
    if (c == 0x0A ||
        (c == 0x0D &&
            (i + 1 >= source.length || source.codeUnitAt(i + 1) != 0x0A))) {
      line++;
    }
  }
  return line;
}

final class _DetailsEntry {
  _DetailsEntry(this.node, this.depth);

  final DetailsBlockNode node;
  final int depth;
}

/// Value listenable whose value is readable at any time while notifications
/// fire only when the range changes.
final class _VisibleBlocksListenable extends ChangeNotifier
    implements ValueListenable<MarkdownBlockRange> {
  _VisibleBlocksListenable(this._value);

  MarkdownBlockRange _value;

  @override
  MarkdownBlockRange get value => _value;

  void update(MarkdownBlockRange next) {
    if (_value == next) {
      return;
    }
    _value = next;
    notifyListeners();
  }

  /// Keeps [value] inside a document of [blockCount] blocks without notifying.
  void clampTo(int blockCount) {
    if (_value.endBlockIndex <= blockCount) {
      return;
    }
    _value = _value.startBlockIndex >= blockCount
        ? MarkdownBlockRange.empty
        : MarkdownBlockRange(
            startBlockIndex: _value.startBlockIndex,
            endBlockIndex: blockCount,
          );
  }
}

/// The target of a [MarkdownController.scrollToAnchor] call, resolved
/// against [document].
final class _AnchorTarget {
  const _AnchorTarget({
    required this.document,
    required this.key,
    required this.topBlockIndex,
    required this.path,
    required this.enclosingDetails,
  });

  /// The document [topBlockIndex] and [path] were resolved against.
  final MarkdownDocument document;

  /// The anchor's lookup key under [document]'s options.
  final String key;

  /// Index in [document] of the top-level block holding the anchor.
  final int topBlockIndex;

  /// Outer-to-inner block path from that top-level block to the anchor.
  final List<MarkdownBlockNode> path;

  /// The `<details>` disclosures on [path] whose body holds the anchor,
  /// outermost first.
  final List<DetailsBlockNode> enclosingDetails;

  String get topBlockId => path.first.blockId;
}

/// A move of the viewport to [place], planned against [document]: the block
/// at [docIndex] is brought to [fraction] of its height (of item [wantItem]
/// when set) at the viewport top, and [search] steps toward it while it is
/// not mounted.
final class _PlaceJump {
  const _PlaceJump({
    required this.document,
    required this.place,
    required this.docIndex,
    required this.fraction,
    required this.wantItem,
    required this.searchFraction,
    required this.search,
    this.nestedPath,
    this.nestedLine,
  });

  final MarkdownDocument document;
  final MarkdownReadingPlace place;
  final int docIndex;
  final double fraction;
  final int? wantItem;

  /// [fraction] as a fraction of the whole block, which [search] steps by.
  final double searchFraction;
  final _BlockSearch search;

  /// Path from the block at [docIndex] to the place's nested block, or
  /// `null` when the place names none inside that block.
  final List<MarkdownBlockNode>? nestedPath;

  /// The line [place]'s fraction falls on inside the last block of
  /// [nestedPath]; set exactly when [nestedPath] is.
  final int? nestedLine;
}

/// The target of a finished jump, kept where the jump put it while the layout
/// around it changes.
final class _JumpHold {
  _JumpHold({
    required this.position,
    required this.blockId,
    required this.contentIdentity,
    required this.row,
    required this.lead,
    required this.offsetOf,
    required this.onScrolled,
  });

  /// Steps in a row toward a target that is not mounted before the hold
  /// gives up.
  static const int maxSteps = 16;

  final ScrollPosition position;

  /// Id and content of the top-level block that holds the target. An id alone
  /// can name an unrelated block of another document.
  final String blockId;
  final Object contentIdentity;

  /// Row of the target in a block that splits into rows.
  final int? row;

  /// How far below the viewport top the target is held: what the end of the
  /// content, or a scroll to the nearest edge, left between the two.
  final double lead;

  /// Measures where the target is, or `null` while it is not mounted.
  final double? Function() offsetOf;
  final VoidCallback onScrolled;

  /// Steps taken so far toward a target that is not mounted, and the search
  /// that finds them.
  int steps = 0;
  _BlockSearch? search;
  bool _isMoving = false;

  void moveTo(double offset) {
    _isMoving = true;
    position.jumpTo(offset);
    _isMoving = false;
  }

  void handleScroll() {
    if (!_isMoving) {
      onScrolled();
    }
  }

  /// Ends the hold when a scroll starts, before it moves anything. One that
  /// starts past the end of the content is the physics springing back from
  /// where a layout left the position, which the next check settles.
  void handleScrolling() {
    if (position.isScrollingNotifier.value && !position.outOfRange) {
      onScrolled();
    }
  }
}

/// Bracketing search over mounted block extents that steps a scroll position
/// toward an unmounted block.
final class _BlockSearch {
  _BlockSearch({
    required this.visibleCount,
    required this.targetVisibleIdx,
    required this.position,
    required ({double low, double high})? Function() regionOf,
    // ignore: prefer_initializing_formals
  }) : _regionOf = regionOf,
       highIdx = visibleCount - 1,
       lowOffset = position.minScrollExtent,
       highOffset = position.maxScrollExtent;

  final int visibleCount;
  final int targetVisibleIdx;
  final ScrollPosition position;
  final ({double low, double high})? Function() _regionOf;

  /// Whether this search's brackets still describe a step toward the
  /// visible block [targetVisibleIdx] among [visibleCount] visible blocks.
  bool steersToward(int targetVisibleIdx, int visibleCount) =>
      this.targetVisibleIdx == targetVisibleIdx &&
      this.visibleCount == visibleCount;
  int lowIdx = 0;
  int highIdx;
  double lowOffset;
  double highOffset;

  double initialOffset(double fraction) {
    final ({double low, double high})? region = _regionOf();
    if (region != null) {
      lowOffset = region.low;
      highOffset = region.high;
    }
    final double ratio = visibleCount <= 1
        ? fraction
        : ((targetVisibleIdx + fraction) / visibleCount).clamp(0.0, 1.0);
    return (lowOffset + (highOffset - lowOffset) * ratio).clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
  }

  /// Next offset to try, or `null` when no further progress is possible.
  double? step(List<_MountedBlockMetrics> mounted, double fraction) {
    final double minExt = position.minScrollExtent;
    final double maxExt = position.maxScrollExtent;
    final ({double low, double high})? region = _regionOf();
    if (mounted.isEmpty) {
      if (region == null) {
        return null;
      }
      final double ratio = visibleCount <= 1
          ? fraction
          : ((targetVisibleIdx + fraction) / visibleCount).clamp(0.0, 1.0);
      final double candidate = (region.low + (region.high - region.low) * ratio)
          .clamp(minExt, maxExt);
      return (candidate - position.pixels).abs() < 0.5 ? null : candidate;
    }
    final double lowBound = region?.low ?? minExt;
    final double highBound = region?.high ?? maxExt;

    _MountedBlockMetrics minMounted = mounted.first;
    _MountedBlockMetrics maxMounted = mounted.first;
    for (int i = 1; i < mounted.length; i++) {
      final _MountedBlockMetrics item = mounted[i];
      if (item.visibleIndex < minMounted.visibleIndex) {
        minMounted = item;
      }
      if (item.visibleIndex > maxMounted.visibleIndex) {
        maxMounted = item;
      }
    }

    if (highIdx == visibleCount - 1) {
      highOffset = highBound;
    }

    double nextOffset;
    if (maxMounted.visibleIndex < targetVisibleIdx) {
      if (maxMounted.visibleIndex >= lowIdx) {
        lowIdx = maxMounted.visibleIndex;
        lowOffset = maxMounted.topOffset + maxMounted.height;
      }
      if (highIdx <= lowIdx || highOffset < lowOffset) {
        highIdx = visibleCount - 1;
        highOffset = highBound;
      }
      final double frac =
          (targetVisibleIdx - lowIdx) / math.max(1, highIdx - lowIdx);
      double candidate =
          lowOffset + frac * math.max(0.0, highOffset - lowOffset);
      final double minStep = math.max(position.viewportDimension * 0.5, 48.0);
      if (candidate <= position.pixels + 1.0 && highIdx < visibleCount - 1) {
        // Recover from stale upper brackets if earlier async widgets resized.
        highIdx = visibleCount - 1;
        highOffset = highBound;
        final double resetFrac =
            (targetVisibleIdx - lowIdx) / math.max(1, highIdx - lowIdx);
        candidate =
            lowOffset + resetFrac * math.max(0.0, highOffset - lowOffset);
      }
      if (candidate <= position.pixels + 1.0) {
        candidate = math.min(maxExt, position.pixels + minStep);
      }
      nextOffset = candidate.clamp(minExt, maxExt);
    } else if (minMounted.visibleIndex > targetVisibleIdx) {
      if (minMounted.visibleIndex <= highIdx) {
        highIdx = minMounted.visibleIndex;
        highOffset = minMounted.topOffset;
      }
      if (highIdx <= lowIdx || lowOffset > highOffset) {
        lowIdx = 0;
        lowOffset = lowBound;
      }
      final double frac =
          (targetVisibleIdx - lowIdx) / math.max(1, highIdx - lowIdx);
      double candidate =
          lowOffset + frac * math.max(0.0, highOffset - lowOffset);
      final double minStep = math.max(position.viewportDimension * 0.5, 48.0);
      if (candidate >= position.pixels - 1.0 && lowIdx > 0) {
        // Recover from stale lower brackets if earlier async widgets resized.
        lowIdx = 0;
        lowOffset = lowBound;
        final double resetFrac =
            (targetVisibleIdx - lowIdx) / math.max(1, highIdx - lowIdx);
        candidate =
            lowOffset + resetFrac * math.max(0.0, highOffset - lowOffset);
      }
      if (candidate >= position.pixels - 1.0) {
        candidate = math.max(minExt, position.pixels - minStep);
      }
      nextOffset = candidate.clamp(minExt, maxExt);
    } else {
      return null;
    }

    if ((nextOffset - position.pixels).abs() < 0.5) {
      return null;
    }
    return nextOffset;
  }
}

/// Package-internal helper returning the outer-to-inner AST block path to the
/// first block in `controller.document` defining anchor [slug], or `null` when
/// absent.
///
/// When the target lives inside the body of one or more [DetailsBlockNode]s,
/// each enclosing [DetailsBlockNode] appears before `path.last`. When the
/// target lives in a [DetailsBlockNode]'s summary, that [DetailsBlockNode]
/// is `path.last`.
List<MarkdownBlockNode>? findAnchorBlockPath(
  MarkdownController controller,
  String slug,
) {
  final String key = controller._anchorKey(slug);
  if (key.isEmpty) {
    return null;
  }
  return controller
      ._findAnchorPathInDocument(controller._resolvingAnchorKey(key))
      ?.path;
}

final class _MountedBlockMetrics {
  const _MountedBlockMetrics({
    required this.blockIndex,
    required this.visibleIndex,
    required this.blockId,
    required this.topOffset,
    required this.height,
  });

  final int blockIndex;
  final int visibleIndex;
  final String blockId;
  final double topOffset;
  final double height;

  /// Measured bottom offset of this block (exact for plain blocks and for
  /// virtualized lists whose final item is mounted; extrapolated otherwise).
  double get bottomOffset => topOffset + height;
}

/// A block that is a virtualized list, measured from the item rows mounted
/// for it.
///
/// [topOffset] and [height] span the whole list: exact when its first and last
/// item are mounted, extrapolated by [pitch] otherwise.
final class _MountedListMetrics extends _MountedBlockMetrics {
  _MountedListMetrics({
    required super.blockIndex,
    required super.visibleIndex,
    required super.blockId,
    required super.topOffset,
    required super.height,
    required this.items,
    required this.pitch,
    required this.hasLastItem,
  });

  /// Mounted item rows, ordered by item index.
  final List<_MountedItemMetrics> items;

  /// Mean height of a mounted item row, gap included.
  final double pitch;

  /// Whether the list's first item is mounted, so [topOffset] is measured
  /// rather than extrapolated from a later row.
  bool get hasFirstItem => items.first.itemIndex == 0;

  /// Whether the list's final item is mounted, so [bottomOffset] is measured
  /// rather than extrapolated from an earlier row.
  final bool hasLastItem;

  @override
  double get bottomOffset => hasLastItem
      ? items.last.topOffset + items.last.height
      : super.bottomOffset;

  /// The mounted row of item [index], or `null`.
  _MountedItemMetrics? itemAt(int index) {
    for (final _MountedItemMetrics item in items) {
      if (item.itemIndex == index) {
        return item;
      }
    }
    return null;
  }

  /// Whether [offset] lies within the region the mounted rows span, which
  /// tells rows measured at the present scroll position from rows left over
  /// from before a jump.
  ///
  /// When [hasLastItem] is `false`, offsets within `0.5` px of the last
  /// mounted row's bottom are excluded because row selection assigns
  /// `[bottom - 0.5, ...)` to the next unmounted item once it mounts. When
  /// [hasLastItem] is `true`, trailing clamping past the measured list end is
  /// handled by the block-level finality gate.
  bool coversOffset(double offset) {
    final _MountedItemMetrics last = items.last;
    return offset >= items.first.topOffset - 0.5 &&
        (hasLastItem || offset < last.topOffset + last.height - 0.5);
  }

  /// The mounted row crossing [offset]: the one with the greatest top at or
  /// above it, or the first row when [offset] lies above every row.
  _MountedItemMetrics itemAtOffset(double offset) {
    _MountedItemMetrics best = items.first;
    for (final _MountedItemMetrics item in items) {
      if (item.topOffset <= offset + 0.5 && item.topOffset >= best.topOffset) {
        best = item;
      }
    }
    return best;
  }

  /// Scroll offset that brings item [index] near the viewport top, estimated
  /// from the nearest mounted row, or `null` when it is already there.
  double? stepToward(int index, ScrollPosition position) {
    _MountedItemMetrics nearest = items.first;
    for (final _MountedItemMetrics item in items) {
      if ((item.itemIndex - index).abs() < (nearest.itemIndex - index).abs()) {
        nearest = item;
      }
    }
    final double next =
        (nearest.topOffset + (index - nearest.itemIndex) * pitch).clamp(
          position.minScrollExtent,
          position.maxScrollExtent,
        );
    return (next - position.pixels).abs() < 0.5 ? null : next;
  }
}

/// One mounted item row of a virtualized list.
final class _MountedItemMetrics {
  const _MountedItemMetrics({
    required this.itemId,
    required this.itemIndex,
    required this.topOffset,
    required this.height,
  });

  final String itemId;
  final int itemIndex;
  final double topOffset;
  final double height;
}

/// The kind of one placeholder of a leaf's content text, and the targets
/// that placeholder draws, in tree order.
typedef _TargetSlot = ({AtomKind kind, List<_LeafTarget> targets});

/// A mounted content leaf of a block, its content [text], the offsets of its
/// [placeholders] in that text, and one slot for each placeholder.
final class _LeafTarget {
  _LeafTarget(this.leaf, this.text, this.placeholders, this.slots);

  final MarkdownTextLeaf leaf;
  final String text;
  final List<int> placeholders;
  final List<_TargetSlot> slots;

  /// The leaf and the pieces its placeholders draw, for [placeNestedPieces].
  LeafPiece get piece => LeafPiece(text, <PlaceholderSlot>[
    for (final _TargetSlot slot in slots)
      PlaceholderSlot(slot.kind, <LeafPiece>[
        for (final _LeafTarget nested in slot.targets) nested.piece,
      ]),
  ], placeholderOffsets: placeholders);
}

/// The mounted text leaves of one stretch `[from, to)` of a block's rendered
/// text, nested ones included, in tree order, with the placement of each.
///
/// [placements] runs beside [leaves]: an entry is `null` where the leaf's
/// level did not place, and the list is `null` when the group's top level
/// did not place. Placements are in the block's rendered offsets.
///
/// [hostContext] is the context the group is built from, the row host its
/// leaves sit under: the block's context for a group over the whole block,
/// and the row's context for a group over one row of a block split into
/// rows.
final class _LeafGroup {
  const _LeafGroup(
    this.leaves,
    this.placements,
    this.from,
    this.to,
    this.hostContext,
  );

  final List<MarkdownTextLeaf> leaves;
  final List<PlacedPiece?>? placements;
  final int from;
  final int to;
  final BuildContext hostContext;
}

/// The split row a place resolves to, or `null` for the whole block, and the
/// fraction of that row or block.
typedef _ItemPlace = ({MarkdownRowDescriptor? row, double fraction});

/// The rows a host's row table gives one split top-level block.
final class _SplitRows {
  _SplitRows(this.table, this.firstRow, this.count);

  /// The host's row table.
  final MarkdownRowTable table;

  /// Row of the block's first row in [table].
  final int firstRow;

  /// Number of rows of the block.
  final int count;

  /// The block's row at [rowInBlock].
  MarkdownRowDescriptor rowAt(int rowInBlock) =>
      table.rows[firstRow + rowInBlock];

  /// Position among the block's rows of the row that builds the block whose
  /// id is [id], or `null` when no row of the block builds it.
  int? rowInBlockOf(String id) {
    final int? row = table.rowOfId(id);
    if (row == null || row < firstRow || row >= firstRow + count) {
      return null;
    }
    final MarkdownRowDescriptor descriptor = table.rows[row];
    return descriptor.builds(id) ? descriptor.rowInBlock : null;
  }

  /// The deepest row of the block that [path], which starts at the block,
  /// passes through, or `null` when [path] passes through none.
  MarkdownRowDescriptor? rowOfPath(List<MarkdownBlockNode> path) {
    for (int i = path.length - 1; i >= 1; i--) {
      final int? k = rowInBlockOf(path[i].blockId);
      if (k != null && rowAt(k).path.length == i + 1) {
        return rowAt(k);
      }
    }
    return null;
  }
}
