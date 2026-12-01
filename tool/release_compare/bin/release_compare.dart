import 'dart:io';

import 'package:markdown_engine_release_compare/release_compare.dart';

Future<void> main(List<String> args) async {
  exitCode = await runReleaseCompareCli(args);
}
