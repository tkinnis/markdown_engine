import 'dart:io';

import 'package:test/test.dart';

import 'support/streamed_table_oracle.dart';

/// Generated oracles for the boundary table a finished stream carries.
///
/// The block oracle streams generated documents through every controller
/// lifecycle and five presets. Its generator covers definition lists
/// (alone, with continuations, and with post-pass definitions), blocks open
/// at the end of input (fences, HTML types 1-5, math, `<details>`), closed
/// HTML containers, lists, indented code, setext headings, whitespace-only
/// and tab gaps, frontmatter (closed and unclosed), a leading BOM, CRLF and
/// CR line endings, and chunk cuts per character and between CR and LF.
///
/// The answer oracle streams documents shaped like a language model's
/// answer in token-sized chunks of 1-12 code units, often cut right after a
/// digit, so list markers such as `2.` arrive split.
///
/// Both check, for every finished stream, that a document carrying a table
/// equals a full parse (HTML, plain text, outline, totals, the table record
/// for record and in order, cached fields and spans), that a document
/// differing from a full parse carries none, and that first and chained
/// edits give `MarkdownEngine.parse`'s document. The minimum counts keep
/// the generators reaching the assembled-table path and the fallbacks for
/// totals at a budget and for an unclosed frontmatter opener.
///
/// `MARKDOWN_STREAM_ORACLE_SEEDS` (comma-separated) and
/// `MARKDOWN_STREAM_ORACLE_DOCS` (documents per preset) change the block
/// oracle's run; the minimum counts apply at the default scale.
void main() {
  final Map<String, String> env = Platform.environment;
  final String? seedsEnv = env['MARKDOWN_STREAM_ORACLE_SEEDS'];
  final String? docsEnv = env['MARKDOWN_STREAM_ORACLE_DOCS'];
  final bool defaultScale = seedsEnv == null && docsEnv == null;
  final List<int> seeds = (seedsEnv ?? '11,12')
      .split(',')
      .map((String s) => int.parse(s.trim()))
      .toList();
  final int docs = int.parse(docsEnv ?? '1500');

  for (final int seed in seeds) {
    test('block oracle, seed $seed, $docs documents per preset: streamed '
        'tables, totals, cached fields, and first and chained edits match a '
        'full parse', () {
      final StreamOracleTally t = runStreamedTableOracle(seed, docs);
      print(_counts(t));
      expect(t.failures, isEmpty, reason: t.failures.join('\n'));
      if (defaultScale) {
        expect(t.streamedTables, greaterThanOrEqualTo(2000));
        expect(t.incrementalEdits, greaterThanOrEqualTo(15500));
        expect(t.settledAtBudget, greaterThanOrEqualTo(350));
        expect(t.settledUnclosedFrontmatter, greaterThanOrEqualTo(60));
      }
    }, timeout: const Timeout(Duration(minutes: 30)));
  }

  for (final int seed in <int>[1, 2]) {
    test('answer oracle, seed $seed, token-sized chunks: streamed tables, '
        'totals, cached fields, and first and chained edits match a full '
        'parse', () {
      final StreamOracleTally t = runTokenChunkOracle(seed, 600);
      print(_counts(t));
      expect(t.failures, isEmpty, reason: t.failures.join('\n'));
      expect(t.streamedTables, greaterThanOrEqualTo(1200));
      expect(t.incrementalEdits, greaterThanOrEqualTo(7500));
    }, timeout: const Timeout(Duration(minutes: 30)));
  }
}

String _counts(StreamOracleTally t) =>
    'streamed tables ${t.streamedTables}, settled without a table '
    '${t.streamedWithoutTable}, incremental edits ${t.incrementalEdits}, '
    'differing from a full parse without a table ${t.divergedWithoutTable}, '
    'settled at a budget ${t.settledAtBudget}, settled with an unclosed '
    'frontmatter opener ${t.settledUnclosedFrontmatter}';
