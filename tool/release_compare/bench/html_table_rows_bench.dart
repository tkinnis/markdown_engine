import 'dart:io';

import 'package:flutter/material.dart' show MaterialApp, Scaffold;
import 'package:flutter/rendering.dart' show RenderProxyBox;
import 'package:flutter/scheduler.dart' show SchedulerBinding;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/table_span_layout.dart'
    show MarkdownSpanTable;

const int _warmupSamples = int.fromEnvironment(
  'HTML_TABLE_WARMUP',
  defaultValue: 5,
);
const int _timedSamples = int.fromEnvironment(
  'HTML_TABLE_SAMPLES',
  defaultValue: 31,
);
const String _shapeFilter = String.fromEnvironment('HTML_TABLE_SHAPE');
const int _widthFilter = int.fromEnvironment('HTML_TABLE_WIDTH');
const int _rowsFilter = int.fromEnvironment('HTML_TABLE_ROWS');

String _buildTwoColumnPlainHtmlTable(
  int bodyRowCount, {
  required bool withColspan,
}) {
  final StringBuffer out = StringBuffer()..writeln('<table>');
  if (withColspan) {
    out.writeln('  <caption>Latency Summary</caption>');
  }
  out.writeln('  <thead>');
  if (withColspan) {
    out.writeln(
      '    <tr><th colspan="2" align="center">Measurements</th></tr>',
    );
  } else {
    out.writeln(
      '    <tr><th align="left">Item</th><th align="right">Latency</th></tr>',
    );
  }
  out
    ..writeln('  </thead>')
    ..writeln('  <tbody>');
  for (int i = 1; i <= bodyRowCount; i++) {
    out.writeln(
      '    <tr><td align="left">Row $i</td><td align="right">$i ms</td></tr>',
    );
  }
  out
    ..writeln('  </tbody>')
    ..writeln('</table>');
  return out.toString();
}

String _buildSixColumnFormattedHtmlTable(
  int bodyRowCount, {
  required bool withColspan,
}) {
  final StringBuffer out = StringBuffer()
    ..writeln('<table>')
    ..writeln('  <thead>');
  if (withColspan) {
    out.writeln(
      '    <tr><th colspan="2">Component</th><th>Status</th>'
      '<th align="right">Latency</th><th>Reference</th><th>Notes</th></tr>',
    );
  } else {
    out.writeln(
      '    <tr><th>ID</th><th>Module</th><th>Status</th>'
      '<th align="right">Latency</th><th>Reference</th><th>Notes</th></tr>',
    );
  }
  out
    ..writeln('  </thead>')
    ..writeln('  <tbody>');
  for (int i = 1; i <= bodyRowCount; i++) {
    out.writeln(
      '    <tr>'
      '<td><code>R$i</code></td>'
      '<td><strong>core_$i</strong></td>'
      '<td>ok</td>'
      '<td align="right">${i % 97} ms</td>'
      '<td><a href="https://example.com/item/$i">doc-$i</a></td>'
      '<td>Inline <code>token_$i</code> entry</td>'
      '</tr>',
    );
  }
  out
    ..writeln('  </tbody>')
    ..writeln('</table>');
  return out.toString();
}

double _percentileSorted(List<double> sorted, double fraction) {
  if (sorted.isEmpty) {
    return 0.0;
  }
  final int index = ((sorted.length - 1) * fraction).round().clamp(
    0,
    sorted.length - 1,
  );
  return sorted[index];
}

double _medianSorted(List<double> sorted) {
  if (sorted.isEmpty) {
    return 0.0;
  }
  final int mid = sorted.length ~/ 2;
  if (sorted.length.isOdd) {
    return sorted[mid];
  }
  return (sorted[mid - 1] + sorted[mid]) * 0.5;
}

({double medianMs, double p95Ms}) _summarizeUs(List<double> samplesUs) {
  final List<double> sorted = List<double>.of(samplesUs)..sort();
  return (
    medianMs: _medianSorted(sorted) / 1000.0,
    p95Ms: _percentileSorted(sorted, 0.95) / 1000.0,
  );
}

final class _PhaseTimingProbe extends SingleChildRenderObjectWidget {
  const _PhaseTimingProbe({required this.onLayoutDone, required super.child});

  final VoidCallback onLayoutDone;

  @override
  _RenderPhaseTimingProbe createRenderObject(BuildContext context) =>
      _RenderPhaseTimingProbe(onLayoutDone: onLayoutDone);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderPhaseTimingProbe renderObject,
  ) {
    renderObject.onLayoutDone = onLayoutDone;
  }
}

final class _RenderPhaseTimingProbe extends RenderProxyBox {
  _RenderPhaseTimingProbe({required this.onLayoutDone});

  VoidCallback onLayoutDone;

  @override
  void performLayout() {
    super.performLayout();
    onLayoutDone();
  }
}

final class _ShapeSpec {
  const _ShapeSpec({
    required this.id,
    required this.label,
    required this.hasColspan,
    required this.builder,
  });

  final String id;
  final String label;
  final bool hasColspan;
  final String Function(int bodyRows) builder;
}

final class _BenchRow {
  const _BenchRow({
    required this.shape,
    required this.widthPx,
    required this.rows,
    required this.parseMedianMs,
    required this.parseP95Ms,
    required this.resolveMedianMs,
    required this.resolveP95Ms,
    required this.buildLayoutMedianMs,
    required this.buildLayoutP95Ms,
    required this.firstPaintMedianMs,
    required this.firstPaintP95Ms,
    required this.frameTotalMedianMs,
    required this.frameTotalP95Ms,
    required this.rssPreParseMiB,
    required this.rssPreBuildMiB,
    required this.rssMountedMiB,
  });

  final String shape;
  final int widthPx;
  final int rows;
  final double parseMedianMs;
  final double parseP95Ms;
  final double resolveMedianMs;
  final double resolveP95Ms;
  final double buildLayoutMedianMs;
  final double buildLayoutP95Ms;
  final double firstPaintMedianMs;
  final double firstPaintP95Ms;
  final double frameTotalMedianMs;
  final double frameTotalP95Ms;
  final double rssPreParseMiB;
  final double rssPreBuildMiB;
  final double rssMountedMiB;
}

void main() {
  testWidgets(
    'HTML table parse, resolve, build+layout, first paint, and mounted RSS '
    'across 500, 1000, and 2000 rows',
    (WidgetTester tester) async {
      expect(_timedSamples, greaterThanOrEqualTo(31));
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(960, 720);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      const MarkdownEngine engine = MarkdownEngine();
      const MarkdownOptions benchOptions = MarkdownOptions(
        budgets: MarkdownBudgets(
          maxInputLength: 1000000,
          maxHtmlBytes: 1000000,
          maxHtmlTableRows: 2500,
          maxHtmlInlines: 50000,
        ),
      );
      const List<int> allRowCounts = <int>[500, 1000, 2000];
      const List<int> allWidths = <int>[900, 420];
      final List<_ShapeSpec> allShapes = <_ShapeSpec>[
        _ShapeSpec(
          id: '2col-plain',
          label: '2-col plain',
          hasColspan: false,
          builder: (int bodyRows) =>
              _buildTwoColumnPlainHtmlTable(bodyRows, withColspan: false),
        ),
        _ShapeSpec(
          id: '2col-span',
          label: '2-col span',
          hasColspan: true,
          builder: (int bodyRows) =>
              _buildTwoColumnPlainHtmlTable(bodyRows, withColspan: true),
        ),
        _ShapeSpec(
          id: '6col-fmt',
          label: '6-col fmt',
          hasColspan: false,
          builder: (int bodyRows) =>
              _buildSixColumnFormattedHtmlTable(bodyRows, withColspan: false),
        ),
        _ShapeSpec(
          id: '6col-span',
          label: '6-col span',
          hasColspan: true,
          builder: (int bodyRows) =>
              _buildSixColumnFormattedHtmlTable(bodyRows, withColspan: true),
        ),
      ];

      final List<_ShapeSpec> shapes = _shapeFilter.isEmpty
          ? allShapes
          : allShapes
                .where((_ShapeSpec s) => s.id == _shapeFilter)
                .toList(growable: false);
      final List<int> widths = _widthFilter == 0
          ? allWidths
          : allWidths.where((int w) => w == _widthFilter).toList();
      final List<int> rowCounts = _rowsFilter == 0
          ? allRowCounts
          : allRowCounts.where((int r) => r == _rowsFilter).toList();
      expect(shapes, isNotEmpty);
      expect(widths, isNotEmpty);
      expect(rowCounts, isNotEmpty);

      final List<_BenchRow> results = <_BenchRow>[];
      final Stopwatch sw = Stopwatch();
      int sink = 0;

      for (final _ShapeSpec shape in shapes) {
        for (final int width in widths) {
          for (final int totalRows in rowCounts) {
            // Ensure no widget tree from a previous configuration remains mounted.
            await tester.pumpWidget(const SizedBox.shrink());
            await tester.pump();

            final int bodyRows = totalRows - 1;
            final String source = shape.builder(bodyRows);
            final int rssPreParse = ProcessInfo.currentRss;

            // 1. Parse timing (per-row-count warmup + timed runs).
            for (int w = 0; w < _warmupSamples; w++) {
              final MarkdownDocument warmDoc = engine.parse(
                source,
                options: benchOptions,
              );
              sink ^= warmDoc.blocks.length;
            }
            final List<double> parseUs = <double>[];
            for (int s = 0; s < _timedSamples; s++) {
              sw
                ..reset()
                ..start();
              final MarkdownDocument parsed = engine.parse(
                source,
                options: benchOptions,
              );
              sw.stop();
              sink ^= parsed.blocks.length;
              parseUs.add(sw.elapsedMicroseconds.toDouble());
            }

            // 2. Resolve timing (fresh un-resolved doc per run).
            for (int w = 0; w < _warmupSamples; w++) {
              final MarkdownDocument fresh = engine.parse(
                source,
                options: benchOptions,
              );
              final HtmlBlockNode hb = fresh.blocks.single as HtmlBlockNode;
              sink ^= hb.resolvedBlocks.length;
            }
            final List<double> resolveUs = <double>[];
            late MarkdownDocument docForWidget;
            for (int s = 0; s < _timedSamples; s++) {
              final MarkdownDocument fresh = engine.parse(
                source,
                options: benchOptions,
              );
              final HtmlBlockNode hb = fresh.blocks.single as HtmlBlockNode;
              sw
                ..reset()
                ..start();
              final List<MarkdownBlockNode> resolved = hb.resolvedBlocks;
              sw.stop();
              sink ^= resolved.length;
              resolveUs.add(sw.elapsedMicroseconds.toDouble());
              if (s == _timedSamples - 1) {
                final TableNode table = resolved.whereType<TableNode>().single;
                expect(table.rows.length, bodyRows);
                expect(table.omittedRowCount, 0);
                expect(table.headers[0].colspan, shape.hasColspan ? 2 : 1);
                docForWidget = fresh;
              }
            }

            final int rssPreBuild = ProcessInfo.currentRss;

            // 3. Fresh widget tree per (shape, width, rowCount), with default
            //    selectable: true.
            final ValueNotifier<Widget> childSlot = ValueNotifier<Widget>(
              const SizedBox.shrink(),
            );
            await tester.pumpWidget(
              MaterialApp(
                key: UniqueKey(),
                home: Scaffold(
                  body: SizedBox(
                    width: width.toDouble(),
                    height: 600.0,
                    child: ValueListenableBuilder<Widget>(
                      valueListenable: childSlot,
                      builder: (BuildContext context, Widget child, _) => child,
                    ),
                  ),
                ),
              ),
            );
            expect(tester.takeException(), isNull);

            // Warm up build+layout+first paint for this row count.
            for (int w = 0; w < _warmupSamples; w++) {
              childSlot.value = const SizedBox.shrink();
              await tester.pump();
              childSlot.value = _PhaseTimingProbe(
                onLayoutDone: () {},
                child: MarkdownView.document(
                  document: docForWidget,
                  key: ValueKey<int>(-1 - w),
                  scrollable: true,
                ),
              );
              await tester.pump();
              expect(tester.takeException(), isNull);
              if (w == 0) {
                expect(
                  find.byType(shape.hasColspan ? MarkdownSpanTable : Table),
                  findsOneWidget,
                );
              }
            }

            final List<double> buildLayoutUs = <double>[];
            final List<double> firstPaintUs = <double>[];
            final List<double> frameTotalUs = <double>[];
            for (int s = 0; s < _timedSamples; s++) {
              childSlot.value = const SizedBox.shrink();
              await tester.pump();

              int layoutEndUs = 0;
              int paintEndUs = 0;
              sw
                ..reset()
                ..start();
              // Registered before mounting MarkdownView so this post-frame
              // callback runs immediately after drawFrame (paint + composite)
              // and before MarkdownView's post-frame selection sorting.
              SchedulerBinding.instance.addPostFrameCallback((_) {
                paintEndUs = sw.elapsedMicroseconds;
              });
              childSlot.value = _PhaseTimingProbe(
                onLayoutDone: () {
                  layoutEndUs = sw.elapsedMicroseconds;
                },
                child: MarkdownView.document(
                  document: docForWidget,
                  key: ValueKey<int>(s),
                  scrollable: true,
                ),
              );
              await tester.pump();
              sw.stop();
              final int frameEndUs = sw.elapsedMicroseconds;

              expect(tester.takeException(), isNull);
              expect(layoutEndUs, greaterThan(0));
              expect(paintEndUs, greaterThanOrEqualTo(layoutEndUs));
              expect(frameEndUs, greaterThanOrEqualTo(paintEndUs));
              buildLayoutUs.add(layoutEndUs.toDouble());
              firstPaintUs.add((paintEndUs - layoutEndUs).toDouble());
              frameTotalUs.add(frameEndUs.toDouble());
            }

            // Sample RSS while the last timed MarkdownView is still mounted.
            final int rssMounted = ProcessInfo.currentRss;

            childSlot.value = const SizedBox.shrink();
            await tester.pump();
            await tester.pumpWidget(const SizedBox.shrink());
            await tester.pump();
            childSlot.dispose();

            final ({double medianMs, double p95Ms}) parseStats = _summarizeUs(
              parseUs,
            );
            final ({double medianMs, double p95Ms}) resolveStats = _summarizeUs(
              resolveUs,
            );
            final ({double medianMs, double p95Ms}) buildLayoutStats =
                _summarizeUs(buildLayoutUs);
            final ({double medianMs, double p95Ms}) firstPaintStats =
                _summarizeUs(firstPaintUs);
            final ({double medianMs, double p95Ms}) frameTotalStats =
                _summarizeUs(frameTotalUs);

            const double mib = 1024.0 * 1024.0;
            results.add(
              _BenchRow(
                shape: shape.label,
                widthPx: width,
                rows: totalRows,
                parseMedianMs: parseStats.medianMs,
                parseP95Ms: parseStats.p95Ms,
                resolveMedianMs: resolveStats.medianMs,
                resolveP95Ms: resolveStats.p95Ms,
                buildLayoutMedianMs: buildLayoutStats.medianMs,
                buildLayoutP95Ms: buildLayoutStats.p95Ms,
                firstPaintMedianMs: firstPaintStats.medianMs,
                firstPaintP95Ms: firstPaintStats.p95Ms,
                frameTotalMedianMs: frameTotalStats.medianMs,
                frameTotalP95Ms: frameTotalStats.p95Ms,
                rssPreParseMiB: rssPreParse / mib,
                rssPreBuildMiB: rssPreBuild / mib,
                rssMountedMiB: rssMounted / mib,
              ),
            );
          }
        }
      }

      if (sink == -1) {
        stderr.writeln('unreachable sink guard: $sink');
      }

      String fmtPair(double med, double p95) =>
          '${med.toStringAsFixed(2)} / ${p95.toStringAsFixed(2)}';

      stdout.writeln('');
      stdout.writeln(
        'HTML Table Row-Limit Benchmark (selectable=true, '
        'warmup=$_warmupSamples, samples=$_timedSamples)',
      );
      stdout.writeln(
        'Note: pass --dart-define=HTML_TABLE_SHAPE=<2col-plain|2col-span|'
        '6col-fmt|6col-span> --dart-define=HTML_TABLE_WIDTH=<900|420> '
        '--dart-define=HTML_TABLE_ROWS=<500|1000|2000> to isolate RSS per '
        'configuration in its own VM process.',
      );
      stdout.writeln(
        '| Shape       | Width | Rows | Parse med/p95 (ms) | '
        'Resolve med/p95 (ms) | Build+Layout med/p95 (ms) | '
        'First Paint med/p95 (ms) | Frame Total med/p95 (ms) | '
        'RSS pre-parse / pre-build / mounted (MiB) |',
      );
      stdout.writeln(
        '| :---------- | ----: | ---: | -----------------: | '
        '-------------------: | ------------------------: | '
        '-----------------------: | -----------------------: | '
        '----------------------------------------: |',
      );
      for (final _BenchRow r in results) {
        final String rssSummary =
            '${r.rssPreParseMiB.toStringAsFixed(1)} / '
            '${r.rssPreBuildMiB.toStringAsFixed(1)} / '
            '${r.rssMountedMiB.toStringAsFixed(1)}';
        stdout.writeln(
          '| ${r.shape.padRight(11)} '
          '| ${'${r.widthPx}px'.padLeft(5)} '
          '| ${r.rows.toString().padLeft(4)} '
          '| ${fmtPair(r.parseMedianMs, r.parseP95Ms).padLeft(18)} '
          '| ${fmtPair(r.resolveMedianMs, r.resolveP95Ms).padLeft(20)} '
          '| ${fmtPair(r.buildLayoutMedianMs, r.buildLayoutP95Ms).padLeft(25)} '
          '| ${fmtPair(r.firstPaintMedianMs, r.firstPaintP95Ms).padLeft(24)} '
          '| ${fmtPair(r.frameTotalMedianMs, r.frameTotalP95Ms).padLeft(24)} '
          '| ${rssSummary.padLeft(41)} |',
        );
      }
      stdout.writeln('');
    },
    timeout: const Timeout(Duration(minutes: 15)),
  );
}
