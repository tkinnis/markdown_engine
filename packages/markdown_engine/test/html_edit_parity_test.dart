// An edited document and a full parse of its text are the same document where
// `resolveHtml` reads HTML around and between Markdown blocks: the export, the
// blocks with the context each holds, and the raw tags each was written with.
import 'dart:math' as math;

import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/ast.dart';
import 'package:markdown_engine/src/ast_walkers.dart'
    show countHeadingsNumbered;
import 'package:markdown_engine/src/document.dart' show documentMarkdownLayer;
import 'package:markdown_engine/src/html_block_parser.dart'
    show
        HtmlBuilderFacts,
        HtmlTokenProfile,
        HtmlTree,
        buildHtmlTree,
        countFoldUnitConversions,
        countInlineDrawChecks,
        foldFeedInlinesOfHolder,
        foldSplitGroupAt;
import 'package:markdown_engine/src/html_fold.dart'
    show countAbsorbedNodeReads, countBlockIdReads;
import 'package:test/test.dart';

import 'support/html_tree_dump.dart';

const MarkdownEngine _engine = MarkdownEngine();

/// The replacement of `length` characters at `at` by `insert`.
typedef _Edit = ({int at, int length, String insert});

_Edit _edit(int at, int length, String insert) =>
    (at: at, length: length, insert: insert);

MarkdownOptions _options({
  int blockDepth = MarkdownBudgets.defaultMaxHtmlBlockDepth,
  int inlineDepth = MarkdownBudgets.defaultMaxHtmlInlineDepth,
  int blocks = MarkdownBudgets.defaultMaxHtmlBlocks,
  int inlines = MarkdownBudgets.defaultMaxHtmlInlines,
  int listItems = MarkdownBudgets.defaultMaxHtmlListItems,
  int tableRows = MarkdownBudgets.defaultMaxHtmlTableRows,
  int tableColumns = MarkdownBudgets.defaultMaxHtmlTableColumns,
  MarkdownHtmlTagSet tagSet = MarkdownHtmlTagSet.github,
}) => MarkdownOptions(
  resolveHtml: true,
  htmlTagSet: tagSet,
  smartPunctuation: false,
  budgets: MarkdownBudgets(
    maxHtmlBlockDepth: blockDepth,
    maxHtmlInlineDepth: inlineDepth,
    maxHtmlBlocks: blocks,
    maxHtmlInlines: inlines,
    maxHtmlListItems: listItems,
    maxHtmlTableRows: tableRows,
    maxHtmlTableColumns: tableColumns,
  ),
);

/// Each block of [blocks] on a line of its own, indented under the block that
/// holds it, with its place in the source, its anchor, an HTML block's text
/// and its inherited context.
String _outline(List<MarkdownBlockNode> blocks) {
  final StringBuffer out = StringBuffer();
  void write(
    MarkdownBlockNode block,
    String indent,
    int offsetDelta,
    int lineDelta,
  ) {
    final SourceSpan span = block.span.shift(offsetDelta, lineDelta);
    out.write(
      '$indent${block.runtimeType} ${span.startOffset}-${span.endOffset}'
      ' lines ${span.startLine}-${span.endLine}',
    );
    if (block is HeadingNode) {
      out.write(' anchor ${block.slug}');
    }
    if (block is HtmlBlockNode) {
      out.write(' literal ${Uri.encodeFull(block.literal)}');
    }
    final HtmlInheritedContext? context = htmlInheritedContextOf(block);
    if (context != null) {
      out.write(
        ' under ${context.wrappers.map((HtmlWrapperEntry w) => w.tagName)}'
        ' heading ${context.headingLevel}'
        ' leads ${context.leadsHeadingGroup}'
        ' ends ${context.endsHeadingLevel}'
        ' rest ${context.restOmitted}',
      );
    }
    out.writeln();
    forEachChildBlockListWithDeltas(block, offsetDelta, lineDelta, (
      List<MarkdownBlockNode> list,
      int childOffsetDelta,
      int childLineDelta,
    ) {
      for (final MarkdownBlockNode child in list) {
        write(child, '$indent  ', childOffsetDelta, childLineDelta);
      }
    });
  }

  for (final MarkdownBlockNode block in blocks) {
    write(block, '', 0, 0);
  }
  return out.toString();
}

/// The entries of [document]'s outline, each on a line of its own.
String _headings(MarkdownDocument document) => document.outline
    .map(
      (MarkdownOutlineItem item) =>
          '${item.level} ${item.text} ${item.slug} ${item.line} ${item.span}',
    )
    .join('\n');

/// The raw tags the blocks of [blocks] were written with, in their order.
List<String> _writtenTags(List<MarkdownBlockNode> blocks) {
  final List<String> tags = <String>[];
  void read(Object holder) {
    for (final MarkdownInlineNode node in foldFeedInlinesOfHolder(holder)) {
      if (node is RawHtmlInlineNode) {
        tags.add(node.html);
      }
    }
  }

  void walk(List<MarkdownBlockNode> siblings) {
    int index = 0;
    while (index < siblings.length) {
      final ({MarkdownBlockNode feed, int size})? group = foldSplitGroupAt(
        siblings,
        index,
      );
      final MarkdownBlockNode block = group?.feed ?? siblings[index];
      index += group?.size ?? 1;
      switch (block) {
        case ParagraphNode() || HeadingNode():
          read(block);
        case TableNode():
          block.headers.forEach(read);
          for (final List<TableCellNode> row in block.rows) {
            row.forEach(read);
          }
        case DefinitionListNode():
          block.groups.forEach(read);
        default:
      }
      if (group == null) {
        childBlockListsOf(block).forEach(walk);
      }
    }
  }

  walk(blocks);
  return tags;
}

/// The ids more than one of [blocks] and the blocks inside them hold.
Set<String> _sharedIds(List<MarkdownBlockNode> blocks) {
  final Set<String> held = <String>{};
  final Set<String> shared = <String>{};
  void walk(MarkdownBlockNode block) {
    if (!held.add(block.blockId)) {
      shared.add(block.blockId);
    }
    for (final List<MarkdownBlockNode> list in childBlockListsOf(block)) {
      list.forEach(walk);
    }
  }

  blocks.forEach(walk);
  return shared;
}

/// The kind and id of each of [blocks] and of the blocks inside them, in
/// document order.
List<String> _idsOf(List<MarkdownBlockNode> blocks) {
  final List<String> out = <String>[];
  void walk(MarkdownBlockNode block) {
    out.add('${block.runtimeType} ${block.blockId}');
    for (final List<MarkdownBlockNode> list in childBlockListsOf(block)) {
      list.forEach(walk);
    }
  }

  blocks.forEach(walk);
  return out;
}

/// The text and id of each of [blocks] and of the blocks inside them, in
/// document order.
List<String> _textIds(List<MarkdownBlockNode> blocks) {
  final List<String> out = <String>[];
  void walk(MarkdownBlockNode block) {
    if (block is ParagraphNode || block is ListNode) {
      out.add('${block.toPlainText().trim()} ${block.blockId}');
    }
    for (final List<MarkdownBlockNode> list in childBlockListsOf(block)) {
      list.forEach(walk);
    }
  }

  blocks.forEach(walk);
  return out;
}

/// Expects each top-level block [edit] left where it was in [before] to have
/// the ids in [after] it had there, with those of the blocks inside it: the
/// blocks before the edit and after it, each up to the first that differs.
void _expectIdsKept(
  MarkdownDocument before,
  MarkdownDocument after,
  _Edit edit,
  String reason,
) {
  final List<MarkdownBlockNode> was = before.blocks;
  final List<MarkdownBlockNode> now = after.blocks;
  final int moved = edit.insert.length - edit.length;
  bool same(MarkdownBlockNode a, MarkdownBlockNode b, int delta) =>
      a.span.startOffset + delta == b.span.startOffset &&
      a.span.endOffset + delta == b.span.endOffset &&
      blockContentEqualsNoHash(a, b);
  void expectSame(MarkdownBlockNode a, MarkdownBlockNode b) => expect(
    _idsOf(<MarkdownBlockNode>[b]),
    _idsOf(<MarkdownBlockNode>[a]),
    reason: 'ids at ${b.span.startOffset}, $reason',
  );
  final int shorter = math.min(was.length, now.length);
  int head = 0;
  while (head < shorter &&
      was[head].span.endOffset < edit.at &&
      same(was[head], now[head], 0)) {
    expectSame(was[head], now[head]);
    head++;
  }
  for (int tail = 1; tail <= shorter - head; tail++) {
    final MarkdownBlockNode a = was[was.length - tail];
    final MarkdownBlockNode b = now[now.length - tail];
    if (a.span.startOffset <= edit.at + edit.length || !same(a, b, moved)) {
      return;
    }
    expectSame(a, b);
  }
}

/// [source] with [edits] made in turn, each compared with a full parse of the
/// text it gives, but for the ids: those are each held by one block, and kept
/// by a block the edit does not reach. Answers the document the last edit
/// gives.
MarkdownDocument _expectEdits(
  String source,
  List<_Edit> edits,
  MarkdownOptions options, {
  String? reason,
}) {
  String text = source;
  MarkdownDocument document = _engine.parse(text, options: options);
  final StringBuffer done = StringBuffer(reason ?? '')
    ..write(' ${Uri.encodeFull(source)}');
  for (final _Edit edit in edits) {
    text = text.replaceRange(edit.at, edit.at + edit.length, edit.insert);
    done.write(' -> ${Uri.encodeFull(text)}');
    final MarkdownDocument before = document;
    // A document whose outline was read hands it to the next.
    _headings(before);
    try {
      document = const IncrementalMarkdownParser()
          .parseIncremental(
            text,
            previousDocument: document,
            editStartOffset: edit.at,
            editOldEndOffset: edit.at + edit.length,
            editNewEndOffset: edit.at + edit.insert.length,
            options: options,
          )
          .document;
    } on Object catch (error, stack) {
      fail('$done threw $error\n$stack');
    }
    final MarkdownDocument full = _engine.parse(text, options: options);
    final String at = done.toString();
    expect(document.toHtml(), full.toHtml(), reason: at);
    expect(_outline(document.blocks), _outline(full.blocks), reason: at);
    expect(_headings(document), _headings(full), reason: 'outline, $at');
    expect(
      _writtenTags(document.blocks),
      _writtenTags(full.blocks),
      reason: at,
    );
    expect(
      _writtenTags(documentMarkdownLayer(document)),
      _writtenTags(documentMarkdownLayer(full)),
      reason: 'Markdown layer, $at',
    );
    expect(_sharedIds(document.blocks), isEmpty, reason: 'ids, $at');
    expect(
      _sharedIds(documentMarkdownLayer(document)),
      isEmpty,
      reason: 'ids of the Markdown layer, $at',
    );
    _expectIdsKept(before, document, edit, at);
  }
  return document;
}

/// [source] streamed [size] characters at a time, each published document and
/// the finished one compared with a full parse of the text so far.
void _expectStreamed(
  String source,
  MarkdownOptions options, {
  int size = 1,
  String? reason,
}) => _expectChunks(
  <String>[
    for (int start = 0; start < source.length; start += size)
      source.substring(start, math.min(start + size, source.length)),
  ],
  options,
  reason: '${reason ?? ''} by $size',
);

/// [chunks] streamed one after the other, each published document and the
/// finished one compared with a full parse of the text so far.
void _expectChunks(
  List<String> chunks,
  MarkdownOptions options, {
  String? reason,
}) {
  final String source = chunks.join();
  final StreamingMarkdownController controller = StreamingMarkdownController(
    options: options,
  );
  void expectParsed(int end) {
    final MarkdownDocument streamed = controller.document;
    final MarkdownDocument full = _engine.parse(
      source.substring(0, end),
      options: options,
    );
    final String at = '${reason ?? ''} ${Uri.encodeFull(source)} to $end';
    expect(streamed.toHtml(), full.toHtml(), reason: at);
    expect(_outline(streamed.blocks), _outline(full.blocks), reason: at);
    expect(_headings(streamed), _headings(full), reason: 'outline, $at');
    expect(_sharedIds(streamed.blocks), isEmpty, reason: 'ids, $at');
  }

  int end = 0;
  for (final String chunk in chunks) {
    controller.append(chunk);
    end += chunk.length;
    expectParsed(end);
  }
  controller.finish();
  expectParsed(source.length);
  controller.dispose();
}

const List<String> _tags = <String>[
  '<ul>',
  '</ul>',
  '<ol>',
  '<li>',
  '</li>',
  '<h2>',
  '</h2>',
  '<h3>',
  '<div>',
  '</div>',
  '<div align="center">',
  '<summary>',
  '</summary>',
  '<details>',
  '</details>',
  '<p>',
  '</p>',
  '<b>',
  '</b>',
  '<i>',
  '</i>',
  '<a href="/u">',
  '</a>',
  '<span>',
  '</span>',
  '<kbd>',
  '<blockquote>',
  '</blockquote>',
  '<figure>',
  '<dl>',
  '<dd>',
  '<x>',
  '</x>',
  '<br>',
  '<hr>',
  '<dt>',
  '</dt>',
  '<b></b>',
  '<h3>a</h3>',
  '<summary></summary>',
  '<figure><figcaption>',
  '</figcaption></figure>',
  '<details><summary>s</summary>',
  '<table><tr><td>',
  '</td></tr></table>',
  '<table>',
  '<pre>',
  '</pre>',
  '<code>',
  '</code>',
  '<u>',
  '<math>',
  '<h>',
  '<select>',
  '<option>',
  '<figcaption>',
  '</figcaption>',
  '</figure>',
  '</dl>',
  '</dd>',
];

const List<String> _blocks = <String>[
  'a',
  'b\nc',
  '-',
  '- a',
  '1. a\n2. b',
  '- a\n\n  b',
  '>',
  '> a',
  '> - a',
  '# a',
  '> # a',
  '***',
  '```\na\n```',
  '| a |\n|---|\n| b |',
  '**a** `b`',
  'x[^1]\n\n[^1]: n',
  'x[^2]\n\n[^2]:',
  'a\n===',
  'x[^1]\n\n[^1]: # a',
  'x[^1]\n\n[^1]: <details>\n\n    b\n\n    </details>',
  't\n: a',
  't\nu\n: a\n\n  b',
  't\n: # a',
  't\n: <b>',
  't\n\n: <div>x</div>',
  'x<hr>y',
  'a<div>b</div>',
  '# a<hr>b',
  '- a\n- a\n- a',
  '- # a\n\n  b\n- # a\n\n  b',
  '<',
  '/',
];

const List<String> _separators = <String>['\n\n', '\n\n', '\n\n\n', '\n'];

String _pick(math.Random random, List<String> from) =>
    from[random.nextInt(from.length)];

/// A tag, a block, or a block with a tag after its text.
String _unit(math.Random random) => switch (random.nextInt(4)) {
  0 => _pick(random, _tags),
  1 => '${_pick(random, _blocks)}${_pick(random, _tags)}',
  _ => _pick(random, _blocks),
};

void main() {
  group('Content after a tag past a depth bound stays in the document', () {
    // Mutation: drop `skippedParent` in `HtmlRunConvergence.translate`.
    test('once an edit ran into the previous parse', () {
      _expectEdits('<ul>\n\n\n>\n\n\n\n\ne\n\nl two\n', <_Edit>[
        _edit(6, 7, ''),
        _edit(11, 4, ''),
      ], _options(blockDepth: 1));
    });

    // Mutation: in `HtmlTreeBuilder.resumeRun`, give the run's copy the
    // element of the state itself in place of its copy.
    test('once an edit before it moved it', () {
      final MarkdownDocument edited = _expectEdits(
        'a\n\n<details>\n\nb\n',
        <_Edit>[_edit(0, 1, 'cc'), _edit(15, 1, 'd')],
        _options(blockDepth: 1),
      );
      expect(edited.toPlainText(), contains('d'));
    });

    // Mutation: either of the two above.
    test('at the default bounds', () {
      final MarkdownOptions options = _options();
      final String open =
          '<div>' * (MarkdownBudgets.defaultMaxHtmlBlockDepth - 1);
      final int at = open.length + 2;
      _expectEdits('$open\n\n<ul>\n\n\n>\n\n\n\n\ne\n\nl two\n', <_Edit>[
        _edit(at + 6, 7, ''),
        _edit(at + 11, 4, ''),
      ], options);
      _expectEdits('a\n\n$open<ul>\n\nb\n', <_Edit>[
        _edit(0, 1, 'cc'),
        _edit(open.length + 10, 1, 'd'),
      ], options);
    });

    // Mutation: drop the loop over the skipped runs in `_adoptionAgency`.
    test('in the formatting element a misnested end tag puts around it', () {
      final HtmlTree tree = buildHtmlTree(
        '<b><p><span>x</b>y',
        profile: HtmlTokenProfile.html5,
        gfmTagFilter: false,
        facts: HtmlBuilderFacts.github,
        budgets: const MarkdownBudgets(maxHtmlInlineDepth: 1),
        surface: null,
      );
      expect(
        dumpHtmlTree(tree),
        '| <b>\n'
        '| <p>\n'
        '|   <b>\n'
        '|     [skipped <span>]\n'
        '|     "x"\n'
        '|     [skipped </span>]\n'
        '|   "y"',
      );
    });
  });

  group('A container with nothing in it holds the context it stands in', () {
    // Mutation: in `_withFoldContext`, answer `block` where the fold changed
    // none of its children.
    for (final String empty in <String>['-', '>', '> -', '- -', '1.\n2.']) {
      test('in a heading, $empty', () {
        final MarkdownDocument edited = _expectEdits(
          '<h2a>\n\n$empty\n\no',
          <_Edit>[_edit(3, 1, '')],
          _options(),
        );
        expect(htmlInheritedContextOf(edited.blocks[1])?.headingLevel, 2);
      });
      test('in an inline element, $empty', () {
        final MarkdownDocument edited = _expectEdits(
          '<ix>\n\n$empty\n\no',
          <_Edit>[_edit(2, 1, '')],
          _options(),
        );
        expect(
          htmlInheritedContextOf(edited.blocks[0])?.wrappers.single.tagName,
          'i',
        );
      });
    }

    for (final String open in <String>['<i>', '<b>', '<summary>', '<h2>']) {
      const String note = '\n\nx[^1]\n\n[^1]: \n\nz';
      final String close = open.replaceFirst('<', '</');

      // Mutation: in `carriedFootnoteSectionIdentity`, drop the comparison of
      // the contexts.
      test('a section of empty footnotes, as $open comes and goes', () {
        final MarkdownDocument held = _expectEdits('a$note', <_Edit>[
          _edit(0, 1, open),
        ], _options());
        expect(htmlInheritedContextOf(held.blocks.last), isNotNull);
        for (final String other in <String>['a', '']) {
          final MarkdownDocument edited = _expectEdits('$open$note', <_Edit>[
            _edit(0, open.length, other),
            _edit(other.length + note.length, 0, 'z'),
            _edit(0, other.length, open),
            _edit(0, open.length, other),
          ], _options());
          expect(htmlInheritedContextOf(edited.blocks.last), isNull);
        }
        _expectEdits('$open$note', <_Edit>[
          _edit(open.length, 0, close),
          _edit(open.length, close.length, ''),
        ], _options());
      });

      // Mutation: in `reconcileFallbackWindow`, hand the previous section's
      // context to `carriedFootnoteSectionIdentity` in place of the new one's.
      test('a section of footnotes written again without $open', () {
        final MarkdownDocument edited = _expectEdits('$open$note', <_Edit>[
          // The definition changes too, so that it is matched by content.
          _edit(
            0,
            open.length + note.length,
            'a${note.replaceFirst(': ', ':')}',
          ),
        ], _options());
        expect(htmlInheritedContextOf(edited.blocks.last), isNull);
      });
    }
  });

  group('A block inside a node made from HTML is the edited one', () {
    // Mutation: drop `_sameWrittenInlines` in the paragraph arm of
    // `_rebindMatchedBlockBody`, and for the heading in the heading arm.
    for (final (String name, String source, String inserted, String other)
        in <(String, String, String, String)>[
          (
            'a paragraph under a summary',
            '<div><summary>\n\ne',
            '</e>',
            '</f>',
          ),
          ('a paragraph in a list item', '<dd>\n\n1. y', '<td>', '<tr>'),
          ('a paragraph in a quote', '<summary>\n\n> y', '</e>', '</f>'),
          ('a heading in a quote', '<summary>\n\n> # y', '</e>', '</f>'),
        ]) {
      test('with the raw tags it is written with, $name', () {
        final MarkdownDocument edited = _expectEdits(source, <_Edit>[
          _edit(source.length, 0, inserted),
          // A tag as long leaves the block's span as it is.
          _edit(source.length, inserted.length, other),
        ], _options());
        expect(_writtenTags(edited.blocks), <String>[other]);
      });
    }

    // Mutation: drop `gathersRunBlocks: true` in `_foldGroup`.
    test('with the heading it stands in', () {
      _expectEdits('<b><tr>\n- <kbd>', <_Edit>[
        _edit(3, 4, '<h3>'),
      ], _options());
    });
  });

  group('A block added at the end goes on in the element left open', () {
    // Mutation: in `_HtmlFoldWalk._place`, take the run at the end of the
    // previous layer only when its home is the top level.
    for (final String open in <String>[
      '> a <b>bold',
      '> > a <b>bold',
      '> - a <b>bold',
      '> a\n>\n> <i>',
      '> [!NOTE]\n> a <b>bold',
      '- a <b>bold',
      '- > a <b>bold',
      '> <i>x</i>\n>\n> a <b>bold',
    ]) {
      test('after $open', () {
        final String first = 'z\n\n$open\n\n';
        final MarkdownDocument edited = _expectEdits(first, <_Edit>[
          _edit(first.length, 0, 'next'),
          _edit(first.length + 4, 0, '\n\nlast'),
          _edit(first.length, 10, ''),
          _edit(first.length, 0, '# n'),
        ], _options());
        expect(
          htmlInheritedContextOf(edited.blocks.last)?.wrappers,
          isNotEmpty,
        );
      });
    }
  });

  group('Each block has an id of its own', () {
    // Mutation: in `writeBackFoldBlocks`, write the nodes that change an id
    // whatever the blocks inside a run hold.
    test('where the two layers pair two equal headings otherwise', () {
      _expectEdits('<h2>\n\na\n\n# a\n# a', <_Edit>[
        _edit(16, 0, '<p>'),
        _edit(16, 0, '>'),
      ], _options());
      _expectEdits('a\n=\n\na', <_Edit>[_edit(2, 0, '<h2>')], _options());
    });

    // Mutation: in `FallbackIdCarryOver.writeFoldView`, carry a node whose
    // Markdown block holds another id.
    test('and keeps it where its Markdown block holds another', () {
      const String source = 'a\nb\n> a\n\n> a\n\na\n\nx[^1]\n\n[^1]: n\n\nz';
      final _Edit typed = _edit(2, 0, '<details>');
      final MarkdownDocument before = _expectEdits(source, <_Edit>[
        typed,
      ], _options());
      final MarkdownDocument after = _expectEdits(source, <_Edit>[
        typed,
        _edit(source.length + 9, 0, '</div>'),
      ], _options());
      expect(
        documentMarkdownLayer(before).first.blockId,
        isNot(before.blocks.first.blockId),
      );
      expect(after.blocks.first.blockId, before.blocks.first.blockId);
    });

    // Mutation: in `_rebindBlockIdsWithAllocatorBody`, rebind an HTML block
    // that gathers the blocks of a run as a leaf.
    test('where an HTML block comes to hold a Markdown block', () {
      _expectEdits('\n\nb', <_Edit>[_edit(0, 0, 'b<blockquote>')], _options());
    });

    // Mutation: in the `HtmlBlockNode` case of `_rebindMatchedBlockBody`, give
    // the block the gathered blocks as they are.
    test('and keeps it inside an HTML block the edit leaves as it was', () {
      const String source = '</ul>\na\n\nz';
      final MarkdownOptions options = _options(blockDepth: 2, inlineDepth: 1);
      final MarkdownBlockNode before = const MarkdownEngine()
          .parse(source, options: options)
          .blocks
          .first;
      final MarkdownBlockNode after = _expectEdits(source, <_Edit>[
        _edit(7, 3, ''),
      ], options).blocks.first;
      expect(
        childBlockListsOf(after).single.single.blockId,
        childBlockListsOf(before).single.single.blockId,
      );
    });

    // Mutation: in `_pairChangedBlock`, pair an HTML block that gathers the
    // blocks of a run as a leaf.
    test('where an HTML block goes on to hold other Markdown blocks', () {
      _expectEdits('<blockquote>\n\nz', <_Edit>[
        _edit(12, 0, '\n\n'),
        _edit(14, 0, '*<details>'),
      ], _options());
    });

    // Mutation: in `_pairChangedBlock`, pair an HTML block with one that
    // gathers the blocks of a run.
    test('where an HTML block held a footnote before the edit', () {
      const String source = '[^1]\n[^1]:<div>\n<li>';
      _expectEdits(source, <_Edit>[
        _edit(source.length, 0, '</li>'),
      ], _options());
    });

    // Mutation: in `reconcileFallbackWindow`, leave the definitions the ids
    // the blocks of the window were given.
    test('where a definition was written open into the document', () {
      _expectEdits('<h3>\n\n[^1]\n[^1]:n\n<ol>', <_Edit>[
        _edit(18, 1, '\n'),
      ], _options(blockDepth: 2, inlineDepth: 1));
    });

    // Mutation: the one above.
    test('where a definition loses its last reference', () {
      final MarkdownDocument document = _expectEdits(
        '<details>\n\n[^1]\n[^1]:',
        <_Edit>[_edit(14, 0, '[^2]\n[^2]:')],
        _options(),
      );
      expect(document.footnotes, hasLength(2));
      expect(
        document.footnotes[0].blockId,
        isNot(document.footnotes[1].blockId),
      );
    });

    // Mutation: in `IncrementalMarkdownParser._fullReparseWithWindow`, parse
    // with no `idPrefix`.
    test('after a list written where a footnote was', () {
      _expectEdits(
        '<x>\n\n> a\n\n\n</p>\n\n><div align="center">\n\nz',
        <_Edit>[
          _edit(38, 0, 'x[^2]\n\n[^2]:'),
          _edit(45, 3, '- a\n\n  b'),
          _edit(55, 0, '\n'),
          _edit(34, 4, '\n\n'),
        ],
        _options(),
      );
    });
  });

  group('A block the edit leaves as it was keeps its id', () {
    /// Types three characters into [source] at the last [mark], one at a
    /// time, and expects every id to stay.
    void expectTyped(
      String source,
      String mark, {
      MarkdownHtmlTagSet tagSet = MarkdownHtmlTagSet.github,
    }) {
      final MarkdownOptions options = _options(tagSet: tagSet);
      final int at = source.lastIndexOf(mark);
      final List<_Edit> edits = <_Edit>[
        _edit(at, 0, 'x'),
        _edit(at + 1, 0, 'y'),
        _edit(at + 2, 0, 'z'),
      ];
      List<String> idsOf(MarkdownDocument document) => _idsOf(
        <MarkdownBlockNode>[...document.blocks, ...document.footnotes],
      );
      final List<String> before = idsOf(
        _engine.parse(source, options: options),
      );
      for (int count = 1; count <= edits.length; count++) {
        final MarkdownDocument edited = _expectEdits(
          source,
          edits.sublist(0, count),
          options,
        );
        expect(idsOf(edited), before, reason: 'after $count edits');
      }
    }

    const String blocks =
        'one\n\n> two\n>\n> - three\n\n- four\n- five\n\n```\nsix\n```\n\n'
        '## seven';

    // Mutation: in `_rebindChangedBlockBody`, give the blocks inside a table
    // or a definition list ids from `allocateId`.
    for (final (String kind, String open, String close)
        in <(String, String, String)>[
          ('a cell', '<table><tr><td>', '</td></tr></table>'),
          (
            'a header cell',
            '<table><tr><th>',
            '</th></tr><tr><td>\n\nz\n\n</td></tr></table>',
          ),
          (
            'the second of two cells',
            '<table><tr><td>\n\none\n\nz\n\n</td><td>',
            '</td></tr></table>',
          ),
          (
            'a caption',
            '<table><caption>',
            '</caption><tr><td>z</td></tr></table>',
          ),
          ('a definition', '<dl><dt>t</dt><dd>', '</dd></dl>'),
        ]) {
      for (final String mark in <String>['one', 'three', 'five', 'six']) {
        test('typing at "$mark" in $kind', () {
          expectTyped(
            '$open\n\n$blocks\n\n$close\n\nlast',
            mark,
            // The engine's set alone keeps a caption in its table.
            tagSet: kind == 'a caption'
                ? MarkdownHtmlTagSet.engine
                : MarkdownHtmlTagSet.github,
          );
        });
      }
    }

    // Mutation: in `_pairNestedBlockLists`, pair the blocks of each list of
    // the two tables by its place alone.
    test('where a row is written before the others', () {
      String row(String text) => '<tr><td>\n\n$text\n\n- $text\n\n</td></tr>';
      final String source = '<table>\n${row('a')}\n${row('b')}\n</table>';
      List<String> idsAt(MarkdownDocument document, String text) => <String>[
        for (final String id in _textIds(document.blocks))
          if (id.startsWith('$text ')) id,
      ];
      final MarkdownDocument before = _engine.parse(
        source,
        options: _options(),
      );
      final MarkdownDocument after = _expectEdits(source, <_Edit>[
        _edit(8, 0, '${row('new')}\n'),
      ], _options());
      for (final String text in <String>['a', 'b']) {
        expect(idsAt(before, text), hasLength(3));
        expect(idsAt(after, text), idsAt(before, text));
      }
    });

    // Mutation: in `reconcileFallbackWindow`, pass over a definition whose
    // label is carried whatever the fold made of it.
    for (final (String open, String close) in <(String, String)>[
      ('<details><summary>s</summary>', '</details>'),
      ('<div>', '</div>'),
    ]) {
      final String source =
          'Text[^1] and[^2].\n\n[^1]: note\n\n    $open\n\n    body\n\n'
          '    $close\n\n[^2]: other\n\n    more\n\n[u]: /link\n';
      for (final String mark in <String>[' and', 'other', 'link', 'body']) {
        test('typing at "$mark" with $open in a footnote', () {
          expectTyped(source, mark);
        });
      }
    }

    // Mutation: in `reconcileFallbackWindow`, give the blocks of a definition
    // none of whose blocks is as it was ids from `allocateFreshId`.
    for (final (String name, String source) in <(String, String)>[
      (
        'a <details> that is a whole footnote',
        'Text[^1].\n\n[^1]: <details><summary>s</summary>\n\n    body\n\n'
            '    </details>\n',
      ),
      ('a footnote of one paragraph', 'Text[^1].\n\n[^1]: body\n'),
      ('a footnote no reference names', 'Text.\n\n[^1]: body\n'),
    ]) {
      test('typing in $name', () {
        expectTyped(source, 'body');
      });
    }

    // Mutation: in `_matchPrefixSuffixHash`, take a pair that differs in the
    // slugs of its headings alone as unmatched.
    group('though an edited heading numbers its anchor anew', () {
      final MarkdownOptions github = _options().copyWith(
        headingSlugStyle: MarkdownSlugStyle.github,
      );
      for (final (String block, MarkdownOptions options)
          in <(String, MarkdownOptions)>[
            ('# a', const MarkdownOptions()),
            ('> # a', const MarkdownOptions()),
            ('- # a\n- b', const MarkdownOptions()),
            ('# a', _options()),
            ('<h2>a</h2>', _options()),
            ('<div>\n\n- # a\n\n</div>', _options()),
            ('<details>\n\n# a\n\n</details>', github),
          ]) {
        test('$block, ${options.resolveHtml}', () {
          final String source = '# ab\n\nz\n\n$block\n\n$block';
          // Two headings of one text come before the rest, then one.
          final MarkdownDocument before = _engine.parse(
            source,
            options: options,
          );
          final MarkdownDocument fewer = _expectEdits(source, <_Edit>[
            _edit(3, 1, ''),
          ], options);
          final MarkdownDocument more = _expectEdits(source, <_Edit>[
            _edit(3, 1, ''),
            _edit(3, 0, 'b'),
          ], options);
          // The edit reaches the blocks after its own too.
          final MarkdownDocument wide = _expectEdits(source, <_Edit>[
            _edit(3, 4, '\n\ny'),
          ], options);
          final List<String> rest = _idsOf(before.blocks.sublist(2));
          expect(_idsOf(fewer.blocks.sublist(2)), rest);
          expect(_idsOf(more.blocks.sublist(2)), rest);
          expect(_idsOf(wide.blocks.sublist(2)), rest);
          expect(
            _idsOf(
              reconcileBlockIds(
                before,
                _engine.parse(source.replaceRange(3, 4, ''), options: options),
              ).blocks.sublist(2),
            ),
            rest,
          );
        });
      }
    });

    // Mutation: in `_matchPrefixSuffixHash`, take `edit` as null.
    group('and not one the edit made equal to it', () {
      for (final (String source, _Edit edit, MarkdownOptions options)
          in <(String, _Edit, MarkdownOptions)>[
            ('[1]:l>\n\n><e>', _edit(5, 0, '\n'), _options()),
            (
              '<ul>\n\n**a** `b`\n\n**a** `b`',
              _edit(15, 0, '\n:'),
              _options(blockDepth: 1),
            ),
            (
              '\n<l>\n\n***<n>',
              _edit(0, 2, '***<'),
              _options(blockDepth: 3, inlineDepth: 2),
            ),
            // The edit takes the first of two equal paragraphs away.
            ('<b>\n\na\n\na', _edit(4, 3, ''), _options()),
          ]) {
        test(Uri.encodeFull(source), () {
          final MarkdownDocument before = _engine.parse(
            source,
            options: options,
          );
          final MarkdownDocument after = _expectEdits(source, <_Edit>[
            edit,
          ], options);
          expect(after.blocks.last.blockId, before.blocks.last.blockId);
        });
      }
    });

    // Mutation: in `findPrevBlockAt`, answer the block found first.
    test('where an empty one starts at the same place', () {
      _expectEdits('t\n\n:<div></div>\n<div\n\n```\n```\n[]:', <_Edit>[
        _edit(31, 0, '<dd>'),
      ], _options(blockDepth: 2, inlineDepth: 1));
    });

    // Mutation: in `_resolveDirtyWindow`, leave out `edit`.
    test('where an empty one goes on after the edit', () {
      const String source = '<<div></div>\n';
      final MarkdownDocument before = _engine.parse(
        source,
        options: _options(),
      );
      final MarkdownDocument after = _expectEdits(source, <_Edit>[
        _edit(12, 0, '</p>'),
      ], _options());
      expect(after.blocks.last.blockId, before.blocks.last.blockId);
    });

    // Mutation: in `reconcileFallbackWindow`, match a section with blocks
    // after it as any other block.
    test('in a footnote section content comes to follow', () {
      for (final (String source, String insert) in <(String, String)>[
        ('<table>\n\n[^1]\n[^1]:<details><table>', '>'),
        ('<summary>\n\n[^2]\n[^2]:<figure></summary>', 'a'),
      ]) {
        final MarkdownDocument before = _engine.parse(
          source,
          options: _options(),
        );
        final MarkdownDocument after = _expectEdits(source, <_Edit>[
          _edit(source.length, 0, insert),
        ], _options());
        expect(after.blocks.last, isNot(isA<FootnoteSectionNode>()));
        expect(
          _idsOf(after.blocks.whereType<FootnoteSectionNode>().toList()),
          _idsOf(before.blocks.whereType<FootnoteSectionNode>().toList()),
        );
      }
    });

    // Mutation: in `_resolveTable`, answer `resolved` without the previous
    // ids of its cells' blocks.
    test('in a cell of a table an edit changed before', () {
      _expectEdits('|\n-|\n\n[^2]:', <_Edit>[
        _edit(5, 0, 't<p>'),
        _edit(15, 0, '\n'),
      ], _options(blockDepth: 1));
    });

    // Mutation: in `reconcileFallbackWindow`, pair a definition whose content
    // differs on content evidence alone.
    test('in a footnote an element left open before it reaches', () {
      const String source =
          'Text[^1].\n\nq <b>r</b>\n\n[^1]: <div>\n\n    body\n\n    </div>\n';
      final MarkdownDocument edited = _expectEdits(source, <_Edit>[
        _edit(source.indexOf('</b>'), 4, ''),
      ], _options());
      expect(
        _idsOf(edited.blocks),
        _idsOf(_engine.parse(source, options: _options()).blocks),
      );
    });
  });

  group('No two blocks hold one id', () {
    // Mutation: in `_ownDirtyId`, answer the id as it is.
    test('in the cells of a table written again', () {
      _expectEdits('|\n-|\nb<details>', <_Edit>[_edit(15, 0, '>')], _options());
    });

    // Mutation: in `_unfreezeOpenList`, leave the tail's ids where they are.
    test('in a list and a footnote streamed after it', () {
      _expectStreamed(
        '1.\n2. [^2]\n[^2]:',
        const MarkdownOptions(smartPunctuation: false),
        size: 7,
      );
    });
  });

  group('An edited heading keeps what HTML gave it', () {
    // Mutation: in `_finishDocument`, give the footnotes the resolver built.
    test('its anchor, where it is split in a footnote', () {
      final MarkdownDocument edited = _expectEdits('[^2]\n[^2]:z', <_Edit>[
        _edit(10, 0, '# <li>'),
        _edit(17, 0, 'y'),
      ], _options());
      expect(edited.outline.single.slug, 'zy');
      expect(edited.toHtml(), contains('<h1 id="user-content-zy"><li>zy'));
      final FootnoteSectionNode section =
          edited.blocks.last as FootnoteSectionNode;
      expect(edited.footnotes.single, same(section.definitions.single));
    });

    // Mutation: in `_withHeldSlug`, leave out `carryRunAttachment`.
    test('an empty element at its end, where its anchor is numbered', () {
      const String source = '<i>\na\n\n# a\n</i>\n\n># a';
      final MarkdownDocument edited = _expectEdits(source, <_Edit>[
        _edit(source.length, 0, '<summary>'),
      ], _options());
      expect(
        edited.toHtml(),
        contains('<h1 id="user-content-a-1">a<summary></summary></h1>'),
      );
    });
  });

  // Mutation: in `_spanForLiteralRange`, read the line of an empty block from
  // where it starts alone.
  test('An empty block at the end of a quote is on its last line', () {
    final MarkdownDocument edited = _expectEdits('<b>*\n>a<h2>\n', <_Edit>[
      _edit(12, 0, '#'),
    ], _options(blockDepth: 2, inlineDepth: 1));
    final MarkdownBlockNode quote = edited.blocks[1];
    expect(quote.span.endLine, 2);
    expect(childBlockListsOf(quote).single.last.span.endLine, 2);
  });

  // Mutation: in `_isBlock`, answer `identical(a, b)`.
  group('A container an edit moves ends where it did', () {
    for (final (String source, _Edit edit) in <(String, _Edit)>[
      ('<figure>\n\n>a\n>', _edit(8, 0, '|')),
      ('l>\n\n>-\n>', _edit(0, 0, '<')),
      ('ot\n\n>a</y>\n>', _edit(0, 2, '<e>')),
    ]) {
      test(Uri.encodeFull(source), () {
        _expectEdits(source, <_Edit>[edit], _options());
      });
    }
  });

  // Mutation: in `HtmlRunBuilderState.sameAs`, leave out `textOrigins`.
  test('An item whose text joins that before it is no block of its own', () {
    _expectEdits('<select>\n\n<details>y\n\n- z', <_Edit>[
      _edit(19, 0, '\n\n'),
    ], _options());
  });

  // Mutation: in `_rebindMatchedBlockBody`, answer `prev` whatever the blocks
  // an HTML block gathers are.
  test('A block inside an HTML block ends where the edit moved its end', () {
    _expectEdits('><table><td>\n# </table>', <_Edit>[
      _edit(23, 0, '\n'),
    ], _options());
    _expectEdits('[^1]:n<figure>a<l>\n\n[^1]<details>', <_Edit>[
      _edit(33, 0, '<a>'),
    ], _options());
  });

  // Mutation: in `_definitionsAfter`, read from the end of the last block.
  test('A tag a paragraph ends with is no block before a definition', () {
    for (final String definition in <String>['[^1]:', '[x]: /u', '*[x]: y']) {
      _expectStreamed('a<p>\n</n>\n\n$definition', _options());
    }
  });

  // Mutation: in `_rawTreeMatchesBlock`, match a paragraph whatever context
  // it inherits.
  test('A paragraph is no part HTML split from the one before it', () {
    _expectEdits('<table>\n\n[<dd>]:', <_Edit>[
      _edit(14, 0, '\n\n'),
    ], _options(blockDepth: 1));
  });

  // Mutation: in `_foldSection`, collect the definitions of no element
  // inside an inline one.
  test('The definitions an inline element was left open before are blocks', () {
    const String source = '<i>[^2]\n[^2]:c<hr>[^1]\n[^1]:';
    int definitionsOf(MarkdownDocument document) => document.blocks
        .whereType<FootnoteSectionNode>()
        .single
        .definitions
        .length;
    expect(definitionsOf(_engine.parse(source, options: _options())), 2);
    final MarkdownDocument edited = _expectEdits(source, <_Edit>[
      _edit(source.length, 0, '</i>'),
    ], _options());
    expect(definitionsOf(edited), 2);
  });

  // Mutation: in `_headingInputs`, leave out the count of the active texts.
  test('An empty heading numbers the one of a footnote before it', () {
    for (final MarkdownOptions options in <MarkdownOptions>[
      const MarkdownOptions(),
      _options(),
    ]) {
      _expectStreamed('[^1]\n\n[^1]: #\n\n#', options);
      _expectStreamed('[^1]\n\n[^1]: # a<h3>\n #', options);
    }
  });

  // Mutation: in `_appendDefinitionList`, end a group where the last node of
  // its last definition does.
  test('A definition group ends where its last block does', () {
    final MarkdownDocument document = _engine.parse(
      't\n: <code>\n',
      options: _options(),
    );
    final DefinitionListNode list = document.blocks.first as DefinitionListNode;
    for (final MarkdownBlockNode block
        in list.groups.single.definitions.single) {
      expect(
        block.span.endOffset,
        lessThanOrEqualTo(list.groups.single.span.endOffset),
      );
    }
  });

  group('A heading inline content takes in is numbered among the others', () {
    // Mutations: in `_absorbHeadings`, record no heading; in
    // `IncrementalMarkdownParser`, leave `absorbsHeadings` out of
    // `headingsChanged`.
    for (final (String name, String open, String close)
        in <(String, String, String)>[
          ('a summary', '<details><summary>', '</summary></details>'),
          ('a caption', '<figure><figcaption>', '</figcaption></figure>'),
          ('a term', '<dl><dt>', '</dt><dd>d</dd></dl>'),
          ('preformatted text', 'a<pre>', '</pre>'),
        ]) {
      // GitHub drops a figure and its caption.
      final MarkdownOptions options = _options(
        tagSet: MarkdownHtmlTagSet.engine,
      );
      const String inner = '# a\n\n> # a\n\n# a';
      test('in $name', () {
        final String source = '# a\n\n$open\n\n$inner\n\n$close\n\n# a\n';
        final int at = source.indexOf(inner);
        for (final _Edit edit in <_Edit>[
          _edit(source.length, 0, 'z'),
          _edit(3, 0, 'b'),
          _edit(0, 3, 'z'),
          _edit(at + 3, 0, 'b'),
          _edit(at + inner.length, 0, 'b'),
          _edit(at, 5, ''),
          _edit(at, 0, '# a\n\n'),
          _edit(source.indexOf(close), 0, '<h2>a</h2>\n\n'),
        ]) {
          final MarkdownDocument edited = _expectEdits(source, <_Edit>[
            edit,
            _edit(0, 0, '# a\n\n'),
            _edit(0, 5, ''),
          ], options);
          expect(
            edited.toHtml(),
            contains(RegExp(r'<[a-z]+>$').firstMatch(open)![0]),
          );
          final List<String?> anchors = RegExp('id="([^"]*)"')
              .allMatches(edited.toHtml())
              .map((RegExpMatch match) => match[1])
              .toList();
          expect(anchors.toSet(), hasLength(anchors.length));
        }
        _expectStreamed(source, options);
      });
    }

    // Mutations: in `_absorbedByNode`, give every heading to the last node, or
    // the first.
    test('in the node that holds it', () {
      for (final String source in <String>[
        '<details><summary>\n\n# a\n</details>a\n\n#\n#a',
        '<details><summary>\n\n#\n</details>a\n\n#\n#',
        '<b>a\n\na<pre>[^1]\n[^1]:# a\n# a',
      ]) {
        _expectStreamed(source, _options());
        _expectStreamed(source, _options(), size: 2);
        _expectStreamed(source, _options(), size: 7);
      }
    });

    // Mutation: in `windowHeadingsDiffer`, pass over the headings inline
    // content took in.
    test('as an edit turns it into a block', () {
      _expectEdits('<details><summary>\n\n# a\n\n</details>\n\n# a', <_Edit>[
        _edit(19, 0, '<hr>'),
      ], _options());
    });

    // Mutation: in `IncrementalMarkdownParser`, leave out what the fold says
    // of the headings it took in.
    test('as an edit moves text into an HTML heading', () {
      _expectEdits('>\n\na<pre>\n<h2>a<h\n\n# a', <_Edit>[
        _edit(0, 0, '</figcaption></figure>'),
      ], const MarkdownOptions.github());
    });

    // Mutation: in `_absorbHeadings`, let the unit record a memo.
    test('and by the unit of the stream that holds it', () {
      _expectStreamed(
        '</dt><dd>\n\nb\n\n<details><summary>\n\n# a\n\n</summary>\n\nb\n\n'
        '</details>\n\n</b>\n\n<summary>\n\n<h2>a</h2>',
        _options(),
      );
    });

    // Mutations: the two above.
    test('in a summary left open', () {
      const String source = '<details><summary>\n\n# a\n\n# a';
      final MarkdownDocument edited = _expectEdits(source, <_Edit>[
        _edit(source.length, 0, '!'),
      ], _options());
      expect(edited.toHtml(), contains('id="user-content-a-1"'));
      _expectStreamed(source, _options());
    });

    // Mutation: in `_withHeldSlugs`, answer an HTML block as it is recorded.
    test('and so is one in an HTML block the run holds whole', () {
      final MarkdownDocument edited = _expectEdits('<h3>a</h3>>\n\n>', <_Edit>[
        _edit(14, 0, '<h3>a</h3>'),
      ], _options());
      expect(edited.toHtml(), contains('id="user-content-a-1"'));
    });

    // Mutation: in `_AbsorbedHeadingWalk.visitBefore`, visit none.
    test('in the order of the source', () {
      const String source =
          '<details>\n\n# a\n\n<summary>\n\n# a\n\n</summary>\n\n# a\n';
      final MarkdownDocument edited = _expectEdits(source, <_Edit>[
        _edit(source.length, 0, '\nz'),
      ], _options());
      expect(
        RegExp(
          'user-content-([^"]*)"',
        ).allMatches(edited.toHtml()).map((RegExpMatch match) => match[1]),
        <String>['a', 'a-1', 'a-2'],
      );
      expect(
        edited.outline.map((MarkdownOutlineItem item) => item.slug),
        <String>['a', 'a-2'],
      );
    });

    // Mutation: in `_absorbHeadings`, pass over a heading of HTML without
    // setting `_absorbsHeadings`.
    test('and one written in HTML is not', () {
      const String source =
          '# a\n\n<details><summary>\n\n<h2>a</h2>\n\n</summary></details>'
          '\n\n# a';
      _expectEdits(source, <_Edit>[
        _edit(3, 0, 'b'),
        _edit(source.length + 1, 0, '\n\n# a'),
      ], _options());
    });

    // Mutations: that of the test above with a depth bound dropping it, and
    // in `IncrementalMarkdownParser`, the one of the first tests here.
    test('where an edit before it opens the element that takes it in', () {
      _expectEdits('<details\n\n# a\n\na<summary>\n# a', <_Edit>[
        _edit(9, 0, '>'),
      ], _options(blockDepth: 2, inlineDepth: 1));
    });

    // Mutation: in `_feedMarkdownStartTag`, leave `droppedHeadings` unset.
    test('and one a depth bound drops is not', () {
      const String source = '<table>\n\nt\n: # a\n# a';
      _expectEdits(source, <_Edit>[
        _edit(source.length, 0, '\n'),
      ], _options(blockDepth: 1));
    });
  });

  group('A definition that starts with an HTML tag is read as HTML', () {
    // Mutation: in `_parseDefinitionBody`, leave `_anyHoldsHtmlBlock` as it
    // is.
    for (final String source in <String>[
      'term\n: <b>',
      'term\n: <p>x\n\nnext',
      'term\n: <div>x</div>\n\nnext',
      'term\n: a\n\n    - <b>x\n\nnext',
    ]) {
      final String name = Uri.encodeFull(source);
      test('as it is streamed, $name', () {
        _expectStreamed(source, _options());
      });
    }

    // Mutation: the one above.
    test('as it is edited', () {
      _expectEdits('><t>\n\nt\n: <p>', <_Edit>[
        _edit(13, 0, 'a'),
        _edit(14, 0, '\n\nb'),
      ], _options());
    });

    // Mutation: the one above.
    test('whatever else the document holds', () {
      String listOf(String source) {
        final String html = _engine.parse(source, options: _options()).toHtml();
        return html.substring(
          html.indexOf('<dl>'),
          html.indexOf('</dl>') + '</dl>'.length,
        );
      }

      const String list = 'term\n: <p>x\n\nnext';
      expect(listOf(list), listOf('<div>y</div>\n\n$list'));
    });
  });

  // Mutation: in `writeBackFoldBlocks`, read every block of the Markdown
  // layer that keeps its ids, inside a run or not.
  test('Blocks outside every run are not read for the ids inside one', () {
    int readsAt(int quotes) {
      final String above = '> b\n\n' * quotes;
      final (MarkdownDocument _, int reads) = countBlockIdReads(
        () => _expectEdits('$above- a\n\n<div>\n\n> # a\n\n<i>', <_Edit>[
          _edit(above.length + 4, 0, '\n\na\n\n'),
        ], _options()),
      );
      return reads;
    }

    final int few = readsAt(10);
    expect(few, greaterThan(0));
    expect(readsAt(40), few);
  });

  // Mutations: any of those the tests above name.
  //
  group('A block split at a tag in it has ids of its own', () {
    // Mutation: in `_giveBackWindowBlockId`, rename the first block alone.
    for (final (String source, String insert) in <(String, String)>[
      ('p\n\na<div>b</div>\n\nend\n', 'x<hr>y\n\n'),
      ('p\n\na<details><summary>s</summary>b</details>\n\nend\n', 'x<hr>y\n\n'),
      ('p\n\n# a<hr>b\n\nend\n', '# x<hr>y\n\n'),
    ]) {
      test('once another is written before ${Uri.encodeFull(source)}', () {
        _expectEdits(source, <_Edit>[_edit(3, 0, insert)], _options());
      });
    }
  });

  group('A stream that leaves an element open gives what follows', () {
    // Mutation: in `settledFoldCount`, hold back a node of white space.
    test('though the line between two blocks of a code element is text', () {
      for (final String source in <String>[
        'a <code>\n\n<table><tr><td>x</td></tr></table>\n\nmore text\n\nend',
        'a <code>\n\n<ul><li>x</li></ul>\n\nc',
        '<b>a\n\n<code>\n\n<table>',
        '<code>a\n\n<i>\n\n<ul>',
      ]) {
        _expectStreamed(source, _options());
      }
      _expectStreamed(
        '<code>a\n\n<e>\n\n<dl>',
        _options(tagSet: MarkdownHtmlTagSet.engine),
      );
    });

    // Mutation: in `leafStandsWhole`'s rule, leave out
    // `_holdsForeignElement`.
    test('though the paragraph after it holds a tag that ends it', () {
      for (final (MarkdownHtmlTagSet tagSet, String tail)
          in <(MarkdownHtmlTagSet, String)>[
            (MarkdownHtmlTagSet.github, 'math><summary>'),
            (MarkdownHtmlTagSet.github, 'svg><title><summary>'),
            (MarkdownHtmlTagSet.engine, 'math><figcaption>'),
          ]) {
        final MarkdownOptions options = _options(tagSet: tagSet);
        _expectChunks(<String>['<i>\n\n<', tail], options);
        _expectStreamed('<i>\n\n<$tail', options);
      }
    });

    // Mutation: in `_spanForLiteralRange`, read the line of an empty block
    // from where it starts.
    test('and an empty block in it on the line it ends', () {
      _expectChunks(<String>[
        '<dd><div>\n\n[^1]:\n[^1]</div>\n\n',
        '[',
        '^1]:',
      ], _options());
    });
  });

  group('Where a budget stops the HTML', () {
    // Mutation: in `convertFoldRunTree`, leave out `_recordOmittedHeadings`.
    for (final (String name, String source, _Edit edit, MarkdownOptions options)
        in <(String, String, _Edit, MarkdownOptions)>[
          (
            'maxHtmlBlocks',
            'x<hr>|\n\n# a',
            _edit(0, 0, '# a\n<u>'),
            _options(blocks: 2),
          ),
          (
            'maxHtmlInlines',
            '# a\n<p>a<ul><\n\n',
            _edit(15, 0, '# a'),
            _options(inlines: 1),
          ),
          (
            'the default budgets',
            'w\n\n${'a<hr>b\n\n' * 400}# Notes\n\nend\n',
            _edit(0, 0, '# Notes\n\nw<i>\n\n'),
            _options(),
          ),
        ]) {
      test('the headings past it are numbered, $name', () {
        final MarkdownDocument edited = _expectEdits(source, <_Edit>[
          edit,
        ], options);
        final List<String?> anchors = RegExp(
          'id="([^"]*)"',
        ).allMatches(edited.toHtml()).map((RegExpMatch m) => m[1]).toList();
        expect(anchors, hasLength(2));
        expect(anchors.toSet(), hasLength(2));
      });
    }

    // Mutation: where each budget leaves content out, leave out
    // `_absorbHeadings`: in `_appendList` for an item and for the content after
    // it, in `_convertStandaloneListItem`, and in `_convertTable` for a row and
    // for a cell past the last column.
    for (final (String name, String source, MarkdownOptions options)
        in <(String, String, MarkdownOptions)>[
          (
            'an item past maxHtmlListItems',
            '<ul><li>x</li><li>\n\n# a\n\n</li></ul>',
            _options(listItems: 1),
          ),
          (
            'content after an item past maxHtmlListItems',
            '<ul><li>x</li><li>y</li>\n\n# a\n\n</ul>',
            _options(listItems: 1),
          ),
          (
            'an item past maxHtmlListItems in no list',
            '<li>x</li><li>\n\n# a\n\n</li>',
            _options(listItems: 1),
          ),
          (
            'a row past maxHtmlTableRows',
            '<table><tr><td>x</td></tr><tr><td>\n\n# a\n\n</td></tr></table>',
            _options(tableRows: 1),
          ),
          (
            'a row of a section past maxHtmlTableRows',
            '<table><tr><td>x</td></tr><tfoot><tr><td>\n\n# a\n\n'
                '</td></tr></tfoot></table>',
            _options(tableRows: 1),
          ),
          (
            'a cell past maxHtmlTableColumns',
            '<table><tr><td>x</td><td>\n\n# a\n\n</td></tr></table>',
            _options(tableColumns: 1),
          ),
          (
            'a cell past the default columns',
            '<table><tr>'
                '${'<td>x</td>' * MarkdownBudgets.defaultMaxHtmlTableColumns}'
                '<td>\n\n# a\n\n</td></tr></table>',
            _options(),
          ),
        ]) {
      test('the heading in $name is numbered', () {
        const String heading = '# a\n\n';
        final String text = 'z\n\n$source\n\nend';
        final MarkdownDocument inserted = _expectEdits(text, <_Edit>[
          _edit(0, 0, heading),
        ], options);
        expect(inserted.toHtml(), contains('id="user-content-a-1"'));
        final MarkdownDocument deleted = _expectEdits('$heading$text', <_Edit>[
          _edit(0, heading.length, ''),
        ], options);
        expect(deleted.toHtml(), isNot(contains('id="user-content-a-1"')));
        _expectStreamed('$heading$text', options, size: 7);
      });
    }

    // Mutation: in `_SpansByOffset.firstHolding`, leave a block whose span
    // ends before the offset among those taken up, and go on to the next.
    test('the headings past it are placed in time linear in the run', () {
      for (final String Function(int) source in <String Function(int)>[
        (int n) => '<b>\n\n${'# same\n\n' * n}',
        (int n) => '<b>\n\n${'# same\n\npara *x* `c`\n\n' * n}',
        // The paragraphs go before the table, which the budget leaves out.
        (int n) =>
            '<b>\n\n<table>\n\nx\n\n<tr><td>\n\n${'# same\n\n' * n}</td></tr>\n\n'
            '${'y\n\n' * n}</table>',
      ]) {
        int read(int n) => countAbsorbedNodeReads(
          () => _engine.parse(source(n), options: _options(inlines: n ~/ 2)),
        ).$2;

        final int few = read(100);
        expect(few, greaterThan(0));
        expect(read(400), lessThan(5 * few));
      }
    });

    // Mutation: in `_SpansByOffset`, leave the blocks in the order they stand.
    test('a heading in a table is numbered there after text put before it', () {
      final MarkdownDocument edited = _expectEdits(
        'z\n\n<b>\n\n<table><tr><td><details><summary>\n\n# a\n\n</summary></details>'
        '</td></tr>\n\nb\n\n</table>\n\n# a\n\nend',
        <_Edit>[_edit(0, 0, '# a\n\n')],
        _options(),
      );
      expect(
        RegExp(
          'id="([^"]*)"',
        ).allMatches(edited.toHtml()).map((RegExpMatch m) => m[1]),
        <String>['user-content-a', 'user-content-a-1', 'user-content-a-2'],
      );
    });

    // Mutation: in `convertFoldRunTree`, leave out `_standsFor` round the copy
    // of the last block.
    test('a split heading keeps its anchor', () {
      const String source = '# <li>b<b>';
      final MarkdownOptions options = _options(blocks: 2);
      _expectChunks(<String>[source], options);
      _expectStreamed(source, options);
      final HeadingNode heading =
          _engine.parse(source, options: options).blocks.first as HeadingNode;
      expect(heading.slug, 'b');
    });

    // Mutation: in `_absorbedByNode`, treat a heading of the footnote section
    // as one of the blocks it was written between.
    test('a footnote heading past it is numbered with its section', () {
      _expectStreamed(
        '<b>\n]\n\n[^1]:#\n</b>\n\n<b>[^1]\n\n<details>><div>\n\n#',
        _options(blocks: 3),
      );
    });

    // Mutation: in `_foldUnitFromMemo`, leave the items of the unit out of the
    // count.
    test('a list item past maxHtmlListItems is left out', () {
      final MarkdownOptions options = _options(listItems: 1);
      _expectChunks(<String>['</table>#<li><li>\n\n*', 'c'], options);
      _expectEdits('<li><li>\n\n\n\n1', <_Edit>[
        _edit(10, 2, '<option>- [ ] 1. a\n'),
        _edit(17, 1, ''),
      ], options);
    });

    // Mutations: in `_itemsFit`, answer `true`; there, ask for room alone
    // where the budget refused an item.
    test('a list takes the items the lists before it leave room for', () {
      const String text = 'aaaaaaaaaaaaaaaaaaa';
      const String list = '<ul><li>y</li></ul>';
      const String rest =
          '\n\n<ul><li>x</li></ul>\n\nb\n\n<ul><li>x</li></ul>\n\nend\n';
      final MarkdownOptions options = _options(listItems: 2);
      _expectEdits('<b>\n\n$text$rest', <_Edit>[
        _edit(5, text.length, list),
      ], options);
      _expectEdits('<b>\n\n$list$rest', <_Edit>[
        _edit(5, list.length, text),
      ], options);
    });
  });

  group('An item of a list keeps its ids', () {
    List<List<String>> itemIds(MarkdownDocument document) => <List<String>>[
      for (final ListItemNode item
          in (document.blocks.single as ListNode).items)
        _idsOf(<MarkdownBlockNode>[item]),
    ];

    MarkdownDocument edited(MarkdownDocument before, _Edit edit) =>
        const IncrementalMarkdownParser()
            .parseIncremental(
              before.source.replaceRange(
                edit.at,
                edit.at + edit.length,
                edit.insert,
              ),
              previousDocument: before,
              editStartOffset: edit.at,
              editOldEndOffset: edit.at + edit.length,
              editNewEndOffset: edit.at + edit.insert.length,
              options: before.options,
            )
            .document;

    for (final MarkdownOptions options in <MarkdownOptions>[
      _options(),
      const MarkdownOptions(),
    ]) {
      // Mutation: in `_planUnmatchedListReconciliation`, pass the matcher no
      // edit.
      test('as an equal one comes or goes, ${options.resolveHtml}', () {
        for (final String item in <String>[
          '- a\n',
          '- <details><summary>s</summary>\n\n  a\n\n  </details>\n',
        ]) {
          final MarkdownDocument two = _engine.parse(
            '$item$item- b\n',
            options: options,
          );
          expect(
            itemIds(edited(two, _edit(0, item.length, ''))),
            itemIds(two).sublist(1),
          );
          expect(
            itemIds(edited(two, _edit(0, 0, item))).sublist(1),
            itemIds(two),
          );
        }
      });

      // Mutation: in the pool of leftover items, match an item that is paired
      // with the one it is the changed version of.
      test('as its heading is numbered anew, ${options.resolveHtml}', () {
        final MarkdownDocument two = _engine.parse(
          '- # a\n- # a\n- b\n',
          options: options,
        );
        expect(itemIds(edited(two, _edit(0, 6, ''))), itemIds(two).sublist(1));
      });

      // Mutation: in `_planChildBlocks`, pass the matcher no edit.
      test('with the blocks inside it, ${options.resolveHtml}', () {
        final MarkdownDocument before = _engine.parse(
          '> a\n>\n> a\n>\n> b\n',
          options: options,
        );
        final List<String> ids = _idsOf(before.blocks);
        expect(_idsOf(edited(before, _edit(0, 6, '')).blocks), <String>[
          ids.first,
          ...ids.skip(2),
        ]);
      });
    }
  });

  // Mutation: in `reconcileFallbackWindow`, keep a section paired on its own
  // among the blocks of the previous window.
  test('A block after a footnote section keeps its id', () {
    const String source = '<div>x</div>\n\n[^2]\n[^2]:<code>\n<div>x</div>b';
    final MarkdownDocument before = _engine.parse(source, options: _options());
    final MarkdownDocument after = _expectEdits(source, <_Edit>[
      _edit(6, 0, '\n\n'),
    ], _options());
    expect(
      _idsOf(<MarkdownBlockNode>[after.blocks[2]]),
      _idsOf(<MarkdownBlockNode>[before.blocks[2]]),
    );
  });

  // Mutation: in `_foldUnitFromMemo`, note no part over the added line feed.
  test('An HTML block that ends the text ends without a line end', () {
    _expectEdits('<l>\n\n/\n\n<p>', <_Edit>[_edit(5, 1, '')], _options());
    _expectEdits('<c>\n\n\n\n<p>', <_Edit>[_edit(5, 0, 't')], _options());
  });

  // Mutation: in `rebuildContainerBlock`, read a quote's blocks as they are
  // stored.
  test('The outline follows a heading two edits move', () {
    final MarkdownDocument edited = _expectEdits(
      '# <b></b>a\n\n<ul><li>\n\n> # a\n\n</figcaption></figure>',
      <_Edit>[_edit(0, 6, '# a\n\n'), _edit(50, 0, '>')],
      _options(),
    );
    expect(edited.outline.last.span.startOffset, 21);
    expect(edited.outline.last.line, 7);
  });

  // Mutation: in `HtmlRunBuilderState.sameAs`, leave out `_pendingInline`.
  group('The content after a closed inline element starts anew', () {
    for (final (String source, _Edit edit) in <(String, _Edit)>[
      ('<b>\n\n<h>a</h>\n\n</b>\n\n<b>', _edit(7, 0, '/l')),
      ('<b><\n<details>\n\n</details>\n\n</b>\n\n<e>', _edit(16, 0, 'a')),
      (
        '<b>\n\n<details><dt></details>\n\nd\n\n</b>\n\n<n><\n',
        _edit(28, 0, 'a'),
      ),
    ]) {
      test(Uri.encodeFull(source), () {
        _expectEdits(source, <_Edit>[edit], _options());
      });
    }
  });

  // Mutation: in `_drawsInline`, read the children from the first each time.
  test('A parse reads the blocks of an element left open once', () {
    int checks(String open, int blocks) => countInlineDrawChecks(
      () => _engine.parse(
        '$open\n\n${'a *b*\n\n- c\n\n' * blocks}',
        options: _options(),
      ),
    ).$2;

    for (final String open in <String>['<b>', '<b><i>', '<b>\n\n</i>']) {
      final int few = checks(open, 50);
      expect(few, greaterThan(0));
      expect(checks(open, 200), lessThan(5 * few), reason: open);
    }
  });

  group('The work of an edit does not grow with the document', () {
    // Mutations: in `IncrementalMarkdownParser`, count every document that
    // holds a heading in a summary as changed; in `windowHeadingsDiffer`,
    // ignore what the previous node held.
    test('where a summary holds a heading', () {
      int numbered(String prefix, int headings, _Edit edit) {
        final MarkdownDocument before = _engine.parse(
          '$prefix${'# h\n\ntext\n\n' * headings}end\n',
          options: _options(),
        );
        final MarkdownDocument opened = const IncrementalMarkdownParser()
            .parseIncremental(
              before.source.replaceRange(
                edit.at,
                edit.at + edit.length,
                edit.insert,
              ),
              previousDocument: before,
              editStartOffset: edit.at,
              editOldEndOffset: edit.at + edit.length,
              editNewEndOffset: edit.at + edit.insert.length,
              options: _options(),
            )
            .document;
        final int at = opened.source.length - 1;
        final (MarkdownDocument typed, int count) = countHeadingsNumbered(
          () => const IncrementalMarkdownParser()
              .parseIncremental(
                opened.source.replaceRange(at, at, 'x'),
                previousDocument: opened,
                editStartOffset: at,
                editOldEndOffset: at,
                editNewEndOffset: at + 1,
                options: _options(),
              )
              .document,
        );
        expect(
          typed.toHtml(),
          _engine.parse(typed.source, options: _options()).toHtml(),
        );
        return count;
      }

      const String summary =
          '<details><summary>\n\n# h\n\n</summary></details>\n\n';
      for (final int headings in <int>[50, 200]) {
        expect(numbered(summary, headings, _edit(0, 0, 'z\n\n')), 0);
        expect(
          numbered(summary, headings, _edit(0, summary.length, '')),
          0,
          reason: 'after the summary is gone',
        );
      }
    });

    // Mutation: in `_absorbHeadings`, leave the unit's flag set for every unit
    // after the first that holds a heading.
    test('where a stream goes on after a heading in a summary', () {
      int conversions(int items) {
        final StreamingMarkdownController
        controller = StreamingMarkdownController(options: _options())
          ..append(
            '<div>\n\n<details><summary>\n\n# same\n\n\n\nb\n\n</details>\n\n'
            '${'- <details><summary>s</summary>\n\n  b\n\n  </details>\n\n' * items}',
          );
        controller.document;
        // The first paragraph after the list ends its last item.
        controller.append('z');
        controller.document;
        final (_, int count) = countFoldUnitConversions(() {
          for (int i = 0; i < 10; i++) {
            controller.append('z');
            controller.document;
          }
        });
        controller.dispose();
        return count;
      }

      final int few = conversions(50);
      expect(conversions(200), few);
      expect(few, lessThan(50));
    });
  });

  // Left out, as they differ for causes of their own: the anchors of a
  // definition no reference names, which the export does not write, and smart
  // punctuation, which drops the dashes of `--` from an anchor.
  group('What a full parse gives', () {
    final List<MarkdownOptions> options = <MarkdownOptions>[
      _options(),
      _options(blockDepth: 1),
      _options(blockDepth: 2, inlineDepth: 1),
      _options(tagSet: MarkdownHtmlTagSet.engine),
      const MarkdownOptions(smartPunctuation: false),
      const MarkdownOptions.github(),
      _options(blocks: 1),
      _options(blocks: 3),
      _options(inlines: 2),
      _options(listItems: 1),
      _options(tableRows: 1),
      _options(tableColumns: 1),
    ];

    /// A document of a few units, the first a tag or a block.
    String text(math.Random random) {
      final StringBuffer source = StringBuffer(
        random.nextBool() ? _pick(random, _tags) : _unit(random),
      );
      for (int i = random.nextInt(5); i >= 0; i--) {
        source
          ..write(_pick(random, _separators))
          ..write(_unit(random));
      }
      return source.toString();
    }

    test('random edits in turn give', () {
      for (int seed = 0; seed < 2400; seed++) {
        final math.Random random = math.Random(seed);
        final String source = text(random);
        // The edits stay before the last paragraph, or reach the end.
        final String first = random.nextBool() ? source : '$source\n\nz';
        int length = source.length;
        final List<_Edit> edits = <_Edit>[];
        for (int i = 0; i < 4; i++) {
          // Half the edits write after the rest, as typing does.
          final int at = length == 0 || random.nextBool()
              ? length
              : random.nextInt(length);
          final int removed = random.nextBool()
              ? 0
              : math.min(length - at, random.nextInt(8));
          final String insert = switch (random.nextInt(4)) {
            0 when length > removed => '',
            1 => _pick(random, _tags),
            2 => _pick(random, _separators),
            _ => _unit(random),
          };
          edits.add(_edit(at, removed, insert));
          length += insert.length - removed;
        }
        _expectEdits(
          first,
          edits,
          options[seed % options.length],
          reason: 'seed $seed',
        );
      }
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('random text gives as it streams', () {
      for (int seed = 0; seed < 600; seed++) {
        final math.Random random = math.Random(seed);
        _expectStreamed(
          text(random),
          options[seed % options.length],
          size: const <int>[1, 2, 7][random.nextInt(3)],
          reason: 'seed $seed',
        );
      }
    }, timeout: const Timeout(Duration(minutes: 2)));
  });
}
