import 'dart:math' as math;
import 'dart:typed_data' show Float64List;

import 'package:flutter/foundation.dart'
    show
        ValueListenable,
        ValueNotifier,
        listEquals,
        precisionErrorTolerance,
        visibleForTesting;
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:markdown_engine/markdown_engine.dart';
// ignore: implementation_imports
import 'package:markdown_engine/src/float_hosts.dart' show floatHostIndicesOf;

import 'block_anchor_registry.dart';
import 'block_decorations.dart';
import 'block_gap.dart' show RowBottomSpacingCache, topLevelBlockBottomSpacing;
import 'block_renderer.dart';
import 'block_scope.dart';
import 'block_selection.dart';
import 'container_rows.dart';
import 'controller.dart';
import 'delegates.dart';
import 'fast_text.dart';
import 'find_text.dart' show findDrawingOf;
import 'float_flow.dart'
    show
        MarkdownFlowBox,
        endFloatReachAt,
        flowChildOf,
        hitTestRowFloats,
        layoutRowAroundFloats,
        maxFloatReachRows,
        rowHostsFloats,
        rowMayReceiveFloats,
        topLevelChainStartOf,
        topLevelRowConstraints;
import 'render_options.dart';
import 'row_repaint.dart';
import 'row_stops.dart';
import 'scroll_focus_reveal.dart'
    show ScrollFocusReveal, ScrollFocusRevealScope;
import 'theme.dart';

/// Package-internal scope supplying active-stream status and per-block
/// listenables to [SliverMarkdownDocument] without triggering full sliver
/// rebuilds on mid-block token appends.
final class MarkdownStreamingHostScope extends InheritedWidget {
  /// Creates a [MarkdownStreamingHostScope].
  const MarkdownStreamingHostScope({
    super.key,
    required this.streamIdentity,
    this.slotListenableFor,
    this.blockRegistry,
    required super.child,
  });

  /// The stream of the enclosing view, whose value is whether it is live, or
  /// `null` on non-streaming views.
  final MarkdownStreamIdentity? streamIdentity;

  /// Optional provider returning a per-block listenable keyed by
  /// [topLevelSlotIdOf].
  final ValueListenable<MarkdownBlockNode> Function(MarkdownBlockNode block)?
  slotListenableFor;

  /// Controller that only records the mounted top-level blocks of a view that
  /// has no [MarkdownController] of its own, or `null`.
  final MarkdownController? blockRegistry;

  /// Retrieves the closest [MarkdownStreamingHostScope] without registering
  /// an inherited dependency (callbacks are stable across the view's lifetime).
  static MarkdownStreamingHostScope? readOnly(BuildContext context) {
    return context.getInheritedWidgetOfExactType<MarkdownStreamingHostScope>();
  }

  @override
  bool updateShouldNotify(MarkdownStreamingHostScope oldWidget) =>
      !identical(streamIdentity, oldWidget.streamIdentity) ||
      slotListenableFor != oldWidget.slotListenableFor ||
      !identical(blockRegistry, oldWidget.blockRegistry);
}

/// Package-internal interface of a state that can supply the live visible block
/// range of the Markdown content it hosts.
abstract interface class BlockVisibilityLookupHost {
  /// Returns the live visible-block range of this host, or `null` when an
  /// enclosing host owns it.
  ValueListenable<MarkdownBlockRange>? resolveVisibleBlocks();
}

/// Scope exposing the live [MarkdownBlockRange] of top-level blocks currently
/// visible in the enclosing Markdown viewport.
///
/// Builders read the range of the Markdown view or sliver that hosts them with
/// [MarkdownBlockVisibility.of] without mounting this widget; mounting it
/// provides [visibleBlocks] to its subtree explicitly.
///
/// Without a [MarkdownController] on the host, the first read starts the
/// tracking, so the range is [MarkdownBlockRange.empty] until the frame after
/// that read has registered the mounted blocks.
final class MarkdownBlockVisibility extends InheritedWidget {
  /// Creates a [MarkdownBlockVisibility] providing [visibleBlocks] to [child].
  const MarkdownBlockVisibility({
    super.key,
    required this.visibleBlocks,
    required super.child,
  });

  /// Live range of top-level blocks in view, notifying only when a block
  /// enters or leaves the viewport.
  final ValueListenable<MarkdownBlockRange> visibleBlocks;

  /// Returns the live range of the nearest enclosing [MarkdownBlockVisibility]
  /// or Markdown host without registering a rebuild dependency on [context],
  /// or `null` when [context] has no enclosing Markdown host.
  static ValueListenable<MarkdownBlockRange>? maybeOf(BuildContext context) {
    final MarkdownBlockVisibility? scope = context
        .getInheritedWidgetOfExactType<MarkdownBlockVisibility>();
    if (scope != null) {
      return scope.visibleBlocks;
    }
    ValueListenable<MarkdownBlockRange>? found;
    context.visitAncestorElements((Element element) {
      if (element is StatefulElement) {
        final State<StatefulWidget> state = element.state;
        if (state is BlockVisibilityLookupHost) {
          found = (state as BlockVisibilityLookupHost).resolveVisibleBlocks();
          if (found != null) {
            return false;
          }
        }
      }
      return true;
    });
    return found;
  }

  /// Like [maybeOf], throwing a [FlutterError] when [context] has no
  /// enclosing Markdown host.
  static ValueListenable<MarkdownBlockRange> of(BuildContext context) {
    final ValueListenable<MarkdownBlockRange>? found = maybeOf(context);
    if (found == null) {
      throw FlutterError(
        'MarkdownBlockVisibility.of() called with a context that has no '
        'enclosing MarkdownView or SliverMarkdownDocument.',
      );
    }
    return found;
  }

  @override
  bool updateShouldNotify(MarkdownBlockVisibility oldWidget) =>
      !identical(visibleBlocks, oldWidget.visibleBlocks);
}

/// Virtualized sliver rendering sliver rows of a [MarkdownDocument] (each
/// top-level block, or each item row of a top-level list virtualized by
/// [MarkdownRenderOptions.virtualizeContainerItems]) on demand via
/// [SliverChildBuilderDelegate], keyed by [MarkdownBlockNode.blockId] for
/// state preservation across incremental edits, or in a stream by the type and
/// the start of the block, which stay as it settles.
///
/// Under a `SelectionArea` each mounted sliver row registers at most one
/// selectable with the enclosing registrar: a row holding several selectable
/// leaves mounts them under a selection container of its own, so an edit inside
/// the row re-sorts only that row. A paragraph that holds a selection stays
/// mounted while a drag scrolls past it.
final class SliverMarkdownDocument extends StatefulWidget {
  /// Creates a [SliverMarkdownDocument].
  const SliverMarkdownDocument({
    super.key,
    required this.document,
    this.theme,
    this.delegates = const MarkdownBuilderDelegates(),
    this.renderOptions = const MarkdownRenderOptions(),
    this.controller,
    this.showFrontmatter = true,
    this.padding,
    this.addAutomaticKeepAlives = true,
    this.addRepaintBoundaries = true,
    this.remoteImagesApproved = false,
    this.onRequestLoadRemoteImages,
    this.startBlockIndex = 0,
    this.endBlockIndex,
    this.trailingBlockSpacing = false,
    this.streamingNormalizedSource,
    this.blockDecorations,
  });

  /// Parsed immutable [MarkdownDocument] whose blocks are lazily materialized.
  final MarkdownDocument document;

  /// Optional theme overriding the ambient [MarkdownTheme].
  final MarkdownThemeData? theme;

  /// Pluggable builders and security callbacks for links, math, diagrams, code,
  /// and images.
  final MarkdownBuilderDelegates delegates;

  /// Render-only options controlling sliver presentation and stream-end
  /// following without re-parsing [document].
  final MarkdownRenderOptions renderOptions;

  /// Optional [MarkdownController] receiving anchor and block registrations.
  final MarkdownController? controller;

  /// Whether leading [FrontmatterNode] metadata cards are shown.
  final bool showFrontmatter;

  /// Optional outer padding wrapped around the sliver via [SliverPadding].
  final EdgeInsetsGeometry? padding;

  /// Whether off-screen block widgets are kept alive automatically.
  ///
  /// Defaults to `true` so `_SelectionKeepAlive` preserves active off-screen
  /// drag selections cleanly across sliver scrolling.
  final bool addAutomaticKeepAlives;

  /// Whether each sliver row (each top-level block, or each item row of a list
  /// virtualized by [MarkdownRenderOptions.virtualizeContainerItems]) is
  /// wrapped in a [RepaintBoundary].
  final bool addRepaintBoundaries;

  /// Whether remote images have been approved locally in
  /// [MarkdownImagePolicy.ask] mode.
  final bool remoteImagesApproved;

  /// Optional callback invoked when the user requests loading remote images.
  final VoidCallback? onRequestLoadRemoteImages;

  /// Inclusive starting index inside `document.blocks` for sliced rendering.
  final int startBlockIndex;

  /// Optional exclusive ending index inside `document.blocks` for sliced
  /// rendering (`null` renders through the end of `document.blocks`).
  final int? endBlockIndex;

  /// Whether the final block in this sliver appends `theme.blockSpacing` below
  /// it (for example when followed by an active streaming tail sliver).
  final bool trailingBlockSpacing;

  /// Marks this sliver as actively streaming when non-null (for standalone
  /// slivers outside `MarkdownView.streaming`), keeping unclosed fenced
  /// Mermaid blocks (`!node.isFenceClosed`) on their streaming preview card
  /// until their fence closes or [streamingNormalizedSource] becomes `null`.
  final String? streamingNormalizedSource;

  /// Blocks to mark with a host-painted decoration, or `null` (the default)
  /// for none. With `null` the sliver builds, lays out and paints exactly as
  /// it would without this parameter.
  ///
  /// When set, every top-level row and every block built inside another
  /// block is wrapped in one layout-transparent render box, and a change of
  /// the decorated ids only repaints; see [MarkdownBlockDecorations].
  final MarkdownBlockDecorations? blockDecorations;

  /// Returns the visible top-level blocks for [document] honoring
  /// [showFrontmatter] and optional `[startBlockIndex, endBlockIndex)` slice
  /// bounds.
  static List<MarkdownBlockNode> visibleBlocksFor(
    MarkdownDocument document, {
    required bool showFrontmatter,
    int startBlockIndex = 0,
    int? endBlockIndex,
  }) {
    final List<MarkdownBlockNode> allBlocks = document.blocks;
    final int clampedStart = startBlockIndex.clamp(0, allBlocks.length);
    final int clampedEnd = (endBlockIndex ?? allBlocks.length).clamp(
      clampedStart,
      allBlocks.length,
    );
    final List<MarkdownBlockNode> slice =
        (clampedStart == 0 && clampedEnd == allBlocks.length)
        ? allBlocks
        : allBlocks.sublist(clampedStart, clampedEnd);

    if (showFrontmatter || slice.isEmpty) {
      return slice;
    }
    if (document.frontmatter == null && slice.first is! FrontmatterNode) {
      return slice;
    }
    if (slice.first is! FrontmatterNode &&
        !slice.any((MarkdownBlockNode b) => b is FrontmatterNode)) {
      return slice;
    }
    return slice
        .where((MarkdownBlockNode b) => b is! FrontmatterNode)
        .toList(growable: false);
  }

  @override
  State<SliverMarkdownDocument> createState() => _SliverMarkdownDocumentState();
}

final class _SliverMarkdownDocumentState extends State<SliverMarkdownDocument>
    implements
        BlockSpanLookupHost,
        BlockVisibilitySource,
        BlockVisibilityLookupHost,
        BlockAnchorHostDebug,
        MarkdownStopRows {
  late List<MarkdownBlockNode> _visibleBlocks;
  Map<String, int>? _idToIndex;
  VisibleBlocks? _visibleBlocksReader;
  MarkdownThemeData? _ambientTheme;
  MarkdownRenderEnvironment? _ambientEnvironment;

  Widget? _cachedSliver;
  MarkdownBlockRenderContext? _cachedRenderContext;
  EdgeInsetsGeometry? _cachedPadding;
  bool? _cachedTrailingBlockSpacing;
  bool? _cachedKeepAlives;
  bool? _cachedRepaintBoundaries;
  bool? _cachedAdaptiveRows;
  bool? _cachedStreamLive;

  /// The activity of the stream whose host gives this sliver its block
  /// slots, followed so the sliver builds its rows once the stream ends.
  ValueListenable<bool>? _streamActivity;

  /// The stream this sliver draws blocks of, the enclosing view's before its
  /// own, or `null` when it draws a static document.
  MarkdownStreamIdentity? get _stream =>
      (mounted
          ? MarkdownStreamingHostScope.readOnly(context)?.streamIdentity
          : null) ??
      _widgetStream;

  MarkdownBlockRenderContext? _blockCacheContext;

  /// Whether `copyTextStyle` is rendered, and the container rule that goes
  /// with it, both chosen when the render context changes.
  bool _copiesRenderedBlocks = false;
  MarkdownSelectionContainerRule _containerRule =
      blockNeedsOwnSelectionContainer;
  final Map<String, CachedBlockEntry> _cachedBlockNodes =
      <String, CachedBlockEntry>{};
  final RowBottomSpacingCache _rowBottomSpacings = RowBottomSpacingCache();
  Map<String, RootBlockSpanHandle>? _spanHandles;
  RetiredSpanHandleTracker? _retiredSpanHandles;
  MarkdownBlockSelectionBook? _selectionBook;
  ValueNotifier<bool>? _widgetStreamActiveNotifier;
  MarkdownStreamIdentity? _widgetStream;
  final _MarkdownSliverExtentCache _extentCache = _MarkdownSliverExtentCache();

  /// Whether [_extentCache] counts the rows of a row table, and not blocks.
  bool _extentsBySplitRows = false;
  MarkdownStreamEndFollower? _standaloneStreamEndFollower;
  bool _standaloneFollowActive = false;
  MarkdownController? _attachedController;
  VoidCallback? _layoutSettledCallback;
  _RenderMarkdownSliverList? _listRender;
  MarkdownController? _blockRegistry;

  // Row state: all null unless some visible block splits into rows under a
  // virtualizing render option, or a run of visible blocks that may share
  // one link is one row.
  MarkdownRowTable? _rows;
  Map<String, _ItemCacheEntry>? _cachedItemNodes;

  /// The rows built for runs of top-level blocks that share one link, keyed
  /// by the id of each run's first block.
  Map<String, _RunCacheEntry>? _cachedRunRows;
  MarkdownBlockSelectionBook? _itemSelectionBook;
  Map<String, ({Object identity, MarkdownListRowPlan plan})>? _listPlans;

  /// The plan of the rows under each split block, keyed by the id of the
  /// block that holds the rows, with the content identities of the row's
  /// ancestors it was built from.
  Map<String, ({List<Object> identities, MarkdownRowPlan plan})>? _rowPlans;
  MarkdownController? _virtualHostController;
  MarkdownRowTable? _virtualHostTable;

  // Block anchors: the registry exists while a controller jumps this sliver
  // with `alignNestedBlocks` or a decoration hook is set; the controller is
  // the jump controller it is registered with, or null.
  MarkdownBlockAnchorRegistry? _anchorRegistry;
  MarkdownController? _anchorController;

  @override
  @visibleForTesting
  int get debugAnchorRegistryCount => _anchorRegistry == null ? 0 : 1;

  @override
  @visibleForTesting
  MarkdownBlockAnchorRegistry? get debugAnchorRegistry => _anchorRegistry;

  /// Whether this sliver has, or may need, an anchor registry; read in the
  /// lifecycle methods only.
  bool get _mayHoldAnchorRegistry =>
      widget.renderOptions.alignNestedBlocks ||
      widget.blockDecorations != null ||
      _anchorRegistry != null;

  @override
  @visibleForTesting
  int get debugSpanHandleCount =>
      (_spanHandles?.length ?? 0) + (_retiredSpanHandles?.entries.length ?? 0);

  @override
  bool get usesOwnBlockKey => false;

  @override
  BuildContext? get hostContext => mounted ? context : null;

  @override
  String? get firstRenderedBlockId =>
      _visibleBlocks.isEmpty ? null : _visibleBlocks.first.blockId;

  @override
  String? get lastRenderedBlockId =>
      _visibleBlocks.isEmpty ? null : _visibleBlocks.last.blockId;

  @override
  void setLayoutSettledCallback(VoidCallback? callback) {
    _layoutSettledCallback = callback;
    if (callback == null) {
      _listRender?.onLayoutSettled = null;
      return;
    }
    if (!_applyLayoutSettledCallback()) {
      // The sliver list does not exist yet while this state initializes, so
      // the callback is applied once the first frame has built it.
      WidgetsBinding.instance.addPostFrameCallback(
        (Duration _) => _applyLayoutSettledCallback(),
      );
    }
  }

  @override
  double? startAtBlock(String blockId) {
    final MarkdownRowTable? rows = _rows;
    int? row;
    if (rows != null) {
      row = rows.rowOfId(blockId);
    } else {
      final int index = _visibleBlocks.indexWhere(
        (MarkdownBlockNode block) => block.blockId == blockId,
      );
      row = index < 0 ? null : index;
    }
    return row == null ? null : _findListRender()?.startAtRow(row);
  }

  /// Hands [_layoutSettledCallback] to the sliver list's render object and
  /// returns whether the render object was found.
  bool _applyLayoutSettledCallback() {
    final _RenderMarkdownSliverList? list = _findListRender();
    if (list == null) {
      return false;
    }
    _listRender = list;
    list.onLayoutSettled = _layoutSettledCallback;
    return true;
  }

  /// The render object of the sliver list, or `null` before it is built.
  _RenderMarkdownSliverList? _findListRender() {
    if (!mounted) {
      return null;
    }
    RenderObject? ro = context.findRenderObject();
    while (ro != null && ro is! _RenderMarkdownSliverList) {
      RenderObject? next;
      ro.visitChildren((RenderObject child) {
        next ??= child;
      });
      ro = next;
    }
    return ro as _RenderMarkdownSliverList?;
  }

  @override
  ValueListenable<MarkdownBlockRange>? resolveVisibleBlocks() {
    final MarkdownController? controller = widget.controller;
    if (controller != null) {
      return controller.visibleBlocks;
    }
    if (MarkdownStreamingHostScope.readOnly(context) != null) {
      return null;
    }
    MarkdownController? registry = _blockRegistry;
    if (registry == null) {
      registry = _blockRegistry = MarkdownController(
        initialDocument: widget.document,
      );
      registry.updateDocument(
        widget.document,
        showFrontmatter: widget.showFrontmatter,
      );
      attachControllerHostSource(registry, this);
      WidgetsBinding.instance.addPostFrameCallback((Duration _) {
        if (mounted) {
          setState(() {
            _cachedSliver = null;
          });
        }
      });
    }
    return registry.visibleBlocks;
  }

  /// Creates, keeps or drops the anchor registry, sets its decoration hook,
  /// and moves its registration to the controller that jumps this sliver.
  ///
  /// The registry exists while a jump controller or a decoration hook does.
  /// The jump controller is [SliverMarkdownDocument.controller], or the
  /// controller an enclosing `MarkdownView` makes to restore its initial
  /// place, under `alignNestedBlocks`; only it measures this sliver's
  /// anchors, so a registry kept for decorations alone is registered with
  /// no controller. A controller that only records visible blocks never
  /// jumps, so it gets no registration.
  void _syncAnchorRegistry() {
    final MarkdownController? jumpController =
        widget.renderOptions.alignNestedBlocks
        ? (widget.controller ?? _initialPlaceRegistry())
        : null;
    final MarkdownBlockDecorations? decorations = widget.blockDecorations;
    final MarkdownController? previous = _anchorController;
    MarkdownBlockAnchorRegistry? registry = _anchorRegistry;
    if (previous != null && !identical(previous, jumpController)) {
      setControllerAnchorRegistry(previous, registry!, enabled: false);
      _anchorController = null;
    }
    if (jumpController == null && decorations == null) {
      registry?.update(null);
      _anchorRegistry = null;
      return;
    }
    registry ??= _anchorRegistry = MarkdownBlockAnchorRegistry();
    // A switch between no hook and a hook changes which builder wraps the
    // rows; the render context stays equal when the registry stays, so the
    // cached sliver is dropped here.
    if (registry.update(decorations)) {
      _cachedSliver = null;
    }
    if (jumpController != null &&
        !identical(_anchorController, jumpController)) {
      setControllerAnchorRegistry(jumpController, registry, enabled: true);
      _anchorController = jumpController;
    }
  }

  /// The controller an enclosing `MarkdownView` made to restore its initial
  /// place, or `null`.
  MarkdownController? _initialPlaceRegistry() {
    final MarkdownController? registry = MarkdownStreamingHostScope.readOnly(
      context,
    )?.blockRegistry;
    return registry != null && controllerRestoresInitialPlace(registry)
        ? registry
        : null;
  }

  void _attachToController(MarkdownController? controller) {
    _attachedController = controller;
    if (controller != null) {
      attachControllerHostSource(controller, this);
    }
  }

  void _syncControllerDocument() {
    final MarkdownController? controller = widget.controller;
    if (controller != null) {
      recordFindDrawing(controller, findDrawingOf(widget.delegates));
      if ((!identical(controller.document, widget.document) ||
              controller.showFrontmatter != widget.showFrontmatter) &&
          MarkdownStreamingHostScope.readOnly(context) == null) {
        controller.updateDocument(
          widget.document,
          showFrontmatter: widget.showFrontmatter,
        );
      }
    }
    _blockRegistry?.updateDocument(
      widget.document,
      showFrontmatter: widget.showFrontmatter,
    );
  }

  @override
  ValueListenable<SourceSpan>? resolveTopLevelSpanForBlockId(String? blockId) {
    return _resolveOrCreateSpanHandle(blockId)?.listenable;
  }

  RootBlockSpanHandle? _resolveOrCreateSpanHandle(
    String? blockId, {
    MarkdownBlockNode? fallbackNode,
  }) {
    if (blockId == null) {
      return null;
    }
    final RootBlockSpanHandle? existing = _spanHandles?[blockId];
    if (existing != null) {
      return existing;
    }
    final RootBlockSpanHandle? revived = _retiredSpanHandles?.take(blockId);
    if (revived != null) {
      (_spanHandles ??= <String, RootBlockSpanHandle>{})[blockId] = revived;
      final CachedBlockEntry? cached = _cachedBlockNodes[blockId];
      if (cached != null) {
        revived.updateNode(cached.node, nextBlockIndex: cached.blockIndex);
      } else {
        final int? index = _visibleIndexOf(blockId);
        if (index != null) {
          revived.updateNode(_visibleBlocks[index], nextBlockIndex: index);
        } else if (fallbackNode != null) {
          revived.updateNode(fallbackNode, nextBlockIndex: -1);
        }
      }
      return revived;
    }
    final CachedBlockEntry? cached = _cachedBlockNodes[blockId];
    if (cached != null) {
      return (_spanHandles ??= <String, RootBlockSpanHandle>{})[blockId] =
          RootBlockSpanHandle(cached.node, blockIndex: cached.blockIndex);
    }
    final int? index = _visibleIndexOf(blockId);
    if (index != null) {
      return (_spanHandles ??= <String, RootBlockSpanHandle>{})[blockId] =
          RootBlockSpanHandle(_visibleBlocks[index], blockIndex: index);
    }
    if (fallbackNode != null) {
      return (_spanHandles ??= <String, RootBlockSpanHandle>{})[blockId] =
          RootBlockSpanHandle(fallbackNode, blockIndex: -1);
    }
    return null;
  }

  void _followStreamActivity(ValueListenable<bool>? activity) {
    if (identical(activity, _streamActivity)) {
      return;
    }
    _streamActivity?.removeListener(_handleStreamActivity);
    _streamActivity = activity;
    activity?.addListener(_handleStreamActivity);
  }

  void _handleStreamActivity() {
    if (mounted) {
      setState(() {
        _cachedSliver = null;
      });
    }
  }

  void _syncWidgetStreamActiveNotifier() {
    final bool active = widget.streamingNormalizedSource != null;
    if (active) {
      final ValueNotifier<bool>? existing = _widgetStreamActiveNotifier;
      if (existing == null) {
        _widgetStream = MarkdownStreamIdentity(
          _widgetStreamActiveNotifier = ValueNotifier<bool>(true),
        );
      } else if (!existing.value) {
        existing.value = true;
      }
    } else if (_widgetStreamActiveNotifier != null &&
        _widgetStreamActiveNotifier!.value) {
      _widgetStreamActiveNotifier!.value = false;
    }
  }

  @override
  void initState() {
    super.initState();
    _syncWidgetStreamActiveNotifier();
    _rebuildIndexCache();
    _attachToController(widget.controller);
    _syncControllerDocument();
    if (_mayHoldAnchorRegistry) {
      _syncAnchorRegistry();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _ambientTheme = widget.theme == null ? MarkdownTheme.of(context) : null;
    _ambientEnvironment = MarkdownRenderEnvironment.resolve(context);
    _cachedSliver = null;
    // The theme and environment lay the rows out: a row built without a
    // stop may draw one under the new ones.
    _stopSettings = null;
    final ScrollFocusReveal? reveal = ScrollFocusRevealScope.maybeOf(context);
    if (!identical(reveal, _reveal)) {
      _reveal?.removeRows(this);
      _reveal = reveal?..addRows(this);
    }
  }

  /// The Tab reveal of the scrolling view this sliver's rows are in, which
  /// reads them through [MarkdownStopRows].
  ScrollFocusReveal? _reveal;

  /// The row table the list builds its rows from, or `null` while each row
  /// is one of [_listBlocks].
  MarkdownRowTable? _listRows;

  /// The visible blocks the list builds its rows from.
  List<MarkdownBlockNode> _listBlocks = const <MarkdownBlockNode>[];

  /// Whether the list builds its rows from the slots of a live stream, whose
  /// blocks change while the list stays.
  bool _listLive = false;

  /// Whether each row may hold a focus stop, read once per row list and
  /// settings, and the rows built and found without one.
  final RowStopBook _stopBook = RowStopBook();

  /// The settings [_stopBook] reads rows under, or `null` until read again
  /// after a setting that decides a row's stops, or its layout, changed.
  RowStopSettings? _stopSettings;

  RowStopSettings get _stopSettingsNow => _stopSettings ??= RowStopSettings(
    delegates: bindDocumentImagePolicy(
      widget.delegates,
      widget.document.options,
    ),
    urlPolicy: widget.delegates.resolveUrlPolicy(
      widget.document.options.urlPolicy,
    ),
    remoteImagesApproved: widget.remoteImagesApproved,
    documentOptions: widget.document.options,
  );

  /// The width the rows lay out at, or `null` while none is laid out.
  double? get _stopRowsWidth {
    final _RenderMarkdownSliverList? list = _laidOutList;
    return list == null || list.geometry == null
        ? null
        : list.constraints.crossAxisExtent;
  }

  /// The sliver list that lays the rows out, or `null` while none is.
  _RenderMarkdownSliverList? get _laidOutList {
    if (!mounted) {
      return null;
    }
    RenderObject? ro = context.findRenderObject();
    while (ro != null && ro is! _RenderMarkdownSliverList) {
      if (ro is! RenderSliverPadding) {
        return null;
      }
      ro = ro.child;
    }
    return ro is _RenderMarkdownSliverList && ro.attached ? ro : null;
  }

  @override
  RenderSliver? get stopRowsSliver => _laidOutList;

  @override
  int get stopRowCount =>
      _laidOutList == null ? 0 : _listRows?.rowCount ?? _listBlocks.length;

  @override
  bool rowMayHoldStop(int row) {
    // A decoration may draw a control around any block, a live slot's block
    // changes under the same list, and rows not laid out have no width.
    final double? width = _stopRowsWidth;
    if (widget.blockDecorations != null || _listLive || width == null) {
      return true;
    }
    final RowStopSettings settings = _stopSettingsNow;
    final MarkdownRowTable? rows = _listRows;
    return rows == null
        ? _stopBook.mayHoldStop(
            _listBlocks,
            settings,
            _listBlocks.length,
            row,
            width,
            (int row) => blockMayHoldStop(_listBlocks[row], settings),
          )
        : _stopBook.mayHoldStop(
            rows,
            settings,
            rows.rowCount,
            row,
            width,
            (int row) => rowBlocksMayHoldStop(rows.rows[row], settings),
          );
  }

  @override
  void recordNoStop(int row) {
    final double? width = _stopRowsWidth;
    if (widget.blockDecorations != null || _listLive || width == null) {
      return;
    }
    final MarkdownRowTable? rows = _listRows;
    _stopBook.recordNoStop(
      rows ?? _listBlocks,
      _stopSettingsNow,
      rows?.rowCount ?? _listBlocks.length,
      row,
      width,
    );
  }

  @override
  int? rowDrawing(RenderObject object) {
    final _RenderMarkdownSliverList? list = _laidOutList;
    if (list == null) {
      return null;
    }
    RenderObject child = object;
    RenderObject? parent = child.parent;
    while (parent != null && !identical(parent, list)) {
      child = parent;
      parent = child.parent;
    }
    final ParentData? data = child.parentData;
    return parent != null && data is SliverMultiBoxAdaptorParentData
        ? data.index
        : null;
  }

  @override
  List<({int row, RenderBox box})> get laidOutRows {
    final _RenderMarkdownSliverList? list = _laidOutList;
    if (list == null) {
      return const <({int row, RenderBox box})>[];
    }
    return <({int row, RenderBox box})>[
      for (
        RenderBox? box = list.firstChild;
        box != null;
        box = list.childAfter(box)
      )
        if (box.hasSize) (row: list.indexOf(box), box: box),
    ];
  }

  @override
  void didUpdateWidget(SliverMarkdownDocument oldWidget) {
    super.didUpdateWidget(oldWidget);
    carryNestingFacts(oldWidget.document, widget.document);
    if (oldWidget.delegates != widget.delegates ||
        oldWidget.remoteImagesApproved != widget.remoteImagesApproved ||
        oldWidget.document.options != widget.document.options ||
        !identical(oldWidget.theme, widget.theme) ||
        oldWidget.renderOptions != widget.renderOptions) {
      _stopSettings = null;
    }
    _syncWidgetStreamActiveNotifier();
    if (!identical(_attachedController, widget.controller)) {
      final MarkdownController? previous = _attachedController;
      if (previous != null) {
        detachControllerHostSource(previous, this);
      }
      _attachToController(widget.controller);
      if (_virtualHostController != null) {
        _syncVirtualHost(null);
        _cachedSliver = null;
      }
    }
    _syncControllerDocument();
    if (_mayHoldAnchorRegistry) {
      _syncAnchorRegistry();
    }
    if (!identical(oldWidget.document, widget.document) ||
        oldWidget.showFrontmatter != widget.showFrontmatter ||
        oldWidget.startBlockIndex != widget.startBlockIndex ||
        oldWidget.endBlockIndex != widget.endBlockIndex) {
      if (oldWidget.showFrontmatter != widget.showFrontmatter ||
          oldWidget.document.options != widget.document.options) {
        _visibleBlocksReader = null;
      }
      final List<MarkdownBlockNode> nextBlocks =
          SliverMarkdownDocument.visibleBlocksFor(
            widget.document,
            showFrontmatter: widget.showFrontmatter,
            startBlockIndex: widget.startBlockIndex,
            endBlockIndex: widget.endBlockIndex,
          );
      if (!blockListsIdentical(_visibleBlocks, nextBlocks)) {
        final List<MarkdownBlockNode> prevBlocks = _visibleBlocks;
        _visibleBlocks = nextBlocks;
        _idToIndex = null;
        _visibleBlocksReader = null;
        _cachedSliver = null;
        if (_rows != null) {
          _reconcileContainerRows();
        } else {
          _carryExtents(
            prevBlocks.length,
            nextBlocks.length,
            (int previous, int next) => identical(
              prevBlocks[previous].contentIdentity,
              nextBlocks[next].contentIdentity,
            ),
          );
        }
        final bool hasActiveHandles =
            _spanHandles != null && _spanHandles!.isNotEmpty;
        final bool hasRetiredHandles =
            _retiredSpanHandles != null && _retiredSpanHandles!.isNotEmpty;
        final bool hasSelectionState =
            _selectionBook != null && !_selectionBook!.isEmpty;
        if (_cachedBlockNodes.isNotEmpty ||
            hasActiveHandles ||
            hasRetiredHandles ||
            hasSelectionState) {
          final RetiredSpanHandleTracker? tracker = hasActiveHandles
              ? (_retiredSpanHandles ??= RetiredSpanHandleTracker())
              : _retiredSpanHandles;
          reconcileCachedBlocksAndSpanHandles(
            prevBlocks: prevBlocks,
            nextBlocks: _visibleBlocks,
            cachedBlockNodes: _cachedBlockNodes,
            spanHandles: _spanHandles,
            retiredSpanHandles: tracker,
            selectionBook: _selectionBook,
            stream: _stream,
          );
          _rowBottomSpacings.retainWhere(_cachedBlockNodes.containsKey);
        }
        if (_visibleBlocks.isEmpty) {
          _standaloneStreamEndFollower?.resetPin();
        } else {
          _standaloneStreamEndFollower?.scheduleFollow();
        }
        if (_layoutSettledCallback != null) {
          WidgetsBinding.instance.addPostFrameCallback(
            (Duration _) => _applyLayoutSettledCallback(),
          );
        }
      }
    }
    if (oldWidget.renderOptions != widget.renderOptions) {
      _cachedSliver = null;
      if (_rows != null &&
          oldWidget.renderOptions.virtualizeContainerItems !=
              widget.renderOptions.virtualizeContainerItems) {
        _rows = null;
        _cachedItemNodes?.clear();
        _cachedRunRows?.clear();
        _listPlans?.clear();
        _rowPlans?.clear();
        _itemSelectionBook?.clear();
        _extentCache.resetForBlocks(_visibleBlocks.length);
        _syncVirtualHost(null);
      }
      if (!widget.renderOptions.followStreamEnd &&
          _standaloneStreamEndFollower != null) {
        _standaloneStreamEndFollower!.dispose();
        _standaloneStreamEndFollower = null;
        _standaloneFollowActive = false;
      }
    }
    if (oldWidget.trailingBlockSpacing != widget.trailingBlockSpacing) {
      _extentCache.invalidateIndex(
        (_rows?.rowCount ?? _visibleBlocks.length) - 1,
      );
      _cachedSliver = null;
    }
  }

  @override
  void dispose() {
    _reveal?.removeRows(this);
    _reveal = null;
    _stopBook.clear();
    final MarkdownBlockAnchorRegistry? anchorRegistry = _anchorRegistry;
    if (anchorRegistry != null) {
      final MarkdownController? anchorController = _anchorController;
      if (anchorController != null) {
        setControllerAnchorRegistry(
          anchorController,
          anchorRegistry,
          enabled: false,
        );
        _anchorController = null;
      }
      anchorRegistry.update(null);
      _anchorRegistry = null;
    }
    final MarkdownController? attached = _attachedController;
    if (attached != null) {
      detachControllerHostSource(attached, this);
      _attachedController = null;
    }
    final MarkdownController? registry = _blockRegistry;
    if (registry != null) {
      _blockRegistry = null;
      registry.dispose();
    }
    _layoutSettledCallback = null;
    _followStreamActivity(null);
    _standaloneStreamEndFollower?.dispose();
    _standaloneStreamEndFollower = null;
    _standaloneFollowActive = false;
    _cachedSliver = null;
    _visibleBlocksReader = null;
    _clearPerBlockCache();
    final Map<String, RootBlockSpanHandle>? handles = _spanHandles;
    if (handles != null) {
      for (final RootBlockSpanHandle handle in handles.values) {
        handle.dispose();
      }
      handles.clear();
      _spanHandles = null;
    }
    _retiredSpanHandles?.dispose();
    _retiredSpanHandles = null;
    _selectionBook?.dispose();
    _selectionBook = null;
    _syncVirtualHost(null);
    _itemSelectionBook?.dispose();
    _itemSelectionBook = null;
    _cachedItemNodes = null;
    _cachedRunRows = null;
    _listPlans = null;
    _rowPlans = null;
    _rows = null;
    _lastRowTable = null;
    _widgetStreamActiveNotifier?.dispose();
    _widgetStreamActiveNotifier = null;
    _widgetStream = null;
    _extentCache.release();
    super.dispose();
  }

  void _syncStandaloneFollower(
    BuildContext context,
    MarkdownStreamingHostScope? streamScope,
  ) {
    final bool shouldBeActive =
        widget.renderOptions.followStreamEnd && streamScope == null;
    if (!shouldBeActive) {
      if (_standaloneStreamEndFollower != null) {
        _standaloneStreamEndFollower!.dispose();
        _standaloneStreamEndFollower = null;
      }
      _standaloneFollowActive = false;
      return;
    }

    final ScrollPosition? position = Scrollable.maybeOf(context)?.position;
    final bool transitionedToActive = !_standaloneFollowActive;
    _standaloneFollowActive = true;
    final MarkdownStreamEndFollower follower = _standaloneStreamEndFollower ??=
        MarkdownStreamEndFollower();
    final bool positionChanged;
    if (position != null) {
      positionChanged = follower.attachPosition(position);
    } else {
      follower.detach();
      positionChanged = false;
    }
    if (transitionedToActive) {
      follower.resetPin();
      if (_visibleBlocks.isNotEmpty) {
        follower.scheduleFollow();
      }
    } else if (positionChanged && _visibleBlocks.isNotEmpty) {
      follower.scheduleFollow();
    }
  }

  void _clearPerBlockCache() {
    _cachedBlockNodes.clear();
    _rowBottomSpacings.clear();
    _cachedItemNodes?.clear();
    _cachedRunRows?.clear();
    _listPlans?.clear();
    _rowPlans?.clear();
    _nestedReuse.clear();
  }

  /// The nested blocks of the row this sliver rebuilt last.
  final NestedReuseSlot _nestedReuse = NestedReuseSlot();

  /// Gives the attached controller the row [table] this sliver builds rows
  /// from when some block splits into rows, or takes it back when [table] is
  /// `null`; the controller resolves reading places through the table.
  void _syncVirtualHost(MarkdownRowTable? table) {
    final MarkdownController? target = table != null ? widget.controller : null;
    final MarkdownController? current = _virtualHostController;
    if (identical(current, target) && identical(_virtualHostTable, table)) {
      return;
    }
    if (current != null && !identical(current, target)) {
      setControllerRowTable(current, this, null);
    }
    if (target != null) {
      setControllerRowTable(target, this, table);
    }
    _virtualHostController = target;
    _virtualHostTable = target == null ? null : table;
  }

  RootBlockSpanHandle _spanHandleFor(
    String blockId,
    MarkdownBlockNode block,
    int index,
  ) {
    final Map<String, RootBlockSpanHandle> handles = _spanHandles ??=
        <String, RootBlockSpanHandle>{};
    final RootBlockSpanHandle? existing =
        handles[blockId] ?? _retiredSpanHandles?.take(blockId);
    if (existing != null) {
      handles[blockId] = existing;
      existing.updateNode(block, nextBlockIndex: index);
      return existing;
    }
    return handles[blockId] = RootBlockSpanHandle(block, blockIndex: index);
  }

  /// The visible index of the block whose id is [id], or `null` when no
  /// visible block has it.
  ///
  /// A block with a built row is read at the index its row was last given,
  /// which the sliver keeps across edits, so finding the rows a rebuild
  /// keeps reads no other block; any other id is read from a map of every
  /// visible block's id, made once per block list.
  ///
  /// Every change of the visible block list either brings each cached
  /// index up to date or clears the cache before a row is looked up, so the
  /// check that the block at the cached index carries [id] is defensive: an
  /// index that missed an update falls through to the map instead of
  /// placing a row at another block's index.
  int? _visibleIndexOf(String id) {
    final List<MarkdownBlockNode> blocks = _visibleBlocks;
    final MarkdownStreamIdentity? stream = _stream;
    final CachedBlockEntry? cached = _cachedBlockNodes[id];
    if (cached != null) {
      final int index = cached.blockIndex;
      if (index >= 0 &&
          index < blocks.length &&
          topLevelSlotIdOf(blocks[index], stream: stream) == id) {
        return index;
      }
    }
    final Map<String, int> map = _idToIndex ??= _indexBlockIds(
      blocks,
      stream: stream,
    );
    return map[id];
  }

  void _rebuildIndexCache() {
    _visibleBlocks = SliverMarkdownDocument.visibleBlocksFor(
      widget.document,
      showFrontmatter: widget.showFrontmatter,
      startBlockIndex: widget.startBlockIndex,
      endBlockIndex: widget.endBlockIndex,
    );
    _idToIndex = null;
    _visibleBlocksReader = null;
    _rows = null;
    _lastRowTable = null;
    _cachedSliver = null;
    _clearPerBlockCache();
    _extentCache.resetForBlocks(_visibleBlocks.length);
  }

  /// Whether this sliver's rows split blocks under
  /// [MarkdownRenderOptions.virtualizeContainerItems].
  bool get _virtualizesRows => widget.renderOptions.virtualizeContainerItems;

  /// The row table of [blocks] when some row is not one whole block, or
  /// `null` when the sliver builds a row per block.
  MarkdownRowTable? _splitRowTableOf(List<MarkdownBlockNode> blocks) {
    final MarkdownRowTable table = rowTableOf(
      blocks,
      fallbackOptions: widget.document.options,
      virtualizeContainerItems: _virtualizesRows,
      previous: _lastRowTable,
    );
    _lastRowTable = table;
    return table.rowsAreBlocks ? null : table;
  }

  /// The row table this sliver read last, whole rows or split, which the
  /// table of the next block list is read from after an edit.
  MarkdownRowTable? _lastRowTable;

  MarkdownRowTable? _containerRowsOf(List<MarkdownBlockNode> blocks) {
    final MarkdownRowTable? cached = _rows;
    if (cached != null &&
        cached.virtualizesContainerItems == _virtualizesRows) {
      return cached;
    }
    return _rows = _splitRowTableOf(blocks);
  }

  /// The visible indices of the blocks of this sliver that host floats,
  /// while a stream is live: the document's float hosts
  /// ([floatHostIndicesOf]) moved into this sliver's slice, a host outside
  /// it left out. Empty without a walk while the document's options do not
  /// resolve HTML.
  List<int> _liveFloatHostRows(List<MarkdownBlockNode> blocks) {
    final List<int> hosts = floatHostIndicesOf(widget.document);
    if (hosts.isEmpty || blocks.isEmpty) {
      return const <int>[];
    }
    final List<MarkdownBlockNode> all = widget.document.blocks;
    final int start = widget.startBlockIndex.clamp(0, all.length);
    if (start == 0 && blocks.length == all.length) {
      return hosts;
    }
    // The slice holds the document's blocks from start on, in order, less
    // those it hides; a hidden block takes no row.
    final List<int> rows = <int>[];
    int visible = 0;
    int index = start;
    for (final int host in hosts) {
      if (host < start) {
        continue;
      }
      for (; index < host && visible < blocks.length; index++) {
        if (identical(blocks[visible], all[index])) {
          visible++;
        }
      }
      if (visible >= blocks.length || !identical(blocks[visible], all[host])) {
        break;
      }
      rows.add(visible);
    }
    return rows;
  }

  void _reconcileContainerRows() {
    final MarkdownRowTable previous = _rows!;
    final MarkdownRowTable? next = _splitRowTableOf(_visibleBlocks);
    _rows = next;
    final Map<String, _ItemCacheEntry>? items = _cachedItemNodes;
    if (items != null && items.isNotEmpty) {
      if (next == null) {
        items.clear();
      } else {
        items.removeWhere(
          (String id, _ItemCacheEntry _) => next.rowOfId(id) == null,
        );
      }
    }
    final Map<String, _RunCacheEntry>? runs = _cachedRunRows;
    if (runs != null && runs.isNotEmpty) {
      if (next == null) {
        runs.clear();
      } else {
        runs.removeWhere(
          (String id, _RunCacheEntry _) => _visibleIndexOf(id) == null,
        );
      }
    }
    _itemSelectionBook?.reconcile(
      resolveNewIndex: (String id, int oldRow) => next?.rowOfId(id),
      prefix: 0,
      prevDirtyEnd: previous.rowCount,
      nextDirtyEnd: next?.rowCount ?? _visibleBlocks.length,
    );
    if (next == null) {
      _extentCache.resetForBlocks(_visibleBlocks.length);
      return;
    }
    _carryExtents(previous.rowCount, next.rowCount, (int a, int b) {
      final List<MarkdownBlockNode> before = previous.rows[a].blocks;
      final List<MarkdownBlockNode> after = next.rows[b].blocks;
      if (before.length != after.length) {
        return false;
      }
      for (int i = 0; i < before.length; i++) {
        if (!identical(before[i].contentIdentity, after[i].contentIdentity)) {
          return false;
        }
      }
      return true;
    });
  }

  /// Keeps the measured heights of the rows before and after the ones that
  /// changed, where [same] tells whether a row of the previous list and one
  /// of the next hold the same content, so an edit leaves the rows above the
  /// view measured.
  void _carryExtents(
    int previousCount,
    int nextCount,
    bool Function(int previous, int next) same,
  ) {
    if (_extentCache.blockCount != previousCount) {
      _extentCache.resetForBlocks(nextCount);
      return;
    }
    final int shared = math.min(previousCount, nextCount);
    int prefix = 0;
    while (prefix < shared && same(prefix, prefix)) {
      prefix++;
    }
    int suffix = 0;
    while (suffix < shared - prefix &&
        same(previousCount - 1 - suffix, nextCount - 1 - suffix)) {
      suffix++;
    }
    _extentCache.carryOver(nextCount, prefix: prefix, suffix: suffix);
  }

  /// The plan of the split row [row]: one link per ancestor in its path,
  /// built from each ancestor's own cached plan, and kept while the
  /// ancestors' content is the same or the fresh chain lays out the same.
  MarkdownRowPlan _rowPlanFor(
    BuildContext itemContext,
    MarkdownRowDescriptor row,
    MarkdownBlockRenderContext renderContext,
  ) {
    final List<MarkdownBlockNode> path = row.path;
    final int depth = path.length - 1;
    final Map<String, ({List<Object> identities, MarkdownRowPlan plan})> plans =
        _rowPlans ??=
            <String, ({List<Object> identities, MarkdownRowPlan plan})>{};
    final String key = path[depth - 1].blockId;
    final ({List<Object> identities, MarkdownRowPlan plan})? cached =
        plans[key];
    if (cached != null && cached.identities.length == depth) {
      bool same = true;
      for (int i = 0; i < depth && same; i++) {
        same = identical(cached.identities[i], path[i].contentIdentity);
      }
      if (same) {
        return cached.plan;
      }
    }
    final List<MarkdownRowPlanLink> links = <MarkdownRowPlanLink>[];
    // Each container's plan reads the text alignment the containers above it
    // hand down.
    MarkdownBlockRenderContext reaching = renderContext;
    for (int i = 0; i < depth; i++) {
      final MarkdownBlockNode ancestor = path[i];
      if (ancestor is ListNode) {
        links.add(_listPlanFor(itemContext, ancestor, renderContext));
        continue;
      }
      final MarkdownContainerRowPlan container = MarkdownContainerRowPlan.of(
        ancestor,
        reaching,
      );
      links.add(container);
      if (container.textAlign != reaching.textAlign) {
        reaching = reaching.copyWith(textAlign: container.textAlign);
      }
    }
    final MarkdownRowPlan fresh = MarkdownRowPlan(links);
    final MarkdownRowPlan plan = cached != null && cached.plan.sameLayout(fresh)
        ? cached.plan
        : fresh;
    plans[key] = (
      identities: <Object>[
        for (int i = 0; i < depth; i++) path[i].contentIdentity,
      ],
      plan: plan,
    );
    return plan;
  }

  MarkdownListRowPlan _listPlanFor(
    BuildContext itemContext,
    ListNode list,
    MarkdownBlockRenderContext renderContext,
  ) {
    final Map<String, ({Object identity, MarkdownListRowPlan plan})> plans =
        _listPlans ??=
            <String, ({Object identity, MarkdownListRowPlan plan})>{};
    final ({Object identity, MarkdownListRowPlan plan})? cached =
        plans[list.blockId];
    if (cached != null && identical(cached.identity, list.contentIdentity)) {
      return cached.plan;
    }
    final MarkdownListRowPlan fresh = MarkdownListRowPlan.of(
      itemContext,
      list,
      renderContext,
    );
    final MarkdownListRowPlan plan =
        cached != null && cached.plan.sameLayout(fresh) ? cached.plan : fresh;
    plans[list.blockId] = (identity: list.contentIdentity, plan: plan);
    return plan;
  }

  VisibleBlocks _resolvedVisibleBlocks() {
    final VisibleBlocks? cached = _visibleBlocksReader;
    if (cached != null &&
        identical(cached.blocks, _visibleBlocks) &&
        cached.showFrontmatter == widget.showFrontmatter &&
        cached.fallbackOptions == widget.document.options) {
      return cached;
    }
    return _visibleBlocksReader = VisibleBlocks(
      _visibleBlocks,
      showFrontmatter: widget.showFrontmatter,
      fallbackOptions: widget.document.options,
    );
  }

  /// Spacing below the split row [row] laid out with [plan]: the gap its
  /// innermost ancestor that it does not close gives below its unit (a
  /// list's item gap, a container column's gap), after the space below the
  /// last child of each ancestor it closes; on the last row of its top block,
  /// the spacing below that block as well.
  double _splitRowBottomSpacing({
    required MarkdownRowDescriptor row,
    required MarkdownRowPlan plan,
    required List<MarkdownBlockNode> blocks,
    required MarkdownBlockRenderContext renderContext,
    required bool trailingSpacing,
    required VisibleBlocks visible,
  }) {
    final int depth = row.path.length - 1;
    double spacing = 0.0;
    for (int level = depth - 1; level >= 0; level--) {
      final int child = level == depth - 1
          ? row.lastChildIndex
          : row.childIndices[level];
      final MarkdownRowPlanLink link = plan.links[level];
      if (!row.closes(level)) {
        return spacing +
            switch (link) {
              final MarkdownListRowPlan list => list.itemGapAfter(child),
              final MarkdownContainerRowPlan column => column.gaps.after(child),
              _ => 0.0,
            };
      }
      if (link case final MarkdownContainerRowPlan column) {
        spacing += column.gaps.after(child);
      }
    }
    return spacing +
        topLevelBlockBottomSpacing(
          blocks,
          row.visibleIndex,
          visible: visible,
          theme: renderContext.theme,
          trailingSpacing: trailingSpacing,
          showFrontmatter: widget.showFrontmatter,
          fallbackOptions: widget.document.options,
        );
  }

  /// The slice of each split ancestor that [row] builds, from its top block
  /// down, with the list plans of [plan].
  static MarkdownRowSlice _sliceOf(
    MarkdownRowDescriptor row,
    MarkdownRowPlan plan,
  ) {
    final int depth = row.path.length - 1;
    MarkdownRowSlice? slice;
    for (int level = depth - 1; level >= 0; level--) {
      final MarkdownRowPlanLink link = plan.links[level];
      slice = MarkdownRowSlice(
        start: row.childIndices[level],
        end: level == depth - 1 ? row.lastChildIndex : row.childIndices[level],
        opens: row.opens(level),
        closes: row.closes(level),
        notices: row.closingNoticesAt(level),
        inner: slice,
        listPlan: link is MarkdownListRowPlan ? link : null,
      );
    }
    return slice!;
  }

  /// What a split row's built widget reads beyond its blocks and [plan]:
  /// where the row sits in each ancestor, the blocks beside it, whose
  /// heading-group facts its children read, the notices of the ancestors it
  /// closes, and whether it was built to receive floats ([mayReceiveFloats],
  /// which turns as a row that hosts a float comes within reach or leaves
  /// it).
  List<Object?> _rowFactsOf(
    MarkdownRowDescriptor row,
    MarkdownRowPlan plan, {
    required bool mayReceiveFloats,
  }) {
    final List<MarkdownBlockNode> path = row.path;
    if (path.length == 2 && plan.listPlan != null) {
      // An item of a top-level list reads its index for its ordered marker.
      // A top-level list is a Markdown list, which omits nothing, and an
      // HTML list sits inside its HTML block, so these notices are empty
      // here; they are read so that every row's facts hold the notices its
      // descriptor names, whichever shape the row takes.
      return <Object?>[
        if (plan.listPlan!.ordered) row.listItemIndex,
        ...row.trailingNotices,
        mayReceiveFloats,
      ];
    }
    final List<MarkdownBlockNode>? siblings = rowChildrenOf(
      path[path.length - 2],
      fallbackOptions: widget.document.options,
    );
    final int first = row.childIndices.last;
    final int last = row.lastChildIndex;
    return <Object?>[
      ...row.childIndices,
      last,
      row.openedAncestors,
      row.closedAncestors,
      ...row.trailingNotices,
      mayReceiveFloats,
      if (siblings != null && first > 0) siblings[first - 1].contentIdentity,
      if (siblings != null && last + 1 < siblings.length)
        siblings[last + 1].contentIdentity,
    ];
  }

  /// Row builder of a document whose rows are not all whole blocks: each
  /// row of [rows] reads its descriptor, building a whole top block through
  /// [buildBlock], a run of top blocks that may share one link through
  /// [buildLinkRun], and a row of a split block through
  /// [buildMarkdownBlockWidget] with the slice of each split ancestor the
  /// row builds: an item of a list through [buildMarkdownListItemRow], any
  /// other row as its blocks inside the columns and wrappers of the
  /// containers above it.
  NullableIndexedWidgetBuilder _virtualRowBuilder({
    required MarkdownRowTable rows,
    required List<MarkdownBlockNode> blocks,
    required NullableIndexedWidgetBuilder buildBlock,
    required Widget Function(
      BuildContext itemContext,
      MarkdownRowDescriptor row,
    )
    buildLinkRun,
    required MarkdownBlockRenderContext renderContext,
    required MarkdownBlockSelectionBook? itemBook,
    required bool trailingSpacing,
    required bool anyConsumerBuilder,
    required bool baseNeedsScope,
    required VisibleBlocks visible,
    required List<int> floatHostRows,
  }) {
    final Map<String, _ItemCacheEntry> cache = _cachedItemNodes ??=
        <String, _ItemCacheEntry>{};
    return (BuildContext itemContext, int row) {
      final MarkdownRowDescriptor descriptor = rows.rows[row];
      final List<MarkdownBlockNode> path = descriptor.path;
      if (path.length == 1) {
        return descriptor.blocks.length == 1
            ? buildBlock(itemContext, descriptor.visibleIndex)
            : buildLinkRun(itemContext, descriptor);
      }
      final List<MarkdownBlockNode> rowBlocks = descriptor.blocks;
      final MarkdownBlockNode rowBlock = path.last;
      final int rowInBlock = descriptor.rowInBlock!;
      final MarkdownBlockNode topBlock = path.first;
      final int blockIndex = descriptor.visibleIndex;
      final String itemId = rowBlock.blockId;
      final String topId = topLevelSlotIdOf(
        topBlock,
        stream: renderContext.streamIdentity,
      );
      final bool needsBlockScope =
          baseNeedsScope ||
          (_spanHandles != null && _spanHandles!.containsKey(topId));
      final RootBlockSpanHandle? spanHandle = needsBlockScope
          ? _spanHandleFor(topId, topBlock, blockIndex)
          : null;
      final bool receivesFloats = rowMayReceiveFloats(floatHostRows, row);
      final MarkdownRowPlan plan = _rowPlanFor(
        itemContext,
        descriptor,
        renderContext,
      );
      final List<Object?> facts = _rowFactsOf(
        descriptor,
        plan,
        mayReceiveFloats: receivesFloats,
      );
      final MarkdownBlockRenderContext rowContext = receivesFloats
          ? renderContext.copyWith(mayReceiveFloats: true)
          : renderContext;
      final double bottomSpacing = _splitRowBottomSpacing(
        row: descriptor,
        plan: plan,
        blocks: blocks,
        renderContext: renderContext,
        trailingSpacing: trailingSpacing,
        visible: visible,
      );
      final _ItemCacheEntry? entry = cache[itemId];
      final int epoch = itemBook?.epochFor(itemId, row) ?? 0;
      bool sameContent =
          entry != null && entry.blocks.length == rowBlocks.length;
      for (int i = 0; sameContent && i < rowBlocks.length; i++) {
        sameContent = identical(
          entry!.blocks[i].contentIdentity,
          rowBlocks[i].contentIdentity,
        );
      }
      bool needsSelectionContainer = false;
      if (itemBook != null) {
        if (sameContent) {
          needsSelectionContainer = entry!.hasSelectionContainer;
        } else {
          for (final MarkdownBlockNode b in rowBlocks) {
            if (blockNeedsOwnSelectionContainer(
              b,
              widget.delegates,
              showFrontmatter: widget.showFrontmatter,
              fallbackOptions: widget.document.options,
            )) {
              needsSelectionContainer = true;
              break;
            }
          }
        }
      }
      final MarkdownBlockSelectionContainerDelegate? selectionDelegate =
          itemBook?.delegateFor(
            itemId,
            needsContainer: needsSelectionContainer,
          );
      final bool canReuse =
          sameContent &&
          reusableBuiltBlock(
            builtFrom: entry!.blocks.first,
            node: rowBlock,
            sameContext: entry.hasBlockScope == (spanHandle != null),
            sameFacts:
                identical(entry.plan, plan) && listEquals(entry.facts, facts),
            readsSpanWhileBuilding: entry.usesConsumerNodeBuilder,
          );

      final MarkdownBlockRenderContext selectionContext =
          selectionDelegate != null
          ? selectionDelegate.deriveRenderContext(rowContext)
          : rowContext;
      final MarkdownBlockRenderContext itemRenderContext = spanHandle != null
          ? selectionContext.withSpanRoot(spanHandle)
          : selectionContext;

      if (canReuse) {
        entry.blocks = rowBlocks;
        if (entry.top != null &&
            entry.rowInBlock == rowInBlock &&
            entry.bottomSpacing == bottomSpacing &&
            entry.builtSelectionEpoch == epoch) {
          return entry.top!;
        }
        final Widget rebuilt = buildContainerItemWidget(
          key: ValueKey<String>(itemId),
          topBlock: topBlock,
          rowBlock: rowBlock,
          itemIndex: rowInBlock,
          renderContext: itemRenderContext,
          bottomSpacing: bottomSpacing,
          prebuiltInner: wrapBlockForSelection(
            entry.inner,
            selectionDelegate,
            epoch,
          ),
          spanHandle: spanHandle,
        );
        entry
          ..top = rebuilt
          ..facts = facts
          ..rowInBlock = rowInBlock
          ..bottomSpacing = bottomSpacing
          ..builtSelectionEpoch = epoch;
        return rebuilt;
      }

      Widget buildInner() => buildMarkdownBlockWidget(
        itemContext,
        topBlock,
        itemRenderContext,
        isTopLevel: true,
        slice: _sliceOf(descriptor, plan),
      );
      final Widget inner = entry == null
          ? buildInner()
          : _nestedReuse.rebuild(itemId, buildInner);
      final Widget top = buildContainerItemWidget(
        key: ValueKey<String>(itemId),
        topBlock: topBlock,
        rowBlock: rowBlock,
        itemIndex: rowInBlock,
        renderContext: itemRenderContext,
        bottomSpacing: bottomSpacing,
        prebuiltInner: wrapBlockForSelection(inner, selectionDelegate, epoch),
        spanHandle: spanHandle,
      );
      bool usesConsumerNodeBuilder = false;
      if (anyConsumerBuilder) {
        for (final MarkdownBlockNode b in rowBlocks) {
          if (blockUsesConsumerPositionBuilder(b, widget.delegates)) {
            usesConsumerNodeBuilder = true;
            break;
          }
        }
      }
      cache[itemId] = _ItemCacheEntry(
        blocks: rowBlocks,
        inner: inner,
        top: top,
        usesConsumerNodeBuilder: usesConsumerNodeBuilder,
        hasBlockScope: spanHandle != null,
        hasSelectionContainer: needsSelectionContainer,
        builtSelectionEpoch: epoch,
        facts: facts,
        rowInBlock: rowInBlock,
        bottomSpacing: bottomSpacing,
        plan: plan,
      );
      return top;
    };
  }

  /// Row builder of a sliver with a decoration hook: [base]'s row inside a
  /// row anchor built on every call, so the row's list position is the one
  /// the sliver shows and enters no row cache.
  NullableIndexedWidgetBuilder _decoratingRowBuilder({
    required NullableIndexedWidgetBuilder base,
    required MarkdownBlockAnchorRegistry registry,
    required MarkdownRowTable? rows,
    required List<MarkdownBlockNode> blocks,
    required MarkdownBlockRenderContext renderContext,
    required bool trailingSpacing,
    required bool repaintBoundary,
    required VisibleBlocks visible,
  }) {
    return (BuildContext itemContext, int row) {
      final Widget? child = base(itemContext, row);
      if (child == null) {
        return null;
      }
      final MarkdownRowDescriptor? descriptor = rows?.rows[row];
      final int? rowInBlock = descriptor?.rowInBlock;
      if (descriptor != null && descriptor.blocks.length > 1) {
        // Each block of a run sharing one link is a row anchor of its own
        // inside the run's row, so it paints its own box.
        return repaintBoundary
            ? RepaintBoundary(key: child.key, child: child)
            : child;
      }
      if (descriptor == null || rowInBlock == null) {
        final int blockIndex = descriptor?.visibleIndex ?? row;
        return MarkdownRowDecorationAnchor(
          key: child.key,
          registry: registry,
          blockId: blocks[blockIndex].blockId,
          bottomSpacing: topLevelBlockBottomSpacing(
            blocks,
            blockIndex,
            visible: visible,
            theme: renderContext.theme,
            trailingSpacing: trailingSpacing,
            showFrontmatter: widget.showFrontmatter,
            fallbackOptions: widget.document.options,
          ),
          isRepaintBoundary: repaintBoundary,
          child: child,
        );
      }
      final MarkdownRowPlan plan = _rowPlanFor(
        itemContext,
        descriptor,
        renderContext,
      );
      return MarkdownRowDecorationAnchor(
        key: child.key,
        registry: registry,
        blockId: descriptor.path.first.blockId,
        bottomSpacing: _splitRowBottomSpacing(
          row: descriptor,
          plan: plan,
          blocks: blocks,
          renderContext: renderContext,
          trailingSpacing: trailingSpacing,
          visible: visible,
        ),
        isRepaintBoundary: repaintBoundary,
        itemIndex: rowInBlock,
        itemCount: rows!.rowCountOfBlock(descriptor.visibleIndex),
        child: child,
      );
    };
  }

  @override
  Widget build(BuildContext context) {
    final MarkdownStreamingHostScope? streamScope =
        widget.renderOptions.followStreamEnd || _visibleBlocks.isNotEmpty
        ? MarkdownStreamingHostScope.readOnly(context)
        : null;
    if (widget.renderOptions.followStreamEnd ||
        _standaloneStreamEndFollower != null) {
      _syncStandaloneFollower(context, streamScope);
    }
    final List<MarkdownBlockNode> blocks = _visibleBlocks;
    if (blocks.isEmpty) {
      return const SliverToBoxAdapter(child: SizedBox.shrink());
    }

    final MarkdownThemeData resolvedTheme =
        widget.theme ?? (_ambientTheme ??= MarkdownTheme.of(context));
    final MarkdownRenderEnvironment env = _ambientEnvironment ??=
        MarkdownRenderEnvironment.resolve(context);
    final MarkdownUrlPolicy resolvedPolicy = widget.delegates.resolveUrlPolicy(
      widget.document.options.urlPolicy,
    );
    final MarkdownStreamIdentity? streamIdentity =
        streamScope?.streamIdentity ?? _widgetStream;
    final bool hostAdaptiveRows = MarkdownRowBoundaryScope.adaptiveOf(context);
    final MarkdownBlockRenderContext renderContext = MarkdownBlockRenderContext(
      theme: resolvedTheme,
      delegates: bindDocumentImagePolicy(
        widget.delegates,
        widget.document.options,
      ),
      urlPolicy: resolvedPolicy,
      headingSlugStyle: widget.document.options.headingSlugStyle,
      resolveHtml: widget.document.options.resolveHtml,
      renderOptions: widget.renderOptions,
      controller: widget.controller,
      blockRegistry: widget.controller == null
          ? (streamScope?.blockRegistry ?? _blockRegistry)
          : null,
      remoteImagesApproved: widget.remoteImagesApproved,
      onRequestLoadRemoteImages: widget.onRequestLoadRemoteImages,
      streamIdentity: streamIdentity,
      environment: env,
      resolvedBodyStyle: env.resolveTextStyle(resolvedTheme.bodyTextStyle()),
      softBreakAsHardBreak: widget.document.options.softBreakAsHardBreak,
      blockAnchors: _anchorRegistry,
      adaptiveRowBoundaries:
          hostAdaptiveRows && widget.blockDecorations == null,
      documentOptions: widget.document.options,
    );

    // A reading MarkdownView asks for adaptive row boundaries, which take
    // the place of the delegate's eager ones. With a decoration hook each
    // row's anchor is the row's boundary instead, so a decoration change
    // repaints only the rows whose decoration changed.
    final bool adaptiveRows = renderContext.adaptiveRowBoundaries;
    final bool delegateBoundaries =
        widget.addRepaintBoundaries && !hostAdaptiveRows;
    // A streaming host gives each block a slot of its own and builds no rows
    // while its stream is live; once the stream has finished, its rows are
    // the rows a view of the finished document builds.
    final ValueListenable<MarkdownBlockNode> Function(MarkdownBlockNode block)?
    slotListenableFor = streamScope?.slotListenableFor;
    final ValueListenable<bool>? streamActivity = slotListenableFor == null
        ? null
        : streamScope!.streamIdentity;
    _followStreamActivity(streamActivity);
    final bool streamLive =
        slotListenableFor != null && (streamActivity?.value ?? true);
    final Widget? cached = _cachedSliver;
    if (cached != null &&
        _cachedRenderContext == renderContext &&
        _cachedPadding == widget.padding &&
        _cachedTrailingBlockSpacing == widget.trailingBlockSpacing &&
        _cachedKeepAlives == widget.addAutomaticKeepAlives &&
        _cachedRepaintBoundaries == delegateBoundaries &&
        _cachedAdaptiveRows == adaptiveRows &&
        _cachedStreamLive == streamLive) {
      return cached;
    }

    final bool hasSelectionEnv = env.selectionRegistrar != null;
    if (!hasSelectionEnv) {
      _selectionBook?.clear();
    }
    final MarkdownBlockSelectionBook? selectionBook = hasSelectionEnv
        ? (_selectionBook ??= MarkdownBlockSelectionBook())
        : null;

    final bool trailingSpacing = widget.trailingBlockSpacing;
    final MarkdownRowTable? rows = streamLive ? null : _containerRowsOf(blocks);
    _listRows = rows;
    _listBlocks = blocks;
    _listLive = streamLive;
    if (rows != null || _virtualHostController != null) {
      _syncVirtualHost(rows);
    }
    MarkdownBlockSelectionBook? itemBook;
    if (rows != null) {
      itemBook = hasSelectionEnv
          ? (_itemSelectionBook ??= MarkdownBlockSelectionBook())
          : null;
      if (!hasSelectionEnv) {
        _itemSelectionBook?.clear();
      }
    }
    if (_blockCacheContext != renderContext) {
      _clearPerBlockCache();
      _blockCacheContext = renderContext;
      if (_copiesRenderedBlocks) {
        _selectionBook?.clearCopyBindings();
      }
      _copiesRenderedBlocks =
          widget.renderOptions.copyTextStyle == MarkdownTextStyle.rendered;
      _containerRule = selectionContainerRuleFor(widget.renderOptions);
      _extentCache.resetForBlocks(rows?.rowCount ?? blocks.length);
    } else if (_extentCache.blockCount != (rows?.rowCount ?? blocks.length) ||
        _extentsBySplitRows != (rows != null)) {
      _extentCache.resetForBlocks(rows?.rowCount ?? blocks.length);
    }
    _extentsBySplitRows = rows != null;
    final double blockSpacing = resolvedTheme.blockSpacing;
    final bool latePositions = widget.delegates.buildersReadPositionsLate;
    final bool anyConsumerBuilder = hasConsumerNodeBuilders(widget.delegates);
    final bool baseNeedsScope = latePositions || anyConsumerBuilder;
    final VisibleBlocks visible = _resolvedVisibleBlocks();
    // The rows that host floats, in row space. While a stream is live its
    // rows are its blocks' slots, one per visible block, whose content can
    // change under a row with no new table, so they keep no chain records.
    final MarkdownRowTable? floatTable =
        streamLive || !widget.document.options.resolveHtml
        ? null
        : (rows ??
              rowTableOf(
                blocks,
                fallbackOptions: widget.document.options,
                virtualizeContainerItems: _virtualizesRows,
              ));
    final List<int> floatHostRows = streamLive
        ? _liveFloatHostRows(blocks)
        : floatTable?.floatHostRows ?? const <int>[];
    final _FloatChainRows? floatChainRows =
        floatTable == null || floatHostRows.isEmpty
        ? null
        : _FloatChainRows(floatTable, renderContext);

    Widget? buildBlock(BuildContext itemContext, int index) {
      final MarkdownBlockNode block = blocks[index];
      final String blockId = topLevelSlotIdOf(block, stream: streamIdentity);
      final bool receivesFloats =
          floatHostRows.isNotEmpty &&
          rowMayReceiveFloats(
            floatHostRows,
            rows == null ? index : rows.rowOfVisibleIndex(index),
          );
      final MarkdownBlockRenderContext rowContext = receivesFloats
          ? renderContext.copyWith(mayReceiveFloats: true)
          : renderContext;
      final double bottomSpacing = topLevelBlockBottomSpacing(
        blocks,
        index,
        visible: visible,
        theme: resolvedTheme,
        trailingSpacing: trailingSpacing,
        showFrontmatter: widget.showFrontmatter,
        fallbackOptions: widget.document.options,
      );
      final bool hasBottomSpacing = bottomSpacing > 0.0;
      final bool needsBlockScope =
          baseNeedsScope ||
          (_spanHandles != null && _spanHandles!.containsKey(blockId));
      final RootBlockSpanHandle? spanHandle = needsBlockScope
          ? _spanHandleFor(blockId, block, index)
          : null;
      final CachedBlockEntry? entry = _cachedBlockNodes[blockId];
      final int selectionEpoch = selectionBook?.epochFor(blockId, index) ?? 0;

      if (slotListenableFor != null) {
        ValueListenable<MarkdownBlockNode>? resolvedListenable;
        final _StreamingBlockSlot? existingSlot =
            entry != null && entry.top is _StreamingBlockSlot
            ? entry.top! as _StreamingBlockSlot
            : null;
        if (existingSlot != null &&
            _rowBottomSpacings.spacingFor(
                  blockId,
                  hasBottomSpacing: entry!.hasBottomSpacing,
                  blockSpacing: blockSpacing,
                ) ==
                bottomSpacing &&
            entry.hasBlockScope == (spanHandle != null) &&
            entry.mayReceiveFloats == receivesFloats &&
            existingSlot.selectionEpoch == selectionEpoch) {
          if (identical(entry.node, block)) {
            entry.blockIndex = index;
            return existingSlot;
          }
          resolvedListenable = slotListenableFor(block);
          if (identical(existingSlot.blockListenable, resolvedListenable)) {
            entry.node = block;
            entry.blockIndex = index;
            return existingSlot;
          }
        }
        final MarkdownBlockRenderContext blockRenderContext = spanHandle != null
            ? rowContext.withSpanRoot(spanHandle)
            : rowContext;
        final Widget slotWidget = _StreamingBlockSlot(
          key: ValueKey<String>(blockId),
          blockListenable: resolvedListenable ?? slotListenableFor(block),
          renderContext: blockRenderContext,
          bottomSpacing: bottomSpacing,
          spanHandle: spanHandle,
          showFrontmatter: widget.showFrontmatter,
          selectionEpoch: selectionEpoch,
        );
        _cachedBlockNodes[blockId] = CachedBlockEntry(
          node: block,
          blockIndex: index,
          top: slotWidget,
          hasBottomSpacing: hasBottomSpacing,
          usesConsumerNodeBuilder: false,
          hasBlockScope: spanHandle != null,
          mayReceiveFloats: receivesFloats,
        );
        _rowBottomSpacings.record(blockId, bottomSpacing, blockSpacing);
        return slotWidget;
      }

      final bool sameContent =
          entry != null &&
          identical(entry.node.contentIdentity, block.contentIdentity);
      final bool needsSelectionContainer =
          selectionBook != null &&
          (sameContent
              ? entry.hasSelectionContainer
              : _containerRule(
                  block,
                  widget.delegates,
                  showFrontmatter: widget.showFrontmatter,
                  fallbackOptions: widget.document.options,
                ));
      final MarkdownBlockSelectionContainerDelegate? selectionDelegate =
          selectionBook?.delegateFor(
            blockId,
            needsContainer: needsSelectionContainer,
          );
      if (selectionDelegate != null && _copiesRenderedBlocks) {
        final MarkdownDocument document = widget.document;
        selectionDelegate.copyBinding = markdownCopyBindingFor(
          block,
          () => document.renderedTextOf(block),
          widget.delegates,
        );
      }

      final bool canReuseCached =
          sameContent &&
          reusableBuiltBlock(
            builtFrom: entry.node,
            node: block,
            sameContext: entry.hasBlockScope == (spanHandle != null),
            sameFacts: entry.mayReceiveFloats == receivesFloats,
            readsSpanWhileBuilding: entry.usesConsumerNodeBuilder,
          );

      if (canReuseCached) {
        entry.node = block;
        entry.blockIndex = index;
        if (entry.top != null &&
            _rowBottomSpacings.spacingFor(
                  blockId,
                  hasBottomSpacing: entry.hasBottomSpacing,
                  blockSpacing: blockSpacing,
                ) ==
                bottomSpacing &&
            entry.builtSelectionEpoch == selectionEpoch) {
          return entry.top!;
        }
        final MarkdownBlockRenderContext blockRenderContext = spanHandle != null
            ? rowContext.withSpanRoot(spanHandle)
            : rowContext;
        final Widget rebuiltTop = buildTopLevelMarkdownBlockWidget(
          key: ValueKey<String>(blockId),
          node: block,
          renderContext: blockRenderContext,
          bottomSpacing: bottomSpacing,
          prebuiltInner: wrapBlockForSelection(
            entry.inner!,
            selectionDelegate,
            selectionEpoch,
          ),
          spanHandle: spanHandle,
        );
        entry.top = rebuiltTop;
        entry.hasBottomSpacing = hasBottomSpacing;
        entry.builtSelectionEpoch = selectionEpoch;
        _rowBottomSpacings.record(blockId, bottomSpacing, blockSpacing);
        return rebuiltTop;
      }

      final MarkdownBlockRenderContext selectionContext =
          selectionDelegate != null
          ? selectionDelegate.deriveRenderContext(rowContext)
          : rowContext;
      final MarkdownBlockRenderContext blockRenderContext = spanHandle != null
          ? selectionContext.withSpanRoot(spanHandle)
          : selectionContext;
      Widget buildInner() => buildMarkdownBlockWidget(
        itemContext,
        block,
        blockRenderContext,
        isTopLevel: true,
      );
      final Widget inner = entry == null
          ? buildInner()
          : _nestedReuse.rebuild(blockId, buildInner);
      final Widget top = buildTopLevelMarkdownBlockWidget(
        key: ValueKey<String>(blockId),
        node: block,
        renderContext: blockRenderContext,
        bottomSpacing: bottomSpacing,
        prebuiltInner: wrapBlockForSelection(
          inner,
          selectionDelegate,
          selectionEpoch,
        ),
        spanHandle: spanHandle,
      );
      final bool usesConsumerNodeBuilder =
          anyConsumerBuilder &&
          blockUsesConsumerPositionBuilder(block, widget.delegates);
      _cachedBlockNodes[blockId] = CachedBlockEntry(
        node: block,
        blockIndex: index,
        inner: inner,
        top: top,
        hasBottomSpacing: hasBottomSpacing,
        usesConsumerNodeBuilder: usesConsumerNodeBuilder,
        hasBlockScope: spanHandle != null,
        hasSelectionContainer: needsSelectionContainer,
        builtSelectionEpoch: selectionEpoch,
        mayReceiveFloats: receivesFloats,
      );
      _rowBottomSpacings.record(blockId, bottomSpacing, blockSpacing);
      return top;
    }

    // The registry each block of a link run registers its own decoration
    // anchor in, while the host decorates blocks.
    final MarkdownBlockAnchorRegistry? runDecorations =
        _anchorRegistry?.decorations == null ? null : _anchorRegistry;

    // A row of consecutive top-level blocks that may share one link: the
    // blocks in one column inside their run's link target, each built as a
    // top-level block (registered with the controller, selectable, with its
    // own span scope and, while the host decorates blocks, its own row
    // anchor) inside that link, with the spacing each takes below it; reused
    // while its blocks' content and facts are the same.
    Widget buildLinkRun(BuildContext itemContext, MarkdownRowDescriptor row) {
      final List<MarkdownBlockNode> members = row.blocks;
      final int first = row.visibleIndex;
      final String rowId = topLevelSlotIdOf(
        members.first,
        stream: streamIdentity,
      );
      final bool receivesFloats =
          floatHostRows.isNotEmpty &&
          rows != null &&
          rowMayReceiveFloats(floatHostRows, rows.rowOfVisibleIndex(first));
      final MarkdownBlockRenderContext runContext = receivesFloats
          ? renderContext.copyWith(mayReceiveFloats: true)
          : renderContext;
      final List<double> spacings = <double>[];
      final List<_RunMemberFacts> memberFacts = <_RunMemberFacts>[];
      final List<MarkdownBlockSelectionContainerDelegate?> delegates =
          <MarkdownBlockSelectionContainerDelegate?>[];
      final List<RootBlockSpanHandle?> handles = <RootBlockSpanHandle?>[];
      for (int i = 0; i < members.length; i++) {
        final int index = first + i;
        final MarkdownBlockNode block = members[i];
        final String blockId = topLevelSlotIdOf(block, stream: streamIdentity);
        spacings.add(
          topLevelBlockBottomSpacing(
            blocks,
            index,
            visible: visible,
            theme: resolvedTheme,
            trailingSpacing: trailingSpacing,
            showFrontmatter: widget.showFrontmatter,
            fallbackOptions: widget.document.options,
          ),
        );
        final bool contained =
            selectionBook != null &&
            _containerRule(
              block,
              widget.delegates,
              showFrontmatter: widget.showFrontmatter,
              fallbackOptions: widget.document.options,
            );
        final MarkdownBlockSelectionContainerDelegate? delegate = selectionBook
            ?.delegateFor(blockId, needsContainer: contained);
        if (delegate != null && _copiesRenderedBlocks) {
          final MarkdownDocument document = widget.document;
          delegate.copyBinding = markdownCopyBindingFor(
            block,
            () => document.renderedTextOf(block),
            widget.delegates,
          );
        }
        delegates.add(delegate);
        final bool scoped =
            baseNeedsScope ||
            (_spanHandles != null && _spanHandles!.containsKey(blockId));
        handles.add(scoped ? _spanHandleFor(blockId, block, index) : null);
        memberFacts.add((
          scoped: scoped,
          epoch: selectionBook?.epochFor(blockId, index) ?? 0,
          contained: contained,
          decorations: runDecorations,
        ));
      }
      final List<Object?> facts = <Object?>[
        ...spacings,
        ...memberFacts,
        receivesFloats,
      ];
      final Map<String, _RunCacheEntry> cache = _cachedRunRows ??=
          <String, _RunCacheEntry>{};
      final _RunCacheEntry? entry = cache[rowId];
      bool same =
          entry != null &&
          entry.blocks.length == members.length &&
          listEquals(entry.facts, facts);
      for (int i = 0; same && i < members.length; i++) {
        same = identical(
          entry!.blocks[i].contentIdentity,
          members[i].contentIdentity,
        );
      }
      if (same) {
        entry!.blocks = members;
        return entry.top;
      }

      Widget member(int i, MarkdownBlockRenderContext memberContext) {
        final MarkdownBlockNode block = members[i];
        final RootBlockSpanHandle? spanHandle = handles[i];
        final MarkdownBlockSelectionContainerDelegate? delegate = delegates[i];
        final MarkdownBlockRenderContext selectionContext =
            delegate?.deriveRenderContext(memberContext) ?? memberContext;
        final MarkdownBlockRenderContext blockRenderContext = spanHandle != null
            ? selectionContext.withSpanRoot(spanHandle)
            : selectionContext;
        final Widget built = buildTopLevelMarkdownBlockWidget(
          node: block,
          renderContext: blockRenderContext,
          bottomSpacing: 0.0,
          prebuiltInner: wrapBlockForSelection(
            buildMarkdownBlockWidget(
              itemContext,
              block,
              blockRenderContext,
              isTopLevel: true,
            ),
            delegate,
            memberFacts[i].epoch,
          ),
          spanHandle: spanHandle,
        );
        final MarkdownBlockAnchorRegistry? decorations =
            memberFacts[i].decorations;
        return decorations == null
            ? built
            : MarkdownRowDecorationAnchor(
                registry: decorations,
                blockId: block.blockId,
                bottomSpacing: 0.0,
                isRepaintBoundary: false,
                child: built,
              );
      }

      Widget buildInner() => buildMarkdownLinkRunRow(
        itemContext,
        members,
        runContext,
        gapAfter: (int i) => spacings[i],
        buildMember: member,
        memberFacts: (int i) => memberFacts[i],
      );
      final Widget inner = entry == null
          ? buildInner()
          : _nestedReuse.rebuild(rowId, buildInner);
      final double bottomSpacing = spacings.last;
      final Widget top = MarkdownRowPadding(
        key: ValueKey<String>(rowId),
        padding: bottomSpacing <= 0.0
            ? EdgeInsets.zero
            : EdgeInsets.only(bottom: bottomSpacing),
        adaptive: renderContext.adaptiveRowBoundaries,
        child: inner,
      );
      cache[rowId] = _RunCacheEntry(blocks: members, facts: facts, top: top);
      return top;
    }

    final NullableIndexedWidgetBuilder baseRow = rows == null
        ? buildBlock
        : _virtualRowBuilder(
            rows: rows,
            blocks: blocks,
            buildBlock: buildBlock,
            buildLinkRun: buildLinkRun,
            renderContext: renderContext,
            itemBook: itemBook,
            trailingSpacing: trailingSpacing,
            anyConsumerBuilder: anyConsumerBuilder,
            baseNeedsScope: baseNeedsScope,
            visible: visible,
            floatHostRows: floatHostRows,
          );
    final MarkdownBlockAnchorRegistry? anchors = _anchorRegistry;
    final NullableIndexedWidgetBuilder decoratedRow =
        anchors == null || anchors.decorations == null
        ? baseRow
        : _decoratingRowBuilder(
            base: baseRow,
            registry: anchors,
            rows: rows,
            blocks: blocks,
            renderContext: renderContext,
            trailingSpacing: trailingSpacing,
            repaintBoundary: !delegateBoundaries,
            visible: visible,
          );
    final NullableIndexedWidgetBuilder rowBuilder = decoratedRow;

    final SliverChildBuilderDelegate delegate = rows == null
        ? SliverChildBuilderDelegate(
            rowBuilder,
            childCount: blocks.length,
            addAutomaticKeepAlives: widget.addAutomaticKeepAlives,
            addRepaintBoundaries: delegateBoundaries,
            findChildIndexCallback: (Key key) =>
                key is ValueKey<String> ? _visibleIndexOf(key.value) : null,
          )
        : SliverChildBuilderDelegate(
            rowBuilder,
            childCount: rows.rowCount,
            addAutomaticKeepAlives: widget.addAutomaticKeepAlives,
            addRepaintBoundaries: delegateBoundaries,
            // A row is keyed by the first block it builds, a top-level block
            // by its slot and a block inside a split one by its block id, so
            // a key finds the row that block starts; a block that joined
            // another row (a link run, a split block's own id) keeps no
            // element.
            findChildIndexCallback: (Key key) {
              if (key is! ValueKey<String>) {
                return null;
              }
              final int? index = _visibleIndexOf(key.value);
              if (index != null) {
                final int row = rows.rowOfVisibleIndex(index);
                final MarkdownRowDescriptor descriptor = rows.rows[row];
                return descriptor.path.length == 1 &&
                        descriptor.visibleIndex == index
                    ? row
                    : null;
              }
              final int? row = rows.rowOfId(key.value);
              return row != null &&
                      rows.rows[row].path.length > 1 &&
                      rows.rows[row].path.last.blockId == key.value
                  ? row
                  : null;
            },
          );

    final Widget listSliver = _MarkdownSliverList(
      extentCache: _extentCache,
      cacheGeneration: _extentCache.generation,
      floatHostRows: floatHostRows,
      floatChainRows: floatChainRows,
      onScrollExtentIncreased:
          _standaloneStreamEndFollower?.scheduleFollowFromLayout,
      delegate: delegate,
    );

    final EdgeInsetsGeometry? pad = widget.padding;
    final Widget built = pad != null
        ? SliverPadding(padding: pad, sliver: listSliver)
        : listSliver;

    _cachedSliver = built;
    _cachedRenderContext = renderContext;
    _cachedPadding = pad;
    _cachedTrailingBlockSpacing = trailingSpacing;
    _cachedKeepAlives = widget.addAutomaticKeepAlives;
    _cachedRepaintBoundaries = delegateBoundaries;
    _cachedAdaptiveRows = adaptiveRows;
    _cachedStreamLive = streamLive;
    return built;
  }
}

/// What a block of a link run's row reads beyond its content: whether it
/// has a span scope, its selection epoch, whether it has a selection
/// container, and the registry its own decoration anchor registers in, or
/// `null` while the host decorates no block.
typedef _RunMemberFacts = ({
  bool scoped,
  int epoch,
  bool contained,
  MarkdownBlockAnchorRegistry? decorations,
});

/// Cache entry of one row of consecutive top-level blocks that share one
/// link.
final class _RunCacheEntry {
  _RunCacheEntry({
    required this.blocks,
    required this.facts,
    required this.top,
  });

  /// Latest blocks of the row matched to this entry.
  List<MarkdownBlockNode> blocks;

  /// The spacing below each block, then what each block's widget reads
  /// beyond its content.
  final List<Object?> facts;

  /// Row widget built last.
  final Widget top;
}

/// Cache entry of one row of a split block.
final class _ItemCacheEntry {
  _ItemCacheEntry({
    required this.blocks,
    required this.inner,
    required this.top,
    required this.usesConsumerNodeBuilder,
    required this.hasBlockScope,
    required this.hasSelectionContainer,
    required this.builtSelectionEpoch,
    required this.facts,
    required this.rowInBlock,
    required this.bottomSpacing,
    required this.plan,
  });

  /// Latest blocks of the row matched to this entry.
  List<MarkdownBlockNode> blocks;

  /// Row widget without row spacing or selection host.
  final Widget inner;

  /// Row widget built last.
  Widget? top;

  /// Whether a block of the row invokes a consumer node builder.
  final bool usesConsumerNodeBuilder;

  /// Whether the row was built under its top block's [MarkdownBlockScope].
  final bool hasBlockScope;

  /// Whether [inner] was built against its own selection container.
  final bool hasSelectionContainer;

  /// Selection reorder epoch baked into [top].
  int builtSelectionEpoch;

  /// What [inner] read of the row's place beyond its blocks and [plan].
  List<Object?> facts;

  /// Position of the row among its top block's rows when [top] was built.
  int rowInBlock;

  /// Spacing below the row baked into [top].
  double bottomSpacing;

  /// Layout facts the row was built with.
  final MarkdownRowPlan plan;
}

final class _StreamingBlockSlot extends StatefulWidget {
  const _StreamingBlockSlot({
    super.key,
    required this.blockListenable,
    required this.renderContext,
    required this.bottomSpacing,
    this.spanHandle,
    this.showFrontmatter = true,
    this.selectionEpoch = 0,
  });

  final ValueListenable<MarkdownBlockNode> blockListenable;
  final MarkdownBlockRenderContext renderContext;
  final double bottomSpacing;
  final RootBlockSpanHandle? spanHandle;
  final bool showFrontmatter;
  final int selectionEpoch;

  @override
  State<_StreamingBlockSlot> createState() => _StreamingBlockSlotState();
}

final class _StreamingBlockSlotState extends State<_StreamingBlockSlot>
    implements BlockSpanLookupHost {
  MarkdownBlockNode? _cachedNode;
  MarkdownBlockRenderContext? _cachedRenderContext;
  Widget? _cachedInner;
  bool _cachedUsesConsumerNodeBuilder = false;
  bool _cachedNeedsSelectionContainer = false;
  bool? _cachedShowFrontmatter;
  MarkdownBlockSelectionContainerDelegate? _selectionDelegate;
  RootBlockSpanHandle? _resolvedFallbackSpanHandle;

  /// The nested blocks of this block as built last, so that a chunk added to
  /// a long container builds the nested blocks it changes and no other.
  final NestedReuseSlot _nestedReuse = NestedReuseSlot();

  @override
  bool get usesOwnBlockKey => true;

  @override
  ValueListenable<SourceSpan>? resolveTopLevelSpanForBlockId(String? blockId) {
    final RootBlockSpanHandle? direct = widget.spanHandle;
    if (direct != null) {
      return direct.listenable;
    }
    final _SliverMarkdownDocumentState? host = context
        .findAncestorStateOfType<_SliverMarkdownDocumentState>();
    if (host == null) {
      return null;
    }
    final RootBlockSpanHandle? handle = host._resolveOrCreateSpanHandle(
      blockId,
      fallbackNode: widget.blockListenable.value,
    );
    if (handle != null) {
      _resolvedFallbackSpanHandle = handle;
      handle.updateNode(widget.blockListenable.value);
      return handle.listenable;
    }
    return null;
  }

  @override
  void initState() {
    super.initState();
    widget.blockListenable.addListener(_onBlockChanged);
  }

  @override
  void didUpdateWidget(_StreamingBlockSlot oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.spanHandle != null) {
      _resolvedFallbackSpanHandle = null;
      widget.spanHandle!.updateNode(widget.blockListenable.value);
    }
    if (!identical(oldWidget.blockListenable, widget.blockListenable)) {
      oldWidget.blockListenable.removeListener(_onBlockChanged);
      widget.blockListenable.addListener(_onBlockChanged);
      _cachedNode = null;
      _cachedInner = null;
    }
  }

  @override
  void dispose() {
    widget.blockListenable.removeListener(_onBlockChanged);
    _resolvedFallbackSpanHandle = null;
    final MarkdownBlockSelectionContainerDelegate? delegate =
        _selectionDelegate;
    if (delegate != null) {
      _selectionDelegate = null;
      retireSingleSelectionDelegate(delegate);
    }
    super.dispose();
  }

  void _onBlockChanged() {
    final MarkdownBlockNode latest = widget.blockListenable.value;
    (widget.spanHandle ?? _resolvedFallbackSpanHandle)?.updateNode(latest);
    if (mounted) {
      setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final MarkdownBlockNode node = widget.blockListenable.value;
    final MarkdownBuilderDelegates delegates = widget.renderContext.delegates;
    final bool hasSelectionEnv =
        widget.renderContext.environment?.selectionRegistrar != null;
    final bool sameConfig =
        _cachedInner != null &&
        _cachedNode != null &&
        _cachedRenderContext == widget.renderContext &&
        _cachedShowFrontmatter == widget.showFrontmatter;
    final bool ruleStillHolds =
        sameConfig &&
        identical(_cachedNode!.contentIdentity, node.contentIdentity);
    final bool needsSelectionContainer =
        hasSelectionEnv &&
        (ruleStillHolds
            ? _cachedNeedsSelectionContainer
            : selectionContainerRuleFor(widget.renderContext.renderOptions)(
                node,
                delegates,
                showFrontmatter: widget.showFrontmatter,
                fallbackOptions: widget.renderContext.documentOptions,
              ));
    MarkdownBlockSelectionContainerDelegate? selectionDelegate;
    if (needsSelectionContainer) {
      final bool created = _selectionDelegate == null;
      selectionDelegate = _selectionDelegate ??=
          MarkdownBlockSelectionContainerDelegate();
      if (created || !ruleStillHolds) {
        final MarkdownController? blockController =
            widget.renderContext.blockController;
        selectionDelegate.copyBinding =
            blockController != null &&
                widget.renderContext.renderOptions.copyTextStyle ==
                    MarkdownTextStyle.rendered
            ? markdownCopyBindingFor(
                node,
                () => blockController.document.renderedTextOf(node),
                widget.renderContext.delegates,
              )
            : null;
      }
    } else if (_selectionDelegate != null) {
      retireSingleSelectionDelegate(_selectionDelegate!);
      _selectionDelegate = null;
    }
    final bool canReuseInner =
        sameConfig &&
        _cachedNeedsSelectionContainer == needsSelectionContainer &&
        identical(_cachedNode!.contentIdentity, node.contentIdentity) &&
        (delegates.buildersReadPositionsLate ||
            identical(_cachedNode, node) ||
            !_cachedUsesConsumerNodeBuilder);

    final Widget inner;
    final MarkdownBlockRenderContext effectiveContext =
        selectionDelegate != null
        ? selectionDelegate.deriveRenderContext(widget.renderContext)
        : widget.renderContext;
    if (canReuseInner) {
      inner = _cachedInner!;
      _cachedNode = node;
    } else {
      inner = _nestedReuse.rebuild(
        topLevelSlotIdOf(node, stream: widget.renderContext.streamIdentity),
        () => buildMarkdownBlockWidget(
          context,
          node,
          effectiveContext,
          isTopLevel: true,
        ),
      );
      _cachedNode = node;
      _cachedRenderContext = widget.renderContext;
      _cachedShowFrontmatter = widget.showFrontmatter;
      _cachedNeedsSelectionContainer = needsSelectionContainer;
      _cachedInner = inner;
      _cachedUsesConsumerNodeBuilder =
          hasConsumerNodeBuilders(delegates) &&
          blockUsesConsumerPositionBuilder(node, delegates);
    }

    return buildTopLevelMarkdownBlockWidget(
      node: node,
      renderContext: effectiveContext,
      bottomSpacing: widget.bottomSpacing,
      prebuiltInner: wrapBlockForSelection(
        inner,
        selectionDelegate,
        widget.selectionEpoch,
      ),
      spanHandle: widget.spanHandle,
    );
  }
}

/// Reusable `Float64List`-backed measured-extent cache shared between
/// [_SliverMarkdownDocumentState], [_MarkdownSliverList], and
/// [_RenderMarkdownSliverList].
///
/// It is the one owner of row heights. A height is a measurement or nothing:
/// an estimate is derived where it is read ([mean], [estimateAbove]) and
/// never stored.
final class _MarkdownSliverExtentCache {
  Float64List _extents = Float64List(0);
  int _blockCount = 0;
  int _measuredCount = 0;
  double _measuredSum = 0.0;
  int _highestMeasuredIndex = -1;
  double? _lastCrossAxisExtent;
  int _generation = 0;

  /// How many rows from row 0 on are known to be measured, which
  /// [isMeasuredAbove] advances.
  int _measuredPrefix = 0;

  int get generation => _generation;

  int get blockCount => _blockCount;

  void resetForBlocks(int count) {
    if (count <= 0) {
      _blockCount = 0;
      _measuredCount = 0;
      _measuredSum = 0.0;
      _highestMeasuredIndex = -1;
      _measuredPrefix = 0;
      _generation += 1;
      return;
    }
    if (_extents.length < count) {
      _extents = Float64List(count);
    }
    _extents.fillRange(0, count, -1.0);
    _blockCount = count;
    _measuredCount = 0;
    _measuredSum = 0.0;
    _highestMeasuredIndex = -1;
    _measuredPrefix = 0;
    _generation += 1;
  }

  void release() {
    _extents = Float64List(0);
    _blockCount = 0;
    _measuredCount = 0;
    _measuredSum = 0.0;
    _highestMeasuredIndex = -1;
    _measuredPrefix = 0;
    _lastCrossAxisExtent = null;
    _generation += 1;
  }

  void invalidateIndex(int index) {
    if (index < 0 || index >= _blockCount) {
      return;
    }
    final double previous = _extents[index];
    if (previous >= 0.0) {
      _measuredCount -= 1;
      _measuredSum = _measuredCount <= 0
          ? 0.0
          : math.max(0.0, _measuredSum - previous);
      _extents[index] = -1.0;
      _measuredPrefix = math.min(_measuredPrefix, index);
    }
    _generation += 1;
  }

  /// Makes this the cache of [count] rows, of which the first [prefix] and
  /// the last [suffix] are those it holds now, and keeps their heights.
  ///
  /// The row before the changed ones is measured again: the space below it
  /// may depend on the row that follows.
  void carryOver(int count, {required int prefix, required int suffix}) {
    if (count <= 0) {
      resetForBlocks(count);
      return;
    }
    final Float64List previous = _extents;
    if (previous.length < count) {
      _extents = Float64List(math.max(count, previous.length * 3 ~/ 2))
        ..setRange(0, prefix, previous);
    }
    _extents.setRange(count - suffix, count, previous, _blockCount - suffix);
    final bool changed = prefix < count || prefix < _blockCount;
    _extents.fillRange(
      changed ? math.max(0, prefix - 1) : prefix,
      count - suffix,
      -1.0,
    );
    _blockCount = count;
    _measuredCount = 0;
    _measuredSum = 0.0;
    _highestMeasuredIndex = -1;
    _measuredPrefix = 0;
    for (int i = 0; i < count; i++) {
      final double extent = _extents[i];
      if (extent >= 0.0) {
        _measuredCount += 1;
        _measuredSum += extent;
        _highestMeasuredIndex = i;
      }
    }
    _generation += 1;
  }

  void syncCrossAxisExtent(double crossAxisExtent) {
    final double normalized = crossAxisExtent.isFinite ? crossAxisExtent : -1.0;
    if (_lastCrossAxisExtent == normalized) {
      return;
    }
    _lastCrossAxisExtent = normalized;
    if (_measuredCount > 0) {
      _extents.fillRange(0, _blockCount, -1.0);
      _measuredCount = 0;
      _measuredSum = 0.0;
      _highestMeasuredIndex = -1;
      _measuredPrefix = 0;
    }
  }

  void recordExtent(int index, double extent) {
    if (index < 0 || index >= _blockCount || !extent.isFinite || extent < 0.0) {
      return;
    }
    final double previous = _extents[index];
    if (previous == extent) {
      return;
    }
    if (previous >= 0.0) {
      _measuredSum = math.max(0.0, _measuredSum + (extent - previous));
    } else {
      _measuredCount += 1;
      _measuredSum += extent;
    }
    _extents[index] = extent;
    if (index > _highestMeasuredIndex) {
      _highestMeasuredIndex = index;
    }
  }

  /// The mean height of the measured rows, `0.0` while none is measured.
  double get mean => _measuredCount > 0 ? _measuredSum / _measuredCount : 0.0;

  /// The measured height of [row], or [estimate] while it has none.
  double heightOf(int row, double estimate) {
    final double extent = _extents[row];
    return extent >= 0.0 ? extent : estimate;
  }

  /// Whether every row above [row] is measured.
  bool isMeasuredAbove(int row) {
    while (_measuredPrefix < row && _extents[_measuredPrefix] >= 0.0) {
      _measuredPrefix++;
    }
    return _measuredPrefix >= row;
  }

  ({double sum, int unmeasured}) _measuredAbove(int row) {
    double sum = 0.0;
    int unmeasured = 0;
    for (int i = 0; i < row; i++) {
      final double extent = _extents[i];
      if (extent >= 0.0) {
        sum += extent;
      } else {
        unmeasured += 1;
      }
    }
    return (sum: sum, unmeasured: unmeasured);
  }

  /// The height of the rows above [row], [mean] standing in for those that
  /// are not measured.
  double extentAbove(int row) {
    final (:double sum, :int unmeasured) = _measuredAbove(row);
    return sum + unmeasured * mean;
  }

  /// The height each unmeasured row above [row] has when [row] is laid out
  /// at [offset] and row 0 at 0, or [mean] when there is no such height.
  ///
  /// Learning a height above the view changes what the other unmeasured rows
  /// are taken to be, and not where [row] is.
  double estimateAbove(int row, double offset) {
    final (:double sum, :int unmeasured) = _measuredAbove(row);
    return unmeasured == 0 || offset <= sum
        ? mean
        : (offset - sum) / unmeasured;
  }

  /// Whether the unmeasured rows above [row], laid out at [offset], are taken
  /// to be more than twice or less than half as high as [mean] makes them,
  /// and more than [tolerance] off in all.
  bool isEstimateOff(int row, double offset, double tolerance) {
    final (:double sum, :int unmeasured) = _measuredAbove(row);
    final double taken = offset - sum;
    final double expected = unmeasured * mean;
    return (expected - taken).abs() > tolerance &&
        (taken > 2 * expected || taken < expected / 2);
  }

  double? estimateMaxScrollOffset(
    SliverConstraints? constraints,
    int firstIndex,
    int lastIndex,
    double leadingScrollOffset,
    double trailingScrollOffset,
    int? childCount,
  ) {
    if (childCount == null || childCount <= 0) {
      return null;
    }
    if (constraints != null) {
      syncCrossAxisExtent(constraints.crossAxisExtent);
    }
    final double minBound = leadingScrollOffset < 0.0
        ? trailingScrollOffset - leadingScrollOffset
        : trailingScrollOffset;
    if (lastIndex >= childCount - 1) {
      return minBound;
    }
    final double rawFallbackAvg =
        lastIndex >= firstIndex && trailingScrollOffset > leadingScrollOffset
        ? (trailingScrollOffset - leadingScrollOffset) /
              (lastIndex - firstIndex + 1)
        : 0.0;
    final double fallbackAvg = rawFallbackAvg.isFinite && rawFallbackAvg > 0.0
        ? rawFallbackAvg
        : 0.0;
    final double avg = _measuredCount > 0
        ? (_measuredSum <= 0.0 ? 0.0 : _measuredSum / _measuredCount)
        : fallbackAvg;

    double estimated = trailingScrollOffset;
    final int tailStart = lastIndex + 1;
    final int limit = math.min(childCount, _blockCount);
    final int measuredEnd = math.min(limit, _highestMeasuredIndex + 1);
    int unmeasuredCount = childCount - tailStart;
    for (int i = tailStart; i < measuredEnd; i++) {
      final double ext = _extents[i];
      if (ext >= 0.0) {
        estimated += ext;
        unmeasuredCount -= 1;
      }
    }
    if (unmeasuredCount > 0) {
      estimated += unmeasuredCount * avg;
    }
    return estimated < minBound ? minBound : estimated;
  }
}

final class _MarkdownSliverList extends SliverList {
  const _MarkdownSliverList({
    required super.delegate,
    required this.extentCache,
    required this.cacheGeneration,
    required this.floatHostRows,
    required this.floatChainRows,
    this.onScrollExtentIncreased,
  });

  final _MarkdownSliverExtentCache extentCache;
  final int cacheGeneration;
  final VoidCallback? onScrollExtentIncreased;

  /// The ascending rows that host floats.
  final List<int> floatHostRows;

  /// The rows the float chains read, or `null` while no row hosts a float.
  final _FloatChainRows? floatChainRows;

  @override
  SliverMultiBoxAdaptorElement createElement() =>
      _MarkdownSliverListElement(this);

  @override
  _RenderMarkdownSliverList createRenderObject(BuildContext context) {
    return _RenderMarkdownSliverList(
        extentCache,
        cacheGeneration,
        onScrollExtentIncreased,
        childManager: context as SliverMultiBoxAdaptorElement,
      )
      ..floatHostRows = floatHostRows
      ..floatChainRows = floatChainRows;
  }

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderMarkdownSliverList renderObject,
  ) {
    renderObject
      ..updateExtentCache(
        extentCache,
        cacheGeneration,
        onScrollExtentIncreased: onScrollExtentIncreased,
      )
      ..floatHostRows = floatHostRows
      ..floatChainRows = floatChainRows;
  }

  @override
  double? estimateMaxScrollOffset(
    SliverConstraints? constraints,
    int firstIndex,
    int lastIndex,
    double leadingScrollOffset,
    double trailingScrollOffset,
  ) {
    return extentCache.estimateMaxScrollOffset(
      constraints,
      firstIndex,
      lastIndex,
      leadingScrollOffset,
      trailingScrollOffset,
      delegate.estimatedChildCount,
    );
  }
}

/// [SliverMultiBoxAdaptorElement] that keeps zero-extent rows positioned at the
/// leading edge of the painted viewport (`layoutOffset == scrollOffset` while
/// `remainingPaintExtent > 0`) onstage during debug child visits.
final class _MarkdownSliverListElement extends SliverMultiBoxAdaptorElement {
  _MarkdownSliverListElement(super.widget) : super(replaceMovedChildren: true);

  @override
  void debugVisitOnstageChildren(ElementVisitor visitor) {
    final SliverConstraints constraints = renderObject.constraints;
    final double start = constraints.scrollOffset;
    final double end = start + constraints.remainingPaintExtent;
    if (end <= start) {
      return;
    }
    final Axis axis = constraints.axis;
    visitChildren((Element child) {
      final RenderObject? childRenderObject = child.renderObject;
      if (childRenderObject is! RenderBox || !childRenderObject.hasSize) {
        return;
      }
      final ParentData? parentData = childRenderObject.parentData;
      if (parentData is! SliverMultiBoxAdaptorParentData) {
        return;
      }
      final double? layoutOffset = parentData.layoutOffset;
      if (layoutOffset == null || layoutOffset >= end) {
        return;
      }
      final double itemExtent = axis == Axis.horizontal
          ? childRenderObject.paintBounds.width
          : childRenderObject.paintBounds.height;
      if (layoutOffset + itemExtent > start ||
          (itemExtent == 0.0 &&
              layoutOffset >= start - precisionErrorTolerance)) {
        visitor(child);
      }
    });
  }
}

int _debugChainRowsMaterialized = 0;
int _debugLongestChainMaterialization = 0;
int _debugChainSearches = 0;

/// The rows a document sliver laid out above an inserted leading row, from
/// the start of the chain of floats that reaches it, in assert-enabled
/// builds since the last [debugResetFloatChainCounters].
@visibleForTesting
int get debugFloatChainRowsMaterialized => _debugChainRowsMaterialized;

/// The most rows one leading insert of a document sliver materialized for
/// its chain of floats, in assert-enabled builds since the last
/// [debugResetFloatChainCounters].
@visibleForTesting
int get debugFloatChainLongestMaterialization =>
    _debugLongestChainMaterialization;

/// The searches for a chain of floats reaching an inserted leading row, in
/// assert-enabled builds since the last [debugResetFloatChainCounters].
@visibleForTesting
int get debugFloatChainSearches => _debugChainSearches;

int _debugLayoutPasses = 0;
int _debugJumpStarts = 0;
int _debugCorrections = 0;

/// The layout passes of document slivers, in assert-enabled builds since the
/// last [debugResetSliverLayoutCounters].
@visibleForTesting
int get debugSliverLayoutPasses => _debugLayoutPasses;

/// The layouts of document slivers that started at a row placed by the
/// heights before it, in assert-enabled builds since the last
/// [debugResetSliverLayoutCounters].
@visibleForTesting
int get debugSliverJumpStarts => _debugJumpStarts;

/// The corrections of the scroll offset document slivers asked for, in
/// assert-enabled builds since the last [debugResetSliverLayoutCounters].
@visibleForTesting
int get debugSliverCorrections => _debugCorrections;

/// Resets the counters of layout passes, jump starts and corrections to `0`.
@visibleForTesting
void debugResetSliverLayoutCounters() {
  _debugLayoutPasses = 0;
  _debugJumpStarts = 0;
  _debugCorrections = 0;
}

int _debugBlockIdMaps = 0;

/// The maps of every visible block's id that document slivers have made,
/// counted in debug builds only.
@visibleForTesting
int get debugBlockIdMapCount => _debugBlockIdMaps;

/// A map of the slot id of each of [blocks] to its index.
Map<String, int> _indexBlockIds(
  List<MarkdownBlockNode> blocks, {
  required MarkdownStreamIdentity? stream,
}) {
  assert(() {
    _debugBlockIdMaps++;
    return true;
  }());
  return <String, int>{
    for (int i = 0; i < blocks.length; i++)
      topLevelSlotIdOf(blocks[i], stream: stream): i,
  };
}

/// Resets the float chain counters to `0`.
@visibleForTesting
void debugResetFloatChainCounters() {
  _debugChainRowsMaterialized = 0;
  _debugLongestChainMaterialization = 0;
  _debugChainSearches = 0;
}

/// What the float chains of a document sliver read of its rows: the rows
/// that host floats, the key of each host's chain record (the id of the
/// block its row builds, an item's for an item row), and the content of each
/// row a record compares.
final class _FloatChainRows {
  _FloatChainRows(this._table, this.context);

  final MarkdownRowTable _table;

  /// The render context the rows are built in; a record made under another
  /// one is dropped.
  final MarkdownBlockRenderContext context;

  int get rowCount => _table.rowCount;

  String keyOf(int row) => _table.rows[row].path.last.blockId;

  /// The content of [row]: the content identity of the one block it builds,
  /// or those of every block it builds.
  Object identityOf(int row) {
    final List<MarkdownBlockNode> blocks = _table.rows[row].blocks;
    return blocks.length == 1
        ? blocks.first.contentIdentity
        : _RowContent(<Object>[
            for (final MarkdownBlockNode block in blocks) block.contentIdentity,
          ]);
  }

  /// Whether the identity of [row]'s content is [identity].
  bool holds(int row, Object identity) {
    final Object current = identityOf(row);
    return identical(current, identity) ||
        (current is _RowContent &&
            identity is _RowContent &&
            current.same(identity));
  }

  /// Whether the chain records made over [previous] may be kept: the rows
  /// are built in the same render context.
  bool keepsRecordsOf(_FloatChainRows previous) => context == previous.context;

  /// Whether the block [key] names still has a row.
  bool hasRow(String key) => _table.rowOfId(key) != null;
}

/// The content identities of the blocks one row builds.
final class _RowContent {
  _RowContent(this.identities);

  final List<Object> identities;

  bool same(_RowContent other) {
    if (other.identities.length != identities.length) {
      return false;
    }
    for (int i = 0; i < identities.length; i++) {
      if (!identical(other.identities[i], identities[i])) {
        return false;
      }
    }
    return true;
  }
}

/// A chain of floats as it was last laid out: the content of each of its
/// rows, from its start to the last row a float of it reaches, and the
/// width it was laid out at.
final class _FloatChain {
  _FloatChain(this.rows, this.width);

  final List<Object> rows;
  final double width;
}

/// A host's record: its chain, and how far the host lies after the chain's
/// start, so the record holds while rows above it come and go.
final class _FloatChainRecord {
  _FloatChainRecord(this.chain, this.hostOffset);

  final _FloatChain chain;
  final int hostOffset;
}

/// Where the rows end when they run out before the region is full: at the
/// bottom of the view at the earliest, or, when it is exact, at `end`
/// whatever they reach.
typedef _RowsEnd = ({double end, bool isExact});

/// The parent data of a document sliver's row: the chain of floats the row
/// belongs to.
final class _MarkdownRowParentData extends SliverMultiBoxAdaptorParentData {
  /// The row that starts the chain of floats this row belongs to, set when
  /// the row is laid out in the top-level flow after the row before it
  /// ([topLevelChainStartOf]); `null` outside chains.
  int? floatChainStart;
}

/// [RenderSliverList] subclass that batches leading-child scroll-offset
/// corrections when `scrollOffset < precisionErrorTolerance` (for example under
/// fast upward ballistic flings) so [RenderViewport] never exceeds
/// `maxLayoutCycles`, and records measured child extents into
/// [_MarkdownSliverExtentCache].
///
/// **Float chains.** A row receives the floats of the rows above it through
/// the top-level flow, laid out forward ([topLevelRowConstraints]). Every
/// row of a layout is laid out forward from the first child, which starts a
/// chain or lies outside one:
///
/// * a row inserted above the first child inside the reach of a chain that
///   starts above it is inserted with every row from the chain's start,
///   found through the chain records of the hosts within
///   [maxFloatReachRows] rows above it, and those rows are laid out forward
///   ([_insertLeadingRows]);
/// * garbage collection removes the rows above the cache region only up to
///   the start of the chain of the first row it keeps, so a chain leaves as
///   a whole;
/// * a row kept above the cache region for its chain is painted, and
///   reported by [paintsChild] (so it is in the semantics tree), while its
///   floats reach the paint region ([_rowPaintsInto]);
/// * hit testing tests the floats of the host rows first
///   ([hitTestRowFloats]).
///
/// **Long jumps.** When the cache region has left the laid-out rows, they are
/// dropped and one row is placed at the region's start by the heights in
/// [_MarkdownSliverExtentCache], measured or estimated ([_startJump]), so a
/// jump lays out what the new place holds, whatever its distance, and leaves
/// the scroll offset as asked. Rows that run out above the bottom of the view
/// end the document there. A jump to a row starts at that row, at the top of
/// the view ([startAtRow]).
///
/// The offset of the rows then rests on estimates of the rows above them.
/// The rows and the scroll offset are moved together, so nothing in view
/// moves, when the rows above turn out to need more room or less than that
/// ([_makeRoomAbove]), and once the view is at rest when the estimate is far
/// off ([_settleEstimate]). While an animation to a fixed offset runs, which
/// would undo a correction, rows that lack room stand above offset 0 instead,
/// until the view is at rest or at offset 0, where row 0 is then.
final class _RenderMarkdownSliverList extends RenderSliverList {
  _RenderMarkdownSliverList(
    this._extentCache,
    this._cacheGeneration,
    this._onScrollExtentIncreased, {
    required super.childManager,
  });

  _MarkdownSliverExtentCache _extentCache;
  int _cacheGeneration;
  VoidCallback? _onScrollExtentIncreased;

  /// Run after every layout that reports an extent, set only while a
  /// [MarkdownController] tracks the visible blocks.
  VoidCallback? onLayoutSettled;

  /// The ascending rows that host floats: a row laid out forward after the
  /// row before it receives the floats that row hands on
  /// ([topLevelRowConstraints]), and the document's last row extends to its
  /// lowest float.
  List<int> get floatHostRows => _floatHostRows;
  List<int> _floatHostRows = const <int>[];
  set floatHostRows(List<int> value) {
    if (listEquals(value, _floatHostRows)) {
      return;
    }
    _floatHostRows = value;
    markNeedsLayout();
  }

  /// The rows the float chains read, or `null` while no row hosts a float.
  _FloatChainRows? get floatChainRows => _floatChainRows;
  _FloatChainRows? _floatChainRows;
  set floatChainRows(_FloatChainRows? value) {
    final _FloatChainRows? previous = _floatChainRows;
    if (identical(value, previous)) {
      return;
    }
    _floatChainRows = value;
    if (_chainRecords.isEmpty) {
      return;
    }
    if (value == null || previous == null || !value.keepsRecordsOf(previous)) {
      _chainRecords.clear();
    } else {
      _chainRecords.removeWhere(
        (String key, _FloatChainRecord _) => !value.hasRow(key),
      );
    }
  }

  /// Each host's chain record, by the key of its row.
  final Map<String, _FloatChainRecord> _chainRecords =
      <String, _FloatChainRecord>{};

  @override
  void setupParentData(RenderObject child) {
    if (child.parentData is! _MarkdownRowParentData) {
      child.parentData = _MarkdownRowParentData();
    }
  }

  static int? _chainStartOf(RenderBox row) =>
      (row.parentData! as _MarkdownRowParentData).floatChainStart;

  /// Records the chain of floats of [row], laid out at [index] after
  /// [previous] (`null` for the first row of a layout), and ends the chain's
  /// reach at it when it is the chain's last row ([endFloatReachAt]); a
  /// chain the row does not continue ends at the row before it, and is
  /// recorded for its hosts.
  void _settleRow(RenderBox row, int index, RenderBox? previous) {
    final int? previousStart = previous == null
        ? null
        : _chainStartOf(previous);
    final int? start = topLevelChainStartOf(
      row.constraints,
      hostRows: _floatHostRows,
      row: index,
      previousChainStart: previousStart,
    );
    (row.parentData! as _MarkdownRowParentData).floatChainStart = start;
    if (previousStart != null && start != previousStart) {
      _recordChain(previousStart, index - 1);
    }
    endFloatReachAt(row, index: index, chainStart: start);
  }

  /// The index of the first of the ascending [_floatHostRows] at or after
  /// [row].
  int _firstHostAtOrAfter(int row) {
    final List<int> hosts = _floatHostRows;
    int low = 0;
    int high = hosts.length;
    while (low < high) {
      final int mid = (low + high) >> 1;
      if (hosts[mid] < row) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    return low;
  }

  /// Whether [chain] holds for the rows from [start]: the rows exist, hold
  /// the content they held, and are as wide.
  bool _chainHolds(_FloatChain chain, int start) {
    final _FloatChainRows? rows = _floatChainRows;
    if (rows == null ||
        start < 0 ||
        start + chain.rows.length > rows.rowCount ||
        chain.width != constraints.crossAxisExtent) {
      return false;
    }
    for (int i = 0; i < chain.rows.length; i++) {
      if (!rows.holds(start + i, chain.rows[i])) {
        return false;
      }
    }
    return true;
  }

  /// Records the chain from [start] to [end] for each of its hosts, unless
  /// the first host's record already holds it.
  void _recordChain(int start, int end) {
    final _FloatChainRows? rows = _floatChainRows;
    if (rows == null || end < start) {
      return;
    }
    final List<int> hosts = _floatHostRows;
    int i = _firstHostAtOrAfter(start);
    if (i >= hosts.length || hosts[i] > end) {
      return;
    }
    final _FloatChainRecord? known = _chainRecords[rows.keyOf(hosts[i])];
    if (known != null &&
        known.hostOffset == hosts[i] - start &&
        known.chain.rows.length == end - start + 1 &&
        _chainHolds(known.chain, start)) {
      return;
    }
    final _FloatChain chain = _FloatChain(<Object>[
      for (int row = start; row <= end; row++) rows.identityOf(row),
    ], constraints.crossAxisExtent);
    for (; i < hosts.length && hosts[i] <= end; i++) {
      _chainRecords[rows.keyOf(hosts[i])] = _FloatChainRecord(
        chain,
        hosts[i] - start,
      );
    }
  }

  /// The start of the chain of floats that reaches [row], a row about to be
  /// inserted above the first child, or `null` when none does: the earliest
  /// host within [maxFloatReachRows] rows above [row] whose record holds and
  /// reaches [row] gives its chain's start, and the earliest one with no
  /// record that holds gives itself.
  int? _chainStartAbove(int row) {
    assert(() {
      _debugChainSearches++;
      return true;
    }());
    final List<int> hosts = _floatHostRows;
    final _FloatChainRows? rows = _floatChainRows;
    _FloatChain? checked;
    bool holds = false;
    for (
      int i = _firstHostAtOrAfter(row - maxFloatReachRows);
      i < hosts.length && hosts[i] < row;
      i++
    ) {
      final int host = hosts[i];
      final _FloatChainRecord? record = rows == null
          ? null
          : _chainRecords[rows.keyOf(host)];
      if (record == null) {
        return host;
      }
      final int start = host - record.hostOffset;
      if (!identical(record.chain, checked)) {
        checked = record.chain;
        holds = _chainHolds(record.chain, start);
      }
      if (!holds) {
        return host;
      }
      if (start + record.chain.rows.length > row) {
        return start;
      }
    }
    return null;
  }

  /// Inserts the row before the first child as a leading child, laid out,
  /// and returns the new first child and the extent of the rows inserted, or
  /// `null` and `0` when no row was.
  ///
  /// While a row hosts a float, a row inside the reach of a chain that
  /// starts above it ([_chainStartAbove]) is inserted with every row from
  /// the chain's start, at most [maxFloatReachRows] rows, and those rows are
  /// laid out forward from the start, each after the one before it, so each
  /// receives the floats it receives in a forward layout. The rows inserted
  /// are given layout offsets back from the old first child's.
  (RenderBox?, double) _insertLeadingRows(BoxConstraints plain) {
    final RenderBox oldFirst = firstChild!;
    final int row = indexOf(oldFirst) - 1;
    final int? start = _floatHostRows.isEmpty ? null : _chainStartAbove(row);
    if (start == null) {
      final RenderBox? inserted = insertAndLayoutLeadingChild(
        _rowConstraints(plain, row, null),
        parentUsesSize: true,
      );
      return (inserted, inserted == null ? 0.0 : paintExtentOf(inserted));
    }
    if (start < row) {
      _chainRowsHeldFrom = start;
    }
    for (int index = row; index >= start; index--) {
      if (insertAndLayoutLeadingChild(
            _rowConstraints(plain, index, null),
            parentUsesSize: true,
          ) ==
          null) {
        break;
      }
    }
    if (identical(firstChild, oldFirst)) {
      return (null, 0.0);
    }
    assert(() {
      final int materialized = row - indexOf(firstChild!);
      _debugChainRowsMaterialized += materialized;
      _debugLongestChainMaterialization = math.max(
        _debugLongestChainMaterialization,
        materialized,
      );
      return true;
    }());
    double extent = 0.0;
    RenderBox? previous;
    for (
      RenderBox? child = firstChild;
      !identical(child, oldFirst);
      child = childAfter(child)
    ) {
      final int index = indexOf(child!);
      if (previous != null) {
        child.layout(
          _rowConstraints(plain, index, previous),
          parentUsesSize: true,
        );
      }
      _settleRow(child, index, previous);
      extent += paintExtentOf(child);
      previous = child;
    }
    double offset = childScrollOffset(oldFirst)!;
    for (
      RenderBox? child = childBefore(oldFirst);
      child != null;
      child = childBefore(child)
    ) {
      offset -= paintExtentOf(child);
      (child.parentData! as SliverMultiBoxAdaptorParentData).layoutOffset = math
          .max(0.0, offset);
    }
    return (firstChild, extent);
  }

  /// The first of the rows laid out above the cache region to learn which
  /// chain of floats reaches into it, or `null` while none is held.
  ///
  /// They stay for the next rows a view that moves up inserts, which would
  /// lay them out again. The rows laid out are one run, so its first row
  /// says which they are.
  int? _chainRowsHeldFrom;

  /// How many of the first [garbage] children garbage collection removes so
  /// that a chain of floats leaves only as a whole: those above the start of
  /// the chain of the first child it keeps, and above [_chainRowsHeldFrom]
  /// while the view does not move down and is within [maxFloatReachRows]
  /// rows of it.
  int _leadingGarbageByChain(int garbage) {
    if (garbage == 0 || _floatHostRows.isEmpty) {
      return garbage;
    }
    RenderBox? kept = firstChild;
    for (int i = 0; i < garbage && kept != null; i++) {
      kept = childAfter(kept);
    }
    int? start = kept == null ? null : _chainStartOf(kept);
    final int? held = _chainRowsHeldFrom;
    if (held != null && kept != null) {
      final int row = indexOf(kept);
      if (constraints.scrollOffset + constraints.cacheOrigin <= _laidOutFrom &&
          row - held <= maxFloatReachRows) {
        start = math.min(start ?? row, held);
      } else {
        _chainRowsHeldFrom = null;
      }
    }
    if (start == null) {
      return garbage;
    }
    return math.min(garbage, math.max(0, start - indexOf(firstChild!)));
  }

  /// Whether [row], from its layout offset to the lower of its own bottom
  /// and the lowest float it placed, crosses the scroll offsets from [from]
  /// to [to].
  ///
  /// Paint, [paintsChild] and the semantics visit read it, so a host above
  /// the viewport whose float reaches into it is painted with that float.
  bool _rowPaintsInto(RenderBox row, double from, double to) {
    final double? start = childScrollOffset(row);
    if (start == null || !row.hasSize) {
      return false;
    }
    double end = start + paintExtentOf(row);
    if (end <= from && _floatHostRows.isNotEmpty) {
      final RenderBox flow = flowChildOf(row);
      if (flow is MarkdownFlowBox) {
        end = math.max(
          end,
          start + (flow as MarkdownFlowBox).placedFloats.bottom,
        );
      }
    }
    return start < to && end > from;
  }

  /// Whether [row] lies above the cache region, kept only for its chain of
  /// floats.
  bool _keptForChain(RenderBox row) {
    final double? start = childScrollOffset(row);
    return start != null &&
        row.hasSize &&
        start + paintExtentOf(row) <
            constraints.scrollOffset + constraints.cacheOrigin;
  }

  /// A row kept above the cache region for its chain of floats is painted,
  /// and reported here, while its floats reach the paint region; every other
  /// row as the list reports it.
  @override
  bool paintsChild(RenderBox child) {
    final bool mounted = super.paintsChild(child);
    if (!mounted || _floatHostRows.isEmpty || geometry == null) {
      return mounted;
    }
    return !_keptForChain(child) ||
        _rowPaintsInto(
          child,
          constraints.scrollOffset,
          constraints.scrollOffset + constraints.remainingPaintExtent,
        );
  }

  /// For a row kept above the cache region for its chain of floats, a clip
  /// that holds the row's box and its floats, so the row's semantics node is
  /// kept (hidden, outside the paint region) with the nodes of the float
  /// images that reach into the paint region; for every other row, the
  /// viewport's clip.
  @override
  Rect? describeSemanticsClip(RenderObject? child) {
    if (child is! RenderBox ||
        _floatHostRows.isEmpty ||
        geometry == null ||
        !_keptForChain(child) ||
        !paintsChild(child)) {
      return super.describeSemanticsClip(child);
    }
    final RenderBox flow = flowChildOf(child);
    final double floats = flow is MarkdownFlowBox
        ? (flow as MarkdownFlowBox).placedFloats.bottom
        : 0.0;
    final Matrix4 transform = Matrix4.identity();
    applyPaintTransform(child, transform);
    return MatrixUtils.transformRect(
      transform,
      Offset.zero & Size(child.size.width, math.max(child.size.height, floats)),
    );
  }

  @override
  void visitChildrenForSemantics(RenderObjectVisitor visitor) {
    if (_floatHostRows.isEmpty) {
      super.visitChildrenForSemantics(visitor);
      return;
    }
    super.visitChildrenForSemantics((RenderObject child) {
      if (child is! RenderBox || paintsChild(child)) {
        visitor(child);
      }
    });
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (_floatHostRows.isEmpty || firstChild == null) {
      super.paint(context, offset);
      return;
    }
    final Offset mainAxisUnit, crossAxisUnit, originOffset;
    final bool addExtent;
    switch (applyGrowthDirectionToAxisDirection(
      constraints.axisDirection,
      constraints.growthDirection,
    )) {
      case AxisDirection.up:
        mainAxisUnit = const Offset(0.0, -1.0);
        crossAxisUnit = const Offset(1.0, 0.0);
        originOffset = offset + Offset(0.0, geometry!.paintExtent);
        addExtent = true;
      case AxisDirection.right:
        mainAxisUnit = const Offset(1.0, 0.0);
        crossAxisUnit = const Offset(0.0, 1.0);
        originOffset = offset;
        addExtent = false;
      case AxisDirection.down:
        mainAxisUnit = const Offset(0.0, 1.0);
        crossAxisUnit = const Offset(1.0, 0.0);
        originOffset = offset;
        addExtent = false;
      case AxisDirection.left:
        mainAxisUnit = const Offset(-1.0, 0.0);
        crossAxisUnit = const Offset(0.0, 1.0);
        originOffset = offset + Offset(geometry!.paintExtent, 0.0);
        addExtent = true;
    }
    final double from = constraints.scrollOffset;
    final double to = from + constraints.remainingPaintExtent;
    for (
      RenderBox? child = firstChild;
      child != null;
      child = childAfter(child)
    ) {
      if (!_rowPaintsInto(child, from, to)) {
        continue;
      }
      final double mainAxisDelta = childMainAxisPosition(child);
      final double crossAxisDelta = childCrossAxisPosition(child);
      Offset childOffset = Offset(
        originOffset.dx +
            mainAxisUnit.dx * mainAxisDelta +
            crossAxisUnit.dx * crossAxisDelta,
        originOffset.dy +
            mainAxisUnit.dy * mainAxisDelta +
            crossAxisUnit.dy * crossAxisDelta,
      );
      if (addExtent) {
        childOffset += mainAxisUnit * paintExtentOf(child);
      }
      context.paintChild(child, childOffset);
    }
  }

  /// Hit tests the floats of the host rows the sliver paints first
  /// ([hitTestRowFloats]), in a list that grows downward, then the rows.
  @override
  bool hitTestChildren(
    SliverHitTestResult result, {
    required double mainAxisPosition,
    required double crossAxisPosition,
  }) {
    if (_floatHostRows.isNotEmpty &&
        applyGrowthDirectionToAxisDirection(
              constraints.axisDirection,
              constraints.growthDirection,
            ) ==
            AxisDirection.down) {
      final BoxHitTestResult boxResult = BoxHitTestResult.wrap(result);
      for (
        RenderBox? child = lastChild;
        child != null;
        child = childBefore(child)
      ) {
        if (!rowHostsFloats(_floatHostRows, indexOf(child)) ||
            !paintsChild(child)) {
          continue;
        }
        final RenderBox row = child;
        final Offset paintOffset = Offset(
          childCrossAxisPosition(row),
          childMainAxisPosition(row),
        );
        final Offset position =
            Offset(crossAxisPosition, mainAxisPosition) - paintOffset;
        if (boxResult.addWithOutOfBandPosition(
          paintOffset: paintOffset,
          hitTest: (BoxHitTestResult result) =>
              hitTestRowFloats(result, row: row, position: position),
        )) {
          return true;
        }
      }
    }
    return super.hitTestChildren(
      result,
      mainAxisPosition: mainAxisPosition,
      crossAxisPosition: crossAxisPosition,
    );
  }

  /// The constraints of row [index], laid out forward after [previous], or
  /// laid out with no row before it in this layout when [previous] is
  /// `null`: [plain] for every row while no row hosts a float.
  BoxConstraints _rowConstraints(
    BoxConstraints plain,
    int index,
    RenderBox? previous,
  ) => _floatHostRows.isEmpty
      ? plain
      : topLevelRowConstraints(
          plain,
          hostRows: _floatHostRows,
          row: index,
          previous: previous,
        );
  double _lastReportedScrollExtent = 0.0;
  int _consecutiveCorrectionCycles = 0;

  void updateExtentCache(
    _MarkdownSliverExtentCache extentCache,
    int cacheGeneration, {
    VoidCallback? onScrollExtentIncreased,
  }) {
    final bool changed =
        !identical(_extentCache, extentCache) ||
        _cacheGeneration != cacheGeneration;
    _extentCache = extentCache;
    _cacheGeneration = cacheGeneration;
    if (_onScrollExtentIncreased == null && onScrollExtentIncreased != null) {
      _lastReportedScrollExtent = 0.0;
    }
    _onScrollExtentIncreased = onScrollExtentIncreased;
    if (changed) {
      markNeedsLayout();
    }
  }

  void _reportScrollExtent(double currentExtent) {
    final VoidCallback? settled = onLayoutSettled;
    if (settled != null) {
      settled();
    }
    final VoidCallback? callback = _onScrollExtentIncreased;
    if (callback == null) {
      return;
    }
    final double previousExtent = _lastReportedScrollExtent;
    _lastReportedScrollExtent = currentExtent;
    if (currentExtent > previousExtent + precisionErrorTolerance) {
      callback();
    }
  }

  /// Gives a child parked in the keep-alive bucket the transform from its last
  /// laid-out offset, so selection geometry queried while the child is off
  /// screen stays finite and invertible.
  @override
  void applyPaintTransform(RenderBox child, Matrix4 transform) {
    if (!paintsChild(child)) {
      final SliverMultiBoxAdaptorParentData? data =
          child.parentData as SliverMultiBoxAdaptorParentData?;
      if (data?.index != null &&
          data!.layoutOffset != null &&
          child.hasSize &&
          geometry != null) {
        applyPaintTransformForBoxChild(child, transform);
        return;
      }
    }
    super.applyPaintTransform(child, transform);
  }

  @override
  void detach() {
    _awaitRestOf(null);
    _settlesEstimate = false;
    _consecutiveCorrectionCycles = 0;
    _lastReportedScrollExtent = 0.0;
    super.detach();
  }

  double _computeBatchTarget(SliverConstraints constraints) {
    if (_consecutiveCorrectionCycles >= 3) {
      return double.infinity;
    }
    final double vp = constraints.viewportMainAxisExtent;
    final double remPaint = constraints.remainingPaintExtent;
    final double remCache = constraints.remainingCacheExtent;
    final double overscroll = constraints.overlap < 0.0
        ? -constraints.overlap
        : 0.0;
    final bool finiteMetrics =
        vp.isFinite && remPaint.isFinite && remCache.isFinite;
    final double needed;
    if (finiteMetrics) {
      final double unconsumedAbove = math.max(0.0, vp - remPaint);
      final double distanceToTop = math.max(overscroll, unconsumedAbove);
      final double rawTrailingCache =
          (remCache - remPaint) + constraints.cacheOrigin;
      final double trailingCache = (remCache == 0.0 && overscroll > 0.0)
          ? 250.0
          : math.max(0.0, rawTrailingCache);
      final double remainingCacheMargin = math.max(
        0.0,
        trailingCache - constraints.scrollOffset,
      );
      needed = distanceToTop + remainingCacheMargin + 1.0;
    } else {
      needed = overscroll + 250.0;
    }
    final double scale = (1 << _consecutiveCorrectionCycles).toDouble();
    final double floor = _consecutiveCorrectionCycles == 0
        ? 0.0
        : (vp.isFinite ? vp * scale : 250.0 * scale);
    return math.max(needed * scale, floor);
  }

  /// Records the heights of the first [count] children, those this layout
  /// laid out.
  void _recordMeasuredExtents(int count) {
    RenderBox? child = firstChild;
    for (int i = 0; i < count && child != null; i++) {
      if (child.hasSize) {
        _extentCache.recordExtent(indexOf(child), paintExtentOf(child));
      }
      child = childAfter(child);
    }
  }

  /// Where the cache region began in the last finished layout.
  double _laidOutFrom = double.nan;

  /// The scroll offset of the last finished layout, moved by the corrections
  /// since.
  double _laidOutAt = double.nan;

  /// The generation of the heights in the last finished layout, which a
  /// change of the rows advances.
  int _laidOutGeneration = -1;

  /// The height of the viewport in the last finished layout.
  double _laidOutViewport = 0.0;

  /// The row the next layout starts at, with its top at the top of the view.
  int? _nextStart;

  /// Whether this layout started at [_nextStart], and so holds that row in
  /// place.
  bool _holdsStart = false;

  /// Starts the next layout at [row], with its top at the top of the view,
  /// and returns the offset in the viewport to scroll to for that: where the
  /// heights of the other rows, measured or estimated, put the row. Returns
  /// `null`, and does nothing, when they say nothing of it.
  double? startAtRow(int row) {
    if (firstChild == null ||
        geometry == null ||
        childScrollOffset(firstChild!) == null ||
        !_canSkipRows ||
        row < 0 ||
        row >= _extentCache.blockCount ||
        constraints.growthDirection != GrowthDirection.forward ||
        !constraints.remainingCacheExtent.isFinite) {
      return null;
    }
    _nextStart = row;
    markNeedsLayout();
    return constraints.precedingScrollExtent + math.max(0.0, _offsetOf(row));
  }

  /// Whether the heights say how far a row is that is not laid out. A mean
  /// of 0, which builders that draw nothing give, says nothing; heights are
  /// dropped with the render context, so a later builder that draws something
  /// is measured anew.
  bool get _canSkipRows =>
      _extentCache.mean > 0.0 &&
      childManager.childCount == _extentCache.blockCount;

  /// Where the laid-out rows end, and the last of them.
  ///
  /// Only the first child's offset is sure to be settled: a correction moves
  /// it alone, and the walk places the others after it.
  (int, double) _laidOutEnd() {
    int last = indexOf(firstChild!) - 1;
    double end = childScrollOffset(firstChild!)!;
    for (
      RenderBox? child = firstChild;
      child != null;
      child = childAfter(child)
    ) {
      last = indexOf(child);
      end += child.hasSize
          ? paintExtentOf(child)
          : _extentCache.heightOf(last, _extentCache.mean);
    }
    return (last, end);
  }

  /// Where the heights around the laid-out rows put [row].
  double _offsetOf(int row) {
    final int first = indexOf(firstChild!);
    final double top = childScrollOffset(firstChild!)!;
    if (row < first) {
      final double estimate = _extentCache.estimateAbove(first, top);
      double offset = 0.0;
      for (int i = 0; i < row; i++) {
        offset += _extentCache.heightOf(i, estimate);
      }
      return math.min(offset, top);
    }
    final (int last, double end) = _laidOutEnd();
    if (row <= last) {
      double offset = top;
      for (int i = first; i < row; i++) {
        offset += _extentCache.heightOf(i, _extentCache.mean);
      }
      return offset;
    }
    double offset = end;
    for (int i = last + 1; i < row; i++) {
      offset += _extentCache.heightOf(i, _extentCache.mean);
    }
    return offset;
  }

  /// Whether the view has moved so far that no row in view in the last
  /// layout is in view in this one, which holds no other row in place either.
  bool get _holdsNothingInView =>
      !_holdsStart &&
      (constraints.scrollOffset - _laidOutAt).abs() >=
          constraints.viewportMainAxisExtent;

  /// Whether the first child is row 0 and no row in view has to be held, so
  /// that row 0 can be put at offset 0 without a correction.
  bool get _startsAtRowZero => _holdsNothingInView && indexOf(firstChild!) == 0;

  /// The position that scrolls this sliver.
  ScrollPosition? get _position {
    final RenderAbstractViewport? viewport = RenderAbstractViewport.maybeOf(
      this,
    );
    if (viewport is! RenderViewportBase) {
      return null;
    }
    final ViewportOffset offset = viewport.offset;
    return offset is ScrollPosition ? offset : null;
  }

  /// Whether an animation to a fixed offset moves the view. Its next tick
  /// sets an offset of its own and undoes a correction.
  bool get _isDriven =>
      constraints.userScrollDirection == ScrollDirection.idle &&
      (_position?.isScrollingNotifier.value ?? false);

  void _correct(double correction) {
    assert(() {
      _debugCorrections++;
      return true;
    }());
    geometry = SliverGeometry(scrollOffsetCorrection: correction);
  }

  void _correctInPass(double correction) {
    _consecutiveCorrectionCycles += 1;
    _correct(correction);
  }

  /// Moves the first child, at offset 0, down by the height of the rows above
  /// it, and returns that height: a correction that holds all of it is
  /// followed by no other for the same rows.
  double _makeRoomAbove() {
    final int first = indexOf(firstChild!);
    if (first == 0) {
      return 0.0;
    }
    final double above = _extentCache.extentAbove(first);
    (firstChild!.parentData! as SliverMultiBoxAdaptorParentData).layoutOffset =
        above;
    return above;
  }

  /// Drops every child and starts the layout at [row], at [offset], with the
  /// rows of the chain of floats that reaches it laid out above it.
  ///
  /// With [holding], an offset in the row by the height [taken] the row was
  /// taken to have, the part of the row above that offset is the same share
  /// of the height it has. Left at [offset], a row lower than it was taken to
  /// be would end above [holding], and the rows after it would have to fill
  /// the difference, however many that takes.
  void _startAt(
    int row,
    double offset,
    BoxConstraints plain, {
    double? holding,
    double taken = 0.0,
  }) {
    assert(() {
      _debugJumpStarts++;
      return true;
    }());
    _chainRowsHeldFrom = null;
    final bool isReached =
        _floatHostRows.isNotEmpty && _chainStartAbove(row) != null;
    collectGarbage(childCount, 0);
    if (!addInitialChild(index: row, layoutOffset: offset)) {
      return;
    }
    final RenderBox child = firstChild!;
    final (RenderBox? above, double extent) = isReached
        ? _insertLeadingRows(plain)
        : (null, 0.0);
    double top = offset;
    if (holding != null) {
      child.layout(
        _rowConstraints(plain, row, childBefore(child)),
        parentUsesSize: true,
      );
      final double height = paintExtentOf(child);
      if (height != taken) {
        final double share = ((holding - offset) / taken).clamp(0.0, 1.0);
        top = math.max(0.0, holding - share * height);
        (child.parentData! as SliverMultiBoxAdaptorParentData).layoutOffset =
            top;
      }
    }
    if (above != null) {
      (above.parentData! as SliverMultiBoxAdaptorParentData).layoutOffset =
          top - extent;
    }
  }

  /// Starts the layout of the cache region, from [from] to [to], at a row
  /// placed by the heights before it when the region has left the laid-out
  /// rows, and returns where the document ends when the rows run out.
  ///
  /// Only a scroll starts one. A row that changes its height above a view
  /// that stands still is laid out and measured, or the view would move by
  /// the error of its estimate.
  _RowsEnd? _startJump(double from, double to, BoxConstraints plain) {
    final int? start = _nextStart;
    _nextStart = null;
    final double offset = constraints.scrollOffset;
    if (_laidOutFrom.isNaN || !to.isFinite || !_canSkipRows) {
      return null;
    }
    final int count = _extentCache.blockCount;
    final int first = indexOf(firstChild!);
    final double firstOffset = childScrollOffset(firstChild!)!;
    final double viewEnd = offset + constraints.remainingPaintExtent;
    if (start != null && start < count) {
      final (int last, double end) = _laidOutEnd();
      final double total = _estimatedEnd(first, last, firstOffset, end);
      _holdsStart = true;
      _startAt(start, offset, plain);
      return (end: math.min(viewEnd, total), isExact: false);
    }
    if (offset == 0.0 && offset != _laidOutAt && constraints.overlap >= 0.0) {
      // The start of the document wins over what was in view: an animation
      // can have left the rows away from where the heights put them.
      if (first == 0) {
        (firstChild!.parentData! as SliverMultiBoxAdaptorParentData)
                .layoutOffset =
            0.0;
        return null;
      }
      if (!_extentCache.isMeasuredAbove(first) ||
          (_extentCache.extentAbove(first) - firstOffset).abs() >
              precisionErrorTolerance) {
        _startAt(0, 0.0, plain);
        return null;
      }
    }
    if (from == _laidOutFrom) {
      return null;
    }
    if (first > 0 && to <= firstOffset) {
      final double estimate = _extentCache.estimateAbove(first, firstOffset);
      final (int row, double rowOffset) = _rowHolding(
        from,
        first: 0,
        firstOffset: 0.0,
        last: first - 1,
        estimate: estimate,
      );
      if (row < first - 1 || firstOffset - to > to - from) {
        _startAtRowHolding(from, row, rowOffset, estimate, plain);
      }
      return (end: viewEnd, isExact: false);
    }
    final (int last, double end) = _laidOutEnd();
    // A view that moves down by more than its height skips rows wherever it
    // goes. In one that moves less the rows follow those it showed.
    final bool skips =
        offset - _laidOutAt >
        constraints.viewportMainAxisExtent + precisionErrorTolerance;
    if (last >= count - 1 || (from < end && !skips)) {
      return null;
    }
    // This one sum is the end the view was told of. A second one, adding the
    // mean row by row, would differ from it by a rounding error, and put the
    // last row just outside the view.
    final double total = _estimatedEnd(first, last, firstOffset, end);
    // The end asked for is that of the view as it was last laid out. One that
    // gets lower in the same frame would stop short of it.
    final double lowered = math.max(
      0.0,
      _laidOutViewport - constraints.viewportMainAxisExtent,
    );
    if (viewEnd + lowered >= total - 0.5) {
      if (last < count - 2) {
        _startAtEnd(total, plain);
      }
      return (end: total, isExact: true);
    }
    if (from >= end) {
      final (int row, double rowOffset) = _rowHolding(
        from,
        first: last + 1,
        firstOffset: end,
        last: count - 1,
        estimate: _extentCache.mean,
      );
      if (row > last + 1 || from - end > to - from) {
        _startAtRowHolding(from, row, rowOffset, _extentCache.mean, plain);
      }
    }
    return (end: viewEnd, isExact: false);
  }

  double _estimatedEnd(int first, int last, double top, double bottom) =>
      childManager.estimateMaxScrollOffset(
        constraints,
        firstIndex: first,
        lastIndex: last,
        leadingScrollOffset: top,
        trailingScrollOffset: bottom,
      );

  /// Drops every child and lays out the last row with its bottom at [end].
  void _startAtEnd(double end, BoxConstraints plain) {
    assert(() {
      _debugJumpStarts++;
      return true;
    }());
    _chainRowsHeldFrom = null;
    final int last = _extentCache.blockCount - 1;
    collectGarbage(childCount, 0);
    if (!addInitialChild(index: last, layoutOffset: end)) {
      return;
    }
    final RenderBox row = firstChild!
      ..layout(_rowConstraints(plain, last, null), parentUsesSize: true);
    (row.parentData! as SliverMultiBoxAdaptorParentData).layoutOffset = math
        .max(0.0, end - paintExtentOf(row));
  }

  /// Starts the layout at [row], which holds [target] with its top at
  /// [offset]. [estimate] is its height when it is not measured.
  void _startAtRowHolding(
    double target,
    int row,
    double offset,
    double estimate,
    BoxConstraints plain,
  ) {
    // Row 0 is at 0, when that leaves no more than a viewport to fill.
    final bool isStart =
        row == 0 && target <= constraints.viewportMainAxisExtent;
    _startAt(
      row,
      offset,
      plain,
      holding: isStart ? null : target,
      taken: _extentCache.heightOf(row, estimate),
    );
  }

  /// The row, from [first] at [firstOffset] to [last], that holds the offset
  /// [target], and its offset.
  (int, double) _rowHolding(
    double target, {
    required int first,
    required double firstOffset,
    required int last,
    required double estimate,
  }) {
    int row = first;
    double offset = firstOffset;
    while (row < last) {
      final double next = offset + _extentCache.heightOf(row, estimate);
      if (next > target) {
        break;
      }
      offset = next;
      row++;
    }
    return (row, offset);
  }

  /// Moves the rows, the last of which ends at [from], so that it ends where
  /// [rowsEnd] has it, and returns whether they had to move. Rows that reach
  /// beyond the bottom of the view are left as they are, unless the end is
  /// exact.
  bool _moveRowsToEnd(double from, _RowsEnd rowsEnd) {
    final double delta = rowsEnd.end - from;
    if (delta <= precisionErrorTolerance &&
        (!rowsEnd.isExact || delta >= -precisionErrorTolerance)) {
      return false;
    }
    for (
      RenderBox? child = firstChild;
      child != null;
      child = childAfter(child)
    ) {
      final SliverMultiBoxAdaptorParentData data =
          child.parentData! as SliverMultiBoxAdaptorParentData;
      data.layoutOffset = data.layoutOffset! + delta;
    }
    return true;
  }

  /// Whether the first child stands above offset 0, or row 0 away from it, as
  /// an animation leaves them, or the rows above it are taken to be so much higher or lower
  /// than the measured ones that the scroll extent misleads: by more than a
  /// viewport in all, and by half or twice the mean each.
  bool get _isEstimateOff {
    if (firstChild == null) {
      return false;
    }
    final int first = indexOf(firstChild!);
    final double? offset = childScrollOffset(firstChild!);
    if (offset == null) {
      return false;
    }
    if (first == 0) {
      return offset.abs() > precisionErrorTolerance;
    }
    if (offset < -precisionErrorTolerance) {
      return true;
    }
    return !_extentCache.isMeasuredAbove(first) &&
        _extentCache.isEstimateOff(
          first,
          offset,
          constraints.viewportMainAxisExtent,
        );
  }

  bool _restCheckScheduled = false;

  /// Whether the next layout moves the rows to where the heights above them
  /// put them, or, when it cannot, asks again once it has finished.
  bool _settlesEstimate = false;

  /// The position whose rest is awaited.
  ScrollPosition? _awaited;

  void _awaitRestOf(ScrollPosition? position) {
    if (identical(position, _awaited)) {
      return;
    }
    _awaited?.isScrollingNotifier.removeListener(_handleRest);
    _awaited = position;
    position?.isScrollingNotifier.addListener(_handleRest);
  }

  void _handleRest() {
    if (_awaited!.isScrollingNotifier.value) {
      return;
    }
    _awaitRestOf(null);
    _settleAtRest();
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  /// Settles an estimate that is off ([_isEstimateOff]) in the first frame in
  /// which the view is at rest.
  void _settleAtRest() {
    if (_restCheckScheduled || !_isEstimateOff) {
      return;
    }
    _restCheckScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((Duration _) {
      _restCheckScheduled = false;
      final ScrollPosition? position = attached ? _position : null;
      if (position == null) {
        return;
      }
      if (position.isScrollingNotifier.value) {
        _awaitRestOf(position);
        return;
      }
      _settlesEstimate = true;
      markNeedsLayout();
    });
  }

  /// Corrects the scroll offset, and the rows with it, to what the heights
  /// above the first child make it, when [_settleAtRest] asked for it, the
  /// view has not moved since, the rows are those last laid out, and a height
  /// is measured, which none is when the width has changed; returns whether
  /// it did.
  ///
  /// The scroll physics keep a position in range when a layout makes the
  /// document shorter, as an edit does, but not one that the same layout has
  /// corrected: it would be left past the end, and spring back.
  bool _settleEstimate() {
    if (!_settlesEstimate ||
        constraints.scrollOffset != _laidOutAt ||
        _extentCache.generation != _laidOutGeneration ||
        _extentCache.mean <= 0.0 ||
        (_position?.isScrollingNotifier.value ?? true)) {
      return false;
    }
    _settlesEstimate = false;
    if (!_isEstimateOff) {
      return false;
    }
    final int first = indexOf(firstChild!);
    final double offset = childScrollOffset(firstChild!)!;
    final double correction = first == 0
        ? -math.min(offset, constraints.scrollOffset)
        : _extentCache.extentAbove(first) - offset;
    if (correction.abs() <= precisionErrorTolerance) {
      return false;
    }
    (firstChild!.parentData! as SliverMultiBoxAdaptorParentData).layoutOffset =
        first == 0 ? 0.0 : offset + correction;
    _laidOutAt += correction;
    _correct(correction);
    return true;
  }

  /// Gives the rows kept alive outside the laid-out ones the offsets the
  /// heights between them make, as those have changed since the rows were
  /// laid out: the order of a selection is read from where its rows are.
  void _placeKeptRows() {
    List<SliverMultiBoxAdaptorParentData>? kept;
    visitChildren((RenderObject child) {
      final SliverMultiBoxAdaptorParentData data =
          child.parentData! as SliverMultiBoxAdaptorParentData;
      if (data.keptAlive) {
        (kept ??= <SliverMultiBoxAdaptorParentData>[]).add(data);
      }
    });
    if (kept == null || firstChild == null) {
      return;
    }
    for (final SliverMultiBoxAdaptorParentData data in kept!) {
      data.layoutOffset = _offsetOf(data.index!);
    }
  }

  @override
  void performLayout() {
    assert(() {
      _debugLayoutPasses++;
      return true;
    }());
    final SliverConstraints constraints = this.constraints;
    _extentCache.syncCrossAxisExtent(constraints.crossAxisExtent);
    childManager.didStartLayout();
    childManager.setDidUnderflow(false);

    final double scrollOffset =
        constraints.scrollOffset + constraints.cacheOrigin;
    assert(scrollOffset >= 0.0);
    final double remainingExtent = constraints.remainingCacheExtent;
    assert(remainingExtent >= 0.0);
    final double targetEndScrollOffset = scrollOffset + remainingExtent;
    final BoxConstraints childConstraints = constraints.asBoxConstraints();

    if (firstChild == null) {
      if (!addInitialChild()) {
        _consecutiveCorrectionCycles = 0;
        geometry = SliverGeometry.zero;
        _reportScrollExtent(0.0);
        childManager.didFinishLayout();
        return;
      }
    }

    RenderBox? earliestUsefulChild = firstChild;

    if (childScrollOffset(firstChild!) == null) {
      int leadingChildrenWithoutLayoutOffset = 0;
      while (earliestUsefulChild != null &&
          childScrollOffset(earliestUsefulChild) == null) {
        earliestUsefulChild = childAfter(earliestUsefulChild);
        leadingChildrenWithoutLayoutOffset += 1;
      }
      collectGarbage(leadingChildrenWithoutLayoutOffset, 0);
      if (firstChild == null) {
        if (!addInitialChild()) {
          _consecutiveCorrectionCycles = 0;
          geometry = SliverGeometry.zero;
          _reportScrollExtent(0.0);
          childManager.didFinishLayout();
          return;
        }
      }
    }

    if (_settleEstimate()) {
      return;
    }
    _layoutRows(
      scrollOffset,
      targetEndScrollOffset,
      childConstraints,
      rowsEnd: _startJump(
        scrollOffset,
        targetEndScrollOffset,
        childConstraints,
      ),
    );
    if (geometry!.scrollOffsetCorrection case final double correction) {
      _laidOutAt += correction;
      return;
    }
    final bool scrolled = scrollOffset != _laidOutFrom;
    _laidOutFrom = scrollOffset;
    _laidOutAt = constraints.scrollOffset;
    _laidOutGeneration = _extentCache.generation;
    _laidOutViewport = constraints.viewportMainAxisExtent;
    _holdsStart = false;
    // Selection reads where kept rows are in this same frame.
    _placeKeptRows();
    if (scrolled || _settlesEstimate) {
      _settlesEstimate = false;
      _settleAtRest();
    }
  }

  /// Fills the cache region, from [scrollOffset] to [targetEndScrollOffset],
  /// with rows, walking up and down from the first child, and sets the
  /// geometry or a correction of the scroll offset.
  ///
  /// When the rows run out before they reach [rowsEnd], they move so that the
  /// last one ends there, once, and the region is filled again, upwards.
  void _layoutRows(
    double scrollOffset,
    double targetEndScrollOffset,
    BoxConstraints childConstraints, {
    _RowsEnd? rowsEnd,
  }) {
    final SliverConstraints constraints = this.constraints;
    int leadingGarbage = 0;
    int trailingGarbage = 0;
    bool reachedEnd = false;
    RenderBox? leadingChildWithLayout;
    RenderBox? trailingChildWithLayout;

    // Loop 1: Find the last child that is at or before scrollOffset.
    double pendingCorrectionFromLoop1 = 0.0;
    RenderBox? earliestUsefulChild = firstChild;

    // Whether row 0 stays away from offset 0 until the view is at rest.
    bool startWaits = false;
    for (
      double earliestScrollOffset = childScrollOffset(earliestUsefulChild!)!;
      earliestScrollOffset > scrollOffset;
      earliestScrollOffset = childScrollOffset(earliestUsefulChild)!
    ) {
      final (RenderBox? inserted, double insertedExtent) = _insertLeadingRows(
        childConstraints,
      );
      earliestUsefulChild = inserted;
      if (earliestUsefulChild == null) {
        final SliverMultiBoxAdaptorParentData childParentData =
            firstChild!.parentData! as SliverMultiBoxAdaptorParentData;
        // Row 0 is at its offset, or at the top of the view when that is
        // above it: nothing is above row 0.
        final double startOffset = _holdsNothingInView
            ? 0.0
            : math.min(childParentData.layoutOffset!, constraints.scrollOffset);
        if (startOffset > precisionErrorTolerance && _isDriven) {
          childParentData.layoutOffset = startOffset;
          earliestUsefulChild = firstChild;
          startWaits = true;
          break;
        }
        childParentData.layoutOffset = 0.0;

        if (startOffset <= precisionErrorTolerance) {
          firstChild!.layout(
            _rowConstraints(childConstraints, indexOf(firstChild!), null),
            parentUsesSize: true,
          );
          earliestUsefulChild = firstChild;
          leadingChildWithLayout = earliestUsefulChild;
          trailingChildWithLayout ??= earliestUsefulChild;
          break;
        } else {
          _correctInPass(-startOffset);
          return;
        }
      }

      final double firstChildScrollOffset =
          earliestScrollOffset - insertedExtent;
      if (firstChildScrollOffset < -precisionErrorTolerance) {
        final SliverMultiBoxAdaptorParentData childParentData =
            firstChild!.parentData! as SliverMultiBoxAdaptorParentData;
        childParentData.layoutOffset = 0.0;
        final double correction = -firstChildScrollOffset;
        if (_startsAtRowZero) {
          leadingChildWithLayout = earliestUsefulChild;
          trailingChildWithLayout ??= earliestUsefulChild;
          break;
        }
        if (_isDriven && constraints.overlap >= 0.0) {
          childParentData.layoutOffset = firstChildScrollOffset;
          leadingChildWithLayout = earliestUsefulChild;
          trailingChildWithLayout ??= earliestUsefulChild;
          break;
        }
        if (scrollOffset >= precisionErrorTolerance) {
          _correctInPass(correction + _makeRoomAbove());
          return;
        }
        // When scrollOffset < precisionErrorTolerance, continue into Loop 2 to
        // batch leading prepends in the same layout pass.
        pendingCorrectionFromLoop1 = correction;
        leadingChildWithLayout = earliestUsefulChild;
        trailingChildWithLayout ??= earliestUsefulChild;
        break;
      }

      final SliverMultiBoxAdaptorParentData childParentData =
          earliestUsefulChild.parentData! as SliverMultiBoxAdaptorParentData;
      childParentData.layoutOffset = firstChildScrollOffset < 0.0
          ? 0.0
          : firstChildScrollOffset;
      assert(earliestUsefulChild == firstChild);
      leadingChildWithLayout = earliestUsefulChild;
      trailingChildWithLayout ??= earliestUsefulChild;
    }

    // Loop 2: When scrollOffset is at zero, walk back to index 0 (or until the
    // accumulated correction covers the overscroll and trailing cache margin).
    // Under an animation the rows are left where loop 1 put them, which covers
    // the region.
    if (scrollOffset < precisionErrorTolerance &&
        !(constraints.overlap >= 0.0 && _isDriven)) {
      if (indexOf(firstChild!) == 0 &&
          childScrollOffset(firstChild!)! < -precisionErrorTolerance) {
        pendingCorrectionFromLoop1 -= childScrollOffset(firstChild!)!;
        (firstChild!.parentData! as SliverMultiBoxAdaptorParentData)
                .layoutOffset =
            0.0;
      }
      final double batchTarget = _computeBatchTarget(constraints);
      double totalCorrection = pendingCorrectionFromLoop1;
      if (totalCorrection > precisionErrorTolerance &&
          (indexOf(firstChild!) == 0 || totalCorrection >= batchTarget)) {
        _correctInPass(totalCorrection + _makeRoomAbove());
        return;
      }
      while (indexOf(firstChild!) > 0) {
        final double earliestScrollOffset = childScrollOffset(firstChild!)!;
        final (RenderBox? leading, double leadingExtent) = _insertLeadingRows(
          childConstraints,
        );
        if (leading == null) {
          break;
        }
        earliestUsefulChild = leading;
        final double firstChildScrollOffset =
            earliestScrollOffset - leadingExtent;
        final SliverMultiBoxAdaptorParentData childParentData =
            firstChild!.parentData! as SliverMultiBoxAdaptorParentData;
        if (firstChildScrollOffset < -precisionErrorTolerance) {
          totalCorrection += -firstChildScrollOffset;
          childParentData.layoutOffset = 0.0;
          if (_startsAtRowZero) {
            totalCorrection = 0.0;
            leadingChildWithLayout = earliestUsefulChild;
            trailingChildWithLayout ??= earliestUsefulChild;
            break;
          }
        } else {
          childParentData.layoutOffset = firstChildScrollOffset < 0.0
              ? 0.0
              : firstChildScrollOffset;
          leadingChildWithLayout = earliestUsefulChild;
          trailingChildWithLayout ??= earliestUsefulChild;
        }
        if (totalCorrection > precisionErrorTolerance &&
            (indexOf(firstChild!) == 0 || totalCorrection >= batchTarget)) {
          _correctInPass(totalCorrection + _makeRoomAbove());
          return;
        }
      }
      if (totalCorrection > precisionErrorTolerance) {
        _correctInPass(totalCorrection + _makeRoomAbove());
        return;
      }
    }

    assert(earliestUsefulChild == firstChild);
    assert(
      startWaits || childScrollOffset(earliestUsefulChild!)! <= scrollOffset,
    );

    if (leadingChildWithLayout == null) {
      earliestUsefulChild!.layout(
        _rowConstraints(childConstraints, indexOf(earliestUsefulChild), null),
        parentUsesSize: true,
      );
      leadingChildWithLayout = earliestUsefulChild;
      trailingChildWithLayout = earliestUsefulChild;
    }
    trailingChildWithLayout ??= firstChild;
    if (_floatHostRows.isNotEmpty) {
      // Every row is laid out forward from the first, which starts a chain
      // of floats or lies outside one, so each receives the floats of the
      // rows above it and joins their chain.
      _settleRow(earliestUsefulChild!, indexOf(earliestUsefulChild), null);
      trailingChildWithLayout = earliestUsefulChild;
    }

    bool inLayoutRange = true;
    RenderBox? child = earliestUsefulChild;
    int index = indexOf(child!);
    double endScrollOffset = childScrollOffset(child)! + paintExtentOf(child);
    bool advance() {
      assert(child != null);
      if (child == trailingChildWithLayout) {
        inLayoutRange = false;
      }
      final RenderBox previous = child!;
      child = childAfter(child!);
      if (child == null) {
        inLayoutRange = false;
      }
      index += 1;
      if (!inLayoutRange) {
        // Row r + 1, laid out forward after row r, receives the floats row r
        // hands on.
        final BoxConstraints rowConstraints = _rowConstraints(
          childConstraints,
          index,
          previous,
        );
        if (child == null || indexOf(child!) != index) {
          child = insertAndLayoutChild(
            rowConstraints,
            after: trailingChildWithLayout,
            parentUsesSize: true,
          );
          if (child == null) {
            return false;
          }
        } else {
          child!.layout(rowConstraints, parentUsesSize: true);
        }
        if (_floatHostRows.isNotEmpty) {
          _settleRow(child!, index, previous);
        }
        trailingChildWithLayout = child;
      }
      assert(child != null);
      final SliverMultiBoxAdaptorParentData childParentData =
          child!.parentData! as SliverMultiBoxAdaptorParentData;
      childParentData.layoutOffset = endScrollOffset;
      assert(childParentData.index == index);
      endScrollOffset = childScrollOffset(child!)! + paintExtentOf(child!);
      return true;
    }

    while (endScrollOffset < scrollOffset) {
      leadingGarbage += 1;
      if (!advance()) {
        assert(leadingGarbage == childCount);
        assert(child == null);
        _recordMeasuredExtents(childCount);
        if (rowsEnd != null && _moveRowsToEnd(endScrollOffset, rowsEnd)) {
          _layoutRows(scrollOffset, targetEndScrollOffset, childConstraints);
          return;
        }
        collectGarbage(leadingGarbage - 1, 0);
        assert(firstChild == lastChild);
        final double extent =
            childScrollOffset(lastChild!)! + paintExtentOf(lastChild!);
        _consecutiveCorrectionCycles = 0;
        geometry = SliverGeometry(scrollExtent: extent, maxPaintExtent: extent);
        _reportScrollExtent(extent);
        return;
      }
    }

    while (endScrollOffset < targetEndScrollOffset) {
      if (!advance()) {
        reachedEnd = true;
        break;
      }
    }
    if (reachedEnd && _floatHostRows.isNotEmpty) {
      // The chain the last row belongs to ends with the document, which
      // holds its floats: its last row extends to the lowest float bottom.
      final RenderBox last = lastChild!;
      final int? open = _chainStartOf(last);
      if (open != null) {
        _recordChain(open, indexOf(last));
      }
      if (layoutRowAroundFloats(last)) {
        endScrollOffset = childScrollOffset(last)! + paintExtentOf(last);
      }
    }

    if (reachedEnd && rowsEnd != null) {
      _recordMeasuredExtents(childCount);
      if (_moveRowsToEnd(endScrollOffset, rowsEnd)) {
        _layoutRows(scrollOffset, targetEndScrollOffset, childConstraints);
        return;
      }
    }

    if (child != null) {
      child = childAfter(child!);
      while (child != null) {
        trailingGarbage += 1;
        child = childAfter(child!);
      }
    }

    // The rows passed over are measured too. Those after the region are as
    // an earlier layout left them.
    _recordMeasuredExtents(childCount - trailingGarbage);
    collectGarbage(_leadingGarbageByChain(leadingGarbage), trailingGarbage);

    assert(debugAssertChildListIsNonEmptyAndContiguous());
    final double estimatedMaxScrollOffset;
    if (reachedEnd) {
      estimatedMaxScrollOffset = endScrollOffset;
    } else {
      estimatedMaxScrollOffset = childManager.estimateMaxScrollOffset(
        constraints,
        firstIndex: indexOf(firstChild!),
        lastIndex: indexOf(lastChild!),
        leadingScrollOffset: childScrollOffset(firstChild!),
        trailingScrollOffset: endScrollOffset,
      );
      assert(
        estimatedMaxScrollOffset >=
            endScrollOffset - childScrollOffset(firstChild!)!,
      );
    }
    // Above a row 0 away from offset 0 is room no row has.
    final double startScrollOffset = indexOf(firstChild!) == 0
        ? 0.0
        : childScrollOffset(firstChild!)!;
    final double paintExtent = calculatePaintOffset(
      constraints,
      from: startScrollOffset,
      to: endScrollOffset,
    );
    final double cacheExtent = calculateCacheOffset(
      constraints,
      from: startScrollOffset,
      to: endScrollOffset,
    );
    final double targetEndScrollOffsetForPaint =
        constraints.scrollOffset + constraints.remainingPaintExtent;
    _consecutiveCorrectionCycles = 0;
    geometry = SliverGeometry(
      scrollExtent: estimatedMaxScrollOffset,
      paintExtent: paintExtent,
      cacheExtent: cacheExtent,
      maxPaintExtent: estimatedMaxScrollOffset,
      hasVisualOverflow:
          endScrollOffset > targetEndScrollOffsetForPaint ||
          constraints.scrollOffset > 0.0,
    );

    if (estimatedMaxScrollOffset == endScrollOffset) {
      childManager.setDidUnderflow(true);
    }
    _reportScrollExtent(estimatedMaxScrollOffset);
    childManager.didFinishLayout();
  }
}

/// Whether the block at [index] of a host's [blockCount] top-level blocks
/// has block spacing after it: every block but the last, and the last too
/// when the host asks for [trailingSpacing].
bool blockHasBottomSpacing(
  int index,
  int blockCount, {
  required bool trailingSpacing,
}) => !(index == blockCount - 1 && !trailingSpacing);

/// The spacing a host's top-level row adds after its block: [blockSpacing]
/// when [hasBottomSpacing] (see [blockHasBottomSpacing]), else none.
///
/// Every host builds its row widgets and its decoration row anchors with
/// this value, so a decorated box leaves out exactly the spacing the row
/// draws.
double blockBottomSpacing({
  required bool hasBottomSpacing,
  required double blockSpacing,
}) => hasBottomSpacing ? blockSpacing : 0.0;
