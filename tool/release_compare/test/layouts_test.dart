import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_release_compare/release_compare.dart';

/// An nm dump with `(address, name)` text symbols in the given order.
String nmDump(List<(int, String)> symbols) => symbols
    .map(
      ((int, String) s) =>
          '${s.$1.toRadixString(16).padLeft(16, '0')} t ${s.$2}',
    )
    .join('\n');

/// A build of [functions], each sized as given, laid out in order from
/// 0x4000.
List<LayoutSymbol> build(List<(String, int)> functions) {
  int addr = 0x4000;
  final List<LayoutSymbol> out = <LayoutSymbol>[];
  for (final (String name, int size) in functions) {
    out.add(LayoutSymbol(addr, name, size));
    addr += size;
  }
  return out;
}

List<(String, int)> layout({
  int head = 32,
  int mid = 32,
  int tail = 32,
  List<(String, int)> middle = const <(String, int)>[
    ('new Map', 80),
    ('StringBuffer._addPart', 96),
  ],
}) => <(String, int)>[
  ('_kDartSnapshotText', 128),
  ('LayoutHead.noSuchMethod', 96),
  ('layoutHeadBody', head),
  ('main', 64),
  ...middle,
  ('LayoutPad.toString', 92),
  ('layoutMidBody', mid),
  ('layoutPad', 144),
  ('layoutTail', tail),
  ('new LayoutPad', 12),
];

/// The non-pad code of each staged package in the fake builds: H's
/// `StringBuffer._addPart` is 4 bytes larger than R's.
const Map<String, List<(String, int)>>
_middleOf = <String, List<(String, int)>>{
  '/stage/R': <(String, int)>[('new Map', 80), ('StringBuffer._addPart', 96)],
  '/stage/H': <(String, int)>[('new Map', 80), ('StringBuffer._addPart', 100)],
};

/// A fake [LayoutSnapshotBuilder] over the synthetic [layout]: each pad body
/// is 32 bytes plus 4 per statement, and the code between is the staged
/// package's [_middleOf]. [override] may replace the functions of one
/// (staged package, slot) build; [calls] records `stagedDir outDir/stem`.
LayoutSnapshotBuilder _fakeBuilder({
  List<(String, int)>? Function(String stagedDir, LayoutPadSpec pad, int slot)?
  override,
  List<String>? calls,
}) =>
    ({
      required String stagedDir,
      required String outDir,
      required LayoutPadSpec pad,
      String? fileStem,
      List<String> defines = const <String>[],
      bool counted = false,
      bool githubPresets = false,
    }) async {
      calls?.add('$stagedDir $outDir/$fileStem');
      final int slot = int.parse(fileStem!.substring(1));
      return build(
        override?.call(stagedDir, pad, slot) ??
            layout(
              head: 32 + 4 * pad.head.length,
              mid: 32 + 4 * pad.mid.length,
              tail: 32 + 4 * pad.tail.length,
              middle: _middleOf[stagedDir]!,
            ),
      );
    };

/// Staged package of each side: R′ and calibration H build from R's.
String _stagedDirOf(String side) =>
    side == 'H' || side == 'B' ? '/stage/H' : '/stage/R';

/// [_stagedDirOf] for calibration, where H is `0.2.1` too.
String _calibrationStagedDirOf(String side) => '/stage/R';

String _templateDir() {
  for (final String c in <String>[
    Directory.current.path,
    '${Directory.current.path}/tool/release_compare',
  ]) {
    if (File('$c/lib/layouts.dart').existsSync()) {
      return c;
    }
  }
  throw StateError('tool/release_compare not found from ${Directory.current}');
}

void main() {
  group('Layout pads, generator and invariant', () {
    test('the generator pins card gate layouts 1-3 and layout 0 is plain '
        '(Mutation: shift a seed base by one, or reorder the mid/tail/head draws)', () {
      // Mutation: shift a seed base by one, or reorder the mid/tail/head draws.
      final int base = layoutSeedBase(LayoutPurpose.card, LayoutRole.gate);
      expect(base, 2026112900);
      expect(layoutSeedBase(LayoutPurpose.card, LayoutRole.aa), 2026113000);
      final List<(int, int, int, String, String)> golden =
          <(int, int, int, String, String)>[
            (
              177,
              52,
              106,
              'x = (x * 814 + (x >> 3)) & 0xffffffff;',
              'x = (x * 722 ^ (x >> 6)) & 0xffffffff;',
            ),
            (
              42,
              170,
              104,
              'x = (x * 419 ^ (x >> 17)) & 0xffffffff;',
              'x = (x * 959 - (x >> 7)) & 0xffffffff;',
            ),
            (
              91,
              211,
              65,
              'x = (x * 439 ^ (x >> 4)) & 0xffffffff;',
              'x = (x * 797 ^ (x >> 21)) & 0xffffffff;',
            ),
          ];
      for (int i = 1; i <= 3; i++) {
        final LayoutPadSpec p = layoutPadSpec(seedBase: base, index: i);
        final (int a, int b, int c, String midFirst, String headLast) =
            golden[i - 1];
        expect(p.mid.length, a, reason: 'layout $i');
        expect(p.tail.length, b, reason: 'layout $i');
        expect(p.head.length, c, reason: 'layout $i');
        expect(p.mid.first.source, midFirst);
        expect(p.head.last.source, headLast);
      }
      expect(layoutPadSpec(seedBase: base, index: 0).isPlain, isTrue);
    });

    test('every purpose shares the gate seed set while A/A and candidate sets are disjoint from it and each other, and the plain layout is the checked-in worker '
        '(Mutation: give calibration its own gate set, give two sets overlapping seed ranges, or edit bin/core_worker.dart by hand)', () {
      // Mutation: give calibration its own gate set, give two sets
      // overlapping seed ranges, or edit bin/core_worker.dart by hand.
      for (final LayoutPurpose p in LayoutPurpose.values) {
        expect(layoutSeedBase(p, LayoutRole.gate), sharedGateSeedBase);
      }
      final List<int> bases = layoutSeedBases.values.toSet().toList()..sort();
      expect(bases, hasLength(5));
      for (int i = 1; i < bases.length; i++) {
        expect(bases[i] - bases[i - 1], greaterThanOrEqualTo(49));
      }
      expect(
        () => layoutSeedBase(LayoutPurpose.card, LayoutRole.candidate),
        throwsArgumentError,
      );
      expect(
        File('${_templateDir()}/bin/core_worker.dart').readAsStringSync(),
        layoutWorkerSource(LayoutPadSpec.plain),
      );
    });

    test('parseNm keeps text symbols in address order, with spaces and repeats in names, sized by the next symbol '
        '(Mutation: split names at the first space, or keep data symbols)', () {
      // Mutation: split names at the first space, or keep data symbols.
      final List<LayoutSymbol> s = parseNm(
        '${nmDump(<(int, String)>[(0x4080, 'Object.noSuchMethod'), (0x4000, '_kDartSnapshotText')])}\n'
        '0000000000004090 d _kDartVmSnapshotData\n'
        '00000000000040ac t Object.noSuchMethod\n'
        '0000000000004780 t assert type is Map<X0, X1>\n'
        '0000000000004800 T _kDartSnapshotBss\n',
      );
      expect(s.map((LayoutSymbol x) => x.name), <String>[
        '_kDartSnapshotText',
        'Object.noSuchMethod',
        'Object.noSuchMethod',
        'assert type is Map<X0, X1>',
      ]);
      expect(s.map((LayoutSymbol x) => x.size), <int>[0x80, 0x2c, 0x6d4, 0x80]);
    });

    test('the invariant passes a pad-only change and refuses any other size change, an added or removed name, or a reordering '
        '(Mutation: skip one non-pad size change, ignore an added or removed name, or compare multisets)', () {
      // Mutation: skip one non-pad size change, ignore an added or removed
      // name, or compare multisets instead of the ordered sequence.
      final List<LayoutSymbol> plain = build(layout());
      expect(
        checkLayoutInvariant(
          plain,
          build(layout(head: 596, mid: 1444, tail: 1108)),
        ).passed,
        isTrue,
      );
      final LayoutInvariantResult resized = checkLayoutInvariant(
        plain,
        build(
          layout(
            head: 100,
            middle: const <(String, int)>[
              ('new Map', 84),
              ('StringBuffer._addPart', 96),
            ],
          ),
        ),
      );
      expect(resized.passed, isFalse);
      expect(resized.difference, contains('new Map'));
      expect(
        checkLayoutInvariant(
          plain,
          build(
            layout(
              middle: const <(String, int)>[
                ('new Map', 80),
                ('StringBuffer._addPart', 96),
                ('_Uri.scheme', 8),
              ],
            ),
          ),
        ).passed,
        isFalse,
      );
      expect(
        checkLayoutInvariant(
          plain,
          build(layout(middle: const <(String, int)>[('new Map', 80)])),
        ).passed,
        isFalse,
      );
      expect(
        checkLayoutInvariant(
          plain,
          build(
            layout(
              middle: const <(String, int)>[
                ('StringBuffer._addPart', 96),
                ('new Map', 80),
              ],
            ),
          ),
        ).passed,
        isFalse,
      );
      // A function appended after the last pad: only the length differs.
      expect(
        checkLayoutInvariant(
          plain,
          build(<(String, int)>[...layout(), ('_Uri.scheme', 8)]),
        ).passed,
        isFalse,
      );
      final List<LayoutSymbol> noPad = build(<(String, int)>[
        ('_kDartSnapshotText', 128),
        ('main', 64),
      ]);
      expect(checkLayoutInvariant(noPad, noPad).passed, isFalse);
    });

    test('the pre-pad sequence must be identical across sides, and every hot function must take at least 8 of 16 mod-64 classes '
        '(Mutation: skip the pre-pad identity check, or skip one hot function\'s class check)', () {
      // Mutation: skip the pre-pad identity check, or skip one hot function's
      // class check.
      final List<LayoutSymbol> r = build(layout());
      final List<LayoutSymbol> h = build(<(String, int)>[
        ('_kDartSnapshotText', 128),
        ('assert type is Map<X0, X1>', 16),
        ...layout().skip(1),
      ]);
      expect(
        prePadMismatches(<String, List<LayoutSymbol>>{'R': r, 'H': r}),
        isEmpty,
      );
      expect(
        prePadMismatches(<String, List<LayoutSymbol>>{'R': r, 'H': h}),
        <String>['H'],
      );

      final List<List<LayoutSymbol>> moving = <List<LayoutSymbol>>[
        for (int i = 0; i < 25; i++) build(layout(head: 32 + 4 * i)),
      ];
      final Map<String, int> counts = hotFunctionClassCounts(moving);
      expect(counts['StringBuffer._addPart'], 16);
      expect(hotFunctionsBelowMinimum(counts), isEmpty);
      final List<List<LayoutSymbol>> stuck = <List<LayoutSymbol>>[
        for (int i = 0; i < 25; i++) build(layout(head: 32 + 64 * (i % 3))),
      ];
      expect(hotFunctionsBelowMinimum(hotFunctionClassCounts(stuck)), <String>[
        'StringBuffer._addPart (1/16)',
      ]);
    });

    test('buildRunLayouts builds every slot of every side, checks R′ and calibration H against R\'s plain build, and records each slot\'s pad '
        '(Mutation: check R′ against another side\'s plain build, or skip a side)', () async {
      // Mutation: check R′ against another side's plain build, or skip a
      // side.
      final List<String> calls = <String>[];
      final LayoutBuildSummary release = await buildRunLayouts(
        purpose: LayoutPurpose.release,
        stagedDirOf: _stagedDirOf,
        runDir: '/run',
        build: _fakeBuilder(calls: calls),
      );
      expect(release.sides.map((SideLayoutBuild s) => s.side), <String>[
        'R',
        'H',
        sideAa,
      ]);
      expect(calls, hasLength(3 * 49));
      expect(calls, contains('/stage/R /run/$sideAa/L48'));
      final SideLayoutBuild aa = release.side(sideAa);
      expect(aa.pads[0]!.role, LayoutRole.aa);
      expect(aa.pads[0]!.index, 1);
      expect(release.side('H').pads[0]!.index, 0);
      expect(release.prePadDifferences, isEmpty);
      final LayoutBuildSummary calibration = await buildRunLayouts(
        purpose: LayoutPurpose.calibration,
        stagedDirOf: _calibrationStagedDirOf,
        runDir: '/run',
        build: _fakeBuilder(),
      );
      expect(calibration.side('H').pads[0]!.role, LayoutRole.candidate);
    });

    test('buildRunLayouts refuses a build that breaks the invariant against its package\'s plain build '
        '(Mutation: skip the per-build invariant check)', () async {
      // Mutation: skip the per-build invariant check.
      await expectLater(
        buildRunLayouts(
          purpose: LayoutPurpose.release,
          stagedDirOf: _stagedDirOf,
          runDir: '/run',
          build: _fakeBuilder(
            override: (String dir, LayoutPadSpec pad, int slot) =>
                dir == '/stage/H' && slot == 3
                ? layout(
                    middle: const <(String, int)>[
                      ('new Map', 84),
                      ('StringBuffer._addPart', 100),
                    ],
                  )
                : null,
          ),
        ),
        throwsA(
          isA<LayoutBuildError>().having(
            (LayoutBuildError e) => e.message,
            'message',
            contains('H L3'),
          ),
        ),
      );
    });

    test('buildRunLayouts refuses plain builds whose code before the first pad differs between packages '
        '(Mutation: skip the pre-pad identity check)', () async {
      // Mutation: skip the pre-pad identity check.
      await expectLater(
        buildRunLayouts(
          purpose: LayoutPurpose.release,
          stagedDirOf: _stagedDirOf,
          runDir: '/run',
          build: _fakeBuilder(
            override: (String dir, LayoutPadSpec pad, int slot) =>
                dir == '/stage/H'
                ? <(String, int)>[
                    ('_kDartSnapshotText', 128),
                    ('assert type is Map<X0, X1>', 16),
                    ...layout(
                      head: 32 + 4 * pad.head.length,
                      mid: 32 + 4 * pad.mid.length,
                      tail: 32 + 4 * pad.tail.length,
                      middle: _middleOf[dir]!,
                    ).skip(1),
                  ]
                : null,
          ),
        ),
        throwsA(
          isA<LayoutBuildError>().having(
            (LayoutBuildError e) => e.message,
            'message',
            contains('differs between plain builds: H'),
          ),
        ),
      );
    });

    test('buildRunLayouts judges hot-function classes over slots 0-24 only, and refuses a side below 8 of 16 there '
        '(Mutation: count the extension slots in the hot-function check, or skip it)', () async {
      // Mutation: count the extension slots in the hot-function check, or
      // skip it.
      List<(String, int)>? stuckWhere(
        bool Function(int slot) stuck,
        String dir,
        LayoutPadSpec pad,
        int slot,
      ) => dir == '/stage/R' && stuck(slot)
          ? layout(head: 32 + 64 * (slot % 3), middle: _middleOf[dir]!)
          : null;
      // Stuck only in the extension: passes.
      await buildRunLayouts(
        purpose: LayoutPurpose.release,
        stagedDirOf: _stagedDirOf,
        runDir: '/run',
        build: _fakeBuilder(
          override: (String dir, LayoutPadSpec pad, int slot) =>
              stuckWhere((int s) => s >= 25, dir, pad, slot),
        ),
      );
      // Stuck in the base layouts, moving in the extension: refused.
      await expectLater(
        buildRunLayouts(
          purpose: LayoutPurpose.release,
          stagedDirOf: _stagedDirOf,
          runDir: '/run',
          build: _fakeBuilder(
            override: (String dir, LayoutPadSpec pad, int slot) =>
                stuckWhere((int s) => s < 25, dir, pad, slot),
          ),
        ),
        throwsA(
          isA<LayoutBuildError>().having(
            (LayoutBuildError e) => e.message,
            'message',
            allOf(contains('Hot functions on R '), contains('(1/16)')),
          ),
        ),
      );
    });

    test('real 0.2.1 builds of plain and two pad layouts pass the invariant, and the head site precedes all other code '
        '(Mutation: drop the guarded dynamic call that keeps the head site, or let a pad call an SDK API)', () async {
      // Mutation: drop the guarded dynamic call that keeps the head site, or
      // let a pad call an SDK API.
      final String templateDir = _templateDir();
      final String repoRoot = Directory(templateDir).parent.parent.path;
      final PackagePairPaths refPaths = resolvePackagePairPaths(
        resolveDefaultReferenceDir(repoRoot),
        roleLabel: 'reference (v0.2.1)',
      );
      final Directory tmp = Directory.systemTemp.createTempSync('rc_layouts_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final Directory staged = Directory('${tmp.path}/R');
      stageSingleComparisonPackage(
        targetDir: staged,
        templatePackageDir: templateDir,
        packagePaths: refPaths,
      );
      final ProcessResult pub = await runFlutterPubGet(staged.path);
      expect(pub.exitCode, 0, reason: '${pub.stdout}${pub.stderr}');
      final int base = layoutSeedBase(LayoutPurpose.card, LayoutRole.gate);
      final List<List<LayoutSymbol>> builds = <List<LayoutSymbol>>[];
      for (int i = 0; i <= 2; i++) {
        builds.add(
          await buildLayoutSnapshot(
            stagedDir: staged.path,
            outDir: '${tmp.path}/out',
            pad: layoutPadSpec(seedBase: base, index: i),
          ),
        );
      }
      for (int i = 1; i <= 2; i++) {
        final LayoutInvariantResult r = checkLayoutInvariant(
          builds[0],
          builds[i],
        );
        expect(r.passed, isTrue, reason: r.difference);
      }
      expect(prePadSequence(builds[0]), <(String, int)>[
        ('_kDartSnapshotText', 128),
      ]);
      final Map<String, int> addPart = <String, int>{
        for (int i = 0; i <= 2; i++)
          '$i': builds[i]
              .firstWhere((LayoutSymbol s) => s.name == 'StringBuffer._addPart')
              .address,
      };
      expect(addPart.values.toSet(), hasLength(3));
      expect(File('${tmp.path}/out/L2.aot').existsSync(), isTrue);
    }, timeout: const Timeout(Duration(minutes: 3)));
  });
}
