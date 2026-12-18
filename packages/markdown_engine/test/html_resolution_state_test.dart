// The state the HTML resolution of an open block reads: the open-block
// capture around each paragraph, heading and GFM table cell, the list and
// table context, and the blocks a split leaves. Only the HTML resolution
// reads it, and it runs under `resolveHtml`, so a resolver whose options
// leave `resolveHtml` off neither captures around a block nor clears that
// state at a reset. A streamed slice whose paragraph splits into more
// blocks than its record buffer has room for records, for each block it
// holds, the raw block that block comes from, the totals after that raw
// block, and that raw block's block-budget use.
//
// Each test names the mutation that fails it.
import 'dart:typed_data';

import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/block_parser.dart'
    show Phase1Result, RawBlock, ReusableNormalizedBlockParser;
import 'package:markdown_engine/src/inline_parser.dart'
    show
        Phase2Result,
        ReusableBlockInlineResolver,
        ReusableParagraphInlineResolver,
        countHtmlResolutionStateWrites,
        streamBlockRecordStride,
        streamBlocksOpenedSlot,
        streamBytesAfterSlot,
        streamRawBlockSlot,
        streamTokensAfterSlot,
        streamTopSlotsSlot;
import 'package:markdown_engine/src/text_source_map.dart' show TextSourceMap;
import 'package:test/test.dart';

const MarkdownEngine _engine = MarkdownEngine();

const IncrementalMarkdownParser _incremental = IncrementalMarkdownParser();

const String _doc =
    'Lead *a* <b>text</b>\n\n# Head <i>x</i>\n\n- one\n- two <b>y</b>\n\n'
    '| h |\n| --- |\n| c <b>z</b> |\n\n> quote\n\nTail <b>x <div>y</div></b>\n';

const List<(String, MarkdownOptions)> _withoutResolveHtml =
    <(String, MarkdownOptions)>[
      ('default', MarkdownOptions()),
      ('.commonMark()', MarkdownOptions.commonMark()),
      ('.gfm()', MarkdownOptions.gfm()),
      ('.extended()', MarkdownOptions.extended()),
    ];

const List<(String, MarkdownOptions)> _withResolveHtml =
    <(String, MarkdownOptions)>[
      ('.github()', MarkdownOptions.github()),
      ('.githubComment()', MarkdownOptions.githubComment()),
    ];

/// Resolves one paragraph through the reusable paragraph resolver, parses
/// [_doc], edits it incrementally and streams it in chunks of seven code
/// units, returning the streamed document.
MarkdownDocument _parseEditAndStream(MarkdownOptions options) {
  ReusableParagraphInlineResolver(options).parse(
    'a *b* <i>c</i>',
    const SourceSpan(startOffset: 0, endOffset: 14, startLine: 1, endLine: 1),
    sourceMap: const TextSourceMap(0, null),
  );
  final MarkdownDocument parsed = _engine.parse(_doc, options: options);
  _incremental.parseIncremental(
    _doc.replaceFirst('Lead', 'Lead more'),
    previousDocument: parsed,
  );
  final StreamingMarkdownController controller = StreamingMarkdownController(
    options: options,
  );
  for (int i = 0; i < _doc.length; i += 7) {
    controller.append(
      _doc.substring(i, i + 7 > _doc.length ? _doc.length : i + 7),
    );
  }
  return controller.finish();
}

void main() {
  group('the HTML resolution state is written under resolveHtml alone', () {
    // Mutations: capture the open-block tree around a paragraph, heading or
    // table cell under every option set, or clear the state at a document,
    // paragraph or counter reset without testing resolveHtml (red: writes
    // with resolveHtml off).
    test('a parse, an incremental edit and a stream write none of it with '
        'resolveHtml off', () {
      for (final (String name, MarkdownOptions options)
          in _withoutResolveHtml) {
        final (MarkdownDocument streamed, int writes) =
            countHtmlResolutionStateWrites(() => _parseEditAndStream(options));
        expect(writes, 0, reason: name);
        expect(
          streamed.toHtml(),
          _engine.parse(_doc, options: options).toHtml(),
          reason: name,
        );
      }
    });

    // Mutation: test resolveHtml off where it is on, at the capture or at
    // the resets (red: no writes, and the split paragraph and the tags stay
    // in one paragraph).
    test('the same work writes it with resolveHtml on', () {
      for (final (String name, MarkdownOptions options) in _withResolveHtml) {
        final (MarkdownDocument streamed, int writes) =
            countHtmlResolutionStateWrites(() => _parseEditAndStream(options));
        expect(writes, greaterThan(0), reason: name);
        final MarkdownDocument fresh = _engine.parse(_doc, options: options);
        expect(streamed.toHtml(), fresh.toHtml(), reason: name);
        expect(fresh.toHtml(), contains('<div><b>y</b></div>'), reason: name);
      }
    });
  });

  group('a streamed slice records the totals after each block it holds', () {
    // A paragraph holding forty block elements splits into more blocks than
    // the record buffer has room for, and forty-two blocks follow it.
    // Mutations: write a split's blocks with no record after them, or grow
    // the buffer for the split's blocks alone (red: records that are not the
    // totals after the raw block each block comes from, or a range error);
    // read a block's use at its index in the result rather than at its raw
    // block's (red: the blocks after the split, or a range error).
    test('a paragraph that splits into eighty blocks, then forty-two more', () {
      final String split = List<String>.generate(
        40,
        (int i) => 'w$i <div>d$i</div>',
      ).join(' ');
      final String doc =
          'Lead *a*\n\np $split end\n\n'
          '${List<String>.generate(40, (int i) => 'n$i *a*\n\n').join()}'
          '# Head\n\nTail `c`\n';
      for (final (String name, MarkdownOptions options) in _withResolveHtml) {
        final ReusableNormalizedBlockParser parser =
            ReusableNormalizedBlockParser(options)..streamRecording = true;
        final Phase1Result phase1 = parser.parse(doc, reportBlockUse: true);
        final Int32List use = Int32List.fromList(parser.lastBlockUse!);
        final ReusableBlockInlineResolver resolver =
            ReusableBlockInlineResolver(options);
        final List<MarkdownBlockNode> whole = resolver.parse(phase1).blocks;
        final (Phase2Result streamed, Int32List after) = resolver
            .parseStreaming(phase1, Int32List(0), blockUse: use);
        expect(streamed.blocks, whole, reason: name);
        expect(whole.length, greaterThan(120), reason: name);

        // The totals after each raw block are those of a parse of the
        // source up to its end.
        final List<int> rawEnds = <int>[
          for (final RawBlock raw in phase1.blocks) raw.span.endOffset,
        ];
        expect(rawEnds, hasLength(44), reason: name);
        final List<(int, int)> rawTotals = <(int, int)>[
          for (final int end in rawEnds)
            () {
              final Phase2Result prefix = ReusableBlockInlineResolver(options)
                  .parse(
                    ReusableNormalizedBlockParser(
                      options,
                    ).parse(doc.substring(0, end)),
                  );
              return (prefix.totalTokens, prefix.expandedOutputBytes);
            }(),
        ];
        int rawOf(int k) {
          final int start = whole[k].span.startOffset;
          // A split's last, empty paragraph starts at its raw block's end.
          return rawEnds.indexWhere((int end) => start <= end);
        }

        for (int k = 0; k < whole.length; k++) {
          final int r = rawOf(k);
          final int at = streamBlockRecordStride * k;
          final bool endsRaw = k == whole.length - 1 || rawOf(k + 1) != r;
          expect(
            (
              after[at + streamTokensAfterSlot],
              after[at + streamBytesAfterSlot],
            ),
            rawTotals[r],
            reason: '$name block $k',
          );
          expect(
            (
              after[at + streamRawBlockSlot],
              after[at + streamBlocksOpenedSlot],
              after[at + streamTopSlotsSlot],
            ),
            (r, use[2 * r], endsRaw ? use[2 * r + 1] : 0),
            reason: '$name block $k use',
          );
        }
      }
    });
  });
}
