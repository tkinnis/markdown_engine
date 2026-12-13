// A definition body of one line that opens a paragraph is built as the
// paragraph a parse of the body makes, without that parse. Every input here
// parses twice, once as it does and once with every definition body parsed
// in full, and the two documents hold the same blocks, ids, spans, HTML,
// rendered text and lines.
//
// Mutation: admitting a body that starts with `- ` (or any other block
// opener) to the one-line path turns the opener rows red, both on the count
// of one-line bodies and on the document they parse to. Counting one block
// more or fewer before a body that parses in full turns the budget rows red.
import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/block_parser.dart'
    show debugParseDefinitionBodiesInFull;
import 'package:markdown_engine/src/document.dart' show hasDocumentHitBudget;
import 'package:test/test.dart';

const MarkdownEngine _engine = MarkdownEngine();

/// The block ids of the path of blocks at [line] of [doc].
List<String> _pathIds(MarkdownDocument doc, int line) => <String>[
  for (final MarkdownBlockNode block in doc.blockPathAtLine(line))
    block.blockId,
];

/// Every block of [blocks] and of the blocks inside them, in pre-order.
List<MarkdownBlockNode> _allBlocks(List<MarkdownBlockNode> blocks) {
  final List<MarkdownBlockNode> out = <MarkdownBlockNode>[];
  void walk(MarkdownBlockNode block) {
    out.add(block);
    switch (block) {
      case DefinitionListNode(:final List<DefinitionGroup> groups):
        for (final DefinitionGroup group in groups) {
          for (final List<MarkdownBlockNode> definition in group.definitions) {
            definition.forEach(walk);
          }
        }
      case BlockQuoteNode(:final List<MarkdownBlockNode> children):
        children.forEach(walk);
      case ListNode(:final List<ListItemNode> items):
        for (final ListItemNode item in items) {
          item.children.forEach(walk);
        }
      default:
        break;
    }
  }

  blocks.forEach(walk);
  return out;
}

/// Parses [source] as it parses and with every definition body parsed in
/// full, expects the two to agree on everything a reader of the document
/// sees, and expects [oneLineBodies] bodies to take the one-line path.
void _expectSameAsFullParse(
  String source,
  MarkdownOptions options, {
  required int oneLineBodies,
}) {
  final MarkdownDocument doc = _engine.parse(source, options: options);
  final (MarkdownDocument full, int count) = debugParseDefinitionBodiesInFull(
    () => _engine.parse(source, options: options),
  );
  expect(count, oneLineBodies, reason: 'one-line bodies of $source');
  final String html = doc.toHtml();
  expect(html, full.toHtml(), reason: 'HTML of $source');
  expect(doc, full, reason: 'document of $source');
  expect(
    doc.toPlainText(style: MarkdownTextStyle.rendered),
    full.toPlainText(style: MarkdownTextStyle.rendered),
    reason: 'rendered text of $source',
  );
  final List<MarkdownBlockNode> blocks = _allBlocks(doc.blocks);
  final List<MarkdownBlockNode> fullBlocks = _allBlocks(full.blocks);
  expect(
    <String>[for (final MarkdownBlockNode b in blocks) b.blockId],
    <String>[for (final MarkdownBlockNode b in fullBlocks) b.blockId],
    reason: 'block ids of $source',
  );
  for (int i = 0; i < blocks.length; i++) {
    expect(blocks[i].span, fullBlocks[i].span, reason: 'span of $source');
    expect(
      doc.renderedTextOf(blocks[i]).text,
      full.renderedTextOf(fullBlocks[i]).text,
      reason: 'rendered text of block $i of $source',
    );
  }
  final int lines = '\n'.allMatches(source).length + 1;
  for (int line = 1; line <= lines; line++) {
    final List<String> ids = _pathIds(doc, line);
    expect(ids, _pathIds(full, line), reason: 'line $line of $source');
    expect(
      doc.lineOf(doc.blockPathAtLine(line)),
      full.lineOf(full.blockPathAtLine(line)),
      reason: 'line of the path at line $line of $source',
    );
  }
}

void main() {
  const List<(String, MarkdownOptions)> optionSets =
      <(String, MarkdownOptions)>[
        ('default', MarkdownOptions()),
        ('extended', MarkdownOptions.extended()),
      ];

  // Each body is the text after `: ` on the line below `Term`, and the
  // number of its definitions that take the one-line path.
  const List<(String, String, int)> bodies = <(String, String, int)>[
    ('one-line plain', 'Term\n: plain words with *emphasis*\n', 1),
    ('trailing spaces and tabs', 'Term\n: words \t \n\nAfter\n', 1),
    ('a letter outside ASCII', 'Term\n: \u00e9t\u00e9 \u2014 summer\n', 1),
    ('a no-break space', 'Term\n: \u00a0\u00a0\u00a0\u00a0x\n', 1),
    ('an exclamation', 'Term\n: !!! note\n', 1),
    ('a brace', 'Term\n: {#id .class}\n', 1),
    ('inline HTML after a word', 'Term\n: a <b>bold</b> word\n', 1),
    ('several one-line definitions', 'Term\n: one\n: two\n: three\n', 3),
    ('two groups', 'A\n: one\n\nB\n: two\n: three\n', 3),
    ('a dash item', 'Term\n: - item\n', 0),
    ('a star item', 'Term\n: * item\n', 0),
    ('a plus item', 'Term\n: + item\n', 0),
    ('an ordered item', 'Term\n: 1. item\n', 0),
    ('a quote', 'Term\n: > quoted\n', 0),
    ('an alert', 'Term\n: > [!NOTE]\n', 0),
    ('a heading', 'Term\n: # Heading\n', 0),
    ('a backtick fence', 'Term\n: ```\n', 0),
    ('a tilde fence', 'Term\n: ~~~\n', 0),
    ('an HTML block', 'Term\n: <div>\n', 0),
    ('a pipe', 'Term\n: | a | b |\n', 0),
    ('a thematic break', 'Term\n: ***\n', 0),
    (
      'display math',
      r'Term'
          '\n'
          r': $$x$$'
          '\n',
      0,
    ),
    (
      'bracket math',
      r'Term'
          '\n'
          r': \[x\]'
          '\n',
      0,
    ),
    ('an equals sign', 'Term\n: = x\n', 0),
    ('a colon', 'Term\n: : x\n', 0),
    ('an underscore', 'Term\n: ___\n', 0),
    ('a digit', 'Term\n: 2024 was a year\n', 0),
    ('four spaces', 'Term\n:        indented code\n', 0),
    ('tabs the marker takes', 'Term\n:\t\tnot code\n', 1),
    ('a tab', 'Term\n:   \tindented code\n', 0),
    ('a setext underline next', 'Term\n: Title\n    ===\n', 0),
    ('a lazy continuation', 'Term\n: first\nlazy\n', 0),
    ('an indented continuation', 'Term\n: first\n\n    second\n', 0),
    ('a footnote definition', 'Term\n: [^n]: note\n\nSee[^n].\n', 0),
    ('an abbreviation', 'Term\n: *[HTML]: Hyper Text\n\nHTML\n', 0),
    ('a link definition', 'Term\n: [x]: /url\n\nSee [x].\n', 0),
    ('an empty body', 'Term\n:\n', 0),
    ('a body of spaces', 'Term\n:    \n', 0),
    ('one-line beside an opener', 'Term\n: one\n: - two\n: three\n', 2),
  ];

  for (final (String optionsName, MarkdownOptions options) in optionSets) {
    group('$optionsName options', () {
      for (final (String name, String source, int oneLine) in bodies) {
        test('$name parses as it does in full', () {
          _expectSameAsFullParse(source, options, oneLineBodies: oneLine);
        });
      }
    });
  }

  test('a nested document of definitions parses as it does in full', () {
    const String source =
        '# Glossary\n'
        '\n'
        'Apple\n'
        ': A fruit[^1].\n'
        ': A company\n'
        '\n'
        '    with an indented second paragraph.\n'
        '\n'
        'Banana\n'
        ': - a list\n'
        ': yellow\n'
        '\n'
        '> Quoted\n'
        '> : not a definition\n'
        '\n'
        '[^1]: A footnote.\n';
    _expectSameAsFullParse(
      source,
      const MarkdownOptions.extended(),
      oneLineBodies: 2,
    );
  });

  test('a block budget refuses the same definitions on both paths', () {
    const String source = 'Term\n: one\n: two\n: three\n: four\n';
    for (int maxBlocks = 1; maxBlocks <= 5; maxBlocks++) {
      _expectSameAsFullParse(
        source,
        MarkdownOptions(budgets: MarkdownBudgets(maxBlocks: maxBlocks)),
        oneLineBodies: maxBlocks < 4 ? maxBlocks : 4,
      );
    }
  });

  // Bodies that open blocks parse in full, each counting the blocks the
  // document opened before it against the block budget, so the budget cuts
  // the definitions where the document total reaches it.
  test('a block budget counts every body against the document total', () {
    const String source =
        'Term\n: > one\n: - two\n: > three\n: four\n\nAfter\n';
    const List<(int, bool, String)> rows = <(int, bool, String)>[
      (
        1,
        true,
        '<dl>\n'
            '<dt>Term</dt>\n'
            '<dd>\n'
            '<blockquote>\n'
            '</blockquote>\n'
            '</dd>\n'
            '</dl>\n',
      ),
      (
        2,
        true,
        '<dl>\n'
            '<dt>Term</dt>\n'
            '<dd>\n'
            '<blockquote>\n'
            '</blockquote>\n'
            '</dd>\n'
            '</dl>\n'
            '<p>After</p>\n',
      ),
      (
        3,
        true,
        '<dl>\n'
            '<dt>Term</dt>\n'
            '<dd>\n'
            '<blockquote>\n'
            '</blockquote>\n'
            '</dd>\n'
            '<dd></dd>\n'
            '</dl>\n'
            '<p>After</p>\n',
      ),
      (
        4,
        true,
        '<dl>\n'
            '<dt>Term</dt>\n'
            '<dd>\n'
            '<blockquote>\n'
            '</blockquote>\n'
            '</dd>\n'
            '<dd></dd>\n'
            '<dd>\n'
            '<blockquote>\n'
            '</blockquote>\n'
            '</dd>\n'
            '</dl>\n'
            '<p>After</p>\n',
      ),
      (
        5,
        true,
        '<dl>\n'
            '<dt>Term</dt>\n'
            '<dd>\n'
            '<blockquote>\n'
            '</blockquote>\n'
            '</dd>\n'
            '<dd></dd>\n'
            '<dd>\n'
            '<blockquote>\n'
            '</blockquote>\n'
            '</dd>\n'
            '<dd>four</dd>\n'
            '</dl>\n'
            '<p>After</p>\n',
      ),
      (
        6,
        true,
        '<dl>\n'
            '<dt>Term</dt>\n'
            '<dd>\n'
            '<blockquote>\n'
            '<p>one</p>\n'
            '</blockquote>\n'
            '</dd>\n'
            '<dd></dd>\n'
            '<dd>\n'
            '<blockquote>\n'
            '</blockquote>\n'
            '</dd>\n'
            '<dd>four</dd>\n'
            '</dl>\n'
            '<p>After</p>\n',
      ),
      (
        7,
        true,
        '<dl>\n'
            '<dt>Term</dt>\n'
            '<dd>\n'
            '<blockquote>\n'
            '<p>one</p>\n'
            '</blockquote>\n'
            '</dd>\n'
            '<dd>\n'
            '<ul>\n'
            '<li></li>\n'
            '</ul>\n'
            '</dd>\n'
            '<dd>\n'
            '<blockquote>\n'
            '</blockquote>\n'
            '</dd>\n'
            '<dd>four</dd>\n'
            '</dl>\n'
            '<p>After</p>\n',
      ),
      (
        8,
        true,
        '<dl>\n'
            '<dt>Term</dt>\n'
            '<dd>\n'
            '<blockquote>\n'
            '<p>one</p>\n'
            '</blockquote>\n'
            '</dd>\n'
            '<dd>\n'
            '<ul>\n'
            '<li>two</li>\n'
            '</ul>\n'
            '</dd>\n'
            '<dd>\n'
            '<blockquote>\n'
            '</blockquote>\n'
            '</dd>\n'
            '<dd>four</dd>\n'
            '</dl>\n'
            '<p>After</p>\n',
      ),
      (
        9,
        false,
        '<dl>\n'
            '<dt>Term</dt>\n'
            '<dd>\n'
            '<blockquote>\n'
            '<p>one</p>\n'
            '</blockquote>\n'
            '</dd>\n'
            '<dd>\n'
            '<ul>\n'
            '<li>two</li>\n'
            '</ul>\n'
            '</dd>\n'
            '<dd>\n'
            '<blockquote>\n'
            '<p>three</p>\n'
            '</blockquote>\n'
            '</dd>\n'
            '<dd>four</dd>\n'
            '</dl>\n'
            '<p>After</p>\n',
      ),
    ];
    for (final (int maxBlocks, bool hitBudget, String html) in rows) {
      final MarkdownDocument doc = _engine.parse(
        source,
        options: MarkdownOptions(
          budgets: MarkdownBudgets(maxBlocks: maxBlocks),
        ),
      );
      expect(doc.toHtml(), html, reason: 'maxBlocks $maxBlocks');
      expect(
        hasDocumentHitBudget(doc),
        hitBudget,
        reason: 'maxBlocks $maxBlocks',
      );
    }
  });

  test('incremental edits by definitions parse as they do in full', () {
    const String before =
        'Intro paragraph.\n'
        '\n'
        'Term\n'
        ': one\n'
        ': two\n'
        '\n'
        'Tail paragraph.\n';
    const IncrementalMarkdownParser parser = IncrementalMarkdownParser(
      engine: _engine,
    );
    final MarkdownDocument previous = _engine.parse(before);
    // Each edit inserts its text at its offset: one before the list, one in
    // a definition's body and one after the list.
    const List<(int, String)> edits = <(int, String)>[
      (15, ', edited'),
      (28, ' more'),
      (49, ' edited'),
    ];
    for (final (int at, String text) in edits) {
      final String after =
          before.substring(0, at) + text + before.substring(at);
      MarkdownDocument edit() => parser
          .parseIncremental(
            after,
            previousDocument: previous,
            editStartOffset: at,
            editOldEndOffset: at,
            editNewEndOffset: at + text.length,
          )
          .document;
      final MarkdownDocument doc = edit();
      final (MarkdownDocument full, int _) = debugParseDefinitionBodiesInFull(
        edit,
      );
      expect(doc.toHtml(), full.toHtml(), reason: after);
      expect(doc, full, reason: after);
      expect(doc.toHtml(), _engine.parse(after).toHtml(), reason: after);
    }
  });
}
