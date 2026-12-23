// `MarkdownOptions.github()` and `MarkdownOptions.githubComment()`.
//
// Each test names the mutation that fails it.
import 'dart:io';

import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/incremental.dart' show fellBackToFullParse;
import 'package:test/test.dart';

import '../../../tool/src/github_corpus.dart';
import '../../../tool/src/github_html_normalizer.dart';
import 'support/repo_root.dart';

const MarkdownEngine _engine = MarkdownEngine();

/// Every `MarkdownOptions` constructor parameter, named, for `github()`.
const MarkdownOptions _expectedGithub = MarkdownOptions(
  gfmTables: true,
  gfmStrikethrough: true,
  gfmTaskLists: true,
  gfmAutolinks: true,
  gfmTagFilter: true,
  footnotes: true,
  alerts: true,
  frontmatter: true,
  definitionLists: false,
  math: true,
  headingSlugs: true,
  highlight: false,
  subscript: false,
  superscript: false,
  emoji: true,
  smartPunctuation: false,
  explicitHeadingIds: false,
  detailsBlocks: true,
  figureBlocks: true,
  alignedBlocks: true,
  kbd: true,
  abbreviations: false,
  inlineBreaks: true,
  resolveHtml: true,
  htmlTagSet: MarkdownHtmlTagSet.github,
  githubSurface: MarkdownGithubSurface.fileView,
  listNesting: MarkdownListNesting.github,
  sanitizeHtml: true,
  sanitizeUrls: true,
  collapseNestedStrong: false,
  budgets: MarkdownBudgets(),
  urlPolicy: MarkdownUrlPolicy.strict(),
  headingSlugStyle: MarkdownSlugStyle.github,
  footnoteLabelMatching: MarkdownFootnoteLabelMatching.normalized,
  mathSyntax: MarkdownMathSyntax.github,
  alertPlacement: MarkdownAlertPlacement.topLevel,
  scriptRule: MarkdownScriptRule.tight,
  emojiSet: MarkdownEmojiSet.gemoji,
  emojiRule: MarkdownEmojiRule.github,
  softBreakAsHardBreak: false,
);

/// The fields the `==` of [className] compares, in the order it compares
/// them, read from that operator's source in [libraryPath] under this
/// package's root.
List<String> _equalityFields(String libraryPath, String className) {
  final String source = File(packagePath(libraryPath)).readAsStringSync();
  final int classStart = source.indexOf('final class $className ');
  final int start = classStart < 0
      ? -1
      : source.indexOf('bool operator ==(Object other)', classStart);
  if (start < 0) {
    throw StateError('no == for $className in $libraryPath');
  }
  final String body = source.substring(start, source.indexOf(';', start));
  return <String>[
    for (final RegExpMatch m in RegExp(r'other\.(\w+)').allMatches(body))
      m.group(1)!,
  ];
}

/// The field labels [printed] names at its top level, in order, for a
/// `toString` of the form `ClassName(a: 1, b: Nested(c: 2), d: {x, y})`.
List<String> _printedFields(String printed, String className) {
  expect(printed, startsWith('$className('));
  expect(printed, endsWith(')'));
  final String body = printed.substring(
    className.length + 1,
    printed.length - 1,
  );
  final List<String> labels = <String>[];
  int depth = 0;
  int start = 0;
  for (int i = 0; i <= body.length; i++) {
    if (i == body.length || (depth == 0 && body.startsWith(', ', i))) {
      final String part = body.substring(start, i);
      labels.add(part.substring(0, part.indexOf(': ')));
      start = i + 2;
      continue;
    }
    switch (body[i]) {
      case '(' || '{' || '[':
        depth++;
      case ')' || '}' || ']':
        depth--;
    }
  }
  return labels;
}

/// The value after [current] in [values], wrapping round.
T _next<T extends Enum>(List<T> values, T current) =>
    values[(current.index + 1) % values.length];

/// For every field `MarkdownOptions.==` compares, keyed by name, the options
/// with that one field changed through `copyWith`.
final Map<String, MarkdownOptions Function(MarkdownOptions)>
_oneFieldChanged = <String, MarkdownOptions Function(MarkdownOptions)>{
  'gfmTables': (MarkdownOptions o) => o.copyWith(gfmTables: !o.gfmTables),
  'gfmStrikethrough': (MarkdownOptions o) =>
      o.copyWith(gfmStrikethrough: !o.gfmStrikethrough),
  'gfmTaskLists': (MarkdownOptions o) =>
      o.copyWith(gfmTaskLists: !o.gfmTaskLists),
  'gfmAutolinks': (MarkdownOptions o) =>
      o.copyWith(gfmAutolinks: !o.gfmAutolinks),
  'gfmTagFilter': (MarkdownOptions o) =>
      o.copyWith(gfmTagFilter: !o.gfmTagFilter),
  'footnotes': (MarkdownOptions o) => o.copyWith(footnotes: !o.footnotes),
  'alerts': (MarkdownOptions o) => o.copyWith(alerts: !o.alerts),
  'frontmatter': (MarkdownOptions o) => o.copyWith(frontmatter: !o.frontmatter),
  'definitionLists': (MarkdownOptions o) =>
      o.copyWith(definitionLists: !o.definitionLists),
  'math': (MarkdownOptions o) => o.copyWith(math: !o.math),
  'headingSlugs': (MarkdownOptions o) =>
      o.copyWith(headingSlugs: !o.headingSlugs),
  'highlight': (MarkdownOptions o) => o.copyWith(highlight: !o.highlight),
  'subscript': (MarkdownOptions o) => o.copyWith(subscript: !o.subscript),
  'superscript': (MarkdownOptions o) => o.copyWith(superscript: !o.superscript),
  'emoji': (MarkdownOptions o) => o.copyWith(emoji: !o.emoji),
  'smartPunctuation': (MarkdownOptions o) =>
      o.copyWith(smartPunctuation: !o.smartPunctuation),
  'explicitHeadingIds': (MarkdownOptions o) =>
      o.copyWith(explicitHeadingIds: !o.explicitHeadingIds),
  'detailsBlocks': (MarkdownOptions o) =>
      o.copyWith(detailsBlocks: !o.detailsBlocks),
  'figureBlocks': (MarkdownOptions o) =>
      o.copyWith(figureBlocks: !o.figureBlocks),
  'alignedBlocks': (MarkdownOptions o) =>
      o.copyWith(alignedBlocks: !o.alignedBlocks),
  'kbd': (MarkdownOptions o) => o.copyWith(kbd: !o.kbd),
  'abbreviations': (MarkdownOptions o) =>
      o.copyWith(abbreviations: !o.abbreviations),
  'inlineBreaks': (MarkdownOptions o) =>
      o.copyWith(inlineBreaks: !o.inlineBreaks),
  'resolveHtml': (MarkdownOptions o) => o.copyWith(resolveHtml: !o.resolveHtml),
  'htmlTagSet': (MarkdownOptions o) =>
      o.copyWith(htmlTagSet: _next(MarkdownHtmlTagSet.values, o.htmlTagSet)),
  'githubSurface': (MarkdownOptions o) => o.copyWith(
    githubSurface: _next(MarkdownGithubSurface.values, o.githubSurface),
  ),
  'listNesting': (MarkdownOptions o) =>
      o.copyWith(listNesting: _next(MarkdownListNesting.values, o.listNesting)),
  'sanitizeHtml': (MarkdownOptions o) =>
      o.copyWith(sanitizeHtml: !o.sanitizeHtml),
  'sanitizeUrls': (MarkdownOptions o) =>
      o.copyWith(sanitizeUrls: !o.sanitizeUrls),
  'collapseNestedStrong': (MarkdownOptions o) =>
      o.copyWith(collapseNestedStrong: !o.collapseNestedStrong),
  'maxInputLength': (MarkdownOptions o) =>
      o.copyWith(maxInputLength: o.maxInputLength - 1),
  'maxNestingDepth': (MarkdownOptions o) =>
      o.copyWith(maxNestingDepth: o.maxNestingDepth - 1),
  'budgets': (MarkdownOptions o) =>
      o.copyWith(budgets: MarkdownBudgets(maxBlocks: o.budgets.maxBlocks - 1)),
  'urlPolicy': (MarkdownOptions o) => o.copyWith(
    urlPolicy: const MarkdownUrlPolicy(allowedHosts: <String>{'links.example'}),
  ),
  'imageUrlPolicy': (MarkdownOptions o) => o.copyWith(
    imageUrlPolicy: const MarkdownUrlPolicy(
      allowedHosts: <String>{'images.example'},
    ),
  ),
  'headingSlugStyle': (MarkdownOptions o) => o.copyWith(
    headingSlugStyle: _next(MarkdownSlugStyle.values, o.headingSlugStyle),
  ),
  'footnoteLabelMatching': (MarkdownOptions o) => o.copyWith(
    footnoteLabelMatching: _next(
      MarkdownFootnoteLabelMatching.values,
      o.footnoteLabelMatching,
    ),
  ),
  'mathSyntax': (MarkdownOptions o) =>
      o.copyWith(mathSyntax: _next(MarkdownMathSyntax.values, o.mathSyntax)),
  'alertPlacement': (MarkdownOptions o) => o.copyWith(
    alertPlacement: _next(MarkdownAlertPlacement.values, o.alertPlacement),
  ),
  'scriptRule': (MarkdownOptions o) =>
      o.copyWith(scriptRule: _next(MarkdownScriptRule.values, o.scriptRule)),
  'softBreakAsHardBreak': (MarkdownOptions o) =>
      o.copyWith(softBreakAsHardBreak: !o.softBreakAsHardBreak),
  'emojiSet': (MarkdownOptions o) =>
      o.copyWith(emojiSet: _next(MarkdownEmojiSet.values, o.emojiSet)),
  'emojiRule': (MarkdownOptions o) =>
      o.copyWith(emojiRule: _next(MarkdownEmojiRule.values, o.emojiRule)),
};

/// For every field `MarkdownUrlPolicy.==` compares, keyed by name, a policy
/// that differs from `const MarkdownUrlPolicy()` in that field alone.
const Map<String, MarkdownUrlPolicy> _policyFieldChanged =
    <String, MarkdownUrlPolicy>{
      'blockedSchemes': MarkdownUrlPolicy(blockedSchemes: <String>{'ftp'}),
      'allowedSchemes': MarkdownUrlPolicy(allowedSchemes: <String>{'https'}),
      'allowedHosts': MarkdownUrlPolicy(allowedHosts: <String>{'a.example'}),
      'allowRelative': MarkdownUrlPolicy(allowRelative: false),
      'allowFragments': MarkdownUrlPolicy(allowFragments: false),
      'allowSafeImageDataUrls': MarkdownUrlPolicy(allowSafeImageDataUrls: true),
      'allowProtocolRelative': MarkdownUrlPolicy(allowProtocolRelative: true),
      'allowUserInfo': MarkdownUrlPolicy(allowUserInfo: true),
      'allowDriveLetterPaths': MarkdownUrlPolicy(allowDriveLetterPaths: true),
    };

void main() {
  group('preset field tables', () {
    // Mutation: flip `definitionLists` (or `subscript`) to true in github(),
    // or have github() initialise `htmlTagSet` to engine.
    test('github() holds every field value', () {
      expect(const MarkdownOptions.github(), _expectedGithub);
    });

    // Mutation: leave `frontmatter: false` out of the comment preset, or
    // have it initialise `githubSurface` to fileView.
    test('githubComment() is github() with four fields changed', () {
      expect(
        const MarkdownOptions.githubComment(),
        _expectedGithub.copyWith(
          softBreakAsHardBreak: true,
          headingSlugs: false,
          frontmatter: false,
          githubSurface: MarkdownGithubSurface.comment,
        ),
      );
      expect(
        const MarkdownOptions.githubComment().headingSlugStyle,
        MarkdownSlugStyle.github,
      );
    });

    // Mutation: ignore a parameter in the initializer list.
    test('budgets and URL policies pass through', () {
      const MarkdownBudgets budgets = MarkdownBudgets(maxBlocks: 7);
      const MarkdownUrlPolicy policy = MarkdownUrlPolicy(
        allowedSchemes: <String>{'https'},
      );
      for (final MarkdownOptions o in <MarkdownOptions>[
        const MarkdownOptions.github(
          budgets: budgets,
          urlPolicy: policy,
          imageUrlPolicy: MarkdownUrlPolicy.strict(),
        ),
        const MarkdownOptions.githubComment(
          budgets: budgets,
          urlPolicy: policy,
          imageUrlPolicy: MarkdownUrlPolicy.strict(),
        ),
      ]) {
        expect(o.effectiveBudgets.maxBlocks, 7);
        expect(o.urlPolicy, policy);
        expect(o.effectiveImageUrlPolicy, MarkdownUrlPolicy.strict());
      }
      expect(
        const MarkdownOptions.github().urlPolicy,
        const MarkdownUrlPolicy.strict(),
      );
      expect(const MarkdownOptions.github().imageUrlPolicy, isNull);
    });

    // Mutation: make either constructor non-const.
    test('both constructors are usable in a const context', () {
      const List<MarkdownOptions> presets = <MarkdownOptions>[
        MarkdownOptions.github(),
        MarkdownOptions.githubComment(),
      ];
      expect(presets, hasLength(2));
    });
  });

  group('equality, hashing, copyWith and toString hold every field', () {
    final List<String> fields = _equalityFields(
      'lib/src/options.dart',
      'MarkdownOptions',
    );

    // Mutation: drop any field from `MarkdownOptions.==` (`scriptRule`
    // included), or add one there without a variant here.
    test('one variant per field that == compares', () {
      expect(fields.toSet(), hasLength(fields.length));
      expect(_oneFieldChanged.keys.toSet(), fields.toSet());
    });

    // Mutation: drop `scriptRule` (or `emojiSet`) from
    // `MarkdownOptions.toString`, or print a field out of `==`'s order.
    test('toString names every field == compares, in its order', () {
      for (final MarkdownOptions base in <MarkdownOptions>[
        const MarkdownOptions(),
        const MarkdownOptions.github(),
      ]) {
        expect(_printedFields(base.toString(), 'MarkdownOptions'), fields);
      }
    });

    // Mutation: drop `scriptRule` from `==`, `hashCode`, `toString` or
    // `copyWith` (or any other field from any of the four).
    for (final MapEntry<String, MarkdownOptions Function(MarkdownOptions)> entry
        in _oneFieldChanged.entries) {
      test('changing ${entry.key} is seen by ==, hashCode and toString, '
          'and copyWith() keeps it', () {
        for (final MarkdownOptions base in <MarkdownOptions>[
          const MarkdownOptions(),
          const MarkdownOptions.github(),
        ]) {
          final MarkdownOptions changed = entry.value(base);
          expect(changed, isNot(base));
          expect(changed.hashCode, isNot(base.hashCode));
          expect(changed.toString(), isNot(base.toString()));
          expect(changed.copyWith(), changed);
          expect(changed.copyWith().hashCode, changed.hashCode);
          expect(changed.copyWith().toString(), changed.toString());
          expect(base.copyWith(), base);
        }
      });
    }

    // Mutation: drop `scriptRule` from `MarkdownOptions.==`, so the
    // incremental parser keeps the document parsed under the other rule.
    test('a scriptRule change routes parseIncremental to a full reparse', () {
      const String source = 'Chemical H~a phrase~O.\n';
      const MarkdownOptions any = MarkdownOptions(
        scriptRule: MarkdownScriptRule.any,
      );
      final MarkdownOptions tight = any.copyWith(
        scriptRule: MarkdownScriptRule.tight,
      );
      final MarkdownDocument previous = _engine.parse(source, options: any);
      expect(previous.toHtml(), contains('<sub>a phrase</sub>'));
      const IncrementalMarkdownParser parser = IncrementalMarkdownParser();
      expect(
        parser.plan(previous, source, options: tight),
        MarkdownReparsePlan.full,
      );
      final IncrementalParseResult result = parser.parseIncremental(
        source,
        previousDocument: previous,
        options: tight,
      );
      expect(fellBackToFullParse(result), isTrue);
      expect(result.document.options, tight);
      expect(result.document.toHtml(), contains('<del>a phrase</del>'));
      expect(
        result.document.toHtml(),
        _engine.parse(source, options: tight).toHtml(),
      );
    });

    // Mutation: drop `emojiRule` from `MarkdownOptions.==` or from
    // `_sameHtmlResolutionConfig`, so the incremental parser keeps a block
    // resolved under the other emoji rule.
    test('an emojiRule change routes parseIncremental to a full reparse', () {
      const String source = 'ratio 1:100:2\n\n<div>1:100:2</div>\n';
      const MarkdownOptions any = MarkdownOptions(
        resolveHtml: true,
        emojiRule: MarkdownEmojiRule.any,
      );
      final MarkdownOptions github = any.copyWith(
        emojiRule: MarkdownEmojiRule.github,
      );
      final MarkdownDocument previous = _engine.parse(source, options: any);
      expect(
        previous.toHtml(),
        '<p>ratio 1\u{1F4AF}2</p>\n<div>1\u{1F4AF}2</div>\n',
      );
      const IncrementalMarkdownParser parser = IncrementalMarkdownParser();
      expect(
        parser.plan(previous, source, options: github),
        MarkdownReparsePlan.full,
      );
      final IncrementalParseResult result = parser.parseIncremental(
        source,
        previousDocument: previous,
        options: github,
      );
      expect(fellBackToFullParse(result), isTrue);
      expect(result.document.options, github);
      expect(
        result.document.toHtml(),
        '<p>ratio 1:100:2</p>\n<div>1:100:2</div>\n',
      );
      expect(
        result.document.toPlainText(style: MarkdownTextStyle.rendered),
        'ratio 1:100:2\n\n1:100:2',
      );
    });

    final List<String> policyFields = _equalityFields(
      'lib/src/security.dart',
      'MarkdownUrlPolicy',
    );

    // Mutation: drop any field from `MarkdownUrlPolicy.toString`, or from
    // its `==`.
    test('MarkdownUrlPolicy.toString names every field == compares', () {
      expect(_policyFieldChanged.keys.toSet(), policyFields.toSet());
      const MarkdownUrlPolicy base = MarkdownUrlPolicy();
      expect(
        _printedFields(base.toString(), 'MarkdownUrlPolicy'),
        policyFields,
      );
      for (final MapEntry<String, MarkdownUrlPolicy> entry
          in _policyFieldChanged.entries) {
        expect(entry.value, isNot(base), reason: entry.key);
        expect(
          entry.value.toString(),
          isNot(base.toString()),
          reason: entry.key,
        );
      }
    });
  });

  group('fixtures owned by the card', () {
    final String root = repoRoot;
    final GithubCorpusManifest manifest = loadGithubCorpusManifest(
      '$root/corpus/github/manifest.json',
    );
    final Set<String> extra = <String>{
      'emoji-gemoji-sparkles',
      'emoji-image-only-octocat',
      'comment-extensions-alerts-math-details-kbd',
    };
    final List<GithubCorpusFixture> owned = manifest.fixtures
        .where(
          (GithubCorpusFixture f) =>
              f.targetCard == 'engine-github-preset-emoji' ||
              extra.contains(f.id),
        )
        .toList();

    test('the card owns eleven fixtures', () {
      expect(
        manifest.fixtures
            .where(
              (GithubCorpusFixture f) =>
                  f.targetCard == 'engine-github-preset-emoji',
            )
            .length,
        11,
      );
    });

    // Mutation: build github() from .gfm() (highlight and smart punctuation
    // return) or switch the emoji set to compact.
    for (final GithubCorpusFixture f in owned) {
      test('${f.id} renders as GitHub does', () {
        final MarkdownOptions options = f.mode == 'gfm'
            ? const MarkdownOptions.githubComment()
            : const MarkdownOptions.github();
        final String actual = normalizeGithubHtmlForComparison(
          _engine.renderToHtml(
            File('$root/${f.inputPath}').readAsStringSync(),
            options: options,
          ),
          mode: f.mode,
        );
        final String expected = f.expectedEngineHtml != null
            ? f.expectedEngineHtml!
            : File('$root/${f.expectedPath}').readAsStringSync();
        expect(
          actual,
          normalizeGithubHtmlForComparison(expected, mode: f.mode),
        );
      });
    }
  });
}
