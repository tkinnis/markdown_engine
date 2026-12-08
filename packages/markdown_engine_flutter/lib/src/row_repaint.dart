import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart' show SchedulerBinding;
import 'package:flutter/widgets.dart';

/// Whether the innermost row or list item box painting now paints because
/// something inside it changed (`true`), or because an ancestor repainted
/// (`false`), or `null` outside every such box.
bool? _boxPaintsForOwnChange;

/// The row of one list item (its marker, the marker gap and its blocks),
/// which becomes its own repaint boundary once its siblings' edits have
/// repainted it unchanged twice.
///
/// A paint counts only when the item itself is unchanged and its nearest
/// enclosing row box or item row paints because something inside that box
/// changed, so scrolling, a theme change or an ancestor's repaint never
/// promotes an item, and the items of a nested list count against the item
/// that holds the list. The promotion is applied after the frame that
/// reaches the count and painted in the next frame, and an item stays
/// promoted until its render object is disposed. It is the item's own
/// `Row`, so an item adds no render object for it.
final class MarkdownItemRow extends Row {
  /// Creates a [MarkdownItemRow].
  const MarkdownItemRow({super.key, required super.children})
    : super(crossAxisAlignment: CrossAxisAlignment.start);

  @override
  RenderMarkdownItemRow createRenderObject(BuildContext context) =>
      RenderMarkdownItemRow(
        direction: direction,
        mainAxisAlignment: mainAxisAlignment,
        mainAxisSize: mainAxisSize,
        crossAxisAlignment: crossAxisAlignment,
        textDirection: getEffectiveTextDirection(context),
        verticalDirection: verticalDirection,
        textBaseline: textBaseline,
        clipBehavior: clipBehavior,
        spacing: spacing,
      );
}

/// Render box of a [MarkdownItemRow].
final class RenderMarkdownItemRow extends RenderFlex {
  /// Creates a [RenderMarkdownItemRow].
  RenderMarkdownItemRow({
    super.direction,
    super.mainAxisAlignment,
    super.mainAxisSize,
    super.crossAxisAlignment,
    super.textDirection,
    super.verticalDirection,
    super.textBaseline,
    super.clipBehavior,
    super.spacing,
  });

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
    final bool ownChange = _ownChange;
    final bool? outer = _boxPaintsForOwnChange;
    if (!_promoted && !ownChange && outer == true) {
      _siblingPaints++;
      if (_siblingPaints >= promotionThreshold && !_promotionScheduled) {
        _promotionScheduled = true;
        SchedulerBinding.instance.addPostFrameCallback(_promote);
      }
    }
    _ownChange = false;
    _boxPaintsForOwnChange = ownChange;
    try {
      super.paint(context, offset);
    } finally {
      _boxPaintsForOwnChange = outer;
    }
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
/// adaptive repaint boundary ([MarkdownRowPadding]) in place of an eager
/// one.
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

/// The padding below one top-level row, which in a reading `MarkdownView`
/// ([adaptive]) becomes the row's own repaint boundary once its parent has
/// repainted it unchanged twice.
///
/// A first paint, and a paint that follows a change inside the row (an
/// edit, a theme change), never counts, so a first build and a theme toggle
/// add no layer and a row edited at every key stays in its parent's layer.
/// A row that scroll frames or its neighbours' edits keep repainting gets a
/// layer after the frame that reaches the count, painted in the next frame,
/// and keeps it until its render object is disposed or [adaptive] turns off.
/// Without [adaptive] it never becomes a boundary. In either mode it tells
/// the list item rows inside it whether it paints for a change inside the
/// row (see [MarkdownItemRow]).
final class MarkdownRowPadding extends SingleChildRenderObjectWidget {
  /// Creates a [MarkdownRowPadding].
  const MarkdownRowPadding({
    super.key,
    required this.padding,
    required this.adaptive,
    required Widget super.child,
  });

  /// Space around the row, its bottom spacing.
  final EdgeInsets padding;

  /// Whether the row may become its own repaint boundary.
  final bool adaptive;

  @override
  RenderMarkdownRowBox createRenderObject(BuildContext context) =>
      RenderMarkdownRowBox(padding: padding, adaptive: adaptive);

  @override
  void updateRenderObject(
    BuildContext context,
    RenderMarkdownRowBox renderObject,
  ) {
    renderObject
      ..padding = padding
      ..adaptive = adaptive;
  }
}

/// Render box of a [MarkdownRowPadding].
final class RenderMarkdownRowBox extends RenderPadding {
  /// Creates a [RenderMarkdownRowBox].
  RenderMarkdownRowBox({required super.padding, required bool adaptive})
    // ignore: prefer_initializing_formals
    : _adaptive = adaptive;

  /// Unchanged repaints by the parent that promote a row.
  static const int promotionThreshold = 2;

  bool _adaptive;

  /// Whether the row may become its own repaint boundary.
  bool get adaptive => _adaptive;
  set adaptive(bool value) {
    if (value == _adaptive) {
      return;
    }
    _adaptive = value;
    _parentPaints = 0;
    if (!value && _promoted) {
      _promoted = false;
      markNeedsCompositingBitsUpdate();
      markNeedsPaint();
    }
  }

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
    final bool ownChange = _ownChange;
    if (_adaptive && !_promoted && !ownChange) {
      _parentPaints++;
      if (_parentPaints >= promotionThreshold && !_promotionScheduled) {
        _promotionScheduled = true;
        SchedulerBinding.instance.addPostFrameCallback(_promote);
      }
    }
    _ownChange = false;
    final bool? outer = _boxPaintsForOwnChange;
    _boxPaintsForOwnChange = ownChange;
    try {
      super.paint(context, offset);
    } finally {
      _boxPaintsForOwnChange = outer;
    }
  }

  void _promote(Duration _) {
    _promotionScheduled = false;
    if (!attached || !_adaptive || _promoted) {
      return;
    }
    _promoted = true;
    markNeedsCompositingBitsUpdate();
    markNeedsPaint();
  }
}
