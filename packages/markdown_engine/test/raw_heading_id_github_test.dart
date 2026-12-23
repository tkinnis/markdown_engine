// The id of a heading written as a raw HTML element, or split by raw HTML,
// is made from the element's whole text as GitHub reads it: the Markdown
// blocks the element holds, with shortcodes by name, task markers and alert
// titles, and no image text.
//
// The rows hold sources rendered by github.com and the ids it gave.
import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/ast.dart'
    show
        debugAnyTypedInlineTextWritten,
        debugBlockStructuralContentEquals,
        debugResetTypedInlineTexts;
import 'package:markdown_engine/src/html_block_parser.dart'
    show
        countHeadingElementTextChildWalks,
        headingOutlineTextOf,
        headingSlugTextOf;
import 'package:test/test.dart';

/// A capture of github.com: the source, and the ids of its headings in
/// document order.
typedef HeadingIdRow = ({String name, String source, List<String> ids});

const List<HeadingIdRow> headingIdRows = <HeadingIdRow>[
  (
    name: 'center',
    source: '<h1 align="center">\n\nMy Title\n\n</h1>\n',
    ids: <String>['my-title'],
  ),
  (
    name: 'code',
    source: '<h2>\n\n```\nqf\n```\n\n</h2>\n',
    ids: <String>['qf'],
  ),
  (
    name: 'div',
    source: '<h2>\n\n<div>qj</div>\n\n</h2>\n',
    ids: <String>['qj'],
  ),
  (name: 'em', source: '<h2>\n\n*qtwo* x\n\n</h2>\n', ids: <String>['qtwo-x']),
  (
    name: 'image',
    source: '<h2>\n\n![alt words](https://example.com/a.png)\n\n</h2>\n',
    ids: <String>[],
  ),
  (
    name: 'list',
    source: '<h2>\n\n- qd\n- qe\n\n</h2>\n',
    ids: <String>['qdqe'],
  ),
  (
    name: 'mixed',
    source: '<h2>\n\nqk\n\n> ql <b>qm</b>\n\n</h2>\n',
    ids: <String>['qkql-qm'],
  ),
  (name: 'para', source: '<h2>\n\nqone\n\n</h2>\n', ids: <String>['qone']),
  (name: 'quote', source: '<h2>\n\n> qc\n\n</h2>\n', ids: <String>['qc']),
  (
    name: 'table',
    source: '<h2>\n\n|qg|\n|-|\n|qh|\n\n</h2>\n',
    ids: <String>['qgqh'],
  ),
  (name: 'two', source: '<h2>\n\nqa\n\nqb\n\n</h2>\n', ids: <String>['qaqb']),
  (
    name: 'alert',
    source: '<h2>\n\n> [!NOTE]\n> q3\n\n</h2>\n',
    ids: <String>['noteq3'],
  ),
  (
    name: 'codelines',
    source: '<h2>\n\n```dart\nfinal a = 1;\n  b c\n```\n\n</h2>\n',
    ids: <String>['final-a--1--b-c'],
  ),
  (
    name: 'details',
    source: '<h2>\n<details>\n\nqf\n\n</details>\n</h2>\n',
    ids: <String>['qf'],
  ),
  (
    name: 'dup',
    source: '<h2>\n\nqe\n\n</h2>\n\n# qe\n\n<h2>\n\nqe\n\n</h2>\n',
    ids: <String>['qe', 'qe-1', 'qe-2'],
  ),
  (
    name: 'emoji',
    source: '<h2>\n\n:rocket: q1\n\n</h2>\n',
    ids: <String>['rocket-q1'],
  ),
  (
    name: 'emojiraw',
    source: '<h2>\n\n:rocket: <b>q2</b>\n\n</h2>\n',
    ids: <String>['rocket-q2'],
  ),
  (
    name: 'fnref',
    source: '<h2>\n\nq7[^a]\n\n</h2>\n\n[^a]: note\n',
    ids: <String>['q71'],
  ),
  (name: 'hard', source: '<h2>\n\nqa  \nqb\n\n</h2>\n', ids: <String>['qaqb']),
  (
    name: 'hr',
    source: '<h2>\n\nqg\n\n---\n\nqh\n\n</h2>\n',
    ids: <String>['qgqh'],
  ),
  (
    name: 'imgtext',
    source: '<h2>\n\n![alt](https://example.com/a.png) qc\n\n</h2>\n',
    ids: <String>['-qc'],
  ),
  (
    name: 'math',
    source: '<h2>\n\nq5 \$a+b\$\n\n</h2>\n',
    ids: <String>['q5-ab'],
  ),
  (
    name: 'mathblock',
    source: '<h2>\n\n\$\$\nq6\n\$\$\n\n</h2>\n',
    ids: <String>['q6'],
  ),
  (
    name: 'mermaid',
    source: '<h2>\n\n```mermaid\ngraph TD\n```\n\n</h2>\n',
    ids: <String>['graph-td'],
  ),
  (name: 'soft', source: '<h2>\n\nq8\nq9\n\n</h2>\n', ids: <String>['q8q9']),
  (name: 'task', source: '<h2>\n\n- [x] q4\n\n</h2>\n', ids: <String>['x-q4']),
  (
    name: 'codespan',
    source: '<h2>\n\n`qn  o` &lt;qp&gt;\n\n</h2>\n',
    ids: <String>['qn--o-qp'],
  ),
  (
    name: 'icode',
    source: '<h2>\n\n    qz  1\n\n</h2>\n',
    ids: <String>['qz--1'],
  ),
  (
    name: 'indentmd',
    source: '<h2>\n\n  qr\n\n  </h2>\n',
    ids: <String>['qr--'],
  ),
  (
    name: 'link',
    source:
        '<h2>\n\n[qq](https://example.com) https://example.com/x @octocat #1\n\n</h2>\n',
    ids: <String>['qq-httpsexamplecomx-octocat-1'],
  ),
  (
    name: 'rawemoji',
    source: '<h1>:rocket: qa</h1>\n',
    ids: <String>['rocket-qa'],
  ),
  (
    name: 'rawmulti',
    source:
        '<h1>\n  <img src="https://example.com/a.png">\n  <br>\n  Title c\n  <br>\n</h1>\n',
    ids: <String>['------title-c--'],
  ),
  (
    name: 'rawpad',
    source: '<h1>\n  Title a\n</h1>\n',
    ids: <String>['--title-a'],
  ),
  (
    name: 'rawpad2',
    source: '<h1 align="center">  Title b  </h1>\n',
    ids: <String>['--title-b--'],
  ),
  (
    name: 'rawtabs',
    source: '<h1>\n\tTitle d\n</h1>\n',
    ids: <String>['title-d'],
  ),
  (
    name: 'sep',
    source: '<h2>\n\nqw\n\n<p>  qx </p>\n\nqy\n\n</h2>\n',
    ids: <String>['qw--qx-qy'],
  ),
  (
    name: 'smart',
    source: '<h2>\n\nqk &amp; "ql" -- qm...\n\n</h2>\n',
    ids: <String>['qk--ql----qm'],
  ),
  (
    name: 'table2',
    source: '<h2>\n\n| qs t | u |\n|-|-|\n| v | :rocket: |\n\n</h2>\n',
    ids: <String>['qs-tuvrocket'],
  ),
  (
    name: 'task2',
    source: '<h2>\n\n- [ ] qi\n- [X] qj\n\n</h2>\n',
    ids: <String>['--qix-qj'],
  ),
  (
    name: 'raw heading in italics in an item',
    source: '- <i><h3>x</h3>\n  ***\n  </i>\n- c',
    ids: <String>['x'],
  ),
  (
    name: 'heading split by bold in an item',
    source: '- a <b>b\n  # H </b>\n  t\n',
    ids: <String>['h-'],
  ),
  (
    name: 'heading in an item closed by a stray end tag',
    source: '- # a </h1><div>b</div>',
    ids: <String>['a-'],
  ),
  (
    name: 'heading in an item closed by a raw heading',
    source: '- # a <h2>b</h2>',
    ids: <String>['a-', 'b'],
  ),
  (
    name: 'heading in an item holding a div',
    source: '<div>\n\n- # a <div>b</div> c\n\n</div>',
    ids: <String>['a-b-c'],
  ),
  (name: 'atx', source: '<h2>\n\n# qi\n\n</h2>\n', ids: <String>['qi']),
  (
    name: 'nesthead',
    source: '<h2>\n<div>\n\n# qd\n\n</div>\n</h2>\n',
    ids: <String>['qd'],
  ),
  (name: 'listhead', source: '<h2>\n\n- # qh\n\n</h2>\n', ids: <String>['qh']),
  (
    name: 'nestdeep',
    source: '<h2>\n<div>\n\nqe\n\n# qf\n\n</div>\n</h2>\n',
    ids: <String>['qeqf'],
  ),
  (
    name: 'nestraw',
    source: '<h2><div><h1>qb</h1></div></h2>\n',
    ids: <String>['qb'],
  ),
  (
    name: 'nesttext',
    source: '<h2>qc<div><h1>qd</h1></div></h2>\n',
    ids: <String>['qcqd'],
  ),
  (name: 'quotehead', source: '<h2>\n\n> # qg\n\n</h2>\n', ids: <String>['qg']),
];

const MarkdownEngine _engine = MarkdownEngine();
const IncrementalMarkdownParser _incremental = IncrementalMarkdownParser(
  engine: _engine,
);
const MarkdownOptions _github = MarkdownOptions.github();
final MarkdownOptions _engineStyle = const MarkdownOptions.github().copyWith(
  headingSlugStyle: MarkdownSlugStyle.engine,
);

final RegExp _headingId = RegExp('<h[1-6][^>]*? id="user-content-([^"]*)"');

/// The ids of the headings in [document]'s HTML, in document order.
List<String> _ids(MarkdownDocument document) => <String>[
  for (final RegExpMatch match in _headingId.allMatches(document.toHtml()))
    match[1]!,
];

/// The document [source] makes when it streams in chunks of [size]
/// characters.
MarkdownDocument _stream(
  String source,
  int size, {
  MarkdownOptions options = _github,
}) {
  final StreamingMarkdownController controller = StreamingMarkdownController(
    engine: _engine,
    options: options,
  );
  for (int i = 0; i < source.length; i += size) {
    final int end = i + size < source.length ? i + size : source.length;
    controller.append(source.substring(i, end));
  }
  return controller.finish();
}

/// The document of [previous]'s source with [insert] in place of the
/// characters from [start] to [end], parsed as an edit of [previous].
MarkdownDocument _edit(
  MarkdownDocument previous,
  int start,
  int end,
  String insert, {
  MarkdownOptions options = _github,
}) => _incremental
    .parseIncremental(
      previous.source.replaceRange(start, end, insert),
      previousDocument: previous,
      editStartOffset: start,
      editOldEndOffset: end,
      editNewEndOffset: start + insert.length,
      options: options,
    )
    .document;

/// Expects [id] and [outline] for the one heading of [source], from a parse,
/// from streams of it, and from an edit that takes out a heading before it.
void _expectHeading(
  String source,
  String id,
  String outline, {
  MarkdownOptions options = _github,
}) {
  const String before = '# z\n\n';
  final MarkdownDocument longer = _engine.parse(
    '$before$source',
    options: options,
  );
  // An edit makes an outline when the document it starts from has one.
  expect(longer.outline, hasLength(2), reason: 'a heading before $source');
  for (final (String how, MarkdownDocument document)
      in <(String, MarkdownDocument)>[
        ('full parse', _engine.parse(source, options: options)),
        for (final int size in <int>[1, 3, 7])
          ('stream of $size', _stream(source, size, options: options)),
        ('edit', _edit(longer, 0, before.length, '', options: options)),
      ]) {
    expect(_ids(document), <String>[id], reason: '$how of $source');
    expect(document.outline.single.text, outline, reason: '$how of $source');
  }
}

/// Expects [ids] from a parse of [source], from streams of it, and from
/// edits that insert and take out a character at each place in it.
void _expectIds(
  String source,
  List<String> ids, {
  MarkdownOptions options = _github,
}) {
  final MarkdownDocument full = _engine.parse(source, options: options);
  expect(_ids(full), ids, reason: 'full parse');
  for (final int size in <int>[1, 3, 7]) {
    expect(
      _ids(_stream(source, size, options: options)),
      ids,
      reason: 'stream of $size',
    );
  }
  for (int at = 0; at <= source.length; at++) {
    final MarkdownDocument longer = _edit(full, at, at, 'x', options: options);
    expect(
      _ids(longer),
      _ids(_engine.parse(longer.source, options: options)),
      reason: 'a character inserted at $at',
    );
    expect(
      _ids(_edit(longer, at, at + 1, '', options: options)),
      ids,
      reason: 'the character at $at taken out',
    );
  }
}

void main() {
  // Mutations: walk a raw summary's blocks for the outline; give an HTML
  // heading in a summary an id.
  test('[difference: summary-heading] a heading in a raw summary is not in '
      'the outline, and only a Markdown one has an id', () {
    MarkdownDocument parse(String summary) => const MarkdownEngine().parse(
      '<details>\n<summary>$summary</summary>\n\nBody\n\n</details>\n\n'
      '## Setup\n',
      options: const MarkdownOptions.github(),
    );
    List<String> slugs(MarkdownDocument document) => <String>[
      for (final MarkdownOutlineItem item in document.outline) item.slug,
    ];

    final MarkdownDocument html = parse('<h2>Setup</h2>');
    expect(slugs(html), <String>['setup']);
    expect(html.toHtml(), contains('<summary><h2>Setup</h2></summary>'));

    final MarkdownDocument markdown = parse('\n\n## Setup\n\n');
    expect(slugs(markdown), <String>['setup-1']);
    expect(
      markdown.toHtml(),
      contains('<summary>\n<h2 id="user-content-setup">Setup</h2>'),
    );
  });

  group('the ids github.com gives:', () {
    for (final HeadingIdRow row in headingIdRows) {
      test(row.name, () => _expectIds(row.source, row.ids));
    }

    test('smart, with smart punctuation drawn', () {
      final HeadingIdRow row = headingIdRows.singleWhere(
        (HeadingIdRow row) => row.name == 'smart',
      );
      _expectIds(
        row.source,
        row.ids,
        options: _github.copyWith(smartPunctuation: true),
      );
    });
  });

  test('the text of a block a tag in it splits is read once, in order', () {
    _expectIds('<h2>\n\n- [x] q4\n\n  <b>more</b>\n\n</h2>\n', <String>[
      'x-q4more',
    ]);
    _expectIds('<h2><b>\n\n:rocket: q1\n\n</b></h2>\n', <String>['rocket-q1']);
    _expectIds('# :rocket: <table><tr><td>x</td></tr></table>\n', <String>[
      'rocket-x',
    ]);
  });

  test('an edit of the text a raw heading holds moves the ids after it', () {
    const String before = '<h2>\n\nold title\n\n</h2>\n\n# new title\n';
    final MarkdownDocument full = _engine.parse(before, options: _github);
    expect(_ids(full), <String>['old-title', 'new-title']);
    final int at = before.indexOf('old');
    expect(_ids(_edit(full, at, at + 3, 'new')), <String>[
      'new-title',
      'new-title-1',
    ]);
  });

  test('a heading put before a raw heading takes its id', () {
    final MarkdownDocument full = _engine.parse(
      '<h2>\n\nMy Title\n\n</h2>\n',
      options: _github,
    );
    expect(_ids(_edit(full, 0, 0, '# My Title\n\n')), <String>[
      'my-title',
      'my-title-1',
    ]);
  });

  test('under the engine style the drawn text makes the id', () {
    const String text = ':rocket: ![alt](a.png) q1';
    final List<String> drawn = _ids(
      _engine.parse('## $text\n', options: _engineStyle),
    );
    expect(drawn, <String>['-alt-q1']);
    _expectIds('<h2>\n\n$text\n\n</h2>\n', drawn, options: _engineStyle);
    _expectIds('<h2>\n\n- [x] q4\n\n</h2>\n', <String>[
      'q4',
    ], options: _engineStyle);
  });

  test('the outline shows the whole text of a raw heading, and the node '
      'keeps the text of its own inlines', () {
    for (final (String source, String text) in <(String, String)>[
      ('<h1 align="center">\n\nMy Title\n\n</h1>\n', 'My Title'),
      ('<h2>\n\nqa\n\nqb\n\n</h2>\n', 'qa qb'),
      ('<h2 id="own">\n\n:rocket: ![alt](a.png)\n\n</h2>\n', '🚀 alt'),
    ]) {
      for (final MarkdownDocument document in <MarkdownDocument>[
        _engine.parse(source, options: _github),
        _stream(source, 1),
        _stream(source, 3),
      ]) {
        expect(document.outline.single.text, text, reason: source);
        expect(_headings(document).single.text, '', reason: source);
      }
    }
  });

  test('each kind of inline in a raw heading gives the id its text', () {
    final MarkdownOptions options = _github.copyWith(
      abbreviations: true,
      highlight: true,
      subscript: true,
      superscript: true,
    );
    for (final (String inline, String id, String outline)
        in <(String, String, String)>[
          ('*:tada:*', 'tada', '🎉'),
          ('**:tada:**', 'tada', '🎉'),
          ('~~:tada:~~', 'tada', '🎉'),
          ('==:tada:==', 'tada', '🎉'),
          ('H ~:tada:~', 'h-tada', 'H 🎉'),
          ('x ^:tada:^', 'x-tada', 'x 🎉'),
          ('[:tada:](u)', 'tada', '🎉'),
          ('<kbd>:tada:</kbd>', 'tada', '🎉'),
          ('<a name="n">:tada:</a>', 'tada', '🎉'),
          ('HTML', 'html', 'HTML'),
          ('`:tada:`', 'tada', ':tada:'),
          (r'$x$', 'x', 'x'),
          ('a  \nb', 'ab', 'a b'),
          ('a <img alt="pic" src="b.png"> b', 'a--b', 'a pic b'),
          (
            'a <picture><source srcset="a.png"><img alt="pic" src="b.png">'
                '</picture> b',
            'a--b',
            'a pic b',
          ),
        ]) {
      _expectHeading(
        '<h2>\n\n$inline\n\n</h2>\n\n*[HTML]: Markup\n',
        id,
        outline,
        options: options,
      );
    }
  });

  test('each kind of block in a raw heading gives the id its text, and the '
      'outline a space at each end of it', () {
    for (final (String source, String id, String outline)
        in <(String, String, String)>[
          ('a\n\n---\n\nb', 'ab', 'a b'),
          ('```\na\nb\n```\n\nc', 'abc', 'a b c'),
          ('a\n\n\$\$\nx+y\n\$\$\n\nb', 'axyb', 'a x+y b'),
          ('- a\n- **b**c\n\nd', 'abcd', 'a bc d'),
          ('> a\n\nb', 'ab', 'a b'),
          ('> [!NOTE]\n> a', 'notea', '[!NOTE] a'),
          (
            '| a | b |\n|---|---|\n| :rocket: | c |\n\nd',
            'abrocketcd',
            'a b 🚀 c d',
          ),
          // The end tag closes no element of the row.
          (
            '| a | b |\n|---|---|\n| :rocket: | < b>c</b> |\n\nd',
            'abrocket-bcd',
            'a b 🚀 < b>c d',
          ),
          // A block with a raw tag in it stands in the tree node by node.
          (r'a <b>$x$</b> ![q](u) <i>:rocket:</i>', 'a-x--rocket', 'a x q 🚀'),
          ('a <b>b</b>\n\nc <i>d</i>', 'a-bc-d', 'a b c d'),
          ('- a **b** <i>c</i>**d**\n- e', 'a-b-cde', 'a b cd e'),
          ('> a <b>b</b>\n\nc', 'a-bc', 'a b c'),
          // An end tag that closes nothing leaves one text of two.
          ('a</i>:tada:</i>:tada: b', 'atadatada-b', 'a:tada::tada: b'),
          ('a<br>b<div>c</div>d', 'abcd', 'a b c d'),
          // The tag set drops the figure, and the paragraph ends before it.
          ('a<figure>b</figure>', 'ab', 'a b'),
          ('a<svg><text>b</text></svg>c', 'abc', 'abc'),
          (
            'a<table><tr><th>b</th><th>c</th></tr><tr><td>d</td><td>e</td></tr>'
                '</table>',
            'abcde',
            'a b c d e',
          ),
          (
            '<dl><dt>a</dt><dt>b</dt><dd>c</dd><dd>d</dd></dl><details>'
                '<summary>e</summary>f</details>',
            'abcdef',
            'a b c d e f',
          ),
        ]) {
      _expectHeading('<h2>\n\n$source\n\n</h2>\n', id, outline);
    }
  });

  test('a caption the tag set keeps is a line of its own in the outline', () {
    for (final (String source, String id, String outline)
        in <(String, String, String)>[
          ('<figure>a<figcaption>b</figcaption>c</figure>', 'abc', 'a b c'),
          (
            '<table><caption>a</caption><caption>b</caption><tr><td>c</td></tr>'
                '</table>',
            'abc',
            'a b c',
          ),
        ]) {
      _expectHeading(
        '<h2>$source</h2>\n',
        id,
        outline,
        options: _github.copyWith(htmlTagSet: MarkdownHtmlTagSet.engine),
      );
    }
  });

  test('a heading in a block a raw heading holds gives it its text', () {
    for (final int size in <int>[0, 1, 7]) {
      const String source = '<h2>\n\na\n\n> # b\n\nc\n\n</h2>\n';
      final MarkdownDocument document = size == 0
          ? _engine.parse(source, options: _github)
          : _stream(source, size);
      expect(_ids(document), <String>['abc']);
      expect(document.outline.first.text, 'a b c');
    }
  });

  test('a duplicate after a nested heading keeps its number', () {
    _expectIds(
      '<h2>\n<div>\n\n# qd\n\n</div>\n</h2>\n\n# qd\n\n[^a]\n\n[^a]: # qd\n',
      <String>['qd', 'qd-1', 'qd-2'],
    );
    _expectIds(
      '<h2>\n<div>\n\nqe\n\n# qf\n\n</div>\n</h2>\n\n# qf\n\n[^a]\n\n'
      '[^a]: # qf\n',
      <String>['qeqf', 'qf', 'qf-1'],
    );
    _expectIds(
      '<h2>qc<div><h1>qd</h1></div></h2>\n\n# qd\n\n[^a]\n\n[^a]: # qd\n',
      <String>['qcqd', 'qd', 'qd-1'],
    );
    _expectIds('<h2>\n\nTerm\n: # qd\n\n</h2>\n\n# qd\n', <String>[
      'termqd',
      'qd',
    ], options: _github.copyWith(definitionLists: true));
    _expectIds('<h2><div><h1>qb</h1></div></h2>\n\n# qb\n', <String>[
      'qb',
      'qb-1',
    ], options: _engineStyle);
  });

  test('an edit that turns an inner heading into an outer one and back '
      'updates the ids', () {
    for (final String tail in <String>['', '\n[^a]\n\n[^a]: # qf\n']) {
      final List<String> nestedIds = tail.isEmpty
          ? <String>['qeqf', 'qf']
          : <String>['qeqf', 'qf', 'qf-1'];
      final List<String> outerIds = tail.isEmpty
          ? <String>['qf', 'qf-1']
          : <String>['qf', 'qf-1', 'qf-2'];
      final String nested =
          '<h2>\n<div>\n\nqe\n\n# qf\n\n</div>\n</h2>\n\n# qf\n$tail';
      final MarkdownDocument start = _engine.parse(nested, options: _github);
      expect(_ids(start), nestedIds, reason: tail);

      final MarkdownDocument unwrapped = _edit(start, 0, 5, '');
      expect(_ids(unwrapped), outerIds, reason: tail);
      expect(
        <String>[
          for (final MarkdownOutlineItem item in unwrapped.outline) item.slug,
        ],
        outerIds,
        reason: tail,
      );

      final MarkdownDocument rewrapped = _edit(unwrapped, 0, 0, '<h2>\n');
      expect(_ids(rewrapped), nestedIds, reason: tail);
      expect(
        <String>[
          for (final MarkdownOutlineItem item in rewrapped.outline) item.slug,
        ],
        <String>['qeqf', '', ...nestedIds.skip(1)],
        reason: tail,
      );
    }

    const String rawNested = '<h2>qc<div><h1>qd</h1></div></h2>\n\n# qd\n';
    final MarkdownDocument rawStart = _engine.parse(
      rawNested,
      options: _github,
    );
    expect(_ids(rawStart), <String>['qcqd', 'qd']);
    final MarkdownDocument rawOuter = _edit(rawStart, 0, 6, '');
    expect(_ids(rawOuter), <String>['qd', 'qd-1']);
    final MarkdownDocument rawBack = _edit(rawOuter, 0, 0, '<h2>qc');
    expect(_ids(rawBack), <String>['qcqd', 'qd']);
  });

  test('an author id on an inner heading stays', () {
    _expectIds('<h2>qc<div><h1 id="Own">qd</h1></div></h2>\n\n# qd\n', <String>[
      'qcqd',
      'own',
      'qd',
    ]);
    _expectIds(
      '<h2>\n\nqc\n\n<div>\n\n<h1 id="Own">qd</h1>\n\n</div>\n</h2>\n\n# qd\n',
      <String>['qcqd', 'own', 'qd'],
    );
    _expectIds('<h2>qc<div><h1 id="Own">qd</h1></div></h2>\n\n# qd\n', <String>[
      'qcqd',
      'Own',
      'qd',
    ], options: _engineStyle);

    final MarkdownOptions explicit = _github.copyWith(explicitHeadingIds: true);
    _expectIds(
      '<h2>\n<div>\n\nqe\n\n# qf {#own}\n\n</div>\n</h2>\n\n# qf\n',
      <String>['qeqf', 'own', 'qf'],
      options: explicit,
    );
    _expectIds(
      '<h2>\n<div>\n\nqe\n\n# qf <b>x</b> {#own}\n\n</div>\n</h2>\n\n# qf\n',
      <String>['qeqf-x', 'own', 'qf'],
      options: explicit,
    );
  });

  // Captured from GitHub's file view. Mutation: write no generated id on a
  // heading inside `<td>`, `<th>` or `<caption>`.
  test('a heading in a raw table takes its id and a duplicate number', () {
    for (final (String source, List<String> ids) in <(String, List<String>)>[
      (
        '<table><tr><td>\n\n# x <b>y</b>\n\n# x\n\n</td></tr></table>\n',
        <String>['x-y', 'x'],
      ),
      (
        '<table><tr><td><h2>p q</h2></td></tr></table>\n\n# p q\n',
        <String>['p-q', 'p-q-1'],
      ),
      (
        '<table><tr><td>\n\n<h2>r</h2>\n\n## s <i>t</i>\n\n'
            '</td></tr></table>\n',
        <String>['r', 's-t'],
      ),
      (
        '<table><tr><th><h3>th x</h3></th><td>\n\n# md\n\n'
            '</td></tr></table>\n\n# md\n',
        <String>['th-x', 'md', 'md-1'],
      ),
      (
        '<table><tr><td><table><tr><td><h2>in</h2></td></tr></table>'
            '</td></tr></table>\n\n# in\n',
        <String>['in', 'in-1'],
      ),
    ]) {
      _expectIds(source, ids);
    }
  });

  // The first row is captured from GitHub's file view. Mutation: write the
  // cell's tree without the headings its blocks hold.
  test('a heading in a pipe table cell takes its id', () {
    _expectIds(
      '| <h2>x y</h2> | b |\n|---|---|\n| <h3>c</h3> | d |\n\n# x y\n',
      <String>['x-y', 'c', 'x-y-1'],
    );
    _expectIds(
      '# c\n\n| a |\n|---|\n| <div><h3>c</h3></div><h4>c</h4> |\n\n# c\n',
      <String>['c', 'c-1', 'c-2', 'c-3'],
    );
    _expectIds('| a |\n|---|\n| <h3 id="Own">c</h3> |\n\n# c\n', <String>[
      'own',
      'c',
    ]);
  });

  // Mutation: write the definition list the run recorded, with the ids it had
  // when the run was read.
  test('an edit before a run renumbers a heading in its definition list', () {
    final MarkdownOptions options = _github.copyWith(definitionLists: true);
    for (final (String open, String close) in <(String, String)>[
      ('<div>', '</div>'),
      ('<em>', '</em>'),
    ]) {
      final MarkdownDocument start = _engine.parse(
        '$open\n\nTerm\n: # qd\n\n  > # qd\n\n$close\n\n# qd\n',
        options: options,
      );
      expect(_ids(start), <String>['qd', 'qd-1', 'qd-2'], reason: open);
      final MarkdownDocument longer = _edit(
        start,
        0,
        0,
        '# qd\n\n',
        options: options,
      );
      expect(_ids(longer), <String>[
        'qd',
        'qd-1',
        'qd-2',
        'qd-3',
      ], reason: open);
      expect(_ids(_edit(longer, 0, 6, '', options: options)), <String>[
        'qd',
        'qd-1',
        'qd-2',
      ], reason: open);
    }
  });

  test('a heading in a kept caption takes its id', () {
    _expectIds(
      '<table><caption><h2>cap</h2></caption><tr><td>a</td></tr></table>\n\n'
      '# cap\n',
      <String>['cap', 'cap-1'],
      options: _github.copyWith(htmlTagSet: MarkdownHtmlTagSet.engine),
    );
  });

  // Mutation: leave the explicit id out of a heading whose raw tags are written
  // from the element tree.
  test('an explicit id is written on a heading with raw tags', () {
    final MarkdownOptions explicit = _github.copyWith(explicitHeadingIds: true);
    _expectIds(
      '<table><tr><td>\n\n# x <b>y</b> {#own}\n\n</td></tr></table>\n',
      <String>['own'],
      options: explicit,
    );
    final MarkdownDocument document = _engine.parse(
      '<div>\n\n# x <b>y</b> {#own}\n\n# z\n\n</div>\n',
      options: explicit,
    );
    for (final (MarkdownHtmlHeadingIds mode, String tags)
        in <(MarkdownHtmlHeadingIds, String)>[
          (
            MarkdownHtmlHeadingIds.all,
            '<h1 id="user-content-own"> <h1 id="user-content-z">',
          ),
          (MarkdownHtmlHeadingIds.explicit, '<h1 id="user-content-own"> <h1>'),
          (MarkdownHtmlHeadingIds.none, '<h1> <h1>'),
        ]) {
      final String html = document.toHtml(
        render: MarkdownHtmlRenderOptions(headingIds: mode),
      );
      expect(
        RegExp('<h1[^>]*>').allMatches(html).map((Match m) => m[0]).join(' '),
        tags,
        reason: '$mode',
      );
    }
  });

  test('a heading beside a block or in an item keeps an id of its own', () {
    _expectIds('- t <b>a\n- p <h3>x</h3> y\n', <String>['x']);
    _expectIds('<em>\n\n# H <div>x</div> y\n\n</em>\n', <String>['h-x-y']);
    _expectIds('<em>\n\n# H <h3>x</h3> y\n\n</em>\n', <String>['h-', 'x']);
    _expectIds('<h2>\n\n- # a\n\n</h2>\n\n# a\n', <String>['a', 'a-1']);
  });

  test('the outline keeps the inner heading with an empty slug', () {
    List<(int, String, String)> outlineOf(MarkdownDocument document) =>
        <(int, String, String)>[
          for (final MarkdownOutlineItem item in document.outline)
            (item.level, item.text, item.slug),
        ];

    for (final (String source, List<(int, String, String)> expected)
        in <(String, List<(int, String, String)>)>[
          (
            '<h2>\n<div>\n\n# qd\n\n</div>\n</h2>\n',
            <(int, String, String)>[(2, 'qd', 'qd'), (1, 'qd', '')],
          ),
          (
            '<h2>qc<div><h1>qd</h1></div></h2>\n',
            <(int, String, String)>[(2, 'qc qd', 'qcqd'), (1, 'qd', '')],
          ),
          (
            '<h2>\n<div>\n\nqe\n\n# qf\n\n</div>\n</h2>\n',
            <(int, String, String)>[(2, 'qe qf', 'qeqf'), (1, 'qf', '')],
          ),
          (
            '<h2>\n\n# qi\n\n</h2>\n',
            <(int, String, String)>[(2, '', ''), (1, 'qi', 'qi')],
          ),
          (
            '<h2>qc<div><h1 id="Own">qd</h1></div></h2>\n',
            <(int, String, String)>[(2, 'qc qd', 'qcqd'), (1, 'qd', 'own')],
          ),
        ]) {
      const String lead = '# z\n\n';
      final MarkdownDocument withLead = _engine.parse(
        '$lead$source',
        options: _github,
      );
      expect(withLead.outline, isNotEmpty);
      for (final MarkdownDocument document in <MarkdownDocument>[
        _engine.parse(source, options: _github),
        _stream(source, 1),
        _stream(source, 7),
        _edit(withLead, 0, lead.length, ''),
      ]) {
        expect(outlineOf(document), expected, reason: source);
      }
    }

    expect(
      _slugs(
        _engine.parse(
          '<h2>\n<div>\n\n# qd\n\n</div>\n</h2>\n',
          options: _github,
        ),
      ),
      <(String?, String)>[('qd', ''), ('', 'qd')],
    );
    expect(
      _slugs(
        _engine.parse(
          '<h2>\n<div>\n\n# qd\n\n</div>\n</h2>\n',
          options: const MarkdownOptions.githubComment(),
        ),
      ),
      <(String?, String)>[(null, ''), (null, 'qd')],
    );
  });

  test('an alert drawn as one in a raw heading gives its title', () {
    _expectHeading(
      '<h2>\n\na\n\n> [!NOTE]\n> b\n\n</h2>\n',
      'anoteb',
      'a Note b',
      options: _github.copyWith(
        alertPlacement: MarkdownAlertPlacement.anyDepth,
      ),
    );
  });

  test('a definition list in a raw heading gives its terms and bodies', () {
    _expectHeading(
      '<h2>\n\nTerm :rocket:\n: one\n\n    - [x] two\n    - [ ] three\n\n'
          '    > four\n\nnext\n: five\n\n</h2>\n',
      'term-rocketonex-two--threefournextfive',
      'Term 🚀 one two three four next five',
      options: _github.copyWith(definitionLists: true),
    );
    _expectHeading(
      '<h2>\n\nTerm\n: a\n\n    > [!NOTE]\n    > b\n\n    \$\$x\$\$\n\n'
          '    c\n\n</h2>\n',
      'termanotebxc',
      'Term a Note b x c',
      options: _github.copyWith(
        definitionLists: true,
        alertPlacement: MarkdownAlertPlacement.anyDepth,
      ),
    );
    _expectHeading(
      '<h2>\n\nTerm\n: > [!NOTE]\n  > body\n\n</h2>\n',
      'termnotebody',
      'Term Note body',
      options: const MarkdownOptions(
        resolveHtml: true,
        definitionLists: true,
        headingSlugStyle: MarkdownSlugStyle.github,
      ),
    );
  });

  test('a tag past the depth bound ends a word of the outline as its element '
      'does', () {
    for (final (String source, String id, String outline)
        in <(String, String, String)>[
          ('a<div>b<div>c</div>d<b>e</b></div>f', 'abcdef', 'a b c de f'),
          ('a<div>b<div></div>c</div>d', 'abcd', 'a b c d'),
        ]) {
      _expectHeading(
        '<h2>$source</h2>\n',
        id,
        outline,
        options: _github.copyWith(
          budgets: const MarkdownBudgets(maxHtmlBlockDepth: 1),
        ),
      );
    }
    // The tree leaves out the tags past its own bound.
    for (final (String source, String id, String outline)
        in <(String, String, String)>[
          (
            '<div><div><div><div>a</div><div>b</div></div></div></div>',
            'ab',
            'a b',
          ),
          (
            '<i><i><i><i>a</i><b>b</b><div>c</div>d</i></i></i>',
            'abcd',
            'ab c d',
          ),
        ]) {
      _expectHeading(
        '<h2>$source</h2>\n',
        id,
        outline,
        options: _github.copyWith(
          budgets: const MarkdownBudgets(
            maxHtmlBlockDepth: 3,
            maxHtmlInlineDepth: 3,
          ),
        ),
      );
    }
  });

  test('under the engine style a raw image gives the id its description', () {
    for (final (String source, String id) in <(String, String)>[
      ('<h2><img alt="logo" src="b.png">\n\na\n\n</h2>\n', 'logoa'),
      ('<h2>\n\na <img alt="logo" src="b.png">\n\n</h2>\n', 'a-logo'),
    ]) {
      _expectIds(source, <String>[id], options: _engineStyle);
    }
  });

  test('an abbreviation beside a shortcode keeps the shortcode by name', () {
    _expectIds(
      '<h2>\n\nHTML :rocket: <b>x</b>\n\n</h2>\n\np\n\nq\n\n'
      '*[HTML]: Markup\n',
      <String>['html-rocket-x'],
      options: _github.copyWith(abbreviations: true),
    );
    _expectIds(
      '<h2>\n\n:rocket: HTML "x"\n\n</h2>\n\n*[HTML]: Markup\n',
      <String>['rocket-html-x'],
      options: _github.copyWith(abbreviations: true, smartPunctuation: true),
    );
  });

  test('text a stray end tag cuts gives the id each of its parts as typed', () {
    for (final (String text, String id) in <(String, String)>[
      ('<i>b</b>:tada:</b>:tada:\n\nx</i>', 'btadatadax'),
      ('<i>🎉b</b>:tada:\n\nx</i>', 'btadax'),
      (':tada:</b>:tada: `c`', 'tadatada-c'),
      ('`c` :tada:</b>:tada: `d`', 'c-tadatada-d'),
      ('a :tada:</b>:tada:', 'a-tadatada'),
    ]) {
      _expectIds('<h2>\n\n$text\n\n</h2>\n', <String>[id]);
    }
    _expectHeading(
      '<h2>\n\nTerm <i>:tada:</b>:tada:</i>\n'
          ': Def <i>:tada:</b>:tada:</i> "q"\n\n</h2>\n',
      'term-tadatadadef-tadatada-q',
      'Term 🎉🎉 Def 🎉🎉 “q”',
      options: _github.copyWith(definitionLists: true, smartPunctuation: true),
    );
  });

  test('smart punctuation alone gives the id the text as typed', () {
    _expectIds('<h2>\n\na "q" -- b\n\n</h2>\n', <String>[
      'a-q----b',
    ], options: _github.copyWith(emoji: false, smartPunctuation: true));
  });

  test('a link made of a bare address after a shortcode gives the id its '
      'text once', () {
    _expectIds('<h2>\n\n:tada: a\n\nb www.example.com c\n\n</h2>\n', <String>[
      'tada-ab-wwwexamplecom-c',
    ]);
    _expectIds('<h2><div>\n\nwww.example.com :tada:\n\n', <String>[
      'wwwexamplecom-tada',
    ]);
  });

  test('a Markdown heading raw HTML splits takes the id and outline text of '
      'all its parts', () {
    for (final (String open, String close) in <(String, String)>[
      ('', ''),
      ('<div>\n\n', '\n</div>\n'),
    ]) {
      _expectHeading(
        '$open# a :tada: <div>b</div> c\n$close',
        'a-tada-b-c',
        'a 🎉 b c',
      );
      _expectHeading(
        '$open# a :tada: <div>b</div> c\n$close',
        'a--b-c',
        'a 🎉 b c',
        options: _engineStyle,
      );
    }
  });

  test('a heading raw HTML splits keeps the id its text sets, and has none '
      'where slugs are off', () {
    final MarkdownOptions explicit = _github.copyWith(explicitHeadingIds: true);
    for (final String close in <String>['', '\n</div>\n']) {
      final String open = close.isEmpty ? '' : '<div>\n\n';
      final String source = '$open# a <div>b</div> c {#own}\n$close';
      _expectHeading(source, 'own', 'a b c', options: explicit);
      final HeadingNode heading = _headings(
        _engine.parse(source, options: explicit),
      ).single;
      expect(headingSlugTextOf(heading), isNull);
      expect(heading.explicitId, 'own');
      expect(heading.text.trimRight(), 'a');
      final MarkdownDocument off = _engine.parse(
        '$open# a <div>b</div> c\n$close',
        options: _github.copyWith(headingSlugs: false),
      );
      expect(_ids(off), isEmpty);
      expect(headingSlugTextOf(_headings(off).single), isNull);
    }
  });

  test('a Markdown heading raw HTML splits in a raw block keeps its own kind '
      'and block id', () {
    const String source = '<div>\n\na <div>b</div> c\n---\n\n</div>\n';
    _expectHeading(source, 'a-b-c', 'a b c');
    for (final (String text, bool setext) in <(String, bool)>[
      (source, true),
      ('<div>\n\n## a <div>b</div> c\n\n</div>\n', false),
    ]) {
      final HeadingNode heading = _headings(
        _engine.parse(text, options: _github),
      ).single;
      expect(heading.isSetext, setext);
      expect(
        heading.blockId,
        _headings(
          _engine.parse(text.replaceAll('<div>b</div>', 'b'), options: _github),
        ).single.blockId,
      );
    }
  });

  test('a heading keeps an outline text of its own where it differs from the '
      'heading text, and it tells two headings apart', () {
    HeadingNode heading(String source) =>
        _headings(_engine.parse(source, options: _github)).single;

    expect(headingOutlineTextOf(heading('<h2>a<div></div></h2>\n')), isNull);
    final HeadingNode b = heading('<h2 id="x">a<div>b</div></h2>\n');
    final HeadingNode c = heading('<h2 id="x">a<div>c</div></h2>\n');
    expect(headingOutlineTextOf(b), 'a b');
    expect(b.text, c.text);
    expect(b.slug, c.slug);
    expect(b, isNot(c));
    expect(b.contentHash, isNot(c.contentHash));
    expect(debugBlockStructuralContentEquals(b, c), isFalse);
    expect(headingSlugTextOf(heading('<h2>a</h2>\n')), isNull);
    expect(b, heading('<h2 id="x">a<div>b</div></h2>\n'));
  });

  test('white space in an outline text is one space', () {
    _expectHeading(
      '<h2>a&#9;<div>b&#13;c&#12;d</div></h2>\n',
      'abcd',
      'a b c d',
    );
  });

  test('a long open raw heading reads the text of a child that grows', () {
    final String source =
        '<h2>\n\n'
        '${<String>[for (int i = 0; i < 80; i++) 'p$i\n\n'].join()}';
    final String text = <String>[for (int i = 0; i < 80; i++) 'p$i'].join(' ');
    final StreamingMarkdownController controller = StreamingMarkdownController(
      engine: _engine,
      options: _github,
    );
    for (int i = 0; i < source.length; i++) {
      controller.append(source[i]);
      // Reading the document converts what has come so far.
      controller.document;
    }
    for (final MarkdownDocument document in <MarkdownDocument>[
      controller.finish(),
      _engine.parse(source, options: _github),
    ]) {
      expect(_ids(document), <String>[text.replaceAll(' ', '')]);
      expect(document.outline.single.text, text);
    }
  });

  test('text is recorded for ids only where a raw heading can read it', () {
    const String source =
        '<h2>\n\n:rocket: "q1"\n\n</h2>\n\n# :tada: "x"\n\n'
        '*[q1]: Q\n';
    bool records(MarkdownOptions options) {
      debugResetTypedInlineTexts();
      _engine.parse(source, options: options);
      return debugAnyTypedInlineTextWritten;
    }

    expect(records(_github), isTrue);
    expect(records(const MarkdownOptions()), isFalse);
    expect(
      records(
        const MarkdownOptions(
          emoji: true,
          smartPunctuation: true,
          headingSlugStyle: MarkdownSlugStyle.github,
        ),
      ),
      isFalse,
    );
    expect(records(_engineStyle), isFalse);
    expect(
      records(_github.copyWith(emoji: false, abbreviations: true)),
      isFalse,
    );
    expect(records(_github.copyWith(headingSlugs: false)), isFalse);
  });

  test('an open raw heading that grows does not read its settled children '
      'again', () {
    const int first = 200;
    const int blocks = 400;
    String block(int i) => i.isEven ? 'p$i\n\n' : '- [ ] :rocket: $i\n\n';
    // The sanitizer drops the class, so the element converted is a copy of
    // the one the stream resumes.
    for (final String tag in <String>['<h2>', '<h2 class="c">']) {
      final StringBuffer source = StringBuffer('$tag\n\n');
      for (int i = 0; i < first; i++) {
        source.write(block(i));
      }
      final StreamingMarkdownController controller =
          StreamingMarkdownController(engine: _engine, options: _github);
      controller.append(source.toString());
      final (_, int walked) = countHeadingElementTextChildWalks(() {
        for (int i = first; i < first + blocks; i++) {
          source.write(block(i));
          controller.append(block(i));
        }
      });
      // A chunk of 64 children is read again until it is full; reading
      // every child at each append would take over 160000 reads.
      expect(walked, inInclusiveRange(blocks, blocks * 64), reason: tag);
      const String end = '</h2>\n\nafter\n';
      source.write(end);
      controller.append(end);
      final MarkdownDocument streamed = controller.finish();
      final MarkdownDocument full = _engine.parse(
        source.toString(),
        options: _github,
      );
      expect(_ids(streamed), _ids(full), reason: tag);
      expect(streamed.outline.single.text, full.outline.single.text);
      expect(streamed.outline.single.text, startsWith('p0 🚀 1 p2 '));
      expect(streamed.outline.single.text, endsWith(' p598 🚀 599'));
    }
  });

  test('a long open heading of inlines gains an outline text of its own with '
      'its first block', () {
    final String inlines = <String>[
      for (int i = 0; i < 100; i++) '<i>\n$i\n</i>\n\n',
    ].join();
    for (final String end in <String>['', 'z\n\n', 'z\n\n</h2>\n']) {
      final String source = '<h2>\n\n${inlines}y\n\n$end';
      final MarkdownDocument full = _engine.parse(source, options: _github);
      for (final int size in <int>[1, 7]) {
        final MarkdownDocument streamed = _stream(source, size);
        expect(_ids(streamed), _ids(full), reason: '$end in $size');
        expect(
          streamed.outline.single.text,
          full.outline.single.text,
          reason: '$end in $size',
        );
      }
      expect(full.outline.single.text, startsWith('0 1 2 '));
      expect(full.outline.single.text, contains(' 98 99 y'));
    }
  });

  test('under the engine style a raw heading keeps no text beside its own for '
      'the white space at its ends', () {
    final MarkdownDocument document = _engine.parse(
      '<h2>\na\n</h2>\n\n<h2>\n\nb\n\n</h2>\n',
      options: _engineStyle,
    );
    expect(_ids(document), <String>['a', 'b']);
    expect(_headings(document).map(headingSlugTextOf), <String?>[null, 'b']);
  });

  test('a split heading with no text of its own has one slug in a parse and '
      'in a stream', () {
    for (final MarkdownOptions options in <MarkdownOptions>[
      _github,
      const MarkdownOptions(resolveHtml: true),
    ]) {
      for (final String source in <String>[
        '<span>\n\n# H one<p>x</p>\n\n',
        '<dt></table>\n\n# H one<p>x</p>\n\n',
        '<span id="s">\n\n<b><hr>\nH one\n---\n\n',
      ]) {
        final MarkdownDocument full = _engine.parse(source, options: options);
        final List<(String?, String)> expected = _slugs(full);
        expect(expected, isNotEmpty, reason: source);
        for (final int size in <int>[1, 3, 7]) {
          final MarkdownDocument streamed = _stream(
            source,
            size,
            options: options,
          );
          expect(_slugs(streamed), expected, reason: '$source in $size');
          expect(
            <int>[
              for (final MarkdownBlockNode b in streamed.blocks) b.contentHash,
            ],
            <int>[for (final MarkdownBlockNode b in full.blocks) b.contentHash],
            reason: '$source in $size',
          );
        }
      }
    }
  });

  group('an edit before a raw heading', () {
    void expectEdit(String before, String from, String to) {
      final MarkdownDocument previous = _engine.parse(before, options: _github);
      final int at = before.indexOf(from);
      final MarkdownDocument edited = _edit(previous, at, at + from.length, to);
      // Reconciled before either is drawn: drawing settles the ids.
      final MarkdownDocument reconciled = reconcileBlockIds(previous, edited);
      final String fresh = _engine
          .parse(edited.source, options: _github)
          .toHtml();
      expect(reconciled.toHtml(), fresh);
      expect(edited.toHtml(), fresh);
    }

    // Mutation: drop the check of `_headingsStable` from `_resolveTable`.
    for (final String quote in <String>['', '> ']) {
      test('renumbers a heading in a cell of a '
          '${quote.isEmpty ? '' : 'quoted '}Markdown table', () {
        expectEdit(
          '# a\n\np[^a]\n\n$quote| <h2>x</h2> |\n$quote|---|\n\n[^a]: note\n',
          '# a',
          '# x',
        );
      });
    }

    // Mutation: drop the fostered repair from the fold's `_mapRun`.
    for (final String after in <String>['# a\n', '<div>\n\n# a\n\n</div>\n']) {
      test('numbers headings as drawn once an unclosed table moves '
          '${after.startsWith('#') ? 'one' : 'one in a container'}', () {
        expectEdit(
          '<table><tr><td>\n\n# a\n\n</td></tr></table>\n\n$after',
          '/table',
          '/tbble',
        );
      });
    }

    // Mutation: ask only for `options.headingSlugs` in
    // `rebindCarriedHtmlFragmentHeadings`.
    test('leaves a heading inside another one without an id', () {
      expectEdit(
        '<h2 id="top"><div><h1>qd</h1></div></h2>\n\np\n\n# qd\n\n[^a]: note\n',
        '\np\n',
        '\nq\n',
      );
    });
  });
}

List<(String?, String)> _slugs(MarkdownDocument document) =>
    <(String?, String)>[
      for (final HeadingNode h in _headings(document)) (h.slug, h.text),
    ];

/// The headings of [document], in document order, those an HTML block
/// resolves to among them.
List<HeadingNode> _headings(MarkdownDocument document) {
  final List<HeadingNode> found = <HeadingNode>[];
  void walk(List<MarkdownBlockNode> blocks) {
    for (final MarkdownBlockNode block in blocks) {
      switch (block) {
        case HeadingNode():
          found.add(block);
        case HtmlBlockNode():
          walk(block.resolvedBlocks);
        case AlignedBlockNode():
          walk(block.children);
        case BlockQuoteNode():
          walk(block.children);
        case ListNode():
          for (final ListItemNode item in block.items) {
            walk(item.children);
          }
        case DefinitionListNode():
          for (final DefinitionGroup group in block.groups) {
            group.definitions.forEach(walk);
          }
        default:
          break;
      }
    }
  }

  walk(document.blocks);
  return found;
}
