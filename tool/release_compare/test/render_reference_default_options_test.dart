import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_release_compare/release_compare.dart';

import '../bin/render_reference_default_options.dart' hide main;

void main() {
  final String harnessDir = _locateHarnessDir();
  final String repoRoot = Directory(harnessDir).parent.parent.path;
  final String? referenceSkip = _referenceSkipReason(repoRoot);

  group('validateReferencePackagePair', () {
    test('refuses the current checkout by its version and by its post-0.2.1 exports '
        '(Mutation: drop the version check or the export check from validateReferencePackagePair)', () {
      // Mutation: drop the version check or the export check from
      // validateReferencePackagePair.
      final PackagePairPaths current = resolvePackagePairPaths(
        '$repoRoot/packages',
        roleLabel: 'candidate',
      );
      expect(current.version, isNot('0.2.1'));
      expect(
        () => validateReferencePackagePair(current),
        throwsA(
          isA<ArgumentError>().having(
            (ArgumentError e) => '${e.message}',
            'message',
            contains('must have version 0.2.1'),
          ),
        ),
      );
      final PackagePairPaths currentAsVersion021 = PackagePairPaths(
        rootOrPackagesDir: current.rootOrPackagesDir,
        corePackagePath: current.corePackagePath,
        flutterPackagePath: current.flutterPackagePath,
        version: '0.2.1',
      );
      expect(
        () => validateReferencePackagePair(currentAsVersion021),
        throwsA(
          isA<ArgumentError>().having(
            (ArgumentError e) => '${e.message}',
            'message',
            contains('exports post-0.2.1 symbol'),
          ),
        ),
      );
    });

    test(
      'validateComparisonPackagePairs applies the reference rule '
      '(Mutation: drop the delegation from validateComparisonPackagePairs)',
      () {
        // Mutation: drop the delegation from validateComparisonPackagePairs,
        // and the comparison harness accepts the current checkout as its
        // reference.
        final PackagePairPaths current = resolvePackagePairPaths(
          '$repoRoot/packages',
          roleLabel: 'candidate',
        );
        expect(
          () => validateComparisonPackagePairs(
            referencePaths: current,
            candidatePaths: current,
            selfCheck: true,
          ),
          throwsA(
            isA<ArgumentError>().having(
              (ArgumentError e) => '${e.message}',
              'message',
              contains('must have version 0.2.1'),
            ),
          ),
        );
        final PackagePairPaths currentAsVersion021 = PackagePairPaths(
          rootOrPackagesDir: current.rootOrPackagesDir,
          corePackagePath: current.corePackagePath,
          flutterPackagePath: current.flutterPackagePath,
          version: '0.2.1',
        );
        expect(
          () => validateComparisonPackagePairs(
            referencePaths: currentAsVersion021,
            candidatePaths: currentAsVersion021,
            selfCheck: true,
          ),
          throwsA(
            isA<ArgumentError>().having(
              (ArgumentError e) => '${e.message}',
              'message',
              contains('exports post-0.2.1 symbol'),
            ),
          ),
        );
      },
    );

    test(
      'validateComparisonPackagePairs accepts the reference against the '
      'current checkout, and refuses it against itself without selfCheck',
      () {
        final PackagePairPaths reference = resolvePackagePairPaths(
          resolveDefaultReferenceDir(repoRoot),
          roleLabel: 'reference (v0.2.1)',
        );
        final PackagePairPaths current = resolvePackagePairPaths(
          '$repoRoot/packages',
          roleLabel: 'candidate',
        );
        validateComparisonPackagePairs(
          referencePaths: reference,
          candidatePaths: current,
          selfCheck: false,
        );
        validateComparisonPackagePairs(
          referencePaths: reference,
          candidatePaths: reference,
          selfCheck: true,
        );
        expect(
          () => validateComparisonPackagePairs(
            referencePaths: reference,
            candidatePaths: reference,
            selfCheck: false,
          ),
          throwsA(
            isA<ArgumentError>().having(
              (ArgumentError e) => '${e.message}',
              'message',
              contains('resolve to the same package directory'),
            ),
          ),
        );
      },
      skip: referenceSkip,
    );

    test('accepts the v0.2.1 reference checkout', () {
      final PackagePairPaths reference = resolvePackagePairPaths(
        resolveDefaultReferenceDir(repoRoot),
        roleLabel: 'reference (v0.2.1)',
      );
      validateReferencePackagePair(reference);
      expect(reference.version, '0.2.1');
    }, skip: referenceSkip);
  });

  group('the reference renderer', () {
    test(
      'resolves and validates the v0.2.1 checkout, and refuses the current one '
      '(Mutation: point the renderer resolution at the current checkout)',
      () {
        // Mutation: point the renderer resolution at the current checkout,
        // and the version and export checks refuse it.
        final PackagePairPaths reference = resolveRenderReference(
          repoRoot: repoRoot,
        );
        expect(reference.version, '0.2.1');
        expect(
          reference.corePackagePath,
          isNot(
            resolvePackagePairPaths(
              '$repoRoot/packages',
              roleLabel: 'candidate',
            ).corePackagePath,
          ),
        );
        expect(
          () => resolveRenderReference(
            repoRoot: repoRoot,
            referencePath: repoRoot,
          ),
          throwsA(isA<ArgumentError>()),
        );
      },
      skip: referenceSkip,
    );

    test('takes a relative --reference against the invocation directory '
        '(Mutation: resolve a relative --reference against the process directory)', () {
      // Mutation: resolve a relative --reference against the process
      // directory, and the checkout's name alone names no directory there.
      final Directory referenceDir = Directory(
        resolveDefaultReferenceDir(repoRoot),
      ).absolute;
      final String name = referenceDir.uri.pathSegments
          .where((String segment) => segment.isNotEmpty)
          .last;
      expect(
        Directory('${Directory.current.path}/$name').existsSync(),
        isFalse,
      );
      final PackagePairPaths reference = resolveRenderReference(
        repoRoot: repoRoot,
        referencePath: name,
        invocationCwd: referenceDir.parent.path,
      );
      expect(reference.version, '0.2.1');
      expect(
        reference.corePackagePath,
        resolvePackagePairPaths(
          referenceDir.path,
          roleLabel: 'reference (v0.2.1)',
        ).corePackagePath,
      );
    }, skip: referenceSkip);

    test('the commit check refuses any HEAD other than the full release commit '
        '(Mutation: compare only the first seven characters)', () {
      // Mutation: compare only the first seven characters, and a HEAD that
      // shares them with the release commit passes.
      const String release = '3ab36c9e372340ef56d8ff76daa57993f4a82bd7';
      const String samePrefix = '3ab36c90000000000000000000000000000000ff';
      checkReferenceCommit(referenceHead: release, releaseCommit: release);
      checkReferenceCommit(
        referenceHead: '$release\n',
        releaseCommit: '$release\n',
      );
      expect(
        () => checkReferenceCommit(
          referenceHead: samePrefix,
          releaseCommit: release,
        ),
        throwsA(
          isA<StateError>().having(
            (StateError e) => e.message,
            'message',
            'The reference checkout is at $samePrefix, not at '
                '$referenceReleaseTag ($release).',
          ),
        ),
      );
      expect(
        () => checkReferenceCommit(referenceHead: '', releaseCommit: ''),
        throwsA(isA<StateError>()),
      );
    });

    test('reads the reference HEAD and the release tag through git, and refuses the current checkout', () async {
      final String referenceDir = resolveDefaultReferenceDir(repoRoot);
      final String commit = await readReferenceCommit(
        referenceDir: referenceDir,
        repoRoot: repoRoot,
      );
      expect(commit, matches(RegExp(r'^[0-9a-f]{40}$')));
      await expectLater(
        readReferenceCommit(referenceDir: repoRoot, repoRoot: repoRoot),
        throwsA(isA<StateError>()),
      );
    }, skip: referenceSkip);

    test('the staged pubspec names only markdown_engine, by path, and no Flutter dependency '
        '(Mutation: stage the harness pubspec with markdown_engine_flutter or flutter)', () {
      // Mutation: stage the harness pubspec with markdown_engine_flutter or
      // flutter, and the dependency list holds more than markdown_engine.
      final String pubspec = generateReferenceRenderPubspec(
        corePackagePath: "/refs/it's/packages/markdown_engine",
      );
      expect(pubspec, isNot(contains('flutter')));
      expect(pubspec, isNot(contains('dependency_overrides')));
      expect(pubspec, contains('publish_to: none'));
      final List<String> lines = const LineSplitter().convert(pubspec);
      final int start = lines.indexOf('dependencies:');
      expect(start, isNonNegative);
      final List<String> dependencyLines = lines
          .skip(start + 1)
          .takeWhile((String line) => line.startsWith(' '))
          .toList();
      expect(dependencyLines, <String>[
        '  markdown_engine:',
        "    path: '/refs/it''s/packages/markdown_engine'",
      ]);
      final List<String> topLevel = lines
          .where((String line) => !line.startsWith(' '))
          .toList();
      expect(topLevel[1], startsWith('description: '));
      expect(
        <String>[topLevel.first, ...topLevel.skip(2)],
        <String>[
          'name: $referenceRenderPackageName',
          'publish_to: none',
          '',
          'environment:',
          '',
          'dependencies:',
        ],
      );
    });

    test('the template imports only the public library and dart: libraries '
        '(Mutation: add an import of tool/src to the template)', () {
      // Mutation: add an import of tool/src to the template, and its
      // import lines name a library the v0.2.1 package cannot resolve.
      final File template = File('$harnessDir/$referenceRenderTemplatePath');
      expect(template.existsSync(), isTrue, reason: template.path);
      final List<String> imports = template
          .readAsLinesSync()
          .where((String line) => line.trimLeft().startsWith('import '))
          .toList();
      expect(imports, isNotEmpty);
      for (final String line in imports) {
        expect(
          line,
          anyOf(
            "import 'package:markdown_engine/markdown_engine.dart';",
            matches(RegExp(r"^import 'dart:[a-z_]+';$")),
          ),
        );
      }
      expect(
        template.readAsStringSync(),
        contains('options: const MarkdownOptions()'),
      );
    });

    test('stages the pubspec and the template as bin/render.dart, and runs pub get then the template', () {
      final Directory temp = Directory.systemTemp.createTempSync(
        'reference_render_stage_',
      );
      addTearDown(() => temp.deleteSync(recursive: true));
      final PackagePairPaths reference = PackagePairPaths(
        rootOrPackagesDir: '/refs',
        corePackagePath: '/refs/packages/markdown_engine',
        flutterPackagePath: '/refs/packages/markdown_engine_flutter',
        version: '0.2.1',
      );
      final Directory staged = Directory('${temp.path}/stage');
      stageReferenceRenderPackage(
        targetDir: staged,
        templatePath: '$harnessDir/$referenceRenderTemplatePath',
        reference: reference,
      );
      expect(
        File('${staged.path}/pubspec.yaml').readAsStringSync(),
        generateReferenceRenderPubspec(
          corePackagePath: reference.corePackagePath,
        ),
      );
      expect(
        File('${staged.path}/bin/render.dart').readAsStringSync(),
        File('$harnessDir/$referenceRenderTemplatePath').readAsStringSync(),
      );
      expect(referenceRenderOfflinePubGetArgs, <String>[
        'pub',
        'get',
        '--offline',
      ]);
      expect(referenceRenderOnlinePubGetArgs, <String>['pub', 'get']);
      expect(
        referenceRenderRunArgs(
          input: '/in.json',
          output: '/out.json',
          referenceCommit: 'abc',
        ),
        <String>['run', 'bin/render.dart', '/in.json', '/out.json', 'abc'],
      );
    });

    test(
      'renders keys and check keys with the v0.2.1 checkout under MarkdownOptions()',
      () async {
        final Directory temp = Directory.systemTemp.createTempSync(
          'reference_render_run_',
        );
        addTearDown(() => temp.deleteSync(recursive: true));
        final File input = File('${temp.path}/missing.json');
        input.writeAsStringSync(
          jsonEncode(<String, Object?>{
            'keys': <String, Object?>{'corpus/a.md': '# A\n\n~~gone~~ :smile:'},
            'check': <String, Object?>{'corpus/b.md': 'x^2^'},
          }),
        );
        final String outputPath = '${temp.path}/rendered.json';
        final int code = await runRenderReferenceDefaultOptions(<String>[
          '--input=${input.path}',
          '--output=$outputPath',
        ], repoRoot: repoRoot);
        expect(code, 0);
        final Map<String, Object?> rendered = jsonDecode(
          File(outputPath).readAsStringSync(),
        ) as Map<String, Object?>;
        expect(rendered.keys, <String>['keys', 'check', 'referenceCommit']);
        expect(rendered['referenceCommit'], matches(RegExp(r'^[0-9a-f]{40}$')));
        expect(
          (rendered['keys']! as Map<String, Object?>)['corpus/a.md'],
          contains('<del>gone</del>'),
        );
        expect(
          (rendered['check']! as Map<String, Object?>)['corpus/b.md'],
          contains('<sup>2</sup>'),
        );
      },
      skip: referenceSkip,
      timeout: const Timeout(Duration(minutes: 3)),
    );
  });
}

/// Why the tests that read the v0.2.1 checkout skip, or `null` when it is
/// present.
String? _referenceSkipReason(String repoRoot) {
  try {
    resolveDefaultReferenceDir(repoRoot);
    return null;
  } on Object catch (error) {
    return 'the v0.2.1 reference checkout is absent '
        '(git worktree add --detach .worktrees/ref-v0.2.1 v0.2.1): $error';
  }
}

String _locateHarnessDir() {
  final String cwd = Directory.current.absolute.path;
  if (File('$cwd/lib/core_workloads.dart').existsSync() &&
      File('$cwd/pubspec.yaml').existsSync()) {
    return cwd;
  }
  final String nested = '$cwd/tool/release_compare';
  if (File('$nested/lib/core_workloads.dart').existsSync()) {
    return nested;
  }
  throw StateError('Unable to locate tool/release_compare from $cwd.');
}
