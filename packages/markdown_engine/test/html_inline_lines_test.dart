import 'package:markdown_engine/markdown_engine.dart';
import 'package:test/test.dart';

/// The children of [node], or an empty list for a leaf.
List<MarkdownInlineNode> _inlineChildren(MarkdownInlineNode node) =>
    switch (node) {
      StrongNode(:final List<MarkdownInlineNode> children) ||
      EmphasisNode(:final List<MarkdownInlineNode> children) ||
      StrikethroughNode(:final List<MarkdownInlineNode> children) ||
      HighlightNode(:final List<MarkdownInlineNode> children) ||
      SubscriptNode(:final List<MarkdownInlineNode> children) ||
      SuperscriptNode(:final List<MarkdownInlineNode> children) ||
      LinkNode(:final List<MarkdownInlineNode> children) ||
      ImageNode(:final List<MarkdownInlineNode> children) ||
      KbdInlineNode(:final List<MarkdownInlineNode> children) ||
      AbbrInlineNode(:final List<MarkdownInlineNode> children) ||
      AnchorInlineNode(:final List<MarkdownInlineNode> children) => children,
      _ => const <MarkdownInlineNode>[],
    };

/// One inline list of a converted fragment and the span whose lines its
/// nodes take: the block that holds it, a table cell for a cell's inlines,
/// and a definition group for its term.
typedef _Held = ({
  String holder,
  SourceSpan lines,
  List<MarkdownInlineNode> inlines,
});

/// Every inline list under [blocks], at any depth, with its holder.
List<_Held> _heldInlines(List<MarkdownBlockNode> blocks) {
  final List<_Held> out = <_Held>[];
  void walk(List<MarkdownBlockNode> level) {
    for (final MarkdownBlockNode b in level) {
      final String name = '${b.runtimeType}';
      switch (b) {
        case ParagraphNode():
          out.add((holder: name, lines: b.span, inlines: b.children));
        case HeadingNode():
          out.add((holder: name, lines: b.span, inlines: b.children));
        case TableNode():
          for (final List<TableCellNode> row in <List<TableCellNode>>[
            b.headers,
            ...b.rows,
          ]) {
            for (final TableCellNode cell in row) {
              out.add((
                holder: 'TableCellNode',
                lines: cell.span,
                inlines: cell.children,
              ));
              walk(cell.blocks);
            }
          }
          for (final List<MarkdownBlockNode> caption in b.captions) {
            walk(caption);
          }
        case DetailsBlockNode():
          out.add((holder: name, lines: b.span, inlines: b.summaryInlines));
          walk(b.children);
        case FigureBlockNode():
          out.add((holder: name, lines: b.span, inlines: b.captionInlines));
          walk(b.children);
        case DefinitionListNode():
          for (final DefinitionGroup g in b.groups) {
            out.add((
              holder: 'DefinitionGroup',
              lines: g.span,
              inlines: g.term,
            ));
            for (final List<MarkdownBlockNode> d in g.definitions) {
              walk(d);
            }
          }
        case BlockQuoteNode():
          walk(b.children);
        case AlertNode():
          walk(b.children);
        case ListNode():
          walk(b.items);
        case ListItemNode():
          walk(b.children);
        case AlignedBlockNode():
          walk(b.children);
        case HtmlBlockNode():
          walk(b.resolvedBlocks);
        default:
          break;
      }
    }
  }

  walk(blocks);
  return out;
}

/// Each inline under [held], at any depth, whose span is not
/// [SourceSpan.zero] and whose lines are not its holder's, described with
/// the source its span covers.
List<String> _offLines(List<_Held> held, String source) {
  final List<String> out = <String>[];
  for (final _Held h in held) {
    void walk(List<MarkdownInlineNode> level) {
      for (final MarkdownInlineNode node in level) {
        final SourceSpan s = node.span;
        if (s != SourceSpan.zero &&
            (s.startLine != h.lines.startLine ||
                s.endLine != h.lines.endLine)) {
          final String slice = source
              .substring(s.startOffset, s.endOffset)
              .replaceAll('\n', r'\n');
          out.add(
            '${node.runtimeType} "$slice" on ${s.startLine}-${s.endLine} in '
            '${h.holder} on ${h.lines.startLine}-${h.lines.endLine}',
          );
        }
        walk(_inlineChildren(node));
      }
    }

    walk(h.inlines);
  }
  return out;
}

/// [body] at the top level when [prefix] is empty, else in the container
/// [prefix] opens: `> ` a quote, `- ` a list item.
String _nested(String body, String prefix) {
  final String rest = prefix == '- ' ? '  ' : prefix;
  final List<String> lines = body.split('\n');
  return <String>[
    for (int i = 0; i < lines.length; i++)
      if (i == lines.length - 1 && lines[i].isEmpty)
        ''
      else
        '${i == 0 ? prefix : rest}${lines[i]}',
  ].join('\n');
}

/// Every math block under [blocks], at any depth, cells included.
List<MathBlockNode> _mathBlocks(List<MarkdownBlockNode> blocks) {
  final List<MathBlockNode> out = <MathBlockNode>[];
  void walk(List<MarkdownBlockNode> level) {
    for (final MarkdownBlockNode b in level) {
      switch (b) {
        case MathBlockNode():
          out.add(b);
        case TableNode():
          for (final List<TableCellNode> row in <List<TableCellNode>>[
            b.headers,
            ...b.rows,
          ]) {
            for (final TableCellNode cell in row) {
              walk(cell.blocks);
            }
          }
        case DetailsBlockNode():
          walk(b.children);
        case FigureBlockNode():
          walk(b.children);
        case BlockQuoteNode():
          walk(b.children);
        case ListNode():
          walk(b.items);
        case ListItemNode():
          walk(b.children);
        case AlignedBlockNode():
          walk(b.children);
        case HtmlBlockNode():
          walk(b.resolvedBlocks);
        default:
          break;
      }
    }
  }

  walk(blocks);
  return out;
}

const List<(String, MarkdownOptions)> _presets = <(String, MarkdownOptions)>[
  ('MarkdownOptions()', MarkdownOptions()),
  ('MarkdownOptions.github()', MarkdownOptions.github()),
];

void main() {
  const MarkdownEngine engine = MarkdownEngine();

  group('inlines built from an HTML block', () {
    test('take the lines of the converted block that holds them, at the top '
        'level, in a quote, in a list item and in a table cell, whose inlines '
        'take the cell\'s lines (mutation: an inline takes the lines its own '
        'offsets fall on)', () {
      // Each row: the source and the lines of the paragraph or cell holding
      // the inlines. The text `a\nb ` falls on the holder's first two lines
      // and the `<b>` on its last two, so neither falls on all of them.
      final List<(String, int, int)> rows = <(String, int, int)>[
        ('<div>\n<p>a\nb <b>c\nd</b></p>\n</div>\n', 2, 4),
        ('> <div>\n> <p>a\n> b <b>c\n> d</b></p>\n> </div>\n', 2, 4),
        ('- <div>\n  <p>a\n  b <b>c\n  d</b></p>\n  </div>\n', 2, 4),
        ('<table><tr>\n<td>a\nb <b>c\nd</b></td>\n</tr></table>\n', 2, 4),
      ];
      for (final (String name, MarkdownOptions options) in _presets) {
        for (final (String source, int start, int end) in rows) {
          final String why = '${source.replaceAll('\n', r'\n')}, $name';
          final MarkdownDocument doc = engine.parse(source, options: options);
          final List<_Held> held = _heldInlines(
            doc.blocks,
          ).where((_Held h) => h.inlines.isNotEmpty).toList();
          expect(held, hasLength(1), reason: why);
          final _Held h = held.single;
          expect(
            (h.lines.startLine, h.lines.endLine),
            (start, end),
            reason: '$why: holder',
          );
          final List<String> inlines = <String>[];
          void walk(List<MarkdownInlineNode> level) {
            for (final MarkdownInlineNode node in level) {
              inlines.add(
                '${node.runtimeType} '
                '${node.span.startLine}-${node.span.endLine}',
              );
              walk(_inlineChildren(node));
            }
          }

          walk(h.inlines);
          expect(inlines, <String>[
            'TextNode $start-$end',
            'StrongNode $start-$end',
            'TextNode $start-$end',
          ], reason: why);
        }
      }
    });

    test('take their holder\'s lines in every converted shape: a paragraph '
        'of bare inline content, a heading, a heading split around a block, '
        'a summary, a figure caption, a definition term, an anchor moved '
        'onto a paragraph, a table\'s first cell or a definition list\'s '
        'first term, a bold header cell, a block in a cell, a wrapper '
        'distributed over blocks and a nested table flattened into a cell '
        '(mutation: an inline takes the lines its own offsets fall on)', () {
      // Each row: an HTML block and the holder, under MarkdownOptions(), of
      // inlines that fall on fewer lines than it covers.
      final List<(String, String)> rows = <(String, String)>[
        ('<div>\na\n<b>b\nc</b>\n</div>\n', 'ParagraphNode'),
        ('<div>\n<h2>a\n<i>b\nc</i></h2>\n</div>\n', 'HeadingNode'),
        (
          '<div>\n<h2>a\n<i>b\nc</i>\n<div>d</div>\nafter</h2>\n</div>\n',
          'HeadingNode',
        ),
        (
          '<div>\n<details>\n<summary>s\n<b>t\nu</b></summary>\nbody\n'
              '</details>\n</div>\n',
          'DetailsBlockNode',
        ),
        (
          '<div>\n<figure>\nx\n<figcaption>c\n<b>d\ne</b></figcaption>\n'
              '</figure>\n</div>\n',
          'FigureBlockNode',
        ),
        // The group a `dt` opens ends at the last node before the list's end.
        (
          '<dl>\n<dt>T\n<b>x\ny</b></dt>\n<dd>d\n</dd>\nmore\n</dl>\n',
          'DefinitionGroup',
        ),
        // A group inside a `div` spans the `div`.
        (
          '<dl>\n<div>\n<dt>T\n<b>x\ny</b></dt>\n<dd>d</dd>\n</div>\n</dl>\n',
          'DefinitionGroup',
        ),
        // A group read through a `div` ends at the next `dt` inside another.
        (
          '<dl>\n<dt>T\n<b>x\ny</b></dt>\n<div>\n<dd>d</dd>\n</div>\n'
              '<div><dt>U</dt>\n<dd>e</dd></div>\n</dl>\n',
          'DefinitionGroup',
        ),
        // The anchor of the `<a id>` around the paragraph joins its inlines.
        (
          '<div>\n<a id="x">\n<p>a\n<b>b\nc</b></p>\n</a>\n</div>\n',
          'ParagraphNode',
        ),
        // The anchor around a table joins its first header cell's inlines.
        (
          '<div>\n<a id="x">\n<table>\n<tr><th>h\ni</th></tr>\n'
              '<tr><td>c</td></tr>\n</table>\n</a>\n</div>\n',
          'TableCellNode',
        ),
        // The anchor around a headerless table joins its first cell's.
        (
          '<div>\n<a id="x">\n<table>\n<tr><td>c\nd</td></tr>\n'
              '<tr><td>e</td></tr>\n</table>\n</a>\n</div>\n',
          'TableCellNode',
        ),
        // The anchor around a definition list joins its first group's term.
        (
          '<div>\n<a id="x">\n<dl>\n<dt>T\nU</dt>\n<dd>d</dd>\n'
              '<dt>V</dt>\n<dd>e</dd>\n</dl>\n</a>\n</div>\n',
          'DefinitionGroup',
        ),
        (
          '<table>\n<tr><th>h\n<i>i\nj</i></th></tr>\n<tr><td>c</td></tr>\n'
              '</table>\n',
          'TableCellNode',
        ),
        (
          '<table><tr>\n<td><p>a\n<b>b\nc</b></p>\n<p>d</p></td>\n'
              '</tr></table>\n',
          'ParagraphNode',
        ),
        (
          '<div>\n<b>\n<p>a\nb</p>\n<p>c\nd</p>\n</b>\n</div>\n',
          'ParagraphNode',
        ),
        (
          '<table><tr>\n<td>a\n<table><tr><td>b\nc</td></tr>\n<tr><td>d</td>'
              '</tr></table>\n</td>\n</tr></table>\n',
          'TableCellNode',
        ),
        (
          '<div>\n<p><a href="u">a\nb</a> <img src="i.png"\nalt="x"> '
              '<code>c\nd</code><br>\ne</p>\n</div>\n',
          'ParagraphNode',
        ),
      ];
      final List<String> failures = <String>[];
      for (final (String name, MarkdownOptions options) in _presets) {
        for (final (String body, String holder) in rows) {
          // At the top level, in a quote and in a list item.
          for (final String prefix in <String>['', '> ', '- ']) {
            final String source = _nested(body, prefix);
            final String why = '${source.replaceAll('\n', r'\n')}, $name';
            final List<_Held> held = _heldInlines(
              engine.parse(source, options: options).blocks,
            );
            if (options == const MarkdownOptions() &&
                !held.any(
                  (_Held h) =>
                      h.holder == holder &&
                      h.inlines.isNotEmpty &&
                      h.lines.startLine < h.lines.endLine,
                )) {
              failures.add('$why: no $holder over several lines');
            }
            for (final String off in _offLines(held, source)) {
              failures.add('$why: $off');
            }
          }
        }
      }
      expect(failures, isEmpty);
    });
  });

  group('a display-math block built from an HTML block', () {
    test('takes the line of its own `\$\$` source in a div, a details body '
        'and a table cell, at the top level, in a quote and in a list item '
        '(mutation: it takes the lines of the text around it)', () {
      final List<String> bodies = <String>[
        '<div>\n<p>a</p>\n<div>\n\$\$x\$\$\n</div>\n</div>\n',
        '<div>\n<details><summary>s</summary>\n\$\$x\$\$\n</details>\n'
            '</div>\n',
        '<table><tr><td>\n\$\$x\$\$\n</td></tr></table>\n',
      ];
      final List<String> failures = <String>[];
      for (final (String name, MarkdownOptions options) in _presets) {
        for (final String body in bodies) {
          for (final String prefix in <String>['', '> ', '- ']) {
            final String source = _nested(body, prefix);
            final String why = '${source.replaceAll('\n', r'\n')}, $name';
            final int line =
                source.split('\n').indexWhere((String l) => l.contains(r'$$')) +
                1;
            final List<MathBlockNode> math = _mathBlocks(
              engine.parse(source, options: options).blocks,
            );
            if (options == const MarkdownOptions.github() && math.isEmpty) {
              failures.add('$why: no math block');
            }
            for (final MathBlockNode m in math) {
              final SourceSpan s = m.span;
              if (source.substring(s.startOffset, s.endOffset) != r'$$x$$' ||
                  s.startLine != line ||
                  s.endLine != line) {
                failures.add(
                  '$why: "${source.substring(s.startOffset, s.endOffset)}" '
                  'on ${s.startLine}-${s.endLine}, not $line',
                );
              }
            }
          }
        }
      }
      expect(failures, isEmpty);
    });
  });
}
