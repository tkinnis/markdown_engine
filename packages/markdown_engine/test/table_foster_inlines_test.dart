/// Markdown a raw table's insertion modes read: text and the line breaks in
/// it are read as one run of characters, and every other inline as the
/// element it is written with, so both move in front of the table together.
///
/// The expected bodies are what GitHub gives for the same source, in the
/// engine's own form of a line break.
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

const List<({String name, MarkdownOptions options})> _comment =
    <({String name, MarkdownOptions options})>[
      (name: 'githubComment', options: MarkdownOptions.githubComment()),
    ];

const List<({String name, MarkdownOptions options})> _github =
    <({String name, MarkdownOptions options})>[
      (name: 'github', options: MarkdownOptions.github()),
    ];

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

/// [source] reached by inserting the character at [at].
MarkdownDocument _typedAt(String source, int at, MarkdownOptions options) {
  final String before = source.replaceRange(at, at + 1, '');
  return _incremental
      .parseIncremental(
        source,
        previousDocument: _engine.parse(before, options: options),
        editStartOffset: at,
        editOldEndOffset: at,
        editNewEndOffset: at + 1,
        options: options,
      )
      .document;
}

/// Expects [source] to export as [body] under [presets], parsed whole,
/// streamed in chunks of one and three code units, and reached by typing any
/// one of its characters.
void _expectBody(
  String source,
  String body, {
  List<({String name, MarkdownOptions options})> presets = _presets,
}) {
  final String expected = body.trimRight();
  for (final ({String name, MarkdownOptions options}) preset in presets) {
    final MarkdownOptions options = preset.options;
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
    for (int at = 0; at < source.length; at++) {
      expect(
        _html(_typedAt(source, at, options)),
        expected,
        reason: 'typed at $at, $label',
      );
    }
  }
}

void main() {
  group('A line break in text a raw table puts in front of itself', () {
    test('moves with the text around it', () {
      _expectBody(
        '<table><tr>\n\na <div>b</div> c\nd\n',
        '<p>a </p><div>b</div> c\nd<p></p><table><tbody><tr>\n\n'
            '</tr></tbody></table>',
      );
      _expectBody(
        '<table>\n\na <div>b</div> c\nd\n',
        '<p>a </p><div>b</div> c\nd<p></p><table>\n\n</table>',
      );
      _expectBody(
        '- <table><tr>\n\n  a <div>b</div> c\n  d\n',
        '<ul>\n<li>\n<p>a </p><div>b</div> c\nd<p></p><table><tbody><tr>'
            '\n\n\n\n</tr></tbody></table></li></ul>',
      );
    });

    test('moves with the text around a comment', () {
      _expectBody(
        '<table>\n\na <div>b</div> k <!-- c --> x\ny<!-- d -->\nz\n',
        '<p>a </p><div>b</div> k  x\ny\nz<p></p><table>\n\n</table>',
      );
    });

    test('stays in the table where only white space is around it', () {
      _expectBody(
        '<table>\n\na <div>b</div> *c* *d*\n`e`\n*f*\n',
        '<p>a </p><div>b</div><em>c</em><em>d</em><code>e</code><em>f</em>'
            '<p></p><table>\n  \n\n\n</table>',
      );
      _expectBody(
        'a <table><colgroup>\n<col>\nb *c*\n',
        '<p>a </p><p></p>b *c*\n<table>\n\n</table>',
      );
      _expectBody(
        '<table>\n\na <div>b</div>\n`e`\n*k*\nx\n',
        '<p>a </p><div>b</div><code>e</code><em>k</em>\nx<p></p>'
            '<table>\n\n\n\n</table>',
      );
    });

    test('is an element of its own where it is written as a hard break', () {
      _expectBody(
        '<table>\n\na <div>b</div> c\nd\n',
        '<p>a </p><div>b</div> c<br />\nd<p></p><table>\n</table>',
        presets: _comment,
      );
      _expectBody(
        '<table>\n\na <div>b</div> *c*\n*d*\n',
        '<p>a </p><div>b</div><em>c</em><br />\n<em>d</em><p></p><table>\n'
            ' </table>',
        presets: _comment,
      );
    });

    test('is still an element when the tree is read again', () {
      _expectBody(
        '<table>\n\n[l](/l)<caption>*e*\n<b>k\n',
        '<p><a href="/l">l</a></p><em>e</em><br />\n<b>k<p></p></b><table>\n'
            '</table>',
        presets: _comment,
      );
    });

    test('leaves out of the text around it the tags beside it', () {
      const String source =
          '<table>\n\n</svg><a href="/u">\n\n`q` <caption>\nk\n';
      for (final ({String name, MarkdownOptions options}) preset in _presets) {
        expect(
          _engine.parse(source, options: preset.options).toPlainText(),
          isNot(contains('<')),
          reason: preset.name,
        );
      }
    });

    test('moves with white space a character reference writes', () {
      _expectBody(
        '<table>\n\na <div>b</div> c\n&#32;*d*\n',
        '<p>a </p><div>b</div> c\n <em>d</em><p></p><table>\n\n</table>',
      );
    });

    test('is a line break of the text in front of the table', () {
      for (final ({String name, MarkdownOptions options}) preset
          in <({String name, MarkdownOptions options})>[
            ..._presets,
            ..._comment,
          ]) {
        const String source = '<table>\n\na <div>b</div> c\nd\n';
        final MarkdownDocument document = _engine.parse(
          source,
          options: preset.options,
        );
        // A line break written as a line feed is white space in the text, and
        // one written as a hard break starts a line.
        expect(
          document.toPlainText(),
          contains(preset.options.softBreakAsHardBreak ? 'c\nd' : 'c d'),
          reason: preset.name,
        );
      }
    });

    test('stays a line break node over its line feed', () {
      const String source = '<table>\n\na *c*\nd\n';
      for (final ({String name, MarkdownOptions options}) preset in _presets) {
        final List<MarkdownInlineNode> line = _engine
            .parse(source, options: preset.options)
            .blocks
            .whereType<ParagraphNode>()
            .first
            .children;
        final SoftBreakNode lineBreak = line.whereType<SoftBreakNode>().single;
        expect(
          (lineBreak.span.startOffset, lineBreak.span.endOffset),
          (14, 15),
          reason: preset.name,
        );
      }
    });
  });

  group('An inline element a raw table cannot hold', () {
    test('moves in front of the table when it is a hard break', () {
      _expectBody(
        '<table>\n\na <div>b</div> c  \nd\n',
        '<p>a </p><div>b</div> c<br />\nd<p></p><table>\n\n</table>',
      );
    });

    test('moves in front of the table when it is a code span', () {
      _expectBody(
        '<table>\n\na <div>b</div> c `x` d\n',
        '<p>a </p><div>b</div> c <code>x</code> d<p></p><table>\n\n</table>',
      );
    });

    test('closes a column group and moves in front of its table', () {
      _expectBody(
        'a <table><colgroup>\n`x` y\n',
        '<p>a </p><code>x</code> y<p></p><table>\n\n</table>',
      );
    });
  });

  group('An inline in a template a raw table opens', () {
    test('moves in front of the table when it is an element', () {
      _expectBody(
        '<table>\n\n</a><tr><template>`q`\n',
        '<p></p><code>q</code><p></p><table>\n<tbody><tr>\n</tr></tbody>'
            '</table>',
      );
    });

    test('has the rows after it read as text', () {
      _expectBody(
        '<table>\n\n</a><tr><template>`q`<td>x\n',
        '<p></p><code>q</code>x<p></p><table>\n<tbody><tr>\n</tr></tbody>'
            '</table>',
      );
    });

    test('moves with its line break', () {
      _expectBody(
        '<table>\n\n</a><tr><template>a\nb `q`\n',
        '<p></p>a\nb <code>q</code><p></p><table>\n<tbody><tr>\n</tr>'
            '</tbody></table>',
      );
    });

    test('leaves the rows after it alone when it is a formula', () {
      _expectBody(
        'a <template>\$x\$<td>c</td></template> b\n',
        '<p>a <span class="math math-inline">\$x\$</span>c b</p>',
        presets: _github,
      );
      _expectBody(
        '<table>\n\n<template>\$x\$\n\n\n',
        '<p><span class="math math-inline">\$x\$</span>\n</p><table>\n'
            '</table>',
        presets: _github,
      );
      _expectBody(
        '<table>\n\n</a><tr><template>*a*\n\$x\$ b\n',
        '<p></p><em>a</em>\n<span class="math math-inline">\$x\$</span> b'
            '<p></p><table>\n<tbody><tr>\n</tr></tbody></table>',
        presets: _github,
      );
    });
  });

  group('A formula a raw table reads', () {
    test('is text beside the white space around it', () {
      _expectBody(
        '<table>\n\na <div>b</div> *c*\n\$x\$ b\n',
        '<p>a </p><div>b</div><em>c</em>\n<span class="math math-inline">'
            '\$x\$</span> b<p></p><table>\n \n</table>',
        presets: _github,
      );
    });
  });

  group('An inline in a raw select', () {
    test('leaves the characters it holds', () {
      _expectBody('a <select>`q` *e*</select> b\n', '<p>a q e b</p>');
      _expectBody('a <select>`q`\n*c*</select> b\n', '<p>a q\nc b</p>');
      _expectBody(
        'a <select>`q`\n*c*</select> b\n',
        '<p>a q\nc b</p>',
        presets: _comment,
      );
    });

    test('leaves the characters of an abbreviation', () {
      _expectBody(
        'a <select>x\n\nb HTML c\n\n</select> d\n\n*[HTML]: Hyper\n',
        '<p>a x\nb HTML c\n d</p>',
        presets: const <({String name, MarkdownOptions options})>[
          (name: 'resolveHtml', options: MarkdownOptions(resolveHtml: true)),
        ],
      );
    });

    test('leaves nothing when it is an image, a line feed when it breaks', () {
      _expectBody(
        'a <select>![i](/i.png) x  \nk</select> b\n',
        '<p>a  x\nk b</p>',
      );
    });
  });

  group('A code span after an open formatting element', () {
    test('is formatted in a cell', () {
      _expectBody(
        '<table><tr><td>\n\n<p><b>k\n\n`q` *r*\n',
        '<table><tbody><tr><td>\n<p><b>k\n</b></p><p><b><code>q</code> '
            '<em>r</em></b></p><b>\n</b></td></tr></tbody></table>',
      );
    });

    test('is formatted in a caption', () {
      _expectBody(
        '<table><caption>\n\n<p><b>k\n\n`q` *r*\n',
        '<p><b>k\n</b></p><p><b><code>q</code> <em>r</em></b></p><b>\n</b>'
            '<table>\n</table>',
      );
    });

    test('is formatted in front of a table', () {
      _expectBody(
        '<table>\n\n<p><b>k\n\n`q`\n`r`\n',
        '<p><b>k\n</b></p><p><b><code>q</code>\n<code>r</code></b></p>'
            '<table>\n\n</table>',
      );
    });
  });
}
