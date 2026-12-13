// Unordered list markers are painted shapes: a disc at the top level, a
// circle one list deep and a square at every deeper level, every ancestor
// list counted, sized and placed from the marker text's ascent, on the widget
// path and on the streaming canvas alike.
//
// Each test names the mutation that fails it.
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart' show HitTestEntry, HitTestResult;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart'
    show ContainerLayer, PaintingContext, RenderRepaintBoundary;
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine/markdown_engine.dart'
    show ListItemNode, ListNode;
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show MarkdownParagraphLeaf;
import 'package:markdown_engine_flutter/src/list_bullet.dart';
import 'package:markdown_engine_flutter/src/row_repaint.dart'
    show MarkdownItemRow, MarkdownRowPadding;
import 'package:markdown_engine_flutter/src/streaming_canvas.dart'
    show MarkdownStreamingCanvasLeaf, RenderMarkdownStreamingCanvas;

const IncrementalMarkdownParser _parser = IncrementalMarkdownParser();

const Color _lightBackground = Color(0xFFFFFFFF);
const Color _darkBackground = Color(0xFF0D1117);

// Ahem's ascent is 0.8 em and its descent 0.2 em. With an even split of the
// leading, a centre a third of the ascent above the baseline sits
// `(0.8 / 6 - 0.2 / 2) em` below the middle of the line, about 1.6 pixels at
// 48 pixels; the default test font's 0.75 and 0.25 em put the two points
// together, so tests of where the centre sits use Ahem.
const double _ahemAscentEm = 0.8;

final MarkdownThemeData _ahemTheme = const MarkdownThemeData.light().copyWith(
  fontFamily: 'Ahem',
  fontSize: 48,
);

String _list(int n) =>
    <String>[for (int i = 0; i < n; i++) '- Item $i text'].join('\n');

String _nested(int levels) =>
    <String>[for (int i = 0; i < levels; i++) '${'  ' * i}- level $i']
        .join('\n');

Future<Uint8List> _pixels(WidgetTester tester, GlobalKey key) async {
  final RenderRepaintBoundary boundary =
      key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  final ByteData? bytes = await tester.runAsync<ByteData?>(() async {
    final ui.Image image = await boundary.toImage(pixelRatio: 2);
    final ByteData? data = await image.toByteData();
    image.dispose();
    return data;
  });
  return bytes!.buffer.asUint8List();
}

Widget _host(
  MarkdownDocument doc, {
  MarkdownThemeData? theme,
  GlobalKey? boundary,
  Color background = _lightBackground,
  MarkdownRenderOptions renderOptions = const MarkdownRenderOptions(
    virtualizeContainerItems: false,
  ),
}) => MaterialApp(
  home: Scaffold(
    body: Align(
      alignment: Alignment.topLeft,
      child: RepaintBoundary(
        key: boundary,
        child: ColoredBox(
          color: background,
          child: SizedBox(
            width: 800,
            height: 600,
            child: MarkdownView.document(
              document: doc,
              theme: theme,
              cacheExtent: 100000,
              renderOptions: renderOptions,
            ),
          ),
        ),
      ),
    ),
  ),
);

List<RenderMarkdownListBullet> _bullets(WidgetTester tester) => tester
    .renderObjectList<RenderMarkdownListBullet>(find.byType(MarkdownListBullet))
    .toList();

List<MarkdownBulletShape> _shapes(WidgetTester tester) => <MarkdownBulletShape>[
  for (final RenderMarkdownListBullet b in _bullets(tester)) b.debugShape,
];

/// The global centre of [bullet]'s shape.
Offset _centre(RenderMarkdownListBullet bullet) => bullet.localToGlobal(
  Offset(bullet.size.width / 2, bullet.geometry.centreDy),
);

/// The colour of the device pixel under [global] in an image of [boundary]
/// taken at a pixel ratio of 2.
Color _pixelAt(Uint8List rgba, GlobalKey boundary, Offset global) {
  final RenderBox box =
      boundary.currentContext!.findRenderObject()! as RenderBox;
  final Offset local = global - box.localToGlobal(Offset.zero);
  final int width = (box.size.width * 2).round();
  final int x = (local.dx * 2).floor();
  final int y = (local.dy * 2).floor();
  final int i = (y * width + x) * 4;
  return Color.fromARGB(rgba[i + 3], rgba[i], rgba[i + 1], rgba[i + 2]);
}

/// The ink bounds, in logical pixels relative to [bullet]'s top left, of the
/// pixels inside [bullet]'s box that differ from [background].
Rect _inkBounds(
  Uint8List rgba,
  GlobalKey boundary,
  RenderMarkdownListBullet bullet,
  Color background,
) {
  final RenderBox box =
      boundary.currentContext!.findRenderObject()! as RenderBox;
  final int width = (box.size.width * 2).round();
  final Offset topLeft =
      bullet.localToGlobal(Offset.zero) - box.localToGlobal(Offset.zero);
  final int x0 = (topLeft.dx * 2).floor();
  final int y0 = (topLeft.dy * 2).floor();
  final int x1 = ((topLeft.dx + bullet.size.width) * 2).ceil();
  final int y1 = ((topLeft.dy + bullet.size.height) * 2).ceil();
  final int br = (background.r * 255).round();
  final int bg = (background.g * 255).round();
  final int bb = (background.b * 255).round();
  int minX = 1 << 30, minY = 1 << 30, maxX = -1, maxY = -1;
  for (int y = y0; y < y1; y++) {
    for (int x = x0; x < x1; x++) {
      final int i = (y * width + x) * 4;
      final int d = math.max(
        (rgba[i] - br).abs(),
        math.max((rgba[i + 1] - bg).abs(), (rgba[i + 2] - bb).abs()),
      );
      if (d > 8) {
        minX = math.min(minX, x);
        maxX = math.max(maxX, x);
        minY = math.min(minY, y);
        maxY = math.max(maxY, y);
      }
    }
  }
  expect(maxX, greaterThanOrEqualTo(0), reason: 'the bullet painted nothing');
  return Rect.fromLTRB(
    minX / 2 - topLeft.dx,
    minY / 2 - topLeft.dy,
    (maxX + 1) / 2 - topLeft.dx,
    (maxY + 1) / 2 - topLeft.dy,
  );
}

void _expectColour(Color actual, Color expected, String why) {
  for (final (double a, double e) in <(double, double)>[
    (actual.r, expected.r),
    (actual.g, expected.g),
    (actual.b, expected.b),
  ]) {
    expect((a * 255 - e * 255).abs(), lessThanOrEqualTo(2.0), reason: why);
  }
}

double _luminance(Color c) {
  double channel(double v) =>
      v <= 0.04045 ? v / 12.92 : math.pow((v + 0.055) / 1.055, 2.4).toDouble();
  return 0.2126 * channel(c.r) + 0.7152 * channel(c.g) + 0.0722 * channel(c.b);
}

double _contrast(Color a, Color b) {
  final double la = _luminance(a);
  final double lb = _luminance(b);
  return (math.max(la, lb) + 0.05) / (math.min(la, lb) + 0.05);
}

void main() {
  // Mutation: restore `depth % 3` in bulletShapeForDepth, so depth 3 is a
  // disc again.
  testWidgets('13 levels of bullets draw a disc, a circle, then a square at '
      'every deeper level', (WidgetTester tester) async {
    await tester.pumpWidget(_host(const MarkdownEngine().parse(_nested(13))));
    expect(_shapes(tester), <MarkdownBulletShape>[
      MarkdownBulletShape.disc,
      MarkdownBulletShape.circle,
      for (int i = 2; i < 13; i++) MarkdownBulletShape.square,
    ]);
  });

  // Mutations: drop the `+ 1` a list gives its items' context; reset the
  // list depth in a block quote's context; drop the `+ 1` of
  // `_footnoteNoteContext`; build the footnote section's context without
  // `_footnoteNoteContext`; add a list level to a definition's context.
  testWidgets('an ordered parent, a quote in between, a footnote definition '
      'and the footnote section count as list levels, and a definition does '
      'not', (WidgetTester tester) async {
    Future<List<MarkdownBulletShape>> shapesOf(MarkdownDocument doc) async {
      await tester.pumpWidget(_host(doc));
      return _shapes(tester);
    }

    const MarkdownEngine engine = MarkdownEngine();
    expect(
      await shapesOf(engine.parse('1. one\n   - inner\n')),
      <MarkdownBulletShape>[MarkdownBulletShape.circle],
    );
    expect(
      await shapesOf(engine.parse('- outer\n\n  > - inner\n')),
      <MarkdownBulletShape>[
        MarkdownBulletShape.disc,
        MarkdownBulletShape.circle,
      ],
    );

    final MarkdownDocument notes = engine.parse('Text[^1]\n\n[^1]: - item\n');
    final FootnoteSectionNode section =
        notes.blocks.last as FootnoteSectionNode;
    expect(section.definitions.single.children.single, isA<ListNode>());
    expect(await shapesOf(notes), <MarkdownBulletShape>[
      MarkdownBulletShape.circle,
    ]);
    final MarkdownDocument definitionOnly = MarkdownDocument(
      source: notes.source,
      blocks: <MarkdownBlockNode>[section.definitions.single],
    );
    expect(await shapesOf(definitionOnly), <MarkdownBulletShape>[
      MarkdownBulletShape.circle,
    ]);

    final MarkdownDocument definitions = engine.parse('Term\n: - item\n');
    expect(definitions.blocks.single, isA<DefinitionListNode>());
    expect(await shapesOf(definitions), <MarkdownBulletShape>[
      MarkdownBulletShape.disc,
    ]);
  });

  // Mutation: give a virtualized list's row plan the shape of the depth
  // below (`bulletShapeForDepth(renderContext.listDepth + 1)` in
  // `MarkdownListRowPlan.of`), so a long top-level list draws circles.
  testWidgets('a top-level list long enough to build its items as rows draws '
      'discs, and a list nested in one of those rows draws circles', (
    WidgetTester tester,
  ) async {
    final String source = <String>[
      for (int i = 0; i < 20; i++) ...<String>[
        '- Item $i text',
        if (i == 3) '  - nested',
      ],
    ].join('\n');
    final MarkdownDocument doc = const MarkdownEngine().parse(source);
    await tester.pumpWidget(
      _host(doc, renderOptions: const MarkdownRenderOptions()),
    );
    expect(
      MarkdownRenderOptions.virtualizedListMinItems,
      lessThanOrEqualTo(20),
    );
    // Each item is its own sliver row: a row padding keyed by the item's id.
    final ListNode list = doc.blocks.single as ListNode;
    expect(list.items, hasLength(20));
    for (final ListItemNode item in list.items) {
      expect(
        tester.widget(find.byKey(ValueKey<String>(item.blockId))),
        isA<MarkdownRowPadding>(),
      );
    }
    expect(_shapes(tester), <MarkdownBulletShape>[
      for (int i = 0; i < 4; i++) MarkdownBulletShape.disc,
      MarkdownBulletShape.circle,
      for (int i = 4; i < 20; i++) MarkdownBulletShape.disc,
    ]);
  });

  // Mutations: fill the circle in paintMarkdownBullet; paint the square
  // black.
  testWidgets('disc and square centres take the marker colour, the circle '
      'centre the background, and the square contrasts above 3:1, in light '
      'and dark', (WidgetTester tester) async {
    for (final (MarkdownThemeData base, Color background)
        in <(MarkdownThemeData, Color)>[
          (const MarkdownThemeData.light(), _lightBackground),
          (const MarkdownThemeData.dark(), _darkBackground),
        ]) {
      final MarkdownThemeData theme = base.copyWith(fontSize: 32);
      final GlobalKey boundary = GlobalKey();
      await tester.pumpWidget(
        _host(
          const MarkdownEngine().parse(_nested(3)),
          theme: theme,
          boundary: boundary,
          background: background,
        ),
      );
      final Uint8List rgba = await _pixels(tester, boundary);
      final List<RenderMarkdownListBullet> bullets = _bullets(tester);
      expect(bullets, hasLength(3));
      final String why = background == _lightBackground ? 'light' : 'dark';
      _expectColour(
        _pixelAt(rgba, boundary, _centre(bullets[0])),
        theme.muted,
        'disc, $why',
      );
      _expectColour(
        _pixelAt(rgba, boundary, _centre(bullets[1])),
        background,
        'circle, $why',
      );
      final Color square = _pixelAt(rgba, boundary, _centre(bullets[2]));
      _expectColour(square, theme.muted, 'square, $why');
      expect(_contrast(square, background), greaterThan(3.0), reason: why);
    }
  });

  // Mutation: paint the marker as a glyph (a `TextPainter` laying out
  // U+2022, U+25E6 or U+25AA in the marker style) instead of the shape.
  testWidgets('each shape inks a box of BulletGeometry.extent centred at '
      'centreDy in the marker column', (WidgetTester tester) async {
    final MarkdownThemeData theme = const MarkdownThemeData.light().copyWith(
      fontSize: 32,
    );
    final GlobalKey boundary = GlobalKey();
    await tester.pumpWidget(
      _host(
        const MarkdownEngine().parse(_nested(3)),
        theme: theme,
        boundary: boundary,
      ),
    );
    final Uint8List rgba = await _pixels(tester, boundary);
    final List<RenderMarkdownListBullet> bullets = _bullets(tester);
    expect(bullets, hasLength(3));
    for (final RenderMarkdownListBullet bullet in bullets) {
      final BulletGeometry g = bullet.geometry;
      final String why = '${bullet.debugShape}';
      final Rect ink = _inkBounds(rgba, boundary, bullet, _lightBackground);
      expect(ink.width, closeTo(g.extent, 1.0), reason: why);
      expect(ink.height, closeTo(g.extent, 1.0), reason: why);
      expect(ink.center.dy, closeTo(g.centreDy, 0.5), reason: why);
      expect(ink.center.dx, closeTo(bullet.size.width / 2, 0.5), reason: why);
    }
  });

  // Mutations: give the circle a fixed stroke (`circle ? 1.0 : 0.0` in
  // `BulletGeometry.of`); stroke the circle on its outer edge (radius
  // `extent / 2`); fill the disc as a stroked ring.
  testWidgets('a circle is stroked one pixel per 16 pixels of scaled font '
      'size inside its extent, and a disc and a square are filled', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(textScaler: TextScaler.linear(2)),
        child: _host(
          const MarkdownEngine().parse(_nested(3)),
          theme: const MarkdownThemeData.light().copyWith(fontSize: 32),
        ),
      ),
    );
    final List<RenderMarkdownListBullet> bullets = _bullets(tester);
    expect(
      bullets.map((RenderMarkdownListBullet b) => b.debugShape),
      <MarkdownBulletShape>[
        MarkdownBulletShape.disc,
        MarkdownBulletShape.circle,
        MarkdownBulletShape.square,
      ],
    );
    const double stroke = 32 * 2 / 16;
    final List<_Recorded> recorded = <_Recorded>[
      for (final RenderMarkdownListBullet bullet in bullets)
        _record(bullet).single,
    ];

    final BulletGeometry disc = bullets[0].geometry;
    expect(disc.stroke, 0.0);
    expect(recorded[0].isCircle, isTrue);
    expect(recorded[0].style, PaintingStyle.fill);
    expect(recorded[0].size, closeTo(disc.extent / 2, 1e-9));

    final BulletGeometry circle = bullets[1].geometry;
    expect(circle.stroke, closeTo(stroke, 1e-9));
    expect(recorded[1].isCircle, isTrue);
    expect(recorded[1].style, PaintingStyle.stroke);
    expect(recorded[1].strokeWidth, closeTo(stroke, 1e-9));
    expect(recorded[1].size, closeTo((circle.extent - stroke) / 2, 1e-9));

    final BulletGeometry square = bullets[2].geometry;
    expect(square.stroke, 0.0);
    expect(recorded[2].isCircle, isFalse);
    expect(recorded[2].style, PaintingStyle.fill);
    expect(recorded[2].size, closeTo(square.extent, 1e-9));
  });

  // Mutations: keep `listDepth % 3` in the canvas's list layout; keep
  // `bulletCenterY = lineHeightPx * 0.5` there; drop the shape from
  // `BulletGeometry.of`'s single-entry cache, so the canvas, which asks with
  // one style at every depth, strokes a depth-1 circle with a disc's stroke
  // of 0.
  testWidgets('the streaming canvas draws the shape and centre the widget '
      'path draws at depths 0 to 3', (WidgetTester tester) async {
    // A document of one single-item list is drawn by widgets, so a paragraph
    // leads it.
    final String source = 'Intro\n\n${_nested(4)}';
    await tester.pumpWidget(
      _host(const MarkdownEngine().parse(source), theme: _ahemTheme),
    );
    final List<MarkdownBulletShape> widgetShapes = _shapes(tester);
    final List<RenderMarkdownListBullet> bullets = _bullets(tester);
    final List<RenderBox> rows = tester
        .renderObjectList<RenderBox>(find.byType(MarkdownItemRow))
        .toList();
    expect(rows, hasLength(4));
    final List<double> widgetCentres = <double>[
      for (int i = 0; i < 4; i++)
        _centre(bullets[i]).dy - rows[i].localToGlobal(Offset.zero).dy,
    ];
    final List<BulletGeometry> widgetGeometries = <BulletGeometry>[
      for (final RenderMarkdownListBullet bullet in bullets) bullet.geometry,
    ];
    expect(widgetShapes, <MarkdownBulletShape>[
      MarkdownBulletShape.disc,
      MarkdownBulletShape.circle,
      MarkdownBulletShape.square,
      MarkdownBulletShape.square,
    ]);

    final StreamingMarkdownController stream = StreamingMarkdownController();
    addTearDown(stream.dispose);
    stream.append(source);
    stream.finish();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 800,
            height: 600,
            child: MarkdownView.streaming(
              controller: stream,
              theme: _ahemTheme,
              padding: EdgeInsets.zero,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    final RenderMarkdownStreamingCanvas canvas = tester
        .renderObject<RenderMarkdownStreamingCanvas>(
          find.byType(MarkdownStreamingCanvasLeaf),
        );
    final List<
      ({MarkdownBulletShape? shape, double centre, BulletGeometry? geometry})
    >
    items =
        <
          ({
            MarkdownBulletShape? shape,
            double centre,
            BulletGeometry? geometry,
          })
        >[
          for (final item in canvas.debugListItemBaselines)
            (
              shape: item.bulletShape,
              centre: item.bulletCenterY,
              geometry: item.bulletGeometry,
            ),
        ];
    expect(items, hasLength(4));
    for (int i = 0; i < 4; i++) {
      expect(items[i].shape, widgetShapes[i], reason: 'depth $i');
      expect(
        items[i].centre,
        closeTo(widgetCentres[i], 0.5),
        reason: 'depth $i',
      );
      final BulletGeometry geometry = items[i].geometry!;
      expect(
        geometry.extent,
        closeTo(widgetGeometries[i].extent, 1e-9),
        reason: 'depth $i',
      );
      expect(geometry.stroke, widgetGeometries[i].stroke, reason: 'depth $i');
      expect(
        geometry.stroke,
        i == 1 ? _ahemTheme.fontSize / 16 : 0.0,
        reason: 'depth $i',
      );
    }
  });

  // Mutation: centre the shape in the marker box's line
  // (`centreDy = height / 2`) instead of a third of the ascent above the
  // baseline.
  testWidgets('the bullet centre is a third of the ascent above the first '
      'baseline, at text scales 1 and 2', (WidgetTester tester) async {
    for (final double scale in <double>[1, 2]) {
      await tester.pumpWidget(
        MediaQuery(
          data: MediaQueryData(textScaler: TextScaler.linear(scale)),
          child: _host(
            const MarkdownEngine().parse('- Item text\n'),
            theme: _ahemTheme,
          ),
        ),
      );
      final RenderBox text = tester.renderObject<RenderBox>(
        find.byType(MarkdownParagraphLeaf),
      );
      final double baseline =
          text.localToGlobal(Offset.zero).dy +
          text.getDryBaseline(text.constraints, TextBaseline.alphabetic)!;
      final double ascent = _ahemTheme.fontSize * scale * _ahemAscentEm;
      expect(
        _centre(_bullets(tester).single).dy,
        closeTo(baseline - ascent / 3, 0.01),
        reason: 'scale $scale',
      );
    }
  });

  // Mutation: build the marker as a text leaf (a `FastMarkdownText` of the
  // glyph) instead of a `MarkdownListBullet`.
  testWidgets('a 71-item list lays out 71 text leaves and one bullet render '
      'object per item', (WidgetTester tester) async {
    await tester.pumpWidget(_host(const MarkdownEngine().parse(_list(71))));
    expect(find.byType(MarkdownParagraphLeaf), findsNWidgets(71));
    expect(find.byType(MarkdownListBullet), findsNWidgets(71));
  });

  // Mutation: mark the bullet for layout whenever it is configured, equal
  // geometry included.
  testWidgets('a key in a list item lays out no bullet and keeps every '
      'bullet render object', (WidgetTester tester) async {
    final String src = _list(20);
    IncrementalParseResult r = _parser.parseIncremental(src);
    await tester.pumpWidget(_host(r.document));
    final List<RenderObject> before = tester
        .renderObjectList(find.byType(MarkdownListBullet))
        .toList();
    for (int k = 0; k < 30; k++) {
      final int at = r.document.source.indexOf('Item 7') + 'Item 7'.length;
      final int layouts = RenderMarkdownListBullet.debugLayoutCount;
      r = _parser.parseIncremental(
        '${r.document.source.substring(0, at)}x'
        '${r.document.source.substring(at)}',
        previousResult: r,
        editStartOffset: at,
        editOldEndOffset: at,
        editNewEndOffset: at + 1,
      );
      await tester.pumpWidget(_host(r.document));
      expect(RenderMarkdownListBullet.debugLayoutCount, layouts);
    }
    expect(
      tester.renderObjectList(find.byType(MarkdownListBullet)).toList(),
      before,
    );
  });

  // Mutation: keep the first colour in RenderMarkdownListBullet.configure,
  // so a theme toggle leaves the light marker colour on screen.
  testWidgets('a theme toggle repaints the bullets in the new marker colour', (
    WidgetTester tester,
  ) async {
    final MarkdownDocument doc = const MarkdownEngine().parse(_list(10));
    final GlobalKey boundary = GlobalKey();
    final MarkdownThemeData light = const MarkdownThemeData.light().copyWith(
      fontSize: 32,
    );
    final MarkdownThemeData dark = const MarkdownThemeData.dark().copyWith(
      fontSize: 32,
    );
    await tester.pumpWidget(_host(doc, theme: light, boundary: boundary));
    _expectColour(
      _pixelAt(
        await _pixels(tester, boundary),
        boundary,
        _centre(_bullets(tester)[3]),
      ),
      light.muted,
      'light',
    );
    await tester.pumpWidget(
      _host(doc, theme: dark, boundary: boundary, background: _darkBackground),
    );
    final Uint8List rgba = await _pixels(tester, boundary);
    final List<RenderMarkdownListBullet> bullets = _bullets(tester);
    expect(bullets, hasLength(10));
    for (final RenderMarkdownListBullet bullet in bullets) {
      _expectColour(
        _pixelAt(rgba, boundary, _centre(bullet)),
        dark.muted,
        'dark',
      );
    }
  });

  // Mutation: give the bullet a semantics label (add a
  // `describeSemanticsConfiguration` naming the shape).
  testWidgets('a bullet adds no semantics node and no selectable text', (
    WidgetTester tester,
  ) async {
    final SemanticsHandle semantics = tester.ensureSemantics();
    await tester.pumpWidget(
      _host(const MarkdownEngine().parse('- one\n- two\n- three\n')),
    );
    expect(
      find.bySemanticsLabel(RegExp('[•◦▪]|disc|circle|square')),
      findsNothing,
    );
    expect(find.bySemanticsLabel(RegExp('one')), findsWidgets);
    final Offset centre = tester.getCenter(
      find.byType(MarkdownListBullet).first,
    );
    final HitTestResult hit = tester.hitTestOnBinding(centre);
    expect(
      hit.path.any((HitTestEntry e) => e.target is RenderMarkdownListBullet),
      isTrue,
    );
    semantics.dispose();
  });
}

/// One shape a bullet drew: a circle's radius or a square's side as `size`.
typedef _Recorded = ({
  bool isCircle,
  double size,
  PaintingStyle style,
  double strokeWidth,
});

/// The shapes [bullet] draws when painted at the origin.
List<_Recorded> _record(RenderMarkdownListBullet bullet) {
  final _RecordingCanvas canvas = _RecordingCanvas();
  bullet.paint(_RecordingContext(canvas), Offset.zero);
  return canvas.shapes;
}

final class _RecordingCanvas implements Canvas {
  final List<_Recorded> shapes = <_Recorded>[];

  @override
  void drawCircle(Offset c, double radius, Paint paint) => shapes.add((
    isCircle: true,
    size: radius,
    style: paint.style,
    strokeWidth: paint.strokeWidth,
  ));

  @override
  void drawRect(Rect rect, Paint paint) {
    expect(rect.width, rect.height);
    shapes.add((
      isCircle: false,
      size: rect.width,
      style: paint.style,
      strokeWidth: paint.strokeWidth,
    ));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

final class _RecordingContext extends PaintingContext {
  _RecordingContext(this.recording)
    : super(ContainerLayer(), const Rect.fromLTWH(0, 0, 400, 400));

  final _RecordingCanvas recording;

  @override
  Canvas get canvas => recording;
}
