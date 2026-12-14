import 'package:markdown_engine/src/html_block_parser.dart'
    show
        HtmlAttribute,
        HtmlElement,
        HtmlNamespace,
        HtmlNode,
        HtmlTagNames,
        HtmlText,
        HtmlTree,
        debugHtmlSkippedTagOf,
        htmlTagNameOf;

/// The children of [tree]'s root in the html5lib tree format: one line per
/// node, `| ` and two spaces per depth before it; an element as `<tag>`
/// (`<svg tag>` and `<math tag>` for foreign elements), its attributes on
/// the lines after it one level deeper, sorted by name, as `name="value"`
/// (an XLink, XML or XMLNS attribute of a foreign element as `prefix
/// name="value"`); a `template`'s children one level below a `content`
/// line; text as `"text"`, its line feeds kept; and the marker of a tag
/// met past an HTML depth bound as `[skipped <tag>]` or `[skipped </tag>]`,
/// its attributes on the lines after it as an element's are.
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
        _writeAttributes(out, node.attrs, depth + 1, foreign: foreign);
        if (!foreign && name == 'template') {
          _line(out, depth + 1, 'content');
          _writeNodes(out, node.children, names, depth + 2);
        } else {
          _writeNodes(out, node.children, names, depth + 1);
        }
      case _:
        final marker = debugHtmlSkippedTagOf(node)!;
        final String name = htmlTagNameOf(marker.tagId, names);
        _line(
          out,
          depth,
          marker.isEnd ? '[skipped </$name>]' : '[skipped <$name>]',
        );
        _writeAttributes(out, marker.attrs, depth + 1, foreign: false);
    }
  }
}

/// [attributes] sorted by name, one line each at [depth]; under [foreign],
/// a namespaced name as the html5lib format writes it.
void _writeAttributes(
  StringBuffer out,
  List<HtmlAttribute> attributes,
  int depth, {
  required bool foreign,
}) {
  final List<(String, String)> attrs = <(String, String)>[
    for (final HtmlAttribute attribute in attributes)
      (
        foreign
            ? _foreignAttributeNames[attribute.name] ?? attribute.name
            : attribute.name,
        attribute.value,
      ),
  ]..sort(((String, String) a, (String, String) b) => a.$1.compareTo(b.$1));
  for (final (String attrName, String value) in attrs) {
    _line(out, depth, '$attrName="$value"');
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
