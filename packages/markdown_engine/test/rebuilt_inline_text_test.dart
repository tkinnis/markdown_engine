import 'package:markdown_engine/markdown_engine.dart';
import 'package:test/test.dart';

/// Under `resolveHtml`, a block whose raw tags reach past it is rebuilt from
/// the document's HTML tree. Its text reads emoji, smart punctuation,
/// abbreviations and autolinks as the same text does in a block that is not
/// rebuilt.
void main() {
  const MarkdownOptions github = MarkdownOptions.github();
  final MarkdownOptions extended = github.copyWith(
    definitionLists: true,
    smartPunctuation: true,
    abbreviations: true,
  );
  final Map<String, MarkdownOptions> presets = <String, MarkdownOptions>{
    'github': github,
    'githubComment': const MarkdownOptions.githubComment(),
    'extended': extended,
    'resolved': const MarkdownOptions(
      resolveHtml: true,
      definitionLists: true,
      gfmAutolinks: true,
      emoji: true,
      smartPunctuation: true,
      abbreviations: true,
    ),
  };

  void expectEverywhere(
    String source,
    String html, {
    MarkdownOptions? options,
  }) {
    final MarkdownOptions o = options ?? extended;
    expect(_html(source, o), html, reason: 'parse of ${_show(source)}');
    for (final int size in <int>[1, 3, 7]) {
      expect(
        _streamed(source, o, size),
        html,
        reason: 'stream of ${_show(source)} in chunks of $size',
      );
    }
    for (final int at in <int>[0, source.length ~/ 2, source.length - 1]) {
      expect(
        _edited(source, o, at),
        html,
        reason: 'edit of ${_show(source)} at $at',
      );
    }
  }

  const String abbreviation = '\n*[HTML]: Hyper\n';

  test('a paragraph whose raw tag stays open', () {
    expectEverywhere(
      'a <b>"q" :smile: -- HTML\n\n"z" :smile:\n$abbreviation',
      '<p>a <b>“q” 😄 – <abbr title="Hyper">HTML</abbr></b></p><b>\n'
          '<p>“z” 😄</p>\n</b>\n',
    );
  });

  test('a paragraph that closes an earlier tag', () {
    expectEverywhere(
      '<b>\n\na :smile: </b> z :smile: www.example.com\n',
      '<b>\n</b><p><b>a 😄 </b> z 😄 '
          '<a href="http://www.example.com">www.example.com</a></p>\n',
      options: github,
    );
  });

  test('text on both sides of the tag, inside emphasis and a link', () {
    expectEverywhere(
      '<b>\n\n**a :smile: "q" </b> z** :smile: HTML\n$abbreviation',
      '<b>\n</b><p><b><strong>a 😄 “q” </strong></b><strong> z</strong> 😄 '
          '<abbr title="Hyper">HTML</abbr></p>\n',
    );
    expectEverywhere(
      '<b>\n\n[a :smile: "q"](u) </b> "z"\n',
      '<b>\n</b><p><b><a href="u">a 😄 “q”</a> </b> “z”</p>\n',
    );
  });

  test('a list item and a heading', () {
    expectEverywhere(
      '- a <b>:smile:\n- c :smile:\n',
      '<ul>\n<li>a <b>😄</b></li><b>\n<li>c 😄</li>\n</b></ul><b>\n</b>\n',
      options: github,
    );
    for (final MarkdownOptions options in presets.values) {
      final MarkdownDocument document = _engine(
        options,
      ).parse('<b>\n\n# a :smile: </b> z\n');
      expect(document.toHtml(), contains('<b>a 😄 </b> z</h1>'));
    }
  });

  test('the heading id keeps the shortcode name', () {
    expect(
      _engine(github).parse('<b>\n\n# a :smile: </b> z\n').outline.single.slug,
      'a-smile--z',
    );
  });

  test('a definition list that holds a raw tag', () {
    const String link = '<a href="https://e.x/p">https://e.x/p</a>';
    for (final String written in <String>['https://e.x/p', '<https://e.x/p>']) {
      expectEverywhere(
        't :smile: $written\n: <b>x</b> :smile: "q" -- HTML $written\n'
            '$abbreviation',
        '<dl>\n<dt>t 😄 $link</dt>\n<dd><b>x</b> 😄 “q” – '
            '<abbr title="Hyper">HTML</abbr> $link</dd>\n</dl>\n',
      );
    }
  });

  test('an autolink is one link in the tree and in the export', () {
    for (final MapEntry<String, MarkdownOptions> preset in presets.entries) {
      for (final String written in <String>[
        'https://e.x/p',
        '<https://e.x/p>',
      ]) {
        final MarkdownDocument document = _engine(
          preset.value,
        ).parse('<b>\n\na </b> $written z\n');
        final ParagraphNode paragraph = document.blocks
            .whereType<ParagraphNode>()
            .single;
        final LinkNode link = paragraph.children.whereType<LinkNode>().single;
        expect(link.children.single, isA<TextNode>(), reason: preset.key);
        expect(
          '<a '.allMatches(document.toHtml()).length,
          1,
          reason: '${preset.key}: ${document.toHtml()}',
        );
      }
    }
  });

  test('the address of a link in a raw anchor is not linked again', () {
    expectEverywhere(
      '<b>\n\n<a href="u">www.example.com</a> </b> z\n',
      '<b>\n</b><p><b><a href="u">www.example.com</a> </b> z</p>\n',
      options: github,
    );
  });
}

MarkdownEngine _engine(MarkdownOptions options) =>
    MarkdownEngine(defaultOptions: options);

String _show(String source) => source.replaceAll('\n', r'\n');

String _html(String source, MarkdownOptions options) =>
    _engine(options).parse(source).toHtml();

String _streamed(String source, MarkdownOptions options, int size) {
  final StreamingMarkdownController controller = StreamingMarkdownController(
    engine: _engine(options),
    options: options,
  );
  for (int i = 0; i < source.length; i += size) {
    final int end = i + size > source.length ? source.length : i + size;
    controller.append(source.substring(i, end));
  }
  return controller.finish().toHtml();
}

/// The export of [source] reached by typing its character at [at] into the
/// document that lacks it.
String _edited(String source, MarkdownOptions options, int at) {
  final MarkdownEngine engine = _engine(options);
  final String before = source.substring(0, at) + source.substring(at + 1);
  return IncrementalMarkdownParser(engine: engine)
      .parseIncremental(
        source,
        previousDocument: engine.parse(before),
        editStartOffset: at,
        editOldEndOffset: at,
        editNewEndOffset: at + 1,
        options: options,
      )
      .document
      .toHtml();
}
