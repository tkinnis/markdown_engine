import 'dart:math' show Random;

import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/ast.dart';
import 'package:markdown_engine/src/block_direction.dart';
import 'package:markdown_engine/src/document.dart';
import 'package:markdown_engine/src/reconcile.dart';
import 'package:test/test.dart';

typedef _TestRun = (MarkdownDocument, ReconcileTelemetry);
typedef _BlockBuckets = Map<int, List<MarkdownBlockNode>>;
typedef _FootnotesByLabel = Map<String, FootnoteDefinitionNode>;
typedef _IdentitySeenMap = Map<Object, List<MarkdownBlockNode>>;
typedef _BlocksById = Map<String, MarkdownBlockNode>;
typedef _FrontmatterCtor =
    FrontmatterNode Function({
      required String blockId,
      required MarkdownFrontmatter frontmatter,
      SourceSpan span,
    });
typedef _HeadingCtor =
    HeadingNode Function({
      required String blockId,
      required int level,
      required String text,
      String? slug,
      String? explicitId,
      List<MarkdownInlineNode> children,
      bool isSetext,
      SourceSpan span,
    });
typedef _ParagraphCtor =
    ParagraphNode Function({
      required String blockId,
      List<MarkdownInlineNode> children,
      SourceSpan span,
    });
typedef _CodeBlockCtor =
    CodeBlockNode Function({
      required String blockId,
      required String literal,
      String info,
      String? language,
      bool isFenced,
      bool isFenceClosed,
      int codeUnitOffset,
      SourceSpan span,
    });
typedef _BlockQuoteCtor =
    BlockQuoteNode Function({
      required String blockId,
      List<MarkdownBlockNode> children,
      SourceSpan span,
    });
typedef _AlertCtor =
    AlertNode Function({
      required String blockId,
      required AlertKind kind,
      required String title,
      List<MarkdownBlockNode> children,
      SourceSpan span,
    });
typedef _ListCtor =
    ListNode Function({
      required String blockId,
      required bool ordered,
      int start,
      bool tight,
      String delimiter,
      List<ListItemNode> items,
      SourceSpan span,
    });
typedef _ListItemCtor =
    ListItemNode Function({
      required String blockId,
      bool? taskState,
      bool? tight,
      List<MarkdownBlockNode> children,
      SourceSpan span,
    });
typedef _TableCtor =
    TableNode Function({
      required String blockId,
      List<TableAlignment> alignments,
      List<TableCellNode> headers,
      List<List<TableCellNode>> rows,
      List<List<MarkdownBlockNode>> captions,
      SourceSpan span,
    });
typedef _ThematicBreakCtor =
    ThematicBreakNode Function({required String blockId, SourceSpan span});
typedef _HtmlBlockCtor =
    HtmlBlockNode Function({
      required String blockId,
      required String literal,
      int blockType,
      SourceSpan span,
    });
typedef _DetailsBlockCtor =
    DetailsBlockNode Function({
      required String blockId,
      required String summary,
      List<MarkdownInlineNode> summaryInlines,
      bool initiallyOpen,
      List<MarkdownBlockNode> children,
      SourceSpan span,
    });
typedef _AlignedBlockCtor =
    AlignedBlockNode Function({
      required String blockId,
      required TableAlignment alignment,
      List<MarkdownBlockNode> children,
      SourceSpan span,
    });
typedef _FigureBlockCtor =
    FigureBlockNode Function({
      required String blockId,
      List<MarkdownBlockNode> children,
      String? caption,
      List<MarkdownInlineNode> captionInlines,
      int? captionIndex,
      SourceSpan span,
    });
typedef _MathBlockCtor =
    MathBlockNode Function({
      required String blockId,
      required String latex,
      SourceSpan span,
    });
typedef _DefinitionListCtor =
    DefinitionListNode Function({
      required String blockId,
      List<DefinitionGroup> groups,
      SourceSpan span,
    });
typedef _FootnoteDefinitionCtor =
    FootnoteDefinitionNode Function({
      required String blockId,
      required String label,
      int index,
      List<MarkdownBlockNode> children,
      int referenceCount,
      SourceSpan span,
    });
typedef _FootnoteSectionCtor =
    FootnoteSectionNode Function({
      required String blockId,
      List<FootnoteDefinitionNode> definitions,
      SourceSpan span,
    });

final class _ExactSignature<T extends Object> {
  const _ExactSignature();
}

extension _ExactConstructorSignatureExt<T extends Object> on T {
  _ExactSignature<T Function(T)> get _exactSignature =>
      _ExactSignature<T Function(T)>();
}

void _expectExactConstructor<Expected extends Object>(
  _ExactSignature<Expected Function(Expected)> witness,
  Expected ctor,
) {
  expect(ctor, isA<Expected>());
  expect(witness, isA<_ExactSignature<Expected Function(Expected)>>());
}

void _expectSameIdentity(MarkdownBlockNode a, MarkdownBlockNode b) {
  expect(identical(a.contentIdentity, b.contentIdentity), isTrue);
}

final class _HashMutation {
  const _HashMutation({required this.label, required this.variant});

  final String label;
  final MarkdownBlockNode variant;
}

final class _BlockHashCase {
  const _BlockHashCase({
    required this.name,
    required this.base,
    required this.shiftedTwin,
    required this.mutations,
  });

  final String name;
  final MarkdownBlockNode base;
  final MarkdownBlockNode shiftedTwin;
  final List<_HashMutation> mutations;
}

List<MarkdownBlockNode> _allDocumentBlocks(MarkdownDocument doc) {
  final List<MarkdownBlockNode> out = <MarkdownBlockNode>[];
  final Set<Object> citedDefs = Set<Object>.identity();

  void walk(MarkdownBlockNode b) {
    out.add(b);
    switch (b) {
      case FrontmatterNode():
      case HeadingNode():
      case ParagraphNode():
      case CodeBlockNode():
      case TableNode():
      case ThematicBreakNode():
      case HtmlBlockNode():
      case MathBlockNode():
        break;
      case BlockQuoteNode():
        for (final MarkdownBlockNode c in b.children) {
          walk(c);
        }
      case AlertNode():
        for (final MarkdownBlockNode c in b.children) {
          walk(c);
        }
      case ListNode():
        for (final ListItemNode item in b.items) {
          walk(item);
        }
      case ListItemNode():
        for (final MarkdownBlockNode c in b.children) {
          walk(c);
        }
      case DetailsBlockNode():
        for (final MarkdownBlockNode c in b.children) {
          walk(c);
        }
      case AlignedBlockNode():
        for (final MarkdownBlockNode c in b.children) {
          walk(c);
        }
      case FigureBlockNode():
        for (final MarkdownBlockNode c in b.children) {
          walk(c);
        }
      case DefinitionListNode():
        for (final DefinitionGroup g in b.groups) {
          for (final List<MarkdownBlockNode> def in g.definitions) {
            for (final MarkdownBlockNode c in def) {
              walk(c);
            }
          }
        }
      case FootnoteDefinitionNode():
        for (final MarkdownBlockNode c in b.children) {
          walk(c);
        }
      case FootnoteSectionNode():
        for (final FootnoteDefinitionNode d in b.definitions) {
          citedDefs.add(d);
          walk(d);
        }
    }
  }

  for (final MarkdownBlockNode b in doc.blocks) {
    walk(b);
  }
  for (final FootnoteDefinitionNode d in doc.footnotes) {
    if (d.index > 0) {
      expect(citedDefs.contains(d), isTrue);
    } else {
      walk(d);
    }
  }
  return out;
}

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

    test(
      'fresh parse allocates no identity objects and leaves hash cache empty',
      () {
        // Mutation: allocate a separate identity object in createFrozen* again or populate _contentHashCache during parse.
        const String kitchenSink = '''---
title: Zero Alloc Identity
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
[^uncited]: Uncited footnote body.
''';

        late final MarkdownDocument doc;
        final int parseHashCalls = countBlockContentHashComputations(() {
          doc = engine.parse(kitchenSink);
        }).$2;
        expect(parseHashCalls, equals(0));

        final List<MarkdownBlockNode> allBlocks = _allDocumentBlocks(doc);
        final Set<Type> seenTypes = <Type>{};
        for (final MarkdownBlockNode block in allBlocks) {
          seenTypes.add(block.runtimeType);
          expect(identical(block.contentIdentity, block), isTrue);
          expect(hasCachedBlockContentHash(block), isFalse);
        }
        expect(seenTypes.length, equals(18));

        final StreamingMarkdownController stream = StreamingMarkdownController(
          engine: engine,
        );
        stream.append('# Stream Heading\n\nStream ');
        stream.append('paragraph.\n\n```dart\nint x = 1;\n');
        final MarkdownDocument streamedDoc = stream.append('int y = 2;\n');
        for (final MarkdownBlockNode block in _allDocumentBlocks(streamedDoc)) {
          expect(identical(block.contentIdentity, block), isTrue);
          expect(hasCachedBlockContentHash(block), isFalse);
        }

        const ParagraphNode constPara = ParagraphNode(
          blockId: 'fresh-const-p',
          children: <MarkdownInlineNode>[TextNode('const text')],
        );
        const ThematicBreakNode constHr = ThematicBreakNode(
          blockId: 'fresh-const-hr',
        );
        expect(identical(constPara.contentIdentity, constPara), isTrue);
        expect(hasCachedBlockContentHash(constPara), isFalse);
        expect(identical(constHr.contentIdentity, constHr), isTrue);
        expect(hasCachedBlockContentHash(constHr), isFalse);
      },
    );

    test(
      'public block constructors omit contentIdentity and support contentHash',
      () {
        // Mutation: put the contentIdentity parameter back on one public MarkdownBlockNode subtype constructor.
        const SourceSpan spanA = SourceSpan(
          startOffset: 0,
          endOffset: 12,
          startLine: 1,
          endLine: 1,
        );
        const SourceSpan spanB = SourceSpan(
          startOffset: 80,
          endOffset: 110,
          startLine: 9,
          endLine: 10,
        );

        const List<MarkdownBlockNode> constDefaults = <MarkdownBlockNode>[
          FrontmatterNode(
            blockId: 'pub-const-fm',
            frontmatter: MarkdownFrontmatter(raw: 'title: Public'),
          ),
          HeadingNode(blockId: 'pub-const-h', level: 2, text: 'Public Heading'),
          ParagraphNode(blockId: 'pub-const-p'),
          CodeBlockNode(blockId: 'pub-const-cb', literal: 'int x = 1;\n'),
          BlockQuoteNode(blockId: 'pub-const-bq'),
          AlertNode(blockId: 'pub-const-al', kind: AlertKind.tip, title: 'Tip'),
          ListNode(blockId: 'pub-const-ls', ordered: false),
          ListItemNode(blockId: 'pub-const-li'),
          TableNode(blockId: 'pub-const-tb'),
          ThematicBreakNode(blockId: 'pub-const-hr'),
          HtmlBlockNode(blockId: 'pub-const-hb', literal: '<div>pub</div>\n'),
          DetailsBlockNode(blockId: 'pub-const-dt', summary: 'Summary'),
          AlignedBlockNode(
            blockId: 'pub-const-ag',
            alignment: TableAlignment.center,
          ),
          FigureBlockNode(blockId: 'pub-const-fg'),
          MathBlockNode(blockId: 'pub-const-mb', latex: 'a + b'),
          DefinitionListNode(blockId: 'pub-const-dl'),
          FootnoteDefinitionNode(blockId: 'pub-const-fd', label: 'pub1'),
          FootnoteSectionNode(blockId: 'pub-const-fs'),
        ];

        // Exhaustively verify all 18 sealed MarkdownBlockNode subtypes expose
        // exact public constructor parameter lists without contentIdentity.
        final Set<Type> seenTypes = <Type>{};
        for (final MarkdownBlockNode node in constDefaults) {
          seenTypes.add(node.runtimeType);
          switch (node) {
            case FrontmatterNode():
              _expectExactConstructor<_FrontmatterCtor>(
                (FrontmatterNode.new)._exactSignature,
                FrontmatterNode.new,
              );
            case HeadingNode():
              _expectExactConstructor<_HeadingCtor>(
                (HeadingNode.new)._exactSignature,
                HeadingNode.new,
              );
            case ParagraphNode():
              _expectExactConstructor<_ParagraphCtor>(
                (ParagraphNode.new)._exactSignature,
                ParagraphNode.new,
              );
            case CodeBlockNode():
              _expectExactConstructor<_CodeBlockCtor>(
                (CodeBlockNode.new)._exactSignature,
                CodeBlockNode.new,
              );
            case BlockQuoteNode():
              _expectExactConstructor<_BlockQuoteCtor>(
                (BlockQuoteNode.new)._exactSignature,
                BlockQuoteNode.new,
              );
            case AlertNode():
              _expectExactConstructor<_AlertCtor>(
                (AlertNode.new)._exactSignature,
                AlertNode.new,
              );
            case ListNode():
              _expectExactConstructor<_ListCtor>(
                (ListNode.new)._exactSignature,
                ListNode.new,
              );
            case ListItemNode():
              _expectExactConstructor<_ListItemCtor>(
                (ListItemNode.new)._exactSignature,
                ListItemNode.new,
              );
            case TableNode():
              _expectExactConstructor<_TableCtor>(
                (TableNode.new)._exactSignature,
                TableNode.new,
              );
            case ThematicBreakNode():
              _expectExactConstructor<_ThematicBreakCtor>(
                (ThematicBreakNode.new)._exactSignature,
                ThematicBreakNode.new,
              );
            case HtmlBlockNode():
              _expectExactConstructor<_HtmlBlockCtor>(
                (HtmlBlockNode.new)._exactSignature,
                HtmlBlockNode.new,
              );
            case DetailsBlockNode():
              _expectExactConstructor<_DetailsBlockCtor>(
                (DetailsBlockNode.new)._exactSignature,
                DetailsBlockNode.new,
              );
            case AlignedBlockNode():
              _expectExactConstructor<_AlignedBlockCtor>(
                (AlignedBlockNode.new)._exactSignature,
                AlignedBlockNode.new,
              );
            case FigureBlockNode():
              _expectExactConstructor<_FigureBlockCtor>(
                (FigureBlockNode.new)._exactSignature,
                FigureBlockNode.new,
              );
            case MathBlockNode():
              _expectExactConstructor<_MathBlockCtor>(
                (MathBlockNode.new)._exactSignature,
                MathBlockNode.new,
              );
            case DefinitionListNode():
              _expectExactConstructor<_DefinitionListCtor>(
                (DefinitionListNode.new)._exactSignature,
                DefinitionListNode.new,
              );
            case FootnoteDefinitionNode():
              _expectExactConstructor<_FootnoteDefinitionCtor>(
                (FootnoteDefinitionNode.new)._exactSignature,
                FootnoteDefinitionNode.new,
              );
            case FootnoteSectionNode():
              _expectExactConstructor<_FootnoteSectionCtor>(
                (FootnoteSectionNode.new)._exactSignature,
                FootnoteSectionNode.new,
              );
          }
          expect(identical(node.contentIdentity, node), isTrue);
          expect(hasCachedBlockContentHash(node), isFalse);
        }
        expect(seenTypes.length, equals(18));

        for (final MarkdownBlockNode node in constDefaults) {
          late final int hash;
          final int firstCalls = countBlockContentHashComputations(() {
            hash = node.contentHash;
          }).$2;
          expect(firstCalls, equals(1));
          expect(hasCachedBlockContentHash(node), isTrue);

          final int repeatCalls = countBlockContentHashComputations(() {
            expect(node.contentHash, equals(hash));
            final MarkdownBlockNode shifted = node.shiftSpan(14, 2);
            expect(identical(shifted.contentIdentity, node), isTrue);
            expect(hasCachedBlockContentHash(shifted), isTrue);
            expect(shifted.contentHash, equals(hash));
          }).$2;
          expect(repeatCalls, equals(0));
        }

        // Build all 18 subtypes at runtime through the public constructor
        // tear-offs with populated children and verify contentHash and
        // reconcileBlockIds work cleanly on public-constructed trees.
        List<MarkdownBlockNode> buildPublicSuite(String tag, SourceSpan span) {
          ParagraphNode leaf(String suffix, String text) => (ParagraphNode.new)(
            blockId: '$tag-leaf-$suffix',
            children: <MarkdownInlineNode>[TextNode(text, span: span)],
            span: span,
          );

          final ListItemNode listChildItem = (ListItemNode.new)(
            blockId: '$tag-ls-item',
            taskState: true,
            children: <MarkdownBlockNode>[leaf('ls', 'Public list item')],
            span: span,
          );
          final FootnoteDefinitionNode citedDef = (FootnoteDefinitionNode.new)(
            blockId: '$tag-fs-def',
            label: 'pub-cited',
            index: 1,
            referenceCount: 1,
            children: <MarkdownBlockNode>[leaf('fs', 'Public cited note')],
            span: span,
          );

          return <MarkdownBlockNode>[
            (FrontmatterNode.new)(
              blockId: '$tag-fm',
              frontmatter: const MarkdownFrontmatter(
                raw: 'mode: public',
                entries: <String, Object?>{'mode': 'public'},
              ),
              span: span,
            ),
            (HeadingNode.new)(
              blockId: '$tag-h',
              level: 3,
              text: 'Public Section',
              slug: 'public-section',
              explicitId: 'pub-sec',
              children: <MarkdownInlineNode>[
                TextNode('Public Section', span: span),
              ],
              span: span,
            ),
            (ParagraphNode.new)(
              blockId: '$tag-p',
              children: <MarkdownInlineNode>[
                TextNode('Public body', span: span),
              ],
              span: span,
            ),
            (CodeBlockNode.new)(
              blockId: '$tag-cb',
              literal: 'return 42;\n',
              info: 'dart',
              language: 'dart',
              isFenced: true,
              codeUnitOffset: span.startOffset,
              span: span,
            ),
            (BlockQuoteNode.new)(
              blockId: '$tag-bq',
              children: <MarkdownBlockNode>[leaf('bq', 'Quoted')],
              span: span,
            ),
            (AlertNode.new)(
              blockId: '$tag-al',
              kind: AlertKind.important,
              title: 'Important',
              children: <MarkdownBlockNode>[leaf('al', 'Alert body')],
              span: span,
            ),
            (ListNode.new)(
              blockId: '$tag-ls',
              ordered: true,
              start: 2,
              tight: false,
              delimiter: '.',
              items: <ListItemNode>[listChildItem],
              span: span,
            ),
            (ListItemNode.new)(
              blockId: '$tag-li',
              taskState: false,
              children: <MarkdownBlockNode>[leaf('li', 'Standalone item')],
              span: span,
            ),
            (TableNode.new)(
              blockId: '$tag-tb',
              alignments: const <TableAlignment>[TableAlignment.left],
              headers: <TableCellNode>[
                TableCellNode(
                  alignment: TableAlignment.left,
                  children: <MarkdownInlineNode>[TextNode('Col', span: span)],
                  span: span,
                ),
              ],
              rows: <List<TableCellNode>>[
                <TableCellNode>[
                  TableCellNode(
                    alignment: TableAlignment.left,
                    children: <MarkdownInlineNode>[TextNode('Val', span: span)],
                    span: span,
                  ),
                ],
              ],
              span: span,
            ),
            (ThematicBreakNode.new)(blockId: '$tag-hr', span: span),
            (HtmlBlockNode.new)(
              blockId: '$tag-hb',
              literal: '<section>ok</section>\n',
              blockType: 6,
              span: span,
            ),
            (DetailsBlockNode.new)(
              blockId: '$tag-dt',
              summary: 'Open',
              summaryInlines: <MarkdownInlineNode>[
                TextNode('Open', span: span),
              ],
              initiallyOpen: true,
              children: <MarkdownBlockNode>[leaf('dt', 'Details body')],
              span: span,
            ),
            (AlignedBlockNode.new)(
              blockId: '$tag-ag',
              alignment: TableAlignment.right,
              children: <MarkdownBlockNode>[leaf('ag', 'Right body')],
              span: span,
            ),
            (FigureBlockNode.new)(
              blockId: '$tag-fg',
              children: <MarkdownBlockNode>[leaf('fg', 'Figure body')],
              caption: 'Fig 1',
              captionInlines: <MarkdownInlineNode>[
                TextNode('Fig 1', span: span),
              ],
              span: span,
            ),
            (MathBlockNode.new)(
              blockId: '$tag-mb',
              latex: r'\alpha + \beta',
              span: span,
            ),
            (DefinitionListNode.new)(
              blockId: '$tag-dl',
              groups: <DefinitionGroup>[
                DefinitionGroup(
                  term: <MarkdownInlineNode>[TextNode('Term', span: span)],
                  definitions: <List<MarkdownBlockNode>>[
                    <MarkdownBlockNode>[leaf('dl', 'Definition body')],
                  ],
                  span: span,
                ),
              ],
              span: span,
            ),
            (FootnoteDefinitionNode.new)(
              blockId: '$tag-fd',
              label: 'pub-uncited',
              index: 0,
              referenceCount: 0,
              children: <MarkdownBlockNode>[leaf('fd', 'Uncited note')],
              span: span,
            ),
            (FootnoteSectionNode.new)(
              blockId: '$tag-fs',
              definitions: <FootnoteDefinitionNode>[citedDef],
              span: span,
            ),
          ];
        }

        final List<MarkdownBlockNode> suiteA = buildPublicSuite('pub-a', spanA);
        final List<MarkdownBlockNode> suiteB = buildPublicSuite('pub-b', spanB);
        expect(suiteA.length, equals(18));
        expect(suiteB.length, equals(18));

        for (int i = 0; i < suiteA.length; i++) {
          final MarkdownBlockNode a = suiteA[i];
          final MarkdownBlockNode b = suiteB[i];
          expect(identical(a.contentIdentity, a), isTrue);
          expect(identical(b.contentIdentity, b), isTrue);
          expect(identical(a.contentIdentity, b.contentIdentity), isFalse);
          expect(hasCachedBlockContentHash(a), isFalse);
          expect(hasCachedBlockContentHash(b), isFalse);

          final int hashA = a.contentHash;
          final int hashB = b.contentHash;
          expect(hashB, equals(hashA));
          expect(hasCachedBlockContentHash(a), isTrue);
          expect(hasCachedBlockContentHash(b), isTrue);
        }

        final List<MarkdownBlockNode> topA = <MarkdownBlockNode>[
          for (final MarkdownBlockNode n in suiteA)
            if (n is! ListItemNode && n is! FootnoteDefinitionNode) n,
        ];
        final List<MarkdownBlockNode> topB = <MarkdownBlockNode>[
          for (final MarkdownBlockNode n in suiteB)
            if (n is! ListItemNode && n is! FootnoteDefinitionNode) n,
        ];
        expect(topA.length, equals(16));

        final FootnoteDefinitionNode uncitedA =
            suiteA[16] as FootnoteDefinitionNode;
        final FootnoteDefinitionNode uncitedB =
            suiteB[16] as FootnoteDefinitionNode;

        final MarkdownDocument docPrev = MarkdownDocument(
          source: 'prev',
          blocks: <MarkdownBlockNode>[
            const HeadingNode(
              blockId: 'pub-lead-prev',
              level: 1,
              text: 'Prev Lead',
            ),
            ...topA,
            const ParagraphNode(
              blockId: 'pub-tail-prev',
              children: <MarkdownInlineNode>[TextNode('Prev Tail')],
            ),
          ],
          footnotes: <FootnoteDefinitionNode>[uncitedA],
        );
        final MarkdownDocument docNext = MarkdownDocument(
          source: 'next',
          blocks: <MarkdownBlockNode>[
            const HeadingNode(
              blockId: 'pub-lead-next',
              level: 1,
              text: 'Next Lead',
            ),
            ...topB,
            const ParagraphNode(
              blockId: 'pub-tail-next',
              children: <MarkdownInlineNode>[TextNode('Next Tail')],
            ),
          ],
          footnotes: <FootnoteDefinitionNode>[uncitedB],
        );

        final MarkdownDocument reconciled = reconcileBlockIds(docPrev, docNext);
        expect(reconciled.blocks.length, equals(18));
        for (int i = 0; i < topA.length; i++) {
          final MarkdownBlockNode prevNode = topA[i];
          final MarkdownBlockNode recNode = reconciled.blocks[i + 1];
          expect(recNode.blockId, equals(prevNode.blockId));
          expect(recNode.span, equals(topB[i].span));
          _expectSameIdentity(recNode, prevNode);
          final int cachedReads = countBlockContentHashComputations(() {
            expect(recNode.contentHash, equals(prevNode.contentHash));
          }).$2;
          expect(cachedReads, equals(0));
        }
        expect(reconciled.footnotes.single.blockId, equals(uncitedA.blockId));
        _expectSameIdentity(reconciled.footnotes.single, uncitedA);
      },
    );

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

    test('every block type carries contentIdentity through fresh, shifted, '
        'and rebound copies without recomputing contentHash', () {
      // Mutation: drop `contentIdentity:` from CodeBlockNode.shiftSpan, so a
      // shifted code block becomes its own identity.
      const String source = '''---
title: Carry Suite
---

# Heading {#h}

Paragraph with `code`.

```dart
final int x = 1;
```

    indented code

> Quote.

> [!NOTE]
> Alert.

- [ ] Task
- [x] Done
  - Nested

| A | B |
| :- | -: |
| 1 | 2 |

---

<div>raw</div>

<details open>
<summary>Sum</summary>

Body.
</details>

<div align="center">

Centered.
</div>

<figure>

Figure text.

<figcaption>Cap</figcaption>
</figure>

\$\$
x^2
\$\$

Term
: Definition

Ref[^1].

[^1]: Note.
''';
      final MarkdownDocument doc = engine.parse(source);
      final List<MarkdownBlockNode> all = _allDocumentBlocks(doc);
      final Set<Type> seenTypes = <Type>{};
      // Each copy is shifted forward and then back by the negated delta.
      const List<(int, int)> deltas = <(int, int)>[
        (7, 0),
        (0, 2),
        (5, 3),
        (1 << 40, 1 << 20),
      ];

      void expectShifted(
        MarkdownBlockNode copy,
        SourceSpan from,
        int d,
        int l,
      ) {
        expect(copy.span.startOffset, equals(from.startOffset + d));
        expect(copy.span.endOffset, equals(from.endOffset + d));
        expect(
          copy.span.startLine,
          equals(from.startLine == 0 ? 0 : from.startLine + l),
        );
        expect(
          copy.span.endLine,
          equals(from.endLine == 0 ? 0 : from.endLine + l),
        );
        expect(copy.span, equals(from.shift(d, l)));
      }

      for (final MarkdownBlockNode fresh in all) {
        seenTypes.add(fresh.runtimeType);
        expect(identical(fresh.contentIdentity, fresh), isTrue);
        expect(identical(fresh.shiftSpan(0, 0), fresh), isTrue);
        final int hash = fresh.contentHash;

        final MarkdownBlockNode rebound = rebindBlockIdsWithAllocator(
          fresh,
          (String id) => '$id-r',
        );
        expect(identical(rebound.contentIdentity, fresh), isTrue);

        for (final (int d, int l) in deltas) {
          final (
            List<MarkdownBlockNode> copies,
            int recomputed,
          ) = countBlockContentHashComputations(() {
            final MarkdownBlockNode shifted = fresh.shiftSpan(d, l);
            final MarkdownBlockNode shiftedTwice = shifted.shiftSpan(-d, -l);
            final MarkdownBlockNode reboundShifted = rebound.shiftSpan(d, l);
            for (final MarkdownBlockNode c in <MarkdownBlockNode>[
              shifted,
              shiftedTwice,
              reboundShifted,
            ]) {
              expect(c.contentHash, equals(hash));
            }
            return <MarkdownBlockNode>[shifted, shiftedTwice, reboundShifted];
          });
          expect(recomputed, equals(0), reason: '${fresh.runtimeType}');
          final [
            MarkdownBlockNode shifted,
            MarkdownBlockNode shiftedTwice,
            MarkdownBlockNode reboundShifted,
          ] = copies;
          for (final MarkdownBlockNode c in copies) {
            expect(c.runtimeType, equals(fresh.runtimeType));
            expect(
              identical(c.contentIdentity, fresh),
              isTrue,
              reason: '${fresh.runtimeType} shifted by ($d, $l)',
            );
          }
          expect(shifted.blockId, equals(fresh.blockId));
          expect(reboundShifted.blockId, equals(rebound.blockId));
          expectShifted(shifted, fresh.span, d, l);
          expectShifted(shiftedTwice, shifted.span, -d, -l);
          expect(shiftedTwice.span, equals(fresh.span));
          expectShifted(reboundShifted, rebound.span, d, l);
          expect(shifted.toPlainText(), equals(fresh.toPlainText()));
        }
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

    test('memoizes contentHash on parsed and streamed block nodes', () {
      // Mutation: omit storing computed hashes in _contentHashCache[contentIdentity] or fail to forward contentIdentity in shiftSpan.
      const String kitchenSink = '''---
title: Memo Suite
---

# Heading

Paragraph text.

```dart
int a = 1;
```

> Quote

> [!NOTE]
> Alert

- Item

| A |
| - |
| 1 |

---

<div>html</div>

<details>
<summary>Sum</summary>

Body
</details>

<div align="center">

Aligned
</div>

<figure>

Fig body

<figcaption>Cap</figcaption>
</figure>

\$\$
x + 1
\$\$

Term
: Def

Cite[^m1].

[^m1]: Footnote text.
''';

      int countHashes(void Function() fn) {
        return countBlockContentHashComputations(fn).$2;
      }

      late final MarkdownDocument doc;
      final int parseCount = countHashes(() {
        doc = engine.parse(kitchenSink);
      });
      expect(parseCount, equals(0));

      for (final MarkdownBlockNode block in doc.blocks) {
        expect(hasCachedBlockContentHash(block), isFalse);
      }

      final int firstCount = countHashes(() {
        for (final MarkdownBlockNode block in doc.blocks) {
          block.contentHash;
        }
      });
      expect(firstCount, greaterThanOrEqualTo(doc.blocks.length));

      for (final MarkdownBlockNode block in doc.blocks) {
        expect(hasCachedBlockContentHash(block), isTrue);
      }

      final int secondCount = countHashes(() {
        for (final MarkdownBlockNode block in doc.blocks) {
          final int h = block.contentHash;
          final MarkdownBlockNode shifted = block.shiftSpan(16, 2);
          expect(hasCachedBlockContentHash(shifted), isTrue);
          expect(shifted.contentHash, equals(h));
        }
      });
      expect(secondCount, equals(0));

      // Verify streaming open-fenced-code fast path (streaming.dart) also caches contentHash per node.
      final StreamingMarkdownController stream = StreamingMarkdownController(
        engine: engine,
      );
      stream.append('```dart\nfinal int x = 1;\n');
      final MarkdownDocument streamedDoc = stream.append('final int y = 2;\n');
      final MarkdownBlockNode activeCode = streamedDoc.blocks.single;
      expect(activeCode, isA<CodeBlockNode>());
      expect(hasCachedBlockContentHash(activeCode), isFalse);
      late final int hash1;
      final int codeRun1 = countHashes(() {
        hash1 = activeCode.contentHash;
      });
      expect(codeRun1, equals(1));
      expect(hasCachedBlockContentHash(activeCode), isTrue);
      late final int hash2;
      final int codeRun2 = countHashes(() {
        hash2 = activeCode.contentHash;
      });
      expect(hash2, equals(hash1));
      expect(codeRun2, equals(0));
    });

    test(
      'reuses cached contentHash on second read, shiftSpan, const, and rebind',
      () {
        // Mutation: key _contentHashCache by node without forwarding contentIdentity, or recompute _computeContentHash on a second read.
        int countHashes(void Function() fn) {
          return countBlockContentHashComputations(fn).$2;
        }

        const ParagraphNode constPara = ParagraphNode(
          blockId: 'const-hash-p',
          children: <MarkdownInlineNode>[TextNode('const hash payload')],
          span: SourceSpan(
            startOffset: 0,
            endOffset: 18,
            startLine: 1,
            endLine: 1,
          ),
        );
        const HeadingNode constHeading = HeadingNode(
          blockId: 'const-hash-h',
          level: 2,
          text: 'Const Heading',
          slug: 'const-heading',
          children: <MarkdownInlineNode>[TextNode('Const Heading')],
          span: SourceSpan(
            startOffset: 20,
            endOffset: 36,
            startLine: 3,
            endLine: 3,
          ),
        );

        expect(hasCachedBlockContentHash(constPara), isFalse);
        expect(hasCachedBlockContentHash(constHeading), isFalse);

        late final int pHash;
        final int pFirstCalls = countHashes(() {
          pHash = constPara.contentHash;
        });
        late final int hHash;
        final int hFirstCalls = countHashes(() {
          hHash = constHeading.contentHash;
        });
        expect(pFirstCalls, equals(1));
        expect(hFirstCalls, equals(1));
        expect(hasCachedBlockContentHash(constPara), isTrue);
        expect(hasCachedBlockContentHash(constHeading), isTrue);

        final int constRepeatAndShiftCalls = countHashes(() {
          expect(constPara.contentHash, equals(pHash));
          expect(constHeading.contentHash, equals(hHash));

          final ParagraphNode shiftedP1 = constPara.shiftSpan(10, 2);
          final ParagraphNode shiftedP2 = shiftedP1.shiftSpan(6, 1);
          expect(identical(shiftedP1.contentIdentity, constPara), isTrue);
          expect(identical(shiftedP2.contentIdentity, constPara), isTrue);
          expect(hasCachedBlockContentHash(shiftedP1), isTrue);
          expect(hasCachedBlockContentHash(shiftedP2), isTrue);
          expect(shiftedP1.contentHash, equals(pHash));
          expect(shiftedP2.contentHash, equals(pHash));

          final HeadingNode shiftedH = constHeading.shiftSpan(14, 3);
          expect(identical(shiftedH.contentIdentity, constHeading), isTrue);
          expect(hasCachedBlockContentHash(shiftedH), isTrue);
          expect(shiftedH.contentHash, equals(hHash));
        });
        expect(constRepeatAndShiftCalls, equals(0));

        // Nested containers also copy cached hashes to shifted child blocks.
        const String nestedSource = '''> Quoted child

- List child

<details>
<summary>Sum</summary>

Details child
</details>

Term
: Definition child

Cite[^n1].

[^n1]: Footnote child.
''';
        final MarkdownDocument nestedDoc = engine.parse(nestedSource);
        final int initialNestedCalls = countHashes(() {
          for (final MarkdownBlockNode b in nestedDoc.blocks) {
            b.contentHash;
          }
        });
        expect(initialNestedCalls, greaterThan(nestedDoc.blocks.length));

        final int shiftedNestedCalls = countHashes(() {
          for (final MarkdownBlockNode b in nestedDoc.blocks) {
            final int expected = b.contentHash;
            final MarkdownBlockNode shifted = b.shiftSpan(32, 4);
            expect(identical(shifted.contentIdentity, b), isTrue);
            expect(hasCachedBlockContentHash(shifted), isTrue);
            expect(shifted.contentHash, equals(expected));

            if (shifted is BlockQuoteNode) {
              final MarkdownBlockNode child = shifted.children.single;
              expect(hasCachedBlockContentHash(child), isTrue);
              child.contentHash;
            } else if (shifted is ListNode) {
              final ListItemNode item = shifted.items.single;
              expect(hasCachedBlockContentHash(item), isTrue);
              item.contentHash;
              final MarkdownBlockNode itemChild = item.children.single;
              expect(hasCachedBlockContentHash(itemChild), isTrue);
              itemChild.contentHash;
            } else if (shifted is DetailsBlockNode) {
              final MarkdownBlockNode child = shifted.children.single;
              expect(hasCachedBlockContentHash(child), isTrue);
              child.contentHash;
            } else if (shifted is DefinitionListNode) {
              final MarkdownBlockNode child =
                  shifted.groups.single.definitions.single.single;
              expect(hasCachedBlockContentHash(child), isTrue);
              child.contentHash;
            } else if (shifted is FootnoteSectionNode) {
              final FootnoteDefinitionNode def = shifted.definitions.single;
              expect(hasCachedBlockContentHash(def), isTrue);
              def.contentHash;
              final MarkdownBlockNode defChild = def.children.single;
              expect(hasCachedBlockContentHash(defChild), isTrue);
              defChild.contentHash;
            }
          }
        });
        expect(shiftedNestedCalls, equals(0));

        // Cached hashes survive across reconcileBlockIds (rebindMatchedBlock and rebindBlockIdsWithAllocator).
        const String codeTail = 'Keep alpha.\n\n```dart\nint k = 1;\n```';
        const String r1Source = '# Top v1\n\nOld.\n\n$codeTail\n\nFooter v1.\n';
        const String r2Source = '# Top v2\n\nNew.\n\n$codeTail\n\nFooter v2.\n';
        const String r3Source = '# Top v3\n\nNew.\n\n$codeTail\n\nFooter v3.\n';

        final MarkdownDocument doc1 = engine.parse(r1Source);
        final MarkdownDocument doc2 = engine.parse(r2Source);
        final MarkdownDocument rec1 = reconcileBlockIds(doc1, doc2);
        for (final MarkdownBlockNode b in rec1.blocks) {
          expect(hasCachedBlockContentHash(b), isTrue);
        }
        final int rec1ReadCalls = countHashes(() {
          for (final MarkdownBlockNode b in rec1.blocks) {
            b.contentHash;
          }
        });
        expect(rec1ReadCalls, equals(0));

        final MarkdownDocument doc3 = engine.parse(r3Source);
        late final MarkdownDocument rec2;
        final int nextKeystrokeCalls = countHashes(() {
          rec2 = reconcileBlockIds(rec1, doc3);
        });
        expect(nextKeystrokeCalls, equals(doc3.blocks.length));
        expect(rec2.blocks[1].blockId, equals(rec1.blocks[1].blockId));
        _expectSameIdentity(rec2.blocks[1], rec1.blocks[1]);
        expect(rec2.blocks[2].blockId, equals(doc1.blocks[2].blockId));
        _expectSameIdentity(rec2.blocks[2], doc1.blocks[2]);
      },
    );

    test(
      'shiftSpan and rebind* touch the hash cache zero times and reuse hashes',
      () {
        // Mutation: copy the _contentHashCache entry again in shiftSpan, rebindMatchedBlock, or rebindBlockIdsWithAllocator.
        int seq = 0;

        int countHashes(void Function() fn) {
          return countBlockContentHashComputations(fn).$2;
        }

        int countTouches(void Function() fn) {
          return countBlockContentHashCacheTouches(fn).$2;
        }

        String keepId(String id) {
          return id;
        }

        String allocId(String _) {
          return 'r-${seq++}';
        }

        final List<MarkdownBlockNode> targets = <MarkdownBlockNode>[];
        final List<int> targetHashes = <int>[];

        void addTarget(MarkdownBlockNode node, int expected) {
          targets.add(node);
          targetHashes.add(expected);
        }

        const String body = '''# Heading One {#h1}

Paragraph with *emphasis* and `code`.

```dart
int x = 1;
```

> Quoted paragraph.

> [!NOTE]
> Alert paragraph.

- [ ] First task
- [x] Second task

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

[^fn1]: Cited footnote body.
[^uncited]: Uncited footnote body.
''';
        const String kitchenSink = '---\ntitle: Zero Touch\n---\n\n$body';

        final MarkdownDocument doc = engine.parse(kitchenSink);
        final MarkdownDocument docSame = engine.parse(kitchenSink);
        final MarkdownDocument docLead = engine.parse('Lead.\n\n$body');

        const ParagraphNode constPara = ParagraphNode(
          blockId: 'const-zt-p',
          children: <MarkdownInlineNode>[TextNode('const zero-touch text')],
          span: SourceSpan(
            startOffset: 0,
            endOffset: 21,
            startLine: 1,
            endLine: 1,
          ),
        );

        // 1. Before any hash is cached: shiftSpan and rebind* touch the cache 0 times.
        final int preTouches = countTouches(() {
          final int preHashes = countHashes(() {
            constPara.shiftSpan(12, 2);
            for (int i = 0; i < doc.blocks.length; i++) {
              final MarkdownBlockNode b = doc.blocks[i];
              b.shiftSpan(24, 3);
              rebindMatchedBlock(b, docSame.blocks[i]);
              rebindMatchedBlock(b, docSame.blocks[i].shiftSpan(24, 3));
              if (i > 0) {
                rebindMatchedBlock(b, docLead.blocks[i]);
              }
              rebindBlockIdsWithAllocator(b, keepId);
              rebindBlockIdsWithAllocator(b, allocId);
            }
            for (final FootnoteDefinitionNode fn in doc.footnotes) {
              if (fn.index == 0) {
                fn.shiftSpan(24, 3);
                rebindBlockIdsWithAllocator(fn, allocId);
              }
            }
          });
          expect(preHashes, equals(0));
        });
        expect(preTouches, equals(0));

        // 2. Compute every block's contentHash once (proving the cache-touch hook records accesses).
        final List<int> expectedHashes = <int>[];
        late final int expectedUncitedHash;
        late final int expectedConstHash;
        int populateHashes = 0;
        final int populateTouches = countTouches(() {
          final int hashes = countHashes(() {
            expectedConstHash = constPara.contentHash;
            for (final MarkdownBlockNode b in doc.blocks) {
              expectedHashes.add(b.contentHash);
            }
            expectedUncitedHash = doc.footnotes.last.contentHash;
          });
          populateHashes = hashes;
        });
        expect(populateHashes, greaterThan(doc.blocks.length));
        expect(populateTouches, greaterThanOrEqualTo(populateHashes * 2));

        // 3. With hashes cached: shiftSpan and rebind* touch cache 0 times.
        final int shiftTouches = countTouches(() {
          final int shiftHashes = countHashes(() {
            final ParagraphNode sc1 = constPara.shiftSpan(18, 2);
            final ParagraphNode sc2 = sc1.shiftSpan(9, 1);
            addTarget(sc1, expectedConstHash);
            addTarget(sc2, expectedConstHash);

            for (int i = 0; i < doc.blocks.length; i++) {
              final MarkdownBlockNode b = doc.blocks[i];
              final int exp = expectedHashes[i];
              final MarkdownBlockNode s1 = b.shiftSpan(32, 4);
              final MarkdownBlockNode s2 = s1.shiftSpan(16, 2);
              addTarget(s1, exp);
              addTarget(s2, exp);
              final MarkdownBlockNode m1 = docSame.blocks[i];
              final MarkdownBlockNode r1 = rebindMatchedBlock(b, m1);
              addTarget(r1, exp);
              if (i > 0) {
                final MarkdownBlockNode m2 = docLead.blocks[i];
                final MarkdownBlockNode r2 = rebindMatchedBlock(b, m2);
                addTarget(r2, exp);
              }
              final Object sameId = rebindBlockIdsWithAllocator(b, keepId);
              expect(identical(sameId, b), isTrue);
              addTarget(rebindBlockIdsWithAllocator(b, allocId), exp);
            }

            final FootnoteDefinitionNode u = doc.footnotes.last;
            final int uExp = expectedUncitedHash;
            addTarget(u.shiftSpan(28, 3), uExp);
            addTarget(rebindBlockIdsWithAllocator(u, allocId), uExp);
          });
          expect(shiftHashes, equals(0));
        });
        expect(shiftTouches, equals(0));

        // 4. Cached hashes are reused across shifts and rebinds with 0 work.
        int reuseHashes = 0;
        final int reuseTouches = countTouches(() {
          final int hashes = countHashes(() {
            for (int i = 0; i < targets.length; i++) {
              expect(targets[i].contentHash, equals(targetHashes[i]));
            }
          });
          reuseHashes = hashes;
        });
        expect(reuseHashes, equals(0));
        expect(reuseTouches, equals(targets.length));
      },
    );

    test(
      'hashes every structural field across all 18 MarkdownBlockNode subtypes',
      () {
        // Mutation: drop any structural field or subtype discriminator tag from _computeContentHash on any of the 18 MarkdownBlockNode subtypes.
        const SourceSpan spanA = SourceSpan(
          startOffset: 0,
          endOffset: 10,
          startLine: 1,
          endLine: 2,
        );
        const SourceSpan spanB = SourceSpan(
          startOffset: 120,
          endOffset: 160,
          startLine: 15,
          endLine: 19,
        );

        const ParagraphNode childAlpha = ParagraphNode(
          blockId: 'c-1',
          children: <MarkdownInlineNode>[TextNode('Alpha')],
          span: spanA,
        );
        const ParagraphNode childAlphaShifted = ParagraphNode(
          blockId: 'c-99',
          children: <MarkdownInlineNode>[TextNode('Alpha', span: spanB)],
          span: spanB,
        );
        const ParagraphNode childBeta = ParagraphNode(
          blockId: 'c-1',
          children: <MarkdownInlineNode>[TextNode('Beta')],
          span: spanA,
        );

        const Map<String, Object?> fm1 = <String, Object?>{'title': 'One'};
        const Map<String, Object?> fm2 = <String, Object?>{'title': 'Two'};

        final List<_BlockHashCase> cases = <_BlockHashCase>[
          _BlockHashCase(
            name: 'FrontmatterNode',
            base: FrontmatterNode(
              blockId: 'fm-a',
              frontmatter: MarkdownFrontmatter(
                format: 'yaml',
                raw: 'title: One',
                entries: fm1,
              ),
              span: spanA,
            ),
            shiftedTwin: FrontmatterNode(
              blockId: 'fm-b',
              frontmatter: MarkdownFrontmatter(
                format: 'yaml',
                raw: 'title: One',
                entries: fm1,
              ),
              span: spanB,
            ),
            mutations: <_HashMutation>[
              _HashMutation(
                label: 'drop FrontmatterNode.format',
                variant: FrontmatterNode(
                  blockId: 'fm-a',
                  frontmatter: MarkdownFrontmatter(
                    format: 'toml',
                    raw: 'title: One',
                    entries: fm1,
                  ),
                  span: spanA,
                ),
              ),
              _HashMutation(
                label: 'drop FrontmatterNode.raw',
                variant: FrontmatterNode(
                  blockId: 'fm-a',
                  frontmatter: MarkdownFrontmatter(
                    format: 'yaml',
                    raw: 'title: "One"',
                    entries: fm1,
                  ),
                  span: spanA,
                ),
              ),
              _HashMutation(
                label: 'drop FrontmatterNode.entries',
                variant: FrontmatterNode(
                  blockId: 'fm-a',
                  frontmatter: MarkdownFrontmatter(
                    format: 'yaml',
                    raw: 'title: One',
                    entries: fm2,
                  ),
                  span: spanA,
                ),
              ),
            ],
          ),
          const _BlockHashCase(
            name: 'HeadingNode',
            base: HeadingNode(
              blockId: 'h-a',
              level: 2,
              text: 'Intro',
              slug: 'intro',
              explicitId: 'custom-intro',
              children: <MarkdownInlineNode>[TextNode('Intro')],
              isSetext: false,
              span: spanA,
            ),
            shiftedTwin: HeadingNode(
              blockId: 'h-b',
              level: 2,
              text: 'Intro',
              slug: 'intro',
              explicitId: 'custom-intro',
              children: <MarkdownInlineNode>[TextNode('Intro', span: spanB)],
              isSetext: false,
              span: spanB,
            ),
            mutations: <_HashMutation>[
              _HashMutation(
                label: 'drop HeadingNode.level',
                variant: HeadingNode(
                  blockId: 'h-a',
                  level: 3,
                  text: 'Intro',
                  slug: 'intro',
                  explicitId: 'custom-intro',
                  children: <MarkdownInlineNode>[TextNode('Intro')],
                  isSetext: false,
                  span: spanA,
                ),
              ),
              _HashMutation(
                label: 'drop HeadingNode.text',
                variant: HeadingNode(
                  blockId: 'h-a',
                  level: 2,
                  text: 'Intro!',
                  slug: 'intro',
                  explicitId: 'custom-intro',
                  children: <MarkdownInlineNode>[TextNode('Intro')],
                  isSetext: false,
                  span: spanA,
                ),
              ),
              _HashMutation(
                label: 'drop HeadingNode.slug',
                variant: HeadingNode(
                  blockId: 'h-a',
                  level: 2,
                  text: 'Intro',
                  slug: 'intro-1',
                  explicitId: 'custom-intro',
                  children: <MarkdownInlineNode>[TextNode('Intro')],
                  isSetext: false,
                  span: spanA,
                ),
              ),
              _HashMutation(
                label: 'drop HeadingNode.explicitId',
                variant: HeadingNode(
                  blockId: 'h-a',
                  level: 2,
                  text: 'Intro',
                  slug: 'intro',
                  explicitId: 'other-id',
                  children: <MarkdownInlineNode>[TextNode('Intro')],
                  isSetext: false,
                  span: spanA,
                ),
              ),
              _HashMutation(
                label: 'drop HeadingNode.isSetext',
                variant: HeadingNode(
                  blockId: 'h-a',
                  level: 2,
                  text: 'Intro',
                  slug: 'intro',
                  explicitId: 'custom-intro',
                  children: <MarkdownInlineNode>[TextNode('Intro')],
                  isSetext: true,
                  span: spanA,
                ),
              ),
              _HashMutation(
                label: 'drop HeadingNode.children',
                variant: HeadingNode(
                  blockId: 'h-a',
                  level: 2,
                  text: 'Intro',
                  slug: 'intro',
                  explicitId: 'custom-intro',
                  children: <MarkdownInlineNode>[
                    EmphasisNode(
                      delimiter: '*',
                      children: <MarkdownInlineNode>[TextNode('Intro')],
                    ),
                  ],
                  isSetext: false,
                  span: spanA,
                ),
              ),
            ],
          ),
          const _BlockHashCase(
            name: 'ParagraphNode',
            base: ParagraphNode(
              blockId: 'p-a',
              children: <MarkdownInlineNode>[TextNode('Hello world')],
              span: spanA,
            ),
            shiftedTwin: ParagraphNode(
              blockId: 'p-b',
              children: <MarkdownInlineNode>[
                TextNode('Hello world', span: spanB),
              ],
              span: spanB,
            ),
            mutations: <_HashMutation>[
              _HashMutation(
                label: 'drop ParagraphNode.children',
                variant: ParagraphNode(
                  blockId: 'p-a',
                  children: <MarkdownInlineNode>[TextNode('Hello there')],
                  span: spanA,
                ),
              ),
            ],
          ),
          const _BlockHashCase(
            name: 'CodeBlockNode',
            base: CodeBlockNode(
              blockId: 'cb-a',
              literal: 'fn main() {}\n',
              info: 'rust edition=2024',
              language: 'rust',
              isFenced: true,
              codeUnitOffset: 4,
              span: spanA,
            ),
            shiftedTwin: CodeBlockNode(
              blockId: 'cb-b',
              literal: 'fn main() {}\n',
              info: 'rust edition=2024',
              language: 'rust',
              isFenced: true,
              codeUnitOffset: 240,
              span: spanB,
            ),
            mutations: <_HashMutation>[
              _HashMutation(
                label: 'drop CodeBlockNode.info',
                variant: CodeBlockNode(
                  blockId: 'cb-a',
                  literal: 'fn main() {}\n',
                  info: 'rust edition=2021',
                  language: 'rust',
                  isFenced: true,
                  codeUnitOffset: 4,
                  span: spanA,
                ),
              ),
              _HashMutation(
                label: 'drop CodeBlockNode.language',
                variant: CodeBlockNode(
                  blockId: 'cb-a',
                  literal: 'fn main() {}\n',
                  info: 'rust edition=2024',
                  language: 'rs',
                  isFenced: true,
                  codeUnitOffset: 4,
                  span: spanA,
                ),
              ),
              _HashMutation(
                label: 'drop CodeBlockNode.literal',
                variant: CodeBlockNode(
                  blockId: 'cb-a',
                  literal: 'fn other() {}\n',
                  info: 'rust edition=2024',
                  language: 'rust',
                  isFenced: true,
                  codeUnitOffset: 4,
                  span: spanA,
                ),
              ),
              _HashMutation(
                label: 'drop CodeBlockNode.isFenced',
                variant: CodeBlockNode(
                  blockId: 'cb-a',
                  literal: 'fn main() {}\n',
                  info: 'rust edition=2024',
                  language: 'rust',
                  isFenced: false,
                  codeUnitOffset: 4,
                  span: spanA,
                ),
              ),
              _HashMutation(
                label: 'drop CodeBlockNode.isFenceClosed',
                variant: CodeBlockNode(
                  blockId: 'cb-a',
                  literal: 'fn main() {}\n',
                  info: 'rust edition=2024',
                  language: 'rust',
                  isFenced: true,
                  isFenceClosed: false,
                  codeUnitOffset: 4,
                  span: spanA,
                ),
              ),
            ],
          ),
          const _BlockHashCase(
            name: 'BlockQuoteNode',
            base: BlockQuoteNode(
              blockId: 'bq-a',
              children: <MarkdownBlockNode>[childAlpha],
              span: spanA,
            ),
            shiftedTwin: BlockQuoteNode(
              blockId: 'bq-b',
              children: <MarkdownBlockNode>[childAlphaShifted],
              span: spanB,
            ),
            mutations: <_HashMutation>[
              _HashMutation(
                label: 'drop BlockQuoteNode.children',
                variant: BlockQuoteNode(
                  blockId: 'bq-a',
                  children: <MarkdownBlockNode>[childBeta],
                  span: spanA,
                ),
              ),
            ],
          ),
          const _BlockHashCase(
            name: 'AlertNode',
            base: AlertNode(
              blockId: 'al-a',
              kind: AlertKind.note,
              title: 'Callout',
              children: <MarkdownBlockNode>[childAlpha],
              span: spanA,
            ),
            shiftedTwin: AlertNode(
              blockId: 'al-b',
              kind: AlertKind.note,
              title: 'Callout',
              children: <MarkdownBlockNode>[childAlphaShifted],
              span: spanB,
            ),
            mutations: <_HashMutation>[
              _HashMutation(
                label: 'drop AlertNode.kind',
                variant: AlertNode(
                  blockId: 'al-a',
                  kind: AlertKind.warning,
                  title: 'Callout',
                  children: <MarkdownBlockNode>[childAlpha],
                  span: spanA,
                ),
              ),
              _HashMutation(
                label: 'drop AlertNode.title',
                variant: AlertNode(
                  blockId: 'al-a',
                  kind: AlertKind.note,
                  title: 'Different Title',
                  children: <MarkdownBlockNode>[childAlpha],
                  span: spanA,
                ),
              ),
              _HashMutation(
                label: 'drop AlertNode.children',
                variant: AlertNode(
                  blockId: 'al-a',
                  kind: AlertKind.note,
                  title: 'Callout',
                  children: <MarkdownBlockNode>[childBeta],
                  span: spanA,
                ),
              ),
            ],
          ),
          const _BlockHashCase(
            name: 'ListNode',
            base: ListNode(
              blockId: 'ls-a',
              ordered: true,
              start: 1,
              tight: true,
              delimiter: '.',
              items: <ListItemNode>[
                ListItemNode(
                  blockId: 'li-1',
                  children: <MarkdownBlockNode>[childAlpha],
                  span: spanA,
                ),
              ],
              span: spanA,
            ),
            shiftedTwin: ListNode(
              blockId: 'ls-b',
              ordered: true,
              start: 1,
              tight: true,
              delimiter: '.',
              items: <ListItemNode>[
                ListItemNode(
                  blockId: 'li-9',
                  children: <MarkdownBlockNode>[childAlphaShifted],
                  span: spanB,
                ),
              ],
              span: spanB,
            ),
            mutations: <_HashMutation>[
              _HashMutation(
                label: 'drop ListNode.ordered',
                variant: ListNode(
                  blockId: 'ls-a',
                  ordered: false,
                  start: 1,
                  tight: true,
                  delimiter: '.',
                  items: <ListItemNode>[
                    ListItemNode(
                      blockId: 'li-1',
                      children: <MarkdownBlockNode>[childAlpha],
                      span: spanA,
                    ),
                  ],
                  span: spanA,
                ),
              ),
              _HashMutation(
                label: 'drop ListNode.start',
                variant: ListNode(
                  blockId: 'ls-a',
                  ordered: true,
                  start: 4,
                  tight: true,
                  delimiter: '.',
                  items: <ListItemNode>[
                    ListItemNode(
                      blockId: 'li-1',
                      children: <MarkdownBlockNode>[childAlpha],
                      span: spanA,
                    ),
                  ],
                  span: spanA,
                ),
              ),
              _HashMutation(
                label: 'drop ListNode.tight',
                variant: ListNode(
                  blockId: 'ls-a',
                  ordered: true,
                  start: 1,
                  tight: false,
                  delimiter: '.',
                  items: <ListItemNode>[
                    ListItemNode(
                      blockId: 'li-1',
                      children: <MarkdownBlockNode>[childAlpha],
                      span: spanA,
                    ),
                  ],
                  span: spanA,
                ),
              ),
              _HashMutation(
                label: 'drop ListNode.delimiter',
                variant: ListNode(
                  blockId: 'ls-a',
                  ordered: true,
                  start: 1,
                  tight: true,
                  delimiter: ')',
                  items: <ListItemNode>[
                    ListItemNode(
                      blockId: 'li-1',
                      children: <MarkdownBlockNode>[childAlpha],
                      span: spanA,
                    ),
                  ],
                  span: spanA,
                ),
              ),
              _HashMutation(
                label: 'drop ListNode.items',
                variant: ListNode(
                  blockId: 'ls-a',
                  ordered: true,
                  start: 1,
                  tight: true,
                  delimiter: '.',
                  items: <ListItemNode>[
                    ListItemNode(
                      blockId: 'li-1',
                      children: <MarkdownBlockNode>[childBeta],
                      span: spanA,
                    ),
                  ],
                  span: spanA,
                ),
              ),
            ],
          ),
          const _BlockHashCase(
            name: 'ListItemNode',
            base: ListItemNode(
              blockId: 'li-a',
              taskState: false,
              children: <MarkdownBlockNode>[childAlpha],
              span: spanA,
            ),
            shiftedTwin: ListItemNode(
              blockId: 'li-b',
              taskState: false,
              children: <MarkdownBlockNode>[childAlphaShifted],
              span: spanB,
            ),
            mutations: <_HashMutation>[
              _HashMutation(
                label: 'drop ListItemNode.taskState',
                variant: ListItemNode(
                  blockId: 'li-a',
                  taskState: true,
                  children: <MarkdownBlockNode>[childAlpha],
                  span: spanA,
                ),
              ),
              _HashMutation(
                label: 'drop ListItemNode.children',
                variant: ListItemNode(
                  blockId: 'li-a',
                  taskState: false,
                  children: <MarkdownBlockNode>[childBeta],
                  span: spanA,
                ),
              ),
            ],
          ),
          const _BlockHashCase(
            name: 'TableNode',
            base: TableNode(
              blockId: 'tb-a',
              alignments: <TableAlignment>[TableAlignment.left],
              headers: <TableCellNode>[
                TableCellNode(
                  alignment: TableAlignment.left,
                  children: <MarkdownInlineNode>[TextNode('H1')],
                  span: spanA,
                ),
              ],
              rows: <List<TableCellNode>>[
                <TableCellNode>[
                  TableCellNode(
                    alignment: TableAlignment.left,
                    children: <MarkdownInlineNode>[TextNode('R1')],
                    span: spanA,
                  ),
                ],
              ],
              span: spanA,
            ),
            shiftedTwin: TableNode(
              blockId: 'tb-b',
              alignments: <TableAlignment>[TableAlignment.left],
              headers: <TableCellNode>[
                TableCellNode(
                  alignment: TableAlignment.left,
                  children: <MarkdownInlineNode>[TextNode('H1', span: spanB)],
                  span: spanB,
                ),
              ],
              rows: <List<TableCellNode>>[
                <TableCellNode>[
                  TableCellNode(
                    alignment: TableAlignment.left,
                    children: <MarkdownInlineNode>[TextNode('R1', span: spanB)],
                    span: spanB,
                  ),
                ],
              ],
              span: spanB,
            ),
            mutations: <_HashMutation>[
              _HashMutation(
                label: 'drop TableNode.alignments',
                variant: TableNode(
                  blockId: 'tb-a',
                  alignments: <TableAlignment>[TableAlignment.right],
                  headers: <TableCellNode>[
                    TableCellNode(
                      alignment: TableAlignment.left,
                      children: <MarkdownInlineNode>[TextNode('H1')],
                      span: spanA,
                    ),
                  ],
                  rows: <List<TableCellNode>>[
                    <TableCellNode>[
                      TableCellNode(
                        alignment: TableAlignment.left,
                        children: <MarkdownInlineNode>[TextNode('R1')],
                        span: spanA,
                      ),
                    ],
                  ],
                  span: spanA,
                ),
              ),
              _HashMutation(
                label: 'drop TableNode.headers',
                variant: TableNode(
                  blockId: 'tb-a',
                  alignments: <TableAlignment>[TableAlignment.left],
                  headers: <TableCellNode>[
                    TableCellNode(
                      alignment: TableAlignment.left,
                      children: <MarkdownInlineNode>[TextNode('H2')],
                      span: spanA,
                    ),
                  ],
                  rows: <List<TableCellNode>>[
                    <TableCellNode>[
                      TableCellNode(
                        alignment: TableAlignment.left,
                        children: <MarkdownInlineNode>[TextNode('R1')],
                        span: spanA,
                      ),
                    ],
                  ],
                  span: spanA,
                ),
              ),
              _HashMutation(
                label: 'drop TableNode.rows',
                variant: TableNode(
                  blockId: 'tb-a',
                  alignments: <TableAlignment>[TableAlignment.left],
                  headers: <TableCellNode>[
                    TableCellNode(
                      alignment: TableAlignment.left,
                      children: <MarkdownInlineNode>[TextNode('H1')],
                      span: spanA,
                    ),
                  ],
                  rows: <List<TableCellNode>>[
                    <TableCellNode>[
                      TableCellNode(
                        alignment: TableAlignment.left,
                        children: <MarkdownInlineNode>[TextNode('R2')],
                        span: spanA,
                      ),
                    ],
                  ],
                  span: spanA,
                ),
              ),
            ],
          ),
          const _BlockHashCase(
            name: 'ThematicBreakNode',
            base: ThematicBreakNode(blockId: 'hr-a', span: spanA),
            shiftedTwin: ThematicBreakNode(blockId: 'hr-b', span: spanB),
            mutations: <_HashMutation>[
              _HashMutation(
                label: 'drop ThematicBreakNode subtype tag',
                variant: ParagraphNode(
                  blockId: 'hr-a',
                  children: <MarkdownInlineNode>[],
                  span: spanA,
                ),
              ),
            ],
          ),
          const _BlockHashCase(
            name: 'HtmlBlockNode',
            base: HtmlBlockNode(
              blockId: 'hb-a',
              literal: '<div>box</div>\n',
              blockType: 6,
              span: spanA,
            ),
            shiftedTwin: HtmlBlockNode(
              blockId: 'hb-b',
              literal: '<div>box</div>\n',
              blockType: 6,
              span: spanB,
            ),
            mutations: <_HashMutation>[
              _HashMutation(
                label: 'drop HtmlBlockNode.blockType',
                variant: HtmlBlockNode(
                  blockId: 'hb-a',
                  literal: '<div>box</div>\n',
                  blockType: 7,
                  span: spanA,
                ),
              ),
              _HashMutation(
                label: 'drop HtmlBlockNode.literal',
                variant: HtmlBlockNode(
                  blockId: 'hb-a',
                  literal: '<div>other</div>\n',
                  blockType: 6,
                  span: spanA,
                ),
              ),
            ],
          ),
          const _BlockHashCase(
            name: 'DetailsBlockNode',
            base: DetailsBlockNode(
              blockId: 'dt-a',
              summary: 'More',
              summaryInlines: <MarkdownInlineNode>[
                EmphasisNode(
                  delimiter: '*',
                  children: <MarkdownInlineNode>[TextNode('More')],
                ),
              ],
              initiallyOpen: false,
              children: <MarkdownBlockNode>[childAlpha],
              span: spanA,
            ),
            shiftedTwin: DetailsBlockNode(
              blockId: 'dt-b',
              summary: 'More',
              summaryInlines: <MarkdownInlineNode>[
                EmphasisNode(
                  delimiter: '*',
                  children: <MarkdownInlineNode>[TextNode('More', span: spanB)],
                  span: spanB,
                ),
              ],
              initiallyOpen: false,
              children: <MarkdownBlockNode>[childAlphaShifted],
              span: spanB,
            ),
            mutations: <_HashMutation>[
              _HashMutation(
                label: 'drop DetailsBlockNode.initiallyOpen',
                variant: DetailsBlockNode(
                  blockId: 'dt-a',
                  summary: 'More',
                  summaryInlines: <MarkdownInlineNode>[
                    EmphasisNode(
                      delimiter: '*',
                      children: <MarkdownInlineNode>[TextNode('More')],
                    ),
                  ],
                  initiallyOpen: true,
                  children: <MarkdownBlockNode>[childAlpha],
                  span: spanA,
                ),
              ),
              _HashMutation(
                label: 'drop DetailsBlockNode.summary',
                variant: DetailsBlockNode(
                  blockId: 'dt-a',
                  summary: 'Less',
                  summaryInlines: <MarkdownInlineNode>[
                    EmphasisNode(
                      delimiter: '*',
                      children: <MarkdownInlineNode>[TextNode('More')],
                    ),
                  ],
                  initiallyOpen: false,
                  children: <MarkdownBlockNode>[childAlpha],
                  span: spanA,
                ),
              ),
              _HashMutation(
                label: 'drop DetailsBlockNode.summaryInlines',
                variant: DetailsBlockNode(
                  blockId: 'dt-a',
                  summary: 'More',
                  summaryInlines: <MarkdownInlineNode>[
                    EmphasisNode(
                      delimiter: '_',
                      children: <MarkdownInlineNode>[TextNode('More')],
                    ),
                  ],
                  initiallyOpen: false,
                  children: <MarkdownBlockNode>[childAlpha],
                  span: spanA,
                ),
              ),
              _HashMutation(
                label: 'drop DetailsBlockNode.children',
                variant: DetailsBlockNode(
                  blockId: 'dt-a',
                  summary: 'More',
                  summaryInlines: <MarkdownInlineNode>[
                    EmphasisNode(
                      delimiter: '*',
                      children: <MarkdownInlineNode>[TextNode('More')],
                    ),
                  ],
                  initiallyOpen: false,
                  children: <MarkdownBlockNode>[childBeta],
                  span: spanA,
                ),
              ),
            ],
          ),
          const _BlockHashCase(
            name: 'AlignedBlockNode',
            base: AlignedBlockNode(
              blockId: 'ag-a',
              alignment: TableAlignment.center,
              children: <MarkdownBlockNode>[childAlpha],
              span: spanA,
            ),
            shiftedTwin: AlignedBlockNode(
              blockId: 'ag-b',
              alignment: TableAlignment.center,
              children: <MarkdownBlockNode>[childAlphaShifted],
              span: spanB,
            ),
            mutations: <_HashMutation>[
              _HashMutation(
                label: 'drop AlignedBlockNode.alignment',
                variant: AlignedBlockNode(
                  blockId: 'ag-a',
                  alignment: TableAlignment.right,
                  children: <MarkdownBlockNode>[childAlpha],
                  span: spanA,
                ),
              ),
              _HashMutation(
                label: 'drop AlignedBlockNode.children',
                variant: AlignedBlockNode(
                  blockId: 'ag-a',
                  alignment: TableAlignment.center,
                  children: <MarkdownBlockNode>[childBeta],
                  span: spanA,
                ),
              ),
            ],
          ),
          const _BlockHashCase(
            name: 'FigureBlockNode',
            base: FigureBlockNode(
              blockId: 'fg-a',
              children: <MarkdownBlockNode>[childAlpha],
              caption: 'Diagram',
              captionInlines: <MarkdownInlineNode>[
                EmphasisNode(
                  delimiter: '*',
                  children: <MarkdownInlineNode>[TextNode('Diagram')],
                ),
              ],
              span: spanA,
            ),
            shiftedTwin: FigureBlockNode(
              blockId: 'fg-b',
              children: <MarkdownBlockNode>[childAlphaShifted],
              caption: 'Diagram',
              captionInlines: <MarkdownInlineNode>[
                EmphasisNode(
                  delimiter: '*',
                  children: <MarkdownInlineNode>[
                    TextNode('Diagram', span: spanB),
                  ],
                  span: spanB,
                ),
              ],
              span: spanB,
            ),
            mutations: <_HashMutation>[
              _HashMutation(
                label: 'drop FigureBlockNode.caption',
                variant: FigureBlockNode(
                  blockId: 'fg-a',
                  children: <MarkdownBlockNode>[childAlpha],
                  caption: 'Figure 2',
                  captionInlines: <MarkdownInlineNode>[
                    EmphasisNode(
                      delimiter: '*',
                      children: <MarkdownInlineNode>[TextNode('Diagram')],
                    ),
                  ],
                  span: spanA,
                ),
              ),
              _HashMutation(
                label: 'drop FigureBlockNode.captionInlines',
                variant: FigureBlockNode(
                  blockId: 'fg-a',
                  children: <MarkdownBlockNode>[childAlpha],
                  caption: 'Diagram',
                  captionInlines: <MarkdownInlineNode>[
                    EmphasisNode(
                      delimiter: '_',
                      children: <MarkdownInlineNode>[TextNode('Diagram')],
                    ),
                  ],
                  span: spanA,
                ),
              ),
              _HashMutation(
                label: 'drop FigureBlockNode.captionIndex',
                variant: FigureBlockNode(
                  blockId: 'fg-a',
                  children: <MarkdownBlockNode>[childAlpha],
                  caption: 'Diagram',
                  captionInlines: <MarkdownInlineNode>[
                    EmphasisNode(
                      delimiter: '*',
                      children: <MarkdownInlineNode>[TextNode('Diagram')],
                    ),
                  ],
                  captionIndex: 0,
                  span: spanA,
                ),
              ),
              _HashMutation(
                label: 'drop FigureBlockNode.children',
                variant: FigureBlockNode(
                  blockId: 'fg-a',
                  children: <MarkdownBlockNode>[childBeta],
                  caption: 'Diagram',
                  captionInlines: <MarkdownInlineNode>[
                    EmphasisNode(
                      delimiter: '*',
                      children: <MarkdownInlineNode>[TextNode('Diagram')],
                    ),
                  ],
                  span: spanA,
                ),
              ),
            ],
          ),
          const _BlockHashCase(
            name: 'MathBlockNode',
            base: MathBlockNode(
              blockId: 'mb-a',
              latex: r'\sum_{i=0}^n i',
              span: spanA,
            ),
            shiftedTwin: MathBlockNode(
              blockId: 'mb-b',
              latex: r'\sum_{i=0}^n i',
              span: spanB,
            ),
            mutations: <_HashMutation>[
              _HashMutation(
                label: 'drop MathBlockNode.latex',
                variant: MathBlockNode(
                  blockId: 'mb-a',
                  latex: r'\prod_{i=0}^n i',
                  span: spanA,
                ),
              ),
            ],
          ),
          const _BlockHashCase(
            name: 'DefinitionListNode',
            base: DefinitionListNode(
              blockId: 'dl-a',
              groups: <DefinitionGroup>[
                DefinitionGroup(
                  term: <MarkdownInlineNode>[TextNode('AST')],
                  definitions: <List<MarkdownBlockNode>>[
                    <MarkdownBlockNode>[childAlpha],
                  ],
                  span: spanA,
                ),
              ],
              span: spanA,
            ),
            shiftedTwin: DefinitionListNode(
              blockId: 'dl-b',
              groups: <DefinitionGroup>[
                DefinitionGroup(
                  term: <MarkdownInlineNode>[TextNode('AST', span: spanB)],
                  definitions: <List<MarkdownBlockNode>>[
                    <MarkdownBlockNode>[childAlphaShifted],
                  ],
                  span: spanB,
                ),
              ],
              span: spanB,
            ),
            mutations: <_HashMutation>[
              _HashMutation(
                label: 'drop DefinitionGroup.term',
                variant: DefinitionListNode(
                  blockId: 'dl-a',
                  groups: <DefinitionGroup>[
                    DefinitionGroup(
                      term: <MarkdownInlineNode>[TextNode('DOM')],
                      definitions: <List<MarkdownBlockNode>>[
                        <MarkdownBlockNode>[childAlpha],
                      ],
                      span: spanA,
                    ),
                  ],
                  span: spanA,
                ),
              ),
              _HashMutation(
                label: 'drop DefinitionGroup.definitions',
                variant: DefinitionListNode(
                  blockId: 'dl-a',
                  groups: <DefinitionGroup>[
                    DefinitionGroup(
                      term: <MarkdownInlineNode>[TextNode('AST')],
                      definitions: <List<MarkdownBlockNode>>[
                        <MarkdownBlockNode>[childBeta],
                      ],
                      span: spanA,
                    ),
                  ],
                  span: spanA,
                ),
              ),
            ],
          ),
          const _BlockHashCase(
            name: 'FootnoteDefinitionNode',
            base: FootnoteDefinitionNode(
              blockId: 'fd-a',
              label: 'note1',
              index: 1,
              referenceCount: 2,
              children: <MarkdownBlockNode>[childAlpha],
              span: spanA,
            ),
            shiftedTwin: FootnoteDefinitionNode(
              blockId: 'fd-b',
              label: 'note1',
              index: 1,
              referenceCount: 2,
              children: <MarkdownBlockNode>[childAlphaShifted],
              span: spanB,
            ),
            mutations: <_HashMutation>[
              _HashMutation(
                label: 'drop FootnoteDefinitionNode.label',
                variant: FootnoteDefinitionNode(
                  blockId: 'fd-a',
                  label: 'note2',
                  index: 1,
                  referenceCount: 2,
                  children: <MarkdownBlockNode>[childAlpha],
                  span: spanA,
                ),
              ),
              _HashMutation(
                label: 'drop FootnoteDefinitionNode.index',
                variant: FootnoteDefinitionNode(
                  blockId: 'fd-a',
                  label: 'note1',
                  index: 3,
                  referenceCount: 2,
                  children: <MarkdownBlockNode>[childAlpha],
                  span: spanA,
                ),
              ),
              _HashMutation(
                label: 'drop FootnoteDefinitionNode.referenceCount',
                variant: FootnoteDefinitionNode(
                  blockId: 'fd-a',
                  label: 'note1',
                  index: 1,
                  referenceCount: 5,
                  children: <MarkdownBlockNode>[childAlpha],
                  span: spanA,
                ),
              ),
              _HashMutation(
                label: 'drop FootnoteDefinitionNode.children',
                variant: FootnoteDefinitionNode(
                  blockId: 'fd-a',
                  label: 'note1',
                  index: 1,
                  referenceCount: 2,
                  children: <MarkdownBlockNode>[childBeta],
                  span: spanA,
                ),
              ),
            ],
          ),
          const _BlockHashCase(
            name: 'FootnoteSectionNode',
            base: FootnoteSectionNode(
              blockId: 'fs-a',
              definitions: <FootnoteDefinitionNode>[
                FootnoteDefinitionNode(
                  blockId: 'fd-1',
                  label: 'n1',
                  index: 1,
                  referenceCount: 1,
                  children: <MarkdownBlockNode>[childAlpha],
                  span: spanA,
                ),
              ],
              span: spanA,
            ),
            shiftedTwin: FootnoteSectionNode(
              blockId: 'fs-b',
              definitions: <FootnoteDefinitionNode>[
                FootnoteDefinitionNode(
                  blockId: 'fd-9',
                  label: 'n1',
                  index: 1,
                  referenceCount: 1,
                  children: <MarkdownBlockNode>[childAlphaShifted],
                  span: spanB,
                ),
              ],
              span: spanB,
            ),
            mutations: <_HashMutation>[
              _HashMutation(
                label: 'drop FootnoteSectionNode.definitions',
                variant: FootnoteSectionNode(
                  blockId: 'fs-a',
                  definitions: <FootnoteDefinitionNode>[
                    FootnoteDefinitionNode(
                      blockId: 'fd-1',
                      label: 'n1',
                      index: 1,
                      referenceCount: 1,
                      children: <MarkdownBlockNode>[childBeta],
                      span: spanA,
                    ),
                  ],
                  span: spanA,
                ),
              ),
            ],
          ),
        ];

        final Set<Type> seenTypes = <Type>{};
        for (final _BlockHashCase c in cases) {
          seenTypes.add(c.base.runtimeType);
          expect(
            c.shiftedTwin.contentHash,
            equals(c.base.contentHash),
            reason: '${c.name} shifted twin must match base contentHash',
          );
          for (final _HashMutation m in c.mutations) {
            expect(
              m.variant.contentHash,
              isNot(equals(c.base.contentHash)),
              reason: 'Failed to detect mutation: ${m.label}',
            );
          }
        }
        expect(seenTypes.length, equals(18));
      },
    );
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
      // The edited paragraph between unchanged neighbours keeps its id and
      // takes the new content's identity.
      expect(prev.blocks[1].blockId, r0.document.blocks[1].blockId);
      expect(
        identical(
          prev.blocks[1].contentIdentity,
          r0.document.blocks[1].contentIdentity,
        ),
        isFalse,
      );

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

      // Prefix block 1 (Middle v2.) keeps its id and identity.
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

      // Enclosing ListNode changed items, so it keeps prevList.blockId with a fresh contentIdentity (itself).
      expect(recList.blockId, equals(prevList.blockId));
      expect(
        identical(recList.contentIdentity, prevList.contentIdentity),
        isFalse,
      );
      expect(identical(recList.contentIdentity, recList), isTrue);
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

    test('reconciles inserted item with nested list and middle blocks', () {
      // Mutation: pair unmatched ListItemNodes by index order without checking shared child blocks, or omit middle contentHash matching on ListItemNode.children.
      const String s1 = '- Item B\n  - Sub B1\n  - Sub B2 v1\n';
      const String s2 =
          '- Brand New\n  - Sub New\n- Item B\n  - Sub B1\n  - Sub B2 v2\n';
      final MarkdownDocument prev = engine.parse(s1);
      final MarkdownDocument rawNext = engine.parse(s2);
      final MarkdownDocument reconciled = reconcileBlockIds(prev, rawNext);

      final ListNode prevList = prev.blocks.single as ListNode;
      final ListItemNode prevItemB = prevList.items.single;
      final ParagraphNode prevParaB = prevItemB.children[0] as ParagraphNode;
      final ListNode prevNested = prevItemB.children[1] as ListNode;
      final ListItemNode prevSubB1 = prevNested.items[0];

      final ListNode rawNextList = rawNext.blocks.single as ListNode;
      final ListNode recList = reconciled.blocks.single as ListNode;

      expect(recList.blockId, equals(prevList.blockId));

      // Inserted 'Brand New' item at index 0 must receive fresh IDs, never Item B's IDs.
      final ListItemNode recBrandNew = recList.items[0];
      final ListNode recBrandNewSub = recBrandNew.children[1] as ListNode;
      expect(recBrandNew.blockId, isNot(equals(prevItemB.blockId)));
      expect(recBrandNewSub.blockId, isNot(equals(prevNested.blockId)));
      _expectSameIdentity(recBrandNew, rawNextList.items[0]);

      // 'Item B' at index 1 keeps its blockId, gets a fresh contentIdentity (itself), and preserves its unchanged 'Item B' paragraph, nested ListNode id, and 'Sub B1' item.
      final ListItemNode recItemB = recList.items[1];
      expect(recItemB.blockId, equals(prevItemB.blockId));
      expect(
        identical(recItemB.contentIdentity, prevItemB.contentIdentity),
        isFalse,
      );
      expect(identical(recItemB.contentIdentity, recItemB), isTrue);

      final ParagraphNode recParaB = recItemB.children[0] as ParagraphNode;
      expect(recParaB.blockId, equals(prevParaB.blockId));
      _expectSameIdentity(recParaB, prevParaB);

      final ListNode recNested = recItemB.children[1] as ListNode;
      expect(recNested.blockId, equals(prevNested.blockId));
      expect(
        identical(recNested.contentIdentity, prevNested.contentIdentity),
        isFalse,
      );
      expect(identical(recNested.contentIdentity, recNested), isTrue);
      expect(recNested.items[0].blockId, equals(prevSubB1.blockId));
      _expectSameIdentity(recNested.items[0], prevSubB1);
      // The edited last item, between the matched 'Sub B1' and the list's
      // end, is paired by position: it keeps its id with its new content's
      // identity.
      final ListItemNode prevSub2 = prevNested.items[1];
      expect(recNested.items[1].blockId, equals(prevSub2.blockId));
      expect(
        identical(recNested.items[1].contentIdentity, prevSub2.contentIdentity),
        isFalse,
      );

      final Set<String> seenIds = <String>{};
      for (final MarkdownBlockNode n in _allDocumentBlocks(reconciled)) {
        expect(seenIds.add(n.blockId), isTrue);
      }

      // Also verify middle contentHash matching on non-list and list children inside a partially edited ListItemNode.
      const String mcPrevSrc = '''- Opener v1

  Middle paragraph A.

  Middle paragraph B.

  - Nested unchanged 1
  - Nested unchanged 2

  Closer v1
''';
      const String mcNextSrc = '''- Opener v2

  Inserted note.

  Middle paragraph B.

  Middle paragraph A.

  - Nested unchanged 1
  - Nested unchanged 2

  Closer v2
''';
      final MarkdownDocument mcPrev = engine.parse(mcPrevSrc);
      final MarkdownDocument mcNext = engine.parse(mcNextSrc);
      final MarkdownDocument mcRec = reconcileBlockIds(mcPrev, mcNext);
      final ListNode mcPrevList = mcPrev.blocks.single as ListNode;
      final ListNode mcRecList = mcRec.blocks.single as ListNode;
      final ListItemNode pItem = mcPrevList.items.single;
      final ListItemNode rItem = mcRecList.items.single;

      expect(rItem.blockId, equals(pItem.blockId));
      // Reordered Middle paragraph B (prev child 2 -> rec child 2) and Middle paragraph A (prev child 1 -> rec child 3) match by contentHash.
      expect(rItem.children[2].blockId, equals(pItem.children[2].blockId));
      _expectSameIdentity(rItem.children[2], pItem.children[2]);
      expect(rItem.children[3].blockId, equals(pItem.children[1].blockId));
      _expectSameIdentity(rItem.children[3], pItem.children[1]);
      // Unchanged nested ListNode (prev child 3 -> rec child 4) matches in the middle hash pass and keeps its contentIdentity.
      expect(rItem.children[4].blockId, equals(pItem.children[3].blockId));
      _expectSameIdentity(rItem.children[4], pItem.children[3]);
    });

    test('preserves split-out nested items across inserted sublists', () {
      // Mutation: pair unmatched nested items before exact split-list item matching, consuming split-out items on unrelated insertions.
      const String prevSrc = '''- Intro
- Section 1
  - Sub 1a old
- Section 2
  - Sub 2a
''';
      const String nextSrc = '''- Intro
- Section 1
  - Sub 1a new
- Brand New
  - Sub new

## Divider

- Section 2
  - Sub 2a
''';

      final MarkdownDocument prev = engine.parse(prevSrc);
      final MarkdownDocument rawNext = engine.parse(nextSrc);
      final MarkdownDocument reconciled = reconcileBlockIds(prev, rawNext);

      final ListNode prevList = prev.blocks.single as ListNode;
      final ListItemNode prevIntro = prevList.items[0];
      final ListItemNode prevSec1 = prevList.items[1];
      final ListItemNode prevSec2 = prevList.items[2];

      final ListNode recFirst = reconciled.blocks[0] as ListNode;
      final ListNode recSecond = reconciled.blocks[2] as ListNode;

      expect(recFirst.blockId, equals(prevList.blockId));
      expect(recSecond.blockId, isNot(equals(prevList.blockId)));

      // 'Intro' matched exactly.
      expect(recFirst.items[0].blockId, equals(prevIntro.blockId));
      _expectSameIdentity(recFirst.items[0], prevIntro);

      // 'Section 1' matched by shared child paragraph ('Section 1' = 1/2 >= 50%).
      final MarkdownBlockNode recSec1Child = recFirst.items[1].children[0];
      final MarkdownBlockNode prevSec1Child = prevSec1.children[0];
      expect(recFirst.items[1].blockId, equals(prevSec1.blockId));
      expect(recSec1Child.blockId, equals(prevSec1Child.blockId));
      _expectSameIdentity(recSec1Child, prevSec1Child);

      // 'Brand New' must not steal 'Section 2's blockId or contentIdentity.
      expect(recFirst.items[2].blockId, isNot(equals(prevSec2.blockId)));

      // Split-out 'Section 2' in the second list keeps both blockId and contentIdentity.
      expect(recSecond.items.single.blockId, equals(prevSec2.blockId));
      _expectSameIdentity(recSecond.items.single, prevSec2);

      final Set<String> seenIds = <String>{};
      for (final MarkdownBlockNode n in _allDocumentBlocks(reconciled)) {
        expect(seenIds.add(n.blockId), isTrue);
      }
    });

    test('assigns fresh ids to inserted list beside unchanged list', () {
      // Mutation: pair unmatched ListNodes blindly by ordered flag or reuse previous blockIds on unrelated lists.
      const String prevASrc = '''# Doc v1

- Keep A
- Keep B

Footer v1
''';
      const String nextASrc = '''# Doc v2

- Inserted 1
- Inserted 2

---

- Keep A
- Keep B

Footer v2
''';

      final MarkdownDocument prevA = engine.parse(prevASrc);
      final MarkdownDocument nextA = engine.parse(nextASrc);
      final MarkdownDocument recA = reconcileBlockIds(prevA, nextA);

      final ListNode prevKeep = prevA.blocks[1] as ListNode;
      final ListNode recInserted = recA.blocks[1] as ListNode;
      final ListNode recKeep = recA.blocks[3] as ListNode;

      expect(recKeep.blockId, equals(prevKeep.blockId));
      _expectSameIdentity(recKeep, prevKeep);
      expect(recInserted.blockId, isNot(equals(prevKeep.blockId)));
      expect(recInserted.blockId, startsWith('inc'));

      // Also verify inserting a list before a partially edited nested list: Pass B must not steal prevList's id onto the inserted list.
      const String prevBSrc = '- Item B\n  - Sub B1\n  - Sub B2 v1\n';
      const String nextBSrc = '''- Inserted list
  - Sub I1

## Sep

- Item B
  - Sub B1
  - Sub B2 v2
''';

      final MarkdownDocument prevB = engine.parse(prevBSrc);
      final MarkdownDocument nextB = engine.parse(nextBSrc);
      final MarkdownDocument recB = reconcileBlockIds(prevB, nextB);

      final ListNode prevListB = prevB.blocks.single as ListNode;
      final ListNode recInsertedB = recB.blocks[0] as ListNode;
      final ListNode recMatchedB = recB.blocks[2] as ListNode;
      final ListItemNode prevItemB = prevListB.items.single;
      final ListItemNode recItemB = recMatchedB.items.single;

      expect(recInsertedB.blockId, startsWith('inc'));
      expect(recInsertedB.blockId, isNot(equals(prevListB.blockId)));
      expect(recMatchedB.blockId, equals(prevListB.blockId));
      expect(recItemB.blockId, equals(prevItemB.blockId));
    });

    test('reserves uncited footnote ids with distinct child blockIds', () {
      // Mutation: omit uncited previous.footnotes from Step 5 reservation or pass (_) => assigned to rebindBlockIdsWithAllocator.
      const String prevFnSrc = '''Body paragraph.

[^unused]: Unused note.

    Second note para.
''';
      const String nextFnSrc = '''New para 1.

New para 2.

Body paragraph.

[^unused]: Unused note.

    Second note para.
''';
      final MarkdownDocument prev = engine.parse(prevFnSrc);
      final MarkdownDocument rawNext = engine.parse(nextFnSrc);
      final MarkdownDocument reconciled = reconcileBlockIds(prev, rawNext);

      expect(reconciled.blocks[2].blockId, equals(prev.blocks[0].blockId));
      _expectSameIdentity(reconciled.blocks[2], prev.blocks[0]);

      final FootnoteDefinitionNode prevNote = prev.footnotes.single;
      final FootnoteDefinitionNode recNote = reconciled.footnotes.single;
      expect(recNote.blockId, equals(prevNote.blockId));
      _expectSameIdentity(recNote, prevNote);
      expect(recNote.children[0].blockId, equals(prevNote.children[0].blockId));
      _expectSameIdentity(recNote.children[0], prevNote.children[0]);
      expect(recNote.children[1].blockId, equals(prevNote.children[1].blockId));
      _expectSameIdentity(recNote.children[1], prevNote.children[1]);

      final Set<String> allIds = <String>{};
      for (final MarkdownBlockNode n in _allDocumentBlocks(reconciled)) {
        expect(allIds.add(n.blockId), isTrue);
      }
      expect(allIds.length, equals(6));
    });

    test('property: random edits keep ids unique and unchanged stable', () {
      // Mutation: skip reserving any preserved block/item/footnote id or reuse an id across multiple nodes during reconciliation.
      final Random rng = Random(0x5EED2026);
      List<String> sections = <String>[
        '---\ntitle: Seed Doc\n---',
        '# Main Heading',
        'Lead paragraph with *emphasis* and citation[^c1].',
        '```dart\nfinal int seed = 42;\n```',
        '> [!NOTE]\n> Alert callout paragraph.',
        '- Alpha task\n- Nested owner\n  - Sub one\n  - Sub two\n- Omega',
        '| Key | Val |\n| :--- | ---: |\n| a | 1 |',
        '---',
        '<details>\n<summary>Summary</summary>\n\nDetails body.\n</details>',
        'Citation two[^c2] and trailing prose.',
        '[^c1]: Cited note one.\n\n    Cited note one second para.',
        '[^c2]: Cited note two.',
        '[^u1]: Uncited note alpha.\n\n    Uncited alpha para two.',
        '[^u2]: Uncited note beta.',
      ];

      final String initialSrc = '${sections.join('\n\n')}\n';
      MarkdownDocument currentDoc = engine.parse(initialSrc);
      int editSeq = 0;

      for (int step = 0; step < 60; step++) {
        final List<String> nextSections = List<String>.of(sections);
        final int op = rng.nextInt(6);
        editSeq++;

        switch (op) {
          case 0:
            // Insert a new block or uncited footnote at a random index (often 0, after frontmatter if present).
            final bool nonEmpty = nextSections.isNotEmpty;
            final bool hasFm = nonEmpty && nextSections[0].startsWith('---');
            final int minIdx = hasFm ? 1 : 0;
            final int span = nextSections.length - minIdx + 1;
            final int idx = minIdx + rng.nextInt(span);
            final List<String> templates = <String>[
              'Inserted paragraph $editSeq.',
              '## Inserted Heading $editSeq',
              '- Fresh item $editSeq\n  - Fresh sub $editSeq',
              '---',
              '[^u_$editSeq]: Uncited $editSeq.\n\n    Extra $editSeq.',
            ];
            final String picked = templates[rng.nextInt(templates.length)];
            nextSections.insert(idx, picked);
          case 1:
            // Delete a non-frontmatter section if enough sections remain.
            if (nextSections.length > 5) {
              final int idx = 1 + rng.nextInt(nextSections.length - 1);
              nextSections.removeAt(idx);
            }
          case 2:
            // Modify one non-footnote section in place.
            final int idx = 1 + rng.nextInt(nextSections.length - 1);
            if (!nextSections[idx].startsWith('[^')) {
              nextSections[idx] = 'Edited block $editSeq replacing content.';
            }
          case 3:
            // Swap two body sections (excluding frontmatter at 0).
            if (nextSections.length > 4) {
              final int a = 1 + rng.nextInt(nextSections.length - 1);
              final int b = 1 + rng.nextInt(nextSections.length - 1);
              final String tmp = nextSections[a];
              nextSections[a] = nextSections[b];
              nextSections[b] = tmp;
            }
          case 4:
            // Edit a list or split a list.
            const String listTpl = '- Shared Anchor Item';
            nextSections.insert(1, '- List $editSeq\n  - Sub\n$listTpl');
          case 5:
            // Toggle whether [^u1] is cited in body text.
            bool hasMarker(String s) => s.contains('Cite u1[^u1]');
            if (nextSections.any(hasMarker)) {
              nextSections.removeWhere(hasMarker);
            } else {
              nextSections.insert(1, 'Cite u1[^u1] in step $editSeq.');
            }
        }

        final String nextSource = '${nextSections.join('\n\n')}\n';
        final MarkdownDocument rawNext = engine.parse(nextSource);
        final MarkdownDocument rec = reconcileBlockIds(currentDoc, rawNext);

        expect(rec.toHtml(), equals(rawNext.toHtml()));

        // 1. Every distinct block node across blocks and uncited footnotes has a unique blockId.
        final Set<String> seenIds = <String>{};
        for (final MarkdownBlockNode node in _allDocumentBlocks(rec)) {
          expect(seenIds.add(node.blockId), isTrue);
        }

        // 2. Every top-level block whose contentHash appeared uniquely in currentDoc and rawNext keeps its id and contentIdentity.
        final _BlockBuckets prevByHash = <int, List<MarkdownBlockNode>>{};
        for (final MarkdownBlockNode pb in currentDoc.blocks) {
          (prevByHash[pb.contentHash] ??= <MarkdownBlockNode>[]).add(pb);
        }
        final _BlockBuckets recByHash = <int, List<MarkdownBlockNode>>{};
        for (final MarkdownBlockNode rb in rec.blocks) {
          (recByHash[rb.contentHash] ??= <MarkdownBlockNode>[]).add(rb);
        }
        for (final int hash in recByHash.keys) {
          final List<MarkdownBlockNode> recGroup = recByHash[hash]!;
          final List<MarkdownBlockNode>? prevGroup = prevByHash[hash];
          if (prevGroup == null || prevGroup.length != 1) {
            continue;
          }
          if (recGroup.length != 1) {
            continue;
          }
          final MarkdownBlockNode pNode = prevGroup.single;
          final MarkdownBlockNode rNode = recGroup.single;
          if (pNode.runtimeType == rNode.runtimeType) {
            expect(rNode.blockId, equals(pNode.blockId));
            _expectSameIdentity(rNode, pNode);
          }
        }

        // 3. Every uncited footnote unchanged between currentDoc and reconciled keeps its blockId and contentIdentity.
        final _FootnotesByLabel prevUnc = <String, FootnoteDefinitionNode>{};
        for (final FootnoteDefinitionNode d in currentDoc.footnotes) {
          if (d.index == 0) {
            prevUnc[d.label] = d;
          }
        }
        for (final FootnoteDefinitionNode d in rec.footnotes) {
          if (d.index == 0) {
            final FootnoteDefinitionNode? pd = prevUnc[d.label];
            if (pd != null && pd.contentHash == d.contentHash) {
              expect(d.blockId, equals(pd.blockId));
              _expectSameIdentity(d, pd);
            }
          }
        }

        sections = nextSections;
        currentDoc = rec;
      }
    });

    test(
      'property: any two nodes sharing contentIdentity are blockContentEquals',
      () {
        // Mutation: keep the previous identity on a partially matched item, list, footnote definition, or footnote section.
        final Random rng = Random(0xC0DE2026);
        bool parentTaskChecked = false;
        bool splitMainList = false;
        int subMutableVer = 0;
        int citedFnVer = 0;
        int uncitedFnVer = 0;
        bool citeUncitedInBody = false;
        int editSeq = 0;

        String buildListBlock() {
          final String box = parentTaskChecked ? '[x]' : '[ ]';
          final String sep = splitMainList ? '\n\n### List Divider\n\n' : '\n';
          return '''- Alpha task$sep- $box Parent item header

  Parent item stable body.

  - Sub stable 1
  - Sub mutable $subMutableVer
- Omega anchor''';
        }

        String buildCitedFn1() {
          return '[^c1]: Cited opener.\n\n    Cited closer $citedFnVer.';
        }

        String buildUncitedFn1() {
          return '[^u1]: Uncited head.\n\n    Uncited tail $uncitedFnVer.';
        }

        final List<String> extraBlocks = <String>[
          '> [!NOTE]\n> Callout paragraph.',
          '| Col 1 | Col 2 |\n| :--- | ---: |\n| x | 1 |',
          '---',
          '<details>\n<summary>More</summary>\n\nDetails content.\n</details>',
        ];

        String composeDocument() {
          const String opt = 'Optional citation of uncited[^u1] and [^c1].';
          final List<String> parts = <String>[
            '---\ntitle: Identity Property\n---',
            '# Main Document Heading',
            'Lead paragraph with citation[^c1] and second[^c2].',
            '```dart\nfinal int base = 1;\n```',
            buildListBlock(),
            ...extraBlocks,
            buildCitedFn1(),
            '[^c2]: Secondary cited footnote.',
            buildUncitedFn1(),
          ];
          if (citeUncitedInBody) {
            parts.insert(3, opt);
          }
          return '${parts.join('\n\n')}\n';
        }

        final _IdentitySeenMap seenByIdentity = _IdentitySeenMap.identity();

        void recordAndVerify(Iterable<MarkdownBlockNode> nodes) {
          for (final MarkdownBlockNode node in nodes) {
            final int hash = node.contentHash;
            final Object id = node.contentIdentity;
            final List<MarkdownBlockNode>? existing = seenByIdentity[id];
            if (existing == null) {
              seenByIdentity[id] = <MarkdownBlockNode>[node];
            } else {
              bool alreadySeen = false;
              for (final MarkdownBlockNode prior in existing) {
                if (identical(prior, node)) {
                  alreadySeen = true;
                }
                expect(identical(prior.contentIdentity, id), isTrue);
                expect(blockContentEquals(prior, node), isTrue);
                expect(debugBlockStructuralContentEquals(prior, node), isTrue);
                expect(hash, equals(prior.contentHash));
              }
              if (!alreadySeen) {
                existing.add(node);
              }
            }
          }
        }

        MarkdownDocument doc = engine.parse(composeDocument());
        recordAndVerify(_allDocumentBlocks(doc));
        int partialSameIdFreshIdentityCount = 0;

        for (int step = 0; step < 80; step++) {
          final int op = step < 8 ? step : rng.nextInt(8);
          editSeq++;

          switch (op) {
            case 0:
              subMutableVer++;
              if (step.isOdd) {
                parentTaskChecked = !parentTaskChecked;
              }
            case 1:
              splitMainList = !splitMainList;
              subMutableVer++;
            case 2:
              citedFnVer++;
            case 3:
              uncitedFnVer++;
            case 4:
              citeUncitedInBody = !citeUncitedInBody;
            case 5:
              if (extraBlocks.length < 10) {
                final List<String> templates = <String>[
                  'Inserted prose block $editSeq.',
                  '## Inserted Section $editSeq',
                  '```dart\nint added$editSeq = $editSeq;\n```',
                  '---',
                ];
                final int at = rng.nextInt(extraBlocks.length + 1);
                final String tpl = templates[rng.nextInt(templates.length)];
                extraBlocks.insert(at, tpl);
              }
            case 6:
              if (extraBlocks.length > 2) {
                extraBlocks.removeAt(rng.nextInt(extraBlocks.length));
              }
            case 7:
              if (extraBlocks.length >= 2) {
                final int a = rng.nextInt(extraBlocks.length);
                final int b = rng.nextInt(extraBlocks.length);
                final String tmp = extraBlocks[a];
                extraBlocks[a] = extraBlocks[b];
                extraBlocks[b] = tmp;
              }
          }

          final MarkdownDocument rawNext = engine.parse(composeDocument());
          final MarkdownDocument rec = reconcileBlockIds(doc, rawNext);
          expect(rec.toHtml(), equals(rawNext.toHtml()));

          final List<MarkdownBlockNode> pAll = _allDocumentBlocks(doc);
          final List<MarkdownBlockNode> nAll = _allDocumentBlocks(rawNext);
          final List<MarkdownBlockNode> rAll = _allDocumentBlocks(rec);

          recordAndVerify(nAll);
          recordAndVerify(rAll);
          if (rec.blocks.isNotEmpty) {
            final MarkdownBlockNode last = rec.blocks.last;
            final MarkdownBlockNode s = last.shiftSpan(14, 2);
            recordAndVerify(<MarkdownBlockNode>[s]);
          }

          final _BlocksById prevById = <String, MarkdownBlockNode>{};
          for (final MarkdownBlockNode b in pAll) {
            prevById[b.blockId] = b;
          }
          for (final MarkdownBlockNode rNode in rAll) {
            final MarkdownBlockNode? pNode = prevById[rNode.blockId];
            if (pNode == null) {
              continue;
            }
            if (debugBlockStructuralContentEquals(pNode, rNode)) {
              continue;
            }
            final Object pId = pNode.contentIdentity;
            expect(identical(pId, rNode.contentIdentity), isFalse);
            expect(
              debugBlockStructuralContentEquals(
                rNode.contentIdentity as MarkdownBlockNode,
                rNode,
              ),
              isTrue,
            );
            partialSameIdFreshIdentityCount++;
          }

          doc = rec;
        }

        expect(partialSameIdFreshIdentityCount, greaterThan(20));
      },
    );

    test('scales linearly on 2,000 lists and 5,000 duplicate breaks', () {
      // Mutation: scan all prevLists per nextList in O(L^2), restart hash buckets from k = 0 without a cursor, or call bucket.removeAt(k).
      final StringBuffer listsPrevBuf = StringBuffer('# Opener v1\n\n');
      final StringBuffer listsNextBuf = StringBuffer('# Opener v2\n\n');
      for (int i = 0; i < 2000; i++) {
        listsPrevBuf.write('### S$i\n\n- old $i\n\n');
        listsNextBuf.write('### S$i\n\n- new $i\n\n');
      }
      listsPrevBuf.write('Footer v1\n');
      listsNextBuf.write('Footer v2\n');

      final MarkdownDocument lpDoc = engine.parse(listsPrevBuf.toString());
      final MarkdownDocument lnDoc = engine.parse(listsNextBuf.toString());
      final _TestRun listsRun = reconcileBlockIdsForTesting(lpDoc, lnDoc);
      final MarkdownDocument listsRec = listsRun.$1;
      final ReconcileTelemetry listsTelemetry = listsRun.$2;

      expect(listsRec.blocks.length, equals(4002));
      // Every unchanged '### S$i' heading (odd indices 1, 3, ..., 3999) keeps its blockId and contentIdentity.
      for (int i = 0; i < 2000; i++) {
        final int hIdx = 1 + i * 2;
        final MarkdownBlockNode prevH = lpDoc.blocks[hIdx];
        final MarkdownBlockNode recH = listsRec.blocks[hIdx];
        expect(recH.blockId, equals(prevH.blockId));
        _expectSameIdentity(recH, prevH);
        // The edited '- new $i' list between two matched headings is paired
        // by position with '- old $i': it keeps its blockId and takes its
        // new content's identity. The last list shares its gap with the
        // edited footer, a gap of two blocks, so it takes a fresh id.
        final int lIdx = 2 + i * 2;
        final MarkdownBlockNode prevList = lpDoc.blocks[lIdx];
        final MarkdownBlockNode recList = listsRec.blocks[lIdx];
        if (i < 1999) {
          expect(recList.blockId, equals(prevList.blockId));
        } else {
          expect(recList.blockId, isNot(equals(prevList.blockId)));
        }
        expect(
          identical(recList.contentIdentity, prevList.contentIdentity),
          isFalse,
        );
      }
      expect(listsTelemetry.totalWork, lessThan(20000));

      // 5,000 identical '---' ThematicBreakNodes surrounded by top/bottom edits.
      final StringBuffer breaksPrevBuf = StringBuffer('# Top v1\n\n');
      final StringBuffer breaksNextBuf = StringBuffer('# Top v2\n\n');
      for (int i = 0; i < 5000; i++) {
        breaksPrevBuf.write('---\n\n');
        breaksNextBuf.write('---\n\n');
      }
      breaksPrevBuf.write('Bottom v1\n');
      breaksNextBuf.write('Bottom v2\n');

      final MarkdownDocument bpDoc = engine.parse(breaksPrevBuf.toString());
      final MarkdownDocument bnDoc = engine.parse(breaksNextBuf.toString());
      final _TestRun breaksRun = reconcileBlockIdsForTesting(bpDoc, bnDoc);
      final MarkdownDocument breaksRec = breaksRun.$1;
      final ReconcileTelemetry breaksTelemetry = breaksRun.$2;

      expect(breaksRec.blocks.length, equals(5002));
      for (int i = 1; i <= 5000; i++) {
        expect(breaksRec.blocks[i].blockId, equals(bpDoc.blocks[i].blockId));
        _expectSameIdentity(breaksRec.blocks[i], bpDoc.blocks[i]);
      }
      expect(breaksTelemetry.bucketProbes, lessThanOrEqualTo(5005));
      expect(breaksTelemetry.totalWork, lessThan(20000));

      // Split list with 2,000 identical items across two lists (exercises leftover item pool without removeAt(k)).
      final StringBuffer dupListPrev = StringBuffer('# List v1\n\n');
      final StringBuffer dupListNext = StringBuffer('# List v2\n\n');
      for (int i = 0; i < 2000; i++) {
        dupListPrev.writeln('- Duplicate item');
        if (i == 1000) {
          dupListNext.write('\n## Split\n\n');
        }
        dupListNext.writeln('- Duplicate item');
      }
      dupListPrev.write('\nEnd v1\n');
      dupListNext.write('\nEnd v2\n');

      final MarkdownDocument dlPrev = engine.parse(dupListPrev.toString());
      final MarkdownDocument dlNext = engine.parse(dupListNext.toString());
      final _TestRun dlRun = reconcileBlockIdsForTesting(dlPrev, dlNext);
      final MarkdownDocument dlRec = dlRun.$1;
      final ReconcileTelemetry dlTelemetry = dlRun.$2;
      expect(dlRec.toHtml(), equals(dlNext.toHtml()));
      expect(dlTelemetry.totalWork, lessThan(15000));
    });

    test('preserves metadata, footnotes, and HTML on reconcile', () {
      // Mutation: delete _PendingFootnoteSectionReconcile, _reconcileDocumentFootnotes, or the lazy outline/remoteImageAddresses guards in replaceDocumentBlocks.
      const String docV1 = '''---
title: Guide
---

# Intro

See ![img](https://a.example/1.png), [ref], HTML, [^n1], and [^n2].

[ref]: https://example.com/ref
*[HTML]: HyperText Markup Language
[^n1]: Unchanged cited footnote.
[^n2]: Second footnote v1.
[^unused]: Unchanged uncited footnote.
''';
      const String docV2 = '''---
title: Guide
---

# Intro

New ![img](https://a.example/2.png), [ref], HTML, [^n1], and [^n2].

[ref]: https://example.com/ref
*[HTML]: HyperText Markup Language
[^n1]: Unchanged cited footnote.
[^n2]: Second footnote v2.
[^unused]: Unchanged uncited footnote.
''';

      final MarkdownDocument prev = engine.parse(docV1);
      final MarkdownDocument next = engine.parse(docV2);
      expect(hasResolvedDocumentOutline(next), isFalse);
      expect(hasResolvedDocumentRemoteImages(next), isFalse);

      final MarkdownDocument reconciled = reconcileBlockIds(prev, next);

      // Outline and remoteImageAddresses must stay deferred across reconcileBlockIds when unresolved on next.
      expect(hasResolvedDocumentOutline(reconciled), isFalse);
      expect(hasResolvedDocumentRemoteImages(reconciled), isFalse);

      // Partial FootnoteSectionNode reconciliation preserves [^n1] and section blockId while giving the modified section a fresh contentIdentity (itself) and refreshing edited [^n2].
      final MarkdownBlockNode prevLast = prev.blocks.last;
      final MarkdownBlockNode nextLast = next.blocks.last;
      final MarkdownBlockNode recLast = reconciled.blocks.last;
      final FootnoteSectionNode prevSec = prevLast as FootnoteSectionNode;
      final FootnoteSectionNode nextSec = nextLast as FootnoteSectionNode;
      final FootnoteSectionNode recSec = recLast as FootnoteSectionNode;
      expect(recSec.blockId, equals(prevSec.blockId));
      expect(
        identical(recSec.contentIdentity, prevSec.contentIdentity),
        isFalse,
      );
      expect(identical(recSec.contentIdentity, recSec), isTrue);
      final FootnoteDefinitionNode prevDef0 = prevSec.definitions[0];
      final FootnoteDefinitionNode recDef0 = recSec.definitions[0];
      expect(recDef0.blockId, equals(prevDef0.blockId));
      _expectSameIdentity(recDef0, prevDef0);
      _expectSameIdentity(recSec.definitions[1], nextSec.definitions[1]);

      // document.footnotes aligns cited footnotes identically with FootnoteSectionNode and preserves uncited [^unused].
      expect(reconciled.footnotes.length, equals(3));
      expect(identical(reconciled.footnotes[0], recSec.definitions[0]), isTrue);
      expect(identical(reconciled.footnotes[1], recSec.definitions[1]), isTrue);
      final FootnoteDefinitionNode prevUncited = prev.footnotes[2];
      final FootnoteDefinitionNode recUncited = reconciled.footnotes[2];
      expect(recUncited.blockId, equals(prevUncited.blockId));
      _expectSameIdentity(recUncited, prevUncited);

      expect(reconciled.source, equals(next.source));
      expect(reconciled.options, equals(next.options));
      expect(reconciled.frontmatter, equals(next.frontmatter));
      expect(reconciled.outline, equals(next.outline));
      expect(
        reconciled.remoteImageAddresses,
        equals(next.remoteImageAddresses),
      );
      expect(hasResolvedDocumentOutline(reconciled), isTrue);
      expect(hasResolvedDocumentRemoteImages(reconciled), isTrue);
      expect(reconciled.linkDefinitions, equals(next.linkDefinitions));
      expect(reconciled.abbreviations, equals(next.abbreviations));
      expect(reconciled.toHtml(), equals(next.toHtml()));
      expect(reconciled.toPlainText(), equals(next.toPlainText()));
      expect(reconciled.toJson(), equals(next.toJson()));
    });
  });

  group('FigureBlockNode caption position', () {
    const SourceSpan span = SourceSpan(
      startOffset: 0,
      endOffset: 40,
      startLine: 0,
      endLine: 4,
    );
    const ParagraphNode child = ParagraphNode(
      blockId: 'fg-child',
      children: <MarkdownInlineNode>[TextNode('Body')],
    );
    const FigureBlockNode captionFirst = FigureBlockNode(
      blockId: 'fg',
      children: <MarkdownBlockNode>[child],
      caption: 'Cap',
      captionInlines: <MarkdownInlineNode>[TextNode('Cap')],
      captionIndex: 0,
      span: span,
    );
    const FigureBlockNode captionLast = FigureBlockNode(
      blockId: 'fg',
      children: <MarkdownBlockNode>[child],
      caption: 'Cap',
      captionInlines: <MarkdownInlineNode>[TextNode('Cap')],
      span: span,
    );

    test('==, hashCode, contentHash and the reconciliation content check tell '
        'a caption-first figure from a caption-last one', () {
      // Mutations that must turn this red: drop `captionPosition` from `==`,
      // from `hashCode`, from the content hash, or from the reconciliation
      // content check (`blockContentEqualsNoHash` reads it without the hash).
      expect(captionFirst.captionPosition, 0);
      expect(captionLast.captionPosition, 1);
      expect(captionFirst == captionLast, isFalse);
      expect(captionFirst.hashCode, isNot(captionLast.hashCode));
      expect(captionFirst.contentHash, isNot(captionLast.contentHash));
      expect(blockContentEqualsNoHash(captionFirst, captionLast), isFalse);
      expect(blockContentEquals(captionFirst, captionLast), isFalse);
    });

    test(
      'figures that place the caption alike compare equal and hash alike',
      () {
        // An index at or past the end places the caption last, as null does;
        // a figure without a caption has no position to differ in.
        const FigureBlockNode pastEnd = FigureBlockNode(
          blockId: 'fg',
          children: <MarkdownBlockNode>[child],
          caption: 'Cap',
          captionInlines: <MarkdownInlineNode>[TextNode('Cap')],
          captionIndex: 5,
          span: span,
        );
        const FigureBlockNode bareNull = FigureBlockNode(
          blockId: 'fg',
          children: <MarkdownBlockNode>[child],
          span: span,
        );
        const FigureBlockNode bareZero = FigureBlockNode(
          blockId: 'fg',
          children: <MarkdownBlockNode>[child],
          captionIndex: 0,
          span: span,
        );
        for (final (FigureBlockNode a, FigureBlockNode b)
            in <(FigureBlockNode, FigureBlockNode)>[
              (pastEnd, captionLast),
              (bareZero, bareNull),
            ]) {
          expect(a.captionPosition, b.captionPosition);
          expect(a, equals(b));
          expect(a.hashCode, b.hashCode);
          expect(a.contentHash, b.contentHash);
          expect(blockContentEqualsNoHash(a, b), isTrue);
        }
        expect(bareZero.hasCaption, isFalse);
        expect(bareZero.captionPosition, 1);
      },
    );

    test('a caption-last figure hashes as one built without an index', () {
      const FigureBlockNode explicitLast = FigureBlockNode(
        blockId: 'fg',
        children: <MarkdownBlockNode>[child],
        caption: 'Cap',
        captionInlines: <MarkdownInlineNode>[TextNode('Cap')],
        captionIndex: 1,
        span: span,
      );
      expect(explicitLast.contentHash, captionLast.contentHash);
    });

    test('shiftSpan and rebindFrozenFigure keep the caption index', () {
      // Mutation that must turn this red: `rebindFrozenFigure` drops the
      // caption index (the shifted copy and the frozen copy read last).
      final FigureBlockNode parsed =
          engine
                  .parse(
                    '<figure>\n\n<figcaption>Cap</figcaption>\n\n'
                    '![a](a.png)\n\n</figure>\n',
                  )
                  .blocks
                  .single
              as FigureBlockNode;
      expect(parsed.captionPosition, 0);
      final FigureBlockNode shifted = parsed.shiftSpan(10, 2);
      expect(shifted.captionIndex, 0);
      expect(shifted.captionPosition, 0);

      final FigureBlockNode renamed = rebindFrozenFigure(
        shifted,
        blockId: 'renamed',
      );
      expect(renamed.blockId, 'renamed');
      expect(renamed.captionIndex, 0);
      expect(renamed.children.single.span, shifted.children.single.span);
      expect(renamed, equals(rebindFrozenFigure(shifted, blockId: 'renamed')));

      final FigureBlockNode rebuilt = rebindFrozenFigure(
        shifted,
        children: shifted.children,
      );
      expect(rebuilt.captionIndex, 0);
      expect(rebuilt.caption, 'Cap');
      expect(rebuilt.captionInlines, shifted.captionInlines);
      expect(rebuilt.span, shifted.span);
    });

    test(
      'reconcileBlockIds keeps the caption index of a figure that moves',
      () {
        const String figure =
            '<figure>\n\n<figcaption>Cap</figcaption>\n\n'
            '![a](a.png)\n\n</figure>\n';
        final MarkdownDocument prev = engine.parse(figure);
        final MarkdownDocument next = engine.parse('Lead.\n\n$figure');
        final MarkdownDocument reconciled = reconcileBlockIds(prev, next);
        final FigureBlockNode prevFigure =
            prev.blocks.single as FigureBlockNode;
        final FigureBlockNode figureAfter =
            reconciled.blocks.last as FigureBlockNode;
        expect(figureAfter.blockId, prevFigure.blockId);
        expect(figureAfter.span, next.blocks.last.span);
        expect(figureAfter.captionIndex, 0);
        expect(figureAfter.captionPosition, 0);
      },
    );

    test('rebinding a matched figure whose caption moved keeps no stale '
        'node', () {
      // Mutation that must turn this red: drop the caption position from the
      // rebind early return, which then hands back `prev` with its caption
      // first although `next` places it last.
      final FigureBlockNode prev =
          engine
                  .parse(
                    '<figure>\n\n<figcaption>Cap</figcaption>\n\n'
                    '![a](a.png)\n\n</figure>\n',
                  )
                  .blocks
                  .single
              as FigureBlockNode;
      final FigureBlockNode next = createFrozenFigureBlockNode(
        blockId: prev.blockId,
        children: prev.children,
        caption: prev.caption,
        captionInlines: prev.captionInlines,
        captionIndex: null,
        captionDirection: HtmlDirection.none,
        span: prev.span,
      );
      final MarkdownBlockNode rebound = rebindMatchedBlock(prev, next);
      expect(identical(rebound, prev), isFalse);
      expect((rebound as FigureBlockNode).captionPosition, 1);
      expect(rebound.blockId, prev.blockId);
    });
  });
}
