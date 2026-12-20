// A stream holding link, footnote and abbreviation definitions settles its
// blocks, and after every append and at finish its document equals a fresh
// parse of the same text.
import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/document.dart'
    show cachedResumableBoundaries;
import 'package:markdown_engine/src/streaming.dart';
import 'package:test/test.dart';

import 'support/line_invariants.dart' show allPaths;
import 'support/medium_document.dart';
import 'support/streamed_table_oracle.dart' show boundaryRecords;

/// Everything a reader compares of [doc], block ids left out: the HTML, the
/// plain text, every block's kind and span, the omitted rest, the link
/// definitions, the abbreviations in order, the footnotes, the undefined
/// footnote references and the outline.
String _facts(MarkdownDocument doc) {
  final StringBuffer out = StringBuffer()
    ..writeln(doc.toHtml())
    ..writeln(doc.toPlainText());
  for (final List<MarkdownBlockNode> path in allPaths(doc)) {
    final MarkdownBlockNode b = path.last;
    out.writeln('${'  ' * path.length}${b.runtimeType}${b.span}');
  }
  out.writeln('rest ${doc.omittedRest}');
  doc.linkDefinitions.forEach((String k, MarkdownLinkDefinition d) {
    out.writeln('link $k ${d.destination} ${d.title} ${d.span}');
  });
  doc.abbreviations.forEach((String k, String v) {
    out.writeln('abbr $k $v');
  });
  for (final FootnoteDefinitionNode f in doc.footnotes) {
    out.writeln(
      'footnote ${f.label} #${f.index} x${f.referenceCount} ${f.span} '
      '${f.children.map((MarkdownBlockNode c) => '${c.runtimeType}${c.span}').join(',')}',
    );
  }
  for (final MarkdownFootnoteReference r in doc.undefinedFootnoteReferences) {
    out.writeln('undefined ${r.label} ${r.span}');
  }
  for (final MarkdownOutlineItem o in doc.outline) {
    out.writeln('outline ${o.level} ${o.text} ${o.slug} ${o.span}');
  }
  return out.toString();
}

/// The checks every stream of a case makes, and what it saw.
final class _Run {
  _Run(this.label, this.options)
    : engine = MarkdownEngine(defaultOptions: options);

  final String label;
  final MarkdownOptions options;
  final MarkdownEngine engine;
  late final StreamingMarkdownController controller =
      StreamingMarkdownController(engine: engine, options: options)
        ..addListener(_onNotify);

  /// The most settled blocks any snapshot of the stream reported.
  int maxSettled = 0;

  List<MarkdownBlockNode> _published = const <MarkdownBlockNode>[];
  final List<String> failures = <String>[];

  void _onNotify() {
    final StreamingMarkdownController c = controller;
    final int prefix = c.settledPrefixBlockCount;
    final List<MarkdownBlockNode> blocks = c.currentDocument.blocks;
    final List<MarkdownBlockNode> settled = c.settledBlocks;
    if (settled.length != prefix) {
      failures.add('$label: settledBlocks ${settled.length} vs prefix $prefix');
    }
    for (int i = 0; i < prefix; i++) {
      if (!identical(blocks[i], settled[i])) {
        failures.add('$label: block $i is not the settled block');
        break;
      }
    }
    if (prefix == 0) {
      _published = const <MarkdownBlockNode>[];
      return;
    }
    // Without a notification of 0 first, a published settled block stays.
    if (prefix < _published.length) {
      failures.add('$label: settled prefix fell to $prefix with no discard');
    }
    final int kept = prefix < _published.length ? prefix : _published.length;
    for (int i = 0; i < kept; i++) {
      if (!identical(blocks[i], _published[i])) {
        failures.add('$label: published settled block $i replaced unannounced');
        break;
      }
    }
    _published = List<MarkdownBlockNode>.of(blocks.take(prefix));
    if (prefix > maxSettled) {
      maxSettled = prefix;
    }
  }

  /// Streams [chunks], compares every [every]th snapshot and the finished
  /// document with a fresh parse, and returns the finished document. The
  /// edit after finish inserts a character at [editAt], or at the middle of
  /// the text when it is null.
  MarkdownDocument stream(
    List<String> chunks, {
    int every = 1,
    bool editAfterFinish = true,
    int? editAt,
  }) {
    debugResetStreamingCounters();
    final StringBuffer sent = StringBuffer();
    for (int i = 0; i < chunks.length; i++) {
      sent.write(chunks[i]);
      final MarkdownDocument doc = controller.append(chunks[i]);
      if (i % every == 0 || i == chunks.length - 1) {
        _compare(doc, sent.toString(), 'append $i');
      }
    }
    expect(
      debugStreamingFullParses,
      0,
      reason: '$label: a full parse before finish',
    );
    // With a block settled or an item frozen, finish parses the tail alone.
    final bool seeded =
        controller.settledPrefixBlockCount > 0 ||
        debugFrozenListItemCount(controller) > 0;
    final MarkdownDocument fin = controller.finish();
    if (seeded) {
      expect(
        debugStreamingFullParses,
        0,
        reason: '$label: finish took a full parse',
      );
    }
    final String source = sent.toString();
    _compare(fin, source, 'finish');
    // A finished document that carries a boundary table carries the one a
    // full parse records.
    if (cachedResumableBoundaries(fin) != null) {
      expect(
        boundaryRecords(cachedResumableBoundaries(fin)),
        boundaryRecords(
          cachedResumableBoundaries(engine.parse(source, options: options)),
        ),
        reason: '$label: boundary records at finish',
      );
    }
    if (editAfterFinish && source.length > 4) {
      final int at = editAt ?? source.length ~/ 2;
      final String edited = source.replaceRange(at, at, 'x');
      final IncrementalParseResult res =
          IncrementalMarkdownParser(engine: engine).parseIncremental(
            edited,
            previousDocument: fin,
            edit: MarkdownTextEdit(
              startOffset: at,
              oldEndOffset: at,
              newEndOffset: at + 1,
            ),
          );
      _compare(res.document, edited, 'edit after finish');
    }
    expect(failures, isEmpty, reason: failures.take(3).join('\n'));
    return fin;
  }

  void _compare(MarkdownDocument doc, String source, String where) {
    final String got = _facts(doc);
    final String want = _facts(engine.parse(source, options: options));
    if (got != want) {
      int p = 0;
      while (p < got.length && p < want.length && got[p] == want[p]) {
        p++;
      }
      final int from = p > 80 ? p - 80 : 0;
      fail(
        '$label $where differs from a fresh parse of ${source.length} code '
        'units at ${got.substring(from, p + 40 > got.length ? got.length : p + 40)}'
        '\n--- want ---\n'
        '${want.substring(from, p + 40 > want.length ? want.length : p + 40)}',
      );
    }
  }
}

List<String> _chunks(String source, int size) => <String>[
  for (int i = 0; i < source.length; i += size)
    source.substring(i, i + size > source.length ? source.length : i + size),
];

List<String> _equalChunks(String source, int count) => <String>[
  for (int i = 0; i < count; i++)
    source.substring(
      (i * source.length) ~/ count,
      ((i + 1) * source.length) ~/ count,
    ),
];

const Map<String, MarkdownOptions> _optionSets = <String, MarkdownOptions>{
  'D': MarkdownOptions(),
  'F': MarkdownOptions.gfm(),
  'E': MarkdownOptions.extended(),
  'G': MarkdownOptions.github(),
  'C': MarkdownOptions.githubComment(),
};

/// The stream that settles [prefix] and then appends each of [rest].
List<String> _thenAppend(String prefix, List<String> rest) => <String>[
  ..._chunks(prefix, 7),
  ...rest,
];

void main() {
  final String y30 = 'y' * 30;
  final String x80 = 'x' * 80;
  final String r40 = 'r' * 40;
  final String m50 = 'm' * 50;

  /// The corpus: each case's name, its text, and the option sets it runs
  /// under (all five when empty).
  final List<(String, String, List<String>)>
  corpus = <(String, String, List<String>)>[
    (
      'R1 title from the last definition',
      '*[HTML]: First\n\nHTML here.\n\nmore\n\n*[HTML]: Second\n',
      <String>['E'],
    ),
    (
      'R1 place from the first definition',
      '*[A]: a1\n\n*[B]: b1\n\nA B\n\npara\n\n*[A]: a2\n',
      <String>['E'],
    ),
    (
      'R1 place from a settled first definition',
      '*[A]: a1\n\nfirst\n\n*[B]: b1\n\nsecond\n\nthird\n\nA B\n\npara\n\n'
          '*[A]: a2\n',
      <String>['E'],
    ),
    (
      // Both definitions of A settle, then a later key builds the map again.
      'R1 place from the first of two settled definitions',
      '*[A]: a1\n\nx\n\n*[B]: b1\n\ny\n\n*[A]: a2\n\nz A B\n\nw\n\nv\n\n'
          '*[C]: c\n',
      <String>['E'],
    ),
    (
      'definition in a block quote after settled runs',
      'Lead.\n\nMore.\n\nUse [q].\n\nMid.\n\n> [q]: /quoted\n> text\n\nEnd [q].\n',
      <String>[],
    ),
    (
      'R1 title from the last settled definition',
      '*[K]: one\n\nfirst\n\n*[K]: two\n\nsecond\n\nthird\n\n*[Z]: zed\n\n'
          'K end.\n',
      <String>['E'],
    ),
    ('R6 bang gate', 'See ![^1].\n\nP\n\nQ\n\n[^1]: n\n', <String>[]),
    ('R6 bracket gate', 'See [^1].\n\nP\n\nQ\n\n[^1]: n\n', <String>[]),
    ('R6 link gate', 'See [a].\n\nP\n\nQ\n\n[a]: /x\n', <String>[]),
    (
      'definitions before uses',
      '[a]: /a\n[^n]: note\n\nUse [a] and[^n].\n\nAgain [a].\n',
      <String>[],
    ),
    (
      'definitions after uses, adjacent',
      'Use [a][b] and [c][].\n\n[b]: /b\n[c]: /c "C"\n\nTail.\n',
      <String>[],
    ),
    (
      'definitions all at the end',
      '# Read me\n\nSee [one], [two] and [three].\n\n## Use\n\nRun [two].\n\n[one]: /1\n[two]: /2\n[three]: /3\n',
      <String>[],
    ),
    (
      'footnotes at the end in citation order',
      'A[^a] B[^b] C[^c].\n\nMore[^a].\n\n[^a]: first\n\n[^b]: second\n\n[^c]: third\n',
      <String>[],
    ),
    (
      'footnotes at the end in reverse order',
      'A[^a].\n\nB[^b].\n\nC[^c].\n\n[^c]: third\n\n[^b]: second\n\n[^a]: first\n',
      <String>[],
    ),
    (
      'interleaved across settle boundaries',
      'P1 [l1][^f1].\n\n[l1]: /1\n\nP2 [l2][^f2] [l1].\n\n[^f1]: one\n\nP3.\n\n[l2]: /2\n\n[^f2]: two [l1]\n\nP4.\n',
      <String>[],
    ),
    (
      'settled then tail duplicate',
      '[a]: /first\n\nUse [a].\n\nMore.\n\n[a]: /second\n\nAnd [a].\n',
      <String>[],
    ),
    (
      'footnote duplicate',
      '[^a]: first\n\nUse[^a].\n\nMore.\n\n[^a]: second\n\nAnd[^a].\n',
      <String>[],
    ),
    (
      'two provisional duplicates',
      'Use [a].\n\n[a]: /one\n[a]: /two\n',
      <String>[],
    ),
    (
      'definition in a block quote',
      'Use [q].\n\nMid.\n\n> [q]: /quoted\n> text\n\nEnd [q].\n',
      <String>[],
    ),
    (
      'definition in a list item',
      'Use [li].\n\n- one\n- [li]: /item\n- three\n\nEnd [li].\n',
      <String>[],
    ),
    (
      'definition in a footnote body',
      'Use[^n] and [fb].\n\nMid.\n\n[^n]: body\n\n    [fb]: /from-body\n\nEnd [fb].\n',
      <String>[],
    ),
    (
      'definition in details',
      'Use [d].\n\n<details>\n<summary>S</summary>\n\n[d]: /in-details\n\n</details>\n\nEnd [d].\n',
      <String>['G', 'C', 'E'],
    ),
    (
      'definition in an aligned div',
      'Use [d].\n\n<div align="center">\n\n[d]: /in-div\n\n</div>\n\nEnd [d].\n',
      <String>['G', 'C'],
    ),
    (
      'flip title followed by text',
      'Use [a].\n\nMid.\n\n[a]: /u \'title\'x\n',
      <String>[],
    ),
    (
      'flip destination on the next line',
      'Use [a].\n\nMid.\n\n[a]:\n/next\n',
      <String>[],
    ),
    (
      'flip title on the next line',
      'Use [a].\n\nMid.\n\n[a]: /u\n"next title"\n',
      <String>[],
    ),
    ('flip setext underline', 'Use [a].\n\nMid.\n\n[a]: /u\n===\n', <String>[]),
    (
      'flip blank line in a title',
      'Use [a].\n\nMid.\n\n[a]: /u "one\n\ntwo"\n',
      <String>[],
    ),
    (
      'label folding and whitespace',
      'Use [ẞ  Straße] and [foo\nbar].\n\nMid.\n\n[SS straße]: /fold\n[Foo Bar]: /ws\n',
      <String>[],
    ),
    (
      'emphasis around and inside',
      '*Use [a]* and [*b*].\n\nMid.\n\n[a]: /a\n[*b*]: /b\n',
      <String>[],
    ),
    (
      'destination change of a defined label',
      '[a]: /one\n\nUse [a].\n\nMid.\n\n[a]: /two\n',
      <String>[],
    ),
    (
      'footnote citing a footnote',
      'Cite[^a].\n\nMid.\n\n[^b]: B\n\n[^a]: A cites[^b]\n',
      <String>[],
    ),
    (
      'undefined citation stays',
      'Cite[^none] and `[^code]`.\n\nMid.\n\n[^other]: O\n',
      <String>[],
    ),
    (
      'uncited body citing a key',
      'Cite[^a].\n\nMid.\n\n[^u]: U cites[^a]\n\n[^a]: A\n',
      <String>[],
    ),
    (
      'repeated citations across runs',
      'One[^a][^b].\n\nTwo[^b].\n\nThree[^a].\n\n[^b]: B\n\n[^a]: A\n',
      <String>[],
    ),
    (
      'abbreviation defined after uses',
      'The AST here.\n\nAnd AST there.\n\n*[AST]: Abstract Syntax Tree\n',
      <String>['E'],
    ),
    (
      'abbreviation in code, link and abbr',
      'Code `AST`, [AST](/AST) and <abbr>AST</abbr>.\n\nMid.\n\n*[AST]: tree\n',
      <String>['E'],
    ),
    (
      'abbreviation as a character reference',
      'The &#65;ST here.\n\nMid.\n\n*[AST]: tree\n',
      <String>['E'],
    ),
    (
      'abbreviation key extending another',
      'AST and AST tree.\n\nMid.\n\n*[AST tree]: long\n\n*[AST]: short\n',
      <String>['E'],
    ),
    (
      'headings with colliding slugs',
      '# Intro [r]\n\n# Intro x\n\nText.\n\n## Intro\n\n[r]: /r\n',
      <String>[],
    ),
    (
      'front matter then definitions',
      '---\na: 1\n---\n\nUse [a].\n\nMid.\n\n[a]: /a\n',
      <String>['E', 'G'],
    ),
    ('CR LF input', 'Use [a].\r\n\r\nMid.\r\n\r\n[a]: /crlf\r\n', <String>[]),
    ('lone CR input', 'Use [a].\r\rMid.\r\r[a]: /cr\r', <String>[]),
    (
      'R9 equal count, different kinds',
      '![<details>][i] ![<div align="center">][j]\n\nlater\n\nmore\n\n[i]: /x\n',
      <String>['G', 'C'],
    ),
    (
      'R9 equal kinds, different spans',
      '![<details>][i] ![<details>][j]\n\nlater\n\nmore\n\n[i]: /x\n',
      <String>['G', 'C'],
    ),
    (
      'R10 a split container',
      '[<details>][i]\n\nlater para\n\nmore\n\n[i]: /x\n',
      <String>['G', 'C'],
    ),
    (
      'R10 HTML block then a definition',
      '<b>\n\nUse [a].\n\nMid.\n\n[a]: /a\n',
      <String>['G', 'C'],
    ),
    (
      'a settled run and frozen items read a late label',
      'Use [a].\n\nMid.\n\n- see [a]\n- two\n- three\n- [a]: /u\n- five\n',
      <String>[],
    ),
    (
      'a late footnote between two settled citations of another key',
      'A[^a].\n\nB[^b].\n\nC[^a].\n\nD.\n\n[^b]: bee\n\n[^a]: ay\n',
      <String>[],
    ),
    (
      'a heading resolved again ahead of a colliding heading',
      '# A [foo][r]\n\n# A foo\n\nText.\n\n# A foo\n\n[r]: x\n',
      <String>[],
    ),
    (
      // A later main-body citation of `c` renumbers `b`, which only the body
      // of `a` cites.
      'footnote citing a footnote, renumbered',
      'X[^a].\n\n[^a]: A cites[^b]\n\n[^b]: B\n\n[^c]: C\n\nP\n\nY[^c].\n',
      <String>[],
    ),
    (
      // A later main-body citation of `b` moves the occurrence of the body's
      // citation of it.
      'a body citation whose occurrence moves',
      'X[^a].\n\n[^a]: A cites[^b]\n\n[^b]: B\n\nP\n\nY[^b].\n',
      <String>[],
    ),
    (
      'a footnote body reading a late label',
      'Cite[^n].\n\n[^n]: see [late]\n\nP\n\nQ\n\n[late]: /x\n',
      <String>[],
    ),
    (
      'a footnote body citing a late footnote',
      'X[^a].\n\n[^a]: A cites[^b]\n\nP\n\nQ\n\n[^b]: B\n',
      <String>[],
    ),
    (
      'a footnote body holding a late abbreviation',
      'Cite[^n].\n\n[^n]: the AST\n\nP\n\nQ\n\n*[AST]: tree\n',
      <String>['E'],
    ),
    (
      'a footnote body holding a late abbreviation as a character reference',
      'Cite[^n].\n\n[^n]: the &#65;ST\n\nP\n\nQ\n\n*[AST]: tree\n',
      <String>['E'],
    ),
    (
      'a footnote body with an undefined citation',
      'Cite[^a].\n\n[^a]: A cites[^none]\n\nP\n\nQ\n',
      <String>[],
    ),
    (
      'a renumbered citation two runs on',
      'A[^a].\n\nB[^b].\n\nC[^c].\n\nD[^c][^b].\n\n[^c]: third\n\nP\n\n'
          '[^b]: second\n\nQ\n\n[^a]: first\n',
      <String>[],
    ),
  ];

  for (final (String name, String source, List<String> sets) in corpus) {
    for (final MapEntry<String, MarkdownOptions> o in _optionSets.entries) {
      if (sets.isNotEmpty && !sets.contains(o.key)) {
        continue;
      }
      for (final MarkdownFootnoteLabelMatching matching
          in MarkdownFootnoteLabelMatching.values) {
        final MarkdownOptions options = o.value.copyWith(
          footnoteLabelMatching: matching,
        );
        test('$name under ${o.key}, ${matching.name} labels', () {
          for (final int size in <int>[1, 3, 7]) {
            _Run(
              '$name ${o.key} ${matching.name} /$size',
              options,
            ).stream(_chunks(source, size));
          }
        });
      }
    }
  }

  test('R2a the 513th abbreviation key stays paragraph text', () {
    final String keys = <String>[
      for (int i = 0; i < 512; i++) '*[K$i]: t$i',
    ].join('\n\n');
    final _Run run = _Run('R2a', const MarkdownOptions.extended());
    run.stream(
      _thenAppend('$keys\n\nK0 here.\n\nP\n\n', <String>[
        '*[EXTRA]: late\nEXTRA\n',
      ]),
      every: 200,
    );
    expect(run.maxSettled, greaterThan(0));
  });

  test('R2b a duplicate below the cap does not count', () {
    final String keys = <String>[
      for (int i = 0; i < 511; i++) '*[K$i]: t$i',
    ].join('\n\n');
    _Run('R2b', const MarkdownOptions.extended()).stream(
      _thenAppend('$keys\n\nP\n\nQ\n\n', <String>[
        '\n*[K0]: again\n\n*[NEW]: n\n\nNEW K0\n',
      ]),
      every: 200,
    );
  });

  test('R2c a duplicate at the cap stays text', () {
    final String keys = <String>[
      for (int i = 0; i < 512; i++) '*[K$i]: t$i',
    ].join('\n\n');
    _Run('R2c', const MarkdownOptions.extended()).stream(
      _thenAppend('$keys\n\nK0\n\nQ\n\n', <String>['\n*[K0]: again\n\nK0\n']),
      every: 200,
    );
  });

  test('R2d the 65,537th link label is not taken', () {
    final StringBuffer defs = StringBuffer();
    for (int i = 0; i < 65536; i++) {
      defs.writeln('[l$i]: /$i');
    }
    defs.writeln();
    const String rest =
        'P\n\n[extra]: /extra\n[l0]: /dup\n\nUse [l0] [l65535] [extra].\n';
    final _Run run = _Run(
      'R2d',
      const MarkdownOptions.gfm().copyWith(maxInputLength: 1 << 21),
    );
    run.stream(
      <String>[..._equalChunks(defs.toString(), 8), ..._chunks(rest, 9)],
      every: 100,
      editAfterFinish: false,
    );
  });

  test('R2e a run resolved again is seeded at its own start', () {
    final String keys = <String>[
      for (int i = 0; i < 600; i++) '*[Q$i]: q$i',
    ].join('\n\n');
    _Run('R2e', const MarkdownOptions.extended()).stream(
      _thenAppend('Lead [x]\n*[AB]: ab\n\nAB\n\n$keys\n\nP\n\n', <String>[
        '[x]: /u\n',
      ]),
      every: 200,
    );
    // The leading run takes its definition line again and is written in
    // place.
    expect(debugStreamingReplacedRuns, greaterThan(0));
  });

  test('R3 a budget fall re-takes a refused expansion', () {
    final MarkdownOptions options = const MarkdownOptions.gfm().copyWith(
      budgets: const MarkdownBudgets(maxOutputBytes: 100),
    );
    _Run('R3', options).stream(<String>[
      'One [a].\n\nTwo [b].\n\nThree\n\n',
      '[b]: /$y30\n\n',
      '[a]: /$x80 "t"',
      ' z\n',
    ]);
  });

  test('R3 with tokens', () {
    final MarkdownOptions options = const MarkdownOptions.gfm().copyWith(
      budgets: const MarkdownBudgets(maxTokens: 12),
    );
    _Run('R3 tokens', options).stream(<String>[
      'One [a] *e*.\n\nTwo [b] *f* *g*.\n\nThree\n\n',
      '[b]: /b\n\n',
      '[a]: /a "t"',
      ' z\n',
    ]);
  });

  test('R4 a footnote body counts after the main body', () {
    final MarkdownOptions options = const MarkdownOptions.extended().copyWith(
      budgets: const MarkdownBudgets(maxOutputBytes: 80),
    );
    _Run('R4', options).stream(<String>[
      ..._chunks('A[^n] [m].\n\n[^n]: body [r].\n\n[r]: /$r40\n\n', 5),
      '[m]: /$m50\n',
    ]);
  });

  test('R5 a footnote body streams in', () {
    final String body = List<String>.filled(40, 'word').join(' ');
    _Run('R5', const MarkdownOptions.extended()).stream(
      _chunks(
        'Cite [^n] here.\n\n- item[^n]\n- two\n- three\n\n[^n]: $body\n',
        1,
      ),
    );
  });

  test('R7a an abbreviation removed and restored with replaceText', () {
    final _Run run = _Run('R7a', const MarkdownOptions.extended());
    final StreamingMarkdownController c = run.controller;
    const String withDef =
        '*[AST]: Abstract\n\nAST one.\n\nAST two.\n\nAST three.\n\n';
    for (final String chunk in _chunks(withDef, 5)) {
      c.append(chunk);
    }
    const String without =
        'AST one.\n\nAST two.\n\nAST three.\n\nAST four.\n\n';
    MarkdownDocument doc = c.replaceText(without);
    expect(
      _facts(doc),
      _facts(run.engine.parse(without, options: run.options)),
    );
    doc = c.append('more\n\n');
    expect(
      _facts(doc),
      _facts(run.engine.parse('${without}more\n\n', options: run.options)),
    );
    final String restored = '${without}more\n\n*[AST]: Abstract\n';
    doc = c.replaceText(restored);
    expect(
      _facts(doc),
      _facts(run.engine.parse(restored, options: run.options)),
    );
    doc = c.finish();
    expect(
      _facts(doc),
      _facts(run.engine.parse(restored, options: run.options)),
    );
    expect(run.failures, isEmpty);
  });

  test('R7a an abbreviation that flips out and back in', () {
    // `*[AST]: x` followed by `===` is a heading, and text after it makes it
    // a definition again.
    _Run('R7a flip', const MarkdownOptions.extended()).stream(<String>[
      ..._chunks('AST one.\n\nAST two.\n\n', 4),
      '*[AST]: tree\n',
      '=',
      '==\n',
      'x\n\nAST end.\n',
    ]);
  });

  test('R7b frozen list items read an abbreviation', () {
    _Run('R7b abbr', const MarkdownOptions.extended()).stream(<String>[
      ..._chunks('- AST one\n- AST two\n- three\n', 3),
      '\n*[AST]: Abstract\n',
    ]);
  });

  test('R7b frozen list items read a link label', () {
    _Run('R7b link', const MarkdownOptions.gfm()).stream(<String>[
      ..._chunks('- see [a]\n- two\n', 3),
      '- [a]: /u\n- four\n',
    ]);
    // The definition's arrival joins the frozen items to the tail once; it
    // stays defined while the item holding it is frozen.
    expect(debugStreamingDefinitionDiscards, 1);
  });

  test('frozen list items citing a footnote join the tail', () {
    // The frozen items' citations leave the citation order with them, so
    // the tail parse that takes the items back registers each once.
    _Run('frozen citation', const MarkdownOptions.gfm()).stream(<String>[
      ..._chunks('[^n]: note\n\n- see [a] and[^n]\n- two\n', 3),
      '- [a]: /u\n- four\n',
    ]);
    expect(debugStreamingDefinitionDiscards, 1);
  });

  test('a body heading takes its slug after a main heading still growing', () {
    for (final String set in <String>['E', 'G']) {
      _Run('body heading $set', _optionSets[set]!).stream(<String>[
        ..._chunks('Cite[^n].\n\n[^n]: note\n\n    # Intro\n\nP\n\n# Intr', 3),
        'o\n',
      ]);
    }
  });

  test('a body heading takes its slug after a frozen item\'s heading', () {
    // The frozen item's heading is among the settled heading texts, and the
    // open list leading the active blocks holds that item too.
    for (final String set in <String>['E', 'G']) {
      _Run('frozen heading $set', _optionSets[set]!).stream(
        _chunks(
          'Cite[^n].\n\n[^n]: note\n\n    # Intro\n\nP\n\n'
          '- # Intro\n- two\n- three\n- four\n',
          3,
        ),
      );
      expect(debugStreamingFrozenListItems, greaterThan(0));
    }
  });

  test('frozen list items joining the tail leave their boundary records '
      'once', () {
    // The item's freeze took the record at the list's start; the tail parse
    // the definition sends it back to records it again.
    for (final String set in <String>['D', 'F', 'E']) {
      _Run(
        'frozen records $set',
        _optionSets[set]!,
      ).stream(<String>['-\n- [b]\n', '\n[b]:b\n', 'x\n']);
      expect(debugStreamingDefinitionDiscards, 1);
    }
  });

  test('a definition inside a frozen item stays defined', () {
    _Run('frozen definition', const MarkdownOptions.gfm()).stream(<String>[
      ..._chunks('Use [a].\n\n- one\n', 3),
      '- [a]: /u\n',
      ..._chunks('- three\n- four\n- five\n- six\n', 2),
    ]);
    // The definition's arrival resolves the run that reads it once, in
    // place; the item holding it freezes and settles with no further change.
    expect(debugStreamingReresolvedRuns, 1);
    expect(debugStreamingReplacedRuns, 1);
  });

  test('replaceText cutting inside a definition line', () {
    final _Run run = _Run('cut', const MarkdownOptions.gfm());
    final StreamingMarkdownController c = run.controller;
    for (final String chunk in _chunks(
      'Use [a].\n\nMid.\n\n[a]: /long-destination\n\nEnd.\n\nMore.\n\n',
      6,
    )) {
      c.append(chunk);
    }
    const String cut = 'Use [a].\n\nMid.\n\n[a]: /lo';
    expect(
      _facts(c.replaceText(cut)),
      _facts(run.engine.parse(cut, options: run.options)),
    );
    expect(
      _facts(c.finish()),
      _facts(run.engine.parse(cut, options: run.options)),
    );
    expect(run.failures, isEmpty);
  });

  test('replaceText rewriting a footnote body that keeps its span', () {
    final _Run run = _Run('body rewrite', const MarkdownOptions.gfm());
    final StreamingMarkdownController c = run.controller;
    for (final String chunk in _chunks(
      'Cite[^n].\n\nP\n\nQ\n\n[^n]: abc\n',
      4,
    )) {
      c.append(chunk);
    }
    const String rewritten = 'Cite[^n].\n\nP\n\nQ\n\n[^n]: xyz\n';
    expect(
      _facts(c.replaceText(rewritten)),
      _facts(run.engine.parse(rewritten, options: run.options)),
    );
    expect(
      _facts(c.finish()),
      _facts(run.engine.parse(rewritten, options: run.options)),
    );
    expect(run.failures, isEmpty);
  });

  test('an abbreviation reaches a settled cell through an unescaped pipe', () {
    // The cell's source holds `A\\|B` and its text `A|B`: the key matches
    // the text alone, and the table resolved no character the scanner
    // flags, so the key's search finds the table by the `\\|` in its
    // settled source.
    // Mutation: search the settled text for the key alone.
    final _Run run = _Run('settled pipe', const MarkdownOptions.extended());
    final MarkdownDocument fin = run.stream(
      _thenAppend('| x |\n| - |\n| A\\|B |\n\nP\n\n', <String>[
        '*[A|B]: title\n',
      ]),
    );
    expect(run.maxSettled, greaterThanOrEqualTo(2));
    expect(fin.toHtml(), contains('<abbr title="title">A|B</abbr>'));
  });

  test('an abbreviation reaches a frozen item\'s cell through an unescaped '
      'pipe', () {
    // The first item of an open list holds the table; it froze before the
    // definition arrives outside the list, so the key's search finds the
    // cell by the `\\|` in the frozen items' text.
    // Mutation: search the frozen items' text for the key alone.
    final _Run run = _Run('frozen pipe', const MarkdownOptions.extended());
    const String text =
        '- a\n\n  | x |\n  | - |\n  | A\\|B |\n\n- b\n\n- c\n\n- d\n\n'
        '*[A|B]: t\n\nz\n';
    final MarkdownDocument fin = run.stream(_equalChunks(text, 4));
    expect(run.failures, isEmpty);
    expect(fin.toHtml(), contains('<abbr title="t">A|B</abbr>'));
  });

  test('the last block of the main body settles before the definitions '
      'after it and keeps its id at finish', () {
    // A definition builds no block of the main body, so the block before it
    // is the tail's last block; it settles at the cut before the
    // definition, and finish parses the definition alone.
    // Mutation: settle only a block another block of the tail follows.
    for (final (String name, MarkdownOptions options, String text)
        in <(String, MarkdownOptions, String)>[
          (
            'footnote',
            const MarkdownOptions.gfm(),
            'See note[^fn1].\n\n```mermaid\nflowchart TD\n  P1 --> P2\n```\n\n'
                '[^fn1]:\n    ```mermaid\n    invalid_diagram_type\n    F1 --> \n',
          ),
          (
            'link',
            const MarkdownOptions.gfm(),
            'Use [a].\n\n```\ncode\n```\n\n[a]: /a\n',
          ),
          (
            'abbreviation',
            const MarkdownOptions.extended(),
            'The AST.\n\n> quoted\n\n*[AST]: Abstract Syntax Tree\n',
          ),
          (
            'one block',
            const MarkdownOptions.gfm(),
            '```\ncode\n```\n\n[^n]: note\n',
          ),
        ]) {
      final _Run run = _Run(name, options);
      final MarkdownDocument streamed = run.controller.append(text);
      final List<MarkdownBlockNode> main = run.engine
          .parse(text, options: options)
          .blocks
          .where((MarkdownBlockNode b) => b is! FootnoteSectionNode)
          .toList();
      expect(run.controller.settledPrefixBlockCount, main.length, reason: name);
      final List<String> ids = <String>[
        for (int i = 0; i < main.length; i++) streamed.blocks[i].blockId,
      ];
      final MarkdownDocument fin = run.controller.finish();
      expect(
        <String>[for (int i = 0; i < main.length; i++) fin.blocks[i].blockId],
        ids,
        reason: name,
      );
      expect(_facts(fin), _facts(run.engine.parse(text, options: options)));
      expect(run.failures, isEmpty, reason: name);
    }
  });

  test('settled text is held at most twice once a definition reads it', () {
    // A definition reaching a settled run makes the stream keep its settled
    // text; a later settle that leaves more text in the tail than it settles
    // copies its settled part instead of keeping the tail's string.
    // Mutation: always keep the tail's string as the settled segment.
    final _Run run = _Run('held text', const MarkdownOptions.gfm());
    final StreamingMarkdownController c = run.controller;
    c.append('Use [a].\n\nQ\n\n');
    expect(debugStreamingSettledTextHeld(c), 0);
    c.append('[a]: /x\n\n');
    final int keptAt = debugStreamingSettledTextHeld(c);
    expect(keptAt, greaterThan(0));
    final String long = 'L' * 400;
    final String text = 'Use [a].\n\nQ\n\n[a]: /x\n\nP\n\n$long';
    final MarkdownDocument doc = c.append('P\n\n$long');
    expect(_facts(doc), _facts(run.engine.parse(text, options: run.options)));
    final int settledEnd = text.length - long.length;
    expect(debugStreamingSettledTextHeld(c), lessThanOrEqualTo(2 * settledEnd));
    expect(run.failures, isEmpty);
  });

  test('the footnote section goes when replaceText takes its definition', () {
    // The table is empty again while the last publish resolved a section,
    // so the footnote step runs once more and drops it.
    // Mutation: skip the footnote step whenever the table is empty.
    final _Run run = _Run('section taken', const MarkdownOptions.gfm());
    final StreamingMarkdownController c = run.controller;
    for (final String chunk in _chunks(
      'Cite[^n].\n\nP\n\nQ\n\n[^n]: note',
      4,
    )) {
      c.append(chunk);
    }
    expect(c.currentDocument.footnotes, hasLength(1));
    expect(c.settledPrefixBlockCount, greaterThan(0));
    const String cut = 'Cite[^n].\n\nP\n\nQ\n\n[^n';
    expect(
      _facts(c.replaceText(cut)),
      _facts(run.engine.parse(cut, options: run.options)),
    );
    expect(run.failures, isEmpty);
  });

  test('reset forgets the footnote bodies it resolved', () {
    // Mutation: a body cache whose clear() keeps its bodies.
    const String text = 'Cite[^n].\n\nP\n\n[^n]: note\n\nQ\n';
    final _Run run = _Run('reset bodies', const MarkdownOptions.gfm());
    final StreamingMarkdownController c = run.controller;
    int resolvedOver() {
      debugResetStreamingCounters();
      for (final String chunk in _chunks(text, 5)) {
        c.append(chunk);
      }
      return debugStreamingFootnoteBodiesResolved;
    }

    final int first = resolvedOver();
    expect(first, greaterThan(0));
    c.reset();
    expect(resolvedOver(), first);
    expect(
      _facts(c.finish()),
      _facts(run.engine.parse(text, options: run.options)),
    );
  });

  test('a reset stream reads, resolves again and numbers as a new one', () {
    // A stream reset after definitions, readers, citations and kept settled
    // text streams the next text as a new controller does: the same
    // snapshots, and the same settled runs resolved again when its own late
    // definitions arrive, though the second block, which reads nothing,
    // stands where the first text's block read the label defined late.
    // Mutations: a definition table, reader index or citation order whose
    // clear() keeps what it holds, or a reset that keeps the settled text
    // segments.
    const String first =
        'Cite[^n] and [a].\n\nUse [b].\n\n*[K]: Key\n\nK here\n\n'
        '[a]: /a\n\n[^n]: note\n\nEnd one.\n\nEnd two.\n\nEnd three.\n';
    const String second =
        'Plain K.\n\nNothing here.\n\nUse [a] and [^m].\n\nMore [b].\n\n'
        '[b]: /b\n\n[^m]: m\n\nZ\n';
    const MarkdownOptions options = MarkdownOptions.extended();
    final _Run fresh = _Run('fresh', options);
    final _Run reused = _Run('reused', options);
    List<String> streamFacts(StreamingMarkdownController c) {
      debugResetStreamingCounters();
      final List<String> facts = <String>[
        for (final String chunk in _chunks(second, 9)) _facts(c.append(chunk)),
        _facts(c.finish()),
      ];
      return <String>[
        ...facts,
        'runs $debugStreamingReresolvedRuns kept $debugStreamingKeptRuns '
            'replaced $debugStreamingReplacedRuns discards '
            '$debugStreamingDefinitionDiscards',
      ];
    }

    for (final String chunk in _chunks(first, 9)) {
      reused.controller.append(chunk);
    }
    expect(reused.controller.settledPrefixBlockCount, greaterThan(4));
    expect(debugStreamingSettledTextHeld(reused.controller), greaterThan(0));
    reused.controller.reset();
    final List<String> expected = streamFacts(fresh.controller);
    expect(streamFacts(reused.controller), expected);
    expect(
      expected[expected.length - 2],
      _facts(fresh.engine.parse(second, options: options)),
    );
    expect(fresh.failures, isEmpty);
    expect(reused.failures, isEmpty);
  });

  test('replaceText unsettling a decoded block before an abbreviation', () {
    // The list holds a character reference, so its text differs from its
    // source. replaceText keeps the text before it and takes the list back,
    // since a later line could continue it; an abbreviation that then takes
    // effect searches only the blocks still settled.
    final _Run run = _Run(
      'unsettled decoded',
      const MarkdownOptions.extended(),
    );
    final StreamingMarkdownController c = run.controller;
    for (final String chunk in _chunks('A.\n\n- x &amp; y\n\nP', 3)) {
      c.append(chunk);
    }
    expect(c.settledPrefixBlockCount, 2);
    const String cut = 'A.\n\n- x &amp; y\n\n';
    expect(
      _facts(c.replaceText(cut)),
      _facts(run.engine.parse(cut, options: run.options)),
    );
    expect(c.settledPrefixBlockCount, 1);
    const String all = '$cut*[AST]: tree\n\nAST\n';
    expect(
      _facts(c.append('*[AST]: tree\n\nAST\n')),
      _facts(run.engine.parse(all, options: run.options)),
    );
    expect(
      _facts(c.finish()),
      _facts(run.engine.parse(all, options: run.options)),
    );
    expect(run.failures, isEmpty);
  });

  test('append after finish with a definition change', () {
    final _Run run = _Run('after finish', const MarkdownOptions.gfm());
    final StreamingMarkdownController c = run.controller;
    for (final String chunk in _chunks('Use [a].\n\nMid.\n\n', 4)) {
      c.append(chunk);
    }
    c.finish();
    const String all = 'Use [a].\n\nMid.\n\n[a]: /late\n';
    expect(
      _facts(c.append('[a]: /late\n')),
      _facts(run.engine.parse(all, options: run.options)),
    );
    expect(
      _facts(c.finish()),
      _facts(run.engine.parse(all, options: run.options)),
    );
    expect(run.failures, isEmpty);
  });

  test('the last block before a block-budget stop stays in the tail', () {
    // A tail parse that took a definition and stopped at maxBlocks leaves
    // the refused text after its last block: that text is left out, not a
    // definition, so the last block keeps waiting for the block after it.
    // Mutation: settle the last block before any text after it when the
    // parse took a definition, whether or not the parse stopped.
    final MarkdownOptions options = const MarkdownOptions.gfm().copyWith(
      budgets: const MarkdownBudgets(maxBlocks: 2),
    );
    for (final String text in <String>[
      '[a]: /a\n\nOne [a].\n\nTwo.\n\nThree.\n',
      '[a]: /a\n\nOne.\n\n- x\n- y\n\nThree.\n',
    ]) {
      for (final int size in <int>[1, 3, 7, text.length]) {
        final String why = '$text in chunks of $size';
        final _Run run = _Run('stop $size', options);
        final StreamingMarkdownController c = run.controller;
        final StringBuffer sent = StringBuffer();
        for (final String chunk in _chunks(text, size)) {
          sent.write(chunk);
          expect(
            _facts(c.append(chunk)),
            _facts(run.engine.parse(sent.toString(), options: options)),
            reason: why,
          );
          expect(c.settledPrefixBlockCount, 0, reason: why);
        }
        final MarkdownDocument fin = c.finish();
        expect(_facts(fin), _facts(run.engine.parse(text, options: options)));
        expect(fin.blocks, hasLength(1), reason: why);
        expect(fin.omittedRest, isNotNull, reason: why);
        expect(run.failures, isEmpty, reason: why);
      }
    }
  });

  test('maxBlocks with a definition after the stop line', () {
    final MarkdownOptions options = const MarkdownOptions.gfm().copyWith(
      budgets: const MarkdownBudgets(maxBlocks: 3),
    );
    _Run('stop', options).stream(
      _chunks('Use [a].\n\nTwo.\n\nThree.\n\nFour.\n\n[a]: /after-stop\n', 4),
    );
  });

  test('the medium document streams in 200 chunks and settles', () {
    final _Run run = _Run('medium', const MarkdownOptions.gfm());
    run.stream(_equalChunks(mediumDefinitionsDocument(), 200));
    expect(run.maxSettled, greaterThan(0));
  });

  test('the medium document under extended options', () {
    final _Run run = _Run('medium E', const MarkdownOptions.extended());
    run.stream(_equalChunks(mediumDefinitionsDocument(), 200));
    expect(run.maxSettled, greaterThan(0));
  });

  test('the ten-fold document streams in 200 chunks and settles', () {
    final _Run run = _Run('ten-fold', const MarkdownOptions.gfm());
    run.stream(
      _equalChunks(mediumDefinitionsDocument(copies: 10), 200),
      every: 10,
    );
    expect(run.maxSettled, greaterThan(0));
  });

  group('a settled run a definition reaches', () {
    /// Streams [texts] first, then replaces the buffer with each later text
    /// of [texts], comparing each document and the finished one with a
    /// fresh parse.
    void replaceEach(
      String label,
      MarkdownOptions options,
      List<String> texts, {
      int chunk = 4,
    }) {
      final _Run run = _Run(label, options);
      final StreamingMarkdownController c = run.controller;
      for (final String piece in _chunks(texts.first, chunk)) {
        c.append(piece);
      }
      expect(
        _facts(c.currentDocument),
        _facts(run.engine.parse(texts.first, options: options)),
      );
      for (final String text in texts.skip(1)) {
        expect(
          _facts(c.replaceText(text)),
          _facts(run.engine.parse(text, options: options)),
        );
      }
      expect(
        _facts(c.finish()),
        _facts(run.engine.parse(texts.last, options: options)),
      );
      expect(run.failures, isEmpty);
    }

    test('whose definition is rewritten to a destination as long', () {
      // The run reads the same label and spends the same bytes each time:
      // only the destination it consumed tells the resolutions apart. The
      // first text arrives whole, so the run settles reading `/one`.
      const String base = 'Use [a].\n\nMid.\n\nMore.\n\n';
      replaceEach('equal length', const MarkdownOptions.gfm(), <String>[
        '$base[a]: /one\n',
        '$base[a]: /two\n',
        '$base[a]: /one\n',
      ], chunk: 1 << 20);
    });

    test('moves the footnote numbers of a later run', () {
      // `c` cited twice gives way to `b` and `e` cited once each: the run's
      // budget use is unchanged, and `d`, cited after it, takes number 3.
      const String base =
          '[^d]: dd\n\nR [^b] [^c] [^c] [^e].\n\nS [^d].\n\nMid.\n\n';
      replaceEach('moved numbers', const MarkdownOptions.gfm(), <String>[
        '$base[^c]: cc\n',
        '$base[^b]: bb\n\n[^e]: ee\n',
      ]);
    });

    /// Streams [settled] in small chunks, then appends [change], and
    /// returns the settled blocks before the change, the document after it
    /// and the settled counts listeners saw during the change.
    ({
      List<MarkdownBlockNode> before,
      MarkdownDocument after,
      List<int> counts,
      _Run run,
    })
    change(String label, MarkdownOptions options, String settled, String add) {
      final _Run run = _Run(label, options);
      final StreamingMarkdownController c = run.controller;
      for (final String chunk in _chunks(settled, 4)) {
        c.append(chunk);
      }
      final List<MarkdownBlockNode> before = List<MarkdownBlockNode>.of(
        c.settledBlocks,
      );
      final MarkdownDocument published = c.currentDocument;
      // A reader has taken the published headings' slugs.
      published.outline;
      final List<int> counts = <int>[];
      void onNotify() => counts.add(c.settledPrefixBlockCount);
      c.addListener(onNotify);
      debugResetStreamingCounters();
      final MarkdownDocument after = c.append(add);
      c.removeListener(onNotify);
      expect(
        _facts(after),
        _facts(run.engine.parse('$settled$add', options: options)),
      );
      // A document published before the change still holds its blocks.
      for (int i = 0; i < before.length; i++) {
        expect(identical(published.blocks[i], before[i]), isTrue);
      }
      expect(run.failures, isEmpty);
      return (before: before, after: after, counts: counts, run: run);
    }

    test('is written in place and keeps its block id', () {
      final r = change(
        'in place',
        const MarkdownOptions.gfm(),
        'Use [a] here.\n\nMid.\n\nMore.\n\n',
        '[a]: /late\n',
      );
      expect(r.before, hasLength(greaterThanOrEqualTo(2)));
      final MarkdownBlockNode was = r.before[0];
      final MarkdownBlockNode now = r.after.blocks[0];
      expect(identical(now, was), isFalse);
      expect(now.blockId, was.blockId);
      expect(debugStreamingReresolvedRuns, 1);
      expect(debugStreamingReplacedRuns, 1);
      // A published settled block changed: the discard pair announces it.
      expect(r.counts.first, 0);
    });

    test('keeps the ids of the blocks nested in it', () {
      final r = change(
        'nested ids',
        const MarkdownOptions.gfm(),
        '- one [a]\n- two\n  - deep [a]\n\nMid.\n\nMore.\n\n',
        '[a]: /late\n',
      );
      final ListNode was = r.before[0] as ListNode;
      final ListNode now = r.after.blocks[0] as ListNode;
      expect(identical(now, was), isFalse);
      expect(now.blockId, was.blockId);
      expect(
        <String>[for (final ListItemNode i in now.items) i.blockId],
        <String>[for (final ListItemNode i in was.items) i.blockId],
      );
      final ListNode wasInner = was.items[1].children[1] as ListNode;
      final ListNode nowInner = now.items[1].children[1] as ListNode;
      expect(nowInner.blockId, wasInner.blockId);
      expect(nowInner.items[0].blockId, wasInner.items[0].blockId);
    });

    test('whose reads return what they returned is kept unannounced', () {
      // The key lies only in a code span, so the run's resolution applies
      // nothing and its blocks stay.
      final r = change(
        'kept',
        const MarkdownOptions.extended(),
        'Code `AST` only.\n\nMid.\n\nMore.\n\n',
        '*[AST]: tree\n\nAST after.\n\n- one\n- two',
      );
      expect(debugStreamingReresolvedRuns, 1);
      expect(debugStreamingKeptRuns, 1);
      expect(debugStreamingReplacedRuns, 0);
      expect(debugStreamingDefinitionDiscards, 0);
      for (int i = 0; i < r.before.length; i++) {
        expect(identical(r.after.blocks[i], r.before[i]), isTrue);
      }
      expect(r.counts, isNot(contains(0)));
      // After a kept run the blocks the stream settles count toward the
      // block budget as in a full parse.
      const String settled = 'Code `AST` only.\n\nMid.\n\nMore.\n\n';
      _Run(
        'kept then budget',
        const MarkdownOptions.extended().copyWith(
          budgets: const MarkdownBudgets(maxBlocks: 8),
        ),
      ).stream(<String>[
        ..._chunks(settled, 4),
        '*[AST]: tree\n\nAST',
        ..._chunks('\n\nB1\n\nB2\n\nB3\n\nB4\n\nB5\n\nB6\n\nB7\n\nB8\n\n', 4),
      ]);
      expect(debugStreamingKeptRuns, 1);
    });

    test('whose top-level kinds change equals a fresh parse', () {
      // Defining `i` turns the first image's alt text from a details
      // container into text: the same block count, other kinds.
      const MarkdownOptions options = MarkdownOptions.github();
      const String settled =
          '![<details>][i] ![<div align="center">][j]\n\nlater\n\nmore\n\n';
      final MarkdownEngine engine = MarkdownEngine(defaultOptions: options);
      final List<MarkdownBlockNode> without = engine
          .parse(settled, options: options)
          .blocks;
      final List<MarkdownBlockNode> with_ = engine
          .parse('$settled[i]: /x\n', options: options)
          .blocks;
      expect(with_.length, without.length);
      expect(
        <Type>[for (final MarkdownBlockNode b in with_) b.runtimeType],
        isNot(<Type>[for (final MarkdownBlockNode b in without) b.runtimeType]),
      );
      change('kinds', options, settled, '[i]: /x\n');
      // The raw `<details>` the undefined reference leaves in the first
      // paragraph stays open to the end of the document, so the stream is
      // off base after it and nothing settles: the definition reaches no
      // settled run, and the document equals a fresh parse.
      expect(debugStreamingReresolvedRuns, 0);
      expect(debugStreamingReplacedRuns, 0);
      expect(debugStreamingDefinitionDiscards, 0);
    });

    test('whose top-level spans change equals a fresh parse', () {
      const MarkdownOptions options = MarkdownOptions.github();
      const String settled =
          '![<details>][i] ![<details>][j]\n\nlater\n\nmore\n\n';
      final MarkdownEngine engine = MarkdownEngine(defaultOptions: options);
      final List<MarkdownBlockNode> without = engine
          .parse(settled, options: options)
          .blocks;
      final List<MarkdownBlockNode> with_ = engine
          .parse('$settled[i]: /x\n', options: options)
          .blocks;
      expect(with_.length, without.length);
      expect(
        <Type>[for (final MarkdownBlockNode b in with_) b.runtimeType],
        <Type>[for (final MarkdownBlockNode b in without) b.runtimeType],
      );
      expect(
        <SourceSpan>[for (final MarkdownBlockNode b in with_) b.span],
        isNot(<SourceSpan>[for (final MarkdownBlockNode b in without) b.span]),
      );
      change('spans', options, settled, '[i]: /x\n');
      // As above: the open `<details>` keeps the first paragraph in the
      // tail, so no settled run is parsed again.
      expect(debugStreamingReresolvedRuns, 0);
      expect(debugStreamingReplacedRuns, 0);
      expect(debugStreamingDefinitionDiscards, 0);
    });

    // A raw `<a href>` or `<b>` left open keeps the stream off base: the
    // paragraph after it settles inside the run, fed to it through the fold
    // cursor. A definition that turns its full reference into a link
    // changes what the paragraph feeds (a link under an open `a` is fed as
    // tokens), so the state after it changes and the stream parses again
    // from that run. Fed in chunks of five, the definition completing
    // inside one. Mutation: write the run resolved again in place without
    // the fold's state after it (red: the file view's document once the
    // definition completes differs from a full parse, and the counts).
    for (final (String name, String open) in <(String, String)>[
      ('an open raw <a>', '<a href="u">'),
      ('an open <b>', '<b>'),
    ]) {
      test('under $name is parsed again from the run', () {
        const MarkdownOptions options = MarkdownOptions.github();
        final String settled = '$open\n\n[x][y]\n\nmore\n\n';
        final _Run run = _Run(name, options);
        run.stream(_chunks('$settled[y]: /z\n\nafter\n', 5));
        expect(run.maxSettled, greaterThan(0));
        // The destination grows across chunks: each change reaches the run.
        expect(debugStreamingReresolvedRuns, greaterThan(0));
        expect(debugStreamingReplacedRuns, 0);
        expect(debugStreamingDefinitionDiscards, greaterThan(0));
      });
    }

    // One definition change writes a settled paragraph at base in place,
    // then reaches a later settled run it cannot write in place and parses
    // again from that run: the settled fold-layer nodes from that run on go
    // with it, the paragraph's written in place before them staying. Fed
    // one block per chunk and at other cuts, under both presets.
    // Mutation: keep every settled fold-layer node when the cut falls past
    // the boundary the in-place write rolled the cursor back to (red: the
    // stale div node, and the stale footnote number).
    for (final (String preset, MarkdownOptions options)
        in <(String, MarkdownOptions)>[
          ('G', const MarkdownOptions.github()),
          ('C', const MarkdownOptions.githubComment()),
        ]) {
      for (final (String name, String source) in <(String, String)>[
        (
          'a reference in a later div',
          '<div>\n\na\n\n</div>\n\n[x][y]\n\n<div>\n\n[x][y]\n\n</div>\n\n'
              '[x][y]\n\n[y]: /z\n',
        ),
        (
          'a later footnote number',
          '<div>\n\na\n\n</div>\n\nt[^1] u[^2]\n\nv[^2]\n\n[^2]: two\n\n'
              '[^1]: one\n',
        ),
      ]) {
        test('written in place, then $name parsed again ($preset)', () {
          final List<String> blocks = <String>[
            for (final String block in source.split('\n\n'))
              block.endsWith('\n') ? block : '$block\n\n',
          ];
          expect(blocks.join(), source);
          final _Run byBlock = _Run('$name by block', options);
          byBlock.stream(blocks);
          expect(byBlock.maxSettled, greaterThan(0));
          expect(debugStreamingReresolvedRuns, greaterThan(0));
          for (final int count in <int>[5, 7, 13]) {
            _Run(
              '$name in $count',
              options,
            ).stream(_equalChunks(source, count));
          }
          _Run('$name by character', options).stream(_chunks(source, 1));
        });
      }
    }

    test('renumbers a later run in place', () {
      // `c` cited twice gives way to `b` and `e` cited once each, so the run
      // citing them uses what it used; `d`, cited in the run after it, which
      // reads no changed label, takes number 3.
      const String base =
          '[^d]: dd\n\nR [^b] [^c] [^c] [^e].\n\nS [^d].\n\nMid.\n\n'
          'More.\n\n';
      const MarkdownOptions options = MarkdownOptions.gfm();
      final _Run run = _Run('renumbered', options);
      final StreamingMarkdownController c = run.controller;
      for (final String chunk in _chunks('$base[^c]: cc\n', 4)) {
        c.append(chunk);
      }
      final List<MarkdownBlockNode> before = List<MarkdownBlockNode>.of(
        c.settledBlocks,
      );
      expect(before, hasLength(greaterThanOrEqualTo(3)));
      final List<int> counts = <int>[];
      c.addListener(() => counts.add(c.settledPrefixBlockCount));
      debugResetStreamingCounters();
      const String text = '$base[^b]: bb\n\n[^e]: ee\n';
      final MarkdownDocument doc = c.replaceText(text);
      expect(_facts(doc), _facts(run.engine.parse(text, options: options)));
      expect(debugStreamingDefinitionDiscards, 0);
      expect(debugStreamingReresolvedRuns, 2);
      expect(debugStreamingReplacedRuns, 2);
      expect(doc.blocks[1].blockId, before[1].blockId);
      expect(identical(doc.blocks[2], before[2]), isTrue);
      expect(counts.first, 0);
      expect(
        _facts(c.finish()),
        _facts(run.engine.parse(text, options: options)),
      );
      expect(run.failures, isEmpty);
    });

    test('renumbers the citations of frozen list items', () {
      // The frozen items cite `c`, whose number moves when `b` is defined:
      // they join the tail, and the run before them is written in place.
      _Run('frozen renumbered', const MarkdownOptions.gfm()).stream(<String>[
        ..._chunks('B[^b].\n\n[^c]: third\n\n- see[^c]\n- two\n- three\n', 3),
        '- [^b]: second\n- five\n',
      ]);
      expect(debugStreamingReplacedRuns, greaterThan(0));
    });

    group('whose budget use changes', () {
      final String a38 = 'a' * 38;
      final String a39 = 'a' * 39;
      final String b19 = 'b' * 19;
      final String b29 = 'b' * 29;
      MarkdownOptions bytes(int limit) => const MarkdownOptions.gfm().copyWith(
        budgets: MarkdownBudgets(maxOutputBytes: limit),
      );

      test('keeps the runs after it when no limit is reached', () {
        final r = change(
          'use kept after',
          const MarkdownOptions.gfm(),
          'Use [a] here.\n\nMid.\n\nMore.\n\n',
          '[a]: /late\n',
        );
        expect(identical(r.after.blocks[1], r.before[1]), isTrue);
        expect(debugStreamingDefinitionDiscards, 0);
        expect(debugStreamingReplacedRuns, 1);
      });

      test('parses again from the block whose total passes a limit', () {
        // `a` takes 40 bytes in the first run: `b`'s 20 do not fit in
        // the third, and the run between them keeps its blocks.
        final r = change(
          'rise',
          bytes(50),
          '[b]: /$b19\n\nOne [a].\n\nMid.\n\nTwo [b].\n\nThree.\n\nFour.\n\n',
          '[a]: /$a39\n',
        );
        expect(r.before, hasLength(greaterThanOrEqualTo(4)));
        expect(r.after.blocks[0].blockId, r.before[0].blockId);
        expect(identical(r.after.blocks[1], r.before[1]), isTrue);
        expect(identical(r.after.blocks[2], r.before[2]), isFalse);
        expect(r.after.blocks[2].toPlainText(), 'Two [b].');
        expect(debugStreamingDefinitionDiscards, 1);
      });

      test('parses again from the block whose token total reaches the '
          'limit', () {
        // `y` stops being a definition: the first run's tokens rise from 5
        // to 8, and the third, 5 tokens from 9, stops at the limit of 13.
        final r = change(
          'token rise',
          const MarkdownOptions.gfm().copyWith(
            budgets: const MarkdownBudgets(maxTokens: 13),
          ),
          'One [x][y].\n\nMid.\n\nTwo *p*.\n\nThree.\n\n[y]: /y "t"',
          ' z\n',
        );
        expect(r.before, hasLength(greaterThanOrEqualTo(3)));
        expect(r.after.blocks[0].blockId, r.before[0].blockId);
        expect(identical(r.after.blocks[1], r.before[1]), isTrue);
        expect(identical(r.after.blocks[2], r.before[2]), isFalse);
        expect(debugStreamingDefinitionDiscards, 1);
      });

      test('parses again from the first refused block after a fall', () {
        // `a` stops being a definition: the first run spends nothing, and
        // the third, which refused `b`, takes it.
        final r = change(
          'fall',
          bytes(50),
          'One [a].\n\nMid.\n\nTwo [b].\n\nThree.\n\nFour.\n\n'
              '[b]: /$b19\n\n[a]: /$a39 "t"',
          ' z\n',
        );
        expect(r.after.blocks[0].blockId, r.before[0].blockId);
        expect(identical(r.after.blocks[1], r.before[1]), isTrue);
        expect(identical(r.after.blocks[2], r.before[2]), isFalse);
        expect(r.after.blocks[2].toPlainText(), 'Two b.');
        expect(debugStreamingDefinitionDiscards, 1);
      });

      test('counts toward the blocks after it one below a limit', () {
        // `a` and `b` take 59 of 60 bytes, so the run citing `b` keeps its
        // blocks, and `c`'s 2 bytes later on do not fit.
        const String rest = 'Five [c].\n\nSix.\n\nSeven.\n\n';
        final String settled =
            '[b]: /$b19\n\nOne [a].\n\nTwo [b].\n\nThree.\n\nFour.\n\n';
        final r = change('one below', bytes(60), settled, '[a]: /$a38\n\n');
        expect(identical(r.after.blocks[1], r.before[1]), isTrue);
        expect(debugStreamingDefinitionDiscards, 0);
        final MarkdownDocument fin = _Run('one below', bytes(60)).stream(
          <String>[
            ..._chunks(settled, 4),
            '[a]: /$a38\n\n',
            ..._chunks(rest, 4),
            '[c]: /c\n',
          ],
        );
        expect(fin.blocks[1].toPlainText(), 'Two b.');
        expect(fin.blocks[4].toPlainText(), 'Five [c].');
      });

      test('counts toward the blocks after it one below a token limit', () {
        // The first run settles reading `y`, then `y` stops being a
        // definition: its tokens rise from 5 to 8, the blocks after it stay
        // below the limit of 20 and keep theirs, and the block after them
        // starts one below it and stops after its first token.
        const String settled =
            'One [x][y].\n\nTwo *p*.\n\nThree.\n\nFour.\n\n[y]: /y "t"';
        final _Run run = _Run(
          'token one below',
          const MarkdownOptions.gfm().copyWith(
            budgets: const MarkdownBudgets(maxTokens: 20),
          ),
        );
        final MarkdownDocument fin = run.stream(<String>[
          settled,
          ' z\n\n',
          ..._chunks('Five *a* *b* *c*.\n\nSix.\n\nSeven.\n\n', 4),
        ]);
        expect(debugStreamingReplacedRuns, 1);
        expect(debugStreamingDefinitionDiscards, 0);
        expect(fin.blocks[5].toPlainText(), 'Five *a* *b* *c*.');
      });

      test('leaves the finished boundary table a full parse records', () {
        final _Run run = _Run('finish table', const MarkdownOptions.gfm());
        final MarkdownDocument fin = run.stream(<String>[
          ..._chunks('Use [a] here.\n\nMid.\n\nMore.\n\nLast.\n\n', 4),
          '[a]: /late\n',
        ]);
        expect(cachedResumableBoundaries(fin), isNotNull);
        expect(debugStreamingDefinitionDiscards, 0);
      });

      test('reaches frozen list items whose total passes a limit, and their '
          'refusal after a fall', () {
        final _Run run = _Run('frozen budget', bytes(60));
        run.stream(<String>[
          ..._chunks(
            '[b]: /$b29\n\nOne [a].\n\n- two [b]\n- three\n- four\n',
            3,
          ),
          '- [a]: /$a39 "t"',
          ' z\n- six\n',
        ]);
        expect(debugStreamingFrozenListItems, greaterThan(0));
      });

      test('reaches frozen list items whose token total reaches the '
          'limit', () {
        // `y` stops being a definition: the first run's tokens rise by 3,
        // and the frozen items' total after them reaches the limit of 15.
        _Run(
          'frozen token budget',
          const MarkdownOptions.gfm().copyWith(
            budgets: const MarkdownBudgets(maxTokens: 15),
          ),
        ).stream(<String>[
          ..._chunks('One [x][y].\n\n- two *p* **q**\n- three\n- four\n', 3),
          ..._chunks('- [y]: /y "t"', 3),
          ' z\n- six *r*\n',
        ]);
        expect(debugStreamingFrozenListItems, greaterThan(0));
      });

      test('leaves a finished document whose settled block refused an '
          'expansion without a table', () {
        // The second heading refused `r`'s expansion when it settled, and
        // the edit inside it parses in full, as an edit of a full parse
        // that hit a budget does.
        final _Run run = _Run(
          'refused at finish',
          const MarkdownOptions.extended().copyWith(
            budgets: const MarkdownBudgets(maxOutputBytes: 37),
          ),
        );
        final MarkdownDocument fin = run.stream(<String>[
          '\nTwo [b] and *e*.\n\n\n#',
          ' A [foo][r]\n\n# ',
          'A [foo]',
          '[',
          'r]\n',
          '\n[',
          'r]: /rrrr',
          'rrrr',
          'rr',
          'rrrr',
          'rrrr',
          'r',
          '\n\nC',
          'ite[',
          '^n] and[^m].\n\n',
        ], editAt: 31);
        expect(cachedResumableBoundaries(fin), isNull);
      });

      test('keeps frozen list items below a limit and counts their totals '
          'on', () {
        // `a` adds 20 bytes before the frozen items, which stay: their 20
        // and the run's 20 leave 20, so `c`'s 21 after the list do not fit.
        final String a19 = 'a' * 19;
        final String c20 = 'c' * 20;
        final MarkdownDocument fin = _Run('frozen totals', bytes(60))
            .stream(<String>[
              ..._chunks(
                '[b]: /$b19\n\nOne [a].\n\n- two [b]\n- three\n- four\n',
                3,
              ),
              '- [a]: /$a19\n',
              '\nFive [c].\n\nSix.\n\n',
              '[c]: /$c20\n',
            ]);
        expect(fin.blocks[2].toPlainText(), 'Five [c].');
        expect(debugStreamingFrozenListItems, greaterThan(0));
        expect(debugStreamingReplacedRuns, greaterThan(0));
        expect(debugStreamingDefinitionDiscards, 0);
      });

      test('reaches a list whose frozen items refused after a fall', () {
        // The list's frozen items refused `b` behind the first run's 40
        // bytes; a shorter title for `A` leaves room for it, and the list
        // settled with the refusal of its frozen items.
        final String t40 = 't' * 40;
        final r = change(
          'frozen refusal settled',
          const MarkdownOptions.extended().copyWith(
            budgets: const MarkdownBudgets(maxOutputBytes: 50),
          ),
          '[b]: /$b19\n\n*[A]: $t40\n\nOne A.\n\n- two [b]\n- three\n'
              '- four\n\nAfter.\n\nMore.\n\n',
          '*[A]: s\n',
        );
        expect(r.before[1], isA<ListNode>());
        expect(r.before[1].toPlainText(), contains('two [b]'));
        expect(r.after.blocks[1].toPlainText(), contains('two b'));
      });
    });

    group('whose heading text changes', () {
      test('is written in place and moves the slugs after it', () {
        final r = change(
          'slugs',
          const MarkdownOptions.gfm(),
          '# A [foo][r]\n\n# A foo\n\nText.\n\n# A foo\n\nMore.\n\nEnd.\n\n',
          '[r]: x\n',
        );
        expect(r.after.blocks[0].blockId, r.before[0].blockId);
        expect(r.after.blocks[1].blockId, r.before[1].blockId);
        expect(identical(r.after.blocks[2], r.before[2]), isTrue);
        expect(debugStreamingDefinitionDiscards, 0);
        expect(
          <String>[for (final MarkdownOutlineItem o in r.after.outline) o.slug],
          <String>['a-foo', 'a-foo-1', 'a-foo-2'],
        );
      });

      test('moves the slug of a frozen list item', () {
        _Run('frozen slug', const MarkdownOptions.gfm()).stream(<String>[
          ..._chunks('# A [foo][r]\n\n- # A foo\n- two\n- three\n', 3),
          '- [r]: x\n- five\n',
        ]);
        expect(debugStreamingFrozenListItems, greaterThan(0));
      });
    });
  });

  group('footnote bodies', () {
    /// Streams [prefix] in small chunks and returns the run.
    _Run streamed(String label, MarkdownOptions options, String prefix) {
      final _Run run = _Run(label, options);
      for (final String chunk in _chunks(prefix, 4)) {
        run.controller.append(chunk);
      }
      return run;
    }

    test('are kept while the main body grows', () {
      const String prefix =
          'Cite[^n] and [r].\n\n[^n]: note [r]\n\n[r]: /r\n\n';
      final _Run run = streamed('kept', const MarkdownOptions.gfm(), prefix);
      final List<MarkdownBlockNode> body =
          run.controller.currentDocument.footnotes.single.children;
      debugResetStreamingCounters();
      final StringBuffer text = StringBuffer(prefix);
      for (int i = 0; i < 30; i++) {
        final String para = 'Paragraph $i with *emphasis* and [r].\n\n';
        text.write(para);
        for (final String chunk in _chunks(para, 5)) {
          run.controller.append(chunk);
        }
      }
      final MarkdownDocument doc = run.controller.currentDocument;
      expect(
        _facts(doc),
        _facts(run.engine.parse(text.toString(), options: run.options)),
      );
      expect(debugStreamingFootnoteBodiesResolved, 0);
      expect(identical(doc.footnotes.single.children, body), isTrue);
      expect(run.failures, isEmpty);
    });

    test('keep their blocks when only a reference count changes', () {
      const String prefix = 'Cite[^n].\n\n[^n]: note\n\nP\n\n';
      final _Run run = streamed('count', const MarkdownOptions.gfm(), prefix);
      final FootnoteDefinitionNode was =
          run.controller.currentDocument.footnotes.single;
      debugResetStreamingCounters();
      final MarkdownDocument doc = run.controller.append('Again[^n].\n');
      expect(
        _facts(doc),
        _facts(run.engine.parse('${prefix}Again[^n].\n', options: run.options)),
      );
      final FootnoteDefinitionNode now = doc.footnotes.single;
      expect(now.referenceCount, 2);
      expect(was.referenceCount, 1);
      expect(identical(now.children, was.children), isTrue);
      expect(debugStreamingFootnoteBodiesResolved, 0);
      expect(run.failures, isEmpty);
    });

    test('keep their definition when nothing they show changed', () {
      const String prefix = 'Cite[^n].\n\n[^n]: note\n\nP\n\n';
      final _Run run = streamed('same', const MarkdownOptions.gfm(), prefix);
      final FootnoteDefinitionNode was =
          run.controller.currentDocument.footnotes.single;
      final MarkdownDocument doc = run.controller.append('More text.\n');
      expect(identical(doc.footnotes.single, was), isTrue);
    });

    test('count their use toward the bodies after them', () {
      // `a`'s body takes its link and is kept on every later step; `b`'s
      // refuses its link once `a`'s use is counted, and is resolved again.
      final MarkdownOptions options = const MarkdownOptions.gfm().copyWith(
        budgets: const MarkdownBudgets(maxOutputBytes: 40),
      );
      final String r25 = 'r' * 25;
      final String s25 = 's' * 25;
      _Run('use order', options).stream(
        _chunks(
          'A[^a][^b].\n\n[^a]: [r]\n\n[^b]: [s]\n\n[r]: /$r25\n\n'
          '[s]: /$s25\n\nP\n\nQ\n\nR\n',
          4,
        ),
      );
    });

    test('are resolved again when a budget leaves no headroom', () {
      // The main body's use rises past what the body's own use leaves of
      // the limit: the body is resolved again and refuses its link.
      final MarkdownOptions options = const MarkdownOptions.extended().copyWith(
        budgets: const MarkdownBudgets(maxOutputBytes: 80),
      );
      final String r40 = 'r' * 40;
      final String prefix = 'A[^n] [m].\n\n[^n]: body [r].\n\n[r]: /$r40\n\n';
      final _Run run = streamed('headroom', options, prefix);
      debugResetStreamingCounters();
      final String all = '$prefix[m]: /${'m' * 50}\n';
      final MarkdownDocument doc = run.controller.append('[m]: /${'m' * 50}\n');
      expect(_facts(doc), _facts(run.engine.parse(all, options: options)));
      expect(debugStreamingFootnoteBodiesResolved, 1);
    });
  });
}
