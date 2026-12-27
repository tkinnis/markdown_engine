import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/ast.dart'
    show
        HtmlInheritedContext,
        HtmlRunAttachment,
        HtmlWrapperEntry,
        childBlockListsOf,
        htmlInheritedContextOf,
        htmlRunAttachmentOf;
import 'package:markdown_engine/src/document.dart'
    show documentMarkdownLayer, documentRunIndex;
import 'package:markdown_engine/src/html_block_parser.dart'
    show
        foldFeedInlinesOf,
        headingOutlineTextOf,
        headingSlugTextOf,
        startsFoldSplitGroup;
import 'package:markdown_engine/src/list_nesting.dart'
    show isListNestingRebuilt;
import 'package:test/test.dart';

import 'support/line_invariants.dart' show allPaths, blockInlines;
import 'support/repo_root.dart';

const MarkdownEngine _engine = MarkdownEngine();
const IncrementalMarkdownParser _incremental = IncrementalMarkdownParser();

const List<(String, MarkdownOptions)> _presets = <(String, MarkdownOptions)>[
  ('github', MarkdownOptions.github()),
  ('githubComment', MarkdownOptions.githubComment()),
  ('resolveHtml', MarkdownOptions(resolveHtml: true)),
  ('default', MarkdownOptions()),
];

/// Documents whose HTML elements wrap Markdown blocks, alone and inside the
/// containers that hold blocks.
const Map<String, String> _wrapped = <String, String>{
  'a link round two paragraphs':
      '<a href="https://example.com">\n\nFirst\n\nSecond\n\n</a>\n\nAfter\n',
  'a heading round two paragraphs':
      '<h1 align="center">\n\nFirst\n\nSecond\n\n</h1>\n\n# First\n',
  'a link of paragraphs on one line':
      '<a href="https://example.com"><p>First</p><p>Second</p></a>\n\nAfter\n',
  'bold round blocks': '<b>\n\nFirst\n\n- item\n\n```\ncode\n```\n\n</b>\n',
  'a link round code, a formula and a table':
      '<a href="https://example.com">\n\n```\ncode\n```\n\n\$\$\nx\n\$\$\n\n'
      '| A |\n| - |\n| b |\n\n</a>\n\nAfter\n',
  'a link in a quote':
      '> <a href="https://example.com">\n>\n> First\n>\n> Second\n>\n> </a>\n',
  'a heading in a quote': '> <h2>\n>\n> First\n>\n> Second\n>\n> </h2>\n',
  'a link in a list item':
      '- <a href="https://example.com">\n\n  First\n\n  Second\n\n  </a>\n',
  'a heading in a list item': '- <h3>\n\n  First\n\n  Second\n\n  </h3>\n',
  'a link in a footnote':
      'Cited[^n].\n\n[^n]:\n    <a href="https://example.com">\n\n'
      '    First\n\n    Second\n\n    </a>\n',
  'a paragraph its raw tags split':
      'Lead <div>inside</div> tail\n\nBetween </p> two\n\nAfter\n',
  'raw tags that draw nothing': 'One </b> two\n\n</i>\n\nThree\n',
  'a table with block cells':
      '| A | B |\n| - | - |\n| <ul><li>x</li></ul> | <h2>Cell</h2> |\n',
  'a heading with an emoji and an image':
      '# Go :rocket: "now" ![alt](https://example.com/a.png)\n\n'
      '# Go :rocket: "now" ![alt](https://example.com/a.png)\n',
  'an abbreviation in a heading':
      '# The "HTML" :rocket: page\n\n*[HTML]: HyperText\n',
  'lists nested past ten': _deepList,
};

const String _deepList =
    '- 1\n  - 2\n    - 3\n      - 4\n        - 5\n          - 6\n'
    '            - 7\n              - 8\n                - 9\n'
    '                  - 10\n                    - 11\n'
    '                      - 12\n\n                        tail\n\nAfter\n';

/// The inherited contexts the blocks of [doc] hold, in reading order.
List<HtmlInheritedContext> _contexts(MarkdownDocument doc) {
  final List<HtmlInheritedContext> out = <HtmlInheritedContext>[];
  void walk(MarkdownBlockNode b) {
    final HtmlInheritedContext? context = htmlInheritedContextOf(b);
    if (context != null) {
      out.add(context);
    }
    for (final List<MarkdownBlockNode> list in childBlockListsOf(b)) {
      list.forEach(walk);
    }
  }

  doc.blocks.forEach(walk);
  return out;
}

/// The facts of every block of [doc], in both of its layers, that no public
/// getter shows whole.
List<String> _facts(MarkdownDocument doc) {
  final List<String> out = <String>[];
  String context(HtmlInheritedContext? c) => c == null
      ? '-'
      : '${c.headingLevel}/${c.leadsHeadingGroup}/${c.endsHeadingLevel}/${c.restOmitted}/'
            '${c.wrappers.map((HtmlWrapperEntry w) => '${w.tagName}:${w.destination}')}';
  String attachment(HtmlRunAttachment? a) => a == null
      ? '-'
      : '${a.runTree.runtimeType} ${a.startNodeIndex}..${a.endNodeIndex} '
            '${a.partToPath} ${a.partsMayHoldHeadings} '
            '${a.footnoteSectionPath}/${a.footnoteSectionBack} '
            '${a.offsetDelta}/${a.lineDelta}';
  void walk(MarkdownBlockNode b, String at) {
    out.add(
      '$at ${b.runtimeType} ${b.blockId} ${b.span} ${b.contentHash} '
      '${context(htmlInheritedContextOf(b))} '
      '${attachment(htmlRunAttachmentOf(b))} '
      '${startsFoldSplitGroup(b)} ${isListNestingRebuilt(b)} '
      '${b is HeadingNode ? '${b.slug}|${headingSlugTextOf(b)}|${headingOutlineTextOf(b)}' : ''}'
      '${<int>[for (final List<MarkdownInlineNode> i in blockInlines(b)) foldFeedInlinesOf(i).length]}',
    );
    int k = 0;
    for (final List<MarkdownBlockNode> list in childBlockListsOf(b)) {
      for (final MarkdownBlockNode child in list) {
        walk(child, '$at.${k++}');
      }
    }
  }

  int i = 0;
  for (final MarkdownBlockNode b in doc.blocks) {
    walk(b, 'fold ${i++}');
  }
  i = 0;
  for (final MarkdownBlockNode b in documentMarkdownLayer(doc)) {
    walk(b, 'markdown ${i++}');
  }
  out.add('runs ${documentRunIndex(doc).runs.length}');
  return out;
}

/// What a reader of [sent] sees that a reader of [local], the same parse
/// made here, does not; empty when a document reads the same on both.
void _expectSame(MarkdownDocument sent, MarkdownDocument local, String label) {
  expect(sent.toHtml(), local.toHtml(), reason: '$label: toHtml');
  expect(_facts(sent), _facts(local), reason: '$label: facts');
  expect(
    jsonEncode(sent.toJson()),
    jsonEncode(local.toJson()),
    reason: '$label: toJson',
  );
  expect(
    sent.toPlainText(style: MarkdownTextStyle.rendered),
    local.toPlainText(style: MarkdownTextStyle.rendered),
    reason: '$label: rendered text',
  );
  final List<List<MarkdownBlockNode>> sentPaths = allPaths(sent);
  final List<List<MarkdownBlockNode>> localPaths = allPaths(local);
  expect(sentPaths.length, localPaths.length, reason: label);
  for (int i = 0; i < sentPaths.length; i++) {
    expect(
      sent.renderedTextOf(sentPaths[i].last),
      local.renderedTextOf(localPaths[i].last),
      reason: '$label: rendered text of block $i',
    );
  }
  List<String> ids(MarkdownDocument doc, int line) => <String>[
    for (final MarkdownBlockNode b in doc.blockPathAtLine(line)) b.blockId,
  ];
  final int lines = '\n'.allMatches(local.source).length + 1;
  for (int line = 1; line <= lines; line++) {
    expect(ids(sent, line), ids(local, line), reason: '$label: line $line');
  }
  expect(sent.blocks, local.blocks, reason: '$label: blocks');
}

/// Parses each of [cases] in an isolate of its own and sends them back.
Future<List<MarkdownDocument>> _parseAway(
  List<(String, MarkdownOptions)> cases,
) => Isolate.run(
  () => <MarkdownDocument>[
    for (final (String source, MarkdownOptions options) in cases)
      const MarkdownEngine().parse(source, options: options),
  ],
);

/// The text of [source] with [insert] at [at], and the edit that says so.
(String, MarkdownTextEdit) _inserted(String source, int at, String insert) => (
  source.replaceRange(at, at, insert),
  MarkdownTextEdit.lengths(
    startOffset: at,
    deletedLength: 0,
    insertedLength: insert.length,
  ),
);

/// A document of [r] in which HTML elements open and close between, inside
/// and across Markdown blocks.
String _htmlDocument(Random r) {
  const List<String> tags = <String>[
    '<a href="https://example.com">',
    '</a>',
    '<h1 align="center">',
    '</h1>',
    '<h3>',
    '</h3>',
    '<b>',
    '</b>',
    '<div align="right">',
    '</div>',
    '<details><summary>Sum</summary>',
    '</details>',
    '<a href="https://example.com/p"><p>One</p><p>Two</p></a>',
    '<h2><p>One</p><p>Two</p></h2>',
    '<ul><li>',
    '</li></ul>',
    '</p>',
    '<table><tr><td><h2>Cell</h2></td></tr></table>',
  ];
  const List<String> texts = <String>[
    'Plain words',
    '# Title',
    '# Title :rocket: "q"',
    'With <b>bold and *open*',
    'Closes</b> here <div>block</div> tail',
    '- item\n- item two',
    '```\ncode\n```',
    '| a | b |\n| - | - |\n| <h2>c</h2> | <ul><li>d</li></ul> |',
    'Cited[^n]',
    'Term\n: Body',
  ];
  final StringBuffer out = StringBuffer();
  final int n = 2 + r.nextInt(9);
  for (int i = 0; i < n; i++) {
    final String block = r.nextInt(5) < 3
        ? tags[r.nextInt(tags.length)]
        : texts[r.nextInt(texts.length)];
    final (String first, String rest) = switch (r.nextInt(8)) {
      0 => ('> ', '> '),
      1 => ('- ', '  '),
      _ => ('', ''),
    };
    out.writeln(first + block.split('\n').join('\n$rest'));
    if (r.nextInt(6) != 0) {
      out.writeln();
    }
  }
  if (r.nextBool()) {
    out.write(
      '\n[^n]: Note\n\n    <a href="https://example.com/n">\n\n'
      '    Inside\n\n    </a>\n',
    );
  }
  return out.toString();
}

void main() {
  group('a document parsed in another isolate', () {
    for (final MapEntry<String, String>(key: name, value: source)
        in _wrapped.entries) {
      for (final (String preset, MarkdownOptions options) in _presets) {
        test('reads as one parsed here: $name, $preset', () async {
          // Mutation: keep any fact of a node in an Expando.
          final MarkdownDocument sent = (await _parseAway(
            <(String, MarkdownOptions)>[(source, options)],
          )).single;
          _expectSame(
            sent,
            _engine.parse(source, options: options),
            '$name, $preset',
          );
        });
      }
    }

    test(
      'gives the blocks an element wraps what the element gave them',
      () async {
        // Mutation: drop the inherited context from the node.
        const MarkdownOptions options = MarkdownOptions.github();
        final List<MarkdownDocument> docs =
            await _parseAway(<(String, MarkdownOptions)>[
              (_wrapped['a link round two paragraphs']!, options),
              (_wrapped['a heading round two paragraphs']!, options),
            ]);
        final List<HtmlInheritedContext> linked = _contexts(docs[0]);
        expect(linked, hasLength(2));
        for (final HtmlInheritedContext context in linked) {
          expect(context.wrappers.single.destination, 'https://example.com');
        }
        final List<HtmlInheritedContext> headed = _contexts(docs[1]);
        expect(headed, hasLength(3));
        expect(headed.first.leadsHeadingGroup, isTrue);
        for (final HtmlInheritedContext context in headed.skip(1)) {
          expect(context.headingLevel, 1);
        }
        expect(docs[1].outline.first.text, 'First Second');

        // Mutation: give a rebuilt top-level list no mark.
        final MarkdownDocument nested = (await _parseAway(
          <(String, MarkdownOptions)>[(_deepList, options)],
        )).single;
        expect(documentMarkdownLayer(nested).where(isListNestingRebuilt), [
          isA<ListNode>(),
        ]);
      },
    );

    test('edits as one parsed here', () async {
      // Mutation: keep the Markdown layer, the written tags or the split
      // groups in an Expando.
      final List<(String, String, MarkdownOptions)> cases =
          <(String, String, MarkdownOptions)>[
            for (final MapEntry<String, String> e in _wrapped.entries)
              for (final (String preset, MarkdownOptions options) in _presets)
                ('${e.key}, $preset', e.value, options),
          ];
      final List<MarkdownDocument> sent = await _parseAway(
        <(String, MarkdownOptions)>[for (final c in cases) (c.$2, c.$3)],
      );
      for (int i = 0; i < cases.length; i++) {
        final (String label, String source, MarkdownOptions options) = cases[i];
        final MarkdownDocument local = _engine.parse(source, options: options);
        for (final int at in <int>[0, source.length ~/ 2, source.length]) {
          final (String next, MarkdownTextEdit edit) = _inserted(
            source,
            at,
            at == 0 ? 'New\n\n' : 'x',
          );
          MarkdownDocument edited(MarkdownDocument from) => _incremental
              .parseIncremental(
                next,
                previousDocument: from,
                edit: edit,
                options: options,
              )
              .document;
          final MarkdownDocument after = edited(sent[i]);
          _expectSame(after, edited(local), '$label, edited at $at');
          expect(
            after.toHtml(),
            _engine.parse(next, options: options).toHtml(),
            reason: '$label, edited at $at',
          );
        }
      }
    });

    test('reads the same once sent on to a third isolate', () async {
      // Mutation: record a fact where only the first receiver looks.
      for (final (String preset, MarkdownOptions options) in _presets) {
        final List<(String, MarkdownOptions)> cases =
            <(String, MarkdownOptions)>[
              for (final String source in _wrapped.values) (source, options),
            ];
        final List<MarkdownDocument> once = await _parseAway(cases);
        // A closure's documents are copied into the isolate it runs in,
        // whose result is handed over whole.
        final (
          List<MarkdownDocument> twice,
          List<String> html,
        ) = await Isolate.run(
          () => (
            once,
            <String>[for (final MarkdownDocument d in once) d.toHtml()],
          ),
        );
        for (int i = 0; i < cases.length; i++) {
          final MarkdownDocument local = _engine.parse(
            cases[i].$1,
            options: options,
          );
          expect(html[i], local.toHtml(), reason: preset);
          _expectSame(
            twice[i],
            local,
            '${_wrapped.keys.elementAt(i)}, $preset',
          );
        }
      }
    });

    test('an edited and a streamed document read the same once sent', () async {
      // Mutation: drop a fact from the copy an edit or a stream makes.
      const MarkdownOptions options = MarkdownOptions.github();
      for (final MapEntry<String, String>(key: name, value: source)
          in _wrapped.entries) {
        final (String next, MarkdownTextEdit edit) = _inserted(
          source,
          0,
          'New\n\n',
        );
        final MarkdownDocument edited = _incremental
            .parseIncremental(
              next,
              previousDocument: _engine.parse(source, options: options),
              edit: edit,
              options: options,
            )
            .document;
        _expectSame(await Isolate.run(() => edited), edited, '$name, edited');
        final StreamingMarkdownController stream = StreamingMarkdownController(
          options: options,
        );
        for (int at = 0; at < source.length; at += 7) {
          stream.append(source.substring(at, min(at + 7, source.length)));
        }
        final MarkdownDocument streamed = stream.document;
        _expectSame(
          await Isolate.run(() => streamed),
          streamed,
          '$name, streamed',
        );
      }
    });
  });

  group('every corpus document parsed in another isolate', () {
    for (final (String preset, MarkdownOptions options) in _presets) {
      test('reads as one parsed here under $preset', () async {
        final List<String> sources = <String>[
          for (final Object? example
              in jsonDecode(readCorpusFile('spec/commonmark_0.31.2.json'))
                  as List<Object?>)
            (example! as Map<String, Object?>)['markdown']! as String,
          for (final String dir in <String>['github/inputs', 'extensions'])
            for (final File file in Directory(
              corpusPath(dir),
            ).listSync().whereType<File>())
              if (file.path.endsWith('.md')) file.readAsStringSync(),
        ];
        expect(sources.length, greaterThan(850));
        final List<MarkdownDocument> sent = await _parseAway(
          <(String, MarkdownOptions)>[
            for (final String s in sources) (s, options),
          ],
        );
        for (int i = 0; i < sources.length; i++) {
          _expectSame(
            sent[i],
            _engine.parse(sources[i], options: options),
            '$preset: ${sources[i]}',
          );
        }
      });
    }
  });

  test('generated HTML documents read and edit as ones parsed here', () async {
    const int seeds = 400;
    final List<(String, MarkdownOptions)> cases = <(String, MarkdownOptions)>[
      for (int seed = 0; seed < seeds; seed++)
        (_htmlDocument(Random(seed)), _presets[seed % 3].$2),
    ];
    final List<MarkdownDocument> sent = await _parseAway(cases);
    for (int seed = 0; seed < seeds; seed++) {
      final (String source, MarkdownOptions options) = cases[seed];
      final MarkdownDocument local = _engine.parse(source, options: options);
      _expectSame(sent[seed], local, 'seed $seed:\n$source');
      final int at = Random(seed).nextInt(source.length + 1);
      final (String next, MarkdownTextEdit edit) = _inserted(source, at, 'z');
      MarkdownDocument edited(MarkdownDocument from) => _incremental
          .parseIncremental(
            next,
            previousDocument: from,
            edit: edit,
            options: options,
          )
          .document;
      _expectSame(
        edited(sent[seed]),
        edited(local),
        'seed $seed, edited at $at:\n$source',
      );
    }
  });
}
