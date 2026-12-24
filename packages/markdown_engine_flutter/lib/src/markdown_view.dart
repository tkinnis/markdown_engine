import 'dart:async' show scheduleMicrotask;

import 'package:flutter/foundation.dart'
    show ValueListenable, listEquals, visibleForTesting;
// Keeps MaterialLocalizations/SelectionArea compatibility with Flutter 3.32-3.50+ callers.
// ignore: deprecated_member_use
import 'package:flutter/material.dart'
    show MaterialLocalizations, SelectionArea;
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart' show SchedulerBinding;
import 'package:flutter/widgets.dart';
import 'package:markdown_engine/markdown_engine.dart';
// ignore: implementation_imports
import 'package:markdown_engine/src/float_hosts.dart'
    show floatCountOf, floatHostIndicesOf, hasFloatHosts;
// ignore: implementation_imports
import 'package:markdown_engine/src/stream_text_revisions.dart'
    show StreamTextRevisions;
// ignore: implementation_imports
import 'package:markdown_engine/src/streaming.dart' show streamTextRevisionsOf;

import 'block_anchor_registry.dart';
import 'block_decorations.dart';
import 'block_gap.dart' show RowBottomSpacingCache, topLevelBlockBottomSpacing;
import 'block_renderer.dart';
import 'block_scope.dart';
import 'block_selection.dart';
import 'controller.dart';
import 'delegates.dart';
import 'fast_text.dart';
import 'float_flow.dart' show rowMayReceiveFloats;
import 'omission_notice.dart';
import 'render_options.dart';
import 'row_repaint.dart';
import 'scroll_focus_reveal.dart';
import 'sliver_markdown_document.dart';
import 'streaming_canvas.dart';
import 'theme.dart';

/// High-performance Flutter Markdown viewer supporting lazy sliver
/// virtualization, zero-reparse theme switching, pre-parsed documents, and
/// live incremental streaming.
final class MarkdownView extends StatefulWidget {
  /// Creates a [MarkdownView] that parses [data] once in widget state and
  /// incrementally updates on subsequent [data] edits.
  const MarkdownView(
    String data, {
    super.key,
    this.options,
    this.engine = const MarkdownEngine(),
    this.controller,
    this.initialPlace,
    this.theme,
    this.delegates = const MarkdownBuilderDelegates(),
    this.renderOptions = const MarkdownRenderOptions(),
    this.selectable = true,
    this.focusNode,
    this.scrollable = true,
    this.showFrontmatter = true,
    this.remoteImagesApproved = false,
    this.padding = EdgeInsets.zero,
    this.scrollController,
    this.physics,
    this.shrinkWrap = false,
    this.cacheExtent,
    this.blockDecorations,
    // ignore: prefer_initializing_formals
  }) : data = data,
       document = null,
       streamingController = null,
       streamListenable = null,
       streamPollInterval = null;

  /// Creates a [MarkdownView] displaying an already-parsed [MarkdownDocument]
  /// with zero parsing work inside the widget.
  const MarkdownView.document({
    super.key,
    required MarkdownDocument document,
    this.controller,
    this.initialPlace,
    this.theme,
    this.delegates = const MarkdownBuilderDelegates(),
    this.renderOptions = const MarkdownRenderOptions(),
    this.selectable = true,
    this.focusNode,
    this.scrollable = true,
    this.showFrontmatter = true,
    this.remoteImagesApproved = false,
    this.padding = EdgeInsets.zero,
    this.scrollController,
    this.physics,
    this.shrinkWrap = false,
    this.cacheExtent,
    this.blockDecorations,
  }) : data = null,
       // ignore: prefer_initializing_formals
       document = document,
       options = null,
       engine = const MarkdownEngine(),
       streamingController = null,
       streamListenable = null,
       streamPollInterval = null;

  /// Creates a [MarkdownView] bound to an incremental
  /// [StreamingMarkdownController], subscribing directly to its push
  /// notifications without polling timers.
  const MarkdownView.streaming({
    super.key,
    required StreamingMarkdownController controller,
    MarkdownController? markdownController,
    this.initialPlace,
    Listenable? listenable,
    Duration? pollInterval,
    this.theme,
    this.delegates = const MarkdownBuilderDelegates(),
    this.renderOptions = const MarkdownRenderOptions(),
    this.selectable = true,
    this.focusNode,
    this.scrollable = true,
    this.showFrontmatter = true,
    this.remoteImagesApproved = false,
    this.padding = EdgeInsets.zero,
    this.scrollController,
    this.physics,
    this.shrinkWrap = false,
    this.cacheExtent,
    this.blockDecorations,
  }) : data = null,
       document = null,
       options = null,
       engine = const MarkdownEngine(),
       streamingController = controller,
       controller = markdownController,
       streamListenable = listenable,
       streamPollInterval = pollInterval;

  /// Raw Markdown source text when constructed with the default constructor.
  final String? data;

  /// Pre-parsed [MarkdownDocument] when constructed via [MarkdownView.document].
  final MarkdownDocument? document;

  /// Incremental streaming controller when constructed via
  /// [MarkdownView.streaming].
  final StreamingMarkdownController? streamingController;

  /// Optional extra [Listenable] notifying [MarkdownView.streaming] alongside
  /// [StreamingMarkdownController]'s built-in push listener notifications.
  final Listenable? streamListenable;

  /// Deprecated no-op retained for source compatibility;
  /// [MarkdownView.streaming] uses push notifications from
  /// [StreamingMarkdownController] with zero polling timers.
  final Duration? streamPollInterval;

  /// Optional per-widget [MarkdownOptions] overriding [engine] defaults.
  final MarkdownOptions? options;

  /// Pure-Dart [MarkdownEngine] instance used when parsing [data].
  final MarkdownEngine engine;

  /// Optional [MarkdownController] exposing parsed outline, parse counts,
  /// reading position, and anchor navigation.
  final MarkdownController? controller;

  /// Reading position restored once, when the first content has been laid out
  /// and the target block is available, instead of starting at the top.
  ///
  /// A place given here replaces one set on [controller]. Later changes of this
  /// value do not move the view; use [MarkdownController.jumpToPlace]. A
  /// streamed view waits for the target block to arrive.
  ///
  /// With a [controller] the place stays where it was shown while content
  /// above it changes height, as [MarkdownController.scrollToAnchor]
  /// describes; a view without one shows the place once.
  final MarkdownReadingPlace? initialPlace;

  /// Optional [MarkdownThemeData] overriding the ambient [MarkdownTheme].
  final MarkdownThemeData? theme;

  /// Pluggable builders and security delegates for links, math, diagrams, code,
  /// and images.
  final MarkdownBuilderDelegates delegates;

  /// Render-only options controlling viewport and presentation behavior without
  /// triggering document re-parses.
  final MarkdownRenderOptions renderOptions;

  /// Whether rendered text participates in text selection via [SelectionArea]
  /// or [SelectableRegion].
  final bool selectable;

  /// Optional [FocusNode] forwarded to the enclosing [SelectionArea] or
  /// [SelectableRegion] for keyboard shortcuts such as Select All and Copy.
  final FocusNode? focusNode;

  /// Whether the view builds a virtualized [CustomScrollView] (`true`) or a
  /// compact non-scrolling [Column] (`false`).
  final bool scrollable;

  /// Whether leading YAML/TOML [FrontmatterNode] metadata cards are rendered.
  final bool showFrontmatter;

  /// Whether remote images are approved by the caller when
  /// [MarkdownBuilderDelegates.imagePolicy] is [MarkdownImagePolicy.ask].
  final bool remoteImagesApproved;

  /// Outer padding around the rendered Markdown blocks.
  final EdgeInsetsGeometry padding;

  /// Optional caller-owned [ScrollController] used when [scrollable] is `true`.
  final ScrollController? scrollController;

  /// Optional [ScrollPhysics] forwarded to the internal [CustomScrollView].
  final ScrollPhysics? physics;

  /// Whether the internal [CustomScrollView] shrink-wraps its content extent.
  final bool shrinkWrap;

  /// Optional sliver cache extent forwarded to the internal [CustomScrollView].
  final double? cacheExtent;

  /// Blocks to mark with a host-painted decoration, or `null` (the default)
  /// for none. With `null` the view builds, lays out and paints exactly as it
  /// would without this parameter.
  ///
  /// When set, every top-level row and every block built inside another
  /// block is wrapped in one layout-transparent render box, and a change of
  /// the decorated ids only repaints; see [MarkdownBlockDecorations]. A
  /// streamed view keeps to its widget-built paths while it is set.
  final MarkdownBlockDecorations? blockDecorations;

  @override
  State<MarkdownView> createState() => _MarkdownViewState();
}

enum _StreamRenderMode {
  widgetFull,
  canvasFull,
  hybridCanvasTail,
  hybridWidgetTail,
}

final class _MarkdownViewPayload {
  const _MarkdownViewPayload({
    required this.document,
    required this.theme,
    required this.delegates,
    required this.renderOptions,
    required this.controller,
    required this.showFrontmatter,
    required this.remoteImagesApproved,
    required this.onRequestLoadRemoteImages,
    required this.padding,
    required this.addAutomaticKeepAlives,
    required this.useStreamingCanvas,
    required this.blockDecorations,
    this.canvasListenable,
    this.startBlockIndex = 0,
    this.endBlockIndex,
    required this.includeTopPadding,
    this.trailingBlockSpacing = false,
    this.isEmpty = false,
    required this.revision,
  });

  final MarkdownDocument document;
  final MarkdownThemeData? theme;
  final MarkdownBuilderDelegates delegates;
  final MarkdownRenderOptions renderOptions;
  final MarkdownController? controller;
  final bool showFrontmatter;
  final bool remoteImagesApproved;
  final VoidCallback onRequestLoadRemoteImages;
  final EdgeInsetsGeometry padding;
  final bool addAutomaticKeepAlives;
  final bool useStreamingCanvas;
  final MarkdownBlockDecorations? blockDecorations;
  final ValueListenable<MarkdownStreamingCanvasPayload>? canvasListenable;
  final int startBlockIndex;
  final int? endBlockIndex;

  /// Whether a scrolling view's sliver for this payload draws [padding]'s
  /// top: the first payload sliver does while the document draws a block.
  /// No payload sliver draws the bottom, which the notice sliver after them
  /// owns, and a non-scrolling view draws the whole padding around its
  /// payload host itself.
  final bool includeTopPadding;
  final bool trailingBlockSpacing;
  final bool isEmpty;
  final int revision;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is _MarkdownViewPayload && revision == other.revision;

  @override
  int get hashCode => revision.hashCode;
}

final class _MarkdownViewState extends State<MarkdownView>
    implements BlockVisibilityLookupHost {
  late MarkdownDocument _document;

  /// Controller that records mounted blocks for a view without a
  /// [MarkdownView.controller], created for an [MarkdownView.initialPlace] or
  /// for a reader of [MarkdownBlockVisibility].
  MarkdownController? _blockRegistry;
  bool _registryWanted = false;
  ScrollController? _ownedScrollController;
  MarkdownStreamEndFollower? _streamEndFollower;
  bool _remoteImagesApprovedLocally = false;
  bool _lastStreamFinished = false;

  /// The streaming controller's settled prefix when the view last synced.
  int _lastStreamSettledPrefix = 0;
  int _payloadRevision = 0;
  int _tailPayloadRevision = 0;
  late final ValueNotifier<_MarkdownViewPayload> _payloadNotifier;
  ValueNotifier<_MarkdownViewPayload>? _tailPayloadNotifier;
  final Map<String, ValueNotifier<MarkdownBlockNode>> _slotNotifiers =
      <String, ValueNotifier<MarkdownBlockNode>>{};
  List<MarkdownBlockNode> _lastStreamBlocks = const <MarkdownBlockNode>[];

  /// The float hosts of the streamed document the widget-built slivers were
  /// last built from ([floatHostIndicesOf]); a block that starts or stops
  /// hosting a float changes which rows receive floats.
  List<int> _lastStreamFloatHosts = const <int>[];
  int _lastSettledScanStart = 0;
  int _lastSettledCount = 0;
  bool _hadNonScrollingFallback = false;
  bool _hasMountedContent = false;
  bool? _lastPayloadStreamActive;
  MarkdownStreamIdentity? _lastPayloadStream;
  MarkdownOptions? _lastPayloadDocOptions;
  MarkdownThemeData? _lastPayloadTheme;
  MarkdownBuilderDelegates? _lastPayloadDelegates;
  MarkdownRenderOptions? _lastPayloadRenderOptions;
  MarkdownController? _lastPayloadController;
  bool? _lastPayloadShowFrontmatter;
  bool? _lastPayloadRemoteImagesApproved;
  MarkdownBlockDecorations? _lastPayloadBlockDecorations;
  _StreamRenderMode? _lastStreamMode;
  bool _lastTailWasEmpty = true;
  ValueNotifier<MarkdownStreamingCanvasPayload>? _canvasNotifier;
  ValueNotifier<MarkdownStreamingCanvasPayload>? _tailCanvasNotifier;
  int _canvasRevision = 0;
  int _tailCanvasRevision = 0;
  bool _lastUsedStreamingCanvas = false;
  int _settledCanvasCheckedCount = 0;
  bool _settledCanvasSupported = true;
  EdgeInsetsGeometry? _lastPayloadPadding;
  _MarkdownSelectionContainerDelegate? _selectionDelegate;
  late final _DocumentNoticeSource _noticeSource;
  MarkdownBuilderDelegates? _cachedCanvasDelegatesRef;
  bool _cachedCanUseStreamingCanvasDelegates = false;

  Widget? _cachedRootContent;
  bool? _cachedSelectable;
  FocusNode? _cachedFocusNode;
  bool? _cachedScrollable;
  ScrollController? _cachedScrollController;
  ScrollPhysics? _cachedPhysics;
  bool? _cachedShrinkWrap;
  double? _cachedCacheExtent;
  bool? _cachedHadAncestorRegistrar;
  bool? _cachedHasMaterialLocalizations;
  bool? _cachedHasSelectableRegionEnv;
  bool? _cachedHasStreamingController;
  bool? _cachedFollowStreamEnd;

  /// Tab and Shift+Tab across the rows the scrolling shell has not built.
  late final ScrollFocusReveal _focusReveal = ScrollFocusReveal(
    () => _effectiveScrollController,
  );

  ScrollController get _effectiveScrollController {
    final ScrollController? external = widget.scrollController;
    if (external != null) {
      return external;
    }
    return _ownedScrollController ??= ScrollController();
  }

  bool get _effectiveRemoteImagesApproved =>
      widget.remoteImagesApproved ||
      widget.delegates.remoteImagesApproved ||
      _remoteImagesApprovedLocally;

  void _disposeSlotNotifiers() {
    for (final ValueNotifier<MarkdownBlockNode> notifier
        in _slotNotifiers.values) {
      notifier.dispose();
    }
    _slotNotifiers.clear();
    _lastStreamBlocks = const <MarkdownBlockNode>[];
    _lastSettledScanStart = 0;
  }

  ValueNotifier<MarkdownBlockNode> _slotListenableFor(MarkdownBlockNode block) {
    final String slotId = topLevelSlotIdOf(block, stream: _stream);
    final ValueNotifier<MarkdownBlockNode>? existing = _slotNotifiers[slotId];
    if (existing != null) {
      if (!identical(existing.value, block)) {
        existing.value = block;
      }
      return existing;
    }
    return _slotNotifiers[slotId] = ValueNotifier<MarkdownBlockNode>(block);
  }

  /// Drops the slots of blocks [_document] does not hold, which text the
  /// stream replaced leaves behind.
  ///
  /// A mounted slot may listen to one until the view is built again, so the
  /// notifiers are let go, not disposed.
  void _dropReplacedSlots() {
    if (_slotNotifiers.isEmpty) {
      return;
    }
    final Set<String> held = <String>{
      for (final MarkdownBlockNode block in _document.blocks)
        topLevelSlotIdOf(block, stream: _stream),
    };
    _slotNotifiers.removeWhere((String id, _) => !held.contains(id));
  }

  /// Whether [a] and [b], blocks at one index of two snapshots of the stream,
  /// draw in the same slot, so the slot's notifier hands the later one on.
  ///
  /// Both are read under the identity the stream has once it gave out the
  /// later snapshot; a payload is built again when that identity changes.
  bool _sameSlot(MarkdownBlockNode a, MarkdownBlockNode b) =>
      topLevelSlotIdOf(a, stream: _stream) ==
      topLevelSlotIdOf(b, stream: _stream);

  void _syncSlotNotifiersInRange(
    List<MarkdownBlockNode> blocks,
    int start,
    int end,
  ) {
    final int clampedStart = start.clamp(0, blocks.length);
    final int clampedEnd = end.clamp(clampedStart, blocks.length);
    for (int i = clampedEnd - 1; i >= clampedStart; i--) {
      final MarkdownBlockNode block = blocks[i];
      final ValueNotifier<MarkdownBlockNode>? slot =
          _slotNotifiers[topLevelSlotIdOf(block, stream: _stream)];
      if (slot != null && !identical(slot.value, block)) {
        slot.value = block;
      }
    }
  }

  /// Whether the view's document draws a block, the half of [_mountsContent]
  /// that also decides whether the first payload sliver draws the top
  /// padding.
  bool get _documentDrawsBlock => documentHasVisibleBlock(
    _document,
    showFrontmatter: widget.showFrontmatter,
  );

  /// Whether the view mounts its content for [document]: while it draws a
  /// block, or its rest is omitted and the document notice draws alone.
  bool _mountsContent(MarkdownDocument document) =>
      document.omittedRest != null ||
      documentHasVisibleBlock(
        document,
        showFrontmatter: widget.showFrontmatter,
      );

  MarkdownStreamingCanvasPayload _buildCanvasPayload({
    int startBlockIndex = 0,
    bool isTail = false,
    int settledPrefixCount = 0,
    required int revision,
  }) => MarkdownStreamingCanvasPayload(
    document: _document,
    themeOverride: widget.theme,
    padding: widget.padding,
    showFrontmatter: widget.showFrontmatter,
    renderOptions: widget.renderOptions,
    revision: revision,
    startBlockIndex: startBlockIndex,
    includeTopPadding: !isTail && _documentDrawsBlock,
    includeBottomPadding: false,
    settledPrefixCount: settledPrefixCount,
    stream: _stream!,
  );

  bool get _canUseStreamingCanvasDelegates {
    final MarkdownBuilderDelegates delegates = widget.delegates;
    if (!identical(_cachedCanvasDelegatesRef, delegates)) {
      _cachedCanvasDelegatesRef = delegates;
      _cachedCanUseStreamingCanvasDelegates = canUseStreamingCanvasDelegates(
        delegates,
      );
    }
    return _cachedCanUseStreamingCanvasDelegates;
  }

  bool _computeUseStreamingCanvas(
    StreamingMarkdownController streamCtrl,
    List<MarkdownBlockNode> blocks, {
    required bool resetCanvasCache,
  }) {
    if (_activeController != null ||
        widget.blockDecorations != null ||
        !_canUseStreamingCanvasDelegates) {
      _settledCanvasCheckedCount = 0;
      _settledCanvasSupported = true;
      return false;
    }
    // The one reset site, above the empty-document return. The controller
    // publishes every discard of settled blocks with a settled prefix of 0,
    // and a prefix below the checked count means checked blocks are gone;
    // either way the cached check no longer describes the blocks.
    //
    // A document of one block takes the canvas on the same checks as a
    // longer one, so a stream's first block is laid out once, on the canvas
    // that goes on drawing it as later blocks arrive.
    final int settledEnd = streamCtrl.settledPrefixBlockCount.clamp(
      0,
      blocks.length,
    );
    if (resetCanvasCache ||
        settledEnd == 0 ||
        settledEnd < _settledCanvasCheckedCount) {
      _settledCanvasCheckedCount = 0;
      _settledCanvasSupported = true;
    }
    if (blocks.isEmpty) {
      return _lastUsedStreamingCanvas;
    }
    if (!_settledCanvasSupported) {
      return false;
    }
    final bool canTrustPrevStreamBlocks =
        !resetCanvasCache && _lastStreamMode == _StreamRenderMode.canvasFull;
    while (_settledCanvasCheckedCount < settledEnd) {
      final int idx = _settledCanvasCheckedCount;
      final MarkdownBlockNode block = blocks[idx];
      int startItemIndex = 0;
      if (canTrustPrevStreamBlocks && idx < _lastStreamBlocks.length) {
        final MarkdownBlockNode prev = _lastStreamBlocks[idx];
        if (identical(prev, block)) {
          _settledCanvasCheckedCount++;
          continue;
        }
        if (block is ListNode && prev is ListNode && _sameSlot(prev, block)) {
          startItemIndex = sharedListItemPrefix(prev.items, block.items);
        }
      }
      if (!isCanvasSupportedBlock(
        block,
        widget.delegates,
        showFrontmatter: widget.showFrontmatter,
        startItemIndex: startItemIndex,
        options: _document.options,
      )) {
        _settledCanvasSupported = false;
        return false;
      }
      _settledCanvasCheckedCount++;
    }
    for (int i = settledEnd; i < blocks.length; i++) {
      final MarkdownBlockNode block = blocks[i];
      int startItemIndex = 0;
      if (canTrustPrevStreamBlocks && i < _lastStreamBlocks.length) {
        final MarkdownBlockNode prev = _lastStreamBlocks[i];
        if (identical(block, prev)) {
          continue;
        }
        if (block is ListNode && prev is ListNode && _sameSlot(prev, block)) {
          startItemIndex = sharedListItemPrefix(prev.items, block.items);
        }
      }
      if (!isCanvasSupportedBlock(
        block,
        widget.delegates,
        showFrontmatter: widget.showFrontmatter,
        startItemIndex: startItemIndex,
        options: _document.options,
      )) {
        return false;
      }
    }
    return true;
  }

  static bool _hasVisibleBlocksInRange(
    List<MarkdownBlockNode> blocks,
    int start,
    int end,
    bool showFrontmatter, {
    MarkdownOptions? fallbackOptions,
  }) => VisibleBlocks(
    blocks,
    showFrontmatter: showFrontmatter,
    fallbackOptions: fallbackOptions,
  ).anyVisible(start, end);

  bool _isTailCanvasSupported(
    List<MarkdownBlockNode> blocks,
    int settledCount, {
    required bool trustPrevTail,
  }) {
    final bool allowHeadings = widget.controller == null;
    for (int i = settledCount; i < blocks.length; i++) {
      final MarkdownBlockNode block = blocks[i];
      int startItemIndex = 0;
      if (trustPrevTail && i < _lastStreamBlocks.length) {
        final MarkdownBlockNode prev = _lastStreamBlocks[i];
        if (identical(block, prev)) {
          continue;
        }
        if (block is ListNode && prev is ListNode && _sameSlot(prev, block)) {
          startItemIndex = sharedListItemPrefix(prev.items, block.items);
        }
      }
      if (!isCanvasSupportedBlock(
        block,
        widget.delegates,
        showFrontmatter: widget.showFrontmatter,
        allowHeadings: allowHeadings,
        startItemIndex: startItemIndex,
        options: _document.options,
      )) {
        return false;
      }
    }
    return true;
  }

  ({_StreamRenderMode mode, int settledCount}) _resolveStreamMode(
    StreamingMarkdownController streamCtrl,
    List<MarkdownBlockNode> blocks, {
    required bool isActiveStream,
    required bool nonCanvasConfigChanged,
  }) {
    final bool useFullCanvas = _computeUseStreamingCanvas(
      streamCtrl,
      blocks,
      resetCanvasCache: nonCanvasConfigChanged,
    );
    _lastUsedStreamingCanvas = useFullCanvas;
    final int settledCount = streamCtrl.settledPrefixBlockCount.clamp(
      0,
      blocks.length,
    );
    if (useFullCanvas) {
      assert(
        !hasFloatHosts(_document),
        'The streaming canvas drew a block that hosts a float.',
      );
      return (mode: _StreamRenderMode.canvasFull, settledCount: settledCount);
    }
    // A float host in the settled prefix lays its floats over the blocks
    // after it, which a slice boundary would cut and the next snapshot move:
    // the whole stream is one widget-built flow while one is settled. Hosts
    // in the unsettled tail leave the hybrid modes to the tail slice, which
    // is its own flow, until they settle.
    final List<int> floatHosts = floatHostIndicesOf(_document);
    if (floatHosts.isNotEmpty && floatHosts.first < settledCount) {
      return (mode: _StreamRenderMode.widgetFull, settledCount: settledCount);
    }
    if (widget.scrollable &&
        !_hadNonScrollingFallback &&
        isActiveStream &&
        settledCount > 0 &&
        settledCount < blocks.length &&
        _hasVisibleBlocksInRange(
          blocks,
          0,
          settledCount,
          widget.showFrontmatter,
          fallbackOptions: _document.options,
        ) &&
        _hasVisibleBlocksInRange(
          blocks,
          settledCount,
          blocks.length,
          widget.showFrontmatter,
          fallbackOptions: _document.options,
        )) {
      final bool tailCanvasOk =
          _activeController == null &&
          widget.blockDecorations == null &&
          _isTailCanvasSupported(
            blocks,
            settledCount,
            trustPrevTail:
                !nonCanvasConfigChanged &&
                _lastStreamMode == _StreamRenderMode.hybridCanvasTail &&
                settledCount >= _lastSettledCount,
          );
      return (
        mode: tailCanvasOk
            ? _StreamRenderMode.hybridCanvasTail
            : _StreamRenderMode.hybridWidgetTail,
        settledCount: settledCount,
      );
    }
    return (mode: _StreamRenderMode.widgetFull, settledCount: settledCount);
  }

  _MarkdownViewPayload _buildPayload({
    required int revision,
    required bool useStreamingCanvas,
    ValueListenable<MarkdownStreamingCanvasPayload>? canvasListenable,
    int startBlockIndex = 0,
    int? endBlockIndex,
    bool isTail = false,
    bool trailingBlockSpacing = false,
    bool isEmpty = false,
  }) {
    final StreamingMarkdownController? streamCtrl = widget.streamingController;
    final bool isStreamingMode = streamCtrl != null;
    return _MarkdownViewPayload(
      document: _document,
      theme: widget.theme,
      delegates: widget.delegates,
      renderOptions: widget.renderOptions,
      controller: widget.controller,
      showFrontmatter: widget.showFrontmatter,
      remoteImagesApproved: _effectiveRemoteImagesApproved,
      onRequestLoadRemoteImages: _approveRemoteImagesLocally,
      padding: widget.padding,
      addAutomaticKeepAlives: !isStreamingMode,
      useStreamingCanvas: useStreamingCanvas,
      blockDecorations: widget.blockDecorations,
      canvasListenable: useStreamingCanvas
          ? (canvasListenable ?? _canvasNotifier)
          : null,
      startBlockIndex: startBlockIndex,
      endBlockIndex: endBlockIndex,
      includeTopPadding: !isTail && _documentDrawsBlock,
      trailingBlockSpacing: trailingBlockSpacing,
      isEmpty: isEmpty,
      revision: revision,
    );
  }

  _MarkdownViewPayload _buildEmptyTailPayload() => _buildPayload(
    revision: ++_tailPayloadRevision,
    useStreamingCanvas: false,
    isTail: true,
    isEmpty: true,
  );

  void _setTailPayload(_MarkdownViewPayload payload) {
    final ValueNotifier<_MarkdownViewPayload>? existing = _tailPayloadNotifier;
    if (existing == null) {
      _tailPayloadNotifier = ValueNotifier<_MarkdownViewPayload>(payload);
    } else {
      existing.value = payload;
    }
    _lastTailWasEmpty = payload.isEmpty;
  }

  void _recordStreamPayloadMeta(
    StreamingMarkdownController streamCtrl,
    bool isActiveStream,
    bool approved, {
    required _StreamRenderMode mode,
    required int settledCount,
  }) {
    final List<MarkdownBlockNode> blocks = _document.blocks;
    _lastStreamBlocks = blocks;
    _lastSettledScanStart = settledCount;
    _lastSettledCount = settledCount;
    _lastPayloadTheme = widget.theme;
    _lastPayloadDelegates = widget.delegates;
    _lastPayloadRenderOptions = widget.renderOptions;
    _lastPayloadController = _activeController;
    _lastPayloadShowFrontmatter = widget.showFrontmatter;
    _lastPayloadRemoteImagesApproved = approved;
    _lastPayloadBlockDecorations = widget.blockDecorations;
    _lastPayloadPadding = widget.padding;
    _lastPayloadStreamActive = isActiveStream;
    _lastPayloadStream = _stream;
    _lastPayloadDocOptions = _document.options;
    _lastStreamMode = mode;
    _lastStreamFloatHosts = floatHostIndicesOf(_document);
  }

  void _pushPayload({bool forceSliver = false}) {
    _noticeSource.update(
      document: _document,
      theme: widget.theme,
      delegates: widget.delegates,
      showFrontmatter: widget.showFrontmatter,
      padding: widget.padding,
    );
    final StreamingMarkdownController? streamCtrl = widget.streamingController;
    if (streamCtrl == null) {
      _lastUsedStreamingCanvas = false;
      _lastStreamMode = _StreamRenderMode.widgetFull;
      _lastSettledCount = 0;
      _payloadNotifier.value = _buildPayload(
        revision: ++_payloadRevision,
        useStreamingCanvas: false,
      );
      return;
    }

    final List<MarkdownBlockNode> blocks = _document.blocks;
    if (blocks.isEmpty) {
      _disposeSlotNotifiers();
    }

    final bool isActiveStream = !streamCtrl.isFinished;
    final bool approved = _effectiveRemoteImagesApproved;
    final bool nonCanvasConfigChanged =
        forceSliver ||
        !widget.scrollable ||
        _hadNonScrollingFallback ||
        _lastPayloadDelegates != widget.delegates ||
        !identical(_lastPayloadController, _activeController) ||
        !identical(_lastPayloadStream, _stream) ||
        _lastPayloadShowFrontmatter != widget.showFrontmatter ||
        _lastPayloadRemoteImagesApproved != approved ||
        _lastPayloadBlockDecorations != widget.blockDecorations ||
        _lastPayloadDocOptions != _document.options;

    final ({_StreamRenderMode mode, int settledCount}) resolved =
        _resolveStreamMode(
          streamCtrl,
          blocks,
          isActiveStream: isActiveStream,
          nonCanvasConfigChanged: nonCanvasConfigChanged,
        );
    final _StreamRenderMode mode = resolved.mode;
    final int settledCount = resolved.settledCount;

    if (mode == _StreamRenderMode.canvasFull) {
      final MarkdownStreamingCanvasPayload canvasPayload = _buildCanvasPayload(
        revision: ++_canvasRevision,
        settledPrefixCount: settledCount,
      );
      final ValueNotifier<MarkdownStreamingCanvasPayload>? existingCanvas =
          _canvasNotifier;
      if (existingCanvas == null) {
        _canvasNotifier = ValueNotifier<MarkdownStreamingCanvasPayload>(
          canvasPayload,
        );
      } else {
        existingCanvas.value = canvasPayload;
      }
      final bool modeTransition =
          nonCanvasConfigChanged ||
          _lastStreamMode != _StreamRenderMode.canvasFull;
      if (modeTransition) {
        _recordStreamPayloadMeta(
          streamCtrl,
          isActiveStream,
          approved,
          mode: _StreamRenderMode.canvasFull,
          settledCount: settledCount,
        );
        _payloadNotifier.value = _buildPayload(
          revision: ++_payloadRevision,
          useStreamingCanvas: true,
          canvasListenable: _canvasNotifier,
        );
        if (!_lastTailWasEmpty) {
          _setTailPayload(_buildEmptyTailPayload());
        }
      } else {
        _lastPayloadRenderOptions = widget.renderOptions;
        _lastStreamBlocks = blocks;
        _lastSettledScanStart = settledCount;
        _lastSettledCount = settledCount;
      }
      return;
    }

    final bool configChanged =
        nonCanvasConfigChanged ||
        _lastPayloadTheme != widget.theme ||
        _lastPayloadRenderOptions != widget.renderOptions ||
        _lastPayloadPadding != widget.padding ||
        _lastPayloadStreamActive != isActiveStream;

    final int newLen = blocks.length;
    final int prevLen = _lastStreamBlocks.length;

    if (mode == _StreamRenderMode.hybridCanvasTail ||
        mode == _StreamRenderMode.hybridWidgetTail) {
      final bool wasHybrid =
          _lastStreamMode == _StreamRenderMode.hybridCanvasTail ||
          _lastStreamMode == _StreamRenderMode.hybridWidgetTail;
      bool prefixChanged =
          configChanged ||
          !wasHybrid ||
          settledCount != _lastSettledCount ||
          prevLen < settledCount;
      if (!prefixChanged) {
        for (int i = 0; i < settledCount; i++) {
          if (!identical(blocks[i], _lastStreamBlocks[i])) {
            prefixChanged = true;
            break;
          }
        }
      }

      if (mode == _StreamRenderMode.hybridCanvasTail) {
        final MarkdownStreamingCanvasPayload tailCanvasPayload =
            _buildCanvasPayload(
              startBlockIndex: settledCount,
              isTail: true,
              settledPrefixCount: 0,
              revision: ++_tailCanvasRevision,
            );
        final ValueNotifier<MarkdownStreamingCanvasPayload>?
        existingTailCanvas = _tailCanvasNotifier;
        if (existingTailCanvas == null) {
          _tailCanvasNotifier = ValueNotifier<MarkdownStreamingCanvasPayload>(
            tailCanvasPayload,
          );
        } else {
          existingTailCanvas.value = tailCanvasPayload;
        }

        if (prefixChanged) {
          _syncSlotNotifiersInRange(blocks, 0, settledCount);
          _payloadNotifier.value = _buildPayload(
            revision: ++_payloadRevision,
            useStreamingCanvas: false,
            startBlockIndex: 0,
            endBlockIndex: settledCount,
            trailingBlockSpacing: true,
          );
        }
        final bool tailHostChanged =
            nonCanvasConfigChanged ||
            _lastStreamMode != _StreamRenderMode.hybridCanvasTail ||
            _lastTailWasEmpty;
        if (tailHostChanged) {
          _setTailPayload(
            _buildPayload(
              revision: ++_tailPayloadRevision,
              useStreamingCanvas: true,
              canvasListenable: _tailCanvasNotifier,
              startBlockIndex: settledCount,
              isTail: true,
            ),
          );
        }
        if (prefixChanged || tailHostChanged || configChanged) {
          _recordStreamPayloadMeta(
            streamCtrl,
            isActiveStream,
            approved,
            mode: _StreamRenderMode.hybridCanvasTail,
            settledCount: settledCount,
          );
        } else {
          _lastStreamBlocks = blocks;
          _lastSettledScanStart = settledCount;
          _lastSettledCount = settledCount;
        }
        return;
      }

      // Hybrid widget tail (`hybridWidgetTail`): update slot notifiers for active
      // tail blocks, and also refresh settled prefix slots whenever the prefix
      // changed or settledCount shrank.
      final int updateScanStart =
          (prefixChanged || settledCount < _lastSettledScanStart)
          ? 0
          : _lastSettledScanStart.clamp(0, newLen);
      _syncSlotNotifiersInRange(blocks, updateScanStart, newLen);

      bool tailStructuralChange =
          configChanged ||
          _lastStreamMode != _StreamRenderMode.hybridWidgetTail ||
          _lastTailWasEmpty ||
          settledCount != _lastSettledCount ||
          newLen != prevLen ||
          !listEquals(floatHostIndicesOf(_document), _lastStreamFloatHosts);
      if (!tailStructuralChange && newLen > settledCount) {
        for (int i = newLen - 1; i >= settledCount; i--) {
          if (!_sameSlot(blocks[i], _lastStreamBlocks[i])) {
            tailStructuralChange = true;
            break;
          }
        }
      }

      if (prefixChanged) {
        _payloadNotifier.value = _buildPayload(
          revision: ++_payloadRevision,
          useStreamingCanvas: false,
          startBlockIndex: 0,
          endBlockIndex: settledCount,
          trailingBlockSpacing: true,
        );
      }
      if (tailStructuralChange) {
        _setTailPayload(
          _buildPayload(
            revision: ++_tailPayloadRevision,
            useStreamingCanvas: false,
            startBlockIndex: settledCount,
            isTail: true,
          ),
        );
      }
      if (prefixChanged || tailStructuralChange) {
        _recordStreamPayloadMeta(
          streamCtrl,
          isActiveStream,
          approved,
          mode: _StreamRenderMode.hybridWidgetTail,
          settledCount: settledCount,
        );
      } else {
        _lastPayloadRenderOptions = widget.renderOptions;
        _lastStreamBlocks = blocks;
        _lastSettledScanStart = settledCount;
        _lastSettledCount = settledCount;
      }
      return;
    }

    // Single-sliver widget mode (`widgetFull`).
    final int updateScanStart = _lastSettledScanStart.clamp(0, newLen);
    bool prefixIdentityChanged = false;
    bool prefixSlotChanged = false;
    if (updateScanStart > 0 &&
        _lastStreamMode == _StreamRenderMode.widgetFull) {
      if (settledCount < _lastSettledScanStart ||
          prevLen < _lastSettledScanStart) {
        prefixIdentityChanged = true;
      }
      if (prevLen < updateScanStart) {
        prefixSlotChanged = true;
      } else {
        for (int i = updateScanStart - 1; i >= 0; i--) {
          if (!identical(blocks[i], _lastStreamBlocks[i])) {
            prefixIdentityChanged = true;
            if (!_sameSlot(blocks[i], _lastStreamBlocks[i])) {
              prefixSlotChanged = true;
              break;
            }
          }
        }
      }
    }

    bool structuralChange =
        configChanged ||
        _lastStreamMode != _StreamRenderMode.widgetFull ||
        newLen != prevLen ||
        prefixSlotChanged ||
        !listEquals(floatHostIndicesOf(_document), _lastStreamFloatHosts);
    if (!structuralChange && newLen > 0) {
      final int scanFrom = updateScanStart.clamp(0, newLen - 1);
      for (int i = newLen - 1; i >= scanFrom; i--) {
        if (!_sameSlot(blocks[i], _lastStreamBlocks[i])) {
          structuralChange = true;
          break;
        }
      }
    }

    final int syncStart =
        (!isActiveStream ||
            configChanged ||
            _lastStreamMode != _StreamRenderMode.widgetFull ||
            prefixIdentityChanged)
        ? 0
        : updateScanStart;
    _syncSlotNotifiersInRange(blocks, syncStart, newLen);

    _lastStreamBlocks = blocks;
    _lastSettledScanStart = settledCount;
    _lastSettledCount = settledCount;

    if (structuralChange) {
      _recordStreamPayloadMeta(
        streamCtrl,
        isActiveStream,
        approved,
        mode: _StreamRenderMode.widgetFull,
        settledCount: settledCount,
      );
      _payloadNotifier.value = _buildPayload(
        revision: ++_payloadRevision,
        useStreamingCanvas: false,
      );
      if (!_lastTailWasEmpty) {
        _setTailPayload(_buildEmptyTailPayload());
      }
    }
  }

  ValueNotifier<bool>? _streamActiveNotifier;

  /// The stream [_document] is a snapshot of, or `null` before the view read
  /// one: [_streamActiveNotifier] and the revisions of the text at that
  /// snapshot.
  MarkdownStreamIdentity? _stream;

  /// Brings [_stream] up to date with the streaming controller, together with
  /// [_document], and returns whether the stream has another identity then:
  /// text of it was replaced, or [swapped] says it is another stream.
  bool _syncStreamIdentity({bool swapped = false}) {
    final StreamingMarkdownController? streamCtrl = widget.streamingController;
    if (swapped || streamCtrl == null) {
      _streamActiveNotifier?.dispose();
      _streamActiveNotifier = null;
      if (streamCtrl == null) {
        _stream = null;
        return false;
      }
    }
    final bool active = !streamCtrl.isFinished;
    final ValueNotifier<bool> activity = _streamActiveNotifier ??=
        ValueNotifier<bool>(active);
    activity.value = active;
    final StreamTextRevisions revisions = streamTextRevisionsOf(streamCtrl);
    final MarkdownStreamIdentity? stream = _stream;
    if (stream != null &&
        identical(stream.activity, activity) &&
        identical(stream.revisions, revisions)) {
      return false;
    }
    _stream = MarkdownStreamIdentity(activity, revisions: revisions);
    return true;
  }

  bool get _copiesRendered =>
      widget.renderOptions.copyTextStyle == MarkdownTextStyle.rendered;

  String _provideFullPlainText() => _copiesRendered
      ? _document.toPlainText(
          style: MarkdownTextStyle.rendered,
          showFrontmatter: widget.showFrontmatter,
        )
      : _document.toPlainText();

  @override
  void initState() {
    super.initState();
    _attachControllers();
    _initializeDocument();
    _noticeSource = _DocumentNoticeSource(
      document: _document,
      theme: widget.theme,
      delegates: widget.delegates,
      showFrontmatter: widget.showFrontmatter,
      padding: widget.padding,
    );
    final MarkdownReadingPlace? initialPlace = widget.initialPlace;
    if (initialPlace != null) {
      final MarkdownController? controller = widget.controller;
      if (controller != null) {
        setControllerPendingInitialPlace(controller, initialPlace);
      } else {
        _createBlockRegistry(initialPlace: initialPlace);
      }
    }
    _syncControllerStreamingFlag();
    _syncFollowStreamEnd(wasActive: false);
    final StreamingMarkdownController? streamCtrl = widget.streamingController;
    _lastStreamFinished = streamCtrl?.isFinished ?? false;
    _lastStreamSettledPrefix = streamCtrl?.settledPrefixBlockCount ?? 0;
    _syncStreamIdentity();
    if (streamCtrl == null) {
      _lastUsedStreamingCanvas = false;
      _lastStreamMode = _StreamRenderMode.widgetFull;
      _payloadNotifier = ValueNotifier<_MarkdownViewPayload>(
        _buildPayload(revision: ++_payloadRevision, useStreamingCanvas: false),
      );
      _attachStreamListeners();
      return;
    }

    final bool isActiveStream = !streamCtrl.isFinished;
    final ({_StreamRenderMode mode, int settledCount}) resolved =
        _resolveStreamMode(
          streamCtrl,
          _document.blocks,
          isActiveStream: isActiveStream,
          nonCanvasConfigChanged: true,
        );
    final _StreamRenderMode mode = resolved.mode;
    final int settledCount = resolved.settledCount;

    switch (mode) {
      case _StreamRenderMode.canvasFull:
        _canvasNotifier = ValueNotifier<MarkdownStreamingCanvasPayload>(
          _buildCanvasPayload(
            revision: ++_canvasRevision,
            settledPrefixCount: settledCount,
          ),
        );
        _payloadNotifier = ValueNotifier<_MarkdownViewPayload>(
          _buildPayload(
            revision: ++_payloadRevision,
            useStreamingCanvas: true,
            canvasListenable: _canvasNotifier,
          ),
        );
        _tailPayloadNotifier = ValueNotifier<_MarkdownViewPayload>(
          _buildEmptyTailPayload(),
        );
        _lastTailWasEmpty = true;
      case _StreamRenderMode.hybridCanvasTail:
        _tailCanvasNotifier = ValueNotifier<MarkdownStreamingCanvasPayload>(
          _buildCanvasPayload(
            startBlockIndex: settledCount,
            isTail: true,
            settledPrefixCount: 0,
            revision: ++_tailCanvasRevision,
          ),
        );
        _payloadNotifier = ValueNotifier<_MarkdownViewPayload>(
          _buildPayload(
            revision: ++_payloadRevision,
            useStreamingCanvas: false,
            startBlockIndex: 0,
            endBlockIndex: settledCount,
            trailingBlockSpacing: true,
          ),
        );
        _tailPayloadNotifier = ValueNotifier<_MarkdownViewPayload>(
          _buildPayload(
            revision: ++_tailPayloadRevision,
            useStreamingCanvas: true,
            canvasListenable: _tailCanvasNotifier,
            startBlockIndex: settledCount,
            isTail: true,
          ),
        );
        _lastTailWasEmpty = false;
      case _StreamRenderMode.hybridWidgetTail:
        _payloadNotifier = ValueNotifier<_MarkdownViewPayload>(
          _buildPayload(
            revision: ++_payloadRevision,
            useStreamingCanvas: false,
            startBlockIndex: 0,
            endBlockIndex: settledCount,
            trailingBlockSpacing: true,
          ),
        );
        _tailPayloadNotifier = ValueNotifier<_MarkdownViewPayload>(
          _buildPayload(
            revision: ++_tailPayloadRevision,
            useStreamingCanvas: false,
            startBlockIndex: settledCount,
            isTail: true,
          ),
        );
        _lastTailWasEmpty = false;
      case _StreamRenderMode.widgetFull:
        _payloadNotifier = ValueNotifier<_MarkdownViewPayload>(
          _buildPayload(
            revision: ++_payloadRevision,
            useStreamingCanvas: false,
          ),
        );
        _tailPayloadNotifier = ValueNotifier<_MarkdownViewPayload>(
          _buildEmptyTailPayload(),
        );
        _lastTailWasEmpty = true;
    }

    _recordStreamPayloadMeta(
      streamCtrl,
      isActiveStream,
      _effectiveRemoteImagesApproved,
      mode: mode,
      settledCount: settledCount,
    );
    _attachStreamListeners();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _cachedRootContent = null;
  }

  @override
  void didUpdateWidget(MarkdownView oldWidget) {
    super.didUpdateWidget(oldWidget);

    final bool wasFollowActive =
        oldWidget.renderOptions.followStreamEnd && oldWidget.scrollable;
    final bool isFollowActive =
        widget.renderOptions.followStreamEnd && widget.scrollable;
    final bool scrollBindingChanged =
        !identical(oldWidget.scrollController, widget.scrollController) ||
        oldWidget.scrollable != widget.scrollable;
    if (scrollBindingChanged || wasFollowActive != isFollowActive) {
      _streamEndFollower?.detach();
    }

    if (!identical(oldWidget.controller, widget.controller) ||
        scrollBindingChanged ||
        oldWidget.showFrontmatter != widget.showFrontmatter) {
      _detachControllers(oldWidget);
      if (!widget.scrollable || widget.scrollController != null) {
        _ownedScrollController?.dispose();
        _ownedScrollController = null;
      }
      _attachControllers();
      final MarkdownController? registry = _blockRegistry;
      if (registry != null) {
        if (widget.controller != null) {
          _disposeBlockRegistry();
        } else if (widget.scrollable) {
          registry.attachScrollController(
            _effectiveScrollController,
            owner: this,
            showFrontmatter: widget.showFrontmatter,
          );
        }
      }
    }
    _syncControllerStreamingFlag();

    final bool modeChanged =
        (oldWidget.data != null) != (widget.data != null) ||
        (oldWidget.document != null) != (widget.document != null) ||
        (oldWidget.streamingController != null) !=
            (widget.streamingController != null);

    if (oldWidget.delegates.imagePolicy != widget.delegates.imagePolicy ||
        modeChanged ||
        (oldWidget.remoteImagesApproved && !widget.remoteImagesApproved) ||
        (oldWidget.delegates.remoteImagesApproved &&
            !widget.delegates.remoteImagesApproved) ||
        (widget.data != null && oldWidget.data != widget.data) ||
        (widget.document != null &&
            !identical(oldWidget.document, widget.document)) ||
        (widget.streamingController != null &&
            !identical(
              oldWidget.streamingController,
              widget.streamingController,
            ))) {
      _remoteImagesApprovedLocally = false;
    }

    if (oldWidget.selectable && !widget.selectable) {
      final _MarkdownSelectionContainerDelegate? delegate = _selectionDelegate;
      if (delegate != null) {
        _selectionDelegate = null;
        retireSingleSelectionDelegate(delegate);
      }
    }

    if (!identical(oldWidget.streamListenable, widget.streamListenable) ||
        !identical(oldWidget.streamingController, widget.streamingController) ||
        modeChanged) {
      _detachStreamListeners(oldWidget);
      _disposeSlotNotifiers();
      if (!identical(
            oldWidget.streamingController,
            widget.streamingController,
          ) ||
          modeChanged) {
        _hasMountedContent = false;
        _lastUsedStreamingCanvas = false;
        _lastStreamMode = null;
        _lastSettledCount = 0;
        _settledCanvasCheckedCount = 0;
        _settledCanvasSupported = true;
        if (widget.streamingController != null &&
            _tailPayloadNotifier == null) {
          _tailPayloadNotifier = ValueNotifier<_MarkdownViewPayload>(
            _buildEmptyTailPayload(),
          );
          _lastTailWasEmpty = true;
        }
      }
      _attachStreamListeners();
    }

    if (_syncStreamIdentity(
      swapped: !identical(
        oldWidget.streamingController,
        widget.streamingController,
      ),
    )) {
      _cachedRootContent = null;
    }

    if (widget.data != null) {
      final bool compatibleForIncremental =
          !modeChanged &&
          oldWidget.data != null &&
          oldWidget.options == widget.options &&
          oldWidget.engine == widget.engine;
      final bool contentChanged =
          modeChanged ||
          oldWidget.data != widget.data ||
          oldWidget.options != widget.options ||
          oldWidget.engine != widget.engine;
      if (compatibleForIncremental && oldWidget.data != widget.data) {
        final IncrementalParseResult result =
            IncrementalMarkdownParser(engine: widget.engine).parseIncremental(
              widget.data!,
              previousDocument: _document,
              options: widget.options,
            );
        _document = result.document;
        _activeController?.updateDocument(
          _document,
          incrementParseCount: true,
          showFrontmatter: widget.showFrontmatter,
        );
        _selectionDelegate?.resetSelectionState();
      } else if (contentChanged) {
        _document = widget.engine.parse(widget.data!, options: widget.options);
        _activeController?.updateDocument(
          _document,
          incrementParseCount: true,
          showFrontmatter: widget.showFrontmatter,
        );
        _selectionDelegate?.resetSelectionState();
      } else if (!identical(oldWidget.controller, widget.controller) ||
          oldWidget.showFrontmatter != widget.showFrontmatter) {
        _activeController?.updateDocument(
          _document,
          showFrontmatter: widget.showFrontmatter,
        );
        if (oldWidget.showFrontmatter != widget.showFrontmatter) {
          _selectionDelegate?.resetSelectionState();
        }
      }
      _syncFollowStreamEnd(wasActive: wasFollowActive);
      if (contentChanged ||
          oldWidget.showFrontmatter != widget.showFrontmatter) {
        _notifyFollowAfterContentChange();
      }
      _pushPayload();
      return;
    }

    if (widget.document != null) {
      final bool docChanged =
          modeChanged || !identical(oldWidget.document, widget.document);
      if (docChanged ||
          !identical(oldWidget.controller, widget.controller) ||
          oldWidget.showFrontmatter != widget.showFrontmatter) {
        _document = widget.document!;
        _activeController?.updateDocument(
          _document,
          showFrontmatter: widget.showFrontmatter,
        );
        if (docChanged || oldWidget.showFrontmatter != widget.showFrontmatter) {
          _selectionDelegate?.resetSelectionState();
        }
      }
      _syncFollowStreamEnd(wasActive: wasFollowActive);
      if (docChanged || oldWidget.showFrontmatter != widget.showFrontmatter) {
        _notifyFollowAfterContentChange();
      }
      _pushPayload();
      return;
    }

    final StreamingMarkdownController? streamCtrl = widget.streamingController;
    if (streamCtrl != null) {
      final MarkdownDocument latest = streamCtrl.currentDocument;
      final bool streamSwapped =
          modeChanged || !identical(oldWidget.streamingController, streamCtrl);
      final bool streamDocChanged = !identical(_document, latest);
      _lastStreamFinished = streamCtrl.isFinished;
      _lastStreamSettledPrefix = streamCtrl.settledPrefixBlockCount;
      if (modeChanged ||
          streamDocChanged ||
          !identical(oldWidget.controller, widget.controller) ||
          oldWidget.showFrontmatter != widget.showFrontmatter) {
        carryNestingFacts(_document, latest);
        _document = latest;
        _activeController?.updateDocument(
          _document,
          showFrontmatter: widget.showFrontmatter,
        );
        if (streamSwapped ||
            oldWidget.showFrontmatter != widget.showFrontmatter ||
            latest.blocks.isEmpty) {
          _selectionDelegate?.resetSelectionState();
        }
      }
      _syncFollowStreamEnd(wasActive: wasFollowActive);
      if (streamSwapped) {
        _streamEndFollower?.resetPin();
        if (_mountsContent(_document)) {
          _streamEndFollower?.scheduleFollow();
        }
      } else if (streamDocChanged ||
          oldWidget.showFrontmatter != widget.showFrontmatter) {
        _notifyFollowAfterContentChange();
      }
    } else {
      _syncFollowStreamEnd(wasActive: wasFollowActive);
    }
    _pushPayload();
  }

  @override
  void dispose() {
    _detachStreamListeners(widget);
    _detachControllers(widget);
    _disposeBlockRegistry();
    _streamEndFollower?.dispose();
    _streamEndFollower = null;
    _disposeSlotNotifiers();
    _canvasNotifier?.dispose();
    _canvasNotifier = null;
    _tailCanvasNotifier?.dispose();
    _tailCanvasNotifier = null;
    _tailPayloadNotifier?.dispose();
    _tailPayloadNotifier = null;
    _payloadNotifier.dispose();
    _noticeSource.dispose();
    _streamActiveNotifier?.dispose();
    _streamActiveNotifier = null;
    _selectionDelegate?.dispose();
    _selectionDelegate = null;
    _ownedScrollController?.dispose();
    _ownedScrollController = null;
    _focusReveal.dispose();
    _cachedRootContent = null;
    super.dispose();
  }

  MarkdownController? get _activeController =>
      widget.controller ?? _blockRegistry;

  void _syncControllerStreamingFlag() {
    final MarkdownController? controller = _activeController;
    if (controller != null) {
      final StreamingMarkdownController? stream = widget.streamingController;
      setControllerStreamingActive(
        controller,
        stream != null && !stream.isFinished,
      );
    }
  }

  void _createBlockRegistry({MarkdownReadingPlace? initialPlace}) {
    final MarkdownController registry = MarkdownController(
      initialDocument: _document,
      initialPlace: initialPlace,
    );
    _blockRegistry = registry;
    registry.updateDocument(_document, showFrontmatter: widget.showFrontmatter);
    if (widget.scrollable) {
      registry.attachScrollController(
        _effectiveScrollController,
        owner: this,
        showFrontmatter: widget.showFrontmatter,
      );
    }
    _syncControllerStreamingFlag();
    if (initialPlace != null) {
      setControllerInitialPlaceSettledCallback(
        registry,
        _onRegistryPlaceSettled,
      );
    }
  }

  void _disposeBlockRegistry() {
    final MarkdownController? registry = _blockRegistry;
    if (registry == null) {
      return;
    }
    _blockRegistry = null;
    final ScrollController? sc =
        widget.scrollController ?? _ownedScrollController;
    if (sc != null) {
      registry.detachScrollController(sc, owner: this);
    }
    registry.dispose();
  }

  void _onRegistryPlaceSettled() {
    if (!mounted || widget.controller != null) {
      return;
    }
    if (_registryWanted) {
      _stopRegistryJumps();
      return;
    }
    _disposeBlockRegistry();
    setState(() {
      _cachedRootContent = null;
      _pushPayload(forceSliver: true);
    });
  }

  /// Marks the block registry, kept after its initial place landed because
  /// a reader of [MarkdownBlockVisibility] needs it, as one that does not
  /// jump. A view that aligns nested blocks rebuilds its sliver, which then
  /// drops the anchors it tracked for that jump.
  void _stopRegistryJumps() {
    final MarkdownController? registry = _blockRegistry;
    if (registry == null) {
      return;
    }
    setControllerInitialPlaceSettledCallback(registry, null);
    if (widget.renderOptions.alignNestedBlocks) {
      setState(() {
        _cachedRootContent = null;
        _pushPayload(forceSliver: true);
      });
    }
  }

  @override
  ValueListenable<MarkdownBlockRange>? resolveVisibleBlocks() {
    final MarkdownController? controller = widget.controller;
    if (controller != null) {
      return controller.visibleBlocks;
    }
    _registryWanted = true;
    if (_blockRegistry == null) {
      _createBlockRegistry();
      WidgetsBinding.instance.addPostFrameCallback((Duration _) {
        if (mounted) {
          setState(() {
            _cachedRootContent = null;
            _pushPayload(forceSliver: true);
          });
        }
      });
    }
    return _blockRegistry!.visibleBlocks;
  }

  void _initializeDocument() {
    if (widget.data != null) {
      _document = widget.engine.parse(widget.data!, options: widget.options);
      _activeController?.updateDocument(
        _document,
        incrementParseCount: true,
        showFrontmatter: widget.showFrontmatter,
      );
      return;
    }
    if (widget.document != null) {
      _document = widget.document!;
      _activeController?.updateDocument(
        _document,
        showFrontmatter: widget.showFrontmatter,
      );
      return;
    }
    final StreamingMarkdownController? streamCtrl = widget.streamingController;
    if (streamCtrl != null) {
      _document = streamCtrl.currentDocument;
      _activeController?.updateDocument(
        _document,
        showFrontmatter: widget.showFrontmatter,
      );
      return;
    }
    _document = const MarkdownDocument(source: '');
    _activeController?.updateDocument(
      _document,
      showFrontmatter: widget.showFrontmatter,
    );
  }

  void _attachControllers() {
    if (widget.controller != null && widget.scrollable) {
      widget.controller!.attachScrollController(
        _effectiveScrollController,
        owner: this,
        showFrontmatter: widget.showFrontmatter,
      );
    }
  }

  void _detachControllers(MarkdownView targetWidget) {
    final MarkdownController? ctrl = targetWidget.controller;
    if (ctrl == null) {
      return;
    }
    final ScrollController? sc =
        targetWidget.scrollController ?? _ownedScrollController;
    if (sc != null) {
      ctrl.detachScrollController(sc, owner: this);
    }
  }

  void _syncFollowStreamEnd({required bool wasActive}) {
    final bool isActive =
        widget.renderOptions.followStreamEnd && widget.scrollable;
    if (!isActive) {
      _streamEndFollower?.dispose();
      _streamEndFollower = null;
      return;
    }
    final MarkdownStreamEndFollower follower = _streamEndFollower ??=
        MarkdownStreamEndFollower();
    final bool attachedChanged = follower.attachController(
      _effectiveScrollController,
    );
    if (!wasActive) {
      follower.resetPin();
      if (_mountsContent(_document)) {
        follower.scheduleFollow();
      }
    } else if (attachedChanged && _mountsContent(_document)) {
      follower.scheduleFollow();
    }
  }

  void _notifyFollowAfterContentChange() {
    final MarkdownStreamEndFollower? follower = _streamEndFollower;
    if (follower == null) {
      return;
    }
    if (!_mountsContent(_document)) {
      follower.resetPin();
    } else {
      follower.scheduleFollow();
    }
  }

  bool _handleScrollMetricsNotification(
    ScrollMetricsNotification notification,
  ) {
    return _streamEndFollower?.onMetricsNotification(notification) ?? false;
  }

  void _attachStreamListeners() {
    final StreamingMarkdownController? streamCtrl = widget.streamingController;
    if (streamCtrl == null) {
      return;
    }
    streamCtrl.addListener(_syncFromStream);
    widget.streamListenable?.addListener(_syncFromStream);
  }

  void _detachStreamListeners(MarkdownView targetWidget) {
    targetWidget.streamingController?.removeListener(_syncFromStream);
    targetWidget.streamListenable?.removeListener(_syncFromStream);
  }

  void _syncFromStream() {
    if (!mounted) {
      return;
    }
    final StreamingMarkdownController? streamCtrl = widget.streamingController;
    if (streamCtrl == null) {
      return;
    }
    final MarkdownDocument latest = streamCtrl.currentDocument;
    final bool finished = streamCtrl.isFinished;
    final int settledPrefix = streamCtrl.settledPrefixBlockCount;
    // A discard of settled blocks notifies twice with the same document,
    // first with a settled prefix of 0, so the prefix is part of what
    // changed.
    if (identical(latest, _document) &&
        finished == _lastStreamFinished &&
        settledPrefix == _lastStreamSettledPrefix) {
      return;
    }

    final bool wasReset = latest.blocks.isEmpty && _document.blocks.isNotEmpty;

    carryNestingFacts(_document, latest);
    _document = latest;
    _lastStreamFinished = finished;
    _lastStreamSettledPrefix = settledPrefix;
    if (wasReset) {
      _selectionDelegate?.resetSelectionState();
      _remoteImagesApprovedLocally = false;
    }
    _activeController?.updateDocument(
      latest,
      showFrontmatter: widget.showFrontmatter,
    );

    final bool identityChanged = _syncStreamIdentity();
    _syncControllerStreamingFlag();
    final bool mountsFirst = !_hasMountedContent && _mountsContent(latest);
    if (identityChanged) {
      _dropReplacedSlots();
    }
    if (identityChanged || mountsFirst) {
      if (mountsFirst) {
        _hasMountedContent = true;
      }
      setState(() {
        _cachedRootContent = null;
        _pushPayload();
      });
    } else {
      _pushPayload();
    }
    _notifyFollowAfterContentChange();
  }

  void _approveRemoteImagesLocally() {
    if (!_remoteImagesApprovedLocally) {
      _remoteImagesApprovedLocally = true;
      _pushPayload();
    }
  }

  _MarkdownSelectionContainerDelegate _ensureSelectionDelegate() {
    final _MarkdownSelectionContainerDelegate delegate = _selectionDelegate ??=
        _MarkdownSelectionContainerDelegate();
    delegate.fullPlainTextProvider = _provideFullPlainText;
    delegate.hostContext = context;
    if (_copiesRendered) {
      delegate.renderedDocument = (
        document: () => _document,
        showFrontmatter: () => widget.showFrontmatter,
      );
    } else {
      delegate.renderedDocument = null;
    }
    return delegate;
  }

  Widget _buildScrollableShell() {
    final bool hasStreamingCtrl = widget.streamingController != null;
    final Widget payloadHost = _SliverPayloadHost(
      payloadListenable: _payloadNotifier,
    );
    final Widget? tailHost = hasStreamingCtrl && _tailPayloadNotifier != null
        ? _SliverPayloadHost(
            payloadListenable: _tailPayloadNotifier!,
            isTail: true,
          )
        : null;
    final Widget notice = ListenableBuilder(
      listenable: _noticeSource,
      builder: (BuildContext context, Widget? _) {
        final _DocumentNoticeSource source = _noticeSource;
        return SliverMarkdownOmissionNotice(
          document: source.document,
          theme: source.theme,
          delegates: source.delegates,
          showFrontmatter: source.showFrontmatter,
          padding: source.padding,
        );
      },
    );
    // The notice sliver is mounted only while it draws, so the viewport lays
    // out no empty sliver after the document on every frame; the payload
    // hosts are the same widgets whether it is mounted or not, so mounting
    // or dropping it builds neither again.
    final Widget scrollView = ValueListenableBuilder<bool>(
      valueListenable: _noticeSource.draws,
      builder: (BuildContext context, bool noticeDraws, Widget? _) =>
          CustomScrollView(
            controller: _effectiveScrollController,
            physics: widget.physics,
            shrinkWrap: widget.shrinkWrap,
            // Keeps compatibility down to Flutter 3.32 before
            // scrollCacheExtent.
            // ignore: deprecated_member_use
            cacheExtent: widget.cacheExtent,
            slivers: <Widget>[payloadHost, ?tailHost, if (noticeDraws) notice],
          ),
    );
    final Widget stops = Focus(
      focusNode: _focusReveal.node,
      includeSemantics: false,
      child: ScrollFocusRevealScope(reveal: _focusReveal, child: scrollView),
    );
    if (!widget.renderOptions.followStreamEnd) {
      return stops;
    }
    return NotificationListener<ScrollMetricsNotification>(
      onNotification: _handleScrollMetricsNotification,
      child: stops,
    );
  }

  /// The non-scrolling shell: the payload host and, while the rest is
  /// omitted, the document notice in one column inside the view's padding,
  /// which this shell alone draws.
  Widget _buildNonScrollingShell(MarkdownStreamIdentity? streamIdentity) =>
      ListenableBuilder(
        listenable: _noticeSource,
        builder: (BuildContext context, Widget? payloadHost) {
          final _DocumentNoticeSource source = _noticeSource;
          return Padding(
            padding: source.padding,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                _FillBoundedWidth(child: payloadHost!),
                if (source.document.omittedRest != null)
                  _FillBoundedWidth(
                    child: MarkdownOmissionNotice(
                      document: source.document,
                      theme: source.theme,
                      delegates: source.delegates,
                      showFrontmatter: source.showFrontmatter,
                    ),
                  ),
              ],
            ),
          );
        },
        child: _NonScrollingPayloadHost(
          payloadListenable: _payloadNotifier,
          streamIdentity: streamIdentity,
        ),
      );

  @override
  Widget build(BuildContext context) {
    if (_mountsContent(_document)) {
      _hasMountedContent = true;
    } else if (!_hasMountedContent || widget.streamingController == null) {
      _cachedRootContent = null;
      return const SizedBox.shrink();
    }

    final SelectionRegistrar? ancestorRegistrar = widget.selectable
        ? SelectionContainer.maybeOf(context)
        : null;
    final bool hadAncestorRegistrar = ancestorRegistrar != null;
    final bool hasMaterialLocalizations =
        widget.selectable && !hadAncestorRegistrar
        ? Localizations.of<MaterialLocalizations>(
                context,
                MaterialLocalizations,
              ) !=
              null
        : false;
    final bool hasSelectableRegionEnv =
        widget.selectable && !hadAncestorRegistrar && !hasMaterialLocalizations
        ? (MediaQuery.maybeOf(context) != null &&
              Overlay.maybeOf(context) != null)
        : false;

    final bool hasStreamingCtrl = widget.streamingController != null;
    final Widget? cached = _cachedRootContent;
    if (cached != null &&
        _cachedSelectable == widget.selectable &&
        identical(_cachedFocusNode, widget.focusNode) &&
        _cachedScrollable == widget.scrollable &&
        identical(_cachedScrollController, widget.scrollController) &&
        _cachedPhysics == widget.physics &&
        _cachedShrinkWrap == widget.shrinkWrap &&
        _cachedCacheExtent == widget.cacheExtent &&
        _cachedHadAncestorRegistrar == hadAncestorRegistrar &&
        _cachedHasMaterialLocalizations == hasMaterialLocalizations &&
        _cachedHasSelectableRegionEnv == hasSelectableRegionEnv &&
        _cachedHasStreamingController == hasStreamingCtrl &&
        _cachedFollowStreamEnd == widget.renderOptions.followStreamEnd) {
      return cached;
    }

    final MarkdownStreamIdentity? streamIdentity = hasStreamingCtrl
        ? _stream
        : null;
    final Widget content;
    if (!widget.scrollable) {
      content = _buildNonScrollingShell(streamIdentity);
    } else {
      content = LayoutBuilder(
        builder: (BuildContext layoutContext, BoxConstraints constraints) {
          if (constraints.hasBoundedHeight || widget.shrinkWrap) {
            return _buildScrollableShell();
          }
          _hadNonScrollingFallback = true;
          return _buildNonScrollingShell(streamIdentity);
        },
      );
    }

    final Widget scopedContent = MarkdownStreamingHostScope(
      streamIdentity: streamIdentity,
      slotListenableFor: hasStreamingCtrl ? _slotListenableFor : null,
      blockRegistry: widget.controller == null ? _blockRegistry : null,
      child: MarkdownRowBoundaryScope(
        adaptive: !hasStreamingCtrl,
        child: content,
      ),
    );

    Widget built;
    if (!widget.selectable) {
      built = scopedContent;
    } else {
      final Widget selectableContent = SelectionContainer(
        delegate: _ensureSelectionDelegate(),
        child: scopedContent,
      );
      if (hadAncestorRegistrar) {
        built = selectableContent;
      } else if (hasMaterialLocalizations) {
        built = SelectionArea(
          focusNode: widget.focusNode,
          child: selectableContent,
        );
      } else if (hasSelectableRegionEnv) {
        built = SelectableRegion(
          focusNode: widget.focusNode,
          selectionControls: emptyTextSelectionControls,
          child: selectableContent,
        );
      } else {
        built = scopedContent;
      }
    }
    if (widget.scrollable) {
      built = Actions(actions: _focusReveal.actions, child: built);
    }

    _cachedRootContent = built;
    _cachedSelectable = widget.selectable;
    _cachedFocusNode = widget.focusNode;
    _cachedScrollable = widget.scrollable;
    _cachedScrollController = widget.scrollController;
    _cachedPhysics = widget.physics;
    _cachedShrinkWrap = widget.shrinkWrap;
    _cachedCacheExtent = widget.cacheExtent;
    _cachedHadAncestorRegistrar = hadAncestorRegistrar;
    _cachedHasMaterialLocalizations = hasMaterialLocalizations;
    _cachedHasSelectableRegionEnv = hasSelectableRegionEnv;
    _cachedHasStreamingController = hasStreamingCtrl;
    _cachedFollowStreamEnd = widget.renderOptions.followStreamEnd;
    return built;
  }
}

final class _MarkdownSelectionContainerDelegate
    extends StaticSelectionContainerDelegate {
  bool _isSelectAllActive = false;
  bool _disposed = false;
  bool _selectAllRetryScheduled = false;
  int _selectionResetEpoch = 0;
  int _nextRegistrationOrder = 0;
  final Map<Selectable, int> _registrationOrder =
      Map<Selectable, int>.identity();
  final Set<Selectable> _registeredOrPending = <Selectable>{};
  final Set<Selectable> _selectAllDispatched = <Selectable>{};
  final Set<Selectable> _selectAllRetried = <Selectable>{};
  final Map<Selectable, Rect> _cachedOrderRects =
      Map<Selectable, Rect>.identity();
  String Function()? fullPlainTextProvider;

  /// Set when `copyTextStyle` is rendered: the document whose blocks a drag
  /// copy is composed from.
  ({MarkdownDocument Function() document, bool Function() showFrontmatter})?
  renderedDocument;

  /// Context of the owning view, read to learn whether the view's render
  /// subtree has been laid out.
  BuildContext? hostContext;

  bool get _isHostSized {
    final BuildContext? host = hostContext;
    final RenderObject? ro = host != null && host.mounted
        ? host.findRenderObject()
        : null;
    return ro is RenderBox && ro.attached && ro.hasSize;
  }

  int _compareByRegistrationOrder(Selectable a, Selectable b) {
    if (identical(a, b)) {
      return 0;
    }
    return (_registrationOrder[a] ?? 0).compareTo(_registrationOrder[b] ?? 0);
  }

  Rect? _screenRectFor(Selectable s) {
    final Rect? cached = _cachedOrderRects[s];
    if (cached != null) {
      return cached;
    }
    if (!isSelectableLayoutReady(s)) {
      return null;
    }
    final List<Rect> boxes = s.boundingBoxes;
    final Rect local;
    if (boxes.isEmpty) {
      local = Rect.fromLTWH(0.0, 0.0, s.size.width, s.size.height);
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
    return _cachedOrderRects[s] = transformed;
  }

  @override
  Comparator<Selectable> get compareOrder => _compareCachedOrder;

  int _compareCachedOrder(Selectable a, Selectable b) {
    if (identical(a, b)) {
      return 0;
    }
    final Rect? rectA = _screenRectFor(a);
    final Rect? rectB = _screenRectFor(b);
    if (rectA == null || rectB == null) {
      if (rectA == null && rectB == null) {
        return _compareByRegistrationOrder(a, b);
      }
      return rectA == null ? -1 : 1;
    }
    final int order = compareScreenOrderRects(rectA, rectB);
    if (order != 0) {
      return order;
    }
    return _compareByRegistrationOrder(a, b);
  }

  @override
  SelectionGeometry getSelectionGeometry() {
    final SelectionGeometry computed = super.getSelectionGeometry();
    if (!computed.hasContent &&
        _registeredOrPending.isNotEmpty &&
        _isHostSized) {
      return const SelectionGeometry(
        status: SelectionStatus.none,
        hasContent: true,
      );
    }
    final bool hasActiveRange =
        currentSelectionStartIndex != -1 && currentSelectionEndIndex != -1;
    final bool hasSelectableContent =
        _registeredOrPending.isNotEmpty ||
        selectables.isNotEmpty ||
        (fullPlainTextProvider?.call().isNotEmpty ?? false);
    final bool hasUnreadyChildren =
        _registeredOrPending.length > selectables.length ||
        selectables.any((Selectable s) => !isSelectableLayoutReady(s));
    if ((_isSelectAllActive || hasActiveRange) &&
        hasSelectableContent &&
        (!computed.hasSelection ||
            (hasUnreadyChildren &&
                (computed.startSelectionPoint == null ||
                    computed.endSelectionPoint == null)))) {
      final Offset endPos = hasSize
          ? Offset(containerSize.width, containerSize.height)
          : Offset.zero;
      return SelectionGeometry(
        status: computed.hasSelection
            ? computed.status
            : SelectionStatus.uncollapsed,
        hasContent: true,
        startSelectionPoint:
            computed.startSelectionPoint ??
            const SelectionPoint(
              localPosition: Offset.zero,
              lineHeight: 0.0,
              handleType: TextSelectionHandleType.left,
            ),
        endSelectionPoint:
            computed.endSelectionPoint ??
            SelectionPoint(
              localPosition: endPos,
              lineHeight: 0.0,
              handleType: TextSelectionHandleType.right,
            ),
        selectionRects: computed.selectionRects,
      );
    }
    return computed;
  }

  @override
  void add(Selectable selectable) {
    _registrationOrder[selectable] = _nextRegistrationOrder++;
    _registeredOrPending.add(selectable);
    super.add(selectable);
    if (!value.hasContent && _isHostSized) {
      layoutDidChange();
    }
  }

  void clearSelectAllState() {
    _isSelectAllActive = false;
    _selectAllDispatched.clear();
    _selectAllRetried.clear();
  }

  void resetSelectionState() {
    final bool hadActiveSelection =
        _isSelectAllActive ||
        currentSelectionStartIndex != -1 ||
        currentSelectionEndIndex != -1 ||
        selectables.any((Selectable s) => s.value.hasSelection);
    clearSelectAllState();
    clearInternalSelectionState();
    currentSelectionStartIndex = -1;
    currentSelectionEndIndex = -1;
    if (!hadActiveSelection) {
      return;
    }
    final int epoch = ++_selectionResetEpoch;
    SchedulerBinding.instance.addPostFrameCallback((Duration _) {
      if (_disposed || epoch != _selectionResetEpoch || _isSelectAllActive) {
        return;
      }
      // Defer past every descendant SelectionContainer's post-frame
      // _updateSelectables() callback so nested delegates never hit
      // ConcurrentModificationError during handleClearSelection.
      scheduleMicrotask(() {
        if (_disposed ||
            epoch != _selectionResetEpoch ||
            _isSelectAllActive ||
            selectables.isEmpty) {
          return;
        }
        clearInternalSelectionState();
        currentSelectionStartIndex = -1;
        currentSelectionEndIndex = -1;
        for (final Selectable s in selectables.toList(growable: false)) {
          if (selectables.contains(s)) {
            dispatchSelectionEventToChild(s, const ClearSelectionEvent());
          }
        }
        layoutDidChange();
      });
    });
  }

  @override
  void remove(Selectable selectable) {
    _registeredOrPending.remove(selectable);
    _registrationOrder.remove(selectable);
    _selectAllDispatched.remove(selectable);
    _selectAllRetried.remove(selectable);
    _cachedOrderRects.remove(selectable);
    super.remove(selectable);
  }

  @override
  void ensureChildUpdated(Selectable selectable) {
    if (!isSelectableLayoutReady(selectable)) {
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
      if (event is DirectionallyExtendSelectionEvent ||
          event is GranularlyExtendSelectionEvent) {
        return SelectionResult.end;
      }
      return SelectionResult.none;
    }
    return super.dispatchSelectionEventToChild(selectable, event);
  }

  void _dispatchSelectAllToReadyChildren() {
    final Set<Selectable> active = selectables.toSet();
    _selectAllDispatched.removeWhere((Selectable s) => !active.contains(s));
    _selectAllRetried.removeWhere((Selectable s) => !active.contains(s));
    bool shouldScheduleRetry = false;
    for (final Selectable selectable in selectables) {
      if (_selectAllDispatched.contains(selectable)) {
        continue;
      }
      if (!isSelectableLayoutReady(selectable)) {
        if (_selectAllRetried.add(selectable)) {
          shouldScheduleRetry = true;
        }
        continue;
      }
      _selectAllRetried.remove(selectable);
      _selectAllDispatched.add(selectable);
      dispatchSelectionEventToChild(
        selectable,
        const SelectAllSelectionEvent(),
      );
    }
    if (shouldScheduleRetry && !_selectAllRetryScheduled && !_disposed) {
      _selectAllRetryScheduled = true;
      SchedulerBinding.instance.addPostFrameCallback((Duration _) {
        _selectAllRetryScheduled = false;
        if (_disposed || !_isSelectAllActive) {
          return;
        }
        bool dispatchedAny = false;
        for (final Selectable selectable in selectables) {
          if (_selectAllDispatched.contains(selectable)) {
            continue;
          }
          if (isSelectableLayoutReady(selectable)) {
            _selectAllRetried.remove(selectable);
            _selectAllDispatched.add(selectable);
            dispatchSelectionEventToChild(
              selectable,
              const SelectAllSelectionEvent(),
            );
            dispatchedAny = true;
          }
        }
        if (dispatchedAny) {
          currentSelectionStartIndex = selectables.isEmpty ? -1 : 0;
          currentSelectionEndIndex = selectables.isEmpty
              ? -1
              : selectables.length - 1;
          didReceiveSelectionBoundaryEvents();
          layoutDidChange();
        }
      });
    }
  }

  @override
  void didChangeSelectables() {
    _cachedOrderRects.clear();
    if (_isSelectAllActive) {
      clearInternalSelectionState();
    }
    super.didChangeSelectables();
    if (_isSelectAllActive) {
      _dispatchSelectAllToReadyChildren();
      currentSelectionStartIndex = selectables.isEmpty ? -1 : 0;
      currentSelectionEndIndex = selectables.isEmpty
          ? -1
          : selectables.length - 1;
      didReceiveSelectionBoundaryEvents();
      layoutDidChange();
    }
  }

  @override
  SelectionResult dispatchSelectionEvent(SelectionEvent event) {
    if (event is! ClearSelectionEvent) {
      _selectionResetEpoch++;
    }
    _cachedOrderRects.clear();
    try {
      return super.dispatchSelectionEvent(event);
    } finally {
      _cachedOrderRects.clear();
    }
  }

  @override
  SelectionResult handleSelectAll(SelectAllSelectionEvent event) {
    _isSelectAllActive = true;
    _selectAllDispatched.clear();
    _selectAllRetried.clear();
    _dispatchSelectAllToReadyChildren();
    currentSelectionStartIndex = selectables.isEmpty ? -1 : 0;
    currentSelectionEndIndex = selectables.isEmpty
        ? -1
        : selectables.length - 1;
    didReceiveSelectionBoundaryEvents();
    return SelectionResult.none;
  }

  @override
  SelectionResult handleClearSelection(ClearSelectionEvent event) {
    clearSelectAllState();
    return super.handleClearSelection(event);
  }

  @override
  SelectionResult handleSelectionEdgeUpdate(SelectionEdgeUpdateEvent event) {
    clearSelectAllState();
    return super.handleSelectionEdgeUpdate(event);
  }

  @override
  SelectionResult handleSelectWord(SelectWordSelectionEvent event) {
    if (_isSelectAllActive) {
      final SelectionGeometry before = getSelectionGeometry();
      final int prevStart = currentSelectionStartIndex;
      final int prevEnd = currentSelectionEndIndex;
      final SelectionResult result = super.handleSelectWord(event);
      final SelectionGeometry after = getSelectionGeometry();
      if (prevStart != currentSelectionStartIndex ||
          prevEnd != currentSelectionEndIndex ||
          before != after) {
        clearSelectAllState();
      }
      return result;
    }
    return super.handleSelectWord(event);
  }

  @override
  SelectionResult handleSelectParagraph(SelectParagraphSelectionEvent event) {
    clearSelectAllState();
    return super.handleSelectParagraph(event);
  }

  @override
  SelectionResult handleGranularlyExtendSelection(
    GranularlyExtendSelectionEvent event,
  ) {
    clearSelectAllState();
    return super.handleGranularlyExtendSelection(event);
  }

  @override
  SelectionResult handleDirectionallyExtendSelection(
    DirectionallyExtendSelectionEvent event,
  ) {
    clearSelectAllState();
    return super.handleDirectionallyExtendSelection(event);
  }

  @override
  SelectedContentRange? getSelection() {
    if (_isSelectAllActive) {
      final String fullText = fullPlainTextProvider?.call() ?? '';
      final int len = contentLength > 0 ? contentLength : fullText.length;
      return SelectedContentRange(startOffset: 0, endOffset: len);
    }
    if (currentSelectionStartIndex == -1 ||
        currentSelectionEndIndex == -1 ||
        currentSelectionStartIndex >= selectables.length ||
        currentSelectionEndIndex >= selectables.length) {
      return null;
    }
    if (!selectables.any((Selectable s) => s.getSelection() != null)) {
      return null;
    }
    return super.getSelection();
  }

  @override
  SelectedContent? getSelectedContent() {
    if (_isSelectAllActive) {
      final String fullText = fullPlainTextProvider?.call() ?? '';
      return fullText.isEmpty ? null : SelectedContent(plainText: fullText);
    }
    final ({
      MarkdownDocument Function() document,
      bool Function() showFrontmatter,
    })?
    rendered = renderedDocument;
    if (rendered != null) {
      final String? composed = _composeRenderedCopy(
        rendered.document(),
        rendered.showFrontmatter(),
      );
      if (composed != null) {
        return SelectedContent(plainText: composed);
      }
    }
    return super.getSelectedContent();
  }

  /// The first and last block delegates the selection of [container]
  /// reaches, looking through the scroll and sliver containers between this
  /// delegate and the blocks.
  (
    MarkdownBlockSelectionContainerDelegate?,
    MarkdownBlockSelectionContainerDelegate?,
  )
  _selectedBlockEdges(MultiSelectableSelectionContainerDelegate container) {
    // ignore: invalid_use_of_protected_member
    final List<Selectable> children = container.selectables;
    final int a = container.currentSelectionStartIndex;
    final int b = container.currentSelectionEndIndex;
    if (a < 0 || b < 0 || a >= children.length || b >= children.length) {
      return (null, null);
    }
    final int lo = a < b ? a : b;
    final int hi = a < b ? b : a;
    return (_edgeOf(children[lo]).$1, _edgeOf(children[hi]).$2);
  }

  (
    MarkdownBlockSelectionContainerDelegate?,
    MarkdownBlockSelectionContainerDelegate?,
  )
  _edgeOf(Selectable s) {
    if (s case final State state) {
      final Widget widget = state.widget;
      if (widget is SelectionContainer) {
        final SelectionContainerDelegate? delegate = widget.delegate;
        if (delegate is MarkdownBlockSelectionContainerDelegate) {
          return delegate.copyBinding == null
              ? (null, null)
              : (delegate, delegate);
        }
        if (delegate is MultiSelectableSelectionContainerDelegate) {
          return _selectedBlockEdges(delegate);
        }
      }
    }
    return (null, null);
  }

  /// The copy of the current selection as the rendered text of the blocks it
  /// touches, joined by blank lines: the selected part of the first and last
  /// block, and the whole rendered text of every block between them, built or
  /// not, each without the quotation marks a `<q>` draws. `null` when a
  /// selected block cannot be mapped.
  String? _composeRenderedCopy(
    MarkdownDocument document,
    bool showFrontmatter,
  ) {
    final (
      MarkdownBlockSelectionContainerDelegate? first,
      MarkdownBlockSelectionContainerDelegate? last,
    ) = _selectedBlockEdges(
      this,
    );
    if (first == null || last == null) {
      return null;
    }
    final List<MarkdownBlockNode> blocks = document.blocks;
    int indexOf(MarkdownBlockSelectionContainerDelegate d) {
      final String id = d.copyBinding!.blockId;
      for (int i = 0; i < blocks.length; i++) {
        if (blocks[i].blockId == id) {
          return i;
        }
      }
      return -1;
    }

    final int firstIndex = indexOf(first);
    final int lastIndex = indexOf(last);
    if (firstIndex < 0 || lastIndex < firstIndex) {
      return null;
    }
    final String? head = first.getSelectedContent()?.plainText;
    if (head == null) {
      return null;
    }
    final List<String> parts = <String>[if (head.isNotEmpty) head];
    if (lastIndex > firstIndex) {
      for (int i = firstIndex + 1; i < lastIndex; i++) {
        final MarkdownBlockNode block = blocks[i];
        if (block is FrontmatterNode && !showFrontmatter) {
          continue;
        }
        final String text = renderedBlockCopy(document.renderedTextOf(block));
        if (text.isNotEmpty) {
          parts.add(text);
        }
      }
      final String? tail = last.getSelectedContent()?.plainText;
      if (tail == null) {
        return null;
      }
      if (tail.isNotEmpty) {
        parts.add(tail);
      }
    }
    return parts.isEmpty ? null : parts.join('\n\n');
  }

  @override
  void dispose() {
    _disposed = true;
    hostContext = null;
    _registeredOrPending.clear();
    _registrationOrder.clear();
    _selectAllDispatched.clear();
    _selectAllRetried.clear();
    _cachedOrderRects.clear();
    super.dispose();
  }
}

/// What the view's document notice is drawn from: the view's document and
/// settings, notifying only when the notice draws differently, so a streamed
/// append that keeps the facts rebuilds nothing.
///
/// [draws] tells whether the notice draws anything at all: the notice while
/// the rest is omitted, or the padding's bottom inset. A view mounts the
/// notice only while it does, so a view showing a whole document with no
/// bottom inset lays out no notice on any frame.
final class _DocumentNoticeSource extends ChangeNotifier {
  _DocumentNoticeSource({
    required this.document,
    required this.theme,
    required this.delegates,
    required this.showFrontmatter,
    required this.padding,
  }) : _omitted = document.omittedRest != null,
       _drawsBlock = documentHasVisibleBlock(
         document,
         showFrontmatter: showFrontmatter,
       ),
       draws = ValueNotifier<bool>(
         _drawsAnything(
           omitted: document.omittedRest != null,
           padding: padding,
         ),
       );

  /// Whether the notice draws anything, as the class documentation
  /// describes.
  final ValueNotifier<bool> draws;

  /// Whether a notice for a document whose rest is [omitted] or not, inside
  /// [padding], draws anything; the bottom inset reads the same in either
  /// text direction.
  static bool _drawsAnything({
    required bool omitted,
    required EdgeInsetsGeometry padding,
  }) => omitted || padding.resolve(TextDirection.ltr).bottom != 0.0;

  MarkdownDocument document;
  MarkdownThemeData? theme;
  MarkdownBuilderDelegates delegates;
  bool showFrontmatter;
  EdgeInsetsGeometry padding;
  bool _omitted;
  bool _drawsBlock;

  void update({
    required MarkdownDocument document,
    required MarkdownThemeData? theme,
    required MarkdownBuilderDelegates delegates,
    required bool showFrontmatter,
    required EdgeInsetsGeometry padding,
  }) {
    final bool omitted = document.omittedRest != null;
    final bool drawsBlock = documentHasVisibleBlock(
      document,
      showFrontmatter: showFrontmatter,
    );
    // The notice reads the theme, the delegates and whether a block draws
    // (the frontmatter setting reaches it only through that) only while the
    // rest is omitted; the padding is read by the non-scrolling shell and
    // the notice sliver's bottom inset whether the rest is omitted or not.
    final bool changed =
        omitted != _omitted ||
        (omitted &&
            (drawsBlock != _drawsBlock ||
                theme != this.theme ||
                delegates != this.delegates)) ||
        padding != this.padding;
    this.document = document;
    this.theme = theme;
    this.delegates = delegates;
    this.showFrontmatter = showFrontmatter;
    this.padding = padding;
    _omitted = omitted;
    _drawsBlock = drawsBlock;
    if (changed) {
      draws.value = _drawsAnything(omitted: omitted, padding: padding);
      notifyListeners();
    }
  }

  @override
  void dispose() {
    draws.dispose();
    super.dispose();
  }
}

/// Lays its child out at the full incoming width while that width is
/// bounded, and at the child's own width while it is not, so a column of
/// these fills a bounded width as a stretched column does and still lays out
/// under a parent that gives unbounded width, where the streaming canvas
/// takes its fallback width.
final class _FillBoundedWidth extends SingleChildRenderObjectWidget {
  const _FillBoundedWidth({required Widget super.child});

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderFillBoundedWidth();
}

final class _RenderFillBoundedWidth extends RenderProxyBox {
  static BoxConstraints _childConstraints(BoxConstraints constraints) =>
      constraints.hasBoundedWidth
      ? constraints.tighten(width: constraints.maxWidth)
      : constraints;

  @override
  Size computeDryLayout(covariant BoxConstraints constraints) {
    final RenderBox? child = this.child;
    if (child == null) {
      return constraints.smallest;
    }
    return constraints.constrain(
      child.getDryLayout(_childConstraints(constraints)),
    );
  }

  @override
  void performLayout() {
    final RenderBox? child = this.child;
    if (child == null) {
      size = constraints.smallest;
      return;
    }
    child.layout(_childConstraints(constraints), parentUsesSize: true);
    size = constraints.constrain(child.size);
  }
}

final class _SliverPayloadHost extends StatefulWidget {
  const _SliverPayloadHost({
    required this.payloadListenable,
    this.isTail = false,
  });

  final ValueListenable<_MarkdownViewPayload> payloadListenable;
  final bool isTail;

  @override
  State<_SliverPayloadHost> createState() => _SliverPayloadHostState();
}

final class _SliverPayloadHostState extends State<_SliverPayloadHost> {
  late MarkdownThemeData _ambientTheme;
  late MarkdownRenderEnvironment _environment;

  @override
  void initState() {
    super.initState();
    widget.payloadListenable.addListener(_onPayloadChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _ambientTheme = MarkdownTheme.of(context);
    _environment = MarkdownRenderEnvironment.resolve(context);
  }

  @override
  void didUpdateWidget(_SliverPayloadHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.payloadListenable, widget.payloadListenable)) {
      oldWidget.payloadListenable.removeListener(_onPayloadChanged);
      widget.payloadListenable.addListener(_onPayloadChanged);
    }
  }

  @override
  void dispose() {
    widget.payloadListenable.removeListener(_onPayloadChanged);
    super.dispose();
  }

  void _onPayloadChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final _MarkdownViewPayload p = widget.payloadListenable.value;
    if (p.isEmpty) {
      return const SliverToBoxAdapter(
        key: ValueKey<String>('markdown-empty-tail-sliver'),
        child: SizedBox.shrink(),
      );
    }
    if (p.useStreamingCanvas && p.canvasListenable != null) {
      return MarkdownStreamingSliverAdapter(
        key: ValueKey<String>(
          widget.isTail
              ? 'markdown-streaming-tail-canvas-sliver'
              : 'markdown-streaming-canvas-sliver',
        ),
        child: MarkdownStreamingCanvasLeaf(
          listenable: p.canvasListenable!,
          ambientTheme: _ambientTheme,
          environment: _environment,
        ),
      );
    }
    // Every payload sliver takes the start and end insets; the bottom is the
    // notice sliver's, after the payloads.
    EdgeInsetsGeometry? effectivePadding;
    if (p.padding != EdgeInsets.zero) {
      final EdgeInsets resolved = p.padding.resolve(_environment.textDirection);
      final EdgeInsets sliced = EdgeInsets.fromLTRB(
        resolved.left,
        p.includeTopPadding ? resolved.top : 0.0,
        resolved.right,
        0.0,
      );
      effectivePadding = sliced == EdgeInsets.zero ? null : sliced;
    }
    return SliverMarkdownDocument(
      key: ValueKey<String>(
        widget.isTail
            ? 'markdown-tail-widget-sliver'
            : 'markdown-settled-sliver',
      ),
      document: p.document,
      theme: p.theme,
      delegates: p.delegates,
      renderOptions: p.renderOptions,
      controller: p.controller,
      showFrontmatter: p.showFrontmatter,
      padding: effectivePadding,
      addAutomaticKeepAlives: p.addAutomaticKeepAlives,
      remoteImagesApproved: p.remoteImagesApproved,
      onRequestLoadRemoteImages: p.onRequestLoadRemoteImages,
      startBlockIndex: p.startBlockIndex,
      endBlockIndex: p.endBlockIndex,
      trailingBlockSpacing: p.trailingBlockSpacing,
      blockDecorations: p.blockDecorations,
    );
  }
}

final class _NonScrollingPayloadHost extends StatefulWidget {
  const _NonScrollingPayloadHost({
    required this.payloadListenable,
    required this.streamIdentity,
  });

  final ValueListenable<_MarkdownViewPayload> payloadListenable;
  final MarkdownStreamIdentity? streamIdentity;

  @override
  State<_NonScrollingPayloadHost> createState() =>
      _NonScrollingPayloadHostState();
}

final class _NonScrollingPayloadHostState
    extends State<_NonScrollingPayloadHost>
    implements BlockSpanLookupHost, BlockAnchorHostDebug {
  late MarkdownThemeData _ambientTheme;
  late MarkdownRenderEnvironment _environment;
  List<MarkdownBlockNode>? _lastVisibleBlocks;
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

  // Block anchors: the registry exists while the payload has
  // `alignNestedBlocks` with a controller or a decoration hook; the
  // controller is the one it is registered with, or null.
  MarkdownBlockAnchorRegistry? _anchorRegistry;
  MarkdownController? _anchorController;

  @override
  @visibleForTesting
  int get debugAnchorRegistryCount => _anchorRegistry == null ? 0 : 1;

  @override
  @visibleForTesting
  MarkdownBlockAnchorRegistry? get debugAnchorRegistry => _anchorRegistry;

  /// Whether this host has, or may need, an anchor registry; read in the
  /// lifecycle methods only.
  bool get _mayHoldAnchorRegistry {
    final _MarkdownViewPayload p = widget.payloadListenable.value;
    return p.renderOptions.alignNestedBlocks ||
        p.blockDecorations != null ||
        _anchorRegistry != null;
  }

  @override
  @visibleForTesting
  int get debugSpanHandleCount =>
      (_spanHandles?.length ?? 0) + (_retiredSpanHandles?.entries.length ?? 0);

  @override
  bool get usesOwnBlockKey => false;

  /// Creates, keeps or drops the anchor registry, sets its decoration hook,
  /// and moves its registration to the payload's controller.
  ///
  /// The registry exists while the payload has `alignNestedBlocks` with a
  /// controller, or a decoration hook; it is registered only with that
  /// controller under `alignNestedBlocks`, so a registry kept for
  /// decorations alone changes no jump. This host keeps no whole-content
  /// cache, and every payload change rebuilds it, so a switch of the hook
  /// needs nothing more here.
  void _syncAnchorRegistry() {
    final _MarkdownViewPayload p = widget.payloadListenable.value;
    final MarkdownController? jumpController = p.renderOptions.alignNestedBlocks
        ? p.controller
        : null;
    final MarkdownBlockDecorations? decorations = p.blockDecorations;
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
    registry.update(decorations);
    if (jumpController != null &&
        !identical(_anchorController, jumpController)) {
      setControllerAnchorRegistry(jumpController, registry, enabled: true);
      _anchorController = jumpController;
    }
  }

  @override
  ValueListenable<SourceSpan>? resolveTopLevelSpanForBlockId(String? blockId) {
    if (blockId == null) {
      return null;
    }
    final MarkdownStreamIdentity? stream = widget.streamIdentity;
    final RootBlockSpanHandle? existing = _spanHandles?[blockId];
    if (existing != null) {
      return existing.listenable;
    }
    final RootBlockSpanHandle? revived = _retiredSpanHandles?.take(blockId);
    if (revived != null) {
      (_spanHandles ??= <String, RootBlockSpanHandle>{})[blockId] = revived;
      final CachedBlockEntry? cached = _cachedBlockNodes[blockId];
      if (cached != null) {
        revived.updateNode(cached.node, nextBlockIndex: cached.blockIndex);
      } else {
        final List<MarkdownBlockNode>? visible = _lastVisibleBlocks;
        if (visible != null) {
          for (int i = 0; i < visible.length; i++) {
            if (topLevelSlotIdOf(visible[i], stream: stream) == blockId) {
              revived.updateNode(visible[i], nextBlockIndex: i);
              break;
            }
          }
        }
      }
      return revived.listenable;
    }
    final CachedBlockEntry? cached = _cachedBlockNodes[blockId];
    if (cached != null) {
      return ((_spanHandles ??= <String, RootBlockSpanHandle>{})[blockId] =
              RootBlockSpanHandle(cached.node, blockIndex: cached.blockIndex))
          .listenable;
    }
    final List<MarkdownBlockNode>? visible = _lastVisibleBlocks;
    if (visible != null) {
      for (int i = 0; i < visible.length; i++) {
        if (topLevelSlotIdOf(visible[i], stream: stream) == blockId) {
          return ((_spanHandles ??= <String, RootBlockSpanHandle>{})[blockId] =
                  RootBlockSpanHandle(visible[i], blockIndex: i))
              .listenable;
        }
      }
    }
    return null;
  }

  @override
  void initState() {
    super.initState();
    widget.payloadListenable.addListener(_onPayloadChanged);
    if (_mayHoldAnchorRegistry) {
      _syncAnchorRegistry();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _ambientTheme = MarkdownTheme.of(context);
    _environment = MarkdownRenderEnvironment.resolve(context);
  }

  @override
  void didUpdateWidget(_NonScrollingPayloadHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.payloadListenable, widget.payloadListenable)) {
      oldWidget.payloadListenable.removeListener(_onPayloadChanged);
      widget.payloadListenable.addListener(_onPayloadChanged);
      if (_mayHoldAnchorRegistry) {
        _syncAnchorRegistry();
      }
    }
  }

  @override
  void dispose() {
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
    widget.payloadListenable.removeListener(_onPayloadChanged);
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
    _lastVisibleBlocks = null;
    super.dispose();
  }

  void _onPayloadChanged() {
    if (mounted) {
      if (_mayHoldAnchorRegistry) {
        _syncAnchorRegistry();
      }
      setState(() {});
    }
  }

  void _clearPerBlockCache() {
    _cachedBlockNodes.clear();
    _rowBottomSpacings.clear();
    _nestedReuse.clear();
  }

  /// The nested blocks of the row this host rebuilt last.
  final NestedReuseSlot _nestedReuse = NestedReuseSlot();

  @override
  Widget build(BuildContext context) {
    final _MarkdownViewPayload p = widget.payloadListenable.value;
    // The view's non-scrolling shell lays the padding out around this host
    // and the document notice, so neither path here draws it.
    if (p.useStreamingCanvas && p.canvasListenable != null) {
      return MarkdownStreamingCanvasLeaf(
        listenable: p.canvasListenable!,
        ambientTheme: _ambientTheme,
        environment: _environment,
        includePadding: false,
      );
    }
    final MarkdownThemeData resolvedTheme = p.theme ?? _ambientTheme;
    final MarkdownRenderEnvironment env = _environment;
    final List<MarkdownBlockNode> visibleBlocks =
        SliverMarkdownDocument.visibleBlocksFor(
          p.document,
          showFrontmatter: p.showFrontmatter,
        );
    final MarkdownStreamIdentity? stream = widget.streamIdentity;
    final List<MarkdownBlockNode>? prevBlocks = _lastVisibleBlocks;
    if (prevBlocks != null && !blockListsIdentical(prevBlocks, visibleBlocks)) {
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
          nextBlocks: visibleBlocks,
          cachedBlockNodes: _cachedBlockNodes,
          spanHandles: _spanHandles,
          retiredSpanHandles: tracker,
          selectionBook: _selectionBook,
          stream: stream,
        );
        _rowBottomSpacings.retainWhere(_cachedBlockNodes.containsKey);
      }
    }
    _lastVisibleBlocks = visibleBlocks;
    if (visibleBlocks.isEmpty) {
      return const SizedBox.shrink();
    }
    final MarkdownUrlPolicy resolvedPolicy = p.delegates.resolveUrlPolicy(
      p.document.options.urlPolicy,
    );
    final MarkdownBlockRenderContext renderContext = MarkdownBlockRenderContext(
      theme: resolvedTheme,
      delegates: bindDocumentImagePolicy(p.delegates, p.document.options),
      urlPolicy: resolvedPolicy,
      headingSlugStyle: p.document.options.headingSlugStyle,
      resolveHtml: p.document.options.resolveHtml,
      renderOptions: p.renderOptions,
      controller: p.controller,
      remoteImagesApproved: p.remoteImagesApproved,
      onRequestLoadRemoteImages: p.onRequestLoadRemoteImages,
      streamIdentity: widget.streamIdentity,
      environment: env,
      resolvedBodyStyle: env.resolveTextStyle(resolvedTheme.bodyTextStyle()),
      softBreakAsHardBreak: p.document.options.softBreakAsHardBreak,
      blockAnchors: _anchorRegistry,
      documentOptions: p.document.options,
    );
    if (_blockCacheContext != renderContext) {
      _clearPerBlockCache();
      _blockCacheContext = renderContext;
      if (_copiesRenderedBlocks) {
        _selectionBook?.clearCopyBindings();
      }
      _copiesRenderedBlocks =
          p.renderOptions.copyTextStyle == MarkdownTextStyle.rendered;
      _containerRule = selectionContainerRuleFor(p.renderOptions);
    }
    final bool hasSelectionEnv = env.selectionRegistrar != null;
    if (!hasSelectionEnv) {
      _selectionBook?.clear();
    }
    final MarkdownBlockSelectionBook? selectionBook = hasSelectionEnv
        ? (_selectionBook ??= MarkdownBlockSelectionBook())
        : null;

    final double blockSpacing = resolvedTheme.blockSpacing;
    final bool latePositions = p.delegates.buildersReadPositionsLate;
    final bool anyConsumerBuilder = hasConsumerNodeBuilders(p.delegates);
    final bool baseNeedsScope = latePositions || anyConsumerBuilder;
    final VisibleBlocks visible = VisibleBlocks(
      visibleBlocks,
      showFrontmatter: p.showFrontmatter,
      fallbackOptions: p.document.options,
    );
    // The rows that host floats; each row is one visible block.
    final List<int> floatHostRows = !p.document.options.resolveHtml
        ? const <int>[]
        : <int>[
            for (int i = 0; i < visibleBlocks.length; i++)
              if (floatCountOf(
                    visibleBlocks[i],
                    fallbackOptions: p.document.options,
                  ) >
                  0)
                i,
          ];

    final MarkdownBlockAnchorRegistry? anchors = _anchorRegistry;
    final bool decorateRows = anchors != null && anchors.decorations != null;
    final List<double>? rowBottomSpacings = decorateRows
        ? List<double>.filled(visibleBlocks.length, 0.0)
        : null;
    final List<Widget> children = List<Widget>.generate(visibleBlocks.length, (
      int index,
    ) {
      final MarkdownBlockNode block = visibleBlocks[index];
      final String blockId = topLevelSlotIdOf(block, stream: stream);
      final bool receivesFloats = rowMayReceiveFloats(floatHostRows, index);
      final MarkdownBlockRenderContext rowContext = receivesFloats
          ? renderContext.copyWith(mayReceiveFloats: true)
          : renderContext;
      final double bottomSpacing = topLevelBlockBottomSpacing(
        visibleBlocks,
        index,
        visible: visible,
        theme: resolvedTheme,
        trailingSpacing: false,
        showFrontmatter: p.showFrontmatter,
        fallbackOptions: p.document.options,
      );
      if (rowBottomSpacings != null) {
        rowBottomSpacings[index] = bottomSpacing;
      }
      final bool hasBottomSpacing = bottomSpacing > 0.0;
      final bool needsBlockScope =
          baseNeedsScope ||
          (_spanHandles != null && _spanHandles!.containsKey(blockId));
      RootBlockSpanHandle? spanHandle;
      if (needsBlockScope) {
        final Map<String, RootBlockSpanHandle> handles = _spanHandles ??=
            <String, RootBlockSpanHandle>{};
        final RootBlockSpanHandle? existing =
            handles[blockId] ?? _retiredSpanHandles?.take(blockId);
        if (existing != null) {
          handles[blockId] = existing;
          existing.updateNode(block, nextBlockIndex: index);
          spanHandle = existing;
        } else {
          spanHandle = handles[blockId] = RootBlockSpanHandle(
            block,
            blockIndex: index,
          );
        }
      }
      final CachedBlockEntry? entry = _cachedBlockNodes[blockId];
      final int selectionEpoch = selectionBook?.epochFor(blockId, index) ?? 0;
      final bool sameContent =
          entry != null &&
          entry.inner != null &&
          identical(entry.node.contentIdentity, block.contentIdentity);
      final bool needsSelectionContainer =
          selectionBook != null &&
          (sameContent
              ? entry.hasSelectionContainer
              : _containerRule(
                  block,
                  p.delegates,
                  showFrontmatter: p.showFrontmatter,
                  fallbackOptions: p.document.options,
                ));
      final MarkdownBlockSelectionContainerDelegate? selectionDelegate =
          selectionBook?.delegateFor(
            blockId,
            needsContainer: needsSelectionContainer,
          );
      if (selectionDelegate != null && _copiesRenderedBlocks) {
        final MarkdownDocument document = p.document;
        selectionDelegate.copyBinding = markdownCopyBindingFor(
          block,
          () => document.renderedTextOf(block),
          p.delegates,
        );
      }
      final bool canReuseCached =
          sameContent &&
          entry.hasBlockScope == (spanHandle != null) &&
          entry.mayReceiveFloats == receivesFloats &&
          (latePositions ||
              identical(entry.node, block) ||
              !entry.usesConsumerNodeBuilder);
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
        context,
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
          blockUsesConsumerPositionBuilder(block, p.delegates);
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
    }, growable: false);
    if (decorateRows) {
      // Rows are wrapped here, outside the block cache, on every build; the
      // column adds no repaint boundary of its own, so each row anchor is
      // one.
      for (int i = 0; i < children.length; i++) {
        final Widget child = children[i];
        children[i] = MarkdownRowDecorationAnchor(
          key: child.key,
          registry: anchors,
          blockId: visibleBlocks[i].blockId,
          bottomSpacing: rowBottomSpacings![i],
          isRepaintBoundary: true,
          child: child,
        );
      }
    }

    return FirstChildBaselineColumn(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      floatHostRows: floatHostRows,
      children: children,
    );
  }
}
