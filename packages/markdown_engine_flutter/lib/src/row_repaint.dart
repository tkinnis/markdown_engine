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
/// frame that reaches the count, and an item stays promoted until its render
/// object is disposed.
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
  }
}
