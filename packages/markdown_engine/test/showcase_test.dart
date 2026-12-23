import 'dart:io';

import 'package:markdown_engine/markdown_engine.dart';
import 'package:test/test.dart';

import '../../../tool/src/github_corpus.dart';
import 'support/repo_root.dart';
import 'support/showcase.dart';

/// Every [MarkdownBlockNode] subtype. [of] is an exhaustive switch over the
/// sealed type, so a new subtype stops this file compiling until it has a
/// value here, and the coverage test then asks the showcase to hold it.
enum _BlockType {
  frontmatterNode,
  headingNode,
  paragraphNode,
  codeBlockNode,
  blockQuoteNode,
  alertNode,
  listNode,
  listItemNode,
  tableNode,
  thematicBreakNode,
  htmlBlockNode,
  detailsBlockNode,
  alignedBlockNode,
  figureBlockNode,
  mathBlockNode,
  definitionListNode,
  footnoteDefinitionNode,
  footnoteSectionNode;

  static _BlockType of(MarkdownBlockNode node) => switch (node) {
    FrontmatterNode() => frontmatterNode,
    HeadingNode() => headingNode,
    ParagraphNode() => paragraphNode,
    CodeBlockNode() => codeBlockNode,
    BlockQuoteNode() => blockQuoteNode,
    AlertNode() => alertNode,
    ListNode() => listNode,
    ListItemNode() => listItemNode,
    TableNode() => tableNode,
    ThematicBreakNode() => thematicBreakNode,
    HtmlBlockNode() => htmlBlockNode,
    DetailsBlockNode() => detailsBlockNode,
    AlignedBlockNode() => alignedBlockNode,
    FigureBlockNode() => figureBlockNode,
    MathBlockNode() => mathBlockNode,
    DefinitionListNode() => definitionListNode,
    FootnoteDefinitionNode() => footnoteDefinitionNode,
    FootnoteSectionNode() => footnoteSectionNode,
  };
}

/// Every [MarkdownInlineNode] subtype, filled the same way as [_BlockType].
enum _InlineType {
  textNode,
  softBreakNode,
  hardBreakNode,
  codeSpanNode,
  emphasisNode,
  strongNode,
  strikethroughNode,
  highlightNode,
  subscriptNode,
  superscriptNode,
  linkNode,
  imageNode,
  mathInlineNode,
  footnoteRefNode,
  kbdInlineNode,
  abbrInlineNode,
  anchorInlineNode,
  pictureInlineNode,
  inlineBreakNode,
  rawHtmlInlineNode;

  static _InlineType of(MarkdownInlineNode node) => switch (node) {
    TextNode() => textNode,
    SoftBreakNode() => softBreakNode,
    HardBreakNode() => hardBreakNode,
    CodeSpanNode() => codeSpanNode,
    EmphasisNode() => emphasisNode,
    StrongNode() => strongNode,
    StrikethroughNode() => strikethroughNode,
    HighlightNode() => highlightNode,
    SubscriptNode() => subscriptNode,
    SuperscriptNode() => superscriptNode,
    LinkNode() => linkNode,
    ImageNode() => imageNode,
    MathInlineNode() => mathInlineNode,
    FootnoteRefNode() => footnoteRefNode,
    KbdInlineNode() => kbdInlineNode,
    AbbrInlineNode() => abbrInlineNode,
    AnchorInlineNode() => anchorInlineNode,
    PictureInlineNode() => pictureInlineNode,
    InlineBreakNode() => inlineBreakNode,
    RawHtmlInlineNode() => rawHtmlInlineNode,
  };
}

/// The AST class name an enum value of [_BlockType] or [_InlineType] stands
/// for.
String _typeName(Enum value) =>
    value.name[0].toUpperCase() + value.name.substring(1);

/// One option the SHOWCASE options snippet can state: `write` gives the
/// option's value in a set of options as the snippet writes it, and `copy`
/// gives `into` with the option's value taken from `from`.
typedef _SnippetOption = ({
  String Function(MarkdownOptions options) write,
  MarkdownOptions Function(MarkdownOptions into, MarkdownOptions from) copy,
});

/// The options a snippet line can name, keyed by their `copyWith` parameter
/// name. Options whose value has no literal form (budgets and URL policies)
/// are left out, so a snippet line naming one is unknown, and a difference in
/// one shows as the rebuilt options differing from [showcaseOptions].
final Map<String, _SnippetOption> _snippetOptions = <String, _SnippetOption>{
  'gfmTables': (
    write: (MarkdownOptions o) => '${o.gfmTables}',
    copy: (MarkdownOptions i, MarkdownOptions f) =>
        i.copyWith(gfmTables: f.gfmTables),
  ),
  'gfmStrikethrough': (
    write: (MarkdownOptions o) => '${o.gfmStrikethrough}',
    copy: (MarkdownOptions i, MarkdownOptions f) =>
        i.copyWith(gfmStrikethrough: f.gfmStrikethrough),
  ),
  'gfmTaskLists': (
    write: (MarkdownOptions o) => '${o.gfmTaskLists}',
    copy: (MarkdownOptions i, MarkdownOptions f) =>
        i.copyWith(gfmTaskLists: f.gfmTaskLists),
  ),
  'gfmAutolinks': (
    write: (MarkdownOptions o) => '${o.gfmAutolinks}',
    copy: (MarkdownOptions i, MarkdownOptions f) =>
        i.copyWith(gfmAutolinks: f.gfmAutolinks),
  ),
  'gfmTagFilter': (
    write: (MarkdownOptions o) => '${o.gfmTagFilter}',
    copy: (MarkdownOptions i, MarkdownOptions f) =>
        i.copyWith(gfmTagFilter: f.gfmTagFilter),
  ),
  'footnotes': (
    write: (MarkdownOptions o) => '${o.footnotes}',
    copy: (MarkdownOptions i, MarkdownOptions f) =>
        i.copyWith(footnotes: f.footnotes),
  ),
  'alerts': (
    write: (MarkdownOptions o) => '${o.alerts}',
    copy: (MarkdownOptions i, MarkdownOptions f) =>
        i.copyWith(alerts: f.alerts),
  ),
  'frontmatter': (
    write: (MarkdownOptions o) => '${o.frontmatter}',
    copy: (MarkdownOptions i, MarkdownOptions f) =>
        i.copyWith(frontmatter: f.frontmatter),
  ),
  'definitionLists': (
    write: (MarkdownOptions o) => '${o.definitionLists}',
    copy: (MarkdownOptions i, MarkdownOptions f) =>
        i.copyWith(definitionLists: f.definitionLists),
  ),
  'math': (
    write: (MarkdownOptions o) => '${o.math}',
    copy: (MarkdownOptions i, MarkdownOptions f) => i.copyWith(math: f.math),
  ),
  'headingSlugs': (
    write: (MarkdownOptions o) => '${o.headingSlugs}',
    copy: (MarkdownOptions i, MarkdownOptions f) =>
        i.copyWith(headingSlugs: f.headingSlugs),
  ),
  'highlight': (
    write: (MarkdownOptions o) => '${o.highlight}',
    copy: (MarkdownOptions i, MarkdownOptions f) =>
        i.copyWith(highlight: f.highlight),
  ),
  'subscript': (
    write: (MarkdownOptions o) => '${o.subscript}',
    copy: (MarkdownOptions i, MarkdownOptions f) =>
        i.copyWith(subscript: f.subscript),
  ),
  'superscript': (
    write: (MarkdownOptions o) => '${o.superscript}',
    copy: (MarkdownOptions i, MarkdownOptions f) =>
        i.copyWith(superscript: f.superscript),
  ),
  'emoji': (
    write: (MarkdownOptions o) => '${o.emoji}',
    copy: (MarkdownOptions i, MarkdownOptions f) => i.copyWith(emoji: f.emoji),
  ),
  'smartPunctuation': (
    write: (MarkdownOptions o) => '${o.smartPunctuation}',
    copy: (MarkdownOptions i, MarkdownOptions f) =>
        i.copyWith(smartPunctuation: f.smartPunctuation),
  ),
  'explicitHeadingIds': (
    write: (MarkdownOptions o) => '${o.explicitHeadingIds}',
    copy: (MarkdownOptions i, MarkdownOptions f) =>
        i.copyWith(explicitHeadingIds: f.explicitHeadingIds),
  ),
  'detailsBlocks': (
    write: (MarkdownOptions o) => '${o.detailsBlocks}',
    copy: (MarkdownOptions i, MarkdownOptions f) =>
        i.copyWith(detailsBlocks: f.detailsBlocks),
  ),
  'figureBlocks': (
    write: (MarkdownOptions o) => '${o.figureBlocks}',
    copy: (MarkdownOptions i, MarkdownOptions f) =>
        i.copyWith(figureBlocks: f.figureBlocks),
  ),
  'alignedBlocks': (
    write: (MarkdownOptions o) => '${o.alignedBlocks}',
    copy: (MarkdownOptions i, MarkdownOptions f) =>
        i.copyWith(alignedBlocks: f.alignedBlocks),
  ),
  'kbd': (
    write: (MarkdownOptions o) => '${o.kbd}',
    copy: (MarkdownOptions i, MarkdownOptions f) => i.copyWith(kbd: f.kbd),
  ),
  'abbreviations': (
    write: (MarkdownOptions o) => '${o.abbreviations}',
    copy: (MarkdownOptions i, MarkdownOptions f) =>
        i.copyWith(abbreviations: f.abbreviations),
  ),
  'inlineBreaks': (
    write: (MarkdownOptions o) => '${o.inlineBreaks}',
    copy: (MarkdownOptions i, MarkdownOptions f) =>
        i.copyWith(inlineBreaks: f.inlineBreaks),
  ),
  'resolveHtml': (
    write: (MarkdownOptions o) => '${o.resolveHtml}',
    copy: (MarkdownOptions i, MarkdownOptions f) =>
        i.copyWith(resolveHtml: f.resolveHtml),
  ),
  'htmlTagSet': (
    write: (MarkdownOptions o) => 'MarkdownHtmlTagSet.${o.htmlTagSet.name}',
    copy: (MarkdownOptions i, MarkdownOptions f) =>
        i.copyWith(htmlTagSet: f.htmlTagSet),
  ),
  'githubSurface': (
    write: (MarkdownOptions o) =>
        'MarkdownGithubSurface.${o.githubSurface.name}',
    copy: (MarkdownOptions i, MarkdownOptions f) =>
        i.copyWith(githubSurface: f.githubSurface),
  ),
  'sanitizeHtml': (
    write: (MarkdownOptions o) => '${o.sanitizeHtml}',
    copy: (MarkdownOptions i, MarkdownOptions f) =>
        i.copyWith(sanitizeHtml: f.sanitizeHtml),
  ),
  'sanitizeUrls': (
    write: (MarkdownOptions o) => '${o.sanitizeUrls}',
    copy: (MarkdownOptions i, MarkdownOptions f) =>
        i.copyWith(sanitizeUrls: f.sanitizeUrls),
  ),
  'collapseNestedStrong': (
    write: (MarkdownOptions o) => '${o.collapseNestedStrong}',
    copy: (MarkdownOptions i, MarkdownOptions f) =>
        i.copyWith(collapseNestedStrong: f.collapseNestedStrong),
  ),
  'maxInputLength': (
    write: (MarkdownOptions o) => '${o.maxInputLength}',
    copy: (MarkdownOptions i, MarkdownOptions f) =>
        i.copyWith(maxInputLength: f.maxInputLength),
  ),
  'maxNestingDepth': (
    write: (MarkdownOptions o) => '${o.maxNestingDepth}',
    copy: (MarkdownOptions i, MarkdownOptions f) =>
        i.copyWith(maxNestingDepth: f.maxNestingDepth),
  ),
  'headingSlugStyle': (
    write: (MarkdownOptions o) =>
        'MarkdownSlugStyle.${o.headingSlugStyle.name}',
    copy: (MarkdownOptions i, MarkdownOptions f) =>
        i.copyWith(headingSlugStyle: f.headingSlugStyle),
  ),
  'footnoteLabelMatching': (
    write: (MarkdownOptions o) =>
        'MarkdownFootnoteLabelMatching.${o.footnoteLabelMatching.name}',
    copy: (MarkdownOptions i, MarkdownOptions f) =>
        i.copyWith(footnoteLabelMatching: f.footnoteLabelMatching),
  ),
  'mathSyntax': (
    write: (MarkdownOptions o) => 'MarkdownMathSyntax.${o.mathSyntax.name}',
    copy: (MarkdownOptions i, MarkdownOptions f) =>
        i.copyWith(mathSyntax: f.mathSyntax),
  ),
  'alertPlacement': (
    write: (MarkdownOptions o) =>
        'MarkdownAlertPlacement.${o.alertPlacement.name}',
    copy: (MarkdownOptions i, MarkdownOptions f) =>
        i.copyWith(alertPlacement: f.alertPlacement),
  ),
  'scriptRule': (
    write: (MarkdownOptions o) => 'MarkdownScriptRule.${o.scriptRule.name}',
    copy: (MarkdownOptions i, MarkdownOptions f) =>
        i.copyWith(scriptRule: f.scriptRule),
  ),
  'emojiSet': (
    write: (MarkdownOptions o) => 'MarkdownEmojiSet.${o.emojiSet.name}',
    copy: (MarkdownOptions i, MarkdownOptions f) =>
        i.copyWith(emojiSet: f.emojiSet),
  ),
  'emojiRule': (
    write: (MarkdownOptions o) => 'MarkdownEmojiRule.${o.emojiRule.name}',
    copy: (MarkdownOptions i, MarkdownOptions f) =>
        i.copyWith(emojiRule: f.emojiRule),
  ),
  'softBreakAsHardBreak': (
    write: (MarkdownOptions o) => '${o.softBreakAsHardBreak}',
    copy: (MarkdownOptions i, MarkdownOptions f) =>
        i.copyWith(softBreakAsHardBreak: f.softBreakAsHardBreak),
  ),
};

/// The `name: value` lines of the Dart block that follows [lead] in
/// `doc/SHOWCASE.md`, in order, with the block's first and last lines
/// checked to be a `copyWith` on GitHub's preset.
List<({String name, String value})> _snippetLines(String lead) {
  final List<String> lines = readRepoFile(showcaseMainPath).split('\n');
  final int leadIndex = lines.indexWhere((String line) => line.contains(lead));
  expect(leadIndex, isNot(-1), reason: '$showcaseMainPath has no "$lead".');
  final int open = lines.indexOf('```dart', leadIndex);
  expect(open, isNot(-1), reason: 'No Dart block follows "$lead".');
  final int close = lines.indexOf('```', open + 1);
  expect(close, isNot(-1), reason: 'The Dart block after "$lead" is open.');
  expect(
    lines[open + 1],
    endsWith('= const MarkdownOptions.github().copyWith('),
    reason: "The snippet starts from GitHub's preset.",
  );
  expect(lines[close - 1], ');');
  final RegExp entry = RegExp(r'^  (\w+): (.+),$');
  return <({String name, String value})>[
    for (final String line in lines.sublist(open + 2, close - 1))
      switch (entry.firstMatch(line)) {
        final RegExpMatch match => (name: match[1]!, value: match[2]!),
        null => throw TestFailure(
          'Snippet line "$line" is not "name: value,".',
        ),
      },
  ];
}

/// The text between the opening and closing `---` lines of [source].
String _yamlBody(String source) {
  final List<String> lines = source.split('\n');
  expect(lines.first, '---');
  final int close = lines.indexOf('---', 1);
  expect(close, isNot(-1));
  return lines.sublist(1, close).join('\n');
}

List<Type> _blockTypes(MarkdownDocument document) => <Type>[
  for (final MarkdownBlockNode block in document.blocks) block.runtimeType,
];

/// The blocks of [source] split at blank lines, with a fenced code block,
/// opened by three or more backticks or tildes after any indentation,
/// quote markers and list markers, kept whole to its closing fence (or to
/// the end of [source] when it never closes).
List<String> _blankLineBlocks(String source) {
  final RegExp lead = RegExp(r'^(?:[ \t>]|[-*+][ \t]|[0-9]+[.)][ \t])*');
  final RegExp opener = RegExp(r'^(`{3,}|~{3,})');
  final List<String> blocks = <String>[];
  final List<String> current = <String>[];
  String? fence;
  for (final String line in source.split('\n')) {
    final String body = line.substring(lead.firstMatch(line)!.end);
    if (fence != null) {
      current.add(line);
      final String trimmed = body.trimRight();
      if (trimmed.startsWith(fence) &&
          trimmed.split('').every((String c) => c == fence![0])) {
        fence = null;
      }
      continue;
    }
    if (line.trim().isEmpty) {
      if (current.isNotEmpty) {
        blocks.add(current.join('\n'));
        current.clear();
      }
      continue;
    }
    final RegExpMatch? open = opener.firstMatch(body);
    if (open != null &&
        !(open[1]![0] == '`' && body.substring(open.end).contains('`'))) {
      fence = open[1];
    }
    current.add(line);
  }
  if (current.isNotEmpty) {
    blocks.add(current.join('\n'));
  }
  return blocks;
}

/// The alt text of the image SHOWCASE.md draws to show how a missing local
/// image looks: the one relative image path that has no file.
const String _missingImageAlt = 'Missing image alt text';

/// A document with one marker word in each child list [visitShowcaseNodes]
/// reaches, so the walk test can name the path down to every marker.
const String _walkSource = '''
Lead *emphword* **strongword** ~~strikeword~~ ==highword== H~subword~O x^supword^ [linkword](https://example.org) [**nestedword**](https://example.org) ![altword](a.png) <kbd>kbdword</kbd> ABBRWORD <a id="anchor">anchorword</a> ref[^n].

> quoteword

> [!NOTE]
> alertword

<details>
<summary>summaryword</summary>

detailsword

</details>

<figure>

figureword

<figcaption>captionword</figcaption>
</figure>

<div align="center">

alignedword

</div>

<div>htmlword <em>htmlinlineword</em></div>

termword
: definitionword

| headerword |
| --- |
| bodyword |

- itemword

[^n]: footnoteword

*[ABBRWORD]: An abbreviation
''';

/// The ancestor types [visitShowcaseNodes] passes for each marker word of
/// [_walkSource], one list per visit of the word's text node.
const Map<String, List<List<Type>>> _walkPaths = <String, List<List<Type>>>{
  'emphword': <List<Type>>[
    <Type>[ParagraphNode, EmphasisNode],
  ],
  'strongword': <List<Type>>[
    <Type>[ParagraphNode, StrongNode],
  ],
  'strikeword': <List<Type>>[
    <Type>[ParagraphNode, StrikethroughNode],
  ],
  'highword': <List<Type>>[
    <Type>[ParagraphNode, HighlightNode],
  ],
  'subword': <List<Type>>[
    <Type>[ParagraphNode, SubscriptNode],
  ],
  'supword': <List<Type>>[
    <Type>[ParagraphNode, SuperscriptNode],
  ],
  'linkword': <List<Type>>[
    <Type>[ParagraphNode, LinkNode],
  ],
  'nestedword': <List<Type>>[
    <Type>[ParagraphNode, LinkNode, StrongNode],
  ],
  'altword': <List<Type>>[
    <Type>[ParagraphNode, ImageNode],
  ],
  'kbdword': <List<Type>>[
    <Type>[ParagraphNode, KbdInlineNode],
  ],
  'ABBRWORD': <List<Type>>[
    <Type>[ParagraphNode, AbbrInlineNode],
  ],
  'anchorword': <List<Type>>[
    <Type>[ParagraphNode, AnchorInlineNode],
  ],
  'quoteword': <List<Type>>[
    <Type>[BlockQuoteNode, ParagraphNode],
  ],
  'alertword': <List<Type>>[
    <Type>[AlertNode, ParagraphNode],
  ],
  'summaryword': <List<Type>>[
    <Type>[DetailsBlockNode],
  ],
  'detailsword': <List<Type>>[
    <Type>[DetailsBlockNode, ParagraphNode],
  ],
  'captionword': <List<Type>>[
    <Type>[FigureBlockNode],
  ],
  'figureword': <List<Type>>[
    <Type>[FigureBlockNode, ParagraphNode],
  ],
  'alignedword': <List<Type>>[
    <Type>[AlignedBlockNode, ParagraphNode],
  ],
  'htmlword': <List<Type>>[
    <Type>[HtmlBlockNode, AlignedBlockNode, ParagraphNode],
  ],
  'htmlinlineword': <List<Type>>[
    <Type>[HtmlBlockNode, AlignedBlockNode, ParagraphNode, EmphasisNode],
  ],
  'termword': <List<Type>>[
    <Type>[DefinitionListNode, DefinitionGroup],
  ],
  'definitionword': <List<Type>>[
    <Type>[DefinitionListNode, DefinitionGroup, ParagraphNode],
  ],
  'headerword': <List<Type>>[
    <Type>[TableNode, TableCellNode],
  ],
  'bodyword': <List<Type>>[
    <Type>[TableNode, TableCellNode],
  ],
  'itemword': <List<Type>>[
    <Type>[ListNode, ListItemNode, ParagraphNode],
  ],
  'footnoteword': <List<Type>>[
    <Type>[FootnoteSectionNode, FootnoteDefinitionNode, ParagraphNode],
  ],
};

void main() {
  const MarkdownEngine engine = MarkdownEngine();
  const MarkdownOptions github = MarkdownOptions.github();
  final Map<String, MarkdownOptions> optionSets = <String, MarkdownOptions>{
    'showcaseOptions': showcaseOptions,
    'github()': github,
  };

  test('the showcase documents hold every block and inline node type, alert '
      'kind, task state and frontmatter format', () {
    final List<({String path, MarkdownDocument document})> documents =
        showcaseDocuments();
    final Set<_BlockType> blockTypes = <_BlockType>{};
    final Set<_InlineType> inlineTypes = <_InlineType>{};
    final Set<AlertKind> alertKinds = <AlertKind>{};
    final Set<bool> taskStates = <bool>{};
    final Set<String> frontmatterFormats = <String>{};
    for (final (:String path, :MarkdownDocument document) in documents) {
      expect(document.toHtml, returnsNormally, reason: path);
      visitShowcaseNodes(document, (List<Object> ancestors, Object node) {
        switch (node) {
          case MarkdownBlockNode():
            blockTypes.add(_BlockType.of(node));
            switch (node) {
              case FrontmatterNode():
                frontmatterFormats.add(node.format);
              case AlertNode():
                alertKinds.add(node.kind);
              case ListItemNode(:final bool taskState?):
                taskStates.add(taskState);
              default:
                break;
            }
          case MarkdownInlineNode():
            inlineTypes.add(_InlineType.of(node));
          default:
            fail('The walk visited ${node.runtimeType}.');
        }
      });
    }

    final List<String> missingBlocks = <String>[
      for (final _BlockType type in _BlockType.values)
        if (!blockTypes.contains(type)) _typeName(type),
    ];
    expect(
      missingBlocks,
      isEmpty,
      reason: 'Missing block node types: ${missingBlocks.join(', ')}',
    );
    final List<String> missingInlines = <String>[
      for (final _InlineType type in _InlineType.values)
        if (!inlineTypes.contains(type)) _typeName(type),
    ];
    expect(
      missingInlines,
      isEmpty,
      reason: 'Missing inline node types: ${missingInlines.join(', ')}',
    );
    final List<String> missingAlerts = <String>[
      for (final AlertKind kind in AlertKind.values)
        if (!alertKinds.contains(kind)) kind.name,
    ];
    expect(
      missingAlerts,
      isEmpty,
      reason: 'Missing alert kinds: ${missingAlerts.join(', ')}',
    );
    expect(taskStates, <bool>{
      false,
      true,
    }, reason: 'The showcase holds an unchecked and a checked task item.');
    expect(frontmatterFormats, containsAll(<String>['yaml', 'toml']));

    MarkdownDocument documentAt(String path) => documents
        .firstWhere(
          (({String path, MarkdownDocument document}) entry) =>
              entry.path == path,
        )
        .document;
    final MarkdownDocument main = documentAt(showcaseMainPath);
    expect(main.frontmatter?.format, 'yaml');
    expect(main.frontmatter?.entries, isNotEmpty);
    final MarkdownDocument toml = documentAt(
      'doc/showcase/frontmatter-toml.md',
    );
    expect(toml.frontmatter?.format, 'toml');
    expect(toml.frontmatter?.entries, isNotEmpty);
    final MarkdownDocument invalid = documentAt(
      'doc/showcase/frontmatter-invalid.md',
    );
    expect(invalid.frontmatter?.format, 'yaml');
    expect(invalid.frontmatter?.entries, isEmpty);
    expect(
      invalid.blocks.whereType<HeadingNode>().map((HeadingNode h) => h.text),
      contains('Invalid YAML frontmatter'),
      reason: 'A document with invalid YAML frontmatter keeps its heading.',
    );
  });

  test('the options snippet in SHOWCASE.md states showcaseOptions', () {
    final List<({String name, String value})> snippet = _snippetLines(
      "The document is written for GitHub's preset",
    );
    MarkdownOptions rebuilt = github;
    for (final (:String name, :String value) in snippet) {
      final _SnippetOption? option = _snippetOptions[name];
      expect(option, isNotNull, reason: 'Unknown option "$name".');
      expect(
        value,
        option!.write(showcaseOptions),
        reason: 'The snippet writes $name as $value.',
      );
      expect(
        value,
        isNot(option.write(github)),
        reason: 'The snippet sets $name to the value github() already has.',
      );
      rebuilt = option.copy(rebuilt, showcaseOptions);
    }
    final Set<String> stated = <String>{
      for (final (:String name, value: _) in snippet) name,
    };
    final List<String> unstated = <String>[
      for (final MapEntry<String, _SnippetOption>(:String key, :value)
          in _snippetOptions.entries)
        if (value.write(showcaseOptions) != value.write(github) &&
            !stated.contains(key))
          key,
    ];
    expect(
      unstated,
      isEmpty,
      reason:
          'showcaseOptions differs from github() in options the snippet '
          'does not state: ${unstated.join(', ')}',
    );
    expect(
      rebuilt,
      showcaseOptions,
      reason: 'github() with the snippet applied equals showcaseOptions.',
    );
  });

  test('the showcase documents hold every showcase combination', () {
    final List<String> names = <String>[
      for (final ShowcaseCombination combination in showcaseCombinations)
        combination.name,
    ];
    expect(names.toSet(), hasLength(names.length), reason: 'Names repeat.');
    final Set<String> present = <String>{};
    for (final (path: _, :MarkdownDocument document) in showcaseDocuments()) {
      visitShowcaseNodes(document, (List<Object> ancestors, Object node) {
        for (final ShowcaseCombination combination in showcaseCombinations) {
          if (combination.holds(ancestors, node)) {
            present.add(combination.name);
          }
        }
      });
    }
    final List<String> missing = <String>[
      for (final String name in names)
        if (!present.contains(name)) name,
    ];
    expect(
      missing,
      isEmpty,
      reason: 'Missing combinations: ${missing.join('; ')}',
    );
  });

  test("the heading slugs SHOWCASE.md states are GitHub's slugs", () {
    final MarkdownDocument document = engine.parse(
      readRepoFile(showcaseMainPath),
      options: github,
    );
    final List<String> slugs = <String>[
      for (final MarkdownOutlineItem item in document.outline) item.slug,
    ];
    expect(
      slugs,
      containsAll(<String>[
        'heading-with-k-a-footnote1-anda-break',
        'setext-headingover-two-lines',
      ]),
    );
  });

  test('SHOWCASE.md draws doc/showcase/shape.svg, every relative image path '
      'it names is a file under doc/, and its missing-image example names '
      'none', () {
    final MarkdownDocument document = engine.parse(
      readRepoFile(showcaseMainPath),
      options: showcaseOptions,
    );
    final List<String> sources = <String>[];
    final List<String> missingExamples = <String>[];
    visitShowcaseNodes(document, (List<Object> ancestors, Object node) {
      switch (node) {
        case ImageNode(alt: _missingImageAlt, :final String destination):
          missingExamples.add(destination);
        case ImageNode(:final String destination):
          sources.add(destination);
        case PictureInlineNode(
          :final String lightSource,
          :final String darkSource,
        ):
          sources
            ..add(lightSource)
            ..add(darkSource);
        default:
          break;
      }
    });
    expect(sources, contains('showcase/shape.svg'));
    expect(missingExamples, hasLength(1));
    expect(
      File(repoPath('doc/${missingExamples.single}')).existsSync(),
      isFalse,
      reason: 'The missing-image example names a file that exists.',
    );
    final List<String> relative = <String>[
      for (final String source in sources)
        if (source.isNotEmpty &&
            !source.startsWith('data:') &&
            !source.contains('://'))
          source,
    ];
    expect(relative, isNotEmpty);
    final List<String> unresolved = <String>[
      for (final String source in relative)
        if (!File(repoPath('doc/$source')).existsSync()) source,
    ];
    expect(
      unresolved,
      isEmpty,
      reason: 'Image paths with no file under doc/: ${unresolved.join(', ')}',
    );
  });

  test('the reference-style image in SHOWCASE.md is written in the reference '
      'form', () {
    final String source = readRepoFile(showcaseMainPath);
    final MarkdownDocument document = engine.parse(
      source,
      options: showcaseOptions,
    );
    final List<String> written = <String>[];
    visitShowcaseNodes(document, (List<Object> ancestors, Object node) {
      if (node case ImageNode(
        title: 'Reference title',
        :final SourceSpan span,
      )) {
        written.add(source.substring(span.startOffset, span.endOffset));
      }
    });
    expect(written, <String>['![Reference image][blue]']);
  });

  test('every fragment link in SHOWCASE.md jumps to an id or name the page '
      'draws', () {
    final MarkdownDocument document = engine.parse(
      readRepoFile(showcaseMainPath),
      options: showcaseOptions,
    );
    final List<String> fragments = <String>[];
    visitShowcaseNodes(document, (List<Object> ancestors, Object node) {
      if (node case LinkNode(
        :final String destination,
      ) when destination.startsWith('#')) {
        fragments.add(destination.substring(1));
      }
    });
    expect(
      fragments,
      containsAll(<String>[
        '4-links',
        'custom-id',
        'anchor-here',
        'named-anchor',
        'a-heading-inside-a-closed-disclosure',
      ]),
    );
    // A standalone export writes ids bare, so a `#slug` link names its target
    // as written.
    final String html = document.toHtml(
      render: const MarkdownHtmlRenderOptions(idPrefix: ''),
    );
    final List<String> unresolved = <String>[
      for (final String fragment in fragments)
        if (!html.contains('id="$fragment"') &&
            !html.contains('name="$fragment"'))
          fragment,
    ];
    expect(
      unresolved,
      isEmpty,
      reason: 'Fragment links with no target: ${unresolved.join(', ')}',
    );
  });

  // Once doc/showcase/budgets/ holds pages, a listing that skips budgets/
  // leaves them out of budgetPages() and turns this test red.
  test('every Markdown file under doc/showcase/ is a showcase document or a '
      'budget page, and parses and exports under both option sets', () {
    final List<String> listed = <String>[
      for (final FileSystemEntity entity in Directory(
        repoPath(showcaseDirectoryPath),
      ).listSync(recursive: true))
        if (entity is File && entity.path.endsWith('.md'))
          repoRelativePath(entity),
    ]..sort();
    final List<String> known = <String>[
      for (final (:String path, document: _) in showcaseDocuments())
        if (path != showcaseMainPath) path,
      ...budgetPages(),
    ]..sort();
    expect(known, listed);

    for (final String path in <String>[showcaseMainPath, ...listed]) {
      final String source = readRepoFile(path);
      for (final MapEntry<String, MarkdownOptions>(:String key, :value)
          in optionSets.entries) {
        final MarkdownDocument document = engine.parse(source, options: value);
        expect(document.toHtml, returnsNormally, reason: '$path under $key');
      }
    }
  });

  test('each showcase corpus fixture is one whole numbered section of '
      'SHOWCASE.md followed by whole blocks of it, one file fixture per '
      'section', () {
    // Mutation: edit one word in the footnote definition appended to
    // showcase-headings' input, delete the last line of a block or a whole
    // block from a section's input, or drop a section's fixture (each red).
    final String showcase = readRepoFile(showcaseMainPath);
    final List<String> lines = showcase.split('\n');
    final RegExp sectionHeading = RegExp(r'^## [0-9]+\. ');
    final Map<String, String> sectionText = <String, String>{};
    String? openHeading;
    final List<String> openLines = <String>[];
    void closeSection() {
      if (openHeading != null) {
        sectionText[openHeading] = openLines.join('\n').trim();
      }
      openLines.clear();
    }

    for (final String line in lines) {
      if (sectionHeading.hasMatch(line)) {
        closeSection();
        openHeading = line;
      }
      if (openHeading != null) {
        openLines.add(line);
      }
    }
    closeSection();
    final List<String> sections = sectionText.keys.toList();
    expect(sections, hasLength(18));
    final Set<String> showcaseBlocks = _blankLineBlocks(showcase).toSet();
    final Map<String, String> fixtureOfSection = <String, String>{};
    for (final GithubCorpusFixture fixture in loadGithubCorpusManifest(
      repoPath('corpus/github/manifest.json'),
    ).fixtures) {
      if (!fixture.id.startsWith('showcase-') || fixture.mode != 'file') {
        continue;
      }
      final String input = readRepoFile(fixture.inputPath);
      for (final String block in _blankLineBlocks(input)) {
        expect(
          showcaseBlocks,
          contains(block),
          reason:
              '${fixture.id} holds a block that is not a whole block of '
              '$showcaseMainPath:\n$block',
        );
      }
      final String heading = input.split('\n').first;
      expect(sections, contains(heading), reason: fixture.id);
      expect(
        input.startsWith(sectionText[heading]!),
        isTrue,
        reason: '${fixture.id} does not start with the whole of "$heading".',
      );
      expect(
        fixtureOfSection[heading],
        isNull,
        reason:
            '${fixture.id} and ${fixtureOfSection[heading]} both record '
            '"$heading".',
      );
      fixtureOfSection[heading] = fixture.id;
    }
    expect(fixtureOfSection.keys, unorderedEquals(sections));
  });

  test('the duplicate-key frontmatter corpus input is the showcase edge '
      'document byte for byte', () {
    // Mutation: change the duplicate key's second value in the corpus input.
    expect(
      File(
        repoPath('corpus/github/inputs/frontmatter-duplicate-key.md'),
      ).readAsBytesSync(),
      File(
        repoPath('$showcaseDirectoryPath/frontmatter-duplicate-key.md'),
      ).readAsBytesSync(),
    );
  });

  group('the edge documents', () {
    for (final MapEntry<String, MarkdownOptions>(key: String label, :value)
        in optionSets.entries) {
      MarkdownDocument parse(String name) => engine.parse(
        readRepoFile('$showcaseDirectoryPath/$name'),
        options: value,
      );

      test('empty.md and whitespace-only.md give no blocks under $label', () {
        expect(readRepoFile('$showcaseDirectoryPath/empty.md'), isEmpty);
        expect(
          readRepoFile('$showcaseDirectoryPath/whitespace-only.md'),
          '   \n\n\t\n',
        );
        for (final String name in <String>['empty.md', 'whitespace-only.md']) {
          final MarkdownDocument document = parse(name);
          expect(document.blocks, isEmpty, reason: name);
          expect(document.frontmatter, isNull, reason: name);
        }
      });

      test('frontmatter-only.md gives the frontmatter alone under $label', () {
        final MarkdownDocument document = parse('frontmatter-only.md');
        expect(_blockTypes(document), <Type>[FrontmatterNode]);
        expect(document.frontmatter?.entries, <String, Object?>{
          'title': 'Only frontmatter',
        });
      });

      test('frontmatter-empty.md gives an empty frontmatter, then one '
          'paragraph, under $label', () {
        final MarkdownDocument document = parse('frontmatter-empty.md');
        expect(_blockTypes(document), <Type>[FrontmatterNode, ParagraphNode]);
        expect(document.frontmatter?.raw, isEmpty);
        expect(document.frontmatter?.entries, isEmpty);
        expect(
          (document.blocks[1] as ParagraphNode).toPlainText(),
          'Text after an empty frontmatter block.',
        );
      });

      test('frontmatter-deep.md nests one level past the structured depth, '
          'keeps its raw text with no entries, then gives the heading, '
          'under $label', () {
        final String source = readRepoFile(
          '$showcaseDirectoryPath/frontmatter-deep.md',
        );
        final String yaml = _yamlBody(source);
        final MarkdownDocument document = parse('frontmatter-deep.md');
        expect(_blockTypes(document), <Type>[FrontmatterNode, HeadingNode]);
        expect(document.frontmatter?.format, 'yaml');
        expect(
          document.frontmatter?.entries,
          isEmpty,
          reason: 'Past the structured depth the frontmatter has no entries.',
        );
        expect(document.frontmatter?.raw, yaml);
        expect(
          yaml.split('\n'),
          hasLength(MarkdownFrontmatter.maxStructuredDepth + 1),
          reason: 'One mapping level per line, one past the structured depth.',
        );
        expect((document.blocks[1] as HeadingNode).text, 'YAML nested 17 deep');
      });

      test('frontmatter-duplicate-key.md keeps one title row, first, holding '
          'the second value, then author, under $label', () {
        final MarkdownDocument document = parse('frontmatter-duplicate-key.md');
        expect(_blockTypes(document), <Type>[FrontmatterNode, ParagraphNode]);
        final Map<String, Object?> entries = document.frontmatter!.entries;
        expect(entries.keys.toList(), <String>['title', 'author']);
        expect(entries['title'], 'Second value');
        expect(entries['author'], 'Someone');
      });
    }
  });

  test('visitShowcaseNodes reaches every child list once, parents first, '
      'with the path down to each node as its ancestors', () {
    final MarkdownDocument document = engine.parse(
      _walkSource,
      options: showcaseOptions,
    );
    final Set<Object> visited = Set<Object>.identity();
    final Map<String, List<List<Type>>> paths = <String, List<List<Type>>>{};
    final Map<String, List<Object>> parents = <String, List<Object>>{};
    visitShowcaseNodes(document, (List<Object> ancestors, Object node) {
      expect(visited.add(node), isTrue, reason: '$node is visited twice.');
      for (final Object ancestor in ancestors) {
        if (ancestor is MarkdownBlockNode || ancestor is MarkdownInlineNode) {
          expect(
            visited.contains(ancestor),
            isTrue,
            reason:
                '${node.runtimeType} is visited before its ancestor '
                '${ancestor.runtimeType}.',
          );
        }
      }
      if (ancestors.isEmpty) {
        expect(
          document.blocks.any(
            (MarkdownBlockNode block) => identical(block, node),
          ),
          isTrue,
        );
      }
      if (node is TextNode && _walkPaths.containsKey(node.text.trim())) {
        final String word = node.text.trim();
        (paths[word] ??= <List<Type>>[]).add(<Type>[
          for (final Object ancestor in ancestors) ancestor.runtimeType,
        ]);
        parents[word] = ancestors;
      }
    });
    expect(paths, _walkPaths);

    final TableNode table = document.blocks.whereType<TableNode>().single;
    expect(parents['headerword']![1], same(table.headers.single));
    expect(parents['bodyword']![1], same(table.rows.single.single));
  });
}
