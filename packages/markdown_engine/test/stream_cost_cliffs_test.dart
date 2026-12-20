import 'dart:typed_data';

import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/block_parser.dart'
    show Phase1Result, ReusableNormalizedBlockParser, normalizeMarkdownSource;
import 'package:markdown_engine/src/document.dart';
import 'package:markdown_engine/src/html_block_parser.dart'
    show countFoldSourceUnits;
import 'package:markdown_engine/src/html_fold.dart' show countFoldWalkedBlocks;
import 'package:markdown_engine/src/resolution_log.dart';
import 'package:markdown_engine/src/resumable_boundaries.dart'
    show ResumableBoundaryTable;
import 'package:markdown_engine/src/streaming.dart';
import 'package:test/test.dart';

import '../../../tool/src/benchmark_workloads.dart'
    show buildStrayBoldBlockDocument;
import 'support/medium_document.dart';
import 'support/streamed_table_oracle.dart';

const MarkdownEngine _defaultEngine = MarkdownEngine();

typedef _MathListCase = ({List<String> chunks, List<Type> nonMathTypes});
typedef _MathFenceCase = ({List<String> chunks, List<Type> expected});
const MarkdownEngine _gfmEngine = MarkdownEngine(
  defaultOptions: MarkdownOptions.gfm(),
);

String _buildBody(int sections) {
  final StringBuffer sb = StringBuffer();
  for (int i = 0; i < sections; i++) {
    sb
      ..write('## Sec $i\n\n')
      ..write('Prose paragraph $i line one.\nProse line two.\n\n')
      ..write('- item a $i\n- item b $i\n\n')
      ..write('> quote $i text\n\n')
      ..write('```dart\nx = $i;\n```\n\n')
      ..write('Closing note $i\nline two.\n\n');
  }
  return sb.toString();
}

void _expectM1(StreamingMarkdownController c, String why) {
  expect(c.currentDocument.source, c.buffer, reason: '$why: source');
  final String? norm = debugStreamingNormalizedText(c);
  if (norm != null) {
    expect(
      norm,
      normalizeMarkdownSource(c.buffer),
      reason: '$why: normalized text',
    );
  }
}

void _expectEqualsFull(
  MarkdownDocument streamed,
  MarkdownDocument full,
  String why,
) {
  expect(
    streamed.blocks.map((MarkdownBlockNode b) => b.runtimeType).toList(),
    full.blocks.map((MarkdownBlockNode b) => b.runtimeType).toList(),
    reason: '$why: block types',
  );
  expect(streamed.toHtml(), full.toHtml(), reason: '$why: html');
  final String diff = finishedDocumentDifference(streamed, full);
  expect(diff, isEmpty, reason: '$why: $diff');
}

void _expectMidStreamPrefixMatchesFull(
  StreamingMarkdownController c,
  MarkdownDocument fullAtChunk,
  MarkdownOptions opts,
  String why, {
  MarkdownDocument? fullFinal,
}) {
  _expectM1(c, why);
  final HtmlRenderer htmlRenderer = HtmlRenderer(options: opts);
  final int prefix = c.settledPrefixBlockCount;
  expect(
    prefix,
    lessThanOrEqualTo(fullAtChunk.blocks.length),
    reason: '$why: settled prefix length vs mid',
  );
  if (fullFinal != null) {
    expect(
      prefix,
      lessThanOrEqualTo(fullFinal.blocks.length),
      reason: '$why: settled prefix length vs final',
    );
  }
  for (int b = 0; b < prefix; b++) {
    final MarkdownBlockNode sb = c.settledBlocks[b];
    final MarkdownBlockNode mb = fullAtChunk.blocks[b];
    expect(
      sb.runtimeType,
      mb.runtimeType,
      reason: '$why: settled[$b] type vs mid',
    );
    expect(sb.span, mb.span, reason: '$why: settled[$b] span vs mid');
    expect(
      sb.contentHash,
      mb.contentHash,
      reason: '$why: settled[$b] hash vs mid',
    );
    expect(
      htmlRenderer.render(<MarkdownBlockNode>[sb]),
      htmlRenderer.render(<MarkdownBlockNode>[mb]),
      reason: '$why: settled[$b] html vs mid',
    );
    if (fullFinal != null) {
      final MarkdownBlockNode fb = fullFinal.blocks[b];
      expect(
        sb.runtimeType,
        fb.runtimeType,
        reason: '$why: settled[$b] type vs final',
      );
      expect(sb.span, fb.span, reason: '$why: settled[$b] span vs final');
      expect(
        sb.contentHash,
        fb.contentHash,
        reason: '$why: settled[$b] hash vs final',
      );
      expect(
        htmlRenderer.render(<MarkdownBlockNode>[sb]),
        htmlRenderer.render(<MarkdownBlockNode>[fb]),
        reason: '$why: settled[$b] html vs final',
      );
    }
  }

  final int frozen = debugFrozenListItemCount(c);
  if (frozen > 0) {
    expect(
      prefix,
      lessThan(c.currentDocument.blocks.length),
      reason: '$why: active list slot',
    );
    expect(
      c.currentDocument.blocks[prefix],
      isA<ListNode>(),
      reason: '$why: stream active list type',
    );
    final ListNode streamList = c.currentDocument.blocks[prefix] as ListNode;
    expect(
      prefix,
      lessThan(fullAtChunk.blocks.length),
      reason: '$why: mid list slot',
    );
    expect(
      fullAtChunk.blocks[prefix],
      isA<ListNode>(),
      reason: '$why: mid list type',
    );
    final ListNode midList = fullAtChunk.blocks[prefix] as ListNode;
    expect(
      midList.items.length,
      greaterThanOrEqualTo(frozen),
      reason: '$why: mid list item count',
    );
    ListNode? finList;
    if (fullFinal != null) {
      expect(
        prefix,
        lessThan(fullFinal.blocks.length),
        reason: '$why: final list slot',
      );
      expect(
        fullFinal.blocks[prefix],
        isA<ListNode>(),
        reason: '$why: final list type',
      );
      finList = fullFinal.blocks[prefix] as ListNode;
      expect(
        finList.items.length,
        greaterThanOrEqualTo(frozen),
        reason: '$why: final list item count',
      );
    }
    for (int j = 0; j < frozen; j++) {
      final ListItemNode si = streamList.items[j];
      final ListItemNode mi = midList.items[j];
      expect(si.span, mi.span, reason: '$why: frozen[$j] span vs mid');
      expect(
        si.taskState,
        mi.taskState,
        reason: '$why: frozen[$j] task vs mid',
      );
      expect(
        si.contentHash,
        mi.contentHash,
        reason: '$why: frozen[$j] hash vs mid',
      );
      expect(
        si.children.map((MarkdownBlockNode ch) => ch.runtimeType).toList(),
        mi.children.map((MarkdownBlockNode ch) => ch.runtimeType).toList(),
        reason: '$why: frozen[$j] child types vs mid',
      );
      expect(
        htmlRenderer.render(<MarkdownBlockNode>[si]),
        htmlRenderer.render(<MarkdownBlockNode>[mi]),
        reason: '$why: frozen[$j] html vs mid',
      );
      if (finList != null) {
        final ListItemNode fi = finList.items[j];
        expect(si.span, fi.span, reason: '$why: frozen[$j] span vs final');
        expect(
          si.taskState,
          fi.taskState,
          reason: '$why: frozen[$j] task vs final',
        );
        expect(
          si.contentHash,
          fi.contentHash,
          reason: '$why: frozen[$j] hash vs final',
        );
        expect(
          si.children.map((MarkdownBlockNode ch) => ch.runtimeType).toList(),
          fi.children.map((MarkdownBlockNode ch) => ch.runtimeType).toList(),
          reason: '$why: frozen[$j] child types vs final',
        );
        expect(
          htmlRenderer.render(<MarkdownBlockNode>[si]),
          htmlRenderer.render(<MarkdownBlockNode>[fi]),
          reason: '$why: frozen[$j] html vs final',
        );
      }
    }
  }
}

void _expectChunkedStreamParity(
  List<String> chunks,
  MarkdownOptions options,
  String why, {
  List<Type>? expectedBlockTypes,
}) {
  final MarkdownEngine eng = MarkdownEngine(defaultOptions: options);
  final String fullSource = chunks.join();
  final MarkdownDocument fullFinal = eng.parse(fullSource);
  if (expectedBlockTypes != null) {
    expect(
      fullFinal.blocks.map((MarkdownBlockNode b) => b.runtimeType).toList(),
      expectedBlockTypes,
      reason: '$why: expected full block types',
    );
  }

  final StreamingMarkdownController c = StreamingMarkdownController(
    options: options,
  );
  int prevPrefix = 0;
  int discardSignals = 0;
  c.addListener(() {
    final int cur = c.settledPrefixBlockCount;
    if (cur == 0 && prevPrefix > 0) {
      discardSignals++;
    }
    prevPrefix = cur;
  });

  for (int idx = 0; idx < chunks.length; idx++) {
    c.append(chunks[idx]);
    expect(discardSignals, 0, reason: '$why: unexpected discard at chunk $idx');
    _expectMidStreamPrefixMatchesFull(
      c,
      eng.parse(c.buffer),
      options,
      '$why chunk $idx',
      fullFinal: fullFinal,
    );
  }

  final MarkdownDocument finished = c.finish();
  expect(discardSignals, 0, reason: '$why: unexpected discard at finish');
  _expectEqualsFull(finished, fullFinal, '$why finish');
  _expectOneChunkAndLineByLine(
    fullSource,
    options,
    why,
    expectedBlockTypes: expectedBlockTypes,
  );
}

void _expectOneChunkAndLineByLine(
  String source,
  MarkdownOptions options,
  String why, {
  List<Type>? expectedBlockTypes,
}) {
  final MarkdownEngine eng = MarkdownEngine(defaultOptions: options);
  final MarkdownDocument full = eng.parse(source);
  if (expectedBlockTypes != null) {
    expect(
      full.blocks.map((MarkdownBlockNode b) => b.runtimeType).toList(),
      expectedBlockTypes,
      reason: '$why: expected full block types',
    );
  }

  final StreamingMarkdownController one = StreamingMarkdownController(
    options: options,
  );
  one.append(source);
  _expectM1(one, '$why one-chunk before finish');
  final MarkdownDocument finOne = one.finish();
  _expectEqualsFull(finOne, full, '$why one-chunk');

  final StreamingMarkdownController lines = StreamingMarkdownController(
    options: options,
  );
  int cursor = 0;
  while (cursor < source.length) {
    final int nl = source.indexOf('\n', cursor);
    final int end = nl == -1 ? source.length : nl + 1;
    lines.append(source.substring(cursor, end));
    _expectM1(lines, '$why line-by-line at $end');
    cursor = end;
  }
  final MarkdownDocument finLines = lines.finish();
  _expectEqualsFull(finLines, full, '$why line-by-line');
}

void _expectExactBoundaryTable(
  MarkdownDocument streamed,
  MarkdownDocument full,
  String why,
) {
  final ResumableBoundaryTable? table = cachedResumableBoundaries(streamed);
  expect(table, isNotNull, reason: '$why: expected boundary table');
  expect(
    recordDiff(
      boundaryRecords(table),
      boundaryRecords(cachedResumableBoundaries(full)),
    ),
    isEmpty,
    reason: '$why: boundary records',
  );
  expect(
    documentTotalBlockCount(streamed),
    documentTotalBlockCount(full),
    reason: '$why: totalBlockCount',
  );
  expect(
    documentInlineTokenCount(streamed),
    documentInlineTokenCount(full),
    reason: '$why: inlineTokenCount',
  );
  expect(
    documentExpandedOutputBytes(streamed),
    documentExpandedOutputBytes(full),
    reason: '$why: expandedOutputBytes',
  );
}

int _measureMedianList(int n, int runs, MarkdownOptions options) {
  final List<int> samples = <int>[];
  for (int r = 0; r < runs; r++) {
    final Stopwatch sw = Stopwatch()..start();
    final StreamingMarkdownController c = StreamingMarkdownController(
      options: options,
    );
    for (int i = 0; i < n; i++) {
      c.append('- a\n');
    }
    c.finish();
    sw.stop();
    samples.add(sw.elapsedMicroseconds);
  }
  samples.sort();
  return samples[samples.length >> 1];
}

void main() {
  test('cliff1-heading-no-blank-settles-group-and-cutb-boundaries', () {
    final String body1x = _buildBody(208);
    final String doc1x = '# Title\nintro line\n\n$body1x';
    debugResetStreamingCounters();
    final StreamingMarkdownController c1 = StreamingMarkdownController();
    int prevUnits = 0;
    for (int i = 0; i < doc1x.length; i += 12) {
      final int end = i + 12 < doc1x.length ? i + 12 : doc1x.length;
      c1.append(doc1x.substring(i, end));
      final int delta = debugStreamingTailParseUnits - prevUnits;
      expect(delta, lessThanOrEqualTo(512), reason: 'chunk at $i');
      prevUnits = debugStreamingTailParseUnits;
    }
    expect(c1.settledBlockCount, greaterThanOrEqualTo(1249));
    expect(debugStreamingFullParses, 0);
    expect(debugStreamingTailParseUnits, lessThan(350000));
    _expectM1(c1, '1x before finish');
    final MarkdownDocument fin1 = c1.finish();
    expect(debugStreamingFullParses, 0);
    final MarkdownDocument full1 = _defaultEngine.parse(doc1x);
    _expectEqualsFull(fin1, full1, '1x body(208)');
    _expectExactBoundaryTable(fin1, full1, '1x body(208)');

    final String doc6x =
        '# Title\nintro line\n\n$body1x$body1x$body1x$body1x$body1x$body1x';
    debugResetStreamingCounters();
    final StreamingMarkdownController c6 = StreamingMarkdownController();
    for (int i = 0; i < doc6x.length; i += 12) {
      final int end = i + 12 < doc6x.length ? i + 12 : doc6x.length;
      c6.append(doc6x.substring(i, end));
    }
    expect(c6.settledBlockCount, greaterThanOrEqualTo(7489));
    expect(debugStreamingFullParses, 0);
    expect(debugStreamingTailParseUnits, lessThan(2100000));
    final MarkdownDocument fin6 = c6.finish();
    expect(debugStreamingFullParses, 0);
    final MarkdownDocument full6 = _defaultEngine.parse(doc6x);
    _expectEqualsFull(fin6, full6, '6x body(208)');
    _expectExactBoundaryTable(fin6, full6, '6x body(208)');

    // Cut B followed by multi-blank-line run preserves boundary (11, 4).
    final StreamingMarkdownController ch = StreamingMarkdownController();
    ch.append('# H1\n# H2\n');
    expect(ch.settledBlockCount, 1);
    ch.append('\n\npara\n');
    final MarkdownDocument finH = ch.finish();
    final MarkdownDocument fullH = _defaultEngine.parse(ch.buffer);
    _expectEqualsFull(finH, fullH, '# H1 / # H2 / blank run');
    _expectExactBoundaryTable(finH, fullH, '# H1 / # H2 / blank run');
    final List<List<int>> recs = boundaryRecords(
      cachedResumableBoundaries(finH),
    );
    expect(
      recs.any((List<int> r) => r[0] == 11 && r[1] == 4),
      isTrue,
      reason: 'expected boundary (11, 4) in $recs',
    );

    // First valid cut past i == 0: breaking on !valid at i == 0 settles 0.
    final StreamingMarkdownController cNonZero = StreamingMarkdownController(
      options: const MarkdownOptions(),
    );
    cNonZero.append('\$\$ a\n# H\n\npara\n');
    expect(cNonZero.settledBlockCount, 2);
    final MarkdownDocument finNonZero = cNonZero.finish();
    final MarkdownDocument fullNonZero = _defaultEngine.parse(cNonZero.buffer);
    _expectEqualsFull(finNonZero, fullNonZero, 'first valid cut at i == 1');
    _expectExactBoundaryTable(
      finNonZero,
      fullNonZero,
      'first valid cut at i == 1',
    );

    final StreamingMarkdownController cFmNbsp = StreamingMarkdownController(
      options: const MarkdownOptions(),
    );
    cFmNbsp.append('---\nk: v\n---\n\u00A0\n# H\n\npara\n');
    expect(cFmNbsp.settledBlockCount, 3);
    expect(
      cFmNbsp.settledBlocks
          .map((MarkdownBlockNode b) => b.runtimeType)
          .toList(),
      <Type>[FrontmatterNode, ParagraphNode, HeadingNode],
    );
    _expectEqualsFull(
      cFmNbsp.finish(),
      _defaultEngine.parse(cFmNbsp.buffer),
      'frontmatter + nbsp + heading group cut at i == 1',
    );

    // Seeded tail parse starting past horizon after a non-blank boundary:
    // hardcoding afterBlank: true records a spurious boundary at '- b\n'.
    final StreamingMarkdownController cNonBlankSeed =
        StreamingMarkdownController(options: const MarkdownOptions());
    cNonBlankSeed.append('# H1\n- a\n- b\n');
    expect(cNonBlankSeed.settledBlockCount, 1);
    expect(debugFrozenListItemCount(cNonBlankSeed), 1);
    final MarkdownDocument finSeed = cNonBlankSeed.finish();
    final MarkdownDocument fullSeed = _defaultEngine.parse(
      cNonBlankSeed.buffer,
    );
    _expectEqualsFull(finSeed, fullSeed, 'non-blank tail seed');
    _expectExactBoundaryTable(finSeed, fullSeed, 'non-blank tail seed');
  });

  test('cliff1-whitespace-blank-line-settles-and-preserves-indent', () {
    const String indentDoc = '# Title\n  \t \n    indented code\n\npara\n';
    final StreamingMarkdownController c = StreamingMarkdownController();
    bool sawSettledHeadingBeforePara = false;
    for (int i = 0; i < indentDoc.length; i += 3) {
      final int end = i + 3 < indentDoc.length ? i + 3 : indentDoc.length;
      c.append(indentDoc.substring(i, end));
      _expectM1(c, 'offset $end');
      if (end < indentDoc.indexOf('para') && c.settledBlockCount >= 1) {
        sawSettledHeadingBeforePara = true;
      }
    }
    expect(sawSettledHeadingBeforePara, isTrue);
    expect(c.settledBlockCount, 2);
    final MarkdownDocument fin = c.finish();
    final MarkdownDocument full = _defaultEngine.parse(indentDoc);
    _expectEqualsFull(fin, full, 'whitespace blank + indented code');
    _expectExactBoundaryTable(fin, full, 'whitespace blank + indented code');
    expect(fin.blocks[1], isA<CodeBlockNode>());
    final CodeBlockNode code = fin.blocks[1] as CodeBlockNode;
    expect(code.isFenced, isFalse);
    expect(code.literal, 'indented code\n');

    final String wsBodyDoc = '# Title\n  \nintro\n\n${_buildBody(208)}';
    debugResetStreamingCounters();
    final StreamingMarkdownController c2 = StreamingMarkdownController();
    for (int i = 0; i < wsBodyDoc.length; i += 12) {
      final int end = i + 12 < wsBodyDoc.length ? i + 12 : wsBodyDoc.length;
      c2.append(wsBodyDoc.substring(i, end));
    }
    expect(c2.settledBlockCount, greaterThanOrEqualTo(1249));
    expect(debugStreamingFullParses, 0);
    expect(debugStreamingTailParseUnits, lessThan(350000));
    final MarkdownDocument fin2 = c2.finish();
    final MarkdownDocument full2 = _defaultEngine.parse(wsBodyDoc);
    _expectEqualsFull(fin2, full2, 'ws blank 1x body');
    _expectExactBoundaryTable(fin2, full2, 'ws blank 1x body');
  });

  test('cliff1-zero-blank-open-fence-enables-fast-code', () {
    debugResetStreamingCounters();
    final StreamingMarkdownController c = StreamingMarkdownController();
    c.append('# Title\n');
    c.append('```python\n');
    expect(c.settledBlockCount, 1);
    expect(debugStreamingTailParses, 2);
    for (int i = 0; i < 500; i++) {
      c.append('x = 1\n');
    }
    expect(c.settledBlockCount, 1);
    expect(debugStreamingTailParses, 2);
    expect(debugStreamingFullParses, 0);
    expect(debugStreamingTailParseUnits, lessThanOrEqualTo(64));

    c.append('```\n');
    expect(debugStreamingTailParses, 3);
    final MarkdownDocument fin = c.finish();
    expect(debugStreamingFullParses, 0);
    final MarkdownDocument full = _defaultEngine.parse(c.buffer);
    _expectEqualsFull(fin, full, 'zero-blank open fence');
    _expectExactBoundaryTable(fin, full, 'zero-blank open fence');
  });

  test('cliff1-para-before-open-fence-and-list-settles', () {
    debugResetStreamingCounters();
    final StreamingMarkdownController cCode = StreamingMarkdownController();
    cCode.append('Here is code:\n');
    cCode.append('```js\n');
    expect(cCode.settledBlockCount, 1);
    expect(cCode.settledBlocks.single, isA<ParagraphNode>());
    expect(debugStreamingTailParses, 2);
    for (int i = 0; i < 200; i++) {
      cCode.append('const v$i = $i;\n');
    }
    expect(debugStreamingTailParses, 2);
    final MarkdownDocument finCode = cCode.finish();
    expect(debugStreamingFullParses, 0);
    _expectEqualsFull(finCode, _defaultEngine.parse(cCode.buffer), 'para+code');

    debugResetStreamingCounters();
    final StreamingMarkdownController cList = StreamingMarkdownController();
    cList.append('Here are items:\n');
    cList.append('- a\n');
    expect(cList.settledBlockCount, 1);
    expect(cList.settledBlocks.single, isA<ParagraphNode>());
    for (int i = 0; i < 500; i++) {
      cList.append('- item $i\n');
    }
    expect(cList.settledBlockCount, 1);
    expect(debugFrozenListItemCount(cList), 500);
    expect(debugStreamingFullParses, 0);
    final MarkdownDocument finList = cList.finish();
    expect(debugStreamingFullParses, 0);
    _expectEqualsFull(finList, _defaultEngine.parse(cList.buffer), 'para+list');
  });

  test('cliff1-yaml-unclosed-opener-and-nbsp-line-budget', () {
    debugResetStreamingCounters();
    final StreamingMarkdownController c = StreamingMarkdownController();
    c.append('---\ntitle: x\n\n');
    expect(c.settledBlockCount, 1);
    for (int i = 0; i < 100; i++) {
      c.append('## Section $i\n\nBody text $i.\n\n');
    }
    expect(c.settledBlockCount, greaterThanOrEqualTo(2));
    expect(
      debugStreamingCloserScanUnits,
      lessThanOrEqualTo(normalizeMarkdownSource(c.buffer).length),
    );
    final List<int> prefixes = <int>[];
    c.addListener(() => prefixes.add(c.settledPrefixBlockCount));
    c.append('---\n\nbody\n');
    expect(debugStreamingRestarts, 1);
    expect(prefixes, <int>[0, 1]);
    final MarkdownDocument fin = c.finish();
    final MarkdownDocument full = _defaultEngine.parse(c.buffer);
    _expectEqualsFull(fin, full, 'yaml unclosed then closed');
    _expectExactBoundaryTable(fin, full, 'yaml unclosed then closed');

    // Unterminated line 2 withholds settling and watch until '\n' arrives.
    debugResetStreamingCounters();
    final StreamingMarkdownController c2 = StreamingMarkdownController();
    c2.append('---\ntitle');
    expect(c2.settledBlockCount, 0);
    expect(debugStreamingCloserScanUnits, 0);
    c2.append('\n');
    expect(c2.settledBlockCount, 1);
    c2.append('more: y\n');
    expect(debugStreamingCloserScanUnits, greaterThan(0));
    _expectEqualsFull(c2.finish(), _defaultEngine.parse(c2.buffer), 'line 2');

    // Closed frontmatter and U+00A0 paragraph settle on Cut B before `# H`.
    final StreamingMarkdownController c3 = StreamingMarkdownController();
    c3.append('---\nk: v\n---\n\u00A0\n# H\n');
    expect(c3.settledBlockCount, 2);
    expect(
      c3.settledBlocks.map((MarkdownBlockNode b) => b.runtimeType).toList(),
      <Type>[FrontmatterNode, ParagraphNode],
    );
    c3.append('\np\n');
    expect(c3.settledBlockCount, 3);
    expect(debugStreamingBudgetUse(c3).blocksOpened, 3);
    final MarkdownDocument fin3 = c3.finish();
    expect(
      fin3.blocks.map((MarkdownBlockNode b) => b.runtimeType).toList(),
      <Type>[FrontmatterNode, ParagraphNode, HeadingNode, ParagraphNode],
    );
    final MarkdownDocument full3 = _defaultEngine.parse(c3.buffer);
    _expectEqualsFull(fin3, full3, 'frontmatter + nbsp line');
    expect(documentTotalBlockCount(full3), 3);
  });

  test('cliff1-table-unterminated-delimiter-hazard', () {
    for (final MarkdownOptions opts in <MarkdownOptions>[
      const MarkdownOptions(),
      const MarkdownOptions.gfm(),
    ]) {
      final MarkdownEngine eng = MarkdownEngine(defaultOptions: opts);
      final StreamingMarkdownController c1 = StreamingMarkdownController(
        options: opts,
      );
      c1.append('Hello\n| a | b |\n| --- | --- |');
      expect(c1.settledBlockCount, 0);
      c1.append(' x\n');
      expect(c1.currentDocument.blocks.length, 1);
      expect(c1.currentDocument.blocks.single, isA<ParagraphNode>());
      _expectEqualsFull(
        c1.finish(),
        eng.parse(c1.buffer),
        'reverted delimiter',
      );

      final StreamingMarkdownController c2 = StreamingMarkdownController(
        options: opts,
      );
      c2.append('Hello\n| a | b |\n| --- | --- |');
      expect(c2.settledBlockCount, 0);
      c2.append('\n| 1 | 2 |\n');
      expect(c2.settledBlockCount, 1);
      expect(c2.currentDocument.blocks.length, 2);
      expect(c2.currentDocument.blocks[0], isA<ParagraphNode>());
      expect(c2.currentDocument.blocks[1], isA<TableNode>());
      _expectEqualsFull(c2.finish(), eng.parse(c2.buffer), 'confirmed table');
    }
  });

  test(
    'cliff1-math-lookahead-hazards-append-replaceText-and-adjacent-coalescing',
    () {
      const MarkdownOptions mathOpts = MarkdownOptions();
      final MarkdownEngine mathEng = const MarkdownEngine(
        defaultOptions: mathOpts,
      );

      // (a) Unclosed math lookahead across heading then closed.
      final StreamingMarkdownController ca = StreamingMarkdownController(
        options: mathOpts,
      );
      ca.append('\$\$ a\n# H\n');
      expect(ca.settledBlockCount, 0);
      ca.append('\$\$\n');
      expect(ca.currentDocument.blocks.single, isA<MathBlockNode>());
      _expectEqualsFull(ca.finish(), mathEng.parse(ca.buffer), 'math (a)');

      // Unterminated blank line keeps unbounded hazard.
      final StreamingMarkdownController caBlank = StreamingMarkdownController(
        options: mathOpts,
      );
      caBlank.append('\$\$ a\n# H\n  ');
      expect(caBlank.settledBlockCount, 0);
      caBlank.append('x\n\$\$\n');
      expect(caBlank.currentDocument.blocks.single, isA<MathBlockNode>());
      _expectEqualsFull(
        caBlank.finish(),
        mathEng.parse(caBlank.buffer),
        'math unterminated blank',
      );

      // (b) Terminated blank aborts lookahead; settles past abortEnd.
      final StreamingMarkdownController cb = StreamingMarkdownController(
        options: mathOpts,
      );
      cb.append('\$\$ a\n# H\n');
      expect(cb.settledBlockCount, 0);
      cb.append('\n');
      expect(cb.settledBlockCount, 0);
      cb.append('Next\n');
      expect(cb.settledBlockCount, 2);
      _expectEqualsFull(cb.finish(), mathEng.parse(cb.buffer), 'math (b)');

      // (c) Retained replaceText across aborted math lookahead.
      final StreamingMarkdownController cc1 = StreamingMarkdownController(
        options: mathOpts,
      );
      cc1.append('Hello\n\$\$ a\n# H1\n# H2\n\n');
      expect(cc1.settledBlockCount, 0);
      cc1.replaceText('Hello\n\$\$ a\n# H1\n\$\$\n');
      expect(cc1.currentDocument.blocks.length, 2);
      expect(cc1.currentDocument.blocks[0], isA<ParagraphNode>());
      expect(cc1.currentDocument.blocks[1], isA<MathBlockNode>());
      _expectEqualsFull(cc1.finish(), mathEng.parse(cc1.buffer), 'math (c1)');

      final StreamingMarkdownController cc2 = StreamingMarkdownController(
        options: mathOpts,
      );
      cc2.append('> \$\$ a\n> line\n# H1\n');
      expect(cc2.settledBlockCount, 0);
      cc2.replaceText('> \$\$ a\n> line\n> \$\$\n');
      _expectEqualsFull(cc2.finish(), mathEng.parse(cc2.buffer), 'math (c2)');

      final StreamingMarkdownController cc3 = StreamingMarkdownController(
        options: mathOpts,
      );
      cc3.append('\$\$ a\n- item\n\nNext\n');
      expect(cc3.settledBlockCount, 2);
      cc3.replaceText('\$\$ a\n- item\n\n- item2\n');
      cc3.replaceText('\$\$ a\n\$\$\n');
      expect(cc3.currentDocument.blocks.single, isA<MathBlockNode>());
      _expectEqualsFull(cc3.finish(), mathEng.parse(cc3.buffer), 'math (c3)');

      final StreamingMarkdownController cc4 = StreamingMarkdownController(
        options: mathOpts,
      );
      cc4.append('\$\$ a\n# H\n- item\n\nNext\n');
      expect(cc4.settledBlockCount, 3);
      cc4.replaceText('\$\$ a\n# H\n- item\n\n- item2\n');
      cc4.replaceText('\$\$ a\n# H\n\$\$\n');
      expect(cc4.currentDocument.blocks.single, isA<MathBlockNode>());
      _expectEqualsFull(cc4.finish(), mathEng.parse(cc4.buffer), 'math (c4)');

      // (d) Unterminated closing $$ / \] vs bare $$ opener.
      final StreamingMarkdownController cd1 = StreamingMarkdownController(
        options: mathOpts,
      );
      cd1.append('Hello\n\$\$ a\nb\n\$\$');
      expect(cd1.settledBlockCount, 0);
      cd1.append(' x\n');
      expect(cd1.currentDocument.blocks.single, isA<ParagraphNode>());
      _expectEqualsFull(cd1.finish(), mathEng.parse(cd1.buffer), 'math (d1)');

      final StreamingMarkdownController cd2 = StreamingMarkdownController(
        options: mathOpts,
      );
      cd2.append('Hello\n\\[\na\n\\]');
      expect(cd2.settledBlockCount, 0);
      cd2.append(' x\n');
      expect(cd2.currentDocument.blocks.single, isA<ParagraphNode>());
      _expectEqualsFull(cd2.finish(), mathEng.parse(cd2.buffer), 'math (d2)');

      final StreamingMarkdownController cd3 = StreamingMarkdownController(
        options: mathOpts,
      );
      cd3.append('Hello\n\$\$\na\n\$\$');
      cd3.append(' x\n');
      expect(cd3.currentDocument.blocks.length, 2);
      expect(cd3.currentDocument.blocks[0], isA<ParagraphNode>());
      expect(cd3.currentDocument.blocks[1], isA<MathBlockNode>());
      _expectEqualsFull(cd3.finish(), mathEng.parse(cd3.buffer), 'math (d3)');

      // (e) Adjacent aborted math intervals (< vs <= coalescing).
      debugResetStreamingCounters();
      final StreamingMarkdownController ce1 = StreamingMarkdownController(
        options: mathOpts,
      );
      for (int i = 0; i < 500; i++) {
        ce1.append('\$\$ $i\n\n');
      }
      expect(ce1.settledBlockCount, 499);
      ce1.append('\$\$ tail');
      expect(ce1.settledBlockCount, 500);
      expect(debugStreamingTailParseUnits, lessThan(20000));
      _expectEqualsFull(ce1.finish(), mathEng.parse(ce1.buffer), 'math (e1)');

      debugResetStreamingCounters();
      final StreamingMarkdownController ce50 = StreamingMarkdownController(
        options: mathOpts,
      );
      for (int batch = 0; batch < 10; batch++) {
        final StringBuffer sb = StringBuffer();
        for (int j = 0; j < 50; j++) {
          sb.write('\$\$ ${batch * 50 + j}\n\n');
        }
        ce50.append(sb.toString());
      }
      expect(ce50.settledBlockCount, 499);
      ce50.append('\$\$ tail');
      expect(ce50.settledBlockCount, 500);
      expect(debugStreamingTailParseUnits, lessThan(20000));
      _expectEqualsFull(
        ce50.finish(),
        mathEng.parse(ce50.buffer),
        'math (e50)',
      );

      // Under gfm() (math: false), $$ a\n# H\n settles immediately on Cut B.
      const MarkdownOptions gfmOpts = MarkdownOptions.gfm();
      final StreamingMarkdownController cg = StreamingMarkdownController(
        options: gfmOpts,
      );
      cg.append('\$\$ a\n# H\n');
      expect(cg.settledBlockCount, 1);
      cg.append('\$\$\n');
      expect(cg.currentDocument.blocks.length, 3);
      _expectEqualsFull(
        cg.finish(),
        _gfmEngine.parse(cg.buffer),
        'gfm math off',
      );
    },
  );

  test('cliff1-empty-ordered-item-unterminated-digit-hazard', () {
    const MarkdownOptions opts = MarkdownOptions();
    final StreamingMarkdownController c1 = StreamingMarkdownController(
      options: opts,
    );
    c1.append('1.\n2');
    expect(c1.currentDocument.blocks.length, 2);
    expect(c1.settledBlockCount, 0);
    c1.append('. b\n');
    expect(c1.currentDocument.blocks.length, 1);
    final ListNode list = c1.currentDocument.blocks.single as ListNode;
    expect(list.ordered, isTrue);
    expect(list.items.length, 2);
    _expectEqualsFull(c1.finish(), _defaultEngine.parse(c1.buffer), 'merged');

    final StreamingMarkdownController c2 = StreamingMarkdownController(
      options: opts,
    );
    c2.append('1.\n2');
    expect(c2.settledBlockCount, 0);
    c2.append('\n');
    expect(c2.settledBlockCount, 1);
    expect(c2.currentDocument.blocks.length, 2);
    expect(c2.currentDocument.blocks[0], isA<ListNode>());
    expect(c2.currentDocument.blocks[1], isA<ParagraphNode>());
    _expectEqualsFull(c2.finish(), _defaultEngine.parse(c2.buffer), 'settled');
  });

  test('cliff1-html-container-figure-trailing-and-deflist-deferral', () {
    const MarkdownOptions opts = MarkdownOptions();

    // (a) <details> defers until closed and followed by blank line. The
    // <summary> line makes the closed block a DetailsBlockNode; without it the
    // lines stay HtmlBlockNodes, which defer while detailsBlocks is on.
    final StreamingMarkdownController ca = StreamingMarkdownController(
      options: opts,
    );
    ca.append('<details>\n<summary>T</summary>\n\nbody\n');
    expect(ca.settledBlockCount, 0);
    ca.append('</details>\n\nNext\n');
    expect(ca.settledBlockCount, 1);
    expect(ca.settledBlocks.single, isA<DetailsBlockNode>());
    _expectEqualsFull(ca.finish(), _defaultEngine.parse(ca.buffer), 'details');

    // (b) <figure> with trailing text does not settle on Cut B.
    final StreamingMarkdownController cb = StreamingMarkdownController(
      options: opts,
    );
    cb.append('<figure>\n<img src="x">\n</figure>\ntrailing\n');
    expect(cb.settledBlockCount, 0);
    cb.append('**not bold**\n\n');
    final MarkdownDocument finB = cb.finish();
    final MarkdownDocument fullB = _defaultEngine.parse(cb.buffer);
    _expectEqualsFull(finB, fullB, 'figure trailing html');
    expect(finB.blocks.length, 2);
    expect(finB.blocks[0], isA<FigureBlockNode>());
    expect(finB.blocks[1], isA<HtmlBlockNode>());
    expect(finB.toHtml().contains('<strong>'), isFalse);

    // (c) DefinitionListNode defers and keeps exact maxBlocks parity.
    for (final int maxB in <int>[2, 3, 4, 5]) {
      final MarkdownOptions bOpts = MarkdownOptions(
        budgets: MarkdownBudgets(maxBlocks: maxB),
      );
      final MarkdownEngine bEng = MarkdownEngine(defaultOptions: bOpts);
      for (final List<String> chunks in <List<String>>[
        <String>['Term\n: def 1\n', '# H\n'],
        <String>['Term\n: def 1\n\n', '    code\n', '\n# H\n'],
      ]) {
        final StreamingMarkdownController cd = StreamingMarkdownController(
          options: bOpts,
        );
        for (final String ch in chunks) {
          cd.append(ch);
          expect(cd.settledBlockCount, 0);
        }
        _expectEqualsFull(cd.finish(), bEng.parse(cd.buffer), 'deflist $maxB');
      }
    }
  });

  test('cliff1-replaceText-unsettled-reopenable-chain', () {
    // (a) Cut B open-ended paragraph before fence unsettles on replaceText.
    final StreamingMarkdownController ca = StreamingMarkdownController();
    ca.append('Here is code:\n```py\nx\n');
    expect(ca.settledBlockCount, 1);
    final List<int> seenA = <int>[];
    ca.addListener(() => seenA.add(ca.settledPrefixBlockCount));
    ca.replaceText('Here is code:\nmore prose\n\n# Next\n');
    expect(seenA, <int>[0, 1]);
    expect(ca.settledBlocks.single, isA<ParagraphNode>());
    _expectEqualsFull(
      ca.finish(),
      _defaultEngine.parse(ca.buffer),
      'cutb para',
    );

    final StreamingMarkdownController caSingle = StreamingMarkdownController();
    caSingle.append('Here is code:\n```py\nx\n');
    caSingle.replaceText('Here is code:\nmore prose\n');
    expect(caSingle.currentDocument.blocks.length, 1);
    expect(caSingle.currentDocument.blocks.single, isA<ParagraphNode>());
    _expectEqualsFull(
      caSingle.finish(),
      _defaultEngine.parse(caSingle.buffer),
      'cutb single para',
    );

    // (b) Cut A indented code unsettles on replaceText and merges continuation.
    final StreamingMarkdownController cb = StreamingMarkdownController();
    cb.append('    a = 1\n\n# H\n');
    expect(cb.settledBlockCount, 1);
    cb.replaceText('    a = 1\n\n    b = 2\n');
    expect(cb.currentDocument.blocks.length, 1);
    expect(cb.currentDocument.blocks.single, isA<CodeBlockNode>());
    _expectEqualsFull(
      cb.finish(),
      _defaultEngine.parse(cb.buffer),
      'indented code merge',
    );

    // (c) Chained retained replaceText popping two reopenable blocks.
    final StreamingMarkdownController cc = StreamingMarkdownController();
    cc.append('- a\n* b\n# H\n');
    expect(cc.settledBlockCount, 2);
    cc.replaceText('- a\n* b\n* c\n');
    _expectM1(cc, 'step 1');
    cc.replaceText('- a\n- d\n');
    _expectM1(cc, 'step 2');
    expect(cc.currentDocument.blocks.length, 1);
    final ListNode merged = cc.currentDocument.blocks.single as ListNode;
    expect(merged.items.length, 2);
    _expectEqualsFull(
      cc.finish(),
      _defaultEngine.parse(cc.buffer),
      'chained reopenable lists',
    );
  });

  test(
    'cliff2-list-counter-runnable-base-failure-math-items-and-60k-scaling',
    () {
      const MarkdownOptions highBudget = MarkdownOptions(
        budgets: MarkdownBudgets(maxBlocks: 200000),
      );
      const MarkdownEngine highEngine = MarkdownEngine(
        defaultOptions: highBudget,
      );

      // Part A: N = 250 and N = 1,000 in line chunks and 2-byte chunks.
      for (final int n in <int>[250, 1000]) {
        debugResetStreamingCounters();
        final StreamingMarkdownController cl = StreamingMarkdownController(
          options: highBudget,
        );
        for (int i = 0; i < n; i++) {
          cl.append('- a\n');
        }
        expect(debugStreamingFullParses, 0);
        expect(debugStreamingFrozenListItems, n - 1);
        expect(debugStreamingTailParseUnits, lessThanOrEqualTo(10 * n));
        final MarkdownDocument finL = cl.finish();
        expect(debugStreamingFullParses, 0);
        final MarkdownDocument fullL = highEngine.parse(cl.buffer);
        _expectEqualsFull(finL, fullL, 'line chunks N=$n');
        _expectExactBoundaryTable(finL, fullL, 'line chunks N=$n');

        debugResetStreamingCounters();
        final StreamingMarkdownController c2b = StreamingMarkdownController(
          options: highBudget,
        );
        for (int i = 0; i < n; i++) {
          c2b.append('- ');
          c2b.append('a\n');
        }
        expect(debugStreamingFullParses, 0);
        expect(debugStreamingFrozenListItems, n - 1);
        expect(debugStreamingTailParseUnits, lessThanOrEqualTo(16 * n));
        final MarkdownDocument fin2b = c2b.finish();
        expect(debugStreamingFullParses, 0);
        _expectEqualsFull(
          fin2b,
          highEngine.parse(c2b.buffer),
          '2b chunks N=$n',
        );
      }

      // Multi-blank-line boundary after frozen list preserves (14, 6).
      final StreamingMarkdownController cBound = StreamingMarkdownController();
      cBound.append('- a\n');
      cBound.append('- b\n');
      cBound.append('\n# H\n\n\npara\n');
      final MarkdownDocument finBound = cBound.finish();
      final MarkdownDocument fullBound = _defaultEngine.parse(cBound.buffer);
      _expectEqualsFull(finBound, fullBound, 'list + heading + blank run');
      _expectExactBoundaryTable(
        finBound,
        fullBound,
        'list + heading + blank run',
      );
      final List<List<int>> bRecs = boundaryRecords(
        cachedResumableBoundaries(finBound),
      );
      expect(
        bRecs.any((List<int> r) => r[0] == 14 && r[1] == 6),
        isTrue,
        reason: 'expected (14, 6) in $bRecs',
      );

      // Part B: N = 60,000 linear counter & scaling bounds.
      debugResetStreamingCounters();
      final StreamingMarkdownController c60k = StreamingMarkdownController(
        options: highBudget,
      );
      int prevUnits = 0;
      for (int i = 0; i < 60000; i++) {
        c60k.append('- a\n');
        final int delta = debugStreamingTailParseUnits - prevUnits;
        expect(delta, lessThanOrEqualTo(12));
        prevUnits = debugStreamingTailParseUnits;
        if (i == 0 || i == 1000 || i == 30000 || i == 59999) {
          _expectM1(c60k, 'checkpoint $i');
        }
      }
      expect(debugStreamingFullParses, 0);
      expect(debugStreamingFrozenListItems, 59999);
      final MarkdownDocument fin60k = c60k.finish();
      expect(debugStreamingFullParses, 0);
      expect(debugStreamingTailParseUnits, lessThanOrEqualTo(600000));
      expect(debugStreamingBudgetUse(c60k).blocksOpened, 120001);
      expect(debugStreamingBudgetUse(c60k).topSlots, 1);
      expect(debugStreamingBudgetUse(c60k).tokens, 60000);
      expect(debugStreamingBudgetUse(c60k).bytes, 0);
      expect((fin60k.blocks.single as ListNode).items.length, 60000);

      // The per-append counter above bounds parse work. This ceiling bounds
      // what the counters cannot see, such as copying the frozen items on
      // every chunk, which is quadratic: a linear stream of 60,000 items
      // stays far below two seconds, a per-chunk copy takes many times that.
      _measureMedianList(60000, 1, highBudget);
      final int t60k = _measureMedianList(60000, 3, highBudget);
      expect(t60k, lessThanOrEqualTo(2000000), reason: 't60k=${t60k}us');

      // Default maxBlocks (50,000) stops at append 25,001. The list takes
      // one block and each item two, so the budget refuses the paragraph of
      // item 25,000 and drops its line, item and all.
      debugResetStreamingCounters();
      final StreamingMarkdownController cDef = StreamingMarkdownController();
      for (int i = 0; i < 60000; i++) {
        cDef.append('- a\n');
      }
      expect(debugStreamingTailParses, 25001);
      expect(debugStreamingTailParseUnits, lessThanOrEqualTo(250010));
      expect(debugStreamingBudgetUse(cDef).blocksOpened, 49999);

      for (final int mb in <int>[1000, 2000]) {
        // The appends parse up to the one whose item the budget refuses;
        // that item's line is dropped, item and all.
        final int expectedParses = mb ~/ 2 + 1;
        final int expectedItems = (mb - 1) ~/ 2;
        final MarkdownOptions mbOpts = MarkdownOptions(
          budgets: MarkdownBudgets(maxBlocks: mb),
        );
        final MarkdownEngine mbEng = MarkdownEngine(defaultOptions: mbOpts);
        debugResetStreamingCounters();
        final StreamingMarkdownController cm = StreamingMarkdownController(
          options: mbOpts,
        );
        for (int i = 0; i < 1500; i++) {
          cm.append('- a\n');
        }
        expect(debugStreamingTailParses, expectedParses);
        final MarkdownDocument finM = cm.finish();
        expect((finM.blocks.single as ListNode).items.length, expectedItems);
        _expectEqualsFull(finM, mbEng.parse(cm.buffer), 'maxBlocks=$mb');
      }

      // Part C: math inside list items.
      const MarkdownOptions mathOpts = MarkdownOptions();
      debugResetStreamingCounters();
      final StreamingMarkdownController cMath = StreamingMarkdownController(
        options: mathOpts,
      );
      for (int i = 0; i < 2000; i++) {
        cMath.append('- \$\$ $i\n');
      }
      expect(debugStreamingFrozenListItems, 1999);
      expect(debugStreamingFullParses, 0);
      final MarkdownDocument finMath = cMath.finish();
      expect(debugStreamingFullParses, 0);
      expect(debugStreamingTailParseUnits, lessThanOrEqualTo(40000));
      _expectEqualsFull(
        finMath,
        _defaultEngine.parse(cMath.buffer),
        '2000 math list items',
      );

      for (final List<String> chunks in <List<String>>[
        <String>['- \$\$ a\n  b\n  \$\$\n', '- next\n'],
        <String>['- \$\$\n  a\n', '- next\n  \$\$\n'],
        <String>['- \$\$ a\n  b\n', '- next\n  \$\$\n'],
        <String>['- \$\$ a\n  b\n', '  \$\$\n- next\n'],
      ]) {
        final StreamingMarkdownController cm = StreamingMarkdownController(
          options: mathOpts,
        );
        chunks.forEach(cm.append);
        _expectEqualsFull(
          cm.finish(),
          _defaultEngine.parse(cm.buffer),
          escapeForReport(chunks.join()),
        );
      }
    },
  );

  test(
    'cliff2-list-tight-loose-ordered-continuation-frontmatter-table-and-slugs',
    () {
      // (a) Ordered start == 3, and bestCount == 0 with active blocks.
      final StreamingMarkdownController co = StreamingMarkdownController();
      co.append('3. first\n');
      co.append('4. second\n');
      co.append('5. third\n');
      expect((co.currentDocument.blocks.single as ListNode).start, 3);
      _expectEqualsFull(
        co.finish(),
        _defaultEngine.parse(co.buffer),
        'start=3',
      );

      for (final String tail in <String>['. c\n', 'rd\n', '']) {
        final StreamingMarkdownController cSplit =
            StreamingMarkdownController();
        cSplit.append('1. a\n2. b\n');
        cSplit.append('\n3');
        expect(cSplit.currentDocument.blocks.length, 2);
        final ListNode openFirst = cSplit.currentDocument.blocks[0] as ListNode;
        expect(openFirst.items.length, 2);
        expect(openFirst.start, 1);
        if (tail.isNotEmpty) {
          cSplit.append(tail);
          if (tail == '. c\n') {
            expect(cSplit.currentDocument.blocks.length, 1);
            final ListNode looseThree =
                cSplit.currentDocument.blocks.single as ListNode;
            expect(looseThree.items.length, 3);
            expect(looseThree.start, 1);
            expect(looseThree.tight, isFalse);
          } else {
            expect(cSplit.settledBlockCount, 1);
            final ListNode settledTwo = cSplit.settledBlocks.single as ListNode;
            expect(settledTwo.items.length, 2);
            expect(settledTwo.start, 1);
          }
        }
        _expectEqualsFull(
          cSplit.finish(),
          _defaultEngine.parse(cSplit.buffer),
          'split 1.a/2.b + \\n3 + $tail',
        );
      }

      // (b) Tight -> loose transitions.
      for (final List<String> chunks in <List<String>>[
        <String>['- a\n', '- b\n', '\n- c\n'],
        <String>['- a\n\n  a2\n', '- b\n'],
        <String>['-\n\n', '- b\n'],
      ]) {
        final StreamingMarkdownController cl = StreamingMarkdownController();
        chunks.forEach(cl.append);
        expect((cl.currentDocument.blocks.single as ListNode).tight, isFalse);
        _expectEqualsFull(
          cl.finish(),
          _defaultEngine.parse(cl.buffer),
          escapeForReport(chunks.join()),
        );
      }

      // (c) Task items.
      final StreamingMarkdownController ct = StreamingMarkdownController();
      ct.append('- [ ] a\n');
      ct.append('- [x] b\n');
      final ListNode taskList = ct.currentDocument.blocks.single as ListNode;
      expect(taskList.items[0].taskState, isFalse);
      expect(taskList.items[1].taskState, isTrue);
      _expectEqualsFull(ct.finish(), _defaultEngine.parse(ct.buffer), 'tasks');

      // (d) Duplicate headings inside frozen items across finish/replaceText.
      final StreamingMarkdownController ch = StreamingMarkdownController();
      ch.append('- # Intro\n');
      ch.append('- # Intro\n');
      ch.append('- # Intro\n');
      ch.append('\n# Intro\n');
      final List<String> slugs = <String>[];
      for (final MarkdownOutlineItem o in ch.currentDocument.outline) {
        slugs.add(o.slug);
      }
      expect(slugs, <String>['intro', 'intro-1', 'intro-2', 'intro-3']);
      final MarkdownDocument finH = ch.finish();
      _expectEqualsFull(finH, _defaultEngine.parse(ch.buffer), 'dup slugs');
      ch.replaceText('- # Intro\n- # Intro\n\n# Intro\n');
      _expectEqualsFull(
        ch.finish(),
        _defaultEngine.parse(ch.buffer),
        'dup slugs after replaceText',
      );

      // (e) Multi-list & nested-sublist tightness.
      final StreamingMarkdownController cm1 = StreamingMarkdownController();
      cm1.append('- x\n\n- y\n* a\n* b\n');
      final MarkdownDocument finM1 = cm1.finish();
      _expectEqualsFull(finM1, _defaultEngine.parse(cm1.buffer), 'multi-list');
      expect((finM1.blocks[0] as ListNode).tight, isFalse);
      expect((finM1.blocks[1] as ListNode).tight, isTrue);

      final StreamingMarkdownController cm2 = StreamingMarkdownController();
      cm2.append('- item 0\n  * n1\n\n  * n2\n- item 1\n');
      final MarkdownDocument finM2 = cm2.finish();
      _expectEqualsFull(
        finM2,
        _defaultEngine.parse(cm2.buffer),
        'nested loose',
      );
      final ListNode outer = finM2.blocks.single as ListNode;
      expect(outer.tight, isTrue);
      final ListNode inner = outer.items[0].children[1] as ListNode;
      expect(inner.tight, isFalse);

      // (f) Closed frontmatter + frozen list boundary table.
      final StreamingMarkdownController cf = StreamingMarkdownController();
      cf.append('---\nk: v\n---\n- a\n- b\n');
      expect(debugFrozenListItemCount(cf), 1);
      final MarkdownDocument finF = cf.finish();
      final MarkdownDocument fullF = _defaultEngine.parse(cf.buffer);
      _expectEqualsFull(finF, fullF, 'frontmatter + frozen list');
      _expectExactBoundaryTable(finF, fullF, 'frontmatter + frozen list');
      final List<List<int>> fRecs = boundaryRecords(
        cachedResumableBoundaries(finF),
      );
      expect(fRecs, hasLength(2));
      expect(fRecs[0][0], 0);
      expect(fRecs[0][1], 1);
      expect(fRecs[1][0], 13);
      expect(fRecs[1][1], 4);
    },
  );

  test(
    'cliff2-list-exact-budgets-multi-list-and-fast-list-published-state',
    () {
      // (a) maxBlocks in 1..10 and maxTokens in 1..8.
      const List<String> ls = <String>['- a\n', '- b\n', '- c\n', '- d\n'];
      for (int mb = 1; mb <= 10; mb++) {
        final MarkdownOptions opts = MarkdownOptions(
          budgets: MarkdownBudgets(maxBlocks: mb),
        );
        final MarkdownEngine eng = MarkdownEngine(defaultOptions: opts);
        final StreamingMarkdownController c = StreamingMarkdownController(
          options: opts,
        );
        for (final String line in ls) {
          c.append(line);
          expect(
            debugStreamingBudgetUse(c).blocksOpened,
            lessThanOrEqualTo(mb),
          );
          final MarkdownDocument fullNow = eng.parse(c.buffer);
          expect(
            c.currentDocument.blocks.length,
            fullNow.blocks.length,
            reason: 'mb=$mb buf=${escapeForReport(c.buffer)}',
          );
          if (fullNow.blocks.isNotEmpty) {
            expect(
              (c.currentDocument.blocks[0] as ListNode).items.length,
              (fullNow.blocks[0] as ListNode).items.length,
              reason: 'mb=$mb items',
            );
          }
        }
        _expectEqualsFull(c.finish(), eng.parse(c.buffer), 'maxBlocks=$mb');
      }

      for (int mt = 1; mt <= 8; mt++) {
        final MarkdownOptions opts = MarkdownOptions(
          budgets: MarkdownBudgets(maxTokens: mt),
        );
        final MarkdownEngine eng = MarkdownEngine(defaultOptions: opts);
        final StreamingMarkdownController c = StreamingMarkdownController(
          options: opts,
        );
        for (int idx = 0; idx < 4; idx++) {
          c.append('- **item$idx**\n');
          expect(debugStreamingBudgetUse(c).tokens, lessThanOrEqualTo(mt + 1));
        }
        _expectEqualsFull(c.finish(), eng.parse(c.buffer), 'maxTokens=$mt');
      }

      // (b) Multi-list budget seed.
      for (final int mb in <int>[7, 8, 9]) {
        final MarkdownOptions opts = MarkdownOptions(
          budgets: MarkdownBudgets(maxBlocks: mb),
        );
        final MarkdownEngine eng = MarkdownEngine(defaultOptions: opts);
        final StreamingMarkdownController c = StreamingMarkdownController(
          options: opts,
        );
        c.append('- *x*\n* a\n* b\n');
        if (mb >= 8) {
          expect(debugFrozenListItemCount(c), 1);
        }
        c.append('* c\n');
        final MarkdownDocument fin = c.finish();
        _expectEqualsFull(fin, eng.parse(c.buffer), 'multi-list mb=$mb');
        if (mb <= 8) {
          // At 7 the budget refuses the paragraph of `* b` and drops its
          // line, item and all.
          expect((fin.blocks[1] as ListNode).items.length, mb - 6);
        }
      }

      // (c) Unterminated new item + _fastList zero-reparse hit at 20,000 items.
      final StreamingMarkdownController cFast = StreamingMarkdownController();
      cFast.append('- item\n' * 20000);
      cFast.append('- hello');
      expect((cFast.currentDocument.blocks[0] as ListNode).items.length, 20001);
      expect((cFast.currentDocument.blocks[0] as ListNode).start, 1);
      debugResetStreamingCounters();
      cFast.append(' world');
      expect(debugStreamingTailParses, 0);
      final ListNode fastList = cFast.currentDocument.blocks[0] as ListNode;
      expect(fastList.items.length, 20001);
      expect(fastList.span.endOffset, cFast.buffer.length);
      _expectEqualsFull(
        cFast.finish(),
        _defaultEngine.parse(cFast.buffer),
        '20k + fastList',
      );

      // (d) Continuation line on open list + second paragraph fastList hit.
      final StreamingMarkdownController cCont = StreamingMarkdownController();
      cCont.append('- a\n- b\n');
      cCont.append('  line2\n');
      final ListNode contList = cCont.currentDocument.blocks[0] as ListNode;
      expect(contList.items.length, 2);
      expect(contList.items[0].toPlainText(), 'a');
      expect(contList.items[1].toPlainText(), 'b\nline2');
      cCont.append('\n  para2');
      debugResetStreamingCounters();
      cCont.append(' more');
      expect(debugStreamingTailParses, 0);
      _expectEqualsFull(
        cCont.finish(),
        _defaultEngine.parse(cCont.buffer),
        'continuation + para2 fastList',
      );
    },
  );

  test('cliff2-list-lifecycles-dead-chunk-closer-and-merged-replaceText', () {
    // (a) finish() on 1,000 items followed by append('- b\n').
    final StreamingMarkdownController ca = StreamingMarkdownController();
    for (int i = 0; i < 1000; i++) {
      ca.append('- a\n');
    }
    ca.finish();
    expect(ca.settledPrefixBlockCount, 1);
    final List<int> seenA = <int>[];
    ca.addListener(() => seenA.add(ca.settledPrefixBlockCount));
    debugResetStreamingCounters();
    ca.append('- b\n');
    expect(debugStreamingTailParseUnits, lessThanOrEqualTo(16));
    expect(seenA, <int>[0]);
    expect((ca.currentDocument.blocks.single as ListNode).items.length, 1001);

    // (b) Repeated finish() notifies twice (0 then 1).
    ca.finish();
    final List<int> seenB = <int>[];
    ca.addListener(() => seenB.add(ca.settledPrefixBlockCount));
    ca.finish();
    expect(seenB, <int>[0, 1]);
    _expectEqualsFull(
      ca.currentDocument,
      _defaultEngine.parse(ca.buffer),
      '14b',
    );

    // (c) Retained replaceText replacing an open list after # Title\n\n.
    final StreamingMarkdownController cc = StreamingMarkdownController();
    cc.append('# Title\n\n- a\n- b\n- c\n');
    expect(cc.settledPrefixBlockCount, 1);
    expect(debugFrozenListItemCount(cc), 2);
    cc.replaceText('# Title\n\n- x\n- y\n');
    expect(cc.settledPrefixBlockCount, 1);
    expect((cc.currentDocument.blocks[1] as ListNode).items.length, 2);
    expect(
      (cc.currentDocument.blocks[1] as ListNode).items[0].toPlainText(),
      'x',
    );
    _expectEqualsFull(cc.finish(), _defaultEngine.parse(cc.buffer), '14c');

    // (d) A definition the frozen items read joins them back into the tail,
    // and the list then settles before the definition.
    final StreamingMarkdownController cd = StreamingMarkdownController();
    for (int i = 0; i < 50; i++) {
      cd.append('- [x]\n');
    }
    expect(debugFrozenListItemCount(cd), 49);
    cd.append('\n[x]: https://example.com\n');
    expect(debugFrozenListItemCount(cd), 0);
    expect(cd.settledPrefixBlockCount, 1);
    _expectEqualsFull(cd.finish(), _defaultEngine.parse(cd.buffer), '14d');

    // (e) Dead-chunk closer scan with frozen list items under maxBlocks: 6.
    const MarkdownOptions sixOpts = MarkdownOptions(
      budgets: MarkdownBudgets(maxBlocks: 6),
    );
    const MarkdownEngine sixEng = MarkdownEngine(defaultOptions: sixOpts);
    final StreamingMarkdownController ce = StreamingMarkdownController(
      options: sixOpts,
    );
    ce.append('---\n- a\n- b\n');
    expect(debugFrozenListItemCount(ce), 1);
    ce.append('\n--\nx\n--');
    expect((ce.currentDocument.blocks[1] as ListNode).items.length, 2);
    ce.append('-\n');
    final MarkdownDocument finE = ce.finish();
    _expectEqualsFull(finE, sixEng.parse(ce.buffer), '14e dead-chunk closer');
    expect(finE.frontmatter, isNotNull);

    // (f) Merged list settled then unsettled by retained replaceText.
    final StreamingMarkdownController cf1 = StreamingMarkdownController();
    cf1.append('# Intro\n\n- a\n- b\n');
    cf1.append('\n# H2\n');
    expect(cf1.settledBlockCount, 2);
    cf1.replaceText('# Intro\n\n- a\n- b\n\n- c\n');
    final MarkdownDocument finF1 = cf1.finish();
    _expectEqualsFull(finF1, _defaultEngine.parse(cf1.buffer), '14f1');
    expect((finF1.blocks[1] as ListNode).items.length, 3);
    expect((finF1.blocks[1] as ListNode).items[0].toPlainText(), 'a');

    final StreamingMarkdownController cf2 = StreamingMarkdownController();
    cf2.append('\n\n- a\n- b\n');
    cf2.append('\n# H2\n');
    expect(cf2.settledBlockCount, 1);
    cf2.replaceText('\n\n- a\n- b\n\n- c\n');
    final MarkdownDocument finF2 = cf2.finish();
    _expectEqualsFull(finF2, _defaultEngine.parse(cf2.buffer), '14f2');
    expect((finF2.blocks.single as ListNode).items.length, 3);
    expect((finF2.blocks.single as ListNode).items[0].toPlainText(), 'a');
  });

  test('cliff2-trailing-list-dropped-block-and-no-stale-meta', () {
    for (final MarkdownOptions opts in <MarkdownOptions>[
      const MarkdownOptions(),
      const MarkdownOptions.gfm(),
    ]) {
      final MarkdownEngine eng = MarkdownEngine(defaultOptions: opts);

      _expectOneChunkAndLineByLine(
        '- a\n- b\n\n\u00A0\n',
        opts,
        'list + blank + nbsp (${opts.math})',
        expectedBlockTypes: <Type>[ListNode, ParagraphNode],
      );
      _expectOneChunkAndLineByLine(
        '- a\n- b\n\u2003\n',
        opts,
        'list + emspace (${opts.math})',
        expectedBlockTypes: <Type>[ListNode],
      );
      _expectOneChunkAndLineByLine(
        '- a\n\n- # b\n\u00A0\n',
        opts,
        'loose heading list + nbsp (${opts.math})',
        expectedBlockTypes: <Type>[ListNode, ParagraphNode],
      );
      _expectOneChunkAndLineByLine(
        '- a\n\n- # b\n\u00A0\n- c\n',
        opts,
        'list split across nbsp (${opts.math})',
        expectedBlockTypes: <Type>[ListNode, ParagraphNode, ListNode],
      );
      _expectOneChunkAndLineByLine(
        '# Intro\n\n- a\n\n- # b\n\u00A0\n',
        opts,
        'settled heading + loose list + nbsp (${opts.math})',
        expectedBlockTypes: <Type>[HeadingNode, ListNode, ParagraphNode],
      );

      // Fresh controller settles the list cleanly before trailing U+00A0 paragraph.
      final StreamingMarkdownController fresh = StreamingMarkdownController(
        options: opts,
      );
      fresh.append('- a\n- b\n\n\u00A0\n');
      expect(debugFrozenListItemCount(fresh), 0);
      expect(fresh.settledBlockCount, 1);
      _expectEqualsFull(
        fresh.finish(),
        eng.parse(fresh.buffer),
        'fresh list + nbsp',
      );

      // Reused controller after reset leaves no stale tight/block-count state:
      // both in one chunk and line by line.
      final StreamingMarkdownController reusedOne = StreamingMarkdownController(
        options: opts,
      );
      reusedOne.append('- x\n- y\n');
      expect(debugFrozenListItemCount(reusedOne), 1);
      reusedOne.reset();
      reusedOne.append('- a\n\n- # b\n\u00A0\n');
      expect(debugFrozenListItemCount(reusedOne), 0);
      final MarkdownDocument finReusedOne = reusedOne.finish();
      final MarkdownDocument fullReused = eng.parse(reusedOne.buffer);
      expect(
        finReusedOne.blocks
            .map((MarkdownBlockNode b) => b.runtimeType)
            .toList(),
        <Type>[ListNode, ParagraphNode],
      );
      expect((finReusedOne.blocks[0] as ListNode).tight, isFalse);
      expect((finReusedOne.blocks[1] as ParagraphNode).toPlainText(), '\u00A0');
      _expectEqualsFull(finReusedOne, fullReused, 'reused reset one-chunk');

      final StreamingMarkdownController reusedLines =
          StreamingMarkdownController(options: opts);
      reusedLines.append('- x\n- y\n');
      reusedLines.reset();
      for (final String line in <String>[
        '- a\n',
        '\n',
        '- # b\n',
        '\u00A0\n',
      ]) {
        reusedLines.append(line);
      }
      final MarkdownDocument finReusedLines = reusedLines.finish();
      expect(
        finReusedLines.blocks
            .map((MarkdownBlockNode b) => b.runtimeType)
            .toList(),
        <Type>[ListNode, ParagraphNode],
      );
      expect((finReusedLines.blocks[0] as ListNode).tight, isFalse);
      expect(
        (finReusedLines.blocks[1] as ParagraphNode).toPlainText(),
        '\u00A0',
      );
      _expectEqualsFull(
        finReusedLines,
        eng.parse(reusedLines.buffer),
        'reused reset line-by-line',
      );
    }
  });

  test('cliff1-cutb-paragraph-tail-table-split-hazards', () {
    for (final MarkdownOptions opts in <MarkdownOptions>[
      const MarkdownOptions(),
      const MarkdownOptions.gfm(),
    ]) {
      final MarkdownEngine eng = MarkdownEngine(defaultOptions: opts);
      for (final String src in <String>[
        'Hello\n    | a | b |\n| --- | --- |\n',
        'Hello\n2. a | b\n| --- | --- |\n',
        'Hello\n+\n| --- |\n',
        'Hello\n<span>\n| --- |\n',
        'Hello\n[a]: /url\n| --- |\n',
      ]) {
        _expectOneChunkAndLineByLine(
          src,
          opts,
          'para-tail table (${escapeForReport(src)})',
          expectedBlockTypes: <Type>[ParagraphNode, TableNode],
        );

        final StreamingMarkdownController cHold = StreamingMarkdownController(
          options: opts,
        );
        cHold.append(src);
        expect(
          cHold.settledBlockCount,
          0,
          reason:
              'must not cut at hazardous table header: ${escapeForReport(src)}',
        );
        cHold.append('\nNext\n');
        expect(cHold.settledBlockCount, 2);
        _expectEqualsFull(
          cHold.finish(),
          eng.parse(cHold.buffer),
          'atomic group settle after ${escapeForReport(src)}',
        );
      }

      // Retained replaceText pops both ParagraphNode and TableNode of the
      // atomic group when settled on Cut B before a heading.
      final StreamingMarkdownController cRep = StreamingMarkdownController(
        options: opts,
      );
      cRep.append('Hello\n    | a | b |\n| --- | --- |\n# H\n');
      expect(cRep.settledBlockCount, 2);
      cRep.replaceText('Hello\n    | a | b |\n');
      expect(cRep.currentDocument.blocks.single, isA<ParagraphNode>());
      _expectEqualsFull(
        cRep.finish(),
        eng.parse(cRep.buffer),
        'atomic group rollback on replaceText',
      );
    }
  });

  test('cliff1-cutb-table-tip-indented-code-suppression-hazards', () {
    for (final MarkdownOptions opts in <MarkdownOptions>[
      const MarkdownOptions(),
      const MarkdownOptions.gfm(),
    ]) {
      final MarkdownEngine eng = MarkdownEngine(defaultOptions: opts);
      _expectOneChunkAndLineByLine(
        '> | x | y |\n> | - | - |\n    indented\n',
        opts,
        'blockquote table + indented',
        expectedBlockTypes: <Type>[BlockQuoteNode, ParagraphNode],
      );
      _expectOneChunkAndLineByLine(
        '> [!NOTE]\n> | x | y |\n> | - | - |\n    indented\n',
        opts,
        'alert table + indented (alerts=${opts.alerts})',
        expectedBlockTypes: <Type>[
          opts.alerts ? AlertNode : BlockQuoteNode,
          ParagraphNode,
        ],
      );
      _expectOneChunkAndLineByLine(
        '100.  | x | y |\n      | - | - |\n    indented\n',
        opts,
        'ordered list table + indented',
        expectedBlockTypes: <Type>[ListNode, ParagraphNode],
      );
      _expectOneChunkAndLineByLine(
        '| x | y |\n| - | - |\n>     indented\n',
        opts,
        'table + blockquote 5-space indented',
        expectedBlockTypes: <Type>[TableNode, BlockQuoteNode],
      );
      _expectOneChunkAndLineByLine(
        '| x | y |\n| - | - |\n-     indented\n',
        opts,
        'table + bullet 5-space indented',
        expectedBlockTypes: <Type>[TableNode, ListNode],
      );

      final StreamingMarkdownController cGroup = StreamingMarkdownController(
        options: opts,
      );
      cGroup.append('> | x | y |\n> | - | - |\n    indented\n');
      expect(cGroup.settledBlockCount, 0);
      cGroup.append('\nNext\n');
      expect(cGroup.settledBlockCount, 2);
      _expectEqualsFull(
        cGroup.finish(),
        eng.parse(cGroup.buffer),
        'quote table + indented atomic settle',
      );

      final StreamingMarkdownController cRep = StreamingMarkdownController(
        options: opts,
      );
      cRep.append('> | x | y |\n> | - | - |\n    indented\n# H\n');
      expect(cRep.settledBlockCount, 2);
      cRep.replaceText('> | x | y |\n> | - | - |\n> | 1 | 2 |\n');
      expect(cRep.currentDocument.blocks.single, isA<BlockQuoteNode>());
      _expectEqualsFull(
        cRep.finish(),
        eng.parse(cRep.buffer),
        'quote table + indented replaceText rollback',
      );
    }

    const MarkdownOptions rowCapOpts = MarkdownOptions(
      budgets: MarkdownBudgets(maxTableRows: 1),
    );
    const MarkdownEngine rowCapEng = MarkdownEngine(defaultOptions: rowCapOpts);
    const String rowCapSrc = '| x | y |\n| - | - |\n| 1 | 2 |\n    indented\n';
    _expectOneChunkAndLineByLine(
      rowCapSrc,
      rowCapOpts,
      'maxTableRows=1 + indented',
      expectedBlockTypes: <Type>[TableNode, ParagraphNode],
    );
    final StreamingMarkdownController cCap = StreamingMarkdownController(
      options: rowCapOpts,
    );
    cCap.append(rowCapSrc);
    expect(cCap.settledBlockCount, 0);
    cCap.append('\nNext\n');
    expect(cCap.settledBlockCount, 2);
    _expectEqualsFull(
      cCap.finish(),
      rowCapEng.parse(cCap.buffer),
      'maxTableRows=1 atomic settle',
    );
  });

  test('cliff2-fast-list-after-simultaneous-freeze-and-unterminated-item', () {
    const MarkdownOptions opts = MarkdownOptions();
    final StreamingMarkdownController c = StreamingMarkdownController(
      options: opts,
    );
    c.append('- a\n- b\n- hello');
    expect(debugFrozenListItemCount(c), 1);
    debugResetStreamingCounters();
    c.append(' world');
    expect(debugStreamingTailParses, 0);
    final MarkdownDocument full = _defaultEngine.parse(c.buffer);
    expect(c.currentDocument.toHtml(), full.toHtml());
    _expectEqualsFull(c.finish(), full, 'freeze + unterminated fastList');
    _expectOneChunkAndLineByLine(
      c.buffer,
      opts,
      'freeze + unterminated fastList chunks',
      expectedBlockTypes: <Type>[ListNode],
    );
  });

  test('cliff2-fast-list-token-budget-accounts-for-frozen-items', () {
    const MarkdownOptions opts = MarkdownOptions(
      budgets: MarkdownBudgets(maxTokens: 4096),
    );
    const MarkdownEngine eng = MarkdownEngine(defaultOptions: opts);

    // 4,092 plain-text items consume 4,092 tokens (1 token each); the 4,093rd
    // item resolves 'item ' + '*b*' in 4 tokens (reaching 4,096) and leaves
    // ' *c*' literal, whereas a mutant ignoring the frozen items' tokens
    // runs _fastList from token 0 and turns '*c*' into <em>c</em>.
    final StreamingMarkdownController c = StreamingMarkdownController(
      options: opts,
    );
    c.append('- a\n' * 4092);
    c.append('- item');
    c.append(' *b* *c*');
    final MarkdownDocument full = eng.parse(c.buffer);
    expect(c.currentDocument.toHtml(), full.toHtml());
    expect(
      c.currentDocument.toHtml().contains('<li>item <em>b</em> *c*</li>'),
      isTrue,
    );
    _expectEqualsFull(c.finish(), full, 'maxTokens=4096 exact boundary');

    final StreamingMarkdownController cEm = StreamingMarkdownController(
      options: opts,
    );
    cEm.append('- *a*\n' * 2047);
    cEm.append('- item');
    cEm.append(' *b* *c*');
    final MarkdownDocument fullEm = eng.parse(cEm.buffer);
    expect(cEm.currentDocument.toHtml(), fullEm.toHtml());
    expect(
      cEm.currentDocument.toHtml().contains('<li>item *b* *c*</li>'),
      isTrue,
    );
    _expectEqualsFull(cEm.finish(), fullEm, 'maxTokens=4096 already past cap');
  });

  test(
    'cliff1-replaceText-unclosed-toml-reopenable-to-zero-no-spurious-restart',
    () {
      const MarkdownOptions opts = MarkdownOptions();
      final StreamingMarkdownController c = StreamingMarkdownController(
        options: opts,
      );
      c.append('+++\nk = 1\n# H\n');
      expect(c.settledBlockCount, 1);
      debugResetStreamingCounters();
      c.replaceText('+++\nk = 1\nmore = 2\n');
      expect(debugStreamingRestarts, 0);
      final MarkdownDocument full = _defaultEngine.parse(c.buffer);
      expect(c.currentDocument.toHtml(), full.toHtml());
      _expectEqualsFull(c.finish(), full, 'toml reopenable to offset 0');
      _expectOneChunkAndLineByLine(
        '+++\nk = 1\nmore = 2\n',
        opts,
        'toml unclosed paragraph',
        expectedBlockTypes: <Type>[ParagraphNode],
      );
    },
  );

  test('cliff2-list-freeze-unbounded-math-hazards', () {
    for (final MarkdownOptions opts in <MarkdownOptions>[
      const MarkdownOptions(),
      const MarkdownOptions.gfm(),
    ]) {
      for (final _MathListCase entry in <_MathListCase>[
        (
          chunks: <String>['- a\n\$\$ y\n- b\n', '\$\$\n'],
          nonMathTypes: <Type>[ListNode],
        ),
        (
          chunks: <String>['- a\n\$\$y\n-\n', '\$\$'],
          nonMathTypes: <Type>[ListNode, ParagraphNode],
        ),
        (
          chunks: <String>['- a\n\\[\n-\n', '\\]'],
          nonMathTypes: <Type>[ListNode, ParagraphNode],
        ),
        (
          chunks: <String>['- a\n\\[ y\n- b\n', '\\]\n'],
          nonMathTypes: <Type>[ListNode],
        ),
        (
          chunks: <String>['1. a\n\$\$ y\n2. b\n3. c\n', '\$\$\n'],
          nonMathTypes: <Type>[ListNode],
        ),
        (
          chunks: <String>['- > a\n\$\$ y\n- b\n', '\$\$\n'],
          nonMathTypes: <Type>[ListNode],
        ),
      ]) {
        final String label = escapeForReport(entry.chunks.join());
        final List<Type> expectedTypes = opts.math
            ? <Type>[ListNode, MathBlockNode]
            : entry.nonMathTypes;
        _expectChunkedStreamParity(
          entry.chunks,
          opts,
          'list-math ($label, math=${opts.math})',
          expectedBlockTypes: expectedTypes,
        );

        if (opts.math) {
          final String firstLabel = escapeForReport(entry.chunks[0]);
          final StreamingMarkdownController cHold = StreamingMarkdownController(
            options: opts,
          );
          cHold.append(entry.chunks[0]);
          expect(
            debugFrozenListItemCount(cHold),
            0,
            reason: 'must not freeze past math hazard: $firstLabel',
          );
          cHold.append(entry.chunks[1]);
          _expectEqualsFull(
            cHold.finish(),
            _defaultEngine.parse(cHold.buffer),
            'hold check $label',
          );
        }
      }

      // Partial prefix before an unbounded math hazard still freezes up to the
      // largest k whose item start passes the freeze query.
      final List<String> partialChunks = <String>[
        '1. z\n2. a\n\$\$ y\n3. b\n',
        '\$\$\n',
      ];
      _expectChunkedStreamParity(
        partialChunks,
        opts,
        'list-math partial prefix (math=${opts.math})',
        expectedBlockTypes: opts.math
            ? <Type>[ListNode, MathBlockNode]
            : <Type>[ListNode],
      );
      if (opts.math) {
        final StreamingMarkdownController cPartial =
            StreamingMarkdownController(options: opts);
        cPartial.append(partialChunks[0]);
        expect(debugFrozenListItemCount(cPartial), 1);
        cPartial.append(partialChunks[1]);
        _expectEqualsFull(
          cPartial.finish(),
          _defaultEngine.parse(cPartial.buffer),
          'partial prefix finish',
        );
      }
    }
  });

  test('cliff2-list-freeze-table-tip-context-hazards', () {
    for (final MarkdownOptions opts in <MarkdownOptions>[
      const MarkdownOptions(),
      const MarkdownOptions.gfm(),
    ]) {
      final MarkdownEngine eng = MarkdownEngine(defaultOptions: opts);
      for (final List<String> chunks in <List<String>>[
        <String>['- a|b\n  -|-\n-     4\n'],
        <String>['- a|b\n  -|-\n', '-     4\n'],
        <String>['* a|b\n  -|-\n*     4\n', '*\n'],
        <String>['  - a|b\n    -|-\n  -     4\n', '  - next\n'],
        <String>['1. | x | y |\n   | - | - |\n2.     indented\n', '3. next\n'],
      ]) {
        final String label = escapeForReport(chunks.join());
        _expectChunkedStreamParity(
          chunks,
          opts,
          'list-table-tip ($label, math=${opts.math})',
          expectedBlockTypes: <Type>[ListNode],
        );
      }

      // Item 0 must not freeze before '-     4\n', and when '*\n' follows,
      // items 0 and 1 freeze together with item 1 kept as ParagraphNode.
      final StreamingMarkdownController cTwo = StreamingMarkdownController(
        options: opts,
      );
      cTwo.append('* a|b\n  -|-\n*     4\n');
      expect(debugFrozenListItemCount(cTwo), 0);
      _expectMidStreamPrefixMatchesFull(
        cTwo,
        eng.parse(cTwo.buffer),
        opts,
        'two-item hold mid',
      );
      cTwo.append('*\n');
      expect(debugFrozenListItemCount(cTwo), 2);
      final ListNode midList = cTwo.currentDocument.blocks.single as ListNode;
      expect(midList.items[0].children.single, isA<TableNode>());
      expect(midList.items[1].children.single, isA<ParagraphNode>());
      _expectMidStreamPrefixMatchesFull(
        cTwo,
        eng.parse(cTwo.buffer),
        opts,
        'three-item batch freeze mid',
      );
      _expectEqualsFull(
        cTwo.finish(),
        eng.parse(cTwo.buffer),
        'three-item batch freeze finish',
      );

      // Preceding safe item freezes while the hazardous item boundary holds.
      final StreamingMarkdownController cPrefix = StreamingMarkdownController(
        options: opts,
      );
      cPrefix.append('* z\n* a|b\n  -|-\n*     4\n');
      expect(debugFrozenListItemCount(cPrefix), 1);
      _expectMidStreamPrefixMatchesFull(
        cPrefix,
        eng.parse(cPrefix.buffer),
        opts,
        'prefix before table-tip item mid',
      );
      _expectEqualsFull(
        cPrefix.finish(),
        eng.parse(cPrefix.buffer),
        'prefix before table-tip item finish',
      );
    }
  });

  test('cliff1-math-confirm-past-close-line-hazards', () {
    for (final MarkdownOptions opts in <MarkdownOptions>[
      const MarkdownOptions(),
      const MarkdownOptions.gfm(),
    ]) {
      final MarkdownEngine eng = MarkdownEngine(defaultOptions: opts);

      for (final _MathFenceCase entry in <_MathFenceCase>[
        (
          chunks: <String>['\$\$y\n```\$\$\n```\n\$\$', 'y'],
          expected: <Type>[ParagraphNode, CodeBlockNode, ParagraphNode],
        ),
        (
          chunks: <String>['\\[\n~~~\n\\]\n~~~\n\\]', 'y'],
          expected: <Type>[ParagraphNode, CodeBlockNode, ParagraphNode],
        ),
        (
          chunks: <String>['\$\$y\n~~~\$\$\n~~~ a\n~~~\n# Next\n\$\$', 'y'],
          expected: <Type>[
            ParagraphNode,
            CodeBlockNode,
            HeadingNode,
            ParagraphNode,
          ],
        ),
        (
          chunks: <String>['\$\$y\n```\$\$\n- b\n- c\n```\n\$\$', 'y'],
          expected: <Type>[ParagraphNode, CodeBlockNode, ParagraphNode],
        ),
      ]) {
        final String label = escapeForReport(entry.chunks.join());
        _expectChunkedStreamParity(
          entry.chunks,
          opts,
          'confirm-past-close ($label, math=${opts.math})',
          expectedBlockTypes: entry.expected,
        );

        if (opts.math) {
          final String firstLabel = escapeForReport(entry.chunks[0]);
          final StreamingMarkdownController cHold = StreamingMarkdownController(
            options: opts,
          );
          cHold.append(entry.chunks[0]);
          expect(
            cHold.settledBlockCount,
            0,
            reason: 'must not settle inside hazard: $firstLabel',
          );
          _expectMidStreamPrefixMatchesFull(
            cHold,
            eng.parse(cHold.buffer),
            opts,
            'confirm-past-close chunk 0 mid',
          );
          cHold.append(entry.chunks[1]);
          _expectMidStreamPrefixMatchesFull(
            cHold,
            eng.parse(cHold.buffer),
            opts,
            'confirm-past-close chunk 1 mid',
          );
          _expectEqualsFull(
            cHold.finish(),
            eng.parse(cHold.buffer),
            'confirm-past-close hold finish',
          );
        }
      }

      // Retained replaceText after a fenced math closer inside ~~~.
      final StreamingMarkdownController cRep = StreamingMarkdownController(
        options: opts,
      );
      cRep.append('\$\$y\n~~~\n\$\$\n~~~\n\$\$\n');
      if (opts.math) {
        expect(cRep.settledBlockCount, 0);
      }
      _expectMidStreamPrefixMatchesFull(
        cRep,
        eng.parse(cRep.buffer),
        opts,
        'replaceText math-fence before replace',
      );
      cRep.replaceText('\$\$y\n~~~\n\$\$\n');
      final MarkdownDocument fullRep = eng.parse(cRep.buffer);
      expect(
        fullRep.blocks.map((MarkdownBlockNode b) => b.runtimeType).toList(),
        <Type>[ParagraphNode, CodeBlockNode],
      );
      _expectMidStreamPrefixMatchesFull(
        cRep,
        fullRep,
        opts,
        'replaceText math-fence after replace',
        fullFinal: fullRep,
      );
      expect(cRep.currentDocument.toHtml(), fullRep.toHtml());
      _expectEqualsFull(
        cRep.finish(),
        fullRep,
        'replaceText math-fence finish (math=${opts.math})',
      );

      // Once a valid cut follows the confirming line, the entire group settles.
      if (opts.math) {
        final StreamingMarkdownController cGroup = StreamingMarkdownController(
          options: opts,
        );
        cGroup.append('\$\$y\n~~~\$\$\n~~~ a\n~~~\n# \$\$\n\nAfter\n');
        expect(cGroup.settledBlockCount, 3);
        final MarkdownDocument fullGroup = eng.parse(cGroup.buffer);
        _expectMidStreamPrefixMatchesFull(
          cGroup,
          fullGroup,
          opts,
          'confirm-past-close group settle mid',
          fullFinal: fullGroup,
        );
        _expectEqualsFull(
          cGroup.finish(),
          fullGroup,
          'confirm-past-close group settle finish',
        );
      }
    }
  });

  test('cliff2-reusable-parser-reportBlockUse-false-gates-queries', () {
    final ReusableNormalizedBlockParser bp = ReusableNormalizedBlockParser(
      const MarkdownOptions(),
    )..streamRecording = true;

    bp.parse('- a\n- b\n', reportBlockUse: true);
    expect(bp.trailingListMeta, isNotNull);
    bp.parse('- c\n- d\n', reportBlockUse: false);
    expect(bp.trailingListMeta, isNull);

    bp.parse('- a\n\$\$ y\n- b\n', reportBlockUse: true);
    expect(bp.isFinalCutBoundary(9), isFalse);
    expect(bp.isFinalItemFreezeBoundary(9), isFalse);
    bp.parse('- a\n\$\$ y\n- b\n', reportBlockUse: false);
    expect(bp.isFinalCutBoundary(9), isTrue);
    expect(bp.isFinalItemFreezeBoundary(9), isTrue);

    // Bounded container-exit math abort at a terminated sibling item opener
    // blocks top-level cuts inside (0, 14) while allowing item freeze at 7.
    bp.parse('- \$\$ 0\n- \$\$ 1\n', reportBlockUse: true);
    expect(bp.isFinalCutBoundary(7), isFalse);
    expect(bp.isFinalItemFreezeBoundary(7), isTrue);
  });

  // A parse that reports its block use is a streaming one, whose records
  // are read before the next parse: it fills one records buffer from parse
  // to parse and builds no resumable table, and its records read as the
  // parse found them. Mutations: allocate a new buffer for each parse;
  // build the table for a parse that reports its block use.
  test('a parse reporting block use refills one records buffer', () {
    final ReusableNormalizedBlockParser bp = ReusableNormalizedBlockParser(
      const MarkdownOptions.gfm(),
    )..streamRecording = true;
    const String tail = 'Para one.\n\n## Heading\n\nPara two.\n\n- a\n';

    final Phase1Result first = bp.parse(
      tail,
      baseOffset: 40,
      baseLine: 5,
      recordAfter: 30,
      reportBlockUse: true,
    );
    final Int32List? firstRecords = first.boundaryRecords;
    expect(first.boundaryRecordCount, 4);
    expect(firstRecords, isNotNull);
    expect(first.resumableBoundaries, isNull);
    expect(
      <int>[for (int q = 0; q < 4; q++) firstRecords![q * 6]],
      <int>[40, 51, 63, 74],
    );

    // The tail's start is already decided, so the one record is past it.
    final Phase1Result second = bp.parse(
      'Only.\n\nOther.\n',
      baseOffset: 90,
      baseLine: 12,
      recordAfter: 90,
      reportBlockUse: true,
    );
    expect(second.boundaryRecordCount, 1);
    expect(identical(second.boundaryRecords, firstRecords), isTrue);
    expect(second.boundaryRecords![0], 97);
    expect(second.resumableBoundaries, isNull);

    final Phase1Result third = bp.parse(
      tail,
      baseOffset: 40,
      baseLine: 5,
      recordAfter: 30,
      reportBlockUse: true,
    );
    expect(identical(third.boundaryRecords, firstRecords), isTrue);
    expect(third.boundaryRecordCount, 4);
    expect(third.boundaryRecords![6], 51);

    final Phase1Result full = bp.parse(tail);
    expect(full.resumableBoundaries, isNotNull);
    expect(identical(full.boundaryRecords, firstRecords), isFalse);
  });

  test(
    'cliff1-math-opener-start-unterminated-and-confirm-past-close-hazards',
    () {
      const MarkdownOptions defaultOpts = MarkdownOptions();
      for (final MarkdownOptions opts in <MarkdownOptions>[
        defaultOpts,
        const MarkdownOptions.gfm(),
        const MarkdownOptions.commonMark(),
      ]) {
        final MarkdownEngine eng = MarkdownEngine(defaultOptions: opts);

        for (final _MathFenceCase entry in <_MathFenceCase>[
          (
            chunks: <String>['.\n\$\$9\n~~~\$\$\na\n~~~\n\$\$', '\u00A0'],
            expected: <Type>[ParagraphNode, CodeBlockNode, ParagraphNode],
          ),
          (
            chunks: <String>['.\n\$\$9\n~~~\$\$\na\n~~~\n\$\$', 'x'],
            expected: <Type>[ParagraphNode, CodeBlockNode, ParagraphNode],
          ),
          (
            chunks: <String>['.\n\$\$9\n~~~\$\$\na\n~~~\n\$\$', '\u00A0\n'],
            expected: <Type>[ParagraphNode, CodeBlockNode, ParagraphNode],
          ),
          (
            chunks: <String>['.\n\$\$9\n~~~\n\$\$\n~~~\n\$\$', 'x\n'],
            expected: <Type>[ParagraphNode, CodeBlockNode, ParagraphNode],
          ),
          (
            chunks: <String>['.\n\$\$9\n\$\$', 'x'],
            expected: <Type>[ParagraphNode],
          ),
          (
            chunks: <String>['.\n\$\$9\n\$\$', '\u00A0\n'],
            expected: <Type>[ParagraphNode],
          ),
          (
            chunks: <String>['.\n\$\$9\nb\n\$\$', '\u00A0\n'],
            expected: <Type>[ParagraphNode],
          ),
          (
            chunks: <String>['.\n\\[\nb\n\\]', '\u00A0\n'],
            expected: <Type>[ParagraphNode],
          ),
          (
            chunks: <String>['# H\n\$\$9\n~~~\$\$\na\n~~~\n\$\$', 'x\n'],
            expected: <Type>[
              HeadingNode,
              ParagraphNode,
              CodeBlockNode,
              ParagraphNode,
            ],
          ),
          (
            chunks: <String>['.\n\$\$9\n\$\$\n', '\u00A0\n'],
            expected: <Type>[ParagraphNode, MathBlockNode, ParagraphNode],
          ),
        ]) {
          final String label = escapeForReport(entry.chunks.join());
          _expectChunkedStreamParity(
            entry.chunks,
            opts,
            'math-opener-start ($label, math=${opts.math})',
            expectedBlockTypes: identical(opts, defaultOpts)
                ? entry.expected
                : null,
          );
        }

        if (opts.math) {
          for (final List<String> reverted in <List<String>>[
            <String>['.\n\$\$9\n~~~\$\$\na\n~~~\n\$\$', '\u00A0'],
            <String>['.\n\$\$9\n~~~\$\$\na\n~~~\n\$\$', 'x'],
            <String>['.\n\$\$9\n~~~\$\$\na\n~~~\n\$\$', '\u00A0\n'],
            <String>['.\n\$\$9\n~~~\n\$\$\n~~~\n\$\$', 'x\n'],
          ]) {
            final StreamingMarkdownController cHold =
                StreamingMarkdownController(options: opts);
            cHold.append(reverted[0]);
            expect(
              cHold.settledBlockCount,
              0,
              reason:
                  'must hold opener cut on unterminated confirm: '
                  '${escapeForReport(reverted[0])}',
            );
            cHold.append(reverted[1]);
            final MarkdownDocument fin = cHold.finish();
            expect(fin.toHtml(), startsWith('<p>.\n\$\$9</p>'));
            _expectEqualsFull(fin, eng.parse(cHold.buffer), 'reverted hold');
          }

          // Terminated plain closer without a skipped fence close line settles
          // the preceding paragraph immediately on chunk 0.
          final StreamingMarkdownController cClosed =
              StreamingMarkdownController(options: opts);
          cClosed.append('.\n\$\$9\n\$\$\n');
          expect(cClosed.settledBlockCount, 1);
          _expectMidStreamPrefixMatchesFull(
            cClosed,
            eng.parse(cClosed.buffer),
            opts,
            'terminated plain closer chunk 0',
          );
          cClosed.append('\u00A0\n');
          _expectMidStreamPrefixMatchesFull(
            cClosed,
            eng.parse(cClosed.buffer),
            opts,
            'terminated plain closer chunk 1',
          );
          _expectEqualsFull(
            cClosed.finish(),
            eng.parse(cClosed.buffer),
            'terminated plain closer finish',
          );

          // Terminated confirm-past-close also covers the boundary at the
          // opener's line start for both cuts and list item freezes.
          final StreamingMarkdownController cTerm = StreamingMarkdownController(
            options: opts,
          );
          cTerm.append('.\n\$\$9\n~~~\$\$\na\n~~~\n\$\$\n');
          expect(cTerm.settledBlockCount, 0);
          _expectMidStreamPrefixMatchesFull(
            cTerm,
            eng.parse(cTerm.buffer),
            opts,
            'terminated confirm-past-close chunk 0',
          );
          cTerm.replaceText('.\n\$\$9\n~~~\$\$\na\n~~~\n\$\$x\n');
          final MarkdownDocument fullTermRep = eng.parse(cTerm.buffer);
          _expectMidStreamPrefixMatchesFull(
            cTerm,
            fullTermRep,
            opts,
            'terminated confirm-past-close after replaceText',
            fullFinal: fullTermRep,
          );
          _expectEqualsFull(
            cTerm.finish(),
            fullTermRep,
            'terminated confirm-past-close finish',
          );

          final StreamingMarkdownController cListTerm =
              StreamingMarkdownController(options: opts);
          cListTerm.append('- a\n- \$\$9\n  ~~~\$\$\n  a\n  ~~~\n  \$\$\n');
          expect(debugFrozenListItemCount(cListTerm), 0);
          _expectMidStreamPrefixMatchesFull(
            cListTerm,
            eng.parse(cListTerm.buffer),
            opts,
            'list terminated confirm-past-close chunk 0',
          );
          cListTerm.append('- next\n');
          expect(debugFrozenListItemCount(cListTerm), 2);
          _expectMidStreamPrefixMatchesFull(
            cListTerm,
            eng.parse(cListTerm.buffer),
            opts,
            'list terminated confirm-past-close chunk 1',
          );
          _expectEqualsFull(
            cListTerm.finish(),
            eng.parse(cListTerm.buffer),
            'list terminated confirm-past-close finish',
          );

          final StreamingMarkdownController cListUnterm =
              StreamingMarkdownController(options: opts);
          cListUnterm.append('- z\n- a\n- \$\$9\n  \$\$');
          expect(debugFrozenListItemCount(cListUnterm), 1);
          _expectMidStreamPrefixMatchesFull(
            cListUnterm,
            eng.parse(cListUnterm.buffer),
            opts,
            'list unterminated confirm chunk 0',
          );
          cListUnterm.append('x\n');
          expect(debugFrozenListItemCount(cListUnterm), 2);
          _expectMidStreamPrefixMatchesFull(
            cListUnterm,
            eng.parse(cListUnterm.buffer),
            opts,
            'list unterminated confirm chunk 1',
          );
          _expectEqualsFull(
            cListUnterm.finish(),
            eng.parse(cListUnterm.buffer),
            'list unterminated confirm finish',
          );
        }
      }

      final ReusableNormalizedBlockParser bp = ReusableNormalizedBlockParser(
        defaultOpts,
      )..streamRecording = true;
      bp.parse('.\n\$\$9\n\$\$', reportBlockUse: true);
      expect(bp.isFinalCutBoundary(1), isTrue);
      expect(bp.isFinalCutBoundary(2), isFalse);
      expect(bp.isFinalItemFreezeBoundary(2), isFalse);
      bp.parse('.\n\$\$9\n\$\$', reportBlockUse: false);
      expect(bp.isFinalCutBoundary(2), isTrue);
      expect(bp.isFinalItemFreezeBoundary(2), isTrue);

      bp.parse('.\n\$\$9\n~~~\$\$\na\n~~~\n\$\$\n', reportBlockUse: true);
      expect(bp.isFinalCutBoundary(1), isTrue);
      expect(bp.isFinalCutBoundary(2), isFalse);
      expect(bp.isFinalItemFreezeBoundary(2), isFalse);
      expect(bp.isFinalCutBoundary(20), isFalse);
      expect(bp.isFinalCutBoundary(21), isTrue);
      expect(bp.isFinalItemFreezeBoundary(21), isTrue);
      bp.parse('.\n\$\$9\n~~~\$\$\na\n~~~\n\$\$\n', reportBlockUse: false);
      expect(bp.isFinalCutBoundary(2), isTrue);
      expect(bp.isFinalItemFreezeBoundary(2), isTrue);
    },
  );

  test('cliff1-table-whitespace-line-before-delimiter-context-hazard', () {
    const List<String> nonBlankWs = <String>['\u00A0', '\u2003', '\v', '\f'];
    const String nbspOneColTable =
        '<table>\n<thead>\n<tr>\n<th>\u00A0</th>\n</tr>\n</thead>\n</table>\n';
    for (final MarkdownOptions opts in <MarkdownOptions>[
      const MarkdownOptions(),
      const MarkdownOptions.gfm(),
      const MarkdownOptions.commonMark(),
    ]) {
      final MarkdownEngine eng = MarkdownEngine(defaultOptions: opts);
      final List<Type> expectedTwo = opts.gfmTables
          ? <Type>[ParagraphNode, TableNode]
          : <Type>[ParagraphNode];

      for (final String ws in nonBlankWs) {
        final String singleSrc = 'Hello\n| a | b |\n$ws\n| --- | --- |\n';
        _expectChunkedStreamParity(
          <String>[singleSrc],
          opts,
          'ws-before-delim single (${escapeForReport(ws)}, gfm=${opts.gfmTables})',
          expectedBlockTypes: <Type>[ParagraphNode],
        );

        _expectChunkedStreamParity(
          <String>[singleSrc, '# Next\n'],
          opts,
          'ws-before-delim + heading (${escapeForReport(ws)}, gfm=${opts.gfmTables})',
          expectedBlockTypes: <Type>[ParagraphNode, HeadingNode],
        );

        _expectChunkedStreamParity(
          <String>['x\na\n$ws\n', '|-\n'],
          opts,
          'ws-before-delim split-chunk (${escapeForReport(ws)}, gfm=${opts.gfmTables})',
          expectedBlockTypes: expectedTwo,
        );
        if (opts.gfmTables) {
          expect(
            eng.renderToHtml('x\na\n$ws\n|-\n'),
            '<p>x\na</p>\n<table>\n<thead>\n<tr>\n<th>$ws</th>\n</tr>\n</thead>\n</table>\n',
          );
        }

        if (opts.gfmTables) {
          final StreamingMarkdownController cHold = StreamingMarkdownController(
            options: opts,
          );
          cHold.append(singleSrc);
          expect(
            cHold.settledBlockCount,
            0,
            reason:
                'single paragraph stays active until interrupted: '
                '${escapeForReport(ws)}',
          );
          cHold.append('# Next\n');
          expect(cHold.settledBlockCount, 1);
          expect(
            cHold.settledBlocks
                .map((MarkdownBlockNode b) => b.runtimeType)
                .toList(),
            <Type>[ParagraphNode],
          );
          _expectMidStreamPrefixMatchesFull(
            cHold,
            eng.parse(cHold.buffer),
            opts,
            'settle paragraph before heading (${escapeForReport(ws)})',
          );
          cHold.replaceText('$singleSrc| 1 | 2 |\n');
          final MarkdownDocument fullRep = eng.parse(cHold.buffer);
          _expectMidStreamPrefixMatchesFull(
            cHold,
            fullRep,
            opts,
            'reopen after ws-before-delim (${escapeForReport(ws)})',
            fullFinal: fullRep,
          );
          _expectEqualsFull(
            cHold.finish(),
            fullRep,
            'finish after ws-before-delim replaceText (${escapeForReport(ws)})',
          );
        }
      }

      for (final (String shortSrc, String paraHtml) in <(String, String)>[
        ('x\na\n\u00A0\n|-\n', '<p>x\na</p>\n'),
        ('q\np\n\u00A0\n|-\n', '<p>q\np</p>\n'),
      ]) {
        _expectChunkedStreamParity(
          <String>[shortSrc],
          opts,
          'short ws-before-delim (${escapeForReport(shortSrc)}, gfm=${opts.gfmTables})',
          expectedBlockTypes: expectedTwo,
        );
        if (opts.gfmTables) {
          expect(eng.renderToHtml(shortSrc), '$paraHtml$nbspOneColTable');
        }
      }
    }

    final ReusableNormalizedBlockParser bp = ReusableNormalizedBlockParser(
      const MarkdownOptions(),
    )..streamRecording = true;
    bp.parse('Hello\n| a | b |\n\u00A0\n| --- | --- |\n', reportBlockUse: true);
    expect(bp.isFinalCutBoundary(15), isTrue);
    expect(bp.isFinalCutBoundary(16), isTrue);
    expect(bp.isFinalItemFreezeBoundary(16), isTrue);
    expect(bp.isFinalCutBoundary(17), isTrue);
    expect(bp.isFinalItemFreezeBoundary(17), isTrue);
    bp.parse(
      'Hello\n| a | b |\n\u00A0\n| --- | --- |\n',
      reportBlockUse: false,
    );
    expect(bp.isFinalCutBoundary(16), isTrue);
    expect(bp.isFinalItemFreezeBoundary(16), isTrue);
  });

  test('cliff1-table-unterminated-delimiter-single-owner-hazard', () {
    const List<String> nonBlankWs = <String>['\u00A0', '\u2003', '\v', '\f'];
    for (final MarkdownOptions opts in <MarkdownOptions>[
      const MarkdownOptions(),
      const MarkdownOptions.gfm(),
    ]) {
      final MarkdownEngine eng = MarkdownEngine(defaultOptions: opts);

      for (final String ws in nonBlankWs) {
        final String nonTableLead = '> # H\n| a | b |\n$ws\n| --- | --- |';
        _expectChunkedStreamParity(
          <String>[nonTableLead],
          opts,
          'quote + 2-col + ws + unterminated delim (${escapeForReport(ws)})',
          expectedBlockTypes: <Type>[BlockQuoteNode, ParagraphNode],
        );
        _expectChunkedStreamParity(
          <String>['$nonTableLead\n'],
          opts,
          'quote + 2-col + ws + terminated delim (${escapeForReport(ws)})',
          expectedBlockTypes: <Type>[BlockQuoteNode, ParagraphNode],
        );
      }

      for (final String lead in <String>[
        '> # H\n| a | b |\n| --- | --- |',
        for (final String ws in nonBlankWs) '> # H\n$ws\n|-',
      ]) {
        final String tag = escapeForReport(lead);

        _expectChunkedStreamParity(
          <String>[lead],
          opts,
          'quote + in-place unterminated delim eof ($tag)',
          expectedBlockTypes: <Type>[BlockQuoteNode, TableNode],
        );

        final StreamingMarkdownController cUnterm = StreamingMarkdownController(
          options: opts,
        );
        cUnterm.append(lead);
        expect(
          cUnterm.settledBlockCount,
          0,
          reason:
              'must not settle preceding block while delimiter row is '
              'unterminated ($tag)',
        );
        _expectMidStreamPrefixMatchesFull(
          cUnterm,
          eng.parse(cUnterm.buffer),
          opts,
          'quote + in-place unterminated delim ($tag)',
        );
        cUnterm.append(' x\n');
        expect(
          cUnterm.currentDocument.blocks
              .map((MarkdownBlockNode b) => b.runtimeType)
              .toList(),
          <Type>[BlockQuoteNode, ParagraphNode],
        );
        _expectEqualsFull(
          cUnterm.finish(),
          eng.parse(cUnterm.buffer),
          'quote + in-place reverted delim ($tag)',
        );

        _expectChunkedStreamParity(
          <String>[lead, ' x\n'],
          opts,
          'quote + in-place reverted delim parity ($tag)',
          expectedBlockTypes: <Type>[BlockQuoteNode, ParagraphNode],
        );

        final StreamingMarkdownController cConfirm =
            StreamingMarkdownController(options: opts);
        cConfirm.append(lead);
        expect(cConfirm.settledBlockCount, 0);
        cConfirm.append('\n');
        expect(cConfirm.settledBlockCount, 1);
        _expectMidStreamPrefixMatchesFull(
          cConfirm,
          eng.parse(cConfirm.buffer),
          opts,
          'quote + in-place confirmed delim ($tag)',
        );
        _expectEqualsFull(
          cConfirm.finish(),
          eng.parse(cConfirm.buffer),
          'quote + in-place confirmed delim finish ($tag)',
        );

        _expectChunkedStreamParity(
          <String>[lead, '\n'],
          opts,
          'quote + in-place confirmed delim parity ($tag)',
          expectedBlockTypes: <Type>[BlockQuoteNode, TableNode],
        );
      }

      // Self-closed block before a split paragraph-tail table with an
      // unterminated delimiter settles at its own boundary while the paragraph
      // and table stay together in `_tail`.
      final StreamingMarkdownController cPre = StreamingMarkdownController(
        options: opts,
      );
      cPre.append('# Pre\nHello\n| a | b |\n| --- | --- |');
      expect(cPre.settledBlockCount, 1);
      _expectMidStreamPrefixMatchesFull(
        cPre,
        eng.parse(cPre.buffer),
        opts,
        'heading before split unterminated table chunk 0',
      );
      cPre.append(' x\n');
      _expectMidStreamPrefixMatchesFull(
        cPre,
        eng.parse(cPre.buffer),
        opts,
        'heading before reverted split table chunk 1',
      );
      _expectEqualsFull(
        cPre.finish(),
        eng.parse(cPre.buffer),
        'heading before reverted split table finish',
      );

      // List item freezing holds the item immediately before an item whose
      // table delimiter row is unterminated, while freezing earlier items.
      final StreamingMarkdownController cList = StreamingMarkdownController(
        options: opts,
      );
      cList.append('- z\n- a\n- | x | y |\n  | - | - |');
      expect(debugFrozenListItemCount(cList), 1);
      _expectMidStreamPrefixMatchesFull(
        cList,
        eng.parse(cList.buffer),
        opts,
        'list unterminated table delim chunk 0',
      );
      cList.append(' nope\n- d\n');
      expect(debugFrozenListItemCount(cList), 3);
      _expectMidStreamPrefixMatchesFull(
        cList,
        eng.parse(cList.buffer),
        opts,
        'list reverted table delim chunk 1',
      );
      _expectEqualsFull(
        cList.finish(),
        eng.parse(cList.buffer),
        'list reverted table delim finish',
      );
    }

    final ReusableNormalizedBlockParser bp = ReusableNormalizedBlockParser(
      const MarkdownOptions(),
    )..streamRecording = true;

    // Split paragraph-tail table (`lastNl != -1`), unterminated vs terminated.
    bp.parse('Hello\n| a | b |\n| --- | --- |', reportBlockUse: true);
    expect(bp.isFinalCutBoundary(5), isTrue);
    expect(bp.isFinalCutBoundary(6), isFalse);
    expect(bp.isFinalItemFreezeBoundary(6), isFalse);
    expect(bp.isFinalCutBoundary(29), isFalse);
    bp.parse('Hello\n| a | b |\n| --- | --- |', reportBlockUse: false);
    expect(bp.isFinalCutBoundary(6), isTrue);
    expect(bp.isFinalItemFreezeBoundary(6), isTrue);
    bp.parse('Hello\n| a | b |\n| --- | --- |\n', reportBlockUse: true);
    expect(bp.isFinalCutBoundary(6), isTrue);
    expect(bp.isFinalItemFreezeBoundary(6), isTrue);

    // Non-table 2-column delimiter after U+00A0 line has no confirmation hazard.
    bp.parse('> # H\n| a | b |\n\u00A0\n| --- | --- |', reportBlockUse: true);
    expect(bp.isFinalCutBoundary(6), isTrue);
    expect(bp.isFinalItemFreezeBoundary(6), isTrue);

    // In-place converted table (`lastNl == -1`), unterminated vs terminated.
    for (final String inPlaceSrc in const <String>[
      '> # H\n| a | b |\n| --- | --- |',
      '> # H\n\u00A0\n|-',
    ]) {
      bp.parse(inPlaceSrc, reportBlockUse: true);
      expect(bp.isFinalCutBoundary(5), isTrue);
      expect(bp.isFinalCutBoundary(6), isFalse);
      expect(bp.isFinalItemFreezeBoundary(6), isFalse);
      expect(bp.isFinalCutBoundary(inPlaceSrc.length), isFalse);
      bp.parse(inPlaceSrc, reportBlockUse: false);
      expect(bp.isFinalCutBoundary(6), isTrue);
      expect(bp.isFinalItemFreezeBoundary(6), isTrue);
      bp.parse('$inPlaceSrc\n', reportBlockUse: true);
      expect(bp.isFinalCutBoundary(6), isTrue);
      expect(bp.isFinalItemFreezeBoundary(6), isTrue);
    }
  });

  // A stray `<b>` above a medium document keeps the stream off base to the
  // end. The fold cursor lets each block under it settle, so each chunk's
  // tail parse reads the blocks since the last cut and its fold walks
  // them from the snapshot stored with the last settled block: both stay
  // a bounded multiple of the document, and so does the source the folds
  // read, each from the first block it walks on. A stray `<u>` or
  // `<font>`, which the sanitizer unwraps, costs the same. Mutations:
  // settle nothing a run holds (red: the tail-parse units); fold every
  // chunk from the stream's start (red: the walked blocks); read the whole
  // buffer each fold (red: the source units); let the sanitizer's walk
  // write the builder's tree (red: the `<u>` and `<font>` documents after
  // a resume differ from a full parse).
  test('a stray <b> stream in 200 chunks parses and folds linearly', () {
    final String bold = buildStrayBoldBlockDocument();
    for (final (String open, MarkdownOptions options)
        in <(String, MarkdownOptions)>[
          for (final String open in <String>[
            '<b>',
            '<u>',
            '<font color="red">',
          ]) ...<(String, MarkdownOptions)>[
            (open, const MarkdownOptions.github()),
            (open, const MarkdownOptions.githubComment()),
          ],
        ]) {
      final String source = bold.replaceFirst('<b>', open);
      final MarkdownEngine engine = MarkdownEngine(defaultOptions: options);
      final int size = (source.length + 199) ~/ 200;
      final List<String> chunks = <String>[
        for (int i = 0; i < source.length; i += size)
          source.substring(
            i,
            i + size < source.length ? i + size : source.length,
          ),
      ];
      final StreamingMarkdownController c = StreamingMarkdownController(
        engine: engine,
      );
      debugResetStreamingCounters();
      final (
        (MarkdownDocument finished, int walked),
        int read,
      ) = countFoldSourceUnits(
        () => countFoldWalkedBlocks(() {
          for (final String chunk in chunks) {
            c.append(chunk);
          }
          return c.finish();
        }),
      );
      final MarkdownDocument full = engine.parse(source);
      _expectEqualsFull(finished, full, 'stray $open under $options');
      final int markdownBlocks = documentMarkdownLayer(full).length;
      expect(
        debugStreamingTailParseUnits,
        lessThan(3 * source.length),
        reason: '$open $options',
      );
      expect(walked, lessThan(4 * markdownBlocks), reason: '$open $options');
      // Each fold reads the source from the first block it walks on.
      expect(read, lessThan(3 * source.length), reason: '$open $options');
    }
  });

  group('streams with definitions', _definitionStreamCosts);

  // A stream holding no definition replaces no provisional layer, resolves
  // no footnote section, resolves no fast path against the tables and
  // copies none of its settled text, whatever the options; reading a
  // bracketed label is what the stream keeps for a later definition.
  // Mutations: replace the provisional layer after every tail parse; read
  // the frozen items' text for a list's looseness through the kept text.
  test('a stream holding no definition takes no definition step', () {
    final String text =
        '${_buildBody(4)}'
        '| a | b |\n| - | - |\n| 1 | 2 |\n| 3 | 4 |\n\n'
        '- [x] done <b>tag</b>\n- [ ] open\n\n- loose item\n\n'
        'See [not a label] and ![image](https://example.com/i.png).\n\n'
        '<div>\n\nblock html\n\n</div>\n\n'
        'Last line.\n';
    for (final (String name, MarkdownOptions options)
        in <(String, MarkdownOptions)>[
          ('gfm', const MarkdownOptions.gfm()),
          ('extended', const MarkdownOptions.extended()),
          ('github', const MarkdownOptions.github()),
        ]) {
      for (final int size in <int>[1, 7, 40]) {
        final MarkdownEngine engine = MarkdownEngine(defaultOptions: options);
        final StreamingMarkdownController c = StreamingMarkdownController(
          engine: engine,
          options: options,
        );
        debugResetStreamingCounters();
        for (final String chunk in _sizedChunks(text, size)) {
          c.append(chunk);
        }
        final String why = '$name in chunks of $size';
        expect(c.settledPrefixBlockCount, greaterThan(10), reason: why);
        _expectEqualsFull(c.finish(), engine.parse(text), why);
        expect(debugStreamingTailParses, greaterThan(0), reason: why);
        expect(debugStreamingDefinitionSteps, 0, reason: why);
      }
    }
    // The count reads the steps: one definition takes them.
    final StreamingMarkdownController c = StreamingMarkdownController(
      options: const MarkdownOptions.gfm(),
    );
    debugResetStreamingCounters();
    for (final String chunk in _sizedChunks(
      '${text}Cite[^n].\n\n[^n]: n\n',
      7,
    )) {
      c.append(chunk);
    }
    expect(debugStreamingDefinitionSteps, greaterThan(0));
  });
}

/// [text] in [count] chunks of equal length, as the release gate splits its
/// streamed documents.
List<String> _equalChunks(String text, int count) => <String>[
  for (int i = 0; i < count; i++)
    text.substring(
      (i * text.length) ~/ count,
      ((i + 1) * text.length) ~/ count,
    ),
];

/// [text] in chunks of [size] code units.
List<String> _sizedChunks(String text, int size) => <String>[
  for (int i = 0; i < text.length; i += size)
    text.substring(i, i + size < text.length ? i + size : text.length),
];

/// The work a stream of a document holding definitions did: the code units
/// its tail parses read plus those of the settled runs it resolved again.
final class _DefinitionStreamWork {
  _DefinitionStreamWork(String text, int chunks, MarkdownOptions options) {
    final MarkdownEngine engine = MarkdownEngine(defaultOptions: options);
    debugResetStreamingCounters();
    final StreamingMarkdownController c = StreamingMarkdownController(
      engine: engine,
      options: options,
    );
    for (final String chunk in _equalChunks(text, chunks)) {
      c.append(chunk);
      final int settled = c.settledPrefixBlockCount;
      if (settled > 0 && firstSettledAppend < 0) {
        firstSettledAppend = appends;
      }
      if (settled == 0 && firstSettledAppend >= 0) {
        unsettledAfterFirstSettle++;
      }
      appends++;
    }
    fullParsesBeforeFinish = debugStreamingFullParses;
    final MarkdownDocument finished = c.finish();
    units = debugStreamingTailParseUnits + debugStreamingReresolveUnits;
    fullParses = debugStreamingFullParses;
    bodiesResolved = debugStreamingFootnoteBodiesResolved;
    footnotes = finished.footnotes.length;
    _expectEqualsFull(finished, engine.parse(text), 'finished stream');
  }

  int appends = 0;
  int firstSettledAppend = -1;
  int unsettledAfterFirstSettle = 0;
  int fullParsesBeforeFinish = 0;
  int fullParses = 0;
  int units = 0;
  int bodiesResolved = 0;
  int footnotes = 0;
}

void _definitionStreamCosts() {
  const MarkdownOptions gfm = MarkdownOptions.gfm();
  const MarkdownOptions extended = MarkdownOptions.extended();

  // Mutations: every definition change resolves every settled run again;
  // finish() takes the full parse when the stream holds a definition;
  // settledPrefixBlockCount reports 0 while the stream holds a definition;
  // a footnote body is never reused from the step before.
  test('the medium document parses a fixed multiple of its length, settles '
      'from its first blocks on and keeps its footnote bodies', () {
    final String text = mediumDefinitionsDocument();
    final _DefinitionStreamWork work = _DefinitionStreamWork(text, 200, gfm);
    expect(work.fullParses, 0, reason: 'full parses');
    expect(work.units, lessThanOrEqualTo(3 * text.length), reason: 'units');
    expect(work.firstSettledAppend, inInclusiveRange(0, 5));
    expect(work.unsettledAfterFirstSettle, 0);
    expect(work.footnotes, 19);
    expect(
      work.bodiesResolved,
      lessThanOrEqualTo(2 * work.footnotes),
      reason: 'footnote bodies resolved',
    );
  });

  // Mutation: every definition change resolves every settled run again.
  test('the ten-fold document with ten times the definitions parses at most '
      'ten times the one-fold document\'s work plus one document length', () {
    final String one = mediumDefinitionsDocument();
    final String ten = mediumDefinitionsDocument(
      copies: 10,
      distinctLabels: true,
    );
    final _DefinitionStreamWork onefold = _DefinitionStreamWork(one, 200, gfm);
    // The same chunk length as the one-fold stream.
    final _DefinitionStreamWork tenfold = _DefinitionStreamWork(ten, 2000, gfm);
    expect(tenfold.fullParses, 0);
    expect(tenfold.unsettledAfterFirstSettle, 0);
    expect(
      tenfold.units,
      lessThanOrEqualTo(10 * onefold.units + one.length),
      reason: 'ten-fold ${tenfold.units} against one-fold ${onefold.units}',
    );
    expect(tenfold.bodiesResolved, lessThanOrEqualTo(2 * tenfold.footnotes));
  });

  /// Streams [settledText] in 7-code-unit chunks, then appends [definitions]
  /// in one chunk, and returns the counters that append moved.
  ({int runs, int units}) defineAfterUses(
    MarkdownOptions options,
    String settledText,
    String definitions,
  ) {
    final MarkdownEngine engine = MarkdownEngine(defaultOptions: options);
    final StreamingMarkdownController c = StreamingMarkdownController(
      engine: engine,
      options: options,
    );
    for (final String chunk in _sizedChunks(settledText, 7)) {
      c.append(chunk);
    }
    expect(c.settledPrefixBlockCount, greaterThan(40));
    debugResetStreamingCounters();
    c.append(definitions);
    final ({int runs, int units}) moved = (
      runs: debugStreamingReresolvedRuns,
      units: debugStreamingReresolveUnits,
    );
    expect(debugStreamingFullParses, 0);
    final String text = '$settledText$definitions';
    _expectEqualsFull(c.currentDocument, engine.parse(text), 'after define');
    _expectEqualsFull(c.finish(), engine.parse(text), 'finish');
    return moved;
  }

  String plainParagraphs(int count) => <String>[
    for (int i = 0; i < count; i++) 'Plain paragraph $i with *text*.\n\n',
  ].join();

  // Mutation: every definition change resolves every settled run again.
  test('link definitions after every block resolve again only the blocks '
      'that use them', () {
    const String uses = 'Use [a] one.\n\nUse [b] two.\n\nUse [a] and [b].\n\n';
    final ({int runs, int units}) moved = defineAfterUses(
      gfm,
      '$uses${plainParagraphs(50)}',
      '[a]: /a\n\n[b]: /b\n',
    );
    expect(moved.runs, 3);
    expect(moved.units, lessThanOrEqualTo(uses.length));
  });

  // Mutation: every settled run is a candidate of an abbreviation key that
  // takes effect.
  test('an abbreviation defined after every block resolves again only the '
      'blocks that hold its key', () {
    const String uses = 'The AST one.\n\nThe AST two.\n\n';
    final ({int runs, int units}) moved = defineAfterUses(
      extended,
      '$uses${plainParagraphs(50)}',
      '*[AST]: Abstract Syntax Tree\n',
    );
    expect(moved.runs, 2);
    expect(moved.units, lessThanOrEqualTo(uses.length));
  });

  // Mutation: a footnote body that changes puts its key in the change set.
  test('a footnote body streaming in resolves no settled block again and '
      'announces nothing', () {
    const MarkdownEngine engine = MarkdownEngine(defaultOptions: extended);
    final StreamingMarkdownController c = StreamingMarkdownController(
      engine: engine,
      options: extended,
    );
    for (final String chunk in _sizedChunks(
      'Cite [^n] here.\n\nNext.\n\n',
      1,
    )) {
      c.append(chunk);
    }
    expect(c.settledPrefixBlockCount, greaterThan(0));
    final String body = List<String>.filled(40, 'word').join(' ');
    int? runsAtDefinition;
    Object? citingIdentity;
    int zeroNotifications = 0;
    int bodyAppends = 0;
    c.addListener(() {
      if (runsAtDefinition != null && c.settledPrefixBlockCount == 0) {
        zeroNotifications++;
      }
    });
    for (final String chunk in _sizedChunks('[^n]: $body\n', 1)) {
      c.append(chunk);
      if (runsAtDefinition == null) {
        if (c.currentDocument.footnotes.isNotEmpty) {
          runsAtDefinition = debugStreamingReresolvedRuns;
          citingIdentity = c.settledBlocks[0].contentIdentity;
        }
      } else {
        bodyAppends++;
      }
    }
    expect(bodyAppends, greaterThan(150));
    expect(debugStreamingReresolvedRuns, runsAtDefinition);
    expect(
      identical(c.settledBlocks[0].contentIdentity, citingIdentity),
      isTrue,
    );
    expect(zeroNotifications, 0);
    final String text = 'Cite [^n] here.\n\nNext.\n\n[^n]: $body\n';
    _expectEqualsFull(c.currentDocument, engine.parse(text), 'streamed');
    _expectEqualsFull(c.finish(), engine.parse(text), 'finish');
  });

  // Mutation: allocate a log for every block a stream resolves.
  test('a bracket-heavy stream with no definitions logs one read per '
      'reference candidate and nothing for other blocks', () {
    final StringBuffer text = StringBuffer();
    final List<ResolutionLogEntry> expected = <ResolutionLogEntry>[];
    for (int i = 0; i < 60; i++) {
      if (i % 3 == 0) {
        text.write('Paragraph $i cites [ref-$i] here.\n\n');
        expected.add(LinkLabelRead.miss('ref-$i'));
      } else {
        text.write('Paragraph $i has an [inline](/u-$i) link and `[x]`.\n\n');
      }
    }
    debugResetStreamingCounters();
    final StreamingMarkdownController c = StreamingMarkdownController(
      engine: _gfmEngine,
      options: const MarkdownOptions.gfm(),
    );
    for (final String chunk in _equalChunks(text.toString(), 50)) {
      c.append(chunk);
    }
    expect(c.settledPrefixBlockCount, greaterThan(40));
    final List<List<ResolutionLogEntry>?> logs = debugStreamingResolutionLogs(
      c,
    );
    expect(
      logs.whereType<List<ResolutionLogEntry>>().length,
      expected.length,
      reason: 'blocks with a log',
    );
    expect(<ResolutionLogEntry>[
      for (final List<ResolutionLogEntry>? log in logs) ...?log,
    ], expected);
    expect(debugStreamingReresolvedRuns, 0);
  });

  // Mutation: the paragraph fast path takes no chunk while the stream holds
  // a definition.
  test('the paragraph fast path takes chunks while the stream holds a '
      'definition', () {
    final String text =
        '[a]: /a\n\nLead paragraph.\n\n'
        '${List<String>.filled(60, 'Uses [a] and more words').join(' ')}';
    final StreamingMarkdownController c = StreamingMarkdownController(
      engine: _gfmEngine,
      options: const MarkdownOptions.gfm(),
    );
    final List<String> chunks = _sizedChunks(text, 5);
    int i = 0;
    for (; i < chunks.length && c.settledPrefixBlockCount < 1; i++) {
      c.append(chunks[i]);
    }
    expect(c.currentDocument.linkDefinitions.keys, contains('a'));
    debugResetStreamingCounters();
    for (; i < chunks.length; i++) {
      c.append(chunks[i]);
    }
    expect(debugStreamingFastInlineAppends, greaterThan(chunks.length ~/ 2));
    _expectEqualsFull(c.currentDocument, _gfmEngine.parse(text), 'streamed');
  });
}
