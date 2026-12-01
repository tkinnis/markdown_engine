import 'dart:math';

import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/ast_walkers.dart';
import 'package:markdown_engine/src/incremental.dart';
import 'package:test/test.dart';

/// The result of scanning `text[start..firstEnd)` and resuming to `end`.
bool _resumed(String text, int start, int firstEnd, int end) {
  final int first = definitionScanState(text, start, firstEnd);
  return resumeDefinitionScan(text, start, firstEnd, end, first) ==
      definitionScanFound;
}

void main() {
  group('a resumed definition scan', () {
    // Mutations: drop the carried open-bracket state; resume at firstEnd
    // instead of firstEnd - 1; resume at firstEnd - 1 without clamping it to
    // start. Each makes some split below disagree with one scan.
    test('equals one scan for every split of random strings', () {
      const String alphabet = '[]:\na';
      final Random random = Random(20261130);
      int checked = 0;
      for (int t = 0; t < 400; t++) {
        final int length = t < 65 ? t : random.nextInt(65);
        final String text = String.fromCharCodes(<int>[
          for (int i = 0; i < length; i++)
            alphabet.codeUnitAt(random.nextInt(alphabet.length)),
        ]);
        for (int s = 0; s <= length; s++) {
          for (int m = s; m <= length; m++) {
            for (int e = m; e <= length; e++) {
              if (_resumed(text, s, m, e) !=
                  mightContainDefinitionInRange(text, s, e)) {
                fail('text=${text.codeUnits} s=$s m=$m e=$e');
              }
              checked++;
            }
          }
        }
      }
      expect(checked, greaterThan(1000000));
    });

    test('an empty first range at the document start', () {
      const String text = '[a]: /u';
      expect(definitionScanState(text, 0, 0), definitionScanNone);
      expect(_resumed(text, 0, 0, text.length), isTrue);
      expect(_resumed('a]: [', 0, 0, 5), isFalse);
    });

    test('an empty first range after a bracket before the start', () {
      const String text = 'x[a]: /u';
      expect(_resumed(text, 2, 2, text.length), isFalse);
      expect(mightContainDefinitionInRange(text, 2, text.length), isFalse);
      expect(_resumed(text, 1, 1, text.length), isTrue);
    });

    test('a first range of one character', () {
      expect(_resumed('[]:', 0, 1, 3), isTrue);
      expect(definitionScanState('[]:', 0, 1), definitionScanNone);
      expect(_resumed('a]:', 1, 2, 3), isFalse);
    });

    test('a closing bracket at the end of the first range and a colon after '
        'it', () {
      const String text = '[ab]:';
      expect(definitionScanState(text, 0, 4), definitionScanSawOpen);
      expect(_resumed(text, 0, 4, 5), isTrue);
    });

    test('an opening bracket only in the first range', () {
      const String text = '[ab \n c]: d';
      final int m = text.indexOf('\n');
      expect(definitionScanState(text, 0, m), definitionScanSawOpen);
      expect(_resumed(text, 0, m, text.length), isTrue);
    });

    test('a first range that already found one stays found', () {
      const String text = '[a]: x';
      expect(definitionScanState(text, 0, 4), definitionScanFound);
      expect(
        resumeDefinitionScan(text, 0, 4, 4, definitionScanFound),
        definitionScanFound,
      );
    });
  });

  group('an incremental parse resumes each side from its own scan', () {
    // Mutation: resume the previous source's scan from the edited source's
    // state. Deleting `[x` leaves the edited source's edit range with no `[`
    // while the previous one saw it, so only the previous source's own state
    // finds the `]:` after the edit and sends the parse to the fallback.
    test('deleting the opening bracket of a definition falls back', () {
      const String before = 'Lead.\n\n[xy]: /u\n\nTail.\n\nsee [xy]\n';
      final int start = before.indexOf('[xy]:');
      final String after =
          before.substring(0, start) + before.substring(start + 2);
      expect(
        definitionScanState(before, start, start + 2),
        definitionScanSawOpen,
      );
      expect(definitionScanState(after, start, start), definitionScanNone);
      const MarkdownEngine engine = MarkdownEngine();
      final IncrementalParseResult r = IncrementalMarkdownParser(engine: engine)
          .parseIncremental(
            after,
            previousDocument: engine.parse(before),
            editStartOffset: start,
            editOldEndOffset: start + 2,
            editNewEndOffset: start,
          );
      expect(fellBackToFullParse(r), isTrue);
      final MarkdownDocument fresh = engine.parse(after);
      expect(r.document.linkDefinitions, isEmpty);
      expect(r.document.toHtml(), fresh.toHtml());
      expect(r.document.toHtml(), contains('<p>see [xy]</p>'));
    });
  });
}
