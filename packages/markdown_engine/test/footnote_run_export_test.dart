/// The HTML export of a footnote section a run of raw HTML takes in: each
/// definition is written where the HTML parser leaves it, its Markdown as
/// Markdown, and its back references where the parser puts them.
///
/// The expected bodies are what GitHub's file view gives for the same
/// source, in the engine's own form of a reference, a section and a back
/// reference.
library;

import 'package:markdown_engine/markdown_engine.dart';
import 'package:test/test.dart';

const MarkdownEngine _engine = MarkdownEngine();
const IncrementalMarkdownParser _incremental = IncrementalMarkdownParser(
  engine: _engine,
);

const List<({String name, MarkdownOptions options})> _presets =
    <({String name, MarkdownOptions options})>[
      (name: 'github', options: MarkdownOptions.github()),
      (name: 'resolveHtml', options: MarkdownOptions(resolveHtml: true)),
    ];

/// [body] with its shorthand written out: `[REF a 1]` is the first
/// reference to `a`, number 1; `[SECTION]` the opening of the section and
/// its list; `[LI a]` the item of definition `a`; `[BR a 1]` the back
/// reference to its first reference and `[BR a 1-2]` to its second.
String _expand(String body) => body
    .replaceAllMapped(
      RegExp(r'\[REF (\w+?)(-\d+)? (\d+)\]'),
      (Match m) =>
          '<sup class="footnote-ref"><a href="#fn-${m[1]}" '
          'id="fnref-${m[1]}${m[2] ?? ''}" data-footnote-ref>${m[3]}</a></sup>',
    )
    .replaceAllMapped(
      RegExp(r'\[BR (\w+) (\d+)(-\d+)?\]'),
      (Match m) =>
          '<a href="#fnref-${m[1]}${m[3] ?? ''}" class="footnote-backref" '
          'data-footnote-backref '
          'data-footnote-backref-idx="${m[2]}${m[3] ?? ''}" '
          'aria-label="Back to reference ${m[2]}${m[3] ?? ''}">↩'
          '${m[3] == null ? '' : '<sup class="footnote-ref">${m[3]!.substring(1)}</sup>'}</a>',
    )
    .replaceAllMapped(
      RegExp(r'\[LI (\w+)\]'),
      (Match m) => '<li id="fn-${m[1]}">',
    )
    .replaceAll(
      '[SECTION]',
      '<section class="footnotes" data-footnotes>\n<ol>',
    );

String _html(MarkdownDocument document) => document.toHtml().trimRight();

MarkdownDocument _stream(String source, MarkdownOptions options, int size) {
  final StreamingMarkdownController controller = StreamingMarkdownController(
    engine: _engine,
    options: options,
  );
  for (int i = 0; i < source.length; i += size) {
    final int end = i + size < source.length ? i + size : source.length;
    controller.append(source.substring(i, end));
  }
  return controller.finish();
}

/// [after] reached by one edit of [before].
MarkdownDocument _edited(String before, String after, MarkdownOptions options) {
  int start = 0;
  while (start < before.length &&
      start < after.length &&
      before.codeUnitAt(start) == after.codeUnitAt(start)) {
    start++;
  }
  int tail = 0;
  while (tail < before.length - start &&
      tail < after.length - start &&
      before.codeUnitAt(before.length - 1 - tail) ==
          after.codeUnitAt(after.length - 1 - tail)) {
    tail++;
  }
  return _incremental
      .parseIncremental(
        after,
        previousDocument: _engine.parse(before, options: options),
        editStartOffset: start,
        editOldEndOffset: before.length - tail,
        editNewEndOffset: after.length - tail,
        options: options,
      )
      .document;
}

/// Expects [source] to export as [body] under both presets, parsed whole,
/// streamed in chunks of one and three code units, and reached by an edit
/// before the footnotes, inside them and at the end.
void _expectBody(String source, String body, {String? resolveHtml}) {
  for (final ({String name, MarkdownOptions options}) preset in _presets) {
    final MarkdownOptions options = preset.options;
    final String expected = _expand(
      preset.name == 'resolveHtml' ? resolveHtml ?? body : body,
    ).trimRight();
    final String label = '${preset.name}: $source';
    expect(
      _html(_engine.parse(source, options: options)),
      expected,
      reason: label,
    );
    for (final int size in const <int>[1, 3]) {
      expect(
        _html(_stream(source, options, size)),
        expected,
        reason: 'streamed by $size, $label',
      );
    }
    final int inside = source.indexOf(RegExp(r'\]: \w')) + 4;
    for (final String before in <String>[
      'q$source',
      source.replaceRange(inside, inside, 'q'),
      '${source}q\n',
      source.substring(0, source.length - 2),
    ]) {
      expect(
        _html(_edited(before, source, options)),
        expected,
        reason: 'edited from $before, $label',
      );
    }
  }
}

void main() {
  group('A footnote definition whose raw HTML stays open', () {
    test('holds the Markdown after the tag inside the element', () {
      _expectBody(
        'x[^a]\n\n[^a]: t\n\n    <ul><li>\n\n    *i0*\n',
        '<p>x[REF a 1]</p>\n[SECTION]\n[LI a]\n<p>t</p>\n<ul><li>\n'
            '<p><em>i0</em> [BR a 1]</p>\n</li>\n</ul></li></ol>\n</section>\n',
      );
    });

    test('is written once where a raw element before it holds the section', () {
      _expectBody(
        'x[^a]\n\n[^a]: t\n\n    <ul><li>\n\n    *i0*\n\nz\n\n<div>\n\n'
            '<ul><li>\n\n*m*\n',
        '<p>x[REF a 1]</p>\n<p>z</p>\n<div>\n<ul><li>\n<p><em>m</em></p>\n'
            '[SECTION]\n[LI a]\n<p>t</p>\n<ul><li>\n'
            '<p><em>i0</em> [BR a 1]</p>\n</li>\n</ul></li></ol>\n</section>\n'
            '</li></ul></div>',
      );
      _expectBody(
        'x[^a]\n\n<div>\n\n[^a]: t\n\n    <ol><li>\n\n    *i0*\n\n    tail\n',
        '<p>x[REF a 1]</p>\n<div>\n[SECTION]\n[LI a]\n<p>t</p>\n<ol><li>\n'
            '<p><em>i0</em></p>\n<p>tail [BR a 1]</p>\n</li>\n</ol>\n'
            '</li></ol></section>\n</div>',
      );
    });

    test('takes the definitions after it into the element', () {
      _expectBody(
        'x[^a] y[^b]\n\n[^a]: t\n\n    <ul><li>\n\n    *i0*\n\n[^b]: second\n',
        '<p>x[REF a 1] y[REF b 2]</p>\n[SECTION]\n[LI a]\n<p>t</p>\n'
            '<ul><li>\n<p><em>i0</em> [BR a 1]</p>\n</li>\n[LI b]\n'
            '<p>second [BR b 2]</p>\n</li>\n</ul></li></ol>\n</section>\n',
      );
      _expectBody(
        'x[^a] y[^b]\n\n[^a]: t\n\n    <ul><li>\n\n    - *i0*\n\n'
            '[^b]: second\n\n    <table><tr><td>\n\n    **c**\n\n'
            '    </td></tr></table>\n',
        '<p>x[REF a 1] y[REF b 2]</p>\n[SECTION]\n[LI a]\n<p>t</p>\n'
            '<ul><li>\n<ul>\n<li><em>i0</em></li>\n</ul>\n[BR a 1]\n</li>\n'
            '[LI b]\n<p>second</p>\n<table><tbody><tr><td>\n'
            '<p><strong>c</strong></p>\n</td></tr></tbody></table>\n'
            '[BR b 2]\n</li>\n</ul></li></ol>\n</section>\n',
      );
    });

    test('takes its back references inside the element when its last block '
        'is not a paragraph', () {
      _expectBody(
        'x[^a]\n\n[^a]: t\n\n    <ul><li>\n',
        '<p>x[REF a 1]</p>\n[SECTION]\n[LI a]\n<p>t</p>\n<ul><li>\n'
            '[BR a 1]\n</li>\n</ul></li></ol>\n</section>\n',
      );
      _expectBody(
        'x[^a]\n\n[^a]: t\n\n    <details><summary>s\n',
        '<p>x[REF a 1]</p>\n[SECTION]\n[LI a]\n<p>t</p>\n'
            '<details><summary>s\n[BR a 1]\n</summary></details></li>\n'
            '</ol>\n</section>\n',
      );
      _expectBody(
        'x[^a] y[^a]\n\n[^a]: t\n\n    <ul><li>\n\n    ```\n    code\n'
            '    ```\n',
        '<p>x[REF a 1] y[REF a-2 1]</p>\n[SECTION]\n[LI a]\n<p>t</p>\n'
            '<ul><li>\n<pre><code>code\n</code></pre>\n[BR a 1] [BR a 1-2]\n'
            '</li>\n</ul></li></ol>\n</section>\n',
      );
      _expectBody(
        'x[^a]\n\n[^a]: t\n\n    - m\n\n      <ul><li>\n\n      n\n',
        '<p>x[REF a 1]</p>\n[SECTION]\n[LI a]\n<p>t</p>\n<ul>\n<li>\n'
            '<p>m</p>\n<ul><li>\n<p>n</p>\n</li>\n</ul>\n[BR a 1]\n</li>\n'
            '</ul></li></ol>\n</section>\n',
      );
    });

    test('puts its back references before a raw table that cannot hold '
        'them', () {
      _expectBody(
        'x[^a]\n\n[^a]: t\n\n    <table><tr>\n\n    *x*\n',
        '<p>x[REF a 1]</p>\n[SECTION]\n[LI a]\n<p>t</p>\n'
            '<p><em>x</em> [BR a 1]</p><table><tbody><tr>\n\n\n\n\n'
            '</tr></tbody></table></li></ol></section>',
      );
      _expectBody(
        'x[^a]\n\n[^a]: t\n\n    <table><tr>\n',
        '<p>x[REF a 1]</p>\n[SECTION]\n[LI a]\n<p>t</p>\n'
            '[BR a 1]<table><tbody><tr>\n\n\n\n\n'
            '</tr></tbody></table></li></ol></section>',
      );
    });
  });

  group('A footnote definition whose last paragraph raw HTML splits', () {
    test('has its back references after the text the block left', () {
      _expectBody(
        'x[^a]\n\n[^a]: t <div>b</div> c\n    d\n',
        '<p>x[REF a 1]</p>\n[SECTION]\n[LI a]\n<p>t </p><div>b</div> c\n'
            'd [BR a 1]<p></p>\n</li>\n</ol>\n</section>\n',
      );
    });

    test('has them inside the paragraph an inline tag from before it ends '
        'in', () {
      _expectBody(
        'x[^a]\n\n[^a]: t\n\n    <b>x\n\n    last</b> y\n',
        '<p>x[REF a 1]</p>\n[SECTION]\n[LI a]\n<p>t</p>\n<p><b>x</b></p>'
            '<b>\n</b><p><b>last</b> y [BR a 1]</p>\n</li>\n</ol>\n'
            '</section>\n',
      );
    });

    test('has them on their own line when text follows the block in no '
        'paragraph', () {
      _expectBody(
        'x[^n]\n\n[^n]: intro\n\n    a <div>\n    b\n    </div> c\n    d\n',
        '<p>x[REF n 1]</p>\n[SECTION]\n[LI n]\n<p>intro</p>\n<p>a </p><div>\n'
            'b<p></p>\n</div> c\nd\n[BR n 1]\n</li>\n</ol>\n</section>\n',
      );
    });

    test('has them before a table the paragraph opens, and the space before '
        'them inside it', () {
      _expectBody(
        'x[^a]\n\n[^a]: t <table>\n',
        '<p>x[REF a 1]</p>\n[SECTION]\n[LI a]\n<p>t </p>[BR a 1]<p></p>'
            '<table> \n\n\n\n</table></li></ol></section>',
      );
      _expectBody(
        'x[^a]\n\n[^a]: t\n\n    <table>\n\n    last\n',
        '<p>x[REF a 1]</p>\n[SECTION]\n[LI a]\n<p>t</p>\n'
            '<p>last [BR a 1]</p><table>\n\n\n\n\n</table></li></ol></section>',
      );
    });

    test('has them after the section its own end tag closed, with the '
        'definitions after it', () {
      _expectBody(
        'x[^n]\n\n[^n]: a </section> b\n',
        '<p>x[REF n 1]</p>\n[SECTION]\n[LI n]\n<p>a </p></li></ol></section> b '
            '[BR n 1]<p></p>',
      );
      _expectBody(
        'x[^a] y[^b]\n\n[^a]: a </section> b\n\n[^b]: second\n',
        '<p>x[REF a 1] y[REF b 2]</p>\n[SECTION]\n[LI a]\n<p>a </p></li></ol>'
            '</section> b [BR a 1]<p></p>\n\n[LI b]\n<p>second [BR b 2]</p>\n'
            '</li>',
      );
    });

    test('has them after an image that a tag leaves outside the section, in '
        'a paragraph of its own', () {
      _expectBody(
        'x[^a]\n\n[^a]: t </section>![i](/i.png) b\n',
        '<p>x[REF a 1]</p>\n[SECTION]\n[LI a]\n<p>t </p></li></ol></section>'
            '<p><img src="/i.png" alt="i" /></p> b [BR a 1]<p></p>',
      );
    });

    test('keeps the space before them out of its text', () {
      for (final ({String name, MarkdownOptions options}) preset in _presets) {
        for (final (String source, String text) in const <(String, String)>[
          ('x[^a]\n\n[^a]: t\n\n    <b>x\n\n    last</b> y\n', 'last y'),
          (
            'x[^a]\n\n[^a]: t\n\n    <b>\n\n    i</b>\n\n    last *p*\n',
            'last p',
          ),
        ]) {
          final String plain = _engine
              .parse(source, options: preset.options)
              .footnotes
              .single
              .toPlainText();
          expect(plain, endsWith(text), reason: '${preset.name}: $source');
        }
      }
    });
  });

  test('A definition whose raw end tags close the list leaves the rest of '
      'the section outside it', () {
    _expectBody(
      'x[^a] y[^b]\n\n[^a]: t\n\n    </li></ol>\n\n    stray\n\n'
          '[^b]: second\n',
      '<p>x[REF a 1] y[REF b 2]</p>\n[SECTION]\n[LI a]\n<p>t</p>\n'
          '</li></ol>\n<p>stray [BR a 1]</p>\n\n[LI b]\n'
          '<p>second [BR b 2]</p>\n</li>\n\n</section>\n',
    );
  });

  test('A definition whose raw element closes inside it ends with its back '
      'references in its last paragraph', () {
    _expectBody(
      'x[^a]\n\n[^a]: t\n\n    <blockquote>\n\n    *i0*\n\n    ### h\n\n'
          '    </blockquote>\n\n    last *p*\n',
      '<p>x[REF a 1]</p>\n[SECTION]\n[LI a]\n<p>t</p>\n<blockquote>\n'
          '<p><em>i0</em></p>\n<h3 id="user-content-h">h</h3>\n'
          '</blockquote>\n<p>last <em>p</em> [BR a 1]</p>\n</li>\n</ol>\n'
          '</section>\n',
    );
  });

  group('A definition whose raw HTML runs to its end', () {
    test('has its back references inside a paragraph the open element '
        'holds', () {
      _expectBody(
        'x[^a]\n\n[^a]: <dl><dt>t\n\n    t\n',
        '<p>x[REF a 1]</p>\n[SECTION]\n[LI a]\n<dl><dt>t\n<p>t [BR a 1]</p>\n'
            '</dt></dl></li>\n</ol>\n</section>',
      );
      _expectBody(
        'x[^a]\n\n[^a]: <p><b>k\n\n    last\n',
        '<p>x[REF a 1]</p>\n[SECTION]\n[LI a]\n<p><b>k\n</b></p>'
            '<p><b>last [BR a 1]</b></p><b>\n</b></li><b>\n</b></ol><b>\n'
            '</b></section><b>\n</b>',
      );
    });

    test('has them after its thematic break, before the definition a run '
        'opens in', () {
      _expectBody(
        'x[^a] y[^b]\n\n[^a]: ---\n\n[^b]: second <i>k\n\n    <div>\n',
        '<p>x[REF a 1] y[REF b 2]</p>\n[SECTION]\n[LI a]\n<hr />\n[BR a 1]\n'
            '</li>\n[LI b]\n<p>second <i>k</i></p><i>\n<div>\n[BR b 2]\n'
            '</div></i></li><i>\n</i></ol><i>\n</i></section><i>\n</i>',
      );
    });

    test('has them on their own when it is empty', () {
      _expectBody(
        'x[^a] y[^b]\n\n<b>\n\n[^a]:\n\n[^b]: k\n',
        '<p>x[REF a 1] y[REF b 2]</p>\n<b>\n[SECTION]\n[LI a]\n[BR a 1]\n'
            '</li>\n[LI b]\n<p>k [BR b 2]</p>\n</li>\n</ol>\n</section>\n</b>',
      );
      _expectBody(
        'x[^a] y[^b]\n\n[^a]: <b>\n\n[^b]:\n',
        '<p>x[REF a 1] y[REF b 2]</p>\n[SECTION]\n[LI a]\n<b>\n[BR a 1]\n'
            '</b></li><b>\n[LI b]\n[BR b 2]\n</li>\n</b></ol><b>\n'
            '</b></section><b>\n</b>',
      );
    });

    test('has them before a table whose column group is open, and the space '
        'before them in the group', () {
      _expectBody(
        'x[^a]\n\n[^a]: w<table><colgroup>\n',
        '<p>x[REF a 1]</p>\n[SECTION]\n[LI a]\n<p>w</p>[BR a 1]<p></p>'
            '<table> \n\n\n\n</table></li></ol></section>',
      );
    });
  });

  group('A definition whose last paragraph a raw block tag ends', () {
    test('has its back references once, after the text that follows the '
        'tag', () {
      _expectBody(
        'x[^a]\n\n[^a]: a <div>b\n',
        '<p>x[REF a 1]</p>\n[SECTION]\n[LI a]\n<p>a </p><div>b [BR a 1]<p>'
            '</p>\n</div></li>\n</ol>\n</section>\n',
      );
      _expectBody(
        'x[^a]\n\n[^a]: a <ul><li>b\n',
        '<p>x[REF a 1]</p>\n[SECTION]\n[LI a]\n<p>a </p><ul><li>b [BR a 1]'
            '<p></p>\n</li>\n</ul></li></ol>\n</section>\n',
      );
      _expectBody(
        'x[^a]\n\n[^a]: a <table><tr><td>b\n',
        '<p>x[REF a 1]</p>\n[SECTION]\n[LI a]\n<p>a </p><table><tbody><tr>'
            '<td>b [BR a 1]<p></p>\n\n\n\n</td></tr></tbody></table></li>'
            '</ol></section>',
      );
    });

    test('has them on their own line after an element a later block ends', () {
      _expectBody(
        'x[^a]\n\n[^a]: <div>\n\n    *p*\n\n    </div>\n',
        '<p>x[REF a 1]</p>\n[SECTION]\n[LI a]\n<div>\n<p><em>p</em></p>\n'
            '</div>\n[BR a 1]\n</li>\n</ol>\n</section>\n',
      );
    });
  });

  group('A definition whose last paragraph leaves an inline tag open', () {
    test('has its back references inside the element', () {
      _expectBody(
        'x[^a]\n\n[^a]: <del>t\n',
        '<p>x[REF a 1]</p>\n[SECTION]\n[LI a]\n<p><del>t [BR a 1]</del></p>\n'
            '</li>\n</ol>\n</section>\n',
      );
      _expectBody(
        'x[^a]\n\n[^a]: <b>x\n\n    y</b>\n\n    <del>t\n',
        '<p>x[REF a 1]</p>\n[SECTION]\n[LI a]\n<p><b>x</b></p><b>\n</b><p>'
            '<b>y</b></p>\n<p><del>t [BR a 1]</del></p>\n</li>\n</ol>\n'
            '</section>\n',
      );
    });

    test('has the space inside an open link, and the back references after '
        'it', () {
      _expectBody(
        'x[^a]\n\n[^a]: <a href="/u">t\n',
        '<p>x[REF a 1]</p>\n[SECTION]\n[LI a]\n<p><a href="/u">t </a>'
            '[BR a 1]</p>\n</li>\n</ol>\n</section>\n',
      );
      _expectBody(
        'x[^a]\n\n<div>\n\n[^a]: <a href="/u">t\n',
        '<p>x[REF a 1]</p>\n<div>\n[SECTION]\n[LI a]\n<p><a href="/u">t </a>'
            '[BR a 1]</p>\n</li>\n</ol>\n</section>\n</div>',
      );
    });

    test('is one paragraph node when the tag is closed', () {
      for (final ({String name, MarkdownOptions options}) preset in _presets) {
        final FootnoteDefinitionNode definition = _engine
            .parse(
              'x[^a]\n\n[^a]: <b>x\n\n    y</b>\n\n    <del>t</del>\n',
              options: preset.options,
            )
            .footnotes
            .single;
        expect(
          definition.children.last,
          isA<ParagraphNode>(),
          reason: preset.name,
        );
      }
    });
  });

  group('A definition a select holds', () {
    test('has its number and its arrows as text', () {
      _expectBody(
        'x[^a]\n\n[^a]: <select>t\n',
        '<p>x[REF a 1]</p>\n[SECTION]\n[LI a]\n<p>t ↩\n\n\n\n</p></li></ol>'
            '</section>',
      );
      _expectBody(
        '<select>[^a]\n\n[^a]: note\n',
        '<p>1\n\n\n\nnote ↩\n\n\n\n</p>',
      );
      _expectBody(
        '<table><select>\n\n[^a]\n\n[^a]: note\n',
        '\n1\n\n\n\nnote ↩\n\n\n\n<table></table>',
      );
    });
  });

  group('The back references of a definition referred to twice', () {
    test('move in front of a table, the spaces between them staying in it', () {
      _expectBody(
        'x[^a] y[^a]\n\n[^a]: t <table>\n',
        '<p>x[REF a 1] y[REF a-2 1]</p>\n[SECTION]\n[LI a]\n<p>t </p>'
            '[BR a 1][BR a 1-2]<p></p><table>  \n\n\n\n</table></li></ol>'
            '</section>',
      );
      _expectBody(
        'x[^a] y[^a]\n\n[^a]: t\n\n    <table><tr>\n',
        '<p>x[REF a 1] y[REF a-2 1]</p>\n[SECTION]\n[LI a]\n<p>t</p>\n'
            '[BR a 1][BR a 1-2]<table><tbody><tr>\n \n\n\n\n</tr></tbody>'
            '</table></li></ol></section>',
      );
    });
  });

  test('A definition that ends in a drawing keeps its back references', () {
    _expectBody(
      'x[^a]\n\n<div>\n\n[^a]: <svg>\n',
      '<p>x[REF a 1]</p>\n<div>\n[SECTION]\n[LI a]\n\n[BR a 1]\n</li>\n</ol>\n'
          '</section>\n</div>',
    );
  });

  group('The nodes of a definition a run holds are those of its content', () {
    test('a paragraph ends with its text', () {
      for (final ({String name, MarkdownOptions options}) preset in _presets) {
        const String source = 'x[^a]\n\n[^a]: <p><b>k\n\n    last\n';
        final MarkdownBlockNode last = _engine
            .parse(source, options: preset.options)
            .footnotes
            .single
            .children
            .last;
        expect(last, isA<ParagraphNode>(), reason: preset.name);
        expect(last.span.endOffset, source.length - 1, reason: preset.name);
      }
    });

    test('an open tag ends with the text it holds, before the white space '
        'the paragraph ends in', () {
      for (final ({String name, MarkdownOptions options}) preset in _presets) {
        const String source = 'x[^a]\n\n[^a]: <b>k  ';
        final ParagraphNode last =
            _engine
                    .parse(source, options: preset.options)
                    .footnotes
                    .single
                    .children
                    .last
                as ParagraphNode;
        expect(
          last.children.last.span.endOffset,
          source.length - 2,
          reason: preset.name,
        );
      }
    });

    test('a paragraph a drawing ends reaches the end of its tag', () {
      for (final ({String name, MarkdownOptions options}) preset in _presets) {
        const String source = 'x[^a]\n\n[^a]: w<svg>\n';
        final MarkdownBlockNode last = _engine
            .parse(source, options: preset.options)
            .footnotes
            .single
            .children
            .last;
        expect(last, isA<ParagraphNode>(), reason: preset.name);
        expect(last.span.endOffset, source.length - 1, reason: preset.name);
      }
    });

    test('an image keeps the span of its tag', () {
      for (final ({String name, MarkdownOptions options}) preset in _presets) {
        const String tag = '<img src="/i.png">';
        const String source = 'x[^a]\n\n[^a]: $tag\n';
        final HtmlBlockNode block =
            _engine
                    .parse(source, options: preset.options)
                    .footnotes
                    .single
                    .children
                    .single
                as HtmlBlockNode;
        final MarkdownBlockNode image = block.resolvedBlocks.single;
        expect(
          source.substring(image.span.startOffset, image.span.endOffset),
          tag,
          reason: preset.name,
        );
      }
    });

    test('a tag reopened around the back references alone is no node', () {
      const String source = 'x[^a]\n\n[^a]: *s <b>42*\n';
      for (final ({String name, MarkdownOptions options}) preset in _presets) {
        final MarkdownDocument document = _engine.parse(
          source,
          options: preset.options,
        );
        final ParagraphNode paragraph =
            document.footnotes.single.children.single as ParagraphNode;
        expect(
          paragraph.children.single,
          isA<EmphasisNode>(),
          reason: preset.name,
        );
      }
    });

    test('back references outside every item are no definition', () {
      for (final ({String name, MarkdownOptions options}) preset in _presets) {
        final MarkdownDocument document = _engine.parse(
          'x[^a] y[^b]\n\n<b>\n\n[^a]: <div></div></li> k\n\n[^b]: z\n',
          options: preset.options,
        );
        expect(
          <String>[
            for (final FootnoteDefinitionNode definition in document.footnotes)
              definition.label,
          ],
          <String>['a', 'b'],
          reason: preset.name,
        );
        expect(
          RegExp(
            r'^\d+\. ',
            multiLine: true,
          ).allMatches(document.toPlainText()).map((RegExpMatch m) => m[0]),
          <String>['1. ', '2. '],
          reason: preset.name,
        );
      }
    });
  });

  test('A reference added or removed before a definition a run holds '
      'changes its back references', () {
    const String one = 'x[^a]\n\ny\n\n[^a]: t\n\n    <ul><li>\n\n    *i0*\n';
    const String two =
        'x[^a]\n\ny[^a]\n\n[^a]: t\n\n    <ul><li>\n\n    *i0*\n';
    String bodyOf(String refs, String backs) => _expand(
      '<p>x[REF a 1]</p>\n<p>y$refs</p>\n[SECTION]\n[LI a]\n<p>t</p>\n'
      '<ul><li>\n<p><em>i0</em> $backs</p>\n</li>\n</ul></li></ol>\n'
      '</section>',
    );
    final String oneBody = bodyOf('', '[BR a 1]');
    final String twoBody = bodyOf('[REF a-2 1]', '[BR a 1] [BR a 1-2]');
    for (final ({String name, MarkdownOptions options}) preset in _presets) {
      final MarkdownOptions options = preset.options;
      expect(_html(_edited(one, two, options)), twoBody, reason: preset.name);
      expect(_html(_edited(two, one, options)), oneBody, reason: preset.name);
      const String late = '$one\ny[^a]\n';
      final String lateBody = twoBody
          .replaceFirst('<p>y${_expand('[REF a-2 1]')}</p>', '<p>y</p>')
          .replaceFirst(
            '<section',
            '<p>y${_expand('[REF a-2 1]')}</p>\n<section',
          );
      for (final int size in const <int>[1, 3]) {
        expect(
          _html(_stream(late, options, size)),
          lateBody,
          reason: '${preset.name} streamed by $size',
        );
      }
    }
  });
}
