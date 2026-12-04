import 'dart:convert';
import 'dart:io';

import 'package:markdown_engine/markdown_engine.dart';
import 'package:test/test.dart';

import '../../../tool/src/github_html_normalizer.dart';

const MarkdownEngine _engine = MarkdownEngine();
const IncrementalMarkdownParser _incremental = IncrementalMarkdownParser();

String _root() {
  if (File('corpus/github/manifest.json').existsSync()) {
    return Directory.current.path;
  }
  return Directory.current.parent.parent.path;
}

String _read(String relative) =>
    File('${_root()}/$relative').readAsStringSync();

String _github(String name) => _read('corpus/github/inputs/$name.md');

List<String> _corpusSources() {
  final List<String> out = <String>[];
  for (final String dir in <String>[
    'corpus/extensions',
    'corpus/security',
    'corpus/github/inputs',
  ]) {
    final List<File> files =
        Directory('${_root()}/$dir')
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
      jsonDecode(_read('corpus/spec/commonmark_0.31.2.json')) as List<dynamic>;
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
          _read('corpus/github/expected/html-headings-anchors-and-dedup.html'),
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
      // Inline ids carry the parse-time segment, which the prefix replaces.
      expect(out, contains('<span id="doc-x">'));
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
      expect(out, contains('>a</a>'));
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
        final File f = File('${_root()}/corpus/github/inputs/$name.md');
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
}
