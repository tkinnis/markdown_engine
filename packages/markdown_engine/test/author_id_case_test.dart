import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/ast.dart'
    show rawAlignedAnchorId, rawLinkAnchorId, rawLinkAnchorName;
import 'package:markdown_engine/src/security.dart'
    show githubAuthorIdOf, isGithubAllowedHtmlAttr, lowercasesAuthorIds;
import 'package:test/test.dart';

import 'support/html_block_shape.dart';

const MarkdownEngine engine = MarkdownEngine();

/// The two presets that name anchors as GitHub does.
const Map<String, MarkdownOptions> githubPresets = <String, MarkdownOptions>{
  'github': MarkdownOptions.github(),
  'githubComment': MarkdownOptions.githubComment(),
};

/// Option sets that resolve raw HTML but keep the engine's slug style, so
/// an author id keeps its case.
const Map<String, MarkdownOptions> caseKeepingResolvers =
    <String, MarkdownOptions>{
      'MarkdownOptions(resolveHtml: true)': MarkdownOptions(resolveHtml: true),
      'commonMark(resolveHtml: true)': MarkdownOptions.commonMark(
        resolveHtml: true,
      ),
      'gfm(resolveHtml: true)': MarkdownOptions.gfm(resolveHtml: true),
      'extended(resolveHtml: true)': MarkdownOptions.extended(
        resolveHtml: true,
      ),
    };

/// Distinct-case anchors and a Markdown link to the first, as the corpus
/// fixture of the same name holds them.
const String navAnchorCase =
    '<p><a id="Setup"></a>Uppercase anchor target.</p>\n'
    '\n'
    '<p><a id="setup"></a>Lowercase anchor target.</p>\n'
    '\n'
    'Jump to [exact case](#Setup).\n';

/// Author `id` and `name` values in raw HTML of several element kinds.
const String idNameCase =
    '<a name="Setup"></a>\n'
    '\n'
    '<a id="Setup"></a>\n'
    '\n'
    '<div id="MixedCase">d</div>\n'
    '\n'
    '<h2 id="Title">Title</h2>\n'
    '\n'
    '<span id="Ab">s</span>\n'
    '\n'
    '[x](#Setup)\n'
    '\n'
    '[y](#setup)\n';

/// GitHub's comment rendering of [idNameCase].
const String idNameCaseGithub =
    '<p><a name="user-content-setup"></a></p>\n'
    '<p><a id="user-content-setup"></a></p>\n'
    '<div id="user-content-mixedcase">d</div>\n'
    '<h2 id="user-content-title">Title</h2>\n'
    '<p><span id="user-content-ab">s</span></p>\n'
    '<p><a href="#Setup">x</a></p>\n'
    '<p><a href="#setup">y</a></p>';

/// Author ids whose lowercase form needs more than ASCII case mapping.
const String idUnicode =
    '<a id="ÉTÉ"></a>\n'
    '\n'
    '<a name="ÉTÉ"></a>\n'
    '\n'
    '<div id="ÀÇÑ ΣΑΣ İI">d</div>\n'
    '\n'
    '<span id="Straße">s</span>\n'
    '\n'
    '[x](#ÉTÉ)\n'
    '\n'
    '[y](#été)\n';

/// GitHub's comment rendering of [idUnicode]: `İ` gives `i` followed by
/// U+0307, `Σ` gives `σ` in every position, and `ß` stays.
const String idUnicodeGithub =
    '<p><a id="user-content-été"></a></p>\n'
    '<p><a name="user-content-été"></a></p>\n'
    '<div id="user-content-àçñ σασ i̇i">d</div>\n'
    '<p><span id="user-content-straße">s</span></p>\n'
    '<p><a href="#%C3%89T%C3%89">x</a></p>\n'
    '<p><a href="#%C3%A9t%C3%A9">y</a></p>';

/// An `<a name="Setup">` inside a resolved HTML block, alone, inside a
/// `<div>` and on a link, each read by the converter of resolved HTML
/// blocks.
const List<String> blockNames = <String>[
  '<p><a name="Setup"></a>x</p>\n',
  '<div><a name="Setup"></a>x</div>\n',
  '<p><a href="#x" name="Setup">l</a></p>\n',
];

/// A raw heading whose author id differs from the slug of its text.
const String rawHeading = '<h2 id="Intro">Title</h2>\n';

/// Every heading of [document], resolved HTML blocks included, in document
/// order.
List<HeadingNode> headingsOf(MarkdownDocument document) {
  final List<HeadingNode> out = <HeadingNode>[];
  void blocks(List<MarkdownBlockNode> nodes) {
    for (final MarkdownBlockNode b in nodes) {
      switch (b) {
        case HeadingNode():
          out.add(b);
        case HtmlBlockNode():
          blocks(b.resolvedBlocks);
        default:
          break;
      }
    }
  }

  blocks(document.blocks);
  return out;
}

/// Every anchor id and name the AST of [document] records, in document
/// order: inline anchors, anchors on links, aligned-block anchors and the
/// anchors of resolved HTML blocks.
List<String> anchorsOf(MarkdownDocument document) {
  final List<String> out = <String>[];
  void inlines(List<MarkdownInlineNode> nodes) {
    for (final MarkdownInlineNode n in nodes) {
      switch (n) {
        case AnchorInlineNode():
          out.add(n.id);
          final String? name = n.name;
          if (name != null && name != n.id) {
            out.add(name);
          }
          inlines(n.children);
        case LinkNode():
          final String? id = rawLinkAnchorId(n);
          final String? name = rawLinkAnchorName(n);
          if (id != null) {
            out.add(id);
          }
          if (name != null && name != id) {
            out.add(name);
          }
          inlines(n.children);
        case EmphasisNode(:final List<MarkdownInlineNode> children):
          inlines(children);
        case StrongNode(:final List<MarkdownInlineNode> children):
          inlines(children);
        default:
          break;
      }
    }
  }

  void blocks(List<MarkdownBlockNode> nodes) {
    for (final MarkdownBlockNode b in nodes) {
      switch (b) {
        case ParagraphNode():
          inlines(b.children);
        case HtmlBlockNode():
          blocks(b.resolvedBlocks);
        case AlignedBlockNode():
          final String? id = rawAlignedAnchorId(b);
          if (id != null) {
            out.add(id);
          }
          blocks(b.children);
        default:
          break;
      }
    }
  }

  blocks(document.blocks);
  return out;
}

/// The values of every [attribute] attribute in [html], in order.
List<String> attributeValues(String html, String attribute) => <String>[
  for (final RegExpMatch m in RegExp(
    '\\s$attribute="([^"]*)"',
  ).allMatches(html))
    m.group(1)!,
];

void main() {
  group('githubAuthorIdOf', () {
    // Mutation: lowercase with `String.toLowerCase` alone (`İ` gives `i` on
    // the VM, and `ΟΔΟΣ` gives `οδος` on the web).
    test('lowercases with full Unicode case mapping, the same on every '
        'platform', () {
      expect(githubAuthorIdOf('Setup', lowercase: true), 'setup');
      expect(githubAuthorIdOf('ÉTÉ', lowercase: true), 'été');
      expect(githubAuthorIdOf('İ', lowercase: true), 'i̇');
      expect(githubAuthorIdOf('İI', lowercase: true), 'i̇i');
      expect(githubAuthorIdOf('Straße', lowercase: true), 'straße');
      expect(githubAuthorIdOf('ÀÇÑ ΣΑΣ İI', lowercase: true), 'àçñ σασ i̇i');
      expect(githubAuthorIdOf('ΟΔΟΣ', lowercase: true), 'οδοσ');
      expect(githubAuthorIdOf('ΣΑΣ.', lowercase: true), 'σασ.');
      expect(githubAuthorIdOf('a b', lowercase: true), 'a b');
    });

    // Mutation: lowercase whatever `lowercase` says.
    test('keeps the case without lowercase', () {
      expect(githubAuthorIdOf('Setup', lowercase: false), 'Setup');
      expect(githubAuthorIdOf('İ', lowercase: false), 'İ');
      expect(githubAuthorIdOf('ΟΔΟΣ', lowercase: false), 'ΟΔΟΣ');
    });

    // Mutation: trim with `String.trim` (the no-break space goes), or skip
    // the control-character pass.
    test('trims ASCII whitespace and replaces control characters, decoding '
        'nothing', () {
      for (final bool lowercase in <bool>[true, false]) {
        expect(
          githubAuthorIdOf(' \t\n\f\rAb \r\n', lowercase: lowercase),
          lowercase ? 'ab' : 'Ab',
        );
        expect(githubAuthorIdOf(' x ', lowercase: lowercase), ' x ');
        expect(githubAuthorIdOf('a\u0001b', lowercase: lowercase), 'a�b');
        expect(githubAuthorIdOf('a\tb', lowercase: lowercase), 'a\tb');
        expect(githubAuthorIdOf('&amp;lt;', lowercase: lowercase), '&amp;lt;');
        expect(githubAuthorIdOf('  ', lowercase: lowercase), '');
      }
    });
  });

  group('lowercasesAuthorIds', () {
    // Mutations: key the lowercasing on `resolveHtml` alone; on the slug
    // style alone (lowercasing under `resolveHtml: false`).
    test('holds for resolveHtml with the GitHub slug style only', () {
      final Map<String, (MarkdownOptions, bool)> cases =
          <String, (MarkdownOptions, bool)>{
            'MarkdownOptions()': (const MarkdownOptions(), false),
            'commonMark()': (const MarkdownOptions.commonMark(), false),
            'gfm()': (const MarkdownOptions.gfm(), false),
            'extended()': (const MarkdownOptions.extended(), false),
            for (final MapEntry<String, MarkdownOptions> e
                in caseKeepingResolvers.entries)
              e.key: (e.value, false),
            'github()': (const MarkdownOptions.github(), true),
            'githubComment()': (const MarkdownOptions.githubComment(), true),
            'github() without resolveHtml': (
              const MarkdownOptions.github().copyWith(resolveHtml: false),
              false,
            ),
            'githubComment() without resolveHtml': (
              const MarkdownOptions.githubComment().copyWith(
                resolveHtml: false,
              ),
              false,
            ),
            'github() with the engine slug style': (
              const MarkdownOptions.github().copyWith(
                headingSlugStyle: MarkdownSlugStyle.engine,
              ),
              false,
            ),
            'MarkdownOptions(headingSlugStyle: github)': (
              const MarkdownOptions(headingSlugStyle: MarkdownSlugStyle.github),
              false,
            ),
            'MarkdownOptions(resolveHtml: true, headingSlugStyle: github)': (
              const MarkdownOptions(
                resolveHtml: true,
                headingSlugStyle: MarkdownSlugStyle.github,
              ),
              true,
            ),
          };
      cases.forEach((String name, (MarkdownOptions, bool) c) {
        expect(lowercasesAuthorIds(c.$1), c.$2, reason: name);
      });
    });
  });

  group('the GitHub presets lowercase author ids', () {
    githubPresets.forEach((String preset, MarkdownOptions options) {
      group(preset, () {
        // Mutations: lowercase only in the export (the AST's anchors stay
        // `Setup`); key the lowercasing on anything the preset does not set.
        test('two anchors differing in case are one id in the AST and the '
            'export, and the Markdown link keeps its case', () {
          final MarkdownDocument doc = engine.parse(
            navAnchorCase,
            options: options,
          );
          expect(anchorsOf(doc), <String>['setup', 'setup']);
          final String html = doc.toHtml();
          expect(attributeValues(html, 'id'), <String>[
            'user-content-setup',
            'user-content-setup',
          ]);
          expect(attributeValues(html, 'href'), <String>['#Setup']);
        });

        // Mutations: keep `name`'s case; lowercase only in the export; skip
        // the export's id branch for `div` or the inline `span` writer.
        test('id and name on every element kind are lowercased, equal to '
            "GitHub's rendering", () {
          final MarkdownDocument doc = engine.parse(
            idNameCase,
            options: options,
          );
          expect(anchorsOf(doc), <String>['setup', 'setup', 'mixedcase', 'ab']);
          final String html = doc.toHtml();
          expect(html.trim(), idNameCaseGithub);
        });

        // Mutation: lowercase with `String.toLowerCase` alone.
        test('lowercasing is full Unicode, equal to GitHub\'s rendering', () {
          final MarkdownDocument doc = engine.parse(
            idUnicode,
            options: options,
          );
          expect(anchorsOf(doc), <String>[
            'été',
            'été',
            'àçñ σασ i̇i',
            'straße',
          ]);
          expect(doc.toHtml().trim(), idUnicodeGithub);
          final MarkdownDocument sigma = engine.parse(
            '<a id="ΟΔΟΣ"></a>\n',
            options: options,
          );
          expect(anchorsOf(sigma), <String>['οδοσ']);
          expect(attributeValues(sigma.toHtml(), 'id'), <String>[
            'user-content-οδοσ',
          ]);
        });

        // Mutation: lowercase `name` with `trim` and a case map that also
        // turns the space into a hyphen.
        test('a name keeps its space', () {
          final MarkdownDocument doc = engine.parse(
            '<a name="A b">space name</a>\n',
            options: options,
          );
          expect(anchorsOf(doc), <String>['a b']);
          expect(attributeValues(doc.toHtml(), 'name'), <String>[
            'user-content-a b',
          ]);
        });

        // Mutation: keep `name`'s case in the converter's attribute reader,
        // which records the anchor `Setup` while the export writes
        // `user-content-setup`.
        test('a name inside a resolved HTML block is lowercased in the AST '
            'and the export', () {
          for (final String source in blockNames) {
            final MarkdownDocument doc = engine.parse(source, options: options);
            expect(anchorsOf(doc), <String>['setup'], reason: source);
            expect(attributeValues(doc.toHtml(), 'name'), <String>[
              'user-content-setup',
            ], reason: source);
          }
        });

        // Mutation: read a raw heading's `id` as written, which keeps the
        // heading's explicit id `Intro` while GitHub writes
        // `user-content-intro`.
        test("a raw heading's author id is lowercased", () {
          final MarkdownDocument doc = engine.parse(
            rawHeading,
            options: options,
          );
          final HeadingNode h = headingsOf(doc).single;
          expect(h.explicitId, 'intro');
          expect(h.slug, 'intro');
          expect(attributeValues(doc.toHtml(), 'id'), <String>[
            'user-content-intro',
          ]);
        });

        // Mutations: read the raw attribute at the block parser's `div` or
        // `center` id, or at a kept phrasing tag's anchor.
        test('aligned blocks and phrasing anchors read the lowercased id', () {
          final MarkdownDocument aligned = engine.parse(
            '<div align="center" id="Hero">\n\nHero\n\n</div>\n',
            options: options,
          );
          expect(anchorsOf(aligned), <String>['hero']);
          expect(attributeValues(aligned.toHtml(), 'id'), <String>[
            'user-content-hero',
          ]);
          final MarkdownOptions engineSet = options.copyWith(
            htmlTagSet: MarkdownHtmlTagSet.engine,
          );
          final MarkdownDocument center = engine.parse(
            '<center id="Mid">\n\nMid\n\n</center>\n',
            options: engineSet,
          );
          expect(anchorsOf(center), <String>['mid']);
          final MarkdownDocument small = engine.parse(
            'Marked <small id="Here">here</small>.\n',
            options: engineSet,
          );
          expect(anchorsOf(small), <String>['here']);
          final MarkdownDocument blockSmall = engine.parse(
            '<p>Marked <small id="Here">here</small>.</p>\n',
            options: engineSet,
          );
          expect(anchorsOf(blockSmall), <String>['here']);
          for (final MarkdownOptions set in <MarkdownOptions>[
            options,
            engineSet,
          ]) {
            final MarkdownDocument mark = engine.parse(
              'Marked <mark id="Here">here</mark>.\n',
              options: set,
            );
            expect(anchorsOf(mark), <String>['here']);
            expect(attributeValues(mark.toHtml(), 'id'), <String>[
              'user-content-here',
            ]);
            final MarkdownDocument blockMark = engine.parse(
              '<p>Marked <mark id="Here">here</mark>.</p>\n',
              options: set,
            );
            expect(anchorsOf(blockMark), <String>['here']);
          }
        });
      });
    });
  });

  group('a form feed is whitespace inside an inline raw tag', () {
    // Mutation: drop U+000C from the HTML whitespace set the inline raw-tag
    // recognizer reads, which leaves each tag below as escaped literal text.
    test('under MarkdownOptions() the tags stay HTML', () {
      final MarkdownDocument anchor = engine.parse('x <a\fid="Setup">t</a>\n');
      final ParagraphNode p = anchor.blocks.single as ParagraphNode;
      expect(
        p.children.whereType<RawHtmlInlineNode>().map((n) => n.html),
        <String>['<a\fid="Setup">', '</a>'],
      );
      final MarkdownDocument image = engine.parse(
        'x <img src="a.png"\falt="b">\n',
      );
      final ParagraphNode q = image.blocks.single as ParagraphNode;
      final ImageNode img = q.children.whereType<ImageNode>().single;
      expect(img.destination, 'a.png');
      expect(image.toHtml().trim(), '<p>x <img src="a.png" alt="b" /></p>');
    });

    githubPresets.forEach((String preset, MarkdownOptions options) {
      // Same mutation; under the GitHub presets the tags resolve, so the
      // anchor reads `setup` and the image writes its `alt`.
      test('under $preset the tags resolve, the anchor reading setup', () {
        final MarkdownDocument anchor = engine.parse(
          'x <a\fid="Setup">t</a>\n',
          options: options,
        );
        expect(anchorsOf(anchor), <String>['setup']);
        expect(
          anchor.toHtml().trim(),
          '<p>x <a id="user-content-setup">t</a></p>',
        );
        final String image = engine
            .parse('x <img src="a.png"\falt="b">\n', options: options)
            .toHtml();
        expect(image, isNot(contains('&lt;img')));
        expect(attributeValues(image, 'alt'), <String>['b']);
      });
    });

    // Mutation: leave U+000C out of the whitespace `<br>` recognition
    // reads, which keeps `<br\f>` a tag rather than a line break.
    test('a <br> with a form feed before its end is a line break', () {
      for (final MarkdownOptions options in <MarkdownOptions>[
        const MarkdownOptions(),
        ...githubPresets.values,
      ]) {
        for (final String source in <String>['a<br\f>b\n', 'a<br\f/>b\n']) {
          final ParagraphNode p =
              engine.parse(source, options: options).blocks.single
                  as ParagraphNode;
          expect(
            p.children.whereType<InlineBreakNode>(),
            hasLength(1),
            reason: source,
          );
        }
      }
    });
  });

  group('every other option set keeps an author id\'s case', () {
    // Mutation: lowercase under `resolveHtml: false`.
    test('MarkdownOptions() keeps Setup and setup apart', () {
      final String html = engine
          .parse(navAnchorCase, options: const MarkdownOptions())
          .toHtml();
      expect(attributeValues(html, 'id'), <String>['Setup', 'setup']);
      final String github = engine
          .parse(
            navAnchorCase,
            options: const MarkdownOptions.github().copyWith(
              resolveHtml: false,
            ),
          )
          .toHtml();
      expect(attributeValues(github, 'id'), <String>['Setup', 'setup']);
    });

    caseKeepingResolvers.forEach((String name, MarkdownOptions options) {
      // Mutation: key the lowercasing on `resolveHtml` alone.
      test('$name keeps Setup and setup apart in the AST and the export', () {
        final MarkdownDocument doc = engine.parse(
          navAnchorCase,
          options: options,
        );
        expect(anchorsOf(doc), <String>['Setup', 'setup']);
        expect(attributeValues(doc.toHtml(), 'id'), <String>[
          'user-content-Setup',
          'user-content-setup',
        ]);
        final MarkdownDocument named = engine.parse(
          '<a name="Setup"></a>\n\n<div id="MixedCase">d</div>\n',
          options: options,
        );
        expect(anchorsOf(named), <String>['Setup', 'MixedCase']);
        final String html = named.toHtml();
        expect(attributeValues(html, 'name'), <String>['user-content-Setup']);
        expect(attributeValues(html, 'id'), <String>['user-content-MixedCase']);
        final MarkdownDocument aligned = engine.parse(
          '<div align="center" id="Hero">\n\nHero\n\n</div>\n',
          options: options,
        );
        expect(anchorsOf(aligned), <String>['Hero']);
        for (final String source in blockNames) {
          final MarkdownDocument block = engine.parse(source, options: options);
          expect(anchorsOf(block), <String>['Setup'], reason: source);
          expect(attributeValues(block.toHtml(), 'name'), <String>[
            'user-content-Setup',
          ], reason: source);
        }
        final MarkdownDocument heading = engine.parse(
          rawHeading,
          options: options,
        );
        final HeadingNode h = headingsOf(heading).single;
        expect(h.explicitId, 'Intro');
        expect(h.slug, 'Intro');
        expect(attributeValues(heading.toHtml(), 'id'), <String>[
          'user-content-Intro',
        ]);
      });
    });
  });

  group('name on every element', () {
    // GitHub's sanitizer keeps `name` on every element. Mutation: keep
    // `name` on `a` only.
    test('the allowlist keeps name on a div', () {
      expect(isGithubAllowedHtmlAttr('div', 'name'), isTrue);
      expect(isGithubAllowedHtmlAttr('a', 'name'), isTrue);
    });

    githubPresets.forEach((String preset, MarkdownOptions options) {
      // Mutations: keep `name` on `a` only (the `div` loses it); prefix
      // `name` on `a` only in the export (the `div` writes `Setup`).
      test('$preset: a div name is written converted and prefixed', () {
        final String html = engine
            .parse('<div name="Setup">t</div>\n', options: options)
            .toHtml();
        expect(attributeValues(html, 'name'), <String>['user-content-setup']);
      });

      // A browser's fragment lookup reads `name` on `a` alone. Mutation:
      // record an anchor for `name` on every element (the `div` records
      // `x`).
      test('$preset: the view records an anchor for name on a only', () {
        expect(
          anchorsOf(engine.parse('<div name="x">t</div>\n', options: options)),
          isEmpty,
        );
        expect(
          anchorsOf(engine.parse('<a name="x"></a>\n', options: options)),
          <String>['x'],
        );
      });

      // An `a` holding block content is read by the block readers: the
      // top-level reader, at the top of the block and inside a `div`, and
      // the container reader, inside a `blockquote` or a list item, whose
      // anchors the shape shows. Mutations: read only the `id` of such an
      // `a` at either reader (drop `?? _extractCleanName`), which records
      // no anchor.
      test('$preset: an a name around block content records the anchor', () {
        for (final String source in <String>[
          '<a name="Setup">\n<div>t</div>\n</a>\n',
          '<div><a name="Setup"><div>t</div></a></div>\n',
          '<div><a name="Setup"><p>t</p></a></div>\n',
        ]) {
          expect(anchorsOf(engine.parse(source, options: options)), <String>[
            'setup',
          ], reason: source);
        }
        expect(
          resolvedShapeOf(
            '<blockquote><a name="Setup"><div>t</div></a></blockquote>\n',
            options,
          ),
          <String>['Quote[Div[P(<a id="setup"></a>t)]]'],
        );
        expect(
          resolvedShapeOf(
            '<ul><li><a name="Setup"><p>t</p></a></li></ul>\n',
            options,
          ),
          <String>['List[P(<a id="setup"></a>t)]'],
        );
        for (final String source in <String>[
          '<div name="x"><div>t</div></div>\n',
          '<div><div name="x"><div>t</div></div></div>\n',
        ]) {
          expect(
            anchorsOf(engine.parse(source, options: options)),
            isEmpty,
            reason: source,
          );
        }
        expect(
          resolvedShapeOf(
            '<blockquote><div name="x"><div>t</div></div></blockquote>\n',
            options,
          ),
          <String>['Quote[Div[Div[P(t)]]]'],
        );
      });
    });
  });
}
