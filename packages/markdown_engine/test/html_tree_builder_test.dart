import 'dart:io';

import 'package:markdown_engine/src/entities.dart'
    show replaceGithubControlCharacters;
import 'package:markdown_engine/src/html_block_parser.dart'
    show
        HtmlBuilderFacts,
        HtmlElement,
        HtmlText,
        HtmlTokenProfile,
        HtmlTree,
        buildHtmlTree,
        debugHtmlElementModelFacts,
        debugHtmlTokenReadings,
        htmlTagNameOf;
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

/// The start tags whose handling needs an insertion mode or foreign content
/// the builder does not build: a case whose input holds one is skipped.
const Set<String> _casesForLaterModes = <String>{
  'table',
  'caption',
  'colgroup',
  'col',
  'tbody',
  'thead',
  'tfoot',
  'tr',
  'td',
  'th',
  'select',
  'option',
  'optgroup',
  'template',
  'svg',
  'math',
  'frameset',
};

final RegExp _laterModeStartTag = RegExp(
  '<(${_casesForLaterModes.join('|')})(?=[\\t\\n\\f\\r />]|\$)',
  caseSensitive: false,
);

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
/// only for a `table` start tag ([_casesForLaterModes]).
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

void main() {
  final List<File> files =
      Directory('test/fixtures/html5lib/tree-construction')
          .listSync()
          .whereType<File>()
          .where((File f) => f.path.endsWith('.dat'))
          .toList()
        ..sort((File a, File b) => a.path.compareTo(b.path));
  final List<_Run> runs = <_Run>[];
  int skippedForLaterModes = 0;
  int skippedByRule = 0;
  for (final File file in files) {
    for (final _Html5libCase c in _readCases(file)) {
      if (c.scriptOn || (c.context != null && c.context != 'body')) {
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
      if (_laterModeStartTag.hasMatch(input)) {
        skippedForLaterModes++;
        continue;
      }
      runs.add(_Run(c.name, input, _dumpOf(_asBuilt(expected))));
    }
  }

  group('html5lib tree construction, specification row '
      '(${runs.length} run, $skippedForLaterModes skipped for later modes, '
      '$skippedByRule skipped by rule)', () {
    for (final _Run run in runs) {
      test(run.name, () {
        printOnFailure('input: ${run.input}');
        expect(dumpHtmlTree(_specificationTree(run.input)), run.expected);
      });
    }
  });

  // One builder, two rows: the legacy row builds the suite's trees for the
  // inputs where the rows agree, those holding no `a`, `pre`, `listing` or
  // `textarea` start tag (the two facts the rows differ on).
  final RegExp rowFactStartTag = RegExp(
    r'<(a|pre|listing|textarea)(?=[\t\n\f\r />]|$)',
    caseSensitive: false,
  );
  final List<_Run> sharedRuns = <_Run>[
    for (final _Run run in runs)
      if (!rowFactStartTag.hasMatch(run.input)) run,
  ];
  test('the legacy row builds the html5lib trees of the '
      '${sharedRuns.length} cases with no a, pre, listing or textarea', () {
    for (final _Run run in sharedRuns) {
      expect(
        _tree(run.input, HtmlBuilderFacts.legacy),
        run.expected,
        reason: run.name,
      );
    }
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
    // green; the return alone is reached only past a `table` or a foreign
    // element, which push no marker and which the later insertion modes
    // build.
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
  });

  // The element model's facts, each against HTML5's list. Mutations:
  // move any element in or out of a list (red on that list).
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

  // Mutation: a top-level intern map shared by every parse (red: the
  // second tree's `bar` gets the id after `foo`'s).
  test('each tree interns its own unknown names', () {
    final HtmlTree first = buildHtmlTree(
      '<foo>x</foo>',
      profile: HtmlTokenProfile.html5,
      gfmTagFilter: false,
      facts: HtmlBuilderFacts.github,
    );
    final HtmlTree second = buildHtmlTree(
      '<bar>x</bar>',
      profile: HtmlTokenProfile.html5,
      gfmTagFilter: false,
      facts: HtmlBuilderFacts.github,
    );
    final int foo = (first.root.children.single as HtmlElement).tagId;
    final int bar = (second.root.children.single as HtmlElement).tagId;
    expect(bar, foo);
    expect(htmlTagNameOf(foo, first.names), 'foo');
    expect(htmlTagNameOf(bar, second.names), 'bar');
  });

  // Mutation: record no offsets (red).
  test('trackSpans records literal offsets and lines', () {
    final HtmlTree tree = buildHtmlTree(
      '<div>\na</div>b',
      profile: HtmlTokenProfile.html5,
      gfmTagFilter: false,
      facts: HtmlBuilderFacts.github,
      trackSpans: true,
    );
    final HtmlElement div = tree.root.children.first as HtmlElement;
    final HtmlText text = div.children.single as HtmlText;
    final HtmlText after = tree.root.children.last as HtmlText;
    expect(
      <int>[div.literalStart, div.literalEnd, div.endLineDelta],
      <int>[0, 13, 1],
    );
    expect(
      <int>[text.literalStart, text.literalEnd, text.startLineDelta],
      <int>[5, 7, 0],
    );
    expect(<int>[after.literalStart, after.literalEnd], <int>[13, 14]);
  });
}
