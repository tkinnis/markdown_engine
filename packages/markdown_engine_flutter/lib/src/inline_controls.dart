import 'dart:math' as math;
import 'dart:ui' as ui show StringAttribute, TextBox;

import 'package:flutter/foundation.dart'
    show
        ValueListenable,
        ValueNotifier,
        defaultTargetPlatform,
        immutable,
        listEquals,
        visibleForTesting;
import 'package:flutter/gestures.dart'
    show
        DoubleTapGestureRecognizer,
        GestureBinding,
        LongPressGestureRecognizer,
        LongPressStartDetails,
        PointerDeviceKind,
        PointerDownEvent,
        PointerEnterEvent,
        PointerEvent,
        PointerExitEvent,
        PointerHoverEvent,
        TapGestureRecognizer;
import 'package:flutter/material.dart' show TooltipTheme, TooltipThemeData;
import 'package:flutter/painting.dart'
    show
        BorderRadius,
        BoxDecoration,
        Decoration,
        EdgeInsets,
        EdgeInsetsGeometry,
        MatrixUtils,
        Radius,
        TextAlign,
        TextStyle,
        positionDependentBox;
import 'package:flutter/rendering.dart'
    show
        AttributedString,
        OrdinalSortKey,
        PlaceholderSpanIndexSemanticsTag,
        RenderAbstractViewport,
        RenderBox,
        RenderObject,
        RenderParagraph,
        SemanticsConfiguration,
        SemanticsNode,
        TextParentData;
import 'package:flutter/scheduler.dart' show SchedulerBinding, SchedulerPhase;
import 'package:flutter/services.dart'
    show KeyDownEvent, KeyEvent, KeyRepeatEvent, LogicalKeyboardKey;
import 'package:flutter/widgets.dart'
    show
        BoxConstraints,
        BuildContext,
        Center,
        Color,
        ConstrainedBox,
        CustomSingleChildLayout,
        DecoratedBox,
        DefaultTextStyle,
        ExcludeSemantics,
        FocusAttachment,
        FocusNode,
        HitTestBehavior,
        IgnorePointer,
        InlineSpan,
        InlineSpanSemanticsInformation,
        Key,
        KeyEventResult,
        Listener,
        MouseRegion,
        Offset,
        Overlay,
        OverlayChildLayoutInfo,
        OverlayPortal,
        OverlayPortalController,
        Padding,
        Rect,
        ScrollPosition,
        Scrollable,
        SingleChildLayoutDelegate,
        Size,
        SizedBox,
        State,
        StatefulWidget,
        TargetPlatform,
        Text,
        TextDirection,
        TextPosition,
        TextRange,
        TextSelection,
        ValueKey,
        VoidCallback,
        Widget;

import 'controller.dart' show MarkdownController, normalizeMarkdownAnchorKey;
import 'shifted_runs.dart' show ShiftedRun;
import 'text_layout.dart' show MarkdownTextLayout;

/// Maximum number of inline controls per paragraph that allocate a keyboard
/// focus node and a dedicated semantics node. Controls at or past this index
/// keep their text spans and pointer recognizers while their text joins
/// surrounding plain semantics pieces.
const int maxControlsPerParagraph = 1024;

/// Test toggle forcing `_SafeRenderParagraph` to route semantics through
/// [assembleInlineSemantics] even when `tables.controls` is empty.
@visibleForTesting
bool debugForceAssembleInlineSemantics = false;

/// Package-internal routing predicate returning `true` when
/// `_SafeRenderParagraph` should assemble semantics through
/// [assembleInlineSemantics] rather than delegating to `RenderParagraph`.
bool shouldAssembleInlineSemantics(InlineRunTables tables) =>
    debugForceAssembleInlineSemantics || tables.hasSemanticControl;

/// Number of inline-control focus nodes allocated in assert-enabled builds
/// since the last [debugResetInlineControlFocusNodeCount] call.
@visibleForTesting
int debugInlineControlFocusNodeCount = 0;

/// Resets [debugInlineControlFocusNodeCount] to `0`.
@visibleForTesting
void debugResetInlineControlFocusNodeCount() {
  debugInlineControlFocusNodeCount = 0;
}

/// Number of abbreviation tooltip hover regions mounted in assert-enabled
/// builds since the last [debugResetInlineTooltipCounts] call.
@visibleForTesting
int debugInlineTooltipRegionCount = 0;

/// Number of abbreviation tooltip long-press recognizers created in
/// assert-enabled builds since the last [debugResetInlineTooltipCounts] call.
@visibleForTesting
int debugInlineTooltipLongPressCount = 0;

/// Resets [debugInlineTooltipRegionCount] and
/// [debugInlineTooltipLongPressCount] to `0`.
@visibleForTesting
void debugResetInlineTooltipCounts() {
  debugInlineTooltipRegionCount = 0;
  debugInlineTooltipLongPressCount = 0;
}

/// Kind of interactive, tooltip, or anchor control recorded in an inline text
/// run.
enum InlineControlKind {
  /// Inline footnote reference (`[N]`).
  footnoteRef,

  /// Footnote definition back-link (`↩` / `↩N`).
  backLink,

  /// Live text link spanning run content.
  link,

  /// Inline abbreviation (`<abbr title="...">`).
  abbr,

  /// Inline HTML anchor target (`<a id>`, `<a name>`, `<a id href>`).
  anchor,
}

/// Package-internal metadata for an interactive, tooltip, or anchor control
/// covering a UTF-16 layout range `[start, end)` in a paragraph's text run.
@immutable
final class InlineRunControl {
  /// Creates an [InlineRunControl].
  const InlineRunControl({
    required this.id,
    required this.start,
    required this.end,
    this.kind = InlineControlKind.anchor,
    this.onActivate,
    this.semanticsLabel,
    this.tooltip,
    this.anchorSlugs = const <String>[],
  }) : assert(start >= 0),
       assert(end >= start);

  /// Stable identifier for this control within its paragraph
  /// (`'${kind.name}:$key:$ordinal'`).
  final String id;

  /// Inclusive UTF-16 start offset in paragraph layout text.
  final int start;

  /// Exclusive UTF-16 end offset in paragraph layout text (`start == end` is
  /// permitted for empty anchor markers).
  final int end;

  /// Semantic and behavioral kind of this control.
  final InlineControlKind kind;

  /// Activation callback invoked on tap, keyboard Enter/Space, or semantic
  /// tap action.
  final VoidCallback? onActivate;

  /// Explicit spoken label announced by screen readers when present.
  final String? semanticsLabel;

  /// Optional tooltip text for [InlineControlKind.abbr] controls.
  final String? tooltip;

  /// Converted anchor slugs registered with [MarkdownController] for this
  /// control.
  final List<String> anchorSlugs;

  /// Whether this control participates in keyboard focus traversal.
  bool get isFocusable =>
      (kind == InlineControlKind.footnoteRef ||
          kind == InlineControlKind.backLink ||
          kind == InlineControlKind.link) &&
      onActivate != null;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }
    return other is InlineRunControl &&
        other.id == id &&
        other.start == start &&
        other.end == end &&
        other.kind == kind &&
        other.onActivate == onActivate &&
        other.semanticsLabel == semanticsLabel &&
        other.tooltip == tooltip &&
        (identical(other.anchorSlugs, anchorSlugs) ||
            listEquals(other.anchorSlugs, anchorSlugs));
  }

  @override
  int get hashCode => Object.hash(
    id,
    start,
    end,
    kind,
    onActivate,
    semanticsLabel,
    tooltip,
    Object.hashAll(anchorSlugs),
  );

  @override
  String toString() => 'InlineRunControl(${kind.name}:$id, $start..$end)';
}

/// Per-paragraph metadata carrier holding layout-offset tables for vertically
/// shifted runs and inline controls.
@immutable
final class InlineRunTables {
  /// Creates an [InlineRunTables] carrier.
  const InlineRunTables({
    this.shiftedRuns = const <ShiftedRun>[],
    this.controls = const <InlineRunControl>[],
  });

  const InlineRunTables._(this.shiftedRuns, this.controls);

  /// Shared empty carrier with no shifted runs and no inline controls.
  static const InlineRunTables empty = InlineRunTables._(
    <ShiftedRun>[],
    <InlineRunControl>[],
  );

  /// Disjoint vertically shifted runs sorted by ascending [ShiftedRun.start].
  final List<ShiftedRun> shiftedRuns;

  /// Inline controls recorded in layout order.
  final List<InlineRunControl> controls;

  /// Whether both [shiftedRuns] and [controls] are empty.
  bool get isEmpty => shiftedRuns.isEmpty && controls.isEmpty;

  /// Whether either [shiftedRuns] or [controls] is non-empty.
  bool get isNotEmpty => !isEmpty;

  /// Whether [controls] contains at least one non-empty control that emits its
  /// own semantics node (excluding [InlineControlKind.anchor] markers).
  bool get hasSemanticControl {
    for (int i = 0; i < controls.length; i++) {
      final InlineRunControl control = controls[i];
      if (control.kind != InlineControlKind.anchor &&
          control.end > control.start) {
        return true;
      }
    }
    return false;
  }

  /// Whether [controls] holds a non-empty [InlineControlKind.abbr] entry with
  /// a tooltip below [maxControlsPerParagraph], which is when
  /// [InlineControlScope] mounts its tooltip gestures.
  bool get hasAbbrControl {
    final int limit = math.min(controls.length, maxControlsPerParagraph);
    for (int i = 0; i < limit; i++) {
      if (_isTooltipAbbr(controls[i])) {
        return true;
      }
    }
    return false;
  }

  /// Returns whether [shiftedRuns] matches [other]'s [shiftedRuns]
  /// structurally, allowing shift-only updates to repaint and recompute
  /// shifted geometry without dirtying text layout.
  bool sameShifts(InlineRunTables other) =>
      identical(shiftedRuns, other.shiftedRuns) ||
      listEquals(shiftedRuns, other.shiftedRuns);

  /// Returns whether [controls] matches [other]'s [controls] structurally.
  bool sameControls(InlineRunTables other) =>
      identical(controls, other.controls) ||
      listEquals(controls, other.controls);

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }
    return other is InlineRunTables && sameShifts(other) && sameControls(other);
  }

  @override
  int get hashCode =>
      Object.hash(Object.hashAll(shiftedRuns), Object.hashAll(controls));
}

bool _isTooltipAbbr(InlineRunControl control) {
  final String? tooltip = control.tooltip;
  return control.kind == InlineControlKind.abbr &&
      control.end > control.start &&
      tooltip != null &&
      tooltip.isNotEmpty;
}

/// Package-internal view of a paragraph render object that maps a point to
/// the glyph drawn there, read by [InlineControlScope] to find the
/// abbreviation under a hover or a long press.
abstract interface class InlineRunHitSource {
  /// Returns the UTF-16 layout offset of the glyph drawn at [localPosition],
  /// mapping the point through any vertically shifted run first, or `null`
  /// when no glyph's bounds contain it (such as blank space after a line).
  int? glyphOffsetAt(Offset localPosition);
}

/// Read/request interface exposing keyboard focus state of inline controls in a
/// paragraph to [assembleInlineSemantics].
abstract interface class InlineControlFocusState {
  /// Whether the control with [controlId] currently holds primary keyboard
  /// focus.
  bool isFocused(String controlId);

  /// Requests keyboard focus on the focus node owning [controlId].
  void requestFocus(String controlId);
}

/// Package-internal source returning the paragraph render box and local line
/// rectangle for an inline anchor slug, read by `MarkdownController` when
/// scrolling directly to an anchor's line inside a tall paragraph.
abstract interface class MarkdownAnchorRectSource {
  /// Returns `(box, rect)` in `box`'s local coordinates for the first control
  /// matching [normalizedOrRawSlug], or `null` when unavailable.
  ({RenderBox box, Rect rect})? anchorRectFor(String normalizedOrRawSlug);
}

/// Builder producing the paragraph widget wrapped by [InlineControlScope],
/// receiving the scope's live focused-control listenable and focus state.
typedef InlineControlParagraphBuilder = Widget Function(
  BuildContext context,
  ValueListenable<String?> focusedControlId,
  InlineControlFocusState focusState,
);

/// Focus node representing a single focusable [InlineRunControl] range inside
/// a paragraph, overriding `rect` with the first shifted box in reading order
/// so `ReadingOrderTraversalPolicy` orders wrapped inline controls by where
/// they start.
final class _TextRangeFocusNode extends FocusNode {
  _TextRangeFocusNode({
    required this.controlId,
    required this._resolveRect,
    super.debugLabel,
  });

  final String controlId;
  final Rect Function() _resolveRect;

  @override
  Rect get rect => _resolveRect();
}

final class _AttachedControlFocus {
  const _AttachedControlFocus({
    required this.node,
    required this.attachment,
    required this.listener,
  });

  final _TextRangeFocusNode node;
  final FocusAttachment attachment;
  final VoidCallback listener;
}

/// Stateful host mounted around a rich paragraph only when
/// `tables.controls.isNotEmpty`.
///
/// Owns keyboard focus nodes (`_TextRangeFocusNode`, capped at
/// [maxControlsPerParagraph]), Enter/Space activation, live focused-control
/// notifications for focus-ring painting, line-accurate `showOnScreen(rect:)`
/// reveal on focus gain, anchor registration / [MarkdownAnchorRectSource]
/// queries for [MarkdownController], and, only when
/// [InlineRunTables.hasAbbrControl] holds and an [Overlay] is present, the
/// abbreviation tooltip: a hover region and one touch and stylus long-press
/// recognizer that map the pointer to the innermost abbreviation under it and
/// show its title in an [OverlayPortal] under the range, styled from
/// [TooltipTheme].
final class InlineControlScope extends StatefulWidget {
  /// Creates an [InlineControlScope].
  const InlineControlScope({
    super.key,
    required this.tables,
    required this.builder,
    this.controller,
    this.resolveHtml = false,
    required this.tooltipBackgroundColor,
    required this.tooltipTextStyle,
  });

  /// Paragraph tables supplying the inline controls managed by this scope.
  final InlineRunTables tables;

  /// Builder producing the wrapped rich paragraph widget.
  final InlineControlParagraphBuilder builder;

  /// Optional controller receiving anchor slug registrations.
  final MarkdownController? controller;

  /// Whether the active document resolves HTML attributes and prefixes.
  final bool resolveHtml;

  /// Fill of the abbreviation tooltip when [TooltipTheme] sets no
  /// decoration.
  final Color tooltipBackgroundColor;

  /// Text style of the abbreviation tooltip, which [TooltipTheme]'s text
  /// style is merged onto.
  final TextStyle tooltipTextStyle;

  @override
  State<InlineControlScope> createState() => _InlineControlScopeState();
}

final class _InlineControlScopeState extends State<InlineControlScope>
    implements MarkdownAnchorRectSource, InlineControlFocusState {
  final ValueNotifier<String?> _focusedControlId = ValueNotifier<String?>(null);
  final Map<String, _AttachedControlFocus> _focusEntries =
      <String, _AttachedControlFocus>{};
  Map<String, InlineRunControl> _controlsById =
      const <String, InlineRunControl>{};
  MarkdownController? _registeredController;
  Set<String> _registeredSlugs = const <String>{};

  @override
  void initState() {
    super.initState();
    _syncAnchors();
    _syncFocusNodes();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reparentFocusNodes();
  }

  @override
  void didUpdateWidget(covariant InlineControlScope oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, widget.controller) ||
        !oldWidget.tables.sameControls(widget.tables)) {
      _syncAnchors();
    }
    if (!oldWidget.tables.sameControls(widget.tables)) {
      _syncFocusNodes();
      _reparentFocusNodes();
    }
  }

  @override
  void dispose() {
    if (_registeredController != null) {
      for (final String slug in _registeredSlugs) {
        _registeredController!.unregisterAnchor(slug, context);
      }
    }
    _registeredSlugs = const <String>{};
    _registeredController = null;
    for (final _AttachedControlFocus entry in _focusEntries.values) {
      entry.node.removeListener(entry.listener);
      entry.node.dispose();
    }
    _focusEntries.clear();
    _focusedControlId.dispose();
    super.dispose();
  }

  void _syncAnchors() {
    final MarkdownController? controller = widget.controller;
    final Set<String> nextSlugs = <String>{
      if (controller != null)
        for (final InlineRunControl control in widget.tables.controls)
          for (final String slug in control.anchorSlugs)
            if (slug.isNotEmpty) slug,
    };
    if (!identical(_registeredController, controller)) {
      if (_registeredController != null) {
        for (final String slug in _registeredSlugs) {
          _registeredController!.unregisterAnchor(slug, context);
        }
      }
      _registeredController = controller;
      _registeredSlugs = nextSlugs;
      if (controller != null) {
        for (final String slug in nextSlugs) {
          controller.registerAnchor(slug, context);
        }
      }
      return;
    }
    if (controller == null) {
      _registeredSlugs = const <String>{};
      return;
    }
    for (final String oldSlug in _registeredSlugs) {
      if (!nextSlugs.contains(oldSlug)) {
        controller.unregisterAnchor(oldSlug, context);
      }
    }
    for (final String newSlug in nextSlugs) {
      if (!_registeredSlugs.contains(newSlug)) {
        controller.registerAnchor(newSlug, context);
      }
    }
    _registeredSlugs = nextSlugs;
  }

  void _syncFocusNodes() {
    final List<InlineRunControl> controls = widget.tables.controls;
    final int limit = math.min(controls.length, maxControlsPerParagraph);
    final Map<String, InlineRunControl> nextById = <String, InlineRunControl>{};
    final List<InlineRunControl> focusable = <InlineRunControl>[];
    for (int i = 0; i < limit; i++) {
      final InlineRunControl control = controls[i];
      nextById[control.id] = control;
      if (control.isFocusable) {
        focusable.add(control);
      }
    }
    _controlsById = nextById;

    final Set<String> activeFocusableIds = <String>{
      for (final InlineRunControl control in focusable) control.id,
    };
    final List<String> retired = <String>[
      for (final String id in _focusEntries.keys)
        if (!activeFocusableIds.contains(id)) id,
    ];
    for (final String id in retired) {
      final _AttachedControlFocus? entry = _focusEntries.remove(id);
      if (entry != null) {
        entry.node.removeListener(entry.listener);
        entry.node.dispose();
      }
      if (_focusedControlId.value == id) {
        _focusedControlId.value = null;
      }
    }

    if (focusable.isEmpty) {
      return;
    }
    final Map<String, _AttachedControlFocus> ordered =
        <String, _AttachedControlFocus>{};
    for (final InlineRunControl control in focusable) {
      final String id = control.id;
      final _AttachedControlFocus? existing = _focusEntries[id];
      if (existing != null) {
        ordered[id] = existing;
      } else {
        assert(() {
          debugInlineControlFocusNodeCount++;
          return true;
        }());
        final _TextRangeFocusNode node = _TextRangeFocusNode(
          controlId: id,
          resolveRect: () => _focusRectFor(id),
          debugLabel: id,
        );
        final FocusAttachment attachment = node.attach(
          context,
          onKeyEvent: (FocusNode _, KeyEvent event) =>
              _handleKeyEvent(id, event),
        );
        void listener() => _handleFocusChange(id, node);
        node.addListener(listener);
        ordered[id] = _AttachedControlFocus(
          node: node,
          attachment: attachment,
          listener: listener,
        );
      }
    }
    _focusEntries
      ..clear()
      ..addAll(ordered);
  }

  void _reparentFocusNodes() {
    for (final _AttachedControlFocus entry in _focusEntries.values) {
      entry.attachment.reparent();
    }
  }

  KeyEventResult _handleKeyEvent(String controlId, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final LogicalKeyboardKey key = event.logicalKey;
    if (key != LogicalKeyboardKey.enter &&
        key != LogicalKeyboardKey.numpadEnter &&
        key != LogicalKeyboardKey.space) {
      return KeyEventResult.ignored;
    }
    final VoidCallback? onActivate = _controlsById[controlId]?.onActivate;
    if (onActivate == null) {
      return KeyEventResult.ignored;
    }
    onActivate();
    return KeyEventResult.handled;
  }

  void _handleFocusChange(String controlId, _TextRangeFocusNode node) {
    if (node.hasPrimaryFocus) {
      _focusedControlId.value = controlId;
      _revealFocusedControl(controlId);
    } else if (_focusedControlId.value == controlId) {
      _focusedControlId.value = null;
    }
  }

  void _revealFocusedControl(String controlId) {
    final RenderParagraph? paragraph = _findParagraph();
    if (paragraph == null || !paragraph.attached) {
      return;
    }
    if (!paragraph.hasSize || paragraph.debugNeedsLayout) {
      SchedulerBinding.instance.addPostFrameCallback((Duration _) {
        if (!mounted || _focusedControlId.value != controlId) {
          return;
        }
        _revealFocusedControl(controlId);
      });
      return;
    }
    final InlineRunControl? control = _controlsById[controlId];
    if (control == null) {
      return;
    }
    final Rect revealRect = _revealRectForControl(paragraph, control);
    paragraph.showOnScreen(descendant: paragraph, rect: revealRect);
  }

  RenderParagraph? _findParagraph() {
    if (!mounted) {
      return null;
    }
    final RenderObject? root = context.findRenderObject();
    if (root == null) {
      return null;
    }
    RenderParagraph? found;
    void visit(RenderObject object) {
      if (found != null) {
        return;
      }
      if (object is RenderParagraph) {
        found = object;
        return;
      }
      object.visitChildren(visit);
    }

    visit(root);
    return found;
  }

  Rect _caretRectFor(RenderParagraph paragraph, int rawOffset) {
    final int textLength = paragraph.text
        .toPlainText(includeSemanticsLabels: false)
        .length;
    final int clamped = rawOffset.clamp(0, textLength);
    final TextPosition pos = TextPosition(offset: clamped);
    final Offset caret = paragraph.getOffsetForCaret(pos, Rect.zero);
    final double height = paragraph.getFullHeightForCaret(pos);
    return Rect.fromLTWH(caret.dx, caret.dy, 1.0, height > 0.0 ? height : 1.0);
  }

  Rect _revealRectForControl(
    RenderParagraph paragraph,
    InlineRunControl control,
  ) {
    if (control.end > control.start) {
      final List<ui.TextBox> boxes = paragraph.getBoxesForSelection(
        TextSelection(baseOffset: control.start, extentOffset: control.end),
      );
      if (boxes.isNotEmpty) {
        Rect union = boxes.first.toRect();
        for (int i = 1; i < boxes.length; i++) {
          union = union.expandToInclude(boxes[i].toRect());
        }
        final RenderAbstractViewport? viewport = RenderAbstractViewport.maybeOf(
          paragraph,
        );
        if (viewport case final RenderBox viewportBox) {
          if (viewportBox.hasSize &&
              viewportBox.size.height > 0.0 &&
              union.height > viewportBox.size.height) {
            return boxes.first.toRect();
          }
        }
        return union;
      }
    }
    return _caretRectFor(paragraph, control.start);
  }

  Rect _focusRectFor(String controlId) {
    final RenderParagraph? paragraph = _findParagraph();
    if (paragraph == null || !paragraph.attached || !paragraph.hasSize) {
      return Rect.zero;
    }
    final InlineRunControl? control = _controlsById[controlId];
    if (control == null) {
      return paragraph.localToGlobal(Offset.zero) & Size.zero;
    }
    Rect localRect;
    if (control.end > control.start) {
      final List<ui.TextBox> boxes = paragraph.getBoxesForSelection(
        TextSelection(baseOffset: control.start, extentOffset: control.end),
      );
      localRect = boxes.isNotEmpty
          ? boxes.first.toRect()
          : _caretRectFor(paragraph, control.start);
    } else {
      localRect = _caretRectFor(paragraph, control.start);
    }
    final Offset topLeft = paragraph.localToGlobal(localRect.topLeft);
    final Offset bottomRight = paragraph.localToGlobal(localRect.bottomRight);
    return Rect.fromLTRB(
      topLeft.dx,
      topLeft.dy,
      bottomRight.dx,
      bottomRight.dy,
    );
  }

  @override
  ({RenderBox box, Rect rect})? anchorRectFor(String normalizedOrRawSlug) {
    final String normalizedQuery = normalizeMarkdownAnchorKey(
      normalizedOrRawSlug,
      resolveHtml: widget.resolveHtml,
    );
    if (normalizedQuery.isEmpty) {
      return null;
    }
    final List<InlineRunControl> controls = widget.tables.controls;
    InlineRunControl? matched;
    for (int i = 0; i < controls.length && matched == null; i++) {
      final InlineRunControl control = controls[i];
      for (final String slug in control.anchorSlugs) {
        if (slug == normalizedOrRawSlug ||
            normalizeMarkdownAnchorKey(slug, resolveHtml: widget.resolveHtml) ==
                normalizedQuery) {
          matched = control;
          break;
        }
      }
    }
    if (matched == null) {
      return null;
    }
    final RenderParagraph? paragraph = _findParagraph();
    if (paragraph == null || !paragraph.attached || !paragraph.hasSize) {
      return null;
    }
    final Rect localRect;
    if (matched.end > matched.start) {
      final List<ui.TextBox> boxes = paragraph.getBoxesForSelection(
        TextSelection(baseOffset: matched.start, extentOffset: matched.end),
      );
      if (boxes.isNotEmpty) {
        Rect union = boxes.first.toRect();
        for (int i = 1; i < boxes.length; i++) {
          union = union.expandToInclude(boxes[i].toRect());
        }
        localRect = union;
      } else {
        localRect = _caretRectFor(paragraph, matched.start);
      }
    } else {
      localRect = _caretRectFor(paragraph, matched.start);
    }
    return (box: paragraph, rect: localRect);
  }

  @override
  bool isFocused(String controlId) =>
      _focusEntries[controlId]?.node.hasPrimaryFocus ?? false;

  @override
  void requestFocus(String controlId) {
    _focusEntries[controlId]?.node.requestFocus();
  }

  /// Returns the innermost abbreviation control with a tooltip whose range
  /// holds the glyph drawn at [globalPosition], or `null` when the point is
  /// on no glyph or on a glyph outside every abbreviation.
  InlineRunControl? _abbrAtGlobalPosition(Offset globalPosition) {
    final RenderParagraph? paragraph = _findParagraph();
    if (paragraph == null ||
        !paragraph.attached ||
        !paragraph.hasSize ||
        paragraph.debugNeedsLayout) {
      return null;
    }
    if (paragraph case final InlineRunHitSource source) {
      final int? offset = source.glyphOffsetAt(
        paragraph.globalToLocal(globalPosition),
      );
      if (offset == null) {
        return null;
      }
      final List<InlineRunControl> controls = widget.tables.controls;
      final int limit = math.min(controls.length, maxControlsPerParagraph);
      InlineRunControl? innermost;
      for (int i = 0; i < limit; i++) {
        final InlineRunControl control = controls[i];
        if (!_isTooltipAbbr(control) ||
            offset < control.start ||
            offset >= control.end) {
          continue;
        }
        if (innermost == null ||
            control.end - control.start <= innermost.end - innermost.start) {
          innermost = control;
        }
      }
      return innermost;
    }
    return null;
  }

  /// Returns the union of [control]'s drawn line boxes in the paragraph's
  /// coordinates, with the paragraph, or `null` before a layout.
  ({RenderBox box, Rect rect})? _drawnRangeOf(InlineRunControl control) {
    final RenderParagraph? paragraph = _findParagraph();
    if (paragraph == null || !paragraph.attached || !paragraph.hasSize) {
      return null;
    }
    final List<ui.TextBox> boxes = paragraph.getBoxesForSelection(
      TextSelection(baseOffset: control.start, extentOffset: control.end),
    );
    if (boxes.isEmpty) {
      return null;
    }
    Rect union = boxes.first.toRect();
    for (int i = 1; i < boxes.length; i++) {
      union = union.expandToInclude(boxes[i].toRect());
    }
    return (box: paragraph, rect: union);
  }

  @override
  Widget build(BuildContext context) {
    _reparentFocusNodes();
    final Widget paragraph = widget.builder(context, _focusedControlId, this);
    if (!widget.tables.hasAbbrControl || Overlay.maybeOf(context) == null) {
      return paragraph;
    }
    return _AbbrTooltipLayer(
      controls: widget.tables.controls,
      abbrAt: _abbrAtGlobalPosition,
      drawnRangeOf: _drawnRangeOf,
      backgroundColor: widget.tooltipBackgroundColor,
      textStyle: widget.tooltipTextStyle,
      child: paragraph,
    );
  }
}

/// Gap between an abbreviation's drawn range and its tooltip when
/// [TooltipThemeData.verticalOffset] is unset.
const double _abbrTooltipGap = 4.0;

/// The pointer kinds the abbreviation long press is offered: those that
/// cannot hover. A mouse or trackpad shows the title on hover, so its press,
/// however long, stays a click on an enclosing link or the start of a
/// selection.
const Set<PointerDeviceKind> _abbrLongPressDevices = <PointerDeviceKind>{
  PointerDeviceKind.touch,
  PointerDeviceKind.stylus,
  PointerDeviceKind.invertedStylus,
  PointerDeviceKind.unknown,
};

/// The hover region, long-press recognizer and [OverlayPortal] that show an
/// abbreviation's title, mounted by [InlineControlScope] only around a
/// paragraph holding an abbreviation.
///
/// The region's cursor defers, so text and link cursors pass through, and the
/// long-press recognizer is offered only touch and stylus pointers that go
/// down on an abbreviation, so a short tap or any mouse press still reaches
/// an enclosing link and a long press elsewhere still reaches text
/// selection.
///
/// The tooltip is placed during layout, after the paragraph has laid out, so
/// an edit or a reflow while it shows moves it with its range.
final class _AbbrTooltipLayer extends StatefulWidget {
  const _AbbrTooltipLayer({
    required this.controls,
    required this.abbrAt,
    required this.drawnRangeOf,
    required this.backgroundColor,
    required this.textStyle,
    required this.child,
  });

  final List<InlineRunControl> controls;
  final InlineRunControl? Function(Offset globalPosition) abbrAt;
  final ({RenderBox box, Rect rect})? Function(InlineRunControl control)
  drawnRangeOf;
  final Color backgroundColor;
  final TextStyle textStyle;
  final Widget child;

  @override
  State<_AbbrTooltipLayer> createState() => _AbbrTooltipLayerState();
}

final class _AbbrTooltipLayerState extends State<_AbbrTooltipLayer> {
  final OverlayPortalController _portal = OverlayPortalController(
    debugLabel: 'abbreviation tooltip',
  );
  late final LongPressGestureRecognizer _longPress;
  InlineRunControl? _shown;
  bool _dismissRouteAdded = false;
  ScrollPosition? _scrollPosition;

  @override
  void initState() {
    super.initState();
    assert(() {
      debugInlineTooltipRegionCount++;
      debugInlineTooltipLongPressCount++;
      return true;
    }());
    _longPress = LongPressGestureRecognizer(
      debugOwner: this,
      supportedDevices: _abbrLongPressDevices,
    )..onLongPressStart = _handleLongPressStart;
  }

  @override
  void didUpdateWidget(covariant _AbbrTooltipLayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    final InlineRunControl? shown = _shown;
    if (shown == null || identical(oldWidget.controls, widget.controls)) {
      return;
    }
    InlineRunControl? current;
    for (final InlineRunControl control in widget.controls) {
      if (control.id == shown.id) {
        current = control;
        break;
      }
    }
    if (current != null && _isTooltipAbbr(current)) {
      _shown = current;
      return;
    }
    _shown = null;
    _stopDismissing();
    SchedulerBinding.instance.addPostFrameCallback((Duration _) {
      if (mounted && _shown == null && _portal.isShowing) {
        _portal.hide();
      }
    });
  }

  @override
  void dispose() {
    _stopDismissing();
    _longPress.dispose();
    super.dispose();
  }

  void _show(InlineRunControl control) {
    if (_shown == control && _portal.isShowing) {
      return;
    }
    setState(() => _shown = control);
    _portal.show();
    final ScrollPosition? position = Scrollable.maybeOf(context)?.position;
    if (!identical(position, _scrollPosition)) {
      _scrollPosition?.removeListener(_handleScroll);
      _scrollPosition = position?..addListener(_handleScroll);
    }
  }

  /// Hides the tooltip when its range scrolls, after the frame when the
  /// scroll happens during layout.
  void _handleScroll() {
    final SchedulerBinding scheduler = SchedulerBinding.instance;
    if (scheduler.schedulerPhase == SchedulerPhase.persistentCallbacks) {
      scheduler.addPostFrameCallback((Duration _) {
        if (mounted) {
          _hide();
        }
      });
      return;
    }
    _hide();
  }

  void _hide() {
    _stopDismissing();
    if (_shown != null) {
      setState(() => _shown = null);
    }
    if (_portal.isShowing) {
      _portal.hide();
    }
  }

  void _stopDismissing() {
    if (_dismissRouteAdded) {
      GestureBinding.instance.pointerRouter.removeGlobalRoute(
        _handleGlobalPointer,
      );
      _dismissRouteAdded = false;
    }
    _scrollPosition?.removeListener(_handleScroll);
    _scrollPosition = null;
  }

  void _showAt(Offset globalPosition) {
    final InlineRunControl? control = widget.abbrAt(globalPosition);
    if (control == null) {
      _hide();
    } else {
      _show(control);
    }
  }

  void _handleEnter(PointerEnterEvent event) => _showAt(event.position);

  void _handleHover(PointerHoverEvent event) => _showAt(event.position);

  void _handleExit(PointerExitEvent event) => _hide();

  void _handlePointerDown(PointerDownEvent event) {
    if (widget.abbrAt(event.position) != null) {
      _longPress.addPointer(event);
    }
  }

  void _handleLongPressStart(LongPressStartDetails details) {
    final InlineRunControl? control = widget.abbrAt(details.globalPosition);
    if (control == null) {
      return;
    }
    _show(control);
    if (!_dismissRouteAdded) {
      GestureBinding.instance.pointerRouter.addGlobalRoute(
        _handleGlobalPointer,
      );
      _dismissRouteAdded = true;
    }
  }

  void _handleGlobalPointer(PointerEvent event) {
    if (event is PointerDownEvent) {
      _hide();
    }
  }

  Widget _buildTooltip(
    BuildContext overlayContext,
    OverlayChildLayoutInfo layout,
  ) {
    final InlineRunControl? control = _shown;
    final String? message = control?.tooltip;
    if (control == null || message == null || message.isEmpty) {
      return const SizedBox.shrink();
    }
    final ({RenderBox box, Rect rect})? range = widget.drawnRangeOf(control);
    final RenderObject? portalBox = context.findRenderObject();
    if (range == null || portalBox == null || !range.box.attached) {
      return const SizedBox.shrink();
    }
    // The portal's child has laid out by now: map the range into the
    // portal, then through the portal's paint transform into the overlay.
    final Rect target = MatrixUtils.transformRect(
      layout.childPaintTransform.multiplied(
        range.box.getTransformTo(portalBox),
      ),
      range.rect,
    );
    final TooltipThemeData theme = TooltipTheme.of(context);
    final Decoration decoration =
        theme.decoration ??
        BoxDecoration(
          color: widget.backgroundColor,
          borderRadius: const BorderRadius.all(Radius.circular(4.0)),
        );
    final EdgeInsetsGeometry padding =
        theme.padding ??
        const EdgeInsets.symmetric(horizontal: 8.0, vertical: 4.0);
    final TextStyle textStyle = widget.textStyle.merge(theme.textStyle);
    return IgnorePointer(
      child: ExcludeSemantics(
        child: CustomSingleChildLayout(
          delegate: _AbbrTooltipPositionDelegate(
            target: target,
            verticalOffset:
                theme.verticalOffset ?? target.height / 2.0 + _abbrTooltipGap,
            preferBelow: theme.preferBelow ?? true,
          ),
          child: Padding(
            padding: theme.margin ?? EdgeInsets.zero,
            child: ConstrainedBox(
              constraints: theme.constraints ?? const BoxConstraints(),
              child: DecoratedBox(
                decoration: decoration,
                child: Padding(
                  padding: padding,
                  child: Center(
                    widthFactor: 1.0,
                    heightFactor: 1.0,
                    child: DefaultTextStyle(
                      style: textStyle,
                      textAlign: theme.textAlign ?? TextAlign.start,
                      child: Text(message),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return OverlayPortal.overlayChildLayoutBuilder(
      controller: _portal,
      overlayChildBuilder: _buildTooltip,
      child: MouseRegion(
        onEnter: _handleEnter,
        onHover: _handleHover,
        onExit: _handleExit,
        child: Listener(
          behavior: HitTestBehavior.deferToChild,
          onPointerDown: _handlePointerDown,
          child: widget.child,
        ),
      ),
    );
  }
}

/// Places the abbreviation tooltip under its range, or above it when it does
/// not fit below, centred on the range and kept inside the overlay.
final class _AbbrTooltipPositionDelegate extends SingleChildLayoutDelegate {
  const _AbbrTooltipPositionDelegate({
    required this.target,
    required this.verticalOffset,
    required this.preferBelow,
  });

  final Rect target;
  final double verticalOffset;
  final bool preferBelow;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      constraints.loosen();

  @override
  Offset getPositionForChild(Size size, Size childSize) => positionDependentBox(
    size: size,
    childSize: childSize,
    target: target.center,
    verticalOffset: verticalOffset,
    preferBelow: preferBelow,
  );

  @override
  bool shouldRelayout(_AbbrTooltipPositionDelegate oldDelegate) =>
      target != oldDelegate.target ||
      verticalOffset != oldDelegate.verticalOffset ||
      preferBelow != oldDelegate.preferBelow;
}

final class _PositionedSemanticsSlice {
  const _PositionedSemanticsSlice({
    required this.start,
    required this.end,
    required this.info,
  });

  final int start;
  final int end;
  final InlineSpanSemanticsInformation info;
}

final class _InlineSemanticsCursor {
  _InlineSemanticsCursor({
    required this.childList,
    required this.firstChild,
    required this.childAfter,
    required this.initialDirection,
    required this.cache,
    required this.showOnScreenRect,
    required this.overCapRanges,
  }) : currentChild = firstChild,
       currentDirection = initialDirection;

  final List<SemanticsNode> childList;
  final RenderBox? firstChild;
  final RenderBox? Function(RenderBox child) childAfter;
  final TextDirection initialDirection;
  final Map<Key, SemanticsNode>? cache;
  final void Function(Rect rect) showOnScreenRect;
  final List<(int start, int end)> overCapRanges;

  final Map<Key, SemanticsNode> newChildCache = <Key, SemanticsNode>{};
  RenderBox? currentChild;
  int childIndex = 0;
  int placeholderIndex = 0;
  int nextPieceKey = 0;
  double ordinal = 0.0;
  TextDirection currentDirection;

  bool isInOverCapControl(int start, int end) {
    for (int i = 0; i < overCapRanges.length; i++) {
      final (int capStart, int capEnd) = overCapRanges[i];
      if (start >= capStart && end <= capEnd) {
        return true;
      }
    }
    return false;
  }

  SemanticsNode acquireNode(Key key) {
    final SemanticsNode? cached = cache?.remove(key);
    if (cached != null) {
      return cached;
    }
    late final SemanticsNode created;
    created = SemanticsNode(
      key: key,
      showOnScreen: () => showOnScreenRect(created.rect),
    );
    return created;
  }

  List<SemanticsNode> consumePlaceholder() {
    final PlaceholderSpanIndexSemanticsTag tag =
        PlaceholderSpanIndexSemanticsTag(placeholderIndex);
    final RenderBox? box = currentChild;
    final bool childVisible =
        box == null || (box.parentData! as TextParentData).offset != null;
    final List<SemanticsNode> consumed = <SemanticsNode>[];
    while (childIndex < childList.length &&
        childList[childIndex].isTagged(tag)) {
      if (childVisible) {
        consumed.add(childList[childIndex]);
      }
      childIndex += 1;
    }
    if (box != null) {
      currentChild = childAfter(box);
    }
    placeholderIndex += 1;
    return consumed;
  }
}

List<ui.StringAttribute> _sliceStringAttributes(
  List<ui.StringAttribute> attributes,
  int sliceStart,
  int sliceEnd,
) {
  if (attributes.isEmpty) {
    return const <ui.StringAttribute>[];
  }
  final List<ui.StringAttribute> result = <ui.StringAttribute>[];
  for (int i = 0; i < attributes.length; i++) {
    final ui.StringAttribute attr = attributes[i];
    final int s = math.max(attr.range.start, sliceStart);
    final int e = math.min(attr.range.end, sliceEnd);
    if (s < e) {
      result.add(
        attr.copy(
          range: TextRange(start: s - sliceStart, end: e - sliceStart),
        ),
      );
    }
  }
  return result;
}

Rect _semanticsRectFromBoxes(
  List<ui.TextBox> boxes, {
  required double maxWidth,
  required double maxHeight,
}) {
  Rect rect = boxes.first.toRect();
  for (int i = 1; i < boxes.length; i++) {
    rect = rect.expandToInclude(boxes[i].toRect());
  }
  final double left = rect.left.isFinite ? math.max(0.0, rect.left) : 0.0;
  final double top = rect.top.isFinite ? math.max(0.0, rect.top) : 0.0;
  final double width = rect.width.isFinite
      ? math.min(math.max(0.0, rect.width), maxWidth)
      : (maxWidth.isFinite ? maxWidth : 0.0);
  final double height = rect.height.isFinite
      ? math.min(math.max(0.0, rect.height), maxHeight)
      : (maxHeight.isFinite ? maxHeight : 0.0);
  final Rect clamped = Rect.fromLTWH(left, top, width, height);
  return Rect.fromLTRB(
    clamped.left.floorToDouble() - 4.0,
    clamped.top.floorToDouble() - 4.0,
    clamped.right.ceilToDouble() + 4.0,
    clamped.bottom.ceilToDouble() + 4.0,
  );
}

void _applyHiddenFromPaintClip(
  SemanticsNode parentNode,
  SemanticsConfiguration configuration,
  Rect currentRect,
) {
  final Rect? parentClip = parentNode.parentPaintClipRect;
  if (parentClip != null) {
    final Rect paintRect = parentClip.intersect(currentRect);
    configuration.isHidden = paintRect.isEmpty && !currentRect.isEmpty;
  }
}

void _applyRecognizerToConfiguration(
  SemanticsConfiguration configuration,
  Object? recognizer,
) {
  switch (recognizer) {
    case TapGestureRecognizer(onTap: final VoidCallback? handler):
    case DoubleTapGestureRecognizer(onDoubleTap: final VoidCallback? handler):
      if (handler != null) {
        configuration.onTap = handler;
        configuration.isLink = true;
      }
    case LongPressGestureRecognizer(
      onLongPress: final VoidCallback? onLongPress,
    ):
      if (onLongPress != null) {
        configuration.onLongPress = onLongPress;
      }
    case null:
      break;
    default:
      assert(false, '${recognizer.runtimeType} is not supported.');
  }
}

void _applyFocusToConfiguration(
  SemanticsConfiguration configuration,
  InlineRunControl control,
  InlineControlFocusState? focusState,
) {
  if (!control.isFocusable) {
    return;
  }
  configuration.isFocused = focusState?.isFocused(control.id) ?? false;
  if (focusState != null) {
    configuration.onDidGainAccessibilityFocus = () =>
        focusState.requestFocus(control.id);
    if (defaultTargetPlatform != TargetPlatform.iOS) {
      configuration.onFocus = () => focusState.requestFocus(control.id);
    }
  }
}

/// Assembles child [SemanticsNode]s for a paragraph backed by [layout],
/// partitioning `span.getSemanticsInformation()` in UTF-16 layout coordinates
/// at active [InlineRunControl], gesture-recognizer, and `WidgetSpan`
/// placeholder boundaries.
///
/// Returns the updated cache map keyed by control ID (`ValueKey<String>`) and
/// piece index (`ValueKey<int>`) so `SemanticsNode.id` remains stable across
/// focus and repaint updates.
Map<Key, SemanticsNode> assembleInlineSemantics({
  required MarkdownTextLayout layout,
  required InlineSpan span,
  required InlineRunTables tables,
  required InlineControlFocusState? focusState,
  required SemanticsNode node,
  required SemanticsConfiguration config,
  required Iterable<SemanticsNode> children,
  required Map<Key, SemanticsNode>? cache,
  required double maxWidth,
  required double maxHeight,
  required RenderBox? firstChild,
  required RenderBox? Function(RenderBox child) childAfter,
  required List<ui.TextBox> Function(int start, int end) boxesForRange,
  required void Function(Rect rect) showOnScreenRect,
}) {
  final List<InlineSpanSemanticsInformation> rawInfos = span
      .getSemanticsInformation();
  final List<SemanticsNode> childList = children.toList(growable: false);
  if (rawInfos.isEmpty) {
    node.updateWith(
      config: config,
      childrenInInversePaintOrder: const <SemanticsNode>[],
    );
    return <Key, SemanticsNode>{};
  }

  final List<InlineRunControl> allControls = tables.controls;
  final int cap = math.min(allControls.length, maxControlsPerParagraph);
  final List<InlineRunControl> activeControls = <InlineRunControl>[];
  final List<(int start, int end)> overCapRanges = <(int start, int end)>[];
  final Set<int> splitBoundaries = <int>{};

  for (int i = 0; i < allControls.length; i++) {
    final InlineRunControl control = allControls[i];
    if (control.kind == InlineControlKind.anchor ||
        control.end <= control.start) {
      continue;
    }
    if (i < cap) {
      activeControls.add(control);
      splitBoundaries
        ..add(control.start)
        ..add(control.end);
    } else {
      overCapRanges.add((control.start, control.end));
    }
  }

  final List<int> sortedBoundaries = splitBoundaries.toList()..sort();

  // Walk raw semantics info advancing a UTF-16 layout cursor strictly by
  // info.text.length (never info.semanticsLabel.length). Entries with an
  // explicit semanticsLabel or isPlaceholder are kept whole.
  final List<_PositionedSemanticsSlice> slices = <_PositionedSemanticsSlice>[];
  int layoutCursor = 0;
  for (int i = 0; i < rawInfos.length; i++) {
    final InlineSpanSemanticsInformation info = rawInfos[i];
    final int infoStart = layoutCursor;
    final int infoLen = info.text.length;
    final int infoEnd = infoStart + infoLen;
    layoutCursor = infoEnd;

    if (info.isPlaceholder || info.semanticsLabel != null || infoLen == 0) {
      slices.add(
        _PositionedSemanticsSlice(start: infoStart, end: infoEnd, info: info),
      );
      continue;
    }

    int segStart = infoStart;
    for (int b = 0; b < sortedBoundaries.length; b++) {
      final int boundary = sortedBoundaries[b];
      if (boundary <= segStart) {
        continue;
      }
      if (boundary >= infoEnd) {
        break;
      }
      final int localStart = segStart - infoStart;
      final int localEnd = boundary - infoStart;
      slices.add(
        _PositionedSemanticsSlice(
          start: segStart,
          end: boundary,
          info: InlineSpanSemanticsInformation(
            info.text.substring(localStart, localEnd),
            semanticsIdentifier: info.semanticsIdentifier,
            stringAttributes: _sliceStringAttributes(
              info.stringAttributes,
              localStart,
              localEnd,
            ),
            recognizer: info.recognizer,
          ),
        ),
      );
      segStart = boundary;
    }
    if (segStart == infoStart) {
      slices.add(
        _PositionedSemanticsSlice(start: infoStart, end: infoEnd, info: info),
      );
    } else if (segStart < infoEnd) {
      final int localStart = segStart - infoStart;
      slices.add(
        _PositionedSemanticsSlice(
          start: segStart,
          end: infoEnd,
          info: InlineSpanSemanticsInformation(
            info.text.substring(localStart),
            semanticsIdentifier: info.semanticsIdentifier,
            stringAttributes: _sliceStringAttributes(
              info.stringAttributes,
              localStart,
              infoLen,
            ),
            recognizer: info.recognizer,
          ),
        ),
      );
    }
  }

  // Partition activeControls into top-level controls (those not strictly
  // contained within an earlier enclosing control).
  final List<InlineRunControl> topControls = <InlineRunControl>[];
  for (int i = 0; i < activeControls.length; i++) {
    final InlineRunControl candidate = activeControls[i];
    bool nested = false;
    for (int j = 0; j < topControls.length; j++) {
      final InlineRunControl outer = topControls[j];
      if (candidate.start >= outer.start && candidate.end <= outer.end) {
        nested = true;
        break;
      }
    }
    if (!nested) {
      topControls.add(candidate);
    }
  }

  final _InlineSemanticsCursor cursor = _InlineSemanticsCursor(
    childList: childList,
    firstChild: firstChild,
    childAfter: childAfter,
    initialDirection: layout.textDirection,
    cache: cache,
    showOnScreenRect: showOnScreenRect,
    overCapRanges: overCapRanges,
  );

  List<SemanticsNode> buildSegment({
    required List<_PositionedSemanticsSlice> segmentSlices,
    required List<InlineRunControl> segmentControls,
    required SemanticsNode parentNode,
  }) {
    final List<SemanticsNode> out = <SemanticsNode>[];

    int? plainStart;
    int plainEnd = 0;
    final StringBuffer plainLabel = StringBuffer();
    final List<ui.StringAttribute> plainAttributes = <ui.StringAttribute>[];

    void flushPlain() {
      final int? start = plainStart;
      if (start == null) {
        return;
      }
      final int end = plainEnd;
      final String label = plainLabel.toString();
      final List<ui.StringAttribute> attributes = plainAttributes.isEmpty
          ? const <ui.StringAttribute>[]
          : List<ui.StringAttribute>.of(plainAttributes);
      plainStart = null;
      plainEnd = 0;
      plainLabel.clear();
      plainAttributes.clear();
      if (end <= start) {
        return;
      }
      final TextDirection initialDirection = cursor.currentDirection;
      final List<ui.TextBox> rects = boxesForRange(start, end);
      if (rects.isEmpty) {
        return;
      }
      for (int r = 0; r < rects.length; r++) {
        cursor.currentDirection = rects[r].direction;
      }
      final Rect currentRect = _semanticsRectFromBoxes(
        rects,
        maxWidth: maxWidth,
        maxHeight: maxHeight,
      );
      final SemanticsConfiguration configuration = SemanticsConfiguration()
        ..sortKey = OrdinalSortKey(cursor.ordinal++)
        ..textDirection = initialDirection
        ..attributedLabel = AttributedString(label, attributes: attributes);
      _applyHiddenFromPaintClip(parentNode, configuration, currentRect);
      final Key pieceKey = ValueKey<int>(cursor.nextPieceKey++);
      final SemanticsNode childNode = cursor.acquireNode(pieceKey)
        ..updateWith(config: configuration)
        ..rect = currentRect;
      cursor.newChildCache[pieceKey] = childNode;
      out.add(childNode);
    }

    void appendPlain(_PositionedSemanticsSlice slice) {
      plainStart ??= slice.start;
      plainEnd = slice.end;
      final String effectiveLabel =
          slice.info.semanticsLabel ?? slice.info.text;
      final int baseOffset = plainLabel.length;
      for (final ui.StringAttribute attr in slice.info.stringAttributes) {
        plainAttributes.add(
          attr.copy(
            range: TextRange(
              start: attr.range.start + baseOffset,
              end: attr.range.end + baseOffset,
            ),
          ),
        );
      }
      plainLabel.write(effectiveLabel);
    }

    int controlCursor = 0;
    int sliceIndex = 0;

    while (sliceIndex < segmentSlices.length) {
      final _PositionedSemanticsSlice slice = segmentSlices[sliceIndex];
      while (controlCursor < segmentControls.length &&
          segmentControls[controlCursor].end <= slice.start) {
        controlCursor++;
      }

      if (controlCursor < segmentControls.length &&
          slice.end > slice.start &&
          slice.start >= segmentControls[controlCursor].start &&
          slice.start < segmentControls[controlCursor].end &&
          slice.end <= segmentControls[controlCursor].end) {
        flushPlain();
        final InlineRunControl control = segmentControls[controlCursor++];
        final List<_PositionedSemanticsSlice> controlSlices =
            <_PositionedSemanticsSlice>[];
        while (sliceIndex < segmentSlices.length &&
            segmentSlices[sliceIndex].end > segmentSlices[sliceIndex].start &&
            segmentSlices[sliceIndex].start >= control.start &&
            segmentSlices[sliceIndex].start < control.end &&
            segmentSlices[sliceIndex].end <= control.end) {
          controlSlices.add(segmentSlices[sliceIndex]);
          sliceIndex++;
        }

        switch (control.kind) {
          case InlineControlKind.anchor:
            break;
          case InlineControlKind.footnoteRef:
          case InlineControlKind.backLink:
            final StringBuffer fallbackLabel = StringBuffer();
            for (final _PositionedSemanticsSlice cs in controlSlices) {
              if (cs.info.isPlaceholder) {
                cursor.consumePlaceholder();
              } else {
                fallbackLabel.write(cs.info.semanticsLabel ?? cs.info.text);
              }
            }
            final TextDirection initialDirection = cursor.currentDirection;
            final List<ui.TextBox> rects = boxesForRange(
              control.start,
              control.end,
            );
            if (rects.isEmpty) {
              break;
            }
            for (int r = 0; r < rects.length; r++) {
              cursor.currentDirection = rects[r].direction;
            }
            final Rect currentRect = _semanticsRectFromBoxes(
              rects,
              maxWidth: maxWidth,
              maxHeight: maxHeight,
            );
            final SemanticsConfiguration configuration =
                SemanticsConfiguration()
                  ..sortKey = OrdinalSortKey(cursor.ordinal++)
                  ..textDirection = initialDirection
                  ..label = control.semanticsLabel ?? fallbackLabel.toString()
                  ..isLink = true;
            final VoidCallback? onActivate = control.onActivate;
            if (onActivate != null) {
              configuration.onTap = onActivate;
            }
            _applyFocusToConfiguration(configuration, control, focusState);
            _applyHiddenFromPaintClip(parentNode, configuration, currentRect);
            final Key nodeKey = ValueKey<String>(control.id);
            final SemanticsNode controlNode = cursor.acquireNode(nodeKey)
              ..updateWith(config: configuration)
              ..rect = currentRect;
            cursor.newChildCache[nodeKey] = controlNode;
            out.add(controlNode);
          case InlineControlKind.abbr:
            final StringBuffer labelBuf = StringBuffer();
            final List<ui.StringAttribute> attrs = <ui.StringAttribute>[];
            Object? recognizer;
            final List<SemanticsNode> embeddedPlaceholders = <SemanticsNode>[];
            for (final _PositionedSemanticsSlice cs in controlSlices) {
              if (cs.info.isPlaceholder) {
                embeddedPlaceholders.addAll(cursor.consumePlaceholder());
                continue;
              }
              recognizer ??= cs.info.recognizer;
              final String effectiveLabel =
                  cs.info.semanticsLabel ?? cs.info.text;
              final int baseOffset = labelBuf.length;
              for (final ui.StringAttribute attr in cs.info.stringAttributes) {
                attrs.add(
                  attr.copy(
                    range: TextRange(
                      start: attr.range.start + baseOffset,
                      end: attr.range.end + baseOffset,
                    ),
                  ),
                );
              }
              labelBuf.write(effectiveLabel);
            }
            final TextDirection initialDirection = cursor.currentDirection;
            final List<ui.TextBox> rects = boxesForRange(
              control.start,
              control.end,
            );
            if (rects.isEmpty) {
              out.addAll(embeddedPlaceholders);
              break;
            }
            for (int r = 0; r < rects.length; r++) {
              cursor.currentDirection = rects[r].direction;
            }
            final Rect currentRect = _semanticsRectFromBoxes(
              rects,
              maxWidth: maxWidth,
              maxHeight: maxHeight,
            );
            final SemanticsConfiguration configuration =
                SemanticsConfiguration()
                  ..sortKey = OrdinalSortKey(cursor.ordinal++)
                  ..textDirection = initialDirection
                  ..attributedLabel = AttributedString(
                    control.semanticsLabel ?? labelBuf.toString(),
                    attributes: control.semanticsLabel == null
                        ? attrs
                        : const <ui.StringAttribute>[],
                  );
            final String? tip = control.tooltip;
            if (tip != null && tip.isNotEmpty) {
              configuration.tooltip = tip;
            }
            _applyRecognizerToConfiguration(configuration, recognizer);
            _applyHiddenFromPaintClip(parentNode, configuration, currentRect);
            final Key nodeKey = ValueKey<String>(control.id);
            final SemanticsNode abbrNode = cursor.acquireNode(nodeKey)
              ..rect = currentRect;
            if (embeddedPlaceholders.isEmpty) {
              abbrNode.updateWith(config: configuration);
            } else {
              configuration.explicitChildNodes = true;
              abbrNode.updateWith(
                config: configuration,
                childrenInInversePaintOrder: embeddedPlaceholders,
              );
            }
            cursor.newChildCache[nodeKey] = abbrNode;
            out.add(abbrNode);
          case InlineControlKind.link:
            final double linkOrdinal = cursor.ordinal++;
            final TextDirection initialDirection = cursor.currentDirection;
            final List<InlineRunControl> nestedControls = <InlineRunControl>[
              for (final InlineRunControl candidate in activeControls)
                if (!identical(candidate, control) &&
                    candidate.start >= control.start &&
                    candidate.end <= control.end)
                  candidate,
            ];
            final Key nodeKey = ValueKey<String>(control.id);
            final SemanticsNode linkNode = cursor.acquireNode(nodeKey);
            final List<SemanticsNode> linkChildren = buildSegment(
              segmentSlices: controlSlices,
              segmentControls: nestedControls,
              parentNode: parentNode,
            );
            final List<ui.TextBox> rects = boxesForRange(
              control.start,
              control.end,
            );
            if (rects.isEmpty) {
              out.addAll(linkChildren);
              break;
            }
            for (int r = 0; r < rects.length; r++) {
              cursor.currentDirection = rects[r].direction;
            }
            final Rect currentRect = _semanticsRectFromBoxes(
              rects,
              maxWidth: maxWidth,
              maxHeight: maxHeight,
            );
            final bool hasPlaceholders = controlSlices.any(
              (_PositionedSemanticsSlice cs) => cs.info.isPlaceholder,
            );
            final bool includeChildren =
                hasPlaceholders || nestedControls.isNotEmpty;
            final StringBuffer combinedLabel = StringBuffer();
            for (final _PositionedSemanticsSlice cs in controlSlices) {
              if (!cs.info.isPlaceholder) {
                combinedLabel.write(cs.info.semanticsLabel ?? cs.info.text);
              }
            }
            final SemanticsConfiguration configuration =
                SemanticsConfiguration()
                  ..sortKey = OrdinalSortKey(linkOrdinal)
                  ..textDirection = initialDirection
                  ..label = control.semanticsLabel ?? combinedLabel.toString()
                  ..isLink = true
                  ..explicitChildNodes =
                      includeChildren && linkChildren.isNotEmpty;
            if (!configuration.explicitChildNodes) {
              for (final SemanticsNode unused in linkChildren) {
                if (unused.key != null) {
                  cursor.newChildCache.remove(unused.key);
                }
              }
            }
            final VoidCallback? onActivate = control.onActivate;
            if (onActivate != null) {
              configuration.onTap = onActivate;
            }
            _applyFocusToConfiguration(configuration, control, focusState);
            _applyHiddenFromPaintClip(parentNode, configuration, currentRect);
            linkNode
              ..rect = currentRect
              ..updateWith(
                config: configuration,
                childrenInInversePaintOrder: configuration.explicitChildNodes
                    ? linkChildren
                    : null,
              );
            cursor.newChildCache[nodeKey] = linkNode;
            out.add(linkNode);
        }
        continue;
      }

      sliceIndex++;
      if (slice.info.isPlaceholder) {
        flushPlain();
        out.addAll(cursor.consumePlaceholder());
        continue;
      }
      final bool suppressOwnNode = cursor.isInOverCapControl(
        slice.start,
        slice.end,
      );
      if (!suppressOwnNode && slice.info.requiresOwnNode) {
        flushPlain();
        if (slice.end <= slice.start) {
          continue;
        }
        final TextDirection initialDirection = cursor.currentDirection;
        final List<ui.TextBox> rects = boxesForRange(slice.start, slice.end);
        if (rects.isEmpty) {
          continue;
        }
        for (int r = 0; r < rects.length; r++) {
          cursor.currentDirection = rects[r].direction;
        }
        final Rect currentRect = _semanticsRectFromBoxes(
          rects,
          maxWidth: maxWidth,
          maxHeight: maxHeight,
        );
        final SemanticsConfiguration configuration = SemanticsConfiguration()
          ..sortKey = OrdinalSortKey(cursor.ordinal++)
          ..textDirection = initialDirection
          ..identifier = slice.info.semanticsIdentifier ?? ''
          ..attributedLabel = AttributedString(
            slice.info.semanticsLabel ?? slice.info.text,
            attributes: slice.info.stringAttributes,
          );
        _applyRecognizerToConfiguration(configuration, slice.info.recognizer);
        _applyHiddenFromPaintClip(parentNode, configuration, currentRect);
        final Key pieceKey = ValueKey<int>(cursor.nextPieceKey++);
        final SemanticsNode childNode = cursor.acquireNode(pieceKey)
          ..updateWith(config: configuration)
          ..rect = currentRect;
        cursor.newChildCache[pieceKey] = childNode;
        out.add(childNode);
        continue;
      }
      appendPlain(slice);
    }

    flushPlain();
    return out;
  }

  final List<SemanticsNode> newChildren = buildSegment(
    segmentSlices: slices,
    segmentControls: topControls,
    parentNode: node,
  );
  assert(cursor.childIndex == childList.length);
  assert(cursor.currentChild == null);

  node.updateWith(config: config, childrenInInversePaintOrder: newChildren);
  return cursor.newChildCache;
}
