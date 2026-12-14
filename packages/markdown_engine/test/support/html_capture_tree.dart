import 'package:markdown_engine/markdown_engine.dart' show MarkdownBudgets;
import 'package:markdown_engine/src/html_block_parser.dart'
    show
        HtmlBuilderFacts,
        HtmlNode,
        HtmlText,
        HtmlTokenProfile,
        HtmlTree,
        buildHtmlTree;

import '../../../../tool/src/github_html_normalizer.dart';
import 'html_tree_dump.dart';

/// The tree of a GitHub rendering: [renderedHtml], an excerpt of what
/// GitHub wrote (its decorations kept), normalised as the corpus compares
/// it ([normalizeGithubHtmlForComparison], which drops the decorations and
/// trims the edges, keeping the white space around list items that a tree
/// holds as text) and built under the specification's builder row, the
/// tree a browser reads from it.
HtmlTree githubRenderingTree(String renderedHtml, {String mode = 'file'}) =>
    buildHtmlTree(
      normalizeGithubHtmlForComparison(
        renderedHtml,
        mode: mode,
        keepListItemWhiteSpace: true,
      ),
      profile: HtmlTokenProfile.html5,
      gfmTagFilter: false,
      facts: HtmlBuilderFacts.specification,
      budgets: const MarkdownBudgets(),
      surface: null,
    );

/// [tree] in the format of [dumpHtmlTree], with white space trimmed from
/// the start of its first top-level text and the end of its last, and a
/// text left empty dropped: the edges [normalizeGithubHtmlForComparison]
/// trims from a rendering, so a tree and a rendering's tree compare by
/// what lies between them.
String edgeTrimmedDump(HtmlTree tree) {
  final List<HtmlNode> nodes = <HtmlNode>[...tree.root.children];
  if (nodes.isNotEmpty && nodes.first is HtmlText) {
    final String text = (nodes.first as HtmlText).text.trimLeft();
    if (text.isEmpty) {
      nodes.removeAt(0);
    } else {
      nodes[0] = HtmlText(text);
    }
  }
  if (nodes.isNotEmpty && nodes.last is HtmlText) {
    final String text = (nodes.last as HtmlText).text.trimRight();
    if (text.isEmpty) {
      nodes.removeLast();
    } else {
      nodes[nodes.length - 1] = HtmlText(text);
    }
  }
  return dumpHtmlNodes(nodes, tree.names);
}
