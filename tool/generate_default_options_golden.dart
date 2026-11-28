import 'dart:io';

import 'src/cli_args.dart';
import 'src/default_options_golden.dart';

/// Generates `tool/default_options_golden_0.2.1.json` by rendering every
/// Markdown fixture across `corpus/` under `const MarkdownOptions()` on the
/// `0.2.1` (`origin/main` `3ab36c9`) engine code.
void main(List<String> args) {
  if (args.contains('--help') || args.contains('-h')) {
    stdout.writeln(
      'Usage: dart run tool/generate_default_options_golden.dart '
      '[--workspace-root=<dir>] [--output=<path>]',
    );
    return;
  }
  final String workspaceRoot = parseStringFlag(args, 'workspace-root') ?? '.';
  final String output =
      parseStringFlag(args, 'output') ?? defaultOptionsGoldenPath;
  writeDefaultOptionsGoldenFile(
    workspaceRoot: workspaceRoot,
    goldenPath: output,
  );
  stdout.writeln('Wrote $output.');
}
