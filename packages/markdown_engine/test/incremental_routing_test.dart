import 'dart:convert';
import 'dart:io';

import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/ast.dart';
import 'package:markdown_engine/src/block_parser.dart'
    show ResumableBoundaryTable, maxResumableBoundarySegments;
import 'package:markdown_engine/src/document.dart';
import 'package:markdown_engine/src/incremental.dart';
import 'package:test/test.dart';

import 'support/repo_root.dart';

typedef _EditStep = ({String source, MarkdownTextEdit edit});

_EditStep _replaceFirstEdit(String source, String target, String replacement) {
  final int start = source.indexOf(target);
  if (start < 0) {
    throw ArgumentError('Target "$target" not found in source.');
  }
  final String next =
      '${source.substring(0, start)}$replacement${source.substring(start + target.length)}';
  final MarkdownTextEdit edit = MarkdownTextEdit(
    startOffset: start,
    oldEndOffset: start + target.length,
    newEndOffset: start + replacement.length,
  );
  return (source: next, edit: edit);
}

void _collectAllBlockIds(MarkdownDocument doc, List<String> idsOut) {
  final Set<Object> citedDefs = Set<Object>.identity();

  void walk(MarkdownBlockNode block) {
    idsOut.add(block.blockId);
    switch (block) {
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
        for (final MarkdownBlockNode c in block.children) {
          walk(c);
        }
      case AlertNode():
        for (final MarkdownBlockNode c in block.children) {
          walk(c);
        }
      case ListNode():
        for (final ListItemNode item in block.items) {
          walk(item);
        }
      case ListItemNode():
        for (final MarkdownBlockNode c in block.children) {
          walk(c);
        }
      case DetailsBlockNode():
        for (final MarkdownBlockNode c in block.children) {
          walk(c);
        }
      case AlignedBlockNode():
        for (final MarkdownBlockNode c in block.children) {
          walk(c);
        }
      case FigureBlockNode():
        for (final MarkdownBlockNode c in block.children) {
          walk(c);
        }
      case DefinitionListNode():
        for (final DefinitionGroup g in block.groups) {
          for (final List<MarkdownBlockNode> def in g.definitions) {
            for (final MarkdownBlockNode c in def) {
              walk(c);
            }
          }
        }
      case FootnoteDefinitionNode():
        for (final MarkdownBlockNode c in block.children) {
          walk(c);
        }
      case FootnoteSectionNode():
        for (final FootnoteDefinitionNode d in block.definitions) {
          citedDefs.add(d);
          walk(d);
        }
    }
  }

  for (final MarkdownBlockNode b in doc.blocks) {
    walk(b);
  }
  for (final FootnoteDefinitionNode fn in doc.footnotes) {
    if (fn.index == 0 && !citedDefs.contains(fn)) {
      walk(fn);
    }
  }
}

void _assertBlocksStructurallyMatch(
  List<MarkdownBlockNode> actual,
  List<MarkdownBlockNode> expected, {
  required String contextLabel,
}) {
  expect(
    actual.length,
    equals(expected.length),
    reason: '$contextLabel block count',
  );
  for (int i = 0; i < expected.length; i++) {
    final MarkdownBlockNode a = actual[i];
    final MarkdownBlockNode e = expected[i];
    expect(
      a.runtimeType,
      equals(e.runtimeType),
      reason: '$contextLabel block[$i] runtimeType',
    );
    expect(a.span, equals(e.span), reason: '$contextLabel block[$i] span');
    expect(
      blockContentEquals(a, e),
      isTrue,
      reason: '$contextLabel block[$i] structural content',
    );
    if (a is HeadingNode && e is HeadingNode) {
      expect(a.slug, equals(e.slug), reason: '$contextLabel heading[$i] slug');
      expect(a.text, equals(e.text), reason: '$contextLabel heading[$i] text');
    }
    if (a is CodeBlockNode && e is CodeBlockNode) {
      expect(
        a.codeUnitOffset,
        equals(e.codeUnitOffset),
        reason: '$contextLabel code[$i] codeUnitOffset',
      );
    }
    if (a is ListNode && e is ListNode) {
      expect(a.items.length, equals(e.items.length));
      for (int j = 0; j < e.items.length; j++) {
        expect(
          a.items[j].span,
          equals(e.items[j].span),
          reason: '$contextLabel list[$i].items[$j] span',
        );
        _assertBlocksStructurallyMatch(
          a.items[j].children,
          e.items[j].children,
          contextLabel: '$contextLabel list[$i].items[$j]',
        );
      }
    } else if (a is BlockQuoteNode && e is BlockQuoteNode) {
      _assertBlocksStructurallyMatch(
        a.children,
        e.children,
        contextLabel: '$contextLabel quote[$i]',
      );
    } else if (a is AlertNode && e is AlertNode) {
      _assertBlocksStructurallyMatch(
        a.children,
        e.children,
        contextLabel: '$contextLabel alert[$i]',
      );
    } else if (a is DetailsBlockNode && e is DetailsBlockNode) {
      _assertBlocksStructurallyMatch(
        a.children,
        e.children,
        contextLabel: '$contextLabel details[$i]',
      );
    } else if (a is AlignedBlockNode && e is AlignedBlockNode) {
      _assertBlocksStructurallyMatch(
        a.children,
        e.children,
        contextLabel: '$contextLabel aligned[$i]',
      );
    } else if (a is FigureBlockNode && e is FigureBlockNode) {
      _assertBlocksStructurallyMatch(
        a.children,
        e.children,
        contextLabel: '$contextLabel figure[$i]',
      );
    } else if (a is DefinitionListNode && e is DefinitionListNode) {
      expect(
        a.groups.length,
        equals(e.groups.length),
        reason: '$contextLabel defList[$i].groups.length',
      );
      for (int g = 0; g < e.groups.length; g++) {
        final DefinitionGroup aGroup = a.groups[g];
        final DefinitionGroup eGroup = e.groups[g];
        expect(
          aGroup.span,
          equals(eGroup.span),
          reason: '$contextLabel defList[$i].group[$g].span',
        );
        expect(
          aGroup.toPlainText(),
          equals(eGroup.toPlainText()),
          reason: '$contextLabel defList[$i].group[$g].toPlainText',
        );
        expect(
          aGroup.definitions.length,
          equals(eGroup.definitions.length),
          reason: '$contextLabel defList[$i].group[$g].defs.length',
        );
        for (int d = 0; d < eGroup.definitions.length; d++) {
          _assertBlocksStructurallyMatch(
            aGroup.definitions[d],
            eGroup.definitions[d],
            contextLabel: '$contextLabel defList[$i].group[$g].def[$d]',
          );
        }
      }
    } else if (a is FootnoteSectionNode && e is FootnoteSectionNode) {
      expect(a.definitions.length, equals(e.definitions.length));
      for (int j = 0; j < e.definitions.length; j++) {
        expect(a.definitions[j].label, equals(e.definitions[j].label));
        expect(a.definitions[j].index, equals(e.definitions[j].index));
        expect(
          a.definitions[j].referenceCount,
          equals(e.definitions[j].referenceCount),
        );
        expect(a.definitions[j].span, equals(e.definitions[j].span));
        _assertBlocksStructurallyMatch(
          a.definitions[j].children,
          e.definitions[j].children,
          contextLabel: '$contextLabel fnSection[$i].def[$j]',
        );
      }
    }
  }
}

void _assertFullDocumentParity(
  MarkdownDocument incrementalDoc,
  MarkdownDocument fullDoc, {
  required String reason,
}) {
  expect(incrementalDoc.source, equals(fullDoc.source), reason: '$reason src');
  expect(
    incrementalDoc.options,
    equals(fullDoc.options),
    reason: '$reason options',
  );
  expect(
    incrementalDoc.isEmpty,
    equals(fullDoc.isEmpty),
    reason: '$reason isEmpty',
  );
  expect(
    incrementalDoc.frontmatter,
    equals(fullDoc.frontmatter),
    reason: '$reason frontmatter',
  );
  expect(
    incrementalDoc.outline,
    equals(fullDoc.outline),
    reason: '$reason outline',
  );
  expect(
    incrementalDoc.remoteImageAddresses,
    equals(fullDoc.remoteImageAddresses),
    reason: '$reason remoteImageAddresses',
  );
  expect(
    incrementalDoc.linkDefinitions,
    equals(fullDoc.linkDefinitions),
    reason: '$reason linkDefinitions',
  );
  expect(
    incrementalDoc.abbreviations,
    equals(fullDoc.abbreviations),
    reason: '$reason abbreviations',
  );
  expect(
    incrementalDoc.undefinedFootnoteReferences,
    equals(fullDoc.undefinedFootnoteReferences),
    reason: '$reason undefinedFootnoteReferences',
  );
  expect(
    incrementalDoc.footnotes.length,
    equals(fullDoc.footnotes.length),
    reason: '$reason footnotes.length',
  );
  for (int i = 0; i < fullDoc.footnotes.length; i++) {
    final FootnoteDefinitionNode incFn = incrementalDoc.footnotes[i];
    final FootnoteDefinitionNode fullFn = fullDoc.footnotes[i];
    expect(incFn.label, equals(fullFn.label), reason: '$reason fn[$i].label');
    expect(incFn.index, equals(fullFn.index), reason: '$reason fn[$i].index');
    expect(
      incFn.referenceCount,
      equals(fullFn.referenceCount),
      reason: '$reason fn[$i].referenceCount',
    );
    expect(incFn.span, equals(fullFn.span), reason: '$reason fn[$i].span');
    expect(
      incFn.toPlainText(),
      equals(fullFn.toPlainText()),
      reason: '$reason fn[$i].toPlainText',
    );
    _assertBlocksStructurallyMatch(
      incFn.children,
      fullFn.children,
      contextLabel: '$reason fn[$i]',
    );
  }
  _assertBlocksStructurallyMatch(
    incrementalDoc.blocks,
    fullDoc.blocks,
    contextLabel: reason,
  );
  expect(
    incrementalDoc.toHtml(),
    equals(fullDoc.toHtml()),
    reason: '$reason toHtml',
  );
  expect(
    incrementalDoc.toPlainText(),
    equals(fullDoc.toPlainText()),
    reason: '$reason toPlainText',
  );
  expect(
    incrementalDoc.toJson(),
    equals(fullDoc.toJson()),
    reason: '$reason toJson',
  );

  final List<String> allIds = <String>[];
  _collectAllBlockIds(incrementalDoc, allIds);
  expect(
    allIds.toSet().length,
    equals(allIds.length),
    reason: '$reason duplicate blockIds: $allIds',
  );
}

void main() {
  const MarkdownEngine engine = MarkdownEngine();
  const IncrementalMarkdownParser parser = IncrementalMarkdownParser(
    engine: engine,
  );

  group('IncrementalMarkdownParser.plan and MarkdownTextEdit', () {
    // Mutation: omit `listNesting` from `MarkdownOptions.==` (red: `plan`
    // returns `incremental` and the result keeps the previous nesting).
    test('changing listNesting routes to a full reparse', () {
      final String deep = <String>[
        for (int i = 0; i < 12; i++) '${'  ' * i}- L${i + 1}',
      ].join('\n');
      const MarkdownOptions github = MarkdownOptions.github();
      final MarkdownOptions asWritten = github.copyWith(
        listNesting: MarkdownListNesting.asWritten,
      );
      final MarkdownDocument previous = engine.parse(deep, options: github);
      expect(
        parser.plan(previous, deep, options: github),
        MarkdownReparsePlan.incremental,
      );
      expect(
        parser.plan(previous, deep, options: asWritten),
        MarkdownReparsePlan.full,
      );
      final IncrementalParseResult result = parser.parseIncremental(
        deep,
        previousDocument: previous,
        options: asWritten,
      );
      expect(fellBackToFullParse(result), isTrue);
      expect(
        result.document.toHtml(),
        engine.parse(deep, options: asWritten).toHtml(),
      );
      expect(result.document.toHtml(), isNot(previous.toHtml()));
    });

    test('MarkdownTextEdit constructors, getters, and value equality', () {
      // Mutation: compute deletedLength/insertedLength with swapped endpoints or omit fields from ==.
      const MarkdownTextEdit rangeEdit = MarkdownTextEdit(
        startOffset: 10,
        oldEndOffset: 14,
        newEndOffset: 22,
      );
      const MarkdownTextEdit lengthEdit = MarkdownTextEdit.lengths(
        startOffset: 10,
        deletedLength: 4,
        insertedLength: 12,
      );
      const MarkdownTextEdit diffEdit = MarkdownTextEdit.lengths(
        startOffset: 10,
        deletedLength: 4,
        insertedLength: 11,
      );

      expect(rangeEdit, equals(lengthEdit));
      expect(rangeEdit.hashCode, equals(lengthEdit.hashCode));
      expect(rangeEdit, isNot(equals(diffEdit)));
      expect(rangeEdit.deletedLength, equals(4));
      expect(rangeEdit.insertedLength, equals(12));
      expect(rangeEdit.delta, equals(8));
      expect(rangeEdit.isNoOp, isFalse);
      expect(const MarkdownTextEdit.lengths(startOffset: 5).isNoOp, isTrue);
    });

    test(
      'plan performs zero AST hashing or lazy metadata materialization and handles < in large HTML-bearing documents',
      () {
        // Mutation: scan prefix/suffix blocks on `<` in dirty text or materialize deferred metadata inside plan().
        final StringBuffer buf = StringBuffer('<!-- header -->\n\n# Guide\n\n');
        for (int i = 0; i < 600; i++) {
          buf.write(
            'Paragraph $i with ![img](https://example.com/$i.png).\n\n',
          );
        }
        final String base = buf.toString();
        final MarkdownDocument doc = engine.parse(base);
        expect(hasResolvedDocumentOutline(doc), isFalse);
        expect(hasResolvedDocumentRemoteImages(doc), isFalse);

        final _EditStep edit = _replaceFirstEdit(
          base,
          'Paragraph 300 with',
          'Paragraph 300 x < y and <kbd>K</kbd> with',
        );
        MarkdownReparsePlan queryPlan() =>
            parser.plan(doc, edit.source, edit: edit.edit);
        final (MarkdownReparsePlan verdict, int hashes) =
            countBlockContentHashComputations(queryPlan);
        expect(verdict, equals(MarkdownReparsePlan.incremental));
        expect(hashes, equals(0));
        expect(hasResolvedDocumentOutline(doc), isFalse);
        expect(hasResolvedDocumentRemoteImages(doc), isFalse);

        final IncrementalParseResult res = parser.parseIncremental(
          edit.source,
          previousDocument: doc,
          edit: edit.edit,
        );
        expect(fellBackToFullParse(res), isFalse);
        expect(res.reusedBlockCount, greaterThan(590));
        expect(hasResolvedDocumentOutline(res.document), isFalse);
        expect(hasResolvedDocumentRemoteImages(res.document), isFalse);
        _assertFullDocumentParity(
          res.document,
          engine.parse(edit.source),
          reason: 'angle-bracket-with-leading-html-comment',
        );
      },
    );

    test(
      'plan routes bounded edits between recorded resumable boundaries to incremental across body, code, table, math, HTML, and CRLF',
      () {
        // Mutation: have plan() return full on tables, fences, math, HTML blocks, or CRLF with MarkdownTextEdit.
        const String base = '''# Overview

Intro paragraph with inline text.

```dart
final int x = 1;
```

| Col | Val |
| :-- | --: |
| a | 1 |

\$\$
a + b = c
\$\$

<div>
  raw html
</div>

- Item one
- Item two
''';
        final MarkdownDocument doc = engine.parse(base);

        expect(parser.plan(doc, base), equals(MarkdownReparsePlan.incremental));

        final _EditStep bodyEdit = _replaceFirstEdit(
          base,
          'Intro paragraph',
          'Updated intro',
        );
        expect(
          parser.plan(doc, bodyEdit.source, edit: bodyEdit.edit),
          equals(MarkdownReparsePlan.incremental),
        );

        final _EditStep fenceEdit = _replaceFirstEdit(
          base,
          'final int x = 1;',
          'final int x = 42;',
        );
        expect(
          parser.plan(doc, fenceEdit.source, edit: fenceEdit.edit),
          equals(MarkdownReparsePlan.incremental),
        );

        final _EditStep tableEdit = _replaceFirstEdit(
          base,
          '| a | 1 |',
          '| a | 99 |',
        );
        expect(
          parser.plan(doc, tableEdit.source, edit: tableEdit.edit),
          equals(MarkdownReparsePlan.incremental),
        );

        final _EditStep mathEdit = _replaceFirstEdit(
          base,
          'a + b = c',
          'x^2 + y^2 = z^2',
        );
        expect(
          parser.plan(doc, mathEdit.source, edit: mathEdit.edit),
          equals(MarkdownReparsePlan.incremental),
        );

        final _EditStep htmlEdit = _replaceFirstEdit(
          base,
          'raw html',
          'updated html',
        );
        expect(
          parser.plan(doc, htmlEdit.source, edit: htmlEdit.edit),
          equals(MarkdownReparsePlan.incremental),
        );

        final _EditStep listEdit = _replaceFirstEdit(
          base,
          'Item one',
          'Item one updated',
        );
        expect(
          parser.plan(doc, listEdit.source, edit: listEdit.edit),
          equals(MarkdownReparsePlan.incremental),
        );

        final String crlfBase = base.replaceAll('\n', '\r\n');
        final MarkdownDocument crlfDoc = engine.parse(crlfBase);
        final _EditStep crlfEdit = _replaceFirstEdit(
          crlfBase,
          'Item two',
          'Item two CRLF',
        );
        expect(
          parser.plan(crlfDoc, crlfEdit.source, edit: crlfEdit.edit),
          equals(MarkdownReparsePlan.incremental),
        );
        final IncrementalParseResult crlfRes = parser.parseIncremental(
          crlfEdit.source,
          previousDocument: crlfDoc,
          edit: crlfEdit.edit,
        );
        expect(fellBackToFullParse(crlfRes), isFalse);
        expect(crlfRes.reusedBlockCount, greaterThanOrEqualTo(5));
        _assertFullDocumentParity(
          crlfRes.document,
          engine.parse(crlfEdit.source),
          reason: 'crlf-with-text-edit',
        );
      },
    );

    test(
      'unhinted edit to a clean-LF document with a distant last-line CRLF finds the narrow edit window and preserves deferred chunk sources',
      () {
        // Mutation: omit slice suffix re-shrinking after dirty-range CRLF normalization (stretching the normalized window to the last-line CR beyond 4,096 code units so plan() returns full and parseIncremental reparses the tail), fail to expand across a split `\r\n` pair at the suffix edge, or call prevDoc.source unconditionally on multi-chunk deferred documents.
        final StringBuffer buf = StringBuffer(
          '# Architecture\n\nFirst paragraph before edit.\n\n',
        );
        for (int i = 0; i < 120; i++) {
          buf.write(
            'Section $i keeps over sixty clean-LF code units between boundaries.\n\n',
          );
        }
        buf.write('Last line.\n');
        final String cleanBase = buf.toString();
        final MarkdownDocument cleanDoc = engine.parse(cleanBase);
        expect(hasMaterializedDocumentSource(cleanDoc), isTrue);
        expect(identical(cachedNormalizedSource(cleanDoc), cleanBase), isTrue);

        // 1. Clean-LF previousDocument + unhinted edit near top with one CRLF on the last line (> 7,000 code units away).
        final String v1 = cleanBase
            .replaceFirst(
              'First paragraph before edit.',
              'First paragraph after edit.',
            )
            .replaceFirst('Last line.\n', 'Last line.\r\n');
        expect(
          parser.plan(cleanDoc, v1),
          equals(MarkdownReparsePlan.incremental),
        );
        final IncrementalParseResult r1 = parser.parseIncremental(
          v1,
          previousDocument: cleanDoc,
        );
        expect(fellBackToFullParse(r1), isFalse);
        expect(r1.reparsedBlockCount, equals(1));
        expect(r1.reusedBlockCount, equals(cleanDoc.blocks.length - 1));
        expect(hasMaterializedDocumentSource(r1.document), isTrue);
        expect(identical(r1.document.source, v1), isTrue);
        expect(cachedNormalizedSource(r1.document), isNotNull);
        _assertFullDocumentParity(
          r1.document,
          engine.parse(v1),
          reason: 'unhinted-clean-lf-with-distant-last-line-crlf',
        );

        // 2. Chained unhinted edit on r1.document (clean-LF body with one CRLF on the last line).
        final String v2 = v1.replaceFirst(
          'First paragraph after edit.',
          'First paragraph second edit.',
        );
        expect(
          parser.plan(r1.document, v2),
          equals(MarkdownReparsePlan.incremental),
        );
        final IncrementalParseResult r2 = parser.parseIncremental(
          v2,
          previousDocument: r1.document,
        );
        expect(fellBackToFullParse(r2), isFalse);
        expect(r2.reparsedBlockCount, equals(1));
        expect(r2.reusedBlockCount, equals(cleanDoc.blocks.length - 1));
        expect(hasMaterializedDocumentSource(r2.document), isTrue);
        expect(identical(r2.document.source, v2), isTrue);
        expect(cachedNormalizedSource(r2.document), isNotNull);
        _assertFullDocumentParity(
          r2.document,
          engine.parse(v2),
          reason: 'unhinted-chained-doc-with-distant-last-line-crlf',
        );

        // 3. Multi-chunk deferred `source` is not forced by `plan()` or `parseIncremental()`.
        final int splitAt = cleanBase.length ~/ 2;
        final List<String> twoChunks = <String>[
          cleanBase.substring(0, splitAt),
          cleanBase.substring(splitAt),
        ];
        final MarkdownDocument chunkDeferredDoc = createFrozenDocument(
          sourceChunks: twoChunks,
          sourceChunkCount: 2,
          sourceLength: cleanBase.length,
          options: cleanDoc.options,
          blocks: rawDocumentBlocks(cleanDoc),
          normalizedSource: cachedNormalizedSource(cleanDoc),
          idGeneration: cachedIdGeneration(cleanDoc),
          resumableBoundaries: cachedResumableBoundaries(cleanDoc),
          omittedFrom: null,
        );
        expect(hasMaterializedDocumentSource(chunkDeferredDoc), isFalse);

        final String cleanEdited = cleanBase.replaceFirst(
          'First paragraph before edit.',
          'First paragraph chunk edit.',
        );
        expect(
          parser.plan(chunkDeferredDoc, cleanEdited),
          equals(MarkdownReparsePlan.incremental),
        );
        expect(hasMaterializedDocumentSource(chunkDeferredDoc), isFalse);

        final IncrementalParseResult chunkRes = parser.parseIncremental(
          cleanEdited,
          previousDocument: chunkDeferredDoc,
        );
        expect(hasMaterializedDocumentSource(chunkDeferredDoc), isFalse);
        expect(hasMaterializedDocumentSource(chunkRes.document), isTrue);
        expect(identical(chunkRes.document.source, cleanEdited), isTrue);
        expect(
          identical(cachedNormalizedSource(chunkRes.document), cleanEdited),
          isTrue,
        );
        _assertFullDocumentParity(
          chunkRes.document,
          engine.parse(cleanEdited),
          reason: 'unhinted-edit-from-deferred-chunks',
        );

        final StreamingMarkdownController stream = StreamingMarkdownController(
          engine: engine,
        );
        stream
          ..append('# Stream\n\nFirst chunk.\n\n')
          ..append('Second chunk.');
        final MarkdownDocument streamSnap = stream.currentDocument;
        expect(hasMaterializedDocumentSource(streamSnap), isFalse);
        expect(
          parser.plan(streamSnap, '# Stream\n\nEdited.\n'),
          equals(MarkdownReparsePlan.full),
        );
        expect(hasMaterializedDocumentSource(streamSnap), isFalse);
      },
    );

    test(
      'plan routes missing boundaries, options changes, budget overflow, wide edits, unclosed frontmatter, and definitions to full while parseIncremental stays exact',
      () {
        // Mutation: omit boundary-distance cap, definition checks, or unclosed frontmatter check in plan().
        const String defsBase = '''---
title: Architecture
---

# Section One

First paragraph with [docs] and HTML.

Trailing paragraph[^fn1].

[docs]: https://example.com/docs
*[HTML]: HyperText Markup Language
[^fn1]: Footnote body.
''';
        final MarkdownDocument defsDoc = engine.parse(defsBase);

        expect(parser.plan(null, defsBase), equals(MarkdownReparsePlan.full));
        expect(parser.plan(defsDoc, ''), equals(MarkdownReparsePlan.full));
        expect(
          parser.plan(defsDoc, defsBase, options: const MarkdownOptions.gfm()),
          equals(MarkdownReparsePlan.full),
        );

        final MarkdownDocument cappedDoc = engine.parse(
          '# A\n\nPara 1.\n\nPara 2.\n',
          options: const MarkdownOptions(maxInputLength: 30),
        );
        expect(
          parser.plan(
            cappedDoc,
            '# A\n\nPara 1 with much longer text exceeding cap.\n\nPara 2.\n',
          ),
          equals(MarkdownReparsePlan.full),
        );

        // Document with definitions routes plan() to full.
        final _EditStep bodyWithDefs = _replaceFirstEdit(
          defsBase,
          'First paragraph',
          'Edited paragraph',
        );
        expect(
          parser.plan(defsDoc, bodyWithDefs.source, edit: bodyWithDefs.edit),
          equals(MarkdownReparsePlan.full),
        );

        // Public MarkdownDocument constructor lacks recorded resumable boundaries -> full.
        final MarkdownDocument plainParsed = engine.parse(
          '# H\n\nPara 1.\n\nPara 2.\n',
        );
        final MarkdownDocument manualDoc = MarkdownDocument(
          source: plainParsed.source,
          options: plainParsed.options,
          blocks: plainParsed.blocks,
        );
        final _EditStep manualEdit = _replaceFirstEdit(
          manualDoc.source,
          'Para 1.',
          'Para 1 edited.',
        );
        expect(
          parser.plan(manualDoc, manualEdit.source, edit: manualEdit.edit),
          equals(MarkdownReparsePlan.full),
        );

        // Unclosed leading `---` (including trailing NBSP) with a key on the
        // second line has only boundary 0 -> full.
        const String leadingOpener =
            '---\u00A0\nk: v\n\nParagraph one.\n\nParagraph two.\n';
        final MarkdownDocument openerDoc = engine.parse(leadingOpener);
        expect(openerDoc.frontmatter, isNull);
        expect(cachedResumableBoundaries(openerDoc)!.length, 1);
        final _EditStep closeFmEdit = _replaceFirstEdit(
          leadingOpener,
          'Paragraph two.',
          '---',
        );
        expect(
          parser.plan(openerDoc, closeFmEdit.source, edit: closeFmEdit.edit),
          equals(MarkdownReparsePlan.full),
        );
        final IncrementalParseResult closedFmRes = parser.parseIncremental(
          closeFmEdit.source,
          previousDocument: openerDoc,
          edit: closeFmEdit.edit,
        );
        expect(closedFmRes.document.frontmatter, isNotNull);
        _assertFullDocumentParity(
          closedFmRes.document,
          engine.parse(closeFmEdit.source),
          reason: 'unclosed-nbsp-frontmatter-closed-later',
        );

        // A leading `---` (including trailing NBSP) followed by a blank line
        // opens no frontmatter, so its boundaries let the edit resume.
        const String leadingHr =
            '---\u00A0\n\nParagraph one.\n\nParagraph two.\n';
        final MarkdownDocument hrDoc = engine.parse(leadingHr);
        expect(hrDoc.frontmatter, isNull);
        final _EditStep hrEdit = _replaceFirstEdit(
          leadingHr,
          'Paragraph two.',
          '---',
        );
        expect(
          parser.plan(hrDoc, hrEdit.source, edit: hrEdit.edit),
          equals(MarkdownReparsePlan.incremental),
        );
        final IncrementalParseResult hrRes = parser.parseIncremental(
          hrEdit.source,
          previousDocument: hrDoc,
          edit: hrEdit.edit,
        );
        expect(hrRes.document.frontmatter, isNull);
        _assertFullDocumentParity(
          hrRes.document,
          engine.parse(hrEdit.source),
          reason: 'leading-nbsp-rule-and-blank-line-edited',
        );

        // Edit spanning > 4096 UTF-16 code units between boundaries routes plan() to full,
        // while parseIncremental() still converges and matches full parse.
        final String hugeFenceBody = 'const int v = 1;\n' * 300;
        final String hugeDocSrc =
            '# Header\n\n```dart\n$hugeFenceBody```\n\nFooter.\n';
        final MarkdownDocument hugeDoc = engine.parse(hugeDocSrc);
        final _EditStep hugeFenceEdit = _replaceFirstEdit(
          hugeDocSrc,
          'const int v = 1;',
          'const int v = 2;',
        );
        expect(
          parser.plan(hugeDoc, hugeFenceEdit.source, edit: hugeFenceEdit.edit),
          equals(MarkdownReparsePlan.full),
        );
        final IncrementalParseResult hugeRes = parser.parseIncremental(
          hugeFenceEdit.source,
          previousDocument: hugeDoc,
          edit: hugeFenceEdit.edit,
        );
        expect(hugeRes.reusedBlockCount, equals(2));
        _assertFullDocumentParity(
          hugeRes.document,
          engine.parse(hugeFenceEdit.source),
          reason: 'wide-boundary-window-convergence',
        );
      },
    );
  });

  group('Block-parser resumable boundary convergence regressions', () {
    test(
      'converges to EOF when deleting closing dollar-math delimiter swallows trailing blocks',
      () {
        // Mutation: ignore open _MathOpenBlock in _isIdleAtLineBoundary or stop convergence before _stack.length == 1.
        for (final String base in const <String>[
          '# Title\n\n\$\$\nx + y\n\$\$\n\n## Trailing\n\nBody ![i](https://example.com/a.png).\n',
          '# Title\n\n\$\$\nx + y\n\$\$\n\n## Trailing\n\nBody ![i](https://example.com/a.png)[^1].\n\n[^1]: Note.\n',
        ]) {
          final MarkdownDocument doc = engine.parse(base);
          doc.outline;
          doc.remoteImageAddresses;
          const MarkdownTextEdit delClose = MarkdownTextEdit(
            startOffset: 17,
            oldEndOffset: 20,
            newEndOffset: 17,
          );
          final String edited = '${base.substring(0, 17)}${base.substring(20)}';

          final IncrementalParseResult res = parser.parseIncremental(
            edited,
            previousDocument: doc,
            edit: delClose,
          );
          _assertFullDocumentParity(
            res.document,
            engine.parse(edited),
            reason: 'unclosed-dollar-math-swallows-tail',
          );
        }
      },
    );

    test(
      'merges paragraph-interrupting and post-heading lists with adjacent suffix lists into a loose list',
      () {
        // Mutation: record an idle boundary immediately after a top-level _ListOpenBlock.
        const String base = '# Title\n\nIntro paragraph.\n\n- Suffix item\n';
        final MarkdownDocument doc = engine.parse(base);
        final _EditStep interruptEdit = _replaceFirstEdit(
          base,
          'Intro paragraph.',
          'Intro paragraph.\n- First item',
        );
        final IncrementalParseResult res = parser.parseIncremental(
          interruptEdit.source,
          previousDocument: doc,
          edit: interruptEdit.edit,
        );
        expect(res.document.blocks.whereType<ListNode>().length, equals(1));
        expect((res.document.blocks[2] as ListNode).tight, isFalse);
        _assertFullDocumentParity(
          res.document,
          engine.parse(interruptEdit.source),
          reason: 'paragraph-interrupting-list-merges-suffix-list',
        );

        const String afterHeadingBase = '# Title\n\n- Suffix item\n';
        final MarkdownDocument hDoc = engine.parse(afterHeadingBase);
        final _EditStep afterHeadingEdit = _replaceFirstEdit(
          afterHeadingBase,
          '# Title',
          '# Title\n- Lead item',
        );
        final IncrementalParseResult hRes = parser.parseIncremental(
          afterHeadingEdit.source,
          previousDocument: hDoc,
          edit: afterHeadingEdit.edit,
        );
        _assertFullDocumentParity(
          hRes.document,
          engine.parse(afterHeadingEdit.source),
          reason: 'post-heading-list-merges-suffix-list',
        );
      },
    );

    test(
      'absorbs suffix indented code and definition continuations into preceding lists and definition lists',
      () {
        // Mutation: omit _ListOpenBlock or _inTopLevelDefList from _isIdleAtLineBoundary.
        const String listCodeBase =
            '# Title\n\nParagraph.\n\n    indented code\n';
        final MarkdownDocument listCodeDoc = engine.parse(listCodeBase);
        final _EditStep toList = _replaceFirstEdit(
          listCodeBase,
          'Paragraph.',
          '- List item',
        );
        final IncrementalParseResult listCodeRes = parser.parseIncremental(
          toList.source,
          previousDocument: listCodeDoc,
          edit: toList.edit,
        );
        _assertFullDocumentParity(
          listCodeRes.document,
          engine.parse(toList.source),
          reason: 'list-absorbs-suffix-indented-code',
        );

        final _EditStep toDefList = _replaceFirstEdit(
          listCodeBase,
          'Paragraph.',
          'Term\n: Definition',
        );
        final IncrementalParseResult defCodeRes = parser.parseIncremental(
          toDefList.source,
          previousDocument: listCodeDoc,
          edit: toDefList.edit,
        );
        _assertFullDocumentParity(
          defCodeRes.document,
          engine.parse(toDefList.source),
          reason: 'def-list-absorbs-suffix-indented-code',
        );

        const String defContBase = '# Title\n\nParagraph.\n\n: Second def\n';
        final MarkdownDocument defContDoc = engine.parse(defContBase);
        final _EditStep startDef = _replaceFirstEdit(
          defContBase,
          'Paragraph.',
          'Term\n: First def',
        );
        final IncrementalParseResult defContRes = parser.parseIncremental(
          startDef.source,
          previousDocument: defContDoc,
          edit: startDef.edit,
        );
        _assertFullDocumentParity(
          defContRes.document,
          engine.parse(startDef.source),
          reason: 'def-list-absorbs-suffix-colon-paragraph',
        );

        const String headingCodeBase = '# Title\n\n    indented code\n';
        final MarkdownDocument hcDoc = engine.parse(headingCodeBase);
        final _EditStep removeBlankAfterH = _replaceFirstEdit(
          headingCodeBase,
          '# Title\n\n',
          '# Title\n',
        );
        final IncrementalParseResult hcRes = parser.parseIncremental(
          removeBlankAfterH.source,
          previousDocument: hcDoc,
          edit: removeBlankAfterH.edit,
        );
        _assertFullDocumentParity(
          hcRes.document,
          engine.parse(removeBlankAfterH.source),
          reason: 'delete-blank-between-heading-and-indented-code',
        );
      },
    );

    test(
      'handles unclosed details, figure, and aligned HTML containers when Type-6 blocks absorb closing tags',
      () {
        // Mutation: omit _htmlContainerState from _isIdleAtLineBoundary or treat merged Type-6 `</details>` lines as standalone closers.
        const String base = '''# Title

Middle.

<details>
<summary>Second</summary>

Body 2
</details>
''';
        final MarkdownDocument doc = engine.parse(base);
        final _EditStep unclosedDetails = _replaceFirstEdit(
          base,
          'Middle.',
          '<details>\n<summary>First</summary>\n\n<div>Body 1</div>\n</details>',
        );
        final IncrementalParseResult res = parser.parseIncremental(
          unclosedDetails.source,
          previousDocument: doc,
          edit: unclosedDetails.edit,
        );
        _assertFullDocumentParity(
          res.document,
          engine.parse(unclosedDetails.source),
          reason: 'type6-absorbed-details-closer-steals-suffix-details',
        );

        const String alignedBase = '''# Title

Middle.

<div align="center">

Second aligned.

</div>
''';
        final MarkdownDocument alignedDoc = engine.parse(alignedBase);
        final _EditStep unclosedAligned = _replaceFirstEdit(
          alignedBase,
          'Middle.',
          '<div align="right">\n\n<span>open\n</div>',
        );
        final IncrementalParseResult alignedRes = parser.parseIncremental(
          unclosedAligned.source,
          previousDocument: alignedDoc,
          edit: unclosedAligned.edit,
        );
        _assertFullDocumentParity(
          alignedRes.document,
          engine.parse(unclosedAligned.source),
          reason: 'unclosed-div-align-steals-suffix-div-close',
        );
      },
    );

    test(
      'extracts YAML and TOML frontmatter when opener has trailing non-ASCII whitespace',
      () {
        // Mutation: restrict frontmatter opener whitespace check to ASCII space/tab instead of trimRight() or preserve stale prevDoc.frontmatter at offset 0.
        const String base = 'Paragraph 1.\n\nParagraph 2.\n';
        final MarkdownDocument doc = engine.parse(base);
        final _EditStep insertNbspFm = _replaceFirstEdit(
          base,
          'Paragraph 1.',
          '---\u00A0\ntitle: X\n---',
        );
        final IncrementalParseResult res = parser.parseIncremental(
          insertNbspFm.source,
          previousDocument: doc,
          edit: insertNbspFm.edit,
        );
        expect(res.document.frontmatter, isNotNull);
        expect(res.document.frontmatter!.entries['title'], equals('X'));
        _assertFullDocumentParity(
          res.document,
          engine.parse(insertNbspFm.source),
          reason: 'insert-frontmatter-with-nbsp-opener',
        );
      },
    );

    test(
      'recursively scans nested container blockIds when cachedIdGeneration is absent',
      () {
        // Mutation: inspect only top-level blockIds in maxIdGenerationInDoc without recursing into ListItemNode children.
        const String v0 = '# T\n\n- a\n- b\n\n- c\n- d\n';
        final MarkdownDocument d0 = engine.parse(v0);

        final _EditStep step1 = _replaceFirstEdit(v0, '- b', '- b\n- x');
        final IncrementalParseResult r1 = parser.parseIncremental(
          step1.source,
          previousDocument: d0,
          edit: step1.edit,
        );
        final MarkdownDocument d1 = r1.document;

        // Reconstruct via public MarkdownDocument constructor (cachedIdGeneration == null).
        final MarkdownDocument publicCopy = MarkdownDocument(
          source: d1.source,
          options: d1.options,
          blocks: d1.blocks,
          footnotes: d1.footnotes,
        );
        expect(cachedIdGeneration(publicCopy), isNull);

        // 1. Direct reconcileBlockIds + subsequent incremental edit must not reuse inc2-0.
        final MarkdownDocument reconciledCopy = reconcileBlockIds(
          publicCopy,
          engine.parse(d1.source),
        );
        final _EditStep step2 = _replaceFirstEdit(d1.source, '- d', '- d\n- y');
        final IncrementalParseResult r2FromReconciled = parser.parseIncremental(
          step2.source,
          previousDocument: reconciledCopy,
          edit: step2.edit,
        );
        _assertFullDocumentParity(
          r2FromReconciled.document,
          engine.parse(step2.source),
          reason: 'recursive-id-gen-after-reconcile-public-copy',
        );

        // 2. Direct parseIncremental on publicCopy must also produce unique IDs.
        final IncrementalParseResult r2Direct = parser.parseIncremental(
          step2.source,
          previousDocument: publicCopy,
          edit: step2.edit,
        );
        _assertFullDocumentParity(
          r2Direct.document,
          engine.parse(step2.source),
          reason: 'recursive-id-gen-direct-public-copy',
        );
      },
    );

    test(
      'propagates headings parsed inside definition-list indented sub-blocks to outline and slugs (seed 5421)',
      () {
        // Mutation: omit `if (sub.hasHeading) { _hasHeading = true; }` in `_extractDefinitionLists` (`block_parser.dart`) and `containsHeadingInBlocks(dirtyBlocks)` in `incremental.dart`.
        const String base = '''Lead paragraph.

Placeholder line

    ## Foo

Trailing paragraph.
''';
        final MarkdownDocument doc0 = engine.parse(base);
        expect(doc0.outline, isEmpty);
        expect(hasResolvedDocumentOutline(doc0), isTrue);

        final _EditStep toDefList = _replaceFirstEdit(
          base,
          'Placeholder line',
          'Term\n: Def',
        );
        final IncrementalParseResult res = parser.parseIncremental(
          toDefList.source,
          previousDocument: doc0,
          edit: toDefList.edit,
        );
        expect(fellBackToFullParse(res), isFalse);
        expect(res.document.outline.length, equals(1));
        expect(res.document.outline.single.text, equals('Foo'));
        expect(res.document.outline.single.level, equals(2));
        expect(res.document.outline.single.slug, equals('foo'));
        _assertFullDocumentParity(
          res.document,
          engine.parse(toDefList.source),
          reason: 'seed-5421-deflist-indented-subparse-heading-outline',
        );

        const String dupBase = '''# Intro

Term candidate

    ## Foo

## Foo
''';
        final MarkdownDocument dupDoc0 = engine.parse(dupBase);
        expect(dupDoc0.outline.length, equals(2));
        expect(dupDoc0.outline[1].slug, equals('foo'));

        final _EditStep appendColonDef = _replaceFirstEdit(
          dupBase,
          'Term candidate',
          'Term candidate\n: Definition item',
        );
        final IncrementalParseResult dupRes = parser.parseIncremental(
          appendColonDef.source,
          previousDocument: dupDoc0,
          edit: appendColonDef.edit,
        );
        expect(fellBackToFullParse(dupRes), isFalse);
        expect(dupRes.document.outline.length, equals(3));
        expect(dupRes.document.outline[1].slug, equals('foo'));
        expect(dupRes.document.outline[2].slug, equals('foo-1'));
        _assertFullDocumentParity(
          dupRes.document,
          engine.parse(appendColonDef.source),
          reason: 'seed-5185-deflist-append-subparse-heading-slug-dedup',
        );
      },
    );
  });

  group('Definition routing at 0.2.1 parity and footnote reconciliation', () {
    test(
      'keeps documents with link definitions and abbreviations incremental on prose edits and resolves against previous maps',
      () {
        // Mutation: send every document with linkDefinitions or abbreviations to a full parse (_hasDocumentDefinitions), omit prevDoc.linkDefinitions / prevDoc.abbreviations from slice parseInlines, or skip suffix MarkdownLinkDefinition.span shifting.
        const String readmeSrc = '''# Package README

Intro paragraph.

Body paragraph.

Footer paragraph.

[guide]: https://example.com/guide "Guide"
[logo]: https://example.com/logo.png
*[HTML]: HyperText Markup Language
''';
        final MarkdownDocument doc0 = engine.parse(readmeSrc);
        expect(doc0.outline.length, equals(1));
        expect(doc0.remoteImageAddresses, isEmpty);
        final String headingId = doc0.blocks[0].blockId;
        final Object headingIdentity = doc0.blocks[0].contentIdentity;
        final String footerId = doc0.blocks[3].blockId;

        final _EditStep proseEdit = _replaceFirstEdit(
          readmeSrc,
          'Body paragraph.',
          'Updated body linking [guide] and HTML specs.\nWith ![icon][logo].',
        );
        expect(
          parser.plan(doc0, proseEdit.source, edit: proseEdit.edit),
          equals(MarkdownReparsePlan.incremental),
        );
        expect(
          parser.plan(doc0, proseEdit.source),
          equals(MarkdownReparsePlan.incremental),
        );

        final IncrementalParseResult res = parser.parseIncremental(
          proseEdit.source,
          previousDocument: doc0,
          edit: proseEdit.edit,
        );
        expect(fellBackToFullParse(res), isFalse);
        expect(res.reusedBlockCount, equals(3));
        expect(res.reparsedBlockCount, equals(1));
        expect(res.document.blocks[0].blockId, equals(headingId));
        expect(
          identical(res.document.blocks[0].contentIdentity, headingIdentity),
          isTrue,
        );
        expect(res.document.blocks[3].blockId, equals(footerId));
        expect(
          res.document.toHtml(),
          contains(
            '<a href="https://example.com/guide" title="Guide">guide</a>',
          ),
        );
        expect(
          res.document.toHtml(),
          contains('<abbr title="HyperText Markup Language">HTML</abbr>'),
        );
        expect(
          res.document.remoteImageAddresses,
          equals(<String>['https://example.com/logo.png']),
        );
        _assertFullDocumentParity(
          res.document,
          engine.parse(proseEdit.source),
          reason: 'prose-edit-with-link-defs-and-abbrs',
        );
      },
    );

    test(
      'routes edits turning a link or abbreviation definition into paragraph text to a full parse',
      () {
        // Mutation: check only [resumeOffset, win.normOldEnd) or dirtyPhase1.linkDefinitions without checking the post-convergence old window (or stop mEnd at an unblanked boundary in plan()), leaving [guide] or *[HTML] active when text typed before it turns it into paragraph text.
        const String base = '''# Header

See [guide] and HTML.

[guide]: https://example.com/guide

*[HTML]: HyperText Markup Language

Footer.
''';
        final MarkdownDocument doc0 = engine.parse(base);
        expect(
          doc0.toHtml(),
          contains('<a href="https://example.com/guide">guide</a>'),
        );
        expect(
          doc0.toHtml(),
          contains('<abbr title="HyperText Markup Language">HTML</abbr>'),
        );
        final String headerId = doc0.blocks[0].blockId;
        final Object headerIdentity = doc0.blocks[0].contentIdentity;
        final String footerId = doc0.blocks[2].blockId;

        final int linkDefOffset = base.indexOf('[guide]:');
        const String leadLine = 'Lead line\n';
        final MarkdownTextEdit typeAboveLinkDef = MarkdownTextEdit.lengths(
          startOffset: linkDefOffset,
          insertedLength: leadLine.length,
        );
        final String afterLinkDeactivated =
            '${base.substring(0, linkDefOffset)}$leadLine${base.substring(linkDefOffset)}';

        expect(
          parser.plan(doc0, afterLinkDeactivated, edit: typeAboveLinkDef),
          equals(MarkdownReparsePlan.full),
        );
        expect(
          parser.plan(doc0, afterLinkDeactivated),
          equals(MarkdownReparsePlan.full),
        );
        final IncrementalParseResult r1 = parser.parseIncremental(
          afterLinkDeactivated,
          previousDocument: doc0,
          edit: typeAboveLinkDef,
        );
        expect(fellBackToFullParse(r1), isTrue);
        expect(r1.document.linkDefinitions, isEmpty);
        expect(r1.document.blocks[0].blockId, equals(headerId));
        expect(
          identical(r1.document.blocks[0].contentIdentity, headerIdentity),
          isTrue,
        );
        expect(r1.document.blocks.last.blockId, equals(footerId));
        expect(
          r1.document.toHtml(),
          isNot(contains('<a href="https://example.com/guide">guide</a>')),
        );
        expect(
          r1.document.toHtml(),
          contains(
            '<p>See [guide] and <abbr title="HyperText Markup Language">HTML</abbr>.</p>',
          ),
        );
        _assertFullDocumentParity(
          r1.document,
          engine.parse(afterLinkDeactivated),
          reason: 'line-typed-above-link-def-turns-def-into-paragraph',
        );

        final int abbrOffset = afterLinkDeactivated.indexOf('*[HTML]:');
        const String prefix = 'Prefix ';
        final MarkdownTextEdit typeBeforeAbbr = MarkdownTextEdit.lengths(
          startOffset: abbrOffset,
          insertedLength: prefix.length,
        );
        final String afterAbbrDeactivated =
            '${afterLinkDeactivated.substring(0, abbrOffset)}$prefix${afterLinkDeactivated.substring(abbrOffset)}';

        expect(
          parser.plan(r1.document, afterAbbrDeactivated, edit: typeBeforeAbbr),
          equals(MarkdownReparsePlan.full),
        );
        expect(
          parser.plan(r1.document, afterAbbrDeactivated),
          equals(MarkdownReparsePlan.full),
        );
        final IncrementalParseResult r2 = parser.parseIncremental(
          afterAbbrDeactivated,
          previousDocument: r1.document,
          edit: typeBeforeAbbr,
        );
        expect(fellBackToFullParse(r2), isTrue);
        expect(r2.document.abbreviations, isEmpty);
        expect(r2.document.blocks[0].blockId, equals(headerId));
        expect(r2.document.blocks.last.blockId, equals(footerId));
        expect(r2.document.toHtml(), isNot(contains('<abbr')));
        expect(r2.document.toHtml(), contains('<p>See [guide] and HTML.</p>'));
        _assertFullDocumentParity(
          r2.document,
          engine.parse(afterAbbrDeactivated),
          reason: 'prefix-typed-before-abbr-turns-def-into-paragraph',
        );
      },
    );

    test(
      'routes edits turning paragraph text into a link or abbreviation definition to a full parse',
      () {
        // Mutation: omit mightContainDefinitionInRange on the new window or dirtyPhase1 definition fallback, failing to resolve earlier [guide] or HTML references when paragraph text becomes a definition.
        const String plainSrc = '''# Header

See [guide] and HTML.

Lead line
[guide]: https://example.com/guide

Prefix *[HTML]: HyperText Markup Language

Footer.
''';
        final MarkdownDocument doc0 = engine.parse(plainSrc);
        expect(doc0.linkDefinitions, isEmpty);
        expect(doc0.abbreviations, isEmpty);
        final String headerId = doc0.blocks[0].blockId;
        final Object headerIdentity = doc0.blocks[0].contentIdentity;
        final String footerId = doc0.blocks.last.blockId;

        final _EditStep toLinkDef = _replaceFirstEdit(
          plainSrc,
          'Lead line\n[guide]:',
          'Lead line\n\n[guide]:',
        );
        expect(
          parser.plan(doc0, toLinkDef.source, edit: toLinkDef.edit),
          equals(MarkdownReparsePlan.full),
        );
        expect(
          parser.plan(doc0, toLinkDef.source),
          equals(MarkdownReparsePlan.full),
        );
        final IncrementalParseResult r1 = parser.parseIncremental(
          toLinkDef.source,
          previousDocument: doc0,
          edit: toLinkDef.edit,
        );
        expect(fellBackToFullParse(r1), isTrue);
        expect(
          r1.document.linkDefinitions['guide']?.destination,
          equals('https://example.com/guide'),
        );
        expect(r1.document.blocks[0].blockId, equals(headerId));
        expect(
          identical(r1.document.blocks[0].contentIdentity, headerIdentity),
          isTrue,
        );
        expect(r1.document.blocks.last.blockId, equals(footerId));
        expect(
          r1.document.toHtml(),
          contains('<a href="https://example.com/guide">guide</a>'),
        );
        _assertFullDocumentParity(
          r1.document,
          engine.parse(toLinkDef.source),
          reason: 'paragraph-turned-into-link-def',
        );

        final _EditStep toAbbrDef = _replaceFirstEdit(
          toLinkDef.source,
          'Prefix *[HTML]:',
          '*[HTML]:',
        );
        expect(
          parser.plan(r1.document, toAbbrDef.source, edit: toAbbrDef.edit),
          equals(MarkdownReparsePlan.full),
        );
        final IncrementalParseResult r2 = parser.parseIncremental(
          toAbbrDef.source,
          previousDocument: r1.document,
          edit: toAbbrDef.edit,
        );
        expect(fellBackToFullParse(r2), isTrue);
        expect(
          r2.document.abbreviations['HTML'],
          equals('HyperText Markup Language'),
        );
        expect(r2.document.blocks[0].blockId, equals(headerId));
        expect(r2.document.blocks.last.blockId, equals(footerId));
        expect(
          r2.document.toHtml(),
          contains('<abbr title="HyperText Markup Language">HTML</abbr>'),
        );
        _assertFullDocumentParity(
          r2.document,
          engine.parse(toAbbrDef.source),
          reason: 'paragraph-turned-into-abbr-def',
        );
      },
    );

    test(
      'preserves unchanged block, list-item, and footnote IDs via full-parse fallback on footnote and definition documents',
      () {
        // Mutation: skip reconcileBlockIds on full-reparse fallback or diverge on multiline image alt, uncited heading slugs, or uncited chains.
        const String v1 = '''# Study

Lead paragraph.

- Alpha item
- Beta item

![line1
line2[^a]](https://example.com/i.png)

[^a]: Alpha note.
[^b]: Beta note.
[^u]:
    ## Note [^a]
''';
        final MarkdownDocument doc1 = engine.parse(v1);
        final String headingId = doc1.blocks[0].blockId;
        final ListNode list1 = doc1.blocks[2] as ListNode;

        final _EditStep step1 = _replaceFirstEdit(
          v1,
          'Lead paragraph.',
          'Lead[^b].',
        );
        expect(
          parser.plan(doc1, step1.source, edit: step1.edit),
          equals(MarkdownReparsePlan.full),
        );
        final IncrementalParseResult res1 = parser.parseIncremental(
          step1.source,
          previousDocument: doc1,
          edit: step1.edit,
        );
        expect(res1.document.blocks[0].blockId, equals(headingId));
        final ListNode list2 = res1.document.blocks[2] as ListNode;
        expect(list2.blockId, equals(list1.blockId));
        expect(list2.items[0].blockId, equals(list1.items[0].blockId));
        expect(list2.items[1].blockId, equals(list1.items[1].blockId));
        _assertFullDocumentParity(
          res1.document,
          engine.parse(step1.source),
          reason: 'footnote-multiline-image-alt-and-uncited-heading-slug',
        );

        // Uncited footnote citing another uncited footnote when transitioning 0 -> 1 body citations.
        const String uncitedChain =
            '# Doc\n\nLead.\n\n[^a]: Alpha.\n[^u1]: Cites [^u2].\n[^u2]: Target.\n';
        final MarkdownDocument chainDoc = engine.parse(uncitedChain);
        expect(chainDoc.footnotes.length, equals(3));
        final _EditStep citeAlpha = _replaceFirstEdit(
          uncitedChain,
          'Lead.',
          'Lead[^a].',
        );
        final IncrementalParseResult chainRes = parser.parseIncremental(
          citeAlpha.source,
          previousDocument: chainDoc,
          edit: citeAlpha.edit,
        );
        _assertFullDocumentParity(
          chainRes.document,
          engine.parse(citeAlpha.source),
          reason: 'uncited-chain-0-to-1-body-citation',
        );
      },
    );

    test(
      'full-reparse fallback keeps every block, list-item, and footnote ID outside the edit window without hashing them',
      () {
        // Mutation: hash every block — running contentHash reconciliation across outside-window blocks and footnotes during the full-reparse fallback fails the contentHash computation counter.
        const int sectionCount = 40;
        final StringBuffer buf = StringBuffer();
        for (int s = 0; s < sectionCount; s++) {
          final String ref = s == 5 ? '[^fn1]' : (s == 30 ? '[^fn2]' : '');
          buf
            ..write('## Section $s\n\n')
            ..write('Body $s prose paragraph$ref.\n\n')
            ..write('- Item $s.a\n- Item $s.b\n\n')
            ..write('```dart\nfinal int v$s = $s;\n```\n\n');
        }
        buf
          ..write('[^fn1]: Cited note one.\n')
          ..write(
            '[^fn2]: Cited note two.\n\n    Second paragraph of note two.\n',
          )
          ..write('[^uncited]: Uncited note preserved.\n');

        final String baseSrc = buf.toString();
        final MarkdownDocument doc0 = engine.parse(baseSrc);
        expect(doc0.blocks.length, equals(sectionCount * 4 + 1));
        expect(doc0.footnotes.length, equals(3));

        // 1. Hinted single-paragraph edit in Section 20 (block index 81).
        const int editedIdx = 20 * 4 + 1;
        final _EditStep step1 = _replaceFirstEdit(
          baseSrc,
          'Body 20 prose paragraph.',
          'Body 20 updated prose paragraph.',
        );
        IncrementalParseResult runStep1() => parser.parseIncremental(
          step1.source,
          previousDocument: doc0,
          edit: step1.edit,
        );
        (IncrementalParseResult, int) runStep1Touches() =>
            countBlockContentHashCacheTouches(runStep1);
        final ((IncrementalParseResult r1, int cacheTouches1), int hashes1) =
            countBlockContentHashComputations(runStep1Touches);
        expect(fellBackToFullParse(r1), isTrue);
        expect(hashes1, equals(0));
        expect(cacheTouches1, equals(0));
        expect(r1.document.blocks.length, equals(doc0.blocks.length));

        for (int i = 0; i < doc0.blocks.length; i++) {
          final MarkdownBlockNode nextB = r1.document.blocks[i];
          expect(
            hasCachedBlockContentHash(nextB),
            isFalse,
            reason: 'step1 block[$i] unhashed',
          );
          if (i == editedIdx) {
            continue;
          }
          final MarkdownBlockNode prevB = doc0.blocks[i];
          expect(
            nextB.blockId,
            equals(prevB.blockId),
            reason: 'step1 outside block[$i] id carried',
          );
          if (i < editedIdx) {
            expect(
              identical(nextB.contentIdentity, prevB.contentIdentity),
              isTrue,
              reason: 'step1 prefix block[$i] contentIdentity carried',
            );
          }
          if (prevB is ListNode && nextB is ListNode) {
            for (int j = 0; j < prevB.items.length; j++) {
              expect(nextB.items[j].blockId, equals(prevB.items[j].blockId));
              expect(
                nextB.items[j].children.single.blockId,
                equals(prevB.items[j].children.single.blockId),
              );
            }
          }
        }
        for (int f = 0; f < doc0.footnotes.length; f++) {
          final FootnoteDefinitionNode prevFn = doc0.footnotes[f];
          final FootnoteDefinitionNode nextFn = r1.document.footnotes[f];
          expect(hasCachedBlockContentHash(nextFn), isFalse);
          expect(nextFn.blockId, equals(prevFn.blockId));
          expect(
            identical(nextFn.contentIdentity, prevFn.contentIdentity),
            isTrue,
          );
          for (int c = 0; c < prevFn.children.length; c++) {
            expect(
              nextFn.children[c].blockId,
              equals(prevFn.children[c].blockId),
            );
          }
        }

        // 2. Unhinted split of block 81 into two paragraphs: only window blocks hash.
        final String src2 = step1.source.replaceFirst(
          'Body 20 updated prose paragraph.',
          'First replacement paragraph.\n\nSecond replacement paragraph.',
        );
        IncrementalParseResult runStep2() =>
            parser.parseIncremental(src2, previousDocument: r1.document);
        final (IncrementalParseResult r2, int hashes2) =
            countBlockContentHashComputations(runStep2);
        expect(fellBackToFullParse(r2), isTrue);
        expect(hashes2, equals(3));
        expect(
          r2.document.blocks.length,
          equals(r1.document.blocks.length + 1),
        );
        expect(
          hasCachedBlockContentHash(r2.document.blocks[editedIdx]),
          isTrue,
        );
        expect(
          hasCachedBlockContentHash(r2.document.blocks[editedIdx + 1]),
          isTrue,
        );

        for (int i = 0; i < editedIdx; i++) {
          expect(hasCachedBlockContentHash(r2.document.blocks[i]), isFalse);
          expect(
            r2.document.blocks[i].blockId,
            equals(r1.document.blocks[i].blockId),
          );
        }
        for (int i = editedIdx + 2; i < r2.document.blocks.length; i++) {
          expect(hasCachedBlockContentHash(r2.document.blocks[i]), isFalse);
          expect(
            r2.document.blocks[i].blockId,
            equals(r1.document.blocks[i - 1].blockId),
          );
        }
        for (int f = 0; f < r2.document.footnotes.length; f++) {
          expect(hasCachedBlockContentHash(r2.document.footnotes[f]), isFalse);
          expect(
            r2.document.footnotes[f].blockId,
            equals(r1.document.footnotes[f].blockId),
          );
        }

        // 3. Edit inside [^fn2]'s second paragraph on r2: no block hashes, as [^fn2] pairs by
        // its label and its changed paragraph by its place, while all 161 prefix blocks preserve r2's blockId and contentIdentity (so only the
        // two Step-2 window blocks retain their prior cached hash from Step 2).
        final _EditStep step3 = _replaceFirstEdit(
          src2,
          'Second paragraph of note two.',
          'Updated second paragraph of note two.',
        );
        IncrementalParseResult runStep3() => parser.parseIncremental(
          step3.source,
          previousDocument: r2.document,
          edit: step3.edit,
        );
        final (IncrementalParseResult r3, int hashes3) =
            countBlockContentHashComputations(runStep3);
        expect(fellBackToFullParse(r3), isTrue);
        expect(hashes3, 0);
        for (int i = 0; i < r3.document.blocks.length - 1; i++) {
          final bool hashedInStep2Window = i == editedIdx || i == editedIdx + 1;
          expect(
            hasCachedBlockContentHash(r3.document.blocks[i]),
            equals(hashedInStep2Window),
            reason: 'step3 block[$i] cached hash state unchanged from r2',
          );
          expect(
            r3.document.blocks[i].blockId,
            equals(r2.document.blocks[i].blockId),
          );
          expect(
            identical(
              r3.document.blocks[i].contentIdentity,
              r2.document.blocks[i].contentIdentity,
            ),
            isTrue,
          );
        }
        expect(hasCachedBlockContentHash(r3.document.footnotes[0]), isFalse);
        expect(
          r3.document.footnotes[0].blockId,
          equals(doc0.footnotes[0].blockId),
        );
        expect(
          r3.document.footnotes[1].blockId,
          equals(doc0.footnotes[1].blockId),
        );
        expect(
          r3.document.footnotes[1].children[0].blockId,
          equals(doc0.footnotes[1].children[0].blockId),
        );
        expect(hasCachedBlockContentHash(r3.document.footnotes[2]), isFalse);
        expect(
          r3.document.footnotes[2].blockId,
          equals(doc0.footnotes[2].blockId),
        );

        // 4. Same footnote edit on a fresh unhashed document: all 160 prose blocks stay unhashed.
        final MarkdownDocument freshDoc0 = engine.parse(baseSrc);
        final _EditStep step4 = _replaceFirstEdit(
          baseSrc,
          'Second paragraph of note two.',
          'Updated second paragraph of note two.',
        );
        IncrementalParseResult runStep4() => parser.parseIncremental(
          step4.source,
          previousDocument: freshDoc0,
          edit: step4.edit,
        );
        final (IncrementalParseResult r4, int hashes4) =
            countBlockContentHashComputations(runStep4);
        expect(fellBackToFullParse(r4), isTrue);
        expect(hashes4, 0);
        for (int i = 0; i < r4.document.blocks.length - 1; i++) {
          expect(hasCachedBlockContentHash(r4.document.blocks[i]), isFalse);
          expect(
            r4.document.blocks[i].blockId,
            equals(freshDoc0.blocks[i].blockId),
          );
        }

        _assertFullDocumentParity(
          r1.document,
          engine.parse(step1.source),
          reason: 'fallback-window-carry-step1',
        );
        _assertFullDocumentParity(
          r2.document,
          engine.parse(src2),
          reason: 'fallback-window-carry-step2',
        );
        _assertFullDocumentParity(
          r3.document,
          engine.parse(step3.source),
          reason: 'fallback-window-carry-step3',
        );
        _assertFullDocumentParity(
          r4.document,
          engine.parse(step4.source),
          reason: 'fallback-window-carry-step4',
        );
      },
    );

    test(
      'routes link-reference and abbreviation expansion crossing maxOutputBytes to full parse while carrying outside-window IDs',
      () {
        // Mutation: omit hasDocumentHitBudget(prevDoc), nextExpandedBytes > budgets.maxOutputBytes, or oldWithinBudgets in FallbackIdCarryOver — letting parseIncremental expand [x] or abbreviations past maxOutputBytes or retain stale contentIdentity across budget transitions.
        final String url = 'https://example.com/${'a' * 2000}';
        final String s0 =
            '[x]: $url\n\n${List<String>.filled(2100, 'See [x].').join('\n\n')}\n';
        expect(s0.length, equals(23026));
        final MarkdownDocument d0 = engine.parse(s0);
        expect(d0.blocks.length, equals(2100));
        expect(
          (d0.blocks[2075] as ParagraphNode).children.whereType<LinkNode>(),
          isNotEmpty,
        );
        expect(
          (d0.blocks[2076] as ParagraphNode).children.single,
          isA<TextNode>(),
        );
        expect(
          (d0.blocks.last as ParagraphNode).children.single,
          isA<TextNode>(),
        );

        const String oldTail = 'See [x].\n';
        const String newTail = 'Updated [x].\n';
        final int tailStart = s0.length - oldTail.length;
        final String s1 = '${s0.substring(0, tailStart)}$newTail';
        final MarkdownTextEdit tailEdit = MarkdownTextEdit(
          startOffset: tailStart,
          oldEndOffset: s0.length,
          newEndOffset: s1.length,
        );

        expect(
          parser.plan(d0, s1, edit: tailEdit),
          equals(MarkdownReparsePlan.full),
        );
        expect(parser.plan(d0, s1), equals(MarkdownReparsePlan.full));

        final IncrementalParseResult r1 = parser.parseIncremental(
          s1,
          previousDocument: d0,
          edit: tailEdit,
        );
        expect(fellBackToFullParse(r1), isTrue);
        expect(
          (r1.document.blocks.last as ParagraphNode).children.single,
          isA<TextNode>(),
        );
        expect(r1.document.blocks[0].blockId, equals(d0.blocks[0].blockId));
        expect(
          r1.document.blocks[2098].blockId,
          equals(d0.blocks[2098].blockId),
        );
        final MarkdownDocument full1 = engine.parse(s1);
        _assertFullDocumentParity(
          r1.document,
          full1,
          reason: 'default-maxOutputBytes-tail-link-ref-hinted',
        );
        final IncrementalParseResult r1Unhinted = parser.parseIncremental(
          s1,
          previousDocument: d0,
        );
        _assertFullDocumentParity(
          r1Unhinted.document,
          full1,
          reason: 'default-maxOutputBytes-tail-link-ref-unhinted',
        );

        // Compact maxOutputBytes: 80 transitions (saturated edit, exit saturation, enter saturation, and abbreviation expansion).
        const MarkdownOptions budgetOpts = MarkdownOptions(
          budgets: MarkdownBudgets(maxOutputBytes: 80),
        );
        const MarkdownEngine budgetEngine = MarkdownEngine(
          defaultOptions: budgetOpts,
        );
        const IncrementalMarkdownParser budgetParser =
            IncrementalMarkdownParser(engine: budgetEngine);

        const String smallS0 =
            '[x]: https://example.com/01234567890123456789012345\n\nA [x]\n\nB [x]\n';
        expect(smallS0.length, equals(66));
        final MarkdownDocument smallD0 = budgetEngine.parse(smallS0);
        expect(
          (smallD0.blocks[0] as ParagraphNode).children.whereType<LinkNode>(),
          isNotEmpty,
        );
        expect(
          (smallD0.blocks[1] as ParagraphNode).children.single,
          isA<TextNode>(),
        );

        final _EditStep toC = _replaceFirstEdit(smallS0, 'B [x]', 'C [x]');
        expect(
          budgetParser.plan(smallD0, toC.source, edit: toC.edit),
          equals(MarkdownReparsePlan.full),
        );
        final IncrementalParseResult resC = budgetParser.parseIncremental(
          toC.source,
          previousDocument: smallD0,
          edit: toC.edit,
        );
        expect(fellBackToFullParse(resC), isTrue);
        expect(
          resC.document.blocks[0].blockId,
          equals(smallD0.blocks[0].blockId),
        );
        _assertFullDocumentParity(
          resC.document,
          budgetEngine.parse(toC.source),
          reason: 'maxOutputBytes-80-saturated-edit',
        );

        // Exiting saturation refreshes suffix contentIdentity while keeping suffix blockId.
        smallD0.blocks[1].contentHash;
        final _EditStep shrinkA = _replaceFirstEdit(
          smallS0,
          'A [x]',
          'A plain',
        );
        final IncrementalParseResult resShrink = budgetParser.parseIncremental(
          shrinkA.source,
          previousDocument: smallD0,
          edit: shrinkA.edit,
        );
        expect(fellBackToFullParse(resShrink), isTrue);
        expect(
          resShrink.document.blocks[1].blockId,
          equals(smallD0.blocks[1].blockId),
        );
        expect(
          identical(
            resShrink.document.blocks[1].contentIdentity,
            smallD0.blocks[1].contentIdentity,
          ),
          isFalse,
        );
        expect(
          blockContentEquals(resShrink.document.blocks[1], smallD0.blocks[1]),
          isFalse,
        );
        _assertFullDocumentParity(
          resShrink.document,
          budgetEngine.parse(shrinkA.source),
          reason: 'maxOutputBytes-80-exit-saturation',
        );

        // Entering saturation from an unsaturated document falls back and refreshes suffix contentIdentity.
        resShrink.document.blocks[1].contentHash;
        final _EditStep growA = _replaceFirstEdit(
          shrinkA.source,
          'A plain',
          'A [x]',
        );
        final IncrementalParseResult resGrow = budgetParser.parseIncremental(
          growA.source,
          previousDocument: resShrink.document,
          edit: growA.edit,
        );
        expect(fellBackToFullParse(resGrow), isTrue);
        expect(
          resGrow.document.blocks[1].blockId,
          equals(resShrink.document.blocks[1].blockId),
        );
        expect(
          identical(
            resGrow.document.blocks[1].contentIdentity,
            resShrink.document.blocks[1].contentIdentity,
          ),
          isFalse,
        );
        _assertFullDocumentParity(
          resGrow.document,
          budgetEngine.parse(growA.source),
          reason: 'maxOutputBytes-80-enter-saturation',
        );

        // Abbreviation expansion crossing maxOutputBytes: 80.
        const String abbrS0 =
            '*[SPEC]: HyperText Markup Language Specification Draft Version\n\nFirst SPEC.\n\nSecond SPEC.\n';
        final MarkdownDocument abbrD0 = budgetEngine.parse(abbrS0);
        final _EditStep abbrEdit = _replaceFirstEdit(
          abbrS0,
          'Second SPEC.',
          'Updated SPEC.',
        );
        final IncrementalParseResult abbrRes = budgetParser.parseIncremental(
          abbrEdit.source,
          previousDocument: abbrD0,
          edit: abbrEdit.edit,
        );
        expect(fellBackToFullParse(abbrRes), isTrue);
        expect(
          abbrRes.document.blocks[0].blockId,
          equals(abbrD0.blocks[0].blockId),
        );
        _assertFullDocumentParity(
          abbrRes.document,
          budgetEngine.parse(abbrEdit.source),
          reason: 'maxOutputBytes-80-abbreviation-expansion',
        );
      },
    );

    test(
      'refreshes carried heading contentIdentity, slug hash, and outline when a definition edit changes an outside-window heading plain text',
      () {
        // Mutation: set headingsStable = isPrefixOutside || windowNoHeadings in _resolveTopLevelBlocksWithCarry without invalidating _headingsStable when a carried heading's plain text changes across a link or footnote definition edit — poisoning contentIdentity, contentHash, and blockContentEquals and dropping # Intro's blockId on reconcile.
        final MarkdownDocument d0 = engine.parse('Seed A\n\nSeed B\n');

        // 1. Link-definition removal shifting a subsequent carried prefix heading's slug ('intro-1' -> 'intro').
        const String s1 =
            '# [Intro][foo]\n\n# Intro\n\n[foo]: https://example.com\n';
        final IncrementalParseResult r1 = parser.parseIncremental(
          s1,
          previousDocument: d0,
        );
        final HeadingNode r1H0 = r1.document.blocks[0] as HeadingNode;
        final HeadingNode r1H1 = r1.document.blocks[1] as HeadingNode;
        expect(r1H0.slug, equals('intro'));
        expect(r1H1.slug, equals('intro-1'));
        expect(r1H1.blockId, equals('inc1-1'));
        final int r1H1Hash = r1H1.contentHash;
        expect(hasCachedBlockContentHash(r1H1), isTrue);

        const String s2 = '# [Intro][foo]\n\n# Intro\n';
        final IncrementalParseResult r2 = parser.parseIncremental(
          s2,
          previousDocument: r1.document,
        );
        expect(fellBackToFullParse(r2), isTrue);
        final HeadingNode r2H0 = r2.document.blocks[0] as HeadingNode;
        final HeadingNode r2H1 = r2.document.blocks[1] as HeadingNode;
        expect(r2H0.text, equals('[Intro][foo]'));
        expect(r2H0.slug, equals('introfoo'));
        expect(r2H1.text, equals('Intro'));
        expect(r2H1.slug, equals('intro'));
        expect(r2H1.blockId, equals('inc1-1'));
        expect(identical(r2H1.contentIdentity, r1H1.contentIdentity), isFalse);
        expect(blockContentEquals(r2H1, r1H1), isFalse);
        final MarkdownDocument full2 = engine.parse(s2);
        expect(r2H1.contentHash, equals(full2.blocks[1].contentHash));
        expect(r2H1.contentHash, isNot(equals(r1H1Hash)));
        _assertFullDocumentParity(
          r2.document,
          full2,
          reason: 'heading-slug-shift-after-link-def-removal',
        );

        const String s3 = 'Lead\n\n# Intro\n\nTail\n';
        final IncrementalParseResult r3 = parser.parseIncremental(
          s3,
          previousDocument: r2.document,
        );
        expect(
          (r3.document.blocks[1] as HeadingNode).blockId,
          equals('inc1-1'),
        );
        _assertFullDocumentParity(
          r3.document,
          engine.parse(s3),
          reason: 'reconcile-preserves-inc1-1-after-heading-slug-shift',
        );

        // 2. Footnote-definition removal shifting a carried heading's plain text ('Intro[1]' -> 'Intro[^fn]') and deduplicated slug ('intro1-1' -> 'intro1').
        const String fnS1 = '# Intro[^fn]\n\n# Intro1\n\n[^fn]: Footnote.\n';
        final IncrementalParseResult fn1 = parser.parseIncremental(
          fnS1,
          previousDocument: d0,
        );
        final HeadingNode fn1H0 = fn1.document.blocks[0] as HeadingNode;
        final HeadingNode fn1H1 = fn1.document.blocks[1] as HeadingNode;
        expect(fn1H0.text, equals('Intro[1]'));
        expect(fn1H0.slug, equals('intro1'));
        expect(fn1H1.slug, equals('intro1-1'));
        final String fn1H1Id = fn1H1.blockId;
        final int fn1H1Hash = fn1H1.contentHash;

        const String fnS2 = '# Intro[^fn]\n\n# Intro1\n';
        final IncrementalParseResult fn2 = parser.parseIncremental(
          fnS2,
          previousDocument: fn1.document,
        );
        final HeadingNode fn2H0 = fn2.document.blocks[0] as HeadingNode;
        final HeadingNode fn2H1 = fn2.document.blocks[1] as HeadingNode;
        expect(fn2H0.text, equals('Intro[^fn]'));
        expect(fn2H0.slug, equals('introfn'));
        expect(fn2H1.slug, equals('intro1'));
        expect(fn2H1.blockId, equals(fn1H1Id));
        expect(
          identical(fn2H1.contentIdentity, fn1H1.contentIdentity),
          isFalse,
        );
        expect(fn2H1.contentHash, isNot(equals(fn1H1Hash)));
        _assertFullDocumentParity(
          fn2.document,
          engine.parse(fnS2),
          reason: 'heading-slug-shift-after-footnote-def-removal',
        );

        const String fnS3 = 'Lead\n\n# Intro1\n\nTail\n';
        final IncrementalParseResult fn3 = parser.parseIncremental(
          fnS3,
          previousDocument: fn2.document,
        );
        expect(
          (fn3.document.blocks[1] as HeadingNode).blockId,
          equals(fn1H1Id),
        );
        _assertFullDocumentParity(
          fn3.document,
          engine.parse(fnS3),
          reason: 'reconcile-preserves-heading-id-after-footnote-def-removal',
        );

        // 3. Abbreviation-definition removal refreshes carried heading contentIdentity while keeping outline and slugs at full-parse parity.
        const String abbrS1 =
            '# HTML\n\n# HTML\n\n*[HTML]: HyperText Markup Language\n';
        final IncrementalParseResult a1 = parser.parseIncremental(
          abbrS1,
          previousDocument: d0,
        );
        final HeadingNode a1H0 = a1.document.blocks[0] as HeadingNode;
        final HeadingNode a1H1 = a1.document.blocks[1] as HeadingNode;
        expect(a1H0.children.single, isA<AbbrInlineNode>());
        expect(a1H0.slug, equals('html'));
        expect(a1H1.slug, equals('html-1'));
        a1H0.contentHash;
        a1H1.contentHash;

        const String abbrS2 = '# HTML\n\n# HTML\n';
        final IncrementalParseResult a2 = parser.parseIncremental(
          abbrS2,
          previousDocument: a1.document,
        );
        expect(fellBackToFullParse(a2), isTrue);
        final HeadingNode a2H0 = a2.document.blocks[0] as HeadingNode;
        final HeadingNode a2H1 = a2.document.blocks[1] as HeadingNode;
        expect(a2H0.children.single, isA<TextNode>());
        expect(a2H0.blockId, equals(a1H0.blockId));
        expect(a2H1.blockId, equals(a1H1.blockId));
        expect(identical(a2H0.contentIdentity, a1H0.contentIdentity), isFalse);
        expect(identical(a2H1.contentIdentity, a1H1.contentIdentity), isFalse);
        _assertFullDocumentParity(
          a2.document,
          engine.parse(abbrS2),
          reason: 'heading-refresh-after-abbr-def-removal',
        );

        // 4. Nested sibling headings inside the same carried container propagate _headingsStable invalidation.
        const String quoteS1 =
            '> # [Intro][foo]\n>\n> # Intro\n\n[foo]: https://example.com\n';
        final IncrementalParseResult q1 = parser.parseIncremental(
          quoteS1,
          previousDocument: d0,
        );
        final BlockQuoteNode quote1 =
            q1.document.blocks.single as BlockQuoteNode;
        final HeadingNode q1H1 = quote1.children[1] as HeadingNode;
        expect(q1H1.slug, equals('intro-1'));
        q1H1.contentHash;

        const String quoteS2 = '> # [Intro][foo]\n>\n> # Intro\n';
        final IncrementalParseResult q2 = parser.parseIncremental(
          quoteS2,
          previousDocument: q1.document,
        );
        final BlockQuoteNode quote2 =
            q2.document.blocks.single as BlockQuoteNode;
        final HeadingNode q2H1 = quote2.children[1] as HeadingNode;
        expect(q2H1.slug, equals('intro'));
        expect(q2H1.blockId, equals(q1H1.blockId));
        expect(identical(q2H1.contentIdentity, q1H1.contentIdentity), isFalse);
        expect(
          identical(quote2.contentIdentity, quote1.contentIdentity),
          isFalse,
        );
        _assertFullDocumentParity(
          q2.document,
          engine.parse(quoteS2),
          reason: 'nested-container-heading-slug-shift',
        );
      },
    );

    test(
      'resolves carried outside-window figures in source order for footnotes, heading slugs, and maxOutputBytes',
      () {
        // Mutations: resolve RawFigureBlock.captionRaw before every child of a
        // carried outside-window figure (the caption-last figure's caption
        // takes footnote 1, its heading becomes Intro[2] with the slug
        // intro2, and the budget expands the caption's reference link before
        // the body's), or resolve every child before the caption (the
        // caption-first figure's heading takes footnote 1 and the slug
        // intro1, and the budget expands the body's link first).
        const String appendedFn = '[^b]: Beta.\n';
        const String lastS0 =
            '<figure>\n\n# Intro[^a]\n\n<figcaption>Cap[^b]</figcaption>\n\n</figure>\n\n# Intro1\n\n[^a]: Alpha.\n';
        final MarkdownDocument lastD0 = engine.parse(lastS0);
        final FigureBlockNode lastFig0 = lastD0.blocks[0] as FigureBlockNode;
        final HeadingNode lastFig0H = lastFig0.children.single as HeadingNode;
        final HeadingNode lastD0H1 = lastD0.blocks[1] as HeadingNode;
        expect(lastFig0.captionPosition, equals(1));
        expect(lastFig0.caption, equals('Cap[^b]'));
        expect(lastFig0H.text, equals('Intro[1]'));
        expect(lastFig0H.slug, equals('intro1'));
        expect(lastD0H1.slug, equals('intro1-1'));
        lastFig0.contentHash;
        lastFig0H.contentHash;
        lastD0H1.contentHash;

        const String lastS1 = '$lastS0$appendedFn';
        final IncrementalParseResult lastR1 = parser.parseIncremental(
          lastS1,
          previousDocument: lastD0,
          edit: const MarkdownTextEdit(
            startOffset: lastS0.length,
            oldEndOffset: lastS0.length,
            newEndOffset: lastS1.length,
          ),
        );
        expect(fellBackToFullParse(lastR1), isTrue);
        final FigureBlockNode lastFig1 =
            lastR1.document.blocks[0] as FigureBlockNode;
        final HeadingNode lastFig1H = lastFig1.children.single as HeadingNode;
        final HeadingNode lastR1H1 = lastR1.document.blocks[1] as HeadingNode;
        expect(lastFig1.blockId, equals(lastFig0.blockId));
        expect(lastFig1H.blockId, equals(lastFig0H.blockId));
        expect(lastR1H1.blockId, equals(lastD0H1.blockId));
        expect(lastFig1H.text, equals('Intro[1]'));
        expect(lastFig1H.slug, equals('intro1'));
        expect(lastFig1.caption, equals('Cap[2]'));
        expect(lastR1H1.text, equals('Intro1'));
        expect(lastR1H1.slug, equals('intro1-1'));
        expect(
          identical(lastFig1.contentIdentity, lastFig0.contentIdentity),
          isFalse,
        );
        final MarkdownDocument lastFull1 = engine.parse(lastS1);
        _assertFullDocumentParity(
          lastR1.document,
          lastFull1,
          reason: 'figure-caption-last-source-order-footnote-hinted',
        );
        _assertFullDocumentParity(
          parser.parseIncremental(lastS1, previousDocument: lastD0).document,
          lastFull1,
          reason: 'figure-caption-last-source-order-footnote-unhinted',
        );

        const String firstS0 =
            '<figure>\n\n<figcaption>Cap[^b]</figcaption>\n\n# Intro[^a]\n\n</figure>\n\n# Intro2\n\n[^a]: Alpha.\n';
        final MarkdownDocument firstD0 = engine.parse(firstS0);
        final FigureBlockNode firstFig0 = firstD0.blocks[0] as FigureBlockNode;
        final HeadingNode firstFig0H = firstFig0.children.single as HeadingNode;
        final HeadingNode firstD0H1 = firstD0.blocks[1] as HeadingNode;
        expect(firstFig0.captionPosition, equals(0));
        expect(firstFig0H.text, equals('Intro[1]'));
        expect(firstFig0H.slug, equals('intro1'));
        expect(firstD0H1.slug, equals('intro2'));
        firstFig0.contentHash;
        firstFig0H.contentHash;
        firstD0H1.contentHash;

        const String firstS1 = '$firstS0$appendedFn';
        final IncrementalParseResult firstR1 = parser.parseIncremental(
          firstS1,
          previousDocument: firstD0,
          edit: const MarkdownTextEdit(
            startOffset: firstS0.length,
            oldEndOffset: firstS0.length,
            newEndOffset: firstS1.length,
          ),
        );
        expect(fellBackToFullParse(firstR1), isTrue);
        final FigureBlockNode firstFig1 =
            firstR1.document.blocks[0] as FigureBlockNode;
        final HeadingNode firstFig1H = firstFig1.children.single as HeadingNode;
        final HeadingNode firstR1H1 = firstR1.document.blocks[1] as HeadingNode;
        expect(firstFig1.blockId, equals(firstFig0.blockId));
        expect(firstFig1H.blockId, equals(firstFig0H.blockId));
        expect(firstR1H1.blockId, equals(firstD0H1.blockId));
        expect(firstFig1.caption, equals('Cap[1]'));
        expect(firstFig1H.text, equals('Intro[2]'));
        expect(firstFig1H.slug, equals('intro2'));
        expect(firstR1H1.text, equals('Intro2'));
        expect(firstR1H1.slug, equals('intro2-1'));
        expect(
          identical(firstFig1.contentIdentity, firstFig0.contentIdentity),
          isFalse,
        );
        expect(
          identical(firstFig1H.contentIdentity, firstFig0H.contentIdentity),
          isFalse,
        );
        expect(
          identical(firstR1H1.contentIdentity, firstD0H1.contentIdentity),
          isFalse,
        );
        expect(blockContentEquals(firstR1H1, firstD0H1), isFalse);
        final MarkdownDocument firstFull1 = engine.parse(firstS1);
        _assertFullDocumentParity(
          firstR1.document,
          firstFull1,
          reason: 'figure-caption-first-source-order-footnote-hinted',
        );
        _assertFullDocumentParity(
          parser.parseIncremental(firstS1, previousDocument: firstD0).document,
          firstFull1,
          reason: 'figure-caption-first-source-order-footnote-unhinted',
        );

        // One part of a carried figure changes while the others keep their
        // text. Mutations that must turn this red:
        // - the figure keeps its content identity from the caption and the
        //   run after it alone (`beforeKept` left out of `keepId`): the
        //   caption-last figure's body gains its number, yet the figure keeps
        //   prev's contentIdentity and its stale contentHash;
        // - the same with the run after the caption left out (`afterKept`
        //   left out of `keepId`): the caption-first figure's body changes
        //   under a kept identity;
        // - each run of children is paired with prev's children from index 0
        //   (`prevChildren` in place of `prevChildren.sublist(start, end)`):
        //   the caption-between figure's `Two` takes `One`'s blockId, so two
        //   children share one id.
        for (final ({
              String name,
              String s0,
              String append,
              List<String> body,
              String caption,
            })
            part
            in const <
              ({
                String name,
                String s0,
                String append,
                List<String> body,
                String caption,
              })
            >[
              (
                name: 'caption-last-body-only',
                s0: '<figure>\n\nBody[^a]\n\n<figcaption>Cap</figcaption>\n\n</figure>\n\nTail\n',
                append: '\n[^a]: A.\n',
                body: <String>['Body[1]'],
                caption: 'Cap',
              ),
              (
                name: 'caption-first-after-only',
                s0: '<figure>\n\n<figcaption>Cap</figcaption>\n\nBody[^a]\n\n</figure>\n\nTail\n',
                append: '\n[^a]: A.\n',
                body: <String>['Body[1]'],
                caption: 'Cap',
              ),
              (
                name: 'caption-between',
                s0: '<figure>\n\nOne[^a]\n\n<figcaption>Cap[^b]</figcaption>\n\nTwo[^c]\n\n</figure>\n\nTail\n\n[^a]: A.\n\n[^c]: C.\n',
                append: '\n[^b]: B.\n',
                body: <String>['One[1]', 'Two[3]'],
                caption: 'Cap[2]',
              ),
            ]) {
          final MarkdownDocument partD0 = engine.parse(part.s0);
          final FigureBlockNode partFig0 = partD0.blocks[0] as FigureBlockNode;
          partFig0.contentHash;
          for (final MarkdownBlockNode child in partFig0.children) {
            child.contentHash;
          }
          final String partS1 = '${part.s0}${part.append}';
          final FigureBlockNode partFull1 =
              engine.parse(partS1).blocks[0] as FigureBlockNode;
          for (final ({String label, MarkdownDocument doc}) run
              in <({String label, MarkdownDocument doc})>[
                (
                  label: 'hinted',
                  doc: parser
                      .parseIncremental(
                        partS1,
                        previousDocument: partD0,
                        edit: MarkdownTextEdit(
                          startOffset: part.s0.length,
                          oldEndOffset: part.s0.length,
                          newEndOffset: partS1.length,
                        ),
                      )
                      .document,
                ),
                (
                  label: 'unhinted',
                  doc: parser
                      .parseIncremental(partS1, previousDocument: partD0)
                      .document,
                ),
              ]) {
            final String reason = 'figure-${part.name}-${run.label}';
            final FigureBlockNode partFig1 =
                run.doc.blocks[0] as FigureBlockNode;
            expect(partFig1.blockId, partFig0.blockId, reason: reason);
            expect(
              partFig1.children.map((MarkdownBlockNode c) => c.toPlainText()),
              part.body,
              reason: reason,
            );
            expect(partFig1.caption, part.caption, reason: reason);
            expect(
              partFig1.children.map((MarkdownBlockNode c) => c.blockId),
              partFig0.children.map((MarkdownBlockNode c) => c.blockId),
              reason: '$reason: each child keeps the blockId at its own index',
            );
            expect(
              partFig1.children.map((MarkdownBlockNode c) => c.blockId).toSet(),
              hasLength(partFig1.children.length),
              reason: '$reason: the children keep distinct blockIds',
            );
            expect(
              identical(partFig1.contentIdentity, partFig0.contentIdentity),
              isFalse,
              reason: '$reason: a changed part drops the figure identity',
            );
            expect(
              partFig1.contentHash,
              partFull1.contentHash,
              reason: '$reason: contentHash',
            );
            _assertFullDocumentParity(
              run.doc,
              engine.parse(partS1),
              reason: reason,
            );
          }
        }

        // Under maxOutputBytes: 80, a carried outside-window <figure>
        // expands its parts' reference links in source order.
        const MarkdownOptions budgetOpts = MarkdownOptions(
          budgets: MarkdownBudgets(maxOutputBytes: 80),
        );
        const MarkdownEngine budgetEngine = MarkdownEngine(
          defaultOptions: budgetOpts,
        );
        const IncrementalMarkdownParser budgetParser =
            IncrementalMarkdownParser(engine: budgetEngine);
        const String linkDef =
            '[x]: https://example.com/01234567890123456789012345\n\n';
        for (final ({String name, String figure, bool captionLinked}) budgetCase
            in const <({String name, String figure, bool captionLinked})>[
              (
                name: 'caption-last',
                figure:
                    '<figure>\n\nBody [x]\n\n<figcaption>Cap [x]</figcaption>\n\n</figure>\n',
                captionLinked: false,
              ),
              (
                name: 'caption-first',
                figure:
                    '<figure>\n\n<figcaption>Cap [x]</figcaption>\n\nBody [x]\n\n</figure>\n',
                captionLinked: true,
              ),
            ]) {
          final String budgetS0 = '$linkDef${budgetCase.figure}\nTail [x]\n';
          final MarkdownDocument budgetD0 = budgetEngine.parse(budgetS0);
          final FigureBlockNode prevBudgetFig =
              budgetD0.blocks[0] as FigureBlockNode;
          void expectExpansion(FigureBlockNode fig, String label) {
            expect(
              fig.captionInlines.whereType<LinkNode>(),
              budgetCase.captionLinked ? isNotEmpty : isEmpty,
              reason: '${budgetCase.name} $label caption',
            );
            expect(
              (fig.children.single as ParagraphNode).children
                  .whereType<LinkNode>(),
              budgetCase.captionLinked ? isEmpty : isNotEmpty,
              reason: '${budgetCase.name} $label body',
            );
          }

          expectExpansion(prevBudgetFig, 'before the edit');
          final _EditStep tailEdit = _replaceFirstEdit(
            budgetS0,
            'Tail [x]',
            'Updated [x]',
          );
          final IncrementalParseResult budgetRes = budgetParser
              .parseIncremental(
                tailEdit.source,
                previousDocument: budgetD0,
                edit: tailEdit.edit,
              );
          expect(fellBackToFullParse(budgetRes), isTrue);
          final FigureBlockNode nextBudgetFig =
              budgetRes.document.blocks[0] as FigureBlockNode;
          expect(nextBudgetFig.blockId, equals(prevBudgetFig.blockId));
          expectExpansion(nextBudgetFig, 'after the edit');
          final MarkdownDocument fullBudget = budgetEngine.parse(
            tailEdit.source,
          );
          _assertFullDocumentParity(
            budgetRes.document,
            fullBudget,
            reason:
                'figure-${budgetCase.name}-source-order-maxOutputBytes-hinted',
          );
          _assertFullDocumentParity(
            budgetParser
                .parseIncremental(tailEdit.source, previousDocument: budgetD0)
                .document,
            fullBudget,
            reason:
                'figure-${budgetCase.name}-source-order-maxOutputBytes-unhinted',
          );
        }
      },
    );

    test(
      'drops the content identity of an uncited footnote whose citation of a definition only it cites stops resolving',
      () {
        // Mutation: compare footnote keys against previous.footnotes alone,
        // which leaves out a definition cited only from an uncited footnote's
        // body, so deleting that definition looks like an unchanged key set
        // and the uncited footnote keeps its stale contentIdentity.
        const String s0 =
            'Lead[^a].\n\n[^a]: A.\n[^b]: B. [^1]\n\n[^1]: Footnote note.\n';
        final MarkdownDocument d0 = engine.parse(s0);
        expect(d0.footnotes.map((FootnoteDefinitionNode f) => f.label), [
          'a',
          'b',
        ]);
        final FootnoteDefinitionNode prevB = d0.footnotes[1];
        expect(
          (prevB.children.single as ParagraphNode).children.last,
          isA<FootnoteRefNode>(),
        );
        final int prevHash = prevB.contentHash;

        final _EditStep deleteLabel = _replaceFirstEdit(
          s0,
          '[^1]: Footnote',
          ': Footnote',
        );
        final MarkdownDocument full1 = engine.parse(deleteLabel.source);
        for (final (String mode, MarkdownTextEdit? edit) in [
          ('hinted', deleteLabel.edit),
          ('unhinted', null),
        ]) {
          final IncrementalParseResult r1 = parser.parseIncremental(
            deleteLabel.source,
            previousDocument: d0,
            edit: edit,
          );
          expect(fellBackToFullParse(r1), isTrue, reason: mode);
          final FootnoteDefinitionNode nextB = r1.document.footnotes[1];
          expect(nextB.label, equals('b'), reason: mode);
          expect(nextB.blockId, equals(prevB.blockId), reason: mode);
          expect(
            (nextB.children.single as ParagraphNode).children.single,
            isA<TextNode>(),
            reason: mode,
          );
          expect(
            identical(nextB.contentIdentity, prevB.contentIdentity),
            isFalse,
            reason: mode,
          );
          expect(nextB.contentHash, isNot(equals(prevHash)), reason: mode);
          expect(
            nextB.contentHash,
            equals(full1.footnotes[1].contentHash),
            reason: mode,
          );
          _assertFullDocumentParity(
            r1.document,
            full1,
            reason: 'uncited-footnote-sole-citation-$mode',
          );
        }
      },
    );

    test(
      'routes edits reaching and leaving maxBlocks via O(1) totalBlockCount and definition-list sub-parse budget flag',
      () {
        // Mutation: omit documentTotalBlockCount / nextBlockCount >= budgets.maxBlocks (counting only top-level prefix/suffix blocks) or drop sub.budgetExceeded in _extractDefinitionLists — emitting blocks past maxBlocks or reusing a truncated DefinitionListNode after deleting earlier blocks.
        final String reachS0 =
            '${List<String>.filled(24998, '* a').join('\n')}\n\nIntro\n\nTail\n';
        expect(reachS0.length, equals(100005));
        final MarkdownDocument reachD0 = engine.parse(reachS0);
        expect(hasDocumentHitBudget(reachD0), isFalse);
        expect(documentTotalBlockCount(reachD0), equals(49999));
        expect(reachD0.blocks.length, equals(3));

        const String oldTail = 'Tail\n';
        const String newTail = 'Tail 1\n\nTail 2\n\n# Extra\n';
        final int reachStart = reachS0.length - oldTail.length;
        final String reachS1 = '${reachS0.substring(0, reachStart)}$newTail';
        final MarkdownTextEdit reachEdit = MarkdownTextEdit(
          startOffset: reachStart,
          oldEndOffset: reachS0.length,
          newEndOffset: reachS1.length,
        );

        expect(
          parser.plan(reachD0, reachS1, edit: reachEdit),
          equals(MarkdownReparsePlan.full),
        );
        expect(parser.plan(reachD0, reachS1), equals(MarkdownReparsePlan.full));

        IncrementalParseResult runReach() => parser.parseIncremental(
          reachS1,
          previousDocument: reachD0,
          edit: reachEdit,
        );
        final (IncrementalParseResult reachRes, int reachHashes) =
            countBlockContentHashComputations(runReach);
        expect(fellBackToFullParse(reachRes), isTrue);
        expect(reachHashes, lessThanOrEqualTo(3));
        expect(hasDocumentHitBudget(reachRes.document), isTrue);
        expect(reachRes.document.blocks.length, equals(4));
        expect(reachRes.document.outline, isEmpty);
        expect(
          reachRes.document.blocks[0].blockId,
          equals(reachD0.blocks[0].blockId),
        );
        expect(
          reachRes.document.blocks[1].blockId,
          equals(reachD0.blocks[1].blockId),
        );
        final MarkdownDocument fullReach = engine.parse(reachS1);
        _assertFullDocumentParity(
          reachRes.document,
          fullReach,
          reason: 'reach-default-maxBlocks-hinted',
        );
        _assertFullDocumentParity(
          parser.parseIncremental(reachS1, previousDocument: reachD0).document,
          fullReach,
          reason: 'reach-default-maxBlocks-unhinted',
        );

        // Leaving maxBlocks from reachRes.document restores # Extra to blocks and outline.
        final String reachS2 = '${reachS0.substring(0, reachStart)}# Extra\n';
        final MarkdownTextEdit shrinkTailEdit = MarkdownTextEdit(
          startOffset: reachStart,
          oldEndOffset: reachS1.length,
          newEndOffset: reachS2.length,
        );
        final IncrementalParseResult exitReachRes = parser.parseIncremental(
          reachS2,
          previousDocument: reachRes.document,
          edit: shrinkTailEdit,
        );
        expect(fellBackToFullParse(exitReachRes), isTrue);
        expect(hasDocumentHitBudget(exitReachRes.document), isFalse);
        expect(exitReachRes.document.outline.single.slug, equals('extra'));
        _assertFullDocumentParity(
          exitReachRes.document,
          engine.parse(reachS2),
          reason: 'exit-default-maxBlocks-after-tail-shrink',
        );

        // 2. Leaving maxBlocks when _extractDefinitionLists sub-parse hit maxBlocks.
        // The indented code block the list takes returns its slot, so the
        // body's sub-parse keeps `Def` and `Sub 1` in the two slots left.
        final String leaveS0 =
            '${List<String>.filled(24997, '* a').join('\n')}\n\nIntro\n\nLead 1\n\nLead 2\n\nTerm\n: Def\n\n    Sub 1\n\n    Sub 2\n\n    Sub 3\n';
        final MarkdownDocument leaveD0 = engine.parse(leaveS0);
        expect(hasDocumentHitBudget(leaveD0), isTrue);
        final DefinitionListNode prevDefList =
            leaveD0.blocks.last as DefinitionListNode;
        expect(prevDefList.groups.single.definitions.single.length, equals(2));

        final _EditStep leaveEdit = _replaceFirstEdit(
          leaveS0,
          'Lead 1\n\nLead 2\n\n',
          '',
        );
        expect(
          parser.plan(leaveD0, leaveEdit.source, edit: leaveEdit.edit),
          equals(MarkdownReparsePlan.full),
        );
        expect(
          parser.plan(leaveD0, leaveEdit.source),
          equals(MarkdownReparsePlan.full),
        );
        final IncrementalParseResult leaveRes = parser.parseIncremental(
          leaveEdit.source,
          previousDocument: leaveD0,
          edit: leaveEdit.edit,
        );
        expect(fellBackToFullParse(leaveRes), isTrue);
        expect(hasDocumentHitBudget(leaveRes.document), isFalse);
        final DefinitionListNode nextDefList =
            leaveRes.document.blocks.last as DefinitionListNode;
        expect(nextDefList.groups.single.definitions.single.length, equals(4));
        expect(
          leaveRes.document.blocks[0].blockId,
          equals(leaveD0.blocks[0].blockId),
        );
        final MarkdownDocument fullLeave = engine.parse(leaveEdit.source);
        _assertFullDocumentParity(
          leaveRes.document,
          fullLeave,
          reason: 'leave-default-maxBlocks-deflist-subparse-hinted',
        );
        _assertFullDocumentParity(
          parser
              .parseIncremental(leaveEdit.source, previousDocument: leaveD0)
              .document,
          fullLeave,
          reason: 'leave-default-maxBlocks-deflist-subparse-unhinted',
        );

        // Sub-parse hitting maxBlocks on a 2-block list starter while totalBlockCount (49999) stays strictly below maxBlocks (50000).
        final String subListS0 =
            '${List<String>.filled(24997, '* a').join('\n')}\n\nIntro\n\nLead 1\n\nLead 2\n\nTerm\n: Def\n\n    * s1\n';
        final MarkdownDocument subListD0 = engine.parse(subListS0);
        expect(documentTotalBlockCount(subListD0), equals(49999));
        expect(hasDocumentHitBudget(subListD0), isTrue);
        final _EditStep subListEdit = _replaceFirstEdit(
          subListS0,
          'Intro\n\nLead 1\n\n',
          '',
        );
        final IncrementalParseResult subListRes = parser.parseIncremental(
          subListEdit.source,
          previousDocument: subListD0,
          edit: subListEdit.edit,
        );
        expect(fellBackToFullParse(subListRes), isTrue);
        expect(hasDocumentHitBudget(subListRes.document), isFalse);
        _assertFullDocumentParity(
          subListRes.document,
          engine.parse(subListEdit.source),
          reason: 'leave-default-maxBlocks-deflist-sublist-under-bound',
        );

        // A definition whose lazy continuation and indented sub-blocks bring
        // the document to exactly maxBlocks: the stored bound reaches the
        // budget, so deleting earlier blocks takes the full parse.
        final String lazyS0 =
            '${List<String>.filled(24996, '* a').join('\n')}\n\nIntro\n\nLead 1\n\nLead 2\n\nLead 3\n\nTerm\n: Def\n    Sub 1\n\n    Sub 2\n\n    Sub 3\n';
        final MarkdownDocument lazyD0 = engine.parse(lazyS0);
        expect(
          documentTotalBlockCount(lazyD0),
          greaterThanOrEqualTo(MarkdownBudgets.defaultMaxBlocks),
        );
        final _EditStep lazyEdit = _replaceFirstEdit(
          lazyS0,
          'Lead 1\n\nLead 2\n\n',
          '',
        );
        expect(
          parser.plan(lazyD0, lazyEdit.source, edit: lazyEdit.edit),
          equals(MarkdownReparsePlan.full),
        );
        final IncrementalParseResult lazyRes = parser.parseIncremental(
          lazyEdit.source,
          previousDocument: lazyD0,
          edit: lazyEdit.edit,
        );
        expect(fellBackToFullParse(lazyRes), isTrue);
        final MarkdownDocument fullLazy = engine.parse(lazyEdit.source);
        _assertFullDocumentParity(
          lazyRes.document,
          fullLazy,
          reason: 'leave-default-maxBlocks-deflist-lazy-hinted',
        );
        _assertFullDocumentParity(
          parser
              .parseIncremental(lazyEdit.source, previousDocument: lazyD0)
              .document,
          fullLazy,
          reason: 'leave-default-maxBlocks-deflist-lazy-unhinted',
        );
      },
    );
  });

  group('Incremental metadata maintenance and block ID reconciliation', () {
    test(
      'maintains outline, slugs, container heading identity, and remoteImageAddresses while keeping unresolved metadata deferred',
      () {
        // Mutation: eagerly call collectOutlineFromBlocks when !prevHadOutline && !headingsChanged, or drop container children caching.
        const String v1 = '''# Overview

Paragraph with ![a](https://example.com/a.png).

> ## Nested Heading
>
> Quoted text.

## Overview

Tail with <picture><source media="(prefers-color-scheme: dark)" srcset="https://example.com/dark.png"><img src="https://example.com/light.png" alt="pic"></picture>.
''';
        for (final bool preResolve in const <bool>[false, true]) {
          final MarkdownDocument doc1 = engine.parse(v1);
          if (preResolve) {
            expect(doc1.outline.length, equals(3));
            expect(doc1.remoteImageAddresses.length, equals(3));
          } else {
            expect(hasResolvedDocumentOutline(doc1), isFalse);
            expect(hasResolvedDocumentRemoteImages(doc1), isFalse);
          }

          // Step 0: non-heading edit (`!headingsChanged`) must keep outline deferred when `!preResolve`!
          final _EditStep step0 = _replaceFirstEdit(
            v1,
            'Tail with <picture>',
            'Tail updated with <picture>',
          );
          final IncrementalParseResult res0 = parser.parseIncremental(
            step0.source,
            previousDocument: doc1,
            edit: step0.edit,
          );
          expect(hasResolvedDocumentOutline(res0.document), equals(preResolve));
          expect(
            hasResolvedDocumentRemoteImages(res0.document),
            equals(preResolve),
          );

          // Step 1: heading edit (`headingsChanged`) must also keep outline deferred when `!preResolve`,
          // while recomputing deduplicated slugs (`overview-2`) and keeping `> ## Nested Heading` contentIdentity!
          final _EditStep step1 = _replaceFirstEdit(
            step0.source,
            '# Overview',
            '# Overview\n\nNew lead ![b](https://example.com/b.png).\n\n# Overview',
          );
          final IncrementalParseResult res1 = parser.parseIncremental(
            step1.source,
            previousDocument: res0.document,
            edit: step1.edit,
          );
          expect(hasResolvedDocumentOutline(res1.document), equals(preResolve));
          expect(
            hasResolvedDocumentRemoteImages(res1.document),
            equals(preResolve),
          );

          final BlockQuoteNode prevQuote =
              res0.document.blocks[2] as BlockQuoteNode;
          final BlockQuoteNode nextQuote =
              res1.document.blocks[4] as BlockQuoteNode;
          expect(nextQuote.blockId, equals(prevQuote.blockId));
          expect(
            identical(nextQuote.contentIdentity, prevQuote.contentIdentity),
            isTrue,
          );

          _assertFullDocumentParity(
            res1.document,
            engine.parse(step1.source),
            reason: 'metadata-step1-preResolve=$preResolve',
          );
        }
      },
    );

    test(
      'preserves ListNode, ListItemNode, and fallback block IDs through reconcileBlockIds',
      () {
        // Mutation: omit reconcileBlockIds on dirty-slice ListNodes or on _fullReparse fallbacks inside parseIncremental.
        const String v1 = '''# Roadmap

- [x] Milestone 1
- [ ] Milestone 2
- [ ] Milestone 3
- [ ] Milestone 4

Middle paragraph.

```rust
fn run() {}
```
''';
        final MarkdownDocument doc1 = engine.parse(v1);
        final ListNode list1 = doc1.blocks[1] as ListNode;
        final String headingId = doc1.blocks[0].blockId;
        final Object headingIdentity = doc1.blocks[0].contentIdentity;
        final String codeId = doc1.blocks[3].blockId;
        final Object codeIdentity = doc1.blocks[3].contentIdentity;

        // 1. Edit Milestone 2 inside the 4-item ListNode -> ListNode.blockId and
        // unchanged ListItemNode IDs + contentIdentities stay stable!
        final _EditStep listEdit = _replaceFirstEdit(
          v1,
          '- [ ] Milestone 2',
          '- [x] Milestone 2 done',
        );
        final IncrementalParseResult listRes = parser.parseIncremental(
          listEdit.source,
          previousDocument: doc1,
          edit: listEdit.edit,
        );
        expect(fellBackToFullParse(listRes), isFalse);
        final ListNode list2 = listRes.document.blocks[1] as ListNode;
        expect(list2.blockId, equals(list1.blockId));
        expect(list2.items[0].blockId, equals(list1.items[0].blockId));
        expect(
          identical(
            list2.items[0].contentIdentity,
            list1.items[0].contentIdentity,
          ),
          isTrue,
        );
        expect(list2.items[2].blockId, equals(list1.items[2].blockId));
        expect(list2.items[3].blockId, equals(list1.items[3].blockId));
        _assertFullDocumentParity(
          listRes.document,
          engine.parse(listEdit.source),
          reason: 'dirty-slice-list-reconcile',
        );

        // 2. Introduce a `[site]` link definition -> dirtyPhase1.linkDefinitions triggers
        // _fullReparse + reconcileBlockIds, preserving Heading, List (+ items), and CodeBlock IDs!
        final _EditStep defEdit = _replaceFirstEdit(
          listEdit.source,
          'Middle paragraph.',
          'Middle [site].\n\n[site]: https://new.example.com',
        );
        final IncrementalParseResult defRes = parser.parseIncremental(
          defEdit.source,
          previousDocument: listRes.document,
          edit: defEdit.edit,
        );
        expect(fellBackToFullParse(defRes), isTrue);
        expect(defRes.document.blocks[0].blockId, equals(headingId));
        expect(
          identical(defRes.document.blocks[0].contentIdentity, headingIdentity),
          isTrue,
        );
        final ListNode list3 = defRes.document.blocks[1] as ListNode;
        expect(list3.blockId, equals(list1.blockId));
        for (int i = 0; i < 4; i++) {
          expect(list3.items[i].blockId, equals(list2.items[i].blockId));
          expect(
            identical(
              list3.items[i].contentIdentity,
              list2.items[i].contentIdentity,
            ),
            isTrue,
          );
        }
        expect(defRes.document.blocks[3].blockId, equals(codeId));
        expect(
          identical(defRes.document.blocks[3].contentIdentity, codeIdentity),
          isTrue,
        );
        _assertFullDocumentParity(
          defRes.document,
          engine.parse(defEdit.source),
          reason: 'fallback-full-reparse-reconcile',
        );
      },
    );

    test(
      'merges indented code blocks, definition lists, and HTML containers cleanly across edits',
      () {
        // Mutation: omit indented CodeBlockNode, DefinitionListNode, or DetailsBlockNode state from resumable boundaries.
        const String indentedV1 =
            '# Code\n\n    line 1\n\nSeparator.\n\n    line 2\n';
        final MarkdownDocument indDoc = engine.parse(indentedV1);
        final _EditStep delSep = _replaceFirstEdit(
          indentedV1,
          'Separator.\n\n',
          '',
        );
        final IncrementalParseResult indRes = parser.parseIncremental(
          delSep.source,
          previousDocument: indDoc,
          edit: delSep.edit,
        );
        _assertFullDocumentParity(
          indRes.document,
          engine.parse(delSep.source),
          reason: 'merge-indented-code-blocks',
        );

        const String defListV1 =
            '# Glossary\n\nTerm A\n: Def A\n\nBridge.\n\nTerm B\n: Def B\n';
        final MarkdownDocument dlDoc = engine.parse(defListV1);
        final _EditStep delDlBridge = _replaceFirstEdit(
          defListV1,
          'Bridge.\n\n',
          '',
        );
        final IncrementalParseResult dlRes = parser.parseIncremental(
          delDlBridge.source,
          previousDocument: dlDoc,
          edit: delDlBridge.edit,
        );
        _assertFullDocumentParity(
          dlRes.document,
          engine.parse(delDlBridge.source),
          reason: 'merge-definition-lists',
        );

        const String detailsV1 = '''<details>
<summary>First</summary>

Body 1
</details>

Middle.

<details>
<summary>Second</summary>

Body 2
</details>
''';
        final MarkdownDocument detDoc = engine.parse(detailsV1);
        final _EditStep breakDetails = _replaceFirstEdit(
          detailsV1,
          'Body 1\n</details>',
          'Body 1',
        );
        final IncrementalParseResult detRes = parser.parseIncremental(
          breakDetails.source,
          previousDocument: detDoc,
          edit: breakDetails.edit,
        );
        _assertFullDocumentParity(
          detRes.document,
          engine.parse(breakDetails.source),
          reason: 'unclosed-details-container-pair',
        );
      },
    );

    test(
      'single-buffer toPlainText preserves exact formatting across empty blocks, lists, tables, containers, and footnotes',
      () {
        // Mutation: emit blank-line separators around empty blocks or drop empty list-item and table-cell delimiters in single-buffer blocksToPlainText.
        const List<String> samples = <String>[
          '',
          '---\ntitle: Only Frontmatter\n---\n',
          '---\ntitle: Doc\n---\n\n# Heading *One*\n\nParagraph with **bold**, `code`, [link](https://example.com), and ![alt](https://example.com/i.png)[^1].\n\n---\n\n- Alpha\n- \n- Omega\n\n- \n\n| H1 | H2 |\n| :--- | ---: |\n| a | |\n| | b |\n\n| |\n| --- |\n\n| | |\n| --- | --- |\n\n> Quoted line\n>\n> Second quoted\n\n> [!NOTE]\n> Alert body\n\n<details>\n<summary>Summary</summary>\n\nDetails body.\n</details>\n\n<div align="center">\n\nAligned text.\n\n</div>\n\n<figure>\n\nFigure body.\n<figcaption>Caption</figcaption>\n</figure>\n\n\$\$\nx + y = z\n\$\$\n\nTerm\n: Definition one\n: Definition two\n\n[^1]: Footnote text.\n',
        ];
        for (int i = 0; i < samples.length; i++) {
          final String sample = samples[i];
          final MarkdownDocument doc = engine.parse(sample);
          final String reference = doc.blocks
              .map((MarkdownBlockNode b) => b.toPlainText())
              .where((String s) => s.isNotEmpty)
              .join('\n\n');
          expect(
            doc.toPlainText(),
            equals(reference),
            reason: 'sample[$i] doc.toPlainText()',
          );
          expect(
            engine.toPlainText(sample),
            equals(reference),
            reason: 'sample[$i] engine.toPlainText()',
          );
        }
      },
    );
  });

  group('Differential test over corpus/streaming/incremental_edits.json', () {
    test(
      'incremental and full parses agree on every metadata getter, toHtml, and unique blockIds across all 14 corpus sequences',
      () {
        // Mutation: skip convergence idle-state check or eagerly materialize deferred outline/remoteImageAddresses.
        final Map<String, Object?> payload =
            jsonDecode(
                  File(
                    '$corpusRoot/streaming/incremental_edits.json',
                  ).readAsStringSync(),
                )
                as Map<String, Object?>;
        final List<Object?> sequences = payload['sequences'] as List<Object?>;
        expect(sequences.length, equals(14));

        const MarkdownOptions explicitIdsNoSlugs = MarkdownOptions(
          headingSlugs: false,
          explicitHeadingIds: true,
        );
        final List<(String, MarkdownOptions)> optionPresets =
            <(String, MarkdownOptions)>[
              ('default', const MarkdownOptions()),
              ('gfm', const MarkdownOptions.gfm()),
              ('commonMark', const MarkdownOptions.commonMark()),
              ('explicitIdsNoSlugs', explicitIdsNoSlugs),
            ];

        for (final (String presetName, MarkdownOptions opts) in optionPresets) {
          final MarkdownEngine presetEngine = MarkdownEngine(
            defaultOptions: opts,
          );
          final IncrementalMarkdownParser presetParser =
              IncrementalMarkdownParser(engine: presetEngine);

          for (final bool withEditArg in const <bool>[true, false]) {
            for (final bool preResolveMeta in const <bool>[true, false]) {
              for (final Object? rawSeq in sequences) {
                final Map<String, Object?> seq = rawSeq as Map<String, Object?>;
                final String seqId = seq['id'] as String;
                final int expectedFinalBlocks =
                    seq['expectedFinalBlocks'] as int;
                String text = seq['initialSource'] as String;
                MarkdownDocument currentDoc = presetEngine.parse(text);
                MarkdownDocument? unprobedDoc = preResolveMeta
                    ? null
                    : presetEngine.parse(text);
                if (preResolveMeta) {
                  currentDoc.outline;
                  currentDoc.remoteImageAddresses;
                }

                final List<Object?> edits = seq['edits'] as List<Object?>;
                for (int stepIdx = 0; stepIdx < edits.length; stepIdx++) {
                  final Map<String, Object?> rawEdit =
                      edits[stepIdx] as Map<String, Object?>;
                  final int start = rawEdit['startOffset'] as int;
                  final int del = rawEdit['deleteLength'] as int;
                  final String ins = rawEdit['insertText'] as String;

                  final MarkdownTextEdit edit = MarkdownTextEdit.lengths(
                    startOffset: start,
                    deletedLength: del,
                    insertedLength: ins.length,
                  );
                  text =
                      '${text.substring(0, start)}$ins${text.substring(start + del)}';

                  final String label =
                      '$presetName/$seqId/step$stepIdx/edit=$withEditArg/meta=$preResolveMeta';

                  // Evaluate plan() (must never throw and parseIncremental must be exact for both answers).
                  presetParser.plan(
                    currentDoc,
                    text,
                    edit: withEditArg ? edit : null,
                  );

                  final bool prevHadOutline = hasResolvedDocumentOutline(
                    currentDoc,
                  );
                  final bool prevHadImages = hasResolvedDocumentRemoteImages(
                    currentDoc,
                  );

                  final IncrementalParseResult incResult = presetParser
                      .parseIncremental(
                        text,
                        previousDocument: currentDoc,
                        edit: withEditArg ? edit : null,
                      );
                  final MarkdownDocument fullDoc = presetEngine.parse(text);

                  if (!fellBackToFullParse(incResult)) {
                    if (prevHadOutline) {
                      expect(
                        hasResolvedDocumentOutline(incResult.document),
                        isTrue,
                        reason: '$label resolved outline preserved',
                      );
                    } else if (incResult.document.blocks.isNotEmpty) {
                      expect(
                        hasResolvedDocumentOutline(incResult.document),
                        isFalse,
                        reason: '$label unresolved outline stays deferred',
                      );
                    }
                    if (prevHadImages) {
                      expect(
                        hasResolvedDocumentRemoteImages(incResult.document),
                        isTrue,
                        reason:
                            '$label resolved remoteImageAddresses preserved',
                      );
                    } else if (incResult.document.blocks.isNotEmpty) {
                      expect(
                        hasResolvedDocumentRemoteImages(incResult.document),
                        isFalse,
                        reason:
                            '$label unresolved remoteImageAddresses stays deferred',
                      );
                    }
                  } else if (incResult.document.blocks.isNotEmpty) {
                    expect(
                      hasResolvedDocumentOutline(incResult.document),
                      isFalse,
                      reason: '$label full-reparse outline stays deferred',
                    );
                    expect(
                      hasResolvedDocumentRemoteImages(incResult.document),
                      isFalse,
                      reason:
                          '$label full-reparse remoteImageAddresses stays deferred',
                    );
                  }

                  if (unprobedDoc != null) {
                    final IncrementalParseResult nextUnprobed = presetParser
                        .parseIncremental(
                          text,
                          previousDocument: unprobedDoc,
                          edit: withEditArg ? edit : null,
                        );
                    if (nextUnprobed.document.blocks.isNotEmpty) {
                      expect(
                        hasResolvedDocumentOutline(nextUnprobed.document),
                        isFalse,
                        reason: '$label multi-step unprobed outline deferred',
                      );
                      expect(
                        hasResolvedDocumentRemoteImages(nextUnprobed.document),
                        isFalse,
                        reason:
                            '$label multi-step unprobed remoteImageAddresses deferred',
                      );
                    }
                    unprobedDoc = nextUnprobed.document;
                  }

                  _assertFullDocumentParity(
                    incResult.document,
                    fullDoc,
                    reason: label,
                  );

                  currentDoc = incResult.document;
                  if (preResolveMeta) {
                    currentDoc.outline;
                    currentDoc.remoteImageAddresses;
                  }
                }

                // expectedFinalBlocks in incremental_edits.json is the
                // MarkdownOptions.gfm() block count, as the streaming
                // suite reads it.
                if (presetName == 'gfm') {
                  expect(
                    currentDoc.blocks.length,
                    equals(expectedFinalBlocks),
                    reason: '$seqId expectedFinalBlocks',
                  );
                }
                if (unprobedDoc != null) {
                  _assertFullDocumentParity(
                    unprobedDoc,
                    presetEngine.parse(text),
                    reason: '$presetName/$seqId/final-unprobed',
                  );
                }
              }
            }
          }
        }
      },
    );

    test(
      'chained 1,000 keystroke edits cap boundary segment count via compaction',
      () {
        // Mutation: never compacting the segmented ResumableBoundaryTable lets
        // segmentCount grow unboundedly across 1,000 chained keystroke edits.
        const MarkdownEngine gfmEngine = MarkdownEngine(
          defaultOptions: MarkdownOptions.gfm(),
        );
        const IncrementalMarkdownParser gfmParser = IncrementalMarkdownParser(
          engine: gfmEngine,
        );

        const int sectionCount = 64;
        final List<String> headers = List<String>.generate(
          sectionCount,
          (int s) => '## Section $s\n\n',
          growable: false,
        );
        final List<String> bodies = List<String>.generate(
          sectionCount,
          (int s) => 'Paragraph $s tracks bounded boundary segments: ',
          growable: false,
        );
        const String trailer = '.\n\n';
        const String alphabet = 'abcdefghijklmnopqrstuvwxyz0123456789';

        final StringBuffer initBuf = StringBuffer();
        for (int s = 0; s < sectionCount; s++) {
          initBuf
            ..write(headers[s])
            ..write(bodies[s])
            ..write(trailer);
        }
        String currentSource = initBuf.toString();
        MarkdownDocument doc = gfmEngine.parse(currentSource);
        expect(debugBoundarySegmentCount(doc), equals(1));

        int maxObservedSegments = 1;
        int compactionResets = 0;
        int prevSegments = 1;

        for (int step = 0; step < 1000; step++) {
          final int targetSection = (step * 17) % sectionCount;
          int insertOffset = 0;
          for (int s = 0; s < targetSection; s++) {
            insertOffset +=
                headers[s].length + bodies[s].length + trailer.length;
          }
          insertOffset +=
              headers[targetSection].length + bodies[targetSection].length;

          final String ch = alphabet[step % alphabet.length];
          bodies[targetSection] = '${bodies[targetSection]}$ch';
          currentSource =
              '${currentSource.substring(0, insertOffset)}'
              '$ch'
              '${currentSource.substring(insertOffset)}';

          final IncrementalParseResult res = gfmParser.parseIncremental(
            currentSource,
            previousDocument: doc,
            editStartOffset: insertOffset,
            editOldEndOffset: insertOffset,
            editNewEndOffset: insertOffset + 1,
          );
          expect(
            fellBackToFullParse(res),
            isFalse,
            reason: 'scattered step $step stays incremental',
          );
          expect(
            res.reusedBlockCount,
            equals(sectionCount * 2 - 1),
            reason: 'scattered step $step reuses all untouched blocks',
          );

          doc = res.document;
          final int segCount = debugBoundarySegmentCount(doc);
          expect(segCount, greaterThanOrEqualTo(1));
          expect(
            segCount,
            lessThanOrEqualTo(maxResumableBoundarySegments),
            reason:
                'step $step segmentCount ($segCount) exceeds '
                'maxResumableBoundarySegments ($maxResumableBoundarySegments)',
          );
          if (segCount > maxObservedSegments) {
            maxObservedSegments = segCount;
          }
          if (segCount == 1 && prevSegments > 1) {
            compactionResets++;
          }
          prevSegments = segCount;

          if (step == 249 || step == 499 || step == 749 || step == 999) {
            _assertFullDocumentParity(
              doc,
              gfmEngine.parse(currentSource),
              reason: 'scattered-1000-step-$step',
            );
          }
        }

        expect(maxObservedSegments, equals(maxResumableBoundarySegments));
        expect(compactionResets, greaterThan(100));

        // Consecutive keystrokes at one cursor coalesce prefix/suffix slices
        // without exceeding 2 segments across 1,000 insertions.
        String linearSource = initBuf.toString();
        MarkdownDocument linearDoc = gfmEngine.parse(linearSource);
        final int baseCursor =
            headers[0].length +
            'Paragraph 0 tracks bounded boundary segments: '.length;
        for (int step = 0; step < 1000; step++) {
          final int cursor = baseCursor + step;
          final String ch = alphabet[step % alphabet.length];
          linearSource =
              '${linearSource.substring(0, cursor)}'
              '$ch'
              '${linearSource.substring(cursor)}';
          final IncrementalParseResult res = gfmParser.parseIncremental(
            linearSource,
            previousDocument: linearDoc,
            editStartOffset: cursor,
            editOldEndOffset: cursor,
            editNewEndOffset: cursor + 1,
          );
          expect(fellBackToFullParse(res), isFalse);
          linearDoc = res.document;
          expect(debugBoundarySegmentCount(linearDoc), lessThanOrEqualTo(2));
        }
        _assertFullDocumentParity(
          linearDoc,
          gfmEngine.parse(linearSource),
          reason: 'linear-1000-final',
        );
      },
    );

    test(
      '30 chained unhinted edits match a full parse on every getter and keep eager source and normalized caches',
      () {
        // Mutation: drop normalizedSource or eager source on any incremental return path (splice, no-op, normalization-only rewrap, or _fullReparse), or miscompute unhinted prefix/suffix bounds across chained keystrokes, scattered edits, CRLF pastes, and definition updates.
        const int sectionCount = 32;
        const String alphabet = 'abcdefghijklmnopqrstuvwxyz0123456789';

        for (final bool preResolveMeta in const <bool>[false, true]) {
          final StringBuffer initBuf = StringBuffer(
            '---\ntitle: Unhinted Chain\n---\n\n# Unhinted Editor Manual\n\n',
          );
          for (int s = 0; s < sectionCount; s++) {
            initBuf
              ..write('## Section $s\n\n')
              ..write(
                'Body $s references [guide] and HTML with ![img](https://example.com/$s.png): ',
              )
              ..write('seed.\n\n')
              ..write('| Key | Val |\n| :--- | ---: |\n| s$s | $s |\n\n')
              ..write('- [x] Check $s\n- [ ] Pending $s\n\n');
          }
          initBuf
            ..write('[guide]: https://example.com/guide "Guide"\n')
            ..write('*[HTML]: HyperText Markup Language\n');

          String currentSource = initBuf.toString();
          MarkdownDocument doc = engine.parse(currentSource);
          MarkdownDocument? unprobedDoc = preResolveMeta
              ? null
              : engine.parse(currentSource);
          if (preResolveMeta) {
            doc.outline;
            doc.remoteImageAddresses;
          }

          for (int step = 0; step < 30; step++) {
            if (step < 15) {
              // Consecutive unhinted single-character keystroke insertions in Section 0.
              final int marker = currentSource.indexOf('seed.\n\n');
              final String ch = alphabet[step % alphabet.length];
              currentSource =
                  '${currentSource.substring(0, marker)}'
                  '$ch'
                  '${currentSource.substring(marker)}';
            } else if (step < 25) {
              // Scattered unhinted edits across middle and end sections (headings, tables, lists).
              final int targetSec = ((step - 15) * 7 + 3) % sectionCount;
              currentSource = currentSource.replaceFirst(
                '| s$targetSec | $targetSec |',
                '| s$targetSec | ${targetSec + 100 + step} |',
              );
              if (step.isEven) {
                currentSource = currentSource.replaceFirst(
                  '## Section $targetSec\n',
                  '## Section $targetSec Updated\n',
                );
              }
            } else if (step == 25) {
              // Content no-op via a distinct String instance.
              currentSource = String.fromCharCodes(currentSource.codeUnits);
            } else if (step == 26) {
              // Normalization-only `\n` -> `\r\n` change on the final line.
              currentSource =
                  '${currentSource.substring(0, currentSource.length - 1)}\r\n';
            } else if (step == 27) {
              // Unhinted prose edit while trailing CRLF remains at EOF.
              currentSource = currentSource.replaceFirst(
                '- [ ] Pending 1\n',
                '- [x] Completed 1\n',
              );
            } else if (step == 28) {
              // Unhinted link-definition update (routes through _fullReparse + reconcileBlockIds).
              currentSource = currentSource.replaceFirst(
                '[guide]: https://example.com/guide "Guide"',
                '[guide]: https://example.com/v2 "Guide v2"',
              );
            } else {
              // Post-fallback unhinted edit resuming incremental block splicing.
              currentSource = currentSource.replaceFirst(
                '- [ ] Pending 2\n',
                '- [x] Completed 2\n',
              );
            }

            final MarkdownReparsePlan planVerdict = parser.plan(
              doc,
              currentSource,
            );
            expect(planVerdict, isA<MarkdownReparsePlan>());
            if (step < 25) {
              expect(
                planVerdict,
                equals(MarkdownReparsePlan.incremental),
                reason: 'step $step stays incremental',
              );
            }

            final IncrementalParseResult res = parser.parseIncremental(
              currentSource,
              previousDocument: doc,
            );
            doc = res.document;

            expect(
              hasMaterializedDocumentSource(doc),
              isTrue,
              reason: 'step $step eager source',
            );
            expect(
              cachedNormalizedSource(doc),
              isNotNull,
              reason: 'step $step cachedNormalizedSource',
            );
            if (step < 25) {
              expect(fellBackToFullParse(res), isFalse);
              expect(identical(doc.source, currentSource), isTrue);
              expect(
                identical(cachedNormalizedSource(doc), currentSource),
                isTrue,
              );
            }

            if (unprobedDoc != null) {
              final IncrementalParseResult nextUnprobed = parser
                  .parseIncremental(
                    currentSource,
                    previousDocument: unprobedDoc,
                  );
              unprobedDoc = nextUnprobed.document;
              expect(hasResolvedDocumentOutline(unprobedDoc), isFalse);
              expect(hasResolvedDocumentRemoteImages(unprobedDoc), isFalse);
            }

            final MarkdownDocument fullDoc = engine.parse(currentSource);
            _assertFullDocumentParity(
              doc,
              fullDoc,
              reason: 'unhinted-30-step-$step-meta=$preResolveMeta',
            );
          }

          if (unprobedDoc != null) {
            _assertFullDocumentParity(
              unprobedDoc,
              engine.parse(currentSource),
              reason: 'unhinted-30-final-unprobed',
            );
          }
        }
      },
    );
  });

  group('Frontmatter at the document start and exact budget totals', () {
    void expectStoredTotalsMatch(
      MarkdownDocument actual,
      MarkdownDocument expected, {
      required String reason,
    }) {
      expect(
        documentTotalBlockCount(actual),
        equals(documentTotalBlockCount(expected)),
        reason: '$reason blocks',
      );
      expect(
        documentInlineTokenCount(actual),
        equals(documentInlineTokenCount(expected)),
        reason: '$reason tokens',
      );
      expect(
        documentExpandedOutputBytes(actual),
        equals(documentExpandedOutputBytes(expected)),
        reason: '$reason expandedBytes',
      );
    }

    test(
      'never reuses a frontmatter block when an edit at the start moves, creates, or removes frontmatter',
      () {
        // Mutation: start the convergence search at the document-start
        // boundary (offset 0), so text inserted before frontmatter converges
        // onto it and reuses the previous FrontmatterNode.
        const String fm = '---\ntitle: t\n---\n\nPara\n\nMore\n';
        final List<(String, String, MarkdownTextEdit)> cases =
            <(String, String, MarkdownTextEdit)>[
              (
                fm,
                '\n$fm',
                const MarkdownTextEdit(
                  startOffset: 0,
                  oldEndOffset: 0,
                  newEndOffset: 1,
                ),
              ),
              (
                fm,
                'X\n\n$fm',
                const MarkdownTextEdit(
                  startOffset: 0,
                  oldEndOffset: 0,
                  newEndOffset: 3,
                ),
              ),
              (
                'X\n\n$fm',
                fm,
                const MarkdownTextEdit(
                  startOffset: 0,
                  oldEndOffset: 3,
                  newEndOffset: 0,
                ),
              ),
              (
                fm,
                fm.substring(1),
                const MarkdownTextEdit(
                  startOffset: 0,
                  oldEndOffset: 1,
                  newEndOffset: 0,
                ),
              ),
              (
                'Para\n\nMore\n',
                '---\ntitle: new\n---\n\nPara\n\nMore\n',
                const MarkdownTextEdit(
                  startOffset: 0,
                  oldEndOffset: 0,
                  newEndOffset: 21,
                ),
              ),
            ];
        for (final (String before, String after, MarkdownTextEdit edit)
            in cases) {
          final MarkdownDocument d0 = engine.parse(before);
          final MarkdownDocument full = engine.parse(after);
          for (final (String mode, MarkdownTextEdit? hint)
              in <(String, MarkdownTextEdit?)>[
                ('hinted', edit),
                ('unhinted', null),
              ]) {
            final String reason = '${jsonEncode(before)} -> $mode';
            final IncrementalParseResult r = parser.parseIncremental(
              after,
              previousDocument: d0,
              edit: hint,
            );
            for (final MarkdownBlockNode b in r.document.blocks) {
              if (b is FrontmatterNode) {
                expect(
                  identical(b, d0.blocks.first),
                  isFalse,
                  reason: '$reason reused the previous frontmatter block',
                );
              }
            }
            expect(r.document.toHtml(), equals(full.toHtml()), reason: reason);
            _assertFullDocumentParity(r.document, full, reason: reason);
            expectStoredTotalsMatch(r.document, full, reason: reason);
          }
        }
      },
    );

    test(
      'ordinary typing far below every budget never falls back to a full parse',
      () {
        // Mutation: add the reparsed blocks' budget use to the previous
        // totals without subtracting the replaced blocks' records, so the
        // totals climb with every keystroke until they reach maxBlocks.
        int typeAndCountFallbacks(String doc, int at, int keys) {
          MarkdownDocument d = engine.parse(doc);
          String s = doc;
          int fell = 0;
          for (int k = 0; k < keys; k++) {
            final int pos = at + k;
            s = '${s.substring(0, pos)}a${s.substring(pos)}';
            final IncrementalParseResult r = parser.parseIncremental(
              s,
              previousDocument: d,
              edit: MarkdownTextEdit(
                startOffset: pos,
                oldEndOffset: pos,
                newEndOffset: pos + 1,
              ),
            );
            if (fellBackToFullParse(r)) {
              fell++;
            }
            d = r.document;
          }
          expectStoredTotalsMatch(d, engine.parse(s), reason: 'after typing');
          return fell;
        }

        final StringBuffer loose = StringBuffer('# Top\n\nIntro para.\n\n');
        for (int i = 0; i < 2000; i++) {
          loose.write('- item $i with some words\n\n  continuation para $i\n');
        }
        loose.write('\nTail para.\n');
        final String looseList = loose.toString();
        expect(
          typeAndCountFallbacks(
            looseList,
            looseList.indexOf('item 1000') + 4,
            300,
          ),
          equals(0),
          reason: 'loose list of 2000 items',
        );

        final StringBuffer mixed = StringBuffer();
        for (int i = 0; i < 20000; i++) {
          mixed.write('Paragraph $i words.\n\n');
        }
        for (int i = 0; i < 300; i++) {
          mixed.write('- item $i\n\n  more $i\n');
        }
        final String mixedDoc = mixed.toString();
        expect(
          typeAndCountFallbacks(
            mixedDoc,
            mixedDoc.indexOf('item 150') + 4,
            300,
          ),
          equals(0),
          reason: '20000 paragraphs and a 300-item loose list',
        );

        final StringBuffer paras = StringBuffer();
        for (int i = 0; i < 12000; i++) {
          paras.write('Paragraph $i words [x] *e*.\n\n');
        }
        paras.write('[x]: https://example.com/target\n');
        final String parasDoc = paras.toString();
        expect(
          typeAndCountFallbacks(
            parasDoc,
            parasDoc.indexOf('Paragraph 6000') + 9,
            300,
          ),
          equals(0),
          reason: '12000 paragraphs with references and emphasis',
        );
      },
      timeout: const Timeout(Duration(minutes: 2)),
    );

    test(
      'an options-changing fallback and an unchanged-normalized rewrap keep exact block, token, and expanded-byte totals',
      () {
        // Mutation: store 0 instead of the document's totals in
        // replaceDocumentBlocks or _rewrapUnchangedDocument (for blocks,
        // tokens, or expanded bytes), so the next edit undercounts and stays
        // incremental past the budget.
        String paragraphs(int n) =>
            '${List<String>.generate(n, (int i) => 'P$i [x] *e*').join('\n\n')}\n\n[x]: https://example.com/0123456789\n';
        final String s0 = paragraphs(18);
        const String grow =
            'P5 [x] *e*\n\nX1 [x] *e*\n\nX2 [x] *e*\n\nX3 [x] *e*';
        final MarkdownDocument unbudgeted0 = engine.parse(s0);
        final MarkdownDocument unbudgetedGrown = engine.parse(
          s0.replaceFirst('P5 [x] *e*', grow),
        );
        final List<(String, MarkdownBudgets)> budgetCases =
            <(String, MarkdownBudgets)>[
              (
                'maxBlocks',
                MarkdownBudgets(
                  maxBlocks: documentTotalBlockCount(unbudgeted0) + 1,
                ),
              ),
              (
                'maxTokens',
                MarkdownBudgets(
                  maxTokens: documentInlineTokenCount(unbudgeted0) + 1,
                ),
              ),
              (
                'maxOutputBytes',
                MarkdownBudgets(
                  maxOutputBytes: documentExpandedOutputBytes(unbudgeted0) + 1,
                ),
              ),
            ];
        expect(
          documentTotalBlockCount(unbudgetedGrown),
          greaterThan(documentTotalBlockCount(unbudgeted0) + 1),
        );
        for (final (String budgetName, MarkdownBudgets budgets)
            in budgetCases) {
          final MarkdownOptions o1 = MarkdownOptions(budgets: budgets);
          final MarkdownOptions o2 = MarkdownOptions(
            budgets: budgets,
            smartPunctuation: !o1.smartPunctuation,
          );
          for (final String path in <String>['optionsChange', 'crlfRewrap']) {
            final MarkdownOptions opts = path == 'optionsChange' ? o2 : o1;
            final MarkdownEngine e = MarkdownEngine(defaultOptions: opts);
            final IncrementalMarkdownParser p = IncrementalMarkdownParser(
              engine: e,
            );
            final String reason = '$budgetName $path';
            final MarkdownDocument d0 = e.parse(s0, options: o1);
            expect(hasDocumentHitBudget(d0), isFalse, reason: reason);
            final String s1;
            final IncrementalParseResult r1;
            if (path == 'optionsChange') {
              s1 = 'Q${s0.substring(1)}';
              r1 = p.parseIncremental(
                s1,
                previousDocument: d0,
                options: o2,
                edit: const MarkdownTextEdit(
                  startOffset: 0,
                  oldEndOffset: 1,
                  newEndOffset: 1,
                ),
              );
              expect(fellBackToFullParse(r1), isTrue, reason: reason);
            } else {
              s1 = s0.replaceFirst('P0 [x] *e*\n', 'P0 [x] *e*\r\n');
              r1 = p.parseIncremental(s1, previousDocument: d0);
              expect(fellBackToFullParse(r1), isFalse, reason: reason);
              expect(r1.reparsedBlockCount, equals(0), reason: reason);
            }
            final MarkdownDocument full1 = e.parse(s1);
            expectStoredTotalsMatch(r1.document, full1, reason: reason);

            final _EditStep growEdit = _replaceFirstEdit(
              s1,
              'P5 [x] *e*',
              grow,
            );
            final MarkdownDocument full2 = e.parse(growEdit.source);
            expect(hasDocumentHitBudget(full2), isTrue, reason: reason);
            final IncrementalParseResult r2 = p.parseIncremental(
              growEdit.source,
              previousDocument: r1.document,
              edit: growEdit.edit,
            );
            expect(fellBackToFullParse(r2), isTrue, reason: reason);
            _assertFullDocumentParity(r2.document, full2, reason: reason);
            expectStoredTotalsMatch(r2.document, full2, reason: reason);
          }
        }
      },
    );

    test(
      'same-length edits that change only expanded bytes, nested blocks, or tokens keep every shifted boundary record exact',
      () {
        // Mutation: merge adjacent boundary segments whose blocks-before,
        // tokens-before, or bytes-before deltas differ, so later records
        // take the earlier segment's delta and drift while the document
        // totals still cancel out.
        List<String> recordMismatches(
          MarkdownDocument actual,
          MarkdownDocument expected,
        ) {
          final ResumableBoundaryTable inc = cachedResumableBoundaries(actual)!;
          final ResumableBoundaryTable full = cachedResumableBoundaries(
            expected,
          )!;
          final Map<int, int> fullByOffset = <int, int>{
            for (int q = 0; q < full.length; q++) full.offsetAt(q): q,
          };
          final List<String> out = <String>[];
          for (int q = 0; q < inc.length; q++) {
            final int? f = fullByOffset[inc.offsetAt(q)];
            if (f == null) {
              continue;
            }
            final String actualRecord =
                '${inc.lineAt(q)}/${inc.blockIndexAt(q)}/'
                '${inc.blocksBeforeAt(q)}/${inc.tokensBeforeAt(q)}/'
                '${inc.expandedBytesBeforeAt(q)}';
            final String expectedRecord =
                '${full.lineAt(f)}/${full.blockIndexAt(f)}/'
                '${full.blocksBeforeAt(f)}/${full.tokensBeforeAt(f)}/'
                '${full.expandedBytesBeforeAt(f)}';
            if (actualRecord != expectedRecord) {
              out.add(
                'record@${inc.offsetAt(q)} $actualRecord != $expectedRecord',
              );
            }
          }
          return out;
        }

        final StringBuffer sb = StringBuffer(
          '[x]: https://example.com/0123456789012345678901234567890123456789\n'
          '[y]: https://e.c\n\n',
        );
        for (int i = 0; i < 12; i++) {
          sb.write('P$i [x] text\n\n');
        }
        final String s0 = sb.toString();
        const List<(String, String)> chain = <(String, String)>[
          ('P3 [x]', 'P3 [y]'),
          ('P5 [x]', 'P5 [y]'),
          ('P1 [x]', 'P1 [y]'),
          ('P4 [x] text', 'P4 [x] *e*t'),
          ('P6 [x]', '> 6[x]'),
          ('P8 [x] text', 'P8 [x] text [x] [x] [x]'),
          ('P9 [x]', 'P9 [y]'),
          ('P10 [x] text', 'P10 [x][x][x][x][x] text'),
          ('P2 [x] text', 'P2 [x] *e*t'),
          ('P7 [x]', '> 7[x]'),
        ];
        for (final int maxOutputBytes in <int>[
          MarkdownBudgets.defaultMaxOutputBytes,
          700,
        ]) {
          final MarkdownEngine e = MarkdownEngine(
            defaultOptions: MarkdownOptions(
              budgets: MarkdownBudgets(maxOutputBytes: maxOutputBytes),
            ),
          );
          final IncrementalMarkdownParser p = IncrementalMarkdownParser(
            engine: e,
          );
          MarkdownDocument d = e.parse(s0);
          String s = s0;
          int incrementalSteps = 0;
          for (final (String from, String to) in chain) {
            final _EditStep step = _replaceFirstEdit(s, from, to);
            s = step.source;
            final String reason = 'maxOutputBytes=$maxOutputBytes $from->$to';
            final IncrementalParseResult r = p.parseIncremental(
              s,
              previousDocument: d,
              edit: step.edit,
            );
            if (!fellBackToFullParse(r)) {
              incrementalSteps++;
            }
            final MarkdownDocument full = e.parse(s);
            _assertFullDocumentParity(r.document, full, reason: reason);
            expect(recordMismatches(r.document, full), isEmpty, reason: reason);
            expect(
              documentExpandedOutputBytes(r.document),
              equals(documentExpandedOutputBytes(full)),
              reason: reason,
            );
            d = r.document;
          }
          expect(incrementalSteps, greaterThan(0));
        }
      },
    );
  });

  group('figure caption position across incremental edits', () {
    void expectFigureMatchesFullParse(
      MarkdownDocument incrementalDoc,
      MarkdownDocument full,
      FigureBlockNode before, {
      required String reason,
    }) {
      _assertFullDocumentParity(incrementalDoc, full, reason: reason);
      final FigureBlockNode figure =
          incrementalDoc.blocks.first as FigureBlockNode;
      final FigureBlockNode fullFigure = full.blocks.first as FigureBlockNode;
      expect(
        figure.captionPosition,
        fullFigure.captionPosition,
        reason: reason,
      );
      expect(figure.contentHash, fullFigure.contentHash, reason: reason);
      expect(figure, isNot(equals(before)), reason: reason);
      expect(
        identical(figure.contentIdentity, before.contentIdentity),
        isFalse,
        reason: '$reason: a moved caption keeps no earlier content identity',
      );
    }

    test('an edit that moves a caption from first to last equals a full '
        'parse', () {
      const String head = '<figure>\n\n';
      const String caption = '<figcaption>Cap</figcaption>';
      const String image = '![a](a.png)';
      const String tail = '\n\n</figure>\n\nAfter.\n';
      const String s0 = '$head$caption\n\n$image$tail';
      const String s1 = '$head$image\n\n$caption$tail';
      final MarkdownDocument d0 = engine.parse(s0);
      final FigureBlockNode before = d0.blocks.first as FigureBlockNode;
      expect(before.captionPosition, 0);
      before.contentHash;

      final MarkdownTextEdit edit = MarkdownTextEdit(
        startOffset: head.length,
        oldEndOffset: s0.length - tail.length,
        newEndOffset: s1.length - tail.length,
      );
      final MarkdownDocument full = engine.parse(s1);
      expect((full.blocks.first as FigureBlockNode).captionPosition, 1);
      expectFigureMatchesFullParse(
        parser.parseIncremental(s1, previousDocument: d0, edit: edit).document,
        full,
        before,
        reason: 'caption first to last, hinted',
      );
      expectFigureMatchesFullParse(
        parser.parseIncremental(s1, previousDocument: d0).document,
        full,
        before,
        reason: 'caption first to last, unhinted',
      );
    });

    test('an edit after a caption-first figure that re-resolves it keeps '
        'its caption position', () {
      // The figure lies outside the edit, but a definition its caption
      // references (or a footnote numbering after it) changes, so the
      // incremental parse resolves the figure again from its raw block and
      // the earlier node.
      // Mutation that must turn this red: the carried rebuild in the figure
      // resolver passes no caption index (the re-resolved caption reads as
      // last while a full parse reads it as first).
      const String figure =
          '<figure>\n\n<figcaption>Cap [r][^1]</figcaption>\n\n'
          '![a](a.png)\n\n</figure>\n\n';
      const List<({String name, String before, String after})> edits =
          <({String name, String before, String after})>[
            (
              name: 'a definition the caption references',
              before: '${figure}Para.\n',
              after: '${figure}Para.\n\n[r]: /u\n',
            ),
            (
              name: 'a footnote reference after the figure',
              before: '${figure}Para [^2].\n\n[^1]: One.\n\n[^2]: Two.\n',
              after: '${figure}Para [^2] more.\n\n[^1]: One.\n\n[^2]: Two.\n',
            ),
          ];
      for (final ({String name, String before, String after}) e in edits) {
        final MarkdownDocument d0 = engine.parse(e.before);
        final FigureBlockNode figure0 = d0.blocks.first as FigureBlockNode;
        expect(figure0.captionPosition, 0, reason: e.name);
        int prefix = 0;
        while (prefix < e.before.length &&
            e.before.codeUnitAt(prefix) == e.after.codeUnitAt(prefix)) {
          prefix++;
        }
        int suffix = 0;
        while (suffix < e.before.length - prefix &&
            e.before.codeUnitAt(e.before.length - 1 - suffix) ==
                e.after.codeUnitAt(e.after.length - 1 - suffix)) {
          suffix++;
        }
        expect(prefix, greaterThan(figure.length), reason: e.name);
        final MarkdownDocument full = engine.parse(e.after);
        final FigureBlockNode fullFigure = full.blocks.first as FigureBlockNode;
        expect(fullFigure.captionPosition, 0, reason: e.name);
        for (final bool hinted in <bool>[true, false]) {
          final String reason = '${e.name}, ${hinted ? 'hinted' : 'unhinted'}';
          final IncrementalParseResult result = parser.parseIncremental(
            e.after,
            previousDocument: d0,
            edit: hinted
                ? MarkdownTextEdit(
                    startOffset: prefix,
                    oldEndOffset: e.before.length - suffix,
                    newEndOffset: e.after.length - suffix,
                  )
                : null,
          );
          final FigureBlockNode incremental =
              result.document.blocks.first as FigureBlockNode;
          _assertFullDocumentParity(result.document, full, reason: reason);
          expect(
            identical(incremental, figure0),
            isFalse,
            reason: '$reason: the figure is resolved again',
          );
          expect(
            incremental.captionIndex,
            fullFigure.captionIndex,
            reason: reason,
          );
          expect(
            incremental.captionPosition,
            fullFigure.captionPosition,
            reason: reason,
          );
          expect(
            incremental.contentHash,
            fullFigure.contentHash,
            reason: reason,
          );
        }
      }
    });

    test('an edit that swaps a caption line and an image line of equal '
        'length equals a full parse', () {
      // The figure's span is unchanged, so only the caption position tells
      // the old figure from the new one.
      // Mutations that must turn this red: drop the caption position from
      // the content hash and the reconciliation content check together (the
      // moved figure keeps the earlier content identity).
      const String head = '<figure>\n\n';
      const String caption = '<figcaption>Captions</figcaption>';
      const String image = '![alt](https://example.com/a.png)';
      const String tail = '\n\n</figure>\n\nAfter.\n';
      expect(caption.length, image.length);
      const String s0 = '$head$caption\n\n$image$tail';
      const String s1 = '$head$image\n\n$caption$tail';
      final MarkdownDocument d0 = engine.parse(s0);
      final FigureBlockNode before = d0.blocks.first as FigureBlockNode;
      before.contentHash;

      final MarkdownTextEdit edit = MarkdownTextEdit(
        startOffset: head.length,
        oldEndOffset: s0.length - tail.length,
        newEndOffset: s1.length - tail.length,
      );
      final MarkdownDocument full = engine.parse(s1);
      final FigureBlockNode fullFigure = full.blocks.first as FigureBlockNode;
      expect(fullFigure.span, before.span);
      expect(before.captionPosition, 0);
      expect(fullFigure.captionPosition, 1);
      expectFigureMatchesFullParse(
        parser.parseIncremental(s1, previousDocument: d0, edit: edit).document,
        full,
        before,
        reason: 'equal-length swap, hinted',
      );
      expectFigureMatchesFullParse(
        parser.parseIncremental(s1, previousDocument: d0).document,
        full,
        before,
        reason: 'equal-length swap, unhinted',
      );
    });
  });
}
