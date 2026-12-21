import 'dart:convert';
import 'dart:io';

import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/document.dart' show createFrozenDocument;
import 'package:markdown_engine/src/incremental.dart' show fellBackToFullParse;
import 'package:markdown_engine/src/streaming.dart'
    show debugHasClearedUndefinedFootnoteBuckets;
import 'package:test/test.dart';

import '../../../tool/src/default_options_golden.dart';
import '../../../tool/src/public_api_extractor.dart';
import 'support/repo_root.dart';

Map<String, String> _loadPackageLibSources(String libDirPath) {
  final Directory libDir = Directory(libDirPath);
  final String root = libDir.path.replaceAll(r'\', '/');
  final Map<String, String> sources = <String, String>{};
  for (final FileSystemEntity entity in libDir.listSync(recursive: true)) {
    if (entity is! File || !entity.path.endsWith('.dart')) {
      continue;
    }
    final String norm = entity.path.replaceAll(r'\', '/');
    final String rel = norm.startsWith('$root/')
        ? norm.substring(root.length + 1)
        : norm;
    sources[rel] = entity.readAsStringSync();
  }
  return sources;
}

List<int> _lineStartsOf(String normalizedSource) {
  final List<int> starts = <int>[0];
  for (int i = 0; i < normalizedSource.length; i++) {
    if (normalizedSource.codeUnitAt(i) == 0x0A) {
      starts.add(i + 1);
    }
  }
  return starts;
}

int _lineNumberAtOffset(List<int> lineStarts, int offset) {
  int lo = 0;
  int hi = lineStarts.length - 1;
  while (lo < hi) {
    final int mid = (lo + hi + 1) >> 1;
    if (lineStarts[mid] <= offset) {
      lo = mid;
    } else {
      hi = mid - 1;
    }
  }
  return lo + 1;
}

/// Oracle asserting every entry of
/// [MarkdownDocument.undefinedFootnoteReferences] is in strictly ascending
/// source order, slices back to `'[^' + ref.label + ']'` in [normalizedSource],
/// and agrees with the 1-based line index.
void _assertUndefinedRefOracle(
  MarkdownDocument doc,
  String normalizedSource, {
  String context = '',
}) {
  final List<MarkdownFootnoteReference> refs = doc.undefinedFootnoteReferences;
  final List<int> lineStarts = _lineStartsOf(normalizedSource);
  for (int i = 0; i < refs.length; i++) {
    final MarkdownFootnoteReference ref = refs[i];
    final SourceSpan span = ref.span;
    expect(
      span.startOffset,
      greaterThanOrEqualTo(0),
      reason: '$context ref[$i] startOffset negative: $ref',
    );
    expect(
      span.endOffset,
      lessThanOrEqualTo(normalizedSource.length),
      reason: '$context ref[$i] endOffset past EOF: $ref',
    );
    expect(
      span.startOffset,
      lessThan(span.endOffset),
      reason: '$context ref[$i] empty span: $ref',
    );
    if (i > 0) {
      expect(
        span.startOffset,
        greaterThanOrEqualTo(refs[i - 1].span.endOffset),
        reason:
            '$context refs out of ascending order: ${refs[i - 1]} then $ref',
      );
    }
    expect(
      normalizedSource.substring(span.startOffset, span.endOffset),
      equals('[^${ref.label}]'),
      reason: '$context ref[$i] slice mismatch: $ref',
    );
    final int expectedStartLine = _lineNumberAtOffset(
      lineStarts,
      span.startOffset,
    );
    final int expectedEndLine = _lineNumberAtOffset(
      lineStarts,
      span.endOffset - 1,
    );
    expect(
      span.startLine,
      equals(expectedStartLine),
      reason: '$context ref[$i] startLine mismatch: $ref',
    );
    expect(
      span.endLine,
      equals(expectedEndLine),
      reason: '$context ref[$i] endLine mismatch: $ref',
    );
  }
}

final class _SeededRng {
  _SeededRng(int seed) : _state = seed & 0x7FFFFFFF {
    if (_state == 0) {
      _state = 1;
    }
  }

  int _state;

  int nextInt(int max) {
    _state = (_state * 48271) % 2147483647;
    return _state % max;
  }
}

void main() {
  const MarkdownEngine defaultEngine = MarkdownEngine();
  const MarkdownOptions githubSlugOptions = MarkdownOptions(
    headingSlugStyle: MarkdownSlugStyle.github,
  );
  const MarkdownOptions normalizedFootnoteOptions = MarkdownOptions(
    footnoteLabelMatching: MarkdownFootnoteLabelMatching.normalized,
  );
  const MarkdownOptions combinedGithubOptions = MarkdownOptions(
    headingSlugStyle: MarkdownSlugStyle.github,
    footnoteLabelMatching: MarkdownFootnoteLabelMatching.normalized,
  );

  group('Test 1: MarkdownSlugStyle.github vs .engine & corpus fixtures', () {
    test(
      'direct slugifyHeadingText and HeadingSlugGenerator follow .engine and .github rules',
      () {
        // Corpus fixtures: heading-slug-strasse, heading-slug-emoji,
        // heading-slug-tab, heading-slug-underscore-and-spaces,
        // heading-slug-empty, heading-slug-duplicate-dedup,
        // outline-nested-headings-quotes-lists.
        // Mutation: use caseFold instead of toLowerCase() for .github, convert
        // '\t' or '\n' to '-', trim spaces after stripping emoji, collapse '--',
        // return 'section' on empty, or drop style in HeadingSlugGenerator.clone().
        expect(slugifyHeadingText('Straße'), equals('strasse'));
        expect(
          slugifyHeadingText('Straße', style: MarkdownSlugStyle.github),
          equals('straße'),
        );
        expect(slugifyHeadingText('STRAẞE'), equals('strasse'));
        expect(
          slugifyHeadingText('STRAẞE', style: MarkdownSlugStyle.github),
          equals('straße'),
        );
        expect(
          slugifyHeadingText('😀 Emoji', style: MarkdownSlugStyle.github),
          equals('-emoji'),
        );
        expect(slugifyHeadingText('Tab\there'), equals('tab-here'));
        expect(
          slugifyHeadingText('Tab\there', style: MarkdownSlugStyle.github),
          equals('tabhere'),
        );
        expect(
          slugifyHeadingText('Uber_uns', style: MarkdownSlugStyle.github),
          equals('uber_uns'),
        );
        expect(
          slugifyHeadingText('Two  Spaces', style: MarkdownSlugStyle.github),
          equals('two--spaces'),
        );
        expect(
          slugifyHeadingText('Title\nLine 2', style: MarkdownSlugStyle.github),
          equals('titleline-2'),
        );
        expect(slugifyHeadingText(''), equals('section'));
        expect(
          slugifyHeadingText('', style: MarkdownSlugStyle.github),
          equals(''),
        );
        expect(slugifyHeadingText('😀'), equals('section'));
        expect(
          slugifyHeadingText('😀', style: MarkdownSlugStyle.github),
          equals(''),
        );
        expect(
          slugifyHeadingText('***', style: MarkdownSlugStyle.github),
          equals(''),
        );

        final HeadingSlugGenerator gen = HeadingSlugGenerator(
          style: MarkdownSlugStyle.github,
        );
        expect(gen.style, equals(MarkdownSlugStyle.github));
        expect(gen.generate('Straße'), equals('straße'));
        expect(gen.generate('😀'), equals(''));
        final HeadingSlugGenerator cloned = gen.clone();
        expect(cloned.style, equals(MarkdownSlugStyle.github));
        expect(cloned.generate('Straße'), equals('straße-1'));
        expect(cloned.generate('Tab\there'), equals('tabhere'));
        expect(cloned.generate('***'), equals('-1'));
        expect(gen.generate('***'), equals('-1'));
      },
    );

    test(
      'document heading slugs and outline match GitHub rules across empty, duplicate, setext, and nested headings',
      () {
        // Mutation: omit options.headingSlugStyle in HeadingSlugBatch,
        // ast_walkers.dart, or outline extraction.
        final MarkdownDocument emptyDocGithub = defaultEngine.parse(
          '#\n\n## 😀\n\n### ***\n',
          options: githubSlugOptions,
        );
        expect(
          emptyDocGithub.outline.map((MarkdownOutlineItem i) => i.slug),
          equals(<String>['', '-1', '-2']),
        );
        final MarkdownDocument emptyDocEngine = defaultEngine.parse(
          '#\n\n## 😀\n\n### ***\n',
        );
        expect(
          emptyDocEngine.outline.map((MarkdownOutlineItem i) => i.slug),
          equals(<String>['section', 'section-1', 'section-2']),
        );

        final MarkdownDocument collisionDoc = defaultEngine.parse(
          '# -1\n\n## \n\n### 😀\n',
          options: githubSlugOptions,
        );
        expect(
          collisionDoc.outline.map((MarkdownOutlineItem i) => i.slug),
          equals(<String>['-1', '', '-2']),
        );

        final MarkdownDocument dupDoc = defaultEngine.parse(
          '# Dup\n\n### Dup-1\n\n## Dup\n\n#### Dup\n',
          options: githubSlugOptions,
        );
        expect(
          dupDoc.outline.map((MarkdownOutlineItem i) => i.slug),
          equals(<String>['dup', 'dup-1', 'dup-2', 'dup-3']),
        );

        final MarkdownDocument miscDoc = defaultEngine.parse(
          '# Straße\n\n# STRAẞE\n\n# 😀 Emoji\n\n# Tab\there\n\n'
          '# Uber_uns\n\n## Two  Spaces\n\nTitle\nLine 2\n===\n\n'
          '> ## Heading Inside Blockquote\n\n'
          '- ### Heading Inside List Item\n',
          options: githubSlugOptions,
        );
        expect(
          miscDoc.outline.map((MarkdownOutlineItem i) => i.slug),
          equals(<String>[
            'straße',
            'straße-1',
            '-emoji',
            'tabhere',
            'uber_uns',
            'two--spaces',
            'titleline-2',
            'heading-inside-blockquote',
            'heading-inside-list-item',
          ]),
        );

        // `headingSlugs: false` keeps explicit heading IDs in the outline and
        // falls back to `options.headingSlugStyle` whenever a heading carries
        // `slug == null`, both at top level and nested inside containers.
        final MarkdownDocument noSlugsDoc = defaultEngine.parse(
          '# Straße {#s1}\n',
          options: const MarkdownOptions(
            headingSlugs: false,
            headingSlugStyle: MarkdownSlugStyle.github,
          ),
        );
        expect(noSlugsDoc.outline.single.slug, equals('s1'));

        const MarkdownOptions fallbackGithubOptions = MarkdownOptions(
          headingSlugs: false,
          headingSlugStyle: MarkdownSlugStyle.github,
        );
        const HeadingNode nullSlugHeading = HeadingNode(
          blockId: 'h1',
          level: 1,
          text: 'Straße',
          explicitId: 's1',
        );
        final MarkdownDocument topLevelNullSlugDoc = createFrozenDocument(
          source: '# Straße {#s1}\n',
          options: fallbackGithubOptions,
          blocks: const <MarkdownBlockNode>[nullSlugHeading],
          headingCount: 1,
          omittedFrom: null,
        );
        expect(topLevelNullSlugDoc.outline.single.slug, equals('straße'));

        final MarkdownDocument nestedNullSlugDoc = createFrozenDocument(
          source: '> # Straße {#s1}\n',
          options: fallbackGithubOptions,
          blocks: const <MarkdownBlockNode>[
            BlockQuoteNode(
              blockId: 'bq1',
              children: <MarkdownBlockNode>[nullSlugHeading],
            ),
          ],
          headingCount: 1,
          omittedFrom: null,
        );
        expect(nestedNullSlugDoc.outline.single.slug, equals('straße'));
      },
    );
  });

  group('GitHub slugs read no image alt text and a shortcode by its name', () {
    const MarkdownOptions github = MarkdownOptions.github();
    const MarkdownEngine engine = MarkdownEngine(defaultOptions: github);
    List<String?> slugs(MarkdownDocument d) =>
        d.outline.map((MarkdownOutlineItem i) => i.slug).toList();

    // GitHub's file view: `Heading with an image <img alt="Blue">` takes
    // `heading-with-an-image-`, and `... and :rocket:` takes `...-and-rocket`
    // while a literal 🚀 adds nothing. Mutations: write an image's alt text
    // in `githubHeadingSlugTextOf` (the image cases red); keep the heading's
    // inlines after the emoji pass in place of before it (the shortcode
    // cases red); leave the HTML heading on its plain text (the `<h2>` case
    // red).
    test('a full parse slugs the text GitHub reads', () {
      const String source =
          '### Heading with an image ![Blue](showcase/blue.png)\n\n'
          '### a [link](https://example.org) and :rocket:\n\n'
          '# Literal 🚀 rocket\n\n'
          '<h2>Go :rocket: <img alt="Blue" src="b.png"></h2>\n\n'
          '## Raw <img alt="Blue" src="b.png"> :tada:\n\n'
          '- ## [![Blue](b.png) link](u) *:rocket:*\n';
      final MarkdownDocument doc = engine.parse(source);
      expect(slugs(doc), <String>[
        'heading-with-an-image-',
        'a-link-and-rocket',
        'literal--rocket',
        'go-rocket-',
        'raw--tada',
        '-link-rocket',
      ]);
      final String html = doc.toHtml();
      expect(html, contains('id="user-content-heading-with-an-image-"'));
      expect(html, contains('id="user-content-a-link-and-rocket"'));
      // The drawn text keeps the alt text and the emoji.
      expect(doc.outline.first.text, 'Heading with an image Blue');
      expect(doc.outline[1].text, 'a link and 🚀');
    });

    // The engine style slugs the heading's text, alt text and the drawn
    // emoji included. Mutation: compute the slug text under every style.
    test('the engine style slugs the drawn text', () {
      final MarkdownDocument doc = const MarkdownEngine().parse(
        '# Pic ![a](b) :rocket:\n',
        options: const MarkdownOptions(emoji: true),
      );
      expect(slugs(doc), <String>['pic-a-']);
    });

    // GitHub has no smart punctuation, so a GitHub slug reads the text as
    // written. Mutation: keep the slug source only for the emoji pass (the
    // en dash is removed and the slug is `a--b`).
    test('a GitHub slug reads text before smart punctuation', () {
      final MarkdownDocument doc = const MarkdownEngine().parse(
        '# a -- b\n',
        options: const MarkdownOptions(
          smartPunctuation: true,
          headingSlugStyle: MarkdownSlugStyle.github,
        ),
      );
      expect(doc.outline.single.text, 'a \u2013 b');
      expect(slugs(doc), <String>['a----b']);
    });

    // Mutation: leave the slug text out of the slug walks the stream replays
    // (the streamed slugs differ).
    test('an edit and a stream slug as the full parse does', () {
      const String before = '# Go :rocket:\n\n# Go\n\n# Go rocket\n';
      const String after = '# Go 🚀\n\n# Go\n\n# Go rocket\n';
      final MarkdownDocument base = engine.parse(before);
      expect(slugs(base), <String>['go-rocket', 'go', 'go-rocket-1']);
      final IncrementalParseResult edited =
          IncrementalMarkdownParser(engine: engine).parseIncremental(
            after,
            previousDocument: base,
            edit: const MarkdownTextEdit(
              startOffset: 5,
              oldEndOffset: 13,
              newEndOffset: 7,
            ),
          );
      expect(slugs(edited.document), slugs(engine.parse(after)));
      expect(slugs(edited.document), <String>['go-', 'go', 'go-rocket']);
      // The drawn text is the same, the slug base is not, so the slugs after
      // the edited heading move: the heading whose slug moved from
      // `go-rocket-1` to `go-rocket` is new content.
      expect(edited.document.blocks.first.toPlainText(), 'Go 🚀');
      expect(
        identical(
          edited.document.blocks.last.contentIdentity,
          base.blocks.last.contentIdentity,
        ),
        isFalse,
      );
      final IncrementalParseResult back =
          IncrementalMarkdownParser(engine: engine).parseIncremental(
            before,
            previousDocument: edited.document,
            edit: const MarkdownTextEdit(
              startOffset: 5,
              oldEndOffset: 7,
              newEndOffset: 13,
            ),
          );
      expect(slugs(back.document), slugs(base));

      const String streamed =
          '# A ![x](y)\n\n# A\n\n- # B :tada:\n- # B tada\n\n# A x\n';
      final MarkdownDocument full = engine.parse(streamed);
      expect(slugs(full), <String>['a-', 'a', 'b-tada', 'b-tada-1', 'a-x']);
      for (int size = 1; size <= 4; size++) {
        final StreamingMarkdownController stream = StreamingMarkdownController(
          engine: engine,
          options: github,
        );
        for (int i = 0; i < streamed.length; i += size) {
          final int end = i + size > streamed.length
              ? streamed.length
              : i + size;
          stream.append(streamed.substring(i, end));
          expect(
            stream.currentDocument.outline,
            engine.parse(stream.buffer).outline,
            reason: 'size $size at $end',
          );
        }
        expect(stream.finish().outline, full.outline, reason: 'size $size');
      }

      // A footnote body's heading slugs after the main-body headings a run
      // holds open, which seed it by their slug text.
      const String footnote = '[^n]: # Go rocket\n\nref[^n]\n\n# Go :rocket:\n';
      List<String?> ids(MarkdownDocument doc) => RegExp(
        r'<h1 id="([^"]*)"',
      ).allMatches(doc.toHtml()).map((RegExpMatch m) => m.group(1)).toList();
      expect(ids(engine.parse(footnote)), <String>[
        'user-content-go-rocket',
        'user-content-go-rocket-1',
      ]);
      for (int size = 1; size <= 4; size++) {
        final StreamingMarkdownController stream = StreamingMarkdownController(
          engine: engine,
          options: github,
        );
        for (int i = 0; i < footnote.length; i += size) {
          final int end = i + size > footnote.length
              ? footnote.length
              : i + size;
          stream.append(footnote.substring(i, end));
          expect(
            ids(stream.currentDocument),
            ids(engine.parse(stream.buffer)),
            reason: 'size $size at $end',
          );
        }
        expect(
          ids(stream.finish()),
          ids(engine.parse(footnote)),
          reason: 'size $size',
        );
      }
    });
  });

  group('Test 2: Slug parity across full, streaming, and parseIncremental', () {
    test(
      'streaming chunks, frozen list items, replaceText, finish(), and parseIncremental match full parse under .github',
      () {
        // Corpus fixtures: heading-slug-strasse, heading-slug-empty,
        // heading-slug-duplicate-dedup, outline-nested-headings-quotes-lists.
        // Mutation: omit gen.style in HeadingSlugBatch.resolveAll()
        // (settledSlugBaseMemo) or omit options.headingSlugStyle in
        // recomputeSlugsAndOutline.
        const String source =
            '# Straße\n\n- # 😀\n- ## 😀\n- ### Tab\there\n\n# Straße\n';
        const MarkdownEngine engine = MarkdownEngine(
          defaultOptions: githubSlugOptions,
        );
        final StreamingMarkdownController stream = StreamingMarkdownController(
          engine: engine,
          options: githubSlugOptions,
        );

        for (int chunkSize = 1; chunkSize <= 3; chunkSize++) {
          stream.reset();
          for (int i = 0; i < source.length; i += chunkSize) {
            final int end = i + chunkSize > source.length
                ? source.length
                : i + chunkSize;
            stream.append(source.substring(i, end));
            final MarkdownDocument expected = engine.parse(stream.buffer);
            expect(
              stream.currentDocument.outline,
              equals(expected.outline),
              reason: 'chunkSize=$chunkSize at offset=$end',
            );
          }
          final MarkdownDocument finished = stream.finish();
          final MarkdownDocument full = engine.parse(source);
          expect(finished.outline, equals(full.outline));
          expect(
            finished.outline.map((MarkdownOutlineItem i) => i.slug),
            equals(<String>['straße', '', '-1', 'tabhere', 'straße-1']),
          );
        }

        // replaceText preserving settled prefix.
        final String replacedSource =
            '# Straße\n\n- # 😀\n- ## 😀\n- ### Tab\there\n\n# Straße\n\n## Straße\n';
        final MarkdownDocument replacedDoc = stream.replaceText(replacedSource);
        expect(
          replacedDoc.outline,
          equals(engine.parse(replacedSource).outline),
        );

        // Incremental insert and delete of `# Straße` at top recomputes slugs
        // with MarkdownSlugStyle.github.
        final IncrementalMarkdownParser inc = IncrementalMarkdownParser(
          engine: engine,
        );
        final MarkdownDocument baseDoc = engine.parse(source);
        const String inserted = '# Straße\n\n$source';
        final IncrementalParseResult afterInsert = inc.parseIncremental(
          inserted,
          previousDocument: baseDoc,
          edit: const MarkdownTextEdit(
            startOffset: 0,
            oldEndOffset: 0,
            newEndOffset: 10,
          ),
        );
        expect(
          afterInsert.document.outline,
          equals(engine.parse(inserted).outline),
        );
        expect(
          afterInsert.document.outline.map((MarkdownOutlineItem i) => i.slug),
          equals(<String>[
            'straße',
            'straße-1',
            '',
            '-1',
            'tabhere',
            'straße-2',
          ]),
        );

        final IncrementalParseResult afterDelete = inc.parseIncremental(
          source,
          previousDocument: afterInsert.document,
          edit: const MarkdownTextEdit(
            startOffset: 0,
            oldEndOffset: 10,
            newEndOffset: 0,
          ),
        );
        expect(
          afterDelete.document.outline,
          equals(engine.parse(source).outline),
        );
      },
    );
  });

  group(
    'Test 3: MarkdownFootnoteLabelMatching.normalized vs .exact & bang-preceded citations',
    () {
      test(
        'matches case-folded labels, bang-preceded citations, and preserves first-definition-wins',
        () {
          // Corpus fixture: footnote-case-insensitive-label.
          // Mutation: keep raw case-sensitive key in block_parser.dart or
          // _registerFootnoteRef, fail to normalize in _tryHandleBang, or let
          // duplicate `[^NOTE]:` overwrite `[^note]:`.
          const String src =
              'Citation with uppercase initial[^Note] and all-caps[^NOTE] '
              'and bang![^Note] and German[^Straße].\n\n'
              '[^note]: Lowercase.\n'
              '[^STRASSE]: Sharp.\n'
              '[^NOTE]: Duplicate ignored.\n';

          final MarkdownDocument exactDoc = defaultEngine.parse(src);
          expect(
            exactDoc.undefinedFootnoteReferences.map(
              (MarkdownFootnoteReference r) => r.label,
            ),
            equals(<String>['Note', 'Note', 'Straße']),
          );
          expect(exactDoc.footnotes.length, equals(3));

          final MarkdownDocument normDoc = defaultEngine.parse(
            src,
            options: normalizedFootnoteOptions,
          );
          expect(normDoc.undefinedFootnoteReferences, isEmpty);
          expect(normDoc.footnotes.length, equals(2));
          expect(normDoc.footnotes[0].label, equals('note'));
          expect(normDoc.footnotes[0].index, equals(1));
          expect(normDoc.footnotes[0].referenceCount, equals(3));
          expect(
            normDoc.footnotes[0].children.single.toPlainText(),
            equals('Lowercase.'),
          );
          expect(normDoc.footnotes[1].label, equals('strasse'));
          expect(normDoc.footnotes[1].index, equals(2));
          expect(normDoc.footnotes[1].referenceCount, equals(1));
          expect(
            normDoc.footnotes[1].children.single.toPlainText(),
            equals('Sharp.'),
          );

          final ParagraphNode para = normDoc.blocks[0] as ParagraphNode;
          final List<FootnoteRefNode> refs = para.children
              .whereType<FootnoteRefNode>()
              .toList();
          expect(refs.length, equals(4));
          expect(refs[0].label, equals('note'));
          expect(refs[0].occurrenceIndex, equals(1));
          expect(refs[1].label, equals('note'));
          expect(refs[1].occurrenceIndex, equals(2));
          expect(refs[2].label, equals('note'));
          expect(refs[2].occurrenceIndex, equals(3));
          expect(refs[3].label, equals('strasse'));
          expect(refs[3].occurrenceIndex, equals(1));

          // Verify HTML uses canonical `#fn-note` / `#fnref-note` anchors.
          final String html = normDoc.toHtml();
          expect(html, contains('href="#fn-note"'));
          expect(html, contains('id="fn-note"'));
          expect(html, contains('id="fnref-note-3"'));
          expect(html, isNot(contains('Duplicate ignored')));
        },
      );
    },
  );

  group(
    'Test 4: undefinedFootnoteReferences exact spans, order, and exclusion rules',
    () {
      test(
        'records exact span on simple undefined footnote and omits from toJson()',
        () {
          // Corpus fixture: footnote-undefined-reference.
          // Mutation: omit undefinedFootnoteReferences collection, alter HTML,
          // or emit undefinedFootnoteReferences into toJson().
          const String src =
              'Paragraph citing an undefined footnote[^nope] inline.';
          final MarkdownDocument doc = defaultEngine.parse(src);
          expect(
            doc.toHtml(),
            equals(
              '<p>Paragraph citing an undefined footnote[^nope] inline.</p>\n',
            ),
          );
          expect(doc.undefinedFootnoteReferences, hasLength(1));
          final MarkdownFootnoteReference ref =
              doc.undefinedFootnoteReferences.single;
          expect(ref.label, equals('nope'));
          expect(
            ref.span,
            equals(
              const SourceSpan(
                startOffset: 38,
                endOffset: 45,
                startLine: 1,
                endLine: 1,
              ),
            ),
          );
          _assertUndefinedRefOracle(doc, src);
          expect(
            doc.toJson().containsKey('undefinedFootnoteReferences'),
            isFalse,
          );
        },
      );

      test(
        'excludes disabled footnotes, code, math, HTML, escapes, invalid syntax, and resolved links/images',
        () {
          // Mutation: collect when footnotes: false, record inside code/math/HTML,
          // ignore escapes/backticks, or record resolved links/images.
          final MarkdownDocument disabled = defaultEngine.parse(
            'Text [^nope].',
            options: const MarkdownOptions(footnotes: false),
          );
          expect(disabled.undefinedFootnoteReferences, isEmpty);

          final List<String> negativeCases = <String>[
            '`[^code]`',
            r'$[^math]$',
            '```\n[^fence]\n```',
            '<!-- [^html] -->',
            '<span data-x="[^attr]">ok</span>',
            r'\[^esc]',
            r'[\^esc]',
            r'[^a\]b]',
            '[^a`]b`]',
            '[^]',
            '[^a b]',
            '[^a[b]',
            '[^link](https://example.com)',
            '![^img](https://example.com/a.png)',
            '[ref]: https://example.com\n\n[^nope][ref]',
            '[ ^ref ]: https://example.com\n\n[^ref]',
            '${'[' * 64}[^nope](https://example.com)',
            '${'[' * 64}[^a\\]b]',
            '${'[' * 64}[^a`]b`]',
          ];
          for (final String input in negativeCases) {
            final MarkdownDocument doc = defaultEngine.parse(input);
            expect(
              doc.undefinedFootnoteReferences,
              isEmpty,
              reason: 'expected no undefined refs for: $input',
            );
          }
        },
      );

      test(
        'computes exact spans across all block/inline constructs, whitespace trims, BOM, and CRLF',
        () {
          // Mutation: misread RawTable header line after [ref]:, fail to strip
          // list/task/footnote markers before table pipes, mishandle `\\|` vs
          // `\\\|` backslash parity, trim non-final paragraph lines with
          // two-space hard breaks, measure ATX headings against raw lineEnd
          // instead of trailing-trimmed end, ignore leading/trailing
          // Dart-trim whitespace lines (\f/\v/\u00A0) on
          // definition-list terms or definitions, fail on dlsub / *[ABBR]: /
          // code-span suffix collisions / <details> / <figure>, gate
          // _finalizeUndefinedFootnoteRefs sort on rawFootnotes.isNotEmpty,
          // scan depth-capped labels without scanner escape/code-span handling,
          // or drop depth-capped `'[' * 64 + '[^nope]'`.
          final List<(String, List<String>)> cases = <(String, List<String>)>[
            ('[ref]: https://example.com\n\n[^ref]', <String>['ref']),
            ('# Head [^h] ### {#id}', <String>['h']),
            ('# # [^h2] #', <String>['h2']),
            (
              '[ref]: https://example.com\nSetext [^sh] {#id}\n===',
              <String>['sh'],
            ),
            ('> Quote [^q]', <String>['q']),
            ('> [!NOTE]\n> Alert [^a]', <String>['a']),
            ('- [x] Task [^l]', <String>['l']),
            ('> `start foo [^u]\n> end`\n> foo [^u]\n', <String>['u']),
            ('| `[^c]` | cell \\| [^t] |\n| --- | --- |\n', <String>['t']),
            (
              '[ref]: https://example.com\n| h [^u1] |\n| --- |\n| r [^u2] |\n',
              <String>['u1', 'u2'],
            ),
            ('- | a | b [^u] |\n  | --- | --- |\n', <String>['u']),
            ('| a \\\\| b [^u] |\n| --- | --- |\n', <String>['u']),
            ('| a \\\\\\| b [^u] |\n| --- |\n', <String>['u']),
            ('Term\n:   First\n\n    Line A\n    Line B [^u]\n', <String>['u']),
            ('foo [^u]\n: foo [^u]\n', <String>['u', 'u']),
            ('*[ABBR]: foo [^u]\nfoo [^u]\n', <String>['u']),
            (
              'Line 1 [^u1]\n*[ABBR]: mid [^u]\nLine 3 [^u2]\n',
              <String>['u1', 'u2'],
            ),
            (
              '<details data-x="S [^d]"><summary>S [^d]</summary>\n\nBody\n</details>\n',
              <String>['d'],
            ),
            (
              '<figure>\n\n```\nCap [^u]\n```\n\n<figcaption>Cap [^u]</figcaption>\n</figure>\n',
              <String>['u'],
            ),
            (
              '<figure>\n\nBody [^u1]\n\n<figcaption>Cap [^u2]</figcaption>\n</figure>\n',
              <String>['u1', 'u2'],
            ),
            ('[outer [^in]](https://example.com)', <String>['in']),
            ('![alt [^in]](https://example.com/a.png)', <String>['in']),
            ('Bang![^b]', <String>['b']),
            ('${'[' * 64}[^nope]', <String>['nope']),
            ('${'[' * 64}[^a\\\\b]', <String>[r'a\\b']),
            ('${'[' * 64}[^a`b]', <String>['a`b']),
            ('[^u]: [^inner]\n', <String>['inner']),
            // Paragraphs with two-space hard breaks on earlier lines.
            ('[^u]  \nLine 2', <String>['u']),
            ('Line 1 [^u]  \nLine 2', <String>['u']),
            // Indented definition-list ATX heading with trailing spaces.
            ('Term\n:   Def\n\n    # Head [^u]   \n', <String>['u']),
            // Definition-list follow-up `:` paragraphs with stripped *[ABBR]: lines and bare `:` lines.
            (
              'Term\n: def 1\n\n: def 2 [^u1]\n*[CSS]: Styles\n',
              <String>['u1'],
            ),
            ('*[ABBR]: x\nTerm\n:\nContinuation [^u]\n', <String>['u']),
            // Definition-list terms and definitions with \f, \v, and U+00A0 lines.
            ('Term [^u]\n\f\n: Def\n', <String>['u']),
            ('\f\n*[ABBR]: x\nTerm [^u]\n: Def\n', <String>['u']),
            ('Term [^u]\n\v\n: Def\n', <String>['u']),
            (
              '\u00A0\nTerm [^u]\u00A0\n\u00A0\n: Def [^d]\n\v\n',
              <String>['u', 'd'],
            ),
            (
              '\v\n*[ABBR]: x\nTerm [^u]\f\n\u00A0\n: Def [^d]\v\n',
              <String>['u', 'd'],
            ),
            // Leading U+FEFF BOM: all offsets shift +1 while lines stay unchanged.
            ('\uFEFFPara [^u]\n', <String>['u']),
            ('\uFEFF# Head [^u]   \n', <String>['u']),
            ('\uFEFF| h [^u1] |\n| --- |\n| r [^u2] |\n', <String>['u1', 'u2']),
          ];

          for (final (String src, List<String> expectedLabels) in cases) {
            final MarkdownDocument doc = defaultEngine.parse(src);
            expect(
              doc.undefinedFootnoteReferences.map(
                (MarkdownFootnoteReference r) => r.label,
              ),
              equals(expectedLabels),
              reason: 'labels mismatch for: $src',
            );
            _assertUndefinedRefOracle(doc, src, context: 'input=$src');
          }

          // Exact coordinate spot-checks on hard-break, definition-list, and BOM inputs.
          expect(
            defaultEngine
                .parse('[ref]: https://example.com\n\n[^ref]')
                .undefinedFootnoteReferences
                .single
                .span,
            equals(
              const SourceSpan(
                startOffset: 28,
                endOffset: 34,
                startLine: 3,
                endLine: 3,
              ),
            ),
          );
          expect(
            defaultEngine
                .parse('[^u]  \nLine 2')
                .undefinedFootnoteReferences
                .single
                .span,
            equals(
              const SourceSpan(
                startOffset: 0,
                endOffset: 4,
                startLine: 1,
                endLine: 1,
              ),
            ),
          );
          expect(
            defaultEngine
                .parse('Line 1 [^u]  \nLine 2')
                .undefinedFootnoteReferences
                .single
                .span,
            equals(
              const SourceSpan(
                startOffset: 7,
                endOffset: 11,
                startLine: 1,
                endLine: 1,
              ),
            ),
          );
          expect(
            defaultEngine
                .parse('Term\n:   Def\n\n    # Head [^u]   \n')
                .undefinedFootnoteReferences
                .single
                .span,
            equals(
              const SourceSpan(
                startOffset: 25,
                endOffset: 29,
                startLine: 4,
                endLine: 4,
              ),
            ),
          );
          expect(
            defaultEngine
                .parse('Term\n: def 1\n\n: def 2 [^u1]\n*[CSS]: Styles\n')
                .undefinedFootnoteReferences
                .single
                .span,
            equals(
              const SourceSpan(
                startOffset: 22,
                endOffset: 27,
                startLine: 4,
                endLine: 4,
              ),
            ),
          );
          expect(
            defaultEngine
                .parse('*[ABBR]: x\nTerm\n:\nContinuation [^u]\n')
                .undefinedFootnoteReferences
                .single
                .span,
            equals(
              const SourceSpan(
                startOffset: 31,
                endOffset: 35,
                startLine: 4,
                endLine: 4,
              ),
            ),
          );
          expect(
            defaultEngine
                .parse('Term [^u]\n\f\n: Def\n')
                .undefinedFootnoteReferences
                .single
                .span,
            equals(
              const SourceSpan(
                startOffset: 5,
                endOffset: 9,
                startLine: 1,
                endLine: 1,
              ),
            ),
          );
          expect(
            defaultEngine
                .parse('\f\n*[ABBR]: x\nTerm [^u]\n: Def\n')
                .undefinedFootnoteReferences
                .single
                .span,
            equals(
              const SourceSpan(
                startOffset: 18,
                endOffset: 22,
                startLine: 3,
                endLine: 3,
              ),
            ),
          );
          expect(
            defaultEngine
                .parse('\u00A0\nTerm [^u]\u00A0\n\u00A0\n: Def [^d]\n\v\n')
                .undefinedFootnoteReferences
                .map((MarkdownFootnoteReference r) => r.span)
                .toList(),
            equals(const <SourceSpan>[
              SourceSpan(
                startOffset: 7,
                endOffset: 11,
                startLine: 2,
                endLine: 2,
              ),
              SourceSpan(
                startOffset: 21,
                endOffset: 25,
                startLine: 4,
                endLine: 4,
              ),
            ]),
          );

          // Leading BOM shifts span offsets by +1 relative to BOM-free input.
          const String noBom = 'Para [^u]\n';
          const String withBom = '\uFEFF$noBom';
          final SourceSpan spanNoBom = defaultEngine
              .parse(noBom)
              .undefinedFootnoteReferences
              .single
              .span;
          final SourceSpan spanWithBom = defaultEngine
              .parse(withBom)
              .undefinedFootnoteReferences
              .single
              .span;
          expect(spanWithBom.startOffset, equals(spanNoBom.startOffset + 1));
          expect(spanWithBom.endOffset, equals(spanNoBom.endOffset + 1));
          expect(spanWithBom.startLine, equals(spanNoBom.startLine));

          // CRLF sourceOffsetOf maps normalized span offsets to raw CRLF offsets.
          const String crlfSource = 'Line 1\r\nCite [^u].\r\n';
          final MarkdownDocument crlfDoc = defaultEngine.parse(crlfSource);
          final MarkdownFootnoteReference crlfRef =
              crlfDoc.undefinedFootnoteReferences.single;
          expect(crlfRef.span.startLine, equals(2));
          final int rawStart = crlfDoc.sourceOffsetOf(crlfRef.span.startOffset);
          final int rawEnd = crlfDoc.sourceOffsetOf(crlfRef.span.endOffset);
          expect(crlfSource.substring(rawStart, rawEnd), equals('[^u]'));
        },
      );
    },
  );

  group('Test 5: Incremental maintenance of undefinedFootnoteReferences', () {
    test(
      'convergence splice preserves prefix, updates dirty, shifts suffix, handles zero-def <figure>, and updates on definition add/remove',
      () {
        // Corpus fixtures: footnote-undefined-reference,
        // footnote-case-insensitive-label.
        // Mutation: omit suffix span shift in _spliceUndefinedFootnotes,
        // corrupt binary search on unsorted <figure> prevUndefined, omit
        // undefinedFootnoteReferences in _fullReparseWithWindow /
        // _rewrapUnchangedDocument / replaceDocumentBlocks, or keep stale
        // contentIdentity when a definition is added/removed.
        final StringBuffer buf = StringBuffer();
        buf.writeln('Paragraph 1 citing [^u1].\n');
        buf.writeln(
          '<figure>\n\nBody [^uf1]\n\n<figcaption>Cap [^uf2]</figcaption>\n</figure>\n',
        );
        for (int i = 2; i <= 19; i++) {
          if (i == 10) {
            buf.writeln('Paragraph 10 citing [^u2].\n');
          } else {
            buf.writeln('Paragraph $i plain text.\n');
          }
        }
        buf.writeln('Paragraph 20 citing [^u3].\n');
        final String initial = buf.toString();

        final IncrementalMarkdownParser parser = IncrementalMarkdownParser(
          engine: const MarkdownEngine(
            defaultOptions: normalizedFootnoteOptions,
          ),
        );
        final MarkdownEngine normEngine = const MarkdownEngine(
          defaultOptions: normalizedFootnoteOptions,
        );
        final MarkdownDocument doc0 = normEngine.parse(initial);
        expect(
          doc0.undefinedFootnoteReferences.map(
            (MarkdownFootnoteReference r) => r.label,
          ),
          equals(<String>['u1', 'uf1', 'uf2', 'u2', 'u3']),
        );
        _assertUndefinedRefOracle(doc0, initial);

        // Edit paragraph 10 adding a second undefined reference and a newline
        // so both offsetDelta and lineDelta are non-zero.
        const String target10 = 'Paragraph 10 citing [^u2].';
        const String replacement10 =
            'Paragraph 10 citing [^u2] and [^u2b]\nnew line.';
        final int idx10 = initial.indexOf(target10);
        final String edited1 = initial.replaceRange(
          idx10,
          idx10 + target10.length,
          replacement10,
        );
        final MarkdownTextEdit edit1 = MarkdownTextEdit(
          startOffset: idx10,
          oldEndOffset: idx10 + target10.length,
          newEndOffset: idx10 + replacement10.length,
        );
        expect(
          parser.plan(doc0, edited1, edit: edit1),
          equals(MarkdownReparsePlan.incremental),
        );
        final IncrementalParseResult res1 = parser.parseIncremental(
          edited1,
          previousDocument: doc0,
          edit: edit1,
        );
        expect(fellBackToFullParse(res1), isFalse);
        expect(res1.reusedBlockCount, greaterThan(0));
        final MarkdownDocument full1 = normEngine.parse(edited1);
        expect(
          res1.document.undefinedFootnoteReferences,
          equals(full1.undefinedFootnoteReferences),
        );
        _assertUndefinedRefOracle(res1.document, edited1);
        // Prefix ref u1 is unchanged; suffix ref u3 shifted by (offsetDelta, +1 line).
        expect(
          res1.document.undefinedFootnoteReferences.first,
          equals(doc0.undefinedFootnoteReferences.first),
        );
        final int offsetDelta = replacement10.length - target10.length;
        expect(
          res1.document.undefinedFootnoteReferences.last.span,
          equals(
            doc0.undefinedFootnoteReferences.last.span.shift(offsetDelta, 1),
          ),
        );

        // Unchanged rewrap preserves undefinedFootnoteReferences.
        final IncrementalParseResult rewrap = parser.parseIncremental(
          edited1,
          previousDocument: res1.document,
        );
        expect(
          rewrap.document.undefinedFootnoteReferences,
          equals(res1.document.undefinedFootnoteReferences),
        );

        // Append definitions incrementally (window fallback): `[^u1]:` and
        // normalized `[^U2]:` resolve `[^u1]` and `[^u2]`, updating both
        // undefinedFootnoteReferences and paragraph contentIdentity.
        final Object para1IdentityBefore =
            res1.document.blocks[0].contentIdentity;
        const String defsSuffix = '\n[^u1]: Now defined.\n[^U2]: Normalized.\n';
        final String edited2 = '$edited1$defsSuffix';
        final IncrementalParseResult res2 = parser.parseIncremental(
          edited2,
          previousDocument: res1.document,
          edit: MarkdownTextEdit(
            startOffset: edited1.length,
            oldEndOffset: edited1.length,
            newEndOffset: edited2.length,
          ),
        );
        final MarkdownDocument full2 = normEngine.parse(edited2);
        expect(
          res2.document.undefinedFootnoteReferences,
          equals(full2.undefinedFootnoteReferences),
        );
        expect(
          res2.document.undefinedFootnoteReferences.map(
            (MarkdownFootnoteReference r) => r.label,
          ),
          equals(<String>['uf1', 'uf2', 'u2b', 'u3']),
        );
        expect(
          identical(
            res2.document.blocks[0].contentIdentity,
            para1IdentityBefore,
          ),
          isFalse,
        );

        // Remove definitions -> `[^u1]` and `[^u2]` become undefined again.
        final IncrementalParseResult res3 = parser.parseIncremental(
          edited1,
          previousDocument: res2.document,
          edit: MarkdownTextEdit(
            startOffset: edited1.length,
            oldEndOffset: edited2.length,
            newEndOffset: edited1.length,
          ),
        );
        expect(
          res3.document.undefinedFootnoteReferences,
          equals(full1.undefinedFootnoteReferences),
        );

        // Delete all undefined refs -> returns empty list.
        final String cleaned = edited1
            .replaceAll('[^u1]', 'u1')
            .replaceAll('[^uf1]', 'uf1')
            .replaceAll('[^uf2]', 'uf2')
            .replaceAll('[^u2]', 'u2')
            .replaceAll('[^u2b]', 'u2b')
            .replaceAll('[^u3]', 'u3');
        final IncrementalParseResult resClean = parser.parseIncremental(
          cleaned,
          previousDocument: res3.document,
        );
        expect(resClean.document.undefinedFootnoteReferences, isEmpty);
      },
    );
  });

  group(
    'Test 6: Streaming parity of undefinedFootnoteReferences across all paths',
    () {
      test(
        'matches full parse across settled blocks, frozen list items, fast paths, replaceText, finish(), post-finish append, late def, and reset() reuse',
        () {
          // Corpus fixture: footnote-undefined-reference.
          // Mutation: drop the cell maps on resolveTableRow(..., reset:
          // false), prune _activeUndefinedFootnotes on firstNlIdx == 0, omit
          // sort in parseStreaming, leave stale _activeUndefinedFootnotes in
          // _reparseTailColdFallback, or leave non-null empty lists after
          // reset()/replaceText('').
          final StreamingMarkdownController stream =
              StreamingMarkdownController(engine: defaultEngine);

          final List<String> chunks = <String>[
            'Lead ',
            '[^u1]',
            '\n\n',
            '- item1 [^u2]\n- [x] item2 ',
            'more [^u3]',
            '\n\n> quote [^u4]',
            ' extra [^u4b]',
            '\n\n| a |\n|---|\n| row ',
            'x [^u5a]\n| y [^u5b]',
            '\n',
            '\n\n<figure>\n\nBody [^u6]\n\n<figcaption>Cap [^u7]</figcaption>\n</figure>',
          ];

          for (int i = 0; i < chunks.length; i++) {
            stream.append(chunks[i]);
            final MarkdownDocument expected = defaultEngine.parse(
              stream.buffer,
            );
            expect(
              stream.currentDocument.undefinedFootnoteReferences,
              equals(expected.undefinedFootnoteReferences),
              reason: 'chunk $i (${chunks[i]})',
            );
            _assertUndefinedRefOracle(
              stream.currentDocument,
              stream.buffer,
              context: 'stream chunk $i',
            );
          }

          // replaceText keeping settled prefix.
          final String replaced = '${stream.buffer}\n\nReplaced [^uR]';
          final MarkdownDocument replacedDoc = stream.replaceText(replaced);
          expect(
            replacedDoc.undefinedFootnoteReferences,
            equals(defaultEngine.parse(replaced).undefinedFootnoteReferences),
          );
          _assertUndefinedRefOracle(
            replacedDoc,
            replaced,
            context: 'replaceText',
          );

          // finish() and post-finish append().
          final MarkdownDocument finished = stream.finish();
          expect(
            finished.undefinedFootnoteReferences,
            equals(defaultEngine.parse(replaced).undefinedFootnoteReferences),
          );
          stream.append(' tail [^u8]');
          expect(
            stream.currentDocument.undefinedFootnoteReferences,
            equals(
              defaultEngine.parse(stream.buffer).undefinedFootnoteReferences,
            ),
          );
          _assertUndefinedRefOracle(
            stream.currentDocument,
            stream.buffer,
            context: 'post-finish append',
          );

          // Late definition resolves `[^u1]`.
          stream.append('\n\n[^u1]: Late def.\n');
          final MarkdownDocument afterLateDef = stream.currentDocument;
          expect(
            afterLateDef.undefinedFootnoteReferences,
            equals(
              defaultEngine.parse(stream.buffer).undefinedFootnoteReferences,
            ),
          );
          expect(
            afterLateDef.undefinedFootnoteReferences.any(
              (MarkdownFootnoteReference r) => r.label == 'u1',
            ),
            isFalse,
          );

          // Reuse after reset() and replaceText('') clears internal buckets to
          // null / const empty without leaving stale or empty mutable lists.
          stream.reset();
          expect(stream.currentDocument.undefinedFootnoteReferences, isEmpty);
          expect(debugHasClearedUndefinedFootnoteBuckets(stream), isTrue);

          stream.append('Settled [^s1]\n\n- item1 [^ol1]\n- item2 [^ol2]\n');
          expect(debugHasClearedUndefinedFootnoteBuckets(stream), isFalse);
          stream.reset();
          expect(stream.currentDocument.undefinedFootnoteReferences, isEmpty);
          expect(debugHasClearedUndefinedFootnoteBuckets(stream), isTrue);

          stream.append('Plain prose ');
          stream.append('without refs.\n\nSecond paragraph.');
          expect(stream.currentDocument.undefinedFootnoteReferences, isEmpty);
          expect(debugHasClearedUndefinedFootnoteBuckets(stream), isTrue);
          expect(stream.finish().undefinedFootnoteReferences, isEmpty);
          expect(debugHasClearedUndefinedFootnoteBuckets(stream), isTrue);

          stream.append('Temp [^stale]\n\nTail');
          expect(
            stream.currentDocument.undefinedFootnoteReferences,
            hasLength(1),
          );
          stream.append('\n\n- item1 [^ol1]\n- item2 [^ol2]\n');
          expect(debugHasClearedUndefinedFootnoteBuckets(stream), isFalse);
          stream.replaceText('');
          expect(stream.currentDocument.undefinedFootnoteReferences, isEmpty);
          expect(debugHasClearedUndefinedFootnoteBuckets(stream), isTrue);
          stream.append('Clean again.');
          expect(stream.currentDocument.undefinedFootnoteReferences, isEmpty);
          expect(debugHasClearedUndefinedFootnoteBuckets(stream), isTrue);
        },
      );
    },
  );

  group('Test 7: 0.2.1 default-options HTML golden & public API diff gates', () {
    test(
      'default MarkdownOptions() HTML is byte-identical across full corpus and API diff has 0 breaking changes',
      () {
        // Mutation: alter default MarkdownOptions() HTML output or break a
        // 0.2.1 public symbol / expose unapproved shiftSpan on
        // MarkdownFootnoteReference.
        final String root = repoRoot;
        expect(verifyDefaultOptionsGolden(workspaceRoot: root), isEmpty);

        final Map<String, Object?> baselineJson =
            jsonDecode(
                  File('$root/tool/api_baseline_0.2.1.json').readAsStringSync(),
                )
                as Map<String, Object?>;
        final Map<String, Object?> baselinePackages =
            baselineJson['packages'] as Map<String, Object?>;
        final PackageApiSnapshot coreBaseline = PackageApiSnapshot.fromJson(
          baselinePackages['markdown_engine'] as Map<String, Object?>,
        );
        final PackageApiSnapshot flutterBaseline = PackageApiSnapshot.fromJson(
          baselinePackages['markdown_engine_flutter'] as Map<String, Object?>,
        );

        final Map<String, String> liveCoreSources = _loadPackageLibSources(
          '$root/packages/markdown_engine/lib',
        );
        final Map<String, String> liveFlutterSources = _loadPackageLibSources(
          '$root/packages/markdown_engine_flutter/lib',
        );
        final PackageApiSnapshot liveCore = extractPackageApiFromSources(
          packageName: 'markdown_engine',
          version: 'current',
          sources: liveCoreSources,
          entryKey: 'markdown_engine.dart',
        );
        final PackageApiSnapshot liveFlutter = extractPackageApiFromSources(
          packageName: 'markdown_engine_flutter',
          version: 'current',
          sources: liveFlutterSources,
          entryKey: 'markdown_engine_flutter.dart',
          externalPackageSources: <String, Map<String, String>>{
            'markdown_engine': liveCoreSources,
          },
        );

        expect(diffPackageApi(coreBaseline, liveCore).breakingChanges, isEmpty);
        expect(
          diffPackageApi(flutterBaseline, liveFlutter).breakingChanges,
          isEmpty,
        );
        expect(
          liveCore.enums['MarkdownSlugStyle'],
          equals(<String>['engine', 'github']),
        );
        expect(
          liveCore.enums['MarkdownFootnoteLabelMatching'],
          equals(<String>['exact', 'normalized']),
        );
        expect(
          liveCore.classes.containsKey('MarkdownFootnoteReference'),
          isTrue,
        );
        expect(
          liveCore.classes['MarkdownFootnoteReference']!.methods.containsKey(
            'shiftSpan',
          ),
          isFalse,
        );
        expect(
          liveFlutter.reExports,
          containsAll(<String>[
            'MarkdownFootnoteLabelMatching',
            'MarkdownFootnoteReference',
            'MarkdownSlugStyle',
          ]),
        );
      },
    );
  });

  group('Test 8: Seeded generator span oracle', () {
    test(
      'every undefinedFootnoteReferences span slices back to raw token and agrees with line index across parse, parseIncremental, and streaming',
      () {
        // Mutation: break any span formula across paragraphs (two-space /
        // backslash hard breaks, trailing spaces/tabs, \f/\v/\u00A0 whitespace
        // lines), link reference definitions, *[ABBR]: lines, definition lists
        // (terms/defs with \f/\v/\u00A0 lines, `:` follow-ups, and 4-space
        // continuations), ATX headings (trailing spaces / closing #s), setext
        // headings, tables with escaped pipes, block quotes, list and task
        // items, <details>, <figure>, footnote definitions, or leading U+FEFF;
        // or break incremental splicing or streaming bucketing.
        final List<String> fragments = <String>[
          'Para [^u1]  \nLine 2 [^u2]   ',
          'Hard break [^u3]\\\nNext line [^u4]\t  ',
          '   Indented [^u5] \t \n  Tail [^u6]  ',
          '[r1]: https://example.com/1\nAfter ref [^u7]  \nLine 2 [^u8]   ',
          '*[CSS]: Cascading Style Sheets\nUses CSS [^u9]   ',
          'Lead [^u10]  \n*[HTML]: HyperText\nAfter abbr [^u11]\t',
          'Term [^u12]  \nLine 2 [^u13]\n:   Def one [^u14]   \n:   Def two [^u15]',
          'Term [^u16]\n:   First [^u17]\n\n    # Dlsub Head [^u18] ###   \n\n    Line A [^u19]  \n    Line B [^u20]   ',
          'Term\n: def 1 [^u21]\n\n: def 2 [^u22]   \n*[ABBR]: Expansion',
          '*[TAG]: Tag\nTerm [^u23]\n:\nContinuation [^u24]  ',
          '# ATX [^u25] ###   ',
          '## ATX id [^u26] {#my-id} ##\t ',
          'Setext [^u27]  \nLine 2 [^u28] {#setext-id}   \n===',
          '| h1 \\| [^u29] | h2 [^u30] |\n| --- | --- |\n| a \\\\| b [^u31] |',
          '| col \\\\\\| [^u32] |\n| --- |\n| row \\| [^u33] |\t',
          '- | a | b [^u34] |\n  | --- | --- |\n  | c | d [^u35] |',
          '> Quote [^u36]  \n> Line 2 [^u37]   ',
          '> [!NOTE]\n> Alert [^u38]  \n> Body [^u39]',
          '- Item 1 [^u40]  \n- [x] Task [^u41]   \n- [ ] Open [^u42]',
          '<details data-x="S [^u43]"><summary>Sum [^u44]</summary>\n\nBody [^u45]  \n</details>',
          '<figure>\n\nBody [^u46]  \n\n<figcaption>Cap [^u47]</figcaption>\n</figure>',
          '<figure><figcaption>Inline [^u48]</figcaption></figure>   ',
          '[^defA]: Footnote body [^u49]  \n    Second line [^u50]',
          'Cite defined [^defA] and [^DEFA] and missing [^u51]  ',
          'Term [^u52]\f\n\f\n:   Def ff [^u53]\v\n\u00A0',
          '\f\n*[WS]: Whitespace\nTerm [^u54]\u00A0\n\v\n:   Def [^u55]\f',
          '\u00A0Para [^u56]\v\n\f\nTail [^u57]\u00A0  ',
        ];

        const List<int> seeds = <int>[
          1,
          7,
          19,
          42,
          73,
          101,
          256,
          512,
          999,
          1337,
        ];
        final List<MarkdownOptions> optionSets = <MarkdownOptions>[
          const MarkdownOptions(),
          combinedGithubOptions,
        ];

        for (int o = 0; o < optionSets.length; o++) {
          final MarkdownOptions opts = optionSets[o];
          final MarkdownEngine engine = MarkdownEngine(defaultOptions: opts);
          final IncrementalMarkdownParser inc = IncrementalMarkdownParser(
            engine: engine,
          );

          for (final int seed in seeds) {
            final _SeededRng rng = _SeededRng(seed * 31 + o * 17);
            final bool withBom = rng.nextInt(2) == 1;
            final int fragCount = 4 + rng.nextInt(5);
            final List<String> chosen = <String>[
              for (int k = 0; k < fragCount; k++)
                fragments[rng.nextInt(fragments.length)],
            ];
            String source =
                '${withBom ? '\uFEFF' : ''}${chosen.join('\n\n')}\n';

            // 1. Direct full parse oracle.
            MarkdownDocument doc = engine.parse(source);
            _assertUndefinedRefOracle(
              doc,
              source,
              context: 'parse opt=$o seed=$seed bom=$withBom',
            );

            // 2. Random incremental edits oracle.
            for (int step = 0; step < 5; step++) {
              final int op = rng.nextInt(3);
              final String nextSource;
              final MarkdownTextEdit edit;
              if (op == 0) {
                // Insert a fragment at a random line boundary.
                final List<int> starts = _lineStartsOf(source);
                final int insertAt = starts[rng.nextInt(starts.length)];
                final String ins =
                    '\n${fragments[rng.nextInt(fragments.length)]}\n\n';
                nextSource = source.replaceRange(insertAt, insertAt, ins);
                edit = MarkdownTextEdit(
                  startOffset: insertAt,
                  oldEndOffset: insertAt,
                  newEndOffset: insertAt + ins.length,
                );
              } else if (op == 1 && source.length > 40) {
                // Delete a line range.
                final List<int> starts = _lineStartsOf(source);
                final int a = rng.nextInt(starts.length);
                final int b = a + 1 + rng.nextInt(starts.length - a);
                final int delStart = starts[a];
                final int delEnd = b < starts.length
                    ? starts[b]
                    : source.length;
                nextSource = source.replaceRange(delStart, delEnd, '');
                edit = MarkdownTextEdit(
                  startOffset: delStart,
                  oldEndOffset: delEnd,
                  newEndOffset: delStart,
                );
              } else {
                // Replace a single line with a random fragment.
                final List<int> starts = _lineStartsOf(source);
                final int a = rng.nextInt(starts.length);
                final int repStart = starts[a];
                final int repEnd = a + 1 < starts.length
                    ? starts[a + 1]
                    : source.length;
                final String rep =
                    '${fragments[rng.nextInt(fragments.length)]}\n';
                nextSource = source.replaceRange(repStart, repEnd, rep);
                edit = MarkdownTextEdit(
                  startOffset: repStart,
                  oldEndOffset: repEnd,
                  newEndOffset: repStart + rep.length,
                );
              }

              final IncrementalParseResult incRes = inc.parseIncremental(
                nextSource,
                previousDocument: doc,
                edit: edit,
              );
              final MarkdownDocument fullDoc = engine.parse(nextSource);
              expect(
                incRes.document.undefinedFootnoteReferences,
                equals(fullDoc.undefinedFootnoteReferences),
                reason: 'incremental opt=$o seed=$seed step=$step',
              );
              _assertUndefinedRefOracle(
                incRes.document,
                nextSource,
                context: 'incremental opt=$o seed=$seed step=$step',
              );
              doc = incRes.document;
              source = nextSource;
            }

            // 3. Streaming in random chunk sizes oracle.
            final StreamingMarkdownController stream =
                StreamingMarkdownController(engine: engine, options: opts);
            int pos = 0;
            int chunkIdx = 0;
            while (pos < source.length) {
              final int stepSize = 1 + rng.nextInt(23);
              final int end = pos + stepSize > source.length
                  ? source.length
                  : pos + stepSize;
              stream.append(source.substring(pos, end));
              final MarkdownDocument expectedStreamDoc = engine.parse(
                stream.buffer,
              );
              expect(
                stream.currentDocument.undefinedFootnoteReferences,
                equals(expectedStreamDoc.undefinedFootnoteReferences),
                reason: 'stream opt=$o seed=$seed chunk=$chunkIdx end=$end',
              );
              _assertUndefinedRefOracle(
                stream.currentDocument,
                stream.buffer,
                context: 'stream opt=$o seed=$seed chunk=$chunkIdx',
              );
              pos = end;
              chunkIdx++;
            }
            final MarkdownDocument finished = stream.finish();
            expect(
              finished.undefinedFootnoteReferences,
              equals(doc.undefinedFootnoteReferences),
              reason: 'stream finish opt=$o seed=$seed',
            );
            _assertUndefinedRefOracle(
              finished,
              source,
              context: 'stream finish opt=$o seed=$seed',
            );
          }
        }
      },
    );
  });

  group('heading slugs in runs', () {
    const MarkdownOptions github = MarkdownOptions.github();
    const MarkdownEngine engine = MarkdownEngine(defaultOptions: github);

    List<String> idsOf(MarkdownDocument doc) => <String>[
      for (final RegExpMatch m in RegExp(
        r'<h[1-6] id="([^"]+)"',
      ).allMatches(doc.toHtml()))
        m[1]!,
    ];

    List<String> outlineOf(MarkdownDocument doc) => <String>[
      for (final MarkdownOutlineItem item in doc.outline)
        '${item.text}#${item.slug}',
    ];

    // A heading a run converts from raw HTML takes its slug in the fold
    // layer's order with the headings around it, and a Markdown heading a
    // run holds in a table cell is in the outline, in a full parse, a
    // stream fed line by line and finished, and an edit above the run.
    // Mutations: leave the fold layer's slugs as the run's conversion gave
    // them (red: two headings share the id `a`); leave the slugs of the
    // stream's published or finished folded blocks as the conversion gave
    // them (red, each: the stream's ids differ from the full parse's); mark
    // a group of a run holding headings
    // only by the headings it converted (red: the cell's heading leaves the
    // outline).
    test(
      'a run\'s headings take their slugs and outline in document order',
      () {
        for (final (String source, List<String> outline)
            in <(String, List<String>)>[
              ('# A\n\n<b>\n\n<h2>A</h2>\n\nText.\n', <String>['A#a', 'A#a-1']),
              (
                '# A\n\n<div>\n\n<h2>A</h2>\n\n## A\n',
                <String>['A#a', 'A#a-1', 'A#a-2'],
              ),
              (
                '# A\n\n<table><tr><td>\n\n## A\n\n</td></tr></table>\n',
                <String>['A#a', 'A#a-1'],
              ),
            ]) {
          final MarkdownDocument full = engine.parse(source);
          expect(outlineOf(full), outline, reason: source);
          expect(idsOf(full), <String>[
            for (final String item in outline)
              'user-content-${item.split('#').last}',
          ], reason: source);

          final StreamingMarkdownController controller =
              StreamingMarkdownController(engine: engine, options: github);
          for (final RegExpMatch line in RegExp(
            r'[^\n]*\n',
          ).allMatches(source)) {
            controller.append(line[0]!);
            final MarkdownDocument published = controller.currentDocument;
            final MarkdownDocument parsed = engine.parse(controller.buffer);
            expect(idsOf(published), idsOf(parsed), reason: controller.buffer);
            expect(
              outlineOf(published),
              outlineOf(parsed),
              reason: controller.buffer,
            );
          }
          final MarkdownDocument finished = controller.finish();
          expect(idsOf(finished), idsOf(full), reason: source);
          expect(outlineOf(finished), outline, reason: source);

          const IncrementalMarkdownParser incremental =
              IncrementalMarkdownParser();
          final String body = source.substring(5);
          final IncrementalParseResult first = incremental.parseIncremental(
            body,
            options: github,
          );
          final IncrementalParseResult edited = incremental.parseIncremental(
            source,
            options: github,
            previousResult: first,
            edit: const MarkdownTextEdit(
              startOffset: 0,
              oldEndOffset: 0,
              newEndOffset: 5,
            ),
          );
          expect(idsOf(edited.document), idsOf(full), reason: source);
          expect(outlineOf(edited.document), outline, reason: source);
        }
      },
    );
  });
}
