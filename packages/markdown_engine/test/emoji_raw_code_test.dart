import 'package:markdown_engine/markdown_engine.dart';
import 'package:test/test.dart';

/// A shortcode inside a raw `<code>`, `<tt>` or `<pre>` stays as typed, as
/// GitHub shows it; every other raw tag leaves it an emoji.
void main() {
  const Map<String, MarkdownOptions> presets = <String, MarkdownOptions>{
    'github': MarkdownOptions.github(),
    'emoji': MarkdownOptions(emoji: true),
    'resolved': MarkdownOptions(emoji: true, resolveHtml: true),
  };

  String html(String source, MarkdownOptions options) =>
      MarkdownEngine(defaultOptions: options).parse(source).toHtml();

  for (final MapEntry<String, MarkdownOptions> preset in presets.entries) {
    final MarkdownOptions options = preset.value;

    test('${preset.key}: code tags keep the shortcode', () {
      for (final String tag in <String>['code', 'tt', 'CODE']) {
        final String name = tag.toLowerCase();
        final String out = html('<$tag>:smile:</$tag> :smile: z\n', options);
        expect(out, contains(':smile:</'), reason: name);
        expect(out, contains('> 😄 z'), reason: name);
      }
      expect(
        html('a <code class="x">:smile:</code> :tada:\n', options),
        allOf(contains(':smile:</code>'), contains('🎉')),
      );
    });

    test('${preset.key}: elements inside and around the code', () {
      expect(
        html('<code>*:smile:* :tada:</code> :smile:\n', options),
        allOf(
          contains('<em>:smile:</em> :tada:</code>'),
          contains('</code> 😄'),
        ),
      );
      expect(
        html('**<code>:smile:</code> :smile:** b\n', options),
        contains('<strong><code>:smile:</code> 😄</strong> b'),
      );
    });

    test('${preset.key}: a stray end tag opens nothing', () {
      expect(html('a </code> :smile: b\n', options), contains('😄 b'));
      expect(
        html('</code><code>:smile:</code> :smile:\n', options),
        allOf(contains('<code>:smile:</code>'), contains(' 😄')),
      );
    });

    test('${preset.key}: other raw tags leave it an emoji', () {
      for (final String tag in <String>[
        'samp',
        'var',
        'b',
        'codex',
        // A keycap outside `resolveHtml`, whose label stays as typed.
        if (options.resolveHtml) 'kbd',
      ]) {
        expect(
          html('a <$tag>:smile:</$tag> z\n', options),
          contains('😄'),
          reason: tag,
        );
      }
    });

    test('${preset.key}: a table cell and a heading', () {
      expect(
        html('| a |\n|---|\n| <code>:smile:</code> :tada: |\n', options),
        contains('<td><code>:smile:</code> 🎉</td>'),
      );
      expect(
        html('# <code>:smile:</code> :tada:\n', options),
        contains('<code>:smile:</code> 🎉</h1>'),
      );
    });
  }

  test('a block rebuilt around the code', () {
    const MarkdownOptions github = MarkdownOptions.github();
    const String source = '<b>\n\n<code>:smile:</code> :smile: </b> z\n';
    const String expected =
        '<b>\n</b><p><b><code>:smile:</code> 😄 </b> z</p>\n';
    expect(html(source, github), expected);
    final StreamingMarkdownController controller = StreamingMarkdownController(
      engine: const MarkdownEngine(defaultOptions: github),
      options: github,
    );
    for (int i = 0; i < source.length; i++) {
      controller.append(source[i]);
    }
    expect(controller.finish().toHtml(), expected);
  });

  test('a raw pre inside a paragraph', () {
    const MarkdownOptions github = MarkdownOptions.github();
    expect(
      html('a <pre>:smile:</pre> :smile:\n', github),
      allOf(contains('<pre>:smile:</pre>'), contains('😄')),
    );
    expect(
      html('a <pre>https://e.x/y :smile: *:tada:*</pre>\n', github),
      allOf(contains('/y</a> :smile: '), contains('<em>:tada:</em>')),
    );
    expect(
      html(
        'a <pre>:smile:</pre> :smile:\n',
        const MarkdownOptions(emoji: true),
      ),
      '<p>a <pre>:smile:</pre> 😄</p>\n',
    );
  });
}
