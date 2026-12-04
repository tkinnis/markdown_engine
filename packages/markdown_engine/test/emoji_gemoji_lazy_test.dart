// The gemoji table is built only when a gemoji parse meets a shortcode
// candidate. This file runs in its own isolate so the build flag starts false.
import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/emoji_gemoji.dart';
import 'package:test/test.dart';

void main() {
  // Mutation: read `gemojiShortcodes` unconditionally in
  // `_applyEmojiShortcodes`, or at library load.
  test('the table is built on first use only', () {
    const MarkdownEngine engine = MarkdownEngine();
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
    expect(
      engine
          .parse(':sparkles:', options: const MarkdownOptions.github())
          .toPlainText(),
      '✨',
    );
    expect(gemojiTableBuilt, isTrue);
  });
}
