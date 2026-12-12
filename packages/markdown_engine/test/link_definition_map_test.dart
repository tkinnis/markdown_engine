import 'dart:isolate';

import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/incremental.dart';
import 'package:markdown_engine/src/link_definitions.dart';
import 'package:test/test.dart';

const List<(String, MarkdownOptions)> _presets = <(String, MarkdownOptions)>[
  ('default', MarkdownOptions()),
  ('gfm', MarkdownOptions.gfm()),
];

typedef _Defs = Map<String, MarkdownLinkDefinition>;

/// One incremental edit: replaces `[start, oldEnd)` of the current source
/// with [insert].
final class _Edit {
  const _Edit(this.start, this.oldEnd, this.insert);
  final int start;
  final int oldEnd;
  final String insert;
}

/// What an edit is expected to do to the definitions: shift a suffix
/// (k < n), or find no definition after it (k == n).
enum _Expect { suffix, none }

/// A chain of incremental documents built from an initial source by
/// [apply], with the source after each edit.
final class _Chain {
  _Chain(this.options, String initial)
    : engine = MarkdownEngine(defaultOptions: options) {
    sources.add(initial);
    docs.add(engine.parse(initial));
  }

  final MarkdownOptions options;
  final MarkdownEngine engine;
  final List<String> sources = <String>[];
  final List<MarkdownDocument> docs = <MarkdownDocument>[];

  String get source => sources.last;

  /// Applies [edit] incrementally, asserts it stayed on the windowed path,
  /// and checks which kind of shift it made.
  MarkdownDocument apply(_Edit edit, _Expect want, String reason) {
    final String before = sources.last;
    final String after =
        before.substring(0, edit.start) +
        edit.insert +
        before.substring(edit.oldEnd);
    final int suffix = LinkDefinitionMapProbe.suffixShifts;
    final int none = LinkDefinitionMapProbe.emptySuffixShifts;
    final IncrementalParseResult r = IncrementalMarkdownParser(engine: engine)
        .parseIncremental(
          after,
          previousDocument: docs.last,
          editStartOffset: edit.start,
          editOldEndOffset: edit.oldEnd,
          editNewEndOffset: edit.start + edit.insert.length,
        );
    expect(fellBackToFullParse(r), isFalse, reason: '$reason windowed');
    expect(r.reusedBlockCount, greaterThan(0), reason: '$reason reused');
    switch (want) {
      case _Expect.suffix:
        expect(
          LinkDefinitionMapProbe.suffixShifts,
          suffix + 1,
          reason: '$reason shifts a suffix (k < n)',
        );
        expect(LinkDefinitionMapProbe.emptySuffixShifts, none, reason: reason);
      case _Expect.none:
        expect(
          LinkDefinitionMapProbe.emptySuffixShifts,
          none + 1,
          reason: '$reason finds no suffix (k == n)',
        );
        expect(LinkDefinitionMapProbe.suffixShifts, suffix, reason: reason);
    }
    sources.add(after);
    docs.add(r.document);
    return r.document;
  }

  /// Compares version [i] against a fresh parse of its source.
  void expectVersion(int i, String reason) {
    _expectSameDefinitions(
      docs[i].linkDefinitions,
      engine.parse(sources[i]).linkDefinitions,
      sources[i],
      '$reason version $i',
    );
  }
}

/// Compares every accessor of [actual] with [expected], each on its own.
void _expectSameDefinitions(
  _Defs actual,
  _Defs expected,
  String source,
  String reason,
) {
  for (final String key in expected.keys) {
    expect(actual[key], expected[key], reason: '$reason [$key]');
    expect(
      actual[key]!.span,
      expected[key]!.span,
      reason: '$reason [$key].span',
    );
    expect(actual.containsKey(key), isTrue, reason: '$reason containsKey');
    expect(
      actual.containsValue(expected[key]),
      isTrue,
      reason: '$reason containsValue [$key]',
    );
  }
  expect(actual.containsKey('no such label'), isFalse, reason: reason);
  expect(actual['no such label'], isNull, reason: reason);
  expect(actual.keys.toList(), expected.keys.toList(), reason: '$reason keys');
  expect(actual.length, expected.length, reason: '$reason length');
  expect(actual.isEmpty, expected.isEmpty, reason: '$reason isEmpty');
  expect(
    actual.values.toList(),
    expected.values.toList(),
    reason: '$reason values',
  );
  expect(
    actual.values.map((MarkdownLinkDefinition d) => d.span).toList(),
    expected.values.map((MarkdownLinkDefinition d) => d.span).toList(),
    reason: '$reason value spans',
  );
  List<(String, MarkdownLinkDefinition)> pairs(
    Iterable<MapEntry<String, MarkdownLinkDefinition>> entries,
  ) => <(String, MarkdownLinkDefinition)>[
    for (final MapEntry<String, MarkdownLinkDefinition> e in entries)
      (e.key, e.value),
  ];
  expect(
    pairs(actual.entries),
    pairs(expected.entries),
    reason: '$reason entries',
  );
  List<(String, MarkdownLinkDefinition)> collected(_Defs m) {
    final List<(String, MarkdownLinkDefinition)> out =
        <(String, MarkdownLinkDefinition)>[];
    m.forEach((String k, MarkdownLinkDefinition v) => out.add((k, v)));
    return out;
  }

  expect(collected(actual), collected(expected), reason: '$reason forEach');
  final List<String> iterated = <String>[];
  for (final MapEntry<String, MarkdownLinkDefinition> e in actual.entries) {
    iterated.add(e.key);
  }
  expect(iterated, expected.keys.toList(), reason: '$reason iteration order');
  expect(actual.toString(), expected.toString(), reason: '$reason toString');
  expect(
    pairs(Map<String, MarkdownLinkDefinition>.of(actual).entries),
    pairs(expected.entries),
    reason: '$reason Map.of',
  );
  final MarkdownDocument a = MarkdownDocument(
    source: source,
    linkDefinitions: actual,
  );
  final MarkdownDocument e = MarkdownDocument(
    source: source,
    linkDefinitions: expected,
  );
  expect(a == e, isTrue, reason: '$reason == (actual first)');
  expect(e == a, isTrue, reason: '$reason == (expected first)');
  expect(a.hashCode, e.hashCode, reason: '$reason hashCode');
}

/// Offset just after [marker] in [source].
int _after(String source, String marker) {
  final int i = source.indexOf(marker);
  expect(i, isNot(-1), reason: 'marker $marker');
  return i + marker.length;
}

/// Definitions at the top, middle and bottom, several in one paragraph and
/// one per block, with plain paragraphs P0..P6 before, between and after
/// the groups.
const String _groupsFixture =
    '# Title\n'
    '\n'
    'P0 lorem ipsum dolor sit amet see [a] and [k].\n'
    '\n'
    '[a]: /a "A"\n'
    '[b]: /b\n'
    '[c]: /c\n'
    '\n'
    'P1 lorem ipsum dolor sit amet.\n'
    '\n'
    '[d]: /d\n'
    '\n'
    'P2 lorem ipsum dolor sit amet.\n'
    '\n'
    "[e]: /e 'E'\n"
    '\n'
    '[f]: /f\n'
    '\n'
    'P3 lorem ipsum dolor sit amet.\n'
    '\n'
    '[g]: /g\n'
    '[h]: /h\n'
    '\n'
    'P4 lorem ipsum dolor sit amet.\n'
    '\n'
    '[i]: /i\n'
    '\n'
    'P5 lorem ipsum dolor sit amet.\n'
    '\n'
    '[j]: /j\n'
    '[k]: /k\n'
    '\n'
    'P6 lorem ipsum dolor sit amet, after every definition.\n';

/// The edit numbered [i] of the 60-edit chain over [_groupsFixture]: it
/// visits P0..P6 in turn with an insert, a one-character delete, or a
/// newline insert that changes the line delta.
(_Edit, _Expect) _groupsEdit(String source, int i) {
  final int para = i % 7;
  final int at = _after(source, 'P$para');
  final _Expect want = para == 6 ? _Expect.none : _Expect.suffix;
  switch (i % 3) {
    case 0:
      return (_Edit(at, at, 'zz'), want);
    case 1:
      return (_Edit(at, at + 1, ''), want);
    default:
      return (_Edit(at, at, '\n'), want);
  }
}

/// [count] definition blocks D0.. each followed by a plain paragraph Q0..,
/// so every paragraph Qj is a separate gap before definition j + 1.
String _gapsFixture(int count) {
  final StringBuffer b = StringBuffer('Lead paragraph.\n\n');
  for (int j = 0; j < count; j++) {
    b
      ..write('[d$j]: /d/$j "D$j"\n\n')
      ..write('Q$j lorem ipsum dolor sit amet.\n\n');
  }
  return b.toString();
}

/// A net-positive edit in paragraph Qj: alternately two characters, or a
/// character and a newline (one more line).
_Edit _gapEdit(String source, int j, int salt) {
  final int at = _after(source, 'Q$j ');
  return _Edit(at, at, (j + salt).isEven ? 'zz' : 'z\n');
}

/// Sends [defs] to another isolate and back.
Future<_Defs> _roundTrip(_Defs defs) => Isolate.run(() => defs);

void main() {
  setUp(LinkDefinitionMapProbe.reset);

  group('every version answers like a fresh parse', () {
    for (final (String name, MarkdownOptions options) in _presets) {
      test('60 chained edits, read forward and in reverse ($name)', () {
        final _Chain forward = _Chain(options, _groupsFixture);
        final _Chain unread = _Chain(options, _groupsFixture);
        for (int i = 0; i < 60; i++) {
          final (_Edit edit, _Expect want) = _groupsEdit(forward.source, i);
          forward.apply(edit, want, 'forward edit $i');
          forward.expectVersion(i + 1, 'forward');
        }
        LinkDefinitionMapProbe.materializations = 0;
        for (int i = 0; i < 60; i++) {
          final (_Edit edit, _Expect want) = _groupsEdit(unread.source, i);
          unread.apply(edit, want, 'unread edit $i');
        }
        expect(
          LinkDefinitionMapProbe.materializations,
          0,
          reason: 'windowed edits never build shifted values',
        );
        for (int i = 60; i >= 0; i--) {
          unread.expectVersion(i, 'reverse');
        }
      });
    }

    test('two documents that differ only in definition spans are unequal', () {
      final _Chain chain = _Chain(const MarkdownOptions(), _groupsFixture);
      final int at = _after(chain.source, 'P1');
      chain.apply(_Edit(at, at, 'zz'), _Expect.suffix, 'edit');
      final _Defs shifted = chain.docs.last.linkDefinitions;
      final _Defs stale = chain.docs.first.linkDefinitions;
      final String source = chain.sources.last;
      expect(shifted['d']!.span, isNot(stale['d']!.span));
      expect(shifted.containsValue(shifted['d']), isTrue);
      expect(shifted.containsValue(stale['d']), isFalse);
      expect(
        MarkdownDocument(source: source, linkDefinitions: shifted) ==
            MarkdownDocument(source: source, linkDefinitions: stale),
        isFalse,
      );
      expect(
        MarkdownDocument(source: source, linkDefinitions: stale) ==
            MarkdownDocument(source: source, linkDefinitions: shifted),
        isFalse,
      );
    });
  });

  group('runs fold into a frame', () {
    for (final (String name, MarkdownOptions options) in _presets) {
      test('24 gaps edited down, up, then between shifted definitions '
          '($name)', () {
        const int count = 24;
        final _Chain forward = _Chain(options, _gapsFixture(count));
        final _Chain unread = _Chain(options, _gapsFixture(count));
        final List<(int, int)> plan = <(int, int)>[
          for (int j = 0; j < count - 1; j++) (j, 0),
          for (int j = count - 2; j >= 0; j--) (j, 1),
          for (final int j in <int>[5, 11, 3, 17, 8]) (j, 2),
        ];
        int edits = 0;
        for (final (_Chain chain, bool read) in <(_Chain, bool)>[
          (forward, true),
          (unread, false),
        ]) {
          LinkDefinitionMapProbe.compactions = 0;
          for (int e = 0; e < plan.length; e++) {
            final (int j, int salt) = plan[e];
            chain.apply(
              _gapEdit(chain.source, j, salt),
              _Expect.suffix,
              'gap edit $e (Q$j)',
            );
            if (read) {
              chain.expectVersion(e + 1, 'forward');
            }
            if (e == count - 2) {
              expect(
                LinkDefinitionMapProbe.compactions,
                greaterThanOrEqualTo(1),
                reason: 'the first pass folds',
              );
            }
            if (e == 2 * (count - 1) - 1) {
              expect(
                LinkDefinitionMapProbe.compactions,
                greaterThanOrEqualTo(2),
                reason: 'the second pass folds again',
              );
            }
          }
          edits = plan.length;
        }
        for (int i = edits; i >= 0; i--) {
          unread.expectVersion(i, 'reverse');
        }
      });
    }

    // Mutation: fold at one run more or one run fewer than maxRuns.
    test('a version holds maxRuns runs, and the shift that adds one more '
        'folds them', () {
      final _Chain chain = _Chain(const MarkdownOptions(), _gapsFixture(24));
      // Each edit in the next gap adds one run: its deltas differ from the
      // run before it by the edit's own two characters.
      for (int j = 0; j < LinkDefinitionMap.maxRuns; j++) {
        chain.apply(_gapEdit(chain.source, j, 0), _Expect.suffix, 'edit $j');
        chain.expectVersion(j + 1, 'unfolded');
      }
      expect(LinkDefinitionMapProbe.compactions, 0);
      const int j = LinkDefinitionMap.maxRuns;
      chain.apply(_gapEdit(chain.source, j, 0), _Expect.suffix, 'edit $j');
      expect(LinkDefinitionMapProbe.compactions, 1);
      chain.expectVersion(j + 1, 'folded');
    });
  });

  group('the search reads current starts, not base starts', () {
    /// Twenty gap paragraphs G0..G19 (for an optional fold), then P1, the
    /// definition D, a short paragraph P2, and the definition E.
    String fixture() {
      final StringBuffer b = StringBuffer('Lead.\n\n');
      for (int j = 0; j < 20; j++) {
        b.write('[g$j]: /g\n\nG$j filler words.\n\n');
      }
      b
        ..write('P1 ${'w' * 80}\n\n')
        ..write('[dd]: /d\n\n')
        ..write('P2 short.\n\n')
        ..write('[ee]: /e\n\n')
        ..write('Tail.\n');
      return b.toString();
    }

    for (final bool fold in <bool>[false, true]) {
      final String when = fold ? 'after a fold' : 'before any fold';
      void prepare(_Chain chain) {
        if (!fold) {
          return;
        }
        for (int j = 0; j < 18; j++) {
          final int at = _after(chain.source, 'G$j ');
          chain.apply(_Edit(at, at, 'z'), _Expect.suffix, 'fold edit $j');
        }
        expect(LinkDefinitionMapProbe.compactions, greaterThanOrEqualTo(1));
      }

      test('an insert of 50 before D, then an edit between D\'s base and '
          'current start ($when)', () {
        final _Chain chain = _Chain(const MarkdownOptions(), fixture());
        prepare(chain);
        final int base = chain.source.indexOf('[dd]');
        final int p1End = chain.source.indexOf('\n\n[dd]');
        chain.apply(_Edit(p1End, p1End, 'y' * 50), _Expect.suffix, 'insert 50');
        final int current = chain.source.indexOf('[dd]');
        expect(current, base + 50);
        final int at = base + 10;
        expect(chain.source.substring(at, at + 1), 'y');
        chain.apply(_Edit(at, at, 'q'), _Expect.suffix, 'edit in between');
        for (int i = chain.docs.length - 1; i >= 0; i--) {
          chain.expectVersion(i, 'insert');
        }
      });

      test('a delete of 50 before D, then an edit between D\'s current and '
          'base start ($when)', () {
        final _Chain chain = _Chain(const MarkdownOptions(), fixture());
        prepare(chain);
        final int base = chain.source.indexOf('[dd]');
        final int p1 = _after(chain.source, 'P1 ');
        chain.apply(_Edit(p1, p1 + 50, ''), _Expect.suffix, 'delete 50');
        final int current = chain.source.indexOf('[dd]');
        expect(current, base - 50);
        final int at = _after(chain.source, 'P2 ');
        expect(at, greaterThan(current));
        expect(at, lessThan(base));
        expect(chain.source.indexOf('[ee]'), lessThanOrEqualTo(base));
        chain.apply(_Edit(at, at, 'q'), _Expect.suffix, 'edit in between');
        for (int i = chain.docs.length - 1; i >= 0; i--) {
          chain.expectVersion(i, 'delete');
        }
      });
    }
  });

  group('a map with no deltas is its parse map', () {
    String defsDoc(int n) {
      final StringBuffer b = StringBuffer(
        '# Defs\n\nSee [r0] and [r${n - 1}].\n\n',
      );
      for (int i = 0; i < n; i++) {
        b.write('[r$i]: https://example.com/r/$i "Reference $i"\n');
      }
      b.write('\nAfter [r1].\n');
      return b.toString();
    }

    String sectionsDoc(int sections) {
      final StringBuffer b = StringBuffer();
      for (int s = 0; s < sections; s++) {
        b
          ..write('## Section $s\n\n')
          ..write('Text with a [link][s$s] and **bold**.\n\n')
          ..write('[s$s]: https://example.com/$s "S$s"\n\n')
          ..write('- item [s$s]\n- item two\n\n');
      }
      return b.toString();
    }

    final Map<String, String> docs = <String, String>{
      'small':
          '# Small\n\nRead the [architecture][arch-doc].\n\n'
          '[arch-doc]: https://example.com/arch\n',
      'medium': sectionsDoc(40),
      'guide': sectionsDoc(400),
      '500 definitions': defsDoc(500),
    };

    for (final (String name, MarkdownOptions options) in _presets) {
      test('full parses build no values and no base table ($name)', () {
        final MarkdownEngine engine = MarkdownEngine(defaultOptions: options);
        for (final MapEntry<String, String> d in docs.entries) {
          final MarkdownDocument doc = engine.parse(d.value);
          expect(doc.linkDefinitions, isNotEmpty, reason: d.key);
          expect(doc.toHtml(), contains('href="https://example.com'));
          final _Defs defs = doc.linkDefinitions;
          expect(defs.values.length, defs.length);
          expect(
            identical(defs.values.first, defs[defs.keys.first]),
            isTrue,
            reason: d.key,
          );
        }
        expect(LinkDefinitionMapProbe.materializations, 0);
        expect(LinkDefinitionMapProbe.baseStartsBuilds, 0);
      });
    }

    test('a fallback reparse (typing inside a definition) builds none', () {
      const MarkdownEngine engine = MarkdownEngine();
      const IncrementalMarkdownParser parser = IncrementalMarkdownParser();
      final String source = defsDoc(500);
      final MarkdownDocument doc = engine.parse(source);
      final int at = _after(source, '[r250]: https://example.com/r/');
      final IncrementalParseResult r = parser.parseIncremental(
        '${source.substring(0, at)}x${source.substring(at)}',
        previousDocument: doc,
        editStartOffset: at,
        editOldEndOffset: at,
        editNewEndOffset: at + 1,
      );
      expect(fellBackToFullParse(r), isTrue);
      expect(r.document.linkDefinitions['r250']!.destination, contains('/x'));
      expect(LinkDefinitionMapProbe.materializations, 0);
      expect(LinkDefinitionMapProbe.baseStartsBuilds, 0);
    });

    test('a fallback from a shifted version reads its labels without '
        'building values', () {
      final _Chain chain = _Chain(const MarkdownOptions(), _groupsFixture);
      final int p0 = _after(chain.source, 'P0');
      chain.apply(_Edit(p0, p0, 'zz'), _Expect.suffix, 'shift');
      final String source = chain.source;
      final int at = _after(source, '[d]: /');
      LinkDefinitionMapProbe.materializations = 0;
      final IncrementalParseResult r =
          IncrementalMarkdownParser(engine: chain.engine).parseIncremental(
            '${source.substring(0, at)}x${source.substring(at)}',
            previousDocument: chain.docs.last,
            editStartOffset: at,
            editOldEndOffset: at,
            editNewEndOffset: at + 1,
          );
      expect(fellBackToFullParse(r), isTrue);
      expect(LinkDefinitionMapProbe.materializations, 0);
      _expectSameDefinitions(
        r.document.linkDefinitions,
        chain.engine.parse(r.document.source).linkDefinitions,
        r.document.source,
        'fallback',
      );
    });
  });

  group('typing beside 500 definitions', () {
    String fixture(String placement) {
      final StringBuffer defs = StringBuffer();
      for (int i = 0; i < 500; i++) {
        defs.write('[r$i]: https://example.com/r/$i "Reference $i"\n');
        if (placement != 'suffix paragraph') {
          defs.write('\n');
        }
      }
      final StringBuffer body = StringBuffer();
      for (int s = 0; s < 30; s++) {
        body.write('## S$s\n\nSection $s text with [r$s] in it.\n\n');
      }
      return placement == 'prefix'
          ? '$defs\n${body}Typing here: \n'
          : 'Typing here: \n\n$body$defs';
    }

    for (final String placement in <String>[
      'suffix paragraph',
      'suffix blocks',
      'prefix',
    ]) {
      test('25 keystrokes build no values, then one read builds them once '
          '($placement)', () {
        final _Chain chain = _Chain(
          const MarkdownOptions(),
          fixture(placement),
        );
        final int cursor = _after(chain.source, 'Typing here: ');
        LinkDefinitionMapProbe.reset();
        for (int i = 0; i < 25; i++) {
          final int steps = LinkDefinitionMapProbe.searchSteps;
          chain.apply(
            _Edit(cursor + i, cursor + i, 'x'),
            placement == 'prefix' ? _Expect.none : _Expect.suffix,
            'keystroke $i',
          );
          expect(
            LinkDefinitionMapProbe.searchSteps - steps,
            lessThanOrEqualTo(10),
            reason: 'at most ceil(log2 500) + 1 search steps',
          );
        }
        expect(LinkDefinitionMapProbe.materializations, 0);
        expect(LinkDefinitionMapProbe.compactions, 0);
        expect(LinkDefinitionMapProbe.baseStartsBuilds, 1);
        final _Defs last = chain.docs.last.linkDefinitions;
        final MarkdownLinkDefinition first = last['r0']!;
        final int expected = placement == 'prefix' ? 0 : 1;
        expect(LinkDefinitionMapProbe.materializations, expected);
        expect(identical(last['r0'], first), isTrue);
        expect(identical(last.values.first, first), isTrue);
        expect(LinkDefinitionMapProbe.materializations, expected);
        chain.expectVersion(25, placement);
      });
    }
  });

  group('shiftSuffix moves exactly the definitions at or after the '
      'threshold', () {
    /// Replaces `[start, oldEnd)` of [before] with [insert], shifts the
    /// definitions of a parse of [before] by that edit's offset and line
    /// deltas from [threshold], checks the result against a fresh parse of
    /// the edited source, and returns both maps.
    (_Defs, LinkDefinitionMap) shift(
      String before,
      int start,
      int oldEnd,
      String insert, {
      required int threshold,
    }) {
      int lines(String s) => '\n'.allMatches(s).length;
      final String after =
          before.substring(0, start) + insert + before.substring(oldEnd);
      const MarkdownEngine engine = MarkdownEngine();
      final _Defs parsed = engine.parse(before).linkDefinitions;
      expect(parsed, isA<LinkDefinitionMap>());
      final LinkDefinitionMap shifted = (parsed as LinkDefinitionMap)
          .shiftSuffix(
            threshold,
            insert.length - (oldEnd - start),
            lines(insert) - lines(before.substring(start, oldEnd)),
          );
      _expectSameDefinitions(
        shifted,
        engine.parse(after).linkDefinitions,
        after,
        'shifted',
      );
      return (parsed, shifted);
    }

    test('a left shift moves a definition after the threshold', () {
      final (_, LinkDefinitionMap d) = shift(
        'Lead xxxxx\n\nmid\n\n[a]: /u\n\nsee [a]\n',
        4,
        10,
        '',
        threshold: 10,
      );
      expect(
        d['a']!.span,
        const SourceSpan(
          startOffset: 11,
          endOffset: 18,
          startLine: 5,
          endLine: 5,
        ),
      );
    });

    test('a definition before the threshold keeps its object while one '
        'after it moves', () {
      final (_Defs parsed, LinkDefinitionMap d) = shift(
        'see [a] [b]\n\n[a]: /u\n\nLead xxxxx\n\nmid\n\n[b]: /v\n',
        26,
        32,
        '',
        threshold: 32,
      );
      expect(identical(d['a'], parsed['a']), isTrue);
      expect(
        d['b']!.span,
        const SourceSpan(
          startOffset: 33,
          endOffset: 40,
          startLine: 9,
          endLine: 9,
        ),
      );
    });

    test('definitions of one paragraph each start at their own [, so an '
        'edit between them moves only the later one (mutation: every '
        'definition of a paragraph starts at the paragraph start)', () {
      const String source = '[a]: /u\n[b]: /v\n\nsee [a] [b]\n';
      final int start = source.indexOf('[b]:');
      final (_Defs parsed, LinkDefinitionMap d) = shift(
        source,
        start,
        start,
        ' ',
        threshold: start,
      );
      expect(identical(d['a'], parsed['a']), isTrue);
      expect(
        d['a']!.span,
        const SourceSpan(
          startOffset: 0,
          endOffset: 7,
          startLine: 1,
          endLine: 1,
        ),
      );
      expect(
        d['b']!.span,
        const SourceSpan(
          startOffset: 9,
          endOffset: 16,
          startLine: 2,
          endLine: 2,
        ),
      );
    });

    test('a definition that starts at the threshold moves', () {
      const String source = 'Lead xxxxx\n\n[a]: /u\n\nsee [a]\n';
      final int start = source.indexOf('[a]:');
      final (_, LinkDefinitionMap d) = shift(
        source,
        4,
        10,
        '',
        threshold: start,
      );
      expect(
        d['a']!.span,
        const SourceSpan(
          startOffset: 6,
          endOffset: 13,
          startLine: 3,
          endLine: 3,
        ),
      );
    });

    test('an edit that adds characters and a line moves a definition by '
        'both', () {
      final (_, LinkDefinitionMap d) = shift(
        'Lead x\n\nmid\n\n[a]: /u\n\nsee [a]\n',
        6,
        6,
        'z\n',
        threshold: 6,
      );
      expect(
        d['a']!.span,
        const SourceSpan(
          startOffset: 15,
          endOffset: 22,
          startLine: 6,
          endLine: 6,
        ),
      );
    });

    test('an edit that adds a line and no characters moves a definition by '
        'its line', () {
      final (_, LinkDefinitionMap d) = shift(
        'Lead x\n\nmid\n\n[a]: /u\n\nsee [a]\n',
        4,
        5,
        '\n',
        threshold: 5,
      );
      expect(
        d['a']!.span,
        const SourceSpan(
          startOffset: 13,
          endOffset: 20,
          startLine: 6,
          endLine: 6,
        ),
      );
    });
  });

  group('maps a user builds', () {
    test('an out-of-order map takes the unwindowed path', () {
      const String source = 'Lead.\n\n[b]: /b\n\n[a]: /a\n';
      final MarkdownDocument user = MarkdownDocument(
        source: source,
        linkDefinitions: <String, MarkdownLinkDefinition>{
          'a': const MarkdownLinkDefinition(
            label: 'a',
            normalizedLabel: 'a',
            destination: '/a',
            span: SourceSpan(
              startOffset: 17,
              endOffset: 24,
              startLine: 5,
              endLine: 5,
            ),
          ),
          'b': const MarkdownLinkDefinition(
            label: 'b',
            normalizedLabel: 'b',
            destination: '/b',
            span: SourceSpan(
              startOffset: 7,
              endOffset: 14,
              startLine: 3,
              endLine: 3,
            ),
          ),
        },
      );
      final IncrementalParseResult r = const IncrementalMarkdownParser()
          .parseIncremental(
            'Lead!.\n\n[b]: /b\n\n[a]: /a\n',
            previousDocument: user,
            editStartOffset: 4,
            editOldEndOffset: 4,
            editNewEndOffset: 5,
          );
      expect(fellBackToFullParse(r), isTrue);
    });

    test('the eager helper shifts an out-of-order map exactly', () {
      MarkdownLinkDefinition def(String l, int start, int line) =>
          MarkdownLinkDefinition(
            label: l,
            normalizedLabel: l,
            destination: '/$l',
            span: SourceSpan(
              startOffset: start,
              endOffset: start + 7,
              startLine: line,
              endLine: line,
            ),
          );
      final _Defs plain = <String, MarkdownLinkDefinition>{
        'late': def('late', 40, 9),
        'early': def('early', 5, 2),
        'mid': def('mid', 20, 5),
      };
      final _Defs shifted = LinkDefinitionMap.shiftPlainMap(
        plain,
        dirtyOldEnd: 20,
        offsetDelta: 3,
        lineDelta: 1,
      );
      expect(shifted.keys.toList(), <String>['late', 'early', 'mid']);
      expect(shifted['late'], def('late', 43, 10));
      expect(identical(shifted['early'], plain['early']), isTrue);
      expect(shifted['mid'], def('mid', 23, 6));
    });
  });

  group('debug builds check the start order', () {
    _Defs defs(List<int> starts) => <String, MarkdownLinkDefinition>{
      for (int i = 0; i < starts.length; i++)
        'd$i': MarkdownLinkDefinition(
          label: 'd$i',
          normalizedLabel: 'd$i',
          destination: '/$i',
          span: SourceSpan(
            startOffset: starts[i],
            endOffset: starts[i] + 7,
            startLine: i + 1,
            endLine: i + 1,
          ),
        ),
    };

    // Mutation: drop the check on the base table.
    test('a base table out of insertion order fails when it is built', () {
      final LinkDefinitionMap map = LinkDefinitionMap.fresh(
        defs(<int>[40, 5, 20]),
      );
      // No definition starts at or after 100, so the shift returns before
      // its own check and only the base table's check runs.
      expect(
        () => map.shiftSuffix(100, 3, 0),
        throwsA(
          isA<AssertionError>().having(
            (AssertionError e) => e.message,
            'message',
            contains('insertion order'),
          ),
        ),
      );
    });

    // Mutation: drop the check after a shift.
    test('a shift that moves a definition before an earlier one fails', () {
      final LinkDefinitionMap map = LinkDefinitionMap.fresh(
        defs(<int>[5, 20, 40]),
      );
      expect(map.shiftSuffix(30, -15, 0)['d2']!.span.startOffset, 25);
      expect(() => map.shiftSuffix(30, -30, 0), throwsA(isA<AssertionError>()));
    });
  });

  test(
    'a shifted, folded map crosses an isolate and answers the same',
    () async {
      final _Chain chain = _Chain(const MarkdownOptions(), _gapsFixture(24));
      for (int j = 0; j < 20; j++) {
        chain.apply(_gapEdit(chain.source, j, 0), _Expect.suffix, 'edit $j');
      }
      expect(LinkDefinitionMapProbe.compactions, greaterThanOrEqualTo(1));
      final int at = _after(chain.source, 'Q2 ');
      chain.apply(_Edit(at, at, 'zzz'), _Expect.suffix, 'after the fold');
      final _Defs sent = chain.docs.last.linkDefinitions;
      final _Defs received = await _roundTrip(sent);
      _expectSameDefinitions(
        received,
        chain.engine.parse(chain.source).linkDefinitions,
        chain.source,
        'received',
      );
    },
  );
}
