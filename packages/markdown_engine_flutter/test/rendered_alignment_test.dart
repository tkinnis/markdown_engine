import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_flutter/src/find_highlight.dart';
import 'package:markdown_engine_flutter/src/rendered_alignment.dart';

void main() {
  group('alignLeavesToRenderedText', () {
    test('places two leaves uniquely and maps offsets both ways', () {
      final RenderedAlignment a = alignLeavesToRenderedText('a\nb', <String>[
        'a',
        'b',
      ])!;
      expect(a.toRendered(1, 0, isEnd: false), 2);
      expect(a.toRendered(1, 1, isEnd: true), 3);
      expect(a.toLeafRanges(0, 0, 3), <(int, int)>[(0, 1)]);
      expect(a.toLeafRanges(1, 0, 3), <(int, int)>[(0, 1)]);
      expect(a.toLeafRanges(1, 0, 2), isEmpty);
    });

    test('an alert title equal to the paragraph text is ambiguous', () {
      expect(alignLeavesToRenderedText('Note\nNote', <String>['Note']), isNull);
    });

    test('a missing piece gives no placement', () {
      expect(alignLeavesToRenderedText('abc', <String>['abd']), isNull);
    });

    test('placeholders become wildcards that map to their whole run', () {
      final RenderedAlignment a = alignLeavesToRenderedText('x ALT y', <String>[
        'x ￼ y',
      ])!;
      expect(a.toLeafRanges(0, 0, 7), <(int, int)>[(0, 2), (3, 5)]);
      expect(a.toLeafRanges(0, 2, 5), isEmpty);
      expect(a.toRendered(0, 2, isEnd: false), 2);
      expect(a.toRendered(0, 2, isEnd: true), 2);
      expect(a.toRendered(0, 3, isEnd: true), 5);
      expect(a.toRendered(0, 5, isEnd: true), 7);
      final RenderedAlignment b = alignLeavesToRenderedText('x ALT y', <String>[
        'x ',
        '￼',
        ' y',
      ])!;
      expect(b.toRendered(1, 0, isEnd: false), 2);
      expect(b.toRendered(1, 1, isEnd: true), 5);
    });
  });

  group('highlightInlineSpan', () {
    const Color match = Color(0xFFFFFF00);
    const Color current = Color(0xFFFF8800);

    test('splits text, keeps the recognizer, paints the current colour', () {
      final TextSpan base = TextSpan(
        text: 'hello world',
        style: const TextStyle(fontSize: 10),
        mouseCursor: SystemMouseCursors.click,
      );
      final InlineSpan out = highlightInlineSpan(
        base,
        <(int, int)>[(0, 5), (6, 11)],
        1,
        match,
        current,
      );
      final List<TextSpan> parts = (out as TextSpan).children!.cast<TextSpan>();
      expect(parts.map((TextSpan s) => s.text), <String?>[
        'hello',
        ' ',
        'world',
      ]);
      expect(parts[0].style!.backgroundColor, match);
      expect(parts[1].style, isNull);
      expect(parts[2].style!.backgroundColor, current);
      expect(
        parts.every((TextSpan s) => s.mouseCursor == SystemMouseCursors.click),
        isTrue,
      );
      expect(out.toPlainText(), 'hello world');
    });

    test('counts a widget span as one unit and shares untouched subtrees', () {
      final TextSpan untouched = const TextSpan(text: 'abc');
      final TextSpan base = TextSpan(
        children: <InlineSpan>[
          untouched,
          WidgetSpan(child: SizedBox.shrink()),
          const TextSpan(text: 'def'),
        ],
      );
      final TextSpan out = highlightInlineSpan(
        base,
        <(int, int)>[(5, 6)],
        0,
        match,
        current,
      ) as TextSpan;
      expect(identical(out.children![0], untouched), isTrue);
      final TextSpan last = out.children![2] as TextSpan;
      expect(
        last.children!.map((InlineSpan s) => s.toPlainText()).join(),
        'def',
      );
      expect((last.children![1] as TextSpan).style!.backgroundColor, current);
    });
  });
}
