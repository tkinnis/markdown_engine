// The blocks an HTML heading element that holds blocks becomes: the heading
// that leads the group, marked so that it draws no rule, and the block that
// ends the group, which draws the rule. A lead without an end would draw a
// heading with no rule.
import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/ast.dart'
    show HtmlInheritedContext, childBlockListsOf, htmlInheritedContextOf;
import 'package:test/test.dart';

MarkdownDocument _parse(
  String source, {
  int maxHtmlBlocks = MarkdownBudgets.defaultMaxHtmlBlocks,
}) => const MarkdownEngine().parse(
  source,
  options: MarkdownOptions.github(
    budgets: MarkdownBudgets(maxHtmlBlocks: maxHtmlBlocks),
  ),
);

/// The blocks of [document] in document order, each before the blocks in it.
List<MarkdownBlockNode> _blocksOf(MarkdownDocument document) {
  final List<MarkdownBlockNode> out = <MarkdownBlockNode>[];
  void all(List<MarkdownBlockNode> blocks) {
    for (final MarkdownBlockNode block in blocks) {
      out.add(block);
      childBlockListsOf(block).forEach(all);
    }
  }

  all(document.blocks);
  return out;
}

int? _endedLevel(HtmlInheritedContext? context) =>
    (context?.endsHeadingGroup ?? false) ? context!.headingLevel : null;

/// The levels of the headings of [document] that lead a group no later block
/// ends with a rule of that level, or of a level above it.
List<int> _unended(MarkdownDocument document) {
  final List<int> open = <int>[];
  for (final MarkdownBlockNode block in _blocksOf(document)) {
    final HtmlInheritedContext? context = htmlInheritedContextOf(block);
    final int? ended = _endedLevel(context);
    if (ended != null) {
      while (open.isNotEmpty && open.last >= ended) {
        open.removeLast();
      }
    }
    if (block is HeadingNode && (context?.leadsHeadingGroup ?? false)) {
      open.add(block.level);
    }
  }
  return open;
}

int _leads(MarkdownDocument document) => _blocksOf(document)
    .where(
      (MarkdownBlockNode block) =>
          htmlInheritedContextOf(block)?.leadsHeadingGroup ?? false,
    )
    .length;

void main() {
  // Mutation: leave the inherited context out of `_freshFoldCopy` (red).
  group('a group a budget cuts keeps its end', () {
    for (final (String source, List<int> budgets) in <(String, List<int>)>[
      ('<h2>\n\nFirst\n\n> <p>a</p><p>b</p><p>c</p>\n\n</h2>', <int>[2, 3]),
      ('<h2>\n\nFirst\n\n- <p>a</p><p>b</p><p>c</p>\n\n</h2>', <int>[2, 3]),
      (
        '<h2>Title\n\n| a | b |\n|---|---|\n| c <p>d</p><p>e</p> | f |\n\n</h2>',
        <int>[2, 3, 4],
      ),
      (
        'Before\n\n<h2>Title\n\n> ${'<p>x</p>' * 1001}\n\n</h2>\n\nAfter\n',
        <int>[MarkdownBudgets.defaultMaxHtmlBlocks],
      ),
    ]) {
      for (final int budget in budgets) {
        final String shown = source.length > 60
            ? '${source.substring(0, 60)}...'
            : source;
        test('${shown.replaceAll('\n', r'\n')} at $budget blocks', () {
          final MarkdownDocument document = _parse(
            source,
            maxHtmlBlocks: budget,
          );
          expect(_leads(document), 1);
          expect(_unended(document), isEmpty);
        });
      }
    }
  });
}
