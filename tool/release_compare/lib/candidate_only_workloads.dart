import 'core_workloads.dart';
import 'github_preset_workloads.dart' show githubPresetApi;

/// A Flutter workload that exercises API `0.2.1` lacks.
///
/// `0.2.1` cannot compile it, so it has no counterpart to compare against and
/// is never part of a run's verdict: no staged package carries its source,
/// the gate never selects it, and every report lists it as candidate-only,
/// not compared. It runs against the harness's own packages (the checkout it
/// lives in) from `lib/candidate_only_flutter_workloads.dart`.
final class CandidateOnlyFlutterWorkload {
  /// Creates a [CandidateOnlyFlutterWorkload].
  const CandidateOnlyFlutterWorkload({
    required this.descriptor,
    required this.api,
  });

  /// The workload's id, label and timed-sample count.
  final FlutterWorkloadDescriptor descriptor;

  /// The post-`0.2.1` API the workload exercises.
  final String api;
}

/// The candidate-only Flutter workloads, in the order they run.
const List<CandidateOnlyFlutterWorkload> candidateOnlyFlutterWorkloads =
    <CandidateOnlyFlutterWorkload>[
      CandidateOnlyFlutterWorkload(
        descriptor: FlutterWorkloadDescriptor(
          id: 'flutter_container_items_open',
          label: '2,000-item list MarkdownView first build + 20-step scroll',
          timedSamples: 41,
        ),
        api: 'MarkdownRenderOptions(virtualizeContainerItems: false)',
      ),
      CandidateOnlyFlutterWorkload(
        descriptor: FlutterWorkloadDescriptor(
          id: 'flutter_container_items_open_virtual',
          label:
              '2,000-item list first build + 20-step scroll '
              '(virtualizeContainerItems)',
          timedSamples: 41,
        ),
        api: 'MarkdownRenderOptions(virtualizeContainerItems: true)',
      ),
      CandidateOnlyFlutterWorkload(
        descriptor: FlutterWorkloadDescriptor(
          id: 'flutter_github_html_heavy_view_first_build',
          label:
              'HTML-heavy README MarkdownView.document first build '
              '(MarkdownOptions.github)',
          timedSamples: 81,
        ),
        api: 'MarkdownOptions(resolveHtml: true) via MarkdownOptions.github()',
      ),
      CandidateOnlyFlutterWorkload(
        descriptor: FlutterWorkloadDescriptor(
          id: 'flutter_float_flow_first_build',
          label:
              'README with a floated logo and 40 blocks MarkdownView.document '
              'first build (MarkdownOptions.github)',
          timedSamples: 81,
        ),
        api:
            'MarkdownOptions(resolveHtml: true) via MarkdownOptions.github(), '
            'with a floated <img align="right">',
      ),
      CandidateOnlyFlutterWorkload(
        descriptor: FlutterWorkloadDescriptor(
          id: 'flutter_float_flow_keystroke_github',
          label:
              'Keystroke document replace in a 5,000-line document with a '
              'floated image every 10 blocks (30 edits, per-edit, '
              'MarkdownOptions.github)',
          timedSamples: 25,
        ),
        api:
            'MarkdownOptions(resolveHtml: true) via MarkdownOptions.github(), '
            'with floated <img align="left"> and <img align="right">',
      ),
    ];

/// The report's note on [candidateOnlyFlutterWorkloads]: each id with the
/// API that keeps it out of the comparison; then [githubPresetRows], the
/// GitHub-preset rows a run selected and does not compare because its base
/// lacks [githubPresetApi].
String candidateOnlyLimitation({
  List<String> githubPresetRows = const <String>[],
}) =>
    'Candidate-only, not compared: '
    '${candidateOnlyFlutterWorkloads.map((CandidateOnlyFlutterWorkload w) => '${w.descriptor.id} (${w.api})').join(', ')}. '
    'They exercise API 0.2.1 lacks, so no side of a run builds or times '
    'them and no verdict covers them.'
    '${githubPresetRows.isEmpty ? '' : ' The GitHub-preset rows ${githubPresetRows.join(', ')} exercise $githubPresetApi, which this run\'s base lacks, so no side builds or counts them and no verdict covers them.'}';
