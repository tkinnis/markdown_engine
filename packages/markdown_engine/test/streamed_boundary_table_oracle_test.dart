import 'dart:io';

import 'package:test/test.dart';

import 'support/streamed_table_oracle.dart';

/// Generated oracle for the boundary table a finished stream carries.
///
/// Each run streams generated documents through every controller lifecycle
/// and five presets, and checks the finished document's table strictly,
/// its totals and cached fields, and first and chained edits against
/// `MarkdownEngine.parse`. The generator covers definition lists (alone,
/// with continuations, and with post-pass definitions), blocks open at the
/// end of input (fences, HTML types 1-5, math, `<details>`), closed HTML
/// containers, lists, indented code, setext headings, whitespace-only and
/// tab gaps, frontmatter (closed and unclosed), a leading BOM, CRLF and CR
/// line endings, and chunk cuts per character and between CR and LF.
///
/// The test must fail when any of these is removed from the streaming
/// controller or the block parser: the first record's blocks-before from
/// the close log, the recording horizon, dropping the table on
/// `replaceText`, recording `_sawNormalization` after the clear in
/// `replaceText`, or the post-pass total check.
///
/// `MARKDOWN_STREAM_ORACLE_SEEDS` (comma-separated) and
/// `MARKDOWN_STREAM_ORACLE_DOCS` (documents per preset) widen the run.
void main() {
  final Map<String, String> env = Platform.environment;
  final List<int> seeds = (env['MARKDOWN_STREAM_ORACLE_SEEDS'] ?? '11')
      .split(',')
      .map((String s) => int.parse(s.trim()))
      .toList();
  final int docs = int.parse(env['MARKDOWN_STREAM_ORACLE_DOCS'] ?? '200');

  for (final int seed in seeds) {
    test('seed $seed, $docs documents per preset: streamed tables, totals, '
        'cached fields, and first and chained edits match a full parse', () {
      final StreamOracleTally t = runStreamedTableOracle(seed, docs);
      printOnFailure(
        'streamed tables ${t.streamedTables}, settled without a table '
        '${t.streamedWithoutTable}, incremental edits '
        '${t.incrementalEdits}, skipped as already diverged '
        '${t.preexistingStreamMismatches}',
      );
      expect(t.failures, isEmpty, reason: t.failures.join('\n'));
      // The run must reach the assembled-table path, or it checks nothing
      // new: over a fifth of the generated documents settle into one, and
      // most of their edits resume from it.
      expect(t.streamedTables, greaterThan(docs));
      expect(t.incrementalEdits, greaterThan(t.streamedTables * 6));
    }, timeout: const Timeout(Duration(minutes: 30)));
  }
}
