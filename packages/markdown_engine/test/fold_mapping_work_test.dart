// The work the document stream's fold does to map its runs, under the two
// GitHub presets: a top-level HTML block its own resolution reads to base
// starts no run; a run node's paths to its Markdown parts are walked when a
// lookup or the export first reads them; a stream's chunk binds afresh only
// the run nodes it changed; and an edit inside a run finds the lines it
// reads from the blocks around them; an edit and a stream chunk convert
// and copy the children they change alone; an edit pairs ids, searches
// for headings and carries snapshots where it changed alone; an alert an
// edit moves keeps its marker line; and the blocks an edit or a chunk takes
// from an element nested in another stand as the kinds they were, each at
// its place where the element around them writes its id into them; and a
// parse, an edit and a stream read each HTML block a run takes in once, in
// the run, and give the documents resolving every HTML block as it is met
// gives; and a stream's chunk ends the run open at its end once, and copies
// none of its settled text for it.
import 'dart:io';
import 'dart:math' as math;

import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/ast.dart'
    show childBlockListsOf, countChildPairsCompared, countRunPartPathWalks;
import 'package:markdown_engine/src/document.dart';
import 'package:markdown_engine/src/html_block_parser.dart'
    show
        countFlowSplices,
        countFoldLineUnits,
        countFoldUnitReads,
        countListNestingVisits,
        countMovedHtmlNodes,
        countNotedFlowParts,
        countShiftedFoldParts,
        countStandaloneHtmlResolutions,
        debugEagerHtmlBlockResolution;
import 'package:markdown_engine/src/html_fold.dart'
    show
        countFoldRunEnds,
        countFoldRunsBegun,
        countRunNodeBindings,
        countSnapshotsCarried;
import 'package:markdown_engine/src/incremental.dart'
    show countWindowHeadingVisits;
import 'package:markdown_engine/src/reconcile.dart' show countSharedChildPairs;
import 'package:markdown_engine/src/security.dart' show countSanitizedChildren;
import 'package:markdown_engine/src/streaming.dart'
    show debugResetStreamingCounters, debugStreamingDefinitionSteps;
import 'package:test/test.dart';

import '../../../tool/src/benchmark_workloads.dart'
    show buildHtmlHeavyReadmeDocument;
import 'support/repo_root.dart';

const List<MarkdownOptions> _presets = <MarkdownOptions>[
  MarkdownOptions.github(),
  MarkdownOptions.githubComment(),
];

/// [count] paragraphs inside a `<div>` that spans blank lines.
String _divDocument(int count) {
  final StringBuffer out = StringBuffer('<div>\n\n');
  for (int i = 1; i <= count; i++) {
    out.write('Paragraph $i with **strong** text and `code_$i`.\n\n');
  }
  out.write('</div>\n');
  return out.toString();
}

/// The edit that turns [before] into [after]: their common prefix and
/// suffix stay.
MarkdownTextEdit _editOf(String before, String after) {
  int start = 0;
  while (start < before.length &&
      start < after.length &&
      before.codeUnitAt(start) == after.codeUnitAt(start)) {
    start++;
  }
  int tail = 0;
  while (tail < before.length - start &&
      tail < after.length - start &&
      before.codeUnitAt(before.length - 1 - tail) ==
          after.codeUnitAt(after.length - 1 - tail)) {
    tail++;
  }
  return MarkdownTextEdit(
    startOffset: start,
    oldEndOffset: before.length - tail,
    newEndOffset: after.length - tail,
  );
}

/// Each block of [blocks], at any depth, as its kind and span.
List<String> _outline(List<MarkdownBlockNode> blocks) => <String>[
  for (final MarkdownBlockNode block in blocks) ...<String>[
    '${block.runtimeType} ${block.span}',
    for (final List<MarkdownBlockNode> list in childBlockListsOf(block))
      ..._outline(list),
  ],
];

/// [_outline] of [blocks], each paragraph and heading with the kinds and
/// spans of its inline nodes.
List<String> _shapes(List<MarkdownBlockNode> blocks) => <String>[
  for (final MarkdownBlockNode block in blocks) ...<String>[
    '${block.runtimeType} ${block.span}',
    for (final MarkdownInlineNode inline in switch (block) {
      ParagraphNode() => block.children,
      HeadingNode() => block.children,
      _ => const <MarkdownInlineNode>[],
    })
      '  ${inline.runtimeType} ${inline.span}',
    for (final List<MarkdownBlockNode> list in childBlockListsOf(block))
      ..._shapes(list),
  ],
];

/// The kind and the content hash of each of [blocks], and of the blocks
/// each holds.
List<String> _hashes(List<MarkdownBlockNode> blocks) => <String>[
  for (final MarkdownBlockNode block in blocks) ...<String>[
    '${block.runtimeType} ${block.contentHash}',
    for (final List<MarkdownBlockNode> list in childBlockListsOf(block))
      ..._hashes(list),
  ],
];

/// Each of [blocks], at any depth, as its kind, id, span, content hash,
/// slug and omissions, and the id of the block its content identity is.
List<String> _details(List<MarkdownBlockNode> blocks) => <String>[
  for (final MarkdownBlockNode block in blocks) ...<String>[
    '${block.runtimeType} ${block.blockId} ${block.span} '
        '${block.contentHash} ${block is HeadingNode ? block.slug : ''} '
        '${block.omissions} '
        '${(block.contentIdentity as MarkdownBlockNode).blockId}',
    for (final List<MarkdownBlockNode> list in childBlockListsOf(block))
      ..._details(list),
  ],
];

/// What a reader of [doc] sees: its HTML, its outline, and its blocks in the
/// fold layer and in the Markdown layer.
({
  String html,
  List<String> outline,
  List<String> blocks,
  List<String> markdownLayer,
})
_reading(MarkdownDocument doc) => (
  html: doc.toHtml(),
  outline: <String>[
    for (final MarkdownOutlineItem item in doc.outline)
      '${item.level} ${item.slug} ${item.text} ${item.span}',
  ],
  blocks: _details(doc.blocks),
  markdownLayer: _details(documentMarkdownLayer(doc)),
);

/// Expects [parse] to give one document whether the HTML blocks resolve as
/// the parse meets them or when they are first read.
void _expectSameAsEager(MarkdownDocument Function() parse, String reason) {
  final lazy = _reading(parse());
  debugEagerHtmlBlockResolution = true;
  try {
    final eager = _reading(parse());
    expect(lazy.html, eager.html, reason: reason);
    expect(lazy.outline, eager.outline, reason: reason);
    expect(lazy.blocks, eager.blocks, reason: reason);
    expect(lazy.markdownLayer, eager.markdownLayer, reason: reason);
  } finally {
    debugEagerHtmlBlockResolution = false;
  }
}

/// The documents [sources] give under [options]: the first by a parse, each
/// other by the edit that turns the source before it into it.
List<MarkdownDocument> _editChain(
  List<String> sources,
  MarkdownOptions options,
) {
  final MarkdownEngine engine = MarkdownEngine(defaultOptions: options);
  final List<MarkdownDocument> docs = <MarkdownDocument>[
    engine.parse(sources.first),
  ];
  for (int i = 1; i < sources.length; i++) {
    docs.add(
      IncrementalMarkdownParser(engine: engine)
          .parseIncremental(
            sources[i],
            previousDocument: docs.last,
            edit: _editOf(sources[i - 1], sources[i]),
          )
          .document,
    );
  }
  return docs;
}

/// The documents a stream of [source] publishes under [options], one for
/// each chunk of [size] code units, then the finished one.
List<MarkdownDocument> _streamOf(
  String source,
  int size,
  MarkdownOptions options,
) {
  final StreamingMarkdownController controller = StreamingMarkdownController(
    options: options,
  );
  return <MarkdownDocument>[
    for (int at = 0; at < source.length; at += size)
      controller.append(
        source.substring(
          at,
          at + size < source.length ? at + size : source.length,
        ),
      ),
    controller.finish(),
  ];
}

/// The ends of three documents whose first line cites a note and a link:
/// one that defines neither, one that defines the note, so an edit resolves
/// the whole document and carries over the blocks outside it, and one that
/// defines the link, so a stream resolves again what it had settled.
const List<String> _tails = <String>[
  '',
  '\n[^1]: Note.\n',
  '\n[ref]: https://example.com\n',
];

/// [count] HTML blocks, each with a paragraph after it.
String _rawBlocks(int count) => <String>[
  for (int i = 0; i < count; i++) '<p>raw $i</p>\n\nParagraph $i.\n\n',
].join();

void main() {
  // An HTML block whose elements all close, at the top level, is read to
  // base by its own resolution, so the fold starts no run for it; one that
  // leaves an element open starts the run that element spans.
  // Mutation: begin a run at every top-level HTML block (red: a run per
  // block).
  test('a top-level HTML block read to base starts no run', () {
    final StringBuffer closed = StringBuffer();
    for (int i = 0; i < 20; i++) {
      closed
        ..write('<p align="center">Centred <b>$i</b></p>\n\n')
        ..write('Paragraph $i.\n\n');
    }
    final String open = '$closed<div>\n\nInside.\n\n</div>\n';
    for (final MarkdownOptions options in _presets) {
      final MarkdownEngine engine = MarkdownEngine(defaultOptions: options);
      final (MarkdownDocument, int) parsed = countFoldRunsBegun(
        () => engine.parse(closed.toString()),
      );
      expect(parsed.$2, 0, reason: '${options.githubSurface}');
      expect(documentRunIndex(parsed.$1).isEmpty, isTrue);
      final (MarkdownDocument, int) withRun = countFoldRunsBegun(
        () => engine.parse(open),
      );
      expect(withRun.$2, 1, reason: '${options.githubSurface}');
      expect(documentRunIndex(withRun.$1).runs, hasLength(1));
      expect(
        withRun.$1.blocks.last,
        isA<AlignedBlockNode>(),
        reason: '${options.githubSurface}',
      );
    }
  });

  // The run's builder reads the HTML blocks a run takes in, so the parse
  // reads alone only the block that opens the run, to find that it leaves an
  // element open. A block read to base alone keeps that reading.
  // Mutation: resolve every top-level HTML block with the document's inlines
  // (red: every block of the run is read alone too).
  test('a parse reads each HTML block a run takes in once', () {
    for (final MarkdownOptions options in _presets) {
      final MarkdownEngine engine = MarkdownEngine(defaultOptions: options);
      for (final int count in <int>[10, 20, 40]) {
        final StringBuffer blocks = StringBuffer();
        for (int i = 0; i < count; i++) {
          blocks
            ..write('<p>raw $i</p>\n\n')
            ..write('Paragraph $i\n\n');
        }
        final String reason = '$count blocks, ${options.githubSurface}';
        final (MarkdownDocument, int) inRun = countStandaloneHtmlResolutions(
          () => engine.parse('<div>\n\n$blocks</div>\n'),
        );
        expect(inRun.$2, 1, reason: reason);
        final ((MarkdownDocument, int), int) alone = countFoldRunsBegun(
          () => countStandaloneHtmlResolutions(() => engine.parse('$blocks')),
        );
        expect(alone.$1.$2, count, reason: reason);
        expect(alone.$2, 0, reason: reason);
      }
    }
  });

  // Heading slugs are numbered in source order, over Markdown headings and
  // the headings of HTML blocks alike, inside a run and outside one.
  // Every level, in either letter case, takes its number.
  // Mutation: leave a block that holds a heading, or one that holds an `h6`,
  // to its first reader (red: the HTML heading takes no number before the
  // Markdown heading after it).
  test('slugs number HTML headings and Markdown headings in source order', () {
    final String headings = <String>[
      for (int level = 1; level <= 6; level++)
        for (final String tag in <String>['h$level', 'H$level'])
          '# A\n\n<$tag>A</$tag>\n\n',
      '# A\n\n',
    ].join();
    for (final MarkdownOptions options in _presets) {
      final MarkdownEngine engine = MarkdownEngine(defaultOptions: options);
      for (final String source in <String>[
        headings,
        '<div>\n\n$headings</div>\n\n# A\n',
        '$headings<div>\n\n$headings</div>\n\n$headings',
      ]) {
        // The comment surface numbers no heading, so its outline is empty.
        final int count = options.headingSlugs
            ? RegExp('A').allMatches(source).length
            : 0;
        expect(
          <String>[
            for (final MarkdownOutlineItem item in engine.parse(source).outline)
              item.slug,
          ],
          <String>[for (int i = 0; i < count; i++) i == 0 ? 'a' : 'a-$i'],
          reason: source,
        );
        _expectSameAsEager(() => engine.parse(source), source);
      }
    }
  });

  // Mutation: resolve a fragment left to its first reader at the zero span
  // (red: the blocks of every HTML block stand at no source).
  test(
    'a parse gives the document resolving every HTML block at once gives',
    () {
      final Map<String, String> sources = <String, String>{
        'html heavy': buildHtmlHeavyReadmeDocument(),
        'doc/SHOWCASE.md': readRepoFile('doc/SHOWCASE.md'),
        for (final File file
            in Directory('$repoRoot/corpus/github/inputs')
                .listSync()
                .whereType<File>()
                .where((File file) => file.path.endsWith('.md')))
          file.uri.pathSegments.last: file.readAsStringSync(),
      };
      expect(sources.length, greaterThan(200));
      for (final MarkdownOptions options in _presets) {
        final MarkdownEngine engine = MarkdownEngine(defaultOptions: options);
        for (final MapEntry<String, String> source in sources.entries) {
          _expectSameAsEager(
            () => engine.parse(source.value),
            '${source.key}, ${options.githubSurface}',
          );
        }
      }
    },
  );

  // An edit of a document that defines a footnote or a link folds the whole
  // document again, and the block that opens a run, which the edit carries
  // over, answers from the reading the parse gave it.
  // Mutation: keep no answer for a block that leaves the builder off base
  // (red: every edit reads the opener again).
  test('a series of edits reads the block that opens a run no more', () {
    for (final MarkdownOptions options in _presets) {
      for (final String tail in _tails) {
        String sourceOf(String second) =>
            'Lead[^1] [ref].\n\n$second.\n\n'
            '<div>\n<p>opener</p>\n\n${_rawBlocks(6)}</div>\n$tail';
        final MarkdownEngine engine = MarkdownEngine(defaultOptions: options);
        final String reason = '${options.githubSurface}, $tail';
        String source = sourceOf('Second');
        final (MarkdownDocument, int) parsed = countStandaloneHtmlResolutions(
          () => engine.parse(source),
        );
        expect(parsed.$2, 1, reason: reason);
        MarkdownDocument doc = parsed.$1;
        final List<int> readings = <int>[];
        for (int i = 0; i < 8; i++) {
          final String edited = sourceOf('Second $i');
          final (IncrementalParseResult, int) edit =
              countStandaloneHtmlResolutions(
                () =>
                    IncrementalMarkdownParser(engine: engine).parseIncremental(
                      edited,
                      previousDocument: doc,
                      edit: _editOf(source, edited),
                    ),
              );
          readings.add(edit.$2);
          doc = edit.$1.document;
          source = edited;
        }
        expect(readings, everyElement(0), reason: '$reason: $readings');
        expect(doc.toHtml(), engine.parse(source).toHtml(), reason: reason);
      }
    }
  });

  // The blocks an edit writes and the blocks a stream's chunks bring are
  // left to the fold as a parse's are, so neither reads alone the HTML
  // blocks its run takes in.
  // Mutation: resolve the blocks of an edit or a chunk with their inlines
  // (red: the readings grow with the blocks of the run).
  test('an edit and a stream read alone no HTML block a run takes in', () {
    for (final MarkdownOptions options in _presets) {
      final MarkdownEngine engine = MarkdownEngine(defaultOptions: options);
      for (final String tail in _tails) {
        final List<int> pasted = <int>[];
        final List<int> streamed = <int>[];
        for (final int count in <int>[5, 10, 20]) {
          final String run = '<div>\n\n${_rawBlocks(count)}</div>\n\n';
          const String lead = 'Lead[^1] [ref].\n\nSecond.\n\n';
          final String before = '${lead}End.\n$tail';
          final String after = '$lead${run}End.\n$tail';
          final MarkdownDocument previous = engine.parse(before);
          pasted.add(
            countStandaloneHtmlResolutions(
              () => IncrementalMarkdownParser(engine: engine).parseIncremental(
                after,
                previousDocument: previous,
                edit: _editOf(before, after),
              ),
            ).$2,
          );
          streamed.add(
            countStandaloneHtmlResolutions(
              () => _streamOf(after, 24, options),
            ).$2,
          );
        }
        final String reason = '${options.githubSurface}, $tail';
        expect(pasted, <int>[1, 1, 1], reason: 'edit, $reason');
        expect(streamed, <int>[1, 1, 1], reason: 'stream, $reason');
      }
    }
  });

  // A document reads the same whatever is parsed after it, and whichever
  // way its HTML blocks resolved: the documents of a chain of edits and of
  // a stream are all read once the last is made. A block that takes a new id
  // keeps the content identity of the block the parse made.
  // Mutation: resolve a block that takes a new id under that id, from its
  // literal (red: its blocks are their own content identity).
  // Mutation: keep the whole reading of a block that leaves the builder off
  // base as an answer that it stands at base (red: no run starts at it).
  test('edits and a stream give the documents resolving at once gives', () {
    final String opened =
        'Lead[^1] [ref].\n\n<div>\n<p>opener</p>\n\n${_rawBlocks(4)}'
        '<h3>Raw</h3>\n\n> <p>quoted</p>\n\n'
        '- <p>item</p>\n\n</div>\n\nTail.\n\n<p>alone</p>\n\n### Raw\n';
    final List<String> sources = <String>[opened];
    for (final (String, String) change in const <(String, String)>[
      ('Lead', 'Lead now'),
      ('raw 2', 'raw two'),
      ('<div>\n', ''),
      ('Paragraph 1.', '<b>\n\nParagraph 1.'),
      ('alone', 'alone now'),
      ('Lead now', '<div>\n\nLead'),
      ('</div>\n\nTail', 'Tail'),
      ('<b>\n\n', ''),
      ('Tail', '<p>one</p>\n\n<section>\n\n<p>two</p>\n\nTail'),
    ]) {
      expect(sources.last, contains(change.$1));
      sources.add(sources.last.replaceFirst(change.$1, change.$2));
    }
    for (final MarkdownOptions options in _presets) {
      for (final List<MarkdownDocument> Function() documents
          in <List<MarkdownDocument> Function()>[
            for (final String tail
                in _tails) ...<List<MarkdownDocument> Function()>[
              () => _editChain(<String>[
                for (final String source in sources) '$source$tail',
              ], options),
              for (final int size in <int>[1, 7, 24])
                () => _streamOf('${sources.last}$tail', size, options),
            ],
          ]) {
        final List<MarkdownDocument> lazy = documents();
        final List<MarkdownDocument> eager;
        debugEagerHtmlBlockResolution = true;
        try {
          eager = documents();
        } finally {
          debugEagerHtmlBlockResolution = false;
        }
        expect(lazy, hasLength(eager.length));
        for (int i = 0; i < lazy.length; i++) {
          final String reason = '${options.githubSurface}, document $i';
          final expected = _reading(eager[i]);
          final got = _reading(lazy[i]);
          expect(got.html, expected.html, reason: reason);
          expect(got.outline, expected.outline, reason: reason);
          expect(got.blocks, expected.blocks, reason: reason);
          expect(got.markdownLayer, expected.markdownLayer, reason: reason);
        }
      }
    }
  });

  // Reading a returned document resolves nothing: each HTML block that
  // stands in the fold layer resolved when the walk placed it there,
  // whether its own reading ended at base or, for a last block the comment
  // surface feeds without its line feed, the run it was fed to did.
  // Mutation: place a block a discarded run read without resolving it (red:
  // the first reader of the comment surface's document reads it).
  test('the blocks of a returned document are resolved', () {
    const String source =
        'Para.\n\n<p>one</p>\n\n<div>\n\n<p>two</p>\n\n</div>\n\n'
        '> <p>three</p>\n\n<p>last</p>\n';
    for (final MarkdownOptions options in _presets) {
      final MarkdownEngine engine = MarkdownEngine(defaultOptions: options);
      for (final MarkdownDocument doc in <MarkdownDocument>[
        engine.parse(source),
        _editChain(<String>['Para.\n', source], options).last,
        _streamOf(source, 7, options).last,
      ]) {
        expect(
          countStandaloneHtmlResolutions(() => _details(doc.blocks)).$2,
          0,
          reason: '${options.githubSurface}',
        );
        expect(doc.toHtml(), endsWith('<p>last</p>\n'));
      }
    }
  });

  // The comment surface feeds no line feed after the last block, so a run
  // reads that block's literal without its last line feed: `</` then the
  // end of the input is text, where its own resolution, which read the line
  // feed, read `</` and the line feed as a comment and stood at base.
  // Mutation: take the block's own reading whatever line feed the run feeds
  // (red: the comment surface begins no run and writes no `&lt;/`).
  test('a last block read without its line feed starts the run it needs', () {
    const String source = 'Para.\n\n<div>a</div></\n';
    final (MarkdownDocument, int) file = countFoldRunsBegun(
      () => const MarkdownEngine(
        defaultOptions: MarkdownOptions.github(),
      ).parse(source),
    );
    expect(file.$2, 0);
    expect(file.$1.toHtml(), '<p>Para.</p>\n<div>a</div>\n');
    final (MarkdownDocument, int) comment = countFoldRunsBegun(
      () => const MarkdownEngine(
        defaultOptions: MarkdownOptions.githubComment(),
      ).parse(source),
    );
    expect(comment.$2, 1);
    expect(comment.$1.toHtml(), '<p>Para.</p>\n<div>a</div>&lt;/\n');
  });

  // A parse and an edit walk no run node for the paths to its Markdown
  // parts; the first line lookup that reads a run node's paths walks that
  // node once, and finds the paragraph on the line; the export reads the
  // same paths.
  // Mutation: walk the paths when the node is bound (red: walks during the
  // parse and the edit).
  test('a run node walks its part paths when a lookup first reads them', () {
    final String source = _divDocument(50);
    final String edited = source.replaceFirst(
      'Paragraph 20 with',
      'Paragraph 20 now with',
    );
    for (final MarkdownOptions options in _presets) {
      final MarkdownEngine engine = MarkdownEngine(defaultOptions: options);
      final (MarkdownDocument, int) parsed = countRunPartPathWalks(
        () => engine.parse(source),
      );
      expect(parsed.$2, 0, reason: '${options.githubSurface}');
      final (IncrementalParseResult, int) edit = countRunPartPathWalks(
        () => IncrementalMarkdownParser(engine: engine).parseIncremental(
          edited,
          previousDocument: parsed.$1,
          edit: _editOf(source, edited),
        ),
      );
      expect(edit.$2, 0, reason: '${options.githubSurface}');
      final MarkdownDocument doc = edit.$1.document;
      final int line =
          '\n'
              .allMatches(edited.substring(0, edited.indexOf('Paragraph 30')))
              .length +
          1;
      final (List<MarkdownBlockNode>, int) looked = countRunPartPathWalks(
        () => doc.blockPathAtLine(line),
      );
      expect(looked.$2, 1, reason: '${options.githubSurface}');
      final MarkdownBlockNode found = looked.$1.last;
      expect(found, isA<ParagraphNode>());
      expect(found.toPlainText(), startsWith('Paragraph 30 '));
      expect(
        countRunPartPathWalks(() => doc.blockPathAtLine(line)).$2,
        0,
        reason: 'the paths are walked once',
      );
      expect(doc.toHtml(), engine.parse(edited).toHtml());
    }
  });

  // An edit before a run moves the containers inside it and leaves their
  // children as stored; a line lookup finds each of them on its new line.
  // Mutation: read the parts' spans without the distance their container
  // moved (red: the lookup misses the definition's paragraph), or without it
  // for the blocks a quote or a list inside the definition holds (red: the
  // lookup misses the quote's paragraph).
  test('a line lookup finds the parts of a container an edit moved', () {
    const String source =
        '<div>\n\nTerm\n: one\n\n    > two\n\n    - three\n\n</div>\n';
    const String edited = '# a\n\n$source';
    for (final MarkdownOptions preset in _presets) {
      final MarkdownOptions options = preset.copyWith(definitionLists: true);
      final MarkdownEngine engine = MarkdownEngine(defaultOptions: options);
      final MarkdownDocument moved = IncrementalMarkdownParser(engine: engine)
          .parseIncremental(
            edited,
            previousDocument: engine.parse(source),
            edit: _editOf(source, edited),
          )
          .document;
      final MarkdownDocument fresh = engine.parse(edited);
      List<List<String>> paths(MarkdownDocument doc) => <List<String>>[
        for (int line = 1; line <= '\n'.allMatches(edited).length; line++)
          <String>[
            for (final MarkdownBlockNode block in doc.blockPathAtLine(line))
              '${block.runtimeType} ${block.toPlainText()}',
          ],
      ];
      expect(paths(fresh)[5].last, 'ParagraphNode one');
      expect(paths(moved), paths(fresh), reason: '${options.githubSurface}');
    }
  });

  // A stray `<b>` keeps the stream off base to its end, so every chunk
  // refolds the one run: each node the chunk did not change converts to
  // the node the previous fold bound at its place, which keeps that
  // binding, so a chunk binds a few nodes at the run's end however long
  // the run has grown. The finished stream equals a full parse.
  // Mutation: bind every node of the run afresh (red: the bindings grow
  // with the run).
  test('a stream chunk binds afresh only the run nodes it changed', () {
    final StringBuffer body = StringBuffer('<b>\n\n');
    for (int i = 1; i <= 60; i++) {
      body.write(
        i % 10 == 0 ? '## Section $i\n\n' : 'Paragraph $i of the stream.\n\n',
      );
    }
    final String source = body.toString();
    const int chunkCount = 40;
    final int size = (source.length / chunkCount).ceil();
    for (final MarkdownOptions options in _presets) {
      final MarkdownEngine engine = MarkdownEngine(defaultOptions: options);
      final StreamingMarkdownController controller =
          StreamingMarkdownController(engine: engine, options: options);
      int most = 0;
      for (int at = 0; at < source.length; at += size) {
        final String chunk = source.substring(
          at,
          at + size < source.length ? at + size : source.length,
        );
        final (MarkdownDocument, int) appended = countRunNodeBindings(
          () => controller.append(chunk),
        );
        if (at > source.length ~/ 2 && appended.$2 > most) {
          most = appended.$2;
        }
      }
      expect(most, lessThanOrEqualTo(12), reason: '${options.githubSurface}');
      expect(controller.finish().toHtml(), engine.parse(source).toHtml());
    }
  });

  // An edit inside a run reads the lines of the elements it converts
  // counted from the Markdown blocks they start in, not from the start of
  // the document.
  // Mutation: count lines from the start of the source (red: the units
  // read cover the document).
  test('an edit inside a run counts its lines from the blocks around it', () {
    final String source = _divDocument(200);
    final String edited = source.replaceFirst(
      'Paragraph 150 with',
      'Paragraph 150 now with',
    );
    for (final MarkdownOptions options in _presets) {
      final MarkdownEngine engine = MarkdownEngine(defaultOptions: options);
      final MarkdownDocument before = engine.parse(source);
      final (IncrementalParseResult, int) edit = countFoldLineUnits(
        () => IncrementalMarkdownParser(engine: engine).parseIncremental(
          edited,
          previousDocument: before,
          edit: _editOf(source, edited),
        ),
      );
      expect(edit.$1.document.toHtml(), engine.parse(edited).toHtml());
      expect(
        edit.$2,
        lessThan(source.length ~/ 10),
        reason: '${options.githubSurface}: ${edit.$2} of ${source.length}',
      );
    }
  });

  // An edit inside a run that converges takes, for each element open
  // around it, what its children before the edit and after the
  // convergence converted to from the previous conversion's record, and
  // the children it gained after the convergence when a reader first asks
  // for them: the units it converts and the nodes it copies stay the same
  // as the document doubles.
  // Mutation: convert every child of the open element again, through its
  // memo (red: the units read grow with the document).
  test('an edit inside a run converts and copies the same as it doubles', () {
    String strayBold(int count) {
      final StringBuffer body = StringBuffer('<b>\n\n');
      for (int i = 1; i <= count; i++) {
        body.write(
          'Paragraph $i.\n\n<p>Raw <b>bold $i</b> and <i>italic</i> text</p>\n\n',
        );
      }
      return body.toString();
    }

    for (final MarkdownOptions options in _presets) {
      final MarkdownEngine engine = MarkdownEngine(defaultOptions: options);
      for (final String Function(int) document in <String Function(int)>[
        _divDocument,
        strayBold,
      ]) {
        final List<(int, int)> work = <(int, int)>[];
        for (final int count in <int>[100, 200, 400]) {
          final String source = document(count);
          final String edited = source.replaceFirst(
            'Paragraph ${count ~/ 2}',
            'Paragraph ${count ~/ 2} now',
          );
          expect(edited, isNot(source));
          final MarkdownDocument before = engine.parse(source);
          IncrementalParseResult edit() =>
              IncrementalMarkdownParser(engine: engine).parseIncremental(
                edited,
                previousDocument: before,
                edit: _editOf(source, edited),
              );
          final (IncrementalParseResult, int) units = countFoldUnitReads(edit);
          final (IncrementalParseResult, int) moved = countMovedHtmlNodes(edit);
          expect(
            units.$1.document.toHtml(),
            engine.parse(edited).toHtml(),
            reason: '${options.githubSurface} $count',
          );
          work.add((units.$2, moved.$2));
        }
        expect(
          work.toSet(),
          hasLength(1),
          reason: '${options.githubSurface}: $work',
        );
        expect(work.first.$1, lessThanOrEqualTo(4));
        expect(work.first.$2, lessThanOrEqualTo(2));
      }
    }
  });

  // The parser moves the Markdown blocks after an edit into the new
  // Markdown layer, and the fold layer holds those blocks, in the run the
  // edit is in and at base after it: the fold takes each one moved from that
  // layer, a paragraph or a heading, and moves none itself. A block an edit
  // wrote stands in the run as a node equal to the layer's and not the same
  // one, so a later edit before it moves that one: at most one for each edit
  // made, however long the document.
  // Mutations: move each block of a run's record in the conversion (red: the
  // count is the blocks after the edit in the run, which doubles with the
  // document); move each block outside every run in the fold (red the same
  // way, for the blocks at base after the run); take a heading with its
  // inline nodes read into a list of its own (red: each edit but the first
  // moves every heading after it).
  test('an edit takes the moved Markdown blocks after it from the Markdown '
      'layer, in its run and at base', () {
    String headings(int count) => _divDocument(
      count,
    ).replaceAll(RegExp('^Paragraph', multiLine: true), '## Paragraph');
    String base(int count) =>
        '<div>\n\n${<String>[for (int i = 1; i <= count; i++) '${i.isEven ? '## ' : ''}Paragraph $i with *some* text.${i == count ~/ 2 + 10 ? '\n\n</div>' : ''}'].join('\n\n')}\n';
    for (final MarkdownOptions options in _presets) {
      final MarkdownEngine engine = MarkdownEngine(defaultOptions: options);
      for (final (String kind, String Function(int) documentOf)
          in <(String, String Function(int))>[
            ('paragraphs in a run', _divDocument),
            ('headings in a run', headings),
            ('blocks at base after a run', base),
          ]) {
        for (final int count in <int>[100, 200, 400]) {
          String source = documentOf(count);
          MarkdownDocument doc = engine.parse(source);
          int edits = 0;
          for (final (String from, String to) in <(String, String)>[
            ('Paragraph ${count ~/ 2} ', 'Paragraph ${count ~/ 2} now '),
            (
              'Paragraph ${count ~/ 2 - 1} ',
              'Added.\n\nParagraph ${count ~/ 2 - 1} ',
            ),
            (
              'Paragraph ${count ~/ 2 + 9} ',
              'Paragraph ${count ~/ 2 + 9} too ',
            ),
          ]) {
            final String edited = source.replaceFirst(from, to);
            expect(edited, isNot(source));
            final ((IncrementalParseResult, int), int) edit = countFlowSplices(
              () => countShiftedFoldParts(
                () =>
                    IncrementalMarkdownParser(engine: engine).parseIncremental(
                      edited,
                      previousDocument: doc,
                      edit: _editOf(source, edited),
                    ),
              ),
            );
            final String reason = '${options.githubSurface} $kind $count $to';
            expect(edit.$2, greaterThanOrEqualTo(2), reason: reason);
            expect(edit.$1.$2, lessThanOrEqualTo(edits), reason: reason);
            edits++;
            source = edited;
            doc = edit.$1.$1.document;
            final MarkdownDocument parsed = engine.parse(source);
            expect(doc.toHtml(), parsed.toHtml(), reason: reason);
            expect(_shapes(doc.blocks), _shapes(parsed.blocks), reason: reason);
          }
        }
      }
    }
  });

  // A `<div>`'s node holds the blocks of its list, which no list around it
  // reads: an edit inside it takes the blocks around the edit from the
  // record without a look at the kind of each.
  // Mutation: note the kinds of the blocks a contained list takes (red: the
  // count grows with the document).
  test('an edit inside a `<div>` reads the kinds of no block it takes', () {
    for (final MarkdownOptions options in _presets) {
      final MarkdownEngine engine = MarkdownEngine(defaultOptions: options);
      for (final int count in <int>[50, 100]) {
        final String source = _divDocument(count);
        final String edited = source.replaceFirst(
          'Paragraph ${count ~/ 2}',
          'Paragraph ${count ~/ 2} now',
        );
        expect(edited, isNot(source));
        final MarkdownDocument before = engine.parse(source);
        IncrementalParseResult edit() =>
            IncrementalMarkdownParser(engine: engine).parseIncremental(
              edited,
              previousDocument: before,
              edit: _editOf(source, edited),
            );
        final ((IncrementalParseResult, int), int) spliced = countFlowSplices(
          () => countNotedFlowParts(edit),
        );
        final MarkdownDocument document = spliced.$1.$1.document;
        final MarkdownDocument parsed = engine.parse(edited);
        expect(_outline(document.blocks), _outline(parsed.blocks));
        expect(document.toHtml(), parsed.toHtml());
        expect(spliced.$2, greaterThanOrEqualTo(2));
        expect(spliced.$1.$2, 0, reason: '${options.githubSurface} $count');
      }
    }
  });

  // A stream chunk refolds the run from the fold cursor: the run's open
  // elements take what their children before the cursor converted to from
  // the previous fold's record, so a chunk converts the units of its own
  // blocks however long the run has grown.
  // Mutation: convert the run from its start on every fold (red: the units
  // read grow with the chunk index).
  test('a stream chunk converts the units past the fold cursor', () {
    final StringBuffer body = StringBuffer('<b>\n\n');
    for (int i = 1; i <= 80; i++) {
      body.write('Paragraph $i of the stream.\n\n- item $i\n- more $i\n\n');
    }
    final String source = body.toString();
    const int chunkCount = 60;
    final int size = (source.length / chunkCount).ceil();
    for (final MarkdownOptions options in _presets) {
      final MarkdownEngine engine = MarkdownEngine(defaultOptions: options);
      final StreamingMarkdownController controller =
          StreamingMarkdownController(engine: engine, options: options);
      int most = 0;
      for (int at = 0; at < source.length; at += size) {
        final String chunk = source.substring(
          at,
          at + size < source.length ? at + size : source.length,
        );
        final (MarkdownDocument, int) appended = countFoldUnitReads(
          () => controller.append(chunk),
        );
        if (appended.$2 > most) {
          most = appended.$2;
        }
      }
      expect(most, lessThanOrEqualTo(16), reason: '${options.githubSurface}');
      expect(controller.finish().toHtml(), engine.parse(source).toHtml());
    }
  });

  // A stream chunk ends the run it refolded through the sanitizer and the
  // list nesting: the run's open elements share their first children with
  // the elements of the previous fold's tree, which those walks left as
  // they are, so each walk reads the children the chunk added and the
  // elements it nests however long the run has grown.
  // Mutation: walk every child of a resumed run's open elements (red: the
  // children read grow with the chunk index), or nest every element of the
  // run's tree again (red: the elements nested grow with it).
  test('a stream chunk sanitizes and nests the children it added', () {
    final StringBuffer body = StringBuffer('<b>\n\n');
    for (int i = 1; i <= 80; i++) {
      body.write('Paragraph $i of the stream.\n\n- item $i\n- more $i\n\n');
    }
    final String source = body.toString();
    const int chunkCount = 60;
    final int size = (source.length / chunkCount).ceil();
    for (final MarkdownOptions options in _presets) {
      final MarkdownEngine engine = MarkdownEngine(defaultOptions: options);
      final StreamingMarkdownController controller =
          StreamingMarkdownController(engine: engine, options: options);
      int sanitized = 0;
      int nested = 0;
      for (int at = 0; at < source.length; at += size) {
        final String chunk = source.substring(
          at,
          at + size < source.length ? at + size : source.length,
        );
        late final int read;
        final (MarkdownDocument, int) walked = countListNestingVisits(() {
          final (MarkdownDocument, int) appended = countSanitizedChildren(
            () => controller.append(chunk),
          );
          read = appended.$2;
          return appended.$1;
        });
        if (read > sanitized) {
          sanitized = read;
        }
        if (walked.$2 > nested) {
          nested = walked.$2;
        }
      }
      expect(
        sanitized,
        lessThanOrEqualTo(40),
        reason: '${options.githubSurface}',
      );
      expect(nested, lessThanOrEqualTo(40), reason: '${options.githubSurface}');
      expect(controller.finish().toHtml(), engine.parse(source).toHtml());
    }
  });

  // An edit inside a run rebuilds the run's node from the children before
  // the edit, the reconverted ones and the moved ones after it: the
  // reconcile takes the children the two child lists share at their ends
  // as they are, and the heading check passes over them, so the pairs it
  // plans and the blocks it searches for a heading stay the same as the
  // document doubles.
  // Mutation: search every block of the fold window for a heading (red:
  // the blocks searched grow with the document).
  test('an edit inside a run pairs ids and searches headings where it '
      'changed', () {
    for (final MarkdownOptions options in _presets) {
      final MarkdownEngine engine = MarkdownEngine(defaultOptions: options);
      final List<(int, int)> work = <(int, int)>[];
      for (final int count in <int>[100, 200, 400]) {
        final String source = _divDocument(count);
        final String edited = source.replaceFirst(
          'Paragraph ${count ~/ 2} ',
          'Paragraph ${count ~/ 2} now ',
        );
        expect(edited, isNot(source));
        final MarkdownDocument before = engine.parse(source);
        IncrementalParseResult edit() =>
            IncrementalMarkdownParser(engine: engine).parseIncremental(
              edited,
              previousDocument: before,
              edit: _editOf(source, edited),
            );
        final (IncrementalParseResult, int) shared = countSharedChildPairs(
          edit,
        );
        final (IncrementalParseResult, int) visits = countWindowHeadingVisits(
          edit,
        );
        expect(
          shared.$1.document.toHtml(),
          engine.parse(edited).toHtml(),
          reason: '${options.githubSurface} $count',
        );
        work.add((count - shared.$2, visits.$2));
      }
      expect(
        work.toSet(),
        hasLength(1),
        reason: '${options.githubSurface}: $work',
      );
      expect(work.first.$1, lessThanOrEqualTo(1));
      expect(work.first.$2, lessThanOrEqualTo(2));
    }
  });

  // An edit inside a run rebuilds the run's node from the children the
  // previous node holds before the edit, the reconverted ones and the moved
  // ones after it, and its reconcile knows which: it compares the two
  // nodes' children and scans for the ends their lists share where the
  // edit changed them alone, after a first edit as after a parse.
  // Mutation: forget what the fold knows of the shared children (red: the
  // pairs compared grow with the document).
  test('an edit inside a run compares the children it changed', () {
    for (final MarkdownOptions options in _presets) {
      final MarkdownEngine engine = MarkdownEngine(defaultOptions: options);
      final List<(int, int)> work = <(int, int)>[];
      for (final int count in <int>[100, 200, 400]) {
        final String source = _divDocument(count);
        final String first = source.replaceFirst(
          'Paragraph ${count ~/ 2} ',
          'Paragraph ${count ~/ 2} now ',
        );
        final String second = first.replaceFirst(
          'Paragraph ${count ~/ 4} ',
          'Paragraph ${count ~/ 4} then ',
        );
        final MarkdownDocument before = engine.parse(source);
        final IncrementalMarkdownParser parser = IncrementalMarkdownParser(
          engine: engine,
        );
        final (IncrementalParseResult, int) edited = countChildPairsCompared(
          () => parser.parseIncremental(
            first,
            previousDocument: before,
            edit: _editOf(source, first),
          ),
        );
        final (IncrementalParseResult, int) again = countChildPairsCompared(
          () => parser.parseIncremental(
            second,
            previousDocument: edited.$1.document,
            edit: _editOf(first, second),
          ),
        );
        expect(
          edited.$1.document.toHtml(),
          engine.parse(first).toHtml(),
          reason: '${options.githubSurface} $count',
        );
        expect(
          again.$1.document.toHtml(),
          engine.parse(second).toHtml(),
          reason: '${options.githubSurface} $count',
        );
        work.add((edited.$2, again.$2));
      }
      expect(
        work.toSet(),
        hasLength(1),
        reason: '${options.githubSurface}: $work',
      );
      expect(work.first.$1, lessThanOrEqualTo(8));
      expect(work.first.$2, lessThanOrEqualTo(8));
    }
  });

  // A refold's snapshot table reads the previous fold's snapshots of the
  // run around the edit where they stand, carrying each one into the new
  // fold when a reader first asks for it, so an edit carries the same
  // number of snapshots as the run doubles.
  // Mutation: make every table whole when the fold makes it (red: the
  // snapshots carried grow with the run).
  test('an edit inside a run carries the snapshots a reader reaches', () {
    for (final MarkdownOptions options in _presets) {
      final MarkdownEngine engine = MarkdownEngine(defaultOptions: options);
      final List<int> carried = <int>[];
      for (final int count in <int>[100, 200, 400]) {
        final String source = _divDocument(count);
        final String edited = source.replaceFirst(
          'Paragraph ${count ~/ 2} ',
          'Paragraph ${count ~/ 2} now ',
        );
        final MarkdownDocument before = engine.parse(source);
        final (IncrementalParseResult, int) edit = countSnapshotsCarried(
          () => IncrementalMarkdownParser(engine: engine).parseIncremental(
            edited,
            previousDocument: before,
            edit: _editOf(source, edited),
          ),
        );
        expect(
          edit.$1.document.toHtml(),
          engine.parse(edited).toHtml(),
          reason: '${options.githubSurface} $count',
        );
        carried.add(edit.$2);
      }
      expect(
        carried.toSet(),
        hasLength(1),
        reason: '${options.githubSurface}: $carried',
      );
      expect(carried.first, lessThanOrEqualTo(4));
    }
  });

  // An alert below the top level is the blockquote GitHub draws, which
  // starts with the marker line; a moved copy of its element holds the
  // line moved with it, so an edit before it in the same run, and one after
  // that, give what a parse of the edited source gives.
  // Mutation: make the moved copy's mark without the marker line (red: the
  // alert is drawn as an alert).
  test('an edit before an alert inside a run keeps its marker line', () {
    const String source =
        '<div>\n\nParagraph one.\n\nParagraph two.\n\n'
        '> [!NOTE]\n> Joined text.\n\nBetween.\n\n'
        '> [!TIP]\n>\n> - Item.\n\nLast.\n\n</div>\n\nAfter.\n';
    final String first = source.replaceFirst('one.', 'one, longer.');
    final String second = first.replaceFirst('one, longer.', 'one.\nTwo.');
    for (final MarkdownOptions options in _presets) {
      final MarkdownEngine engine = MarkdownEngine(defaultOptions: options);
      final IncrementalMarkdownParser parser = IncrementalMarkdownParser(
        engine: engine,
      );
      MarkdownDocument document = engine.parse(source);
      String was = source;
      for (final String edited in <String>[first, second]) {
        final (IncrementalParseResult, int) edit = countMovedHtmlNodes(
          () => parser.parseIncremental(
            edited,
            previousDocument: document,
            edit: _editOf(was, edited),
          ),
        );
        document = edit.$1.document;
        final MarkdownDocument parsed = engine.parse(edited);
        expect(edit.$2, greaterThan(0), reason: 'the edit moves the run');
        expect(document.toHtml(), parsed.toHtml());
        expect(_outline(document.blocks), _outline(parsed.blocks));
        expect(
          _outline(document.blocks).where((String l) => l.contains('Alert')),
          isEmpty,
        );
        expect(document.toHtml(), contains('[!NOTE]'));
        expect(document.toHtml(), contains('[!TIP]'));
        was = edited;
      }
    }
  });

  // The children of an element another element holds convert apart from
  // the run's top level, and what they convert to still stands there as
  // the Markdown layer's own nodes: an edit takes the ones before it as
  // those nodes, not as content an HTML block gathers.
  // Mutation: record which blocks are units only for a list converted at
  // the top level (red: an `HtmlBlockNode` holds the first paragraph).
  test('an edit keeps the kinds of the blocks before it in a nested '
      'element', () {
    const List<(String, String)> edits = <(String, String)>[
      ('<ul>\n\n<b>\n\nP7\n\nq\n', '<ul>\n\n<b>\n\nP7\n\nq w\n'),
      (
        '<ul>\n<a href="u">\n\n```\n```\n\n> [!NOTE]\n> P14 <mark>m</mark>\n',
        '<ul>\n<a href="u">\n\n```\n```\n\n<b>',
      ),
      (
        '<ul>\n\n> - P6 <b>unclosed\n\nP7 <mark>m</mark>\n\n4. b\n',
        '<ul>\n\n> - P6 <b>unclosed\n\nP7 <mark>m</mark>\n\n4. b w0\n',
      ),
    ];
    for (final MarkdownOptions options in _presets) {
      final MarkdownEngine engine = MarkdownEngine(defaultOptions: options);
      for (final (String source, String edited) in edits) {
        final MarkdownDocument document =
            IncrementalMarkdownParser(engine: engine)
                .parseIncremental(
                  edited,
                  previousDocument: engine.parse(source),
                  edit: _editOf(source, edited),
                )
                .document;
        final MarkdownDocument parsed = engine.parse(edited);
        expect(_outline(document.blocks), _outline(parsed.blocks));
        expect(document.toHtml(), parsed.toHtml());
      }
    }
  });

  // A stream's chunk takes the blocks before it from the same records.
  // Mutation: record which blocks are units only for a list converted at
  // the top level (red: an `HtmlBlockNode` holds the first paragraph).
  test('a stream chunk keeps the kinds of the blocks before it in a nested '
      'element', () {
    const List<String> sources = <String>[
      '<ul>\n\n<b>\n\nP7\n\nq\n\nr w\n',
      '<ul>\n\n> - P6 <b>unclosed\n\nP7 <mark>m</mark>\n\n4. b w0\n\nq\n',
    ];
    for (final MarkdownOptions options in _presets) {
      final MarkdownEngine engine = MarkdownEngine(defaultOptions: options);
      for (final String source in sources) {
        final StreamingMarkdownController controller =
            StreamingMarkdownController(options: options);
        final StringBuffer fed = StringBuffer();
        for (final String line in source.split('\n')) {
          controller.append('$line\n');
          fed.write('$line\n');
          expect(
            _outline(controller.document.blocks),
            _outline(engine.parse(fed.toString()).blocks),
            reason: '${options.githubSurface} $fed',
          );
        }
        controller.finish();
        final MarkdownDocument parsed = engine.parse(fed.toString());
        expect(_outline(controller.document.blocks), _outline(parsed.blocks));
        expect(controller.document.toHtml(), parsed.toHtml());
      }
    }
  });

  // An inline element with an id writes the id into the blocks its content
  // converts to: into the first of them, or as a block before them. A run
  // that takes blocks from an element nested in it takes the blocks as the
  // nested element converted them, each at its place, and the id is
  // written into them once.
  // Mutation: record a list nested in an element that writes its id (red:
  // the edited document holds the paragraph twice and no blockquote).
  test('an edit and a stream chunk take the blocks of an element nested in '
      'one with an id as they were converted', () {
    const List<(String, String)> edits = <(String, String)>[
      (
        '<b id="y">\n\n```\n```\nP12 <i>open\n> <div>\n\n  > nested hi\n',
        '<b id="y">\n\n```\n```\nP12 <i>open\n> <div>\n\n  > nested hi w\n',
      ),
      (
        '<a id="z">\n\n<i>\n\nP1\n\nP2\n\nq\n',
        '<a id="z">\n\n<i>\n\nP1\n\nP2\n\nq w\n',
      ),
    ];
    for (final MarkdownOptions options in _presets) {
      final MarkdownEngine engine = MarkdownEngine(defaultOptions: options);
      for (final (String source, String edited) in edits) {
        final MarkdownDocument document =
            IncrementalMarkdownParser(engine: engine)
                .parseIncremental(
                  edited,
                  previousDocument: engine.parse(source),
                  edit: _editOf(source, edited),
                )
                .document;
        final MarkdownDocument parsed = engine.parse(edited);
        expect(_shapes(document.blocks), _shapes(parsed.blocks));
        expect(document.toHtml(), parsed.toHtml());
        final StreamingMarkdownController controller =
            StreamingMarkdownController(options: options);
        final StringBuffer fed = StringBuffer();
        for (final String line in edited.split('\n')) {
          controller.append('$line\n');
          fed.write('$line\n');
          expect(
            _shapes(controller.document.blocks),
            _shapes(engine.parse(fed.toString()).blocks),
            reason: '${options.githubSurface} $fed',
          );
        }
        controller.finish();
      }
    }
  });

  // A heading element that holds blocks records on the last of them that it
  // ends the heading's group, which takes part in the block's content hash.
  // Mutation: record the mark on the block (red: the list keeps the mark
  // once a paragraph follows it).
  test('an edit and a stream chunk mark the last block of a heading that '
      'holds blocks', () {
    const String shorter = '<h3>\n\n<i>b\n- c\n\n<!-- x -->\n\n';
    const String longer = '<h3>\n\n<i>b\n- c\n\n<!-- x -->\n\nd\n';
    for (final MarkdownOptions options in _presets) {
      final MarkdownEngine engine = MarkdownEngine(defaultOptions: options);
      List<int> hashes(MarkdownDocument document) => <int>[
        for (final MarkdownBlockNode block in document.blocks)
          if (block is! HtmlBlockNode) block.contentHash,
      ];
      for (final (String source, String edited) in const <(String, String)>[
        (shorter, longer),
        (longer, shorter),
      ]) {
        final MarkdownDocument previous = engine.parse(source);
        final List<int> before = hashes(previous);
        final MarkdownDocument document =
            IncrementalMarkdownParser(engine: engine)
                .parseIncremental(
                  edited,
                  previousDocument: previous,
                  edit: _editOf(source, edited),
                )
                .document;
        final MarkdownDocument parsed = engine.parse(edited);
        expect(hashes(document), hashes(parsed));
        expect(document.toHtml(), parsed.toHtml());
        expect(hashes(previous), before);
      }
      final StreamingMarkdownController controller =
          StreamingMarkdownController(options: options);
      final StringBuffer fed = StringBuffer();
      for (final String line in longer.split('\n')) {
        controller.append('$line\n');
        fed.write('$line\n');
        expect(
          hashes(controller.document),
          hashes(engine.parse(fed.toString())),
          reason: '${options.githubSurface} $fed',
        );
      }
      controller.finish();
    }
  });

  // The last block of a heading element that holds blocks records that it
  // ends the heading's group in a copy, for the block itself stands in its
  // unit's memo too, and content that follows it later takes it from there.
  // The quote is such a unit, and `<section>` one level in holds another.
  // Mutation: record the mark on the block (red: the quote keeps the mark
  // once a paragraph follows it).
  test('a unit that stood last in a heading holds no mark once content '
      'follows it', () {
    for (final MarkdownOptions options in _presets) {
      final MarkdownEngine engine = MarkdownEngine(defaultOptions: options);
      for (final String source in const <String>[
        '<h3>\n\n> q\n\n<b>r\n\n> s\n\nt\n',
        '<h3>\n\n<section>\n\n> q\n\n<b>r\n\n> s\n\nt\n',
        '### a <div>\n\n> q\n\n<b>r\n\n> s\n\nt\n',
      ]) {
        final StreamingMarkdownController controller =
            StreamingMarkdownController(options: options);
        for (int end = 1; end <= source.length; end++) {
          controller.append(source.substring(end - 1, end));
          final String fed = source.substring(0, end);
          expect(
            _hashes(controller.document.blocks),
            _hashes(engine.parse(fed).blocks),
            reason: '${options.githubSurface} $fed',
          );
        }
        controller.finish();
      }
    }
  });

  // An edit that leaves the document with no run: the blocks outside its
  // window are the previous fold layer's, whose headings hold their slugs,
  // while the Markdown layer's headings hold none when their slug base
  // differs from their text (an image writes none of it).
  // Mutation: return the Markdown layer as the fold layer when no run is
  // left (red: the heading before the window has no id).
  test('an edit that ends the last run keeps the slugs of the headings '
      'outside its window', () {
    const String heading = '<h2>Raw <img alt="z" src="a.png"></h2>\n\n';
    for (final MarkdownOptions options in _presets) {
      final MarkdownEngine engine = MarkdownEngine(defaultOptions: options);
      for (final (String source, String edited) in const <(String, String)>[
        ('$heading<p>un\n\ntail\n', '${heading}text\n\ntail\n'),
        ('$heading<p>un\n\n# Q\n', '${heading}text\n\n# Q\n'),
        (
          '${heading}a\n\n<p>un\n\n$heading# Q\n',
          '${heading}a\n\n$heading# Q\n',
        ),
      ]) {
        final MarkdownDocument document =
            IncrementalMarkdownParser(engine: engine)
                .parseIncremental(
                  edited,
                  previousDocument: engine.parse(source),
                  edit: _editOf(source, edited),
                )
                .document;
        final MarkdownDocument parsed = engine.parse(edited);
        expect(document.toHtml(), parsed.toHtml());
        expect(_shapes(document.blocks), _shapes(parsed.blocks));
        expect(
          <String>[for (final i in document.outline) i.slug],
          <String>[for (final i in parsed.outline) i.slug],
        );
      }
    }
  });

  // A chunk of a stream under an unclosed inline tag: the settle loop reads a
  // walk that leaves the run open, and the published document's fold, which
  // adds the footnote section, goes on from it and ends the run. The chunk
  // the tag opens in ends the run for the settle loop too: how the run ends
  // is known once a fold of the stream has ended it.
  // Mutation: let `HtmlStreamWalk.endIsKnown` answer false (red: 2 an
  // append).
  test('a stream chunk after an unclosed inline tag ends its run once', () {
    final StringBuffer out = StringBuffer('<b>stray[^n]\n\n[^n]: Note.\n\n');
    for (int i = 1; i <= 80; i++) {
      out.write('Paragraph $i with **strong** text.\n\n- one $i\n- two $i\n\n');
    }
    final String source = out.toString();
    for (final MarkdownOptions options in _presets) {
      final StreamingMarkdownController controller =
          StreamingMarkdownController(options: options);
      addTearDown(controller.dispose);
      final List<int> ended = <int>[];
      for (int i = 0; i < 60; i++) {
        final String chunk = source.substring(
          (i * source.length) ~/ 60,
          ((i + 1) * source.length) ~/ 60,
        );
        ended.add(countFoldRunEnds(() => controller.append(chunk)).$2);
      }
      expect(ended, <int>[
        2,
        for (int i = 1; i < 60; i++) 1,
      ], reason: '${options.githubSurface}');
      expect(controller.settledPrefixBlockCount, greaterThan(100));
      expect(
        controller.finish().toHtml(),
        MarkdownEngine(defaultOptions: options).parse(source).toHtml(),
      );
    }
  });

  // The settle loop's walk reads its source before the blocks it walked
  // settle, while the stream holds their text, so a stream that needs none
  // of its settled text copies none.
  // Mutation: drop the `holdSource` call in `_foldForSettle` (red: definition
  // steps are counted).
  test('a stream under an unclosed inline tag copies no settled text', () {
    final StringBuffer out = StringBuffer('<b>stray\n\n');
    for (int i = 1; i <= 40; i++) {
      out.write('Paragraph $i with **strong** text.\n\n- one $i\n- two $i\n\n');
    }
    final String source = out.toString();
    for (final MarkdownOptions options in _presets) {
      final StreamingMarkdownController controller =
          StreamingMarkdownController(options: options);
      addTearDown(controller.dispose);
      debugResetStreamingCounters();
      for (int i = 0; i < source.length; i += 100) {
        controller.append(
          source.substring(i, math.min(i + 100, source.length)),
        );
      }
      expect(controller.settledPrefixBlockCount, greaterThan(50));
      expect(
        debugStreamingDefinitionSteps,
        0,
        reason: '${options.githubSurface}',
      );
      expect(
        controller.finish().toHtml(),
        MarkdownEngine(defaultOptions: options).parse(source).toHtml(),
      );
    }
  });

  // A fold of the stream takes one id for the run it ends, and a published
  // document that adds a footnote section is folded after the layer the
  // settle loop reads, so such a chunk takes two ids whether or not the
  // settle loop had to end the run. The id shows on the `<div>` of the last
  // chunk.
  // Mutation: take no id for the settle loop's walk in `_foldStream` when
  // the published layer is longer (red: 5 for 7).
  test('a stream names a run the same whether the settle loop ended it or '
      'left it open', () {
    const List<String> body = <String>[
      '<b>\n\none[^n]\n\n',
      'two\n\n',
      'three\n\n',
      '<div>x</div>\n\n',
    ];
    for (final MarkdownOptions options in _presets) {
      for (final (String definition, String id) in const <(String, String)>[
        ('', 'stream-h-3'),
        ('[^n]: Note.\n\n', 'stream-h-7'),
      ]) {
        final StreamingMarkdownController controller =
            StreamingMarkdownController(options: options);
        addTearDown(controller.dispose);
        controller.append(definition);
        body.forEach(controller.append);
        expect(
          <String>{
            for (final MarkdownBlockNode block in controller.document.blocks)
              ...RegExp(
                r'stream-h-\d+',
              ).allMatches(block.blockId).map((Match m) => m[0]!),
          },
          <String>{id},
          reason: '${options.githubSurface} "$definition"',
        );
      }
    }
  });
}
