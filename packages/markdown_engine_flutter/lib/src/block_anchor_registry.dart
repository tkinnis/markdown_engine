import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import 'block_decorations.dart';
import 'float_flow.dart'
    show
        FloatExclusions,
        MarkdownFlowBox,
        decorationExclusionsOf,
        flowChildOf,
        paintOutsideFloats;
import 'flow_transparent.dart' show MarkdownFlowTransparent;

/// Package-internal book of the render boxes of the blocks one host builds,
/// keyed by `MarkdownBlockNode.blockId`, and the host's decoration hook.
///
/// A host creates one registry when it has a reason to track its blocks (a
/// controller that aligns nested blocks, or a decoration hook), carries it
/// on its block render context, and drops it when the reason goes away.
/// Every block built inside another block registers one [MarkdownBlockAnchor]
/// here while its render box is attached; with a decoration hook every
/// top-level row also registers one [MarkdownRowDecorationAnchor].
final class MarkdownBlockAnchorRegistry {
  /// Each id maps to one attached anchor, or to a short list of them while a
  /// parked keep-alive child and its replacement overlap.
  final Map<String, Object> _anchors = <String, Object>{};

  MarkdownBlockDecorations? _decorations;

  /// The ids [_decorations] named when this registry last read them.
  Set<String> _decorated = const <String>{};

  /// The host's decoration hook, or `null` when it has none.
  MarkdownBlockDecorations? get decorations => _decorations;

  /// Whether [blockId] is decorated.
  bool isDecorated(String blockId) => _decorated.contains(blockId);

  /// Sets the decoration hook to [next] and returns whether that switched
  /// it between `null` and non-`null`.
  ///
  /// An equal hook does nothing. Otherwise the registry moves its one
  /// listener to [next]'s ids and repaints the anchors whose decorated state
  /// changed, or every decorated anchor when the painter or its layer
  /// changed. It rebuilds and lays out nothing; a switch between `null` and
  /// non-`null` adds or removes the row anchors, which only the host can do.
  bool update(MarkdownBlockDecorations? next) {
    final MarkdownBlockDecorations? previous = _decorations;
    if (previous == next) {
      return false;
    }
    final ValueListenable<Set<String>>? previousIds = previous?.blockIds;
    final ValueListenable<Set<String>>? nextIds = next?.blockIds;
    if (!identical(previousIds, nextIds)) {
      previousIds?.removeListener(_onBlockIdsChanged);
      nextIds?.addListener(_onBlockIdsChanged);
    }
    _decorations = next;
    final Set<String> before = _decorated;
    final Set<String> after = _decorated = nextIds?.value ?? const <String>{};
    if (previous != null &&
        next != null &&
        (previous.painter != next.painter ||
            previous.paintAboveContent != next.paintAboveContent)) {
      before.forEach(_markNeedsPaint);
      after.forEach(_markNeedsPaint);
    } else {
      _markChanged(before, after);
    }
    return (previous == null) != (next == null);
  }

  void _onBlockIdsChanged() {
    final Set<String> before = _decorated;
    final Set<String> after = _decorated =
        _decorations?.blockIds.value ?? const <String>{};
    _markChanged(before, after);
  }

  /// Repaints the anchors of every id in exactly one of [before] and
  /// [after].
  void _markChanged(Set<String> before, Set<String> after) {
    if (identical(before, after)) {
      return;
    }
    for (final String id in before) {
      if (!after.contains(id)) {
        _markNeedsPaint(id);
      }
    }
    for (final String id in after) {
      if (!before.contains(id)) {
        _markNeedsPaint(id);
      }
    }
  }

  /// Repaints every decorated anchor whose nearest row anchor is [row], and
  /// [row] itself when it is decorated.
  ///
  /// Each anchor is marked on its own, so one below a repaint boundary
  /// inside the row repaints too.
  void _markDecoratedInRow(_RenderRowDecorationAnchor row) {
    for (final String id in _decorated) {
      final Object? existing = _anchors[id];
      if (existing is List<RenderBox>) {
        for (final RenderBox anchor in existing) {
          _markIfInRow(anchor, row);
        }
      } else if (existing is RenderBox) {
        _markIfInRow(existing, row);
      }
    }
  }

  static void _markIfInRow(RenderBox anchor, _RenderRowDecorationAnchor row) {
    if (identical(anchor, row) ||
        (anchor is _RenderBlockAnchor && identical(anchor._row()?.$1, row))) {
      anchor.markNeedsPaint();
    }
  }

  void _markNeedsPaint(String blockId) {
    final Object? existing = _anchors[blockId];
    if (existing is List<RenderBox>) {
      for (final RenderBox anchor in existing) {
        anchor.markNeedsPaint();
      }
    } else if (existing is RenderBox) {
      existing.markNeedsPaint();
    }
  }

  /// Records [anchor] under [blockId], after any anchor already recorded.
  void register(String blockId, RenderBox anchor) {
    final Object? existing = _anchors[blockId];
    if (existing == null) {
      _anchors[blockId] = anchor;
    } else if (existing is List<RenderBox>) {
      if (!existing.any((RenderBox a) => identical(a, anchor))) {
        existing.add(anchor);
      }
    } else if (!identical(existing, anchor)) {
      _anchors[blockId] = <RenderBox>[existing as RenderBox, anchor];
    }
  }

  /// Removes exactly [anchor] from [blockId], keeping every other anchor
  /// recorded under it.
  void unregister(String blockId, RenderBox anchor) {
    final Object? existing = _anchors[blockId];
    if (existing == null) {
      return;
    }
    if (existing is List<RenderBox>) {
      existing.removeWhere((RenderBox a) => identical(a, anchor));
      if (existing.length == 1) {
        _anchors[blockId] = existing.single;
      } else if (existing.isEmpty) {
        _anchors.remove(blockId);
      }
    } else if (identical(existing, anchor)) {
      _anchors.remove(blockId);
    }
  }

  /// The first anchor recorded under [blockId], in registration order, that
  /// [accept] takes, or `null`.
  RenderBox? firstAnchor(
    String blockId,
    bool Function(RenderBox anchor) accept,
  ) {
    final Object? existing = _anchors[blockId];
    if (existing == null) {
      return null;
    }
    if (existing is List<RenderBox>) {
      for (int i = 0; i < existing.length; i++) {
        if (accept(existing[i])) {
          return existing[i];
        }
      }
      return null;
    }
    final RenderBox only = existing as RenderBox;
    return accept(only) ? only : null;
  }

  /// The anchors recorded under [blockId], in registration order.
  @visibleForTesting
  List<RenderBox> debugAnchorsFor(String blockId) {
    final Object? existing = _anchors[blockId];
    return switch (existing) {
      null => const <RenderBox>[],
      final List<RenderBox> list => List<RenderBox>.of(list),
      _ => <RenderBox>[existing as RenderBox],
    };
  }

  /// The details a painter would be handed for each attached, laid-out
  /// anchor of [blockId], in registration order, with every rectangle in
  /// global coordinates. Needs a decoration hook (row anchors) on the host.
  @visibleForTesting
  List<MarkdownBlockDecorationDetails> debugDecorationDetailsOf(
    String blockId,
  ) => <MarkdownBlockDecorationDetails>[
    for (final RenderBox anchor in debugAnchorsFor(blockId))
      if (anchor is _RenderBlockAnchor && anchor.attached && anchor.hasSize)
        ?anchor._decorationDetails(anchor.localToGlobal(Offset.zero)),
  ];

  /// Every recorded id, once per anchor recorded under it.
  @visibleForTesting
  List<String> get debugRegisteredIds {
    final List<String> ids = <String>[];
    _anchors.forEach((String id, Object entry) {
      final int count = entry is List<RenderBox> ? entry.length : 1;
      for (int i = 0; i < count; i++) {
        ids.add(id);
      }
    });
    return ids;
  }
}

/// Package-internal layout-transparent wrapper that records the render box
/// of the nested block [blockId] in [registry] while it is attached.
///
/// It forwards intrinsics, dry layout and baselines to its child, adds no
/// semantics node, is hit only through its child, and paints its child plus,
/// when [registry] decorates [blockId], the host's decoration.
final class MarkdownBlockAnchor extends SingleChildRenderObjectWidget {
  /// Creates a [MarkdownBlockAnchor].
  const MarkdownBlockAnchor({
    super.key,
    required this.registry,
    required this.blockId,
    super.child,
  });

  /// Registry the anchor records itself in.
  final MarkdownBlockAnchorRegistry registry;

  /// `MarkdownBlockNode.blockId` of the wrapped block.
  final String blockId;

  @override
  RenderBox createRenderObject(BuildContext context) => _RenderBlockAnchor(
    registry,
    blockId,
    Directionality.maybeOf(context) ?? TextDirection.ltr,
  );

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) {
    (renderObject as _RenderBlockAnchor)
      ..bind(registry, blockId)
      ..textDirection = Directionality.maybeOf(context) ?? TextDirection.ltr;
  }
}

/// Package-internal layout-transparent wrapper around one top-level row of a
/// host with a decoration hook: a top-level block, or one item row of a list
/// built item by item, registered under [blockId] (the list's id for an item
/// row).
///
/// It is built around the host's row widget on every row build and kept out
/// of every row cache, so [itemIndex] and [itemCount] always describe the
/// list the host is showing. Nested anchors below it measure their row and
/// depth against it.
final class MarkdownRowDecorationAnchor extends SingleChildRenderObjectWidget {
  /// Creates a [MarkdownRowDecorationAnchor].
  const MarkdownRowDecorationAnchor({
    super.key,
    required this.registry,
    required this.blockId,
    required this.bottomSpacing,
    required this.isRepaintBoundary,
    this.itemIndex,
    this.itemCount,
    super.child,
  });

  /// Registry the anchor records itself in.
  final MarkdownBlockAnchorRegistry registry;

  /// `MarkdownBlockNode.blockId` of the row's top-level block.
  final String blockId;

  /// Spacing the row widget adds after the block, left out of the block's
  /// decorated box.
  final double bottomSpacing;

  /// Whether the anchor is a repaint boundary, which a host asks for when it
  /// adds none of its own around its rows.
  final bool isRepaintBoundary;

  /// Index of the row's item in its list, or `null` for a whole block.
  final int? itemIndex;

  /// Number of items of the row's list, or `null` for a whole block.
  final int? itemCount;

  @override
  RenderBox createRenderObject(BuildContext context) =>
      _RenderRowDecorationAnchor(
        registry,
        blockId,
        Directionality.maybeOf(context) ?? TextDirection.ltr,
        bottomSpacing,
        isRepaintBoundary,
        itemIndex,
        itemCount,
      );

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) {
    (renderObject as _RenderRowDecorationAnchor)
      ..bind(registry, blockId)
      ..textDirection = Directionality.maybeOf(context) ?? TextDirection.ltr
      ..setRow(
        bottomSpacing: bottomSpacing,
        itemIndex: itemIndex,
        itemCount: itemCount,
      )
      ..repaintBoundary = isRepaintBoundary;
  }
}

final class _RenderBlockAnchor extends RenderProxyBox
    implements MarkdownFlowTransparent {
  _RenderBlockAnchor(this._registry, this._blockId, this._textDirection);

  MarkdownBlockAnchorRegistry _registry;
  String _blockId;
  TextDirection _textDirection;

  set textDirection(TextDirection value) {
    if (value == _textDirection) {
      return;
    }
    _textDirection = value;
    if (_decorated) {
      markNeedsPaint();
    }
  }

  /// The block's decorated box when this anchor's origin is at [origin].
  Rect _decorationRect(Offset origin) => origin & size;

  /// Paints the child, and the host's decoration when this block is
  /// decorated.
  @override
  void paint(PaintingContext context, Offset offset) {
    final MarkdownBlockDecorations? decorations = _registry.decorations;
    if (decorations == null || !_registry.isDecorated(_blockId)) {
      super.paint(context, offset);
      return;
    }
    final MarkdownBlockDecorationDetails? details = _decorationDetails(offset);
    if (details == null) {
      super.paint(context, offset);
      return;
    }
    if (!decorations.paintAboveContent) {
      _paintDecoration(context.canvas, decorations, details, offset);
    }
    super.paint(context, offset);
    if (decorations.paintAboveContent) {
      _paintDecoration(context.canvas, decorations, details, offset);
    }
  }

  /// Paints the host's decoration of this block outside the images of the
  /// floats beside it: those this anchor's constraints carry, which are its
  /// child's, and those its content placed, read through the transparent
  /// proxies below it ([flowChildOf]), which share its coordinates.
  void _paintDecoration(
    Canvas canvas,
    MarkdownBlockDecorations decorations,
    MarkdownBlockDecorationDetails details,
    Offset offset,
  ) {
    final RenderBox? child = this.child;
    final RenderBox? flow = child == null ? null : flowChildOf(child);
    final FloatExclusions placed = flow is MarkdownFlowBox
        ? (flow as MarkdownFlowBox).placedFloats
        : FloatExclusions.none;
    paintOutsideFloats(
      canvas,
      decorationExclusionsOf(constraints, placed).translate(offset),
      () => decorations.painter(canvas, details),
    );
  }

  /// The details of this decorated block painted at [offset]: its own box,
  /// and the box and depth of the nearest row anchor above it, read from the
  /// tree as it stands at this paint. `null` when no row anchor of this
  /// registry is above it.
  MarkdownBlockDecorationDetails? _decorationDetails(Offset offset) {
    final (_RenderRowDecorationAnchor, int)? found = _row();
    if (found == null || !found.$1.hasSize) {
      assert(
        false,
        'A decorated block anchor has no row anchor of its host above it.',
      );
      return null;
    }
    final (_RenderRowDecorationAnchor row, int depth) = found;
    final Offset inRow = MatrixUtils.transformPoint(
      getTransformTo(row),
      Offset.zero,
    );
    return MarkdownBlockDecorationDetails(
      blockId: _blockId,
      rect: _decorationRect(offset),
      rowRect: row._decorationRect(offset - inRow),
      depth: depth,
      textDirection: _textDirection,
    );
  }

  /// The nearest row anchor of this anchor's registry above it in the tree
  /// as it stands, with this block's depth below it, or `null` when there
  /// is none.
  (_RenderRowDecorationAnchor, int)? _row() {
    int depth = 1;
    RenderObject? node = parent;
    while (node != null && node is! _RenderRowDecorationAnchor) {
      if (node is _RenderBlockAnchor) {
        depth++;
      }
      node = node.parent;
    }
    if (node is! _RenderRowDecorationAnchor ||
        !identical(node._registry, _registry)) {
      return null;
    }
    return (node, depth);
  }

  /// Whether this anchor's registry decorates its block.
  bool get _decorated =>
      _registry.decorations != null && _registry.isDecorated(_blockId);

  /// Moves the registration to [registry] under [blockId] when either
  /// changed, repainting when that changes whether the block is decorated
  /// or which hook decorates it.
  void bind(MarkdownBlockAnchorRegistry registry, String blockId) {
    if (identical(registry, _registry) && blockId == _blockId) {
      return;
    }
    final bool wasDecorated = _decorated;
    final bool sameRegistry = identical(registry, _registry);
    if (attached) {
      _registry.unregister(_blockId, this);
      registry.register(blockId, this);
    }
    _registry = registry;
    _blockId = blockId;
    final bool decorated = _decorated;
    if (sameRegistry ? wasDecorated != decorated : wasDecorated || decorated) {
      markNeedsPaint();
    }
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _registry.register(_blockId, this);
  }

  @override
  void detach() {
    _registry.unregister(_blockId, this);
    super.detach();
  }
}

final class _RenderRowDecorationAnchor extends _RenderBlockAnchor {
  _RenderRowDecorationAnchor(
    super.registry,
    super.blockId,
    super.textDirection,
    this._bottomSpacing,
    this._repaintBoundary,
    this._itemIndex,
    this._itemCount,
  );

  double _bottomSpacing;
  bool _repaintBoundary;
  int? _itemIndex;
  int? _itemCount;

  @override
  bool get isRepaintBoundary => _repaintBoundary;

  set repaintBoundary(bool value) {
    if (value == _repaintBoundary) {
      return;
    }
    _repaintBoundary = value;
    markNeedsCompositingBitsUpdate();
    markNeedsPaint();
  }

  bool get _continuesBefore => _itemIndex != null && _itemIndex! > 0;

  bool get _continuesAfter =>
      _itemIndex != null && _itemCount != null && _itemIndex! < _itemCount! - 1;

  /// Takes the row's facts, repainting only the decorated anchors whose
  /// details read one that changed.
  ///
  /// [_decorationRect] reads the spacing and [_continuesAfter], so a change
  /// to either repaints every decorated anchor in the row, whose `rowRect`
  /// it is; [_continuesBefore] reaches only this row's own details.
  void setRow({
    required double bottomSpacing,
    required int? itemIndex,
    required int? itemCount,
  }) {
    final bool before = _continuesBefore;
    final bool after = _continuesAfter;
    final bool spacingChanged = bottomSpacing != _bottomSpacing;
    _bottomSpacing = bottomSpacing;
    _itemIndex = itemIndex;
    _itemCount = itemCount;
    if (_registry.decorations == null) {
      return;
    }
    if (spacingChanged || after != _continuesAfter) {
      _registry._markDecoratedInRow(this);
    } else if (before != _continuesBefore && _decorated) {
      markNeedsPaint();
    }
  }

  /// The row's box without the spacing after it, or with it when rows of the
  /// same list follow, so the rows of one list tile the list's box.
  @override
  Rect _decorationRect(Offset origin) => Rect.fromLTWH(
    origin.dx,
    origin.dy,
    size.width,
    _continuesAfter
        ? size.height
        : (size.height - _bottomSpacing).clamp(0.0, size.height),
  );

  @override
  MarkdownBlockDecorationDetails? _decorationDetails(Offset offset) {
    final Rect rect = _decorationRect(offset);
    return MarkdownBlockDecorationDetails(
      blockId: _blockId,
      rect: rect,
      rowRect: rect,
      depth: 0,
      textDirection: _textDirection,
      continuesBefore: _continuesBefore,
      continuesAfter: _continuesAfter,
    );
  }
}

/// Package-internal counters a host of top-level blocks exposes to tests.
abstract interface class BlockAnchorHostDebug {
  /// `1` while the host holds a [MarkdownBlockAnchorRegistry], `0` otherwise.
  @visibleForTesting
  int get debugAnchorRegistryCount;

  /// Span handles the host holds, active and retired.
  @visibleForTesting
  int get debugSpanHandleCount;

  /// The host's [MarkdownBlockAnchorRegistry], or `null`.
  @visibleForTesting
  MarkdownBlockAnchorRegistry? get debugAnchorRegistry;
}
