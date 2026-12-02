import 'dart:math';

import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/block_parser.dart'
    show ResumableBoundaryTable, normalizeMarkdownSource;
import 'package:markdown_engine/src/document.dart';
import 'package:markdown_engine/src/frontmatter.dart'
    show hasFrontmatterOpenerLine;
import 'package:markdown_engine/src/incremental.dart' show fellBackToFullParse;
import 'package:markdown_engine/src/streaming.dart'
    show
        debugResetStreamingCounters,
        debugStreamingRestarts,
        debugStreamingRestartsAfterStop;

/// The presets the streamed-table oracle runs, by name.
final Map<String, MarkdownOptions> streamOraclePresets =
    <String, MarkdownOptions>{
      'default': const MarkdownOptions(),
      'gfm': const MarkdownOptions.gfm(),
      'commonmark': const MarkdownOptions.commonMark(),
      'extended': const MarkdownOptions.extended(sanitizeHtml: true),
      'tinybudget': const MarkdownOptions(
        budgets: MarkdownBudgets(maxBlocks: 12, maxTokens: 60),
      ),
    };

/// Every record of [t] as `[offset, line, blockIndex, blocksBefore,
/// tokensBefore, bytesBefore]`, or none when [t] is `null`.
List<List<int>> boundaryRecords(ResumableBoundaryTable? t) => t == null
    ? const <List<int>>[]
    : <List<int>>[
        for (int q = 0; q < t.length; q++)
          <int>[
            t.offsetAt(q),
            t.lineAt(q),
            t.blockIndexAt(q),
            t.blocksBeforeAt(q),
            t.tokensBeforeAt(q),
            t.expandedBytesBeforeAt(q),
          ],
      ];

/// Whether [d] is a streamed document whose blocks the controller settled,
/// so a boundary table it carries was assembled from tail parses rather
/// than taken from a full parse.
bool isStreamAssembled(MarkdownDocument d) {
  for (final MarkdownBlockNode b in d.blocks) {
    if (b.blockId.startsWith('s')) {
      return true;
    }
  }
  return false;
}

/// `''` when [a] and [b] hold the same records, else what differs.
///
/// [strict] also requires the same number of records in the same order;
/// otherwise only records at offsets both hold are compared.
String recordDiff(List<List<int>> a, List<List<int>> b, {bool strict = true}) {
  final Map<int, List<int>> ma = <int, List<int>>{
    for (final List<int> r in a) r[0]: r,
  };
  final Map<int, List<int>> mb = <int, List<int>>{
    for (final List<int> r in b) r[0]: r,
  };
  final List<String> parts = <String>[];
  if (strict) {
    final List<int> extra = <int>[
      for (final int o in ma.keys)
        if (!mb.containsKey(o)) o,
    ];
    final List<int> missing = <int>[
      for (final int o in mb.keys)
        if (!ma.containsKey(o)) o,
    ];
    if (extra.isNotEmpty) {
      parts.add('extra@$extra');
    }
    if (missing.isNotEmpty) {
      parts.add('missing@$missing');
    }
    if (a.length != b.length) {
      parts.add('count ${a.length} vs ${b.length}');
    } else {
      for (int q = 0; q < a.length; q++) {
        if (a[q][0] != b[q][0]) {
          parts.add('order@$q ${a[q][0]} vs ${b[q][0]}');
          break;
        }
      }
    }
  }
  for (final MapEntry<int, List<int>> e in ma.entries) {
    final List<int>? rb = mb[e.key];
    if (rb == null) {
      continue;
    }
    for (int i = 0; i < 6; i++) {
      if (e.value[i] != rb[i]) {
        parts.add('values@${e.key} ${e.value} vs $rb');
        break;
      }
    }
  }
  return parts.join(' ');
}

String _outlineKey(MarkdownDocument d) => d.outline
    .map((MarkdownOutlineItem x) => '${x.slug}@${x.span.startOffset}')
    .join('|');

/// Whether [a] matches [b] in HTML, plain text and outline (slug and
/// offset).
bool sameContent(MarkdownDocument a, MarkdownDocument b) =>
    a.toHtml() == b.toHtml() &&
    a.toPlainText() == b.toPlainText() &&
    _outlineKey(a) == _outlineKey(b);

/// Whether [a] matches [b] in HTML, plain text, outline (slug and offset)
/// and budget totals.
bool sameDocument(MarkdownDocument a, MarkdownDocument b) =>
    sameContent(a, b) &&
    documentTotalBlockCount(a) == documentTotalBlockCount(b) &&
    documentInlineTokenCount(a) == documentInlineTokenCount(b) &&
    documentExpandedOutputBytes(a) == documentExpandedOutputBytes(b);

/// The top-level blocks' spans of [d]: offsets and lines, one entry each.
String blockSpans(MarkdownDocument d) => d.blocks
    .map(
      (MarkdownBlockNode b) =>
          '${b.span.startOffset}-${b.span.endOffset}/'
          '${b.span.startLine}-${b.span.endLine}',
    )
    .join(',');

String _fullOutlineKey(MarkdownDocument d) => d.outline
    .map(
      (MarkdownOutlineItem x) =>
          '${x.level}:${x.slug}:${x.text}@${x.span.startOffset}/${x.line}',
    )
    .join('|');

/// `''` when the finished streamed document [s] equals the full parse
/// [full] in everything a finished stream promises, else the names of the
/// fields that differ: HTML, plain text, the outline (text, level, slug,
/// offset and line of every entry), top-level block spans (offsets and
/// lines), frontmatter (null-ness and raw text), `source`, and the counts
/// of footnotes, link definitions and abbreviations.
String finishedDocumentDifference(MarkdownDocument s, MarkdownDocument full) {
  final List<String> parts = <String>[
    if (s.toHtml() != full.toHtml()) 'html',
    if (s.toPlainText() != full.toPlainText()) 'plain text',
    if (_fullOutlineKey(s) != _fullOutlineKey(full)) 'outline',
    if (blockSpans(s) != blockSpans(full)) 'spans',
    if (s.frontmatter?.raw != full.frontmatter?.raw ||
        (s.frontmatter == null) != (full.frontmatter == null))
      'frontmatter',
    if (s.source != full.source) 'source',
    if (s.footnotes.length != full.footnotes.length) 'footnotes',
    if (s.linkDefinitions.length != full.linkDefinitions.length)
      'link definitions',
    if (s.abbreviations.length != full.abbreviations.length) 'abbreviations',
  ];
  return parts.join(', ');
}

/// Whether normalized [text] starts with a frontmatter opener, by the
/// engine's own opener rule.
bool startsWithFrontmatterOpener(String text) =>
    hasFrontmatterOpenerLine(normalizeMarkdownSource(text));

/// Escapes control characters so a failing input prints on one line.
String escapeForReport(String s) => s
    .replaceAll('\\', r'\\')
    .replaceAll('\r', r'\r')
    .replaceAll('\n', r'\n')
    .replaceAll('\t', r'\t')
    .replaceAll('﻿', r'﻿');

/// Counts and failures of one oracle run.
final class StreamOracleTally {
  /// Streamed documents whose boundary table the controller assembled.
  int streamedTables = 0;

  /// Settled streamed documents that carry no table (a fallback).
  int streamedWithoutTable = 0;

  /// Incremental edits that resumed from an assembled table.
  int incrementalEdits = 0;

  /// Streamed documents whose blocks settled and whose full parse reached a
  /// block, token or expanded-output budget.
  int settledAtBudget = 0;

  /// Streamed documents whose blocks settled and whose text starts with a
  /// frontmatter opener, by the engine's opener rule, that never closes.
  int settledUnclosedFrontmatter = 0;

  /// Streams in which a frontmatter closer restarted the controller at the
  /// document start.
  int restartedAtCloser = 0;

  /// Streams in which such a restart discarded a block-budget stop.
  int restartedAfterStop = 0;

  /// Failures, one line each, with a reproducible input.
  final List<String> failures = <String>[];

  void _fail(String kind, String repro) {
    if (failures.length < 50) {
      failures.add('$kind: $repro');
    } else if (failures.length == 50) {
      failures.add('(more failures not listed)');
    }
  }
}

const List<String> _insertPool = <String>[
  'x',
  '\n',
  '\n\n',
  '- ',
  '  ',
  '    ',
  '# ',
  '```',
  '> ',
  '\r\n',
  ' ',
  '\n\n\n',
  ': ',
  '|',
  '<div>',
  '---\n',
  '1. ',
  '\n  \n',
];

/// Checks the finished streamed document [s] of [text] against
/// `engine.parse(text)`. Every finished stream must equal the full parse
/// in what [finishedDocumentDifference] compares, whether or not it carries
/// a boundary table. A document that carries a table must also match the
/// full parse's budget totals, its table record for record and in order,
/// and every cached field `parseIncremental` reads. Then [edits] random
/// first edits, each followed by a chained second edit, are checked against
/// a full parse of the edited text. An edit failure counts only when the
/// same edit from the full parse succeeds, so it was induced by the stream.
void checkStreamedDocument(
  StreamOracleTally tally,
  MarkdownEngine engine,
  MarkdownDocument s,
  String text,
  Random rng,
  int edits,
  String repro,
) {
  final IncrementalMarkdownParser inc = IncrementalMarkdownParser(
    engine: engine,
  );
  final MarkdownDocument full = engine.parse(text);
  final ResumableBoundaryTable? table = cachedResumableBoundaries(s);
  final bool settled = isStreamAssembled(s);
  final bool assembled = table != null && settled;
  final String difference = finishedDocumentDifference(s, full);
  if (difference.isNotEmpty) {
    tally._fail(
      'a finished stream differs from a full parse in $difference'
      '${table == null ? '' : ' and carries a table'}',
      repro,
    );
  }
  if (settled) {
    if (hasDocumentHitBudget(full)) {
      tally.settledAtBudget++;
    }
    if (full.frontmatter == null && startsWithFrontmatterOpener(text)) {
      tally.settledUnclosedFrontmatter++;
    }
  }
  if (table == null && settled) {
    tally.streamedWithoutTable++;
  }
  if (table != null) {
    if (assembled) {
      tally.streamedTables++;
    }
    final String d = recordDiff(
      boundaryRecords(table),
      boundaryRecords(cachedResumableBoundaries(full)),
    );
    if (d.isNotEmpty) {
      tally._fail('table', '$repro $d');
    }
    if (documentTotalBlockCount(s) != documentTotalBlockCount(full) ||
        documentInlineTokenCount(s) != documentInlineTokenCount(full) ||
        documentExpandedOutputBytes(s) != documentExpandedOutputBytes(full) ||
        hasDocumentHitBudget(s) != hasDocumentHitBudget(full)) {
      tally._fail('totals', repro);
    }
    final String? norm = cachedNormalizedSource(s);
    if (norm != null && norm != cachedNormalizedSource(full)) {
      tally._fail('cached normalized source', repro);
    }
    if (assembled && cachedIdGeneration(s) != 0) {
      tally._fail('id generation', repro);
    }
  }
  final int len = text.length;
  for (int e = 0; e < edits; e++) {
    final int off = rng.nextInt(len + 1);
    final String edited;
    int oldEnd = off;
    int newEnd = off;
    if (rng.nextInt(4) == 0 && off < len) {
      final int n = 1 + rng.nextInt(min(4, len - off));
      edited = text.substring(0, off) + text.substring(off + n);
      oldEnd = off + n;
    } else {
      final String ins = _insertPool[rng.nextInt(_insertPool.length)];
      edited = text.substring(0, off) + ins + text.substring(off);
      newEnd = off + ins.length;
    }
    final IncrementalParseResult r = inc.parseIncremental(
      edited,
      previousDocument: s,
      editStartOffset: off,
      editOldEndOffset: oldEnd,
      editNewEndOffset: newEnd,
    );
    if (assembled && !fellBackToFullParse(r)) {
      tally.incrementalEdits++;
    }
    final MarkdownDocument f2 = engine.parse(edited);
    final String editRepro =
        '$repro edit=$off/$oldEnd/$newEnd '
        'edited="${escapeForReport(edited)}"';
    if (!sameDocument(r.document, f2)) {
      final IncrementalParseResult control = inc.parseIncremental(
        edited,
        previousDocument: full,
        editStartOffset: off,
        editOldEndOffset: oldEnd,
        editNewEndOffset: newEnd,
      );
      if (sameDocument(control.document, f2)) {
        tally._fail('first edit', editRepro);
      }
      continue;
    }
    // Edit results: fields equal at shared offsets (extra or missing
    // records are a full parse's own behaviour after an edit).
    final String rd = recordDiff(
      boundaryRecords(cachedResumableBoundaries(r.document)),
      boundaryRecords(cachedResumableBoundaries(f2)),
      strict: false,
    );
    if (rd.isNotEmpty && table != null) {
      final IncrementalParseResult control = inc.parseIncremental(
        edited,
        previousDocument: full,
        editStartOffset: off,
        editOldEndOffset: oldEnd,
        editNewEndOffset: newEnd,
      );
      final String cd = recordDiff(
        boundaryRecords(cachedResumableBoundaries(control.document)),
        boundaryRecords(cachedResumableBoundaries(f2)),
        strict: false,
      );
      if (cd.isEmpty) {
        tally._fail('edit result records', '$editRepro $rd');
      }
    }
    final int off2 = rng.nextInt(edited.length + 1);
    final String ins2 = _insertPool[rng.nextInt(_insertPool.length)];
    final String edited2 =
        edited.substring(0, off2) + ins2 + edited.substring(off2);
    final IncrementalParseResult r2 = inc.parseIncremental(
      edited2,
      previousDocument: r.document,
      editStartOffset: off2,
      editOldEndOffset: off2,
      editNewEndOffset: off2 + ins2.length,
    );
    final MarkdownDocument f3 = engine.parse(edited2);
    if (!sameDocument(r2.document, f3)) {
      final IncrementalParseResult control = inc.parseIncremental(
        edited2,
        previousDocument: f2,
        editStartOffset: off2,
        editOldEndOffset: off2,
        editNewEndOffset: off2 + ins2.length,
      );
      if (sameDocument(control.document, f3)) {
        tally._fail(
          'chained edit',
          '$editRepro then $off2 "${escapeForReport(ins2)}"',
        );
      }
    }
  }
}

/// Splits [s] at [cuts], dropping empty chunks.
List<String> chunkAt(String s, List<int> cuts) {
  final List<String> out = <String>[];
  int p = 0;
  for (final int q in cuts) {
    if (q > p && q < s.length) {
      out.add(s.substring(p, q));
      p = q;
    }
  }
  out.add(s.substring(p));
  return out.where((String x) => x.isNotEmpty).toList();
}

List<int> _randomCuts(String s, Random rng) {
  final int len = s.length;
  if (len < 2) {
    return <int>[];
  }
  final int mode = rng.nextInt(6);
  if (mode == 0) {
    return <int>[for (int i = 1; i < len; i++) i];
  }
  if (mode == 1) {
    // At, and sometimes after, every CR and LF: splits CR|LF pairs too.
    final Set<int> cuts = <int>{};
    for (int i = 0; i < len; i++) {
      final int cu = s.codeUnitAt(i);
      if (cu == 0x0A || cu == 0x0D) {
        cuts.add(i);
        if (rng.nextBool()) {
          cuts.add(i + 1);
        }
      }
    }
    return cuts.toList()..sort();
  }
  final int n = const <int>[2, 3, 7, 20, 50][rng.nextInt(5)];
  final Set<int> cuts = <int>{
    for (int i = 0; i < n; i++) 1 + rng.nextInt(len - 1),
  };
  return cuts.toList()..sort();
}

const List<String> _blocks = <String>[
  '# Title',
  '## Title',
  '# Title',
  '## Ünïcødé 日本語 🚀',
  '#',
  '# a-1',
  '# a',
  '# a',
  '#   ',
  '###### deep',
  'Setext\n===',
  'Setext two\n---',
  'plain paragraph with *em* and **strong** and `code`',
  'line one\nline two lazy',
  'para with [link](http://example.com) and <http://auto.link>',
  '- item one\n- item two',
  '- item\n\n  continued para',
  '1. one\n2. two',
  '* a\n\n* b',
  '- [ ] task\n- [x] done',
  '- # heading in list',
  '    indented code\n    more',
  '```dart\ncode\n```',
  '~~~\ntilde\n~~~',
  '```\nunclosed fence',
  '> quote line\n> second',
  '> [!NOTE]\n> alert body',
  '> quote\nlazy continuation',
  '> # quoted heading',
  '| a | b |\n|---|---|\n| 1 | 2 |',
  '<div>\nhtml block\n</div>',
  '<!-- comment\n\nstill comment -->',
  '<pre>\n\nraw\n</pre>',
  '<details>\n<summary>Sum</summary>\n\nBody text\n\n</details>',
  '<figure>\n\nfig\n\n</figure>',
  '<p align="center">\n\naligned\n\n</p>',
  'Term\n: definition',
  'Term2\n: def a\n\n: def b',
  r'$$'
      '\nx^2\n'
      r'$$',
  '***',
  '___',
  '---',
  r'Text with $m$ ==hi== ~sub~ ^sup^ :smile: <kbd>K</kbd>',
  '## Heading {#custom-id}',
  '# Title {#custom-id}',
  '<script>alert(1)</script>',
  '  two-space para',
  '   - three-space list',
  '\tTab code',
  '<div>',
  '</div>',
  'Para after\n    indented lazy',
  '- a\n- b\n\n  para in item',
  '- a\n\n- b',
  '1) one\n2) two',
  '- a\n    - nested\n\n  back',
  '> a\n>\n> b',
  '> - q list\n>\n>   cont',
  'Para\n===\nnot',
  '<div>\n*md*\n</div>',
  '<del>\ninline html\n</del>',
  '| x |\n|---|\n| y |\nafter table text',
  '- item\n\n      code in item',
  '```\nfence\n```\ntext right after',
  'Term\n:   def with indent\n\n    indented continuation',
  'T\n: d1\n: d2\n\n: d3',
  'T\n: d1\n: d2',
  '<details>\n<summary>S</summary>\n\n- list in details\n\n</details>',
  '<figure>\n\nfig body\n\n<figcaption>c</figcaption>\n</figure>',
  // HTML containers holding a definition list, whose definitions the
  // post-pass charges to the block budget after every line.
  '<details>\n\nTerm\n: d1\n: d2\n: d3\n</details>',
  '<figure>\n\nT\n: d1\n: d2\n</figure>',
  '<details>\n\n<figure>\n\nT\n: d1\n: d2\n</figure>\n\n</details>',
  '> [!WARNING]\n> warn\n>\n> more',
  ' - one space list',
  '+ plus list',
  '10. ten',
  '    \n    code after ws',
  '# h #',
  'a  \nhard break',
  '<details>\n\nunclosed details body',
  '<!-- unclosed comment',
  '<pre>\nunclosed pre',
  r'$$'
      '\nunclosed math',
];

const List<String> _definitions = <String>[
  '[ref]: http://example.com',
  '[^1]: footnote text',
  '*[HTML]: Hyper Text',
  'Para referencing [ref] and [^1] and HTML',
];

const List<String> _separators = <String>[
  '\n\n',
  '\n\n',
  '\n\n',
  '\n\n',
  '\n',
  '\n\n\n',
  '\n  \n',
  '\n\n  \n\n',
  '\n \t\n',
  '  \n\n',
  '\n\n    \n',
  '\n\n\n\n',
  '\n\t\n\n',
  '\n\n\t\n',
  '\n\n \n \n',
];

const List<String> _prefixes = <String>[
  '',
  '',
  '',
  '',
  '',
  '',
  '---\ntitle: x\n---\n',
  '---\ntitle: x\n---\n\n',
  '---\ntitle: x\n',
  '﻿',
  '\n\n',
  '   \n',
  '+++\na = 1\n+++\n',
];

const List<String> _suffixes = <String>[
  '',
  '\n',
  '\n',
  '\n\n',
  '\n  ',
  '  ',
  '\n\n\n',
];

/// Writes [n] generated blocks to [sb], separated by generated gaps, with
/// link reference, footnote and abbreviation definitions in one document
/// of twenty.
void _writeBlocks(StringBuffer sb, Random rng, int n) {
  final bool withDefinitions = rng.nextInt(20) == 0;
  for (int i = 0; i < n; i++) {
    if (withDefinitions && rng.nextInt(5) == 0) {
      sb.write(_definitions[rng.nextInt(_definitions.length)]);
    } else {
      sb.write(_blocks[rng.nextInt(_blocks.length)]);
    }
    if (i + 1 < n) {
      sb.write(_separators[rng.nextInt(_separators.length)]);
    }
  }
}

/// [s] with LF line endings, or, drawn from [rng], CRLF ([crlfIn] in
/// twenty) or bare CR ([crIn] in twenty).
String _withLineEndings(String s, Random rng, {int crlfIn = 3, int crIn = 1}) {
  final int r = rng.nextInt(20);
  if (r < crlfIn) {
    return s.replaceAll('\n', '\r\n');
  }
  if (r < crlfIn + crIn) {
    return s.replaceAll('\n', '\r');
  }
  return s;
}

String _randomDocument(Random rng) {
  final StringBuffer sb = StringBuffer(
    _prefixes[rng.nextInt(_prefixes.length)],
  );
  _writeBlocks(sb, rng, 2 + rng.nextInt(12));
  sb.write(_suffixes[rng.nextInt(_suffixes.length)]);
  return _withLineEndings(sb.toString(), rng);
}

/// Frontmatter openers of the opener generator, and two `---` starts that
/// open none because their second line is blank.
const List<String> _openers = <String>[
  // TOML: any second line keeps the opener, so a paragraph settles at the
  // first blank line before the closer.
  '+++\n\n',
  '+++\na = 1\n\n',
  '+++\ntitle = "x"\n',
  // YAML with a key on line 2: nothing settles before the closer, so the
  // body is long enough to reach the tiny budget's maxBlocks first.
  '---\nk: v\n',
  // YAML whose first line ends in whitespace the block parser keeps, so
  // lines 1 and 2 form a paragraph that settles before the closer.
  '--- \nk: v\n\n',
  '---\u000B\nk: v\n\n',
  '---\u000C\nk: v\n\n',
  // Not openers: a rule followed by a blank line.
  '---\n\n',
  '---\n \t\n',
];

/// A document that starts with one of [_openers], followed by generated
/// blocks and then, drawn from [rng], a closer line, a closer between
/// blocks with more closer-looking lines after it, a closer inside a fenced
/// block, a closer as the unterminated last line, or no closer, in LF, CRLF
/// or bare-CR line endings.
String _randomOpenerDocument(Random rng) {
  final int kind = rng.nextInt(_openers.length);
  final String opener = _openers[kind];
  final StringBuffer sb = StringBuffer(opener);
  _writeBlocks(sb, rng, kind == 3 ? 10 + rng.nextInt(8) : 1 + rng.nextInt(8));
  final String closer = opener.startsWith('+')
      ? '+++'
      : (rng.nextBool() ? '---' : '...');
  switch (rng.nextInt(6)) {
    case 0:
      sb.write('\n$closer\n');
      _writeBlocks(sb, rng, 1 + rng.nextInt(6));
      sb.write('\n');
    case 1:
      sb.write('\n\n$closer\n\n$closer\n\n');
      _writeBlocks(sb, rng, 1 + rng.nextInt(6));
      sb.write('\n');
    case 2:
      sb.write('\n\n```\n$closer\n```\n\n');
      _writeBlocks(sb, rng, 1 + rng.nextInt(4));
      sb.write('\n');
    case 3:
      sb.write('\n$closer');
    case 4:
      sb.write('\n');
    default:
      sb.write('\n\n$closer\n\n');
      _writeBlocks(sb, rng, 1 + rng.nextInt(6));
  }
  return _withLineEndings(sb.toString(), rng, crlfIn: 5, crIn: 3);
}

/// Cuts at, and between CR and LF of, the line endings of the first two
/// lines of [s], so the opener's lines and their line endings arrive split.
List<int> _openerLineCuts(String s) {
  final List<int> cuts = <int>[];
  int lines = 0;
  for (int i = 0; i < s.length && lines < 2; i++) {
    final int cu = s.codeUnitAt(i);
    if (cu == 0x0D || cu == 0x0A) {
      cuts.add(i);
      if (cu == 0x0D && i + 1 < s.length && s.codeUnitAt(i + 1) == 0x0A) {
        cuts.add(i + 1);
        i++;
      }
      lines++;
    }
  }
  return cuts;
}

/// A document from the block oracle's generator.
String randomOracleDocument(Random rng) => _randomDocument(rng);

/// Chunk cuts of [s] as the block oracle draws them: per character, at and
/// after CR and LF, or a few random cuts.
List<int> randomOracleCuts(String s, Random rng) => _randomCuts(s, rng);

MarkdownDocument _streamAll(StreamingMarkdownController c, List<String> ch) {
  for (final String x in ch) {
    c.append(x);
  }
  return c.finish();
}

/// Counts into [tally] the restarts the streaming debug counters saw since
/// they were last reset, and resets them.
void _countRestarts(StreamOracleTally tally) {
  if (debugStreamingRestarts > 0) {
    tally.restartedAtCloser++;
  }
  if (debugStreamingRestartsAfterStop > 0) {
    tally.restartedAfterStop++;
  }
  debugResetStreamingCounters();
}

/// Runs the generated oracle for [seed] over [docsPerPreset] documents per
/// preset in [streamOraclePresets]: each document, one in four from the
/// frontmatter opener generator, streams in random chunks through one of
/// the controller's lifecycles (a plain stream, `finish()` then more
/// appends, `reset()` then a new stream, `replaceText` with or without
/// `finish()` first, or `replaceText` of the text up to a CR whose LF the
/// next append brings) and is checked by [checkStreamedDocument].
StreamOracleTally runStreamedTableOracle(int seed, int docsPerPreset) {
  final StreamOracleTally tally = StreamOracleTally();
  final Random rng = Random(seed);
  for (final MapEntry<String, MarkdownOptions> preset
      in streamOraclePresets.entries) {
    final MarkdownEngine engine = MarkdownEngine(defaultOptions: preset.value);
    for (int i = 0; i < docsPerPreset; i++) {
      final bool openerDocument = rng.nextInt(4) == 0;
      final String src = openerDocument
          ? _randomOpenerDocument(rng)
          : _randomDocument(rng);
      if (src.isEmpty) {
        continue;
      }
      final int scenario = rng.nextInt(10);
      final List<int> cuts = _randomCuts(src, rng);
      if (openerDocument && rng.nextBool()) {
        cuts
          ..addAll(_openerLineCuts(src))
          ..sort();
      }
      final List<String> chunks = chunkAt(src, cuts);
      final String id =
          'seed=$seed preset=${preset.key} i=$i scenario=$scenario '
          'src="${escapeForReport(src)}" cuts=$cuts';
      final StreamingMarkdownController c = StreamingMarkdownController(
        engine: engine,
      );
      debugResetStreamingCounters();
      final List<int> crLfCuts = <int>[
        for (int q = 1; q < src.length; q++)
          if (src.codeUnitAt(q - 1) == 0x0D && src.codeUnitAt(q) == 0x0A) q,
      ];
      if (scenario >= 8 && crLfCuts.isNotEmpty && rng.nextInt(3) == 0) {
        // replaceText up to a CR whose LF arrives with the next append.
        final int p = crLfCuts[rng.nextInt(crLfCuts.length)];
        final List<String> head = chunkAt(src.substring(0, p), cuts);
        final List<String> rest = chunkAt(src.substring(p), <int>[
          if (src.length - p > 2) 1 + rng.nextInt(src.length - p - 1),
        ]);
        for (final String ch in head) {
          c.append(ch);
        }
        if (scenario == 9) {
          c.finish();
        }
        c.replaceText(src.substring(0, p));
        final MarkdownDocument s = _streamAll(c, rest);
        _countRestarts(tally);
        checkStreamedDocument(
          tally,
          engine,
          s,
          src,
          rng,
          8,
          '$id replaceText to the CR at $p, then the rest',
        );
      } else if (scenario < 6) {
        final MarkdownDocument s = _streamAll(c, chunks);
        _countRestarts(tally);
        checkStreamedDocument(tally, engine, s, src, rng, 8, id);
      } else if (scenario == 6) {
        final int k = rng.nextInt(chunks.length);
        for (int j = 0; j < k; j++) {
          c.append(chunks[j]);
        }
        c.finish();
        final MarkdownDocument s = _streamAll(c, chunks.sublist(k));
        _countRestarts(tally);
        checkStreamedDocument(tally, engine, s, src, rng, 8, '$id k=$k');
      } else if (scenario == 7) {
        _streamAll(c, chunks.take(chunks.length ~/ 2).toList());
        c.reset();
        final MarkdownDocument s = _streamAll(c, chunks);
        _countRestarts(tally);
        checkStreamedDocument(tally, engine, s, src, rng, 8, id);
      } else {
        final String other = _randomDocument(rng);
        final List<int> lineStarts = <int>[
          for (int q = 2; q <= src.length; q++)
            if (src.codeUnitAt(q - 1) == 0x0A) q,
        ];
        final int p = lineStarts.isEmpty
            ? rng.nextInt(src.length + 1)
            : lineStarts[rng.nextInt(lineStarts.length)];
        const List<String> joins = <String>[
          '',
          '\n',
          '  \n',
          'x',
          '- ',
          '    ',
          '\n\nfoo',
          '> ',
          '#',
        ];
        final String replacement =
            src.substring(0, p) + joins[rng.nextInt(joins.length)] + other;
        for (final String ch in chunks) {
          c.append(ch);
        }
        if (scenario == 9) {
          c.finish();
        }
        c.replaceText(replacement);
        String text = replacement;
        if (rng.nextBool()) {
          final String more = '\n\n${_blocks[rng.nextInt(_blocks.length)]}\n';
          c.append(more);
          text = replacement + more;
        }
        final MarkdownDocument s = c.finish();
        _countRestarts(tally);
        checkStreamedDocument(
          tally,
          engine,
          s,
          text,
          rng,
          8,
          '$id replaceText at $p "${escapeForReport(text)}"',
        );
      }
    }
  }
  return tally;
}

/// Blocks shaped like a language model's Markdown answer.
const List<String> _answerBlocks = <String>[
  '# Overview',
  '## Steps',
  '## Steps',
  '### Details',
  'Here is a paragraph with **bold**, *em*, `code` and a [link](https://e.x).',
  'A second paragraph\nthat wraps onto a second line.',
  '1. **First**: do this',
  '2. **Second**: then that',
  '3. Third step',
  '10. Tenth step',
  '1. one\n2. two\n3. three',
  '- bullet a\n- bullet b',
  '- bullet\n\n  continued in item',
  '* star item',
  '- item with code:\n\n  ```python\n  print(1)\n  ```',
  '```python\ndef f():\n    return 1\n```',
  '```\nplain fence\n```',
  '> quoted text\n> more quote',
  '> [!TIP]\n> tip body',
  '| Col A | Col B |\n|-------|-------|\n| 1 | 2 |\n| 3 | 4 |',
  '---',
  '***',
  '- - -',
  '* * *',
  'Setext title\n------------',
  '<table>\n<tr><td>x</td></tr>\n</table>',
  '<custom-el attr="1">',
  '<div align="center">\n\ncentered\n\n</div>',
  '    indented code line',
  r'Math $x^2$ inline and $$y$$',
  r'$$'
      '\n'
      r'\int_0^1 x\,dx'
      '\n'
      r'$$',
  'Footnote ref[^n] without a definition.',
  '- [ ] todo\n- [x] done',
  '+ plus item',
  '2) paren item',
  '  2. indented item',
  'Line with trailing spaces  \nhard break',
  '#',
  '###### tiny',
  '## Steps {#steps}',
];

const List<String> _answerSeparators = <String>[
  '\n\n',
  '\n\n',
  '\n\n',
  '\n',
  '\n\n\n',
  '\n \n',
];

/// Frontmatter starts of the answer generator, with the closer each one
/// takes: TOML and YAML openers that settle a paragraph before their
/// closer, and a `---` followed by a blank line, which opens none.
const List<(String, String)> _answerOpeners = <(String, String)>[
  ('+++\n\n', '+++'),
  ('+++\ntitle = "x"\n\n', '+++'),
  ('--- \ntitle: x\n\n', '...'),
  ('---\n\n', '---'),
];

String _randomAnswer(Random rng) {
  final StringBuffer sb = StringBuffer();
  final int n = 3 + rng.nextInt(14);
  // One answer in six starts with frontmatter whose closer, when it has
  // one, takes the place of a later block.
  int closerAt = -1;
  String closer = '';
  if (rng.nextInt(6) == 0) {
    final (String, String) opener =
        _answerOpeners[rng.nextInt(_answerOpeners.length)];
    sb.write(opener.$1);
    closer = opener.$2;
    closerAt = rng.nextInt(n + 1);
  }
  for (int i = 0; i < n; i++) {
    sb.write(
      i == closerAt ? closer : _answerBlocks[rng.nextInt(_answerBlocks.length)],
    );
    if (i + 1 < n) {
      sb.write(_answerSeparators[rng.nextInt(_answerSeparators.length)]);
    }
  }
  if (rng.nextBool()) {
    sb.write('\n');
  }
  final String s = sb.toString();
  return rng.nextInt(10) == 0 ? s.replaceAll('\n', '\r\n') : s;
}

/// Token-sized chunks of [s]: 1-12 code units each, and half the time cut
/// right after the first digit within reach, as a model's tokenizer splits
/// `2.` into `2` and `.`.
List<String> tokenChunks(String s, Random rng) {
  final List<String> out = <String>[];
  int p = 0;
  while (p < s.length) {
    int n = min(s.length - p, 1 + rng.nextInt(12));
    if (rng.nextBool()) {
      for (int q = p; q < p + 12 && q < s.length - 1; q++) {
        final int cu = s.codeUnitAt(q);
        if (cu >= 0x30 && cu <= 0x39) {
          n = q + 1 - p;
          break;
        }
      }
    }
    out.add(s.substring(p, p + n));
    p += n;
  }
  return out;
}

/// Runs the oracle over [docsPerPreset] answer-shaped documents per preset
/// in [streamOraclePresets], each streamed in [tokenChunks] and checked by
/// [checkStreamedDocument].
StreamOracleTally runTokenChunkOracle(int seed, int docsPerPreset) {
  final StreamOracleTally tally = StreamOracleTally();
  final Random rng = Random(seed);
  for (final MapEntry<String, MarkdownOptions> preset
      in streamOraclePresets.entries) {
    final MarkdownEngine engine = MarkdownEngine(defaultOptions: preset.value);
    for (int i = 0; i < docsPerPreset; i++) {
      final String src = _randomAnswer(rng);
      final List<String> chunks = tokenChunks(src, rng);
      final StreamingMarkdownController c = StreamingMarkdownController(
        engine: engine,
      );
      debugResetStreamingCounters();
      final MarkdownDocument s = _streamAll(c, chunks);
      _countRestarts(tally);
      checkStreamedDocument(
        tally,
        engine,
        s,
        src,
        rng,
        6,
        'seed=$seed preset=${preset.key} i=$i src="${escapeForReport(src)}" '
        'chunks=${chunks.map(escapeForReport).toList()}',
      );
    }
  }
  return tally;
}
