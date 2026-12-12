import 'dart:math';

import 'package:markdown_engine/markdown_engine.dart';
import 'package:test/test.dart';

/// The presets the property runs under.
const List<(String, MarkdownOptions)> _presets = <(String, MarkdownOptions)>[
  ('default', MarkdownOptions()),
  ('gfm', MarkdownOptions.gfm()),
  ('github', MarkdownOptions.github()),
  ('githubComment', MarkdownOptions.githubComment()),
];

/// The pieces a generated line is built from after its first letter.
const List<String> _atoms = <String>[
  'a',
  'b',
  'q',
  'x',
  ' ',
  '  ',
  '*',
  '**',
  '_',
  '`',
  '``',
  '[',
  ']',
  '(',
  ')',
  '[l](u)',
  '~',
  '~~',
  '<b>',
  '</b>',
  '1',
  '42',
  '\t',
  '[^1]',
  '[^2]',
];

/// A line of inline content that starts with a letter, so it never opens a
/// block of its own.
String _line(Random rng) {
  final StringBuffer sb = StringBuffer(
    String.fromCharCode(0x61 + rng.nextInt(26)),
  );
  final int count = 1 + rng.nextInt(12);
  for (int i = 0; i < count; i++) {
    sb.write(_atoms[rng.nextInt(_atoms.length)]);
  }
  return sb.toString();
}

/// One container: the prefix of its first line and a generator of the prefix
/// of each continuation line.
typedef _Container = ({String first, String Function(Random) next});

/// The kinds of container a placement nests.
enum _Kind { quote, item, footnote }

/// A container of [kind]. A tab follows a marker only in the innermost
/// container, whose continuation lines need no further column to line up;
/// a quote line before a list item's continuation keeps its optional space,
/// so the item's continuation spaces count in full.
_Container _container(
  Random rng,
  _Kind kind, {
  required bool innermost,
  required bool beforeItem,
}) {
  switch (kind) {
    case _Kind.quote:
      final List<String> marks = innermost
          ? const <String>['>', '> ', '>\t']
          : const <String>['>', '> '];
      return (
        first: marks[rng.nextInt(marks.length)],
        next: (Random r) => beforeItem ? '> ' : marks[r.nextInt(marks.length)],
      );
    case _Kind.item:
      const List<String> markers = <String>[
        '-',
        '*',
        '+',
        '1.',
        '1)',
        '10.',
        '7)',
        '100.',
        '1000.',
      ];
      final String marker = markers[rng.nextInt(markers.length)];
      if (innermost && rng.nextInt(5) == 0) {
        return (first: '$marker\t', next: (Random r) => '    ');
      }
      final int spaces = 1 + rng.nextInt(min(4, 6 - marker.length));
      final int width = marker.length + spaces;
      return (first: '$marker${' ' * spaces}', next: (Random r) => ' ' * width);
    case _Kind.footnote:
      return (first: '[^fn]: ', next: (Random r) => '    ');
  }
}

/// A nested placement of `lines`: the source, and for each code unit of it
/// whether a container prefix (or the lead-in before the nested part) holds
/// it.
typedef _Placement = ({String source, List<bool> isPrefix, int contentStart});

_Placement _place(List<String> lines, Random rng, {required bool footnotes}) {
  final int depth = 1 + rng.nextInt(4);
  final bool footnoteBody = footnotes && rng.nextInt(4) == 0;
  final List<_Kind> kinds = <_Kind>[
    for (int i = 0; i < depth; i++)
      footnoteBody && i == 0
          ? _Kind.footnote
          : (rng.nextBool() ? _Kind.quote : _Kind.item),
  ];
  final List<_Container> stack = <_Container>[
    for (int i = 0; i < depth; i++)
      _container(
        rng,
        kinds[i],
        innermost: i == depth - 1,
        beforeItem: i + 1 < depth && kinds[i + 1] == _Kind.item,
      ),
  ];
  final StringBuffer sb = StringBuffer();
  final List<bool> isPrefix = <bool>[];
  void write(String s, bool prefix) {
    sb.write(s);
    for (int i = 0; i < s.length; i++) {
      isPrefix.add(prefix);
    }
  }

  if (footnoteBody) {
    write('r[^fn]\n\n', true);
  }
  int contentStart = -1;
  for (int i = 0; i < lines.length; i++) {
    if (i > 0) {
      write('\n', false);
    }
    if (i == 0) {
      for (final _Container c in stack) {
        write(c.first, true);
      }
      contentStart = sb.length;
    } else if (rng.nextInt(4) != 0) {
      for (final _Container c in stack) {
        write(c.next(rng), true);
      }
    }
    write(lines[i], false);
  }
  return (
    source: sb.toString(),
    isPrefix: isPrefix,
    contentStart: contentStart,
  );
}

/// The paragraphs in [blocks] at any depth.
List<ParagraphNode> _paragraphs(List<MarkdownBlockNode> blocks) {
  final List<ParagraphNode> out = <ParagraphNode>[];
  void walk(List<MarkdownBlockNode> level) {
    for (final MarkdownBlockNode block in level) {
      switch (block) {
        case ParagraphNode():
          out.add(block);
        case BlockQuoteNode(:final List<MarkdownBlockNode> children):
        case AlertNode(:final List<MarkdownBlockNode> children):
        case ListItemNode(:final List<MarkdownBlockNode> children):
        case FootnoteDefinitionNode(:final List<MarkdownBlockNode> children):
          walk(children);
        case ListNode(:final List<ListItemNode> items):
          walk(items);
        case FootnoteSectionNode(
          :final List<FootnoteDefinitionNode> definitions,
        ):
          walk(definitions);
        default:
          break;
      }
    }
  }

  walk(blocks);
  return out;
}

List<MarkdownInlineNode> _children(MarkdownInlineNode node) => switch (node) {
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

/// [nodes] in pre-order with their depths.
List<(int, MarkdownInlineNode)> _preOrder(List<MarkdownInlineNode> nodes) {
  final List<(int, MarkdownInlineNode)> out = <(int, MarkdownInlineNode)>[];
  void walk(List<MarkdownInlineNode> level, int depth) {
    for (final MarkdownInlineNode node in level) {
      out.add((depth, node));
      walk(_children(node), depth + 1);
    }
  }

  walk(nodes, 0);
  return out;
}

/// A description of [node] that ignores its span.
String _describe(int depth, MarkdownInlineNode node) {
  final String detail = switch (node) {
    TextNode(:final String text) => text,
    CodeSpanNode(:final String code) => code,
    RawHtmlInlineNode(:final String html) => html,
    FootnoteRefNode(:final String label) => label,
    LinkNode(:final String destination) => destination,
    _ => '',
  };
  return '$depth ${node.runtimeType} $detail';
}

void main() {
  const MarkdownEngine engine = MarkdownEngine();
  const int seeds = 2000;

  for (final (String name, MarkdownOptions options) in _presets) {
    test('$name: an inline text placed under random container prefixes '
        'parses to the same tree as at the top level, and each node covers '
        'the same source once the prefixes are removed (mutations: the '
        'identity map from the content start; sourceEndOf with the start '
        'rule; the joining newline mapped past its line end)', () {
      for (int seed = 0; seed < seeds; seed++) {
        final Random rng = Random(seed);
        final List<String> lines = <String>[
          for (int i = 0, n = 1 + rng.nextInt(4); i < n; i++) _line(rng),
        ];
        final String flat = lines.join('\n');
        final _Placement placed = _place(
          lines,
          rng,
          footnotes: options.footnotes,
        );
        final String why =
            'seed $seed: ${placed.source.replaceAll('\n', r'\n')}';

        final ParagraphNode top =
            engine.parse(flat, options: options).blocks.single as ParagraphNode;
        final List<ParagraphNode> nestedParas =
            _paragraphs(engine.parse(placed.source, options: options).blocks)
                .where(
                  (ParagraphNode p) => p.span.endOffset > placed.contentStart,
                )
                .toList();
        expect(nestedParas, hasLength(1), reason: why);
        final ParagraphNode nested = nestedParas.single;

        final List<(int, MarkdownInlineNode)> a = _preOrder(top.children);
        final List<(int, MarkdownInlineNode)> b = _preOrder(nested.children);
        expect(
          <String>[
            for (final (int d, MarkdownInlineNode n) in b) _describe(d, n),
          ],
          <String>[
            for (final (int d, MarkdownInlineNode n) in a) _describe(d, n),
          ],
          reason: why,
        );
        for (int i = 0; i < a.length; i++) {
          final SourceSpan sa = a[i].$2.span;
          final SourceSpan sb = b[i].$2.span;
          final String what = '$why: node $i ${b[i].$2.runtimeType}';
          if (sb.endOffset > sb.startOffset) {
            expect(placed.isPrefix[sb.startOffset], isFalse, reason: what);
            expect(placed.isPrefix[sb.endOffset - 1], isFalse, reason: what);
          }
          final StringBuffer kept = StringBuffer();
          for (int k = sb.startOffset; k < sb.endOffset; k++) {
            if (!placed.isPrefix[k]) {
              kept.writeCharCode(placed.source.codeUnitAt(k));
            }
          }
          expect(
            kept.toString(),
            flat.substring(sa.startOffset, sa.endOffset),
            reason: what,
          );
        }
      }
    });
  }
}
