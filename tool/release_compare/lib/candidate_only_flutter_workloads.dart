import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart' show MaterialApp, Scaffold;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';

import 'benchmark_workloads.dart';
import 'candidate_only_workloads.dart';
import 'core_workloads.dart';
import 'flutter_workloads.dart' show measureWidgetFirstBuild;

/// Runs the candidate-only Flutter workload [id] against the packages this
/// library is built with: [warmupSamples] unmeasured passes, then [samples]
/// timed passes recorded in order.
///
/// These workloads use API `0.2.1` lacks, so this library is never staged for
/// a comparison side; its figures stand alone and no verdict reads them.
///
/// Throws an [ArgumentError] when [id] is not in
/// [candidateOnlyFlutterWorkloads].
Future<WorkloadRoundSample> runCandidateOnlyFlutterWorkload({
  required WidgetTester tester,
  required String id,
  required int warmupSamples,
  required int samples,
}) {
  final CandidateOnlyFlutterWorkload workload = candidateOnlyFlutterWorkloads
      .firstWhere(
        (CandidateOnlyFlutterWorkload w) => w.descriptor.id == id,
        orElse: () => throw ArgumentError.value(
          id,
          'id',
          'not a candidate-only Flutter workload',
        ),
      );
  switch (id) {
    case 'flutter_container_items_open':
    case 'flutter_container_items_open_virtual':
      return _measureContainerItemsOpen(
        tester: tester,
        id: id,
        label: workload.descriptor.label,
        document: const MarkdownEngine().parse(buildContainerItemsFixture()),
        options: MarkdownRenderOptions(
          virtualizeContainerItems:
              id == 'flutter_container_items_open_virtual',
        ),
        warmupSamples: warmupSamples,
        samples: samples,
      );
    case 'flutter_github_html_heavy_view_first_build':
      final MarkdownDocument githubDocument = const MarkdownEngine().parse(
        buildHtmlHeavyReadmeDocument(),
        options: const MarkdownOptions.github(),
      );
      return measureWidgetFirstBuild(
        tester: tester,
        id: id,
        label: workload.descriptor.label,
        warmupSamples: warmupSamples,
        samples: samples,
        buildChild: (int seed) => MarkdownView.document(
          key: ValueKey<String>('github_html_heavy_$seed'),
          document: githubDocument,
          theme: const MarkdownThemeData.light(),
          delegates: const MarkdownBuilderDelegates(),
        ),
      );
    default:
      throw StateError('Unhandled candidate-only Flutter workload id "$id".');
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

/// First build, layout and a 20-step scroll of a long list, per pass, in an
/// `800x600` [MaterialApp] + [Scaffold] shell with the light theme and the
/// production-default delegates.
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
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 800,
              height: 600,
              child: MarkdownView.document(
                key: ValueKey<String>('container_items_$seed'),
                document: document,
                scrollController: scrollController,
                renderOptions: options,
                theme: const MarkdownThemeData.light(),
                delegates: const MarkdownBuilderDelegates(),
              ),
            ),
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
  final int mid = elapsedUs.length >> 1;
  final double median = elapsedUs.isEmpty
      ? 0.0
      : elapsedUs.length.isOdd
      ? elapsedUs[mid]
      : (elapsedUs[mid - 1] + elapsedUs[mid]) * 0.5;
  return WorkloadRoundSample(
    id: id,
    label: label,
    medianUs: (median * 100.0).roundToDouble() / 100.0,
    sampleCount: elapsedUs.length,
    peakRssBytes: peakRss,
    samplesUs: inOrder,
  );
}
