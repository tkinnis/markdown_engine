import 'dart:math' as math;
import 'dart:typed_data' show Int32List;

import 'package:flutter/gestures.dart' show GestureRecognizer;
import 'package:flutter/material.dart' show MaterialApp, Scaffold;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine/markdown_engine.dart'
    show
        AbbrInlineNode,
        ImageNode,
        MarkdownOptions,
        MarkdownUrlPolicy,
        MathInlineNode,
        ParagraphNode,
        PictureInlineNode;
// Tests construct AtomKind values and verify placeholder tagging directly
// against core's internal enum.
// ignore: implementation_imports
import 'package:markdown_engine/src/drawn_inline.dart' show AtomKind;
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show MarkdownTextLeaf, RenderMarkdownFlowText;
import 'package:markdown_engine_flutter/src/find_highlight.dart';
import 'package:markdown_engine_flutter/src/rendered_alignment.dart';
import 'package:tex_math_flutter/tex_math_flutter.dart' show TexMathFontBundle;

const String _tinyPngDataUrl =
    'data:image/png;base64,'
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=';

Int32List _packAtoms(List<(int, int, AtomKind)> entries) {
  final Int32List out = Int32List(entries.length * 3);
  for (int i = 0; i < entries.length; i++) {
    out[i * 3] = entries[i].$1;
    out[i * 3 + 1] = entries[i].$2;
    out[i * 3 + 2] = entries[i].$3.index;
  }
  return out;
}

InlineSpan _customMathWidgetSpan(
  BuildContext _,
  MathInlineNode _,
  TextStyle _,
  GestureRecognizer? _,
) => const WidgetSpan(child: SizedBox(width: 10, height: 10));

Widget _boxImage(BuildContext _, ImageNode _) =>
    const SizedBox(width: 8, height: 8);

Widget _boxImageRequest(BuildContext _, MarkdownImageRequest _) =>
    const SizedBox(width: 8, height: 8);

Widget _boxAbbr(BuildContext _, AbbrInlineNode _, Widget child) =>
    DecoratedBox(decoration: const BoxDecoration(), child: child);

void _noopLinkTap(String _, String? _) {}

Widget _mountedView(
  String data, {
  Key? viewKey,
  MarkdownOptions options = const MarkdownOptions(),
  MarkdownBuilderDelegates delegates = const MarkdownBuilderDelegates(),
  MarkdownController? controller,
  bool remoteImagesApproved = false,
  bool selectable = true,
}) => MaterialApp(
  home: Scaffold(
    body: SizedBox(
      width: 600,
      height: 400,
      child: MarkdownView(
        data,
        key: viewKey,
        options: options,
        delegates: delegates,
        controller: controller,
        remoteImagesApproved: remoteImagesApproved,
        selectable: selectable,
      ),
    ),
  ),
);

List<Element> _richTextLeaves(WidgetTester tester) {
  final List<Element> out = <Element>[];
  void walk(Element element) {
    if (element is RenderObjectElement &&
        ((element.renderObject is MarkdownTextLeaf &&
                element.widget is RichText) ||
            // A run that holds a floated image is a flow text, whose
            // children are its placeholders as a rich paragraph's are.
            element.renderObject is RenderMarkdownFlowText)) {
      out.add(element);
    }
    element.visitChildren(walk);
  }

  tester.binding.rootElement!.visitChildren(walk);
  return out;
}

List<Element> _directChildren(Element parent) {
  final List<Element> out = <Element>[];
  parent.visitChildren(out.add);
  return out;
}

List<AtomKind> _slotKindsOf(Element richTextLeaf) => <AtomKind>[
  for (final Element child in _directChildren(richTextLeaf))
    atomKindOfPlaceholder(child),
];

List<Type> _atomKeyedWidgetTypes(Element root) {
  final List<Type> out = <Type>[];
  void walk(Element element) {
    if (element.widget.key is MarkdownAtomKey) {
      out.add(element.widget.runtimeType);
    }
    element.visitChildren(walk);
  }

  walk(root);
  return out;
}

void _expectAtomKeyedTypes(Element root, List<String> expectedTypeNames) {
  final List<Type> types = _atomKeyedWidgetTypes(root);
  expect(types, isNot(contains(KeyedSubtree)));
  expect(<String>[for (final Type t in types) '$t'], expectedTypeNames);
}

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

    test('a leaf equal to two stretches of the rendered text is ambiguous', () {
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

    // Mutation: ignore `placeholderOffsets` and take every object replacement
    // character of a leaf's text as a placeholder (the author's character
    // becomes a wildcard and the placeholder after it is read as text).
    test('places an author-typed object replacement character as text when '
        'the leaf names its placeholders', () {
      final RenderedAlignment a = alignLeavesToRenderedText(
        'x ￼ y',
        <String>['x ￼ y'],
        placeholderOffsets: <List<int>?>[const <int>[]],
      )!;
      expect(a.toLeafRanges(0, 0, 5), <(int, int)>[(0, 5)]);
      expect(a.toRendered(0, 2, isEnd: false), 2);
      expect(a.toRendered(0, 3, isEnd: true), 3);

      final RenderedAlignment b = alignLeavesToRenderedText(
        'x ￼ ALT y',
        <String>['x ￼ ￼ y'],
        placeholderOffsets: <List<int>?>[
          const <int>[4],
        ],
      )!;
      expect(b.toLeafRanges(0, 0, 9), <(int, int)>[(0, 4), (5, 7)]);
      expect(b.toRendered(0, 4, isEnd: false), 4);
      expect(b.toRendered(0, 5, isEnd: true), 7);
    });

    // Mutation: absorb a directional mark on each side of a placeholder into
    // its wildcard run, so the typed pair around `[1]` places against text
    // that holds no mark.
    test('places content text around placeholders and keeps every '
        'directional mark as a character', () {
      const String rlm = '\u200F';
      const String lrm = '\u200E';
      const String ph = markdownPlaceholderCharacter;

      final RenderedAlignment singleRtl = alignLeavesToRenderedText(
        'نص عربي مع مرجع[1].',
        <String>['نص عربي مع مرجع$ph.'],
      )!;
      expect(singleRtl.toLeafRanges(0, 18, 19), <(int, int)>[(16, 17)]);
      expect(singleRtl.toRendered(0, 15, isEnd: false), 15);
      expect(singleRtl.toRendered(0, 16, isEnd: true), 18);

      final RenderedAlignment adjacentRtl = alignLeavesToRenderedText(
        'مرجع[1][2].',
        <String>['مرجع$ph$ph.'],
      )!;
      expect(adjacentRtl.toLeafRanges(0, 0, 4), <(int, int)>[(0, 4)]);
      expect(adjacentRtl.toLeafRanges(0, 4, 10), isEmpty);
      expect(adjacentRtl.toLeafRanges(0, 10, 11), <(int, int)>[(6, 7)]);
      expect(adjacentRtl.toRendered(0, 4, isEnd: false), 4);
      expect(adjacentRtl.toRendered(0, 6, isEnd: true), 10);

      // A mark the author typed is a character of the content text: it
      // places against the same character in the rendered text, and nowhere
      // else.
      final RenderedAlignment? unpairedMatch = alignLeavesToRenderedText(
        'abc${rlm}def',
        <String>['abc$rlm${ph}def'],
      );
      expect(unpairedMatch, isNotNull);
      expect(
        alignLeavesToRenderedText('abcdef', <String>['abc$rlm${ph}def']),
        isNull,
      );
      final RenderedAlignment typedPair = alignLeavesToRenderedText(
        'abc$rlm[1]${rlm}def',
        <String>['abc$rlm$ph${rlm}def'],
      )!;
      expect(typedPair.toLeafRanges(0, 3, 4), <(int, int)>[(3, 4)]);
      expect(typedPair.toLeafRanges(0, 7, 8), <(int, int)>[(5, 6)]);
      expect(
        alignLeavesToRenderedText('abc[1]def', <String>['abc$rlm$ph${rlm}def']),
        isNull,
      );
      expect(
        alignLeavesToRenderedText('abc[1]def', <String>['abc$rlm$ph${lrm}def']),
        isNull,
      );
    });
  });

  group('placeNestedPieces', () {
    const String ph = markdownPlaceholderCharacter;

    // Mutation: corrupt piece ordering, literal-to-rendered offset mapping, or
    // wildcard boundary calculation in placeNestedPieces so flat paragraphs
    // diverge from alignLeavesToRenderedText or map characters to wrong
    // offsets.
    test(
      'agrees with alignLeavesToRenderedText over a 2000-paragraph fuzz corpus',
      () {
        final math.Random rng = math.Random(42);
        const List<String> vocab = <String>[
          'alpha',
          'beta',
          'gamma',
          'delta',
          'x',
          ' ',
          '\n',
        ];
        int nonNullTrials = 0;

        for (int trial = 0; trial < 2000; trial++) {
          final int leafCount = 1 + rng.nextInt(4);
          final StringBuffer renderedBuf = StringBuffer();
          final List<String> leafTexts = <String>[];
          final List<LeafPiece> pieces = <LeafPiece>[];
          final List<bool> startedWithPlaceholder = <bool>[];
          final List<bool> endedWithPlaceholder = <bool>[];

          for (int li = 0; li < leafCount; li++) {
            if (li > 0 && rng.nextBool()) {
              renderedBuf.write(vocab[rng.nextInt(vocab.length)]);
            }
            final StringBuffer leafBuf = StringBuffer();
            final List<PlaceholderSlot> slots = <PlaceholderSlot>[];
            final int segs = 1 + rng.nextInt(4);
            bool leafStartedPh = false;
            bool leafEndedPh = false;
            for (int si = 0; si < segs; si++) {
              if (rng.nextInt(3) == 0) {
                if (si == 0) {
                  leafStartedPh = true;
                }
                leafEndedPh = true;
                leafBuf.write(ph);
                slots.add(const PlaceholderSlot(AtomKind.none, <LeafPiece>[]));
                if (rng.nextBool()) {
                  renderedBuf.write(vocab[rng.nextInt(vocab.length)]);
                }
              } else {
                leafEndedPh = false;
                final String tok = vocab[rng.nextInt(vocab.length)];
                leafBuf.write(tok);
                renderedBuf.write(tok);
              }
            }
            final String leafText = leafBuf.toString();
            leafTexts.add(leafText);
            pieces.add(LeafPiece(leafText, slots));
            startedWithPlaceholder.add(leafStartedPh);
            endedWithPlaceholder.add(leafEndedPh);
          }

          if (rng.nextInt(5) == 0) {
            // Occasionally duplicate rendered content to exercise ambiguity.
            renderedBuf.write(renderedBuf.toString());
          }
          final String rendered = renderedBuf.toString();
          final RenderedAlignment? flat = alignLeavesToRenderedText(
            rendered,
            leafTexts,
          );
          final List<PlacedPiece?>? nested = placeNestedPieces(
            rendered,
            0,
            rendered.length,
            pieces,
            const <GraphicAnchor>[],
          );

          if (flat == null) {
            expect(nested, isNull, reason: 'trial=$trial rendered=$rendered');
            continue;
          }
          nonNullTrials++;
          expect(nested, isNotNull, reason: 'trial=$trial rendered=$rendered');
          expect(nested!.length, leafCount);
          int prevLiteralEnd = 0;
          for (int li = 0; li < leafCount; li++) {
            final PlacedPiece placed = nested[li]!;
            final String leafText = leafTexts[li];
            expect(
              placed.renderedStart,
              greaterThanOrEqualTo(0),
              reason: 'trial=$trial leaf=$li start>=0',
            );
            expect(
              placed.renderedStart,
              lessThanOrEqualTo(placed.renderedEnd),
              reason: 'trial=$trial leaf=$li start<=end',
            );
            expect(
              placed.renderedEnd,
              lessThanOrEqualTo(rendered.length),
              reason: 'trial=$trial leaf=$li end<=len',
            );
            if (li > 0) {
              final PlacedPiece prev = nested[li - 1]!;
              expect(
                placed.renderedStart,
                greaterThanOrEqualTo(prev.renderedStart),
                reason: 'trial=$trial leaf=$li monotonic start',
              );
              expect(
                placed.renderedEnd,
                greaterThanOrEqualTo(prev.renderedEnd),
                reason: 'trial=$trial leaf=$li monotonic end',
              );
              // Adjacent leaves that meet at empty trailing/leading none
              // placeholders share their wildcard gap; every other boundary is
              // strictly non-overlapping.
              final bool sharedWildcard =
                  endedWithPlaceholder[li - 1] && startedWithPlaceholder[li];
              if (!sharedWildcard) {
                expect(
                  placed.renderedStart,
                  greaterThanOrEqualTo(prev.renderedEnd),
                  reason: 'trial=$trial leaf=$li non-overlapping',
                );
              }
            }
            for (int off = 0; off <= leafText.length; off++) {
              final int mappedStart = placed.toRendered(off, isEnd: false);
              expect(
                mappedStart,
                flat.toRendered(li, off, isEnd: false),
                reason: 'trial=$trial leaf=$li off=$off start',
              );
              expect(
                placed.toRendered(off, isEnd: true),
                flat.toRendered(li, off, isEnd: true),
                reason: 'trial=$trial leaf=$li off=$off end',
              );
              if (off < leafText.length) {
                final int cu = leafText.codeUnitAt(off);
                if (cu != 0xFFFC && cu != 0x200E && cu != 0x200F) {
                  expect(
                    mappedStart,
                    greaterThanOrEqualTo(prevLiteralEnd),
                    reason: 'trial=$trial leaf=$li off=$off literal order',
                  );
                  expect(
                    mappedStart,
                    lessThan(rendered.length),
                    reason: 'trial=$trial leaf=$li off=$off bounds',
                  );
                  expect(
                    rendered[mappedStart],
                    leafText[off],
                    reason: 'trial=$trial leaf=$li off=$off char',
                  );
                  prevLiteralEnd = mappedStart + 1;
                }
              }
            }
            expect(
              placed.toLeafRanges(0, rendered.length),
              flat.toLeafRanges(li, 0, rendered.length),
              reason: 'trial=$trial leaf=$li ranges',
            );
          }
        }
        expect(nonNullTrials, greaterThanOrEqualTo(200));
      },
    );

    // Mutation: ignore `LeafPiece.placeholderOffsets` and take every object
    // replacement character of the text as a placeholder (the slot count does
    // not match, so the leaf does not place).
    test('places a keycap beside an author-typed object replacement '
        'character from the offsets the leaf names', () {
      final List<PlacedPiece?>? placed = placeNestedPieces(
        'a $ph b K c',
        0,
        9,
        <LeafPiece>[
          LeafPiece(
            'a $ph b $ph c',
            <PlaceholderSlot>[
              const PlaceholderSlot(AtomKind.kbd, <LeafPiece>[
                LeafPiece('K', <PlaceholderSlot>[]),
              ]),
            ],
            placeholderOffsets: const <int>[6],
          ),
        ],
        const <GraphicAnchor>[],
        atoms: _packAtoms(<(int, int, AtomKind)>[(6, 7, AtomKind.kbd)]),
      );
      expect(placed, isNotNull);
      final PlacedPiece outer = placed!.single!;
      expect(outer.toLeafRanges(0, 9), <(int, int)>[(0, 6), (7, 9)]);
      expect(outer.toRendered(2, isEnd: false), 2);
      final PlacedPiece keycap = outer.perPlaceholder.single!.single;
      expect(keycap.renderedStart, 6);
      expect(keycap.toLeafRanges(6, 7), <(int, int)>[(0, 1)]);

      // Offsets that are not ascending, or that do not stand on an object
      // replacement character of the text, do not place.
      for (final List<int> offsets in <List<int>>[
        <int>[9],
        <int>[0],
        <int>[6, 2],
      ]) {
        expect(
          placeNestedPieces('a $ph b K c', 0, 9, <LeafPiece>[
            LeafPiece('a $ph b $ph c', <PlaceholderSlot>[
              for (int i = 0; i < offsets.length; i++)
                const PlaceholderSlot(AtomKind.none, <LeafPiece>[]),
            ], placeholderOffsets: offsets),
          ], const <GraphicAnchor>[]),
          isNull,
          reason: '$offsets',
        );
      }
    });

    // Mutation: pair slots with every inline atom in the run rather than only
    // outermost atoms (red on nested keycaps and `$a$<kbd>$b$</kbd>`).
    test('places keycaps in prose, nested keycaps, and nested inline math', () {
      final List<PlacedPiece?>? proseKbd = placeNestedPieces(
        'Press Ctrl',
        0,
        10,
        <LeafPiece>[
          LeafPiece('Press $ph', <PlaceholderSlot>[
            const PlaceholderSlot(AtomKind.kbd, <LeafPiece>[
              LeafPiece('Ctrl', <PlaceholderSlot>[]),
            ]),
          ]),
        ],
        const <GraphicAnchor>[],
        atoms: _packAtoms(<(int, int, AtomKind)>[(6, 10, AtomKind.kbd)]),
      );
      expect(proseKbd, isNotNull);
      final PlacedPiece outerProse = proseKbd!.single!;
      expect(outerProse.renderedStart, 0);
      expect(outerProse.renderedEnd, 10);
      expect(outerProse.toLeafRanges(0, 6), <(int, int)>[(0, 6)]);
      final PlacedPiece ctrl = outerProse.perPlaceholder.single!.single;
      expect(ctrl.renderedStart, 6);
      expect(ctrl.renderedEnd, 10);
      expect(ctrl.toLeafRanges(6, 10), <(int, int)>[(0, 4)]);

      // Nested keycaps: `<kbd>A <kbd>B</kbd></kbd>` -> `'A B'`.
      final List<PlacedPiece?>? nestedKbd = placeNestedPieces(
        'A B',
        0,
        3,
        <LeafPiece>[
          LeafPiece(ph, <PlaceholderSlot>[
            PlaceholderSlot(AtomKind.kbd, <LeafPiece>[
              LeafPiece('A $ph', <PlaceholderSlot>[
                const PlaceholderSlot(AtomKind.kbd, <LeafPiece>[
                  LeafPiece('B', <PlaceholderSlot>[]),
                ]),
              ]),
            ]),
          ]),
        ],
        const <GraphicAnchor>[],
        atoms: _packAtoms(<(int, int, AtomKind)>[
          (0, 3, AtomKind.kbd),
          (2, 3, AtomKind.kbd),
        ]),
      );
      expect(nestedKbd, isNotNull);
      final PlacedPiece outerA =
          nestedKbd!.single!.perPlaceholder.single!.single;
      expect(outerA.renderedStart, 0);
      expect(outerA.renderedEnd, 3);
      expect(outerA.toLeafRanges(0, 2), <(int, int)>[(0, 2)]);
      final PlacedPiece innerB = outerA.perPlaceholder.single!.single;
      expect(innerB.renderedStart, 2);
      expect(innerB.renderedEnd, 3);
      expect(innerB.toLeafRanges(2, 3), <(int, int)>[(0, 1)]);

      // `$a$<kbd>$b$</kbd>`: one formula at paragraph level and one inside kbd.
      final List<PlacedPiece?>? mathAndKbd = placeNestedPieces(
        'ab',
        0,
        2,
        <LeafPiece>[
          LeafPiece('$ph$ph', <PlaceholderSlot>[
            const PlaceholderSlot(AtomKind.inlineMath, <LeafPiece>[
              LeafPiece('', <PlaceholderSlot>[], isFormula: true),
            ]),
            PlaceholderSlot(AtomKind.kbd, <LeafPiece>[
              LeafPiece(ph, <PlaceholderSlot>[
                const PlaceholderSlot(AtomKind.inlineMath, <LeafPiece>[
                  LeafPiece('', <PlaceholderSlot>[], isFormula: true),
                ]),
              ]),
            ]),
          ]),
        ],
        const <GraphicAnchor>[],
        atoms: _packAtoms(<(int, int, AtomKind)>[
          (0, 1, AtomKind.inlineMath),
          (1, 2, AtomKind.kbd),
          (1, 2, AtomKind.inlineMath),
        ]),
      );
      expect(mathAndKbd, isNotNull);
      final PlacedPiece root = mathAndKbd!.single!;
      final PlacedPiece topFormula = root.perPlaceholder[0]!.single;
      expect(topFormula.renderedStart, 0);
      expect(topFormula.renderedEnd, 1);
      final PlacedPiece kbdLeaf = root.perPlaceholder[1]!.single;
      expect(kbdLeaf.renderedStart, 1);
      expect(kbdLeaf.renderedEnd, 2);
      final PlacedPiece innerFormula = kbdLeaf.perPlaceholder.single!.single;
      expect(innerFormula.renderedStart, 1);
      expect(innerFormula.renderedEnd, 2);
    });

    // Mutations:
    // (a) require a formula piece for every inlineMath atom (red on chip text);
    // (b) treat an empty inlineMath slot as a count mismatch (red on error).
    test(
      'places inline math source chips and empty error formulas beside keycaps',
      () {
        final List<PlacedPiece?>? chip = placeNestedPieces(
          'x^2K',
          0,
          4,
          <LeafPiece>[
            LeafPiece('$ph$ph', <PlaceholderSlot>[
              const PlaceholderSlot(AtomKind.inlineMath, <LeafPiece>[
                LeafPiece('x^2', <PlaceholderSlot>[]),
              ]),
              const PlaceholderSlot(AtomKind.kbd, <LeafPiece>[
                LeafPiece('K', <PlaceholderSlot>[]),
              ]),
            ]),
          ],
          const <GraphicAnchor>[],
          atoms: _packAtoms(<(int, int, AtomKind)>[
            (0, 3, AtomKind.inlineMath),
            (3, 4, AtomKind.kbd),
          ]),
        );
        expect(chip, isNotNull);
        final PlacedPiece chipMath = chip!.single!.perPlaceholder[0]!.single;
        expect(chipMath.renderedStart, 0);
        expect(chipMath.renderedEnd, 3);
        expect(chipMath.toLeafRanges(0, 3), <(int, int)>[(0, 3)]);
        final PlacedPiece chipK = chip.single!.perPlaceholder[1]!.single;
        expect(chipK.renderedStart, 3);
        expect(chipK.renderedEnd, 4);

        final List<PlacedPiece?>? errorMath = placeNestedPieces(
          r'\frac{aCtrl',
          0,
          11,
          <LeafPiece>[
            LeafPiece('$ph$ph', <PlaceholderSlot>[
              const PlaceholderSlot(AtomKind.inlineMath, <LeafPiece>[]),
              const PlaceholderSlot(AtomKind.kbd, <LeafPiece>[
                LeafPiece('Ctrl', <PlaceholderSlot>[]),
              ]),
            ]),
          ],
          const <GraphicAnchor>[],
          atoms: _packAtoms(<(int, int, AtomKind)>[
            (0, 7, AtomKind.inlineMath),
            (7, 11, AtomKind.kbd),
          ]),
        );
        expect(errorMath, isNotNull);
        expect(errorMath!.single!.perPlaceholder[0], isEmpty);
        final PlacedPiece ctrl = errorMath.single!.perPlaceholder[1]!.single;
        expect(ctrl.renderedStart, 7);
        expect(ctrl.renderedEnd, 11);
      },
    );

    // Mutation: place text pieces over the whole range ignoring GraphicAnchor
    // intervals (red on duplicate text inside and outside an anchor).
    test(
      'confines text placement to anchor intervals and rejects bad order',
      () {
        final List<PlacedPiece?>? afterDisplayMath = placeNestedPieces(
          'needle\n\nneedle',
          0,
          14,
          const <LeafPiece>[LeafPiece('needle', <PlaceholderSlot>[])],
          const <GraphicAnchor>[GraphicAnchor('m0', 0, 6, 'math')],
        );
        expect(afterDisplayMath, isNotNull);
        expect(afterDisplayMath!.single!.renderedStart, 8);
        expect(afterDisplayMath.single!.renderedEnd, 14);

        final List<PlacedPiece?>? beforeAnchor = placeNestedPieces(
          'foo_foo',
          0,
          7,
          const <LeafPiece>[LeafPiece('foo', <PlaceholderSlot>[])],
          const <GraphicAnchor>[GraphicAnchor('m1', 3, 7, 'math')],
        );
        expect(beforeAnchor, isNotNull);
        expect(beforeAnchor!.single!.renderedStart, 0);
        expect(beforeAnchor.single!.renderedEnd, 3);

        final List<PlacedPiece?>? flankingAnchor = placeNestedPieces(
          'fooXXXXfoo',
          0,
          10,
          const <LeafPiece>[
            LeafPiece('foo', <PlaceholderSlot>[]),
            LeafPiece('foo', <PlaceholderSlot>[]),
          ],
          const <GraphicAnchor>[GraphicAnchor('m2', 3, 7, 'diagram')],
        );
        expect(flankingAnchor, isNotNull);
        expect(flankingAnchor![0]!.renderedStart, 0);
        expect(flankingAnchor[0]!.renderedEnd, 3);
        expect(flankingAnchor[1]!.renderedStart, 7);
        expect(flankingAnchor[1]!.renderedEnd, 10);

        // Ambiguous single piece appearing in both free intervals returns null.
        expect(
          placeNestedPieces(
            'fooXXXXfoo',
            0,
            10,
            const <LeafPiece>[LeafPiece('foo', <PlaceholderSlot>[])],
            const <GraphicAnchor>[GraphicAnchor('m2', 3, 7, 'diagram')],
          ),
          isNull,
        );

        // Out-of-order, overlapping, empty, and out-of-bounds anchors return
        // null.
        expect(
          placeNestedPieces(
            '0123456789',
            0,
            10,
            const <LeafPiece>[LeafPiece('45', <PlaceholderSlot>[])],
            const <GraphicAnchor>[
              GraphicAnchor('b', 7, 9, 't2'),
              GraphicAnchor('a', 0, 3, 't1'),
            ],
          ),
          isNull,
        );
        expect(
          placeNestedPieces(
            '0123456789',
            0,
            10,
            const <LeafPiece>[LeafPiece('89', <PlaceholderSlot>[])],
            const <GraphicAnchor>[
              GraphicAnchor('a', 0, 5, 't1'),
              GraphicAnchor('b', 4, 7, 't2'),
            ],
          ),
          isNull,
        );
        expect(
          placeNestedPieces(
            '0123456789',
            0,
            10,
            const <LeafPiece>[LeafPiece('01', <PlaceholderSlot>[])],
            const <GraphicAnchor>[GraphicAnchor('a', 3, 3, 'empty')],
          ),
          isNull,
        );
        expect(
          placeNestedPieces(
            '0123456789',
            0,
            8,
            const <LeafPiece>[LeafPiece('01', <PlaceholderSlot>[])],
            const <GraphicAnchor>[GraphicAnchor('a', 6, 9, 'oob')],
          ),
          isNull,
        );
      },
    );

    // Mutation: pair only the run's direct slots without descending
    // transparently through AtomKind.none slots, or concatenate adjacent slots
    // before placing.
    test('descends transparently through none slots for keycaps, footnote lists, and adjacent labels', () {
      // Outer none slot holding `'a ￼'` whose child slot is `kbd('K')`.
      final List<PlacedPiece?>? noneWithKbd = placeNestedPieces(
        'a K',
        0,
        3,
        <LeafPiece>[
          LeafPiece(ph, <PlaceholderSlot>[
            PlaceholderSlot(AtomKind.none, <LeafPiece>[
              LeafPiece('a $ph', <PlaceholderSlot>[
                const PlaceholderSlot(AtomKind.kbd, <LeafPiece>[
                  LeafPiece('K', <PlaceholderSlot>[]),
                ]),
              ]),
            ]),
          ]),
        ],
        const <GraphicAnchor>[],
        atoms: _packAtoms(<(int, int, AtomKind)>[(2, 3, AtomKind.kbd)]),
      );
      expect(noneWithKbd, isNotNull);
      final PlacedPiece label =
          noneWithKbd!.single!.perPlaceholder.single!.single;
      expect(label.toLeafRanges(0, 2), <(int, int)>[(0, 2)]);
      expect(label.toRendered(0, isEnd: false), 0);
      expect(label.toRendered(2, isEnd: true), 2);
      final PlacedPiece nestedK = label.perPlaceholder.single!.single;
      expect(nestedK.renderedStart, 2);
      expect(nestedK.renderedEnd, 3);

      // Footnote-list shape: outer none slot holding `'item ￼'` (formula)
      // and `'b'` over `'item x^2\nb'`.
      final List<PlacedPiece?>? footnoteShape = placeNestedPieces(
        'item x^2\nb',
        0,
        10,
        <LeafPiece>[
          LeafPiece(ph, <PlaceholderSlot>[
            PlaceholderSlot(AtomKind.none, <LeafPiece>[
              LeafPiece('item $ph', <PlaceholderSlot>[
                const PlaceholderSlot(AtomKind.inlineMath, <LeafPiece>[
                  LeafPiece('', <PlaceholderSlot>[], isFormula: true),
                ]),
              ]),
              const LeafPiece('b', <PlaceholderSlot>[]),
            ]),
          ]),
        ],
        const <GraphicAnchor>[],
        atoms: _packAtoms(<(int, int, AtomKind)>[(5, 8, AtomKind.inlineMath)]),
      );
      expect(footnoteShape, isNotNull);
      final List<PlacedPiece> listLeaves =
          footnoteShape!.single!.perPlaceholder.single!;
      expect(listLeaves, hasLength(2));
      expect(listLeaves[0].toLeafRanges(0, 5), <(int, int)>[(0, 5)]);
      expect(listLeaves[0].perPlaceholder.single!.single.renderedStart, 5);
      expect(listLeaves[0].perPlaceholder.single!.single.renderedEnd, 8);
      expect(listLeaves[1].renderedStart, 9);
      expect(listLeaves[1].renderedEnd, 10);

      // `<abbr title="t">a</abbr><kbd>a</kbd>` over `'aa'`.
      final List<PlacedPiece?>? adjacentAbbrKbd = placeNestedPieces(
        'aa',
        0,
        2,
        <LeafPiece>[
          LeafPiece('$ph$ph', <PlaceholderSlot>[
            const PlaceholderSlot(AtomKind.none, <LeafPiece>[
              LeafPiece('a', <PlaceholderSlot>[]),
            ]),
            const PlaceholderSlot(AtomKind.kbd, <LeafPiece>[
              LeafPiece('a', <PlaceholderSlot>[]),
            ]),
          ]),
        ],
        const <GraphicAnchor>[],
        atoms: _packAtoms(<(int, int, AtomKind)>[(1, 2, AtomKind.kbd)]),
      );
      expect(adjacentAbbrKbd, isNotNull);
      final PlacedPiece abbrRoot = adjacentAbbrKbd!.single!;
      expect(abbrRoot.perPlaceholder[0]!.single.renderedStart, 0);
      expect(abbrRoot.perPlaceholder[0]!.single.renderedEnd, 1);
      expect(abbrRoot.perPlaceholder[1]!.single.renderedStart, 1);
      expect(abbrRoot.perPlaceholder[1]!.single.renderedEnd, 2);
    });

    // Mutations:
    // (a) pair only kbd/inlineMath atoms so none slots search across image alt
    //     text (red on `HTMLaltHTML` and `image + none('a')` over `'aa'`);
    // (b) place builder text inside image slots by text search (red on
    //     non-empty image slot);
    // (c) skip unpaired image atoms (red on unpaired image atom);
    // (d) fail the whole parent instead of keeping slot failure local.
    test('image atoms bound gaps, reject builder text locally, and require exact pairing', () {
      // Image between two identical none labels over `'HTMLaltHTML'`.
      final List<PlacedPiece?>? imageBetween = placeNestedPieces(
        'HTMLaltHTML',
        0,
        11,
        <LeafPiece>[
          LeafPiece('$ph$ph$ph', <PlaceholderSlot>[
            const PlaceholderSlot(AtomKind.none, <LeafPiece>[
              LeafPiece('HTML', <PlaceholderSlot>[]),
            ]),
            const PlaceholderSlot(AtomKind.image, <LeafPiece>[]),
            const PlaceholderSlot(AtomKind.none, <LeafPiece>[
              LeafPiece('HTML', <PlaceholderSlot>[]),
            ]),
          ]),
        ],
        const <GraphicAnchor>[],
        atoms: _packAtoms(<(int, int, AtomKind)>[(4, 7, AtomKind.image)]),
      );
      expect(imageBetween, isNotNull);
      final PlacedPiece betweenRoot = imageBetween!.single!;
      expect(betweenRoot.perPlaceholder[0]!.single.renderedStart, 0);
      expect(betweenRoot.perPlaceholder[0]!.single.renderedEnd, 4);
      expect(betweenRoot.perPlaceholder[1], isEmpty);
      expect(betweenRoot.perPlaceholder[2]!.single.renderedStart, 7);
      expect(betweenRoot.perPlaceholder[2]!.single.renderedEnd, 11);

      // `![a](x.png)<kbd>a</kbd>` over `'aa'`.
      final List<PlacedPiece?>? imageBeforeKbd = placeNestedPieces(
        'aa',
        0,
        2,
        <LeafPiece>[
          LeafPiece('$ph$ph', <PlaceholderSlot>[
            const PlaceholderSlot(AtomKind.image, <LeafPiece>[]),
            const PlaceholderSlot(AtomKind.kbd, <LeafPiece>[
              LeafPiece('a', <PlaceholderSlot>[]),
            ]),
          ]),
        ],
        const <GraphicAnchor>[],
        atoms: _packAtoms(<(int, int, AtomKind)>[
          (0, 1, AtomKind.image),
          (1, 2, AtomKind.kbd),
        ]),
      );
      expect(imageBeforeKbd, isNotNull);
      final PlacedPiece imgKbdRoot = imageBeforeKbd!.single!;
      expect(imgKbdRoot.perPlaceholder[0], isEmpty);
      expect(imgKbdRoot.perPlaceholder[1]!.single.renderedStart, 1);
      expect(imgKbdRoot.perPlaceholder[1]!.single.renderedEnd, 2);

      // Image bounding an adjacent none slot holding `'a'` over `'aa'`.
      final List<PlacedPiece?>? imageBeforeNone = placeNestedPieces(
        'aa',
        0,
        2,
        <LeafPiece>[
          LeafPiece('$ph$ph', <PlaceholderSlot>[
            const PlaceholderSlot(AtomKind.image, <LeafPiece>[]),
            const PlaceholderSlot(AtomKind.none, <LeafPiece>[
              LeafPiece('a', <PlaceholderSlot>[]),
            ]),
          ]),
        ],
        const <GraphicAnchor>[],
        atoms: _packAtoms(<(int, int, AtomKind)>[(0, 1, AtomKind.image)]),
      );
      expect(imageBeforeNone, isNotNull);
      final PlacedPiece imgNoneRoot = imageBeforeNone!.single!;
      expect(imgNoneRoot.perPlaceholder[0], isEmpty);
      expect(imgNoneRoot.perPlaceholder[1]!.single.renderedStart, 1);
      expect(imgNoneRoot.perPlaceholder[1]!.single.renderedEnd, 2);

      // Image slot holding builder text beside a kbd slot fails locally while
      // the kbd slot still places.
      final List<PlacedPiece?>? imageWithText = placeNestedPieces(
        'altK',
        0,
        4,
        <LeafPiece>[
          LeafPiece('$ph$ph', <PlaceholderSlot>[
            const PlaceholderSlot(AtomKind.image, <LeafPiece>[
              LeafPiece('alt', <PlaceholderSlot>[]),
            ]),
            const PlaceholderSlot(AtomKind.kbd, <LeafPiece>[
              LeafPiece('K', <PlaceholderSlot>[]),
            ]),
          ]),
        ],
        const <GraphicAnchor>[],
        atoms: _packAtoms(<(int, int, AtomKind)>[
          (0, 3, AtomKind.image),
          (3, 4, AtomKind.kbd),
        ]),
      );
      expect(imageWithText, isNotNull);
      final PlacedPiece imgTextRoot = imageWithText!.single!;
      expect(imgTextRoot.perPlaceholder[0], isNull);
      expect(imgTextRoot.perPlaceholder[1]!.single.renderedStart, 3);
      expect(imgTextRoot.perPlaceholder[1]!.single.renderedEnd, 4);

      // Unpaired image atom fails the run while keeping the parent placed.
      final List<PlacedPiece?>? unpairedImage = placeNestedPieces(
        'x aK y',
        0,
        6,
        <LeafPiece>[
          LeafPiece('x $ph y', <PlaceholderSlot>[
            const PlaceholderSlot(AtomKind.kbd, <LeafPiece>[
              LeafPiece('K', <PlaceholderSlot>[]),
            ]),
          ]),
        ],
        const <GraphicAnchor>[],
        atoms: _packAtoms(<(int, int, AtomKind)>[
          (2, 3, AtomKind.image),
          (3, 4, AtomKind.kbd),
        ]),
      );
      expect(unpairedImage, isNotNull);
      final PlacedPiece unpairedRoot = unpairedImage!.single!;
      expect(unpairedRoot.toLeafRanges(0, 2), <(int, int)>[(0, 2)]);
      expect(unpairedRoot.toLeafRanges(4, 6), <(int, int)>[(3, 5)]);
      expect(unpairedRoot.perPlaceholder.single, isNull);
    });

    // Mutations:
    // (a) pair slots by position without comparing kinds;
    // (b) return null for the whole parent when a nested slot fails.
    test(
      'keeps slot kind mismatches and missing nested text local to their slot',
      () {
        final List<PlacedPiece?>? kindMismatch = placeNestedPieces(
          'a x b K c',
          0,
          9,
          <LeafPiece>[
            LeafPiece('a $ph b $ph c', <PlaceholderSlot>[
              const PlaceholderSlot(AtomKind.kbd, <LeafPiece>[
                LeafPiece('x', <PlaceholderSlot>[]),
              ]),
              const PlaceholderSlot(AtomKind.kbd, <LeafPiece>[
                LeafPiece('K', <PlaceholderSlot>[]),
              ]),
            ]),
          ],
          const <GraphicAnchor>[],
          atoms: _packAtoms(<(int, int, AtomKind)>[
            (2, 3, AtomKind.inlineMath),
            (6, 7, AtomKind.kbd),
          ]),
        );
        expect(kindMismatch, isNotNull);
        final PlacedPiece root = kindMismatch!.single!;
        expect(root.perPlaceholder[0], isNull);
        expect(root.perPlaceholder[1]!.single.renderedStart, 6);
        expect(root.perPlaceholder[1]!.single.renderedEnd, 7);

        final List<PlacedPiece?>? missingInner = placeNestedPieces(
          'a Ctrl b',
          0,
          8,
          <LeafPiece>[
            LeafPiece('a $ph b', <PlaceholderSlot>[
              const PlaceholderSlot(AtomKind.kbd, <LeafPiece>[
                LeafPiece('Alt', <PlaceholderSlot>[]),
              ]),
            ]),
          ],
          const <GraphicAnchor>[],
          atoms: _packAtoms(<(int, int, AtomKind)>[(2, 6, AtomKind.kbd)]),
        );
        expect(missingInner, isNotNull);
        expect(missingInner!.single!.toLeafRanges(0, 2), <(int, int)>[(0, 2)]);
        expect(missingInner.single!.toLeafRanges(6, 8), <(int, int)>[(3, 5)]);
        expect(missingInner.single!.perPlaceholder.single, isNull);
      },
    );

    // Mutation: restore the `aStart < activeKbdEnd` only test in `_placeSlotRun`
    // (fails because the trailing zero-length image is pushed as an outer atom
    // and the run goes null).
    test('absorbs trailing zero-length image inside a keycap', () {
      final List<PlacedPiece?>? result = placeNestedPieces(
        'Ctrl',
        0,
        4,
        <LeafPiece>[
          LeafPiece(ph, <PlaceholderSlot>[
            PlaceholderSlot(AtomKind.kbd, <LeafPiece>[
              LeafPiece('Ctrl$ph', <PlaceholderSlot>[
                const PlaceholderSlot(AtomKind.image, <LeafPiece>[]),
              ]),
            ]),
          ]),
        ],
        const <GraphicAnchor>[],
        atoms: _packAtoms(<(int, int, AtomKind)>[
          (0, 4, AtomKind.kbd),
          (4, 4, AtomKind.image),
        ]),
      );
      expect(result, isNotNull);
      final PlacedPiece kbd = result!.single!.perPlaceholder.single!.single;
      expect(kbd.renderedStart, 0);
      expect(kbd.renderedEnd, 4);
      expect(kbd.toLeafRanges(0, 4), <(int, int)>[(0, 4)]);
      expect(kbd.perPlaceholder.single, isEmpty);
    });

    // Mutation: restore the `aStart < activeKbdEnd` only test in `_placeSlotRun`
    // (fails because the zero-length image at `(0, 0)` is pushed as an outer
    // atom and the run goes null).
    test('absorbs zero-length image inside an otherwise empty keycap', () {
      final List<PlacedPiece?>? result = placeNestedPieces(
        '',
        0,
        0,
        <LeafPiece>[
          LeafPiece(ph, <PlaceholderSlot>[
            PlaceholderSlot(AtomKind.kbd, <LeafPiece>[
              LeafPiece(ph, <PlaceholderSlot>[
                const PlaceholderSlot(AtomKind.image, <LeafPiece>[]),
              ]),
            ]),
          ]),
        ],
        const <GraphicAnchor>[],
        atoms: _packAtoms(<(int, int, AtomKind)>[
          (0, 0, AtomKind.kbd),
          (0, 0, AtomKind.image),
        ]),
      );
      expect(result, isNotNull);
      final PlacedPiece kbd = result!.single!.perPlaceholder.single!.single;
      expect(kbd.renderedStart, 0);
      expect(kbd.renderedEnd, 0);
      expect(kbd.perPlaceholder.single, isEmpty);
    });

    // Mutation: drop the descendant budget check in `_placeSlotRun` and always
    // absorb a trailing zero-length atom (turns this case null).
    test('keeps a trailing zero-length image outer after a closed keycap', () {
      final List<PlacedPiece?>? result = placeNestedPieces(
        'Ctrl',
        0,
        4,
        <LeafPiece>[
          LeafPiece('$ph$ph', <PlaceholderSlot>[
            const PlaceholderSlot(AtomKind.kbd, <LeafPiece>[
              LeafPiece('Ctrl', <PlaceholderSlot>[]),
            ]),
            const PlaceholderSlot(AtomKind.image, <LeafPiece>[]),
          ]),
        ],
        const <GraphicAnchor>[],
        atoms: _packAtoms(<(int, int, AtomKind)>[
          (0, 4, AtomKind.kbd),
          (4, 4, AtomKind.image),
        ]),
      );
      expect(result, isNotNull);
      final PlacedPiece root = result!.single!;
      final PlacedPiece kbd = root.perPlaceholder[0]!.single;
      expect(kbd.renderedStart, 0);
      expect(kbd.renderedEnd, 4);
      expect(kbd.toLeafRanges(0, 4), <(int, int)>[(0, 4)]);
      expect(root.perPlaceholder[1], isEmpty);
    });

    // Mutation: restore the plain `nonEmptyCount == 1` condition in `flushRun`
    // (leaves the keycap slot null because the inter-block newlines form a
    // second non-empty interval).
    test('places a placeholder-only kbd leaf beside a GraphicAnchor', () {
      final List<PlacedPiece?>? result = placeNestedPieces(
        'Hello\n\nx + 1\n\nCtrl',
        0,
        18,
        <LeafPiece>[
          const LeafPiece('Hello', <PlaceholderSlot>[]),
          LeafPiece(ph, <PlaceholderSlot>[
            const PlaceholderSlot(AtomKind.kbd, <LeafPiece>[
              LeafPiece('Ctrl', <PlaceholderSlot>[]),
            ]),
          ]),
        ],
        <GraphicAnchor>[GraphicAnchor('g', 7, 12, Object())],
        atoms: _packAtoms(<(int, int, AtomKind)>[(14, 18, AtomKind.kbd)]),
      );
      expect(result, isNotNull);
      final List<PlacedPiece>? kbdSlot = result![1]!.perPlaceholder.single;
      expect(kbdSlot, isNotNull);
      expect(kbdSlot!.single.renderedStart, 14);
      expect(kbdSlot.single.renderedEnd, 18);
      expect(kbdSlot.single.toLeafRanges(14, 18), <(int, int)>[(0, 4)]);
    });

    // Mutation: restore the plain `nonEmptyCount == 1` condition in `flushRun`
    // (leaves the inline-math slot null because the inter-block newlines form a
    // second non-empty interval).
    test(
      'places a placeholder-only inline-math leaf beside a GraphicAnchor',
      () {
        final List<PlacedPiece?>? result = placeNestedPieces(
          'Hello\n\nx + 1\n\nx',
          0,
          15,
          <LeafPiece>[
            const LeafPiece('Hello', <PlaceholderSlot>[]),
            LeafPiece(ph, <PlaceholderSlot>[
              const PlaceholderSlot(AtomKind.inlineMath, <LeafPiece>[
                LeafPiece('x', <PlaceholderSlot>[]),
              ]),
            ]),
          ],
          <GraphicAnchor>[GraphicAnchor('g', 7, 12, Object())],
          atoms: _packAtoms(<(int, int, AtomKind)>[
            (14, 15, AtomKind.inlineMath),
          ]),
        );
        expect(result, isNotNull);
        final List<PlacedPiece>? mathSlot = result![1]!.perPlaceholder.single;
        expect(mathSlot, isNotNull);
        expect(mathSlot!.single.renderedStart, 14);
        expect(mathSlot.single.renderedEnd, 15);
        expect(mathSlot.single.toLeafRanges(14, 15), <(int, int)>[(0, 1)]);
      },
    );

    // Mutation: apply the last candidate interval instead of requiring a single
    // surviving non-whitespace or atom-bearing interval (places the slot when
    // both sides of the anchor carry visible text).
    test('leaves a placeholder-only leaf null when two anchor intervals hold non-whitespace text', () {
      final List<PlacedPiece?>? result = placeNestedPieces(
        'Hello A\n\nx + 1\n\nB',
        0,
        17,
        <LeafPiece>[
          const LeafPiece('Hello', <PlaceholderSlot>[]),
          LeafPiece(ph, <PlaceholderSlot>[
            const PlaceholderSlot(AtomKind.none, <LeafPiece>[
              LeafPiece('B', <PlaceholderSlot>[]),
            ]),
          ]),
        ],
        <GraphicAnchor>[GraphicAnchor('g', 9, 14, Object())],
      );
      expect(result, isNotNull);
      final PlacedPiece trailing = result![1]!;
      expect(trailing.perPlaceholder.single, isNull);
      expect(trailing.renderedStart, 5);
      expect(trailing.renderedEnd, 17);
    });

    // Mutation: make a failing gap mark the whole run unplaced or invalidate
    // every none slot (turns the keycap or Y entry null).
    test('keeps a failing gap local while placing sibling keycap and trailing none slots', () {
      final List<PlacedPiece?>? result = placeNestedPieces(
        'CtrlY',
        0,
        5,
        <LeafPiece>[
          LeafPiece('$ph$ph$ph', <PlaceholderSlot>[
            const PlaceholderSlot(AtomKind.none, <LeafPiece>[
              LeafPiece('Q', <PlaceholderSlot>[]),
            ]),
            const PlaceholderSlot(AtomKind.kbd, <LeafPiece>[
              LeafPiece('Ctrl', <PlaceholderSlot>[]),
            ]),
            const PlaceholderSlot(AtomKind.none, <LeafPiece>[
              LeafPiece('Y', <PlaceholderSlot>[]),
            ]),
          ]),
        ],
        const <GraphicAnchor>[],
        atoms: _packAtoms(<(int, int, AtomKind)>[(0, 4, AtomKind.kbd)]),
      );
      expect(result, isNotNull);
      final PlacedPiece root = result!.single!;
      expect(root.perPlaceholder[0], isNull);
      final PlacedPiece kbd = root.perPlaceholder[1]!.single;
      expect(kbd.renderedStart, 0);
      expect(kbd.renderedEnd, 4);
      expect(kbd.toLeafRanges(0, 4), <(int, int)>[(0, 4)]);
      final PlacedPiece trailingY = root.perPlaceholder[2]!.single;
      expect(trailingY.renderedStart, 4);
      expect(trailingY.renderedEnd, 5);
      expect(trailingY.toLeafRanges(4, 5), <(int, int)>[(0, 1)]);
    });
  });

  group('atomKindOfPlaceholder on mounted paragraphs', () {
    // Mutations:
    // (a) revert MarkdownAtomKey to object-identity equality (unmounts the
    //     linked placeholder's FocusableActionDetector across rebuilds);
    // (b) key atoms only when unlinked (linked keycap / math / image reads
    //     AtomKind.none);
    // (c) wrap a keyed engine root in Padding or KeyedSubtree (fails
    //     engine-root type assertions).
    testWidgets(
      'tags kbd, built-in math (cold and warm), math chip, and mathInlineBuilder with zero extra elements on engine roots',
      (WidgetTester tester) async {
        // 1. Keycaps: two siblings + linked keycap in one paragraph.
        await tester.pumpWidget(
          _mountedView(
            'Press <kbd>A</kbd>+<kbd>B</kbd> '
            '[<kbd>Ctrl</kbd>](https://example.com)\n',
          ),
        );
        final Element kbdLeaf = _richTextLeaves(tester).first;
        expect(_slotKindsOf(kbdLeaf), <AtomKind>[
          AtomKind.kbd,
          AtomKind.kbd,
          AtomKind.kbd,
        ]);
        _expectAtomKeyedTypes(kbdLeaf, const <String>[
          'Semantics',
          'Semantics',
          '_InlineLink',
        ]);

        // 2. Built-in inline math (cold path before font load, then warm path).
        final bool startedCold = TexMathFontBundle.cachedMathFont == null;
        await tester.pumpWidget(
          _mountedView(
            'a \$x^2\$ [\$y\$](https://example.com) b\n',
            viewKey: UniqueKey(),
          ),
        );
        final Element coldMathLeaf = _richTextLeaves(tester).first;
        expect(_slotKindsOf(coldMathLeaf), <AtomKind>[
          AtomKind.inlineMath,
          AtomKind.inlineMath,
        ]);
        _expectAtomKeyedTypes(coldMathLeaf, const <String>[
          'TexMathTheme',
          '_InlineLink',
        ]);

        if (startedCold) {
          await tester.runAsync(TexMathFontBundle.loadMathFont);
        }
        expect(TexMathFontBundle.cachedMathFont, isNotNull);

        await tester.pumpWidget(
          _mountedView(
            'a \$x^2\$ [\$y\$](https://example.com) b\n',
            viewKey: UniqueKey(),
          ),
        );
        final Element warmMathLeaf = _richTextLeaves(tester).first;
        expect(_slotKindsOf(warmMathLeaf), <AtomKind>[
          AtomKind.inlineMath,
          AtomKind.inlineMath,
        ]);
        _expectAtomKeyedTypes(warmMathLeaf, const <String>[
          'TexMathTheme',
          '_InlineLink',
        ]);

        // 3. Math source chip fallback (`enableBuiltInMath: false`).
        await tester.pumpWidget(
          _mountedView(
            'a \$x^2\$ [\$y\$](https://example.com) b\n',
            viewKey: UniqueKey(),
            delegates: const MarkdownBuilderDelegates(enableBuiltInMath: false),
          ),
        );
        final Element chipLeaf = _richTextLeaves(tester).first;
        expect(_slotKindsOf(chipLeaf), <AtomKind>[
          AtomKind.inlineMath,
          AtomKind.inlineMath,
        ]);
        _expectAtomKeyedTypes(chipLeaf, const <String>[
          'Semantics',
          '_InlineLink',
        ]);

        // 4. Consumer `mathInlineBuilder` returning a `WidgetSpan`.
        await tester.pumpWidget(
          _mountedView(
            'a \$x^2\$ b\n',
            viewKey: UniqueKey(),
            delegates: const MarkdownBuilderDelegates(
              mathInlineBuilder: _customMathWidgetSpan,
            ),
          ),
        );
        final Element customMathLeaf = _richTextLeaves(tester).first;
        expect(_slotKindsOf(customMathLeaf), <AtomKind>[AtomKind.inlineMath]);
        expect(_atomKeyedWidgetTypes(customMathLeaf), const <Type>[
          KeyedSubtree,
        ]);

        // 5. Rebuilding a linked atom placeholder preserves its link state
        // because MarkdownAtomKey compares by AtomKind.
        const MarkdownBuilderDelegates askLink = MarkdownBuilderDelegates(
          imagePolicy: MarkdownImagePolicy.ask,
          onTapLink: _noopLinkTap,
        );
        const String linkedRemote =
            '[![logo](https://example.com/a.png)](https://example.com)\n';
        final Key rebuildKey = UniqueKey();
        await tester.pumpWidget(
          _mountedView(
            linkedRemote,
            viewKey: rebuildKey,
            delegates: askLink,
            remoteImagesApproved: false,
            selectable: false,
          ),
        );
        expect(find.text('Load remote images'), findsOneWidget);
        expect(_slotKindsOf(_richTextLeaves(tester).first), <AtomKind>[
          AtomKind.image,
        ]);
        final State detectorBefore = tester.state(
          find
              .descendant(
                of: find.byType(MarkdownView),
                matching: find.byType(FocusableActionDetector),
              )
              .first,
        );

        await tester.pumpWidget(
          _mountedView(
            linkedRemote,
            viewKey: rebuildKey,
            delegates: askLink,
            remoteImagesApproved: true,
            selectable: false,
          ),
        );
        await tester.pump();
        expect(find.text('Load remote images'), findsNothing);
        expect(_slotKindsOf(_richTextLeaves(tester).first), <AtomKind>[
          AtomKind.image,
        ]);
        final State detectorAfter = tester.state(
          find.descendant(
            of: find.byType(MarkdownView),
            matching: find.byType(FocusableActionDetector),
          ),
        );
        expect(detectorAfter, same(detectorBefore));
      },
    );

    // Mutations:
    // (a) tag PictureInlineNode via its synthetic ImageNode (picture reads
    //     image);
    // (b) hardcode AtomKind.image instead of reading atomKindOf (floatedImage
    //     reads image);
    // (c) omit KeyedSubtree on unwrapped image.custom in _drawLinkedImage
    //     (`[ <kbd>![](x.png)</kbd> ](u)` reads none);
    // (d) wrap a keyed engine image root in Padding or KeyedSubtree (fails
    //     engine-root type assertions).
    testWidgets(
      'tags images, pictures, floated images, and linked nested consumer images',
      (WidgetTester tester) async {
        const MarkdownUrlPolicy dataImagePolicy = MarkdownUrlPolicy.strict(
          allowSafeImageDataUrls: true,
        );
        const MarkdownOptions github = MarkdownOptions.github(
          imageUrlPolicy: dataImagePolicy,
        );

        // Engine image paths: disallowed URL, remote blocked, local, data URI,
        // linked, non-baseline `<img align="middle">`, `<picture>`, and floated
        // `<img>`.
        const String mediaSource =
            'a ![bad](javascript:alert(1)) '
            '![rem](https://example.com/a.png) '
            '![loc](x.png) '
            '![px]($_tinyPngDataUrl) '
            '[![lnk](x.png)](https://example.com) '
            '<img align="middle" alt="m" src="x.png"> '
            '<picture><source media="(prefers-color-scheme: dark)" '
            'srcset="d.png"><img alt="p" src="x.png"></picture> '
            '<img src="x.png" align="left"> b\n';
        final MarkdownController controller = MarkdownController();
        addTearDown(controller.dispose);
        await tester.pumpWidget(
          _mountedView(
            mediaSource,
            options: github,
            controller: controller,
            delegates: const MarkdownBuilderDelegates(
              imageUrlPolicy: dataImagePolicy,
            ),
          ),
        );
        final ParagraphNode para =
            controller.document.blocks.single as ParagraphNode;
        expect(para.children.whereType<PictureInlineNode>(), hasLength(1));

        final Element mediaLeaf = _richTextLeaves(tester).first;
        expect(_slotKindsOf(mediaLeaf), <AtomKind>[
          AtomKind.image,
          AtomKind.image,
          AtomKind.image,
          AtomKind.image,
          AtomKind.image,
          AtomKind.image,
          AtomKind.picture,
          AtomKind.floatedImage,
        ]);
        _expectAtomKeyedTypes(mediaLeaf, const <String>[
          'MarkdownPercentSizedImage',
          'MarkdownPercentSizedImage',
          'MarkdownPercentSizedImage',
          'MarkdownPercentSizedImage',
          '_InlineLink',
          '_InlineMediaBaselineBox',
          'MarkdownPercentSizedImage',
          'MarkdownPercentSizedImage',
        ]);

        // `imageBuilder` and outside-link `imageRequestBuilder` put the key on
        // the existing Builder with zero extra wrappers.
        await tester.pumpWidget(
          _mountedView(
            'a ![alt](x.png) b\n',
            viewKey: UniqueKey(),
            delegates: const MarkdownBuilderDelegates(imageBuilder: _boxImage),
          ),
        );
        final Element imgBuilderLeaf = _richTextLeaves(tester).first;
        expect(_slotKindsOf(imgBuilderLeaf), <AtomKind>[AtomKind.image]);
        final List<Type> imgKeyed = _atomKeyedWidgetTypes(imgBuilderLeaf);
        expect(imgKeyed, isNot(contains(KeyedSubtree)));
        expect(imgKeyed, const <Type>[Builder]);

        await tester.pumpWidget(
          _mountedView(
            'a ![alt](x.png) b\n',
            viewKey: UniqueKey(),
            delegates: const MarkdownBuilderDelegates(
              imageRequestBuilder: _boxImageRequest,
            ),
          ),
        );
        final Element reqBuilderLeaf = _richTextLeaves(tester).first;
        expect(_slotKindsOf(reqBuilderLeaf), <AtomKind>[AtomKind.image]);
        final List<Type> reqKeyed = _atomKeyedWidgetTypes(reqBuilderLeaf);
        expect(reqKeyed, isNot(contains(KeyedSubtree)));
        expect(reqKeyed, const <Type>[Builder]);

        // Image inside `<kbd>` and inside inline `<sup>` inside a live link
        // with an `imageRequestBuilder` returning an unwrapped `SizedBox`
        // (nested Markdown inside `<kbd>` parses under `resolveHtml: true`).
        await tester.pumpWidget(
          _mountedView(
            'a [<kbd>![](x.png)</kbd>](https://example.com) '
            '[<sup>![](x.png)</sup>](https://example.com) b\n',
            viewKey: UniqueKey(),
            options: github,
            delegates: const MarkdownBuilderDelegates(
              imageRequestBuilder: _boxImageRequest,
            ),
          ),
        );
        final List<Element> nestedLeaves = _richTextLeaves(tester);
        expect(nestedLeaves, hasLength(2));
        expect(_slotKindsOf(nestedLeaves[0]), <AtomKind>[
          AtomKind.kbd,
          AtomKind.image,
        ]);
        expect(_slotKindsOf(nestedLeaves[1]), <AtomKind>[AtomKind.image]);
        final List<Element> outerSlots = _directChildren(nestedLeaves[0]);
        expect(outerSlots, hasLength(2));
        expect(
          <String>[
            for (final Type t in _atomKeyedWidgetTypes(nestedLeaves[0])) '$t',
          ],
          const <String>['_InlineLink', 'KeyedSubtree', '_InlineLink'],
        );
        _expectAtomKeyedTypes(outerSlots[1], const <String>['_InlineLink']);
        expect(_atomKeyedWidgetTypes(nestedLeaves[1]), const <Type>[
          KeyedSubtree,
        ]);
      },
    );

    // Mutation: fail to stop atomKindOfPlaceholder at MarkdownTextLeaf (outer
    // `<abbr title="t"><kbd>K</kbd></abbr>` placeholder misreads AtomKind.kbd).
    testWidgets(
      'returns AtomKind.none for abbr, keeps scripts, footnotes, and anchors inline, and stops at MarkdownTextLeaf',
      (WidgetTester tester) async {
        await tester.pumpWidget(
          _mountedView(
            'a <sup>2</sup> <sub>2</sub> '
            '<abbr title="t">HTML</abbr> [^1] <a id="anc"></a> b\n\n'
            '[^1]: note\n',
            delegates: const MarkdownBuilderDelegates(abbrBuilder: _boxAbbr),
          ),
        );
        final Element nonAtomLeaf = _richTextLeaves(tester).first;
        expect(_slotKindsOf(nonAtomLeaf), <AtomKind>[AtomKind.none]);

        // Inline `<sup>` adds no placeholder around `<kbd>`, so the outer leaf
        // carries the `<kbd>` slot directly.
        await tester.pumpWidget(
          _mountedView('a <sup><kbd>K</kbd></sup> b\n', viewKey: UniqueKey()),
        );
        final List<Element> supKbdLeaves = _richTextLeaves(tester);
        expect(supKbdLeaves, hasLength(2));
        expect(_slotKindsOf(supKbdLeaves[0]), <AtomKind>[AtomKind.kbd]);
        expect(_slotKindsOf(supKbdLeaves[1]), isEmpty);

        // Nested atom inside a `none` container: the outer `abbrBuilder`
        // placeholder reads `none` while its own text leaf's `<kbd>`
        // placeholder reads `kbd`.
        await tester.pumpWidget(
          _mountedView(
            'a <abbr title="t"><kbd>K</kbd></abbr> b\n',
            viewKey: UniqueKey(),
            delegates: const MarkdownBuilderDelegates(abbrBuilder: _boxAbbr),
          ),
        );
        final List<Element> abbrKbdLeaves = _richTextLeaves(tester);
        expect(abbrKbdLeaves, hasLength(3));
        expect(_slotKindsOf(abbrKbdLeaves[0]), <AtomKind>[AtomKind.none]);
        expect(_slotKindsOf(abbrKbdLeaves[1]), <AtomKind>[AtomKind.kbd]);
        expect(_slotKindsOf(abbrKbdLeaves[2]), isEmpty);
      },
    );
  });

  group('highlightInlineSpan', () {
    const Color match = Color(0xFFFFFF00);
    const Color current = Color(0xFFFF8800);
    const MarkdownFindPaint paint = MarkdownFindPaint(
      match: match,
      current: current,
      surface: Color(0xFFFFFFFF),
    );

    test('splits text, keeps the recognizer, paints the current colour', () {
      final TextSpan base = TextSpan(
        text: 'hello world',
        style: const TextStyle(fontSize: 10),
        mouseCursor: SystemMouseCursors.click,
      );
      final ({InlineSpan span, List<(int, int, Color)> parts}) result =
          highlightInlineSpan(base, <(int, int)>[(0, 5), (6, 11)], 1, paint);
      final InlineSpan out = result.span;
      final List<TextSpan> parts = (out as TextSpan).children!.cast<TextSpan>();
      expect(parts.map((TextSpan s) => s.text), <String?>[
        'hello',
        ' ',
        'world',
      ]);
      expect(parts[0].style!.backgroundColor, match);
      expect(parts[1].style, isNull);
      expect(parts[2].style!.backgroundColor, current);
      expect(result.parts, <(int, int, Color)>[
        (0, 5, match),
        (6, 11, current),
      ]);
      // Opaque yellow and orange over white both take black text and lines.
      expect(parts[0].style!.color, const Color(0xFF000000));
      expect(parts[0].style!.decorationColor, const Color(0xFF000000));
      expect(
        parts.every((TextSpan s) => s.mouseCursor == SystemMouseCursors.click),
        isTrue,
      );
      expect(out.toPlainText(), 'hello world');
    });

    test('colours a part under an inherited foreground paint through '
        'foreground, never color', () {
      const Color black = Color(0xFF000000);
      final TextSpan base = TextSpan(
        style: TextStyle(foreground: Paint()..color = const Color(0xFFCC0000)),
        children: const <InlineSpan>[
          TextSpan(text: 'needle'),
          TextSpan(
            text: 'needle',
            style: TextStyle(fontStyle: FontStyle.italic),
          ),
        ],
      );
      final InlineSpan out = highlightInlineSpan(
        base,
        <(int, int)>[(0, 6), (6, 12)],
        2,
        paint,
      ).span;
      final List<TextStyle> styles = <TextStyle>[
        for (final InlineSpan child in (out as TextSpan).children!)
          for (final InlineSpan part in (child as TextSpan).children!)
            (part as TextSpan).style!,
      ];
      expect(styles, hasLength(2));
      for (final TextStyle style in styles) {
        expect(style.color, isNull);
        expect(style.foreground!.color, black);
        expect(style.decorationColor, black);
        expect(style.backgroundColor, match);
      }
      // Mutations that fail this test: always emitting `color:` for a part,
      // and not inheriting the foreground flag into the italic child.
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
      final InlineSpan highlighted = highlightInlineSpan(
        base,
        <(int, int)>[(5, 6)],
        0,
        paint,
      ).span;
      final TextSpan out = highlighted as TextSpan;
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
