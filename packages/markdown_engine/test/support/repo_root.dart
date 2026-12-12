// The repository root and the files under it that this package's tests read.
//
// The root comes from where `package:markdown_engine` resolves, so a test
// reads the same file whichever directory `dart test` starts in.
import 'dart:io';
import 'dart:isolate';

/// Absolute path of this package's root directory, without a trailing
/// separator.
final String packageRoot = _directoryPath(
  _resolvedLibrary().resolve('../'),
  marker: 'pubspec.yaml',
);

/// Absolute path of the repository root, without a trailing separator.
final String repoRoot = _directoryPath(
  _resolvedLibrary().resolve('../../../'),
  marker: 'corpus/github/manifest.json',
);

/// Absolute path of the repository's `corpus/` directory.
final String corpusRoot = repoPath('corpus');

/// Absolute path of [relative] under the repository root.
String repoPath(String relative) => '$repoRoot/$relative';

/// Absolute path of [relative] under `corpus/`.
String corpusPath(String relative) => '$corpusRoot/$relative';

/// Absolute path of [relative] under this package's root.
String packagePath(String relative) => '$packageRoot/$relative';

/// The path of [entity], which lies under the repository root, relative to
/// that root and with `/` as its separator on every platform.
String repoRelativePath(FileSystemEntity entity) => entity.path
    .substring(repoRoot.length + 1)
    .replaceAll(Platform.pathSeparator, '/');

/// The text of the file at [relative] under the repository root.
String readRepoFile(String relative) =>
    File(repoPath(relative)).readAsStringSync();

/// The text of the file at [relative] under `corpus/`.
String readCorpusFile(String relative) =>
    File(corpusPath(relative)).readAsStringSync();

Uri _resolvedLibrary() {
  final Uri? library = Isolate.resolvePackageUriSync(
    Uri.parse('package:markdown_engine/markdown_engine.dart'),
  );
  if (library == null || library.scheme != 'file') {
    throw StateError(
      'package:markdown_engine resolves to $library, not a file on disk.',
    );
  }
  return library;
}

String _directoryPath(Uri directory, {required String marker}) {
  String path = directory.toFilePath();
  while (path.length > 1 &&
      (path.endsWith('/') || path.endsWith(Platform.pathSeparator))) {
    path = path.substring(0, path.length - 1);
  }
  if (!File('$path/$marker').existsSync()) {
    throw StateError('$path holds no $marker.');
  }
  return path;
}
