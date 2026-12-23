import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/document.dart'
    show documentExtends, replaceDocumentBlocks;
import 'package:markdown_engine/src/stream_text_revisions.dart';
import 'package:markdown_engine/src/streaming.dart' show streamTextRevisionsOf;
import 'package:test/test.dart';

/// The revisions of a stream of [text] once [change] was made to it.
StreamTextRevisions _revisionsAfter(
  String text,
  void Function(StreamingMarkdownController controller) change,
) {
  final StreamingMarkdownController controller = StreamingMarkdownController()
    ..append(text);
  addTearDown(controller.dispose);
  expect(streamTextRevisionsOf(controller), same(StreamTextRevisions.initial));
  change(controller);
  return streamTextRevisionsOf(controller);
}

/// The revision of the block that starts at each of [offsets].
List<int> _at(StreamTextRevisions revisions, List<int> offsets) => <int>[
  for (final int offset in offsets) revisions.revisionAt(offset),
];

void main() {
  group('the text revisions of a stream', () {
    // Mutation: drop the check for a grown text from `afterReplacing`, or the
    // one for a change inside the last line.
    test('stay as text is appended and as its last line changes', () {
      const String text = 'One.\n\nTwo words';
      for (final void Function(StreamingMarkdownController) change
          in <void Function(StreamingMarkdownController)>[
            (StreamingMarkdownController c) => c.append(' more\n\nThree.'),
            (StreamingMarkdownController c) => c.replaceText(text),
            (StreamingMarkdownController c) => c.replaceText('$text\n\nThree.'),
            (StreamingMarkdownController c) =>
                c.replaceText('One.\n\nTwo others\n\nThree.'),
            (StreamingMarkdownController c) => c.replaceText('One.\n\nTwo'),
            (StreamingMarkdownController c) => c.finish(),
          ]) {
        expect(
          _revisionsAfter(text, change),
          same(StreamTextRevisions.initial),
        );
      }
      // A line that is still empty takes its first text.
      expect(
        _revisionsAfter(
          '$text\n\n',
          (StreamingMarkdownController c) => c.replaceText('$text\n\nThree.'),
        ),
        same(StreamTextRevisions.initial),
      );
    });

    // Mutation: return `offset` alone from `_startOfBlockAt`.
    test('change from the start of the block a replaced text differs in', () {
      // Blocks at 0, 6 and 17.
      const String text = 'One.\n\nTwo words.\n\nThree.';
      expect(
        _at(
          _revisionsAfter(
            text,
            (StreamingMarkdownController c) =>
                c.replaceText(text.replaceFirst('words', 'terms')),
          ),
          <int>[0, 6, 18],
        ),
        <int>[0, 1, 1],
      );
    });

    // Mutation: return `block.span.startOffset` for a list too in
    // `_startOfBlockAt`.
    test('change from the item of a list a replaced text differs in', () {
      const String text = '- One\n- Two\n- Three\n\nEnd.';
      expect(
        _at(
          _revisionsAfter(
            text,
            (StreamingMarkdownController c) =>
                c.replaceText(text.replaceFirst('Two', 'Tea')),
          ),
          <int>[0, 6, 12, 21],
        ),
        <int>[0, 1, 1, 1],
      );
    });

    // Mutation: compare with `>=` where `afterReplacing` asks whether the
    // change lies inside the last line.
    test('change from the last line when that starts another way', () {
      expect(
        _at(
          _revisionsAfter(
            'One.\n\nTwo.',
            (StreamingMarkdownController c) => c.replaceText('One.\n\n- Two.'),
          ),
          <int>[0, 6],
        ),
        <int>[0, 1],
      );
    });

    // Mutation: drop the revision from `StreamingMarkdownController.reset`.
    test('change throughout with every reset of a text', () {
      final StreamTextRevisions revisions = _revisionsAfter('One.\n\nTwo.', (
        StreamingMarkdownController c,
      ) {
        c
          ..reset()
          ..reset()
          ..append('One.')
          ..reset();
      });
      expect(_at(revisions, <int>[0, 6]), <int>[2, 2]);
    });

    // Mutation: keep the starts after `offset` in `replacedFrom`.
    test('never give a block a revision an earlier one had', () {
      final StreamTextRevisions revisions = StreamTextRevisions.initial
          .replacedFrom(10)
          .replacedFrom(20)
          .replacedFrom(10);
      expect(_at(revisions, <int>[9, 10, 20]), <int>[0, 3, 3]);
      expect(revisions.latest, 3);
    });
  });

  group('a snapshot extends an earlier one', () {
    late StreamingMarkdownController controller;
    late MarkdownDocument earlier;

    void start(String text) {
      controller = StreamingMarkdownController(
        options: const MarkdownOptions.extended(),
      )..append(text);
      addTearDown(controller.dispose);
      earlier = controller.document;
    }

    test('when text was appended, and not the other way around', () {
      start('> One\n>\n> two');
      final MarkdownDocument later = controller.append(' words\n\nThree.');
      expect(documentExtends(later, earlier), isTrue);
      expect(documentExtends(earlier, later), isFalse);
    });

    // Mutation: drop `_resolution++` from `_takeTailDefinitions`.
    test('unless the text defines what earlier blocks can read', () {
      start('> A [ref] and [^1].\n\nNext.');
      for (final String definition in <String>['[ref]: /b\n', '[^1]: Note\n']) {
        final MarkdownDocument before = controller.append('\n\n');
        final MarkdownDocument later = controller.append(definition);
        expect(documentExtends(later, before), isFalse, reason: definition);
        expect(
          documentExtends(controller.append('\nMore.'), later),
          isTrue,
          reason: definition,
        );
      }
    });

    // Mutation: drop `_resolution++` from `_restartAtDocumentStart`.
    test('unless the text closes frontmatter above them', () {
      start('---\ntitle: One\n');
      expect(controller.document.frontmatter, isNull);
      final MarkdownDocument later = controller.append('---\nText.');
      expect(later.frontmatter, isNotNull);
      expect(documentExtends(later, earlier), isFalse);
    });

    test('unless the stream was reset or its text replaced', () {
      start('> One\n>\n> two');
      expect(
        documentExtends(controller.replaceText('> One\n>\n> other'), earlier),
        isFalse,
      );
      final MarkdownDocument replaced = controller.document;
      controller.reset();
      expect(
        documentExtends(controller.append('> One\n>\n> other'), replaced),
        isFalse,
      );
    });

    // Mutation: pass the resolution of `doc` on in `replaceDocumentBlocks`.
    test('unless its blocks were replaced', () {
      start('> One\n>\n> two');
      final MarkdownDocument replaced = replaceDocumentBlocks(
        earlier,
        blocks: earlier.blocks.toList(),
      );
      expect(documentExtends(replaced, earlier), isFalse);
      expect(documentExtends(replaced, replaced), isFalse);
    });
  });
}
