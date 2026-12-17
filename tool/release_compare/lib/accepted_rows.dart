import 'layouts.dart';
import 'pooled_verdict.dart';
import 'verdict.dart';

/// What an accepted row's allowance covers.
enum AcceptedMeasure {
  /// Pooled timed-instructions-per-op delta allowance added to [workLine].
  work,

  /// Accepted H/R time ratio ceiling on a release run.
  time,
}

/// The runs an accepted entry applies to: the card runs of one card, or
/// release runs.
sealed class AcceptedScope {
  const AcceptedScope();

  /// Scopes an entry to the card runs given `--card` [card].
  const factory AcceptedScope.card(String card) = AcceptedCardScope;

  /// Scopes an entry to release runs (`--purpose release`).
  const factory AcceptedScope.release() = AcceptedReleaseScope;
}

/// An [AcceptedScope] naming the card runs of one card.
final class AcceptedCardScope extends AcceptedScope {
  /// Creates an [AcceptedCardScope] for [card].
  const AcceptedCardScope(this.card);

  /// The card name a card run is given with `--card`.
  final String card;

  @override
  String toString() => 'card $card';
}

/// An [AcceptedScope] naming release runs.
final class AcceptedReleaseScope extends AcceptedScope {
  /// Creates an [AcceptedReleaseScope].
  const AcceptedReleaseScope();

  @override
  String toString() => 'release';
}

/// One owner-accepted cost on one gated row, for the runs of its [scope].
///
/// A card-scoped entry accepts a cost the card itself adds, measured against
/// the card's base (H/B work), and applies only to card runs given that card's
/// name, so a cost accepted for one card never hides the same row's cost in
/// another card's run. A release-scoped entry accepts a cost the release
/// carries over `0.2.1` (H/R work or time) and applies only to release runs.
/// [AcceptedRun.applies] decides whether an entry applies to a run.
final class AcceptedRow {
  /// Creates an [AcceptedRow].
  const AcceptedRow({
    required this.workload,
    required this.scope,
    required this.measure,
    required this.allowance,
    required this.decision,
    required this.cause,
  });

  /// A gated workload id, core or Flutter.
  final String workload;

  /// The runs this entry applies to.
  final AcceptedScope scope;

  /// Measure this allowance covers.
  final AcceptedMeasure measure;

  /// Accepted figure: for [AcceptedMeasure.work], a fraction added to
  /// [workLine] (`0.0008` is `+0.08%`); for [AcceptedMeasure.time], the
  /// accepted H/R ratio (`1.043`).
  final double allowance;

  /// Names the owner decision, printed in the label.
  final String decision;

  /// The cost it covers, printed in the report.
  final String cause;
}

/// The run owner-accepted entries are matched against: its [purpose] and, on
/// a card run, the [card] name it is given with `--card`.
final class AcceptedRun {
  /// Creates an [AcceptedRun] of [purpose], naming [card] on a card run.
  const AcceptedRun(this.purpose, {this.card});

  /// The run's purpose (`--purpose`).
  final LayoutPurpose purpose;

  /// The card a card run is given (`--card`), or `null`.
  final String? card;

  /// Whether [row] applies to this run: its measure applies to [purpose]
  /// ([acceptedMeasureApplies]) and its scope names this run, an
  /// [AcceptedCardScope] a card run given the same [card] and an
  /// [AcceptedReleaseScope] a release run.
  bool applies(AcceptedRow row) =>
      acceptedMeasureApplies(row.measure, purpose) &&
      switch (row.scope) {
        AcceptedCardScope(card: final String scoped) =>
          purpose == LayoutPurpose.card && card == scoped,
        AcceptedReleaseScope() => purpose == LayoutPurpose.release,
      };
}

const String _midEditDecision = 'owner: mid-edit median on a collection sample';
const String _midEditCause =
    'about half the samples of one edit hold a young-generation collection, '
    'so the median lands on one; without collections the edit does less work '
    'than the base and allocates less';

const String _treeBuilderDecision = 'owner: HTML5 tree builder cost';
const String _treeBuilderCause =
    "the per-block HTML5 tree builder reproduces the sanitizer's parse of "
    'each HTML block';

const String _positionsDecision =
    'owner: exact source positions and recorded runs';
const String _parseCause =
    'table cells record their source starts and own spans, and paragraphs '
    'record decoded runs for exact inline spans';
const String _commonMarkParseCause =
    'paragraphs record decoded runs for exact inline spans, and the block '
    'budget keeps refusal bookkeeping';
const String _reparseCause =
    'each reparse records decoded paragraph runs for exact inline spans, and '
    'the block budget keeps refusal bookkeeping';

const String _residualDecision = 'owner: residual cost after the fix round';
const String _flagsCause =
    'paragraph-kind flags stored on every shifted paragraph';
const String _guideCause =
    'collection samples on the median; under the base without collections';
const String _bookkeepingCause =
    'table and walker bookkeeping for HTML-built tables and block paths, '
    'spread over the parse';

const String _releaseDecision = 'owner: wave-2 cost over 0.2.1 accepted';
const String _guideReleaseCause =
    'young-generation collections land on the median sample; without '
    'collections the parse does less work than 0.2.1';

const AcceptedScope _w1 = AcceptedScope.card('w1');
const AcceptedScope _w2 = AcceptedScope.card('w2');
const AcceptedScope _w4 = AcceptedScope.card('w4');
const AcceptedScope _release = AcceptedScope.release();

/// The owner-accepted rows: each one a cost a run of its scope measured and
/// the owner accepted.
const List<AcceptedRow> acceptedRows = <AcceptedRow>[
  AcceptedRow(
    workload: 'core_div_paragraphs_mid_edit_github',
    scope: _w1,
    measure: AcceptedMeasure.work,
    allowance: 0.0029,
    decision: _midEditDecision,
    cause: _midEditCause,
  ),
  AcceptedRow(
    workload: 'core_div_paragraphs_mid_edit_github_comment',
    scope: _w1,
    measure: AcceptedMeasure.work,
    allowance: 0.0029,
    decision: _midEditDecision,
    cause: _midEditCause,
  ),
  AcceptedRow(
    workload: 'core_small_parse_html_default',
    scope: _w2,
    measure: AcceptedMeasure.work,
    allowance: 0.0062,
    decision: _positionsDecision,
    cause: _parseCause,
  ),
  AcceptedRow(
    workload: 'core_small_parse_html_gfm',
    scope: _w2,
    measure: AcceptedMeasure.work,
    allowance: 0.0027,
    decision: _positionsDecision,
    cause: _parseCause,
  ),
  AcceptedRow(
    workload: 'core_small_parse_html_extended',
    scope: _w2,
    measure: AcceptedMeasure.work,
    allowance: 0.0058,
    decision: _positionsDecision,
    cause: _parseCause,
  ),
  AcceptedRow(
    workload: 'core_medium_parse_html_default',
    scope: _w2,
    measure: AcceptedMeasure.work,
    allowance: 0.0117,
    decision: _positionsDecision,
    cause: _parseCause,
  ),
  AcceptedRow(
    workload: 'core_medium_parse_html_commonmark',
    scope: _w2,
    measure: AcceptedMeasure.work,
    allowance: 0.0024,
    decision: _positionsDecision,
    cause: _commonMarkParseCause,
  ),
  AcceptedRow(
    workload: 'core_medium_parse_html_gfm',
    scope: _w2,
    measure: AcceptedMeasure.work,
    allowance: 0.0124,
    decision: _positionsDecision,
    cause: _parseCause,
  ),
  AcceptedRow(
    workload: 'core_medium_parse_html_extended',
    scope: _w2,
    measure: AcceptedMeasure.work,
    allowance: 0.0118,
    decision: _positionsDecision,
    cause: _parseCause,
  ),
  AcceptedRow(
    workload: 'core_html_heavy_parse_html_default',
    scope: _w2,
    measure: AcceptedMeasure.work,
    allowance: 0.0111,
    decision: _positionsDecision,
    cause: _parseCause,
  ),
  AcceptedRow(
    workload: 'core_html_heavy_parse_html_gfm',
    scope: _w2,
    measure: AcceptedMeasure.work,
    allowance: 0.0048,
    decision: _positionsDecision,
    cause: _parseCause,
  ),
  AcceptedRow(
    workload: 'core_html_heavy_parse_html_extended',
    scope: _w2,
    measure: AcceptedMeasure.work,
    allowance: 0.0078,
    decision: _positionsDecision,
    cause: _parseCause,
  ),
  AcceptedRow(
    workload: 'core_5000_lines_parse_html_default',
    scope: _w2,
    measure: AcceptedMeasure.work,
    allowance: 0.0124,
    decision: _positionsDecision,
    cause: _parseCause,
  ),
  AcceptedRow(
    workload: 'core_5000_lines_parse_html_gfm',
    scope: _w2,
    measure: AcceptedMeasure.work,
    allowance: 0.0116,
    decision: _positionsDecision,
    cause: _parseCause,
  ),
  AcceptedRow(
    workload: 'core_5000_lines_parse_html_extended',
    scope: _w2,
    measure: AcceptedMeasure.work,
    allowance: 0.0123,
    decision: _positionsDecision,
    cause: _parseCause,
  ),
  AcceptedRow(
    workload: 'core_guide_550kb_parse_html_default',
    scope: _w2,
    measure: AcceptedMeasure.work,
    allowance: 0.0129,
    decision: _positionsDecision,
    cause: _parseCause,
  ),
  AcceptedRow(
    workload: 'core_guide_550kb_parse_html_gfm',
    scope: _w2,
    measure: AcceptedMeasure.work,
    allowance: 0.0331,
    decision: _positionsDecision,
    cause: _parseCause,
  ),
  AcceptedRow(
    workload: 'core_guide_550kb_parse_html_extended',
    scope: _w2,
    measure: AcceptedMeasure.work,
    allowance: 0.0022,
    decision: _positionsDecision,
    cause: _parseCause,
  ),
  AcceptedRow(
    workload: 'core_incremental_edit_middle',
    scope: _w2,
    measure: AcceptedMeasure.work,
    allowance: 0.0011,
    decision: _positionsDecision,
    cause: _reparseCause,
  ),
  AcceptedRow(
    workload: 'core_incremental_edit_end',
    scope: _w2,
    measure: AcceptedMeasure.work,
    allowance: 0.0011,
    decision: _positionsDecision,
    cause: _reparseCause,
  ),
  AcceptedRow(
    workload: 'core_incremental_linkdefs_prefix',
    scope: _w2,
    measure: AcceptedMeasure.work,
    allowance: 0.0011,
    decision: _positionsDecision,
    cause: _reparseCause,
  ),
  AcceptedRow(
    workload: 'core_incremental_footnote_reparse_edit',
    scope: _w2,
    measure: AcceptedMeasure.work,
    allowance: 0.0175,
    decision: _positionsDecision,
    cause: _reparseCause,
  ),
  AcceptedRow(
    workload: 'core_streaming_50_chunks',
    scope: _w2,
    measure: AcceptedMeasure.work,
    allowance: 0.0160,
    decision: _positionsDecision,
    cause: _reparseCause,
  ),
  AcceptedRow(
    workload: 'core_incremental_first_edit_only',
    scope: _w2,
    measure: AcceptedMeasure.work,
    allowance: 0.0030,
    decision: _positionsDecision,
    cause: _reparseCause,
  ),
  AcceptedRow(
    workload: 'core_streamed_then_edited',
    scope: _w2,
    measure: AcceptedMeasure.work,
    allowance: 0.0137,
    decision: _positionsDecision,
    cause: _reparseCause,
  ),
  AcceptedRow(
    workload: 'core_html_heavy_parse_html_github',
    scope: _w2,
    measure: AcceptedMeasure.work,
    allowance: 0.0839,
    decision: _treeBuilderDecision,
    cause: _treeBuilderCause,
  ),
  AcceptedRow(
    workload: 'core_html_heavy_parse_html_github_comment',
    scope: _w2,
    measure: AcceptedMeasure.work,
    allowance: 0.0875,
    decision: _treeBuilderDecision,
    cause: _treeBuilderCause,
  ),
  AcceptedRow(
    workload: 'core_showcase_parse_html_github',
    scope: _w2,
    measure: AcceptedMeasure.work,
    allowance: 0.0778,
    decision: _treeBuilderDecision,
    cause: _treeBuilderCause,
  ),
  AcceptedRow(
    workload: 'core_showcase_parse_html_github_comment',
    scope: _w2,
    measure: AcceptedMeasure.work,
    allowance: 0.0838,
    decision: _treeBuilderDecision,
    cause: _treeBuilderCause,
  ),
  AcceptedRow(
    workload: 'core_5000_lines_parse_html_github',
    scope: _w2,
    measure: AcceptedMeasure.work,
    allowance: 0.0121,
    decision: _positionsDecision,
    cause: _parseCause,
  ),
  AcceptedRow(
    workload: 'core_5000_lines_parse_html_github_comment',
    scope: _w2,
    measure: AcceptedMeasure.work,
    allowance: 0.0125,
    decision: _positionsDecision,
    cause: _parseCause,
  ),
  AcceptedRow(
    workload: 'core_stray_bold_stream_200_chunks_github',
    scope: _w2,
    measure: AcceptedMeasure.work,
    allowance: 0.0197,
    decision: _positionsDecision,
    cause: _reparseCause,
  ),
  AcceptedRow(
    workload: 'core_stray_bold_stream_200_chunks_github_comment',
    scope: _w2,
    measure: AcceptedMeasure.work,
    allowance: 0.0199,
    decision: _positionsDecision,
    cause: _reparseCause,
  ),
  AcceptedRow(
    workload: 'core_html_heavy_parse_html_default',
    scope: _w4,
    measure: AcceptedMeasure.work,
    allowance: 0.0017,
    decision: _residualDecision,
    cause: _bookkeepingCause,
  ),
  AcceptedRow(
    workload: 'core_html_heavy_parse_html_extended',
    scope: _w4,
    measure: AcceptedMeasure.work,
    allowance: 0.0012,
    decision: _residualDecision,
    cause: _bookkeepingCause,
  ),
  AcceptedRow(
    workload: 'core_5000_lines_parse_html_default',
    scope: _w4,
    measure: AcceptedMeasure.work,
    allowance: 0.0013,
    decision: _residualDecision,
    cause: _bookkeepingCause,
  ),
  AcceptedRow(
    workload: 'core_5000_lines_parse_html_gfm',
    scope: _w4,
    measure: AcceptedMeasure.work,
    allowance: 0.0017,
    decision: _residualDecision,
    cause: _bookkeepingCause,
  ),
  AcceptedRow(
    workload: 'core_5000_lines_parse_html_extended',
    scope: _w4,
    measure: AcceptedMeasure.work,
    allowance: 0.0018,
    decision: _residualDecision,
    cause: _bookkeepingCause,
  ),
  AcceptedRow(
    workload: 'core_guide_550kb_parse_html_default',
    scope: _w4,
    measure: AcceptedMeasure.work,
    allowance: 0.0208,
    decision: _residualDecision,
    cause: _guideCause,
  ),
  AcceptedRow(
    workload: 'core_guide_550kb_parse_html_extended',
    scope: _w4,
    measure: AcceptedMeasure.work,
    allowance: 0.0040,
    decision: _residualDecision,
    cause: _guideCause,
  ),
  AcceptedRow(
    workload: 'core_incremental_edit_top',
    scope: _w4,
    measure: AcceptedMeasure.work,
    allowance: 0.0021,
    decision: _residualDecision,
    cause: _bookkeepingCause,
  ),
  AcceptedRow(
    workload: 'core_incremental_edit_middle',
    scope: _w4,
    measure: AcceptedMeasure.work,
    allowance: 0.0013,
    decision: _residualDecision,
    cause: _bookkeepingCause,
  ),
  AcceptedRow(
    workload: 'core_incremental_linkdefs_suffix_paragraph',
    scope: _w4,
    measure: AcceptedMeasure.work,
    allowance: 0.0015,
    decision: _residualDecision,
    cause: _bookkeepingCause,
  ),
  AcceptedRow(
    workload: 'core_incremental_linkdefs_suffix_blocks',
    scope: _w4,
    measure: AcceptedMeasure.work,
    allowance: 0.0018,
    decision: _residualDecision,
    cause: _bookkeepingCause,
  ),
  AcceptedRow(
    workload: 'core_streaming_50_chunks',
    scope: _w4,
    measure: AcceptedMeasure.work,
    allowance: 0.0030,
    decision: _residualDecision,
    cause: _bookkeepingCause,
  ),
  AcceptedRow(
    workload: 'core_incremental_first_edit_only',
    scope: _w4,
    measure: AcceptedMeasure.work,
    allowance: 0.0027,
    decision: _residualDecision,
    cause: _bookkeepingCause,
  ),
  AcceptedRow(
    workload: 'core_streamed_then_edited',
    scope: _w4,
    measure: AcceptedMeasure.work,
    allowance: 0.0069,
    decision: _residualDecision,
    cause: _bookkeepingCause,
  ),
  AcceptedRow(
    workload: 'core_showcase_parse_html_github',
    scope: _w4,
    measure: AcceptedMeasure.work,
    allowance: 0.0018,
    decision: _residualDecision,
    cause: _bookkeepingCause,
  ),
  AcceptedRow(
    workload: 'core_showcase_parse_html_github_comment',
    scope: _w4,
    measure: AcceptedMeasure.work,
    allowance: 0.0016,
    decision: _residualDecision,
    cause: _bookkeepingCause,
  ),
  AcceptedRow(
    workload: 'core_5000_lines_parse_html_github',
    scope: _w4,
    measure: AcceptedMeasure.work,
    allowance: 0.0012,
    decision: _residualDecision,
    cause: _bookkeepingCause,
  ),
  AcceptedRow(
    workload: 'core_5000_lines_parse_html_github_comment',
    scope: _w4,
    measure: AcceptedMeasure.work,
    allowance: 0.0014,
    decision: _residualDecision,
    cause: _bookkeepingCause,
  ),
  AcceptedRow(
    workload: 'core_stray_bold_stream_200_chunks_github',
    scope: _w4,
    measure: AcceptedMeasure.work,
    allowance: 0.0021,
    decision: _residualDecision,
    cause: _bookkeepingCause,
  ),
  AcceptedRow(
    workload: 'core_stray_bold_stream_200_chunks_github_comment',
    scope: _w4,
    measure: AcceptedMeasure.work,
    allowance: 0.0014,
    decision: _residualDecision,
    cause: _bookkeepingCause,
  ),
  AcceptedRow(
    workload: 'core_div_paragraphs_mid_edit_github',
    scope: _w4,
    measure: AcceptedMeasure.work,
    allowance: 0.0052,
    decision: _residualDecision,
    cause: _flagsCause,
  ),
  AcceptedRow(
    workload: 'core_div_paragraphs_mid_edit_github_comment',
    scope: _w4,
    measure: AcceptedMeasure.work,
    allowance: 0.0051,
    decision: _residualDecision,
    cause: _flagsCause,
  ),
  AcceptedRow(
    workload: 'core_5000_lines_parse_html_default',
    scope: _release,
    measure: AcceptedMeasure.work,
    allowance: 0.0151,
    decision: _releaseDecision,
    cause: _parseCause,
  ),
  AcceptedRow(
    workload: 'core_5000_lines_parse_html_gfm',
    scope: _release,
    measure: AcceptedMeasure.work,
    allowance: 0.0164,
    decision: _releaseDecision,
    cause: _parseCause,
  ),
  AcceptedRow(
    workload: 'core_5000_lines_parse_html_extended',
    scope: _release,
    measure: AcceptedMeasure.work,
    allowance: 0.0193,
    decision: _releaseDecision,
    cause: _parseCause,
  ),
  AcceptedRow(
    workload: 'core_medium_parse_html_commonmark',
    scope: _release,
    measure: AcceptedMeasure.work,
    allowance: 0.0057,
    decision: _releaseDecision,
    cause: _commonMarkParseCause,
  ),
  AcceptedRow(
    workload: 'core_guide_550kb_parse_html_gfm',
    scope: _release,
    measure: AcceptedMeasure.work,
    allowance: 0.0118,
    decision: _releaseDecision,
    cause: _guideReleaseCause,
  ),
];

/// Formats the accepted listing label `listed: accepted (<decisions>)` from
/// [decisions] in table order.
String formatAcceptedLabel(Iterable<String> decisions) =>
    'listed: accepted (${decisions.join(', ')})';

/// Whether owner-accepted entries for [measure] apply to a run of [purpose]:
/// [LayoutPurpose.calibration] applies none, [LayoutPurpose.card] applies
/// [AcceptedMeasure.work] only, and [LayoutPurpose.release] applies both
/// [AcceptedMeasure.work] and [AcceptedMeasure.time].
bool acceptedMeasureApplies(AcceptedMeasure measure, LayoutPurpose purpose) =>
    switch (purpose) {
      LayoutPurpose.calibration => false,
      LayoutPurpose.card => measure == AcceptedMeasure.work,
      LayoutPurpose.release => true,
    };

/// Aggregated owner-accepted entries of one workload and one [AcceptedMeasure].
final class AcceptedAllowance {
  /// Creates an [AcceptedAllowance].
  const AcceptedAllowance({
    required this.measure,
    required this.allowance,
    required this.decisions,
    required this.causes,
  });

  /// Measure this allowance covers.
  final AcceptedMeasure measure;

  /// Sum of the entries' allowances for [AcceptedMeasure.work], or the single
  /// entry's ratio for [AcceptedMeasure.time].
  final double allowance;

  /// Decisions of the matching entries, in table order.
  final List<String> decisions;

  /// Causes of the matching entries, in table order.
  final List<String> causes;

  /// Listing label formatted as `listed: accepted (<decisions>)`.
  String get label => formatAcceptedLabel(decisions);
}

/// Looks up the [AcceptedAllowance] of [workload] and [measure] in [table]
/// for [run], from the entries [AcceptedRun.applies] admits, or returns `null`
/// when the row has no such entry.
///
/// Throws a [StateError] when [measure] is [AcceptedMeasure.time] and more
/// than one entry for [workload] applies to [run].
AcceptedAllowance? acceptedAllowanceOf(
  String workload,
  AcceptedMeasure measure, {
  required AcceptedRun run,
  List<AcceptedRow> table = acceptedRows,
}) {
  final List<AcceptedRow> matched = <AcceptedRow>[
    for (final AcceptedRow row in table)
      if (row.workload == workload &&
          row.measure == measure &&
          run.applies(row))
        row,
  ];
  if (matched.isEmpty) {
    return null;
  }
  double allowance = 0.0;
  if (measure == AcceptedMeasure.work) {
    for (final AcceptedRow row in matched) {
      allowance += row.allowance;
    }
  } else {
    if (matched.length > 1) {
      throw StateError(
        'Workload "$workload" has ${matched.length} time entries; at most '
        'one time entry is allowed per workload.',
      );
    }
    allowance = matched.single.allowance;
  }
  return AcceptedAllowance(
    measure: measure,
    allowance: allowance,
    decisions: List<String>.unmodifiable(<String>[
      for (final AcceptedRow row in matched) row.decision,
    ]),
    causes: List<String>.unmodifiable(<String>[
      for (final AcceptedRow row in matched) row.cause,
    ]),
  );
}

/// Checks [table] against [coreWorkloadIds], [flutterWorkloadIds] and
/// [countedWorkloadIds] (the counted core rows, judged on work alone, such as
/// the GitHub-preset rows), returning one diagnostic message per broken entry
/// and an empty list when the table is sound. A card scope names a card, and
/// a time entry is release-scoped because card runs apply no time entries.
List<String> checkAcceptedRows(
  List<AcceptedRow> table, {
  required Set<String> coreWorkloadIds,
  required Set<String> flutterWorkloadIds,
  Set<String> countedWorkloadIds = const <String>{},
}) {
  final List<String> problems = <String>[];
  final Set<String> seenTimeRows = <String>{};
  for (int i = 0; i < table.length; i++) {
    final AcceptedRow row = table[i];
    final List<String> reasons = <String>[];
    final bool isCounted = countedWorkloadIds.contains(row.workload);
    final bool isCore = isCounted || coreWorkloadIds.contains(row.workload);
    final bool isFlutter = flutterWorkloadIds.contains(row.workload);
    if (!isCore && !isFlutter) {
      reasons.add('unknown workload "${row.workload}"');
    } else if (isCore && isFlutter) {
      reasons.add(
        'workload "${row.workload}" is in both coreWorkloadIds and '
        'flutterWorkloadIds',
      );
    } else if (isFlutter && row.measure == AcceptedMeasure.work) {
      reasons.add('Flutter workload "${row.workload}" has no work count');
    } else if (isCounted && row.measure == AcceptedMeasure.time) {
      reasons.add('counted row "${row.workload}" has no time measure');
    }
    switch (row.scope) {
      case AcceptedCardScope(:final String card) when card.trim().isEmpty:
        reasons.add('empty card scope');
      case AcceptedCardScope(:final String card)
          when row.measure == AcceptedMeasure.time:
        reasons.add(
          'time entry scoped to card "$card" (time entries apply to release '
          'runs only)',
        );
      case AcceptedCardScope() || AcceptedReleaseScope():
        break;
    }
    if (row.decision.trim().isEmpty) {
      reasons.add('empty decision');
    }
    if (row.cause.trim().isEmpty) {
      reasons.add('empty cause');
    }
    if (!row.allowance.isFinite) {
      reasons.add('non-finite allowance ${row.allowance}');
    } else if (row.allowance <= 0.0) {
      reasons.add('non-positive allowance ${row.allowance}');
    } else if (row.measure == AcceptedMeasure.time && isCore != isFlutter) {
      final double line = isCore ? timeBlockRatio : flutterBlockRatio;
      if (row.allowance <= line) {
        reasons.add('time ratio ${row.allowance} must exceed $line');
      }
    }
    if (row.measure == AcceptedMeasure.time &&
        !seenTimeRows.add(row.workload)) {
      reasons.add('second time entry on "${row.workload}"');
    }
    if (reasons.isNotEmpty) {
      problems.add(
        'acceptedRows[$i] (${row.workload}, ${row.measure.name}): '
        '${reasons.join('; ')}',
      );
    }
  }
  return problems;
}
