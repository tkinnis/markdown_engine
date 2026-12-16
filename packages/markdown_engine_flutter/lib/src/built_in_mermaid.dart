import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart' show RenderMouseRegion;
import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:flutter/services.dart'
    show
        Clipboard,
        ClipboardData,
        HardwareKeyboard,
        KeyDownEvent,
        LogicalKeyboardKey,
        PointerEnterEventListener,
        PointerExitEventListener;
import 'package:flutter/widgets.dart';
import 'package:markdown_engine/markdown_engine.dart' show CodeBlockNode;
import 'package:pele_dart/pele_dart.dart' as pele;
import 'package:vector_graphics/vector_graphics_compat.dart';

import 'built_in_mermaid_worker.dart';
import 'delegates.dart' show MarkdownMermaidDiagram, MarkdownMermaidTapCallback;
import 'design_values.dart';
import 'diagram_view.dart';
import 'fast_text.dart' show MarkdownRichText;
import 'inline_renderer.dart' show MarkdownInteractiveAction;
import 'theme.dart';

/// Debug counter recording how many root [Navigator] lookups
/// [BuiltInMermaidDiagram] states perform across mounts and option transitions.
@visibleForTesting
int debugDiagramNavigatorLookups = 0;

/// Resets [debugDiagramNavigatorLookups] to zero for tests.
@visibleForTesting
void resetDebugDiagramNavigatorLookups() {
  debugDiagramNavigatorLookups = 0;
}

/// Returns whether the mounted [BuiltInMermaidDiagram] [state] currently has a
/// global pointer route registered for touch-revealed controls.
@visibleForTesting
bool debugDiagramHasGlobalPointerRoute(State state) =>
    state is _BuiltInMermaidDiagramState && state._hasGlobalPointerRoute;

/// Returns whether the mounted [BuiltInMermaidDiagram] [state] currently mounts
/// a mouse-only drag-to-pan gesture recognizer.
@visibleForTesting
bool debugDiagramHasPanRecognizer(State state) =>
    state is _BuiltInMermaidDiagramState && state._hasPanRecognizer;

/// Returns the mounted [BuiltInMermaidDiagram] [state]'s control visibility
/// flags for hover, focus within the card, and open expanded view.
@visibleForTesting
({bool hovered, bool focusWithin, bool expandedOpen})
debugDiagramVisibilityState(State state) {
  if (state is! _BuiltInMermaidDiagramState) {
    return (hovered: false, focusWithin: false, expandedOpen: false);
  }
  return (
    hovered: state._isHovered,
    focusWithin: state._focusWithin,
    expandedOpen: state._expandedOpen,
  );
}

/// Key attached to the inset card surface of the built-in expanded Mermaid
/// viewer route for layout verification in tests.
@visibleForTesting
const Key debugExpandedMermaidSurfaceKey = ValueKey<String>(
  'markdown_expanded_mermaid_surface',
);

/// Key attached to the focusable viewport of the built-in expanded Mermaid
/// viewer route for focus and layout verification in tests.
@visibleForTesting
const Key debugExpandedMermaidViewportKey = ValueKey<String>(
  'markdown_expanded_mermaid_viewport',
);

const CustomSemanticsAction _expandSemanticsAction = CustomSemanticsAction(
  label: 'Expand diagram',
);
const CustomSemanticsAction _copySemanticsAction = CustomSemanticsAction(
  label: 'Copy Mermaid source',
);
const CustomSemanticsAction _resetSemanticsAction = CustomSemanticsAction(
  label: 'Reset view',
);

bool _isPanArrowControl(DiagramControlKind kind) =>
    kind == DiagramControlKind.panLeft ||
    kind == DiagramControlKind.panUp ||
    kind == DiagramControlKind.panDown ||
    kind == DiagramControlKind.panRight;

Widget _buildDiagramControlsChrome({
  required MarkdownThemeData theme,
  required Color cardBackground,
  required MarkdownChromeMetrics chrome,
  required Widget child,
  PointerDownEventListener? onPointerDown,
}) {
  final EdgeInsets padding =
      chrome.mermaidToolbarPaddingHorizontal == 4.0 &&
          chrome.mermaidToolbarPaddingVertical == 3.0
      ? const EdgeInsets.symmetric(horizontal: 4.0, vertical: 3.0)
      : EdgeInsets.symmetric(
          horizontal: chrome.mermaidToolbarPaddingHorizontal,
          vertical: chrome.mermaidToolbarPaddingVertical,
        );
  return SelectionContainer.disabled(
    child: MouseRegion(
      cursor: SystemMouseCursors.basic,
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: onPointerDown,
        child: Container(
          padding: padding,
          decoration: BoxDecoration(
            color: cardBackground.withValues(
              alpha: chrome.mermaidToolbarBackgroundAlpha,
            ),
            borderRadius: BorderRadius.circular(chrome.cardBorderRadius),
            border: themeBorderAll(theme.border, chrome.cardBorderWidth),
          ),
          child: child,
        ),
      ),
    ),
  );
}

Widget _buildDiagramControlRow(
  List<DiagramControlKind> controls, {
  required MarkdownChromeMetrics chrome,
  required Widget Function(DiagramControlKind kind) buildButton,
}) {
  final List<Widget> children = <Widget>[];
  int index = 0;
  while (index < controls.length) {
    if (_isPanArrowControl(controls[index])) {
      final List<Widget> arrowGroup = <Widget>[];
      while (index < controls.length && _isPanArrowControl(controls[index])) {
        arrowGroup.add(buildButton(controls[index]));
        index++;
      }
      children.add(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: chrome.mermaidControlGap,
            children: arrowGroup,
          ),
        ),
      );
    } else {
      children.add(buildButton(controls[index]));
      index++;
    }
  }
  return Row(
    mainAxisSize: MainAxisSize.min,
    spacing: chrome.mermaidControlGap,
    children: children,
  );
}

Widget _buildDiagramPadGrid(
  List<List<DiagramControlKind?>> rows, {
  required MarkdownChromeMetrics chrome,
  required Widget Function(DiagramControlKind kind) buildButton,
}) {
  return Directionality(
    textDirection: TextDirection.ltr,
    child: Column(
      mainAxisSize: MainAxisSize.min,
      spacing: chrome.mermaidControlGap,
      children: <Widget>[
        for (final List<DiagramControlKind?> row in rows)
          Row(
            mainAxisSize: MainAxisSize.min,
            spacing: chrome.mermaidControlGap,
            children: <Widget>[
              for (final DiagramControlKind? cell in row)
                if (cell != null)
                  buildButton(cell)
                else
                  SizedBox.square(dimension: chrome.mermaidControlSize),
            ],
          ),
      ],
    ),
  );
}

Widget _buildDiagramControlButton(
  DiagramControlKind kind, {
  required DiagramViewGeometry view,
  required MarkdownThemeData theme,
  required MarkdownChromeMetrics chrome,
  required ValueChanged<double> onZoomBy,
  required VoidCallback onReset,
  required ValueChanged<Offset> onPanBy,
  VoidCallback? onExpand,
  FocusNode? expandFocusNode,
  VoidCallback? onCopy,
  bool copied = false,
  VoidCallback? onClose,
}) {
  final String label;
  final DiagramGlyph glyph;
  final VoidCallback? onActivate;
  final Color color;
  final bool skipTraversal;
  FocusNode? focusNode;
  double? traversalOrder;

  switch (kind) {
    case DiagramControlKind.expand:
      label = 'Expand diagram';
      glyph = DiagramGlyph.expand;
      onActivate = onExpand;
      color = onExpand != null ? theme.foreground : theme.muted;
      skipTraversal = onExpand == null;
      focusNode = expandFocusNode;
      traversalOrder = onExpand != null ? 1.0 : null;
    case DiagramControlKind.copy:
    case DiagramControlKind.copied:
      label = copied ? 'Copied' : 'Copy Mermaid source';
      glyph = copied ? DiagramGlyph.check : DiagramGlyph.copy;
      onActivate = onCopy;
      color = onCopy == null
          ? theme.muted
          : (copied ? theme.accent : theme.foreground);
      skipTraversal = onCopy == null;
      traversalOrder = onCopy != null ? 2.0 : null;
    case DiagramControlKind.zoomIn:
      label = 'Zoom in';
      glyph = DiagramGlyph.plus;
      onActivate = view.canZoomIn
          ? () => onZoomBy(chrome.mermaidZoomStep)
          : null;
      color = view.canZoomIn ? theme.foreground : theme.muted;
      skipTraversal = true;
    case DiagramControlKind.zoomOut:
      label = 'Zoom out';
      glyph = DiagramGlyph.minus;
      onActivate = view.canZoomOut
          ? () => onZoomBy(1.0 / chrome.mermaidZoomStep)
          : null;
      color = view.canZoomOut ? theme.foreground : theme.muted;
      skipTraversal = true;
    case DiagramControlKind.reset:
      label = 'Reset view';
      glyph = DiagramGlyph.reset;
      onActivate = view.canReset ? onReset : null;
      color = view.canReset ? theme.foreground : theme.muted;
      skipTraversal = true;
    case DiagramControlKind.panUp:
      label = 'Pan up';
      glyph = DiagramGlyph.chevronUp;
      onActivate = view.canPanUp
          ? () => onPanBy(Offset(0.0, chrome.scrollbarKeyboardStep))
          : null;
      color = view.canPanUp ? theme.foreground : theme.muted;
      skipTraversal = true;
    case DiagramControlKind.panDown:
      label = 'Pan down';
      glyph = DiagramGlyph.chevronDown;
      onActivate = view.canPanDown
          ? () => onPanBy(Offset(0.0, -chrome.scrollbarKeyboardStep))
          : null;
      color = view.canPanDown ? theme.foreground : theme.muted;
      skipTraversal = true;
    case DiagramControlKind.panLeft:
      label = 'Pan left';
      glyph = DiagramGlyph.chevronLeft;
      onActivate = view.canPanLeft
          ? () => onPanBy(Offset(chrome.scrollbarKeyboardStep, 0.0))
          : null;
      color = view.canPanLeft ? theme.foreground : theme.muted;
      skipTraversal = true;
    case DiagramControlKind.panRight:
      label = 'Pan right';
      glyph = DiagramGlyph.chevronRight;
      onActivate = view.canPanRight
          ? () => onPanBy(Offset(-chrome.scrollbarKeyboardStep, 0.0))
          : null;
      color = view.canPanRight ? theme.foreground : theme.muted;
      skipTraversal = true;
    case DiagramControlKind.close:
      label = 'Close diagram';
      glyph = DiagramGlyph.close;
      onActivate = onClose;
      color = onClose != null ? theme.foreground : theme.muted;
      skipTraversal = onClose == null;
  }

  Widget button = MarkdownInteractiveAction(
    onActivate: onActivate,
    semanticLabel: label,
    focusBorderColor: theme.accent,
    focusBorderRadius: chrome.focusBorderRadius,
    focusBorderWidth: chrome.focusBorderWidth,
    skipTraversal: skipTraversal,
    focusNode: focusNode,
    child: SizedBox.square(
      dimension: chrome.mermaidControlSize,
      child: CustomPaint(
        painter: DiagramGlyphPainter(
          glyph: glyph,
          color: color,
          controlSize: chrome.mermaidControlSize,
        ),
      ),
    ),
  );
  if (traversalOrder != null) {
    button = FocusTraversalOrder(
      order: NumericFocusOrder(traversalOrder),
      child: button,
    );
  }
  return button;
}

/// The diagram card's mouse region, which also receives the card's own
/// pointer events, so the card at rest needs no separate listener for taps.
final class _DiagramPointerRegion extends SingleChildRenderObjectWidget {
  const _DiagramPointerRegion({
    required this.cursor,
    required this.onEnter,
    required this.onExit,
    required this.onPointerEvent,
    super.child,
  });

  final MouseCursor cursor;
  final PointerEnterEventListener onEnter;
  final PointerExitEventListener onExit;

  /// Called with every pointer event that hits the card, after the controls
  /// drawn over it have seen it.
  final ValueChanged<PointerEvent> onPointerEvent;

  @override
  _RenderDiagramPointerRegion createRenderObject(BuildContext context) {
    return _RenderDiagramPointerRegion(
      cursor: cursor,
      onEnter: onEnter,
      onExit: onExit,
      onPointerEvent: onPointerEvent,
    );
  }

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderDiagramPointerRegion renderObject,
  ) {
    renderObject
      ..cursor = cursor
      ..onEnter = onEnter
      ..onExit = onExit
      ..onPointerEvent = onPointerEvent;
  }
}

final class _RenderDiagramPointerRegion extends RenderMouseRegion {
  _RenderDiagramPointerRegion({
    required super.cursor,
    required super.onEnter,
    required super.onExit,
    required this.onPointerEvent,
  });

  ValueChanged<PointerEvent> onPointerEvent;

  @override
  void handleEvent(PointerEvent event, HitTestEntry entry) {
    super.handleEvent(event, entry);
    onPointerEvent(event);
  }
}

/// Compiled or failed Mermaid diagram render outcome cached by [BuiltInMermaidCache].
@immutable
sealed class BuiltInMermaidResult {
  const BuiltInMermaidResult();
}

/// Successful compiled `vector_graphics` Mermaid render payload.
@immutable
final class BuiltInMermaidSuccess extends BuiltInMermaidResult {
  /// Creates a [BuiltInMermaidSuccess].
  const BuiltInMermaidSuccess({
    required this.compiledBytes,
    required this.svg,
    required this.logicalSize,
    required this.semanticsLabel,
  });

  /// Binary `vector_graphics` payload produced by `vg.encodeSvg`.
  final Uint8List compiledBytes;

  /// Self-contained flattened SVG 1.1 markup produced by `pele_dart`.
  final String svg;

  /// Intrinsic diagram logical size from the SVG viewBox.
  final Size logicalSize;

  /// Accessible label derived from SVG `aria-label` or diagram type.
  final String semanticsLabel;
}

/// Failure outcome when `pele_dart` or `vector_graphics_compiler` rejects input.
@immutable
final class BuiltInMermaidFailure extends BuiltInMermaidResult {
  /// Creates a [BuiltInMermaidFailure].
  const BuiltInMermaidFailure({required this.code, required this.message});

  /// Machine-readable error category (such as `'syntax'` or `'limit'`).
  final String code;

  /// Human-readable diagnostic explanation.
  final String message;
}

/// Derived [pele.PelePalette] paired with a deterministic cache key and card
/// background color.
final class DerivedMermaidTheme {
  /// Creates a [DerivedMermaidTheme].
  const DerivedMermaidTheme({
    required this.palette,
    required this.paletteKey,
    required this.cardBackground,
  });

  /// Palette passed to `pele.render(..., outputMode: SvgOutputMode.flattened)`.
  final pele.PelePalette palette;

  /// Stable cache-key suffix capturing all color tokens in [palette].
  final String paletteKey;

  /// Opaque surface background color matching `palette.bg`.
  final Color cardBackground;
}

String _colorToHexRgb(Color color) {
  final int rgb = color.toARGB32() & 0x00FFFFFF;
  return '#${rgb.toRadixString(16).padLeft(6, '0')}';
}

/// Derives a theme-reactive [pele.PelePalette] from [theme].
DerivedMermaidTheme deriveMermaidTheme(MarkdownThemeData theme) {
  final bool isDark = theme.brightness == Brightness.dark;
  final Color cardBg = Color.alphaBlend(
    theme.codeBackground,
    theme.effectivePageBackground,
  );
  final Color fgColor = Color.alphaBlend(theme.foreground, cardBg);
  final Color mutedColor = Color.alphaBlend(theme.muted, cardBg);
  final Color lineColor = Color.lerp(fgColor, mutedColor, 0.18) ?? fgColor;
  final Color surfaceColor = isDark
      ? (Color.lerp(cardBg, const Color(0xFF334155), 0.45) ?? cardBg)
      : (Color.lerp(cardBg, const Color(0xFFFFFFFF), 0.72) ?? cardBg);
  final Color surfaceAltColor = isDark
      ? (Color.lerp(cardBg, const Color(0xFF475569), 0.45) ?? cardBg)
      : (Color.lerp(cardBg, theme.border, 0.35) ?? cardBg);
  final Color borderBase = Color.alphaBlend(theme.border, cardBg);
  final Color borderColor =
      Color.lerp(borderBase, mutedColor, isDark ? 0.4 : 0.45) ?? borderBase;
  final Color accentColor = Color.alphaBlend(theme.accent, cardBg);
  final Color codeColor = Color.alphaBlend(
    theme.effectiveInlineCodeBackground,
    cardBg,
  );
  final Color criticalColor = Color.alphaBlend(
    theme.alertPalette.caution.foreground,
    cardBg,
  );
  final Color fgOnLight = isDark ? const Color(0xFF0F172A) : fgColor;
  final Color fgOnDark = isDark ? fgColor : const Color(0xFFF8FAFC);

  final List<String> series = <String>[
    _colorToHexRgb(accentColor),
    _colorToHexRgb(Color.alphaBlend(theme.alertPalette.tip.foreground, cardBg)),
    _colorToHexRgb(
      Color.alphaBlend(theme.alertPalette.important.foreground, cardBg),
    ),
    _colorToHexRgb(
      Color.alphaBlend(theme.alertPalette.warning.foreground, cardBg),
    ),
    _colorToHexRgb(criticalColor),
    _colorToHexRgb(
      Color.alphaBlend(theme.alertPalette.note.foreground, cardBg),
    ),
    isDark ? '#72b7b2' : '#4c78a8',
    isDark ? '#f5c2e7' : '#b279a2',
  ];

  final String bgHex = _colorToHexRgb(cardBg);
  final String fgHex = _colorToHexRgb(fgColor);
  final String fgOnLightHex = _colorToHexRgb(fgOnLight);
  final String fgOnDarkHex = _colorToHexRgb(fgOnDark);
  final String mutedHex = _colorToHexRgb(mutedColor);
  final String lineHex = _colorToHexRgb(lineColor);
  final String surfaceHex = _colorToHexRgb(surfaceColor);
  final String surfaceAltHex = _colorToHexRgb(surfaceAltColor);
  final String borderHex = _colorToHexRgb(borderColor);
  final String accentHex = _colorToHexRgb(accentColor);
  final String codeHex = _colorToHexRgb(codeColor);
  final String criticalHex = _colorToHexRgb(criticalColor);

  final pele.PelePalette palette = pele.PelePalette(
    bg: bgHex,
    fg: fgHex,
    fgOnLight: fgOnLightHex,
    fgOnDark: fgOnDarkHex,
    muted: mutedHex,
    line: lineHex,
    surface: surfaceHex,
    surfaceAlt: surfaceAltHex,
    border: borderHex,
    accent: accentHex,
    code: codeHex,
    critical: criticalHex,
    colors: series,
  );

  final String paletteKey =
      '$bgHex|$fgHex|$fgOnLightHex|$fgOnDarkHex|$mutedHex|$lineHex|'
      '$surfaceHex|$surfaceAltHex|$borderHex|$accentHex|$codeHex|'
      '$criticalHex|${series.join(',')}';

  return DerivedMermaidTheme(
    palette: palette,
    paletteKey: paletteKey,
    cardBackground: cardBg,
  );
}

BuiltInMermaidResult _decodeWorkerReply(MermaidWorkerReply reply) {
  final Uint8List? bytes = reply.compiledBytes;
  if (bytes != null) {
    return BuiltInMermaidSuccess(
      compiledBytes: bytes,
      svg: reply.svg ?? '',
      logicalSize: Size(reply.width, reply.height),
      semanticsLabel: reply.semanticsLabel ?? 'Mermaid diagram',
    );
  }
  return BuiltInMermaidFailure(
    code: reply.errorCode ?? 'engineFailed',
    message: reply.errorMessage ?? 'Unable to render Mermaid diagram.',
  );
}

T _runInRealAsyncZone<T>(T Function() action) {
  final Zone current = Zone.current;
  if (identical(current, Zone.root)) {
    return action();
  }
  final Zone realAsyncZone = current.fork(
    specification: ZoneSpecification(
      scheduleMicrotask:
          (Zone self, ZoneDelegate parent, Zone zone, void Function() f) {
            Zone.root.scheduleMicrotask(() => zone.runGuarded(f));
          },
      createTimer:
          (
            Zone self,
            ZoneDelegate parent,
            Zone zone,
            Duration duration,
            void Function() f,
          ) {
            return Zone.root.createTimer(duration, () => zone.runGuarded(f));
          },
      createPeriodicTimer:
          (
            Zone self,
            ZoneDelegate parent,
            Zone zone,
            Duration period,
            void Function(Timer timer) f,
          ) {
            return Zone.root.createPeriodicTimer(
              period,
              (Timer timer) => zone.runGuarded(() => f(timer)),
            );
          },
    ),
  );
  return realAsyncZone.run<T>(action);
}

bool get _isRunningInWidgetTest {
  if (!kDebugMode) {
    return false;
  }
  final Type? bindingType = BindingBase.debugBindingType();
  if (bindingType == null) {
    return false;
  }
  return bindingType.toString().contains('TestWidgetsFlutterBinding');
}

typedef _MermaidCacheKey = (String paletteKey, String trimmedCode);

typedef _MermaidCacheEntry = ({BuiltInMermaidResult result, int byteSize});

/// Bounded dual entry-count and retained-byte LRU cache and isolate compilation
/// coordinator for built-in Mermaid diagram rendering.
final class BuiltInMermaidCache {
  BuiltInMermaidCache._();

  /// Shared cache instance used by [BuiltInMermaidDiagram].
  static final BuiltInMermaidCache instance = BuiltInMermaidCache._();

  /// Default maximum number of retained compiled Mermaid diagrams.
  static const int defaultMaxEntries = 128;

  /// Default maximum estimated retained byte budget in the LRU cache (16 MiB).
  static const int defaultMaxBytes = 16 * 1024 * 1024;

  /// Default maximum concurrent Mermaid background worker isolates (`1`
  /// persistent primary isolate plus up to `3` lazy auxiliary burst
  /// isolates, bounded by processor count on IO platforms and `1` on web).
  static int get defaultMaxMermaidConcurrentWorkers =>
      PersistentMermaidWorker.defaultMaxConcurrentWorkers;

  /// Maximum total worker isolates permitted across the persistent primary
  /// isolate and any lazily spawned auxiliary burst isolates.
  ///
  /// Setting this to `1` disables auxiliary burst workers while preserving the
  /// single persistent primary worker isolate. Throws [RangeError] if set to a
  /// value less than `1`.
  static int get maxMermaidConcurrentWorkers =>
      instance._worker.maxConcurrentWorkers;

  /// Configures [maxMermaidConcurrentWorkers], throwing [RangeError] if
  /// [value] is less than `1`.
  static set maxMermaidConcurrentWorkers(int value) {
    instance._worker.maxConcurrentWorkers = value;
  }

  /// Current number of active or starting Mermaid background worker isolates
  /// across the persistent primary worker and any active auxiliary burst
  /// workers.
  static int get activeMermaidWorkerCount => instance._worker.activeWorkerCount;

  /// Optional per-diagram render timeout forwarded to [PersistentMermaidWorker]
  /// and one-shot compiles (`null` by default).
  static Duration? get mermaidRenderTimeout => instance._worker.renderTimeout;

  /// Configures [mermaidRenderTimeout], throwing [RangeError] if [value] is
  /// non-null and `<= Duration.zero`.
  static set mermaidRenderTimeout(Duration? value) {
    instance._worker.renderTimeout = value;
  }

  /// Test hook forcing background worker / `compute` compilation even under
  /// `TestWidgetsFlutterBinding` when testing async transitions via `runAsync`.
  bool debugForceAsyncInTests = false;

  final PersistentMermaidWorker _worker = PersistentMermaidWorker();
  final LinkedHashMap<_MermaidCacheKey, _MermaidCacheEntry> _cache =
      LinkedHashMap<_MermaidCacheKey, _MermaidCacheEntry>();
  final Map<_MermaidCacheKey, Future<BuiltInMermaidResult>> _inFlight =
      <_MermaidCacheKey, Future<BuiltInMermaidResult>>{};

  int _maxEntries = defaultMaxEntries;
  int _maxBytes = defaultMaxBytes;
  int _currentBytes = 0;
  int _renderCount = 0;
  int _hitCount = 0;
  int _epoch = 0;
  bool _usePersistentMermaidIsolate = true;
  bool _warmedSync = false;
  bool _warmedOneShot = false;

  /// Test-only accessor for the underlying [PersistentMermaidWorker].
  @visibleForTesting
  PersistentMermaidWorker get debugWorker => _worker;

  /// Whether cold Mermaid diagram compilations reuse a persistent pre-warmed
  /// primary background worker isolate plus bounded lazy auxiliary burst
  /// isolates instead of spawning one-shot `compute()` isolates per diagram.
  ///
  /// Defaults to `true`, keeping `1` persistent primary isolate alive for
  /// sequential work and scaling up to [maxMermaidConcurrentWorkers] total
  /// isolates via bounded lazy auxiliary burst workers during concurrent
  /// bursts. Setting this to `false` immediately shuts down the primary and
  /// any active burst workers and routes subsequent cold compiles through
  /// one-shot `compute()`.
  bool get usePersistentMermaidIsolate => _usePersistentMermaidIsolate;

  set usePersistentMermaidIsolate(bool value) {
    if (_usePersistentMermaidIsolate == value) {
      return;
    }
    _usePersistentMermaidIsolate = value;
    if (!value && _worker.isActive) {
      _epoch++;
      _inFlight.clear();
      unawaited(_worker.shutdown());
    }
  }

  /// Whether the persistent background Mermaid worker isolate is currently
  /// active or starting up.
  bool get isMermaidWorkerActive => _worker.isActive;

  /// Active maximum entry capacity before LRU eviction.
  int get maxEntries => _maxEntries;

  /// Active maximum estimated byte budget before LRU eviction.
  int get maxBytes => _maxBytes;

  /// Estimated retained bytes across all currently cached Mermaid entries.
  int get currentBytes => _currentBytes;

  /// Number of cold Mermaid compilations executed.
  int get renderCount => _renderCount;

  /// Number of cache hits avoiding Mermaid re-compilation.
  int get hitCount => _hitCount;

  /// Current number of cached Mermaid diagrams.
  int get length => _cache.length;

  /// Configures positive entry-count and/or byte-budget caps and immediately
  /// evicts least-recently-used entries exceeding the updated limits.
  void configure({int? maxEntries, int? maxBytes}) {
    if (maxEntries != null && maxEntries <= 0) {
      throw RangeError.value(
        maxEntries,
        'maxEntries',
        'Must be greater than zero.',
      );
    }
    if (maxBytes != null && maxBytes <= 0) {
      throw RangeError.value(
        maxBytes,
        'maxBytes',
        'Must be greater than zero.',
      );
    }
    if (maxEntries != null) {
      _maxEntries = maxEntries;
    }
    if (maxBytes != null) {
      _maxBytes = maxBytes;
    }
    _evictOverBudget();
  }

  /// Restores [defaultMaxEntries] and [defaultMaxBytes], evicting any entries
  /// exceeding the restored budgets.
  void resetDefaults() {
    _maxEntries = defaultMaxEntries;
    _maxBytes = defaultMaxBytes;
    _evictOverBudget();
  }

  /// Primes `pele_dart`'s diagram registry and `vector_graphics_compiler` so
  /// the first Mermaid diagram avoids lazy initialization overhead.
  ///
  /// When [usePersistentMermaidIsolate] is `true` (and outside default widget
  /// tests unless [debugForceAsyncInTests] is enabled), this lazily spawns and
  /// pre-warms the persistent background worker isolate.
  Future<void> warmUp() async {
    if (_isRunningInWidgetTest && !debugForceAsyncInTests) {
      if (_warmedSync) {
        return;
      }
      _warmedSync = true;
      pele.supports('flowchart LR\n  A --> B');
      return;
    }
    if (_usePersistentMermaidIsolate) {
      await _runInRealAsyncZone<Future<void>>(() => _worker.warmUp());
      return;
    }
    if (_warmedOneShot) {
      return;
    }
    _warmedOneShot = true;
    await _runInRealAsyncZone<Future<MermaidWorkerReply>>(
      () => compileMermaidCompute(
        'flowchart LR\n  A --> B',
        pele.PelePalette.light,
      ),
    );
  }

  /// Clears all cached diagrams, retained byte count, and telemetry counters.
  void clear() {
    _cache.clear();
    _currentBytes = 0;
    _renderCount = 0;
    _hitCount = 0;
  }

  /// Releases pending compilation state and shuts down any active persistent
  /// Mermaid worker isolate cleanly without leaving open ports or altering
  /// [usePersistentMermaidIsolate].
  Future<void> dispose() async {
    _epoch++;
    _inFlight.clear();
    _warmedSync = false;
    _warmedOneShot = false;
    cancelActiveOneShotMermaidCompiles();
    await _worker.shutdown();
  }

  static int _estimateEntryBytes(
    BuiltInMermaidResult result,
    String trimmedCode,
  ) {
    return switch (result) {
      BuiltInMermaidSuccess() =>
        result.compiledBytes.lengthInBytes +
            result.svg.length * 2 +
            result.semanticsLabel.length * 2 +
            trimmedCode.length * 2 +
            128,
      BuiltInMermaidFailure() =>
        result.code.length * 2 +
            result.message.length * 2 +
            trimmedCode.length * 2 +
            128,
    };
  }

  void _evictOverBudget() {
    while (_cache.isNotEmpty &&
        (_cache.length > _maxEntries || _currentBytes > _maxBytes)) {
      final _MermaidCacheKey oldestKey = _cache.keys.first;
      final _MermaidCacheEntry? removed = _cache.remove(oldestKey);
      if (removed != null) {
        _currentBytes -= removed.byteSize;
      }
    }
    if (_cache.isEmpty) {
      _currentBytes = 0;
    }
  }

  /// Looks up a cached [BuiltInMermaidResult] synchronously, promoting hits in
  /// LRU order.
  BuiltInMermaidResult? peek(String code, DerivedMermaidTheme theme) {
    final _MermaidCacheKey key = (theme.paletteKey, code.trim());
    final _MermaidCacheEntry? hit = _cache.remove(key);
    if (hit != null) {
      _cache[key] = hit;
      _hitCount++;
      return hit.result;
    }
    return null;
  }

  void _put(_MermaidCacheKey key, BuiltInMermaidResult result) {
    final _MermaidCacheEntry? existing = _cache.remove(key);
    if (existing != null) {
      _currentBytes -= existing.byteSize;
    }
    final int byteSize = _estimateEntryBytes(result, key.$2);
    if (byteSize <= _maxBytes) {
      _cache[key] = (result: result, byteSize: byteSize);
      _currentBytes += byteSize;
      _evictOverBudget();
    }
  }

  /// Synchronously renders and compiles [code] against [theme] and caches the
  /// result.
  BuiltInMermaidResult renderSync(String code, DerivedMermaidTheme theme) {
    final BuiltInMermaidResult? cached = peek(code, theme);
    if (cached != null) {
      return cached;
    }
    final String trimmed = code.trim();
    final _MermaidCacheKey key = (theme.paletteKey, trimmed);
    _renderCount++;
    final BuiltInMermaidResult result = _decodeWorkerReply(
      compileMermaidSync(trimmed, theme.palette),
    );
    _put(key, result);
    return result;
  }

  /// Compiles [code] in the persistent background worker isolate (or one-shot
  /// `compute()` when [usePersistentMermaidIsolate] is `false`) in normal
  /// runtime, or synchronously under `TestWidgetsFlutterBinding` unless
  /// [debugForceAsyncInTests] is enabled.
  Future<BuiltInMermaidResult> render(String code, DerivedMermaidTheme theme) {
    final BuiltInMermaidResult? cached = peek(code, theme);
    if (cached != null) {
      return SynchronousFuture<BuiltInMermaidResult>(cached);
    }
    if (_isRunningInWidgetTest && !debugForceAsyncInTests) {
      return SynchronousFuture<BuiltInMermaidResult>(renderSync(code, theme));
    }

    final String trimmed = code.trim();
    final _MermaidCacheKey key = (theme.paletteKey, trimmed);
    final Future<BuiltInMermaidResult>? existing = _inFlight[key];
    if (existing != null) {
      return existing;
    }

    final int requestEpoch = _epoch;
    final Duration? timeout = _worker.renderTimeout;
    _renderCount++;
    final Future<MermaidWorkerReply> replyFuture = _usePersistentMermaidIsolate
        ? _runInRealAsyncZone<Future<MermaidWorkerReply>>(
            () => _worker.compile(trimmed, theme.palette, timeout: timeout),
          )
        : _runInRealAsyncZone<Future<MermaidWorkerReply>>(
            () =>
                compileMermaidCompute(trimmed, theme.palette, timeout: timeout),
          );

    final Future<BuiltInMermaidResult> future = replyFuture.then(
      (MermaidWorkerReply reply) {
        final BuiltInMermaidResult result = _decodeWorkerReply(reply);
        if (requestEpoch == _epoch) {
          _inFlight.remove(key);
          if (reply.cacheable) {
            _put(key, result);
          }
        }
        return result;
      },
      onError: (Object error, StackTrace _) {
        if (requestEpoch == _epoch) {
          _inFlight.remove(key);
        }
        return BuiltInMermaidFailure(
          code: 'engineFailed',
          message: 'Failed to render Mermaid diagram: $error',
        );
      },
    );
    _inFlight[key] = future;
    return future;
  }
}

final class _CompiledMermaidBytesLoader extends BytesLoader {
  const _CompiledMermaidBytesLoader(this.bytes);

  final Uint8List bytes;

  @override
  Future<ByteData> loadBytes(BuildContext? context) =>
      SynchronousFuture<ByteData>(ByteData.sublistView(bytes));

  @override
  int get hashCode => identityHashCode(bytes);

  @override
  bool operator ==(Object other) =>
      other is _CompiledMermaidBytesLoader && identical(bytes, other.bytes);

  @override
  String toString() => '_CompiledMermaidBytesLoader(${bytes.length} bytes)';
}

/// Built-in Mermaid diagram widget rendering fenced `mermaid` blocks offline via
/// `pele_dart` and `vector_graphics`.
final class BuiltInMermaidDiagram extends StatefulWidget {
  /// Creates a [BuiltInMermaidDiagram].
  const BuiltInMermaidDiagram({
    super.key,
    required this.node,
    required this.theme,
    this.isStreamingIncomplete = false,
    this.streamActiveListenable,
    this.onTapMermaid,
    this.diagramViewer = true,
  });

  /// Fenced Mermaid [CodeBlockNode].
  final CodeBlockNode node;

  /// Resolved Markdown visual theme.
  final MarkdownThemeData theme;

  /// Whether this block is an unclosed fenced Mermaid block in an active
  /// unfinished stream.
  final bool isStreamingIncomplete;

  /// Optional listenable reporting whether an enclosing stream is currently
  /// active (`true` while unfinished, `false` once finished), or `null` on
  /// non-streaming views.
  final ValueListenable<bool>? streamActiveListenable;

  /// Optional callback invoked when the user taps a compiled Mermaid diagram
  /// at fit or activates its `"Expand diagram"` action.
  final MarkdownMermaidTapCallback? onTapMermaid;

  /// Whether the built-in inline zoom, pan, keyboard, and expand viewer is
  /// enabled for this diagram.
  final bool diagramViewer;

  @override
  State<BuiltInMermaidDiagram> createState() => _BuiltInMermaidDiagramState();
}

final class _BuiltInMermaidDiagramState extends State<BuiltInMermaidDiagram> {
  BuiltInMermaidResult? _result;
  int _generation = 0;
  late DerivedMermaidTheme _mermaidTheme;
  bool _isHovered = false;
  bool _focusWithin = false;
  bool _touchRevealed = false;
  bool _expandedOpen = false;
  bool? _rootNavigatorFound;
  bool _chromeMounted = false;
  int? _overlayPointer;
  BuiltInMermaidSuccess? _shownResult;
  bool _shownCanReset = false;
  bool _hasGlobalPointerRoute = false;
  bool _hasPanRecognizer = false;
  bool _isMouseDragging = false;
  bool _diagramFocusRingVisible = false;
  bool _highlightModeListenerAttached = false;
  bool _copied = false;
  Timer? _copiedResetTimer;
  ValueListenable<bool>? _subscribedStreamActive;
  bool _effectiveStreamingIncomplete = false;
  DiagramViewController? _controller;
  DiagramViewInputs? _lastInputs;
  FocusNode? _diagramFocusNode;
  FocusNode? _expandFocusNode;

  // The diagram's semantics, focus and card move under the focus group and
  // the control stack when the chrome mounts; the key carries them there, so
  // the card keeps its render objects, its layout and its semantics node.
  late final GlobalKey _diagramBodyKey = GlobalKey();
  late final ValueGetter<Map<CustomSemanticsAction, VoidCallback>>
  _describeCustomSemanticsActionsCallback = _describeCustomSemanticsActions;
  late final FocusOnKeyEventCallback _diagramKeyEventCallback =
      _handleShownDiagramKeyEvent;
  late final ValueChanged<PointerEvent> _regionPointerCallback =
      _handleRegionPointerEvent;
  late final PointerEnterEventListener _regionEnterCallback =
      _handleRegionEnter;
  late final PointerExitEventListener _regionExitCallback = _handleRegionExit;
  late final PointerDownEventListener _overlayPointerDownCallback =
      _handleOverlayPointerDown;

  int? _tapPointer;
  Offset _tapDownPosition = Offset.zero;
  PointerDeviceKind? _tapKind;
  bool _tapExceededSlop = false;

  bool get _offersAnyControls =>
      widget.diagramViewer || widget.onTapMermaid != null;

  bool get _hasExpandTarget =>
      widget.onTapMermaid != null ||
      (widget.diagramViewer && _hasRootNavigator);

  DiagramViewState get _currentViewState => widget.diagramViewer
      ? (_controller?.value ?? DiagramViewState.fit)
      : DiagramViewState.fit;

  FocusNode _ensureDiagramFocusNode() {
    return _diagramFocusNode ??= FocusNode(debugLabel: 'BuiltInMermaidDiagram');
  }

  FocusNode _ensureExpandFocusNode() {
    return _expandFocusNode ??= FocusNode(
      debugLabel: 'BuiltInMermaidDiagramExpand',
    );
  }

  void _disposeFocusNodes() {
    _diagramFocusNode?.dispose();
    _diagramFocusNode = null;
    _expandFocusNode?.dispose();
    _expandFocusNode = null;
  }

  DiagramViewController _ensureController() {
    final DiagramViewController? existing = _controller;
    if (existing != null) {
      return existing;
    }
    final DiagramViewController created = DiagramViewController();
    created.addListener(_onControllerChanged);
    _controller = created;
    return created;
  }

  void _onControllerChanged() {
    if (!mounted) {
      return;
    }
    setState(() {});
  }

  /// Whether a root [Navigator] can host the built-in expanded view.
  ///
  /// The lookup runs the first time something needs the answer (the
  /// controls, a key, a semantics description or an activation) and is kept
  /// until the dependencies or the viewer options change, so a diagram that
  /// is only drawn makes none.
  bool get _hasRootNavigator => _rootNavigatorFound ??= _lookUpRootNavigator();

  bool _lookUpRootNavigator() {
    if (!widget.diagramViewer || widget.onTapMermaid != null) {
      return false;
    }
    assert(() {
      debugDiagramNavigatorLookups++;
      return true;
    }());
    return Navigator.maybeOf(context, rootNavigator: true) != null;
  }

  void _attachGlobalPointerRoute() {
    if (_hasGlobalPointerRoute) {
      return;
    }
    GestureBinding.instance.pointerRouter.addGlobalRoute(
      _handleGlobalPointerEvent,
    );
    _hasGlobalPointerRoute = true;
  }

  void _detachGlobalPointerRoute() {
    if (!_hasGlobalPointerRoute) {
      return;
    }
    GestureBinding.instance.pointerRouter.removeGlobalRoute(
      _handleGlobalPointerEvent,
    );
    _hasGlobalPointerRoute = false;
  }

  void _setTouchRevealed(bool revealed) {
    if (_touchRevealed == revealed) {
      if (!revealed && _hasGlobalPointerRoute) {
        _detachGlobalPointerRoute();
      }
      return;
    }
    _touchRevealed = revealed;
    if (revealed) {
      _attachGlobalPointerRoute();
    } else {
      _detachGlobalPointerRoute();
    }
    if (mounted) {
      setState(() {});
    }
  }

  void _handleGlobalPointerEvent(PointerEvent event) {
    if (event is! PointerDownEvent || !_touchRevealed || !mounted) {
      return;
    }
    final RenderObject? renderObject = context.findRenderObject();
    if (renderObject is! RenderBox || !renderObject.hasSize) {
      _setTouchRevealed(false);
      return;
    }
    final Rect cardRect =
        renderObject.localToGlobal(Offset.zero) & renderObject.size;
    if (!cardRect.contains(event.position)) {
      _setTouchRevealed(false);
    }
  }

  void _attachHighlightModeListener() {
    if (_highlightModeListenerAttached) {
      return;
    }
    FocusManager.instance.addHighlightModeListener(_handleHighlightModeChange);
    _highlightModeListenerAttached = true;
  }

  void _detachHighlightModeListener() {
    if (!_highlightModeListenerAttached) {
      return;
    }
    FocusManager.instance.removeHighlightModeListener(
      _handleHighlightModeChange,
    );
    _highlightModeListenerAttached = false;
  }

  void _handleHighlightModeChange(FocusHighlightMode mode) {
    if (!mounted) {
      return;
    }
    final bool showRing =
        (_diagramFocusNode?.hasPrimaryFocus ?? false) &&
        mode == FocusHighlightMode.traditional;
    if (_diagramFocusRingVisible != showRing) {
      setState(() {
        _diagramFocusRingVisible = showRing;
      });
    }
  }

  void _onDiagramFocusChange(bool hasFocus) {
    if (!_chromeMounted) {
      // Before the chrome mounts there is no enclosing focus to report focus
      // within the card, and the diagram is the card's only focusable node.
      _setFocusWithin(hasFocus);
    }
    final bool hasPrimary = _diagramFocusNode?.hasPrimaryFocus ?? false;
    if (hasPrimary) {
      _attachHighlightModeListener();
    } else {
      _detachHighlightModeListener();
    }
    final bool showRing =
        hasPrimary &&
        FocusManager.instance.highlightMode == FocusHighlightMode.traditional;
    if (_diagramFocusRingVisible != showRing && mounted) {
      setState(() {
        _diagramFocusRingVisible = showRing;
      });
    }
  }

  void _setFocusWithin(bool within) {
    if (_focusWithin == within) {
      return;
    }
    final bool leftFocus = _focusWithin && !within;
    _focusWithin = within;
    if (leftFocus && _touchRevealed) {
      _touchRevealed = false;
      _detachGlobalPointerRoute();
    }
    if (mounted) {
      setState(() {});
    }
  }

  void _clearViewerChromeState() {
    _chromeMounted = false;
    _isHovered = false;
    _focusWithin = false;
    _diagramFocusRingVisible = false;
    _isMouseDragging = false;
    _hasPanRecognizer = false;
    _touchRevealed = false;
    _detachGlobalPointerRoute();
    _detachHighlightModeListener();
  }

  void _setMouseDragging(bool dragging) {
    if (_isMouseDragging == dragging || !mounted) {
      return;
    }
    setState(() {
      _isMouseDragging = dragging;
    });
  }

  bool _computeEffectiveStreamingIncomplete() {
    if (!widget.node.isFenced || widget.node.isFenceClosed) {
      return false;
    }
    final ValueListenable<bool>? streamActive = widget.streamActiveListenable;
    if (streamActive != null) {
      return streamActive.value;
    }
    return widget.isStreamingIncomplete;
  }

  void _syncStreamActiveSubscription() {
    final ValueListenable<bool>? next =
        (widget.node.isFenced && !widget.node.isFenceClosed)
        ? widget.streamActiveListenable
        : null;
    if (identical(_subscribedStreamActive, next)) {
      return;
    }
    _subscribedStreamActive?.removeListener(_onStreamActiveChanged);
    _subscribedStreamActive = next;
    _subscribedStreamActive?.addListener(_onStreamActiveChanged);
  }

  void _detachStreamActiveSubscription() {
    _subscribedStreamActive?.removeListener(_onStreamActiveChanged);
    _subscribedStreamActive = null;
  }

  void _onStreamActiveChanged() {
    final bool nextIncomplete = _computeEffectiveStreamingIncomplete();
    if (nextIncomplete == _effectiveStreamingIncomplete) {
      return;
    }
    _effectiveStreamingIncomplete = nextIncomplete;
    _resolveOrSchedule();
    if (mounted) {
      setState(() {});
    }
  }

  @override
  void initState() {
    super.initState();
    _mermaidTheme = deriveMermaidTheme(widget.theme);
    _syncStreamActiveSubscription();
    _effectiveStreamingIncomplete = _computeEffectiveStreamingIncomplete();
    _resolveOrSchedule();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _rootNavigatorFound = null;
  }

  @override
  void didUpdateWidget(BuiltInMermaidDiagram oldWidget) {
    super.didUpdateWidget(oldWidget);
    final DerivedMermaidTheme nextMermaidTheme = deriveMermaidTheme(
      widget.theme,
    );
    final bool codeChanged = oldWidget.node.literal != widget.node.literal;
    final bool paletteChanged =
        _mermaidTheme.paletteKey != nextMermaidTheme.paletteKey;
    _syncStreamActiveSubscription();
    final bool nextIncomplete = _computeEffectiveStreamingIncomplete();
    final bool streamingStateChanged =
        nextIncomplete != _effectiveStreamingIncomplete;
    _effectiveStreamingIncomplete = nextIncomplete;
    _mermaidTheme = nextMermaidTheme;

    if (oldWidget.diagramViewer != widget.diagramViewer ||
        (oldWidget.onTapMermaid == null) != (widget.onTapMermaid == null)) {
      _rootNavigatorFound = null;
    }
    if (codeChanged || !widget.diagramViewer) {
      _controller?.reset();
      _isMouseDragging = false;
    }
    if (!_offersAnyControls) {
      _clearViewerChromeState();
      _disposeFocusNodes();
    }

    if (codeChanged || paletteChanged || streamingStateChanged) {
      _resolveOrSchedule();
    }
  }

  @override
  void dispose() {
    _detachStreamActiveSubscription();
    _detachGlobalPointerRoute();
    _detachHighlightModeListener();
    _controller?.removeListener(_onControllerChanged);
    _controller?.dispose();
    _disposeFocusNodes();
    _copiedResetTimer?.cancel();
    super.dispose();
  }

  void _resolveOrSchedule() {
    final int generation = ++_generation;
    if (_effectiveStreamingIncomplete) {
      _result = null;
      return;
    }

    final BuiltInMermaidResult? cached = BuiltInMermaidCache.instance.peek(
      widget.node.literal,
      _mermaidTheme,
    );
    if (cached != null) {
      _result = cached;
      return;
    }

    if (_isRunningInWidgetTest &&
        !BuiltInMermaidCache.instance.debugForceAsyncInTests) {
      _result = BuiltInMermaidCache.instance.renderSync(
        widget.node.literal,
        _mermaidTheme,
      );
      return;
    }

    _result = null;
    unawaited(
      BuiltInMermaidCache.instance
          .render(widget.node.literal, _mermaidTheme)
          .then((BuiltInMermaidResult result) {
            if (!mounted || generation != _generation) {
              return;
            }
            setState(() {
              _result = result;
            });
          }),
    );
  }

  void _setHovered(bool hovered) {
    if (_isHovered == hovered || !mounted) {
      return;
    }
    setState(() {
      _isHovered = hovered;
    });
  }

  void _zoomBy(double factor) {
    final DiagramViewInputs? inputs = _lastInputs;
    if (!widget.diagramViewer || inputs == null) {
      return;
    }
    _ensureController().zoomBy(factor, inputs);
  }

  void _panBy(Offset delta) {
    final DiagramViewInputs? inputs = _lastInputs;
    if (!widget.diagramViewer || inputs == null) {
      return;
    }
    _ensureController().panBy(delta, inputs);
  }

  void _resetView() {
    _controller?.reset();
  }

  void _activateExpand(BuiltInMermaidSuccess result) {
    if (widget.onTapMermaid != null) {
      _invokeOnTapMermaid(result);
      return;
    }
    if (widget.diagramViewer && _hasRootNavigator) {
      _openBuiltInExpandedView(result);
    }
  }

  void _openBuiltInExpandedView(BuiltInMermaidSuccess result) {
    if (_expandedOpen) {
      return;
    }
    if (Navigator.maybeOf(context, rootNavigator: true) == null) {
      return;
    }

    final FocusNode? primary = FocusManager.instance.primaryFocus;
    final FocusNode opener =
        (_focusWithin && primary != null && primary.context != null)
        ? primary
        : _ensureDiagramFocusNode();

    final BuiltInMermaidSuccess snapshotResult = result;
    final String snapshotCopyText = fencedBlockCopyText(widget.node);
    final MarkdownThemeData snapshotTheme = widget.theme;
    final DerivedMermaidTheme snapshotMermaidTheme = _mermaidTheme;
    final TextDirection snapshotDirection =
        Directionality.maybeOf(context) ?? TextDirection.ltr;

    if (_touchRevealed) {
      _touchRevealed = false;
      _detachGlobalPointerRoute();
    }
    setState(() {
      _expandedOpen = true;
    });

    final MarkdownChromeMetrics chrome = snapshotTheme.chromeMetrics;
    final Future<void> routeFuture = showGeneralDialog<void>(
      context: context,
      useRootNavigator: true,
      barrierDismissible: true,
      barrierLabel: 'Close diagram',
      barrierColor: snapshotTheme.effectivePageBackground.withValues(
        alpha: chrome.mermaidViewerBarrierAlpha,
      ),
      transitionDuration: Duration.zero,
      pageBuilder:
          (
            BuildContext dialogContext,
            Animation<double> animation,
            Animation<double> secondaryAnimation,
          ) => _ExpandedMermaidDialog(
            result: snapshotResult,
            copyText: snapshotCopyText,
            theme: snapshotTheme,
            mermaidTheme: snapshotMermaidTheme,
            textDirection: snapshotDirection,
          ),
    );
    unawaited(
      routeFuture.whenComplete(() {
        WidgetsBinding.instance.addPostFrameCallback((Duration _) {
          if (!mounted) {
            return;
          }
          if (_offersAnyControls) {
            if (opener.context != null && opener.canRequestFocus) {
              opener.requestFocus();
            } else {
              final FocusNode? fallback = _diagramFocusNode;
              if (fallback != null &&
                  fallback.context != null &&
                  fallback.canRequestFocus) {
                fallback.requestFocus();
              }
            }
          }
          setState(() {
            _expandedOpen = false;
          });
        });
      }),
    );
  }

  void _invokeOnTapMermaid(BuiltInMermaidSuccess result) {
    final MarkdownMermaidTapCallback? onTap = widget.onTapMermaid;
    if (onTap == null) {
      return;
    }
    onTap(
      context,
      MarkdownMermaidDiagram(
        code: widget.node.literal.trim(),
        compiledBytes: result.compiledBytes,
        svg: result.svg,
        logicalSize: result.logicalSize,
        semanticsLabel: result.semanticsLabel,
        brightness: widget.theme.brightness,
      ),
    );
  }

  void _copySource() {
    unawaited(
      Clipboard.setData(ClipboardData(text: fencedBlockCopyText(widget.node))),
    );
    _copiedResetTimer?.cancel();
    setState(() {
      _copied = true;
    });
    _copiedResetTimer = Timer(
      widget.theme.chromeMetrics.codeCopyFeedbackDuration,
      () {
        if (mounted) {
          setState(() {
            _copied = false;
          });
        }
      },
    );
  }

  void _handleRegionEnter(PointerEnterEvent event) => _setHovered(true);

  void _handleRegionExit(PointerExitEvent event) => _setHovered(false);

  /// Records a pointer that went down on a control, which reaches the
  /// control first and the card's region after it, so the card does not
  /// treat it as a tap on the diagram.
  void _handleOverlayPointerDown(PointerDownEvent event) {
    _overlayPointer = event.pointer;
  }

  void _handleRegionPointerEvent(PointerEvent event) {
    switch (event) {
      case PointerDownEvent():
        _handleBodyPointerDown(event);
      case PointerMoveEvent():
        _handleBodyPointerMove(event);
      case PointerUpEvent():
        _handleBodyPointerUp(event);
      case PointerCancelEvent():
        _handleBodyPointerCancel(event);
      default:
        break;
    }
  }

  void _handleBodyPointerDown(PointerDownEvent event) {
    if (event.pointer == _overlayPointer) {
      _overlayPointer = null;
      return;
    }
    if (event.kind != PointerDeviceKind.touch &&
        event.buttons != kPrimaryButton) {
      return;
    }
    _tapPointer = event.pointer;
    _tapDownPosition = event.position;
    _tapKind = event.kind;
    _tapExceededSlop = false;
  }

  void _handleBodyPointerMove(PointerMoveEvent event) {
    if (event.pointer != _tapPointer || _tapExceededSlop) {
      return;
    }
    if ((event.position - _tapDownPosition).distance > kTouchSlop) {
      _tapExceededSlop = true;
    }
  }

  void _handleBodyPointerCancel(PointerCancelEvent event) {
    if (event.pointer == _tapPointer) {
      _tapPointer = null;
    }
  }

  void _handleBodyPointerUp(PointerUpEvent event) {
    final BuiltInMermaidSuccess? result = _shownResult;
    if (event.pointer != _tapPointer || result == null) {
      return;
    }
    final bool tapped = !_tapExceededSlop;
    final PointerDeviceKind kind = _tapKind ?? event.kind;
    _tapPointer = null;
    if (!tapped) {
      return;
    }
    final DiagramViewInputs? inputs = _lastInputs;
    final bool canReset = inputs != null
        ? inputs.resolve(_currentViewState).canReset
        : false;
    if (widget.onTapMermaid != null && !canReset) {
      _invokeOnTapMermaid(result);
      return;
    }
    if (kind == PointerDeviceKind.touch && _offersAnyControls) {
      _setTouchRevealed(true);
    }
  }

  KeyEventResult _handleShownDiagramKeyEvent(FocusNode node, KeyEvent event) {
    final BuiltInMermaidSuccess? result = _shownResult;
    if (result == null) {
      return KeyEventResult.ignored;
    }
    return _handleDiagramKeyEvent(node, event, result);
  }

  /// The diagram's custom semantics actions, built when its semantics are
  /// described rather than with each layout.
  Map<CustomSemanticsAction, VoidCallback> _describeCustomSemanticsActions() {
    final BuiltInMermaidSuccess? result = _shownResult;
    return <CustomSemanticsAction, VoidCallback>{
      if (result != null && _hasExpandTarget)
        _expandSemanticsAction: () => _activateExpand(result),
      _copySemanticsAction: _copySource,
      if (_shownCanReset) _resetSemanticsAction: _resetView,
    };
  }

  KeyEventResult _handleDiagramKeyEvent(
    FocusNode node,
    KeyEvent event,
    BuiltInMermaidSuccess result,
  ) {
    final HardwareKeyboard kb = HardwareKeyboard.instance;
    if (kb.isControlPressed || kb.isMetaPressed || kb.isAltPressed) {
      return KeyEventResult.ignored;
    }
    if (event is KeyDownEvent && !kb.isShiftPressed && _hasExpandTarget) {
      final LogicalKeyboardKey key = event.logicalKey;
      if (key == LogicalKeyboardKey.enter ||
          key == LogicalKeyboardKey.numpadEnter ||
          key == LogicalKeyboardKey.space) {
        _activateExpand(result);
        return KeyEventResult.handled;
      }
    }
    if (!widget.diagramViewer) {
      return KeyEventResult.ignored;
    }
    final DiagramViewInputs? inputs = _lastInputs;
    return handleDiagramViewKeyEvent(
      event,
      chrome: widget.theme.chromeMetrics,
      view: inputs?.resolve(_currentViewState),
      onZoomBy: _zoomBy,
      onReset: _resetView,
      onPanBy: _panBy,
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_effectiveStreamingIncomplete) {
      _clearViewerChromeState();
      return _buildStreamingPreviewCard();
    }

    final BuiltInMermaidResult? activeResult = _result;
    if (activeResult == null) {
      _clearViewerChromeState();
      return _buildLoadingCard();
    }

    return switch (activeResult) {
      BuiltInMermaidSuccess() => _buildSuccessDiagram(activeResult),
      BuiltInMermaidFailure() => _buildFailureDiagram(activeResult),
    };
  }

  Widget _buildFailureDiagram(BuiltInMermaidFailure failure) {
    _clearViewerChromeState();
    return _buildInvalidFallbackCard(failure);
  }

  Widget _buildSuccessDiagram(BuiltInMermaidSuccess result) {
    final MarkdownThemeData theme = widget.theme;
    final Size targetSize = diagramNaturalSize(
      result.logicalSize,
      theme.fontSize,
    );

    final Widget graphic = createCompatVectorGraphic(
      loader: _CompiledMermaidBytesLoader(result.compiledBytes),
      width: targetSize.width,
      height: targetSize.height,
      fit: BoxFit.contain,
      strategy: RenderingStrategy.picture,
      excludeFromSemantics: true,
      errorBuilder: (BuildContext ctx, Object error, StackTrace _) =>
          _buildInvalidFallbackCard(
            BuiltInMermaidFailure(
              code: 'decodeFailed',
              message: 'Unable to display Mermaid graphic: $error',
            ),
          ),
    );

    final MarkdownChromeMetrics chrome = theme.chromeMetrics;
    // One value for the card's padding and border, read by both the padding
    // and the geometry, so the two cannot disagree.
    final EdgeInsets insets = EdgeInsets.all(
      chrome.mermaidCardPadding +
          (themeDrawsLine(chrome.cardBorderWidth) ? chrome.cardBorderWidth : 0),
    );
    final bool offersControls = _offersAnyControls;
    final double minHeight = offersControls ? controlRowMinHeight(chrome) : 0;
    final Widget naturalGraphic = SizedBox.fromSize(
      size: targetSize,
      child: graphic,
    );

    return MarkdownDiagramCardSizing(
      natural: targetSize,
      insets: insets,
      minHeight: minHeight,
      child: LayoutBuilder(
        builder: (BuildContext ctx, BoxConstraints constraints) {
          final DiagramCardGeometry card = resolveDiagramCardWithin(
            constraints,
            natural: targetSize,
            insets: insets,
            minHeight: minHeight,
          );
          final DiagramViewInputs inputs = DiagramViewInputs(
            natural: targetSize,
            viewport: card.viewport,
            fitHeight: false,
            maxZoom: chrome.mermaidMaxZoom,
          );
          _lastInputs = inputs;
          final DiagramViewGeometry view = inputs.resolve(_currentViewState);
          final Widget cardContent = DecoratedBox(
            decoration: BoxDecoration(
              color: _mermaidTheme.cardBackground,
              borderRadius: BorderRadius.circular(chrome.cardBorderRadius),
              border: themeBorderAll(theme.border, chrome.cardBorderWidth),
            ),
            child: Padding(
              padding: insets,
              child: RepaintBoundary(
                child: MarkdownDiagramViewport(
                  natural: targetSize,
                  viewport: card.viewport,
                  geometry: view,
                  child: naturalGraphic,
                ),
              ),
            ),
          );

          if (!offersControls) {
            _hasPanRecognizer = false;
            return Semantics(
              container: true,
              label: result.semanticsLabel,
              child: cardContent,
            );
          }

          final bool canDragPan =
              widget.diagramViewer &&
              (view.pansHorizontally || view.pansVertically);
          _hasPanRecognizer = canDragPan;
          final MouseCursor cursor;
          if (_isMouseDragging && canDragPan) {
            cursor = SystemMouseCursors.grabbing;
          } else if (canDragPan) {
            cursor = SystemMouseCursors.grab;
          } else if (widget.onTapMermaid != null && !view.canReset) {
            cursor = SystemMouseCursors.zoomIn;
          } else {
            cursor = SystemMouseCursors.basic;
          }

          final bool showControls =
              _isHovered || _focusWithin || _touchRevealed || _expandedOpen;
          final DiagramControlsLayout? controlsLayout = showControls
              ? resolveDiagramControls(
                  card: card.card,
                  metrics: DiagramControlMetrics.fromChrome(chrome),
                  padOffered: widget.diagramViewer,
                  expandOffered: _hasExpandTarget,
                )
              : null;

          _shownResult = result;
          _shownCanReset = widget.diagramViewer && view.canReset;
          final bool focusRingShown =
              _diagramFocusRingVisible &&
              (_diagramFocusNode?.hasPrimaryFocus ?? false);
          // The chrome (focus-within, the ordered focus group and the control
          // stack) mounts the first time anything needs it and then stays.
          if (showControls || canDragPan || focusRingShown) {
            _chromeMounted = true;
          }

          final Widget diagramBody = buildDiagramViewportSemantics(
            key: _diagramBodyKey,
            label: result.semanticsLabel,
            view: view,
            chrome: chrome,
            viewerEnabled: widget.diagramViewer,
            onZoomBy: _zoomBy,
            onPanBy: _panBy,
            describeCustomSemanticsActions:
                _describeCustomSemanticsActionsCallback,
            child: Focus(
              focusNode: _ensureDiagramFocusNode(),
              onFocusChange: _onDiagramFocusChange,
              onKeyEvent: _diagramKeyEventCallback,
              child: cardContent,
            ),
          );

          if (!_chromeMounted) {
            return _DiagramPointerRegion(
              cursor: cursor,
              onEnter: _regionEnterCallback,
              onExit: _regionExitCallback,
              onPointerEvent: _regionPointerCallback,
              child: diagramBody,
            );
          }

          return _DiagramPointerRegion(
            cursor: cursor,
            onEnter: _regionEnterCallback,
            onExit: _regionExitCallback,
            onPointerEvent: _regionPointerCallback,
            child: Focus(
              canRequestFocus: false,
              skipTraversal: true,
              includeSemantics: false,
              onFocusChange: _setFocusWithin,
              child: FocusTraversalGroup(
                policy: OrderedTraversalPolicy(),
                child: Stack(
                  // The card keeps the constraints it had at rest, so mounting
                  // the chrome does not lay the card out again.
                  fit: StackFit.passthrough,
                  children: <Widget>[
                    FocusTraversalOrder(
                      order: const NumericFocusOrder(0.0),
                      child: diagramBody,
                    ),
                    if (canDragPan)
                      Positioned.fill(
                        child: RawGestureDetector(
                          behavior: HitTestBehavior.translucent,
                          excludeFromSemantics: true,
                          gestures: <Type, GestureRecognizerFactory>{
                            PanGestureRecognizer:
                                GestureRecognizerFactoryWithHandlers<
                                  PanGestureRecognizer
                                >(
                                  () => PanGestureRecognizer(
                                    supportedDevices: const <PointerDeviceKind>{
                                      PointerDeviceKind.mouse,
                                    },
                                  ),
                                  (PanGestureRecognizer instance) {
                                    instance.dragStartBehavior =
                                        DragStartBehavior.down;
                                    instance.onStart = (_) {
                                      _tapPointer = null;
                                      _setMouseDragging(true);
                                    };
                                    instance.onUpdate =
                                        (DragUpdateDetails details) {
                                          _panBy(details.delta);
                                        };
                                    instance.onEnd = (_) {
                                      _setMouseDragging(false);
                                    };
                                    instance.onCancel = () {
                                      _setMouseDragging(false);
                                    };
                                  },
                                ),
                          },
                        ),
                      ),
                    if (focusRingShown)
                      Positioned.fill(
                        child: IgnorePointer(
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(
                                chrome.cardBorderRadius,
                              ),
                              border: themeBorderAll(
                                theme.accent,
                                chrome.focusBorderWidth,
                              ),
                            ),
                          ),
                        ),
                      ),
                    if (controlsLayout != null &&
                        controlsLayout.toolbarControls.isNotEmpty)
                      PositionedDirectional(
                        top: chrome.mermaidToolbarOffset,
                        end: chrome.mermaidToolbarOffset,
                        child: _buildDiagramControlsChrome(
                          theme: theme,
                          cardBackground: _mermaidTheme.cardBackground,
                          chrome: chrome,
                          onPointerDown: _overlayPointerDownCallback,
                          child: _buildDiagramControlRow(
                            controlsLayout.toolbarControls,
                            chrome: chrome,
                            buildButton: (DiagramControlKind kind) =>
                                _buildInlineControlButton(
                                  kind,
                                  result: result,
                                  view: view,
                                  theme: theme,
                                  chrome: chrome,
                                ),
                          ),
                        ),
                      ),
                    if (controlsLayout != null && controlsLayout.hasPad)
                      PositionedDirectional(
                        bottom: chrome.mermaidToolbarOffset,
                        end: chrome.mermaidToolbarOffset,
                        child: _buildDiagramControlsChrome(
                          theme: theme,
                          cardBackground: _mermaidTheme.cardBackground,
                          chrome: chrome,
                          onPointerDown: _overlayPointerDownCallback,
                          child: _buildDiagramPadGrid(
                            controlsLayout.padRows,
                            chrome: chrome,
                            buildButton: (DiagramControlKind kind) =>
                                _buildInlineControlButton(
                                  kind,
                                  result: result,
                                  view: view,
                                  theme: theme,
                                  chrome: chrome,
                                ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildInlineControlButton(
    DiagramControlKind kind, {
    required BuiltInMermaidSuccess result,
    required DiagramViewGeometry view,
    required MarkdownThemeData theme,
    required MarkdownChromeMetrics chrome,
  }) => _buildDiagramControlButton(
    kind,
    view: view,
    theme: theme,
    chrome: chrome,
    onZoomBy: _zoomBy,
    onReset: _resetView,
    onPanBy: _panBy,
    onExpand: () => _activateExpand(result),
    expandFocusNode: kind == DiagramControlKind.expand
        ? _ensureExpandFocusNode()
        : null,
    onCopy: _copySource,
    copied: _copied,
  );

  Widget _buildLoadingCard() {
    final MarkdownThemeData theme = widget.theme;
    final MarkdownChromeMetrics chrome = theme.chromeMetrics;
    return SelectionContainer.disabled(
      child: Semantics(
        container: true,
        label: 'Mermaid diagram preview',
        excludeSemantics: true,
        child: Container(
          width: double.infinity,
          padding:
              chrome.mermaidCardPadding == 14.0 &&
                  chrome.mermaidLoadingVerticalPadding == 20.0
              ? const EdgeInsets.symmetric(horizontal: 14.0, vertical: 20.0)
              : EdgeInsets.symmetric(
                  horizontal: chrome.mermaidCardPadding,
                  vertical: chrome.mermaidLoadingVerticalPadding,
                ),
          decoration: BoxDecoration(
            color: _mermaidTheme.cardBackground,
            borderRadius: BorderRadius.circular(chrome.cardBorderRadius),
            border: themeBorderAll(theme.border, chrome.cardBorderWidth),
          ),
          child: Center(
            child: Text(
              'Mermaid diagram preview',
              style: TextStyle(
                color: theme.muted,
                fontSize: theme.fontSize * chrome.mermaidLoadingFontScale,
                fontFamily: theme.fontFamily,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildStreamingPreviewCard() {
    final MarkdownThemeData theme = widget.theme;
    final MarkdownChromeMetrics chrome = theme.chromeMetrics;
    final String trimmed = widget.node.literal.endsWith('\n')
        ? widget.node.literal.substring(0, widget.node.literal.length - 1)
        : widget.node.literal;
    final EdgeInsets bodyPadding = chrome.codeBodyPadding == 12.0
        ? const EdgeInsets.all(12.0)
        : EdgeInsets.all(chrome.codeBodyPadding);
    return Semantics(
      container: true,
      label: 'Mermaid diagram preview',
      child: Container(
        width: double.infinity,
        decoration: BoxDecoration(
          color: theme.codeBackground,
          borderRadius: BorderRadius.circular(chrome.cardBorderRadius),
          border: themeBorderAll(theme.border, chrome.cardBorderWidth),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            SelectionContainer.disabled(
              child: ExcludeSemantics(
                child: Container(
                  padding:
                      chrome.codeHeaderPaddingHorizontal == 12.0 &&
                          chrome.codeHeaderPaddingVertical == 6.0
                      ? const EdgeInsets.symmetric(
                          horizontal: 12.0,
                          vertical: 6.0,
                        )
                      : EdgeInsets.symmetric(
                          horizontal: chrome.codeHeaderPaddingHorizontal,
                          vertical: chrome.codeHeaderPaddingVertical,
                        ),
                  decoration: BoxDecoration(
                    border: Border(
                      bottom: themeBorderSide(
                        theme.border,
                        chrome.cardBorderWidth,
                      ),
                    ),
                  ),
                  child: Row(
                    children: <Widget>[
                      Container(
                        padding:
                            chrome.codeBadgePaddingHorizontal == 6.0 &&
                                chrome.codeBadgePaddingVertical == 2.0
                            ? const EdgeInsets.symmetric(
                                horizontal: 6.0,
                                vertical: 2.0,
                              )
                            : EdgeInsets.symmetric(
                                horizontal: chrome.codeBadgePaddingHorizontal,
                                vertical: chrome.codeBadgePaddingVertical,
                              ),
                        decoration: BoxDecoration(
                          color: theme.border.withValues(
                            alpha: chrome.codeBadgeFillAlpha,
                          ),
                          borderRadius: BorderRadius.circular(
                            chrome.codeBadgeBorderRadius,
                          ),
                        ),
                        child: Text(
                          'mermaid',
                          style: TextStyle(
                            color: theme.muted,
                            fontSize:
                                theme.codeFontSize * chrome.codeBadgeFontScale,
                            fontWeight: codeBadgeFontWeight,
                            fontFamily: theme.effectiveCodeFontFamily,
                            fontFamilyFallback:
                                MarkdownThemeData.defaultCodeFontFallback,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8.0),
                      Expanded(
                        child: Text(
                          'Mermaid diagram preview',
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: theme.muted,
                            fontSize: theme.fontSize * chrome.codeCopyFontScale,
                            fontFamily: theme.fontFamily,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            if (trimmed.isNotEmpty)
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                padding: bodyPadding,
                child: MarkdownRichText(
                  trimmed,
                  style: theme.codeTextStyle(),
                  codeTabStops: true,
                ),
              )
            else
              Padding(
                padding: bodyPadding,
                child: MarkdownRichText(
                  'Waiting for diagram definition...',
                  style: TextStyle(
                    color: theme.muted,
                    fontSize:
                        theme.fontSize * chrome.mermaidStreamingHintFontScale,
                    fontStyle: FontStyle.italic,
                    fontFamily: theme.fontFamily,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildInvalidFallbackCard(BuiltInMermaidFailure failure) {
    final MarkdownThemeData theme = widget.theme;
    final MarkdownChromeMetrics chrome = theme.chromeMetrics;
    final String trimmed = widget.node.literal.endsWith('\n')
        ? widget.node.literal.substring(0, widget.node.literal.length - 1)
        : widget.node.literal;
    final Color warningAccent = theme.alertPalette.warning.foreground;
    final Color warningBg = Color.alphaBlend(
      theme.alertPalette.warning.background,
      theme.codeBackground,
    );
    final EdgeInsets badgePadding =
        chrome.codeBadgePaddingHorizontal == 6.0 &&
            chrome.codeBadgePaddingVertical == 2.0
        ? const EdgeInsets.symmetric(horizontal: 6.0, vertical: 2.0)
        : EdgeInsets.symmetric(
            horizontal: chrome.codeBadgePaddingHorizontal,
            vertical: chrome.codeBadgePaddingVertical,
          );

    return Semantics(
      container: true,
      label: 'Mermaid diagram source',
      child: Container(
        width: double.infinity,
        decoration: BoxDecoration(
          color: theme.codeBackground,
          borderRadius: BorderRadius.circular(chrome.cardBorderRadius),
          border: themeBorderAll(theme.border, chrome.cardBorderWidth),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Container(
              padding:
                  chrome.codeHeaderPaddingHorizontal == 12.0 &&
                      chrome.codeHeaderPaddingVertical == 6.0
                  ? const EdgeInsets.symmetric(horizontal: 12.0, vertical: 6.0)
                  : EdgeInsets.symmetric(
                      horizontal: chrome.codeHeaderPaddingHorizontal,
                      vertical: chrome.codeHeaderPaddingVertical,
                    ),
              decoration: BoxDecoration(
                border: Border(
                  bottom: themeBorderSide(theme.border, chrome.cardBorderWidth),
                ),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: <Widget>[
                  SelectionContainer.disabled(
                    child: ExcludeSemantics(
                      child: Container(
                        padding: badgePadding,
                        decoration: BoxDecoration(
                          color: theme.border.withValues(
                            alpha: chrome.codeBadgeFillAlpha,
                          ),
                          borderRadius: BorderRadius.circular(
                            chrome.codeBadgeBorderRadius,
                          ),
                        ),
                        child: Text(
                          'mermaid',
                          style: TextStyle(
                            color: theme.muted,
                            fontSize:
                                theme.codeFontSize * chrome.codeBadgeFontScale,
                            fontWeight: codeBadgeFontWeight,
                            fontFamily: theme.effectiveCodeFontFamily,
                            fontFamilyFallback:
                                MarkdownThemeData.defaultCodeFontFallback,
                          ),
                        ),
                      ),
                    ),
                  ),
                  SelectionContainer.disabled(
                    child: MarkdownInteractiveAction(
                      onActivate: _copySource,
                      semanticLabel: _copied ? 'Copied' : 'Copy Mermaid source',
                      focusBorderColor: theme.accent,
                      focusBorderRadius: chrome.focusBorderRadius,
                      focusBorderWidth: chrome.focusBorderWidth,
                      child: Padding(
                        padding: badgePadding,
                        child: Text(
                          _copied ? 'Copied' : 'Copy',
                          style: TextStyle(
                            color: _copied ? theme.accent : theme.muted,
                            fontSize: theme.fontSize * chrome.codeCopyFontScale,
                            fontWeight: codeCopyFontWeight,
                            fontFamily: theme.fontFamily,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            if (trimmed.isNotEmpty)
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                padding: chrome.codeBodyPadding == 12.0
                    ? const EdgeInsets.all(12.0)
                    : EdgeInsets.all(chrome.codeBodyPadding),
                child: MarkdownRichText(
                  trimmed,
                  style: theme.codeTextStyle(),
                  codeTabStops: true,
                ),
              ),
            SelectionContainer.disabled(
              child: Container(
                padding:
                    chrome.codeHeaderPaddingHorizontal == 12.0 &&
                        chrome.mermaidErrorBannerVerticalPadding == 8.0
                    ? const EdgeInsets.symmetric(
                        horizontal: 12.0,
                        vertical: 8.0,
                      )
                    : EdgeInsets.symmetric(
                        horizontal: chrome.codeHeaderPaddingHorizontal,
                        vertical: chrome.mermaidErrorBannerVerticalPadding,
                      ),
                decoration: BoxDecoration(
                  color: warningBg,
                  border: Border(
                    top: themeBorderSide(theme.border, chrome.cardBorderWidth),
                  ),
                ),
                child: Text(
                  failure.message,
                  style: TextStyle(
                    color: warningAccent,
                    fontSize: theme.fontSize * chrome.codeCopyFontScale,
                    fontFamily: theme.fontFamily,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

final class _ExpandedMermaidDialog extends StatefulWidget {
  const _ExpandedMermaidDialog({
    required this.result,
    required this.copyText,
    required this.theme,
    required this.mermaidTheme,
    required this.textDirection,
  });

  final BuiltInMermaidSuccess result;
  final String copyText;
  final MarkdownThemeData theme;
  final DerivedMermaidTheme mermaidTheme;
  final TextDirection textDirection;

  @override
  State<_ExpandedMermaidDialog> createState() => _ExpandedMermaidDialogState();
}

final class _ExpandedMermaidDialogState extends State<_ExpandedMermaidDialog> {
  static const Map<ShortcutActivator, Intent> _dialogShortcuts =
      <ShortcutActivator, Intent>{
        SingleActivator(LogicalKeyboardKey.escape): DismissIntent(),
      };

  late final DiagramViewController _controller;
  late final FocusNode _viewportFocusNode;
  DiagramViewInputs? _lastInputs;
  bool _isDragging = false;
  double _lastGestureScale = 1.0;
  bool _viewportFocusRingVisible = false;
  bool _highlightModeListenerAttached = false;
  bool _copied = false;
  Timer? _copiedResetTimer;

  @override
  void initState() {
    super.initState();
    _controller = DiagramViewController()..addListener(_onControllerChanged);
    _viewportFocusNode = FocusNode(debugLabel: 'ExpandedMermaidViewport');
  }

  @override
  void dispose() {
    _detachHighlightModeListener();
    _controller.removeListener(_onControllerChanged);
    _controller.dispose();
    _viewportFocusNode.dispose();
    _copiedResetTimer?.cancel();
    super.dispose();
  }

  void _onControllerChanged() {
    if (!mounted) {
      return;
    }
    setState(() {});
  }

  void _attachHighlightModeListener() {
    if (_highlightModeListenerAttached) {
      return;
    }
    FocusManager.instance.addHighlightModeListener(_handleHighlightModeChange);
    _highlightModeListenerAttached = true;
  }

  void _detachHighlightModeListener() {
    if (!_highlightModeListenerAttached) {
      return;
    }
    FocusManager.instance.removeHighlightModeListener(
      _handleHighlightModeChange,
    );
    _highlightModeListenerAttached = false;
  }

  void _handleHighlightModeChange(FocusHighlightMode mode) {
    if (!mounted) {
      return;
    }
    final bool showRing =
        _viewportFocusNode.hasPrimaryFocus &&
        mode == FocusHighlightMode.traditional;
    if (_viewportFocusRingVisible != showRing) {
      setState(() {
        _viewportFocusRingVisible = showRing;
      });
    }
  }

  void _onViewportFocusChange(bool hasFocus) {
    final bool hasPrimary = _viewportFocusNode.hasPrimaryFocus;
    if (hasPrimary) {
      _attachHighlightModeListener();
    } else {
      _detachHighlightModeListener();
    }
    final bool showRing =
        hasPrimary &&
        FocusManager.instance.highlightMode == FocusHighlightMode.traditional;
    if (_viewportFocusRingVisible != showRing && mounted) {
      setState(() {
        _viewportFocusRingVisible = showRing;
      });
    }
  }

  void _setDragging(bool dragging) {
    if (_isDragging == dragging || !mounted) {
      return;
    }
    setState(() {
      _isDragging = dragging;
    });
  }

  void _zoomBy(double factor, {Offset? anchor}) {
    final DiagramViewInputs? inputs = _lastInputs;
    if (inputs == null) {
      return;
    }
    _controller.zoomBy(factor, inputs, anchor: anchor);
  }

  void _panBy(Offset delta) {
    final DiagramViewInputs? inputs = _lastInputs;
    if (inputs == null) {
      return;
    }
    _controller.panBy(delta, inputs);
  }

  void _resetView() {
    _controller.reset();
  }

  void _copySource() {
    unawaited(Clipboard.setData(ClipboardData(text: widget.copyText)));
    _copiedResetTimer?.cancel();
    setState(() {
      _copied = true;
    });
    _copiedResetTimer = Timer(
      widget.theme.chromeMetrics.codeCopyFeedbackDuration,
      () {
        if (mounted) {
          setState(() {
            _copied = false;
          });
        }
      },
    );
  }

  void _closeDialog() {
    unawaited(Navigator.of(context).maybePop());
  }

  void _handlePointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent || event.scrollDelta.dy == 0.0) {
      return;
    }
    GestureBinding.instance.pointerSignalResolver.register(event, (
      PointerSignalEvent resolved,
    ) {
      if (!mounted) {
        return;
      }
      final DiagramViewInputs? inputs = _lastInputs;
      if (inputs == null) {
        return;
      }
      final double step = widget.theme.chromeMetrics.mermaidZoomStep;
      final double factor = event.scrollDelta.dy < 0.0 ? step : 1.0 / step;
      _controller.zoomBy(factor, inputs, anchor: event.localPosition);
    });
  }

  void _handleScaleStart(ScaleStartDetails details) {
    _lastGestureScale = 1.0;
    _setDragging(true);
  }

  void _handleScaleUpdate(ScaleUpdateDetails details) {
    final DiagramViewInputs? inputs = _lastInputs;
    if (inputs == null) {
      return;
    }
    final double gestureScale = details.scale;
    final Offset prevFocal = details.localFocalPoint - details.focalPointDelta;
    if (gestureScale.isFinite &&
        gestureScale > 0.0 &&
        _lastGestureScale > 0.0) {
      final double stepFactor = gestureScale / _lastGestureScale;
      if ((stepFactor - 1.0).abs() > 1e-6) {
        _controller.zoomBy(stepFactor, inputs, anchor: prevFocal);
        _lastGestureScale = gestureScale;
      }
    }
    if (details.focalPointDelta != Offset.zero) {
      _controller.panBy(details.focalPointDelta, inputs);
    }
  }

  void _handleScaleEnd(ScaleEndDetails details) {
    _lastGestureScale = 1.0;
    _setDragging(false);
  }

  KeyEventResult _handleViewportKeyEvent(FocusNode node, KeyEvent event) {
    final DiagramViewInputs? inputs = _lastInputs;
    return handleDiagramViewKeyEvent(
      event,
      chrome: widget.theme.chromeMetrics,
      view: inputs?.resolve(_controller.value),
      onZoomBy: _zoomBy,
      onReset: _resetView,
      onPanBy: _panBy,
    );
  }

  Widget _buildExpandedPadButton(
    DiagramControlKind kind, {
    required DiagramViewGeometry view,
    required MarkdownThemeData theme,
    required MarkdownChromeMetrics chrome,
  }) => _buildDiagramControlButton(
    kind,
    view: view,
    theme: theme,
    chrome: chrome,
    onZoomBy: _zoomBy,
    onReset: _resetView,
    onPanBy: _panBy,
  );

  @override
  Widget build(BuildContext context) {
    final MarkdownThemeData theme = widget.theme;
    final MarkdownChromeMetrics chrome = theme.chromeMetrics;
    final EdgeInsets outerInset =
        MediaQuery.paddingOf(context) +
        EdgeInsets.all(chrome.mermaidViewerInset);
    final double borderInset = themeDrawsLine(chrome.cardBorderWidth)
        ? chrome.cardBorderWidth
        : 0.0;
    final double innerCornerRadius = math.max(
      0.0,
      chrome.cardBorderRadius - borderInset,
    );

    final Size natural = diagramNaturalSize(
      widget.result.logicalSize,
      theme.fontSize,
    );

    final Widget graphic = createCompatVectorGraphic(
      loader: _CompiledMermaidBytesLoader(widget.result.compiledBytes),
      width: natural.width,
      height: natural.height,
      fit: BoxFit.contain,
      strategy: RenderingStrategy.picture,
      excludeFromSemantics: true,
    );
    final Widget naturalGraphic = SizedBox.fromSize(
      size: natural,
      child: graphic,
    );

    final Widget header = SelectionContainer.disabled(
      child: Container(
        padding:
            chrome.codeHeaderPaddingHorizontal == 12.0 &&
                chrome.codeHeaderPaddingVertical == 6.0
            ? const EdgeInsets.symmetric(horizontal: 12.0, vertical: 6.0)
            : EdgeInsets.symmetric(
                horizontal: chrome.codeHeaderPaddingHorizontal,
                vertical: chrome.codeHeaderPaddingVertical,
              ),
        decoration: BoxDecoration(
          border: Border(
            bottom: themeBorderSide(theme.border, chrome.cardBorderWidth),
          ),
        ),
        child: Row(
          children: <Widget>[
            Expanded(
              child: ExcludeSemantics(
                child: Text(
                  widget.result.semanticsLabel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: theme.muted,
                    fontSize: theme.fontSize * chrome.codeCopyFontScale,
                    fontFamily: theme.fontFamily,
                    decoration: TextDecoration.none,
                  ),
                ),
              ),
            ),
            SizedBox(width: chrome.mermaidToolbarOffset),
            FocusTraversalOrder(
              order: const NumericFocusOrder(1.0),
              child: MarkdownInteractiveAction(
                onActivate: _copySource,
                semanticLabel: _copied ? 'Copied' : 'Copy Mermaid source',
                focusBorderColor: theme.accent,
                focusBorderRadius: chrome.focusBorderRadius,
                focusBorderWidth: chrome.focusBorderWidth,
                child: SizedBox.square(
                  dimension: chrome.mermaidControlSize,
                  child: CustomPaint(
                    painter: DiagramGlyphPainter(
                      glyph: _copied ? DiagramGlyph.check : DiagramGlyph.copy,
                      color: _copied ? theme.accent : theme.foreground,
                      controlSize: chrome.mermaidControlSize,
                    ),
                  ),
                ),
              ),
            ),
            SizedBox(width: chrome.mermaidControlGap),
            FocusTraversalOrder(
              order: const NumericFocusOrder(2.0),
              child: MarkdownInteractiveAction(
                onActivate: _closeDialog,
                semanticLabel: 'Close diagram',
                focusBorderColor: theme.accent,
                focusBorderRadius: chrome.focusBorderRadius,
                focusBorderWidth: chrome.focusBorderWidth,
                child: SizedBox.square(
                  dimension: chrome.mermaidControlSize,
                  child: CustomPaint(
                    painter: DiagramGlyphPainter(
                      glyph: DiagramGlyph.close,
                      color: theme.foreground,
                      controlSize: chrome.mermaidControlSize,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );

    final Widget body = LayoutBuilder(
      builder: (BuildContext ctx, BoxConstraints constraints) {
        final Size viewportSize = constraints.biggest;
        final DiagramViewInputs inputs = DiagramViewInputs(
          natural: natural,
          viewport: viewportSize,
          fitHeight: true,
          maxZoom: chrome.mermaidMaxZoom,
        );
        _lastInputs = inputs;
        final DiagramViewGeometry view = inputs.resolve(_controller.value);
        final DiagramControlsLayout padLayout = resolveDiagramControls(
          card: viewportSize,
          metrics: DiagramControlMetrics.fromChrome(chrome),
          padOffered: true,
          expandOffered: false,
        );
        final List<DiagramControlKind> compactPadControls = padLayout.hasPad
            ? const <DiagramControlKind>[]
            : <DiagramControlKind>[
                for (final DiagramControlKind kind in padLayout.toolbarControls)
                  if (kind != DiagramControlKind.expand &&
                      kind != DiagramControlKind.copy)
                    kind,
              ];

        final bool canPan = view.pansHorizontally || view.pansVertically;
        final MouseCursor cursor = _isDragging && canPan
            ? SystemMouseCursors.grabbing
            : canPan
            ? SystemMouseCursors.grab
            : SystemMouseCursors.basic;

        final Map<CustomSemanticsAction, VoidCallback> customActions =
            <CustomSemanticsAction, VoidCallback>{
              _copySemanticsAction: _copySource,
              if (view.canReset) _resetSemanticsAction: _resetView,
            };

        return Stack(
          children: <Widget>[
            Positioned.fill(
              child: buildDiagramViewportSemantics(
                label: widget.result.semanticsLabel,
                view: view,
                chrome: chrome,
                viewerEnabled: true,
                onZoomBy: _zoomBy,
                onPanBy: _panBy,
                customSemanticsActions: customActions,
                child: FocusTraversalOrder(
                  order: const NumericFocusOrder(0.0),
                  child: Focus(
                    key: debugExpandedMermaidViewportKey,
                    autofocus: true,
                    focusNode: _viewportFocusNode,
                    onFocusChange: _onViewportFocusChange,
                    onKeyEvent: _handleViewportKeyEvent,
                    child: MouseRegion(
                      cursor: cursor,
                      child: Listener(
                        behavior: HitTestBehavior.opaque,
                        onPointerSignal: _handlePointerSignal,
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          excludeFromSemantics: true,
                          dragStartBehavior: DragStartBehavior.down,
                          onScaleStart: _handleScaleStart,
                          onScaleUpdate: _handleScaleUpdate,
                          onScaleEnd: _handleScaleEnd,
                          child: RepaintBoundary(
                            child: MarkdownDiagramViewport(
                              natural: natural,
                              viewport: viewportSize,
                              geometry: view,
                              child: naturalGraphic,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            if (_viewportFocusRingVisible && _viewportFocusNode.hasPrimaryFocus)
              Positioned.fill(
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.vertical(
                        bottom: Radius.circular(innerCornerRadius),
                      ),
                      border: themeBorderAll(
                        theme.accent,
                        chrome.focusBorderWidth,
                      ),
                    ),
                  ),
                ),
              ),
            if (padLayout.hasPad)
              PositionedDirectional(
                bottom: chrome.mermaidToolbarOffset,
                end: chrome.mermaidToolbarOffset,
                child: _buildDiagramControlsChrome(
                  theme: theme,
                  cardBackground: widget.mermaidTheme.cardBackground,
                  chrome: chrome,
                  child: _buildDiagramPadGrid(
                    padLayout.padRows,
                    chrome: chrome,
                    buildButton: (DiagramControlKind kind) =>
                        _buildExpandedPadButton(
                          kind,
                          view: view,
                          theme: theme,
                          chrome: chrome,
                        ),
                  ),
                ),
              )
            else if (compactPadControls.isNotEmpty)
              PositionedDirectional(
                top: chrome.mermaidToolbarOffset,
                end: chrome.mermaidToolbarOffset,
                child: _buildDiagramControlsChrome(
                  theme: theme,
                  cardBackground: widget.mermaidTheme.cardBackground,
                  chrome: chrome,
                  child: _buildDiagramControlRow(
                    compactPadControls,
                    chrome: chrome,
                    buildButton: (DiagramControlKind kind) =>
                        _buildExpandedPadButton(
                          kind,
                          view: view,
                          theme: theme,
                          chrome: chrome,
                        ),
                  ),
                ),
              ),
          ],
        );
      },
    );

    return Directionality(
      textDirection: widget.textDirection,
      child: Shortcuts(
        shortcuts: _dialogShortcuts,
        child: Actions(
          actions: <Type, Action<Intent>>{
            DismissIntent: CallbackAction<DismissIntent>(
              onInvoke: (DismissIntent _) {
                _closeDialog();
                return null;
              },
            ),
          },
          child: Padding(
            padding: outerInset,
            child: Semantics(
              key: debugExpandedMermaidSurfaceKey,
              scopesRoute: true,
              namesRoute: true,
              explicitChildNodes: true,
              label: widget.result.semanticsLabel,
              child: FocusTraversalGroup(
                policy: OrderedTraversalPolicy(),
                child: DefaultTextStyle(
                  style: TextStyle(
                    color: theme.foreground,
                    fontSize: theme.fontSize,
                    fontFamily: theme.fontFamily,
                    decoration: TextDecoration.none,
                  ),
                  child: Listener(
                    behavior: HitTestBehavior.opaque,
                    child: SizedBox.expand(
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(
                          chrome.cardBorderRadius,
                        ),
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: widget.mermaidTheme.cardBackground,
                          ),
                          child: DecoratedBox(
                            position: DecorationPosition.foreground,
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(
                                chrome.cardBorderRadius,
                              ),
                              border: themeBorderAll(
                                theme.border,
                                chrome.cardBorderWidth,
                              ),
                            ),
                            child: Padding(
                              padding: EdgeInsets.all(borderInset),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: <Widget>[
                                  header,
                                  Expanded(child: body),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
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
}
