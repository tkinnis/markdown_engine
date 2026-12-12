// `MarkdownOptions.github()` and `MarkdownOptions.githubComment()`.
//
// Each test names the mutation that fails it.
import 'dart:io';

import 'package:markdown_engine/markdown_engine.dart';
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
  sanitizeHtml: true,
  sanitizeUrls: true,
  collapseNestedStrong: false,
  budgets: MarkdownBudgets(),
  urlPolicy: MarkdownUrlPolicy.strict(),
  headingSlugStyle: MarkdownSlugStyle.github,
  footnoteLabelMatching: MarkdownFootnoteLabelMatching.normalized,
  mathSyntax: MarkdownMathSyntax.github,
  alertPlacement: MarkdownAlertPlacement.topLevel,
  subscriptRule: MarkdownSubscriptRule.any,
  emojiSet: MarkdownEmojiSet.gemoji,
  softBreakAsHardBreak: false,
);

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
