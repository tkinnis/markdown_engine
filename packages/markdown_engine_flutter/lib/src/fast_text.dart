import 'dart:math' as math;
import 'dart:typed_data' show Int32List;
import 'dart:ui'
    as ui
    show
        BoxHeightStyle,
        BoxWidthStyle,
        LineMetrics,
        Offset,
        Paragraph,
        ParagraphBuilder,
        PictureRecorder,
        PlaceholderAlignment,
        TextBox,
        TextHeightBehavior;

import 'package:flutter/foundation.dart'
    show ValueListenable, internal, precisionErrorTolerance, visibleForTesting;
import 'package:flutter/gestures.dart'
    show
        GestureBinding,
        GestureDisposition,
        HitTestTarget,
        OneSequenceGestureRecognizer,
        PointerCancelEvent,
        PointerDeviceKind,
        PointerDownEvent,
        PointerEvent,
        PointerHoverEvent,
        PointerMoveEvent,
        PointerPanZoomEndEvent,
        PointerPanZoomStartEvent,
        PointerPanZoomUpdateEvent,
        PointerScrollEvent,
        PointerSignalEvent,
        PointerUpEvent,
        kPrimaryMouseButton;
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart' show SchedulerBinding, SchedulerPhase;
import 'package:flutter/services.dart'
    show
        CharacterBoundary,
        HardwareKeyboard,
        KeyDownEvent,
        KeyEvent,
        KeyRepeatEvent,
        KeyUpEvent,
        LogicalKeyboardKey,
        MouseCursor,
        MouseTrackerAnnotation,
        ParagraphBoundary,
        PointerEnterEventListener,
        PointerExitEventListener,
        SystemMouseCursors;
import 'package:flutter/widgets.dart';
// ignore: implementation_imports
import 'package:markdown_engine/src/float_hosts.dart' show MarkdownFloatSide;

import 'code_tab_stops.dart'
    show
        applyMarkdownCodeTabStops,
        codeTabStopsAlignsLeft,
        codeTabStopsClearWidth,
        codeTabStopsInsetsLines,
        codeTabStopsMinIntrinsicWidth,
        codeTabStopsReach,
        codeTabStopsReachWidth,
        codeTabStopsReachesPast,
        layoutCodeTabStopsText,
        layoutInlineCodeTabs;
import 'design_values.dart' show defaultFloatGap;
import 'find_highlight.dart';
import 'float_flow.dart'
    show
        DryPlacedFloats,
        FloatBand,
        FloatExclusion,
        FloatExclusions,
        FlowChildLayout,
        MarkdownFlowBox,
        MarkdownFlowConstraints,
        debugFlowBreakAbove,
        debugReceivesNoCrossingFloats,
        decorationExclusionsOf,
        flowChildOf,
        hitTestRowFloats,
        layoutFlowChild,
        maxFloatsPerFlow,
        nextBandFor,
        paintOutsideFloats;
import 'forwarding_canvas.dart' show ForwardingCanvas;
import 'inline_controls.dart'
    show
        InlineControlFocusState,
        InlineRunControl,
        InlineRunGeometrySource,
        InlineRunHitSource,
        InlineRunTables,
        InlineSemanticsNodes,
        assembleInlineSemantics,
        contentOffsetOf,
        contentTextOf,
        layoutOffsetOf,
        shouldAssembleInlineSemantics;
import 'row_repaint.dart'
    show
        DirectAlphabeticBaselineBox,
        MarkdownInlineBlockBox,
        MarkdownLastBaselineBox,
        MarkdownLeastWidthBox,
        markdownDryLastBaselineOf,
        markdownLastBaselineOf,
        markdownLeastWidthOf,
        paintInsideHorizontalScroll;
import 'shifted_runs.dart'
    show
        ShiftedRegion,
        ShiftedRun,
        ShiftedRunCanvas,
        ShiftedRunGeometry,
        activeShiftedRunAt,
        hitsShiftedPaintBounds,
        paintParagraphText,
        queryShiftedBoxes,
        shiftBoxes,
        shiftedCaretDy,
        shiftedRegionAt,
        unshift;
import 'table_span_layout.dart' show RenderMarkdownTableUnit;
import 'text_layout.dart'
    show
        BandedTextInput,
        BandedTextLayout,
        FlowFloat,
        MarkdownMirroredText,
        MarkdownTextLayout,
        ParagraphLayoutInputs,
        RenderParagraphLayout,
        RtlPlaceholderPermutationResult,
        TextPainterLayout,
        collectPlaceholderOffsets,
        computeRtlPlaceholderPermutation,
        configureParagraphPainter,
        hasHardLineWithMultiplePlaceholders,
        hasRtlCodeUnit,
        hasStrongDirInRange,
        isPotentialRtlCodeUnit,
        lineIndexForBox,
        paragraphLayoutMaxWidth,
        permutePlaceholderDimensions,
        placeholderDimensionsEqual,
        rtlBoxesMatchPermutation,
        TextBand;
import 'text_metrics.dart' show FontVerticalMetrics;
import 'theme.dart';

/// Ambient Flutter environment values resolved once at `SliverMarkdownDocument`
/// or `MarkdownView` rather than per-block or per-inline span.
@immutable
final class MarkdownRenderEnvironment {
  /// Creates a [MarkdownRenderEnvironment].
  const MarkdownRenderEnvironment({
    required this.textScaler,
    required this.textDirection,
    required this.selectionRegistrar,
    required this.selectionColor,
    this.selectionMouseCursor,
    required this.locale,
    required this.hasOverlay,
    required this.defaultTextStyle,
    required this.boldText,
    this.lineHeightScaleFactor,
    this.letterSpacing,
    this.wordSpacing,
  });

  /// Resolves all ambient text/selection/directionality properties once from
  /// [context].
  factory MarkdownRenderEnvironment.resolve(BuildContext context) {
    final DefaultTextStyle defaultText = DefaultTextStyle.of(context);
    final SelectionRegistrar? registrar = SelectionContainer.maybeOf(context);
    final DefaultSelectionStyle? selectionStyle = registrar != null
        ? DefaultSelectionStyle.of(context)
        : null;
    final Color? selectionColor = registrar != null
        ? (selectionStyle!.selectionColor ?? DefaultSelectionStyle.defaultColor)
        : null;
    final MouseCursor? selectionMouseCursor = registrar != null
        ? selectionStyle!.mouseCursor
        : null;
    final TextScaler scaler =
        MediaQuery.maybeTextScalerOf(context) ?? TextScaler.noScaling;
    final TextDirection dir =
        Directionality.maybeOf(context) ?? TextDirection.ltr;
    final bool bold = MediaQuery.boldTextOf(context);
    final double? lineHeightScaleFactor =
        MediaQuery.maybeLineHeightScaleFactorOverrideOf(context);
    final double? letterSpacing = MediaQuery.maybeLetterSpacingOverrideOf(
      context,
    );
    final double? wordSpacing = MediaQuery.maybeWordSpacingOverrideOf(context);
    final Locale? locale = Localizations.maybeLocaleOf(context);
    final bool hasOverlay = Overlay.maybeOf(context) != null;
    return MarkdownRenderEnvironment(
      textScaler: scaler,
      textDirection: dir,
      selectionRegistrar: registrar,
      selectionColor: selectionColor,
      selectionMouseCursor: selectionMouseCursor,
      locale: locale,
      hasOverlay: hasOverlay,
      defaultTextStyle: defaultText.style,
      boldText: bold,
      lineHeightScaleFactor: lineHeightScaleFactor,
      letterSpacing: letterSpacing,
      wordSpacing: wordSpacing,
    );
  }

  /// Ambient text scaler.
  final TextScaler textScaler;

  /// Ambient text direction.
  final TextDirection textDirection;

  /// Ambient selection registrar, or `null` when non-selectable.
  final SelectionRegistrar? selectionRegistrar;

  /// Ambient selection highlight color.
  final Color? selectionColor;

  /// Ambient selection mouse cursor override when selectable.
  final MouseCursor? selectionMouseCursor;

  /// Ambient locale.
  final Locale? locale;

  /// Whether an [Overlay] ancestor exists, which the abbreviation tooltip
  /// needs; a change rebuilds the inline text that reads this environment.
  final bool hasOverlay;

  /// Ambient [DefaultTextStyle.style].
  final TextStyle defaultTextStyle;

  /// Ambient `MediaQuery.boldTextOf`.
  final bool boldText;

  /// Optional accessibility line-height override.
  final double? lineHeightScaleFactor;

  /// Optional accessibility letter-spacing override.
  final double? letterSpacing;

  /// Optional accessibility word-spacing override.
  final double? wordSpacing;

  /// Merges [defaultTextStyle], [boldText], and spacing overrides onto
  /// [style], matching `Text.build` semantics.
  TextStyle resolveTextStyle(TextStyle style) {
    TextStyle resolved = style.inherit ? defaultTextStyle.merge(style) : style;
    if (boldText) {
      resolved = resolved.merge(const TextStyle(fontWeight: FontWeight.bold));
    }
    if (lineHeightScaleFactor != null ||
        letterSpacing != null ||
        wordSpacing != null) {
      resolved = resolved.merge(
        TextStyle(
          height: lineHeightScaleFactor,
          letterSpacing: letterSpacing,
          wordSpacing: wordSpacing,
        ),
      );
    }
    return resolved;
  }

  /// Returns a copy with [selectionMouseCursor] replaced (or `this` if
  /// unchanged).
  MarkdownRenderEnvironment withSelectionMouseCursor(MouseCursor? cursor) {
    if (selectionMouseCursor == cursor) {
      return this;
    }
    return MarkdownRenderEnvironment(
      textScaler: textScaler,
      textDirection: textDirection,
      selectionRegistrar: selectionRegistrar,
      selectionColor: selectionColor,
      selectionMouseCursor: cursor,
      locale: locale,
      hasOverlay: hasOverlay,
      defaultTextStyle: defaultTextStyle,
      boldText: boldText,
      lineHeightScaleFactor: lineHeightScaleFactor,
      letterSpacing: letterSpacing,
      wordSpacing: wordSpacing,
    );
  }

  /// Returns a copy registering selectables with [registrar] (or `this` if it
  /// already does).
  MarkdownRenderEnvironment withSelectionRegistrar(
    SelectionRegistrar? registrar,
  ) {
    if (identical(selectionRegistrar, registrar)) {
      return this;
    }
    return MarkdownRenderEnvironment(
      textScaler: textScaler,
      textDirection: textDirection,
      selectionRegistrar: registrar,
      selectionColor: registrar != null ? selectionColor : null,
      selectionMouseCursor: registrar != null ? selectionMouseCursor : null,
      locale: locale,
      hasOverlay: hasOverlay,
      defaultTextStyle: defaultTextStyle,
      boldText: boldText,
      lineHeightScaleFactor: lineHeightScaleFactor,
      letterSpacing: letterSpacing,
      wordSpacing: wordSpacing,
    );
  }

  /// Applies [lineHeightScaleFactor], [letterSpacing], and [wordSpacing]
  /// overrides to nested [TextSpan] children when active.
  TextSpan applySpacingOverrides(TextSpan span) => _applyTextSpacingOverrides(
    lineHeightScaleFactor: lineHeightScaleFactor,
    letterSpacing: letterSpacing,
    wordSpacing: wordSpacing,
    textSpan: span,
  );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MarkdownRenderEnvironment &&
          textScaler == other.textScaler &&
          textDirection == other.textDirection &&
          identical(selectionRegistrar, other.selectionRegistrar) &&
          selectionColor == other.selectionColor &&
          selectionMouseCursor == other.selectionMouseCursor &&
          locale == other.locale &&
          hasOverlay == other.hasOverlay &&
          defaultTextStyle == other.defaultTextStyle &&
          boldText == other.boldText &&
          lineHeightScaleFactor == other.lineHeightScaleFactor &&
          letterSpacing == other.letterSpacing &&
          wordSpacing == other.wordSpacing;

  @override
  int get hashCode => Object.hash(
    textScaler,
    textDirection,
    selectionRegistrar,
    selectionColor,
    selectionMouseCursor,
    locale,
    hasOverlay,
    defaultTextStyle,
    boldText,
    lineHeightScaleFactor,
    letterSpacing,
    wordSpacing,
  );
}

TextSpan _applyTextSpacingOverrides({
  double? lineHeightScaleFactor,
  double? letterSpacing,
  double? wordSpacing,
  required TextSpan textSpan,
}) {
  if (lineHeightScaleFactor == null &&
      letterSpacing == null &&
      wordSpacing == null) {
    return textSpan;
  }
  final TextStyle overrideStyle = TextStyle(
    height: lineHeightScaleFactor,
    letterSpacing: letterSpacing,
    wordSpacing: wordSpacing,
  );
  return _applyOverrideSpan(overrideStyle, textSpan);
}

TextSpan _applyOverrideSpan(TextStyle overrideStyle, TextSpan span) {
  return TextSpan(
    text: span.text,
    children: span.children
        ?.map((InlineSpan child) {
          if (child is TextSpan && child.runtimeType == TextSpan) {
            return _applyOverrideSpan(overrideStyle, child);
          }
          return child;
        })
        .toList(growable: false),
    style: span.style?.merge(overrideStyle) ?? overrideStyle,
    recognizer: span.recognizer,
    mouseCursor: span.mouseCursor,
    onEnter: span.onEnter,
    onExit: span.onExit,
    semanticsLabel: span.semanticsLabel,
    semanticsIdentifier: span.semanticsIdentifier,
    locale: span.locale,
    spellOut: span.spellOut,
  );
}

/// [ranges], content ranges of a leaf with tables [tables], as layout ranges:
/// each start lands after any inserted code unit at its position and each
/// end before one, so a range neither starts nor ends on an inserted unit.
/// Returns [ranges] itself when the leaf holds no inserted unit.
List<(int, int)> _layoutRangesOf(
  InlineRunTables tables,
  List<(int, int)> ranges,
) {
  if (!tables.hasInsertedUnits) {
    return ranges;
  }
  return <(int, int)>[
    for (final (int start, int end) in ranges)
      (
        layoutOffsetOf(tables, start, afterInserted: true),
        layoutOffsetOf(tables, end),
      ),
  ];
}

/// The painted find part of [parts] that holds [offset], if any.
(int, int, Color)? _findPartAt(List<(int, int, Color)>? parts, int offset) {
  if (parts == null) {
    return null;
  }
  for (final (int, int, Color) part in parts) {
    if (part.$1 > offset) {
      break;
    }
    if (offset < part.$2) {
      return part;
    }
  }
  return null;
}

/// The colour the glyph at [offset] of [span] is drawn with: the colour of
/// the innermost `foreground` paint that encloses it, else its innermost text
/// colour, as the paragraph builder resolves them.
Color? _paintedTextColorAt(InlineSpan span, int offset) {
  int at = 0;
  Color? found;
  bool visit(InlineSpan node, Color? color, Color? foreground) {
    if (node is! TextSpan) {
      at += node is PlaceholderSpan
          ? 1
          : node.toPlainText(includeSemanticsLabels: false).length;
      return at > offset;
    }
    final TextStyle? style = node.style;
    final Color? nodeColor = style?.color ?? color;
    final Color? nodeForeground = style?.foreground?.color ?? foreground;
    final String? text = node.text;
    if (text != null) {
      if (offset < at + text.length) {
        found = nodeForeground ?? nodeColor;
        return true;
      }
      at += text.length;
    }
    for (final InlineSpan child in node.children ?? const <InlineSpan>[]) {
      if (visit(child, nodeColor, nodeForeground)) {
        return true;
      }
    }
    return false;
  }

  visit(span, null, null);
  return found;
}

/// Package-internal view of a render object that draws a block's text, used to
/// paint find highlights and to map a selection onto a block's rendered text.
///
/// Every offset and range on this interface is a content offset: an index into
/// [leafText], which holds no code unit the engine inserted into the leaf's
/// layout text. The leaf converts each range to layout offsets once, inside
/// the method that takes it.
abstract interface class MarkdownTextLeaf {
  /// The content text of the leaf: the text it paints, with U+FFFC for each
  /// inline widget and without the code units the engine inserted (such as
  /// the directional marks around an inline widget).
  String get leafText;

  /// The content offsets of the leaf's placeholders in [leafText], strictly
  /// ascending: one for each inline widget the leaf draws, in the order of
  /// its render children.
  ///
  /// A run the engine's inline builders build records them
  /// ([InlineRunTables.placeholderOffsets]), so a U+FFFC the author typed is
  /// text here, never a placeholder. A leaf that draws no inline widget has
  /// none. Only a leaf whose run was built elsewhere, such as a builder's
  /// [MarkdownRichText.rich] around an inline widget, has every U+FFFC of
  /// its text taken as a placeholder.
  List<int> get leafPlaceholders;

  /// Whether the leaf draws block content, as opposed to chrome such as a list
  /// marker, a code-block badge or a copy label.
  bool get isContentLeaf;

  /// The leaf's render box.
  RenderBox get leafBox;

  /// Called when the leaf discards its highlight because it was given other
  /// text; set by whoever applied the highlight, `null` otherwise.
  VoidCallback? get onHighlightDropped;
  set onHighlightDropped(VoidCallback? value);

  /// Paints [ranges] (offsets in [leafText]) with the fills of [paint]: the
  /// ranges from [currentIndex] on with [MarkdownFindPaint.current], the ones
  /// before it with [MarkdownFindPaint.match].
  ///
  /// The matched parts take the text and line colour [markdownTextOnFill]
  /// gives for their fill over [MarkdownFindPaint.surface], as
  /// [highlightInlineSpan] states.
  void setHighlightRanges(
    List<(int, int)> ranges,
    int currentIndex,
    MarkdownFindPaint paint,
  );

  /// Removes any highlight, restoring the text the leaf was given.
  void clearHighlightRanges();

  /// The colour the glyph at [offset] (an offset [setHighlightRanges] takes)
  /// is drawn with when a painted find part holds it, else `null`.
  @visibleForTesting
  Color? debugFindTextColorAt(int offset);

  /// The fill of the painted find part that holds [offset] (an offset
  /// [setHighlightRanges] takes), else `null`.
  @visibleForTesting
  Color? debugFindFillAt(int offset);

  /// How many selected find variants the leaf has laid out.
  @visibleForTesting
  int get debugFindVariantLayouts;

  /// Whether the leaf holds a selected find variant.
  @visibleForTesting
  bool get debugHasFindVariant;

  /// The selected find variant the leaf holds, if any.
  @visibleForTesting
  MarkdownMirroredText? get debugFindVariant;

  /// The region X, in the leaf's own coordinates, where the selection over
  /// the find highlight draws the leaf's own text layout; `null` when no
  /// flip piece is selected.
  @visibleForTesting
  List<Rect>? get debugFindRegion;

  /// The leaf's own selection as sorted, disjoint `(start, end)` ranges of
  /// content offsets with `start < end`; empty when nothing in the leaf is
  /// selected. A backward selection is normalised.
  List<(int, int)> selectedRanges();

  /// The rectangle, in the leaf's own coordinates, of the first line box of
  /// `[start, end)` in [leafText], or `null` before the leaf has a layout.
  Rect? textRangeRect(int start, int end);

  /// Whether a highlight is installed.
  bool get hasHighlight;
}

/// Returns the [MarkdownTextLeaf] that [selectable] reads its text from, or
/// `null` for any other [Selectable].
///
/// A fast leaf registers its own selectable; a paragraph host
/// ([MarkdownParagraphHost]) registers the state of its selection container,
/// whose delegate serves the host.
MarkdownTextLeaf? markdownTextLeafOf(Selectable selectable) {
  if (selectable is _MarkdownTextSelectable) {
    return selectable._box;
  }
  return _richDelegateOf(selectable)?._paragraph;
}

/// A render object whose layout readiness, in every build mode, is its own
/// layout flag as well as its attachment and size: [isLayoutClean] is what
/// the release-safe readiness check ([isSelectableLayoutReady]) asks it.
abstract interface class MarkdownLayoutReadiness {
  /// Whether the render object is attached, sized and laid out since its
  /// last change.
  bool get isLayoutClean;
}

/// What a paragraph whose text selection is a delegate over several
/// selectables gives that delegate: the rich paragraph and the flow text
/// ([RenderMarkdownFlowText]) alike.
///
/// The host's own text is selected by its selectable fragments, one per run
/// of text between placeholders, each reporting its selection in the
/// layout offsets of the host's whole text; each placeholder's inline
/// widget registers its own selectables with the same delegate. The
/// delegate reads the host's leaf text and placeholders in content offsets
/// ([MarkdownTextLeaf]), converts through [tables], and finds positions
/// through [getPositionForOffset], in the host's own coordinates.
///
/// The host is bound to the delegate it serves by the widget that builds
/// it, so the delegate reads its host directly.
abstract interface class MarkdownParagraphHost
    implements MarkdownTextLeaf, MarkdownLayoutReadiness {
  /// The host's text layout, through the text-layout seam.
  MarkdownTextLayout get textLayout;

  /// The host's run tables.
  InlineRunTables get tables;

  /// The host's direction.
  TextDirection get textDirection;

  /// The position, in layout offsets, nearest [offset] in the host's own
  /// coordinates.
  TextPosition getPositionForOffset(Offset offset);

  /// Whether [selectable] is one of the host's own selectable fragments.
  bool selectableBelongsToParagraph(Selectable selectable);

  /// The first of the host's children, which draw its placeholders in text
  /// order.
  RenderBox? get firstChild;

  /// The child after [child].
  RenderBox? childAfter(RenderBox child);

  /// Called at the end of each layout of the host.
  VoidCallback? get onDidLayout;
  set onDidLayout(VoidCallback? value);
}

/// The ranges [MarkdownTextLeaf.selectedRanges] reports for a paragraph host
/// whose selection [registrar] holds: its delegate's `selectedBaseRange`, or
/// none.
List<(int, int)> _hostSelectedRanges(SelectionRegistrar? registrar) {
  final (int, int)? range = registrar is _SafeRichTextSelectionContainerDelegate
      ? registrar.selectedBaseRange()
      : null;
  return range == null ? const <(int, int)>[] : <(int, int)>[range];
}

/// The delegate of the paragraph host that registers [selectable], or
/// `null` for any other [Selectable].
///
/// A paragraph host registers the state of its [SelectionContainer], whose
/// delegate selects the host's text and the selectables its inline widgets
/// draw.
_SafeRichTextSelectionContainerDelegate? _richDelegateOf(
  Selectable selectable,
) {
  if (selectable case final State state) {
    final Widget widget = state.widget;
    if (widget is SelectionContainer) {
      final SelectionContainerDelegate? delegate = widget.delegate;
      if (delegate is _SafeRichTextSelectionContainerDelegate) {
        return delegate;
      }
    }
  }
  return null;
}

/// Package-internal capability interface for [Selectable] implementations that
/// expose release-safe layout readiness before screen-order sorting or event
/// dispatch.
abstract interface class MarkdownLayoutAwareSelectable {
  /// Whether the backing [RenderObject] is attached, sized, and clean for
  /// layout queries in debug, profile, and release builds.
  bool get isLayoutReady;
}

bool _isRenderObjectClean(RenderObject ro) {
  if (!ro.attached) {
    return false;
  }
  if (ro is RenderBox && !ro.hasSize) {
    return false;
  }
  if (ro.debugNeedsLayout) {
    return false;
  }
  if (ro case final MarkdownLayoutReadiness readiness
      when !readiness.isLayoutClean) {
    return false;
  }
  return true;
}

bool _isRenderSubtreeLayoutReady(RenderObject root) {
  if (!_isRenderObjectClean(root)) {
    return false;
  }
  // Never descend into RenderViewportBase / RenderSliver so off-screen
  // kept-alive sliver items in _keepAliveBucket do not block viewport-level
  // selection readiness.
  if (root is RenderViewportBase || root is RenderSliver) {
    return true;
  }
  bool ready = true;
  void checkChild(RenderObject child) {
    if (!ready) {
      return;
    }
    if (!_isRenderObjectClean(child)) {
      ready = false;
      return;
    }
    if (child is RenderViewportBase || child is RenderSliver) {
      return;
    }
    child.visitChildren(checkChild);
  }

  root.visitChildren(checkChild);
  return ready;
}

/// Returns whether [selectable] has completed layout cleanly across debug,
/// profile, and release builds and is safe to query for bounding boxes or
/// selection events.
bool isSelectableLayoutReady(Selectable selectable) {
  if (selectable case final MarkdownLayoutAwareSelectable aware) {
    return aware.isLayoutReady;
  }
  if (selectable case final RenderObject ro) {
    return _isRenderSubtreeLayoutReady(ro);
  }
  if (selectable case final State state) {
    if (!state.mounted) {
      return false;
    }
    final RenderObject? ro = state.context.findRenderObject();
    return ro != null && _isRenderSubtreeLayoutReady(ro);
  }
  return true;
}

int _debugRichParagraphsWithCodeTabs = 0;

/// The number of rich paragraphs (the render object of [MarkdownRichText]
/// and of the direct form of [FastMarkdownText]) given a carrier that holds
/// tab offsets ([InlineRunTables.codeTabOffsets]) in assert-enabled builds
/// since the last [debugResetRichParagraphsWithCodeTabs].
///
/// It stays 0: a rich paragraph never lays out tab stops, so a run that
/// holds tab offsets is built as a fast leaf or a [MarkdownFlowText]
/// (`inlineRunLeafOf`), and a rich paragraph given them fails an assertion
/// after counting itself once.
@visibleForTesting
int get debugRichParagraphsWithCodeTabs => _debugRichParagraphsWithCodeTabs;

/// Resets [debugRichParagraphsWithCodeTabs] to `0`.
@visibleForTesting
void debugResetRichParagraphsWithCodeTabs() {
  _debugRichParagraphsWithCodeTabs = 0;
}

final class _SafeRenderParagraph extends RenderParagraph
    implements
        MarkdownParagraphHost,
        InlineRunHitSource,
        MarkdownLastBaselineBox,
        MarkdownLeastWidthBox {
  _SafeRenderParagraph(
    super.text, {
    super.textAlign,
    required super.textDirection,
    super.softWrap,
    super.overflow,
    super.textScaler,
    super.maxLines,
    super.locale,
    super.strutStyle,
    super.textWidthBasis,
    super.textHeightBehavior,
    super.selectionColor,
    super.registrar,
    this._tables = InlineRunTables.empty,
    this._focusedControlId,
    this._focusState,
    this._focusBorderColor = const Color(0xFF000000),
    this._focusBorderWidth = 0.0,
    this._focusBorderRadius = 4.0,
  }) {
    assert(_debugHoldsNoCodeTabs(_tables), _debugCodeTabsMessage);
  }

  static const String _debugCodeTabsMessage =
      'A rich paragraph lays out no tab stops: a run whose tables hold tab '
      'offsets is built by inlineRunLeafOf as a fast leaf or a flow text.';

  /// Whether this paragraph has counted itself in
  /// [debugRichParagraphsWithCodeTabs].
  bool _debugCountedCodeTabs = false;

  /// Whether [tables] holds no tab offsets; a paragraph given them counts
  /// itself in [debugRichParagraphsWithCodeTabs] once.
  bool _debugHoldsNoCodeTabs(InlineRunTables tables) {
    if (tables.codeTabOffsets == null) {
      return true;
    }
    if (!_debugCountedCodeTabs) {
      _debugCountedCodeTabs = true;
      _debugRichParagraphsWithCodeTabs++;
    }
    return false;
  }

  bool _needsLayoutFlag = true;
  @override
  VoidCallback? onDidLayout;
  InlineSpan? _highlightBase;

  /// The active find highlight: its ranges in layout offsets, the index of
  /// the current match and the paint.
  ({List<(int, int)> ranges, int currentIndex, MarkdownFindPaint paint})?
  _highlightRequest;
  List<(int, int, Color)>? _findParts;

  /// The selection over the find highlight, created at the first paint with
  /// a highlight and a selection.
  MarkdownFindSelection? _findSelection;
  InlineRunTables _tables;
  ValueListenable<String?>? _focusedControlId;
  InlineControlFocusState? _focusState;
  Color _focusBorderColor;
  double _focusBorderWidth;
  double _focusBorderRadius;
  InlineSemanticsNodes? _inlineSemanticsCache;
  ShiftedRunGeometry? _shiftedGeometry;
  RenderParagraphLayout? _textLayout;
  int _layoutVersion = 0;
  List<ui.TextBox>? _postSigmaPlaceholderBoxes;
  List<int>? _postSigmaPlaceholderOffsets;
  List<PlaceholderDimensions>? _lastLaidOutPlaceholderDimensions;

  /// Per-paragraph shifted-run and inline-control tables.
  @override
  InlineRunTables get tables => _tables;
  set tables(InlineRunTables value) {
    assert(_debugHoldsNoCodeTabs(value), _debugCodeTabsMessage);
    if (_tables == value) {
      return;
    }
    final bool shiftsChanged = !_tables.sameShifts(value);
    final bool insertedChanged = !_tables.sameInserted(value);
    final bool controlsChanged =
        !_tables.sameControls(value) || insertedChanged;
    final bool placeholdersChanged = !_tables.samePlaceholders(value);
    _tables = value;
    if ((insertedChanged || placeholdersChanged) && _hasCachedRtlPermutation) {
      // The placeholder permutation runs over the scopes the inserted
      // controls open, between the placeholders the run records.
      markNeedsLayout();
    }
    if (shiftsChanged) {
      _shiftedGeometry = null;
      if (isLayoutClean) {
        if (childCount > 0 && _postSigmaPlaceholderBoxes != null) {
          _positionInlineChildrenWithShifts(
            _postSigmaPlaceholderBoxes!,
            _postSigmaPlaceholderOffsets,
          );
        }
        if (registrar != null) {
          _refreshSelectableFragmentsForShiftChange();
        }
      } else if (registrar != null) {
        _deferredShiftSync = _refreshSelectableFragmentsForShiftChange;
      }
      markNeedsPaint();
    }
    if (controlsChanged) {
      markNeedsSemanticsUpdate();
      if (_focusedControlId?.value != null) {
        markNeedsPaint();
      }
    }
  }

  /// Live listenable publishing the focused [InlineRunControl.id] for focus-ring
  /// painting and semantics updates without widget rebuild or text relayout.
  ValueListenable<String?>? get focusedControlId => _focusedControlId;
  set focusedControlId(ValueListenable<String?>? value) {
    if (identical(_focusedControlId, value)) {
      return;
    }
    if (attached) {
      _focusedControlId?.removeListener(_handleFocusedControlChanged);
    }
    _focusedControlId = value;
    if (attached) {
      _focusedControlId?.addListener(_handleFocusedControlChanged);
    }
    markNeedsPaint();
    markNeedsSemanticsUpdate();
  }

  /// Focus query/request bridge backing [assembleInlineSemantics].
  InlineControlFocusState? get focusState => _focusState;
  set focusState(InlineControlFocusState? value) {
    if (identical(_focusState, value)) {
      return;
    }
    _focusState = value;
    markNeedsSemanticsUpdate();
  }

  /// Stroke color painted for focused inline control outlines.
  Color get focusBorderColor => _focusBorderColor;
  set focusBorderColor(Color value) {
    if (_focusBorderColor == value) {
      return;
    }
    _focusBorderColor = value;
    if (_focusedControlId?.value != null) {
      markNeedsPaint();
    }
  }

  /// Stroke width painted for focused inline control outlines.
  double get focusBorderWidth => _focusBorderWidth;
  set focusBorderWidth(double value) {
    if (_focusBorderWidth == value) {
      return;
    }
    _focusBorderWidth = value;
    if (_focusedControlId?.value != null) {
      markNeedsPaint();
    }
  }

  /// Corner radius painted for focused inline control outlines.
  double get focusBorderRadius => _focusBorderRadius;
  set focusBorderRadius(double value) {
    if (_focusBorderRadius == value) {
      return;
    }
    _focusBorderRadius = value;
    if (_focusedControlId?.value != null) {
      markNeedsPaint();
    }
  }

  void _handleFocusedControlChanged() {
    markNeedsPaint();
    markNeedsSemanticsUpdate();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _focusedControlId?.addListener(_handleFocusedControlChanged);
  }

  @override
  void detach() {
    _focusedControlId?.removeListener(_handleFocusedControlChanged);
    super.detach();
  }

  /// Selection work that waited for the next clean layout because a layout
  /// pass was pending when the shifted runs changed.
  VoidCallback? _deferredShiftSync;

  void _runDeferredShiftSync() {
    final VoidCallback? sync = _deferredShiftSync;
    if (sync == null || !attached || !isLayoutClean) {
      return;
    }
    _deferredShiftSync = null;
    sync();
  }

  void _afterFrameIfPainting(VoidCallback callback) {
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      SchedulerBinding.instance.addPostFrameCallback(
        (Duration _) => callback(),
      );
    } else {
      callback();
    }
  }

  void _refreshSelectableFragmentsForShiftChange() {
    final SelectionRegistrar? activeRegistrar = registrar;
    if (activeRegistrar == null || !isLayoutClean) {
      return;
    }
    final (int start, int end)? savedRange =
        activeRegistrar is _SafeRichTextSelectionContainerDelegate
        ? activeRegistrar._captureParagraphSelection(this)
        : null;
    registrar = null;
    registrar = activeRegistrar;
    if (activeRegistrar is! _SafeRichTextSelectionContainerDelegate) {
      return;
    }
    void applyAfterRefresh() {
      if (!attached || !identical(registrar, activeRegistrar)) {
        return;
      }
      if (!isLayoutClean) {
        _deferredShiftSync = () => _afterFrameIfPainting(applyAfterRefresh);
        return;
      }
      activeRegistrar._handleShiftsChanged();
      if (savedRange != null) {
        final (int savedStart, int savedEnd) = savedRange;
        final int len = text.toPlainText(includeSemanticsLabels: false).length;
        if (childCount == 0 && savedStart == 0 && savedEnd == len) {
          activeRegistrar.dispatchSelectionEvent(
            const SelectAllSelectionEvent(),
          );
        } else {
          final bool isReversed = savedStart > savedEnd;
          final Offset? startLocal = _selectionProbeOffset(
            savedStart,
            upstream: isReversed,
          );
          final Offset? endLocal = _selectionProbeOffset(
            savedEnd,
            upstream: !isReversed,
          );
          if (startLocal != null && endLocal != null) {
            activeRegistrar.dispatchSelectionEvent(
              SelectionEdgeUpdateEvent.forStart(
                globalPosition: localToGlobal(startLocal),
              ),
            );
            activeRegistrar.dispatchSelectionEvent(
              SelectionEdgeUpdateEvent.forEnd(
                globalPosition: localToGlobal(endLocal),
              ),
            );
          }
        }
      }
      activeRegistrar.layoutDidChange();
    }

    _afterFrameIfPainting(applyAfterRefresh);
  }

  Offset? _selectionProbeOffset(int offset, {required bool upstream}) {
    final int len = text.toPlainText(includeSemanticsLabels: false).length;
    if (len == 0) {
      return null;
    }
    if (upstream && offset > 0) {
      final int prev = (offset - 1).clamp(0, len - 1);
      final List<ui.TextBox> boxes = getBoxesForSelection(
        TextSelection(baseOffset: prev, extentOffset: prev + 1),
      );
      if (boxes.isNotEmpty) {
        final ui.TextBox box = boxes.last;
        final double inset = math.min(0.25, (box.right - box.left) * 0.25);
        final double x = box.direction == TextDirection.rtl
            ? box.left + inset
            : box.right - inset;
        return Offset(x, (box.top + box.bottom) * 0.5);
      }
    } else if (offset < len) {
      final List<ui.TextBox> boxes = getBoxesForSelection(
        TextSelection(baseOffset: offset, extentOffset: offset + 1),
      );
      if (boxes.isNotEmpty) {
        final ui.TextBox box = boxes.first;
        final double inset = math.min(0.25, (box.right - box.left) * 0.25);
        final double x = box.direction == TextDirection.rtl
            ? box.right - inset
            : box.left + inset;
        return Offset(x, (box.top + box.bottom) * 0.5);
      }
    }
    final TextPosition pos = TextPosition(
      offset: offset.clamp(0, len),
      affinity: upstream ? TextAffinity.upstream : TextAffinity.downstream,
    );
    final Offset caret = getOffsetForCaret(pos, Rect.zero);
    final double height = getFullHeightForCaret(pos);
    return Offset(caret.dx, caret.dy + height * 0.5);
  }

  /// Lazily created [RenderParagraphLayout] over this paragraph's unshifted
  /// (`σ`-routed) geometry.
  @override
  RenderParagraphLayout get textLayout => _textLayout ??= RenderParagraphLayout(
    paragraph: this,
    rawBoxesForSelection: rawBoxesForSelection,
    rawPositionForOffset: rawPositionForOffset,
    rawCaretOffset: rawCaretOffset,
    rawCaretHeight: rawCaretHeight,
    placeholderBoxes: () => _postSigmaPlaceholderBoxes ?? const <ui.TextBox>[],
    placeholderDimensions: () => _lastLaidOutPlaceholderDimensions,
    layoutVersion: () => _layoutVersion,
  );

  bool get debugHasMirrorPainter => _textLayout?.hasMirrorPainter ?? false;

  @override
  double leastWidthFor(double leastTextWidth) => _leastRunWidth(
    firstChild: firstChild,
    childAfter: childAfter,
    oneLine: getMaxIntrinsicWidth(double.infinity),
    leastTextWidth: leastTextWidth,
    layOutLines:
        (
          List<PlaceholderDimensions> dimensions,
          double maxWidth,
          void Function(TextPainter painter) read,
        ) {
          final TextPainter painter = TextPainter(text: text);
          try {
            configureParagraphPainter(
              painter,
              ParagraphLayoutInputs.of(this),
              dimensions: dimensions,
            );
            painter.layout(maxWidth: maxWidth);
            read(painter);
          } finally {
            painter.dispose();
          }
        },
  );

  /// The baseline of the paragraph's last line.
  @override
  double? get lastAlphabeticBaseline {
    final List<ui.LineMetrics> lines = textLayout.lineMetrics;
    return lines.isEmpty ? null : lines.last.baseline;
  }

  /// The baseline of the last line of the text laid out as
  /// [computeDryLayout] lays it out under [constraints].
  @override
  double? computeDryLastAlphabeticBaseline(BoxConstraints constraints) {
    TextPainter? probe = _codeTabStopsPainter();
    final bool codeTabStops = probe != null;
    probe ??= (_dryLastBaselineProbe ??= TextPainter())..text = text;
    if (!codeTabStops) {
      configureParagraphPainter(
        probe,
        ParagraphLayoutInputs.of(this),
        dimensions: null,
      );
    }
    probe.setPlaceholderDimensions(
      layoutInlineChildren(
        constraints.maxWidth,
        ChildLayoutHelper.dryLayoutChild,
        ChildLayoutHelper.getDryBaseline,
      ),
    );
    final double maxWidth = super.softWrap || overflow == TextOverflow.ellipsis
        ? constraints.maxWidth
        : double.infinity;
    if (codeTabStops) {
      layoutCodeTabStopsText(
        probe,
        minWidth: constraints.minWidth,
        maxWidth: maxWidth,
        lineExtent: () => _superMaxIntrinsicWidth(double.infinity),
      );
    } else {
      probe.layout(minWidth: constraints.minWidth, maxWidth: maxWidth);
    }
    final List<ui.LineMetrics> lines = probe.computeLineMetrics();
    return lines.isEmpty ? null : lines.last.baseline;
  }

  ShiftedRunGeometry? _resolveShiftedGeometry() {
    if (_tables.shiftedRuns.isEmpty) {
      return null;
    }
    return _shiftedGeometry ??= ShiftedRunGeometry.compute(
      textLayout,
      _tables.shiftedRuns,
    );
  }

  /// Whether the paragraph is laid out wide enough for each line of its code
  /// text, as `codeTabStopsLayoutWidth` gives the width.
  bool get codeTabStops => _codeTabStops;
  bool _codeTabStops = false;
  set codeTabStops(bool value) {
    if (_codeTabStops == value) {
      return;
    }
    _codeTabStops = value;
    markNeedsLayout();
  }

  /// The width this layout lays its text out at, from
  /// `codeTabStopsReachWidth` or `codeTabStopsClearWidth`, or null for the
  /// width the constraints give.
  double? _codeTabStopsWidth;

  /// Whether the text is laid out at [_codeTabStopsWidth] as a finite width,
  /// which lines aligned to the right or the centre need, since a line that
  /// fills a paragraph laid out at its own width keeps its inset.
  bool _codeTabStopsFinite = false;

  /// Whether this layout reads its own text layout, which it completed
  /// before the read.
  bool _readingCodeTabStopsLayout = false;

  /// Whether an intrinsic height is being measured, at a width of its own, so
  /// [softWrap] is the given one.
  bool _measuringAtOtherConstraints = false;

  /// The painter that measures the intrinsic widths and the dry layout of a
  /// paragraph whose layout [codeTabStops] widens.
  TextPainter? _codeTabStopsProbe;

  /// The painter that measures the dry last baseline of a paragraph that
  /// holds inline widgets ([computeDryLastAlphabeticBaseline]).
  TextPainter? _dryLastBaselineProbe;

  /// The constraints the text is laid out at: the given ones, with both
  /// widths [_codeTabStopsWidth] when the layout sets the paragraph's width
  /// for its lines.
  @override
  BoxConstraints get constraints {
    final BoxConstraints given = super.constraints;
    final double? width = _codeTabStopsWidth;
    return width == null
        ? given
        : BoxConstraints(
            minWidth: width,
            maxWidth: width,
            minHeight: given.minHeight,
            maxHeight: given.maxHeight,
          );
  }

  /// Whether the text wraps at the width of [constraints]: as given, and also
  /// while the layout lays lines aligned to the right or the centre out at a
  /// finite width no line fills, at which no line wraps.
  @override
  bool get softWrap =>
      super.softWrap || (_codeTabStopsFinite && !_measuringAtOtherConstraints);

  T _atOtherConstraints<T>(T Function() measure) {
    final bool outer = _measuringAtOtherConstraints;
    _measuringAtOtherConstraints = true;
    try {
      return measure();
    } finally {
      _measuringAtOtherConstraints = outer;
    }
  }

  @override
  double computeMinIntrinsicHeight(double width) =>
      _atOtherConstraints(() => super.computeMinIntrinsicHeight(width));

  @override
  double computeMaxIntrinsicHeight(double width) =>
      _atOtherConstraints(() => super.computeMaxIntrinsicHeight(width));

  @override
  bool get debugNeedsLayout =>
      !_readingCodeTabStopsLayout && super.debugNeedsLayout;
  List<int>? _remappedPlaceholderOffsets;
  List<ui.TextBox>? _remappedPlaceholderBoxes;

  // Cached neighbour-derived RTL placeholder permutation σ: logical child `i`
  // belongs in SkParagraph placeholder slot `σ[i]`. `null` when the mapping is
  // the identity permutation (or skipped).
  bool _hasCachedRtlPermutation = false;
  InlineSpan? _cachedRtlText;
  TextDirection? _cachedRtlTextDirection;
  double? _cachedRtlMinWidth;
  double? _cachedRtlMaxWidth;
  TextAlign? _cachedRtlTextAlign;
  TextScaler? _cachedRtlTextScaler;
  int? _cachedRtlMaxLines;
  TextOverflow? _cachedRtlOverflow;
  Locale? _cachedRtlLocale;
  StrutStyle? _cachedRtlStrutStyle;
  TextWidthBasis? _cachedRtlTextWidthBasis;
  ui.TextHeightBehavior? _cachedRtlTextHeightBehavior;
  List<PlaceholderDimensions>? _cachedRtlLogicalDims;
  InlineRunTables? _cachedRtlTables;
  List<int>? _cachedRtlPermutation;
  List<int>? _cachedRtlSlotLines;
  List<double>? _cachedRtlLineTops;
  List<double>? _cachedRtlLineBottoms;
  int _debugRtlProbeCount = 0;

  // Per-performLayout transient state bridging layoutInlineChildren and
  // positionInlineChildren.
  bool _inPerformLayout = false;
  bool _inHorizontalIntrinsic = false;
  bool _isRefiningRtlWrap = false;
  bool _needsRtlWrapRefine = false;
  List<int>? _activeRtlPermutation;
  List<PlaceholderDimensions>? _activeRtlLogicalDims;
  List<int>? _activeRtlPlaceholderOffsets;
  bool _pendingRtlLineBoxResolve = false;
  List<PlaceholderDimensions>? _savedTrueLogicalDims;
  List<PlaceholderDimensions>? _savedProbeLogicalDims;
  List<RenderInlineMediaBaselineBox?>? _savedMediaBoxes;
  List<PlaceholderDimensions>? _lineBoxResolvedDims;
  List<int>? _lineBoxFinalSigma;

  @override
  bool get isLayoutClean =>
      attached && hasSize && !_needsLayoutFlag && !debugNeedsLayout;

  @override
  bool get isContentLeaf => true;

  @override
  RenderBox get leafBox => this;

  @override
  VoidCallback? onHighlightDropped;

  @override
  bool get hasHighlight => _highlightBase != null;

  @override
  String get leafText => contentTextOf(
    _tables,
    (_highlightBase ?? text).toPlainText(includeSemanticsLabels: false),
  );

  @override
  List<int> get leafPlaceholders {
    if (childCount == 0) {
      return const <int>[];
    }
    return _tables.placeholderOffsets ?? collectPlaceholderOffsets(leafText);
  }

  /// The layout offsets in [plainText], the paragraph's layout text, of its
  /// placeholders: [leafPlaceholders] mapped past the inserted units that
  /// stand before each one (the flank marks around an inline widget), or,
  /// for a run whose placeholders were not recorded, every U+FFFC of
  /// [plainText].
  List<int> _placeholderLayoutOffsets(String plainText) {
    if (childCount == 0) {
      return const <int>[];
    }
    final Int32List? recorded = _tables.placeholderOffsets;
    if (recorded == null) {
      return collectPlaceholderOffsets(plainText);
    }
    return <int>[
      for (int i = 0; i < recorded.length; i++)
        layoutOffsetOf(_tables, recorded[i], afterInserted: true),
    ];
  }

  @override
  set text(InlineSpan value) {
    final InlineSpan? base = _highlightBase;
    if (base != null) {
      if (identical(base, value) ||
          base.compareTo(value) == RenderComparison.identical) {
        return;
      }
      _highlightBase = null;
      _highlightRequest = null;
      _findParts = null;
      // Text equal to the highlighted span asks for no paint, so the variant
      // is released here.
      _findSelection?.discard();
      super.text = value;
      onHighlightDropped?.call();
      return;
    }
    super.text = value;
  }

  @override
  void setHighlightRanges(
    List<(int, int)> ranges,
    int currentIndex,
    MarkdownFindPaint paint,
  ) {
    final InlineSpan base = _highlightBase ?? text;
    final List<(int, int)> layoutRanges = _layoutRangesOf(_tables, ranges);
    final ({InlineSpan span, List<(int, int, Color)> parts}) next =
        highlightInlineSpan(base, layoutRanges, currentIndex, paint);
    if (identical(next.span, base)) {
      clearHighlightRanges();
      return;
    }
    _highlightBase = base;
    _highlightRequest = (
      ranges: layoutRanges,
      currentIndex: currentIndex,
      paint: paint,
    );
    _findParts = next.parts;
    _findSelection?.discard();
    super.text = next.span;
  }

  @override
  void clearHighlightRanges() {
    _highlightRequest = null;
    _findParts = null;
    _findSelection?.discard();
    final InlineSpan? base = _highlightBase;
    if (base != null) {
      _highlightBase = null;
      super.text = base;
    }
  }

  /// Reads the glyph colour through the same flip parts, pieces and region
  /// X as [paint], so a selected flipping glyph reports the variant's colour.
  @override
  Color? debugFindTextColorAt(int offset) {
    final int at = layoutOffsetOf(_tables, offset, afterInserted: true);
    final MarkdownFindHighlight? highlight = _findHighlight;
    if (highlight == null || _findPartAt(_findParts, at) == null) {
      return null;
    }
    final List<Rect>? region = _findRegion(highlight);
    if (region == null) {
      return _paintedTextColorAt(text, at);
    }
    final List<ui.TextBox> glyph = _findDisplayBoxes(at, at + 1);
    final bool own =
        glyph.isNotEmpty &&
        region.any((Rect r) => r.contains(glyph.first.toRect().center));
    return _paintedTextColorAt(
      own ? text : _findSelection!.variantSpanFor(highlight, selectionColor!),
      at,
    );
  }

  @override
  Color? debugFindFillAt(int offset) => _findPartAt(
    _findParts,
    layoutOffsetOf(_tables, offset, afterInserted: true),
  )?.$3;

  /// The find highlight the paragraph's text holds, or `null` without one.
  MarkdownFindHighlight? get _findHighlight {
    final ({
      List<(int, int)> ranges,
      int currentIndex,
      MarkdownFindPaint paint,
    })?
    request = _highlightRequest;
    final InlineSpan? base = _highlightBase;
    final List<(int, int, Color)>? parts = _findParts;
    if (request == null || base == null || parts == null || parts.isEmpty) {
      return null;
    }
    return (
      base: base,
      ranges: request.ranges,
      currentIndex: request.currentIndex,
      paint: request.paint,
      parts: parts,
    );
  }

  /// The display boxes of the layout range `[start, end)` at the height of
  /// their lines: `σ`-routed, with the shifted runs applied.
  List<ui.TextBox> _findDisplayBoxes(int start, int end) =>
      getBoxesForSelection(
        TextSelection(baseOffset: start, extentOffset: end),
        boxHeightStyle: ui.BoxHeightStyle.max,
      );

  /// The selected ranges in layout offsets, with the find highlight [paint]
  /// and the debug colour reader read them through.
  List<(int, int)> _selectedLayoutRanges() =>
      _layoutRangesOf(_tables, selectedRanges());

  /// The region X of the selection over the find highlight [highlight], or
  /// `null` when no flip piece is selected.
  List<Rect>? _findRegion(MarkdownFindHighlight highlight) {
    final List<(int, int)> selected = _selectedLayoutRanges();
    if (selected.isEmpty) {
      return null;
    }
    return (_findSelection ??= MarkdownFindSelection()).regionFor(
      highlight: highlight,
      selectionColor: selectionColor,
      selected: selected,
      layoutVersion: _layoutVersion,
      boxes: _findDisplayBoxes,
    );
  }

  /// What [paint] draws for the selection over the find highlight, or `null`
  /// when no flip piece is selected, which releases the variant.
  MarkdownFindSelectionDraw? _resolveFindSelection() {
    final MarkdownFindHighlight? highlight = _findHighlight;
    final List<(int, int)> selected = highlight == null
        ? const <(int, int)>[]
        : _selectedLayoutRanges();
    if (highlight == null || selected.isEmpty) {
      _findSelection?.discard();
      return null;
    }
    return (_findSelection ??= MarkdownFindSelection()).resolve(
      highlight: highlight,
      selectionColor: selectionColor,
      selected: selected,
      layoutVersion: _layoutVersion,
      layout: textLayout,
      boxes: _findDisplayBoxes,
    );
  }

  /// Advances the layout version after a change to the paragraph's text
  /// layout, which releases the selected find variant laid out for the old
  /// one.
  void _textLayoutChanged() {
    _layoutVersion++;
    _findSelection?.discard();
  }

  @override
  set selectionColor(Color? value) {
    if (value != selectionColor) {
      _findSelection?.discard();
    }
    super.selectionColor = value;
  }

  @override
  @visibleForTesting
  int get debugFindVariantLayouts =>
      _findSelection?.debugFindVariantLayouts ?? 0;

  @override
  @visibleForTesting
  bool get debugHasFindVariant => _findSelection?.hasVariant ?? false;

  @override
  @visibleForTesting
  MarkdownMirroredText? get debugFindVariant => _findSelection?.debugVariant;

  @override
  @visibleForTesting
  List<Rect>? get debugFindRegion {
    final MarkdownFindHighlight? highlight = _findHighlight;
    return highlight == null ? null : _findRegion(highlight);
  }

  /// The selection the registrar delegate holds for this paragraph, read
  /// through its `selectedBaseRange`; empty with no such registrar.
  @override
  List<(int, int)> selectedRanges() => _hostSelectedRanges(registrar);

  @override
  Rect? textRangeRect(int start, int end) {
    if (!attached || !hasSize || end <= start) {
      return null;
    }
    final List<ui.TextBox> boxes = getBoxesForSelection(
      TextSelection(
        baseOffset: layoutOffsetOf(_tables, start, afterInserted: true),
        extentOffset: layoutOffsetOf(_tables, end),
      ),
    );
    return boxes.isEmpty ? null : boxes.first.toRect();
  }

  @override
  set textAlign(TextAlign value) {
    final bool changed = textAlign != value;
    super.textAlign = value;
    if (changed) {
      _shiftedGeometry = null;
      _textLayoutChanged();
      if (childCount >= 2) {
        markNeedsLayout();
      }
    }
  }

  /// Unshifted (`σ`-routed) box query backing [RenderParagraphLayout].
  List<ui.TextBox> rawBoxesForSelection(
    TextSelection selection, {
    ui.BoxHeightStyle boxHeightStyle = ui.BoxHeightStyle.tight,
    ui.BoxWidthStyle boxWidthStyle = ui.BoxWidthStyle.tight,
  }) {
    final List<int>? phOffsets = _remappedPlaceholderOffsets;
    final List<ui.TextBox>? phBoxes = _remappedPlaceholderBoxes;
    if (phOffsets == null || phBoxes == null || !selection.isValid) {
      return super.getBoxesForSelection(
        selection,
        boxHeightStyle: boxHeightStyle,
        boxWidthStyle: boxWidthStyle,
      );
    }
    assert(!debugNeedsLayout);
    final int selStart = selection.start;
    final int selEnd = selection.end;
    if (selEnd <= selStart) {
      return super.getBoxesForSelection(
        selection,
        boxHeightStyle: boxHeightStyle,
        boxWidthStyle: boxWidthStyle,
      );
    }
    bool overlapsPlaceholder = false;
    for (int i = 0; i < phOffsets.length; i++) {
      final int ph = phOffsets[i];
      if (ph >= selStart && ph < selEnd) {
        overlapsPlaceholder = true;
        break;
      }
    }
    if (!overlapsPlaceholder) {
      return super.getBoxesForSelection(
        selection,
        boxHeightStyle: boxHeightStyle,
        boxWidthStyle: boxWidthStyle,
      );
    }
    final List<ui.TextBox> out = <ui.TextBox>[];
    int cursor = selStart;
    for (int i = 0; i < phOffsets.length; i++) {
      final int ph = phOffsets[i];
      if (ph < selStart) {
        continue;
      }
      if (ph >= selEnd) {
        break;
      }
      if (ph > cursor) {
        out.addAll(
          super.getBoxesForSelection(
            TextSelection(baseOffset: cursor, extentOffset: ph),
            boxHeightStyle: boxHeightStyle,
            boxWidthStyle: boxWidthStyle,
          ),
        );
      }
      out.add(phBoxes[i]);
      cursor = ph + 1;
    }
    if (cursor < selEnd) {
      out.addAll(
        super.getBoxesForSelection(
          TextSelection(baseOffset: cursor, extentOffset: selEnd),
          boxHeightStyle: boxHeightStyle,
          boxWidthStyle: boxWidthStyle,
        ),
      );
    }
    return out;
  }

  /// Unshifted position lookup backing [RenderParagraphLayout].
  TextPosition rawPositionForOffset(Offset offset) =>
      super.getPositionForOffset(offset);

  /// Unshifted (`σ`-routed) caret offset backing [RenderParagraphLayout].
  Offset rawCaretOffset(TextPosition position, Rect caretPrototype) {
    final List<int>? phOffsets = _remappedPlaceholderOffsets;
    final List<ui.TextBox>? phBoxes = _remappedPlaceholderBoxes;
    if (phOffsets != null && phBoxes != null) {
      for (int i = 0; i < phOffsets.length; i++) {
        if (phOffsets[i] == position.offset) {
          final ui.TextBox box = phBoxes[i];
          final double x = box.direction == TextDirection.rtl
              ? box.right
              : box.left;
          return Offset(x, box.top);
        }
      }
    }
    return super.getOffsetForCaret(position, caretPrototype);
  }

  /// Unshifted (`σ`-routed) caret height backing [RenderParagraphLayout].
  double rawCaretHeight(TextPosition position) {
    final List<int>? phOffsets = _remappedPlaceholderOffsets;
    final List<ui.TextBox>? phBoxes = _remappedPlaceholderBoxes;
    if (phOffsets != null && phBoxes != null) {
      for (int i = 0; i < phOffsets.length; i++) {
        if (phOffsets[i] == position.offset) {
          final ui.TextBox box = phBoxes[i];
          return box.bottom - box.top;
        }
      }
    }
    return super.getFullHeightForCaret(position);
  }

  @override
  List<ui.TextBox> getBoxesForSelection(
    TextSelection selection, {
    ui.BoxHeightStyle boxHeightStyle = ui.BoxHeightStyle.tight,
    ui.BoxWidthStyle boxWidthStyle = ui.BoxWidthStyle.tight,
  }) {
    if (_tables.shiftedRuns.isEmpty ||
        !selection.isValid ||
        selection.isCollapsed) {
      return rawBoxesForSelection(
        selection,
        boxHeightStyle: boxHeightStyle,
        boxWidthStyle: boxWidthStyle,
      );
    }
    return queryShiftedBoxes(
      selection: selection,
      runs: _tables.shiftedRuns,
      textScaler: textScaler,
      rawBoxesForSelection: (TextSelection range) => rawBoxesForSelection(
        range,
        boxHeightStyle: boxHeightStyle,
        boxWidthStyle: boxWidthStyle,
      ),
    );
  }

  @override
  TextPosition getPositionForOffset(Offset offset) {
    if (_tables.shiftedRuns.isEmpty) {
      return rawPositionForOffset(offset);
    }
    final Offset unshifted = unshift(offset, _resolveShiftedGeometry());
    return rawPositionForOffset(unshifted);
  }

  @override
  Offset getOffsetForCaret(TextPosition position, Rect caretPrototype) {
    final Offset raw = rawCaretOffset(position, caretPrototype);
    if (_tables.shiftedRuns.isEmpty) {
      return raw;
    }
    final double dy = shiftedCaretDy(_tables.shiftedRuns, position, textScaler);
    return dy == 0.0 ? raw : raw.translate(0.0, dy);
  }

  @override
  double getFullHeightForCaret(TextPosition position) =>
      rawCaretHeight(position);

  @override
  void markNeedsLayout() {
    _needsLayoutFlag = true;
    _shiftedGeometry = null;
    _textLayoutChanged();
    _remappedPlaceholderOffsets = null;
    _remappedPlaceholderBoxes = null;
    _postSigmaPlaceholderBoxes = null;
    _postSigmaPlaceholderOffsets = null;
    _lastLaidOutPlaceholderDimensions = null;
    _codeTabStopsWidth = null;
    _codeTabStopsFinite = false;
    super.markNeedsLayout();
  }

  @override
  void systemFontsDidChange() {
    _needsLayoutFlag = true;
    _shiftedGeometry = null;
    _textLayoutChanged();
    _remappedPlaceholderOffsets = null;
    _remappedPlaceholderBoxes = null;
    _postSigmaPlaceholderBoxes = null;
    _postSigmaPlaceholderOffsets = null;
    _lastLaidOutPlaceholderDimensions = null;
    _invalidateRtlPermutationCache();
    super.systemFontsDidChange();
  }

  void _invalidateRtlPermutationCache() {
    _hasCachedRtlPermutation = false;
    _cachedRtlText = null;
    _cachedRtlTextDirection = null;
    _cachedRtlMinWidth = null;
    _cachedRtlMaxWidth = null;
    _cachedRtlTextAlign = null;
    _cachedRtlTextScaler = null;
    _cachedRtlMaxLines = null;
    _cachedRtlOverflow = null;
    _cachedRtlLocale = null;
    _cachedRtlStrutStyle = null;
    _cachedRtlTextWidthBasis = null;
    _cachedRtlTextHeightBehavior = null;
    _cachedRtlLogicalDims = null;
    _cachedRtlTables = null;
    _cachedRtlPermutation = null;
    _cachedRtlSlotLines = null;
    _cachedRtlLineTops = null;
    _cachedRtlLineBottoms = null;
  }

  double _effectiveMaxLayoutWidth(double maxWidth) =>
      paragraphLayoutMaxWidth(this, maxWidth);

  bool _matchesRtlPermutationCache({
    required double minWidth,
    required double maxWidth,
    required List<PlaceholderDimensions> logicalDims,
  }) {
    if (!_hasCachedRtlPermutation) {
      return false;
    }
    final InlineSpan? cachedText = _cachedRtlText;
    if (cachedText == null) {
      return false;
    }
    if (!identical(cachedText, text) &&
        cachedText.compareTo(text) == RenderComparison.layout) {
      return false;
    }
    return _cachedRtlTextDirection == textDirection &&
        _cachedRtlMinWidth == minWidth &&
        _cachedRtlMaxWidth == maxWidth &&
        _cachedRtlTextAlign == textAlign &&
        _cachedRtlTextScaler == textScaler &&
        _cachedRtlMaxLines == maxLines &&
        _cachedRtlOverflow == overflow &&
        _cachedRtlLocale == locale &&
        _cachedRtlStrutStyle == strutStyle &&
        _cachedRtlTextWidthBasis == textWidthBasis &&
        _cachedRtlTextHeightBehavior == textHeightBehavior &&
        placeholderDimensionsEqual(_cachedRtlLogicalDims, logicalDims) &&
        (_cachedRtlTables?.sameInserted(_tables) ?? false) &&
        (_cachedRtlTables?.samePlaceholders(_tables) ?? false);
  }

  void _storeRtlPermutationCache({
    required double minWidth,
    required double maxWidth,
    required List<PlaceholderDimensions> logicalDims,
    required RtlPlaceholderPermutationResult result,
  }) {
    _hasCachedRtlPermutation = true;
    _cachedRtlText = text;
    _cachedRtlTextDirection = textDirection;
    _cachedRtlMinWidth = minWidth;
    _cachedRtlMaxWidth = maxWidth;
    _cachedRtlTextAlign = textAlign;
    _cachedRtlTextScaler = textScaler;
    _cachedRtlMaxLines = maxLines;
    _cachedRtlOverflow = overflow;
    _cachedRtlLocale = locale;
    _cachedRtlStrutStyle = strutStyle;
    _cachedRtlTextWidthBasis = textWidthBasis;
    _cachedRtlTextHeightBehavior = textHeightBehavior;
    _cachedRtlLogicalDims = List<PlaceholderDimensions>.of(
      logicalDims,
      growable: false,
    );
    _cachedRtlTables = _tables;
    _cachedRtlPermutation = result.permutation;
    _cachedRtlSlotLines = result.slotLines;
    _cachedRtlLineTops = result.lineTops;
    _cachedRtlLineBottoms = result.lineBottoms;
  }

  List<int>? _resolveRtlPermutationForDims({
    required double maxWidth,
    required List<PlaceholderDimensions> logicalDims,
  }) {
    if (logicalDims.length < 2) {
      if (_hasCachedRtlPermutation) {
        _invalidateRtlPermutationCache();
      }
      _activeRtlPermutation = null;
      _activeRtlLogicalDims = null;
      _activeRtlPlaceholderOffsets = null;
      return null;
    }

    final String plainText = text.toPlainText(includeSemanticsLabels: false);
    final List<int> placeholderOffsets =
        textDirection != TextDirection.rtl && !hasRtlCodeUnit(plainText)
        ? const <int>[]
        : _placeholderLayoutOffsets(plainText);
    if (!hasHardLineWithMultiplePlaceholders(plainText, placeholderOffsets)) {
      if (_hasCachedRtlPermutation) {
        _invalidateRtlPermutationCache();
      }
      _activeRtlPermutation = null;
      _activeRtlLogicalDims = null;
      _activeRtlPlaceholderOffsets = null;
      return null;
    }

    if (placeholderOffsets.length != logicalDims.length) {
      if (_hasCachedRtlPermutation) {
        _invalidateRtlPermutationCache();
      }
      _activeRtlPermutation = null;
      _activeRtlLogicalDims = null;
      _activeRtlPlaceholderOffsets = null;
      return null;
    }

    final double effectiveMaxWidth = _effectiveMaxLayoutWidth(maxWidth);
    final double effectiveMinWidth = constraints.minWidth;
    final List<int>? sigma;
    if (_matchesRtlPermutationCache(
      minWidth: effectiveMinWidth,
      maxWidth: effectiveMaxWidth,
      logicalDims: logicalDims,
    )) {
      sigma = _cachedRtlPermutation;
    } else {
      final RtlPlaceholderPermutationResult result = _probeRtlPermutation(
        plainText: plainText,
        placeholderOffsets: placeholderOffsets,
        probeDims: logicalDims,
        minWidth: effectiveMinWidth,
        maxWidth: effectiveMaxWidth,
      );
      _storeRtlPermutationCache(
        minWidth: effectiveMinWidth,
        maxWidth: effectiveMaxWidth,
        logicalDims: logicalDims,
        result: result,
      );
      sigma = result.permutation;
    }

    _activeRtlPermutation = sigma;
    _activeRtlLogicalDims = logicalDims;
    _activeRtlPlaceholderOffsets = placeholderOffsets;
    return sigma;
  }

  List<int>? _dryRtlPermutation({
    required double maxWidth,
    required List<PlaceholderDimensions> logicalDims,
  }) {
    if (logicalDims.length < 2) {
      return null;
    }
    final String plainText = text.toPlainText(includeSemanticsLabels: false);
    if (textDirection != TextDirection.rtl && !hasRtlCodeUnit(plainText)) {
      return null;
    }
    final List<int> placeholderOffsets = _placeholderLayoutOffsets(plainText);
    if (!hasHardLineWithMultiplePlaceholders(plainText, placeholderOffsets) ||
        placeholderOffsets.length != logicalDims.length) {
      return null;
    }
    return _probeRtlPermutation(
      plainText: plainText,
      placeholderOffsets: placeholderOffsets,
      probeDims: logicalDims,
      minWidth: 0.0,
      maxWidth: _effectiveMaxLayoutWidth(maxWidth),
    ).permutation;
  }

  bool _hasLineBoxAlignedInlineMedia() {
    RenderBox? child = firstChild;
    while (child != null) {
      final RenderInlineMediaBaselineBox? mediaBox =
          _findInlineMediaBaselineBox(child);
      if (mediaBox != null && mediaBox.isLineBoxAligned) {
        return true;
      }
      child = childAfter(child);
    }
    return false;
  }

  static double? _noChildBaseline(
    RenderBox child,
    BoxConstraints constraints,
    TextBaseline baseline,
  ) => null;

  double _superMaxIntrinsicWidth(double height) {
    final bool outer = _inHorizontalIntrinsic;
    _inHorizontalIntrinsic = true;
    try {
      return super.computeMaxIntrinsicWidth(height);
    } finally {
      _inHorizontalIntrinsic = outer;
    }
  }

  List<PlaceholderDimensions> _recordLaidOutDims(
    List<PlaceholderDimensions> dims,
  ) {
    _lastLaidOutPlaceholderDimensions = dims;
    return dims;
  }

  @override
  List<PlaceholderDimensions> layoutInlineChildren(
    double maxWidth,
    ChildLayouter layoutChild,
    ChildBaselineGetter getChildBaseline,
  ) {
    if (_inPerformLayout && _lineBoxResolvedDims != null) {
      final List<PlaceholderDimensions> resolved = _lineBoxResolvedDims!;
      final List<int>? sigma = _lineBoxFinalSigma;
      _activeRtlPermutation = sigma;
      _activeRtlLogicalDims = resolved;
      return _recordLaidOutDims(
        sigma == null
            ? resolved
            : permutePlaceholderDimensions(resolved, sigma),
      );
    }

    final ChildBaselineGetter effectiveBaselineGetter;
    if (_inPerformLayout) {
      effectiveBaselineGetter = getChildBaseline;
    } else if (_inHorizontalIntrinsic) {
      effectiveBaselineGetter = _noChildBaseline;
    } else {
      effectiveBaselineGetter =
          (RenderBox child, BoxConstraints constraints, TextBaseline baseline) {
            try {
              return getChildBaseline(child, constraints, baseline);
            } on FlutterError {
              return null;
            }
          };
    }

    final List<PlaceholderDimensions> logicalDims = super.layoutInlineChildren(
      maxWidth,
      layoutChild,
      effectiveBaselineGetter,
    );
    if (!_inPerformLayout && _inHorizontalIntrinsic) {
      return logicalDims;
    }

    if (logicalDims.isNotEmpty && _hasLineBoxAlignedInlineMedia()) {
      final int count = logicalDims.length;
      final List<RenderInlineMediaBaselineBox?> mediaBoxes =
          List<RenderInlineMediaBaselineBox?>.filled(count, null);
      final List<PlaceholderDimensions> probeDims =
          List<PlaceholderDimensions>.of(logicalDims, growable: false);
      RenderBox? child = firstChild;
      for (int i = 0; i < count && child != null; i++) {
        final RenderInlineMediaBaselineBox? mediaBox =
            _findInlineMediaBaselineBox(child);
        mediaBoxes[i] = mediaBox;
        if (mediaBox != null && mediaBox.isLineBoxAligned) {
          probeDims[i] = PlaceholderDimensions(
            size: Size(logicalDims[i].size.width, 0.0),
            alignment: ui.PlaceholderAlignment.baseline,
            baseline: TextBaseline.alphabetic,
            baselineOffset: 0.0,
          );
        }
        child = childAfter(child);
      }

      if (!_inPerformLayout) {
        final List<int>? sigma = _dryRtlPermutation(
          maxWidth: maxWidth,
          logicalDims: probeDims,
        );
        final List<PlaceholderDimensions> resolved = _resolveLineBoxDimensions(
          trueDims: logicalDims,
          probeDims: probeDims,
          mediaBoxes: mediaBoxes,
          sigma: sigma,
          minWidth: 0.0,
          maxWidth: _effectiveMaxLayoutWidth(maxWidth),
          commit: false,
        );
        return sigma == null
            ? resolved
            : permutePlaceholderDimensions(resolved, sigma);
      }

      final List<int>? sigma = _resolveRtlPermutationForDims(
        maxWidth: maxWidth,
        logicalDims: probeDims,
      );
      if (sigma == null) {
        return _recordLaidOutDims(
          _resolveLineBoxDimensions(
            trueDims: logicalDims,
            probeDims: probeDims,
            mediaBoxes: mediaBoxes,
            sigma: null,
            minWidth: constraints.minWidth,
            maxWidth: _effectiveMaxLayoutWidth(maxWidth),
            commit: true,
          ),
        );
      }

      _pendingRtlLineBoxResolve = true;
      _savedTrueLogicalDims = logicalDims;
      _savedProbeLogicalDims = probeDims;
      _savedMediaBoxes = mediaBoxes;
      return _recordLaidOutDims(permutePlaceholderDimensions(probeDims, sigma));
    }

    if (!_inPerformLayout) {
      return logicalDims;
    }

    final List<int>? sigma = _resolveRtlPermutationForDims(
      maxWidth: maxWidth,
      logicalDims: logicalDims,
    );
    if (sigma == null) {
      return _recordLaidOutDims(logicalDims);
    }
    return _recordLaidOutDims(permutePlaceholderDimensions(logicalDims, sigma));
  }

  void _positionInlineChildrenWithShifts(
    List<ui.TextBox> unshiftedBoxes,
    List<int>? knownOffsets,
  ) {
    if (_tables.shiftedRuns.isEmpty || unshiftedBoxes.isEmpty) {
      super.positionInlineChildren(unshiftedBoxes);
      return;
    }
    final List<int> offsets =
        knownOffsets ??
        (_postSigmaPlaceholderOffsets = _placeholderLayoutOffsets(
          text.toPlainText(includeSemanticsLabels: false),
        ));
    final List<ui.TextBox> positioned = List<ui.TextBox>.generate(
      unshiftedBoxes.length,
      (int i) {
        final ui.TextBox box = unshiftedBoxes[i];
        if (i < offsets.length) {
          final ShiftedRun? run = activeShiftedRunAt(
            _tables.shiftedRuns,
            offsets[i],
          );
          if (run != null) {
            final double dy = run.resolveDy(textScaler);
            if (dy != 0.0) {
              return ui.TextBox.fromLTRBD(
                box.left,
                box.top + dy,
                box.right,
                box.bottom + dy,
                box.direction,
              );
            }
          }
        }
        return box;
      },
      growable: false,
    );
    super.positionInlineChildren(positioned);
  }

  @override
  void positionInlineChildren(List<ui.TextBox> boxes) {
    final List<int>? sigma = _activeRtlPermutation;
    final List<PlaceholderDimensions>? logicalDims = _activeRtlLogicalDims;
    final List<int>? phOffsets = _activeRtlPlaceholderOffsets;
    if (!_inPerformLayout ||
        sigma == null ||
        logicalDims == null ||
        phOffsets == null) {
      final List<ui.TextBox> logicalBoxes = boxes.isEmpty
          ? const <ui.TextBox>[]
          : List<ui.TextBox>.of(boxes, growable: false);
      _postSigmaPlaceholderBoxes = logicalBoxes;
      _postSigmaPlaceholderOffsets = null;
      _positionInlineChildrenWithShifts(logicalBoxes, null);
      return;
    }

    if (!_isRefiningRtlWrap &&
        !rtlBoxesMatchPermutation(
          boxes: boxes,
          sigma: sigma,
          logicalDims: logicalDims,
          slotLines: _cachedRtlSlotLines,
          lineTops: _cachedRtlLineTops,
          lineBottoms: _cachedRtlLineBottoms,
        )) {
      _needsRtlWrapRefine = true;
      return;
    }

    final int count = math.min(boxes.length, sigma.length);
    final List<ui.TextBox> logicalBoxes = List<ui.TextBox>.generate(count, (
      int i,
    ) {
      final int slotIndex = sigma[i];
      return slotIndex >= 0 && slotIndex < boxes.length
          ? boxes[slotIndex]
          : boxes[i];
    }, growable: false);

    final List<int> remappedOffsets = phOffsets.sublist(0, count);
    _remappedPlaceholderOffsets = remappedOffsets;
    _remappedPlaceholderBoxes = logicalBoxes;
    _postSigmaPlaceholderBoxes = logicalBoxes;
    _postSigmaPlaceholderOffsets = remappedOffsets;
    _positionInlineChildrenWithShifts(logicalBoxes, remappedOffsets);
  }

  @override
  void performLayout() {
    assert(debugReceivesNoCrossingFloats(constraints));
    _codeTabStopsWidth = null;
    _codeTabStopsFinite = false;
    if (!_codeTabStops || !codeTabStopsInsetsLines(text)) {
      _layoutParagraph();
    } else if (codeTabStopsAlignsLeft(textAlign, textDirection)) {
      _layoutParagraph();
      final BoxConstraints given = super.constraints;
      final double? width = _readCodeTabStopsLayout(
        () => codeTabStopsReachWidth(
          text,
          boxes: getBoxesForSelection,
          width: size.width,
          minWidth: given.minWidth,
          maxWidth: given.maxWidth,
        ),
      );
      if (width != null) {
        _codeTabStopsWidth = width;
        _layoutParagraph();
      }
    } else {
      _layoutClearOfInsets();
    }
    _needsLayoutFlag = false;
    if (_deferredShiftSync != null) {
      SchedulerBinding.instance.addPostFrameCallback(
        (Duration _) => _runDeferredShiftSync(),
      );
    }
    onDidLayout?.call();
  }

  /// Lays out lines aligned to the right or the centre that do not wrap at
  /// `codeTabStopsClearWidth`, so no line fills the paragraph and keeps its
  /// inset.
  void _layoutClearOfInsets() {
    final BoxConstraints given = super.constraints;
    if ((super.softWrap || overflow == TextOverflow.ellipsis) &&
        given.maxWidth.isFinite) {
      _layoutParagraph();
      return;
    }
    final double extent = _superMaxIntrinsicWidth(double.infinity);
    final double? width = codeTabStopsClearWidth(
      lineExtent: extent,
      minWidth: given.minWidth,
      maxWidth: given.maxWidth,
    );
    _codeTabStopsWidth = width;
    _codeTabStopsFinite = width != null;
    _layoutParagraph();
    if (width == null ||
        !_readCodeTabStopsLayout(
          () => codeTabStopsReachesPast(
            codeTabStopsReach(text, getBoxesForSelection),
            size.width,
          ),
        )) {
      return;
    }
    // The text layout keeps a layout made at the widest line's width for any
    // wider width, inset included; one at half that width breaks its lines
    // again.
    _codeTabStopsWidth = extent / 2;
    _readCodeTabStopsLayout(
      () => getBoxesForSelection(const TextSelection.collapsed(offset: 0)),
    );
    _codeTabStopsWidth = width;
    _layoutParagraph();
  }

  /// Runs [read] on the text layout this layout has just made.
  T _readCodeTabStopsLayout<T>(T Function() read) {
    _readingCodeTabStopsLayout = true;
    try {
      return read();
    } finally {
      _readingCodeTabStopsLayout = false;
    }
  }

  /// [_codeTabStopsProbe], configured as this paragraph's text, or null when
  /// [codeTabStops] is off or no line of the text is inset.
  TextPainter? _codeTabStopsPainter() {
    if (!_codeTabStops || !codeTabStopsInsetsLines(text)) {
      return null;
    }
    final TextPainter probe = (_codeTabStopsProbe ??= TextPainter())
      ..text = text;
    configureParagraphPainter(
      probe,
      ParagraphLayoutInputs.of(this),
      dimensions: null,
    );
    return probe;
  }

  @override
  double computeMaxIntrinsicWidth(double height) {
    final bool outer = _inHorizontalIntrinsic;
    _inHorizontalIntrinsic = true;
    try {
      final double width = super.computeMaxIntrinsicWidth(height);
      final TextPainter? probe = _codeTabStopsPainter();
      if (probe == null) {
        return width;
      }
      probe.setPlaceholderDimensions(
        layoutInlineChildren(
          double.infinity,
          (RenderBox child, BoxConstraints constraints) =>
              Size(child.getMaxIntrinsicWidth(double.infinity), 0.0),
          _noChildBaseline,
        ),
      );
      layoutCodeTabStopsText(probe, lineExtent: () => width);
      return math.max(width, probe.width);
    } finally {
      _inHorizontalIntrinsic = outer;
    }
  }

  @override
  double computeMinIntrinsicWidth(double height) {
    final bool outer = _inHorizontalIntrinsic;
    _inHorizontalIntrinsic = true;
    try {
      final double width = super.computeMinIntrinsicWidth(height);
      final TextPainter? probe = _codeTabStopsPainter();
      if (probe == null) {
        return width;
      }
      probe.setPlaceholderDimensions(
        layoutInlineChildren(
          double.infinity,
          (RenderBox child, BoxConstraints constraints) =>
              Size(child.getMinIntrinsicWidth(double.infinity), 0.0),
          _noChildBaseline,
        ),
      );
      return codeTabStopsMinIntrinsicWidth(probe, width);
    } finally {
      _inHorizontalIntrinsic = outer;
    }
  }

  @override
  @protected
  Size computeDryLayout(covariant BoxConstraints constraints) {
    final TextPainter? probe = _codeTabStopsPainter();
    if (probe == null) {
      return super.computeDryLayout(constraints);
    }
    probe.setPlaceholderDimensions(
      layoutInlineChildren(
        constraints.maxWidth,
        ChildLayoutHelper.dryLayoutChild,
        ChildLayoutHelper.getDryBaseline,
      ),
    );
    layoutCodeTabStopsText(
      probe,
      minWidth: constraints.minWidth,
      maxWidth: super.softWrap || overflow == TextOverflow.ellipsis
          ? constraints.maxWidth
          : double.infinity,
      lineExtent: () => _superMaxIntrinsicWidth(double.infinity),
    );
    return constraints.constrain(probe.size);
  }

  /// Lays the paragraph and its inline children out at [constraints].
  void _layoutParagraph() {
    _shiftedGeometry = null;
    _textLayoutChanged();
    _remappedPlaceholderOffsets = null;
    _remappedPlaceholderBoxes = null;
    _postSigmaPlaceholderBoxes = null;
    _postSigmaPlaceholderOffsets = null;
    _lastLaidOutPlaceholderDimensions = null;
    _activeRtlPermutation = null;
    _activeRtlLogicalDims = null;
    _activeRtlPlaceholderOffsets = null;
    _needsRtlWrapRefine = false;
    _isRefiningRtlWrap = false;
    _pendingRtlLineBoxResolve = false;
    _savedTrueLogicalDims = null;
    _savedProbeLogicalDims = null;
    _savedMediaBoxes = null;
    _lineBoxResolvedDims = null;
    _lineBoxFinalSigma = null;
    _inPerformLayout = true;
    try {
      super.performLayout();
      if (_needsRtlWrapRefine &&
          _activeRtlLogicalDims != null &&
          _activeRtlPlaceholderOffsets != null &&
          _activeRtlPermutation != null) {
        _needsRtlWrapRefine = false;
        _isRefiningRtlWrap = true;
        final List<PlaceholderDimensions> logicalDims = _activeRtlLogicalDims!;
        final List<int> placeholderOffsets = _activeRtlPlaceholderOffsets!;
        final List<PlaceholderDimensions> permutedDims =
            permutePlaceholderDimensions(logicalDims, _activeRtlPermutation!);
        final String plainText = text.toPlainText(
          includeSemanticsLabels: false,
        );
        final double effectiveMaxWidth = _effectiveMaxLayoutWidth(
          constraints.maxWidth,
        );
        final double effectiveMinWidth = constraints.minWidth;
        final RtlPlaceholderPermutationResult refined = _probeRtlPermutation(
          plainText: plainText,
          placeholderOffsets: placeholderOffsets,
          probeDims: permutedDims,
          minWidth: effectiveMinWidth,
          maxWidth: effectiveMaxWidth,
        );
        _storeRtlPermutationCache(
          minWidth: effectiveMinWidth,
          maxWidth: effectiveMaxWidth,
          logicalDims: logicalDims,
          result: refined,
        );
        if (_pendingRtlLineBoxResolve) {
          _activeRtlPermutation = refined.permutation;
        } else {
          super.performLayout();
        }
      }
      if (_pendingRtlLineBoxResolve) {
        final List<int>? finalSigma = _activeRtlPermutation;
        final List<PlaceholderDimensions> resolvedDims =
            _resolveLineBoxDimensions(
              trueDims: _savedTrueLogicalDims!,
              probeDims: _savedProbeLogicalDims!,
              mediaBoxes: _savedMediaBoxes!,
              sigma: finalSigma,
              minWidth: constraints.minWidth,
              maxWidth: _effectiveMaxLayoutWidth(constraints.maxWidth),
              commit: true,
            );
        _pendingRtlLineBoxResolve = false;
        _lineBoxResolvedDims = resolvedDims;
        _lineBoxFinalSigma = finalSigma;
        _isRefiningRtlWrap = true;
        super.performLayout();
      }
    } finally {
      _inPerformLayout = false;
      _isRefiningRtlWrap = false;
      _needsRtlWrapRefine = false;
      _activeRtlPermutation = null;
      _activeRtlLogicalDims = null;
      _activeRtlPlaceholderOffsets = null;
      _pendingRtlLineBoxResolve = false;
      _savedTrueLogicalDims = null;
      _savedProbeLogicalDims = null;
      _savedMediaBoxes = null;
      _lineBoxResolvedDims = null;
      _lineBoxFinalSigma = null;
    }
  }

  /// Runs one temporary [TextPainter] probe with zero-height placeholders for
  /// `top` and `absbottom` inline images, grows each line's ascent and descent
  /// to the aligned boxes tallest first (breaking equal-height ties in
  /// document order), updates each [RenderInlineMediaBaselineBox] when
  /// [commit] is `true`, and returns the resolved [PlaceholderDimensions].
  List<PlaceholderDimensions> _resolveLineBoxDimensions({
    required List<PlaceholderDimensions> trueDims,
    required List<PlaceholderDimensions> probeDims,
    required List<RenderInlineMediaBaselineBox?> mediaBoxes,
    required List<int>? sigma,
    required double minWidth,
    required double maxWidth,
    required bool commit,
  }) {
    assert(() {
      _debugLineBoxProbeLayoutCount++;
      return true;
    }());
    final List<PlaceholderDimensions> skiaProbeDims = sigma == null
        ? probeDims
        : permutePlaceholderDimensions(probeDims, sigma);
    final TextPainter probe = TextPainter(text: text);
    try {
      configureParagraphPainter(
        probe,
        ParagraphLayoutInputs.of(this),
        dimensions: skiaProbeDims,
      );
      probe.layout(minWidth: minWidth, maxWidth: maxWidth);

      final List<ui.LineMetrics> lineMetrics = probe.computeLineMetrics();
      final List<ui.TextBox>? rawInlineBoxes = probe.inlinePlaceholderBoxes;
      if (lineMetrics.isEmpty ||
          rawInlineBoxes == null ||
          rawInlineBoxes.isEmpty) {
        return trueDims;
      }

      final int lineCount = lineMetrics.length;
      final List<double> lineAscent = List<double>.generate(
        lineCount,
        (int l) => lineMetrics[l].ascent,
        growable: false,
      );
      final List<double> lineDescent = List<double>.generate(
        lineCount,
        (int l) => lineMetrics[l].descent,
        growable: false,
      );
      final List<double> lineTops = List<double>.generate(
        lineCount,
        (int l) => lineMetrics[l].baseline - lineMetrics[l].ascent,
        growable: false,
      );
      final List<double> lineBottoms = List<double>.generate(
        lineCount,
        (int l) =>
            lineMetrics[l].baseline -
            lineMetrics[l].ascent +
            lineMetrics[l].height,
        growable: false,
      );

      final int slotCount = rawInlineBoxes.length;
      final List<int> slotLines = List<int>.filled(slotCount, 0);
      if (lineCount > 1) {
        for (int s = 0; s < slotCount; s++) {
          slotLines[s] = lineIndexForBox(
            lineMetrics,
            rawInlineBoxes[s],
            lineTops: lineTops,
            lineBottoms: lineBottoms,
          );
        }
      }

      final int count = math.min(trueDims.length, mediaBoxes.length);
      final List<int> aligned = <int>[
        for (int i = 0; i < count; i++)
          if (mediaBoxes[i] != null && mediaBoxes[i]!.isLineBoxAligned) i,
      ];
      // The tallest box claims the line first, and boxes of equal height claim
      // it in document order (the first one in the document first), as Chrome
      // does.
      aligned.sort((int a, int b) {
        final int byHeight = trueDims[b].size.height.compareTo(
          trueDims[a].size.height,
        );
        return byHeight != 0 ? byHeight : a.compareTo(b);
      });
      for (final int i in aligned) {
        final RenderInlineMediaBaselineBox box = mediaBoxes[i]!;
        final int slot = sigma != null && i < sigma.length ? sigma[i] : i;
        if (slot < 0 || slot >= slotCount) {
          continue;
        }
        final int line = slotLines[slot];
        final double h = trueDims[i].size.height;
        if (box.vAlign == InlineMediaVAlign.lineTop) {
          if (lineAscent[line] + lineDescent[line] < h) {
            lineDescent[line] = h - lineAscent[line];
          }
        } else {
          if (lineAscent[line] + lineDescent[line] < h) {
            lineAscent[line] = h - lineDescent[line];
          }
        }
      }

      final List<PlaceholderDimensions> resolved =
          List<PlaceholderDimensions>.of(trueDims, growable: false);
      for (int i = 0; i < count; i++) {
        final RenderInlineMediaBaselineBox? box = mediaBoxes[i];
        if (box == null || !box.isLineBoxAligned) {
          continue;
        }
        final int slot = sigma != null && i < sigma.length ? sigma[i] : i;
        if (slot < 0 || slot >= slotCount) {
          continue;
        }
        final int line = slotLines[slot];
        final double h = trueDims[i].size.height;
        final double baselineOffset = box.vAlign == InlineMediaVAlign.lineTop
            ? lineAscent[line]
            : h - lineDescent[line];
        if (commit) {
          box.setResolvedLineBoxBaseline(baselineOffset);
        }
        resolved[i] = PlaceholderDimensions(
          size: trueDims[i].size,
          alignment: ui.PlaceholderAlignment.baseline,
          baseline: TextBaseline.alphabetic,
          baselineOffset: baselineOffset,
        );
      }
      return resolved;
    } finally {
      probe.dispose();
    }
  }

  RtlPlaceholderPermutationResult _probeRtlPermutation({
    required String plainText,
    required List<int> placeholderOffsets,
    required List<PlaceholderDimensions> probeDims,
    required double minWidth,
    required double maxWidth,
  }) {
    _debugRtlProbeCount++;
    return computeRtlPlaceholderPermutation(
      paragraph: this,
      plainText: plainText,
      placeholderOffsets: placeholderOffsets,
      insertedOffsets: _tables.insertedOffsets,
      probeDims: probeDims,
      minWidth: minWidth,
      maxWidth: maxWidth,
    );
  }

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    if (size.contains(position)) {
      if (hitTestChildren(result, position: position) ||
          hitTestSelf(position)) {
        result.add(BoxHitTestEntry(this, position));
        return true;
      }
      return false;
    }
    if (_tables.shiftedRuns.isEmpty || !hasSize) {
      return false;
    }
    if (hitsShiftedPaintBounds(position, _resolveShiftedGeometry())) {
      if (hitTestChildren(result, position: position) ||
          hitTestSelf(position)) {
        result.add(BoxHitTestEntry(this, position));
        return true;
      }
    }
    return false;
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    if (_tables.shiftedRuns.isEmpty) {
      return super.hitTestChildren(result, position: position);
    }
    RenderBox? child = lastChild;
    while (child != null) {
      final TextParentData childParentData =
          child.parentData! as TextParentData;
      final Offset? childOffset = childParentData.offset;
      if (childOffset != null) {
        final bool isHit = result.addWithPaintOffset(
          offset: childOffset,
          position: position,
          hitTest: (BoxHitTestResult res, Offset transformed) =>
              child!.hitTest(res, position: transformed),
        );
        if (isHit) {
          return true;
        }
      }
      child = childBefore(child);
    }
    final int? offset = glyphOffsetAt(position);
    if (offset == null) {
      return false;
    }
    final InlineSpan? span = text.getSpanForPosition(
      TextPosition(offset: offset),
    );
    if (span case final HitTestTarget target) {
      result.add(HitTestEntry(target));
      return true;
    }
    return false;
  }

  @override
  int? glyphOffsetAt(Offset localPosition) {
    final ShiftedRunGeometry? geometry = _resolveShiftedGeometry();
    final ShiftedRegion? hitRegion = shiftedRegionAt(localPosition, geometry);
    final Offset unshifted = hitRegion != null
        ? localPosition.translate(0.0, -hitRegion.dy)
        : localPosition;
    final GlyphInfo? glyph = textLayout.glyphAt(unshifted);
    if (glyph == null ||
        !glyph.graphemeClusterLayoutBounds.contains(unshifted)) {
      return null;
    }
    final int offset = glyph.graphemeClusterCodeUnitRange.start;
    final ShiftedRun? activeRun = activeShiftedRunAt(
      _tables.shiftedRuns,
      offset,
    );
    final double runDy = activeRun?.resolveDy(textScaler) ?? 0.0;
    if (hitRegion == null) {
      if (runDy != 0.0) {
        return null;
      }
    } else if (runDy == 0.0 || (runDy - hitRegion.dy).abs() > 0.01) {
      return null;
    }
    return offset;
  }

  bool get _usesInlineSemanticsAssembly =>
      shouldAssembleInlineSemantics(_tables);

  @override
  void describeSemanticsConfiguration(SemanticsConfiguration config) {
    if (!_usesInlineSemanticsAssembly) {
      super.describeSemanticsConfiguration(config);
      return;
    }
    config
      ..explicitChildNodes = true
      ..isSemanticBoundary = true;
  }

  @override
  void assembleSemanticsNode(
    SemanticsNode node,
    SemanticsConfiguration config,
    Iterable<SemanticsNode> children,
  ) {
    if (!_usesInlineSemanticsAssembly) {
      _inlineSemanticsCache = null;
      super.assembleSemanticsNode(node, config, children);
      return;
    }
    _inlineSemanticsCache = assembleInlineSemantics(
      layout: textLayout,
      span: text,
      tables: _tables,
      focusState: _focusState,
      node: node,
      config: config,
      children: children,
      cache: _inlineSemanticsCache,
      maxWidth: constraints.maxWidth,
      maxHeight: constraints.maxHeight,
      firstChild: firstChild,
      childAfter: childAfter,
      boxesForRange: (int start, int end) => getBoxesForSelection(
        TextSelection(baseOffset: start, extentOffset: end),
      ),
      showOnScreenRect: (Rect rect) {
        if (attached) {
          showOnScreen(descendant: this, rect: rect);
        }
      },
    );
  }

  @override
  void clearSemantics() {
    super.clearSemantics();
    _inlineSemanticsCache = null;
  }

  void _paintFocusedControlRing(Canvas canvas, Offset offset) {
    final String? activeId = _focusedControlId?.value;
    if (activeId == null || _tables.controls.isEmpty) {
      return;
    }
    if (themeDrawsLine(_focusBorderWidth)) {
      InlineRunControl? target;
      for (final InlineRunControl control in _tables.controls) {
        if (control.id == activeId) {
          target = control;
          break;
        }
      }
      if (target == null || target.end <= target.start) {
        return;
      }
      final List<ui.TextBox> boxes = getBoxesForSelection(
        TextSelection(baseOffset: target.start, extentOffset: target.end),
      );
      if (boxes.isEmpty) {
        return;
      }
      final Paint paint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = _focusBorderWidth
        ..color = _focusBorderColor;
      final Radius radius = Radius.circular(_focusBorderRadius);
      for (final ui.TextBox box in boxes) {
        final Rect rect = box.toRect().shift(offset).inflate(1.0);
        canvas.drawRRect(RRect.fromRectAndRadius(rect, radius), paint);
      }
    }
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final SelectionRegistrar? reg = registrar;
    final bool filterHandles =
        reg != null &&
        RenderHorizontalOverflowBox._activeOverflowingBoxCount != 0 &&
        (reg is! _SafeRichTextSelectionContainerDelegate ||
            reg.hasActiveHandleLayers) &&
        _hasOverflowingHorizontalAncestor(this);
    final ShiftedRunGeometry? geometry = _tables.shiftedRuns.isEmpty
        ? null
        : _resolveShiftedGeometry();
    final MarkdownFindSelectionDraw? findDraw = _resolveFindSelection();
    if (!filterHandles &&
        (geometry == null || geometry.regions.isEmpty) &&
        findDraw == null) {
      super.paint(context, offset);
    } else {
      PaintingContext effectiveContext = filterHandles
          ? _HorizontalHandleFilteringPaintingContext(context, this, offset)
          : context;
      if (geometry != null && geometry.regions.isNotEmpty) {
        effectiveContext = _CanvasWrappingPaintingContext(
          effectiveContext,
          (Canvas inner) => ShiftedRunCanvas(inner, geometry),
        );
      }
      if (findDraw != null) {
        // Outermost, so the find passes wrap the shifted-run passes.
        effectiveContext = _CanvasWrappingPaintingContext(
          effectiveContext,
          (Canvas inner) => _FindTextCanvas(inner, findDraw, offset),
        );
      }
      super.paint(effectiveContext, offset);
    }
    _paintFocusedControlRing(context.canvas, offset);
  }

  @override
  void dispose() {
    _focusedControlId?.removeListener(_handleFocusedControlChanged);
    _focusedControlId = null;
    _focusState = null;
    _inlineSemanticsCache = null;
    _codeTabStopsProbe?.dispose();
    _codeTabStopsProbe = null;
    _dryLastBaselineProbe?.dispose();
    _dryLastBaselineProbe = null;
    _textLayout?.dispose();
    _textLayout = null;
    _shiftedGeometry = null;
    onDidLayout = null;
    _deferredShiftSync = null;
    onHighlightDropped = null;
    _highlightRequest = null;
    _findParts = null;
    _findSelection?.discard();
    _findSelection = null;
    _remappedPlaceholderOffsets = null;
    _remappedPlaceholderBoxes = null;
    _postSigmaPlaceholderBoxes = null;
    _postSigmaPlaceholderOffsets = null;
    _lastLaidOutPlaceholderDimensions = null;
    _invalidateRtlPermutationCache();
    super.dispose();
  }
}

/// A floated image in a text run: the placeholder of an image whose `align`
/// names a side (`left` or `right`), which a [MarkdownFlowText] lays out out
/// of the line, against that side, with the run's lines beside it.
///
/// Anywhere else it is an inline widget on the baseline.
final class FloatSpan extends WidgetSpan {
  /// Creates the placeholder of a floated [child] on [side].
  const FloatSpan({required this.side, required super.child, super.style})
    : super(
        alignment: ui.PlaceholderAlignment.baseline,
        baseline: TextBaseline.alphabetic,
      );

  /// The edge of the containing block the image sits against, the same in
  /// either text direction.
  final MarkdownFloatSide side;

  @override
  bool operator ==(Object other) =>
      other is FloatSpan && other.side == side && super == other;

  @override
  int get hashCode => Object.hash(super.hashCode, side);
}

int _debugFlowTextInstances = 0;

/// The number of [RenderMarkdownFlowText]s created in assert-enabled builds
/// since the last [debugResetFlowTextInstances].
@visibleForTesting
int get debugFlowTextInstances => _debugFlowTextInstances;

/// Resets [debugFlowTextInstances] to `0`.
@visibleForTesting
void debugResetFlowTextInstances() {
  _debugFlowTextInstances = 0;
}

/// A text run that holds a floated image ([FloatSpan]): its lines are laid
/// out in bands beside the floats ([RenderMarkdownFlowText]). A run that
/// holds inline-code tabs and would otherwise be a [MarkdownRichText] is
/// one too (`inlineRunLeafOf`), since it lays its own text out and runs the
/// tab pass; with no float its text is one band at the full width.
///
/// Its leaf's children are the run's inline widgets and its floated images,
/// in text order, built from the same span tree and [InlineRunTables] a
/// [MarkdownRichText] would be given. When a selection registrar is
/// present, the leaf is built under its own selection container, as a
/// [MarkdownRichText] is, whose delegate selects the leaf's text and the
/// selectables its inline widgets draw.
final class MarkdownFlowText extends StatelessWidget {
  /// Creates the flow text of [span].
  const MarkdownFlowText({
    super.key,
    required this.span,
    required this.tables,
    required this.textDirection,
    this.textAlign = TextAlign.start,
    this.textScaler = TextScaler.noScaling,
    this.locale,
    this.chrome = FastTextChrome.none,
    this.floatGap = defaultFloatGap,
    this.mayReceiveFloats = false,
    this.selectionColor,
    this.focusedControlId,
    this.focusState,
    this.focusBorderColor = const Color(0xFF000000),
    this.focusBorderWidth = 0.0,
    this.focusBorderRadius = 4.0,
  });

  /// The run's span tree; each floated image is a [FloatSpan].
  final InlineSpan span;

  /// The run's tables.
  final InlineRunTables tables;

  /// The run's direction.
  final TextDirection textDirection;

  /// How the lines align.
  final TextAlign textAlign;

  /// The text scaler.
  final TextScaler textScaler;

  /// The locale that selects region-specific glyphs.
  final Locale? locale;

  /// What the leaf draws around its text.
  final FastTextChrome chrome;

  /// The gap a float leaves on its text side
  /// (`MarkdownBlockMetrics.floatGap`).
  final double floatGap;

  /// Whether the run was built in a block that may receive floats from the
  /// blocks before it, so the containers above it carry those floats to it.
  final bool mayReceiveFloats;

  /// The colour of the selection.
  final Color? selectionColor;

  /// The focused control's ID, for its focus ring and semantics.
  final ValueListenable<String?>? focusedControlId;

  /// The focus state of the run's controls.
  final InlineControlFocusState? focusState;

  /// The focus ring's colour.
  final Color focusBorderColor;

  /// The focus ring's width.
  final double focusBorderWidth;

  /// The focus ring's corner radius.
  final double focusBorderRadius;

  @override
  Widget build(BuildContext context) {
    if (SelectionContainer.maybeOf(context) == null) {
      return _MarkdownFlowTextLeaf(flow: this, selectionColor: selectionColor);
    }
    final DefaultSelectionStyle style = DefaultSelectionStyle.of(context);
    final Color resolvedSelectionColor =
        selectionColor ??
        style.selectionColor ??
        DefaultSelectionStyle.defaultColor;
    return _SafeSelectableTextContainer(
      buildHost: (_SafeRichTextSelectionContainerDelegate delegate) =>
          _MarkdownFlowTextLeaf(
            flow: this,
            selectionColor: resolvedSelectionColor,
            selectionHost: delegate,
            mouseCursor: style.mouseCursor,
          ),
    );
  }
}

/// The leaf of a [MarkdownFlowText]: its render object, and the run's
/// inline widgets and floated images as its children.
///
/// Under a selection, [selectionHost] is the delegate of the flow text's
/// own selection container, which the leaf's fragments register with and
/// its element binds the delegate to.
final class _MarkdownFlowTextLeaf extends MultiChildRenderObjectWidget
    implements _ParagraphHostWidget {
  _MarkdownFlowTextLeaf({
    required this.flow,
    required this.selectionColor,
    this.selectionHost,
    this.mouseCursor,
  }) : super(
         children: WidgetSpan.extractFromInlineSpan(flow.span, flow.textScaler),
       );

  /// The flow text the leaf draws.
  final MarkdownFlowText flow;

  /// The colour of the selection.
  final Color? selectionColor;

  @override
  final _SafeRichTextSelectionContainerDelegate? selectionHost;

  /// The mouse cursor over the text while it is selectable.
  final MouseCursor? mouseCursor;

  @override
  _ParagraphHostElement createElement() => _ParagraphHostElement(this);

  @override
  RenderMarkdownFlowText createRenderObject(BuildContext context) =>
      RenderMarkdownFlowText(
          span: flow.span,
          tables: flow.tables,
          textDirection: flow.textDirection,
          textAlign: flow.textAlign,
          textScaler: flow.textScaler,
          locale: flow.locale,
          chrome: flow.chrome,
          floatGap: flow.floatGap,
          mayReceiveFloats: flow.mayReceiveFloats,
          selectionColor: selectionColor,
          focusedControlId: flow.focusedControlId,
          focusState: flow.focusState,
          focusBorderColor: flow.focusBorderColor,
          focusBorderWidth: flow.focusBorderWidth,
          focusBorderRadius: flow.focusBorderRadius,
        )
        ..selectionMouseCursor = mouseCursor
        ..onDidLayout = selectionHost?._handleParagraphDidLayout
        ..registrar = selectionHost;

  @override
  void updateRenderObject(
    BuildContext context,
    RenderMarkdownFlowText renderObject,
  ) {
    renderObject
      ..tables = flow.tables
      ..span = flow.span
      ..textDirection = flow.textDirection
      ..textAlign = flow.textAlign
      ..textScaler = flow.textScaler
      ..locale = flow.locale
      ..chrome = flow.chrome
      ..floatGap = flow.floatGap
      ..mayReceiveFloats = flow.mayReceiveFloats
      ..selectionColor = selectionColor
      ..focusedControlId = flow.focusedControlId
      ..focusState = flow.focusState
      ..focusBorderColor = flow.focusBorderColor
      ..focusBorderWidth = flow.focusBorderWidth
      ..focusBorderRadius = flow.focusBorderRadius
      ..selectionMouseCursor = mouseCursor
      ..onDidLayout = selectionHost?._handleParagraphDidLayout
      ..registrar = selectionHost;
  }
}

/// The render object of [MarkdownFlowText]: a text run laid out in bands
/// beside its floated images and the floats its constraints carry
/// ([MarkdownFlowConstraints]), through a [BandedTextLayout].
///
/// **Children.** Every child is laid out at the content width: an inline
/// widget as a placeholder of the text, and a floated image as a float whose
/// image is at most that wide. A float is drawn at its image rectangle, out
/// of the lines; the lines and the floats placed before the run take the
/// room beside it.
///
/// **Size.** The content box's height is the text's (none for a run whose
/// only drawn content is floats), and [chrome] adds its paddings and rule;
/// a float may reach below the box, and [placedFloats] carries it on.
///
/// **Paint.** Each band paints its painter through the shifted-run passes:
/// pass 1 cut to the band's span of the paragraph, pass 2 to the shifted
/// regions of the band's own lines, so a raised or lowered glyph on a band's
/// first or last line is drawn whole. The find passes wrap each band's call,
/// the selected variant drawn from the band's copy.
///
/// **Leaf.** Every offset the leaf contract takes or gives is a content
/// offset, converted to the layout's offsets inside the leaf.
///
/// **Selection.** With a [registrar], the text is selected by one fragment
/// per run of text between placeholders, inline widgets and floats alike,
/// each over its range of the layout text with its boxes through the bands,
/// so a run a band cut divides has boxes in both bands. Each placeholder's
/// widget registers its own selectables with the same registrar, the
/// delegate of the flow text's selection container, which this box serves
/// as its paragraph host ([MarkdownParagraphHost]).
final class RenderMarkdownFlowText extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, TextParentData>,
        RenderInlineChildrenContainerDefaults
    implements
        MarkdownParagraphHost,
        MouseTrackerAnnotation,
        MarkdownFillSource,
        MarkdownFlowBox,
        MarkdownLastBaselineBox,
        MarkdownLeastWidthBox,
        InlineRunHitSource,
        InlineRunGeometrySource {
  /// Creates the render object of a run's flow text.
  RenderMarkdownFlowText({
    required this._span,
    required this._tables,
    required this._textDirection,
    this._textAlign = TextAlign.start,
    this._textScaler = TextScaler.noScaling,
    this._locale,
    this._chrome = FastTextChrome.none,
    this._floatGap = defaultFloatGap,
    this.mayReceiveFloats = false,
    this._selectionColor,
    this._focusedControlId,
    this._focusState,
    this._focusBorderColor = const Color(0xFF000000),
    this._focusBorderWidth = 0.0,
    this._focusBorderRadius = 4.0,
  }) {
    assert(() {
      _debugFlowTextInstances++;
      return true;
    }());
    _readPlaceholders();
  }

  final BandedTextLayout _layout = BandedTextLayout();
  int _layoutVersion = 0;

  /// The span the layout paints: [_span], or its find highlight.
  InlineSpan _span;

  /// The span the run was given, while a find highlight is painted over it.
  InlineSpan? _highlightBase;
  ({List<(int, int)> ranges, int currentIndex, MarkdownFindPaint paint})?
  _highlightRequest;
  List<(int, int, Color)>? _findParts;
  MarkdownFindSelection? _findSelection;

  InlineRunTables _tables;
  TextDirection _textDirection;
  TextAlign _textAlign;
  TextScaler _textScaler;
  Locale? _locale;
  FastTextChrome _chrome;
  double _floatGap;
  Color? _selectionColor;
  ValueListenable<String?>? _focusedControlId;
  InlineControlFocusState? _focusState;
  Color _focusBorderColor;
  double _focusBorderWidth;
  double _focusBorderRadius;
  InlineSemanticsNodes? _inlineSemanticsCache;
  ShiftedRunGeometry? _shiftedGeometry;
  bool _needsLayoutFlag = true;

  @override
  VoidCallback? onDidLayout;

  /// Whether the run was built in a block that may receive floats; in a
  /// debug build, such a run that receives plain [BoxConstraints] asserts
  /// that every ancestor up to its row carries floats on
  /// ([debugFlowBreakAbove]).
  bool mayReceiveFloats;

  /// The registrar the text's fragments register with: the delegate of the
  /// flow text's selection container, or `null` outside a selection.
  SelectionRegistrar? _registrar;

  /// The text's selectable fragments, while a [registrar] is set.
  List<_FlowTextFragment>? _fragments;

  /// The layout text [_fragments] split.
  String? _fragmentText;

  /// The mouse cursor over the text while it is selectable; the text
  /// cursor when `null`.
  MouseCursor? selectionMouseCursor;

  /// The layout offset of each placeholder of the span, in text order.
  List<int> _placeholderOffsets = const <int>[];

  /// The side of each placeholder that is a floated image, `null` for an
  /// inline widget, in text order.
  List<MarkdownFloatSide?> _placeholderSides = const <MarkdownFloatSide?>[];

  void _readPlaceholders() {
    final List<int> offsets = <int>[];
    final List<MarkdownFloatSide?> sides = <MarkdownFloatSide?>[];
    int offset = 0;
    (_highlightBase ?? _span).visitChildren((InlineSpan span) {
      if (span is PlaceholderSpan) {
        offsets.add(offset);
        sides.add(span is FloatSpan ? span.side : null);
        offset++;
      } else if (span is TextSpan) {
        offset += span.text?.length ?? 0;
      }
      return true;
    });
    _placeholderOffsets = offsets;
    _placeholderSides = sides;
  }

  void _textLayoutChanged() {
    _layoutVersion++;
    _shiftedGeometry = null;
    _findSelection?.discard();
  }

  /// The run's span tree.
  InlineSpan get span => _highlightBase ?? _span;
  set span(InlineSpan value) {
    final InlineSpan? base = _highlightBase;
    if (base != null) {
      if (identical(base, value) ||
          base.compareTo(value) == RenderComparison.identical) {
        return;
      }
      _highlightBase = null;
      _highlightRequest = null;
      _findParts = null;
      _span = value;
      _readPlaceholders();
      _syncFragments();
      _textLayoutChanged();
      markNeedsLayout();
      onHighlightDropped?.call();
      return;
    }
    if (identical(_span, value)) {
      return;
    }
    final RenderComparison comparison = _span.compareTo(value);
    _span = value;
    if (comparison == RenderComparison.identical) {
      return;
    }
    _readPlaceholders();
    _syncFragments();
    _textLayoutChanged();
    markNeedsLayout();
    markNeedsSemanticsUpdate();
  }

  /// The registrar the text's fragments register with.
  SelectionRegistrar? get registrar => _registrar;
  set registrar(SelectionRegistrar? value) {
    if (identical(_registrar, value)) {
      return;
    }
    _disposeFragments();
    _registrar = value;
    _syncFragments();
  }

  /// Registers one fragment per run of the layout text between two
  /// placeholders, as [RenderParagraph] splits its text, unless the
  /// fragments registered split the same text.
  void _syncFragments() {
    final SelectionRegistrar? registrar = _registrar;
    if (registrar == null) {
      return;
    }
    final String text = span.toPlainText(includeSemanticsLabels: false);
    if (_fragments != null && _fragmentText == text) {
      return;
    }
    _disposeFragments();
    final String placeholder = String.fromCharCode(
      PlaceholderSpan.placeholderCodeUnit,
    );
    final List<_FlowTextFragment> fragments = <_FlowTextFragment>[];
    int start = 0;
    while (start < text.length) {
      int end = text.indexOf(placeholder, start);
      if (end == -1) {
        end = text.length;
      }
      if (end > start) {
        fragments.add(_FlowTextFragment(this, text, start, end));
      }
      start = end + 1;
    }
    _fragments = fragments;
    _fragmentText = text;
    fragments.forEach(registrar.add);
  }

  void _disposeFragments() {
    final List<_FlowTextFragment>? fragments = _fragments;
    if (fragments == null) {
      return;
    }
    final bool hadHandles = alwaysNeedsCompositing;
    for (final _FlowTextFragment fragment in fragments) {
      _registrar?.remove(fragment);
      fragment.dispose();
    }
    _fragments = null;
    _fragmentText = null;
    if (hadHandles && attached) {
      markNeedsCompositingBitsUpdate();
    }
  }

  @override
  bool selectableBelongsToParagraph(Selectable selectable) =>
      _fragments?.contains(selectable) ?? false;

  @override
  bool get alwaysNeedsCompositing =>
      _fragments?.any((_FlowTextFragment f) => f._hasHandleLinks) ?? false;

  @override
  MouseCursor get cursor => _registrar != null
      ? (selectionMouseCursor ?? SystemMouseCursors.text)
      : MouseCursor.defer;

  @override
  PointerEnterEventListener? get onEnter => null;

  @override
  PointerExitEventListener? get onExit => null;

  @override
  bool get validForMouseTracker => attached;

  /// The run's tables.
  @override
  InlineRunTables get tables => _tables;
  set tables(InlineRunTables value) {
    if (_tables == value) {
      return;
    }
    _tables = value;
    _textLayoutChanged();
    markNeedsLayout();
    markNeedsSemanticsUpdate();
  }

  /// The run's direction.
  @override
  TextDirection get textDirection => _textDirection;
  set textDirection(TextDirection value) {
    if (_textDirection == value) {
      return;
    }
    _textDirection = value;
    _textLayoutChanged();
    markNeedsLayout();
  }

  /// How the lines align.
  TextAlign get textAlign => _textAlign;
  set textAlign(TextAlign value) {
    if (_textAlign == value) {
      return;
    }
    _textAlign = value;
    _textLayoutChanged();
    markNeedsLayout();
  }

  /// The text scaler.
  TextScaler get textScaler => _textScaler;
  set textScaler(TextScaler value) {
    if (_textScaler == value) {
      return;
    }
    _textScaler = value;
    _textLayoutChanged();
    markNeedsLayout();
  }

  /// The locale that selects region-specific glyphs.
  Locale? get locale => _locale;
  set locale(Locale? value) {
    if (_locale == value) {
      return;
    }
    _locale = value;
    _textLayoutChanged();
    markNeedsLayout();
  }

  /// What the leaf draws around its text.
  FastTextChrome get chrome => _chrome;
  set chrome(FastTextChrome value) {
    if (_chrome == value) {
      return;
    }
    _chrome = value;
    markNeedsLayout();
  }

  /// The gap a float leaves on its text side.
  double get floatGap => _floatGap;
  set floatGap(double value) {
    if (_floatGap == value) {
      return;
    }
    _floatGap = value;
    _textLayoutChanged();
    markNeedsLayout();
  }

  /// The colour of the selection.
  Color? get selectionColor => _selectionColor;
  set selectionColor(Color? value) {
    if (_selectionColor == value) {
      return;
    }
    _selectionColor = value;
    _findSelection?.discard();
    markNeedsPaint();
  }

  /// The focused control's ID.
  ValueListenable<String?>? get focusedControlId => _focusedControlId;
  set focusedControlId(ValueListenable<String?>? value) {
    if (identical(_focusedControlId, value)) {
      return;
    }
    if (attached) {
      _focusedControlId?.removeListener(_handleFocusedControlChanged);
    }
    _focusedControlId = value;
    if (attached) {
      _focusedControlId?.addListener(_handleFocusedControlChanged);
    }
    markNeedsPaint();
    markNeedsSemanticsUpdate();
  }

  /// The focus state of the run's controls.
  InlineControlFocusState? get focusState => _focusState;
  set focusState(InlineControlFocusState? value) {
    if (identical(_focusState, value)) {
      return;
    }
    _focusState = value;
    markNeedsSemanticsUpdate();
  }

  /// The focus ring's colour.
  Color get focusBorderColor => _focusBorderColor;
  set focusBorderColor(Color value) {
    if (_focusBorderColor == value) {
      return;
    }
    _focusBorderColor = value;
    markNeedsPaint();
  }

  /// The focus ring's width.
  double get focusBorderWidth => _focusBorderWidth;
  set focusBorderWidth(double value) {
    if (_focusBorderWidth == value) {
      return;
    }
    _focusBorderWidth = value;
    markNeedsPaint();
  }

  /// The focus ring's corner radius.
  double get focusBorderRadius => _focusBorderRadius;
  set focusBorderRadius(double value) {
    if (_focusBorderRadius == value) {
      return;
    }
    _focusBorderRadius = value;
    markNeedsPaint();
  }

  void _handleFocusedControlChanged() {
    markNeedsPaint();
    markNeedsSemanticsUpdate();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _focusedControlId?.addListener(_handleFocusedControlChanged);
  }

  @override
  void detach() {
    _focusedControlId?.removeListener(_handleFocusedControlChanged);
    super.detach();
  }

  /// The text layout, in the coordinates of the content box.
  @override
  BandedTextLayout get textLayout => _layout;

  @override
  bool get isLayoutClean =>
      attached && hasSize && !_needsLayoutFlag && !debugNeedsLayout;

  @override
  void markNeedsLayout() {
    _needsLayoutFlag = true;
    _dryFloats.clear();
    _fragments?.forEach((_FlowTextFragment f) => f.didChangeParagraphLayout());
    super.markNeedsLayout();
  }

  // Chrome geometry.

  EdgeInsets get _contentPadding =>
      _chrome.contentPadding?.resolve(_textDirection) ?? EdgeInsets.zero;

  /// Where the content box starts in the box.
  Offset get _contentOrigin {
    final EdgeInsets padding = _contentPadding;
    return Offset(padding.left, _chrome.topPadding + padding.top);
  }

  double get _horizontalPad => _contentPadding.horizontal;

  double get _extraHeight =>
      _chrome.topPadding +
      _contentPadding.vertical +
      (_chrome.dividerColor != null
          ? _chrome.dividerSpacing + _chrome.dividerThickness
          : 0.0);

  double _capWidth(double maxWidth) {
    final double? cap = _chrome.maxWidth;
    return cap == null ? maxWidth : math.min(maxWidth, cap);
  }

  double _contentWidthFor(BoxConstraints constraints) =>
      math.max(0.0, _capWidth(constraints.maxWidth) - _horizontalPad);

  Size _sizeFor(BoxConstraints constraints, Size text) {
    final double cappedMaxW = _capWidth(constraints.maxWidth);
    final bool fillWidth =
        (_chrome.expandWidth || _chrome.dividerColor != null) &&
        cappedMaxW.isFinite;
    final double contentW = _chrome.minWidth != null
        ? math.max(_chrome.minWidth!, text.width + _horizontalPad)
        : text.width + _horizontalPad;
    final double rawW = fillWidth
        ? cappedMaxW
        : math.min(_chrome.maxWidth ?? double.infinity, contentW);
    return Size(
      constraints.constrainWidth(rawW),
      constraints.constrainHeight(text.height + _extraHeight),
    );
  }

  /// The input of a layout at [contentWidth] whose children measure
  /// [dimensions], carrying the floats of [constraints] when they carry any.
  BandedTextInput _inputFor(
    BoxConstraints constraints,
    double contentWidth,
    List<PlaceholderDimensions> dimensions,
  ) {
    final List<PlaceholderDimensions> drawn = <PlaceholderDimensions>[];
    final List<FlowFloat> floats = <FlowFloat>[];
    for (int i = 0; i < dimensions.length; i++) {
      final MarkdownFloatSide? side = i < _placeholderSides.length
          ? _placeholderSides[i]
          : null;
      if (side == null) {
        drawn.add(dimensions[i]);
      } else {
        floats.add(
          FlowFloat(
            anchor: _placeholderOffsets[i],
            side: side,
            imageSize: dimensions[i].size,
          ),
        );
      }
    }
    return BandedTextInput(
      text: _span,
      tables: _tables,
      paragraph: ParagraphLayoutInputs(
        textDirection: _textDirection,
        textAlign: _textAlign,
        textScaler: _textScaler,
        locale: _locale,
      ),
      contentWidth: contentWidth,
      placeholderDimensions: drawn,
      floats: floats,
      floatGap: _floatGap,
      exclusions: constraints is MarkdownFlowConstraints
          ? constraints.exclusions.translate(-_contentOrigin)
          : FloatExclusions.none,
      minWidth: math.max(0.0, constraints.minWidth - _horizontalPad),
    );
  }

  /// The dimensions of the children laid out at [contentWidth] with
  /// [layoutChild]. A floated image sits out of the lines, so only its size
  /// is read: it is not asked for a baseline, which an image cannot give
  /// under a dry layout.
  List<PlaceholderDimensions> _dimensionsAt(
    double contentWidth,
    ChildLayouter layoutChild,
    ChildBaselineGetter getBaseline,
  ) {
    if (childCount == 0) {
      return const <PlaceholderDimensions>[];
    }
    final Set<RenderBox> floats = Set<RenderBox>.identity();
    int i = 0;
    for (
      RenderBox? child = firstChild;
      child != null && i < _placeholderSides.length;
      child = childAfter(child), i++
    ) {
      if (_placeholderSides[i] != null) {
        floats.add(child);
      }
    }
    return layoutInlineChildren(
      contentWidth,
      layoutChild,
      floats.isEmpty
          ? getBaseline
          : (RenderBox child, BoxConstraints constraints, TextBaseline b) =>
                floats.contains(child)
                ? null
                : getBaseline(child, constraints, b),
    );
  }

  @override
  void performLayout() {
    final BoxConstraints constraints = this.constraints;
    assert(() {
      if (mayReceiveFloats && constraints is! MarkdownFlowConstraints) {
        final RenderBox? breaking = debugFlowBreakAbove(this);
        if (breaking != null) {
          throw FlutterError(
            'A text run built to receive floats received plain constraints: '
            '${breaking.runtimeType} between it and its row carries no '
            'floats on.',
          );
        }
      }
      return true;
    }());
    final double contentWidth = _contentWidthFor(constraints);
    final BandedTextInput input = _inputFor(
      constraints,
      contentWidth,
      _dimensionsAt(
        contentWidth,
        ChildLayoutHelper.layoutChild,
        ChildLayoutHelper.getBaseline,
      ),
    );
    _layout.layout(input);
    _textLayoutChanged();
    final Offset origin = _contentOrigin;
    positionInlineChildren(<ui.TextBox>[
      for (final ui.TextBox box in _layout.placeholderBoxes)
        ui.TextBox.fromLTRBD(
          box.left + origin.dx,
          box.top + origin.dy,
          box.right + origin.dx,
          box.bottom + origin.dy,
          box.direction,
        ),
    ]);
    size = _sizeFor(constraints, _layout.size);
    _needsLayoutFlag = false;
    _fragments?.forEach((_FlowTextFragment f) => f.didLayout());
    onDidLayout?.call();
  }

  @override
  Size computeDryLayout(covariant BoxConstraints constraints) {
    final double contentWidth = _contentWidthFor(constraints);
    final BandedTextInput input = _inputFor(
      constraints,
      contentWidth,
      _dimensionsAt(
        contentWidth,
        ChildLayoutHelper.dryLayoutChild,
        ChildLayoutHelper.getDryBaseline,
      ),
    );
    final ({Size size, FloatExclusions placed}) dry = _layout.dryLayout(input);
    _dryFloats.record(constraints, dry.placed.translate(_contentOrigin));
    return _sizeFor(constraints, dry.size);
  }

  /// The input of an intrinsic width query: each child at its own
  /// intrinsic width, a float at its image's.
  BandedTextInput _intrinsicInput({required bool min}) {
    final List<PlaceholderDimensions> dimensions = <PlaceholderDimensions>[];
    int i = 0;
    for (
      RenderBox? child = firstChild;
      child != null;
      child = childAfter(child), i++
    ) {
      final bool float =
          i < _placeholderSides.length && _placeholderSides[i] != null;
      final PlaceholderSpan? placeholder =
          (child.parentData! as TextParentData).span;
      dimensions.add(
        PlaceholderDimensions(
          size: Size(
            min && !float
                ? child.getMinIntrinsicWidth(double.infinity)
                : child.getMaxIntrinsicWidth(double.infinity),
            0.0,
          ),
          alignment: placeholder?.alignment ?? ui.PlaceholderAlignment.baseline,
          baseline: placeholder?.baseline ?? TextBaseline.alphabetic,
        ),
      );
    }
    return _inputFor(const BoxConstraints(), double.infinity, dimensions);
  }

  @override
  double leastWidthFor(double leastTextWidth) {
    final BandedTextInput input = _intrinsicInput(min: false);
    final double floatMargins = _layout.floatMarginsOf(input);
    return _horizontalPad +
        _leastRunWidth(
          firstChild: firstChild,
          childAfter: childAfter,
          placedFloats: _placeholderSides,
          floatMargins: floatMargins,
          oneLine: _layout.maxIntrinsicWidth(input) - floatMargins,
          leastTextWidth: leastTextWidth,
          layOutLines:
              (
                List<PlaceholderDimensions> dimensions,
                double maxWidth,
                void Function(TextPainter painter) read,
              ) => _layout.layOutUnsplit(
                input,
                dimensions: dimensions,
                maxWidth: maxWidth,
                read: read,
              ),
        );
  }

  @override
  double computeMinIntrinsicWidth(double height) =>
      _layout.minIntrinsicWidth(_intrinsicInput(min: true)) + _horizontalPad;

  @override
  double computeMaxIntrinsicWidth(double height) =>
      _layout.maxIntrinsicWidth(_intrinsicInput(min: false)) + _horizontalPad;

  @override
  double computeMinIntrinsicHeight(double width) =>
      computeDryLayout(BoxConstraints(maxWidth: width)).height;

  @override
  double computeMaxIntrinsicHeight(double width) =>
      computeDryLayout(BoxConstraints(maxWidth: width)).height;

  /// The lines of [constraints]' layout, from scratch painters.
  List<ui.LineMetrics> _dryLines(BoxConstraints constraints) {
    final double contentWidth = _contentWidthFor(constraints);
    final BandedTextInput input = _inputFor(
      constraints,
      contentWidth,
      _dimensionsAt(
        contentWidth,
        ChildLayoutHelper.dryLayoutChild,
        ChildLayoutHelper.getDryBaseline,
      ),
    );
    final BandedTextLayout scratch = BandedTextLayout();
    try {
      scratch.layout(input);
      return scratch.lineMetrics;
    } finally {
      scratch.dispose();
    }
  }

  @override
  double? computeDistanceToActualBaseline(TextBaseline baseline) {
    final List<ui.LineMetrics> lines = _layout.lineMetrics;
    return lines.isEmpty ? null : lines.first.baseline + _contentOrigin.dy;
  }

  @override
  double? computeDryBaseline(
    covariant BoxConstraints constraints,
    TextBaseline baseline,
  ) {
    final List<ui.LineMetrics> lines = _dryLines(constraints);
    return lines.isEmpty ? null : lines.first.baseline + _contentOrigin.dy;
  }

  @override
  double? get lastAlphabeticBaseline {
    final List<ui.LineMetrics> lines = _layout.lineMetrics;
    return lines.isEmpty ? null : lines.last.baseline + _contentOrigin.dy;
  }

  @override
  double? computeDryLastAlphabeticBaseline(BoxConstraints constraints) {
    final List<ui.LineMetrics> lines = _dryLines(constraints);
    return lines.isEmpty ? null : lines.last.baseline + _contentOrigin.dy;
  }

  // The float flow.

  @override
  FloatExclusions get placedFloats =>
      _layout.placedFloats.translate(_contentOrigin);

  final DryPlacedFloats _dryFloats = DryPlacedFloats();

  @override
  FloatExclusions getDryPlacedFloats(BoxConstraints constraints) =>
      _dryFloats.read(this, constraints);

  @override
  double get firstLineStartInset => _layout.firstLineStartInset;

  // Boxes in layout offsets and the content box's coordinates, with the
  // shifted runs applied.

  ShiftedRunGeometry? _resolveShiftedGeometry() {
    if (_tables.shiftedRuns.isEmpty) {
      return null;
    }
    return _shiftedGeometry ??= ShiftedRunGeometry.compute(
      _layout,
      _tables.shiftedRuns,
    );
  }

  List<ui.TextBox> _boxes(
    int start,
    int end, {
    ui.BoxHeightStyle boxHeightStyle = ui.BoxHeightStyle.tight,
  }) => shiftBoxes(
    _layout,
    TextSelection(baseOffset: start, extentOffset: end),
    _tables.shiftedRuns,
    boxHeightStyle: boxHeightStyle,
  );

  /// [_boxes] with the image rectangle of each float anchored in
  /// `[start, end)`: where a control or a semantics node that holds the
  /// float is drawn, since its anchor takes no room in the lines. With
  /// [margin], each float's margin box instead: the image and the gap on its
  /// text side, the padding box a browser draws a focused link's ring
  /// around.
  List<ui.TextBox> _boxesWithFloats(int start, int end, {bool margin = false}) {
    final List<ui.TextBox> boxes = _boxes(start, end);
    final List<FloatExclusion> floats = _layout.floats;
    int k = 0;
    for (int i = 0; i < _placeholderSides.length && k < floats.length; i++) {
      if (_placeholderSides[i] == null) {
        continue;
      }
      final FloatExclusion float = floats[k++];
      final Rect image = margin ? float.marginRect : float.imageRect;
      final int anchor = _placeholderOffsets[i];
      if (anchor >= start && anchor < end) {
        boxes.add(
          ui.TextBox.fromLTRBD(
            image.left,
            image.top,
            image.right,
            image.bottom,
            _textDirection,
          ),
        );
      }
    }
    return boxes;
  }

  @override
  List<ui.TextBox> controlBoxes(int start, int end) {
    final Offset origin = _contentOrigin;
    return <ui.TextBox>[
      for (final ui.TextBox box in _boxesWithFloats(start, end))
        ui.TextBox.fromLTRBD(
          box.left + origin.dx,
          box.top + origin.dy,
          box.right + origin.dx,
          box.bottom + origin.dy,
          box.direction,
        ),
    ];
  }

  @override
  Rect controlCaretRect(int offset) {
    final TextPosition position = TextPosition(
      offset: offset.clamp(0, _layout.textLength),
    );
    final Offset caret = _layout.caretOffset(position) + _contentOrigin;
    final double height = _layout.caretHeight(position);
    return Rect.fromLTWH(caret.dx, caret.dy, 1.0, height > 0.0 ? height : 1.0);
  }

  // The text leaf.

  @override
  bool get isContentLeaf => true;

  @override
  RenderBox get leafBox => this;

  @override
  VoidCallback? onHighlightDropped;

  @override
  bool get hasHighlight => _highlightBase != null;

  @override
  String get leafText => contentTextOf(
    _tables,
    (_highlightBase ?? _span).toPlainText(includeSemanticsLabels: false),
  );

  @override
  List<int> get leafPlaceholders {
    if (_placeholderOffsets.isEmpty) {
      return const <int>[];
    }
    final Int32List? recorded = _tables.placeholderOffsets;
    if (recorded != null) {
      return recorded.toList(growable: false);
    }
    return <int>[
      for (final int offset in _placeholderOffsets)
        contentOffsetOf(_tables, offset),
    ];
  }

  @override
  void setHighlightRanges(
    List<(int, int)> ranges,
    int currentIndex,
    MarkdownFindPaint paint,
  ) {
    final InlineSpan base = _highlightBase ?? _span;
    final List<(int, int)> layoutRanges = _layoutRangesOf(_tables, ranges);
    final ({InlineSpan span, List<(int, int, Color)> parts}) next =
        highlightInlineSpan(base, layoutRanges, currentIndex, paint);
    if (identical(next.span, base)) {
      clearHighlightRanges();
      return;
    }
    _highlightBase = base;
    _highlightRequest = (
      ranges: layoutRanges,
      currentIndex: currentIndex,
      paint: paint,
    );
    _findParts = next.parts;
    _span = next.span;
    _textLayoutChanged();
    markNeedsLayout();
  }

  @override
  void clearHighlightRanges() {
    _highlightRequest = null;
    _findParts = null;
    _findSelection?.discard();
    final InlineSpan? base = _highlightBase;
    if (base != null) {
      _highlightBase = null;
      _span = base;
      _textLayoutChanged();
      markNeedsLayout();
    }
  }

  MarkdownFindHighlight? get _findHighlight {
    final ({
      List<(int, int)> ranges,
      int currentIndex,
      MarkdownFindPaint paint,
    })?
    request = _highlightRequest;
    final InlineSpan? base = _highlightBase;
    final List<(int, int, Color)>? parts = _findParts;
    if (request == null || base == null || parts == null || parts.isEmpty) {
      return null;
    }
    return (
      base: base,
      ranges: request.ranges,
      currentIndex: request.currentIndex,
      paint: request.paint,
      parts: parts,
    );
  }

  List<ui.TextBox> _findDisplayBoxes(int start, int end) =>
      _boxes(start, end, boxHeightStyle: ui.BoxHeightStyle.max);

  List<(int, int)> _selectedLayoutRanges() =>
      _layoutRangesOf(_tables, selectedRanges());

  List<Rect>? _findRegion(MarkdownFindHighlight highlight) {
    final List<(int, int)> selected = _selectedLayoutRanges();
    if (selected.isEmpty) {
      return null;
    }
    return (_findSelection ??= MarkdownFindSelection()).regionFor(
      highlight: highlight,
      selectionColor: _selectionColor,
      selected: selected,
      layoutVersion: _layoutVersion,
      boxes: _findDisplayBoxes,
    );
  }

  MarkdownFindSelectionDraw? _resolveFindSelection() {
    final MarkdownFindHighlight? highlight = _findHighlight;
    final List<(int, int)> selected = highlight == null
        ? const <(int, int)>[]
        : _selectedLayoutRanges();
    if (highlight == null || selected.isEmpty) {
      _findSelection?.discard();
      return null;
    }
    return (_findSelection ??= MarkdownFindSelection()).resolve(
      highlight: highlight,
      selectionColor: _selectionColor,
      selected: selected,
      layoutVersion: _layoutVersion,
      layout: _layout,
      boxes: _findDisplayBoxes,
    );
  }

  @override
  Color? debugFindTextColorAt(int offset) {
    final int at = layoutOffsetOf(_tables, offset, afterInserted: true);
    final MarkdownFindHighlight? highlight = _findHighlight;
    if (highlight == null || _findPartAt(_findParts, at) == null) {
      return null;
    }
    final List<Rect>? region = _findRegion(highlight);
    if (region == null) {
      return _paintedTextColorAt(_span, at);
    }
    final List<ui.TextBox> glyph = _findDisplayBoxes(at, at + 1);
    final bool own =
        glyph.isNotEmpty &&
        region.any((Rect r) => r.contains(glyph.first.toRect().center));
    return _paintedTextColorAt(
      own ? _span : _findSelection!.variantSpanFor(highlight, _selectionColor!),
      at,
    );
  }

  @override
  Color? debugFindFillAt(int offset) => _findPartAt(
    _findParts,
    layoutOffsetOf(_tables, offset, afterInserted: true),
  )?.$3;

  @override
  @visibleForTesting
  int get debugFindVariantLayouts =>
      _findSelection?.debugFindVariantLayouts ?? 0;

  @override
  @visibleForTesting
  bool get debugHasFindVariant => _findSelection?.hasVariant ?? false;

  @override
  @visibleForTesting
  MarkdownMirroredText? get debugFindVariant => _findSelection?.debugVariant;

  @override
  @visibleForTesting
  List<Rect>? get debugFindRegion {
    final MarkdownFindHighlight? highlight = _findHighlight;
    return highlight == null ? null : _findRegion(highlight);
  }

  /// The selection the registrar delegate holds for the text, read through
  /// its `selectedBaseRange`; empty with no such registrar.
  @override
  List<(int, int)> selectedRanges() => _hostSelectedRanges(_registrar);

  @override
  Rect? textRangeRect(int start, int end) {
    if (!attached || !hasSize || end <= start) {
      return null;
    }
    final List<ui.TextBox> boxes = _boxes(
      layoutOffsetOf(_tables, start, afterInserted: true),
      layoutOffsetOf(_tables, end),
    );
    return boxes.isEmpty ? null : boxes.first.toRect().shift(_contentOrigin);
  }

  @override
  Color? fillBehind(RenderObject child) =>
      identical(child, this) ? _chrome.backgroundColor : null;

  // Selection geometry, in the box's coordinates and layout offsets.

  @override
  TextPosition getPositionForOffset(Offset offset) => _layout.positionForOffset(
    unshift(offset - _contentOrigin, _resolveShiftedGeometry()),
  );

  /// The rectangles of the text `[start, end)`.
  List<Rect> _rangeRects(
    int start,
    int end, {
    ui.BoxHeightStyle boxHeightStyle = ui.BoxHeightStyle.tight,
  }) {
    final Offset origin = _contentOrigin;
    return <Rect>[
      for (final ui.TextBox box in _boxes(
        start,
        end,
        boxHeightStyle: boxHeightStyle,
      ))
        box.toRect().shift(origin),
    ];
  }

  /// The top of the caret at [position], moved with its shifted run.
  Offset _caretTopAt(TextPosition position) =>
      _layout.caretOffset(position) +
      _contentOrigin +
      Offset(0.0, shiftedCaretDy(_tables.shiftedRuns, position, _textScaler));

  /// The height of the caret at [position].
  double _caretHeightAt(TextPosition position) => _layout.caretHeight(position);

  /// The band whose painter holds the caret at [position].
  TextBand? _bandHolding(TextPosition position) {
    final List<TextBand> bands = _layout.bands;
    for (int i = 0; i < bands.length; i++) {
      final TextBand band = bands[i];
      if (position.offset < band.end ||
          (position.offset == band.end &&
              (position.affinity == TextAffinity.upstream ||
                  i == bands.length - 1))) {
        return band;
      }
    }
    return bands.isEmpty ? null : bands.last;
  }

  /// [query] of the painter of the band that holds [position], in layout
  /// offsets: a word boundary or a line boundary.
  TextRange _bandRangeAt(
    TextPosition position,
    TextRange Function(TextPainter painter, TextPosition at) query,
  ) {
    final TextBand? band = _bandHolding(position);
    if (band == null) {
      return TextRange.collapsed(position.offset);
    }
    final int at = position.offset.clamp(band.start, band.end);
    final TextRange range = query(
      band.painter,
      TextPosition(
        offset: band.painterOffsetOf(at),
        affinity: position.affinity,
      ),
    );
    final int mark = band.mark.length;
    return TextRange(
      start: band.layoutOffsetOf(math.max(range.start, mark)),
      end: band.layoutOffsetOf(math.max(range.end, mark)),
    );
  }

  /// The word at [position], in layout offsets.
  TextRange _wordBoundaryAt(TextPosition position) => _bandRangeAt(
    position,
    (TextPainter painter, TextPosition at) => painter.getWordBoundary(at),
  );

  /// The line at [position], in layout offsets.
  TextRange _lineBoundaryAt(TextPosition position) {
    final TextBand? band = _bandHolding(position);
    final TextRange line = _bandRangeAt(
      position,
      (TextPainter painter, TextPosition at) => painter.getLineBoundary(at),
    );
    if (band == null) {
      return line;
    }
    return TextRange(
      start: line.start.clamp(band.start, band.end),
      end: line.end.clamp(band.start, band.end),
    );
  }

  /// Paints each fragment's selection under the text.
  void _paintSelection(Canvas canvas, Offset offset) {
    final Color? color = _selectionColor;
    final List<_FlowTextFragment>? fragments = _fragments;
    if (color == null || fragments == null) {
      return;
    }
    Paint? paint;
    for (final _FlowTextFragment fragment in fragments) {
      final (int, int)? range = fragment._selectedRange;
      if (range == null) {
        continue;
      }
      paint ??= Paint()..color = color;
      for (final Rect rect in _rangeRects(range.$1, range.$2)) {
        canvas.drawRect(rect.shift(offset), paint);
      }
    }
  }

  // Hit testing.

  /// The layout offset of the glyph drawn at [localPosition]: a float's
  /// anchor on the float's image, which stands for the image in the run, as
  /// an inline widget's placeholder does.
  @override
  int? glyphOffsetAt(Offset localPosition) {
    final Offset local = localPosition - _contentOrigin;
    final List<FloatExclusion> floats = _layout.floats;
    if (floats.isNotEmpty) {
      int k = 0;
      for (int i = 0; i < _placeholderSides.length && k < floats.length; i++) {
        if (_placeholderSides[i] == null) {
          continue;
        }
        if (floats[k++].imageRect.contains(local)) {
          return _placeholderOffsets[i];
        }
      }
    }
    final ShiftedRunGeometry? geometry = _resolveShiftedGeometry();
    final ShiftedRegion? hitRegion = shiftedRegionAt(local, geometry);
    final Offset unshifted = hitRegion != null
        ? local.translate(0.0, -hitRegion.dy)
        : local;
    final GlyphInfo? glyph = _layout.glyphAt(unshifted);
    if (glyph == null ||
        !glyph.graphemeClusterLayoutBounds.contains(unshifted)) {
      return null;
    }
    final int offset = glyph.graphemeClusterCodeUnitRange.start;
    final ShiftedRun? activeRun = activeShiftedRunAt(
      _tables.shiftedRuns,
      offset,
    );
    final double runDy = activeRun?.resolveDy(_textScaler) ?? 0.0;
    if (hitRegion == null) {
      if (runDy != 0.0) {
        return null;
      }
    } else if (runDy == 0.0 || (runDy - hitRegion.dy).abs() > 0.01) {
      return null;
    }
    return offset;
  }

  @override
  bool hitTestSelf(Offset position) => true;

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    final bool inside = size.contains(position);
    if (!inside &&
        !_hitsFloat(position) &&
        !hitsShiftedPaintBounds(
          position - _contentOrigin,
          _resolveShiftedGeometry(),
        )) {
      return false;
    }
    if (hitTestChildren(result, position: position) ||
        (inside && hitTestSelf(position))) {
      result.add(BoxHitTestEntry(this, position));
      return true;
    }
    return false;
  }

  /// The box and the images of its floats, which may reach below it: what
  /// the flow text paints, and what its semantics cover.
  @override
  Rect get paintBounds {
    Rect bounds = Offset.zero & size;
    final Offset origin = _contentOrigin;
    for (final FloatExclusion float in _layout.floats) {
      bounds = bounds.expandToInclude(float.imageRect.shift(origin));
    }
    return bounds;
  }

  @override
  Rect get semanticBounds => paintBounds;

  /// Whether [position] is on a float's image, which may reach below the
  /// box.
  bool _hitsFloat(Offset position) {
    final Offset origin = _contentOrigin;
    for (final FloatExclusion float in _layout.floats) {
      if (float.imageRect.shift(origin).contains(position)) {
        return true;
      }
    }
    return false;
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    RenderBox? child = lastChild;
    while (child != null) {
      final TextParentData data = child.parentData! as TextParentData;
      final Offset? childOffset = data.offset;
      if (childOffset != null) {
        final RenderBox hitChild = child;
        final bool isHit = result.addWithPaintOffset(
          offset: childOffset,
          position: position,
          hitTest: (BoxHitTestResult res, Offset transformed) =>
              hitChild.hitTest(res, position: transformed),
        );
        if (isHit) {
          return true;
        }
      }
      child = childBefore(child);
    }
    final int? offset = glyphOffsetAt(position);
    if (offset == null) {
      return false;
    }
    final InlineSpan? hit = _span.getSpanForPosition(
      TextPosition(offset: offset),
    );
    if (hit case final HitTestTarget target) {
      result.add(HitTestEntry(target));
      return true;
    }
    return false;
  }

  @override
  void applyPaintTransform(RenderBox child, Matrix4 transform) =>
      defaultApplyPaintTransform(child, transform);

  // Semantics.

  @override
  void describeSemanticsConfiguration(SemanticsConfiguration config) {
    super.describeSemanticsConfiguration(config);
    config
      ..explicitChildNodes = true
      ..isSemanticBoundary = true
      ..textDirection = _textDirection;
  }

  @override
  void assembleSemanticsNode(
    SemanticsNode node,
    SemanticsConfiguration config,
    Iterable<SemanticsNode> children,
  ) {
    // The nodes are bounded by what the box paints, which holds the floats
    // that reach below its lines, so a node that holds a float covers it.
    final Rect painted = paintBounds;
    _inlineSemanticsCache = assembleInlineSemantics(
      layout: _layout,
      span: _span,
      tables: _tables,
      focusState: _focusState,
      node: node,
      config: config,
      children: children,
      cache: _inlineSemanticsCache,
      maxWidth: painted.right,
      maxHeight: painted.bottom,
      firstChild: firstChild,
      childAfter: childAfter,
      boxesForRange: controlBoxes,
      showOnScreenRect: (Rect rect) {
        if (attached) {
          showOnScreen(descendant: this, rect: rect);
        }
      },
    );
  }

  @override
  void clearSemantics() {
    super.clearSemantics();
    _inlineSemanticsCache = null;
  }

  // Paint.

  @override
  void paint(PaintingContext context, Offset offset) {
    // The chrome is painted outside the images of the floats this run
    // received and of those it placed.
    final bool paintsChrome =
        _chrome.backgroundColor != null ||
        (_chrome.startBorderColor != null &&
            themeDrawsLine(_chrome.startBorderWidth)) ||
        (_chrome.dividerColor != null && _chrome.dividerThickness > 0.0);
    final FloatExclusions floats = paintsChrome
        ? decorationExclusionsOf(constraints, placedFloats).translate(offset)
        : FloatExclusions.none;
    final Canvas canvas = context.canvas;
    paintOutsideFloats(
      canvas,
      floats,
      () => _paintChromeBackground(canvas, offset),
      area: offset & size,
    );
    // Floats are drawn before the lines beside them, as a browser draws
    // floats before inline content.
    _paintChildren(context, offset, floats: true);
    _paintSelection(context.canvas, offset);
    _paintText(context.canvas, offset + _contentOrigin);
    _paintChildren(context, offset, floats: false);
    _paintFocusedControlRing(context.canvas, offset + _contentOrigin);
    if (_chrome.dividerColor != null && _chrome.dividerThickness > 0.0) {
      final Canvas ruleCanvas = context.canvas;
      paintOutsideFloats(
        ruleCanvas,
        floats,
        () => paintChromeDivider(ruleCanvas, offset, size, _chrome),
        area: offset & size,
      );
    }
    _fragments?.forEach(
      (_FlowTextFragment f) => f._pushLeaderLayers(context, offset),
    );
  }

  void _paintChromeBackground(Canvas canvas, Offset offset) =>
      paintChromeBackground(canvas, offset, size, _chrome, _textDirection);

  void _paintChildren(
    PaintingContext context,
    Offset offset, {
    required bool floats,
  }) {
    int i = 0;
    for (
      RenderBox? child = firstChild;
      child != null;
      child = childAfter(child), i++
    ) {
      final bool isFloat =
          i < _placeholderSides.length && _placeholderSides[i] != null;
      if (isFloat != floats) {
        continue;
      }
      final Offset? childOffset = (child.parentData! as TextParentData).offset;
      if (childOffset != null) {
        context.paintChild(child, childOffset + offset);
      }
    }
  }

  /// Paints the text of every band at [textOffset], the content box's
  /// top-left corner, through the find passes when a selection covers a
  /// find match.
  void _paintText(Canvas canvas, Offset textOffset) {
    final List<TextBand> bands = _layout.bands;
    if (bands.isEmpty) {
      return;
    }
    final ShiftedRunGeometry? geometry = _resolveShiftedGeometry();
    final MarkdownFindSelectionDraw? findDraw = _findParts == null
        ? null
        : _resolveFindSelection();
    int firstLine = 0;
    double top = double.negativeInfinity;
    for (int i = 0; i < bands.length; i++) {
      final TextBand band = bands[i];
      final bool last = i == bands.length - 1;
      final double bottom = last ? double.infinity : band.keptRect.bottom;
      final ShiftedRunGeometry? bandGeometry = geometry?.band(
        firstLine: firstLine,
        endLine: firstLine + band.lineCount,
        top: top,
        bottom: bottom,
      );
      void paintBand(void Function(Canvas canvas, Offset offset) draw) =>
          _paintBandText(canvas, textOffset, draw, bandGeometry, top, bottom);
      void own(Canvas c, Offset o) => band.painter.paint(c, o + band.origin);
      if (findDraw == null) {
        paintBand(own);
      } else {
        MarkdownFindSelection.paintPasses(
          canvas,
          textOffset,
          (variant: findDraw.variant.band(i), region: findDraw.region),
          normal: own,
          paintText: paintBand,
        );
      }
      firstLine += band.lineCount;
      top = band.keptRect.bottom;
    }
  }

  /// Draws one band's text with [draw] at [textOffset]: through the
  /// shifted-run passes of [geometry] when its lines hold a shifted region,
  /// pass 1 cut to the band's span from [top] to [bottom]; otherwise cut to
  /// that span alone.
  static void _paintBandText(
    Canvas canvas,
    Offset textOffset,
    void Function(Canvas canvas, Offset offset) draw,
    ShiftedRunGeometry? geometry,
    double top,
    double bottom,
  ) {
    if (geometry != null && geometry.regions.isNotEmpty) {
      paintParagraphText(canvas, textOffset, draw, geometry);
      return;
    }
    canvas
      ..save()
      ..clipRect(
        Rect.fromLTRB(
          -_flowClipExtent,
          top.isFinite ? textOffset.dy + top : -_flowClipExtent,
          _flowClipExtent,
          bottom.isFinite ? textOffset.dy + bottom : _flowClipExtent,
        ),
        doAntiAlias: false,
      );
    draw(canvas, textOffset);
    canvas.restore();
  }

  void _paintFocusedControlRing(Canvas canvas, Offset textOffset) {
    final String? activeId = _focusedControlId?.value;
    if (activeId == null || _tables.controls.isEmpty) {
      return;
    }
    if (themeDrawsLine(_focusBorderWidth)) {
      InlineRunControl? target;
      for (final InlineRunControl control in _tables.controls) {
        if (control.id == activeId) {
          target = control;
          break;
        }
      }
      if (target == null || target.end <= target.start) {
        return;
      }
      final Paint paint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = _focusBorderWidth
        ..color = _focusBorderColor;
      final Radius radius = Radius.circular(_focusBorderRadius);
      for (final ui.TextBox box in _boxesWithFloats(
        target.start,
        target.end,
        margin: true,
      )) {
        final Rect rect = box.toRect().shift(textOffset).inflate(1.0);
        canvas.drawRRect(RRect.fromRectAndRadius(rect, radius), paint);
      }
    }
  }

  @override
  void dispose() {
    _disposeFragments();
    _registrar = null;
    onDidLayout = null;
    _focusedControlId?.removeListener(_handleFocusedControlChanged);
    _focusedControlId = null;
    _focusState = null;
    _inlineSemanticsCache = null;
    _findSelection?.discard();
    _findSelection = null;
    onHighlightDropped = null;
    _layout.dispose();
    super.dispose();
  }
}

/// A clip extent past any painted text, for a band clip that cuts one edge
/// only.
const double _flowClipExtent = 1e9;

/// One selectable run of a flow text's text: the code units between two of
/// its placeholders, inline widgets and floats alike, as [RenderParagraph]
/// splits its text.
///
/// Its selection is a pair of positions in the layout offsets of the flow
/// text's whole text, as a fragment of a [RenderParagraph] reports, and its
/// geometry comes through the flow text's bands, so a run a band cut
/// divides has boxes in both bands. Its copy is content text: the selected
/// layout slice with every code unit the engine inserted left out.
final class _FlowTextFragment extends ChangeNotifier
    with Selectable
    implements MarkdownLayoutAwareSelectable {
  _FlowTextFragment(this._flow, this._text, this.start, this.end);

  final RenderMarkdownFlowText _flow;

  /// The flow text's whole layout text.
  final String _text;

  /// The layout offset where the run starts.
  final int start;

  /// The layout offset where the run ends.
  final int end;

  TextPosition? _selectionStart;
  TextPosition? _selectionEnd;
  SelectionGeometry _geometry = const SelectionGeometry(
    status: SelectionStatus.none,
    hasContent: true,
  );
  LayerLink? _startHandle;
  LayerLink? _endHandle;
  List<Rect>? _cachedBoxes;
  Rect? _cachedRect;
  bool _notifyScheduled = false;
  bool _disposed = false;

  @override
  bool get isLayoutReady => _flow.isLayoutClean;

  @override
  SelectionGeometry get value => _geometry;

  @override
  int get contentLength => end - start;

  @override
  Size get size => _rect.size;

  @override
  Matrix4 getTransformTo(RenderObject? ancestor) =>
      _flow.getTransformTo(ancestor);

  @override
  List<Rect> get boundingBoxes => _cachedBoxes ??= _computeBoxes();

  List<Rect> _computeBoxes() {
    final List<Rect> boxes = _flow._rangeRects(
      start,
      end,
      boxHeightStyle: ui.BoxHeightStyle.max,
    );
    if (boxes.isNotEmpty) {
      return boxes;
    }
    final TextPosition at = TextPosition(offset: start);
    final Offset top = _flow._caretTopAt(at);
    return <Rect>[Rect.fromLTWH(top.dx, top.dy, 0.0, _flow._caretHeightAt(at))];
  }

  /// The union of the run's boxes.
  Rect get _rect {
    final Rect? cached = _cachedRect;
    if (cached != null) {
      return cached;
    }
    final List<Rect> boxes = boundingBoxes;
    Rect rect = boxes.first;
    for (int i = 1; i < boxes.length; i++) {
      rect = rect.expandToInclude(boxes[i]);
    }
    return _cachedRect = rect;
  }

  /// Drops the geometry cached for the flow text's last layout.
  void didChangeParagraphLayout() {
    _cachedBoxes = null;
    _cachedRect = null;
  }

  /// Recomputes the selection's geometry after a layout of the flow text.
  void didLayout() {
    didChangeParagraphLayout();
    if (_selectionStart != null && _selectionEnd != null) {
      _updateGeometry();
    }
  }

  /// The selected layout range, ordered, or `null` when nothing in the run
  /// is selected.
  (int, int)? get _selectedRange {
    final TextPosition? a = _selectionStart;
    final TextPosition? b = _selectionEnd;
    if (a == null || b == null || a.offset == b.offset) {
      return null;
    }
    return (math.min(a.offset, b.offset), math.max(a.offset, b.offset));
  }

  bool get _hasHandleLinks => _startHandle != null || _endHandle != null;

  @override
  SelectedContentRange? getSelection() {
    final TextPosition? a = _selectionStart;
    final TextPosition? b = _selectionEnd;
    if (a == null || b == null) {
      return null;
    }
    return SelectedContentRange(startOffset: a.offset, endOffset: b.offset);
  }

  /// The selected content text: the layout slice with the inserted code
  /// units inside it left out.
  @override
  SelectedContent? getSelectedContent() {
    final TextPosition? a = _selectionStart;
    final TextPosition? b = _selectionEnd;
    if (a == null || b == null) {
      return null;
    }
    final int lo = math.min(a.offset, b.offset).clamp(start, end);
    final int hi = math.max(a.offset, b.offset).clamp(start, end);
    return SelectedContent(
      plainText: _contentSliceOf(_flow._tables, _text, lo, hi),
    );
  }

  @override
  void pushHandleLayers(LayerLink? startHandle, LayerLink? endHandle) {
    if (identical(_startHandle, startHandle) &&
        identical(_endHandle, endHandle)) {
      return;
    }
    final bool hadLinks = _hasHandleLinks;
    _startHandle = startHandle;
    _endHandle = endHandle;
    if (!_flow.attached) {
      return;
    }
    if (hadLinks != _hasHandleLinks) {
      _flow.markNeedsCompositingBitsUpdate();
    }
    _flow.markNeedsPaint();
  }

  /// Pushes the leader layers the selection handles follow, for each edge
  /// inside the visible band of any horizontal overflow box around the flow
  /// text.
  void _pushLeaderLayers(PaintingContext context, Offset offset) {
    if (_selectionStart == null || _selectionEnd == null) {
      return;
    }
    for (final (LayerLink? link, SelectionPoint? point)
        in <(LayerLink?, SelectionPoint?)>[
          (_startHandle, _geometry.startSelectionPoint),
          (_endHandle, _geometry.endSelectionPoint),
        ]) {
      if (link != null &&
          point != null &&
          isSelectionPointInHorizontalBand(_flow, point)) {
        context.pushLayer(
          LeaderLayer(link: link, offset: offset + point.localPosition),
          _paintNothing,
          Offset.zero,
        );
      }
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _startHandle = null;
    _endHandle = null;
    super.dispose();
  }

  void _notify() {
    if (_disposed) {
      return;
    }
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      if (_notifyScheduled) {
        return;
      }
      _notifyScheduled = true;
      SchedulerBinding.instance.addPostFrameCallback((Duration _) {
        _notifyScheduled = false;
        if (!_disposed) {
          notifyListeners();
        }
      });
      return;
    }
    notifyListeners();
  }

  void _updateGeometry() {
    final SelectionGeometry next = _computeGeometry();
    if (next == _geometry) {
      return;
    }
    _geometry = next;
    _notify();
  }

  SelectionGeometry _computeGeometry() {
    final TextPosition? a = _selectionStart;
    final TextPosition? b = _selectionEnd;
    if (a == null || b == null) {
      return const SelectionGeometry(
        status: SelectionStatus.none,
        hasContent: true,
      );
    }
    final bool collapsed = a.offset == b.offset;
    final bool reversed = a.offset > b.offset;
    final double startHeight = _flow._caretHeightAt(a);
    final double endHeight = collapsed ? startHeight : _flow._caretHeightAt(b);
    final Offset startPoint = _flow._caretTopAt(a) + Offset(0.0, startHeight);
    final Offset endPoint = collapsed
        ? startPoint
        : _flow._caretTopAt(b) + Offset(0.0, endHeight);
    final bool flip = reversed != (_flow.textDirection == TextDirection.rtl);
    final (
      TextSelectionHandleType startType,
      TextSelectionHandleType endType,
    ) = switch ((collapsed, flip)) {
      (true, _) => (
        TextSelectionHandleType.collapsed,
        TextSelectionHandleType.collapsed,
      ),
      (false, true) => (
        TextSelectionHandleType.right,
        TextSelectionHandleType.left,
      ),
      (false, false) => (
        TextSelectionHandleType.left,
        TextSelectionHandleType.right,
      ),
    };
    return SelectionGeometry(
      startSelectionPoint: SelectionPoint(
        localPosition: startPoint,
        lineHeight: startHeight,
        handleType: startType,
      ),
      endSelectionPoint: SelectionPoint(
        localPosition: endPoint,
        lineHeight: endHeight,
        handleType: endType,
      ),
      selectionRects: collapsed
          ? const <Rect>[]
          : _flow._rangeRects(
              math.min(a.offset, b.offset),
              math.max(a.offset, b.offset),
            ),
      status: collapsed
          ? SelectionStatus.collapsed
          : SelectionStatus.uncollapsed,
      hasContent: true,
    );
  }

  @override
  SelectionResult dispatchSelectionEvent(SelectionEvent event) {
    final TextPosition? oldStart = _selectionStart;
    final TextPosition? oldEnd = _selectionEnd;
    final SelectionResult result;
    switch (event.type) {
      case SelectionEventType.clear:
        _selectionStart = null;
        _selectionEnd = null;
        result = SelectionResult.none;
      case SelectionEventType.selectAll:
        result = _selectAll();
      case SelectionEventType.startEdgeUpdate:
      case SelectionEventType.endEdgeUpdate:
        result = _flow.hasSize
            ? _updateEdge(event as SelectionEdgeUpdateEvent)
            : SelectionResult.none;
      case SelectionEventType.selectWord:
        result = _flow.hasSize
            ? _selectWord((event as SelectWordSelectionEvent).globalPosition)
            : SelectionResult.none;
      case SelectionEventType.selectParagraph:
        final SelectParagraphSelectionEvent paragraph =
            event as SelectParagraphSelectionEvent;
        if (paragraph.absorb) {
          _selectAll();
          result = SelectionResult.next;
        } else {
          result = _flow.hasSize
              ? _selectParagraph(paragraph.globalPosition)
              : SelectionResult.none;
        }
      case SelectionEventType.granularlyExtendSelection:
        result = _extendGranularly(event as GranularlyExtendSelectionEvent);
      case SelectionEventType.directionallyExtendSelection:
        result = _extendDirectionally(
          event as DirectionallyExtendSelectionEvent,
        );
    }
    if (oldStart != _selectionStart || oldEnd != _selectionEnd) {
      _flow.markNeedsPaint();
      _updateGeometry();
    }
    return result;
  }

  SelectionResult _selectAll() {
    _selectionStart = TextPosition(offset: start);
    _selectionEnd = TextPosition(offset: end, affinity: TextAffinity.upstream);
    return SelectionResult.none;
  }

  /// [position] held inside the run; the run's end is upstream.
  TextPosition _clamp(TextPosition position) {
    if (position.offset > end ||
        (position.offset == end &&
            position.affinity == TextAffinity.downstream)) {
      return TextPosition(offset: end, affinity: TextAffinity.upstream);
    }
    if (position.offset < start) {
      return TextPosition(offset: start);
    }
    return position;
  }

  /// [offset] as a position held inside the run.
  TextPosition _at(int offset) => _clamp(
    TextPosition(
      offset: offset,
      affinity: offset >= end ? TextAffinity.upstream : TextAffinity.downstream,
    ),
  );

  void _setEdge(TextPosition? position, {required bool isEnd}) {
    if (isEnd) {
      _selectionEnd = position;
    } else {
      _selectionStart = position;
    }
  }

  /// [globalPosition] in the flow text's coordinates, or `null` when the
  /// flow text's transform has no inverse.
  Offset? _toLocal(Offset globalPosition) {
    final Matrix4? toLocal = Matrix4.tryInvert(_flow.getTransformTo(null));
    return toLocal == null
        ? null
        : MatrixUtils.transformPoint(toLocal, globalPosition);
  }

  SelectionResult _updateEdge(SelectionEdgeUpdateEvent event) {
    final bool isEnd = event.type == SelectionEventType.endEdgeUpdate;
    _setEdge(null, isEnd: isEnd);
    final Offset? local = _toLocal(event.globalPosition);
    if (local == null) {
      return SelectionResult.none;
    }
    final Rect rect = _rect;
    if (rect.isEmpty) {
      final SelectionResult result = SelectionUtils.getResultBasedOnRect(
        rect,
        local,
      );
      _setEdge(
        result == SelectionResult.next ? _at(end) : _at(start),
        isEnd: isEnd,
      );
      return result;
    }
    final TextPosition position = _clamp(
      _flow.getPositionForOffset(
        SelectionUtils.adjustDragOffset(
          rect,
          local,
          direction: _flow.textDirection,
        ),
      ),
    );
    final TextPosition? other = isEnd ? _selectionStart : _selectionEnd;
    final TextPosition target = switch (event.granularity) {
      TextGranularity.word when rect.contains(local) => _wordEdge(
        position,
        other,
      ),
      TextGranularity.paragraph =>
        other != null && position.offset < other.offset ? _at(start) : _at(end),
      _ => position,
    };
    _setEdge(target, isEnd: isEnd);
    if (target.offset == end) {
      return SelectionResult.next;
    }
    if (target.offset == start) {
      return SelectionResult.previous;
    }
    return SelectionUtils.getResultBasedOnRect(rect, local);
  }

  /// The edge of the word at [position] a word-wise drag moves to: away
  /// from [other], the selection's other edge, or the nearer edge.
  TextPosition _wordEdge(TextPosition position, TextPosition? other) {
    final TextRange word = _flow._wordBoundaryAt(position);
    final int wordStart = word.start.clamp(start, end);
    final int wordEnd = word.end.clamp(start, end);
    final int at = position.offset;
    if (other != null && at < other.offset) {
      return _at(wordStart);
    }
    if (other != null && at > other.offset) {
      return _at(wordEnd);
    }
    return _at(at - wordStart <= wordEnd - at ? wordStart : wordEnd);
  }

  /// Whether [position] lies inside the selection.
  bool _holds(TextPosition position) {
    final (int, int)? range = _selectedRange;
    return range != null &&
        position.offset >= range.$1 &&
        position.offset <= range.$2;
  }

  /// Selects `[from, to)` held inside the run, or answers where the
  /// boundary lies when it is wholly before or after the run.
  SelectionResult _selectBoundary(int from, int to) {
    if (from < start && to <= start) {
      return SelectionResult.previous;
    }
    if (from >= end && to > end) {
      return SelectionResult.next;
    }
    _selectionStart = _at(math.max(from, start));
    _selectionEnd = _at(math.min(to, end));
    return to > end ? SelectionResult.next : SelectionResult.end;
  }

  SelectionResult _selectWord(Offset globalPosition) {
    final Offset? local = _toLocal(globalPosition);
    if (local == null) {
      return SelectionResult.none;
    }
    final TextPosition position = _flow.getPositionForOffset(local);
    if (_holds(position)) {
      return SelectionResult.end;
    }
    final TextRange word = _flow._wordBoundaryAt(position);
    if (position.offset > word.end) {
      return _selectBoundary(position.offset, position.offset);
    }
    final SelectionResult result = _selectBoundary(word.start, word.end);
    return result == SelectionResult.next && word.start < end
        ? SelectionResult.end
        : result;
  }

  SelectionResult _selectParagraph(Offset globalPosition) {
    final Offset? local = _toLocal(globalPosition);
    if (local == null) {
      return SelectionResult.none;
    }
    final TextPosition position = _flow.getPositionForOffset(local);
    final ParagraphBoundary boundary = ParagraphBoundary(_text);
    final int at = position.offset;
    final int from =
        boundary.getLeadingTextBoundaryAt(
          at == _text.length || position.affinity == TextAffinity.upstream
              ? at - 1
              : at,
        ) ??
        0;
    final int to = boundary.getTrailingTextBoundaryAt(at) ?? _text.length;
    return at > to ? _selectBoundary(at, at) : _selectBoundary(from, to);
  }

  SelectionResult _extendGranularly(GranularlyExtendSelectionEvent event) {
    final bool forward = event.forward;
    _selectionEnd ??= forward ? _at(start) : _at(end);
    _selectionStart ??= _selectionEnd;
    final TextPosition edge = event.isEnd ? _selectionEnd! : _selectionStart!;
    final int at = edge.offset;
    if (forward && at >= end) {
      return SelectionResult.next;
    }
    if (!forward && at <= start) {
      return SelectionResult.previous;
    }
    SelectionResult result = SelectionResult.end;
    final int next;
    switch (event.granularity) {
      case TextGranularity.character:
        final CharacterBoundary characters = CharacterBoundary(_text);
        next = forward
            ? characters.getTrailingTextBoundaryAt(at) ?? end
            : characters.getLeadingTextBoundaryAt(at - 1) ?? start;
      case TextGranularity.word:
        if (forward) {
          final TextRange word = _flow._wordBoundaryAt(
            TextPosition(offset: at),
          );
          next = word.end > at ? word.end : at + 1;
        } else {
          final TextRange word = _flow._wordBoundaryAt(
            TextPosition(offset: at - 1),
          );
          next = word.start < at ? word.start : at - 1;
        }
      case TextGranularity.paragraph:
        final ParagraphBoundary paragraphs = ParagraphBoundary(_text);
        next = forward
            ? paragraphs.getTrailingTextBoundaryAt(at) ?? end
            : paragraphs.getLeadingTextBoundaryAt(at - 1) ?? start;
      case TextGranularity.line:
        final TextRange line = _flow._lineBoundaryAt(edge);
        next = forward ? line.end : line.start;
      case TextGranularity.document:
        next = forward ? end : start;
        result = forward ? SelectionResult.next : SelectionResult.previous;
    }
    _setEdge(_at(next), isEnd: event.isEnd);
    return result;
  }

  SelectionResult _extendDirectionally(
    DirectionallyExtendSelectionEvent event,
  ) {
    final bool towardEnd = switch (event.direction) {
      SelectionExtendDirection.nextLine ||
      SelectionExtendDirection.forward => true,
      SelectionExtendDirection.previousLine ||
      SelectionExtendDirection.backward => false,
    };
    final Offset? local = _toLocal(Offset(event.dx, 0.0));
    if (local == null) {
      return towardEnd ? SelectionResult.next : SelectionResult.previous;
    }
    _selectionEnd ??= towardEnd ? _at(start) : _at(end);
    _selectionStart ??= _selectionEnd;
    final TextPosition edge = event.isEnd ? _selectionEnd! : _selectionStart!;
    final TextPosition next;
    final SelectionResult result;
    switch (event.direction) {
      case SelectionExtendDirection.previousLine:
      case SelectionExtendDirection.nextLine:
        (next, result) = _moveVertically(edge, local.dx, below: towardEnd);
      case SelectionExtendDirection.forward:
      case SelectionExtendDirection.backward:
        final double middle =
            _flow._caretTopAt(edge).dy + _flow._caretHeightAt(edge) / 2;
        next = _clamp(_flow.getPositionForOffset(Offset(local.dx, middle)));
        result = SelectionResult.end;
    }
    _setEdge(next, isEnd: event.isEnd);
    return result;
  }

  /// The position on the line above or [below] the line of [position], at
  /// [x] in the flow text's coordinates, and where it leaves the selection.
  (TextPosition, SelectionResult) _moveVertically(
    TextPosition position,
    double x, {
    required bool below,
  }) {
    final List<ui.LineMetrics> lines = _flow._layout.lineMetrics;
    if (lines.isEmpty) {
      return (
        below ? _at(end) : _at(start),
        below ? SelectionResult.next : SelectionResult.previous,
      );
    }
    final double originY = _flow._contentOrigin.dy;
    final double caretY = _flow._caretTopAt(position).dy - originY;
    int current = lines.length - 1;
    for (int i = 0; i < lines.length; i++) {
      if (lines[i].baseline > caretY) {
        current = i;
        break;
      }
    }
    final TextPosition next;
    if (below && current == lines.length - 1) {
      next = _at(end);
    } else if (!below && current == 0) {
      next = _at(start);
    } else {
      final ui.LineMetrics line = lines[below ? current + 1 : current - 1];
      next = _clamp(
        _flow.getPositionForOffset(Offset(x, line.baseline + originY)),
      );
    }
    final SelectionResult result = next.offset == start
        ? SelectionResult.previous
        : next.offset == end
        ? SelectionResult.next
        : SelectionResult.end;
    return (next, result);
  }
}

/// A [PaintingContext] that forwards everything to [_inner] and hands out
/// its canvas wrapped by [_wrap].
///
/// The inner canvas is read again on every access and wrapped anew when it
/// changed, because painting a composited child (such as a selection
/// handle's leader layer) ends the inner context's recording and starts a
/// new canvas.
final class _CanvasWrappingPaintingContext implements PaintingContext {
  _CanvasWrappingPaintingContext(this._inner, this._wrap);

  final PaintingContext _inner;
  final Canvas Function(Canvas inner) _wrap;
  Canvas? _wrappedCanvas;
  Canvas? _wrapper;

  @override
  Rect get estimatedBounds => _inner.estimatedBounds;

  @override
  Canvas get canvas {
    final Canvas innerCanvas = _inner.canvas;
    if (!identical(_wrappedCanvas, innerCanvas)) {
      _wrappedCanvas = innerCanvas;
      _wrapper = _wrap(innerCanvas);
    }
    return _wrapper!;
  }

  @override
  void paintChild(RenderObject child, Offset offset) {
    _inner.paintChild(child, offset);
  }

  @override
  void appendLayer(Layer layer) {
    // ignore: invalid_use_of_protected_member
    _inner.appendLayer(layer);
  }

  @override
  void addLayer(Layer layer) {
    _inner.addLayer(layer);
  }

  @override
  void pushLayer(
    ContainerLayer childLayer,
    PaintingContextCallback painter,
    Offset offset, {
    Rect? childPaintBounds,
  }) {
    _inner.pushLayer(
      childLayer,
      painter,
      offset,
      childPaintBounds: childPaintBounds,
    );
  }

  @override
  PaintingContext createChildContext(ContainerLayer childLayer, Rect bounds) =>
      _inner.createChildContext(childLayer, bounds);

  @override
  void stopRecordingIfNeeded() {
    _inner.stopRecordingIfNeeded();
  }

  @override
  void setIsComplexHint() {
    _inner.setIsComplexHint();
  }

  @override
  void setWillChangeHint() {
    _inner.setWillChangeHint();
  }

  @override
  ClipRectLayer? pushClipRect(
    bool needsCompositing,
    Offset offset,
    Rect clipRect,
    PaintingContextCallback painter, {
    Clip clipBehavior = Clip.hardEdge,
    ClipRectLayer? oldLayer,
  }) => _inner.pushClipRect(
    needsCompositing,
    offset,
    clipRect,
    painter,
    clipBehavior: clipBehavior,
    oldLayer: oldLayer,
  );

  @override
  ClipRRectLayer? pushClipRRect(
    bool needsCompositing,
    Offset offset,
    Rect bounds,
    RRect clipRRect,
    PaintingContextCallback painter, {
    Clip clipBehavior = Clip.antiAlias,
    ClipRRectLayer? oldLayer,
  }) => _inner.pushClipRRect(
    needsCompositing,
    offset,
    bounds,
    clipRRect,
    painter,
    clipBehavior: clipBehavior,
    oldLayer: oldLayer,
  );

  @override
  ClipPathLayer? pushClipPath(
    bool needsCompositing,
    Offset offset,
    Rect bounds,
    Path clipPath,
    PaintingContextCallback painter, {
    Clip clipBehavior = Clip.antiAlias,
    ClipPathLayer? oldLayer,
  }) => _inner.pushClipPath(
    needsCompositing,
    offset,
    bounds,
    clipPath,
    painter,
    clipBehavior: clipBehavior,
    oldLayer: oldLayer,
  );

  @override
  ColorFilterLayer pushColorFilter(
    Offset offset,
    ColorFilter colorFilter,
    PaintingContextCallback painter, {
    ColorFilterLayer? oldLayer,
  }) =>
      _inner.pushColorFilter(offset, colorFilter, painter, oldLayer: oldLayer);

  @override
  TransformLayer? pushTransform(
    bool needsCompositing,
    Offset offset,
    Matrix4 transform,
    PaintingContextCallback painter, {
    TransformLayer? oldLayer,
  }) => _inner.pushTransform(
    needsCompositing,
    offset,
    transform,
    painter,
    oldLayer: oldLayer,
  );

  @override
  OpacityLayer pushOpacity(
    Offset offset,
    int alpha,
    PaintingContextCallback painter, {
    OpacityLayer? oldLayer,
  }) => _inner.pushOpacity(offset, alpha, painter, oldLayer: oldLayer);

  @override
  void clipRectAndPaint(
    Rect rect,
    Clip clipBehavior,
    Rect bounds,
    VoidCallback painter,
  ) {
    _inner.clipRectAndPaint(rect, clipBehavior, bounds, painter);
  }

  @override
  void clipRRectAndPaint(
    RRect rrect,
    Clip clipBehavior,
    Rect bounds,
    VoidCallback painter,
  ) {
    _inner.clipRRectAndPaint(rrect, clipBehavior, bounds, painter);
  }

  @override
  ui.PictureRecorder get recorder => _inner.recorder;

  @override
  VoidCallback addCompositionCallback(CompositionCallback callback) =>
      _inner.addCompositionCallback(callback);

  @override
  ClipRSuperellipseLayer? pushClipRSuperellipse(
    bool needsCompositing,
    Offset offset,
    Rect bounds,
    RSuperellipse clipRSuperellipse,
    PaintingContextCallback painter, {
    Clip clipBehavior = Clip.antiAlias,
    ClipRSuperellipseLayer? oldLayer,
  }) => _inner.pushClipRSuperellipse(
    needsCompositing,
    offset,
    bounds,
    clipRSuperellipse,
    painter,
    clipBehavior: clipBehavior,
    oldLayer: oldLayer,
  );

  @override
  void clipRSuperellipseAndPaint(
    RSuperellipse rsuperellipse,
    Clip clipBehavior,
    Rect bounds,
    VoidCallback painter,
  ) {
    _inner.clipRSuperellipseAndPaint(
      rsuperellipse,
      clipBehavior,
      bounds,
      painter,
    );
  }

  @override
  void clipPathAndPaint(
    Path path,
    Clip clipBehavior,
    Rect bounds,
    VoidCallback painter,
  ) {
    _inner.clipPathAndPaint(path, clipBehavior, bounds, painter);
  }
}

/// The canvas a rich paragraph draws its text on while a selection covers a
/// flip piece of its find highlight: it forwards every call to [inner]
/// except [drawParagraph], which draws the paragraph's own text inside the
/// region X and the selected variant outside it, through hard-edged clips
/// around [inner]'s draw, so the passes wrap whatever [inner] does with a
/// paragraph (such as the shifted-run passes).
final class _FindTextCanvas extends ForwardingCanvas {
  _FindTextCanvas(super.inner, this._draw, this._offset);

  final MarkdownFindSelectionDraw _draw;

  /// The offset the paragraph paints at, which the region's rectangles are
  /// relative to.
  final ui.Offset _offset;

  @override
  void drawParagraph(ui.Paragraph paragraph, ui.Offset offset) {
    // The text painter draws at the paragraph's offset plus its own paint
    // offset, which the variant's painter, laid out alike, adds too.
    final ui.Offset paintOffset = offset - _offset;
    MarkdownFindSelection.paintPasses(
      inner,
      _offset,
      _draw,
      paintText: (void Function(Canvas canvas, Offset offset) draw) =>
          draw(inner, _offset),
      normal: (Canvas canvas, Offset at) =>
          canvas.drawParagraph(paragraph, at + paintOffset),
    );
  }
}

final class _HorizontalHandleFilteringPaintingContext
    implements PaintingContext {
  _HorizontalHandleFilteringPaintingContext(
    this._inner,
    this._paragraph,
    this._paintOffset,
  );

  final PaintingContext _inner;
  final RenderBox _paragraph;
  final Offset _paintOffset;

  bool _shouldSkipLayer(Layer layer) {
    if (layer is! LeaderLayer) {
      return false;
    }
    return !isLocalPointInHorizontalBand(
      _paragraph,
      layer.offset - _paintOffset,
    );
  }

  PaintingContextCallback _wrapPainter(PaintingContextCallback painter) {
    return (PaintingContext childContext, Offset childOffset) {
      painter(
        identical(childContext, _inner)
            ? this
            : _HorizontalHandleFilteringPaintingContext(
                childContext,
                _paragraph,
                childOffset,
              ),
        childOffset,
      );
    };
  }

  @override
  Rect get estimatedBounds => _inner.estimatedBounds;

  @override
  Canvas get canvas => _inner.canvas;

  @override
  void paintChild(RenderObject child, Offset offset) {
    _inner.paintChild(child, offset);
  }

  @override
  void appendLayer(Layer layer) {
    if (_shouldSkipLayer(layer)) {
      return;
    }
    // ignore: invalid_use_of_protected_member
    _inner.appendLayer(layer);
  }

  @override
  void addLayer(Layer layer) {
    if (_shouldSkipLayer(layer)) {
      return;
    }
    _inner.addLayer(layer);
  }

  @override
  void pushLayer(
    ContainerLayer childLayer,
    PaintingContextCallback painter,
    Offset offset, {
    Rect? childPaintBounds,
  }) {
    if (_shouldSkipLayer(childLayer)) {
      return;
    }
    _inner.pushLayer(
      childLayer,
      painter,
      offset,
      childPaintBounds: childPaintBounds,
    );
  }

  @override
  PaintingContext createChildContext(ContainerLayer childLayer, Rect bounds) {
    return _inner.createChildContext(childLayer, bounds);
  }

  @override
  void stopRecordingIfNeeded() {
    _inner.stopRecordingIfNeeded();
  }

  @override
  void setIsComplexHint() {
    _inner.setIsComplexHint();
  }

  @override
  void setWillChangeHint() {
    _inner.setWillChangeHint();
  }

  @override
  ClipRectLayer? pushClipRect(
    bool needsCompositing,
    Offset offset,
    Rect clipRect,
    PaintingContextCallback painter, {
    Clip clipBehavior = Clip.hardEdge,
    ClipRectLayer? oldLayer,
  }) {
    return _inner.pushClipRect(
      needsCompositing,
      offset,
      clipRect,
      _wrapPainter(painter),
      clipBehavior: clipBehavior,
      oldLayer: oldLayer,
    );
  }

  @override
  ClipRRectLayer? pushClipRRect(
    bool needsCompositing,
    Offset offset,
    Rect bounds,
    RRect clipRRect,
    PaintingContextCallback painter, {
    Clip clipBehavior = Clip.antiAlias,
    ClipRRectLayer? oldLayer,
  }) {
    return _inner.pushClipRRect(
      needsCompositing,
      offset,
      bounds,
      clipRRect,
      _wrapPainter(painter),
      clipBehavior: clipBehavior,
      oldLayer: oldLayer,
    );
  }

  @override
  ClipPathLayer? pushClipPath(
    bool needsCompositing,
    Offset offset,
    Rect bounds,
    Path clipPath,
    PaintingContextCallback painter, {
    Clip clipBehavior = Clip.antiAlias,
    ClipPathLayer? oldLayer,
  }) {
    return _inner.pushClipPath(
      needsCompositing,
      offset,
      bounds,
      clipPath,
      _wrapPainter(painter),
      clipBehavior: clipBehavior,
      oldLayer: oldLayer,
    );
  }

  @override
  ColorFilterLayer pushColorFilter(
    Offset offset,
    ColorFilter colorFilter,
    PaintingContextCallback painter, {
    ColorFilterLayer? oldLayer,
  }) {
    return _inner.pushColorFilter(
      offset,
      colorFilter,
      _wrapPainter(painter),
      oldLayer: oldLayer,
    );
  }

  @override
  TransformLayer? pushTransform(
    bool needsCompositing,
    Offset offset,
    Matrix4 transform,
    PaintingContextCallback painter, {
    TransformLayer? oldLayer,
  }) {
    return _inner.pushTransform(
      needsCompositing,
      offset,
      transform,
      _wrapPainter(painter),
      oldLayer: oldLayer,
    );
  }

  @override
  OpacityLayer pushOpacity(
    Offset offset,
    int alpha,
    PaintingContextCallback painter, {
    OpacityLayer? oldLayer,
  }) {
    return _inner.pushOpacity(
      offset,
      alpha,
      _wrapPainter(painter),
      oldLayer: oldLayer,
    );
  }

  @override
  void clipRectAndPaint(
    Rect rect,
    Clip clipBehavior,
    Rect bounds,
    VoidCallback painter,
  ) {
    _inner.clipRectAndPaint(rect, clipBehavior, bounds, painter);
  }

  @override
  void clipRRectAndPaint(
    RRect rrect,
    Clip clipBehavior,
    Rect bounds,
    VoidCallback painter,
  ) {
    _inner.clipRRectAndPaint(rrect, clipBehavior, bounds, painter);
  }

  @override
  ui.PictureRecorder get recorder => _inner.recorder;

  @override
  VoidCallback addCompositionCallback(CompositionCallback callback) {
    return _inner.addCompositionCallback(callback);
  }

  @override
  ClipRSuperellipseLayer? pushClipRSuperellipse(
    bool needsCompositing,
    Offset offset,
    Rect bounds,
    RSuperellipse clipRSuperellipse,
    PaintingContextCallback painter, {
    Clip clipBehavior = Clip.antiAlias,
    ClipRSuperellipseLayer? oldLayer,
  }) {
    return _inner.pushClipRSuperellipse(
      needsCompositing,
      offset,
      bounds,
      clipRSuperellipse,
      _wrapPainter(painter),
      clipBehavior: clipBehavior,
      oldLayer: oldLayer,
    );
  }

  @override
  void clipRSuperellipseAndPaint(
    RSuperellipse rsuperellipse,
    Clip clipBehavior,
    Rect bounds,
    VoidCallback painter,
  ) {
    _inner.clipRSuperellipseAndPaint(
      rsuperellipse,
      clipBehavior,
      bounds,
      painter,
    );
  }

  @override
  void clipPathAndPaint(
    Path path,
    Clip clipBehavior,
    Rect bounds,
    VoidCallback painter,
  ) {
    _inner.clipPathAndPaint(path, clipBehavior, bounds, painter);
  }
}

/// Returns the [MarkdownTextLayout] exposed by [renderObject] when it is a
/// [RenderMarkdownParagraph] or [_SafeRenderParagraph], or `null` otherwise.
MarkdownTextLayout? markdownTextLayoutOf(RenderObject renderObject) {
  if (renderObject is RenderMarkdownParagraph) {
    return renderObject.textLayout;
  }
  if (renderObject is _SafeRenderParagraph) {
    return renderObject.textLayout;
  }
  if (renderObject is RenderMarkdownFlowText) {
    return renderObject.textLayout;
  }
  return null;
}

/// Returns whether [paragraph] has lazily allocated a mirror [TextPainter] on
/// its [RenderParagraphLayout].
@visibleForTesting
bool debugHasParagraphMirrorPainter(RenderParagraph paragraph) =>
    paragraph is _SafeRenderParagraph && paragraph.debugHasMirrorPainter;

/// Returns the internal text-layout version counter for [renderObject] when it
/// is a [RenderMarkdownParagraph] or [_SafeRenderParagraph], or `-1` otherwise.
@visibleForTesting
int debugParagraphLayoutVersion(RenderObject renderObject) {
  if (renderObject is RenderMarkdownParagraph) {
    return renderObject._layoutVersion;
  }
  if (renderObject is _SafeRenderParagraph) {
    return renderObject._layoutVersion;
  }
  return -1;
}

/// Returns the active [InlineRunTables] attached to [renderObject] when it is
/// a [RenderMarkdownParagraph] or [_SafeRenderParagraph], or `null` otherwise.
@visibleForTesting
InlineRunTables? debugParagraphTables(RenderObject renderObject) {
  if (renderObject is RenderMarkdownParagraph) {
    return renderObject.tables;
  }
  if (renderObject is _SafeRenderParagraph) {
    return renderObject.tables;
  }
  return null;
}

/// Replaces the [InlineRunTables] of [renderObject] when it is a
/// [RenderMarkdownParagraph] or [_SafeRenderParagraph], without rebuilding the
/// widget tree.
@visibleForTesting
void debugSetParagraphTables(RenderObject renderObject, InlineRunTables value) {
  if (renderObject is RenderMarkdownParagraph) {
    renderObject.tables = value;
  } else if (renderObject is _SafeRenderParagraph) {
    renderObject.tables = value;
  }
}

/// Returns the number of RTL placeholder probe [TextPainter] layouts performed
/// by [paragraph] when backed by [_SafeRenderParagraph], or `0` otherwise.
@visibleForTesting
int debugRtlPlaceholderProbeCount(RenderParagraph paragraph) =>
    paragraph is _SafeRenderParagraph ? paragraph._debugRtlProbeCount : 0;

/// The placeholder permutation and the line of each placeholder slot that
/// [paragraph]'s last RTL placeholder probe found, when it is backed by
/// [_SafeRenderParagraph]; both `null` before a probe.
@visibleForTesting
({List<int>? permutation, List<int>? slotLines}) debugRtlPlaceholderSlots(
  RenderParagraph paragraph,
) => paragraph is _SafeRenderParagraph
    ? (
        permutation: paragraph._cachedRtlPermutation,
        slotLines: paragraph._cachedRtlSlotLines,
      )
    : (permutation: null, slotLines: null);

/// The placeholder dimensions [paragraph] last laid its text out with, in
/// slot order after the RTL placeholder permutation, when it is backed by
/// [_SafeRenderParagraph]; `null` otherwise or before a layout.
@visibleForTesting
List<PlaceholderDimensions>? debugLaidOutPlaceholderDimensions(
  RenderParagraph paragraph,
) => paragraph is _SafeRenderParagraph
    ? paragraph._lastLaidOutPlaceholderDimensions
    : null;

int _debugLineBoxProbeLayoutCount = 0;

/// Number of two-pass line-box probe layouts performed by
/// [_SafeRenderParagraph] in assert-enabled builds since the last
/// [debugResetLineBoxProbeLayoutCount] call.
@visibleForTesting
int get debugLineBoxProbeLayoutCount => _debugLineBoxProbeLayoutCount;

/// Resets [debugLineBoxProbeLayoutCount] to `0`.
@visibleForTesting
void debugResetLineBoxProbeLayoutCount() {
  _debugLineBoxProbeLayoutCount = 0;
}

/// Returns the first-line alphabetic baseline of [paragraph].
@visibleForTesting
double? debugParagraphAlphabeticBaseline(RenderParagraph paragraph) {
  // ignore: invalid_use_of_protected_member
  return paragraph.computeDistanceToActualBaseline(TextBaseline.alphabetic);
}

/// Vertical alignment mode for an inline image or `<picture>` placeholder.
enum InlineMediaVAlign {
  /// Bottom of a raster image on the alphabetic baseline; an alt-text card
  /// forwards its text baseline (`baseline`, `bottom`, or unset).
  baseline,

  /// Top edge aligned with the run font's ascent (`texttop`).
  textTop,

  /// Top edge aligned with the line box's top (`top`).
  lineTop,

  /// Bottom edge aligned with the line box's bottom (`absbottom`).
  lineBottom,

  /// Vertical midpoint on the alphabetic baseline (`middle`, `center`).
  midOnBaseline,

  /// Vertical midpoint half an x-height (`0.25em`, taking `1ex = 0.5em`) above
  /// the alphabetic baseline (`absmiddle`, `abscenter`).
  cssMiddle,
}

/// Package-internal [RenderProxyBox] reporting a computed baseline offset for
/// non-default inline image vertical alignments (`texttop`, `top`, `absbottom`,
/// `middle`, `center`, `absmiddle`, `abscenter`).
final class RenderInlineMediaBaselineBox extends RenderProxyBox {
  /// Creates a [RenderInlineMediaBaselineBox].
  RenderInlineMediaBaselineBox({
    required this._vAlign,
    required this._textStyle,
    required this._textScaler,
  });

  InlineMediaVAlign _vAlign;
  TextStyle _textStyle;
  TextScaler _textScaler;
  double? _resolvedBaselineOffset;

  /// Active vertical alignment mode.
  InlineMediaVAlign get vAlign => _vAlign;
  set vAlign(InlineMediaVAlign value) {
    if (_vAlign == value) {
      return;
    }
    _vAlign = value;
    _resolvedBaselineOffset = null;
    markNeedsLayout();
  }

  /// Resolved run [TextStyle] used for font ascent and `0.5em` x-height.
  TextStyle get textStyle => _textStyle;
  set textStyle(TextStyle value) {
    if (_textStyle == value) {
      return;
    }
    _textStyle = value;
    _resolvedBaselineOffset = null;
    markNeedsLayout();
  }

  /// Active [TextScaler] used to scale font metrics.
  TextScaler get textScaler => _textScaler;
  set textScaler(TextScaler value) {
    if (_textScaler == value) {
      return;
    }
    _textScaler = value;
    _resolvedBaselineOffset = null;
    markNeedsLayout();
  }

  /// Whether this box requires the paragraph's two-pass line-box probe.
  bool get isLineBoxAligned =>
      _vAlign == InlineMediaVAlign.lineTop ||
      _vAlign == InlineMediaVAlign.lineBottom;

  /// Stores the line-box baseline offset resolved by [_SafeRenderParagraph].
  void setResolvedLineBoxBaseline(double? offset) {
    _resolvedBaselineOffset = offset;
  }

  double get _xHeight => 0.5 * _textScaler.scale(_textStyle.fontSize ?? 16.0);

  double get _widgetSpanScale {
    final double fontSize = _textStyle.fontSize ?? 16.0;
    if (!fontSize.isFinite || fontSize <= 0.0) {
      return 1.0;
    }
    final double scaled = _textScaler.scale(fontSize);
    if (!scaled.isFinite || scaled <= 0.0) {
      return 1.0;
    }
    return scaled / fontSize;
  }

  @override
  double? computeDistanceToActualBaseline(TextBaseline baseline) {
    switch (_vAlign) {
      case InlineMediaVAlign.baseline:
        return child?.getDistanceToActualBaseline(baseline);
      case InlineMediaVAlign.textTop:
        return FontVerticalMetrics.of(_textStyle, _textScaler).ascent /
            _widgetSpanScale;
      case InlineMediaVAlign.midOnBaseline:
        return size.height * 0.5;
      case InlineMediaVAlign.cssMiddle:
        return size.height * 0.5 + (_xHeight * 0.5) / _widgetSpanScale;
      case InlineMediaVAlign.lineTop:
        return (_resolvedBaselineOffset ??
                FontVerticalMetrics.of(_textStyle, _textScaler).ascent) /
            _widgetSpanScale;
      case InlineMediaVAlign.lineBottom:
        return _resolvedBaselineOffset != null
            ? _resolvedBaselineOffset! / _widgetSpanScale
            : (size.height -
                  FontVerticalMetrics.of(_textStyle, _textScaler).descent /
                      _widgetSpanScale);
    }
  }

  @override
  double? computeDryBaseline(
    BoxConstraints constraints,
    TextBaseline baseline,
  ) {
    switch (_vAlign) {
      case InlineMediaVAlign.baseline:
        try {
          return child?.getDryBaseline(constraints, baseline);
        } on FlutterError {
          return null;
        }
      case InlineMediaVAlign.textTop:
        return FontVerticalMetrics.of(_textStyle, _textScaler).ascent /
            _widgetSpanScale;
      case InlineMediaVAlign.midOnBaseline:
        final Size drySize =
            child?.getDryLayout(constraints) ?? constraints.smallest;
        return drySize.height * 0.5;
      case InlineMediaVAlign.cssMiddle:
        final Size drySize =
            child?.getDryLayout(constraints) ?? constraints.smallest;
        return drySize.height * 0.5 + (_xHeight * 0.5) / _widgetSpanScale;
      case InlineMediaVAlign.lineTop:
        return FontVerticalMetrics.of(_textStyle, _textScaler).ascent /
            _widgetSpanScale;
      case InlineMediaVAlign.lineBottom:
        final Size drySize =
            child?.getDryLayout(constraints) ?? constraints.smallest;
        return drySize.height -
            FontVerticalMetrics.of(_textStyle, _textScaler).descent /
                _widgetSpanScale;
    }
  }
}

RenderInlineMediaBaselineBox? _findInlineMediaBaselineBox(RenderBox root) =>
    _findInPlaceholder<RenderInlineMediaBaselineBox>(root);

/// The first [T] at or below [root], the child of a paragraph's placeholder,
/// through the single-child boxes the framework and the engine put around it.
T? _findInPlaceholder<T extends Object>(RenderBox root) {
  RenderBox? cursor = root;
  for (int hops = 0; cursor != null && hops < 8; hops++) {
    if (cursor case final T found) {
      return found;
    }
    if (cursor case final RenderObjectWithChildMixin<RenderBox> wrapper) {
      cursor = wrapper.child;
    } else {
      break;
    }
  }
  return null;
}

/// The [MarkdownLeastWidthBox.leastWidthFor] of a paragraph [oneLine] wide on
/// one line without its floats, whose placeholder children start at
/// [firstChild].
///
/// Each inline block among them ([MarkdownInlineBlockBox]) needs its own least
/// width; the text around the blocks needs its longest line's, up to
/// [leastTextWidth], beside the [floatMargins] of the images that float
/// ([placedFloats], by child). The lines are those [layOutLines] lays out with
/// every block too wide to share one.
double _leastRunWidth({
  required RenderBox? firstChild,
  required RenderBox? Function(RenderBox child) childAfter,
  required double oneLine,
  required double leastTextWidth,
  required void Function(
    List<PlaceholderDimensions> dimensions,
    double maxWidth,
    void Function(TextPainter painter) read,
  )
  layOutLines,
  List<MarkdownFloatSide?> placedFloats = const <MarkdownFloatSide?>[],
  double floatMargins = 0.0,
}) {
  final double blockLine = oneLine + 1.0;
  final List<PlaceholderDimensions> dimensions = <PlaceholderDimensions>[];
  double blocks = 0.0;
  bool holdsBlocks = false;
  int floats = 0;
  int index = 0;
  for (
    RenderBox? child = firstChild;
    child != null;
    child = childAfter(child), index++
  ) {
    if (index < placedFloats.length &&
        placedFloats[index] != null &&
        floats++ < maxFloatsPerFlow) {
      continue;
    }
    final double width = child.getMaxIntrinsicWidth(double.infinity);
    final MarkdownInlineBlockBox? block =
        _findInPlaceholder<MarkdownInlineBlockBox>(child);
    if (block != null) {
      holdsBlocks = true;
      // A placeholder scales its child by the run's text scale.
      final double own = (block as RenderBox).getMaxIntrinsicWidth(
        double.infinity,
      );
      final double scale = own > 0.0 ? width / own : 1.0;
      blocks = math.max(
        blocks,
        scale * block.leastWidthFor(leastTextWidth / scale),
      );
    }
    dimensions.add(
      PlaceholderDimensions(
        size: Size(block == null ? width : blockLine, 0.0),
        alignment: ui.PlaceholderAlignment.baseline,
        baseline: TextBaseline.alphabetic,
        baselineOffset: 0.0,
      ),
    );
  }
  double longestLine = oneLine;
  if (holdsBlocks) {
    longestLine = 0.0;
    layOutLines(dimensions, blockLine, (TextPainter painter) {
      for (final ui.LineMetrics line in painter.computeLineMetrics()) {
        if (line.width < blockLine - precisionErrorTolerance) {
          longestLine = math.max(longestLine, line.width);
        }
      }
    });
  }
  return math.max(blocks, floatMargins + math.min(longestLine, leastTextWidth));
}

/// [WidgetSpan] subclass that forwards [PlaceholderDimensions.alignment] to
/// [ui.ParagraphBuilder.addPlaceholder] so permuted placeholder dimensions
/// carry each child's vertical alignment and baseline into SkParagraph.
final class _DimensionAlignedWidgetSpan extends WidgetSpan {
  const _DimensionAlignedWidgetSpan({
    required super.child,
    super.alignment = ui.PlaceholderAlignment.bottom,
    super.baseline,
    super.style,
  });

  @override
  void build(
    ui.ParagraphBuilder builder, {
    TextScaler textScaler = TextScaler.noScaling,
    List<PlaceholderDimensions>? dimensions,
  }) {
    assert(debugAssertIsValid());
    assert(dimensions != null);
    final bool hasStyle = style != null;
    if (hasStyle) {
      builder.pushStyle(style!.getTextStyle(textScaler: textScaler));
    }
    assert(builder.placeholderCount < dimensions!.length);
    final PlaceholderDimensions currentDimensions =
        dimensions![builder.placeholderCount];
    builder.addPlaceholder(
      currentDimensions.size.width,
      currentDimensions.size.height,
      currentDimensions.alignment,
      baseline: currentDimensions.baseline,
      baselineOffset: currentDimensions.baselineOffset,
    );
    if (hasStyle) {
      builder.pop();
    }
  }
}

InlineSpan _wrapMixedAlignmentWidgetSpans(InlineSpan root) {
  ui.PlaceholderAlignment? firstAlignment;
  TextBaseline? firstBaseline;
  bool seenFirst = false;
  bool hasMixed = false;

  void scan(InlineSpan span) {
    if (hasMixed) {
      return;
    }
    if (span is WidgetSpan && span.runtimeType == WidgetSpan) {
      if (!seenFirst) {
        seenFirst = true;
        firstAlignment = span.alignment;
        firstBaseline = span.baseline;
      } else if (span.alignment != firstAlignment ||
          span.baseline != firstBaseline) {
        hasMixed = true;
      }
      return;
    }
    if (span is TextSpan && span.children != null) {
      for (final InlineSpan child in span.children!) {
        scan(child);
        if (hasMixed) {
          return;
        }
      }
    }
  }

  scan(root);
  if (!hasMixed) {
    return root;
  }

  InlineSpan rewrite(InlineSpan span) {
    if (span is WidgetSpan && span.runtimeType == WidgetSpan) {
      return _DimensionAlignedWidgetSpan(
        child: span.child,
        alignment: span.alignment,
        baseline: span.baseline,
        style: span.style,
      );
    }
    if (span is TextSpan &&
        span.runtimeType == TextSpan &&
        span.children != null) {
      return TextSpan(
        text: span.text,
        children: span.children!.map(rewrite).toList(growable: false),
        style: span.style,
        recognizer: span.recognizer,
        mouseCursor: span.mouseCursor,
        onEnter: span.onEnter,
        onExit: span.onExit,
        semanticsLabel: span.semanticsLabel,
        semanticsIdentifier: span.semanticsIdentifier,
        locale: span.locale,
        spellOut: span.spellOut,
      );
    }
    return span;
  }

  return rewrite(root);
}

/// [isPotentialRtlCodeUnit], the prefilter that admits every code unit of
/// an R, AL or AN code point, for tests.
@visibleForTesting
bool debugIsPotentialRtlCodeUnit(int codeUnit) =>
    isPotentialRtlCodeUnit(codeUnit);

/// [hasStrongDirInRange], the run-break scan of the placeholder
/// permutation, for tests.
@visibleForTesting
bool debugHasStrongDirInRange(
  String plainText,
  int start,
  int end,
  TextDirection targetDir,
) => hasStrongDirInRange(plainText, start, end, targetDir);

final class _SafeRichText extends RichText implements _ParagraphHostWidget {
  _SafeRichText({
    required InlineSpan text,
    this.selectionHost,
    super.textAlign = TextAlign.start,
    super.textDirection,
    super.softWrap = true,
    super.overflow = TextOverflow.clip,
    super.textScaler = TextScaler.noScaling,
    super.maxLines,
    super.locale,
    super.strutStyle,
    super.textWidthBasis = TextWidthBasis.parent,
    super.textHeightBehavior,
    super.selectionRegistrar,
    super.selectionColor,
    this.codeTabStops = false,
    this.tables = InlineRunTables.empty,
    this.focusedControlId,
    this.focusState,
    this.focusBorderColor = const Color(0xFF000000),
    this.focusBorderWidth = 0.0,
    this.focusBorderRadius = 4.0,
    this.onDidLayout,
  }) : super(text: _wrapMixedAlignmentWidgetSpans(text));

  @override
  final _SafeRichTextSelectionContainerDelegate? selectionHost;

  final VoidCallback? onDidLayout;

  /// Whether the paragraph is laid out wide enough for each line of code text
  /// that the layout insets (see `codeTabStopsInsetsLines`).
  final bool codeTabStops;

  /// Per-paragraph shifted-run and inline-control tables.
  final InlineRunTables tables;

  /// Live listenable publishing the currently focused inline control ID.
  final ValueListenable<String?>? focusedControlId;

  /// Focus state query/request bridge backing `assembleInlineSemantics`.
  final InlineControlFocusState? focusState;

  /// Stroke color of the inline control focus ring.
  final Color focusBorderColor;

  /// Stroke width of the inline control focus ring.
  final double focusBorderWidth;

  /// Corner radius of the inline control focus ring.
  final double focusBorderRadius;

  @override
  _ParagraphHostElement createElement() => _ParagraphHostElement(this);

  @override
  _SafeRenderParagraph createRenderObject(BuildContext context) {
    assert(textDirection != null || debugCheckHasDirectionality(context));
    final _SafeRenderParagraph renderObject =
        _SafeRenderParagraph(
            text,
            textAlign: textAlign,
            textDirection: textDirection ?? Directionality.of(context),
            softWrap: softWrap,
            overflow: overflow,
            textScaler: textScaler,
            maxLines: maxLines,
            strutStyle: strutStyle,
            textWidthBasis: textWidthBasis,
            textHeightBehavior: textHeightBehavior,
            locale: locale ?? Localizations.maybeLocaleOf(context),
            registrar: selectionRegistrar,
            selectionColor: selectionColor,
            tables: tables,
            focusedControlId: focusedControlId,
            focusState: focusState,
            focusBorderColor: focusBorderColor,
            focusBorderWidth: focusBorderWidth,
            focusBorderRadius: focusBorderRadius,
          )
          ..onDidLayout = onDidLayout
          ..codeTabStops = codeTabStops;
    super.updateRenderObject(context, renderObject);
    return renderObject;
  }

  @override
  void updateRenderObject(BuildContext context, RenderParagraph renderObject) {
    super.updateRenderObject(context, renderObject);
    if (renderObject is _SafeRenderParagraph) {
      renderObject
        ..onDidLayout = onDidLayout
        ..codeTabStops = codeTabStops
        ..tables = tables
        ..focusedControlId = focusedControlId
        ..focusState = focusState
        ..focusBorderColor = focusBorderColor
        ..focusBorderWidth = focusBorderWidth
        ..focusBorderRadius = focusBorderRadius;
    }
  }
}

/// Drop-in [Text] replacement that guards paragraph selection and screen-order
/// layout readiness across debug, profile, and release builds.
///
/// Inside an enclosing [SelectionContainer] (such as `SelectionArea` or
/// `MarkdownView`), [MarkdownRichText] wraps its text in a layout-aware
/// [SelectionContainer] backed by [_SafeRenderParagraph] rather than relying on
/// [RenderObject.debugNeedsLayout], which always returns `false` in profile and
/// release builds. This prevents stale-layout assertions and crashes when
/// off-screen kept-alive sliver items rebuild during theme toggles, font loads,
/// or document updates while preserving identical typography and metrics to
/// Flutter's [Text].
///
/// Outside a selection scope (including under [SelectionContainer.disabled]),
/// [MarkdownRichText] renders a non-selectable paragraph directly.
final class MarkdownRichText extends Text {
  /// Creates a layout-safe selectable text widget displaying [data].
  ///
  /// Parameters match [Text.new]. When [style] is `null`, the widget inherits
  /// from the closest enclosing [DefaultTextStyle].
  const MarkdownRichText(
    super.data, {
    super.key,
    super.style,
    super.strutStyle,
    super.textAlign,
    super.textDirection,
    super.locale,
    super.softWrap,
    super.overflow,
    @Deprecated(
      'Use textScaler instead. '
      'Use of textScaleFactor was deprecated in preparation for the upcoming nonlinear text scaling support. '
      'This feature was deprecated after v3.12.0-2.0.pre.',
    )
    // ignore: deprecated_member_use
    super.textScaleFactor,
    super.textScaler,
    super.maxLines,
    super.semanticsLabel,
    super.semanticsIdentifier,
    super.textWidthBasis,
    super.textHeightBehavior,
    super.selectionColor,
    this.codeTabStops = false,
  }) : _tables = InlineRunTables.empty,
       _focusedControlId = null,
       _focusState = null,
       _focusBorderColor = const Color(0xFF000000),
       _focusBorderWidth = 0.0,
       _focusBorderRadius = 4.0;

  /// Creates a layout-safe selectable text widget with an [InlineSpan] tree.
  ///
  /// Parameters match [Text.rich]. Supports nested [TextSpan]s and
  /// [WidgetSpan]s while ensuring screen-order comparisons, triple-click
  /// paragraph selection, and drag selection wait until layout is clean.
  const MarkdownRichText.rich(
    super.textSpan, {
    super.key,
    super.style,
    super.strutStyle,
    super.textAlign,
    super.textDirection,
    super.locale,
    super.softWrap,
    super.overflow,
    @Deprecated(
      'Use textScaler instead. '
      'Use of textScaleFactor was deprecated in preparation for the upcoming nonlinear text scaling support. '
      'This feature was deprecated after v3.12.0-2.0.pre.',
    )
    // ignore: deprecated_member_use
    super.textScaleFactor,
    super.textScaler,
    super.maxLines,
    super.semanticsLabel,
    super.semanticsIdentifier,
    super.textWidthBasis,
    super.textHeightBehavior,
    super.selectionColor,
    this.codeTabStops = false,
  }) : _tables = InlineRunTables.empty,
       _focusedControlId = null,
       _focusState = null,
       _focusBorderColor = const Color(0xFF000000),
       _focusBorderWidth = 0.0,
       _focusBorderRadius = 4.0,
       super.rich();

  const MarkdownRichText._richWithTables(
    super.textSpan, {
    super.key,
    super.style,
    super.strutStyle,
    super.textAlign,
    super.textDirection,
    super.locale,
    super.softWrap,
    super.overflow,
    super.textScaler,
    super.maxLines,
    super.semanticsLabel,
    super.semanticsIdentifier,
    super.textWidthBasis,
    super.textHeightBehavior,
    super.selectionColor,
    this.codeTabStops = false,
    this._tables = InlineRunTables.empty,
    this._focusedControlId,
    this._focusState,
    this._focusBorderColor = const Color(0xFF000000),
    this._focusBorderWidth = 0.0,
    this._focusBorderRadius = 4.0,
  }) : super.rich();

  /// Whether each tab in the text draws to the next stop of eight space
  /// advances, as code text does in a browser (`tab-size: 8`).
  ///
  /// When true, [build] passes its span to `applyMarkdownCodeTabStops` after
  /// merging the [MediaQuery] text-spacing overrides into it, with the
  /// resolved text scaler, direction ([textDirection], else the ambient
  /// [Directionality], else left-to-right) and alignment. This is the one
  /// place the two meet in this order, since an override merged after the tab
  /// stops would replace each tab's letter spacing; a builder that lays its
  /// code text out through [MarkdownRichText] sets this flag and does not call
  /// the function itself. The text keeps its tab characters. The paragraph is laid out at
  /// a width that holds each line the layout insets by half its first
  /// character's letter spacing, such as a line that starts with a tab, in its
  /// layout, its intrinsic widths and its dry layout. Defaults to false.
  final bool codeTabStops;

  final InlineRunTables _tables;
  final ValueListenable<String?>? _focusedControlId;
  final InlineControlFocusState? _focusState;
  final Color _focusBorderColor;
  final double _focusBorderWidth;
  final double _focusBorderRadius;

  @override
  Widget build(BuildContext context) {
    final DefaultTextStyle defaultTextStyle = DefaultTextStyle.of(context);
    TextStyle? effectiveTextStyle = style;
    if (style == null || style!.inherit) {
      effectiveTextStyle = defaultTextStyle.style.merge(style);
    }
    if (MediaQuery.boldTextOf(context)) {
      effectiveTextStyle = effectiveTextStyle!.merge(
        const TextStyle(fontWeight: FontWeight.bold),
      );
    }
    final double? lineHeightScaleFactor =
        MediaQuery.maybeLineHeightScaleFactorOverrideOf(context);
    final double? letterSpacing = MediaQuery.maybeLetterSpacingOverrideOf(
      context,
    );
    final double? wordSpacing = MediaQuery.maybeWordSpacingOverrideOf(context);
    final TextSpan spacedTextSpan = _applyTextSpacingOverrides(
      lineHeightScaleFactor: lineHeightScaleFactor,
      letterSpacing: letterSpacing,
      wordSpacing: wordSpacing,
      textSpan: TextSpan(
        style: effectiveTextStyle,
        text: data,
        locale: locale,
        children: textSpan != null ? <InlineSpan>[textSpan!] : null,
      ),
    );
    final StrutStyle? effectiveStrutStyle = strutStyle?.merge(
      StrutStyle(height: lineHeightScaleFactor),
    );
    final SelectionRegistrar? registrar = SelectionContainer.maybeOf(context);
    // ignore: deprecated_member_use
    final double? deprecatedScaleFactor = textScaleFactor;
    final TextScaler resolvedTextScaler = switch ((
      textScaler,
      deprecatedScaleFactor,
    )) {
      (final TextScaler scaler, _) => scaler,
      (null, final double scaleFactor) => TextScaler.linear(scaleFactor),
      (null, null) => MediaQuery.textScalerOf(context),
    };
    final TextAlign resolvedTextAlign =
        textAlign ?? defaultTextStyle.textAlign ?? TextAlign.start;
    final TextSpan effectiveTextSpan = codeTabStops
        ? applyMarkdownCodeTabStops(
            spacedTextSpan,
            textScaler: resolvedTextScaler,
            textDirection:
                textDirection ??
                Directionality.maybeOf(context) ??
                TextDirection.ltr,
            textAlign: resolvedTextAlign,
          )
        : spacedTextSpan;
    final bool resolvedSoftWrap = softWrap ?? defaultTextStyle.softWrap;
    final TextOverflow resolvedOverflow =
        overflow ?? effectiveTextStyle?.overflow ?? defaultTextStyle.overflow;
    final int? resolvedMaxLines = maxLines ?? defaultTextStyle.maxLines;
    final TextWidthBasis resolvedTextWidthBasis =
        textWidthBasis ?? defaultTextStyle.textWidthBasis;
    final ui.TextHeightBehavior? resolvedTextHeightBehavior =
        textHeightBehavior ??
        defaultTextStyle.textHeightBehavior ??
        DefaultTextHeightBehavior.maybeOf(context);
    final Color resolvedSelectionColor =
        selectionColor ??
        DefaultSelectionStyle.of(context).selectionColor ??
        DefaultSelectionStyle.defaultColor;

    late Widget result;
    if (registrar != null) {
      result = MouseRegion(
        cursor:
            DefaultSelectionStyle.of(context).mouseCursor ??
            SystemMouseCursors.text,
        child: _SafeSelectableTextContainer(
          buildHost: (_SafeRichTextSelectionContainerDelegate delegate) =>
              _SafeRichText(
                selectionHost: delegate,
                selectionRegistrar: delegate,
                onDidLayout: delegate._handleParagraphDidLayout,
                textAlign: resolvedTextAlign,
                textDirection: textDirection,
                locale: locale,
                softWrap: resolvedSoftWrap,
                overflow: resolvedOverflow,
                textScaler: resolvedTextScaler,
                maxLines: resolvedMaxLines,
                strutStyle: effectiveStrutStyle,
                textWidthBasis: resolvedTextWidthBasis,
                textHeightBehavior: resolvedTextHeightBehavior,
                selectionColor: resolvedSelectionColor,
                codeTabStops: codeTabStops,
                tables: _tables,
                focusedControlId: _focusedControlId,
                focusState: _focusState,
                focusBorderColor: _focusBorderColor,
                focusBorderWidth: _focusBorderWidth,
                focusBorderRadius: _focusBorderRadius,
                text: effectiveTextSpan,
              ),
        ),
      );
    } else {
      result = _SafeRichText(
        textAlign: resolvedTextAlign,
        textDirection: textDirection,
        locale: locale,
        softWrap: resolvedSoftWrap,
        overflow: resolvedOverflow,
        textScaler: resolvedTextScaler,
        maxLines: resolvedMaxLines,
        strutStyle: effectiveStrutStyle,
        textWidthBasis: resolvedTextWidthBasis,
        textHeightBehavior: resolvedTextHeightBehavior,
        selectionColor: resolvedSelectionColor,
        codeTabStops: codeTabStops,
        tables: _tables,
        focusedControlId: _focusedControlId,
        focusState: _focusState,
        focusBorderColor: _focusBorderColor,
        focusBorderWidth: _focusBorderWidth,
        focusBorderRadius: _focusBorderRadius,
        text: effectiveTextSpan,
      );
    }
    if (semanticsLabel != null || semanticsIdentifier != null) {
      result = Semantics(
        textDirection: textDirection,
        label: semanticsLabel,
        identifier: semanticsIdentifier,
        child: ExcludeSemantics(
          excluding: semanticsLabel != null,
          child: result,
        ),
      );
    }
    return result;
  }
}

/// Package-internal factory creating a [MarkdownRichText] backed by [textSpan]
/// and carrying [tables] without altering public [MarkdownRichText]
/// constructors.
@internal
MarkdownRichText createMarkdownRichText(
  InlineSpan textSpan, {
  Key? key,
  TextStyle? style,
  StrutStyle? strutStyle,
  TextAlign? textAlign,
  TextDirection? textDirection,
  Locale? locale,
  bool? softWrap,
  TextOverflow? overflow,
  TextScaler? textScaler,
  int? maxLines,
  String? semanticsLabel,
  String? semanticsIdentifier,
  TextWidthBasis? textWidthBasis,
  ui.TextHeightBehavior? textHeightBehavior,
  Color? selectionColor,
  bool codeTabStops = false,
  InlineRunTables tables = InlineRunTables.empty,
  ValueListenable<String?>? focusedControlId,
  InlineControlFocusState? focusState,
  Color focusBorderColor = const Color(0xFF000000),
  double focusBorderWidth = 0.0,
  double focusBorderRadius = 4.0,
}) => MarkdownRichText._richWithTables(
  textSpan,
  key: key,
  style: style,
  strutStyle: strutStyle,
  textAlign: textAlign,
  textDirection: textDirection,
  locale: locale,
  softWrap: softWrap,
  overflow: overflow,
  textScaler: textScaler,
  maxLines: maxLines,
  semanticsLabel: semanticsLabel,
  semanticsIdentifier: semanticsIdentifier,
  textWidthBasis: textWidthBasis,
  textHeightBehavior: textHeightBehavior,
  selectionColor: selectionColor,
  codeTabStops: codeTabStops,
  tables: tables,
  focusedControlId: focusedControlId,
  focusState: focusState,
  focusBorderColor: focusBorderColor,
  focusBorderWidth: focusBorderWidth,
  focusBorderRadius: focusBorderRadius,
);

/// A paragraph host ([MarkdownParagraphHost]) under its own selection
/// container, whose delegate selects the host's text and the selectables its
/// inline widgets draw.
///
/// [buildHost] builds the host for the delegate, which the host's widget
/// binds itself to ([_ParagraphHostElement]).
final class _SafeSelectableTextContainer extends StatefulWidget {
  const _SafeSelectableTextContainer({required this.buildHost});

  /// Builds the paragraph host that the given delegate serves.
  final Widget Function(_SafeRichTextSelectionContainerDelegate delegate)
  buildHost;

  @override
  State<_SafeSelectableTextContainer> createState() =>
      _SafeSelectableTextContainerState();
}

final class _SafeSelectableTextContainerState
    extends State<_SafeSelectableTextContainer> {
  final _SafeRichTextSelectionContainerDelegate _selectionDelegate =
      _SafeRichTextSelectionContainerDelegate();

  @override
  void dispose() {
    _selectionDelegate.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SelectionContainer(
    delegate: _selectionDelegate,
    child: widget.buildHost(_selectionDelegate),
  );
}

/// A widget whose render object is a paragraph host, bound by its element
/// ([_ParagraphHostElement]) to the selection delegate it serves.
abstract interface class _ParagraphHostWidget {
  /// The delegate the host serves, or `null` outside a selection.
  _SafeRichTextSelectionContainerDelegate? get selectionHost;
}

/// The element of a paragraph host's widget ([_ParagraphHostWidget]): it
/// binds the delegate the widget names to itself while it is mounted, so the
/// delegate reads the host's render object and the elements of its
/// placeholders directly.
final class _ParagraphHostElement extends MultiChildRenderObjectElement {
  _ParagraphHostElement(super.widget);

  _SafeRichTextSelectionContainerDelegate? _boundTo;

  void _bind() {
    final _SafeRichTextSelectionContainerDelegate? next =
        (widget as _ParagraphHostWidget).selectionHost;
    if (identical(next, _boundTo)) {
      return;
    }
    _boundTo?._unbindHost(this);
    _boundTo = next;
    next?._bindHost(this);
  }

  @override
  void mount(Element? parent, Object? newSlot) {
    super.mount(parent, newSlot);
    _bind();
  }

  @override
  void update(MultiChildRenderObjectWidget newWidget) {
    super.update(newWidget);
    _bind();
  }

  @override
  void unmount() {
    _boundTo?._unbindHost(this);
    _boundTo = null;
    super.unmount();
  }
}

const double _kSafeSelectableVerticalThreshold = 3.0;

/// Compares two screen-space rectangles in top-to-bottom, left-to-right
/// reading order while ordering non-finite rectangles deterministically.
int compareScreenOrderRects(Rect rectA, Rect rectB) {
  final bool finiteA = rectA.isFinite;
  final bool finiteB = rectB.isFinite;
  if (!finiteA || !finiteB) {
    if (!finiteA && !finiteB) {
      return 0;
    }
    return finiteA ? 1 : -1;
  }
  if (rectA == rectB) {
    return 0;
  }
  final int vertical = _compareScreenOrderVertically(rectA, rectB);
  if (vertical != 0) {
    return vertical;
  }
  return _compareScreenOrderHorizontally(rectA, rectB);
}

int _compareScreenOrderVertically(Rect a, Rect b) {
  if ((a.top - b.top < _kSafeSelectableVerticalThreshold &&
          a.bottom - b.bottom > -_kSafeSelectableVerticalThreshold) ||
      (b.top - a.top < _kSafeSelectableVerticalThreshold &&
          b.bottom - a.bottom > -_kSafeSelectableVerticalThreshold)) {
    return 0;
  }
  if ((a.top - b.top).abs() > _kSafeSelectableVerticalThreshold) {
    return a.top.compareTo(b.top);
  }
  final int byBottom = a.bottom.compareTo(b.bottom);
  return byBottom != 0 ? byBottom : a.top.compareTo(b.top);
}

int _compareScreenOrderHorizontally(Rect a, Rect b) {
  if ((a.left - b.left).abs() < precisionErrorTolerance &&
      (a.right - b.right).abs() < precisionErrorTolerance) {
    return 0;
  }
  if (a.left - b.left < precisionErrorTolerance &&
      a.right - b.right > -precisionErrorTolerance) {
    return -1;
  }
  if (b.left - a.left < precisionErrorTolerance &&
      b.right - a.right > -precisionErrorTolerance) {
    return 1;
  }
  if ((a.left - b.left).abs() > precisionErrorTolerance) {
    return a.left.compareTo(b.left);
  }
  final int byRight = a.right.compareTo(b.right);
  return byRight != 0 ? byRight : a.left.compareTo(b.left);
}

typedef _SafeSelectionInfo = ({int contentLength, SelectedContentRange? range});

/// What a paragraph host's selection holds, in its content text.
final class _RichSelection {
  _RichSelection(this.content, this.placeholderOffsets);

  /// The paragraph's content text.
  final String content;

  /// The content offset of each placeholder, in text order.
  final List<int> placeholderOffsets;

  /// The selected content ranges of the paragraph's own text: each range a
  /// text run of the paragraph selects and each U+FFFC the author typed that
  /// the selection holds, in content order once [addTypedObjectCharacters]
  /// has run.
  final List<(int, int)> own = <(int, int)>[];

  /// The copied text of the nested selectables under each placeholder, by
  /// placeholder index, in the delegate's order.
  final Map<int, List<String>> nested = <int, List<String>>{};

  /// The copied text of nested selectables no placeholder was found for.
  final List<String> unplaced = <String>[];

  /// Adds each of [offsets], the U+FFFC code units the author typed that the
  /// selection holds, to [own] as a range of its own, and sorts [own] in
  /// content order.
  void addTypedObjectCharacters(List<int> offsets) {
    for (final int at in offsets) {
      own.add((at, at + 1));
    }
    own.sort(((int, int) a, (int, int) b) => a.$1.compareTo(b.$1));
  }
}

/// The selection of the paragraph host ([MarkdownParagraphHost]) that
/// [selectable] selects, in that host's content offsets (see
/// `_SafeRichTextSelectionContainerDelegate.selectedBaseRange`), or `null`
/// for any other [Selectable] or when nothing in it is selected.
(int, int)? selectedBaseRangeOf(Selectable selectable) =>
    _richDelegateOf(selectable)?.selectedBaseRange();

/// One placeholder of a paragraph host: the element child that draws its
/// inline widget, and the nested selectables that widget draws, in the
/// paragraph's selection order.
///
/// `child` is `null` when the paragraph's element children do not number
/// its placeholders, as for a run built outside the engine's inline builders.
typedef MarkdownPlaceholderSelectables = ({
  Element? child,
  List<Selectable> selectables,
});

/// The placeholders of the paragraph host that [selectable] selects, by
/// index in [MarkdownTextLeaf.leafPlaceholders], each with the nested
/// selectables assigned to it; `null` for any other [Selectable] or before
/// the paragraph is mounted.
///
/// The assignment is the one the paragraph's own copy reads (see
/// `_SafeRichTextSelectionContainerDelegate.placeholderSelectables`).
List<MarkdownPlaceholderSelectables>? placeholderSelectablesOf(
  Selectable selectable,
) => _richDelegateOf(selectable)?.placeholderSelectables();

/// The delegate of a paragraph host's selection container: it selects the
/// host's own fragments and the selectables the host's inline widgets draw,
/// for a rich paragraph and a flow text alike, reading the host it is bound
/// to ([MarkdownParagraphHost]).
final class _SafeRichTextSelectionContainerDelegate
    extends StaticSelectionContainerDelegate {
  _SafeRichTextSelectionContainerDelegate();

  /// The element of the paragraph host this delegate serves, bound while it
  /// is mounted ([_ParagraphHostElement]).
  RenderObjectElement? _hostElement;
  final Map<Selectable, int> _registrationOrder =
      Map<Selectable, int>.identity();
  final Set<Selectable> _trackedSelectables = <Selectable>{};
  int _nextRegistrationOrder = 0;

  bool _needsReorderAfterLayout = false;
  bool _pendingSelectAll = false;
  bool _needsSyncAfterLayout = false;
  bool _postFrameFlushScheduled = false;
  bool _disposed = false;
  bool _hasActiveHandleLayers = false;

  bool get hasActiveHandleLayers => _hasActiveHandleLayers;

  @override
  void pushHandleLayers(LayerLink? startHandle, LayerLink? endHandle) {
    _hasActiveHandleLayers = startHandle != null || endHandle != null;
    super.pushHandleLayers(startHandle, endHandle);
  }

  /// Binds the host that [element] draws as the paragraph this delegate
  /// serves.
  void _bindHost(RenderObjectElement element) {
    _hostElement = element;
  }

  /// Unbinds [element] if it is the bound host.
  void _unbindHost(RenderObjectElement element) {
    if (identical(_hostElement, element)) {
      _hostElement = null;
    }
  }

  /// The paragraph host this delegate serves, or `null` while none is
  /// mounted.
  MarkdownParagraphHost? get _paragraph {
    if (_hostElement?.renderObject case final MarkdownParagraphHost host) {
      return host;
    }
    return null;
  }

  bool _isSubtreeLayoutReady() {
    final MarkdownParagraphHost? p = _paragraph;
    if (p == null || !p.isLayoutClean) {
      return false;
    }
    for (final Selectable s in _trackedSelectables) {
      if (!p.selectableBelongsToParagraph(s) && !isSelectableLayoutReady(s)) {
        return false;
      }
    }
    return true;
  }

  void _schedulePostFrameFlush() {
    if (_postFrameFlushScheduled || _disposed) {
      return;
    }
    _postFrameFlushScheduled = true;
    SchedulerBinding.instance.addPostFrameCallback((Duration _) {
      _postFrameFlushScheduled = false;
      if (_disposed || !_isSubtreeLayoutReady()) {
        return;
      }
      _flushDeferredUpdatesAfterLayout();
    });
  }

  void _handleParagraphDidLayout() {
    if (_disposed) {
      return;
    }
    if (!_needsReorderAfterLayout &&
        !_pendingSelectAll &&
        !_needsSyncAfterLayout) {
      return;
    }
    _schedulePostFrameFlush();
  }

  (int start, int end)? _captureParagraphSelection(
    MarkdownParagraphHost paragraph,
  ) {
    if (!value.hasSelection) {
      return null;
    }
    final int startIdx = currentSelectionStartIndex;
    final int endIdx = currentSelectionEndIndex;
    if (startIdx < 0 ||
        startIdx >= selectables.length ||
        endIdx < 0 ||
        endIdx >= selectables.length) {
      return null;
    }
    final Selectable startSel = selectables[startIdx];
    final Selectable endSel = selectables[endIdx];
    if (!paragraph.selectableBelongsToParagraph(startSel) ||
        !paragraph.selectableBelongsToParagraph(endSel)) {
      return null;
    }
    final int? startOffset = startSel.getSelection()?.startOffset;
    final int? endOffset = endSel.getSelection()?.endOffset;
    if (startOffset == null || endOffset == null) {
      return null;
    }
    return (startOffset, endOffset);
  }

  void _handleShiftsChanged() {
    if (_disposed) {
      return;
    }
    _needsReorderAfterLayout = true;
    _resortIfNeeded();
  }

  void _flushDeferredUpdatesAfterLayout() {
    _resortIfNeeded();
    _resolvePendingEdges();
    final bool runSelectAll = _pendingSelectAll;
    _pendingSelectAll = false;
    final bool runSync = _needsSyncAfterLayout;
    _needsSyncAfterLayout = false;
    if (runSelectAll) {
      if (selectables.isNotEmpty) {
        super.handleSelectAll(const SelectAllSelectionEvent());
        _recordWholeParagraph();
      }
      layoutDidChange();
      return;
    }
    if (runSync) {
      didChangeSelectables();
    }
    layoutDidChange();
  }

  void _resortIfNeeded() {
    if (!_needsReorderAfterLayout || !_isSubtreeLayoutReady()) {
      return;
    }
    _needsReorderAfterLayout = false;
    if (selectables.length > 1) {
      final Selectable? startSel =
          (currentSelectionStartIndex >= 0 &&
              currentSelectionStartIndex < selectables.length)
          ? selectables[currentSelectionStartIndex]
          : null;
      final Selectable? endSel =
          (currentSelectionEndIndex >= 0 &&
              currentSelectionEndIndex < selectables.length)
          ? selectables[currentSelectionEndIndex]
          : null;
      selectables.sort(compareOrder);
      if (startSel != null) {
        currentSelectionStartIndex = selectables.indexOf(startSel);
      }
      if (endSel != null) {
        currentSelectionEndIndex = selectables.indexOf(endSel);
      }
    }
  }

  @override
  void add(Selectable selectable) {
    _registrationOrder[selectable] = _nextRegistrationOrder++;
    _trackedSelectables.add(selectable);
    super.add(selectable);
  }

  @override
  void remove(Selectable selectable) {
    _trackedSelectables.remove(selectable);
    _registrationOrder.remove(selectable);
    super.remove(selectable);
  }

  @override
  void dispose() {
    _disposed = true;
    _trackedSelectables.clear();
    _registrationOrder.clear();
    super.dispose();
  }

  @override
  Comparator<Selectable> get compareOrder {
    if (!_isSubtreeLayoutReady()) {
      _needsReorderAfterLayout = true;
      return _compareByRegistrationOrder;
    }
    return _compareScreenOrder;
  }

  int _compareByRegistrationOrder(Selectable a, Selectable b) {
    if (identical(a, b)) {
      return 0;
    }
    return (_registrationOrder[a] ?? 0).compareTo(_registrationOrder[b] ?? 0);
  }

  int _compareScreenOrder(Selectable a, Selectable b) {
    if (identical(a, b)) {
      return 0;
    }
    final List<Rect> boxesA = a.boundingBoxes;
    final List<Rect> boxesB = b.boundingBoxes;
    if (boxesA.isEmpty || boxesB.isEmpty) {
      if (boxesA.isEmpty && boxesB.isEmpty) {
        return _compareByRegistrationOrder(a, b);
      }
      return boxesA.isEmpty ? -1 : 1;
    }
    final Rect rectA = MatrixUtils.transformRect(
      a.getTransformTo(null),
      boxesA.first,
    );
    final Rect rectB = MatrixUtils.transformRect(
      b.getTransformTo(null),
      boxesB.first,
    );
    final int order = compareScreenOrderRects(rectA, rectB);
    if (order != 0) {
      return order;
    }
    return _compareByRegistrationOrder(a, b);
  }

  @override
  SelectionGeometry getSelectionGeometry() {
    if (_pendingSelectAll) {
      final MarkdownParagraphHost? p = _paragraph;
      final RenderBox? box = p?.leafBox;
      final Offset endPos = (box != null && box.hasSize)
          ? Offset(box.size.width, box.size.height)
          : Offset.zero;
      return SelectionGeometry(
        status: SelectionStatus.uncollapsed,
        hasContent: true,
        startSelectionPoint: const SelectionPoint(
          localPosition: Offset.zero,
          lineHeight: 0.0,
          handleType: TextSelectionHandleType.left,
        ),
        endSelectionPoint: SelectionPoint(
          localPosition: endPos,
          lineHeight: 0.0,
          handleType: TextSelectionHandleType.right,
        ),
      );
    }
    return super.getSelectionGeometry();
  }

  @override
  void ensureChildUpdated(Selectable selectable) {
    if (!_isSubtreeLayoutReady()) {
      _needsSyncAfterLayout = true;
      return;
    }
    super.ensureChildUpdated(selectable);
  }

  @override
  SelectionResult dispatchSelectionEventToChild(
    Selectable selectable,
    SelectionEvent event,
  ) {
    if (event is! ClearSelectionEvent && !_isSubtreeLayoutReady()) {
      _needsSyncAfterLayout = true;
      if (event is DirectionallyExtendSelectionEvent ||
          event is GranularlyExtendSelectionEvent) {
        return SelectionResult.end;
      }
      return SelectionResult.none;
    }
    return super.dispatchSelectionEventToChild(selectable, event);
  }

  @override
  SelectionResult dispatchSelectionEvent(SelectionEvent event) {
    if (event is ClearSelectionEvent) {
      _pendingSelectAll = false;
      _needsSyncAfterLayout = false;
      return super.dispatchSelectionEvent(event);
    }
    if (!_isSubtreeLayoutReady()) {
      switch (event.type) {
        case SelectionEventType.clear:
          _pendingSelectAll = false;
          _needsSyncAfterLayout = false;
          return super.dispatchSelectionEvent(event);
        case SelectionEventType.selectAll:
          _pendingSelectAll = true;
          if (_paragraph?.isLayoutClean ?? false) {
            _schedulePostFrameFlush();
          }
          layoutDidChange();
          return SelectionResult.none;
        case SelectionEventType.directionallyExtendSelection:
          final DirectionallyExtendSelectionEvent dirEvent =
              event as DirectionallyExtendSelectionEvent;
          return switch (dirEvent.direction) {
            SelectionExtendDirection.previousLine => SelectionResult.previous,
            SelectionExtendDirection.nextLine => SelectionResult.next,
            SelectionExtendDirection.forward ||
            SelectionExtendDirection.backward => SelectionResult.end,
          };
        case SelectionEventType.granularlyExtendSelection:
          return SelectionResult.end;
        case SelectionEventType.startEdgeUpdate:
        case SelectionEventType.endEdgeUpdate:
          final SelectionEdgeUpdateEvent edgeEvent =
              event as SelectionEdgeUpdateEvent;
          _pendingSelectAll = false;
          _needsSyncAfterLayout = true;
          updateLastSelectionEdgeLocation(
            globalSelectionEdgeLocation: edgeEvent.globalPosition,
            forEnd: edgeEvent.type == SelectionEventType.endEdgeUpdate,
          );
          _recordEdge(
            edgeEvent.globalPosition,
            forEnd: edgeEvent.type == SelectionEventType.endEdgeUpdate,
          );
          if (_paragraph?.isLayoutClean ?? false) {
            _schedulePostFrameFlush();
          }
          layoutDidChange();
          return SelectionResult.none;
        case SelectionEventType.selectWord:
        case SelectionEventType.selectParagraph:
          _pendingSelectAll = false;
          _needsSyncAfterLayout = true;
          if (_paragraph?.isLayoutClean ?? false) {
            _schedulePostFrameFlush();
          }
          return SelectionResult.none;
      }
    }
    _pendingSelectAll = false;
    _resortIfNeeded();
    final SelectionGeometry prevValue = value;
    final SelectionResult result = super.dispatchSelectionEvent(event);
    final SelectionGeometry nextValue = value;
    final bool valueChanged = nextValue != prevValue;
    // A word or paragraph selection that moves the selection leaves it to
    // what the selectables hold; one that leaves it as it was keeps the
    // recorded edges.
    if (valueChanged &&
        (event is SelectWordSelectionEvent ||
            event is SelectParagraphSelectionEvent && !event.absorb)) {
      _forgetEdges();
    }
    if (valueChanged ||
        (event is SelectionEdgeUpdateEvent && nextValue.hasSelection)) {
      final RenderBox? host = _paragraph?.leafBox;
      if (host != null &&
          revealSelectionEdgeInHorizontalOverflow(host, event, nextValue)) {
        layoutDidChange();
      }
    }
    return result;
  }

  @override
  void didChangeSelectables() {
    if (_isSubtreeLayoutReady()) {
      _resortIfNeeded();
      _resolvePendingEdges();
      if (_pendingSelectAll) {
        _pendingSelectAll = false;
        if (selectables.isNotEmpty) {
          super.handleSelectAll(const SelectAllSelectionEvent());
          _recordWholeParagraph();
        }
      }
    }
    super.didChangeSelectables();
  }

  @override
  SelectionResult handleClearSelection(ClearSelectionEvent event) {
    _pendingSelectAll = false;
    _needsSyncAfterLayout = false;
    _forgetEdges();
    return super.handleClearSelection(event);
  }

  @override
  SelectionResult handleSelectAll(SelectAllSelectionEvent event) {
    if (!_isSubtreeLayoutReady()) {
      _pendingSelectAll = true;
      if (_paragraph?.isLayoutClean ?? false) {
        _schedulePostFrameFlush();
      }
      layoutDidChange();
      return SelectionResult.none;
    }
    _pendingSelectAll = false;
    if (selectables.isEmpty) {
      return SelectionResult.none;
    }
    _resortIfNeeded();
    final SelectionResult result = super.handleSelectAll(event);
    _recordWholeParagraph();
    return result;
  }

  @override
  SelectionResult handleSelectWord(SelectWordSelectionEvent event) {
    if (!_isSubtreeLayoutReady() || selectables.isEmpty) {
      return SelectionResult.none;
    }
    _pendingSelectAll = false;
    _resortIfNeeded();
    return super.handleSelectWord(event);
  }

  @override
  SelectionResult handleSelectParagraph(SelectParagraphSelectionEvent event) {
    if (!_isSubtreeLayoutReady() || selectables.isEmpty) {
      return SelectionResult.none;
    }
    _pendingSelectAll = false;
    _resortIfNeeded();
    final SelectionResult result = _handleSelectParagraph(event);
    super.didReceiveSelectionBoundaryEvents();
    if (event.absorb) {
      _recordWholeParagraph();
    }
    return result;
  }

  @override
  SelectionResult handleGranularlyExtendSelection(
    GranularlyExtendSelectionEvent event,
  ) {
    _forgetEdges(forEnd: event.isEnd);
    return super.handleGranularlyExtendSelection(event);
  }

  @override
  SelectionResult handleDirectionallyExtendSelection(
    DirectionallyExtendSelectionEvent event,
  ) {
    _forgetEdges(forEnd: event.isEnd);
    return super.handleDirectionallyExtendSelection(event);
  }

  SelectionResult _handleSelectParagraph(SelectParagraphSelectionEvent event) {
    final MarkdownParagraphHost? p = _paragraph;
    if (p == null || selectables.isEmpty) {
      return SelectionResult.none;
    }
    if (event.absorb) {
      for (int index = 0; index < selectables.length; index += 1) {
        dispatchSelectionEventToChild(selectables[index], event);
      }
      currentSelectionStartIndex = 0;
      currentSelectionEndIndex = selectables.length - 1;
      return SelectionResult.next;
    }

    for (int index = 0; index < selectables.length; index += 1) {
      final bool selectableIsPlaceholder = !p.selectableBelongsToParagraph(
        selectables[index],
      );
      if (selectableIsPlaceholder &&
          selectables[index].boundingBoxes.isNotEmpty) {
        for (final Rect rect in selectables[index].boundingBoxes) {
          final Rect globalRect = MatrixUtils.transformRect(
            selectables[index].getTransformTo(null),
            rect,
          );
          if (globalRect.contains(event.globalPosition)) {
            currentSelectionStartIndex = currentSelectionEndIndex = index;
            return dispatchSelectionEventToChild(selectables[index], event);
          }
        }
      }
    }

    SelectionResult? lastSelectionResult;
    bool foundStart = false;
    int? lastNextIndex;
    for (int index = 0; index < selectables.length; index += 1) {
      if (!p.selectableBelongsToParagraph(selectables[index])) {
        if (foundStart) {
          final SelectionEvent synthesizedEvent = SelectParagraphSelectionEvent(
            globalPosition: event.globalPosition,
            absorb: true,
          );
          final SelectionResult result = dispatchSelectionEventToChild(
            selectables[index],
            synthesizedEvent,
          );
          if (selectables.length - 1 == index) {
            currentSelectionEndIndex = index;
            _flushInactiveSelections();
            return result;
          }
        }
        continue;
      }
      final SelectionGeometry existingGeometry = selectables[index].value;
      lastSelectionResult = dispatchSelectionEventToChild(
        selectables[index],
        event,
      );
      if (index == selectables.length - 1 &&
          lastSelectionResult == SelectionResult.next) {
        if (foundStart) {
          currentSelectionEndIndex = index;
        } else {
          currentSelectionStartIndex = currentSelectionEndIndex = index;
        }
        return SelectionResult.next;
      }
      if (lastSelectionResult == SelectionResult.next) {
        if (selectables[index].value == existingGeometry && !foundStart) {
          lastNextIndex = index;
        }
        if (selectables[index].value != existingGeometry && !foundStart) {
          final List<Rect> boxes = selectables[index].boundingBoxes;
          final List<Rect> selRects = selectables[index].value.selectionRects;
          final bool selectionAtStartOfSelectable =
              boxes.isNotEmpty &&
              selRects.isNotEmpty &&
              boxes[0].overlaps(selRects[0]);
          final int startIndex;
          if (lastNextIndex != null && selectionAtStartOfSelectable) {
            startIndex = lastNextIndex + 1;
          } else {
            startIndex = lastNextIndex == null && selectionAtStartOfSelectable
                ? 0
                : index;
          }
          for (int i = startIndex; i < index; i += 1) {
            final SelectionEvent synthesizedEvent =
                SelectParagraphSelectionEvent(
                  globalPosition: event.globalPosition,
                  absorb: true,
                );
            dispatchSelectionEventToChild(selectables[i], synthesizedEvent);
          }
          currentSelectionStartIndex = startIndex;
          foundStart = true;
        }
        continue;
      }
      if (index == 0 && lastSelectionResult == SelectionResult.previous) {
        return SelectionResult.previous;
      }
      if (selectables[index].value != existingGeometry) {
        if (!foundStart && lastNextIndex == null) {
          currentSelectionStartIndex = 0;
          for (int i = 0; i < index; i += 1) {
            final SelectionEvent synthesizedEvent =
                SelectParagraphSelectionEvent(
                  globalPosition: event.globalPosition,
                  absorb: true,
                );
            dispatchSelectionEventToChild(selectables[i], synthesizedEvent);
          }
        }
        currentSelectionEndIndex = index;
        _flushInactiveSelections();
      }
      return SelectionResult.end;
    }
    return lastSelectionResult ?? SelectionResult.end;
  }

  SelectionResult _adjustSelection(
    SelectionEdgeUpdateEvent event, {
    required bool isEnd,
  }) {
    if (selectables.isEmpty) {
      return SelectionResult.none;
    }
    SelectionResult? finalResult;
    final bool isCurrentEdgeWithinViewport = isEnd
        ? value.endSelectionPoint != null
        : value.startSelectionPoint != null;
    final bool isOppositeEdgeWithinViewport = isEnd
        ? value.startSelectionPoint != null
        : value.endSelectionPoint != null;
    int newIndex = switch ((
      isEnd,
      isCurrentEdgeWithinViewport,
      isOppositeEdgeWithinViewport,
    )) {
      (true, true, true) => currentSelectionEndIndex,
      (true, true, false) => currentSelectionEndIndex,
      (true, false, true) => currentSelectionStartIndex,
      (true, false, false) => 0,
      (false, true, true) => currentSelectionStartIndex,
      (false, true, false) => currentSelectionStartIndex,
      (false, false, true) => currentSelectionEndIndex,
      (false, false, false) => 0,
    }.clamp(0, selectables.length - 1);
    bool? forward;
    late SelectionResult currentSelectableResult;
    while (newIndex < selectables.length &&
        newIndex >= 0 &&
        finalResult == null) {
      currentSelectableResult = dispatchSelectionEventToChild(
        selectables[newIndex],
        event,
      );
      switch (currentSelectableResult) {
        case SelectionResult.end:
        case SelectionResult.pending:
        case SelectionResult.none:
          finalResult = currentSelectableResult;
        case SelectionResult.next:
          if (forward == false) {
            newIndex += 1;
            finalResult = SelectionResult.end;
          } else if (newIndex == selectables.length - 1) {
            finalResult = currentSelectableResult;
          } else {
            forward = true;
            newIndex += 1;
          }
        case SelectionResult.previous:
          if (forward ?? false) {
            newIndex -= 1;
            finalResult = SelectionResult.end;
          } else if (newIndex == 0) {
            finalResult = currentSelectableResult;
          } else {
            forward = false;
            newIndex -= 1;
          }
      }
    }
    if (isEnd) {
      final bool forwardSelection =
          currentSelectionEndIndex >= currentSelectionStartIndex;
      if (forward != null &&
          ((!forwardSelection &&
                  forward &&
                  newIndex >= currentSelectionStartIndex) ||
              (forwardSelection &&
                  !forward &&
                  newIndex <= currentSelectionStartIndex))) {
        currentSelectionStartIndex = currentSelectionEndIndex;
      }
      currentSelectionEndIndex = newIndex;
    } else {
      final bool forwardSelection =
          currentSelectionEndIndex >= currentSelectionStartIndex;
      if (forward != null &&
          ((!forwardSelection &&
                  !forward &&
                  newIndex <= currentSelectionEndIndex) ||
              (forwardSelection &&
                  forward &&
                  newIndex >= currentSelectionEndIndex))) {
        currentSelectionEndIndex = currentSelectionStartIndex;
      }
      currentSelectionStartIndex = newIndex;
    }
    _flushInactiveSelections();
    return finalResult ?? SelectionResult.none;
  }

  SelectedContentRange? _calculateLocalRange(
    List<_SafeSelectionInfo> selections, {
    required bool layoutReady,
  }) {
    if (currentSelectionStartIndex == -1 ||
        currentSelectionEndIndex == -1 ||
        currentSelectionStartIndex >= selectables.length ||
        currentSelectionEndIndex >= selectables.length) {
      return null;
    }
    int startOffset = 0;
    int endOffset = 0;
    bool foundStart = false;
    bool forwardSelection =
        currentSelectionEndIndex >= currentSelectionStartIndex;
    if (currentSelectionEndIndex == currentSelectionStartIndex) {
      final SelectedContentRange? rangeAtSelectableInSelection =
          selectables[currentSelectionStartIndex].getSelection();
      if (rangeAtSelectableInSelection == null) {
        return null;
      }
      forwardSelection =
          rangeAtSelectableInSelection.endOffset >=
          rangeAtSelectableInSelection.startOffset;
    }
    final MarkdownParagraphHost? p = layoutReady ? _paragraph : null;
    for (int index = 0; index < selections.length; index++) {
      final _SafeSelectionInfo selection = selections[index];
      if (selection.range == null) {
        if (foundStart) {
          return SelectedContentRange(
            startOffset: forwardSelection ? startOffset : endOffset,
            endOffset: forwardSelection ? endOffset : startOffset,
          );
        }
        startOffset += selection.contentLength;
        endOffset = startOffset;
        continue;
      }
      final int selectionStartNormalized = math.min(
        selection.range!.startOffset,
        selection.range!.endOffset,
      );
      final int selectionEndNormalized = math.max(
        selection.range!.startOffset,
        selection.range!.endOffset,
      );
      if (!foundStart) {
        final bool shouldConsiderContentStart =
            p != null &&
            index > 0 &&
            p.selectableBelongsToParagraph(selectables[index]) &&
            selectables[index].boundingBoxes.isNotEmpty;
        startOffset +=
            (selectionStartNormalized -
                    (shouldConsiderContentStart
                        ? p
                              .getPositionForOffset(
                                selectables[index]
                                    .boundingBoxes
                                    .first
                                    .centerLeft,
                              )
                              .offset
                        : 0))
                .abs();
        endOffset =
            startOffset +
            (selectionEndNormalized - selectionStartNormalized).abs();
        foundStart = true;
      } else {
        endOffset += (selectionEndNormalized - selectionStartNormalized).abs();
      }
    }
    if (!foundStart) {
      return null;
    }
    return SelectedContentRange(
      startOffset: forwardSelection ? startOffset : endOffset,
      endOffset: forwardSelection ? endOffset : startOffset,
    );
  }

  @override
  SelectedContentRange? getSelection() {
    if (_pendingSelectAll) {
      final int len = contentLength > 0
          ? contentLength
          : (_paragraph?.textLayout.textLength ?? 0);
      return SelectedContentRange(startOffset: 0, endOffset: len);
    }
    if (currentSelectionStartIndex == -1 ||
        currentSelectionEndIndex == -1 ||
        selectables.isEmpty) {
      return null;
    }
    final bool ready = _isSubtreeLayoutReady();
    if (ready) {
      _resortIfNeeded();
    }
    final List<_SafeSelectionInfo> selections = <_SafeSelectionInfo>[
      for (final Selectable selectable in selectables)
        (
          contentLength: selectable.contentLength,
          range: selectable.getSelection(),
        ),
    ];
    return _calculateLocalRange(selections, layoutReady: ready);
  }

  /// The copy of the selection, composed by [_composeCopy] for a Select All
  /// held until layout and for every other selection alike.
  @override
  SelectedContent? getSelectedContent() {
    final bool all = _pendingSelectAll;
    if (!all && _isSubtreeLayoutReady()) {
      _resortIfNeeded();
    }
    final String? text = _composeCopy(all: all);
    return text == null || (all && text.isEmpty)
        ? null
        : SelectedContent(plainText: text);
  }

  /// The selection in the paragraph's content offsets (offsets in its
  /// [MarkdownTextLeaf.leafText]) as `(start, end)` with `start < end`, or
  /// `null` when nothing in the paragraph is selected.
  ///
  /// An end inside one of the paragraph's own text runs is the content offset
  /// of the layout offset it selects, so no inserted code unit is counted. An
  /// end inside a selectable that an inline widget draws is that widget's
  /// placeholder: its content offset for the start, and one past it for the
  /// end. A selectable an inline widget draws whose selection is collapsed,
  /// as when a drag starts at the end of its text, selects none of the widget
  /// and gives no end. The range reaches over each U+FFFC the author typed
  /// that the selection holds ([_typedObjectCharactersHeld]). A Select All
  /// held until layout is `(0, leafText.length)`.
  ///
  /// Rendered copy over a paragraph with inline widgets and the find paint's
  /// selected ranges read the paragraph's selection in this range.
  (int, int)? selectedBaseRange() {
    final MarkdownParagraphHost? paragraph = _paragraph;
    if (paragraph == null) {
      return null;
    }
    if (_pendingSelectAll) {
      return (0, paragraph.leafText.length);
    }
    List<int>? placeholderOffsets;
    Map<RenderObject, int>? children;
    final List<(int, int)> covered = <(int, int)>[];
    int? start;
    int? end;
    for (final Selectable s in selectables) {
      final SelectedContentRange? range = s.getSelection();
      if (range == null) {
        continue;
      }
      final int lo = math.min(range.startOffset, range.endOffset);
      final int hi = math.max(range.startOffset, range.endOffset);
      final int from;
      final int to;
      if (paragraph.selectableBelongsToParagraph(s)) {
        from = contentOffsetOf(paragraph.tables, lo);
        to = contentOffsetOf(paragraph.tables, hi);
      } else {
        if (lo == hi) {
          continue;
        }
        children ??= _placeholderChildren(paragraph);
        placeholderOffsets ??= paragraph.leafPlaceholders;
        final int? placeholder = _placeholderOf(paragraph, s, children);
        if (placeholder == null || placeholder >= placeholderOffsets.length) {
          continue;
        }
        final int at = placeholderOffsets[placeholder];
        from = at;
        to = at + 1;
      }
      if (from < to) {
        covered.add((from, to));
      }
      start = start == null ? from : math.min(start, from);
      end = end == null ? to : math.max(end, to);
    }
    final List<int> typed = _typedObjectCharactersHeld(paragraph, covered);
    if (typed.isNotEmpty) {
      start = start == null ? typed.first : math.min(start, typed.first);
      end = end == null ? typed.last + 1 : math.max(end, typed.last + 1);
    }
    return start == null || end == null || start >= end ? null : (start, end);
  }

  /// The content offset of the selection's start edge and of its end edge
  /// in the paragraph, where the last edge update or Select All put them, or
  /// `null` for an edge a word, paragraph or keyboard selection put, whose
  /// selection the paragraph's selectables hold exactly.
  int? _startEdge;
  int? _endEdge;

  /// The global position of an edge update that arrived while the paragraph
  /// waited for layout, which [_resolvePendingEdges] places after layout.
  Offset? _pendingStartEdge;
  Offset? _pendingEndEdge;

  /// Records where the edge at [globalPosition] falls in the paragraph's
  /// content text, as an edge update moves it.
  ///
  /// A position before the paragraph's text is its start and one after it
  /// is its end, so a selection that runs on from another block holds the
  /// paragraph's first or last code unit.
  void _recordEdge(Offset globalPosition, {required bool forEnd}) {
    final int? at = _contentOffsetAtEdge(globalPosition);
    final Offset? pending = at == null ? globalPosition : null;
    if (forEnd) {
      _endEdge = at;
      _pendingEndEdge = pending;
    } else {
      _startEdge = at;
      _pendingStartEdge = pending;
    }
  }

  /// Places the edges recorded while the paragraph waited for layout.
  void _resolvePendingEdges() {
    final Offset? start = _pendingStartEdge;
    final Offset? end = _pendingEndEdge;
    if (start != null) {
      _recordEdge(start, forEnd: false);
    }
    if (end != null) {
      _recordEdge(end, forEnd: true);
    }
  }

  /// Forgets the edge [forEnd] names, or both edges when it is `null`.
  void _forgetEdges({bool? forEnd}) {
    if (forEnd != true) {
      _startEdge = null;
      _pendingStartEdge = null;
    }
    if (forEnd != false) {
      _endEdge = null;
      _pendingEndEdge = null;
    }
  }

  /// Records a selection of the whole paragraph.
  void _recordWholeParagraph() {
    _forgetEdges();
    final MarkdownParagraphHost? paragraph = _paragraph;
    if (paragraph != null) {
      _startEdge = 0;
      _endEdge = paragraph.leafText.length;
    }
  }

  /// The content offset in the paragraph's text that a selection edge at
  /// [globalPosition] selects, or `null` before the paragraph's layout.
  int? _contentOffsetAtEdge(Offset globalPosition) {
    final MarkdownParagraphHost? paragraph = _paragraph;
    if (paragraph == null || !paragraph.isLayoutClean) {
      return null;
    }
    final RenderBox box = paragraph.leafBox;
    final Matrix4? toLocal = Matrix4.tryInvert(box.getTransformTo(null));
    if (toLocal == null) {
      return null;
    }
    final Offset at = SelectionUtils.adjustDragOffset(
      Offset.zero & box.size,
      MatrixUtils.transformPoint(toLocal, globalPosition),
      direction: paragraph.textDirection,
    );
    return contentOffsetOf(
      paragraph.tables,
      paragraph.getPositionForOffset(at).offset,
    );
  }

  /// The content offsets, ascending, of the U+FFFC code units the author
  /// typed that the selection holds in [paragraph]'s text.
  ///
  /// The paragraph's selectable runs end at every U+FFFC of its text, one the
  /// author typed included, so no run selects that character: the selection
  /// holds one when it lies within the selection's extent, the hull of
  /// [covered] (the content ranges the paragraph's runs select and the
  /// placeholders whose inline widgets' selectables select something) and of
  /// the recorded edges. Only the parts of the extent that [covered] leaves
  /// out are read.
  List<int> _typedObjectCharactersHeld(
    MarkdownParagraphHost paragraph,
    List<(int, int)> covered, [
    String? content,
  ]) {
    int? lo;
    int? hi;
    for (final (int from, int to) in covered) {
      lo = lo == null ? from : math.min(lo, from);
      hi = hi == null ? to : math.max(hi, to);
    }
    if (_startEdge != null || _endEdge != null) {
      content ??= paragraph.leafText;
      for (final int? edge in <int?>[_startEdge, _endEdge]) {
        if (edge != null) {
          final int at = edge.clamp(0, content.length);
          lo = lo == null ? at : math.min(lo, at);
          hi = hi == null ? at : math.max(hi, at);
        }
      }
    }
    if (lo == null || hi == null || lo >= hi) {
      return const <int>[];
    }
    covered.sort(((int, int) a, (int, int) b) => a.$1.compareTo(b.$1));
    final List<int> out = <int>[];
    List<int>? placeholders;
    void read(int from, int to) {
      for (int i = from; i < to; i++) {
        content ??= paragraph.leafText;
        if (i >= content!.length) {
          return;
        }
        if (content!.codeUnitAt(i) != PlaceholderSpan.placeholderCodeUnit) {
          continue;
        }
        placeholders ??= paragraph.leafPlaceholders;
        if (!placeholders!.contains(i)) {
          out.add(i);
        }
      }
    }

    int at = lo;
    for (final (int from, int to) in covered) {
      if (at >= hi) {
        break;
      }
      if (from > at) {
        read(at, math.min(from, hi));
      }
      at = math.max(at, to);
    }
    if (at < hi) {
      read(at, hi);
    }
    return out;
  }

  /// The copied text of the selection, or of the whole paragraph when [all]
  /// is true, or `null` when nothing in the paragraph is selected.
  ///
  /// The copy reads the paragraph's content text in reading order: each of
  /// the paragraph's own text runs contributes the part of it that is
  /// selected, and each placeholder contributes the copied text of the
  /// selectables its inline widget draws, so neither U+FFFC nor a code unit
  /// the engine inserted is written. Under [all] every own run is whole and
  /// each nested selectable contributes all of its text.
  String? _composeCopy({required bool all}) {
    final MarkdownParagraphHost? paragraph = _paragraph;
    if (paragraph == null) {
      return null;
    }
    final _RichSelection? selection = _collectSelection(paragraph, all: all);
    if (selection == null) {
      return null;
    }
    final String content = selection.content;
    final StringBuffer out = StringBuffer();
    void writeOwn(int from, int to) {
      for (final (int s, int e) in selection.own) {
        final int lo = math.max(from, s);
        final int hi = math.min(to, e);
        if (lo < hi) {
          out.write(content.substring(lo, hi));
        }
      }
    }

    int from = 0;
    for (int i = 0; i < selection.placeholderOffsets.length; i++) {
      final int at = selection.placeholderOffsets[i];
      writeOwn(from, at);
      selection.nested[i]?.forEach(out.write);
      from = at + 1;
    }
    writeOwn(from, content.length);
    selection.unplaced.forEach(out.write);
    return out.toString();
  }

  /// The placeholders of the paragraph, by index in its
  /// [MarkdownTextLeaf.leafPlaceholders], each with the element child that
  /// draws its inline widget and the nested selectables assigned to it in
  /// [selectables] order, or `null` before the paragraph is mounted.
  ///
  /// The assignment is [_placeholderAssignment], the one [_collectSelection]
  /// reads for the paragraph's own copy; a nested selectable no placeholder
  /// holds is in no entry. The element child is `null` when the paragraph's
  /// element children do not number its placeholders.
  List<MarkdownPlaceholderSelectables>? placeholderSelectables() {
    final MarkdownParagraphHost? paragraph = _paragraph;
    final RenderObjectElement? element = _hostElement;
    if (paragraph == null || element == null) {
      return null;
    }
    final int count = paragraph.leafPlaceholders.length;
    final List<Element> children = <Element>[];
    element.visitChildren(children.add);
    final bool numbered = children.length == count;
    final List<MarkdownPlaceholderSelectables> out =
        <MarkdownPlaceholderSelectables>[
          for (int i = 0; i < count; i++)
            (child: numbered ? children[i] : null, selectables: <Selectable>[]),
        ];
    _placeholderAssignment(paragraph).forEach((Selectable s, int placeholder) {
      out[placeholder].selectables.add(s);
    });
    return out;
  }

  /// The placeholder each nested selectable is drawn in, by index in
  /// [paragraph]'s [MarkdownTextLeaf.leafPlaceholders], in [selectables]
  /// order, by the rule [_placeholderOf] states. The paragraph's own
  /// fragments and the nested selectables no placeholder holds are absent.
  Map<Selectable, int> _placeholderAssignment(MarkdownParagraphHost paragraph) {
    final Map<Selectable, int> out = Map<Selectable, int>.identity();
    final int count = paragraph.leafPlaceholders.length;
    Map<RenderObject, int>? children;
    for (final Selectable s in selectables) {
      if (paragraph.selectableBelongsToParagraph(s)) {
        continue;
      }
      children ??= _placeholderChildren(paragraph);
      final int? placeholder = _placeholderOf(paragraph, s, children);
      if (placeholder != null && placeholder < count) {
        out[s] = placeholder;
      }
    }
    return out;
  }

  /// What the selection holds in [paragraph]'s content text, or `null` when
  /// nothing in it is selected. Under [all] every own run and every nested
  /// selectable counts as wholly selected.
  _RichSelection? _collectSelection(
    MarkdownParagraphHost paragraph, {
    required bool all,
  }) {
    final String content = paragraph.leafText;
    final List<int> placeholderOffsets = paragraph.leafPlaceholders;
    final _RichSelection selection = _RichSelection(
      content,
      placeholderOffsets,
    );
    bool selected = false;
    if (all) {
      selection.own.add((0, content.length));
      selected = true;
    }
    final List<(int, int)> covered = <(int, int)>[];
    Map<Selectable, int>? assignment;
    for (final Selectable s in selectables) {
      if (paragraph.selectableBelongsToParagraph(s)) {
        if (all) {
          continue;
        }
        // A fragment of the paragraph reports its selection in layout
        // offsets of the paragraph's whole text, not of its own run.
        final SelectedContentRange? range = s.getSelection();
        if (range == null) {
          continue;
        }
        selected = true;
        final int lo = contentOffsetOf(
          paragraph.tables,
          math.min(range.startOffset, range.endOffset),
        );
        final int hi = contentOffsetOf(
          paragraph.tables,
          math.max(range.startOffset, range.endOffset),
        );
        if (lo < hi) {
          selection.own.add((lo, hi));
          covered.add((lo, hi));
        }
        continue;
      }
      final String? text = all
          ? _wholeTextOf(s)
          : s.getSelectedContent()?.plainText;
      if (text == null) {
        continue;
      }
      selected = true;
      assignment ??= _placeholderAssignment(paragraph);
      final int? placeholder = assignment[s];
      if (placeholder == null) {
        selection.unplaced.add(text);
      } else {
        (selection.nested[placeholder] ??= <String>[]).add(text);
        if (text.isNotEmpty) {
          final int at = placeholderOffsets[placeholder];
          covered.add((at, at + 1));
        }
      }
    }
    if (all) {
      return selection;
    }
    final List<int> typed = _typedObjectCharactersHeld(
      paragraph,
      covered,
      content,
    );
    if (!selected && typed.isEmpty) {
      return null;
    }
    selection.addTypedObjectCharacters(typed);
    return selection;
  }

  /// All the text [selectable] copies when it is wholly selected, for a
  /// Select All held until layout: a nested paragraph host composes its own
  /// whole copy and a fast leaf gives its content text.
  ///
  /// Any other selectable (such as a fragment of a text widget a builder
  /// draws) gives what it has selected. It receives the Select All only when
  /// the hold is released after layout, since selecting it needs its layout,
  /// so a copy taken before then leaves its text out.
  static String? _wholeTextOf(Selectable selectable) {
    final _SafeRichTextSelectionContainerDelegate? rich = _richDelegateOf(
      selectable,
    );
    if (rich != null) {
      return rich._composeCopy(all: true);
    }
    if (selectable is _MarkdownTextSelectable) {
      return selectable._box.leafText;
    }
    return selectable.getSelectedContent()?.plainText;
  }

  /// [paragraph]'s children, each with the index of the placeholder it
  /// draws (the children follow the placeholders in text order).
  static Map<RenderObject, int> _placeholderChildren(
    MarkdownParagraphHost paragraph,
  ) {
    final Map<RenderObject, int> out = Map<RenderObject, int>.identity();
    RenderBox? child = paragraph.firstChild;
    while (child != null) {
      out[child] = out.length;
      child = paragraph.childAfter(child);
    }
    return out;
  }

  /// The index of the placeholder whose inline widget draws [selectable], or
  /// `null` when none does.
  ///
  /// A selectable that is or owns a render object is found by its ancestor
  /// among [paragraph]'s children; any other one (such as a fragment of a
  /// text widget a builder draws) by the child that holds the centre of its
  /// first bounding box.
  static int? _placeholderOf(
    MarkdownParagraphHost paragraph,
    Selectable selectable,
    Map<RenderObject, int> children,
  ) {
    RenderObject? node = switch (selectable) {
      final RenderObject ro => ro,
      final State state =>
        state.mounted ? state.context.findRenderObject() : null,
      _ => markdownTextLeafOf(selectable)?.leafBox,
    };
    if (node != null) {
      while (node != null) {
        final RenderObject? parent = node.parent;
        if (identical(parent, paragraph.leafBox)) {
          return children[node];
        }
        node = parent;
      }
      return null;
    }
    final List<Rect> boxes = selectable.boundingBoxes;
    if (boxes.isEmpty || !paragraph.leafBox.hasSize) {
      return null;
    }
    final Offset at = MatrixUtils.transformPoint(
      selectable.getTransformTo(paragraph.leafBox),
      boxes.first.center,
    );
    for (final MapEntry<RenderObject, int> entry in children.entries) {
      final RenderBox child = entry.key as RenderBox;
      final Offset? offset = (child.parentData as TextParentData?)?.offset;
      if (offset != null &&
          child.hasSize &&
          (offset & child.size).contains(at)) {
        return entry.value;
      }
    }
    return null;
  }

  void _flushInactiveSelections() {
    if (currentSelectionStartIndex == -1 && currentSelectionEndIndex == -1) {
      return;
    }
    if (currentSelectionStartIndex == -1 || currentSelectionEndIndex == -1) {
      final int skipIndex = currentSelectionStartIndex == -1
          ? currentSelectionEndIndex
          : currentSelectionStartIndex;
      for (int i = 0; i < selectables.length; i++) {
        if (i == skipIndex) {
          continue;
        }
        dispatchSelectionEventToChild(
          selectables[i],
          const ClearSelectionEvent(),
        );
      }
      return;
    }
    final int skipStart = math.min(
      currentSelectionStartIndex,
      currentSelectionEndIndex,
    );
    final int skipEnd = math.max(
      currentSelectionStartIndex,
      currentSelectionEndIndex,
    );
    for (int index = 0; index < selectables.length; index += 1) {
      if (index >= skipStart && index <= skipEnd) {
        continue;
      }
      dispatchSelectionEventToChild(
        selectables[index],
        const ClearSelectionEvent(),
      );
    }
  }

  @override
  SelectionResult handleSelectionEdgeUpdate(SelectionEdgeUpdateEvent event) {
    _pendingSelectAll = false;
    _recordEdge(
      event.globalPosition,
      forEnd: event.type == SelectionEventType.endEdgeUpdate,
    );
    if (!_isSubtreeLayoutReady()) {
      _needsSyncAfterLayout = true;
      return SelectionResult.none;
    }
    _resortIfNeeded();
    if (event.granularity != TextGranularity.paragraph) {
      return super.handleSelectionEdgeUpdate(event);
    }
    updateLastSelectionEdgeLocation(
      globalSelectionEdgeLocation: event.globalPosition,
      forEnd: event.type == SelectionEventType.endEdgeUpdate,
    );
    if (event.type == SelectionEventType.endEdgeUpdate) {
      return currentSelectionEndIndex == -1 ||
              currentSelectionEndIndex >= selectables.length
          ? super.handleSelectionEdgeUpdate(event)
          : _adjustSelection(event, isEnd: true);
    }
    return currentSelectionStartIndex == -1 ||
            currentSelectionStartIndex >= selectables.length
        ? super.handleSelectionEdgeUpdate(event)
        : _adjustSelection(event, isEnd: false);
  }
}

/// Paints [chrome]'s background across the box of [size] at [offset] and
/// its start border on the start side for [direction], the parts of the
/// chrome a text leaf paints under its text.
void paintChromeBackground(
  Canvas canvas,
  Offset offset,
  Size size,
  FastTextChrome chrome,
  TextDirection direction,
) {
  final Color? bgColor = chrome.backgroundColor;
  if (bgColor != null) {
    canvas.drawRect(offset & size, Paint()..color = bgColor);
  }
  final Color? barColor = chrome.startBorderColor;
  if (barColor != null && themeDrawsLine(chrome.startBorderWidth)) {
    final double barX = direction == TextDirection.rtl
        ? offset.dx + size.width - chrome.startBorderWidth
        : offset.dx;
    canvas.drawRect(
      Rect.fromLTWH(barX, offset.dy, chrome.startBorderWidth, size.height),
      Paint()..color = barColor,
    );
  }
}

/// Paints [chrome]'s divider along the bottom of the box of [size] at
/// [offset], when it has one.
void paintChromeDivider(
  Canvas canvas,
  Offset offset,
  Size size,
  FastTextChrome chrome,
) {
  final Color? ruleColor = chrome.dividerColor;
  if (ruleColor == null || chrome.dividerThickness <= 0.0) {
    return;
  }
  canvas.drawRect(
    Rect.fromLTWH(
      offset.dx,
      offset.dy + size.height - chrome.dividerThickness,
      size.width,
      chrome.dividerThickness,
    ),
    Paint()..color = ruleColor,
  );
}

/// What the text leaf ([RenderMarkdownParagraph]) draws around its text: top
/// padding, a bottom rule, content padding, a background, a start-edge
/// border, and the width rules.
///
/// Callers pass the chrome their block draws; [none] draws nothing around
/// the text.
@immutable
final class FastTextChrome {
  /// Creates a [FastTextChrome].
  const FastTextChrome({
    this.topPadding = 0.0,
    this.dividerSpacing = 0.0,
    this.dividerThickness = 1.0,
    this.dividerColor,
    this.contentPadding,
    this.backgroundColor,
    this.startBorderColor,
    this.startBorderWidth = 0.0,
    this.expandWidth = false,
    this.minWidth,
    this.maxWidth,
  });

  /// Chrome that draws nothing around the text.
  static const FastTextChrome none = FastTextChrome();

  /// Space above the text (and above [contentPadding]).
  final double topPadding;

  /// Gap between the text and the bottom rule when [dividerColor] is set.
  final double dividerSpacing;

  /// Thickness of the bottom rule when [dividerColor] is set.
  final double dividerThickness;

  /// Colour of the bottom rule; `null` draws no rule.
  final Color? dividerColor;

  /// Padding around the text, inside the background and start border.
  final EdgeInsetsGeometry? contentPadding;

  /// Fill painted behind [contentPadding] and the text.
  final Color? backgroundColor;

  /// Colour of the bar painted inside the leading edge.
  final Color? startBorderColor;

  /// Width of the start-edge bar when [startBorderColor] is set.
  final double startBorderWidth;

  /// Whether the leaf takes the full finite incoming width.
  final bool expandWidth;

  /// Minimum outer width of the leaf.
  final double? minWidth;

  /// Maximum outer width of the leaf.
  final double? maxWidth;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is FastTextChrome &&
          other.topPadding == topPadding &&
          other.dividerSpacing == dividerSpacing &&
          other.dividerThickness == dividerThickness &&
          other.dividerColor == dividerColor &&
          other.contentPadding == contentPadding &&
          other.backgroundColor == backgroundColor &&
          other.startBorderColor == startBorderColor &&
          other.startBorderWidth == startBorderWidth &&
          other.expandWidth == expandWidth &&
          other.minWidth == minWidth &&
          other.maxWidth == maxWidth;

  @override
  int get hashCode => Object.hash(
    topPadding,
    dividerSpacing,
    dividerThickness,
    dividerColor,
    contentPadding,
    backgroundColor,
    startBorderColor,
    startBorderWidth,
    expandWidth,
    minWidth,
    maxWidth,
  );
}

/// The chrome of a heading of [level]: its top padding and, for levels 1 and
/// 2, the bottom rule with its spacing and the theme's border colour.
///
/// Every heading path (the fast leaf, the rich heading and the streaming
/// canvas) reads its top padding and rule from here.
FastTextChrome headingChromeOf(
  int level,
  MarkdownBlockMetrics metrics,
  MarkdownThemeData theme,
) {
  final bool major = level <= 2;
  return FastTextChrome(
    topPadding: major
        ? metrics.majorHeadingTopPadding
        : metrics.minorHeadingTopPadding,
    dividerSpacing: major ? metrics.headingDividerSpacing : 0.0,
    dividerThickness: metrics.headingDividerThickness,
    dividerColor: major ? theme.border : null,
  );
}

/// Chrome-only leaf widget mounted when an inline block draws no text line.
///
/// Lays out and paints [chrome] around zero text width and height, registers
/// no `Selectable`, emits no semantics configuration, and reports a `null`
/// alphabetic baseline directly through [DirectAlphabeticBaselineBox].
final class LinelessMarkdownInlines extends LeafRenderObjectWidget {
  /// Creates a [LinelessMarkdownInlines].
  const LinelessMarkdownInlines({
    super.key,
    this.chrome = FastTextChrome.none,
    required this.textDirection,
  });

  /// Chrome drawn around the empty inline area.
  final FastTextChrome chrome;

  /// Resolved direction used for directional padding and start borders.
  final TextDirection textDirection;

  @override
  RenderLinelessInlines createRenderObject(BuildContext context) =>
      RenderLinelessInlines(chrome: chrome, textDirection: textDirection);

  @override
  void updateRenderObject(
    BuildContext context,
    RenderLinelessInlines renderObject,
  ) {
    renderObject.update(chrome: chrome, textDirection: textDirection);
  }
}

/// Render box backing [LinelessMarkdownInlines].
///
/// Matches [RenderMarkdownParagraph]'s chrome sizing, intrinsics, dry layout,
/// and painting around zero text dimensions without allocating a [TextPainter],
/// registering a `Selectable`, implementing [MarkdownTextLeaf], or emitting a
/// semantics configuration.
///
/// To a flow of floats it is a block that lets them pass, as a paragraph or
/// heading does: it takes its width as without floats, places none, and
/// paints its chrome outside the images of the floats it receives.
final class RenderLinelessInlines extends RenderBox
    implements DirectAlphabeticBaselineBox, MarkdownFlowBox {
  /// Creates a [RenderLinelessInlines].
  RenderLinelessInlines({
    FastTextChrome chrome = FastTextChrome.none,
    required TextDirection textDirection,
  }) : _chrome = chrome,
       _textDirection = textDirection,
       _resolvedContentPadding = _resolveInsets(
         chrome.contentPadding,
         textDirection,
       );

  static EdgeInsets? _resolveInsets(
    EdgeInsetsGeometry? insets,
    TextDirection direction,
  ) {
    if (insets == null) {
      return null;
    }
    return insets is EdgeInsets ? insets : insets.resolve(direction);
  }

  FastTextChrome _chrome;
  TextDirection _textDirection;
  EdgeInsets? _resolvedContentPadding;

  /// Chrome drawn around the empty inline area.
  FastTextChrome get chrome => _chrome;

  /// Effective direction used for padding resolution and start borders.
  TextDirection get textDirection => _textDirection;

  /// Updates [chrome] and [textDirection] in place, scheduling layout or paint
  /// only for properties that changed.
  void update({
    required FastTextChrome chrome,
    required TextDirection textDirection,
  }) {
    bool needsLayout = false;
    bool needsPaint = false;
    final bool directionChanged = _textDirection != textDirection;
    if (directionChanged) {
      _textDirection = textDirection;
      needsLayout = true;
      needsPaint = true;
    }
    final FastTextChrome previous = _chrome;
    if (chrome != previous) {
      _chrome = chrome;
      if (previous.topPadding != chrome.topPadding ||
          previous.dividerSpacing != chrome.dividerSpacing) {
        needsLayout = true;
      }
      final bool hadRule = previous.dividerColor != null;
      final bool hasRule = chrome.dividerColor != null;
      if (previous.dividerThickness != chrome.dividerThickness &&
          (hadRule || hasRule)) {
        needsLayout = true;
      }
      if (previous.dividerColor != chrome.dividerColor) {
        if (hadRule != hasRule) {
          needsLayout = true;
        } else {
          needsPaint = true;
        }
      }
      if (previous.backgroundColor != chrome.backgroundColor ||
          previous.startBorderColor != chrome.startBorderColor ||
          previous.startBorderWidth != chrome.startBorderWidth) {
        needsPaint = true;
      }
      if (previous.expandWidth != chrome.expandWidth ||
          previous.minWidth != chrome.minWidth ||
          previous.maxWidth != chrome.maxWidth) {
        needsLayout = true;
      }
    }
    if (previous.contentPadding != chrome.contentPadding || directionChanged) {
      _resolvedContentPadding = _resolveInsets(
        chrome.contentPadding,
        textDirection,
      );
      needsLayout = true;
    }
    if (needsLayout) {
      markNeedsLayout();
    } else if (needsPaint) {
      markNeedsPaint();
    }
  }

  double get _horizontalPad => _resolvedContentPadding?.horizontal ?? 0.0;

  double get _chromeHeight =>
      _chrome.topPadding +
      (_resolvedContentPadding?.vertical ?? 0.0) +
      (_chrome.dividerColor != null
          ? _chrome.dividerSpacing + _chrome.dividerThickness
          : 0.0);

  double _capIntrinsicWidth(double raw) {
    final double w = _chrome.minWidth != null
        ? math.max(raw, _chrome.minWidth!)
        : raw;
    return _chrome.maxWidth != null ? math.min(w, _chrome.maxWidth!) : w;
  }

  Size _sizeFor(BoxConstraints constraints) {
    final double? cap = _chrome.maxWidth;
    final double cappedMaxW = cap != null
        ? math.min(constraints.maxWidth, cap)
        : constraints.maxWidth;
    final bool fillWidth =
        (_chrome.expandWidth || _chrome.dividerColor != null) &&
        cappedMaxW.isFinite;
    final double contentW = _chrome.minWidth != null
        ? math.max(_chrome.minWidth!, _horizontalPad)
        : _horizontalPad;
    final double rawW = fillWidth
        ? cappedMaxW
        : math.min(cap ?? double.infinity, contentW);
    return Size(
      constraints.constrainWidth(rawW),
      constraints.constrainHeight(_chromeHeight),
    );
  }

  @override
  double computeMinIntrinsicWidth(double height) =>
      _capIntrinsicWidth(_horizontalPad);

  @override
  double computeMaxIntrinsicWidth(double height) =>
      _capIntrinsicWidth(_horizontalPad);

  @override
  double computeMinIntrinsicHeight(double width) => _chromeHeight;

  @override
  double computeMaxIntrinsicHeight(double width) => _chromeHeight;

  @override
  double? get directAlphabeticBaseline => null;

  @override
  double? computeDistanceToActualBaseline(TextBaseline baseline) => null;

  @override
  double? computeDryBaseline(
    covariant BoxConstraints constraints,
    TextBaseline baseline,
  ) => null;

  @override
  Size computeDryLayout(covariant BoxConstraints constraints) =>
      _sizeFor(constraints);

  @override
  void performLayout() {
    size = _sizeFor(constraints);
  }

  @override
  FloatExclusions get placedFloats => FloatExclusions.none;

  @override
  FloatExclusions getDryPlacedFloats(BoxConstraints constraints) =>
      FloatExclusions.none;

  @override
  double get firstLineStartInset => 0.0;

  @override
  void paint(PaintingContext context, Offset offset) {
    final Color? bgColor = _chrome.backgroundColor;
    final Color? barColor = _chrome.startBorderColor;
    final bool drawBar =
        barColor != null && themeDrawsLine(_chrome.startBorderWidth);
    final Color? ruleColor = _chrome.dividerColor;
    final bool drawRule = ruleColor != null && _chrome.dividerThickness > 0.0;
    if (bgColor == null && !drawBar && !drawRule) {
      return;
    }
    final Canvas canvas = context.canvas;
    paintOutsideFloats(
      canvas,
      decorationExclusionsOf(constraints).translate(offset),
      () {
        paintChromeBackground(canvas, offset, size, _chrome, _textDirection);
        if (drawRule) {
          paintChromeDivider(canvas, offset, size, _chrome);
        }
      },
      area: offset & size,
    );
  }
}

/// Fast [Text] subclass bypassing `Text.build`'s per-instance inherited-widget
/// lookups, `MouseRegion`, and `_SelectableTextContainer` wrapper bloat.
///
/// Because this widget extends [Text] and populates [textSpan], widget-test
/// finders such as `find.text(...)` and `tester.widget<Text>(...)` continue to
/// match seamlessly while rendering via either [MarkdownParagraphLeaf] or
/// direct [RichText] with pre-resolved environment values.
final class FastMarkdownText extends Text {
  /// Creates a [FastMarkdownText].
  const FastMarkdownText({
    super.key,
    required InlineSpan span,
    required this.plainText,
    required this.effectiveStyle,
    required this.resolvedTextAlign,
    required this.resolvedTextDirection,
    required this.resolvedTextScaler,
    this.resolvedLocale,
    this.selectionRegistrar,
    super.selectionColor,
    this.selectionMouseCursor,
    this.useLeafRenderBox = true,
    this.chrome = FastTextChrome.none,
    this.findable = true,
    this.selectionToken,
    this.codeTabStops = false,
    this.tables = InlineRunTables.empty,
  }) : super.rich(
         span,
         style: effectiveStyle,
         textAlign: resolvedTextAlign,
         textDirection: resolvedTextDirection,
         textScaler: resolvedTextScaler,
         locale: resolvedLocale,
       );

  /// Flattened plain-text content matching [textSpan].
  final String plainText;

  /// Merged [TextStyle] including ambient `DefaultTextStyle` and `boldText`.
  final TextStyle effectiveStyle;

  /// Resolved horizontal alignment.
  final TextAlign resolvedTextAlign;

  /// Pre-resolved [TextDirection].
  final TextDirection resolvedTextDirection;

  /// Pre-resolved [TextScaler].
  final TextScaler resolvedTextScaler;

  /// Pre-resolved optional [Locale].
  final Locale? resolvedLocale;

  /// Pre-resolved ancestor [SelectionRegistrar], or `null` when non-selectable.
  final SelectionRegistrar? selectionRegistrar;

  /// Optional hover cursor override when selectable.
  final MouseCursor? selectionMouseCursor;

  /// Whether to render via [MarkdownParagraphLeaf] (`true`) or direct
  /// [RichText] (`false`, used when spans contain tap recognizers).
  final bool useLeafRenderBox;

  /// What [MarkdownParagraphLeaf] draws around the text; the direct
  /// [RichText] form ([useLeafRenderBox] `false`) draws none.
  final FastTextChrome chrome;

  /// Whether the text is block content that find highlights apply to, as
  /// opposed to chrome such as a list marker or a code-block badge.
  final bool findable;

  /// See [RenderMarkdownParagraph.selectionToken].
  final Object? selectionToken;

  /// Whether the text is code text that `applyMarkdownCodeTabStops` has
  /// spaced, which the leaf lays out wide enough for each line that starts
  /// with a letter-spaced character, such as a tab (see
  /// [RenderMarkdownParagraph.codeTabStops]). The caller applies the tab
  /// stops to the span.
  final bool codeTabStops;

  /// Per-paragraph shifted-run and inline-control tables.
  final InlineRunTables tables;

  @override
  Widget build(BuildContext context) {
    final InlineSpan activeSpan = textSpan!;
    if (!useLeafRenderBox) {
      final SelectionRegistrar? activeRegistrar = selectionRegistrar != null
          ? SelectionContainer.maybeOf(context)
          : null;
      if (activeRegistrar == null) {
        return _SafeRichText(
          text: activeSpan,
          textAlign: resolvedTextAlign,
          textDirection: resolvedTextDirection,
          textScaler: resolvedTextScaler,
          locale: resolvedLocale,
          selectionRegistrar: null,
          selectionColor: selectionColor,
          codeTabStops: codeTabStops,
          tables: tables,
        );
      }
      final TextSpan selectableSpan = activeSpan is TextSpan
          ? activeSpan
          : TextSpan(children: <InlineSpan>[activeSpan]);
      final Color resolvedSelectionColor =
          selectionColor ??
          DefaultSelectionStyle.of(context).selectionColor ??
          DefaultSelectionStyle.defaultColor;
      return MouseRegion(
        cursor:
            selectionMouseCursor ??
            DefaultSelectionStyle.of(context).mouseCursor ??
            SystemMouseCursors.text,
        child: _SafeSelectableTextContainer(
          buildHost: (_SafeRichTextSelectionContainerDelegate delegate) =>
              _SafeRichText(
                selectionHost: delegate,
                selectionRegistrar: delegate,
                onDidLayout: delegate._handleParagraphDidLayout,
                textAlign: resolvedTextAlign,
                textDirection: resolvedTextDirection,
                locale: resolvedLocale,
                textScaler: resolvedTextScaler,
                selectionColor: resolvedSelectionColor,
                codeTabStops: codeTabStops,
                tables: tables,
                text: selectableSpan,
              ),
        ),
      );
    }
    return MarkdownParagraphLeaf(
      text: activeSpan,
      plainText: plainText,
      textAlign: resolvedTextAlign,
      textDirection: resolvedTextDirection,
      textScaler: resolvedTextScaler,
      locale: resolvedLocale,
      registrar: selectionRegistrar,
      selectionColor: selectionColor,
      selectionMouseCursor: selectionMouseCursor,
      chrome: chrome,
      findable: findable,
      selectionToken: selectionToken,
      codeTabStops: codeTabStops,
      tables: tables,
    );
  }
}

/// Lean [LeafRenderObjectWidget] rendering a span tree without child widgets,
/// updating its underlying [TextPainter] in place across streaming tokens.
final class MarkdownParagraphLeaf extends LeafRenderObjectWidget {
  /// Creates a [MarkdownParagraphLeaf].
  const MarkdownParagraphLeaf({
    super.key,
    required this.text,
    required this.plainText,
    required this.textAlign,
    required this.textDirection,
    required this.textScaler,
    this.locale,
    this.registrar,
    this.selectionColor,
    this.selectionMouseCursor,
    this.chrome = FastTextChrome.none,
    this.findable = true,
    this.selectionToken,
    this.codeTabStops = false,
    this.tables = InlineRunTables.empty,
  });

  /// Span tree painted by this leaf.
  final InlineSpan text;

  /// Plain text corresponding to [text].
  final String plainText;

  /// Horizontal text alignment.
  final TextAlign textAlign;

  /// Text direction.
  final TextDirection textDirection;

  /// Text scale factor.
  final TextScaler textScaler;

  /// Optional locale.
  final Locale? locale;

  /// Selection registrar when inside a selection container.
  final SelectionRegistrar? registrar;

  /// Selection highlight fill color.
  final Color? selectionColor;

  /// Optional hover cursor override when selectable.
  final MouseCursor? selectionMouseCursor;

  /// What the leaf draws around the text.
  final FastTextChrome chrome;

  /// Whether the text is block content that find highlights apply to.
  final bool findable;

  /// See [RenderMarkdownParagraph.selectionToken].
  final Object? selectionToken;

  /// See [RenderMarkdownParagraph.codeTabStops].
  final bool codeTabStops;

  /// See [RenderMarkdownParagraph.tables].
  final InlineRunTables tables;

  @override
  LeafRenderObjectElement createElement() =>
      _MarkdownParagraphLeafElement(this);

  @override
  RenderMarkdownParagraph createRenderObject(BuildContext context) {
    return RenderMarkdownParagraph(
      text: text,
      plainText: plainText,
      textAlign: textAlign,
      textDirection: textDirection,
      textScaler: textScaler,
      locale: locale,
      registrar: registrar,
      selectionColor: selectionColor,
      selectionMouseCursor: selectionMouseCursor,
      chrome: chrome,
      isContentLeaf: findable,
      codeTabStops: codeTabStops,
      tables: tables,
    )..selectionToken = selectionToken;
  }

  @override
  void updateRenderObject(
    BuildContext context,
    RenderMarkdownParagraph renderObject,
  ) {
    renderObject
      ..updateContent(
        text: text,
        plainText: plainText,
        textAlign: textAlign,
        textDirection: textDirection,
        textScaler: textScaler,
        locale: locale,
        chrome: chrome,
      )
      ..selectionColor = selectionColor
      ..selectionMouseCursor = selectionMouseCursor
      ..registrar = registrar
      ..isContentLeaf = findable
      ..selectionToken = selectionToken
      ..codeTabStops = codeTabStops
      ..tables = tables;
  }
}

/// Element of a [MarkdownParagraphLeaf] that keeps its sliver item alive while
/// the leaf holds a selection.
///
/// A [KeepAliveHandle] exists only between the moment the leaf's selection
/// becomes non-empty and the moment it is cleared, so an unselected leaf
/// allocates and notifies nothing.
final class _MarkdownParagraphLeafElement extends LeafRenderObjectElement {
  _MarkdownParagraphLeafElement(MarkdownParagraphLeaf super.widget);

  KeepAliveHandle? _keepAliveHandle;

  @override
  void mount(Element? parent, Object? newSlot) {
    super.mount(parent, newSlot);
    (renderObject as RenderMarkdownParagraph)._attachLeafElement(this);
  }

  @override
  void activate() {
    super.activate();
    (renderObject as RenderMarkdownParagraph)._attachLeafElement(this);
  }

  @override
  void deactivate() {
    _releaseKeepAlive();
    super.deactivate();
  }

  @override
  void unmount() {
    (renderObject as RenderMarkdownParagraph)._detachLeafElement(this);
    _releaseKeepAlive();
    super.unmount();
  }

  void _setKeepAlive(bool active) {
    if (!active) {
      _releaseKeepAlive();
      return;
    }
    if (!mounted || _keepAliveHandle != null) {
      return;
    }
    final KeepAliveHandle handle = _keepAliveHandle = KeepAliveHandle();
    KeepAliveNotification(handle).dispatch(this);
  }

  void _releaseKeepAlive() {
    final KeepAliveHandle? handle = _keepAliveHandle;
    if (handle == null) {
      return;
    }
    _keepAliveHandle = null;
    handle.dispose();
  }
}

/// Custom leaf [RenderBox] backed by a reusable [TextPainter] and persistent
/// [Selectable] integration.
final class RenderMarkdownParagraph extends RenderBox
    implements
        MouseTrackerAnnotation,
        MarkdownTextLeaf,
        MarkdownLayoutReadiness,
        MarkdownFillSource,
        DirectAlphabeticBaselineBox,
        MarkdownLastBaselineBox,
        MarkdownLeastWidthBox {
  /// Creates a [RenderMarkdownParagraph].
  RenderMarkdownParagraph({
    required InlineSpan text,
    required String plainText,
    required TextAlign textAlign,
    required TextDirection textDirection,
    required TextScaler textScaler,
    Locale? locale,
    SelectionRegistrar? registrar,
    Color? selectionColor,
    MouseCursor? selectionMouseCursor,
    FastTextChrome chrome = FastTextChrome.none,
    this.isContentLeaf = true,
    bool codeTabStops = false,
    this._tables = InlineRunTables.empty,
    // ignore: prefer_initializing_formals
  }) : _plainText = plainText,
       _contentSpan = text,
       _registrar = registrar,
       // ignore: prefer_initializing_formals
       _selectionColor = selectionColor,
       // ignore: prefer_initializing_formals
       _selectionMouseCursor = selectionMouseCursor,
       // ignore: prefer_initializing_formals
       _chrome = chrome,
       // ignore: prefer_initializing_formals
       _codeTabStops = codeTabStops,
       _resolvedContentPadding = _resolveInsets(
         chrome.contentPadding,
         textDirection,
       ),
       _textPainter = TextPainter(
         text: text,
         textAlign: textAlign,
         textDirection: textDirection,
         textScaler: textScaler,
         locale: locale,
       ) {
    if (registrar != null) {
      _selectable = _MarkdownTextSelectable(this);
    }
  }

  static EdgeInsets? _resolveInsets(
    EdgeInsetsGeometry? insets,
    TextDirection direction,
  ) {
    if (insets == null) {
      return null;
    }
    return insets is EdgeInsets ? insets : insets.resolve(direction);
  }

  final TextPainter _textPainter;

  /// The span the widget gave, which [_textPainter] holds with the code tabs
  /// of [tables] spaced to their stops and any find highlight painted over
  /// it.
  InlineSpan _contentSpan;

  /// The content span with its code tabs spaced by the last code-tab pass,
  /// and the text widths that pass laid it out at; `null` until the pass
  /// runs and after every change to the text layout.
  TextSpan? _spacedText;
  double? _spacedMinWidth;
  double? _spacedMaxWidth;

  /// The painter that answers the intrinsic sizes, the dry layout and the
  /// dry baseline of a paragraph whose code tabs take stops, so those
  /// measurements leave the painter's text and the spacing of its width as
  /// they are.
  TextPainter? _codeTabProbe;
  String _plainText;
  SelectionRegistrar? _registrar;
  Color? _selectionColor;
  MouseCursor? _selectionMouseCursor;
  FastTextChrome _chrome;
  EdgeInsets? _resolvedContentPadding;
  _MarkdownTextSelectable? _selectable;
  _MarkdownParagraphLeafElement? _leafElement;

  /// The span the find highlight is painted over: the content span, or the
  /// spaced text when the run's code tabs take stops.
  InlineSpan? _highlightBase;

  /// The active find highlight: its ranges in layout offsets, the index of
  /// the current match and the paint, which a new spacing of the code tabs
  /// paints again over the new spaced text.
  ({List<(int, int)> ranges, int currentIndex, MarkdownFindPaint paint})?
  _highlightRequest;
  List<(int, int, Color)>? _findParts;

  /// The selection over the find highlight, created at the first paint with
  /// a highlight and a selection.
  MarkdownFindSelection? _findSelection;
  InlineRunTables _tables;
  ShiftedRunGeometry? _shiftedGeometry;
  TextPainterLayout? _textLayout;
  int _layoutVersion = 0;
  int _debugTextLayoutCount = 0;
  int _debugPushLeaderLayersCallCount = 0;

  /// Per-paragraph shifted-run and inline-control tables.
  InlineRunTables get tables => _tables;
  set tables(InlineRunTables value) {
    if (_tables == value) {
      return;
    }
    final bool shiftsChanged = !_tables.sameShifts(value);
    final bool insertedChanged = !_tables.sameInserted(value);
    final bool codeTabsChanged = !_tables.sameCodeTabs(value);
    _tables = value;
    if (shiftsChanged) {
      _shiftedGeometry = null;
      markNeedsPaint();
      _selectable?.didChangeLayout();
    }
    if (insertedChanged) {
      markNeedsSemanticsUpdate();
    }
    if (codeTabsChanged) {
      if (!value.hasCodeTabs) {
        // The painter may hold the spaced text, which no pass replaces.
        _installText(_contentSpan);
      }
      _markTextLayoutChanged();
    }
  }

  /// Lazily created [TextPainterLayout] over this leaf's [TextPainter].
  TextPainterLayout get textLayout => _textLayout ??= TextPainterLayout(
    textPainter: _textPainter,
    minWidth: () => _laidOutMinWidth ?? 0.0,
    maxWidth: () => _laidOutMaxWidth ?? double.infinity,
    codeTabStops: () => _codeTabStops || _tables.hasCodeTabs,
    textLength: () => _plainText.length,
    layoutVersion: () => _layoutVersion,
    ensureLaidOut: () {
      if (hasSize && (!isLayoutClean || _laidOutMinWidth == null)) {
        _layoutFor(constraints.minWidth, constraints.maxWidth);
      }
    },
  );

  ShiftedRunGeometry? _resolveShiftedGeometry() {
    if (_tables.shiftedRuns.isEmpty) {
      return null;
    }
    return _shiftedGeometry ??= ShiftedRunGeometry.compute(
      textLayout,
      _tables.shiftedRuns,
    );
  }

  /// Whether the text is code text with tab stops, which the leaf lays out
  /// wide enough for each line that starts with a letter-spaced character.
  ///
  /// The paragraph layout draws such a line half that character's letter
  /// spacing in from its left edge and leaves that half out of the widths it
  /// reports, and a line aligned to the right or the centre keeps it only
  /// while it fills the width it is laid out at. With this flag the leaf lays
  /// its text out through `layoutCodeTabStopsText`, so its size, its max and
  /// min intrinsic widths and its dry layout hold the farthest glyph of a
  /// line aligned to the left, and a line aligned otherwise that does not
  /// wrap runs from its start edge. Defaults to false.
  bool get codeTabStops => _codeTabStops;
  bool _codeTabStops;
  set codeTabStops(bool value) {
    if (_codeTabStops == value) {
      return;
    }
    _codeTabStops = value;
    _markTextLayoutChanged();
  }

  @override
  bool isContentLeaf;

  @override
  VoidCallback? onHighlightDropped;

  @override
  RenderBox get leafBox => this;

  @override
  bool get hasHighlight => _highlightBase != null;

  /// The span currently painted, including any find highlight.
  InlineSpan get paintedText => _textPainter.text!;

  @override
  String get leafText => contentTextOf(
    _tables,
    _contentSpan.toPlainText(includeSemanticsLabels: false),
  );

  /// The leaf lays its text out with a painter and draws no inline widget.
  @override
  List<int> get leafPlaceholders => const <int>[];

  @override
  void setHighlightRanges(
    List<(int, int)> ranges,
    int currentIndex,
    MarkdownFindPaint paint,
  ) {
    final InlineSpan base = _highlightBase ?? _textPainter.text!;
    final List<(int, int)> layoutRanges = _layoutRangesOf(_tables, ranges);
    final ({InlineSpan span, List<(int, int, Color)> parts}) next =
        highlightInlineSpan(base, layoutRanges, currentIndex, paint);
    if (identical(next.span, base)) {
      clearHighlightRanges();
      return;
    }
    _highlightBase = base;
    _highlightRequest = (
      ranges: layoutRanges,
      currentIndex: currentIndex,
      paint: paint,
    );
    _findParts = next.parts;
    _textPainter.text = next.span;
    _relayoutAfterSpanSwap();
  }

  @override
  void clearHighlightRanges() {
    _highlightRequest = null;
    _findParts = null;
    final InlineSpan? base = _highlightBase;
    if (base == null) {
      return;
    }
    _highlightBase = null;
    _textPainter.text = base;
    _relayoutAfterSpanSwap();
  }

  /// Installs [base] in the painter, with the stored find highlight painted
  /// over it when one is active, and records the parts it paints.
  void _installText(InlineSpan base) {
    final ({
      List<(int, int)> ranges,
      int currentIndex,
      MarkdownFindPaint paint,
    })?
    request = _highlightRequest;
    if (request == null) {
      _textPainter.text = base;
      return;
    }
    final ({InlineSpan span, List<(int, int, Color)> parts}) next =
        highlightInlineSpan(
          base,
          request.ranges,
          request.currentIndex,
          request.paint,
        );
    _highlightBase = base;
    _findParts = next.parts;
    _textPainter.text = next.span;
  }

  /// Reads the glyph colour through the same flip parts, pieces and region
  /// X as [paint], so a selected flipping glyph reports the variant's colour.
  @override
  Color? debugFindTextColorAt(int offset) {
    final int at = layoutOffsetOf(_tables, offset, afterInserted: true);
    final MarkdownFindHighlight? highlight = _findHighlight;
    if (highlight == null || _findPartAt(_findParts, at) == null) {
      return null;
    }
    final List<Rect>? region = _findRegion(highlight);
    if (region == null) {
      return _paintedTextColorAt(_textPainter.text!, at);
    }
    final List<ui.TextBox> glyph = _findDisplayBoxes(at, at + 1);
    final bool own =
        glyph.isNotEmpty &&
        region.any((Rect r) => r.contains(glyph.first.toRect().center));
    return _paintedTextColorAt(
      own
          ? _textPainter.text!
          : _findSelection!.variantSpanFor(highlight, _effectiveSelectionColor),
      at,
    );
  }

  @override
  Color? debugFindFillAt(int offset) => _findPartAt(
    _findParts,
    layoutOffsetOf(_tables, offset, afterInserted: true),
  )?.$3;

  /// The selectable's selection, normalised and mapped to content offsets.
  @override
  List<(int, int)> selectedRanges() {
    final _MarkdownTextSelectable? selectable = _selectable;
    if (selectable == null || !selectable.hasSelection) {
      return const <(int, int)>[];
    }
    final int len = _plainText.length;
    final int a = selectable._start!.clamp(0, len);
    final int b = selectable._end!.clamp(0, len);
    final int lo = contentOffsetOf(_tables, math.min(a, b));
    final int hi = contentOffsetOf(_tables, math.max(a, b));
    return lo < hi ? <(int, int)>[(lo, hi)] : const <(int, int)>[];
  }

  /// The colour this leaf paints its selection with.
  Color get _effectiveSelectionColor =>
      _selectionColor ?? const Color(0x6633B5E5);

  /// The find highlight the painter's text holds, or `null` without one.
  MarkdownFindHighlight? get _findHighlight {
    final ({
      List<(int, int)> ranges,
      int currentIndex,
      MarkdownFindPaint paint,
    })?
    request = _highlightRequest;
    final InlineSpan? base = _highlightBase;
    final List<(int, int, Color)>? parts = _findParts;
    if (request == null || base == null || parts == null || parts.isEmpty) {
      return null;
    }
    return (
      base: base,
      ranges: request.ranges,
      currentIndex: request.currentIndex,
      paint: request.paint,
      parts: parts,
    );
  }

  /// The display boxes of the layout range `[start, end)` at the height of
  /// their lines, shifted runs included.
  List<ui.TextBox> _findDisplayBoxes(int start, int end) {
    final TextSelection range = TextSelection(
      baseOffset: start,
      extentOffset: end,
    );
    return _tables.shiftedRuns.isEmpty
        ? _textPainter.getBoxesForSelection(
            range,
            boxHeightStyle: ui.BoxHeightStyle.max,
          )
        : shiftBoxes(
            textLayout,
            range,
            _tables.shiftedRuns,
            boxHeightStyle: ui.BoxHeightStyle.max,
          );
  }

  /// The selected ranges in layout offsets, with the find highlight [paint]
  /// and the debug colour reader read them through.
  List<(int, int)> _selectedLayoutRanges() =>
      _layoutRangesOf(_tables, selectedRanges());

  /// The region X of the selection over the find highlight [highlight], or
  /// `null` when no flip piece is selected.
  List<Rect>? _findRegion(MarkdownFindHighlight highlight) {
    final List<(int, int)> selected = _selectedLayoutRanges();
    if (selected.isEmpty) {
      return null;
    }
    return (_findSelection ??= MarkdownFindSelection()).regionFor(
      highlight: highlight,
      selectionColor: _effectiveSelectionColor,
      selected: selected,
      layoutVersion: _layoutVersion,
      boxes: _findDisplayBoxes,
    );
  }

  /// What [paint] draws for the selection over the find highlight, or `null`
  /// when no flip piece is selected, which releases the variant.
  MarkdownFindSelectionDraw? _resolveFindSelection() {
    final MarkdownFindHighlight? highlight = _findHighlight;
    final List<(int, int)> selected = highlight == null
        ? const <(int, int)>[]
        : _selectedLayoutRanges();
    if (highlight == null || selected.isEmpty) {
      _findSelection?.discard();
      return null;
    }
    return (_findSelection ??= MarkdownFindSelection()).resolve(
      highlight: highlight,
      selectionColor: _effectiveSelectionColor,
      selected: selected,
      layoutVersion: _layoutVersion,
      layout: textLayout,
      boxes: _findDisplayBoxes,
    );
  }

  /// How many selected find variants this leaf has laid out.
  @override
  @visibleForTesting
  int get debugFindVariantLayouts =>
      _findSelection?.debugFindVariantLayouts ?? 0;

  /// Whether this leaf holds a selected find variant or the mirror painter
  /// that lays one out.
  @override
  @visibleForTesting
  bool get debugHasFindVariant =>
      (_findSelection?.hasVariant ?? false) ||
      (_textLayout?.hasMirrorPainter ?? false);

  /// How many times this leaf has laid out its text.
  @visibleForTesting
  int get debugTextLayoutCount => _debugTextLayoutCount;

  /// The selected find variant this leaf holds, if any.
  @override
  @visibleForTesting
  MarkdownMirroredText? get debugFindVariant => _findSelection?.debugVariant;

  /// The region X, in this leaf's own coordinates, where the selection over
  /// the find highlight draws the leaf's own text layout; `null` when no
  /// flip piece is selected.
  @override
  @visibleForTesting
  List<Rect>? get debugFindRegion {
    final MarkdownFindHighlight? highlight = _findHighlight;
    final Offset pad = Offset(_padLeft, _padTop);
    return highlight == null
        ? null
        : _findRegion(highlight)
              ?.map((Rect r) => r.shift(pad))
              .toList(growable: false);
  }

  /// Lays the painter's text out again after a find highlight was painted
  /// over it or cleared from it, which keeps the spacing of its code tabs.
  /// The intrinsic widths of a run whose code tabs take stops are measured
  /// on the probe from the content span, which a highlight does not change,
  /// so they are kept.
  void _relayoutAfterSpanSwap() {
    _forgetPainterLayout();
    if (_codeTabContent == null) {
      _intrinsicWidths = null;
    }
    markNeedsLayout();
    _selectable?.didUpdateContent();
  }

  @override
  Rect? textRangeRect(int start, int end) {
    if (!attached || !hasSize || end <= start) {
      return null;
    }
    if (!isLayoutClean) {
      _layoutFor(constraints.minWidth, constraints.maxWidth);
    }
    final TextSelection selection = TextSelection(
      baseOffset: layoutOffsetOf(_tables, start, afterInserted: true),
      extentOffset: layoutOffsetOf(_tables, end),
    );
    final List<ui.TextBox> boxes = _tables.shiftedRuns.isEmpty
        ? _textPainter.getBoxesForSelection(selection)
        : shiftBoxes(textLayout, selection, _tables.shiftedRuns);
    return boxes.isEmpty
        ? null
        : boxes.first.toRect().shift(Offset(_padLeft, _padTop));
  }

  void _attachLeafElement(_MarkdownParagraphLeafElement element) {
    _leafElement = element;
    if (_selectable?.hasSelection ?? false) {
      element._setKeepAlive(true);
    }
  }

  void _detachLeafElement(_MarkdownParagraphLeafElement element) {
    if (identical(_leafElement, element)) {
      _leafElement = null;
    }
  }

  double? _laidOutMinWidth;
  double? _laidOutMaxWidth;
  double? _cachedAlphabeticBaseline;
  bool _needsLayoutFlag = true;

  /// The min-content and max-content widths, padding and width caps
  /// included, from one layout at no width limit; `null` until an intrinsic
  /// width is asked for, and cleared by every change that changes the text
  /// layout.
  ({double min, double max})? _intrinsicWidths;

  int _debugUnboundedIntrinsicLayoutCount = 0;

  /// How many times this leaf has laid its text out at no width limit to
  /// answer its intrinsic widths.
  @visibleForTesting
  int get debugUnboundedIntrinsicLayoutCount =>
      _debugUnboundedIntrinsicLayoutCount;

  /// Whether this paragraph is attached, sized, and has clean layout state in
  /// debug, profile, and release builds.
  @override
  bool get isLayoutClean =>
      attached && hasSize && !_needsLayoutFlag && !debugNeedsLayout;

  /// Effective text direction.
  TextDirection get textDirection => _textPainter.textDirection!;

  @override
  void markNeedsLayout() {
    _needsLayoutFlag = true;
    super.markNeedsLayout();
  }

  /// Updates content and styling in place, avoiding `SelectionRegistrar`
  /// remove/add churn when text changes mid-stream.
  void updateContent({
    required InlineSpan text,
    required String plainText,
    required TextAlign textAlign,
    required TextDirection textDirection,
    required TextScaler textScaler,
    required Locale? locale,
    required FastTextChrome chrome,
  }) {
    bool needsLayout = false;
    bool needsPaint = false;
    bool semanticsChanged = false;

    // The incoming span is compared with the content span, not with the
    // painter's text, which may hold the spaced code tabs or a highlight.
    final InlineSpan previousContent = _contentSpan;
    final RenderComparison contentComparison = identical(previousContent, text)
        ? RenderComparison.identical
        : previousContent.compareTo(text);
    bool highlightDropped = false;
    if (contentComparison != RenderComparison.identical) {
      final InlineSpan? previousSpan = _textPainter.text;
      // The painter of a run whose code tabs take stops may hold the spaced
      // text, so a new span is spaced and laid out again.
      final RenderComparison comparison = _tables.hasCodeTabs
          ? RenderComparison.layout
          : identical(previousSpan, previousContent)
          ? contentComparison
          : previousSpan == null
          ? RenderComparison.layout
          : previousSpan.compareTo(text);
      _contentSpan = text;
      if (_highlightBase != null) {
        _highlightBase = null;
        _highlightRequest = null;
        _findParts = null;
        _findSelection?.discard();
        highlightDropped = true;
      }
      switch (comparison) {
        case RenderComparison.identical:
          break;
        case RenderComparison.metadata:
          _textPainter.text = text;
          semanticsChanged = true;
        case RenderComparison.paint:
          _textPainter.text = text;
          needsPaint = true;
          semanticsChanged = true;
        case RenderComparison.layout:
          _textPainter.text = text;
          needsLayout = true;
          semanticsChanged = true;
      }
    }

    if (_plainText != plainText) {
      _plainText = plainText;
      semanticsChanged = true;
    }

    if (_textPainter.textAlign != textAlign) {
      _textPainter.textAlign = textAlign;
      needsLayout = true;
    }
    bool directionChanged = false;
    if (_textPainter.textDirection != textDirection) {
      _textPainter.textDirection = textDirection;
      directionChanged = true;
      needsLayout = true;
      semanticsChanged = true;
    }
    if (_textPainter.textScaler != textScaler) {
      _textPainter.textScaler = textScaler;
      needsLayout = true;
    }
    if (_textPainter.locale != locale) {
      _textPainter.locale = locale;
      needsLayout = true;
    }
    final FastTextChrome previous = _chrome;
    if (chrome != previous) {
      _chrome = chrome;
      if (previous.topPadding != chrome.topPadding ||
          previous.dividerSpacing != chrome.dividerSpacing) {
        needsLayout = true;
      }
      final bool hadRule = previous.dividerColor != null;
      final bool hasRule = chrome.dividerColor != null;
      if (previous.dividerThickness != chrome.dividerThickness && hadRule) {
        needsLayout = true;
      }
      if (previous.dividerColor != chrome.dividerColor) {
        if (hadRule != hasRule) {
          needsLayout = true;
        } else {
          needsPaint = true;
        }
      }
      if (previous.backgroundColor != chrome.backgroundColor ||
          previous.startBorderColor != chrome.startBorderColor ||
          previous.startBorderWidth != chrome.startBorderWidth) {
        needsPaint = true;
      }
      if (previous.expandWidth != chrome.expandWidth ||
          previous.minWidth != chrome.minWidth ||
          previous.maxWidth != chrome.maxWidth) {
        needsLayout = true;
      }
    }
    if (previous.contentPadding != chrome.contentPadding || directionChanged) {
      _resolvedContentPadding = _resolveInsets(
        chrome.contentPadding,
        textDirection,
      );
      needsLayout = true;
    }

    if (needsLayout) {
      _markTextLayoutChanged();
      _selectable?.didUpdateContent();
    } else if (semanticsChanged) {
      _selectable?.didUpdateContent();
    }
    if (!needsLayout && needsPaint) {
      _layoutVersion++;
      markNeedsPaint();
    }
    if (semanticsChanged) {
      markNeedsSemanticsUpdate();
    }
    if (highlightDropped) {
      onHighlightDropped?.call();
    }
  }

  /// Selection highlight color.
  Color? get selectionColor => _selectionColor;
  set selectionColor(Color? value) {
    if (_selectionColor == value) {
      return;
    }
    _selectionColor = value;
    _findSelection?.discard();
    if (_selectable?.hasSelection ?? false) {
      markNeedsPaint();
    }
  }

  /// Optional hover cursor override when selectable.
  MouseCursor? get selectionMouseCursor => _selectionMouseCursor;
  set selectionMouseCursor(MouseCursor? value) {
    if (_selectionMouseCursor == value) {
      return;
    }
    _selectionMouseCursor = value;
    // Trigger a MouseTracker device update if the cursor changes while hovered.
    markNeedsPaint();
  }

  /// The selectable this leaf registers, or `null` when it is not
  /// selectable.
  @visibleForTesting
  Selectable? get debugSelectable => _selectable;

  /// Whether the start touch selection handle `LeaderLayer` is active.
  @visibleForTesting
  bool get debugHasStartHandleLayer =>
      _selectable?._startHandleLayer?.layer != null;

  /// Whether the end touch selection handle `LeaderLayer` is active.
  @visibleForTesting
  bool get debugHasEndHandleLayer =>
      _selectable?._endHandleLayer?.layer != null;

  /// Whether either touch selection handle `LayerHandle` has been allocated.
  @visibleForTesting
  bool get debugHasHandleLayerHandles =>
      _selectable?.hasRetainedHandleLayers ?? false;

  /// Number of `pushLeaderLayers` calls executed by [paint] in debug builds.
  @visibleForTesting
  int get debugPushLeaderLayersCallCount => _debugPushLeaderLayersCallCount;

  Object? _selectionToken;

  /// An opaque value naming the content this leaf shows for selection: a
  /// reading view passes the `contentIdentity` of the block that builds the
  /// leaf, a stream passes none.
  ///
  /// When the token changes, a selection in this leaf is dropped by
  /// registering a fresh selectable, as a remount of the leaf would; while
  /// it stays the same, a content update keeps the selection on the same
  /// offsets, clamped to the new text.
  Object? get selectionToken => _selectionToken;
  set selectionToken(Object? value) {
    if (identical(_selectionToken, value)) {
      return;
    }
    _selectionToken = value;
    if (_selectable?.hasSelection ?? false) {
      _renewSelectable();
    }
  }

  /// Replaces the selectable with a fresh, unselected one registered with the
  /// same registrar, as a remount of this leaf would.
  void _renewSelectable() {
    final SelectionRegistrar? current = _registrar;
    registrar = null;
    registrar = current;
  }

  /// Ancestor selection registrar.
  SelectionRegistrar? get registrar => _registrar;
  set registrar(SelectionRegistrar? value) {
    if (identical(_registrar, value)) {
      return;
    }
    _registrar = value;
    if (value == null) {
      _selectable?.registrar = null;
      _selectable?.dispose();
      _selectable = null;
      markNeedsCompositingBitsUpdate();
    } else {
      final _MarkdownTextSelectable selectable = _selectable ??=
          _MarkdownTextSelectable(this);
      if (attached) {
        selectable.registrar = value;
      }
    }
  }

  @override
  MouseCursor get cursor => _registrar != null
      ? (_selectionMouseCursor ?? SystemMouseCursors.text)
      : MouseCursor.defer;

  @override
  PointerEnterEventListener? get onEnter => null;

  @override
  PointerExitEventListener? get onExit => null;

  @override
  bool get validForMouseTracker => attached;

  @override
  bool get alwaysNeedsCompositing => _selectable?.hasHandleLayers ?? false;

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    PaintingBinding.instance.systemFonts.addListener(_handleSystemFontsChange);
    if (_registrar != null) {
      (_selectable ??= _MarkdownTextSelectable(this)).registrar = _registrar;
    }
  }

  @override
  void detach() {
    PaintingBinding.instance.systemFonts.removeListener(
      _handleSystemFontsChange,
    );
    _selectable?.clearHandleLayers();
    super.detach();
  }

  @override
  void dispose() {
    onHighlightDropped = null;
    _highlightRequest = null;
    _findParts = null;
    _findSelection?.discard();
    _findSelection = null;
    _codeTabProbe?.dispose();
    _codeTabProbe = null;
    _selectable?.dispose();
    _selectable = null;
    _textLayout?.dispose();
    _textLayout = null;
    _shiftedGeometry = null;
    _textPainter.dispose();
    super.dispose();
  }

  void _handleSystemFontsChange() {
    _needsLayoutFlag = true;
    _textPainter.markNeedsLayout();
    _markTextLayoutChanged();
  }

  double get _padLeft => _resolvedContentPadding?.left ?? 0.0;
  double get _padTop =>
      _chrome.topPadding + (_resolvedContentPadding?.top ?? 0.0);
  double get _horizontalPad => _resolvedContentPadding?.horizontal ?? 0.0;
  double get _extraHeight =>
      _padTop +
      (_resolvedContentPadding?.bottom ?? 0.0) +
      (_chrome.dividerColor != null
          ? _chrome.dividerSpacing + _chrome.dividerThickness
          : 0.0);

  /// The widths the text is laid out between for a box laid out between
  /// [minWidth] and [maxWidth], after the chrome's padding and width bounds.
  ({double min, double max}) _textWidthsFor(double minWidth, double maxWidth) {
    final double hPad = _horizontalPad;
    final double? cap = _chrome.maxWidth;
    final double effMinW = cap != null ? math.min(minWidth, cap) : minWidth;
    final double effMaxW = cap != null ? math.min(maxWidth, cap) : maxWidth;
    final double boundedMinW = _chrome.minWidth != null
        ? math.max(effMinW, math.min(_chrome.minWidth!, effMaxW))
        : effMinW;
    final bool fillWidth =
        (_chrome.expandWidth || _chrome.dividerColor != null) &&
        effMaxW.isFinite;
    final double textMaxW = effMaxW.isFinite
        ? math.max(0.0, effMaxW - hPad)
        : double.infinity;
    final double textMinW = fillWidth
        ? textMaxW
        : math.max(0.0, boundedMinW - hPad);
    return (min: textMinW, max: textMaxW);
  }

  /// The content span when the run's code tabs take stops, which the
  /// code-tab pass spaces, else `null`.
  TextSpan? get _codeTabContent {
    final InlineSpan content = _contentSpan;
    return _tables.hasCodeTabs && content is TextSpan ? content : null;
  }

  void _layoutFor(double minWidth, double maxWidth) {
    final ({double min, double max}) textWidths = _textWidthsFor(
      minWidth,
      maxWidth,
    );
    final double textMinW = textWidths.min;
    final double textMaxW = textWidths.max;
    if (_laidOutMinWidth == textMinW && _laidOutMaxWidth == textMaxW) {
      return;
    }
    final TextSpan? codeTabContent = _codeTabContent;
    if (codeTabContent != null) {
      _layoutCodeTabs(codeTabContent, textMinW, textMaxW);
    } else if (_codeTabStops) {
      layoutCodeTabStopsText(
        _textPainter,
        minWidth: textMinW,
        maxWidth: textMaxW,
      );
    } else {
      _textPainter.layout(minWidth: textMinW, maxWidth: textMaxW);
    }
    _laidOutMinWidth = textMinW;
    _laidOutMaxWidth = textMaxW;
    _cachedAlphabeticBaseline = null;
    _shiftedGeometry = null;
    _layoutVersion++;
    _findSelection?.discard();
    assert(() {
      _debugTextLayoutCount++;
      return true;
    }());
  }

  /// Lays the painter out between [minWidth] and [maxWidth] with the code
  /// tabs of [content] spaced to their stops for those widths: the code-tab
  /// pass runs once for each pair of widths, and a layout at the widths of
  /// the last pass lays its spaced text out again. A new spacing paints the
  /// stored find highlight over the new spaced text and keeps the selection,
  /// since spacing changes no offset.
  void _layoutCodeTabs(TextSpan content, double minWidth, double maxWidth) {
    if (_spacedText != null &&
        _spacedMinWidth == minWidth &&
        _spacedMaxWidth == maxWidth) {
      layoutCodeTabStopsText(
        _textPainter,
        minWidth: minWidth,
        maxWidth: maxWidth,
      );
      return;
    }
    final TextSpan spaced = layoutInlineCodeTabs(
      _textPainter,
      content: content,
      tabOffsets: _tables.codeTabOffsets!,
      minWidth: minWidth,
      maxWidth: maxWidth,
    );
    _spacedText = spaced;
    _spacedMinWidth = minWidth;
    _spacedMaxWidth = maxWidth;
    if (_highlightRequest != null) {
      _installText(spaced);
      layoutCodeTabStopsText(
        _textPainter,
        minWidth: minWidth,
        maxWidth: maxWidth,
      );
    }
  }

  /// Forgets the widths the painter was last laid out at, so the next
  /// [_layoutFor] lays it out again.
  void _forgetPainterLayout() {
    _laidOutMinWidth = null;
    _laidOutMaxWidth = null;
    _cachedAlphabeticBaseline = null;
    _shiftedGeometry = null;
    _layoutVersion++;
    _findSelection?.discard();
  }

  /// The one place a change to the text layout lands: the text, its style,
  /// scaler, locale or direction, the chrome's padding or width bounds, the
  /// tab stops, the code tabs or the system fonts. It forgets the painter's
  /// layout, the spacing of the code tabs and the intrinsic widths measured
  /// from it, and marks the leaf for layout.
  void _markTextLayoutChanged() {
    _spacedText = null;
    _forgetPainterLayout();
    _intrinsicWidths = null;
    markNeedsLayout();
  }

  void _restoreLayoutIfSized() {
    if (hasSize) {
      _layoutFor(constraints.minWidth, constraints.maxWidth);
    }
  }

  /// The min-content and max-content widths, measured from one layout at no
  /// width limit and kept until the text layout changes, so both intrinsic
  /// width queries cost that one layout and a relayout that clears the
  /// render object's intrinsic cache costs none.
  ({double min, double max}) _unboundedIntrinsicWidths() {
    final ({double min, double max})? memo = _intrinsicWidths;
    if (memo != null) {
      return memo;
    }
    final TextSpan? codeTabContent = _codeTabContent;
    final double maxText;
    final double minText;
    if (codeTabContent != null) {
      // The code tabs take the stops of the lines of each layout: max-content
      // is read from the pass at no width limit, as wide as every line needs,
      // and min-content from the pass at no width, where the text breaks at
      // every opportunity, held for any line it insets.
      final TextPainter probe = _layoutCodeTabProbe(
        codeTabContent,
        0.0,
        double.infinity,
      );
      _debugCountUnboundedIntrinsicLayout();
      maxText = math.max(probe.maxIntrinsicWidth, probe.width);
      _layoutCodeTabProbe(codeTabContent, 0.0, 0.0);
      minText = codeTabStopsMinIntrinsicWidth(probe, probe.minIntrinsicWidth);
    } else {
      _layoutFor(0.0, double.infinity);
      _debugCountUnboundedIntrinsicLayout();
      // With code tab stops the layout at no width limit is as wide as every
      // line needs, past the text's own max intrinsic width.
      maxText = _codeTabStops
          ? math.max(_textPainter.maxIntrinsicWidth, _textPainter.width)
          : _textPainter.maxIntrinsicWidth;
      if (_codeTabStops) {
        // Lays the painter out at the widths it tries, so the next layout
        // starts afresh.
        minText = codeTabStopsMinIntrinsicWidth(
          _textPainter,
          _textPainter.minIntrinsicWidth,
        );
        _forgetPainterLayout();
      } else {
        minText = _textPainter.minIntrinsicWidth;
      }
    }
    final ({double min, double max}) widths = (
      min: _capIntrinsicWidth(minText + _horizontalPad),
      max: _capIntrinsicWidth(maxText + _horizontalPad),
    );
    _intrinsicWidths = widths;
    _restoreLayoutIfSized();
    return widths;
  }

  void _debugCountUnboundedIntrinsicLayout() {
    assert(() {
      _debugUnboundedIntrinsicLayoutCount++;
      return true;
    }());
  }

  /// The probe painter with the code tabs of [content] spaced to their stops
  /// and laid out for a box between [minWidth] and [maxWidth], which leaves
  /// the painter's text, its spacing and its layout as they are.
  TextPainter _layoutCodeTabProbe(
    TextSpan content,
    double minWidth,
    double maxWidth,
  ) {
    final ({double min, double max}) textWidths = _textWidthsFor(
      minWidth,
      maxWidth,
    );
    final TextPainter probe = (_codeTabProbe ??= TextPainter())
      ..textAlign = _textPainter.textAlign
      ..textDirection = _textPainter.textDirection
      ..textScaler = _textPainter.textScaler
      ..locale = _textPainter.locale;
    layoutInlineCodeTabs(
      probe,
      content: content,
      tabOffsets: _tables.codeTabOffsets!,
      minWidth: textWidths.min,
      maxWidth: textWidths.max,
    );
    return probe;
  }

  /// [raw] raised to the chrome's min width and then held to its max width.
  double _capIntrinsicWidth(double raw) {
    final double w = _chrome.minWidth != null
        ? math.max(raw, _chrome.minWidth!)
        : raw;
    return _chrome.maxWidth != null ? math.min(w, _chrome.maxWidth!) : w;
  }

  @override
  double leastWidthFor(double leastTextWidth) =>
      math.min(getMaxIntrinsicWidth(double.infinity), leastTextWidth);

  @override
  double computeMinIntrinsicWidth(double height) =>
      _unboundedIntrinsicWidths().min;

  @override
  double computeMaxIntrinsicWidth(double height) =>
      _unboundedIntrinsicWidths().max;

  @override
  double computeMinIntrinsicHeight(double width) {
    final TextSpan? codeTabContent = _codeTabContent;
    if (codeTabContent != null) {
      return _layoutCodeTabProbe(codeTabContent, 0.0, width).height +
          _extraHeight;
    }
    _layoutFor(0.0, width);
    final double h = _textPainter.height + _extraHeight;
    _restoreLayoutIfSized();
    return h;
  }

  @override
  double computeMaxIntrinsicHeight(double width) {
    return computeMinIntrinsicHeight(width);
  }

  @override
  double get directAlphabeticBaseline {
    assert(!debugNeedsLayout);
    if (_needsLayoutFlag) {
      _layoutFor(constraints.minWidth, constraints.maxWidth);
    }
    return _cachedAlphabeticBaseline ??=
        _padTop +
        _textPainter.computeDistanceToActualBaseline(TextBaseline.alphabetic);
  }

  /// The baseline of the last line, below the chrome above the text.
  @override
  double? get lastAlphabeticBaseline {
    final List<ui.LineMetrics> lines = textLayout.lineMetrics;
    return lines.isEmpty ? null : _padTop + lines.last.baseline;
  }

  /// The baseline of the last line of the text laid out as
  /// [computeDryLayout] lays it out under [constraints], below the chrome
  /// above the text.
  @override
  double? computeDryLastAlphabeticBaseline(BoxConstraints constraints) {
    final TextSpan? codeTabContent = _codeTabContent;
    if (codeTabContent != null) {
      final List<ui.LineMetrics> lines = _layoutCodeTabProbe(
        codeTabContent,
        constraints.minWidth,
        constraints.maxWidth,
      ).computeLineMetrics();
      return lines.isEmpty ? null : _padTop + lines.last.baseline;
    }
    _layoutFor(constraints.minWidth, constraints.maxWidth);
    final List<ui.LineMetrics> lines = _textPainter.computeLineMetrics();
    _restoreLayoutIfSized();
    return lines.isEmpty ? null : _padTop + lines.last.baseline;
  }

  @override
  double computeDistanceToActualBaseline(TextBaseline baseline) {
    if (baseline == TextBaseline.alphabetic) {
      return directAlphabeticBaseline;
    }
    if (_needsLayoutFlag) {
      _layoutFor(constraints.minWidth, constraints.maxWidth);
    }
    return _padTop + _textPainter.computeDistanceToActualBaseline(baseline);
  }

  @override
  double? computeDryBaseline(
    covariant BoxConstraints constraints,
    TextBaseline baseline,
  ) {
    final TextSpan? codeTabContent = _codeTabContent;
    if (codeTabContent != null) {
      return _padTop +
          _layoutCodeTabProbe(
            codeTabContent,
            constraints.minWidth,
            constraints.maxWidth,
          ).computeDistanceToActualBaseline(TextBaseline.alphabetic);
    }
    _layoutFor(constraints.minWidth, constraints.maxWidth);
    final double value =
        _padTop +
        _textPainter.computeDistanceToActualBaseline(TextBaseline.alphabetic);
    _restoreLayoutIfSized();
    return value;
  }

  @override
  Size computeDryLayout(covariant BoxConstraints constraints) {
    final TextSpan? codeTabContent = _codeTabContent;
    if (codeTabContent != null) {
      return _sizeFor(
        constraints,
        _layoutCodeTabProbe(
          codeTabContent,
          constraints.minWidth,
          constraints.maxWidth,
        ),
      );
    }
    _layoutFor(constraints.minWidth, constraints.maxWidth);
    final Size dry = _sizeFor(constraints, _textPainter);
    _restoreLayoutIfSized();
    return dry;
  }

  /// The size of this box at [constraints] around the text [painter] holds,
  /// laid out at the text widths of those constraints.
  Size _sizeFor(BoxConstraints constraints, TextPainter painter) {
    final double? cap = _chrome.maxWidth;
    final double cappedMaxW = cap != null
        ? math.min(constraints.maxWidth, cap)
        : constraints.maxWidth;
    final bool fillWidth =
        (_chrome.expandWidth || _chrome.dividerColor != null) &&
        cappedMaxW.isFinite;
    final double contentW = _chrome.minWidth != null
        ? math.max(_chrome.minWidth!, painter.width + _horizontalPad)
        : painter.width + _horizontalPad;
    final double rawW = fillWidth
        ? cappedMaxW
        : math.min(cap ?? double.infinity, contentW);
    return Size(
      constraints.constrainWidth(rawW),
      constraints.constrainHeight(painter.height + _extraHeight),
    );
  }

  @override
  void performLayout() {
    assert(debugReceivesNoCrossingFloats(constraints));
    _layoutFor(constraints.minWidth, constraints.maxWidth);
    size = _sizeFor(constraints, _textPainter);
    _needsLayoutFlag = false;
    _selectable?.didChangeLayout();
  }

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    if (size.contains(position)) {
      if (hitTestChildren(result, position: position) ||
          hitTestSelf(position)) {
        result.add(BoxHitTestEntry(this, position));
        return true;
      }
      return false;
    }
    if (_tables.shiftedRuns.isEmpty || !hasSize) {
      return false;
    }
    final Offset textPoint = Offset(
      position.dx - _padLeft,
      position.dy - _padTop,
    );
    if (hitsShiftedPaintBounds(textPoint, _resolveShiftedGeometry())) {
      if (hitTestChildren(result, position: position) ||
          hitTestSelf(position)) {
        result.add(BoxHitTestEntry(this, position));
        return true;
      }
    }
    return false;
  }

  @override
  bool hitTestSelf(Offset position) => true;

  @override
  void describeSemanticsConfiguration(SemanticsConfiguration config) {
    super.describeSemanticsConfiguration(config);
    config
      ..attributedLabel = AttributedString(contentTextOf(_tables, _plainText))
      ..textDirection = textDirection;
  }

  /// The chrome background this paragraph paints behind its own text, read
  /// when [child] is this paragraph; `null` for any other render object.
  @override
  Color? fillBehind(RenderObject child) =>
      identical(child, this) ? _chrome.backgroundColor : null;

  @override
  void paint(PaintingContext context, Offset offset) {
    _layoutFor(constraints.minWidth, constraints.maxWidth);
    final Canvas canvas = context.canvas;
    // The chrome is painted outside the images of the floats the paragraph
    // received. A paragraph built without `mayReceiveFloats` receives none
    // that crosses its box (a debug assertion checks it), so its chrome is
    // painted once, unclipped, also when a float ends above it.
    final bool paintsChrome =
        _chrome.backgroundColor != null ||
        (_chrome.startBorderColor != null &&
            themeDrawsLine(_chrome.startBorderWidth)) ||
        (_chrome.dividerColor != null && _chrome.dividerThickness > 0.0);
    final FloatExclusions floats = paintsChrome
        ? decorationExclusionsOf(constraints).translate(offset)
        : FloatExclusions.none;
    paintOutsideFloats(
      canvas,
      floats,
      () => paintChromeBackground(canvas, offset, size, _chrome, textDirection),
      area: offset & size,
    );

    final double padLeft = _padLeft;
    final double padTop = _padTop;
    final Offset textOffset = (padLeft == 0.0 && padTop == 0.0)
        ? offset
        : Offset(offset.dx + padLeft, offset.dy + padTop);

    final _MarkdownTextSelectable? selectable = _selectable;
    if (selectable != null && selectable.hasSelection) {
      final Paint highlightPaint = Paint()..color = _effectiveSelectionColor;
      for (final ui.TextBox box in selectable.selectionBoxes) {
        canvas.drawRect(box.toRect().shift(textOffset), highlightPaint);
      }
    }

    final ShiftedRunGeometry? geometry = _resolveShiftedGeometry();
    final MarkdownFindSelectionDraw? findDraw = _findParts == null
        ? null
        : _resolveFindSelection();
    if (findDraw == null) {
      paintParagraphText(canvas, textOffset, _textPainter.paint, geometry);
    } else {
      MarkdownFindSelection.paintPasses(
        canvas,
        textOffset,
        findDraw,
        normal: _textPainter.paint,
        paintText: (void Function(Canvas canvas, Offset offset) draw) =>
            paintParagraphText(canvas, textOffset, draw, geometry),
      );
    }

    if (_chrome.dividerColor != null && _chrome.dividerThickness > 0.0) {
      paintOutsideFloats(
        canvas,
        floats,
        () => paintChromeDivider(canvas, offset, size, _chrome),
        area: offset & size,
      );
    }

    if (selectable != null &&
        (selectable.hasHandleLayers || selectable.hasRetainedHandleLayers)) {
      selectable.pushLeaderLayers(context, offset);
    }
  }
}

final class _MarkdownTextSelectable extends ChangeNotifier
    with Selectable, SelectionRegistrant
    implements MarkdownLayoutAwareSelectable {
  _MarkdownTextSelectable(this._box)
    : _geometry = SelectionGeometry(
        status: SelectionStatus.none,
        hasContent: _box._plainText.isNotEmpty,
      );

  final RenderMarkdownParagraph _box;

  int? _start;
  int? _end;
  LayerLink? _startHandleLink;
  LayerLink? _endHandleLink;
  LayerHandle<LeaderLayer>? _startHandleLayer;
  LayerHandle<LeaderLayer>? _endHandleLayer;
  SelectionGeometry _geometry;
  bool _geometryNotifyScheduled = false;
  bool _disposed = false;

  bool get hasSelection => _start != null && _end != null;

  bool get hasHandleLayers =>
      (_startHandleLink != null && _geometry.startSelectionPoint != null) ||
      (_endHandleLink != null && _geometry.endSelectionPoint != null);

  bool get hasRetainedHandleLayers =>
      _startHandleLayer != null || _endHandleLayer != null;

  @override
  bool get isLayoutReady => _box.isLayoutClean;

  @override
  SelectionGeometry get value => _geometry;

  /// The length of the leaf's content text: its layout text less the code
  /// units the engine inserted.
  @override
  int get contentLength =>
      contentOffsetOf(_box._tables, _box._plainText.length);

  @override
  Size get size => _box.hasSize ? _box.size : Size.zero;

  @override
  Matrix4 getTransformTo(RenderObject? ancestor) =>
      _box.attached ? _box.getTransformTo(ancestor) : Matrix4.identity();

  @override
  List<Rect> get boundingBoxes =>
      _box.hasSize ? <Rect>[_selectionHitBounds()] : const <Rect>[Rect.zero];

  List<ui.TextBox> get selectionBoxes {
    if (!hasSelection || !_box.hasSize) {
      return const <ui.TextBox>[];
    }
    if (!_box.isLayoutClean) {
      _box._layoutFor(_box.constraints.minWidth, _box.constraints.maxWidth);
    }
    final int len = _box._plainText.length;
    final int a = _start!.clamp(0, len);
    final int b = _end!.clamp(0, len);
    if (a == b) {
      return const <ui.TextBox>[];
    }
    final TextSelection range = TextSelection(
      baseOffset: math.min(a, b),
      extentOffset: math.max(a, b),
    );
    if (_box._tables.shiftedRuns.isEmpty) {
      return _box._textPainter.getBoxesForSelection(range);
    }
    return shiftBoxes(_box.textLayout, range, _box._tables.shiftedRuns);
  }

  void clearHandleLayers() {
    _startHandleLink = null;
    _endHandleLink = null;
    _startHandleLayer?.layer = null;
    _startHandleLayer = null;
    _endHandleLayer?.layer = null;
    _endHandleLayer = null;
  }

  @override
  void dispose() {
    _disposed = true;
    _box._leafElement?._setKeepAlive(false);
    clearHandleLayers();
    super.dispose();
  }

  void _notifyGeometryChanged() {
    if (_disposed) {
      return;
    }
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      if (_geometryNotifyScheduled) {
        return;
      }
      _geometryNotifyScheduled = true;
      SchedulerBinding.instance.addPostFrameCallback((Duration _) {
        _geometryNotifyScheduled = false;
        if (!_disposed && _box.attached) {
          notifyListeners();
        }
      });
      return;
    }
    notifyListeners();
  }

  void didUpdateContent() {
    final int len = _box._plainText.length;
    if (!hasSelection) {
      final SelectionGeometry next = SelectionGeometry(
        status: SelectionStatus.none,
        hasContent: len > 0,
      );
      if (_geometry != next) {
        _geometry = next;
        _syncKeepAlive();
        _notifyGeometryChanged();
      }
      return;
    }
    _start = _start!.clamp(0, len);
    _end = _end!.clamp(0, len);
    _updateGeometry();
  }

  void didChangeLayout() {
    if (hasSelection) {
      _updateGeometry();
    }
  }

  void _updateGeometry() {
    final bool hadHandles = hasHandleLayers;
    final SelectionGeometry next = _computeGeometry();
    if (_geometry != next) {
      _geometry = next;
      if (hadHandles != hasHandleLayers) {
        _box.markNeedsCompositingBitsUpdate();
      }
      _syncKeepAlive();
      _notifyGeometryChanged();
    }
  }

  /// Keeps the owning sliver item alive exactly while this leaf holds a
  /// selection, so a drag scrolled past the leaf still reaches it.
  void _syncKeepAlive() {
    _box._leafElement?._setKeepAlive(_geometry.hasSelection);
  }

  SelectionGeometry _computeGeometry() {
    final String text = _box._plainText;
    final bool hasContent = text.isNotEmpty;
    if (!hasSelection) {
      return SelectionGeometry(
        status: SelectionStatus.none,
        hasContent: hasContent,
      );
    }
    final int len = text.length;
    final int start = _start!.clamp(0, len);
    final int end = _end!.clamp(0, len);
    if (!_box.hasSize || !_box.attached) {
      return SelectionGeometry(
        status: text.isEmpty
            ? SelectionStatus.collapsed
            : SelectionStatus.uncollapsed,
        hasContent: hasContent,
        startSelectionPoint: const SelectionPoint(
          localPosition: Offset.zero,
          lineHeight: 0.0,
          handleType: TextSelectionHandleType.left,
        ),
        endSelectionPoint: const SelectionPoint(
          localPosition: Offset.zero,
          lineHeight: 0.0,
          handleType: TextSelectionHandleType.right,
        ),
      );
    }

    _box._layoutFor(_box.constraints.minWidth, _box.constraints.maxWidth);
    final TextPainter tp = _box._textPainter;
    final double lineHeight = tp.preferredLineHeight;
    final double padLeft = _box._padLeft;
    final double padTop = _box._padTop;
    final Offset caretOffset = Offset(padLeft, lineHeight + padTop);
    final List<ShiftedRun> shiftedRuns = _box._tables.shiftedRuns;
    final bool isReversed = start > end;
    final bool collapsed = start == end;
    final TextPosition startPos = (!collapsed && isReversed && start > 0)
        ? TextPosition(offset: start, affinity: TextAffinity.upstream)
        : TextPosition(offset: start);
    final TextPosition endPos = (!collapsed && !isReversed && end > 0)
        ? TextPosition(offset: end, affinity: TextAffinity.upstream)
        : TextPosition(offset: end);
    final double startDy = shiftedCaretDy(shiftedRuns, startPos, tp.textScaler);
    final double endDy = shiftedCaretDy(shiftedRuns, endPos, tp.textScaler);
    final Offset startCaret =
        tp.getOffsetForCaret(startPos, Rect.zero) +
        caretOffset +
        Offset(0.0, startDy);
    final Offset endCaret =
        tp.getOffsetForCaret(endPos, Rect.zero) +
        caretOffset +
        Offset(0.0, endDy);
    final bool flipHandles =
        isReversed != (_box.textDirection == TextDirection.rtl);
    final (
      TextSelectionHandleType startType,
      TextSelectionHandleType endType,
    ) = switch ((collapsed, flipHandles)) {
      (true, _) => (
        TextSelectionHandleType.collapsed,
        TextSelectionHandleType.collapsed,
      ),
      (false, true) => (
        TextSelectionHandleType.right,
        TextSelectionHandleType.left,
      ),
      (false, false) => (
        TextSelectionHandleType.left,
        TextSelectionHandleType.right,
      ),
    };
    final TextSelection orderedRange = TextSelection(
      baseOffset: math.min(start, end),
      extentOffset: math.max(start, end),
    );
    final List<ui.TextBox> selectionTextBoxes = collapsed
        ? const <ui.TextBox>[]
        : (shiftedRuns.isEmpty
              ? tp.getBoxesForSelection(orderedRange)
              : shiftBoxes(_box.textLayout, orderedRange, shiftedRuns));
    final List<Rect> rects = <Rect>[
      for (final ui.TextBox box in selectionTextBoxes)
        box.toRect().shift(Offset(padLeft, padTop)),
    ];
    return SelectionGeometry(
      startSelectionPoint: SelectionPoint(
        localPosition: startCaret,
        lineHeight: lineHeight,
        handleType: startType,
      ),
      endSelectionPoint: SelectionPoint(
        localPosition: endCaret,
        lineHeight: lineHeight,
        handleType: endType,
      ),
      selectionRects: rects,
      status: collapsed
          ? SelectionStatus.collapsed
          : SelectionStatus.uncollapsed,
      hasContent: hasContent,
    );
  }

  @override
  void pushHandleLayers(LayerLink? startHandle, LayerLink? endHandle) {
    if (identical(_startHandleLink, startHandle) &&
        identical(_endHandleLink, endHandle)) {
      return;
    }
    final bool hadHandles = hasHandleLayers;
    _startHandleLink = startHandle;
    _endHandleLink = endHandle;
    if (startHandle == null && _startHandleLayer != null) {
      _startHandleLayer!.layer = null;
      _startHandleLayer = null;
    }
    if (endHandle == null && _endHandleLayer != null) {
      _endHandleLayer!.layer = null;
      _endHandleLayer = null;
    }
    if (hadHandles != hasHandleLayers) {
      _box.markNeedsCompositingBitsUpdate();
    }
    _box.markNeedsPaint();
  }

  void pushLeaderLayers(PaintingContext context, Offset offset) {
    assert(() {
      _box._debugPushLeaderLayersCallCount++;
      return true;
    }());
    final LayerLink? startLink = _startHandleLink;
    final SelectionPoint? startPt = _geometry.startSelectionPoint;
    if (startLink != null &&
        startPt != null &&
        isSelectionPointInHorizontalBand(_box, startPt)) {
      final LayerHandle<LeaderLayer> handle = _startHandleLayer ??=
          LayerHandle<LeaderLayer>();
      final LeaderLayer layer = handle.layer ??= LeaderLayer(
        link: startLink,
        offset: offset + startPt.localPosition,
      );
      layer
        ..link = startLink
        ..offset = offset + startPt.localPosition;
      context.pushLayer(layer, _paintNothing, Offset.zero);
    } else if (_startHandleLayer != null) {
      _startHandleLayer!.layer = null;
      _startHandleLayer = null;
    }

    final LayerLink? endLink = _endHandleLink;
    final SelectionPoint? endPt = _geometry.endSelectionPoint;
    if (endLink != null &&
        endPt != null &&
        isSelectionPointInHorizontalBand(_box, endPt)) {
      final LayerHandle<LeaderLayer> handle = _endHandleLayer ??=
          LayerHandle<LeaderLayer>();
      final LeaderLayer layer = handle.layer ??= LeaderLayer(
        link: endLink,
        offset: offset + endPt.localPosition,
      );
      layer
        ..link = endLink
        ..offset = offset + endPt.localPosition;
      context.pushLayer(layer, _paintNothing, Offset.zero);
    } else if (_endHandleLayer != null) {
      _endHandleLayer!.layer = null;
      _endHandleLayer = null;
    }
  }

  @override
  SelectedContent? getSelectedContent() {
    if (!hasSelection) {
      return null;
    }
    final String text = _box._plainText;
    final int a = math.min(_start!, _end!).clamp(0, text.length);
    final int b = math.max(_start!, _end!).clamp(0, text.length);
    return SelectedContent(
      plainText: _contentSliceOf(_box._tables, text, a, b),
    );
  }

  /// The selection in content offsets: the layout endpoints with the
  /// inserted code units before each one left out.
  @override
  SelectedContentRange? getSelection() {
    if (!hasSelection) {
      return null;
    }
    final InlineRunTables tables = _box._tables;
    return SelectedContentRange(
      startOffset: contentOffsetOf(tables, _start!),
      endOffset: contentOffsetOf(tables, _end!),
    );
  }

  @override
  SelectionResult dispatchSelectionEvent(SelectionEvent event) {
    final int? prevStart = _start;
    final int? prevEnd = _end;
    final int len = _box._plainText.length;
    late final SelectionResult result;

    if (event is SelectAllSelectionEvent) {
      _start = 0;
      _end = len;
      result = SelectionResult.none;
    } else if (event is ClearSelectionEvent) {
      _start = null;
      _end = null;
      result = SelectionResult.none;
    } else if (!_box.hasSize || !_box.attached) {
      switch (event.type) {
        case SelectionEventType.selectAll:
        case SelectionEventType.clear:
        case SelectionEventType.selectWord:
        case SelectionEventType.startEdgeUpdate:
        case SelectionEventType.endEdgeUpdate:
          result = SelectionResult.none;
        case SelectionEventType.selectParagraph:
          final SelectParagraphSelectionEvent paraEvent =
              event as SelectParagraphSelectionEvent;
          result = paraEvent.absorb
              ? SelectionResult.next
              : SelectionResult.none;
        case SelectionEventType.granularlyExtendSelection:
          result = SelectionResult.end;
        case SelectionEventType.directionallyExtendSelection:
          final DirectionallyExtendSelectionEvent ext =
              event as DirectionallyExtendSelectionEvent;
          result = switch (ext.direction) {
            SelectionExtendDirection.previousLine => SelectionResult.previous,
            SelectionExtendDirection.nextLine => SelectionResult.next,
            SelectionExtendDirection.forward ||
            SelectionExtendDirection.backward => SelectionResult.end,
          };
      }
    } else {
      if (!_box.isLayoutClean) {
        _box._layoutFor(_box.constraints.minWidth, _box.constraints.maxWidth);
      }
      switch (event.type) {
        case SelectionEventType.selectAll:
          _start = 0;
          _end = len;
          result = SelectionResult.none;
        case SelectionEventType.clear:
          _start = null;
          _end = null;
          result = SelectionResult.none;
        case SelectionEventType.selectWord:
          final SelectWordSelectionEvent wordEvent =
              event as SelectWordSelectionEvent;
          final Offset local =
              _box.globalToLocal(wordEvent.globalPosition) -
              Offset(_box._padLeft, _box._padTop);
          final Offset queryPoint = _box._tables.shiftedRuns.isEmpty
              ? local
              : unshift(local, _box._resolveShiftedGeometry());
          final TextPosition pos = _box._textPainter.getPositionForOffset(
            queryPoint,
          );
          if (_start != null && _end != null && _start != _end) {
            final int selStart = math.min(_start!, _end!);
            final int selEnd = math.max(_start!, _end!);
            final bool withinSelection =
                (pos.offset > selStart && pos.offset < selEnd) ||
                (pos.offset == selStart &&
                    pos.affinity == TextAffinity.downstream) ||
                (pos.offset == selEnd && pos.affinity == TextAffinity.upstream);
            if (withinSelection) {
              result = SelectionResult.end;
              break;
            }
          }
          final TextRange word = _box._textPainter.getWordBoundary(pos);
          _start = word.start;
          _end = word.end;
          result = SelectionResult.end;
        case SelectionEventType.selectParagraph:
          final SelectParagraphSelectionEvent paraEvent =
              event as SelectParagraphSelectionEvent;
          _start = 0;
          _end = len;
          result = paraEvent.absorb
              ? SelectionResult.next
              : SelectionResult.end;
        case SelectionEventType.startEdgeUpdate:
        case SelectionEventType.endEdgeUpdate:
          final SelectionEdgeUpdateEvent edgeEvent =
              event as SelectionEdgeUpdateEvent;
          final bool isEnd = edgeEvent.type == SelectionEventType.endEdgeUpdate;
          final Offset local = _box.globalToLocal(edgeEvent.globalPosition);
          final Rect hitBounds = _selectionHitBounds();
          final SelectionResult edgeResult =
              SelectionUtils.getResultBasedOnRect(hitBounds, local);
          final int targetOffset;
          switch (edgeResult) {
            case SelectionResult.previous:
              targetOffset = 0;
            case SelectionResult.next:
              targetOffset = len;
            case SelectionResult.end:
            case SelectionResult.pending:
            case SelectionResult.none:
              final Offset adjusted =
                  SelectionUtils.adjustDragOffset(
                    hitBounds,
                    local,
                    direction: _box.textDirection,
                  ) -
                  Offset(_box._padLeft, _box._padTop);
              final Offset queryPoint = _box._tables.shiftedRuns.isEmpty
                  ? adjusted
                  : unshift(adjusted, _box._resolveShiftedGeometry());
              final TextPosition pos = _box._textPainter.getPositionForOffset(
                queryPoint,
              );
              switch (edgeEvent.granularity) {
                case TextGranularity.word:
                  final TextRange word = _box._textPainter.getWordBoundary(pos);
                  final int? other = isEnd ? _start : _end;
                  if (other != null && pos.offset < other) {
                    targetOffset = word.start;
                  } else if (other != null && pos.offset > other) {
                    targetOffset = word.end;
                  } else {
                    targetOffset =
                        (pos.offset - word.start) <= (word.end - pos.offset)
                        ? word.start
                        : word.end;
                  }
                case TextGranularity.paragraph:
                  final int? other = isEnd ? _start : _end;
                  if (other != null && pos.offset < other) {
                    targetOffset = 0;
                  } else {
                    targetOffset = len;
                  }
                case TextGranularity.character:
                case TextGranularity.line:
                case TextGranularity.document:
                  targetOffset = pos.offset.clamp(0, len);
              }
          }
          if (isEnd) {
            _end = targetOffset;
            _start ??= targetOffset;
          } else {
            _start = targetOffset;
            _end ??= targetOffset;
          }
          result = edgeResult;
        case SelectionEventType.granularlyExtendSelection:
          final GranularlyExtendSelectionEvent ext =
              event as GranularlyExtendSelectionEvent;
          result = _handleGranularlyExtend(ext);
        case SelectionEventType.directionallyExtendSelection:
          final DirectionallyExtendSelectionEvent ext =
              event as DirectionallyExtendSelectionEvent;
          result = _handleDirectionallyExtend(ext);
      }
    }

    final bool selectionChanged = prevStart != _start || prevEnd != _end;
    if (selectionChanged ||
        (event is SelectionEdgeUpdateEvent && hasSelection)) {
      if (selectionChanged) {
        _box.markNeedsPaint();
        _updateGeometry();
      }
      if (revealSelectionEdgeInHorizontalOverflow(_box, event, _geometry)) {
        _notifyGeometryChanged();
      }
    }
    return result;
  }

  Rect _selectionHitBounds() {
    Rect bounds = _box.paintBounds;
    if (_box._tables.shiftedRuns.isEmpty) {
      return bounds;
    }
    final ShiftedRunGeometry? geometry = _box._resolveShiftedGeometry();
    if (geometry == null || geometry.regions.isEmpty) {
      return bounds;
    }
    final Offset pad = Offset(_box._padLeft, _box._padTop);
    for (final ShiftedRegion region in geometry.regions) {
      bounds = bounds.expandToInclude(region.tightShiftedRect.shift(pad));
    }
    return bounds;
  }

  SelectionResult _handleGranularlyExtend(
    GranularlyExtendSelectionEvent event,
  ) {
    final int len = _box._plainText.length;
    if (len == 0) {
      _setEdge(event.isEnd, 0);
      return event.forward ? SelectionResult.next : SelectionResult.previous;
    }
    final int initialOffset = event.forward ? 0 : len;
    _start ??= initialOffset;
    _end ??= initialOffset;
    final int current = (event.isEnd ? _end! : _start!).clamp(0, len);
    int next = current;
    switch (event.granularity) {
      case TextGranularity.character:
        next = event.forward ? current + 1 : current - 1;
      case TextGranularity.word:
        if (event.forward) {
          final TextRange w = _box._textPainter.getWordBoundary(
            TextPosition(offset: current),
          );
          next = w.end > current ? w.end : current + 1;
        } else {
          final int probe = math.max(0, current - 1);
          final TextRange w = _box._textPainter.getWordBoundary(
            TextPosition(offset: probe),
          );
          next = w.start < current ? w.start : current - 1;
        }
      case TextGranularity.line:
      case TextGranularity.paragraph:
        if (event.forward && current == len) {
          return SelectionResult.next;
        }
        if (!event.forward && current == 0) {
          return SelectionResult.previous;
        }
        next = event.forward ? len : 0;
      case TextGranularity.document:
        _setEdge(event.isEnd, event.forward ? len : 0);
        return event.forward ? SelectionResult.next : SelectionResult.previous;
    }

    if (next < 0) {
      _setEdge(event.isEnd, 0);
      return SelectionResult.previous;
    }
    if (next > len) {
      _setEdge(event.isEnd, len);
      return SelectionResult.next;
    }
    _setEdge(event.isEnd, next);
    return SelectionResult.end;
  }

  SelectionResult _handleDirectionallyExtend(
    DirectionallyExtendSelectionEvent event,
  ) {
    final int len = _box._plainText.length;
    if (len == 0) {
      _setEdge(event.isEnd, 0);
      return switch (event.direction) {
        SelectionExtendDirection.previousLine => SelectionResult.previous,
        SelectionExtendDirection.nextLine => SelectionResult.next,
        SelectionExtendDirection.forward ||
        SelectionExtendDirection.backward => SelectionResult.end,
      };
    }
    final int initialOffset = switch (event.direction) {
      SelectionExtendDirection.nextLine ||
      SelectionExtendDirection.forward => 0,
      SelectionExtendDirection.previousLine ||
      SelectionExtendDirection.backward => len,
    };
    _start ??= initialOffset;
    _end ??= initialOffset;
    final Offset localOrigin = _box.localToGlobal(Offset.zero);
    final double rawLocalDx = event.dx - localOrigin.dx - _box._padLeft;
    final double localDx = rawLocalDx.isFinite
        ? math.max(0.0, rawLocalDx)
        : 0.0;
    final int current = (event.isEnd ? _end! : _start!).clamp(0, len);
    final Offset caret = _box._textPainter.getOffsetForCaret(
      TextPosition(offset: current),
      Rect.zero,
    );
    final double lineHeight = _box._textPainter.preferredLineHeight;
    switch (event.direction) {
      case SelectionExtendDirection.previousLine:
        final double targetY = caret.dy - lineHeight * 0.5;
        if (targetY < 0.0) {
          _setEdge(event.isEnd, 0);
          return SelectionResult.previous;
        }
        _setEdge(
          event.isEnd,
          _box._textPainter
              .getPositionForOffset(Offset(localDx, targetY))
              .offset
              .clamp(0, len),
        );
        return SelectionResult.end;
      case SelectionExtendDirection.nextLine:
        final double targetY = caret.dy + lineHeight * 1.5;
        if (targetY > _box._textPainter.height) {
          _setEdge(event.isEnd, len);
          return SelectionResult.next;
        }
        _setEdge(
          event.isEnd,
          _box._textPainter
              .getPositionForOffset(Offset(localDx, targetY))
              .offset
              .clamp(0, len),
        );
        return SelectionResult.end;
      case SelectionExtendDirection.forward:
        final TextRange line = _box._textPainter.getLineBoundary(
          TextPosition(offset: current),
        );
        _setEdge(event.isEnd, line.end);
        return SelectionResult.end;
      case SelectionExtendDirection.backward:
        final TextRange line = _box._textPainter.getLineBoundary(
          TextPosition(offset: current),
        );
        _setEdge(event.isEnd, line.start);
        return SelectionResult.end;
    }
  }

  void _setEdge(bool isEnd, int offset) {
    if (isEnd) {
      _end = offset;
      _start ??= offset;
    } else {
      _start = offset;
      _end ??= offset;
    }
  }
}

void _paintNothing(PaintingContext context, Offset offset) {}

/// The content text of the layout slice `[a, b)` of [text]: the slice with
/// every code unit [tables] lists as inserted dropped.
String _contentSliceOf(InlineRunTables tables, String text, int a, int b) {
  final Int32List? inserted = tables.insertedOffsets;
  if (inserted == null) {
    return text.substring(a, b);
  }
  final StringBuffer out = StringBuffer();
  int from = a;
  for (int i = 0; i < inserted.length; i++) {
    final int at = inserted[i];
    if (at < a) {
      continue;
    }
    if (at >= b) {
      break;
    }
    out.write(text.substring(from, at));
    from = at + 1;
  }
  out.write(text.substring(from, b));
  return out.toString();
}

/// Axis-lock travel threshold in logical pixels for horizontal overflow pans.
const double horizontalOverflowAxisLockSlop = 4.0;

/// Resolves effective horizontal and vertical wheel deltas, mapping Shift +
/// vertical wheel (`dx == 0 && dy != 0`) to horizontal travel.
({double dx, double dy}) resolveEffectiveWheelDelta(Offset scrollDelta) {
  if (scrollDelta.dx == 0.0 &&
      scrollDelta.dy != 0.0 &&
      HardwareKeyboard.instance.isShiftPressed) {
    return (dx: scrollDelta.dy, dy: 0.0);
  }
  return (dx: scrollDelta.dx, dy: scrollDelta.dy);
}

/// Resolved scrollbar track and thumb geometry inside a horizontal band rect.
final class HorizontalScrollbarMetrics {
  const HorizontalScrollbarMetrics({
    required this.trackRect,
    required this.thumbRect,
    required this.thumbLeft,
    required this.thumbRight,
    required this.thumbWidth,
    required this.thumbTravel,
  });

  /// Computes proportional horizontal scrollbar geometry inside [bandRect].
  factory HorizontalScrollbarMetrics.compute({
    required Rect bandRect,
    required double viewportWidth,
    required double maxScrollOffset,
    required double scrollOffset,
    required TextDirection textDirection,
    required MarkdownChromeMetrics chromeMetrics,
  }) {
    final double margin = chromeMetrics.scrollbarMainAxisMargin;
    final double trackLeft = bandRect.left + margin;
    final double trackWidth = math.max(0.0, bandRect.width - margin * 2.0);
    final double thumbTop = bandRect.top + chromeMetrics.scrollbarTopSpacing;
    final double thumbHeight = chromeMetrics.scrollbarThickness;
    final double contentWidth = viewportWidth + maxScrollOffset;
    final double rawThumbWidth = contentWidth > 0.0
        ? trackWidth * (viewportWidth / contentWidth)
        : trackWidth;
    final double thumbWidth = math.min(
      trackWidth,
      math.max(chromeMetrics.scrollbarMinThumbLength, rawThumbWidth),
    );
    final double thumbTravel = math.max(0.0, trackWidth - thumbWidth);
    final double fraction = maxScrollOffset > 0.0
        ? (scrollOffset / maxScrollOffset).clamp(0.0, 1.0)
        : 0.0;
    final bool isRtl = textDirection == TextDirection.rtl;
    final double thumbLeft =
        trackLeft + (isRtl ? (1.0 - fraction) : fraction) * thumbTravel;
    final double thumbRight = thumbLeft + thumbWidth;
    return HorizontalScrollbarMetrics(
      trackRect: Rect.fromLTWH(trackLeft, thumbTop, trackWidth, thumbHeight),
      thumbRect: Rect.fromLTWH(thumbLeft, thumbTop, thumbWidth, thumbHeight),
      thumbLeft: thumbLeft,
      thumbRight: thumbRight,
      thumbWidth: thumbWidth,
      thumbTravel: thumbTravel,
    );
  }

  /// Track pill rectangle in the same coordinate space as the input band rect.
  final Rect trackRect;

  /// Thumb pill rectangle in the same coordinate space as the input band rect.
  final Rect thumbRect;

  /// Leading edge of the thumb pill.
  final double thumbLeft;

  /// Trailing edge of the thumb pill.
  final double thumbRight;

  /// Width of the thumb pill.
  final double thumbWidth;

  /// Available travel range (`trackWidth - thumbWidth`).
  final double thumbTravel;
}

/// Paints a themed horizontal overflow scrollbar directly onto [canvas].
void paintHorizontalScrollbar({
  required Canvas canvas,
  required Rect bandRect,
  required double viewportWidth,
  required double maxScrollOffset,
  required double scrollOffset,
  required TextDirection textDirection,
  required MarkdownThemeData theme,
  required bool isActive,
  required bool isTrackVisible,
  required bool isDragging,
}) {
  if (maxScrollOffset <= 0.0 || bandRect.isEmpty) {
    return;
  }
  final MarkdownChromeMetrics chrome = theme.chromeMetrics;
  final HorizontalScrollbarMetrics metrics = HorizontalScrollbarMetrics.compute(
    bandRect: bandRect,
    viewportWidth: viewportWidth,
    maxScrollOffset: maxScrollOffset,
    scrollOffset: scrollOffset,
    textDirection: textDirection,
    chromeMetrics: chrome,
  );
  if (metrics.trackRect.width <= 0.0 || metrics.trackRect.height <= 0.0) {
    return;
  }
  final Radius radius = Radius.circular(chrome.scrollbarRadius);
  if (isTrackVisible) {
    final Color trackColor = theme.resolveScrollbarTrackColor(visible: true);
    if (trackColor.a > 0.0) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(metrics.trackRect, radius),
        Paint()..color = trackColor,
      );
    }
  }
  final Color thumbColor = theme.resolveScrollbarThumbColor(
    active: isActive,
    dragging: isDragging,
  );
  if (thumbColor.a > 0.0 && metrics.thumbRect.width > 0.0) {
    canvas.drawRRect(
      RRect.fromRectAndRadius(metrics.thumbRect, radius),
      Paint()..color = thumbColor,
    );
  }
}

/// Arena-participating horizontal pan recognizer for overflowing tables and
/// code blocks across both [RenderHorizontalOverflowBox] and the streaming
/// canvas.
final class HorizontalOverflowPanRecognizer
    extends OneSequenceGestureRecognizer {
  /// Creates a [HorizontalOverflowPanRecognizer].
  HorizontalOverflowPanRecognizer({
    required this.canClaimHorizontal,
    required this.onPanDelta,
    required this.onPanActiveChanged,
  });

  /// Returns whether the owning overflow box should claim a horizontal pan
  /// with raw pointer delta `panDeltaDx`.
  final bool Function(double panDeltaDx) canClaimHorizontal;

  /// Invoked with horizontal pointer delta `dx` once the horizontal pan wins
  /// the gesture arena.
  final void Function(double dx) onPanDelta;

  /// Invoked when active horizontal panning starts (`true`) or ends (`false`).
  final void Function(bool active) onPanActiveChanged;

  int? _activePointer;
  Offset _cumulativePan = Offset.zero;
  bool _arenaAccepted = false;
  bool _panStarted = false;
  bool _rejected = false;

  @override
  String get debugDescription => 'horizontal overflow pan';

  @override
  bool isPointerAllowed(PointerDownEvent event) {
    if (_activePointer != null) {
      return false;
    }
    final PointerDeviceKind kind = event.kind;
    if (kind != PointerDeviceKind.touch &&
        kind != PointerDeviceKind.stylus &&
        kind != PointerDeviceKind.invertedStylus) {
      return false;
    }
    return super.isPointerAllowed(event);
  }

  @override
  bool isPointerPanZoomAllowed(PointerPanZoomStartEvent event) {
    if (_activePointer != null) {
      return false;
    }
    return super.isPointerPanZoomAllowed(event);
  }

  @override
  void addAllowedPointer(PointerDownEvent event) {
    _activePointer = event.pointer;
    _cumulativePan = Offset.zero;
    _arenaAccepted = false;
    _panStarted = false;
    _rejected = false;
    startTrackingPointer(event.pointer, event.transform);
  }

  @override
  void addAllowedPointerPanZoom(PointerPanZoomStartEvent event) {
    _activePointer = event.pointer;
    _cumulativePan = Offset.zero;
    _arenaAccepted = false;
    _panStarted = false;
    _rejected = false;
    startTrackingPointer(event.pointer, event.transform);
  }

  void _handleMoveDelta(int pointer, Offset delta) {
    if (_panStarted) {
      if (delta.dx != 0.0) {
        onPanDelta(delta.dx);
      }
      return;
    }
    _cumulativePan += delta;
    if (_cumulativePan.distance < horizontalOverflowAxisLockSlop) {
      return;
    }
    if (_cumulativePan.dy.abs() > _cumulativePan.dx.abs() ||
        !canClaimHorizontal(_cumulativePan.dx)) {
      if (!_arenaAccepted && !_rejected) {
        _rejected = true;
        resolve(GestureDisposition.rejected);
      }
      stopTrackingPointer(pointer);
      _finishGesture();
      return;
    }
    _panStarted = true;
    if (!_arenaAccepted) {
      _arenaAccepted = true;
      resolve(GestureDisposition.accepted);
    }
    onPanActiveChanged(true);
    onPanDelta(_cumulativePan.dx);
  }

  @override
  void handleEvent(PointerEvent event) {
    if (event.pointer != _activePointer) {
      return;
    }
    if (event is PointerPanZoomUpdateEvent) {
      if ((event.scale - 1.0).abs() > 0.01 || event.rotation.abs() > 0.01) {
        if (!_arenaAccepted && !_rejected) {
          _rejected = true;
          resolve(GestureDisposition.rejected);
        }
        stopTrackingPointer(event.pointer);
        _finishGesture();
        return;
      }
      _handleMoveDelta(event.pointer, event.localPanDelta);
    } else if (event is PointerMoveEvent) {
      _handleMoveDelta(event.pointer, event.localDelta);
    } else if (event is PointerPanZoomEndEvent ||
        event is PointerUpEvent ||
        event is PointerCancelEvent) {
      stopTrackingIfPointerNoLongerDown(event);
    }
  }

  @override
  void acceptGesture(int pointer) {
    if (pointer == _activePointer) {
      _arenaAccepted = true;
    }
  }

  @override
  void rejectGesture(int pointer) {
    if (pointer == _activePointer) {
      _rejected = true;
      stopTrackingPointer(pointer);
      _finishGesture();
    }
  }

  @override
  void didStopTrackingLastPointer(int pointer) {
    if (!_arenaAccepted && !_rejected) {
      _rejected = true;
      resolve(GestureDisposition.rejected);
    }
    _finishGesture();
  }

  void _finishGesture() {
    final bool wasPanning = _panStarted;
    _activePointer = null;
    _cumulativePan = Offset.zero;
    _arenaAccepted = false;
    _panStarted = false;
    _rejected = false;
    if (wasPanning) {
      onPanActiveChanged(false);
    }
  }

  @override
  void dispose() {
    _activePointer = null;
    _cumulativePan = Offset.zero;
    _arenaAccepted = false;
    _panStarted = false;
    _rejected = false;
    super.dispose();
  }
}

/// Immediate-claim recognizer for horizontal scrollbar thumb dragging and
/// open-track page stepping.
final class ScrollbarThumbDragRecognizer extends OneSequenceGestureRecognizer {
  /// Creates a [ScrollbarThumbDragRecognizer].
  ScrollbarThumbDragRecognizer({
    required this.onDown,
    required this.onThumbDragDelta,
    required this.onThumbDragEnd,
  });

  /// Called on primary press inside the scrollbar band with the local pointer
  /// position. Returns `true` when the press landed on the thumb (starting a
  /// drag) or `false` when it landed on the open track (stepping one page).
  final bool Function(Offset localPosition) onDown;

  /// Called on pointer move with local horizontal delta `dx` while dragging
  /// the thumb.
  final void Function(double dx) onThumbDragDelta;

  /// Called when an active thumb drag ends or cancels.
  final VoidCallback onThumbDragEnd;

  int? _activePointer;
  bool _draggingThumb = false;

  @override
  String get debugDescription => 'horizontal scrollbar thumb drag';

  @override
  bool isPointerAllowed(PointerDownEvent event) {
    if (_activePointer != null) {
      return false;
    }
    if (event.kind == PointerDeviceKind.mouse &&
        event.buttons != kPrimaryMouseButton) {
      return false;
    }
    return super.isPointerAllowed(event);
  }

  @override
  void addAllowedPointer(PointerDownEvent event) {
    _activePointer = event.pointer;
    startTrackingPointer(event.pointer, event.transform);
    resolve(GestureDisposition.accepted);
    _draggingThumb = onDown(event.localPosition);
  }

  @override
  void handleEvent(PointerEvent event) {
    if (event.pointer != _activePointer) {
      return;
    }
    if (event is PointerMoveEvent) {
      if (_draggingThumb && event.localDelta.dx != 0.0) {
        onThumbDragDelta(event.localDelta.dx);
      }
    } else if (event is PointerUpEvent || event is PointerCancelEvent) {
      stopTrackingIfPointerNoLongerDown(event);
    }
  }

  @override
  void acceptGesture(int pointer) {}

  @override
  void rejectGesture(int pointer) {
    if (pointer == _activePointer) {
      stopTrackingPointer(pointer);
      _finishDrag();
    }
  }

  @override
  void didStopTrackingLastPointer(int pointer) {
    _finishDrag();
  }

  void _finishDrag() {
    final bool wasDragging = _draggingThumb;
    _activePointer = null;
    _draggingThumb = false;
    if (wasDragging) {
      onThumbDragEnd();
    }
  }

  @override
  void dispose() {
    _activePointer = null;
    _draggingThumb = false;
    super.dispose();
  }
}

/// Scrolls any overflowing [RenderHorizontalOverflowBox] ancestor of [leafBox]
/// horizontally so that [endpoint]'s caret rectangle lies inside the box's
/// visible horizontal band.
bool revealSelectionEndpointInHorizontalOverflow(
  RenderBox leafBox,
  SelectionPoint? endpoint,
) {
  if (RenderHorizontalOverflowBox._activeOverflowingBoxCount == 0 ||
      endpoint == null ||
      !leafBox.attached ||
      !leafBox.hasSize) {
    return false;
  }
  assert(() {
    RenderHorizontalOverflowBox.debugOverflowAncestorWalkCount++;
    return true;
  }());
  bool scrolled = false;
  final Rect caretRect = Rect.fromLTWH(
    endpoint.localPosition.dx,
    endpoint.localPosition.dy - endpoint.lineHeight,
    0.0,
    endpoint.lineHeight,
  );
  RenderObject? ancestor = leafBox.parent;
  while (ancestor != null &&
      ancestor is! RenderSliver &&
      ancestor is! RenderViewportBase) {
    if (ancestor is RenderHorizontalOverflowBox && ancestor.isOverflowing) {
      final Rect boxRect = MatrixUtils.transformRect(
        leafBox.getTransformTo(ancestor),
        caretRect,
      );
      if (ancestor.scrollRectIntoViewHorizontally(boxRect)) {
        scrolled = true;
      }
    }
    ancestor = ancestor.parent;
  }
  return scrolled;
}

/// Scrolls any overflowing [RenderHorizontalOverflowBox] ancestor of [host]
/// horizontally to reveal the edge moved by [event] in [geometry].
///
/// Returns `true` when at least one ancestor overflow box scrolled, and
/// `false` for non-edge events or when the moved endpoint is `null`.
bool revealSelectionEdgeInHorizontalOverflow(
  RenderBox host,
  SelectionEvent event,
  SelectionGeometry geometry,
) {
  final bool isEnd;
  switch (event) {
    case final SelectionEdgeUpdateEvent e:
      isEnd = e.type == SelectionEventType.endEdgeUpdate;
    case final GranularlyExtendSelectionEvent e:
      isEnd = e.isEnd;
    case final DirectionallyExtendSelectionEvent e:
      isEnd = e.isEnd;
    default:
      return false;
  }
  final SelectionPoint? endpoint = isEnd
      ? geometry.endSelectionPoint
      : geometry.startSelectionPoint;
  return revealSelectionEndpointInHorizontalOverflow(host, endpoint);
}

/// Package-internal wrapper exposing [_hasOverflowingHorizontalAncestor].
bool hasOverflowingHorizontalAncestor(RenderBox leafBox) =>
    _hasOverflowingHorizontalAncestor(leafBox);

/// Returns `true` when [leafBox] sits beneath at least one overflowing
/// [RenderHorizontalOverflowBox] within the same sliver or viewport.
bool _hasOverflowingHorizontalAncestor(RenderBox leafBox) {
  if (RenderHorizontalOverflowBox._activeOverflowingBoxCount == 0 ||
      !leafBox.attached ||
      !leafBox.hasSize) {
    return false;
  }
  assert(() {
    RenderHorizontalOverflowBox.debugOverflowAncestorWalkCount++;
    return true;
  }());
  RenderObject? ancestor = leafBox.parent;
  while (ancestor != null &&
      ancestor is! RenderSliver &&
      ancestor is! RenderViewportBase) {
    if (ancestor is RenderHorizontalOverflowBox && ancestor.isOverflowing) {
      return true;
    }
    ancestor = ancestor.parent;
  }
  return false;
}

/// Returns `true` when [localPosition] on [leafBox] lies inside the visible
/// horizontal band of every overflowing [RenderHorizontalOverflowBox] ancestor.
bool isLocalPointInHorizontalBand(RenderBox leafBox, Offset localPosition) {
  if (RenderHorizontalOverflowBox._activeOverflowingBoxCount == 0 ||
      !leafBox.attached ||
      !leafBox.hasSize) {
    return true;
  }
  assert(() {
    RenderHorizontalOverflowBox.debugOverflowAncestorWalkCount++;
    return true;
  }());
  RenderObject? ancestor = leafBox.parent;
  while (ancestor != null &&
      ancestor is! RenderSliver &&
      ancestor is! RenderViewportBase) {
    if (ancestor is RenderHorizontalOverflowBox && ancestor.isOverflowing) {
      final Offset inBox = MatrixUtils.transformPoint(
        leafBox.getTransformTo(ancestor),
        localPosition,
      );
      if (inBox.dx < ancestor.visibleLeft - precisionErrorTolerance ||
          inBox.dx > ancestor.visibleRight + precisionErrorTolerance) {
        return false;
      }
    }
    ancestor = ancestor.parent;
  }
  return true;
}

/// Returns `true` when [point] on [leafBox] lies inside the visible horizontal
/// band of every overflowing [RenderHorizontalOverflowBox] ancestor.
bool isSelectionPointInHorizontalBand(RenderBox leafBox, SelectionPoint point) {
  return isLocalPointInHorizontalBand(leafBox, point.localPosition);
}

/// Returns the horizontal overflow extent when [contentWidth] exceeds
/// [viewportWidth] by more than [precisionErrorTolerance], or `0.0` otherwise.
double horizontalOverflowExtent(double contentWidth, double viewportWidth) {
  final double excess = contentWidth - viewportWidth;
  return excess > precisionErrorTolerance ? excess : 0.0;
}

/// Resolves whether a nested container at [availableWidth] activates horizontal
/// scrolling and the finite layout width handed to its children.
({bool overflows, double layoutWidth}) resolveNestedContainerOverflowWidth({
  required double availableWidth,
  required double triggerWidth,
  required double expandedChildWidth,
}) {
  final bool overflows =
      horizontalOverflowExtent(triggerWidth, availableWidth) > 0.0;
  return (
    overflows: overflows,
    layoutWidth: overflows
        ? math.max(availableWidth, expandedChildWidth)
        : availableWidth,
  );
}

/// Resolves whether a nested container at [width] keeps its [yieldable] end
/// inset and the finite content width handed to its child.
///
/// The container keeps [yieldable] when [width] covers
/// `fixed + yieldable + requiredBelow` within [precisionErrorTolerance], and
/// drops [yieldable] otherwise while always keeping [fixed].
({double childWidth, bool keepsEnd}) resolveNestedInset({
  required double width,
  required double fixed,
  required double yieldable,
  required double requiredBelow,
}) {
  final bool keepsEnd =
      horizontalOverflowExtent(fixed + yieldable + requiredBelow, width) == 0.0;
  return (
    childWidth: math.max(0.0, width - fixed - (keepsEnd ? yieldable : 0.0)),
    keepsEnd: keepsEnd,
  );
}

typedef _ResolvedOverflowWidth = ({
  double layoutWidth,
  double minChildWidth,
  bool overflows,
});

sealed class _OverflowWidthPolicy {
  const _OverflowWidthPolicy();

  _ResolvedOverflowWidth resolve(
    RenderBox child,
    BoxConstraints parent, {
    required double horizontalPadding,
    bool computeOverflows = true,
  });

  /// The max-content width of a box with this policy, and its min-content
  /// width too unless [minIntrinsicWidth] answers another.
  double intrinsicWidth(
    RenderBox? child,
    double innerHeight, {
    required double horizontalPadding,
  });

  double minIntrinsicWidth(
    RenderBox? child,
    double innerHeight, {
    required double horizontalPadding,
  }) =>
      intrinsicWidth(child, innerHeight, horizontalPadding: horizontalPadding);
}

/// The policy of a nested container's box that never scrolls: the child is
/// laid out as if the box were not there.
final class _FittingOverflowPolicy extends _OverflowWidthPolicy {
  const _FittingOverflowPolicy();

  @override
  _ResolvedOverflowWidth resolve(
    RenderBox child,
    BoxConstraints parent, {
    required double horizontalPadding,
    bool computeOverflows = true,
  }) => (
    layoutWidth: math.max(0.0, parent.maxWidth - horizontalPadding),
    minChildWidth: math.max(0.0, parent.minWidth - horizontalPadding),
    overflows: false,
  );

  @override
  double intrinsicWidth(
    RenderBox? child,
    double innerHeight, {
    required double horizontalPadding,
  }) => (child?.getMaxIntrinsicWidth(innerHeight) ?? 0.0) + horizontalPadding;

  @override
  double minIntrinsicWidth(
    RenderBox? child,
    double innerHeight, {
    required double horizontalPadding,
  }) => (child?.getMinIntrinsicWidth(innerHeight) ?? 0.0) + horizontalPadding;
}

final class _UnboundedOverflowPolicy extends _OverflowWidthPolicy {
  const _UnboundedOverflowPolicy();

  @override
  _ResolvedOverflowWidth resolve(
    RenderBox child,
    BoxConstraints parent, {
    required double horizontalPadding,
    bool computeOverflows = true,
  }) {
    if (!parent.maxWidth.isFinite) {
      return (
        layoutWidth: double.infinity,
        minChildWidth: 0.0,
        overflows: false,
      );
    }
    final double availableWidth = math.max(
      0.0,
      parent.maxWidth - horizontalPadding,
    );
    final bool overflows =
        computeOverflows &&
        horizontalOverflowExtent(
              child.getMaxIntrinsicWidth(double.infinity) + horizontalPadding,
              parent.maxWidth,
            ) >
            0.0;
    return (
      layoutWidth: double.infinity,
      minChildWidth: availableWidth,
      overflows: overflows,
    );
  }

  @override
  double intrinsicWidth(
    RenderBox? child,
    double innerHeight, {
    required double horizontalPadding,
  }) {
    if (child == null) {
      return horizontalPadding;
    }
    return child.getMaxIntrinsicWidth(innerHeight) + horizontalPadding;
  }

  @override
  bool operator ==(Object other) => other is _UnboundedOverflowPolicy;

  @override
  int get hashCode => (_UnboundedOverflowPolicy).hashCode;
}

final class _ShrinkToFitOverflowPolicy extends _OverflowWidthPolicy {
  const _ShrinkToFitOverflowPolicy();

  @override
  _ResolvedOverflowWidth resolve(
    RenderBox child,
    BoxConstraints parent, {
    required double horizontalPadding,
    bool computeOverflows = true,
  }) {
    if (!parent.maxWidth.isFinite) {
      return (
        layoutWidth: double.infinity,
        minChildWidth: 0.0,
        overflows: false,
      );
    }
    final double availableWidth = math.max(
      0.0,
      parent.maxWidth - horizontalPadding,
    );
    final double maxC = child.getMaxIntrinsicWidth(double.infinity);
    if (maxC <= availableWidth) {
      final bool overflows =
          horizontalOverflowExtent(maxC + horizontalPadding, parent.maxWidth) >
          0.0;
      return (
        layoutWidth: availableWidth,
        minChildWidth: 0.0,
        overflows: overflows,
      );
    }
    final double minC = child is RenderMarkdownTableUnit
        ? child.gridMinIntrinsicWidth(double.infinity)
        : child.getMinIntrinsicWidth(double.infinity);
    final double layoutWidth = math.max(availableWidth, minC);
    final bool overflows =
        horizontalOverflowExtent(minC + horizontalPadding, parent.maxWidth) >
        0.0;
    return (layoutWidth: layoutWidth, minChildWidth: 0.0, overflows: overflows);
  }

  @override
  double intrinsicWidth(
    RenderBox? child,
    double innerHeight, {
    required double horizontalPadding,
  }) {
    if (child == null) {
      return horizontalPadding;
    }
    return child.getMaxIntrinsicWidth(innerHeight) + horizontalPadding;
  }

  @override
  bool operator ==(Object other) => other is _ShrinkToFitOverflowPolicy;

  @override
  int get hashCode => (_ShrinkToFitOverflowPolicy).hashCode;
}

final class _ThresholdOverflowPolicy extends _OverflowWidthPolicy {
  const _ThresholdOverflowPolicy({
    required this.triggerWidth,
    required this.expandedChildWidth,
  });

  final double triggerWidth;
  final double expandedChildWidth;

  @override
  _ResolvedOverflowWidth resolve(
    RenderBox child,
    BoxConstraints parent, {
    required double horizontalPadding,
    bool computeOverflows = true,
  }) {
    final double avail = parent.maxWidth.isFinite
        ? math.max(0.0, parent.maxWidth - horizontalPadding)
        : expandedChildWidth;
    final ({bool overflows, double layoutWidth}) resolved =
        resolveNestedContainerOverflowWidth(
          availableWidth: avail,
          triggerWidth: triggerWidth,
          expandedChildWidth: expandedChildWidth,
        );
    return (
      layoutWidth: resolved.layoutWidth,
      minChildWidth: resolved.layoutWidth,
      overflows: resolved.overflows,
    );
  }

  @override
  double intrinsicWidth(
    RenderBox? child,
    double innerHeight, {
    required double horizontalPadding,
  }) {
    return expandedChildWidth + horizontalPadding;
  }

  @override
  bool operator ==(Object other) =>
      other is _ThresholdOverflowPolicy &&
      other.triggerWidth == triggerWidth &&
      other.expandedChildWidth == expandedChildWidth;

  @override
  int get hashCode =>
      Object.hash(_ThresholdOverflowPolicy, triggerWidth, expandedChildWidth);
}

/// The policy of a list drawn as an inline block ([inlineListOverflowBox]),
/// whose own width is shrink-to-fit.
///
/// The list needs the width that leaves each text in it readable
/// ([markdownLeastWidthOf]), at most [requiredWidth]. The child takes the width
/// offered while that covers the need, and scrolls otherwise, laid out at the
/// width it needs. An unbounded width is its max-content width.
final class _InlineListOverflowPolicy extends _OverflowWidthPolicy {
  const _InlineListOverflowPolicy({
    required this.requiredWidth,
    required this.leastTextWidth,
  });

  /// The width at which the list's deepest item keeps [leastTextWidth].
  final double requiredWidth;

  /// The least width nested text is given, unless its longest line is shorter.
  final double leastTextWidth;

  @override
  _ResolvedOverflowWidth resolve(
    RenderBox child,
    BoxConstraints parent, {
    required double horizontalPadding,
    bool computeOverflows = true,
  }) {
    // Read first and always: a width read from the texts below has to lay this
    // box out again when one of them changes, and an intrinsic width does.
    final double maxContent = child.getMaxIntrinsicWidth(double.infinity);
    final double availableWidth = parent.maxWidth.isFinite
        ? math.max(0.0, parent.maxWidth - horizontalPadding)
        : maxContent;
    double layoutWidth = availableWidth;
    if (horizontalOverflowExtent(requiredWidth, availableWidth) > 0.0) {
      final double needed = math.min(
        requiredWidth,
        markdownLeastWidthOf(child, leastTextWidth),
      );
      if (horizontalOverflowExtent(needed, availableWidth) > 0.0) {
        layoutWidth = needed;
      }
    }
    return (
      layoutWidth: layoutWidth,
      minChildWidth: layoutWidth,
      overflows: layoutWidth > availableWidth,
    );
  }

  @override
  double intrinsicWidth(
    RenderBox? child,
    double innerHeight, {
    required double horizontalPadding,
  }) {
    if (child == null) {
      return horizontalPadding;
    }
    return child.getMaxIntrinsicWidth(innerHeight) + horizontalPadding;
  }

  @override
  bool operator ==(Object other) =>
      other is _InlineListOverflowPolicy &&
      other.requiredWidth == requiredWidth &&
      other.leastTextWidth == leastTextWidth;

  @override
  int get hashCode =>
      Object.hash(_InlineListOverflowPolicy, requiredWidth, leastTextWidth);
}

/// Single-child box that scrolls content wider than its column sideways,
/// without mounting an inner `Scrollable` or `Viewport`.
///
/// The engine draws its code blocks in this box, and a builder (for example a
/// `MarkdownCodeBlockBuilder`) can draw a body wider than the column in it.
/// The box lays out [child] with unbounded width, so each line keeps its full
/// width and the box scrolls instead of wrapping. Under a bounded parent
/// width, [child] receives the box's padded inner width as `minWidth` (and
/// `0` under an unbounded parent), so content aligned to the end edge meets
/// that edge without widening intrinsic-width queries. Both
/// `minIntrinsicWidth` and `maxIntrinsicWidth` equal [child]'s unwrapped
/// max-content width plus horizontal padding, so a box inside a table cell
/// widens its column rather than wrapping.
///
/// The box takes the [textDirection] its [child] lays out in, defaulting to
/// the ambient [Directionality] when `null`, then [TextDirection.ltr].
///
/// While [child] fits, the box paints it with no clip layer, no scrollbar, no
/// focus node and no gesture recognizer. While [child] overflows, the box:
///
/// * clips [child] to its padded inner width;
/// * reserves clearance below [child] and draws a scrollbar there in the
///   colours and geometry of [theme], when [showScrollbar] is `true`;
/// * scrolls on trackpad pans, touch drags, horizontal and Shift-held wheel
///   events, and scrollbar thumb drags and track clicks;
/// * joins `Tab` focus traversal, draws the [theme]'s focus ring and scrolls
///   one keyboard step on ArrowLeft and ArrowRight while focused;
/// * exposes horizontal scroll semantics (scroll position, extent, and the
///   scroll-left and scroll-right actions) to assistive technology;
/// * scrolls a selection endpoint dragged or extended past either edge back
///   into view, so a drag selection autoscrolls the content;
/// * scrolls a descendant's rectangle into view when the descendant calls
///   [RenderObject.showOnScreen], as find reveals a match.
///
/// When [child] narrows, the scroll offset clamps to the new extent.
final class MarkdownHorizontalOverflowBox
    extends SingleChildRenderObjectWidget {
  /// Creates a box that lays out [child] with unbounded width and scrolls it
  /// sideways while it overflows.
  ///
  /// [theme] supplies the scrollbar colours and geometry, the keyboard step
  /// and the focus ring, and [showScrollbar] decides whether the box reserves
  /// scrollbar clearance and paints the scrollbar. Both are required because
  /// a `MarkdownView` installs no [MarkdownTheme] for its builders: pass the
  /// view's theme and its `renderOptions.horizontalScrollbar`, so the box
  /// matches the view that holds it.
  ///
  /// [padding] insets [child] inside the box, [textDirection] takes the text
  /// direction [child] lays out in (the ambient [Directionality] when `null`,
  /// then [TextDirection.ltr]), and [focusBorderRadius] rounds the focus ring.
  const MarkdownHorizontalOverflowBox({
    super.key,
    this.padding,
    this.textDirection,
    required this.theme,
    required this.showScrollbar,
    this.focusBorderRadius,
    required super.child,
  }) : _policy = const _UnboundedOverflowPolicy();

  const MarkdownHorizontalOverflowBox._withPolicy({
    super.key,
    this.padding,
    this.textDirection,
    required this.theme,
    required this.showScrollbar,
    this.focusBorderRadius,
    required this._policy,
    required super.child,
  });

  /// Optional padding around [child].
  final EdgeInsetsGeometry? padding;

  /// Optional resolved text direction anchoring overflow alignment.
  final TextDirection? textDirection;

  /// Theme supplying scrollbar colors, scrollbar geometry, and focus ring
  /// styling.
  final MarkdownThemeData theme;

  /// Whether to reserve bottom scrollbar clearance and paint the horizontal
  /// scrollbar while [child] overflows.
  final bool showScrollbar;

  /// Optional corner radius for the keyboard focus ring.
  final double? focusBorderRadius;

  final _OverflowWidthPolicy _policy;

  @override
  SingleChildRenderObjectElement createElement() =>
      _HorizontalOverflowElement(this);

  @override
  RenderBox createRenderObject(BuildContext context) {
    final TextDirection direction =
        textDirection ?? Directionality.maybeOf(context) ?? TextDirection.ltr;
    final _OverflowWidthPolicy policy = _policy;
    if (policy is _ThresholdOverflowPolicy ||
        policy is _FittingOverflowPolicy) {
      return _RenderNestedContainerOverflowBox(
        padding: padding,
        textDirection: direction,
        theme: theme,
        showScrollbar: showScrollbar,
        focusBorderRadius: focusBorderRadius,
        policy: policy,
      );
    }
    if (policy is _InlineListOverflowPolicy) {
      return _RenderInlineListOverflowBox(
        textDirection: direction,
        theme: theme,
        showScrollbar: showScrollbar,
        policy: policy,
      );
    }
    return RenderHorizontalOverflowBox._withPolicy(
      padding: padding,
      textDirection: direction,
      theme: theme,
      showScrollbar: showScrollbar,
      focusBorderRadius: focusBorderRadius,
      policy: policy,
    );
  }

  @override
  void updateRenderObject(
    BuildContext context,
    covariant RenderBox renderObject,
  ) {
    (renderObject as RenderHorizontalOverflowBox)
      ..padding = padding
      ..textDirection =
          textDirection ?? Directionality.maybeOf(context) ?? TextDirection.ltr
      ..theme = theme
      ..showScrollbar = showScrollbar
      ..focusBorderRadius = focusBorderRadius
      .._setPolicy(_policy);
  }
}

/// Builds the [MarkdownHorizontalOverflowBox] of a nested container: [child]
/// takes the available width while it meets [triggerWidth], and
/// [expandedChildWidth] below it, so a deep container scrolls at its own level
/// (see [resolveNestedContainerOverflowWidth]). Without [scrolls], [child] is
/// laid out as it would be with no box around it.
///
/// To a flow of floats the box is a container: while [child] fits, it hands
/// the floats it receives on to [child] and the floats [child] places on to
/// the blocks after it; while [child] scrolls, it lies below the floats that
/// reach it and contains the floats [child] places.
///
/// The box sits inside a widget of its own, which [key] keys, so the element
/// of a nested container's box is never reused for a box of another kind,
/// whose render object does not carry floats.
Widget nestedContainerOverflowBox({
  Key? key,
  TextDirection? textDirection,
  required MarkdownThemeData theme,
  required bool showScrollbar,
  bool scrolls = true,
  required double triggerWidth,
  required double expandedChildWidth,
  required Widget child,
}) {
  return _NestedContainerOverflow(
    key: key,
    child: MarkdownHorizontalOverflowBox._withPolicy(
      textDirection: textDirection,
      theme: theme,
      showScrollbar: showScrollbar,
      policy: scrolls
          ? _ThresholdOverflowPolicy(
              triggerWidth: triggerWidth,
              expandedChildWidth: expandedChildWidth,
            )
          : const _FittingOverflowPolicy(),
      child: child,
    ),
  );
}

/// The slot of a nested container's [MarkdownHorizontalOverflowBox]: a widget
/// of its own type, so the box's element, and with it its render object that
/// carries floats, is reused only for another nested container's box.
final class _NestedContainerOverflow extends StatelessWidget {
  const _NestedContainerOverflow({super.key, required this.child});

  final MarkdownHorizontalOverflowBox child;

  @override
  Widget build(BuildContext context) => child;
}

/// Builds a [MarkdownHorizontalOverflowBox] with the shrink-to-fit child-width
/// policy: [child] receives loose constraints up to the available width while
/// its max-content width fits, wraps between its min-content and max-content
/// widths, and scrolls sideways only when its min-content width exceeds the
/// available width.
MarkdownHorizontalOverflowBox shrinkToFitOverflowBox({
  Key? key,
  EdgeInsetsGeometry? padding,
  TextDirection? textDirection,
  required MarkdownThemeData theme,
  required bool showScrollbar,
  double? focusBorderRadius,
  required Widget child,
}) {
  return MarkdownHorizontalOverflowBox._withPolicy(
    key: key,
    padding: padding,
    textDirection: textDirection,
    theme: theme,
    showScrollbar: showScrollbar,
    focusBorderRadius: focusBorderRadius,
    policy: const _ShrinkToFitOverflowPolicy(),
    child: child,
  );
}

/// Builds the [MarkdownHorizontalOverflowBox] of a deep list drawn as an
/// inline block: the box is as wide as the list's max-content width, up to the
/// width its line offers, and scrolls the list sideways only when that width
/// is less than [requiredWidth] and leaves a text in the list less than both
/// its longest line and [leastTextWidth].
MarkdownHorizontalOverflowBox inlineListOverflowBox({
  TextDirection? textDirection,
  required MarkdownThemeData theme,
  required bool showScrollbar,
  required double requiredWidth,
  required double leastTextWidth,
  required Widget child,
}) {
  return MarkdownHorizontalOverflowBox._withPolicy(
    textDirection: textDirection,
    theme: theme,
    showScrollbar: showScrollbar,
    policy: _InlineListOverflowPolicy(
      requiredWidth: requiredWidth,
      leastTextWidth: leastTextWidth,
    ),
    child: child,
  );
}

/// Builds the [MarkdownHorizontalOverflowBox] that holds a table: [child]
/// shrinks to fit up to its max-content width under loose constraints and
/// scrolls sideways when its min-content width exceeds the column.
MarkdownHorizontalOverflowBox tableOverflowBox({
  Key? key,
  TextDirection? textDirection,
  required MarkdownThemeData theme,
  required bool showScrollbar,
  double? focusBorderRadius,
  required Widget child,
}) {
  return MarkdownHorizontalOverflowBox._withPolicy(
    key: key,
    textDirection: textDirection,
    theme: theme,
    showScrollbar: showScrollbar,
    focusBorderRadius: focusBorderRadius,
    policy: const _ShrinkToFitOverflowPolicy(),
    child: child,
  );
}

/// Resolves an unmodified arrow key down or repeat [event] to a physical
/// [AxisDirection] when movement on that axis is enabled, returning `null`
/// for key-up events, modified keys (Shift, Control, Meta, Alt), non-arrow
/// keys, and disabled axes.
AxisDirection? resolveBlockArrowKey(
  KeyEvent event, {
  required bool canMoveHorizontally,
  required bool canMoveVertically,
}) {
  if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
    return null;
  }
  final HardwareKeyboard kb = HardwareKeyboard.instance;
  if (kb.isShiftPressed ||
      kb.isControlPressed ||
      kb.isMetaPressed ||
      kb.isAltPressed) {
    return null;
  }
  final LogicalKeyboardKey key = event.logicalKey;
  if (canMoveHorizontally) {
    if (key == LogicalKeyboardKey.arrowLeft) {
      return AxisDirection.left;
    }
    if (key == LogicalKeyboardKey.arrowRight) {
      return AxisDirection.right;
    }
  }
  if (canMoveVertically) {
    if (key == LogicalKeyboardKey.arrowUp) {
      return AxisDirection.up;
    }
    if (key == LogicalKeyboardKey.arrowDown) {
      return AxisDirection.down;
    }
  }
  return null;
}

final class _HorizontalOverflowElement extends SingleChildRenderObjectElement {
  _HorizontalOverflowElement(super.widget);

  FocusNode? _focusNode;
  FocusAttachment? _focusAttachment;
  bool _hasKeyboardFocus = false;

  @override
  RenderHorizontalOverflowBox get renderObject =>
      super.renderObject as RenderHorizontalOverflowBox;

  @override
  void mount(Element? parent, Object? newSlot) {
    super.mount(parent, newSlot);
    renderObject._element = this;
  }

  @override
  void activate() {
    super.activate();
    renderObject._element = this;
    if (_focusAttachment != null) {
      _reparentFocusNode();
    }
  }

  @override
  void deactivate() {
    _focusAttachment?.detach();
    super.deactivate();
  }

  @override
  void unmount() {
    final RenderHorizontalOverflowBox ro = renderObject;
    ro._element = null;
    if (_focusNode != null) {
      ro.hasKeyboardFocus = false;
      ro.setKeyboardScrolling(false);
      ro._debugFocusNode = null;
      _disposeFocusNode();
    }
    super.unmount();
  }

  void _reparentFocusNode() {
    final FocusAttachment? attachment = _focusAttachment;
    if (attachment == null || !mounted) {
      return;
    }
    attachment.reparent(parent: Focus.maybeOf(this, createDependency: false));
  }

  void _handleOverflowStateChanged() {
    if (!mounted) {
      return;
    }
    final RenderHorizontalOverflowBox ro = renderObject;
    if (ro.isOverflowing) {
      FocusNode? node = _focusNode;
      if (node == null) {
        node = FocusNode(
          debugLabel: 'MarkdownHorizontalOverflowBox',
          onKeyEvent: _handleKeyEvent,
        );
        node.addListener(_handleFocusChange);
        _focusNode = node;
        _focusAttachment = node.attach(this, onKeyEvent: _handleKeyEvent);
        FocusManager.instance.addHighlightModeListener(
          _handleHighlightModeChange,
        );
        ro._debugFocusNode = node;
      } else {
        node.canRequestFocus = true;
      }
      _reparentFocusNode();
    } else {
      final FocusNode? node = _focusNode;
      if (node != null) {
        if (node.hasFocus) {
          node.unfocus();
        }
        node.canRequestFocus = false;
      }
      _hasKeyboardFocus = false;
      ro.hasKeyboardFocus = false;
      ro.setKeyboardScrolling(false);
    }
  }

  void _handleFocusChange() {
    if (!mounted) {
      return;
    }
    final RenderHorizontalOverflowBox ro = renderObject;
    final bool focused = _focusNode?.hasPrimaryFocus ?? false;
    if (!focused) {
      _clearKeyboardScrollingChain(ro);
    }
    final bool showRing =
        focused &&
        FocusManager.instance.highlightMode == FocusHighlightMode.traditional;
    if (_hasKeyboardFocus != showRing) {
      _hasKeyboardFocus = showRing;
      ro.hasKeyboardFocus = showRing;
    }
  }

  void _handleHighlightModeChange(FocusHighlightMode mode) {
    _handleFocusChange();
  }

  static double _signedScrollStep(
    RenderHorizontalOverflowBox box,
    AxisDirection direction,
  ) {
    final double step = box.theme.chromeMetrics.scrollbarKeyboardStep;
    final double rawDelta = direction == AxisDirection.right ? step : -step;
    return box.textDirection == TextDirection.rtl ? -rawDelta : rawDelta;
  }

  static bool _clearKeyboardScrollingChain(RenderHorizontalOverflowBox ro) {
    bool cleared = false;
    if (ro.isKeyboardScrolling) {
      ro.setKeyboardScrolling(false);
      cleared = true;
    }
    RenderObject? anc = ro.parent;
    while (anc != null && anc is! RenderSliver && anc is! RenderViewportBase) {
      if (anc is RenderHorizontalOverflowBox && anc.isKeyboardScrolling) {
        anc.setKeyboardScrolling(false);
        cleared = true;
      }
      anc = anc.parent;
    }
    return cleared;
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (!mounted) {
      return KeyEventResult.ignored;
    }
    final RenderHorizontalOverflowBox ro = renderObject;
    if (event is KeyUpEvent) {
      final LogicalKeyboardKey key = event.logicalKey;
      if (key == LogicalKeyboardKey.arrowLeft ||
          key == LogicalKeyboardKey.arrowRight) {
        return _clearKeyboardScrollingChain(ro)
            ? KeyEventResult.handled
            : KeyEventResult.ignored;
      }
      return KeyEventResult.ignored;
    }
    final AxisDirection? dir = resolveBlockArrowKey(
      event,
      canMoveHorizontally: ro.isOverflowing,
      canMoveVertically: false,
    );
    if (dir == null) {
      return KeyEventResult.ignored;
    }
    final double signedDelta = _signedScrollStep(ro, dir);
    if (ro._hasTravelInDirection(signedDelta)) {
      ro.setKeyboardScrolling(true);
      ro.scrollBy(signedDelta);
      return KeyEventResult.handled;
    }
    RenderObject? anc = ro.parent;
    while (anc != null && anc is! RenderSliver && anc is! RenderViewportBase) {
      if (anc is RenderHorizontalOverflowBox && anc.isOverflowing) {
        final double ancSignedDelta = _signedScrollStep(anc, dir);
        if (anc._hasTravelInDirection(ancSignedDelta)) {
          anc.setKeyboardScrolling(true);
          anc.scrollBy(ancSignedDelta);
          return KeyEventResult.handled;
        }
      }
      anc = anc.parent;
    }
    return KeyEventResult.handled;
  }

  void _disposeFocusNode() {
    final FocusNode? node = _focusNode;
    if (node == null) {
      return;
    }
    FocusManager.instance.removeHighlightModeListener(
      _handleHighlightModeChange,
    );
    node.removeListener(_handleFocusChange);
    _focusAttachment?.detach();
    _focusAttachment = null;
    node.dispose();
    _focusNode = null;
  }
}

/// RenderBox backing [MarkdownHorizontalOverflowBox].
final class RenderHorizontalOverflowBox extends RenderShiftedBox
    implements MarkdownLeastWidthBox, MouseTrackerAnnotation {
  /// Creates a [RenderHorizontalOverflowBox] using the unbounded child-width
  /// policy.
  RenderHorizontalOverflowBox({
    EdgeInsetsGeometry? padding,
    TextDirection textDirection = TextDirection.ltr,
    MarkdownThemeData theme = MarkdownThemeData.fallback,
    bool showScrollbar = true,
    double? focusBorderRadius,
  }) : this._withPolicy(
         padding: padding,
         textDirection: textDirection,
         theme: theme,
         showScrollbar: showScrollbar,
         focusBorderRadius: focusBorderRadius,
         policy: const _UnboundedOverflowPolicy(),
       );

  RenderHorizontalOverflowBox._withPolicy({
    EdgeInsetsGeometry? padding,
    TextDirection textDirection = TextDirection.ltr,
    MarkdownThemeData theme = MarkdownThemeData.fallback,
    bool showScrollbar = true,
    double? focusBorderRadius,
    required this._policy,
    // ignore: prefer_initializing_formals
  }) : _padding = padding,
       // ignore: prefer_initializing_formals
       _textDirection = textDirection,
       _resolvedPadding = _resolveInsets(padding, textDirection),
       // ignore: prefer_initializing_formals
       _theme = theme,
       // ignore: prefer_initializing_formals
       _showScrollbar = showScrollbar,
       // ignore: prefer_initializing_formals
       _focusBorderRadius = focusBorderRadius,
       super(null);

  static EdgeInsets? _resolveInsets(
    EdgeInsetsGeometry? padding,
    TextDirection direction,
  ) {
    if (padding == null) {
      return null;
    }
    return padding is EdgeInsets ? padding : padding.resolve(direction);
  }

  EdgeInsetsGeometry? _padding;
  TextDirection _textDirection;
  EdgeInsets? _resolvedPadding;
  MarkdownThemeData _theme;
  bool _showScrollbar;
  double? _focusBorderRadius;
  _OverflowWidthPolicy _policy;

  /// Whether the content shrinks to fit up to its max-content width, as a
  /// table does, instead of taking an unbounded width as a code block does.
  bool get shrinksToFit => _policy is _ShrinkToFitOverflowPolicy;

  static int _activeOverflowingBoxCount = 0;

  /// Ancestor-chain walks performed by horizontal-overflow selection helpers
  /// in debug builds.
  @visibleForTesting
  static int debugOverflowAncestorWalkCount = 0;

  /// Count of attached [RenderHorizontalOverflowBox]es currently overflowing.
  @visibleForTesting
  static int get debugActiveOverflowingBoxCount => _activeOverflowingBoxCount;

  double _scrollOffset = 0.0;
  double _maxScrollOffset = 0.0;
  bool _isOverflowing = false;
  bool _countedAsOverflowing = false;
  bool _overflowNotifyScheduled = false;
  bool _isPointerInside = false;
  bool _isScrollbarHovered = false;
  bool _isPanning = false;
  bool _isThumbDragging = false;
  bool _isKeyboardScrolling = false;
  bool _hasKeyboardFocus = false;
  bool _hasPendingContentPaint = false;
  bool _hasPendingScrollPaint = false;

  LayerHandle<ClipRectLayer>? _clipLayer;
  HorizontalOverflowPanRecognizer? _panRecognizer;
  ScrollbarThumbDragRecognizer? _thumbDragRecognizer;
  _HorizontalOverflowElement? _element;
  FocusNode? _debugFocusNode;

  /// Current text direction governing overflow anchoring and scroll sign.
  TextDirection get textDirection => _textDirection;

  /// Current theme supplying scrollbar colors, geometry, and focus styling.
  MarkdownThemeData get theme => _theme;

  /// Whether this box currently overflows horizontally.
  bool get isOverflowing => _isOverflowing;

  /// Whether keyboard ArrowLeft/ArrowRight scrolling is currently active.
  bool get isKeyboardScrolling => _isKeyboardScrolling;

  /// Leading visible content edge in box-local coordinates.
  double get visibleLeft => _padLeft;

  /// Trailing visible content edge in box-local coordinates.
  double get visibleRight =>
      hasSize ? math.max(_padLeft, size.width - _padRight) : _padLeft;

  /// Current horizontal scroll offset exposed for package tests.
  @visibleForTesting
  double get debugScrollOffset => _scrollOffset;

  /// Maximum horizontal scroll extent exposed for package tests.
  @visibleForTesting
  double get debugMaxScrollOffset => _maxScrollOffset;

  /// Whether this box currently overflows horizontally.
  @visibleForTesting
  bool get debugIsOverflowing => _isOverflowing;

  /// Number of lazily allocated gesture recognizers held by this box.
  @visibleForTesting
  int get debugRecognizerCount =>
      (_panRecognizer != null ? 1 : 0) + (_thumbDragRecognizer != null ? 1 : 0);

  /// Whether a composited clip layer is currently retained.
  @visibleForTesting
  bool get debugHasClipLayer => _clipLayer?.layer != null;

  /// Whether a `LayerHandle<ClipRectLayer>` has been allocated for this box.
  @visibleForTesting
  bool get debugHasClipLayerHandle => _clipLayer != null;

  /// Whether the element has allocated a [FocusNode] for this box.
  @visibleForTesting
  bool get debugHasFocusNode => _debugFocusNode != null;

  /// Whether the element's [FocusNode] currently allows keyboard focus.
  @visibleForTesting
  bool get debugCanRequestFocus => _debugFocusNode?.canRequestFocus ?? false;

  /// Whether this box is currently panning via trackpad or touch.
  @visibleForTesting
  bool get debugIsPanning => _isPanning;

  /// Whether the scrollbar thumb is currently being dragged.
  @visibleForTesting
  bool get debugIsThumbDragging => _isThumbDragging;

  /// Whether the pointer currently hovers the scrollbar band.
  @visibleForTesting
  bool get debugIsScrollbarHovered => _isScrollbarHovered;

  /// Whether keyboard scrolling is currently held active.
  @visibleForTesting
  bool get debugIsKeyboardScrolling => _isKeyboardScrolling;

  /// Whether this box currently paints its keyboard focus ring.
  @visibleForTesting
  bool get debugHasKeyboardFocus => _hasKeyboardFocus;

  @override
  void markNeedsPaint() {
    if (_maxScrollOffset > 0.0) {
      _hasPendingContentPaint = true;
    }
    super.markNeedsPaint();
  }

  void _markNeedsScrollPaint() {
    _hasPendingScrollPaint = true;
    super.markNeedsPaint();
  }

  set hasKeyboardFocus(bool value) {
    if (_hasKeyboardFocus == value) {
      return;
    }
    _hasKeyboardFocus = value;
    _markNeedsScrollPaint();
  }

  /// Sets whether keyboard ArrowLeft/ArrowRight scrolling is active,
  /// brightening the scrollbar while keys are held.
  void setKeyboardScrolling(bool value) {
    if (_isKeyboardScrolling == value) {
      return;
    }
    _isKeyboardScrolling = value;
    _markNeedsScrollPaint();
  }

  set padding(EdgeInsetsGeometry? value) {
    if (_padding == value) {
      return;
    }
    _padding = value;
    _resolvedPadding = _resolveInsets(value, _textDirection);
    markNeedsLayout();
  }

  set textDirection(TextDirection value) {
    if (_textDirection == value) {
      return;
    }
    _textDirection = value;
    _resolvedPadding = _resolveInsets(_padding, value);
    markNeedsLayout();
  }

  set theme(MarkdownThemeData value) {
    if (_theme == value) {
      return;
    }
    final MarkdownChromeMetrics oldCm = _theme.chromeMetrics;
    final MarkdownChromeMetrics newCm = value.chromeMetrics;
    final bool bandChanged =
        oldCm.scrollbarTopSpacing != newCm.scrollbarTopSpacing ||
        oldCm.scrollbarThickness != newCm.scrollbarThickness ||
        oldCm.scrollbarCrossAxisMargin != newCm.scrollbarCrossAxisMargin;
    _theme = value;
    if (bandChanged) {
      markNeedsLayout();
    } else if (_maxScrollOffset > 0.0) {
      markNeedsPaint();
    }
  }

  set showScrollbar(bool value) {
    if (_showScrollbar == value) {
      return;
    }
    _showScrollbar = value;
    if (!value) {
      _isPointerInside = false;
      _isScrollbarHovered = false;
      _isThumbDragging = false;
    }
    markNeedsLayout();
  }

  set focusBorderRadius(double? value) {
    if (_focusBorderRadius == value) {
      return;
    }
    _focusBorderRadius = value;
    if (_hasKeyboardFocus) {
      _markNeedsScrollPaint();
    }
  }

  void _setPolicy(_OverflowWidthPolicy value) {
    if (_policy == value) {
      return;
    }
    assert(
      (value is _ThresholdOverflowPolicy || value is _FittingOverflowPolicy) ==
          (this is _RenderNestedContainerOverflowBox),
      'A horizontal overflow box keeps the kind of its policy: only a nested '
      'container\'s box carries floats.',
    );
    assert(
      (value is _InlineListOverflowPolicy) ==
          (this is _RenderInlineListOverflowBox),
      'A horizontal overflow box keeps the kind of its policy: only an inline '
      'list\'s box reports the baseline of its last line.',
    );
    _policy = value;
    markNeedsLayout();
  }

  double get _padLeft => _resolvedPadding?.left ?? 0.0;
  double get _padRight => _resolvedPadding?.right ?? 0.0;
  double get _padTop => _resolvedPadding?.top ?? 0.0;
  double get _padBottom => _resolvedPadding?.bottom ?? 0.0;
  double get _hPad => _resolvedPadding?.horizontal ?? 0.0;
  double get _vPad => _resolvedPadding?.vertical ?? 0.0;

  double get _scrollbarBandExtent {
    final MarkdownChromeMetrics cm = _theme.chromeMetrics;
    return cm.scrollbarTopSpacing +
        cm.scrollbarThickness +
        cm.scrollbarCrossAxisMargin;
  }

  double get _viewportWidth =>
      hasSize ? math.max(0.0, size.width - _padLeft - _padRight) : 0.0;

  bool _isInScrollbarBand(Offset position) {
    if (!_showScrollbar || _maxScrollOffset <= 0.0 || !hasSize) {
      return false;
    }
    return position.dy >= size.height - _scrollbarBandExtent &&
        position.dy <= size.height &&
        position.dx >= 0.0 &&
        position.dx <= size.width;
  }

  double _childOffsetX(double childWidth) {
    if (_textDirection == TextDirection.rtl) {
      return size.width - _padRight - childWidth + _scrollOffset;
    }
    return _padLeft - _scrollOffset;
  }

  bool _hasOverflowingAncestor() {
    RenderObject? node = parent;
    while (node != null &&
        node is! RenderSliver &&
        node is! RenderViewportBase) {
      if (node is RenderHorizontalOverflowBox && node._maxScrollOffset > 0.0) {
        return true;
      }
      node = node.parent;
    }
    return false;
  }

  bool _hasTravelInDirection(double scrollDelta) {
    if (scrollDelta > 0.0) {
      return _scrollOffset < _maxScrollOffset - precisionErrorTolerance;
    }
    if (scrollDelta < 0.0) {
      return _scrollOffset > precisionErrorTolerance;
    }
    return false;
  }

  bool _setScrollOffset(double value) {
    final double next = value.clamp(0.0, _maxScrollOffset);
    if ((next - _scrollOffset).abs() <= precisionErrorTolerance &&
        (next != 0.0 && next != _maxScrollOffset)) {
      return false;
    }
    if (next == _scrollOffset) {
      return false;
    }
    _scrollOffset = next;
    final RenderBox? c = child;
    if (c != null) {
      final BoxParentData data = c.parentData! as BoxParentData;
      data.offset = Offset(_childOffsetX(c.size.width), data.offset.dy);
    }
    _markNeedsScrollPaint();
    markNeedsSemanticsUpdate();
    return true;
  }

  /// Advances horizontal scroll offset by [delta], clamped to
  /// `[0.0, _maxScrollOffset]`.
  bool scrollBy(double delta) => _setScrollOffset(_scrollOffset + delta);

  /// Scrolls horizontally so [targetLocal] (in this box's local coordinates)
  /// lies inside `[visibleLeft, visibleRight]`.
  bool scrollRectIntoViewHorizontally(Rect targetLocal) {
    if (_maxScrollOffset <= 0.0 || !hasSize) {
      return false;
    }
    final double visLeft = visibleLeft;
    final double visRight = visibleRight;
    final double visWidth = visRight - visLeft;
    double shiftX = 0.0;
    if (_textDirection == TextDirection.rtl) {
      if (targetLocal.width > visWidth || targetLocal.right > visRight) {
        shiftX = visRight - targetLocal.right;
      } else if (targetLocal.left < visLeft) {
        shiftX = visLeft - targetLocal.left;
      }
      if (shiftX == 0.0) {
        return false;
      }
      return _setScrollOffset(_scrollOffset + shiftX);
    }
    if (targetLocal.width > visWidth || targetLocal.left < visLeft) {
      shiftX = visLeft - targetLocal.left;
    } else if (targetLocal.right > visRight) {
      shiftX = visRight - targetLocal.right;
    }
    if (shiftX == 0.0) {
      return false;
    }
    return _setScrollOffset(_scrollOffset - shiftX);
  }

  void _syncOverflowingCount() {
    final bool shouldCount = attached && _isOverflowing;
    if (shouldCount == _countedAsOverflowing) {
      return;
    }
    _countedAsOverflowing = shouldCount;
    if (shouldCount) {
      _activeOverflowingBoxCount++;
    } else {
      _activeOverflowingBoxCount--;
      assert(_activeOverflowingBoxCount >= 0);
    }
  }

  void _updateOverflowMetrics(double maxScroll) {
    if (maxScroll <= 0.0 &&
        !_isOverflowing &&
        _maxScrollOffset == 0.0 &&
        _scrollOffset == 0.0) {
      return;
    }
    final bool nextOverflowing = maxScroll > 0.0;
    final double nextOffset = _scrollOffset.clamp(0.0, maxScroll);
    final bool changed =
        nextOverflowing != _isOverflowing ||
        maxScroll != _maxScrollOffset ||
        nextOffset != _scrollOffset;
    final bool overflowToggled = nextOverflowing != _isOverflowing;
    _maxScrollOffset = maxScroll;
    _scrollOffset = nextOffset;
    _isOverflowing = nextOverflowing;
    if (!nextOverflowing) {
      if (_clipLayer != null) {
        _clipLayer!.layer = null;
        _clipLayer = null;
      }
      _isPointerInside = false;
      _isScrollbarHovered = false;
      _isPanning = false;
      _isThumbDragging = false;
      _isKeyboardScrolling = false;
    }
    if (overflowToggled) {
      _syncOverflowingCount();
    }
    if (changed) {
      markNeedsSemanticsUpdate();
    }
    if (overflowToggled) {
      _scheduleOverflowStateNotification();
    }
  }

  void _scheduleOverflowStateNotification() {
    if (_overflowNotifyScheduled) {
      return;
    }
    _overflowNotifyScheduled = true;
    SchedulerBinding.instance.addPostFrameCallback((Duration _) {
      _overflowNotifyScheduled = false;
      if (!attached) {
        return;
      }
      _element?._handleOverflowStateChanged();
    });
  }

  HorizontalOverflowPanRecognizer _ensurePanRecognizer() {
    return _panRecognizer ??= HorizontalOverflowPanRecognizer(
      canClaimHorizontal: (double panDeltaDx) {
        if (_maxScrollOffset <= 0.0) {
          return false;
        }
        final double scrollDelta = _textDirection == TextDirection.rtl
            ? panDeltaDx
            : -panDeltaDx;
        if (_hasTravelInDirection(scrollDelta)) {
          return true;
        }
        return !_hasOverflowingAncestor();
      },
      onPanDelta: (double dx) {
        final double scrollDelta = _textDirection == TextDirection.rtl
            ? dx
            : -dx;
        _setScrollOffset(_scrollOffset + scrollDelta);
      },
      onPanActiveChanged: (bool active) {
        if (_isPanning != active) {
          _isPanning = active;
          if (attached) {
            _markNeedsScrollPaint();
          }
        }
      },
    );
  }

  ScrollbarThumbDragRecognizer _ensureThumbDragRecognizer() {
    return _thumbDragRecognizer ??= ScrollbarThumbDragRecognizer(
      onDown: _handleScrollbarDown,
      onThumbDragDelta: _handleScrollbarThumbDrag,
      onThumbDragEnd: () {
        if (_isThumbDragging) {
          _isThumbDragging = false;
          if (attached) {
            _markNeedsScrollPaint();
          }
        }
      },
    );
  }

  bool _handleScrollbarDown(Offset localPosition) {
    if (_maxScrollOffset <= 0.0 || !hasSize) {
      return false;
    }
    final double bandExtent = _scrollbarBandExtent;
    final Rect bandRect = Rect.fromLTWH(
      0.0,
      size.height - bandExtent,
      size.width,
      bandExtent,
    );
    final HorizontalScrollbarMetrics metrics =
        HorizontalScrollbarMetrics.compute(
          bandRect: bandRect,
          viewportWidth: _viewportWidth,
          maxScrollOffset: _maxScrollOffset,
          scrollOffset: _scrollOffset,
          textDirection: _textDirection,
          chromeMetrics: _theme.chromeMetrics,
        );
    final double localX = localPosition.dx;
    if (localX >= metrics.thumbLeft && localX <= metrics.thumbRight) {
      if (!_isThumbDragging) {
        _isThumbDragging = true;
        _markNeedsScrollPaint();
      }
      return true;
    }
    final bool isRtl = _textDirection == TextDirection.rtl;
    final bool moveThumbRight = localX > metrics.thumbRight;
    final double pageStep = 0.8 * _viewportWidth;
    final double delta = (isRtl ? !moveThumbRight : moveThumbRight)
        ? pageStep
        : -pageStep;
    _setScrollOffset(_scrollOffset + delta);
    return false;
  }

  void _handleScrollbarThumbDrag(double dx) {
    if (_maxScrollOffset <= 0.0 || !hasSize) {
      return;
    }
    final double bandExtent = _scrollbarBandExtent;
    final Rect bandRect = Rect.fromLTWH(
      0.0,
      size.height - bandExtent,
      size.width,
      bandExtent,
    );
    final HorizontalScrollbarMetrics metrics =
        HorizontalScrollbarMetrics.compute(
          bandRect: bandRect,
          viewportWidth: _viewportWidth,
          maxScrollOffset: _maxScrollOffset,
          scrollOffset: _scrollOffset,
          textDirection: _textDirection,
          chromeMetrics: _theme.chromeMetrics,
        );
    if (metrics.thumbTravel <= 0.0) {
      return;
    }
    final double rawDelta = (dx / metrics.thumbTravel) * _maxScrollOffset;
    final double signedDelta = _textDirection == TextDirection.rtl
        ? -rawDelta
        : rawDelta;
    _setScrollOffset(_scrollOffset + signedDelta);
  }

  @override
  MouseCursor get cursor => (_isScrollbarHovered || _isThumbDragging)
      ? SystemMouseCursors.basic
      : MouseCursor.defer;

  @override
  PointerEnterEventListener? get onEnter => _handleMouseEnter;

  @override
  PointerExitEventListener? get onExit => _handleMouseExit;

  @override
  bool get validForMouseTracker =>
      attached && _maxScrollOffset > 0.0 && _showScrollbar;

  void _handleMouseEnter(PointerEvent event) {
    final bool inBand = _isInScrollbarBand(event.localPosition);
    if (!_isPointerInside || _isScrollbarHovered != inBand) {
      _isPointerInside = true;
      _isScrollbarHovered = inBand;
      if (attached) {
        _markNeedsScrollPaint();
      }
    }
  }

  void _handleMouseExit(PointerEvent event) {
    if (_isPointerInside || _isScrollbarHovered) {
      _isPointerInside = false;
      _isScrollbarHovered = false;
      if (attached) {
        _markNeedsScrollPaint();
      }
    }
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _syncOverflowingCount();
  }

  @override
  void detach() {
    if (_isOverflowing || _clipLayer != null) {
      _isPointerInside = false;
      _isScrollbarHovered = false;
      _isPanning = false;
      _isThumbDragging = false;
      _isKeyboardScrolling = false;
      _hasPendingContentPaint = false;
      _hasPendingScrollPaint = false;
      _clipLayer?.layer = null;
      _clipLayer = null;
    }
    super.detach();
    _syncOverflowingCount();
  }

  @override
  void dispose() {
    _element = null;
    _debugFocusNode = null;
    if (_clipLayer != null) {
      _clipLayer!.layer = null;
      _clipLayer = null;
    }
    _panRecognizer?.dispose();
    _panRecognizer = null;
    _thumbDragRecognizer?.dispose();
    _thumbDragRecognizer = null;
    _syncOverflowingCount();
    super.dispose();
  }

  @override
  double computeMinIntrinsicWidth(double height) {
    final double innerH = height.isFinite
        ? math.max(0.0, height - _vPad)
        : double.infinity;
    return _policy.minIntrinsicWidth(child, innerH, horizontalPadding: _hPad);
  }

  @override
  double computeMaxIntrinsicWidth(double height) {
    final double innerH = height.isFinite
        ? math.max(0.0, height - _vPad)
        : double.infinity;
    return _policy.intrinsicWidth(child, innerH, horizontalPadding: _hPad);
  }

  /// The box scrolls whatever does not fit it, so its content needs no more
  /// than the least width of a text.
  @override
  double leastWidthFor(double leastTextWidth) =>
      math.min(getMaxIntrinsicWidth(double.infinity), leastTextWidth);

  _ResolvedOverflowWidth _resolveForWidth(RenderBox c, double width) {
    return _policy.resolve(
      c,
      BoxConstraints(maxWidth: width),
      horizontalPadding: _hPad,
    );
  }

  double _extraBottomFor(bool overflows) {
    if (!overflows || !_showScrollbar) {
      return 0.0;
    }
    return math.max(0.0, _scrollbarBandExtent - _padBottom);
  }

  @override
  double computeMinIntrinsicHeight(double width) {
    final RenderBox? c = child;
    final double vPad = _vPad;
    if (c == null) {
      return vPad;
    }
    final _ResolvedOverflowWidth resolved = _resolveForWidth(c, width);
    return c.getMinIntrinsicHeight(resolved.layoutWidth) +
        vPad +
        _extraBottomFor(resolved.overflows);
  }

  @override
  double computeMaxIntrinsicHeight(double width) {
    final RenderBox? c = child;
    final double vPad = _vPad;
    if (c == null) {
      return vPad;
    }
    final _ResolvedOverflowWidth resolved = _resolveForWidth(c, width);
    return c.getMaxIntrinsicHeight(resolved.layoutWidth) +
        vPad +
        _extraBottomFor(resolved.overflows);
  }

  BoxConstraints _childConstraints(RenderBox c, BoxConstraints parent) {
    final _ResolvedOverflowWidth resolved = _policy.resolve(
      c,
      parent,
      horizontalPadding: _hPad,
      computeOverflows: false,
    );
    if (resolved.minChildWidth == 0.0 &&
        !resolved.layoutWidth.isFinite &&
        parent.minHeight == 0.0 &&
        !parent.maxHeight.isFinite) {
      return const BoxConstraints();
    }
    final double vPad = _vPad;
    final double minH = math.max(0.0, parent.minHeight - vPad);
    final double maxH = parent.maxHeight.isFinite
        ? math.max(0.0, parent.maxHeight - vPad)
        : double.infinity;
    return BoxConstraints(
      minWidth: resolved.minChildWidth,
      maxWidth: resolved.layoutWidth,
      minHeight: minH,
      maxHeight: maxH,
    );
  }

  @override
  double? computeDryBaseline(
    covariant BoxConstraints constraints,
    TextBaseline baseline,
  ) {
    final RenderBox? c = child;
    if (c == null) {
      return null;
    }
    final double? result = c.getDryBaseline(
      _childConstraints(c, constraints),
      baseline,
    );
    return result == null ? null : result + _padTop;
  }

  @override
  Size computeDryLayout(covariant BoxConstraints constraints) {
    final RenderBox? c = child;
    final double hPad = _hPad;
    final double vPad = _vPad;
    if (c == null) {
      return constraints.constrain(Size(hPad, vPad));
    }
    final Size dry = c.getDryLayout(_childConstraints(c, constraints));
    final double totalW = dry.width + hPad;
    final double constrainedW = constraints.constrainWidth(totalW);
    final double maxScroll = horizontalOverflowExtent(totalW, constrainedW);
    final double extraBottom = _extraBottomFor(maxScroll > 0.0);
    return constraints.constrain(Size(totalW, dry.height + vPad + extraBottom));
  }

  @override
  void performLayout() {
    final RenderBox? c = child;
    final EdgeInsets? pad = _resolvedPadding;
    final double hPad = pad?.horizontal ?? 0.0;
    final double vPad = pad?.vertical ?? 0.0;
    if (c == null) {
      size = constraints.constrain(Size(hPad, vPad));
      _updateOverflowMetrics(0.0);
      return;
    }
    c.layout(_childConstraints(c, constraints), parentUsesSize: true);
    final double childW = c.size.width;
    final double totalW = childW + hPad;
    final double constrainedW = constraints.constrainWidth(totalW);
    final double maxScroll = horizontalOverflowExtent(totalW, constrainedW);
    final double padTop = pad?.top ?? 0.0;
    final double extraBottom = _extraBottomFor(maxScroll > 0.0);
    final double totalH = c.size.height + vPad + extraBottom;
    size = constraints.constrain(Size(totalW, totalH));
    _updateOverflowMetrics(maxScroll);
    final double dx = _childOffsetX(childW);
    (c.parentData! as BoxParentData).offset = (dx == 0.0 && padTop == 0.0)
        ? Offset.zero
        : Offset(dx, padTop);
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    if (_maxScrollOffset > 0.0 &&
        _showScrollbar &&
        _isInScrollbarBand(position)) {
      return false;
    }
    return super.hitTestChildren(result, position: position);
  }

  @override
  bool hitTestSelf(Offset position) => _maxScrollOffset > 0.0;

  void _updateMouseHoverState(Offset localPosition) {
    final bool inside = hasSize && paintBounds.contains(localPosition);
    final bool inBand = inside && _isInScrollbarBand(localPosition);
    if (_isPointerInside != inside || _isScrollbarHovered != inBand) {
      _isPointerInside = inside;
      _isScrollbarHovered = inBand;
      _markNeedsScrollPaint();
    }
  }

  @override
  void handleEvent(PointerEvent event, HitTestEntry entry) {
    if (_maxScrollOffset <= 0.0) {
      return;
    }
    if (event is PointerHoverEvent) {
      _updateMouseHoverState(event.localPosition);
      return;
    }
    if (event is PointerMoveEvent) {
      if (event.kind == PointerDeviceKind.mouse) {
        _updateMouseHoverState(event.localPosition);
      }
      return;
    }
    if (event is PointerUpEvent) {
      if (event.kind == PointerDeviceKind.mouse) {
        _updateMouseHoverState(event.localPosition);
      } else if (_isPointerInside || _isScrollbarHovered) {
        _isPointerInside = false;
        _isScrollbarHovered = false;
        _markNeedsScrollPaint();
      }
      return;
    }
    if (event is PointerCancelEvent) {
      if (event.kind != PointerDeviceKind.mouse &&
          (_isPointerInside || _isScrollbarHovered)) {
        _isPointerInside = false;
        _isScrollbarHovered = false;
        _markNeedsScrollPaint();
      }
      return;
    }
    if (event is PointerPanZoomStartEvent) {
      _ensurePanRecognizer().addPointerPanZoom(event);
      return;
    }
    if (event is PointerDownEvent) {
      if (_showScrollbar && _isInScrollbarBand(event.localPosition)) {
        if (!_isPointerInside || !_isScrollbarHovered) {
          _isPointerInside = true;
          _isScrollbarHovered = true;
          _markNeedsScrollPaint();
        }
        _ensureThumbDragRecognizer().addPointer(event);
        return;
      }
      if (event.kind == PointerDeviceKind.mouse) {
        _updateMouseHoverState(event.localPosition);
      }
      if (event.kind == PointerDeviceKind.touch ||
          event.kind == PointerDeviceKind.stylus ||
          event.kind == PointerDeviceKind.invertedStylus) {
        _ensurePanRecognizer().addPointer(event);
      }
      return;
    }
    if (event is PointerScrollEvent) {
      final ({double dx, double dy}) eff = resolveEffectiveWheelDelta(
        event.scrollDelta,
      );
      if (eff.dx == 0.0 || eff.dx.abs() < eff.dy.abs()) {
        return;
      }
      final double signedDelta = _textDirection == TextDirection.rtl
          ? -eff.dx
          : eff.dx;
      if (!_hasTravelInDirection(signedDelta) && _hasOverflowingAncestor()) {
        return;
      }
      GestureBinding.instance.pointerSignalResolver.register(event, (
        PointerSignalEvent resolved,
      ) {
        if (!attached || _maxScrollOffset <= 0.0) {
          return;
        }
        _setScrollOffset(_scrollOffset + signedDelta);
      });
    }
  }

  @override
  void showOnScreen({
    RenderObject? descendant,
    Rect? rect,
    Duration duration = Duration.zero,
    Curve curve = Curves.ease,
  }) {
    if (_maxScrollOffset > 0.0 && descendant != null && hasSize) {
      final Rect sourceRect = rect ?? descendant.paintBounds;
      final Rect targetLocal = MatrixUtils.transformRect(
        descendant.getTransformTo(this),
        sourceRect,
      );
      scrollRectIntoViewHorizontally(targetLocal);
    }
    super.showOnScreen(
      descendant: descendant,
      rect: rect,
      duration: duration,
      curve: curve,
    );
  }

  @override
  void describeSemanticsConfiguration(SemanticsConfiguration config) {
    super.describeSemanticsConfiguration(config);
    if (_maxScrollOffset <= 0.0) {
      return;
    }
    final bool isRtl = _textDirection == TextDirection.rtl;
    config
      ..isSemanticBoundary = true
      ..explicitChildNodes = true
      ..hasImplicitScrolling = true
      ..textDirection = _textDirection
      ..scrollExtentMin = 0.0
      ..scrollPosition = _scrollOffset
      ..scrollExtentMax = _maxScrollOffset;
    final bool canScrollPhysicallyLeft = isRtl
        ? _scrollOffset > precisionErrorTolerance
        : _scrollOffset < _maxScrollOffset - precisionErrorTolerance;
    final bool canScrollPhysicallyRight = isRtl
        ? _scrollOffset < _maxScrollOffset - precisionErrorTolerance
        : _scrollOffset > precisionErrorTolerance;
    final double pageStep = 0.8 * _viewportWidth;
    if (canScrollPhysicallyLeft) {
      config.onScrollLeft = () {
        _setScrollOffset(_scrollOffset + (isRtl ? -pageStep : pageStep));
      };
    }
    if (canScrollPhysicallyRight) {
      config.onScrollRight = () {
        _setScrollOffset(_scrollOffset + (isRtl ? pageStep : -pageStep));
      };
    }
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (_maxScrollOffset <= 0.0) {
      _hasPendingContentPaint = false;
      _hasPendingScrollPaint = false;
      super.paint(context, offset);
      return;
    }
    final bool scrollOnly = _hasPendingScrollPaint && !_hasPendingContentPaint;
    _hasPendingContentPaint = false;
    _hasPendingScrollPaint = false;
    final LayerHandle<ClipRectLayer> clipHandle = _clipLayer ??=
        LayerHandle<ClipRectLayer>();
    clipHandle.layer = context.pushClipRect(
      needsCompositing,
      offset,
      Offset.zero & size,
      scrollOnly
          ? (PaintingContext ctx, Offset off) =>
                paintInsideHorizontalScroll(() => super.paint(ctx, off))
          : super.paint,
      oldLayer: clipHandle.layer,
    );
    if (_showScrollbar) {
      final double bandExtent = _scrollbarBandExtent;
      final Rect bandRect = Rect.fromLTWH(
        offset.dx,
        offset.dy + size.height - bandExtent,
        size.width,
        bandExtent,
      );
      paintHorizontalScrollbar(
        canvas: context.canvas,
        bandRect: bandRect,
        viewportWidth: _viewportWidth,
        maxScrollOffset: _maxScrollOffset,
        scrollOffset: _scrollOffset,
        textDirection: _textDirection,
        theme: _theme,
        isActive: _isPointerInside || _isPanning || _isKeyboardScrolling,
        isTrackVisible: _isScrollbarHovered || _isThumbDragging,
        isDragging: _isThumbDragging,
      );
    }
    if (_hasKeyboardFocus) {
      final MarkdownChromeMetrics cm = _theme.chromeMetrics;
      final double bw = cm.focusBorderWidth;
      if (themeDrawsLine(bw)) {
        final double radius = _focusBorderRadius ?? cm.focusBorderRadius;
        final Rect ringRect = (offset & size).deflate(bw * 0.5);
        final Paint ringPaint = Paint()
          ..color = _theme.accent
          ..style = PaintingStyle.stroke
          ..strokeWidth = bw;
        context.canvas.drawRRect(
          RRect.fromRectAndRadius(ringRect, Radius.circular(radius)),
          ringPaint,
        );
      }
    }
  }
}

/// How a nested container's box lays its child out in a flow of floats: its
/// size, where its child goes and the constraints it is laid out under, the
/// floats it hands on, how far its child scrolls, and whether its child scrolls and contains floats of its own.
typedef _NestedFlowLayout = ({
  Size size,
  Offset childOffset,
  BoxConstraints childConstraints,
  FloatExclusions placed,
  double maxScroll,
  bool scrolls,
  bool containsFloats,
});

/// The render box of an inline list's [MarkdownHorizontalOverflowBox]
/// ([inlineListOverflowBox]), which reports the baseline of the list's last
/// line, the one its inline block is placed on the run by.
final class _RenderInlineListOverflowBox extends RenderHorizontalOverflowBox
    implements MarkdownLastBaselineBox {
  _RenderInlineListOverflowBox({
    required super.textDirection,
    required super.theme,
    required super.showScrollbar,
    required _InlineListOverflowPolicy policy,
  }) : super._withPolicy(policy: policy);

  @override
  double? get lastAlphabeticBaseline {
    final RenderBox? child = this.child;
    final double? last = child == null ? null : markdownLastBaselineOf(child);
    return last == null
        ? null
        : (child!.parentData! as BoxParentData).offset.dy + last;
  }

  @override
  double? computeDryLastAlphabeticBaseline(BoxConstraints constraints) {
    final RenderBox? child = this.child;
    final double? last = child == null
        ? null
        : markdownDryLastBaselineOf(
            child,
            _childConstraints(child, constraints),
          );
    return last == null ? null : _padTop + last;
  }
}

/// The render box of a nested container's [MarkdownHorizontalOverflowBox]
/// ([nestedContainerOverflowBox]), which carries floats as the container it
/// holds does.
///
/// Under [MarkdownFlowConstraints] of a bounded width:
///
/// * while its child fits the width, the box lays the child out beside the
///   floats it receives, moved by its padding ([layoutFlowChild]), and hands
///   the floats the child places on ([placedFloats]), so the lines of a
///   container nested deep lie beside a float as those of one nested less
///   deep do;
/// * while its child is wider than the width and scrolls, the box is a
///   scroll container, which establishes a block formatting context (CSS 2.1
///   §9.4.1): the child is laid out under constraints that carry no floats,
///   so a float inside places itself and scrolls with the child; the box
///   grows to contain those floats and hands none on; and the child starts
///   below the floats that cross the box, since it is too wide to go beside
///   them.
///
/// Under any other constraints it lays its child out as every horizontal
/// overflow box does. Its dry layout answers the same flow, and records the
/// floats it hands on ([getDryPlacedFloats]).
final class _RenderNestedContainerOverflowBox
    extends RenderHorizontalOverflowBox
    implements MarkdownFlowBox {
  _RenderNestedContainerOverflowBox({
    super.padding,
    required super.textDirection,
    required super.theme,
    required super.showScrollbar,
    super.focusBorderRadius,
    required super.policy,
  }) : super._withPolicy();

  final DryPlacedFloats _dryFloats = DryPlacedFloats();

  FloatExclusions _placedFloats = FloatExclusions.none;

  /// Whether the child scrolls and placed floats of its own, which the box
  /// contains.
  bool _containsFloats = false;

  @override
  FloatExclusions get placedFloats => _placedFloats;

  @override
  FloatExclusions getDryPlacedFloats(BoxConstraints constraints) =>
      _dryFloats.read(this, constraints);

  @override
  double get firstLineStartInset {
    final RenderBox? child = this.child;
    if (child == null || isOverflowing) {
      return 0.0;
    }
    final RenderBox flow = flowChildOf(child);
    return flow is MarkdownFlowBox
        ? (flow as MarkdownFlowBox).firstLineStartInset
        : 0.0;
  }

  @override
  void markNeedsLayout() {
    _dryFloats.clear();
    super.markNeedsLayout();
  }

  /// Whether [constraints] are a flow's of a bounded width, which the box
  /// lays its child out in as a flow container.
  static bool _inFlow(BoxConstraints constraints) =>
      constraints is MarkdownFlowConstraints && constraints.hasBoundedWidth;

  /// Lays [child] out in the flow of [constraints], or with [dry] measures
  /// it without laying anything out.
  _NestedFlowLayout _layoutInFlow(
    RenderBox child,
    MarkdownFlowConstraints constraints, {
    required bool dry,
  }) {
    final BoxConstraints inner = _childConstraints(child, constraints);
    final bool scrolls = _policy
        .resolve(child, constraints, horizontalPadding: _hPad)
        .overflows;
    if (!scrolls) {
      final FlowChildLayout laid = layoutFlowChild(
        child,
        constraints: inner,
        exclusions: constraints.exclusions,
        left: _padLeft,
        top: _padTop,
        textDirection: textDirection,
        dry: dry,
      );
      final double totalW = inner.maxWidth + _hPad;
      return (
        size: constraints.constrain(
          Size(totalW, laid.offset.dy + laid.size.height + _padBottom),
        ),
        childOffset: laid.offset,
        childConstraints: laid.constraints,
        placed: laid.placed,
        maxScroll: horizontalOverflowExtent(
          totalW,
          constraints.constrainWidth(totalW),
        ),
        scrolls: false,
        containsFloats: false,
      );
    }
    final MarkdownFlowConstraints contained = MarkdownFlowConstraints.from(
      inner,
      exclusions: FloatExclusions.none,
    );
    final RenderBox flow = flowChildOf(child);
    final Size childSize;
    final FloatExclusions own;
    if (dry) {
      childSize = child.getDryLayout(contained);
      own = flow is MarkdownFlowBox
          ? (flow as MarkdownFlowBox).getDryPlacedFloats(contained)
          : FloatExclusions.none;
    } else {
      child.layout(contained, parentUsesSize: true);
      childSize = child.size;
      own = flow is MarkdownFlowBox
          ? (flow as MarkdownFlowBox).placedFloats
          : FloatExclusions.none;
    }
    double contentW = childSize.width;
    double contentH = childSize.height;
    for (final FloatExclusion float in own.floats) {
      contentW = math.max(contentW, float.marginRect.right);
      contentH = math.max(contentH, float.marginRect.bottom);
    }
    final double totalW = contentW + _hPad;
    final double width = constraints.constrainWidth(totalW);
    final double maxScroll = horizontalOverflowExtent(totalW, width);
    final double boxH = contentH + _vPad + _extraBottomFor(maxScroll > 0.0);
    final FloatBand band = nextBandFor(
      constraints.exclusions,
      top: 0.0,
      height: boxH,
      width: width,
      minWidth: width,
    );
    return (
      size: constraints.constrain(Size(totalW, band.top + boxH)),
      childOffset: Offset(_padLeft, band.top + _padTop),
      childConstraints: contained,
      placed: FloatExclusions.none,
      maxScroll: maxScroll,
      scrolls: true,
      containsFloats: !own.isEmpty,
    );
  }

  @override
  void performLayout() {
    final BoxConstraints constraints = this.constraints;
    final RenderBox? child = this.child;
    if (child == null || !_inFlow(constraints)) {
      _placedFloats = FloatExclusions.none;
      _containsFloats = false;
      super.performLayout();
      return;
    }
    final _NestedFlowLayout laid = _layoutInFlow(
      child,
      constraints as MarkdownFlowConstraints,
      dry: false,
    );
    size = laid.size;
    _updateOverflowMetrics(laid.maxScroll);
    _placedFloats = laid.placed;
    _containsFloats = laid.containsFloats;
    (child.parentData! as BoxParentData).offset = laid.scrolls
        ? Offset(_childOffsetX(child.size.width), laid.childOffset.dy)
        : laid.childOffset;
  }

  @override
  Size computeDryLayout(covariant BoxConstraints constraints) {
    final RenderBox? child = this.child;
    if (child == null || !_inFlow(constraints)) {
      return super.computeDryLayout(constraints);
    }
    final _NestedFlowLayout laid = _layoutInFlow(
      child,
      constraints as MarkdownFlowConstraints,
      dry: true,
    );
    _dryFloats.record(constraints, laid.placed);
    return laid.size;
  }

  @override
  double? computeDryBaseline(
    covariant BoxConstraints constraints,
    TextBaseline baseline,
  ) {
    final RenderBox? child = this.child;
    if (child == null || !_inFlow(constraints)) {
      return super.computeDryBaseline(constraints, baseline);
    }
    final _NestedFlowLayout laid = _layoutInFlow(
      child,
      constraints as MarkdownFlowConstraints,
      dry: true,
    );
    final double? result = child.getDryBaseline(
      laid.childConstraints,
      baseline,
    );
    return result == null ? null : result + laid.childOffset.dy;
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    final RenderBox? child = this.child;
    if (child != null && _containsFloats && !_isInScrollbarBand(position)) {
      final Offset offset = (child.parentData! as BoxParentData).offset;
      if (result.addWithPaintOffset(
        offset: offset,
        position: position,
        hitTest: (BoxHitTestResult result, Offset local) =>
            hitTestRowFloats(result, row: child, position: local),
      )) {
        return true;
      }
    }
    return super.hitTestChildren(result, position: position);
  }
}
