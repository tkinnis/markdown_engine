import 'dart:math' as math;
import 'dart:typed_data' show Int32List;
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
        BorderRadiusGeometry,
        BoxDecoration,
        Decoration,
        EdgeInsets,
        EdgeInsetsGeometry,
        MatrixUtils,
        PlaceholderSpan,
        Radius,
        TextAlign,
        TextSpan,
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
        RenderProxyBox,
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
        Builder,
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
        Positioned,
        Rect,
        ScrollPosition,
        Scrollable,
        Semantics,
        SingleChildLayoutDelegate,
        SingleChildRenderObjectWidget,
        Size,
        SizedBox,
        Stack,
        StackFit,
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
import 'flow_transparent.dart'
    show MarkdownFlowTransparent, MarkdownOverlayPortalContent;
import 'shifted_runs.dart' show ShiftedRun;
import 'text_layout.dart' show MarkdownTextLayout;
import 'theme.dart' show themeBorderAll;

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
/// [assembleInlineSemantics] rather than delegating to `RenderParagraph`:
/// when the run holds a control with a node of its own or a code unit the
/// engine inserted, which `RenderParagraph` would announce.
bool shouldAssembleInlineSemantics(InlineRunTables tables) =>
    debugForceAssembleInlineSemantics ||
    tables.hasSemanticControl ||
    tables.hasInsertedUnits;

/// Number of inline-control focus nodes allocated in assert-enabled builds
/// since the last [debugResetInlineControlFocusNodeCount] call.
@visibleForTesting
int debugInlineControlFocusNodeCount = 0;

/// Resets [debugInlineControlFocusNodeCount] to `0`.
@visibleForTesting
void debugResetInlineControlFocusNodeCount() {
  debugInlineControlFocusNodeCount = 0;
}

/// Number of string attributes inline semantics assembly copied onto a new
/// range in assert-enabled builds since the last
/// [debugResetInlineSemanticsAttributeCopyCount] call. An attribute whose
/// range a node's label keeps is reused, not copied.
@visibleForTesting
int debugInlineSemanticsAttributeCopyCount = 0;

/// Resets [debugInlineSemanticsAttributeCopyCount] to `0`.
@visibleForTesting
void debugResetInlineSemanticsAttributeCopyCount() {
  debugInlineSemanticsAttributeCopyCount = 0;
}

/// Number of title tooltip hover regions mounted in assert-enabled
/// builds since the last [debugResetInlineTooltipCounts] call.
@visibleForTesting
int debugInlineTooltipRegionCount = 0;

/// Number of title tooltip long-press recognizers created in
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

  /// A titled range with no action of its own: an inline abbreviation
  /// (`<abbr title="...">`), or a link with a title and no action.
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

  /// The title an [InlineControlKind.abbr] or [InlineControlKind.link]
  /// control shows as its tooltip, as a browser shows an element's `title`.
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
/// shifted runs, inline controls, engine-inserted code units and the tabs of
/// code text that take a tab stop.
@immutable
final class InlineRunTables {
  /// Creates an [InlineRunTables] carrier.
  const InlineRunTables({
    this.shiftedRuns = const <ShiftedRun>[],
    this.controls = const <InlineRunControl>[],
    this.insertedOffsets,
    this.codeTabOffsets,
    this.placeholderOffsets,
  });

  const InlineRunTables._(this.shiftedRuns, this.controls)
    : insertedOffsets = null,
      codeTabOffsets = null,
      placeholderOffsets = null;

  /// Shared empty carrier with no shifted runs, no inline controls, no
  /// inserted units, no code tabs and no placeholders.
  static const InlineRunTables empty = InlineRunTables._(
    <ShiftedRun>[],
    <InlineRunControl>[],
  );

  /// Disjoint vertically shifted runs sorted by ascending [ShiftedRun.start].
  final List<ShiftedRun> shiftedRuns;

  /// Inline controls recorded in layout order.
  final List<InlineRunControl> controls;

  /// The layout offsets of the code units the engine inserted into the run
  /// (each written by [InlineRunTablesBuilder.insertUnit]), strictly
  /// ascending, or `null` when nothing was inserted.
  ///
  /// The run's content text is its layout text with these code units
  /// removed; [contentOffsetOf] and [layoutOffsetOf] map between the two.
  final Int32List? insertedOffsets;

  /// The layout offsets of the tabs the run keeps in code text (a code span,
  /// or text in a raw `<code>` or `<tt>` the drawn text preserves), each of
  /// which a leaf that lays its own text out draws to the next tab stop of
  /// its line; ascending, or `null` when the run holds none.
  ///
  /// A tab is a content character, never an inserted unit, so rendered text,
  /// copy, find and semantics keep it.
  final Int32List? codeTabOffsets;

  /// The content offsets of the run's placeholders, one for each inline
  /// widget the run draws (each a `PlaceholderSpan`, one U+FFFC code unit),
  /// strictly ascending, or `null` when the run holds none or its tables were
  /// not resolved by [InlineRunTablesBuilder.resolve].
  ///
  /// This column is the one record of which code units of the run are
  /// placeholders: a U+FFFC the author typed is text the run holds, never a
  /// placeholder.
  final Int32List? placeholderOffsets;

  /// Whether both [shiftedRuns] and [controls] are empty.
  bool get isEmpty => shiftedRuns.isEmpty && controls.isEmpty;

  /// Whether either [shiftedRuns] or [controls] is non-empty.
  bool get isNotEmpty => !isEmpty;

  /// Whether the run holds a code unit the engine inserted.
  bool get hasInsertedUnits => insertedOffsets != null;

  /// Whether the run holds a tab in code text ([codeTabOffsets]).
  bool get hasCodeTabs => codeTabOffsets != null;

  /// Whether the run records a placeholder ([placeholderOffsets]).
  bool get hasPlaceholders => placeholderOffsets != null;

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

  /// Whether [controls] holds a non-empty entry that shows a tooltip (a
  /// titled [InlineControlKind.abbr] or [InlineControlKind.link] control)
  /// below [maxControlsPerParagraph], which is when [InlineControlScope]
  /// mounts its tooltip gestures.
  bool get hasTooltipControl {
    final int limit = math.min(controls.length, maxControlsPerParagraph);
    for (int i = 0; i < limit; i++) {
      if (_showsTooltip(controls[i])) {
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

  /// Returns whether [insertedOffsets] matches [other]'s [insertedOffsets].
  bool sameInserted(InlineRunTables other) =>
      identical(insertedOffsets, other.insertedOffsets) ||
      listEquals(insertedOffsets, other.insertedOffsets);

  /// Returns whether [codeTabOffsets] matches [other]'s [codeTabOffsets].
  bool sameCodeTabs(InlineRunTables other) =>
      identical(codeTabOffsets, other.codeTabOffsets) ||
      listEquals(codeTabOffsets, other.codeTabOffsets);

  /// Returns whether [placeholderOffsets] matches [other]'s
  /// [placeholderOffsets].
  bool samePlaceholders(InlineRunTables other) =>
      identical(placeholderOffsets, other.placeholderOffsets) ||
      listEquals(placeholderOffsets, other.placeholderOffsets);

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }
    return other is InlineRunTables &&
        sameShifts(other) &&
        sameControls(other) &&
        sameInserted(other) &&
        sameCodeTabs(other) &&
        samePlaceholders(other);
  }

  @override
  int get hashCode => Object.hash(
    Object.hashAll(shiftedRuns),
    Object.hashAll(controls),
    insertedOffsets == null ? null : Object.hashAll(insertedOffsets!),
    codeTabOffsets == null ? null : Object.hashAll(codeTabOffsets!),
    placeholderOffsets == null ? null : Object.hashAll(placeholderOffsets!),
  );
}

/// The content offset of layout offset [layout] in a run with tables [t]:
/// [layout] less the number of inserted code units before it.
int contentOffsetOf(InlineRunTables t, int layout) {
  final Int32List? inserted = t.insertedOffsets;
  if (inserted == null) {
    return layout;
  }
  return layout - _countBelow(inserted, layout);
}

/// The layout offset of content offset [content] in a run with tables [t].
///
/// Where inserted code units stand at that position, the offset lands before
/// them, or after them when [afterInserted] is true; a leaf converts the
/// start of a range with [afterInserted], so a range never starts on an
/// inserted unit.
int layoutOffsetOf(
  InlineRunTables t,
  int content, {
  bool afterInserted = false,
}) {
  final Int32List? inserted = t.insertedOffsets;
  if (inserted == null) {
    return content;
  }
  // The number k of inserted units before the result is the one with
  // inserted[k] - k > content (or, before them, >= content), the first unit
  // that stands past the position.
  int lo = 0;
  int hi = inserted.length;
  while (lo < hi) {
    final int mid = (lo + hi) >> 1;
    final int contentAt = inserted[mid] - mid;
    if (afterInserted ? contentAt <= content : contentAt < content) {
      lo = mid + 1;
    } else {
      hi = mid;
    }
  }
  return content + lo;
}

/// The content text of a run with tables [t] and layout text [layoutText]:
/// [layoutText] with every inserted code unit removed, or [layoutText]
/// itself when the run holds none.
String contentTextOf(InlineRunTables t, String layoutText) {
  final Int32List? inserted = t.insertedOffsets;
  if (inserted == null) {
    return layoutText;
  }
  final StringBuffer out = StringBuffer();
  int from = 0;
  for (int i = 0; i < inserted.length; i++) {
    final int at = inserted[i];
    if (at >= layoutText.length) {
      break;
    }
    out.write(layoutText.substring(from, at));
    from = at + 1;
  }
  if (from < layoutText.length) {
    out.write(layoutText.substring(from));
  }
  return out.toString();
}

/// The number of entries of [sorted] below [value].
int _countBelow(Int32List sorted, int value) {
  int lo = 0;
  int hi = sorted.length;
  while (lo < hi) {
    final int mid = (lo + hi) >> 1;
    if (sorted[mid] < value) {
      lo = mid + 1;
    } else {
      hi = mid;
    }
  }
  return lo;
}

/// Whether [codeUnit] is one the engine inserts into a run's layout text: an
/// isolate, override or pop control, a directional mark, or the inline-block
/// separator.
bool _isInsertableUnit(int codeUnit) => switch (codeUnit) {
  0x2066 || 0x2067 || 0x202D || 0x202E || 0x202C || 0x2069 => true,
  0x200E || 0x200F || 0x0020 => true,
  _ => false,
};

final class _PendingInlineControl {
  const _PendingInlineControl({
    required this.id,
    required this.key,
    required this.kind,
    this.onActivate,
    this.semanticsLabel,
    this.tooltip,
    this.anchorSlugs = const <String>[],
  });

  final String id;
  final String key;
  final InlineControlKind kind;
  final VoidCallback? onActivate;
  final String? semanticsLabel;
  final String? tooltip;
  final List<String> anchorSlugs;
}

/// Builds the [InlineRunTables] of one run while its spans are built: the
/// vertical shifts and inline controls recorded against the spans that hold
/// them, the code units the engine inserts, which only [insertUnit] writes,
/// the spans of code text that hold a tab ([recordCodeTabs]), and the run's
/// placeholders, which [resolve] finds in the finished span tree.
///
/// [resolve] walks the finished span tree once and turns each record into
/// layout offsets. The records are keyed by span identity and live only in
/// this builder, so nothing after [resolve] finds a span by identity.
final class InlineRunTablesBuilder {
  /// Vertical shift definitions keyed by container [InlineSpan] identity,
  /// resolved into disjoint UTF-16 [ShiftedRun] intervals by [resolve].
  Map<InlineSpan, ({double factor, double baseFontSize})>? _pendingShifts;

  /// Pending inline controls keyed by [InlineSpan] identity, resolved into
  /// UTF-16 [InlineRunControl] ranges by [resolve].
  Map<InlineSpan, List<_PendingInlineControl>>? _pendingControls;
  int _controlOrdinal = 0;

  /// The placeholders of the engine's held-back cards drawn as the outermost
  /// widget of a live link, by identity; [resolve] splits a link control
  /// around each one.
  Set<InlineSpan>? _heldBackCards;

  /// The spans [insertUnit] wrote, by identity; [resolve] records where each
  /// one stands.
  Set<InlineSpan>? _insertedUnits;

  /// The spans of code text whose text holds a tab, by identity; [resolve]
  /// records where each of their tabs stands.
  Set<InlineSpan>? _codeTabSpans;

  /// Marks [span], a span of code text (a code span's literal, or text a
  /// raw `<code>` or `<tt>` preserves) whose own text holds a tab, so
  /// [resolve] records the layout offset of each of its tabs in
  /// [InlineRunTables.codeTabOffsets].
  void recordCodeTabs(TextSpan span) {
    (_codeTabSpans ??= Set<InlineSpan>.identity()).add(span);
  }

  /// Associates a vertical shift `(factor, baseFontSize)` with [span] by
  /// object identity for resolution in [resolve].
  void recordShift(
    InlineSpan span, {
    required double factor,
    required double baseFontSize,
  }) {
    final Map<InlineSpan, ({double factor, double baseFontSize})> shifts =
        _pendingShifts ??=
            Map<InlineSpan, ({double factor, double baseFontSize})>.identity();
    shifts[span] = (factor: factor, baseFontSize: baseFontSize);
  }

  /// Whether any pending inline controls have been recorded on this builder.
  bool get hasPendingControls =>
      _pendingControls != null && _pendingControls!.isNotEmpty;

  /// Associates an inline control with [span] by object identity for
  /// resolution in [resolve].
  void recordControl(
    InlineSpan span, {
    required InlineControlKind kind,
    required String key,
    VoidCallback? onActivate,
    String? semanticsLabel,
    String? tooltip,
    List<String> anchorSlugs = const <String>[],
  }) {
    final String id = '${kind.name}:$key:${_controlOrdinal++}';
    final Map<InlineSpan, List<_PendingInlineControl>> controls =
        _pendingControls ??=
            Map<InlineSpan, List<_PendingInlineControl>>.identity();
    controls
        .putIfAbsent(span, () => <_PendingInlineControl>[])
        .add(
          _PendingInlineControl(
            id: id,
            key: key,
            kind: kind,
            onActivate: onActivate,
            semanticsLabel: semanticsLabel,
            tooltip: tooltip,
            anchorSlugs: anchorSlugs,
          ),
        );
  }

  /// Marks [card], the placeholder of the engine's held-back card that is
  /// the outermost widget of a live link, so [resolve] splits the link's
  /// control around it: the card keeps a Tab stop of its own between the
  /// link's pieces.
  void recordHeldBackCard(InlineSpan card) {
    (_heldBackCards ??= Set<InlineSpan>.identity()).add(card);
  }

  /// Returns a span of the one code unit [codeUnit], which the run's content
  /// does not hold, for the caller to place in the run; [resolve] records
  /// its layout offset in [InlineRunTables.insertedOffsets].
  ///
  /// [codeUnit] is an isolate, override or pop control, a directional mark,
  /// or the inline-block separator. The span takes [style] (`null` inherits
  /// the style around it) and carries no semantics label and no recognizer.
  /// Each call returns a new span.
  TextSpan insertUnit(int codeUnit, {TextStyle? style}) {
    assert(
      _isInsertableUnit(codeUnit),
      'U+${codeUnit.toRadixString(16).toUpperCase()} is not a code unit the '
      'engine inserts.',
    );
    final TextSpan unit = TextSpan(
      text: String.fromCharCode(codeUnit),
      style: style,
    );
    (_insertedUnits ??= Set<InlineSpan>.identity()).add(unit);
    return unit;
  }

  /// Moves the pending inline controls of [child] into this builder, with
  /// fresh ordinals, its marks of code text holding a tab, and its inserted
  /// units, when an empty inline box omits its wrapper widget and returns
  /// [child]'s spans directly into the parent run.
  ///
  /// [child] holds no held-back card mark: a card stands for an image, and an
  /// image either draws an inline box, so the box around it is not empty, or
  /// floats, which keeps the box's wrapper too. Its inserted units are the
  /// controls of the inline direction scopes it opened and closed; it holds
  /// no flank mark, since its run is adopted before it is finished, and
  /// finishing a run is what writes the marks.
  void adoptPendingControls(InlineRunTablesBuilder child) {
    assert(
      child._heldBackCards == null,
      'An inline box holding an image always keeps its wrapper.',
    );
    final Set<InlineSpan>? units = child._insertedUnits;
    if (units != null) {
      (_insertedUnits ??= Set<InlineSpan>.identity()).addAll(units);
    }
    final Set<InlineSpan>? tabSpans = child._codeTabSpans;
    if (tabSpans != null) {
      (_codeTabSpans ??= Set<InlineSpan>.identity()).addAll(tabSpans);
    }
    final Map<InlineSpan, List<_PendingInlineControl>>? source =
        child._pendingControls;
    if (source == null || source.isEmpty) {
      return;
    }
    for (final MapEntry<InlineSpan, List<_PendingInlineControl>> entry
        in source.entries) {
      for (final _PendingInlineControl pending in entry.value) {
        recordControl(
          entry.key,
          kind: pending.kind,
          key: pending.key,
          onActivate: pending.onActivate,
          semanticsLabel: pending.semanticsLabel,
          tooltip: pending.tooltip,
          anchorSlugs: pending.anchorSlugs,
        );
      }
    }
  }

  /// Resolves the recorded shifts, inline controls, inserted units, code tabs
  /// and the run's placeholders against [root], the finished span tree, in
  /// UTF-16 layout order.
  ///
  /// Nested shifts are flattened into disjoint, sorted [ShiftedRun] intervals
  /// accumulating outer and inner `(factor, baseFontSize)` terms. A link
  /// control is split around each footnote reference control and held-back
  /// card inside its range ([_splitLinkControls]). Each inserted unit's
  /// layout offset goes into [InlineRunTables.insertedOffsets], and the
  /// layout offset of each tab in a span [recordCodeTabs] marked into
  /// [InlineRunTables.codeTabOffsets]. The content offset of each
  /// `PlaceholderSpan` goes into [InlineRunTables.placeholderOffsets]; the
  /// caller passes [holdsPlaceholders] when the run holds an inline widget,
  /// so the tree is walked even when nothing else was recorded.
  InlineRunTables resolve(InlineSpan root, {bool holdsPlaceholders = false}) {
    final Map<InlineSpan, ({double factor, double baseFontSize})>? shifts =
        _pendingShifts;
    final Map<InlineSpan, List<_PendingInlineControl>>? pendingControls =
        _pendingControls;
    final Set<InlineSpan>? units = _insertedUnits;
    final bool hasShifts = shifts != null && shifts.isNotEmpty;
    final bool hasControls =
        pendingControls != null && pendingControls.isNotEmpty;
    final bool hasUnits = units != null && units.isNotEmpty;
    final Set<InlineSpan>? tabSpans = _codeTabSpans;
    final bool hasTabs = tabSpans != null && tabSpans.isNotEmpty;
    if (!hasShifts &&
        !hasControls &&
        !hasUnits &&
        !hasTabs &&
        !holdsPlaceholders) {
      return InlineRunTables.empty;
    }
    final List<ShiftedRun> shiftedRuns = <ShiftedRun>[];
    final List<InlineRunControl> controls = <InlineRunControl>[];
    // The key of each entry of [controls], at the same index.
    final List<String> controlKeys = <String>[];
    final List<int> insertedOffsets = <int>[];
    final List<int> codeTabOffsets = <int>[];
    final List<int> placeholderOffsets = <int>[];
    final Set<InlineSpan>? heldBackCards = _heldBackCards;
    List<int>? cardOffsets;
    bool hasLink = false;
    bool hasFootnoteRef = false;
    final List<({double factor, double baseFontSize})> stack =
        <({double factor, double baseFontSize})>[];
    int offset = 0;
    int runStart = 0;

    void flush(int end) {
      if (stack.isEmpty || end <= runStart) {
        return;
      }
      final ({double factor, double baseFontSize}) outer = stack.first;
      final List<(double factor, double baseFontSize)>? extra = stack.length > 1
          ? List<(double, double)>.unmodifiable(<(double, double)>[
              for (int i = 1; i < stack.length; i++)
                (stack[i].factor, stack[i].baseFontSize),
            ])
          : null;
      shiftedRuns.add(
        ShiftedRun(
          start: runStart,
          end: end,
          factor: outer.factor,
          baseFontSize: outer.baseFontSize,
          extraTerms: extra,
        ),
      );
    }

    void visit(InlineSpan span) {
      if (hasUnits && units.contains(span)) {
        insertedOffsets.add(offset);
        offset += 1;
        return;
      }
      final ({double factor, double baseFontSize})? shift = shifts?[span];
      if (shift != null) {
        flush(offset);
        stack.add(shift);
        runStart = offset;
      }
      final List<_PendingInlineControl>? spanControls = pendingControls?[span];
      final int controlStart = offset;
      final int controlFirstIndex = controls.length;
      if (spanControls != null) {
        for (int i = 0; i < spanControls.length; i++) {
          final _PendingInlineControl pending = spanControls[i];
          hasLink |= pending.kind == InlineControlKind.link;
          hasFootnoteRef |= pending.kind == InlineControlKind.footnoteRef;
          controlKeys.add(pending.key);
          controls.add(
            InlineRunControl(
              id: pending.id,
              start: controlStart,
              end: controlStart,
              kind: pending.kind,
              onActivate: pending.onActivate,
              semanticsLabel: pending.semanticsLabel,
              tooltip: pending.tooltip,
              anchorSlugs: pending.anchorSlugs,
            ),
          );
        }
      }
      if (span is TextSpan) {
        final String? text = span.text;
        if (text != null) {
          if (hasTabs && tabSpans.contains(span)) {
            for (
              int i = text.indexOf('\t');
              i >= 0;
              i = text.indexOf('\t', i + 1)
            ) {
              codeTabOffsets.add(offset + i);
            }
          }
          offset += text.length;
        }
        final List<InlineSpan>? children = span.children;
        if (children != null) {
          for (int i = 0; i < children.length; i++) {
            visit(children[i]);
          }
        }
      } else if (span is PlaceholderSpan) {
        if (heldBackCards != null && heldBackCards.contains(span)) {
          (cardOffsets ??= <int>[]).add(offset);
        }
        // Every inserted unit before the placeholder is already recorded.
        placeholderOffsets.add(offset - insertedOffsets.length);
        offset += 1;
      }
      if (spanControls != null && offset != controlStart) {
        for (int i = 0; i < spanControls.length; i++) {
          final _PendingInlineControl pending = spanControls[i];
          controls[controlFirstIndex + i] = InlineRunControl(
            id: pending.id,
            start: controlStart,
            end: offset,
            kind: pending.kind,
            onActivate: pending.onActivate,
            semanticsLabel: pending.semanticsLabel,
            tooltip: pending.tooltip,
            anchorSlugs: pending.anchorSlugs,
          );
        }
      }
      if (shift != null) {
        flush(offset);
        stack.removeLast();
        runStart = offset;
      }
    }

    visit(root);
    if (shiftedRuns.isEmpty &&
        controls.isEmpty &&
        insertedOffsets.isEmpty &&
        codeTabOffsets.isEmpty &&
        placeholderOffsets.isEmpty) {
      return InlineRunTables.empty;
    }
    final List<InlineRunControl> resolved =
        hasLink && (hasFootnoteRef || cardOffsets != null)
        ? _splitLinkControls(
            controls,
            controlKeys,
            cardOffsets ?? const <int>[],
          )
        : controls;
    return InlineRunTables(
      shiftedRuns: shiftedRuns.isEmpty
          ? const <ShiftedRun>[]
          : List<ShiftedRun>.unmodifiable(shiftedRuns),
      controls: resolved.isEmpty
          ? const <InlineRunControl>[]
          : List<InlineRunControl>.unmodifiable(resolved),
      insertedOffsets: insertedOffsets.isEmpty
          ? null
          : Int32List.fromList(insertedOffsets),
      codeTabOffsets: codeTabOffsets.isEmpty
          ? null
          : Int32List.fromList(codeTabOffsets),
      placeholderOffsets: placeholderOffsets.isEmpty
          ? null
          : Int32List.fromList(placeholderOffsets),
    );
  }

  /// Splits each [InlineControlKind.link] control of [controls] around the
  /// footnote reference controls and the held-back cards (one code unit at
  /// each of [cardOffsets]) inside its range, as a browser's parser splits a
  /// link at a nested one: the reference or card keeps its own stop and node,
  /// and the link's text on each side of it is one link control, with the
  /// link's activation and a fresh id from [keys], the key of each entry of
  /// [controls]. An empty piece is dropped.
  ///
  /// Returns [controls] itself when no link holds either, and otherwise the
  /// controls in layout order: by start, an enclosing control before the
  /// controls inside it.
  List<InlineRunControl> _splitLinkControls(
    List<InlineRunControl> controls,
    List<String> keys,
    List<int> cardOffsets,
  ) {
    List<InlineRunControl>? out;
    for (int i = 0; i < controls.length; i++) {
      final InlineRunControl control = controls[i];
      if (control.kind != InlineControlKind.link) {
        out?.add(control);
        continue;
      }
      final List<(int start, int end)> cuts = <(int, int)>[
        for (final InlineRunControl inner in controls)
          if (inner.kind == InlineControlKind.footnoteRef &&
              inner.end > inner.start &&
              inner.start >= control.start &&
              inner.end <= control.end)
            (inner.start, inner.end),
        for (final int card in cardOffsets)
          if (card >= control.start && card < control.end) (card, card + 1),
      ];
      if (cuts.isEmpty) {
        out?.add(control);
        continue;
      }
      cuts.sort(((int, int) a, (int, int) b) => a.$1.compareTo(b.$1));
      final List<InlineRunControl> split = out ??= controls.sublist(0, i);
      void addPiece(int start, int end) {
        if (end <= start) {
          return;
        }
        split.add(
          InlineRunControl(
            id:
                '${InlineControlKind.link.name}:${keys[i]}:'
                '${_controlOrdinal++}',
            start: start,
            end: end,
            kind: InlineControlKind.link,
            onActivate: control.onActivate,
            tooltip: control.tooltip,
          ),
        );
      }

      int pieceStart = control.start;
      for (final (int start, int end) in cuts) {
        addPiece(pieceStart, start);
        if (end > pieceStart) {
          pieceStart = end;
        }
      }
      addPiece(pieceStart, control.end);
    }
    if (out == null) {
      return controls;
    }
    final List<int> order = List<int>.generate(out.length, (int i) => i);
    final List<InlineRunControl> pieces = out;
    order.sort((int a, int b) {
      final InlineRunControl x = pieces[a];
      final InlineRunControl y = pieces[b];
      if (x.start != y.start) {
        return x.start.compareTo(y.start);
      }
      if (x.end != y.end) {
        return y.end.compareTo(x.end);
      }
      return a.compareTo(b);
    });
    return <InlineRunControl>[for (final int i in order) pieces[i]];
  }
}

/// Whether [control] shows its title as a tooltip: a non-empty titled
/// abbreviation or link.
bool _showsTooltip(InlineRunControl control) {
  final String? tooltip = control.tooltip;
  return (control.kind == InlineControlKind.abbr ||
          control.kind == InlineControlKind.link) &&
      control.end > control.start &&
      tooltip != null &&
      tooltip.isNotEmpty;
}

/// Package-internal view of a paragraph render object that maps a point to
/// the glyph drawn there, read by [InlineControlScope] to find the
/// titled range under a hover or a long press.
abstract interface class InlineRunHitSource {
  /// Returns the UTF-16 layout offset of the glyph drawn at [localPosition],
  /// mapping the point through any vertically shifted run first, or `null`
  /// when no glyph's bounds contain it (such as blank space after a line).
  int? glyphOffsetAt(Offset localPosition);
}

/// Package-internal view of a render object that draws a text run in
/// geometry of its own, read by [InlineControlScope] where a
/// [RenderParagraph] answers through its own methods.
abstract interface class InlineRunGeometrySource {
  /// The boxes, in the render object's coordinates, the layout range
  /// `[start, end)` is drawn in.
  List<ui.TextBox> controlBoxes(int start, int end);

  /// A caret-sized rectangle, in the render object's coordinates, at layout
  /// offset [offset].
  Rect controlCaretRect(int offset);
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

/// Focus node of one link, whose `rect` its owner resolves in global
/// coordinates, so `ReadingOrderTraversalPolicy` orders the link by where it
/// starts.
final class _LinkFocusNode extends FocusNode {
  _LinkFocusNode({required this._resolveRect, super.debugLabel});

  final Rect Function() _resolveRect;

  @override
  Rect get rect => _resolveRect();
}

/// The focus behaviour of one link, shared by its two users: each focusable
/// text-run control of an [InlineControlScope], and the block link target
/// around the blocks of an HTML `<a>`.
///
/// It owns one focus node, attached to the user's context in reading order,
/// whose traversal rectangle the user resolves in global coordinates (the
/// first box of a text range, the box of a block target). Enter, numpad
/// Enter and Space call the link's activation. A focus change calls the
/// user back, which reveals the link through [revealWhenLaidOut] at the
/// rectangle [revealRectOf] picks, after the frame when the link's box is
/// still to be laid out; the node's listener runs after the traversal
/// policy's own request, so the link is the last thing revealed.
/// [applyLinkSemantics] writes the link node's flags (`isLink`, `linkUrl`,
/// `onTap`, `isFocused`, and `onFocus` except on iOS), and [semantics] is a
/// block target's link node. [ringDecoration] is the ring drawn around a
/// focused box; a paragraph paints its text-run ring per line box from its
/// focused control. A ring shows while the link holds primary focus,
/// whichever input moved focus there.
final class MarkdownLinkFocus {
  /// Creates the focus node of one link and attaches it to [context].
  ///
  /// [rect] resolves the traversal rectangle in global coordinates,
  /// [activation] returns the link's current action (`null` when it has
  /// none), and `onFocusChange` runs on every focus change of the node.
  MarkdownLinkFocus({
    required BuildContext context,
    required Rect Function() rect,
    required VoidCallback? Function() activation,
    required this._onFocusChange,
    String? debugLabel,
  }) : _node = _LinkFocusNode(resolveRect: rect, debugLabel: debugLabel) {
    _attachment = _node.attach(
      context,
      onKeyEvent: (FocusNode _, KeyEvent event) =>
          activate(event, activation()),
    );
    _node.addListener(_onFocusChange);
  }

  final _LinkFocusNode _node;
  final VoidCallback _onFocusChange;
  late final FocusAttachment _attachment;
  bool _disposed = false;

  /// Whether the link holds primary keyboard focus.
  bool get hasPrimaryFocus => _node.hasPrimaryFocus;

  /// Requests keyboard focus on the link.
  void requestFocus() => _node.requestFocus();

  /// Moves the node to the focus scope of the context it was attached to,
  /// called from the user's `build` and `didChangeDependencies`.
  void reparent() => _attachment.reparent();

  /// The link's semantics node around [child], holding [child]'s nodes: a
  /// link to [url] tapped through [onTap], with the focus flags
  /// [applyLinkSemantics] writes from whether the link holds focus at this
  /// build.
  Widget semantics({
    required Uri? url,
    required VoidCallback onTap,
    required Widget child,
  }) => Semantics(
    container: true,
    link: true,
    linkUrl: url,
    onTap: onTap,
    child: _LinkFocusSemantics(
      focused: hasPrimaryFocus,
      requestFocus: requestFocus,
      child: child,
    ),
  );

  /// Reveals the link in the box [box] returns, at the rectangle [rectOf]
  /// gives in that box's coordinates (none when it gives `null`): at once
  /// when the box is laid out, and otherwise after the frame, while the link
  /// still holds focus.
  void revealWhenLaidOut(
    RenderBox? Function() box,
    Rect? Function(RenderBox box) rectOf,
  ) {
    final RenderBox? target = box();
    if (target == null || !target.attached) {
      return;
    }
    if (!target.hasSize || target.debugNeedsLayout) {
      SchedulerBinding.instance.addPostFrameCallback((Duration _) {
        if (!_disposed && hasPrimaryFocus) {
          revealWhenLaidOut(box, rectOf);
        }
      });
      return;
    }
    final Rect? rect = rectOf(target);
    if (rect != null) {
      reveal(target, rect);
    }
  }

  /// Detaches and disposes the node.
  void dispose() {
    _disposed = true;
    _node.removeListener(_onFocusChange);
    _node.dispose();
  }

  /// Calls [onActivate] for an Enter, numpad Enter or Space key press or
  /// repeat, and reports whether the event was handled.
  static KeyEventResult activate(KeyEvent event, VoidCallback? onActivate) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final LogicalKeyboardKey key = event.logicalKey;
    if (key != LogicalKeyboardKey.enter &&
        key != LogicalKeyboardKey.numpadEnter &&
        key != LogicalKeyboardKey.space) {
      return KeyEventResult.ignored;
    }
    if (onActivate == null) {
      return KeyEventResult.ignored;
    }
    onActivate();
    return KeyEventResult.handled;
  }

  /// The rectangle [reveal] shows for a link drawn in [object]: its
  /// [bounds], or its [first] line box when the bounds are taller than the
  /// enclosing viewport. Both are in [object]'s coordinates.
  static Rect revealRectOf(
    RenderObject object, {
    required Rect bounds,
    required Rect first,
  }) {
    final RenderAbstractViewport? viewport = RenderAbstractViewport.maybeOf(
      object,
    );
    if (viewport case final RenderBox viewportBox) {
      if (viewportBox.hasSize &&
          viewportBox.size.height > 0.0 &&
          bounds.height > viewportBox.size.height) {
        return first;
      }
    }
    return bounds;
  }

  /// Reveals [rect], in [object]'s coordinates, through every enclosing
  /// scrollable.
  static void reveal(RenderObject object, Rect rect) {
    object.showOnScreen(descendant: object, rect: rect);
  }

  /// The ring drawn in the foreground around a focused box: [color] at
  /// [width], its corners rounded by [radius] unless [borderRadius] gives
  /// them.
  static BoxDecoration ringDecoration({
    required Color color,
    required double width,
    required double radius,
    BorderRadiusGeometry? borderRadius,
  }) => BoxDecoration(
    borderRadius:
        borderRadius ??
        (radius == 4.0
            ? const BorderRadius.all(Radius.circular(4.0))
            : BorderRadius.all(Radius.circular(radius))),
    border: themeBorderAll(color, width),
  );

  /// Writes a link's flags to [config]: `isLink`, its [url] when given, and
  /// [onTap] when it has one; for a focusable link (one with [focusable]
  /// set) whether it is [focused], and, when [requestFocus] is given, the
  /// accessibility focus and `onFocus` actions that request it (`onFocus`
  /// except on iOS).
  static void applyLinkSemantics(
    SemanticsConfiguration config, {
    Uri? url,
    required VoidCallback? onTap,
    bool focusable = false,
    bool focused = false,
    VoidCallback? requestFocus,
  }) {
    config.isLink = true;
    if (url != null) {
      config.linkUrl = url;
    }
    if (onTap != null) {
      config.onTap = onTap;
    }
    if (focusable) {
      _applyFocusFlags(config, focused: focused, requestFocus: requestFocus);
    }
  }

  /// The focus half of [applyLinkSemantics].
  static void _applyFocusFlags(
    SemanticsConfiguration config, {
    required bool focused,
    required VoidCallback? requestFocus,
  }) {
    config.isFocused = focused;
    if (requestFocus != null) {
      config.onDidGainAccessibilityFocus = requestFocus;
      if (defaultTargetPlatform != TargetPlatform.iOS) {
        config.onFocus = requestFocus;
      }
    }
  }
}

/// The focus flags of a block link, merged into the link's semantics node
/// above it: it adds no node of its own.
final class _LinkFocusSemantics extends SingleChildRenderObjectWidget {
  const _LinkFocusSemantics({
    required this.focused,
    required this.requestFocus,
    super.child,
  });

  final bool focused;
  final VoidCallback requestFocus;

  @override
  _RenderLinkFocusSemantics createRenderObject(BuildContext context) =>
      _RenderLinkFocusSemantics(focused: focused, requestFocus: requestFocus);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderLinkFocusSemantics renderObject,
  ) {
    renderObject
      ..focused = focused
      ..requestFocus = requestFocus;
  }
}

final class _RenderLinkFocusSemantics extends RenderProxyBox
    implements MarkdownFlowTransparent {
  _RenderLinkFocusSemantics({
    required this._focused,
    required this._requestFocus,
  });

  bool get focused => _focused;
  bool _focused;
  set focused(bool value) {
    if (value == _focused) {
      return;
    }
    _focused = value;
    markNeedsSemanticsUpdate();
  }

  VoidCallback get requestFocus => _requestFocus;
  VoidCallback _requestFocus;
  set requestFocus(VoidCallback value) {
    if (value == _requestFocus) {
      return;
    }
    _requestFocus = value;
    markNeedsSemanticsUpdate();
  }

  @override
  void describeSemanticsConfiguration(SemanticsConfiguration config) {
    super.describeSemanticsConfiguration(config);
    MarkdownLinkFocus._applyFocusFlags(
      config,
      focused: _focused,
      requestFocus: _requestFocus,
    );
  }
}

/// Stateful host mounted around a rich paragraph only when
/// `tables.controls.isNotEmpty`.
///
/// Owns one [MarkdownLinkFocus] per focusable control (capped at
/// [maxControlsPerParagraph]): its focus node and Enter/Space activation, live focused-control
/// notifications for focus-ring painting, line-accurate `showOnScreen(rect:)`
/// reveal on focus gain, anchor registration / [MarkdownAnchorRectSource]
/// queries for [MarkdownController], and, only when
/// [InlineRunTables.hasTooltipControl] holds and an [Overlay] is present, the
/// title tooltip: a hover region and one touch and stylus long-press
/// recognizer that map the pointer to the innermost titled abbreviation or
/// link under it and show its title in an [OverlayPortal] under the range,
/// styled from [TooltipTheme].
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

  /// Fill of the title tooltip when [TooltipTheme] sets no
  /// decoration.
  final Color tooltipBackgroundColor;

  /// Text style of the title tooltip, which [TooltipTheme]'s text
  /// style is merged onto.
  final TextStyle tooltipTextStyle;

  @override
  State<InlineControlScope> createState() => _InlineControlScopeState();
}

final class _InlineControlScopeState extends State<InlineControlScope>
    implements MarkdownAnchorRectSource, InlineControlFocusState {
  final ValueNotifier<String?> _focusedControlId = ValueNotifier<String?>(null);
  final Map<String, MarkdownLinkFocus> _focusEntries =
      <String, MarkdownLinkFocus>{};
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
    for (final MarkdownLinkFocus focus in _focusEntries.values) {
      focus.dispose();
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
      _focusEntries.remove(id)?.dispose();
      if (_focusedControlId.value == id) {
        _focusedControlId.value = null;
      }
    }

    if (focusable.isEmpty) {
      return;
    }
    final Map<String, MarkdownLinkFocus> ordered =
        <String, MarkdownLinkFocus>{};
    for (final InlineRunControl control in focusable) {
      final String id = control.id;
      final MarkdownLinkFocus? existing = _focusEntries[id];
      if (existing != null) {
        ordered[id] = existing;
      } else {
        assert(() {
          debugInlineControlFocusNodeCount++;
          return true;
        }());
        late final MarkdownLinkFocus focus;
        focus = MarkdownLinkFocus(
          context: context,
          rect: () => _focusRectFor(id),
          activation: () => _controlsById[id]?.onActivate,
          onFocusChange: () => _handleFocusChange(id, focus),
          debugLabel: id,
        );
        ordered[id] = focus;
      }
    }
    _focusEntries
      ..clear()
      ..addAll(ordered);
  }

  void _reparentFocusNodes() {
    for (final MarkdownLinkFocus focus in _focusEntries.values) {
      focus.reparent();
    }
  }

  void _handleFocusChange(String controlId, MarkdownLinkFocus focus) {
    if (focus.hasPrimaryFocus) {
      _focusedControlId.value = controlId;
      _revealFocusedControl(controlId, focus);
    } else if (_focusedControlId.value == controlId) {
      _focusedControlId.value = null;
    }
  }

  void _revealFocusedControl(String controlId, MarkdownLinkFocus focus) {
    focus.revealWhenLaidOut(_findParagraph, (RenderBox paragraph) {
      final InlineRunControl? control = _controlsById[controlId];
      return control == null ? null : _revealRectForControl(paragraph, control);
    });
  }

  /// The render object that draws the scope's run: a [RenderParagraph] or
  /// an [InlineRunGeometrySource].
  RenderBox? _findParagraph() {
    if (!mounted) {
      return null;
    }
    final RenderObject? root = context.findRenderObject();
    if (root == null) {
      return null;
    }
    RenderBox? found;
    void visit(RenderObject object) {
      if (found != null) {
        return;
      }
      if (object is RenderParagraph || object is InlineRunGeometrySource) {
        found = object as RenderBox;
        return;
      }
      object.visitChildren(visit);
    }

    visit(root);
    return found;
  }

  /// The boxes the run's render object [paragraph] draws the layout range
  /// `[start, end)` in.
  static List<ui.TextBox> _boxesOf(RenderBox paragraph, int start, int end) =>
      switch (paragraph) {
        final InlineRunGeometrySource source => source.controlBoxes(start, end),
        final RenderParagraph text => text.getBoxesForSelection(
          TextSelection(baseOffset: start, extentOffset: end),
        ),
        _ => const <ui.TextBox>[],
      };

  Rect _caretRectFor(RenderBox paragraph, int rawOffset) {
    if (paragraph case final InlineRunGeometrySource source) {
      return source.controlCaretRect(rawOffset);
    }
    final RenderParagraph text = paragraph as RenderParagraph;
    final int textLength = text.text
        .toPlainText(includeSemanticsLabels: false)
        .length;
    final int clamped = rawOffset.clamp(0, textLength);
    final TextPosition pos = TextPosition(offset: clamped);
    final Offset caret = text.getOffsetForCaret(pos, Rect.zero);
    final double height = text.getFullHeightForCaret(pos);
    return Rect.fromLTWH(caret.dx, caret.dy, 1.0, height > 0.0 ? height : 1.0);
  }

  Rect _revealRectForControl(RenderBox paragraph, InlineRunControl control) {
    if (control.end > control.start) {
      final List<ui.TextBox> boxes = _boxesOf(
        paragraph,
        control.start,
        control.end,
      );
      if (boxes.isNotEmpty) {
        Rect union = boxes.first.toRect();
        for (int i = 1; i < boxes.length; i++) {
          union = union.expandToInclude(boxes[i].toRect());
        }
        return MarkdownLinkFocus.revealRectOf(
          paragraph,
          bounds: union,
          first: boxes.first.toRect(),
        );
      }
    }
    return _caretRectFor(paragraph, control.start);
  }

  Rect _focusRectFor(String controlId) {
    final RenderBox? paragraph = _findParagraph();
    if (paragraph == null || !paragraph.attached || !paragraph.hasSize) {
      return Rect.zero;
    }
    final InlineRunControl? control = _controlsById[controlId];
    if (control == null) {
      return paragraph.localToGlobal(Offset.zero) & Size.zero;
    }
    Rect localRect;
    if (control.end > control.start) {
      final List<ui.TextBox> boxes = _boxesOf(
        paragraph,
        control.start,
        control.end,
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
    final RenderBox? paragraph = _findParagraph();
    if (paragraph == null || !paragraph.attached || !paragraph.hasSize) {
      return null;
    }
    final Rect localRect;
    if (matched.end > matched.start) {
      final List<ui.TextBox> boxes = _boxesOf(
        paragraph,
        matched.start,
        matched.end,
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
      _focusEntries[controlId]?.hasPrimaryFocus ?? false;

  @override
  void requestFocus(String controlId) {
    _focusEntries[controlId]?.requestFocus();
  }

  /// Returns the innermost control with a tooltip (a titled abbreviation or
  /// link) whose range holds the glyph drawn at [globalPosition], or `null`
  /// when the point is on no glyph or on a glyph outside every such range.
  InlineRunControl? _titleAtGlobalPosition(Offset globalPosition) {
    final RenderBox? paragraph = _findParagraph();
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
        if (!_showsTooltip(control) ||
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
    final RenderBox? paragraph = _findParagraph();
    if (paragraph == null || !paragraph.attached || !paragraph.hasSize) {
      return null;
    }
    final List<ui.TextBox> boxes = _boxesOf(
      paragraph,
      control.start,
      control.end,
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
    if (!widget.tables.hasTooltipControl || Overlay.maybeOf(context) == null) {
      return paragraph;
    }
    return _TitleTooltipLayer(
      controls: widget.tables.controls,
      titleAt: _titleAtGlobalPosition,
      drawnRangeOf: _drawnRangeOf,
      backgroundColor: widget.tooltipBackgroundColor,
      textStyle: widget.tooltipTextStyle,
      child: paragraph,
    );
  }
}

/// Gap between a titled range's drawn bounds and its tooltip when
/// [TooltipThemeData.verticalOffset] is unset.
const double _titleTooltipGap = 4.0;

/// The pointer kinds the title long press is offered: those that
/// cannot hover. A mouse or trackpad shows the title on hover, so its press,
/// however long, stays a click on an enclosing link or the start of a
/// selection.
const Set<PointerDeviceKind> _titleLongPressDevices = <PointerDeviceKind>{
  PointerDeviceKind.touch,
  PointerDeviceKind.stylus,
  PointerDeviceKind.invertedStylus,
  PointerDeviceKind.unknown,
};

/// The hover region, long-press recognizer and [OverlayPortal] that show the
/// title of the titled range under the pointer, mounted by
/// [InlineControlScope] only around a paragraph holding a titled abbreviation
/// or link, and by [MarkdownTitleTooltip] around a titled image.
///
/// The region's cursor defers, so text and link cursors pass through, and the
/// long-press recognizer is offered only touch and stylus pointers that go
/// down on a titled range, so a short tap or any mouse press still reaches
/// an enclosing link and a long press elsewhere still reaches text
/// selection.
///
/// The tooltip is placed during layout, after the paragraph has laid out, so
/// an edit or a reflow while it shows moves it with its range.
final class _TitleTooltipLayer extends StatefulWidget {
  const _TitleTooltipLayer({
    required this.controls,
    required this.titleAt,
    required this.drawnRangeOf,
    required this.backgroundColor,
    required this.textStyle,
    this.portalBesideChild = false,
    required this.child,
  });

  final List<InlineRunControl> controls;
  final InlineRunControl? Function(Offset globalPosition) titleAt;
  final ({RenderBox box, Rect rect})? Function(InlineRunControl control)
  drawnRangeOf;
  final Color backgroundColor;
  final TextStyle textStyle;

  /// Whether the [OverlayPortal] stands beside [child], over its box and
  /// outside the semantics tree, rather than around it: the portal tags the
  /// semantics of the child it wraps, which would give a widget that has no
  /// node of its own (a decorative image) one inside its paragraph's node.
  final bool portalBesideChild;
  final Widget child;

  @override
  State<_TitleTooltipLayer> createState() => _TitleTooltipLayerState();
}

final class _TitleTooltipLayerState extends State<_TitleTooltipLayer> {
  final OverlayPortalController _portal = OverlayPortalController(
    debugLabel: 'title tooltip',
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
      supportedDevices: _titleLongPressDevices,
    )..onLongPressStart = _handleLongPressStart;
  }

  @override
  void didUpdateWidget(covariant _TitleTooltipLayer oldWidget) {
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
    if (current != null && _showsTooltip(current)) {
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
    final InlineRunControl? control = widget.titleAt(globalPosition);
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
    if (widget.titleAt(event.position) != null) {
      _longPress.addPointer(event);
    }
  }

  void _handleLongPressStart(LongPressStartDetails details) {
    final InlineRunControl? control = widget.titleAt(details.globalPosition);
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
          delegate: _TitleTooltipPositionDelegate(
            target: target,
            verticalOffset:
                theme.verticalOffset ?? target.height / 2.0 + _titleTooltipGap,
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
    Widget region(Widget child) => MouseRegion(
      onEnter: _handleEnter,
      onHover: _handleHover,
      onExit: _handleExit,
      child: Listener(
        behavior: HitTestBehavior.deferToChild,
        onPointerDown: _handlePointerDown,
        child: child,
      ),
    );
    if (widget.portalBesideChild) {
      return region(
        Stack(
          fit: StackFit.passthrough,
          children: <Widget>[
            widget.child,
            Positioned.fill(
              child: ExcludeSemantics(
                child: OverlayPortal.overlayChildLayoutBuilder(
                  controller: _portal,
                  overlayChildBuilder: _buildTooltip,
                  child: const SizedBox.expand(),
                ),
              ),
            ),
          ],
        ),
      );
    }
    return OverlayPortal.overlayChildLayoutBuilder(
      controller: _portal,
      overlayChildBuilder: _buildTooltip,
      child: _OverlayPortalContent(child: region(widget.child)),
    );
  }
}

/// The title of a drawn widget (an image, or a link around one inline
/// widget), shown as a browser shows an element's `title`: with
/// [includeSemantics], the node around [child]'s nodes carries [title] as its
/// tooltip, and, when an [Overlay] is present, a hover over [child] or a
/// touch long press on it shows [title] under it in the tooltip a titled
/// abbreviation or link shows.
final class MarkdownTitleTooltip extends StatefulWidget {
  /// Creates a [MarkdownTitleTooltip] showing [title] for [child].
  const MarkdownTitleTooltip({
    super.key,
    required this.title,
    required this.backgroundColor,
    required this.textStyle,
    this.includeSemantics = true,
    required this.child,
  });

  /// The title shown, not empty.
  final String title;

  /// Whether a node around [child]'s nodes carries [title]; `false` where
  /// the node [child] sits in carries it already, such as a link's, or where
  /// [child] is decorative.
  final bool includeSemantics;

  /// Fill of the tooltip when [TooltipTheme] sets no decoration.
  final Color backgroundColor;

  /// Text style of the tooltip, which [TooltipTheme]'s text style is merged
  /// onto.
  final TextStyle textStyle;

  /// The drawn image.
  final Widget child;

  @override
  State<MarkdownTitleTooltip> createState() => _MarkdownTitleTooltipState();
}

final class _MarkdownTitleTooltipState extends State<MarkdownTitleTooltip> {
  /// The one titled range: the whole of [MarkdownTitleTooltip.child].
  late List<InlineRunControl> _controls = _controlsFor(widget.title);
  BuildContext? _childContext;

  static List<InlineRunControl> _controlsFor(String title) =>
      <InlineRunControl>[
        InlineRunControl(
          id: '${InlineControlKind.abbr.name}:$title:0',
          start: 0,
          end: 1,
          kind: InlineControlKind.abbr,
          tooltip: title,
        ),
      ];

  @override
  void didUpdateWidget(covariant MarkdownTitleTooltip oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.title != widget.title) {
      _controls = _controlsFor(widget.title);
    }
  }

  RenderBox? get _childBox {
    final BuildContext? context = _childContext;
    final RenderObject? box = context != null && context.mounted
        ? context.findRenderObject()
        : null;
    return box is RenderBox && box.attached && box.hasSize ? box : null;
  }

  InlineRunControl? _titleAt(Offset globalPosition) {
    final RenderBox? box = _childBox;
    if (box == null) {
      return null;
    }
    return (Offset.zero & box.size).contains(box.globalToLocal(globalPosition))
        ? _controls.first
        : null;
  }

  ({RenderBox box, Rect rect})? _drawnRangeOf(InlineRunControl _) {
    final RenderBox? box = _childBox;
    return box == null ? null : (box: box, rect: Offset.zero & box.size);
  }

  @override
  Widget build(BuildContext context) {
    final Widget child = Builder(
      builder: (BuildContext childContext) {
        _childContext = childContext;
        return widget.child;
      },
    );
    final Widget shown = Overlay.maybeOf(context) == null
        ? child
        : _TitleTooltipLayer(
            controls: _controls,
            titleAt: _titleAt,
            drawnRangeOf: _drawnRangeOf,
            backgroundColor: widget.backgroundColor,
            textStyle: widget.textStyle,
            portalBesideChild: true,
            child: child,
          );
    return widget.includeSemantics
        ? Semantics(container: true, tooltip: widget.title, child: shown)
        : shown;
  }
}

/// The child of the title layer's [OverlayPortal]: a proxy that names
/// the portal's own render object, a layout surrogate that lays its child
/// out as a proxy does, transparent to floats ([MarkdownOverlayPortalContent]),
/// so a paragraph under the layer receives the floats of its container.
final class _OverlayPortalContent extends SingleChildRenderObjectWidget {
  const _OverlayPortalContent({super.child});

  @override
  RenderProxyBox createRenderObject(BuildContext context) =>
      _RenderOverlayPortalContent();
}

final class _RenderOverlayPortalContent extends RenderProxyBox
    implements MarkdownFlowTransparent, MarkdownOverlayPortalContent {}

/// Places the title tooltip under its range, or above it when it does
/// not fit below, centred on the range and kept inside the overlay.
final class _TitleTooltipPositionDelegate extends SingleChildLayoutDelegate {
  const _TitleTooltipPositionDelegate({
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
  bool shouldRelayout(_TitleTooltipPositionDelegate oldDelegate) =>
      target != oldDelegate.target ||
      verticalOffset != oldDelegate.verticalOffset ||
      preferBelow != oldDelegate.preferBelow;
}

/// The semantics nodes one inline semantics assembly made for a paragraph:
/// each plain piece's node by its piece index and each control's node by the
/// control's ID, read by int and string rather than by node key.
final class InlineSemanticsNodes {
  /// Nodes of plain pieces and own-node slices, by piece index.
  final Map<int, SemanticsNode> pieces = <int, SemanticsNode>{};

  /// Nodes of inline controls, by control ID.
  final Map<String, SemanticsNode> controls = <String, SemanticsNode>{};

  /// Removes the node held under [key], a piece's `ValueKey<int>` or a
  /// control's `ValueKey<String>`; any other key holds no node here.
  void forget(Key? key) {
    switch (key) {
      case ValueKey<int>(:final int value):
        pieces.remove(value);
      case ValueKey<String>(:final String value):
        controls.remove(value);
      default:
        break;
    }
  }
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
  final InlineSemanticsNodes? cache;
  final void Function(Rect rect) showOnScreenRect;
  final List<(int start, int end)> overCapRanges;

  final InlineSemanticsNodes newChildCache = InlineSemanticsNodes();
  RenderBox? currentChild;
  int childIndex = 0;
  int placeholderIndex = 0;
  int nextPieceKey = 0;

  /// While a link control's pieces are built, the nodes each placeholder
  /// gives, one entry per placeholder in reading order, so the link's label
  /// can name its widgets.
  List<List<SemanticsNode>>? placeholderLog;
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

  /// The node of the next plain piece or own-node slice, with its piece
  /// index: the previous assembly's node at that index, or a new one.
  (int, SemanticsNode) acquirePiece() {
    final int index = nextPieceKey++;
    return (
      index,
      cache?.pieces.remove(index) ?? _createNode(ValueKey<int>(index)),
    );
  }

  /// The node of the control with [id]: the previous assembly's node for
  /// it, or a new one.
  SemanticsNode acquireControl(String id) =>
      cache?.controls.remove(id) ?? _createNode(ValueKey<String>(id));

  SemanticsNode _createNode(Key key) {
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
    placeholderLog?.add(consumed);
    return consumed;
  }
}

/// A link's label built from its pieces in reading order: text pieces as
/// they are written, and each widget's label with a space between it and
/// its neighbours when neither side of the join is whitespace, so two
/// adjacent widgets (`Key A`, `Key B`) are announced as two words.
final class _LinkLabelBuilder {
  final StringBuffer _buffer = StringBuffer();
  int _lastCodeUnit = 0x20;
  bool _lastWasWidget = false;

  void addText(String text) {
    if (text.isEmpty) {
      return;
    }
    _write(text, separate: _lastWasWidget);
    _lastWasWidget = false;
  }

  /// Adds the label [node] announces: its own label, or else its
  /// descendants' labels in child order.
  void addWidget(SemanticsNode node) {
    final String own = node.label;
    if (own.isEmpty) {
      node.visitChildren((SemanticsNode child) {
        addWidget(child);
        return true;
      });
      return;
    }
    _write(own, separate: true);
    _lastWasWidget = true;
  }

  void _write(String text, {required bool separate}) {
    if (separate &&
        _buffer.isNotEmpty &&
        !_isLabelSpace(_lastCodeUnit) &&
        !_isLabelSpace(text.codeUnitAt(0))) {
      _buffer.write(' ');
    }
    _buffer.write(text);
    _lastCodeUnit = text.codeUnitAt(text.length - 1);
  }

  static bool _isLabelSpace(int codeUnit) =>
      codeUnit == 0x20 ||
      codeUnit == 0x09 ||
      codeUnit == 0x0A ||
      codeUnit == 0x0D ||
      codeUnit == 0xA0;

  @override
  String toString() => _buffer.toString();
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
      result.add(_attributeAt(attr, s - sliceStart, e - sliceStart));
    }
  }
  return result;
}

/// [attr] over `[start, end)`: [attr] itself when that is its range, since a
/// string attribute is immutable, else a copy over that range.
ui.StringAttribute _attributeAt(ui.StringAttribute attr, int start, int end) {
  if (attr.range.start == start && attr.range.end == end) {
    return attr;
  }
  assert(() {
    debugInlineSemanticsAttributeCopyCount++;
    return true;
  }());
  return attr.copy(
    range: TextRange(start: start, end: end),
  );
}

/// [attr] moved [offset] code units along the label it joins.
ui.StringAttribute _attributeShifted(ui.StringAttribute attr, int offset) =>
    _attributeAt(attr, attr.range.start + offset, attr.range.end + offset);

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
  // A fresh configuration is not hidden, so only a node the clip hides
  // writes the flag.
  if (parentClip != null &&
      !currentRect.isEmpty &&
      parentClip.intersect(currentRect).isEmpty) {
    configuration.isHidden = true;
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
        MarkdownLinkFocus.applyLinkSemantics(configuration, onTap: handler);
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

/// Writes [control]'s link node flags: a link with its activation, the
/// focus flags of a focusable control, and its title as the node's tooltip.
void _applyLinkToConfiguration(
  SemanticsConfiguration configuration,
  InlineRunControl control,
  InlineControlFocusState? focusState,
) {
  final String? tooltip = control.tooltip;
  if (tooltip != null && tooltip.isNotEmpty) {
    configuration.tooltip = tooltip;
  }
  MarkdownLinkFocus.applyLinkSemantics(
    configuration,
    onTap: control.onActivate,
    focusable: control.isFocusable,
    focused: focusState?.isFocused(control.id) ?? false,
    requestFocus: focusState == null
        ? null
        : () => focusState.requestFocus(control.id),
  );
}

/// Assembles child [SemanticsNode]s for a paragraph backed by [layout],
/// partitioning `span.getSemanticsInformation()` in UTF-16 layout coordinates
/// at active [InlineRunControl], gesture-recognizer, and `WidgetSpan`
/// placeholder boundaries.
///
/// The code units the engine inserted ([InlineRunTables.insertedOffsets]) are
/// not text: no label holds one and no piece starts or ends on one, while a
/// control's range may hold them.
///
/// An [InlineControlKind.link] control is one link node holding its pieces
/// as children: its text as plain text, an abbreviation as a node with its
/// tooltip, and its inline widgets' nodes; the link's node alone carries the
/// link's tap. Its label is its pieces' labels in reading order, each
/// widget's label set apart from its neighbours by a space.
///
/// Returns the nodes it made, by control ID (each keyed `ValueKey<String>`)
/// and piece index (each keyed `ValueKey<int>`), which the next assembly takes
/// as [cache] so `SemanticsNode.id` remains stable across focus and repaint
/// updates.
InlineSemanticsNodes assembleInlineSemantics({
  required MarkdownTextLayout layout,
  required InlineSpan span,
  required InlineRunTables tables,
  required InlineControlFocusState? focusState,
  required SemanticsNode node,
  required SemanticsConfiguration config,
  required Iterable<SemanticsNode> children,
  required InlineSemanticsNodes? cache,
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
    return InlineSemanticsNodes();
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

  final List<_PositionedSemanticsSlice> slices = <_PositionedSemanticsSlice>[];

  // An inserted code unit is cut out of the text it sits in, so a slice
  // never holds one and no piece starts or ends on one.
  final Int32List? inserted = tables.insertedOffsets;
  if (inserted != null) {
    for (int i = 0; i < inserted.length; i++) {
      splitBoundaries
        ..add(inserted[i])
        ..add(inserted[i] + 1);
    }
  }
  final List<int> sortedBoundaries = splitBoundaries.toList()..sort();

  bool isInsertedUnit(int start, int end) =>
      inserted != null &&
      end == start + 1 &&
      _countBelow(inserted, end) - _countBelow(inserted, start) == 1;

  void addSlice(int start, int end, InlineSpanSemanticsInformation info) {
    if (isInsertedUnit(start, end)) {
      return;
    }
    slices.add(_PositionedSemanticsSlice(start: start, end: end, info: info));
  }

  // Walk raw semantics info advancing a UTF-16 layout cursor strictly by
  // info.text.length (never info.semanticsLabel.length). Entries with an
  // explicit semanticsLabel or isPlaceholder are kept whole.
  int layoutCursor = 0;
  for (int i = 0; i < rawInfos.length; i++) {
    final InlineSpanSemanticsInformation info = rawInfos[i];
    final int infoStart = layoutCursor;
    final int infoLen = info.text.length;
    final int infoEnd = infoStart + infoLen;
    layoutCursor = infoEnd;

    if (info.isPlaceholder || info.semanticsLabel != null || infoLen == 0) {
      addSlice(infoStart, infoEnd, info);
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
      if (!isInsertedUnit(segStart, boundary)) {
        addSlice(
          segStart,
          boundary,
          InlineSpanSemanticsInformation(
            info.text.substring(localStart, localEnd),
            semanticsIdentifier: info.semanticsIdentifier,
            stringAttributes: _sliceStringAttributes(
              info.stringAttributes,
              localStart,
              localEnd,
            ),
            recognizer: info.recognizer,
          ),
        );
      }
      segStart = boundary;
    }
    if (segStart == infoStart) {
      addSlice(infoStart, infoEnd, info);
    } else if (segStart < infoEnd && !isInsertedUnit(segStart, infoEnd)) {
      final int localStart = segStart - infoStart;
      addSlice(
        segStart,
        infoEnd,
        InlineSpanSemanticsInformation(
          info.text.substring(localStart),
          semanticsIdentifier: info.semanticsIdentifier,
          stringAttributes: _sliceStringAttributes(
            info.stringAttributes,
            localStart,
            infoLen,
          ),
          recognizer: info.recognizer,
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

  // Inside a link control ([inLink]) every recognizer is the link's own,
  // which the link's node carries: its pieces are plain text, and an
  // abbreviation inside it is a node with its tooltip and no tap.
  List<SemanticsNode> buildSegment({
    required List<_PositionedSemanticsSlice> segmentSlices,
    required List<InlineRunControl> segmentControls,
    required SemanticsNode parentNode,
    bool inLink = false,
  }) {
    final List<SemanticsNode> out = <SemanticsNode>[];

    int? plainStart;
    int plainEnd = 0;
    final StringBuffer plainLabel = StringBuffer();
    List<ui.StringAttribute> plainAttributes = <ui.StringAttribute>[];

    void flushPlain() {
      final int? start = plainStart;
      if (start == null) {
        return;
      }
      final int end = plainEnd;
      final String label = plainLabel.toString();
      final List<ui.StringAttribute> attributes;
      if (plainAttributes.isEmpty) {
        attributes = const <ui.StringAttribute>[];
      } else {
        attributes = plainAttributes;
        plainAttributes = <ui.StringAttribute>[];
      }
      plainStart = null;
      plainEnd = 0;
      plainLabel.clear();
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
      final (int pieceIndex, SemanticsNode childNode) = cursor.acquirePiece();
      childNode
        ..updateWith(config: configuration)
        ..rect = currentRect;
      cursor.newChildCache.pieces[pieceIndex] = childNode;
      out.add(childNode);
    }

    void appendPlain(_PositionedSemanticsSlice slice) {
      plainStart ??= slice.start;
      plainEnd = slice.end;
      final String effectiveLabel =
          slice.info.semanticsLabel ?? slice.info.text;
      final int baseOffset = plainLabel.length;
      for (final ui.StringAttribute attr in slice.info.stringAttributes) {
        plainAttributes.add(_attributeShifted(attr, baseOffset));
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
                  ..label = control.semanticsLabel ?? fallbackLabel.toString();
            _applyLinkToConfiguration(configuration, control, focusState);
            _applyHiddenFromPaintClip(parentNode, configuration, currentRect);
            final SemanticsNode controlNode = cursor.acquireControl(control.id)
              ..updateWith(config: configuration)
              ..rect = currentRect;
            cursor.newChildCache.controls[control.id] = controlNode;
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
                attrs.add(_attributeShifted(attr, baseOffset));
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
            if (!inLink) {
              _applyRecognizerToConfiguration(configuration, recognizer);
            }
            _applyHiddenFromPaintClip(parentNode, configuration, currentRect);
            final SemanticsNode abbrNode = cursor.acquireControl(control.id)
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
            cursor.newChildCache.controls[control.id] = abbrNode;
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
            final SemanticsNode linkNode = cursor.acquireControl(control.id);
            final List<List<SemanticsNode>> placeholderNodes =
                <List<SemanticsNode>>[];
            cursor.placeholderLog = placeholderNodes;
            final List<SemanticsNode> linkChildren = buildSegment(
              segmentSlices: controlSlices,
              segmentControls: nestedControls,
              parentNode: parentNode,
              inLink: true,
            );
            cursor.placeholderLog = null;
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
            // A placeholder that gives no node (a decorative image) leaves
            // the link one node read by its words, as a link of text alone.
            final bool placeholdersGiveNodes = placeholderNodes.any(
              (List<SemanticsNode> nodes) => nodes.isNotEmpty,
            );
            final bool includeChildren =
                placeholdersGiveNodes || nestedControls.isNotEmpty;
            final _LinkLabelBuilder combinedLabel = _LinkLabelBuilder();
            int placeholderCursor = 0;
            for (final _PositionedSemanticsSlice cs in controlSlices) {
              if (!cs.info.isPlaceholder) {
                combinedLabel.addText(cs.info.semanticsLabel ?? cs.info.text);
              } else if (placeholderCursor < placeholderNodes.length) {
                placeholderNodes[placeholderCursor++].forEach(
                  combinedLabel.addWidget,
                );
              }
            }
            final SemanticsConfiguration configuration =
                SemanticsConfiguration()
                  ..sortKey = OrdinalSortKey(linkOrdinal)
                  ..textDirection = initialDirection
                  ..label = control.semanticsLabel ?? combinedLabel.toString()
                  ..explicitChildNodes =
                      includeChildren && linkChildren.isNotEmpty;
            if (!configuration.explicitChildNodes) {
              for (final SemanticsNode unused in linkChildren) {
                cursor.newChildCache.forget(unused.key);
              }
            }
            _applyLinkToConfiguration(configuration, control, focusState);
            _applyHiddenFromPaintClip(parentNode, configuration, currentRect);
            linkNode
              ..rect = currentRect
              ..updateWith(
                config: configuration,
                childrenInInversePaintOrder: configuration.explicitChildNodes
                    ? linkChildren
                    : null,
              );
            cursor.newChildCache.controls[control.id] = linkNode;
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
      final bool ownsNode = inLink
          ? slice.info.semanticsIdentifier != null
          : slice.info.requiresOwnNode;
      if (!suppressOwnNode && ownsNode) {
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
        if (!inLink) {
          _applyRecognizerToConfiguration(configuration, slice.info.recognizer);
        }
        _applyHiddenFromPaintClip(parentNode, configuration, currentRect);
        final (int pieceIndex, SemanticsNode childNode) = cursor.acquirePiece();
        childNode
          ..updateWith(config: configuration)
          ..rect = currentRect;
        cursor.newChildCache.pieces[pieceIndex] = childNode;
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
