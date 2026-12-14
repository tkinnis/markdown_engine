// Which fenced code blocks GitHub highlights: githubHighlightsFence over
// single fences, and over every fence of the `fence-languages` corpus
// fixture paired with the fence GitHub's file view recorded for it.
//
// Each test names the mutation that fails it.

import 'dart:io';

import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/github_languages.dart';
import 'package:test/test.dart';

import '../../../tool/src/github_corpus.dart';
import '../../../tool/src/github_corpus_eval.dart';
import 'support/repo_root.dart';
import 'support/showcase.dart';

/// The code and math blocks of [document], in document order.
List<MarkdownBlockNode> _codeAndMathBlocks(MarkdownDocument document) {
  final List<MarkdownBlockNode> found = <MarkdownBlockNode>[];
  visitShowcaseNodes(document, (List<Object> ancestors, Object node) {
    if (node is CodeBlockNode || node is MathBlockNode) {
      found.add(node as MarkdownBlockNode);
    }
  });
  return found;
}

/// The one code block [source] parses to under [options].
CodeBlockNode _onlyCodeBlock(
  String source, {
  MarkdownOptions options = const MarkdownOptions(),
}) {
  final MarkdownDocument document = const MarkdownEngine().parse(
    source,
    options: options,
  );
  final List<MarkdownBlockNode> blocks = _codeAndMathBlocks(document);
  expect(blocks, hasLength(1), reason: source);
  expect(blocks.single, isA<CodeBlockNode>(), reason: source);
  return blocks.single as CodeBlockNode;
}

/// A backtick fence whose info string is [info].
String _fence(String info) => '```$info\na = 1\n```\n';

/// How GitHub's file view draws one fence.
enum _RecordedFence {
  /// `<div class="highlight …">`: a highlighted fence.
  highlighted,

  /// `<div class="snippet-clipboard-content …">` holding a `<pre>`: a plain
  /// fence, with `lang` when the fence names a language.
  plain,

  /// `<math-renderer class="js-display-math" …>`: display math.
  displayMath,

  /// `<section class="js-render-needs-enrichment …">`: a diagram
  /// placeholder holding the fence's source in a hidden `<pre lang>`.
  enrichment,
}

/// The opening markup of each recorded fence kind.
const Map<_RecordedFence, String> _recordedFenceMarkers =
    <_RecordedFence, String>{
      _RecordedFence.highlighted: '<div class="highlight ',
      _RecordedFence.plain: '<div class="snippet-clipboard-content ',
      _RecordedFence.displayMath: '<math-renderer class="js-display-math"',
      _RecordedFence.enrichment: '<section class="js-render-needs-enrichment ',
    };

/// The fences of a recorded file-view page, in document order, read by
/// plain string scanning: at each step the earliest of the four opening
/// markups is the next fence. A plain fence's `lang` is read from the
/// `<pre>` that follows its wrapper.
List<({_RecordedFence kind, String? lang})> _recordedFences(String html) {
  final List<({_RecordedFence kind, String? lang})> fences =
      <({_RecordedFence kind, String? lang})>[];
  int at = 0;
  while (true) {
    _RecordedFence? nextKind;
    int nextAt = -1;
    for (final MapEntry<_RecordedFence, String> marker
        in _recordedFenceMarkers.entries) {
      final int found = html.indexOf(marker.value, at);
      if (found >= 0 && (nextAt < 0 || found < nextAt)) {
        nextAt = found;
        nextKind = marker.key;
      }
    }
    if (nextKind == null) {
      return fences;
    }
    String? lang;
    if (nextKind == _RecordedFence.plain) {
      final int pre = html.indexOf('<pre', nextAt);
      final int preEnd = html.indexOf('>', pre);
      final String preTag = html.substring(pre, preEnd);
      const String langAttribute = ' lang="';
      final int langAt = preTag.indexOf(langAttribute);
      if (langAt >= 0) {
        final int valueAt = langAt + langAttribute.length;
        lang = preTag.substring(valueAt, preTag.indexOf('"', valueAt));
      }
    }
    fences.add((kind: nextKind, lang: lang));
    at = nextAt + _recordedFenceMarkers[nextKind]!.length;
  }
}

void main() {
  group('githubHighlightsFence by fence language', () {
    // Mutations: case-sensitive lookup (Dart, DART and C# red); no comma
    // rule (ruby,linenos red); drop the extension set (txt red); drop the
    // tm_scope filter in the generator (text red, below).
    const List<String> highlighted = <String>[
      'dart',
      'Dart',
      'DART',
      'py',
      'python3',
      'rb',
      'ruby,linenos',
      'c++',
      'C#',
      'objective-c',
      'diff',
      'txt',
      'mermaid',
      'geojson',
      'topojson',
      'stl',
    ];
    for (final String info in highlighted) {
      test('```$info is highlighted', () {
        final CodeBlockNode node = _onlyCodeBlock(_fence(info));
        expect(node.isFenced, isTrue);
        expect(githubHighlightsFence(node), isTrue);
      });
    }

    // Mutation: drop the tm_scope filter in the generator (text, a language
    // with no grammar, becomes highlighted).
    const List<String> plain = <String>[
      'text',
      'plaintext',
      'shell-session',
      'foo',
    ];
    for (final String info in plain) {
      test('```$info is plain', () {
        final CodeBlockNode node = _onlyCodeBlock(_fence(info));
        expect(node.isFenced, isTrue);
        expect(githubHighlightsFence(node), isFalse);
      });
    }

    // Mutation: let an extension decide before an alias of a language with
    // no grammar. `pod` names Pod, whose tm_scope is none, and is an
    // extension a language with a grammar also claims.
    test('```pod is plain: the alias of a language with no grammar decides '
        'before an extension a highlighted language claims', () {
      final CodeBlockNode node = _onlyCodeBlock(_fence('pod'));
      expect(githubHighlightsFence(node), isFalse);
    });

    // Mutation: answer the fenced state for a block with no language
    // (highlights it).
    test('a fence with no language is plain', () {
      final CodeBlockNode node = _onlyCodeBlock('```\na = 1\n```\n');
      expect(node.isFenced, isTrue);
      expect(node.language, isNull);
      expect(githubHighlightsFence(node), isFalse);
    });

    // Mutation: answer the fenced state for a block with no language
    // (highlights it).
    test('an indented code block is plain', () {
      final CodeBlockNode node = _onlyCodeBlock('    a = 1\n');
      expect(node.isFenced, isFalse);
      expect(githubHighlightsFence(node), isFalse);
    });

    // A raw HTML `<pre>` is plain in the file view whatever its class names
    // (the `html-pre-leading-newline` fixture records one naming dart):
    // under the GitHub presets the sanitizer drops the class, so the block
    // names no language, and where no sanitizer runs the class names one
    // and the block is still plain. Mutation: drop the isFenced check (the
    // block naming dart is highlighted).
    test('a raw HTML <pre> naming a highlighted language is plain', () {
      const String source =
          '<pre><code class="language-dart">a = 1</code></pre>\n';
      final CodeBlockNode github = _onlyCodeBlock(
        source,
        options: const MarkdownOptions.github(),
      );
      expect(github.isFenced, isFalse);
      expect(github.language, isNull);
      expect(githubHighlightsFence(github), isFalse);
      final CodeBlockNode unfiltered = _onlyCodeBlock(source);
      expect(unfiltered.isFenced, isFalse);
      expect(unfiltered.language, 'dart');
      expect(githubHighlightsFence(unfiltered), isFalse);
    });
  });

  group('the fence-languages fixture', () {
    // Mutation: invert the alias lookup (every highlighted name pairs with
    // a recorded highlighted fence and reads false).
    test('each fence pairs with the fence GitHub\'s file view recorded: '
        'highlighted exactly when githubHighlightsFence holds, and display '
        'math as a MathBlockNode', () {
      final GithubCorpusFixture fixture =
          loadGithubCorpusManifest(
            repoPath('corpus/github/manifest.json'),
          ).fixtures.singleWhere(
            (GithubCorpusFixture f) => f.id == 'fence-languages',
          );
      expect(fixture.mode, 'file');
      final String input = File(repoPath(fixture.inputPath)).readAsStringSync();
      final String recorded = File(
        repoPath(fixture.expectedPath),
      ).readAsStringSync();

      final MarkdownDocument document = const MarkdownEngine().parse(
        input,
        options: defaultOptionsForGithubFixture(fixture),
      );
      final List<MarkdownBlockNode> blocks = _codeAndMathBlocks(document);
      final List<({_RecordedFence kind, String? lang})> fences =
          _recordedFences(recorded);

      // The recording holds 14 highlighted fences, 6 plain ones (4 with a
      // lang, plus the fence with no language and the indented block), one
      // display math block and 4 diagram placeholders.
      final Map<_RecordedFence, int> counts = <_RecordedFence, int>{
        for (final _RecordedFence kind in _RecordedFence.values)
          kind: fences
              .where(
                (({_RecordedFence kind, String? lang}) f) => f.kind == kind,
              )
              .length,
      };
      expect(counts, <_RecordedFence, int>{
        _RecordedFence.highlighted: 14,
        _RecordedFence.plain: 6,
        _RecordedFence.displayMath: 1,
        _RecordedFence.enrichment: 4,
      });
      expect(blocks, hasLength(fences.length));

      final List<String> mismatches = <String>[];
      for (int i = 0; i < fences.length; i++) {
        final ({_RecordedFence kind, String? lang}) fence = fences[i];
        final MarkdownBlockNode block = blocks[i];
        final String label = block is CodeBlockNode
            ? 'fence ${i + 1} (info "${block.info}", '
                  '${block.isFenced ? 'fenced' : 'indented'})'
            : 'fence ${i + 1} (${block.runtimeType})';
        switch (fence.kind) {
          case _RecordedFence.displayMath:
            if (block is! MathBlockNode) {
              mismatches.add('$label: recorded display math');
            }
          case _RecordedFence.highlighted:
          // GitHub's Markdown API, in both its `markdown` and `gfm` modes,
          // draws the fences the file view turns into diagram placeholders
          // (mermaid, geojson, topojson, stl) as highlighted source blocks,
          // so a placeholder pairs with a highlighted fence.
          case _RecordedFence.enrichment:
            if (block is! CodeBlockNode || !githubHighlightsFence(block)) {
              mismatches.add('$label: recorded ${fence.kind.name}');
            }
          case _RecordedFence.plain:
            if (block is! CodeBlockNode || githubHighlightsFence(block)) {
              mismatches.add(
                '$label: recorded plain (lang ${fence.lang ?? 'none'})',
              );
            } else if (fence.lang != block.language) {
              mismatches.add(
                '$label: recorded lang ${fence.lang ?? 'none'}, '
                'parsed language ${block.language ?? 'none'}',
              );
            }
        }
      }
      expect(
        mismatches,
        isEmpty,
        reason:
            '${mismatches.length} of ${fences.length} fences differ from the '
            'recording:\n${mismatches.join('\n')}',
      );
    });
  });
}
