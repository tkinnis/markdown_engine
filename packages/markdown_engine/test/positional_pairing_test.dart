// An edited block between unchanged neighbours keeps its blockId and takes
// its new content's contentIdentity, in the incremental parser and in
// reconcileBlockIds, at the top level and inside containers. Blocks in gaps
// of any other shape, and blocks that change kind, take fresh ids.
//
// Each test names the mutation that fails it.
import 'dart:math' show Random;

import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/ast.dart'
    show countBlockContentHashComputations, debugBlockStructuralContentEquals;
import 'package:markdown_engine/src/reconcile.dart' show maxIdGenerationInDoc;
import 'package:test/test.dart';

import '../../../tool/src/benchmark_workloads.dart'
    show buildK56DocumentFixture;

const MarkdownEngine _engine = MarkdownEngine();

/// Every block of [doc], nested ones included, in document order.
List<MarkdownBlockNode> _allBlocks(MarkdownDocument doc) {
  final List<MarkdownBlockNode> out = <MarkdownBlockNode>[];
  void walk(MarkdownBlockNode b) {
    out.add(b);
    final List<MarkdownBlockNode> children = switch (b) {
      BlockQuoteNode() => b.children,
      AlertNode() => b.children,
      ListNode() => b.items,
      ListItemNode() => b.children,
      DetailsBlockNode() => b.children,
      AlignedBlockNode() => b.children,
      FigureBlockNode() => b.children,
      FootnoteDefinitionNode() => b.children,
      FootnoteSectionNode() => b.definitions,
      DefinitionListNode() => <MarkdownBlockNode>[
        for (final DefinitionGroup g in b.groups)
          for (final List<MarkdownBlockNode> d in g.definitions) ...d,
      ],
      _ => const <MarkdownBlockNode>[],
    };
    children.forEach(walk);
  }

  doc.blocks.forEach(walk);
  return out;
}

/// One incremental key: replaces `[at, at + removed)` of [r]'s source with
/// [inserted].
IncrementalParseResult _key(
  IncrementalMarkdownParser parser,
  IncrementalParseResult r,
  int at,
  String inserted, {
  int removed = 0,
}) {
  final String src = r.document.source;
  return parser.parseIncremental(
    src.substring(0, at) + inserted + src.substring(at + removed),
    previousResult: r,
    editStartOffset: at,
    editOldEndOffset: at + removed,
    editNewEndOffset: at + inserted.length,
  );
}

void _expectPaired(MarkdownBlockNode before, MarkdownBlockNode after) {
  expect(after.runtimeType, before.runtimeType);
  expect(after.blockId, before.blockId);
  expect(identical(after.contentIdentity, before.contentIdentity), isFalse);
}

void main() {
  final IncrementalMarkdownParser parser = IncrementalMarkdownParser();

  group('the incremental parser pairs a changed block by position', () {
    // Mutations: pair with the old identity (return
    // `rebindMatchedBlock(prev, next)` for a changed leaf in
    // `pairWindowBlockParsedUnderItsId`); keep the dirty window's fresh id
    // for a changed block (return null for a changed block of the same kind
    // from `pairWindowBlockParsedUnderItsId` and the dirty block from
    // `pairSingleWindowBlock`); advance the generation on every key (return
    // `dirtyGen` for a paired leaf from `_resolveDirtyWindow`).
    test('a key in a mid-document paragraph keeps its id, takes a new '
        'identity and allocates no generation', () {
      const String src = '# Title\n\nalpha beta\n\nlast\n';
      final IncrementalParseResult r0 = parser.parseIncremental(src);
      final int gen0 = maxIdGenerationInDoc(r0.document);
      final IncrementalParseResult r1 = _key(
        parser,
        r0,
        src.indexOf(' beta'),
        'x',
      );
      expect(r1.reusedBlockCount, greaterThan(0));
      _expectPaired(r0.document.blocks[1], r1.document.blocks[1]);
      expect(r1.document.blocks[1].toPlainText(), 'alphax beta');
      expect(maxIdGenerationInDoc(r1.document), gen0);
      for (final int i in <int>[0, 2]) {
        expect(r1.document.blocks[i].blockId, r0.document.blocks[i].blockId);
      }
    });

    // Mutations: parse the window without the previous block's id (pass
    // `firstBlockId: null` from `parseIncremental`), so the paired block is a
    // copy of the parsed one; give a table a fresh id when the paragraph it
    // converts from holds the window's id (drop the `identical` test before
    // `para.blockId = _nextId()` in the block parser).
    test('a key in a leaf block between unchanged neighbours keeps the block '
        'the dirty parse built, under the previous id', () {
      final Map<String, (String, String)> cases = <String, (String, String)>{
        'paragraph': ('# Title\n\nalpha beta\n\nlast\n', ' beta'),
        'heading': ('# Title\n\n## head line\n\nlast\n', ' line'),
        'fenced code': ('# Title\n\n```\ncode\n```\n\nlast\n', 'code'),
        'table cell': (
          '# Title\n\n| a | b |\n| - | - |\n| 1 | 2 |\n\nlast\n',
          ' 2 |',
        ),
      };
      for (final MapEntry<String, (String, String)> c in cases.entries) {
        final (String src, String find) = c.value;
        final IncrementalParseResult r0 = parser.parseIncremental(src);
        final int gen0 = maxIdGenerationInDoc(r0.document);
        final IncrementalParseResult r1 = _key(
          parser,
          r0,
          src.indexOf(find),
          'x',
        );
        final MarkdownBlockNode after = r1.document.blocks[1];
        _expectPaired(r0.document.blocks[1], after);
        // A parsed block is its own identity; a copy carries its source's.
        expect(identical(after.contentIdentity, after), isTrue, reason: c.key);
        expect(maxIdGenerationInDoc(r1.document), gen0, reason: c.key);
        expect(
          r1.document.toHtml(),
          _engine.parse(r1.document.source).toHtml(),
          reason: c.key,
        );
      }
    });

    // Mutation: never advance the generation for a one-block window (return
    // `baseGen` from `_singlePairedWindow`), so the next key's dirty parse
    // reuses an id the document holds.
    test('a paired container that keeps a new nested block advances the id '
        'generation, and the next key allocates no id the document holds', () {
      const String src = 'A\n\n> one\n\nB\n';
      final IncrementalParseResult r0 = parser.parseIncremental(src);
      final int gen0 = maxIdGenerationInDoc(r0.document);
      final IncrementalParseResult r1 = _key(
        parser,
        r0,
        src.indexOf('one') + 3,
        '\n>\n> two',
      );
      final BlockQuoteNode q0 = r0.document.blocks[1] as BlockQuoteNode;
      final BlockQuoteNode q1 = r1.document.blocks[1] as BlockQuoteNode;
      _expectPaired(q0, q1);
      expect(q1.children, hasLength(2));
      expect(maxIdGenerationInDoc(r1.document), gen0 + 1);
      final IncrementalParseResult r2 = _key(
        parser,
        r1,
        r1.document.source.indexOf('two') + 3,
        '\n>\n> three',
      );
      final List<String> ids = <String>[
        for (final MarkdownBlockNode b in _allBlocks(r2.document)) b.blockId,
      ];
      expect(ids.toSet(), hasLength(ids.length));
    });

    // Mutation: build the paired copy with an identity of its own (pass
    // `contentIdentity: null`), so the hash the matcher computed is lost.
    // The block left out of the edited text moves the ones after it, so the
    // matcher hashes them and the paired block is copied under another id.
    test('a paired block reuses the content hash the matcher computed', () {
      const String a = 'intro\n\n# Title\n\nalpha\n\nlast\n';
      const String b = '# Title\n\nalphax\n\nlast\n';
      final MarkdownDocument prev = _engine.parse(a);
      final MarkdownDocument next = _engine.parse(b);
      final MarkdownDocument rec = reconcileBlockIds(prev, next);
      expect(next.blocks[1].blockId, isNot(prev.blocks[2].blockId));
      _expectPaired(prev.blocks[2], rec.blocks[1]);
      final (_, int computed) = countBlockContentHashComputations(
        () => rec.blocks[1].contentHash,
      );
      expect(computed, 0);
    });

    // Mutation: look the one pair left up by its hash (drop the test for it
    // before the index buckets are built), so the reconcile hashes it.
    test('a reconcile hashes no block when one unequal pair is left', () {
      const String a = '# Title\n\nalpha\n\nlast\n';
      const String b = '# Title\n\nalphax\n\nlast\n';
      final MarkdownDocument prev = _engine.parse(a);
      final MarkdownDocument next = _engine.parse(b);
      final (
        MarkdownDocument rec,
        int computed,
      ) = countBlockContentHashComputations(
        () => reconcileBlockIds(prev, next),
      );
      _expectPaired(prev.blocks[1], rec.blocks[1]);
      expect(computed, 0);
    });

    // Mutation: restrict pairing to paragraphs (return null from
    // `pairWindowBlockParsedUnderItsId`, and fresh ids from
    // `pairSingleWindowBlock`, for any other kind).
    group('every kind of block pairs, at the top level and nested', () {
      final Map<String, (String, String, String)> cases =
          <String, (String, String, String)>{
            'fenced code': ('A\n\n```dart\nint x;\n```\n\nB\n', 'x', 'y'),
            'unclosed fence': ('A\n\n```\ncode', 'code', 'codes'),
            'heading text': ('A\n\n## Title\n\nB\n', 'Title', 'Titles'),
            'table cell': (
              'A\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\nB\n',
              '2',
              '23',
            ),
          };
      for (final MapEntry<String, (String, String, String)> c
          in cases.entries) {
        test(c.key, () {
          final (String src, String find, String replace) = c.value;
          final IncrementalParseResult r0 = parser.parseIncremental(src);
          final int at = src.lastIndexOf(find);
          final IncrementalParseResult r1 = _key(
            parser,
            r0,
            at,
            replace,
            removed: find.length,
          );
          expect(r1.reusedBlockCount, greaterThan(0));
          _expectPaired(r0.document.blocks[1], r1.document.blocks[1]);
          expect(
            r1.document.toHtml(),
            _engine.parse(r1.document.source).toHtml(),
          );
        });
      }

      // Mutation: in `_pairNestedBlockLists`, pair with no previous blocks.
      test('a definition and the paragraphs of the other definitions', () {
        const String src = 'Term\n: first\n\n  second\n: third\n\nB\n';
        List<String> idsOf(IncrementalParseResult r) => <String>[
          for (final MarkdownBlockNode b in _allBlocks(r.document)) b.blockId,
        ];
        final IncrementalParseResult r0 = parser.parseIncremental(src);
        final int at = src.indexOf('first');
        final IncrementalParseResult r1 = _key(parser, r0, at, 'x');
        final IncrementalParseResult r2 = _key(parser, r1, at + 1, 'y');
        expect(idsOf(r1), idsOf(r0));
        expect(idsOf(r2), idsOf(r0));
        expect(
          r2.document.toHtml(),
          _engine.parse(r2.document.source).toHtml(),
        );
      });

      test('a list item and its paragraph', () {
        const String src = 'intro\n\n- one\n- two\n- three\n\nlast para\n';
        final IncrementalParseResult r0 = parser.parseIncremental(src);
        final IncrementalParseResult r1 = _key(
          parser,
          r0,
          src.indexOf('two') + 3,
          'x',
        );
        final ListNode before = r0.document.blocks[1] as ListNode;
        final ListNode after = r1.document.blocks[1] as ListNode;
        _expectPaired(before, after);
        _expectPaired(before.items[1], after.items[1]);
        _expectPaired(before.items[1].children[0], after.items[1].children[0]);
        for (final int i in <int>[0, 2]) {
          expect(after.items[i].blockId, before.items[i].blockId);
          expect(
            identical(
              after.items[i].contentIdentity,
              before.items[i].contentIdentity,
            ),
            isTrue,
          );
        }
      });
    });
  });

  group('a gap of any other shape keeps fresh ids', () {
    // Mutations: pair regardless of kind (drop the `runtimeType` term of
    // `_pairPositionalGaps`, `pairSingleWindowBlock` and
    // `pairWindowBlockParsedUnderItsId`); pair the sole unmatched blocks of a
    // window without the neighbour check.
    test('typing "# " at the start of a paragraph gives the heading a fresh '
        'id', () {
      const String src = 'A\n\nhello\n\nB\n';
      final IncrementalParseResult r0 = parser.parseIncremental(src);
      final IncrementalParseResult r1 = _key(parser, r0, 3, '# ');
      expect(r1.document.blocks[1], isA<HeadingNode>());
      expect(
        r1.document.blocks[1].blockId,
        isNot(r0.document.blocks[1].blockId),
      );
    });

    test('splitting a paragraph in two gives both fresh ids', () {
      const String src = 'A\n\nleft right\n\nB\n';
      final IncrementalParseResult r0 = parser.parseIncremental(src);
      final IncrementalParseResult r1 = _key(
        parser,
        r0,
        src.indexOf(' right'),
        '\n\n',
        removed: 1,
      );
      expect(r1.document.blocks, hasLength(4));
      final String old = r0.document.blocks[1].blockId;
      expect(r1.document.blocks[1].blockId, isNot(old));
      expect(r1.document.blocks[2].blockId, isNot(old));
    });

    test('a block removed in one place and another added elsewhere are not '
        'paired', () {
      final MarkdownDocument prev = _engine.parse('A\n\nP1\n\nB\n\nC\n\nD\n');
      final MarkdownDocument rec = reconcileBlockIds(
        prev,
        _engine.parse('A\n\nB\n\nC\n\nQ\n\nD\n'),
      );
      expect(rec.blocks.map((MarkdownBlockNode b) => b.toPlainText()), <String>[
        'A',
        'B',
        'C',
        'Q',
        'D',
      ]);
      final Set<String> prevIds = <String>{
        for (final MarkdownBlockNode b in prev.blocks) b.blockId,
      };
      expect(prevIds.contains(rec.blocks[3].blockId), isFalse);
      for (final int i in <int>[0, 1, 2, 4]) {
        expect(prevIds.contains(rec.blocks[i].blockId), isTrue);
      }
    });

    test('a paste over a selection that spans two blocks gives the merged '
        'block a fresh id', () {
      const String src = 'A\n\nbefore\n\nafter\n\nD\n';
      final IncrementalParseResult r0 = parser.parseIncremental(src);
      final int from = src.indexOf('fore');
      final int to = src.indexOf('ter');
      final IncrementalParseResult r1 = _key(
        parser,
        r0,
        from,
        'X',
        removed: to - from,
      );
      expect(r1.document.blocks, hasLength(3));
      final Set<String> prevIds = <String>{
        for (final MarkdownBlockNode b in r0.document.blocks) b.blockId,
      };
      expect(prevIds.contains(r1.document.blocks[1].blockId), isFalse);
    });
  });

  group('a dirty block that does not pair gives the previous id back', () {
    // Mutation: keep the window's id on an inserted block (return
    // `dirtyBlocks` unchanged when `prevLen == 0` in `_resolveDirtyWindow`).
    test('a paragraph inserted before an unchanged one takes a fresh id and '
        'the kept paragraph keeps its own', () {
      const String src = '# Title\n\nalpha\n\nlast\n';
      final IncrementalParseResult r0 = parser.parseIncremental(src);
      final IncrementalParseResult r1 = _key(
        parser,
        r0,
        src.indexOf('alpha'),
        'new\n\n',
      );
      final List<MarkdownBlockNode> b0 = r0.document.blocks;
      final List<MarkdownBlockNode> b1 = r1.document.blocks;
      expect(b1, hasLength(4));
      expect(b1[2].blockId, b0[1].blockId);
      expect(identical(b1[2].contentIdentity, b0[1].contentIdentity), isTrue);
      expect(<String>{
        for (final MarkdownBlockNode b in b0) b.blockId,
      }, isNot(contains(b1[1].blockId)));
    });

    // Mutation: let a block of another kind keep the window's id (return
    // `next` in place of null for another kind from
    // `pairWindowBlockParsedUnderItsId`).
    test('a paragraph that becomes a table takes a fresh id', () {
      const String src = '# Title\n\n| a | b |\n\nlast\n';
      final IncrementalParseResult r0 = parser.parseIncremental(src);
      final IncrementalParseResult r1 = _key(
        parser,
        r0,
        src.indexOf('| b |') + 5,
        '\n| - | - |',
      );
      expect(r1.document.blocks[1], isA<TableNode>());
      expect(
        r1.document.blocks[1].blockId,
        isNot(r0.document.blocks[1].blockId),
      );
    });

    // Mutation: give the id back only when the first dirty block holds it
    // itself (test `first.blockId == windowBlockId` in place of
    // `_holdsBlockId` in the one-block path of `_resolveDirtyWindow`), so a
    // figure's first child keeps the figure's id beside the figure.
    test('a figure built around the block that holds the id keeps its own '
        'id and its new children take fresh ones', () {
      const String src =
          '# Title\n\n<figure>\nsome *text*\n\n'
          '<figcaption>cap</figcaption>\n\n</figure>\n\nlast\n';
      final IncrementalParseResult r0 = parser.parseIncremental(src);
      final IncrementalParseResult r1 = _key(
        parser,
        r0,
        src.indexOf('text*') + 5,
        'x\n\nnew para',
      );
      final FigureBlockNode f0 = r0.document.blocks[1] as FigureBlockNode;
      final FigureBlockNode f1 = r1.document.blocks[1] as FigureBlockNode;
      _expectPaired(f0, f1);
      expect(f1.children, hasLength(2));
      final List<String> ids = <String>[
        for (final MarkdownBlockNode b in _allBlocks(r1.document)) b.blockId,
      ];
      expect(ids.toSet(), hasLength(ids.length));
      expect(r1.document.toHtml(), _engine.parse(r1.document.source).toHtml());
    });
  });

  group('reconcileBlockIds pairs by the same rule', () {
    // Mutation: apply the rule only in the incremental path (drop the
    // `_pairPositionalGaps` call in `_reconcileBlockIdsImpl`, or in
    // `_planChildBlocks`).
    test('a paragraph inside a block quote and inside a list item keeps its '
        'id', () {
      const String a =
          'A\n\n> one\n>\n> two\n>\n> three\n\nmid\n\n- x\n\n  y\n\n  z\n';
      const String b =
          'A\n\n> one\n>\n> twox\n>\n> three\n\nmid\n\n- x\n\n  yx\n\n  z\n';
      final MarkdownDocument prev = _engine.parse(a);
      final MarkdownDocument rec = reconcileBlockIds(prev, _engine.parse(b));
      final BlockQuoteNode q0 = prev.blocks[1] as BlockQuoteNode;
      final BlockQuoteNode q1 = rec.blocks[1] as BlockQuoteNode;
      _expectPaired(q0, q1);
      _expectPaired(q0.children[1], q1.children[1]);
      expect(q1.children[0].blockId, q0.children[0].blockId);
      final ListItemNode i0 = (prev.blocks[3] as ListNode).items.single;
      final ListItemNode i1 = (rec.blocks[3] as ListNode).items.single;
      _expectPaired(i0, i1);
      _expectPaired(i0.children[1], i1.children[1]);
    });

    // Mutation: share a block's lists in the paired copy whether or not
    // they are frozen (drop `&& node._frozen` from `_rebindLeafBlockId`).
    test('a paired block built with a public constructor keeps unmodifiable '
        'children', () {
      MarkdownDocument doc(String text) => MarkdownDocument(
        source: text,
        blocks: <MarkdownBlockNode>[
          const HeadingNode(blockId: 'h', level: 1, text: 'A'),
          ParagraphNode(
            blockId: text,
            children: <MarkdownInlineNode>[TextNode(text)],
          ),
          const ParagraphNode(
            blockId: 'z',
            children: <MarkdownInlineNode>[TextNode('B')],
          ),
        ],
      );
      final MarkdownDocument prev = doc('one');
      final MarkdownDocument rec = reconcileBlockIds(prev, doc('two'));
      final ParagraphNode p = rec.blocks[1] as ParagraphNode;
      _expectPaired(prev.blocks[1], p);
      expect(
        () => p.children.add(const TextNode('more')),
        throwsUnsupportedError,
      );
    });

    test('two separate one-to-one gaps both pair', () {
      final MarkdownDocument prev = _engine.parse('A\n\nP\n\nB\n\nQ\n\nC\n');
      final MarkdownDocument rec = reconcileBlockIds(
        prev,
        _engine.parse('A\n\nPx\n\nB\n\nQx\n\nC\n'),
      );
      _expectPaired(prev.blocks[1], rec.blocks[1]);
      _expectPaired(prev.blocks[3], rec.blocks[3]);
    });
  });

  group('lists pair on shared items before they pair by position', () {
    /// The previous and reconciled documents for an edit from [a] to [b],
    /// once through the incremental parser and once through
    /// reconcileBlockIds.
    List<(String, MarkdownDocument, MarkdownDocument)> bothPaths(
      String a,
      String b,
    ) {
      final IncrementalParseResult r0 = parser.parseIncremental(a);
      final IncrementalParseResult r1 = parser.parseIncremental(
        b,
        previousResult: r0,
      );
      final MarkdownDocument prev = _engine.parse(a);
      return <(String, MarkdownDocument, MarkdownDocument)>[
        ('incremental', r0.document, r1.document),
        ('reconcileBlockIds', prev, reconcileBlockIds(prev, _engine.parse(b))),
      ];
    }

    void expectKept(MarkdownBlockNode before, MarkdownBlockNode after) {
      expect(after.blockId, before.blockId);
      expect(identical(after.contentIdentity, before.contentIdentity), isTrue);
    }

    // Mutation: let `_pairPositionalGaps` pair two lists (drop its
    // `prev is ListNode` branch), so the moved item's new list is reconciled
    // alone and the leftover pool never sees the old one.
    test('an unchanged item moved to another list keeps its ids and '
        'identity', () {
      for (final (String path, MarkdownDocument prev, MarkdownDocument next)
          in bothPaths(
            '- aa\n- bb\n\ntext\n\n- cc\n- dd\n',
            '- aa\n\ntext\n\n- bb\n- cc\n- dd\n',
          )) {
        final ListNode from = prev.blocks[0] as ListNode;
        final ListNode to = next.blocks[2] as ListNode;
        expect(to.items[0].toPlainText(), 'bb', reason: path);
        expectKept(from.items[1], to.items[0]);
        expectKept(from.items[1].children.single, to.items[0].children.single);
        expect(next.blocks[0].blockId, from.blockId, reason: path);
        expect(to.blockId, prev.blocks[2].blockId, reason: path);
      }
    });

    // Mutation: run the item positional pass before the leftover pool, so
    // `xx` pairs with `bb` by position and `bb` cannot take its own id in
    // the other list.
    test('items swapped between two lists keep their ids and identities', () {
      for (final (String path, MarkdownDocument prev, MarkdownDocument next)
          in bothPaths(
            '- aa\n- bb\n- cc\n\npara\n\n- xx\n',
            '- aa\n- xx\n- cc\n\npara\n\n- bb\n',
          )) {
        final ListNode first0 = prev.blocks[0] as ListNode;
        final ListNode second0 = prev.blocks[2] as ListNode;
        final ListNode first1 = next.blocks[0] as ListNode;
        final ListNode second1 = next.blocks[2] as ListNode;
        expect(first1.items[1].toPlainText(), 'xx', reason: path);
        expectKept(second0.items.single, first1.items[1]);
        expectKept(first0.items[1], second1.items.single);
        expect(first1.blockId, first0.blockId, reason: path);
        expect(second1.blockId, second0.blockId, reason: path);
      }
    });

    // Mutation: leave an item the pool matched in another list unmatched
    // (`: _unmatched` in place of `: _matchedInAnotherList` in pass 2b of
    // `_planUnmatchedListReconciliation`), so the positional pass pairs
    // `xx` with `bb` and `bb`, moved and edited, cannot pair on its content.
    test('an item moved to another list and edited there keeps its id while '
        'the item that takes its place came from that list', () {
      for (final (String path, MarkdownDocument prev, MarkdownDocument next)
          in bothPaths(
            '- aa\n- bb\n\n  keep\n- cc\n\npara\n\n- xx\n',
            '- aa\n- xx\n- cc\n\npara\n\n- bb\n\n  keep\n\n  more\n',
          )) {
        final ListNode first0 = prev.blocks[0] as ListNode;
        final ListNode second0 = prev.blocks[2] as ListNode;
        final ListNode first1 = next.blocks[0] as ListNode;
        final ListNode second1 = next.blocks[2] as ListNode;
        expect(first1.items[1].toPlainText(), 'xx', reason: path);
        expectKept(second0.items.single, first1.items[1]);
        final ListItemNode moved0 = first0.items[1];
        final ListItemNode moved1 = second1.items.single;
        _expectPaired(moved0, moved1);
        expect(moved1.children, hasLength(3), reason: path);
        expectKept(moved0.children[0], moved1.children[0]);
        expectKept(moved0.children[1], moved1.children[1]);
        expect(second1.blockId, second0.blockId, reason: path);
      }
    });

    // Mutation: the same as above (let `_pairPositionalGaps` pair two
    // lists), so the edited first list is reconciled alone and the removed
    // list's item takes a fresh id.
    test('an item of a removed list keeps its ids in the list it moves '
        'to', () {
      for (final (String path, MarkdownDocument prev, MarkdownDocument next)
          in bothPaths(
            '- aa\n- bb\n- cc\n\npara\n\n- xx\n',
            '- aa\n- xx\n- cc\n\npara\n',
          )) {
        final ListNode removed = prev.blocks[2] as ListNode;
        final ListNode first1 = next.blocks[0] as ListNode;
        expect(first1.items[1].toPlainText(), 'xx', reason: path);
        expectKept(removed.items.single, first1.items[1]);
        expect(first1.blockId, prev.blocks[0].blockId, reason: path);
      }
    });

    // Mutation: pair lists only on shared items (skip pass 1b of
    // `_planUnmatchedListReconciliation`), so a list whose items all
    // changed never reaches the item positional pass.
    group('a list whose only item changed keeps the item and its '
        'paragraph', () {
      final Map<String, (String, String)> cases = <String, (String, String)>{
        'between paragraphs': (
          'para\n\n- foo\n\nend\n',
          'para\n\n- foob\n\nend\n',
        ),
        'at the end': ('para\n\n- foo\n', 'para\n\n- foob\n'),
        'alone': ('- foo\n', '- foob\n'),
        'ordered': ('para\n\n1. foo\n\nend\n', 'para\n\n1. foob\n\nend\n'),
        'in a block quote': (
          'para\n\n> - foo\n\nend\n',
          'para\n\n> - foob\n\nend\n',
        ),
      };
      for (final MapEntry<String, (String, String)> c in cases.entries) {
        test(c.key, () {
          final (String a, String b) = c.value;
          for (final (String path, MarkdownDocument prev, MarkdownDocument next)
              in bothPaths(a, b)) {
            ListNode listOf(MarkdownDocument d) {
              final MarkdownBlockNode host = d.blocks.firstWhere(
                (MarkdownBlockNode x) => x is ListNode || x is BlockQuoteNode,
              );
              return host is BlockQuoteNode
                  ? host.children.single as ListNode
                  : host as ListNode;
            }

            final ListNode l0 = listOf(prev);
            final ListNode l1 = listOf(next);
            expect(l1.items.single.toPlainText(), 'foob', reason: path);
            _expectPaired(l0, l1);
            _expectPaired(l0.items.single, l1.items.single);
            _expectPaired(
              l0.items.single.children.single,
              l1.items.single.children.single,
            );
          }
        });
      }

      test('a sub-list nested in an item', () {
        for (final (String path, MarkdownDocument prev, MarkdownDocument next)
            in bothPaths(
              'para\n\n- foo\n  - bar\n\nend\n',
              'para\n\n- foo\n  - barz\n\nend\n',
            )) {
          final ListItemNode outer0 = (prev.blocks[1] as ListNode).items.single;
          final ListItemNode outer1 = (next.blocks[1] as ListNode).items.single;
          _expectPaired(outer0, outer1);
          expectKept(outer0.children[0], outer1.children[0]);
          final ListNode sub0 = outer0.children[1] as ListNode;
          final ListNode sub1 = outer1.children[1] as ListNode;
          expect(sub1.items.single.toPlainText(), 'barz', reason: path);
          _expectPaired(sub0, sub1);
          _expectPaired(sub0.items.single, sub1.items.single);
          _expectPaired(
            sub0.items.single.children.single,
            sub1.items.single.children.single,
          );
        }
      });
    });
  });

  // Mutation: make `rebindMatchedBlock` keep the next node's nested blocks
  // (`children: next.children` for a list item) while it keeps the previous
  // identity, so an exact match carries the next parse's nested ids.
  test('the same blockId with an identical contentIdentity means the same '
      'nested ids, in incremental, reconcile and streaming results', () {
    List<String> nested(MarkdownBlockNode b) {
      final List<String> ids = <String>[];
      void walk(MarkdownBlockNode n) {
        final List<MarkdownBlockNode> children = switch (n) {
          BlockQuoteNode() => n.children,
          AlertNode() => n.children,
          ListNode() => n.items,
          ListItemNode() => n.children,
          DetailsBlockNode() => n.children,
          AlignedBlockNode() => n.children,
          FigureBlockNode() => n.children,
          FootnoteDefinitionNode() => n.children,
          FootnoteSectionNode() => n.definitions,
          _ => const <MarkdownBlockNode>[],
        };
        for (final MarkdownBlockNode c in children) {
          ids.add(c.blockId);
          walk(c);
        }
      }

      walk(b);
      return ids;
    }

    int pairs = 0;
    void check(MarkdownDocument before, MarkdownDocument after, String why) {
      final Map<String, MarkdownBlockNode> byId = <String, MarkdownBlockNode>{
        for (final MarkdownBlockNode b in before.blocks) b.blockId: b,
      };
      for (final MarkdownBlockNode b in after.blocks) {
        final MarkdownBlockNode? p = byId[b.blockId];
        if (p != null && identical(p.contentIdentity, b.contentIdentity)) {
          final List<String> ids = nested(b);
          if (ids.isNotEmpty) {
            pairs++;
          }
          expect(ids, nested(p), reason: '$why ${b.blockId}');
        }
      }
    }

    final String base = buildK56DocumentFixture().baseSource;
    final Random rng = Random(6);
    IncrementalParseResult r = parser.parseIncremental(base);
    MarkdownDocument reconciled = _engine.parse(base);
    for (int k = 0; k < 60; k++) {
      final String src = r.document.source;
      final int at = rng.nextInt(src.length);
      final IncrementalParseResult next = _key(parser, r, at, 'z');
      check(r.document, next.document, 'incremental key $k');
      final MarkdownDocument rec = reconcileBlockIds(
        reconciled,
        _engine.parse(next.document.source),
      );
      check(reconciled, rec, 'reconcile key $k');
      r = next;
      reconciled = rec;
    }
    final StreamingMarkdownController stream = StreamingMarkdownController();
    MarkdownDocument streamed = stream.currentDocument;
    for (int i = 0; i < base.length; i += 997) {
      stream.append(
        base.substring(i, i + 997 > base.length ? base.length : i + 997),
      );
      check(streamed, stream.currentDocument, 'stream at $i');
      streamed = stream.currentDocument;
    }
    expect(pairs, greaterThan(100));
  });

  // Mutation: let a window's block of another kind keep the previous block's
  // id (drop the `runtimeType` term of `pairWindowBlockParsedUnderItsId`).
  test('200 random keys over the K56 fixture keep ids unique and match a '
      'full parse', () {
    final Random rng = Random(56);
    IncrementalParseResult r = parser.parseIncremental(
      buildK56DocumentFixture().baseSource,
    );
    const List<String> inserts = <String>['x', ' ', '\n', '> ', '- ', '`'];
    for (int k = 0; k < 200; k++) {
      final String src = r.document.source;
      final int at = rng.nextInt(src.length);
      final bool delete = rng.nextInt(4) == 0 && at < src.length - 1;
      r = delete
          ? _key(parser, r, at, '', removed: 1)
          : _key(parser, r, at, inserts[rng.nextInt(inserts.length)]);
      final List<MarkdownBlockNode> all = _allBlocks(r.document);
      final Set<String> seen = <String>{};
      for (final MarkdownBlockNode b in all) {
        expect(seen.add(b.blockId), isTrue, reason: 'key $k: ${b.blockId}');
      }
      final MarkdownDocument full = _engine.parse(r.document.source);
      expect(r.document.blocks.length, full.blocks.length, reason: 'key $k');
      for (int i = 0; i < full.blocks.length; i++) {
        expect(
          debugBlockStructuralContentEquals(
            r.document.blocks[i],
            full.blocks[i],
          ),
          isTrue,
          reason: 'key $k block $i',
        );
      }
    }
  });
}
