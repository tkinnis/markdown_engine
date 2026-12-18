// A stream's definition table answers each label by its kind's own rule
// across the settled and provisional layers, and reports the labels whose
// answer a tail parse changed; the dependency index names the units that
// read each label; the budget prefix holds the token and expanded-byte
// totals before each settled block and says where a change of a run's use
// reaches a later block.
//
// The table is driven the way a stream drives it: each tail is parsed by
// Phase 1 seeded with the table's settled layer, its definitions replace
// the provisional layer, and a settle moves the definitions below the cut
// into the settled layer. Its views equal the definition tables of a full
// parse of the same text.
import 'dart:math';
import 'dart:typed_data';

import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/block_parser.dart'
    show
        DefinitionKeySeed,
        Phase1Result,
        RawFootnoteDef,
        RawParagraph,
        ReusableNormalizedBlockParser,
        parseBlocks;
import 'package:markdown_engine/src/inline_parser.dart'
    show
        Phase2Result,
        ReusableBlockInlineResolver,
        streamBlockRecordStride,
        streamBytesAfterSlot,
        streamRawBlockSlot,
        streamTokensAfterSlot;
import 'package:markdown_engine/src/resolution_log.dart';
import 'package:markdown_engine/src/stream_definitions.dart';
import 'package:test/test.dart';

const MarkdownOptions _gfm = MarkdownOptions.gfm();
const MarkdownOptions _extended = MarkdownOptions.extended();

/// A stream of [text] as the table sees it: each [step] parses the tail
/// from the last settle to an end offset, seeded with the table's settled
/// layer, and replaces the provisional layer with its definitions.
final class _Stream {
  _Stream(this.text, this.options);

  final String text;
  final MarkdownOptions options;
  final StreamDefinitionTable table = StreamDefinitionTable();

  /// Where the settled layer ends and the tail starts.
  int tailStart = 0;

  /// The end of the text the last step parsed.
  int parsedEnd = 0;

  /// The tail's Phase 1 of the last step.
  late Phase1Result tail;

  /// Parses the tail through [end] (the whole text by default) and returns
  /// the changes; [seeded] false parses it as if no definition came
  /// before, and [settleAt] then moves the definitions before that offset
  /// into the settled layer.
  StreamDefinitionChanges step([int? end, int? settleAt, bool seeded = true]) {
    final int to = end ?? text.length;
    final ReusableNormalizedBlockParser parser = ReusableNormalizedBlockParser(
      options,
    )..logAbbreviations = true;
    tail = parser.parse(
      text.substring(tailStart, to),
      baseOffset: tailStart,
      baseLine: '\n'.allMatches(text.substring(0, tailStart)).length + 1,
      keySeed: seeded ? table.keySeed : null,
    );
    final StreamDefinitionChanges changes = table.replaceProvisional(
      links: tail.linkDefinitions,
      footnotes: tail.footnoteDefinitions,
      abbreviations: parser.lastAbbreviationLog,
      textChangedFrom: parsedEnd,
    );
    parsedEnd = to;
    if (settleAt != null) {
      table.settleThrough(settleAt);
      tailStart = settleAt;
    }
    return changes;
  }

  /// Expects the table's views to be the definition tables of a full parse
  /// of the text through [end].
  void expectFullParse([int? end]) {
    final Phase1Result full = parseBlocks(
      text.substring(0, end ?? text.length),
      options,
    );
    // Joined, so a long table compares as one string.
    expect(
      _links(table.linkDefinitions).join('\n'),
      _links(full.linkDefinitions).join('\n'),
      reason: 'link definitions',
    );
    expect(
      _footnotes(table.footnoteDefinitions).join('\n'),
      _footnotes(full.footnoteDefinitions).join('\n'),
      reason: 'footnote definitions',
    );
    expect(
      table.abbreviations.entries
          .map((MapEntry<String, String> e) => '${e.key}: ${e.value}')
          .join('\n'),
      full.abbreviations.entries
          .map((MapEntry<String, String> e) => '${e.key}: ${e.value}')
          .join('\n'),
      reason: 'abbreviations, in order',
    );
  }
}

List<String> _links(Map<String, MarkdownLinkDefinition> m) => <String>[
  for (final MapEntry<String, MarkdownLinkDefinition> e in m.entries)
    '${e.key} -> ${e.value.destination} "${e.value.title}" '
        '${e.value.span.startOffset}-${e.value.span.endOffset}',
];

List<String> _footnotes(Map<String, RawFootnoteDef> m) => <String>[
  for (final MapEntry<String, RawFootnoteDef> e in m.entries)
    '${e.key} ${e.value.span.startOffset}-${e.value.span.endOffset}',
];

String _abbreviationLines(int count, {int from = 0}) {
  final StringBuffer b = StringBuffer();
  for (int i = from; i < from + count; i++) {
    b.write('*[K$i]: t$i\n');
  }
  return b.toString();
}

/// A tail's Phase 1 parsed from [start] of [text] with [seed].
Phase1Result _slice(
  String text,
  int start,
  int end,
  MarkdownOptions options,
  DefinitionKeySeed seed,
) => (ReusableNormalizedBlockParser(options)..logAbbreviations = true).parse(
  text.substring(start, end),
  baseOffset: start,
  baseLine: '\n'.allMatches(text.substring(0, start)).length + 1,
  keySeed: seed,
);

/// The abbreviation definitions a parse of [text] takes, with their
/// offsets.
List<(String, String, int)> _abbreviationLog(String text) {
  final ReusableNormalizedBlockParser p = ReusableNormalizedBlockParser(
    _extended,
  )..logAbbreviations = true;
  p.parse(text);
  return p.lastAbbreviationLog;
}

/// A recording streaming resolution of [text], as a stream resolves its
/// tail: the Phase 1, the resolver holding the logs and uses, and the
/// records.
(Phase1Result, ReusableBlockInlineResolver, Int32List) _recorded(
  String text,
  MarkdownOptions options, {
  Map<String, String>? abbreviations,
  int tokensBefore = 0,
  int bytesBefore = 0,
}) {
  final ReusableNormalizedBlockParser parser = ReusableNormalizedBlockParser(
    options,
  )..streamRecording = true;
  final Phase1Result p1 = parser.parse(text, reportBlockUse: true);
  final ReusableBlockInlineResolver resolver = ReusableBlockInlineResolver(
    options,
  )..recording = true;
  final (Phase2Result _, Int32List records) = resolver.parseStreaming(
    p1,
    Int32List(0),
    blockUse: Int32List.fromList(parser.lastBlockUse!),
    tokensBefore: tokensBefore,
    bytesBefore: bytesBefore,
    abbreviationsOverride: abbreviations,
  );
  return (p1, resolver, records);
}

StreamDefinitionChanges _changes({
  Set<String> links = const <String>{},
  Set<String> footnotes = const <String>{},
  Set<String> abbreviations = const <String>{},
}) => StreamDefinitionChanges(
  linkLabels: links,
  footnoteKeys: footnotes,
  abbreviationKeys: abbreviations,
  newlyEffectiveAbbreviationKeys: const <String>{},
  dirtyFootnoteBodies: const <String>{},
);

void main() {
  group('StreamDefinitionTable answers', () {
    // Mutation: the link answer prefers the provisional layer.
    test('a link label takes its first definition across the layers', () {
      const String settled = '[a]: /first\n\n';
      final _Stream s = _Stream('$settled[a]: /second\n\nUse [a].\n', _gfm);
      s.step(settled.length, settled.length);
      // A tail parse that did not know the settled label takes it again;
      // the settled definition still answers.
      final StreamDefinitionChanges c = s.step(null, null, false);
      expect(s.tail.linkDefinitions.keys, <String>['a'], reason: 'setup');
      expect(s.table.linkAnswer('a')!.destination, '/first');
      expect(c.linkLabels, isEmpty);
      s.expectFullParse();
    });

    // Mutation: the footnote answer prefers the provisional layer.
    test('a footnote key takes its first definition across the layers', () {
      const String settled = '[^n]: first\n\n';
      final _Stream s = _Stream(
        '$settled[^n]: second\n\nCite[^n].\n',
        _extended,
      );
      s.step(settled.length, settled.length);
      final StreamDefinitionChanges c = s.step();
      expect(s.tail.footnoteDefinitions.keys, <String>['n'], reason: 'setup');
      expect(s.table.footnoteAnswer('n')!.span.startOffset, 0);
      expect(c.footnoteKeys, isEmpty);
      s.expectFullParse();
    });

    // Mutations: the title from the first definition; duplicates never
    // enter the change set.
    test('an abbreviation takes the title of its last definition', () {
      const String settled = '*[HTML]: First\n\nHTML here.\n\n';
      final _Stream s = _Stream('$settled*[HTML]: Second\n', _extended);
      final StreamDefinitionChanges first = s.step(
        settled.length,
        settled.length,
      );
      expect(first.abbreviationKeys, <String>{'HTML'});
      expect(first.newlyEffectiveAbbreviationKeys, <String>{'HTML'});
      final StreamDefinitionChanges c = s.step();
      expect(s.table.abbreviationTitle('HTML'), 'Second');
      expect(c.abbreviationKeys, <String>{'HTML'});
      expect(c.newlyEffectiveAbbreviationKeys, isEmpty);
      s.expectFullParse();
    });

    test('a later definition restating the title changes nothing', () {
      const String settled = '*[HTML]: Same\n\nHTML here.\n\n';
      final _Stream s = _Stream('$settled*[HTML]: Same\n', _extended);
      s.step(settled.length, settled.length);
      final StreamDefinitionChanges c = s.step();
      expect(c.isEmpty, isTrue);
      s.expectFullParse();
    });

    // Mutation: the place from the last definition.
    test('an abbreviation keeps the place of its first definition', () {
      const String settled = '*[A]: a1\n\n*[B]: b1\n\nA B\n\n';
      final _Stream s = _Stream('$settled*[A]: a2\n', _extended);
      s.step(settled.length, settled.length);
      s.step();
      expect(s.table.abbreviations, <String, String>{'A': 'a2', 'B': 'b1'});
      expect(s.table.abbreviations.keys, <String>['A', 'B']);
      s.expectFullParse();
    });

    test('a definition after its uses enters the change set', () {
      const String text = 'See [a] and [^n].\n\nP\n\n[a]: /x\n\n[^n]: note\n';
      final _Stream s = _Stream(text, _extended);
      expect(
        s.step(text.indexOf('[a]:'), text.indexOf('[a]:')).isEmpty,
        isTrue,
      );
      final StreamDefinitionChanges c = s.step();
      expect(c.linkLabels, <String>{'a'});
      expect(c.footnoteKeys, <String>{'n'});
      expect(c.dirtyFootnoteBodies, <String>{'n'});
      s.expectFullParse();
    });

    test('a destination written over several chunks changes every chunk', () {
      const String text = 'Go [a].\n\n[a]: /abc\n';
      final _Stream s = _Stream(text, _gfm);
      final int defAt = text.indexOf('[a]:');
      s.step(defAt, defAt);
      String? last;
      for (int end = defAt + 6; end <= text.length; end++) {
        final StreamDefinitionChanges c = s.step(end);
        final String? now = s.table.linkAnswer('a')?.destination;
        expect(c.linkLabels.contains('a'), now != last, reason: 'end $end');
        last = now;
        s.expectFullParse(end);
      }
      expect(last, '/abc');
    });
  });

  group('StreamDefinitionTable footnote bodies', () {
    // Mutation: a body change puts the key in the change set.
    test('a body written over several chunks dirties the body only', () {
      const String head = 'Cite [^n] here.\n\n';
      final String text = '$head[^n]: ${'body ' * 40}\n\nAfter.\n';
      final _Stream s = _Stream(text, _extended);
      s.step(head.length, head.length);
      final int bodyEnd = text.indexOf('\n\nAfter');
      bool defined = false;
      for (int end = head.length + 7; end <= bodyEnd; end += 3) {
        final StreamDefinitionChanges c = s.step(end);
        if (!defined) {
          expect(c.footnoteKeys, <String>{'n'}, reason: 'end $end');
          defined = true;
        } else {
          expect(c.footnoteKeys, isEmpty, reason: 'end $end');
        }
        expect(c.dirtyFootnoteBodies, <String>{'n'}, reason: 'end $end');
        s.expectFullParse(end);
      }
      s.step(bodyEnd + 2);
      final StreamDefinitionChanges after = s.step();
      expect(after.isEmpty, isTrue, reason: 'text after the body');
      s.expectFullParse();
    });

    test('a body whose text may have changed is dirty at an equal span', () {
      final StreamDefinitionTable table = StreamDefinitionTable();
      StreamDefinitionChanges replace(String text, int changedFrom) =>
          table.replaceProvisional(
            links: const <String, MarkdownLinkDefinition>{},
            footnotes: parseBlocks(text, _extended).footnoteDefinitions,
            abbreviations: const <(String, String, int)>[],
            textChangedFrom: changedFrom,
          );
      expect(replace('[^n]: abc\n', 0).dirtyFootnoteBodies, <String>{'n'});
      expect(replace('[^n]: xyz\n', 6).dirtyFootnoteBodies, <String>{'n'});
      expect(replace('[^n]: xyz\n', 10).isEmpty, isTrue);
    });

    test('an unchanged body keeps its definition in the views', () {
      const String text = '[^n]: body\n\nOne.\n\nTwo.\n';
      final _Stream s = _Stream(text, _extended);
      s.step(text.indexOf('Two'));
      final RawFootnoteDef before = s.table.footnoteDefinitions['n']!;
      final Map<String, RawFootnoteDef> view = s.table.footnoteDefinitions;
      expect(s.step().isEmpty, isTrue);
      expect(identical(s.table.footnoteDefinitions['n'], before), isTrue);
      expect(identical(s.table.footnoteDefinitions, view), isTrue);
    });
  });

  group('StreamDefinitionTable layers', () {
    // Mutation: every provisional entry moves to the settled layer at a
    // settle.
    test('a settle moves only the definitions before the cut', () {
      const String text = '[a]: /x\n\nPara.\n\n[b]: /y\n\nUse [b].\n';
      final _Stream s = _Stream(text, _gfm);
      final int bAt = text.indexOf('[b]:');
      s.step(bAt + 7, bAt);
      expect(s.table.linkAnswer('b')!.destination, '/y');
      final StreamDefinitionChanges c = s.step();
      expect(c.linkLabels, isEmpty, reason: 'the definition was complete');
      // The definition of b is still in the tail: a change to it is seen.
      const String grown = '[a]: /x\n\nPara.\n\n[b]: /yz\n\nUse [b].\n';
      final _Stream g = _Stream(grown, _gfm);
      g.step(bAt + 7, bAt);
      expect(g.table.linkAnswer('b')!.destination, '/y');
      final StreamDefinitionChanges gc = g.step();
      expect(g.table.linkAnswer('b')!.destination, '/yz');
      expect(gc.linkLabels, <String>{'b'});
      g.expectFullParse();
    });

    test('a settle changes no answer and keeps the views', () {
      const String text = '*[K]: k\n\n[a]: /a\n\n[^f]: f\n\nK [a] [^f]\n\n';
      final _Stream s = _Stream(text, _extended);
      s.step();
      final Map<String, String> abbreviations = s.table.abbreviations;
      final Map<String, MarkdownLinkDefinition> links = s.table.linkDefinitions;
      final Map<String, RawFootnoteDef> footnotes = s.table.footnoteDefinitions;
      s.table.settleThrough(text.indexOf('K ['));
      expect(identical(s.table.abbreviations, abbreviations), isTrue);
      expect(identical(s.table.linkDefinitions, links), isTrue);
      expect(identical(s.table.footnoteDefinitions, footnotes), isTrue);
      s.expectFullParse();
    });

    // Mutation: the truncation keeps the settled entries.
    test('a truncation takes back settled definitions', () {
      const String defs = '[a]: /u\n\n*[K]: k\n\n[^f]: body\n\n';
      final _Stream s = _Stream('${defs}x [a] K [^f]\n', _extended);
      s.step(defs.length, defs.length);
      s.step();
      expect(s.table.linkAnswer('a'), isNotNull, reason: 'setup');
      // The text is replaced from offset 0: no definition is retained.
      s.table.truncateSettled(0);
      final StreamDefinitionChanges c = s.table.replaceProvisional(
        links: const <String, MarkdownLinkDefinition>{},
        footnotes: const <String, RawFootnoteDef>{},
        abbreviations: const <(String, String, int)>[],
        textChangedFrom: 0,
      );
      expect(c.linkLabels, <String>{'a'});
      expect(c.footnoteKeys, <String>{'f'});
      expect(c.abbreviationKeys, <String>{'K'});
      expect(s.table.linkAnswer('a'), isNull);
      expect(s.table.footnoteAnswer('f'), isNull);
      expect(s.table.abbreviationTitle('K'), isNull);
      expect(s.table.linkDefinitions, isEmpty);
      expect(s.table.footnoteDefinitions, isEmpty);
      expect(s.table.abbreviations, isEmpty);
    });

    // The table answers whether it is empty from a count its writers keep,
    // with no look at its maps.
    // Mutation: a settle or a truncation of one kind leaves the count.
    test('the table is empty again once a truncation takes back all', () {
      for (final (String kind, String defs) in <(String, String)>[
        ('link', '[a]: /u\n\n'),
        ('footnote', '[^f]: body\n\n'),
        ('abbreviation', '*[K]: k\n\n'),
      ]) {
        final _Stream s = _Stream('${defs}x [a] K [^f]\n', _extended);
        expect(s.table.isEmpty, isTrue, reason: kind);
        s.step(defs.length, defs.length);
        expect(s.table.settledIsEmpty, isFalse, reason: kind);
        s.step();
        s.table.truncateSettled(0);
        s.table.replaceProvisional(
          links: const <String, MarkdownLinkDefinition>{},
          footnotes: const <String, RawFootnoteDef>{},
          abbreviations: const <(String, String, int)>[],
          textChangedFrom: 0,
        );
        expect(s.table.settledIsEmpty, isTrue, reason: kind);
        expect(s.table.isEmpty, isTrue, reason: kind);
      }
    });

    test('a definition taken back and parsed again changes nothing', () {
      const String defs = '[a]: /u\n\n*[K]: k\n\n';
      final _Stream s = _Stream('${defs}x [a] K\n', _extended);
      s.step(defs.length, defs.length);
      s.step();
      s.table.truncateSettled(0);
      s.tailStart = 0;
      s.parsedEnd = 0;
      final StreamDefinitionChanges c = s.step();
      expect(c.linkLabels, isEmpty);
      expect(c.abbreviationKeys, isEmpty);
      s.expectFullParse();
    });

    test('a truncation keeps the definitions before it', () {
      const String text = '*[K]: one\n\n*[K]: two\n\n[a]: /a\n\nK [a]\n\n';
      final _Stream s = _Stream(text, _extended);
      final int cut = text.indexOf('K [a]');
      s.step(cut, cut);
      expect(s.table.abbreviationTitle('K'), 'two', reason: 'setup');
      s.table.truncateSettled(text.indexOf('*[K]: two'));
      s.tailStart = text.indexOf('*[K]: two');
      final StreamDefinitionChanges c = s.table.replaceProvisional(
        links: const <String, MarkdownLinkDefinition>{},
        footnotes: const <String, RawFootnoteDef>{},
        abbreviations: const <(String, String, int)>[],
        textChangedFrom: s.tailStart,
      );
      expect(s.table.abbreviationTitle('K'), 'one');
      expect(c.abbreviationKeys, <String>{'K'});
      expect(c.newlyEffectiveAbbreviationKeys, isEmpty);
      expect(c.linkLabels, <String>{'a'});
      expect(s.table.abbreviations, <String, String>{'K': 'one'});
    });

    // Mutation: the abbreviation view is rebuilt only for a title change.
    test('a key whose first definition moves takes its new place', () {
      const String before = '*[K]: t\n\n*[M]: m\n\n*[K]: t\n';
      const String after = 'hello\n\n*[M]: m\n\n*[K]: t\n';
      final _Stream s = _Stream(before, _extended);
      s.step();
      expect(s.table.abbreviations.keys, <String>['K', 'M'], reason: 'setup');
      final _Stream r = _Stream(after, _extended);
      final StreamDefinitionChanges c = s.table.replaceProvisional(
        links: const <String, MarkdownLinkDefinition>{},
        footnotes: const <String, RawFootnoteDef>{},
        abbreviations: _abbreviationLog(after),
        textChangedFrom: 0,
      );
      expect(c.isEmpty, isTrue);
      expect(s.table.abbreviations.keys, <String>['M', 'K']);
      r.step();
      expect(
        s.table.abbreviations.keys,
        r.table.abbreviations.keys,
        reason: 'equal to a table built from the new text',
      );
    });

    // Mutation: the abbreviation view is rebuilt on every tail parse.
    test('the abbreviation view keeps its identity while unchanged', () {
      const String text = '*[K]: k\n\nK one.\n\nK two.\n';
      final _Stream s = _Stream(text, _extended);
      s.step(text.indexOf('K two'));
      final Map<String, String> view = s.table.abbreviations;
      expect(s.step().isEmpty, isTrue);
      expect(identical(s.table.abbreviations, view), isTrue);
      final _Stream t = _Stream('$text\n*[K]: other\n', _extended);
      t.step(text.length);
      final Map<String, String> tView = t.table.abbreviations;
      t.step();
      expect(identical(t.table.abbreviations, tView), isFalse);
      expect(t.table.abbreviations, <String, String>{'K': 'other'});
    });

    test('every move of a key to effective is reported', () {
      const String on = 'AST here.\n\n*[AST]: Abstract\n';
      const String off = 'AST here.\n\n*[AST]: Abstract\n===\n';
      final StreamDefinitionTable table = StreamDefinitionTable();
      StreamDefinitionChanges replace(String text) => table.replaceProvisional(
        links: const <String, MarkdownLinkDefinition>{},
        footnotes: const <String, RawFootnoteDef>{},
        abbreviations: _abbreviationLog(text),
        textChangedFrom: 0,
      );

      expect(replace(on).newlyEffectiveAbbreviationKeys, <String>{'AST'});
      final StreamDefinitionChanges gone = replace(off);
      expect(gone.abbreviationKeys, <String>{'AST'});
      expect(gone.newlyEffectiveAbbreviationKeys, isEmpty);
      expect(replace(on).newlyEffectiveAbbreviationKeys, <String>{'AST'});
    });
  });

  group('StreamDefinitionTable Phase 1 seeds', () {
    // Mutation: the seed counts no settled key.
    test('a definition past 512 settled keys stays text', () {
      final String settled = '${_abbreviationLines(512)}\n';
      final _Stream s = _Stream('$settled*[EXTRA]: late\nEXTRA\n', _extended);
      s.step(settled.length, settled.length);
      s.step();
      expect(s.tail.blocks.single, isA<RawParagraph>());
      expect(s.table.abbreviationTitle('EXTRA'), isNull);
      s.expectFullParse();
    });

    // Mutation: the seed holds no settled key (counts only).
    test('a settled key defined again in the tail is not counted again', () {
      final String settled = '${_abbreviationLines(511)}\n';
      final _Stream s = _Stream(
        '$settled*[K0]: again\n\n*[NEW]: n\n\nNEW\n',
        _extended,
      );
      s.step(settled.length, settled.length);
      final StreamDefinitionChanges c = s.step();
      expect(s.table.abbreviationTitle('K0'), 'again');
      expect(s.table.abbreviationTitle('NEW'), 'n');
      expect(c.abbreviationKeys, <String>{'K0', 'NEW'});
      expect(c.newlyEffectiveAbbreviationKeys, <String>{'NEW'});
      s.expectFullParse();
    });

    test('a settled key defined again at the cap stays text', () {
      final String settled = '${_abbreviationLines(512)}\n';
      final _Stream s = _Stream('$settled*[K0]: again\n', _extended);
      s.step(settled.length, settled.length);
      expect(s.step().isEmpty, isTrue);
      expect(s.table.abbreviationTitle('K0'), 't0');
      expect(s.tail.blocks.single, isA<RawParagraph>());
      s.expectFullParse();
    });

    // Mutation: the seed counts no settled link label.
    test('a link label past 65,536 settled labels is not taken', () {
      final StringBuffer b = StringBuffer();
      for (int i = 0; i < 65536; i++) {
        // Paragraphs of 256 lines: one paragraph of many definition lines
        // costs Phase 1 time that grows with the square of their number,
        // and a paragraph per line would reach the block budget first.
        b.write('[l$i]: /u$i\n${i % 256 == 255 ? '\n' : ''}');
      }
      final String settled = b.toString();
      final _Stream s = _Stream(
        '$settled[extra]: /e\n[l0]: /dup\n\n[extra] [l0]\n',
        _gfm,
      );
      s.step(settled.length, settled.length);
      expect(s.table.keySeed.linkLabelCount, 65536, reason: 'setup');
      s.step();
      expect(s.table.linkAnswer('extra'), isNull);
      expect(s.table.linkAnswer('l0')!.destination, '/u0');
      s.expectFullParse();
    });

    // Mutation: the seed at an offset is the whole settled layer's.
    test('a slice is seeded with the definitions before its start', () {
      const String first = '*[AST]: t\nsee [x] AST\n\n';
      final String keys = '${_abbreviationLines(600)}\n';
      final String text = '$first$keys[x]: /u\n';
      final _Stream s = _Stream(text, _extended);
      s.step(first.length, first.length);
      s.step(first.length + keys.length, first.length + keys.length);
      s.step();
      s.expectFullParse();
      final Phase1Result slice = _slice(
        text,
        0,
        first.length,
        _extended,
        s.table.keySeedAt(0),
      );
      final Phase1Result full = parseBlocks(text, _extended);
      expect(slice.abbreviations, <String, String>{'AST': 't'});
      final RawParagraph p = slice.blocks.single as RawParagraph;
      expect(p.rawText, (full.blocks.first as RawParagraph).rawText);
      expect(p.rawText, 'see [x] AST');
    });

    test('the seed at an offset holds the keys first defined before it', () {
      const String text = '*[A]: a\n\n[x]: /x\n\n*[B]: b\n\n*[A]: again\n\n';
      final _Stream s = _Stream(text, _extended);
      s.step(text.length, text.length);
      final int bAt = text.indexOf('*[B]');
      final int xAt = text.indexOf('[x]');
      final DefinitionKeySeed atB = s.table.keySeedAt(bAt);
      expect(atB.abbreviationKeyCount, 1);
      expect(atB.holdsAbbreviationKey('A'), isTrue);
      expect(atB.holdsAbbreviationKey('B'), isFalse);
      expect(atB.linkLabelCount, 1);
      expect(atB.holdsLinkLabel('x'), isTrue);
      final DefinitionKeySeed atX = s.table.keySeedAt(xAt);
      expect(atX.linkLabelCount, 0);
      expect(atX.holdsLinkLabel('x'), isFalse);
      final DefinitionKeySeed pastB = s.table.keySeedAt(bAt + 1);
      expect(pastB.abbreviationKeyCount, 2);
      expect(pastB.holdsAbbreviationKey('B'), isTrue);
      final DefinitionKeySeed whole = s.table.keySeed;
      expect(whole.abbreviationKeyCount, 2);
      expect(whole.linkLabelCount, 1);
    });

    test('counts the settled definitions a range holds', () {
      const String text = '*[A]: a\n\n[x]: /x\n\n*[B]: b\n\n*[A]: again\n\n';
      final _Stream s = _Stream(text, _extended);
      s.step(text.length, text.length);
      final int xAt = text.indexOf('[x]');
      final int bAt = text.indexOf('*[B]');
      expect(s.table.settledCountsIn(0, text.length), (
        links: 1,
        abbreviations: 3,
      ));
      expect(s.table.settledCountsIn(xAt, bAt), (links: 1, abbreviations: 0));
      expect(s.table.settledCountsIn(bAt, text.length), (
        links: 0,
        abbreviations: 2,
      ));
    });
  });

  group('StreamDependencyIndex', () {
    test('names a unit under every label its resolution read', () {
      final (_, ReusableBlockInlineResolver resolver, _) = _recorded(
        'See [a], [b][c], [^n], ![^m] and HTML.\n\nPlain.\n',
        _extended,
        abbreviations: const <String, String>{'HTML': 'Markup'},
      );
      final StreamDependencyIndex index = StreamDependencyIndex();
      index.record(4, <List<ResolutionLogEntry>?>[resolver.lastLogs[0]]);
      index.record(9, <List<ResolutionLogEntry>?>[resolver.lastLogs[1]]);
      expect(index.linkReaders('a'), <int>[4]);
      expect(index.linkReaders('c'), <int>[4]);
      expect(index.footnoteReaders('n'), <int>[4]);
      expect(index.footnoteReaders('m'), <int>[4]);
      expect(index.abbreviationReaders('HTML'), <int>[4]);
      expect(index.unitCount, 1, reason: 'a unit that read nothing');
      expect(index.unitsReading(_changes(links: <String>{'a'})), <int>[4]);
      expect(index.unitsReading(_changes(links: <String>{'zz'})), isEmpty);
    });

    // Mutation: recording a unit again adds to its entries.
    test('recording a unit again replaces what it read', () {
      final StreamDependencyIndex index = StreamDependencyIndex();
      index.record(5, <List<ResolutionLogEntry>?>[
        <ResolutionLogEntry>[const LinkLabelRead.miss('a')],
      ]);
      index.record(5, <List<ResolutionLogEntry>?>[
        <ResolutionLogEntry>[const LinkLabelRead.miss('b')],
      ]);
      expect(index.linkReaders('a'), isEmpty);
      expect(index.linkReaders('b'), <int>[5]);
      index.record(5, const <List<ResolutionLogEntry>?>[null]);
      expect(index.linkReaders('b'), isEmpty);
      expect(index.unitCount, 0);
    });

    // Mutation: readers kept in recording order.
    test('readers are ascending and a change names each unit once', () {
      final StreamDependencyIndex index = StreamDependencyIndex();
      for (final int unit in <int>[30, 10, 20]) {
        index.record(unit, <List<ResolutionLogEntry>?>[
          <ResolutionLogEntry>[
            const LinkLabelRead.miss('a'),
            const LinkLabelRead.miss('a'),
            FootnoteCitationRead.miss(FootnoteGate.bracket, 'f', unit),
          ],
          <ResolutionLogEntry>[
            const AbbreviationRead('K', 'k', refused: false),
          ],
        ]);
      }
      index.record(15, <List<ResolutionLogEntry>?>[
        <ResolutionLogEntry>[const LinkLabelRead.miss('b')],
      ]);
      expect(index.linkReaders('a'), <int>[10, 20, 30]);
      expect(
        index.unitsReading(
          _changes(
            links: <String>{'a', 'b'},
            footnotes: <String>{'f'},
            abbreviations: <String>{'K'},
          ),
        ),
        <int>[10, 15, 20, 30],
      );
    });

    // Mutation: the truncation keeps the units past it.
    test('a truncation removes the units from it on', () {
      final StreamDependencyIndex index = StreamDependencyIndex();
      for (final int unit in <int>[10, 20, 30]) {
        index.record(unit, <List<ResolutionLogEntry>?>[
          <ResolutionLogEntry>[
            const AbbreviationRead('K', 'k', refused: false),
          ],
        ], decoded: unit != 10);
      }
      expect(index.decodedUnits, <int>[20, 30]);
      index.truncateFrom(20);
      expect(index.abbreviationReaders('K'), <int>[10]);
      expect(index.decodedUnits, isEmpty);
      expect(index.unitCount, 1);
      index.record(25, const <List<ResolutionLogEntry>?>[], decoded: true);
      expect(index.decodedUnits, <int>[25]);
      index.remove(10);
      expect(index.abbreviationReaders('K'), isEmpty);
      index.clear();
      expect(index.unitCount, 0);
    });
  });

  group('StreamBudgetPrefix', () {
    // Blocks added after the last read of a total before an earlier block
    // enter the sums when a total, a replaced run or a truncation next reads
    // them. Mutations: a read that does not take the added blocks in; a
    // truncation that sums trees missing them.
    test('blocks added after a read enter every later sum', () {
      final StreamBudgetPrefix p = StreamBudgetPrefix(
        maxTokens: 1000,
        maxOutputBytes: 1000,
      );
      for (int i = 1; i <= 5; i++) {
        p.add(i, 10 * i, refused: false);
      }
      expect(p.tokensBefore(3), 1 + 2 + 3);
      for (int i = 6; i <= 9; i++) {
        p.add(i, 10 * i, refused: false);
      }
      expect(p.totalTokens, 45);
      expect(p.tokensBefore(8), 36);
      expect(p.bytesBefore(7), 280);
      for (int i = 10; i <= 12; i++) {
        p.add(i, 10 * i, refused: false);
      }
      final Int32List use = Int32List(resolutionUseStride)
        ..[resolutionTokensSlot] = 100;
      p.replaceRun(10, use, 1);
      expect(p.tokensBefore(11), 45 + 10 + 100);
      expect(p.totalTokens, 45 + 10 + 100 + 12);
      for (int i = 13; i <= 14; i++) {
        p.add(i, 10 * i, refused: false);
      }
      p.truncate(13);
      expect(p.totalTokens, 45 + 10 + 100 + 12 + 13);
      expect(p.totalBytes, 10 * (91 - 11));
      p.add(1, 1, refused: false);
      expect(p.tokensBefore(13), 45 + 10 + 100 + 12 + 13);
      expect(p.bytesAfter(13), 10 * (91 - 11) + 1);
    });

    // Mutation: a replaced run's use is not written into the sums.
    test('the totals before each block equal the sums of the uses', () {
      final Random random = Random(20261217);
      final StreamBudgetPrefix prefix = StreamBudgetPrefix(
        maxTokens: 1 << 40,
        maxOutputBytes: 1 << 40,
      );
      final List<int> tokens = <int>[];
      final List<int> bytes = <int>[];
      final List<bool> refused = <bool>[];
      for (int round = 0; round < 2000; round++) {
        final int op = random.nextInt(10);
        if (op < 6 || tokens.isEmpty) {
          final int n = 1 + random.nextInt(3);
          final Int32List use = Int32List(n * resolutionUseStride);
          for (int i = 0; i < n; i++) {
            final int t = random.nextInt(50);
            final int b = random.nextInt(3) == 0 ? random.nextInt(40) : 0;
            final bool r = random.nextInt(8) == 0;
            use[i * resolutionUseStride + resolutionTokensSlot] = t;
            use[i * resolutionUseStride + resolutionBytesSlot] = b;
            use[i * resolutionUseStride + resolutionFlagsSlot] = r
                ? resolutionRefusedFlag
                : 0;
            tokens.add(t);
            bytes.add(b);
            refused.add(r);
          }
          prefix.addRun(use, n);
        } else if (op < 9) {
          final int start = random.nextInt(tokens.length);
          final int n = 1 + random.nextInt(min(3, tokens.length - start));
          final Int32List use = Int32List(n * resolutionUseStride);
          for (int i = 0; i < n; i++) {
            final int t = random.nextInt(50);
            final int b = random.nextInt(40);
            final bool r = random.nextBool();
            use[i * resolutionUseStride + resolutionTokensSlot] = t;
            use[i * resolutionUseStride + resolutionBytesSlot] = b;
            use[i * resolutionUseStride + resolutionFlagsSlot] = r
                ? resolutionRefusedFlag | resolutionDecodedFlag
                : resolutionDecodedFlag;
            tokens[start + i] = t;
            bytes[start + i] = b;
            refused[start + i] = r;
          }
          prefix.replaceRun(start, use, n);
        } else {
          final int keep = random.nextInt(tokens.length + 1);
          tokens.length = keep;
          bytes.length = keep;
          refused.length = keep;
          prefix.truncate(keep);
        }
        expect(prefix.length, tokens.length);
        int t = 0;
        int b = 0;
        for (int i = 0; i < tokens.length; i++) {
          expect(prefix.tokensBefore(i), t, reason: 'round $round block $i');
          expect(prefix.bytesBefore(i), b, reason: 'round $round block $i');
          expect(prefix.tokensOf(i), tokens[i]);
          expect(prefix.bytesOf(i), bytes[i]);
          t += tokens[i];
          b += bytes[i];
          expect(prefix.tokensAfter(i), t);
          expect(prefix.bytesAfter(i), b);
        }
        expect(prefix.totalTokens, t);
        expect(prefix.totalBytes, b);
        expect(prefix.refusedBlocks, <int>[
          for (int i = 0; i < refused.length; i++)
            if (refused[i]) i,
        ]);
      }
    });

    test('the totals are those a recording resolution reaches', () {
      final MarkdownOptions options = _gfm.copyWith(
        budgets: const MarkdownBudgets(maxOutputBytes: 100),
      );
      final String text =
          'One [a].\n\nTwo [b].\n\nThree *x* `y`\n\n'
          '[b]: /${'y' * 30}\n\n[a]: /${'x' * 80} "t"\n';
      final (
        Phase1Result p1,
        ReusableBlockInlineResolver resolver,
        Int32List records,
      ) = _recorded(
        text,
        options,
        tokensBefore: 7,
        bytesBefore: 3,
      );
      final StreamBudgetPrefix prefix = StreamBudgetPrefix(
        maxTokens: options.effectiveBudgets.maxTokens,
        maxOutputBytes: 100,
      )..add(7, 3, refused: false);
      prefix.addRun(resolver.lastInlineUse, p1.blocks.length);
      expect(prefix.refusedBlocks, <int>[2], reason: 'Two [b] is refused');
      // One output block per raw block: the records the resolution wrote.
      for (int k = 0; k < p1.blocks.length; k++) {
        final int at = k * streamBlockRecordStride;
        final int raw = records[at + streamRawBlockSlot];
        expect(
          prefix.tokensAfter(raw + 1),
          records[at + streamTokensAfterSlot],
          reason: 'record $k',
        );
        expect(
          prefix.bytesAfter(raw + 1),
          records[at + streamBytesAfterSlot],
          reason: 'record $k',
        );
      }
    });

    Int32List use(List<(int, int, bool)> blocks) {
      final Int32List u = Int32List(blocks.length * resolutionUseStride);
      for (int i = 0; i < blocks.length; i++) {
        final (int t, int b, bool r) = blocks[i];
        u[i * resolutionUseStride + resolutionTokensSlot] = t;
        u[i * resolutionUseStride + resolutionBytesSlot] = b;
        u[i * resolutionUseStride + resolutionFlagsSlot] = r
            ? resolutionRefusedFlag
            : 0;
      }
      return u;
    }

    StreamBudgetPrefix prefixOf(
      List<(int, int, bool)> blocks, {
      int maxTokens = 1000,
      int maxOutputBytes = 1000,
    }) =>
        StreamBudgetPrefix(maxTokens: maxTokens, maxOutputBytes: maxOutputBytes)
          ..addRun(use(blocks), blocks.length);

    // Mutation: a fall is ignored.
    test('a fall reaches the first refused block after the run', () {
      final StreamBudgetPrefix p = prefixOf(<(int, int, bool)>[
        (5, 40, true),
        (5, 20, false),
        (5, 10, false),
        (5, 0, false),
        (5, 30, true),
        (5, 0, true),
      ], maxOutputBytes: 100);
      expect(p.replaceRun(1, use(<(int, int, bool)>[(5, 5, false)]), 1), 4);
      expect(p.bytesBefore(4), 55);
      // Tokens fall too: the same rule.
      expect(p.replaceRun(2, use(<(int, int, bool)>[(1, 10, false)]), 1), 4);
      // A fall after the last refused block reaches nothing.
      expect(p.replaceRun(5, use(<(int, int, bool)>[(1, 0, true)]), 1), -1);
      // A run whose totals are unchanged reaches nothing.
      expect(
        p.replaceRun(
          1,
          use(<(int, int, bool)>[(1, 10, false), (5, 5, true)]),
          2,
        ),
        -1,
      );
      expect(p.refusedBlocks, <int>[0, 2, 4, 5]);
    });

    // Mutation: a rise keeps every later block in place.
    test('a rise reaches the first block whose total passes a limit', () {
      final StreamBudgetPrefix p = prefixOf(<(int, int, bool)>[
        (1, 20, false),
        (1, 30, false),
        (1, 30, false),
        (1, 10, false),
        (1, 5, false),
      ], maxOutputBytes: 100);
      // Bytes after each block: 35, 65, 95, 105: the fourth passes 100.
      expect(p.replaceRun(0, use(<(int, int, bool)>[(1, 35, false)]), 1), 3);
      // Reaching the limit exactly is within it for bytes.
      final StreamBudgetPrefix q = prefixOf(<(int, int, bool)>[
        (1, 19, false),
        (1, 30, false),
        (1, 50, false),
      ], maxOutputBytes: 100);
      // Bytes after each block: 20, 50, 100 once the first rises to 20.
      expect(q.replaceRun(0, use(<(int, int, bool)>[(1, 20, false)]), 1), -1);
      expect(q.bytesAfter(2), 100);
      expect(q.replaceRun(0, use(<(int, int, bool)>[(1, 21, false)]), 1), 2);
      // A rise that stays within both limits reaches nothing.
      expect(
        prefixOf(<(int, int, bool)>[
          (1, 10, false),
          (1, 10, false),
        ]).replaceRun(0, use(<(int, int, bool)>[(2, 20, false)]), 1),
        -1,
      );
    });

    test('a token rise reaches the first block whose total reaches it', () {
      final StreamBudgetPrefix p = prefixOf(<(int, int, bool)>[
        (10, 0, false),
        (20, 0, false),
        (10, 0, false),
        (10, 0, false),
      ], maxTokens: 50);
      // Tokens after each block: 15, 35, 45, 55.
      expect(p.replaceRun(0, use(<(int, int, bool)>[(15, 0, false)]), 1), 3);
      final StreamBudgetPrefix q = prefixOf(<(int, int, bool)>[
        (10, 0, false),
        (20, 0, false),
        (10, 0, false),
        (0, 0, false),
      ], maxTokens: 50);
      // Tokens after each block: 20, 40, 50, 50: the third reaches 50.
      expect(q.replaceRun(0, use(<(int, int, bool)>[(20, 0, false)]), 1), 2);
    });

    test('a rise past a limit inside the run reaches the block after it', () {
      final StreamBudgetPrefix p = prefixOf(<(int, int, bool)>[
        (1, 10, false),
        (1, 10, false),
        (1, 0, false),
        (1, 0, false),
      ], maxOutputBytes: 100);
      expect(
        p.replaceRun(
          0,
          use(<(int, int, bool)>[(1, 60, false), (1, 60, true)]),
          2,
        ),
        2,
      );
      expect(
        p.replaceRun(
          2,
          use(<(int, int, bool)>[(1, 0, false), (2, 0, false)]),
          2,
        ),
        -1,
      );
    });

    test('a truncation shortens the sums and the refused blocks', () {
      final StreamBudgetPrefix p = prefixOf(<(int, int, bool)>[
        (1, 1, true),
        (2, 2, false),
        (3, 3, true),
      ]);
      p.truncate(2);
      expect(p.length, 2);
      expect(p.totalTokens, 3);
      expect(p.refusedBlocks, <int>[0]);
      p.add(4, 4, refused: true);
      expect(p.tokensAfter(2), 7);
      expect(p.refusedBlocks, <int>[0, 2]);
      p.clear();
      expect(p.length, 0);
      expect(p.totalBytes, 0);
    });
  });
}
