import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'accepted_rows.dart';
import 'candidate_only_workloads.dart';
import 'core_workloads.dart';
import 'gate_report.dart';
import 'github_preset_workloads.dart';
import 'host_cpu.dart';
import 'layouts.dart';
import 'ledger.dart';
import 'pooled_verdict.dart';
import 'rss_samples.dart';
import 'verdict.dart';
import 'work_counts.dart';
import 'workspace_builder.dart';

/// Default even number of alternating `(ref, cand)` / `(cand, ref)` rounds
/// executed per workload so each side runs first equally often.
const int defaultReleaseCompareRounds = 10;

/// Usage banner printed for `--help` / `-h`.
const String releaseCompareUsage =
    'Usage: dart run tool/release_compare.dart '
    '[--purpose card|release|calibration] [--card <id>] [--base <path>] '
    '[--candidate <path>] [--reference <path>] [--run-dir <dir>] '
    '[--ledger <path>] [--workload <id>] [--rounds <N>] '
    '[--core-only | --flutter-only] [--tiny] [--skip-idle-check] '
    '[--wait-for-idle <dur>] [--guard <side>=<dir>]... [--build-only] '
    '[--json]';

/// Everything a run's suites need, handed to a [GateSuitesExecutor].
final class GateRunPlan {
  /// Creates a [GateRunPlan].
  GateRunPlan({
    required this.options,
    required this.selected,
    required this.referencePaths,
    required this.candidatePaths,
    required this.runDir,
    required this.templatePackageDir,
    required this.runner,
    RssSampleLog? rssLog,
    this.basePaths,
    this.guardReferences = const <String, String>{},
  }) : rssLog = rssLog ?? RssSampleLog.inRunDir(runDir);

  /// Parsed options.
  final ReleaseCompareCliOptions options;

  /// Selected workloads.
  final SelectedGateWorkloads selected;

  /// `0.2.1` reference packages.
  final PackagePairPaths referencePaths;

  /// Head packages (the reference itself in calibration).
  final PackagePairPaths candidatePaths;

  /// Base packages (card runs).
  final PackagePairPaths? basePaths;

  /// Kept run directory.
  final String runDir;

  /// The harness package the workers are staged from.
  final String templatePackageDir;

  /// CPU unit runner.
  final CpuUnitRunner runner;

  /// Per-launch RSS sample log written between CPU units.
  final RssSampleLog rssLog;

  /// The identity guard's resolved reference directory per side.
  final Map<String, String> guardReferences;
}

/// Runs a [GateRunPlan]'s suites on the [GateStaging] the run checked before
/// it was admitted; injectable in tests.
typedef GateSuitesExecutor =
    Future<
      ({
        List<CoreLayoutResult> core,
        LayoutBuildSummary? layouts,
        List<WorkloadComparisonResult> flutter,
        List<RssComparisonResult> flutterRss,
      })
    >
    Function(GateRunPlan plan, GateStaging staging);

/// Stages every side a [GateRunPlan] builds and checks that each builds,
/// before the run is admitted; throws when a side does not build. Injectable
/// in tests.
typedef GateStager = Future<GateStaging> Function(GateRunPlan plan);

/// Parsed command-line options for the `release_compare` driver.
final class ReleaseCompareCliOptions {
  /// Creates a [ReleaseCompareCliOptions].
  const ReleaseCompareCliOptions({
    this.help = false,
    this.purpose = LayoutPurpose.release,
    this.card,
    this.basePath,
    this.runDir,
    this.ledgerPath,
    this.jsonOutput = false,
    this.skipIdleCheck = false,
    this.tiny = false,
    this.coreOnly = false,
    this.flutterOnly = false,
    this.rounds = defaultReleaseCompareRounds,
    this.candidatePath,
    this.referencePath,
    this.workloadIds = const <String>[],
    this.waitForIdle = Duration.zero,
    this.repoRoot,
    this.invocationCwd,
    this.guardReferences = const <String, String>{},
    this.buildOnly = false,
  });

  /// Whether `--help` or `-h` was requested.
  final bool help;

  /// Purpose of the run (`--purpose`, `release` by default).
  final LayoutPurpose purpose;

  /// Card id (`--card`, required for card runs).
  final String? card;

  /// Base checkout or `packages/` directory (`--base`, card runs).
  final String? basePath;

  /// Kept run directory (`--run-dir`).
  final String? runDir;

  /// Ledger path (`--ledger`); a path other than [defaultLedgerPath] makes the
  /// run DIAGNOSTIC.
  final String? ledgerPath;

  /// Whether this is a calibration run (`0.2.1` against itself).
  bool get selfCheck => purpose == LayoutPurpose.calibration;

  /// Whether `--json` output was requested.
  final bool jsonOutput;

  /// Whether `--skip-idle-check` was requested.
  final bool skipIdleCheck;

  /// Whether `--tiny` smoke-run iteration counts were requested.
  final bool tiny;

  /// Whether `--core-only` was requested.
  final bool coreOnly;

  /// Whether `--flutter-only` was requested.
  final bool flutterOnly;

  /// Number of interleaved rounds (`>= 1`).
  final int rounds;

  /// Optional explicit `--candidate` directory path.
  final String? candidatePath;

  /// Optional explicit `--reference` directory path.
  final String? referencePath;

  /// Optional `--workload` filter identifiers.
  final List<String> workloadIds;

  /// How long the pre-flight retries a busy host (`--wait-for-idle`,
  /// `<n>[s|m|h]`), every 30 s, before giving up.
  final Duration waitForIdle;

  /// Optional forwarded `--repo-root` directory path.
  final String? repoRoot;

  /// Optional forwarded `--invocation-cwd` directory path.
  final String? invocationCwd;

  /// The identity guard's reference directory per side (`--guard`, as
  /// `side=dir`, repeatable): every timed `.nm` of the side must equal the
  /// directory's. A side without one is unguarded.
  final Map<String, String> guardReferences;

  /// Whether `--build-only` was requested: stage every side the run would
  /// build, check that each compiles and that each Flutter stage loads, then
  /// stop, with no timing and no ledger line.
  final bool buildOnly;
}

/// Core and Flutter workloads selected for execution after applying suite and
/// `--workload` filters.
final class SelectedGateWorkloads {
  /// Creates a [SelectedGateWorkloads].
  const SelectedGateWorkloads({
    required this.coreWorkloads,
    required this.flutterWorkloads,
    this.githubPresetWorkloads = const <CoreWorkloadSpec>[],
  });

  /// Selected pure-Dart core workloads.
  final List<CoreWorkloadSpec> coreWorkloads;

  /// Selected GitHub-preset rows ([buildGithubPresetWorkloadSpecs]); a run
  /// compares them only when its base has the presets ([githubPresetPair]).
  final List<CoreWorkloadSpec> githubPresetWorkloads;

  /// Selected Flutter widget workload descriptors.
  final List<FlutterWorkloadDescriptor> flutterWorkloads;
}

/// Parses and validates CLI flags for `tool/release_compare.dart`.
///
/// Throws a [FormatException] when conflicting flags, invalid integers, missing
/// option values, or unknown flags are passed.
ReleaseCompareCliOptions parseReleaseCompareArgs(List<String> args) {
  if (args.contains('--help') || args.contains('-h')) {
    return const ReleaseCompareCliOptions(help: true);
  }

  LayoutPurpose purpose = LayoutPurpose.release;
  String? card;
  String? basePath;
  String? runDir;
  String? ledgerPath;
  bool jsonOutput = false;
  bool skipIdleCheck = false;
  bool tiny = false;
  bool coreOnly = false;
  bool flutterOnly = false;
  bool buildOnly = false;
  int rounds = defaultReleaseCompareRounds;
  String? candidatePath;
  String? referencePath;
  String? repoRoot;
  String? invocationCwd;
  Duration waitForIdle = Duration.zero;
  final List<String> workloadIds = <String>[];
  final Map<String, String> guardReferences = <String, String>{};

  String readRequiredValue(String flag, int index, {bool allowMinus = false}) {
    if (index >= args.length) {
      throw FormatException('$flag requires a value.');
    }
    final String next = args[index];
    if (next.startsWith('--') || (!allowMinus && next.startsWith('-'))) {
      throw FormatException('$flag requires a value.');
    }
    final String trimmed = next.trim();
    if (trimmed.isEmpty) {
      throw FormatException('$flag requires a non-empty value.');
    }
    return trimmed;
  }

  String readInlineValue(String flag, String rawArg) {
    final String trimmed = rawArg.substring(flag.length + 1).trim();
    if (trimmed.isEmpty) {
      throw FormatException('$flag requires a non-empty value.');
    }
    return trimmed;
  }

  void addWorkloads(String raw) {
    final List<String> tokens = raw
        .split(',')
        .map((String s) => s.trim())
        .where((String s) => s.isNotEmpty)
        .toList(growable: false);
    if (tokens.isEmpty) {
      throw const FormatException('--workload requires a non-empty id.');
    }
    workloadIds.addAll(tokens);
  }

  void addGuard(String raw) {
    final int eq = raw.indexOf('=');
    final String side = eq < 0 ? '' : raw.substring(0, eq).trim();
    final String dir = eq < 0 ? '' : raw.substring(eq + 1).trim();
    if (side.isEmpty || dir.isEmpty) {
      throw FormatException('--guard takes <side>=<dir> (got "$raw").');
    }
    if (guardReferences.containsKey(side)) {
      throw FormatException('--guard names side $side twice.');
    }
    guardReferences[side] = dir;
  }

  int parseRoundsValue(String raw) {
    final int? parsed = int.tryParse(raw);
    if (parsed == null) {
      throw FormatException('Invalid integer value "$raw" for --rounds.');
    }
    if (parsed < 2 || parsed.isOdd) {
      throw FormatException(
        '--rounds must be an even number >= 2, so each side runs first '
        'equally often (got $parsed).',
      );
    }
    return parsed;
  }

  for (int i = 0; i < args.length; i++) {
    final String arg = args[i];
    if (arg == '--purpose' || arg.startsWith('--purpose=')) {
      final String v = arg == '--purpose'
          ? readRequiredValue('--purpose', ++i)
          : readInlineValue('--purpose', arg);
      purpose = LayoutPurpose.values.firstWhere(
        (LayoutPurpose p) => p.name == v,
        orElse: () => throw FormatException(
          'Unknown --purpose "$v" (card, release or calibration).',
        ),
      );
    } else if (arg == '--card') {
      card = readRequiredValue('--card', ++i);
    } else if (arg.startsWith('--card=')) {
      card = readInlineValue('--card', arg);
    } else if (arg == '--base') {
      basePath = readRequiredValue('--base', ++i);
    } else if (arg.startsWith('--base=')) {
      basePath = readInlineValue('--base', arg);
    } else if (arg == '--run-dir') {
      runDir = readRequiredValue('--run-dir', ++i);
    } else if (arg.startsWith('--run-dir=')) {
      runDir = readInlineValue('--run-dir', arg);
    } else if (arg == '--ledger') {
      ledgerPath = readRequiredValue('--ledger', ++i);
    } else if (arg.startsWith('--ledger=')) {
      ledgerPath = readInlineValue('--ledger', arg);
    } else if (arg == '--json') {
      jsonOutput = true;
    } else if (arg == '--skip-idle-check') {
      skipIdleCheck = true;
    } else if (arg == '--tiny') {
      tiny = true;
    } else if (arg == '--core-only') {
      coreOnly = true;
    } else if (arg == '--flutter-only') {
      flutterOnly = true;
    } else if (arg == '--build-only') {
      buildOnly = true;
    } else if (arg == '--candidate') {
      candidatePath = readRequiredValue('--candidate', ++i);
    } else if (arg.startsWith('--candidate=')) {
      candidatePath = readInlineValue('--candidate', arg);
    } else if (arg == '--reference') {
      referencePath = readRequiredValue('--reference', ++i);
    } else if (arg.startsWith('--reference=')) {
      referencePath = readInlineValue('--reference', arg);
    } else if (arg == '--rounds') {
      rounds = parseRoundsValue(
        readRequiredValue('--rounds', ++i, allowMinus: true),
      );
    } else if (arg.startsWith('--rounds=')) {
      rounds = parseRoundsValue(readInlineValue('--rounds', arg));
    } else if (arg == '--workload') {
      addWorkloads(readRequiredValue('--workload', ++i));
    } else if (arg.startsWith('--workload=')) {
      addWorkloads(readInlineValue('--workload', arg));
    } else if (arg == '--wait-for-idle') {
      waitForIdle = parseWaitDuration(
        readRequiredValue('--wait-for-idle', ++i),
      );
    } else if (arg.startsWith('--wait-for-idle=')) {
      waitForIdle = parseWaitDuration(readInlineValue('--wait-for-idle', arg));
    } else if (arg == '--guard') {
      addGuard(readRequiredValue('--guard', ++i));
    } else if (arg.startsWith('--guard=')) {
      addGuard(readInlineValue('--guard', arg));
    } else if (arg == '--repo-root') {
      repoRoot = readRequiredValue('--repo-root', ++i);
    } else if (arg.startsWith('--repo-root=')) {
      repoRoot = readInlineValue('--repo-root', arg);
    } else if (arg == '--invocation-cwd') {
      invocationCwd = readRequiredValue('--invocation-cwd', ++i);
    } else if (arg.startsWith('--invocation-cwd=')) {
      invocationCwd = readInlineValue('--invocation-cwd', arg);
    } else {
      throw FormatException('Unknown argument "$arg".');
    }
  }

  if (coreOnly && flutterOnly) {
    throw const FormatException(
      'Cannot combine --core-only and --flutter-only.',
    );
  }
  if (purpose == LayoutPurpose.calibration && candidatePath != null) {
    throw const FormatException(
      'Cannot combine --purpose calibration and --candidate '
      '(calibration compares the reference checkout against itself).',
    );
  }
  if (purpose == LayoutPurpose.card && (card == null || basePath == null)) {
    throw const FormatException(
      '--purpose card requires --card <id> and --base <path>.',
    );
  }
  if (purpose != LayoutPurpose.card && basePath != null) {
    throw const FormatException('--base applies to --purpose card only.');
  }
  final List<String> sides = layoutSides(purpose);
  for (final String side in guardReferences.keys) {
    if (!sides.contains(side)) {
      throw FormatException(
        '--guard names side $side, which a ${purpose.name} run does not have '
        '(sides: ${sides.join(' ')}).',
      );
    }
  }

  return ReleaseCompareCliOptions(
    purpose: purpose,
    card: card,
    basePath: basePath,
    runDir: runDir,
    ledgerPath: ledgerPath,
    jsonOutput: jsonOutput,
    skipIdleCheck: skipIdleCheck,
    tiny: tiny,
    coreOnly: coreOnly,
    flutterOnly: flutterOnly,
    rounds: rounds,
    candidatePath: candidatePath,
    referencePath: referencePath,
    workloadIds: List<String>.unmodifiable(workloadIds),
    waitForIdle: waitForIdle,
    repoRoot: repoRoot,
    invocationCwd: invocationCwd,
    guardReferences: Map<String, String>.unmodifiable(guardReferences),
    buildOnly: buildOnly,
  );
}

String _homeOrFallback(Map<String, String> env, String fallback) {
  final String? home = env['HOME'];
  return home != null && home.isNotEmpty ? home : fallback;
}

/// [rawPath] resolved against [cwd], with a leading `~` expanded from
/// [env]'s `HOME` (or [cwd] when `HOME` is unset or empty).
String resolveGuardDir(String rawPath, String cwd, Map<String, String> env) {
  final String home = _homeOrFallback(env, cwd);
  final String expanded = rawPath == '~'
      ? home
      : rawPath.startsWith('~/')
      ? '$home/${rawPath.substring(2)}'
      : rawPath;
  return _resolveAgainstCwd(expanded, cwd);
}

/// Parses a `--wait-for-idle` duration: `<n>` seconds, or `<n>s`, `<n>m`,
/// `<n>h`.
///
/// Throws a [FormatException] on any other form.
Duration parseWaitDuration(String raw) {
  final RegExpMatch? m = RegExp(r'^(\d+)([smh]?)$').firstMatch(raw.trim());
  if (m == null) {
    throw FormatException(
      'Invalid --wait-for-idle duration "$raw" (use <n>, <n>s, <n>m or <n>h).',
    );
  }
  final int n = int.parse(m.group(1)!);
  switch (m.group(2)) {
    case 'm':
      return Duration(minutes: n);
    case 'h':
      return Duration(hours: n);
    default:
      return Duration(seconds: n);
  }
}

/// Resolves the core and Flutter workloads to execute for [options].
///
/// Throws an [ArgumentError] listing every valid workload identifier in the
/// enabled suite(s) when any requested `--workload` identifier is unknown.
SelectedGateWorkloads selectGateWorkloads({
  required ReleaseCompareCliOptions options,
  List<CoreWorkloadSpec>? availableCoreWorkloads,
  List<FlutterWorkloadDescriptor>? availableFlutterWorkloads,
}) {
  final List<CoreWorkloadSpec> corePool = options.flutterOnly
      ? const <CoreWorkloadSpec>[]
      : (availableCoreWorkloads ?? buildCoreWorkloadSpecs(tiny: options.tiny));
  final List<CoreWorkloadSpec> presetPool = options.flutterOnly
      ? const <CoreWorkloadSpec>[]
      : buildGithubPresetWorkloadSpecs(tiny: options.tiny);
  final List<FlutterWorkloadDescriptor> flutterPool = options.coreOnly
      ? const <FlutterWorkloadDescriptor>[]
      : (availableFlutterWorkloads ?? flutterWorkloadDescriptors);

  if (options.workloadIds.isEmpty) {
    return SelectedGateWorkloads(
      coreWorkloads: List<CoreWorkloadSpec>.unmodifiable(corePool),
      flutterWorkloads: List<FlutterWorkloadDescriptor>.unmodifiable(
        flutterPool,
      ),
      githubPresetWorkloads: List<CoreWorkloadSpec>.unmodifiable(presetPool),
    );
  }

  final List<String> availableIds = <String>[
    for (final CoreWorkloadSpec spec in corePool) spec.id,
    for (final CoreWorkloadSpec spec in presetPool) spec.id,
    for (final FlutterWorkloadDescriptor spec in flutterPool) spec.id,
  ];
  final Set<String> availableSet = availableIds.toSet();
  final Set<String> requested = <String>{};

  for (final String id in options.workloadIds) {
    final CandidateOnlyFlutterWorkload? candidateOnly =
        candidateOnlyFlutterWorkloads
            .where((CandidateOnlyFlutterWorkload w) => w.descriptor.id == id)
            .firstOrNull;
    if (candidateOnly != null) {
      throw ArgumentError(
        'Workload "$id" is candidate-only: it exercises '
        '${candidateOnly.api}, which 0.2.1 lacks, so no run compares it.',
      );
    }
    if (!availableSet.contains(id)) {
      throw ArgumentError(
        'Unknown workload id "$id". '
        'Available workload ids: ${availableIds.join(', ')}',
      );
    }
    requested.add(id);
  }

  return SelectedGateWorkloads(
    coreWorkloads: corePool
        .where((CoreWorkloadSpec spec) => requested.contains(spec.id))
        .toList(growable: false),
    flutterWorkloads: flutterPool
        .where((FlutterWorkloadDescriptor spec) => requested.contains(spec.id))
        .toList(growable: false),
    githubPresetWorkloads: presetPool
        .where((CoreWorkloadSpec spec) => requested.contains(spec.id))
        .toList(growable: false),
  );
}

/// The sides a [purpose] run probes for the GitHub presets
/// ([probeGithubPresets]): the head and the base the rows would be compared
/// against (B in a card run, R in a release run). Calibration compares
/// `0.2.1` with itself and probes none.
List<String> githubPresetProbeSides(LayoutPurpose purpose) => switch (purpose) {
  LayoutPurpose.card => const <String>['H', 'B'],
  LayoutPurpose.release => const <String>['H', 'R'],
  LayoutPurpose.calibration => const <String>[],
};

/// The pair (head, base) a [purpose] run compares the GitHub-preset rows on,
/// from each probed side's [support]: `(H, B)` in a card run and `(H, R)` in
/// a release run when both sides have the presets, and `null` (the rows are
/// listed as candidate-only, not compared) when the base does not, when no
/// side was probed, and in calibration.
///
/// Throws a [LayoutBuildError] when the base has the presets and the head
/// does not: a head that drops what its base has must not pass by leaving
/// the rows out.
(String, String)? githubPresetPair({
  required LayoutPurpose purpose,
  required Map<String, bool> support,
}) {
  final List<String> sides = githubPresetProbeSides(purpose);
  if (sides.isEmpty) {
    return null;
  }
  final String head = sides.first;
  final String base = sides.last;
  if (support[base] != true) {
    return null;
  }
  if (support[head] != true) {
    throw LayoutBuildError(
      'The base side $base has the GitHub presets ($githubPresetApi) and the '
      'head side $head does not.',
    );
  }
  return (head, base);
}

/// Environment variable naming the default ledger file; a run that appends to
/// it without `--ledger` (or with `--ledger` set to the same path) stays a
/// gating run.
const String releaseCompareLedgerEnv = 'RELEASE_COMPARE_LEDGER';

/// Environment variable naming the directory under which each run's default
/// run directory (`<stamp>-<purpose>`) is created.
const String releaseCompareRunsEnv = 'RELEASE_COMPARE_RUNS';

/// The per-user state directory the defaults fall under when their
/// environment variable is unset or empty:
/// `$HOME/.markdown_engine/release_compare` (`./.markdown_engine/release_compare`
/// when `HOME` is unset or empty).
String _defaultStateDir(Map<String, String> env) =>
    '${_homeOrFallback(env, '.')}/.markdown_engine/release_compare';

String? _nonEmptyEnv(Map<String, String> env, String name) {
  final String? value = env[name];
  return value != null && value.isNotEmpty ? value : null;
}

/// Default ledger path: [releaseCompareLedgerEnv] when set and non-empty,
/// otherwise `$HOME/.markdown_engine/release_compare/ledger.jsonl`.
String defaultLedgerPath(Map<String, String> env) =>
    _nonEmptyEnv(env, releaseCompareLedgerEnv) ??
    '${_defaultStateDir(env)}/ledger.jsonl';

/// Default kept run directory for a run started at [now] for [purpose]:
/// `<root>/<stamp>-<purpose>`, where `<root>` is [releaseCompareRunsEnv] when
/// set and non-empty, otherwise `$HOME/.markdown_engine/release_compare/runs`.
String defaultRunDir(
  Map<String, String> env,
  DateTime now,
  LayoutPurpose purpose,
) {
  final String stamp = now
      .toUtc()
      .toIso8601String()
      .replaceAll(':', '')
      .replaceAll('-', '')
      .split('.')
      .first;
  final String root =
      _nonEmptyEnv(env, releaseCompareRunsEnv) ??
      '${_defaultStateDir(env)}/runs';
  return '$root/$stamp-${purpose.name}';
}

/// Resolves the run directory (`--run-dir` when provided, otherwise
/// [defaultRunDir] for [now] and [purpose]) to a normalized absolute path
/// against [invocationCwd], expanding a leading `~` from [env]'s `HOME` (or
/// [invocationCwd] when `HOME` is unset or empty).
String resolveRunDir({
  required String? rawRunDir,
  required String invocationCwd,
  required Map<String, String> env,
  required DateTime now,
  required LayoutPurpose purpose,
}) => resolveGuardDir(
  rawRunDir ?? defaultRunDir(env, now, purpose),
  invocationCwd,
  env,
);

/// Why a run with [options] is DIAGNOSTIC: the flags and host states that
/// make it unfit for gating.
List<String> diagnosticReasonsFor(
  ReleaseCompareCliOptions options, {
  required bool hostIsMacOS,
  required String defaultLedger,
  required Map<String, TreeState> trees,
}) => <String>[
  if (options.workloadIds.isNotEmpty) '--workload subset',
  if (options.tiny) '--tiny',
  if (options.skipIdleCheck) '--skip-idle-check',
  if (options.coreOnly) '--core-only',
  if (options.flutterOnly) '--flutter-only',
  if (!hostIsMacOS) 'non-macOS host',
  if (options.ledgerPath != null && options.ledgerPath != defaultLedger)
    'non-default --ledger',
  for (final MapEntry<String, TreeState> e in trees.entries)
    if (e.value.tree == null) '${e.key} is not a clean git tree',
  for (final String side in requiredGuardSides(options.purpose))
    if (!options.guardReferences.containsKey(side))
      'no --guard reference for $side',
];

/// The sides a gating run must guard ([checkIdentityGuard]): R in card and
/// release runs, and R′ and B too in card runs. A card's H may stay
/// unguarded (a new head has no reference) and is disclosed in the report.
/// Calibration builds the references, so it guards none.
List<String> requiredGuardSides(LayoutPurpose purpose) => switch (purpose) {
  LayoutPurpose.card => const <String>['R', sideAa, 'B'],
  LayoutPurpose.release => const <String>['R'],
  LayoutPurpose.calibration => const <String>[],
};

String _packagesDirOf(PackagePairPaths p) =>
    Directory(p.corePackagePath).parent.path;

/// Executes the head-to-head `0.2.1` release regression gate CLI and returns
/// its exit code: `0` PASS; `1` BLOCK and DIAGNOSTIC; `2` CLI, reference,
/// ledger, staging and layout-build errors (an identity-guard refusal
/// included); `3` REVIEW and VOID (including a pre-flight refusal); `4`
/// LISTED.
///
/// Every side is staged and checked ([stageSuites], [defaultGateStager] by
/// default) before the run is admitted: a side that does not build exits `2`
/// before the idle pre-flight, with no ledger line.
///
/// [cpuClock] reads host-wide ticks and the gate's own CPU ([HostCpuClock] by
/// default); [idlePreflightWindow] is the length of the pre-flight window and
/// [idleRetryInterval] the wait between attempts under `--wait-for-idle`.
/// [treeStateOf], [hostIsMacOS] and [now] are injectable for tests.
Future<int> runReleaseCompareCli(
  List<String> args, {
  CpuClock? cpuClock,
  Duration idlePreflightWindow = defaultIdlePreflightWindow,
  Duration idleRetryInterval = defaultIdleRetryInterval,
  int? hostCores,
  Map<String, String>? environment,
  GateStager? stageSuites,
  GateSuitesExecutor? executeSuites,
  List<CpuUnitRecord> injectedCpuUnits = const <CpuUnitRecord>[],
  TreeState Function(String dir)? treeStateOf,
  bool? hostIsMacOS,
  DateTime Function()? now,
}) async {
  final ReleaseCompareCliOptions options;
  try {
    options = parseReleaseCompareArgs(args);
  } on FormatException catch (e) {
    stderr.writeln('ERROR: ${e.message}');
    return 2;
  }
  if (options.help) {
    stdout.writeln(releaseCompareUsage);
    return 0;
  }
  final SelectedGateWorkloads selected;
  try {
    selected = selectGateWorkloads(options: options);
  } on ArgumentError catch (e) {
    stderr.writeln('ERROR: ${e.message}');
    return 2;
  }

  final Map<String, String> env = environment ?? Platform.environment;
  final String invocationCwd = options.invocationCwd ?? Directory.current.path;
  final String repoRoot = options.repoRoot ?? _inferRepoRootFromCwd();
  final String templatePackageDir = '$repoRoot/tool/release_compare';

  // 1. Resolve and validate the reference, head and base package directories.
  final PackagePairPaths referencePaths;
  final PackagePairPaths candidatePaths;
  PackagePairPaths? basePaths;
  try {
    final String rawRefDir = options.referencePath != null
        ? _resolveAgainstCwd(options.referencePath!, invocationCwd)
        : resolveDefaultReferenceDir(
            repoRoot,
            invocationCwd: invocationCwd,
            environment: environment,
          );
    referencePaths = resolvePackagePairPaths(
      rawRefDir,
      roleLabel: 'reference (v0.2.1)',
    );
    if (options.selfCheck) {
      candidatePaths = referencePaths;
    } else {
      candidatePaths = resolvePackagePairPaths(
        options.candidatePath != null
            ? _resolveAgainstCwd(options.candidatePath!, invocationCwd)
            : '$repoRoot/packages',
        roleLabel: 'candidate',
      );
    }
    validateComparisonPackagePairs(
      referencePaths: referencePaths,
      candidatePaths: candidatePaths,
      selfCheck: options.selfCheck,
    );
    if (options.basePath != null) {
      basePaths = resolvePackagePairPaths(
        _resolveAgainstCwd(options.basePath!, invocationCwd),
        roleLabel: 'base',
      );
      if (_packagesDirOf(basePaths) == _packagesDirOf(candidatePaths)) {
        throw StateError('--base must differ from the candidate checkout.');
      }
    }
  } on Object catch (error) {
    stderr.writeln('ERROR: $error');
    return 2;
  }

  if (options.buildOnly) {
    return runBuildOnly(
      options: options,
      selected: selected,
      referencePaths: referencePaths,
      candidatePaths: candidatePaths,
      basePaths: basePaths,
      templatePackageDir: templatePackageDir,
    );
  }

  // 2. Content trees, DIAGNOSTIC reasons and the ledger.
  final TreeState Function(String) tree = treeStateOf ?? gitTreeState;
  final TreeState headTree = tree(_packagesDirOf(candidatePaths));
  final TreeState? baseTree = basePaths == null
      ? null
      : tree(_packagesDirOf(basePaths));
  final TreeState harnessTree = tree(templatePackageDir);
  final String ledgerDefault = defaultLedgerPath(env);
  final List<String> reasons = diagnosticReasonsFor(
    options,
    hostIsMacOS: hostIsMacOS ?? Platform.isMacOS,
    defaultLedger: ledgerDefault,
    trees: <String, TreeState>{
      'the head checkout': headTree,
      'the base checkout': ?baseTree,
      'the harness': harnessTree,
    },
  );
  final RunLedger ledger = RunLedger(options.ledgerPath ?? ledgerDefault);
  final DateTime startedAt = (now ?? DateTime.now)();
  final String sdk = Platform.version.split(' ').first;
  LedgerEntry entry(
    String verdict, {
    String? runDir,
    int? attempt,
    String? error,
    Map<String, Object?> workloads = const <String, Object?>{},
  }) => LedgerEntry(
    time: startedAt.toUtc().toIso8601String(),
    purpose: options.purpose.name,
    card: options.card,
    headTree: headTree.tree,
    baseTree: baseTree?.tree,
    harnessTree: harnessTree.tree,
    headSha: headTree.headSha,
    dirty: !headTree.clean,
    sdk: sdk,
    runDir: runDir,
    verdict: verdict,
    diagnostic: reasons.isNotEmpty,
    clean: verdict == 'PASS' && reasons.isEmpty,
    attempt: attempt,
    error: error,
    workloads: workloads,
  );
  final LedgerCheck check = checkLedger(ledger.read(), entry('PLANNED'));
  if (reasons.isEmpty && check.refusal != null) {
    stderr.writeln('ERROR: ${check.refusal}');
    return 2;
  }
  final int? attempt = reasons.isEmpty ? check.attempt : null;
  final String header = reasons.isEmpty
      ? '${check.header}; card ${options.card ?? options.purpose.name}'
      : 'DIAGNOSTIC (not an attempt); diagnostic runs on this head tree: '
            '${check.diagnosticRunsOnHeadTree}; gating attempts for this card: '
            '${check.previous.length}';
  (options.jsonOutput ? stderr : stdout).writeln('Ledger: $header');

  // 3. Staging. Every side is staged and must build before the run is
  // admitted, so a side that does not build exits 2 with no ledger line and
  // without waiting for an idle host.
  final CpuClock clock = cpuClock ?? HostCpuClock();
  late final String runDir;
  final CpuUnitRunner runner;
  final GateRunPlan plan;
  final GateStaging staging;
  bool runDirExisted = true;
  void removeStages() {
    final Directory stages = Directory('$runDir/stage');
    if (stages.existsSync()) {
      stages.deleteSync(recursive: true);
    }
    final Directory dir = Directory(runDir);
    if (!runDirExisted && dir.existsSync() && dir.listSync().isEmpty) {
      dir.deleteSync();
    }
  }

  try {
    runDir = resolveRunDir(
      rawRunDir: options.runDir,
      invocationCwd: invocationCwd,
      env: env,
      now: startedAt,
      purpose: options.purpose,
    );
    runDirExisted = Directory(runDir).existsSync();
    runner = CpuUnitRunner(clock: clock, log: stderr.writeln);
    plan = GateRunPlan(
      options: options,
      selected: selected,
      referencePaths: referencePaths,
      candidatePaths: candidatePaths,
      basePaths: basePaths,
      runDir: runDir,
      templatePackageDir: templatePackageDir,
      runner: runner,
      guardReferences: <String, String>{
        for (final MapEntry<String, String> e
            in options.guardReferences.entries)
          e.key: resolveGuardDir(e.value, invocationCwd, env),
      },
    );
  } on Object catch (error) {
    stderr.writeln('ERROR: ${error is StateError ? error.message : error}');
    return 2;
  }
  try {
    staging = await (stageSuites ?? defaultGateStager())(plan);
  } on Object catch (error) {
    removeStages();
    stderr.writeln('ERROR: ${error is StateError ? error.message : error}');
    return 2;
  }

  // Once admitted, every run leaves a ledger line: an error from here on
  // exits 2 and records ERROR with the error's class and the run directory,
  // which keeps its core stages for whoever debugs the error.
  Future<int> admitted() async {
    final _HostMetadata host = _collectHostMetadata(coresOverride: hostCores);
    final String hostSummary =
        '${host.cpuBrand} (${host.arch}), ${host.os}, ${host.cores} cores, '
        'Dart ${host.dartVersion}';

    void emit(GateRunReport report) {
      if (options.jsonOutput) {
        stdout.writeln(
          const JsonEncoder.withIndent('  ')
              .convert(report.toJson(host: host.toJson())),
        );
      } else {
        stdout.write(
          report.formatText(
            referenceSummary:
                '${referencePaths.version ?? 'v0.2.1'} (${referencePaths.rootOrPackagesDir})',
            candidateSummary:
                '${candidatePaths.version ?? 'candidate'} (${candidatePaths.rootOrPackagesDir})'
                '${basePaths != null ? '; base ${basePaths.rootOrPackagesDir}' : ''}',
          ),
        );
      }
    }

    // 4. Pre-flight.
    final ({double? foreignCores, bool idle}) preflight = await awaitIdleHost(
      clock,
      window: idlePreflightWindow,
      waitForIdle: options.waitForIdle,
      retry: idleRetryInterval,
    );
    if (!options.skipIdleCheck && !preflight.idle) {
      stderr.writeln(
        'Refusing to time on a busy host: foreign CPU '
        '${preflight.foreignCores!.toStringAsFixed(2)} cores exceeds the '
        '${defaultForeignCpuBoundCores.toStringAsFixed(2)}-core bound.',
      );
      final GateRunReport voidReport = GateRunReport(
        purpose: options.purpose,
        hostSummary: hostSummary,
        card: options.card,
        ledgerHeader: header,
        ledgerAttempt: attempt,
        diagnosticReasons: reasons,
        preflightForeignCores: preflight.foreignCores,
        preflightIdle: false,
        topProcessesAtVoid: topForeignProcesses(),
      );
      // A ledger line keeps the stages of the run directory it names. The
      // VOID line names none, since nothing was built or timed, so the core
      // stages go with it.
      removeStages();
      emit(voidReport);
      ledger.append(entry('VOID', attempt: attempt));
      return voidReport.exitCode;
    }

    // 5. Suites.
    Directory(runDir).createSync(recursive: true);
    plan.rssLog.begin();
    final ({
      List<CoreLayoutResult> core,
      LayoutBuildSummary? layouts,
      List<WorkloadComparisonResult> flutter,
      List<RssComparisonResult> flutterRss,
    })
    suites;
    suites = await (executeSuites ?? defaultGateSuitesExecutor())(
      plan,
      staging,
    );
    runner.records.addAll(injectedCpuUnits);

    final bool cpuVoid = !options.skipIdleCheck && runner.voidsRun;
    final GateRunReport report = GateRunReport(
      purpose: options.purpose,
      hostSummary: hostSummary,
      card: options.card,
      runDir: runDir,
      ledgerHeader: header,
      ledgerAttempt: attempt,
      diagnosticReasons: reasons,
      preflightForeignCores: preflight.foreignCores,
      preflightIdle: true,
      cpuUnits: List<CpuUnitRecord>.unmodifiable(runner.records),
      cpuVoid: cpuVoid,
      topProcessesAtVoid: cpuVoid ? topForeignProcesses() : const <String>[],
      layouts: suites.layouts,
      core: suites.core,
      githubPresetRowsNotCompared: staging.githubPresetPair == null
          ? <String>[
              for (final CoreWorkloadSpec w in selected.githubPresetWorkloads)
                w.id,
            ]
          : const <String>[],
      flutter: suites.flutter.isEmpty && suites.flutterRss.isEmpty
          ? null
          : ReleaseGateReport(
              rounds: options.rounds,
              maxRounds: math.max(options.rounds, defaultMaxAdaptiveRounds),
              workloads: suites.flutter,
              rssChecks: suites.flutterRss,
              selfCheck: options.selfCheck,
            ),
    );
    emit(report);
    ledger.append(
      entry(
        report.verdictLabel,
        runDir: runDir,
        attempt: attempt,
        workloads: report.voided
            ? const <String, Object?>{}
            : <String, Object?>{
                for (final CoreLayoutResult r in suites.core)
                  r.id: <String, Object?>{
                    for (final MapEntry<String, PooledStats> e
                        in r.pools.entries)
                      e.key: <String, Object?>{
                        'ratio': math.exp(e.value.mean),
                        'se': e.value.se,
                        'work': r.work[e.key]?.delta,
                      },
                    if (r.countedOnly)
                      for (final MapEntry<String, WorkDelta> e
                          in r.work.entries)
                        e.key: <String, Object?>{'work': e.value.delta},
                    'verdict': r.verdict.label,
                    'labels': r.decision.labels,
                  },
                for (final WorkloadComparisonResult w in suites.flutter)
                  w.id: <String, Object?>{
                    'ratio': w.ratio,
                    'verdict': w.verdict.label,
                    'acceptedLabel': ?w.acceptedLabel,
                  },
              },
      ),
    );
    return report.exitCode;
  }

  try {
    return await admitted();
  } on Object catch (error) {
    stderr.writeln('ERROR: ${error is StateError ? error.message : error}');
    ledger.append(
      entry(
        'ERROR',
        runDir: runDir,
        attempt: attempt,
        error: error.runtimeType.toString(),
      ),
    );
    return 2;
  } finally {
    staging.dispose();
  }
}

/// Runs `--build-only`: stages every side a run with [options] builds into a
/// temporary directory, checks that each compiles against its own packages
/// and that each Flutter stage loads in `flutter_tester`, prints one line per
/// check, removes the stages and returns `0` when every check passes and `2`
/// otherwise. Nothing is built into layouts or timed, and the ledger is not
/// touched.
Future<int> runBuildOnly({
  required ReleaseCompareCliOptions options,
  required SelectedGateWorkloads selected,
  required PackagePairPaths referencePaths,
  required PackagePairPaths candidatePaths,
  required String templatePackageDir,
  PackagePairPaths? basePaths,
  StagedBuildCheck? compileCheck,
  StagedBuildCheck? flutterLoad,
  StagedBuildCheck? githubPresetProbe,
  Future<ProcessResult> Function(String workingDirectory)? pubGet,
  void Function(String line)? log,
}) async {
  final void Function(String) out = log ?? stdout.writeln;
  final Directory root = Directory.systemTemp.createTempSync(
    'markdown_engine_release_compare_build_',
  );
  GateStaging? staging;
  try {
    staging = await stageGateSides(
      purpose: options.purpose,
      selected: selected,
      referencePaths: referencePaths,
      candidatePaths: candidatePaths,
      basePaths: basePaths,
      runDir: root.path,
      templatePackageDir: templatePackageDir,
      pubGet: pubGet,
      githubPresetProbe: githubPresetProbe,
      requestedWorkloadIds: options.workloadIds,
    );
    if (selected.githubPresetWorkloads.isNotEmpty) {
      out(githubPresetSelectionLine(staging, options.purpose));
    }
    final List<StagedBuildResult> results = await checkGateStaging(
      staging,
      compileCheck: compileCheck,
      flutterLoad: flutterLoad,
    );
    for (final StagedBuildResult r in results) {
      out(
        'Build ${r.side.label} ${r.step}: '
        '${r.result.passed ? 'ok' : 'FAILED'} (exit ${r.result.exitCode}; '
        '${r.side.packages.rootOrPackagesDir})',
      );
    }
    final List<StagedBuildResult> failed = <StagedBuildResult>[
      for (final StagedBuildResult r in results)
        if (!r.result.passed) r,
    ];
    for (final StagedBuildResult r in failed) {
      out('--- ${r.side.label} ${r.step} output ---');
      out(r.result.combinedOutput);
    }
    out(
      failed.isEmpty
          ? 'Build only: every staged side builds (${results.length} checks).'
          : 'Build only: ${failed.length} of ${results.length} checks failed.',
    );
    return failed.isEmpty ? 0 : 2;
  } on Object catch (error) {
    stderr.writeln('ERROR: ${error is StateError ? error.message : error}');
    return 2;
  } finally {
    staging?.dispose();
    if (root.existsSync()) {
      root.deleteSync(recursive: true);
    }
  }
}

/// The line `--build-only` prints about the GitHub-preset rows: the pair a
/// run on [staging] compares them on, or that it lists them as
/// candidate-only, with each probed side's result.
String githubPresetSelectionLine(GateStaging staging, LayoutPurpose purpose) {
  final String probes = staging.githubPresetSupport.isEmpty
      ? 'no side probed'
      : staging.githubPresetSupport.entries
            .map(
              (MapEntry<String, bool> e) =>
                  '${e.key} ${e.value ? 'has them' : 'lacks them'}',
            )
            .join(', ');
  final (String, String)? pair = staging.githubPresetPair;
  return pair == null
      ? 'GitHub-preset rows: candidate-only, not compared in a '
            '${purpose.name} run ($probes)'
      : 'GitHub-preset rows: compared on ${pair.$1}/${pair.$2} ($probes)';
}

/// Runs one Flutter benchmark worker invocation in a staged directory and
/// returns its [WorkerRoundPayload]; injectable in
/// [defaultGateSuitesExecutor] for tests.
typedef FlutterBenchInvoker = Future<WorkerRoundPayload> Function({
  required String workingDirectory,
  required String outJsonPath,
  required bool tiny,
  String? workloadFilter,
});

/// Builds the default [GateSuitesExecutor], with optional tool, snapshot,
/// Flutter worker and accepted-row overrides so tests can exercise the
/// production suite wiring without compiling AOT snapshots or spawning
/// `flutter_tester`.
GateSuitesExecutor defaultGateSuitesExecutor({
  String? aotRuntime,
  String? nmPath,
  LayoutSnapshotBuilder? buildSnapshot,
  FlutterBenchInvoker? invokeFlutterBench,
  List<AcceptedRow> acceptedRowTable = acceptedRows,
}) =>
    (GateRunPlan plan, GateStaging staging) => _executeGateSuites(
      plan,
      staging,
      aotRuntimeOverride: aotRuntime,
      nmOverride: nmPath,
      buildSnapshot: buildSnapshot,
      invokeFlutterBench: invokeFlutterBench,
      acceptedRowTable: acceptedRowTable,
    );

/// Builds the default [GateStager]: [stageCheckedGateSides] with optional
/// dependency-resolution and check overrides for tests.
GateStager defaultGateStager({
  Future<ProcessResult> Function(String workingDirectory)? pubGet,
  StagedBuildCheck? compileCheck,
  StagedBuildCheck? flutterLoad,
  StagedBuildCheck? githubPresetProbe,
}) =>
    (GateRunPlan plan) => stageCheckedGateSides(
      plan,
      pubGet: pubGet,
      compileCheck: compileCheck,
      flutterLoad: flutterLoad,
      githubPresetProbe: githubPresetProbe,
    );

/// Stages every side [plan] builds ([stageGateSides]) and checks that each
/// compiles and that each Flutter stage loads ([checkGateStaging]).
///
/// Throws a [LayoutBuildError] naming every side that does not build, with
/// the compiler's output ([throwIfStagedBuildsFail]), after removing the
/// Flutter stages.
Future<GateStaging> stageCheckedGateSides(
  GateRunPlan plan, {
  Future<ProcessResult> Function(String workingDirectory)? pubGet,
  StagedBuildCheck? compileCheck,
  StagedBuildCheck? flutterLoad,
  StagedBuildCheck? githubPresetProbe,
}) async {
  final GateStaging staging = await stageGateSides(
    purpose: plan.options.purpose,
    selected: plan.selected,
    referencePaths: plan.referencePaths,
    candidatePaths: plan.candidatePaths,
    basePaths: plan.basePaths,
    runDir: plan.runDir,
    templatePackageDir: plan.templatePackageDir,
    pubGet: pubGet,
    githubPresetProbe: githubPresetProbe,
    requestedWorkloadIds: plan.options.workloadIds,
  );
  try {
    throwIfStagedBuildsFail(
      await checkGateStaging(
        staging,
        compileCheck: compileCheck,
        flutterLoad: flutterLoad,
      ),
    );
  } on Object {
    staging.dispose();
    rethrow;
  }
  return staging;
}

/// Checks one staged workload package and reports the outcome.
typedef StagedBuildCheck = Future<ApiSubsetCheckResult> Function(
  String stagedDir,
);

/// The default compile check: `dart analyze` in the staged package, failing
/// on errors only, which covers every source the side compiles (the core
/// worker, the Flutter workloads and the Flutter test entry).
Future<ApiSubsetCheckResult> defaultStagedCompileCheck(String stagedDir) =>
    verifyApiSubsetInStagedPackage(stagedDir, errorsOnly: true);

/// One staged workload package of a run: the side it serves, its directory
/// and the packages it is wired to.
final class StagedSide {
  /// Creates a [StagedSide].
  const StagedSide({
    required this.label,
    required this.dir,
    required this.packages,
    required this.flutter,
  });

  /// The side's label: `R`, `H` or `B` for a core stage, `Flutter <side>` for
  /// a Flutter stage.
  final String label;

  /// The staged package directory.
  final String dir;

  /// The packages the stage depends on.
  final PackagePairPaths packages;

  /// Whether the Flutter suite runs in this stage.
  final bool flutter;
}

/// Every staged workload package of a run, staged and resolved before
/// anything is built or timed.
final class GateStaging {
  /// Creates a [GateStaging].
  GateStaging({
    required this.sides,
    required this.coreDirs,
    this.flutter,
    this.flutterTempRoot,
    this.githubPresetSupport = const <String, bool>{},
    this.githubPresetPair,
  });

  /// Every staged package, core stages first.
  final List<StagedSide> sides;

  /// The core stage directory per side (`R`, `H`, `B`).
  final Map<String, String> coreDirs;

  /// The Flutter suite's reference and candidate stages, when it runs.
  final StagedComparisonWorkspaces? flutter;

  /// The temporary root of [flutter], removed by [dispose].
  final Directory? flutterTempRoot;

  /// Each probed core side's GitHub-preset probe result: whether the side has
  /// the presets, so its stage carries the rows' library.
  final Map<String, bool> githubPresetSupport;

  /// The pair the run compares the GitHub-preset rows on ([githubPresetPair]),
  /// or `null` when it lists them as candidate-only.
  final (String, String)? githubPresetPair;

  /// Removes the Flutter stages.
  void dispose() {
    final Directory? root = flutterTempRoot;
    if (root != null && root.existsSync()) {
      root.deleteSync(recursive: true);
    }
  }
}

/// The outcome of one check on one staged package.
final class StagedBuildResult {
  /// Creates a [StagedBuildResult].
  const StagedBuildResult({
    required this.side,
    required this.step,
    required this.result,
  });

  /// The staged side checked.
  final StagedSide side;

  /// `compile` (every staged source against the side's packages) or
  /// `flutter load` (the Flutter test entry in `flutter_tester`).
  final String step;

  /// The check's outcome.
  final ApiSubsetCheckResult result;
}

/// The sides whose core layouts a [purpose] run builds, with their packages.
Map<String, PackagePairPaths> coreStageSides({
  required LayoutPurpose purpose,
  required PackagePairPaths referencePaths,
  required PackagePairPaths candidatePaths,
  PackagePairPaths? basePaths,
}) => <String, PackagePairPaths>{
  'R': referencePaths,
  if (purpose != LayoutPurpose.calibration) 'H': candidatePaths,
  'B': ?basePaths,
};

/// The Flutter suite's reference and candidate sides for [purpose]: B and H
/// in a card run, R and H in a release run, R and R in calibration.
({String refSide, PackagePairPaths ref, String candSide, PackagePairPaths cand})
flutterStageSides({
  required LayoutPurpose purpose,
  required PackagePairPaths referencePaths,
  required PackagePairPaths candidatePaths,
  PackagePairPaths? basePaths,
}) => switch (purpose) {
  LayoutPurpose.card => (
    refSide: 'B',
    ref: basePaths!,
    candSide: 'H',
    cand: candidatePaths,
  ),
  LayoutPurpose.release => (
    refSide: 'R',
    ref: referencePaths,
    candSide: 'H',
    cand: candidatePaths,
  ),
  LayoutPurpose.calibration => (
    refSide: 'R',
    ref: referencePaths,
    candSide: 'R',
    cand: referencePaths,
  ),
};

/// Stages every package a run builds, core stages under `<runDir>/stage/<side>`
/// and the Flutter stages under a temporary root, and resolves each one's
/// dependencies.
///
/// When the run selects GitHub-preset rows, each side of
/// [githubPresetProbeSides] is probed with [githubPresetProbe]
/// ([probeGithubPresets] by default) on [githubPresetProbeFile] alone, read
/// by [githubPresetProbeOutcome]: a side with the presets gets
/// [githubPresetWorkloadFile], which the stage's compile check must then
/// build, a side without them gets nothing, and [githubPresetPair] decides
/// from the results whether the run compares the rows.
///
/// Throws a [LayoutBuildError] when dependency resolution fails, when a
/// probe fails for a reason other than a missing preset (with the analyzer's
/// output), when the base has the presets and the head does not, or when
/// [requestedWorkloadIds] (the run's `--workload` ids) names a GitHub-preset
/// row the run does not compare.
Future<GateStaging> stageGateSides({
  required LayoutPurpose purpose,
  required SelectedGateWorkloads selected,
  required PackagePairPaths referencePaths,
  required PackagePairPaths candidatePaths,
  required String runDir,
  required String templatePackageDir,
  PackagePairPaths? basePaths,
  Future<ProcessResult> Function(String workingDirectory)? pubGet,
  StagedBuildCheck? githubPresetProbe,
  List<String> requestedWorkloadIds = const <String>[],
}) async {
  final Future<ProcessResult> Function(String) resolve =
      pubGet ?? runFlutterPubGet;
  final StagedBuildCheck probe = githubPresetProbe ?? probeGithubPresets;
  final List<StagedSide> sides = <StagedSide>[];
  final Map<String, String> coreDirs = <String, String>{};
  final Map<String, bool> presetSupport = <String, bool>{};
  final Set<String> presetSides = selected.githubPresetWorkloads.isEmpty
      ? const <String>{}
      : githubPresetProbeSides(purpose).toSet();
  if (selected.coreWorkloads.isNotEmpty ||
      selected.githubPresetWorkloads.isNotEmpty) {
    for (final MapEntry<String, PackagePairPaths> e in coreStageSides(
      purpose: purpose,
      referencePaths: referencePaths,
      candidatePaths: candidatePaths,
      basePaths: basePaths,
    ).entries) {
      final Directory dir = Directory('$runDir/stage/${e.key}');
      stageSingleComparisonPackage(
        targetDir: dir,
        templatePackageDir: templatePackageDir,
        packagePaths: e.value,
      );
      final ProcessResult pub = await resolve(dir.path);
      if (pub.exitCode != 0) {
        throw LayoutBuildError(
          'flutter pub get failed for ${e.key}:\n${pub.stdout}\n${pub.stderr}',
        );
      }
      if (presetSides.contains(e.key)) {
        final bool supported = await _probeGithubPresetSide(
          dir,
          side: e.key,
          probe: probe,
        );
        if (supported) {
          stageGithubPresetWorkloads(
            targetDir: dir,
            templatePackageDir: templatePackageDir,
          );
        }
        presetSupport[e.key] = supported;
      }
      coreDirs[e.key] = dir.path;
      sides.add(
        StagedSide(
          label: e.key,
          dir: dir.path,
          packages: e.value,
          flutter: false,
        ),
      );
    }
  }
  final (String, String)? presetPair = githubPresetPair(
    purpose: purpose,
    support: presetSupport,
  );
  if (presetPair == null) {
    refuseUncomparedGithubPresetWorkloads(
      purpose: purpose,
      selected: selected,
      requestedWorkloadIds: requestedWorkloadIds,
      support: presetSupport,
    );
  }
  if (selected.flutterWorkloads.isEmpty) {
    return GateStaging(
      sides: sides,
      coreDirs: coreDirs,
      githubPresetSupport: presetSupport,
      githubPresetPair: presetPair,
    );
  }
  final ({
    String refSide,
    PackagePairPaths ref,
    String candSide,
    PackagePairPaths cand,
  })
  f = flutterStageSides(
    purpose: purpose,
    referencePaths: referencePaths,
    candidatePaths: candidatePaths,
    basePaths: basePaths,
  );
  final Directory tempRoot = Directory.systemTemp.createTempSync(
    'markdown_engine_release_compare_',
  );
  final GateStaging staging;
  try {
    final StagedComparisonWorkspaces flutter = stageComparisonWorkspaces(
      tempRoot: tempRoot,
      templatePackageDir: templatePackageDir,
      referencePaths: f.ref,
      candidatePaths: f.cand,
    );
    for (final Directory d in <Directory>[
      flutter.referenceDir,
      flutter.candidateDir,
    ]) {
      final ProcessResult pub = await resolve(d.path);
      if (pub.exitCode != 0) {
        throw LayoutBuildError(
          'flutter pub get failed in ${d.path}:\n${pub.stdout}\n${pub.stderr}',
        );
      }
    }
    staging = GateStaging(
      sides: <StagedSide>[
        ...sides,
        StagedSide(
          label: 'Flutter ${f.refSide}',
          dir: flutter.referenceDir.path,
          packages: f.ref,
          flutter: true,
        ),
        StagedSide(
          label: 'Flutter ${f.candSide}',
          dir: flutter.candidateDir.path,
          packages: f.cand,
          flutter: true,
        ),
      ],
      coreDirs: coreDirs,
      flutter: flutter,
      flutterTempRoot: tempRoot,
      githubPresetSupport: presetSupport,
      githubPresetPair: presetPair,
    );
  } on Object {
    tempRoot.deleteSync(recursive: true);
    rethrow;
  }
  return staging;
}

/// Probes the staged core package [dir] of [side] for the GitHub presets
/// with [probe] on [githubPresetProbeFile], which is written for the probe
/// and removed after it, and returns whether the side has them.
///
/// Throws a [LayoutBuildError] with the analyzer's output when the probe
/// fails for a reason other than a missing preset
/// ([GithubPresetProbeOutcome.fault]).
Future<bool> _probeGithubPresetSide(
  Directory dir, {
  required String side,
  required StagedBuildCheck probe,
}) async {
  stageGithubPresetProbe(dir);
  final ApiSubsetCheckResult result;
  try {
    result = await probe(dir.path);
  } finally {
    unstageGithubPresetProbe(dir);
  }
  return switch (githubPresetProbeOutcome(result)) {
    GithubPresetProbeOutcome.present => true,
    GithubPresetProbeOutcome.absent => false,
    GithubPresetProbeOutcome.fault => throw LayoutBuildError(
      'The GitHub-preset probe on $side failed for a reason other than a '
      'missing preset (exit ${result.exitCode}), so the run cannot tell '
      'whether $side has $githubPresetApi:\n${result.combinedOutput}',
    ),
  };
}

/// Refuses a run that names a GitHub-preset row with `--workload`
/// ([requestedWorkloadIds]) when it does not compare those rows, as
/// selection refuses a candidate-only Flutter workload: the run would
/// compare nothing for it. [support] is each probed side's result.
///
/// Throws a [LayoutBuildError] naming each such row and why the run does not
/// compare it.
void refuseUncomparedGithubPresetWorkloads({
  required LayoutPurpose purpose,
  required SelectedGateWorkloads selected,
  required List<String> requestedWorkloadIds,
  required Map<String, bool> support,
}) {
  final List<String> named = <String>[
    for (final CoreWorkloadSpec w in selected.githubPresetWorkloads)
      if (requestedWorkloadIds.contains(w.id)) w.id,
  ];
  if (named.isEmpty) {
    return;
  }
  final List<String> sides = githubPresetProbeSides(purpose);
  final String why = sides.isEmpty
      ? 'a ${purpose.name} run compares no GitHub-preset row'
      : 'the base side ${sides.last} lacks it';
  throw LayoutBuildError(
    'Workload${named.length == 1 ? '' : 's'} ${named.map((String id) => '"$id"').join(', ')} '
    '${named.length == 1 ? 'is' : 'are'} candidate-only in this run: '
    '${named.length == 1 ? 'it exercises' : 'they exercise'} '
    '$githubPresetApi, and $why, so no run on this base compares '
    '${named.length == 1 ? 'it' : 'them'}.',
  );
}

/// Checks that every staged package compiles against its own packages before
/// anything is built or timed: [compileCheck] once per package pair (every
/// stage of a pair carries the same sources), then, for each Flutter stage
/// whose pair compiles, [flutterLoad].
Future<List<StagedBuildResult>> checkGateStaging(
  GateStaging staging, {
  StagedBuildCheck? compileCheck,
  StagedBuildCheck? flutterLoad,
}) async {
  final StagedBuildCheck compile = compileCheck ?? defaultStagedCompileCheck;
  final StagedBuildCheck load = flutterLoad ?? loadFlutterBenchEntry;
  final List<StagedBuildResult> results = <StagedBuildResult>[];
  final Map<String, bool> compiledByPair = <String, bool>{};
  String pairOf(StagedSide s) =>
      '${s.packages.corePackagePath}\n${s.packages.flutterPackagePath}';
  for (final StagedSide side in staging.sides) {
    if (compiledByPair.containsKey(pairOf(side))) {
      continue;
    }
    final ApiSubsetCheckResult r = await compile(side.dir);
    compiledByPair[pairOf(side)] = r.passed;
    results.add(StagedBuildResult(side: side, step: 'compile', result: r));
  }
  for (final StagedSide side in staging.sides) {
    if (side.flutter && compiledByPair[pairOf(side)]!) {
      results.add(
        StagedBuildResult(
          side: side,
          step: 'flutter load',
          result: await load(side.dir),
        ),
      );
    }
  }
  return results;
}

/// Throws a [LayoutBuildError] naming every failed check in [results], with
/// its output.
void throwIfStagedBuildsFail(List<StagedBuildResult> results) {
  final List<StagedBuildResult> failed = <StagedBuildResult>[
    for (final StagedBuildResult r in results)
      if (!r.result.passed) r,
  ];
  if (failed.isEmpty) {
    return;
  }
  final StringBuffer message = StringBuffer(
    'The staged workload sources do not build, so nothing was built or '
    'timed:',
  );
  for (final StagedBuildResult r in failed) {
    message
      ..writeln()
      ..writeln(
        r.step == 'compile'
            ? '${r.side.label} does not compile against its packages '
                  '(${r.side.packages.rootOrPackagesDir}), exit '
                  '${r.result.exitCode}:'
            : '${r.side.label} does not load in flutter_tester, exit '
                  '${r.result.exitCode}:',
      )
      ..write(r.result.combinedOutput);
  }
  throw LayoutBuildError(message.toString());
}

Future<
  ({
    List<CoreLayoutResult> core,
    LayoutBuildSummary? layouts,
    List<WorkloadComparisonResult> flutter,
    List<RssComparisonResult> flutterRss,
  })
>
_executeGateSuites(
  GateRunPlan plan,
  GateStaging staging, {
  String? aotRuntimeOverride,
  String? nmOverride,
  LayoutSnapshotBuilder? buildSnapshot,
  FlutterBenchInvoker? invokeFlutterBench,
  List<AcceptedRow> acceptedRowTable = acceptedRows,
}) async {
  final ReleaseCompareCliOptions options = plan.options;
  final LayoutPurpose purpose = options.purpose;
  final AcceptedRun acceptedRun = AcceptedRun(purpose, card: options.card);
  final (String, String)? presetPair =
      plan.selected.githubPresetWorkloads.isEmpty
      ? null
      : staging.githubPresetPair;
  final bool countsCore =
      plan.selected.coreWorkloads.isNotEmpty || presetPair != null;
  final String? aotRuntime = countsCore
      ? aotRuntimeOverride ?? findDartAotRuntime()
      : null;
  if (countsCore && (aotRuntime == null || (nmOverride ?? findNm()) == null)) {
    throw LayoutBuildError('dartaotruntime or nm not found.');
  }
  final Map<String, String> staged = staging.coreDirs;
  String stagedDirOf(String side) => staged[side] ?? staged['R']!;
  final CountedWorkerRunner? countRunner = countsCore
      ? processCountedWorkerRunner(
          aotRuntime: aotRuntime!,
          runDir: plan.runDir,
          extraArgs: <String>[if (options.tiny) '--tiny'],
        )
      : null;
  List<CoreLayoutResult> core = const <CoreLayoutResult>[];
  LayoutBuildSummary? layouts;
  if (plan.selected.coreWorkloads.isNotEmpty) {
    final LayoutBuildSummary built = await buildRunLayouts(
      purpose: purpose,
      stagedDirOf: stagedDirOf,
      runDir: plan.runDir,
      build: buildSnapshot ?? buildLayoutSnapshot,
      log: options.jsonOutput ? null : stdout.writeln,
    );
    layouts = LayoutBuildSummary(
      sides: built.sides,
      prePadDifferences: built.prePadDifferences,
      identityGuard: checkIdentityGuard(
        purpose: purpose,
        runDir: plan.runDir,
        references: plan.guardReferences,
      ),
    );
    final LayoutBuildSummary summary = layouts;
    final String Function(String side, int slot) countAotOf =
        await buildCountLayouts(
          purpose: purpose,
          stagedDirOf: stagedDirOf,
          runDir: plan.runDir,
          build: buildSnapshot ?? buildLayoutSnapshot,
          log: options.jsonOutput ? null : stdout.writeln,
        );
    final List<String> ids = <String>[
      for (final CoreWorkloadSpec w in plan.selected.coreWorkloads) w.id,
    ];
    core = await runLayoutSuite(
      purpose: purpose,
      card: options.card,
      workloads: ids,
      gated: <String>{
        for (final String id in ids)
          if (purpose != LayoutPurpose.card || !reportedInCard.contains(id)) id,
      },
      aotRuntime: aotRuntime!,
      aotPathOf: (String side, int slot) => summary.side(side).aotPath(slot),
      countWork: (String w) => measureInstructionDelta(
        aotOf: countAotOf,
        pairs: layoutPairs(purpose),
        workload: w,
        run: countRunner!,
        tiny: options.tiny,
      ),
      cpu: plan.runner,
      rssLog: plan.rssLog,
      log: options.jsonOutput ? null : stdout.writeln,
      acceptedRowTable: acceptedRowTable,
      invoke: processLayoutWorkerInvoker(
        aotRuntime: aotRuntime,
        runDir: plan.runDir,
        aotPathOf: (String side, int slot) => summary.side(side).aotPath(slot),
        tiny: options.tiny,
      ),
    );
  }
  if (presetPair != null) {
    core = <CoreLayoutResult>[
      ...core,
      ...await runGithubPresetRows(
        purpose: purpose,
        card: options.card,
        pair: presetPair,
        workloads: <String>[
          for (final CoreWorkloadSpec w in plan.selected.githubPresetWorkloads)
            w.id,
        ],
        countAotOf: await buildCountLayouts(
          purpose: purpose,
          stagedDirOf: stagedDirOf,
          runDir: plan.runDir,
          build: buildSnapshot ?? buildLayoutSnapshot,
          log: options.jsonOutput ? null : stdout.writeln,
          sides: <String>[presetPair.$1, presetPair.$2],
          githubPresets: true,
        ),
        run: countRunner!,
        runDir: plan.runDir,
        showcaseSource:
            '${Directory(plan.templatePackageDir).parent.parent.path}/'
            '$githubPresetShowcaseSource',
        tiny: options.tiny,
        log: options.jsonOutput ? null : stdout.writeln,
        acceptedRowTable: acceptedRowTable,
      ),
    ];
  }

  List<WorkloadComparisonResult> flutter = const <WorkloadComparisonResult>[];
  List<RssComparisonResult> flutterRss = const <RssComparisonResult>[];
  final StagedComparisonWorkspaces? flutterStages = staging.flutter;
  if (flutterStages != null) {
    final ({
      List<WorkloadComparisonResult> workloads,
      List<RssComparisonResult> rssChecks,
    })
    outcome = await _runFlutterInterleavedSuite(
      staged: flutterStages,
      workloads: plan.selected.flutterWorkloads,
      rounds: options.rounds,
      tiny: options.tiny,
      jsonOutput: options.jsonOutput,
      acceptedRun: acceptedRun,
      acceptedRowTable: acceptedRowTable,
      invokeFlutterBench: invokeFlutterBench,
      cpu: plan.runner,
      rssLog: plan.rssLog,
    );
    flutter = outcome.workloads;
    flutterRss = outcome.rssChecks;
  }
  return (
    core: core,
    layouts: layouts,
    flutter: flutter,
    flutterRss: flutterRss,
  );
}

/// The harness checkout's showcase, relative to its repository root, which
/// the GitHub-preset showcase rows parse.
const String githubPresetShowcaseSource = 'doc/SHOWCASE.md';

/// Counts and decides the GitHub-preset rows [workloads] on [pair] (head,
/// base): copies [showcaseSource] to `<runDir>/`[githubPresetShowcaseFile],
/// counts each row's work on the preset count builds [countAotOf] of the two
/// sides through [run] ([measureInstructionDelta], the counting every core
/// row's work uses), and decides it with [decideWorkRule] as a counted row,
/// reading the owner-accepted work entries of [acceptedRowTable] that apply to
/// the run of [purpose] and [card] ([AcceptedRun.applies]). Every row is
/// gated.
Future<List<CoreLayoutResult>> runGithubPresetRows({
  required LayoutPurpose purpose,
  String? card,
  required (String, String) pair,
  required List<String> workloads,
  required String Function(String side, int slot) countAotOf,
  required CountedWorkerRunner run,
  required String runDir,
  required String showcaseSource,
  bool tiny = false,
  void Function(String line)? log,
  List<AcceptedRow> acceptedRowTable = acceptedRows,
}) async {
  File('$runDir/$githubPresetShowcaseFile')
    ..parent.createSync(recursive: true)
    ..writeAsStringSync(File(showcaseSource).readAsStringSync());
  log?.call(
    'GitHub-preset work: ${pair.$1}/${pair.$2} timed instructions per op, '
    'L0-L${workCountSlots - 1} x $workCountRounds rounds per side',
  );
  return <CoreLayoutResult>[
    for (final String w in workloads)
      await () async {
        final Map<String, WorkDelta> work = await measureInstructionDelta(
          aotOf: countAotOf,
          pairs: <(String, String)>[pair],
          workload: w,
          run: run,
          tiny: tiny,
        );
        return CoreLayoutResult(
          id: w,
          gated: true,
          pools: const <String, PooledStats>{},
          meanLogPools: const <String, PooledStats>{},
          perLayout: const <String, List<double>>{},
          extended: false,
          countedOnly: true,
          decision: decideWorkRule(
            time: const <String, PooledStats>{},
            work: work,
            countedOnly: true,
            acceptedWork: acceptedAllowanceOf(
              w,
              AcceptedMeasure.work,
              run: AcceptedRun(purpose, card: card),
              table: acceptedRowTable,
            ),
          ),
        );
      }(),
  ];
}

/// Executes an unmeasured warmup pass across [targetIds] followed by [rounds]
/// alternating measured rounds, invoking [invokeSide] for each side.
///
/// During warmup, each target in [targetIds] runs once per side (unmeasured)
/// following [buildRoundOrderSchedule] across [targetIds]. During measured
/// rounds (`1..rounds`), odd rounds (`1, 3, ...`) execute `reference` then
/// `candidate` for every target in [targetIds], and even rounds (`2, 4, ...`)
/// execute `candidate` then `reference` for every target.
Future<
  ({
    Map<String, List<T>> referenceByTarget,
    Map<String, List<T>> candidateByTarget,
    List<RoundExecutionOrder> schedule,
  })
>
runInterleavedSchedule<T>({
  required List<String> targetIds,
  required int rounds,
  required Future<T> Function(
    String targetId,
    ComparisonSide side, {
    required bool isWarmup,
    required int roundNumber,
  })
  invokeSide,
  void Function(RoundExecutionOrder order, int totalRounds)? onRoundStart,
}) async {
  final List<RoundExecutionOrder> schedule = buildRoundOrderSchedule(rounds);
  final Map<String, List<T>> refByTarget = <String, List<T>>{
    for (final String id in targetIds) id: <T>[],
  };
  final Map<String, List<T>> candByTarget = <String, List<T>>{
    for (final String id in targetIds) id: <T>[],
  };

  if (targetIds.isEmpty) {
    return (
      referenceByTarget: refByTarget,
      candidateByTarget: candByTarget,
      schedule: schedule,
    );
  }

  final List<RoundExecutionOrder> warmupOrders = buildRoundOrderSchedule(
    targetIds.length,
  );
  for (int i = 0; i < targetIds.length; i++) {
    final String id = targetIds[i];
    final RoundExecutionOrder warmupOrder = warmupOrders[i];
    await invokeSide(id, warmupOrder.first, isWarmup: true, roundNumber: 0);
    await invokeSide(id, warmupOrder.second, isWarmup: true, roundNumber: 0);
  }

  for (final RoundExecutionOrder order in schedule) {
    onRoundStart?.call(order, rounds);
    for (final String id in targetIds) {
      final T firstResult = await invokeSide(
        id,
        order.first,
        isWarmup: false,
        roundNumber: order.roundNumber,
      );
      final T secondResult = await invokeSide(
        id,
        order.second,
        isWarmup: false,
        roundNumber: order.roundNumber,
      );
      if (order.first == ComparisonSide.reference) {
        refByTarget[id]!.add(firstResult);
        candByTarget[id]!.add(secondResult);
      } else {
        candByTarget[id]!.add(firstResult);
        refByTarget[id]!.add(secondResult);
      }
    }
  }

  return (
    referenceByTarget: refByTarget,
    candidateByTarget: candByTarget,
    schedule: schedule,
  );
}

/// Runs the two-stage schedule: an unmeasured warmup pass across [targetIds],
/// [initialRounds] alternating rounds across all of them, then each target up
/// to its own [plannedRounds] (computed once, after the initial rounds).
///
/// A target's round `i` runs `ref -> cand` when `i` is odd and `cand -> ref`
/// when it is even, so every target alternates whatever its round count. When
/// [cpu] is set, each target's two-side pair runs as one CPU unit under its
/// repeat rule. Measured [WorkerRoundPayload] pairs are recorded through
/// [rssLog] (defaulting to [RssSampleLog.memory]) after each unit completes.
Future<
  ({
    Map<String, List<T>> referenceByTarget,
    Map<String, List<T>> candidateByTarget,
  })
>
runTwoStageInterleavedSchedule<T>({
  required String suite,
  required List<String> targetIds,
  required int initialRounds,
  required Future<T> Function(
    String targetId,
    ComparisonSide side, {
    required bool isWarmup,
    required int roundNumber,
  })
  invokeSide,
  required int Function(String targetId, List<T> reference, List<T> candidate)
  plannedRounds,
  CpuUnitRunner? cpu,
  RssSampleLog? rssLog,
  void Function(String phase, List<String> activeTargetIds)? onWave,
}) async {
  if (initialRounds < 1) {
    throw ArgumentError.value(initialRounds, 'initialRounds', 'Must be >= 1.');
  }
  final RssSampleLog sampleLog = rssLog ?? RssSampleLog.memory();
  final Map<String, List<T>> refByTarget = <String, List<T>>{
    for (final String id in targetIds) id: <T>[],
  };
  final Map<String, List<T>> candByTarget = <String, List<T>>{
    for (final String id in targetIds) id: <T>[],
  };
  if (targetIds.isEmpty) {
    return (referenceByTarget: refByTarget, candidateByTarget: candByTarget);
  }

  final List<RoundExecutionOrder> warmupOrders = buildRoundOrderSchedule(
    targetIds.length,
  );
  for (int i = 0; i < targetIds.length; i++) {
    final String id = targetIds[i];
    await invokeSide(id, warmupOrders[i].first, isWarmup: true, roundNumber: 0);
    await invokeSide(
      id,
      warmupOrders[i].second,
      isWarmup: true,
      roundNumber: 0,
    );
  }

  Future<void> runRound(String id) async {
    final RoundExecutionOrder order = buildRoundOrderForNumber(
      refByTarget[id]!.length + 1,
    );
    final String unitLabel = '$id r${order.roundNumber}';
    void recordPayload(
      RssUnitCollector collector,
      ComparisonSide side,
      T result,
    ) {
      if (result is WorkerRoundPayload) {
        final WorkloadRoundSample sample = result.samples.firstWhere(
          (WorkloadRoundSample s) => s.id == id,
        );
        collector.recordFlutter(
          workload: id,
          side: side.shortLabel,
          round: order.roundNumber,
          peakRssBytes: sample.peakRssBytes,
          processMaxRssBytes: result.maxRssBytes,
        );
      }
    }

    final (T first, T second) = await sampleLog.runUnit<(T, T)>(
      suite: suite,
      label: unitLabel,
      launches: 2,
      cpu: cpu,
      unit: (RssUnitCollector collector) async {
        final T first = await invokeSide(
          id,
          order.first,
          isWarmup: false,
          roundNumber: order.roundNumber,
        );
        recordPayload(collector, order.first, first);
        final T second = await invokeSide(
          id,
          order.second,
          isWarmup: false,
          roundNumber: order.roundNumber,
        );
        recordPayload(collector, order.second, second);
        return (first, second);
      },
    );
    if (order.first == ComparisonSide.reference) {
      refByTarget[id]!.add(first);
      candByTarget[id]!.add(second);
    } else {
      candByTarget[id]!.add(first);
      refByTarget[id]!.add(second);
    }
  }

  final Map<String, int> target = <String, int>{
    for (final String id in targetIds) id: initialRounds,
  };
  Future<void> runUntilTargets(String phase) async {
    while (true) {
      final List<String> active = targetIds
          .where((String id) => refByTarget[id]!.length < target[id]!)
          .toList(growable: false);
      if (active.isEmpty) {
        return;
      }
      onWave?.call(phase, active);
      for (final String id in active) {
        await runRound(id);
      }
    }
  }

  await runUntilTargets('initial');
  for (final String id in targetIds) {
    target[id] = math.max(
      initialRounds,
      plannedRounds(id, refByTarget[id]!, candByTarget[id]!),
    );
  }
  await runUntilTargets('two-stage');

  return (referenceByTarget: refByTarget, candidateByTarget: candByTarget);
}

/// The paired per-round log ratios of [workloadId] across
/// [referencePayloads] and [candidatePayloads].
List<double> workloadRoundLogRatios({
  required String workloadId,
  required List<WorkerRoundPayload> referencePayloads,
  required List<WorkerRoundPayload> candidatePayloads,
}) {
  WorkloadRoundSample pick(WorkerRoundPayload p) =>
      p.samples.firstWhere((WorkloadRoundSample s) => s.id == workloadId);
  final List<WorkloadRoundSample> ref = referencePayloads
      .map(pick)
      .toList(growable: false);
  final List<WorkloadRoundSample> cand = candidatePayloads
      .map(pick)
      .toList(growable: false);
  return computeRoundLogRatios(
    referenceRoundMedians: <double>[
      for (final WorkloadRoundSample s in ref) s.medianUs,
    ],
    candidateRoundMedians: <double>[
      for (final WorkloadRoundSample s in cand) s.medianUs,
    ],
    referenceRoundSamples: <List<double>?>[
      for (final WorkloadRoundSample s in ref) s.samplesUs,
    ],
    candidateRoundSamples: <List<double>?>[
      for (final WorkloadRoundSample s in cand) s.samplesUs,
    ],
  );
}

/// The two-stage round count of [workloadId] from its initial rounds (see
/// [twoStageRounds]).
int workloadTwoStageRounds({
  required String workloadId,
  required List<WorkerRoundPayload> referencePayloads,
  required List<WorkerRoundPayload> candidatePayloads,
}) {
  final List<double> logs = workloadRoundLogRatios(
    workloadId: workloadId,
    referencePayloads: referencePayloads,
    candidatePayloads: candidatePayloads,
  );
  if (logs.isEmpty) {
    return 0;
  }
  return twoStageRounds(
    computePairedRatioInterval(roundLogRatios: logs).halfWidth,
    initialRounds: logs.length,
  );
}

Future<
  ({
    List<WorkloadComparisonResult> workloads,
    List<RssComparisonResult> rssChecks,
  })
>
_runFlutterInterleavedSuite({
  required StagedComparisonWorkspaces staged,
  required List<FlutterWorkloadDescriptor> workloads,
  required int rounds,
  required bool tiny,
  required bool jsonOutput,
  AcceptedRun? acceptedRun,
  List<AcceptedRow> acceptedRowTable = acceptedRows,
  FlutterBenchInvoker? invokeFlutterBench,
  CpuUnitRunner? cpu,
  RssSampleLog? rssLog,
}) async {
  final FlutterBenchInvoker invoke = invokeFlutterBench ?? _invokeFlutterBench;
  if (!jsonOutput) {
    stdout.writeln(
      'Pre-warming reference and candidate Flutter workload processes '
      '(${workloads.length} workloads per side)...',
    );
  }

  final List<String> workloadIds = <String>[
    for (final FlutterWorkloadDescriptor descriptor in workloads) descriptor.id,
  ];
  final ({
    Map<String, List<WorkerRoundPayload>> referenceByTarget,
    Map<String, List<WorkerRoundPayload>> candidateByTarget,
  })
  executed = await runTwoStageInterleavedSchedule<WorkerRoundPayload>(
    suite: 'flutter',
    targetIds: workloadIds,
    initialRounds: rounds,
    cpu: cpu,
    rssLog: rssLog,
    onWave: (String phase, List<String> active) {
      if (!jsonOutput) {
        stdout.writeln(
          'Running Flutter $phase wave (${active.length} '
          '${active.length == 1 ? 'workload' : 'workloads'}, one pair each)...',
        );
      }
    },
    plannedRounds:
        (
          String workloadId,
          List<WorkerRoundPayload> refSamples,
          List<WorkerRoundPayload> candSamples,
        ) => workloadTwoStageRounds(
          workloadId: workloadId,
          referencePayloads: refSamples,
          candidatePayloads: candSamples,
        ),
    invokeSide:
        (
          String workloadId,
          ComparisonSide side, {
          required bool isWarmup,
          required int roundNumber,
        }) {
          final String workingDir = side == ComparisonSide.reference
              ? staged.referenceDir.path
              : staged.candidateDir.path;
          final String phaseTag = isWarmup ? 'warmup' : 'r$roundNumber';
          final String outPath =
              '${staged.tempRoot.path}/flutter_${side.shortLabel}_${phaseTag}_$workloadId.json';
          return invoke(
            workingDirectory: workingDir,
            outJsonPath: outPath,
            workloadFilter: workloadId,
            tiny: tiny,
          );
        },
  );

  final ({
    List<WorkloadComparisonResult> workloads,
    List<RssComparisonResult> rssChecks,
  })
  aggregated = aggregateFlutterWorkloadRounds(
    workloads: workloads,
    referencePayloadsByWorkload: executed.referenceByTarget,
    candidatePayloadsByWorkload: executed.candidateByTarget,
    acceptedRun: acceptedRun,
    acceptedRowTable: acceptedRowTable,
  );
  return (workloads: aggregated.workloads, rssChecks: aggregated.rssChecks);
}

Future<WorkerRoundPayload> _invokeFlutterBench({
  required String workingDirectory,
  required String outJsonPath,
  required bool tiny,
  String? workloadFilter,
}) async {
  final ProcessResult res = await Process.run(
    'flutter',
    const <String>['test', '--no-pub', 'test/flutter_bench_test.dart'],
    workingDirectory: workingDirectory,
    environment: <String, String>{
      'RELEASE_COMPARE_OUT': outJsonPath,
      'RELEASE_COMPARE_TINY': tiny ? '1' : '0',
      'RELEASE_COMPARE_WORKLOAD': ?workloadFilter,
    },
  );
  if (res.exitCode != 0) {
    throw StateError(
      'Flutter benchmark failed in $workingDirectory (exit ${res.exitCode}):\n'
      '${res.stdout}\n${res.stderr}',
    );
  }
  final File outFile = File(outJsonPath);
  if (!outFile.existsSync()) {
    throw StateError(
      'Flutter benchmark in $workingDirectory did not write $outJsonPath.',
    );
  }
  final Object? decoded = jsonDecode(outFile.readAsStringSync());
  outFile.deleteSync();
  return WorkerRoundPayload.fromJson(decoded! as Map<String, Object?>);
}

/// Aggregates per-workload latency and per-workload peak RSS across rounds from
/// isolated `flutter_tester` processes (`RELEASE_COMPARE_WORKLOAD=<id>`),
/// reading owner-accepted time entries from [acceptedRowTable] that apply to
/// [acceptedRun] (none when it is `null`).
({
  List<WorkloadComparisonResult> workloads,
  List<RssComparisonResult> rssChecks,
})
aggregateFlutterWorkloadRounds({
  required List<FlutterWorkloadDescriptor> workloads,
  required Map<String, List<WorkerRoundPayload>> referencePayloadsByWorkload,
  required Map<String, List<WorkerRoundPayload>> candidatePayloadsByWorkload,
  AcceptedRun? acceptedRun,
  List<AcceptedRow> acceptedRowTable = acceptedRows,
}) {
  final List<WorkloadComparisonResult> comparisons =
      <WorkloadComparisonResult>[];
  final List<RssComparisonResult> rssChecks = <RssComparisonResult>[];

  for (final FlutterWorkloadDescriptor descriptor in workloads) {
    final List<WorkerRoundPayload> refPayloads =
        referencePayloadsByWorkload[descriptor.id]!;
    final List<WorkerRoundPayload> candPayloads =
        candidatePayloadsByWorkload[descriptor.id]!;

    final List<double> refMedians = <double>[];
    final List<double> candMedians = <double>[];
    final List<List<double>?> refTimedSamples = <List<double>?>[];
    final List<List<double>?> candTimedSamples = <List<double>?>[];
    final List<double> refRssSamples = <double>[];
    final List<double> candRssSamples = <double>[];

    for (int r = 0; r < refPayloads.length; r++) {
      final WorkloadRoundSample refSample = refPayloads[r].samples.firstWhere(
        (WorkloadRoundSample s) => s.id == descriptor.id,
      );
      final WorkloadRoundSample candSample = candPayloads[r].samples.firstWhere(
        (WorkloadRoundSample s) => s.id == descriptor.id,
      );
      refMedians.add(refSample.medianUs);
      candMedians.add(candSample.medianUs);
      refTimedSamples.add(refSample.samplesUs);
      candTimedSamples.add(candSample.samplesUs);
      refRssSamples.add(
        (refSample.peakRssBytes ?? refPayloads[r].maxRssBytes).toDouble(),
      );
      candRssSamples.add(
        (candSample.peakRssBytes ?? candPayloads[r].maxRssBytes).toDouble(),
      );
    }

    comparisons.add(
      evaluateWorkloadVerdict(
        suite: 'flutter',
        id: descriptor.id,
        label: descriptor.label,
        referenceRoundMedians: refMedians,
        candidateRoundMedians: candMedians,
        referenceRoundSamples: refTimedSamples,
        candidateRoundSamples: candTimedSamples,
        schedule: buildRoundOrderSchedule(refMedians.length),
        acceptedTime: acceptedRun == null
            ? null
            : acceptedAllowanceOf(
                descriptor.id,
                AcceptedMeasure.time,
                run: acceptedRun,
                table: acceptedRowTable,
              ),
      ),
    );

    rssChecks.add(
      evaluateRssVerdict(
        suite: 'flutter',
        workloadId: descriptor.id,
        label: descriptor.label,
        referencePeakRssBytes: computeMedian(refRssSamples).round(),
        candidatePeakRssBytes: computeMedian(candRssSamples).round(),
      ),
    );
  }

  return (workloads: comparisons, rssChecks: rssChecks);
}

/// Aggregates Flutter widget benchmark medians and per-workload peak RSS across
/// interleaved `flutter test` rounds (ordered smallest-to-largest footprint so
/// heavy `550 KB` guide builds never mask smaller workloads' peak RSS),
/// reading owner-accepted time entries from [acceptedRowTable] that apply to
/// [acceptedRun] (none when it is `null`).
({
  List<WorkloadComparisonResult> workloads,
  List<RssComparisonResult> rssChecks,
})
aggregateFlutterSuiteRounds({
  required List<FlutterWorkloadDescriptor> workloads,
  required List<WorkerRoundPayload> refRounds,
  required List<WorkerRoundPayload> candRounds,
  List<RoundExecutionOrder>? schedule,
  AcceptedRun? acceptedRun,
  List<AcceptedRow> acceptedRowTable = acceptedRows,
}) {
  final List<WorkloadComparisonResult> comparisons =
      <WorkloadComparisonResult>[];
  final List<RssComparisonResult> rssChecks = <RssComparisonResult>[];

  for (final FlutterWorkloadDescriptor descriptor in workloads) {
    final List<double> refMedians = <double>[];
    final List<double> candMedians = <double>[];
    final List<List<double>?> refTimedSamples = <List<double>?>[];
    final List<List<double>?> candTimedSamples = <List<double>?>[];
    final List<double> refRssSamples = <double>[];
    final List<double> candRssSamples = <double>[];

    for (int r = 0; r < refRounds.length; r++) {
      final WorkloadRoundSample refSample = refRounds[r].samples.firstWhere(
        (WorkloadRoundSample s) => s.id == descriptor.id,
      );
      final WorkloadRoundSample candSample = candRounds[r].samples.firstWhere(
        (WorkloadRoundSample s) => s.id == descriptor.id,
      );
      refMedians.add(refSample.medianUs);
      candMedians.add(candSample.medianUs);
      refTimedSamples.add(refSample.samplesUs);
      candTimedSamples.add(candSample.samplesUs);
      refRssSamples.add(
        (refSample.peakRssBytes ?? refRounds[r].maxRssBytes).toDouble(),
      );
      candRssSamples.add(
        (candSample.peakRssBytes ?? candRounds[r].maxRssBytes).toDouble(),
      );
    }

    comparisons.add(
      evaluateWorkloadVerdict(
        suite: 'flutter',
        id: descriptor.id,
        label: descriptor.label,
        referenceRoundMedians: refMedians,
        candidateRoundMedians: candMedians,
        referenceRoundSamples: refTimedSamples,
        candidateRoundSamples: candTimedSamples,
        schedule: schedule,
        acceptedTime: acceptedRun == null
            ? null
            : acceptedAllowanceOf(
                descriptor.id,
                AcceptedMeasure.time,
                run: acceptedRun,
                table: acceptedRowTable,
              ),
      ),
    );

    rssChecks.add(
      evaluateRssVerdict(
        suite: 'flutter',
        workloadId: descriptor.id,
        label: descriptor.label,
        referencePeakRssBytes: computeMedian(refRssSamples).round(),
        candidatePeakRssBytes: computeMedian(candRssSamples).round(),
      ),
    );
  }

  return (workloads: comparisons, rssChecks: rssChecks);
}

String _resolveAgainstCwd(String rawPath, String cwd) {
  final String absCwd = File(cwd).isAbsolute
      ? cwd
      : Directory(cwd).absolute.path;
  final String joined = File(rawPath).isAbsolute ? rawPath : '$absCwd/$rawPath';
  String normalized = Uri.file(joined).toFilePath();
  while (normalized.length > 1 && normalized.endsWith('/')) {
    normalized = normalized.substring(0, normalized.length - 1);
  }
  return normalized;
}

String _inferRepoRootFromCwd() {
  Directory dir = Directory.current.absolute;
  for (int depth = 0; depth < 5; depth++) {
    final File marker = File(
      '${dir.path}/packages/markdown_engine/pubspec.yaml',
    );
    if (marker.existsSync()) {
      return dir.path;
    }
    final Directory parent = dir.parent;
    if (parent.path == dir.path) {
      break;
    }
    dir = parent;
  }
  return Directory.current.absolute.path;
}

final class _HostMetadata {
  const _HostMetadata({
    required this.cpuBrand,
    required this.arch,
    required this.os,
    required this.cores,
    required this.dartVersion,
  });

  final String cpuBrand;
  final String arch;
  final String os;
  final int cores;
  final String dartVersion;

  Map<String, Object?> toJson() => <String, Object?>{
    'cpuBrand': cpuBrand,
    'arch': arch,
    'os': os,
    'cores': cores,
    'dartVersion': dartVersion,
  };
}

_HostMetadata _collectHostMetadata({int? coresOverride}) {
  String cpuBrand = '${Platform.operatingSystem} CPU';
  String arch = 'unknown';

  try {
    final ProcessResult uname = Process.runSync('uname', const <String>['-m']);
    if (uname.exitCode == 0) {
      arch = (uname.stdout as String).trim();
    }
  } on ProcessException {
    arch = 'unknown';
  }

  if (Platform.isMacOS) {
    try {
      const List<String> sysctlArgs = <String>[
        '-n',
        'machdep.cpu.brand_string',
      ];
      final ProcessResult cpu = Process.runSync('sysctl', sysctlArgs);
      if (cpu.exitCode == 0 && (cpu.stdout as String).trim().isNotEmpty) {
        cpuBrand = (cpu.stdout as String).trim();
      }
    } on ProcessException {
      // Keep fallback label.
    }
  } else if (Platform.isLinux) {
    final File cpuInfo = File('/proc/cpuinfo');
    if (cpuInfo.existsSync()) {
      for (final String line in cpuInfo.readAsLinesSync()) {
        if (line.startsWith('model name')) {
          final int colon = line.indexOf(':');
          if (colon != -1) {
            cpuBrand = line.substring(colon + 1).trim();
            break;
          }
        }
      }
    }
  }

  return _HostMetadata(
    cpuBrand: cpuBrand,
    arch: arch,
    os: Platform.operatingSystem,
    cores: coresOverride ?? Platform.numberOfProcessors,
    dartVersion: Platform.version.split(' ').first,
  );
}
