import 'dart:io';

import 'src/cli_args.dart';
import 'src/default_options_golden.dart';

/// Usage text for [main], with the three commands that give new corpus
/// inputs their `0.2.1` entries.
const String generateDefaultOptionsGoldenUsage = '''
Usage: dart run tool/generate_default_options_golden.dart (--collect-missing=<path> | --merge=<path>) [--workspace-root=<dir>] [--golden=<path>]

Adds the 0.2.1 MarkdownOptions() output of new corpus inputs to tool/default_options_golden_0.2.1.json, rendered by the v0.2.1 checkout. Existing entries are never rewritten. Run from the repository root:

  1. Collect the inputs the golden lacks, and five existing keys to check:
     dart run tool/generate_default_options_golden.dart --collect-missing=<missing.json>
  2. Render them with the validated v0.2.1 checkout (from tool/release_compare):
     dart run bin/render_reference_default_options.dart --input=<missing.json> --output=<rendered.json>
  3. Merge the new keys, refusing when a check key renders differently from its committed entry:
     dart run tool/generate_default_options_golden.dart --merge=<rendered.json>

Options:
  --collect-missing=<path>  Writes {"keys": {<key>: <markdown>}, "check": {<key>: <markdown>}} to <path>. Renders nothing.
  --merge=<path>            Merges the renderer's output at <path> into the golden.
  --workspace-root=<dir>    Repository root (default: the current directory).
  --golden=<path>           Golden file (default: tool/default_options_golden_0.2.1.json).''';

/// Gives new corpus inputs their `0.2.1` `const MarkdownOptions()` output in
/// `tool/default_options_golden_0.2.1.json`, rendered by the `v0.2.1`
/// checkout, in three commands, the second run from `tool/release_compare`
/// and the others from the repository root:
///
/// ```sh
/// dart run tool/generate_default_options_golden.dart --collect-missing=<missing.json>
/// dart run bin/render_reference_default_options.dart --input=<missing.json> --output=<rendered.json>
/// dart run tool/generate_default_options_golden.dart --merge=<rendered.json>
/// ```
///
/// The first writes every corpus input the golden lacks, and the first
/// committed key of each of the five corpus sources to check, as Markdown
/// ([writeMissingDefaultOptionsInputs]). The second renders both maps with
/// the validated `v0.2.1` checkout. The third adds the new keys, sets
/// `entryCount` and `generatorEngineRef`, and refuses when a check key
/// renders differently from its committed entry, a rendered key already has
/// one, or the rendered file comes from a commit other than the golden's
/// `generatorEngineRef` ([mergeReferenceDefaultOptionsFile]).
///
/// The tool renders nothing itself: the golden holds what `0.2.1` renders,
/// and the engine this tool runs on is not `0.2.1`.
void main(List<String> args) {
  if (args.contains('--help') || args.contains('-h')) {
    stdout.writeln(generateDefaultOptionsGoldenUsage);
    return;
  }
  final String workspaceRoot = parseStringFlag(args, 'workspace-root') ?? '.';
  final String golden =
      parseStringFlag(args, 'golden') ?? defaultOptionsGoldenPath;
  final String? collectPath = parseStringFlag(args, 'collect-missing');
  final String? mergePath = parseStringFlag(args, 'merge');
  if ((collectPath == null) == (mergePath == null)) {
    stderr.writeln(
      'ERROR: pass exactly one of --collect-missing=<path> and '
      '--merge=<path>.\n\n$generateDefaultOptionsGoldenUsage',
    );
    exitCode = 64;
    return;
  }
  try {
    if (collectPath != null) {
      final ({int missing, int check}) counts =
          writeMissingDefaultOptionsInputs(
            workspaceRoot: workspaceRoot,
            goldenPath: golden,
            outputPath: collectPath,
          );
      stdout.writeln(
        'Wrote ${counts.missing} missing keys and ${counts.check} check keys '
        'to $collectPath.',
      );
    } else {
      final ({int added, int entryCount, String generatorEngineRef}) result =
          mergeReferenceDefaultOptionsFile(
            workspaceRoot: workspaceRoot,
            goldenPath: golden,
            renderedPath: mergePath!,
          );
      stdout.writeln(
        'Added ${result.added} keys to $golden: entryCount '
        '${result.entryCount}, generatorEngineRef '
        '${result.generatorEngineRef}.',
      );
    }
  } on StateError catch (error) {
    stderr.writeln('ERROR: ${error.message}');
    exitCode = 1;
  }
}
