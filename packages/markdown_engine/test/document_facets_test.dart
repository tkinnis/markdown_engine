import 'dart:isolate';

import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/ast.dart';
import 'package:markdown_engine/src/document.dart';
import 'package:test/test.dart';

const MarkdownEngine _engine = MarkdownEngine();

const String _general =
    '# Intro\n\n> # Intro\n\nParagraph with ![x](https://example.com/x.png) '
    'and [^dangling].\n';

HeadingNode _quotedHeading(MarkdownDocument doc, int index) =>
    (doc.blocks[index] as BlockQuoteNode).children.single as HeadingNode;

void main() {
  group('a document\'s packed lazy facts', () {
    // Mutation: overlap the heading count with the clean line-feed bits.
    for (final (String label, List<String> chunks, bool clean)
        in <(String, List<String>, bool)>[
          ('clean chunks', <String>['# a\n', '# b\n# c\n'], true),
          (
            'a chunk with a carriage return',
            <String>['# a\r\n', '# b\n# c\n'],
            false,
          ),
        ]) {
      test(
        'the heading count reads the same before and after the line-feed scan of $label',
        () {
          final MarkdownDocument doc = createFrozenDocument(
            sourceChunks: chunks,
            sourceChunkCount: chunks.length,
            sourceLength: chunks.fold(0, (int n, String c) => n + c.length),
            blocks: const <MarkdownBlockNode>[],
            headingCount: 3,
            omittedFrom: null,
          );
          expect(debugDocumentHeadingCount(doc), 3);
          expect(isDeferredDocumentSourceCleanLf(doc), clean);
          expect(isDeferredDocumentSourceCleanLf(doc), clean);
          expect(debugDocumentHeadingCount(doc), 3);
        },
      );
    }
  });

  group('MarkdownDocument.resolveFacets', () {
    test('an empty set leaves every lazy facet deferred', () {
      // Mutation: materialize outline, remote images or slugs when the set is
      // empty.
      final MarkdownDocument doc = _engine.parse(_general);
      doc.resolveFacets(const <MarkdownDocumentFacet>{});
      expect(hasResolvedDocumentOutline(doc), isFalse);
      expect(hasResolvedDocumentRemoteImages(doc), isFalse);
      expect(hasResolvedDocumentHeadingSlugs(doc), isFalse);
    });

    test('outline resolves only the outline', () {
      // Mutation: drop the outline case of resolveFacets.
      final MarkdownDocument doc = _engine.parse(_general);
      doc.resolveFacets(const <MarkdownDocumentFacet>{
        MarkdownDocumentFacet.outline,
      });
      expect(hasResolvedDocumentOutline(doc), isTrue);
      expect(hasResolvedDocumentRemoteImages(doc), isFalse);
      expect(doc.outline.map((MarkdownOutlineItem e) => e.slug), <String>[
        'intro',
        'intro-1',
      ]);
    });

    test('remoteImageAddresses resolves only the image list', () {
      // Mutation: drop the remoteImageAddresses case of resolveFacets.
      final MarkdownDocument doc = _engine.parse(_general);
      doc.resolveFacets(const <MarkdownDocumentFacet>{
        MarkdownDocumentFacet.remoteImageAddresses,
      });
      expect(hasResolvedDocumentRemoteImages(doc), isTrue);
      expect(hasResolvedDocumentOutline(doc), isFalse);
      expect(hasResolvedDocumentHeadingSlugs(doc), isFalse);
      expect(doc.remoteImageAddresses, <String>['https://example.com/x.png']);
    });

    test('undefinedFootnoteReferences resolves nothing else', () {
      // Mutation: make the case resolve outline or slugs.
      final MarkdownDocument doc = _engine.parse(_general);
      doc.resolveFacets(const <MarkdownDocumentFacet>{
        MarkdownDocumentFacet.undefinedFootnoteReferences,
      });
      expect(doc.undefinedFootnoteReferences.single.label, 'dangling');
      expect(hasResolvedDocumentOutline(doc), isFalse);
      expect(hasResolvedDocumentHeadingSlugs(doc), isFalse);
    });

    test('headingSlugs reaches headings inside containers only', () {
      // Mutation: return early on the top-level heading count, or skip
      // container descent in resolveHeadingSlugsInBlocks.
      final MarkdownDocument doc = _engine.parse(
        '# Explicit {#custom}\n\n> # Quoted\n\n> # Quoted\n',
        options: const MarkdownOptions(explicitHeadingIds: true),
      );
      doc.resolveFacets(const <MarkdownDocumentFacet>{
        MarkdownDocumentFacet.headingSlugs,
      });
      expect(isHeadingSlugResolved(_quotedHeading(doc, 2)), isTrue);
      expect(_quotedHeading(doc, 2).slug, 'quoted-1');
      expect(hasResolvedDocumentOutline(doc), isFalse);
    });

    test('headingSlugs reaches headings in uncited footnotes', () {
      // Mutation: delete the uncited-footnote loop in everyDocumentHeading.
      final MarkdownDocument doc = _engine.parse(
        '# Explicit {#custom}\n\nBody.\n\n[^uncited]:\n    # Uncited\n\n'
        '[^uncited2]:\n    # Uncited\n',
        options: const MarkdownOptions(explicitHeadingIds: true),
      );
      expect(hasResolvedDocumentHeadingSlugs(doc), isFalse);
      doc.resolveFacets(const <MarkdownDocumentFacet>{
        MarkdownDocumentFacet.headingSlugs,
      });
      expect(hasResolvedDocumentHeadingSlugs(doc), isTrue);
      final List<String> slugs = <String>[
        for (final FootnoteDefinitionNode fn in doc.footnotes)
          for (final MarkdownBlockNode b in fn.children)
            if (b is HeadingNode) b.slug ?? '',
      ];
      expect(slugs, <String>['uncited', 'uncited-1']);
    });

    test('resolved facets survive Isolate.exit as plain fields', () async {
      // Mutation: keep materialized state in an isolate-local Expando.
      final List<bool> resolved =
          await Isolate.run(() {
            final MarkdownDocument doc = _engine.parse(_general);
            doc.resolveFacets(MarkdownDocumentFacet.values.toSet());
            return doc;
          }).then(
            (MarkdownDocument doc) => <bool>[
              hasResolvedDocumentOutline(doc),
              hasResolvedDocumentRemoteImages(doc),
              hasResolvedDocumentHeadingSlugs(doc),
              doc.undefinedFootnoteReferences.length == 1,
            ],
          );
      expect(resolved, everyElement(isTrue));
    });
  });

  group('reconcileBlockIds', () {
    test('keeps deferred heading metadata when no heading changed', () {
      // Mutation: omit preserveHeadingCounts in reconcileBlockIds.
      final MarkdownDocument prev = _engine.parse('Alpha.\n\n> Note.\n');
      final MarkdownDocument next = _engine.parse('Beta.\n\n> Note.\n');
      final MarkdownDocument rec = reconcileBlockIds(prev, next);
      expect(debugDocumentKnownNoHeadings(rec), isTrue);
      expect(debugDocumentHeadingCount(rec), 0);
      expect(hasResolvedDocumentOutline(rec), isFalse);
      expect(rec.outline, isEmpty);
    });

    test('keeps the heading count of the next document', () {
      // Mutation: omit preserveHeadingCounts in reconcileBlockIds.
      String doc(String body) => <String>[
        for (int i = 0; i < 20; i++) '# Section $i\n\n$body $i\n',
      ].join('\n');
      final MarkdownDocument next = _engine.parse(doc('Beta'));
      final MarkdownDocument rec = reconcileBlockIds(
        _engine.parse(doc('Alpha')),
        next,
      );
      expect(debugDocumentHeadingCount(rec), 20);
      expect(hasResolvedDocumentOutline(rec), isFalse);
      expect(
        rec.outline.map((MarkdownOutlineItem e) => e.slug),
        next.outline.map((MarkdownOutlineItem e) => e.slug),
      );
    });

    test('replaceDocumentBlocks forgets heading counts by default', () {
      // Mutation: infer knownNoHeadings or headingCount from the old document.
      final MarkdownDocument doc = _engine.parse('Paragraph.\n');
      final MarkdownDocument replaced = replaceDocumentBlocks(
        doc,
        blocks: const <MarkdownBlockNode>[
          HeadingNode(blockId: 'h0', level: 1, text: 'Title', slug: 'title'),
        ],
      );
      expect(debugDocumentKnownNoHeadings(replaced), isFalse);
      expect(debugDocumentHeadingCount(replaced), -1);
      expect(replaced.outline.single.text, 'Title');
    });

    test('a resolved next heading slug is kept on a matched prefix block', () {
      // Mutation: drop the isHeadingSlugResolved guard in rebindMatchedBlock.
      final MarkdownDocument prev = _engine.parse('# Keep\n\nBody v1.\n');
      final MarkdownDocument next = _engine.parse('# Keep\n\nBody v2.\n')
        ..resolveFacets(MarkdownDocumentFacet.values.toSet());
      final MarkdownDocument rec = reconcileBlockIds(prev, next);
      expect(hasResolvedDocumentHeadingSlugs(rec), isTrue);
      expect(rec.blocks[0].blockId, prev.blocks[0].blockId);
      expect(
        identical(
          rec.blocks[0].contentIdentity,
          prev.blocks[0].contentIdentity,
        ),
        isTrue,
      );
    });

    test('matched prefix and suffix blocks are not hashed', () {
      // Mutation: compare prefix and suffix pairs with the hashing comparison.
      const String v1 = '# Dup\n\n> # Dup\n\nMiddle v1.\n\n## Dup\n\nFooter.\n';
      const String v2 = '# Dup\n\n> # Dup\n\nMiddle v2.\n\n## Dup\n\nFooter.\n';
      final MarkdownDocument prev = _engine.parse(v1);
      final MarkdownDocument next = _engine.parse(v2);
      final (
        MarkdownDocument rec,
        int hashes,
      ) = countBlockContentHashComputations(
        () => reconcileBlockIds(prev, next),
      );
      expect(hashes, lessThanOrEqualTo(2));
      expect(hasCachedBlockContentHash(rec.blocks[0]), isFalse);
      expect(hasCachedBlockContentHash(rec.blocks[4]), isFalse);
      expect(hasResolvedDocumentHeadingSlugs(rec), isFalse);
      expect(rec.toHtml(), next.toHtml());
    });

    test('a same-length middle edit that shifts a suffix slug is caught', () {
      // Mutation: skip the suffix re-verification when the middle holds a
      // heading.
      const MarkdownOptions options = MarkdownOptions(headingSlugs: true);
      final MarkdownDocument prev = _engine.parse(
        '# Dup\n\n# Foo\n\nBody.\n\n## Dup\n',
        options: options,
      );
      final MarkdownDocument next = _engine.parse(
        '# Dup\n\n# Dup\n\nBody.\n\n## Dup\n',
        options: options,
      );
      final MarkdownDocument rec = reconcileBlockIds(prev, next);
      expect(
        <String?>[
          for (final MarkdownBlockNode b in rec.blocks)
            if (b is HeadingNode) b.slug,
        ],
        <String?>['dup', 'dup-1', 'dup-2'],
      );
      expect(rec.toJson(), next.toJson());
    });

    test('an empty document inside a session keeps the id generation', () {
      // Mutation: drop the cachedIdGeneration check on the empty document.
      final MarkdownDocument v1 = _engine.parse('Alpha.\n');
      final MarkdownDocument edited = reconcileBlockIds(
        v1,
        _engine.parse('Alpha.\n'),
      );
      final MarkdownDocument empty = reconcileBlockIds(
        edited,
        _engine.parse(''),
      );
      final MarkdownDocument fresh = reconcileBlockIds(
        empty,
        _engine.parse('Fresh.\n'),
      );
      final Set<String> retired = <String>{
        for (final MarkdownBlockNode b in edited.blocks) b.blockId,
      };
      expect(retired.contains(fresh.blocks.single.blockId), isFalse);
    });

    test('parseIncremental to an empty document keeps the id generation', () {
      // Mutation: drop the cachedIdGeneration check in the empty branch of
      // IncrementalMarkdownParser's full reparse.
      final MarkdownDocument d1 = _engine.parse('Alpha.\n');
      final MarkdownDocument p2 = IncrementalMarkdownParser()
          .parseIncremental('', previousDocument: d1)
          .document;
      expect(cachedIdGeneration(p2), 0);
      final MarkdownDocument p3 = reconcileBlockIds(
        p2,
        _engine.parse('Pasted.\n'),
      );
      expect(p3.blocks.single.blockId, 'inc1-0');
    });
  });
}
