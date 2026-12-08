import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart' show SchedulerBinding;
import 'package:flutter/widgets.dart';

/// Whether the innermost list box painting now paints because something
/// inside it changed (`true`), or because an ancestor repainted (`false`),
/// or `null` outside every list box.
bool? _listPaintsForOwnChange;

/// The box around a list's items: it records whether its paint follows a
/// change inside the list, so that its item boxes can tell a sibling's edit
/// from an ancestor's repaint.
final class MarkdownListPaintScope extends SingleChildRenderObjectWidget {
  /// Creates a [MarkdownListPaintScope].
  const MarkdownListPaintScope({super.key, required Widget super.child});

  @override
  RenderMarkdownListPaintScope createRenderObject(BuildContext context) =>
      RenderMarkdownListPaintScope();
}

/// Render box of a [MarkdownListPaintScope].
final class RenderMarkdownListPaintScope extends RenderProxyBox {
  bool _ownChange = true;

  @override
  void markNeedsPaint() {
    _ownChange = true;
    super.markNeedsPaint();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final bool? outer = _listPaintsForOwnChange;
    _listPaintsForOwnChange = _ownChange;
    _ownChange = false;
    try {
      super.paint(context, offset);
    } finally {
      _listPaintsForOwnChange = outer;
    }
  }
}

/// One list item with the gap after it, which becomes its own repaint
/// boundary once its siblings' edits have repainted it unchanged twice.
///
/// A paint counts only when the item itself is unchanged and its list box
/// paints because something inside the list changed, so scrolling, a theme
/// change or an ancestor's repaint never promotes an item; nested lists
/// count against their own list box. The promotion is applied after the
/// frame that reaches the count and painted in the next frame, and an item
/// stays promoted until its render object is disposed.
final class MarkdownItemBox extends SingleChildRenderObjectWidget {
  /// Creates a [MarkdownItemBox].
  const MarkdownItemBox({
    super.key,
    required this.bottomGap,
    required Widget super.child,
  });

  /// Space after the item, `0` for the last item.
  final double bottomGap;

  @override
  RenderMarkdownItemBox createRenderObject(BuildContext context) =>
      RenderMarkdownItemBox(bottomGap: bottomGap);

  @override
  void updateRenderObject(
    BuildContext context,
    RenderMarkdownItemBox renderObject,
  ) {
    renderObject.padding = EdgeInsets.only(bottom: bottomGap);
  }
}

/// Render box of a [MarkdownItemBox].
final class RenderMarkdownItemBox extends RenderPadding {
  /// Creates a [RenderMarkdownItemBox].
  RenderMarkdownItemBox({required double bottomGap})
    : super(padding: EdgeInsets.only(bottom: bottomGap));

  /// Unchanged repaints caused by a sibling's change that promote an item.
  static const int promotionThreshold = 2;

  bool _ownChange = true;
  int _siblingPaints = 0;
  bool _promotionScheduled = false;
  bool _promoted = false;

  /// Whether the item paints into a layer of its own.
  bool get isPromoted => _promoted;

  @override
  bool get isRepaintBoundary => _promoted;

  @override
  void markNeedsPaint() {
    _ownChange = true;
    _siblingPaints = 0;
    super.markNeedsPaint();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (!_promoted && !_ownChange && _listPaintsForOwnChange == true) {
      _siblingPaints++;
      if (_siblingPaints >= promotionThreshold && !_promotionScheduled) {
        _promotionScheduled = true;
        SchedulerBinding.instance.addPostFrameCallback(_promote);
      }
    }
    _ownChange = false;
    super.paint(context, offset);
  }

  void _promote(Duration _) {
    _promotionScheduled = false;
    if (!attached || _promoted) {
      return;
    }
    _promoted = true;
    markNeedsCompositingBitsUpdate();
    markNeedsPaint();
  }
}

/// Tells the slivers below a reading `MarkdownView` to give each row an
/// adaptive repaint boundary ([MarkdownRowBox]) in place of an eager one.
final class MarkdownRowBoundaryScope extends InheritedWidget {
  /// Creates a [MarkdownRowBoundaryScope].
  const MarkdownRowBoundaryScope({
    super.key,
    required this.adaptive,
    required super.child,
  });

  /// Whether rows below get adaptive boundaries.
  final bool adaptive;

  /// Whether the nearest scope asks for adaptive row boundaries; `false`
  /// without one. Registers no dependency: a host's answer never changes.
  static bool adaptiveOf(BuildContext context) =>
      context
          .getInheritedWidgetOfExactType<MarkdownRowBoundaryScope>()
          ?.adaptive ??
      false;

  @override
  bool updateShouldNotify(MarkdownRowBoundaryScope oldWidget) =>
      adaptive != oldWidget.adaptive;
}

/// One sliver row that becomes its own repaint boundary once its parent has
/// repainted it unchanged twice.
///
/// A first paint, and a paint that follows a change inside the row (an
/// edit, a theme change, a decoration change), never counts, so a first
/// build and a theme toggle add no layer and a row edited at every key
/// stays in its parent's layer. A row that scroll frames or its
/// neighbours' edits keep repainting gets a layer after the frame that
/// reaches the count, painted in the next frame, and keeps it until its
/// render object is disposed.
final class MarkdownRowBox extends SingleChildRenderObjectWidget {
  /// Creates a [MarkdownRowBox].
  const MarkdownRowBox({super.key, required Widget super.child});

  /// The key of a box around [row]: a key of its own type holding the row's
  /// key, so the sliver can move the box with its row while a lookup of the
  /// row's key finds the row alone.
  static Key? keyOf(Widget row) {
    final Key? key = row.key;
    return key == null ? null : ValueKey<Key>(key);
  }

  /// The row key inside a box key from [keyOf], or [key] itself.
  static Key rowKeyOf(Key key) => key is ValueKey<Key> ? key.value : key;

  @override
  RenderMarkdownRowBox createRenderObject(BuildContext context) =>
      RenderMarkdownRowBox();
}

/// Render box of a [MarkdownRowBox].
final class RenderMarkdownRowBox extends RenderProxyBox {
  /// Unchanged repaints by the parent that promote a row.
  static const int promotionThreshold = 2;

  bool _ownChange = true;
  int _parentPaints = 0;
  bool _promotionScheduled = false;
  bool _promoted = false;

  /// Whether the row paints into a layer of its own.
  bool get isPromoted => _promoted;

  @override
  bool get isRepaintBoundary => _promoted;

  @override
  void markNeedsPaint() {
    _ownChange = true;
    _parentPaints = 0;
    super.markNeedsPaint();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (!_promoted && !_ownChange) {
      _parentPaints++;
      if (_parentPaints >= promotionThreshold && !_promotionScheduled) {
        _promotionScheduled = true;
        SchedulerBinding.instance.addPostFrameCallback(_promote);
      }
    }
    _ownChange = false;
    super.paint(context, offset);
  }

  void _promote(Duration _) {
    _promotionScheduled = false;
    if (!attached || _promoted) {
      return;
    }
    _promoted = true;
    markNeedsCompositingBitsUpdate();
    markNeedsPaint();
  }
}
