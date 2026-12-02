import 'dart:io';

import 'package:test/test.dart';

import 'support/streamed_table_oracle.dart';

/// Generated oracles for finished streams and the boundary table they
/// carry.
///
/// The block oracle streams generated documents through every controller
/// lifecycle and five presets. Its generator covers definition lists
/// (alone, with continuations, and with post-pass definitions), blocks open
/// at the end of input (fences, HTML types 1-5, math, `<details>`), closed
/// HTML containers (some holding a definition list), lists, indented
/// code, setext headings, whitespace-only
/// and tab gaps, closed frontmatter, a leading BOM, CRLF and CR line
/// endings, and chunk cuts per character and between CR and LF. One
/// document in four comes from the frontmatter opener generator: TOML
/// openers, YAML openers with a key on line 2 or a first line ending in
/// U+00A0, VT or FF, and `---` followed by a blank or whitespace-only line,
/// which opens none; each followed by a closer, closer-looking lines after
/// it, a closer inside a fence, a closer as the unterminated last line, or
/// no closer, with cuts on the first two lines' line endings. One lifecycle
/// calls `replaceText` with the text up to a CR whose LF the next append
/// brings.
///
/// The answer oracle streams documents shaped like a language model's
/// answer in token-sized chunks of 1-12 code units, often cut right after a
/// digit, so list markers such as `2.` arrive split. One answer in six
/// starts with frontmatter.
///
/// Both require every finished stream, with or without a table, to equal a
/// full parse in HTML, plain text, outline, top-level spans, frontmatter,
/// `source` and definition counts; a document carrying a table to match
/// the full parse's totals, its table record for record and in order, and
/// its cached fields; and first and chained edits to give
/// `MarkdownEngine.parse`'s document. The minimum counts keep the
/// generators reaching the assembled-table path, totals at a budget, an
/// unclosed frontmatter opener, and the restart at a frontmatter closer,
/// after settled blocks and after a block-budget stop.
///
/// `MARKDOWN_STREAM_ORACLE_SEEDS` (comma-separated) and
/// `MARKDOWN_STREAM_ORACLE_DOCS` (documents per preset) change the block
/// oracle's run; the block oracle's minimum counts apply at the default
/// scale.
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
        // Seeds 11 and 12 with the frontmatter opener generator and the
        // HTML containers holding a definition list count: settled at a
        // budget 399 and 432, settled with an unclosed opener 610 and 573,
        // restarted at a closer 538 and 520, and restarted after a
        // block-budget stop 69 and 51. The floors sit at about 78% of the
        // lower count, except the unclosed-opener floor, at 94%: a count
        // that tested for a `---` or `+++` line by its raw prefix instead
        // of by the engine's opener rule would miss the openers whose first
        // line ends in U+00A0, VT or FF and count `---` followed by a blank
        // line, which opens none (464 and 509).
        expect(t.settledAtBudget, greaterThanOrEqualTo(310));
        expect(t.settledUnclosedFrontmatter, greaterThanOrEqualTo(540));
        expect(t.restartedAtCloser, greaterThanOrEqualTo(400));
        expect(t.restartedAfterStop, greaterThanOrEqualTo(40));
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
      // About 78% of the lower count of seeds 1 and 2, whose answers start
      // with frontmatter one time in six: settled with an unclosed opener
      // 187 and 173, restarted at a closer 169 and 177, and restarted after
      // a block-budget stop 18 and 18.
      expect(t.settledUnclosedFrontmatter, greaterThanOrEqualTo(130));
      expect(t.restartedAtCloser, greaterThanOrEqualTo(130));
      expect(t.restartedAfterStop, greaterThanOrEqualTo(14));
    }, timeout: const Timeout(Duration(minutes: 30)));
  }
}

String _counts(StreamOracleTally t) =>
    'streamed tables ${t.streamedTables}, settled without a table '
    '${t.streamedWithoutTable}, incremental edits ${t.incrementalEdits}, '
    'settled at a budget ${t.settledAtBudget}, settled with an unclosed '
    'frontmatter opener ${t.settledUnclosedFrontmatter}, restarted at a '
    'closer ${t.restartedAtCloser}, restarted after a budget stop '
    '${t.restartedAfterStop}';
