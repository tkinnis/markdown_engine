// Every showcase document, streamed under the showcase options, finishes as
// its full parse whatever chunks it arrives in: four seeded random splits at
// the largest chunk cap of `splitRandomChunks`, one line at a time, and each
// top-level section on its own one code unit at a time. After `finish()` the streamed document writes
// the same HTML as the full parse, holds no block id twice, and has the same
// top-level blocks with the same content hashes.
//
// Cost: the whole file runs in 1.7 s of wall time, loading included, at a
// load average of 2.1 (`uptime`), under the 10 s budget at a load below 12;
// the one-unit pass covers every section. Its 23,000-odd single-unit appends
// over the main document take about 0.4 s of that.
//
// Mutation that fails this file: `_updateFastTailEligibility` taking the
// open-code fast path for a list whose last item ends in an open fenced code
// block, as it does for a top-level fence; the next append of the main
// document then throws in the fast path, which reads the active block as a
// code block. A fast path that instead builds a code block from the item's
// fence leaves no trace here: the stream parses the text again before
// `finish()` returns, and these checks read only the finished document.
import 'dart:math';

import 'package:markdown_engine/markdown_engine.dart';
import 'package:test/test.dart';

import 'support/chunks.dart';
import 'support/showcase.dart';

/// The seeds of the four random splits.
const List<int> _splitSeeds = <int>[11, 23, 37, 59];

/// The split index of [splitRandomChunks] with its largest chunk cap.
const int _splitIndex = 2;

final MarkdownEngine _engine = MarkdownEngine(defaultOptions: showcaseOptions);

/// Appends [chunks] in order to a fresh controller and finishes it.
MarkdownDocument _stream(Iterable<String> chunks) {
  final StreamingMarkdownController controller = StreamingMarkdownController(
    engine: _engine,
  );
  for (final String chunk in chunks) {
    controller.append(chunk);
  }
  final MarkdownDocument document = controller.finish();
  controller.dispose();
  return document;
}

/// [text] cut after each line ending (`\n`, `\r\n` or `\r`), each line with
/// its ending.
List<String> _lines(String text) {
  final List<String> out = <String>[];
  int start = 0;
  for (int i = 0; i < text.length; i++) {
    final int cu = text.codeUnitAt(i);
    if (cu == 0x0A ||
        (cu == 0x0D &&
            (i + 1 == text.length || text.codeUnitAt(i + 1) != 0x0A))) {
      out.add(text.substring(start, i + 1));
      start = i + 1;
    }
  }
  if (start < text.length) {
    out.add(text.substring(start));
  }
  return out;
}

/// [source] cut where each top-level level-2 heading of [full], its full
/// parse, starts; the whole of [source] when it has none.
List<String> _sections(String source, MarkdownDocument full) {
  final List<int> cuts = <int>[
    0,
    for (final MarkdownBlockNode block in full.blocks)
      if (block is HeadingNode &&
          block.level == 2 &&
          block.span.startOffset > 0)
        block.span.startOffset,
    source.length,
  ];
  return <String>[
    for (int i = 0; i + 1 < cuts.length; i++)
      if (cuts[i + 1] > cuts[i]) source.substring(cuts[i], cuts[i + 1]),
  ];
}

/// A top-level block as a failure names it.
String _describe(int index, MarkdownBlockNode block) =>
    'top-level block $index (${block.runtimeType}, '
    'line ${block.span.startLine + 1}, id ${block.blockId})';

/// The first top-level block where [streamed] and [full] differ in content
/// hash, or in count when one is a prefix of the other; `null` when they
/// agree.
String? _firstDifferingBlock(MarkdownDocument streamed, MarkdownDocument full) {
  final int count = min(streamed.blocks.length, full.blocks.length);
  for (int i = 0; i < count; i++) {
    if (streamed.blocks[i].contentHash != full.blocks[i].contentHash) {
      return 'streamed ${_describe(i, streamed.blocks[i])}, '
          'full ${_describe(i, full.blocks[i])}';
    }
  }
  if (streamed.blocks.length != full.blocks.length) {
    return 'streamed has ${streamed.blocks.length} top-level blocks, '
        'full has ${full.blocks.length}; first unmatched is '
        '${streamed.blocks.length > count ? 'streamed ${_describe(count, streamed.blocks[count])}' : 'full ${_describe(count, full.blocks[count])}'}';
  }
  return null;
}

/// Where two HTML strings first differ, with a little of each around it.
String _firstHtmlDifference(String streamed, String full) {
  int i = 0;
  final int count = min(streamed.length, full.length);
  while (i < count && streamed.codeUnitAt(i) == full.codeUnitAt(i)) {
    i++;
  }
  String around(String s) => s.substring(max(0, i - 60), min(s.length, i + 60));
  return 'HTML differs at offset $i: streamed "${around(streamed)}", '
      'full "${around(full)}"';
}

/// Holds [streamed], finished from chunks, to [full], the full parse of the
/// same text; [what] names the document and the pass.
void _expectFinishesAsFull(
  MarkdownDocument streamed,
  MarkdownDocument full,
  String what,
) {
  final String? differingBlock = _firstDifferingBlock(streamed, full);

  final String streamedHtml = streamed.toHtml();
  final String fullHtml = full.toHtml();
  if (streamedHtml != fullHtml) {
    fail(
      '$what: ${differingBlock ?? _firstHtmlDifference(streamedHtml, fullHtml)}',
    );
  }

  final Map<String, String> seen = <String, String>{};
  visitShowcaseNodes(streamed, (List<Object> ancestors, Object node) {
    if (node is! MarkdownBlockNode) {
      return;
    }
    final String here =
        '${node.runtimeType} at line ${node.span.startLine + 1}, '
        'depth ${ancestors.length}';
    final String? first = seen[node.blockId];
    if (first != null) {
      fail('$what: block id ${node.blockId} is held by $first and by $here');
    }
    seen[node.blockId] = here;
  });

  if (differingBlock != null) {
    fail('$what: $differingBlock');
  }
}

void main() {
  for (final (:String path, :MarkdownDocument document)
      in showcaseDocuments()) {
    final String source = document.source;
    final MarkdownDocument full = _engine.parse(source);

    group(path, () {
      for (final int seed in _splitSeeds) {
        test('random split, seed $seed', () {
          _expectFinishesAsFull(
            _stream(splitRandomChunks(source, Random(seed), _splitIndex)),
            full,
            '$path, random split seed $seed',
          );
        });
      }

      test('one line at a time', () {
        _expectFinishesAsFull(
          _stream(_lines(source)),
          full,
          '$path, one line at a time',
        );
      });

      test('each top-level section alone, one code unit at a time', () {
        final List<String> sections = _sections(source, full);
        for (int i = 0; i < sections.length; i++) {
          final String section = sections[i];
          _expectFinishesAsFull(
            _stream(<String>[
              for (int u = 0; u < section.length; u++) section[u],
            ]),
            _engine.parse(section),
            '$path, section $i of ${sections.length} '
            '("${_lines(section).first.trimRight()}"), one code unit at a time',
          );
        }
      });
    });
  }
}
