import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/ast.dart';
import 'package:markdown_engine/src/document.dart';
import 'package:markdown_engine/src/html_block_parser.dart';
import 'package:test/test.dart';

const MarkdownEngine _engine = MarkdownEngine();

const List<(String, MarkdownOptions)> _presets = <(String, MarkdownOptions)>[
  ('github', MarkdownOptions.github()),
  ('githubComment', MarkdownOptions.githubComment()),
  (
    'resolveHtml with definition lists',
    MarkdownOptions(resolveHtml: true, definitionLists: true),
  ),
];

/// [previous] edited into [after] by replacing what lies between their
/// common start and end.
MarkdownDocument _edited(
  MarkdownDocument previous,
  String after,
  MarkdownOptions options,
) {
  final String before = previous.source;
  final int shorter = before.length < after.length
      ? before.length
      : after.length;
  int start = 0;
  while (start < shorter && before[start] == after[start]) {
    start++;
  }
  int end = 0;
  while (end < shorter - start &&
      before[before.length - 1 - end] == after[after.length - 1 - end]) {
    end++;
  }
  return IncrementalMarkdownParser(engine: _engine)
      .parseIncremental(
        after,
        previousDocument: previous,
        editStartOffset: start,
        editOldEndOffset: before.length - end,
        editNewEndOffset: after.length - end,
        options: options,
      )
      .document;
}

/// Expects the edit of [before] into [after] to give what a parse of
/// [after] gives, also once a later edit moves the edited block and once
/// the edit is undone.
void _expectEdit(String before, String after) {
  for (final String above in <String>['', 'z\n\n']) {
    final String from = '$above$before';
    final String to = '$above$after';
    for (final (String name, MarkdownOptions options) in _presets) {
      String html(String source) =>
          _engine.parse(source, options: options).toHtml();
      final MarkdownDocument previous = _engine.parse(from, options: options);
      final MarkdownDocument edited = _edited(previous, to, options);
      final String reason = '$name: $from -> $to';
      expect(edited.toHtml(), html(to), reason: reason);
      expect(
        _edited(edited, 'y\n\n$to', options).toHtml(),
        html('y\n\n$to'),
        reason: 'moved, $reason',
      );
      expect(
        _edited(edited, from, options).toHtml(),
        html(from),
        reason: 'undone, $reason',
      );
      expect(previous.toHtml(), html(from), reason: 'previous, $reason');
    }
  }
}

/// The raw tags the document stream feeds for [blocks], in their order.
List<String> _tagsFed(List<MarkdownBlockNode> blocks) {
  final List<String> tags = <String>[];
  void read(List<MarkdownInlineNode> inlines) {
    for (final MarkdownInlineNode node in inlines) {
      if (node is RawHtmlInlineNode) {
        tags.add(node.html);
      }
    }
  }

  int index = 0;
  while (index < blocks.length) {
    final ({MarkdownBlockNode feed, int size})? group = foldSplitGroupAt(
      blocks,
      index,
    );
    final MarkdownBlockNode block = group?.feed ?? blocks[index];
    index += group?.size ?? 1;
    switch (block) {
      case TableNode():
        for (final List<TableCellNode> row in <List<TableCellNode>>[
          block.headers,
          ...block.rows,
        ]) {
          for (final TableCellNode cell in row) {
            read(foldFeedInlinesOf(cell.children));
          }
        }
      case DefinitionListNode():
        for (final DefinitionGroup group in block.groups) {
          read(foldFeedInlinesOf(group.term));
        }
      default:
        read(foldFeedInlinesOfHolder(block));
    }
  }
  return tags;
}

void main() {
  group('An edit of raw tags that draw nothing of their own is read', () {
    const List<(String, String, String)> cases = <(String, String, String)>[
      ('a paragraph loses its tags', 'a q<table><select>\n', 'a q\n'),
      (
        'a paragraph gets other tags',
        'a q<table><select>\n',
        'a q<xtable><select>\n',
      ),
      (
        'a paragraph gets tags of the same length',
        'a q<table><select>\n\nb\n',
        'a q<svg></foo><td>\n\nb\n',
      ),
      (
        'a paragraph in a quote',
        '> a q<table><select>\n',
        '> a q<xtable><select>\n',
      ),
      ('a heading', '# a q<table>\n\nb\n', '# a q<xtable>\n\nb\n'),
      (
        'a heading, with fewer tags',
        '# a q<table><foo>\n\nb\n',
        '# a q<foo>\n\nb\n',
      ),
      (
        'the text before the tags is written shorter',
        'a &amp; q<table><select>\n',
        'a & q<table><select>\n',
      ),
      (
        'a table cell',
        '| a |\n|---|\n| q<td> |\n\nb\n',
        '| a |\n|---|\n| q<tr> |\n\nb\n',
      ),
      (
        'a table head cell',
        '| q<td> |\n|---|\n| a |\n\nb\n',
        '| q<tr> |\n|---|\n| a |\n\nb\n',
      ),
      (
        'a document with a link definition',
        'a q<table><select>\n\n[k]: /u\n',
        'a q<xtable><select>\n\n[k]: /u\n',
      ),
      (
        'a document with a footnote',
        'x[^a]\n\n[^a]: a q<table><select>\n',
        'x[^a]\n\n[^a]: a q<xtable><select>\n',
      ),
      (
        'a definition term',
        'q<table><select>\n: d\n\nb\n',
        'q<xtable><select>\n: d\n\nb\n',
      ),
    ];
    for (final (String name, String before, String after) in cases) {
      test(name, () => _expectEdit(before, after));
    }
  });

  group('A block that reads the same with other tags is fed its own', () {
    const MarkdownOptions options = MarkdownOptions(
      resolveHtml: true,
      definitionLists: true,
    );
    List<MarkdownBlockNode> layerOf(String source) =>
        documentMarkdownLayer(_engine.parse(source, options: options));

    const List<(String, String)> cases = <(String, String)>[
      ('a paragraph', 'a <foo>b\n'),
      ('a paragraph its tags split', 'a<hr><foo>b\n'),
      ('a heading', '# a <foo>b\n'),
      ('a heading its tags split', '# a<hr><foo>b\n'),
      ('a definition term', 'a <foo>b\n: d\n'),
      ('a table head cell', '| a <foo> |\n|---|\n| b |\n'),
      ('a table cell', '| a |\n|---|\n| b <foo> |\n'),
      (
        'a cell beside one that holds blocks',
        '| <ul><li>a</li></ul> | b <foo> |\n|---|---|\n| c | d |\n',
      ),
      (
        'a cell that holds blocks',
        '| <ul><li>a</li></ul><foo> |\n|---|\n| b |\n',
      ),
    ];
    for (final (String name, String source) in cases) {
      test(name, () {
        final List<MarkdownBlockNode> previous = layerOf(source);
        final List<MarkdownBlockNode> next = layerOf(
          source.replaceAll('<foo>', '<bar>'),
        );
        expect(previous, next, reason: 'they read the same');
        final List<MarkdownBlockNode> rebound = <MarkdownBlockNode>[
          for (int i = 0; i < next.length; i++)
            rebindMatchedBlock(previous[i], next[i]),
        ];
        expect(_tagsFed(next), contains('<bar>'));
        expect(_tagsFed(rebound), _tagsFed(next));
      });
    }

    test('a moved block with the tags it had keeps its identity', () {
      for (final String source in <String>['a\n', 'a <foo>b\n', '- a\n']) {
        final MarkdownBlockNode previous = layerOf(source).single;
        final MarkdownBlockNode next = layerOf('z\n\n$source').last;
        expect(
          rebindMatchedBlock(previous, next).contentIdentity,
          same(previous.contentIdentity),
          reason: source,
        );
      }
    });
  });

  test('A block its raw tags split is read whole where all its fragments '
      'stand', () {
    // Mutation: in `foldSplitGroupAt`, answer from the first fragment alone
    // (red: a group of two is read from a list that holds one).
    const String source = 'Lead <div>inside</div> tail\n';
    final List<MarkdownBlockNode> fragments = _engine
        .parse(source, options: const MarkdownOptions.github())
        .blocks;
    expect(fragments.length, greaterThan(1));
    final ({MarkdownBlockNode feed, int size}) group = foldSplitGroupAt(
      fragments,
      0,
    )!;
    expect(group.size, fragments.length);
    expect(group.feed, isA<ParagraphNode>());
    expect(group.feed.blockId, fragments.first.blockId);
    expect(foldSplitGroupAt(fragments, 1), isNull);
    expect(foldSplitGroupAt(<MarkdownBlockNode>[fragments.first], 0), isNull);
    expect(
      foldSplitGroupAt(<MarkdownBlockNode>[
        for (final MarkdownBlockNode _ in fragments) fragments.first,
      ], 0),
      isNull,
    );
  });

  test('An edit that shortens a quote does not read the longer source', () {
    _expectEdit('> a q<table><select><foobar><foobar>\n', '> a q<foobar>\n');
    _expectEdit(
      '> a &amp;&amp; q<table><select>\n',
      '> a && q<table><select>\n',
    );
  });
}
