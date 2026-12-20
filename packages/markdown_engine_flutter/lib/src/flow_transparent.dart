import 'package:flutter/rendering.dart';

/// Marks an engine render proxy that the block builder places between a
/// container and its content and that lays its one child out with its own
/// constraints at offset zero, so [isFlowTransparent] answers `true` for it.
///
/// The engine's proxies that carry it are the block selection box, the
/// nested-block anchor (and the row decoration anchor built on it), the link
/// semantics node around an inline link's pieces, and the link focus node of
/// a block link target.
abstract interface class MarkdownFlowTransparent {}

/// Whether [box] is a proxy the block builder places between containers that
/// lays its one child out with the constraints it receives, at offset zero,
/// so a reader of a container's content (its last baseline, and its flow)
/// reads through [box] to that child.
///
/// It answers `true` for:
///
/// - an engine proxy that implements [MarkdownFlowTransparent];
/// - the SDK proxies the builders use, by exact runtime type:
///   [RenderSemanticsAnnotations], [RenderExcludeSemantics],
///   [RenderMergeSemantics], [RenderIgnorePointer], [RenderMouseRegion],
///   [RenderPointerListener], [RenderSemanticsGestureHandler] and
///   [RenderRepaintBoundary], and [RenderIndexedSemantics], which a sliver's
///   child delegate puts around each row;
/// - a [RenderDecoratedBox] whose position is
///   [DecorationPosition.foreground]: it lays its child out as any proxy
///   does, and its decoration is drawn above the content, as a focus ring
///   is.
///
/// The SDK list is enumerated against the package's Flutter floor, 3.47.0. A
/// subclass of one of those types is not admitted, since it may lay its child
/// out differently.
///
/// It answers `false` for a [RenderDecoratedBox] drawn behind its child,
/// whose fill would lie under content laid out beside it, for
/// [RenderConstrainedBox] and [RenderPadding], which build new constraints,
/// and for every other engine proxy, none of which the block builder places
/// between containers:
///
/// - `RenderMarkdownSuppressBaseline` wraps a decorative badge inside a
///   header row and hides its baseline;
/// - the table cell semantics box wraps a cell's content inside a table;
/// - `RenderMarkdownTaskCheckboxBaseline` is a task item's marker;
/// - `RenderInlineMediaBaselineBox` holds an inline image inside a
///   paragraph's placeholder;
/// - `RenderMarkdownDiagramCardSizing` and `RenderMarkdownDiagramViewport`
///   size a diagram card and its viewport inside a diagram block, with their
///   own constraints;
/// - the formula's intrinsic size box reports a formula's measured size
///   inside its placeholder;
/// - `RenderMarkdownImagePlaceholder` and `RenderPercentSizedImage` size an
///   image with their own constraints;
/// - the view's fill-width box tightens its child to the bounded width;
/// - the diagram pointer region is a [RenderMouseRegion] subclass inside a
///   diagram block.
bool isFlowTransparent(RenderBox box) {
  if (box is MarkdownFlowTransparent) {
    return true;
  }
  final Type type = box.runtimeType;
  if (type == RenderSemanticsAnnotations ||
      type == RenderExcludeSemantics ||
      type == RenderMergeSemantics ||
      type == RenderIgnorePointer ||
      type == RenderMouseRegion ||
      type == RenderPointerListener ||
      type == RenderSemanticsGestureHandler ||
      type == RenderRepaintBoundary ||
      type == RenderIndexedSemantics) {
    return true;
  }
  return type == RenderDecoratedBox &&
      (box as RenderDecoratedBox).position == DecorationPosition.foreground;
}
