import 'package:markdown_engine/src/html_block_parser.dart'
    show
        HtmlAttribute,
        HtmlElement,
        HtmlNamespace,
        HtmlNode,
        HtmlTagNames,
        HtmlText,
        HtmlTree,
        htmlTagNameOf;

/// The children of [tree]'s root in the html5lib tree format: one line per
/// node, `| ` and two spaces per depth before it; an element as `<tag>`
/// (`<svg tag>` and `<math tag>` for foreign elements), its attributes on
/// the lines after it one level deeper, sorted by name, as `name="value"`;
/// and text as `"text"`, its line feeds kept.
String dumpHtmlTree(HtmlTree tree) =>
    dumpHtmlNodes(tree.root.children, tree.names);

/// [nodes] in the format of [dumpHtmlTree], at [depth].
String dumpHtmlNodes(
  List<HtmlNode> nodes,
  HtmlTagNames names, {
  int depth = 0,
}) {
  final StringBuffer out = StringBuffer();
  _writeNodes(out, nodes, names, depth);
  return out.toString();
}

void _writeNodes(
  StringBuffer out,
  List<HtmlNode> nodes,
  HtmlTagNames names,
  int depth,
) {
  for (final HtmlNode node in nodes) {
    switch (node) {
      case HtmlText():
        _line(out, depth, '"${node.text}"');
      case HtmlElement():
        final String name = htmlTagNameOf(node.tagId, names);
        _line(out, depth, switch (node.namespace) {
          HtmlNamespace.html => '<$name>',
          HtmlNamespace.svg => '<svg $name>',
          HtmlNamespace.mathml => '<math $name>',
        });
        final List<HtmlAttribute> attrs = <HtmlAttribute>[
          ...node.attrs,
        ]..sort((HtmlAttribute a, HtmlAttribute b) => a.name.compareTo(b.name));
        for (final HtmlAttribute attribute in attrs) {
          _line(out, depth + 1, '${attribute.name}="${attribute.value}"');
        }
        _writeNodes(out, node.children, names, depth + 1);
    }
  }
}

void _line(StringBuffer out, int depth, String content) {
  if (out.isNotEmpty) {
    out.write('\n');
  }
  out
    ..write('| ')
    ..write('  ' * depth)
    ..write(content);
}
