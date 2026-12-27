import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/ast.dart'
    show
        HtmlInheritedContext,
        HtmlRunAttachment,
        HtmlWrapperEntry,
        HtmlWrapperKind,
        attachHtmlInheritedContext,
        attachHtmlRunAttachment,
        createAnonymousParagraphNode,
        createFrozenHtmlBlockNode,
        createHtmlTableCellNode,
        detailsDefaultSummaryLabel,
        rawDetailsHasSummaryElement;
import 'package:markdown_engine/src/ast.dart'
    as ast
    show footnoteSectionOf, htmlInheritedContextOf;
import 'package:markdown_engine/src/block_direction.dart' show HtmlDirection;
import 'package:markdown_engine/src/document.dart'
    show documentMarkdownLayer, documentRunIndex;
import 'package:markdown_engine/src/html_block_parser.dart'
    show HtmlElement, ResolvedHtmlFragment;
import 'package:markdown_engine/src/html_renderer.dart'
    show debugHtmlOutputChunkCount, debugResetHtmlOutputChunkCount;
import 'package:test/test.dart';

import '../../../tool/src/github_html_normalizer.dart';
import 'support/repo_root.dart';

const MarkdownEngine _engine = MarkdownEngine();
const IncrementalMarkdownParser _incremental = IncrementalMarkdownParser();

String _github(String name) => readRepoFile('corpus/github/inputs/$name.md');

List<String> _corpusSources() {
  final List<String> out = <String>[];
  for (final String dir in <String>[
    'corpus/extensions',
    'corpus/security',
    'corpus/github/inputs',
  ]) {
    final List<File> files =
        Directory('$repoRoot/$dir')
            .listSync()
            .whereType<File>()
            .where((File f) => f.path.endsWith('.md'))
            .toList()
          ..sort((File a, File b) => a.path.compareTo(b.path));
    for (final File f in files) {
      out.add(f.readAsStringSync());
    }
  }
  final List<dynamic> spec =
      jsonDecode(readRepoFile('corpus/spec/commonmark_0.31.2.json'))
          as List<dynamic>;
  for (final dynamic e in spec) {
    out.add((e as Map<String, dynamic>)['markdown'] as String);
  }
  return out;
}

MarkdownDocument _parse(String s, [MarkdownOptions? o]) =>
    _engine.parse(s, options: o ?? const MarkdownOptions());

const MarkdownOptions _resolve = MarkdownOptions(
  resolveHtml: true,
  headingSlugStyle: MarkdownSlugStyle.github,
  explicitHeadingIds: false,
  abbreviations: false,
  smartPunctuation: false,
);

void main() {
  group('defaults', () {
    test('every default shape renders the same bytes and never truncates', () {
      final List<MarkdownOptions> all = <MarkdownOptions>[
        const MarkdownOptions(),
        const MarkdownOptions.gfm(),
        _resolve,
      ];
      for (final String src in _corpusSources()) {
        for (final MarkdownOptions o in all) {
          final MarkdownDocument d = _parse(src, o);
          final String base = HtmlRenderer(options: o).render(d.blocks);
          final MarkdownHtmlResult r = HtmlRenderer(
            options: o,
          ).renderWithResult(d.blocks);
          expect(d.toHtml(), base);
          expect(d.toHtml(render: const MarkdownHtmlRenderOptions()), base);
          expect(d.toHtml(sanitizeHtml: o.sanitizeHtml), base);
          expect(r.html, base);
          expect(r.truncated, isFalse);
        }
      }
    });

    test('render keeps its single positional signature', () {
      final String Function(List<MarkdownBlockNode>) f =
          const HtmlRenderer().render;
      expect(f(const <MarkdownBlockNode>[]), '');
    });
  });

  group('truncated', () {
    test('a cut document reports it with the same html as render', () {
      final String src = List<String>.generate(
        40,
        (int i) => 'p$i',
      ).join('\n\n');
      const MarkdownOptions o = MarkdownOptions(
        budgets: MarkdownBudgets(maxOutputBytes: 120),
      );
      final MarkdownDocument d = _parse(src);
      final HtmlRenderer r = const HtmlRenderer(options: o);
      final MarkdownHtmlResult res = r.renderWithResult(d.blocks);
      expect(res.truncated, isTrue);
      expect(res.html, r.render(d.blocks));
      expect(
        const HtmlRenderer().renderWithResult(d.blocks).truncated,
        isFalse,
      );
    });

    test('an exact fit is not truncated', () {
      const MarkdownOptions o = MarkdownOptions(
        budgets: MarkdownBudgets(maxOutputBytes: 9),
      );
      final MarkdownDocument d = _parse('a');
      final MarkdownHtmlResult res = const HtmlRenderer(
        options: o,
      ).renderWithResult(d.blocks);
      expect(res.html, '<p>a</p>\n');
      expect(res.truncated, isFalse);
    });

    test('tables, nested list items and trailing empty blocks', () {
      const MarkdownOptions o = MarkdownOptions(
        budgets: MarkdownBudgets(maxOutputBytes: 60),
      );
      final String table =
          '| a | b |\n| - | - |\n${List<String>.filled(30, '| 1 | 2 |').join('\n')}\n';
      expect(
        const HtmlRenderer(
          options: o,
        ).renderWithResult(_parse(table).blocks).truncated,
        isTrue,
      );
      final String list =
          '- a\n  - ${List<String>.filled(30, 'x').join('\n  - ')}\n';
      expect(
        const HtmlRenderer(
          options: o,
        ).renderWithResult(_parse(list).blocks).truncated,
        isTrue,
      );
      // Documented: the flag means "stopped with nodes remaining", so a block
      // that would have rendered nothing still counts.
      const MarkdownOptions sanitizing = MarkdownOptions(
        sanitizeHtml: true,
        budgets: MarkdownBudgets(maxOutputBytes: 9),
      );
      final MarkdownHtmlResult res = const HtmlRenderer(
        options: sanitizing,
      ).renderWithResult(_parse('a\n\n<!-- c -->\n').blocks);
      expect(res.truncated, isTrue);
    });
  });

  group('output chunks', () {
    // A long document's HTML passes through the writer in chunks moved out of
    // its buffer at top-level block ends.
    // Mutation: skip the move (no chunk is counted), or check the output
    // budget against the buffer alone (the cut document runs past it).
    final String src = List<String>.generate(
      3000,
      (int i) => 'Paragraph $i holds *some* text & a `span`.',
    ).join('\n\n');

    test('join to the HTML each block writes alone', () {
      final MarkdownDocument d = _parse(src);
      debugResetHtmlOutputChunkCount();
      final String html = d.toHtml();
      expect(debugHtmlOutputChunkCount, greaterThan(1));
      expect(html.length, greaterThan(3 * 65536));
      expect(
        html,
        d.blocks
            .map(
              (MarkdownBlockNode b) =>
                  const HtmlRenderer().render(<MarkdownBlockNode>[b]),
            )
            .join(),
      );
    });

    test('count against the output budget', () {
      const int budget = 100000;
      const MarkdownOptions o = MarkdownOptions(
        budgets: MarkdownBudgets(maxOutputBytes: budget),
      );
      final MarkdownDocument d = _parse(src);
      debugResetHtmlOutputChunkCount();
      final MarkdownHtmlResult res = const HtmlRenderer(
        options: o,
      ).renderWithResult(d.blocks);
      expect(debugHtmlOutputChunkCount, 1);
      expect(res.truncated, isTrue);
      final String marker = res.html.substring(
        res.html.lastIndexOf('<p class="markdown-omitted">'),
      );
      final String body = res.html.substring(
        0,
        res.html.length - marker.length,
      );
      expect(body.length, greaterThanOrEqualTo(budget));
      expect(body.length, lessThan(budget + 80));
      expect(body.endsWith('</p>\n'), isTrue);
    });
  });

  group('headingIds', () {
    const String src = '# Title {#custom}\n\n## Other\n\n<h2>HTML head</h2>\n';
    String run(
      MarkdownHtmlHeadingIds? ids, {
      required bool resolve,
      bool explicit = true,
      bool slugs = true,
    }) {
      final MarkdownOptions o = MarkdownOptions(
        resolveHtml: resolve,
        explicitHeadingIds: explicit,
        headingSlugs: slugs,
      );
      return _parse(
        src,
        o,
      ).toHtml(render: MarkdownHtmlRenderOptions(headingIds: ids));
    }

    test('matrix', () {
      expect(
        run(null, resolve: true),
        contains('<h1 id="user-content-custom">Title</h1>'),
      );
      expect(run(null, resolve: true), contains('id="user-content-other"'));
      expect(run(null, resolve: false), contains('<h1 id="custom">'));
      expect(run(null, resolve: false), isNot(contains('id="other"')));
      for (final bool r in <bool>[false, true]) {
        expect(
          run(MarkdownHtmlHeadingIds.none, resolve: r),
          isNot(contains('id=')),
        );
      }
      final String ex = run(MarkdownHtmlHeadingIds.explicit, resolve: true);
      expect(ex, contains('id="user-content-custom"'));
      expect(ex, isNot(contains('other"')));
      expect(ex, isNot(contains('<h2 id')));
      final String all = run(MarkdownHtmlHeadingIds.all, resolve: false);
      expect(all, contains('<h1 id="custom">'));
      expect(all, contains('<h2 id="other">'));
    });

    test('ids exist only when parsing produced them', () {
      expect(
        run(MarkdownHtmlHeadingIds.explicit, resolve: false, explicit: false),
        isNot(contains('id=')),
      );
      expect(
        run(MarkdownHtmlHeadingIds.all, resolve: false, explicit: false),
        contains('<h1 id="title-custom">'),
      );
      expect(
        run(MarkdownHtmlHeadingIds.all, resolve: false, slugs: false),
        allOf(contains('id="custom"'), isNot(contains('id="other"'))),
      );
    });

    test('none strips slug ids in html blocks but keeps author ids', () {
      final MarkdownDocument d = _parse(
        '<h2>A</h2>\n\n<h2 id="mine">B</h2>\n',
        _resolve,
      );
      final String html = d.toHtml(
        render: const MarkdownHtmlRenderOptions(
          headingIds: MarkdownHtmlHeadingIds.none,
        ),
      );
      expect(html, contains('<h2>A</h2>'));
      expect(html, contains('id="user-content-mine"'));
      expect(d.toHtml(), contains('id="user-content-a"'));
    });

    test('corpus fixture under the default matches', () {
      final MarkdownDocument d = _parse(
        _github('html-headings-anchors-and-dedup'),
        _resolve,
      );
      expect(
        normalizeGithubHtmlForComparison(d.toHtml(), mode: 'markdown'),
        normalizeGithubHtmlForComparison(
          readRepoFile(
            'corpus/github/expected/html-headings-anchors-and-dedup.html',
          ),
          mode: 'markdown',
        ),
      );
    });
  });

  group('idPrefix', () {
    String html(String src, String? prefix, [MarkdownOptions o = _resolve]) =>
        _parse(
          src,
          o,
        ).toHtml(render: MarkdownHtmlRenderOptions(idPrefix: prefix));

    test('empty, custom and default prefixes', () {
      final String anchors = _github('html-inline-anchor-name');
      expect(html(anchors, ''), contains('name="legacy-name"'));
      expect(html(anchors, 'doc-'), contains('name="doc-legacy-name"'));
      expect(html(anchors, null), contains('name="user-content-legacy-name"'));
      final String block = _github('html-block-anchor-id');
      expect(html(block, ''), contains('id="block-anchor"'));
      expect(html(block, 'doc-'), contains('id="doc-block-anchor"'));
      final String heading = _github('heading-explicit-id-atx');
      const MarkdownOptions ex = MarkdownOptions(
        resolveHtml: true,
        explicitHeadingIds: true,
      );
      expect(html(heading, '', ex), contains('id="my-id"'));
      expect(html(heading, 'doc-', ex), contains('id="doc-my-id"'));
      const String mixed =
          '<span id="z">x</span>\n\n<div align="center" id="d">y</div>\n';
      final String doc = html('a <span id="z">x</span>\n\n$mixed', 'doc-');
      expect(doc, contains('id="doc-z"'));
      expect(doc, isNot(contains('user-content')));
      expect(html('a <span id="z">x</span>', ''), contains('<span id="z">'));
    });

    test('no double prefix and fragments are untouched', () {
      final String out = html(
        '# T {#doc-x}\n\n[l](#doc-x)\n',
        'doc-',
        const MarkdownOptions(resolveHtml: true, explicitHeadingIds: true),
      );
      expect(out, contains('id="doc-x"'));
      expect(out, isNot(contains('doc-doc-')));
      expect(out, contains('href="#doc-x"'));
    });

    test('inline anchors follow the prefix without resolveHtml', () {
      const MarkdownOptions o = MarkdownOptions(sanitizeHtml: true);
      final String out = html('<a id="x"></a>\n\n# T\n', 'doc-', o);
      expect(out, contains('<a id="doc-x"></a>'));
    });

    test('inline and block tags with an author user-content- id', () {
      final String out = html(
        'a <span id="user-content-x">i</span>\n\n<div id="user-content-x">b</div>\n',
        'doc-',
      );
      // An author id is written as the author wrote it after the prefix, in
      // a paragraph as in an HTML block.
      expect(out, contains('<span id="doc-user-content-x">'));
      expect(out, contains('<div id="doc-user-content-x">'));
    });

    test('with an empty prefix every fragment href has a target', () {
      for (final String name in <String>[
        'html-headings-anchors-and-dedup',
        'html-inline-anchor-name',
        'html-block-anchor-id',
      ]) {
        final String out = html(_github(name), '');
        final Set<String> ids = RegExp(
          r'(?:id|name)="([^"]*)"',
        ).allMatches(out).map((RegExpMatch m) => m.group(1)!).toSet();
        for (final RegExpMatch m in RegExp(
          r'href="#([^"]*)"',
        ).allMatches(out)) {
          final String f = m.group(1)!;
          if (f.startsWith('fn-') || f.startsWith('fnref-')) {
            continue;
          }
          expect(ids, contains(f), reason: '$name #$f');
        }
      }
    });
  });

  group('linkFilter', () {
    const String src =
        '[a](http://blocked.example/x)\n\n'
        '[b](./rel.md)\n\n'
        '[c](#frag)\n\n'
        '<http://blocked.example/auto>\n\n'
        'http://blocked.example/ext\n\n'
        '![i](http://blocked.example/i.png)\n\n'
        '<a href="http://blocked.example/h">h</a>\n\n'
        'x <a href="http://blocked.example/i">i</a>\n\n'
        '[j](javascript:alert(1))\n';
    bool pass(String u) => !u.contains('blocked.example');

    test('removes href, keeps text, leaves images and others', () {
      final List<String> calls = <String>[];
      final String out = _parse(src, _resolve).toHtml(
        render: MarkdownHtmlRenderOptions(
          linkFilter: (String u) {
            calls.add(u);
            return pass(u);
          },
        ),
      );
      expect(out, isNot(contains('href="http://blocked.example')));
      expect(out, contains('<p>a</p>\n'));
      expect(out, isNot(contains('<a>a</a>')));
      expect(out, contains('>h</a>'));
      expect(out, contains('>i</a>'));
      expect(out, contains('http://blocked.example/ext'));
      expect(out, contains('href="./rel.md"'));
      expect(out, contains('href="#frag"'));
      expect(out, contains('src="http://blocked.example/i.png"'));
      expect(calls, containsAll(<String>['./rel.md', '#frag']));
      expect(calls, isNot(contains('http://blocked.example/i.png')));
    });

    test('only narrows and ignores sanitizeUrls', () {
      final String out = _parse('[j](javascript:alert(1))\n').toHtml(
        render: MarkdownHtmlRenderOptions(linkFilter: (String _) => true),
      );
      expect(out, isNot(contains('javascript')));
      const MarkdownOptions off = MarkdownOptions(sanitizeUrls: false);
      final String wide = _parse(
        '[a](http://blocked.example/x)\n',
        off,
      ).toHtml(render: MarkdownHtmlRenderOptions(linkFilter: pass));
      expect(wide, isNot(contains('href=')));
    });

    test('raw html reach', () {
      const String raw = '<p><a href="http://blocked.example/r">r</a></p>\n';
      final MarkdownHtmlRenderOptions f = MarkdownHtmlRenderOptions(
        linkFilter: pass,
      );
      expect(_parse(raw).toHtml(render: f), contains('blocked.example'));
      expect(
        _parse(
          raw,
          const MarkdownOptions(sanitizeHtml: true),
        ).toHtml(render: f),
        isNot(contains('blocked.example')),
      );
    });

    test('bare urls in resolved html blocks stay plain text', () {
      const String block = '<div>\nsee http://blocked.example/b here\n</div>\n';
      final String html = _parse(
        block,
        _resolve,
      ).toHtml(render: MarkdownHtmlRenderOptions(linkFilter: pass));
      expect(html, contains('http://blocked.example/b'));
      expect(html, isNot(contains('<a')));
      expect(
        _parse(block, _resolve).toHtml(),
        contains('<a href="http://blocked.example/b"'),
      );
    });

    test('html block links and email autolinks are filtered', () {
      const String block =
          '<div>\n<a href="http://blocked.example/q">q</a> ok@blocked.example\n</div>\n';
      final String out = _parse(
        block,
        _resolve,
      ).toHtml(render: MarkdownHtmlRenderOptions(linkFilter: pass));
      expect(out, contains('>q</a>'));
      expect(out, isNot(contains('href=')));
      expect(_parse(block, _resolve).toHtml(), contains('mailto:'));
    });

    test('a pass-all filter keeps corpus parity', () {
      for (final String name in <String>[
        'comment-inline-html-a-href',
        'nested-links-html-block',
      ]) {
        final MarkdownDocument d = _parse(_github(name), _resolve);
        expect(
          d.toHtml(
            render: MarkdownHtmlRenderOptions(linkFilter: (String _) => true),
          ),
          d.toHtml(),
        );
      }
    });
  });

  group('hooks', () {
    const String code =
        '```mermaid\ngraph TD\n```\n\n```js\nvar a;\n```\n\n    indented\n\n'
        '- item\n\n  ```mermaid\n  a\n  ```\n\n'
        '> ```mermaid\n> b\n> ```\n\n'
        '<details>\n<summary>s</summary>\n\n```mermaid\nc\n```\n\n</details>\n\n'
        '<pre>raw</pre>\n';

    test('codeBlockHtml reaches every depth and writes verbatim', () {
      final List<CodeBlockNode> seen = <CodeBlockNode>[];
      for (final bool sanitize in <bool>[false, true]) {
        seen.clear();
        final String out = _parse(code, MarkdownOptions(sanitizeHtml: sanitize))
            .toHtml(
              render: MarkdownHtmlRenderOptions(
                codeBlockHtml: (CodeBlockNode n) {
                  seen.add(n);
                  return n.language == 'mermaid' ? '<svg id="m"/>' : null;
                },
              ),
            );
        expect('<svg id="m"/>'.allMatches(out).length, 4);
        expect(out, contains('<svg id="m"/>\n'));
        expect(out, contains('<pre><code class="language-js">var a;\n'));
        expect(seen.length, 6);
        expect(
          seen.where((CodeBlockNode n) => n.language == 'mermaid').length,
          4,
        );
        expect(seen.where((CodeBlockNode n) => !n.isFenced).length, 1);
        expect(
          seen.firstWhere((CodeBlockNode n) => n.language == 'js').literal,
          'var a;\n',
        );
      }
    });

    test('mathHtml sees display flag and latex', () {
      final List<(String, bool)> calls = <(String, bool)>[];
      const MarkdownOptions o = MarkdownOptions(
        mathSyntax: MarkdownMathSyntax.github,
      );
      final String out =
          _parse(
            '# H \$h\$\n\np \$x\$\n\n| a |\n| - |\n| \$c\$ |\n\n\$\$\ny\n\$\$\n\n```math\nz\n```\n',
            o,
          ).toHtml(
            render: MarkdownHtmlRenderOptions(
              mathHtml: (String l, {required bool display}) {
                calls.add((l, display));
                return '<m ${display ? 'D' : 'I'}>';
              },
            ),
          );
      expect(
        calls
            .where(((String, bool) c) => !c.$2)
            .map(((String, bool) c) => c.$1),
        <String>['h', 'x', 'c'],
      );
      expect(
        calls
            .where(((String, bool) c) => c.$2)
            .map(((String, bool) c) => c.$1.trim()),
        <String>['y', 'z'],
      );
      expect(out, contains('<m I>'));
      expect(out, contains('<m D>\n'));
      expect(out, isNot(contains('class="math')));
    });

    test('null results render the default', () {
      for (final String name in <String>[
        'math-fenced-code-block',
        'math-inline-double-dollar',
      ]) {
        final File f = File('$repoRoot/corpus/github/inputs/$name.md');
        if (!f.existsSync()) {
          continue;
        }
        final MarkdownDocument d = _parse(f.readAsStringSync(), _resolve);
        expect(
          d.toHtml(
            render: MarkdownHtmlRenderOptions(
              mathHtml: (String l, {required bool display}) => null,
              codeBlockHtml: (CodeBlockNode n) => null,
            ),
          ),
          d.toHtml(),
        );
      }
    });

    test('a throwing hook propagates and only hooked renders call it', () {
      final MarkdownDocument d = _parse('```a\nb\n```\n');
      expect(
        () => d.toHtml(
          render: MarkdownHtmlRenderOptions(
            codeBlockHtml: (CodeBlockNode n) => throw StateError('x'),
          ),
        ),
        throwsStateError,
      );
      expect(
        d.toHtml(render: const MarkdownHtmlRenderOptions(idPrefix: 'p-')),
        d.toHtml(),
      );
    });
  });

  group('renderDocument', () {
    test('layout, escaping and css neutralising', () {
      final MarkdownDocument d = _parse('hi\n');
      final String out = const HtmlRenderer().renderDocument(
        d.blocks,
        title: 'A & <B>',
        lang: 'en-GB',
        stylesheet: 'a{}</STYLE><script>x</script>',
      );
      expect(
        out,
        '<!DOCTYPE html>\n<html lang="en-GB">\n<head>\n<meta charset="utf-8">\n'
        '<meta name="viewport" content="width=device-width, initial-scale=1">\n'
        '<title>A &amp; &lt;B&gt;</title>\n'
        '<style>\na{}<\\/STYLE><script>x</script>\n</style>\n'
        '</head>\n<body>\n<p>hi</p>\n</body>\n</html>\n',
      );
      expect(
        const HtmlRenderer()
            .renderDocument(d.blocks, stylesheet: 'a{}</style><x>')
            .contains('</style><x>'),
        isFalse,
      );
    });

    test('no style element, empty body, body parity', () {
      final MarkdownDocument d = _parse('hi\n');
      for (final String? css in <String?>[null, '']) {
        expect(
          const HtmlRenderer().renderDocument(d.blocks, stylesheet: css),
          isNot(contains('<style')),
        );
      }
      expect(
        const HtmlRenderer().renderDocument(const <MarkdownBlockNode>[]),
        endsWith('<body>\n</body>\n</html>\n'),
      );
      const MarkdownHtmlRenderOptions o = MarkdownHtmlRenderOptions(
        idPrefix: 'x',
      );
      expect(
        const HtmlRenderer().renderDocument(d.blocks, render: o),
        contains(
          const HtmlRenderer().renderWithResult(d.blocks, render: o).html,
        ),
      );
    });

    test('the result variant reports truncation', () {
      final MarkdownDocument d = _parse(
        List<String>.generate(40, (int i) => 'p$i').join('\n\n'),
      );
      const HtmlRenderer r = HtmlRenderer(
        options: MarkdownOptions(budgets: MarkdownBudgets(maxOutputBytes: 120)),
      );
      final MarkdownHtmlResult res = r.renderDocumentWithResult(d.blocks);
      expect(res.truncated, isTrue);
      expect(res.html, r.renderDocument(d.blocks));
      expect(
        const HtmlRenderer().renderDocumentWithResult(d.blocks).truncated,
        isFalse,
      );
    });
  });

  group('toHtml arguments', () {
    const String raw = 'a <script>x</script> <b onclick="y">b</b>\n';
    test('sanitizeHtml overrides the document options', () {
      final MarkdownDocument off = _parse(raw);
      final MarkdownDocument on = _parse(
        raw,
        const MarkdownOptions(sanitizeHtml: true),
      );
      for (final bool v in <bool>[true, false]) {
        for (final MarkdownDocument d in <MarkdownDocument>[off, on]) {
          expect(
            d.toHtml(sanitizeHtml: v),
            HtmlRenderer(
              options: d.options.copyWith(sanitizeHtml: v),
            ).render(d.blocks),
          );
        }
      }
      expect(off.toHtml(sanitizeHtml: true), isNot(contains('onclick')));
      expect(on.toHtml(sanitizeHtml: false), contains('onclick'));
    });

    test('the empty document is empty under every argument', () {
      final MarkdownDocument d = _parse('');
      expect(d.toHtml(), '');
      expect(d.toHtml(sanitizeHtml: false), '');
      expect(
        d.toHtml(
          render: MarkdownHtmlRenderOptions(
            idPrefix: 'p',
            mathHtml: (String l, {required bool display}) => 'x',
          ),
        ),
        '',
      );
    });

    test('parse, incremental and streamed documents agree', () {
      final MarkdownHtmlRenderOptions o = MarkdownHtmlRenderOptions(
        headingIds: MarkdownHtmlHeadingIds.all,
        idPrefix: '',
        linkFilter: (String u) => !u.contains('blocked'),
        codeBlockHtml: (CodeBlockNode n) =>
            n.language == 'mermaid' ? '<svg/>' : null,
        mathHtml: (String l, {required bool display}) =>
            display ? '<d/>' : null,
      );
      final List<String> sources = <String>[
        _github('html-headings-anchors-and-dedup'),
        _github('html-inline-anchor-name'),
        _github('html-block-anchor-id'),
        _github('heading-explicit-id-atx'),
        _github('math-fenced-code-block'),
        'Text[^1] and [x](http://blocked.example)\n\n[^1]: note\n\n# H\n',
      ];
      for (final String src in sources) {
        for (final MarkdownOptions opts in <MarkdownOptions>[
          _resolve,
          const MarkdownOptions(explicitHeadingIds: true),
        ]) {
          final String expected = _parse(src, opts).toHtml(render: o);
          final MarkdownDocument base = _parse(src, opts);
          final String edited = '${src}z';
          final MarkdownDocument e1 = _incremental
              .parseIncremental(
                edited,
                previousDocument: base,
                editStartOffset: src.length,
                editOldEndOffset: src.length,
                editNewEndOffset: src.length + 1,
                options: opts,
              )
              .document;
          final MarkdownDocument e2 = _incremental
              .parseIncremental(
                src,
                previousDocument: e1,
                editStartOffset: src.length,
                editOldEndOffset: src.length + 1,
                editNewEndOffset: src.length,
                options: opts,
              )
              .document;
          expect(e2.toHtml(render: o), expected, reason: 'incremental');
          for (final int chunk in <int>[1, 7]) {
            final StreamingMarkdownController c = StreamingMarkdownController(
              options: opts,
            );
            for (int i = 0; i < src.length; i += chunk) {
              c.append(
                src.substring(
                  i,
                  i + chunk > src.length ? src.length : i + chunk,
                ),
              );
            }
            expect(
              c.finish().toHtml(render: o),
              expected,
              reason: 'stream $chunk',
            );
          }
        }
      }
    });
  });

  group('AST TableNode export with rowspan, captions, and block cells', () {
    // Mutation: use the per-row `forEachActiveTableCell` walker for every
    // `TableNode` (drops `rowspan="2"`, emits an extra empty `<td></td>` for
    // the covered filler cell, and drops `captions` and `cell.blocks`).
    test(
      'exports captions, colspan, rowspan, omitted covered fillers, and block cells',
      () {
        final TableCellNode blockCell = createHtmlTableCellNode(
          direction: HtmlDirection.none,
          children: const <MarkdownInlineNode>[TextNode('para')],
          blocks: <MarkdownBlockNode>[
            const ParagraphNode(
              blockId: 'cb-p',
              children: <MarkdownInlineNode>[TextNode('para')],
            ),
            const ListNode(
              blockId: 'cb-ul',
              ordered: false,
              tight: true,
              items: <ListItemNode>[
                ListItemNode(
                  blockId: 'cb-li0',
                  children: <MarkdownBlockNode>[
                    ParagraphNode(
                      blockId: 'cb-li0-p',
                      children: <MarkdownInlineNode>[TextNode('item')],
                    ),
                  ],
                ),
              ],
            ),
          ],
          alignment: TableAlignment.none,
          span: SourceSpan.zero,
        );

        final TableNode table = TableNode(
          blockId: 'manual-table',
          captions: const <List<MarkdownBlockNode>>[
            <MarkdownBlockNode>[
              ParagraphNode(
                blockId: 'cap-1',
                children: <MarkdownInlineNode>[TextNode('First caption')],
              ),
            ],
            <MarkdownBlockNode>[
              ParagraphNode(
                blockId: 'cap-2',
                children: <MarkdownInlineNode>[TextNode('Second caption')],
              ),
            ],
          ],
          headers: const <TableCellNode>[
            TableCellNode(
              children: <MarkdownInlineNode>[TextNode('Span header')],
              colspan: 2,
              alignment: TableAlignment.center,
            ),
            TableCellNode(),
          ],
          rows: <List<TableCellNode>>[
            <TableCellNode>[
              const TableCellNode(
                children: <MarkdownInlineNode>[TextNode('Tall')],
                rowspan: 2,
              ),
              blockCell,
            ],
            const <TableCellNode>[
              TableCellNode(),
              TableCellNode(
                children: <MarkdownInlineNode>[TextNode('Bottom right')],
              ),
            ],
          ],
        );

        final MarkdownOptions engineOpts = const MarkdownOptions.github()
            .copyWith(htmlTagSet: MarkdownHtmlTagSet.engine);
        final String engineHtml = HtmlRenderer(
          options: engineOpts,
        ).render(<MarkdownBlockNode>[table]);
        expect(
          engineHtml,
          '<table>\n'
          '<caption>First caption</caption>\n'
          '<caption>Second caption</caption>\n'
          '<thead>\n'
          '<tr>\n'
          '<th align="center" colspan="2">Span header</th>\n'
          '</tr>\n'
          '</thead>\n'
          '<tbody>\n'
          '<tr>\n'
          '<td rowspan="2">Tall</td>\n'
          '<td>\n'
          '<p>para</p>\n'
          '<ul>\n'
          '<li>item</li>\n'
          '</ul>\n'
          '</td>\n'
          '</tr>\n'
          '<tr>\n'
          '<td>Bottom right</td>\n'
          '</tr>\n'
          '</tbody>\n'
          '</table>\n',
        );
        expect(engineHtml, isNot(contains('<td></td>')));

        final String githubHtml = const HtmlRenderer(
          options: MarkdownOptions.github(),
        ).render(<MarkdownBlockNode>[table]);
        expect(githubHtml, isNot(contains('<caption>')));
        expect(githubHtml, contains('<th align="center" colspan="2">'));
        expect(githubHtml, contains('<td rowspan="2">Tall</td>'));
        expect(githubHtml, contains('<p>para</p>\n<ul>\n<li>item</li>\n</ul>'));
        expect(githubHtml, isNot(contains('<td></td>')));
      },
    );

    test(
      'writes anonymous paragraphs bare and explicit paragraphs with <p> inside block cells',
      () {
        final TableCellNode mixedCell = createHtmlTableCellNode(
          direction: HtmlDirection.none,
          children: const <MarkdownInlineNode>[TextNode('bare')],
          blocks: <MarkdownBlockNode>[
            createAnonymousParagraphNode(
              blockId: 'anon-cell-p',
              children: const <MarkdownInlineNode>[TextNode('bare lead')],
              span: SourceSpan.zero,
            ),
            const ParagraphNode(
              blockId: 'explicit-cell-p',
              children: <MarkdownInlineNode>[TextNode('explicit')],
            ),
          ],
          alignment: TableAlignment.none,
          span: SourceSpan.zero,
          isHtmlHeaderCell: true,
        );
        final TableNode bodyOnlyTable = TableNode(
          blockId: 'body-only',
          rows: <List<TableCellNode>>[
            <TableCellNode>[mixedCell],
          ],
        );
        final String out = const HtmlRenderer(
          options: MarkdownOptions.github(),
        ).render(<MarkdownBlockNode>[bodyOnlyTable]);
        expect(
          out,
          '<table>\n'
          '<tbody>\n'
          '<tr>\n'
          '<th>\n'
          'bare lead\n'
          '<p>explicit</p>\n'
          '</th>\n'
          '</tr>\n'
          '</tbody>\n'
          '</table>\n',
        );
      },
    );

    // Mutation: delete `!tableHasRowspan(block) &&` in `TableNode`'s gate
    // (takes the fast path, dropping `rowspan="2"` and emitting an extra
    // `<td></td>` for the covered slot).
    test(
      'rowspan-only table without captions or block cells emits rowspan and omits covered slot',
      () {
        const TableNode rowspanOnly = TableNode(
          blockId: 'rowspan-only',
          headers: <TableCellNode>[
            TableCellNode(children: <MarkdownInlineNode>[TextNode('A')]),
            TableCellNode(children: <MarkdownInlineNode>[TextNode('B')]),
          ],
          rows: <List<TableCellNode>>[
            <TableCellNode>[
              TableCellNode(
                children: <MarkdownInlineNode>[TextNode('Tall')],
                rowspan: 2,
              ),
              TableCellNode(children: <MarkdownInlineNode>[TextNode('R1')]),
            ],
            <TableCellNode>[
              TableCellNode(),
              TableCellNode(children: <MarkdownInlineNode>[TextNode('R2')]),
            ],
          ],
        );

        final String out = const HtmlRenderer(
          options: MarkdownOptions.github(),
        ).render(const <MarkdownBlockNode>[rowspanOnly]);
        expect(
          out,
          '<table>\n'
          '<thead>\n'
          '<tr>\n'
          '<th>A</th>\n'
          '<th>B</th>\n'
          '</tr>\n'
          '</thead>\n'
          '<tbody>\n'
          '<tr>\n'
          '<td rowspan="2">Tall</td>\n'
          '<td>R1</td>\n'
          '</tr>\n'
          '<tr>\n'
          '<td>R2</td>\n'
          '</tr>\n'
          '</tbody>\n'
          '</table>\n',
        );
        expect(out, isNot(contains('<td></td>')));
      },
    );

    // Mutations: delete `&& rawTableCaptions(block).isEmpty` in `TableNode`'s
    // gate (drops empty caption `[[]]`); delete multi-block handling in
    // `_renderTableCaption` (drops paragraph-plus-list caption).
    test(
      'caption-only tables handle single-paragraph, multi-block, and empty captions',
      () {
        final MarkdownOptions engineOpts = const MarkdownOptions.github()
            .copyWith(htmlTagSet: MarkdownHtmlTagSet.engine);
        final HtmlRenderer engineRenderer = HtmlRenderer(options: engineOpts);
        const HtmlRenderer githubRenderer = HtmlRenderer(
          options: MarkdownOptions.github(),
        );

        const TableNode singleCaption = TableNode(
          blockId: 'cap-single-table',
          captions: <List<MarkdownBlockNode>>[
            <MarkdownBlockNode>[
              ParagraphNode(
                blockId: 'cap-single-p',
                children: <MarkdownInlineNode>[TextNode('Simple caption')],
              ),
            ],
          ],
          headers: <TableCellNode>[
            TableCellNode(children: <MarkdownInlineNode>[TextNode('H')]),
          ],
          rows: <List<TableCellNode>>[
            <TableCellNode>[
              TableCellNode(children: <MarkdownInlineNode>[TextNode('V')]),
            ],
          ],
        );
        expect(
          engineRenderer.render(const <MarkdownBlockNode>[singleCaption]),
          '<table>\n'
          '<caption>Simple caption</caption>\n'
          '<thead>\n'
          '<tr>\n'
          '<th>H</th>\n'
          '</tr>\n'
          '</thead>\n'
          '<tbody>\n'
          '<tr>\n'
          '<td>V</td>\n'
          '</tr>\n'
          '</tbody>\n'
          '</table>\n',
        );
        expect(
          githubRenderer.render(const <MarkdownBlockNode>[singleCaption]),
          isNot(contains('<caption>')),
        );

        const TableNode multiBlockCaption = TableNode(
          blockId: 'cap-multi-table',
          captions: <List<MarkdownBlockNode>>[
            <MarkdownBlockNode>[
              ParagraphNode(
                blockId: 'cap-multi-p',
                children: <MarkdownInlineNode>[TextNode('Lead')],
              ),
              ListNode(
                blockId: 'cap-multi-ul',
                ordered: false,
                tight: true,
                items: <ListItemNode>[
                  ListItemNode(
                    blockId: 'cap-multi-li',
                    children: <MarkdownBlockNode>[
                      ParagraphNode(
                        blockId: 'cap-multi-lip',
                        children: <MarkdownInlineNode>[TextNode('Note')],
                      ),
                    ],
                  ),
                ],
              ),
            ],
          ],
          headers: <TableCellNode>[
            TableCellNode(children: <MarkdownInlineNode>[TextNode('H')]),
          ],
          rows: <List<TableCellNode>>[
            <TableCellNode>[
              TableCellNode(children: <MarkdownInlineNode>[TextNode('V')]),
            ],
          ],
        );
        expect(
          engineRenderer.render(const <MarkdownBlockNode>[multiBlockCaption]),
          '<table>\n'
          '<caption>\n'
          '<p>Lead</p>\n'
          '<ul>\n'
          '<li>Note</li>\n'
          '</ul>\n'
          '</caption>\n'
          '<thead>\n'
          '<tr>\n'
          '<th>H</th>\n'
          '</tr>\n'
          '</thead>\n'
          '<tbody>\n'
          '<tr>\n'
          '<td>V</td>\n'
          '</tr>\n'
          '</tbody>\n'
          '</table>\n',
        );
        expect(
          githubRenderer.render(const <MarkdownBlockNode>[multiBlockCaption]),
          isNot(contains('<caption>')),
        );

        const TableNode emptyCaption = TableNode(
          blockId: 'cap-empty-table',
          captions: <List<MarkdownBlockNode>>[<MarkdownBlockNode>[]],
          headers: <TableCellNode>[
            TableCellNode(children: <MarkdownInlineNode>[TextNode('H')]),
          ],
          rows: <List<TableCellNode>>[
            <TableCellNode>[
              TableCellNode(children: <MarkdownInlineNode>[TextNode('V')]),
            ],
          ],
        );
        expect(
          engineRenderer.render(const <MarkdownBlockNode>[emptyCaption]),
          '<table>\n'
          '<caption></caption>\n'
          '<thead>\n'
          '<tr>\n'
          '<th>H</th>\n'
          '</tr>\n'
          '</thead>\n'
          '<tbody>\n'
          '<tr>\n'
          '<td>V</td>\n'
          '</tr>\n'
          '</tbody>\n'
          '</table>\n',
        );
        expect(
          githubRenderer.render(const <MarkdownBlockNode>[emptyCaption]),
          isNot(contains('<caption>')),
        );
      },
    );

    // Mutation: change `if (bodyStart < grid.rowCount)` to `if (true)` or
    // negate it in `_renderRichTable` (emits an empty `<tbody>` on a
    // header-only rich table).
    test(
      'header-only rich table with zero body rows emits <thead> and omits <tbody>',
      () {
        final TableCellNode headerBlockCell = createHtmlTableCellNode(
          direction: HtmlDirection.none,
          children: const <MarkdownInlineNode>[TextNode('H')],
          blocks: const <MarkdownBlockNode>[
            ParagraphNode(
              blockId: 'hdr-only-p',
              children: <MarkdownInlineNode>[TextNode('H')],
            ),
          ],
          alignment: TableAlignment.none,
          span: SourceSpan.zero,
          isHtmlHeaderCell: true,
        );
        final TableNode headerOnly = TableNode(
          blockId: 'header-only-rich',
          headers: <TableCellNode>[headerBlockCell],
          rows: const <List<TableCellNode>>[],
        );

        final String out = const HtmlRenderer(
          options: MarkdownOptions.github(),
        ).render(<MarkdownBlockNode>[headerOnly]);
        expect(
          out,
          '<table>\n'
          '<thead>\n'
          '<tr>\n'
          '<th>\n'
          '<p>H</p>\n'
          '</th>\n'
          '</tr>\n'
          '</thead>\n'
          '</table>\n',
        );
        expect(out, isNot(contains('<tbody>')));
      },
    );
  });

  group('HtmlInheritedContext shared wrapper chains and source run writer', () {
    // Mutation: open and close `HtmlInheritedContext.wrappers` around every
    // block independently (writes `<b>` three times instead of once across
    // adjacent siblings sharing `[b]`).
    test(
      'shares enclosing wrapper chains across siblings and wraps standalone blocks',
      () {
        ParagraphNode p1 = ParagraphNode(
          blockId: 'w-p1',
          children: const <MarkdownInlineNode>[TextNode('First')],
        );
        CodeBlockNode fence = CodeBlockNode(
          blockId: 'w-code',
          literal: 'x\n',
          language: 'dart',
          isFenced: true,
        );
        ParagraphNode p2 = ParagraphNode(
          blockId: 'w-p2',
          children: const <MarkdownInlineNode>[TextNode('Third')],
        );
        const HtmlInheritedContext boldCtx = HtmlInheritedContext(
          wrappers: <HtmlWrapperEntry>[
            HtmlWrapperEntry(kind: HtmlWrapperKind.bold, tagName: 'b'),
          ],
        );
        p1 = attachHtmlInheritedContext(p1, boldCtx);
        fence = attachHtmlInheritedContext(fence, boldCtx);
        p2 = attachHtmlInheritedContext(p2, boldCtx);

        const HtmlRenderer githubRenderer = HtmlRenderer(
          options: MarkdownOptions.github(),
        );
        final String shared = githubRenderer.render(<MarkdownBlockNode>[
          p1,
          fence,
          p2,
        ]);
        expect('<b>'.allMatches(shared).length, 1);
        expect('</b>'.allMatches(shared).length, 1);
        expect(
          shared,
          '<b><p>First</p>\n'
          '<pre><code class="language-dart">x\n</code></pre>\n'
          '<p>Third</p></b>\n',
        );

        final String standalone = githubRenderer.render(<MarkdownBlockNode>[
          fence,
        ]);
        expect(
          standalone,
          '<b><pre><code class="language-dart">x\n</code></pre></b>\n',
        );

        // Link wrapper sanitizes href and writes title; abbr writes title;
        // nested wrapper transitions close only the departing suffix.
        ParagraphNode linkedAndAbbr = ParagraphNode(
          blockId: 'w-la',
          children: const <MarkdownInlineNode>[TextNode('Inside')],
        );
        ParagraphNode blockedLink = ParagraphNode(
          blockId: 'w-bad',
          children: const <MarkdownInlineNode>[TextNode('Safe')],
        );
        linkedAndAbbr = attachHtmlInheritedContext(
          linkedAndAbbr,
          const HtmlInheritedContext(
            wrappers: <HtmlWrapperEntry>[
              HtmlWrapperEntry(
                kind: HtmlWrapperKind.link,
                tagName: 'a',
                destination: 'https://example.com/a',
                title: 'Ex & Co',
              ),
              HtmlWrapperEntry(
                kind: HtmlWrapperKind.other,
                tagName: 'abbr',
                title: 'HyperText',
              ),
            ],
          ),
        );
        blockedLink = attachHtmlInheritedContext(
          blockedLink,
          const HtmlInheritedContext(
            wrappers: <HtmlWrapperEntry>[
              HtmlWrapperEntry(
                kind: HtmlWrapperKind.link,
                tagName: 'a',
                destination: 'javascript:alert(1)',
                title: 'Blocked',
              ),
            ],
          ),
        );
        final String attrOut = githubRenderer.render(<MarkdownBlockNode>[
          linkedAndAbbr,
          blockedLink,
        ]);
        expect(
          attrOut,
          '<a href="https://example.com/a" title="Ex &amp; Co">'
          '<abbr title="HyperText"><p>Inside</p></abbr></a>\n'
          '<p>Safe</p>\n',
        );
        expect(attrOut, isNot(contains('javascript:')));
        expect(attrOut, isNot(contains('title="Blocked"')));

        // Trailing empty blocks (`FrontmatterNode` and comment-only
        // `HtmlBlockNode`) keep the closing wrapper tag before the last
        // non-empty block's trailing newline.
        FrontmatterNode trailingFm = FrontmatterNode(
          blockId: 'w-fm',
          frontmatter: const MarkdownFrontmatter(raw: 'k: v'),
        );
        HtmlBlockNode commentHtml = HtmlBlockNode(
          blockId: 'w-comment',
          literal: '<!-- hidden -->\n',
        );
        trailingFm = attachHtmlInheritedContext(trailingFm, boldCtx);
        commentHtml = attachHtmlInheritedContext(commentHtml, boldCtx);
        expect(
          githubRenderer.render(<MarkdownBlockNode>[p1, trailingFm]),
          '<b><p>First</p></b>\n',
        );
        expect(
          githubRenderer.render(<MarkdownBlockNode>[p1, commentHtml]),
          '<b><p>First</p></b>\n',
        );
      },
    );

    // Mutations:
    // - drop enclosing-wrapper inline suppression (doubles `<a href>` / `<strong>`);
    // - delete nested-container dedupe in `_enclosingWrappers` (opens `<b>` twice);
    // - drop `_openLinkWrapperCount > 0` on `AnchorInlineNode` (emits nested `<a>`);
    // - delete `anchorId` or `anchorName` write on `HtmlWrapperKind.link`;
    // - flip `!options.resolveHtml` in `_writeOpenWrapperEntry`.
    test(
      'deduplicates parser-converted wrappers, nested containers, anchor links, and resolveHtml: false',
      () {
        const HtmlRenderer githubRenderer = HtmlRenderer(
          options: MarkdownOptions.github(),
        );

        final MarkdownDocument linkDoc = _parse(
          '<a href="https://example.com">\n<p>First</p><pre>x</pre></a>\n',
          const MarkdownOptions.github(),
        );
        final List<MarkdownBlockNode> linkBlocks =
            (linkDoc.blocks.single as HtmlBlockNode).resolvedBlocks;
        final String linkOut = githubRenderer.render(linkBlocks);
        expect('<a href'.allMatches(linkOut).length, 1);
        expect('</a>'.allMatches(linkOut).length, 1);
        expect(
          linkOut,
          '<a href="https://example.com"><p>First</p>\n'
          '<pre><code>x</code></pre></a>\n',
        );

        final MarkdownDocument boldDoc = _parse(
          '<b>\n<p>First</p><pre>x</pre></b>\n',
          const MarkdownOptions.github(),
        );
        final List<MarkdownBlockNode> boldBlocks =
            (boldDoc.blocks.single as HtmlBlockNode).resolvedBlocks;
        final String boldOut = githubRenderer.render(boldBlocks);
        expect('<b>'.allMatches(boldOut).length, 1);
        expect('</b>'.allMatches(boldOut).length, 1);
        expect(boldOut, isNot(contains('<strong>')));
        expect(
          boldOut,
          '<b><p>First</p>\n'
          '<pre><code>x</code></pre></b>\n',
        );

        // Nested container (`<div>` inside `<b>`) deduplicates `_enclosingWrappers`.
        final MarkdownDocument nestedDoc = _parse(
          '<b>\n<div align="center"><p>Inside</p></div></b>\n',
          const MarkdownOptions.github(),
        );
        // The `div` is the run's aligned block, under the `<b>` it was
        // distributed from; the run is written once from its tree.
        final AlignedBlockNode nestedDiv =
            nestedDoc.blocks.single as AlignedBlockNode;
        final String nestedOut = githubRenderer.render(<MarkdownBlockNode>[
          nestedDiv,
        ]);
        expect('<b>'.allMatches(nestedOut).length, 1);
        expect('</b>'.allMatches(nestedOut).length, 1);
        expect(nestedOut, isNot(contains('<strong>')));
        expect(
          nestedOut,
          '<b>\n'
          '<div align="center"><p>Inside</p></div></b>\n',
        );

        // `AnchorInlineNode` inside an open link wrapper renders as `<span>`.
        ParagraphNode anchorInLink = ParagraphNode(
          blockId: 'w-anchor-in-link',
          children: const <MarkdownInlineNode>[
            AnchorInlineNode(
              'sec',
              children: <MarkdownInlineNode>[TextNode('target')],
            ),
          ],
        );
        anchorInLink = attachHtmlInheritedContext(
          anchorInLink,
          const HtmlInheritedContext(
            wrappers: <HtmlWrapperEntry>[
              HtmlWrapperEntry(
                kind: HtmlWrapperKind.link,
                tagName: 'a',
                destination: 'https://example.com',
              ),
            ],
          ),
        );
        expect(
          githubRenderer.render(<MarkdownBlockNode>[anchorInLink]),
          '<a href="https://example.com">'
          '<p><span id="user-content-sec">target</span></p></a>\n',
        );

        // `anchorId` and `anchorName` on a link wrapper without `destination`.
        ParagraphNode anchoredLink = ParagraphNode(
          blockId: 'w-anchor-attrs',
          children: const <MarkdownInlineNode>[TextNode('Anchored')],
        );
        anchoredLink = attachHtmlInheritedContext(
          anchoredLink,
          const HtmlInheritedContext(
            wrappers: <HtmlWrapperEntry>[
              HtmlWrapperEntry(
                kind: HtmlWrapperKind.link,
                tagName: 'a',
                anchorId: 'id-1',
                anchorName: 'name-1',
              ),
            ],
          ),
        );
        expect(
          githubRenderer.render(<MarkdownBlockNode>[anchoredLink]),
          '<a id="user-content-id-1" name="user-content-name-1">'
          '<p>Anchored</p></a>\n',
        );

        // `!options.resolveHtml` branch percent-encodes href and keeps blocked
        // link wrappers without unwrapping.
        ParagraphNode rawLinkPara = ParagraphNode(
          blockId: 'w-raw-link',
          children: const <MarkdownInlineNode>[TextNode('Raw link')],
        );
        ParagraphNode rawBlockedPara = ParagraphNode(
          blockId: 'w-raw-blocked',
          children: const <MarkdownInlineNode>[TextNode('Blocked raw')],
        );
        rawLinkPara = attachHtmlInheritedContext(
          rawLinkPara,
          const HtmlInheritedContext(
            wrappers: <HtmlWrapperEntry>[
              HtmlWrapperEntry(
                kind: HtmlWrapperKind.link,
                tagName: 'a',
                destination: 'https://example.com/a b',
                title: 'Spaced',
              ),
            ],
          ),
        );
        rawBlockedPara = attachHtmlInheritedContext(
          rawBlockedPara,
          const HtmlInheritedContext(
            wrappers: <HtmlWrapperEntry>[
              HtmlWrapperEntry(
                kind: HtmlWrapperKind.link,
                tagName: 'a',
                destination: 'javascript:alert(1)',
                title: 'NoHref',
              ),
            ],
          ),
        );
        expect(
          const HtmlRenderer().render(<MarkdownBlockNode>[
            rawLinkPara,
            rawBlockedPara,
          ]),
          '<a href="https://example.com/a%20b" title="Spaced">'
          '<p>Raw link</p></a>\n'
          '<a title="NoHref"><p>Blocked raw</p></a>\n',
        );
      },
    );

    // Mutations:
    // - skip removing the matched entry in `_consumePendingWrapperKind`,
    //   `_consumePendingOtherTag`, `_consumePendingAbbr`, or
    //   `_consumePendingLink` (strips the authored inner tag for that row);
    // - suppress every closing tag of the name in `_isSuppressedRawWrapperTag`
    //   (drops the inner closing tag for `ins` and `u`);
    // - reset `_pendingWrappers` on nested `renderInlines` calls (strips
    //   authored inner tags across nested inline nodes).
    test(
      'suppresses each open wrapper once while preserving authored inner tags of the same kind',
      () {
        const MarkdownOptions githubOpts = MarkdownOptions.github();
        // `abbr` and `u` are excluded by GitHub's tag allowlist, so those
        // rows enable `MarkdownHtmlTagSet.engine`.
        final MarkdownOptions engineOpts = githubOpts.copyWith(
          htmlTagSet: MarkdownHtmlTagSet.engine,
        );
        const HtmlRenderer githubRenderer = HtmlRenderer(options: githubOpts);
        final HtmlRenderer engineRenderer = HtmlRenderer(options: engineOpts);

        const List<
          ({String open, String close, bool engineOnly, String expected})
        >
        cases =
            <({String open, String close, bool engineOnly, String expected})>[
              (
                open: '<i>',
                close: '</i>',
                engineOnly: false,
                expected:
                    '<i><p>outer <em>inner</em></p>\n'
                    '<pre><code>x</code></pre></i>\n',
              ),
              (
                open: '<b>',
                close: '</b>',
                engineOnly: false,
                expected:
                    '<b><p>outer <strong>inner</strong></p>\n'
                    '<pre><code>x</code></pre></b>\n',
              ),
              (
                open: '<s>',
                close: '</s>',
                engineOnly: false,
                expected:
                    '<s><p>outer <del>inner</del></p>\n'
                    '<pre><code>x</code></pre></s>\n',
              ),
              (
                open: '<sub>',
                close: '</sub>',
                engineOnly: false,
                expected:
                    '<sub><p>outer <sub>inner</sub></p>\n'
                    '<pre><code>x</code></pre></sub>\n',
              ),
              (
                open: '<sup>',
                close: '</sup>',
                engineOnly: false,
                expected:
                    '<sup><p>outer <sup>inner</sup></p>\n'
                    '<pre><code>x</code></pre></sup>\n',
              ),
              (
                open: '<kbd>',
                close: '</kbd>',
                engineOnly: false,
                expected:
                    '<kbd><p>outer <kbd>inner</kbd></p>\n'
                    '<pre><code>x</code></pre></kbd>\n',
              ),
              (
                open: '<ins>',
                close: '</ins>',
                engineOnly: false,
                expected:
                    '<ins><p>outer <ins>inner</ins></p>\n'
                    '<pre><code>x</code></pre></ins>\n',
              ),
              (
                open: '<mark>',
                close: '</mark>',
                engineOnly: false,
                expected:
                    '<mark><p>outer <mark>inner</mark></p>\n'
                    '<pre><code>x</code></pre></mark>\n',
              ),
              (
                open: '<abbr title="HyperText">',
                close: '</abbr>',
                engineOnly: true,
                expected:
                    '<abbr title="HyperText"><p>outer '
                    '<abbr title="HyperText">inner</abbr></p>\n'
                    '<pre><code>x</code></pre></abbr>\n',
              ),
              (
                open: '<u>',
                close: '</u>',
                engineOnly: true,
                expected:
                    '<u><p>outer <u>inner</u></p>\n'
                    '<pre><code>x</code></pre></u>\n',
              ),
            ];

        for (final (
              :String open,
              :String close,
              :bool engineOnly,
              :String expected,
            )
            in cases) {
          final MarkdownOptions opts = engineOnly ? engineOpts : githubOpts;
          final HtmlRenderer renderer = engineOnly
              ? engineRenderer
              : githubRenderer;
          final String source =
              '$open\n<p>outer ${open}inner$close</p><pre>x</pre>$close\n';
          final MarkdownDocument doc = _parse(source, opts);
          final List<MarkdownBlockNode> blocks =
              (doc.blocks.single as HtmlBlockNode).resolvedBlocks;
          expect(renderer.render(blocks), expected, reason: open);
        }

        // Link case: under GitHub's builder facts (`copiesAnchors: false`),
        // opening the inner `<a>` triggers the adoption agency, which moves
        // `<p>` out of the outer `<a>` to the fragment root without copying
        // the outer anchor around `outer `, leaving the empty outer `<a>`
        // dropped and `<pre>` unwrapped.
        final MarkdownDocument nestedLinkDoc = _parse(
          '<a href="https://example.com">\n'
          '<p>outer <a href="https://example.com">inner</a></p>'
          '<pre>x</pre></a>\n',
          githubOpts,
        );
        final List<MarkdownBlockNode> nestedLinkBlocks =
            (nestedLinkDoc.blocks.single as HtmlBlockNode).resolvedBlocks;
        expect(
          githubRenderer.render(nestedLinkBlocks),
          '<p>outer <a href="https://example.com">inner</a></p>\n'
          '<pre><code>x</code></pre>\n',
        );

        // Direct nested `LinkNode` under a link wrapper verifies
        // `_consumePendingLink` consumes the open wrapper once.
        ParagraphNode wrappedNestedLink = ParagraphNode(
          blockId: 'w-nested-link',
          children: const <MarkdownInlineNode>[
            LinkNode(
              destination: 'https://example.com',
              children: <MarkdownInlineNode>[
                TextNode('outer '),
                LinkNode(
                  destination: 'https://example.com',
                  children: <MarkdownInlineNode>[TextNode('inner')],
                ),
              ],
            ),
          ],
        );
        wrappedNestedLink = attachHtmlInheritedContext(
          wrappedNestedLink,
          const HtmlInheritedContext(
            wrappers: <HtmlWrapperEntry>[
              HtmlWrapperEntry(
                kind: HtmlWrapperKind.link,
                tagName: 'a',
                destination: 'https://example.com',
              ),
            ],
          ),
        );
        expect(
          githubRenderer.render(<MarkdownBlockNode>[wrappedNestedLink]),
          '<a href="https://example.com"><p>outer '
          '<a href="https://example.com">inner</a></p></a>\n',
        );
      },
    );

    // Mutations:
    // - ignore `parts` in `_writeHtmlBlockSource` and render `pre.blocks` whole
    //   (fails under between-budget, overflow, and `resolveHtml: false`);
    // - charge `block.literal.length` in `_writeGithubHtmlBlock` (escapes HTML
    //   slices when `maxHtmlBytes` sits between HTML slice length and literal
    //   length);
    // - charge Markdown `ParagraphNode` output against `_rawHtmlBytesEmitted`.
    test(
      'maxHtmlBytes counts only HTML bytes and source run writer slices around Markdown parts',
      () {
        const MarkdownOptions tightBudget = MarkdownOptions(
          budgets: MarkdownBudgets(maxHtmlBytes: 10),
        );
        const HtmlRenderer tightRenderer = HtmlRenderer(options: tightBudget);
        final String out = tightRenderer.render(const <MarkdownBlockNode>[
          ParagraphNode(
            blockId: 'm-p',
            children: <MarkdownInlineNode>[TextNode('prose of twenty bytes')],
          ),
          HtmlBlockNode(
            blockId: 'm-h',
            literal: '<div>twenty html bytes</div>\n',
          ),
        ]);
        expect(
          out,
          '<p>prose of twenty bytes</p>\n'
          '&lt;div&gt;twenty html bytes&lt;/div&gt;\n',
        );

        // Long Markdown paragraph followed by a short HTML block within
        // `maxHtmlBytes`: the short HTML block stays unescaped.
        const HtmlRenderer moderateRenderer = HtmlRenderer(
          options: MarkdownOptions(budgets: MarkdownBudgets(maxHtmlBytes: 20)),
        );
        final String afterProse = moderateRenderer.render(
          const <MarkdownBlockNode>[
            ParagraphNode(
              blockId: 'm-long',
              children: <MarkdownInlineNode>[
                TextNode('this markdown paragraph exceeds twenty bytes easily'),
              ],
            ),
            HtmlBlockNode(blockId: 'm-short', literal: '<b>ok</b>\n'),
          ],
        );
        expect(
          afterProse,
          '<p>this markdown paragraph exceeds twenty bytes easily</p>\n'
          '<b>ok</b>\n',
        );

        // Parse a real container holding a Markdown part under
        // `MarkdownOptions.github()` and bind it onto a run `HtmlBlockNode`
        // whose `partToPath` points at the Markdown part inside the converted
        // `AlignedBlockNode`.
        const String runSource =
            '<div align="CENTER" data-raw="1">\n\n'
            '**bold markdown text**\n\n'
            '</div>\n';
        final MarkdownDocument parsedRun = _parse(
          runSource,
          const MarkdownOptions.github(),
        );
        final AlignedBlockNode convertedDiv =
            parsedRun.blocks.single as AlignedBlockNode;
        final ParagraphNode mdPart =
            convertedDiv.children.single as ParagraphNode;
        HtmlBlockNode runBlock = createFrozenHtmlBlockNode(
          blockId: 'run-div',
          literal: runSource,
          span: SourceSpan(
            startOffset: 0,
            endOffset: runSource.length,
            startLine: 1,
            endLine: 5,
          ),
          literalMap: null,
          preResolved: ResolvedHtmlFragment(
            blocks: parsedRun.blocks,
            headingBindings: const <({HtmlElement element, List<int> path})>[],
            restOmitted: false,
          ),
        );
        runBlock = attachHtmlRunAttachment(
          runBlock,
          HtmlRunAttachment(
            partToPath: <({SourceSpan span, List<int> path})>[
              (span: mdPart.span, path: const <int>[0, 0]),
            ],
          ),
        );
        final int htmlSliceLen =
            mdPart.span.startOffset +
            (runSource.length - mdPart.span.endOffset);
        expect(htmlSliceLen, lessThan(runSource.length));

        // (a) `maxHtmlBytes` between HTML slice length and full literal length:
        // HTML slices stay unescaped, Markdown part renders as `<strong>`
        // without counting toward `maxHtmlBytes`, and a following HTML block
        // only escapes once HTML bytes alone exceed the budget.
        final String betweenOut = HtmlRenderer(
          options: const MarkdownOptions.github().copyWith(
            budgets: MarkdownBudgets(maxHtmlBytes: htmlSliceLen + 2),
          ),
        ).render(<MarkdownBlockNode>[runBlock]);
        expect(betweenOut, contains('<div align="CENTER" data-raw="1">'));
        expect(betweenOut, contains('</div>'));
        expect(betweenOut, isNot(contains('&lt;div')));
        expect(
          betweenOut,
          contains('<p><strong>bold markdown text</strong></p>'),
        );
        expect(betweenOut, isNot(contains('**bold markdown text**')));

        const HtmlBlockNode trailingHtml = HtmlBlockNode(
          blockId: 'after-run',
          literal: '<b>ok</b>\n',
        );
        final String withRoomForTrailing = HtmlRenderer(
          options: const MarkdownOptions.github().copyWith(
            budgets: MarkdownBudgets(maxHtmlBytes: htmlSliceLen + 12),
          ),
        ).render(<MarkdownBlockNode>[runBlock, trailingHtml]);
        expect(htmlSliceLen + 12, lessThan(runSource.length));
        expect(withRoomForTrailing, contains('<b>ok</b>'));
        expect(withRoomForTrailing, isNot(contains('&lt;b&gt;ok')));

        final String trailingOverflows = HtmlRenderer(
          options: const MarkdownOptions.github().copyWith(
            budgets: MarkdownBudgets(maxHtmlBytes: htmlSliceLen + 5),
          ),
        ).render(<MarkdownBlockNode>[runBlock, trailingHtml]);
        expect(
          trailingOverflows,
          contains('<div align="CENTER" data-raw="1">'),
        );
        expect(trailingOverflows, contains('&lt;b&gt;ok&lt;/b&gt;\n'));

        // (b) `maxHtmlBytes` below HTML slice length: HTML slices escape (no
        // live `<div` or `</div>`) while the Markdown part still renders.
        final String overflowOut = HtmlRenderer(
          options: const MarkdownOptions.github().copyWith(
            budgets: const MarkdownBudgets(maxHtmlBytes: 10),
          ),
        ).render(<MarkdownBlockNode>[runBlock]);
        expect(
          overflowOut,
          contains(
            '&lt;div align=&quot;CENTER&quot; data-raw=&quot;1&quot;&gt;',
          ),
        );
        expect(overflowOut, contains('&lt;/div&gt;'));
        expect(overflowOut, isNot(contains('<div')));
        expect(overflowOut, isNot(contains('</div>')));
        expect(
          overflowOut,
          contains('<p><strong>bold markdown text</strong></p>'),
        );
        expect(overflowOut, isNot(contains('**bold markdown text**')));

        // (c) `resolveHtml: false`: literal HTML slices are written verbatim
        // (preserving raw attributes/casing instead of AST-derived markup)
        // while the Markdown part still renders.
        final String unresolvedOut = const HtmlRenderer().render(
          <MarkdownBlockNode>[runBlock],
        );
        expect(unresolvedOut, contains('<div align="CENTER" data-raw="1">'));
        expect(unresolvedOut, isNot(contains('<div align="center">')));
        expect(
          unresolvedOut,
          contains('<p><strong>bold markdown text</strong></p>'),
        );
        expect(unresolvedOut, isNot(contains('**bold markdown text**')));

        // Shifted run blocks honour `HtmlRunAttachment.offsetDelta`.
        final HtmlBlockNode shiftedRun = runBlock.shiftSpan(25, 3);
        expect(
          HtmlRenderer(
            options: const MarkdownOptions.github().copyWith(
              budgets: const MarkdownBudgets(maxHtmlBytes: 10),
            ),
          ).render(<MarkdownBlockNode>[shiftedRun]),
          overflowOut,
        );
        expect(
          const HtmlRenderer().render(<MarkdownBlockNode>[shiftedRun]),
          unresolvedOut,
        );

        // Non-null `htmlBlockLiteralMapOf(block)` (as inside a blockquote)
        // maps source spans back to literal positions before slicing.
        const String quotedLiteral =
            '<div data-raw="1">\n\n**bold**\n\n</div>\n';
        final MarkdownDocument quotedMd = _parse(
          '**bold**\n',
          const MarkdownOptions.github(),
        );
        const List<int> quotedSegs = <int>[
          0,
          2,
          19,
          22,
          20,
          25,
          29,
          35,
          30,
          38,
        ];
        HtmlBlockNode quotedRun = createFrozenHtmlBlockNode(
          blockId: 'run-quoted',
          literal: quotedLiteral,
          span: const SourceSpan(
            startOffset: 0,
            endOffset: 45,
            startLine: 1,
            endLine: 5,
          ),
          literalMap: Int32List.fromList(quotedSegs),
          preResolved: ResolvedHtmlFragment(
            blocks: quotedMd.blocks,
            headingBindings: const <({HtmlElement element, List<int> path})>[],
            restOmitted: false,
          ),
        );
        quotedRun = attachHtmlRunAttachment(
          quotedRun,
          const HtmlRunAttachment(
            partToPath: <({SourceSpan span, List<int> path})>[
              (
                span: SourceSpan(
                  startOffset: 25,
                  endOffset: 33,
                  startLine: 3,
                  endLine: 3,
                ),
                path: <int>[0],
              ),
            ],
          ),
        );
        final String quotedOverflow = HtmlRenderer(
          options: const MarkdownOptions.github().copyWith(
            budgets: const MarkdownBudgets(maxHtmlBytes: 10),
          ),
        ).render(<MarkdownBlockNode>[quotedRun]);
        expect(quotedOverflow, contains('&lt;div data-raw=&quot;1&quot;&gt;'));
        expect(quotedOverflow, contains('<p><strong>bold</strong></p>'));
        expect(quotedOverflow, isNot(contains('<div')));
        expect(quotedOverflow, isNot(contains('**bold**')));
      },
    );

    // Mutations: leave the run's HTML slice without its line feed where
    // the output budget stops the run, or count a part the budget refused
    // as a block that wrote its line feed (each red: the marker joins the
    // slice's line).
    test('a run the output budget stops after an HTML slice ends its line', () {
      const String literal = '<div data-raw="1">**bold**</div>\n';
      final MarkdownDocument part = _parse(
        '**bold**\n',
        const MarkdownOptions.github(),
      );
      HtmlBlockNode run = createFrozenHtmlBlockNode(
        blockId: 'run-cut',
        literal: literal,
        span: const SourceSpan(
          startOffset: 0,
          endOffset: 33,
          startLine: 1,
          endLine: 1,
        ),
        literalMap: null,
        preResolved: ResolvedHtmlFragment(
          blocks: part.blocks,
          headingBindings: const <({HtmlElement element, List<int> path})>[],
          restOmitted: false,
        ),
      );
      run = attachHtmlRunAttachment(
        run,
        const HtmlRunAttachment(
          partToPath: <({SourceSpan span, List<int> path})>[
            (
              span: SourceSpan(
                startOffset: 18,
                endOffset: 26,
                startLine: 1,
                endLine: 1,
              ),
              path: <int>[0],
            ),
          ],
        ),
      );
      for (final MarkdownOptions base in const <MarkdownOptions>[
        MarkdownOptions.github(),
        MarkdownOptions(),
      ]) {
        final MarkdownHtmlResult cut = HtmlRenderer(
          options: base.copyWith(
            budgets: const MarkdownBudgets(maxOutputBytes: 4),
          ),
        ).renderWithResult(<MarkdownBlockNode>[run]);
        expect(cut.truncated, isTrue);
        expect(
          cut.html,
          '<div data-raw="1">\n'
          '<p class="markdown-omitted">'
          '\u2026 the rest of the document is omitted</p>\n',
        );
      }
    });
  });

  group('DetailsBlockNode AST export without summary', () {
    // Mutation: omit `<summary>` in `HtmlRenderer`'s `DetailsBlockNode` arm
    // when `!rawDetailsHasSummaryElement(block)` under `options.resolveHtml`
    // (fails the `<summary>Details</summary>` expectation).
    test(
      'inserts detailsDefaultSummaryLabel under resolveHtml when no summary exists',
      () {
        for (final MarkdownOptions opts in const <MarkdownOptions>[
          MarkdownOptions.github(),
          MarkdownOptions.githubComment(),
        ]) {
          final MarkdownDocument doc = _parse(
            '<details>\n<p>body</p>\n</details>\n',
            opts,
          );
          final HtmlBlockNode htmlBlock = doc.blocks.single as HtmlBlockNode;
          final DetailsBlockNode details =
              htmlBlock.resolvedBlocks.single as DetailsBlockNode;
          expect(rawDetailsHasSummaryElement(details), isFalse);
          expect(details.summary, isEmpty);
          expect(details.summaryInlines, isEmpty);

          final String rendered = HtmlRenderer(
            options: opts,
          ).render(<MarkdownBlockNode>[details]);
          expect(
            rendered,
            '<details><summary>$detailsDefaultSummaryLabel</summary>\n'
            '<p>body</p>\n'
            '</details>\n',
          );
        }

        // Folded top-level `<details>` without `<summary>` also emits the
        // default summary label through the AST arm.
        final MarkdownDocument folded = _parse(
          '<details>\n\nbody\n\n</details>\n',
          const MarkdownOptions.github(),
        );
        expect(folded.blocks.single, isA<DetailsBlockNode>());
        expect(
          folded.toHtml(),
          '<details><summary>$detailsDefaultSummaryLabel</summary>\n'
          '<p>body</p>\n'
          '</details>\n',
        );

        // `<details id="d">` without `<summary>` prepends an `AnchorInlineNode`
        // into `summaryInlines`; routing through `detailsSummaryOf` still emits
        // `detailsDefaultSummaryLabel` next to the anchor.
        // Mutation: revert to checking `summaryInlines.isNotEmpty` instead of
        // `detailsSummaryOf` (drops `Details` next to the anchor).
        final MarkdownDocument anchoredDoc = _parse(
          '<details id="d">\n<p>body</p>\n</details>\n',
          const MarkdownOptions.github(),
        );
        final HtmlBlockNode anchoredHtml =
            anchoredDoc.blocks.single as HtmlBlockNode;
        final DetailsBlockNode anchoredDetails =
            anchoredHtml.resolvedBlocks.single as DetailsBlockNode;
        expect(rawDetailsHasSummaryElement(anchoredDetails), isFalse);
        expect(anchoredDetails.summaryInlines, isNotEmpty);
        final String anchoredRendered = const HtmlRenderer(
          options: MarkdownOptions.github(),
        ).render(<MarkdownBlockNode>[anchoredDetails]);
        expect(
          anchoredRendered,
          '<details><summary><a id="user-content-d"></a>'
          '$detailsDefaultSummaryLabel</summary>\n'
          '<p>body</p>\n'
          '</details>\n',
        );
      },
    );
  });
  group('the document stream in every parse', () {
    const List<MarkdownOptions> presets = <MarkdownOptions>[
      MarkdownOptions.github(),
      MarkdownOptions.githubComment(),
    ];

    // Mutation: close the open formatting element at the end of its HTML
    // block (the later blocks carry no wrapper).
    test('a <b> left open carries over every later block, the fence '
        'through its inherited context', () {
      const String source =
          '<b>\n\n# Head\n\n- item\n\n```\ncode\n```\n\n> quote\n\n'
          '| a |\n| - |\n| b |\n\nTail.\n';
      for (final MarkdownOptions options in presets) {
        final MarkdownDocument doc = _engine.parse(source, options: options);
        expect(doc.blocks, hasLength(6));
        for (final MarkdownBlockNode block in doc.blocks) {
          final HtmlInheritedContext? context = ast.htmlInheritedContextOf(
            block,
          );
          expect(context, isNotNull, reason: '${block.runtimeType}');
          expect(context!.wrappers.single.tagName, 'b');
        }
        expect(doc.blocks[2], isA<CodeBlockNode>());
        expect(documentRunIndex(doc).isEmpty, isFalse);
        expect(documentMarkdownLayer(doc).first, isA<HtmlBlockNode>());
      }
    });

    // The cell left open in the first item takes in the rest of the
    // document: cmark's `</p>` after the paragraph the table interrupted
    // finds no paragraph open in the cell and inserts an empty one, then
    // `inside`, the next item as a one-item list and `After list.` follow
    // in the cell. Mutations: end the run where the cell's item ends (red:
    // two items); drop the paragraph a stray `</p>` inserts (red: the cell
    // starts with `inside`).
    test('a cell left open in a list item takes in the rest of the '
        'document', () {
      const String source =
          '- item <table><tr><td>\n\n  inside\n\n- next item\n\nAfter list.\n';
      for (final MarkdownOptions options in presets) {
        final MarkdownDocument doc = _engine.parse(source, options: options);
        expect(doc.blocks, hasLength(1));
        final ListNode list = doc.blocks.single as ListNode;
        expect(list.items, hasLength(1));
        final List<MarkdownBlockNode> itemBlocks = list.items.single.children;
        expect(itemBlocks.first.toPlainText().trim(), 'item');
        final HtmlBlockNode table = itemBlocks.last as HtmlBlockNode;
        final TableNode grid = table.resolvedBlocks.single as TableNode;
        expect(grid.headers, isEmpty);
        final List<MarkdownBlockNode> cell = grid.rows.single.single.blocks;
        expect(cell, hasLength(4));
        expect(cell[0], isA<ParagraphNode>());
        expect(cell[0].toPlainText(), isEmpty);
        expect(cell[1].toPlainText(), 'inside');
        final ListNode nested = cell[2] as ListNode;
        expect(nested.items.single.toPlainText().trim(), 'next item');
        expect(cell[3].toPlainText(), 'After list.');
        expect(doc.toHtml(), contains('<td><p></p>\n<p>inside</p>'));
      }
    });

    // Mutation: keep cmark's own end tag when a raw end tag closed its
    // container (the quote then holds `still`).
    test('a raw </blockquote> closes the quote: still follows at the top '
        'level', () {
      const String source = '> q\n> </blockquote>\n> still\n\nafter\n';
      for (final MarkdownOptions options in presets) {
        final MarkdownDocument doc = _engine.parse(source, options: options);
        final BlockQuoteNode quote = doc.blocks.first as BlockQuoteNode;
        expect(quote.toPlainText().trim(), 'q');
        expect(doc.blocks[1].toPlainText(), contains('still'));
      }
    });

    // `- <b>x` then `- y`: the `<b>` reconstructed inside the list takes the
    // second item in, so the list keeps two items numbered 1 and 2, the
    // second one bold, and `After list.` after it is bold too; the export
    // writes the `<b>` once around the second item. Mutation: give a
    // Markdown part a run rebuilds under a wrapper no inherited context
    // (red: the second item and `After list.` are not bold).
    test('a bare <li> under an open <b> joins the list as its second '
        'item', () {
      for (final (String marker, String tag) in <(String, String)>[
        ('-', 'ul'),
        ('1.', 'ol'),
      ]) {
        final String second = marker == '-' ? '-' : '2.';
        final String source = '$marker <b>x\n$second y\n\nAfter list.\n';
        for (final MarkdownOptions options in presets) {
          final MarkdownDocument doc = _engine.parse(source, options: options);
          expect(doc.blocks, hasLength(2), reason: source);
          final ListNode list = doc.blocks.first as ListNode;
          expect(list.ordered, tag == 'ol');
          expect(list.start, 1);
          expect(list.items, hasLength(2));
          expect(
            ast.htmlInheritedContextOf(list.items[0].children.single),
            isNull,
          );
          expect(
            ast
                .htmlInheritedContextOf(list.items[1].children.single)!
                .wrappers
                .single
                .tagName,
            'b',
          );
          final MarkdownBlockNode after = doc.blocks.last;
          expect(after.toPlainText(), 'After list.');
          expect(
            ast.htmlInheritedContextOf(after)!.wrappers.single.tagName,
            'b',
          );
          final String html = doc.toHtml();
          expect(html, startsWith('<$tag>\n<li><b>x</b></li><b>\n<li>y</li>'));
          expect(html, contains('</b></$tag><b>\n<p>After list.</p>'));
          expect('<li>'.allMatches(html), hasLength(2));
          expect(html, isNot(contains('<strong>')));
        }
      }
    });

    // A `<div>` with attributes across blank lines is mapped from its tree,
    // so the export writes its start tag as the source has it, once.
    // Mutation: export a mapped aligned block through the AST arm (red: the
    // title and lang attributes are lost).
    test('a div with attributes across blank lines exports them in source '
        'order, once', () {
      const String source =
          '<div title="t" dir="rtl" lang="ar">\n\nx\n\n</div>\n';
      for (final MarkdownOptions options in <MarkdownOptions>[
        ...presets,
        const MarkdownOptions.github().copyWith(alignedBlocks: false),
      ]) {
        final MarkdownDocument doc = _engine.parse(source, options: options);
        expect(doc.blocks.single, isA<AlignedBlockNode>());
        final String html = doc.toHtml();
        expect(html, startsWith('<div title="t" dir="rtl" lang="ar">\n'));
        expect('dir='.allMatches(html), hasLength(1));
        expect('title='.allMatches(html), hasLength(1));
        expect('lang='.allMatches(html), hasLength(1));
      }
    });

    // Mutation: run the fold when resolveHtml is false.
    test('MarkdownOptions() keeps one layer and the 0.2.1 container '
        'fold', () {
      const String source = '<div align="center">\n\na\n\n</div>\n\n<b>\n\nx\n';
      final MarkdownDocument doc = _engine.parse(source);
      expect(documentRunIndex(doc).isEmpty, isTrue);
      expect(identical(documentMarkdownLayer(doc), doc.blocks), isTrue);
      expect(doc.blocks.first, isA<AlignedBlockNode>());
      expect(doc.blocks.last, isA<ParagraphNode>());
      expect(ast.htmlInheritedContextOf(doc.blocks.last), isNull);
    });

    // Mutations: return the section's path without its containers; read
    // `blocks.last` only for the section.
    test('an unclosed <div> takes the footnote section in, and line lookup '
        'reaches a definition through it', () {
      const String source =
          '<div>\n\nText with a note.[^1]\n\nMore text.\n\n[^1]: The note.\n';
      for (final MarkdownOptions options in presets) {
        final MarkdownDocument doc = _engine.parse(source, options: options);
        expect(doc.blocks, hasLength(1));
        final AlignedBlockNode div = doc.blocks.single as AlignedBlockNode;
        final ({
          FootnoteSectionNode section,
          List<MarkdownBlockNode> containers,
        })?
        found = ast.footnoteSectionOf(doc.blocks);
        expect(found, isNotNull);
        expect(found!.containers.single.blockId, div.blockId);
        final List<MarkdownBlockNode> path = doc.blockPathAtLine(7);
        expect(path.first.blockId, div.blockId);
        expect(path.whereType<FootnoteSectionNode>(), hasLength(1));
        expect(path.whereType<FootnoteDefinitionNode>(), hasLength(1));
      }
    });

    // Mutations: skip the write-back of reconciled fold nodes into the
    // stored Markdown layer; index the fold layer with the Markdown-layer
    // masks.
    test('an edit to a document holding a run equals a full parse, and the '
        'two layers keep sharing the nodes outside every run', () {
      const List<(String, String)> edits = <(String, String)>[
        (
          'Lead.\n\n<div>\n\none\n\ntwo\n\nthree\n\n</div>\n\nTail.[^1]\n\n[^1]: n\n',
          'Lead!\n\n<div>\n\none\n\ntwo\n\nthree\n\n</div>\n\nTail.[^1]\n\n[^1]: n\n',
        ),
        (
          'Lead.\n\n<details><summary>s</summary>x</details><p>y</p>\n\nTail.[^1]\n\n[^1]: n\n',
          'Lead.\n\n<details><summary>s</summary>x</details><p>y</p>\n\nTail!.[^1]\n\n[^1]: n\n',
        ),
        ('<b>\n\none\n\ntwo\n\nthree\n', '<b>\n\none\n\nTWO\n\nthree\n'),
      ];
      for (final MarkdownOptions options in presets) {
        // A paragraph inserted before a run takes a fresh id from the window
        // reconcile; the Markdown layer holds that node too.
        const String body =
            'Lead.\n\n<div>\n\none\n\ntwo\n\n</div>\n\nTail.[^1]\n\n[^1]: n\n';
        final MarkdownDocument plain = _engine.parse(body, options: options);
        final MarkdownDocument inserted = _incremental
            .parseIncremental('New.\n\n$body', previousDocument: plain)
            .document;
        expect(
          identical(documentMarkdownLayer(inserted)[0], inserted.blocks[0]),
          isTrue,
        );
        expect(
          identical(documentMarkdownLayer(inserted)[1], inserted.blocks[1]),
          isTrue,
        );
        for (final (String before, String after) in edits) {
          final MarkdownDocument first = _engine.parse(
            before,
            options: options,
          );
          final IncrementalParseResult result = _incremental.parseIncremental(
            after,
            previousDocument: first,
          );
          final MarkdownDocument full = _engine.parse(after, options: options);
          expect(result.document.toHtml(), full.toHtml(), reason: after);
          expect(
            result.document.toPlainText(style: MarkdownTextStyle.rendered),
            full.toPlainText(style: MarkdownTextStyle.rendered),
          );
          expect(
            result.document.blocks.first.blockId,
            first.blocks.first.blockId,
          );
          final List<MarkdownBlockNode> layer = documentMarkdownLayer(
            result.document,
          );
          if (layer.first is ParagraphNode) {
            expect(
              identical(layer.first, result.document.blocks.first),
              isTrue,
            );
          }
          // A second edit reads the written-back layer.
          final IncrementalParseResult again = _incremental.parseIncremental(
            before,
            previousDocument: result.document,
          );
          expect(again.document.toHtml(), first.toHtml());
          expect(
            again.document.blocks.first.blockId,
            first.blocks.first.blockId,
          );
        }
      }
    });
  });
}
