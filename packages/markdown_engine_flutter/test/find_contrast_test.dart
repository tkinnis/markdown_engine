import 'dart:math' as math;
import 'dart:typed_data' show ByteData;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart'
    show
        ContainerLayer,
        PaintingContext,
        RenderConstrainedBox,
        RenderDecoratedBox,
        RenderParagraph,
        RenderRepaintBoundary,
        SelectAllSelectionEvent,
        SelectionHandler,
        SemanticsData,
        SemanticsNode;
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine/markdown_engine.dart'
    show HeadingNode, TableCellNode, TableNode, TextNode;
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/block_renderer.dart'
    show MarkdownContainerItemWidget;
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show
        FastMarkdownText,
        FastTextChrome,
        MarkdownRenderEnvironment,
        MarkdownTextLeaf,
        RenderMarkdownParagraph,
        debugParagraphTables,
        debugRtlPlaceholderSlots;
import 'package:markdown_engine_flutter/src/find_highlight.dart'
    show
        MarkdownFindPass,
        MarkdownFindPaint,
        markdownTableRowFill,
        resolveMarkdownSurface;
import 'package:markdown_engine_flutter/src/flow_padding.dart'
    show RenderMarkdownFlowPadding;
import 'package:markdown_engine_flutter/src/inline_controls.dart'
    show shouldAssembleInlineSemantics;
import 'package:markdown_engine_flutter/src/shifted_runs.dart' show shiftBoxes;
import 'package:markdown_engine_flutter/src/streaming_canvas.dart'
    show
        MarkdownStreamingCanvasLeaf,
        MarkdownStreamingCanvasPayload,
        RenderMarkdownStreamingCanvas;
import 'package:markdown_engine_flutter/src/table_span_layout.dart'
    show MarkdownTable, MarkdownTableCell, RenderMarkdownTable;
import 'package:markdown_engine_flutter/src/text_layout.dart'
    show MarkdownMirroredText;
import 'package:markdown_engine_flutter/src/theme.dart'
    show markdownContainerTheme;

const Color _black = Color(0xFF000000);
const Color _white = Color(0xFFFFFFFF);

/// The WCAG 2 contrast ratio of two opaque colours.
double _contrast(Color a, Color b) {
  final double la = a.computeLuminance();
  final double lb = b.computeLuminance();
  return (math.max(la, lb) + 0.05) / (math.min(la, lb) + 0.05);
}

String _hex(Color c) => c.toARGB32().toRadixString(16).padLeft(8, '0');

/// Checks the rule for [fill] over [surface] and adds a line to [failures]
/// when the result is not opaque black or white, is not the one of the two
/// with the larger ratio against the composite, or contrasts below 4.58.
void _check(Color fill, Color surface, List<String> failures) {
  final Color composite = Color.alphaBlend(fill, surface);
  final Color result = markdownTextOnFill(fill: fill, surface: surface);
  final double onBlack = _contrast(composite, _black);
  final double onWhite = _contrast(composite, _white);
  final Color expected = onBlack >= onWhite ? _black : _white;
  final String where = 'fill ${_hex(fill)} over ${_hex(surface)}';
  if (result != _black && result != _white) {
    failures.add('$where: ${_hex(result)} is not opaque black or white');
    return;
  }
  if (result != expected) {
    failures.add(
      '$where: ${_hex(result)} where ${_hex(expected)} contrasts more '
      '(black ${onBlack.toStringAsFixed(2)}, '
      'white ${onWhite.toStringAsFixed(2)})',
    );
  }
  final double ratio = _contrast(composite, result);
  if (ratio < 4.58) {
    failures.add(
      '$where: ${_hex(result)} contrasts ${ratio.toStringAsFixed(2)}',
    );
  }
}

/// Every 0x10 step of a channel from 0x00 to 0xFF inclusive (17 values).
final List<int> _gridSteps = <int>[
  for (int v = 0x00; v < 0x100; v += 0x10) v,
  0xFF,
];

/// Opaque surfaces spread over the luminance range.
const List<Color> _surfaces = <Color>[
  Color(0xFFFFFFFF),
  Color(0xFF000000),
  Color(0xFF0F172A),
  Color(0xFF141218),
  Color(0xFFFEF7FF),
  Color(0xFF0D1117),
  Color(0xFF161B22),
  Color(0xFF1E293B),
  Color(0xFFE2E8F0),
  Color(0xFFF6F8FA),
  Color(0xFF101010),
  Color(0xFF202020),
  Color(0xFF303030),
  Color(0xFF404040),
  Color(0xFF505050),
  Color(0xFF606060),
  Color(0xFF707070),
  Color(0xFF808080),
  Color(0xFF909090),
  Color(0xFFA0A0A0),
  Color(0xFFB0B0B0),
  Color(0xFFC0C0C0),
  Color(0xFFD0D0D0),
  Color(0xFFE0E0E0),
  Color(0xFFF0F0F0),
  Color(0xFFFF0000),
  Color(0xFF00FF00),
  Color(0xFF0000FF),
  Color(0xFFFFFF00),
  Color(0xFF00FFFF),
  Color(0xFFFF00FF),
  Color(0xFF808000),
];

/// Fill colours laid over every surface at each tested alpha: a 5³ RGB grid
/// and the usual find colours.
final List<int> _fillRgbs = <int>[
  for (final int r in const <int>[0x00, 0x40, 0x80, 0xC0, 0xFF])
    for (final int g in const <int>[0x00, 0x40, 0x80, 0xC0, 0xFF])
      for (final int b in const <int>[0x00, 0x40, 0x80, 0xC0, 0xFF])
        (r << 16) | (g << 8) | b,
  0xEAB308,
  0xFACC15,
  0xF59E0B,
  0xFF9632,
  0x2563EB,
];

/// The text leaves of [span], each with the style it inherits merged in.
List<TextSpan> _leafSpans(InlineSpan? span) {
  final List<TextSpan> leaves = <TextSpan>[];
  void walk(InlineSpan? node, TextStyle? inherited) {
    if (node is! TextSpan) {
      return;
    }
    final TextStyle? merged = inherited == null
        ? node.style
        : (node.style == null ? inherited : inherited.merge(node.style));
    if (node.text != null && node.text!.isNotEmpty) {
      leaves.add(TextSpan(text: node.text, style: merged));
    }
    for (final InlineSpan child in node.children ?? const <InlineSpan>[]) {
      walk(child, merged);
    }
  }

  walk(span, null);
  return leaves;
}

/// What draws a text leaf of a view: a [FastMarkdownText], a [RichText] or
/// the streaming canvas.
enum _TextPath { fast, widget, canvas }

/// Every text leaf of the mounted views whose text is [text], with the path
/// that draws it. Fails when there is none.
List<({TextSpan span, _TextPath path})> _leavesWithText(
  WidgetTester tester,
  String text,
) {
  final List<({TextSpan span, _TextPath path})> found =
      <({TextSpan span, _TextPath path})>[];
  void add(InlineSpan? root, _TextPath path) {
    for (final TextSpan leaf in _leafSpans(root)) {
      if (leaf.text == text) {
        found.add((span: leaf, path: path));
      }
    }
  }

  for (final Widget w in tester.allWidgets) {
    if (w is RichText) {
      add(w.text, _TextPath.widget);
    } else if (w is FastMarkdownText) {
      add(w.textSpan, _TextPath.fast);
    }
  }
  for (final RenderMarkdownStreamingCanvas canvas
      in tester.renderObjectList<RenderMarkdownStreamingCanvas>(
        find.byType(MarkdownStreamingCanvasLeaf),
      )) {
    for (final ({
          String plainText,
          InlineSpan? span,
          Offset offset,
          double width,
          int lineCount,
        })
        run
        in canvas.debugTextRuns) {
      add(run.span, _TextPath.canvas);
    }
  }
  expect(found, isNotEmpty, reason: 'no text leaf "$text" is mounted');
  return found;
}

/// The colour [style] draws its decorations in.
Color? _lineColor(TextStyle? style) => style?.decorationColor ?? style?.color;

/// Pumps a [MarkdownView] of [data]. With [plainAmbient] the view sits under
/// a default text style that sets no decoration colour, so a decoration the
/// view builds without a colour draws in its text colour.
Future<void> _pumpView(
  WidgetTester tester,
  String data, {
  required MarkdownThemeData theme,
  MarkdownOptions? options,
  bool plainAmbient = false,
}) async {
  final Widget view = MarkdownView(
    data,
    theme: theme,
    options: options,
    selectable: false,
    delegates: const MarkdownBuilderDelegates(
      imagePolicy: MarkdownImagePolicy.block,
    ),
  );
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: plainAmbient
            ? DefaultTextStyle(style: const TextStyle(), child: view)
            : view,
      ),
    ),
  );
  await tester.pump();
}

Future<void> _pumpDocument(
  WidgetTester tester,
  MarkdownDocument document, {
  required MarkdownThemeData theme,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: MarkdownView.document(
          document: document,
          theme: theme,
          selectable: false,
        ),
      ),
    ),
  );
  await tester.pump();
}

Future<void> _pumpStreaming(
  WidgetTester tester,
  String data, {
  required MarkdownThemeData theme,
}) async {
  final StreamingMarkdownController stream = StreamingMarkdownController();
  addTearDown(stream.dispose);
  stream.append(data);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: MarkdownView.streaming(
          controller: stream,
          theme: theme,
          selectable: false,
        ),
      ),
    ),
  );
  await tester.pump();
}

/// Expects every leaf of [text] to be drawn by [path] in [color].
void _expectLeaves(
  WidgetTester tester,
  String text, {
  required _TextPath path,
  required Color color,
}) {
  for (final ({TextSpan span, _TextPath path}) leaf in _leavesWithText(
    tester,
    text,
  )) {
    expect(leaf.path, path, reason: '"$text" is drawn by the expected path');
    expect(leaf.span.style?.color, color, reason: 'colour of "$text"');
  }
}

final class _FillSpyCanvas implements Canvas {
  final List<({Rect rect, Color color})> fills = <({Rect rect, Color color})>[];
  final List<({Offset p1, Offset p2, Color color})> lines =
      <({Offset p1, Offset p2, Color color})>[];
  final List<RRect> clipRRects = <RRect>[];
  int clipRRectsBeforeFirstFill = 0;

  @override
  void clipRRect(RRect rrect, {bool doAntiAlias = true}) {
    clipRRects.add(rrect);
    if (fills.isEmpty) {
      clipRRectsBeforeFirstFill++;
    }
  }

  @override
  void drawLine(Offset p1, Offset p2, Paint paint) {
    lines.add((p1: p1, p2: p2, color: paint.color));
  }

  @override
  void drawRect(Rect rect, Paint paint) {
    if (paint.style == PaintingStyle.fill) {
      fills.add((rect: rect, color: paint.color));
    }
  }

  @override
  Rect getLocalClipBounds() => const Rect.fromLTWH(0.0, 0.0, 4000.0, 4000.0);

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

final class _FillSpyPaintingContext extends PaintingContext {
  _FillSpyPaintingContext(this._canvas, Rect bounds)
    : super(ContainerLayer(), bounds);

  final _FillSpyCanvas _canvas;

  @override
  Canvas get canvas => _canvas;

  @override
  void paintChild(RenderObject child, Offset offset) {}
}

_FillSpyCanvas _recordFillPaint(RenderBox box, {Offset offset = Offset.zero}) {
  final _FillSpyCanvas canvas = _FillSpyCanvas();
  final _FillSpyPaintingContext ctx = _FillSpyPaintingContext(
    canvas,
    offset & box.size,
  );
  box.paint(ctx, offset);
  return canvas;
}

List<({Rect rect, Color color})> _recordFillRects(
  RenderBox box, {
  Offset offset = Offset.zero,
}) => _recordFillPaint(box, offset: offset).fills;

List<({Rect rect, Color color})> _fillsForRow(
  List<({Rect rect, Color color})> fills, {
  required double rowTop,
  required double rowHeight,
}) => fills
    .where(
      (({Rect rect, Color color}) f) =>
          f.rect.bottom > rowTop + 0.5 && f.rect.top < rowTop + rowHeight - 0.5,
    )
    .toList();

int _compareFillLeft(
  ({Rect rect, Color color}) a,
  ({Rect rect, Color color}) b,
) => a.rect.left.compareTo(b.rect.left);

/// The span [leaf] paints, find highlight included.
InlineSpan _paintedSpanOf(MarkdownTextLeaf leaf) {
  final RenderBox box = leaf.leafBox;
  return box is RenderMarkdownParagraph
      ? box.paintedText
      : (box as RenderParagraph).text;
}

/// The text and line colour the glyph at [offset] of [span] draws in, with
/// each colour inherited from the innermost span that sets it and a
/// `foreground` paint taking precedence over a text colour, as the paragraph
/// builder resolves them. A line with no colour of its own draws in the text
/// colour; `line` is `null` where the glyph draws no underline,
/// strikethrough or overline.
({Color? text, Color? line}) _paintedColorsAt(InlineSpan span, int offset) {
  int at = 0;
  ({Color? text, Color? line})? found;
  bool visit(
    InlineSpan node,
    Color? color,
    Color? foreground,
    Color? line,
    TextDecoration? decoration,
  ) {
    if (node is! TextSpan) {
      at += 1;
      return false;
    }
    final TextStyle? style = node.style;
    final Color? nodeColor = style?.color ?? color;
    final Color? nodeForeground = style?.foreground?.color ?? foreground;
    final Color? nodeLine = style?.decorationColor ?? line;
    final TextDecoration? nodeDecoration = style?.decoration ?? decoration;
    final String? text = node.text;
    if (text != null) {
      if (offset < at + text.length) {
        final Color? glyph = nodeForeground ?? nodeColor;
        final bool drawsLine =
            nodeDecoration != null && nodeDecoration != TextDecoration.none;
        found = (text: glyph, line: drawsLine ? nodeLine ?? glyph : null);
        return true;
      }
      at += text.length;
    }
    for (final InlineSpan child in node.children ?? const <InlineSpan>[]) {
      if (visit(child, nodeColor, nodeForeground, nodeLine, nodeDecoration)) {
        return true;
      }
    }
    return false;
  }

  visit(span, null, null, null, null);
  return found ?? (text: null, line: null);
}

/// The one mounted content leaf whose text holds [text].
MarkdownTextLeaf _leafHolding(WidgetTester tester, String text) {
  final List<MarkdownTextLeaf> leaves = <MarkdownTextLeaf>[
    for (final RenderObject ro
        in Set<RenderObject>.identity()..addAll(tester.allRenderObjects))
      if (ro case final MarkdownTextLeaf leaf
          when leaf.isContentLeaf && leaf.leafText.contains(text))
        leaf,
  ];
  expect(leaves, hasLength(1), reason: 'one content leaf holds "$text"');
  return leaves.single;
}

String _hexOrNull(Color? c) => c == null ? 'null' : _hex(c);

/// Pumps a [MarkdownView] of [data] with a live link handler and a find
/// controller, over a [ColoredBox] of [page] inside a [RepaintBoundary] keyed
/// [boundaryKey]. [theme] builds the view's theme under [appTheme].
Future<MarkdownController> _pumpFind(
  WidgetTester tester,
  String data, {
  required MarkdownThemeData Function(BuildContext context) theme,
  required Color page,
  ThemeData? appTheme,
  MarkdownOptions? options,
  Key? boundaryKey,
}) async {
  final MarkdownController controller = MarkdownController();
  addTearDown(controller.dispose);
  await tester.pumpWidget(
    MaterialApp(
      theme: appTheme,
      home: Scaffold(
        body: Builder(
          builder: (BuildContext context) => RepaintBoundary(
            key: boundaryKey,
            child: ColoredBox(
              color: page,
              child: MarkdownView(
                data,
                key: ValueKey<String>(data),
                controller: controller,
                theme: theme(context),
                options: options,
                selectable: false,
                delegates: MarkdownBuilderDelegates(
                  imagePolicy: MarkdownImagePolicy.block,
                  onTapLink: (String _, String? _) {},
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  return controller;
}

/// Highlights every match of [pattern], with the only match current when
/// [current] is set, and lets the highlight install.
Future<List<MarkdownTextMatch>> _highlight(
  WidgetTester tester,
  MarkdownController controller,
  Pattern pattern, {
  bool current = false,
}) async {
  final List<MarkdownTextMatch> found = controller.find(pattern);
  expect(found, isNotEmpty, reason: 'find "$pattern"');
  controller.setHighlights(found, current: current ? found.single : null);
  await tester.pump();
  await tester.pump();
  return found;
}

/// Checks every offset of [needle] in the leaf that holds it: the painted
/// fill is [findFill] over [spanFill] (or [findFill] alone), the glyph colour
/// contrasts at least 4.5 with that fill over [page], and the line colour is
/// the glyph colour. Adds the first failure to [failures].
void _checkMatchedText(
  WidgetTester tester,
  String label,
  String needle, {
  required Color findFill,
  required Color? spanFill,
  required Color page,
  required List<String> failures,
}) {
  final MarkdownTextLeaf leaf = _leafHolding(tester, needle);
  final int start = leaf.leafText.indexOf(needle);
  final Color expectedFill = spanFill == null
      ? findFill
      : Color.alphaBlend(findFill, spanFill);
  final Color composite = Color.alphaBlend(expectedFill, page);
  for (int o = start; o < start + needle.length; o++) {
    final Color? fill = leaf.debugFindFillAt(o);
    final Color? text = leaf.debugFindTextColorAt(o);
    final ({Color? text, Color? line}) painted = _paintedColorsAt(
      _paintedSpanOf(leaf),
      o,
    );
    if (fill != expectedFill) {
      failures.add(
        '$label: fill ${_hexOrNull(fill)} where ${_hex(expectedFill)}',
      );
      return;
    }
    if (text == null) {
      failures.add('$label: no find text colour at $o');
      return;
    }
    final double ratio = _contrast(text, composite);
    if (ratio < 4.5) {
      failures.add(
        '$label: text ${_hex(text)} contrasts ${ratio.toStringAsFixed(2)} '
        'on ${_hex(composite)}',
      );
      return;
    }
    if (painted.line != null && painted.line != text) {
      failures.add(
        '$label: line ${_hexOrNull(painted.line)} where text ${_hex(text)}',
      );
      return;
    }
  }
}

/// A theme of the contrast matrix: how the view's theme is built, under
/// which app theme, and the page colour the test expects under the view.
typedef _FindTheme = ({
  String name,
  ThemeData? app,
  MarkdownThemeData Function(BuildContext context) theme,
  Color page,
});

/// A construct of the contrast matrix: the source, its options, the theme
/// change it needs and the span fill its matched text sits on.
typedef _FindConstruct = ({
  String name,
  String data,
  MarkdownOptions? options,
  MarkdownThemeData Function(MarkdownThemeData theme)? adjust,
  Color? Function(MarkdownThemeData theme) spanFill,
});

final ColorScheme _m3Light = ColorScheme.fromSeed(
  seedColor: const Color(0xFF6750A4),
);
final ColorScheme _m3Dark = ColorScheme.fromSeed(
  seedColor: const Color(0xFF6750A4),
  brightness: Brightness.dark,
);
const Color _scaffold = Color(0xFF1A2228);

final List<_FindTheme> _findThemes = <_FindTheme>[
  (
    name: 'light()',
    app: null,
    theme: (_) => const MarkdownThemeData.light(),
    page: const Color(0xFFFFFFFF),
  ),
  (
    name: 'dark()',
    app: null,
    theme: (_) => const MarkdownThemeData.dark(),
    page: const Color(0xFF0F172A),
  ),
  (
    name: 'M3 light',
    app: null,
    theme: (_) => MarkdownThemeData.fromColorScheme(_m3Light),
    page: _m3Light.surface,
  ),
  (
    name: 'M3 dark',
    app: null,
    theme: (_) => MarkdownThemeData.fromColorScheme(_m3Dark),
    page: _m3Dark.surface,
  ),
  (
    name: 'fromTheme with a custom scaffold',
    app: ThemeData(
      colorScheme: ColorScheme.fromSeed(
        seedColor: const Color(0xFF00897B),
        brightness: Brightness.dark,
      ),
      scaffoldBackgroundColor: _scaffold,
    ),
    theme: MarkdownThemeData.fromTheme,
    page: _scaffold,
  ),
];

const Color _paintMarkFill = Color(0x8022C55E);

final MarkdownOptions _engineTags = MarkdownOptions.github().copyWith(
  htmlTagSet: MarkdownHtmlTagSet.engine,
);

/// The constructs matched over the page. A keycap's text, nested at any
/// depth, is drawn inside the keycap's widget, where find reaches it but
/// paints nothing, so no construct here has a keycap fill under the match.
final List<_FindConstruct> _pageConstructs = <_FindConstruct>[
  (
    name: 'heading',
    data: '# needle',
    options: null,
    adjust: null,
    spanFill: (_) => null,
  ),
  (
    name: 'body',
    data: 'needle',
    options: null,
    adjust: null,
    spanFill: (_) => null,
  ),
  (
    name: 'live link',
    data: '[needle](https://example.com)',
    options: null,
    adjust: null,
    spanFill: (_) => null,
  ),
  (
    name: 'emphasis',
    data: '*needle*',
    options: null,
    adjust: null,
    spanFill: (_) => null,
  ),
  (
    name: 'strikethrough',
    data: '~~needle~~',
    options: null,
    adjust: null,
    spanFill: (_) => null,
  ),
  (
    name: 'strikethrough link',
    data: '[~~needle~~](https://example.com)',
    options: null,
    adjust: null,
    spanFill: (_) => null,
  ),
  (
    name: 'abbr',
    data: '<abbr title="t">needle</abbr>',
    options: _engineTags,
    adjust: null,
    spanFill: (_) => null,
  ),
  (
    name: 'inline code',
    data: '`needle`',
    options: null,
    adjust: null,
    spanFill: (MarkdownThemeData t) => t.effectiveInlineCodeBackground,
  ),
  (
    name: '==mark==',
    data: '==needle==',
    options: null,
    adjust: null,
    spanFill: (MarkdownThemeData t) => t.highlightFill,
  ),
  (
    name: '<mark>',
    data: '<mark>needle</mark>',
    options: _engineTags,
    adjust: null,
    spanFill: (MarkdownThemeData t) => t.highlightFill,
  ),
  (
    name: '==mark== with a Paint highlightStyle',
    data: '==needle==',
    options: null,
    adjust: (MarkdownThemeData t) => t.copyWith(
      highlightStyle: TextStyle(background: Paint()..color = _paintMarkFill),
    ),
    // A Paint keeps its colour in single precision, so the fill is read back
    // from the theme's Paint.
    spanFill: (MarkdownThemeData t) => t.highlightStyle!.background!.color,
  ),
];

/// The colour of the pixel at [at] in [image], or fails when it lies outside.
Future<Color> _pixelAt(ui.Image image, Offset at) async {
  final ByteData? bytes = await image.toByteData(
    format: ui.ImageByteFormat.rawRgba,
  );
  final int x = at.dx.floor();
  final int y = at.dy.floor();
  expect(x >= 0 && x < image.width && y >= 0 && y < image.height, isTrue);
  final int i = (y * image.width + x) * 4;
  return Color.fromARGB(
    bytes!.getUint8(i + 3),
    bytes.getUint8(i),
    bytes.getUint8(i + 1),
    bytes.getUint8(i + 2),
  );
}

/// Whether every channel of [a] and [b] is within one 8-bit step.
bool _within1(Color a, Color b) {
  final int x = a.toARGB32();
  final int y = b.toARGB32();
  for (int shift = 0; shift < 32; shift += 8) {
    if ((((x >> shift) & 0xFF) - ((y >> shift) & 0xFF)).abs() > 1) {
      return false;
    }
  }
  return true;
}

/// The selection colour of the selection cases: Material's `primary` at 0.4
/// over the M3 dark scheme.
final Color _m3DarkSelection = _m3Dark.primary.withValues(alpha: 0.4);

/// Pumps a selectable [MarkdownView] of [data] with [controller] under a
/// [DefaultSelectionStyle] of [selection], over a [ColoredBox] of [page]
/// inside a [RepaintBoundary] keyed [boundaryKey], [inset] in from the
/// boundary's top-left corner. The same [controller] and [data] keep the
/// view's state across pumps, so a new [selection] changes only the colour.
/// [liveLinks] gives the view a link handler.
Future<void> _pumpSelectable(
  WidgetTester tester,
  String data,
  MarkdownController controller, {
  required MarkdownThemeData theme,
  required Color page,
  required Color selection,
  Key? boundaryKey,
  EdgeInsets inset = EdgeInsets.zero,
  TextDirection direction = TextDirection.ltr,
  bool liveLinks = false,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: RepaintBoundary(
          key: boundaryKey,
          child: ColoredBox(
            color: page,
            child: Padding(
              padding: inset,
              child: Directionality(
                textDirection: direction,
                child: DefaultSelectionStyle(
                  selectionColor: selection,
                  child: MarkdownView(
                    data,
                    key: ValueKey<String>(data),
                    controller: controller,
                    theme: theme,
                    delegates: MarkdownBuilderDelegates(
                      imagePolicy: MarkdownImagePolicy.block,
                      onTapLink: liveLinks ? (String _, String? _) {} : null,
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
  await tester.pump();
}

/// The global position of the left edge of the glyph at content [offset] of
/// [leaf], one pixel in, at the middle of its line.
Offset _glyphStart(MarkdownTextLeaf leaf, int offset) {
  final Rect rect = leaf.textRangeRect(offset, offset + 1)!;
  return leaf.leafBox.localToGlobal(rect.centerLeft + const Offset(1, 0));
}

/// The global position of the centre of the glyph at content [offset] of
/// [leaf].
Offset _glyphCentre(MarkdownTextLeaf leaf, int offset) =>
    leaf.leafBox.localToGlobal(leaf.textRangeRect(offset, offset + 1)!.center);

/// Presses a mouse at [from] and drags it to [to], leaving it down.
Future<TestGesture> _pressAndDrag(
  WidgetTester tester,
  Offset from,
  Offset to,
) async {
  final TestGesture gesture = await tester.createGesture(
    kind: PointerDeviceKind.mouse,
  );
  await gesture.down(from);
  await tester.pump();
  await gesture.moveTo(to);
  await tester.pump();
  return gesture;
}

/// The pixels of the [RepaintBoundary] keyed [boundaryKey] at the global
/// points [at].
Future<List<Color>> _pixelsAt(
  WidgetTester tester,
  GlobalKey boundaryKey,
  List<Offset> at,
) async {
  final RenderRepaintBoundary boundary =
      boundaryKey.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  return (await tester.runAsync(() async {
    final ui.Image image = await boundary.toImage();
    try {
      return <Color>[
        for (final Offset point in at)
          await _pixelAt(image, boundary.globalToLocal(point)),
      ];
    } finally {
      image.dispose();
    }
  }))!;
}

/// Expects the rule to turn matched text on [fill] from white over [page]
/// to black over [selection] composited on [page], so the case is
/// meaningful.
void _expectFlips(Color fill, Color page, Color selection) {
  expect(markdownTextOnFill(fill: fill, surface: page), _white);
  expect(
    markdownTextOnFill(fill: fill, surface: Color.alphaBlend(selection, page)),
    _black,
  );
}

void main() {
  group('markdownTextOnFill', () {
    test('every opaque fill on the 17-step RGB grid gets the black or white '
        'with the larger contrast ratio, at least 4.58', () {
      // Mutation: choose black when the composite's computeLuminance() is
      // above 0.5 (red at #B56D37, where white gives 4.03).
      final List<String> failures = <String>[];
      for (final int r in _gridSteps) {
        for (final int g in _gridSteps) {
          for (final int b in _gridSteps) {
            final Color fill = Color.fromARGB(0xFF, r, g, b);
            for (final Color surface in const <Color>[
              Color(0xFFFFFFFF),
              Color(0xFF0F172A),
            ]) {
              _check(fill, surface, failures);
            }
          }
        }
      }
      expect(_gridSteps, hasLength(17));
      expect(failures, isEmpty);
    });

    test('the dark current-match composite #B56D37 takes black', () {
      // Mutation: choose black when the composite's computeLuminance() is
      // above 0.5; white gives 4.03 here.
      const Color fill = Color(0xFFB56D37);
      const Color surface = Color(0xFF0F172A);
      expect(markdownTextOnFill(fill: fill, surface: surface), _black);
      expect(
        _contrast(fill, _black),
        greaterThanOrEqualTo(math.sqrt(21.0) - 0.001),
      );
      expect(_contrast(fill, _white), lessThan(4.5));
    });

    test('translucent fills are chosen against their composite over each of '
        '32 opaque surfaces', () {
      // Mutation: compare against the fill without compositing (red at
      // 0x66EAB308 over #0F172A, where black gives 2.89).
      expect(_surfaces, hasLength(32));
      expect(_surfaces.toSet(), hasLength(32));
      final List<double> luminances = <double>[
        for (final Color s in _surfaces) s.computeLuminance(),
      ]..sort();
      expect(luminances.first, 0.0);
      expect(luminances.last, 1.0);
      final List<String> failures = <String>[];
      for (final int alpha in const <int>[0x00, 0x66, 0xB3, 0xFF]) {
        for (final int rgb in _fillRgbs) {
          final Color fill = Color((alpha << 24) | rgb);
          for (final Color surface in _surfaces) {
            _check(fill, surface, failures);
          }
        }
      }
      expect(failures, isEmpty);
    });

    test('a translucent yellow over a dark page takes white', () {
      // Mutation: compare against the fill without compositing; black
      // gives 2.89 against the composite.
      const Color fill = Color(0x66EAB308);
      const Color surface = Color(0xFF0F172A);
      expect(markdownTextOnFill(fill: fill, surface: surface), _white);
      expect(_contrast(Color.alphaBlend(fill, surface), _black), lessThan(3.0));
    });

    test(
      'the default inline code chips are chosen against their composite',
      () {
        final List<String> failures = <String>[];
        _check(const Color(0x1F818B98), const Color(0xFFFFFFFF), failures);
        _check(const Color(0x33656C76), const Color(0xFF0F172A), failures);
        expect(failures, isEmpty);
        expect(
          markdownTextOnFill(
            fill: const Color(0x1F818B98),
            surface: const Color(0xFFFFFFFF),
          ),
          _black,
        );
        expect(
          markdownTextOnFill(
            fill: const Color(0x33656C76),
            surface: const Color(0xFF0F172A),
          ),
          _white,
        );
      },
    );

    test('a translucent surface fails the debug assertion', () {
      expect(
        () => markdownTextOnFill(
          fill: const Color(0x66EAB308),
          surface: const Color(0x80FFFFFF),
        ),
        throwsAssertionError,
      );
    });
  });

  group('mark text colour', () {
    const MarkdownThemeData dark = MarkdownThemeData.dark();
    const Color custom = Color(0xFF7C3AED);
    const Color footnoteGrey = Color(0xFF94A3B8);

    test('dark() quote text on a mark measures 4.09:1 and the default text '
        '8.51:1', () {
      // The composite as the display stores it, 8 bits per channel.
      final Color composite = Color(
        Color.alphaBlend(
          dark.highlightFill,
          dark.effectivePageBackground,
        ).toARGB32(),
      );
      expect(composite, const Color(0xFF4D3D1D));
      expect(
        _contrast(
          dark.effectiveBlockquoteForeground,
          composite,
        ).toStringAsFixed(2),
        '4.09',
      );
      expect(_contrast(dark.foreground, composite).toStringAsFixed(2), '8.51');
    });

    // Mutation for the three cases below: drop the mark colour from
    // resolveHighlightStyle (red on all three: the text keeps the quote's
    // colour). Mutation: pass the inherited style instead of
    // resolveHighlightStyle at one call site (red on that site's case).

    testWidgets('a mark in a dark block quote draws in foreground on the fast '
        'path', (WidgetTester tester) async {
      await _pumpView(tester, '> ==fastmark==', theme: dark);
      _expectLeaves(
        tester,
        'fastmark',
        path: _TextPath.fast,
        color: dark.foreground,
      );
      for (final ({TextSpan span, _TextPath path}) leaf in _leavesWithText(
        tester,
        'fastmark',
      )) {
        expect(leaf.span.style?.backgroundColor, dark.highlightFill);
      }
    });

    testWidgets('a <mark> tag in a dark block quote draws in foreground', (
      WidgetTester tester,
    ) async {
      await _pumpView(
        tester,
        '> <mark>tagmark</mark>',
        theme: dark,
        options: MarkdownOptions.github().copyWith(
          htmlTagSet: MarkdownHtmlTagSet.engine,
        ),
      );
      _expectLeaves(
        tester,
        'tagmark',
        path: _TextPath.fast,
        color: dark.foreground,
      );
      for (final ({TextSpan span, _TextPath path}) leaf in _leavesWithText(
        tester,
        'tagmark',
      )) {
        expect(leaf.span.style?.backgroundColor, dark.highlightFill);
      }
    });

    testWidgets('a mark beside an image in a dark block quote draws in '
        'foreground on the widget path', (WidgetTester tester) async {
      await _pumpView(tester, '> ==widgetmark== ![p](a.png)', theme: dark);
      _expectLeaves(
        tester,
        'widgetmark',
        path: _TextPath.widget,
        color: dark.foreground,
      );
    });

    testWidgets('a mark in a streamed block quote draws in foreground at both '
        'canvas quote sites', (WidgetTester tester) async {
      // The canvas draws a document of more than one block. Mutation: build
      // either canvas quote theme (the shared one, or the one a quote inside
      // a quote builds from its theme override) with copyWith instead of
      // markdownContainerTheme (red on that site's case).
      await _pumpStreaming(tester, 'Lead.\n\n> ==outer==', theme: dark);
      _expectLeaves(
        tester,
        'outer',
        path: _TextPath.canvas,
        color: dark.foreground,
      );

      await _pumpStreaming(tester, 'Lead.\n\n> > ==inner==', theme: dark);
      _expectLeaves(
        tester,
        'inner',
        path: _TextPath.canvas,
        color: dark.foreground,
      );
    });

    testWidgets('a mark in an h6 heading, a footnote and a quote inside a '
        'footnote draws in foreground', (WidgetTester tester) async {
      // Mutation: build the footnote section's or a lone definition's theme
      // with copyWith (red on that site's footnoteForeground case).
      // Mutation: markdownContainerTheme takes the mark colour from the
      // sub-theme's foreground (red on the quote inside the footnote under
      // footnoteForeground).
      const String doc =
          '###### ==headmark==\n\nText[^1] and more[^2].\n\n'
          '[^1]: ==notemark==\n\n[^2]: > ==quotemark==\n';
      for (final MarkdownThemeData theme in <MarkdownThemeData>[
        dark,
        const MarkdownThemeData.dark(footnoteForeground: footnoteGrey),
      ]) {
        await _pumpView(tester, doc, theme: theme);
        for (final String text in <String>[
          'headmark',
          'notemark',
          'quotemark',
        ]) {
          for (final ({TextSpan span, _TextPath path}) leaf in _leavesWithText(
            tester,
            text,
          )) {
            expect(
              leaf.span.style?.color,
              dark.foreground,
              reason:
                  '"$text" with footnoteForeground ${theme.footnoteForeground}',
            );
          }
        }

        final MarkdownDocument parsed = const MarkdownEngine().parse(
          doc,
          options: const MarkdownOptions(),
        );
        final FootnoteSectionNode section = parsed.blocks
            .whereType<FootnoteSectionNode>()
            .single;
        await _pumpDocument(
          tester,
          MarkdownDocument(source: doc, blocks: section.definitions),
          theme: theme,
        );
        expect(find.byType(FastMarkdownText), findsWidgets);
        for (final String text in <String>['notemark', 'quotemark']) {
          for (final ({TextSpan span, _TextPath path}) leaf in _leavesWithText(
            tester,
            text,
          )) {
            expect(
              leaf.span.style?.color,
              dark.foreground,
              reason:
                  'lone definition "$text" with footnoteForeground '
                  '${theme.footnoteForeground}',
            );
          }
        }
      }
    });

    testWidgets('a theme derived with copyWith(foreground:) marks in that '
        'foreground', (WidgetTester tester) async {
      // Mutation: the public copyWith keeps the mark colour when it is given
      // a foreground (red on the theme derived from a container sub-theme,
      // whose marks would keep the root foreground).
      await _pumpView(
        tester,
        '> ==derived==',
        theme: dark.copyWith(foreground: custom),
      );
      _expectLeaves(tester, 'derived', path: _TextPath.fast, color: custom);

      final MarkdownThemeData subTheme = markdownContainerTheme(
        dark,
        foreground: dark.muted,
      );
      expect(
        subTheme.resolveHighlightStyle(subTheme.bodyTextStyle()).color,
        dark.foreground,
      );
      await _pumpView(
        tester,
        '==fromsub==',
        theme: subTheme.copyWith(foreground: custom),
      );
      _expectLeaves(tester, 'fromsub', path: _TextPath.fast, color: custom);
    });

    test('the mark colour is part of theme equality and hashing, and lerp '
        'drops it between the ends', () {
      // Mutation: leave the mark colour out of == (red: the sub-theme equals
      // the same theme built by copyWith). Mutation: leave it out of
      // hashCode (red: the two themes, which differ only in the mark colour,
      // hash equal). Mutation: lerp keeps a's mark colour (red: the lerped
      // theme marks in a's root foreground). Mutation: lerp builds a new
      // theme at t = 0 (red: the end theme is not returned as given).
      final MarkdownThemeData subTheme = markdownContainerTheme(
        dark,
        foreground: dark.muted,
      );
      final MarkdownThemeData plain = dark.copyWith(
        foreground: dark.muted,
        codeForeground: dark.foreground,
      );
      expect(subTheme == plain, isFalse);
      // The mark colour is the only field in which the two themes differ.
      expect(subTheme.hashCode, isNot(plain.hashCode));
      expect(markdownContainerTheme(dark, foreground: dark.muted), subTheme);
      expect(
        subTheme.copyWith(fontSize: 20.0),
        markdownContainerTheme(dark, foreground: dark.muted, fontSize: 20.0),
      );
      expect(
        subTheme.copyWith(fontSize: 20.0).hashCode,
        markdownContainerTheme(
          dark,
          foreground: dark.muted,
          fontSize: 20.0,
        ).hashCode,
      );
      final MarkdownThemeData lerped = MarkdownThemeData.lerp(
        subTheme,
        subTheme.copyWith(fontSize: 20.0),
        0.5,
      );
      expect(
        lerped.resolveHighlightStyle(lerped.bodyTextStyle()).color,
        dark.muted,
      );
      for (final double t in <double>[0.0, 1.0]) {
        final MarkdownThemeData end = MarkdownThemeData.lerp(
          t == 0.0 ? subTheme : plain,
          t == 0.0 ? plain : subTheme,
          t,
        );
        expect(identical(end, subTheme), isTrue, reason: 't = $t');
        expect(
          end.resolveHighlightStyle(end.bodyTextStyle()).color,
          dark.foreground,
          reason: 't = $t',
        );
      }
    });

    testWidgets('a link keeps its colour inside a mark, and a mark inside a '
        'link keeps the link underline colour', (WidgetTester tester) async {
      // Mutation: give the mark's decorations the marked text colour (red:
      // the underline under the marked link text draws in foreground).
      // Mutation: drop the mark colour from resolveHighlightStyle (red: the
      // marked link text keeps the link colour).
      await _pumpView(
        tester,
        '[==inlink==](https://example.com) and '
        '==[linkin](https://example.com)==',
        theme: dark,
      );
      for (final ({TextSpan span, _TextPath path}) leaf in _leavesWithText(
        tester,
        'inlink',
      )) {
        expect(leaf.span.style?.color, dark.foreground);
        expect(
          leaf.span.style?.decoration?.contains(TextDecoration.underline),
          isTrue,
        );
        expect(_lineColor(leaf.span.style), dark.effectiveLinkColor);
      }
      for (final ({TextSpan span, _TextPath path}) leaf in _leavesWithText(
        tester,
        'linkin',
      )) {
        expect(leaf.span.style?.color, dark.effectiveLinkColor);
        expect(leaf.span.style?.backgroundColor, dark.highlightFill);
      }
    });

    testWidgets('a strikethrough around a mark keeps its colour across it, '
        'and one inside a mark draws in foreground', (
      WidgetTester tester,
    ) async {
      // Mutation: drop the ancestor-decoration pin (red: the line through the
      // marked word draws in foreground instead of the quote's muted
      // colour).
      await _pumpView(
        tester,
        '> ~~left ==struck== right~~\n\n> ==~~inside~~==',
        theme: dark,
        plainAmbient: true,
      );
      final Color quoteColour = dark.effectiveBlockquoteForeground;
      for (final String side in <String>['left ', ' right']) {
        for (final ({TextSpan span, _TextPath path}) leaf in _leavesWithText(
          tester,
          side,
        )) {
          expect(leaf.span.style?.color, quoteColour);
          expect(_lineColor(leaf.span.style), quoteColour);
        }
      }
      for (final ({TextSpan span, _TextPath path}) leaf in _leavesWithText(
        tester,
        'struck',
      )) {
        expect(leaf.span.style?.color, dark.foreground);
        expect(
          leaf.span.style?.decoration?.contains(TextDecoration.lineThrough),
          isTrue,
        );
        expect(_lineColor(leaf.span.style), quoteColour);
      }
      for (final ({TextSpan span, _TextPath path}) leaf in _leavesWithText(
        tester,
        'inside',
      )) {
        expect(leaf.span.style?.color, dark.foreground);
        expect(
          leaf.span.style?.decoration?.contains(TextDecoration.lineThrough),
          isTrue,
        );
        expect(_lineColor(leaf.span.style), dark.foreground);
      }
    });

    testWidgets('an underline that encloses a mark keeps its own colour '
        'across it', (WidgetTester tester) async {
      // The abbr underline has a colour of its own (muted) that differs from
      // the text it underlines (foreground). Mutation: pin base.color
      // instead of base.decorationColor ?? base.color in
      // resolveHighlightStyle (red: the underline under the marked word
      // draws in foreground).
      await _pumpView(
        tester,
        'a <abbr title="t">left <mark>abbrmark</mark> right</abbr>',
        theme: dark,
        options: MarkdownOptions.github().copyWith(
          htmlTagSet: MarkdownHtmlTagSet.engine,
        ),
      );
      for (final String side in <String>['left ', ' right']) {
        for (final ({TextSpan span, _TextPath path}) leaf in _leavesWithText(
          tester,
          side,
        )) {
          expect(leaf.span.style?.color, dark.foreground);
          expect(leaf.span.style?.decorationColor, dark.muted);
        }
      }
      for (final ({TextSpan span, _TextPath path}) leaf in _leavesWithText(
        tester,
        'abbrmark',
      )) {
        expect(leaf.span.style?.color, dark.foreground);
        expect(
          leaf.span.style?.decoration?.contains(TextDecoration.underline),
          isTrue,
        );
        expect(leaf.span.style?.decorationColor, dark.muted);
        expect(leaf.span.style?.backgroundColor, dark.highlightFill);
      }
    });

    testWidgets('a highlightStyle colour takes precedence', (
      WidgetTester tester,
    ) async {
      // Mutation: apply foreground after merging highlightStyle (red: the
      // text is foreground).
      await _pumpView(
        tester,
        '> ==styled==',
        theme: const MarkdownThemeData.dark(
          highlightStyle: TextStyle(color: custom),
        ),
      );
      _expectLeaves(tester, 'styled', path: _TextPath.fast, color: custom);
    });
  });

  group('table row fills', () {
    const Color headerBg = Color(0xFF112233);
    const Color stripeBg = Color(0xFF445566);
    const Color borderCol = Color(0xFF778899);
    final MarkdownThemeData tableTheme = const MarkdownThemeData.light()
        .copyWith(
          tableHeaderBackground: headerBg,
          tableStripeBackground: stripeBg,
        );

    test(
      'markdownTableRowFill resolves header, odd-body stripe, and null rows',
      () {
        // Mutation: check bodyRow.isEven instead of bodyRow.isOdd (red on
        // bodyRow: 0 and bodyRow: 1).
        for (final int bodyRow in const <int>[-1, 0, 1]) {
          expect(
            markdownTableRowFill(
              header: headerBg,
              stripe: stripeBg,
              isHeader: true,
              bodyRow: bodyRow,
            ),
            headerBg,
            reason: 'header row with bodyRow=$bodyRow returns header',
          );
        }
        expect(
          markdownTableRowFill(
            header: null,
            stripe: stripeBg,
            isHeader: true,
            bodyRow: -1,
          ),
          isNull,
        );
        for (final int bodyRow in const <int>[-1, 0, 2, 4]) {
          expect(
            markdownTableRowFill(
              header: headerBg,
              stripe: stripeBg,
              isHeader: false,
              bodyRow: bodyRow,
            ),
            isNull,
            reason: 'bodyRow=$bodyRow stays unfilled',
          );
        }
        for (final int bodyRow in const <int>[1, 3]) {
          expect(
            markdownTableRowFill(
              header: headerBg,
              stripe: stripeBg,
              isHeader: false,
              bodyRow: bodyRow,
            ),
            stripeBg,
            reason: 'odd bodyRow=$bodyRow takes stripe',
          );
          expect(
            markdownTableRowFill(
              header: headerBg,
              stripe: null,
              isHeader: false,
              bodyRow: bodyRow,
            ),
            isNull,
            reason: 'odd bodyRow=$bodyRow with null stripe returns null',
          );
        }
      },
    );

    testWidgets(
      'GFM widget table, HTML colspan table with body th, and streaming '
      'canvas table agree on row fills',
      (WidgetTester tester) async {
        // Mutations:
        // (a) Subtract nothing when hasHeaderRow is true in
        //     RenderMarkdownTable._cellFill or _resolveCanvasTableRowFill
        //     (stripe shifts to row == 1 and row == 3, red).
        // (b) Check child is _RenderTableCellSemantics && child.isHeader
        //     instead of _hasHeaderRow && row == 0 in RenderMarkdownTable
        //     (body <th scope="row"> cells paint headerBg instead of their
        //     body row's parity, red).
        const String gfmTable =
            '| H1 | H2 | H3 |\n'
            '| --- | --- | --- |\n'
            '| Row0 | a0 | b0 |\n'
            '| Row1 | a1 | b1 |\n'
            '| Row2 | a2 | b2 |\n';

        await _pumpView(tester, gfmTable, theme: tableTheme);
        final RenderMarkdownTable gfmRender = tester
            .renderObject<RenderMarkdownTable>(find.byType(MarkdownTable));
        expect(gfmRender.debugRowTops, hasLength(4));
        expect(gfmRender.debugRowHeights, hasLength(4));
        final List<({Rect rect, Color color})> gfmFills = _recordFillRects(
          gfmRender,
        );
        final List<({Rect rect, Color color})> gfmRow0 = _fillsForRow(
          gfmFills,
          rowTop: gfmRender.debugRowTops[0],
          rowHeight: gfmRender.debugRowHeights[0],
        );
        final List<({Rect rect, Color color})> gfmRow1 = _fillsForRow(
          gfmFills,
          rowTop: gfmRender.debugRowTops[1],
          rowHeight: gfmRender.debugRowHeights[1],
        );
        final List<({Rect rect, Color color})> gfmRow2 = _fillsForRow(
          gfmFills,
          rowTop: gfmRender.debugRowTops[2],
          rowHeight: gfmRender.debugRowHeights[2],
        );
        final List<({Rect rect, Color color})> gfmRow3 = _fillsForRow(
          gfmFills,
          rowTop: gfmRender.debugRowTops[3],
          rowHeight: gfmRender.debugRowHeights[3],
        );
        expect(gfmRow0, hasLength(3));
        expect(
          gfmRow0.every(
            (({Rect rect, Color color}) f) =>
                f.color.toARGB32() == headerBg.toARGB32(),
          ),
          isTrue,
        );
        expect(gfmRow1, isEmpty);
        expect(gfmRow2, hasLength(3));
        expect(
          gfmRow2.every(
            (({Rect rect, Color color}) f) =>
                f.color.toARGB32() == stripeBg.toARGB32(),
          ),
          isTrue,
        );
        expect(gfmRow3, isEmpty);
        expect(gfmFills, hasLength(6));

        const String htmlTable =
            '<table>\n'
            '  <thead><tr><th>H1</th><th>H2</th><th>H3</th></tr></thead>\n'
            '  <tbody>\n'
            '    <tr><th scope="row">Row0</th><td>a0</td><td>b0</td></tr>\n'
            '    <tr><th scope="row">Row1</th><td colspan="2">span1</td></tr>\n'
            '    <tr><td>Row2</td><td>a2</td><td>b2</td></tr>\n'
            '  </tbody>\n'
            '</table>\n';

        await _pumpView(
          tester,
          htmlTable,
          theme: tableTheme,
          options: const MarkdownOptions(resolveHtml: true),
        );
        final RenderMarkdownTable htmlRender = tester
            .renderObject<RenderMarkdownTable>(find.byType(MarkdownTable));
        expect(htmlRender.debugRowTops, hasLength(4));
        expect(htmlRender.debugRowHeights, hasLength(4));
        final List<({Rect rect, Color color})> htmlFills = _recordFillRects(
          htmlRender,
        );
        final List<({Rect rect, Color color})> htmlRow0 = _fillsForRow(
          htmlFills,
          rowTop: htmlRender.debugRowTops[0],
          rowHeight: htmlRender.debugRowHeights[0],
        );
        final List<({Rect rect, Color color})> htmlRow1 = _fillsForRow(
          htmlFills,
          rowTop: htmlRender.debugRowTops[1],
          rowHeight: htmlRender.debugRowHeights[1],
        );
        final List<({Rect rect, Color color})> htmlRow2 = _fillsForRow(
          htmlFills,
          rowTop: htmlRender.debugRowTops[2],
          rowHeight: htmlRender.debugRowHeights[2],
        );
        final List<({Rect rect, Color color})> htmlRow3 = _fillsForRow(
          htmlFills,
          rowTop: htmlRender.debugRowTops[3],
          rowHeight: htmlRender.debugRowHeights[3],
        );
        expect(htmlRow0, hasLength(3));
        expect(
          htmlRow0.every(
            (({Rect rect, Color color}) f) =>
                f.color.toARGB32() == headerBg.toARGB32(),
          ),
          isTrue,
        );
        expect(
          htmlRow1,
          isEmpty,
          reason: 'even body row with <th scope="row"> stays unfilled',
        );
        expect(htmlRow2, hasLength(2));
        expect(
          htmlRow2.every(
            (({Rect rect, Color color}) f) =>
                f.color.toARGB32() == stripeBg.toARGB32(),
          ),
          isTrue,
          reason: 'odd body row with <th scope="row"> takes stripe, not header',
        );
        expect(htmlRow3, isEmpty);
        expect(htmlFills, hasLength(5));

        await _pumpStreaming(
          tester,
          '# Heading\n\n$gfmTable',
          theme: tableTheme,
        );
        expect(find.byType(MarkdownStreamingCanvasLeaf), findsOneWidget);
        final RenderMarkdownStreamingCanvas canvasRender = tester
            .renderObject<RenderMarkdownStreamingCanvas>(
              find.byType(MarkdownStreamingCanvasLeaf),
            );
        final List<({Rect rect, Color color})> canvasTableFills =
            _recordFillRects(canvasRender)
                .where(
                  (({Rect rect, Color color}) f) =>
                      f.color.toARGB32() == headerBg.toARGB32() ||
                      f.color.toARGB32() == stripeBg.toARGB32(),
                )
                .toList();
        expect(canvasTableFills, hasLength(2));

        Offset runOffsetOf(String label) => canvasRender.debugTextRuns
            .singleWhere(
              (
                ({
                  String plainText,
                  InlineSpan? span,
                  Offset offset,
                  double width,
                  int lineCount,
                })
                r,
              ) => r.plainText == label,
            )
            .offset;

        final List<({Rect rect, Color color})> canvasRow0 = canvasTableFills
            .where(
              (({Rect rect, Color color}) f) =>
                  f.rect.contains(runOffsetOf('H1')),
            )
            .toList();
        final List<({Rect rect, Color color})> canvasRow1 = canvasTableFills
            .where(
              (({Rect rect, Color color}) f) =>
                  f.rect.contains(runOffsetOf('Row0')),
            )
            .toList();
        final List<({Rect rect, Color color})> canvasRow2 = canvasTableFills
            .where(
              (({Rect rect, Color color}) f) =>
                  f.rect.contains(runOffsetOf('Row1')),
            )
            .toList();
        final List<({Rect rect, Color color})> canvasRow3 = canvasTableFills
            .where(
              (({Rect rect, Color color}) f) =>
                  f.rect.contains(runOffsetOf('Row2')),
            )
            .toList();
        expect(canvasRow0, hasLength(1));
        expect(canvasRow0.single.color.toARGB32(), headerBg.toARGB32());
        expect(canvasRow1, isEmpty);
        expect(canvasRow2, hasLength(1));
        expect(canvasRow2.single.color.toARGB32(), stripeBg.toARGB32());
        expect(canvasRow3, isEmpty);
      },
    );

    testWidgets('short cell in a tall striped row fills the full row height', (
      WidgetTester tester,
    ) async {
      // Mutation: paint child.size.height at offset.dy + pd.offset.dy
      // (column 1 fill height is smaller than row2Height, red).
      const String tableMd =
          '| Long | Short |\n'
          '| --- | --- |\n'
          '| alpha | beta |\n'
          '| one two three four five six seven eight nine ten eleven twelve '
          'thirteen fourteen fifteen sixteen | hi |\n';

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 260.0,
              child: MarkdownView(
                tableMd,
                theme: tableTheme,
                padding: EdgeInsets.zero,
                selectable: false,
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      final RenderMarkdownTable table = tester
          .renderObject<RenderMarkdownTable>(find.byType(MarkdownTable));
      expect(table.debugRowTops, hasLength(3));
      expect(table.debugRowHeights, hasLength(3));
      final double row2Top = table.debugRowTops[2];
      final double row2Height = table.debugRowHeights[2];

      final List<RenderBox> children = <RenderBox>[];
      table.visitChildren((RenderObject child) {
        children.add(child as RenderBox);
      });
      expect(children, hasLength(6));
      final RenderBox tallCell = children[4];
      final RenderBox shortCell = children[5];
      expect(tallCell.size.height, closeTo(row2Height, 0.01));
      expect(shortCell.size.height, lessThan(row2Height - 10.0));

      final List<({Rect rect, Color color})> fills = _recordFillRects(table);
      final List<({Rect rect, Color color})> row2Fills = _fillsForRow(
        fills,
        rowTop: row2Top,
        rowHeight: row2Height,
      );
      row2Fills.sort(_compareFillLeft);
      expect(row2Fills, hasLength(2));
      final ({Rect rect, Color color}) col0Fill = row2Fills[0];
      final ({Rect rect, Color color}) col1Fill = row2Fills[1];
      expect(col0Fill.color.toARGB32(), stripeBg.toARGB32());
      expect(col1Fill.color.toARGB32(), stripeBg.toARGB32());
      expect(col0Fill.rect.top, closeTo(row2Top, 0.01));
      expect(col0Fill.rect.height, closeTo(row2Height, 0.01));
      expect(col1Fill.rect.top, closeTo(row2Top, 0.01));
      expect(col1Fill.rect.height, closeTo(row2Height, 0.01));
      expect(col1Fill.rect.height, greaterThan(shortCell.size.height));
      expect(col1Fill.rect.top, closeTo(col0Fill.rect.top, 0.01));
      expect(col1Fill.rect.height, closeTo(col0Fill.rect.height, 0.01));
    });

    testWidgets('colspan and uncovered trailing slot fill exact grid slots in '
        'LTR and RTL', (WidgetTester tester) async {
      // Mutations:
      // (a) Paint full-width 0..size.width bands per row in
      //     RenderMarkdownTable.paint (the direct MarkdownTable uncovered slot
      //     in bodyRow == 1 is painted in both LTR and RTL, red; end-to-end
      //     HTML short rows are padded with an empty cell so the HTML path
      //     paints all 3 column slots).
      // (b) Compute horizontal extent from _colStarts[col] to
      //     _colEnds[col + span - 1] (RTL rects cover the wrong X range or
      //     negative width, red).
      const double colW = 100.0;
      const double rowH = 24.0;

      // 1. Direct MarkdownTable exercising an uncovered 3rd slot on striped
      //    bodyRow == 1 and a colspan: 2 cell on striped bodyRow == 3.
      const List<MarkdownTableCell> cells = <MarkdownTableCell>[
        // row 0 (header)
        MarkdownTableCell(
          row: 0,
          column: 0,
          colspan: 1,
          isHeader: true,
          child: SizedBox(width: colW, height: rowH),
        ),
        MarkdownTableCell(
          row: 0,
          column: 1,
          colspan: 1,
          isHeader: true,
          child: SizedBox(width: colW, height: rowH),
        ),
        MarkdownTableCell(
          row: 0,
          column: 2,
          colspan: 1,
          isHeader: true,
          child: SizedBox(width: colW, height: rowH),
        ),
        // row 1 (bodyRow == 0, unstriped)
        MarkdownTableCell(
          row: 1,
          column: 0,
          colspan: 1,
          child: SizedBox(width: colW, height: rowH),
        ),
        MarkdownTableCell(
          row: 1,
          column: 1,
          colspan: 1,
          child: SizedBox(width: colW, height: rowH),
        ),
        MarkdownTableCell(
          row: 1,
          column: 2,
          colspan: 1,
          child: SizedBox(width: colW, height: rowH),
        ),
        // row 2 (bodyRow == 1, striped, only 2 cells -> column 2 uncovered)
        MarkdownTableCell(
          row: 2,
          column: 0,
          colspan: 1,
          child: SizedBox(width: colW, height: rowH),
        ),
        MarkdownTableCell(
          row: 2,
          column: 1,
          colspan: 1,
          child: SizedBox(width: colW, height: rowH),
        ),
        // row 3 (bodyRow == 2, unstriped)
        MarkdownTableCell(
          row: 3,
          column: 0,
          colspan: 1,
          child: SizedBox(width: colW, height: rowH),
        ),
        MarkdownTableCell(
          row: 3,
          column: 1,
          colspan: 1,
          child: SizedBox(width: colW, height: rowH),
        ),
        MarkdownTableCell(
          row: 3,
          column: 2,
          colspan: 1,
          child: SizedBox(width: colW, height: rowH),
        ),
        // row 4 (bodyRow == 3, striped, colspan: 2 + colspan: 1)
        MarkdownTableCell(
          row: 4,
          column: 0,
          colspan: 2,
          child: SizedBox(width: 2 * colW, height: rowH),
        ),
        MarkdownTableCell(
          row: 4,
          column: 2,
          colspan: 1,
          child: SizedBox(width: colW, height: rowH),
        ),
      ];

      for (final TextDirection dir in const <TextDirection>[
        TextDirection.ltr,
        TextDirection.rtl,
      ]) {
        await tester.pumpWidget(
          Directionality(
            textDirection: dir,
            child: Align(
              alignment: Alignment.topLeft,
              child: MarkdownTable(
                columnCount: 3,
                rowCount: 5,
                hasHeaderRow: true,
                textDirection: dir,
                minColumnWidth: 24.0,
                borderColor: borderCol,
                borderWidth: 1.0,
                borderRadius: 0.0,
                headerBackground: headerBg,
                stripeBackground: stripeBg,
                cells: cells,
              ),
            ),
          ),
        );

        final RenderMarkdownTable table = tester
            .renderObject<RenderMarkdownTable>(find.byType(MarkdownTable));
        expect(table.debugColumnWidths, const <double>[colW, colW, colW]);
        final List<({Rect rect, Color color})> fills = _recordFillRects(table);

        final List<({Rect rect, Color color})> bodyRow1Fills = _fillsForRow(
          fills,
          rowTop: table.debugRowTops[2],
          rowHeight: table.debugRowHeights[2],
        );
        final List<({Rect rect, Color color})> bodyRow3Fills = _fillsForRow(
          fills,
          rowTop: table.debugRowTops[4],
          rowHeight: table.debugRowHeights[4],
        );

        expect(bodyRow1Fills, hasLength(2), reason: 'bodyRow 1 in $dir');
        expect(
          bodyRow1Fills.every(
            (({Rect rect, Color color}) f) =>
                f.color.toARGB32() == stripeBg.toARGB32(),
          ),
          isTrue,
        );
        expect(bodyRow3Fills, hasLength(2), reason: 'bodyRow 3 in $dir');
        expect(
          bodyRow3Fills.every(
            (({Rect rect, Color color}) f) =>
                f.color.toARGB32() == stripeBg.toARGB32(),
          ),
          isTrue,
        );

        if (dir == TextDirection.ltr) {
          expect(
            bodyRow1Fills.map((({Rect rect, Color color}) f) => f.rect),
            unorderedEquals(<Rect>[
              Rect.fromLTWH(0.0, table.debugRowTops[2], colW, rowH),
              Rect.fromLTWH(colW, table.debugRowTops[2], colW, rowH),
            ]),
          );
          expect(
            bodyRow1Fills.any(
              (({Rect rect, Color color}) f) =>
                  f.rect.right > 2 * colW + 0.5 && f.rect.left < 3 * colW,
            ),
            isFalse,
            reason: 'uncovered 3rd slot stays unpainted in LTR',
          );
          expect(
            bodyRow3Fills.map((({Rect rect, Color color}) f) => f.rect),
            unorderedEquals(<Rect>[
              Rect.fromLTWH(0.0, table.debugRowTops[4], 2 * colW, rowH),
              Rect.fromLTWH(2 * colW, table.debugRowTops[4], colW, rowH),
            ]),
          );
        } else {
          expect(
            bodyRow1Fills.map((({Rect rect, Color color}) f) => f.rect),
            unorderedEquals(<Rect>[
              Rect.fromLTWH(2 * colW, table.debugRowTops[2], colW, rowH),
              Rect.fromLTWH(colW, table.debugRowTops[2], colW, rowH),
            ]),
          );
          expect(
            bodyRow1Fills.any(
              (({Rect rect, Color color}) f) =>
                  f.rect.left < colW - 0.5 && f.rect.right > 0.0,
            ),
            isFalse,
            reason: 'uncovered 3rd slot stays unpainted in RTL',
          );
          expect(
            bodyRow3Fills.map((({Rect rect, Color color}) f) => f.rect),
            unorderedEquals(<Rect>[
              Rect.fromLTWH(colW, table.debugRowTops[4], 2 * colW, rowH),
              Rect.fromLTWH(0.0, table.debugRowTops[4], colW, rowH),
            ]),
          );
        }
      }

      // 2. End-to-end HTML table under resolveHtml: true with a 2-cell short
      //    striped row (padded with an empty cell to 3 equal-width slots) and
      //    a colspan="2" striped row in both LTR and RTL.
      const String htmlSpanTable =
          '<table>\n'
          '  <thead><tr><th>MMMMMM</th><th>MMMMMM</th>'
          '<th>MMMMMM</th></tr></thead>\n'
          '  <tbody>\n'
          '    <tr><td>a</td><td>b</td><td>c</td></tr>\n'
          '    <tr><td>d</td><td>e</td></tr>\n'
          '    <tr><td>f</td><td>g</td><td>h</td></tr>\n'
          '    <tr><td colspan="2">ab</td><td>c</td></tr>\n'
          '  </tbody>\n'
          '</table>\n';

      for (final TextDirection dir in const <TextDirection>[
        TextDirection.ltr,
        TextDirection.rtl,
      ]) {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Directionality(
                textDirection: dir,
                child: MarkdownView(
                  htmlSpanTable,
                  theme: tableTheme,
                  options: const MarkdownOptions(resolveHtml: true),
                  selectable: false,
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        final RenderMarkdownTable table = tester
            .renderObject<RenderMarkdownTable>(find.byType(MarkdownTable));
        expect(table.debugRowTops, hasLength(5));
        expect(table.debugRowHeights, hasLength(5));
        final List<double> widths = table.debugColumnWidths;
        expect(widths, hasLength(3));
        final double w = widths[0];
        expect(widths[1], closeTo(w, 0.01));
        expect(widths[2], closeTo(w, 0.01));

        final List<({Rect rect, Color color})> fills = _recordFillRects(table);
        expect(
          _fillsForRow(
            fills,
            rowTop: table.debugRowTops[1],
            rowHeight: table.debugRowHeights[1],
          ),
          isEmpty,
          reason: 'HTML unstriped bodyRow 0 in $dir',
        );
        expect(
          _fillsForRow(
            fills,
            rowTop: table.debugRowTops[3],
            rowHeight: table.debugRowHeights[3],
          ),
          isEmpty,
          reason: 'HTML unstriped bodyRow 2 in $dir',
        );

        final List<({Rect rect, Color color})> row2Fills = _fillsForRow(
          fills,
          rowTop: table.debugRowTops[2],
          rowHeight: table.debugRowHeights[2],
        );
        row2Fills.sort(_compareFillLeft);
        expect(
          row2Fills,
          hasLength(3),
          reason: 'HTML 2-cell short row padded to 3 stripe slots in $dir',
        );
        expect(
          row2Fills.every(
            (({Rect rect, Color color}) f) =>
                f.color.toARGB32() == stripeBg.toARGB32(),
          ),
          isTrue,
        );
        expect(row2Fills[0].rect.left, closeTo(0.0, 0.01));
        expect(row2Fills[0].rect.right, closeTo(w, 0.01));
        expect(row2Fills[1].rect.left, closeTo(w, 0.01));
        expect(row2Fills[1].rect.right, closeTo(2 * w, 0.01));
        expect(row2Fills[2].rect.left, closeTo(2 * w, 0.01));
        expect(row2Fills[2].rect.right, closeTo(3 * w, 0.01));

        final List<({Rect rect, Color color})> row4Fills = _fillsForRow(
          fills,
          rowTop: table.debugRowTops[4],
          rowHeight: table.debugRowHeights[4],
        );
        row4Fills.sort(_compareFillLeft);
        expect(row4Fills, hasLength(2), reason: 'HTML colspan row in $dir');
        expect(
          row4Fills.every(
            (({Rect rect, Color color}) f) =>
                f.color.toARGB32() == stripeBg.toARGB32(),
          ),
          isTrue,
        );
        if (dir == TextDirection.ltr) {
          expect(row4Fills[0].rect.left, closeTo(0.0, 0.01));
          expect(row4Fills[0].rect.width, closeTo(2 * w, 0.01));
          expect(row4Fills[1].rect.left, closeTo(2 * w, 0.01));
          expect(row4Fills[1].rect.width, closeTo(w, 0.01));
        } else {
          expect(row4Fills[0].rect.left, closeTo(0.0, 0.01));
          expect(row4Fills[0].rect.width, closeTo(w, 0.01));
          expect(row4Fills[1].rect.left, closeTo(w, 0.01));
          expect(row4Fills[1].rect.width, closeTo(2 * w, 0.01));
        }
      }
    });

    testWidgets('headerless table fills follow body parity', (
      WidgetTester tester,
    ) async {
      // Mutations:
      // (a) Change `isHeader: _hasHeaderRow && row == 0` to `row == 0` in
      //     RenderMarkdownTable._cellFill, or `isHeader: hasHeaderRow &&
      //     rowIndex == 0` to `rowIndex == 0` in _resolveCanvasTableRowFill
      //     (row 0 paints headerBg, red on widget / canvas path).
      // (b) Change `bodyRow: row - (_hasHeaderRow ? 1 : 0)` to `row - 1` in
      //     RenderMarkdownTable._cellFill, or `rowIndex - (hasHeaderRow ? 1
      //     : 0)` to `rowIndex - 1` in _resolveCanvasTableRowFill (row 1
      //     loses its stripe and row 0 gets bodyRow -1, red on widget / canvas
      //     path).
      const String headerlessHtml =
          '<table>\n'
          '  <tbody>\n'
          '    <tr><td>R0C0</td><td>R0C1</td></tr>\n'
          '    <tr><td>R1C0</td><td>R1C1</td></tr>\n'
          '    <tr><td>R2C0</td><td>R2C1</td></tr>\n'
          '  </tbody>\n'
          '</table>\n';

      await _pumpView(
        tester,
        headerlessHtml,
        theme: tableTheme,
        options: const MarkdownOptions(resolveHtml: true),
      );
      final RenderMarkdownTable widgetTable = tester
          .renderObject<RenderMarkdownTable>(find.byType(MarkdownTable));
      expect(widgetTable.hasHeaderRow, isFalse);
      expect(widgetTable.debugRowTops, hasLength(3));
      expect(widgetTable.debugRowHeights, hasLength(3));
      final List<({Rect rect, Color color})> widgetFills = _recordFillRects(
        widgetTable,
      );
      expect(
        widgetFills.any(
          (({Rect rect, Color color}) f) =>
              f.color.toARGB32() == headerBg.toARGB32(),
        ),
        isFalse,
        reason: 'headerless widget table paints no headerBg',
      );
      expect(
        _fillsForRow(
          widgetFills,
          rowTop: widgetTable.debugRowTops[0],
          rowHeight: widgetTable.debugRowHeights[0],
        ),
        isEmpty,
        reason: 'headerless widget row 0 (bodyRow 0) stays unfilled',
      );
      final List<({Rect rect, Color color})> widgetRow1 = _fillsForRow(
        widgetFills,
        rowTop: widgetTable.debugRowTops[1],
        rowHeight: widgetTable.debugRowHeights[1],
      );
      expect(widgetRow1, hasLength(2));
      expect(
        widgetRow1.every(
          (({Rect rect, Color color}) f) =>
              f.color.toARGB32() == stripeBg.toARGB32(),
        ),
        isTrue,
        reason:
            'headerless widget row 1 (bodyRow 1) paints stripeBg on both slots',
      );
      expect(
        _fillsForRow(
          widgetFills,
          rowTop: widgetTable.debugRowTops[2],
          rowHeight: widgetTable.debugRowHeights[2],
        ),
        isEmpty,
        reason: 'headerless widget row 2 (bodyRow 2) stays unfilled',
      );
      expect(widgetFills, hasLength(2));

      // Streaming canvas path: GFM pipe tables parsed from Markdown source
      // always carry a header row and HtmlBlockNode falls back to widgets, so
      // mount MarkdownStreamingCanvasLeaf directly with a headerless TableNode
      // (headers: const <TableCellNode>[]) following a HeadingNode.
      final MarkdownDocument headerlessDoc = MarkdownDocument(
        source: '',
        blocks: const <MarkdownBlockNode>[
          HeadingNode(
            blockId: 'h0',
            level: 1,
            text: 'Heading',
            children: <MarkdownInlineNode>[TextNode('Heading')],
          ),
          TableNode(
            blockId: 't0',
            alignments: <TableAlignment>[
              TableAlignment.none,
              TableAlignment.none,
            ],
            headers: <TableCellNode>[],
            rows: <List<TableCellNode>>[
              <TableCellNode>[
                TableCellNode(children: <MarkdownInlineNode>[TextNode('R0C0')]),
                TableCellNode(children: <MarkdownInlineNode>[TextNode('R0C1')]),
              ],
              <TableCellNode>[
                TableCellNode(children: <MarkdownInlineNode>[TextNode('R1C0')]),
                TableCellNode(children: <MarkdownInlineNode>[TextNode('R1C1')]),
              ],
              <TableCellNode>[
                TableCellNode(children: <MarkdownInlineNode>[TextNode('R2C0')]),
                TableCellNode(children: <MarkdownInlineNode>[TextNode('R2C1')]),
              ],
            ],
          ),
        ],
      );
      final ValueNotifier<MarkdownStreamingCanvasPayload> payload =
          ValueNotifier<MarkdownStreamingCanvasPayload>(
            MarkdownStreamingCanvasPayload(
              document: headerlessDoc,
              themeOverride: tableTheme,
              padding: EdgeInsets.zero,
              showFrontmatter: false,
              revision: 1,
            ),
          );
      addTearDown(payload.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: 400.0,
                child: Builder(
                  builder: (BuildContext context) =>
                      MarkdownStreamingCanvasLeaf(
                        listenable: payload,
                        ambientTheme: tableTheme,
                        environment: MarkdownRenderEnvironment.resolve(context),
                      ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.byType(MarkdownStreamingCanvasLeaf), findsOneWidget);
      final RenderMarkdownStreamingCanvas canvasRender = tester
          .renderObject<RenderMarkdownStreamingCanvas>(
            find.byType(MarkdownStreamingCanvasLeaf),
          );
      final List<({Rect rect, Color color})> canvasTableFills =
          _recordFillRects(canvasRender)
              .where(
                (({Rect rect, Color color}) f) =>
                    f.color.toARGB32() == headerBg.toARGB32() ||
                    f.color.toARGB32() == stripeBg.toARGB32(),
              )
              .toList();
      expect(canvasTableFills, hasLength(1));
      expect(
        canvasTableFills.any(
          (({Rect rect, Color color}) f) =>
              f.color.toARGB32() == headerBg.toARGB32(),
        ),
        isFalse,
        reason: 'headerless canvas table paints no headerBg',
      );

      Offset runOffsetOf(String label) => canvasRender.debugTextRuns
          .singleWhere(
            (
              ({
                String plainText,
                InlineSpan? span,
                Offset offset,
                double width,
                int lineCount,
              })
              r,
            ) => r.plainText == label,
          )
          .offset;

      expect(
        canvasTableFills.where(
          (({Rect rect, Color color}) f) =>
              f.rect.contains(runOffsetOf('R0C0')),
        ),
        isEmpty,
        reason: 'headerless canvas row 0 (bodyRow 0) stays unfilled',
      );
      final List<({Rect rect, Color color})> canvasRow1C0 = canvasTableFills
          .where(
            (({Rect rect, Color color}) f) =>
                f.rect.contains(runOffsetOf('R1C0')),
          )
          .toList();
      final List<({Rect rect, Color color})> canvasRow1C1 = canvasTableFills
          .where(
            (({Rect rect, Color color}) f) =>
                f.rect.contains(runOffsetOf('R1C1')),
          )
          .toList();
      expect(canvasRow1C0, hasLength(1));
      expect(canvasRow1C0.single.color.toARGB32(), stripeBg.toARGB32());
      expect(canvasRow1C1, hasLength(1));
      expect(canvasRow1C1.single.color.toARGB32(), stripeBg.toARGB32());
      expect(
        canvasTableFills.where(
          (({Rect rect, Color color}) f) =>
              f.rect.contains(runOffsetOf('R2C0')),
        ),
        isEmpty,
        reason: 'headerless canvas row 2 (bodyRow 2) stays unfilled',
      );
    });

    testWidgets('table fills honour the paint offset and the rounded clip', (
      WidgetTester tester,
    ) async {
      // Mutations:
      // (a) Drop `offset.dx` from RenderMarkdownTable.paint fill rect x
      //     (shifted fill rects stay at x=0 instead of x+7, red).
      // (b) Drop `offset.dy` from RenderMarkdownTable.paint fill rect y
      //     (shifted fill rects stay at y=0 instead of y+11, red).
      // (c) Drop `bgCanvas.clipRRect(outerRRect)` in RenderMarkdownTable.paint
      //     (clipRRectsBeforeFirstFill is 0 instead of 1, red).
      const String tableMd =
          '| H1 | H2 |\n'
          '| --- | --- |\n'
          '| a0 | b0 |\n'
          '| a1 | b1 |\n';
      const double radius = 6.0;
      const Offset shift = Offset(7.0, 11.0);

      await _pumpView(
        tester,
        tableMd,
        theme: tableTheme.copyWith(
          tableMetrics: const MarkdownTableMetrics(borderRadius: radius),
        ),
      );
      final RenderMarkdownTable roundedTable = tester
          .renderObject<RenderMarkdownTable>(find.byType(MarkdownTable));
      final _FillSpyCanvas origin = _recordFillPaint(roundedTable);
      final _FillSpyCanvas shifted = _recordFillPaint(
        roundedTable,
        offset: shift,
      );

      expect(origin.fills, hasLength(4));
      expect(shifted.fills, hasLength(4));
      for (int i = 0; i < origin.fills.length; i++) {
        expect(
          shifted.fills[i].color.toARGB32(),
          origin.fills[i].color.toARGB32(),
        );
        expect(
          shifted.fills[i].rect.left,
          closeTo(origin.fills[i].rect.left + shift.dx, 0.01),
          reason: 'fill $i translated by offset.dx',
        );
        expect(
          shifted.fills[i].rect.top,
          closeTo(origin.fills[i].rect.top + shift.dy, 0.01),
          reason: 'fill $i translated by offset.dy',
        );
        expect(
          shifted.fills[i].rect.width,
          closeTo(origin.fills[i].rect.width, 0.01),
        );
        expect(
          shifted.fills[i].rect.height,
          closeTo(origin.fills[i].rect.height, 0.01),
        );
      }
      expect(
        shifted.clipRRectsBeforeFirstFill,
        1,
        reason: 'rounded table clips with clipRRect before the first fill',
      );
      expect(shifted.clipRRects, hasLength(1));
      expect(
        shifted.clipRRects.single,
        RRect.fromRectAndRadius(
          shift & roundedTable.size,
          const Radius.circular(radius),
        ),
      );

      await _pumpView(
        tester,
        tableMd,
        theme: tableTheme.copyWith(
          tableMetrics: const MarkdownTableMetrics(borderRadius: 0.0),
        ),
      );
      final RenderMarkdownTable squareTable = tester
          .renderObject<RenderMarkdownTable>(find.byType(MarkdownTable));
      final _FillSpyCanvas squareShifted = _recordFillPaint(
        squareTable,
        offset: shift,
      );
      expect(squareShifted.fills, hasLength(4));
      expect(squareShifted.clipRRects, isEmpty);
    });

    testWidgets(
      'table fills handle null fill colours, out-of-grid cells, and clamped '
      'colspan',
      (WidgetTester tester) async {
        // Mutations:
        // (a) Remove the `hasHeaderFill || hasStripeFill` guard in
        //     RenderMarkdownTable.paint (null-fill rounded table calls
        //     clipRRect even when no fills are painted, red).
        // (b) Drop the `row < _rowCount` or `col < _columnCount` bounds check
        //     in RenderMarkdownTable.paint (out-of-grid cell throws RangeError,
        //     red).
        // (c) Drop `.clamp(1, _columnCount - col)` in RenderMarkdownTable.paint
        //     (colspan: 5 at column 1 of a 3-column table throws RangeError or
        //     paints past table.size.width, red).
        const double colW = 100.0;
        const double rowH = 24.0;

        // 1. Null fill colours on MarkdownTable paint zero fill rects and skip
        //    the fill clip pass (effectiveTableHeaderBackground and
        //    effectiveTableStripeBackground are non-nullable theme fallbacks,
        //    so null fills reach RenderMarkdownTable via direct MarkdownTable).
        const List<MarkdownTableCell> twoByThreeCells = <MarkdownTableCell>[
          MarkdownTableCell(
            row: 0,
            column: 0,
            colspan: 1,
            isHeader: true,
            child: SizedBox(width: colW, height: rowH),
          ),
          MarkdownTableCell(
            row: 0,
            column: 1,
            colspan: 1,
            isHeader: true,
            child: SizedBox(width: colW, height: rowH),
          ),
          MarkdownTableCell(
            row: 1,
            column: 0,
            colspan: 1,
            child: SizedBox(width: colW, height: rowH),
          ),
          MarkdownTableCell(
            row: 1,
            column: 1,
            colspan: 1,
            child: SizedBox(width: colW, height: rowH),
          ),
          MarkdownTableCell(
            row: 2,
            column: 0,
            colspan: 1,
            child: SizedBox(width: colW, height: rowH),
          ),
          MarkdownTableCell(
            row: 2,
            column: 1,
            colspan: 1,
            child: SizedBox(width: colW, height: rowH),
          ),
        ];

        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: Align(
              alignment: Alignment.topLeft,
              child: MarkdownTable(
                columnCount: 2,
                rowCount: 3,
                hasHeaderRow: true,
                textDirection: TextDirection.ltr,
                minColumnWidth: 24.0,
                borderColor: borderCol,
                borderWidth: 1.0,
                borderRadius: 6.0,
                headerBackground: null,
                stripeBackground: null,
                cells: twoByThreeCells,
              ),
            ),
          ),
        );
        final RenderMarkdownTable nullFillTable = tester
            .renderObject<RenderMarkdownTable>(find.byType(MarkdownTable));
        final _FillSpyCanvas nullFillSpy = _recordFillPaint(nullFillTable);
        expect(nullFillSpy.fills, isEmpty);
        expect(nullFillSpy.clipRRects, isEmpty);

        // 2. Cells whose column or row lies outside the grid must not throw
        //    and must paint nothing for those cells.
        final List<MarkdownTableCell> outOfGridCells = <MarkdownTableCell>[
          ...twoByThreeCells,
          const MarkdownTableCell(
            row: 0,
            column: 2,
            colspan: 1,
            isHeader: true,
            child: SizedBox(width: colW, height: rowH),
          ),
          const MarkdownTableCell(
            row: 2,
            column: 2,
            colspan: 1,
            child: SizedBox(width: colW, height: rowH),
          ),
          const MarkdownTableCell(
            row: 3,
            column: 0,
            colspan: 1,
            child: SizedBox(width: colW, height: rowH),
          ),
        ];
        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: Align(
              alignment: Alignment.topLeft,
              child: MarkdownTable(
                columnCount: 2,
                rowCount: 3,
                hasHeaderRow: true,
                textDirection: TextDirection.ltr,
                minColumnWidth: 24.0,
                borderColor: borderCol,
                borderWidth: 1.0,
                borderRadius: 0.0,
                headerBackground: headerBg,
                stripeBackground: stripeBg,
                cells: outOfGridCells,
              ),
            ),
          ),
        );
        expect(tester.takeException(), isNull);
        final RenderMarkdownTable outOfGridTable = tester
            .renderObject<RenderMarkdownTable>(find.byType(MarkdownTable));
        final List<({Rect rect, Color color})> outOfGridFills =
            _recordFillRects(outOfGridTable);
        expect(outOfGridFills, hasLength(4));
        expect(
          outOfGridFills.every(
            (({Rect rect, Color color}) f) =>
                f.rect.right <= outOfGridTable.size.width + 0.01 &&
                f.rect.bottom <= outOfGridTable.size.height + 0.01,
          ),
          isTrue,
        );

        // 3. A colspan wider than the remaining columns (colspan: 5 starting
        //    at column 1 of a 3-column table) paints one rect clamped to the
        //    table's right edge in LTR and left edge in RTL.
        const List<MarkdownTableCell> clampedSpanCells = <MarkdownTableCell>[
          MarkdownTableCell(
            row: 0,
            column: 0,
            colspan: 1,
            isHeader: true,
            child: SizedBox(width: colW, height: rowH),
          ),
          MarkdownTableCell(
            row: 0,
            column: 1,
            colspan: 1,
            isHeader: true,
            child: SizedBox(width: colW, height: rowH),
          ),
          MarkdownTableCell(
            row: 0,
            column: 2,
            colspan: 1,
            isHeader: true,
            child: SizedBox(width: colW, height: rowH),
          ),
          MarkdownTableCell(
            row: 1,
            column: 0,
            colspan: 1,
            child: SizedBox(width: colW, height: rowH),
          ),
          MarkdownTableCell(
            row: 1,
            column: 1,
            colspan: 1,
            child: SizedBox(width: colW, height: rowH),
          ),
          MarkdownTableCell(
            row: 1,
            column: 2,
            colspan: 1,
            child: SizedBox(width: colW, height: rowH),
          ),
          MarkdownTableCell(
            row: 2,
            column: 0,
            colspan: 1,
            child: SizedBox(width: colW, height: rowH),
          ),
          MarkdownTableCell(
            row: 2,
            column: 1,
            colspan: 5,
            child: SizedBox(width: 2 * colW, height: rowH),
          ),
        ];

        for (final TextDirection dir in const <TextDirection>[
          TextDirection.ltr,
          TextDirection.rtl,
        ]) {
          await tester.pumpWidget(
            Directionality(
              textDirection: dir,
              child: Align(
                alignment: Alignment.topLeft,
                child: MarkdownTable(
                  columnCount: 3,
                  rowCount: 3,
                  hasHeaderRow: true,
                  textDirection: dir,
                  minColumnWidth: 24.0,
                  borderColor: borderCol,
                  borderWidth: 1.0,
                  borderRadius: 0.0,
                  headerBackground: headerBg,
                  stripeBackground: stripeBg,
                  cells: clampedSpanCells,
                ),
              ),
            ),
          );
          expect(tester.takeException(), isNull);
          final RenderMarkdownTable spanTable = tester
              .renderObject<RenderMarkdownTable>(find.byType(MarkdownTable));
          expect(spanTable.debugColumnWidths, const <double>[colW, colW, colW]);
          expect(spanTable.size.width, closeTo(3 * colW, 0.01));

          final List<({Rect rect, Color color})> row2Fills = _fillsForRow(
            _recordFillRects(spanTable),
            rowTop: spanTable.debugRowTops[2],
            rowHeight: spanTable.debugRowHeights[2],
          );
          expect(
            row2Fills,
            hasLength(2),
            reason: 'clamped colspan row in $dir',
          );
          expect(
            row2Fills.every(
              (({Rect rect, Color color}) f) =>
                  f.color.toARGB32() == stripeBg.toARGB32(),
            ),
            isTrue,
          );
          if (dir == TextDirection.ltr) {
            expect(
              row2Fills.map((({Rect rect, Color color}) f) => f.rect),
              unorderedEquals(<Rect>[
                Rect.fromLTWH(0.0, spanTable.debugRowTops[2], colW, rowH),
                Rect.fromLTWH(colW, spanTable.debugRowTops[2], 2 * colW, rowH),
              ]),
            );
            expect(
              row2Fills.every(
                (({Rect rect, Color color}) f) =>
                    f.rect.right <= spanTable.size.width + 0.01,
              ),
              isTrue,
              reason: 'clamped colspan does not paint past table right edge',
            );
          } else {
            expect(
              row2Fills.map((({Rect rect, Color color}) f) => f.rect),
              unorderedEquals(<Rect>[
                Rect.fromLTWH(2 * colW, spanTable.debugRowTops[2], colW, rowH),
                Rect.fromLTWH(0.0, spanTable.debugRowTops[2], 2 * colW, rowH),
              ]),
            );
            expect(
              row2Fills.every(
                (({Rect rect, Color color}) f) =>
                    f.rect.left >= -0.01 &&
                    f.rect.right <= spanTable.size.width + 0.01,
              ),
              isTrue,
              reason: 'clamped colspan stays within table bounds in RTL',
            );
          }
        }
      },
    );

    testWidgets(
      'rowspan cells keep their starting row fill across all spanned rows '
      'and paint find highlights on matches in spanned slots',
      (WidgetTester tester) async {
        // Mutation: paint full-width per-row bands or use _rowHeights[row]
        // instead of _sumRange(_rowHeights, row, effRowspan) in
        // RenderMarkdownTable.paint (column 0 takes the second row's fill
        // instead of its starting row's fill, red).
        // Mutation: derive the cell's row in RenderMarkdownTable.fillBehind
        // from where the cell lies instead of its parent data (the matched
        // text in the spanned cell reads the unstriped row's fill, red).
        const String unstripedStartHtml =
            '<table>\n'
            '  <thead><tr><th>Col A</th><th>Col B</th></tr></thead>\n'
            '  <tbody>\n'
            '    <tr><td rowspan="2">Span top<br>Span bottom match</td>'
            '<td>R0 right</td></tr>\n'
            '    <tr><td>R1 right match</td></tr>\n'
            '  </tbody>\n'
            '</table>\n';

        const String stripedStartHtml =
            '<table>\n'
            '  <thead><tr><th>Col A</th><th>Col B</th></tr></thead>\n'
            '  <tbody>\n'
            '    <tr><td>R0 left</td><td>R0 right</td></tr>\n'
            '    <tr><td rowspan="2">Span top<br>Span bottom match</td>'
            '<td>R1 right match</td></tr>\n'
            '    <tr><td>R2 right</td></tr>\n'
            '  </tbody>\n'
            '</table>\n';

        List<String> paintedMatchRuns(Color matchColor) {
          final List<String> runs = <String>[];
          void visit(InlineSpan span) {
            if (span is TextSpan) {
              final Color? bg = span.style?.backgroundColor;
              if (bg != null &&
                  bg.toARGB32() == matchColor.toARGB32() &&
                  span.text != null) {
                runs.add(span.text!);
              }
              span.children?.forEach(visit);
            }
          }

          final Set<RenderObject> renderObjects = Set<RenderObject>.identity()
            ..addAll(tester.allRenderObjects);
          for (final RenderObject ro in renderObjects) {
            if (ro is RenderMarkdownParagraph) {
              visit(ro.paintedText);
            } else if (ro is RenderParagraph) {
              visit(ro.text);
            }
          }
          return runs;
        }

        final List<({String label, MarkdownThemeData theme})> variants =
            <({String label, MarkdownThemeData theme})>[
              (label: 'light', theme: const MarkdownThemeData.light()),
              (label: 'dark', theme: const MarkdownThemeData.dark()),
              // Light stripes on a dark page flip the matched text's colour,
              // so the spanned cell's text tells which row fill was read.
              (
                label: 'dark with light stripes',
                theme: const MarkdownThemeData.dark().copyWith(
                  tableStripeBackground: const Color(0xFFE2E8F0),
                ),
              ),
            ];
        for (final ({String label, MarkdownThemeData theme}) variant
            in variants) {
          final Color headerFill = variant.theme.effectiveTableHeaderBackground;
          final Color stripeFill = variant.theme.effectiveTableStripeBackground;

          // Case 1: rowspan=2 starts on body row 0 (even, unstriped) and
          // reaches into body row 1 (odd, striped).
          {
            final MarkdownController controller = MarkdownController();
            addTearDown(controller.dispose);
            await tester.pumpWidget(
              MaterialApp(
                home: Scaffold(
                  body: MarkdownView(
                    unstripedStartHtml,
                    key: UniqueKey(),
                    controller: controller,
                    theme: variant.theme,
                    options: const MarkdownOptions.github(),
                    selectable: false,
                  ),
                ),
              ),
            );
            for (int i = 0; i < 3; i++) {
              await tester.pump(const Duration(milliseconds: 50));
            }

            final List<MarkdownTextMatch> matches = controller.find('match');
            expect(matches, hasLength(2), reason: '${variant.label} case 1');
            controller.setHighlights(matches);
            for (int i = 0; i < 4; i++) {
              await tester.pump(const Duration(milliseconds: 50));
            }
            expect(
              paintedMatchRuns(variant.theme.findMatchColor),
              const <String>['match', 'match'],
              reason: '${variant.label} case 1 highlights both matches',
            );

            final RenderMarkdownTable renderTable = tester
                .renderObject<RenderMarkdownTable>(find.byType(MarkdownTable));
            expect(renderTable.debugRowTops, hasLength(3));
            expect(renderTable.debugRowHeights, hasLength(3));
            final double col0Width = renderTable.debugColumnWidths[0];
            final double col1Width = renderTable.debugColumnWidths[1];
            final _FillSpyCanvas spy = _recordFillPaint(renderTable);

            final List<({Rect rect, Color color})> headerFills = _fillsForRow(
              spy.fills,
              rowTop: renderTable.debugRowTops[0],
              rowHeight: renderTable.debugRowHeights[0],
            );
            expect(headerFills, hasLength(2));
            expect(
              headerFills.every(
                (({Rect rect, Color color}) f) =>
                    f.color.toARGB32() == headerFill.toARGB32(),
              ),
              isTrue,
            );

            expect(
              _fillsForRow(
                spy.fills,
                rowTop: renderTable.debugRowTops[1],
                rowHeight: renderTable.debugRowHeights[1],
              ),
              isEmpty,
              reason: '${variant.label} body row 0 stays unstriped',
            );

            final List<({Rect rect, Color color})> bodyRow1Fills = _fillsForRow(
              spy.fills,
              rowTop: renderTable.debugRowTops[2],
              rowHeight: renderTable.debugRowHeights[2],
            );
            expect(
              bodyRow1Fills,
              hasLength(1),
              reason:
                  '${variant.label} only column 1 paints stripe on body row 1',
            );
            expect(
              bodyRow1Fills.single.color.toARGB32(),
              stripeFill.toARGB32(),
            );
            expect(bodyRow1Fills.single.rect.left, closeTo(col0Width, 0.01));
            expect(
              bodyRow1Fills.single.rect.right,
              closeTo(col0Width + col1Width, 0.01),
            );
            expect(
              bodyRow1Fills.any(
                (({Rect rect, Color color}) f) => f.rect.left < col0Width - 0.5,
              ),
              isFalse,
              reason:
                  '${variant.label} column 0 stays unstriped across body row 1',
            );
          }

          // Case 2: rowspan=2 starts on body row 1 (odd, striped) and reaches
          // into body row 2 (even, unstriped).
          {
            final MarkdownController controller = MarkdownController();
            addTearDown(controller.dispose);
            await tester.pumpWidget(
              MaterialApp(
                home: Scaffold(
                  body: MarkdownView(
                    stripedStartHtml,
                    key: UniqueKey(),
                    controller: controller,
                    theme: variant.theme,
                    options: const MarkdownOptions.github(),
                    selectable: false,
                  ),
                ),
              ),
            );
            for (int i = 0; i < 3; i++) {
              await tester.pump(const Duration(milliseconds: 50));
            }

            final List<MarkdownTextMatch> matches = controller.find('match');
            expect(matches, hasLength(2), reason: '${variant.label} case 2');
            controller.setHighlights(matches);
            for (int i = 0; i < 4; i++) {
              await tester.pump(const Duration(milliseconds: 50));
            }
            expect(
              paintedMatchRuns(variant.theme.findMatchColor),
              const <String>['match', 'match'],
              reason: '${variant.label} case 2 highlights both matches',
            );

            final RenderMarkdownTable renderTable = tester
                .renderObject<RenderMarkdownTable>(find.byType(MarkdownTable));
            expect(renderTable.debugRowTops, hasLength(4));
            expect(renderTable.debugRowHeights, hasLength(4));
            final double col0Width = renderTable.debugColumnWidths[0];
            final double col1Width = renderTable.debugColumnWidths[1];
            final double row2Top = renderTable.debugRowTops[2];
            final double row2Height = renderTable.debugRowHeights[2];
            final double row3Top = renderTable.debugRowTops[3];
            final double row3Height = renderTable.debugRowHeights[3];
            final _FillSpyCanvas spy = _recordFillPaint(renderTable);

            final List<({Rect rect, Color color})> bodyRow1Fills = _fillsForRow(
              spy.fills,
              rowTop: row2Top,
              rowHeight: row2Height,
            );
            bodyRow1Fills.sort(_compareFillLeft);
            expect(bodyRow1Fills, hasLength(2));
            expect(bodyRow1Fills[0].color.toARGB32(), stripeFill.toARGB32());
            expect(bodyRow1Fills[0].rect.left, closeTo(0.0, 0.01));
            expect(bodyRow1Fills[0].rect.width, closeTo(col0Width, 0.01));
            expect(bodyRow1Fills[0].rect.top, closeTo(row2Top, 0.01));
            expect(
              bodyRow1Fills[0].rect.height,
              closeTo(row2Height + row3Height, 0.01),
              reason:
                  '${variant.label} column 0 stripe spans both body rows '
                  '1 and 2',
            );

            expect(bodyRow1Fills[1].color.toARGB32(), stripeFill.toARGB32());
            expect(bodyRow1Fills[1].rect.left, closeTo(col0Width, 0.01));
            expect(bodyRow1Fills[1].rect.width, closeTo(col1Width, 0.01));
            expect(bodyRow1Fills[1].rect.top, closeTo(row2Top, 0.01));
            expect(
              bodyRow1Fills[1].rect.height,
              closeTo(row2Height, 0.01),
              reason: '${variant.label} column 1 stripe covers body row 1 only',
            );

            final List<({Rect rect, Color color})> bodyRow2Fills = _fillsForRow(
              spy.fills,
              rowTop: row3Top,
              rowHeight: row3Height,
            );
            expect(
              bodyRow2Fills,
              hasLength(1),
              reason:
                  '${variant.label} only column 0 spanned stripe reaches '
                  'body row 2',
            );
            expect(bodyRow2Fills.single.rect.left, closeTo(0.0, 0.01));
            expect(bodyRow2Fills.single.rect.width, closeTo(col0Width, 0.01));

            // The matched text of the spanned cell, which reaches into body
            // row 2, is coloured over its starting row's stripe.
            final Color page = variant.theme.effectivePageBackground;
            final Color findFill = variant.theme.findMatchColor;
            final MarkdownTextLeaf spanned = _leafHolding(
              tester,
              'bottom match',
            );
            final int spannedMatch = spanned.leafText.indexOf('match');
            final Color overStripe = markdownTextOnFill(
              fill: findFill,
              surface: Color.alphaBlend(stripeFill, page),
            );
            if (variant.label == 'dark with light stripes') {
              expect(
                markdownTextOnFill(fill: findFill, surface: page),
                isNot(overStripe),
                reason: 'the stripe and the page give different text colours',
              );
            }
            for (int o = spannedMatch; o < spannedMatch + 5; o++) {
              expect(
                spanned.debugFindTextColorAt(o),
                overStripe,
                reason: '${variant.label} spanned cell text at $o',
              );
            }

            // No horizontal divider line crosses column 0 between body rows 1 and 2.
            final List<({Offset p1, Offset p2, Color color})> spyLines =
                spy.lines;
            final List<({Offset p1, Offset p2, Color color})> dividerLines =
                spyLines
                    .where(
                      (({Offset p1, Offset p2, Color color}) l) =>
                          (l.p1.dy - row3Top).abs() < 0.5 &&
                          (l.p2.dy - row3Top).abs() < 0.5,
                    )
                    .toList();
            expect(dividerLines, hasLength(1));
            expect(
              math.min(dividerLines.single.p1.dx, dividerLines.single.p2.dx),
              closeTo(col0Width, 0.01),
              reason:
                  '${variant.label} horizontal divider starts after spanned '
                  'column 0',
            );
            expect(
              math.max(dividerLines.single.p1.dx, dividerLines.single.p2.dx),
              closeTo(col0Width + col1Width, 0.01),
            );
          }
        }
      },
    );
  });

  group('matched text over the page', () {
    for (final _FindTheme findTheme in _findThemes) {
      testWidgets('every matched part in ${findTheme.name} draws its text and '
          'lines by the rule over its fill on the page', (
        WidgetTester tester,
      ) async {
        final List<String> failures = <String>[];
        for (final _FindConstruct construct in _pageConstructs) {
          for (final bool current in <bool>[false, true]) {
            late MarkdownThemeData theme;
            final MarkdownController controller = await _pumpFind(
              tester,
              construct.data,
              appTheme: findTheme.app,
              theme: (BuildContext context) {
                final MarkdownThemeData base = findTheme.theme(context);
                theme = construct.adjust?.call(base) ?? base;
                return theme;
              },
              options: construct.options,
              page: findTheme.page,
            );
            await _highlight(tester, controller, 'needle', current: current);
            _checkMatchedText(
              tester,
              '${construct.name} (${current ? 'current' : 'match'})',
              'needle',
              findFill: current
                  ? theme.currentFindMatchColor
                  : theme.findMatchColor,
              spanFill: construct.spanFill(theme),
              page: findTheme.page,
              failures: failures,
            );
          }
        }
        expect(failures, isEmpty);
        // Mutations that fail this test: dropping `color:` from the part
        // style (contrast); dropping `decorationColor:` (the link and the
        // strikethrough link lines); compositing without the span fill (the
        // chip and mark fills in every theme); reading only
        // `style.backgroundColor` (the Paint highlightStyle case).
      });
    }

    testWidgets('text under a mark inherits its fill through a plain run and '
        'an emphasis child', (WidgetTester tester) async {
      const Color light = Color(0xFFE2E8F0);
      final MarkdownThemeData theme = const MarkdownThemeData.dark().copyWith(
        highlightFill: light,
      );
      final MarkdownController controller = await _pumpFind(
        tester,
        '==needle *em*==',
        theme: (_) => theme,
        page: const Color(0xFF0F172A),
      );
      await _highlight(tester, controller, 'needle em');
      final MarkdownTextLeaf leaf = _leafHolding(tester, 'needle em');
      final int start = leaf.leafText.indexOf('needle em');
      final Color fill = Color.alphaBlend(theme.findMatchColor, light);
      for (int o = start; o < start + 'needle em'.length; o++) {
        expect(leaf.debugFindFillAt(o), fill, reason: 'fill at $o');
        expect(leaf.debugFindTextColorAt(o), _black, reason: 'text at $o');
      }
      // Mutation that fails this test: reading only the span's own style,
      // not the inherited stack (the null-style plain run and the emphasis
      // child have no fill of their own).
    });

    Future<void> expectPixel(
      WidgetTester tester,
      String data, {
      required Color Function(MarkdownThemeData theme, Color page) expected,
    }) async {
      const MarkdownThemeData theme = MarkdownThemeData.dark();
      const Color page = Color(0xFF0F172A);
      final GlobalKey boundaryKey = GlobalKey();
      final MarkdownController controller = await _pumpFind(
        tester,
        data,
        theme: (_) => theme,
        page: page,
        boundaryKey: boundaryKey,
      );
      await _highlight(tester, controller, 'a b');
      final MarkdownTextLeaf leaf = _leafHolding(tester, 'a b');
      final int space = leaf.leafText.indexOf('a b') + 1;
      final Rect rect = leaf.textRangeRect(space, space + 1)!;
      final RenderRepaintBoundary boundary =
          boundaryKey.currentContext!.findRenderObject()!
              as RenderRepaintBoundary;
      final Offset at = boundary.globalToLocal(
        leaf.leafBox.localToGlobal(rect.center),
      );
      final Color pixel = (await tester.runAsync(() async {
        final ui.Image image = await boundary.toImage();
        try {
          return await _pixelAt(image, at);
        } finally {
          image.dispose();
        }
      }))!;
      final Color want = expected(theme, page);
      expect(
        _within1(pixel, want),
        isTrue,
        reason:
            '${leaf.leafBox.runtimeType}: pixel ${_hex(pixel)} where '
            '${_hex(want)}',
      );
    }

    testWidgets('the space of a match in a fenced code block paints the find '
        'fill over the code card over the page', (WidgetTester tester) async {
      await expectPixel(
        tester,
        '```\na b\n```',
        expected: (MarkdownThemeData t, Color page) => Color.alphaBlend(
          t.findMatchColor,
          Color.alphaBlend(t.codeBackground, page),
        ),
      );
    });

    for (final (String, String) leafCase in const <(String, String)>[
      ('a plain paragraph', ''),
      ('a paragraph with a trailing inline image', ' ![x](a.png)'),
    ]) {
      testWidgets('the space of a match in ${leafCase.$1} paints the find '
          'fill over the page', (WidgetTester tester) async {
        await expectPixel(
          tester,
          'a b${leafCase.$2}',
          expected: (MarkdownThemeData t, Color page) =>
              Color.alphaBlend(t.findMatchColor, page),
        );
      });

      testWidgets('the space of a match on a code chip in ${leafCase.$1} '
          'paints the find fill over the chip over the page', (
        WidgetTester tester,
      ) async {
        await expectPixel(
          tester,
          '`a b`${leafCase.$2}',
          expected: (MarkdownThemeData t, Color page) => Color.alphaBlend(
            Color.alphaBlend(t.findMatchColor, t.effectiveInlineCodeBackground),
            page,
          ),
        );
        // Mutation that fails this test: emitting the find fill without the
        // chip under it.
      });

      testWidgets('clearing the highlights in ${leafCase.$1} drops the '
          'recorded parts', (WidgetTester tester) async {
        const MarkdownThemeData theme = MarkdownThemeData.dark();
        final MarkdownController controller = await _pumpFind(
          tester,
          'a b${leafCase.$2}',
          theme: (_) => theme,
          page: const Color(0xFF0F172A),
        );
        await _highlight(tester, controller, 'a b');
        final MarkdownTextLeaf leaf = _leafHolding(tester, 'a b');
        expect(
          leaf.leafBox is RenderMarkdownParagraph,
          leafCase.$2.isEmpty,
          reason: '${leaf.leafBox.runtimeType}',
        );
        expect(leaf.debugFindFillAt(0), theme.findMatchColor);
        controller.clearHighlights();
        await tester.pump();
        await tester.pump();
        expect(leaf.hasHighlight, isFalse);
        for (int o = 0; o < leaf.leafText.length; o++) {
          expect(leaf.debugFindFillAt(o), isNull, reason: 'fill at $o');
          expect(leaf.debugFindTextColorAt(o), isNull, reason: 'text at $o');
        }
        // Mutation that fails this test: keeping the recorded parts when the
        // leaf clears its highlight ranges.
      });

      testWidgets('a new text in ${leafCase.$1} drops the recorded parts', (
        WidgetTester tester,
      ) async {
        const MarkdownThemeData theme = MarkdownThemeData.dark();
        final MarkdownController controller = await _pumpFind(
          tester,
          'a b${leafCase.$2}',
          theme: (_) => theme,
          page: const Color(0xFF0F172A),
        );
        await _highlight(tester, controller, 'a b');
        final MarkdownTextLeaf leaf = _leafHolding(tester, 'a b');
        expect(leaf.debugFindFillAt(0), theme.findMatchColor);
        // The controller answers a dropped highlight by repainting the
        // leaf's ranges, which records parts of its own; detached here, the
        // leaf's own drop is what is read.
        leaf.onHighlightDropped = null;
        const TextSpan next = TextSpan(text: 'x y z');
        final RenderBox box = leaf.leafBox;
        if (box is RenderMarkdownParagraph) {
          box.updateContent(
            text: next,
            plainText: 'x y z',
            textAlign: TextAlign.start,
            textDirection: TextDirection.ltr,
            textScaler: TextScaler.noScaling,
            locale: null,
            chrome: FastTextChrome.none,
          );
        } else {
          (box as RenderParagraph).text = next;
        }
        expect(leaf.hasHighlight, isFalse);
        for (int o = 0; o < 'x y z'.length; o++) {
          expect(leaf.debugFindFillAt(o), isNull, reason: 'fill at $o');
          expect(leaf.debugFindTextColorAt(o), isNull, reason: 'text at $o');
        }
        // Mutation that fails this test: keeping the recorded parts when a
        // new text drops the leaf's highlight.
      });
    }
  });

  group('matched text beside inline widgets', () {
    /// The parent of [target] in [span], or `null` when [target] is not in
    /// it.
    TextSpan? parentOf(InlineSpan span, InlineSpan target) {
      if (span is! TextSpan) {
        return null;
      }
      for (final InlineSpan child in span.children ?? const <InlineSpan>[]) {
        if (identical(child, target)) {
          return span;
        }
        final TextSpan? found = parentOf(child, target);
        if (found != null) {
          return found;
        }
      }
      return null;
    }

    PlaceholderSpan placeholderOf(InlineSpan span) {
      PlaceholderSpan? found;
      span.visitChildren((InlineSpan s) {
        if (s is PlaceholderSpan) {
          found = s;
          return false;
        }
        return true;
      });
      return found!;
    }

    for (final (String, String) widgetCase in const <(String, String)>[
      ('an inline image', 'before ![pic](a.png) needle after'),
      ('a keycap', 'x <kbd>K</kbd> needle'),
    ]) {
      testWidgets('beside ${widgetCase.$1}, the widget span stays the same '
          'instance and only the text of a match is painted', (
        WidgetTester tester,
      ) async {
        const MarkdownThemeData theme = MarkdownThemeData.dark();
        const Color page = Color(0xFF0F172A);
        final MarkdownController controller = await _pumpFind(
          tester,
          widgetCase.$2,
          theme: (_) => theme,
          page: page,
          options: _engineTags,
        );
        final MarkdownTextLeaf leaf = _leafHolding(tester, ' needle');
        final InlineSpan base = _paintedSpanOf(leaf);
        final PlaceholderSpan widget = placeholderOf(base);
        final TextSpan baseParent = parentOf(base, widget)!;
        final int slot = leaf.leafText.indexOf('￼');
        final int needle = leaf.leafText.indexOf(' needle');
        expect(needle, slot + 1);

        await _highlight(tester, controller, 'needle');
        final List<String> failures = <String>[];
        _checkMatchedText(
          tester,
          'needle',
          'needle',
          findFill: theme.findMatchColor,
          spanFill: null,
          page: page,
          failures: failures,
        );
        expect(failures, isEmpty);
        expect(identical(placeholderOf(_paintedSpanOf(leaf)), widget), isTrue);

        // The controller places a match around a widget, never over it, so
        // the leaf is given a range that holds the widget directly.
        leaf.setHighlightRanges(
          <(int, int)>[(0, needle + ' needle'.length)],
          1,
          MarkdownFindPaint(
            match: theme.findMatchColor,
            current: theme.currentFindMatchColor,
            surface: page,
          ),
        );
        await tester.pump();
        final InlineSpan painted = _paintedSpanOf(leaf);
        final TextSpan? paintedParent = parentOf(painted, widget);
        expect(paintedParent, isNotNull, reason: 'the same widget span');
        expect(identical(paintedParent!.style, baseParent.style), isTrue);
        final Color text = markdownTextOnFill(
          fill: theme.findMatchColor,
          surface: page,
        );
        for (int o = 0; o < needle + ' needle'.length; o++) {
          final bool isSlot = o == slot;
          expect(
            leaf.debugFindFillAt(o),
            isSlot ? isNull : theme.findMatchColor,
            reason: 'fill at $o',
          );
          expect(
            leaf.debugFindTextColorAt(o),
            isSlot ? isNull : text,
            reason: 'text at $o',
          );
        }
        // Mutation that fails this test: wrapping the placeholder in a
        // coloured TextSpan (its parent is a new span, not the one it sat in).
      });
    }
  });

  group('a transparent find fill', () {
    testWidgets('leaves matched text and its lines in their own colours '
        'while the current match follows the rule', (
      WidgetTester tester,
    ) async {
      const MarkdownThemeData theme = MarkdownThemeData.dark(
        findMatchColor: Color(0x00000000),
      );
      const Color page = Color(0xFF0F172A);
      final MarkdownController controller = await _pumpFind(
        tester,
        '[needle](https://example.com) and ~~needle~~',
        theme: (_) => theme,
        page: page,
      );
      final MarkdownTextLeaf leaf = _leafHolding(tester, 'needle and');
      final String text = leaf.leafText;
      final int first = text.indexOf('needle');
      final int second = text.lastIndexOf('needle');
      final List<({Color? text, Color? line})> before =
          <({Color? text, Color? line})>[
            for (int o = 0; o < text.length; o++)
              _paintedColorsAt(_paintedSpanOf(leaf), o),
          ];
      final List<MarkdownTextMatch> found = controller.find('needle');
      expect(found, hasLength(2));
      controller.setHighlights(found, current: found.last);
      await tester.pump();
      await tester.pump();
      expect(leaf.hasHighlight, isTrue);
      for (int o = first; o < first + 'needle'.length; o++) {
        expect(leaf.debugFindTextColorAt(o), isNull, reason: 'text at $o');
        expect(leaf.debugFindFillAt(o), isNull, reason: 'fill at $o');
        expect(_paintedColorsAt(_paintedSpanOf(leaf), o), before[o]);
      }
      final Color fill = theme.currentFindMatchColor;
      for (int o = second; o < second + 'needle'.length; o++) {
        expect(leaf.debugFindFillAt(o), fill);
        final Color text = markdownTextOnFill(fill: fill, surface: page);
        expect(leaf.debugFindTextColorAt(o), text);
        expect(_paintedColorsAt(_paintedSpanOf(leaf), o), (
          text: text,
          line: text,
        ));
      }
      // Mutation that fails this test: recolouring a part regardless of the
      // alpha of its find fill.
    });
  });

  group('matched text over the fills behind it', () {
    const Color light = Color(0xFFE2E8F0);
    const String colspanTable =
        '<table>\n'
        '  <thead><tr><th>h</th><th>i</th></tr></thead>\n'
        '  <tbody>\n'
        '    <tr><td>a</td><td>b</td></tr>\n'
        '    <tr><td colspan="2">needle</td></tr>\n'
        '  </tbody>\n'
        '</table>\n';

    /// Whether [leaf] has an ancestor that [test] accepts.
    bool hasAncestor(MarkdownTextLeaf leaf, bool Function(RenderObject) test) {
      for (RenderObject? n = leaf.leafBox.parent; n != null; n = n.parent) {
        if (test(n)) {
          return true;
        }
      }
      return false;
    }

    bool paintsOwnFill(MarkdownTextLeaf leaf) {
      final RenderBox box = leaf.leafBox;
      return box is RenderMarkdownParagraph && box.fillBehind(box) != null;
    }

    bool inFlowPadding(MarkdownTextLeaf leaf) => hasAncestor(
      leaf,
      (RenderObject n) =>
          n is RenderMarkdownFlowPadding && n.decoration?.color != null,
    );

    bool inDecoratedBox(MarkdownTextLeaf leaf) => hasAncestor(
      leaf,
      (RenderObject n) =>
          n is RenderDecoratedBox &&
          (n.decoration as BoxDecoration).color != null,
    );

    bool inTable(MarkdownTextLeaf leaf) =>
        hasAncestor(leaf, (RenderObject n) => n is RenderMarkdownTable);

    /// The constructs whose matched text sits on an engine fill: the source,
    /// its options, the render path the fill reaches the text through, and
    /// the opaque surface built from the theme's tokens over [page].
    final List<
      ({
        String name,
        String data,
        MarkdownOptions? options,
        bool Function(MarkdownTextLeaf leaf) path,
        Color Function(MarkdownThemeData t, Color page) surface,
      })
    >
    constructs =
        <
          ({
            String name,
            String data,
            MarkdownOptions? options,
            bool Function(MarkdownTextLeaf leaf) path,
            Color Function(MarkdownThemeData t, Color page) surface,
          })
        >[
          (
            name: 'single-paragraph quote',
            data: '> needle',
            options: null,
            path: paintsOwnFill,
            surface: (MarkdownThemeData t, Color page) =>
                Color.alphaBlend(t.effectiveBlockquoteBackground, page),
          ),
          (
            name: 'multi-block quote',
            data: '> needle\n>\n> more',
            options: null,
            path: inFlowPadding,
            surface: (MarkdownThemeData t, Color page) =>
                Color.alphaBlend(t.effectiveBlockquoteBackground, page),
          ),
          (
            name: 'NOTE alert',
            data: '> [!NOTE]\n> needle',
            options: null,
            path: inFlowPadding,
            surface: (MarkdownThemeData t, Color page) =>
                Color.alphaBlend(t.alertPalette.note.background, page),
          ),
          (
            name: 'table header',
            data: '| needle | h |\n| --- | --- |\n| a | b |\n| c | d |',
            options: null,
            path: inTable,
            surface: (MarkdownThemeData t, Color page) =>
                Color.alphaBlend(t.effectiveTableHeaderBackground, page),
          ),
          (
            name: 'table plain row',
            data: '| h | i |\n| --- | --- |\n| needle | b |\n| c | d |',
            options: null,
            path: inTable,
            surface: (MarkdownThemeData t, Color page) => page,
          ),
          (
            name: 'table stripe row',
            data: '| h | i |\n| --- | --- |\n| a | b |\n| needle | d |',
            options: null,
            path: inTable,
            surface: (MarkdownThemeData t, Color page) =>
                Color.alphaBlend(t.effectiveTableStripeBackground, page),
          ),
          (
            name: 'colspan table stripe row',
            data: colspanTable,
            options: const MarkdownOptions.github(),
            path: inTable,
            surface: (MarkdownThemeData t, Color page) =>
                Color.alphaBlend(t.effectiveTableStripeBackground, page),
          ),
          (
            name: 'fenced code',
            data: '```\nneedle\n```',
            options: null,
            path: inDecoratedBox,
            surface: (MarkdownThemeData t, Color page) =>
                Color.alphaBlend(t.codeBackground, page),
          ),
        ];

    /// Checks that every offset of [needle] paints [findFill] with the text
    /// and line colour the rule gives over [surface], and adds the first
    /// failure to [failures].
    void checkOverSurface(
      WidgetTester tester,
      String label,
      String needle, {
      required Color findFill,
      required Color surface,
      required List<String> failures,
    }) {
      _checkMatchedText(
        tester,
        label,
        needle,
        findFill: findFill,
        spanFill: null,
        page: surface,
        failures: failures,
      );
      final MarkdownTextLeaf leaf = _leafHolding(tester, needle);
      final int start = leaf.leafText.indexOf(needle);
      final Color want = markdownTextOnFill(fill: findFill, surface: surface);
      for (int o = start; o < start + needle.length; o++) {
        final Color? text = leaf.debugFindTextColorAt(o);
        if (text != want) {
          failures.add(
            '$label: text ${_hexOrNull(text)} at $o where ${_hex(want)} '
            'over ${_hex(surface)}',
          );
          return;
        }
      }
    }

    for (final _FindTheme findTheme in _findThemes) {
      testWidgets('every matched part in ${findTheme.name} draws its text by '
          'the rule over the engine fills behind it', (
        WidgetTester tester,
      ) async {
        final List<String> failures = <String>[];
        for (final construct in constructs) {
          for (final bool current in <bool>[false, true]) {
            late MarkdownThemeData theme;
            final MarkdownController controller = await _pumpFind(
              tester,
              construct.data,
              appTheme: findTheme.app,
              theme: (BuildContext context) => theme = findTheme.theme(context),
              options: construct.options,
              page: findTheme.page,
            );
            await _highlight(tester, controller, 'needle', current: current);
            expect(
              construct.path(_leafHolding(tester, 'needle')),
              isTrue,
              reason: '${construct.name} reaches its text by its render path',
            );
            checkOverSurface(
              tester,
              '${construct.name} (${current ? 'current' : 'match'})',
              'needle',
              findFill: current
                  ? theme.currentFindMatchColor
                  : theme.findMatchColor,
              surface: construct.surface(theme, findTheme.page),
              failures: failures,
            );
          }
        }
        expect(failures, isEmpty);
        // Mutation that fails this test: compositing the collected fills
        // over transparent instead of the page (the plain row's surface is
        // translucent, which markdownTextOnFill asserts against).
      });
    }

    testWidgets('light engine fills on a dark page turn the matched text '
        'black, construct by construct', (WidgetTester tester) async {
      const MarkdownThemeData dark = MarkdownThemeData.dark();
      final MarkdownThemeData theme = dark.copyWith(
        codeBackground: light,
        blockquoteBackground: light,
        alertPalette: dark.alertPalette.copyWith(
          note: dark.alertPalette.note.copyWith(background: light),
        ),
        tableHeaderBackground: light,
        tableStripeBackground: light,
        highlightFill: light,
      );
      const Color page = Color(0xFF0F172A);
      final Color findFill = theme.findMatchColor;
      expect(markdownTextOnFill(fill: findFill, surface: page), _white);
      expect(markdownTextOnFill(fill: findFill, surface: light), _black);
      final List<String> failures = <String>[];
      for (final construct in constructs) {
        if (construct.name == 'table plain row') {
          continue;
        }
        final MarkdownController controller = await _pumpFind(
          tester,
          construct.data,
          theme: (_) => theme,
          options: construct.options,
          page: page,
        );
        await _highlight(tester, controller, 'needle');
        expect(construct.surface(theme, page), light);
        checkOverSurface(
          tester,
          construct.name,
          'needle',
          findFill: findFill,
          surface: light,
          failures: failures,
        );
      }
      expect(failures, isEmpty);
      // Mutations that fail this test, each on its own construct: the
      // resolver skipping RenderDecoratedBox (fenced code); skipping the
      // leaf's own fillBehind (single-paragraph quote); skipping
      // RenderMarkdownFlowPadding's (multi-block quote, alert); skipping
      // RenderMarkdownTable's (header, stripe, colspan stripe).
    });

    testWidgets('nested translucent fills are composited outermost first', (
      WidgetTester tester,
    ) async {
      const Color alertFill = Color(0xCCFFFFFF);
      const Color quoteFill = Color(0xCC000000);
      const MarkdownThemeData dark = MarkdownThemeData.dark();
      final MarkdownThemeData theme = dark.copyWith(
        blockquoteBackground: quoteFill,
        alertPalette: dark.alertPalette.copyWith(
          note: dark.alertPalette.note.copyWith(background: alertFill),
        ),
      );
      const Color page = Color(0xFF0F172A);
      final Color findFill = theme.findMatchColor;
      final Color outermostFirst = Color.alphaBlend(
        quoteFill,
        Color.alphaBlend(alertFill, page),
      );
      final Color innermostFirst = Color.alphaBlend(
        alertFill,
        Color.alphaBlend(quoteFill, page),
      );
      expect(
        markdownTextOnFill(fill: findFill, surface: outermostFirst),
        isNot(markdownTextOnFill(fill: findFill, surface: innermostFirst)),
        reason: 'the two orders pick different text colours',
      );
      final MarkdownController controller = await _pumpFind(
        tester,
        '> [!NOTE]\n> > needle',
        theme: (_) => theme,
        page: page,
      );
      await _highlight(tester, controller, 'needle');
      final List<String> failures = <String>[];
      checkOverSurface(
        tester,
        'quote inside an alert',
        'needle',
        findFill: findFill,
        surface: outermostFirst,
        failures: failures,
      );
      expect(failures, isEmpty);
      // Mutation that fails this test: compositing the collected fills
      // innermost first.
    });

    testWidgets('a match in an item of a list built item by item reads the '
        'fills up to its item, not a consumer fill above the view', (
      WidgetTester tester,
    ) async {
      const MarkdownThemeData theme = MarkdownThemeData.dark();
      const Color page = Color(0xFF0F172A);
      final Color findFill = theme.findMatchColor;
      expect(markdownTextOnFill(fill: findFill, surface: light), _black);
      final String data = <String>[
        for (int i = 1; i <= 20; i++) '- item $i${i == 12 ? ' needle' : ''}',
      ].join('\n');
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DecoratedBox(
              decoration: const BoxDecoration(color: light),
              child: MarkdownView(
                data,
                controller: controller,
                theme: theme,
                selectable: false,
                renderOptions: const MarkdownRenderOptions(
                  virtualizeContainerItems: true,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      final MarkdownTextLeaf leaf = _leafHolding(tester, 'needle');
      final List<RenderObject> itemHosts = <RenderObject>[
        for (final Element e
            in find.byType(MarkdownContainerItemWidget).evaluate())
          e.findRenderObject()!,
      ];
      expect(itemHosts.length, greaterThan(1), reason: 'built item by item');
      expect(hasAncestor(leaf, itemHosts.contains), isTrue);
      await _highlight(tester, controller, 'needle');
      expect(tester.takeException(), isNull);
      final int start = leaf.leafText.indexOf('needle');
      final Color want = markdownTextOnFill(fill: findFill, surface: page);
      expect(want, _white);
      for (int o = start; o < start + 'needle'.length; o++) {
        expect(leaf.debugFindTextColorAt(o), want, reason: 'text at $o');
      }

      // A host that is not above the leaf: the walk meets the list's sliver
      // first, and the guard names the leaf and the host.
      final RenderConstrainedBox stray = RenderConstrainedBox(
        additionalConstraints: const BoxConstraints(),
      );
      expect(
        () => resolveMarkdownSurface(
          leaf.leafBox,
          stopAt: stray,
          page: page,
          pass: MarkdownFindPass(),
        ),
        throwsA(
          isA<AssertionError>().having(
            (AssertionError e) => '${e.message}',
            'message',
            allOf(
              contains(leaf.leafBox.toStringShort()),
              contains(stray.toStringShort()),
            ),
          ),
        ),
      );
      // Mutation that fails this test: passing the block's active context
      // as the host of every item group (the walk from item 12 misses its
      // host, and the guard's AssertionError naming the leaf is taken as the
      // test's exception).
    });
  });

  group('matched text after a theme change', () {
    const Color darkPage = Color(0xFF0F172A);
    const Color lightPage = Color(0xFFFFFFFF);
    const Color light = Color(0xFFE2E8F0);
    const Color paleFind = Color(0x40FFD700);
    const Color deepFind = Color(0xFF202020);
    final MarkdownThemeData base = const MarkdownThemeData.dark().copyWith(
      pageBackground: darkPage,
      codeBackground: const Color(0xFF161B22),
      blockquoteBackground: const Color(0xFF1E293B),
      findMatchColor: paleFind,
    );

    Color pageOf(MarkdownThemeData t) => t.effectivePageBackground;
    Color codeOf(MarkdownThemeData t) =>
        Color.alphaBlend(t.codeBackground, t.effectivePageBackground);
    Color quoteOf(MarkdownThemeData t) => Color.alphaBlend(
      t.effectiveBlockquoteBackground,
      t.effectivePageBackground,
    );

    /// Pumps one view of [data] themed [theme]; a later call with another
    /// theme updates the same view.
    Future<void> pumpThemed(
      WidgetTester tester,
      String data,
      MarkdownController controller,
      MarkdownThemeData theme, {
      bool virtualizeContainerItems = false,
    }) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MarkdownView(
              data,
              controller: controller,
              theme: theme,
              selectable: false,
              renderOptions: MarkdownRenderOptions(
                virtualizeContainerItems: virtualizeContainerItems,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
    }

    /// Adds a line to [failures] unless every offset of `needle` in the leaf
    /// holding [text] paints the find fill of [theme] with the text colour
    /// the rule gives for that fill over [surface].
    void expectFollows(
      WidgetTester tester,
      String label,
      String text,
      MarkdownThemeData theme,
      Color surface,
      List<String> failures,
    ) {
      final MarkdownTextLeaf leaf = _leafHolding(tester, text);
      final int start = leaf.leafText.indexOf('needle');
      final Color fill = theme.findMatchColor;
      final Color want = markdownTextOnFill(fill: fill, surface: surface);
      for (int o = start; o < start + 'needle'.length; o++) {
        final Color? paintedFill = leaf.debugFindFillAt(o);
        final Color? paintedText = leaf.debugFindTextColorAt(o);
        if (paintedFill != fill || paintedText != want) {
          failures.add(
            '$label: fill ${_hexOrNull(paintedFill)} and text '
            '${_hexOrNull(paintedText)} at $o where ${_hex(fill)} and '
            '${_hex(want)}',
          );
          return;
        }
      }
    }

    testWidgets('the matched text of a paragraph, a fenced code block and a '
        'quote follows a change of each colour behind it on the next frame', (
      WidgetTester tester,
    ) async {
      const String data =
          'para needle\n\n```\ncode needle\n```\n\n> quote needle\n';
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      await pumpThemed(tester, data, controller, base);
      controller.setHighlights(controller.find('needle'));
      await tester.pump();
      await tester.pump();
      final List<(String, String, Color Function(MarkdownThemeData))> parts =
          <(String, String, Color Function(MarkdownThemeData))>[
            ('paragraph', 'para needle', pageOf),
            ('fenced code', 'code needle', codeOf),
            ('quote', 'quote needle', quoteOf),
          ];
      final List<String> failures = <String>[];
      for (final (
            String name,
            String needle,
            Color Function(MarkdownThemeData) surface,
          )
          in parts) {
        expectFollows(
          tester,
          'first $name',
          needle,
          base,
          surface(base),
          failures,
        );
      }
      expect(failures, isEmpty);

      // Each step changes one colour of the theme before it and turns the
      // rule's colour over the named parts.
      MarkdownThemeData previous = base;
      for (final (String change, MarkdownThemeData next, List<String> flips)
          in <(String, MarkdownThemeData, List<String>)>[
            (
              'pageBackground',
              base.copyWith(pageBackground: lightPage),
              <String>['paragraph'],
            ),
            (
              'codeBackground',
              base.copyWith(pageBackground: lightPage, codeBackground: light),
              <String>['fenced code'],
            ),
            (
              'blockquoteBackground',
              base.copyWith(
                pageBackground: lightPage,
                codeBackground: light,
                blockquoteBackground: light,
              ),
              <String>['quote'],
            ),
            (
              'findMatchColor',
              base.copyWith(
                pageBackground: lightPage,
                codeBackground: light,
                blockquoteBackground: light,
                findMatchColor: deepFind,
              ),
              <String>['paragraph', 'fenced code', 'quote'],
            ),
          ]) {
        for (final (
              String name,
              String _,
              Color Function(MarkdownThemeData) surface,
            )
            in parts) {
          final bool flipped =
              markdownTextOnFill(
                fill: previous.findMatchColor,
                surface: surface(previous),
              ) !=
              markdownTextOnFill(
                fill: next.findMatchColor,
                surface: surface(next),
              );
          expect(
            flipped,
            flips.contains(name),
            reason: 'a change of $change turns the colour over $name',
          );
        }
        await pumpThemed(tester, data, controller, next);
        for (final (
              String name,
              String needle,
              Color Function(MarkdownThemeData) surface,
            )
            in parts) {
          expectFollows(
            tester,
            '$name after a change of $change',
            needle,
            next,
            surface(next),
            failures,
          );
        }
        previous = next;
      }
      expect(failures, isEmpty);
      // Mutation that fails this test: removing the top-level block host's
      // report of a theme change (the paragraph, the code block and the
      // quote keep the colours of the theme before).
    });

    testWidgets('the matched text in item 12 of a list built item by item '
        'follows a change of the page and of the find fill', (
      WidgetTester tester,
    ) async {
      final String data = <String>[
        for (int i = 1; i <= 20; i++) '- item $i${i == 12 ? ' needle' : ''}',
      ].join('\n');
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      await pumpThemed(
        tester,
        data,
        controller,
        base,
        virtualizeContainerItems: true,
      );
      expect(
        find.byType(MarkdownContainerItemWidget).evaluate().length,
        greaterThan(1),
        reason: 'built item by item',
      );
      controller.setHighlights(controller.find('needle'));
      await tester.pump();
      await tester.pump();
      final List<String> failures = <String>[];
      expectFollows(
        tester,
        'first item 12',
        'item 12 needle',
        base,
        darkPage,
        failures,
      );
      expect(failures, isEmpty);
      MarkdownThemeData previous = base;
      for (final (String change, MarkdownThemeData next)
          in <(String, MarkdownThemeData)>[
            ('pageBackground', base.copyWith(pageBackground: lightPage)),
            (
              'findMatchColor',
              base.copyWith(
                pageBackground: lightPage,
                findMatchColor: deepFind,
              ),
            ),
          ]) {
        expect(
          markdownTextOnFill(
            fill: previous.findMatchColor,
            surface: pageOf(previous),
          ),
          isNot(
            markdownTextOnFill(
              fill: next.findMatchColor,
              surface: pageOf(next),
            ),
          ),
          reason: 'a change of $change turns the colour over the item',
        );
        await pumpThemed(
          tester,
          data,
          controller,
          next,
          virtualizeContainerItems: true,
        );
        expectFollows(
          tester,
          'item 12 after a change of $change',
          'item 12 needle',
          next,
          pageOf(next),
          failures,
        );
        previous = next;
      }
      expect(failures, isEmpty);
      // Mutation that fails this test: removing the container item host's
      // report of a theme change.
    });
  });

  group('matched text under a selection', () {
    final MarkdownThemeData m3Dark = MarkdownThemeData.fromColorScheme(_m3Dark);
    final Color page = _m3Dark.surface;

    /// The fast leaf of [text], which the case needs to be one.
    RenderMarkdownParagraph fastLeaf(WidgetTester tester, String text) {
      final MarkdownTextLeaf leaf = _leafHolding(tester, text);
      expect(leaf.leafBox, isA<RenderMarkdownParagraph>());
      return leaf.leafBox as RenderMarkdownParagraph;
    }

    testWidgets('a drag to the middle of a match draws the selected part '
        'black and the rest white, and extending and clearing the '
        'selection follow', (WidgetTester tester) async {
      final GlobalKey boundaryKey = GlobalKey();
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      const String data = 'x needle y';
      await _pumpSelectable(
        tester,
        data,
        controller,
        theme: m3Dark,
        page: page,
        selection: _m3DarkSelection,
        boundaryKey: boundaryKey,
      );
      await _highlight(tester, controller, 'needle');
      final RenderMarkdownParagraph leaf = fastLeaf(tester, 'needle');
      final int s = leaf.leafText.indexOf('needle');
      _expectFlips(m3Dark.findMatchColor, page, _m3DarkSelection);

      final TestGesture gesture = await _pressAndDrag(
        tester,
        _glyphStart(leaf, s),
        _glyphStart(leaf, s + 3),
      );
      expect(leaf.selectedRanges(), <(int, int)>[(s, s + 3)]);
      List<Color> pixels = await _pixelsAt(tester, boundaryKey, <Offset>[
        for (int o = s; o < s + 6; o++) _glyphCentre(leaf, o),
      ]);
      for (int i = 0; i < 6; i++) {
        final Color want = i < 3 ? _black : _white;
        expect(leaf.debugFindTextColorAt(s + i), want, reason: 'text at $i');
        expect(
          _within1(pixels[i], want),
          isTrue,
          reason: 'glyph $i: ${_hex(pixels[i])} where ${_hex(want)}',
        );
      }

      await gesture.moveTo(_glyphStart(leaf, s + 5) + const Offset(14, 0));
      await tester.pump();
      expect(leaf.selectedRanges(), <(int, int)>[(s, s + 6)]);
      pixels = await _pixelsAt(tester, boundaryKey, <Offset>[
        for (int o = s; o < s + 6; o++) _glyphCentre(leaf, o),
      ]);
      for (int i = 0; i < 6; i++) {
        expect(leaf.debugFindTextColorAt(s + i), _black, reason: 'text $i');
        expect(_within1(pixels[i], _black), isTrue, reason: 'glyph $i');
      }
      await gesture.up();
      await tester.pump();

      // A click away from the text clears the selection.
      await tester.tapAt(
        leaf.leafBox.localToGlobal(Offset(1, leaf.size.height + 40)),
        kind: PointerDeviceKind.mouse,
      );
      await tester.pump();
      expect(leaf.selectedRanges(), isEmpty);
      pixels = await _pixelsAt(tester, boundaryKey, <Offset>[
        for (int o = s; o < s + 6; o++) _glyphCentre(leaf, o),
      ]);
      for (int i = 0; i < 6; i++) {
        expect(leaf.debugFindTextColorAt(s + i), _white, reason: 'text $i');
        expect(_within1(pixels[i], _white), isTrue, reason: 'glyph $i');
      }
      expect(leaf.debugHasFindVariant, isFalse);
      // Mutations that fail this test: building the variant over `surface`
      // instead of the selection composited on it (`nee` stays white);
      // drawing the variant without clipping the region out of it (`dle`
      // turns black).
    });

    testWidgets('a drag in the frame of a current-match advance paints the '
        'new parts under the new selection', (WidgetTester tester) async {
      final GlobalKey boundaryKey = GlobalKey();
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      const String data = 'x needle needle y';
      await _pumpSelectable(
        tester,
        data,
        controller,
        theme: m3Dark,
        page: page,
        selection: _m3DarkSelection,
        boundaryKey: boundaryKey,
      );
      final List<MarkdownTextMatch> found = controller.find('needle');
      expect(found, hasLength(2));
      controller.setHighlights(found, current: found.first);
      await tester.pump();
      await tester.pump();
      final RenderMarkdownParagraph leaf = fastLeaf(tester, 'needle needle');
      final int s = leaf.leafText.indexOf('needle');
      _expectFlips(m3Dark.findMatchColor, page, _m3DarkSelection);
      // The current fill draws black over both surfaces.
      expect(
        markdownTextOnFill(fill: m3Dark.currentFindMatchColor, surface: page),
        _black,
      );

      // The drag reaches the middle of the first match while it is the
      // current one, whose fill flips nothing.
      final TestGesture gesture = await _pressAndDrag(
        tester,
        _glyphStart(leaf, s),
        _glyphStart(leaf, s + 3),
      );
      expect(leaf.selectedRanges(), <(int, int)>[(s, s + 3)]);
      expect(leaf.debugHasFindVariant, isFalse);
      // One frame: a drag event that keeps the selection, and the current
      // match moving to the second.
      await gesture.moveTo(_glyphStart(leaf, s + 3) + const Offset(2, 0));
      controller.setHighlights(found, current: found.last);
      await tester.pump();
      await tester.pump();
      expect(leaf.selectedRanges(), <(int, int)>[(s, s + 3)]);
      final List<Color> pixels = await _pixelsAt(tester, boundaryKey, <Offset>[
        for (int o = s; o < s + 13; o++) _glyphCentre(leaf, o),
      ]);
      for (int i = 0; i < 13; i++) {
        if (i == 6) {
          continue;
        }
        final Color want = i < 3 || i > 6 ? _black : _white;
        expect(leaf.debugFindTextColorAt(s + i), want, reason: 'text at $i');
        expect(
          _within1(pixels[i], want),
          isTrue,
          reason: 'glyph $i: ${_hex(pixels[i])} where ${_hex(want)}',
        );
      }
      await gesture.up();
      // Mutation that fails this test: reading the highlight the leaf held
      // at the first selected paint instead of the one it holds at this
      // paint (`nee` keeps the white of the current fill, which flips
      // nothing).
    });

    testWidgets('a selected match inside a superscript draws in the selected '
        'colour at the raised position, and its region follows the raised '
        'boxes', (WidgetTester tester) async {
      final GlobalKey boundaryKey = GlobalKey();
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      const String data = 'x ^needle^ y';
      await _pumpSelectable(
        tester,
        data,
        controller,
        theme: m3Dark,
        page: page,
        selection: _m3DarkSelection,
        boundaryKey: boundaryKey,
      );
      await _highlight(tester, controller, 'needle');
      final RenderMarkdownParagraph leaf = fastLeaf(tester, 'needle');
      final int s = leaf.leafText.indexOf('needle');
      expect(leaf.tables.shiftedRuns, isNotEmpty);
      final Rect raised = leaf.textRangeRect(s, s + 1)!;
      final Rect unraised = leaf.textLayout
          .boxesForRange(s, s + 1)
          .single
          .toRect();
      expect(raised.top, lessThan(unraised.top - 2));

      // Half the match: the region is cut by the raised boxes of the
      // selected glyphs.
      TestGesture gesture = await _pressAndDrag(
        tester,
        _glyphStart(leaf, s),
        _glyphStart(leaf, s + 3),
      );
      expect(leaf.selectedRanges(), <(int, int)>[(s, s + 3)]);
      final List<Rect> region = leaf.debugFindRegion!;
      expect(region, isNotEmpty);
      // The raised line-height boxes of the selected glyphs, in the leaf's
      // coordinates.
      final Offset pad =
          leaf.textRangeRect(s, s + 1)!.topLeft -
          shiftBoxes(
            leaf.textLayout,
            TextSelection(baseOffset: s, extentOffset: s + 1),
            leaf.tables.shiftedRuns,
          ).first.toRect().topLeft;
      final List<Rect> selectedBoxes = <Rect>[
        for (final ui.TextBox box in shiftBoxes(
          leaf.textLayout,
          TextSelection(baseOffset: s, extentOffset: s + 3),
          leaf.tables.shiftedRuns,
          boxHeightStyle: ui.BoxHeightStyle.max,
        ))
          box.toRect().shift(pad),
      ];
      for (final Rect box in selectedBoxes) {
        for (final Rect r in region) {
          final Rect overlap = r.intersect(box);
          expect(
            overlap.width > 0.01 && overlap.height > 0.01,
            isFalse,
            reason: 'the region $r overlaps the raised selected box $box',
          );
        }
      }
      for (int o = s + 3; o < s + 6; o++) {
        final Offset centre = leaf.textRangeRect(o, o + 1)!.center;
        expect(
          region.any((Rect r) => r.contains(centre)),
          isTrue,
          reason: 'the region holds the raised glyph $o',
        );
      }
      await gesture.up();
      await tester.pump();

      // The whole match: drawn black where it is raised.
      gesture = await _pressAndDrag(
        tester,
        _glyphStart(leaf, s),
        _glyphStart(leaf, s + 5) + const Offset(10, 0),
      );
      expect(leaf.selectedRanges(), <(int, int)>[(s, s + 6)]);
      final List<Color> pixels = await _pixelsAt(tester, boundaryKey, <Offset>[
        for (int o = s; o < s + 6; o++) _glyphCentre(leaf, o),
      ]);
      for (int i = 0; i < 6; i++) {
        expect(
          _within1(pixels[i], _black),
          isTrue,
          reason: 'raised glyph $i: ${_hex(pixels[i])}',
        );
      }
      await gesture.up();
      // Mutation that fails this test: reading the region's boxes without
      // the shifted runs (the region keeps the band above the unraised
      // selected boxes, which the raised ones cover).
    });

    testWidgets('the space of a selected match paints the find fill over the '
        'selection over the surface', (WidgetTester tester) async {
      for (final (String, Color Function(MarkdownThemeData t)) leafCase
          in <(String, Color Function(MarkdownThemeData t))>[
            ('x a b y', (MarkdownThemeData t) => page),
            (
              '```\nx a b y\n```',
              (MarkdownThemeData t) => Color.alphaBlend(t.codeBackground, page),
            ),
          ]) {
        final GlobalKey boundaryKey = GlobalKey();
        final MarkdownController controller = MarkdownController();
        addTearDown(controller.dispose);
        await _pumpSelectable(
          tester,
          leafCase.$1,
          controller,
          theme: m3Dark,
          page: page,
          selection: _m3DarkSelection,
          boundaryKey: boundaryKey,
        );
        await _highlight(tester, controller, 'a b');
        final RenderMarkdownParagraph leaf = fastLeaf(tester, 'a b');
        final int s = leaf.leafText.indexOf('a b');
        final Color surface = leafCase.$2(m3Dark);
        _expectFlips(m3Dark.findMatchColor, surface, _m3DarkSelection);
        final TestGesture gesture = await _pressAndDrag(
          tester,
          _glyphStart(leaf, s - 2),
          _glyphStart(leaf, s + 4),
        );
        final List<Color> pixels = await _pixelsAt(
          tester,
          boundaryKey,
          <Offset>[_glyphCentre(leaf, s + 1), _glyphCentre(leaf, s)],
        );
        final Color want = Color.alphaBlend(
          m3Dark.findMatchColor,
          Color.alphaBlend(_m3DarkSelection, surface),
        );
        expect(
          _within1(pixels.first, want),
          isTrue,
          reason: '${leafCase.$1}: ${_hex(pixels.first)} where ${_hex(want)}',
        );
        expect(_within1(pixels.last, _black), isTrue, reason: leafCase.$1);
        await gesture.up();
      }
      // Mutation that fails this test: drawing the selection over the text
      // instead of under it (the space shows the selection over the fill).
    });

    testWidgets('the region\'s edges are hard: every pixel of the column at '
        'a fractional edge draws once', (WidgetTester tester) async {
      final GlobalKey boundaryKey = GlobalKey();
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      const String data = 'needlexxxxxxx';
      await _pumpSelectable(
        tester,
        data,
        controller,
        theme: m3Dark,
        page: page,
        selection: _m3DarkSelection,
        boundaryKey: boundaryKey,
        inset: const EdgeInsets.only(left: 0.4, top: 0.3),
      );
      await _highlight(tester, controller, 'needle');
      final RenderMarkdownParagraph leaf = fastLeaf(tester, 'needle');
      final TestGesture gesture = await _pressAndDrag(
        tester,
        _glyphStart(leaf, 0),
        _glyphStart(leaf, 3),
      );
      expect(leaf.selectedRanges(), <(int, int)>[(0, 3)]);
      final List<Rect> region = leaf.debugFindRegion!;
      // The region's right edge lies inside the glyph after the match.
      final double edge = region.map((Rect r) => r.right).reduce(math.max);
      final Rect after = leaf.textRangeRect(6, 7)!;
      final Rect next = leaf.textRangeRect(7, 8)!;
      final Rect glyph = edge < after.right ? after : next;
      expect(edge, greaterThan(glyph.left + 2));
      expect(edge, lessThan(glyph.right - 2));
      final RenderRepaintBoundary boundary =
          boundaryKey.currentContext!.findRenderObject()!
              as RenderRepaintBoundary;
      final double x = boundary
          .globalToLocal(leaf.localToGlobal(Offset(edge, 0)))
          .dx;
      final double fraction = x - x.floorToDouble();
      expect(fraction, inInclusiveRange(0.1, 0.9));
      final List<Offset> column = <Offset>[];
      final List<Offset> inside = <Offset>[];
      for (double y = glyph.top + 1.5; y < glyph.bottom - 1.5; y += 1) {
        column.add(leaf.localToGlobal(Offset(edge, y)));
        inside.add(leaf.localToGlobal(Offset(edge - 3, y)));
      }
      final List<Color> pixels = await _pixelsAt(tester, boundaryKey, <Offset>[
        ...column,
        ...inside,
      ]);
      for (int i = 0; i < column.length; i++) {
        final Color at = pixels[i];
        final Color ink = pixels[column.length + i];
        expect(
          _within1(at, ink),
          isTrue,
          reason: 'row $i: ${_hex(at)} where the glyph draws ${_hex(ink)}',
        );
      }
      await gesture.up();
      // Mutation that fails this test: anti-aliased clips (the glyph is drawn
      // twice at partial coverage in the edge column).
    });

    for (final TextDirection direction in TextDirection.values) {
      testWidgets('a fully selected italic match draws its overhang in the '
          'selected colour (${direction.name})', (WidgetTester tester) async {
        final GlobalKey boundaryKey = GlobalKey();
        final MarkdownController controller = MarkdownController();
        addTearDown(controller.dispose);
        const String data = '*needle*';
        await _pumpSelectable(
          tester,
          data,
          controller,
          theme: m3Dark,
          page: page,
          selection: _m3DarkSelection,
          boundaryKey: boundaryKey,
          direction: direction,
          // Room right of the view, where the overhang of a right-to-left
          // paragraph's last glyph is drawn.
          inset: const EdgeInsets.only(right: 40),
        );
        await _highlight(tester, controller, 'needle');
        final RenderMarkdownParagraph leaf = fastLeaf(tester, 'needle');
        final Rect last = leaf.textRangeRect(5, 6)!;
        if (direction == TextDirection.rtl) {
          // The last glyph ends at the paragraph's right edge, so its
          // overhang lies outside the paragraph's box.
          expect(last.right, closeTo(leaf.size.width, 0.5));
        } else {
          expect(last.right, lessThan(leaf.size.width - 20));
        }
        final TestGesture gesture = await _pressAndDrag(
          tester,
          leaf.localToGlobal(last.centerRight + const Offset(-1, 0)),
          leaf.localToGlobal(leaf.textRangeRect(0, 1)!.centerLeft),
        );
        expect(leaf.selectedRanges(), <(int, int)>[(0, 6)]);
        // The slanted glyph reaches past its box at the top of the line:
        // the pixel at its box's right edge, half a pixel in from the top.
        final Offset overhang = leaf.localToGlobal(
          Offset(last.right + 0.5, last.top + 0.5),
        );
        final List<Color> pixels = await _pixelsAt(
          tester,
          boundaryKey,
          <Offset>[overhang],
        );
        expect(
          _within1(pixels.single, _black),
          isTrue,
          reason: 'overhang ${_hex(pixels.single)}',
        );
        await gesture.up();
        // Mutations that fail this test: clipping the variant to the
        // selected pieces' tight boxes (both directions); intersecting the
        // clips with the paragraph's bounds (right to left, where the
        // overhang lies outside the box).
      });
    }

    testWidgets('a tab in a selected code span draws the selected colour on '
        'the glyphs after it', (WidgetTester tester) async {
      final GlobalKey boundaryKey = GlobalKey();
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      // A lighter selection, under which the chip's match turns black.
      final Color selection = _m3Dark.primary.withValues(alpha: 0.6);
      const String data = 'x `a\tneedle`';
      await _pumpSelectable(
        tester,
        data,
        controller,
        theme: m3Dark,
        page: page,
        selection: selection,
        boundaryKey: boundaryKey,
      );
      await _highlight(tester, controller, 'needle');
      final RenderMarkdownParagraph leaf = fastLeaf(tester, 'needle');
      expect(leaf.tables.hasCodeTabs, isTrue);
      final int s = leaf.leafText.indexOf('needle');
      final Color fill = Color.alphaBlend(
        m3Dark.findMatchColor,
        m3Dark.effectiveInlineCodeBackground,
      );
      _expectFlips(fill, page, selection);
      final TestGesture gesture = await _pressAndDrag(
        tester,
        _glyphStart(leaf, s),
        _glyphStart(leaf, s + 5) + const Offset(10, 0),
      );
      expect(leaf.selectedRanges(), <(int, int)>[(s, s + 6)]);
      expect(leaf.debugFindVariantLayouts, 1);
      final List<Color> pixels = await _pixelsAt(tester, boundaryKey, <Offset>[
        for (int o = s; o < s + 6; o++) _glyphCentre(leaf, o),
      ]);
      for (int i = 0; i < 6; i++) {
        expect(
          _within1(pixels[i], _black),
          isTrue,
          reason: 'glyph $i: ${_hex(pixels[i])}',
        );
      }
      await gesture.up();
      // Mutation that fails this test: building the variant from the content
      // span instead of the spaced span the leaf paints (the variant's boxes
      // after the tab differ from the leaf's and the debug check fails).
    });

    testWidgets('only a change of selection colour turns the selected colours '
        'on the next frame with no new highlight', (WidgetTester tester) async {
      final GlobalKey boundaryKey = GlobalKey();
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      const String data = 'x needle y';
      // Under the first colour the match keeps white; under the second it
      // turns black.
      final Color first = _m3Dark.primaryContainer.withValues(alpha: 0.4);
      expect(
        markdownTextOnFill(
          fill: m3Dark.findMatchColor,
          surface: Color.alphaBlend(first, page),
        ),
        _white,
      );
      _expectFlips(m3Dark.findMatchColor, page, _m3DarkSelection);
      Future<void> pump(Color selection) => _pumpSelectable(
        tester,
        data,
        controller,
        theme: m3Dark,
        page: page,
        selection: selection,
        boundaryKey: boundaryKey,
      );
      await pump(first);
      await _highlight(tester, controller, 'needle');
      final RenderMarkdownParagraph leaf = fastLeaf(tester, 'needle');
      final int s = leaf.leafText.indexOf('needle');
      final TestGesture gesture = await _pressAndDrag(
        tester,
        _glyphStart(leaf, s),
        _glyphStart(leaf, s + 5) + const Offset(10, 0),
      );
      await gesture.up();
      await tester.pump();
      expect(leaf.selectedRanges(), <(int, int)>[(s, s + 6)]);
      List<Color> pixels = await _pixelsAt(tester, boundaryKey, <Offset>[
        _glyphCentre(leaf, s),
      ]);
      expect(_within1(pixels.single, _white), isTrue);
      final int applications = controller.debugHighlightApplications;

      await pump(_m3DarkSelection);
      expect(leaf.selectionColor, _m3DarkSelection);
      pixels = await _pixelsAt(tester, boundaryKey, <Offset>[
        for (int o = s; o < s + 6; o++) _glyphCentre(leaf, o),
      ]);
      for (int i = 0; i < 6; i++) {
        expect(leaf.debugFindTextColorAt(s + i), _black, reason: 'text $i');
        expect(_within1(pixels[i], _black), isTrue, reason: 'glyph $i');
      }
      expect(controller.debugHighlightApplications, applications);
      // Mutation that fails this test: keying the flip memo without the
      // selection colour (the match stays white under the second colour).
    });

    testWidgets('the variant is released and its painter disposed when the '
        'selection clears, the highlight is applied again, the selection '
        'colour changes, a paint selects no flip piece and the leaf goes', (
      WidgetTester tester,
    ) async {
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      const String data = 'x needle y';
      Future<void> pump() => _pumpSelectable(
        tester,
        data,
        controller,
        theme: m3Dark,
        page: page,
        selection: _m3DarkSelection,
      );
      await pump();
      await _highlight(tester, controller, 'needle');
      final RenderMarkdownParagraph leaf = fastLeaf(tester, 'needle');
      final int s = leaf.leafText.indexOf('needle');
      _expectFlips(m3Dark.findMatchColor, page, _m3DarkSelection);
      final List<MarkdownMirroredText> variants = <MarkdownMirroredText>[];

      /// Selects across the match and returns the variant it lays out.
      Future<void> selectAcross() async {
        // Past the double-click interval, so the press starts a new drag.
        await tester.pump(const Duration(seconds: 1));
        final TestGesture gesture = await _pressAndDrag(
          tester,
          _glyphStart(leaf, s + 1),
          _glyphStart(leaf, s + 4),
        );
        await gesture.up();
        await tester.pump();
        expect(leaf.selectedRanges(), <(int, int)>[(s + 1, s + 4)]);
        expect(leaf.debugHasFindVariant, isTrue);
        variants.add(leaf.debugFindVariant!);
      }

      void expectReleased(String after) {
        expect(leaf.debugHasFindVariant, isFalse, reason: after);
        expect(variants.last.debugDisposed, isTrue, reason: after);
      }

      // Clearing the selection.
      await selectAcross();
      await tester.tapAt(
        leaf.localToGlobal(Offset(1, leaf.size.height + 40)),
        kind: PointerDeviceKind.mouse,
      );
      await tester.pump();
      expectReleased('a cleared selection');

      // Applying the highlight again.
      await selectAcross();
      // No current match: every range takes the match fill, which flips.
      leaf.setHighlightRanges(
        <(int, int)>[(s, s + 6)],
        1,
        MarkdownFindPaint(
          match: m3Dark.findMatchColor,
          current: m3Dark.currentFindMatchColor,
          surface: page,
        ),
      );
      expectReleased('a new highlight');
      await tester.pump();

      // A new selection colour.
      await selectAcross();
      leaf.selectionColor = _m3Dark.primary.withValues(alpha: 0.41);
      expectReleased('a new selection colour');
      leaf.selectionColor = _m3DarkSelection;
      await tester.pump();

      // A paint with no selected flip piece: the selection moves off the
      // match.
      await selectAcross();
      final TestGesture gesture = await _pressAndDrag(
        tester,
        _glyphStart(leaf, 0),
        _glyphStart(leaf, 1),
      );
      await gesture.up();
      await tester.pump();
      expect(leaf.selectedRanges(), <(int, int)>[(0, 1)]);
      expectReleased('a paint with no selected flip piece');

      // Unmounting.
      await selectAcross();
      await tester.pumpWidget(const SizedBox());
      expect(variants.last.debugDisposed, isTrue, reason: 'an unmount');
      for (final MarkdownMirroredText variant in variants) {
        expect(variant.debugDisposed, isTrue);
      }
      // Mutation that fails this test: dropping the variant without
      // releaseMirror() (the seam keeps its mirror painter and the dropped
      // variant's painter is not disposed).
    });
  });

  group('matched text under a selection on a rich paragraph', () {
    final MarkdownThemeData m3Dark = MarkdownThemeData.fromColorScheme(_m3Dark);
    final Color page = _m3Dark.surface;

    /// The rich leaf of [text], which the case needs to be one.
    MarkdownTextLeaf richLeaf(WidgetTester tester, String text) {
      final MarkdownTextLeaf leaf = _leafHolding(tester, text);
      expect(leaf.leafBox, isA<RenderParagraph>());
      return leaf;
    }

    /// Expects the glyphs of [leaf] from [start] to [end] to draw [want] at
    /// their centres, read from the leaf and from the pixels.
    Future<void> expectGlyphs(
      WidgetTester tester,
      GlobalKey boundaryKey,
      MarkdownTextLeaf leaf,
      int start,
      int end,
      Color Function(int offset) want,
    ) async {
      final List<Color> pixels = await _pixelsAt(tester, boundaryKey, <Offset>[
        for (int o = start; o < end; o++) _glyphCentre(leaf, o),
      ]);
      for (int o = start; o < end; o++) {
        expect(leaf.debugFindTextColorAt(o), want(o), reason: 'text at $o');
        final Color pixel = pixels[o - start];
        expect(
          _within1(pixel, want(o)),
          isTrue,
          reason: 'glyph $o: ${_hex(pixel)} where ${_hex(want(o))}',
        );
      }
    }

    testWidgets('the space of a selected match paints the find fill over the '
        'selection over the surface', (WidgetTester tester) async {
      final GlobalKey boundaryKey = GlobalKey();
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      await _pumpSelectable(
        tester,
        'a b ![p](a.png)',
        controller,
        theme: m3Dark,
        page: page,
        selection: _m3DarkSelection,
        boundaryKey: boundaryKey,
      );
      await _highlight(tester, controller, 'a b');
      final MarkdownTextLeaf leaf = richLeaf(tester, 'a b');
      final int s = leaf.leafText.indexOf('a b');
      _expectFlips(m3Dark.findMatchColor, page, _m3DarkSelection);
      final TestGesture gesture = await _pressAndDrag(
        tester,
        _glyphStart(leaf, s),
        _glyphStart(leaf, s + 3),
      );
      expect(leaf.selectedRanges(), <(int, int)>[(s, s + 3)]);
      final List<Color> pixels = await _pixelsAt(tester, boundaryKey, <Offset>[
        _glyphCentre(leaf, s + 1),
        _glyphCentre(leaf, s),
      ]);
      final Color want = Color.alphaBlend(
        m3Dark.findMatchColor,
        Color.alphaBlend(_m3DarkSelection, page),
      );
      expect(
        _within1(pixels.first, want),
        isTrue,
        reason: '${_hex(pixels.first)} where ${_hex(want)}',
      );
      expect(
        _within1(pixels.last, _black),
        isTrue,
        reason: 'glyph ${_hex(pixels.last)}',
      );
      await gesture.up();
      // Mutation that fails this test: drawing the paragraph's text with no
      // find passes (the selected glyph keeps the white of the surface).
    });

    testWidgets('the region\'s edges are hard: every pixel of the column at '
        'a fractional edge draws once', (WidgetTester tester) async {
      final GlobalKey boundaryKey = GlobalKey();
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      await _pumpSelectable(
        tester,
        'needlexxxxxxx ![p](a.png)',
        controller,
        theme: m3Dark,
        page: page,
        selection: _m3DarkSelection,
        boundaryKey: boundaryKey,
        inset: const EdgeInsets.only(left: 0.9, top: 0.3),
      );
      await _highlight(tester, controller, 'needle');
      final MarkdownTextLeaf leaf = richLeaf(tester, 'needle');
      final TestGesture gesture = await _pressAndDrag(
        tester,
        _glyphStart(leaf, 0),
        _glyphStart(leaf, 3),
      );
      expect(leaf.selectedRanges(), <(int, int)>[(0, 3)]);
      final List<Rect> region = leaf.debugFindRegion!;
      expect(region, isNotEmpty);
      // The region's right edge lies inside the glyph after the match.
      final double edge = region.map((Rect r) => r.right).reduce(math.max);
      final Rect after = leaf.textRangeRect(6, 7)!;
      final Rect next = leaf.textRangeRect(7, 8)!;
      final Rect glyph = edge < after.right ? after : next;
      expect(edge, greaterThan(glyph.left + 2));
      expect(edge, lessThan(glyph.right - 2));
      final RenderRepaintBoundary boundary =
          boundaryKey.currentContext!.findRenderObject()!
              as RenderRepaintBoundary;
      final double x = boundary
          .globalToLocal(leaf.leafBox.localToGlobal(Offset(edge, 0)))
          .dx;
      final double fraction = x - x.floorToDouble();
      expect(fraction, inInclusiveRange(0.1, 0.9));
      final List<Offset> column = <Offset>[];
      final List<Offset> inside = <Offset>[];
      for (double y = glyph.top + 1.5; y < glyph.bottom - 1.5; y += 1) {
        column.add(leaf.leafBox.localToGlobal(Offset(edge, y)));
        inside.add(leaf.leafBox.localToGlobal(Offset(edge - 3, y)));
      }
      final List<Color> pixels = await _pixelsAt(tester, boundaryKey, <Offset>[
        ...column,
        ...inside,
      ]);
      for (int i = 0; i < column.length; i++) {
        final Color at = pixels[i];
        final Color ink = pixels[column.length + i];
        expect(
          _within1(at, ink),
          isTrue,
          reason: 'row $i: ${_hex(at)} where the glyph draws ${_hex(ink)}',
        );
      }
      await gesture.up();
      // Mutation that fails this test: anti-aliased clips (the glyph is drawn
      // twice at partial coverage in the edge column).
    });

    // The second input writes an engine code unit before the match. The
    // drag to its end and the click are left out there: they select the
    // image, which this paragraph draws at its start, and the click keeps
    // that selection, with or without find.
    for (final (String, bool) dragCase in const <(String, bool)>[
      ('see ![p](a.png) needle', true),
      ('שלום ![p](a.png) needle', false),
    ]) {
      final String data = dragCase.$1;
      testWidgets('a drag to the middle of a match after an inline image draws '
          'the selected part black and the rest white${dragCase.$2 ? ', and '
                    'extending and clearing the selection follow' : ''} '
          '($data)', (WidgetTester tester) async {
        final GlobalKey boundaryKey = GlobalKey();
        final MarkdownController controller = MarkdownController();
        addTearDown(controller.dispose);
        await _pumpSelectable(
          tester,
          data,
          controller,
          theme: m3Dark,
          page: page,
          selection: _m3DarkSelection,
          boundaryKey: boundaryKey,
        );
        await _highlight(tester, controller, 'needle');
        final MarkdownTextLeaf leaf = richLeaf(tester, 'needle');
        final int s = leaf.leafText.indexOf('needle');
        _expectFlips(m3Dark.findMatchColor, page, _m3DarkSelection);
        if (data.startsWith('ש')) {
          // The engine writes a code unit of its own before the match, so
          // its content and layout offsets differ.
          final String painted = _paintedSpanOf(leaf)
              .toPlainText(includeSemanticsLabels: false);
          expect(painted.indexOf('needle'), greaterThan(s));
        }

        final TestGesture gesture = await _pressAndDrag(
          tester,
          _glyphStart(leaf, s),
          _glyphStart(leaf, s + 3),
        );
        expect(leaf.selectedRanges(), <(int, int)>[(s, s + 3)]);
        await expectGlyphs(
          tester,
          boundaryKey,
          leaf,
          s,
          s + 6,
          (int o) => o < s + 3 ? _black : _white,
        );
        if (!dragCase.$2) {
          await gesture.up();
          return;
        }

        await gesture.moveTo(_glyphStart(leaf, s + 5) + const Offset(14, 0));
        await tester.pump();
        expect(leaf.selectedRanges(), <(int, int)>[(s, s + 6)]);
        await expectGlyphs(
          tester,
          boundaryKey,
          leaf,
          s,
          s + 6,
          (int o) => _black,
        );
        await gesture.up();
        await tester.pump();

        // A click away from the text clears the selection.
        await tester.tapAt(
          leaf.leafBox.localToGlobal(Offset(1, leaf.leafBox.size.height + 40)),
          kind: PointerDeviceKind.mouse,
        );
        await tester.pump();
        expect(leaf.selectedRanges(), isEmpty);
        await expectGlyphs(
          tester,
          boundaryKey,
          leaf,
          s,
          s + 6,
          (int o) => _white,
        );
        expect(leaf.debugHasFindVariant, isFalse);
        // Mutations that fail this test: treating the paragraph's fragment
        // offsets as fragment-local when the delegate composes the selected
        // range (the selection after the image lands past the match);
        // returning layout offsets from selectedRanges() (the Hebrew case:
        // the selection lands one code unit early).
      });
    }

    testWidgets('a selected match inside a superscript beside an inline image '
        'draws in the selected colour up to the tops of its raised glyphs, '
        'and its region follows the raised boxes', (WidgetTester tester) async {
      final GlobalKey boundaryKey = GlobalKey();
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      await _pumpSelectable(
        tester,
        'x <sup>needle</sup> y ![p](a.png)',
        controller,
        theme: m3Dark,
        page: page,
        selection: _m3DarkSelection,
        boundaryKey: boundaryKey,
      );
      await _highlight(tester, controller, 'needle');
      final MarkdownTextLeaf leaf = richLeaf(tester, 'needle');
      final int s = leaf.leafText.indexOf('needle');
      _expectFlips(m3Dark.findMatchColor, page, _m3DarkSelection);
      expect(debugParagraphTables(leaf.leafBox)!.shiftedRuns, isNotEmpty);
      // The paragraph's glyph boxes before and after the raise. The
      // paragraph holds no inserted code unit, so content and layout offsets
      // agree.
      expect(
        _paintedSpanOf(leaf).toPlainText(includeSemanticsLabels: false),
        startsWith(leaf.leafText),
      );
      Rect unraised(int o) => ((leaf.leafBox as dynamic).rawBoxesForSelection(
        TextSelection(baseOffset: o, extentOffset: o + 1),
      ) as List<ui.TextBox>).single.toRect();
      final double raise = unraised(s).top - leaf.textRangeRect(s, s + 1)!.top;
      expect(raise, greaterThan(2));

      final TestGesture gesture = await _pressAndDrag(
        tester,
        _glyphStart(leaf, s),
        _glyphStart(leaf, s + 3),
      );
      expect(leaf.selectedRanges(), <(int, int)>[(s, s + 3)]);

      // The region is cut by the raised boxes of the selected glyphs and
      // holds the raised unselected ones.
      final List<Rect> region = leaf.debugFindRegion!;
      expect(region, isNotEmpty);
      for (int o = s; o < s + 6; o++) {
        final Rect glyph = leaf.textRangeRect(o, o + 1)!;
        if (o < s + 3) {
          for (final Rect r in region) {
            final Rect overlap = r.intersect(glyph);
            expect(
              overlap.width > 0.01 && overlap.height > 0.01,
              isFalse,
              reason: 'the region $r overlaps the raised selected glyph $o',
            );
          }
        } else {
          expect(
            region.any((Rect r) => r.contains(glyph.topCenter)) &&
                region.any((Rect r) => r.contains(glyph.center)),
            isTrue,
            reason: 'the region holds the raised glyph $o',
          );
        }
      }

      // Each glyph's colour across the band its raise lifts it through,
      // which the glyph drawn without the raise leaves empty.
      final List<Offset> tops = <Offset>[
        for (int o = s; o < s + 6; o++)
          leaf.leafBox.localToGlobal(
            leaf.textRangeRect(o, o + 1)!.topCenter +
                Offset(0, math.min(raise, unraised(o).height) / 2),
          ),
      ];
      final List<Color> pixels = await _pixelsAt(tester, boundaryKey, tops);
      for (int i = 0; i < 6; i++) {
        final Color want = i < 3 ? _black : _white;
        expect(leaf.debugFindTextColorAt(s + i), want, reason: 'text at $i');
        expect(
          _within1(pixels[i], want),
          isTrue,
          reason:
              'top of raised glyph $i: ${_hex(pixels[i])} where '
              '${_hex(want)}',
        );
      }
      await gesture.up();
      // Mutation that fails this test: placing the find canvas inside the
      // shifted-run canvas instead of around it (the raised pass draws the
      // selected text without the raise, so the tops of `nee` take the
      // fill's colour).
    });

    testWidgets('Select All while the paragraph\'s layout is dirty draws the '
        'match in the selected colour once the held Select All runs', (
      WidgetTester tester,
    ) async {
      final GlobalKey boundaryKey = GlobalKey();
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      await _pumpSelectable(
        tester,
        'see ![p](a.png) needle',
        controller,
        theme: m3Dark,
        page: page,
        selection: _m3DarkSelection,
        boundaryKey: boundaryKey,
      );
      await _highlight(tester, controller, 'needle');
      final MarkdownTextLeaf leaf = richLeaf(tester, 'needle');
      final RenderParagraph paragraph = leaf.leafBox as RenderParagraph;
      final int s = leaf.leafText.indexOf('needle');
      _expectFlips(m3Dark.findMatchColor, page, _m3DarkSelection);

      // The paragraph's own selection delegate takes the Select All while
      // its layout is dirty, so it holds it until after layout.
      paragraph.markNeedsLayout();
      expect(paragraph.debugNeedsLayout, isTrue);
      (paragraph.registrar! as SelectionHandler).dispatchSelectionEvent(
        const SelectAllSelectionEvent(),
      );
      expect(paragraph.selections, isEmpty, reason: 'the Select All is held');
      await tester.pump();
      await tester.pump();
      expect(paragraph.selections, isNotEmpty, reason: 'the Select All ran');
      expect(leaf.selectedRanges(), <(int, int)>[(0, leaf.leafText.length)]);
      await expectGlyphs(
        tester,
        boundaryKey,
        leaf,
        s,
        s + 6,
        (int o) => _black,
      );
      // Mutation that fails this test: reading the selection from a hook on
      // the delegate's dispatchSelectionEvent instead of at paint (the held
      // Select All runs outside a dispatched event, so the match stays
      // white).
    });

    testWidgets('a drag in the frame of a current-match advance paints the '
        'new parts under the new selection', (WidgetTester tester) async {
      final GlobalKey boundaryKey = GlobalKey();
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      await _pumpSelectable(
        tester,
        'x needle needle y ![p](a.png)',
        controller,
        theme: m3Dark,
        page: page,
        selection: _m3DarkSelection,
        boundaryKey: boundaryKey,
      );
      final List<MarkdownTextMatch> found = controller.find('needle');
      expect(found, hasLength(2));
      controller.setHighlights(found, current: found.first);
      await tester.pump();
      await tester.pump();
      final MarkdownTextLeaf leaf = richLeaf(tester, 'needle needle');
      final int s = leaf.leafText.indexOf('needle');
      _expectFlips(m3Dark.findMatchColor, page, _m3DarkSelection);
      expect(
        markdownTextOnFill(fill: m3Dark.currentFindMatchColor, surface: page),
        _black,
      );

      final TestGesture gesture = await _pressAndDrag(
        tester,
        _glyphStart(leaf, s),
        _glyphStart(leaf, s + 3),
      );
      expect(leaf.selectedRanges(), <(int, int)>[(s, s + 3)]);
      expect(leaf.debugHasFindVariant, isFalse);
      // One frame: a drag event that keeps the selection, and the current
      // match moving to the second.
      await gesture.moveTo(_glyphStart(leaf, s + 3) + const Offset(2, 0));
      controller.setHighlights(found, current: found.last);
      await tester.pump();
      await tester.pump();
      expect(leaf.selectedRanges(), <(int, int)>[(s, s + 3)]);
      final List<Color> pixels = await _pixelsAt(tester, boundaryKey, <Offset>[
        for (int o = s; o < s + 13; o++) _glyphCentre(leaf, o),
      ]);
      for (int i = 0; i < 13; i++) {
        if (i == 6) {
          continue;
        }
        final Color want = i < 3 || i > 6 ? _black : _white;
        expect(leaf.debugFindTextColorAt(s + i), want, reason: 'text at $i');
        expect(
          _within1(pixels[i], want),
          isTrue,
          reason: 'glyph $i: ${_hex(pixels[i])} where ${_hex(want)}',
        );
      }
      await gesture.up();
      // Mutation that fails this test: reading the highlight the paragraph
      // held at the first selected paint instead of the one it holds at this
      // paint (`nee` keeps the white of the current fill).
    });

    testWidgets('the variant is released and its painter disposed when the '
        'selection clears, the highlight is applied again, the selection '
        'colour changes, the paragraph lays out again, a paint selects no flip '
        'piece, the text drops the highlight and the paragraph goes', (
      WidgetTester tester,
    ) async {
      late MarkdownTextLeaf leaf;
      late RenderParagraph paragraph;
      late int s;

      /// Mounts the view with a highlight of the match.
      Future<void> mount() async {
        final MarkdownController controller = MarkdownController();
        addTearDown(controller.dispose);
        await _pumpSelectable(
          tester,
          'x needle y ![p](a.png)',
          controller,
          theme: m3Dark,
          page: page,
          selection: _m3DarkSelection,
        );
        await _highlight(tester, controller, 'needle');
        leaf = richLeaf(tester, 'needle');
        paragraph = leaf.leafBox as RenderParagraph;
        s = leaf.leafText.indexOf('needle');
      }

      await mount();
      _expectFlips(m3Dark.findMatchColor, page, _m3DarkSelection);
      final List<MarkdownMirroredText> variants = <MarkdownMirroredText>[];

      /// Clears the selection with a click away from the text.
      Future<void> clickAway() async {
        await tester.tapAt(
          paragraph.localToGlobal(Offset(1, paragraph.size.height + 40)),
          kind: PointerDeviceKind.mouse,
        );
        await tester.pump();
      }

      /// Selects across the match from no selection, as a press inside a
      /// selection keeps it, and records the variant it lays out.
      Future<void> selectAcross() async {
        await clickAway();
        // Past the double-click interval, so the press starts a new drag.
        await tester.pump(const Duration(seconds: 1));
        final TestGesture gesture = await _pressAndDrag(
          tester,
          _glyphStart(leaf, s + 1),
          _glyphStart(leaf, s + 4),
        );
        await gesture.up();
        await tester.pump();
        expect(leaf.selectedRanges(), <(int, int)>[(s + 1, s + 4)]);
        expect(leaf.debugHasFindVariant, isTrue);
        variants.add(leaf.debugFindVariant!);
      }

      void expectReleased(String after) {
        expect(leaf.debugHasFindVariant, isFalse, reason: after);
        expect(variants.last.debugDisposed, isTrue, reason: after);
      }

      // Clearing the selection.
      await selectAcross();
      await clickAway();
      expectReleased('a cleared selection');

      // Applying the highlight again.
      await selectAcross();
      leaf.setHighlightRanges(
        <(int, int)>[(s, s + 6)],
        1,
        MarkdownFindPaint(
          match: m3Dark.findMatchColor,
          current: m3Dark.currentFindMatchColor,
          surface: page,
        ),
      );
      expectReleased('a new highlight');
      await tester.pump();

      // A new selection colour.
      await selectAcross();
      paragraph.selectionColor = _m3Dark.primary.withValues(alpha: 0.41);
      expectReleased('a new selection colour');
      paragraph.selectionColor = _m3DarkSelection;
      await tester.pump();

      // A relayout, with no paint between it and the check.
      await selectAcross();
      final TextAlign align = paragraph.textAlign;
      paragraph.textAlign = TextAlign.center;
      expectReleased('a relayout');
      paragraph.textAlign = align;
      await tester.pump();

      // A paint with no selected flip piece: the selection moves off the
      // match.
      await selectAcross();
      await clickAway();
      await tester.pump(const Duration(seconds: 1));
      final TestGesture gesture = await _pressAndDrag(
        tester,
        _glyphStart(leaf, 0),
        _glyphStart(leaf, 1),
      );
      await gesture.up();
      await tester.pump();
      expect(leaf.selectedRanges(), <(int, int)>[(0, 1)]);
      expectReleased('a paint with no selected flip piece');

      // Unmounting.
      await selectAcross();
      await tester.pumpWidget(const SizedBox());
      expect(variants.last.debugDisposed, isTrue, reason: 'an unmount');

      // Text that drops the highlight: the span the paragraph paints, given
      // back as its text, which asks for no layout and no paint. The
      // controller's report is held back, so nothing applies the highlight
      // again.
      await mount();
      await selectAcross();
      leaf.onHighlightDropped = null;
      paragraph.text = paragraph.text;
      expect(leaf.hasHighlight, isFalse);
      expectReleased('text that drops the highlight');
      for (final MarkdownMirroredText variant in variants) {
        expect(variant.debugDisposed, isTrue);
      }
      // Mutations that fail this test: skipping releaseMirror() on the path
      // where new text drops the highlight (the variant stays held);
      // skipping it when the paragraph's text layout changes (the variant
      // stays held until the next paint).
    });

    testWidgets('in right-to-left text the selected colours follow the '
        'logical ranges of a backward drag over half an Arabic and half a '
        'Latin match', (WidgetTester tester) async {
      final GlobalKey boundaryKey = GlobalKey();
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      const String arabic = 'بالعالم';
      await _pumpSelectable(
        tester,
        'مرحبا $arabic needle نص ![p](a.png)',
        controller,
        theme: m3Dark,
        page: page,
        selection: _m3DarkSelection,
        boundaryKey: boundaryKey,
        direction: TextDirection.rtl,
      );
      await _highlight(tester, controller, RegExp('$arabic|needle'));
      final MarkdownTextLeaf leaf = richLeaf(tester, 'needle');
      expect(
        (leaf.leafBox as RenderParagraph).textDirection,
        TextDirection.rtl,
      );
      final int a = leaf.leafText.indexOf(arabic);
      final int s = leaf.leafText.indexOf('needle');
      _expectFlips(m3Dark.findMatchColor, page, _m3DarkSelection);
      final Color unselected = Color.alphaBlend(m3Dark.findMatchColor, page);
      final Color selected = Color.alphaBlend(
        m3Dark.findMatchColor,
        Color.alphaBlend(_m3DarkSelection, page),
      );

      /// Expects every glyph of both matches to take the rule's colour over
      /// the selection where [range] selects it and over the page elsewhere,
      /// each at least 4.5:1 against its fill.
      void expectLogical((int, int) range) {
        for (final int start in <int>[a, s]) {
          final int end = start == a ? a + arabic.length : s + 6;
          for (int o = start; o < end; o++) {
            final bool inside = o >= range.$1 && o < range.$2;
            final Color fill = inside ? selected : unselected;
            final Color text = leaf.debugFindTextColorAt(o)!;
            expect(text, inside ? _black : _white, reason: 'text at $o');
            expect(
              _contrast(text, fill),
              greaterThanOrEqualTo(4.5),
              reason: 'contrast at $o',
            );
          }
        }
      }

      // Backward over the second half of the Latin match: pressed after its
      // last glyph, dragged to the start of its fourth.
      TestGesture gesture = await _pressAndDrag(
        tester,
        leaf.leafBox.localToGlobal(
          leaf.textRangeRect(s + 5, s + 6)!.centerRight - const Offset(1, 0),
        ),
        _glyphStart(leaf, s + 3),
      );
      expect(leaf.selectedRanges(), <(int, int)>[(s + 3, s + 6)]);
      expect(leaf.debugFindVariantLayouts, greaterThan(0));
      expectLogical((s + 3, s + 6));
      await expectGlyphs(
        tester,
        boundaryKey,
        leaf,
        s,
        s + 6,
        (int o) => o < s + 3 ? _white : _black,
      );
      await gesture.up();
      await tester.pump(const Duration(seconds: 1));

      // Backward over the second half of the Arabic match: pressed at its
      // logical end, its leftmost edge, and dragged right into it.
      final Rect last = leaf.textRangeRect(a + arabic.length - 1, a + 7)!;
      gesture = await _pressAndDrag(
        tester,
        leaf.leafBox.localToGlobal(last.centerLeft + const Offset(1, 0)),
        leaf.leafBox.localToGlobal(
          leaf.textRangeRect(a + 3, a + 4)!.centerLeft + const Offset(1, 0),
        ),
      );
      final List<(int, int)> ranges = leaf.selectedRanges();
      expect(ranges, hasLength(1));
      expect(ranges.single.$2, a + arabic.length);
      expect(ranges.single.$1, inExclusiveRange(a, a + arabic.length - 1));
      expectLogical(ranges.single);
      await gesture.up();
      // Mutation that fails this test: not normalising a backward selection
      // (the selected range is empty and both halves stay white).
    });

    testWidgets('in a right-to-left paragraph whose two inline images take '
        'permuted slots, the variant lays out with the painted placeholder '
        'sizes', (WidgetTester tester) async {
      final GlobalKey boundaryKey = GlobalKey();
      final MarkdownController controller = MarkdownController();
      addTearDown(controller.dispose);
      await _pumpSelectable(
        tester,
        'مرجع ![p](a.png) مرجع needle مرجع ![a longer alt](b.png) مرجع',
        controller,
        theme: m3Dark,
        page: page,
        selection: _m3DarkSelection,
        boundaryKey: boundaryKey,
        direction: TextDirection.rtl,
      );
      await _highlight(tester, controller, 'needle');
      final MarkdownTextLeaf leaf = richLeaf(tester, 'needle');
      final RenderParagraph paragraph = leaf.leafBox as RenderParagraph;
      final List<int>? sigma = debugRtlPlaceholderSlots(paragraph).permutation;
      expect(sigma, isNotNull);
      expect(sigma, isNot(<int>[for (int i = 0; i < sigma!.length; i++) i]));
      final int s = leaf.leafText.indexOf('needle');
      _expectFlips(m3Dark.findMatchColor, page, _m3DarkSelection);
      final TestGesture gesture = await _pressAndDrag(
        tester,
        _glyphStart(leaf, s),
        _glyphStart(leaf, s + 3),
      );
      expect(leaf.selectedRanges(), <(int, int)>[(s, s + 3)]);
      // The debug check of the variant's boxes ran when it was laid out.
      expect(leaf.debugFindVariantLayouts, 1);
      await expectGlyphs(
        tester,
        boundaryKey,
        leaf,
        s,
        s + 6,
        (int o) => o < s + 3 ? _black : _white,
      );
      await gesture.up();
      // Mutation that fails this test: laying the variant out with the
      // logical placeholder sizes instead of the painted ones (the debug
      // check of the variant's boxes fails, and its glyphs draw away from
      // the paragraph's).
    });

    group('semantics', () {
      /// A description of every semantics node below the root: its label,
      /// value, whether it is a link, and its rectangle.
      List<String> describe(WidgetTester tester) {
        final List<String> out = <String>[];
        bool visit(SemanticsNode node) {
          final SemanticsData data = node.getSemanticsData();
          out.add(
            '${data.label}|${data.value}|link: ${data.flagsCollection.isLink}'
            '|${node.rect}|${node.transform}',
          );
          node.visitChildren(visit);
          return true;
        }

        tester
            .renderObject(find.byType(MaterialApp))
            .owner!
            .semanticsOwner!
            .rootSemanticsNode!
            .visitChildren(visit);
        return out;
      }

      /// How many link nodes are labelled with the linked match.
      int needleLinks(WidgetTester tester) => describe(tester)
          .where(
            (String node) =>
                node.startsWith('needle|') && node.contains('|link: true|'),
          )
          .length;

      for (final (String, String, bool, bool) semanticsCase
          in const <(String, String, bool, bool)>[
            (
              'a live link and a footnote reference',
              '[needle](https://example.com) see[^1]\n\n[^1]: note',
              true,
              true,
            ),
            ('a live link', '[needle](https://example.com) see', true, true),
            ('an inline image', 'needle ![p](a.png) see', false, false),
          ]) {
        testWidgets('a selection across a match keeps the semantics of '
            '${semanticsCase.$1}', (WidgetTester tester) async {
          final SemanticsHandle handle = tester.ensureSemantics();
          final MarkdownController controller = MarkdownController();
          addTearDown(controller.dispose);
          await _pumpSelectable(
            tester,
            semanticsCase.$2,
            controller,
            theme: m3Dark,
            page: page,
            selection: _m3DarkSelection,
            liveLinks: semanticsCase.$3,
          );
          final MarkdownTextLeaf leaf = richLeaf(tester, 'needle');
          // Which semantics path the paragraph takes.
          expect(
            shouldAssembleInlineSemantics(debugParagraphTables(leaf.leafBox)!),
            semanticsCase.$4,
          );
          final int s = leaf.leafText.indexOf('needle');
          final int end = leaf.leafText.indexOf('see') + 2;

          Future<List<String>> selectAndDescribe() async {
            await tester.pump(const Duration(seconds: 1));
            final TestGesture gesture = await _pressAndDrag(
              tester,
              _glyphStart(leaf, s + 1),
              _glyphStart(leaf, end),
            );
            await gesture.up();
            await tester.pump();
            expect(leaf.selectedRanges(), <(int, int)>[(s + 1, end)]);
            return describe(tester);
          }

          final List<String> without = await selectAndDescribe();
          await _highlight(tester, controller, 'needle');
          _expectFlips(m3Dark.findMatchColor, page, _m3DarkSelection);
          final List<String> withFind = await selectAndDescribe();
          expect(leaf.debugHasFindVariant, isTrue);
          expect(withFind, without);
          if (semanticsCase.$3) {
            expect(needleLinks(tester), 1);
          }
          handle.dispose();
          // Mutation that fails this test: splitting the paragraph's spans
          // at the selection's ends.
        });
      }
    });
  });
}
