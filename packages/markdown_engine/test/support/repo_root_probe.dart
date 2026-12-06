// Prints, as JSON, the paths the repo-root helpers resolve to and the
// length of the GitHub corpus manifest they read, so a test can run it from
// another working directory and compare.
import 'dart:convert';
import 'dart:io';

import 'repo_root.dart';

void main() {
  stdout.write(
    jsonEncode(<String, Object>{
      'repoRoot': repoRoot,
      'packageRoot': packageRoot,
      'manifestLength': readCorpusFile('github/manifest.json').length,
    }),
  );
}
