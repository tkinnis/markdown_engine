// The gemoji table is built only on a gemoji-backed set's (`gemoji` or
// `gemojiPlusCompact`) first shortcode match. This file runs in its own
// isolate so the build flag starts false.
import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/emoji_gemoji.dart';
import 'package:test/test.dart';

void main() {
  // The build flag only goes from false to true in an isolate, so the order of
  // the steps is the test. Each step names the mutation that fails it.
  test('the table is built on first use only', () {
    const MarkdownEngine engine = MarkdownEngine();
    const MarkdownOptions union = MarkdownOptions(
      emojiSet: MarkdownEmojiSet.gemojiPlusCompact,
    );

    // Mutation: read `gemojiShortcodes` unconditionally or at library load.
    for (final MarkdownOptions o in <MarkdownOptions>[
      const MarkdownOptions(),
      const MarkdownOptions.extended(),
    ]) {
      engine.parse(':rocket: a: b: c\n\n- :sparkles:\n', options: o);
    }
    for (final String text in <String>['plain text', '# heading', 'a: b']) {
      engine.parse(text, options: const MarkdownOptions.github());
    }
    expect(gemojiTableBuilt, isFalse);

    // An escaped colon and a decoded character reference start the emoji pass
    // without a shortcode candidate, so `emojiReplacement` is called but the
    // pattern finds no match and no callback runs. Inputs such as `a: b` never
    // start the pass, so they cannot see a mutation inside `emojiReplacement`.
    const List<String> passWithoutMatch = <String>[r'a \: b', '&amp; x'];

    // Mutation: read the table once per text node that contains `:` instead
    // of in the match callback.
    for (final String text in passWithoutMatch) {
      engine.parse(text, options: const MarkdownOptions.github());
    }
    expect(gemojiTableBuilt, isFalse);

    // Mutation: read `gemojiShortcodes` when `emojiReplacement` selects the
    // union.
    for (final String text in passWithoutMatch) {
      engine.parse(text, options: union);
    }
    expect(gemojiTableBuilt, isFalse);

    // Mutation: build or read `gemojiShortcodes` before GitHub's gate opens in
    // Markdown text or resolved raw HTML text.
    for (final String text in <String>[
      '(:sparkles:) :rocket:',
      '<div>(:sparkles:) :rocket:</div>',
      '<div>a: b</div>',
    ]) {
      engine.renderToHtml(text, options: const MarkdownOptions.github());
    }
    expect(gemojiTableBuilt, isFalse);

    // Mutation: look the code up in the compact table first in the union
    // callback, or map the union to the compact callback; `pin` is then found
    // in the compact table and the gemoji table is never read.
    expect(engine.parse(':pin:', options: union).toPlainText(), '\u{1F4CC}');
    expect(gemojiTableBuilt, isTrue);

    // The flag is already true, so this step pins only the expansion.
    // Mutation: make the `gemoji` callback return the match as typed.
    expect(
      engine
          .parse(':sparkles:', options: const MarkdownOptions.github())
          .toPlainText(),
      '✨',
    );
  });
}
