import 'dart:convert';
import 'dart:io';

import 'package:markdown_engine/markdown_engine.dart';

import 'benchmark_workloads.dart';

/// Single-sample elapsed threshold (`1,000 us` = `1 ms`) above which a workload
/// must collect at least [minHeavyWorkloadSamples] samples per process.
const double heavyWorkloadSampleThresholdUs = 1000.0;

/// Minimum timed samples executed per process for workloads exceeding
/// [heavyWorkloadSampleThresholdUs].
const int minHeavyWorkloadSamples = 15;

/// Default number of timed samples (`101`) one `flutter_tester` process
/// collects per Flutter workload.
///
/// A process costs about two seconds to start, so timed samples are cheap next
/// to extra rounds: at `101` samples of `5`-`10 ms` the timed phase takes about
/// a second and the within-process noise of the paired per-round statistic
/// drops by `sqrt(101 / 15) = 2.6x` against `15` samples. Workloads whose
/// single sample costs more set a smaller [FlutterWorkloadDescriptor.timedSamples]
/// with about the same timed duration.
const int defaultFlutterTimedSamples = 101;

/// Usage banner printed by `core_worker --help`.
const String coreWorkerUsage =
    'Usage: core_worker [--workload <id>] [--tiny] [--repeat <N>] '
    '[--out <path>]';

/// Core workloads that a card run reports without gating; a release run gates
/// them. `core_streamed_then_edited` times the streamed path a card's base
/// already carries before 0.3.0.
const Set<String> reportedInCard = <String>{'core_streamed_then_edited'};

/// Single round measurement produced by a core or Flutter benchmark workload.
final class WorkloadRoundSample {
  /// Creates a [WorkloadRoundSample].
  const WorkloadRoundSample({
    required this.id,
    required this.label,
    required this.medianUs,
    this.sampleCount,
    this.peakRssBytes,
    this.samplesUs,
  });

  /// Deserializes a [WorkloadRoundSample] from JSON.
  factory WorkloadRoundSample.fromJson(Map<String, Object?> json) {
    return WorkloadRoundSample(
      id: json['id'] as String,
      label: json['label'] as String,
      medianUs: (json['medianUs'] as num).toDouble(),
      sampleCount: (json['sampleCount'] as num?)?.toInt(),
      peakRssBytes: (json['peakRssBytes'] as num?)?.toInt(),
      samplesUs: (json['samplesUs'] as List<Object?>?)
          ?.map((Object? v) => (v! as num).toDouble())
          .toList(growable: false),
    );
  }

  /// Stable workload identifier matched between reference and candidate runs.
  final String id;

  /// Human-readable workload label.
  final String label;

  /// Round median (`p50`) latency in microseconds.
  final double medianUs;

  /// Timed sample windows collected in this process, when recorded.
  final int? sampleCount;

  /// Per-workload peak resident set size in bytes observed immediately after
  /// running this workload, when recorded.
  final int? peakRssBytes;

  /// Timed samples in execution order (per-unit microseconds), when recorded.
  ///
  /// Sample `i` runs the same work at the same point of the process's life
  /// on both sides, so the verdict pairs samples by index.
  final List<double>? samplesUs;

  /// Serializes this sample to JSON.
  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'label': label,
    'medianUs': medianUs,
    if (sampleCount != null) 'sampleCount': sampleCount,
    if (peakRssBytes != null) 'peakRssBytes': peakRssBytes,
    if (samplesUs != null) 'samplesUs': samplesUs,
  };
}

/// Complete single-round payload emitted by a core or Flutter worker process.
final class WorkerRoundPayload {
  /// Creates a [WorkerRoundPayload].
  const WorkerRoundPayload({
    required this.suite,
    required this.maxRssBytes,
    required this.samples,
    this.timerFrequency,
  });

  /// Deserializes a [WorkerRoundPayload] from JSON.
  factory WorkerRoundPayload.fromJson(Map<String, Object?> json) {
    final List<Object?> rawSamples = json['samples'] as List<Object?>;
    return WorkerRoundPayload(
      suite: json['suite'] as String,
      maxRssBytes: (json['maxRssBytes'] as num).toInt(),
      timerFrequency: (json['timerFrequency'] as num?)?.toInt(),
      samples: rawSamples
          .map(
            (Object? item) =>
                WorkloadRoundSample.fromJson(item! as Map<String, Object?>),
          )
          .toList(growable: false),
    );
  }

  /// Target suite identifier (`core` or `flutter`).
  final String suite;

  /// Peak resident set size (`ProcessInfo.maxRss`) in bytes for this process.
  final int maxRssBytes;

  /// Per-workload median measurements recorded in this process.
  final List<WorkloadRoundSample> samples;

  /// `Stopwatch.frequency` (ticks per second) the samples were timed with,
  /// when recorded.
  final int? timerFrequency;

  /// Serializes this payload to JSON.
  Map<String, Object?> toJson() => <String, Object?>{
    'suite': suite,
    'maxRssBytes': maxRssBytes,
    'timerFrequency': ?timerFrequency,
    'samples': samples
        .map((WorkloadRoundSample s) => s.toJson())
        .toList(growable: false),
  };
}

/// Pure-Dart metadata descriptor for a `0.2.1`-API Flutter widget workload.
final class FlutterWorkloadDescriptor {
  /// Creates a [FlutterWorkloadDescriptor].
  const FlutterWorkloadDescriptor({
    required this.id,
    required this.label,
    this.timedSamples = defaultFlutterTimedSamples,
  });

  /// Stable workload identifier matched between reference and candidate runs.
  final String id;

  /// Short human-readable workload description.
  final String label;

  /// Fixed number of timed samples one process collects in full mode.
  final int timedSamples;
}

/// Canonical Flutter widget workload catalog shared between the pure-Dart
/// driver and `lib/flutter_workloads.dart`, ordered from smallest to largest
/// document footprint so heavy `550 KB` guide runs never mask smaller
/// workloads' `ProcessInfo.maxRss` high-water marks.
const List<FlutterWorkloadDescriptor> flutterWorkloadDescriptors =
    <FlutterWorkloadDescriptor>[
      FlutterWorkloadDescriptor(
        id: 'flutter_small_view_first_build',
        label: 'Small (~1.5 KB) MarkdownView first build + layout',
      ),
      FlutterWorkloadDescriptor(
        id: 'flutter_small_non_scrollable_first_build',
        label: 'Small (~1.5 KB) MarkdownView(scrollable: false) first build',
      ),
      FlutterWorkloadDescriptor(
        id: 'flutter_streaming_mixed_30_chunks',
        label:
            'Mixed 30-chunk MarkdownView.streaming (math + Mermaid, per-chunk)',
        timedSamples: 51,
      ),
      FlutterWorkloadDescriptor(
        id: 'flutter_math_mermaid_cold_first_build',
        label: 'Math + Mermaid MarkdownView first build (cold LRU)',
        timedSamples: 71,
      ),
      FlutterWorkloadDescriptor(
        id: 'flutter_math_mermaid_warm_first_build',
        label: 'Math + Mermaid MarkdownView first build (warm LRU)',
      ),
      FlutterWorkloadDescriptor(
        id: 'flutter_medium_view_first_build',
        label: 'Medium (~25 KB) MarkdownView first build + layout',
        timedSamples: 91,
      ),
      FlutterWorkloadDescriptor(
        id: 'flutter_theme_toggle_light_dark',
        label: 'Medium (~25 KB) Light <-> Dark theme toggle (per-toggle)',
        timedSamples: 61,
      ),
      FlutterWorkloadDescriptor(
        id: 'flutter_html_heavy_view_first_build',
        label: 'HTML-heavy (~28 KB) MarkdownView first build + layout',
        timedSamples: 81,
      ),
      FlutterWorkloadDescriptor(
        id: 'flutter_html_heavy_sliver_first_build',
        label: 'HTML-heavy (~28 KB) SliverMarkdownDocument first build',
      ),
      FlutterWorkloadDescriptor(
        id: 'flutter_keystroke_rebuild_30_edits',
        label: 'Keystroke document replace (30 edits, per-edit)',
        timedSamples: 25,
      ),
      FlutterWorkloadDescriptor(
        id: 'flutter_keystroke_data_rebuild_30_edits',
        label: 'Keystroke MarkdownView(data) rebuild (30 edits, per-edit)',
        timedSamples: 25,
      ),
      FlutterWorkloadDescriptor(
        id: 'flutter_5000_lines_scroll',
        label: '5,000-line scroll + anchor jump (25 steps, per-step)',
        timedSamples: 25,
      ),
      FlutterWorkloadDescriptor(
        id: 'flutter_5000_lines_view_first_build',
        label: '5,000-line MarkdownView first build + layout',
        timedSamples: 81,
      ),
      FlutterWorkloadDescriptor(
        id: 'flutter_5000_lines_sliver_first_build',
        label: '5,000-line SliverMarkdownDocument first build + layout',
      ),
      FlutterWorkloadDescriptor(
        id: 'flutter_document_reader_5000_lines_update',
        label: '5,000-line MarkdownDocumentReader.update isolate parse + view',
        timedSamples: 401,
      ),
      FlutterWorkloadDescriptor(
        id: 'flutter_guide_550kb_view_first_build',
        label: 'Guide (~550 KB) MarkdownView first build + layout',
        timedSamples: 61,
      ),
      FlutterWorkloadDescriptor(
        id: 'flutter_guide_550kb_sliver_first_build',
        label: 'Guide (~550 KB) SliverMarkdownDocument first build + layout',
      ),
    ];

/// Reads the lazy document metadata consumed by editor hosts
/// ([MarkdownDocument.outline], every [MarkdownOutlineItem.slug] and
/// [HeadingNode.slug], and [MarkdownDocument.remoteImageAddresses]) and folds
/// them into an integer checksum so dead-code elimination cannot elide them.
int consumeDocumentMetadata(MarkdownDocument doc) {
  int acc = doc.blocks.length;
  final List<MarkdownOutlineItem> outline = doc.outline;
  acc = (acc * 31 + outline.length) & 0x3fffffff;
  for (int i = 0; i < outline.length; i++) {
    acc = (acc * 31 + outline[i].slug.length) & 0x3fffffff;
  }
  final List<MarkdownBlockNode> blocks = doc.blocks;
  for (int i = 0; i < blocks.length; i++) {
    final MarkdownBlockNode block = blocks[i];
    if (block is HeadingNode) {
      acc = (acc * 37 + (block.slug?.length ?? 0)) & 0x3fffffff;
    }
  }
  final List<String> remoteImages = doc.remoteImageAddresses;
  acc = (acc * 41 + remoteImages.length) & 0x3fffffff;
  for (int i = 0; i < remoteImages.length; i++) {
    acc = (acc * 43 + remoteImages[i].length) & 0x3fffffff;
  }
  return acc;
}

/// Parsed command-line options for `bin/core_worker.dart`.
final class CoreWorkerCliOptions {
  /// Creates a [CoreWorkerCliOptions].
  const CoreWorkerCliOptions({
    this.help = false,
    this.tiny = false,
    this.repeat = 1,
    this.outPath,
    this.workloadIds = const <String>[],
  });

  /// Whether `--help` or `-h` was requested.
  final bool help;

  /// Whether `--tiny` smoke-run iteration counts were requested.
  final bool tiny;

  /// How many times the selected workloads run on the same code path in this
  /// process (`--repeat`, `>= 1`); the payload of the last run is written.
  final int repeat;

  /// Optional JSON output file path (`--out`).
  final String? outPath;

  /// Requested workload identifiers (`--workload`), or empty for all workloads.
  final List<String> workloadIds;
}

/// Parses command-line arguments for `bin/core_worker.dart`.
///
/// Throws a [FormatException] when an unknown flag or missing option value is
/// encountered.
CoreWorkerCliOptions parseCoreWorkerArgs(List<String> args) {
  if (args.contains('--help') || args.contains('-h')) {
    return const CoreWorkerCliOptions(help: true);
  }

  bool tiny = false;
  int repeat = 1;
  String? outPath;
  final List<String> workloadIds = <String>[];

  int parseRepeat(String raw) {
    final int? parsed = int.tryParse(raw.trim());
    if (parsed == null || parsed < 1) {
      throw FormatException('--repeat requires an integer >= 1 (got "$raw").');
    }
    return parsed;
  }

  for (int i = 0; i < args.length; i++) {
    final String arg = args[i];
    if (arg == '--tiny') {
      tiny = true;
    } else if (arg == '--repeat') {
      if (i + 1 >= args.length || args[i + 1].startsWith('--')) {
        throw const FormatException('--repeat requires a count.');
      }
      repeat = parseRepeat(args[++i]);
    } else if (arg.startsWith('--repeat=')) {
      repeat = parseRepeat(arg.substring('--repeat='.length));
    } else if (arg == '--out') {
      if (i + 1 >= args.length || args[i + 1].startsWith('--')) {
        throw const FormatException('--out requires a file path.');
      }
      final String value = args[++i].trim();
      if (value.isEmpty) {
        throw const FormatException('--out requires a non-empty file path.');
      }
      outPath = value;
    } else if (arg.startsWith('--out=')) {
      final String value = arg.substring('--out='.length).trim();
      if (value.isEmpty) {
        throw const FormatException('--out requires a non-empty file path.');
      }
      outPath = value;
    } else if (arg == '--workload') {
      if (i + 1 >= args.length || args[i + 1].startsWith('--')) {
        throw const FormatException('--workload requires a workload id.');
      }
      _appendWorkloadTokens(workloadIds, args[++i]);
    } else if (arg.startsWith('--workload=')) {
      _appendWorkloadTokens(workloadIds, arg.substring('--workload='.length));
    } else {
      throw FormatException('Unknown core_worker argument "$arg".');
    }
  }

  return CoreWorkerCliOptions(
    tiny: tiny,
    repeat: repeat,
    outPath: outPath,
    workloadIds: List<String>.unmodifiable(workloadIds),
  );
}

void _appendWorkloadTokens(List<String> target, String raw) {
  final List<String> parts = raw
      .split(',')
      .map((String s) => s.trim())
      .where((String s) => s.isNotEmpty)
      .toList(growable: false);
  if (parts.isEmpty) {
    throw const FormatException('--workload requires a non-empty workload id.');
  }
  target.addAll(parts);
}

/// Filters [specs] to [workloadIds] in canonical order, or returns all [specs]
/// when [workloadIds] is `null` or empty.
///
/// Throws an [ArgumentError] listing every valid core workload identifier when
/// any entry in [workloadIds] is unknown.
List<CoreWorkloadSpec> selectCoreWorkloads(
  List<CoreWorkloadSpec> specs, {
  Iterable<String>? workloadIds,
}) {
  if (workloadIds == null || workloadIds.isEmpty) {
    return List<CoreWorkloadSpec>.unmodifiable(specs);
  }
  final Set<String> validIds = <String>{
    for (final CoreWorkloadSpec spec in specs) spec.id,
  };
  final Set<String> requested = <String>{};
  for (final String id in workloadIds) {
    if (!validIds.contains(id)) {
      throw ArgumentError(
        'Unknown workload id "$id". '
        'Available workload ids: ${validIds.join(', ')}',
      );
    }
    requested.add(id);
  }
  return specs
      .where((CoreWorkloadSpec spec) => requested.contains(spec.id))
      .toList(growable: false);
}

/// Filters [specs] to [workloadIds] in canonical order, or returns all [specs]
/// when [workloadIds] is `null` or empty.
///
/// Throws an [ArgumentError] listing every valid Flutter workload identifier
/// when any entry in [workloadIds] is unknown.
List<FlutterWorkloadDescriptor> selectFlutterWorkloads(
  List<FlutterWorkloadDescriptor> specs, {
  Iterable<String>? workloadIds,
}) {
  if (workloadIds == null || workloadIds.isEmpty) {
    return List<FlutterWorkloadDescriptor>.unmodifiable(specs);
  }
  final Set<String> validIds = <String>{
    for (final FlutterWorkloadDescriptor spec in specs) spec.id,
  };
  final Set<String> requested = <String>{};
  for (final String id in workloadIds) {
    if (!validIds.contains(id)) {
      throw ArgumentError(
        'Unknown workload id "$id". '
        'Available workload ids: ${validIds.join(', ')}',
      );
    }
    requested.add(id);
  }
  return specs
      .where((FlutterWorkloadDescriptor spec) => requested.contains(spec.id))
      .toList(growable: false);
}

/// Isolated pure-Dart core workload descriptor using strictly `0.2.1` public APIs.
final class CoreWorkloadSpec {
  /// Creates a [CoreWorkloadSpec].
  const CoreWorkloadSpec({
    required this.id,
    required this.label,
    required this.warmupSamples,
    required this.samples,
    required this.batchIterations,
    required this.buildOperation,
    this.unitDivisor = 1,
    this.prepareSample,
  });

  /// Stable workload identifier.
  final String id;

  /// Short human-readable workload description.
  final String label;

  /// Unmeasured warmup sample windows executed before timed sampling.
  final int warmupSamples;

  /// Timed sample windows executed to compute this round's median.
  final int samples;

  /// Consecutive operations executed per sample window.
  final int batchIterations;

  /// Sub-units per operation (for example `50` chunks in streaming or `30`
  /// chained edits).
  final int unitDivisor;

  /// Constructs the workload's fixture immediately before execution and returns
  /// its single-iteration callback.
  final int Function() Function() buildOperation;

  /// Optional untimed step run before each warmup and each timed sample,
  /// outside the stopwatch, after [buildOperation]; it readies the inputs the
  /// next [batchIterations] operations consume.
  final void Function()? prepareSample;
}

/// Builds the complete `0.2.1`-API pure-Dart core workload suite (`29` workloads).
List<CoreWorkloadSpec> buildCoreWorkloadSpecs({bool tiny = false}) {
  const MarkdownOptions defaultOptions = MarkdownOptions();
  const MarkdownOptions commonMarkOptions = MarkdownOptions.commonMark();
  const MarkdownOptions gfmOptions = MarkdownOptions.gfm();
  const MarkdownOptions extendedSanitizedOptions = MarkdownOptions.extended(
    sanitizeHtml: true,
  );

  const MarkdownOptions guideDefaultOptions = MarkdownOptions(
    budgets: guide550KbBudgets,
  );
  const MarkdownOptions guideGfmOptions = MarkdownOptions.gfm(
    budgets: guide550KbBudgets,
  );
  const MarkdownOptions guideExtendedSanitizedOptions =
      MarkdownOptions.extended(sanitizeHtml: true, budgets: guide550KbBudgets);

  const MarkdownEngine defaultEngine = MarkdownEngine(
    defaultOptions: defaultOptions,
  );
  const MarkdownEngine commonMarkEngine = MarkdownEngine(
    defaultOptions: commonMarkOptions,
  );
  const MarkdownEngine gfmEngine = MarkdownEngine(defaultOptions: gfmOptions);
  const MarkdownEngine extendedSanitizedEngine = MarkdownEngine(
    defaultOptions: extendedSanitizedOptions,
  );
  const IncrementalMarkdownParser defaultIncremental =
      IncrementalMarkdownParser(engine: defaultEngine);
  const IncrementalMarkdownParser gfmIncremental = IncrementalMarkdownParser(
    engine: gfmEngine,
  );

  final int measuredSamples = tiny ? 3 : minHeavyWorkloadSamples;

  return <CoreWorkloadSpec>[
    CoreWorkloadSpec(
      id: 'core_small_parse_html_default',
      label: 'Small (~1.5 KB) parse + metadata + toHtml [MarkdownOptions()]',
      warmupSamples: tiny ? 1 : 10,
      samples: measuredSamples,
      batchIterations: tiny ? 10 : 200,
      buildOperation: () {
        final String doc = buildSmallBenchmarkDocument();
        return () => _parseConsumeAndRenderHtml(defaultEngine, doc);
      },
    ),
    CoreWorkloadSpec(
      id: 'core_small_parse_html_gfm',
      label: 'Small (~1.5 KB) parse + metadata + toHtml [.gfm()]',
      warmupSamples: tiny ? 1 : 10,
      samples: measuredSamples,
      batchIterations: tiny ? 10 : 200,
      buildOperation: () {
        final String doc = buildSmallBenchmarkDocument();
        return () => _parseConsumeAndRenderHtml(gfmEngine, doc);
      },
    ),
    CoreWorkloadSpec(
      id: 'core_small_parse_html_extended',
      label:
          'Small (~1.5 KB) parse + metadata + toHtml '
          '[.extended(sanitizeHtml: true)]',
      warmupSamples: tiny ? 1 : 10,
      samples: measuredSamples,
      batchIterations: tiny ? 10 : 200,
      buildOperation: () {
        final String doc = buildSmallBenchmarkDocument();
        return () => _parseConsumeAndRenderHtml(extendedSanitizedEngine, doc);
      },
    ),
    CoreWorkloadSpec(
      id: 'core_medium_parse_html_default',
      label: 'Medium (~25 KB) parse + metadata + toHtml [MarkdownOptions()]',
      warmupSamples: tiny ? 1 : 8,
      samples: measuredSamples,
      batchIterations: tiny ? 2 : 12,
      buildOperation: () {
        final String doc = buildMediumBenchmarkDocument();
        return () => _parseConsumeAndRenderHtml(defaultEngine, doc);
      },
    ),
    CoreWorkloadSpec(
      id: 'core_medium_parse_html_commonmark',
      label: 'Medium (~25 KB) parse + metadata + toHtml [.commonMark()]',
      warmupSamples: tiny ? 1 : 8,
      samples: measuredSamples,
      batchIterations: tiny ? 2 : 12,
      buildOperation: () {
        final String doc = buildMediumBenchmarkDocument();
        return () => _parseConsumeAndRenderHtml(commonMarkEngine, doc);
      },
    ),
    CoreWorkloadSpec(
      id: 'core_medium_parse_html_gfm',
      label: 'Medium (~25 KB) parse + metadata + toHtml [.gfm()]',
      warmupSamples: tiny ? 1 : 8,
      samples: measuredSamples,
      batchIterations: tiny ? 2 : 12,
      buildOperation: () {
        final String doc = buildMediumBenchmarkDocument();
        return () => _parseConsumeAndRenderHtml(gfmEngine, doc);
      },
    ),
    CoreWorkloadSpec(
      id: 'core_medium_parse_html_extended',
      label:
          'Medium (~25 KB) parse + metadata + toHtml '
          '[.extended(sanitizeHtml: true)]',
      warmupSamples: tiny ? 1 : 8,
      samples: measuredSamples,
      batchIterations: tiny ? 2 : 12,
      buildOperation: () {
        final String doc = buildMediumBenchmarkDocument();
        return () => _parseConsumeAndRenderHtml(extendedSanitizedEngine, doc);
      },
    ),
    CoreWorkloadSpec(
      id: 'core_html_heavy_parse_html_default',
      label:
          'HTML-heavy (~28 KB) parse + metadata + toHtml [MarkdownOptions()]',
      warmupSamples: tiny ? 1 : 8,
      samples: measuredSamples,
      batchIterations: tiny ? 2 : 12,
      buildOperation: () {
        final String doc = buildHtmlHeavyReadmeDocument();
        return () => _parseConsumeAndRenderHtml(defaultEngine, doc);
      },
    ),
    CoreWorkloadSpec(
      id: 'core_html_heavy_parse_html_gfm',
      label: 'HTML-heavy (~28 KB) parse + metadata + toHtml [.gfm()]',
      warmupSamples: tiny ? 1 : 8,
      samples: measuredSamples,
      batchIterations: tiny ? 2 : 12,
      buildOperation: () {
        final String doc = buildHtmlHeavyReadmeDocument();
        return () => _parseConsumeAndRenderHtml(gfmEngine, doc);
      },
    ),
    CoreWorkloadSpec(
      id: 'core_html_heavy_parse_html_extended',
      label:
          'HTML-heavy (~28 KB) parse + metadata + toHtml '
          '[.extended(sanitizeHtml: true)]',
      warmupSamples: tiny ? 1 : 8,
      samples: measuredSamples,
      batchIterations: tiny ? 2 : 12,
      buildOperation: () {
        final String doc = buildHtmlHeavyReadmeDocument();
        return () => _parseConsumeAndRenderHtml(extendedSanitizedEngine, doc);
      },
    ),
    CoreWorkloadSpec(
      id: 'core_5000_lines_parse_html_default',
      label: '5,000-line K56 parse + metadata + toHtml [MarkdownOptions()]',
      warmupSamples: tiny ? 1 : 8,
      samples: measuredSamples,
      batchIterations: tiny ? 1 : 2,
      buildOperation: () {
        final String source = buildK56DocumentFixture().baseSource;
        return () => _parseConsumeAndRenderHtml(defaultEngine, source);
      },
    ),
    CoreWorkloadSpec(
      id: 'core_5000_lines_parse_html_gfm',
      label: '5,000-line doc parse + metadata + toHtml [.gfm()]',
      warmupSamples: tiny ? 1 : 8,
      samples: measuredSamples,
      batchIterations: tiny ? 1 : 2,
      buildOperation: () {
        final String source = buildLargeSectionEditFixture(targetSection: 104)
            .baseSource;
        return () => _parseConsumeAndRenderHtml(gfmEngine, source);
      },
    ),
    CoreWorkloadSpec(
      id: 'core_5000_lines_parse_html_extended',
      label:
          '5,000-line K56 parse + metadata + toHtml '
          '[.extended(sanitizeHtml: true)]',
      warmupSamples: tiny ? 1 : 8,
      samples: measuredSamples,
      batchIterations: tiny ? 1 : 2,
      buildOperation: () {
        final String source = buildK56DocumentFixture().baseSource;
        return () =>
            _parseConsumeAndRenderHtml(extendedSanitizedEngine, source);
      },
    ),
    CoreWorkloadSpec(
      id: 'core_guide_550kb_parse_html_default',
      label: 'Guide (~550 KB) parse + metadata + toHtml [MarkdownOptions()]',
      warmupSamples: tiny ? 1 : 8,
      samples: measuredSamples,
      batchIterations: 1,
      buildOperation: () {
        final String guide = buildGuide550KbDocument();
        return () => _parseConsumeAndRenderHtml(
          defaultEngine,
          guide,
          options: guideDefaultOptions,
        );
      },
    ),
    CoreWorkloadSpec(
      id: 'core_guide_550kb_parse_html_gfm',
      label: 'Guide (~550 KB) parse + metadata + toHtml [.gfm()]',
      warmupSamples: tiny ? 1 : 8,
      samples: measuredSamples,
      batchIterations: 1,
      buildOperation: () {
        final String guide = buildGuide550KbDocument();
        return () => _parseConsumeAndRenderHtml(
          gfmEngine,
          guide,
          options: guideGfmOptions,
        );
      },
    ),
    CoreWorkloadSpec(
      id: 'core_guide_550kb_parse_html_extended',
      label:
          'Guide (~550 KB) parse + metadata + toHtml '
          '[.extended(sanitizeHtml: true)]',
      warmupSamples: tiny ? 1 : 8,
      samples: measuredSamples,
      batchIterations: 1,
      buildOperation: () {
        final String guide = buildGuide550KbDocument();
        return () => _parseConsumeAndRenderHtml(
          extendedSanitizedEngine,
          guide,
          options: guideExtendedSanitizedOptions,
        );
      },
    ),
    CoreWorkloadSpec(
      id: 'core_incremental_edit_top',
      label: 'Incremental edit at top + metadata (5,000 lines)',
      warmupSamples: tiny ? 1 : 30,
      samples: measuredSamples,
      batchIterations: tiny ? 3 : 25,
      buildOperation: () => _buildVerifiedIncrementalEditOp(
        engine: gfmEngine,
        incrementalParser: gfmIncremental,
        targetSection: 1,
      ),
    ),
    CoreWorkloadSpec(
      id: 'core_incremental_edit_middle',
      label: 'Incremental edit at middle + metadata (5,000 lines)',
      warmupSamples: tiny ? 1 : 30,
      samples: measuredSamples,
      batchIterations: tiny ? 3 : 25,
      buildOperation: () => _buildVerifiedIncrementalEditOp(
        engine: gfmEngine,
        incrementalParser: gfmIncremental,
        targetSection: 104,
      ),
    ),
    CoreWorkloadSpec(
      id: 'core_incremental_edit_end',
      label: 'Incremental edit at end + metadata (5,000 lines)',
      warmupSamples: tiny ? 1 : 30,
      samples: measuredSamples,
      batchIterations: tiny ? 3 : 25,
      buildOperation: () => _buildVerifiedIncrementalEditOp(
        engine: gfmEngine,
        incrementalParser: gfmIncremental,
        targetSection: 208,
      ),
    ),
    _linkDefinitionTypingSpec(
      id: 'core_incremental_linkdefs_suffix_paragraph',
      label:
          'Typing at top, 500 link definitions in one trailing paragraph '
          '(5,000 lines, per keystroke)',
      placement: _LinkDefinitionPlacement.suffixParagraph,
      engine: gfmEngine,
      incrementalParser: gfmIncremental,
      tiny: tiny,
      samples: measuredSamples,
    ),
    _linkDefinitionTypingSpec(
      id: 'core_incremental_linkdefs_suffix_blocks',
      label:
          'Typing at top, 500 link definitions in their own trailing blocks '
          '(5,000 lines, per keystroke)',
      placement: _LinkDefinitionPlacement.suffixBlocks,
      engine: gfmEngine,
      incrementalParser: gfmIncremental,
      tiny: tiny,
      samples: measuredSamples,
    ),
    _linkDefinitionTypingSpec(
      id: 'core_incremental_linkdefs_prefix',
      label:
          'Typing at bottom, 500 link definitions at the top '
          '(5,000 lines, per keystroke)',
      placement: _LinkDefinitionPlacement.prefixBlocks,
      engine: gfmEngine,
      incrementalParser: gfmIncremental,
      tiny: tiny,
      samples: measuredSamples,
    ),
    CoreWorkloadSpec(
      id: 'core_incremental_chained_unhinted_30_edits',
      label:
          'Chained unhinted incremental 30 edits + metadata '
          '(5,000 lines, per-edit)',
      warmupSamples: tiny ? 1 : 8,
      samples: measuredSamples,
      batchIterations: tiny ? 1 : 2,
      unitDivisor: 30,
      buildOperation: () => _buildChainedUnhinted30EditsOp(
        engine: defaultEngine,
        incrementalParser: defaultIncremental,
      ),
    ),
    CoreWorkloadSpec(
      id: 'core_incremental_footnote_reparse_edit',
      label:
          'Incremental edit on footnote + frontmatter doc '
          '(~25 KB, full-reparse path)',
      warmupSamples: tiny ? 1 : 8,
      samples: measuredSamples,
      batchIterations: tiny ? 2 : 12,
      buildOperation: () => _buildFootnoteIncrementalEditOp(
        engine: defaultEngine,
        incrementalParser: defaultIncremental,
      ),
    ),
    CoreWorkloadSpec(
      id: 'core_streaming_50_chunks',
      label: 'Streaming 50 chunks + finish metadata (per-chunk)',
      warmupSamples: tiny ? 1 : 15,
      samples: measuredSamples,
      batchIterations: tiny ? 2 : 20,
      unitDivisor: 50,
      buildOperation: () {
        final StreamingChunksFixture fixture = buildStreaming50ChunksFixture(
          chunkCount: 50,
        );
        final StreamingMarkdownController verifyCtrl =
            StreamingMarkdownController(engine: gfmEngine, options: gfmOptions);
        for (final String chunk in fixture.chunks) {
          verifyCtrl.append(chunk);
        }
        final MarkdownDocument verifiedDoc = verifyCtrl.finish();
        final String streamHtml = verifiedDoc.toHtml();
        consumeDocumentMetadata(verifiedDoc);
        verifyCtrl.dispose();
        final String fullHtml = gfmEngine.parse(fixture.fullSource).toHtml();
        if (streamHtml != fullHtml) {
          throw StateError(
            'Streaming finish() HTML diverged from full parse HTML.',
          );
        }

        final StreamingMarkdownController benchCtrl =
            StreamingMarkdownController(engine: gfmEngine, options: gfmOptions);
        final List<String> chunks = fixture.chunks;
        return () {
          benchCtrl.reset();
          int acc = 0;
          for (final String chunk in chunks) {
            acc ^= benchCtrl.append(chunk).blocks.length;
          }
          final MarkdownDocument finished = benchCtrl.finish();
          acc ^= consumeDocumentMetadata(finished);
          return acc;
        };
      },
    ),
    CoreWorkloadSpec(
      id: 'core_medium_stream_200_chunks_gfm',
      label:
          'Medium document with definitions streamed in 200 chunks + finish '
          'metadata [.gfm()] (per chunk)',
      warmupSamples: tiny ? 1 : 4,
      samples: measuredSamples,
      batchIterations: tiny ? 1 : 2,
      unitDivisor: mediumStreamChunkCount,
      buildOperation: () =>
          _mediumStreamOp(engine: gfmEngine, options: gfmOptions),
    ),
    _firstEditOnlySpec(
      engine: gfmEngine,
      incrementalParser: gfmIncremental,
      tiny: tiny,
      samples: measuredSamples,
    ),
    CoreWorkloadSpec(
      id: 'core_streamed_then_edited',
      label:
          'K56 streamed in 50 chunks + finish + first mid edit + metadata '
          '(5,000 lines)',
      warmupSamples: tiny ? 1 : 5,
      samples: measuredSamples,
      batchIterations: 1,
      buildOperation: () => _buildStreamedThenEditedOp(
        engine: defaultEngine,
        incrementalParser: defaultIncremental,
      ),
    ),
    CoreWorkloadSpec(
      id: 'core_plain_text_5000_lines',
      label: '5,000-line toPlainText()',
      warmupSamples: tiny ? 1 : 8,
      samples: measuredSamples,
      batchIterations: tiny ? 1 : 4,
      buildOperation: () {
        final String source = buildK56DocumentFixture().baseSource;
        final MarkdownDocument parsed = defaultEngine.parse(source);
        final String directText = defaultEngine.toPlainText(source);
        if (parsed.toPlainText() != directText) {
          throw StateError(
            'MarkdownDocument.toPlainText() diverged from MarkdownEngine.toPlainText().',
          );
        }
        return () => parsed.toPlainText().length;
      },
    ),
  ];
}

@pragma('vm:prefer-inline')
int _parseConsumeAndRenderHtml(
  MarkdownEngine engine,
  String source, {
  MarkdownOptions? options,
}) {
  final MarkdownDocument parsed = engine.parse(source, options: options);
  final int meta = consumeDocumentMetadata(parsed);
  return meta ^ (parsed.toHtml().length * 31);
}

int Function() _buildVerifiedIncrementalEditOp({
  required MarkdownEngine engine,
  required IncrementalMarkdownParser incrementalParser,
  required int targetSection,
}) {
  final LargeSectionEditFixture fixture = buildLargeSectionEditFixture(
    targetSection: targetSection,
  );
  final MarkdownDocument baseDoc = engine.parse(fixture.baseSource);
  // Pre-resolve lazy outline, heading slugs, and remoteImageAddresses on the
  // initial document just as an editor host does on file load, so incremental
  // edits exercise eager metadata upkeep instead of skipping unresolved fields.
  final int baseMeta = consumeDocumentMetadata(baseDoc);
  _verifyIncrementalParity(
    engine: engine,
    incrementalParser: incrementalParser,
    fixture: fixture,
    baseDoc: baseDoc,
  );
  final String editedSource = fixture.editedSource;
  final int start = fixture.editStartOffset;
  final int oldEnd = fixture.editOldEndOffset;
  final int newEnd = fixture.editNewEndOffset;
  return () {
    final IncrementalParseResult res = incrementalParser.parseIncremental(
      editedSource,
      previousDocument: baseDoc,
      editStartOffset: start,
      editOldEndOffset: oldEnd,
      editNewEndOffset: newEnd,
    );
    return baseMeta ^
        res.reusedBlockCount ^
        consumeDocumentMetadata(res.document);
  };
}

/// Where the link-definition typing workloads put their 500 definitions.
enum _LinkDefinitionPlacement {
  /// One trailing paragraph of definitions; typing in the top section.
  suffixParagraph,

  /// Each definition in its own trailing block; typing in the top section.
  suffixBlocks,

  /// Each definition in its own block before the document; typing in the
  /// bottom section.
  prefixBlocks,
}

/// Count of link definitions in the link-definition typing workloads.
const int _linkDefinitionCount = 500;

/// The link-definition typing fixture: the 5,000-line section fixture with
/// [_linkDefinitionCount] definitions placed by [placement], and the offset
/// where typing starts (the top section's editable paragraph for the suffix
/// placements, the bottom section's for the prefix one).
({String source, int cursor}) _linkDefinitionFixture(
  _LinkDefinitionPlacement placement,
) {
  final bool prefix = placement == _LinkDefinitionPlacement.prefixBlocks;
  final LargeSectionEditFixture fixture = buildLargeSectionEditFixture(
    targetSection: prefix ? 208 : 1,
  );
  final StringBuffer defs = StringBuffer();
  for (int i = 0; i < _linkDefinitionCount; i++) {
    defs.write('[r$i]: https://example.com/r/$i "Reference $i"\n');
    if (placement != _LinkDefinitionPlacement.suffixParagraph) {
      defs.write('\n');
    }
  }
  if (prefix) {
    final String head = '$defs\n';
    return (
      source: '$head${fixture.baseSource}',
      cursor: head.length + fixture.editStartOffset,
    );
  }
  return (
    source: '${fixture.baseSource}\n$defs',
    cursor: fixture.editStartOffset,
  );
}

/// Inputs a link-definition typing workload prepares outside the timed
/// region: a fresh parse of the fixture with its metadata read, and the
/// source after each keystroke of the next sample.
final class _TypingInputs {
  MarkdownDocument? previous;
  final List<String> sources = <String>[];
  int next = 0;
}

/// A workload that types one character per operation at the fixture's
/// cursor, each keystroke an incremental parse of the previous keystroke's
/// document. Each sample starts from a fresh parse prepared untimed.
CoreWorkloadSpec _linkDefinitionTypingSpec({
  required String id,
  required String label,
  required _LinkDefinitionPlacement placement,
  required MarkdownEngine engine,
  required IncrementalMarkdownParser incrementalParser,
  required bool tiny,
  required int samples,
}) {
  final int batch = tiny ? 3 : 25;
  final _TypingInputs inputs = _TypingInputs();
  late String source;
  late int cursor;
  List<String> keystrokes() => <String>[
    for (int i = 1; i <= batch; i++)
      '${source.substring(0, cursor)}${'x' * i}${source.substring(cursor)}',
  ];
  return CoreWorkloadSpec(
    id: id,
    label: label,
    warmupSamples: tiny ? 1 : 10,
    samples: samples,
    batchIterations: batch,
    prepareSample: () {
      final MarkdownDocument doc = engine.parse(source);
      consumeDocumentMetadata(doc);
      inputs
        ..previous = doc
        ..sources.clear()
        ..sources.addAll(keystrokes())
        ..next = 0;
    },
    buildOperation: () {
      final ({String source, int cursor}) fixture = _linkDefinitionFixture(
        placement,
      );
      source = fixture.source;
      cursor = fixture.cursor;
      MarkdownDocument doc = engine.parse(source);
      consumeDocumentMetadata(doc);
      final List<String> typed = keystrokes();
      for (int i = 0; i < typed.length; i++) {
        doc = incrementalParser
            .parseIncremental(
              typed[i],
              previousDocument: doc,
              editStartOffset: cursor + i,
              editOldEndOffset: cursor + i,
              editNewEndOffset: cursor + i + 1,
            )
            .document;
        consumeDocumentMetadata(doc);
      }
      if (doc.toHtml() != engine.parse(typed.last).toHtml()) {
        throw StateError(
          '$id: typed incremental HTML diverged from a full parse.',
        );
      }
      return () {
        final int i = inputs.next++;
        final IncrementalParseResult res = incrementalParser.parseIncremental(
          inputs.sources[i],
          previousDocument: inputs.previous!,
          editStartOffset: cursor + i,
          editOldEndOffset: cursor + i,
          editNewEndOffset: cursor + i + 1,
        );
        inputs.previous = res.document;
        return res.reusedBlockCount ^ consumeDocumentMetadata(res.document);
      };
    },
  );
}

/// Inputs `core_incremental_first_edit_only` prepares outside the timed region:
/// fresh parses of the section-104 fixture with their metadata read, one per
/// operation in the next sample.
final class _FirstEditInputs {
  LargeSectionEditFixture? fixture;
  final List<MarkdownDocument> prepared = <MarkdownDocument>[];
  int next = 0;
}

CoreWorkloadSpec _firstEditOnlySpec({
  required MarkdownEngine engine,
  required IncrementalMarkdownParser incrementalParser,
  required bool tiny,
  required int samples,
}) {
  final int batch = tiny ? 2 : 8;
  final _FirstEditInputs inputs = _FirstEditInputs();
  return CoreWorkloadSpec(
    id: 'core_incremental_first_edit_only',
    label:
        'First mid-document incremental edit on a freshly parsed doc '
        '+ metadata (5,000 lines, .gfm())',
    warmupSamples: tiny ? 1 : 10,
    samples: samples,
    batchIterations: batch,
    prepareSample: () {
      final LargeSectionEditFixture fixture = inputs.fixture!;
      inputs.prepared.clear();
      inputs.next = 0;
      for (int i = 0; i < batch; i++) {
        final MarkdownDocument doc = engine.parse(fixture.baseSource);
        consumeDocumentMetadata(doc);
        inputs.prepared.add(doc);
      }
    },
    buildOperation: () {
      final LargeSectionEditFixture fixture = buildLargeSectionEditFixture(
        targetSection: 104,
      );
      final MarkdownDocument verifyDoc = engine.parse(fixture.baseSource);
      consumeDocumentMetadata(verifyDoc);
      _verifyIncrementalParity(
        engine: engine,
        incrementalParser: incrementalParser,
        fixture: fixture,
        baseDoc: verifyDoc,
      );
      inputs.fixture = fixture;
      final String editedSource = fixture.editedSource;
      final int start = fixture.editStartOffset;
      final int oldEnd = fixture.editOldEndOffset;
      final int newEnd = fixture.editNewEndOffset;
      return () {
        final MarkdownDocument previous = inputs.prepared[inputs.next++];
        final IncrementalParseResult res = incrementalParser.parseIncremental(
          editedSource,
          previousDocument: previous,
          editStartOffset: start,
          editOldEndOffset: oldEnd,
          editNewEndOffset: newEnd,
        );
        return res.reusedBlockCount ^ consumeDocumentMetadata(res.document);
      };
    },
  );
}

/// Splits [source] into [count] contiguous chunks of near-equal length.
List<String> _splitIntoChunks(String source, int count) {
  final List<String> chunks = <String>[];
  for (int i = 0; i < count; i++) {
    final int start = source.length * i ~/ count;
    final int end = source.length * (i + 1) ~/ count;
    chunks.add(source.substring(start, end));
  }
  return chunks;
}

int Function() _buildStreamedThenEditedOp({
  required MarkdownEngine engine,
  required IncrementalMarkdownParser incrementalParser,
}) {
  final K56EditFixture fixture = buildK56DocumentFixture();
  final List<String> chunks = _splitIntoChunks(fixture.baseSource, 50);
  final StreamingMarkdownController controller = StreamingMarkdownController(
    engine: engine,
  );
  MarkdownDocument streamAndFinish() {
    controller.reset();
    for (final String chunk in chunks) {
      controller.append(chunk);
    }
    return controller.finish();
  }

  final MarkdownDocument streamed = streamAndFinish();
  if (streamed.toHtml() != engine.parse(fixture.baseSource).toHtml()) {
    throw StateError('Streamed K56 finish() HTML diverged from a full parse.');
  }
  final IncrementalParseResult verify = incrementalParser.parseIncremental(
    fixture.editedSource,
    previousDocument: streamed,
    editStartOffset: fixture.editStartOffset,
    editOldEndOffset: fixture.editOldEndOffset,
    editNewEndOffset: fixture.editNewEndOffset,
  );
  if (verify.document.toHtml() != engine.parse(fixture.editedSource).toHtml()) {
    throw StateError(
      'Incremental edit after a streamed K56 diverged from a full parse.',
    );
  }
  final String editedSource = fixture.editedSource;
  final int start = fixture.editStartOffset;
  final int oldEnd = fixture.editOldEndOffset;
  final int newEnd = fixture.editNewEndOffset;
  return () {
    final MarkdownDocument finished = streamAndFinish();
    final IncrementalParseResult res = incrementalParser.parseIncremental(
      editedSource,
      previousDocument: finished,
      editStartOffset: start,
      editOldEndOffset: oldEnd,
      editNewEndOffset: newEnd,
    );
    return res.reusedBlockCount ^ consumeDocumentMetadata(res.document);
  };
}

int Function() _buildChainedUnhinted30EditsOp({
  required MarkdownEngine engine,
  required IncrementalMarkdownParser incrementalParser,
}) {
  final KeystrokeSequenceFixture fixture = buildKeystroke30EditsFixture(
    editCount: 30,
  );
  final List<KeystrokeEditStep> steps = fixture.steps;
  final MarkdownDocument initialDoc = engine.parse(fixture.initialSource);
  final int initialMeta = consumeDocumentMetadata(initialDoc);

  MarkdownDocument verifyDoc = initialDoc;
  for (int i = 0; i < steps.length; i++) {
    final IncrementalParseResult stepRes = incrementalParser.parseIncremental(
      steps[i].source,
      previousDocument: verifyDoc,
    );
    if (stepRes.reusedBlockCount <= 0) {
      throw StateError(
        'Chained unhinted parseIncremental reused zero blocks at step $i.',
      );
    }
    verifyDoc = stepRes.document;
    consumeDocumentMetadata(verifyDoc);
  }
  final MarkdownDocument expectedFinal = engine.parse(steps.last.source);
  if (verifyDoc.toHtml() != expectedFinal.toHtml()) {
    throw StateError(
      'Chained unhinted parseIncremental HTML diverged from full parse HTML.',
    );
  }

  return () {
    MarkdownDocument current = initialDoc;
    int acc = initialMeta;
    for (int i = 0; i < steps.length; i++) {
      final IncrementalParseResult res = incrementalParser.parseIncremental(
        steps[i].source,
        previousDocument: current,
      );
      current = res.document;
      acc ^= res.reusedBlockCount ^ consumeDocumentMetadata(current);
    }
    return acc;
  };
}

int Function() _buildFootnoteIncrementalEditOp({
  required MarkdownEngine engine,
  required IncrementalMarkdownParser incrementalParser,
}) {
  final LargeSectionEditFixture fixture =
      buildMediumIncrementalFootnoteFixture();
  final MarkdownDocument baseDoc = engine.parse(fixture.baseSource);
  final int baseMeta = consumeDocumentMetadata(baseDoc);
  final MarkdownDocument expected = engine.parse(fixture.editedSource);
  final IncrementalParseResult verified = incrementalParser.parseIncremental(
    fixture.editedSource,
    previousDocument: baseDoc,
    editStartOffset: fixture.editStartOffset,
    editOldEndOffset: fixture.editOldEndOffset,
    editNewEndOffset: fixture.editNewEndOffset,
  );
  if (verified.document.toHtml() != expected.toHtml()) {
    throw StateError(
      'Footnote incremental edit HTML diverged from full parse HTML.',
    );
  }
  final String editedSource = fixture.editedSource;
  final int start = fixture.editStartOffset;
  final int oldEnd = fixture.editOldEndOffset;
  final int newEnd = fixture.editNewEndOffset;
  return () {
    final IncrementalParseResult res = incrementalParser.parseIncremental(
      editedSource,
      previousDocument: baseDoc,
      editStartOffset: start,
      editOldEndOffset: oldEnd,
      editNewEndOffset: newEnd,
    );
    return baseMeta ^ consumeDocumentMetadata(res.document);
  };
}

void _verifyIncrementalParity({
  required MarkdownEngine engine,
  required IncrementalMarkdownParser incrementalParser,
  required LargeSectionEditFixture fixture,
  required MarkdownDocument baseDoc,
}) {
  final MarkdownDocument expected = engine.parse(fixture.editedSource);
  final IncrementalParseResult actual = incrementalParser.parseIncremental(
    fixture.editedSource,
    previousDocument: baseDoc,
    editStartOffset: fixture.editStartOffset,
    editOldEndOffset: fixture.editOldEndOffset,
    editNewEndOffset: fixture.editNewEndOffset,
  );
  if (actual.reusedBlockCount <= 0) {
    throw StateError(
      'Incremental parse reused zero blocks on section edit fixture.',
    );
  }
  if (actual.document.toHtml() != expected.toHtml()) {
    throw StateError(
      'Incremental parse HTML diverged from full parse HTML on section edit fixture.',
    );
  }
}

/// Executes a single [spec] in an isolated stack frame, enforcing at least
/// [minHeavyWorkloadSamples] timed samples when [enforceHeavySampleFloor] is
/// `true` and any single sample exceeds [heavyWorkloadSampleThresholdUs].
WorkloadRoundSample runCoreWorkloadSpec(
  CoreWorkloadSpec spec, {
  bool enforceHeavySampleFloor = true,
}) {
  final (WorkloadRoundSample sample, int sink) = _runIsolatedCoreSpec(
    spec,
    enforceHeavySampleFloor: enforceHeavySampleFloor,
  );
  if (sink == -1) {
    stderr.writeln('unreachable sink guard: $sink');
  }
  return sample;
}

/// Executes [workloads] sequentially in isolated stack frames and returns the
/// process [WorkerRoundPayload].
WorkerRoundPayload executeCoreWorkloadsRound(
  List<CoreWorkloadSpec> workloads, {
  bool enforceHeavySampleFloor = true,
}) {
  final List<WorkloadRoundSample> samples = <WorkloadRoundSample>[];
  int sink = 0;
  for (final CoreWorkloadSpec spec in workloads) {
    final (WorkloadRoundSample sample, int specSink) = _runIsolatedCoreSpec(
      spec,
      enforceHeavySampleFloor: enforceHeavySampleFloor,
    );
    sink ^= specSink;
    samples.add(sample);
  }
  if (sink == -1) {
    stderr.writeln('unreachable sink guard: $sink');
  }
  return WorkerRoundPayload(
    suite: 'core',
    maxRssBytes: ProcessInfo.maxRss,
    samples: samples,
    timerFrequency: Stopwatch().frequency,
  );
}

@pragma('vm:never-inline')
(WorkloadRoundSample, int) _runIsolatedCoreSpec(
  CoreWorkloadSpec spec, {
  required bool enforceHeavySampleFloor,
}) {
  final int Function() op = spec.buildOperation();
  final void Function()? prepare = spec.prepareSample;
  int sink = 0;
  for (int w = 0; w < spec.warmupSamples; w++) {
    prepare?.call();
    for (int i = 0; i < spec.batchIterations; i++) {
      sink ^= op();
    }
  }

  final Stopwatch sw = Stopwatch();
  final List<double> perUnitUs = <double>[];
  final int denom = spec.batchIterations * spec.unitDivisor;
  final double usPerTick = 1e6 / Stopwatch().frequency;
  int targetSamples = spec.samples;
  for (int s = 0; s < targetSamples; s++) {
    prepare?.call();
    sw
      ..reset()
      ..start();
    for (int i = 0; i < spec.batchIterations; i++) {
      sink ^= op();
    }
    sw.stop();
    final double elapsedUs = sw.elapsedTicks * usPerTick;
    if (enforceHeavySampleFloor &&
        elapsedUs > heavyWorkloadSampleThresholdUs &&
        targetSamples < minHeavyWorkloadSamples) {
      targetSamples = minHeavyWorkloadSamples;
    }
    perUnitUs.add(elapsedUs / denom);
  }

  final List<double> inOrder = List<double>.unmodifiable(
    perUnitUs.map(_roundTiming),
  );
  perUnitUs.sort();
  final double medianUs = _medianOfSorted(perUnitUs);
  return (
    WorkloadRoundSample(
      id: spec.id,
      label: spec.label,
      medianUs: _roundTiming(medianUs),
      sampleCount: perUnitUs.length,
      peakRssBytes: ProcessInfo.maxRss,
      samplesUs: inOrder,
    ),
    sink,
  );
}

/// Runs one round of [workloads] in this process and returns its payload.
typedef CoreRoundExecutor = WorkerRoundPayload Function(
  List<CoreWorkloadSpec> workloads, {
  required bool enforceHeavySampleFloor,
});

/// CLI entrypoint for `bin/core_worker.dart`; returns process exit code (`0`
/// on success, `2` on invalid CLI arguments or unknown workload id).
///
/// `--repeat=N` runs the selected workloads [executeRound] (by default
/// [executeCoreWorkloadsRound]) N times on the same code path and writes the
/// last payload, so a profiler attached to the process samples the timed
/// binary itself.
int runCoreWorkloadsWorkerMain(
  List<String> args, {
  CoreRoundExecutor executeRound = executeCoreWorkloadsRound,
}) {
  final CoreWorkerCliOptions options;
  try {
    options = parseCoreWorkerArgs(args);
  } on FormatException catch (e) {
    stderr.writeln('ERROR: ${e.message}');
    return 2;
  }

  if (options.help) {
    stdout.writeln(coreWorkerUsage);
    return 0;
  }

  final List<CoreWorkloadSpec> allSpecs = buildCoreWorkloadSpecs(
    tiny: options.tiny,
  );
  final List<CoreWorkloadSpec> selected;
  try {
    selected = selectCoreWorkloads(allSpecs, workloadIds: options.workloadIds);
  } on ArgumentError catch (e) {
    stderr.writeln('ERROR: ${e.message}');
    return 2;
  }

  WorkerRoundPayload payload = executeRound(
    selected,
    enforceHeavySampleFloor: !options.tiny,
  );
  for (int r = 1; r < options.repeat; r++) {
    payload = executeRound(selected, enforceHeavySampleFloor: !options.tiny);
  }
  final String encoded = const JsonEncoder.withIndent('  ')
      .convert(payload.toJson());
  final String? outPath = options.outPath;
  if (outPath != null && outPath.isNotEmpty) {
    File(outPath).writeAsStringSync('$encoded\n');
  } else {
    stdout.writeln(encoded);
  }
  return 0;
}

double _medianOfSorted(List<double> sorted) {
  if (sorted.isEmpty) {
    return 0.0;
  }
  final int mid = sorted.length >> 1;
  if (sorted.length.isOdd) {
    return sorted[mid];
  }
  return (sorted[mid - 1] + sorted[mid]) * 0.5;
}

double _roundTiming(double us) {
  if (us < 10.0) {
    return (us * 10000.0).roundToDouble() / 10000.0;
  }
  return (us * 100.0).roundToDouble() / 100.0;
}

/// The chunks `core_medium_stream_200_chunks_gfm` streams the medium
/// document in.
const int mediumStreamChunkCount = 200;

/// [source] split into [count] chunks of equal length, the last taking the
/// remainder.
List<String> equalStreamChunks(String source, int count) => <String>[
  for (int i = 0; i < count; i++)
    source.substring(
      (i * source.length) ~/ count,
      ((i + 1) * source.length) ~/ count,
    ),
];

/// The operation of `core_medium_stream_200_chunks_gfm`: the medium document,
/// whose link and footnote definitions follow their uses, appended to a reset
/// controller in [mediumStreamChunkCount] equal chunks, then `finish()` and
/// its metadata. The build checks once that the finished document's HTML
/// equals a full parse's.
int Function() _mediumStreamOp({
  required MarkdownEngine engine,
  required MarkdownOptions options,
}) {
  final String source = buildMediumBenchmarkDocument();
  final List<String> chunks = equalStreamChunks(source, mediumStreamChunkCount);
  final StreamingMarkdownController controller = StreamingMarkdownController(
    engine: engine,
    options: options,
  );
  for (final String chunk in chunks) {
    controller.append(chunk);
  }
  final MarkdownDocument verified = controller.finish();
  consumeDocumentMetadata(verified);
  if (verified.toHtml() != engine.parse(source).toHtml()) {
    throw StateError(
      'The streamed medium document\'s finish() HTML diverged from a full '
      'parse.',
    );
  }
  return () {
    controller.reset();
    int acc = 0;
    for (final String chunk in chunks) {
      acc ^= controller.append(chunk).blocks.length;
    }
    return acc ^ consumeDocumentMetadata(controller.finish());
  };
}
