import 'package:markdown_engine/markdown_engine.dart';
import 'package:test/test.dart';

Set<String> _blockIdSet(Iterable<MarkdownBlockNode> blocks) {
  final Set<String> ids = <String>{};
  for (final MarkdownBlockNode b in blocks) {
    ids.add(b.blockId);
  }
  return ids;
}

List<ThematicBreakNode> _thematicBreaks(List<MarkdownBlockNode> blocks) {
  final List<ThematicBreakNode> result = <ThematicBreakNode>[];
  for (final MarkdownBlockNode b in blocks) {
    if (b is ThematicBreakNode) {
      result.add(b);
    }
  }
  return result;
}

void main() {
  const MarkdownEngine engine = MarkdownEngine();
  const IncrementalMarkdownParser incremental = IncrementalMarkdownParser(
    engine: engine,
  );

  group('MarkdownBlockNode.contentIdentity and shiftSpan', () {
    test('fresh parses make distinct tokens across all 18 block types', () {
      // Mutation: return a constant or contentHash-derived value from contentIdentity instead of a per-parse Object token.
      const String kitchenSink = '''---
title: Identity Suite
---

# Heading One {#h1}

Simple paragraph with *emphasis* and `code`.

```dart
void main() {}
```

> Quoted paragraph.

> [!NOTE]
> Alert paragraph.

- [ ] First item
- [x] Second item

| Col A | Col B |
| :--- | ---: |
| 1 | 2 |

---

<div class="raw-box">raw html</div>

<details open>
<summary>Summary title</summary>

Inside details.
</details>

<div align="center">

Centered paragraph.
</div>

<figure>

![Alt](local.png)

<figcaption>Caption text</figcaption>
</figure>

\$\$
E = mc^2
\$\$

Term
: Definition body

Citation[^fn1].

[^fn1]: Footnote body.
''';

      final MarkdownDocument doc1 = engine.parse(kitchenSink);
      final MarkdownDocument doc2 = engine.parse(kitchenSink);

      expect(doc1, equals(doc2));
      expect(doc1.blocks.length, equals(doc2.blocks.length));
      expect(doc1.blocks.length, greaterThanOrEqualTo(16));

      final Set<Type> seenTypes = <Type>{};
      final Set<Object> tokens1 = Set<Object>.identity();

      void verifyDistinctPair(MarkdownBlockNode a, MarkdownBlockNode b) {
        expect(a, equals(b));
        seenTypes.add(a.runtimeType);
        expect(tokens1.add(a.contentIdentity), isTrue);
        expect(identical(a.contentIdentity, b.contentIdentity), isFalse);

        if (a is ListNode && b is ListNode) {
          expect(a.items.length, equals(b.items.length));
          for (int i = 0; i < a.items.length; i++) {
            verifyDistinctPair(a.items[i], b.items[i]);
          }
        } else if (a is FootnoteSectionNode && b is FootnoteSectionNode) {
          expect(a.definitions.length, equals(b.definitions.length));
          for (int i = 0; i < a.definitions.length; i++) {
            verifyDistinctPair(a.definitions[i], b.definitions[i]);
          }
        }
      }

      for (int i = 0; i < doc1.blocks.length; i++) {
        verifyDistinctPair(doc1.blocks[i], doc2.blocks[i]);
      }

      expect(
        seenTypes,
        containsAll(<Type>[
          FrontmatterNode,
          HeadingNode,
          ParagraphNode,
          CodeBlockNode,
          BlockQuoteNode,
          AlertNode,
          ListNode,
          ListItemNode,
          TableNode,
          ThematicBreakNode,
          HtmlBlockNode,
          DetailsBlockNode,
          AlignedBlockNode,
          FigureBlockNode,
          MathBlockNode,
          DefinitionListNode,
          FootnoteDefinitionNode,
          FootnoteSectionNode,
        ]),
      );
    });

    test('shiftSpan keeps contentIdentity on blocks, items, and const', () {
      // Mutation: omit contentIdentity forwarding in shiftSpan so shifted blocks allocate a new token.
      const String source = '''---
title: Shift Suite
---

# Heading

Paragraph text.

```python
x = 1
```

> Quoted child.

> [!TIP]
> Alert child.

- [ ] Task one
  - Nested child
- [x] Task two

| A | B |
| - | - |
| 1 | 2 |

---

<div>raw</div>

<details>
<summary>Details</summary>

Hidden body.
</details>

<div align="right">

Right text.
</div>

<figure>

Figure text.

<figcaption>Fig</figcaption>
</figure>

\$\$
x^2 + y^2
\$\$

Term
: Def paragraph

Ref[^1].

[^1]: Note paragraph.
''';

      final MarkdownDocument doc = engine.parse(source);
      for (final MarkdownBlockNode block in doc.blocks) {
        final Object originalToken = block.contentIdentity;
        expect(identical(block.shiftSpan(0, 0), block), isTrue);

        final MarkdownBlockNode shiftedOnce = block.shiftSpan(24, 3);
        final MarkdownBlockNode shiftedTwice = shiftedOnce.shiftSpan(12, 2);

        expect(identical(shiftedOnce.contentIdentity, originalToken), isTrue);
        expect(identical(shiftedTwice.contentIdentity, originalToken), isTrue);
        expect(
          shiftedOnce.span.startOffset,
          equals(block.span.startOffset + 24),
        );
        expect(
          shiftedTwice.span.startOffset,
          equals(block.span.startOffset + 36),
        );

        if (block is CodeBlockNode) {
          final CodeBlockNode shiftedCode = shiftedOnce as CodeBlockNode;
          expect(shiftedCode.codeUnitOffset, equals(block.codeUnitOffset + 24));
        }
        if (block is ListNode) {
          final ListNode shiftedList = shiftedOnce as ListNode;
          for (int i = 0; i < block.items.length; i++) {
            final ListItemNode origItem = block.items[i];
            final ListItemNode nextItem = shiftedList.items[i];
            expect(
              identical(nextItem.contentIdentity, origItem.contentIdentity),
              isTrue,
            );
            expect(
              identical(
                nextItem.children.first.contentIdentity,
                origItem.children.first.contentIdentity,
              ),
              isTrue,
            );
          }
        }
        if (block is BlockQuoteNode) {
          final BlockQuoteNode shiftedQuote = shiftedOnce as BlockQuoteNode;
          expect(
            identical(
              shiftedQuote.children.first.contentIdentity,
              block.children.first.contentIdentity,
            ),
            isTrue,
          );
        }
        if (block is FootnoteSectionNode) {
          final FootnoteSectionNode sec = shiftedOnce as FootnoteSectionNode;
          expect(
            identical(
              sec.definitions.first.contentIdentity,
              block.definitions.first.contentIdentity,
            ),
            isTrue,
          );
        }
      }

      const ParagraphNode constPara = ParagraphNode(
        blockId: 'const-p',
        children: <MarkdownInlineNode>[TextNode('hello')],
        span: SourceSpan(
          startOffset: 0,
          endOffset: 5,
          startLine: 1,
          endLine: 1,
        ),
      );
      final ParagraphNode constShifted1 = constPara.shiftSpan(10, 2);
      final ParagraphNode constShifted2 = constShifted1.shiftSpan(5, 1);
      expect(
        identical(constPara.contentIdentity, constShifted1.contentIdentity),
        isTrue,
      );
      expect(
        identical(constPara.contentIdentity, constShifted2.contentIdentity),
        isTrue,
      );
    });

    test('incremental parse keeps suffix contentIdentity on 500 blocks', () {
      // Mutation: drop contentIdentity preservation in shiftSpan during incremental suffix shifting.
      final StringBuffer buf = StringBuffer();
      for (int i = 0; i < 500; i++) {
        if (i > 0) {
          buf.write('\n');
        }
        if (i % 3 == 1) {
          buf.writeln('```dart\nfinal int v$i = $i;\n```');
        } else {
          buf.writeln('Paragraph block number $i.');
        }
      }
      final String v1Text = buf.toString();
      final IncrementalParseResult v1 = incremental.parseIncremental(v1Text);
      expect(v1.document.blocks.length, equals(500));

      const String oldFirst = 'Paragraph block number 0.';
      const String newFirst =
          'Paragraph block number 0 — updated text!\nSecond line.';
      final String v2Text = v1Text.replaceFirst(oldFirst, newFirst);

      final IncrementalParseResult v2 = incremental.parseIncremental(
        v2Text,
        previousResult: v1,
        editStartOffset: 0,
        editOldEndOffset: oldFirst.length,
        editNewEndOffset: newFirst.length,
      );

      expect(v2.document.blocks.length, equals(500));
      expect(v2.reusedBlockCount, equals(499));
      expect(
        identical(
          v1.document.blocks[0].contentIdentity,
          v2.document.blocks[0].contentIdentity,
        ),
        isFalse,
      );
      for (int i = 1; i < 500; i++) {
        expect(
          v2.document.blocks[i].blockId,
          equals(v1.document.blocks[i].blockId),
        );
        expect(
          v2.document.blocks[i].span,
          isNot(equals(v1.document.blocks[i].span)),
        );
        expect(
          identical(
            v1.document.blocks[i].contentIdentity,
            v2.document.blocks[i].contentIdentity,
          ),
          isTrue,
        );
      }
    });
  });

  group('MarkdownBlockNode.contentHash', () {
    test('excludes spans, blockIds, and offsets from contentHash', () {
      // Mutation: include span, blockId, or CodeBlockNode.codeUnitOffset in contentHash, or omit structural fields.
      const String snippet =
          '```rust\nfn main() {}\n```\n\n'
          'Paragraph *alpha* and [link](https://example.com "t").\n';
      final MarkdownDocument docA = engine.parse(snippet);
      final MarkdownDocument docB = engine.parse(
        '# Leading Heading\n\nIntro line.\n\n$snippet',
      );

      final CodeBlockNode codeA = docA.blocks[0] as CodeBlockNode;
      final CodeBlockNode codeB = docB.blocks[2] as CodeBlockNode;
      expect(codeA.blockId, isNot(equals(codeB.blockId)));
      expect(codeA.span, isNot(equals(codeB.span)));
      expect(codeA.codeUnitOffset, isNot(equals(codeB.codeUnitOffset)));
      expect(codeA.contentHash, equals(codeB.contentHash));
      expect(codeA.contentHash, equals(codeA.contentHash));

      final ParagraphNode paraA = docA.blocks[1] as ParagraphNode;
      final ParagraphNode paraB = docB.blocks[3] as ParagraphNode;
      expect(paraA.blockId, isNot(equals(paraB.blockId)));
      expect(paraA.span, isNot(equals(paraB.span)));
      expect(paraA.contentHash, equals(paraB.contentHash));
      expect(paraA.shiftSpan(50, 4).contentHash, equals(paraA.contentHash));

      // Structural differences must produce distinct hashes.
      final MarkdownDocument goDoc = engine.parse('```go\nfn main() {}\n```\n');
      final MarkdownDocument indDoc = engine.parse('    fn main() {}\n');
      expect(goDoc.blocks.single.contentHash, isNot(equals(codeA.contentHash)));
      expect(
        indDoc.blocks.single.contentHash,
        isNot(equals(codeA.contentHash)),
      );

      final MarkdownDocument emphDoc = engine.parse(
        'Paragraph _alpha_ and [link](https://example.com "t").\n',
      );
      final MarkdownDocument blockedDoc = engine.parse(
        'Paragraph *alpha* and [link](javascript:alert(1)).\n',
      );
      final MarkdownDocument emptyDoc = engine.parse(
        'Paragraph *alpha* and [link]().\n',
      );
      expect(
        emphDoc.blocks.single.contentHash,
        isNot(equals(paraA.contentHash)),
      );
      expect(
        blockedDoc.blocks.single.contentHash,
        isNot(equals(emptyDoc.blocks.single.contentHash)),
      );

      final MarkdownDocument uncheckedDoc = engine.parse('- [ ] Task\n');
      final MarkdownDocument checkedDoc = engine.parse('- [x] Task\n');
      final MarkdownDocument plainDoc = engine.parse('- Task\n');
      final ListNode uncheckedList = uncheckedDoc.blocks.single as ListNode;
      final ListNode checkedList = checkedDoc.blocks.single as ListNode;
      final ListNode plainList = plainDoc.blocks.single as ListNode;
      expect(
        uncheckedList.items.single.contentHash,
        isNot(equals(checkedList.items.single.contentHash)),
      );
      expect(
        uncheckedList.items.single.contentHash,
        isNot(equals(plainList.items.single.contentHash)),
      );

      final MarkdownDocument dupHeadings = engine.parse('# Same\n\n# Same\n');
      expect(
        dupHeadings.blocks[0].contentHash,
        isNot(equals(dupHeadings.blocks[1].contentHash)),
      );
    });
  });

  group('reconcileBlockIds', () {
    test('preserves blockIds and identities across full reparse', () {
      // Mutation: drop reconcileBlockIds and return next directly from full reparse.
      const String s0 = '# Title\n\nMiddle v1.\n\n```dart\nint x = 1;\n```\n';
      const String s1 = '# Title\n\nMiddle v2.\n\n```dart\nint x = 1;\n```\n';
      const String s2 =
          '# Title\n\nMiddle v2.\n\nInserted para.\n\n'
          '```dart\nint x = 1;\n```\n';

      final IncrementalParseResult r0 = incremental.parseIncremental(s0);
      final IncrementalParseResult r1 = incremental.parseIncremental(
        s1,
        previousResult: r0,
        editStartOffset: 9,
        editOldEndOffset: 19,
        editNewEndOffset: 19,
      );
      final MarkdownDocument prev = r1.document;
      expect(prev.blocks[1].blockId, startsWith('inc'));

      // Full parse resets raw IDs to b-1..b-4 and allocates fresh tokens.
      final MarkdownDocument rawNext = engine.parse(s2);
      final MarkdownDocument reconciled = reconcileBlockIds(prev, rawNext);

      expect(reconciled.toHtml(), equals(rawNext.toHtml()));
      expect(reconciled.blocks.length, equals(4));

      // Prefix block 0 (# Title) keeps prev id and identity.
      expect(reconciled.blocks[0].blockId, equals(prev.blocks[0].blockId));
      expect(
        identical(
          reconciled.blocks[0].contentIdentity,
          prev.blocks[0].contentIdentity,
        ),
        isTrue,
      );
      expect(reconciled.blocks[0].span, equals(rawNext.blocks[0].span));

      // Prefix block 1 (Middle v2.) keeps its 'inc...' id and identity.
      expect(reconciled.blocks[1].blockId, equals(prev.blocks[1].blockId));
      expect(
        identical(
          reconciled.blocks[1].contentIdentity,
          prev.blocks[1].contentIdentity,
        ),
        isTrue,
      );
      expect(reconciled.blocks[1].span, equals(rawNext.blocks[1].span));

      // Inserted block 2 keeps its fresh identity and non-colliding id.
      expect(
        identical(
          reconciled.blocks[2].contentIdentity,
          rawNext.blocks[2].contentIdentity,
        ),
        isTrue,
      );

      // Suffix block 3 (CodeBlockNode) keeps prev id and identity with rawNext span and codeUnitOffset.
      final CodeBlockNode prevCode = prev.blocks[2] as CodeBlockNode;
      final CodeBlockNode rawNextCode = rawNext.blocks[3] as CodeBlockNode;
      final CodeBlockNode recCode = reconciled.blocks[3] as CodeBlockNode;
      expect(recCode.blockId, equals(prevCode.blockId));
      expect(
        identical(recCode.contentIdentity, prevCode.contentIdentity),
        isTrue,
      );
      expect(recCode.span, equals(rawNextCode.span));
      expect(recCode.codeUnitOffset, equals(rawNextCode.codeUnitOffset));

      final Set<String> uniqueIds = _blockIdSet(reconciled.blocks);
      expect(uniqueIds.length, equals(reconciled.blocks.length));
    });

    test('matches reordered and middle blocks by hash with duplicates', () {
      // Mutation: match only prefix and suffix in reconcileBlockIds without the middle contentHash pass.
      const String before = '''# Header

---

Alpha section content.

---

Beta section content.

---

Footer note.
''';
      const String after = '''# Header

Edited opener.

---

Beta section content.

---

Alpha section content.

---

---

Footer note.
''';

      final MarkdownDocument prev = engine.parse(before);
      final MarkdownDocument rawNext = engine.parse(after);
      final MarkdownDocument reconciled = reconcileBlockIds(prev, rawNext);

      expect(reconciled.toHtml(), equals(rawNext.toHtml()));

      // Beta moved before Alpha: both keep their original blockIds and contentIdentity tokens.
      final MarkdownBlockNode prevAlpha = prev.blocks[2];
      final MarkdownBlockNode prevBeta = prev.blocks[4];
      final MarkdownBlockNode recBeta = reconciled.blocks[3];
      final MarkdownBlockNode recAlpha = reconciled.blocks[5];

      expect(recBeta.blockId, equals(prevBeta.blockId));
      expect(
        identical(recBeta.contentIdentity, prevBeta.contentIdentity),
        isTrue,
      );
      expect(recBeta.span, equals(rawNext.blocks[3].span));

      expect(recAlpha.blockId, equals(prevAlpha.blockId));
      expect(
        identical(recAlpha.contentIdentity, prevAlpha.contentIdentity),
        isTrue,
      );
      expect(recAlpha.span, equals(rawNext.blocks[5].span));

      // Duplicate thematic breaks: 3 existed in prev, 4 exist in after.
      final List<ThematicBreakNode> prevBreaks = _thematicBreaks(prev.blocks);
      final List<ThematicBreakNode> recBreaks = _thematicBreaks(
        reconciled.blocks,
      );
      expect(prevBreaks.length, equals(3));
      expect(recBreaks.length, equals(4));

      final Set<Object> breakIdentities = Set<Object>.identity();
      for (final ThematicBreakNode hr in recBreaks) {
        expect(breakIdentities.add(hr.contentIdentity), isTrue);
      }

      final Set<String> allIds = _blockIdSet(reconciled.blocks);
      expect(allIds.length, equals(reconciled.blocks.length));
    });

    test('avoids blockId collisions when inserting at index 0', () {
      // Mutation: leave unmatched next blocks with raw b-1 IDs that collide with reconciled suffix blockIds.
      final MarkdownDocument prev = engine.parse(
        '# Original Heading\n\nOriginal paragraph.\n',
      );
      expect(prev.blocks[0].blockId, equals('b-1'));
      expect(prev.blocks[1].blockId, equals('b-2'));

      const String insertedTop =
          'Brand new top paragraph.\n\n'
          '# Original Heading\n\nOriginal paragraph.\n';
      final MarkdownDocument rawNext = engine.parse(insertedTop);
      expect(rawNext.blocks[0].blockId, equals('b-1'));

      final MarkdownDocument reconciled = reconcileBlockIds(prev, rawNext);
      expect(reconciled.blocks.length, equals(3));

      // Shifted suffix blocks keep b-1 and b-2 and their previous contentIdentity tokens.
      expect(reconciled.blocks[1].blockId, equals('b-1'));
      expect(
        identical(
          reconciled.blocks[1].contentIdentity,
          prev.blocks[0].contentIdentity,
        ),
        isTrue,
      );
      expect(reconciled.blocks[2].blockId, equals('b-2'));
      expect(
        identical(
          reconciled.blocks[2].contentIdentity,
          prev.blocks[1].contentIdentity,
        ),
        isTrue,
      );

      // Inserted block 0 must not collide with b-1 or b-2, and keeps rawNext's fresh identity.
      expect(reconciled.blocks[0].blockId, isNot(equals('b-1')));
      expect(reconciled.blocks[0].blockId, isNot(equals('b-2')));
      expect(
        identical(
          reconciled.blocks[0].contentIdentity,
          rawNext.blocks[0].contentIdentity,
        ),
        isTrue,
      );

      // Subsequent incremental edits on reconciled remain collision-free.
      const String editedTop =
          'Brand new top paragraph!\n\n'
          '# Original Heading\n\nOriginal paragraph.\n';
      final IncrementalParseResult afterInc = incremental.parseIncremental(
        editedTop,
        previousDocument: reconciled,
      );
      final Set<String> postIncIds = _blockIdSet(afterInc.document.blocks);
      expect(postIncIds.length, equals(3));
    });

    test('reconciles ListItemNodes across edits, moves, and splits', () {
      // Mutation: skip ListItemNode reconciliation when the enclosing ListNode contentHash changes.
      const String listV1 = '''# Tasks

- Alpha item
- Beta item
- Gamma item
- Delta item
- Epsilon item
''';
      const String listV2 = '''# Tasks

- Inserted top item
- Alpha item
- Gamma item
- Beta item edited
- Beta item
- Epsilon item
''';

      final MarkdownDocument prev = engine.parse(listV1);
      final MarkdownDocument rawNext = engine.parse(listV2);
      final MarkdownDocument reconciled = reconcileBlockIds(prev, rawNext);

      final ListNode prevList = prev.blocks[1] as ListNode;
      final ListNode rawNextList = rawNext.blocks[1] as ListNode;
      final ListNode recList = reconciled.blocks[1] as ListNode;

      // Enclosing ListNode changed items, so it keeps prevList.blockId with rawNextList's fresh contentIdentity.
      expect(recList.blockId, equals(prevList.blockId));
      expect(
        identical(recList.contentIdentity, prevList.contentIdentity),
        isFalse,
      );
      expect(
        identical(recList.contentIdentity, rawNextList.contentIdentity),
        isTrue,
      );
      expect(recList.span, equals(rawNextList.span));

      // Suffix item (Epsilon, index 4 -> 5) matched by suffix.
      expect(recList.items[5].blockId, equals(prevList.items[4].blockId));
      expect(
        identical(
          recList.items[5].contentIdentity,
          prevList.items[4].contentIdentity,
        ),
        isTrue,
      );
      expect(recList.items[5].span, equals(rawNextList.items[5].span));

      // Alpha (index 0 -> 1), Gamma (index 2 -> 2), and Beta (index 1 -> 4) matched by hash.
      expect(recList.items[1].blockId, equals(prevList.items[0].blockId));
      expect(
        identical(
          recList.items[1].contentIdentity,
          prevList.items[0].contentIdentity,
        ),
        isTrue,
      );
      expect(recList.items[1].span, equals(rawNextList.items[1].span));

      expect(recList.items[2].blockId, equals(prevList.items[2].blockId));
      expect(
        identical(
          recList.items[2].contentIdentity,
          prevList.items[2].contentIdentity,
        ),
        isTrue,
      );

      expect(recList.items[4].blockId, equals(prevList.items[1].blockId));
      expect(
        identical(
          recList.items[4].contentIdentity,
          prevList.items[1].contentIdentity,
        ),
        isTrue,
      );

      // Inserted (index 0) and edited (index 3) items have fresh contentIdentity and unique blockIds.
      expect(
        identical(
          recList.items[0].contentIdentity,
          rawNextList.items[0].contentIdentity,
        ),
        isTrue,
      );
      expect(
        identical(
          recList.items[3].contentIdentity,
          rawNextList.items[3].contentIdentity,
        ),
        isTrue,
      );

      final Set<String> itemIds = _blockIdSet(recList.items);
      expect(itemIds.length, equals(recList.items.length));

      // Splitting one list into two lists preserves ListItemNode ids and identities across both lists.
      const String splitSrc =
          '# Tasks\n\n- Alpha item\n- Beta item\n\n'
          '## Divider\n\n- Gamma item\n- Delta item\n- Epsilon item\n';
      final MarkdownDocument splitNext = engine.parse(splitSrc);
      final MarkdownDocument recSplit = reconcileBlockIds(prev, splitNext);
      final ListNode splitFirst = recSplit.blocks[1] as ListNode;
      final ListNode splitSecond = recSplit.blocks[3] as ListNode;
      expect(splitFirst.items[0].blockId, equals(prevList.items[0].blockId));
      expect(
        identical(
          splitFirst.items[0].contentIdentity,
          prevList.items[0].contentIdentity,
        ),
        isTrue,
      );
      expect(splitFirst.items[1].blockId, equals(prevList.items[1].blockId));
      expect(splitSecond.items[0].blockId, equals(prevList.items[2].blockId));
      expect(
        identical(
          splitSecond.items[0].contentIdentity,
          prevList.items[2].contentIdentity,
        ),
        isTrue,
      );
      expect(splitSecond.items[2].blockId, equals(prevList.items[4].blockId));
    });

    test('preserves metadata, footnotes, and HTML on reconcile', () {
      // Mutation: drop document metadata or alter rendered HTML during reconcileBlockIds.
      const String docV1 = '''---
title: Guide
---

# Intro

See ![diagram](https://example.com/a.png), [ref], HTML, and note[^n1].

[ref]: https://example.com/ref
*[HTML]: HyperText Markup Language
[^n1]: Footnote body.
''';
      const String docV2 = '''---
title: Guide
---

# Intro

Updated lead with ![diagram2](https://example.com/b.png), [ref], HTML, and note[^n1].

[ref]: https://example.com/ref
*[HTML]: HyperText Markup Language
[^n1]: Footnote body.
''';

      final MarkdownDocument prev = engine.parse(docV1);
      final MarkdownDocument next = engine.parse(docV2);
      final MarkdownDocument reconciled = reconcileBlockIds(prev, next);

      expect(reconciled.source, equals(next.source));
      expect(reconciled.options, equals(next.options));
      expect(reconciled.frontmatter, equals(next.frontmatter));
      expect(reconciled.outline, equals(next.outline));
      expect(
        reconciled.remoteImageAddresses,
        equals(next.remoteImageAddresses),
      );
      expect(reconciled.linkDefinitions, equals(next.linkDefinitions));
      expect(reconciled.abbreviations, equals(next.abbreviations));
      expect(reconciled.footnotes.length, equals(next.footnotes.length));
      expect(reconciled.toHtml(), equals(next.toHtml()));
      expect(reconciled.toPlainText(), equals(next.toPlainText()));
      expect(reconciled.toJson(), equals(next.toJson()));
    });
  });
}
