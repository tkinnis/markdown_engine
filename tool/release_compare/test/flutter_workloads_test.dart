import 'package:flutter/material.dart' show MaterialApp, Scaffold;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_release_compare/flutter_workloads.dart';
import 'package:markdown_engine_release_compare/release_compare.dart';

void main() {
  group('Flutter widget benchmark harness & sampling invariants', () {
    test('resolveFlutterSamplingConfig uses each workload\'s fixed timed-sample count in full mode and 2 in --tiny, never a timing-dependent count '
        '(Mutation: return a shared 15-sample count for every workload, or ignore --tiny)', () {
      // Mutation: return a shared 15-sample count for every workload, or ignore --tiny.
      final FlutterSamplingConfig full = resolveFlutterSamplingConfig(
        tiny: false,
      );
      expect(defaultFlutterBenchDelegates.enableBuiltInMath, isTrue);
      expect(defaultFlutterBenchDelegates.enableBuiltInMermaid, isTrue);
      expect(full.warmupSamples, defaultFlutterWarmupSamples);
      expect(full.warmupSamples, greaterThanOrEqualTo(15));
      for (final FlutterWorkloadDescriptor d in flutterWorkloadDescriptors) {
        expect(full.timedSamplesFor(d), d.timedSamples, reason: d.id);
        expect(d.timedSamples, greaterThanOrEqualTo(25), reason: d.id);
        expect(d.timedSamples.isOdd, isTrue, reason: d.id);
      }
      final FlutterWorkloadDescriptor small = flutterWorkloadDescriptors
          .firstWhere(
            (FlutterWorkloadDescriptor d) =>
                d.id == 'flutter_small_view_first_build',
          );
      expect(full.timedSamplesFor(small), defaultFlutterTimedSamples);
      final FlutterWorkloadDescriptor reader = flutterWorkloadDescriptors
          .firstWhere(
            (FlutterWorkloadDescriptor d) =>
                d.id == 'flutter_document_reader_5000_lines_update',
          );
      expect(full.timedSamplesFor(reader), 401);

      final FlutterSamplingConfig smoke = resolveFlutterSamplingConfig(
        tiny: true,
      );
      expect(smoke.warmupSamples, 1);
      expect(smoke.timedSamplesFor(small), 2);
      expect(smoke.timedSamplesFor(reader), 2);
    });

    testWidgets(
      'measureWidgetFirstBuild mounts the MaterialApp shell once outside timed swaps, times exactly the requested samples, and records them in execution order '
      '(Mutation: cold-inflate MaterialApp/Scaffold on each sample, grow the sample count from measured timings, or record samplesUs after sorting)',
      (WidgetTester tester) async {
        // Mutation: cold-inflate MaterialApp/Scaffold on each sample, grow the
        // sample count from measured timings, or record samplesUs after sorting.
        int shellBuildCount = 0;
        int childBuildCount = 0;

        final WorkloadRoundSample sample = await measureWidgetFirstBuild(
          tester: tester,
          id: 'synthetic_shell_once',
          label: 'Shell mounted once',
          warmupSamples: 2,
          samples: 3,
          shellBuilder: (Widget child) => Builder(
            builder: (BuildContext context) {
              shellBuildCount++;
              return MaterialApp(
                home: Scaffold(
                  body: SizedBox(width: 800, height: 600, child: child),
                ),
              );
            },
          ),
          buildChild: (int seed) => Builder(
            key: ValueKey<int>(seed),
            builder: (BuildContext context) {
              childBuildCount++;
              return Text('sample $seed');
            },
          ),
        );

        expect(shellBuildCount, 1);
        expect(childBuildCount, 5);
        expect(sample.sampleCount, 3);
        expect(sample.peakRssBytes, greaterThan(0));

        expect(sample.samplesUs, hasLength(3));

        // A fast (< 5 ms) widget keeps its requested count, and the recorded
        // samples keep execution order: a sample made slow on purpose stays
        // at its index.
        int fastChildBuilds = 0;
        final WorkloadRoundSample fastSample = await measureWidgetFirstBuild(
          tester: tester,
          id: 'synthetic_fast_under_5ms',
          label: 'Fast < 5 ms widget, fixed count',
          warmupSamples: 1,
          samples: 5,
          buildChild: (int seed) => Builder(
            key: ValueKey<int>(seed),
            builder: (BuildContext context) {
              fastChildBuilds++;
              if (seed == 1) {
                final Stopwatch spin = Stopwatch()..start();
                while (spin.elapsedMicroseconds < 20000) {}
              }
              return Text('fast $seed');
            },
          ),
        );
        expect(fastSample.sampleCount, 5);
        expect(fastChildBuilds, 1 + 5);
        final List<double> ordered = fastSample.samplesUs!;
        expect(ordered, hasLength(5));
        final double slowest = ordered.reduce(
          (double a, double b) => a > b ? a : b,
        );
        expect(ordered.indexOf(slowest), 1);
      },
    );

    testWidgets(
      'runSelectedFlutterWorkloadsWithTester collects the fixed sample count in full mode and exercises math, Mermaid, streaming, theme toggles, non-scrollable, and MarkdownDocumentReader.update '
      '(Mutation: disable enableBuiltInMath/enableBuiltInMermaid, pass the --tiny count in full mode, or break MarkdownDocumentReader.update / streaming)',
      (WidgetTester tester) async {
        // Mutation: disable enableBuiltInMath/enableBuiltInMermaid, pass the --tiny count in full mode, or break MarkdownDocumentReader.update / streaming.
        addTearDown(() async {
          MarkdownBuiltInRenderers.clearCaches();
          MarkdownBuiltInRenderers.resetCacheDefaults();
          await MarkdownBuiltInRenderers.dispose();
        });

        // 1. Full mode (tiny: false) on small view collects its fixed count.
        final List<FlutterWorkloadDescriptor> singleSmall =
            selectFlutterWorkloads(
              flutterWorkloadDescriptors,
              workloadIds: const <String>['flutter_small_view_first_build'],
            );
        final WorkerRoundPayload fullPayload =
            await runSelectedFlutterWorkloadsWithTester(
              tester: tester,
              selectedSpecs: singleSmall,
              tiny: false,
            );
        expect(
          fullPayload.samples.single.sampleCount,
          defaultFlutterTimedSamples,
        );
        expect(
          fullPayload.samples.single.samplesUs,
          hasLength(defaultFlutterTimedSamples),
        );
        expect(fullPayload.samples.single.peakRssBytes, greaterThan(0));

        // 2. Smoke run across the rich Flutter workloads (built-in math + Mermaid
        // cold/warm, mixed streaming, non-scrollable, theme toggle, and
        // >=4096-unit background isolate MarkdownDocumentReader.update).
        final List<FlutterWorkloadDescriptor> richDescriptors =
            selectFlutterWorkloads(
              flutterWorkloadDescriptors,
              workloadIds: const <String>[
                'flutter_small_non_scrollable_first_build',
                'flutter_streaming_mixed_30_chunks',
                'flutter_math_mermaid_cold_first_build',
                'flutter_math_mermaid_warm_first_build',
                'flutter_theme_toggle_light_dark',
                'flutter_document_reader_5000_lines_update',
              ],
            );
        final WorkerRoundPayload richPayload =
            await runSelectedFlutterWorkloadsWithTester(
              tester: tester,
              selectedSpecs: richDescriptors,
              tiny: true,
            );
        expect(richPayload.samples.length, 6);
        for (final WorkloadRoundSample sample in richPayload.samples) {
          expect(sample.sampleCount, 2, reason: sample.id);
          expect(sample.medianUs, greaterThan(0.0), reason: sample.id);
          expect(sample.peakRssBytes, greaterThan(0), reason: sample.id);
        }
      },
    );
  });
}
