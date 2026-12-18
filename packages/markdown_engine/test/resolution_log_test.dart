// A recording resolution logs, per top-level block, every read it made of
// the link, footnote and abbreviation tables, with the value each read
// returned: a reference label at the link lookup, a footnote candidate at
// the bracket and at the bang, a citation's number and occurrence, an
// abbreviation's title. It logs the reads whatever the tables hold, misses
// included, so a block that read a label while it was undefined names it.
// With the log it gives each block's own token and expanded-byte use and
// two flags: text that differs from its source, and a refused expansion or
// a token stop. Recording changes no output.
import 'dart:typed_data';

import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/block_parser.dart'
    show Phase1Result, ReusableNormalizedBlockParser, parseBlocks;
import 'package:markdown_engine/src/inline_parser.dart'
    show
        Phase2Result,
        ReusableBlockInlineResolver,
        streamBlockRecordStride,
        streamTokensAfterSlot,
        streamBytesAfterSlot;
import 'package:markdown_engine/src/resolution_log.dart';
import 'package:test/test.dart';

const MarkdownOptions _gfm = MarkdownOptions.gfm();
const MarkdownOptions _extended = MarkdownOptions.extended();

/// One streaming resolution of [body] against the definitions `defs`
/// declares, given as the resolver's tables the way a stream gives the
/// tables it holds.
final class _Run {
  _Run(
    this.body,
    this.options, {
    String defs = '',
    bool recording = true,
    int tokensBefore = 0,
    int bytesBefore = 0,
  }) {
    final ReusableNormalizedBlockParser parser = ReusableNormalizedBlockParser(
      options,
    )..streamRecording = true;
    phase1 = parser.parse(body, reportBlockUse: true);
    final Phase1Result d = parseBlocks(defs, options);
    resolver = ReusableBlockInlineResolver(options)..recording = recording;
    final (Phase2Result r, Int32List after) = resolver.parseStreaming(
      phase1,
      Int32List(0),
      blockUse: Int32List.fromList(parser.lastBlockUse!),
      tokensBefore: tokensBefore,
      bytesBefore: bytesBefore,
      linkDefinitionsOverride: d.linkDefinitions,
      footnoteDefinitionsOverride: d.footnoteDefinitions,
      abbreviationsOverride: d.abbreviations,
    );
    result = r;
    records = after;
  }

  final String body;
  final MarkdownOptions options;
  late final Phase1Result phase1;
  late final ReusableBlockInlineResolver resolver;
  late final Phase2Result result;
  late final Int32List records;

  /// The log of raw top-level block [i].
  List<ResolutionLogEntry>? log(int i) => resolver.lastLogs[i];

  /// The flags of raw top-level block [i].
  int flags(int i) =>
      resolver.lastInlineUse[i * resolutionUseStride + resolutionFlagsSlot];

  int ownTokens(int i) =>
      resolver.lastInlineUse[i * resolutionUseStride + resolutionTokensSlot];

  int ownBytes(int i) =>
      resolver.lastInlineUse[i * resolutionUseStride + resolutionBytesSlot];

  String get html => HtmlRenderer(options: options).render(result.blocks);
}

LinkLabelRead _miss(String label) => LinkLabelRead.miss(label);

LinkLabelRead _hit(
  String label,
  String destination, [
  String? title,
  bool refused = false,
]) => LinkLabelRead.hit(label, destination, title, refused: refused);

void main() {
  group('the link lookup', () {
    const String body =
        'See [a], [t][B], [c][], ![i] and [x](/u).\n\nPlain text.\n';

    // Mutations: log only when the link table is non-empty; log hits only.
    test('logs each reference label as a miss while no link is defined', () {
      final _Run run = _Run(body, _gfm);
      expect(run.log(0), <ResolutionLogEntry>[
        _miss('a'),
        _miss('b'),
        _miss('b'),
        _miss('c'),
        _miss('i'),
      ]);
      expect(run.log(1), isNull);
    });

    test('logs each label with the definition it consumed', () {
      final _Run run = _Run(
        body,
        _gfm,
        defs: '[a]: /a\n\n[b]: /b "T"\n\n[c]: /c\n\n[i]: /i.png\n',
      );
      expect(run.log(0), <ResolutionLogEntry>[
        _hit('a', '/a'),
        _hit('b', '/b', 'T'),
        _hit('c', '/c'),
        _hit('i', '/i.png'),
      ]);
      expect(run.log(1), isNull);
      expect(run.flags(0), 0);
    });

    test('two definitions of a label that differ give different logs', () {
      final _Run x = _Run('Go [a].\n', _gfm, defs: '[a]: /x\n');
      final _Run y = _Run('Go [a].\n', _gfm, defs: '[a]: /y\n');
      final _Run x2 = _Run('Go [a].\n', _gfm, defs: '[a]: /x\n');
      expect(resolutionLogsEqual(x.log(0), y.log(0)), isFalse);
      expect(resolutionLogsEqual(x.log(0), x2.log(0)), isTrue);
      expect(resolutionLogsEqual(null, const <ResolutionLogEntry>[]), isTrue);
    });

    // Mutation: drop the refused flag at the expanded-byte refusal.
    test('logs a definition the expanded-byte budget refused', () {
      final _Run run = _Run(
        '[a] [b]\n\nAfter.\n',
        _gfm.copyWith(budgets: const MarkdownBudgets(maxOutputBytes: 5)),
        defs: '[a]: /aaaaaaaa\n\n[b]: /b\n',
      );
      expect(run.log(0), <ResolutionLogEntry>[
        _hit('a', '/aaaaaaaa', null, true),
        _hit('b', '/b'),
      ]);
      expect(run.flags(0) & resolutionRefusedFlag, resolutionRefusedFlag);
      expect(run.ownBytes(0), 2);
      expect(run.flags(1), 0);
    });
  });

  group('the footnote gates', () {
    // Mutation: skip the footnote candidate at the bracket while no
    // footnote is defined.
    test('the bracket logs each [^key] while no footnote is defined', () {
      final _Run run = _Run('See [^1] and [^n].\n', _extended);
      expect(run.log(0), <ResolutionLogEntry>[
        const FootnoteCitationRead.miss(FootnoteGate.bracket, '1', 4),
        _miss('^1'),
        const FootnoteCitationRead.miss(FootnoteGate.bracket, 'n', 13),
        _miss('^n'),
      ]);
    });

    test('the bracket logs each citation with its number and occurrence', () {
      final _Run run = _Run(
        '[^a] [^b] [^a]\n',
        _extended,
        defs: '[^a]: A\n\n[^b]: B\n',
      );
      expect(run.log(0), <ResolutionLogEntry>[
        const FootnoteCitationRead.citation(
          'a',
          0,
          position: 0,
          number: 1,
          occurrence: 1,
        ),
        const FootnoteCitationRead.citation(
          'b',
          5,
          position: 5,
          number: 2,
          occurrence: 1,
        ),
        const FootnoteCitationRead.citation(
          'a',
          10,
          position: 10,
          number: 1,
          occurrence: 2,
        ),
      ]);
    });

    // Mutation: skip the footnote candidate at the bang while no footnote
    // is defined.
    test('the bang logs each ![^key], defined or not', () {
      final _Run undefined = _Run('See ![^1] here.\n', _extended);
      expect(undefined.log(0), <ResolutionLogEntry>[
        const FootnoteCitationRead.miss(FootnoteGate.bang, '1', 5),
        _miss('^1'),
      ]);
      final _Run defined = _Run(
        'See ![^1] here.\n',
        _extended,
        defs: '[^1]: n\n',
      );
      expect(defined.log(0), <ResolutionLogEntry>[
        const FootnoteCitationRead.bang('1', 5),
        const FootnoteCitationRead.citation(
          '1',
          5,
          position: 5,
          number: 1,
          occurrence: 1,
        ),
      ]);
    });
  });

  group('the abbreviation pass', () {
    const String defs =
        '*[AST]: Abstract syntax tree\n\n*[HTML]: Hyper\n\nend\n';
    const String body = 'The AST and HTML of AST.\n';

    test('logs each abbreviation it applied with its title', () {
      final _Run run = _Run(body, _extended, defs: defs);
      expect(run.log(0), const <ResolutionLogEntry>[
        AbbreviationRead('AST', 'Abstract syntax tree', refused: false),
        AbbreviationRead('HTML', 'Hyper', refused: false),
        AbbreviationRead('AST', 'Abstract syntax tree', refused: false),
      ]);
      expect(run.ownBytes(0), 45);
    });

    test('logs the title the budget refused and flags the block', () {
      final _Run run = _Run(
        body,
        _extended.copyWith(budgets: const MarkdownBudgets(maxOutputBytes: 30)),
        defs: defs,
      );
      expect(run.log(0), const <ResolutionLogEntry>[
        AbbreviationRead('AST', 'Abstract syntax tree', refused: false),
        AbbreviationRead('HTML', 'Hyper', refused: false),
        AbbreviationRead('AST', 'Abstract syntax tree', refused: true),
      ]);
      expect(run.flags(0), resolutionRefusedFlag);
      expect(run.ownBytes(0), 25);
    });
  });

  group('a block with nothing to read', () {
    test('logs nothing and carries no flag', () {
      final _Run run = _Run(
        '# Title\n\nPlain *text* with `code`.\n\n- item\n- item\n',
        _extended,
        defs: '[a]: /a\n\n[^1]: n\n\n*[AST]: Abstract\n\nend\n',
      );
      expect(run.resolver.lastLogs, hasLength(run.phase1.blocks.length));
      for (int i = 0; i < run.phase1.blocks.length; i++) {
        expect(run.log(i), isNull, reason: 'block $i');
        expect(run.flags(i), 0, reason: 'block $i');
      }
    });
  });

  group('the decoded flag', () {
    // The flag names a unit whose text an abbreviation key that takes
    // effect may match where its source does not, so it is written where
    // abbreviations apply.
    final MarkdownOptions abbr = _gfm.copyWith(abbreviations: true);
    final MarkdownOptions smart = abbr.copyWith(smartPunctuation: true);
    final MarkdownOptions emoji = abbr.copyWith(emoji: true);
    final MarkdownOptions github = const MarkdownOptions.github().copyWith(
      abbreviations: true,
    );
    final List<(String, MarkdownOptions, String, bool)> cases =
        <(String, MarkdownOptions, String, bool)>[
          ('source copy', abbr, 'Plain AST text.\n', false),
          ('character reference', abbr, '&#65;ST here.\n', true),
          ('backslash escape', abbr, 'A\\*ST here.\n', true),
          ('quotes, smart punctuation off', abbr, 'say "hi"\n', false),
          ('quotes, smart punctuation on', smart, 'say "hi"\n', true),
          ('shortcode, emoji off', abbr, 'a :smile: b\n', false),
          ('shortcode, emoji on', emoji, 'a :smile: b\n', true),
          ('table cells', abbr, '| a | b |\n| --- | --- |\n| c | d |\n', false),
          ('raw HTML paired', github, 'a <span>b</span> c\n', true),
          ('no raw HTML', github, 'a b c\n', false),
          ('control character', github, 'a\u0007b\n', true),
        ];
    for (final (String name, MarkdownOptions options, String body, bool on)
        in cases) {
      // Mutation: drop the flag at the site that makes the text.
      test(name, () {
        final _Run run = _Run(body, options);
        expect(
          run.flags(0) & resolutionDecodedFlag,
          on ? resolutionDecodedFlag : 0,
        );
      });
    }

    // A tab pad or an unescaped pipe comes from a tab or a `\|` in the
    // source, which the stream finds by its settled text when a key takes
    // effect, so the resolution reads no block's source for them.
    // Mutation: scan each block's source for a tab or a `\|` again.
    for (final (String name, String body) in <(String, String)>[
      ('table cell pipe', '| a \\| b |\n| --- |\n| c |\n'),
      ('tab in the source', 'a\tAST b\n'),
    ]) {
      test('$name: not flagged', () {
        final _Run run = _Run(body, abbr);
        expect(run.flags(0) & resolutionDecodedFlag, 0);
      });
    }

    // Without abbreviations no key takes effect, so no unit is flagged.
    // Mutation: write the flag whatever the options.
    test('not written where abbreviations do not apply', () {
      for (final (String body, MarkdownOptions options)
          in <(String, MarkdownOptions)>[
            ('&#65;ST here.\n', _gfm),
            ('A\\*ST here.\n', _gfm),
            ('a <span>b</span> c\n', const MarkdownOptions.github()),
          ]) {
        final _Run run = _Run(body, options);
        expect(run.flags(0) & resolutionDecodedFlag, 0, reason: body);
      }
    });
  });

  group('own use', () {
    // Mutation: write the totals after the block in place of its own use.
    test('each block gives the tokens and bytes it used itself', () {
      final _Run run = _Run(
        'One [a].\n\nTwo *b* [a].\n\n- x [a]\n- y\n',
        _gfm,
        defs: '[a]: /xy "T"\n',
        tokensBefore: 10,
        bytesBefore: 7,
      );
      final int n = run.phase1.blocks.length;
      expect(run.result.blocks, hasLength(n));
      int tokensBefore = 10;
      int bytesBefore = 7;
      for (int i = 0; i < n; i++) {
        final int at = i * streamBlockRecordStride;
        final int tokensAfter = run.records[at + streamTokensAfterSlot];
        final int bytesAfter = run.records[at + streamBytesAfterSlot];
        expect(run.ownTokens(i), tokensAfter - tokensBefore, reason: '$i');
        expect(run.ownBytes(i), bytesAfter - bytesBefore, reason: '$i');
        expect(run.ownTokens(i), greaterThan(0), reason: '$i');
        expect(run.ownBytes(i), 4, reason: '$i');
        tokensBefore = tokensAfter;
        bytesBefore = bytesAfter;
      }
      expect(tokensBefore, run.result.totalTokens);
      expect(bytesBefore, run.result.expandedOutputBytes);
    });

    // A unit that reads nothing and notes no flag ends without a log or a
    // flag, and still gives its own use. Mutations: write no totals for a
    // unit that noted nothing; end a noted unit without marking the call
    // noted.
    test('a unit that notes nothing gives its own use and no log', () {
      const String body = 'One *x*.\n\nTwo **y** [a].\n\nThree `z`.\n';
      final _Run quiet = _Run('One *x*.\n\nThree `z`.\n', _gfm);
      expect(quiet.resolver.lastUnitsNoted, isFalse);
      final _Run run = _Run(body, _gfm, tokensBefore: 3, bytesBefore: 2);
      expect(run.resolver.lastUnitsNoted, isTrue);
      expect(run.log(0), isNull);
      expect(run.log(1), <ResolutionLogEntry>[_miss('a')]);
      expect(run.log(2), isNull);
      int tokensBefore = 3;
      int bytesBefore = 2;
      for (int i = 0; i < 3; i++) {
        final int at = i * streamBlockRecordStride;
        final int tokensAfter = run.records[at + streamTokensAfterSlot];
        final int bytesAfter = run.records[at + streamBytesAfterSlot];
        expect(run.ownTokens(i), tokensAfter - tokensBefore, reason: '$i');
        expect(run.ownBytes(i), bytesAfter - bytesBefore, reason: '$i');
        expect(run.ownTokens(i), greaterThan(0), reason: '$i');
        expect(run.flags(i), 0, reason: '$i');
        tokensBefore = tokensAfter;
        bytesBefore = bytesAfter;
      }
      for (int i = 0; i < 2; i++) {
        expect(quiet.log(i), isNull);
        expect(quiet.flags(i), 0);
        expect(quiet.ownTokens(i), greaterThan(0));
      }
    });

    // Mutation: drop the refused flag at the token stop.
    test('a block stopped by the token budget is flagged refused', () {
      final MarkdownOptions tight = _gfm.copyWith(
        budgets: const MarkdownBudgets(maxTokens: 4),
      );
      final _Run run = _Run('a *b* c *d* e *f*\n\nnext *x*\n', tight);
      expect(run.result.budgetTruncated, isTrue);
      expect(run.flags(0) & resolutionRefusedFlag, resolutionRefusedFlag);
      expect(run.flags(1) & resolutionRefusedFlag, resolutionRefusedFlag);
      final _Run roomy = _Run('a *b* c *d* e *f*\n\nnext *x*\n', _gfm);
      expect(roomy.flags(0), 0);
      expect(roomy.flags(1), 0);
    });
  });

  group('the entry points', () {
    test('records nothing unless recording is on', () {
      final _Run run = _Run('See [a].\n', _gfm, recording: false);
      expect(run.resolver.recording, isFalse);
      expect(run.resolver.lastLogs, isEmpty);
      expect(run.resolver.lastInlineUse, isEmpty);
    });

    test('the paragraph fast path records its reads', () {
      final ReusableBlockInlineResolver resolver = ReusableBlockInlineResolver(
        _extended,
      )..recording = true;
      const String text = 'See [a] and [^1].';
      resolver.parseParagraph(
        text,
        const SourceSpan(
          startOffset: 0,
          endOffset: text.length,
          startLine: 1,
          endLine: 1,
        ),
        contentStart: 0,
      );
      expect(resolver.lastLogs, <List<ResolutionLogEntry>?>[
        <ResolutionLogEntry>[
          _miss('a'),
          const FootnoteCitationRead.miss(FootnoteGate.bracket, '1', 12),
          _miss('^1'),
        ],
      ]);
      expect(resolver.lastInlineUse[resolutionTokensSlot], greaterThan(0));
      resolver.parseParagraph(
        'plain',
        const SourceSpan(
          startOffset: 0,
          endOffset: 5,
          startLine: 1,
          endLine: 1,
        ),
        contentStart: 0,
      );
      expect(resolver.lastLogs, <List<ResolutionLogEntry>?>[null]);
    });

    // A stream's fast path that keeps no log of its resolution asks for
    // none: the call records nothing, and the next call records again.
    // Mutation: record whatever the call asks (red: a log is written).
    test('a paragraph or row call asked for no record writes none', () {
      final ReusableBlockInlineResolver resolver = ReusableBlockInlineResolver(
        _extended,
      )..recording = true;
      const String text = 'See [a] and [^1] *x*.';
      const SourceSpan span = SourceSpan(
        startOffset: 0,
        endOffset: text.length,
        startLine: 1,
        endLine: 1,
      );
      final List<MarkdownInlineNode> recorded = resolver.parseParagraph(
        text,
        span,
        contentStart: 0,
      );
      expect(resolver.lastLogs.single, isNotNull);
      final List<MarkdownInlineNode> unrecorded = resolver.parseParagraph(
        text,
        span,
        contentStart: 0,
        record: false,
      );
      expect(resolver.lastLogs, isEmpty);
      expect(resolver.lastInlineUse, isEmpty);
      expect(unrecorded, recorded);
      expect(resolver.recording, isTrue);
      resolver.parseParagraph(text, span, contentStart: 0);
      expect(resolver.lastLogs.single, <ResolutionLogEntry>[
        _miss('a'),
        const FootnoteCitationRead.miss(FootnoteGate.bracket, '1', 12),
        _miss('^1'),
      ]);
    });

    test('a whole-document parse records nothing', () {
      final ReusableBlockInlineResolver resolver = ReusableBlockInlineResolver(
        _gfm,
      )..recording = true;
      resolver.parse(parseBlocks('See [a].\n\n[a]: /a\n', _gfm));
      expect(resolver.lastLogs, isEmpty);
      expect(resolver.recording, isTrue);
    });
  });

  group('recording changes no output', () {
    const List<String> bodies = <String>[
      'See [a], [t][B], [c][], ![i] and [x](/u).\n\nPlain text.\n',
      'See [^1] and ![^1] and [^n] and [^1].\n\n> q [a] &#65;ST\n',
      'The AST and HTML of AST, "quoted" -- :smile: A\\*ST.\n',
      '# Head [a]\n\n- one [^1]\n- two AST\n\n| a \\| b | [a] |\n| - | - |\n',
      '<details>\n<summary>S [a]</summary>\n\nBody [^1] AST\n\n</details>\n',
      'a <span>[a]</span> b\u0007 ![<details>][i]\n',
    ];
    const String defs =
        '[a]: /a "T"\n\n[b]: /b\n\n[i]: /i\n\n[^1]: one\n\n'
        '*[AST]: Abstract syntax tree\n\nend\n';
    final List<(String, MarkdownOptions)> optionSets =
        <(String, MarkdownOptions)>[
          ('default', const MarkdownOptions()),
          ('gfm', _gfm),
          ('extended', _extended),
          ('github', const MarkdownOptions.github()),
          ('githubComment', const MarkdownOptions.githubComment()),
          (
            'extended, tight budgets',
            _extended.copyWith(
              smartPunctuation: true,
              emoji: true,
              budgets: const MarkdownBudgets(maxOutputBytes: 30, maxTokens: 20),
            ),
          ),
        ];
    for (final (String name, MarkdownOptions options) in optionSets) {
      test(name, () {
        for (final String body in bodies) {
          for (final String d in <String>['', defs]) {
            final _Run off = _Run(body, options, defs: d, recording: false);
            final _Run on = _Run(body, options, defs: d);
            final String reason =
                '$name: $body / ${d.isEmpty ? 'none' : 'defs'}';
            expect(on.result.blocks, off.result.blocks, reason: reason);
            expect(on.html, off.html, reason: reason);
            expect(on.records, off.records, reason: reason);
            expect(
              on.result.undefinedFootnoteReferences,
              off.result.undefinedFootnoteReferences,
              reason: reason,
            );
            expect(on.result.totalTokens, off.result.totalTokens);
            expect(
              on.result.expandedOutputBytes,
              off.result.expandedOutputBytes,
            );
            expect(on.result.budgetTruncated, off.result.budgetTruncated);
          }
        }
      });
    }
  });
}
