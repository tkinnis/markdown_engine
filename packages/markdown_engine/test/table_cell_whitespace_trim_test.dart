import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/block_parser.dart'
    show ReusableNormalizedBlockParser, normalizeMarkdownSource;
import 'package:markdown_engine/src/document.dart'
    show cachedResumableBoundaries;
import 'package:markdown_engine/src/incremental.dart' show fellBackToFullParse;
import 'package:markdown_engine/src/streaming.dart';
import 'package:markdown_engine/src/unicode.dart';
import 'package:test/test.dart';

import 'support/streamed_table_oracle.dart';

/// All non-LF/CR code points stripped by `String.trim()` beyond `U+0020` and
/// `U+0009`.
const List<String> _nonBlankTrimWs = <String>[
  '\v',
  '\f',
  '\u0085',
  '\u00A0',
  '\u1680',
  '\u2000',
  '\u2001',
  '\u2002',
  '\u2003',
  '\u2004',
  '\u2005',
  '\u2006',
  '\u2007',
  '\u2008',
  '\u2009',
  '\u200A',
  '\u2028',
  '\u2029',
  '\u202F',
  '\u205F',
  '\u3000',
  '\uFEFF',
];

/// Code points in [_nonBlankTrimWs] where `isUnicodeWhitespace` is `false`.
const Set<String> _nonUnicodeWhitespaceSet = <String>{
  '\v',
  '\u0085',
  '\u2028',
  '\u2029',
  '\uFEFF',
};

const List<MarkdownOptions> _pinnedPresets = <MarkdownOptions>[
  MarkdownOptions(),
  MarkdownOptions.gfm(),
  MarkdownOptions.commonMark(),
];

String _wsHex(String ws) =>
    'U+${ws.codeUnitAt(0).toRadixString(16).toUpperCase().padLeft(4, '0')}';

String _presetLabel(MarkdownOptions opts) {
  if (opts.alerts) {
    return 'default';
  }
  if (opts.gfmTables) {
    return 'gfm';
  }
  return 'commonMark';
}

List<String> _lineChunks(String source) {
  final List<String> out = <String>[];
  int cursor = 0;
  while (cursor < source.length) {
    final int nl = source.indexOf('\n', cursor);
    final int end = nl == -1 ? source.length : nl + 1;
    out.add(source.substring(cursor, end));
    cursor = end;
  }
  return out;
}

String _table1(String h, [String? d]) {
  final String body = d == null
      ? ''
      : '<tbody>\n<tr>\n<td>$d</td>\n</tr>\n</tbody>\n';
  return '<table>\n<thead>\n<tr>\n<th>$h</th>\n</tr>\n</thead>\n$body</table>\n';
}

String _table2(String h1, String h2, [List<(String, String)>? rows]) {
  final StringBuffer sb = StringBuffer()
    ..writeln('<table>')
    ..writeln('<thead>')
    ..writeln('<tr>')
    ..writeln('<th>$h1</th>')
    ..writeln('<th>$h2</th>')
    ..writeln('</tr>')
    ..writeln('</thead>');
  if (rows != null && rows.isNotEmpty) {
    sb.writeln('<tbody>');
    for (final (String c1, String c2) in rows) {
      sb
        ..writeln('<tr>')
        ..writeln('<td>$c1</td>')
        ..writeln('<td>$c2</td>')
        ..writeln('</tr>');
    }
    sb.writeln('</tbody>');
  }
  sb.writeln('</table>');
  return sb.toString();
}

String _table2Row(String h1, String h2, String c1, String c2) =>
    _table2(h1, h2, <(String, String)>[(c1, c2)]);

String _table2Rows3(
  String h1,
  String h2,
  (String, String) r1,
  (String, String) r2,
  (String, String) r3,
) => _table2(h1, h2, <(String, String)>[r1, r2, r3]);

String _boundaryDiff(MarkdownDocument a, MarkdownDocument b) => recordDiff(
  boundaryRecords(cachedResumableBoundaries(a)),
  boundaryRecords(cachedResumableBoundaries(b)),
  strict: false,
);

String _table3(String h1, String h2, String h3) =>
    '<table>\n<thead>\n<tr>\n<th>$h1</th>\n<th>$h2</th>\n<th>$h3</th>\n</tr>\n</thead>\n</table>\n';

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
  expect(c.currentDocument.source, c.buffer, reason: '$why: source');
  final String? norm = debugStreamingNormalizedText(c);
  if (norm != null) {
    expect(
      norm,
      normalizeMarkdownSource(c.buffer),
      reason: '$why: normalized text',
    );
  }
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
    expect(sb.runtimeType, mb.runtimeType, reason: '$why: settled[$b] type');
    expect(sb.span, mb.span, reason: '$why: settled[$b] span');
    expect(sb.contentHash, mb.contentHash, reason: '$why: settled[$b] hash');
    expect(
      htmlRenderer.render(<MarkdownBlockNode>[sb]),
      htmlRenderer.render(<MarkdownBlockNode>[mb]),
      reason: '$why: settled[$b] html',
    );
    if (fullFinal != null) {
      final MarkdownBlockNode fb = fullFinal.blocks[b];
      expect(sb.runtimeType, fb.runtimeType, reason: '$why: final[$b] type');
      expect(sb.span, fb.span, reason: '$why: final[$b] span');
      expect(sb.contentHash, fb.contentHash, reason: '$why: final[$b] hash');
      expect(
        htmlRenderer.render(<MarkdownBlockNode>[sb]),
        htmlRenderer.render(<MarkdownBlockNode>[fb]),
        reason: '$why: final[$b] html',
      );
    }
  }
}

void _expectChunkedStreamParity(
  List<String> chunks,
  MarkdownOptions options,
  String why, {
  List<Type>? expectedBlockTypes,
  bool allowDefinitionDiscard = false,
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
    if (!allowDefinitionDiscard) {
      expect(
        discardSignals,
        0,
        reason: '$why: unexpected discard at chunk $idx',
      );
    }
    final MarkdownDocument fullAtChunk = eng.parse(c.buffer);
    _expectMidStreamPrefixMatchesFull(
      c,
      fullAtChunk,
      options,
      '$why chunk $idx',
      fullFinal: allowDefinitionDiscard ? null : fullFinal,
    );
    expect(
      c.currentDocument.toHtml(),
      fullAtChunk.toHtml(),
      reason: '$why chunk $idx: currentDocument html',
    );
    expect(
      blockSpans(c.currentDocument),
      blockSpans(fullAtChunk),
      reason: '$why chunk $idx: currentDocument spans',
    );
  }

  final MarkdownDocument finished = c.finish();
  if (!allowDefinitionDiscard) {
    expect(discardSignals, 0, reason: '$why: unexpected discard at finish');
  }
  _expectEqualsFull(finished, fullFinal, '$why finish');
}

void _expectFullAndStreamOutput(
  String source,
  MarkdownOptions options,
  String expectedHtml,
  String why, {
  List<Type>? expectedBlockTypes,
  bool allowDefinitionDiscard = false,
}) {
  final MarkdownEngine eng = MarkdownEngine(defaultOptions: options);
  final MarkdownDocument full = eng.parse(source);
  expect(full.toHtml(), expectedHtml, reason: '$why: full html');
  if (expectedBlockTypes != null) {
    expect(
      full.blocks.map((MarkdownBlockNode b) => b.runtimeType).toList(),
      expectedBlockTypes,
      reason: '$why: full block types',
    );
  }

  final StreamingMarkdownController one = StreamingMarkdownController(
    options: options,
  );
  one.append(source);
  _expectMidStreamPrefixMatchesFull(
    one,
    full,
    options,
    '$why one-chunk mid',
    fullFinal: full,
  );
  expect(
    one.currentDocument.toHtml(),
    expectedHtml,
    reason: '$why one-chunk mid html',
  );
  _expectEqualsFull(one.finish(), full, '$why one-chunk finish');

  _expectChunkedStreamParity(
    _lineChunks(source),
    options,
    '$why line-by-line',
    expectedBlockTypes: expectedBlockTypes,
    allowDefinitionDiscard: allowDefinitionDiscard,
  );
}

void main() {
  test(
    'unit: unicode.dart space-and-tab trim and blank-line helpers recognise only U+0020 and U+0009',
    () {
      expect(isSpaceOrTab(0x20), isTrue);
      expect(isSpaceOrTab(0x09), isTrue);
      expect(isSpaceOrTab(0x0A), isFalse);
      expect(isSpaceOrTab(0x0D), isFalse);
      expect(isSpaceOrTab(0x00), isFalse);

      expect(isBlankSpacesAndTabs(''), isTrue);
      expect(isBlankSpacesAndTabs(' '), isTrue);
      expect(isBlankSpacesAndTabs('\t'), isTrue);
      expect(isBlankSpacesAndTabs('  \t \t  '), isTrue);
      expect(isBlankSpacesAndTabs(' a'), isFalse);
      expect(isBlankSpacesAndTabs('a '), isFalse);
      expect(isBlankSpacesAndTabsSlice('abc', 2, 2), isTrue);
      expect(isBlankSpacesAndTabsSlice('a \t b', 1, 4), isTrue);
      expect(isBlankSpacesAndTabsSlice('a \t b', 1, 5), isFalse);

      expect(trimLeadingSpacesAndTabsStart('  \tabc', 0, 6), 3);
      expect(trimTrailingSpacesAndTabsEnd('abc\t  ', 0, 6), 3);
      expect(trimSpacesAndTabs(''), '');
      expect(trimSpacesAndTabs(' \t '), '');
      expect(trimSpacesAndTabs('\ta\t'), 'a');
      expect(trimSpacesAndTabsSlice('a \t b', 1, 4), '');
      expect(trimSpacesAndTabsSlice('x \tab\t y', 1, 7), 'ab');

      const String plain = 'hello';
      expect(identical(trimSpacesAndTabs(plain), plain), isTrue);

      for (final String w in _nonBlankTrimWs) {
        final String hex = _wsHex(w);
        expect(isSpaceOrTab(w.codeUnitAt(0)), isFalse, reason: hex);
        expect(isBlankSpacesAndTabs(w), isFalse, reason: hex);
        expect(isBlankSpacesAndTabs('  $w'), isFalse, reason: hex);
        expect(isBlankSpacesAndTabs('$w  '), isFalse, reason: hex);
        expect(isBlankSpacesAndTabs(' $w'), isFalse, reason: hex);
        expect(
          isBlankSpacesAndTabsSlice('x  $w  y', 1, 6),
          isFalse,
          reason: hex,
        );
        expect(trimLeadingSpacesAndTabsStart(' \t$w ', 0, 4), 2, reason: hex);
        expect(trimTrailingSpacesAndTabsEnd(' $w\t ', 0, 4), 2, reason: hex);
        final String padded = 'x \t${w}a$w\t y';
        expect(
          trimSpacesAndTabsSlice(padded, 1, padded.length - 1),
          '${w}a$w',
          reason: hex,
        );
        expect(trimSpacesAndTabs(' \t$w\t '), w, reason: hex);
        final String untrimmed = '${w}a$w';
        expect(
          identical(trimSpacesAndTabs(untrimmed), untrimmed),
          isTrue,
          reason: hex,
        );
      }
    },
  );

  test(
    'unescaped header, body, pipeless, and container-body tables preserve all 21 non-space/tab whitespace code points',
    () {
      for (final MarkdownOptions opts in _pinnedPresets) {
        final String preset = _presetLabel(opts);
        final String dash = opts.smartPunctuation ? '\u2014' : '---';
        final String delim1 = '| $dash |';
        final String delim2 = '$dash | $dash';

        _expectFullAndStreamOutput(
          '|\ta\t|\n|\t---\t|\n|\tb\t|\t\n',
          opts,
          opts.gfmTables
              ? _table1('a', 'b')
              : '<p>|\ta\t|\n|\t$dash\t|\n|\tb\t|</p>\n',
          'tab control ($preset)',
          expectedBlockTypes: <Type>[
            opts.gfmTables ? TableNode : ParagraphNode,
          ],
        );

        for (final String w in _nonBlankTrimWs) {
          final String hex = _wsHex(w);

          _expectFullAndStreamOutput(
            '| ${w}a |\n| --- |\n| b$w |\n',
            opts,
            opts.gfmTables
                ? _table1('${w}a', 'b$w')
                : '<p>| ${w}a |\n$delim1\n| b$w |</p>\n',
            'piped start/end ($preset, $hex)',
            expectedBlockTypes: <Type>[
              opts.gfmTables ? TableNode : ParagraphNode,
            ],
          );

          _expectFullAndStreamOutput(
            '|  $w  |\n| --- |\n',
            opts,
            opts.gfmTables ? _table1(w) : '<p>|  $w  |\n$delim1</p>\n',
            'piped ws-only cell ($preset, $hex)',
            expectedBlockTypes: <Type>[
              opts.gfmTables ? TableNode : ParagraphNode,
            ],
          );

          _expectFullAndStreamOutput(
            'a | b$w\n--- | ---\nc | d$w\n',
            opts,
            opts.gfmTables
                ? _table2Row('a', 'b$w', 'c', 'd$w')
                : '<p>a | b$w\n$delim2\nc | d$w</p>\n',
            'pipeless row tail ($preset, $hex)',
            expectedBlockTypes: <Type>[
              opts.gfmTables ? TableNode : ParagraphNode,
            ],
          );

          final bool isNonUnicodeWs = _nonUnicodeWhitespaceSet.contains(w);
          final String expectedFlankCell = isNonUnicodeWs
              ? '_foo_$w'
              : '<em>foo</em>$w';
          _expectFullAndStreamOutput(
            '| _foo_$w |\n| --- |\n',
            opts,
            opts.gfmTables
                ? _table1(expectedFlankCell)
                : '<p>| $expectedFlankCell |\n$delim1</p>\n',
            'cell emphasis flanking ($preset, $hex)',
            expectedBlockTypes: <Type>[
              opts.gfmTables ? TableNode : ParagraphNode,
            ],
          );

          final String cellTable = _table1('${w}a', 'b$w');
          _expectFullAndStreamOutput(
            '> | ${w}a |\n> | --- |\n> | b$w |\n',
            opts,
            opts.gfmTables
                ? '<blockquote>\n$cellTable</blockquote>\n'
                : '<blockquote>\n<p>| ${w}a |\n$delim1\n| b$w |</p>\n</blockquote>\n',
            'quote table ($preset, $hex)',
            expectedBlockTypes: <Type>[BlockQuoteNode],
          );

          final String expectedAlertTableHtml;
          if (opts.alerts) {
            expectedAlertTableHtml =
                '<div class="markdown-alert markdown-alert-note">\n<p class="markdown-alert-title">Note</p>\n$cellTable</div>\n';
          } else if (opts.gfmTables) {
            expectedAlertTableHtml =
                '<blockquote>\n<p>[!NOTE]</p>\n$cellTable</blockquote>\n';
          } else {
            expectedAlertTableHtml =
                '<blockquote>\n<p>[!NOTE]</p>\n<p>| ${w}a |\n$delim1\n| b$w |</p>\n</blockquote>\n';
          }
          _expectFullAndStreamOutput(
            '> [!NOTE]\n>\n> | ${w}a |\n> | --- |\n> | b$w |\n',
            opts,
            expectedAlertTableHtml,
            'alert table ($preset, $hex)',
            expectedBlockTypes: <Type>[
              opts.alerts ? AlertNode : BlockQuoteNode,
            ],
          );

          _expectFullAndStreamOutput(
            '- | ${w}a |\n  | --- |\n  | b$w |\n',
            opts,
            opts.gfmTables
                ? '<ul>\n<li>\n$cellTable</li>\n</ul>\n'
                : '<ul>\n<li>| ${w}a |\n$delim1\n| b$w |</li>\n</ul>\n',
            'list table ($preset, $hex)',
            expectedBlockTypes: <Type>[ListNode],
          );

          final String fnTableSrc =
              '[^1]: \v| a |\n    | --- | --- |\n    | b$w | c |\n\n[^1]\n';
          final String fnBodyTable = _table2Row('\v', 'a', 'b$w', 'c');
          final String expectedFnTableHtml = opts.footnotes
              ? '<p><sup class="footnote-ref"><a href="#fn-1" id="fnref-1" data-footnote-ref>1</a></sup></p>\n<section class="footnotes" data-footnotes>\n<ol>\n<li id="fn-1">\n$fnBodyTable<a href="#fnref-1" class="footnote-backref" data-footnote-backref data-footnote-backref-idx="1" aria-label="Back to reference 1">\u21A9</a>\n</li>\n</ol>\n</section>\n'
              : '<p>[^1]: \v| a |\n| --- | --- |\n| b$w | c |</p>\n<p>[^1]</p>\n';
          _expectFullAndStreamOutput(
            fnTableSrc,
            opts,
            expectedFnTableHtml,
            'footnote table ($preset, $hex)',
            expectedBlockTypes: opts.footnotes
                ? <Type>[ParagraphNode, FootnoteSectionNode]
                : <Type>[ParagraphNode, ParagraphNode],
            allowDefinitionDiscard: true,
          );

          final Type innerType = opts.gfmTables ? TableNode : ParagraphNode;
          _expectFullAndStreamOutput(
            '<details>\n<summary>S</summary>\n\n| ${w}a |\n| --- |\n| b$w |\n\n</details>\n',
            opts,
            opts.gfmTables
                ? '<details>\n<summary>S</summary>\n$cellTable</details>\n'
                : '<details>\n<summary>S</summary>\n<p>| ${w}a |\n$delim1\n| b$w |</p>\n</details>\n',
            'details table ($preset, $hex)',
            expectedBlockTypes: opts.detailsBlocks
                ? <Type>[DetailsBlockNode]
                : <Type>[HtmlBlockNode, innerType, HtmlBlockNode],
          );

          _expectFullAndStreamOutput(
            '<figure>\n\n| ${w}a |\n| --- |\n| b$w |\n\n<figcaption>C</figcaption>\n</figure>\n',
            opts,
            opts.gfmTables
                ? '<figure>\n$cellTable<figcaption>C</figcaption>\n</figure>\n'
                : '<figure>\n<p>| ${w}a |\n$delim1\n| b$w |</p>\n<figcaption>C</figcaption>\n</figure>\n',
            'figure table ($preset, $hex)',
            expectedBlockTypes: opts.figureBlocks
                ? <Type>[FigureBlockNode]
                : <Type>[HtmlBlockNode, innerType, HtmlBlockNode],
          );

          _expectFullAndStreamOutput(
            '<div align="center">\n\n| ${w}a |\n| --- |\n| b$w |\n\n</div>\n',
            opts,
            opts.gfmTables
                ? '<div align="center">\n$cellTable</div>\n'
                : '<div align="center">\n<p>| ${w}a |\n$delim1\n| b$w |</p>\n</div>\n',
            'aligned div table ($preset, $hex)',
            expectedBlockTypes: opts.alignedBlocks
                ? <Type>[AlignedBlockNode]
                : <Type>[HtmlBlockNode, innerType, HtmlBlockNode],
          );

          final String defPipelessTable = _table2Row('a', 'b', 'c', 'd$w');
          _expectFullAndStreamOutput(
            'Term\n: Def\n\n    a | b\n    --- | ---\n    c | d$w\n',
            opts,
            opts.definitionLists
                ? '<dl>\n<dt>Term</dt>\n<dd>\n<p>Def</p>\n$defPipelessTable</dd>\n</dl>\n'
                : '<p>Term\n: Def</p>\n<pre><code>a | b\n--- | ---\nc | d$w\n</code></pre>\n',
            'deflist pipeless table ($preset, $hex)',
            expectedBlockTypes: opts.definitionLists
                ? <Type>[DefinitionListNode]
                : <Type>[ParagraphNode, CodeBlockNode],
          );

          final String defOuterTable = _table2Row('a', 'b', 'c', w);
          _expectFullAndStreamOutput(
            'Term\n: Def\n\n    | a | b |\n    | --- | --- |\n    | c |$w\n',
            opts,
            opts.definitionLists
                ? '<dl>\n<dt>Term</dt>\n<dd>\n<p>Def</p>\n$defOuterTable</dd>\n</dl>\n'
                : '<p>Term\n: Def</p>\n<pre><code>| a | b |\n| --- | --- |\n| c |$w\n</code></pre>\n',
            'deflist outer-trailing table ($preset, $hex)',
            expectedBlockTypes: opts.definitionLists
                ? <Type>[DefinitionListNode]
                : <Type>[ParagraphNode, CodeBlockNode],
          );

          final String defWsRowTable = _table1('a', w);
          _expectFullAndStreamOutput(
            'Term\n: Def\n\n    | a |\n    | --- |\n    $w\n',
            opts,
            opts.definitionLists
                ? '<dl>\n<dt>Term</dt>\n<dd>\n<p>Def</p>\n$defWsRowTable</dd>\n</dl>\n'
                : '<p>Term\n: Def</p>\n<pre><code>| a |\n| --- |\n$w\n</code></pre>\n',
            'deflist ws-row table ($preset, $hex)',
            expectedBlockTypes: opts.definitionLists
                ? <Type>[DefinitionListNode]
                : <Type>[ParagraphNode, CodeBlockNode],
          );
        }
      }
    },
  );

  test(
    'escaped-pipe and escaped-backslash rows preserve all 21 non-space/tab whitespace code points on escaped and sibling unescaped cells',
    () {
      for (final MarkdownOptions opts in _pinnedPresets) {
        final String preset = _presetLabel(opts);
        final String delim1 = opts.smartPunctuation ? '| \u2014 |' : '| --- |';
        final String delim2 = opts.smartPunctuation
            ? '| \u2014 | \u2014 |'
            : '| --- | --- |';
        final String delim3 = opts.smartPunctuation
            ? '| \u2014 | \u2014 | \u2014 |'
            : '| --- | --- | --- |';

        for (final String w in _nonBlankTrimWs) {
          final String hex = _wsHex(w);

          _expectFullAndStreamOutput(
            '| $w\\| |\n| --- |\n| \\|$w |\n',
            opts,
            opts.gfmTables
                ? _table1('$w|', '|$w')
                : '<p>| $w| |\n$delim1\n| |$w |</p>\n',
            'escaped-pipe start/end ($preset, $hex)',
            expectedBlockTypes: <Type>[
              opts.gfmTables ? TableNode : ParagraphNode,
            ],
          );

          // An escaped-pipe cell closed by an unescaped pipe is trimmed inside
          // the row loop, not at the row end.
          _expectFullAndStreamOutput(
            '| $w\\| | \\|$w |\n| --- | --- |\n',
            opts,
            opts.gfmTables
                ? _table2('$w|', '|$w')
                : '<p>| $w| | |$w |\n$delim2</p>\n',
            'escaped-pipe cell before a sibling ($preset, $hex)',
            expectedBlockTypes: <Type>[
              opts.gfmTables ? TableNode : ParagraphNode,
            ],
          );

          _expectFullAndStreamOutput(
            '| $w\\\\ |\n| --- |\n',
            opts,
            opts.gfmTables ? _table1('$w\\') : '<p>| $w\\ |\n$delim1</p>\n',
            'escaped-backslash cell ($preset, $hex)',
            expectedBlockTypes: <Type>[
              opts.gfmTables ? TableNode : ParagraphNode,
            ],
          );

          _expectFullAndStreamOutput(
            '| a$w\\|$w b |\n| --- |\n',
            opts,
            opts.gfmTables
                ? _table1('a$w|$w b')
                : '<p>| a$w|$w b |\n$delim1</p>\n',
            'escaped-pipe interior ($preset, $hex)',
            expectedBlockTypes: <Type>[
              opts.gfmTables ? TableNode : ParagraphNode,
            ],
          );

          _expectFullAndStreamOutput(
            '| x\\|y | ${w}a | b$w |\n| --- | --- | --- |\n',
            opts,
            opts.gfmTables
                ? _table3('x|y', '${w}a', 'b$w')
                : '<p>| x|y | ${w}a | b$w |\n$delim3</p>\n',
            'escaped-pipe + unescaped siblings ($preset, $hex)',
            expectedBlockTypes: <Type>[
              opts.gfmTables ? TableNode : ParagraphNode,
            ],
          );

          _expectFullAndStreamOutput(
            '| a | b\\|$w\n| --- | --- |\n',
            opts,
            opts.gfmTables
                ? _table2('a', 'b|$w')
                : '<p>| a | b|$w\n$delim2</p>\n',
            'trailing escaped pipe + ws ($preset, $hex)',
            expectedBlockTypes: <Type>[
              opts.gfmTables ? TableNode : ParagraphNode,
            ],
          );

          final String escTable2 = _table2('a', 'b|$w');
          _expectFullAndStreamOutput(
            'Term\n: Def\n\n    a | b\\|$w\n    --- | ---\n',
            opts,
            opts.definitionLists
                ? '<dl>\n<dt>Term</dt>\n<dd>\n<p>Def</p>\n$escTable2</dd>\n</dl>\n'
                : '<p>Term\n: Def</p>\n<pre><code>a | b\\|$w\n--- | ---\n</code></pre>\n',
            'deflist escaped pipe + ws ($preset, $hex)',
            expectedBlockTypes: opts.definitionLists
                ? <Type>[DefinitionListNode]
                : <Type>[ParagraphNode, CodeBlockNode],
          );
        }
      }
    },
  );

  test(
    'outer row edges before leading pipe and after closing pipe enforce spaces-and-tabs only across 1-col and multi-col headers and body rows, while delimiter rows reject all 21 on inner and outer edges',
    () {
      for (final MarkdownOptions opts in _pinnedPresets) {
        final String preset = _presetLabel(opts);
        final String dash = opts.smartPunctuation ? '\u2014' : '---';
        final String delim1 = '| $dash |';
        final String delim2 = '| $dash | $dash |';
        final String delim3 = '| $dash | $dash | $dash |';

        for (final String w in _nonBlankTrimWs) {
          final String hex = _wsHex(w);

          if (w == '\uFEFF') {
            _expectFullAndStreamOutput(
              '$w| a |\n| --- |\n',
              opts,
              opts.gfmTables ? _table1('a') : '<p>| a |\n$delim1</p>\n',
              'leading BOM 1-col parses table ($preset, $hex)',
              expectedBlockTypes: <Type>[
                opts.gfmTables ? TableNode : ParagraphNode,
              ],
            );
            _expectFullAndStreamOutput(
              '\n\uFEFF| a |\n| --- |\n',
              opts,
              '<p>\uFEFF| a |\n$delim1</p>\n',
              'non-leading BOM 1-col stops table ($preset, $hex)',
              expectedBlockTypes: <Type>[ParagraphNode],
            );

            _expectFullAndStreamOutput(
              '$w| a | b |\n| --- | --- |\n',
              opts,
              opts.gfmTables
                  ? _table2('a', 'b')
                  : '<p>| a | b |\n$delim2</p>\n',
              'leading BOM 2-col parses table ($preset, $hex)',
              expectedBlockTypes: <Type>[
                opts.gfmTables ? TableNode : ParagraphNode,
              ],
            );
            _expectFullAndStreamOutput(
              '\n\uFEFF| a | b |\n| --- | --- |\n',
              opts,
              '<p>\uFEFF| a | b |\n$delim2</p>\n',
              'non-leading BOM 2-col stops table ($preset, $hex)',
              expectedBlockTypes: <Type>[ParagraphNode],
            );
          } else {
            _expectFullAndStreamOutput(
              '$w| a |\n| --- |\n',
              opts,
              '<p>$w| a |\n$delim1</p>\n',
              'leading ws 1-col stops table ($preset, $hex)',
              expectedBlockTypes: <Type>[ParagraphNode],
            );

            _expectFullAndStreamOutput(
              '$w| a | b |\n| --- | --- |\n',
              opts,
              '<p>$w| a | b |\n$delim2</p>\n',
              'leading ws 2-col stops table ($preset, $hex)',
              expectedBlockTypes: <Type>[ParagraphNode],
            );
          }

          _expectFullAndStreamOutput(
            '| a |$w\n| --- |\n',
            opts,
            '<p>| a |$w\n$delim1</p>\n',
            'trailing ws 1-col stops table ($preset, $hex)',
            expectedBlockTypes: <Type>[ParagraphNode],
          );

          _expectFullAndStreamOutput(
            'a |$w\n| --- |\n',
            opts,
            '<p>a |$w\n$delim1</p>\n',
            'pipeless-lead trailing ws 1-col stops table ($preset, $hex)',
            expectedBlockTypes: <Type>[ParagraphNode],
          );

          _expectFullAndStreamOutput(
            '| a | b |$w\n| --- | --- |\n',
            opts,
            '<p>| a | b |$w\n$delim2</p>\n',
            'trailing ws 2-col stops table ($preset, $hex)',
            expectedBlockTypes: <Type>[ParagraphNode],
          );

          if (w == '\uFEFF') {
            _expectFullAndStreamOutput(
              '$w| a |\n| --- | --- |\n',
              opts,
              '<p>| a |\n$delim2</p>\n',
              'leading BOM 1-col header vs 2-col delim ($preset, $hex)',
              expectedBlockTypes: <Type>[ParagraphNode],
            );
            _expectFullAndStreamOutput(
              '\n\uFEFF| a |\n| --- | --- |\n',
              opts,
              opts.gfmTables
                  ? _table2('\uFEFF', 'a')
                  : '<p>\uFEFF| a |\n$delim2</p>\n',
              'non-leading BOM (N-1) header forms 2-col table ($preset, $hex)',
              expectedBlockTypes: <Type>[
                opts.gfmTables ? TableNode : ParagraphNode,
              ],
            );
          } else {
            _expectFullAndStreamOutput(
              '$w| a |\n| --- | --- |\n',
              opts,
              opts.gfmTables ? _table2(w, 'a') : '<p>$w| a |\n$delim2</p>\n',
              'leading ws (N-1) header forms 2-col table ($preset, $hex)',
              expectedBlockTypes: <Type>[
                opts.gfmTables ? TableNode : ParagraphNode,
              ],
            );
          }

          _expectFullAndStreamOutput(
            '| a |$w\n| --- | --- |\n',
            opts,
            opts.gfmTables ? _table2('a', w) : '<p>| a |$w\n$delim2</p>\n',
            'trailing ws (N-1) header forms 2-col table ($preset, $hex)',
            expectedBlockTypes: <Type>[
              opts.gfmTables ? TableNode : ParagraphNode,
            ],
          );

          if (w == '\uFEFF') {
            _expectFullAndStreamOutput(
              '$w| a |$w\n| --- | --- | --- |\n',
              opts,
              '<p>| a |\uFEFF\n$delim3</p>\n',
              'leading BOM + trailing BOM vs 3-col delim ($preset, $hex)',
              expectedBlockTypes: <Type>[ParagraphNode],
            );
            _expectFullAndStreamOutput(
              '\n\uFEFF| a |\uFEFF\n| --- | --- | --- |\n',
              opts,
              opts.gfmTables
                  ? _table3('\uFEFF', 'a', '\uFEFF')
                  : '<p>\uFEFF| a |\uFEFF\n$delim3</p>\n',
              'non-leading both outer BOM forms 3-col table ($preset, $hex)',
              expectedBlockTypes: <Type>[
                opts.gfmTables ? TableNode : ParagraphNode,
              ],
            );
          } else {
            _expectFullAndStreamOutput(
              '$w| a |$w\n| --- | --- | --- |\n',
              opts,
              opts.gfmTables
                  ? _table3(w, 'a', w)
                  : '<p>$w| a |$w\n$delim3</p>\n',
              'both outer ws forms 3-col table ($preset, $hex)',
              expectedBlockTypes: <Type>[
                opts.gfmTables ? TableNode : ParagraphNode,
              ],
            );
          }

          final String wTable1 = _table1(w);
          _expectFullAndStreamOutput(
            '| a | b |\n$w\n|-\n',
            opts,
            opts.gfmTables
                ? '<p>| a | b |</p>\n$wTable1'
                : '<p>| a | b |\n$w\n|-</p>\n',
            '2-col line + ws + |- splits paragraph ($preset, $hex)',
            expectedBlockTypes: opts.gfmTables
                ? <Type>[ParagraphNode, TableNode]
                : <Type>[ParagraphNode],
          );

          for (final String d in const <String>[':---', '---:', ':---:']) {
            final String renderedDelim = d.replaceAll('---', dash);
            _expectFullAndStreamOutput(
              '| a |\n$w\n$d\n',
              opts,
              '<p>| a |\n$w\n$renderedDelim</p>\n',
              '1-col + ws + $d ($preset, $hex)',
              expectedBlockTypes: <Type>[ParagraphNode],
            );
          }

          if (w == '\uFEFF') {
            _expectFullAndStreamOutput(
              '$w\n|-\n',
              opts,
              '<p>|-</p>\n',
              'standalone leading BOM + |- ($preset, $hex)',
              expectedBlockTypes: <Type>[ParagraphNode],
            );
            _expectFullAndStreamOutput(
              '\n\uFEFF\n|-\n',
              opts,
              opts.gfmTables ? wTable1 : '<p>\uFEFF\n|-</p>\n',
              'non-leading BOM + |- ($preset, $hex)',
              expectedBlockTypes: <Type>[
                opts.gfmTables ? TableNode : ParagraphNode,
              ],
            );
          } else {
            _expectFullAndStreamOutput(
              '$w\n|-\n',
              opts,
              opts.gfmTables ? wTable1 : '<p>$w\n|-</p>\n',
              'standalone ws + |- ($preset, $hex)',
              expectedBlockTypes: <Type>[
                opts.gfmTables ? TableNode : ParagraphNode,
              ],
            );
          }

          final String bodyOuterRowsTable = _table2Rows3(
            'a',
            'b',
            (w, 'c'),
            ('e', w),
            ('f', 'g'),
          );
          _expectFullAndStreamOutput(
            '| a | b |\n| --- | --- |\n$w| c | d |\n| e |$w\n    | f | g |  \t\n',
            opts,
            opts.gfmTables
                ? bodyOuterRowsTable
                : '<p>| a | b |\n$delim2\n$w| c | d |\n| e |$w\n| f | g |</p>\n',
            'body row outer edges ($preset, $hex)',
            expectedBlockTypes: <Type>[
              opts.gfmTables ? TableNode : ParagraphNode,
            ],
          );

          _expectFullAndStreamOutput(
            '| a |\n| $w--- |\n',
            opts,
            '<p>| a |\n| $w$dash |</p>\n',
            'delimiter inner leading ws ($preset, $hex)',
            expectedBlockTypes: <Type>[ParagraphNode],
          );

          _expectFullAndStreamOutput(
            '| a |\n| ---$w |\n',
            opts,
            '<p>| a |\n| $dash$w |</p>\n',
            'delimiter inner trailing ws ($preset, $hex)',
            expectedBlockTypes: <Type>[ParagraphNode],
          );

          _expectFullAndStreamOutput(
            '| a |\n$w| --- |\n',
            opts,
            '<p>| a |\n$w$delim1</p>\n',
            'delimiter outer leading ws ($preset, $hex)',
            expectedBlockTypes: <Type>[ParagraphNode],
          );

          _expectFullAndStreamOutput(
            '| a |\n| --- |$w\n',
            opts,
            '<p>| a |\n$delim1$w</p>\n',
            'delimiter outer trailing ws ($preset, $hex)',
            expectedBlockTypes: <Type>[ParagraphNode],
          );
        }
      }
    },
  );

  test(
    'streaming fast-table sites, _startsWithTablePipe tail-parse count, mid-stream settledBlocks, and incremental table contentHash / contentIdentity parity',
    () {
      for (final MarkdownOptions opts in _pinnedPresets) {
        final String preset = _presetLabel(opts);
        final MarkdownEngine eng = MarkdownEngine(defaultOptions: opts);
        final IncrementalMarkdownParser inc = IncrementalMarkdownParser(
          engine: eng,
        );

        for (final String ws in _nonBlankTrimWs) {
          final String hex = _wsHex(ws);

          if (!opts.gfmTables) {
            _expectChunkedStreamParity(
              <String>['| a | b |\n| --- | --- |\n', '$ws| c | d |\n'],
              opts,
              'commonMark non-fast table ($preset, $hex)',
            );
            continue;
          }

          for (final List<String> reparseChunks in <List<String>>[
            <String>['| a | b |\n| --- | --- |\n', '$ws| c | d |\n'],
            <String>['| a | b |\n| --- | --- |\n| x |', ' y |\n$ws| c | d |'],
          ]) {
            debugResetStreamingCounters();
            final StreamingMarkdownController c = StreamingMarkdownController(
              options: opts,
            );
            c.append(reparseChunks[0]);
            expect(debugStreamingTailParses, 1, reason: '$preset, $hex: c0');
            c.append(reparseChunks[1]);
            expect(
              debugStreamingTailParses,
              2,
              reason: '$preset, $hex: _startsWithTablePipe must reject $hex',
            );
            expect(c.currentDocument.toHtml(), eng.renderToHtml(c.buffer));
            _expectEqualsFull(
              c.finish(),
              eng.parse(c.buffer),
              '$preset, $hex: reparseChunks finish',
            );
          }

          for (final List<String> fastChunks in <List<String>>[
            <String>['| a |\n| --- |\n', '| $ws |'],
            <String>['| a |\n| --- |\n', '| $ws |\n'],
            <String>['| a |\n| --- |\n| ', '$ws |'],
            <String>['| a |\n| --- |\n| c', ' $ws |\n'],
            <String>['| a | b |\n| --- | --- |\n| c |', '$ws\n'],
            <String>['| a |\n| --- |\n| x |', '\n| $ws |'],
            <String>['| a |\n| --- |\n| ', '$ws |\n| ${ws}b |'],
          ]) {
            debugResetStreamingCounters();
            final StreamingMarkdownController c = StreamingMarkdownController(
              options: opts,
            );
            c.append(fastChunks[0]);
            expect(debugStreamingTailParses, 1, reason: '$preset, $hex: fc0');
            c.append(fastChunks[1]);
            expect(
              debugStreamingTailParses,
              1,
              reason:
                  '$preset, $hex: _tryFastTableAppend must stay on fast path',
            );
            expect(
              c.currentDocument.toHtml(),
              eng.renderToHtml(c.buffer),
              reason: '$preset, $hex: fast mid-stream html',
            );
            c.append('\n\n# After\n');
            expect(c.settledBlockCount, 1);
            expect(c.settledBlocks[0], isA<TableNode>());
            _expectMidStreamPrefixMatchesFull(
              c,
              eng.parse(c.buffer),
              opts,
              '$preset, $hex: settled table after fast path',
            );
            _expectEqualsFull(
              c.finish(),
              eng.parse(c.buffer),
              '$preset, $hex: fast table finish',
            );
          }

          final IncrementalParseResult v0 = inc.parseIncremental(
            '| a |\n| --- |\n| b |\n',
          );
          final TableNode t0 = v0.document.blocks.single as TableNode;

          final IncrementalParseResult vWs = inc.parseIncremental(
            '| ${ws}a |\n| --- |\n| b |\n',
            previousResult: v0,
          );
          expect(fellBackToFullParse(vWs), isFalse);
          final TableNode tWs = vWs.document.blocks.single as TableNode;
          expect(tWs.contentHash, isNot(equals(t0.contentHash)), reason: hex);
          expect(
            identical(tWs.contentIdentity, t0.contentIdentity),
            isFalse,
            reason: hex,
          );
          expect(vWs.document.toHtml(), _table1('${ws}a', 'b'));

          final IncrementalParseResult vTab = inc.parseIncremental(
            '|  \ta\t  |\n| --- |\n| b |\n',
            previousResult: v0,
          );
          expect(fellBackToFullParse(vTab), isFalse);
          final TableNode tTab = vTab.document.blocks.single as TableNode;
          expect(tTab.contentHash, t0.contentHash, reason: hex);
          expect(identical(tTab.contentIdentity, t0.contentIdentity), isTrue);
          expect(tTab.blockId, t0.blockId);

          final IncrementalParseResult m0 = inc.parseIncremental(
            '| a |\n| --- |\n| b |\n\n| c |\n| --- |\n| d |\n',
          );
          final TableNode m0First = m0.document.blocks[0] as TableNode;
          final TableNode m0Second = m0.document.blocks[1] as TableNode;
          final String multiEdited =
              '| ${ws}a |\n| --- |\n| b |\n\n| c$ws |\n| --- |\n| d |\n';
          final IncrementalParseResult m1 = inc.parseIncremental(
            multiEdited,
            previousResult: m0,
          );
          expect(fellBackToFullParse(m1), isFalse);
          final TableNode m1First = m1.document.blocks[0] as TableNode;
          final TableNode m1Second = m1.document.blocks[1] as TableNode;
          expect(m1First.contentHash, isNot(equals(m0First.contentHash)));
          expect(m1Second.contentHash, isNot(equals(m0Second.contentHash)));
          expect(
            identical(m1First.contentIdentity, m0First.contentIdentity),
            isFalse,
          );
          expect(
            identical(m1Second.contentIdentity, m0Second.contentIdentity),
            isFalse,
          );
          expect(sameDocument(m1.document, eng.parse(multiEdited)), isTrue);

          final IncrementalParseResult d0 = inc.parseIncremental(
            '[ref]: /u1\n\n| ${ws}a | [ref] |\n| --- | --- |\n\n| ${ws}c |\n| --- |\n',
          );
          final TableNode d0First = d0.document.blocks[0] as TableNode;
          final TableNode d0Second = d0.document.blocks[1] as TableNode;
          const String defPrefix2 = '[ref]: /u2';
          final String defEdited =
              '$defPrefix2\n\n| ${ws}a | [ref] |\n| --- | --- |\n\n| ${ws}c |\n| --- |\n';
          final IncrementalParseResult d1 = inc.parseIncremental(
            defEdited,
            previousResult: d0,
          );
          expect(fellBackToFullParse(d1), isTrue);
          final TableNode d1First = d1.document.blocks[0] as TableNode;
          final TableNode d1Second = d1.document.blocks[1] as TableNode;
          expect(d1First.contentHash, isNot(equals(d0First.contentHash)));
          expect(
            identical(d1First.contentIdentity, d0First.contentIdentity),
            isFalse,
          );
          expect(d1Second.blockId, d0Second.blockId);
          expect(d1Second.contentHash, d0Second.contentHash);
          expect(
            identical(d1Second.contentIdentity, d0Second.contentIdentity),
            isTrue,
          );
          expect(sameDocument(d1.document, eng.parse(defEdited)), isTrue);
        }
      }
    },
  );

  test(
    'indented code blocks treat only space-and-tab lines as blank across top-level, chunks, containers, definition lists, streaming, and incremental edits',
    () {
      const String quoteTablePrefix = '> | a | b |\n> | - | - |\n';
      final String longTail = 'x' * 4200;

      for (final MarkdownOptions opts in _pinnedPresets) {
        final String preset = _presetLabel(opts);
        final MarkdownEngine eng = MarkdownEngine(defaultOptions: opts);
        final IncrementalMarkdownParser inc = IncrementalMarkdownParser(
          engine: eng,
        );
        final ReusableNormalizedBlockParser bp = ReusableNormalizedBlockParser(
          opts,
        )..streamRecording = true;

        _expectFullAndStreamOutput(
          '    a\n    \n\t\n',
          opts,
          '<pre><code>a\n</code></pre>\n',
          'space/tab trailing blank control ($preset)',
          expectedBlockTypes: <Type>[CodeBlockNode],
        );
        _expectFullAndStreamOutput(
          '\n    \n\t\n',
          opts,
          '',
          'all space/tab blank doc ($preset)',
          expectedBlockTypes: const <Type>[],
        );

        final MarkdownDocument planPrev = eng.parse(
          '# Pre\n\n# Mid\n\n$longTail\n',
        );

        for (final String ws in _nonBlankTrimWs) {
          final String hex = _wsHex(ws);

          for (final (String src, String html) in <(String, String)>[
            ('    a\n    $ws\n', '<pre><code>a\n$ws\n</code></pre>\n'),
            ('    a\n    $ws', '<pre><code>a\n$ws\n</code></pre>\n'),
            ('\ta\n\t$ws\n', '<pre><code>a\n$ws\n</code></pre>\n'),
            ('    a\n      $ws  \n', '<pre><code>a\n  $ws  \n</code></pre>\n'),
            ('    a\n\n    $ws\n', '<pre><code>a\n\n$ws\n</code></pre>\n'),
            (
              '    a\n  \n    $ws\n    \n',
              '<pre><code>a\n\n$ws\n</code></pre>\n',
            ),
            (
              '    a\n  \n    $ws\n      \n',
              '<pre><code>a\n\n$ws\n</code></pre>\n',
            ),
            ('    $ws\n', '<pre><code>$ws\n</code></pre>\n'),
            ('    $ws\n\n', '<pre><code>$ws\n</code></pre>\n'),
            ('    $ws\n  ', '<pre><code>$ws\n</code></pre>\n'),
            ('    $ws\n    $ws\n', '<pre><code>$ws\n$ws\n</code></pre>\n'),
            (
              '    a\n    $ws\n# H\n',
              '<pre><code>a\n$ws\n</code></pre>\n<h1>H</h1>\n',
            ),
            (
              '    a\n    $ws\n    b\n',
              '<pre><code>a\n$ws\nb\n</code></pre>\n',
            ),
            (
              '    a\n\n    $ws\n\n    b\n',
              '<pre><code>a\n\n$ws\n\nb\n</code></pre>\n',
            ),
            (
              '    a\n$ws\n    b\n',
              '<pre><code>a\n</code></pre>\n<p>$ws\nb</p>\n',
            ),
            (
              '    a\n$ws\n\n    b\n',
              '<pre><code>a\n</code></pre>\n<p>$ws</p>\n<pre><code>b\n</code></pre>\n',
            ),
            (
              '    a\n    $ws\n$ws\n    b\n',
              '<pre><code>a\n$ws\n</code></pre>\n<p>$ws\nb</p>\n',
            ),
            ('    a\n$ws', '<pre><code>a\n</code></pre>\n<p>$ws</p>\n'),
            ('    a\n   $ws\n', '<pre><code>a\n</code></pre>\n<p>$ws</p>\n'),
            ('Para\n    $ws', '<p>Para\n$ws</p>\n'),
          ]) {
            _expectFullAndStreamOutput(
              src,
              opts,
              html,
              'indented ($preset, $hex, ${escapeForReport(src)})',
            );
          }

          final MarkdownDocument codeDoc = eng.parse('    a\n    $ws\n');
          final CodeBlockNode codeNode = codeDoc.blocks.single as CodeBlockNode;
          expect(codeNode.toPlainText(), 'a\n$ws');
          expect(codeDoc.toPlainText(), 'a\n$ws');
          expect(
            codeDoc.toPlainText(style: MarkdownTextStyle.rendered),
            'a\n$ws',
          );
          expect(codeDoc.renderedTextOf(codeNode).text, 'a\n$ws');

          _expectFullAndStreamOutput(
            '>     a\n>     $ws\n',
            opts,
            '<blockquote>\n<pre><code>a\n$ws\n</code></pre>\n</blockquote>\n',
            'quote code ($preset, $hex)',
          );
          _expectFullAndStreamOutput(
            '> x\n>\n>     a\n>     $ws\n',
            opts,
            '<blockquote>\n<p>x</p>\n<pre><code>a\n$ws\n</code></pre>\n</blockquote>\n',
            'quote para + code ($preset, $hex)',
          );
          _expectFullAndStreamOutput(
            '>     a\n>\n>     $ws\n',
            opts,
            '<blockquote>\n<pre><code>a\n\n$ws\n</code></pre>\n</blockquote>\n',
            'quote blank-bridged code ($preset, $hex)',
          );
          _expectFullAndStreamOutput(
            '> \t\t$ws\n',
            opts,
            '<blockquote>\n<pre><code>  $ws\n</code></pre>\n</blockquote>\n',
            'quote split-tab code ($preset, $hex)',
          );
          _expectFullAndStreamOutput(
            '> [!NOTE]\n>\n>     a\n>     $ws\n',
            opts,
            opts.alerts
                ? '<div class="markdown-alert markdown-alert-note">\n<p class="markdown-alert-title">Note</p>\n<pre><code>a\n$ws\n</code></pre>\n</div>\n'
                : '<blockquote>\n<p>[!NOTE]</p>\n<pre><code>a\n$ws\n</code></pre>\n</blockquote>\n',
            'alert code ($preset, $hex)',
          );
          _expectFullAndStreamOutput(
            '-     a\n      $ws\n',
            opts,
            '<ul>\n<li>\n<pre><code>a\n$ws\n</code></pre>\n</li>\n</ul>\n',
            'list 1-item code ($preset, $hex)',
          );
          _expectFullAndStreamOutput(
            '- x\n\n      a\n      $ws\n',
            opts,
            '<ul>\n<li>\n<p>x</p>\n<pre><code>a\n$ws\n</code></pre>\n</li>\n</ul>\n',
            'list loose item code ($preset, $hex)',
          );
          _expectFullAndStreamOutput(
            '-     a\n      $ws\n- b\n',
            opts,
            '<ul>\n<li>\n<pre><code>a\n$ws\n</code></pre>\n</li>\n<li>b</li>\n</ul>\n',
            'list 2-item code ($preset, $hex)',
          );
          _expectFullAndStreamOutput(
            '- \t\t$ws\n',
            opts,
            '<ul>\n<li>\n<pre><code>  $ws\n</code></pre>\n</li>\n</ul>\n',
            'list split-tab code ($preset, $hex)',
          );
          _expectFullAndStreamOutput(
            'Ref[^1]\n\n[^1]:\n        a\n        $ws\n',
            opts,
            opts.footnotes
                ? '<p>Ref<sup class="footnote-ref"><a href="#fn-1" id="fnref-1" data-footnote-ref>1</a></sup></p>\n<section class="footnotes" data-footnotes>\n<ol>\n<li id="fn-1">\n<pre><code>a\n$ws\n</code></pre>\n<a href="#fnref-1" class="footnote-backref" data-footnote-backref data-footnote-backref-idx="1" aria-label="Back to reference 1">\u21A9</a>\n</li>\n</ol>\n</section>\n'
                : '<p>Ref<a href="a">^1</a></p>\n<p>$ws</p>\n',
            'footnote code ($preset, $hex)',
            allowDefinitionDiscard: true,
          );
          _expectFullAndStreamOutput(
            '<details>\n<summary>S</summary>\n\n    a\n    $ws\n\n</details>\n',
            opts,
            '<details>\n<summary>S</summary>\n<pre><code>a\n$ws\n</code></pre>\n</details>\n',
            'details code ($preset, $hex)',
          );

          _expectFullAndStreamOutput(
            'Term\n: Def\n\n    para\n    $ws\n',
            opts,
            opts.definitionLists
                ? '<dl>\n<dt>Term</dt>\n<dd>\n<p>Def</p>\n<p>para\n$ws</p>\n</dd>\n</dl>\n'
                : '<p>Term\n: Def</p>\n<pre><code>para\n$ws\n</code></pre>\n',
            'deflist indented para ($preset, $hex)',
          );
          _expectFullAndStreamOutput(
            'Term\n: Def\n\n    $ws\n',
            opts,
            opts.definitionLists
                ? '<dl>\n<dt>Term</dt>\n<dd>\n<p>Def</p>\n<p>$ws</p>\n</dd>\n</dl>\n'
                : '<p>Term\n: Def</p>\n<pre><code>$ws\n</code></pre>\n',
            'deflist ws-only body ($preset, $hex)',
          );
          _expectFullAndStreamOutput(
            'Term\n: Def\n\n    $ws\n\n',
            opts,
            opts.definitionLists
                ? '<dl>\n<dt>Term</dt>\n<dd>\n<p>Def</p>\n<p>$ws</p>\n</dd>\n</dl>\n'
                : '<p>Term\n: Def</p>\n<pre><code>$ws\n</code></pre>\n',
            'deflist ws-only body + blank ($preset, $hex)',
          );
          _expectFullAndStreamOutput(
            'Term\n: Def\n\n        a\n        $ws\n',
            opts,
            opts.definitionLists
                ? '<dl>\n<dt>Term</dt>\n<dd>\n<p>Def</p>\n<pre><code>a\n$ws\n</code></pre>\n</dd>\n</dl>\n'
                : '<p>Term\n: Def</p>\n<pre><code>    a\n    $ws\n</code></pre>\n',
            'deflist 8-space code ($preset, $hex)',
          );

          _expectChunkedStreamParity(
            <String>['    $ws\n', '\n'],
            opts,
            'stream 2-chunk ws+blank ($preset, $hex)',
          );

          for (final List<String> settleChunks in <List<String>>[
            <String>['    a\n', '    ', ws, '\n', '# Next\n'],
            <String>['    a\n', '\n', '    $ws\n\n', '# Next\n'],
            <String>['    $ws\n', '\n', '# Next\n'],
            <String>['> x\n>\n>     a\n', '>     $ws\n\n', '# Next\n'],
          ]) {
            final StreamingMarkdownController cs = StreamingMarkdownController(
              options: opts,
            );
            for (final String chunk in settleChunks) {
              cs.append(chunk);
            }
            expect(cs.settledBlockCount, 1, reason: '$preset, $hex: settled');
            final MarkdownDocument fullMid = eng.parse(cs.buffer);
            _expectMidStreamPrefixMatchesFull(
              cs,
              fullMid,
              opts,
              '$preset, $hex: settleChunks',
              fullFinal: fullMid,
            );
            _expectEqualsFull(
              cs.finish(),
              fullMid,
              '$preset, $hex: settleChunks finish',
            );
          }

          // Streaming Cut A (`streaming.dart:2811`) guard.
          final StreamingMarkdownController cCutA = StreamingMarkdownController(
            options: opts,
          );
          cCutA.append('>     a\n>     $ws\n');
          cCutA.append(' \t\n# Next\n');
          expect(
            cCutA.settledBlockCount,
            1,
            reason:
                '$preset, $hex: Cut A must settle across space/tab blank line',
          );
          _expectMidStreamPrefixMatchesFull(
            cCutA,
            eng.parse(cCutA.buffer),
            opts,
            '$preset, $hex: Cut A mid',
          );
          _expectEqualsFull(
            cCutA.finish(),
            eng.parse(cCutA.buffer),
            '$preset, $hex: Cut A finish',
          );

          // A figure drops trailing whitespace-only lines from its own span, so
          // a `\v` or `\f` line after it lies in Cut A's scan range and must
          // not count as blank there.
          if (opts.figureBlocks && (ws == '\v' || ws == '\f')) {
            final StreamingMarkdownController cFigure =
                StreamingMarkdownController(options: opts);
            cFigure.append('<figure>\nx\n</figure>\n$ws\n\n# Next\n');
            expect(
              cFigure.settledBlockCount,
              0,
              reason: '$preset, $hex: Cut A must not settle across a $hex line',
            );
            _expectMidStreamPrefixMatchesFull(
              cFigure,
              eng.parse(cFigure.buffer),
              opts,
              '$preset, $hex: Cut A figure mid',
            );
            _expectEqualsFull(
              cFigure.finish(),
              eng.parse(cFigure.buffer),
              '$preset, $hex: Cut A figure finish',
            );
          }

          final StreamingMarkdownController cFreeze =
              StreamingMarkdownController(options: opts);
          cFreeze.append('-     a\n      $ws\n');
          cFreeze.append('- b\n');
          cFreeze.append('- c\n');
          expect(debugFrozenListItemCount(cFreeze), greaterThanOrEqualTo(1));
          final ListNode activeList =
              cFreeze.currentDocument.blocks.single as ListNode;
          final CodeBlockNode frozenCode =
              activeList.items[0].children.single as CodeBlockNode;
          expect(frozenCode.literal, 'a\n$ws\n');
          _expectEqualsFull(
            cFreeze.finish(),
            eng.parse(cFreeze.buffer),
            '$preset, $hex: frozen list finish',
          );

          // Streaming Cut B (`streaming.dart:2846, 2857`) reopen guard.
          final StreamingMarkdownController cReopen =
              StreamingMarkdownController(options: opts);
          cReopen.append('    a\n\n# Next\n');
          expect(cReopen.settledBlockCount, 1);
          cReopen.replaceText('    a\n\n    $ws\n');
          expect(
            cReopen.currentDocument.toHtml(),
            '<pre><code>a\n\n$ws\n</code></pre>\n',
          );
          _expectEqualsFull(
            cReopen.finish(),
            eng.parse(cReopen.buffer),
            '$preset, $hex: Cut B reopen finish',
          );

          bp.parse('Hello\n    $ws\n|-\n', reportBlockUse: true);
          if (opts.gfmTables) {
            expect(
              bp.isFinalCutBoundary(6),
              isFalse,
              reason: '$preset, $hex: split indented ws header hazard @ 6',
            );
          }
          bp.parse('$quoteTablePrefix    $ws\n', reportBlockUse: true);
          if (opts.gfmTables) {
            expect(
              bp.isFinalCutBoundary(quoteTablePrefix.length),
              isFalse,
              reason: '$preset, $hex: quote table + indented ws hazard @ 24',
            );
          }

          final IncrementalParseResult ic0 = inc.parseIncremental(
            '    a\n    \n',
          );
          final CodeBlockNode c0 = ic0.document.blocks.single as CodeBlockNode;
          expect(c0.literal, 'a\n');

          final IncrementalParseResult ic1 = inc.parseIncremental(
            '    a\n    $ws\n',
            previousResult: ic0,
          );
          expect(fellBackToFullParse(ic1), isFalse);
          final CodeBlockNode c1 = ic1.document.blocks.single as CodeBlockNode;
          expect(c1.literal, 'a\n$ws\n');
          expect(c1.contentHash, isNot(equals(c0.contentHash)));
          expect(identical(c1.contentIdentity, c0.contentIdentity), isFalse);

          final IncrementalParseResult icSpace = inc.parseIncremental(
            '    a\n      \t\n',
            previousResult: ic0,
          );
          expect(fellBackToFullParse(icSpace), isFalse);
          final CodeBlockNode cSpace =
              icSpace.document.blocks.single as CodeBlockNode;
          expect(cSpace.contentHash, c0.contentHash);
          expect(identical(cSpace.contentIdentity, c0.contentIdentity), isTrue);
          expect(cSpace.blockId, c0.blockId);

          final IncrementalParseResult prePost0 = inc.parseIncremental(
            '# Pre\n\n    a\n    \n\n# Post\n',
          );
          final HeadingNode prevPost =
              prePost0.document.blocks[2] as HeadingNode;
          for (final String nextCodeDoc in <String>[
            '# Pre\n\n    a\n    $ws\n\n# Post\n',
            '# Pre\n\n    a\n$ws\n    b\n\n# Post\n',
          ]) {
            final IncrementalParseResult prePostNext = inc.parseIncremental(
              nextCodeDoc,
              previousResult: prePost0,
            );
            expect(prePostNext.reusedBlockCount, 1);
            expect(fellBackToFullParse(prePostNext), isFalse);
            final HeadingNode nextPost =
                prePostNext.document.blocks.last as HeadingNode;
            expect(nextPost.blockId, prevPost.blockId);
            expect(
              identical(nextPost.contentIdentity, prevPost.contentIdentity),
              isTrue,
            );
            final MarkdownDocument fullNext = eng.parse(nextCodeDoc);
            expect(sameDocument(prePostNext.document, fullNext), isTrue);
            expect(_boundaryDiff(prePostNext.document, fullNext), isEmpty);
          }

          final IncrementalParseResult midConv0 = inc.parseIncremental(
            '# Pre\n\n    a\n    \n# Mid\n\n# Post\n',
          );
          for (final String nextMidDoc in <String>[
            '# Pre\n\n    a\n    $ws\n# Mid\n\n# Post\n',
            '# Pre\n\n    a\n$ws\n    b\n# Mid\n\n# Post\n',
          ]) {
            final IncrementalParseResult midConvNext = inc.parseIncremental(
              nextMidDoc,
              previousResult: midConv0,
            );
            expect(midConvNext.reusedBlockCount, 2);
            expect(fellBackToFullParse(midConvNext), isFalse);
            final MarkdownDocument fullMidNext = eng.parse(nextMidDoc);
            expect(sameDocument(midConvNext.document, fullMidNext), isTrue);
            expect(_boundaryDiff(midConvNext.document, fullMidNext), isEmpty);
          }

          // `_BlockEngine._isBlankLineRange` (`block_parser.dart:2254`) guard.
          final MarkdownDocument blankRangePrev = eng.parse(
            '# Pre\n\n \n$ws\n\n# Post\n',
          );
          final String blankRangeNextSrc = '# Pre\n\n$ws\n\n# Post\n';
          final IncrementalParseResult blankRangeRes = inc.parseIncremental(
            blankRangeNextSrc,
            previousDocument: blankRangePrev,
            editStartOffset: 7,
            editOldEndOffset: 9,
            editNewEndOffset: 7,
          );
          expect(blankRangeRes.reusedBlockCount, 3, reason: '$preset, $hex');
          expect(blankRangeRes.reparsedBlockCount, 0, reason: '$preset, $hex');
          expect(fellBackToFullParse(blankRangeRes), isFalse);
          expect(
            sameDocument(blankRangeRes.document, eng.parse(blankRangeNextSrc)),
            isTrue,
          );

          // `_isPrecededByBlankLine` (`incremental.dart:957`) guard.
          expect(
            inc.plan(planPrev, '# Pre\n\n# Mid\n$ws\n$longTail\n'),
            MarkdownReparsePlan.full,
            reason: '$preset, $hex: _isPrecededByBlankLine must reject $hex',
          );

          // Windowed fallback carry-over for untouched `CodeBlockNode`.
          final IncrementalParseResult fb0 = inc.parseIncremental(
            '[ref]: /u1\n\n[ref]\n\n    a\n    $ws\n',
          );
          final CodeBlockNode fbCode0 = fb0.document.blocks[1] as CodeBlockNode;
          final String fbEdited = '[ref]: /u2\n\n[ref]\n\n    a\n    $ws\n';
          final IncrementalParseResult fb1 = inc.parseIncremental(
            fbEdited,
            previousResult: fb0,
          );
          expect(fellBackToFullParse(fb1), isTrue);
          final CodeBlockNode fbCode1 = fb1.document.blocks[1] as CodeBlockNode;
          expect(fbCode1.literal, 'a\n$ws\n');
          expect(fbCode1.blockId, fbCode0.blockId);
          expect(fbCode1.contentHash, fbCode0.contentHash);
          expect(
            identical(fbCode1.contentIdentity, fbCode0.contentIdentity),
            isTrue,
          );
          expect(sameDocument(fb1.document, eng.parse(fbEdited)), isTrue);
        }
      }
    },
  );
}
