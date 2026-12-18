import 'dart:io';
import 'dart:math' as math;

import 'accepted_rows.dart';
import 'core_workloads.dart';
import 'host_cpu.dart';
import 'pooled_verdict.dart';
import 'rss_samples.dart';
import 'verdict.dart';
import 'work_counts.dart';

/// Purpose of a gating run; the purposes share the gate layout set and draw
/// their A/A and candidate sets from their own seeds.
enum LayoutPurpose {
  /// A card: head against its base and against `0.2.1`.
  card,

  /// The release: head against `0.2.1`.
  release,

  /// Calibration: `0.2.1` against itself on three disjoint seed sets, the
  /// first of them the shared gate set.
  calibration,
}

/// Role of a side's layout set within a purpose.
enum LayoutRole {
  /// The gate set: R, B and H (card, release); R (calibration).
  gate,

  /// The A/A set R′ is drawn from; never plain.
  aa,

  /// The candidate set H := `0.2.1` uses in calibration; never plain.
  candidate,
}

/// Seed base of the gate set: R, B and H in card and release runs, and R in
/// calibration. Every purpose shares it, so the calibration run measures the
/// exact R layouts every card and release run compares against.
const int sharedGateSeedBase = 2026112900;

/// Seed base of each (purpose, role); layout `i` of a set uses
/// `Random(base + i)`. The gate set is shared by every purpose; the A/A and
/// candidate sets are each purpose's own. Distinct bases are at least 100
/// apart, so the sets of up to 49 layouts never share a seed.
const Map<(LayoutPurpose, LayoutRole), int> layoutSeedBases =
    <(LayoutPurpose, LayoutRole), int>{
      (LayoutPurpose.card, LayoutRole.gate): sharedGateSeedBase,
      (LayoutPurpose.card, LayoutRole.aa): 2026113000,
      (LayoutPurpose.release, LayoutRole.gate): sharedGateSeedBase,
      (LayoutPurpose.release, LayoutRole.aa): 2026120200,
      (LayoutPurpose.calibration, LayoutRole.gate): sharedGateSeedBase,
      (LayoutPurpose.calibration, LayoutRole.aa): 2026120400,
      (LayoutPurpose.calibration, LayoutRole.candidate): 2026120500,
    };

/// Seed base of ([purpose], [role]); throws when the purpose has no such set.
int layoutSeedBase(LayoutPurpose purpose, LayoutRole role) {
  final int? base = layoutSeedBases[(purpose, role)];
  if (base == null) {
    throw ArgumentError('No $role layout set for purpose $purpose.');
  }
  return base;
}

/// One generated pad statement: `x = (x * k op (x >> s)) & 0xffffffff;`.
final class PadStatement {
  /// Creates a [PadStatement].
  const PadStatement(this.k, this.op, this.s);

  /// Multiplier (`3`-`999`).
  final int k;

  /// Operator (`^`, `+` or `-`).
  final String op;

  /// Shift (`1`-`30`).
  final int s;

  /// The Dart statement.
  String get source => 'x = (x * $k $op (x >> $s)) & 0xffffffff;';
}

/// The statements of the three pad bodies of one layout.
final class LayoutPadSpec {
  /// Creates a [LayoutPadSpec].
  const LayoutPadSpec({
    required this.index,
    required this.head,
    required this.mid,
    required this.tail,
  });

  /// The plain layout: every pad body empty.
  static const LayoutPadSpec plain = LayoutPadSpec(
    index: 0,
    head: <PadStatement>[],
    mid: <PadStatement>[],
    tail: <PadStatement>[],
  );

  /// Layout index within its set (`0` is plain).
  final int index;

  /// Statements of `layoutHeadBody` (the head site, before all other code).
  final List<PadStatement> head;

  /// Statements of `layoutMidBody` (the `toString` site).
  final List<PadStatement> mid;

  /// Statements of `layoutTail` (after `main`).
  final List<PadStatement> tail;

  /// Whether every pad body is empty.
  bool get isPlain => head.isEmpty && mid.isEmpty && tail.isEmpty;
}

/// Layout [index] of the set with [seedBase]: `Random(seedBase + index)`
/// draws the mid, tail and head statement counts (`nextInt(256)` each), then
/// each statement's `k = 3 + nextInt(997)`, operator and `s = 1 + nextInt(30)`
/// for the mid, tail and head bodies in turn. Index `0` is plain.
LayoutPadSpec layoutPadSpec({required int seedBase, required int index}) {
  if (index == 0) {
    return LayoutPadSpec.plain;
  }
  final math.Random r = math.Random(seedBase + index);
  final int a = r.nextInt(256);
  final int b = r.nextInt(256);
  final int c = r.nextInt(256);
  const List<String> ops = <String>['^', '+', '-'];
  List<PadStatement> draw(int count) => <PadStatement>[
    for (int i = 0; i < count; i++)
      PadStatement(3 + r.nextInt(997), ops[r.nextInt(3)], 1 + r.nextInt(30)),
  ];
  final List<PadStatement> mid = draw(a);
  final List<PadStatement> tail = draw(b);
  final List<PadStatement> head = draw(c);
  return LayoutPadSpec(index: index, head: head, mid: mid, tail: tail);
}

/// Names of the three generated pad bodies, whose sizes vary by layout.
const Set<String> layoutPadBodyNames = <String>{
  'layoutHeadBody',
  'layoutMidBody',
  'layoutTail',
};

/// Every pad function every build must contain.
const Set<String> layoutPadFunctionNames = <String>{
  'LayoutHead.noSuchMethod',
  'layoutHeadBody',
  'LayoutPad.toString',
  'layoutMidBody',
  'layoutTail',
};

/// The first pad symbol: the precompiler places the head site's
/// `noSuchMethod` override ahead of all other code.
const String firstPadSymbol = 'LayoutHead.noSuchMethod';

String _body(List<PadStatement> statements) =>
    statements.map((PadStatement s) => '  ${s.source}\n').join();

/// The root library of the core worker for [pad].
///
/// Three guarded pad sites shift code: a `noSuchMethod` override, which a
/// guarded dynamic call keeps in the program and the precompiler places
/// before all other code; a `toString` override, placed in the early
/// `toString` group; and a function after `main`. Each override has a
/// constant body that calls a static `never-inline` body holding the
/// statements, so shifts are 4-byte granular. The guard (`g != -7`, with `g`
/// from `args.length`) tests one field while the arithmetic uses another, so
/// nothing folds away, and no pad calls an SDK API. Each body ends in its own
/// constant so the empty plain bodies are never deduplicated into one symbol.
///
/// With [counted] the worker runs `runCountedWorkerMain`
/// (`counted_workloads.dart`), the count builds' worker; the timed worker's
/// source never imports that library. With [githubPresets] as well, the
/// counted worker runs the GitHub-preset rows
/// (`github_preset_workloads.dart`) in place of the core rows; no other
/// worker imports that library, and a timed worker never runs them (an
/// [ArgumentError] otherwise).
String layoutWorkerSource(
  LayoutPadSpec pad, {
  bool counted = false,
  bool githubPresets = false,
}) {
  if (githubPresets && !counted) {
    throw ArgumentError.value(
      githubPresets,
      'githubPresets',
      'The GitHub-preset rows run in a counted worker only.',
    );
  }
  const String package = 'package:markdown_engine_release_compare';
  final String imports = <String>[
    "import '$package/core_workloads.dart';\n",
    if (counted) "import '$package/counted_workloads.dart';\n",
    if (githubPresets) "import '$package/github_preset_workloads.dart';\n",
  ].join();
  final String run = githubPresets
      ? 'runCountedWorkerMain(args, catalog: buildGithubPresetWorkloadSpecs)'
      : counted
      ? 'runCountedWorkerMain(args)'
      : 'runCoreWorkloadsWorkerMain(args)';
  return '''
// Generated by layoutWorkerSource (lib/layouts.dart); layout ${pad.index}.
// ignore_for_file: prefer_final_locals
import 'dart:io';

$imports
final class LayoutHead {
  LayoutHead(this.g, this.s);
  final int g;
  final int s;

  @override
  @pragma('vm:never-inline')
  dynamic noSuchMethod(Invocation invocation) {
    if (g != -7) {
      return null;
    }
    return layoutHeadBody(this);
  }
}

@pragma('vm:never-inline')
int layoutHeadBody(LayoutHead p) {
  if (p.g != -7) {
    return 0;
  }
  int x = p.s;
${_body(pad.head)}  return x ^ 3;
}

final class LayoutPad {
  LayoutPad(this.g, this.s);
  final int g;
  final int s;

  @override
  @pragma('vm:never-inline')
  String toString() {
    if (g != -7) {
      return '';
    }
    return layoutMidBody(this) == 0 ? '' : 'p';
  }
}

@pragma('vm:never-inline')
int layoutMidBody(LayoutPad p) {
  if (p.g != -7) {
    return 0;
  }
  int x = p.s;
${_body(pad.mid)}  return x ^ 1;
}

@pragma('vm:never-inline')
int layoutTail(LayoutPad p) {
  if (p.g != -7) {
    return 0;
  }
  int x = p.s;
${_body(pad.tail)}  return x ^ 2;
}

Object? layoutSink;

int layoutPad(int n, int m) {
  if (n != -7) {
    return 0;
  }
  layoutSink = LayoutHead(n, m);
  final Object? r = (layoutSink as dynamic).layoutProbe();
  final LayoutPad p = LayoutPad(n, m);
  return p.toString().length + layoutTail(p) + (r == null ? 0 : 1);
}

void main(List<String> args) {
  exitCode =
      $run +
      layoutPad(args.length, args.isEmpty ? 3 : args.first.length);
}
''';
}

/// One code symbol of an AOT snapshot: its address, name and size (the gap
/// to the next symbol).
final class LayoutSymbol {
  /// Creates a [LayoutSymbol].
  const LayoutSymbol(this.address, this.name, this.size);

  /// Address in the snapshot.
  final int address;

  /// Symbol name (may contain spaces and repeat).
  final String name;

  /// Bytes to the next symbol.
  final int size;
}

/// Parses `nm -n --defined-only` output: keeps `t` and `T` symbols, sorts them
/// by address, and sizes each by the gap to the next (the last, which has no
/// successor, is dropped).
List<LayoutSymbol> parseNm(String nmOutput) {
  final List<(int, String)> rows = <(int, String)>[];
  for (final String line in nmOutput.split('\n')) {
    final int first = line.indexOf(' ');
    if (first <= 0 || first + 3 > line.length) {
      continue;
    }
    final String type = line.substring(first + 1, first + 2);
    if (type != 't' && type != 'T' || line[first + 2] != ' ') {
      continue;
    }
    final int? address = int.tryParse(line.substring(0, first), radix: 16);
    if (address == null) {
      continue;
    }
    rows.add((address, line.substring(first + 3)));
  }
  rows.sort(((int, String) a, (int, String) b) => a.$1.compareTo(b.$1));
  return <LayoutSymbol>[
    for (int i = 0; i + 1 < rows.length; i++)
      LayoutSymbol(rows[i].$1, rows[i].$2, rows[i + 1].$1 - rows[i].$1),
  ];
}

/// Outcome of comparing a layout build against its side's plain build.
final class LayoutInvariantResult {
  /// Creates a [LayoutInvariantResult].
  const LayoutInvariantResult({required this.passed, this.difference});

  /// Whether the build passed.
  final bool passed;

  /// The first difference, naming the offending functions, when it failed.
  final String? difference;
}

/// Checks [layout] against [plain] (the same side's plain build): every pad
/// function is present in both, and the address-ordered (name, size)
/// sequence outside the three pad bodies is identical, so no function other
/// than a pad body changed size, appeared, disappeared or moved in order.
LayoutInvariantResult checkLayoutInvariant(
  List<LayoutSymbol> plain,
  List<LayoutSymbol> layout,
) {
  for (final (String which, List<LayoutSymbol> build)
      in <(String, List<LayoutSymbol>)>[('plain', plain), ('layout', layout)]) {
    final Set<String> names = <String>{
      for (final LayoutSymbol s in build) s.name,
    };
    final List<String> missing = layoutPadFunctionNames
        .where((String n) => !names.contains(n))
        .toList(growable: false);
    if (missing.isNotEmpty) {
      return LayoutInvariantResult(
        passed: false,
        difference: 'pad functions missing from the $which build: $missing',
      );
    }
  }
  List<(String, int)> outside(List<LayoutSymbol> build) => <(String, int)>[
    for (final LayoutSymbol s in build)
      if (!layoutPadBodyNames.contains(s.name)) (s.name, s.size),
  ];
  final List<(String, int)> a = outside(plain);
  final List<(String, int)> b = outside(layout);
  final int n = math.min(a.length, b.length);
  for (int i = 0; i < n; i++) {
    if (a[i] != b[i]) {
      return LayoutInvariantResult(
        passed: false,
        difference:
            'function $i differs: plain ${a[i].$1} (${a[i].$2} B), layout '
            '${b[i].$1} (${b[i].$2} B)',
      );
    }
  }
  if (a.length != b.length) {
    final List<(String, int)> longer = a.length > b.length ? a : b;
    return LayoutInvariantResult(
      passed: false,
      difference:
          '${a.length > b.length ? 'plain' : 'layout'} has extra functions '
          'from ${longer[n].$1}',
    );
  }
  return const LayoutInvariantResult(passed: true);
}

/// The (name, size) sequence before [firstPadSymbol].
List<(String, int)> prePadSequence(List<LayoutSymbol> build) {
  final List<(String, int)> out = <(String, int)>[];
  for (final LayoutSymbol s in build) {
    if (s.name == firstPadSymbol) {
      return out;
    }
    out.add((s.name, s.size));
  }
  return out;
}

/// The sides of [plainBySide] whose pre-pad sequence differs from the first
/// side's; empty when the region pads cannot move is identical everywhere.
List<String> prePadMismatches(Map<String, List<LayoutSymbol>> plainBySide) {
  if (plainBySide.isEmpty) {
    return const <String>[];
  }
  final List<(String, int)> first = prePadSequence(plainBySide.values.first);
  return <String>[
    for (final MapEntry<String, List<LayoutSymbol>> e in plainBySide.entries)
      if (!_sameSequence(prePadSequence(e.value), first)) e.key,
  ];
}

bool _sameSequence(List<(String, int)> a, List<(String, int)> b) {
  if (a.length != b.length) {
    return false;
  }
  for (int i = 0; i < a.length; i++) {
    if (a[i] != b[i]) {
      return false;
    }
  }
  return true;
}

/// The hottest functions of `sample` profiles of the 0.2.1 and head core
/// workers, SDK functions included, by their `nm` names. Names a side lacks
/// are skipped on that side.
const List<String> layoutHotFunctions = <String>[
  'writeEscapedHtml',
  '_InlineResolver._parseInlineString',
  '_trySplitCleanNormalizedLines',
  'String._substringUncheckedNative',
  'StringBuffer._addPart',
  'List._grow',
  '_InlineScanner._scanPlainText',
  'String.indexOf',
  'collectRemoteImagesInto.walkInlines',
  '_LazyRemoteImageCollector.walkInlines',
  'slugifyHeadingText',
  'splitTableRowSpan',
  'UnmodifiableListView.[]',
  'MapView.length',
  '_BlockEngine._incorporateLineWithCursor',
  'StreamingMarkdownController.append',
  'StringBuffer.write',
  'StringBuffer._writeString',
  'List.length=',
  '_InlineScanner._collectActiveSliceCoalesced',
  'StringBuffer._consumeBuffer',
  'collectOutlineFromBlocks.walk',
  '_StringBase.createFromCharCodes',
  '_StringBase._substringMatches',
  '_PrefixedBlockList.[]',
  'MarkdownDocument.toPlainText',
];

/// Minimum distinct 4-byte classes mod 64 (of 16) each hot function must take
/// across a side's 25 base layouts.
const int minHotFunctionClasses = 8;

/// For each [layoutHotFunctions] entry present in [builds], the number of
/// distinct `address mod 64` classes it takes across [builds].
Map<String, int> hotFunctionClassCounts(List<List<LayoutSymbol>> builds) {
  final Map<String, Set<int>> classes = <String, Set<int>>{};
  for (final List<LayoutSymbol> build in builds) {
    final Map<String, int> first = <String, int>{};
    for (final LayoutSymbol s in build) {
      first.putIfAbsent(s.name, () => s.address);
    }
    for (final String h in layoutHotFunctions) {
      final int? a = first[h];
      if (a != null) {
        classes.putIfAbsent(h, () => <int>{}).add(a % 64);
      }
    }
  }
  return <String, int>{
    for (final MapEntry<String, Set<int>> e in classes.entries)
      e.key: e.value.length,
  };
}

/// Hot functions in [classCounts] below [minHotFunctionClasses].
List<String> hotFunctionsBelowMinimum(Map<String, int> classCounts) => <String>[
  for (final MapEntry<String, int> e in classCounts.entries)
    if (e.value < minHotFunctionClasses) '${e.key} (${e.value}/16)',
];

/// Raised when a layout build cannot proceed: a missing tool, a compile
/// failure, or a broken invariant. The run refuses with exit 2.
final class LayoutBuildError extends StateError {
  /// Creates a [LayoutBuildError].
  LayoutBuildError(super.message);
}

/// The `dartaotruntime` next to the running `dart`, or `null` when absent.
String? findDartAotRuntime() {
  final File exe = File(Platform.resolvedExecutable);
  final File rt = File('${exe.parent.path}/dartaotruntime');
  return rt.existsSync() ? rt.path : null;
}

/// The `nm` that reads AOT snapshots, or `null` when absent.
String? findNm() {
  for (final String p in const <String>['/usr/bin/nm', '/usr/bin/llvm-nm']) {
    if (File(p).existsSync()) {
      return p;
    }
  }
  return null;
}

/// Builds [pad]'s worker in the staged package [stagedDir] as
/// `<outDir>/<fileStem>.aot` (`L<index>` by default) with
/// `dart compile aot-snapshot` and [defines] (`-D` pairs, none for a timed
/// build), writes its `nm` dump next to it, and returns its symbols.
/// [counted] builds the count builds' worker, over the GitHub-preset rows
/// with [githubPresets] ([layoutWorkerSource]).
Future<List<LayoutSymbol>> buildLayoutSnapshot({
  required String stagedDir,
  required String outDir,
  required LayoutPadSpec pad,
  String? fileStem,
  List<String> defines = const <String>[],
  bool counted = false,
  bool githubPresets = false,
}) async {
  final String stem = fileStem ?? 'L${pad.index}';
  final String nm = findNm() ?? (throw LayoutBuildError('nm not found.'));
  Directory(outDir).createSync(recursive: true);
  File('$stagedDir/bin/core_worker.dart').writeAsStringSync(
    layoutWorkerSource(pad, counted: counted, githubPresets: githubPresets),
  );
  final String aot = '$outDir/$stem.aot';
  final ProcessResult compile = await Process.run('dart', <String>[
    'compile',
    'aot-snapshot',
    for (final String d in defines) '-D$d',
    'bin/core_worker.dart',
    '-o',
    aot,
  ], workingDirectory: stagedDir);
  if (compile.exitCode != 0) {
    throw LayoutBuildError(
      'dart compile aot-snapshot failed for $aot:\n'
      '${compile.stdout}\n${compile.stderr}',
    );
  }
  final ProcessResult dump = await Process.run(nm, <String>[
    '-n',
    '--defined-only',
    aot,
  ]);
  if (dump.exitCode != 0) {
    throw LayoutBuildError('nm failed for $aot:\n${dump.stderr}');
  }
  File('$outDir/$stem.nm').writeAsStringSync(dump.stdout as String);
  return parseNm(dump.stdout as String);
}

/// Label of the A/A side R′ (0.2.1 on the A/A seed set).
const String sideAa = "R'";

/// The sides of a purpose, in palindrome order: card `R H B R′`, release
/// and calibration `R H R′`.
List<String> layoutSides(LayoutPurpose purpose) => purpose == LayoutPurpose.card
    ? const <String>['R', 'H', 'B', sideAa]
    : const <String>['R', 'H', sideAa];

/// The palindrome for [rotation]: [sides] rotated left by [rotation], then
/// the same in reverse (`RHR′R′HR`, `HR′RRR′H`, `R′RHHRR′` for three sides).
/// Across the rotations each side holds every position equally often and is
/// preceded by itself equally often.
List<String> layoutPalindrome(List<String> sides, int rotation) {
  final int k = sides.length;
  final List<String> rot = <String>[
    for (int i = 0; i < k; i++) sides[(i + rotation) % k],
  ];
  return <String>[...rot, ...rot.reversed];
}

/// The blocks (slot, rotation) measured for [slots]: the plain slot `0` runs
/// every rotation, and pad slot `i` runs rotation `i mod k`.
List<(int, int)> layoutBlocks(Iterable<int> slots, int k) => <(int, int)>[
  for (final int slot in slots)
    if (slot == 0)
      for (int r = 0; r < k; r++) (0, r)
    else
      (slot, slot % k),
];

/// The set and index side [side] builds for layout [slot] of [purpose]: the
/// gate set at index `slot` for R, B and H (card and release); the A/A set at
/// `slot + 1` for R′; the candidate set at `slot + 1` for calibration H. R′
/// and calibration H are therefore never plain.
({LayoutRole role, int index}) layoutSlotPad(
  LayoutPurpose purpose,
  String side,
  int slot,
) {
  if (side == sideAa) {
    return (role: LayoutRole.aa, index: slot + 1);
  }
  if (side == 'H' && purpose == LayoutPurpose.calibration) {
    return (role: LayoutRole.candidate, index: slot + 1);
  }
  return (role: LayoutRole.gate, index: slot);
}

/// The workload order of block ([slot], [rotation]), shuffled from
/// `Random(seedBase ^ (slot * 31 + rotation))`.
List<String> layoutBlockOrder(
  List<String> workloads,
  int seedBase,
  int slot,
  int rotation,
) {
  final List<String> order = List<String>.of(workloads);
  order.shuffle(math.Random(seedBase ^ (slot * 31 + rotation)));
  return order;
}

/// The H/R layouts of a row above [timeBlockRatio]: how many, the largest,
/// and the `sample` command that profiles the head binary of the largest.
typedef WorstLayout = ({
  int over,
  int slot,
  double ratio,
  String sampleCommand,
});

/// The layouts-mode result of one core workload.
final class CoreLayoutResult {
  /// Creates a [CoreLayoutResult].
  const CoreLayoutResult({
    required this.id,
    required this.gated,
    required this.pools,
    required this.meanLogPools,
    required this.perLayout,
    required this.extended,
    required this.decision,
    this.rssSpread = const <String, RssSideSpread>{},
    this.worstLayout,
    this.countedOnly = false,
  });

  /// Workload id.
  final String id;

  /// Whether the row is a counted row: it has a work count on its gated
  /// pair and no time, RSS or A/A measure (the GitHub-preset rows).
  final bool countedOnly;

  /// Whether this workload decides the verdict (reported ones never do).
  final bool gated;

  /// Pooled time statistics per pair (`H/R`, `H/B`, `B/R`, `R'/R`), each
  /// round's value the median of its index-paired sample log ratios.
  final Map<String, PooledStats> pools;

  /// The same pools with each round's value the mean of its index-paired
  /// sample log ratios, printed beside [pools].
  final Map<String, PooledStats> meanLogPools;

  /// Per-layout log ratios per pair, by slot.
  final Map<String, List<double>> perLayout;

  /// Whether the 24-layout extension ran.
  final bool extended;

  /// The verdict and the evidence it was decided on.
  final CoreWorkRuleDecision decision;

  /// Kept RSS sample count, min, median, max and max launch per side of the
  /// RSS pair.
  final Map<String, RssSideSpread> rssSpread;

  /// The H/R layouts above [timeBlockRatio], when any.
  final WorstLayout? worstLayout;

  /// Work deltas per pair.
  Map<String, WorkDelta> get work => decision.work;

  /// RSS-pair peak RSS ratio (median per side).
  double get rssRatio => decision.rssRatio;

  /// The workload's verdict.
  WorkloadVerdict get verdict => decision.verdict;

  /// Serializes this result.
  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'gated': gated,
    if (countedOnly) 'countedOnly': true,
    ...decision.toJson(),
    if (rssSpread.isNotEmpty)
      'rssSpread': <String, Object?>{
        for (final MapEntry<String, RssSideSpread> e in rssSpread.entries)
          e.key: e.value.toJson(),
      },
    'extended': extended,
    'pools': <String, Object?>{
      for (final MapEntry<String, PooledStats> e in pools.entries)
        e.key: e.value.toJson(),
    },
    'meanLogPools': <String, Object?>{
      for (final MapEntry<String, PooledStats> e in meanLogPools.entries)
        e.key: e.value.toJson(),
    },
    'perLayoutRatios': <String, Object?>{
      for (final MapEntry<String, List<double>> e in perLayout.entries)
        e.key: e.value
            .map((double v) => (math.exp(v) * 1e6).roundToDouble() / 1e6)
            .toList(growable: false),
    },
    if (worstLayout != null)
      'worstLayout': <String, Object?>{
        'over': worstLayout!.over,
        'slot': worstLayout!.slot,
        'ratio': worstLayout!.ratio,
        'sampleCommand': worstLayout!.sampleCommand,
      },
  };
}

/// Pairs (numerator, denominator) measured for a purpose.
List<(String, String)> layoutPairs(LayoutPurpose purpose) =>
    purpose == LayoutPurpose.card
    ? const <(String, String)>[
        ('H', 'R'),
        ('H', 'B'),
        ('B', 'R'),
        (sideAa, 'R'),
      ]
    : const <(String, String)>[('H', 'R'), (sideAa, 'R')];

/// The pair whose peak RSS is bounded at `1.10`: `H/B` in card runs, `H/R`
/// otherwise.
(String, String) rssPair(LayoutPurpose purpose) =>
    purpose == LayoutPurpose.card ? ('H', 'B') : ('H', 'R');

String _pairKey((String, String) p) => '${p.$1}/${p.$2}';

/// The per-palindrome log ratio of [pair] in one palindrome's payloads: the
/// mean of the two occurrence-matched [pairedRoundLogRatio] values, or with
/// [meanOfLogs] of the [pairedRoundMeanLogRatio] values.
double palindromeLogRatio(
  Map<String, List<WorkloadRoundSample>> occurrences,
  (String, String) pair, {
  bool meanOfLogs = false,
}) {
  final List<WorkloadRoundSample> num = occurrences[pair.$1]!;
  final List<WorkloadRoundSample> den = occurrences[pair.$2]!;
  double sum = 0.0;
  for (int j = 0; j < 2; j++) {
    sum += (meanOfLogs ? pairedRoundMeanLogRatio : pairedRoundLogRatio)(
      referenceMedianUs: den[j].medianUs,
      candidateMedianUs: num[j].medianUs,
      referenceSamplesUs: den[j].samplesUs,
      candidateSamplesUs: num[j].samplesUs,
    );
  }
  return sum / 2.0;
}

/// Counts one workload's work: its [WorkDelta] per pair of the purpose.
typedef WorkCounter = Future<Map<String, WorkDelta>> Function(String workload);

typedef _CoreKeptOccurrence = ({
  WorkloadRoundSample sample,
  int rssBytes,
  int launch,
});

/// Runs the layouts-mode core suite: the base layouts for every workload and
/// the extension for the workloads whose H/R (or card H/B) SE exceeds
/// `0.25%`; then counts each workload's work with [countWork] and decides it
/// with [decideWorkRule] (reading the owner-accepted allowances of
/// [acceptedRowTable] that apply to the run of [purpose] and [card],
/// [AcceptedRun.applies]).
///
/// Each palindrome of one workload runs back to back as one CPU unit through
/// [rssLog] (defaulting to [RssSampleLog.memory] for in-memory runs). Each
/// block starts with one unmeasured `--tiny` run per side. Peak RSS ratios and
/// [CoreLayoutResult.rssSpread] are computed over the kept occurrences only.
Future<List<CoreLayoutResult>> runLayoutSuite({
  required LayoutPurpose purpose,
  String? card,
  required List<String> workloads,
  required Set<String> gated,
  required LayoutWorkerInvoker invoke,
  required String Function(String side, int slot) aotPathOf,
  required String aotRuntime,
  required WorkCounter countWork,
  CpuUnitRunner? cpu,
  RssSampleLog? rssLog,
  void Function(String line)? log,
  List<AcceptedRow> acceptedRowTable = acceptedRows,
}) async {
  final RssSampleLog sampleLog = rssLog ?? RssSampleLog.memory();
  final AcceptedRun acceptedRun = AcceptedRun(purpose, card: card);
  final List<String> sides = layoutSides(purpose);
  final int k = sides.length;
  final int seedBase = layoutSeedBase(purpose, LayoutRole.gate);
  // workload -> slot -> rotation -> side -> kept occurrences
  final Map<String, Map<int, Map<int, Map<String, List<_CoreKeptOccurrence>>>>>
  data = <String, Map<int, Map<int, Map<String, List<_CoreKeptOccurrence>>>>>{
    for (final String w in workloads)
      w: <int, Map<int, Map<String, List<_CoreKeptOccurrence>>>>{},
  };

  Future<void> measure(List<(int, int)> blocks, List<String> subset) async {
    for (final (int slot, int rotation) in blocks) {
      for (final String side in sides) {
        await invoke(side: side, slot: slot);
      }
      final List<String> palindrome = layoutPalindrome(sides, rotation);
      for (final String w in layoutBlockOrder(
        subset,
        seedBase,
        slot,
        rotation,
      )) {
        final String unitLabel = 'L$slot rot$rotation $w';
        Future<Map<String, List<_CoreKeptOccurrence>>> unit(
          RssUnitCollector collector,
        ) async {
          final Map<String, List<_CoreKeptOccurrence>> occ =
              <String, List<_CoreKeptOccurrence>>{};
          for (final String side in palindrome) {
            final WorkerRoundPayload p = await invoke(
              side: side,
              slot: slot,
              workload: w,
            );
            final WorkloadRoundSample sample = p.samples.firstWhere(
              (WorkloadRoundSample s) => s.id == w,
            );
            final RssLaunchReading rss = collector.recordCore(
              workload: w,
              side: side,
              slot: slot,
              rotation: rotation,
              peakRssBytes: sample.peakRssBytes,
              processMaxRssBytes: p.maxRssBytes,
            );
            final _CoreKeptOccurrence entry = (
              sample: sample,
              rssBytes: rss.rssBytes,
              launch: rss.launch,
            );
            occ.putIfAbsent(side, () => <_CoreKeptOccurrence>[]).add(entry);
          }
          return occ;
        }

        final Map<String, List<_CoreKeptOccurrence>> occ = await sampleLog
            .runUnit<Map<String, List<_CoreKeptOccurrence>>>(
              suite: 'core',
              label: unitLabel,
              launches: palindrome.length,
              cpu: cpu,
              unit: unit,
            );
        data[w]!.putIfAbsent(
          slot,
          () => <int, Map<String, List<_CoreKeptOccurrence>>>{},
        )[rotation] = occ;
      }
    }
  }

  List<double> perLayout(
    String w,
    (String, String) pair,
    Iterable<int> slots, {
    bool meanOfLogs = false,
  }) {
    return <double>[
      for (final int slot in slots)
        () {
          double sum = 0.0;
          int n = 0;
          for (final Map<String, List<_CoreKeptOccurrence>> occ
              in data[w]![slot]!.values) {
            sum += palindromeLogRatio(
              <String, List<WorkloadRoundSample>>{
                pair.$1: <WorkloadRoundSample>[
                  for (final _CoreKeptOccurrence x in occ[pair.$1]!) x.sample,
                ],
                pair.$2: <WorkloadRoundSample>[
                  for (final _CoreKeptOccurrence x in occ[pair.$2]!) x.sample,
                ],
              },
              pair,
              meanOfLogs: meanOfLogs,
            );
            n++;
          }
          return sum / n;
        }(),
    ];
  }

  final List<int> baseSlots = <int>[
    for (int i = 0; i < baseLayoutCount; i++) i,
  ];
  final List<int> extSlots = <int>[
    for (int i = baseLayoutCount; i < extendedLayoutCount; i++) i,
  ];
  log?.call(
    'Core layouts: ${baseSlots.length} base layouts, ${sides.join(' ')}',
  );
  await measure(layoutBlocks(baseSlots, k), workloads);

  final Set<String> extendedSet = <String>{
    for (final String w in workloads)
      if (needsLayoutExtension(
        headVsRef: poolLayoutValues(perLayout(w, ('H', 'R'), baseSlots)),
        headVsBase: purpose == LayoutPurpose.card
            ? poolLayoutValues(perLayout(w, ('H', 'B'), baseSlots))
            : null,
      ))
        w,
  };
  if (extendedSet.isNotEmpty) {
    log?.call('Core extension: ${extendedSet.length} workloads, 24 layouts');
    await measure(
      layoutBlocks(extSlots, k),
      workloads.where(extendedSet.contains).toList(growable: false),
    );
  }

  final List<CoreLayoutResult> results = <CoreLayoutResult>[];
  log?.call(
    'Core work: timed instructions per op, L0-L${workCountSlots - 1} x '
    '$workCountRounds rounds per side',
  );
  for (final String w in workloads) {
    final List<int> slots = extendedSet.contains(w)
        ? <int>[...baseSlots, ...extSlots]
        : baseSlots;
    final Map<String, List<double>> values = <String, List<double>>{
      for (final (String, String) pair in layoutPairs(purpose))
        _pairKey(pair): perLayout(w, pair, slots),
    };
    final Map<String, PooledStats> meanLogPools = <String, PooledStats>{
      for (final (String, String) pair in layoutPairs(purpose))
        _pairKey(pair): poolLayoutValues(
          perLayout(w, pair, slots, meanOfLogs: true),
        ),
    };
    final Map<String, WorkDelta> work = await countWork(w);
    RssSideSpread sideSpread(String side) {
      return RssSideSpread.fromReadings(<RssLaunchReading>[
        for (final int slot in slots)
          for (final Map<String, List<_CoreKeptOccurrence>> occ
              in data[w]![slot]!.values)
            for (final _CoreKeptOccurrence x in occ[side]!)
              (rssBytes: x.rssBytes, launch: x.launch),
      ]);
    }

    final (String, String) rp = rssPair(purpose);
    final RssSideSpread numSpread = sideSpread(rp.$1);
    final RssSideSpread denSpread = sideSpread(rp.$2);
    final int num = numSpread.medianBytes;
    final int den = denSpread.medianBytes;
    final List<double> hr = values['H/R']!;
    WorstLayout? worst;
    final List<int> over = <int>[
      for (int i = 0; i < hr.length; i++)
        if (hr[i] > math.log(timeBlockRatio) + 1e-12) i,
    ];
    if (over.isNotEmpty) {
      final int top = over.reduce((int a, int b) => hr[a] >= hr[b] ? a : b);
      final String profileArgs = coreWorkerArgs(
        aotPath: aotPathOf('H', slots[top]),
        workload: w,
        repeat: 200,
      ).join(' ');
      worst = (
        over: over.length,
        slot: slots[top],
        ratio: math.exp(hr[top]),
        sampleCommand:
            'sample <pid> 10 -file sample_${w}_L${slots[top]}.txt  # pid of: '
            '$aotRuntime $profileArgs',
      );
    }
    final Map<String, PooledStats> pools = <String, PooledStats>{
      for (final MapEntry<String, List<double>> e in values.entries)
        e.key: poolLayoutValues(e.value),
    };
    results.add(
      CoreLayoutResult(
        id: w,
        gated: gated.contains(w),
        pools: pools,
        meanLogPools: meanLogPools,
        perLayout: values,
        extended: extendedSet.contains(w),
        rssSpread: <String, RssSideSpread>{rp.$1: numSpread, rp.$2: denSpread},
        decision: decideWorkRule(
          time: pools,
          work: work,
          rssRatio: den > 0 ? num / den : 1.0,
          acceptedWork: acceptedAllowanceOf(
            w,
            AcceptedMeasure.work,
            run: acceptedRun,
            table: acceptedRowTable,
          ),
          acceptedTime: acceptedAllowanceOf(
            w,
            AcceptedMeasure.time,
            run: acceptedRun,
            table: acceptedRowTable,
          ),
        ),
        worstLayout: worst,
      ),
    );
  }
  return results;
}

/// One side's layout builds.
final class SideLayoutBuild {
  /// Creates a [SideLayoutBuild].
  const SideLayoutBuild({
    required this.side,
    required this.outDir,
    required this.pads,
    required this.hotClasses,
  });

  /// Side label.
  final String side;

  /// Directory holding `L<slot>.aot` and `L<slot>.nm`.
  final String outDir;

  /// Per slot, the pad built: its set, index and statement counts.
  final Map<int, ({LayoutRole role, int index, int head, int mid, int tail})>
  pads;

  /// Distinct mod-64 classes of each hot function over the base layouts.
  final Map<String, int> hotClasses;

  /// The `.aot` file of [slot].
  String aotPath(int slot) => '$outDir/L$slot.aot';

  /// Serializes this side's builds.
  Map<String, Object?> toJson() => <String, Object?>{
    'side': side,
    'outDir': outDir,
    'layouts': <Object?>[
      for (final MapEntry<
            int,
            ({LayoutRole role, int index, int head, int mid, int tail})
          >
          e
          in pads.entries)
        <String, Object?>{
          'slot': e.key,
          'set': e.value.role.name,
          'index': e.value.index,
          'head': e.value.head,
          'mid': e.value.mid,
          'tail': e.value.tail,
        },
    ],
    'hotFunctionClasses': hotClasses,
  };
}

/// Every side's layout builds for a run, checked before any timing.
final class LayoutBuildSummary {
  /// Creates a [LayoutBuildSummary].
  const LayoutBuildSummary({
    required this.sides,
    this.prePadDifferences = const <String>[],
    this.identityGuard = const <String, String?>{},
  });

  /// Builds per side.
  final List<SideLayoutBuild> sides;

  /// The identity guard per side: the reference directory whose `.nm` files
  /// every timed build of the side matched, or `null` for an unguarded side.
  final Map<String, String?> identityGuard;

  /// Sides whose plain pre-pad sequence differs from R's (empty when the
  /// whole text moves on every side).
  final List<String> prePadDifferences;

  /// The build of [side].
  SideLayoutBuild side(String side) =>
      sides.firstWhere((SideLayoutBuild s) => s.side == side);

  /// Serializes the summary.
  Map<String, Object?> toJson() => <String, Object?>{
    'invariant': 'passed',
    'prePadDifferences': prePadDifferences,
    'identityGuard': identityGuard,
    'sides': sides
        .map((SideLayoutBuild s) => s.toJson())
        .toList(growable: false),
  };
}

/// Builds one layout snapshot of a staged package and returns its symbols.
typedef LayoutSnapshotBuilder = Future<List<LayoutSymbol>> Function({
  required String stagedDir,
  required String outDir,
  required LayoutPadSpec pad,
  String? fileStem,
  List<String> defines,
  bool counted,
  bool githubPresets,
});

/// Builds all [slotCount] layouts of every side of [purpose] into
/// `<runDir>/<side>/`, from the staged package of each side's code
/// ([stagedDirOf]: R, H and B; R' and calibration H build from R's), and
/// checks them before timing: each build against its package's plain
/// build, the pre-pad sequence across packages, and the hot functions'
/// mod-64 classes over the base layouts. [build] builds each snapshot.
///
/// Throws [LayoutBuildError] on any violation, which refuses the run.
Future<LayoutBuildSummary> buildRunLayouts({
  required LayoutPurpose purpose,
  required String Function(String side) stagedDirOf,
  required String runDir,
  int slotCount = extendedLayoutCount,
  LayoutSnapshotBuilder build = buildLayoutSnapshot,
  void Function(String line)? log,
}) async {
  final List<String> sides = layoutSides(purpose);
  final Map<String, List<LayoutSymbol>> plainOf =
      <String, List<LayoutSymbol>>{};
  final List<SideLayoutBuild> builds = <SideLayoutBuild>[];
  // Package plains first: sides whose slot 0 is plain.
  final List<String> ordered = <String>[
    ...sides.where((String s) => layoutSlotPad(purpose, s, 0).index == 0),
    ...sides.where((String s) => layoutSlotPad(purpose, s, 0).index != 0),
  ];
  for (final String side in ordered) {
    final String outDir = '$runDir/$side';
    log?.call('Building $slotCount layouts for $side...');
    final Map<int, ({LayoutRole role, int index, int head, int mid, int tail})>
    pads = <int, ({LayoutRole role, int index, int head, int mid, int tail})>{};
    final List<List<LayoutSymbol>> base = <List<LayoutSymbol>>[];
    for (int slot = 0; slot < slotCount; slot++) {
      final ({LayoutRole role, int index}) p = layoutSlotPad(
        purpose,
        side,
        slot,
      );
      final LayoutPadSpec spec = layoutPadSpec(
        seedBase: layoutSeedBase(purpose, p.role),
        index: p.index,
      );
      final List<LayoutSymbol> symbols = await build(
        stagedDir: stagedDirOf(side),
        outDir: outDir,
        pad: spec,
        fileStem: 'L$slot',
      );
      if (spec.isPlain) {
        plainOf[side] = symbols;
      }
      final List<LayoutSymbol>? plain = plainOf[side] ?? plainOf['R'];
      if (plain == null) {
        throw LayoutBuildError('No plain build to check $side L$slot against.');
      }
      final LayoutInvariantResult inv = checkLayoutInvariant(plain, symbols);
      if (!inv.passed) {
        throw LayoutBuildError(
          'Layout invariant broken on $side L$slot: ${inv.difference}',
        );
      }
      pads[slot] = (
        role: p.role,
        index: p.index,
        head: spec.head.length,
        mid: spec.mid.length,
        tail: spec.tail.length,
      );
      if (slot < baseLayoutCount) {
        base.add(symbols);
      }
    }
    final Map<String, int> classes = hotFunctionClassCounts(base);
    final List<String> low = hotFunctionsBelowMinimum(classes);
    if (low.isNotEmpty) {
      throw LayoutBuildError(
        'Hot functions on $side take fewer than $minHotFunctionClasses of 16 '
        'mod-64 classes across $baseLayoutCount layouts: ${low.join(', ')}',
      );
    }
    builds.add(
      SideLayoutBuild(
        side: side,
        outDir: outDir,
        pads: pads,
        hotClasses: classes,
      ),
    );
  }
  final List<String> mismatches = prePadMismatches(plainOf);
  if (mismatches.isNotEmpty) {
    // The compiler's dispatch-table packing decides which code leads a
    // build, so a difference here is recorded in the run's layouts and
    // reported, not refused.
    log?.call(
      'Note: the code before the first pad differs between plain builds: '
      '${mismatches.join(', ')} against ${plainOf.keys.first}; the '
      "compiler's dispatch-table packing places it.",
    );
  }
  return LayoutBuildSummary(sides: builds, prePadDifferences: mismatches);
}

/// The defines of the count builds.
const List<String> countBuildDefines = <String>[
  'release_compare.timed_rusage=true',
];

/// The directory under a side's run directory that holds its GitHub-preset
/// count builds.
const String githubPresetCountDir = 'count_github';

/// Builds the count builds of every side of [purpose] (or of [sides]): the
/// counted worker with [countBuildDefines] at slots `0`-`workCountSlots - 1`,
/// on the pads the timed builds of the same slots use, into
/// `<runDir>/<side>/count/L<slot>.aot`, or with [githubPresets] the counted
/// worker over the GitHub-preset rows into
/// `<runDir>/<side>/`[githubPresetCountDir]`/L<slot>.aot`. Returns each
/// build's path.
Future<String Function(String side, int slot)> buildCountLayouts({
  required LayoutPurpose purpose,
  required String Function(String side) stagedDirOf,
  required String runDir,
  LayoutSnapshotBuilder build = buildLayoutSnapshot,
  void Function(String line)? log,
  List<String>? sides,
  bool githubPresets = false,
}) async {
  final String dirName = githubPresets ? githubPresetCountDir : 'count';
  String outDirOf(String side) => '$runDir/$side/$dirName';
  for (final String side in sides ?? layoutSides(purpose)) {
    log?.call(
      'Building $workCountSlots ${githubPresets ? 'GitHub-preset ' : ''}'
      'count builds for $side...',
    );
    for (int slot = 0; slot < workCountSlots; slot++) {
      final ({LayoutRole role, int index}) p = layoutSlotPad(
        purpose,
        side,
        slot,
      );
      await build(
        stagedDir: stagedDirOf(side),
        outDir: outDirOf(side),
        pad: layoutPadSpec(
          seedBase: layoutSeedBase(purpose, p.role),
          index: p.index,
        ),
        fileStem: 'L$slot',
        defines: countBuildDefines,
        counted: true,
        githubPresets: githubPresets,
      );
    }
  }
  return (String side, int slot) => '${outDirOf(side)}/L$slot.aot';
}

/// The identity guard: every timed build of each side named in
/// [references] (`<runDir>/<side>/L<slot>.nm`, slots `0` to
/// `slotCount - 1`) must equal the reference directory's `L<slot>.nm` byte
/// for byte. A side of [purpose] without a reference is unguarded.
///
/// `.nm` equality checks that every symbol's address, name and size are the
/// reference build's; it is blind to data and constant changes that keep
/// every address.
///
/// Returns each side's reference directory (`null` when unguarded). Throws
/// [LayoutBuildError], which refuses the run, on a side the purpose does not
/// have, a missing reference file, or any difference.
Map<String, String?> checkIdentityGuard({
  required LayoutPurpose purpose,
  required String runDir,
  required Map<String, String> references,
  int slotCount = extendedLayoutCount,
}) {
  final List<String> sides = layoutSides(purpose);
  for (final String side in references.keys) {
    if (!sides.contains(side)) {
      throw LayoutBuildError(
        'Identity guard: a ${purpose.name} run has no side $side '
        '(sides: ${sides.join(' ')}).',
      );
    }
  }
  final List<String> differing = <String>[];
  for (final MapEntry<String, String> e in references.entries) {
    for (int slot = 0; slot < slotCount; slot++) {
      final File ref = File('${e.value}/L$slot.nm');
      if (!ref.existsSync()) {
        throw LayoutBuildError(
          'Identity guard: ${e.key} has no reference ${ref.path}.',
        );
      }
      final File built = File('$runDir/${e.key}/L$slot.nm');
      if (!built.existsSync() ||
          built.readAsStringSync() != ref.readAsStringSync()) {
        differing.add('${e.key} L$slot');
      }
    }
  }
  if (differing.isNotEmpty) {
    throw LayoutBuildError(
      'Identity guard: timed builds differ from their reference .nm: '
      '${differing.take(8).join(', ')}'
      '${differing.length > 8 ? ' and ${differing.length - 8} more' : ''}.',
    );
  }
  return <String, String?>{
    for (final String side in sides) side: references[side],
  };
}
