import 'dart:convert';
import 'dart:io';

/// One run in the append-only release_compare ledger.
final class LedgerEntry {
  /// Creates a [LedgerEntry].
  const LedgerEntry({
    required this.time,
    required this.purpose,
    required this.verdict,
    required this.diagnostic,
    this.clean = false,
    this.card,
    this.headTree,
    this.baseTree,
    this.harnessTree,
    this.headSha,
    this.dirty = false,
    this.sdk,
    this.runDir,
    this.attempt,
    this.error,
    this.workloads = const <String, Object?>{},
  });

  /// Parses a ledger line; returns `null` for a malformed one.
  static LedgerEntry? tryParse(String line) {
    try {
      final Map<String, Object?> j = jsonDecode(line) as Map<String, Object?>;
      return LedgerEntry(
        time: j['time'] as String,
        purpose: j['purpose'] as String,
        verdict: j['verdict'] as String,
        diagnostic: j['diagnostic'] as bool? ?? false,
        clean: j['clean'] as bool? ?? false,
        card: j['card'] as String?,
        headTree: j['headTree'] as String?,
        baseTree: j['baseTree'] as String?,
        harnessTree: j['harnessTree'] as String?,
        headSha: j['headSha'] as String?,
        dirty: j['dirty'] as bool? ?? false,
        sdk: j['sdk'] as String?,
        runDir: j['runDir'] as String?,
        attempt: (j['attempt'] as num?)?.toInt(),
        error: j['error'] as String?,
        workloads:
            (j['workloads'] as Map<String, Object?>?) ??
            const <String, Object?>{},
      );
    } on Object {
      return null;
    }
  }

  /// UTC time of the run.
  final String time;

  /// `card`, `release` or `calibration`.
  final String purpose;

  /// Overall verdict label (`PASS`, `LISTED`, `REVIEW`, `BLOCK`, `VOID`,
  /// `DIAGNOSTIC`, or `FAIL`, which other harness trees record), or `ERROR`
  /// for a run that stopped on an error after admission.
  final String verdict;

  /// Whether the run was DIAGNOSTIC.
  final bool diagnostic;

  /// Whether the run is clean: a gating PASS, the only verdict a card lands
  /// on unattended. LISTED, REVIEW and BLOCK are not clean.
  final bool clean;

  /// Card id (card runs).
  final String? card;

  /// Git tree of the head packages, when clean.
  final String? headTree;

  /// Git tree of the base packages (card runs), when clean.
  final String? baseTree;

  /// Git tree of the harness, when clean.
  final String? harnessTree;

  /// HEAD commit of the head checkout.
  final String? headSha;

  /// Whether the head checkout had uncommitted changes.
  final bool dirty;

  /// Dart SDK version.
  final String? sdk;

  /// Kept run directory.
  final String? runDir;

  /// Gating attempt number for the card (or purpose), when gating.
  final int? attempt;

  /// The class of the error that stopped an `ERROR` run.
  final String? error;

  /// Per workload, per pair: ratio, SE and verdict.
  final Map<String, Object?> workloads;

  /// Whether [other] measured identical content for the same purpose.
  bool sameContentAs(LedgerEntry other) =>
      purpose == other.purpose &&
      card == other.card &&
      headTree != null &&
      headTree == other.headTree &&
      baseTree == other.baseTree &&
      harnessTree == other.harnessTree &&
      sdk == other.sdk;

  /// Serializes this entry as one JSON line.
  String toLine() => jsonEncode(<String, Object?>{
    'time': time,
    'purpose': purpose,
    'card': ?card,
    'headTree': ?headTree,
    'baseTree': ?baseTree,
    'harnessTree': ?harnessTree,
    'headSha': ?headSha,
    'dirty': dirty,
    'sdk': ?sdk,
    'runDir': ?runDir,
    'verdict': verdict,
    'diagnostic': diagnostic,
    'clean': clean,
    'attempt': ?attempt,
    'error': ?error,
    'workloads': workloads,
  });
}

/// The append-only jsonl ledger of every release_compare run.
final class RunLedger {
  /// Creates a [RunLedger] at [path].
  RunLedger(this.path);

  /// The ledger file.
  final String path;

  /// Every parsable entry, oldest first.
  List<LedgerEntry> read() {
    final File f = File(path);
    if (!f.existsSync()) {
      return const <LedgerEntry>[];
    }
    return <LedgerEntry>[
      for (final String line in f.readAsLinesSync())
        if (line.trim().isNotEmpty) ?LedgerEntry.tryParse(line),
    ];
  }

  /// Appends [entry].
  void append(LedgerEntry entry) {
    final File f = File(path);
    f.parent.createSync(recursive: true);
    f.writeAsStringSync('${entry.toLine()}\n', mode: FileMode.append);
  }
}

/// What the ledger says about a planned run.
final class LedgerCheck {
  /// Creates a [LedgerCheck].
  const LedgerCheck({
    required this.attempt,
    required this.previous,
    required this.diagnosticRunsOnHeadTree,
    required this.attemptsOnBaseTree,
    this.identicalTo,
    this.refusal,
  });

  /// This run's gating attempt number for its card (or purpose).
  final int attempt;

  /// Earlier gating attempts for the same card (or purpose).
  final List<LedgerEntry> previous;

  /// DIAGNOSTIC runs recorded on this head tree.
  final int diagnosticRunsOnHeadTree;

  /// Gating attempts on this base tree under any card id.
  final int attemptsOnBaseTree;

  /// The earlier attempt number with identical content, if any.
  final int? identicalTo;

  /// Why the run is refused (a decided verdict on identical content).
  final String? refusal;

  /// The header line printed before timing.
  String get header {
    final String prev = previous.isEmpty
        ? 'none'
        : previous
              .map(
                (LedgerEntry e) =>
                    '${e.time} ${e.verdict} ${e.headTree ?? 'dirty'}',
              )
              .join('; ');
    final String same = identicalTo != null
        ? '; identical content to attempt $identicalTo'
        : '';
    return 'attempt $attempt (previous: $prev$same); diagnostic runs on this '
        'head tree: $diagnosticRunsOnHeadTree; attempts on this base tree '
        'under any card: $attemptsOnBaseTree';
  }
}

/// The verdicts that decide identical content: a gating run on content that
/// already has one of them is refused. REVIEW, VOID and ERROR leave a repeat
/// open.
const Set<String> decidedVerdicts = <String>{'PASS', 'LISTED', 'BLOCK', 'FAIL'};

/// Checks [planned] against [entries]: counts attempts and refuses a gating
/// run whose content already has a [decidedVerdicts] verdict.
LedgerCheck checkLedger(List<LedgerEntry> entries, LedgerEntry planned) {
  final List<LedgerEntry> gating = entries
      .where(
        (LedgerEntry e) =>
            !e.diagnostic &&
            e.purpose == planned.purpose &&
            e.card == planned.card,
      )
      .toList(growable: false);
  int? identical;
  String? refusal;
  for (int i = 0; i < gating.length; i++) {
    if (gating[i].sameContentAs(planned)) {
      identical = gating[i].attempt ?? i + 1;
      if (!planned.diagnostic && decidedVerdicts.contains(gating[i].verdict)) {
        refusal =
            'Refusing a second gating run on identical content: attempt '
            '$identical (${gating[i].time}) already recorded '
            '${gating[i].verdict}.';
      }
    }
  }
  return LedgerCheck(
    attempt: gating.length + 1,
    previous: gating,
    diagnosticRunsOnHeadTree: entries
        .where(
          (LedgerEntry e) =>
              e.diagnostic &&
              planned.headTree != null &&
              e.headTree == planned.headTree,
        )
        .length,
    attemptsOnBaseTree: planned.baseTree == null
        ? 0
        : entries
              .where(
                (LedgerEntry e) =>
                    !e.diagnostic && e.baseTree == planned.baseTree,
              )
              .length,
    identicalTo: identical,
    refusal: refusal,
  );
}

/// Git state of a directory: its tree when clean, the HEAD commit, and
/// whether it has uncommitted changes. `tree` is `null` outside git or when
/// dirty.
typedef TreeState = ({String? tree, String? headSha, bool clean});

/// Resolves [dir]'s [TreeState] with `git status --porcelain -- <dir>` and
/// `git rev-parse HEAD:<dir>`.
TreeState gitTreeState(String dir) {
  ProcessResult git(List<String> args) =>
      Process.runSync('git', args, workingDirectory: dir);
  try {
    final ProcessResult top = git(const <String>[
      'rev-parse',
      '--show-toplevel',
    ]);
    if (top.exitCode != 0) {
      return (tree: null, headSha: null, clean: false);
    }
    final String root = (top.stdout as String).trim();
    final String rel = Directory(dir).absolute.path.startsWith(root)
        ? Directory(dir).absolute.path
              .substring(root.length)
              .replaceFirst(RegExp(r'^/'), '')
        : '';
    final ProcessResult status = git(<String>[
      'status',
      '--porcelain',
      '--',
      '.',
    ]);
    final ProcessResult sha = git(const <String>['rev-parse', 'HEAD']);
    final String? headSha = sha.exitCode == 0
        ? (sha.stdout as String).trim()
        : null;
    final bool clean =
        status.exitCode == 0 && (status.stdout as String).trim().isEmpty;
    if (!clean) {
      return (tree: null, headSha: headSha, clean: false);
    }
    final ProcessResult tree = Process.runSync('git', <String>[
      'rev-parse',
      'HEAD:$rel',
    ], workingDirectory: root);
    return (
      tree: tree.exitCode == 0 ? (tree.stdout as String).trim() : null,
      headSha: headSha,
      clean: tree.exitCode == 0,
    );
  } on ProcessException {
    return (tree: null, headSha: null, clean: false);
  }
}
