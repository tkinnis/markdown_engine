import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/block_parser.dart'
    show ReusableNormalizedBlockParser, normalizeMarkdownSource;
import 'package:markdown_engine/src/document.dart';
import 'package:markdown_engine/src/incremental.dart' show fellBackToFullParse;
import 'package:markdown_engine/src/streaming.dart';
import 'package:markdown_engine/src/url_utils.dart' show percentEncodeUrl;
import 'package:test/test.dart';

import 'support/streamed_table_oracle.dart';

/// All 21 code points stripped by `String.trimRight()` beyond `0x20`, `0x09`,
/// `0x0A`, and `0x0D`.
const List<String> _nonBlankTrimRightWs = <String>[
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

/// The 19 non-ASCII code points in [_nonBlankTrimRightWs].
const List<String> _nonAsciiTrimRightWs = <String>[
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

/// The 5 code points in [_nonBlankTrimRightWs] where `isUnicodeWhitespace` is
/// `false` (`\v`, `U+0085`, `U+2028`, `U+2029`, `U+FEFF`).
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
  List<SourceSpan>? expectedSpans,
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
  if (expectedSpans != null) {
    expect(
      full.blocks.map((MarkdownBlockNode b) => b.span).toList(),
      expectedSpans,
      reason: '$why: full block spans',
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
    'multi-column delimiter after non-space/tab whitespace line stays a single paragraph across containers',
    () {
      // Site mutations guarded here:
      // - `block_parser.dart` contiguous `!mayStartWithBracket` slice:
      //   reverting to `String.trimRight()` fails `'Hello\n| a | b |\n\u00A0\n| --- | --- |\n'`.
      // - `block_parser.dart` non-contiguous `!mayStartWithBracket` (`lines.length > 1`):
      //   reverting to `String.trimRight()` fails `'> Hello\n> | a | b |\n> \u00A0\n| --- | --- |\n'`
      //   and `'- Hello\n  | a | b |\n  \u00A0\n  | --- | --- |\n'`.
      // - `block_parser.dart` `_consumeLinkDefsFromText`:
      //   reverting to `String.trimRight()` fails `'[x]\n| a | b |\n\u00A0\n| --- | --- |\n'`
      //   and `'[d]: /u\nHello\n| a | b |\n\u00A0\n| --- | --- |\n'`.
      for (final MarkdownOptions opts in _pinnedPresets) {
        final String preset = _presetLabel(opts);
        final String delimOut = opts.smartPunctuation
            ? '| \u2014 | \u2014 |'
            : '| --- | --- |';

        for (final String ws in _nonBlankTrimRightWs) {
          final String hex = _wsHex(ws);

          final String topSrc = 'Hello\n| a | b |\n$ws\n| --- | --- |\n';
          _expectFullAndStreamOutput(
            topSrc,
            opts,
            '<p>Hello\n| a | b |\n$ws\n$delimOut</p>\n',
            'top ($preset, $hex)',
            expectedBlockTypes: <Type>[ParagraphNode],
            expectedSpans: <SourceSpan>[
              SourceSpan(
                startOffset: 0,
                endOffset: topSrc.length,
                startLine: 1,
                endLine: 4,
              ),
            ],
          );

          final String twoLineSrc = '| a | b |\n$ws\n| --- | --- |\n';
          _expectFullAndStreamOutput(
            twoLineSrc,
            opts,
            '<p>| a | b |\n$ws\n$delimOut</p>\n',
            'two-line ($preset, $hex)',
            expectedBlockTypes: <Type>[ParagraphNode],
            expectedSpans: <SourceSpan>[
              SourceSpan(
                startOffset: 0,
                endOffset: twoLineSrc.length,
                startLine: 1,
                endLine: 3,
              ),
            ],
          );

          for (final String quoteSrc in <String>[
            '> Hello\n> | a | b |\n> $ws\n> | --- | --- |\n',
            '> Hello\n> | a | b |\n$ws\n> | --- | --- |\n',
          ]) {
            _expectFullAndStreamOutput(
              quoteSrc,
              opts,
              '<blockquote>\n<p>Hello\n| a | b |\n$ws\n$delimOut</p>\n</blockquote>\n',
              'quote ($preset, $hex, len=${quoteSrc.length})',
              expectedBlockTypes: <Type>[BlockQuoteNode],
              expectedSpans: <SourceSpan>[
                SourceSpan(
                  startOffset: 0,
                  endOffset: quoteSrc.length,
                  startLine: 1,
                  endLine: 4,
                ),
              ],
            );
          }

          for (final String bulletSrc in <String>[
            '- Hello\n  | a | b |\n  $ws\n  | --- | --- |\n',
            '- Hello\n  | a | b |\n$ws\n  | --- | --- |\n',
          ]) {
            _expectFullAndStreamOutput(
              bulletSrc,
              opts,
              '<ul>\n<li>Hello\n| a | b |\n$ws\n$delimOut</li>\n</ul>\n',
              'bullet ($preset, $hex, len=${bulletSrc.length})',
              expectedBlockTypes: <Type>[ListNode],
              expectedSpans: <SourceSpan>[
                SourceSpan(
                  startOffset: 0,
                  endOffset: bulletSrc.length,
                  startLine: 1,
                  endLine: 4,
                ),
              ],
            );
          }

          final String multiItemBulletSrc =
              '- lead\n- Hello\n  | a | b |\n  $ws\n  | --- | --- |\n';
          _expectFullAndStreamOutput(
            multiItemBulletSrc,
            opts,
            '<ul>\n<li>lead</li>\n<li>Hello\n| a | b |\n$ws\n$delimOut</li>\n</ul>\n',
            'two-item bullet ($preset, $hex)',
            expectedBlockTypes: <Type>[ListNode],
            expectedSpans: <SourceSpan>[
              SourceSpan(
                startOffset: 0,
                endOffset: multiItemBulletSrc.length,
                startLine: 1,
                endLine: 5,
              ),
            ],
          );

          final String orderedSrc =
              '1. Hello\n   | a | b |\n   $ws\n   | --- | --- |\n';
          _expectFullAndStreamOutput(
            orderedSrc,
            opts,
            '<ol>\n<li>Hello\n| a | b |\n$ws\n$delimOut</li>\n</ol>\n',
            'ordered ($preset, $hex)',
            expectedBlockTypes: <Type>[ListNode],
            expectedSpans: <SourceSpan>[
              SourceSpan(
                startOffset: 0,
                endOffset: orderedSrc.length,
                startLine: 1,
                endLine: 4,
              ),
            ],
          );

          final String bracketSrc = '[x]\n| a | b |\n$ws\n| --- | --- |\n';
          _expectFullAndStreamOutput(
            bracketSrc,
            opts,
            '<p>[x]\n| a | b |\n$ws\n$delimOut</p>\n',
            'bracket-start ($preset, $hex)',
            expectedBlockTypes: <Type>[ParagraphNode],
            expectedSpans: <SourceSpan>[
              SourceSpan(
                startOffset: 0,
                endOffset: bracketSrc.length,
                startLine: 1,
                endLine: 4,
              ),
            ],
          );

          final String linkDefSrc =
              '[d]: /u\nHello\n| a | b |\n$ws\n| --- | --- |\n';
          _expectFullAndStreamOutput(
            linkDefSrc,
            opts,
            '<p>Hello\n| a | b |\n$ws\n$delimOut</p>\n',
            'after-link-def ($preset, $hex)',
            expectedBlockTypes: <Type>[ParagraphNode],
            expectedSpans: <SourceSpan>[
              SourceSpan(
                startOffset: 0,
                endOffset: linkDefSrc.length,
                startLine: 1,
                endLine: 5,
              ),
            ],
          );
        }
      }
    },
  );

  test(
    'single-column piped delimiter after non-space/tab whitespace line preserves preceding paragraph lines and aligns table span',
    () {
      // Site mutations guarded here:
      // - `block_parser.dart` contiguous `!mayStartWithBracket` slice:
      //   reverting fails `'x\na\n\u00A0\n|-\n'` and `'\u00A0\n|-\n'`.
      // - `block_parser.dart` non-contiguous `!mayStartWithBracket` (`lines.length == 1`):
      //   reverting fails `'Hello\u00A0\n| a | b |\n| --- | --- |\n'` and
      //   `'\u00A0\n| a | b |\n| --- | --- |\n'`.
      // - `block_parser.dart` non-contiguous `!mayStartWithBracket` (`lines.length > 1`):
      //   reverting fails `'> x\n> a\n> \u00A0\n> |-\n'`.
      // - `unicode.dart` `trimTrailingSpacesAndTabsEnd`:
      //   stripping `0x0B` (`\v`) or `0x0C` (`\f`) fails `'\v\n|-\n'`, `'\f\n|-\n'`,
      //   and `'Hello\v\n| a | b |\n| --- | --- |\n'`.
      const String twoColTable =
          '<table>\n<thead>\n<tr>\n<th>a</th>\n<th>b</th>\n</tr>\n</thead>\n</table>\n';

      for (final MarkdownOptions opts in _pinnedPresets) {
        final String preset = _presetLabel(opts);
        final String delimOut = opts.smartPunctuation
            ? '| \u2014 | \u2014 |'
            : '| --- | --- |';

        for (final String ws in _nonBlankTrimRightWs) {
          final String hex = _wsHex(ws);
          final String wsOneColTable =
              '<table>\n<thead>\n<tr>\n<th>$ws</th>\n</tr>\n</thead>\n</table>\n';

          final String splitOneCol = 'x\na\n$ws\n|-\n';
          if (opts.gfmTables) {
            _expectFullAndStreamOutput(
              splitOneCol,
              opts,
              '<p>x\na</p>\n$wsOneColTable',
              'x/a/ws/|- ($preset, $hex)',
              expectedBlockTypes: <Type>[ParagraphNode, TableNode],
              expectedSpans: const <SourceSpan>[
                SourceSpan(
                  startOffset: 0,
                  endOffset: 4,
                  startLine: 1,
                  endLine: 2,
                ),
                SourceSpan(
                  startOffset: 4,
                  endOffset: 9,
                  startLine: 3,
                  endLine: 4,
                ),
              ],
            );
          } else {
            _expectFullAndStreamOutput(
              splitOneCol,
              opts,
              '<p>x\na\n$ws\n|-</p>\n',
              'x/a/ws/|- ($preset, $hex)',
              expectedBlockTypes: <Type>[ParagraphNode],
              expectedSpans: const <SourceSpan>[
                SourceSpan(
                  startOffset: 0,
                  endOffset: 9,
                  startLine: 1,
                  endLine: 4,
                ),
              ],
            );
          }

          final String standaloneOneCol = '$ws\n|-\n';
          if (ws == '\uFEFF') {
            _expectFullAndStreamOutput(
              standaloneOneCol,
              opts,
              '<p>|-</p>\n',
              'leading BOM/|- ($preset, $hex)',
              expectedBlockTypes: <Type>[ParagraphNode],
              expectedSpans: const <SourceSpan>[
                SourceSpan(
                  startOffset: 2,
                  endOffset: 5,
                  startLine: 2,
                  endLine: 2,
                ),
              ],
            );
            _expectFullAndStreamOutput(
              '\uFEFF\uFEFF\n|-\n',
              opts,
              opts.gfmTables ? wsOneColTable : '<p>\uFEFF\n|-</p>\n',
              'second BOM/|- ($preset, $hex)',
              expectedBlockTypes: <Type>[
                opts.gfmTables ? TableNode : ParagraphNode,
              ],
              expectedSpans: const <SourceSpan>[
                SourceSpan(
                  startOffset: 1,
                  endOffset: 6,
                  startLine: 1,
                  endLine: 2,
                ),
              ],
            );
          } else if (opts.gfmTables) {
            _expectFullAndStreamOutput(
              standaloneOneCol,
              opts,
              wsOneColTable,
              'ws/|- ($preset, $hex)',
              expectedBlockTypes: <Type>[TableNode],
              expectedSpans: const <SourceSpan>[
                SourceSpan(
                  startOffset: 0,
                  endOffset: 5,
                  startLine: 1,
                  endLine: 2,
                ),
              ],
            );
          } else {
            _expectFullAndStreamOutput(
              standaloneOneCol,
              opts,
              '<p>$ws\n|-</p>\n',
              'ws/|- ($preset, $hex)',
              expectedBlockTypes: <Type>[ParagraphNode],
              expectedSpans: const <SourceSpan>[
                SourceSpan(
                  startOffset: 0,
                  endOffset: 5,
                  startLine: 1,
                  endLine: 2,
                ),
              ],
            );
          }

          final String quotedSplit = '> x\n> a\n> $ws\n> |-\n';
          _expectFullAndStreamOutput(
            quotedSplit,
            opts,
            opts.gfmTables
                ? '<blockquote>\n<p>x\na</p>\n$wsOneColTable</blockquote>\n'
                : '<blockquote>\n<p>x\na\n$ws\n|-</p>\n</blockquote>\n',
            'quote x/a/ws/|- ($preset, $hex)',
            expectedBlockTypes: <Type>[BlockQuoteNode],
          );

          final String quotedStandalone = '> $ws\n> |-\n';
          _expectFullAndStreamOutput(
            quotedStandalone,
            opts,
            opts.gfmTables
                ? '<blockquote>\n$wsOneColTable</blockquote>\n'
                : '<blockquote>\n<p>$ws\n|-</p>\n</blockquote>\n',
            'quote ws/|- ($preset, $hex)',
            expectedBlockTypes: <Type>[BlockQuoteNode],
          );

          final String bulletSplit = '- x\n  a\n  $ws\n  |-\n';
          _expectFullAndStreamOutput(
            bulletSplit,
            opts,
            opts.gfmTables
                ? '<ul>\n<li>x\na\n$wsOneColTable</li>\n</ul>\n'
                : '<ul>\n<li>x\na\n$ws\n|-</li>\n</ul>\n',
            'bullet x/a/ws/|- ($preset, $hex)',
            expectedBlockTypes: <Type>[ListNode],
          );

          final String bulletStandalone = '- $ws\n  |-\n';
          _expectFullAndStreamOutput(
            bulletStandalone,
            opts,
            opts.gfmTables
                ? '<ul>\n<li>\n$wsOneColTable</li>\n</ul>\n'
                : '<ul>\n<li>$ws\n|-</li>\n</ul>\n',
            'bullet ws/|- ($preset, $hex)',
            expectedBlockTypes: <Type>[ListNode],
          );

          final String orderedSplit = '1. x\n   a\n   $ws\n   |-\n';
          _expectFullAndStreamOutput(
            orderedSplit,
            opts,
            opts.gfmTables
                ? '<ol>\n<li>x\na\n$wsOneColTable</li>\n</ol>\n'
                : '<ol>\n<li>x\na\n$ws\n|-</li>\n</ol>\n',
            'ordered x/a/ws/|- ($preset, $hex)',
            expectedBlockTypes: <Type>[ListNode],
          );

          final String orderedStandalone = '1. $ws\n   |-\n';
          _expectFullAndStreamOutput(
            orderedStandalone,
            opts,
            opts.gfmTables
                ? '<ol>\n<li>\n$wsOneColTable</li>\n</ol>\n'
                : '<ol>\n<li>$ws\n|-</li>\n</ol>\n',
            'ordered ws/|- ($preset, $hex)',
            expectedBlockTypes: <Type>[ListNode],
          );

          final String splitLeadText = 'Hello$ws\n| a | b |\n| --- | --- |\n';
          if (opts.gfmTables) {
            _expectFullAndStreamOutput(
              splitLeadText,
              opts,
              '<p>Hello$ws</p>\n$twoColTable',
              'split-lead Hello+ws ($preset, $hex)',
              expectedBlockTypes: <Type>[ParagraphNode, TableNode],
              expectedSpans: const <SourceSpan>[
                SourceSpan(
                  startOffset: 0,
                  endOffset: 7,
                  startLine: 1,
                  endLine: 1,
                ),
                SourceSpan(
                  startOffset: 7,
                  endOffset: 31,
                  startLine: 2,
                  endLine: 3,
                ),
              ],
            );
          } else {
            _expectFullAndStreamOutput(
              splitLeadText,
              opts,
              '<p>Hello$ws\n| a | b |\n$delimOut</p>\n',
              'split-lead Hello+ws ($preset, $hex)',
              expectedBlockTypes: <Type>[ParagraphNode],
            );
          }

          final String splitLeadWsOnly = '$ws\n| a | b |\n| --- | --- |\n';
          if (ws == '\uFEFF') {
            _expectFullAndStreamOutput(
              splitLeadWsOnly,
              opts,
              opts.gfmTables ? twoColTable : '<p>| a | b |\n$delimOut</p>\n',
              'split-lead leading BOM ($preset, $hex)',
              expectedBlockTypes: <Type>[
                opts.gfmTables ? TableNode : ParagraphNode,
              ],
              expectedSpans: const <SourceSpan>[
                SourceSpan(
                  startOffset: 2,
                  endOffset: 26,
                  startLine: 2,
                  endLine: 3,
                ),
              ],
            );
            _expectFullAndStreamOutput(
              '\n\uFEFF\n| a | b |\n| --- | --- |\n',
              opts,
              opts.gfmTables
                  ? '<p>\uFEFF</p>\n$twoColTable'
                  : '<p>\uFEFF\n| a | b |\n$delimOut</p>\n',
              'split-lead non-leading BOM ($preset, $hex)',
              expectedBlockTypes: opts.gfmTables
                  ? <Type>[ParagraphNode, TableNode]
                  : <Type>[ParagraphNode],
              expectedSpans: opts.gfmTables
                  ? const <SourceSpan>[
                      SourceSpan(
                        startOffset: 1,
                        endOffset: 3,
                        startLine: 2,
                        endLine: 2,
                      ),
                      SourceSpan(
                        startOffset: 3,
                        endOffset: 27,
                        startLine: 3,
                        endLine: 4,
                      ),
                    ]
                  : const <SourceSpan>[
                      SourceSpan(
                        startOffset: 1,
                        endOffset: 27,
                        startLine: 2,
                        endLine: 4,
                      ),
                    ],
            );
          } else if (opts.gfmTables) {
            _expectFullAndStreamOutput(
              splitLeadWsOnly,
              opts,
              '<p>$ws</p>\n$twoColTable',
              'split-lead ws-only ($preset, $hex)',
              expectedBlockTypes: <Type>[ParagraphNode, TableNode],
              expectedSpans: const <SourceSpan>[
                SourceSpan(
                  startOffset: 0,
                  endOffset: 2,
                  startLine: 1,
                  endLine: 1,
                ),
                SourceSpan(
                  startOffset: 2,
                  endOffset: 26,
                  startLine: 2,
                  endLine: 3,
                ),
              ],
            );
          } else {
            _expectFullAndStreamOutput(
              splitLeadWsOnly,
              opts,
              '<p>$ws\n| a | b |\n$delimOut</p>\n',
              'split-lead ws-only ($preset, $hex)',
              expectedBlockTypes: <Type>[ParagraphNode],
            );
          }
        }
      }
    },
  );

  test(
    'trailing non-space/tab whitespace across paragraphs, hard breaks, inline boundaries, setext headings, closing-pipe headers, alerts, task lists, and definition lists',
    () {
      // Site mutations guarded here:
      // - `block_parser.dart` contiguous `!mayStartWithBracket` slice:
      //   reverting fails `'\u00A0\n'`, `'> \u00A0\n'`, `'Hello  \n\u00A0\n'`,
      //   `'Hello\\\n\u00A0\n'`, `'_foo_\uFEFF\n'`, `'\u00A0\n===\n'`,
      //   `'\u00A0\n---\n'`, `'Foo {#id}\u00A0\n===\n'`,
      //   `'| a | b |\u00A0\n| --- | --- |\n'`, and `'Term\n: Def\n\n: \u00A0\n'`.
      // - `block_parser.dart` non-contiguous `!mayStartWithBracket` (`lines.length > 1`):
      //   reverting fails `'> Hello\n> \u00A0\n'`.
      // - `block_parser.dart` `_consumeLinkDefsFromText`:
      //   reverting fails `'[d]: /u\n\u00A0\n'`, `'> [!NOTE]\u00A0\n'`,
      //   `'> [!NOTE]\n> \u00A0\n'`, and `'- [ ] \u00A0\n'`.
      // - `unicode.dart` `trimTrailingSpacesAndTabsEnd`:
      //   stripping `0x0B` (`\v`) or `0x0C` (`\f`) fails `'\v\n'`, `'\f\n'`,
      //   `'Hello\v\n'`, `'Hello\f\n'`, and `'\v\n===\n'`.
      for (final MarkdownOptions opts in _pinnedPresets) {
        final String preset = _presetLabel(opts);
        final String delimOut = opts.smartPunctuation
            ? '| \u2014 | \u2014 |'
            : '| --- | --- |';

        for (final String ws in _nonBlankTrimRightWs) {
          final String hex = _wsHex(ws);

          if (ws == '\uFEFF') {
            _expectFullAndStreamOutput(
              '$ws\n',
              opts,
              '',
              'standalone leading BOM ($preset, $hex)',
              expectedBlockTypes: const <Type>[],
            );
            _expectFullAndStreamOutput(
              '\uFEFF\uFEFF\n',
              opts,
              '<p>\uFEFF</p>\n',
              'standalone second BOM ($preset, $hex)',
              expectedBlockTypes: <Type>[ParagraphNode],
            );
          } else {
            _expectFullAndStreamOutput(
              '$ws\n',
              opts,
              '<p>$ws</p>\n',
              'standalone ws ($preset, $hex)',
              expectedBlockTypes: <Type>[ParagraphNode],
            );
          }

          _expectFullAndStreamOutput(
            '[d]: /u\n$ws\n',
            opts,
            '<p>$ws</p>\n',
            'after link def ($preset, $hex)',
            expectedBlockTypes: <Type>[ParagraphNode],
          );

          _expectFullAndStreamOutput(
            '*[HTML]: HyperText\n$ws\n',
            opts,
            opts.abbreviations
                ? '<p>$ws</p>\n'
                : '<p>*[HTML]: HyperText\n$ws</p>\n',
            'after abbr def ($preset, $hex)',
            expectedBlockTypes: <Type>[ParagraphNode],
          );

          _expectFullAndStreamOutput(
            '> $ws\n',
            opts,
            '<blockquote>\n<p>$ws</p>\n</blockquote>\n',
            'single-line quote ws ($preset, $hex)',
            expectedBlockTypes: <Type>[BlockQuoteNode],
          );

          _expectFullAndStreamOutput(
            '- $ws\n',
            opts,
            '<ul>\n<li>$ws</li>\n</ul>\n',
            'bullet item ws ($preset, $hex)',
            expectedBlockTypes: <Type>[ListNode],
          );

          final String footnoteSrc = 'Ref[^1]\n\n[^1]: $ws\n';
          final String expectedFootnoteHtml;
          final List<Type> expectedFootnoteBlocks;
          if (opts.footnotes) {
            expectedFootnoteHtml =
                '<p>Ref<sup class="footnote-ref"><a href="#fn-1" id="fnref-1" data-footnote-ref>1</a></sup></p>\n'
                '<section class="footnotes" data-footnotes>\n'
                '<ol>\n'
                '<li id="fn-1">\n'
                '<p>$ws <a href="#fnref-1" class="footnote-backref" data-footnote-backref data-footnote-backref-idx="1" aria-label="Back to reference 1">\u21A9</a></p>\n'
                '</li>\n'
                '</ol>\n'
                '</section>\n';
            expectedFootnoteBlocks = <Type>[ParagraphNode, FootnoteSectionNode];
          } else if (ws == '\v' || ws == '\f') {
            expectedFootnoteHtml = '<p>Ref[^1]</p>\n<p>[^1]: $ws</p>\n';
            expectedFootnoteBlocks = <Type>[ParagraphNode, ParagraphNode];
          } else {
            expectedFootnoteHtml =
                '<p>Ref<a href="${percentEncodeUrl(ws)}">^1</a></p>\n';
            expectedFootnoteBlocks = <Type>[ParagraphNode];
          }
          _expectFullAndStreamOutput(
            footnoteSrc,
            opts,
            expectedFootnoteHtml,
            'footnote body ws ($preset, $hex)',
            expectedBlockTypes: expectedFootnoteBlocks,
            allowDefinitionDiscard: true,
          );

          _expectFullAndStreamOutput(
            'Hello$ws\n',
            opts,
            '<p>Hello$ws</p>\n',
            'trailing ws on 1-line para ($preset, $hex)',
            expectedBlockTypes: <Type>[ParagraphNode],
          );

          _expectFullAndStreamOutput(
            'Hello\n$ws\n',
            opts,
            '<p>Hello\n$ws</p>\n',
            'trailing ws line on 2-line para ($preset, $hex)',
            expectedBlockTypes: <Type>[ParagraphNode],
          );

          _expectFullAndStreamOutput(
            '> Hello\n> $ws\n',
            opts,
            '<blockquote>\n<p>Hello\n$ws</p>\n</blockquote>\n',
            'multi-line quote trailing ws ($preset, $hex)',
            expectedBlockTypes: <Type>[BlockQuoteNode],
          );

          _expectFullAndStreamOutput(
            'Hello  \n$ws\n',
            opts,
            '<p>Hello<br />\n$ws</p>\n',
            'two-space hard break before ws line ($preset, $hex)',
            expectedBlockTypes: <Type>[ParagraphNode],
          );

          _expectFullAndStreamOutput(
            'Hello\\\n$ws\n',
            opts,
            '<p>Hello<br />\n$ws</p>\n',
            'backslash hard break before ws line ($preset, $hex)',
            expectedBlockTypes: <Type>[ParagraphNode],
          );

          if (ws == '\uFEFF') {
            _expectFullAndStreamOutput(
              '$ws\n===\n',
              opts,
              '<p>===</p>\n',
              'leading BOM before === ($preset, $hex)',
              expectedBlockTypes: <Type>[ParagraphNode],
            );
            _expectFullAndStreamOutput(
              '\uFEFF\uFEFF\n===\n',
              opts,
              '<h1>\uFEFF</h1>\n',
              'setext h1 second BOM ($preset, $hex)',
              expectedBlockTypes: <Type>[HeadingNode],
            );
            _expectFullAndStreamOutput(
              '$ws\n---\n',
              opts,
              '<hr />\n',
              'leading BOM before --- ($preset, $hex)',
              expectedBlockTypes: <Type>[ThematicBreakNode],
            );
            _expectFullAndStreamOutput(
              '\uFEFF\uFEFF\n---\n',
              opts,
              '<h2>\uFEFF</h2>\n',
              'setext h2 second BOM ($preset, $hex)',
              expectedBlockTypes: <Type>[HeadingNode],
            );
          } else {
            _expectFullAndStreamOutput(
              '$ws\n===\n',
              opts,
              '<h1>$ws</h1>\n',
              'setext h1 ws ($preset, $hex)',
              expectedBlockTypes: <Type>[HeadingNode],
            );

            _expectFullAndStreamOutput(
              '$ws\n---\n',
              opts,
              '<h2>$ws</h2>\n',
              'setext h2 ws ($preset, $hex)',
              expectedBlockTypes: <Type>[HeadingNode],
            );
          }

          _expectFullAndStreamOutput(
            'Foo\n$ws\n---\n',
            opts,
            '<h2>Foo\n$ws</h2>\n',
            'setext h2 multi-line ws ($preset, $hex)',
            expectedBlockTypes: <Type>[HeadingNode],
          );

          _expectFullAndStreamOutput(
            'Foo {#id}$ws\n===\n',
            opts,
            '<h1>Foo {#id}$ws</h1>\n',
            'setext explicit-id blocked by trailing ws ($preset, $hex)',
            expectedBlockTypes: <Type>[HeadingNode],
          );

          _expectFullAndStreamOutput(
            '> [!NOTE]$ws\n',
            opts,
            '<blockquote>\n<p>[!NOTE]$ws</p>\n</blockquote>\n',
            'alert marker with trailing ws ($preset, $hex)',
            expectedBlockTypes: <Type>[BlockQuoteNode],
          );

          _expectFullAndStreamOutput(
            '> [!NOTE]\n> $ws\n',
            opts,
            opts.alerts
                ? '<div class="markdown-alert markdown-alert-note">\n<p class="markdown-alert-title">Note</p>\n<p>$ws</p>\n</div>\n'
                : '<blockquote>\n<p>[!NOTE]\n$ws</p>\n</blockquote>\n',
            'multi-line alert with ws body ($preset, $hex)',
            expectedBlockTypes: <Type>[
              opts.alerts ? AlertNode : BlockQuoteNode,
            ],
          );

          _expectFullAndStreamOutput(
            '> [!NOTE]\n>\n> $ws\n',
            opts,
            opts.alerts
                ? '<div class="markdown-alert markdown-alert-note">\n<p class="markdown-alert-title">Note</p>\n<p>$ws</p>\n</div>\n'
                : '<blockquote>\n<p>[!NOTE]</p>\n<p>$ws</p>\n</blockquote>\n',
            'blank-separated alert with ws body ($preset, $hex)',
            expectedBlockTypes: <Type>[
              opts.alerts ? AlertNode : BlockQuoteNode,
            ],
          );

          _expectFullAndStreamOutput(
            '- [ ] $ws\n',
            opts,
            opts.gfmTaskLists
                ? '<ul>\n<li><input type="checkbox" disabled="" /> $ws</li>\n</ul>\n'
                : '<ul>\n<li>[ ] $ws</li>\n</ul>\n',
            'unchecked task item ws ($preset, $hex)',
            expectedBlockTypes: <Type>[ListNode],
          );

          _expectFullAndStreamOutput(
            '- [x] $ws\n',
            opts,
            opts.gfmTaskLists
                ? '<ul>\n<li><input type="checkbox" checked="" disabled="" /> $ws</li>\n</ul>\n'
                : '<ul>\n<li>[x] $ws</li>\n</ul>\n',
            'checked task item ws ($preset, $hex)',
            expectedBlockTypes: <Type>[ListNode],
          );

          _expectFullAndStreamOutput(
            'Term\n: Def\n\n:   $ws\n',
            opts,
            opts.definitionLists
                ? '<dl>\n<dt>Term</dt>\n<dd>Def</dd>\n<dd>$ws</dd>\n</dl>\n'
                : '<p>Term\n: Def</p>\n<p>:   $ws</p>\n',
            'loose deflist 3-space colon prefix ws ($preset, $hex)',
            expectedBlockTypes: opts.definitionLists
                ? <Type>[DefinitionListNode]
                : <Type>[ParagraphNode, ParagraphNode],
          );

          _expectFullAndStreamOutput(
            'Term\n: Def\n\n: Def2$ws\n',
            opts,
            opts.definitionLists
                ? '<dl>\n<dt>Term</dt>\n<dd>Def</dd>\n<dd>Def2$ws</dd>\n</dl>\n'
                : '<p>Term\n: Def</p>\n<p>: Def2$ws</p>\n',
            'loose deflist body trailing ws ($preset, $hex)',
            expectedBlockTypes: opts.definitionLists
                ? <Type>[DefinitionListNode]
                : <Type>[ParagraphNode, ParagraphNode],
          );

          final bool isNonUnicodeWs = _nonUnicodeWhitespaceSet.contains(ws);
          _expectFullAndStreamOutput(
            '_foo_$ws\n',
            opts,
            isNonUnicodeWs ? '<p>_foo_$ws</p>\n' : '<p><em>foo</em>$ws</p>\n',
            'underscore emphasis flanking ($preset, $hex)',
            expectedBlockTypes: <Type>[ParagraphNode],
          );

          final String autolinkHtml;
          if (!opts.gfmAutolinks) {
            autolinkHtml = '<p>https://example.com/a$ws</p>\n';
          } else if (isNonUnicodeWs) {
            final String encoded = percentEncodeUrl('https://example.com/a$ws');
            autolinkHtml =
                '<p><a href="$encoded">https://example.com/a$ws</a></p>\n';
          } else {
            autolinkHtml =
                '<p><a href="https://example.com/a">https://example.com/a</a>$ws</p>\n';
          }
          _expectFullAndStreamOutput(
            'https://example.com/a$ws\n',
            opts,
            autolinkHtml,
            'gfm autolink boundary ($preset, $hex)',
            expectedBlockTypes: <Type>[ParagraphNode],
          );
        }

        for (final String ws in _nonAsciiTrimRightWs) {
          final String hex = _wsHex(ws);

          _expectFullAndStreamOutput(
            '| a | b |$ws\n| --- | --- |\n',
            opts,
            '<p>| a | b |$ws\n$delimOut</p>\n',
            'closing-pipe non-ascii ws ($preset, $hex)',
            expectedBlockTypes: <Type>[ParagraphNode],
          );

          _expectFullAndStreamOutput(
            'Term\n: Def\n\n: $ws\n',
            opts,
            opts.definitionLists
                ? '<dl>\n<dt>Term</dt>\n<dd>Def</dd>\n<dd>$ws</dd>\n</dl>\n'
                : '<p>Term\n: Def</p>\n<p>: $ws</p>\n',
            'loose deflist 1-space colon prefix non-ascii ws ($preset, $hex)',
            expectedBlockTypes: opts.definitionLists
                ? <Type>[DefinitionListNode]
                : <Type>[ParagraphNode, ParagraphNode],
          );
        }

        for (final String asciiTabWs in const <String>['\v', '\f']) {
          final String hex = _wsHex(asciiTabWs);

          _expectFullAndStreamOutput(
            '| a | b |$asciiTabWs\n| --- | --- |\n',
            opts,
            '<p>| a | b |$asciiTabWs\n$delimOut</p>\n',
            'closing-pipe vt/ff ($preset, $hex)',
            expectedBlockTypes: <Type>[ParagraphNode],
          );

          _expectFullAndStreamOutput(
            'Term\n: Def\n\n: $asciiTabWs\n',
            opts,
            opts.definitionLists
                ? '<dl>\n<dt>Term</dt>\n<dd>Def</dd>\n<dd></dd>\n</dl>\n'
                : '<p>Term\n: Def</p>\n<p>: $asciiTabWs</p>\n',
            'loose deflist 1-space colon prefix vt/ff ($preset, $hex)',
            expectedBlockTypes: opts.definitionLists
                ? <Type>[DefinitionListNode]
                : <Type>[ParagraphNode, ParagraphNode],
          );
        }
      }
    },
  );

  test(
    'split table header after leading link definition is a valid final cut boundary without context hazard',
    () {
      // Site mutations guarded here:
      // - Keeping `remainingLines.length != origParaLineCount` at `block_parser.dart`
      //   `_tryConvertParagraphTailToTable` fails `isFinalCutBoundary(14) == true` on
      //   `'[d]: /u\nHello\n| a | b |\n| --- | --- |\n'`.
      // - Removing `_splitHeaderDiffersFromFreshRoot` fails `isFinalCutBoundary(6) == false`
      //   on `'Hello\n    | a | b |\n| --- | --- |\n'`.
      for (final MarkdownOptions opts in _pinnedPresets) {
        final String preset = _presetLabel(opts);
        final ReusableNormalizedBlockParser bp = ReusableNormalizedBlockParser(
          opts,
        )..streamRecording = true;

        bp.parse(
          'Hello\n| a | b |\n\u00A0\n| --- | --- |\n',
          reportBlockUse: true,
        );
        expect(
          bp.isFinalCutBoundary(16),
          isTrue,
          reason: '$preset: Hello/| a | b |/nbsp/| --- | --- | @ 16',
        );
        expect(bp.isFinalItemFreezeBoundary(16), isTrue);

        bp.parse('x\na\n\u00A0\n|-\n', reportBlockUse: true);
        expect(
          bp.isFinalCutBoundary(4),
          isTrue,
          reason: '$preset: x/a/nbsp/|- @ 4',
        );
        expect(bp.isFinalItemFreezeBoundary(4), isTrue);

        bp.parse(
          '[d]: /u\nHello\n| a | b |\n| --- | --- |\n',
          reportBlockUse: true,
        );
        expect(
          bp.isFinalCutBoundary(14),
          isTrue,
          reason: '$preset: [d]: /u/Hello/| a | b |/| --- | --- | @ 14',
        );
        expect(bp.isFinalItemFreezeBoundary(14), isTrue);

        bp.parse('Hello\n    | a | b |\n| --- | --- |\n', reportBlockUse: true);
        if (opts.gfmTables) {
          expect(
            bp.isFinalCutBoundary(6),
            isFalse,
            reason: '$preset: indented header @ 6',
          );
          expect(bp.isFinalItemFreezeBoundary(6), isFalse);
        } else {
          expect(bp.isFinalCutBoundary(6), isTrue);
          expect(bp.isFinalItemFreezeBoundary(6), isTrue);
        }
      }
    },
  );

  test(
    'parity and fast-tail eligibility across full parse, chunked streaming, line endings, and incremental edits',
    () {
      // Site mutations guarded here:
      // - Leaving `streaming.dart` `_extractFastInlineSlice` as `slice.trimRight()`
      //   fails `c.currentDocument.toHtml()` on `['Hello', '\u00A0']`.
      // - Omitting the single trailing `0x0A` strip in `_extractFastInlineSlice`
      //   fails `['Hello', ' world\n']`, `['Hello', '  \n']`, `['Hello', '\\\n']`,
      //   `['Hello\\', '  \n']`, and `['Hello', '\u00A0\n']`.
      // - Leaving `streaming.dart` `_trimRightEnd` as `.trimRight()` fails
      //   `debugStreamingTailParses == 1` on `['> Hello\u00A0', ' world']` and
      //   `['- a\n- Hello\u00A0', ' world']`.
      for (final MarkdownOptions opts in _pinnedPresets) {
        final String preset = _presetLabel(opts);
        final MarkdownEngine eng = MarkdownEngine(defaultOptions: opts);

        // Fast-para common cases without `$ws` (space, two spaces, backslash).
        for (final (List<String> chunks, String expectedHtml)
            in <(List<String>, String)>[
              (<String>['Hello', ' world\n'], '<p>Hello world</p>\n'),
              (<String>['Hello', '  \n'], '<p>Hello</p>\n'),
              (<String>['Hello', '\\\n'], '<p>Hello\\</p>\n'),
              (<String>['Hello\\', '  \n'], '<p>Hello\\</p>\n'),
            ]) {
          final String joined = chunks.join();
          expect(eng.renderToHtml(joined), expectedHtml);
          _expectChunkedStreamParity(
            chunks,
            opts,
            'fast-para line-end ($preset, ${escapeForReport(joined)})',
          );
        }

        // Fast-quote and fast-list tail-parse counter checks on U+00A0.
        debugResetStreamingCounters();
        final StreamingMarkdownController cQuote = StreamingMarkdownController(
          options: opts,
        );
        cQuote.append('> Hello\u00A0');
        cQuote.append(' world');
        expect(
          debugStreamingTailParses,
          1,
          reason: '$preset: _fastQuote must stay armed after > Hello\\u00A0',
        );
        expect(
          cQuote.currentDocument.toHtml(),
          '<blockquote>\n<p>Hello\u00A0 world</p>\n</blockquote>\n',
        );
        _expectEqualsFull(
          cQuote.finish(),
          eng.parse(cQuote.buffer),
          '$preset: fast-quote finish',
        );

        debugResetStreamingCounters();
        final StreamingMarkdownController cList = StreamingMarkdownController(
          options: opts,
        );
        cList.append('- a\n- Hello\u00A0');
        cList.append(' world');
        expect(
          debugStreamingTailParses,
          1,
          reason: '$preset: _fastList must stay armed after - Hello\\u00A0',
        );
        expect(
          cList.currentDocument.toHtml(),
          '<ul>\n<li>a</li>\n<li>Hello\u00A0 world</li>\n</ul>\n',
        );
        _expectEqualsFull(
          cList.finish(),
          eng.parse(cList.buffer),
          '$preset: fast-list finish',
        );

        for (final String ws in _nonBlankTrimRightWs) {
          final String hex = _wsHex(ws);

          for (final List<String> chunks in <List<String>>[
            <String>['Hello', ws],
            <String>['Hello', '$ws\n'],
            <String>['> Hello$ws', ' world'],
            <String>['- a\n- Hello$ws', ' world'],
            <String>['Hello\n| a | b |\n', ws, '\n| --- | --- |\n'],
            <String>['x\na\n', ws, '\n|-\n'],
            <String>['Hello$ws\r', '\n| a | b |\r\n| --- | --- |\r\n'],
            <String>['Hello\r\n| a | b |\r\n$ws\r', '\n| --- | --- |\r\n'],
            <String>['Hello\r| a | b |\r$ws\r| --- | --- |\r'],
            <String>['Hello', '$ws\r', '\n'],
            <String>['Hello', '$ws\r'],
          ]) {
            _expectChunkedStreamParity(
              chunks,
              opts,
              'stream-chunks ($preset, $hex, n=${chunks.length})',
            );
          }

          // Incremental edits across ResumableBoundaryTable boundaries.
          final IncrementalMarkdownParser inc = IncrementalMarkdownParser(
            engine: eng,
          );
          const String base =
              '# Title\n\nHello\n| a | b |\n| --- | --- |\n\nFooter.\n';
          final IncrementalParseResult v0 = inc.parseIncremental(base);
          expect(sameDocument(v0.document, eng.parse(base)), isTrue);

          // 1. Insert `$ws\n` at offset 25 before `| --- | --- |\n`.
          final String withWs =
              '# Title\n\nHello\n| a | b |\n$ws\n| --- | --- |\n\nFooter.\n';
          final IncrementalParseResult r1 = inc.parseIncremental(
            withWs,
            previousResult: v0,
            editStartOffset: 25,
            editOldEndOffset: 25,
            editNewEndOffset: 27,
          );
          expect(
            r1.reusedBlockCount,
            greaterThan(0),
            reason: '$preset, $hex: insert ws line must reuse prefix/suffix',
          );
          expect(fellBackToFullParse(r1), isFalse);
          final MarkdownDocument fullWithWs = eng.parse(withWs);
          expect(sameDocument(r1.document, fullWithWs), isTrue);
          expect(blockSpans(r1.document), blockSpans(fullWithWs));

          // 2. Delete `$ws\n` (`[25, 27)`) to restore the table under GFM/default.
          final IncrementalParseResult r2 = inc.parseIncremental(
            base,
            previousResult: r1,
            editStartOffset: 25,
            editOldEndOffset: 27,
            editNewEndOffset: 25,
          );
          expect(r2.reusedBlockCount, greaterThan(0));
          expect(fellBackToFullParse(r2), isFalse);
          expect(sameDocument(r2.document, eng.parse(base)), isTrue);

          // 3. Replace `$ws` (`[25, 26)`) with `' '` (blank line).
          const String withSpaceBlank =
              '# Title\n\nHello\n| a | b |\n \n| --- | --- |\n\nFooter.\n';
          final IncrementalParseResult r3 = inc.parseIncremental(
            withSpaceBlank,
            previousResult: r1,
            editStartOffset: 25,
            editOldEndOffset: 26,
            editNewEndOffset: 26,
          );
          expect(r3.reusedBlockCount, greaterThan(0));
          expect(fellBackToFullParse(r3), isFalse);
          expect(sameDocument(r3.document, eng.parse(withSpaceBlank)), isTrue);

          // 4. Edit an unrelated suffix block across a ResumableBoundaryTable boundary.
          final String updatedFooter =
              '# Title\n\nHello\n| a | b |\n$ws\n| --- | --- |\n\nFooter updated.\n';
          final IncrementalParseResult r4 = inc.parseIncremental(
            updatedFooter,
            previousResult: r1,
            editStartOffset: 42,
            editOldEndOffset: 49,
            editNewEndOffset: 57,
          );
          expect(r4.reusedBlockCount, 2);
          expect(fellBackToFullParse(r4), isFalse);
          final MarkdownDocument fullUpdatedFooter = eng.parse(updatedFooter);
          expect(sameDocument(r4.document, fullUpdatedFooter), isTrue);
          expect(
            recordDiff(
              boundaryRecords(cachedResumableBoundaries(r4.document)),
              boundaryRecords(cachedResumableBoundaries(fullUpdatedFooter)),
              strict: false,
            ),
            isEmpty,
          );
        }
      }
    },
  );
}
