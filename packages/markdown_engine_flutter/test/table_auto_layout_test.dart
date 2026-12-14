// The automatic table layout column function: max-content widths when the
// columns fit, min-content widths at or below the sum of the minimums, and
// one shared interpolation between, with spanning cells distributing their
// excess over the columns they cover and the sum never above the available
// width in floating point.

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/inline_renderer.dart'
    show buildMarkdownImageWidget;
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/table_auto_layout.dart';

/// A 1 by 1 PNG as a data URL.
const String _png =
    'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADU'
    'lEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==';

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
    // An image's pixel width is its max-content width, never its
    // min-content width, so a table column shrinks an image to the
    // available width. Mutation: the engine's image box reports its child's
    // min intrinsic width -> the min is 2400 (1600 for the height-only
    // image, decoded at 1600 x 1600), and the column is that plus the
    // padding, wider than the available width.
    testWidgets('a wide image reports no min-content width and its column '
        'takes the available width', (WidgetTester tester) async {
      final ({double min, double max}) both = await _engineImageWidths(
        tester,
        const ImageNode(destination: _png, alt: '', width: 2400, height: 1600),
      );
      expect(both, (min: 0.0, max: 2400.0));
      expect(_imageColumns(<({double min, double max})>[both], 900), <double>[
        900,
      ]);

      final ({double min, double max}) heightOnly = await _engineImageWidths(
        tester,
        const ImageNode(destination: _png, alt: '', height: 1600),
      );
      expect(heightOnly, (min: 0.0, max: 1600.0));
      expect(
        _imageColumns(<({double min, double max})>[heightOnly], 900),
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
}
