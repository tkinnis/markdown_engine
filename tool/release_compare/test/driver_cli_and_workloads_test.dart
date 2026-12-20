import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine_release_compare/release_compare.dart';

void main() {
  group('Driver CLI argument parsing & workload selection', () {
    test(
      'parseReleaseCompareArgs parses defaults, --purpose, --card, --base, --workload, and inline flags '
      '(Mutation: ignore --purpose, or drop --workload=value inline parsing)',
      () {
        // Mutation: ignore --purpose, or drop --workload=value inline parsing.
        final ReleaseCompareCliOptions defaults = parseReleaseCompareArgs(
          const <String>[],
        );
        expect(defaults.help, isFalse);
        expect(defaults.purpose, LayoutPurpose.release);
        expect(defaults.selfCheck, isFalse);
        expect(defaults.jsonOutput, isFalse);
        expect(defaults.skipIdleCheck, isFalse);
        expect(defaults.tiny, isFalse);
        expect(defaults.coreOnly, isFalse);
        expect(defaults.flutterOnly, isFalse);
        expect(defaultReleaseCompareRounds, 10);
        expect(defaults.rounds, 10);
        expect(defaults.candidatePath, isNull);
        expect(defaults.referencePath, isNull);
        expect(defaults.workloadIds, isEmpty);

        final ReleaseCompareCliOptions card = parseReleaseCompareArgs(<String>[
          '--purpose=card',
          '--card',
          'incremental',
          '--base=/tmp/base',
          '--run-dir=/tmp/run',
          '--ledger',
          '/tmp/l.jsonl',
        ]);
        expect(card.purpose, LayoutPurpose.card);
        expect(card.card, 'incremental');
        expect(card.basePath, '/tmp/base');
        expect(card.runDir, '/tmp/run');
        expect(card.ledgerPath, '/tmp/l.jsonl');

        const List<String> cliArgs = <String>[
          '--purpose',
          'calibration',
          '--reference',
          '/tmp/ref-v0.2.1',
          '--workload',
          'core_small_parse_html_default',
          '--workload=core_incremental_chained_unhinted_30_edits,core_streaming_50_chunks',
          '--rounds=12',
          '--core-only',
          '--tiny',
          '--skip-idle-check',
          '--json',
        ];
        final ReleaseCompareCliOptions parsed = parseReleaseCompareArgs(
          cliArgs,
        );
        expect(parsed.selfCheck, isTrue);
        expect(parsed.referencePath, '/tmp/ref-v0.2.1');
        expect(parsed.workloadIds, <String>[
          'core_small_parse_html_default',
          'core_incremental_chained_unhinted_30_edits',
          'core_streaming_50_chunks',
        ]);
        expect(parsed.rounds, 12);
        expect(parsed.coreOnly, isTrue);
        expect(parsed.flutterOnly, isFalse);
        expect(parsed.tiny, isTrue);
        expect(parsed.skipIdleCheck, isTrue);
        expect(parsed.jsonOutput, isTrue);

        expect(parseReleaseCompareArgs(<String>['--help']).help, isTrue);
        expect(parseReleaseCompareArgs(<String>['-h']).help, isTrue);
      },
    );

    test('parseReleaseCompareArgs rejects conflicting, malformed, odd-round and unknown CLI flags '
        '(Mutation: allow calibration alongside --candidate, accept a card without --base, accept odd --rounds, or silently ignore unknown flags)', () async {
      // Mutation: allow calibration alongside --candidate, accept a card
      // without --base, accept odd --rounds, or silently ignore unknown flags.
      expect(
        () => parseReleaseCompareArgs(<String>['--purpose=card', '--card=x']),
        throwsFormatException,
      );
      expect(
        () => parseReleaseCompareArgs(<String>['--purpose=nightly']),
        throwsFormatException,
      );
      expect(
        () => parseReleaseCompareArgs(<String>['--rounds=11']),
        throwsFormatException,
      );
      expect(parseReleaseCompareArgs(<String>['--rounds=10']).rounds, 10);
      expect(
        parseReleaseCompareArgs(<String>['--wait-for-idle=30m']).waitForIdle,
        const Duration(minutes: 30),
      );
      expect(
        () => parseReleaseCompareArgs(<String>['--wait-for-idle=soon']),
        throwsFormatException,
      );
      expect(
        () => parseReleaseCompareArgs(<String>[
          '--purpose=calibration',
          '--candidate',
          '/tmp/cand',
        ]),
        throwsA(
          isA<FormatException>().having(
            (FormatException e) => e.message,
            'message',
            allOf(contains('calibration'), contains('--candidate')),
          ),
        ),
      );
      const List<String> both = <String>['--core-only', '--flutter-only'];
      expect(() => parseReleaseCompareArgs(both), throwsFormatException);
      expect(
        () => parseReleaseCompareArgs(<String>['--rounds', '0']),
        throwsFormatException,
      );
      expect(
        () => parseReleaseCompareArgs(<String>['--rounds', '-2']),
        throwsFormatException,
      );
      expect(
        () => parseReleaseCompareArgs(<String>['--rounds=abc']),
        throwsFormatException,
      );
      expect(
        () => parseReleaseCompareArgs(<String>['--workload']),
        throwsFormatException,
      );
      expect(
        () => parseReleaseCompareArgs(<String>['--workload=']),
        throwsFormatException,
      );
      expect(
        () => parseReleaseCompareArgs(<String>['--workload', '--json']),
        throwsFormatException,
      );
      expect(
        () => parseReleaseCompareArgs(<String>['--bogus-flag']),
        throwsA(
          isA<FormatException>().having(
            (FormatException e) => e.message,
            'message',
            contains('--bogus-flag'),
          ),
        ),
      );

      expect(await runReleaseCompareCli(<String>['--bogus-flag']), 2);
      expect(
        await runReleaseCompareCli(<String>[
          '--purpose=calibration',
          '--candidate',
          '/tmp/cand',
        ]),
        2,
      );
    });

    test('selectGateWorkloads filters requested ids and fails with the complete list of ids on an unknown id '
        '(Mutation: omit available workload ids from ArgumentError or return unfiltered suite)', () async {
      // Mutation: omit available workload ids from ArgumentError or return unfiltered suite.
      final List<CoreWorkloadSpec> coreSpecs = buildCoreWorkloadSpecs(
        tiny: true,
      );
      expect(coreSpecs.length, 29);
      expect(flutterWorkloadDescriptors.length, 17);

      final SelectedGateWorkloads onlyCore = selectGateWorkloads(
        options: parseReleaseCompareArgs(<String>[
          '--workload',
          'core_incremental_chained_unhinted_30_edits',
        ]),
        availableCoreWorkloads: coreSpecs,
      );
      expect(
        onlyCore.coreWorkloads.map((CoreWorkloadSpec s) => s.id).toList(),
        <String>['core_incremental_chained_unhinted_30_edits'],
      );
      expect(onlyCore.flutterWorkloads, isEmpty);

      final SelectedGateWorkloads onlyFlutter = selectGateWorkloads(
        options: parseReleaseCompareArgs(<String>[
          '--workload=flutter_math_mermaid_cold_first_build',
        ]),
        availableCoreWorkloads: coreSpecs,
      );
      expect(onlyFlutter.coreWorkloads, isEmpty);
      final List<String> selectedFlutterIds = onlyFlutter.flutterWorkloads
          .map((FlutterWorkloadDescriptor s) => s.id)
          .toList();
      expect(selectedFlutterIds, <String>[
        'flutter_math_mermaid_cold_first_build',
      ]);

      late ArgumentError caughtUnknown;
      try {
        selectGateWorkloads(
          options: parseReleaseCompareArgs(<String>[
            '--workload',
            'nonexistent_workload_id',
          ]),
          availableCoreWorkloads: coreSpecs,
        );
        fail('Expected ArgumentError for unknown workload id.');
      } on ArgumentError catch (error) {
        caughtUnknown = error;
      }

      final String message = caughtUnknown.message.toString();
      expect(message, contains('nonexistent_workload_id'));
      for (final CoreWorkloadSpec spec in coreSpecs) {
        expect(message, contains(spec.id));
      }
      for (final FlutterWorkloadDescriptor spec in flutterWorkloadDescriptors) {
        expect(message, contains(spec.id));
      }

      expect(
        () => selectGateWorkloads(
          options: parseReleaseCompareArgs(<String>[
            '--core-only',
            '--workload',
            'flutter_5000_lines_scroll',
          ]),
          availableCoreWorkloads: coreSpecs,
        ),
        throwsA(
          isA<ArgumentError>().having(
            (ArgumentError e) => e.message.toString(),
            'message',
            allOf(
              contains('flutter_5000_lines_scroll'),
              contains('core_small_parse_html_default'),
              isNot(contains('flutter_small_view_first_build')),
            ),
          ),
        ),
      );

      expect(
        await runReleaseCompareCli(<String>[
          '--workload',
          'nonexistent_workload_id',
          '--skip-idle-check',
        ]),
        2,
      );
    });

    test(
      'the compared Flutter catalog keeps its ids, labels, sample counts and '
      'order, holds no candidate-only workload, and --workload names a '
      'candidate-only id as such '
      '(Mutation: add a candidate-only descriptor to flutterWorkloadDescriptors, '
      'reorder the catalog, or drop the candidate-only check in '
      'selectGateWorkloads)',
      () {
        // Mutation: add a candidate-only descriptor to
        // flutterWorkloadDescriptors, reorder the catalog, or drop the
        // candidate-only check in selectGateWorkloads.
        expect(
          <String>[
            for (final FlutterWorkloadDescriptor d
                in flutterWorkloadDescriptors)
              '${d.id}:${d.timedSamples}',
          ],
          <String>[
            'flutter_small_view_first_build:101',
            'flutter_small_non_scrollable_first_build:101',
            'flutter_streaming_mixed_30_chunks:51',
            'flutter_math_mermaid_cold_first_build:71',
            'flutter_math_mermaid_warm_first_build:101',
            'flutter_medium_view_first_build:91',
            'flutter_theme_toggle_light_dark:61',
            'flutter_html_heavy_view_first_build:81',
            'flutter_html_heavy_sliver_first_build:101',
            'flutter_keystroke_rebuild_30_edits:25',
            'flutter_keystroke_data_rebuild_30_edits:25',
            'flutter_5000_lines_scroll:25',
            'flutter_5000_lines_view_first_build:81',
            'flutter_5000_lines_sliver_first_build:101',
            'flutter_document_reader_5000_lines_update:401',
            'flutter_guide_550kb_view_first_build:61',
            'flutter_guide_550kb_sliver_first_build:101',
          ],
        );
        final Set<String> compared = <String>{
          for (final FlutterWorkloadDescriptor d in flutterWorkloadDescriptors)
            d.id,
        };
        expect(candidateOnlyFlutterWorkloads, hasLength(5));
        for (final CandidateOnlyFlutterWorkload w
            in candidateOnlyFlutterWorkloads) {
          expect(compared, isNot(contains(w.descriptor.id)));
          expect(
            () => selectGateWorkloads(
              options: parseReleaseCompareArgs(<String>[
                '--workload',
                w.descriptor.id,
              ]),
            ),
            throwsA(
              isA<ArgumentError>().having(
                (ArgumentError e) => e.message.toString(),
                'message',
                allOf(contains('candidate-only'), contains(w.api)),
              ),
            ),
          );
        }
        for (final String staged in stagedWorkloadFiles) {
          expect(staged, isNot(contains('candidate_only')));
        }
      },
    );

    test(
      'every report lists the candidate-only workloads as not compared, with '
      'the API each exercises '
      '(Mutation: drop candidateOnlyLimitation from GateRunReport.limitations)',
      () {
        // Mutation: drop candidateOnlyLimitation from
        // GateRunReport.limitations.
        for (final LayoutPurpose purpose in LayoutPurpose.values) {
          final GateRunReport report = GateRunReport(
            purpose: purpose,
            hostSummary: 'Test Host',
          );
          expect(report.limitations, contains(candidateOnlyLimitation()));
          final String text = report.formatText(
            referenceSummary: 'ref',
            candidateSummary: 'cand',
          );
          expect(
            text,
            contains(
              '  - Candidate-only, not compared: flutter_container_items_open '
              '(MarkdownRenderOptions(virtualizeContainerItems: false)), '
              'flutter_container_items_open_virtual '
              '(MarkdownRenderOptions(virtualizeContainerItems: true)), '
              'flutter_github_html_heavy_view_first_build '
              '(MarkdownOptions(resolveHtml: true) via '
              'MarkdownOptions.github()), flutter_float_flow_first_build '
              '(MarkdownOptions(resolveHtml: true) via '
              'MarkdownOptions.github(), with a floated <img align="right">), '
              'flutter_float_flow_keystroke_github '
              '(MarkdownOptions(resolveHtml: true) via '
              'MarkdownOptions.github(), with floated <img align="left"> and '
              '<img align="right">). They exercise API 0.2.1 lacks, so no '
              'side of a run builds or times them and no verdict covers '
              'them.',
            ),
          );
        }
      },
    );

    test('parseReleaseCompareArgs reads --build-only '
        '(Mutation: ignore --build-only)', () {
      // Mutation: ignore --build-only.
      expect(parseReleaseCompareArgs(const <String>[]).buildOnly, isFalse);
      expect(
        parseReleaseCompareArgs(const <String>['--build-only']).buildOnly,
        isTrue,
      );
      expect(releaseCompareUsage, contains('[--build-only]'));
    });

    test('core_worker --workload executes isolated workloads including core_incremental_chained_unhinted_30_edits '
        '(Mutation: omit core_incremental_chained_unhinted_30_edits, drop unitDivisor 30, or ignore --workload)', () {
      // Mutation: omit core_incremental_chained_unhinted_30_edits, drop unitDivisor 30, or ignore --workload.
      final List<CoreWorkloadSpec> coreSpecs = buildCoreWorkloadSpecs(
        tiny: true,
      );
      final CoreWorkloadSpec chainedSpec = coreSpecs.firstWhere(
        (CoreWorkloadSpec s) =>
            s.id == 'core_incremental_chained_unhinted_30_edits',
      );
      expect(chainedSpec.unitDivisor, 30);

      final Directory sandbox = Directory.systemTemp.createTempSync(
        'release_compare_worker_cli_',
      );
      try {
        final File outFile = File('${sandbox.path}/chained_30_edits.json');
        final int exitCode = runCoreWorkloadsWorkerMain(<String>[
          '--tiny',
          '--workload',
          'core_incremental_chained_unhinted_30_edits',
          '--out',
          outFile.path,
        ]);
        expect(exitCode, 0);
        expect(outFile.existsSync(), isTrue);

        final WorkerRoundPayload payload = WorkerRoundPayload.fromJson(
          jsonDecode(outFile.readAsStringSync()) as Map<String, Object?>,
        );
        expect(payload.suite, 'core');
        expect(payload.maxRssBytes, greaterThan(0));
        expect(payload.samples.length, 1);
        expect(
          payload.samples.single.id,
          'core_incremental_chained_unhinted_30_edits',
        );
        expect(payload.samples.single.medianUs, greaterThan(0.0));
        expect(payload.samples.single.sampleCount, 3);
        expect(payload.samples.single.peakRssBytes, greaterThan(0));

        expect(
          runCoreWorkloadsWorkerMain(<String>[
            '--tiny',
            '--workload=unknown_core_workload',
          ]),
          2,
        );
      } finally {
        if (sandbox.existsSync()) {
          sandbox.deleteSync(recursive: true);
        }
      }
    });
  });

  group('Metadata consumption, distinct option presets & fixture coverage', () {
    test('consumeDocumentMetadata reads outline, HeadingNode.slug, and remoteImageAddresses across all fixtures '
        '(Mutation: skip outline, HeadingNode.slug, or remoteImageAddresses in consumeDocumentMetadata or leave fixtures without remote images/footnotes/frontmatter)', () {
      // Mutation: skip outline, HeadingNode.slug, or remoteImageAddresses in consumeDocumentMetadata or leave fixtures without remote images/footnotes/frontmatter.
      const MarkdownEngine engine = MarkdownEngine();
      const MarkdownOptions guideOpts = MarkdownOptions(
        budgets: guide550KbBudgets,
      );

      final List<MarkdownDocument> richDocs = <MarkdownDocument>[
        engine.parse(buildSmallBenchmarkDocument()),
        engine.parse(buildMediumBenchmarkDocument()),
        engine.parse(buildGuide550KbDocument(), options: guideOpts),
      ];
      for (final MarkdownDocument doc in richDocs) {
        expect(doc.frontmatter, isNotNull);
        expect(doc.footnotes, isNotEmpty);
        expect(doc.linkDefinitions, isNotEmpty);
        expect(doc.outline, isNotEmpty);
        expect(doc.remoteImageAddresses, isNotEmpty);
        consumeDocumentMetadata(doc);
      }

      final List<MarkdownDocument> allOtherDocs = <MarkdownDocument>[
        engine.parse(buildHtmlHeavyReadmeDocument()),
        engine.parse(buildK56DocumentFixture().baseSource),
        engine.parse(
          buildLargeSectionEditFixture(targetSection: 104).baseSource,
        ),
        engine.parse(buildMathAndMermaidBenchmarkDocument()),
        engine.parse(buildMixedStreaming30ChunksFixture().fullSource),
        engine.parse(buildStreaming50ChunksFixture().fullSource),
      ];
      for (final MarkdownDocument doc in allOtherDocs) {
        expect(doc.outline, isNotEmpty);
        expect(doc.remoteImageAddresses, isNotEmpty);
        consumeDocumentMetadata(doc);
      }

      // Changing heading slug length, nested outline slug length (with zero
      // top-level HeadingNodes), isolated HeadingNode.slug length (with empty
      // outline), or remote image URL length must each alter
      // consumeDocumentMetadata's returned checksum.
      final MarkdownDocument slugShort = engine.parse('# A\n\nBody.\n');
      final MarkdownDocument slugLong = engine.parse(
        '# Alpha Heading Slug\n\nBody.\n',
      );
      expect(
        consumeDocumentMetadata(slugShort),
        isNot(consumeDocumentMetadata(slugLong)),
      );

      final MarkdownDocument nestedOutlineShort = engine.parse('> # A\n');
      final MarkdownDocument nestedOutlineLong = engine.parse(
        '> # Alpha Nested Heading\n',
      );
      expect(
        consumeDocumentMetadata(nestedOutlineShort),
        isNot(consumeDocumentMetadata(nestedOutlineLong)),
      );

      const MarkdownDocument headingOnlyShort = MarkdownDocument(
        source: '# A',
        blocks: <MarkdownBlockNode>[
          HeadingNode(blockId: 'h1', level: 1, text: 'A', slug: 'a'),
        ],
      );
      const MarkdownDocument headingOnlyLong = MarkdownDocument(
        source: '# A',
        blocks: <MarkdownBlockNode>[
          HeadingNode(
            blockId: 'h1',
            level: 1,
            text: 'A',
            slug: 'alpha-heading-slug',
          ),
        ],
      );
      expect(
        consumeDocumentMetadata(headingOnlyShort),
        isNot(consumeDocumentMetadata(headingOnlyLong)),
      );

      final MarkdownDocument imgShort = engine.parse(
        '# Same\n\n![x](https://example.com/a.png)\n',
      );
      final MarkdownDocument imgLong = engine.parse(
        '# Same\n\n![x](https://example.com/much-longer-image-name.png)\n',
      );
      expect(
        consumeDocumentMetadata(imgShort),
        isNot(consumeDocumentMetadata(imgLong)),
      );
    });

    test('every *_extended core workload uses sanitizeHtml: true and differs from *_default, *_gfm, and .commonMark() '
        '(Mutation: configure *_extended with sanitizeHtml: false duplicating MarkdownOptions() or omit .commonMark())', () {
      // Mutation: configure *_extended with sanitizeHtml: false duplicating MarkdownOptions() or omit .commonMark().
      final Map<String, CoreWorkloadSpec> byId = <String, CoreWorkloadSpec>{
        for (final CoreWorkloadSpec spec in buildCoreWorkloadSpecs(tiny: true))
          spec.id: spec,
      };

      const List<String> prefixes = <String>[
        'core_small_parse_html',
        'core_medium_parse_html',
        'core_html_heavy_parse_html',
        'core_5000_lines_parse_html',
        'core_guide_550kb_parse_html',
      ];
      for (final String prefix in prefixes) {
        final int defaultChecksum = byId['${prefix}_default']!
            .buildOperation()();
        final int gfmChecksum = byId['${prefix}_gfm']!.buildOperation()();
        final int extendedChecksum = byId['${prefix}_extended']!
            .buildOperation()();
        expect(
          extendedChecksum,
          isNot(defaultChecksum),
          reason: '${prefix}_extended must not duplicate ${prefix}_default.',
        );
        expect(
          extendedChecksum,
          isNot(gfmChecksum),
          reason: '${prefix}_extended must differ from ${prefix}_gfm.',
        );
        expect(
          defaultChecksum,
          isNot(gfmChecksum),
          reason: '${prefix}_default must differ from ${prefix}_gfm.',
        );
      }

      final int mediumDefault = byId['core_medium_parse_html_default']!
          .buildOperation()();
      final int mediumGfm = byId['core_medium_parse_html_gfm']!
          .buildOperation()();
      final int mediumExtended = byId['core_medium_parse_html_extended']!
          .buildOperation()();
      final int mediumCommonMark = byId['core_medium_parse_html_commonmark']!
          .buildOperation()();
      expect(
        <int>{
          mediumDefault,
          mediumGfm,
          mediumExtended,
          mediumCommonMark,
        }.length,
        4,
      );
    });
  });

  group(
    'Heavy workload samples, per-workload RSS, CLI guards & scheduling',
    () {
      test('workloads whose single sample exceeds 1 ms run at least 15 samples per process '
          '(Mutation: leave heavy guide_550kb samples below 15 or omit runtime 15-sample floor above 1000 us)', () {
        // Mutation: leave heavy guide_550kb samples below 15 or omit runtime 15-sample floor above 1000 us.
        final List<CoreWorkloadSpec> specs = buildCoreWorkloadSpecs();
        for (final CoreWorkloadSpec spec in specs) {
          expect(
            spec.samples,
            greaterThanOrEqualTo(minHeavyWorkloadSamples),
            reason: '${spec.id} must run at least 15 samples per process.',
          );
        }

        int fullCallCount = 0;
        final CoreWorkloadSpec syntheticHeavy = CoreWorkloadSpec(
          id: 'synthetic_over_1ms',
          label: 'Synthetic >1 ms workload configured with 5 samples',
          warmupSamples: 1,
          samples: 5,
          batchIterations: 1,
          buildOperation: () => _buildSpinOp(() => fullCallCount++),
        );

        final WorkloadRoundSample enforced = runCoreWorkloadSpec(
          syntheticHeavy,
          enforceHeavySampleFloor: true,
        );
        expect(enforced.sampleCount, minHeavyWorkloadSamples);
        expect(fullCallCount, 1 + minHeavyWorkloadSamples);

        int tinyCallCount = 0;
        final CoreWorkloadSpec tinySpec = CoreWorkloadSpec(
          id: 'synthetic_tiny_mode',
          label: 'Synthetic >1 ms workload in tiny mode',
          warmupSamples: 1,
          samples: 3,
          batchIterations: 1,
          buildOperation: () => _buildSpinOp(() => tinyCallCount++),
        );
        final WorkloadRoundSample tinySample = runCoreWorkloadSpec(
          tinySpec,
          enforceHeavySampleFloor: false,
        );
        expect(tinySample.sampleCount, 3);
        expect(tinyCallCount, 4);
      });

      test('aggregateFlutterSuiteRounds preserves ref vs cand direction, forwards schedule, and checks per-workload peakRssBytes with 550 KB guide last '
          '(Mutation: swap refMedians and candMedians in aggregateFlutterSuiteRounds, drop schedule, place 550 KB guide ahead of smaller Flutter workloads, or mask per-workload peakRssBytes behind suite maxRssBytes)', () {
        // Mutation: swap refMedians and candMedians in aggregateFlutterSuiteRounds, drop schedule, place 550 KB guide ahead of smaller Flutter workloads, or mask per-workload peakRssBytes behind suite maxRssBytes.
        final List<String> descriptorIds = flutterWorkloadDescriptors
            .map((FlutterWorkloadDescriptor d) => d.id)
            .toList();
        expect(
          descriptorIds.sublist(descriptorIds.length - 2),
          const <String>[
            'flutter_guide_550kb_view_first_build',
            'flutter_guide_550kb_sliver_first_build',
          ],
          reason:
              '550 KB guide workloads must run last so they cannot inflate '
              'ProcessInfo.maxRss ahead of smaller Flutter workloads.',
        );

        const List<FlutterWorkloadDescriptor> pair =
            <FlutterWorkloadDescriptor>[
              FlutterWorkloadDescriptor(
                id: 'flutter_small_view_first_build',
                label: 'Small view',
              ),
              FlutterWorkloadDescriptor(
                id: 'flutter_guide_550kb_view_first_build',
                label: 'Guide view',
              ),
            ];
        final List<RoundExecutionOrder> candFirstSchedule =
            List<RoundExecutionOrder>.generate(
              6,
              (int index) => RoundExecutionOrder(
                roundNumber: index + 1,
                first: ComparisonSide.candidate,
                second: ComparisonSide.reference,
              ),
            );

        const int mib = 1024 * 1024;
        final List<WorkerRoundPayload> refRounds =
            List<WorkerRoundPayload>.generate(
              6,
              (_) => const WorkerRoundPayload(
                suite: 'flutter',
                maxRssBytes: 300 * mib,
                samples: <WorkloadRoundSample>[
                  WorkloadRoundSample(
                    id: 'flutter_small_view_first_build',
                    label: 'Small view',
                    medianUs: 1000.0,
                    peakRssBytes: 150 * mib,
                  ),
                  WorkloadRoundSample(
                    id: 'flutter_guide_550kb_view_first_build',
                    label: 'Guide view',
                    medianUs: 8000.0,
                    peakRssBytes: 300 * mib,
                  ),
                ],
              ),
            );
        final List<WorkerRoundPayload> candRounds =
            List<WorkerRoundPayload>.generate(
              6,
              (_) => const WorkerRoundPayload(
                suite: 'flutter',
                maxRssBytes: 300 * mib,
                samples: <WorkloadRoundSample>[
                  WorkloadRoundSample(
                    id: 'flutter_small_view_first_build',
                    label: 'Small view',
                    medianUs: 1060.0,
                    peakRssBytes: 170 * mib,
                  ),
                  WorkloadRoundSample(
                    id: 'flutter_guide_550kb_view_first_build',
                    label: 'Guide view',
                    medianUs: 7600.0,
                    peakRssBytes: 300 * mib,
                  ),
                ],
              ),
            );

        final ({
          List<WorkloadComparisonResult> workloads,
          List<RssComparisonResult> rssChecks,
        })
        outcome = aggregateFlutterSuiteRounds(
          workloads: pair,
          refRounds: refRounds,
          candRounds: candRounds,
          schedule: candFirstSchedule,
        );

        expect(outcome.workloads.length, 2);
        expect(outcome.workloads[0].referenceMedian, closeTo(1000.0, 1e-6));
        expect(outcome.workloads[0].candidateMedian, closeTo(1060.0, 1e-6));
        expect(outcome.workloads[0].ratio, closeTo(1.06, 1e-6));
        expect(outcome.workloads[0].verdict, WorkloadVerdict.block);
        expect(
          outcome.workloads[0].resolvedFirstToSecondMeanRatio,
          closeTo(1.06, 1e-6),
        );

        expect(outcome.workloads[1].ratio, closeTo(0.95, 1e-6));
        expect(outcome.workloads[1].verdict, WorkloadVerdict.pass);

        // Suite maxRssBytes is 300 MiB on both sides, yet flutter_small_view_first_build
        // grew from 150 MiB to 170 MiB (+13.3% > +10%) and must BLOCK on RSS.
        expect(outcome.rssChecks.length, 2);
        expect(
          outcome.rssChecks[0].workloadId,
          'flutter_small_view_first_build',
        );
        expect(outcome.rssChecks[0].verdict, WorkloadVerdict.block);
        expect(
          outcome.rssChecks[1].workloadId,
          'flutter_guide_550kb_view_first_build',
        );
        expect(outcome.rssChecks[1].verdict, WorkloadVerdict.pass);
      });

      test('buildRoundOrderSchedule alternates odd ref -> cand and even cand -> ref for even and odd counts '
          '(Mutation: run ref -> cand on every round, invert odd/even order, or leave defaultReleaseCompareRounds odd)', () {
        // Mutation: run ref -> cand on every round, invert odd/even order, or leave defaultReleaseCompareRounds odd.
        expect(defaultReleaseCompareRounds, 10);
        expect(defaultReleaseCompareRounds.isEven, isTrue);

        final List<RoundExecutionOrder> evenSchedule = buildRoundOrderSchedule(
          10,
        );
        expect(evenSchedule.length, 10);

        int refFirstEven = 0;
        int candFirstEven = 0;
        for (int i = 0; i < evenSchedule.length; i++) {
          final RoundExecutionOrder step = evenSchedule[i];
          expect(step.roundNumber, i + 1);
          if (step.roundNumber.isOdd) {
            expect(step.first, ComparisonSide.reference);
            expect(step.second, ComparisonSide.candidate);
            expect(step.summary, 'ref -> cand');
            refFirstEven++;
          } else {
            expect(step.first, ComparisonSide.candidate);
            expect(step.second, ComparisonSide.reference);
            expect(step.summary, 'cand -> ref');
            candFirstEven++;
          }
        }
        expect(refFirstEven, 5);
        expect(candFirstEven, 5);

        final List<RoundExecutionOrder> oddSchedule = buildRoundOrderSchedule(
          5,
        );
        expect(
          oddSchedule.map((RoundExecutionOrder s) => s.summary).toList(),
          <String>[
            'ref -> cand',
            'cand -> ref',
            'ref -> cand',
            'cand -> ref',
            'ref -> cand',
          ],
        );
        expect(
          oddSchedule.map((RoundExecutionOrder s) => s.roundNumber).toList(),
          <int>[1, 2, 3, 4, 5],
        );

        expect(() => buildRoundOrderSchedule(0), throwsArgumentError);
        expect(() => buildRoundOrderSchedule(-3), throwsArgumentError);
      });

      test('runInterleavedSchedule warms both sides unmeasured in the same order pattern before alternating measured rounds '
          '(Mutation: skip warmup for one side, include warmup samples in measured rounds, or keep ref -> cand on even rounds)', () async {
        // Mutation: skip warmup for one side, include warmup samples in measured rounds, or keep ref -> cand on even rounds.
        final List<String> evenTrace = <String>[];
        final List<String> evenRoundBanners = <String>[];
        final ({
          Map<String, List<String>> referenceByTarget,
          Map<String, List<String>> candidateByTarget,
          List<RoundExecutionOrder> schedule,
        })
        evenOutcome = await runInterleavedSchedule<String>(
          targetIds: const <String>['w1', 'w2'],
          rounds: 4,
          onRoundStart: (RoundExecutionOrder order, int totalRounds) {
            evenRoundBanners.add(
              'r${order.roundNumber}/$totalRounds:${order.summary}',
            );
          },
          invokeSide:
              (
                String targetId,
                ComparisonSide side, {
                required bool isWarmup,
                required int roundNumber,
              }) async {
                final String phase = isWarmup ? 'warmup' : 'r$roundNumber';
                final String token = '$phase:$targetId:${side.shortLabel}';
                evenTrace.add(token);
                return token;
              },
        );

        expect(evenRoundBanners, <String>[
          'r1/4:ref -> cand',
          'r2/4:cand -> ref',
          'r3/4:ref -> cand',
          'r4/4:cand -> ref',
        ]);
        expect(evenTrace, <String>[
          'warmup:w1:ref',
          'warmup:w1:cand',
          'warmup:w2:cand',
          'warmup:w2:ref',
          'r1:w1:ref',
          'r1:w1:cand',
          'r1:w2:ref',
          'r1:w2:cand',
          'r2:w1:cand',
          'r2:w1:ref',
          'r2:w2:cand',
          'r2:w2:ref',
          'r3:w1:ref',
          'r3:w1:cand',
          'r3:w2:ref',
          'r3:w2:cand',
          'r4:w1:cand',
          'r4:w1:ref',
          'r4:w2:cand',
          'r4:w2:ref',
        ]);
        expect(evenOutcome.referenceByTarget['w1'], <String>[
          'r1:w1:ref',
          'r2:w1:ref',
          'r3:w1:ref',
          'r4:w1:ref',
        ]);
        expect(evenOutcome.candidateByTarget['w1'], <String>[
          'r1:w1:cand',
          'r2:w1:cand',
          'r3:w1:cand',
          'r4:w1:cand',
        ]);
      });

      test('runTwoStageInterleavedSchedule runs each target to its planned rounds and no further, alternates by each target\'s own round index, and runs each pair as one CPU unit '
          '(Mutation: run every target to the largest plan, alternate by a global round counter, or skip the CPU unit)', () async {
        // Mutation: run every target to the largest plan, alternate by a
        // global round counter, or skip the CPU unit.
        const List<String> targets = <String>['a_10', 'b_16', 'c_30'];
        final Map<String, List<String>> calls = <String, List<String>>{
          for (final String t in targets) t: <String>[],
        };
        final _ScriptedClock clock = _ScriptedClock()..foreignPerRead = 1.2;
        final CpuUnitRunner runner = CpuUnitRunner(clock: clock);
        final ({
          Map<String, List<String>> referenceByTarget,
          Map<String, List<String>> candidateByTarget,
        })
        executed = await runTwoStageInterleavedSchedule<String>(
          suite: 'flutter',
          targetIds: targets,
          initialRounds: defaultReleaseCompareRounds,
          cpu: runner,
          invokeSide:
              (
                String id,
                ComparisonSide side, {
                required bool isWarmup,
                required int roundNumber,
              }) async {
                if (!isWarmup) {
                  calls[id]!.add('r$roundNumber:${side.shortLabel}');
                }
                return '$id:$roundNumber:${side.shortLabel}';
              },
          plannedRounds: (String id, List<String> ref, List<String> cand) {
            expect(ref, hasLength(10));
            return <String, int>{'a_10': 10, 'b_16': 16, 'c_30': 30}[id]!;
          },
        );
        expect(executed.referenceByTarget['a_10'], hasLength(10));
        expect(executed.referenceByTarget['b_16'], hasLength(16));
        expect(executed.referenceByTarget['c_30'], hasLength(30));
        expect(executed.candidateByTarget['c_30'], hasLength(30));
        for (final String t in targets) {
          final List<String> c = calls[t]!;
          for (int k = 0; k < c.length; k += 2) {
            final int round = k ~/ 2 + 1;
            expect(
              c[k],
              round.isOdd ? 'r$round:ref' : 'r$round:cand',
              reason: '$t round $round',
            );
          }
        }
        expect(runner.records, hasLength(10 + 16 + 30));
        expect(runner.records.first.cpu.launches, 2);
        expect(runner.records.first.cpu.foreignCores, closeTo(1.2, 1e-9));
      });

      test('aggregateFlutterWorkloadRounds isolates per-workload peak RSS and adaptive round counts across separate flutter_tester processes '
          '(Mutation: pool Flutter RSS across processes or swap reference and candidate payloads in aggregateFlutterWorkloadRounds)', () {
        // Mutation: pool Flutter RSS across processes or swap reference and candidate payloads in aggregateFlutterWorkloadRounds.
        const int mib = 1024 * 1024;
        const List<FlutterWorkloadDescriptor> specs =
            <FlutterWorkloadDescriptor>[
              FlutterWorkloadDescriptor(
                id: 'flutter_small_view_first_build',
                label: 'Small view',
              ),
              FlutterWorkloadDescriptor(
                id: 'flutter_guide_550kb_sliver_first_build',
                label: 'Guide sliver',
              ),
            ];

        List<WorkerRoundPayload> buildPayloads(
          String id,
          int count,
          double medianUs,
          int rssBytes,
        ) {
          return <WorkerRoundPayload>[
            for (int i = 0; i < count; i++)
              WorkerRoundPayload(
                suite: 'flutter',
                maxRssBytes: rssBytes,
                samples: <WorkloadRoundSample>[
                  WorkloadRoundSample(
                    id: id,
                    label: id,
                    medianUs: medianUs,
                    sampleCount: 25,
                    peakRssBytes: rssBytes,
                  ),
                ],
              ),
          ];
        }

        final ({
          List<WorkloadComparisonResult> workloads,
          List<RssComparisonResult> rssChecks,
        })
        outcome = aggregateFlutterWorkloadRounds(
          workloads: specs,
          referencePayloadsByWorkload: <String, List<WorkerRoundPayload>>{
            'flutter_small_view_first_build': buildPayloads(
              'flutter_small_view_first_build',
              10,
              2000.0,
              180 * mib,
            ),
            'flutter_guide_550kb_sliver_first_build': buildPayloads(
              'flutter_guide_550kb_sliver_first_build',
              16,
              1900.0,
              320 * mib,
            ),
          },
          candidatePayloadsByWorkload: <String, List<WorkerRoundPayload>>{
            'flutter_small_view_first_build': buildPayloads(
              'flutter_small_view_first_build',
              10,
              2000.0,
              210 * mib,
            ),
            'flutter_guide_550kb_sliver_first_build': buildPayloads(
              'flutter_guide_550kb_sliver_first_build',
              16,
              1880.0,
              322 * mib,
            ),
          },
        );

        expect(outcome.workloads[0].roundsExecuted, 10);
        expect(outcome.workloads[0].verdict, WorkloadVerdict.pass);
        expect(outcome.workloads[1].roundsExecuted, 16);
        expect(outcome.workloads[1].verdict, WorkloadVerdict.pass);
        expect(
          outcome.rssChecks[0].workloadId,
          'flutter_small_view_first_build',
        );
        expect(outcome.rssChecks[0].verdict, WorkloadVerdict.block);
        expect(
          outcome.rssChecks[1].workloadId,
          'flutter_guide_550kb_sliver_first_build',
        );
        expect(outcome.rssChecks[1].verdict, WorkloadVerdict.pass);
      });
    },
  );
}

int Function() _buildSpinOp(void Function() onCall) {
  return () {
    onCall();
    final Stopwatch spin = Stopwatch()..start();
    while (spin.elapsedMicroseconds < 1400) {
      // Deterministic >1 ms busy spin.
    }
    spin.stop();
    return spin.elapsedMicroseconds;
  };
}

/// A clock whose host-wide busy CPU grows by [foreignPerRead] core-seconds
/// per read beyond the gate's own 0.25 s and the 0.1 s launch credit of a
/// two-launch unit, with wall time advancing one second per read.
final class _ScriptedClock implements CpuClock {
  double foreignPerRead = 0.0;
  double _busy = 0.0;
  double _own = 0.0;
  int _reads = 0;

  @override
  CpuSnapshot? read() {
    if (_reads > 0) {
      _busy += foreignPerRead + 0.25 + 2 * perLaunchDaemonCoreSeconds;
      _own += 0.25;
    }
    _reads++;
    return CpuSnapshot(
      cpuTicks: <List<int>>[
        <int>[(_busy * 100).round() & 0xffffffff, 0, 0, 0],
      ],
      ticksPerSecond: 100,
      ownSeconds: _own,
      wallMicros: _reads * 1000000,
    );
  }
}
