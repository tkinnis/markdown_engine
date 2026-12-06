import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// Package-internal book of the render boxes of the nested blocks one host
/// builds, keyed by `MarkdownBlockNode.blockId`.
///
/// A host creates one registry when it has a reason to track its nested
/// blocks, carries it on its block render context, and disposes it when the
/// reason goes away. Every block built inside another block registers one
/// [MarkdownBlockAnchor] here while its render box is attached.
final class MarkdownBlockAnchorRegistry {
  /// Each id maps to one attached anchor, or to a short list of them while a
  /// parked keep-alive child and its replacement overlap.
  final Map<String, Object> _anchors = <String, Object>{};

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
/// semantics node, paints only its child, and is hit only through its child.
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
  RenderBox createRenderObject(BuildContext context) =>
      _RenderBlockAnchor(registry, blockId);

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) {
    (renderObject as _RenderBlockAnchor).bind(registry, blockId);
  }
}

final class _RenderBlockAnchor extends RenderProxyBox {
  _RenderBlockAnchor(this._registry, this._blockId);

  MarkdownBlockAnchorRegistry _registry;
  String _blockId;

  /// Moves the registration to [registry] under [blockId] when either
  /// changed.
  void bind(MarkdownBlockAnchorRegistry registry, String blockId) {
    if (identical(registry, _registry) && blockId == _blockId) {
      return;
    }
    if (attached) {
      _registry.unregister(_blockId, this);
      registry.register(blockId, this);
    }
    _registry = registry;
    _blockId = blockId;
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

/// Package-internal counters a host of top-level blocks exposes to tests.
abstract interface class BlockAnchorHostDebug {
  /// `1` while the host holds a [MarkdownBlockAnchorRegistry], `0` otherwise.
  @visibleForTesting
  int get debugAnchorRegistryCount;

  /// Span handles the host holds, active and retired.
  @visibleForTesting
  int get debugSpanHandleCount;
}
