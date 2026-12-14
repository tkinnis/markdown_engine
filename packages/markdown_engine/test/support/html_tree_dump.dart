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
/// the lines after it one level deeper, sorted by name, as `name="value"`
/// (an XLink, XML or XMLNS attribute of a foreign element as `prefix
/// name="value"`); a `template`'s children one level below a `content`
/// line; and text as `"text"`, its line feeds kept.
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
        final bool foreign = node.namespace != HtmlNamespace.html;
        final List<(String, String)> attrs =
            <(String, String)>[
              for (final HtmlAttribute attribute in node.attrs)
                (
                  foreign
                      ? _foreignAttributeNames[attribute.name] ?? attribute.name
                      : attribute.name,
                  attribute.value,
                ),
            ]..sort(
              ((String, String) a, (String, String) b) => a.$1.compareTo(b.$1),
            );
        for (final (String attrName, String value) in attrs) {
          _line(out, depth + 1, '$attrName="$value"');
        }
        if (!foreign && name == 'template') {
          _line(out, depth + 1, 'content');
          _writeNodes(out, node.children, names, depth + 2);
        } else {
          _writeNodes(out, node.children, names, depth + 1);
        }
    }
  }
}

/// The attributes HTML5's "adjust foreign attributes" puts in a namespace,
/// as the html5lib format writes them: the prefix, a space and the local
/// name.
const Map<String, String> _foreignAttributeNames = <String, String>{
  'xlink:actuate': 'xlink actuate',
  'xlink:arcrole': 'xlink arcrole',
  'xlink:href': 'xlink href',
  'xlink:role': 'xlink role',
  'xlink:show': 'xlink show',
  'xlink:title': 'xlink title',
  'xlink:type': 'xlink type',
  'xml:lang': 'xml lang',
  'xml:space': 'xml space',
  'xmlns': 'xmlns xmlns',
  'xmlns:xlink': 'xmlns xlink',
};

void _line(StringBuffer out, int depth, String content) {
  if (out.isNotEmpty) {
    out.write('\n');
  }
  out
    ..write('| ')
    ..write('  ' * depth)
    ..write(content);
}
