import 'dart:convert';
import 'dart:io';

import 'package:markdown_engine_release_compare/workspace_builder.dart';

/// The template script, relative to the harness package, staged as
/// `bin/render.dart`.
const String referenceRenderTemplatePath =
    'templates/render_default_options.dart';

/// Package name of the staged renderer package.
const String referenceRenderPackageName =
    'markdown_engine_reference_default_options';

/// The release tag whose commit the reference checkout must be at.
const String referenceReleaseTag = 'v$expectedReferenceVersion';

/// `dart` arguments that resolve the staged package from the pub cache.
const List<String> referenceRenderOfflinePubGetArgs = <String>[
  'pub',
  'get',
  '--offline',
];

/// `dart` arguments that resolve the staged package when the offline
/// resolution fails.
const List<String> referenceRenderOnlinePubGetArgs = <String>['pub', 'get'];

/// Usage text for [runRenderReferenceDefaultOptions].
const String renderReferenceDefaultOptionsUsage = '''
Usage (from tool/release_compare): dart run bin/render_reference_default_options.dart --input=<missing.json> --output=<rendered.json> [--reference=<path>]

Renders the collector's file (dart run tool/generate_default_options_golden.dart --collect-missing=<missing.json>, from the repository root) with the v0.2.1 reference checkout under MarkdownOptions(), for dart run tool/generate_default_options_golden.dart --merge=<rendered.json>.

The reference checkout is --reference, else MARKDOWN_ENGINE_REF_PATH, else .worktrees/ref-v0.2.1 or ../ref-v0.2.1 beside the repository root. It must be markdown_engine 0.2.1 without post-0.2.1 exports, and its HEAD must be the repository's v0.2.1 commit.''';

/// `dart` arguments that run the staged template on [input], writing
/// [output] with [referenceCommit] recorded.
List<String> referenceRenderRunArgs({
  required String input,
  required String output,
  required String referenceCommit,
}) => <String>['run', 'bin/render.dart', input, output, referenceCommit];

/// The staged package's `pubspec.yaml`: one dependency, the reference's
/// `markdown_engine` at [corePackagePath], and no Flutter.
String generateReferenceRenderPubspec({required String corePackagePath}) {
  final String quoted = "'${corePackagePath.replaceAll("'", "''")}'";
  return 'name: $referenceRenderPackageName\n'
      'description: Renders corpus inputs with the reference markdown_engine.\n'
      'publish_to: none\n'
      '\n'
      'environment:\n'
      '  sdk: ^3.8.0\n'
      '\n'
      'dependencies:\n'
      '  markdown_engine:\n'
      '    path: $quoted\n';
}

/// Resolves the reference checkout for the renderer: [referencePath] (taken
/// against [invocationCwd] when relative), else [resolveDefaultReferenceDir]
/// from [repoRoot]; then [resolvePackagePairPaths], and
/// [validateReferencePackagePair], which throws for any checkout that is not
/// `v0.2.1`.
PackagePairPaths resolveRenderReference({
  required String repoRoot,
  String? referencePath,
  String? invocationCwd,
  Map<String, String>? environment,
}) {
  final String rawReference = referencePath != null
      ? (File(referencePath).isAbsolute || invocationCwd == null
            ? referencePath
            : '$invocationCwd/$referencePath')
      : resolveDefaultReferenceDir(
          repoRoot,
          invocationCwd: invocationCwd,
          environment: environment,
        );
  final PackagePairPaths reference = resolvePackagePairPaths(
    rawReference,
    roleLabel: 'reference ($referenceReleaseTag)',
  );
  validateReferencePackagePair(reference);
  return reference;
}

/// Throws a [StateError] naming both commits unless [referenceHead], the
/// reference checkout's `HEAD`, is the full commit [releaseCommit] of
/// [referenceReleaseTag]. Surrounding whitespace is ignored; an empty commit
/// never matches.
void checkReferenceCommit({
  required String referenceHead,
  required String releaseCommit,
}) {
  final String head = referenceHead.trim();
  final String release = releaseCommit.trim();
  if (head.isEmpty || head != release) {
    throw StateError(
      'The reference checkout is at $head, not at $referenceReleaseTag '
      '($release).',
    );
  }
}

/// Reads `HEAD` in [referenceDir] and `v0.2.1^{commit}` in [repoRoot] with
/// `git rev-parse`, checks them with [checkReferenceCommit], and returns the
/// commit.
Future<String> readReferenceCommit({
  required String referenceDir,
  required String repoRoot,
}) async {
  Future<String> revParse(String directory, String revision) async {
    final ProcessResult result = await Process.run('git', <String>[
      'rev-parse',
      '--verify',
      revision,
    ], workingDirectory: directory);
    if (result.exitCode != 0) {
      throw StateError(
        'git rev-parse $revision failed in $directory: ${result.stderr}',
      );
    }
    return (result.stdout as String).trim();
  }

  final String head = await revParse(referenceDir, 'HEAD');
  final String release = await revParse(
    repoRoot,
    '$referenceReleaseTag^{commit}',
  );
  checkReferenceCommit(referenceHead: head, releaseCommit: release);
  return release;
}

/// Writes the staged package into [targetDir]: the
/// [generateReferenceRenderPubspec] for [reference], and the template at
/// [templatePath] as `bin/render.dart`.
void stageReferenceRenderPackage({
  required Directory targetDir,
  required String templatePath,
  required PackagePairPaths reference,
}) {
  final File template = File(templatePath);
  if (!template.existsSync()) {
    throw StateError('Missing renderer template: $templatePath');
  }
  File('${targetDir.path}/bin/render.dart')
    ..createSync(recursive: true)
    ..writeAsStringSync(template.readAsStringSync());
  File('${targetDir.path}/pubspec.yaml').writeAsStringSync(
    generateReferenceRenderPubspec(corePackagePath: reference.corePackagePath),
  );
}

/// Renders the collector's file with the `v0.2.1` reference checkout and
/// returns the exit code: `0` on success, `64` on a usage error, `2` when the
/// reference fails validation, and `1` when staging or rendering fails.
///
/// It resolves and validates the reference ([resolveRenderReference],
/// [readReferenceCommit]), stages a package that depends on the reference's
/// `markdown_engine` only ([stageReferenceRenderPackage]), resolves it
/// offline first, runs the template, and checks that the output holds
/// exactly the input's keys and the reference commit. [repoRoot] defaults to
/// the repository that holds this script.
Future<int> runRenderReferenceDefaultOptions(
  List<String> args, {
  String? repoRoot,
  Map<String, String>? environment,
}) async {
  String? input;
  String? output;
  String? reference;
  for (final String arg in args) {
    if (arg == '--help' || arg == '-h') {
      stdout.writeln(renderReferenceDefaultOptionsUsage);
      return 0;
    } else if (arg.startsWith('--input=')) {
      input = arg.substring('--input='.length);
    } else if (arg.startsWith('--output=')) {
      output = arg.substring('--output='.length);
    } else if (arg.startsWith('--reference=')) {
      reference = arg.substring('--reference='.length);
    } else {
      stderr.writeln(
        'ERROR: unknown argument $arg.\n\n$renderReferenceDefaultOptionsUsage',
      );
      return 64;
    }
  }
  if (input == null || output == null) {
    stderr.writeln(
      'ERROR: --input and --output are required.\n\n'
      '$renderReferenceDefaultOptionsUsage',
    );
    return 64;
  }
  final String cwd = Directory.current.absolute.path;
  final String inputPath = File(input).isAbsolute ? input : '$cwd/$input';
  final String outputPath = File(output).isAbsolute ? output : '$cwd/$output';
  final String root = repoRoot ?? _repoRootOfThisScript();

  final PackagePairPaths referencePaths;
  final String referenceCommit;
  try {
    referencePaths = resolveRenderReference(
      repoRoot: root,
      referencePath: reference,
      invocationCwd: cwd,
      environment: environment,
    );
    referenceCommit = await readReferenceCommit(
      referenceDir: referencePaths.rootOrPackagesDir,
      repoRoot: root,
    );
  } on Object catch (error) {
    stderr.writeln('ERROR: $error');
    return 2;
  }

  final Map<String, Object?> inputJson =
      jsonDecode(File(inputPath).readAsStringSync()) as Map<String, Object?>;
  final Directory staged = Directory.systemTemp.createTempSync(
    'markdown_engine_reference_render_',
  );
  try {
    stageReferenceRenderPackage(
      targetDir: staged,
      templatePath: '$root/tool/release_compare/$referenceRenderTemplatePath',
      reference: referencePaths,
    );
    ProcessResult pub = await Process.run(
      'dart',
      referenceRenderOfflinePubGetArgs,
      workingDirectory: staged.path,
    );
    if (pub.exitCode != 0) {
      pub = await Process.run(
        'dart',
        referenceRenderOnlinePubGetArgs,
        workingDirectory: staged.path,
      );
    }
    if (pub.exitCode != 0) {
      stderr.writeln('ERROR: dart pub get failed:\n${pub.stdout}${pub.stderr}');
      return 1;
    }
    final ProcessResult run = await Process.run(
      'dart',
      referenceRenderRunArgs(
        input: inputPath,
        output: outputPath,
        referenceCommit: referenceCommit,
      ),
      workingDirectory: staged.path,
    );
    if (run.exitCode != 0) {
      stderr.writeln('ERROR: the renderer failed:\n${run.stdout}${run.stderr}');
      return 1;
    }
  } finally {
    staged.deleteSync(recursive: true);
  }

  final Map<String, Object?> rendered =
      jsonDecode(File(outputPath).readAsStringSync()) as Map<String, Object?>;
  for (final String field in const <String>['keys', 'check']) {
    final Set<String> expected = (inputJson[field]! as Map<String, Object?>)
        .keys
        .toSet();
    final Set<String> actual = (rendered[field]! as Map<String, Object?>).keys
        .toSet();
    if (expected.length != actual.length || !expected.containsAll(actual)) {
      stderr.writeln(
        'ERROR: the rendered $field differ from the input $field.',
      );
      return 1;
    }
  }
  if (rendered['referenceCommit'] != referenceCommit) {
    stderr.writeln('ERROR: the rendered file records another commit.');
    return 1;
  }
  stdout.writeln(
    'Rendered ${(rendered['keys']! as Map<String, Object?>).length} keys and '
    '${(rendered['check']! as Map<String, Object?>).length} check keys with '
    '$referenceReleaseTag ($referenceCommit) to $outputPath.',
  );
  return 0;
}

/// The repository root: the directory that holds `tool/`, which holds
/// `release_compare/bin/`, which holds this script.
String _repoRootOfThisScript() =>
    File.fromUri(Platform.script).parent.parent.parent.parent.path;

Future<void> main(List<String> args) async {
  exitCode = await runRenderReferenceDefaultOptions(args);
}
