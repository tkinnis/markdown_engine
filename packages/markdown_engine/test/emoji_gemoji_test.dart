// The gemoji generator, the committed table, and the `emojiSet` option.
//
// Each test names the mutation that fails it.
import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/emoji.dart' show emojiShortcodes;
import 'package:markdown_engine/src/emoji_gemoji.dart';
import 'package:test/test.dart';

import '../../../tool/generate_emoji.dart'
    show gemojiCommit, gemojiDbSha256, gemojiTag;
import '../../../tool/src/gemoji_table.dart';
import '../../../tool/src/sha256.dart';

const MarkdownEngine _engine = MarkdownEngine();
const MarkdownOptions _gemoji = MarkdownOptions(
  emojiSet: MarkdownEmojiSet.gemoji,
);

GemojiProvenance _provenance(Map<String, String> table) => GemojiProvenance(
  repo: 'github/gemoji',
  tag: gemojiTag,
  commit: gemojiCommit,
  dbSha256: gemojiDbSha256,
  licenseSha256: 'l' * 64,
  licenseText: 'Copyright (c) 2019 GitHub, Inc.',
  aliasCount: table.length,
  tableSha256: sha256Utf8(gemojiCanonicalText(table)),
);

void main() {
  group('parseGemojiDb', () {
    // Mutation: drop the `emoji == null` skip.
    test('reads aliases in order and skips entries without an emoji', () {
      final Map<String, String> table = parseGemojiDb(
        '[{"emoji":"\u{1F600}","aliases":["grinning"]},'
        '{"aliases":["octocat"]},'
        '{"emoji":"\u{1F44D}","aliases":["+1","thumbsup"]}]',
      );
      expect(table, <String, String>{
        'grinning': '\u{1F600}',
        '+1': '\u{1F44D}',
        'thumbsup': '\u{1F44D}',
      });
    });

    // Mutation: remove the charset check or the duplicate check.
    test('rejects duplicate aliases and aliases outside [a-z0-9_+-]', () {
      expect(
        () => parseGemojiDb(
          '[{"emoji":"a","aliases":["x"]},{"emoji":"b","aliases":["x"]}]',
        ),
        throwsFormatException,
      );
      for (final String alias in <String>['Sparkles', 'a:b', 'a=b']) {
        expect(
          () => parseGemojiDb('[{"emoji":"a","aliases":["$alias"]}]'),
          throwsFormatException,
          reason: alias,
        );
      }
    });
  });

  group('renderGemojiDart', () {
    final Map<String, String> table = <String, String>{
      'zebra': '\u{1F993}',
      'heart': '❤️',
      '+1': '\u{1F44D}',
    };

    // Mutation: iterate in db order, or emit raw characters.
    test('is deterministic, sorted and ASCII only', () {
      final String a = renderGemojiDart(table, _provenance(table));
      final String b = renderGemojiDart(
        Map<String, String>.fromEntries(table.entries.toList().reversed),
        _provenance(table),
      );
      expect(a, b);
      expect(a.codeUnits.every((int c) => c < 0x80), isTrue);
      expect(a.indexOf("'+1="), lessThan(a.indexOf("'heart=")));
      expect(a.indexOf("'heart="), lessThan(a.indexOf("'zebra=")));
      expect(a, contains(gemojiTag));
      expect(a, contains(gemojiCommit));
      expect(a, contains(gemojiDbSha256));
      expect(a, contains(r"'heart=\u{2764}\u{FE0F}\n'"));
    });
  });

  group('committed gemoji table', () {
    // Mutation: change one value in emoji_gemoji.dart.
    test('has the pinned size, digest and sampled values', () {
      expect(gemojiShortcodes, hasLength(1913));
      expect(
        sha256Utf8(gemojiCanonicalText(gemojiShortcodes)),
        'b57e1122a1ecb7a76aeef9f54fed7e6f941688d6683852d5e4850374237cc7c9',
      );
      expect(gemojiShortcodes['sparkles'], '✨');
      expect(gemojiShortcodes['smiley'], '\u{1F603}');
      expect(gemojiShortcodes['white_circle'], '⚪');
      expect(gemojiShortcodes['+1'], '\u{1F44D}');
      expect(gemojiShortcodes['-1'], '\u{1F44E}');
      expect(gemojiShortcodes['100'], '\u{1F4AF}');
      expect(gemojiShortcodes['heart'], '❤️');
      for (final String absent in <String>[
        'octocat',
        'shipit',
        'check_mark',
        'pin',
        'clock',
        'info',
      ]) {
        expect(gemojiShortcodes.containsKey(absent), isFalse, reason: absent);
      }
      int same = 0;
      for (final MapEntry<String, String> e in emojiShortcodes.entries) {
        if (gemojiShortcodes[e.key] == e.value) {
          same++;
        }
      }
      expect(same, 36);
      expect(emojiShortcodes, hasLength(40));
    });
  });

  group('emojiSet', () {
    // Mutation: leave emojiSet out of ==, hashCode or copyWith.
    test('is part of option identity', () {
      for (final MarkdownOptions o in <MarkdownOptions>[
        const MarkdownOptions(),
        const MarkdownOptions.gfm(),
        const MarkdownOptions.extended(),
        const MarkdownOptions.commonMark(),
      ]) {
        expect(o.emojiSet, MarkdownEmojiSet.compact);
      }
      expect(const MarkdownOptions.github().emojiSet, MarkdownEmojiSet.gemoji);
      expect(
        const MarkdownOptions.githubComment().emojiSet,
        MarkdownEmojiSet.gemoji,
      );
      const MarkdownOptions base = MarkdownOptions();
      expect(base.copyWith(emojiSet: MarkdownEmojiSet.gemoji), _gemoji);
      expect(_gemoji, isNot(base));
      expect(_gemoji.hashCode, isNot(base.hashCode));
      expect(_gemoji.copyWith(), _gemoji);
    });

    const String input =
        ':sparkles: :smiley: :octocat: :check_mark: :+1: :100:';

    // Mutation: always pick the compact table in _applyEmojiShortcodes, or
    // ignore `emoji`.
    test('selects the table that expands shortcodes', () {
      String text(MarkdownOptions o) =>
          _engine.parse(input, options: o).toPlainText();
      expect(
        text(_gemoji),
        '✨ \u{1F603} :octocat: :check_mark: \u{1F44D} \u{1F4AF}',
      );
      expect(
        text(const MarkdownOptions()),
        '✨ :smiley: :octocat: ✔️ \u{1F44D} \u{1F4AF}',
      );
      expect(text(_gemoji.copyWith(emoji: false)), input);
    });

    // Mutation: apply the replacement to code span text.
    test('literal contexts stay literal', () {
      final String html = _engine
          .parse(
            '`:sparkles:`\n\n```\n:sparkles:\n```\n\n'
            '[a](https://x.test/:sparkles:)\n',
            options: _gemoji,
          )
          .toHtml();
      expect(html, isNot(contains('✨')));
      expect(html, contains('<code>:sparkles:</code>'));
      expect(html, contains('https://x.test/:sparkles:'));
    });

    const String source =
        '# :sparkles: Title\n\n- :+1: and *:tada:* :-1:\n\n'
        ':1st_place_medal: :100:\n';

    // Mutation: drop 0x2B or 0x2D from _isEmojiShortcodeChar. The literal
    // expectations fail where the parity comparison alone would not.
    test('streamed chunks equal the full parse', () {
      const MarkdownOptions gh = MarkdownOptions.github();
      final MarkdownDocument full = _engine.parse(source, options: gh);
      expect(full.toPlainText(), contains('\u{1F44D}'));
      expect(full.toPlainText(), contains('\u{1F44E}'));
      expect(full.toHtml(), contains('\u{1F44D}'));
      expect(full.toHtml(), contains('\u{1F44E}'));
      expect(full.outline.single.slug, '-title');
      for (final int size in <int>[1, 2, 3, 7]) {
        final StreamingMarkdownController c = StreamingMarkdownController(
          options: gh,
        );
        for (int i = 0; i < source.length; i += size) {
          c.append(
            source.substring(
              i,
              i + size > source.length ? source.length : i + size,
            ),
          );
        }
        final MarkdownDocument done = c.finish();
        expect(done.toHtml(), full.toHtml(), reason: 'chunk $size');
        expect(done.toPlainText(), full.toPlainText(), reason: 'chunk $size');
        expect(done.toPlainText(), contains('\u{1F44D}'));
        expect(done.toPlainText(), contains('\u{1F44E}'));
        expect(done.outline.single.slug, '-title');
      }
    });

    // Mutation: drop 0x2B from _isEmojiShortcodeChar; a text whose only
    // candidate is `:+1:` or `:-1:` must still expand, whole and chunked.
    test('plus and minus aliases expand when they are the only candidate', () {
      for (final (String, String) c in <(String, String)>[
        (':+1:', '\u{1F44D}'),
        (':-1:', '\u{1F44E}'),
      ]) {
        expect(_engine.parse(c.$1, options: _gemoji).toPlainText(), c.$2);
        final StreamingMarkdownController s = StreamingMarkdownController(
          options: _gemoji,
        );
        for (int i = 0; i < c.$1.length; i++) {
          s.append(c.$1[i]);
        }
        expect(s.finish().toPlainText(), c.$2);
      }
    });

    // Mutation: read the table from the document's default options rather
    // than the options passed to the parse.
    test('incremental edits equal the full parse', () {
      const IncrementalMarkdownParser parser = IncrementalMarkdownParser();
      const String base = 'see :sparkles';
      final IncrementalParseResult first = parser.parseIncremental(
        base,
        options: _gemoji,
      );
      const String edited = 'see :sparkles:';
      final IncrementalParseResult second = parser.parseIncremental(
        edited,
        previousResult: first,
        edit: const MarkdownTextEdit.lengths(
          startOffset: base.length,
          insertedLength: 1,
        ),
        options: _gemoji,
      );
      expect(second.document.toPlainText(), 'see ✨');
      expect(
        second.document.toHtml(),
        _engine.parse(edited, options: _gemoji).toHtml(),
      );
      final IncrementalParseResult third = parser.parseIncremental(
        base,
        previousResult: second,
        edit: const MarkdownTextEdit.lengths(
          startOffset: base.length,
          deletedLength: 1,
        ),
        options: _gemoji,
      );
      expect(third.document.toPlainText(), base);
    });
  });
}
