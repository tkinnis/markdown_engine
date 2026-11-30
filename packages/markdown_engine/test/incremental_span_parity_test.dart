import 'package:markdown_engine/markdown_engine.dart';
import 'package:test/test.dart';

const MarkdownEngine _engine = MarkdownEngine();
const IncrementalMarkdownParser _parser = IncrementalMarkdownParser(
  engine: _engine,
);

MarkdownDocument _edit(String before, int at, int oldEnd, String insert) {
  final String after =
      before.substring(0, at) + insert + before.substring(oldEnd);
  final MarkdownDocument prev = _engine.parse(before);
  // The outline is resolved, so the edit shifts it instead of rebuilding it.
  expect(prev.outline, isNotNull);
  final IncrementalParseResult r = _parser.parseIncremental(
    after,
    previousDocument: prev,
    editStartOffset: at,
    editOldEndOffset: oldEnd,
    editNewEndOffset: at + insert.length,
  );
  expect(
    r.reusedBlockCount,
    greaterThan(0),
    reason: 'the edit takes the windowed path',
  );
  return r.document;
}

void _expectFresh(MarkdownDocument inc) {
  final MarkdownDocument fresh = _engine.parse(inc.source);
  expect(inc.toHtml(), fresh.toHtml());
  expect(
    inc.blocks.map((MarkdownBlockNode b) => b.span).toList(),
    fresh.blocks.map((MarkdownBlockNode b) => b.span).toList(),
  );
  expect(
    inc.linkDefinitions.keys.toList(),
    fresh.linkDefinitions.keys.toList(),
  );
  for (final String k in fresh.linkDefinitions.keys) {
    expect(inc.linkDefinitions[k], fresh.linkDefinitions[k], reason: k);
    expect(
      inc.linkDefinitions[k].hashCode,
      fresh.linkDefinitions[k].hashCode,
      reason: k,
    );
  }
  expect(inc.outline, fresh.outline);
  expect(
    inc.outline.map((MarkdownOutlineItem o) => o.hashCode).toList(),
    fresh.outline.map((MarkdownOutlineItem o) => o.hashCode).toList(),
  );
}

void main() {
  group('a reparsed block keeps its trailing newline', () {
    test('a paragraph before a reused heading', () {
      final MarkdownDocument d = _edit(
        'Lead xxxxx\n\n# www.w.org y\n',
        4,
        10,
        '',
      );
      expect(
        d.blocks.first.span,
        const SourceSpan(
          startOffset: 0,
          endOffset: 5,
          startLine: 1,
          endLine: 1,
        ),
      );
      _expectFresh(d);
    });
    test('a paragraph after a reused heading', () {
      final MarkdownDocument d = _edit(
        '# www.w.org y\n\nLead xxxxx\n',
        19,
        25,
        '',
      );
      expect(
        d.blocks.last.span,
        const SourceSpan(
          startOffset: 15,
          endOffset: 20,
          startLine: 3,
          endLine: 3,
        ),
      );
      _expectFresh(d);
    });
    test(
      'an unclosed fence at the end keeps its content',
      () => _expectFresh(_edit('a\n\n```\n', 6, 6, '\n')),
    );
    test(
      'indented code before trailing blank lines',
      () => _expectFresh(_edit('# H\n\n    code\n\n\n', 1, 1, 'x')),
    );
  });
  group('link definitions after the edit move with it', () {
    test('a left shift moves a suffix definition', () {
      final MarkdownDocument d = _edit(
        'Lead xxxxx\n\nmid\n\n[a]: /u\n\nsee [a]\n',
        4,
        10,
        '',
      );
      expect(
        d.linkDefinitions['a']!.span,
        const SourceSpan(
          startOffset: 11,
          endOffset: 18,
          startLine: 5,
          endLine: 5,
        ),
      );
      _expectFresh(d);
    });
    test(
      'a line shift with no length change moves a suffix definition',
      () => _expectFresh(
        _edit('Lead x\n\nmid\n\n[a]: /u\n\nsee [a]\n', 4, 5, '\n'),
      ),
    );
    test(
      'a definition before the edit stays put while one after it moves',
      () => _expectFresh(
        _edit(
          'see [a] [b]\n\n[a]: /u\n\nLead xxxxx\n\nmid\n\n[b]: /v\n',
          26,
          32,
          '',
        ),
      ),
    );
    test(
      'a definition at the start of the reused suffix moves',
      () =>
          _expectFresh(_edit('Lead xxxxx\n\n[a]: /u\n\nsee [a]\n', 4, 10, '')),
    );
  });
  group('outline items after the edit move with it', () {
    test('a line shift with no length change moves a suffix heading', () {
      final MarkdownDocument d = _edit('Lead x\n\nmid\n\n# H\n', 5, 6, '\n');
      expect(d.outline.single.line, 6);
      expect(
        d.outline.single.span,
        const SourceSpan(
          startOffset: 13,
          endOffset: 17,
          startLine: 6,
          endLine: 6,
        ),
      );
      _expectFresh(d);
    });
    test(
      'a left shift moves a suffix heading and keeps a prefix heading',
      () => _expectFresh(_edit('# A\n\nLead xxxxx\n\nmid\n\n# B\n', 9, 15, '')),
    );
  });
}
