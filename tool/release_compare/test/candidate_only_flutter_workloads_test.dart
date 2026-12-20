import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_release_compare/candidate_only_flutter_workloads.dart';
import 'package:markdown_engine_release_compare/release_compare.dart';

void main() {
  testWidgets(
    'every candidate-only Flutter workload runs against the checkout\'s '
    'packages and times the requested samples '
    '(Mutation: drop a case from runCandidateOnlyFlutterWorkload, or time a '
    'fixed sample count)',
    (WidgetTester tester) async {
      // Mutation: drop a switch arm, fix samples, or set timedSamples: 41.
      addTearDown(() async {
        MarkdownBuiltInRenderers.clearCaches();
        MarkdownBuiltInRenderers.resetCacheDefaults();
        await MarkdownBuiltInRenderers.dispose();
      });
      expect(
        candidateOnlyFlutterWorkloads
            .map((CandidateOnlyFlutterWorkload w) => w.descriptor.id)
            .toList(),
        <String>[
          'flutter_container_items_open',
          'flutter_container_items_open_virtual',
          'flutter_github_html_heavy_view_first_build',
          'flutter_float_flow_first_build',
          'flutter_float_flow_keystroke_github',
        ],
      );
      final CandidateOnlyFlutterWorkload githubHtmlHeavy =
          candidateOnlyFlutterWorkloads.firstWhere(
            (CandidateOnlyFlutterWorkload w) =>
                w.descriptor.id == 'flutter_github_html_heavy_view_first_build',
          );
      final FlutterWorkloadDescriptor comparedHtmlHeavy =
          flutterWorkloadDescriptors.firstWhere(
            (FlutterWorkloadDescriptor d) =>
                d.id == 'flutter_html_heavy_view_first_build',
          );
      expect(githubHtmlHeavy.descriptor.label, isNotEmpty);
      // Mutation: set timedSamples: 41 on the github_html_heavy workload.
      expect(githubHtmlHeavy.descriptor.timedSamples, 81);
      expect(
        githubHtmlHeavy.descriptor.timedSamples,
        comparedHtmlHeavy.timedSamples,
      );
      expect(githubHtmlHeavy.api, contains('MarkdownOptions.github()'));
      expect(githubHtmlHeavy.api, contains('resolveHtml'));

      for (final CandidateOnlyFlutterWorkload w
          in candidateOnlyFlutterWorkloads) {
        final WorkloadRoundSample sample =
            await runCandidateOnlyFlutterWorkload(
              tester: tester,
              id: w.descriptor.id,
              warmupSamples: 1,
              samples: 3,
            );
        expect(sample.id, w.descriptor.id);
        expect(sample.label, w.descriptor.label);
        expect(sample.sampleCount, 3);
        expect(sample.samplesUs, hasLength(3));
        expect(sample.medianUs, greaterThan(0.0));
        expect(sample.peakRssBytes, greaterThan(0));
      }

      // Mutation: remove flutter_github_html_heavy_view_first_build's switch
      // arm (the runner throws Unhandled candidate-only Flutter workload id).
      final WorkloadRoundSample singleSample =
          await runCandidateOnlyFlutterWorkload(
            tester: tester,
            id: 'flutter_github_html_heavy_view_first_build',
            warmupSamples: 0,
            samples: 1,
          );
      expect(singleSample.id, 'flutter_github_html_heavy_view_first_build');
      expect(singleSample.label, githubHtmlHeavy.descriptor.label);
      expect(singleSample.sampleCount, 1);
      expect(singleSample.samplesUs, hasLength(1));
      expect(singleSample.medianUs, greaterThan(0.0));
      expect(tester.takeException(), isNull);

      expect(
        () => runCandidateOnlyFlutterWorkload(
          tester: tester,
          id: 'flutter_small_view_first_build',
          warmupSamples: 0,
          samples: 1,
        ),
        throwsArgumentError,
      );
    },
  );
}
