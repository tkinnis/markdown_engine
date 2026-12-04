import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine/src/document.dart'
    show
        hasResolvedDocumentHeadingSlugs,
        hasResolvedDocumentOutline,
        hasResolvedDocumentRemoteImages;
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/isolate_parse_io.dart';
import 'package:markdown_engine_flutter/src/isolate_parse_stub.dart'
    as stub
    show parseMarkdownInBackground;

const MarkdownEngine _engine = MarkdownEngine();

const Set<MarkdownDocumentFacet> _slugs = <MarkdownDocumentFacet>{
  MarkdownDocumentFacet.headingSlugs,
};

String _padded(String lead) =>
    '$lead\n\n${'Paragraph line with filler words.\n\n' * 180}';

List<String> _ids(MarkdownDocument doc) => <String>[
  for (final MarkdownBlockNode b in doc.blocks) b.blockId,
];

void main() {
  group('MarkdownDocumentReader without an edit', () {
    test('a short update equals a fresh parse', () async {
      // Mutation: reconcile short updates even when no edit was supplied.
      final MarkdownDocumentReader reader = MarkdownDocumentReader();
      await reader.update('Alpha.\n');
      final MarkdownDocument doc = await reader.update('Top.\n\nAlpha.\n');
      expect(doc, _engine.parse('Top.\n\nAlpha.\n'));
      expect(doc.blocks.first.blockId, 'b-1');
      reader.dispose();
    });

    test('clear ends the edit session', () async {
      // Mutation: keep the edit-session flag across clear.
      final MarkdownDocumentReader reader = MarkdownDocumentReader();
      await reader.update(
        'Alpha.\n',
        edit: const MarkdownTextEdit.lengths(
          startOffset: 0,
          deletedLength: 0,
          insertedLength: 0,
        ),
      );
      reader.clear();
      await reader.update('Alpha.\n');
      final MarkdownDocument doc = await reader.update('Top.\n\nAlpha.\n');
      expect(doc, _engine.parse('Top.\n\nAlpha.\n'));
      reader.dispose();
    });
  });

  group('MarkdownDocumentReader with an edit', () {
    test('a short edit keeps the ids of unchanged blocks', () async {
      // Mutation: parse from scratch instead of incrementally on an edit.
      final MarkdownDocumentReader reader = MarkdownDocumentReader();
      const String v1 = 'Alpha.\n\nBeta.\n';
      const String v2 = 'Top.\n\nAlpha.\n\nBeta.\n';
      final MarkdownDocument first = await reader.update(v1);
      final MarkdownDocument second = await reader.update(
        v2,
        edit: const MarkdownTextEdit.lengths(
          startOffset: 0,
          deletedLength: 0,
          insertedLength: 6,
        ),
      );
      expect(reader.backgroundParseCount, 0);
      expect(second.blocks[1].blockId, first.blocks[0].blockId);
      expect(second.blocks[2].blockId, first.blocks[1].blockId);
      expect(second.toHtml(), _engine.parse(v2).toHtml());
      reader.dispose();
    });

    test('an Undo without an edit reconciles during an edit session', () async {
      // Mutation: skip reconcileBlockIds on a short update after an edit.
      final MarkdownDocumentReader reader = MarkdownDocumentReader();
      const String v1 = 'Alpha.\n\nBeta.\n';
      const String v2 = 'Top.\n\nAlpha.\n\nBeta.\n';
      final MarkdownDocument first = await reader.update(v1);
      await reader.update(
        v2,
        edit: const MarkdownTextEdit.lengths(
          startOffset: 0,
          deletedLength: 0,
          insertedLength: 6,
        ),
      );
      final MarkdownDocument undone = await reader.update(v1);
      expect(_ids(undone), _ids(first));
      expect(undone.toHtml(), first.toHtml());
      reader.dispose();
    });

    test(
      'an edit never splices against a document still being parsed',
      () async {
        // Mutation: drop the !_isParsing check on the incremental base.
        final String doc0 = _padded('# Old Title!!');
        final String doc1 = _padded('# New Title!!');
        final String doc2 = '$doc1!';
        final MarkdownTextEdit tail = MarkdownTextEdit.lengths(
          startOffset: doc1.length,
          deletedLength: 0,
          insertedLength: 1,
        );
        final MarkdownDocumentReader reader = MarkdownDocumentReader();
        await reader.update(doc0);
        final Future<MarkdownDocument> f1 = reader.update(doc1);
        final Future<MarkdownDocument> f2 = reader.update(doc2, edit: tail);
        await Future.wait(<Future<MarkdownDocument>>[f1, f2]);
        expect(reader.lastError, isNull);
        expect(reader.document.outline.first.text, 'New Title!!');
        expect(reader.document.toHtml(), _engine.parse(doc2).toHtml());
        reader.dispose();
      },
    );

    test('an edit never splices after a failed update', () async {
      // Mutation: drop the _lastError == null check on the incremental base.
      final String doc0 = _padded('# Old Title!!');
      final String doc1 = _padded('# New Title!!');
      final String doc2 = '$doc1!';
      final MarkdownTextEdit tail = MarkdownTextEdit.lengths(
        startOffset: doc1.length,
        deletedLength: 0,
        insertedLength: 1,
      );
      final MarkdownDocumentReader reader = MarkdownDocumentReader();
      await reader.update(doc0);
      await reader.update(
        doc1,
        options: const MarkdownOptions(maxInputLength: 100),
      );
      expect(reader.lastError, isNotNull);
      await reader.update(doc2, edit: tail);
      expect(reader.lastError, isNull);
      expect(reader.document.outline.first.text, 'New Title!!');
      expect(reader.document.toHtml(), _engine.parse(doc2).toHtml());
      reader.dispose();
    });
  });

  group('MarkdownDocumentReader edit routing above the threshold', () {
    const String definition = '[ref]: https://example.com/v1\n';
    final String base =
        '${'Paragraph line with filler words.\n\n' * 300}'
        '$definition';

    test('edits route by their reparse plan', () async {
      // Mutations: ignore the edit and route by length; run parseIncremental
      // when plan() is full above the threshold.
      expect(
        base.length,
        greaterThan(MarkdownDocumentReader.defaultSyncThreshold),
      );
      final MarkdownDocumentReader reader = MarkdownDocumentReader();
      final MarkdownDocument first = await reader.update(base);
      expect(reader.backgroundParseCount, 1);
      expect(reader.parseCount, 1);

      // Edit A: a one-character prose edit settles synchronously.
      final String editedA = base.replaceRange(10, 10, 'X');
      final Future<MarkdownDocument> futureA = reader.update(
        editedA,
        edit: const MarkdownTextEdit.lengths(
          startOffset: 10,
          deletedLength: 0,
          insertedLength: 1,
        ),
      );
      expect(reader.isParsing, isFalse);
      expect(reader.document.source, editedA);
      final MarkdownDocument docA = await futureA;
      expect(reader.parseCount, 2);
      expect(reader.backgroundParseCount, 1);
      expect(docA.blocks.last.blockId, first.blocks.last.blockId);
      expect(
        identical(
          docA.blocks.last.contentIdentity,
          first.blocks.last.contentIdentity,
        ),
        isTrue,
      );
      expect(docA.toHtml(), _engine.parse(editedA).toHtml());

      // Edit B: a definition inside the edit window needs a full parse.
      const String tail =
          '[ref]: https://example.com/v2\n\nCitation [^1].\n\n'
          '[^1]: Footnote body.\n';
      final int defStart = editedA.length - definition.length;
      final String editedB = editedA.replaceRange(defStart, null, tail);
      final Future<MarkdownDocument> futureB = reader.update(
        editedB,
        edit: MarkdownTextEdit.lengths(
          startOffset: defStart,
          deletedLength: definition.length,
          insertedLength: tail.length,
        ),
      );
      expect(reader.isParsing, isTrue);
      final MarkdownDocument docB = await futureB;
      expect(reader.backgroundParseCount, 2);
      expect(docB.blocks.first.blockId, docA.blocks.first.blockId);
      expect(docB.toHtml(), _engine.parse(editedB).toHtml());

      // Edit C: existing footnotes need a full parse for any edit.
      final String editedC = editedB.replaceRange(0, 0, 'Y');
      final Future<MarkdownDocument> futureC = reader.update(
        editedC,
        edit: const MarkdownTextEdit.lengths(
          startOffset: 0,
          deletedLength: 0,
          insertedLength: 1,
        ),
      );
      expect(reader.isParsing, isTrue);
      final MarkdownDocument docC = await futureC;
      expect(reader.backgroundParseCount, 3);
      final MarkdownDocument fresh = _engine.parse(editedC);
      expect(docC.toHtml(), fresh.toHtml());
      expect(docC.outline, fresh.outline);
      expect(docC.remoteImageAddresses, fresh.remoteImageAddresses);
      expect(docC.footnotes.length, fresh.footnotes.length);
      expect(
        docC.undefinedFootnoteReferences,
        fresh.undefinedFootnoteReferences,
      );
      expect(docC.blocks.last.blockId, docB.blocks.last.blockId);
      reader.dispose();
    });
  });

  group('MarkdownDocumentReader background parses', () {
    test('a second background parse keeps unchanged block ids', () async {
      // Mutation: assign the background parse without reconcileBlockIds.
      final MarkdownDocumentReader reader = MarkdownDocumentReader(
        syncThreshold: 0,
      );
      final MarkdownDocument first = await reader.update('Alpha.\n\nBeta.\n');
      final MarkdownDocument second = await reader.update(
        'Top.\n\nAlpha.\n\nBeta.\n',
      );
      expect(reader.backgroundParseCount, 2);
      expect(second.blocks[1].blockId, first.blocks[0].blockId);
      expect(second.blocks[2].blockId, first.blocks[1].blockId);
      reader.dispose();
    });

    test('the default reader leaves lazy facets deferred', () async {
      // Mutation: resolve facets when resolveInBackground is empty.
      final MarkdownDocumentReader reader = MarkdownDocumentReader(
        syncThreshold: 0,
      );
      await reader.update('# A\n\n![x](https://example.com/x.png)\n');
      expect(hasResolvedDocumentOutline(reader.document), isFalse);
      expect(hasResolvedDocumentRemoteImages(reader.document), isFalse);
      expect(hasResolvedDocumentHeadingSlugs(reader.document), isFalse);
      reader.dispose();
    });

    test('resolveInBackground resolves exactly the named facets', () async {
      // Mutation: ignore the headingSlugs facet in the background parse.
      final MarkdownDocumentReader reader = MarkdownDocumentReader(
        syncThreshold: 0,
        resolveInBackground: _slugs,
      );
      await reader.update(
        '# Dup\n\n## Dup\n\n![x](https://example.com/x.png)\n',
      );
      await reader.update('# Dup\n\n## Dup\n\nChanged.\n');
      expect(hasResolvedDocumentHeadingSlugs(reader.document), isTrue);
      expect(hasResolvedDocumentOutline(reader.document), isFalse);
      expect(hasResolvedDocumentRemoteImages(reader.document), isFalse);
      reader.dispose();
    });

    test('a short parse promoted to a background parse resolves slugs', () async {
      // Mutation: keep the unresolved short parse when the next parse resolved.
      final MarkdownDocumentReader reader = MarkdownDocumentReader(
        syncThreshold: 40,
        resolveInBackground: _slugs,
      );
      await reader.update('# Intro\n\nShort.\n');
      expect(hasResolvedDocumentHeadingSlugs(reader.document), isFalse);
      await reader.update('# Intro\n\n${'Filler ' * 40}\n');
      expect(reader.backgroundParseCount, 1);
      expect(hasResolvedDocumentHeadingSlugs(reader.document), isTrue);
      reader.dispose();
    });

    test('the facet set is copied and unmodifiable', () {
      // Mutation: keep the caller's mutable set.
      final Set<MarkdownDocumentFacet> mine = <MarkdownDocumentFacet>{
        MarkdownDocumentFacet.outline,
      };
      final MarkdownDocumentReader reader = MarkdownDocumentReader(
        resolveInBackground: mine,
      );
      mine.add(MarkdownDocumentFacet.headingSlugs);
      expect(reader.resolveInBackground, <MarkdownDocumentFacet>{
        MarkdownDocumentFacet.outline,
      });
      expect(
        () =>
            reader.resolveInBackground.add(MarkdownDocumentFacet.headingSlugs),
        throwsUnsupportedError,
      );
      expect(MarkdownDocumentReader().resolveInBackground, isEmpty);
      reader.dispose();
    });
  });

  group('background parse functions', () {
    test('the spawn fallback resolves the named facets', () async {
      // Mutation: omit resolveFacets in the IsolateSpawnException fallback.
      final MarkdownDocument doc = await parseMarkdownWithIsolateRunner(
        _engine,
        '# Dup\n\n## Dup\n',
        _engine.defaultOptions,
        resolveInBackground: _slugs,
        runIsolate: (MarkdownDocument Function() _) =>
            throw IsolateSpawnException('no isolate'),
      );
      expect(hasResolvedDocumentHeadingSlugs(doc), isTrue);
      expect(hasResolvedDocumentOutline(doc), isFalse);
    });

    test('the stub parser resolves the named facets only', () async {
      // Mutation: omit resolveFacets in the stub parser.
      final MarkdownDocument none = await stub.parseMarkdownInBackground(
        _engine,
        '# Dup\n\n## Dup\n',
        _engine.defaultOptions,
      );
      final MarkdownDocument slugs = await stub.parseMarkdownInBackground(
        _engine,
        '# Dup\n\n## Dup\n',
        _engine.defaultOptions,
        resolveInBackground: _slugs,
      );
      expect(hasResolvedDocumentHeadingSlugs(none), isFalse);
      expect(hasResolvedDocumentHeadingSlugs(slugs), isTrue);
      expect(hasResolvedDocumentOutline(slugs), isFalse);
    });
  });
}
