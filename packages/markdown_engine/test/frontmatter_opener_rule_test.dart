import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/frontmatter.dart'
    show
        frontmatterOpenerChar,
        hasFrontmatterOpenerLine,
        isFrontmatterCloserLine,
        tryParseFrontmatter;
import 'package:test/test.dart';

import 'support/streamed_table_oracle.dart';

/// A document opens YAML frontmatter only when its first line is `---` and
/// its second line is not blank, a blank line being one with no characters
/// or only spaces and tabs, as in CommonMark. TOML (`+++`) takes any second
/// line. One predicate in `frontmatter.dart` owns the rule.

String _kinds(MarkdownDocument d) =>
    d.blocks.map((MarkdownBlockNode b) => b.runtimeType.toString()).join(',');

/// [text] with LF, CRLF and bare-CR line endings.
List<String> _lineEndingForms(String text) => <String>[
  text,
  text.replaceAll('\n', '\r\n'),
  text.replaceAll('\n', '\r'),
];

/// The opener rule stated independently of the implementation, for text
/// built from ASCII and U+00A0: line 1 is `---` or `+++` with trailing
/// whitespace only, ended by LF; for `---`, line 2 is not a terminated line
/// of spaces and tabs.
bool _ruleSays(String s) {
  final int nl = s.indexOf('\n');
  if (nl < 3) {
    return false;
  }
  final String line1 = s.substring(0, nl);
  final String fence = line1.substring(0, 3);
  if (fence != '---' && fence != '+++') {
    return false;
  }
  if (line1.substring(3).trimRight().isNotEmpty) {
    return false;
  }
  if (fence == '+++') {
    return true;
  }
  final int nl2 = s.indexOf('\n', nl + 1);
  if (nl2 == -1) {
    // The second line has not ended: the decision is still open.
    return true;
  }
  final String line2 = s.substring(nl + 1, nl2);
  return line2.runes.any((int r) => r != 0x20 && r != 0x09);
}

void main() {
  const MarkdownEngine engine = MarkdownEngine();
  const MarkdownEngine extended = MarkdownEngine(
    defaultOptions: MarkdownOptions.extended(),
  );

  group('full parse', () {
    test('a rule followed by a blank line opens no frontmatter, so a language '
        "model's answer keeps its rules and headings", () {
      const String text =
          '---\n\n## Summary\n\nSome text.\n\n---\n\n## Details\n\nMore.\n';
      for (final String form in _lineEndingForms(text)) {
        for (final MarkdownEngine e in <MarkdownEngine>[engine, extended]) {
          final MarkdownDocument d = e.parse(form);
          final String why = escapeForReport(form);
          expect(d.frontmatter, isNull, reason: why);
          expect(
            _kinds(d),
            'ThematicBreakNode,HeadingNode,ParagraphNode,ThematicBreakNode,'
            'HeadingNode,ParagraphNode',
            reason: why,
          );
          expect(d.outline.map((MarkdownOutlineItem o) => o.text), <String>[
            'Summary',
            'Details',
          ]);
        }
      }
    });

    test('a second line of spaces and tabs is blank, and trailing spaces on '
        'the first line keep it a rule', () {
      for (final String text in <String>[
        '---\n \t\nk: v\n---\nbody\n',
        '---   \n\nk: v\n---\nbody\n',
        '---\t\n  \nk: v\n...\nbody\n',
      ]) {
        for (final String form in _lineEndingForms(text)) {
          final MarkdownDocument d = engine.parse(form);
          expect(d.frontmatter, isNull, reason: escapeForReport(form));
          expect(
            d.blocks.first,
            isA<ThematicBreakNode>(),
            reason: escapeForReport(form),
          );
        }
      }
    });

    test('a second line holding U+00A0 is not blank, so the document opens '
        'frontmatter', () {
      for (final String form in _lineEndingForms('---\n \nk: v\n---\nbody\n')) {
        final MarkdownDocument d = engine.parse(form);
        expect(d.frontmatter, isNotNull, reason: escapeForReport(form));
        expect(d.frontmatter!.raw, ' \nk: v');
        expect(_kinds(d), 'FrontmatterNode,ParagraphNode');
      }
    });

    test('TOML, an empty YAML region, a `...` closer and a closer inside a '
        'fence are unchanged', () {
      final Map<String, String> expected = <String, String>{
        '+++\n\nk = 1\n+++\nbody\n': '\nk = 1',
        '---\n---\n': '',
        '---\nk: v\n...\nbody\n': 'k: v',
        '---\nk: v\n```\n---\n```\n': 'k: v\n```',
      };
      expected.forEach((String text, String raw) {
        for (final String form in _lineEndingForms(text)) {
          final MarkdownDocument d = engine.parse(form);
          expect(d.frontmatter, isNotNull, reason: escapeForReport(form));
          expect(d.frontmatter!.raw, raw, reason: escapeForReport(form));
        }
      });
      final MarkdownDocument toml = engine.parse('+++\n\nk = 1\n+++\nbody\n');
      expect(toml.frontmatter!.format, 'toml');
    });

    test('a rule and a blank line then a key and a closer are no frontmatter '
        'in any line-ending form, the closer included', () {
      for (final String form in _lineEndingForms(
        '---\n\ntitle: x\n---\n\nbody\n',
      )) {
        final MarkdownDocument d = engine.parse(form);
        expect(d.frontmatter, isNull, reason: escapeForReport(form));
      }
    });
  });

  test('one predicate: tryParseFrontmatter finds frontmatter only after an '
      'opener, and the opener predicate states the rule', () {
    const List<String> alphabet = <String>[
      '-',
      '+',
      ' ',
      '\t',
      'a',
      '.',
      ' ',
      '\n',
    ];
    int checked = 0;
    void visit(String s, int depth) {
      final bool opener = hasFrontmatterOpenerLine(s);
      if (tryParseFrontmatter(s) != null && !opener) {
        fail('frontmatter without an opener: ${escapeForReport(s)}');
      }
      if (opener != _ruleSays(s)) {
        fail(
          'opener ${escapeForReport(s)}: predicate $opener, rule '
          '${_ruleSays(s)}',
        );
      }
      final int c = frontmatterOpenerChar(s);
      if (opener && c != s.codeUnitAt(0)) {
        fail('opener character of ${escapeForReport(s)}: $c');
      }
      checked++;
      if (depth == 8) {
        return;
      }
      for (final String next in alphabet) {
        visit('$s$next', depth + 1);
      }
    }

    visit('', 0);
    expect(checked, 19173961);
  });

  test('the closer predicate accepts the closers of each opener only', () {
    bool closes(String line, int opener) =>
        isFrontmatterCloserLine(line, 0, line.length, opener);
    expect(closes('---', 0x2D), isTrue);
    expect(closes('...  ', 0x2D), isTrue);
    expect(closes('+++', 0x2D), isFalse);
    expect(closes('+++\t', 0x2B), isTrue);
    expect(closes('---', 0x2B), isFalse);
    expect(closes('...', 0x2B), isFalse);
    expect(closes(' ---', 0x2D), isFalse);
    expect(closes('--', 0x2D), isFalse);
  });

  group('incremental edits of the first two lines', () {
    const IncrementalMarkdownParser parser = IncrementalMarkdownParser();

    void expectEditExact(String before, int start, int oldEnd, String ins) {
      final MarkdownDocument prev = engine.parse(before);
      final String after =
          before.substring(0, start) + ins + before.substring(oldEnd);
      final IncrementalParseResult r = parser.parseIncremental(
        after,
        previousDocument: prev,
        editStartOffset: start,
        editOldEndOffset: oldEnd,
        editNewEndOffset: start + ins.length,
      );
      final MarkdownDocument full = engine.parse(after);
      final String why =
          '${escapeForReport(before)} -> ${escapeForReport(after)}';
      expect(sameDocument(r.document, full), isTrue, reason: why);
      expect(r.document.frontmatter?.raw, full.frontmatter?.raw, reason: why);
      expect(blockSpans(r.document), blockSpans(full), reason: why);
    }

    test('inserting a key into a blank second line opens frontmatter', () {
      expectEditExact('---\n\nbody\n\n---\n\nmore\n', 4, 4, 'title: x');
    });

    test('typing into a whitespace-only second line opens frontmatter', () {
      expectEditExact('---\n  \nbody\n\n---\n\nmore\n', 6, 6, 'x');
    });

    test('blanking a key on the second line closes no frontmatter', () {
      expectEditExact('---\ntitle: x\n\nbody\n\n---\n\nmore\n', 4, 12, '');
    });

    test('editing the third line only keeps the rule', () {
      expectEditExact('---\n\nbody\n\n---\n\nmore\n', 5, 9, 'text');
    });

    test('inserting into a TOML second line keeps the frontmatter', () {
      expectEditExact('+++\n\nbody\n\n+++\n\nmore\n', 4, 4, 'k = 1');
    });
  });
}
