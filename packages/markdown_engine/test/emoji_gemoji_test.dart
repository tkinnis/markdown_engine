// The gemoji generator, the committed table, and the `emojiSet` option.
//
// Each test names the mutation that fails it.
import 'dart:io';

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
const MarkdownOptions _union = MarkdownOptions(
  emojiSet: MarkdownEmojiSet.gemojiPlusCompact,
);

String _corpus(String path) {
  for (final String root in <String>['.', '../..']) {
    final File file = File('$root/corpus/$path');
    if (file.existsSync()) {
      return file.readAsStringSync();
    }
  }
  throw StateError('corpus/$path not found from ${Directory.current.path}');
}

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
    // Mutation: change one value in emoji_gemoji.dart; rename a compact code
    // gemoji lacks (`pin` to `pinned`) or add `octocat` to emojiShortcodes,
    // which the compact-only set catches; change one shared glyph in
    // emoji.dart, which the conflict count catches.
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
      // The `MarkdownEmojiSet.gemojiPlusCompact` dartdoc lists this set; the
      // two change together.
      expect(
        <String>{
          for (final String k in emojiShortcodes.keys)
            if (!gemojiShortcodes.containsKey(k)) k,
        },
        <String>{'check_mark', 'clock', 'info', 'pin'},
      );
      // A nonzero count makes the union show gemoji's glyph where `compact`
      // shows another, which needs a CHANGELOG note.
      expect(
        emojiShortcodes.entries.where(
          (MapEntry<String, String> e) =>
              gemojiShortcodes.containsKey(e.key) &&
              gemojiShortcodes[e.key] != e.value,
        ),
        isEmpty,
      );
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

    // Mutation: always return the compact callback from `emojiReplacement`,
    // or ignore `emoji`.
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

    // Mutation: map `gemojiPlusCompact` to the gemoji callback
    // (`:check_mark:` stays typed) or to the compact one (`:smiley:` stays
    // typed); fall back to `''` instead of the match in the union callback
    // (`:octocat:`, `:shipit:` and `:not_a_code:` vanish).
    test(
      'the union expands codes from both tables and leaves the rest typed',
      () {
        const String typed =
            ':sparkles: :smiley: :octocat: :check_mark: :pin: :clock: :info: '
            ':+1: :100: :shipit: :Pin: :not_a_code:';
        expect(
          _engine.parse(typed, options: _union).toPlainText(),
          '✨ \u{1F603} :octocat: ✔️ \u{1F4CC} \u{1F550} ℹ️ \u{1F44D} '
          '\u{1F4AF} :shipit: :Pin: :not_a_code:',
        );
        expect(
          _engine
              .parse(typed, options: _union.copyWith(emoji: false))
              .toPlainText(),
          typed,
        );
      },
    );

    // Mutation: map `gemojiPlusCompact` to the compact callback (`:smiley:`
    // and `:white_circle:` stay typed in the GitHub fixtures) or to the gemoji
    // callback (`:check_mark:` stays typed in formatting.md).
    test('the union keeps the GitHub fixtures and adds the compact codes', () {
      final MarkdownOptions ghUnion = const MarkdownOptions.github().copyWith(
        emojiSet: MarkdownEmojiSet.gemojiPlusCompact,
      );
      for (final String name in <String>[
        'emoji-gemoji-sparkles',
        'emoji-image-only-octocat',
        'heading-slug-emoji',
      ]) {
        final String input = _corpus('github/inputs/$name.md');
        final MarkdownDocument gh = _engine.parse(
          input,
          options: const MarkdownOptions.github(),
        );
        final MarkdownDocument union = _engine.parse(input, options: ghUnion);
        expect(union.toHtml(), gh.toHtml(), reason: name);
        expect(
          union.outline.map((MarkdownOutlineItem e) => e.slug),
          gh.outline.map((MarkdownOutlineItem e) => e.slug),
          reason: name,
        );
      }
      final String formatting = _corpus('extensions/formatting.md');
      final String unionHtml = _engine
          .parse(formatting, options: _union)
          .toHtml();
      expect(unionHtml, contains('\u{1F680}'));
      expect(unionHtml, contains('✔️'));
      expect(unionHtml, isNot(contains(':check_mark:')));
      expect(
        _engine.parse(formatting, options: _gemoji).toHtml(),
        contains(':check_mark:'),
      );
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

    // Mutation: pass `const MarkdownOptions.github()` instead of the parse's
    // options to the streamed or incremental path; the union-only codes then
    // stay typed and the slug becomes `pin-notes`.
    test(
      'union streamed chunks and incremental edits equal the full parse',
      () {
        final MarkdownOptions ghUnion = const MarkdownOptions.github().copyWith(
          emojiSet: MarkdownEmojiSet.gemojiPlusCompact,
        );
        const String doc = '# :pin: Notes\n\n- :check_mark: and :sparkles:\n';
        final MarkdownDocument full = _engine.parse(doc, options: ghUnion);
        expect(full.toPlainText(), contains('\u{1F4CC}'));
        expect(full.toPlainText(), contains('✔️'));
        expect(full.toPlainText(), contains('✨'));
        expect(full.outline.single.slug, '-notes');
        for (final int size in <int>[1, 2, 3, 7]) {
          final StreamingMarkdownController c = StreamingMarkdownController(
            options: ghUnion,
          );
          for (int i = 0; i < doc.length; i += size) {
            c.append(
              doc.substring(i, i + size > doc.length ? doc.length : i + size),
            );
          }
          final MarkdownDocument done = c.finish();
          expect(done.toHtml(), full.toHtml(), reason: 'chunk $size');
          expect(done.toPlainText(), full.toPlainText(), reason: 'chunk $size');
          expect(done.outline.single.slug, '-notes', reason: 'chunk $size');
        }

        const IncrementalMarkdownParser parser = IncrementalMarkdownParser();
        const String base = 'see :pin';
        final IncrementalParseResult first = parser.parseIncremental(
          base,
          options: ghUnion,
        );
        const String edited = 'see :pin:';
        final IncrementalParseResult second = parser.parseIncremental(
          edited,
          previousResult: first,
          edit: const MarkdownTextEdit.lengths(
            startOffset: base.length,
            insertedLength: 1,
          ),
          options: ghUnion,
        );
        expect(second.document.toPlainText(), 'see \u{1F4CC}');
        expect(
          second.document.toHtml(),
          _engine.parse(edited, options: ghUnion).toHtml(),
        );
      },
    );
  });
}
