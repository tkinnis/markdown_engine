// For two nodes with the same blockId in consecutive documents of one
// editor (an incremental edit, or a full reparse reconciled with the
// previous document), an identical contentIdentity implies the same nested
// block ids in the same order. Renderer caches reuse a built subtree on an
// identical contentIdentity, so every nested id that subtree carries must
// still name the same block.
import 'dart:io';

import 'package:markdown_engine/markdown_engine.dart';
import 'package:test/test.dart';

import 'support/showcase.dart';

/// Every `corpus/github` input, the extension fixtures and the deep nesting
/// fixture, named rather than globbed so a fixture added elsewhere does not
/// join this test. The showcase documents join by listing, because the
/// showcase is the document that holds every construct.
const List<String> _githubFixtures = <String>[
  'abbreviations-literal',
  'alert-lowercase-marker',
  'alert-nested-in-blockquote',
  'alert-nested-in-list',
  'alert-text-on-marker-line',
  'comment-extensions-alerts-math-details-kbd',
  'comment-frontmatter-not-stripped',
  'comment-headings-no-anchors',
  'comment-inline-html-a-href',
  'comment-soft-break-br',
  'container-nesting-cap',
  'copy-alert-title-and-list-markers',
  'copy-frontmatter-and-footnote-backlinks',
  'copy-keyboard-extend-unbuilt',
  'copy-soft-break-as-space',
  'emoji-gemoji-sparkles',
  'emoji-image-only-octocat',
  'footnote-case-insensitive-label',
  'footnote-undefined-reference',
  'frontmatter-nested-yaml',
  'heading-explicit-id-atx',
  'heading-explicit-id-setext-nested-charset',
  'heading-slug-duplicate-dedup',
  'heading-slug-emoji',
  'heading-slug-empty',
  'heading-slug-strasse',
  'heading-slug-tab',
  'heading-slug-underscore-and-spaces',
  'heading-weight',
  'highlight-and-deflist-literal',
  'html-block-anchor-id',
  'html-containers-in-list-and-quote',
  'html-deep-fragment-cap',
  'html-details-no-summary',
  'html-details-open-attribute',
  'html-div-align-blank-lines',
  'html-fieldset-and-label',
  'html-headings-anchors-and-dedup',
  'html-img-align-attribute',
  'html-img-control-and-bidi-attrs',
  'html-img-percent-width',
  'html-inline-anchor-name',
  'html-inline-script-and-style',
  'html-multi-attr-align-blank-lines',
  'html-named-entities-full',
  'html-ol-start-leading-digits',
  'html-picture-prefers-color-scheme',
  'html-pre-leading-newline',
  'html-svg-stripped',
  'html-table-structure-and-rows',
  'html-td-and-li-no-markdown',
  'html-type6-no-markdown',
  'html-unknown-block-elements',
  'inline-abbr-tooltip',
  'inline-cite-dfn-tt',
  'inline-crossed-formatting-tags',
  'inline-html-a-href-containers',
  'inline-html-a-href-paragraph',
  'inline-kbd-bare-vs-attributed',
  'inline-pi-decl-cdata',
  'inline-unclosed-formatting-tag',
  'inline-unknown-tags-dropped',
  'inline-widget-span-runs',
  'linked-image-focus',
  'look-footnote-section-muted-gutter',
  'look-inline-code-run-colour',
  'look-list-marker-alignment',
  'look-task-checkbox-sizing',
  'mailto-links-live',
  'math-backtick-inline',
  'math-dollar-currency-probe',
  'math-dollar-spacing-rules',
  'math-escaped-parens-brackets',
  'math-fenced-code-block',
  'math-inline-double-dollar',
  'nav-anchor-case-sensitivity',
  'nav-details-closed-anchor-reveal',
  'nav-footnote-anchor-namespace',
  'nav-jump-to-place-fraction',
  'nested-links-html-block',
  'nested-links-inline-and-markdown',
  'outline-cr-normalisation-lines',
  'outline-nested-headings-quotes-lists',
  'perf-heading-semantics-platform',
  'perf-keystroke-suffix-identity',
  'perf-virtualization-and-selection-containers',
  'rtl-alert-bar-and-corners',
  'rtl-blockquote-bar',
  'rtl-definition-list-indent',
  'rtl-footnote-backlink-gap',
  'rtl-unaligned-table-cells',
  'smart-punctuation-literal',
  'superscript-spaces-and-brackets',
  'tilde-spaced-strikethrough',
  'tilde-tight-subscript-vs-strike',
];

const List<String> _extensionFixtures = <String>[
  'alerts',
  'definition_lists',
  'footnotes',
  'formatting',
  'frontmatter',
  'heading_slugs',
  'html_blocks',
  'math',
];

/// The options every corpus fixture runs under, one case each.
const List<MarkdownOptions> _corpusOptions = <MarkdownOptions>[
  MarkdownOptions(),
  MarkdownOptions(resolveHtml: true),
];

/// Every case: a label, its source and the options it runs under. A corpus
/// fixture runs under [_corpusOptions]; a showcase document runs under
/// [showcaseOptions] and under the same options with `resolveHtml` off, since
/// the corpus options read none of the showcase's extensions.
List<(String, String, MarkdownOptions)> _fixtures() {
  final List<(String, String)> corpus = <(String, String)>[
    for (final String name in _githubFixtures)
      (name, File('../../corpus/github/inputs/$name.md').readAsStringSync()),
    for (final String name in _extensionFixtures)
      (
        'extensions/$name',
        File('../../corpus/extensions/$name.md').readAsStringSync(),
      ),
    (
      'security/deep_nesting',
      File('../../corpus/security/deep_nesting.md').readAsStringSync(),
    ),
  ];
  return <(String, String, MarkdownOptions)>[
    for (final (String label, String source) in corpus)
      for (final MarkdownOptions options in _corpusOptions)
        (label, source, options),
    for (final (:String path, :MarkdownDocument document)
        in showcaseDocuments())
      for (final MarkdownOptions options in <MarkdownOptions>[
        showcaseOptions,
        showcaseOptions.copyWith(resolveHtml: false),
      ])
        (path, document.source, options),
  ];
}

/// The blocks directly inside [node], fragment children only under
/// [resolveHtml].
List<MarkdownBlockNode> _children(
  MarkdownBlockNode node, {
  required bool resolveHtml,
}) => switch (node) {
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

/// The ids of every block below [node], in pre-order.
List<String> _nestedIds(MarkdownBlockNode node, {required bool resolveHtml}) {
  final List<String> out = <String>[];
  void visit(MarkdownBlockNode n) {
    for (final MarkdownBlockNode child in _children(
      n,
      resolveHtml: resolveHtml,
    )) {
      out.add(child.blockId);
      visit(child);
    }
  }

  visit(node);
  return out;
}

/// Every block of [doc], top-level and nested, by id; the first one wins
/// when an id repeats.
Map<String, MarkdownBlockNode> _byId(
  MarkdownDocument doc, {
  required bool resolveHtml,
}) {
  final Map<String, MarkdownBlockNode> out = <String, MarkdownBlockNode>{};
  void visit(MarkdownBlockNode node) {
    out.putIfAbsent(node.blockId, () => node);
    for (final MarkdownBlockNode child in _children(
      node,
      resolveHtml: resolveHtml,
    )) {
      visit(child);
    }
  }

  doc.blocks.forEach(visit);
  return out;
}

/// Fails when a block of [next] shares its id and its content identity
/// with a block of [previous] but not its nested ids.
void _expectInvariant(
  MarkdownDocument previous,
  MarkdownDocument next, {
  required bool resolveHtml,
  required String step,
}) {
  final Map<String, MarkdownBlockNode> before = _byId(
    previous,
    resolveHtml: resolveHtml,
  );
  _byId(next, resolveHtml: resolveHtml).forEach((
    String id,
    MarkdownBlockNode node,
  ) {
    final MarkdownBlockNode? old = before[id];
    if (old == null || !identical(old.contentIdentity, node.contentIdentity)) {
      return;
    }
    expect(
      _nestedIds(node, resolveHtml: resolveHtml),
      _nestedIds(old, resolveHtml: resolveHtml),
      reason: '$step: block $id',
    );
  });
}

/// The fixed edit script: each entry maps a source to the next one, or to
/// itself when the source has nothing it applies to.
final List<(String, String Function(String))> _script =
    <(String, String Function(String))>[
      ('insert a line at the top', (String s) => 'Inserted line.\n\n$s'),
      (
        'delete a line inside a nested block',
        (String s) => _editFirstLine(
          s,
          (String l) => l.startsWith('>') || RegExp(r'^\s+\S').hasMatch(l),
          (String l) => null,
        ),
      ),
      ('duplicate a nested block', _duplicateFirstQuote),
      ('paste a block from elsewhere', _pasteLastBlockAfterFirst),
      (
        'edit inside a list item',
        (String s) => _editFirstLine(
          s,
          (String l) => RegExp(r'^\s*([-*+]|\d+[.)]) \S').hasMatch(l),
          (String l) => '$l edited',
        ),
      ),
      (
        'edit inside a details body',
        (String s) {
          final List<String> lines = s.split('\n');
          final int open = lines.indexWhere(
            (String l) => l.trimLeft().startsWith('<details'),
          );
          if (open < 0) {
            return s;
          }
          for (int i = open + 1; i < lines.length; i++) {
            final String t = lines[i].trimLeft();
            if (t.startsWith('</details')) {
              break;
            }
            if (t.isNotEmpty && !t.startsWith('<')) {
              lines[i] = '${lines[i]} edited';
              return lines.join('\n');
            }
          }
          return s;
        },
      ),
      (
        'edit inside an HTML block',
        (String s) => _editFirstLine(
          s,
          (String l) => l.startsWith('<') && !l.startsWith('<details'),
          (String l) => '$l edited',
        ),
      ),
    ];

/// Replaces the first line [match] takes with [edit]'s result, or removes
/// it when [edit] returns `null`.
String _editFirstLine(
  String source,
  bool Function(String line) match,
  String? Function(String line) edit,
) {
  final List<String> lines = source.split('\n');
  final int i = lines.indexWhere(match);
  if (i < 0) {
    return source;
  }
  final String? replaced = edit(lines[i]);
  if (replaced == null) {
    lines.removeAt(i);
  } else {
    lines[i] = replaced;
  }
  return lines.join('\n');
}

/// Copies the first run of quoted lines right after itself, so the copy's
/// blocks collide with the original's.
String _duplicateFirstQuote(String source) {
  final List<String> lines = source.split('\n');
  final int start = lines.indexWhere((String l) => l.startsWith('>'));
  if (start < 0) {
    return source;
  }
  int end = start;
  while (end < lines.length && lines[end].startsWith('>')) {
    end++;
  }
  final List<String> run = lines.sublist(start, end);
  lines.insertAll(end, <String>['', ...run]);
  return lines.join('\n');
}

/// Copies the last paragraph-sized run of lines after the first one.
String _pasteLastBlockAfterFirst(String source) {
  final List<String> runs = source.trimRight().split(RegExp(r'\n\s*\n'));
  if (runs.length < 2) {
    return source;
  }
  return <String>[runs.first, runs.last, ...runs.skip(1)].join('\n\n');
}

void main() {
  for (final (String label, String source, MarkdownOptions options)
      in _fixtures()) {
    final bool resolveHtml = options.resolveHtml;
    test('$label, resolveHtml $resolveHtml', () {
      const MarkdownEngine engine = MarkdownEngine();
      const IncrementalMarkdownParser incremental = IncrementalMarkdownParser();
      MarkdownDocument edited = engine.parse(source, options: options);
      MarkdownDocument reconciled = edited;
      String current = source;
      for (final (String step, String Function(String) apply) in _script) {
        final String next = apply(current);
        if (next == current) {
          continue;
        }
        final MarkdownDocument editedNext = incremental
            .parseIncremental(next, previousDocument: edited, options: options)
            .document;
        _expectInvariant(
          edited,
          editedNext,
          resolveHtml: resolveHtml,
          step: 'incremental $step',
        );
        final MarkdownDocument reconciledNext = reconcileBlockIds(
          reconciled,
          engine.parse(next, options: options),
        );
        _expectInvariant(
          reconciled,
          reconciledNext,
          resolveHtml: resolveHtml,
          step: 'reconciled $step',
        );
        edited = editedNext;
        reconciled = reconciledNext;
        current = next;
      }
      // Mutation that fails this test: `rebindMatchedBlock`'s `ListNode`
      // branch keeping the previous list's content identity while taking
      // the next list's items with their fresh ids. The same change to its
      // `FigureBlockNode` branch (the previous figure's content identity, the
      // next figure's children with their fresh ids) fails the showcase
      // cases alone, since only the showcase holds figures the script's edits
      // rebind. Keeping the previous content identity while taking the
      // rebound children passes: no edit in the script changes a figure's
      // children.
    });
  }
}
