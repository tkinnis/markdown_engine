// The walk from a top-level block to a nested block by id: one case per type
// that holds blocks, parity with the line walk on every line before and after
// an incremental edit, and HTML fragments only where the parse resolved them.
import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/ast.dart' show resolveBlockPathToId;
import 'package:test/test.dart';

const MarkdownEngine _engine = MarkdownEngine();

/// Every path from [root] to a block below it, read through the public child
/// getters, which apply each container's child deltas.
List<List<MarkdownBlockNode>> _publicPaths(
  MarkdownBlockNode root, {
  required bool resolveHtml,
}) {
  final List<List<MarkdownBlockNode>> out = <List<MarkdownBlockNode>>[];
  void visit(List<MarkdownBlockNode> prefix) {
    final MarkdownBlockNode node = prefix.last;
    final List<MarkdownBlockNode> children = switch (node) {
      BlockQuoteNode() => node.children,
      AlertNode() => node.children,
      ListNode() => node.items,
      ListItemNode() => node.children,
      DetailsBlockNode() => node.children,
      AlignedBlockNode() => node.children,
      FigureBlockNode() => node.children,
      FootnoteDefinitionNode() => node.children,
      FootnoteSectionNode() => node.definitions,
      DefinitionListNode() => <MarkdownBlockNode>[
        for (final DefinitionGroup g in node.groups)
          for (final List<MarkdownBlockNode> d in g.definitions) ...d,
      ],
      HtmlBlockNode() =>
        resolveHtml ? node.resolvedBlocks : const <MarkdownBlockNode>[],
      _ => const <MarkdownBlockNode>[],
    };
    for (final MarkdownBlockNode child in children) {
      final List<MarkdownBlockNode> path = <MarkdownBlockNode>[
        ...prefix,
        child,
      ];
      out.add(path);
      visit(path);
    }
  }

  visit(<MarkdownBlockNode>[root]);
  return out;
}

void _expectSamePath(
  List<MarkdownBlockNode>? actual,
  List<MarkdownBlockNode> expected,
  String reason,
) {
  expect(actual, isNotNull, reason: reason);
  expect(actual!.length, expected.length, reason: reason);
  for (int i = 0; i < expected.length; i++) {
    expect(actual[i].blockId, expected[i].blockId, reason: '$reason [$i]');
    expect(actual[i].span, expected[i].span, reason: '$reason [$i] span');
    expect(
      actual[i].runtimeType,
      expected[i].runtimeType,
      reason: '$reason [$i] type',
    );
  }
}

/// A mixed document without footnotes, which an edit above it reuses.
const String _mixedBody = '''
# Title

> Quote para one
> more
>
> ## Quoted heading
>
> - item in quote
>   > deep quote para

- top item one

  nested para
- top item two
  1. ordered inside
     > quote in ordered

> [!NOTE]
> Alert body
>
> ### Alert heading

<details open>
<summary>Sum</summary>

Details body

- details list
</details>

<div align="center">

Aligned para
</div>

<figure>

![a](b.png)

<figcaption>Cap</figcaption>
</figure>

Term
: Definition one
: Definition two

Term two
: > quoted definition
''';

const String _mixed = '''$_mixedBody
Text with note[^n] and more[^m].

[^n]: Note body

    Second note para

[^m]: > quoted note
''';

void main() {
  group('one case per type that holds blocks', () {
    final Map<Type, (String, MarkdownOptions)>
    cases = <Type, (String, MarkdownOptions)>{
      BlockQuoteNode: ('> a\n>\n> # h\n', const MarkdownOptions()),
      AlertNode: ('> [!NOTE]\n> a\n>\n> # h\n', const MarkdownOptions()),
      ListNode: ('- a\n- # h\n', const MarkdownOptions()),
      ListItemNode: ('- a\n\n  # h\n', const MarkdownOptions()),
      DetailsBlockNode: (
        '<details open>\n<summary>S</summary>\n\n# h\n\n</details>\n',
        const MarkdownOptions(),
      ),
      AlignedBlockNode: (
        '<div align="center">\n\n# h\n\n</div>\n',
        const MarkdownOptions(),
      ),
      FigureBlockNode: (
        '<figure>\n\n![a](b.png)\n\n<figcaption>C</figcaption>\n</figure>\n',
        const MarkdownOptions(),
      ),
      DefinitionListNode: ('Term\n: > h\n', const MarkdownOptions()),
      FootnoteDefinitionNode: ('x[^a]\n\n[^a]: > h\n', const MarkdownOptions()),
      FootnoteSectionNode: ('x[^a]\n\n[^a]: h\n', const MarkdownOptions()),
      HtmlBlockNode: (
        '<div><details><summary>S</summary><p>Body</p></details></div>\n',
        const MarkdownOptions(resolveHtml: true),
      ),
    };
    for (final MapEntry<Type, (String, MarkdownOptions)> entry
        in cases.entries) {
      test('${entry.key} holding a nested block', () {
        final (String source, MarkdownOptions options) = entry.value;
        final MarkdownDocument doc = _engine.parse(source, options: options);
        int checked = 0;
        bool passedThroughType = false;
        for (final MarkdownBlockNode top in doc.blocks) {
          for (final List<MarkdownBlockNode> path in _publicPaths(
            top,
            resolveHtml: options.resolveHtml,
          )) {
            _expectSamePath(
              resolveBlockPathToId(top, path.last.blockId),
              path,
              '${entry.key} ${path.last.blockId}',
            );
            checked++;
            for (int i = 0; i < path.length - 1; i++) {
              if (path[i].runtimeType == entry.key) {
                passedThroughType = true;
              }
            }
          }
        }
        expect(checked, greaterThan(0));
        expect(passedThroughType, isTrue);
        // Mutation that fails this test: dropping this type's arm from the
        // walk (its nested ids are then not found).
      });
    }
  });

  test('the top-level block itself is a path of one', () {
    final MarkdownDocument doc = _engine.parse('> a\n');
    final MarkdownBlockNode top = doc.blocks.single;
    expect(resolveBlockPathToId(top, top.blockId), <MarkdownBlockNode>[top]);
    expect(resolveBlockPathToId(top, 'missing'), isNull);
    // Mutation that fails this test: returning an empty path for a miss.
  });

  group('parity with the line walk', () {
    void expectParity(MarkdownDocument doc, String label) {
      final int lines = doc.source.split('\n').length;
      int nested = 0;
      for (int line = 1; line <= lines; line++) {
        final List<MarkdownBlockNode> byLine = doc.blockPathAtLine(line);
        if (byLine.isEmpty) {
          continue;
        }
        final List<MarkdownBlockNode>? byId = resolveBlockPathToId(
          byLine.first,
          byLine.last.blockId,
        );
        _expectSamePath(byId, byLine, '$label line $line');
        for (final double f in <double>[0.0, 0.5, 1.0]) {
          expect(
            doc.lineOf(byId!, f),
            doc.lineOf(byLine, f),
            reason: '$label line $line fraction $f',
          );
        }
        if (byLine.length > 2) {
          nested++;
        }
      }
      expect(nested, greaterThan(10), reason: label);
    }

    test('every line of a mixed document, and again after an edit above', () {
      expectParity(_engine.parse(_mixed), 'fresh with footnotes');

      const IncrementalMarkdownParser incremental = IncrementalMarkdownParser(
        engine: _engine,
      );
      final IncrementalParseResult v1 = incremental.parseIncremental(
        _mixedBody,
      );
      expectParity(v1.document, 'fresh');

      const String inserted = 'Intro line one.\nIntro line two.\n\n';
      final IncrementalParseResult v2 = incremental.parseIncremental(
        inserted + _mixedBody,
        previousResult: v1,
        editStartOffset: 0,
        editOldEndOffset: 0,
        editNewEndOffset: inserted.length,
      );
      expect(v2.reusedBlockCount, greaterThan(5));
      expectParity(v2.document, 'shifted');

      // The edited document's nested blocks sit three lines lower, through
      // the accumulated deltas of their containers.
      final MarkdownBlockNode quote = v2.document.blocks[2];
      expect(quote, isA<BlockQuoteNode>());
      final List<MarkdownBlockNode> deepPath = v2.document.blockPathAtLine(12);
      expect(deepPath.length, greaterThan(3));
      expect(
        resolveBlockPathToId(deepPath.first, deepPath.last.blockId)!.last.span,
        deepPath.last.span,
      );
      // Mutations that fail this test: shifting each node by its own child
      // delta instead of the accumulated deltas (spans differ after the
      // edit); a missing arm (a nested id is not found).
    });
  });

  test('HTML fragments are walked only where the parse resolved them', () {
    const String source =
        '<div><details><summary>S</summary><p>Body</p></details></div>\n';
    final MarkdownDocument unresolved = _engine.parse(source);
    final HtmlBlockNode raw = unresolved.blocks.single as HtmlBlockNode;
    final List<MarkdownBlockNode> lazy = raw.resolvedBlocks;
    expect(lazy, isNotEmpty);
    for (final MarkdownBlockNode child in lazy) {
      expect(resolveBlockPathToId(raw, child.blockId), isNull);
    }

    final MarkdownDocument resolved = _engine.parse(
      source,
      options: const MarkdownOptions(resolveHtml: true),
    );
    final HtmlBlockNode html = resolved.blocks.single as HtmlBlockNode;
    final MarkdownBlockNode child = html.resolvedBlocks.first;
    expect(
      resolveBlockPathToId(html, child.blockId)!.map((b) => b.blockId),
      <String>[html.blockId, child.blockId],
    );
    // Mutation that fails this test: descending an HTML block that holds no
    // pre-resolved fragment (reading its lazily resolved blocks).
  });
}
