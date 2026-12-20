// A parse of a document's tail, seeded with the link labels and
// abbreviation keys the document defines before the tail, takes the
// definitions a full parse takes there: the 65,536-label and 512-key caps
// count across the whole document, and a key the seed already holds is not
// counted again. Resolved with the whole document's definition tables as
// overrides, the tail gives the blocks a full parse gives there.
import 'dart:typed_data';

import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/block_parser.dart'
    show
        DefinitionKeySeed,
        Phase1Result,
        RawFootnoteDef,
        ReusableNormalizedBlockParser,
        parseBlocks;
import 'package:markdown_engine/src/document.dart' show documentMarkdownLayer;
import 'package:markdown_engine/src/inline_parser.dart'
    show Phase2Result, ReusableBlockInlineResolver, parseInlines;
import 'package:test/test.dart';

/// The parts of a document split at [cut], a final cut after a blank line:
/// the full parse, the prefix's Phase 1, and the tail's Phase 1 seeded with
/// the prefix's link labels and abbreviation keys.
final class _Split {
  _Split(this.doc, this.cut, this.options, {bool seeded = true})
    : full = MarkdownEngine(defaultOptions: options).parse(doc),
      prefix = parseBlocks(doc.substring(0, cut), options) {
    final Phase1Result p = prefix;
    tail = (ReusableNormalizedBlockParser(options)..logAbbreviations = true)
        .parse(
          doc.substring(cut),
          baseOffset: cut,
          baseLine: '\n'.allMatches(doc.substring(0, cut)).length + 1,
          keySeed: seeded
              ? DefinitionKeySeed.fromKeys(
                  linkLabels: p.linkDefinitions.keys,
                  abbreviationKeys: p.abbreviations.keys,
                )
              : null,
        );
  }

  final String doc;
  final int cut;
  final MarkdownOptions options;
  final MarkdownDocument full;
  final Phase1Result prefix;
  late final Phase1Result tail;

  /// The whole document's link definitions: the first definition of a
  /// label wins.
  Map<String, MarkdownLinkDefinition> get links =>
      <String, MarkdownLinkDefinition>{
        ...tail.linkDefinitions,
        ...prefix.linkDefinitions,
      };

  /// The whole document's footnote definitions: the first definition of a
  /// label wins.
  Map<String, RawFootnoteDef> get footnotes => <String, RawFootnoteDef>{
    ...tail.footnoteDefinitions,
    ...prefix.footnoteDefinitions,
  };

  /// The whole document's abbreviations: a key keeps the place of its first
  /// definition and takes the title of its last.
  Map<String, String> get abbreviations => <String, String>{
    ...prefix.abbreviations,
    ...tail.abbreviations,
  };

  String html(List<MarkdownBlockNode> blocks) =>
      HtmlRenderer(options: options).render(blocks);

  /// The full parse's Markdown layer, every block of which lies in the tail
  /// (the prefix holds definitions only) or is the footnote section. A
  /// resolution of a range of a document is not folded (the caller folds
  /// the document it splices), so a tail resolution answers the Markdown
  /// layer, which is the full parse's blocks where the fold found no run.
  List<MarkdownBlockNode> get fullBlocks => documentMarkdownLayer(full);

  /// The HTML of [fullBlocks].
  String get fullHtml {
    for (final MarkdownBlockNode b in fullBlocks) {
      expect(
        b is FootnoteSectionNode || b.span.startOffset >= cut,
        isTrue,
        reason: 'setup: the prefix holds definitions only',
      );
    }
    return html(fullBlocks);
  }

  /// The footnote definitions of [fullBlocks]' footnote section.
  List<FootnoteDefinitionNode> get fullFootnotes {
    final MarkdownBlockNode last = fullBlocks.last;
    return last is FootnoteSectionNode ? last.definitions : full.footnotes;
  }

  /// The tail resolved with the whole document's tables, its bodies before
  /// the tail read from the prefix's source.
  Phase2Result get tailResult => parseInlines(
    tail,
    options,
    linkDefinitionsOverride: links,
    footnoteDefinitionsOverride: footnotes,
    abbreviationsOverride: abbreviations,
    footnoteBodySource: prefix.normalizedSource,
    footnoteBodySourceBase: prefix.baseOffset,
  );

  /// [tailResult] through a reusable resolver.
  Phase2Result get reusableTailResult =>
      ReusableBlockInlineResolver(options).parse(
        tail,
        linkDefinitionsOverride: links,
        footnoteDefinitionsOverride: footnotes,
        abbreviationsOverride: abbreviations,
        footnoteBodySource: prefix.normalizedSource,
        footnoteBodySourceBase: prefix.baseOffset,
      );

  String get tailHtml => html(tailResult.blocks);

  String get reusableTailHtml => html(reusableTailResult.blocks);
}

/// Each reference as its label and span, for a comparison that names them.
List<String> _references(List<MarkdownFootnoteReference> refs) => <String>[
  for (final MarkdownFootnoteReference r in refs)
    '${r.label} ${r.span.startOffset}-${r.span.endOffset} '
        'line ${r.span.startLine}-${r.span.endLine}',
];

String _abbreviationLines(int count) {
  final StringBuffer b = StringBuffer();
  for (int i = 0; i < count; i++) {
    b.write('*[K$i]: t$i\n');
  }
  return b.toString();
}

void main() {
  const MarkdownOptions extended = MarkdownOptions.extended();

  group('abbreviation keys', () {
    // Mutation: the tail parse ignores the seed (its counts start at zero).
    test('a definition past 512 keys before the tail stays text', () {
      final String prefix = '${_abbreviationLines(512)}\n';
      final _Split s = _Split(
        '$prefix*[EXTRA]: late\nEXTRA\n',
        prefix.length,
        extended,
      );
      expect(s.full.abbreviations, hasLength(512));
      expect(s.full.abbreviations.containsKey('EXTRA'), isFalse);
      expect(s.tail.abbreviations, isEmpty);
      expect(s.tailHtml, s.fullHtml);
      expect(s.tailHtml, contains('*[EXTRA]: late'));
      expect(s.reusableTailHtml, s.fullHtml);
    });

    // Mutation: the seed's keys count, but a key it holds is counted again.
    test('a key the seed holds is not counted again below the cap', () {
      final String prefix = '${_abbreviationLines(511)}\n';
      final _Split s = _Split(
        '$prefix*[K0]: again\n\n*[NEW]: n\n\nNEW K0\n',
        prefix.length,
        extended,
      );
      expect(s.full.abbreviations, hasLength(512));
      expect(s.full.abbreviations['K0'], 'again');
      expect(s.full.abbreviations['NEW'], 'n');
      expect(s.tail.abbreviations, <String, String>{'K0': 'again', 'NEW': 'n'});
      expect(s.tailHtml, s.fullHtml);
      expect(s.tailHtml, contains('title="n"'));
      expect(s.reusableTailHtml, s.fullHtml);
    });

    // Mutation: a key the seed holds is taken past the cap.
    test('a key the seed holds stays text at the cap', () {
      final String prefix = '${_abbreviationLines(512)}\n';
      final _Split s = _Split(
        '$prefix*[K0]: again\n\nK0\n',
        prefix.length,
        extended,
      );
      expect(s.full.abbreviations['K0'], 't0');
      expect(s.tail.abbreviations, isEmpty);
      expect(s.tailHtml, s.fullHtml);
      expect(s.tailHtml, contains(']: again'));
      expect(s.tailHtml, isNot(contains('title="again"')));
    });

    test('an unseeded tail parse counts from zero', () {
      final String prefix = '${_abbreviationLines(512)}\n';
      final _Split s = _Split(
        '$prefix*[EXTRA]: late\nEXTRA\n',
        prefix.length,
        extended,
        seeded: false,
      );
      expect(s.tail.abbreviations, <String, String>{'EXTRA': 'late'});
    });
  });

  group('link labels', () {
    // Mutation: the tail parse reads the seed's abbreviation keys only.
    test('a label past 65,536 labels before the tail is not taken', () {
      final MarkdownOptions gfm = MarkdownOptions.gfm(maxInputLength: 1 << 21);
      final StringBuffer b = StringBuffer();
      for (int i = 0; i < 65536; i++) {
        b.write('[l$i]: /u$i\n');
      }
      b.write('\n');
      final String prefix = b.toString();
      final _Split s = _Split(
        '$prefix[extra]: /e\n[l0]: /dup\n\n[extra] [l0] [l65535]\n',
        prefix.length,
        gfm,
      );
      expect(s.full.linkDefinitions, hasLength(65536));
      expect(s.full.linkDefinitions.containsKey('extra'), isFalse);
      expect(s.full.linkDefinitions['l0']!.destination, '/u0');
      // The first definition of a label wins, so the tail takes neither a
      // label past the cap nor one defined before it.
      expect(s.tail.linkDefinitions, isEmpty);
      expect(s.tailHtml, s.fullHtml);
      expect(s.tailHtml, contains('[extra]'));
      expect(s.tailHtml, contains('href="/u0"'));
      expect(s.reusableTailHtml, s.fullHtml);
    });

    test('a label the seed holds is not taken again below the cap', () {
      const String prefix = '[a]: /first\n\n';
      final _Split s = _Split(
        '$prefix[a]: /second\n[b]: /b\n\n[a] [b]\n',
        prefix.length,
        const MarkdownOptions.gfm(),
      );
      expect(s.tail.linkDefinitions.keys, <String>['b']);
      expect(s.tailHtml, s.fullHtml);
      expect(s.tailHtml, contains('href="/first"'));
    });
  });

  group('abbreviation log', () {
    // Mutation: the log is kept only while the definition-list pass runs.
    test('a streaming caller reads every definition the parse took', () {
      const String doc = '*[A]: a1\n\n*[B]: b1\n\nA B\n\n*[A]: a2\n';
      final ReusableNormalizedBlockParser parser =
          ReusableNormalizedBlockParser(
            const MarkdownOptions.extended().copyWith(definitionLists: false),
          )..logAbbreviations = true;
      parser.parse(doc);
      expect(parser.lastAbbreviationLog, <(String, String, int)>[
        ('A', 'a1', 0),
        ('B', 'b1', 10),
        ('A', 'a2', doc.indexOf('*[A]: a2')),
      ]);
    });

    test('a seeded tail logs at document offsets', () {
      const String prefix = '*[A]: a1\n\n';
      final _Split s = _Split(
        '$prefix*[A]: a2\n*[B]: b\n\nA B\n',
        prefix.length,
        extended,
      );
      expect(s.tail.abbreviations, <String, String>{'A': 'a2', 'B': 'b'});
      expect(s.tailHtml, s.fullHtml);
      expect(s.tailHtml, contains('title="a2"'));
    });

    test('a parse that is not asked keeps no log', () {
      final ReusableNormalizedBlockParser parser =
          ReusableNormalizedBlockParser(
            const MarkdownOptions.extended().copyWith(definitionLists: false),
          );
      parser.parse('*[A]: a1\n\nA\n');
      expect(parser.lastAbbreviationLog, isEmpty);
    });

    // Mutation: keep the logged definitions past the omitted rest.
    test('a definition taken back at the omitted rest is not logged', () {
      final ReusableNormalizedBlockParser parser =
          ReusableNormalizedBlockParser(
            const MarkdownOptions(budgets: MarkdownBudgets(maxBlocks: 3)),
          )..logAbbreviations = true;
      final Phase1Result r = parser.parse(
        '*[ABBR]: One\n\nTerm\n: ABBR\n: def2\n\n*[ABBR]: Two\n',
      );
      expect(r.omittedFromOffset, greaterThan(0));
      expect(r.abbreviations, <String, String>{'ABBR': 'One'});
      expect(parser.lastAbbreviationLog, <(String, String, int)>[
        ('ABBR', 'One', 0),
      ]);
    });
  });

  group('footnote table override', () {
    // Mutation: the resolver reads the tail's own footnote table.
    test('a tail citing a footnote defined before it resolves', () {
      for (final MarkdownFootnoteLabelMatching matching
          in MarkdownFootnoteLabelMatching.values) {
        final MarkdownOptions options = extended.copyWith(
          footnoteLabelMatching: matching,
        );
        const String prefix = '[^Note]: body [x]\n\n[x]: /x\n\n';
        final _Split s = _Split(
          '${prefix}Cite [^Note], again [^Note] and [^note].\n',
          prefix.length,
          options,
        );
        expect(s.tail.footnoteDefinitions, isEmpty);
        expect(s.full.footnotes, hasLength(1));
        expect(s.tailHtml, s.fullHtml, reason: '$matching');
        expect(s.tailHtml, contains('href="/x"'), reason: '$matching');
        expect(s.reusableTailHtml, s.fullHtml, reason: '$matching');
      }
    });

    // Mutation: resolve every body against the tail's own source.
    test('a body of more than one line before the tail takes its lines from '
        'the source that holds it', () {
      const String prefix =
          '[^n]: first line\n    second [^zz] line\n    third\n\n'
          '[^u]: uncited\n    body [^ww]\n\n';
      for (final MarkdownOptions options in <MarkdownOptions>[
        extended,
        const MarkdownOptions.github(),
      ]) {
        final _Split s = _Split(
          '${prefix}Cite [^n] and [^m].\n\nMore [^zz].\n\n'
          '[^m]: one\n    two [^yy]\n',
          prefix.length,
          options,
        );
        expect(s.tail.footnoteDefinitions.keys, <String>['m']);
        expect(
          _references(s.full.undefinedFootnoteReferences),
          hasLength(4),
          reason: 'setup: one undefined citation in each body and the tail',
        );
        for (final (String route, Phase2Result r) in <(String, Phase2Result)>[
          ('parseInlines', s.tailResult),
          ('reusable', s.reusableTailResult),
        ]) {
          expect(s.html(r.blocks), s.fullHtml, reason: '$route $options');
          expect(
            _references(r.undefinedFootnoteReferences),
            _references(s.full.undefinedFootnoteReferences),
            reason: '$route $options',
          );
        }
      }
    });

    // Mutation: resolve every body against the tail's own source.
    test('a paragraph split at HTML in a body before the tail takes its '
        'lines from the source that holds it', () {
      const String prefix =
          '[^n]: intro\n\n    a <div>\n    b [^zz]\n    </div> c\n'
          '    d\n\n';
      const MarkdownOptions options = MarkdownOptions.github();
      final _Split s = _Split('${prefix}Cite [^n].\n', prefix.length, options);
      expect(
        s.full.footnotes.single.children.whereType<AlignedBlockNode>(),
        hasLength(1),
        reason: 'setup: the paragraph splits at the div',
      );
      for (final (String route, Phase2Result r) in <(String, Phase2Result)>[
        ('parseInlines', s.tailResult),
        ('reusable', s.reusableTailResult),
      ]) {
        expect(s.html(r.blocks), s.fullHtml, reason: route);
        expect(r.footnotes, s.fullFootnotes, reason: route);
        expect(
          _references(r.undefinedFootnoteReferences),
          _references(s.full.undefinedFootnoteReferences),
          reason: route,
        );
      }
    });

    // Mutation: parseStreaming drops any one of the three overrides.
    test('a streaming tail resolves against the tables it is given', () {
      const String prefix = '[^n]: body\n\n*[A]: abbr\n\n[a]: /a\n\n';
      const String doc = '${prefix}A [a] [^n]\n\nA again [a].\n';
      final MarkdownDocument full = MarkdownEngine(
        defaultOptions: extended,
      ).parse(doc);
      final Phase1Result before = parseBlocks(prefix, extended);
      final ReusableNormalizedBlockParser parser =
          ReusableNormalizedBlockParser(extended)..streamRecording = true;
      final Phase1Result tail = parser.parse(
        doc.substring(prefix.length),
        baseOffset: prefix.length,
        baseLine: 7,
        reportBlockUse: true,
        keySeed: DefinitionKeySeed.fromKeys(
          linkLabels: before.linkDefinitions.keys,
          abbreviationKeys: before.abbreviations.keys,
        ),
      );
      final (
        Phase2Result streamed,
        Int32List _,
      ) = ReusableBlockInlineResolver(extended).parseStreaming(
        tail,
        Int32List(0),
        blockUse: parser.lastBlockUse!,
        linkDefinitionsOverride: <String, MarkdownLinkDefinition>{
          ...tail.linkDefinitions,
          ...before.linkDefinitions,
        },
        footnoteDefinitionsOverride: <String, RawFootnoteDef>{
          ...tail.footnoteDefinitions,
          ...before.footnoteDefinitions,
        },
        abbreviationsOverride: <String, String>{
          ...before.abbreviations,
          ...tail.abbreviations,
        },
      );
      final HtmlRenderer renderer = HtmlRenderer(options: extended);
      final String fullBody = renderer.render(<MarkdownBlockNode>[
        for (final MarkdownBlockNode b in full.blocks)
          if (b is! FootnoteSectionNode) b,
      ]);
      final String html = renderer.render(streamed.blocks);
      expect(html, fullBody);
      expect(html, contains('href="/a"'));
      expect(html, contains('<abbr'));
      expect(html, contains('href="#fn-n"'));
    });

    // Mutation: the reusable resolver keeps the last parse's overrides.
    test('a later reusable parse reads its own tables', () {
      const String prefix = '[^n]: body\n\n*[A]: abbr\n\n[a]: /a\n\n';
      final _Split s = _Split('${prefix}A [a] [^n]\n', prefix.length, extended);
      final ReusableBlockInlineResolver resolver = ReusableBlockInlineResolver(
        extended,
      );
      final String withTables = s.html(
        resolver
            .parse(
              s.tail,
              linkDefinitionsOverride: s.links,
              footnoteDefinitionsOverride: s.footnotes,
              abbreviationsOverride: s.abbreviations,
              footnoteBodySource: s.prefix.normalizedSource,
            )
            .blocks,
      );
      expect(withTables, s.fullHtml);
      final String own = s.html(resolver.parse(s.tail).blocks);
      expect(own, s.html(parseInlines(s.tail, extended).blocks));
      expect(own, isNot(contains('href="/a"')));
      expect(own, isNot(contains('<abbr')));
      expect(own, contains('[^n]'));
    });
  });
}
