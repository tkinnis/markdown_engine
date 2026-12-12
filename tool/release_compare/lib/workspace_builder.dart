import 'dart:io';

/// Expected `pubspec.yaml` version of the pinned `v0.2.1` reference checkout.
const String expectedReferenceVersion = '0.2.1';

/// Resolved absolute filesystem paths for a `markdown_engine` and
/// `markdown_engine_flutter` package pair.
final class PackagePairPaths {
  /// Creates a [PackagePairPaths].
  const PackagePairPaths({
    required this.rootOrPackagesDir,
    required this.corePackagePath,
    required this.flutterPackagePath,
    this.version,
  });

  /// Canonical directory from which the pair was resolved.
  final String rootOrPackagesDir;

  /// Absolute path to `markdown_engine`.
  final String corePackagePath;

  /// Absolute path to `markdown_engine_flutter`.
  final String flutterPackagePath;

  /// Parsed `version:` field from `markdown_engine/pubspec.yaml`, if present.
  final String? version;
}

/// Temporary sibling directories staged for reference (`v0.2.1`) and candidate
/// builds of the identical `0.2.1`-subset workload source.
final class StagedComparisonWorkspaces {
  /// Creates a [StagedComparisonWorkspaces].
  const StagedComparisonWorkspaces({
    required this.tempRoot,
    required this.referenceDir,
    required this.candidateDir,
    required this.referencePaths,
    required this.candidatePaths,
  });

  /// Enclosing temporary root directory.
  final Directory tempRoot;

  /// Generated standalone package directory wired to [referencePaths].
  final Directory referenceDir;

  /// Generated standalone package directory wired to [candidatePaths].
  final Directory candidateDir;

  /// Resolved reference (`0.2.1`) package pair paths.
  final PackagePairPaths referencePaths;

  /// Resolved candidate package pair paths.
  final PackagePairPaths candidatePaths;
}

/// Result of running the `0.2.1` API-subset build/analysis guard on a staged
/// workload package.
final class ApiSubsetCheckResult {
  /// Creates an [ApiSubsetCheckResult].
  const ApiSubsetCheckResult({
    required this.passed,
    required this.exitCode,
    required this.stdout,
    required this.stderr,
  });

  /// Whether all workload sources analyzed (and compiled, when requested)
  /// cleanly against `0.2.1` with zero errors, warnings, or infos.
  final bool passed;

  /// Subprocess exit code (`0` on success).
  final int exitCode;

  /// Captured standard output.
  final String stdout;

  /// Captured standard error.
  final String stderr;

  /// Combined diagnostic output from `stdout` and `stderr`.
  String get combinedOutput => '$stdout\n$stderr'.trim();
}

/// Canonical package name shared by `tool/release_compare/` and its generated
/// reference/candidate temporary workspaces so `package:` imports match
/// byte-for-byte without source rewriting.
const String releaseComparePackageName = 'markdown_engine_release_compare';

/// Resolves a `markdown_engine` + `markdown_engine_flutter` directory pair from
/// either a repository root (`<dir>/packages/...`) or a `packages/` directory
/// (`<dir>/markdown_engine`, `<dir>/markdown_engine_flutter`).
PackagePairPaths resolvePackagePairPaths(
  String rawPath, {
  required String roleLabel,
}) {
  final Directory base = Directory(rawPath).absolute;
  if (!base.existsSync()) {
    throw ArgumentError('Missing $roleLabel directory: ${base.path}');
  }

  final String normalizedBase = _normalizePath(base.path);
  final List<String> prefixes = <String>[
    '$normalizedBase/packages',
    normalizedBase,
  ];

  for (final String prefix in prefixes) {
    final Directory coreDir = Directory('$prefix/markdown_engine');
    final Directory flutterDir = Directory('$prefix/markdown_engine_flutter');
    final File corePubspec = File('${coreDir.path}/pubspec.yaml');
    final File flutterPubspec = File('${flutterDir.path}/pubspec.yaml');
    if (corePubspec.existsSync() && flutterPubspec.existsSync()) {
      return PackagePairPaths(
        rootOrPackagesDir: normalizedBase,
        corePackagePath: _canonicalDirPath(coreDir),
        flutterPackagePath: _canonicalDirPath(flutterDir),
        version: _readPubspecVersion(corePubspec),
      );
    }
  }

  throw ArgumentError(
    'Could not locate markdown_engine and markdown_engine_flutter under '
    '$roleLabel path "$normalizedBase".',
  );
}

/// Validates that [reference] is the pinned `v0.2.1` reference checkout: its
/// `markdown_engine` version is [requiredReferenceVersion], and its public
/// library exports no post-`0.2.1` symbol. Throws an [ArgumentError] naming
/// the checkout otherwise.
void validateReferencePackagePair(
  PackagePairPaths reference, {
  String requiredReferenceVersion = expectedReferenceVersion,
}) {
  if (reference.version != requiredReferenceVersion) {
    throw ArgumentError(
      'Reference checkout at "${reference.rootOrPackagesDir}" must have '
      'version $requiredReferenceVersion '
      '(found "${reference.version ?? 'unknown'}").',
    );
  }

  final File coreEntrypoint = File(
    '${reference.corePackagePath}/lib/markdown_engine.dart',
  );
  if (coreEntrypoint.existsSync()) {
    final String exportsSource = coreEntrypoint.readAsStringSync();
    const List<String> postZeroTwoOneExports = <String>[
      'reconcileBlockIds',
      'isRemoteImageAddress',
    ];
    for (final String symbol in postZeroTwoOneExports) {
      if (exportsSource.contains(symbol)) {
        throw ArgumentError(
          'Reference checkout at "${reference.rootOrPackagesDir}" exports '
          'post-$requiredReferenceVersion symbol "$symbol" '
          '(expected published v$requiredReferenceVersion checkout).',
        );
      }
    }
  }
}

/// Validates that [referencePaths] is the pinned `v0.2.1` reference checkout
/// ([validateReferencePackagePair]) and that [candidatePaths] does not point
/// at the reference checkout unless [selfCheck] is `true`.
void validateComparisonPackagePairs({
  required PackagePairPaths referencePaths,
  required PackagePairPaths candidatePaths,
  required bool selfCheck,
  String requiredReferenceVersion = expectedReferenceVersion,
}) {
  validateReferencePackagePair(
    referencePaths,
    requiredReferenceVersion: requiredReferenceVersion,
  );

  if (!selfCheck) {
    final String refCore = _canonicalDirPath(
      Directory(referencePaths.corePackagePath),
    );
    final String candCore = _canonicalDirPath(
      Directory(candidatePaths.corePackagePath),
    );
    final String refFlutter = _canonicalDirPath(
      Directory(referencePaths.flutterPackagePath),
    );
    final String candFlutter = _canonicalDirPath(
      Directory(candidatePaths.flutterPackagePath),
    );
    if (refCore == candCore || refFlutter == candFlutter) {
      throw ArgumentError(
        'Reference and candidate resolve to the same package directory '
        '("$refCore"). Pass --self-check to compare v$requiredReferenceVersion '
        'against itself.',
      );
    }
  }
}

/// Auto-discovers the read-only `v0.2.1` reference checkout relative to
/// [repoRoot] (checking `MARKDOWN_ENGINE_REF_PATH`, `<repoRoot>/.worktrees/ref-v0.2.1`,
/// and `<repoRoot>/../ref-v0.2.1`).
String resolveDefaultReferenceDir(
  String repoRoot, {
  String? invocationCwd,
  Map<String, String>? environment,
}) {
  final Map<String, String> env = environment ?? Platform.environment;
  final String? envOverride = env['MARKDOWN_ENGINE_REF_PATH'];
  if (envOverride != null && envOverride.trim().isNotEmpty) {
    final String trimmed = envOverride.trim();
    final Directory explicitDir =
        File(trimmed).isAbsolute || invocationCwd == null
        ? Directory(trimmed)
        : Directory('$invocationCwd/$trimmed');
    if (!explicitDir.existsSync()) {
      throw ArgumentError(
        'MARKDOWN_ENGINE_REF_PATH does not exist: ${explicitDir.absolute.path}',
      );
    }
    return _canonicalDirPath(explicitDir);
  }

  final String normalizedRepo = _normalizePath(
    Directory(repoRoot).absolute.path,
  );
  final List<String> candidates = <String>[
    '$normalizedRepo/.worktrees/ref-v0.2.1',
    '$normalizedRepo/../ref-v0.2.1',
  ];

  for (final String candidate in candidates) {
    final Directory dir = Directory(candidate);
    if (!dir.existsSync()) {
      continue;
    }
    final File corePubspec = File(
      '${dir.path}/packages/markdown_engine/pubspec.yaml',
    );
    final File flutterPubspec = File(
      '${dir.path}/packages/markdown_engine_flutter/pubspec.yaml',
    );
    if (corePubspec.existsSync() && flutterPubspec.existsSync()) {
      return _canonicalDirPath(dir);
    }
  }

  throw StateError(
    'Unable to locate v0.2.1 reference checkout from $normalizedRepo '
    '(checked .worktrees/ref-v0.2.1 and ../ref-v0.2.1). '
    'Pass --reference <path> or set MARKDOWN_ENGINE_REF_PATH.',
  );
}

/// Generates a standalone `publish_to: none` `pubspec.yaml` binding both
/// `dependencies` and `dependency_overrides` for `markdown_engine` and
/// `markdown_engine_flutter` to [corePackagePath] and [flutterPackagePath].
String generateComparisonPubspec({
  required String corePackagePath,
  required String flutterPackagePath,
  String packageName = releaseComparePackageName,
}) {
  final String quotedCore = _yamlSingleQuote(corePackagePath);
  final String quotedFlutter = _yamlSingleQuote(flutterPackagePath);

  final StringBuffer out = StringBuffer()
    ..writeln('name: $packageName')
    ..writeln(
      'description: Generated release comparison target for $packageName.',
    )
    ..writeln('publish_to: none')
    ..writeln()
    ..writeln('environment:')
    ..writeln('  sdk: ^3.13.0')
    ..writeln('  flutter: ">=3.47.0"')
    ..writeln()
    ..writeln('dependencies:')
    ..writeln('  flutter:')
    ..writeln('    sdk: flutter')
    ..writeln('  flutter_test:')
    ..writeln('    sdk: flutter')
    ..writeln('  markdown_engine:')
    ..writeln('    path: $quotedCore')
    ..writeln('  markdown_engine_flutter:')
    ..writeln('    path: $quotedFlutter')
    ..writeln()
    ..writeln('dev_dependencies:')
    ..writeln('  lints: ^6.0.0')
    ..writeln()
    ..writeln('dependency_overrides:')
    ..writeln('  markdown_engine:')
    ..writeln('    path: $quotedCore')
    ..writeln('  markdown_engine_flutter:')
    ..writeln('    path: $quotedFlutter');
  return out.toString();
}

/// Stages two standalone sibling packages (`<tempRoot>/reference` and
/// `<tempRoot>/candidate`) containing identical workload sources from
/// [templatePackageDir] and distinct path-dependency `pubspec.yaml` files.
StagedComparisonWorkspaces stageComparisonWorkspaces({
  required Directory tempRoot,
  required String templatePackageDir,
  required PackagePairPaths referencePaths,
  required PackagePairPaths candidatePaths,
}) {
  final Directory refDir = Directory('${tempRoot.path}/reference');
  refDir.createSync(recursive: true);
  final Directory candDir = Directory('${tempRoot.path}/candidate');
  candDir.createSync(recursive: true);

  stageSingleComparisonPackage(
    targetDir: refDir,
    templatePackageDir: templatePackageDir,
    packagePaths: referencePaths,
  );
  stageSingleComparisonPackage(
    targetDir: candDir,
    templatePackageDir: templatePackageDir,
    packagePaths: candidatePaths,
  );

  return StagedComparisonWorkspaces(
    tempRoot: tempRoot,
    referenceDir: refDir,
    candidateDir: candDir,
    referencePaths: referencePaths,
    candidatePaths: candidatePaths,
  );
}

/// The harness files every staged package carries, relative to the harness
/// package: the workload sources each side compiles against its own
/// packages, so they use only the `0.2.1` API.
const List<String> stagedWorkloadFiles = <String>[
  'analysis_options.yaml',
  'lib/benchmark_workloads.dart',
  'lib/core_workloads.dart',
  'lib/counted_workloads.dart',
  'lib/flutter_workloads.dart',
  'bin/core_worker.dart',
];

/// Populates [targetDir] with a generated `pubspec.yaml`, `analysis_options.yaml`,
/// shared `0.2.1`-API workload libraries, `bin/core_worker.dart`, and
/// `test/flutter_bench_test.dart`.
void stageSingleComparisonPackage({
  required Directory targetDir,
  required String templatePackageDir,
  required PackagePairPaths packagePaths,
}) {
  targetDir.createSync(recursive: true);
  final File pubspecOut = File('${targetDir.path}/pubspec.yaml');
  pubspecOut.writeAsStringSync(
    generateComparisonPubspec(
      corePackagePath: packagePaths.corePackagePath,
      flutterPackagePath: packagePaths.flutterPackagePath,
    ),
  );

  for (final String relativePath in stagedWorkloadFiles) {
    final File src = File('$templatePackageDir/$relativePath');
    if (!src.existsSync()) {
      throw StateError('Missing template workload file: ${src.path}');
    }
    final File dst = File('${targetDir.path}/$relativePath');
    dst.parent.createSync(recursive: true);
    dst.writeAsStringSync(src.readAsStringSync());
  }

  final File flutterTestEntry = File(
    '${targetDir.path}/test/flutter_bench_test.dart',
  );
  flutterTestEntry.parent.createSync(recursive: true);
  flutterTestEntry.writeAsStringSync(
    "import 'package:$releaseComparePackageName/flutter_workloads.dart';\n\n"
    'void main() {\n'
    '  runFlutterWorkloadsBenchMain();\n'
    '}\n',
  );
}

/// Resolves Pub dependencies inside [workingDirectory], trying `--offline`
/// first for warm-cache speed and falling back to online `flutter pub get`.
Future<ProcessResult> runFlutterPubGet(String workingDirectory) async {
  const List<String> offlineArgs = <String>['pub', 'get', '--offline'];
  final ProcessResult offline = await Process.run(
    'flutter',
    offlineArgs,
    workingDirectory: workingDirectory,
  );
  if (offline.exitCode == 0) {
    return offline;
  }
  const List<String> onlineArgs = <String>['pub', 'get'];
  return Process.run('flutter', onlineArgs, workingDirectory: workingDirectory);
}

/// Verifies that every workload file (`lib/core_workloads.dart`,
/// `lib/flutter_workloads.dart`, `bin/core_worker.dart`, and
/// `test/flutter_bench_test.dart`) in [stagedReferenceDir] compiles/analyzes
/// cleanly against the `0.2.1` public API.
///
/// When [compileCoreAot] is `true`, also runs `dart compile exe` on
/// `bin/core_worker.dart` to confirm AOT linkability against `0.2.1`. When
/// [errorsOnly] is `true`, only analyzer errors fail the check (warnings and
/// infos do not stop a build).
Future<ApiSubsetCheckResult> verifyApiSubsetInStagedPackage(
  String stagedReferenceDir, {
  bool compileCoreAot = false,
  bool errorsOnly = false,
}) async {
  final List<String> analyzeArgs = <String>[
    '--suppress-analytics',
    'analyze',
    if (errorsOnly) '--no-fatal-warnings' else '--fatal-infos',
  ];
  final ProcessResult analyzeRes = await Process.run(
    'dart',
    analyzeArgs,
    workingDirectory: stagedReferenceDir,
  );
  if (analyzeRes.exitCode != 0) {
    return ApiSubsetCheckResult(
      passed: false,
      exitCode: analyzeRes.exitCode,
      stdout: analyzeRes.stdout as String,
      stderr: analyzeRes.stderr as String,
    );
  }

  if (compileCoreAot) {
    final String outExe = '$stagedReferenceDir/api_guard_probe.exe';
    try {
      final List<String> compileArgs = <String>[
        '--suppress-analytics',
        'compile',
        'exe',
        'bin/core_worker.dart',
        '-o',
        outExe,
      ];
      final ProcessResult compileRes = await Process.run(
        'dart',
        compileArgs,
        workingDirectory: stagedReferenceDir,
      );
      if (compileRes.exitCode != 0) {
        return ApiSubsetCheckResult(
          passed: false,
          exitCode: compileRes.exitCode,
          stdout: compileRes.stdout as String,
          stderr: compileRes.stderr as String,
        );
      }
    } finally {
      final File exeFile = File(outExe);
      if (exeFile.existsSync()) {
        exeFile.deleteSync();
      }
    }
  }

  return ApiSubsetCheckResult(
    passed: true,
    exitCode: 0,
    stdout: analyzeRes.stdout as String,
    stderr: analyzeRes.stderr as String,
  );
}

/// Test name [loadFlutterBenchEntry] asks `flutter test` for; no test has it.
const String flutterLoadOnlyTestName =
    'release_compare load check: no test has this name';

/// Exit code `flutter test` returns when the entry loaded and no test matched.
const int flutterTestNoTestsRanExitCode = 79;

/// Whether a `flutter test` run filtered to [flutterLoadOnlyTestName] loaded
/// its entry: it exited [flutterTestNoTestsRanExitCode] and said "No tests
/// match" on [stdout] or [stderr]. Any other exit code (a compilation
/// failure's `1`, or `0` when a test ran) is not a load, and neither is an
/// exit [flutterTestNoTestsRanExitCode] that does not say the filter matched
/// nothing.
bool flutterLoadSucceeded({
  required int exitCode,
  required String stdout,
  required String stderr,
}) =>
    exitCode == flutterTestNoTestsRanExitCode &&
    '$stdout\n$stderr'.contains('No tests match');

/// Compiles and loads the staged `test/flutter_bench_test.dart` in
/// `flutter_tester` the way the Flutter suite does, without running a
/// workload: the test name filter matches no test, so a load that compiles
/// exits [flutterTestNoTestsRanExitCode] with "No tests match"
/// ([flutterLoadSucceeded]), and a compilation failure exits `1` with the
/// compiler's errors.
Future<ApiSubsetCheckResult> loadFlutterBenchEntry(String stagedDir) async {
  final ProcessResult res = await Process.run('flutter', const <String>[
    'test',
    '--no-pub',
    'test/flutter_bench_test.dart',
    '--plain-name',
    flutterLoadOnlyTestName,
  ], workingDirectory: stagedDir);
  final String out = res.stdout as String;
  final String err = res.stderr as String;
  final bool loaded = flutterLoadSucceeded(
    exitCode: res.exitCode,
    stdout: out,
    stderr: err,
  );
  return ApiSubsetCheckResult(
    passed: loaded,
    exitCode: loaded ? 0 : (res.exitCode == 0 ? 1 : res.exitCode),
    stdout: out,
    stderr: err,
  );
}

String? _readPubspecVersion(File pubspec) {
  final RegExp pattern = RegExp(
    r'^version:\s*([0-9]+\.[0-9]+\.[0-9]+(?:-[0-9A-Za-z.-]+)?(?:\+[0-9A-Za-z.-]+)?)\s*(?:#.*)?$',
  );
  for (final String line in pubspec.readAsLinesSync()) {
    final RegExpMatch? match = pattern.firstMatch(line);
    if (match != null) {
      return match.group(1);
    }
  }
  return null;
}

String _yamlSingleQuote(String value) {
  final String escaped = value.replaceAll("'", "''");
  return "'$escaped'";
}

String _canonicalDirPath(Directory dir) {
  if (dir.existsSync()) {
    return _normalizePath(dir.resolveSymbolicLinksSync());
  }
  return _normalizePath(dir.absolute.path);
}

String _normalizePath(String path) {
  String working = path.replaceAll(r'\', '/');
  while (working.length > 1 && working.endsWith('/')) {
    working = working.substring(0, working.length - 1);
  }
  return working;
}
