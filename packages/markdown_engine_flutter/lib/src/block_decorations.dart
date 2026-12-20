import 'package:flutter/foundation.dart' show ValueListenable, immutable;
import 'package:flutter/painting.dart' show Canvas, Rect, TextDirection;

/// Paints the decoration of one decorated block.
///
/// Called from the paint of the block's render box, so [canvas] is the
/// block's paint canvas and every rectangle in [details] is in that canvas's
/// coordinates. Called once per paint of each decorated block that is built;
/// never called for a block that is not built. Must not throw, must not read
/// layout, and must be cheap: it runs on every repaint of the block,
/// including selection changes.
///
/// Pass a function whose identity is stable across builds (a static or
/// top-level function, or one held in a `State`): a different function
/// repaints every decorated block.
typedef MarkdownBlockDecorationPainter = void Function(
  Canvas canvas,
  MarkdownBlockDecorationDetails details,
);

/// Marks blocks of a rendered document with a decoration the host paints,
/// such as a gutter bar beside the block that holds an editor caret.
///
/// [blockIds] names the decorated blocks by `MarkdownBlockNode.blockId`: any
/// top-level or nested block of the shown document (use
/// `MarkdownDocument.blockPathAtLine` to go from a source line to its
/// blocks). Publish a new set to change the decorated blocks; a change
/// repaints only the blocks whose decorated state changed and rebuilds and
/// lays out nothing. Ids that match no built block are ignored. Ids are
/// stable across incremental edits; after a fresh parse with no
/// reconciliation, recompute them.
///
/// Decorations are paint only: they take no space, receive no pointer
/// events, add no semantics and do not take part in selection or copy. A
/// block that is not built (scrolled out of a virtualized view, inside a
/// closed `<details>`, hidden frontmatter) paints nothing until it is built.
/// A footnote definition is marked where it is drawn, in the footnote
/// section at the end of the document. A decorated block beside a floated
/// image (`<img align="left">` or `align="right"` under `resolveHtml`) is
/// painted outside the image, so the decoration shows in the gap between
/// the image and the text but never over the image.
///
/// Create one instance for the life of the view (for example in
/// `State.initState`) with a stable [painter], and change [blockIds]'s value
/// rather than the instance. Two instances are equal when they share the
/// same [blockIds] object and have equal [painter] and [paintAboveContent];
/// replacing the instance with an equal one does nothing. Replacing it with
/// an unequal non-`null` one repaints the decorated blocks only. Switching
/// the view's `blockDecorations` between `null` and non-`null` rebuilds every
/// mounted block.
///
/// A view with decorations builds every block in a layout-transparent render
/// box of its own, so a consumer builder whose result must be the direct
/// child of a particular parent (a `ParentDataWidget` such as `Expanded`)
/// does not apply there. `MarkdownView.streaming` keeps a view with
/// decorations on its widget-built paths, since the single streaming canvas
/// builds no block of its own.
@immutable
final class MarkdownBlockDecorations {
  /// Creates a decoration hook for the blocks named by [blockIds].
  const MarkdownBlockDecorations({
    required this.blockIds,
    required this.painter,
    this.paintAboveContent = false,
  });

  /// The ids of the decorated blocks. Each published value is treated as an
  /// immutable snapshot: publish a new set rather than changing one in
  /// place.
  final ValueListenable<Set<String>> blockIds;

  /// Paints one decorated block.
  final MarkdownBlockDecorationPainter painter;

  /// Whether [painter] paints after the block's content (`true`) or before
  /// it, underneath (`false`, the default).
  final bool paintAboveContent;

  /// Whether [other] shares this hook's [blockIds] object and has an equal
  /// [painter] and [paintAboveContent].
  @override
  bool operator ==(Object other) =>
      other is MarkdownBlockDecorations &&
      identical(other.blockIds, blockIds) &&
      other.painter == painter &&
      other.paintAboveContent == paintAboveContent;

  /// A hash consistent with [operator ==]: [blockIds] by identity.
  @override
  int get hashCode =>
      Object.hash(identityHashCode(blockIds), painter, paintAboveContent);
}

/// Where one decorated block is, as handed to a
/// [MarkdownBlockDecorationPainter].
@immutable
final class MarkdownBlockDecorationDetails {
  /// Creates the details of one decorated block.
  const MarkdownBlockDecorationDetails({
    required this.blockId,
    required this.rect,
    required this.rowRect,
    required this.depth,
    required this.textDirection,
    this.continuesBefore = false,
    this.continuesAfter = false,
  });

  /// The decorated block's `MarkdownBlockNode.blockId`.
  final String blockId;

  /// The block's box, without the spacing after it.
  final Rect rect;

  /// The box of the top-level block, or of the list row of a list built item
  /// by item, that contains the block. Its start and end edges are the
  /// document's content edges, so a gutter mark is drawn just outside
  /// [rowStart]. Equal to [rect] for a top-level block.
  final Rect rowRect;

  /// `0` for a top-level block, `1` for its children, and so on.
  final int depth;

  /// The ambient text direction at the block.
  final TextDirection textDirection;

  /// For a list built item by item
  /// (`MarkdownRenderOptions.virtualizeContainerItems`) and decorated as a
  /// whole: whether rows of the list come before this one. [rect] then
  /// covers this row only, and the rects of all its rows, built or not, tile
  /// the list's box. `false` for every other block.
  final bool continuesBefore;

  /// Whether rows of the same list come after this one; see
  /// [continuesBefore]. [rect] then includes the gap to the next row.
  final bool continuesAfter;

  /// The start edge of [rowRect] in [textDirection]: its left edge for
  /// [TextDirection.ltr], its right edge for [TextDirection.rtl].
  double get rowStart =>
      textDirection == TextDirection.ltr ? rowRect.left : rowRect.right;
}
