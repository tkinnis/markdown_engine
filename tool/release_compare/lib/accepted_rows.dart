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

/// One owner-accepted cost on one gated row.
final class AcceptedRow {
  /// Creates an [AcceptedRow].
  const AcceptedRow({
    required this.workload,
    required this.measure,
    required this.allowance,
    required this.decision,
    required this.cause,
  });

  /// A gated workload id, core or Flutter.
  final String workload;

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

/// The owner-accepted rows: each one a cost a card run measured and the owner
/// accepted.
const List<AcceptedRow> acceptedRows = <AcceptedRow>[
  AcceptedRow(
    workload: 'core_div_paragraphs_mid_edit_github',
    measure: AcceptedMeasure.work,
    allowance: 0.0029,
    decision: 'owner: mid-edit median on a collection sample',
    cause:
        'about half the samples of one edit hold a young-generation '
        'collection, so the median lands on one; without collections the '
        'edit does less work than the base and allocates less',
  ),
  AcceptedRow(
    workload: 'core_div_paragraphs_mid_edit_github_comment',
    measure: AcceptedMeasure.work,
    allowance: 0.0029,
    decision: 'owner: mid-edit median on a collection sample',
    cause:
        'about half the samples of one edit hold a young-generation '
        'collection, so the median lands on one; without collections the '
        'edit does less work than the base and allocates less',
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

/// Looks up the [AcceptedAllowance] of [workload] and [measure] in [table], or
/// returns `null` when the row has no entry of that measure.
///
/// Throws a [StateError] when [measure] is [AcceptedMeasure.time] and [table]
/// holds more than one matching entry for [workload].
AcceptedAllowance? acceptedAllowanceOf(
  String workload,
  AcceptedMeasure measure, {
  List<AcceptedRow> table = acceptedRows,
}) {
  final List<AcceptedRow> matched = <AcceptedRow>[
    for (final AcceptedRow row in table)
      if (row.workload == workload && row.measure == measure) row,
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
/// and an empty list when the table is sound.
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
