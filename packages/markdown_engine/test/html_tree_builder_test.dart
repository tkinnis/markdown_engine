import 'dart:io';
import 'dart:math';

import 'package:markdown_engine/markdown_engine.dart'
    show MarkdownBudgets, MarkdownGithubSurface, MarkdownOptions, SourceSpan;
import 'package:markdown_engine/src/entities.dart'
    show replaceGithubControlCharacters;
import 'package:markdown_engine/src/html_block_parser.dart'
    show
        DeferredHtmlFragment,
        HtmlBuilderFacts,
        HtmlElement,
        HtmlTagNames,
        HtmlText,
        HtmlTokenProfile,
        HtmlTree,
        buildHtmlTree,
        countHtmlTagNameLookups,
        countHtmlTreeBuilderCreations,
        debugHtmlTreeBuilderSpareHoldings,
        debugHtmlElementModelFacts,
        debugHtmlTokenReadings,
        htmlTagNameOf;
import 'package:markdown_engine/src/security.dart' show gfmTagFilterNames;
import 'package:test/test.dart';

import 'support/html_tree_dump.dart';

/// One case of an html5lib tree-construction file.
final class _Html5libCase {
  _Html5libCase({
    required this.name,
    required this.data,
    required this.context,
    required this.scriptOn,
    required this.document,
  });

  /// The file and the case's place in it.
  final String name;
  final String data;

  /// The `#document-fragment` context, or `null` for a document case.
  final String? context;
  final bool scriptOn;

  /// The `#document` lines.
  final List<String> document;
}

/// Reads the cases of one `.dat` file.
List<_Html5libCase> _readCases(File file) {
  final String fileName = file.uri.pathSegments.last;
  final List<String> lines = file.readAsLinesSync();
  final List<_Html5libCase> cases = <_Html5libCase>[];
  int i = 0;
  while (i < lines.length) {
    if (lines[i] != '#data') {
      i++;
      continue;
    }
    i++;
    final List<String> data = <String>[];
    while (lines[i] != '#errors') {
      data.add(lines[i++]);
    }
    String? context;
    bool scriptOn = false;
    while (lines[i] != '#document') {
      if (lines[i] == '#document-fragment') {
        context = lines[i + 1];
      } else if (lines[i] == '#script-on') {
        scriptOn = true;
      }
      i++;
    }
    i++;
    final List<String> document = <String>[];
    while (i < lines.length &&
        !(lines[i].isEmpty &&
            (i + 1 == lines.length || lines[i + 1] == '#data'))) {
      document.add(lines[i++]);
    }
    cases.add(
      _Html5libCase(
        name: '$fileName #${cases.length + 1}',
        data: data.join('\n'),
        context: context,
        scriptOn: scriptOn,
        document: document,
      ),
    );
  }
  return cases;
}

/// One node line of an expected tree, with the lines its text goes on to.
final class _Entry {
  _Entry(this.depth, this.content);

  final int depth;
  String content;

  bool get isText => content.startsWith('"');
  bool get isComment => content.startsWith('<!--');
  bool get isElement => content.startsWith('<') && !isComment;
}

List<_Entry> _entriesOf(List<String> lines) {
  final List<_Entry> entries = <_Entry>[];
  for (final String line in lines) {
    if (line.startsWith('| ')) {
      final String rest = line.substring(2);
      final int indent = rest.length - rest.trimLeft().length;
      entries.add(_Entry(indent ~/ 2, rest.substring(indent)));
    } else {
      entries.last.content += '\n$line';
    }
  }
  return entries;
}

String _dumpOf(List<_Entry> entries) => <String>[
  for (final _Entry entry in entries) '| ${'  ' * entry.depth}${entry.content}',
].join('\n');

/// The expected tree of [entries] as the builder's tree holds it under the
/// html5 profile.
///
/// The tree holds no comment, so each comment is dropped and the texts it
/// stood between join, as the builder joins the characters around a
/// comment it reads past. The profile's final text, in text and attribute
/// values, writes each control character as GitHub writes it
/// ([replaceGithubControlCharacters]), so the expected text and values do
/// too.
List<_Entry> _asBuilt(List<_Entry> entries) {
  final List<_Entry> kept = <_Entry>[];
  for (final _Entry entry in entries) {
    if (entry.isComment) {
      continue;
    }
    if (!entry.isElement) {
      entry.content = replaceGithubControlCharacters(entry.content);
    }
    if (kept.isNotEmpty &&
        entry.isText &&
        kept.last.isText &&
        kept.last.depth == entry.depth) {
      final String before = kept.last.content;
      kept.last.content =
          before.substring(0, before.length - 1) + entry.content.substring(1);
      continue;
    }
    kept.add(entry);
  }
  return kept;
}

/// The children of the expected document's `body`, one level up, or `null`
/// when its `head` holds anything.
List<_Entry>? _bodyChildrenOf(List<_Entry> entries) {
  final int head = entries.indexWhere(
    (_Entry e) => e.depth == 1 && e.content == '<head>',
  );
  final int body = entries.indexWhere(
    (_Entry e) => e.depth == 1 && e.content == '<body>',
  );
  if (head < 0 || body != head + 1) {
    return null;
  }
  final List<_Entry> children = <_Entry>[];
  for (int i = body + 1; i < entries.length; i++) {
    final _Entry entry = entries[i];
    if (entry.depth <= 1) {
      break;
    }
    if (entry.depth == 2 &&
        !entry.isElement &&
        !entry.isText &&
        !entry.isComment) {
      // An attribute of the `body`.
      continue;
    }
    children.add(_Entry(entry.depth - 2, entry.content));
  }
  return children;
}

/// The elements whose start tag, before the first body content, makes a
/// document parse other than a `body` fragment does.
const Set<String> _beforeBodyTags = <String>{
  'html',
  'head',
  'body',
  'frameset',
  'base',
  'link',
  'meta',
  'noscript',
  'script',
  'style',
  'template',
  'title',
};

/// The white space and end tags a document's modes before its body ignore
/// at the start of its input: every end tag but `</br>`, which opens the
/// body.
final RegExp _ignoredBeforeBody = RegExp(
  r'^(?:[\t\n\f\r ]+|</(?!br[\t\n\f\r />])[A-Za-z][^>]*>)*',
  caseSensitive: false,
);

/// A leading `<!DOCTYPE html>`, which sets the document's no-quirks mode,
/// the mode a fragment parse has.
final RegExp _noQuirksDoctype = RegExp(
  r'^[\t\n\f\r ]*<!doctype html>',
  caseSensitive: false,
);

/// A `p` start tag, then a `table` start tag later in the input.
final RegExp _quirksTablePair = RegExp(
  r'<p(?=[\t\n\f\r />]|$)[\s\S]*<table(?=[\t\n\f\r />]|$)',
  caseSensitive: false,
);

/// A leading `<html>` start tag with no attributes, which creates the
/// document's root as the fragment's root is.
final RegExp _bareHtmlStartTag = RegExp(r'^<html>', caseSensitive: false);

/// The input of a document case as a `body` fragment reads it, or `null`
/// when the document does not parse its body content as that fragment
/// does.
///
/// A leading `<!DOCTYPE html>` is dropped when the expected tree
/// ([entries]) shows the no-quirks doctype it gives; the white space and
/// end tags the document's first modes ignore are dropped
/// ([_ignoredBeforeBody]), and then a `<html>` start tag with no
/// attributes and the white space and end tags after it. The case is left
/// out when what follows is a doctype, a comment, a processing
/// instruction, a bogus comment, or a start tag of [_beforeBodyTags]. A
/// document without a doctype is in quirks mode, which changes "in body"
/// only where a `table` start tag finds a `p` open, so a document case
/// with no doctype whose input has a `p` start tag before a `table` start
/// tag is left out too.
String? _documentAsFragment(String data, List<_Entry> entries) {
  String input = data;
  final RegExpMatch? doctype = _noQuirksDoctype.firstMatch(input);
  if (doctype != null) {
    if (entries.isEmpty || entries.first.content != '<!DOCTYPE html>') {
      return null;
    }
    input = input.substring(doctype.end);
  }
  input = input.substring(_ignoredBeforeBody.firstMatch(input)!.end);
  final RegExpMatch? html = _bareHtmlStartTag.firstMatch(input);
  if (html != null) {
    input = input.substring(html.end);
    input = input.substring(_ignoredBeforeBody.firstMatch(input)!.end);
  }
  if (input.startsWith('<!') ||
      input.startsWith('<?') ||
      (input.startsWith('</') && !input.toLowerCase().startsWith('</br'))) {
    return null;
  }
  final RegExpMatch? tag = RegExp(
    r'^<([A-Za-z][^\t\n\f\r />]*)',
  ).firstMatch(input);
  if (tag != null && _beforeBodyTags.contains(tag[1]!.toLowerCase())) {
    return null;
  }
  if (doctype == null && _quirksTablePair.hasMatch(input)) {
    return null;
  }
  return input;
}

/// The cases the suite runs, with the input fed and the expected dump.
final class _Run {
  _Run(this.name, this.input, this.expected);

  final String name;
  final String input;
  final String expected;
}

HtmlTree _specificationTree(String input) => buildHtmlTree(
  input,
  profile: HtmlTokenProfile.html5,
  gfmTagFilter: false,
  facts: HtmlBuilderFacts.specification,
  budgets: _unbounded,
  surface: null,
);

/// Depth bounds no case reaches, so the suite runs on HTML5's tree
/// construction alone.
const MarkdownBudgets _unbounded = MarkdownBudgets(
  maxHtmlBlockDepth: 1 << 20,
  maxHtmlInlineDepth: 1 << 20,
);

/// The dump of the tree [buildHtmlTree] builds from [input] on [facts].
String _tree(
  String input,
  HtmlBuilderFacts facts, {
  HtmlTokenProfile profile = HtmlTokenProfile.html5,
  bool gfmTagFilter = false,
}) => dumpHtmlTree(
  buildHtmlTree(
    input,
    profile: profile,
    gfmTagFilter: gfmTagFilter,
    facts: facts,
    budgets: _unbounded,
    surface: null,
  ),
);

/// The two example links the adoption cases write: `u1` and `u2`.
const String _u1 = 'https://example.com/u1';
const String _u2 = 'https://example.com/u2';

/// The inputs of the adoption and reconstruction cases, each as the HTML
/// cmark-gfm writes for its Markdown: an HTML block verbatim with its final
/// line feed, a paragraph inside `<p>`…`</p>` and a line feed.
final Map<String, String> _adoptionInputs = <String, String>{
  'adoption-a-div': '<div><a href="$_u1">x<div>y</a>z</div></div>\n',
  'adoption-a-in-a-div':
      '<a href="$_u1">\n<div>x <a href="$_u2">y</a> z</div>\n',
  'adoption-a-in-a-div-wrapped':
      '<div><a href="$_u1"><div>x <a href="$_u2">y</a> z</div></div>\n',
  'adoption-b-over-a-div': '<div><b><a href="$_u1">x<div>y</b>z</div></div>\n',
  'adoption-a-para': '<p>Para <a href="$_u1">x<div>y</a>z</div></p>\n',
  'adoption-a-in-a-para':
      '<p>Para <a href="$_u1"><div>x <a href="$_u2">y</a> z</div></p>\n',
  'reconstruct-a-div': '<div><a href="$_u1">x</div><div>y</div>\n',
  'adoption-b-div': '<div><b>x<div>y</b>z</div></div>\n',
  'adoption-b-para': '<p>Para <b>x<div>y</b>z</div></p>\n',
  'reconstruct-b-div': '<div><b>x</div><div>y</div>\n',
  'adoption-a-over-b-div': '<div><a href="$_u1"><b>x<div>y</a>z</div></div>\n',
};

/// The trees GitHub's file view builds for [_adoptionInputs], its page
/// wrapper, `dir="auto"` and `rel="nofollow"` left out (the sanitizer, not
/// the builder, adds `rel`), the line feed after the block or paragraph a
/// root text node.
final Map<String, String> _githubTrees = <String, String>{
  'adoption-a-div': <String>[
    '| <div>',
    '|   <a>',
    '|     href="$_u1"',
    '|     "x"',
    '|   <div>',
    '|     "yz"',
    '| "\n"',
  ].join('\n'),
  'adoption-a-in-a-div': <String>[
    '| <a>',
    '|   href="$_u1"',
    '|   "\n"',
    '| <div>',
    '|   "x "',
    '|   <a>',
    '|     href="$_u2"',
    '|     "y"',
    '|   " z"',
    '| "\n"',
  ].join('\n'),
  'adoption-a-in-a-div-wrapped': <String>[
    '| <div>',
    '|   <a>',
    '|     href="$_u1"',
    '|   <div>',
    '|     "x "',
    '|     <a>',
    '|       href="$_u2"',
    '|       "y"',
    '|     " z"',
    '| "\n"',
  ].join('\n'),
  'adoption-b-over-a-div': <String>[
    '| <div>',
    '|   <b>',
    '|     <a>',
    '|       href="$_u1"',
    '|       "x"',
    '|   <div>',
    '|     <b>',
    '|       "y"',
    '|     "z"',
    '| "\n"',
  ].join('\n'),
  'adoption-a-para': <String>[
    '| <p>',
    '|   "Para "',
    '|   <a>',
    '|     href="$_u1"',
    '|     "x"',
    '| <div>',
    '|   "yz"',
    '| <p>',
    '| "\n"',
  ].join('\n'),
  'adoption-a-in-a-para': <String>[
    '| <p>',
    '|   "Para "',
    '|   <a>',
    '|     href="$_u1"',
    '| <div>',
    '|   "x "',
    '|   <a>',
    '|     href="$_u2"',
    '|     "y"',
    '|   " z"',
    '| <p>',
    '| "\n"',
  ].join('\n'),
  'reconstruct-a-div': <String>[
    '| <div>',
    '|   <a>',
    '|     href="$_u1"',
    '|     "x"',
    '| <div>',
    '|   "y"',
    '| "\n"',
  ].join('\n'),
  'adoption-b-div': <String>[
    '| <div>',
    '|   <b>',
    '|     "x"',
    '|   <div>',
    '|     <b>',
    '|       "y"',
    '|     "z"',
    '| "\n"',
  ].join('\n'),
  'adoption-b-para': <String>[
    '| <p>',
    '|   "Para "',
    '|   <b>',
    '|     "x"',
    '| <div>',
    '|   <b>',
    '|     "y"',
    '|   "z"',
    '| <p>',
    '| "\n"',
  ].join('\n'),
  'reconstruct-b-div': <String>[
    '| <div>',
    '|   <b>',
    '|     "x"',
    '| <div>',
    '|   <b>',
    '|     "y"',
    '| <b>',
    '|   "\n"',
  ].join('\n'),
  'adoption-a-over-b-div': <String>[
    '| <div>',
    '|   <a>',
    '|     href="$_u1"',
    '|     <b>',
    '|       "x"',
    '|   <b>',
    '|     <div>',
    '|       "yz"',
    '| <b>',
    '|   "\n"',
  ].join('\n'),
};

/// How many of the suite's cases with no `pre`, `listing` or `textarea`
/// start tag the specification builds with a copy of an `a`, which the
/// legacy row does not make.
const int _anchorCopyingCases = 30;

/// The tags of the generated table soups.
const List<String> _soupTags = <String>['table', 'tr', 'td', 'b', 'i', 'p'];

/// The texts of the generated table soups.
const List<String> _soupTexts = <String>['x', ' ', 'y z', '\n'];

/// A table soup for [seed]: start and end tags of [_soupTags] and texts of
/// [_soupTexts], each text a token of its own after any token but a text,
/// as the tokenizer reads a run of text between two tags as one token.
List<String> _tableSoup(int seed) {
  final Random random = Random(seed);
  final List<String> tokens = <String>[];
  final int length = 8 + random.nextInt(32);
  while (tokens.length < length) {
    final int pick = random.nextInt(_soupTags.length * 2 + 2);
    if (pick >= _soupTags.length * 2) {
      if (tokens.isNotEmpty && !tokens.last.startsWith('<')) {
        continue;
      }
      tokens.add(_soupTexts[random.nextInt(_soupTexts.length)]);
      continue;
    }
    final String tag = _soupTags[pick ~/ 2];
    tokens.add(pick.isEven ? '<$tag>' : '</$tag>');
  }
  return tokens;
}

/// An element or text of [_ReferenceBuilder]'s tree.
final class _RefNode {
  _RefNode(this.name, [this.text = '']);

  /// The element's name, or `null` for text.
  final String? name;
  String text;
  final List<_RefNode> children = <_RefNode>[];
  _RefNode? parent;
}

/// A reference HTML5 tree builder for the tags of [_tableSoup], written
/// from the standard's steps for those tags: "in body", "in table", "in
/// table text", "in table body", "in row" and "in cell", the active
/// formatting elements with the adoption agency, and foster parenting that
/// inserts each node before the table at once.
final class _ReferenceBuilder {
  _ReferenceBuilder(List<String> tokens) {
    stack.add(root);
    for (final String token in tokens) {
      if (!token.startsWith('<')) {
        text(token);
      } else if (token.startsWith('</')) {
        end(token.substring(2, token.length - 1));
      } else {
        start(token.substring(1, token.length - 1));
      }
    }
    flushTableText();
  }

  final _RefNode root = _RefNode('html');
  final List<_RefNode> stack = <_RefNode>[];
  final List<_RefNode?> formatting = <_RefNode?>[];
  String mode = 'body';
  String originalMode = 'body';
  final StringBuffer pending = StringBuffer();
  bool foster = false;

  _RefNode get current => stack.last;

  static const Set<String> special = <String>{
    'html',
    'p',
    'table',
    'tbody',
    'tr',
    'td',
  };

  bool inScope(String name, Set<String> boundaries) {
    for (int i = stack.length - 1; i >= 0; i--) {
      if (stack[i].name == name) {
        return true;
      }
      if (boundaries.contains(stack[i].name)) {
        return false;
      }
    }
    return false;
  }

  static const Set<String> scope = <String>{'html', 'table', 'td'};
  static const Set<String> tableScope = <String>{'html', 'table'};

  /// Inserts [node] at the appropriate place for [target].
  void insertNode(_RefNode node, [_RefNode? target]) {
    node.parent?.children.remove(node);
    node.parent = null;
    final _RefNode into = target ?? current;
    _RefNode parent = into;
    int at = into.children.length;
    if ((foster || target != null) &&
        const <String>{'table', 'tbody', 'tr'}.contains(into.name)) {
      final int t = stack.lastIndexWhere((_RefNode e) => e.name == 'table');
      final _RefNode table = stack[t];
      if (table.parent != null) {
        parent = table.parent!;
        at = parent.children.indexOf(table);
      } else {
        parent = stack[t - 1];
        at = parent.children.length;
      }
    }
    if (node.name == null && at > 0 && parent.children[at - 1].name == null) {
      parent.children[at - 1].text += node.text;
      return;
    }
    parent.children.insert(at, node);
    node.parent = parent;
  }

  _RefNode insertElement(String name) {
    final _RefNode element = _RefNode(name);
    insertNode(element);
    stack.add(element);
    return element;
  }

  void popUntil(String name) {
    while (stack.length > 1 && stack.removeLast().name != name) {}
  }

  void clearTo(Set<String> names) {
    while (!names.contains(current.name)) {
      stack.removeLast();
    }
  }

  void reset() {
    for (int i = stack.length - 1; i > 0; i--) {
      switch (stack[i].name) {
        case 'td':
          mode = 'cell';
          return;
        case 'tr':
          mode = 'row';
          return;
        case 'tbody':
          mode = 'tableBody';
          return;
        case 'table':
          mode = 'table';
          return;
      }
    }
    mode = 'body';
  }

  void reconstruct() {
    if (formatting.isEmpty) {
      return;
    }
    int i = formatting.length - 1;
    final _RefNode? last = formatting[i];
    if (last == null || stack.contains(last)) {
      return;
    }
    while (i > 0) {
      final _RefNode? before = formatting[i - 1];
      if (before == null || stack.contains(before)) {
        break;
      }
      i--;
    }
    for (; i < formatting.length; i++) {
      formatting[i] = insertElement(formatting[i]!.name!);
    }
  }

  void pushFormatting(_RefNode element) {
    int same = 0;
    int earliest = -1;
    for (int i = formatting.length - 1; i >= 0; i--) {
      final _RefNode? entry = formatting[i];
      if (entry == null) {
        break;
      }
      if (entry.name == element.name) {
        same++;
        earliest = i;
      }
    }
    if (same >= 3) {
      formatting.removeAt(earliest);
    }
    formatting.add(element);
  }

  void closeP() {
    popUntil('p');
  }

  void text(String data) {
    switch (mode) {
      case 'table' || 'tableBody' || 'row':
        if (const <String>{'table', 'tbody', 'tr'}.contains(current.name)) {
          originalMode = mode;
          mode = 'tableText';
          pending.write(data);
          return;
        }
        foster = true;
        bodyText(data);
        foster = false;
      case 'tableText':
        pending.write(data);
      default:
        bodyText(data);
    }
  }

  void bodyText(String data) {
    reconstruct();
    insertNode(_RefNode(null, data));
  }

  void flushTableText() {
    if (mode != 'tableText') {
      return;
    }
    mode = originalMode;
    final String data = pending.toString();
    pending.clear();
    if (data.trim().isEmpty) {
      insertNode(_RefNode(null, data));
      return;
    }
    foster = true;
    bodyText(data);
    foster = false;
  }

  void start(String name) {
    flushTableText();
    switch (mode) {
      case 'body' || 'cell' when mode == 'body' || !_cellCloses(name):
        bodyStart(name);
      case 'cell':
        if (inScope('td', tableScope)) {
          closeCell();
          start(name);
        }
      case 'table':
        tableStart(name);
      case 'tableBody':
        if (name == 'tr') {
          clearTo(const <String>{'tbody', 'html'});
          insertElement('tr');
          mode = 'row';
        } else if (name == 'td') {
          clearTo(const <String>{'tbody', 'html'});
          insertElement('tr');
          mode = 'row';
          start(name);
        } else {
          tableStart(name);
        }
      case 'row':
        if (name == 'td') {
          clearTo(const <String>{'tr', 'html'});
          insertElement('td');
          mode = 'cell';
          formatting.add(null);
        } else if (name == 'tr') {
          if (inScope('tr', tableScope)) {
            clearTo(const <String>{'tr', 'html'});
            stack.removeLast();
            mode = 'tableBody';
            start(name);
          }
        } else {
          tableStart(name);
        }
    }
  }

  static bool _cellCloses(String name) => name == 'td' || name == 'tr';

  void closeCell() {
    popUntil('td');
    while (formatting.isNotEmpty && formatting.removeLast() != null) {}
    mode = 'row';
  }

  void tableStart(String name) {
    switch (name) {
      case 'td' || 'tr':
        clearTo(const <String>{'table', 'html'});
        insertElement('tbody');
        mode = 'tableBody';
        start(name);
      case 'table':
        if (inScope('table', tableScope)) {
          popUntil('table');
          reset();
          start(name);
        }
      default:
        foster = true;
        bodyStart(name);
        foster = false;
    }
  }

  void bodyStart(String name) {
    switch (name) {
      case 'b' || 'i':
        reconstruct();
        pushFormatting(insertElement(name));
      case 'p':
        if (inScope('p', scope)) {
          closeP();
        }
        insertElement('p');
      case 'table':
        if (inScope('p', scope)) {
          closeP();
        }
        insertElement('table');
        mode = 'table';
      default:
        // `td` and `tr` are ignored "in body".
        break;
    }
  }

  void end(String name) {
    flushTableText();
    switch (mode) {
      case 'body':
        bodyEnd(name);
      case 'cell':
        if (name == 'td') {
          if (inScope('td', tableScope)) {
            closeCell();
          }
        } else if (name == 'tr' || name == 'table') {
          if (inScope(name, tableScope)) {
            closeCell();
            end(name);
          }
        } else {
          bodyEnd(name);
        }
      case 'table':
        tableEnd(name);
      case 'tableBody':
        if (name == 'table') {
          if (inScope('tbody', tableScope)) {
            clearTo(const <String>{'tbody', 'html'});
            stack.removeLast();
            mode = 'table';
            end(name);
          }
        } else {
          tableEnd(name);
        }
      case 'row':
        if (name == 'tr') {
          if (inScope('tr', tableScope)) {
            clearTo(const <String>{'tr', 'html'});
            stack.removeLast();
            mode = 'tableBody';
          }
        } else if (name == 'table') {
          if (inScope('tr', tableScope)) {
            clearTo(const <String>{'tr', 'html'});
            stack.removeLast();
            mode = 'tableBody';
            end(name);
          }
        } else {
          tableEnd(name);
        }
    }
  }

  void tableEnd(String name) {
    switch (name) {
      case 'table':
        if (inScope('table', tableScope)) {
          popUntil('table');
          reset();
        }
      case 'td' || 'tr':
        break;
      default:
        foster = true;
        bodyEnd(name);
        foster = false;
    }
  }

  void bodyEnd(String name) {
    switch (name) {
      case 'p':
        if (!inScope('p', scope)) {
          insertElement('p');
        }
        closeP();
      case 'b' || 'i':
        adoptionAgency(name);
      default:
        otherEnd(name);
    }
  }

  void otherEnd(String name) {
    for (int i = stack.length - 1; i > 0; i--) {
      final _RefNode node = stack[i];
      if (node.name == name) {
        if (name != 'p') {
          while (current.name == 'p') {
            stack.removeLast();
          }
        }
        stack.removeRange(i, stack.length);
        return;
      }
      if (special.contains(node.name)) {
        return;
      }
    }
  }

  void adoptionAgency(String subject) {
    if (current.name == subject && !formatting.contains(current)) {
      stack.removeLast();
      return;
    }
    for (int outer = 0; outer < 8; outer++) {
      int fi = -1;
      for (int i = formatting.length - 1; i >= 0; i--) {
        if (formatting[i] == null) {
          break;
        }
        if (formatting[i]!.name == subject) {
          fi = i;
          break;
        }
      }
      if (fi < 0) {
        otherEnd(subject);
        return;
      }
      final _RefNode element = formatting[fi]!;
      if (!stack.contains(element)) {
        formatting.removeAt(fi);
        return;
      }
      if (!_elementInScope(element)) {
        return;
      }
      final int ei = stack.indexOf(element);
      int furthestAt = -1;
      for (int i = ei + 1; i < stack.length; i++) {
        if (special.contains(stack[i].name)) {
          furthestAt = i;
          break;
        }
      }
      if (furthestAt < 0) {
        stack.removeRange(ei, stack.length);
        formatting.remove(element);
        return;
      }
      final _RefNode furthest = stack[furthestAt];
      final _RefNode common = stack[ei - 1];
      int bookmark = fi;
      _RefNode lastNode = furthest;
      _RefNode node = furthest;
      int nodeAt = furthestAt;
      for (int inner = 1; ; inner++) {
        nodeAt--;
        node = stack[nodeAt];
        if (identical(node, element)) {
          break;
        }
        int entry = formatting.indexOf(node);
        if (inner > 3 && entry >= 0) {
          formatting.removeAt(entry);
          if (entry < bookmark) {
            bookmark--;
          }
          entry = -1;
        }
        if (entry < 0) {
          stack.removeAt(nodeAt);
          continue;
        }
        final _RefNode copy = _RefNode(node.name);
        formatting[entry] = copy;
        stack[nodeAt] = copy;
        node = copy;
        if (identical(lastNode, furthest)) {
          bookmark = entry + 1;
        }
        lastNode.parent?.children.remove(lastNode);
        copy.children.add(lastNode);
        lastNode.parent = copy;
        lastNode = copy;
      }
      if (const <String>{'table', 'tbody', 'tr'}.contains(common.name)) {
        insertNode(lastNode, common);
      } else {
        lastNode.parent?.children.remove(lastNode);
        common.children.add(lastNode);
        lastNode.parent = common;
      }
      final _RefNode copy = _RefNode(element.name);
      for (final _RefNode child in furthest.children) {
        child.parent = copy;
      }
      copy.children.addAll(furthest.children);
      furthest.children
        ..clear()
        ..add(copy);
      copy.parent = furthest;
      final int at = formatting.indexOf(element);
      formatting.removeAt(at);
      if (at < bookmark) {
        bookmark--;
      }
      formatting.insert(bookmark, copy);
      stack.remove(element);
      stack.insert(stack.indexOf(furthest) + 1, copy);
    }
  }

  bool _elementInScope(_RefNode target) {
    for (int i = stack.length - 1; i >= 0; i--) {
      if (identical(stack[i], target)) {
        return true;
      }
      if (scope.contains(stack[i].name)) {
        return false;
      }
    }
    return false;
  }

  /// The tree in the format of [dumpHtmlTree].
  String dump() {
    final List<String> lines = <String>[];
    void write(_RefNode node, int depth) {
      lines.add(
        '| ${'  ' * depth}${node.name == null ? '"${node.text}"' : '<${node.name}>'}',
      );
      for (final _RefNode child in node.children) {
        write(child, depth + 1);
      }
    }

    for (final _RefNode child in root.children) {
      write(child, 0);
    }
    return lines.join('\n');
  }
}

void main() {
  final List<File> files =
      Directory('test/fixtures/html5lib/tree-construction')
          .listSync()
          .whereType<File>()
          .where((File f) => f.path.endsWith('.dat'))
          .toList()
        ..sort((File a, File b) => a.path.compareTo(b.path));
  final List<_Run> runs = <_Run>[];
  int skippedByRule = 0;
  int skippedScriptOn = 0;
  for (final File file in files) {
    for (final _Html5libCase c in _readCases(file)) {
      if (c.scriptOn) {
        skippedScriptOn++;
        continue;
      }
      if (c.context != null && c.context != 'body') {
        skippedByRule++;
        continue;
      }
      final List<_Entry> entries = _entriesOf(c.document);
      final String? input;
      final List<_Entry>? expected;
      if (c.context == null) {
        input = _documentAsFragment(c.data, entries);
        expected = _bodyChildrenOf(entries);
      } else {
        input = c.data;
        expected = entries;
      }
      if (input == null || expected == null) {
        skippedByRule++;
        continue;
      }
      runs.add(_Run(c.name, input, _dumpOf(_asBuilt(expected))));
    }
  }

  group('html5lib tree construction, specification row '
      '(${runs.length} run, $skippedByRule skipped by rule, '
      '$skippedScriptOn by #script-on)', () {
    for (final _Run run in runs) {
      test(run.name, () {
        printOnFailure('input: ${run.input}');
        expect(dumpHtmlTree(_specificationTree(run.input)), run.expected);
      });
    }
  });

  // One builder, two rows: the legacy row builds the suite's tree for
  // every input with no `pre`, `listing` or `textarea` start tag (the
  // leading line feed fact) but where the specification copies an `a`,
  // which the legacy row never does. Those cases are counted, so a legacy
  // row that copies anchors builds them all and reddens the count.
  // Mutation: give the legacy row `copiesAnchors: true` (red: the count).
  final RegExp preFactStartTag = RegExp(
    r'<(pre|listing|textarea)(?=[\t\n\f\r />]|$)',
    caseSensitive: false,
  );
  final RegExp anchorStartTag = RegExp(
    r'<a(?=[\t\n\f\r />]|$)',
    caseSensitive: false,
  );
  final List<_Run> sharedRuns = <_Run>[
    for (final _Run run in runs)
      if (!preFactStartTag.hasMatch(run.input)) run,
  ];
  test('the legacy row builds the html5lib trees of the '
      '${sharedRuns.length} cases with no pre, listing or textarea, but '
      'where an a is copied', () {
    final List<String> copying = <String>[];
    for (final _Run run in sharedRuns) {
      if (_tree(run.input, HtmlBuilderFacts.legacy) == run.expected) {
        continue;
      }
      expect(anchorStartTag.hasMatch(run.input), isTrue, reason: run.name);
      copying.add(run.name);
    }
    expect(copying, hasLength(_anchorCopyingCases), reason: '$copying');
  });

  group('builder facts, the pre field', () {
    // The text of the `<tag>` element built from `<tag>` + [body] on [facts].
    String textIn(String tag, String body, HtmlBuilderFacts facts) =>
        _tree('<$tag>$body</$tag>', facts);
    String holding(String tag, String text) => '| <$tag>\n|   "$text"';

    for (final String tag in <String>['pre', 'listing', 'textarea']) {
      // Mutation: drop one line feed only in the github row (red on the
      // two- and three-line-feed cases).
      test('$tag: the github row drops up to three leading line feeds', () {
        for (final String body in <String>[
          '\nline',
          '\n\nline',
          '\n\n\nline',
        ]) {
          expect(
            textIn(tag, body, HtmlBuilderFacts.github),
            holding(tag, 'line'),
            reason: body,
          );
        }
        expect(
          textIn(tag, '\n\n\n\n\nline', HtmlBuilderFacts.github),
          holding(tag, '\n\nline'),
        );
      });

      // Mutation: keep dropping after a space (red: `\n  \nline` loses its
      // second line feed).
      test('$tag: a space stops the drop and interior lines stay', () {
        expect(
          textIn(tag, '\n  \nline', HtmlBuilderFacts.github),
          holding(tag, '  \nline'),
        );
        expect(
          textIn(tag, '\n\n  line', HtmlBuilderFacts.github),
          holding(tag, '  line'),
        );
        expect(
          textIn(tag, '\n\na\n\nb', HtmlBuilderFacts.github),
          holding(tag, 'a\n\nb'),
        );
      });

      // Mutation: let the legacy row drop one (red: the legacy case).
      test('$tag: the specification row drops one, the legacy row none', () {
        expect(
          textIn(tag, '\n\nline', HtmlBuilderFacts.specification),
          holding(tag, '\nline'),
        );
        expect(
          textIn(tag, '\nline', HtmlBuilderFacts.legacy),
          holding(tag, '\nline'),
        );
      });
    }

    test('a line feed after <pre><code> is never dropped', () {
      expect(
        _tree('<pre><code>\nx</code></pre>', HtmlBuilderFacts.github),
        '| <pre>\n|   <code>\n|     "\nx"',
      );
    });

    // HTML5 drops a line feed only when it is the token right after the
    // start tag, and a comment is a token, which the tree does not hold.
    // GitHub drops line feeds from the character tokens that follow, so a
    // comment ends its drop too. Mutation: read past a comment without
    // ending the drop (red on both).
    test('a comment ends the drop', () {
      expect(
        _tree('<pre><!--c-->\nx</pre>', HtmlBuilderFacts.specification),
        '| <pre>\n|   "\nx"',
      );
      expect(
        _tree('<pre>\n<!--c-->\n\nline</pre>', HtmlBuilderFacts.github),
        '| <pre>\n|   "\n\nline"',
      );
    });

    // HTML5 reads `</>` as nothing, so the line feeds around it are
    // consecutive character tokens: GitHub drops both, HTML5 only the
    // first. Mutation: end the drop with the text token that holds the
    // first line feed (red on the github row).
    test('the drop goes on across </>, which is no token', () {
      expect(
        _tree('<pre>\n</>\nline</pre>', HtmlBuilderFacts.github),
        '| <pre>\n|   "line"',
      );
      expect(
        _tree('<pre>\n</>\nline</pre>', HtmlBuilderFacts.specification),
        '| <pre>\n|   "\nline"',
      );
    });
  });

  group('builder facts, the a field', () {
    String github(String name) =>
        _tree(_adoptionInputs[name]!, HtmlBuilderFacts.github);

    // Fact 1, the furthest-block step: no copy of an `a` whether the
    // adoption agency runs for `</a>` or for an `<a>` start tag. Mutation:
    // copy the `a` in the furthest-block step (red on all three).
    for (final String name in <String>[
      'adoption-a-div',
      'adoption-a-in-a-div',
      'adoption-a-in-a-div-wrapped',
    ]) {
      test('$name: the furthest block leaves the a with no copy', () {
        expect(github(name), _githubTrees[name]);
      });
    }

    // Fact 2, the inner loop: an `a` met as the inner loop's node is not
    // cloned, so the furthest block goes straight into the common
    // ancestor. Mutation: clone an inner-loop `a` (red: the standard's
    // `<a href="u1"><div>…</div></a>` and `<a href="u1">"\n"</a>`).
    test('adoption-b-over-a-div: the inner loop clones no a', () {
      expect(
        github('adoption-b-over-a-div'),
        _githubTrees['adoption-b-over-a-div'],
      );
    });

    // Fact 3, reconstruction: an `a` entry creates no element. Mutation:
    // reconstruct an `a` entry (red on all three). Keeping a skipped `a`
    // entry on the list, and running the adoption agency on it at the next
    // `<a>`, stays green: no case tells it from leaving the list.
    for (final String name in <String>[
      'adoption-a-para',
      'adoption-a-in-a-para',
      'reconstruct-a-div',
    ]) {
      test('$name: reconstruction creates no a', () {
        expect(github(name), _githubTrees[name]);
      });
    }

    // Controls: `b` follows the standard in all three places. Mutations:
    // key the rule on every formatting element (red on all four); key it on
    // the `<a>` start tag only (red on adoption-a-div,
    // adoption-b-over-a-div and the reconstruction cases).
    for (final String name in <String>[
      'adoption-b-div',
      'adoption-b-para',
      'reconstruct-b-div',
      'adoption-a-over-b-div',
    ]) {
      test('$name: b is cloned and reconstructed as the standard says', () {
        expect(github(name), _githubTrees[name]);
      });
    }

    test('the trailing b is reconstruction for the final line feed', () {
      for (final String name in <String>[
        'reconstruct-b-div',
        'adoption-a-over-b-div',
      ]) {
        final String input = _adoptionInputs[name]!;
        final String tree = _githubTrees[name]!;
        expect(
          _tree(input.substring(0, input.length - 1), HtmlBuilderFacts.github),
          tree.substring(0, tree.lastIndexOf('\n| <b>')),
          reason: name,
        );
      }
    });

    // The standard's trees. Each trailing line feed is worked from the
    // standard: the line feed after the block reconstructs every entry of
    // the list of active formatting elements left closed, which is the `a`
    // copy (or the `b` copy) the adoption agency put on the list and the
    // `</div>` closed. In adoption-a-div the outer loop's second pass pops
    // the copy and takes it off the list, so nothing wraps the line feed.
    // Mutation: the specification row without copies (red).
    test('the specification row copies a as the standard does', () {
      final Map<String, String> standard = <String, String>{
        'reconstruct-a-div': <String>[
          '| <div>',
          '|   <a>',
          '|     href="$_u1"',
          '|     "x"',
          '| <div>',
          '|   <a>',
          '|     href="$_u1"',
          '|     "y"',
          '| <a>',
          '|   href="$_u1"',
          '|   "\n"',
        ].join('\n'),
        'reconstruct-b-div': _githubTrees['reconstruct-b-div']!,
        'adoption-b-over-a-div': <String>[
          '| <div>',
          '|   <b>',
          '|     <a>',
          '|       href="$_u1"',
          '|       "x"',
          '|   <a>',
          '|     href="$_u1"',
          '|     <div>',
          '|       <b>',
          '|         "y"',
          '|       "z"',
          '| <a>',
          '|   href="$_u1"',
          '|   "\n"',
        ].join('\n'),
        'adoption-a-over-b-div': <String>[
          '| <div>',
          '|   <a>',
          '|     href="$_u1"',
          '|     <b>',
          '|       "x"',
          '|   <b>',
          '|     <div>',
          '|       <a>',
          '|         href="$_u1"',
          '|         "y"',
          '|       "z"',
          '| <b>',
          '|   "\n"',
        ].join('\n'),
        'adoption-a-div': <String>[
          '| <div>',
          '|   <a>',
          '|     href="$_u1"',
          '|     "x"',
          '|   <div>',
          '|     <a>',
          '|       href="$_u1"',
          '|       "y"',
          '|     "z"',
          '| "\n"',
        ].join('\n'),
      };
      for (final MapEntry<String, String> entry in standard.entries) {
        expect(
          _tree(_adoptionInputs[entry.key]!, HtmlBuilderFacts.specification),
          entry.value,
          reason: entry.key,
        );
      }
      expect(
        _tree('<a><p>X<a>Y</a>Z</p></a>', HtmlBuilderFacts.specification),
        '| <a>\n| <p>\n|   <a>\n|     "X"\n|   <a>\n|     "Y"\n|   "Z"',
      );
    });

    // Mutation: the legacy row copies a (red).
    test('the legacy row builds the github row trees', () {
      for (final String name in _adoptionInputs.keys) {
        expect(
          _tree(
            _adoptionInputs[name]!,
            HtmlBuilderFacts.legacy,
            profile: HtmlTokenProfile.legacy,
          ),
          _githubTrees[name],
          reason: name,
        );
      }
    });
  });

  // In-body rules whose trees the conformance suite does not pin, each
  // tree as HTML5 builds it (html5lib's for the ruby cases, which the
  // suite runs, and the standard's steps for the rest).
  group('in body, specification row', () {
    String spec(String input) => _tree(input, HtmlBuilderFacts.specification);

    // Mutation: drop `button` from the button scope's boundaries (red: the
    // `div` closes the `p` across the `button`).
    test('a button bounds button scope', () {
      expect(spec('<p><button><div>'), '| <p>\n|   <button>\n|     <div>');
    });

    // Mutation: an `</h2>` pops to an `h2` only (red: the `div` is popped
    // too, so `y` lands at the root).
    test('a heading end tag closes any open heading', () {
      expect(spec('<div><h1>x</h2>y'), '| <div>\n|   <h1>\n|     "x"\n|   "y"');
    });

    // Mutation: a `plaintext` start tag that does not close the `p` (red).
    test('plaintext closes a p', () {
      expect(
        spec('<p>a<plaintext>b</p>'),
        '| <p>\n|   "a"\n| <plaintext>\n|   "b</p>"',
      );
    });

    // Mutation: drop the default scope boundary from `applet`, `marquee`
    // or `object` (red: the inner `p` closes the outer one).
    test('applet, marquee and object bound scope', () {
      for (final String tag in <String>['applet', 'marquee', 'object']) {
        expect(
          spec('<p><$tag><p>x'),
          '| <p>\n|   <$tag>\n|     <p>\n|       "x"',
          reason: tag,
        );
      }
    });

    // `</b>` is ignored and `z` stays in the `marquee`: the marker the
    // `marquee` pushes hides the `b` from the adoption agency, which would
    // return at once anyway, the `b` being open but out of the scope the
    // `marquee` bounds. Mutation: drop both the marker and that return
    // (red: the `marquee` becomes the furthest block). Either alone stays
    // green here; the return alone is reached past a scope boundary that
    // pushes no marker, a `table` or a foreign boundary such as `mi`, and
    // the conformance suite holds those cases.
    test('an end tag whose formatting element is out of scope is ignored', () {
      expect(
        spec('<b>x<marquee>y</b>z'),
        '| <b>\n|   "x"\n|   <marquee>\n|     "yz"',
      );
    });

    // Mutation: an `xmp` start tag that does not reconstruct (red: the
    // `xmp` lands at the root, outside a `b`).
    test('xmp reconstructs the active formatting elements', () {
      expect(
        spec('<p><b>x<xmp>y'),
        '| <p>\n|   <b>\n|     "x"\n| <b>\n|   <xmp>\n|     "y"',
      );
    });

    // Each tag is special, so it is the furthest block of `</b>`.
    // Mutation: drop the special bit from any of them (red: the `b` is
    // popped with the element inside it and `z` lands at the root).
    test('special elements are the furthest block', () {
      for (final String tag in <String>[
        'dir',
        'noscript',
        'search',
        'summary',
      ]) {
        expect(
          spec('<b>x<$tag>y</b>z'),
          '| <b>\n|   "x"\n| <$tag>\n|   <b>\n|     "y"\n|   "z"',
          reason: tag,
        );
      }
    });

    // The first pass of the outer loop clones the `b` in its inner loop,
    // with the `div` as the last node, so the bookmark moves after the `b`
    // clone and the `a` clone goes after it on the list. Every later pass
    // finds the next `div` as the furthest block, so after eight passes
    // the `a` clone is still on the list; the `</div>`s close both clones,
    // and `z` reconstructs them in list order, `b` then `a`. Mutation:
    // leave the bookmark where the `a` was (red: `<a><b>z`).
    test('the bookmark moves after the clone of the first inner node', () {
      final String input = '<div><a><b>x${'<div>' * 9}y</a>${'</div>' * 10}z';
      final String tree = spec(input);
      expect(
        tree.substring(tree.lastIndexOf('\n| <b>')),
        '\n| <b>\n|   <a>\n|     "z"',
      );
    });

    // `</` and a code unit that is not an ASCII letter begin a bogus
    // comment, which ends at the first `>`. Mutation: read the `<` as text
    // (red: the comment's text reaches the tree).
    test('an end tag that starts with no letter is a bogus comment', () {
      expect(spec('</ "x>y">z'), '| "y">z"');
    });

    // An SVG `template` is no HTML `template`: `</template>` met in the
    // `div` (HTML content, "in body") finds no HTML `template` open, so
    // "in head" ignores it and `x` stays in the `div`. Mutation: count
    // SVG and MathML elements in the per-tag open counts (red: the end tag
    // pops every open element, looking for an HTML `template`, and `x`
    // lands at the root).
    test('a foreign element named template is no open template', () {
      expect(
        spec('<svg><template><foreignObject><div></template>x</div>'),
        <String>[
          '| <svg svg>',
          '|   <svg template>',
          '|     <svg foreignObject>',
          '|       <div>',
          '|         "x"',
        ].join('\n'),
      );
    });

    // "In column group" inserts white space and, when the current node is
    // not a `colgroup` (a `col` in a `template` leaves the `template`
    // current), ignores every other character; the spaces on both sides of
    // `a` are kept. Mutation: drop the white space kept from such text
    // (red: only the space before `a` is kept).
    test('column-group text in a template keeps its white space', () {
      expect(
        spec('<template><col> a '),
        <String>[
          '| <template>',
          '|   content',
          '|     <col>',
          '|     "  "',
        ].join('\n'),
      );
    });
  });

  // Under the legacy profile `/>` empties an element in every mode: a
  // `<tr/>` a table mode inserts is popped at once, so the `td` opens a
  // second row. Mutation: pop such an element only in "in body" (red: the
  // `td` opens in the first row).
  test('the legacy profile empties a self-closed element a table mode '
      'inserts', () {
    expect(
      _tree(
        '<table><tr/><td>x',
        HtmlBuilderFacts.legacy,
        profile: HtmlTokenProfile.legacy,
      ),
      <String>[
        '| <table>',
        '|   <tbody>',
        '|     <tr>',
        '|     <tr>',
        '|       <td>',
        '|         "x"',
      ].join('\n'),
    );
  });

  // In SVG content a CDATA section is text, and its control characters are
  // written as GitHub writes them in any text. Mutation: keep the CDATA
  // text's control characters (red: U+0001 stays).
  test('CDATA text in foreign content writes its control characters as '
      'GitHub does', () {
    expect(
      _tree('<svg><![CDATA[a\u0001b]]>', HtmlBuilderFacts.github),
      '| <svg svg>\n|   "a\uFFFDb"',
    );
  });

  // The element model's facts, each against HTML5's list. `select` is
  // left out of the scope boundaries: whether it bounds them is a builder
  // fact, which the conformance suite runs on the specification row
  // (mutation: never let a `select` bound them there, red in that suite)
  // and the github row's `in select` group below holds. Mutations: move
  // any element in or out of a list (red on that list).
  test('the element model holds HTML5\'s element facts', () {
    final Map<String, Set<String>> facts = debugHtmlElementModelFacts();
    Set<String> words(String text) => text.split(RegExp(r'\s+')).toSet();
    final Set<String> scope = words(
      'applet caption html marquee object table td template th',
    );
    final Set<String> known = <String>{
      for (final Set<String> names in facts.values) ...names,
    };
    expect(
      <String, Set<String>>{
        for (final String fact in <String>[
          'phrasing',
          'special',
          'formatting',
          'impliedEnd',
          'scope',
          'listItemScope',
          'buttonScope',
          'tableScope',
          'selectScope',
        ])
          fact: facts[fact]!,
      },
      <String, Set<String>>{
        // HTML5's phrasing content, `area`, `link` and `meta` among it, with
        // the obsolete inline elements; neither `rb`, `rp`, `rt` nor `rtc`.
        'phrasing': words(
          'a abbr area audio b bdi bdo br button canvas cite code data '
          'datalist del dfn em embed i iframe img input ins kbd label link '
          'map mark math meta meter noscript object output picture progress q '
          'ruby s samp script select slot small span strong sub sup svg '
          'template textarea time u var video wbr '
          'acronym applet big blink font image isindex keygen nobr spacer '
          'strike tt',
        ),
        'special': words(
          'address applet area article aside base basefont bgsound '
          'blockquote body br button caption center col colgroup dd details '
          'dir div dl dt embed fieldset figcaption figure footer form frame '
          'frameset h1 h2 h3 h4 h5 h6 head header hgroup hr html iframe img '
          'input keygen li link listing main marquee menu meta nav noembed '
          'noframes noscript object ol p param plaintext pre script search '
          'section select source style summary table tbody td template '
          'textarea tfoot th thead title tr track ul wbr xmp',
        ),
        'formatting': words(
          'a b big code em font i nobr s small strike strong tt u',
        ),
        'impliedEnd': words('dd dt li optgroup option p rb rp rt rtc'),
        'scope': scope,
        'listItemScope': <String>{...scope, 'ol', 'ul'},
        'buttonScope': <String>{...scope, 'button'},
        'tableScope': words('html table template'),
        'selectScope': known.difference(words('optgroup option')),
      },
    );
  });

  // Mutation: flag a name outside the tag filter's list, or miss one (red).
  test('the element model flags the names of the GFM tag filter', () {
    expect(debugHtmlElementModelFacts()['gfmFiltered'], gfmTagFilterNames);
  });

  group('the builder and its names', () {
    HtmlTree build(String html) => buildHtmlTree(
      html,
      profile: HtmlTokenProfile.html5,
      gfmTagFilter: true,
      facts: HtmlBuilderFacts.github,
      budgets: _unbounded,
      surface: null,
    );

    // Mutation: make a builder for each build (red: one per tree).
    test('one builder serves build after build', () {
      build('<p>warm</p>');
      final (
        List<HtmlTree> trees,
        int creations,
      ) = countHtmlTreeBuilderCreations(
        () => <HtmlTree>[
          for (int i = 0; i < 5; i++)
            build('<table><tr><td>$i</td>x</tr></table><b>$i<p>y</b>'),
        ],
      );
      expect(creations, 0);
      for (int i = 0; i < 5; i++) {
        expect(trees[i].repairs, isNonZero);
        expect(
          dumpHtmlTree(trees[i]),
          dumpHtmlTree(trees[0]).replaceAll('0', '$i'),
        );
      }
    });

    // A fragment that leaves an open form, template, select and table, an
    // option the select took, and runs past the block depth bound. Mutation:
    // leave any list, map, root, table of names or copy of the fragment
    // as the build left it (red: its holding is not 0).
    test('the spare builder holds nothing of the last tree', () {
      final HtmlTree tree = buildHtmlTree(
        '<form><template><select><option selected>a</option></select>'
        '</template><table><tr><td>t${'<div>' * 40}<b>x</b>'
        '<math><mi>m</mi></math><svg><desc>d</desc></svg>',
        profile: HtmlTokenProfile.html5,
        gfmTagFilter: true,
        facts: HtmlBuilderFacts.github,
        budgets: const MarkdownBudgets(),
        surface: MarkdownGithubSurface.fileView,
        trackLines: true,
      );
      expect(tree.root.children, isNotEmpty);
      final Map<String, int> holdings = debugHtmlTreeBuilderSpareHoldings();
      expect(holdings, isNotEmpty);
      expect(holdings, <String, int>{
        for (final String holding in holdings.keys) holding: 0,
      });
    });

    // The block that opens a run is read alone until it is known to leave
    // the builder off base, and the reading stops there.
    // Mutation: stop without giving the builder back (red: no builder is
    // spare).
    test('a reading that stops off base gives its builder back', () {
      build('<p>x</p>');
      final DeferredHtmlFragment opener = DeferredHtmlFragment(
        '<div><table><tr><td><b>open\n',
        parentBlockId: 'b',
        options: const MarkdownOptions.github(),
        baseSpan: SourceSpan.zero,
        literalMap: null,
        controlFree: true,
      );
      final (bool atBase, int created) = countHtmlTreeBuilderCreations(
        opener.resolvesToRunBase,
      );
      expect(atBase, isFalse);
      expect(created, 0);
      final Map<String, int> holdings = debugHtmlTreeBuilderSpareHoldings();
      expect(holdings, isNotEmpty);
      expect(holdings, <String, int>{
        for (final String holding in holdings.keys) holding: 0,
      });
    });

    // Mutation: look each tag's id up by its name (red: every tag counts).
    test('a tag of the element model carries its id from the tokenizer', () {
      final (HtmlTree tree, int lookups) = countHtmlTagNameLookups(
        () => build('<div><p class="c">a<b>b</b></p><x-y>c</x-y></div>'),
      );
      // The custom element's start and end tags alone.
      expect(lookups, 2);
      expect(tree.names.debugInternedCount, 1);
    });

    // Mutation: intern the builder's SVG and MathML names in each table
    // (red: a table interns them, and an unknown name's id moves).
    test('the SVG and MathML names the builder reads share one id', () {
      final HtmlTree tree = build(
        '<math><mi>x</mi><mo>+</mo><annotation-xml>y</annotation-xml></math>',
      );
      expect(tree.names.debugInternedCount, 0);
      final HtmlTagNames first = HtmlTagNames();
      final HtmlTagNames second = HtmlTagNames();
      expect(first.idOf('mi'), second.idOf('mi'));
      expect(first.idOf('foreignObject'), second.idOf('foreignObject'));
      expect(first.idOf('x-a'), second.idOf('x-b'));
      expect(htmlTagNameOf(first.idOf('mi'), first), 'mi');
      expect(htmlTagNameOf(second.idOf('x-b'), second), 'x-b');
      expect(first.debugInternedCount, 1);
    });
  });

  group('tokenizer states', () {
    String github(String input, {bool gfmTagFilter = false}) =>
        _tree(input, HtmlBuilderFacts.github, gfmTagFilter: gfmTagFilter);

    // Mutation: RAWTEXT for textarea (red: `&amp;` kept).
    test('textarea and title are RCDATA', () {
      expect(
        github('<textarea><b>x</b> &amp;</textarea>'),
        '| <textarea>\n|   "<b>x</b> &"',
      );
      expect(github('<title>a &amp; b</title>'), '| <title>\n|   "a & b"');
    });

    // Mutation: RCDATA for style (red: `&amp;` decoded).
    test('style and xmp are RAWTEXT, script is script data', () {
      expect(github('<style>a &amp; b</style>'), '| <style>\n|   "a &amp; b"');
      expect(github('<xmp></div>x</xmp>'), '| <xmp>\n|   "</div>x"');
      expect(
        github('<script>a</b>c</script>d'),
        '| <script>\n|   "a</b>c"\n| "d"',
      );
      expect(
        github('<script><!--<script></script>x</script>y'),
        '| <script>\n|   "<!--<script></script>x"\n| "y"',
      );
    });

    // Mutation: keep U+0000 in RCDATA text (red on the textarea).
    test('raw-text states read U+0000 as U+FFFD', () {
      expect(
        github('<textarea>a\u0000b</textarea>'),
        '| <textarea>\n|   "a\uFFFDb"',
      );
      expect(github('<style>a\u0000b</style>'), '| <style>\n|   "a\uFFFDb"');
    });

    test('plaintext reads to the end; noscript holds markup', () {
      expect(
        github('<plaintext></plaintext>x'),
        '| <plaintext>\n|   "</plaintext>x"',
      );
      expect(
        github('<noscript><b>x</b></noscript>'),
        '| <noscript>\n|   <b>\n|     "x"',
      );
    });

    test('with the GFM tag filter a filtered tag is text', () {
      expect(
        github('<textarea>x</textarea>', gfmTagFilter: true),
        '| "<textarea>x</textarea>"',
      );
    });

    // Mutation: HTML5's reading under the legacy profile (red: the
    // textarea and its content reach the tree, `<div<b>` is one tag, `</ x>`
    // is a bogus comment). Entering a raw-text state under the legacy
    // profile changes no reading on its own: the legacy reading drops every
    // element with a raw-text state, its content with it, so no start tag
    // of one reaches the step that would enter the state.
    test('the legacy profile keeps the view tokenizer reading', () {
      for (final String input in <String>[
        '<textarea><b>x</b></textarea>',
        '<div<b>x</b>',
        '<kbd/>y',
        '</ x>z',
        '<![CDATA[a>b]]>c',
        '<p title="t" id=i>q</p>',
      ]) {
        expect(
          debugHtmlTokenReadings(
            input,
            profile: HtmlTokenProfile.legacy,
            builder: true,
          ),
          debugHtmlTokenReadings(
            input,
            profile: HtmlTokenProfile.legacy,
            builder: false,
          ),
          reason: input,
        );
      }
    });
  });

  // The builder half of the removes-form-para capture: GitHub writes
  // `<p>Para </p>secret after.<p></p>` once its sanitizer unwraps the
  // `form`. Mutation: a `form` start tag that does not close the `p` (red).
  test('a form start tag closes an open p', () {
    expect(
      _tree(
        '<p>Para <form>secret</form> after.</p>\n',
        HtmlBuilderFacts.github,
      ),
      '| <p>\n|   "Para "\n| <form>\n|   "secret"\n| " after."\n| <p>\n| "\n"',
    );
  });

  // HTML5 takes an `</p>` or `</br>` in foreign content in HTML content
  // once the foreign elements above an integration point are popped.
  // Mutation: take it again through the foreign-content check (red: the
  // build overflows the stack at an integration point).
  test('</p> and </br> at an integration point are taken in HTML content', () {
    expect(
      _tree('<svg><desc></p>x', HtmlBuilderFacts.github),
      '| <svg svg>\n|   <svg desc>\n|     <p>\n|     "x"',
    );
    expect(
      _tree('<math><mi></br>x', HtmlBuilderFacts.github),
      '| <math math>\n|   <math mi>\n|     <br>\n|     "x"',
    );
    expect(
      _tree('<svg><g><foreignObject><b></p>x', HtmlBuilderFacts.github),
      '| <svg svg>\n|   <svg g>\n|     <svg foreignObject>\n|       <b>\n'
      '|         <p>\n|         "x"',
    );
  });

  // Mutation: a top-level intern map shared by every parse (red: the
  // second tree's `bar` gets the id after `foo`'s).
  test('each tree interns its own unknown names', () {
    final HtmlTree first = buildHtmlTree(
      '<foo>x</foo>',
      profile: HtmlTokenProfile.html5,
      gfmTagFilter: false,
      facts: HtmlBuilderFacts.github,
      budgets: _unbounded,
      surface: null,
    );
    final HtmlTree second = buildHtmlTree(
      '<bar>x</bar>',
      profile: HtmlTokenProfile.html5,
      gfmTagFilter: false,
      facts: HtmlBuilderFacts.github,
      budgets: _unbounded,
      surface: null,
    );
    final int foo = (first.root.children.single as HtmlElement).tagId;
    final int bar = (second.root.children.single as HtmlElement).tagId;
    expect(bar, foo);
    expect(htmlTagNameOf(foo, first.names), 'foo');
    expect(htmlTagNameOf(bar, second.names), 'bar');
  });

  // Mutations: record no offsets without trackLines (red: the untracked
  // build's offsets are 0); count lines without trackLines (red: the
  // untracked build's line deltas are 1); count no lines with it (red).
  test('every node records its literal offsets, and trackLines its lines', () {
    for (final bool trackLines in <bool>[true, false]) {
      final HtmlTree tree = buildHtmlTree(
        '<div>\na</div>\nb',
        profile: HtmlTokenProfile.html5,
        gfmTagFilter: false,
        facts: HtmlBuilderFacts.github,
        budgets: _unbounded,
        surface: null,
        trackLines: trackLines,
      );
      final HtmlElement div = tree.root.children.first as HtmlElement;
      final HtmlText text = div.children.single as HtmlText;
      final HtmlText after = tree.root.children.last as HtmlText;
      final int line = trackLines ? 1 : 0;
      expect(
        <int>[div.literalStart, div.literalEnd, div.endLineDelta],
        <int>[0, 13, line],
        reason: 'trackLines: $trackLines',
      );
      expect(
        <int>[text.literalStart, text.literalEnd, text.startLineDelta],
        <int>[5, 7, 0],
        reason: 'trackLines: $trackLines',
      );
      expect(
        <int>[after.literalStart, after.literalEnd, after.endLineDelta],
        <int>[13, 15, trackLines ? 2 : 0],
        reason: 'trackLines: $trackLines',
      );
    }
  });

  // The repair-flag set the second pass reads: a node fostered, the
  // adoption agency's furthest-block step, and a table closed by a
  // `<table>` start tag; nothing else sets a bit. Mutations: set "fostered"
  // for white-space-only table text (red: the `<table>\n<tr>` case sets
  // it); keep the bits across builds in a field every builder shares (red:
  // the cases after the first repair set it).
  test('the repair flags record fostering, the furthest block and a table '
      'closed by <table>', () {
    int repairsOf(String input) => buildHtmlTree(
      input,
      profile: HtmlTokenProfile.html5,
      gfmTagFilter: false,
      facts: HtmlBuilderFacts.github,
      budgets: _unbounded,
      surface: null,
    ).repairs;
    expect(
      repairsOf('<table><tr><td>a</td>x<td>b</td></tr></table>'),
      HtmlTree.fosteredRepair,
    );
    expect(repairsOf('<b>x<div>y</b>z</div>'), HtmlTree.furthestBlockRepair);
    expect(
      repairsOf('<table><tr><td>x</td></tr><table>'),
      HtmlTree.tableClosedByTableRepair,
    );
    for (final String input in <String>[
      '<table><tr><td>x</td></tr></table>',
      '<table>\n<tr><td>x</td></tr>\n</table>\n',
      '<pre>\n\nline</pre>',
      '<b>x</b>',
    ]) {
      expect(repairsOf(input), 0, reason: input);
    }
  });

  // Foster parenting keeps one foster list per open table and splices it
  // before the table in one step; the tree is the standard's, where each
  // fostered node is inserted before the table at once. The reference
  // builder below inserts that way. Mutation: splice the foster list after
  // the table (red).
  test('per-table foster lists build the trees of insert-before', () {
    for (int seed = 0; seed < 200; seed++) {
      final List<String> soup = _tableSoup(seed);
      final String input = soup.join();
      expect(
        _tree(input, HtmlBuilderFacts.specification),
        _ReferenceBuilder(soup).dump(),
        reason: 'seed $seed: $input',
      );
    }
  });

  // GitHub's table, cell and select rows as the builder's pass-1 trees on
  // the github row, each input the HTML cmark-gfm writes for its Markdown
  // (an HTML block verbatim with its line feed, a paragraph inside
  // `<p>`…`</p>` and a line feed). Each tree is worked from the standard
  // and holds what the file view shows; where the sanitizer still changes
  // it (it unwraps `select`, `option`, `svg` and `template`), the comment
  // says so.
  group('GitHub rows, pass-1 trees', () {
    String github(String input) => _tree(input, HtmlBuilderFacts.github);

    // The text between `</td>` and `<td>` is fostered before the table.
    // Mutation: append text met in a row to the row's last cell (red).
    test('after-td: stray text is fostered before the table', () {
      expect(
        github('<table><tr><td>a</td>stray text<td>b</td></tr></table>\n'),
        <String>[
          '| "stray text"',
          '| <table>',
          '|   <tbody>',
          '|     <tr>',
          '|       <td>',
          '|         "a"',
          '|       <td>',
          '|         "b"',
          '| "\n"',
        ].join('\n'),
      );
    });

    // A table in a cell nests; a `<table>` right after `</tr>` closes the
    // first table and starts a second. Mutation: ignore a `<table>` met "in
    // table" (red: `y`'s table is lost).
    test('table-in-table: a nested table, then two sibling tables', () {
      expect(
        github(
          '<table><tr><td>a<table><tr><td>inner</td></tr></table>b</td></tr>'
          '</table>\n'
          '<table><tr><td>x</td></tr><table><tr><td>y</td></tr></table>\n',
        ),
        <String>[
          '| <table>',
          '|   <tbody>',
          '|     <tr>',
          '|       <td>',
          '|         "a"',
          '|         <table>',
          '|           <tbody>',
          '|             <tr>',
          '|               <td>',
          '|                 "inner"',
          '|         "b"',
          '| "\n"',
          '| <table>',
          '|   <tbody>',
          '|     <tr>',
          '|       <td>',
          '|         "x"',
          '| <table>',
          '|   <tbody>',
          '|     <tr>',
          '|       <td>',
          '|         "y"',
          '| "\n"',
        ].join('\n'),
      );
    });

    // `<tr><b><td>`: the `b` is fostered and closed by the cell, so an
    // empty `b` stands before the table.
    test('td-in-b-table: an empty b is fostered before the table', () {
      expect(
        github(
          '<table><tr><b><td>cell</td></b></tr></table>\n'
          '<p>Next paragraph.</p>\n',
        ),
        <String>[
          '| <b>',
          '| <table>',
          '|   <tbody>',
          '|     <tr>',
          '|       <td>',
          '|         "cell"',
          '| "\n"',
          '| <p>',
          '|   "Next paragraph."',
          '| "\n"',
        ].join('\n'),
      );
    });

    // `<td><b>x<td>y</b>`: the second cell closes the first with its `b`.
    test('td-in-b-cell: the b closes at the cell boundary', () {
      expect(
        github(
          '<table><tr><td><b>x<td>y</b></td></tr></table>\n'
          '<p>Next paragraph.</p>\n',
        ),
        <String>[
          '| <table>',
          '|   <tbody>',
          '|     <tr>',
          '|       <td>',
          '|         <b>',
          '|           "x"',
          '|       <td>',
          '|         "y"',
          '| "\n"',
          '| <p>',
          '|   "Next paragraph."',
          '| "\n"',
        ].join('\n'),
      );
    });

    // Outside a table "in body" ignores the `td` tags. Mutation: insert a
    // `td` start tag met in body as an element (red).
    test('td-in-b-bare: the td tags are ignored', () {
      expect(
        github(
          '<p><b><td>cell</td> after</b></p>\n'
          '<p>Next paragraph.</p>\n',
        ),
        <String>[
          '| <p>',
          '|   <b>',
          '|     "cell after"',
          '| "\n"',
          '| <p>',
          '|   "Next paragraph."',
          '| "\n"',
        ].join('\n'),
      );
    });

    // "In select" ignores the `b`, `div` and `p` tags and keeps their text;
    // the sanitizer unwraps `select` and `option`, leaving GitHub's
    // `abolddp after`. Mutation: insert a `p` met "in select" (red).
    test('select: in select ignores the b, div and p tags', () {
      expect(
        github(
          '<p><select><option>a</option><b>bold</b><div>d</div><p>p</p>'
          '</select> after</p>\n'
          '<p>Next paragraph.</p>\n',
        ),
        <String>[
          '| <p>',
          '|   <select>',
          '|     <option>',
          '|       "a"',
          '|     "bolddp"',
          '|   " after"',
          '| "\n"',
          '| <p>',
          '|   "Next paragraph."',
          '| "\n"',
        ].join('\n'),
      );
    });

    // An unclosed `select` in a paragraph takes in the rest of the
    // document: every later tag is ignored and the text joins the
    // `option`, line feeds kept; the sanitizer unwraps `select` and
    // `option`, leaving GitHub's one paragraph.
    test('unclosed-select-then-para: the select takes in the rest', () {
      expect(
        github(
          '<p><select><option>a</p>\n'
          '<p>Next paragraph with <strong>bold</strong> and '
          '<a href="https://example.com">a link</a>.</p>\n'
          '<p>Last paragraph.</p>\n',
        ),
        <String>[
          '| <p>',
          '|   <select>',
          '|     <option>',
          '|       "a\nNext paragraph with bold and a link.\n'
              'Last paragraph.\n"',
        ].join('\n'),
      );
    });

    // The builder half of the removing-set captures, fed verbatim. The
    // sanitizer unwraps each `select`, `svg` and `template`, leaving
    // GitHub's `secret bold after` and `secret <b>bold</b> after`.
    // Mutation: insert a `b` met "in select" (red: the select case).
    test('removes-select-block: in select drops the b and keeps its text', () {
      expect(
        github('<div><select>secret <b>bold</b></select> after</div>\n'),
        <String>[
          '| <div>',
          '|   <select>',
          '|     "secret bold"',
          '|   " after"',
          '| "\n"',
        ].join('\n'),
      );
    });

    // Mutation: skip the breakout for `b` (red: the `b` stays an
    // `<svg b>`).
    test('removes-svg-block: a b breaks out of the svg', () {
      expect(
        github('<div><svg>secret <b>bold</b></svg> after</div>\n'),
        <String>[
          '| <div>',
          '|   <svg svg>',
          '|     "secret "',
          '|   <b>',
          '|     "bold"',
          '|   " after"',
          '| "\n"',
        ].join('\n'),
      );
    });

    test('removes-template-block: the template holds its contents', () {
      expect(
        github('<div><template>secret <b>bold</b></template> after</div>\n'),
        <String>[
          '| <div>',
          '|   <template>',
          '|     content',
          '|       "secret "',
          '|       <b>',
          '|         "bold"',
          '|   " after"',
          '| "\n"',
        ].join('\n'),
      );
    });

    // The specification parses a `select` as holding markup, so the same
    // input keeps the `b`: the third builder fact.
    test('the specification row keeps markup in a select', () {
      expect(
        _tree(
          '<div><select>secret <b>bold</b></select> after</div>\n',
          HtmlBuilderFacts.specification,
        ),
        <String>[
          '| <div>',
          '|   <select>',
          '|     "secret "',
          '|     <b>',
          '|       "bold"',
          '|   " after"',
          '| "\n"',
        ].join('\n'),
      );
    });
  });

  // The "in select" and "in select in table" modes on the github row, one
  // case per rule, each tree worked from those two insertion modes of the
  // HTML standard's tree construction, the select parsing GitHub's parser
  // follows. The conformance suite runs the specification row, which
  // parses a `select` without these modes, so these cases are what holds
  // them.
  group('github row, in select and in select in table', () {
    String github(String input) => _tree(input, HtmlBuilderFacts.github);

    // "In select in table": a `caption`, `table`, `tbody`, `tfoot`,
    // `thead`, `tr`, `td` or `th` start tag pops the `select`, resets the
    // insertion mode and is reprocessed. Mutation: let "in select" take
    // these tags in a table (red: the `td` is ignored and `y` joins `x`).
    test('a td start tag closes a select in a cell', () {
      expect(
        github('<table><tr><td><select>x<td>y'),
        <String>[
          '| <table>',
          '|   <tbody>',
          '|     <tr>',
          '|       <td>',
          '|         <select>',
          '|           "x"',
          '|       <td>',
          '|         "y"',
        ].join('\n'),
      );
    });

    // The same tags' end tags close the `select` when an element of their
    // name is in table scope: `</td>` closes the `select` and the cell,
    // and `y`, met in the row, is fostered. Mutation: let "in select" take
    // these end tags in a table (red: `y` joins `x` in the `select`).
    test('a td end tag in table scope closes the select and the cell', () {
      expect(
        github('<table><tr><td><select>x</td>y'),
        <String>[
          '| "y"',
          '| <table>',
          '|   <tbody>',
          '|     <tr>',
          '|       <td>',
          '|         <select>',
          '|           "x"',
        ].join('\n'),
      );
    });

    // With no `caption` in table scope `</caption>` is ignored and the
    // `select` stays open. Mutation: skip the table-scope check (red: the
    // `select` closes and `y` lands in the cell).
    test('an end tag out of table scope leaves the select open', () {
      expect(
        github('<table><tr><td><select>x</caption>y'),
        <String>[
          '| <table>',
          '|   <tbody>',
          '|     <tr>',
          '|       <td>',
          '|         <select>',
          '|           "xy"',
        ].join('\n'),
      );
    });

    // `<select>` met in a table mode switches to "in select in table":
    // the `select` is fostered, and `<tr>` closes it and opens a row.
    // Mutation: switch to "in select" from every mode (red: the `tr` is
    // ignored and `x` lands in the `select`).
    test('a select in a table parses in select in table', () {
      expect(
        github('<table><select><tr>x'),
        <String>[
          '| <select>',
          '| "x"',
          '| <table>',
          '|   <tbody>',
          '|     <tr>',
        ].join('\n'),
      );
    });

    // "Reset the insertion mode appropriately" meets the `select` when a
    // `template` in it closes, and picks "in select in table" for a
    // `select` with a `table` above it, so the `td` closes the `select`.
    // Mutation: always pick "in select" (red: the `td` is ignored and `x`
    // lands in the `select`).
    test('reset picks in select in table for a select in a table', () {
      expect(
        github('<table><tr><td><select><template></template><td>x'),
        <String>[
          '| <table>',
          '|   <tbody>',
          '|     <tr>',
          '|       <td>',
          '|         <select>',
          '|           <template>',
          '|             content',
          '|       <td>',
          '|         "x"',
        ].join('\n'),
      );
    });

    // A `template` above the `select` stops reset's search for a `table`,
    // so the `select` in a template in a cell parses "in select" and the
    // `td` is ignored. Mutation: look past the `template` (red: the `td`
    // closes the `select` and `x` follows it in the template's contents).
    test('reset stops at a template above the select', () {
      expect(
        github('<table><tr><td><template><select><template></template><td>x'),
        <String>[
          '| <table>',
          '|   <tbody>',
          '|     <tr>',
          '|       <td>',
          '|         <template>',
          '|           content',
          '|             <select>',
          '|               <template>',
          '|                 content',
          '|               "x"',
        ].join('\n'),
      );
    });

    // An `input`, `keygen` or `textarea` start tag closes the `select` and
    // is reprocessed. Mutation: ignore these tags (red: each tag is
    // dropped and `b` joins `a` in the `select`).
    test('input, keygen and textarea close the select', () {
      for (final String tag in <String>['input', 'keygen']) {
        expect(
          github('<select>a<$tag>b'),
          '| <select>\n|   "a"\n| <$tag>\n| "b"',
          reason: tag,
        );
      }
      expect(
        github('<select>a<textarea>b'),
        '| <select>\n|   "a"\n| <textarea>\n|   "b"',
      );
    });

    // A `select` start tag closes the open `select` and inserts nothing.
    // Mutation: ignore it (red: `b` joins `a`).
    test('a select start tag closes the select', () {
      expect(github('<select>a<select>b'), '| <select>\n|   "a"\n| "b"');
    });

    // `<option>` closes an open `option`; `<optgroup>` and `<hr>` close an
    // open `option` and then an open `optgroup`. Mutation: let `<hr>` or
    // `<optgroup>` leave the `optgroup` open (red: the `hr` or the second
    // `optgroup` nests in the first).
    test('option, optgroup and hr close the option and optgroup', () {
      expect(
        github('<select><option>a<option>b'),
        '| <select>\n|   <option>\n|     "a"\n|   <option>\n|     "b"',
      );
      for (final String tag in <String>['hr', 'optgroup']) {
        expect(
          github('<select><optgroup><option>a<$tag>b'),
          <String>[
            '| <select>',
            '|   <optgroup>',
            '|     <option>',
            '|       "a"',
            if (tag == 'hr') ...<String>['|   <hr>', '|   "b"'],
            if (tag == 'optgroup') ...<String>['|   <optgroup>', '|     "b"'],
          ].join('\n'),
          reason: tag,
        );
      }
    });

    // `</optgroup>` pops an `option` whose parent is an `optgroup`, then
    // the `optgroup`. Mutation: drop the `option` step (red: the second
    // `option` opens in the `optgroup`).
    test('an optgroup end tag closes the option in it', () {
      expect(
        github('<select><optgroup><option>a</optgroup><option>b'),
        <String>[
          '| <select>',
          '|   <optgroup>',
          '|     <option>',
          '|       "a"',
          '|   <option>',
          '|     "b"',
        ].join('\n'),
      );
    });

    // `</option>` and `</optgroup>` are ignored when the current node is
    // not that element (and, for `</optgroup>`, no `option` in an
    // `optgroup`). Mutation: pop the current node for either (red: the
    // `optgroup` or `option` closes and `b` lands in the `select`).
    test('option and optgroup end tags with no such current node are '
        'ignored', () {
      expect(
        github('<select><optgroup>a</option>b'),
        '| <select>\n|   <optgroup>\n|     "ab"',
      );
      expect(
        github('<select><option>a</optgroup>b'),
        '| <select>\n|   <option>\n|     "ab"',
      );
    });

    // `script` and `template` take their "in head" handling: a `script`
    // holds its text as script data, a `template` holds markup.
    // Mutation: ignore either (red: `a<b` is read as markup, and the `b`
    // and `template` tags are dropped).
    test('script and template parse in a select', () {
      expect(
        github('<select><script>a<b</script>c'),
        '| <select>\n|   <script>\n|     "a<b"\n|   "c"',
      );
      expect(
        github('<select><template><b>x</b></template>y'),
        <String>[
          '| <select>',
          '|   <template>',
          '|     content',
          '|       <b>',
          '|         "x"',
          '|   "y"',
        ].join('\n'),
      );
    });
  });
}
