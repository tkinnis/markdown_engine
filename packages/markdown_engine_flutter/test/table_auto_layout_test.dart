// The automatic table layout column function: max-content widths when the
// columns fit, min-content widths at or below the sum of the minimums, and
// one shared interpolation between, with spanning cells distributing their
// excess over the columns they cover and the sum never above the available
// width in floating point.

import 'dart:async' show Completer;
import 'dart:convert' show base64Encode;
import 'dart:io' show zlib;
import 'dart:math' as math;
import 'dart:typed_data' show ByteData, BytesBuilder, Uint8List;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show SynchronousFuture;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine/markdown_engine.dart'
    show TableCellNode, TableNode, TextNode;
// ignore: implementation_imports
import 'package:markdown_engine/src/ast.dart'
    show createFrozenTableCellNode, forEachActiveTableCell, tableColumnCount;
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/design_values.dart'
    show bodyRunFontWeight, tableHeaderFontWeight;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show MarkdownRenderEnvironment, RenderHorizontalOverflowBox;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/image_sizing.dart'
    show MarkdownPercentSizedImage, RenderPercentSizedImage;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/inline_renderer.dart'
    show buildMarkdownImageWidget;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/streaming_canvas.dart'
    show
        MarkdownStreamingCanvasLeaf,
        MarkdownStreamingCanvasPayload,
        RenderMarkdownStreamingCanvas;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/table_auto_layout.dart';
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/table_span_layout.dart'
    show MarkdownTable, RenderMarkdownTable;

/// Recording canvas capturing straight line segments and per-line paragraph
/// metrics from direct streaming-canvas painting.
final class _TablePaintRecorder implements Canvas {
  final List<({Offset p1, Offset p2})> lines = <({Offset p1, Offset p2})>[];
  final List<({Offset offset, List<({double left, double width})> lines})>
  paragraphs = <({Offset offset, List<({double left, double width})> lines})>[];

  @override
  void drawLine(Offset p1, Offset p2, Paint paint) {
    lines.add((p1: p1, p2: p2));
  }

  @override
  void drawParagraph(ui.Paragraph paragraph, Offset offset) {
    final List<({double left, double width})> metrics =
        <({double left, double width})>[
          for (final ui.LineMetrics line in paragraph.computeLineMetrics())
            (left: line.left, width: line.width),
        ];
    paragraphs.add((offset: offset, lines: metrics));
  }

  @override
  Rect getLocalClipBounds() => const Rect.fromLTWH(0.0, 0.0, 2000.0, 2000.0);

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

Future<RenderMarkdownStreamingCanvas> _pumpStreamingCanvasTable(
  WidgetTester tester, {
  required ValueNotifier<MarkdownStreamingCanvasPayload> payload,
  required double width,
  required MarkdownThemeData theme,
  TextDirection textDirection = TextDirection.ltr,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Directionality(
        textDirection: textDirection,
        child: Scaffold(
          body: SingleChildScrollView(
            child: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: width,
                child: Builder(
                  builder: (BuildContext context) {
                    return MarkdownStreamingCanvasLeaf(
                      listenable: payload,
                      ambientTheme: theme,
                      environment: MarkdownRenderEnvironment.resolve(context),
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  expect(tester.takeException(), isNull);
  return tester.renderObject<RenderMarkdownStreamingCanvas>(
    find.byType(MarkdownStreamingCanvasLeaf),
  );
}

/// A 1 by 1 PNG as a data URL.
const String _png =
    'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADU'
    'lEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==';

final Map<(int, int), Uint8List> _pngCache = <(int, int), Uint8List>{};

Uint8List _makePngBytes(int width, int height) {
  final (int, int) key = (width, height);
  final Uint8List? cached = _pngCache[key];
  if (cached != null) {
    return cached;
  }
  final int stride = 1 + ((width + 7) >> 3);
  final Uint8List raw = Uint8List(height * stride);
  final List<int> compressed = zlib.encode(raw);

  int crc32(List<int> type, List<int> data) {
    int crc = 0xFFFFFFFF;
    for (final int byte in type) {
      crc ^= byte;
      for (int k = 0; k < 8; k++) {
        crc = (crc & 1) != 0 ? (crc >>> 1) ^ 0xEDB88320 : (crc >>> 1);
      }
    }
    for (final int byte in data) {
      crc ^= byte;
      for (int k = 0; k < 8; k++) {
        crc = (crc & 1) != 0 ? (crc >>> 1) ^ 0xEDB88320 : (crc >>> 1);
      }
    }
    return (crc ^ 0xFFFFFFFF) & 0xFFFFFFFF;
  }

  void writeUint32(BytesBuilder out, int value) {
    out.add(<int>[
      (value >> 24) & 0xFF,
      (value >> 16) & 0xFF,
      (value >> 8) & 0xFF,
      value & 0xFF,
    ]);
  }

  void writeChunk(BytesBuilder out, String typeName, List<int> data) {
    final List<int> type = typeName.codeUnits;
    writeUint32(out, data.length);
    out.add(type);
    out.add(data);
    writeUint32(out, crc32(type, data));
  }

  final BytesBuilder out = BytesBuilder(copy: false);
  out.add(const <int>[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
  final ByteData ihdr = ByteData(13)
    ..setUint32(0, width)
    ..setUint32(4, height)
    ..setUint8(8, 1)
    ..setUint8(9, 0)
    ..setUint8(10, 0)
    ..setUint8(11, 0)
    ..setUint8(12, 0);
  writeChunk(out, 'IHDR', ihdr.buffer.asUint8List());
  writeChunk(out, 'IDAT', compressed);
  writeChunk(out, 'IEND', const <int>[]);
  final Uint8List bytes = out.toBytes();
  _pngCache[key] = bytes;
  return bytes;
}

String _makePngDataUri(int width, int height) =>
    'data:image/png;base64,${base64Encode(_makePngBytes(width, height))}';

void _clearImageCache() {
  imageCache
    ..clear()
    ..clearLiveImages();
}

final class _ControlledTableImageProvider
    extends ImageProvider<_ControlledTableImageProvider> {
  const _ControlledTableImageProvider(this.completer);

  final OneFrameImageStreamCompleter completer;

  @override
  Future<_ControlledTableImageProvider> obtainKey(
    ImageConfiguration configuration,
  ) => SynchronousFuture<_ControlledTableImageProvider>(this);

  @override
  ImageStreamCompleter loadImage(
    _ControlledTableImageProvider key,
    ImageDecoderCallback decode,
  ) => completer;
}

/// The min-content and max-content widths of the box the engine draws for
/// [node], read once its image is decoded.
Future<({double min, double max})> _engineImageWidths(
  WidgetTester tester,
  ImageNode node,
) async {
  late Widget drawn;
  await tester.pumpWidget(
    MaterialApp(
      home: Builder(
        builder: (BuildContext context) {
          drawn = buildMarkdownImageWidget(
            context: context,
            node: node,
            theme: MarkdownTheme.of(context),
            delegates: const MarkdownBuilderDelegates(),
            urlPolicy: const MarkdownUrlPolicy.strict(
              allowSafeImageDataUrls: true,
            ),
            remoteImagesApproved: false,
          );
          return Align(alignment: Alignment.topLeft, child: drawn);
        },
      ),
    ),
  );
  final Element image = find.byType(Image).evaluate().single;
  await tester.runAsync(
    () => precacheImage((image.widget as Image).image, image),
  );
  await tester.pump();
  final RenderBox box = tester.renderObject<RenderBox>(find.byWidget(drawn));
  return (
    min: box.getMinIntrinsicWidth(double.infinity),
    max: box.getMaxIntrinsicWidth(double.infinity),
  );
}

/// The column widths of a table with one image per column, each cell's
/// min-content and max-content widths being the image's plus the cell
/// padding, under the default table metrics.
List<double> _imageColumns(
  List<({double min, double max})> images,
  double available,
) {
  const MarkdownTableMetrics metrics = MarkdownTableMetrics();
  final double padding = 2 * metrics.cellPaddingHorizontal;
  final List<double> mins = <double>[
    for (final ({double min, double max}) image in images)
      math.max(metrics.minColumnWidth, image.min + padding),
  ];
  return resolveAutoTableColumnWidths(
    columnMin: mins,
    columnMax: <double>[
      for (int c = 0; c < images.length; c++)
        math.max(mins[c], images[c].max + padding),
    ],
    spanning: const <SpanningCell>[],
    available: available,
  );
}

double _sum(List<double> widths) {
  double total = 0.0;
  for (final double w in widths) {
    total += w;
  }
  return total;
}

Future<void> _pumpTableView(
  WidgetTester tester,
  String markdown, {
  required double width,
  TextDirection textDirection = TextDirection.ltr,
  MarkdownOptions options = const MarkdownOptions(
    resolveHtml: true,
    urlPolicy: MarkdownUrlPolicy.strict(allowSafeImageDataUrls: true),
  ),
  MarkdownThemeData theme = const MarkdownThemeData.light(),
  MarkdownBuilderDelegates delegates = const MarkdownBuilderDelegates(),
}) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = Size(math.max(1200.0, width + 100.0), 2400.0);
  addTearDown(tester.view.reset);

  await tester.pumpWidget(
    MaterialApp(
      home: Directionality(
        textDirection: textDirection,
        child: Scaffold(
          body: SingleChildScrollView(
            child: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: width,
                child: MarkdownView(
                  markdown,
                  options: options,
                  theme: theme,
                  delegates: delegates,
                  scrollable: false,
                  selectable: false,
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

Future<void> _precacheMountedImages(WidgetTester tester) async {
  final List<(ImageProvider, BuildContext)> images =
      <(ImageProvider, BuildContext)>[
        for (final Element element in find.byType(Image).evaluate())
          ((element.widget as Image).image, element),
      ];
  if (images.isEmpty) {
    return;
  }
  await tester.runAsync(() async {
    for (final (ImageProvider provider, BuildContext context) in images) {
      await precacheImage(
        provider,
        context,
        onError: (Object _, StackTrace? _) {},
      );
    }
  });
  await tester.pump();
}

void main() {
  // Mutation: cap every column at 420 -> the second column is 420, not 700.
  test('columns that fit take their max-content widths', () {
    final List<double> widths = resolveAutoTableColumnWidths(
      columnMin: const <double>[50, 80],
      columnMax: const <double>[150, 700],
      spanning: const <SpanningCell>[],
      available: 900,
    );
    expect(widths, <double>[150, 700]);
  });

  // Mutations: subtract the same amount from every column's max (an equal
  // deflate) -> the first two columns leave min + t * (max - min); scale
  // every max by available / sum of maxes -> the same. Mutation: the last
  // column takes min + t * (max - min) like the others, not what remains of
  // the available width -> it differs from the available width less the
  // others.
  test('columns between the minimum and maximum sums share one t', () {
    const List<double> mins = <double>[50, 80, 40];
    const List<double> maxes = <double>[300, 600, 200];
    const double available = 600;
    final List<double> widths = resolveAutoTableColumnWidths(
      columnMin: mins,
      columnMax: maxes,
      spanning: const <SpanningCell>[],
      available: available,
    );
    const double minTotal = 50.0 + 80 + 40;
    const double maxTotal = 300.0 + 600 + 200;
    const double t = (available - minTotal) / (maxTotal - minTotal);
    for (int c = 0; c < mins.length - 1; c++) {
      expect(
        widths[c],
        closeTo(mins[c] + t * (maxes[c] - mins[c]), 1e-6),
        reason: 'column $c',
      );
    }
    expect(widths.last, available - (widths[0] + widths[1]));
    expect(widths.last, closeTo(40 + t * 160, 1e-6));
    expect(_sum(widths), lessThanOrEqualTo(available));
  });

  // Mutation: no floor raise before the distributions -> column 0 takes
  // 100 + (1/3) * (50 - 100), below its minimum, at an available width of
  // 250, and its maximum stays 50 at an infinite one.
  test('a column maximum below its minimum is raised to it', () {
    List<double> resolve(double available) => resolveAutoTableColumnWidths(
      columnMin: const <double>[100, 100],
      columnMax: const <double>[50, 300],
      spanning: const <SpanningCell>[],
      available: available,
    );
    expect(resolve(250), <double>[100, 150]);
    expect(resolve(double.infinity), <double>[100, 300]);
  });

  test('columns whose minimums reach the available width take them', () {
    final List<double> widths = resolveAutoTableColumnWidths(
      columnMin: const <double>[50, 80, 40],
      columnMax: const <double>[300, 600, 200],
      spanning: const <SpanningCell>[],
      available: 100,
    );
    expect(widths, <double>[50, 80, 40]);
    expect(
      resolveAutoTableColumnWidths(
        columnMin: const <double>[50, 80, 40],
        columnMax: const <double>[300, 600, 200],
        spanning: const <SpanningCell>[],
        available: 170,
      ),
      <double>[50, 80, 40],
    );
  });

  group('spanning cells', () {
    // An available width of 0 reads the resolved minimums, an infinite one
    // the resolved maximums.
    List<double> bounds(
      List<double> mins,
      List<double> maxes,
      List<SpanningCell> spanning, {
      required bool max,
    }) => resolveAutoTableColumnWidths(
      columnMin: mins,
      columnMax: maxes,
      spanning: spanning,
      available: max ? double.infinity : 0,
    );

    test('a span over anchored columns shares its excess equally', () {
      const List<double> mins = <double>[40, 60, 30];
      const List<double> maxes = <double>[100, 120, 50];
      const List<SpanningCell> spanning = <SpanningCell>[
        SpanningCell(
          firstColumn: 0,
          columnCount: 2,
          minContentWidth: 200,
          maxContentWidth: 400,
          anchoredColumns: <bool>[true, true],
        ),
      ];
      expect(bounds(mins, maxes, spanning, max: false), <double>[90, 110, 30]);
      expect(bounds(mins, maxes, spanning, max: true), <double>[190, 210, 50]);
    });

    test('a span with some unanchored columns gives them its excess', () {
      // Column 1 holds no single-column cell: its floor (20) is its min and
      // its max.
      const List<double> mins = <double>[40, 20, 30];
      const List<double> maxes = <double>[100, 20, 50];
      const List<SpanningCell> spanning = <SpanningCell>[
        SpanningCell(
          firstColumn: 0,
          columnCount: 2,
          minContentWidth: 200,
          maxContentWidth: 400,
          anchoredColumns: <bool>[true, false],
        ),
      ];
      expect(bounds(mins, maxes, spanning, max: false), <double>[40, 160, 30]);
      expect(bounds(mins, maxes, spanning, max: true), <double>[100, 300, 50]);
    });

    test('a span no wider than its columns leaves them', () {
      const List<double> mins = <double>[40, 60, 30];
      const List<double> maxes = <double>[100, 120, 50];
      const List<SpanningCell> spanning = <SpanningCell>[
        SpanningCell(
          firstColumn: 1,
          columnCount: 2,
          minContentWidth: 80,
          maxContentWidth: 150,
          anchoredColumns: <bool>[true, true],
        ),
      ];
      expect(bounds(mins, maxes, spanning, max: false), mins);
      expect(bounds(mins, maxes, spanning, max: true), maxes);
    });

    // Mutation: distribute in the given order, not ascending span order ->
    // the three-column span goes first and the columns are 30, 30, 30.
    test('spans distribute in ascending span order', () {
      const List<double> tens = <double>[10, 10, 10];
      const List<SpanningCell> spanning = <SpanningCell>[
        SpanningCell(
          firstColumn: 0,
          columnCount: 3,
          minContentWidth: 90,
          maxContentWidth: 90,
          anchoredColumns: <bool>[true, true, true],
        ),
        SpanningCell(
          firstColumn: 0,
          columnCount: 2,
          minContentWidth: 60,
          maxContentWidth: 60,
          anchoredColumns: <bool>[true, true],
        ),
      ];
      // The two-column span first: 60 - 20 = 40, 20 to each of columns 0
      // and 1; then the three-column span: 90 - 70 = 20, a third to each.
      const double third = 20 / 3;
      for (final bool max in <bool>[false, true]) {
        final List<double> widths = bounds(tens, tens, spanning, max: max);
        expect(widths[0], closeTo(30 + third, 1e-9));
        expect(widths[1], closeTo(30 + third, 1e-9));
        expect(widths[2], closeTo(10 + third, 1e-9));
      }
    });

    // Mutation: no floor raise before the distributions, the clamp after
    // them kept -> the span's maximum meets maxes of 50 and 20, not 100 and
    // 20, and the columns are 115 and 85.
    test('a span widens maximums already raised to their minimums', () {
      const List<double> mins = <double>[100, 20];
      const List<double> maxes = <double>[50, 20];
      const List<SpanningCell> spanning = <SpanningCell>[
        SpanningCell(
          firstColumn: 0,
          columnCount: 2,
          minContentWidth: 0,
          maxContentWidth: 200,
          anchoredColumns: <bool>[true, true],
        ),
      ];
      // Raised maxes 100 and 20 sum to 120; the excess 80 is shared equally.
      expect(bounds(mins, maxes, spanning, max: true), <double>[140, 60]);
      expect(bounds(mins, maxes, spanning, max: false), <double>[100, 20]);
    });

    // Mutation: order spans of equal width last-given first -> the columns
    // are 20, 40, 30.
    test('spans of equal width distribute in the order given', () {
      const List<double> tens = <double>[10, 10, 10];
      const List<SpanningCell> spanning = <SpanningCell>[
        SpanningCell(
          firstColumn: 0,
          columnCount: 2,
          minContentWidth: 60,
          maxContentWidth: 60,
          anchoredColumns: <bool>[true, true],
        ),
        SpanningCell(
          firstColumn: 1,
          columnCount: 2,
          minContentWidth: 60,
          maxContentWidth: 60,
          anchoredColumns: <bool>[true, true],
        ),
      ];
      // The first span takes columns 0 and 1 to 30 each; the second then
      // meets 30 + 10 and gives 10 to each of columns 1 and 2.
      for (final bool max in <bool>[false, true]) {
        expect(bounds(tens, tens, spanning, max: max), <double>[30, 40, 20]);
      }
    });

    // Mutation: no re-clamp after the distributions -> column 1's max stays
    // at 110, below its min of 250, and the columns at an available width of
    // 400 give column 1 less than its min.
    test('a column whose minimum passes its maximum is re-clamped', () {
      // Column 0 is anchored with min 50 and max 200; column 1 holds only
      // the span (floor 20). The span's min excess 300 - 70 = 230 goes to
      // column 1 (min 250); its max excess 310 - 220 = 90 also goes there
      // (max 110), so the maximum must be raised to the minimum.
      const List<double> mins = <double>[50, 20];
      const List<double> maxes = <double>[200, 20];
      const List<SpanningCell> spanning = <SpanningCell>[
        SpanningCell(
          firstColumn: 0,
          columnCount: 2,
          minContentWidth: 300,
          maxContentWidth: 310,
          anchoredColumns: <bool>[true, false],
        ),
      ];
      final List<double> resolvedMin = bounds(
        mins,
        maxes,
        spanning,
        max: false,
      );
      final List<double> resolvedMax = bounds(mins, maxes, spanning, max: true);
      expect(resolvedMin, <double>[50, 250]);
      expect(resolvedMax, <double>[200, 250]);
      for (int c = 0; c < 2; c++) {
        expect(resolvedMax[c], greaterThanOrEqualTo(resolvedMin[c]));
      }
      final List<double> between = resolveAutoTableColumnWidths(
        columnMin: mins,
        columnMax: maxes,
        spanning: spanning,
        available: 400,
      );
      expect(between[0], closeTo(150, 1e-9));
      expect(between[1], greaterThanOrEqualTo(250 - 1e-9));
      expect(_sum(between), lessThanOrEqualTo(400));
    });
  });

  // Mutation: no overshoot correction after the last column takes what
  // remains -> the in-order sum passes the available width by a rounding
  // step in some seeded cases. Mutation: the last column not floored at 0 ->
  // a zero-width last column turns negative where the other columns round
  // past the available width.
  test('fractional widths never sum past the available width', () {
    void check(List<double> mins, List<double> maxes, double available) {
      final List<double> widths = resolveAutoTableColumnWidths(
        columnMin: mins,
        columnMax: maxes,
        spanning: const <SpanningCell>[],
        available: available,
      );
      final double total = _sum(widths);
      expect(
        total <= available,
        isTrue,
        reason: 'sum $total of $widths passes $available',
      );
      expect(total, closeTo(available, 1e-6));
      for (int c = 0; c < widths.length; c++) {
        expect(widths[c], greaterThanOrEqualTo(0.0));
        expect(widths[c], greaterThanOrEqualTo(mins[c] - 1e-6));
        expect(widths[c], lessThanOrEqualTo(maxes[c] + 1e-6));
      }
    }

    const double scale = 1.3;
    check(
      <double>[
        for (final double w in <double>[37.3, 81.1, 45.7, 63.9]) w * scale,
      ],
      <double>[
        for (final double w in <double>[211.7, 340.3, 187.9, 129.1]) w * scale,
      ],
      899.7,
    );

    final math.Random random = math.Random(20261213);
    for (int i = 0; i < 200; i++) {
      final int count = 2 + random.nextInt(7);
      final List<double> mins = <double>[
        for (int c = 0; c < count; c++) random.nextDouble() * 120,
      ];
      final List<double> maxes = <double>[
        for (int c = 0; c < count; c++) mins[c] + random.nextDouble() * 300,
      ];
      final double minTotal = _sum(mins);
      final double maxTotal = _sum(maxes);
      final double available =
          minTotal +
          (0.01 + 0.98 * random.nextDouble()) * (maxTotal - minTotal);
      check(mins, maxes, available);
    }

    // A last column with no width (an empty column under a zero minimum
    // column width) interpolates to 0, so the other columns alone meet the
    // available width and their rounding can pass it.
    final math.Random zeroLast = math.Random(20261214);
    for (int i = 0; i < 400; i++) {
      final int count = 2 + zeroLast.nextInt(7);
      final List<double> mins = <double>[
        for (int c = 0; c < count - 1; c++) zeroLast.nextDouble() * 120,
        0.0,
      ];
      final List<double> maxes = <double>[
        for (int c = 0; c < count - 1; c++)
          mins[c] + zeroLast.nextDouble() * 300,
        0.0,
      ];
      final double minTotal = _sum(mins);
      final double maxTotal = _sum(maxes);
      final double available =
          minTotal +
          (0.01 + 0.98 * zeroLast.nextDouble()) * (maxTotal - minTotal);
      check(mins, maxes, available);
    }
  });

  // Mutation: share the excess equally -> 300 and 500.
  test('a minimum total above the maximum sum is shared by max width', () {
    final List<double> widths = resolveAutoTableColumnWidths(
      columnMin: const <double>[20, 30],
      columnMax: const <double>[100, 300],
      spanning: const <SpanningCell>[],
      available: 1000,
      minTotal: 800,
    );
    expect(widths[0], closeTo(200, 1e-9));
    expect(widths[1], closeTo(600, 1e-9));
  });

  // Mutation: no share for columns whose maximums are all 0 -> 0 and 0.
  test('a minimum total over columns of no width is shared equally', () {
    final List<double> widths = resolveAutoTableColumnWidths(
      columnMin: const <double>[0, 0],
      columnMax: const <double>[0, 0],
      spanning: const <SpanningCell>[],
      available: 100,
      minTotal: 50,
    );
    expect(widths, <double>[25, 25]);
  });

  test('an infinite available width gives the maximums', () {
    expect(
      resolveAutoTableColumnWidths(
        columnMin: const <double>[50, 80, 40],
        columnMax: const <double>[300, 600, 2000],
        spanning: const <SpanningCell>[],
        available: double.infinity,
      ),
      <double>[300, 600, 2000],
    );
  });

  test('no columns give no widths', () {
    expect(
      resolveAutoTableColumnWidths(
        columnMin: const <double>[],
        columnMax: const <double>[],
        spanning: const <SpanningCell>[],
        available: 500,
      ),
      isEmpty,
    );
  });
  group('engine images in table columns', () {
    // An image's clamped pixel width is its max-content width, never its
    // min-content width, so a table column shrinks an image to the available
    // width. A height attribute acts as a maximum height rather than scaling a
    // smaller natural image up. Mutation: reporting the child's min intrinsic
    // width or skipping the 2000 clamp -> min is non-zero or max is 2400;
    // treating height as a fixed height -> 1x1 image reports max 1600.
    testWidgets('a wide image reports no min-content width and its column '
        'takes the available width', (WidgetTester tester) async {
      addTearDown(_clearImageCache);
      final ({double min, double max}) both = await _engineImageWidths(
        tester,
        const ImageNode(destination: _png, alt: '', width: 2400, height: 1600),
      );
      expect(both, (min: 0.0, max: 2000.0));
      expect(_imageColumns(<({double min, double max})>[both], 900), <double>[
        900,
      ]);

      final ({double min, double max}) smallHeightOnly =
          await _engineImageWidths(
            tester,
            const ImageNode(destination: _png, alt: '', height: 1600),
          );
      expect(smallHeightOnly, (min: 0.0, max: 1.0));

      final ({double min, double max}) largeHeightOnly =
          await _engineImageWidths(
            tester,
            ImageNode(
              destination: _makePngDataUri(2400, 2400),
              alt: '',
              height: 1600,
            ),
          );
      expect(largeHeightOnly, (min: 0.0, max: 1600.0));
      expect(
        _imageColumns(<({double min, double max})>[largeHeightOnly], 900),
        <double>[900],
      );
    });

    // Two images whose max-content widths pass the available width share
    // it, and the widths summed in order never pass it. Mutations: the
    // image's min intrinsic width is its attribute width -> both columns
    // take their mins, 1298 in all; the last column interpolated as the
    // others with no remainder taken -> 500 and 750 sum to 899.5000000000001.
    testWidgets('two wide images fit a fractional available width', (
      WidgetTester tester,
    ) async {
      final List<({double min, double max})>
      images = <({double min, double max})>[
        await _engineImageWidths(
          tester,
          const ImageNode(destination: _png, alt: '', width: 500, height: 300),
        ),
        await _engineImageWidths(
          tester,
          const ImageNode(destination: _png, alt: '', width: 750, height: 300),
        ),
      ];
      expect(images, <({double min, double max})>[
        (min: 0.0, max: 500.0),
        (min: 0.0, max: 750.0),
      ]);
      final List<double> widths = _imageColumns(images, 899.5);
      expect(_sum(widths) <= 899.5, isTrue, reason: '$widths');
      expect(_sum(widths), closeTo(899.5, 1e-9));
    });
  });

  group('widget table automatic layout end-to-end', () {
    // Mutations: cap cells at 420 px or lay out tables under the unbounded
    // overflow policy -> Σmax > 900 overflows and pushes the fourth header
    // past 900 px.
    testWidgets(
      'a four-column feature matrix wraps to fit 900 px without overflowing',
      (WidgetTester tester) async {
        const String matrix =
            '| Feature | Category | Status | Description |\n'
            '| :--- | :--- | :--- | :--- |\n'
            '| Incremental parser | Parsing | Stable | '
            'Parses edited regions and reconciles unchanged block identities across edits |\n'
            '| Automatic table layout | Rendering | Stable | '
            'Shares available width between min-content and max-content widths so text wraps |\n'
            '| Horizontal overflow box | Scrolling | Stable | '
            'Reserves a bottom scrollbar band only when minimum column widths exceed the view |\n';
        await _pumpTableView(tester, matrix, width: 900.0);
        expect(tester.takeException(), isNull);

        final RenderHorizontalOverflowBox box = tester
            .renderObject<RenderHorizontalOverflowBox>(
              find.byType(MarkdownHorizontalOverflowBox),
            );
        final RenderMarkdownTable table = tester
            .renderObject<RenderMarkdownTable>(find.byType(MarkdownTable));

        expect(table.getMinIntrinsicWidth(double.infinity), lessThan(900.0));
        expect(table.getMaxIntrinsicWidth(double.infinity), greaterThan(900.0));
        expect(box.debugIsOverflowing, isFalse);
        expect(box.debugMaxScrollOffset, 0.0);
        expect(table.size.width, lessThanOrEqualTo(900.0));
        expect(table.size.width, closeTo(900.0, 1e-6));

        final Rect fourthHeader = tester.getRect(find.text('Description'));
        expect(fourthHeader.left, greaterThanOrEqualTo(0.0));
        expect(fourthHeader.right, lessThanOrEqualTo(900.0));

        // Description cell wraps taller than the single-line header row.
        final Rect headerCell = tester.getRect(find.text('Feature'));
        final Rect descCell = tester.getRect(
          find.textContaining('Parses edited regions'),
        );
        expect(descCell.height, greaterThan(headerCell.height));
      },
    );

    // Mutation: RenderPercentSizedImage reports child min intrinsic width
    // (2000 / 1600) -> the table overflows at 900 px and the column exceeds
    // 900 px.
    testWidgets(
      'a single-column table shrinks a wide data-URI image to 900 px without overflowing',
      (WidgetTester tester) async {
        addTearDown(_clearImageCache);
        final String widePng = _makePngDataUri(2400, 2400);
        for (final String imgTag in <String>[
          '<img src="$widePng" width="2400" height="1600">',
          '<img src="$widePng" height="1600">',
        ]) {
          await _pumpTableView(
            tester,
            '| H |\n| --- |\n| $imgTag |\n',
            width: 900.0,
          );
          await _precacheMountedImages(tester);
          expect(tester.takeException(), isNull, reason: imgTag);

          final RenderHorizontalOverflowBox box = tester
              .renderObject<RenderHorizontalOverflowBox>(
                find.byType(MarkdownHorizontalOverflowBox),
              );
          final RenderMarkdownTable table = tester
              .renderObject<RenderMarkdownTable>(find.byType(MarkdownTable));

          expect(box.debugIsOverflowing, isFalse, reason: imgTag);
          expect(box.debugMaxScrollOffset, 0.0, reason: imgTag);
          expect(table.debugColumnWidths, hasLength(1), reason: imgTag);
          expect(
            table.debugColumnWidths.single,
            closeTo(900.0, 1e-6),
            reason: imgTag,
          );
          expect(table.size.width, closeTo(900.0, 1e-6), reason: imgTag);
        }
      },
    );

    // Mutations: image min intrinsic equals attribute width (table overflows
    // at 899.5 px); dropping remainder trim in resolveAutoTableColumnWidths
    // lets the column sum pass 899.5 px.
    testWidgets(
      'a two-image table fits 899.5 px with end border inside the view and no scrollbar band',
      (WidgetTester tester) async {
        const String md =
            '| A | B |\n'
            '| --- | --- |\n'
            '| <img src="$_png" width="500" height="300"> '
            '| <img src="$_png" width="750" height="300"> |\n';
        await _pumpTableView(tester, md, width: 899.5);
        await _precacheMountedImages(tester);
        expect(tester.takeException(), isNull);

        final RenderHorizontalOverflowBox box = tester
            .renderObject<RenderHorizontalOverflowBox>(
              find.byType(MarkdownHorizontalOverflowBox),
            );
        final RenderMarkdownTable table = tester
            .renderObject<RenderMarkdownTable>(find.byType(MarkdownTable));

        expect(box.debugIsOverflowing, isFalse);
        expect(box.debugMaxScrollOffset, 0.0);
        expect(box.size.height, closeTo(table.size.height, 1e-6));
        expect(
          table.debugColumnWidths.fold<double>(
            0,
            (double a, double b) => a + b,
          ),
          lessThanOrEqualTo(899.5),
        );
        expect(table.size.width, lessThanOrEqualTo(899.5));
        expect(table.size.width, closeTo(899.5, 1e-6));
        expect(
          tester.getRect(find.byType(MarkdownTable)).right,
          lessThanOrEqualTo(899.5),
        );
      },
    );

    // Mutation: lay out at available without clamping up to Σmin -> columns
    // shrink below min-content widths or the box fails to overflow.
    testWidgets(
      'a table whose minimum column widths exceed 420 px overflows at min widths and reserves the scrollbar band',
      (WidgetTester tester) async {
        const MarkdownThemeData theme = MarkdownThemeData.light();
        const String md =
            '| ColumnOneToken | ColumnTwoToken | ColumnThreeToken | ColumnFourToken |\n'
            '| --- | --- | --- | --- |\n'
            '| UnbreakableAlpha extra words | UnbreakableBeta | UnbreakableGamma | UnbreakableDelta |\n';
        await _pumpTableView(tester, md, width: 420.0, theme: theme);
        expect(tester.takeException(), isNull);

        final RenderHorizontalOverflowBox box = tester
            .renderObject<RenderHorizontalOverflowBox>(
              find.byType(MarkdownHorizontalOverflowBox),
            );
        final RenderMarkdownTable table = tester
            .renderObject<RenderMarkdownTable>(find.byType(MarkdownTable));

        final double minW = table.getMinIntrinsicWidth(double.infinity);
        final double maxW = table.getMaxIntrinsicWidth(double.infinity);
        expect(minW, greaterThan(420.0));
        expect(maxW, greaterThan(minW));
        expect(box.debugIsOverflowing, isTrue);
        expect(box.debugMaxScrollOffset, closeTo(minW - 420.0, 1e-6));
        expect(table.size.width, closeTo(minW, 1e-6));

        // Compute expected min widths directly from each column's children via
        // resolveAutoTableColumnWidths(available: 420.0).
        final double floor = theme.tableMetrics.minColumnWidth;
        final List<double> colMin = List<double>.filled(4, floor);
        final List<double> colMax = List<double>.filled(4, floor);
        int index = 0;
        RenderBox? child = table.firstChild;
        while (child != null) {
          final int col = index % 4;
          colMin[col] = math.max(
            colMin[col],
            child.getMinIntrinsicWidth(double.infinity),
          );
          colMax[col] = math.max(
            colMax[col],
            child.getMaxIntrinsicWidth(double.infinity),
          );
          child = table.childAfter(child);
          index++;
        }
        final List<double> expected = resolveAutoTableColumnWidths(
          columnMin: colMin,
          columnMax: colMax,
          spanning: const <SpanningCell>[],
          available: 420.0,
        );
        expect(table.debugColumnWidths, equals(expected));

        final MarkdownChromeMetrics cm = theme.chromeMetrics;
        final double bandExtent =
            cm.scrollbarTopSpacing +
            cm.scrollbarThickness +
            cm.scrollbarCrossAxisMargin;
        expect(box.size.height, closeTo(table.size.height + bandExtent, 1e-6));
      },
    );

    // Mutations: measure intrinsic heights at double.infinity (returns the
    // shorter unwrapped height); reserve the scrollbar band whenever maxC > W
    // instead of minC > W (adds extra band height).
    testWidgets(
      'a wrapping table between min-content and max-content matches intrinsic heights and dry layout without a scrollbar band',
      (WidgetTester tester) async {
        const String md =
            '| Key | Details |\n'
            '| --- | --- |\n'
            '| Alpha | Several words wrapping neatly here |\n'
            '| Beta | Another wrapping phrase goes here |\n';
        const double width = 420.0;
        await _pumpTableView(tester, md, width: width);
        expect(tester.takeException(), isNull);

        final RenderHorizontalOverflowBox box = tester
            .renderObject<RenderHorizontalOverflowBox>(
              find.byType(MarkdownHorizontalOverflowBox),
            );
        final RenderMarkdownTable table = tester
            .renderObject<RenderMarkdownTable>(find.byType(MarkdownTable));

        expect(table.getMinIntrinsicWidth(double.infinity), lessThan(width));
        expect(table.getMaxIntrinsicWidth(double.infinity), greaterThan(width));
        expect(box.debugIsOverflowing, isFalse);
        expect(box.size.height, closeTo(table.size.height, 1e-6));
        expect(
          box.size.height,
          greaterThan(box.getMinIntrinsicHeight(double.infinity)),
        );
        expect(
          box.getMinIntrinsicHeight(width),
          closeTo(box.size.height, 1e-6),
        );
        expect(
          box.getMaxIntrinsicHeight(width),
          closeTo(box.size.height, 1e-6),
        );

        final Size dryLoose = box.getDryLayout(
          const BoxConstraints(maxWidth: width),
        );
        expect(dryLoose.width, closeTo(table.size.width, 1e-6));
        expect(dryLoose.height, closeTo(box.size.height, 1e-6));
        expect(
          box.getDryLayout(const BoxConstraints.tightFor(width: width)),
          equals(box.size),
        );
      },
    );

    // Mutation: tight width constraints in shrinkToFit -> table stretches to
    // 900 px instead of keeping its Σmax width.
    testWidgets(
      'a short table keeps its max-content width and aligns to start in LTR and end in RTL',
      (WidgetTester tester) async {
        const String md = '| A | B |\n| - | - |\n| 1 | 2 |\n';
        for (final TextDirection dir in const <TextDirection>[
          TextDirection.ltr,
          TextDirection.rtl,
        ]) {
          await _pumpTableView(tester, md, width: 900.0, textDirection: dir);
          expect(tester.takeException(), isNull, reason: '$dir');

          final RenderHorizontalOverflowBox box = tester
              .renderObject<RenderHorizontalOverflowBox>(
                find.byType(MarkdownHorizontalOverflowBox),
              );
          final RenderMarkdownTable table = tester
              .renderObject<RenderMarkdownTable>(find.byType(MarkdownTable));

          expect(box.debugIsOverflowing, isFalse, reason: '$dir');
          expect(table.size.width, lessThan(200.0), reason: '$dir');
          expect(
            table.size.width,
            closeTo(table.getMaxIntrinsicWidth(double.infinity), 1e-6),
            reason: '$dir',
          );

          final Rect tableRect = tester.getRect(find.byType(MarkdownTable));
          if (dir == TextDirection.ltr) {
            expect(tableRect.left, closeTo(0.0, 1e-6));
          } else {
            expect(tableRect.right, closeTo(900.0, 1e-6));
          }
        }
      },
    );

    // Mutations: streaming canvas keeps its own per-cell max width clamp or
    // skips resolveAutoTableColumnWidths (column widths diverge from widget
    // and sliver); or streaming canvas ignores colspan > 1 cells (colspan
    // cases diverge from widget and sliver).
    testWidgets(
      'seeded random tables with and without colspan match across widget, sliver, and streaming canvas in LTR and RTL',
      (WidgetTester tester) async {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(1400.0, 1600.0);
        addTearDown(tester.view.reset);

        const MarkdownThemeData theme = MarkdownThemeData.light();
        const List<double> testWidths = <double>[360.0, 640.0, 1200.0];
        const List<String> tokenPool = <String>[
          'a',
          'id',
          'ok',
          'short',
          'alpha beta',
          'quick brown fox jumps over lazy dog',
          'one two three four five six seven',
          'Supercalifragilistic',
          'Antidisestablishment',
          'delta epsilon zeta eta theta',
          '',
        ];
        const List<TableAlignment> alignPool = <TableAlignment>[
          TableAlignment.none,
          TableAlignment.left,
          TableAlignment.center,
          TableAlignment.right,
        ];

        final math.Random rng = math.Random(20261215);

        String delimFor(TableAlignment align) => switch (align) {
          TableAlignment.left => ':---',
          TableAlignment.center => ':---:',
          TableAlignment.right => '---:',
          TableAlignment.none => '---',
        };

        List<double> expectedColumnWidthsFor(
          TableNode tableNode,
          RenderMarkdownTable widgetTable,
          double available,
        ) {
          final int cols = tableColumnCount(tableNode);
          final double floor = math.max(0.0, theme.tableMetrics.minColumnWidth);
          final List<double> colMin = List<double>.filled(cols, floor);
          final List<double> colMax = List<double>.filled(cols, floor);
          final List<bool> anchored = List<bool>.filled(cols, false);
          final List<({int col, int span, double minW, double maxW})> rawSpans =
              <({int col, int span, double minW, double maxW})>[];

          RenderBox? child = widgetTable.firstChild;
          void consumeRow(List<TableCellNode> rowCells) {
            int nextCol = 0;
            forEachActiveTableCell(rowCells, (
              TableCellNode _,
              int col,
              int span,
            ) {
              final RenderBox box = child!;
              final double minW = box.getMinIntrinsicWidth(double.infinity);
              final double maxW = box.getMaxIntrinsicWidth(double.infinity);
              if (span == 1) {
                anchored[col] = true;
                if (minW > colMin[col]) {
                  colMin[col] = minW;
                }
                if (maxW > colMax[col]) {
                  colMax[col] = maxW;
                }
              } else {
                rawSpans.add((col: col, span: span, minW: minW, maxW: maxW));
              }
              child = widgetTable.childAfter(box);
              nextCol = col + span;
            }, maxColumns: cols);
            while (nextCol < cols) {
              final RenderBox box = child!;
              final double minW = box.getMinIntrinsicWidth(double.infinity);
              final double maxW = box.getMaxIntrinsicWidth(double.infinity);
              anchored[nextCol] = true;
              if (minW > colMin[nextCol]) {
                colMin[nextCol] = minW;
              }
              if (maxW > colMax[nextCol]) {
                colMax[nextCol] = maxW;
              }
              child = widgetTable.childAfter(box);
              nextCol++;
            }
          }

          if (tableNode.headers.isNotEmpty) {
            consumeRow(tableNode.headers);
          }
          for (final List<TableCellNode> row in tableNode.rows) {
            consumeRow(row);
          }
          expect(child, isNull);

          final List<SpanningCell> spanning = <SpanningCell>[
            for (final ({int col, int span, double minW, double maxW}) s
                in rawSpans)
              SpanningCell(
                firstColumn: s.col,
                columnCount: s.span,
                minContentWidth: s.minW,
                maxContentWidth: s.maxW,
                anchoredColumns: <bool>[
                  for (int k = s.col; k < s.col + s.span; k++) anchored[k],
                ],
              ),
          ];
          return resolveAutoTableColumnWidths(
            columnMin: colMin,
            columnMax: colMax,
            spanning: spanning,
            available: available,
          );
        }

        // Part 1: seeded random GFM tables across 2..8 columns and 1..5 rows.
        const List<int> gfmColumnCounts = <int>[2, 4, 6, 8];
        for (int t = 0; t < gfmColumnCounts.length; t++) {
          final int colCount = gfmColumnCounts[t];
          final int rowCount = 1 + rng.nextInt(5);
          final List<TableAlignment> aligns = <TableAlignment>[
            for (int c = 0; c < colCount; c++)
              alignPool[rng.nextInt(alignPool.length)],
          ];
          final StringBuffer sb = StringBuffer()
            ..writeln(
              '| ${<String>[for (int c = 0; c < colCount; c++) 'H$c ${tokenPool[rng.nextInt(5)]}'].join(' | ')} |',
            )
            ..writeln('| ${aligns.map(delimFor).join(' | ')} |');
          for (int r = 0; r < rowCount; r++) {
            final List<String> cells = <String>[
              for (int c = 0; c < colCount; c++)
                tokenPool[rng.nextInt(tokenPool.length)],
            ];
            sb.writeln('| ${cells.join(' | ')} |');
          }
          final String md = sb.toString();
          final TableNode parsedTable =
              const MarkdownEngine().parse(md).blocks.single as TableNode;

          for (final TextDirection dir in const <TextDirection>[
            TextDirection.ltr,
            TextDirection.rtl,
          ]) {
            for (final double width in testWidths) {
              final String tag = 'gfm#$t cols=$colCount dir=$dir w=$width';

              // 1. Non-scrolling widget view.
              await tester.pumpWidget(
                MaterialApp(
                  home: Directionality(
                    textDirection: dir,
                    child: Scaffold(
                      body: SingleChildScrollView(
                        child: Align(
                          alignment: Alignment.topLeft,
                          child: SizedBox(
                            width: width,
                            child: MarkdownView(
                              md,
                              theme: theme,
                              padding: EdgeInsets.zero,
                              scrollable: false,
                              selectable: false,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              );
              await tester.pump();
              expect(tester.takeException(), isNull, reason: '$tag widget');

              final RenderMarkdownTable widgetTable = tester
                  .renderObject<RenderMarkdownTable>(
                    find.byType(MarkdownTable),
                  );
              final RenderHorizontalOverflowBox widgetBox = tester
                  .renderObject<RenderHorizontalOverflowBox>(
                    find.byType(MarkdownHorizontalOverflowBox),
                  );
              final List<double> expectedWidths = expectedColumnWidthsFor(
                parsedTable,
                widgetTable,
                width,
              );
              final List<double> widgetWidths = widgetTable.debugColumnWidths;
              final List<double> widgetHeights = widgetTable.debugRowHeights;
              final bool widgetOverflows = widgetBox.debugIsOverflowing;

              expect(widgetWidths.length, expectedWidths.length, reason: tag);
              for (int c = 0; c < expectedWidths.length; c++) {
                expect(
                  widgetWidths[c],
                  closeTo(expectedWidths[c], 1e-6),
                  reason: '$tag widget col=$c',
                );
              }

              // 2. Sliver view (SliverMarkdownDocument).
              await tester.pumpWidget(
                MaterialApp(
                  home: Directionality(
                    textDirection: dir,
                    child: Scaffold(
                      body: Align(
                        alignment: Alignment.topLeft,
                        child: SizedBox(
                          width: width,
                          height: 1200.0,
                          child: MarkdownView(
                            md,
                            theme: theme,
                            padding: EdgeInsets.zero,
                            scrollable: true,
                            selectable: false,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              );
              await tester.pump();
              expect(tester.takeException(), isNull, reason: '$tag sliver');
              expect(
                find.byType(SliverMarkdownDocument),
                findsOneWidget,
                reason: tag,
              );

              final RenderMarkdownTable sliverTable = tester
                  .renderObject<RenderMarkdownTable>(
                    find.byType(MarkdownTable),
                  );
              final RenderHorizontalOverflowBox sliverBox = tester
                  .renderObject<RenderHorizontalOverflowBox>(
                    find.byType(MarkdownHorizontalOverflowBox),
                  );
              expect(
                sliverBox.debugIsOverflowing,
                widgetOverflows,
                reason: '$tag sliver overflow',
              );
              for (int c = 0; c < expectedWidths.length; c++) {
                expect(
                  sliverTable.debugColumnWidths[c],
                  closeTo(expectedWidths[c], 1e-6),
                  reason: '$tag sliver col=$c',
                );
              }
              expect(
                sliverTable.debugRowHeights.length,
                widgetHeights.length,
                reason: '$tag sliver rowCount',
              );
              for (int r = 0; r < widgetHeights.length; r++) {
                expect(
                  sliverTable.debugRowHeights[r],
                  closeTo(widgetHeights[r], 1e-6),
                  reason: '$tag sliver row=$r',
                );
              }

              // 3. Streaming canvas view (MarkdownView.streaming).
              final StreamingMarkdownController stream =
                  StreamingMarkdownController();
              addTearDown(stream.dispose);
              stream.append('# T\n\n$md');
              await tester.pumpWidget(
                MaterialApp(
                  home: Directionality(
                    textDirection: dir,
                    child: Scaffold(
                      body: Align(
                        alignment: Alignment.topLeft,
                        child: SizedBox(
                          width: width,
                          height: 1200.0,
                          child: MarkdownView.streaming(
                            controller: stream,
                            theme: theme,
                            padding: EdgeInsets.zero,
                            selectable: false,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              );
              await tester.pump();
              expect(tester.takeException(), isNull, reason: '$tag canvas');
              expect(
                find.byType(MarkdownStreamingCanvasLeaf),
                findsOneWidget,
                reason: tag,
              );
              expect(
                find.byType(SliverMarkdownDocument),
                findsNothing,
                reason: tag,
              );

              final RenderMarkdownStreamingCanvas canvas = tester
                  .renderObject<RenderMarkdownStreamingCanvas>(
                    find.byType(MarkdownStreamingCanvasLeaf),
                  );
              final List<double> canvasWidths = canvas.debugTableColumnWidths(
                1,
              );
              final List<double> canvasHeights = canvas.debugTableRowHeights(1);
              final ({
                double totalWidth,
                double gridHeight,
                double height,
                bool hasHorizontalOverflow,
              })
              canvasMetrics = canvas.debugTableMetrics(1)!;

              expect(
                canvasMetrics.hasHorizontalOverflow,
                widgetOverflows,
                reason: '$tag canvas overflow',
              );
              expect(
                canvasWidths.length,
                expectedWidths.length,
                reason: '$tag canvas colCount',
              );
              for (int c = 0; c < expectedWidths.length; c++) {
                expect(
                  canvasWidths[c],
                  closeTo(expectedWidths[c], 1e-6),
                  reason: '$tag canvas col=$c',
                );
              }
              expect(
                canvasHeights.length,
                widgetHeights.length,
                reason: '$tag canvas rowCount',
              );
              for (int r = 0; r < widgetHeights.length; r++) {
                expect(
                  canvasHeights[r],
                  closeTo(widgetHeights[r], 1e-6),
                  reason: '$tag canvas row=$r',
                );
              }
            }
          }
        }

        // Part 2: seeded random TableNodes with colspan > 1 (both with header
        // rows and headerless) across widget, sliver, and streaming canvas.
        List<TableCellNode> makeSpanRow(int colCount, {required bool isHead}) {
          final List<TableCellNode> cells = <TableCellNode>[];
          int c = 0;
          while (c < colCount) {
            final int remaining = colCount - c;
            final int span = (remaining >= 2 && rng.nextInt(3) == 0)
                ? 2 + rng.nextInt(math.min(3, remaining) - 1)
                : 1;
            final String text = isHead
                ? 'Head$c ${tokenPool[rng.nextInt(7)]}'
                : tokenPool[rng.nextInt(tokenPool.length)];
            cells.add(
              TableCellNode(
                colspan: span,
                alignment: alignPool[rng.nextInt(alignPool.length)],
                children: text.isEmpty
                    ? const <MarkdownInlineNode>[]
                    : <MarkdownInlineNode>[TextNode(text)],
              ),
            );
            for (int f = 1; f < span; f++) {
              cells.add(const TableCellNode());
            }
            c += span;
          }
          return cells;
        }

        const List<(int cols, bool hasHeader)> spanSpecs = <(int, bool)>[
          (3, true),
          (5, true),
          (4, false),
          (7, true),
        ];

        for (int s = 0; s < spanSpecs.length; s++) {
          final int colCount = spanSpecs[s].$1;
          final bool hasHeader = spanSpecs[s].$2;
          final int bodyRows = 2 + rng.nextInt(3);
          final List<TableAlignment> aligns = <TableAlignment>[
            for (int c = 0; c < colCount; c++)
              alignPool[rng.nextInt(alignPool.length)],
          ];
          final List<TableCellNode> headers = hasHeader
              ? makeSpanRow(colCount, isHead: true)
              : const <TableCellNode>[];
          final List<List<TableCellNode>> rows = <List<TableCellNode>>[
            // Guarantee at least one colspan > 1 cell in row 0.
            <TableCellNode>[
              TableCellNode(
                colspan: 2,
                children: const <MarkdownInlineNode>[
                  TextNode('SpanningWideHeaderCell across two columns'),
                ],
              ),
              const TableCellNode(),
              for (int c = 2; c < colCount; c++)
                TableCellNode(
                  children: <MarkdownInlineNode>[
                    TextNode(tokenPool[rng.nextInt(tokenPool.length)]),
                  ],
                ),
            ],
            for (int r = 1; r < bodyRows; r++)
              makeSpanRow(colCount, isHead: false),
          ];
          final TableNode spanTable = TableNode(
            blockId: 'span-table-$s',
            alignments: aligns,
            headers: headers,
            rows: rows,
          );
          final MarkdownDocument doc = MarkdownDocument(
            source: '',
            blocks: <MarkdownBlockNode>[spanTable],
          );

          for (final TextDirection dir in const <TextDirection>[
            TextDirection.ltr,
            TextDirection.rtl,
          ]) {
            for (final double width in testWidths) {
              final String tag =
                  'span#$s cols=$colCount head=$hasHeader dir=$dir w=$width';

              // 1. Widget view.
              await tester.pumpWidget(
                MaterialApp(
                  home: Directionality(
                    textDirection: dir,
                    child: Scaffold(
                      body: SingleChildScrollView(
                        child: Align(
                          alignment: Alignment.topLeft,
                          child: SizedBox(
                            width: width,
                            child: MarkdownView.document(
                              document: doc,
                              theme: theme,
                              padding: EdgeInsets.zero,
                              scrollable: false,
                              selectable: false,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              );
              await tester.pump();
              expect(tester.takeException(), isNull, reason: '$tag widget');

              final RenderMarkdownTable widgetTable = tester
                  .renderObject<RenderMarkdownTable>(
                    find.byType(MarkdownTable),
                  );
              final RenderHorizontalOverflowBox widgetBox = tester
                  .renderObject<RenderHorizontalOverflowBox>(
                    find.byType(MarkdownHorizontalOverflowBox),
                  );
              final List<double> expectedWidths = expectedColumnWidthsFor(
                spanTable,
                widgetTable,
                width,
              );
              final List<double> widgetHeights = widgetTable.debugRowHeights;
              final bool widgetOverflows = widgetBox.debugIsOverflowing;

              for (int c = 0; c < expectedWidths.length; c++) {
                expect(
                  widgetTable.debugColumnWidths[c],
                  closeTo(expectedWidths[c], 1e-6),
                  reason: '$tag widget col=$c',
                );
              }

              // 2. Sliver view.
              await tester.pumpWidget(
                MaterialApp(
                  home: Directionality(
                    textDirection: dir,
                    child: Scaffold(
                      body: Align(
                        alignment: Alignment.topLeft,
                        child: SizedBox(
                          width: width,
                          height: 1200.0,
                          child: MarkdownView.document(
                            document: doc,
                            theme: theme,
                            padding: EdgeInsets.zero,
                            scrollable: true,
                            selectable: false,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              );
              await tester.pump();
              expect(tester.takeException(), isNull, reason: '$tag sliver');
              expect(
                find.byType(SliverMarkdownDocument),
                findsOneWidget,
                reason: tag,
              );

              final RenderMarkdownTable sliverTable = tester
                  .renderObject<RenderMarkdownTable>(
                    find.byType(MarkdownTable),
                  );
              final RenderHorizontalOverflowBox sliverBox = tester
                  .renderObject<RenderHorizontalOverflowBox>(
                    find.byType(MarkdownHorizontalOverflowBox),
                  );
              expect(
                sliverBox.debugIsOverflowing,
                widgetOverflows,
                reason: '$tag sliver overflow',
              );
              for (int c = 0; c < expectedWidths.length; c++) {
                expect(
                  sliverTable.debugColumnWidths[c],
                  closeTo(expectedWidths[c], 1e-6),
                  reason: '$tag sliver col=$c',
                );
              }
              for (int r = 0; r < widgetHeights.length; r++) {
                expect(
                  sliverTable.debugRowHeights[r],
                  closeTo(widgetHeights[r], 1e-6),
                  reason: '$tag sliver row=$r',
                );
              }

              // 3. Streaming canvas leaf directly over the colspan TableNode.
              final ValueNotifier<MarkdownStreamingCanvasPayload> payload =
                  ValueNotifier<MarkdownStreamingCanvasPayload>(
                    MarkdownStreamingCanvasPayload(
                      document: doc,
                      themeOverride: theme,
                      padding: EdgeInsets.zero,
                      showFrontmatter: false,
                      revision: 1,
                    ),
                  );
              addTearDown(payload.dispose);
              await tester.pumpWidget(
                MaterialApp(
                  home: Directionality(
                    textDirection: dir,
                    child: Scaffold(
                      body: SingleChildScrollView(
                        child: Align(
                          alignment: Alignment.topLeft,
                          child: SizedBox(
                            width: width,
                            child: Builder(
                              builder: (BuildContext context) {
                                return MarkdownStreamingCanvasLeaf(
                                  listenable: payload,
                                  ambientTheme: theme,
                                  environment:
                                      MarkdownRenderEnvironment.resolve(
                                        context,
                                      ),
                                );
                              },
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              );
              await tester.pump();
              expect(tester.takeException(), isNull, reason: '$tag canvas');

              final RenderMarkdownStreamingCanvas canvas = tester
                  .renderObject<RenderMarkdownStreamingCanvas>(
                    find.byType(MarkdownStreamingCanvasLeaf),
                  );
              final List<double> canvasWidths = canvas.debugTableColumnWidths(
                0,
              );
              final List<double> canvasHeights = canvas.debugTableRowHeights(0);
              final ({
                double totalWidth,
                double gridHeight,
                double height,
                bool hasHorizontalOverflow,
              })
              canvasMetrics = canvas.debugTableMetrics(0)!;

              expect(
                canvasMetrics.hasHorizontalOverflow,
                widgetOverflows,
                reason: '$tag canvas overflow',
              );
              expect(
                canvasWidths.length,
                expectedWidths.length,
                reason: '$tag canvas colCount',
              );
              for (int c = 0; c < expectedWidths.length; c++) {
                expect(
                  canvasWidths[c],
                  closeTo(expectedWidths[c], 1e-6),
                  reason: '$tag canvas col=$c',
                );
              }
              expect(
                canvasHeights.length,
                widgetHeights.length,
                reason: '$tag canvas rowCount',
              );
              for (int r = 0; r < widgetHeights.length; r++) {
                expect(
                  canvasHeights[r],
                  closeTo(widgetHeights[r], 1e-6),
                  reason: '$tag canvas row=$r',
                );
              }
            }
          }
        }
      },
    );

    // Mutations that must redden this test:
    // 1. Changing `if (!layout.hasColspan)` to `if (true)` in `_paintLayout`
    //    draws a full-height vertical border straight through the spanned cell.
    // 2. Replacing the RTL divider branch `tx + layout.totalWidth - acc` with
    //    `tx + acc` paints unspanned RTL dividers at LTR x coordinates.
    // 3. Replacing `colEnds[entry.col] - spanW` with
    //    `colEnds[entry.col] - colWidths[entry.col]` shifts the RTL spanning
    //    cell's text run outside its spanned column span.
    testWidgets(
      'streaming canvas colspan dividers and RTL spanning-cell text offsets match grid geometry',
      (WidgetTester tester) async {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(1200.0, 800.0);
        addTearDown(tester.view.reset);

        const MarkdownThemeData theme = MarkdownThemeData.light();
        const double viewportWidth = 900.0;
        final double cellPadH = theme.tableMetrics.cellPaddingHorizontal;
        final double twoCellPadH = cellPadH * 2.0;

        const TableNode table = TableNode(
          blockId: 'colspan-paint',
          alignments: <TableAlignment>[
            TableAlignment.none,
            TableAlignment.none,
            TableAlignment.none,
          ],
          headers: <TableCellNode>[
            TableCellNode(
              colspan: 2,
              children: <MarkdownInlineNode>[TextNode('Banner')],
            ),
            TableCellNode(children: <MarkdownInlineNode>[TextNode('End')]),
          ],
          rows: <List<TableCellNode>>[
            <TableCellNode>[
              TableCellNode(children: <MarkdownInlineNode>[TextNode('A')]),
              TableCellNode(
                children: <MarkdownInlineNode>[TextNode('MediumCell')],
              ),
              TableCellNode(
                children: <MarkdownInlineNode>[
                  TextNode('VeryLongThirdColumnCell'),
                ],
              ),
            ],
          ],
        );
        final MarkdownDocument doc = MarkdownDocument(
          source: '',
          blocks: const <MarkdownBlockNode>[table],
        );

        bool overlapsVerticalInterval(
          ({Offset p1, Offset p2}) line,
          double top,
          double bottom,
        ) {
          final double lo = math.min(line.p1.dy, line.p2.dy);
          final double hi = math.max(line.p1.dy, line.p2.dy);
          return lo < bottom - 1e-6 && hi > top + 1e-6;
        }

        for (final TextDirection dir in const <TextDirection>[
          TextDirection.ltr,
          TextDirection.rtl,
        ]) {
          final bool isRtl = dir == TextDirection.rtl;
          final ValueNotifier<MarkdownStreamingCanvasPayload> payload =
              ValueNotifier<MarkdownStreamingCanvasPayload>(
                MarkdownStreamingCanvasPayload(
                  document: doc,
                  themeOverride: theme,
                  padding: EdgeInsets.zero,
                  showFrontmatter: false,
                  revision: 1,
                ),
              );
          addTearDown(payload.dispose);

          final RenderMarkdownStreamingCanvas canvas =
              await _pumpStreamingCanvasTable(
                tester,
                payload: payload,
                width: viewportWidth,
                theme: theme,
                textDirection: dir,
              );

          final List<double> colWidths = canvas.debugTableColumnWidths(0);
          final List<double> rowHeights = canvas.debugTableRowHeights(0);
          final ({
            double totalWidth,
            double gridHeight,
            double height,
            bool hasHorizontalOverflow,
          })
          metrics = canvas.debugTableMetrics(0)!;
          expect(colWidths, hasLength(3));
          expect(rowHeights, hasLength(2));
          expect(colWidths[0], lessThan(colWidths[1]));
          expect(colWidths[1], lessThan(colWidths[2]));
          expect(metrics.totalWidth, lessThan(viewportWidth));
          expect(metrics.hasHorizontalOverflow, isFalse);

          final double totalWidth = metrics.totalWidth;
          final double tx = isRtl ? viewportWidth - totalWidth : 0.0;
          final double acc0 = colWidths[0];
          final double acc1 = colWidths[0] + colWidths[1];
          final double divider0 = isRtl ? tx + totalWidth - acc0 : tx + acc0;
          final double divider1 = isRtl ? tx + totalWidth - acc1 : tx + acc1;

          final _TablePaintRecorder recorder = _TablePaintRecorder();
          canvas.debugPaintDirect(recorder);

          final List<({Offset p1, Offset p2})> verticalLines = recorder.lines
              .where(
                (({Offset p1, Offset p2}) l) =>
                    (l.p1.dx - l.p2.dx).abs() < 1e-6 &&
                    (l.p1.dy - l.p2.dy).abs() > 1e-6,
              )
              .toList();

          final double row0Bottom = rowHeights[0];
          final double row1Bottom = row0Bottom + rowHeights[1];

          final List<({Offset p1, Offset p2})> row0Dividers = verticalLines
              .where((({Offset p1, Offset p2}) l) {
                return overlapsVerticalInterval(l, 0.0, row0Bottom);
              })
              .toList();
          expect(
            row0Dividers.where(
              (({Offset p1, Offset p2}) l) => (l.p1.dx - divider0).abs() < 1.0,
            ),
            isEmpty,
            reason: '$dir spanned boundary must have no divider in row 0',
          );
          expect(row0Dividers, hasLength(1), reason: '$dir row 0 dividers');
          expect(
            row0Dividers.single.p1.dx,
            closeTo(divider1, 1e-6),
            reason: '$dir row 0 unspanned divider x',
          );
          expect(
            math.min(row0Dividers.single.p1.dy, row0Dividers.single.p2.dy),
            closeTo(0.0, 1e-6),
          );
          expect(
            math.max(row0Dividers.single.p1.dy, row0Dividers.single.p2.dy),
            closeTo(row0Bottom, 1e-6),
          );

          final List<({Offset p1, Offset p2})> row1Dividers = verticalLines
              .where((({Offset p1, Offset p2}) l) {
                return overlapsVerticalInterval(l, row0Bottom, row1Bottom);
              })
              .toList();
          expect(row1Dividers, hasLength(2), reason: '$dir row 1 dividers');
          expect(
            row1Dividers[0].p1.dx,
            closeTo(divider0, 1e-6),
            reason: '$dir row 1 divider 0 x',
          );
          expect(
            row1Dividers[1].p1.dx,
            closeTo(divider1, 1e-6),
            reason: '$dir row 1 divider 1 x',
          );
          for (final ({Offset p1, Offset p2}) seg in row1Dividers) {
            expect(math.min(seg.p1.dy, seg.p2.dy), closeTo(row0Bottom, 1e-6));
            expect(math.max(seg.p1.dy, seg.p2.dy), closeTo(row1Bottom, 1e-6));
          }

          final ({
            String plainText,
            InlineSpan? span,
            Offset offset,
            double width,
            int lineCount,
          })
          bannerRun = canvas.debugTextRuns.firstWhere(
            (r) => r.plainText == 'Banner',
          );
          final double spanW = colWidths[0] + colWidths[1];
          final double spanColLeft = isRtl ? tx + totalWidth - spanW : tx;
          final double expectedBannerDx =
              spanColLeft +
              cellPadH +
              (isRtl
                  ? math.max(0.0, spanW - twoCellPadH - bannerRun.width)
                  : 0.0);
          expect(
            bannerRun.offset.dx,
            closeTo(expectedBannerDx, 1e-6),
            reason: '$dir spanning cell text dx',
          );
        }
      },
    );

    // Mutations that must redden this test:
    // 1. Deleting the cell-level `if (cell.alignment != TableAlignment.none)`
    //    return in `_layoutTable` lets `alignments[0]` (right) override the
    //    explicit left-aligned cell.
    // 2. Deleting the `if (span > 1)` alignment branch in `_layoutTable` lets
    //    `alignments[0]` (right) override both the centered `colspan: 2` HTML
    //    header cell and the unaligned `colspan: 2` body cell.
    testWidgets(
      'streaming canvas table resolves cell alignment, spanning th centering, and spanning td none',
      (WidgetTester tester) async {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(1200.0, 800.0);
        addTearDown(tester.view.reset);

        const MarkdownThemeData theme = MarkdownThemeData.light();
        const double viewportWidth = 900.0;
        final double cellPadH = theme.tableMetrics.cellPaddingHorizontal;
        final double twoCellPadH = cellPadH * 2.0;

        final TableNode table = TableNode(
          blockId: 'align-resolve',
          alignments: const <TableAlignment>[
            TableAlignment.right,
            TableAlignment.left,
            TableAlignment.center,
          ],
          headers: const <TableCellNode>[
            TableCellNode(
              children: <MarkdownInlineNode>[TextNode('ColumnZeroWideLabel')],
            ),
            TableCellNode(
              children: <MarkdownInlineNode>[TextNode('ColumnOneWideLabel')],
            ),
            TableCellNode(
              children: <MarkdownInlineNode>[TextNode('ColumnTwoWideLabel')],
            ),
          ],
          rows: <List<TableCellNode>>[
            const <TableCellNode>[
              TableCellNode(
                alignment: TableAlignment.left,
                children: <MarkdownInlineNode>[TextNode('L')],
              ),
              TableCellNode(children: <MarkdownInlineNode>[TextNode('C1')]),
              TableCellNode(children: <MarkdownInlineNode>[TextNode('C2')]),
            ],
            <TableCellNode>[
              createFrozenTableCellNode(
                children: const <MarkdownInlineNode>[TextNode('TH')],
                alignment: TableAlignment.none,
                span: SourceSpan.zero,
                colspan: 2,
                isHtmlHeaderCell: true,
              ),
              const TableCellNode(
                children: <MarkdownInlineNode>[TextNode('R1C2')],
              ),
            ],
            const <TableCellNode>[
              TableCellNode(
                colspan: 2,
                children: <MarkdownInlineNode>[TextNode('TD')],
              ),
              TableCellNode(children: <MarkdownInlineNode>[TextNode('R2C2')]),
            ],
          ],
        );

        final ValueNotifier<MarkdownStreamingCanvasPayload> payload =
            ValueNotifier<MarkdownStreamingCanvasPayload>(
              MarkdownStreamingCanvasPayload(
                document: MarkdownDocument(
                  source: '',
                  blocks: <MarkdownBlockNode>[table],
                ),
                themeOverride: theme,
                padding: EdgeInsets.zero,
                showFrontmatter: false,
                revision: 1,
              ),
            );
        addTearDown(payload.dispose);

        final RenderMarkdownStreamingCanvas canvas =
            await _pumpStreamingCanvasTable(
              tester,
              payload: payload,
              width: viewportWidth,
              theme: theme,
            );

        final List<double> colWidths = canvas.debugTableColumnWidths(0);
        final double spanW = colWidths[0] + colWidths[1];
        final runs = canvas.debugTextRuns;

        final runL = runs.firstWhere((r) => r.plainText == 'L');
        final runTh = runs.firstWhere((r) => r.plainText == 'TH');
        final runTd = runs.firstWhere((r) => r.plainText == 'TD');

        // Explicit cell.alignment == left wins over alignments[0] == right.
        expect(runL.offset.dx, closeTo(cellPadH, 1e-6));
        expect(colWidths[0] - twoCellPadH - runL.width, greaterThan(40.0));

        // colspan > 1 HTML <th> is centered across columns 0..1.
        final double expectedThDx =
            cellPadH + (spanW - twoCellPadH - runTh.width) * 0.5;
        expect(runTh.offset.dx, closeTo(expectedThDx, 1e-6));
        expect(runTh.offset.dx, greaterThan(cellPadH + 20.0));

        // colspan > 1 <td> resolves to TableAlignment.none (start = left in
        // LTR) even though alignments[0] is right.
        expect(runTd.offset.dx, closeTo(cellPadH, 1e-6));
      },
    );

    // Mutation that must redden this test: deleting the trailing-column
    // padding loop `while (nextCol < columnCount)` in `_layoutTable` leaves
    // columns 1 and 2 unanchored, sending all spanning excess to columns 1..2
    // instead of sharing it evenly across all three columns.
    testWidgets(
      'streaming canvas table pads ragged short rows so spanning excess matches widget layout',
      (WidgetTester tester) async {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(1200.0, 800.0);
        addTearDown(tester.view.reset);

        const MarkdownThemeData theme = MarkdownThemeData.light();
        const double viewportWidth = 900.0;
        const TableNode table = TableNode(
          blockId: 'ragged-span',
          alignments: <TableAlignment>[
            TableAlignment.none,
            TableAlignment.none,
            TableAlignment.none,
          ],
          headers: <TableCellNode>[],
          rows: <List<TableCellNode>>[
            <TableCellNode>[
              TableCellNode(children: <MarkdownInlineNode>[TextNode('A')]),
            ],
            <TableCellNode>[
              TableCellNode(
                colspan: 3,
                children: <MarkdownInlineNode>[
                  TextNode('Wide spanning row across three columns'),
                ],
              ),
            ],
          ],
        );
        final MarkdownDocument doc = MarkdownDocument(
          source: '',
          blocks: const <MarkdownBlockNode>[table],
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                child: Align(
                  alignment: Alignment.topLeft,
                  child: SizedBox(
                    width: viewportWidth,
                    child: MarkdownView.document(
                      document: doc,
                      theme: theme,
                      padding: EdgeInsets.zero,
                      scrollable: false,
                      selectable: false,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);

        final RenderMarkdownTable widgetTable = tester
            .renderObject<RenderMarkdownTable>(find.byType(MarkdownTable));
        final RenderBox cellA = widgetTable.firstChild!;
        final RenderBox pad1 = widgetTable.childAfter(cellA)!;
        final RenderBox pad2 = widgetTable.childAfter(pad1)!;
        final RenderBox spanCell = widgetTable.childAfter(pad2)!;
        expect(widgetTable.childAfter(spanCell), isNull);

        final double floor = math.max(0.0, theme.tableMetrics.minColumnWidth);
        final List<double> expectedWidths = resolveAutoTableColumnWidths(
          columnMin: <double>[
            math.max(floor, cellA.getMinIntrinsicWidth(double.infinity)),
            math.max(floor, pad1.getMinIntrinsicWidth(double.infinity)),
            math.max(floor, pad2.getMinIntrinsicWidth(double.infinity)),
          ],
          columnMax: <double>[
            math.max(floor, cellA.getMaxIntrinsicWidth(double.infinity)),
            math.max(floor, pad1.getMaxIntrinsicWidth(double.infinity)),
            math.max(floor, pad2.getMaxIntrinsicWidth(double.infinity)),
          ],
          spanning: <SpanningCell>[
            SpanningCell(
              firstColumn: 0,
              columnCount: 3,
              minContentWidth: spanCell.getMinIntrinsicWidth(double.infinity),
              maxContentWidth: spanCell.getMaxIntrinsicWidth(double.infinity),
              anchoredColumns: const <bool>[true, true, true],
            ),
          ],
          available: viewportWidth,
        );
        final List<double> widgetWidths = widgetTable.debugColumnWidths;
        final List<double> widgetHeights = widgetTable.debugRowHeights;
        for (int c = 0; c < 3; c++) {
          expect(widgetWidths[c], closeTo(expectedWidths[c], 1e-6));
        }

        final ValueNotifier<MarkdownStreamingCanvasPayload> payload =
            ValueNotifier<MarkdownStreamingCanvasPayload>(
              MarkdownStreamingCanvasPayload(
                document: doc,
                themeOverride: theme,
                padding: EdgeInsets.zero,
                showFrontmatter: false,
                revision: 1,
              ),
            );
        addTearDown(payload.dispose);

        final RenderMarkdownStreamingCanvas canvas =
            await _pumpStreamingCanvasTable(
              tester,
              payload: payload,
              width: viewportWidth,
              theme: theme,
            );

        final List<double> canvasWidths = canvas.debugTableColumnWidths(0);
        final List<double> canvasHeights = canvas.debugTableRowHeights(0);
        expect(canvasWidths, hasLength(3));
        for (int c = 0; c < 3; c++) {
          expect(canvasWidths[c], closeTo(expectedWidths[c], 1e-6));
          expect(canvasWidths[c], closeTo(widgetWidths[c], 1e-6));
        }
        expect(
          canvasWidths[0],
          greaterThan(cellA.getMaxIntrinsicWidth(double.infinity) + 40.0),
        );
        expect(canvasHeights, hasLength(widgetHeights.length));
        for (int r = 0; r < widgetHeights.length; r++) {
          expect(canvasHeights[r], closeTo(widgetHeights[r], 1e-6));
        }
      },
    );

    // Mutations that must redden this test:
    // 1. Deleting `rawTableCellIsHtmlHeader` from `_sameCanvasBlock` (header
    //    or row loop) reuses the prior layout when a `colspan: 2` td becomes a
    //    th on the same `blockId`.
    // 2. Deleting `cached.col == col`, `cached.colspan == span`,
    //    `cached.isHeader == isHeaderRow`, or `cached.alignment == align` from
    //    `_layoutTable`'s `_TableCellCache` reuse condition (or
    //    `cached.alignment == align` from its `TextPainter` reuse check)
    //    leaves stale column offset, span width, header font weight, or
    //    wrapped-line text alignment.
    testWidgets(
      'streaming canvas table in-place updates on one blockId invalidate html header, colspan, col, header promotion, and alignment',
      (WidgetTester tester) async {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(1200.0, 800.0);
        addTearDown(tester.view.reset);

        const MarkdownThemeData theme = MarkdownThemeData.light();
        final double cellPadH = theme.tableMetrics.cellPaddingHorizontal;
        final double twoCellPadH = cellPadH * 2.0;

        // 1. In-place td -> th update on the same blockId in both row and
        // header loops of _sameCanvasBlock.
        final List<TableCellNode> wideRow = const <TableCellNode>[
          TableCellNode(
            children: <MarkdownInlineNode>[TextNode('WideColumnZero')],
          ),
          TableCellNode(
            children: <MarkdownInlineNode>[TextNode('WideColumnOne')],
          ),
          TableCellNode(children: <MarkdownInlineNode>[TextNode('C2')]),
        ];
        final TableNode tdTable = TableNode(
          blockId: 'html-header-swap',
          alignments: const <TableAlignment>[
            TableAlignment.none,
            TableAlignment.none,
            TableAlignment.none,
          ],
          headers: const <TableCellNode>[
            TableCellNode(
              colspan: 2,
              children: <MarkdownInlineNode>[TextNode('Hspan')],
            ),
            TableCellNode(children: <MarkdownInlineNode>[TextNode('HEnd')]),
          ],
          rows: <List<TableCellNode>>[
            const <TableCellNode>[
              TableCellNode(
                colspan: 2,
                children: <MarkdownInlineNode>[TextNode('Bspan')],
              ),
              TableCellNode(children: <MarkdownInlineNode>[TextNode('BEnd')]),
            ],
            wideRow,
          ],
        );
        final ValueNotifier<MarkdownStreamingCanvasPayload> htmlPayload =
            ValueNotifier<MarkdownStreamingCanvasPayload>(
              MarkdownStreamingCanvasPayload(
                document: MarkdownDocument(
                  source: '',
                  blocks: <MarkdownBlockNode>[tdTable],
                ),
                themeOverride: theme,
                padding: EdgeInsets.zero,
                showFrontmatter: false,
                revision: 1,
              ),
            );
        addTearDown(htmlPayload.dispose);

        final RenderMarkdownStreamingCanvas htmlCanvas =
            await _pumpStreamingCanvasTable(
              tester,
              payload: htmlPayload,
              width: 900.0,
              theme: theme,
            );
        final List<double> htmlWidths = htmlCanvas.debugTableColumnWidths(0);
        final double htmlSpanW = htmlWidths[0] + htmlWidths[1];
        expect(
          htmlCanvas.debugTextRuns
              .firstWhere((r) => r.plainText == 'Bspan')
              .offset
              .dx,
          closeTo(cellPadH, 1e-6),
        );
        expect(
          htmlCanvas.debugTextRuns
              .firstWhere((r) => r.plainText == 'Hspan')
              .offset
              .dx,
          closeTo(cellPadH, 1e-6),
        );

        // Replace body row td with th on the same blockId.
        final TableNode bodyThTable = TableNode(
          blockId: 'html-header-swap',
          alignments: tdTable.alignments,
          headers: tdTable.headers,
          rows: <List<TableCellNode>>[
            <TableCellNode>[
              createFrozenTableCellNode(
                children: const <MarkdownInlineNode>[TextNode('Bspan')],
                alignment: TableAlignment.none,
                span: SourceSpan.zero,
                colspan: 2,
                isHtmlHeaderCell: true,
              ),
              const TableCellNode(
                children: <MarkdownInlineNode>[TextNode('BEnd')],
              ),
            ],
            wideRow,
          ],
        );
        htmlPayload.value = MarkdownStreamingCanvasPayload(
          document: MarkdownDocument(
            source: '',
            blocks: <MarkdownBlockNode>[bodyThTable],
          ),
          themeOverride: theme,
          padding: EdgeInsets.zero,
          showFrontmatter: false,
          revision: 2,
        );
        await tester.pump();
        expect(tester.takeException(), isNull);

        final bSpanAfter = htmlCanvas.debugTextRuns.firstWhere(
          (r) => r.plainText == 'Bspan',
        );
        final double expectedBSpanDx =
            cellPadH + (htmlSpanW - twoCellPadH - bSpanAfter.width) * 0.5;
        expect(bSpanAfter.offset.dx, closeTo(expectedBSpanDx, 1e-6));
        expect(bSpanAfter.offset.dx, greaterThan(cellPadH + 20.0));
        expect(
          htmlCanvas.debugTextRuns
              .firstWhere((r) => r.plainText == 'Hspan')
              .offset
              .dx,
          closeTo(cellPadH, 1e-6),
        );

        // Replace header row td with th on the same blockId.
        final TableNode bothThTable = TableNode(
          blockId: 'html-header-swap',
          alignments: tdTable.alignments,
          headers: <TableCellNode>[
            createFrozenTableCellNode(
              children: const <MarkdownInlineNode>[TextNode('Hspan')],
              alignment: TableAlignment.none,
              span: SourceSpan.zero,
              colspan: 2,
              isHtmlHeaderCell: true,
            ),
            const TableCellNode(
              children: <MarkdownInlineNode>[TextNode('HEnd')],
            ),
          ],
          rows: bodyThTable.rows,
        );
        htmlPayload.value = MarkdownStreamingCanvasPayload(
          document: MarkdownDocument(
            source: '',
            blocks: <MarkdownBlockNode>[bothThTable],
          ),
          themeOverride: theme,
          padding: EdgeInsets.zero,
          showFrontmatter: false,
          revision: 3,
        );
        await tester.pump();
        expect(tester.takeException(), isNull);

        final hSpanAfter = htmlCanvas.debugTextRuns.firstWhere(
          (r) => r.plainText == 'Hspan',
        );
        final double expectedHSpanDx =
            cellPadH + (htmlSpanW - twoCellPadH - hSpanAfter.width) * 0.5;
        expect(hSpanAfter.offset.dx, closeTo(expectedHSpanDx, 1e-6));
        expect(hSpanAfter.offset.dx, greaterThan(cellPadH + 20.0));

        // 2. In-place colspan and column-index shift on the same blockId
        // (exercises cached.colspan == span and cached.col == col).
        final TableNode preShiftTable = const TableNode(
          blockId: 'colspan-col-shift',
          alignments: <TableAlignment>[
            TableAlignment.none,
            TableAlignment.none,
            TableAlignment.none,
          ],
          headers: <TableCellNode>[],
          rows: <List<TableCellNode>>[
            <TableCellNode>[
              TableCellNode(
                alignment: TableAlignment.right,
                children: <MarkdownInlineNode>[TextNode('A')],
              ),
              TableCellNode(children: <MarkdownInlineNode>[TextNode('B')]),
              TableCellNode(children: <MarkdownInlineNode>[TextNode('C')]),
            ],
            <TableCellNode>[
              TableCellNode(
                children: <MarkdownInlineNode>[TextNode('ColZeroWideText')],
              ),
              TableCellNode(
                children: <MarkdownInlineNode>[TextNode('ColOneWideText')],
              ),
              TableCellNode(
                children: <MarkdownInlineNode>[TextNode('ColTwoWideText')],
              ),
            ],
          ],
        );
        final ValueNotifier<MarkdownStreamingCanvasPayload> shiftPayload =
            ValueNotifier<MarkdownStreamingCanvasPayload>(
              MarkdownStreamingCanvasPayload(
                document: MarkdownDocument(
                  source: '',
                  blocks: <MarkdownBlockNode>[preShiftTable],
                ),
                themeOverride: theme,
                padding: EdgeInsets.zero,
                showFrontmatter: false,
                revision: 1,
              ),
            );
        addTearDown(shiftPayload.dispose);

        final RenderMarkdownStreamingCanvas shiftCanvas =
            await _pumpStreamingCanvasTable(
              tester,
              payload: shiftPayload,
              width: 900.0,
              theme: theme,
            );
        final TableNode postShiftTable = TableNode(
          blockId: 'colspan-col-shift',
          alignments: preShiftTable.alignments,
          headers: const <TableCellNode>[],
          rows: <List<TableCellNode>>[
            const <TableCellNode>[
              TableCellNode(
                alignment: TableAlignment.right,
                colspan: 2,
                children: <MarkdownInlineNode>[TextNode('A')],
              ),
              TableCellNode(children: <MarkdownInlineNode>[TextNode('B')]),
            ],
            preShiftTable.rows[1],
          ],
        );
        shiftPayload.value = MarkdownStreamingCanvasPayload(
          document: MarkdownDocument(
            source: '',
            blocks: <MarkdownBlockNode>[postShiftTable],
          ),
          themeOverride: theme,
          padding: EdgeInsets.zero,
          showFrontmatter: false,
          revision: 2,
        );
        await tester.pump();
        expect(tester.takeException(), isNull);

        final List<double> shiftWidths = shiftCanvas.debugTableColumnWidths(0);
        final shiftMetrics = shiftCanvas.debugTableCellLayoutMetrics(0);
        expect(shiftMetrics[0][0].colspan, 2);
        expect(shiftMetrics[0][1].col, 2);

        final runA = shiftCanvas.debugTextRuns.firstWhere(
          (r) => r.plainText == 'A',
        );
        final runB = shiftCanvas.debugTextRuns.firstWhere(
          (r) => r.plainText == 'B',
        );
        final double spanAB = shiftWidths[0] + shiftWidths[1];
        expect(
          runA.offset.dx,
          closeTo(cellPadH + (spanAB - twoCellPadH - runA.width), 1e-6),
        );
        expect(runB.offset.dx, closeTo(spanAB + cellPadH, 1e-6));

        // 3. In-place headerless-to-headered promotion on the same blockId
        // (exercises cached.isHeader == isHeaderRow).
        final TableNode headerlessTable = const TableNode(
          blockId: 'header-promote',
          alignments: <TableAlignment>[
            TableAlignment.none,
            TableAlignment.none,
          ],
          headers: <TableCellNode>[],
          rows: <List<TableCellNode>>[
            <TableCellNode>[
              TableCellNode(children: <MarkdownInlineNode>[TextNode('Title')]),
              TableCellNode(children: <MarkdownInlineNode>[TextNode('Value')]),
            ],
            <TableCellNode>[
              TableCellNode(children: <MarkdownInlineNode>[TextNode('r1c0')]),
              TableCellNode(children: <MarkdownInlineNode>[TextNode('r1c1')]),
            ],
          ],
        );
        final ValueNotifier<MarkdownStreamingCanvasPayload> promoPayload =
            ValueNotifier<MarkdownStreamingCanvasPayload>(
              MarkdownStreamingCanvasPayload(
                document: MarkdownDocument(
                  source: '',
                  blocks: <MarkdownBlockNode>[headerlessTable],
                ),
                themeOverride: theme,
                padding: EdgeInsets.zero,
                showFrontmatter: false,
                revision: 1,
              ),
            );
        addTearDown(promoPayload.dispose);

        final RenderMarkdownStreamingCanvas promoCanvas =
            await _pumpStreamingCanvasTable(
              tester,
              payload: promoPayload,
              width: 600.0,
              theme: theme,
            );
        final titleBefore = promoCanvas.debugTextRuns.firstWhere(
          (r) => r.plainText == 'Title',
        );
        expect(
          (titleBefore.span! as TextSpan).style!.fontWeight,
          bodyRunFontWeight,
        );

        final TableNode headeredTable = TableNode(
          blockId: 'header-promote',
          alignments: headerlessTable.alignments,
          headers: headerlessTable.rows[0],
          rows: <List<TableCellNode>>[headerlessTable.rows[1]],
        );
        promoPayload.value = MarkdownStreamingCanvasPayload(
          document: MarkdownDocument(
            source: '',
            blocks: <MarkdownBlockNode>[headeredTable],
          ),
          themeOverride: theme,
          padding: EdgeInsets.zero,
          showFrontmatter: false,
          revision: 2,
        );
        await tester.pump();
        expect(tester.takeException(), isNull);

        final titleAfter = promoCanvas.debugTextRuns.firstWhere(
          (r) => r.plainText == 'Title',
        );
        expect(
          (titleAfter.span! as TextSpan).style!.fontWeight,
          tableHeaderFontWeight,
        );

        // 4. In-place alignment update on the same blockId for both a
        // single-line cell (exercises cached.alignment == align on cache reuse)
        // and a wrapped 2-line cell (exercises cached.alignment == align on
        // TextPainter reuse).
        TableNode makeAlignmentTable(TableAlignment cellAlign) => TableNode(
          blockId: 'align-inplace',
          alignments: const <TableAlignment>[
            TableAlignment.none,
            TableAlignment.none,
          ],
          headers: const <TableCellNode>[
            TableCellNode(children: <MarkdownInlineNode>[TextNode('H0')]),
            TableCellNode(children: <MarkdownInlineNode>[TextNode('H1')]),
          ],
          rows: <List<TableCellNode>>[
            <TableCellNode>[
              TableCellNode(
                alignment: cellAlign,
                children: const <MarkdownInlineNode>[
                  TextNode('LongToken123456 x'),
                ],
              ),
              const TableCellNode(
                children: <MarkdownInlineNode>[
                  TextNode('VeryLongSecondColumnUnbreakableWord'),
                ],
              ),
            ],
            const <TableCellNode>[
              TableCellNode(
                children: <MarkdownInlineNode>[TextNode('LongToken1234567')],
              ),
              TableCellNode(children: <MarkdownInlineNode>[TextNode('b')]),
            ],
            <TableCellNode>[
              TableCellNode(
                alignment: cellAlign,
                children: const <MarkdownInlineNode>[TextNode('y')],
              ),
              const TableCellNode(
                children: <MarkdownInlineNode>[TextNode('c')],
              ),
            ],
          ],
        );

        final ValueNotifier<MarkdownStreamingCanvasPayload> alignPayload =
            ValueNotifier<MarkdownStreamingCanvasPayload>(
              MarkdownStreamingCanvasPayload(
                document: MarkdownDocument(
                  source: '',
                  blocks: <MarkdownBlockNode>[
                    makeAlignmentTable(TableAlignment.left),
                  ],
                ),
                themeOverride: theme,
                padding: EdgeInsets.zero,
                showFrontmatter: false,
                revision: 1,
              ),
            );
        addTearDown(alignPayload.dispose);

        final RenderMarkdownStreamingCanvas alignCanvas =
            await _pumpStreamingCanvasTable(
              tester,
              payload: alignPayload,
              width: 400.0,
              theme: theme,
            );
        final List<double> alignWidths = alignCanvas.debugTableColumnWidths(0);
        final double innerW0 = alignWidths[0] - twoCellPadH;
        final runYBefore = alignCanvas.debugTextRuns.firstWhere(
          (r) => r.plainText == 'y',
        );
        final runWrapBefore = alignCanvas.debugTextRuns.firstWhere(
          (r) => r.plainText == 'LongToken123456 x',
        );
        expect(runYBefore.offset.dx, closeTo(cellPadH, 1e-6));
        expect(runWrapBefore.lineCount, 2);

        final Locale? alignLocale = Localizations.maybeLocaleOf(
          tester.element(find.byType(MarkdownStreamingCanvasLeaf)),
        );
        final TextPainter refLeft = TextPainter(
          text: runWrapBefore.span,
          textAlign: TextAlign.left,
          textDirection: TextDirection.ltr,
          locale: alignLocale,
        )..layout(maxWidth: innerW0);
        addTearDown(refLeft.dispose);
        final List<ui.LineMetrics> refLeftLines = refLeft.computeLineMetrics();
        expect(refLeftLines, hasLength(2));

        final _TablePaintRecorder beforeRec = _TablePaintRecorder();
        alignCanvas.debugPaintDirect(beforeRec);
        final wrappedBefore = beforeRec.paragraphs
            .where((p) => p.lines.length == 2)
            .single;
        expect(
          wrappedBefore.lines[1].left,
          closeTo(refLeftLines[1].left, 1e-6),
        );
        expect(wrappedBefore.lines[1].left, lessThan(1.0));

        alignPayload.value = MarkdownStreamingCanvasPayload(
          document: MarkdownDocument(
            source: '',
            blocks: <MarkdownBlockNode>[
              makeAlignmentTable(TableAlignment.right),
            ],
          ),
          themeOverride: theme,
          padding: EdgeInsets.zero,
          showFrontmatter: false,
          revision: 2,
        );
        await tester.pump();
        expect(tester.takeException(), isNull);

        final runYAfter = alignCanvas.debugTextRuns.firstWhere(
          (r) => r.plainText == 'y',
        );
        final runWrapAfter = alignCanvas.debugTextRuns.firstWhere(
          (r) => r.plainText == 'LongToken123456 x',
        );
        expect(
          runYAfter.offset.dx,
          closeTo(cellPadH + (innerW0 - runYAfter.width), 1e-6),
        );
        expect(runYAfter.offset.dx, greaterThan(cellPadH + 40.0));
        expect(runWrapAfter.lineCount, 2);

        final TextPainter refRight = TextPainter(
          text: runWrapAfter.span,
          textAlign: TextAlign.right,
          textDirection: TextDirection.ltr,
          locale: alignLocale,
        )..layout(maxWidth: innerW0);
        addTearDown(refRight.dispose);
        final List<ui.LineMetrics> refRightLines = refRight
            .computeLineMetrics();
        expect(refRightLines, hasLength(2));

        final _TablePaintRecorder afterRec = _TablePaintRecorder();
        alignCanvas.debugPaintDirect(afterRec);
        final wrappedAfter = afterRec.paragraphs
            .where((p) => p.lines.length == 2)
            .single;
        expect(
          wrappedAfter.lines[1].left,
          closeTo(refRightLines[1].left, 1e-6),
        );
        expect(wrappedAfter.lines[1].left, greaterThan(innerW0 * 0.5));
      },
    );
  });

  group('single-column table image boxes and alt-driven placeholders', () {
    const double tableHostWidth = 900.0;
    const double cellInnerWidth = tableHostWidth - 2 * 12.0; // 876.0
    const Color sentinelFill = Color(0xFF1A2B3C);
    const MarkdownThemeData themedFill = MarkdownThemeData.light(
      imageBackground: sentinelFill,
    );

    // Mutations that must fail this test:
    // - keeping attribute ratio after decode on relative images ((a) becomes
    //   876 x 583.85 instead of 876 x 876);
    // - using natural ratio after decode on fill-form images ((e) becomes
    //   876 x 876 and (f) becomes 876 x 1333);
    // - painting fill on every image ((a) paints it) or on none ((e) omits it);
    // - painting fill on height-only external URL ((g) paints it);
    // - deciding fill by http(s) scheme alone ((i) and (j) paint it);
    // - lower-casing the host compare ((h) omits fill) or path compare ((i)
    //   paints fill);
    // - treating height as fixed height ((a) gives 876 x 1333, (b) 876 x 1600);
    // - failing to shrink width when height alone binds ((c) gives 876 x 1600);
    // - skipping the 2000 clamp ((d) gives 876 x 1600).
    testWidgets(
      'single-column table image boxes match GitHub file-view sizing and host rules across cases (a)-(k)',
      (WidgetTester tester) async {
        addTearDown(_clearImageCache);
        final Uint8List square2400 = _makePngBytes(2400, 2400);
        final Uint8List tall2400x4800 = _makePngBytes(2400, 4800);
        final double attrRatioHeight = cellInnerWidth * (1333.0 / 2000.0);
        final double radius = themedFill.chromeMetrics.cardBorderRadius;

        Future<
          ({
            RenderPercentSizedImage imageBox,
            RenderMarkdownTable table,
            RenderHorizontalOverflowBox overflow,
            Future<void> Function() completeDecode,
          })
        >
        pumpControlledTableImage({
          required String imgTag,
          required Uint8List bytes,
        }) async {
          _clearImageCache();
          await tester.pumpWidget(const SizedBox.shrink());
          final Completer<ImageInfo> pending = Completer<ImageInfo>();
          final OneFrameImageStreamCompleter stream =
              OneFrameImageStreamCompleter(pending.future);
          await _pumpTableView(
            tester,
            '| H |\n| --- |\n| $imgTag |\n',
            width: tableHostWidth,
            theme: themedFill,
            delegates: MarkdownBuilderDelegates(
              imageRequestBuilder:
                  (BuildContext context, MarkdownImageRequest request) =>
                      sizeMarkdownImage(
                        request.node,
                        Image(
                          image: _ControlledTableImageProvider(stream),
                          fit: markdownImageFit(request.node),
                        ),
                        theme: themedFill,
                      ),
            ),
          );
          expect(tester.takeException(), isNull, reason: imgTag);
          return (
            imageBox: tester.renderObject<RenderPercentSizedImage>(
              find.byType(MarkdownPercentSizedImage),
            ),
            table: tester.renderObject<RenderMarkdownTable>(
              find.byType(MarkdownTable),
            ),
            overflow: tester.renderObject<RenderHorizontalOverflowBox>(
              find.byType(MarkdownHorizontalOverflowBox),
            ),
            completeDecode: () async {
              final ui.Image decoded = await tester.runAsync(() async {
                final ui.Codec codec = await ui.instantiateImageCodec(bytes);
                try {
                  final ui.FrameInfo frame = await codec.getNextFrame();
                  return frame.image;
                } finally {
                  codec.dispose();
                }
              }) as ui.Image;
              pending.complete(ImageInfo(image: decoded));
              // Flush the Completer microtask so Image schedules a rebuild,
              // then pump the scheduled frame.
              await tester.pump();
              await tester.pump();
            },
          );
        }

        Future<
          ({
            RenderPercentSizedImage imageBox,
            RenderMarkdownTable table,
            RenderHorizontalOverflowBox overflow,
          })
        >
        pumpTableImage({
          required String imgTag,
          required Uint8List bytes,
        }) async {
          _clearImageCache();
          await tester.pumpWidget(const SizedBox.shrink());
          await _pumpTableView(
            tester,
            '| H |\n| --- |\n| $imgTag |\n',
            width: tableHostWidth,
            theme: themedFill,
            delegates: MarkdownBuilderDelegates(
              imageRequestBuilder:
                  (BuildContext context, MarkdownImageRequest request) =>
                      sizeMarkdownImage(
                        request.node,
                        Image.memory(
                          Uint8List.fromList(bytes),
                          fit: markdownImageFit(request.node),
                        ),
                        theme: themedFill,
                      ),
            ),
          );
          await _precacheMountedImages(tester);
          expect(tester.takeException(), isNull, reason: imgTag);
          return (
            imageBox: tester.renderObject<RenderPercentSizedImage>(
              find.byType(MarkdownPercentSizedImage),
            ),
            table: tester.renderObject<RenderMarkdownTable>(
              find.byType(MarkdownTable),
            ),
            overflow: tester.renderObject<RenderHorizontalOverflowBox>(
              find.byType(MarkdownHorizontalOverflowBox),
            ),
          );
        }

        // (a) Relative 2400x2400 with width="2400" height="1600": attribute
        // ratio before decode, natural ratio W x W after decode, no fill.
        final varA = await pumpControlledTableImage(
          imgTag: '<img src="img/a.png" width="2400" height="1600">',
          bytes: square2400,
        );
        expect(varA.overflow.debugIsOverflowing, isFalse);
        expect(varA.imageBox.size.width, closeTo(cellInnerWidth, 1e-2));
        expect(varA.imageBox.size.height, closeTo(attrRatioHeight, 1e-2));
        expect(varA.imageBox, isNot(paints..rrect(color: sentinelFill)));

        await varA.completeDecode();
        expect(varA.overflow.debugIsOverflowing, isFalse);
        expect(varA.imageBox.size.width, closeTo(cellInnerWidth, 1e-2));
        expect(varA.imageBox.size.height, closeTo(cellInnerWidth, 1e-2));
        expect(varA.imageBox, isNot(paints..rrect(color: sentinelFill)));

        // (b) Relative 2400x2400 with height="1600": W x W, no fill.
        final varB = await pumpTableImage(
          imgTag: '<img src="img/b.png" height="1600">',
          bytes: square2400,
        );
        expect(varB.overflow.debugIsOverflowing, isFalse);
        expect(varB.imageBox.size.width, closeTo(cellInnerWidth, 1e-2));
        expect(varB.imageBox.size.height, closeTo(cellInnerWidth, 1e-2));
        expect(varB.imageBox, isNot(paints..rrect(color: sentinelFill)));

        // (c) Relative 2400x4800 with height="1600": 800 x 1600, maxIntrinsic
        // 800, table width 824, no fill.
        final varC = await pumpTableImage(
          imgTag: '<img src="img/c.png" height="1600">',
          bytes: tall2400x4800,
        );
        expect(varC.overflow.debugIsOverflowing, isFalse);
        expect(
          varC.imageBox.getMaxIntrinsicWidth(double.infinity),
          closeTo(800.0, 1e-6),
        );
        expect(varC.imageBox.size.width, closeTo(800.0, 1e-2));
        expect(varC.imageBox.size.height, closeTo(1600.0, 1e-2));
        expect(varC.table.size.width, closeTo(824.0, 1e-2));
        expect(varC.imageBox, isNot(paints..rrect(color: sentinelFill)));

        // (d) Relative 2400x4800 with width="2400" height="1600": W x 1333,
        // contained, no fill.
        final varD = await pumpTableImage(
          imgTag: '<img src="img/d.png" width="2400" height="1600">',
          bytes: tall2400x4800,
        );
        expect(varD.overflow.debugIsOverflowing, isFalse);
        expect(varD.imageBox.size.width, closeTo(cellInnerWidth, 1e-2));
        expect(varD.imageBox.size.height, closeTo(1333.0, 1e-2));
        expect(tester.widget<Image>(find.byType(Image)).fit, BoxFit.contain);
        expect(varD.imageBox, isNot(paints..rrect(color: sentinelFill)));

        // (e) Fill-form 2400x2400 with width="2400" height="1600": attribute
        // ratio before and after decode on rounded effectiveImageBackground.
        final varE = await pumpControlledTableImage(
          imgTag: '<img src="https://example.invalid/x.png" width="2400" height="1600">',
          bytes: square2400,
        );
        expect(varE.overflow.debugIsOverflowing, isFalse);
        expect(varE.imageBox.size.width, closeTo(cellInnerWidth, 1e-2));
        expect(varE.imageBox.size.height, closeTo(attrRatioHeight, 1e-2));
        final RRect expectedRRectE = RRect.fromRectAndRadius(
          Offset.zero & varE.imageBox.size,
          Radius.circular(radius),
        );
        expect(
          varE.imageBox,
          paints
            ..rrect(rrect: expectedRRectE, color: sentinelFill)
            ..clipRRect(rrect: expectedRRectE),
        );
        await varE.completeDecode();
        expect(varE.imageBox.size.width, closeTo(cellInnerWidth, 1e-2));
        expect(varE.imageBox.size.height, closeTo(attrRatioHeight, 1e-2));
        expect(varE.imageBox, paints..rrect(color: sentinelFill));

        // (f) Fill-form 2400x4800 with width="2400" height="1600": attribute
        // ratio on fill, picture contained.
        final varF = await pumpTableImage(
          imgTag: '<img src="https://example.invalid/x.png" width="2400" height="1600">',
          bytes: tall2400x4800,
        );
        expect(varF.overflow.debugIsOverflowing, isFalse);
        expect(varF.imageBox.size.width, closeTo(cellInnerWidth, 1e-2));
        expect(varF.imageBox.size.height, closeTo(attrRatioHeight, 1e-2));
        expect(tester.widget<Image>(find.byType(Image)).fit, BoxFit.contain);
        expect(varF.imageBox, paints..rrect(color: sentinelFill));

        // (g) Fill-form URL 2400x4800 with height="1600" alone: 800 x 1600,
        // table width 824, no fill.
        final varG = await pumpTableImage(
          imgTag: '<img src="https://example.invalid/x.png" height="1600">',
          bytes: tall2400x4800,
        );
        expect(varG.overflow.debugIsOverflowing, isFalse);
        expect(varG.imageBox.size.width, closeTo(800.0, 1e-2));
        expect(varG.imageBox.size.height, closeTo(1600.0, 1e-2));
        expect(varG.table.size.width, closeTo(824.0, 1e-2));
        expect(varG.imageBox, isNot(paints..rrect(color: sentinelFill)));

        // (h) Uppercase host GitHub.com -> fill form, attribute ratio on fill.
        final varH = await pumpTableImage(
          imgTag:
              '<img src="https://GitHub.com/x.png" width="2400" height="1600">',
          bytes: square2400,
        );
        expect(varH.imageBox.size.width, closeTo(cellInnerWidth, 1e-2));
        expect(varH.imageBox.size.height, closeTo(attrRatioHeight, 1e-2));
        expect(varH.imageBox, paints..rrect(color: sentinelFill));

        // (i) Uppercase path USER-ATTACHMENTS -> non-fill, W x W, no fill.
        final varI = await pumpTableImage(
          imgTag: '<img src="https://github.com/USER-ATTACHMENTS/assets/x" width="2400" height="1600">',
          bytes: square2400,
        );
        expect(varI.imageBox.size.width, closeTo(cellInnerWidth, 1e-2));
        expect(varI.imageBox.size.height, closeTo(cellInnerWidth, 1e-2));
        expect(varI.imageBox, isNot(paints..rrect(color: sentinelFill)));

        // (j) Bare prefix /user-attachments/assets -> non-fill, W x W, no fill.
        final varJ = await pumpTableImage(
          imgTag: '<img src="https://github.com/user-attachments/assets" width="2400" height="1600">',
          bytes: square2400,
        );
        expect(varJ.imageBox.size.width, closeTo(cellInnerWidth, 1e-2));
        expect(varJ.imageBox.size.height, closeTo(cellInnerWidth, 1e-2));
        expect(varJ.imageBox, isNot(paints..rrect(color: sentinelFill)));

        // (k) Lowercase /user-attachments/assets/x -> fill form, attribute
        // ratio on fill.
        final varK = await pumpTableImage(
          imgTag: '<img src="https://github.com/user-attachments/assets/x" width="2400" height="1600">',
          bytes: square2400,
        );
        expect(varK.imageBox.size.width, closeTo(cellInnerWidth, 1e-2));
        expect(varK.imageBox.size.height, closeTo(attrRatioHeight, 1e-2));
        expect(varK.imageBox, paints..rrect(color: sentinelFill));
      },
    );

    // Mutations that must fail this test:
    // - keeping placeholders always compressible (no-alt table fits at 900);
    // - capping empty-alt placeholders at available width (876 instead of 2000);
    // - skipping the 2000 clamp on placeholders (2400 wide);
    // - sizing non-empty alt placeholders to attribute dimensions (alt="x"
    //   table overflows);
    // - omitting the fill behind a failed fill-form alt="x" card;
    // - trimming alt before the non-empty check (alt=" " gets 2000 x 1333 and
    //   overflows).
    testWidgets(
      'failed remote and refused local image placeholders size by alt and overflow tables only for empty alt with pixel width',
      (WidgetTester tester) async {
        addTearDown(_clearImageCache);
        final double radius = themedFill.chromeMetrics.cardBorderRadius;

        Future<
          ({
            RenderPercentSizedImage imageBox,
            RenderHorizontalOverflowBox overflow,
          })
        >
        pumpPlaceholderTable(String imgTag) async {
          _clearImageCache();
          await tester.pumpWidget(const SizedBox.shrink());
          await _pumpTableView(
            tester,
            '| H |\n| --- |\n| $imgTag |\n',
            width: tableHostWidth,
            theme: themedFill,
            delegates: const MarkdownBuilderDelegates(
              imagePolicy: MarkdownImagePolicy.load,
            ),
          );
          await _precacheMountedImages(tester);
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull, reason: imgTag);
          return (
            imageBox: tester.renderObject<RenderPercentSizedImage>(
              find.byType(MarkdownPercentSizedImage),
            ),
            overflow: tester.renderObject<RenderHorizontalOverflowBox>(
              find.byType(MarkdownHorizontalOverflowBox),
            ),
          );
        }

        // 1. Failed remote fill-form with width="2000" height="1333" and no
        // alt: 2000 x 1333 box, minIntrinsic 2000, painted on image fill under
        // cardBorderRadius, table overflows.
        final varEmpty = await pumpPlaceholderTable(
          '<img src="https://example.invalid/x.png" width="2000" height="1333">',
        );
        expect(varEmpty.imageBox.size.width, closeTo(2000.0, 1e-2));
        expect(varEmpty.imageBox.size.height, closeTo(1333.0, 1e-2));
        expect(
          varEmpty.imageBox.getMinIntrinsicWidth(double.infinity),
          closeTo(2000.0, 1e-6),
        );
        expect(varEmpty.overflow.debugIsOverflowing, isTrue);
        final RRect expectedEmptyRRect = RRect.fromRectAndRadius(
          Offset.zero & varEmpty.imageBox.size,
          Radius.circular(radius),
        );
        expect(
          varEmpty.imageBox,
          paints
            ..rrect(rrect: expectedEmptyRRect, color: sentinelFill)
            ..clipRRect(rrect: expectedEmptyRRect),
        );

        // 2. Failed remote with width="2400" height="1600" and no alt: clamped
        // to 2000 x 1333, table overflows.
        final varClamped = await pumpPlaceholderTable(
          '<img src="https://example.invalid/x.png" width="2400" height="1600">',
        );
        expect(varClamped.imageBox.size.width, closeTo(2000.0, 1e-2));
        expect(varClamped.imageBox.size.height, closeTo(1333.0, 1e-2));
        expect(
          varClamped.imageBox.getMinIntrinsicWidth(double.infinity),
          closeTo(2000.0, 1e-6),
        );
        expect(varClamped.overflow.debugIsOverflowing, isTrue);

        // 3. Refused local relative image with width="2000" height="1333"
        // alt="": 2000 x 1333 box, no image fill, table overflows.
        final varLocal = await pumpPlaceholderTable(
          '<img src="img/missing.png" width="2000" height="1333" alt="">',
        );
        expect(varLocal.imageBox.size.width, closeTo(2000.0, 1e-2));
        expect(varLocal.imageBox.size.height, closeTo(1333.0, 1e-2));
        expect(
          varLocal.imageBox.getMinIntrinsicWidth(double.infinity),
          closeTo(2000.0, 1e-6),
        );
        expect(varLocal.overflow.debugIsOverflowing, isTrue);
        expect(varLocal.imageBox, isNot(paints..rrect(color: sentinelFill)));

        // 4. Failed remote fill-form with width="2000" height="1333" alt="x":
        // compressible alt card, fill + rounded corners painted behind it,
        // table fits.
        final varAlt = await pumpPlaceholderTable(
          '<img src="https://example.invalid/x.png" width="2000" height="1333" alt="x">',
        );
        expect(varAlt.imageBox.size.width, lessThan(tableHostWidth));
        expect(varAlt.imageBox.getMinIntrinsicWidth(double.infinity), 0.0);
        expect(varAlt.overflow.debugIsOverflowing, isFalse);
        expect(find.text('x'), findsOneWidget);
        final RRect expectedAltRRect = RRect.fromRectAndRadius(
          Offset.zero & varAlt.imageBox.size,
          Radius.circular(radius),
        );
        expect(
          varAlt.imageBox,
          paints
            ..rrect(rrect: expectedAltRRect, color: sentinelFill)
            ..clipRRect(rrect: expectedAltRRect),
        );

        // 5. Failed remote fill-form with width="2000" height="1333" alt=" ":
        // 16 x 16 broken-image glyph alone with no visible text, table fits.
        final varSpace = await pumpPlaceholderTable(
          '<img src="https://example.invalid/x.png" width="2000" height="1333" alt=" ">',
        );
        expect(varSpace.imageBox.size, const Size(16.0, 16.0));
        expect(varSpace.imageBox.getMinIntrinsicWidth(double.infinity), 0.0);
        expect(varSpace.overflow.debugIsOverflowing, isFalse);
        expect(
          find.descendant(
            of: find.byType(MarkdownPercentSizedImage),
            matching: find.byType(Text),
          ),
          findsNothing,
        );
      },
    );
  });
}
