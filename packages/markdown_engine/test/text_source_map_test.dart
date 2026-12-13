import 'dart:math' as math;
import 'dart:typed_data';

import 'package:markdown_engine/src/text_source_map.dart';
import 'package:test/test.dart';

void main() {
  group('TextSourceMap and TextSourceMapBuilder', () {
    // Mutation: build always allocates a table.
    test('1. identity map and contiguous copy merge return null segs', () {
      const TextSourceMap direct = TextSourceMap(10, null);
      expect(direct.segs, isNull);
      for (final int p in <int>[0, 1, 5, 19]) {
        expect(direct.sourceStartOf(p), 10 + p);
        expect(direct.sourceEndOf(p), 10 + p);
      }

      final TextSourceMap empty = TextSourceMapBuilder().build(relativeTo: 14);
      expect(empty.base, 14);
      expect(empty.segs, isNull);
      expect(empty.sourceStartOf(0), 14);
      expect(empty.sourceEndOf(0), 14);

      final TextSourceMapBuilder builder = TextSourceMapBuilder()
        ..copy(10, 4)
        ..copy(14, 6);
      final TextSourceMap merged = builder.build(relativeTo: 2);
      expect(merged.segs, isNull);
      expect(merged.base, 10);
      for (int p = 0; p < 10; p++) {
        expect(merged.sourceStartOf(p), 10 + p);
        expect(merged.sourceEndOf(p + 1), 11 + p);
      }
      expect(merged.sourceEndOf(0), 10);
    });

    // Mutation: sourceEndOf computed with the start rule.
    test('2. two lines with prefix end newline before next prefix', () {
      const String source = '> ab\n> cd';
      final TextSourceMapBuilder builder = TextSourceMapBuilder()
        ..copy(2, 3)
        ..copy(7, 2);
      final TextSourceMap map = builder.build(relativeTo: 0);

      expect(map.segs, isNotNull);
      expect(map.segs!.length, 4);
      expect(map.sourceStartOf(0), 2);
      expect(map.sourceEndOf(2), 4);
      expect(source.substring(map.sourceStartOf(0), map.sourceEndOf(2)), 'ab');

      expect(map.sourceStartOf(3), 7);
      expect(map.sourceEndOf(3), 5);
      expect(map.sourceEndOf(5), 9);
      expect(source.substring(map.sourceStartOf(3), map.sourceEndOf(5)), 'cd');
      expect(map.sourceEndOf(0), 2);
    });

    // Mutation: the joining '\n' mapped to segEnd + 1.
    test('3. joining newline maps to source newline at segEnd', () {
      const String source = '> ab\n> cd';
      final TextSourceMapBuilder builder = TextSourceMapBuilder()
        ..copy(2, 3)
        ..copy(7, 2);
      final TextSourceMap map = builder.build(relativeTo: 0);

      expect(map.sourceStartOf(2), 4);
      expect(source[map.sourceStartOf(2)], '\n');
      expect(source.substring(map.sourceStartOf(2), map.sourceEndOf(3)), '\n');
    });

    // Mutation: the pad recorded as a copy.
    test('4. tab pad maps padded units to tab and ends at tab + 1', () {
      const String source = '>\txyz';
      const int tab = 1;
      final TextSourceMapBuilder builder = TextSourceMapBuilder()
        ..pad(tab, 2)
        ..copy(2, 3);
      final TextSourceMap map = builder.build(relativeTo: 0);

      expect(map.segs, isNotNull);
      expect(map.sourceStartOf(0), tab);
      expect(map.sourceStartOf(1), tab);
      expect(map.sourceEndOf(1), tab + 1);
      expect(map.sourceEndOf(2), tab + 1);
      expect(source.substring(map.sourceStartOf(0), map.sourceEndOf(2)), '\t');

      expect(map.sourceStartOf(2), 2);
      expect(map.sourceStartOf(3), 3);
      expect(map.sourceEndOf(5), 5);
      expect(source.substring(map.sourceStartOf(2), map.sourceEndOf(5)), 'xyz');
    });

    // Mutation: the pipe recorded as a one-unit copy (end short by one).
    test('5. unescaped pipe starts at backslash and ends two units later', () {
      const String source = r'| x\|y |';
      final TextSourceMapBuilder builder = TextSourceMapBuilder()
        ..copy(2, 1)
        ..pipe(3)
        ..copy(5, 1);
      final TextSourceMap map = builder.build(relativeTo: 0);

      expect(map.sourceStartOf(0), 2);
      expect(map.sourceEndOf(1), 3);
      expect(source.substring(map.sourceStartOf(0), map.sourceEndOf(1)), 'x');

      final int pipeStart = map.sourceStartOf(1);
      final int pipeEnd = map.sourceEndOf(2);
      expect(pipeStart, 3);
      expect(pipeEnd, 5);
      expect(source.substring(pipeStart, pipeEnd), r'\|');

      expect(map.sourceStartOf(2), 5);
      expect(map.sourceEndOf(3), 6);
      expect(source.substring(map.sourceStartOf(2), map.sourceEndOf(3)), 'y');
      expect(
        source.substring(map.sourceStartOf(0), map.sourceEndOf(3)),
        r'x\|y',
      );
    });

    // Mutation: slice copies codes without rebasing them to the new relativeTo.
    test('6. slice composes padded two-line map with new relativeTo', () {
      final TextSourceMapBuilder origBuilder = TextSourceMapBuilder()
        ..pad(4, 2)
        ..copy(5, 4)
        ..pad(13, 3)
        ..copy(14, 2)
        ..pipe(16)
        ..copy(18, 2);
      final TextSourceMap original = origBuilder.build(relativeTo: 2);

      const int sliceStart = 1;
      const int sliceEnd = 13;
      const int sliceLen = sliceEnd - sliceStart;
      final TextSourceMapBuilder sliceBuilder = TextSourceMapBuilder()
        ..slice(original, sliceStart, sliceEnd);
      final TextSourceMap sliced = sliceBuilder.build(relativeTo: 4);

      expect(sliced.base, 4);
      expect(sliced.sourceEndOf(0), original.sourceStartOf(sliceStart));
      for (int p = 0; p < sliceLen; p++) {
        expect(
          sliced.sourceStartOf(p),
          original.sourceStartOf(sliceStart + p),
          reason: 'start at sliced position $p',
        );
        expect(
          sliced.sourceEndOf(p + 1),
          original.sourceEndOf(sliceStart + p + 1),
          reason: 'end at sliced position ${p + 1}',
        );
      }

      final TextSourceMapBuilder midBuilder = TextSourceMapBuilder()
        ..slice(original, 3, 13);
      final TextSourceMap midCopy = midBuilder.build(relativeTo: 6);
      expect(midCopy.base, 6);
      for (int p = 0; p < 10; p++) {
        expect(midCopy.sourceStartOf(p), original.sourceStartOf(3 + p));
      }
      for (int e = 0; e <= 10; e++) {
        expect(midCopy.sourceEndOf(e), original.sourceEndOf(3 + e));
      }
    });

    // Mutation: dropPrefix only adjusts the first segment.
    test('7. dropPrefix shifts positions across segment boundaries', () {
      TextSourceMapBuilder makeBuilder() {
        return TextSourceMapBuilder()
          ..copy(2, 4)
          ..pad(8, 2)
          ..copy(9, 3)
          ..pipe(12)
          ..copy(14, 3);
      }

      final TextSourceMap full = makeBuilder().build(relativeTo: 0);

      for (final int drop in <int>[0, 2, 4, 5, 6, 8, 9, 10, 12]) {
        final TextSourceMapBuilder b = makeBuilder()..dropPrefix(drop);
        final TextSourceMap dropped = b.build(relativeTo: 0);
        final int rem = 13 - drop;
        expect(dropped.sourceEndOf(0), full.sourceStartOf(drop));
        for (int p = 0; p < rem; p++) {
          expect(
            dropped.sourceStartOf(p),
            full.sourceStartOf(drop + p),
            reason: 'drop=$drop start at $p',
          );
          expect(
            dropped.sourceEndOf(p + 1),
            full.sourceEndOf(drop + p + 1),
            reason: 'drop=$drop end at ${p + 1}',
          );
        }
      }

      final TextSourceMapBuilder tailBuilder = makeBuilder()..dropPrefix(10);
      final TextSourceMap tailOnly = tailBuilder.build(relativeTo: 0);
      expect(tailOnly.segs, isNull);
      expect(tailOnly.base, 14);

      final TextSourceMapBuilder emptyBuilder = makeBuilder()..dropPrefix(13);
      final TextSourceMap allDropped = emptyBuilder.build(relativeTo: 5);
      expect(allDropped.segs, isNull);
      expect(allDropped.base, 5);
    });

    // Mutation: build ignores identityBase.
    test('8. identityBase builds table unless run starts at it', () {
      final TextSourceMapBuilder shiftedBuilder = TextSourceMapBuilder()
        ..copy(4, 5);
      final TextSourceMap shiftedRun = shiftedBuilder.build(
        relativeTo: 0,
        identityBase: 0,
      );
      expect(shiftedRun.segs, isNotNull);
      expect(shiftedRun.base, 0);
      expect(shiftedRun.sourceStartOf(0), 4);
      expect(shiftedRun.sourceEndOf(5), 9);

      final TextSourceMapBuilder quotedBuilder = TextSourceMapBuilder()
        ..copy(8, 4);
      final TextSourceMap quotedFence = quotedBuilder.build(
        relativeTo: 0,
        identityBase: 6,
      );
      expect(quotedFence.segs, isNotNull);
      expect(quotedFence.base, 0);
      expect(quotedFence.sourceStartOf(0), 8);
      expect(quotedFence.sourceEndOf(4), 12);

      final TextSourceMapBuilder matchBuilder = TextSourceMapBuilder()
        ..copy(4, 3)
        ..copy(7, 2);
      final TextSourceMap matchingRun = matchBuilder.build(
        relativeTo: 0,
        identityBase: 4,
      );
      expect(matchingRun.segs, isNull);
      expect(matchingRun.base, 4);
      expect(matchingRun.sourceStartOf(0), 4);
      expect(matchingRun.sourceEndOf(5), 9);
    });

    // Mutation: a linear scan over segments, or count once per lookup instead
    // of once per iteration.
    test('9. 20,000-line lookup takes at most log2(20000) + 2 steps', () {
      const int lineCount = 20000;
      final TextSourceMapBuilder builder = TextSourceMapBuilder();
      for (int line = 0; line < lineCount; line++) {
        builder.copy(line * 7 + 2, 5);
      }
      final TextSourceMap map = builder.build(relativeTo: 0);
      expect(map.segs, isNotNull);
      expect(map.segs!.length, lineCount * 2);

      final int minSteps = (math.log(lineCount) / math.ln2).floor();
      final int maxSteps = minSteps + 2;

      final (int lastOffset, int lastSteps) = countMappedSpanSteps(
        () => map.sourceStartOf(lineCount * 5 - 1),
      );
      expect(lastOffset, (lineCount - 1) * 7 + 6);
      expect(lastSteps, inInclusiveRange(minSteps, maxSteps));

      final (int firstOffset, int firstSteps) = countMappedSpanSteps(
        () => map.sourceStartOf(0),
      );
      expect(firstOffset, 2);
      expect(firstSteps, inInclusiveRange(minSteps, maxSteps));

      final (int midEnd, int midSteps) = countMappedSpanSteps(
        () => map.sourceEndOf((lineCount ~/ 2) * 5),
      );
      expect(midEnd, (lineCount ~/ 2 - 1) * 7 + 7);
      expect(midSteps, inInclusiveRange(minSteps, maxSteps));
    });

    // Mutation: any of the above, or either merge deleted.
    test('10. property: 500 random maps match generator model', () {
      for (int seed = 0; seed < 500; seed++) {
        final math.Random rng = math.Random(seed);
        final int blockStart = rng.nextInt(30);
        int srcCursor = blockStart;
        final TextSourceMapBuilder builder = TextSourceMapBuilder();
        final List<int> modelStart = <int>[];
        final List<int> modelEnd = <int>[];
        final List<_UnitKind> modelKind = <_UnitKind>[];

        final int lineCount = rng.nextInt(10);
        for (int line = 0; line < lineCount; line++) {
          final int prefixLen = rng.nextInt(3) == 0 ? 0 : 1 + rng.nextInt(5);
          srcCursor += prefixLen;

          if (rng.nextInt(3) == 0) {
            final int tabOffset = srcCursor;
            srcCursor += 1;
            final int padWidth = 1 + rng.nextInt(3);
            if (padWidth >= 2 && rng.nextBool()) {
              final int split = 1 + rng.nextInt(padWidth - 1);
              builder.pad(tabOffset, split);
              builder.pad(tabOffset, padWidth - split);
            } else {
              builder.pad(tabOffset, padWidth);
            }
            for (int i = 0; i < padWidth; i++) {
              modelStart.add(tabOffset);
              modelEnd.add(tabOffset + 1);
              modelKind.add(_UnitKind.pad);
            }
          }

          final int chunkCount = 1 + rng.nextInt(4);
          for (int c = 0; c < chunkCount; c++) {
            if (rng.nextInt(4) == 0) {
              final int pipeSrc = srcCursor;
              srcCursor += 2;
              builder.pipe(pipeSrc);
              modelStart.add(pipeSrc);
              modelEnd.add(pipeSrc + 2);
              modelKind.add(_UnitKind.pipe);
            } else {
              final int len = 1 + rng.nextInt(5);
              if (len >= 2 && rng.nextBool()) {
                final int split = 1 + rng.nextInt(len - 1);
                builder.copy(srcCursor, split);
                builder.copy(srcCursor + split, len - split);
              } else {
                builder.copy(srcCursor, len);
              }
              for (int i = 0; i < len; i++) {
                modelStart.add(srcCursor + i);
                modelEnd.add(srcCursor + i + 1);
                modelKind.add(_UnitKind.copy);
              }
              srcCursor += len;
            }
          }

          if (line + 1 < lineCount || rng.nextBool()) {
            builder.copy(srcCursor, 1);
            modelStart.add(srcCursor);
            modelEnd.add(srcCursor + 1);
            modelKind.add(_UnitKind.copy);
            srcCursor += 1;
          }
        }

        if (modelStart.isNotEmpty && rng.nextInt(3) == 0) {
          final int drop = rng.nextInt(modelStart.length + 1);
          builder.dropPrefix(drop);
          modelStart.removeRange(0, drop);
          modelEnd.removeRange(0, drop);
          modelKind.removeRange(0, drop);
        }

        int relativeTo = blockStart;
        TextSourceMapBuilder activeBuilder = builder;

        if (modelStart.isNotEmpty && rng.nextInt(3) == 0) {
          final TextSourceMap parent = activeBuilder.build(
            relativeTo: relativeTo,
          );
          final int a = rng.nextInt(modelStart.length);
          final int b = a + rng.nextInt(modelStart.length - a + 1);
          final TextSourceMapBuilder composed = TextSourceMapBuilder();
          if (b > a && rng.nextBool()) {
            final int mid = a + rng.nextInt(b - a + 1);
            composed.slice(parent, a, mid);
            composed.slice(parent, mid, b);
          } else {
            composed.slice(parent, a, b);
          }
          final List<int> nextStart = modelStart.sublist(a, b);
          final List<int> nextEnd = modelEnd.sublist(a, b);
          final List<_UnitKind> nextKind = modelKind.sublist(a, b);
          modelStart
            ..clear()
            ..addAll(nextStart);
          modelEnd
            ..clear()
            ..addAll(nextEnd);
          modelKind
            ..clear()
            ..addAll(nextKind);
          if (modelStart.isNotEmpty) {
            final int span = modelStart.first - blockStart;
            relativeTo = blockStart + (span > 0 ? rng.nextInt(span + 1) : 0);
          }
          activeBuilder = composed;
        }

        int? identityBase;
        final int idMode = rng.nextInt(3);
        if (idMode == 1 && modelStart.isNotEmpty) {
          identityBase = modelStart.first;
        } else if (idMode == 2) {
          identityBase = blockStart;
        }

        final TextSourceMap map = activeBuilder.build(
          relativeTo: relativeTo,
          identityBase: identityBase,
        );

        if (modelStart.isEmpty) {
          expect(map.segs, isNull, reason: 'seed=$seed empty');
          expect(map.base, relativeTo, reason: 'seed=$seed empty base');
          expect(map.sourceStartOf(0), relativeTo, reason: 'seed=$seed');
          expect(map.sourceEndOf(0), relativeTo, reason: 'seed=$seed');
        } else {
          final int runs = _countExpectedRuns(modelStart, modelKind);
          final bool singleCopy = runs == 1 && modelKind[0] == _UnitKind.copy;
          final bool baseMatches =
              identityBase == null || identityBase == modelStart[0];
          if (singleCopy && baseMatches) {
            expect(map.segs, isNull, reason: 'seed=$seed identity');
            expect(map.base, modelStart[0], reason: 'seed=$seed base');
          } else {
            expect(map.segs, isNotNull, reason: 'seed=$seed table');
            expect(map.segs!.length, 2 * runs, reason: 'seed=$seed pairs');
            expect(map.base, relativeTo, reason: 'seed=$seed base');
          }

          final int len = modelStart.length;
          expect(
            map.sourceEndOf(0),
            modelStart[0],
            reason: 'seed=$seed end(0)',
          );
          for (int p = 0; p < len; p++) {
            expect(
              map.sourceStartOf(p),
              modelStart[p],
              reason: 'seed=$seed start($p)',
            );
            expect(
              map.sourceEndOf(p + 1),
              modelEnd[p],
              reason: 'seed=$seed end(${p + 1})',
            );
          }
        }
      }
    });

    // Mutation: delete the table-mode copy merge.
    test('11. table-mode contiguous copy merges into last pair', () {
      final TextSourceMapBuilder builder = TextSourceMapBuilder()
        ..copy(0, 2)
        ..copy(5, 2)
        ..copy(7, 3);
      final TextSourceMap map = builder.build(relativeTo: 0);

      expect(map.segs, isNotNull);
      expect(map.segs!.length, 4);
      const List<int> expectedStarts = <int>[0, 1, 5, 6, 7, 8, 9];
      const List<int> expectedEnds = <int>[1, 2, 6, 7, 8, 9, 10];
      expect(map.sourceEndOf(0), 0);
      for (int p = 0; p < expectedStarts.length; p++) {
        expect(map.sourceStartOf(p), expectedStarts[p]);
        expect(map.sourceEndOf(p + 1), expectedEnds[p]);
      }
    });

    // Mutation: delete the pad merge.
    test('12. adjacent pads of the same tab merge into one pair', () {
      final TextSourceMapBuilder builder = TextSourceMapBuilder()
        ..pad(4, 1)
        ..pad(4, 2)
        ..copy(5, 2);
      final TextSourceMap map = builder.build(relativeTo: 0);

      expect(map.segs, isNotNull);
      expect(map.segs!.length, 4);
      expect(map.sourceEndOf(0), 4);
      for (int p = 0; p < 3; p++) {
        expect(map.sourceStartOf(p), 4);
        expect(map.sourceEndOf(p + 1), 5);
      }
      expect(map.sourceStartOf(3), 5);
      expect(map.sourceEndOf(4), 6);
      expect(map.sourceStartOf(4), 6);
      expect(map.sourceEndOf(5), 7);
    });

    // Mutation: counted: true in slice or dropPrefix.
    test('13. builder searches in slice and dropPrefix are not counted', () {
      TextSourceMapBuilder makeMultiPairBuilder() {
        final TextSourceMapBuilder b = TextSourceMapBuilder();
        for (int i = 0; i < 8; i++) {
          b.copy(i * 10, 3);
        }
        return b;
      }

      final TextSourceMap source = makeMultiPairBuilder().build(relativeTo: 0);
      expect(source.segs, isNotNull);
      expect(source.segs!.length, 16);

      final (TextSourceMap sliced, int sliceSteps) = countMappedSpanSteps(() {
        final TextSourceMapBuilder b = TextSourceMapBuilder();
        b.slice(source, 7, 17);
        return b.build(relativeTo: 0);
      });
      expect(sliceSteps, 0);
      expect(sliced.sourceStartOf(0), 21);
      expect(sliced.sourceEndOf(10), 52);

      final TextSourceMapBuilder toDrop = makeMultiPairBuilder();
      final (TextSourceMap dropped, int dropSteps) = countMappedSpanSteps(() {
        toDrop.dropPrefix(13);
        return toDrop.build(relativeTo: 0);
      });
      expect(dropSteps, 0);
      expect(dropped.sourceStartOf(0), 41);
      expect(dropped.sourceEndOf(11), 73);
    });

    // Mutation: delete the zero-length guard in copy or pad.
    test('14. zero-length copy, pad and slice leave builder unchanged', () {
      final TextSourceMapBuilder zeroCopyBuilder = TextSourceMapBuilder()
        ..copy(10, 2)
        ..copy(20, 0)
        ..copy(12, 1);
      final TextSourceMap withZeroCopy = zeroCopyBuilder.build(relativeTo: 0);
      expect(withZeroCopy.segs, isNull);
      expect(withZeroCopy.base, 10);
      expect(withZeroCopy.sourceStartOf(2), 12);
      expect(withZeroCopy.sourceEndOf(3), 13);

      final TextSourceMapBuilder zeroPadBuilder = TextSourceMapBuilder()
        ..copy(10, 2)
        ..pad(20, 0)
        ..copy(12, 1);
      final TextSourceMap withZeroPad = zeroPadBuilder.build(relativeTo: 0);
      expect(withZeroPad.segs, isNull);
      expect(withZeroPad.base, 10);
      expect(withZeroPad.sourceStartOf(2), 12);
      expect(withZeroPad.sourceEndOf(3), 13);

      final TextSourceMapBuilder sourceBuilder = TextSourceMapBuilder()
        ..pad(4, 2)
        ..copy(6, 3);
      final TextSourceMap source = sourceBuilder.build(relativeTo: 0);

      final TextSourceMapBuilder emptySliceBuilder = TextSourceMapBuilder();
      emptySliceBuilder.slice(source, 2, 2);
      final TextSourceMap emptySlice = emptySliceBuilder.build(relativeTo: 9);
      expect(emptySlice.segs, isNull);
      expect(emptySlice.base, 9);

      final TextSourceMapBuilder midBuilder = TextSourceMapBuilder()
        ..copy(10, 2)
        ..slice(source, 1, 1)
        ..copy(12, 1);
      final TextSourceMap midSlice = midBuilder.build(relativeTo: 0);
      expect(midSlice.segs, isNull);
      expect(midSlice.base, 10);
      expect(midSlice.sourceEndOf(3), 13);
    });

    // Mutation: the empty build returns identityBase ?? relativeTo.
    test('15. empty builder with identityBase builds at relativeTo', () {
      final TextSourceMap map = TextSourceMapBuilder().build(
        relativeTo: 3,
        identityBase: 7,
      );
      expect(map.base, 3);
      expect(map.segs, isNull);
      expect(map.sourceStartOf(0), 3);
      expect(map.sourceEndOf(0), 3);
    });

    // Mutation: drop a segs.isEmpty check.
    test('16. empty segment table maps like identity', () {
      final TextSourceMap emptyTable = TextSourceMap(5, Int32List(0));
      expect(emptyTable.sourceStartOf(0), 5);
      expect(emptyTable.sourceStartOf(4), 9);
      expect(emptyTable.sourceEndOf(0), 5);
      expect(emptyTable.sourceEndOf(4), 9);

      final TextSourceMapBuilder sliceBuilder = TextSourceMapBuilder();
      sliceBuilder.slice(emptyTable, 2, 6);
      final TextSourceMap sliced = sliceBuilder.build(relativeTo: 0);
      expect(sliced.segs, isNull);
      expect(sliced.base, 7);
      expect(sliced.sourceStartOf(0), 7);
      expect(sliced.sourceEndOf(4), 11);
    });

    // Mutation: the collapse to the scalar form ignores the sign of the
    // surviving code.
    test('17. dropPrefix leaving one synthesised segment keeps table', () {
      final TextSourceMapBuilder padBuilder = TextSourceMapBuilder()
        ..copy(2, 3)
        ..pad(8, 2)
        ..dropPrefix(4);
      final TextSourceMap padded = padBuilder.build(relativeTo: 0);
      expect(padded.segs, isNotNull);
      expect(padded.segs!.length, 2);
      expect(padded.sourceStartOf(0), 8);
      expect(padded.sourceEndOf(1), 9);

      final TextSourceMapBuilder pipeBuilder = TextSourceMapBuilder()
        ..copy(2, 3)
        ..pipe(8)
        ..dropPrefix(3);
      final TextSourceMap piped = pipeBuilder.build(relativeTo: 0);
      expect(piped.segs, isNotNull);
      expect(piped.segs!.length, 2);
      expect(piped.sourceStartOf(0), 8);
      expect(piped.sourceEndOf(1), 10);
    });

    // Mutation: the scalar branch leaves _singleSrcStart unchanged.
    test('18. dropPrefix on a single contiguous run advances base', () {
      final TextSourceMapBuilder builder = TextSourceMapBuilder()
        ..copy(4, 6)
        ..dropPrefix(2);
      final TextSourceMap map = builder.build(relativeTo: 0);
      expect(map.segs, isNull);
      expect(map.base, 6);
      expect(map.sourceStartOf(0), 6);
      expect(map.sourceEndOf(4), 10);
    });

    // Mutations: sourceEndIn drops the check that the unit e - 1 lies at
    // or after its segment's start; sourceEndIn drops the check that it
    // lies before the next segment's start.
    test('19. segment lookups map like the per-position rules and '
        'sourceEndIn answers -1 outside its segment', () {
      final TextSourceMap map =
          (TextSourceMapBuilder()
                ..copy(2, 3)
                ..pad(9, 2)
                ..pipe(11)
                ..copy(20, 2))
              .build(relativeTo: 0);
      // Text units: 0..2 copy from 2, 3..4 pad of the tab at 9, 5 the pipe
      // at 11 (two source units), 6..7 copy from 20.
      final List<int> segOf = <int>[0, 0, 0, 2, 2, 4, 6, 6];
      int start(int p) => switch (p) {
        < 3 => 2 + p,
        < 5 => 9,
        5 => 11,
        _ => 20 + (p - 6),
      };
      int end(int e) => switch (e - 1) {
        < 3 => 2 + e,
        < 5 => 10,
        5 => 13,
        _ => 20 + (e - 6),
      };
      expect(map.segs!.length, 8);
      for (int p = 0; p < segOf.length; p++) {
        expect(map.segmentOf(p), segOf[p], reason: 'segmentOf($p)');
        expect(map.sourceStartIn(segOf[p], p), start(p), reason: 'start $p');
        expect(map.sourceStartOf(p), start(p), reason: 'startOf $p');
      }
      for (int e = 1; e <= segOf.length; e++) {
        expect(map.sourceEndOf(e), end(e), reason: 'endOf $e');
        for (final int seg in <int>[0, 2, 4, 6]) {
          expect(
            map.sourceEndIn(seg, e),
            seg == segOf[e - 1] ? end(e) : -1,
            reason: 'sourceEndIn($seg, $e)',
          );
        }
      }
    });

    // Mutations: the first segment one unit longer; a second copy that
    // continues the first kept as its own segment.
    test('20. twoCopySegs matches the builder given the same two copies', () {
      for (final int relativeTo in <int>[0, 3]) {
        for (int firstStart = 3; firstStart < 8; firstStart++) {
          for (int firstLength = 1; firstLength < 4; firstLength++) {
            for (int secondStart = 3; secondStart < 14; secondStart++) {
              for (int secondLength = 0; secondLength < 3; secondLength++) {
                final TextSourceMapBuilder builder = TextSourceMapBuilder()
                  ..copy(firstStart, firstLength)
                  ..copy(secondStart, secondLength);
                final String why =
                    'copy($firstStart, $firstLength), '
                    'copy($secondStart, $secondLength) from $relativeTo';
                expect(
                  TextSourceMapBuilder.twoCopySegs(
                    firstStart,
                    firstLength,
                    secondStart,
                    secondLength,
                    relativeTo,
                  ),
                  builder.buildSegs(relativeTo: relativeTo),
                  reason: why,
                );
              }
            }
          }
        }
      }
    });

    // Mutations: an empty map starts at relativeTo; a reset keeps the last
    // map's segments.
    test('21. startRelativeTo and buildSegs read the map build returns, and '
        'a reset builder builds as a new one', () {
      final TextSourceMapBuilder reused = TextSourceMapBuilder();
      final List<void Function(TextSourceMapBuilder)> fills =
          <void Function(TextSourceMapBuilder)>[
            (TextSourceMapBuilder b) {},
            (TextSourceMapBuilder b) => b.copy(9, 4),
            (TextSourceMapBuilder b) => b
              ..copy(9, 4)
              ..copy(20, 3),
            (TextSourceMapBuilder b) => b
              ..pad(12, 2)
              ..copy(13, 3),
            (TextSourceMapBuilder b) => b
              ..copy(9, 2)
              ..pipe(14)
              ..copy(30, 1)
              ..dropPrefix(1),
            (TextSourceMapBuilder b) => b.sliceRecorded(
              5,
              Int32List.fromList(<int>[0, 4, 3, 15]),
              1,
              5,
            ),
          ];
      for (int i = 0; i < fills.length; i++) {
        for (final int relativeTo in <int>[5, 9]) {
          final TextSourceMapBuilder fresh = TextSourceMapBuilder();
          fills[i](fresh);
          fills[i](reused..reset());
          final TextSourceMap built = fresh.build(relativeTo: relativeTo);
          final String why = 'fill $i from $relativeTo';
          expect(
            reused.startRelativeTo(relativeTo),
            built.sourceStartOf(0) - relativeTo,
            reason: why,
          );
          expect(
            reused.buildSegs(relativeTo: relativeTo),
            built.segs,
            reason: why,
          );
        }
      }
    });

    // Mutations: a lookup before the starting segment walks forward from it
    // rather than searching; the walk stops one segment short; the end
    // through the segment holding the last unit maps a pipe's end one unit
    // past it.
    test('22. segmentFrom finds segmentOf from every starting segment, '
        'before or after the position, and the end through the segment it '
        'finds is sourceEndOf', () {
      final TextSourceMap map =
          (TextSourceMapBuilder()
                ..copy(2, 3)
                ..pad(9, 2)
                ..pipe(11)
                ..copy(20, 2)
                ..copy(30, 4))
              .build(relativeTo: 0);
      final Int32List table = map.segs!;
      final int units = 12;
      for (int from = 0; from < table.length; from += 2) {
        for (int p = 0; p < units; p++) {
          final int seg = TextSourceMap.segmentFrom(table, from, p);
          final String why = 'segmentFrom($from, $p)';
          expect(seg, map.segmentOf(p), reason: why);
          expect(
            TextSourceMap.sourceStartInTable(map.base, table, seg, p),
            map.sourceStartOf(p),
            reason: why,
          );
          expect(
            TextSourceMap.sourceEndInTable(map.base, table, seg, p + 1),
            map.sourceEndOf(p + 1),
            reason: why,
          );
          expect(
            TextSourceMap.sourceEndThroughInTable(map.base, table, seg, p + 1),
            map.sourceEndOf(p + 1),
            reason: why,
          );
        }
      }
    });

    // Mutations: the end maps through the last segment with no lookup; the
    // lookup starts from the first segment and walks.
    test('22a. sourceEndFromLastInTable is sourceEndOf for every end, the '
        'whole text and every prefix a table runs past', () {
      final TextSourceMap map =
          (TextSourceMapBuilder()
                ..copy(2, 3)
                ..pad(9, 2)
                ..pipe(11)
                ..copy(20, 2)
                ..copy(30, 4))
              .build(relativeTo: 0);
      final Int32List table = map.segs!;
      final (int end, int steps) = countMappedSpanSteps(
        () => TextSourceMap.sourceEndFromLastInTable(map.base, table, 12),
      );
      expect(end, map.sourceEndOf(12));
      expect(steps, 0, reason: 'the last segment holds the last unit');
      for (int e = 1; e <= 12; e++) {
        expect(
          TextSourceMap.sourceEndFromLastInTable(map.base, table, e),
          map.sourceEndOf(e),
          reason: 'e $e',
        );
      }
    });

    // Mutation: the walk restarts from the first segment.
    test('23. lookups in increasing order, each from the segment the one '
        'before it found, take one step per segment passed', () {
      const int lineCount = 1000;
      final TextSourceMapBuilder builder = TextSourceMapBuilder();
      for (int line = 0; line < lineCount; line++) {
        builder.copy(line * 7 + 2, 5);
      }
      final TextSourceMap map = builder.build(relativeTo: 0);
      final Int32List table = map.segs!;
      final List<int> found = <int>[];
      final (_, int steps) = countMappedSpanSteps(() {
        int seg = 0;
        for (int p = 0; p < lineCount * 5; p++) {
          seg = TextSourceMap.segmentFrom(table, seg, p);
          found.add(seg);
        }
      });
      for (int p = 0; p < lineCount * 5; p++) {
        expect(found[p], (p ~/ 5) * 2, reason: 'p $p');
      }
      expect(steps, lineCount - 1);
    });
  });
}

enum _UnitKind { copy, pad, pipe }

int _countExpectedRuns(List<int> modelStart, List<_UnitKind> modelKind) {
  assert(modelStart.length == modelKind.length);
  int runs = 0;
  for (int p = 0; p < modelStart.length; p++) {
    final _UnitKind kind = modelKind[p];
    if (p == 0 || kind != modelKind[p - 1] || kind == _UnitKind.pipe) {
      runs++;
    } else if (kind == _UnitKind.copy) {
      if (modelStart[p] != modelStart[p - 1] + 1) {
        runs++;
      }
    } else if (modelStart[p] != modelStart[p - 1]) {
      runs++;
    }
  }
  return runs;
}
