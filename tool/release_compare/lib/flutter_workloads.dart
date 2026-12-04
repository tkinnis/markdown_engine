import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart' show MaterialApp, Scaffold;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';

import 'benchmark_workloads.dart';
import 'core_workloads.dart';

const MarkdownThemeData _benchLightTheme = MarkdownThemeData.light();

const MarkdownThemeData _benchDarkTheme = MarkdownThemeData.dark();

/// Production-default delegates with built-in OpenType TeX math and vector
/// Mermaid diagram rendering enabled.
const MarkdownBuilderDelegates defaultFlutterBenchDelegates =
    MarkdownBuilderDelegates();

const MarkdownBuilderDelegates _benchDelegates = defaultFlutterBenchDelegates;

/// Default warmup passes executed per Flutter workload in full mode so each
/// isolated `flutter_tester` JIT process compiles hot widget and parser paths
/// before timed sampling begins.
const int defaultFlutterWarmupSamples = 15;

/// Sampling configuration applied by [runSelectedFlutterWorkloadsWithTester].
final class FlutterSamplingConfig {
  /// Creates a [FlutterSamplingConfig].
  const FlutterSamplingConfig({
    required this.warmupSamples,
    required this.tiny,
  });

  /// Unmeasured warmup passes executed per workload before timing.
  final int warmupSamples;

  /// Whether `--tiny` smoke counts are in effect.
  final bool tiny;

  /// Timed samples one process collects for [descriptor]: its fixed
  /// [FlutterWorkloadDescriptor.timedSamples] in full mode, `2` in `--tiny`.
  ///
  /// The count never depends on measured timings, so both sides of a round
  /// always time the same sample indices.
  int timedSamplesFor(FlutterWorkloadDescriptor descriptor) =>
      tiny ? 2 : descriptor.timedSamples;
}

/// Resolves the warmup count and timed-sample policy for Flutter widget
/// workloads.
FlutterSamplingConfig resolveFlutterSamplingConfig({required bool tiny}) {
  return FlutterSamplingConfig(
    warmupSamples: tiny ? 1 : defaultFlutterWarmupSamples,
    tiny: tiny,
  );
}

/// Registers the `0.2.1`-API Flutter widget benchmark suite inside a
/// `flutter_test` `main()` entrypoint.
///
/// Writes a [WorkerRoundPayload] JSON report to `RELEASE_COMPARE_OUT` when set,
/// or prints it to `stdout` otherwise. When `RELEASE_COMPARE_WORKLOAD` is set,
/// executes only the comma-separated workload identifiers named there.
void runFlutterWorkloadsBenchMain() {
  final bool tiny =
      Platform.environment['RELEASE_COMPARE_TINY'] == '1' ||
      Platform.environment['RELEASE_COMPARE_TINY'] == 'true';
  final String? outPath = Platform.environment['RELEASE_COMPARE_OUT'];
  final String? rawWorkloadFilter =
      Platform.environment['RELEASE_COMPARE_WORKLOAD'];

  final List<String> requestedIds = rawWorkloadFilter == null
      ? const <String>[]
      : rawWorkloadFilter
            .split(',')
            .map((String s) => s.trim())
            .where((String s) => s.isNotEmpty)
            .toList(growable: false);

  final List<FlutterWorkloadDescriptor> selectedSpecs = selectFlutterWorkloads(
    flutterWorkloadDescriptors,
    workloadIds: requestedIds,
  );

  testWidgets('release_compare flutter widget workloads', (
    WidgetTester tester,
  ) async {
    addTearDown(() async {
      MarkdownBuiltInRenderers.clearCaches();
      MarkdownBuiltInRenderers.resetCacheDefaults();
      await MarkdownBuiltInRenderers.dispose();
    });

    final WorkerRoundPayload payload =
        await runSelectedFlutterWorkloadsWithTester(
          tester: tester,
          selectedSpecs: selectedSpecs,
          tiny: tiny,
        );
    final String encoded = const JsonEncoder.withIndent('  ')
        .convert(payload.toJson());
    if (outPath != null && outPath.isNotEmpty) {
      File(outPath).writeAsStringSync('$encoded\n');
    } else {
      stdout.writeln(encoded);
    }
  });
}

/// Pre-warms built-in math and Mermaid assets, executes [selectedSpecs] in
/// order, and records per-workload `peakRssBytes` before unmounting each target.
Future<WorkerRoundPayload> runSelectedFlutterWorkloadsWithTester({
  required WidgetTester tester,
  required List<FlutterWorkloadDescriptor> selectedSpecs,
  required bool tiny,
}) async {
  await tester.runAsync(MarkdownBuiltInRenderers.warmUp);

  final FlutterSamplingConfig config = resolveFlutterSamplingConfig(tiny: tiny);
  final List<WorkloadRoundSample> results = <WorkloadRoundSample>[];
  for (final FlutterWorkloadDescriptor descriptor in selectedSpecs) {
    final WorkloadRoundSample sample = await _executeFlutterDescriptor(
      tester: tester,
      descriptor: descriptor,
      warmupSamples: config.warmupSamples,
      samples: config.timedSamplesFor(descriptor),
    );
    results.add(sample);
    await tester.pumpWidget(const SizedBox.shrink());
    MarkdownBuiltInRenderers.clearCaches();
  }

  return WorkerRoundPayload(
    suite: 'flutter',
    maxRssBytes: ProcessInfo.maxRss,
    samples: results,
  );
}

Future<WorkloadRoundSample> _executeFlutterDescriptor({
  required WidgetTester tester,
  required FlutterWorkloadDescriptor descriptor,
  required int warmupSamples,
  required int samples,
}) async {
  const MarkdownEngine defaultEngine = MarkdownEngine();
  const MarkdownOptions guideOptions = MarkdownOptions(
    budgets: guide550KbBudgets,
  );

  switch (descriptor.id) {
    case 'flutter_small_view_first_build':
      final String smallDoc = buildSmallBenchmarkDocument();
      final MarkdownController mdController = MarkdownController();
      try {
        return await measureWidgetFirstBuild(
          tester: tester,
          id: descriptor.id,
          label: descriptor.label,
          warmupSamples: warmupSamples,
          samples: samples,
          buildChild: (int seed) => MarkdownView(
            smallDoc,
            key: ValueKey<String>('small_view_$seed'),
            engine: defaultEngine,
            controller: mdController,
            theme: _benchLightTheme,
            delegates: _benchDelegates,
          ),
          afterPump: () => consumeDocumentMetadata(mdController.document),
        );
      } finally {
        mdController.dispose();
      }

    case 'flutter_small_non_scrollable_first_build':
      final String smallDoc = buildSmallBenchmarkDocument();
      final MarkdownController mdController = MarkdownController();
      try {
        return await measureWidgetFirstBuild(
          tester: tester,
          id: descriptor.id,
          label: descriptor.label,
          warmupSamples: warmupSamples,
          samples: samples,
          buildChild: (int seed) => SingleChildScrollView(
            key: ValueKey<String>('small_non_scroll_$seed'),
            child: MarkdownView(
              smallDoc,
              scrollable: false,
              engine: defaultEngine,
              controller: mdController,
              theme: _benchLightTheme,
              delegates: _benchDelegates,
            ),
          ),
          afterPump: () => consumeDocumentMetadata(mdController.document),
        );
      } finally {
        mdController.dispose();
      }

    case 'flutter_streaming_mixed_30_chunks':
      final StreamingChunksFixture streamFixture =
          buildMixedStreaming30ChunksFixture();
      return _measureMixedStreaming30Chunks(
        tester: tester,
        id: descriptor.id,
        label: descriptor.label,
        engine: defaultEngine,
        fixture: streamFixture,
        warmupSamples: warmupSamples,
        samples: samples,
      );

    case 'flutter_math_mermaid_cold_first_build':
      final String mathMermaidDoc = buildMathAndMermaidBenchmarkDocument();
      final MarkdownController mdController = MarkdownController();
      int activeColdSeed = -1;
      try {
        return await measureWidgetFirstBuild(
          tester: tester,
          id: descriptor.id,
          label: descriptor.label,
          warmupSamples: math.max(1, warmupSamples),
          samples: samples,
          beforeSample: MarkdownBuiltInRenderers.clearCaches,
          buildChild: (int seed) {
            activeColdSeed = seed;
            return MarkdownView(
              mathMermaidDoc,
              key: ValueKey<String>('math_mermaid_cold_$seed'),
              engine: defaultEngine,
              controller: mdController,
              theme: _benchLightTheme,
              delegates: _benchDelegates,
            );
          },
          afterPump: () {
            expect(
              MarkdownBuiltInRenderers.mathLayoutCount,
              greaterThanOrEqualTo(1),
            );
            expect(
              MarkdownBuiltInRenderers.mermaidRenderCount,
              greaterThanOrEqualTo(1),
            );
            if (activeColdSeed < 0) {
              expect(
                find.byWidgetPredicate(
                  (Widget w) => w.runtimeType.toString() == 'TexMath',
                ),
                findsWidgets,
              );
              expect(
                find.byWidgetPredicate(
                  (Widget w) => w.runtimeType.toString() == 'VectorGraphic',
                ),
                findsWidgets,
              );
            }
            return consumeDocumentMetadata(mdController.document);
          },
        );
      } finally {
        mdController.dispose();
      }

    case 'flutter_math_mermaid_warm_first_build':
      final String mathMermaidDoc = buildMathAndMermaidBenchmarkDocument();
      final MarkdownController mdController = MarkdownController();
      MarkdownBuiltInRenderers.clearCaches();
      int activeSeed = -1;
      try {
        // Warmup samples populate the built-in math and Mermaid LRU caches so
        // every measured sample exercises warm cache hits + layout/paint.
        return await measureWidgetFirstBuild(
          tester: tester,
          id: descriptor.id,
          label: descriptor.label,
          warmupSamples: math.max(1, warmupSamples),
          samples: samples,
          buildChild: (int seed) {
            activeSeed = seed;
            return MarkdownView(
              mathMermaidDoc,
              key: ValueKey<String>('math_mermaid_warm_$seed'),
              engine: defaultEngine,
              controller: mdController,
              theme: _benchLightTheme,
              delegates: _benchDelegates,
            );
          },
          afterPump: () {
            if (activeSeed >= 0) {
              expect(
                MarkdownBuiltInRenderers.mathCacheHitCount,
                greaterThanOrEqualTo(1),
              );
              expect(
                MarkdownBuiltInRenderers.mermaidCacheHitCount,
                greaterThanOrEqualTo(1),
              );
            }
            return consumeDocumentMetadata(mdController.document);
          },
        );
      } finally {
        mdController.dispose();
      }

    case 'flutter_medium_view_first_build':
      final String mediumDoc = buildMediumBenchmarkDocument();
      final MarkdownController mdController = MarkdownController();
      try {
        return await measureWidgetFirstBuild(
          tester: tester,
          id: descriptor.id,
          label: descriptor.label,
          warmupSamples: warmupSamples,
          samples: samples,
          buildChild: (int seed) => MarkdownView(
            mediumDoc,
            key: ValueKey<String>('medium_view_$seed'),
            engine: defaultEngine,
            controller: mdController,
            theme: _benchLightTheme,
            delegates: _benchDelegates,
          ),
          afterPump: () => consumeDocumentMetadata(mdController.document),
        );
      } finally {
        mdController.dispose();
      }

    case 'flutter_theme_toggle_light_dark':
      final MarkdownDocument parsedMedium = defaultEngine.parse(
        buildMediumBenchmarkDocument(),
      );
      consumeDocumentMetadata(parsedMedium);
      return _measureThemeToggle(
        tester: tester,
        id: descriptor.id,
        label: descriptor.label,
        document: parsedMedium,
        warmupSamples: warmupSamples,
        samples: samples,
      );

    case 'flutter_html_heavy_view_first_build':
      final String htmlHeavyDoc = buildHtmlHeavyReadmeDocument();
      final MarkdownController mdController = MarkdownController();
      try {
        return await measureWidgetFirstBuild(
          tester: tester,
          id: descriptor.id,
          label: descriptor.label,
          warmupSamples: warmupSamples,
          samples: samples,
          buildChild: (int seed) => MarkdownView(
            htmlHeavyDoc,
            key: ValueKey<String>('html_view_$seed'),
            engine: defaultEngine,
            controller: mdController,
            theme: _benchLightTheme,
            delegates: _benchDelegates,
          ),
          afterPump: () => consumeDocumentMetadata(mdController.document),
        );
      } finally {
        mdController.dispose();
      }

    case 'flutter_html_heavy_sliver_first_build':
      final MarkdownDocument parsedHtmlHeavy = defaultEngine.parse(
        buildHtmlHeavyReadmeDocument(),
      );
      consumeDocumentMetadata(parsedHtmlHeavy);
      final MarkdownController mdController = MarkdownController(
        initialDocument: parsedHtmlHeavy,
      );
      try {
        return await measureWidgetFirstBuild(
          tester: tester,
          id: descriptor.id,
          label: descriptor.label,
          warmupSamples: warmupSamples,
          samples: samples,
          buildChild: (int seed) => CustomScrollView(
            key: ValueKey<String>('html_sliver_$seed'),
            slivers: <Widget>[
              SliverMarkdownDocument(
                document: parsedHtmlHeavy,
                controller: mdController,
                theme: _benchLightTheme,
                delegates: _benchDelegates,
              ),
            ],
          ),
        );
      } finally {
        mdController.dispose();
      }

    case 'flutter_keystroke_rebuild_30_edits':
      final KeystrokeSequenceFixture keystrokeFixture =
          buildKeystroke30EditsFixture(editCount: 30);
      return _measureKeystrokeDocumentRebuild(
        tester: tester,
        id: descriptor.id,
        label: descriptor.label,
        engine: defaultEngine,
        fixture: keystrokeFixture,
        warmupSamples: warmupSamples,
        samples: samples,
      );

    case 'flutter_keystroke_data_rebuild_30_edits':
      final KeystrokeSequenceFixture keystrokeFixture =
          buildKeystroke30EditsFixture(editCount: 30);
      return _measureKeystrokeDataRebuild(
        tester: tester,
        id: descriptor.id,
        label: descriptor.label,
        engine: defaultEngine,
        fixture: keystrokeFixture,
        warmupSamples: warmupSamples,
        samples: samples,
      );

    case 'flutter_container_items_open':
    case 'flutter_container_items_open_virtual':
      return _measureContainerItemsOpen(
        tester: tester,
        id: descriptor.id,
        label: descriptor.label,
        document: defaultEngine.parse(buildContainerItemsFixture()),
        options: MarkdownRenderOptions(
          virtualizeContainerItems:
              descriptor.id == 'flutter_container_items_open_virtual',
        ),
        warmupSamples: warmupSamples,
        samples: samples,
      );

    case 'flutter_5000_lines_scroll':
      final MarkdownDocument parsed5000 = defaultEngine.parse(
        buildK56DocumentFixture().baseSource,
      );
      consumeDocumentMetadata(parsed5000);
      return _measureScroll5000Lines(
        tester: tester,
        id: descriptor.id,
        label: descriptor.label,
        document: parsed5000,
        warmupSamples: warmupSamples,
        samples: samples,
      );

    case 'flutter_5000_lines_view_first_build':
      final String doc5000 = buildK56DocumentFixture().baseSource;
      final MarkdownController mdController = MarkdownController();
      try {
        return await measureWidgetFirstBuild(
          tester: tester,
          id: descriptor.id,
          label: descriptor.label,
          warmupSamples: warmupSamples,
          samples: samples,
          buildChild: (int seed) => MarkdownView(
            doc5000,
            key: ValueKey<String>('5k_view_$seed'),
            engine: defaultEngine,
            controller: mdController,
            theme: _benchLightTheme,
            delegates: _benchDelegates,
          ),
          afterPump: () => consumeDocumentMetadata(mdController.document),
        );
      } finally {
        mdController.dispose();
      }

    case 'flutter_5000_lines_sliver_first_build':
      final MarkdownDocument parsed5000 = defaultEngine.parse(
        buildK56DocumentFixture().baseSource,
      );
      consumeDocumentMetadata(parsed5000);
      final MarkdownController mdController = MarkdownController(
        initialDocument: parsed5000,
      );
      try {
        return await measureWidgetFirstBuild(
          tester: tester,
          id: descriptor.id,
          label: descriptor.label,
          warmupSamples: warmupSamples,
          samples: samples,
          buildChild: (int seed) => CustomScrollView(
            key: ValueKey<String>('5k_sliver_$seed'),
            slivers: <Widget>[
              SliverMarkdownDocument(
                document: parsed5000,
                controller: mdController,
                theme: _benchLightTheme,
                delegates: _benchDelegates,
              ),
            ],
          ),
        );
      } finally {
        mdController.dispose();
      }

    case 'flutter_document_reader_5000_lines_update':
      final K56EditFixture k56 = buildK56DocumentFixture();
      return _measureDocumentReaderUpdate(
        tester: tester,
        id: descriptor.id,
        label: descriptor.label,
        engine: defaultEngine,
        fixture: k56,
        warmupSamples: warmupSamples,
        samples: samples,
      );

    case 'flutter_guide_550kb_view_first_build':
      final String guideDoc = buildGuide550KbDocument();
      final MarkdownController mdController = MarkdownController();
      try {
        return await measureWidgetFirstBuild(
          tester: tester,
          id: descriptor.id,
          label: descriptor.label,
          warmupSamples: warmupSamples,
          samples: samples,
          buildChild: (int seed) => MarkdownView(
            guideDoc,
            key: ValueKey<String>('guide_view_$seed'),
            engine: defaultEngine,
            options: guideOptions,
            controller: mdController,
            theme: _benchLightTheme,
            delegates: _benchDelegates,
          ),
          afterPump: () => consumeDocumentMetadata(mdController.document),
        );
      } finally {
        mdController.dispose();
      }

    case 'flutter_guide_550kb_sliver_first_build':
      final MarkdownDocument parsedGuide = defaultEngine.parse(
        buildGuide550KbDocument(),
        options: guideOptions,
      );
      consumeDocumentMetadata(parsedGuide);
      final MarkdownController mdController = MarkdownController(
        initialDocument: parsedGuide,
      );
      try {
        return await measureWidgetFirstBuild(
          tester: tester,
          id: descriptor.id,
          label: descriptor.label,
          warmupSamples: warmupSamples,
          samples: samples,
          buildChild: (int seed) => CustomScrollView(
            key: ValueKey<String>('guide_sliver_$seed'),
            slivers: <Widget>[
              SliverMarkdownDocument(
                document: parsedGuide,
                controller: mdController,
                theme: _benchLightTheme,
                delegates: _benchDelegates,
              ),
            ],
          ),
        );
      } finally {
        mdController.dispose();
      }

    default:
      throw StateError('Unhandled Flutter workload id "${descriptor.id}".');
  }
}

Widget _benchShell({required Widget child}) {
  return MaterialApp(
    home: Scaffold(body: SizedBox(width: 800, height: 600, child: child)),
  );
}

/// Mounts the `800x600` [MaterialApp] + [Scaffold] shell **once** outside the
/// timed region and times swapping [buildChild] into the live child slot so
/// fixed `MaterialApp`/`Navigator`/`Overlay`/`Localizations` cold inflation
/// never dilutes Markdown widget build and layout regressions.
Future<WorkloadRoundSample> measureWidgetFirstBuild({
  required WidgetTester tester,
  required String id,
  required String label,
  required int warmupSamples,
  required int samples,
  required Widget Function(int seed) buildChild,
  void Function()? beforeSample,
  int Function()? afterPump,
  Widget Function(Widget child)? shellBuilder,
}) async {
  final Widget Function(Widget child) wrapShell =
      shellBuilder ?? ((Widget child) => _benchShell(child: child));
  final ValueNotifier<Widget> childSlot = ValueNotifier<Widget>(
    const SizedBox.shrink(),
  );
  await tester.pumpWidget(
    wrapShell(
      ValueListenableBuilder<Widget>(
        valueListenable: childSlot,
        builder: (BuildContext context, Widget child, _) => child,
      ),
    ),
  );
  expect(tester.takeException(), isNull);

  int sink = 0;
  try {
    for (int w = 0; w < warmupSamples; w++) {
      childSlot.value = const SizedBox.shrink();
      await tester.pump();
      beforeSample?.call();
      childSlot.value = buildChild(-1 - w);
      await tester.pump();
      if (afterPump != null) {
        sink ^= afterPump();
      }
      expect(tester.takeException(), isNull);
    }

    final Stopwatch sw = Stopwatch();
    final List<double> elapsedUs = <double>[];
    for (int s = 0; s < samples; s++) {
      childSlot.value = const SizedBox.shrink();
      await tester.pump();
      beforeSample?.call();
      sw
        ..reset()
        ..start();
      childSlot.value = buildChild(s);
      await tester.pump();
      if (afterPump != null) {
        sink ^= afterPump();
      }
      sw.stop();
      expect(tester.takeException(), isNull);
      final double singleSampleUs = sw.elapsedMicroseconds.toDouble();
      elapsedUs.add(singleSampleUs);
    }

    if (sink == -1) {
      stderr.writeln('unreachable sink guard: $sink');
    }
    final int peakRss = ProcessInfo.maxRss;
    final List<double> inOrder = List<double>.unmodifiable(elapsedUs);
    elapsedUs.sort();
    return WorkloadRoundSample(
      id: id,
      label: label,
      medianUs: _round2(_medianSorted(elapsedUs)),
      sampleCount: elapsedUs.length,
      peakRssBytes: peakRss,
      samplesUs: inOrder,
    );
  } finally {
    childSlot.value = const SizedBox.shrink();
    await tester.pump();
    childSlot.dispose();
  }
}

Future<WorkloadRoundSample> _measureMixedStreaming30Chunks({
  required WidgetTester tester,
  required String id,
  required String label,
  required MarkdownEngine engine,
  required StreamingChunksFixture fixture,
  required int warmupSamples,
  required int samples,
}) async {
  final List<String> chunks = fixture.chunks;
  final int chunkCount = chunks.length;
  final StreamingMarkdownController streamController =
      StreamingMarkdownController(engine: engine);

  await tester.pumpWidget(
    _benchShell(
      child: MarkdownView.streaming(
        controller: streamController,
        theme: _benchLightTheme,
        delegates: _benchDelegates,
      ),
    ),
  );
  expect(tester.takeException(), isNull);

  int sink = 0;
  try {
    Future<int> runSingleStreamPass() async {
      final Stopwatch sw = Stopwatch()..start();
      streamController.reset();
      await tester.pump();
      for (int i = 0; i < chunkCount; i++) {
        streamController.append(chunks[i]);
        await tester.pump();
      }
      final MarkdownDocument finished = streamController.finish();
      sink ^= consumeDocumentMetadata(finished);
      await tester.pump();
      sw.stop();
      expect(tester.takeException(), isNull);
      return sw.elapsedMicroseconds;
    }

    for (int w = 0; w < warmupSamples; w++) {
      await runSingleStreamPass();
    }

    final List<double> perChunkUs = <double>[];
    for (int s = 0; s < samples; s++) {
      final int passUs = await runSingleStreamPass();
      final double unitUs = passUs / chunkCount;
      perChunkUs.add(unitUs);
    }

    if (sink == -1) {
      stderr.writeln('unreachable sink guard: $sink');
    }
    final int peakRss = ProcessInfo.maxRss;
    final List<double> inOrder = List<double>.unmodifiable(perChunkUs);
    perChunkUs.sort();
    return WorkloadRoundSample(
      id: id,
      label: label,
      medianUs: _round2(_medianSorted(perChunkUs)),
      sampleCount: perChunkUs.length,
      peakRssBytes: peakRss,
      samplesUs: inOrder,
    );
  } finally {
    await tester.pumpWidget(const SizedBox.shrink());
    streamController.dispose();
  }
}

Future<WorkloadRoundSample> _measureThemeToggle({
  required WidgetTester tester,
  required String id,
  required String label,
  required MarkdownDocument document,
  required int warmupSamples,
  required int samples,
}) async {
  const int togglesPerPass = 8;
  final ValueNotifier<bool> darkNotifier = ValueNotifier<bool>(false);
  final MarkdownController mdController = MarkdownController(
    initialDocument: document,
  );

  await tester.pumpWidget(
    _benchShell(
      child: ValueListenableBuilder<bool>(
        valueListenable: darkNotifier,
        builder: (BuildContext context, bool isDark, _) =>
            MarkdownView.document(
              document: document,
              controller: mdController,
              theme: isDark ? _benchDarkTheme : _benchLightTheme,
              delegates: _benchDelegates,
            ),
      ),
    ),
  );
  expect(tester.takeException(), isNull);

  try {
    Future<int> runTogglePass() async {
      final Stopwatch sw = Stopwatch()..start();
      for (int i = 0; i < togglesPerPass; i++) {
        darkNotifier.value = !darkNotifier.value;
        await tester.pump();
      }
      sw.stop();
      expect(tester.takeException(), isNull);
      return sw.elapsedMicroseconds;
    }

    for (int w = 0; w < warmupSamples; w++) {
      await runTogglePass();
    }

    final List<double> perToggleUs = <double>[];
    for (int s = 0; s < samples; s++) {
      final int passUs = await runTogglePass();
      final double unitUs = passUs / togglesPerPass;
      perToggleUs.add(unitUs);
    }

    final int peakRss = ProcessInfo.maxRss;
    final List<double> inOrder = List<double>.unmodifiable(perToggleUs);
    perToggleUs.sort();
    return WorkloadRoundSample(
      id: id,
      label: label,
      medianUs: _round2(_medianSorted(perToggleUs)),
      sampleCount: perToggleUs.length,
      peakRssBytes: peakRss,
      samplesUs: inOrder,
    );
  } finally {
    await tester.pumpWidget(const SizedBox.shrink());
    darkNotifier.dispose();
    mdController.dispose();
  }
}

/// Source of a 2,000-item bullet list between two paragraphs.
String buildContainerItemsFixture() {
  final StringBuffer buffer = StringBuffer('Lead paragraph.\n\n');
  for (int i = 0; i < 2000; i++) {
    buffer.writeln('- Item $i with **strong** text and `code`');
  }
  buffer.writeln('\nTrailing paragraph.');
  return buffer.toString();
}

/// First build, layout and a 20-step scroll of a long list, per pass.
Future<WorkloadRoundSample> _measureContainerItemsOpen({
  required WidgetTester tester,
  required String id,
  required String label,
  required MarkdownDocument document,
  required MarkdownRenderOptions options,
  required int warmupSamples,
  required int samples,
}) async {
  const int scrollSteps = 20;
  const double stepPixels = 480.0;
  int sink = 0;
  Future<int> runPass(int seed) async {
    final ScrollController scrollController = ScrollController();
    try {
      final Stopwatch sw = Stopwatch()..start();
      await tester.pumpWidget(
        _benchShell(
          child: MarkdownView.document(
            key: ValueKey<String>('container_items_$seed'),
            document: document,
            scrollController: scrollController,
            renderOptions: options,
            theme: _benchLightTheme,
            delegates: _benchDelegates,
          ),
        ),
      );
      for (int step = 1; step <= scrollSteps; step++) {
        scrollController.jumpTo(
          math.min(
            step * stepPixels,
            scrollController.position.maxScrollExtent,
          ),
        );
        await tester.pump();
      }
      sw.stop();
      sink ^= scrollController.position.pixels.toInt();
      expect(tester.takeException(), isNull);
      return sw.elapsedMicroseconds;
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      scrollController.dispose();
    }
  }

  for (int w = 0; w < warmupSamples; w++) {
    await runPass(-1 - w);
  }
  final List<double> elapsedUs = <double>[];
  for (int s = 0; s < samples; s++) {
    elapsedUs.add((await runPass(s)).toDouble());
  }
  if (sink == -1) {
    stderr.writeln('unreachable sink guard: $sink');
  }
  final int peakRss = ProcessInfo.maxRss;
  final List<double> inOrder = List<double>.unmodifiable(elapsedUs);
  elapsedUs.sort();
  return WorkloadRoundSample(
    id: id,
    label: label,
    medianUs: _round2(_medianSorted(elapsedUs)),
    sampleCount: elapsedUs.length,
    peakRssBytes: peakRss,
    samplesUs: inOrder,
  );
}

Future<WorkloadRoundSample> _measureScroll5000Lines({
  required WidgetTester tester,
  required String id,
  required String label,
  required MarkdownDocument document,
  required int warmupSamples,
  required int samples,
}) async {
  const int scrollSteps = 25;
  const double stepPixels = 480.0;
  final String targetAnchorSlug = document.outline.length > 15
      ? document.outline[15].slug
      : document.outline.first.slug;

  final ScrollController scrollController = ScrollController();
  final MarkdownController mdController = MarkdownController(
    initialDocument: document,
  );
  await tester.pumpWidget(
    _benchShell(
      child: MarkdownView.document(
        document: document,
        controller: mdController,
        scrollController: scrollController,
        theme: _benchLightTheme,
        delegates: _benchDelegates,
      ),
    ),
  );
  expect(scrollController.hasClients, isTrue);

  int sink = 0;
  try {
    Future<int> runSinglePass() async {
      scrollController.jumpTo(0.0);
      await tester.pump();
      final Stopwatch sw = Stopwatch()..start();
      for (int step = 1; step <= scrollSteps; step++) {
        final double maxExtent = scrollController.position.maxScrollExtent;
        final double target = math.min(step * stepPixels, maxExtent);
        scrollController.jumpTo(target);
        await tester.pump();
        sink ^= mdController.readingPlace.blockIndex;
      }
      bool anchorDone = false;
      final Future<bool> anchorFuture = mdController
          .scrollToAnchor(targetAnchorSlug, duration: Duration.zero)
          .whenComplete(() {
            anchorDone = true;
          });
      for (int hop = 0; hop < 20 && !anchorDone; hop++) {
        await tester.pump();
      }
      if (await anchorFuture) {
        sink ^= mdController.readingPlace.blockIndex;
      }
      sw.stop();
      expect(tester.takeException(), isNull);
      return sw.elapsedMicroseconds;
    }

    for (int w = 0; w < warmupSamples; w++) {
      await runSinglePass();
    }

    final List<double> perStepUs = <double>[];
    for (int s = 0; s < samples; s++) {
      final int passUs = await runSinglePass();
      final double unitUs = passUs / scrollSteps;
      perStepUs.add(unitUs);
    }

    if (sink == -1) {
      stderr.writeln('unreachable sink guard: $sink');
    }
    final int peakRss = ProcessInfo.maxRss;
    final List<double> inOrder = List<double>.unmodifiable(perStepUs);
    perStepUs.sort();
    return WorkloadRoundSample(
      id: id,
      label: label,
      medianUs: _round2(_medianSorted(perStepUs)),
      sampleCount: perStepUs.length,
      peakRssBytes: peakRss,
      samplesUs: inOrder,
    );
  } finally {
    await tester.pumpWidget(const SizedBox.shrink());
    scrollController.dispose();
    mdController.dispose();
  }
}

Future<WorkloadRoundSample> _measureKeystrokeDocumentRebuild({
  required WidgetTester tester,
  required String id,
  required String label,
  required MarkdownEngine engine,
  required KeystrokeSequenceFixture fixture,
  required int warmupSamples,
  required int samples,
}) async {
  final IncrementalMarkdownParser incrementalParser = IncrementalMarkdownParser(
    engine: engine,
  );
  final MarkdownDocument initialDoc = engine.parse(fixture.initialSource);
  final int initialMeta = consumeDocumentMetadata(initialDoc);
  final int editCount = fixture.steps.length;

  final ValueNotifier<MarkdownDocument> docNotifier =
      ValueNotifier<MarkdownDocument>(initialDoc);
  final MarkdownController mdController = MarkdownController(
    initialDocument: initialDoc,
  );
  await tester.pumpWidget(
    _benchShell(
      child: ValueListenableBuilder<MarkdownDocument>(
        valueListenable: docNotifier,
        builder: (BuildContext context, MarkdownDocument doc, _) =>
            MarkdownView.document(
              document: doc,
              controller: mdController,
              theme: _benchLightTheme,
              delegates: _benchDelegates,
            ),
      ),
    ),
  );

  int sink = initialMeta;
  try {
    Future<int> runSingleSequence() async {
      docNotifier.value = initialDoc;
      await tester.pump();
      MarkdownDocument currentDoc = initialDoc;
      final Stopwatch sw = Stopwatch()..start();
      for (final KeystrokeEditStep step in fixture.steps) {
        currentDoc = incrementalParser
            .parseIncremental(
              step.source,
              previousDocument: currentDoc,
              editStartOffset: step.editStartOffset,
              editOldEndOffset: step.editOldEndOffset,
              editNewEndOffset: step.editNewEndOffset,
            )
            .document;
        sink ^= consumeDocumentMetadata(currentDoc);
        docNotifier.value = currentDoc;
        await tester.pump();
      }
      sw.stop();
      expect(tester.takeException(), isNull);
      return sw.elapsedMicroseconds;
    }

    for (int w = 0; w < warmupSamples; w++) {
      await runSingleSequence();
    }

    final List<double> perEditUs = <double>[];
    for (int s = 0; s < samples; s++) {
      final int sequenceUs = await runSingleSequence();
      final double unitUs = sequenceUs / editCount;
      perEditUs.add(unitUs);
    }

    if (sink == -1) {
      stderr.writeln('unreachable sink guard: $sink');
    }
    final int peakRss = ProcessInfo.maxRss;
    final List<double> inOrder = List<double>.unmodifiable(perEditUs);
    perEditUs.sort();
    return WorkloadRoundSample(
      id: id,
      label: label,
      medianUs: _round2(_medianSorted(perEditUs)),
      sampleCount: perEditUs.length,
      peakRssBytes: peakRss,
      samplesUs: inOrder,
    );
  } finally {
    await tester.pumpWidget(const SizedBox.shrink());
    docNotifier.dispose();
    mdController.dispose();
  }
}

Future<WorkloadRoundSample> _measureKeystrokeDataRebuild({
  required WidgetTester tester,
  required String id,
  required String label,
  required MarkdownEngine engine,
  required KeystrokeSequenceFixture fixture,
  required int warmupSamples,
  required int samples,
}) async {
  final int editCount = fixture.steps.length;
  final ValueNotifier<String> sourceNotifier = ValueNotifier<String>(
    fixture.initialSource,
  );
  final MarkdownController mdController = MarkdownController();

  await tester.pumpWidget(
    _benchShell(
      child: ValueListenableBuilder<String>(
        valueListenable: sourceNotifier,
        builder: (BuildContext context, String data, _) => MarkdownView(
          data,
          engine: engine,
          controller: mdController,
          theme: _benchLightTheme,
          delegates: _benchDelegates,
        ),
      ),
    ),
  );

  int sink = consumeDocumentMetadata(mdController.document);
  try {
    Future<int> runSingleSequence() async {
      sourceNotifier.value = fixture.initialSource;
      await tester.pump();
      consumeDocumentMetadata(mdController.document);
      final Stopwatch sw = Stopwatch()..start();
      for (final KeystrokeEditStep step in fixture.steps) {
        sourceNotifier.value = step.source;
        await tester.pump();
        sink ^= consumeDocumentMetadata(mdController.document);
      }
      sw.stop();
      expect(tester.takeException(), isNull);
      return sw.elapsedMicroseconds;
    }

    for (int w = 0; w < warmupSamples; w++) {
      await runSingleSequence();
    }

    final List<double> perEditUs = <double>[];
    for (int s = 0; s < samples; s++) {
      final int sequenceUs = await runSingleSequence();
      final double unitUs = sequenceUs / editCount;
      perEditUs.add(unitUs);
    }

    if (sink == -1) {
      stderr.writeln('unreachable sink guard: $sink');
    }
    final int peakRss = ProcessInfo.maxRss;
    final List<double> inOrder = List<double>.unmodifiable(perEditUs);
    perEditUs.sort();
    return WorkloadRoundSample(
      id: id,
      label: label,
      medianUs: _round2(_medianSorted(perEditUs)),
      sampleCount: perEditUs.length,
      peakRssBytes: peakRss,
      samplesUs: inOrder,
    );
  } finally {
    await tester.pumpWidget(const SizedBox.shrink());
    sourceNotifier.dispose();
    mdController.dispose();
  }
}

Future<WorkloadRoundSample> _measureDocumentReaderUpdate({
  required WidgetTester tester,
  required String id,
  required String label,
  required MarkdownEngine engine,
  required K56EditFixture fixture,
  required int warmupSamples,
  required int samples,
}) async {
  final MarkdownDocumentReader reader = MarkdownDocumentReader(engine: engine);
  final MarkdownController mdController = MarkdownController();

  final MarkdownDocument? seeded = await tester.runAsync(
    () => reader.update(fixture.baseSource),
  );
  consumeDocumentMetadata(seeded!);

  await tester.pumpWidget(
    _benchShell(
      child: ValueListenableBuilder<MarkdownDocument>(
        valueListenable: reader,
        builder: (BuildContext context, MarkdownDocument doc, _) =>
            MarkdownView.document(
              document: doc,
              controller: mdController,
              theme: _benchLightTheme,
              delegates: _benchDelegates,
            ),
      ),
    ),
  );
  expect(tester.takeException(), isNull);

  int sink = 0;
  int stepCounter = 0;
  try {
    Future<int> runSingleUpdate() async {
      final String nextSource = stepCounter.isEven
          ? fixture.editedSource
          : fixture.baseSource;
      stepCounter++;
      final int bgBefore = reader.backgroundParseCount;
      final Stopwatch sw = Stopwatch()..start();
      final MarkdownDocument? updated = await tester.runAsync(
        () => reader.update(nextSource),
      );
      sink ^= consumeDocumentMetadata(updated!);
      await tester.pump();
      sw.stop();
      expect(reader.backgroundParseCount, bgBefore + 1);
      expect(tester.takeException(), isNull);
      return sw.elapsedMicroseconds;
    }

    for (int w = 0; w < warmupSamples; w++) {
      await runSingleUpdate();
    }

    final List<double> elapsedUs = <double>[];
    for (int s = 0; s < samples; s++) {
      final int updateUs = await runSingleUpdate();
      final double singleUs = updateUs.toDouble();
      elapsedUs.add(singleUs);
    }

    if (sink == -1) {
      stderr.writeln('unreachable sink guard: $sink');
    }
    final int peakRss = ProcessInfo.maxRss;
    final List<double> inOrder = List<double>.unmodifiable(elapsedUs);
    elapsedUs.sort();
    return WorkloadRoundSample(
      id: id,
      label: label,
      medianUs: _round2(_medianSorted(elapsedUs)),
      sampleCount: elapsedUs.length,
      peakRssBytes: peakRss,
      samplesUs: inOrder,
    );
  } finally {
    await tester.pumpWidget(const SizedBox.shrink());
    reader.dispose();
    mdController.dispose();
  }
}

double _medianSorted(List<double> sorted) {
  if (sorted.isEmpty) {
    return 0.0;
  }
  final int mid = sorted.length >> 1;
  if (sorted.length.isOdd) {
    return sorted[mid];
  }
  return (sorted[mid - 1] + sorted[mid]) * 0.5;
}

double _round2(double value) => (value * 100.0).roundToDouble() / 100.0;
