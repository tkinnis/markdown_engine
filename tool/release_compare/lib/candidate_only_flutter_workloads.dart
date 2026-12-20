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
    case 'flutter_float_flow_first_build':
      final MarkdownDocument floatReadme = const MarkdownEngine().parse(
        buildFloatFlowReadmeDocument(),
        options: const MarkdownOptions.github(),
      );
      return measureWidgetFirstBuild(
        tester: tester,
        id: id,
        label: workload.descriptor.label,
        warmupSamples: warmupSamples,
        samples: samples,
        buildChild: (int seed) => MarkdownView.document(
          key: ValueKey<String>('float_flow_$seed'),
          document: floatReadme,
          theme: const MarkdownThemeData.light(),
          delegates: const MarkdownBuilderDelegates(),
        ),
      );
    case 'flutter_float_flow_keystroke_github':
      return _measureGithubKeystrokes(
        tester: tester,
        id: id,
        label: workload.descriptor.label,
        fixture: buildFloatFlowKeystrokeFixture(editCount: 30),
        warmupSamples: warmupSamples,
        samples: samples,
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

/// Source of a README whose logo floats right beside its title and
/// introduction, followed by headings, paragraphs, lists, quotes and code
/// blocks: 40 blocks after the logo's.
String buildFloatFlowReadmeDocument() {
  final StringBuffer buffer = StringBuffer()
    ..writeln(
      '<img align="right" width="160" height="160" alt="Project logo" '
      'src="https://example.com/logo.png">',
    )
    ..writeln()
    ..writeln('# Float Flow')
    ..writeln()
    ..writeln(
      'A parser and renderer whose introduction wraps beside the logo, with '
      '**strong** text, `inline code` and a [link](https://example.com/docs) '
      'long enough to take several lines beside the float.',
    );
  for (int i = 2; i < 40; i++) {
    buffer.writeln();
    switch (i % 5) {
      case 0:
        buffer.writeln('## Section $i');
      case 1:
        buffer.writeln(
          'Paragraph $i explains one part of the project in a few sentences '
          'of plain prose, with *emphasis* and a second sentence after it.',
        );
      case 2:
        buffer
          ..writeln('- Item $i with **strong** text')
          ..writeln('- Another item with `code`');
      case 3:
        buffer.writeln('> Quote $i: a note the reader should keep in mind.');
      default:
        buffer
          ..writeln('```dart')
          ..writeln('final int value$i = $i;')
          ..writeln('```');
    }
  }
  return buffer.toString();
}

/// A 30-step one-character keystroke sequence in the second block of a
/// 5,000-line document of 2,500 one-line paragraphs, every tenth of which
/// floats an image, left and right in turn.
KeystrokeSequenceFixture buildFloatFlowKeystrokeFixture({int editCount = 30}) {
  final StringBuffer buffer = StringBuffer();
  for (int k = 0; k < 2500; k++) {
    if (k > 0) {
      buffer.writeln();
    }
    if (k % 10 == 0) {
      buffer.write(
        '<img align="${k % 20 == 0 ? 'left' : 'right'}" width="100" '
        'height="60" alt="" src="https://example.com/float-$k.png">',
      );
      buffer.writeln('Host $k beside its float.');
    } else {
      buffer.writeln('Line $k of the document.');
    }
  }
  final String initial = buffer.toString();
  const String anchor = 'Line 1 of';
  final int insertAt = initial.indexOf(anchor) + 'Line 1'.length;
  final String prefix = initial.substring(0, insertAt);
  final String suffix = initial.substring(insertAt);
  const String typedChars = 'abcdefghijklmnopqrstuvwxyz0123456789';
  final StringBuffer typed = StringBuffer();
  final List<KeystrokeEditStep> steps = <KeystrokeEditStep>[];
  for (int i = 0; i < editCount; i++) {
    final int stepOffset = insertAt + i;
    typed.write(typedChars[i % typedChars.length]);
    steps.add(
      KeystrokeEditStep(
        source: '$prefix$typed$suffix',
        editStartOffset: stepOffset,
        editOldEndOffset: stepOffset,
        editNewEndOffset: stepOffset + 1,
      ),
    );
  }
  return KeystrokeSequenceFixture(initialSource: initial, steps: steps);
}

/// Per-edit time of [fixture]'s keystrokes under `MarkdownOptions.github()`:
/// each edit's incremental parse and the `MarkdownView.document` rebuild it
/// drives, in an `800x600` [MaterialApp] + [Scaffold] shell with the light
/// theme and the production-default delegates, mounted once.
Future<WorkloadRoundSample> _measureGithubKeystrokes({
  required WidgetTester tester,
  required String id,
  required String label,
  required KeystrokeSequenceFixture fixture,
  required int warmupSamples,
  required int samples,
}) async {
  const MarkdownOptions options = MarkdownOptions.github();
  const IncrementalMarkdownParser parser = IncrementalMarkdownParser();
  final MarkdownDocument initial = const MarkdownEngine().parse(
    fixture.initialSource,
    options: options,
  );
  final ValueNotifier<MarkdownDocument> documents =
      ValueNotifier<MarkdownDocument>(initial);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 800,
          height: 600,
          child: ValueListenableBuilder<MarkdownDocument>(
            valueListenable: documents,
            builder: (BuildContext context, MarkdownDocument document, _) =>
                MarkdownView.document(
                  document: document,
                  theme: const MarkdownThemeData.light(),
                  delegates: const MarkdownBuilderDelegates(),
                ),
          ),
        ),
      ),
    ),
  );
  int sink = consumeDocumentMetadata(initial);
  try {
    Future<int> runSequence() async {
      documents.value = initial;
      await tester.pump();
      MarkdownDocument current = initial;
      final Stopwatch sw = Stopwatch()..start();
      for (final KeystrokeEditStep step in fixture.steps) {
        current = parser
            .parseIncremental(
              step.source,
              previousDocument: current,
              editStartOffset: step.editStartOffset,
              editOldEndOffset: step.editOldEndOffset,
              editNewEndOffset: step.editNewEndOffset,
              options: options,
            )
            .document;
        sink ^= consumeDocumentMetadata(current);
        documents.value = current;
        await tester.pump();
      }
      sw.stop();
      expect(tester.takeException(), isNull);
      return sw.elapsedMicroseconds;
    }

    for (int w = 0; w < warmupSamples; w++) {
      await runSequence();
    }
    final List<double> perEditUs = <double>[];
    for (int s = 0; s < samples; s++) {
      perEditUs.add((await runSequence()) / fixture.steps.length);
    }
    if (sink == -1) {
      stderr.writeln('unreachable sink guard: $sink');
    }
    final int peakRss = ProcessInfo.maxRss;
    final List<double> inOrder = List<double>.unmodifiable(perEditUs);
    perEditUs.sort();
    final int mid = perEditUs.length >> 1;
    final double median = perEditUs.isEmpty
        ? 0.0
        : perEditUs.length.isOdd
        ? perEditUs[mid]
        : (perEditUs[mid - 1] + perEditUs[mid]) * 0.5;
    return WorkloadRoundSample(
      id: id,
      label: label,
      medianUs: (median * 100.0).roundToDouble() / 100.0,
      sampleCount: perEditUs.length,
      peakRssBytes: peakRss,
      samplesUs: inOrder,
    );
  } finally {
    await tester.pumpWidget(const SizedBox.shrink());
    documents.dispose();
  }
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
