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
      // Mutation: drop a case from runCandidateOnlyFlutterWorkload, or time a
      // fixed sample count.
      addTearDown(() async {
        MarkdownBuiltInRenderers.clearCaches();
        MarkdownBuiltInRenderers.resetCacheDefaults();
        await MarkdownBuiltInRenderers.dispose();
      });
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
