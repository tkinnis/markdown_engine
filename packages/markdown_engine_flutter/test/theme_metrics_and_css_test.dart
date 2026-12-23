import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart' show FontLoader;
import 'package:flutter_test/flutter_test.dart';
// ignore: implementation_imports
import 'package:markdown_engine/src/float_hosts.dart' show MarkdownFloatSide;
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/design_values.dart';
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show FastMarkdownText;
import 'package:markdown_engine_flutter/src/float_flow.dart' show FloatBox;
import 'package:markdown_engine_flutter/src/flow_padding.dart';
import 'package:markdown_engine_flutter/src/streaming_canvas.dart'
    show MarkdownStreamingCanvasLeaf, RenderMarkdownStreamingCanvas;
import 'package:markdown_engine_flutter/src/table_span_layout.dart'
    show MarkdownTable;

String _readGithubFixture(String fileName) {
  return File('../../corpus/github/inputs/$fileName').readAsStringSync();
}

final class _RecordedDrawRRect {
  const _RecordedDrawRRect({
    required this.rrect,
    required this.color,
    required this.style,
    required this.strokeWidth,
  });

  final RRect rrect;
  final Color color;
  final PaintingStyle style;
  final double strokeWidth;
}

final class _RecordedDrawPath {
  const _RecordedDrawPath({
    required this.bounds,
    required this.color,
    required this.strokeWidth,
  });

  final Rect bounds;
  final Color color;
  final double strokeWidth;
}

final class _RecordedDrawRect {
  const _RecordedDrawRect({
    required this.rect,
    required this.color,
    required this.style,
    required this.strokeWidth,
  });

  final Rect rect;
  final Color color;
  final PaintingStyle style;
  final double strokeWidth;
}

final class _RecordedDrawParagraph {
  const _RecordedDrawParagraph({required this.paragraph, required this.offset});

  final ui.Paragraph paragraph;
  final Offset offset;
}

final class _RecordingCanvas implements Canvas {
  final List<_RecordedDrawRRect> rrects = <_RecordedDrawRRect>[];
  final List<_RecordedDrawPath> paths = <_RecordedDrawPath>[];
  final List<_RecordedDrawRect> rects = <_RecordedDrawRect>[];
  final List<_RecordedDrawParagraph> paragraphs = <_RecordedDrawParagraph>[];

  @override
  void drawRRect(RRect rrect, Paint paint) {
    rrects.add(
      _RecordedDrawRRect(
        rrect: rrect,
        color: paint.color,
        style: paint.style,
        strokeWidth: paint.strokeWidth,
      ),
    );
  }

  @override
  void drawPath(Path path, Paint paint) {
    paths.add(
      _RecordedDrawPath(
        bounds: path.getBounds(),
        color: paint.color,
        strokeWidth: paint.strokeWidth,
      ),
    );
  }

  @override
  void drawRect(Rect rect, Paint paint) {
    rects.add(
      _RecordedDrawRect(
        rect: rect,
        color: paint.color,
        style: paint.style,
        strokeWidth: paint.strokeWidth,
      ),
    );
  }

  @override
  Rect getLocalClipBounds() => const Rect.fromLTWH(0.0, 0.0, 10000.0, 10000.0);

  @override
  void save() {}

  @override
  void restore() {}

  @override
  void translate(double dx, double dy) {}

  @override
  void clipRect(
    Rect rect, {
    ui.ClipOp clipOp = ui.ClipOp.intersect,
    bool doAntiAlias = true,
  }) {}

  @override
  void drawLine(Offset p1, Offset p2, Paint paint) {}

  @override
  void drawCircle(Offset c, double radius, Paint paint) {}

  @override
  void drawParagraph(ui.Paragraph paragraph, Offset offset) {
    paragraphs.add(
      _RecordedDrawParagraph(paragraph: paragraph, offset: offset),
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

final class _RecordingPaintingContext extends PaintingContext {
  _RecordingPaintingContext(this._canvas, Rect bounds)
    : super(ContainerLayer(), bounds);

  final Canvas _canvas;

  @override
  Canvas get canvas => _canvas;
}

_RecordingCanvas _recordRenderBoxPaint(RenderBox box) {
  final _RecordingCanvas canvas = _RecordingCanvas();
  final _RecordingPaintingContext ctx = _RecordingPaintingContext(
    canvas,
    Offset.zero & box.size,
  );
  box.paint(ctx, Offset.zero);
  return canvas;
}

List<TextSpan> _collectLeafTextSpans(InlineSpan? span) {
  final List<TextSpan> leaves = <TextSpan>[];
  void walk(InlineSpan? node, TextStyle? inherited) {
    if (node is! TextSpan) {
      return;
    }
    final TextStyle? merged = inherited == null
        ? node.style
        : (node.style == null ? inherited : inherited.merge(node.style));
    if (node.text != null && node.text!.isNotEmpty) {
      leaves.add(TextSpan(text: node.text, style: merged));
    }
    final List<InlineSpan>? children = node.children;
    if (children != null) {
      for (final InlineSpan child in children) {
        walk(child, merged);
      }
    }
  }

  walk(span, null);
  return leaves;
}

bool _robotoFontLoaded = false;

Directory? _locateFlutterMaterialFontsDir() {
  final String? envRoot = Platform.environment['FLUTTER_ROOT'];
  if (envRoot != null && envRoot.isNotEmpty) {
    final Directory candidate = Directory(
      '$envRoot/bin/cache/artifacts/material_fonts',
    );
    if (candidate.existsSync()) {
      return candidate;
    }
  }

  Directory current = File(Platform.resolvedExecutable).parent;
  for (int i = 0; i < 10; i++) {
    final Directory candidate = Directory(
      '${current.path}/bin/cache/artifacts/material_fonts',
    );
    if (candidate.existsSync()) {
      return candidate;
    }
    final Directory directCandidate = Directory(
      '${current.path}/cache/artifacts/material_fonts',
    );
    if (directCandidate.existsSync()) {
      return directCandidate;
    }
    final Directory parent = current.parent;
    if (parent.path == current.path) {
      break;
    }
    current = parent;
  }
  return null;
}

Future<void> _ensureRobotoFontLoaded(WidgetTester tester) async {
  if (_robotoFontLoaded) {
    return;
  }
  await tester.runAsync(() async {
    final Directory? materialFontsDir = _locateFlutterMaterialFontsDir();
    if (materialFontsDir == null) {
      return;
    }
    final File regularFile = File(
      '${materialFontsDir.path}/Roboto-Regular.ttf',
    );
    if (!regularFile.existsSync()) {
      return;
    }
    final Uint8List bytes = await regularFile.readAsBytes();
    final FontLoader loader = FontLoader('Roboto')
      ..addFont(Future<ByteData>.value(ByteData.sublistView(bytes)));
    await loader.load();
  });
  _robotoFontLoaded = true;
}

Finder _findRichTexts() => find.byWidgetPredicate((Widget w) => w is RichText);

TextSpan _findSpanContaining(WidgetTester tester, String needle) {
  for (final FastMarkdownText w in tester.widgetList<FastMarkdownText>(
    find.byType(FastMarkdownText),
  )) {
    for (final TextSpan leaf in _collectLeafTextSpans(w.textSpan)) {
      if ((leaf.text ?? '').contains(needle)) {
        return leaf;
      }
    }
  }
  for (final RichText w in tester.widgetList<RichText>(_findRichTexts())) {
    for (final TextSpan leaf in _collectLeafTextSpans(w.text)) {
      if ((leaf.text ?? '').contains(needle)) {
        return leaf;
      }
    }
  }
  fail('No TextSpan containing "$needle" found.');
}

final class _FieldContract<T> {
  const _FieldContract({
    required this.name,
    required this.defaultValue,
    required this.altValue,
    required this.expectedMid,
    required this.read,
    required this.copyWithAlt,
  });

  final String name;
  final Object? defaultValue;
  final Object? altValue;
  final Object? expectedMid;
  final Object? Function(T value) read;
  final T Function(T base) copyWithAlt;
}

_FieldContract<T> _doubleField<T>(
  String name,
  double defaultValue,
  double altValue,
  double Function(T value) read,
  T Function(T base, double value) copyOne,
) {
  return _FieldContract<T>(
    name: name,
    defaultValue: defaultValue,
    altValue: altValue,
    expectedMid: (defaultValue + altValue) * 0.5,
    read: read,
    copyWithAlt: (T base) => copyOne(base, altValue),
  );
}

void _verifyFieldContracts<T>({
  required String className,
  required T defaults,
  required T Function(T a, T b, double t) lerp,
  required List<_FieldContract<T>> fields,
}) {
  expect(identical(lerp(defaults, defaults, 0.5), defaults), isTrue);

  for (final _FieldContract<T> field in fields) {
    expect(
      field.read(defaults),
      equals(field.defaultValue),
      reason: '$className.${field.name} default must match 0.2.1 literal',
    );
  }

  for (final _FieldContract<T> field in fields) {
    final T mutated = field.copyWithAlt(defaults);
    expect(
      field.read(mutated),
      equals(field.altValue),
      reason: '$className.${field.name} copyWith did not apply altValue',
    );
    expect(
      mutated,
      isNot(equals(defaults)),
      reason: '$className.${field.name} missing from operator ==',
    );
    expect(
      mutated.hashCode,
      isNot(equals(defaults.hashCode)),
      reason: '$className.${field.name} missing from hashCode',
    );

    final T atZero = lerp(defaults, mutated, 0.0);
    final T atOne = lerp(defaults, mutated, 1.0);
    final T atHalf = lerp(defaults, mutated, 0.5);
    expect(
      atZero,
      equals(defaults),
      reason: '$className.${field.name} lerp(0.0) must equal defaults',
    );
    expect(
      atOne,
      equals(mutated),
      reason: '$className.${field.name} lerp(1.0) must equal mutated',
    );
    final Object? midVal = field.read(atHalf);
    if (field.expectedMid is double) {
      expect(
        midVal,
        closeTo(field.expectedMid! as double, 1e-6),
        reason: '$className.${field.name} lerp(0.5) mismatch',
      );
    } else {
      expect(
        midVal,
        equals(field.expectedMid),
        reason: '$className.${field.name} lerp(0.5) mismatch',
      );
    }

    for (final _FieldContract<T> other in fields) {
      if (identical(other, field)) {
        continue;
      }
      expect(
        other.read(mutated),
        equals(other.defaultValue),
        reason: '$className.${field.name} copyWith moved ${other.name}',
      );
      expect(
        other.read(atHalf),
        equals(other.defaultValue),
        reason: '$className.${field.name} lerp(0.5) moved ${other.name}',
      );
    }
  }
}

void main() {
  group('Theme metrics, typography, color tokens, and CSS export', () {
    test(
      'a float\'s margin box adds the theme\'s floatGap on its text side',
      () {
        final RenderBox box = RenderConstrainedBox(
          additionalConstraints: const BoxConstraints.tightFor(
            width: 100,
            height: 50,
          ),
        );
        const Rect image = Rect.fromLTWH(10, 0, 100, 50);
        FloatBox floatFor(MarkdownThemeData theme, MarkdownFloatSide side) =>
            FloatBox(
              side: side,
              imageRect: image,
              gap: theme.blockMetrics.floatGap,
              box: box,
            );
        final MarkdownThemeData defaults = MarkdownThemeData.light();
        expect(defaults.blockMetrics.floatGap, 20.0);
        expect(
          floatFor(defaults, MarkdownFloatSide.left).marginRect,
          const Rect.fromLTWH(10, 0, 120, 50),
        );
        expect(
          floatFor(defaults, MarkdownFloatSide.right).marginRect,
          const Rect.fromLTWH(-10, 0, 120, 50),
        );
        final MarkdownThemeData none = defaults.copyWith(
          blockMetrics: const MarkdownBlockMetrics(floatGap: 0),
        );
        final FloatBox flush = floatFor(none, MarkdownFloatSide.left);
        expect(flush.marginRect, image);
        expect(flush.imageRect, image);
        final MarkdownThemeData wide = defaults.copyWith(
          blockMetrics: const MarkdownBlockMetrics(floatGap: 32),
        );
        expect(
          floatFor(wide, MarkdownFloatSide.right).marginRect,
          const Rect.fromLTWH(-22, 0, 132, 50),
        );
        // Mutation that fails this test: a margin box 20 wider than the image
        // whatever the theme's floatGap.
      },
    );

    test('metrics classes and MarkdownThemeData copyWith, lerp, equality, and hashCode', () {
      // Mutation that must fail this test: changing any 0.2.1 default literal
      // (such as blockquoteBorderWidth: 4.0 -> 5.0), omitting any field from
      // copyWith, lerp, ==, or hashCode, leaking changes into another field, or
      // dropping identical / t==0 / t==1 guards in lerp.
      final List<_FieldContract<MarkdownBlockMetrics>> blockFields =
          <_FieldContract<MarkdownBlockMetrics>>[
            _doubleField(
              'nestedBlockSpacingFactor',
              0.75,
              1.25,
              (MarkdownBlockMetrics m) => m.nestedBlockSpacingFactor,
              (MarkdownBlockMetrics m, double v) =>
                  m.copyWith(nestedBlockSpacingFactor: v),
            ),
            _doubleField(
              'majorHeadingTopPadding',
              8.0,
              16.0,
              (MarkdownBlockMetrics m) => m.majorHeadingTopPadding,
              (MarkdownBlockMetrics m, double v) =>
                  m.copyWith(majorHeadingTopPadding: v),
            ),
            _doubleField(
              'minorHeadingTopPadding',
              4.0,
              8.0,
              (MarkdownBlockMetrics m) => m.minorHeadingTopPadding,
              (MarkdownBlockMetrics m, double v) =>
                  m.copyWith(minorHeadingTopPadding: v),
            ),
            _doubleField(
              'headingDividerSpacing',
              6.0,
              10.0,
              (MarkdownBlockMetrics m) => m.headingDividerSpacing,
              (MarkdownBlockMetrics m, double v) =>
                  m.copyWith(headingDividerSpacing: v),
            ),
            _doubleField(
              'headingDividerThickness',
              1.0,
              2.0,
              (MarkdownBlockMetrics m) => m.headingDividerThickness,
              (MarkdownBlockMetrics m, double v) =>
                  m.copyWith(headingDividerThickness: v),
            ),
            _doubleField(
              'thematicBreakVerticalPadding',
              8.0,
              12.0,
              (MarkdownBlockMetrics m) => m.thematicBreakVerticalPadding,
              (MarkdownBlockMetrics m, double v) =>
                  m.copyWith(thematicBreakVerticalPadding: v),
            ),
            _doubleField(
              'thematicBreakThickness',
              1.0,
              3.0,
              (MarkdownBlockMetrics m) => m.thematicBreakThickness,
              (MarkdownBlockMetrics m, double v) =>
                  m.copyWith(thematicBreakThickness: v),
            ),
            _doubleField(
              'blockquoteBorderWidth',
              4.0,
              6.0,
              (MarkdownBlockMetrics m) => m.blockquoteBorderWidth,
              (MarkdownBlockMetrics m, double v) =>
                  m.copyWith(blockquoteBorderWidth: v),
            ),
            _doubleField(
              'blockquotePaddingStart',
              14.0,
              20.0,
              (MarkdownBlockMetrics m) => m.blockquotePaddingStart,
              (MarkdownBlockMetrics m, double v) =>
                  m.copyWith(blockquotePaddingStart: v),
            ),
            _doubleField(
              'blockquotePaddingEnd',
              12.0,
              16.0,
              (MarkdownBlockMetrics m) => m.blockquotePaddingEnd,
              (MarkdownBlockMetrics m, double v) =>
                  m.copyWith(blockquotePaddingEnd: v),
            ),
            _doubleField(
              'blockquotePaddingVertical',
              10.0,
              14.0,
              (MarkdownBlockMetrics m) => m.blockquotePaddingVertical,
              (MarkdownBlockMetrics m, double v) =>
                  m.copyWith(blockquotePaddingVertical: v),
            ),
            _doubleField(
              'blockquoteFallbackAlpha',
              0.45,
              0.65,
              (MarkdownBlockMetrics m) => m.blockquoteFallbackAlpha,
              (MarkdownBlockMetrics m, double v) =>
                  m.copyWith(blockquoteFallbackAlpha: v),
            ),
            _doubleField(
              'alertBorderWidth',
              4.0,
              6.0,
              (MarkdownBlockMetrics m) => m.alertBorderWidth,
              (MarkdownBlockMetrics m, double v) =>
                  m.copyWith(alertBorderWidth: v),
            ),
            _doubleField(
              'alertBorderRadius',
              8.0,
              12.0,
              (MarkdownBlockMetrics m) => m.alertBorderRadius,
              (MarkdownBlockMetrics m, double v) =>
                  m.copyWith(alertBorderRadius: v),
            ),
            _doubleField(
              'alertPaddingStart',
              14.0,
              18.0,
              (MarkdownBlockMetrics m) => m.alertPaddingStart,
              (MarkdownBlockMetrics m, double v) =>
                  m.copyWith(alertPaddingStart: v),
            ),
            _doubleField(
              'alertPaddingEnd',
              14.0,
              18.0,
              (MarkdownBlockMetrics m) => m.alertPaddingEnd,
              (MarkdownBlockMetrics m, double v) =>
                  m.copyWith(alertPaddingEnd: v),
            ),
            _doubleField(
              'alertPaddingTop',
              10.0,
              14.0,
              (MarkdownBlockMetrics m) => m.alertPaddingTop,
              (MarkdownBlockMetrics m, double v) =>
                  m.copyWith(alertPaddingTop: v),
            ),
            _doubleField(
              'alertPaddingBottom',
              12.0,
              16.0,
              (MarkdownBlockMetrics m) => m.alertPaddingBottom,
              (MarkdownBlockMetrics m, double v) =>
                  m.copyWith(alertPaddingBottom: v),
            ),
            _doubleField(
              'alertIconBadgeSize',
              20.0,
              24.0,
              (MarkdownBlockMetrics m) => m.alertIconBadgeSize,
              (MarkdownBlockMetrics m, double v) =>
                  m.copyWith(alertIconBadgeSize: v),
            ),
            _doubleField(
              'alertIconBadgeFillAlpha',
              0.18,
              0.28,
              (MarkdownBlockMetrics m) => m.alertIconBadgeFillAlpha,
              (MarkdownBlockMetrics m, double v) =>
                  m.copyWith(alertIconBadgeFillAlpha: v),
            ),
            _doubleField(
              'alertIconFontSize',
              12.0,
              14.0,
              (MarkdownBlockMetrics m) => m.alertIconFontSize,
              (MarkdownBlockMetrics m, double v) =>
                  m.copyWith(alertIconFontSize: v),
            ),
            _doubleField(
              'alertHeaderGap',
              8.0,
              12.0,
              (MarkdownBlockMetrics m) => m.alertHeaderGap,
              (MarkdownBlockMetrics m, double v) =>
                  m.copyWith(alertHeaderGap: v),
            ),
            _doubleField(
              'alertTitleFontScale',
              0.94,
              1.0,
              (MarkdownBlockMetrics m) => m.alertTitleFontScale,
              (MarkdownBlockMetrics m, double v) =>
                  m.copyWith(alertTitleFontScale: v),
            ),
            _doubleField(
              'alertBodySpacing',
              8.0,
              12.0,
              (MarkdownBlockMetrics m) => m.alertBodySpacing,
              (MarkdownBlockMetrics m, double v) =>
                  m.copyWith(alertBodySpacing: v),
            ),
            _doubleField(
              'definitionGroupSpacing',
              10.0,
              14.0,
              (MarkdownBlockMetrics m) => m.definitionGroupSpacing,
              (MarkdownBlockMetrics m, double v) =>
                  m.copyWith(definitionGroupSpacing: v),
            ),
            _doubleField(
              'definitionIndent',
              16.0,
              24.0,
              (MarkdownBlockMetrics m) => m.definitionIndent,
              (MarkdownBlockMetrics m, double v) =>
                  m.copyWith(definitionIndent: v),
            ),
            _doubleField(
              'definitionTopSpacing',
              4.0,
              8.0,
              (MarkdownBlockMetrics m) => m.definitionTopSpacing,
              (MarkdownBlockMetrics m, double v) =>
                  m.copyWith(definitionTopSpacing: v),
            ),
            _doubleField(
              'definitionBarWidth',
              2.0,
              4.0,
              (MarkdownBlockMetrics m) => m.definitionBarWidth,
              (MarkdownBlockMetrics m, double v) =>
                  m.copyWith(definitionBarWidth: v),
            ),
            _doubleField(
              'definitionContentPaddingStart',
              10.0,
              14.0,
              (MarkdownBlockMetrics m) => m.definitionContentPaddingStart,
              (MarkdownBlockMetrics m, double v) =>
                  m.copyWith(definitionContentPaddingStart: v),
            ),
            _doubleField(
              'footnoteRuleTopPadding',
              8.0,
              12.0,
              (MarkdownBlockMetrics m) => m.footnoteRuleTopPadding,
              (MarkdownBlockMetrics m, double v) =>
                  m.copyWith(footnoteRuleTopPadding: v),
            ),
            _doubleField(
              'footnoteRuleBottomPadding',
              10.0,
              14.0,
              (MarkdownBlockMetrics m) => m.footnoteRuleBottomPadding,
              (MarkdownBlockMetrics m, double v) =>
                  m.copyWith(footnoteRuleBottomPadding: v),
            ),
            _doubleField(
              'footnoteRuleThickness',
              1.0,
              2.0,
              (MarkdownBlockMetrics m) => m.footnoteRuleThickness,
              (MarkdownBlockMetrics m, double v) =>
                  m.copyWith(footnoteRuleThickness: v),
            ),
            _doubleField(
              'footnoteItemSpacing',
              8.0,
              12.0,
              (MarkdownBlockMetrics m) => m.footnoteItemSpacing,
              (MarkdownBlockMetrics m, double v) =>
                  m.copyWith(footnoteItemSpacing: v),
            ),
            _doubleField(
              'footnoteFontScale',
              0.9,
              0.8,
              (MarkdownBlockMetrics m) => m.footnoteFontScale,
              (MarkdownBlockMetrics m, double v) =>
                  m.copyWith(footnoteFontScale: v),
            ),
            _doubleField(
              'footnoteGutterWidth',
              24.0,
              32.0,
              (MarkdownBlockMetrics m) => m.footnoteGutterWidth,
              (MarkdownBlockMetrics m, double v) =>
                  m.copyWith(footnoteGutterWidth: v),
            ),
            _doubleField(
              'footnoteGutterGap',
              8.0,
              12.0,
              (MarkdownBlockMetrics m) => m.footnoteGutterGap,
              (MarkdownBlockMetrics m, double v) =>
                  m.copyWith(footnoteGutterGap: v),
            ),
            _doubleField(
              'footnoteTrailingWrapTopGap',
              2.0,
              6.0,
              (MarkdownBlockMetrics m) => m.footnoteTrailingWrapTopGap,
              (MarkdownBlockMetrics m, double v) =>
                  m.copyWith(footnoteTrailingWrapTopGap: v),
            ),
            _doubleField(
              'floatGap',
              20.0,
              24.0,
              (MarkdownBlockMetrics m) => m.floatGap,
              (MarkdownBlockMetrics m, double v) => m.copyWith(floatGap: v),
            ),
          ];
      expect(blockFields, hasLength(38));
      _verifyFieldContracts<MarkdownBlockMetrics>(
        className: 'MarkdownBlockMetrics',
        defaults: const MarkdownBlockMetrics(),
        lerp: MarkdownBlockMetrics.lerp,
        fields: blockFields,
      );

      final List<_FieldContract<MarkdownListMetrics>> listFields =
          <_FieldContract<MarkdownListMetrics>>[
            _doubleField(
              'tightItemSpacing',
              4.0,
              8.0,
              (MarkdownListMetrics m) => m.tightItemSpacing,
              (MarkdownListMetrics m, double v) =>
                  m.copyWith(tightItemSpacing: v),
            ),
            _doubleField(
              'looseItemSpacing',
              8.0,
              12.0,
              (MarkdownListMetrics m) => m.looseItemSpacing,
              (MarkdownListMetrics m, double v) =>
                  m.copyWith(looseItemSpacing: v),
            ),
            _doubleField(
              'tightChildSpacing',
              4.0,
              8.0,
              (MarkdownListMetrics m) => m.tightChildSpacing,
              (MarkdownListMetrics m, double v) =>
                  m.copyWith(tightChildSpacing: v),
            ),
            _doubleField(
              'looseChildSpacingFactor',
              0.65,
              0.85,
              (MarkdownListMetrics m) => m.looseChildSpacingFactor,
              (MarkdownListMetrics m, double v) =>
                  m.copyWith(looseChildSpacingFactor: v),
            ),
            _doubleField(
              'markerGap',
              8.0,
              12.0,
              (MarkdownListMetrics m) => m.markerGap,
              (MarkdownListMetrics m, double v) => m.copyWith(markerGap: v),
            ),
            _doubleField(
              'unorderedMarkerWidth',
              18.0,
              22.0,
              (MarkdownListMetrics m) => m.unorderedMarkerWidth,
              (MarkdownListMetrics m, double v) =>
                  m.copyWith(unorderedMarkerWidth: v),
            ),
            _doubleField(
              'orderedMarkerMinWidth',
              26.0,
              34.0,
              (MarkdownListMetrics m) => m.orderedMarkerMinWidth,
              (MarkdownListMetrics m, double v) =>
                  m.copyWith(orderedMarkerMinWidth: v),
            ),
            _doubleField(
              'orderedMarkerCharWidthFactor',
              0.65,
              0.75,
              (MarkdownListMetrics m) => m.orderedMarkerCharWidthFactor,
              (MarkdownListMetrics m, double v) =>
                  m.copyWith(orderedMarkerCharWidthFactor: v),
            ),
            _doubleField(
              'checkboxSize',
              16.0,
              20.0,
              (MarkdownListMetrics m) => m.checkboxSize,
              (MarkdownListMetrics m, double v) => m.copyWith(checkboxSize: v),
            ),
            _doubleField(
              'checkboxBorderRadius',
              3.5,
              5.5,
              (MarkdownListMetrics m) => m.checkboxBorderRadius,
              (MarkdownListMetrics m, double v) =>
                  m.copyWith(checkboxBorderRadius: v),
            ),
            _doubleField(
              'checkboxBorderWidth',
              1.5,
              2.5,
              (MarkdownListMetrics m) => m.checkboxBorderWidth,
              (MarkdownListMetrics m, double v) =>
                  m.copyWith(checkboxBorderWidth: v),
            ),
            _doubleField(
              'checkboxGlyphFontSize',
              11.0,
              15.0,
              (MarkdownListMetrics m) => m.checkboxGlyphFontSize,
              (MarkdownListMetrics m, double v) =>
                  m.copyWith(checkboxGlyphFontSize: v),
            ),
            _doubleField(
              'checkboxStrokeWidth',
              1.8,
              2.2,
              (MarkdownListMetrics m) => m.checkboxStrokeWidth,
              (MarkdownListMetrics m, double v) =>
                  m.copyWith(checkboxStrokeWidth: v),
            ),
            _FieldContract<MarkdownListMetrics>(
              name: 'scaleWithFontSize',
              defaultValue: false,
              altValue: true,
              expectedMid: true,
              read: (MarkdownListMetrics m) => m.scaleWithFontSize,
              copyWithAlt: (MarkdownListMetrics m) =>
                  m.copyWith(scaleWithFontSize: true),
            ),
          ];
      expect(listFields, hasLength(14));
      _verifyFieldContracts<MarkdownListMetrics>(
        className: 'MarkdownListMetrics',
        defaults: const MarkdownListMetrics(),
        lerp: MarkdownListMetrics.lerp,
        fields: listFields,
      );
      const MarkdownListMetrics lmA = MarkdownListMetrics();
      final MarkdownListMetrics lmScaled = lmA.copyWith(
        checkboxSize: 20.0,
        scaleWithFontSize: true,
      );
      expect(lmA.scaleFactorFor(24.0), 1.0);
      expect(lmScaled.scaleFactorFor(24.0), 1.5);
      expect(lmScaled.effectiveCheckboxSize(24.0), 30.0);

      final List<_FieldContract<MarkdownTableMetrics>> tableFields =
          <_FieldContract<MarkdownTableMetrics>>[
            _doubleField(
              'cellPaddingHorizontal',
              12.0,
              16.0,
              (MarkdownTableMetrics m) => m.cellPaddingHorizontal,
              (MarkdownTableMetrics m, double v) =>
                  m.copyWith(cellPaddingHorizontal: v),
            ),
            _doubleField(
              'cellPaddingVertical',
              8.0,
              12.0,
              (MarkdownTableMetrics m) => m.cellPaddingVertical,
              (MarkdownTableMetrics m, double v) =>
                  m.copyWith(cellPaddingVertical: v),
            ),
            _doubleField(
              'minColumnWidth',
              24.0,
              64.0,
              (MarkdownTableMetrics m) => m.minColumnWidth,
              (MarkdownTableMetrics m, double v) =>
                  m.copyWith(minColumnWidth: v),
            ),
            _doubleField(
              'borderWidth',
              1.0,
              2.0,
              (MarkdownTableMetrics m) => m.borderWidth,
              (MarkdownTableMetrics m, double v) => m.copyWith(borderWidth: v),
            ),
            _doubleField(
              'borderRadius',
              6.0,
              10.0,
              (MarkdownTableMetrics m) => m.borderRadius,
              (MarkdownTableMetrics m, double v) => m.copyWith(borderRadius: v),
            ),
            _doubleField(
              'stripeFallbackAlpha',
              0.35,
              0.55,
              (MarkdownTableMetrics m) => m.stripeFallbackAlpha,
              (MarkdownTableMetrics m, double v) =>
                  m.copyWith(stripeFallbackAlpha: v),
            ),
            _doubleField(
              'captionBottomSpacing',
              6.0,
              10.0,
              (MarkdownTableMetrics m) => m.captionBottomSpacing,
              (MarkdownTableMetrics m, double v) =>
                  m.copyWith(captionBottomSpacing: v),
            ),
            _doubleField(
              'captionFontScale',
              0.9,
              1.0,
              (MarkdownTableMetrics m) => m.captionFontScale,
              (MarkdownTableMetrics m, double v) =>
                  m.copyWith(captionFontScale: v),
            ),
          ];
      expect(tableFields, hasLength(8));
      _verifyFieldContracts<MarkdownTableMetrics>(
        className: 'MarkdownTableMetrics',
        defaults: const MarkdownTableMetrics(),
        lerp: MarkdownTableMetrics.lerp,
        fields: tableFields,
      );

      const Duration altCopyDuration = Duration(milliseconds: 2500);
      final List<_FieldContract<MarkdownChromeMetrics>> chromeFields =
          <_FieldContract<MarkdownChromeMetrics>>[
            _doubleField(
              'cardBorderRadius',
              8.0,
              12.0,
              (MarkdownChromeMetrics m) => m.cardBorderRadius,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(cardBorderRadius: v),
            ),
            _doubleField(
              'cardBorderWidth',
              1.0,
              2.0,
              (MarkdownChromeMetrics m) => m.cardBorderWidth,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(cardBorderWidth: v),
            ),
            _doubleField(
              'focusBorderWidth',
              1.5,
              2.5,
              (MarkdownChromeMetrics m) => m.focusBorderWidth,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(focusBorderWidth: v),
            ),
            _doubleField(
              'focusBorderRadius',
              4.0,
              8.0,
              (MarkdownChromeMetrics m) => m.focusBorderRadius,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(focusBorderRadius: v),
            ),
            _doubleField(
              'codeHeaderPaddingHorizontal',
              12.0,
              16.0,
              (MarkdownChromeMetrics m) => m.codeHeaderPaddingHorizontal,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(codeHeaderPaddingHorizontal: v),
            ),
            _doubleField(
              'codeHeaderPaddingVertical',
              6.0,
              10.0,
              (MarkdownChromeMetrics m) => m.codeHeaderPaddingVertical,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(codeHeaderPaddingVertical: v),
            ),
            _doubleField(
              'codeBodyPadding',
              12.0,
              20.0,
              (MarkdownChromeMetrics m) => m.codeBodyPadding,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(codeBodyPadding: v),
            ),
            _doubleField(
              'codeBadgeFontScale',
              0.8,
              0.9,
              (MarkdownChromeMetrics m) => m.codeBadgeFontScale,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(codeBadgeFontScale: v),
            ),
            _doubleField(
              'codeBadgeFillAlpha',
              0.45,
              0.65,
              (MarkdownChromeMetrics m) => m.codeBadgeFillAlpha,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(codeBadgeFillAlpha: v),
            ),
            _doubleField(
              'codeBadgeBorderRadius',
              4.0,
              8.0,
              (MarkdownChromeMetrics m) => m.codeBadgeBorderRadius,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(codeBadgeBorderRadius: v),
            ),
            _doubleField(
              'codeBadgePaddingHorizontal',
              6.0,
              10.0,
              (MarkdownChromeMetrics m) => m.codeBadgePaddingHorizontal,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(codeBadgePaddingHorizontal: v),
            ),
            _doubleField(
              'codeBadgePaddingVertical',
              2.0,
              4.0,
              (MarkdownChromeMetrics m) => m.codeBadgePaddingVertical,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(codeBadgePaddingVertical: v),
            ),
            _doubleField(
              'codeCopyFontScale',
              0.78,
              0.88,
              (MarkdownChromeMetrics m) => m.codeCopyFontScale,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(codeCopyFontScale: v),
            ),
            _FieldContract<MarkdownChromeMetrics>(
              name: 'codeCopyFeedbackDuration',
              defaultValue: const Duration(milliseconds: 1500),
              altValue: altCopyDuration,
              expectedMid: const Duration(milliseconds: 2000),
              read: (MarkdownChromeMetrics m) => m.codeCopyFeedbackDuration,
              copyWithAlt: (MarkdownChromeMetrics m) =>
                  m.copyWith(codeCopyFeedbackDuration: altCopyDuration),
            ),
            _doubleField(
              'frontmatterPadding',
              12.0,
              18.0,
              (MarkdownChromeMetrics m) => m.frontmatterPadding,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(frontmatterPadding: v),
            ),
            _doubleField(
              'frontmatterBackgroundAlpha',
              0.65,
              0.85,
              (MarkdownChromeMetrics m) => m.frontmatterBackgroundAlpha,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(frontmatterBackgroundAlpha: v),
            ),
            _doubleField(
              'frontmatterBadgePaddingHorizontal',
              6.0,
              10.0,
              (MarkdownChromeMetrics m) => m.frontmatterBadgePaddingHorizontal,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(frontmatterBadgePaddingHorizontal: v),
            ),
            _doubleField(
              'frontmatterBadgePaddingVertical',
              2.0,
              4.0,
              (MarkdownChromeMetrics m) => m.frontmatterBadgePaddingVertical,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(frontmatterBadgePaddingVertical: v),
            ),
            _doubleField(
              'frontmatterBadgeFillAlpha',
              0.14,
              0.24,
              (MarkdownChromeMetrics m) => m.frontmatterBadgeFillAlpha,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(frontmatterBadgeFillAlpha: v),
            ),
            _doubleField(
              'frontmatterBadgeBorderRadius',
              4.0,
              8.0,
              (MarkdownChromeMetrics m) => m.frontmatterBadgeBorderRadius,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(frontmatterBadgeBorderRadius: v),
            ),
            _doubleField(
              'frontmatterBadgeFontScale',
              0.72,
              0.82,
              (MarkdownChromeMetrics m) => m.frontmatterBadgeFontScale,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(frontmatterBadgeFontScale: v),
            ),
            _doubleField(
              'frontmatterBadgeLetterSpacing',
              0.5,
              1.1,
              (MarkdownChromeMetrics m) => m.frontmatterBadgeLetterSpacing,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(frontmatterBadgeLetterSpacing: v),
            ),
            _doubleField(
              'frontmatterHeaderGap',
              8.0,
              12.0,
              (MarkdownChromeMetrics m) => m.frontmatterHeaderGap,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(frontmatterHeaderGap: v),
            ),
            _doubleField(
              'frontmatterTitleFontScale',
              0.8,
              0.9,
              (MarkdownChromeMetrics m) => m.frontmatterTitleFontScale,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(frontmatterTitleFontScale: v),
            ),
            _doubleField(
              'frontmatterBodyTopSpacing',
              8.0,
              12.0,
              (MarkdownChromeMetrics m) => m.frontmatterBodyTopSpacing,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(frontmatterBodyTopSpacing: v),
            ),
            _doubleField(
              'frontmatterEntryVerticalPadding',
              2.5,
              4.5,
              (MarkdownChromeMetrics m) => m.frontmatterEntryVerticalPadding,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(frontmatterEntryVerticalPadding: v),
            ),
            _doubleField(
              'frontmatterRawFontScale',
              0.82,
              0.92,
              (MarkdownChromeMetrics m) => m.frontmatterRawFontScale,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(frontmatterRawFontScale: v),
            ),
            _doubleField(
              'frontmatterValueFontScale',
              0.85,
              0.95,
              (MarkdownChromeMetrics m) => m.frontmatterValueFontScale,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(frontmatterValueFontScale: v),
            ),
            _doubleField(
              'frontmatterChipSpacing',
              6.0,
              10.0,
              (MarkdownChromeMetrics m) => m.frontmatterChipSpacing,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(frontmatterChipSpacing: v),
            ),
            _doubleField(
              'frontmatterChipRunSpacing',
              4.0,
              8.0,
              (MarkdownChromeMetrics m) => m.frontmatterChipRunSpacing,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(frontmatterChipRunSpacing: v),
            ),
            _doubleField(
              'frontmatterChipPaddingHorizontal',
              7.0,
              11.0,
              (MarkdownChromeMetrics m) => m.frontmatterChipPaddingHorizontal,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(frontmatterChipPaddingHorizontal: v),
            ),
            _doubleField(
              'frontmatterChipPaddingVertical',
              2.0,
              4.0,
              (MarkdownChromeMetrics m) => m.frontmatterChipPaddingVertical,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(frontmatterChipPaddingVertical: v),
            ),
            _doubleField(
              'frontmatterChipFillAlpha',
              0.45,
              0.65,
              (MarkdownChromeMetrics m) => m.frontmatterChipFillAlpha,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(frontmatterChipFillAlpha: v),
            ),
            _doubleField(
              'frontmatterChipBorderRadius',
              999.0,
              12.0,
              (MarkdownChromeMetrics m) => m.frontmatterChipBorderRadius,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(frontmatterChipBorderRadius: v),
            ),
            _doubleField(
              'detailsSummaryPaddingHorizontal',
              12.0,
              16.0,
              (MarkdownChromeMetrics m) => m.detailsSummaryPaddingHorizontal,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(detailsSummaryPaddingHorizontal: v),
            ),
            _doubleField(
              'detailsSummaryPaddingVertical',
              10.0,
              14.0,
              (MarkdownChromeMetrics m) => m.detailsSummaryPaddingVertical,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(detailsSummaryPaddingVertical: v),
            ),
            _doubleField(
              'detailsChevronWidth',
              18.0,
              24.0,
              (MarkdownChromeMetrics m) => m.detailsChevronWidth,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(detailsChevronWidth: v),
            ),
            _doubleField(
              'detailsChevronGap',
              4.0,
              8.0,
              (MarkdownChromeMetrics m) => m.detailsChevronGap,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(detailsChevronGap: v),
            ),
            _doubleField(
              'detailsBodyPadding',
              12.0,
              16.0,
              (MarkdownChromeMetrics m) => m.detailsBodyPadding,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(detailsBodyPadding: v),
            ),
            _doubleField(
              'figurePadding',
              12.0,
              18.0,
              (MarkdownChromeMetrics m) => m.figurePadding,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(figurePadding: v),
            ),
            _doubleField(
              'figureCaptionTopSpacing',
              8.0,
              12.0,
              (MarkdownChromeMetrics m) => m.figureCaptionTopSpacing,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(figureCaptionTopSpacing: v),
            ),
            _doubleField(
              'figureCaptionFontScale',
              0.88,
              0.96,
              (MarkdownChromeMetrics m) => m.figureCaptionFontScale,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(figureCaptionFontScale: v),
            ),
            _doubleField(
              'mathBlockPaddingHorizontal',
              14.0,
              20.0,
              (MarkdownChromeMetrics m) => m.mathBlockPaddingHorizontal,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(mathBlockPaddingHorizontal: v),
            ),
            _doubleField(
              'mathBlockPaddingVertical',
              12.0,
              16.0,
              (MarkdownChromeMetrics m) => m.mathBlockPaddingVertical,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(mathBlockPaddingVertical: v),
            ),
            _doubleField(
              'mathBlockBackgroundAlpha',
              0.7,
              0.9,
              (MarkdownChromeMetrics m) => m.mathBlockBackgroundAlpha,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(mathBlockBackgroundAlpha: v),
            ),
            _doubleField(
              'inlineCodeFontScale',
              0.9,
              0.96,
              (MarkdownChromeMetrics m) => m.inlineCodeFontScale,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(inlineCodeFontScale: v),
            ),
            _doubleField(
              'kbdFontScale',
              0.82,
              0.92,
              (MarkdownChromeMetrics m) => m.kbdFontScale,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(kbdFontScale: v),
            ),
            _doubleField(
              'kbdLineHeight',
              1.15,
              1.35,
              (MarkdownChromeMetrics m) => m.kbdLineHeight,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(kbdLineHeight: v),
            ),
            _doubleField(
              'kbdPaddingHorizontal',
              5.0,
              9.0,
              (MarkdownChromeMetrics m) => m.kbdPaddingHorizontal,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(kbdPaddingHorizontal: v),
            ),
            _doubleField(
              'kbdPaddingVertical',
              1.5,
              3.5,
              (MarkdownChromeMetrics m) => m.kbdPaddingVertical,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(kbdPaddingVertical: v),
            ),
            _doubleField(
              'kbdBorderRadius',
              4.0,
              8.0,
              (MarkdownChromeMetrics m) => m.kbdBorderRadius,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(kbdBorderRadius: v),
            ),
            _doubleField(
              'kbdBorderWidth',
              1.0,
              2.0,
              (MarkdownChromeMetrics m) => m.kbdBorderWidth,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(kbdBorderWidth: v),
            ),
            _doubleField(
              'kbdBottomBorderWidth',
              2.0,
              4.0,
              (MarkdownChromeMetrics m) => m.kbdBottomBorderWidth,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(kbdBottomBorderWidth: v),
            ),
            _doubleField(
              'inlineMathPaddingHorizontal',
              4.0,
              8.0,
              (MarkdownChromeMetrics m) => m.inlineMathPaddingHorizontal,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(inlineMathPaddingHorizontal: v),
            ),
            _doubleField(
              'inlineMathPaddingVertical',
              1.0,
              3.0,
              (MarkdownChromeMetrics m) => m.inlineMathPaddingVertical,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(inlineMathPaddingVertical: v),
            ),
            _doubleField(
              'inlineMathBorderRadius',
              4.0,
              8.0,
              (MarkdownChromeMetrics m) => m.inlineMathBorderRadius,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(inlineMathBorderRadius: v),
            ),
            _doubleField(
              'inlineMathFontScale',
              0.92,
              1.0,
              (MarkdownChromeMetrics m) => m.inlineMathFontScale,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(inlineMathFontScale: v),
            ),
            _doubleField(
              'scriptFontScale',
              0.74,
              0.84,
              (MarkdownChromeMetrics m) => m.scriptFontScale,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(scriptFontScale: v),
            ),
            _doubleField(
              'superscriptOffsetFactor',
              0.3,
              0.5,
              (MarkdownChromeMetrics m) => m.superscriptOffsetFactor,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(superscriptOffsetFactor: v),
            ),
            _doubleField(
              'subscriptOffsetFactor',
              0.2,
              0.4,
              (MarkdownChromeMetrics m) => m.subscriptOffsetFactor,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(subscriptOffsetFactor: v),
            ),
            _doubleField(
              'footnoteRefFontScale',
              0.72,
              0.82,
              (MarkdownChromeMetrics m) => m.footnoteRefFontScale,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(footnoteRefFontScale: v),
            ),
            _doubleField(
              'footnoteRefOffsetFactor',
              0.28,
              0.48,
              (MarkdownChromeMetrics m) => m.footnoteRefOffsetFactor,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(footnoteRefOffsetFactor: v),
            ),
            _doubleField(
              'smallTagFontScale',
              0.85,
              0.95,
              (MarkdownChromeMetrics m) => m.smallTagFontScale,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(smallTagFontScale: v),
            ),
            _doubleField(
              'imagePlaceholderPaddingHorizontal',
              12.0,
              18.0,
              (MarkdownChromeMetrics m) => m.imagePlaceholderPaddingHorizontal,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(imagePlaceholderPaddingHorizontal: v),
            ),
            _doubleField(
              'imagePlaceholderPaddingVertical',
              10.0,
              14.0,
              (MarkdownChromeMetrics m) => m.imagePlaceholderPaddingVertical,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(imagePlaceholderPaddingVertical: v),
            ),
            _doubleField(
              'imagePlaceholderWrapSpacing',
              10.0,
              14.0,
              (MarkdownChromeMetrics m) => m.imagePlaceholderWrapSpacing,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(imagePlaceholderWrapSpacing: v),
            ),
            _doubleField(
              'imagePlaceholderWrapRunSpacing',
              6.0,
              10.0,
              (MarkdownChromeMetrics m) => m.imagePlaceholderWrapRunSpacing,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(imagePlaceholderWrapRunSpacing: v),
            ),
            _doubleField(
              'imagePlaceholderTitleFontScale',
              0.88,
              0.96,
              (MarkdownChromeMetrics m) => m.imagePlaceholderTitleFontScale,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(imagePlaceholderTitleFontScale: v),
            ),
            _doubleField(
              'imagePlaceholderSubtitleFontScale',
              0.78,
              0.88,
              (MarkdownChromeMetrics m) => m.imagePlaceholderSubtitleFontScale,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(imagePlaceholderSubtitleFontScale: v),
            ),
            _doubleField(
              'imagePlaceholderActionPaddingHorizontal',
              10.0,
              14.0,
              (MarkdownChromeMetrics m) =>
                  m.imagePlaceholderActionPaddingHorizontal,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(imagePlaceholderActionPaddingHorizontal: v),
            ),
            _doubleField(
              'imagePlaceholderActionPaddingVertical',
              5.0,
              9.0,
              (MarkdownChromeMetrics m) =>
                  m.imagePlaceholderActionPaddingVertical,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(imagePlaceholderActionPaddingVertical: v),
            ),
            _doubleField(
              'imagePlaceholderActionBorderRadius',
              6.0,
              10.0,
              (MarkdownChromeMetrics m) => m.imagePlaceholderActionBorderRadius,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(imagePlaceholderActionBorderRadius: v),
            ),
            _doubleField(
              'imagePlaceholderActionFillAlpha',
              0.14,
              0.24,
              (MarkdownChromeMetrics m) => m.imagePlaceholderActionFillAlpha,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(imagePlaceholderActionFillAlpha: v),
            ),
            _doubleField(
              'imagePlaceholderActionBorderAlpha',
              0.4,
              0.6,
              (MarkdownChromeMetrics m) => m.imagePlaceholderActionBorderAlpha,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(imagePlaceholderActionBorderAlpha: v),
            ),
            _doubleField(
              'imagePlaceholderActionFontScale',
              0.8,
              0.9,
              (MarkdownChromeMetrics m) => m.imagePlaceholderActionFontScale,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(imagePlaceholderActionFontScale: v),
            ),
            _doubleField(
              'mermaidCardPadding',
              14.0,
              22.0,
              (MarkdownChromeMetrics m) => m.mermaidCardPadding,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(mermaidCardPadding: v),
            ),
            _doubleField(
              'mermaidLoadingVerticalPadding',
              20.0,
              28.0,
              (MarkdownChromeMetrics m) => m.mermaidLoadingVerticalPadding,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(mermaidLoadingVerticalPadding: v),
            ),
            _doubleField(
              'mermaidLoadingFontScale',
              0.85,
              0.95,
              (MarkdownChromeMetrics m) => m.mermaidLoadingFontScale,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(mermaidLoadingFontScale: v),
            ),
            _doubleField(
              'mermaidStreamingHintFontScale',
              0.82,
              0.92,
              (MarkdownChromeMetrics m) => m.mermaidStreamingHintFontScale,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(mermaidStreamingHintFontScale: v),
            ),
            _doubleField(
              'mermaidErrorBannerVerticalPadding',
              8.0,
              12.0,
              (MarkdownChromeMetrics m) => m.mermaidErrorBannerVerticalPadding,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(mermaidErrorBannerVerticalPadding: v),
            ),
            _doubleField(
              'mermaidToolbarOffset',
              8.0,
              12.0,
              (MarkdownChromeMetrics m) => m.mermaidToolbarOffset,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(mermaidToolbarOffset: v),
            ),
            _doubleField(
              'mermaidToolbarPaddingHorizontal',
              4.0,
              8.0,
              (MarkdownChromeMetrics m) => m.mermaidToolbarPaddingHorizontal,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(mermaidToolbarPaddingHorizontal: v),
            ),
            _doubleField(
              'mermaidToolbarPaddingVertical',
              3.0,
              7.0,
              (MarkdownChromeMetrics m) => m.mermaidToolbarPaddingVertical,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(mermaidToolbarPaddingVertical: v),
            ),
            _doubleField(
              'mermaidToolbarButtonPaddingHorizontal',
              8.0,
              12.0,
              (MarkdownChromeMetrics m) =>
                  m.mermaidToolbarButtonPaddingHorizontal,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(mermaidToolbarButtonPaddingHorizontal: v),
            ),
            _doubleField(
              'mermaidToolbarButtonPaddingVertical',
              2.0,
              6.0,
              (MarkdownChromeMetrics m) =>
                  m.mermaidToolbarButtonPaddingVertical,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(mermaidToolbarButtonPaddingVertical: v),
            ),
            _doubleField(
              'mermaidToolbarBackgroundAlpha',
              0.94,
              0.74,
              (MarkdownChromeMetrics m) => m.mermaidToolbarBackgroundAlpha,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(mermaidToolbarBackgroundAlpha: v),
            ),
            _doubleField(
              'mermaidToolbarDividerHeight',
              12.0,
              18.0,
              (MarkdownChromeMetrics m) => m.mermaidToolbarDividerHeight,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(mermaidToolbarDividerHeight: v),
            ),
            _doubleField(
              'mermaidControlSize',
              28.0,
              36.0,
              (MarkdownChromeMetrics m) => m.mermaidControlSize,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(mermaidControlSize: v),
            ),
            _doubleField(
              'mermaidZoomStep',
              1.25,
              1.5,
              (MarkdownChromeMetrics m) => m.mermaidZoomStep,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(mermaidZoomStep: v),
            ),
            _doubleField(
              'mermaidMaxZoom',
              4.0,
              8.0,
              (MarkdownChromeMetrics m) => m.mermaidMaxZoom,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(mermaidMaxZoom: v),
            ),
            _doubleField(
              'mermaidControlGap',
              2.0,
              6.0,
              (MarkdownChromeMetrics m) => m.mermaidControlGap,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(mermaidControlGap: v),
            ),
            _doubleField(
              'mermaidViewerInset',
              24.0,
              40.0,
              (MarkdownChromeMetrics m) => m.mermaidViewerInset,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(mermaidViewerInset: v),
            ),
            _doubleField(
              'mermaidViewerBarrierAlpha',
              0.85,
              0.65,
              (MarkdownChromeMetrics m) => m.mermaidViewerBarrierAlpha,
              (MarkdownChromeMetrics m, double v) =>
                  m.copyWith(mermaidViewerBarrierAlpha: v),
            ),
          ];
      expect(chromeFields, hasLength(93));
      _verifyFieldContracts<MarkdownChromeMetrics>(
        className: 'MarkdownChromeMetrics',
        defaults: const MarkdownChromeMetrics(),
        lerp: MarkdownChromeMetrics.lerp,
        fields: chromeFields,
      );

      // Alert palette and colors identical guards.
      const MarkdownAlertPalette pal = MarkdownAlertPalette.light();
      expect(identical(MarkdownAlertPalette.lerp(pal, pal, 0.5), pal), isTrue);
      expect(
        identical(MarkdownAlertColors.lerp(pal.note, pal.note, 0.5), pal.note),
        isTrue,
      );

      // Per-field contract over all 16 MarkdownThemeData fields listed here.
      const TextStyle altHighlightStyle = TextStyle(color: Color(0xFF112233));
      const MarkdownBlockMetrics altBlockMetrics = MarkdownBlockMetrics(
        blockquoteBorderWidth: 8.0,
      );
      const MarkdownListMetrics altListMetrics = MarkdownListMetrics(
        checkboxSize: 20.0,
      );
      const MarkdownTableMetrics altTableMetrics = MarkdownTableMetrics(
        minColumnWidth: 64.0,
      );
      const MarkdownChromeMetrics altChromeMetrics = MarkdownChromeMetrics(
        cardBorderRadius: 12.0,
      );
      final List<_FieldContract<MarkdownThemeData>> themeFields =
          <_FieldContract<MarkdownThemeData>>[
            _FieldContract<MarkdownThemeData>(
              name: 'headingFontWeight',
              defaultValue: FontWeight.w700,
              altValue: FontWeight.w500,
              expectedMid: FontWeight.w600,
              read: (MarkdownThemeData t) => t.headingFontWeight,
              copyWithAlt: (MarkdownThemeData t) =>
                  t.copyWith(headingFontWeight: FontWeight.w500),
            ),
            _FieldContract<MarkdownThemeData>(
              name: 'highlightStyle',
              defaultValue: null,
              altValue: altHighlightStyle,
              expectedMid: TextStyle.lerp(null, altHighlightStyle, 0.5),
              read: (MarkdownThemeData t) => t.highlightStyle,
              copyWithAlt: (MarkdownThemeData t) =>
                  t.copyWith(highlightStyle: altHighlightStyle),
            ),
            _FieldContract<MarkdownThemeData>(
              name: 'findMatchColor',
              defaultValue: const Color(0x66FACC15),
              altValue: const Color(0x6600FF00),
              expectedMid: Color.lerp(
                const Color(0x66FACC15),
                const Color(0x6600FF00),
                0.5,
              ),
              read: (MarkdownThemeData t) => t.findMatchColor,
              copyWithAlt: (MarkdownThemeData t) =>
                  t.copyWith(findMatchColor: const Color(0x6600FF00)),
            ),
            _FieldContract<MarkdownThemeData>(
              name: 'currentFindMatchColor',
              defaultValue: const Color(0xB3F97316),
              altValue: const Color(0xB30000FF),
              expectedMid: Color.lerp(
                const Color(0xB3F97316),
                const Color(0xB30000FF),
                0.5,
              ),
              read: (MarkdownThemeData t) => t.currentFindMatchColor,
              copyWithAlt: (MarkdownThemeData t) =>
                  t.copyWith(currentFindMatchColor: const Color(0xB30000FF)),
            ),
            _FieldContract<MarkdownThemeData>(
              name: 'taskCheckColor',
              defaultValue: null,
              altValue: const Color(0xFF123456),
              expectedMid: Color.lerp(
                const Color(0xFFFFFFFF),
                const Color(0xFF123456),
                0.5,
              ),
              read: (MarkdownThemeData t) => t.taskCheckColor,
              copyWithAlt: (MarkdownThemeData t) =>
                  t.copyWith(taskCheckColor: const Color(0xFF123456)),
            ),
            // Read through the resolved value: lerp writes the interpolated
            // page colour even where both ends leave the field unset.
            _FieldContract<MarkdownThemeData>(
              name: 'pageBackground',
              defaultValue: const Color(0xFFFFFFFF),
              altValue: const Color(0xFF223344),
              expectedMid: Color.lerp(
                const Color(0xFFFFFFFF),
                const Color(0xFF223344),
                0.5,
              ),
              read: (MarkdownThemeData t) => t.effectivePageBackground,
              copyWithAlt: (MarkdownThemeData t) =>
                  t.copyWith(pageBackground: const Color(0xFF223344)),
            ),
            _FieldContract<MarkdownThemeData>(
              name: 'inlineCodeForeground',
              defaultValue: null,
              altValue: const Color(0xFF112233),
              expectedMid: Color.lerp(
                const Color(0xFF0F172A),
                const Color(0xFF112233),
                0.5,
              ),
              read: (MarkdownThemeData t) => t.inlineCodeForeground,
              copyWithAlt: (MarkdownThemeData t) =>
                  t.copyWith(inlineCodeForeground: const Color(0xFF112233)),
            ),
            _FieldContract<MarkdownThemeData>(
              name: 'inlineCodeBackground',
              defaultValue: const Color(0x1F818B98),
              altValue: const Color(0xFFEEEEEE),
              expectedMid: Color.lerp(
                const Color(0x1F818B98),
                const Color(0xFFEEEEEE),
                0.5,
              ),
              read: (MarkdownThemeData t) => t.inlineCodeBackground,
              copyWithAlt: (MarkdownThemeData t) =>
                  t.copyWith(inlineCodeBackground: const Color(0xFFEEEEEE)),
            ),
            _FieldContract<MarkdownThemeData>(
              name: 'imageBackground',
              defaultValue: null,
              altValue: const Color(0xFF113355),
              expectedMid: Color.lerp(
                const Color(0xFFF1F5F9),
                const Color(0xFF113355),
                0.5,
              ),
              read: (MarkdownThemeData t) => t.imageBackground,
              copyWithAlt: (MarkdownThemeData t) =>
                  t.copyWith(imageBackground: const Color(0xFF113355)),
            ),
            _FieldContract<MarkdownThemeData>(
              name: 'inheritInlineCodeForeground',
              defaultValue: false,
              altValue: true,
              expectedMid: true,
              read: (MarkdownThemeData t) => t.inheritInlineCodeForeground,
              copyWithAlt: (MarkdownThemeData t) =>
                  t.copyWith(inheritInlineCodeForeground: true),
            ),
            _FieldContract<MarkdownThemeData>(
              name: 'blockquoteForeground',
              defaultValue: null,
              altValue: const Color(0xFF445566),
              expectedMid: Color.lerp(
                const Color(0xFF475569),
                const Color(0xFF445566),
                0.5,
              ),
              read: (MarkdownThemeData t) => t.blockquoteForeground,
              copyWithAlt: (MarkdownThemeData t) =>
                  t.copyWith(blockquoteForeground: const Color(0xFF445566)),
            ),
            _FieldContract<MarkdownThemeData>(
              name: 'footnoteForeground',
              defaultValue: null,
              altValue: const Color(0xFF778899),
              expectedMid: Color.lerp(
                const Color(0xFF0F172A),
                const Color(0xFF778899),
                0.5,
              ),
              read: (MarkdownThemeData t) => t.footnoteForeground,
              copyWithAlt: (MarkdownThemeData t) =>
                  t.copyWith(footnoteForeground: const Color(0xFF778899)),
            ),
            _FieldContract<MarkdownThemeData>(
              name: 'blockMetrics',
              defaultValue: const MarkdownBlockMetrics(),
              altValue: altBlockMetrics,
              expectedMid: const MarkdownBlockMetrics(
                blockquoteBorderWidth: 6.0,
              ),
              read: (MarkdownThemeData t) => t.blockMetrics,
              copyWithAlt: (MarkdownThemeData t) =>
                  t.copyWith(blockMetrics: altBlockMetrics),
            ),
            _FieldContract<MarkdownThemeData>(
              name: 'listMetrics',
              defaultValue: const MarkdownListMetrics(),
              altValue: altListMetrics,
              expectedMid: const MarkdownListMetrics(checkboxSize: 18.0),
              read: (MarkdownThemeData t) => t.listMetrics,
              copyWithAlt: (MarkdownThemeData t) =>
                  t.copyWith(listMetrics: altListMetrics),
            ),
            _FieldContract<MarkdownThemeData>(
              name: 'tableMetrics',
              defaultValue: const MarkdownTableMetrics(),
              altValue: altTableMetrics,
              expectedMid: const MarkdownTableMetrics(minColumnWidth: 44.0),
              read: (MarkdownThemeData t) => t.tableMetrics,
              copyWithAlt: (MarkdownThemeData t) =>
                  t.copyWith(tableMetrics: altTableMetrics),
            ),
            _FieldContract<MarkdownThemeData>(
              name: 'chromeMetrics',
              defaultValue: const MarkdownChromeMetrics(),
              altValue: altChromeMetrics,
              expectedMid: const MarkdownChromeMetrics(cardBorderRadius: 10.0),
              read: (MarkdownThemeData t) => t.chromeMetrics,
              copyWithAlt: (MarkdownThemeData t) =>
                  t.copyWith(chromeMetrics: altChromeMetrics),
            ),
          ];
      expect(themeFields, hasLength(16));
      _verifyFieldContracts<MarkdownThemeData>(
        className: 'MarkdownThemeData',
        defaults: const MarkdownThemeData.light(),
        lerp: MarkdownThemeData.lerp,
        fields: themeFields,
      );

      // Verify dark-theme defaults and effective task checkmark colors.
      const MarkdownThemeData lightDefaults = MarkdownThemeData.light();
      const MarkdownThemeData darkDefaults = MarkdownThemeData.dark();
      expect(lightDefaults.effectiveTaskCheckColor, const Color(0xFFFFFFFF));
      expect(darkDefaults.findMatchColor, const Color(0x66EAB308));
      expect(darkDefaults.currentFindMatchColor, const Color(0xB3FB923C));
      expect(darkDefaults.taskCheckColor, isNull);
      expect(darkDefaults.effectiveTaskCheckColor, const Color(0xFF0F172A));

      // MarkdownThemeData lerp(0.0) preserves null tokens with inherit flag.
      const MarkdownThemeData themeA = MarkdownThemeData.light(
        inheritInlineCodeForeground: true,
      );
      final MarkdownThemeData themeB = themeA.copyWith(
        inlineCodeForeground: const Color(0xFF112233),
        blockquoteForeground: const Color(0xFF445566),
        inheritInlineCodeForeground: false,
      );
      final MarkdownThemeData atZero = MarkdownThemeData.lerp(
        themeA,
        themeB,
        0.0,
      );
      expect(atZero, equals(themeA));
      expect(atZero.inlineCodeForeground, isNull);
      expect(atZero.blockquoteForeground, isNull);
      expect(atZero.inheritInlineCodeForeground, isTrue);
    });

    test('pageBackground resolves to the page each constructor draws on', () {
      const Color white = Color(0xFFFFFFFF);
      const Color slate = Color(0xFF0F172A);
      expect(const MarkdownThemeData.light().pageBackground, isNull);
      expect(const MarkdownThemeData.light().effectivePageBackground, white);
      expect(const MarkdownThemeData.dark().pageBackground, isNull);
      expect(const MarkdownThemeData.dark().effectivePageBackground, slate);

      final ColorScheme scheme = ColorScheme.fromSeed(
        seedColor: const Color(0xFF6750A4),
        brightness: Brightness.dark,
      );
      final MarkdownThemeData fromScheme = MarkdownThemeData.fromColorScheme(
        scheme,
      );
      expect(fromScheme.pageBackground, scheme.surface);
      expect(fromScheme.effectivePageBackground, scheme.surface);
      expect(
        MarkdownThemeData.fromColorScheme(
          scheme,
          pageBackground: const Color(0xFF102030),
        ).effectivePageBackground,
        const Color(0xFF102030),
      );

      // A light-to-dark lerp moves the page colour smoothly instead of
      // switching at t = 0.5 with the brightness.
      expect(
        MarkdownThemeData.lerp(
          const MarkdownThemeData.light(),
          const MarkdownThemeData.dark(),
          0.5,
        ).effectivePageBackground,
        Color.lerp(white, slate, 0.5),
      );
    });

    testWidgets('fromTheme reads the page from the scaffold colour', (
      WidgetTester tester,
    ) async {
      const Color scaffold = Color(0xFF203040);
      final ThemeData material = ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF6750A4)),
        scaffoldBackgroundColor: scaffold,
      );
      expect(material.colorScheme.surface, isNot(scaffold));
      late MarkdownThemeData derived;
      late MarkdownThemeData overridden;
      await tester.pumpWidget(
        MaterialApp(
          theme: material,
          home: Builder(
            builder: (BuildContext context) {
              derived = MarkdownThemeData.fromTheme(context);
              overridden = MarkdownThemeData.fromTheme(
                context,
                pageBackground: const Color(0xFF405060),
              );
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      expect(derived.pageBackground, scaffold);
      expect(derived.effectivePageBackground, scaffold);
      expect(overridden.effectivePageBackground, const Color(0xFF405060));
    });

    testWidgets(
      'imageBackground defaults to null across all five constructors and falls back to codeBackground',
      (WidgetTester tester) async {
        // Mutations that must fail this test:
        // - setting a non-null default on any constructor;
        // - omitting imageBackground from ==, hashCode, copyWith, or lerp;
        // - taking imageBackground in _copy without `?? source.imageBackground`;
        // - falling back to a color other than codeBackground.
        const Color explicitColor = Color(0xFF224466);
        const MarkdownThemeData custom = MarkdownThemeData(
          foreground: Color(0xFF111111),
          muted: Color(0xFF555555),
          accent: Color(0xFF0055CC),
          codeBackground: Color(0xFFE0E5EC),
          border: Color(0xFFCCCCCC),
        );
        expect(custom.imageBackground, isNull);
        expect(custom.effectiveImageBackground, custom.codeBackground);
        expect(
          const MarkdownThemeData(
            foreground: Color(0xFF111111),
            muted: Color(0xFF555555),
            accent: Color(0xFF0055CC),
            codeBackground: Color(0xFFE0E5EC),
            border: Color(0xFFCCCCCC),
            imageBackground: explicitColor,
          ).effectiveImageBackground,
          explicitColor,
        );

        const MarkdownThemeData light = MarkdownThemeData.light();
        const MarkdownThemeData dark = MarkdownThemeData.dark();
        expect(light.imageBackground, isNull);
        expect(light.effectiveImageBackground, light.codeBackground);
        expect(
          const MarkdownThemeData.light(imageBackground: explicitColor)
              .effectiveImageBackground,
          explicitColor,
        );
        expect(dark.imageBackground, isNull);
        expect(dark.effectiveImageBackground, dark.codeBackground);
        expect(
          const MarkdownThemeData.dark(imageBackground: explicitColor)
              .effectiveImageBackground,
          explicitColor,
        );

        final ColorScheme scheme = ColorScheme.fromSeed(
          seedColor: const Color(0xFF6750A4),
        );
        final MarkdownThemeData fromScheme = MarkdownThemeData.fromColorScheme(
          scheme,
        );
        expect(fromScheme.imageBackground, isNull);
        expect(fromScheme.effectiveImageBackground, fromScheme.codeBackground);
        expect(
          MarkdownThemeData.fromColorScheme(
            scheme,
            imageBackground: explicitColor,
          ).effectiveImageBackground,
          explicitColor,
        );

        late MarkdownThemeData fromThemeDefault;
        late MarkdownThemeData fromThemeOverride;
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(colorScheme: scheme),
            home: Builder(
              builder: (BuildContext context) {
                fromThemeDefault = MarkdownThemeData.fromTheme(context);
                fromThemeOverride = MarkdownThemeData.fromTheme(
                  context,
                  imageBackground: explicitColor,
                );
                return const SizedBox.shrink();
              },
            ),
          ),
        );
        expect(fromThemeDefault.imageBackground, isNull);
        expect(
          fromThemeDefault.effectiveImageBackground,
          fromThemeDefault.codeBackground,
        );
        expect(fromThemeOverride.imageBackground, explicitColor);
        expect(fromThemeOverride.effectiveImageBackground, explicitColor);

        // copyWith preserves explicit imageBackground when copying other
        // fields; ==, hashCode, and lerp interpolate effective colours when
        // one side is null.
        const MarkdownThemeData lightWithExplicitImageBg =
            MarkdownThemeData.light(imageBackground: explicitColor);
        expect(
          lightWithExplicitImageBg.copyWith(fontSize: 18.0).imageBackground,
          explicitColor,
        );
        final MarkdownThemeData lightWithImageBg = light.copyWith(
          imageBackground: explicitColor,
        );
        expect(lightWithImageBg.imageBackground, explicitColor);
        expect(lightWithImageBg.effectiveImageBackground, explicitColor);
        expect(lightWithImageBg, isNot(equals(light)));
        expect(lightWithImageBg.hashCode, isNot(equals(light.hashCode)));
        expect(
          MarkdownThemeData.lerp(light, dark, 0.5).imageBackground,
          isNull,
        );
        expect(
          MarkdownThemeData.lerp(light, lightWithImageBg, 0.5).imageBackground,
          Color.lerp(light.codeBackground, explicitColor, 0.5),
        );
        expect(
          MarkdownThemeData.lerp(lightWithImageBg, dark, 0.5).imageBackground,
          Color.lerp(explicitColor, dark.codeBackground, 0.5),
        );
      },
    );

    test('the task checkmark draws in the page colour unless taskCheckColor '
        'is set', () {
      expect(
        const MarkdownThemeData.light().effectiveTaskCheckColor,
        const Color(0xFFFFFFFF),
      );
      expect(
        const MarkdownThemeData.dark().effectiveTaskCheckColor,
        const Color(0xFF0F172A),
      );
      for (final MarkdownThemeData base in const <MarkdownThemeData>[
        MarkdownThemeData.light(),
        MarkdownThemeData.dark(),
      ]) {
        final MarkdownThemeData onPage = base.copyWith(
          pageBackground: const Color(0xFF203040),
        );
        expect(onPage.effectiveTaskCheckColor, const Color(0xFF203040));
        expect(
          onPage
              .copyWith(taskCheckColor: const Color(0xFF123456))
              .effectiveTaskCheckColor,
          const Color(0xFF123456),
        );
      }
    });

    testWidgets(
      'the task checkmark of a view with no MarkdownTheme draws in the '
      'scaffold colour, and an explicit taskCheckColor wins',
      (WidgetTester tester) async {
        final ThemeData material = ThemeData.dark(useMaterial3: true);
        expect(
          material.scaffoldBackgroundColor,
          isNot(const Color(0xFF0F172A)),
        );
        await tester.pumpWidget(
          MaterialApp(
            theme: material,
            home: const Scaffold(
              body: MarkdownView('- [x] Done', selectable: false),
            ),
          ),
        );
        await tester.pump();
        expect(
          tester.widget<Text>(find.text('✓')).style?.color,
          material.scaffoldBackgroundColor,
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: material,
            home: Scaffold(
              body: MarkdownView(
                '- [x] Done',
                theme: const MarkdownThemeData.dark().copyWith(
                  pageBackground: const Color(0xFF203040),
                  taskCheckColor: const Color(0xFF123456),
                ),
                selectable: false,
              ),
            ),
          ),
        );
        await tester.pump();
        expect(
          tester.widget<Text>(find.text('✓')).style?.color,
          const Color(0xFF123456),
        );
      },
    );

    testWidgets(
      'heading-weight applies headingFontWeight across MarkdownView and MarkdownView.streaming',
      (WidgetTester tester) async {
        // Mutation that must fail this test: hardcoding FontWeight.w700 in
        // MarkdownThemeData.headingTextStyle.
        final String fixture = _readGithubFixture('heading-weight.md');

        // Default light theme: H1-H6 use w700, H6 uses muted.
        const MarkdownThemeData defaultTheme = MarkdownThemeData.light();
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MarkdownView(
                fixture,
                theme: defaultTheme,
                selectable: false,
              ),
            ),
          ),
        );
        await tester.pump();
        for (int level = 1; level <= 6; level++) {
          final TextSpan span = _findSpanContaining(
            tester,
            'Heading Level $level',
          );
          expect(span.style?.fontWeight, FontWeight.w700);
          if (level == 6) {
            expect(span.style?.color, defaultTheme.muted);
          }
        }

        // Custom w600 in MarkdownView.
        const MarkdownThemeData semiboldTheme = MarkdownThemeData.light(
          headingFontWeight: FontWeight.w600,
        );
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MarkdownView(
                fixture,
                theme: semiboldTheme,
                selectable: false,
              ),
            ),
          ),
        );
        await tester.pump();
        for (int level = 1; level <= 6; level++) {
          final TextSpan span = _findSpanContaining(
            tester,
            'Heading Level $level',
          );
          expect(span.style?.fontWeight, FontWeight.w600);
        }

        // Custom w600 in MarkdownView.streaming (RenderMarkdownStreamingCanvas).
        final StreamingMarkdownController stream =
            StreamingMarkdownController();
        stream.append('$fixture\n');
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MarkdownView.streaming(
                controller: stream,
                theme: semiboldTheme,
                selectable: false,
              ),
            ),
          ),
        );
        await tester.pump();
        expect(find.byType(MarkdownStreamingCanvasLeaf), findsOneWidget);
        final RenderMarkdownStreamingCanvas canvas = tester
            .renderObject<RenderMarkdownStreamingCanvas>(
              find.byType(MarkdownStreamingCanvasLeaf),
            );
        expect(canvas.debugTextRuns, hasLength(6));
        for (int level = 1; level <= 6; level++) {
          final List<TextSpan> leaves = _collectLeafTextSpans(
            canvas.debugTextRuns[level - 1].span,
          );
          expect(leaves.single.style?.fontWeight, FontWeight.w600);
        }
      },
    );

    testWidgets(
      'look-task-checkbox-sizing scales widget and streaming-canvas checkboxes and applies taskCheckColor',
      (WidgetTester tester) async {
        // Mutation that must fail this test: hardcoding 16.0, 1.5, or
        // 0xFFFFFFFF/0xFF0F172A in _buildListItem or _ResolvedCanvasStyles.
        final String fixture = _readGithubFixture(
          'look-task-checkbox-sizing.md',
        );
        const MarkdownThemeData scaledTheme = MarkdownThemeData.light(
          fontSize: 24.0,
          taskCheckColor: Color(0xFF123456),
          listMetrics: MarkdownListMetrics(
            checkboxSize: 20.0,
            checkboxBorderRadius: 5.0,
            checkboxBorderWidth: 2.0,
            scaleWithFontSize: true,
          ),
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MarkdownView(
                fixture,
                theme: scaledTheme,
                selectable: false,
              ),
            ),
          ),
        );
        await tester.pump();

        final Finder checkedBoxFinder = find.ancestor(
          of: find.text('✓'),
          matching: find.byType(Container),
        );
        final Size checkedSize = tester.getSize(checkedBoxFinder.first);
        expect(checkedSize, const Size(30.0, 30.0));
        final Container checkedContainer = tester.widget<Container>(
          checkedBoxFinder.first,
        );
        final BoxDecoration decoration =
            checkedContainer.decoration! as BoxDecoration;
        expect(decoration.borderRadius, BorderRadius.circular(7.5));
        expect((decoration.border! as Border).top.width, 3.0);
        final Text checkGlyph = tester.widget<Text>(find.text('✓'));
        expect(checkGlyph.style?.color, const Color(0xFF123456));
        expect(checkGlyph.style?.fontSize, closeTo(16.5, 1e-6));

        // Default scaleWithFontSize: false keeps 16x16 at fontSize 15.
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MarkdownView(
                fixture,
                theme: const MarkdownThemeData.light(fontSize: 15.0),
                selectable: false,
              ),
            ),
          ),
        );
        await tester.pump();
        final Size defaultSize = tester.getSize(
          find
              .ancestor(of: find.text('✓'), matching: find.byType(Container))
              .first,
        );
        expect(defaultSize, const Size(16.0, 16.0));

        // Streaming canvas checkbox geometry & stroke color.
        final StreamingMarkdownController stream =
            StreamingMarkdownController();
        stream.append('# Tasks\n\n$fixture\n');
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MarkdownView.streaming(
                controller: stream,
                theme: scaledTheme,
                selectable: false,
              ),
            ),
          ),
        );
        await tester.pump();
        expect(find.byType(MarkdownStreamingCanvasLeaf), findsOneWidget);
        expect(find.byType(SliverMarkdownDocument), findsNothing);
        final RenderMarkdownStreamingCanvas canvasBox = tester
            .renderObject<RenderMarkdownStreamingCanvas>(
              find.byType(MarkdownStreamingCanvasLeaf),
            );
        final _RecordingCanvas rec = _recordRenderBoxPaint(canvasBox);
        final Iterable<_RecordedDrawRRect> strokeBoxes = rec.rrects.where(
          (_RecordedDrawRRect r) => r.style == PaintingStyle.stroke,
        );
        expect(strokeBoxes, hasLength(2));
        for (final _RecordedDrawRRect box in strokeBoxes) {
          expect(box.rrect.width, closeTo(30.0, 1e-6));
          expect(box.rrect.height, closeTo(30.0, 1e-6));
          expect(box.rrect.tlRadiusX, closeTo(7.5, 1e-6));
          expect(box.strokeWidth, closeTo(3.0, 1e-6));
        }
        expect(rec.paths, hasLength(1));
        expect(
          rec.paths.single.color.toARGB32(),
          const Color(0xFF123456).toARGB32(),
        );
      },
    );

    testWidgets(
      'look-list-marker-alignment widens ordered markers and re-aligns streaming transitions',
      (WidgetTester tester) async {
        // Mutation that must fail this test: keeping fixed width: 26.0,
        // keying _orderedMarkerPainters only by String label, or skipping
        // prefix invalidation when orderedMarkerWidth grows in _layoutList.
        final String fixture = _readGithubFixture(
          'look-list-marker-alignment.md',
        );
        await _ensureRobotoFontLoaded(tester);

        for (final double fontSize in const <double>[16.0, 28.0]) {
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: MarkdownView(
                  fixture,
                  theme: MarkdownThemeData.light(
                    fontSize: fontSize,
                    fontFamily: 'Roboto',
                  ),
                  selectable: false,
                ),
              ),
            ),
          );
          await tester.pump();

          final Finder m99 = find.byWidgetPredicate(
            (Widget w) => w is FastMarkdownText && w.plainText == '99.',
          );
          final Finder m100 = find.byWidgetPredicate(
            (Widget w) => w is FastMarkdownText && w.plainText == '100.',
          );
          expect(m99, findsOneWidget);
          expect(m100, findsOneWidget);
          expect(
            tester.widget<FastMarkdownText>(m99).resolvedTextAlign,
            TextAlign.end,
          );
          expect(
            tester.widget<FastMarkdownText>(m100).resolvedTextAlign,
            TextAlign.end,
          );

          final double expectedWidth = 4 * fontSize * 0.65;
          final double w99 = tester.getSize(m99).width;
          final double w100 = tester.getSize(m100).width;
          expect(w99, equals(w100));
          expect(w99, closeTo(expectedWidth, 1e-6));
          // Single-line height should be strictly less than 2 lines.
          expect(tester.getSize(m100).height, lessThan(fontSize * 1.55 * 1.8));

          final double body99Dx = tester
              .getTopLeft(find.text('Ninety-nine'))
              .dx;
          final double body100Dx = tester
              .getTopLeft(find.text('One hundred'))
              .dx;
          expect(body99Dx, closeTo(body100Dx, 1e-6));
        }

        // Streaming 1..9 -> 10 widens prefix items cleanly.
        final StreamingMarkdownController stream =
            StreamingMarkdownController();
        addTearDown(stream.dispose);
        stream.append('1. alpha\n2. beta\n');
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MarkdownView.streaming(
                controller: stream,
                theme: const MarkdownThemeData.light(fontSize: 16.0),
                selectable: false,
              ),
            ),
          ),
        );
        await tester.pump();
        final RenderMarkdownStreamingCanvas canvasBox = tester
            .renderObject<RenderMarkdownStreamingCanvas>(
              find.byType(MarkdownStreamingCanvasLeaf),
            );
        _RecordedDrawParagraph findMarkerAtY(
          _RecordingCanvas rec,
          double targetY,
        ) {
          return rec.paragraphs.singleWhere(
            (_RecordedDrawParagraph p) =>
                p.offset.dx.abs() < 1.0 && (p.offset.dy - targetY).abs() < 1e-6,
          );
        }

        // For TextAlign.end in LTR, TextPainter paints the paragraph at
        // offset.dx = markerDx + (contentWidth - paragraph.width), so
        // offset.dx + paragraph.width equals the exact laid-out markerWidth
        // even when Skia floors or float32-rounds paragraph.width.
        double paintedMarkerRightEdge(_RecordedDrawParagraph p) =>
            p.offset.dx + p.paragraph.width;

        final double dxBefore10 = canvasBox.debugTextRuns.first.offset.dx;
        final double dyBefore10 = canvasBox.debugTextRuns.first.offset.dy;
        expect(dxBefore10, closeTo(26.0 + 8.0, 1e-6));
        final _RecordingCanvas recBefore10 = _recordRenderBoxPaint(canvasBox);
        expect(
          paintedMarkerRightEdge(findMarkerAtY(recBefore10, dyBefore10)),
          closeTo(26.0, 1e-6),
        );

        for (int n = 3; n <= 10; n++) {
          stream.append('$n. item$n\n');
        }
        await tester.pump();
        final double dxAfter10 = canvasBox.debugTextRuns.first.offset.dx;
        final double dyAfter10 = canvasBox.debugTextRuns.first.offset.dy;
        final double dxItem10 = canvasBox.debugTextRuns.last.offset.dx;
        expect(dxAfter10, closeTo(dxItem10, 1e-6));
        expect(dxAfter10, greaterThan(dxBefore10));
        final _RecordingCanvas recAfter10 = _recordRenderBoxPaint(canvasBox);
        expect(
          paintedMarkerRightEdge(findMarkerAtY(recAfter10, dyAfter10)),
          closeTo(31.2, 1e-6),
        );

        // Two ordered lists with colliding '1.' markers but different digit
        // counts (1..2 vs 1..100) paint '1.' at 26.0px and 41.6px respectively
        // without colliding in _orderedMarkerPainters.
        final StreamingMarkdownController twoLists =
            StreamingMarkdownController();
        addTearDown(twoLists.dispose);
        final StringBuffer hundredItems = StringBuffer();
        for (int n = 1; n <= 100; n++) {
          hundredItems.writeln('$n. Item $n');
        }
        twoLists.append('1. One\n2. Two\n\nBetween\n\n$hundredItems');
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MarkdownView.streaming(
                controller: twoLists,
                theme: const MarkdownThemeData.light(fontSize: 16.0),
                selectable: false,
              ),
            ),
          ),
        );
        await tester.pump();
        final RenderMarkdownStreamingCanvas twoCanvas = tester
            .renderObject<RenderMarkdownStreamingCanvas>(
              find.byType(MarkdownStreamingCanvasLeaf),
            );
        final double firstListDx = twoCanvas.debugTextRuns[0].offset.dx;
        final double firstListY = twoCanvas.debugTextRuns[0].offset.dy;
        final double secondListDx = twoCanvas.debugTextRuns[3].offset.dx;
        final double secondListY = twoCanvas.debugTextRuns[3].offset.dy;
        expect(firstListDx, closeTo(26.0 + 8.0, 1e-6));
        expect(secondListDx, closeTo(41.6 + 8.0, 1e-6));
        expect(secondListDx, greaterThan(firstListDx + 10.0));

        final _RecordingCanvas recTwo = _recordRenderBoxPaint(twoCanvas);
        expect(
          paintedMarkerRightEdge(findMarkerAtY(recTwo, firstListY)),
          closeTo(26.0, 1e-6),
        );
        expect(
          paintedMarkerRightEdge(findMarkerAtY(recTwo, secondListY)),
          closeTo(41.6, 1e-6),
        );
      },
    );

    testWidgets(
      'look-inline-code-run-colour handles explicit tokens and enclosing run inheritance across widgets and streaming canvas',
      (WidgetTester tester) async {
        // Mutation that must fail this test: reading effectiveCodeForeground
        // directly on CodeSpanNode, clobbering codeForeground in
        // _buildBlockQuote or _buildFootnoteDefinition, or hardcoding
        // paragraphStyleOverride: bodyStyle in _layoutList.
        final String fixture = _readGithubFixture(
          'look-inline-code-run-colour.md',
        );
        const String canvasDoc =
            '# H\n\n> Fast quote `fast_code`\n\n> - Quoted `list_code`\n> - Item 2\n\n```dart\nfenced()\n```\n';

        // Mode (a): explicit inlineCodeForeground & inlineCodeBackground.
        final MarkdownThemeData explicitTheme = const MarkdownThemeData.light()
            .copyWith(
              codeForeground: const Color(0xFF000000),
              inlineCodeForeground: const Color(0xFFAA1122),
              inlineCodeBackground: const Color(0xFFEEEEEE),
            );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MarkdownView(
                '$fixture\n\n> Fast quote `fast_code`\n\n```dart\nfenced()\n```\n',
                theme: explicitTheme,
                selectable: false,
              ),
            ),
          ),
        );
        await tester.pump();

        int explicitInlineCount = 0;
        for (final FastMarkdownText w in tester.widgetList<FastMarkdownText>(
          find.byType(FastMarkdownText),
        )) {
          for (final TextSpan leaf in _collectLeafTextSpans(w.textSpan)) {
            if (leaf.text == 'inline_code' || leaf.text == 'fast_code') {
              explicitInlineCount++;
              expect(leaf.style?.color, const Color(0xFFAA1122));
              expect(leaf.style?.backgroundColor, const Color(0xFFEEEEEE));
            } else if ((leaf.text ?? '').contains('fenced()')) {
              expect(leaf.style?.color, const Color(0xFF000000));
            }
          }
        }
        for (final RichText w in tester.widgetList<RichText>(
          _findRichTexts(),
        )) {
          for (final TextSpan leaf in _collectLeafTextSpans(w.text)) {
            if (leaf.text == 'inline_code' || leaf.text == 'fast_code') {
              explicitInlineCount++;
              expect(leaf.style?.color, const Color(0xFFAA1122));
              expect(leaf.style?.backgroundColor, const Color(0xFFEEEEEE));
            }
          }
        }
        expect(explicitInlineCount, 4);

        // Mode (b): inheritInlineCodeForeground: true.
        final MarkdownThemeData inheritTheme = const MarkdownThemeData.light()
            .copyWith(
              codeForeground: const Color(0xFF000000),
              blockquoteForeground: const Color(0xFF123456),
              footnoteForeground: const Color(0xFF654321),
              inheritInlineCodeForeground: true,
            );
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MarkdownView(
                '$fixture\n\n> Fast quote `fast_code`\n\n```dart\nfenced()\n```\n',
                theme: inheritTheme,
                selectable: false,
              ),
            ),
          ),
        );
        await tester.pump();

        final TextSpan fastQuoteCode = _findSpanContaining(tester, 'fast_code');
        expect(fastQuoteCode.style?.color, const Color(0xFF123456));
        final TextSpan fencedCode = _findSpanContaining(tester, 'fenced()');
        expect(fencedCode.style?.color, const Color(0xFF000000));

        // Check H6 muted inline code, container quote inline code, and footnote
        // inline code via their distinct ancestor/run context.
        final List<Color?> inlineCodeColors = <Color?>[];
        for (final FastMarkdownText w in tester.widgetList<FastMarkdownText>(
          find.byType(FastMarkdownText),
        )) {
          for (final TextSpan leaf in _collectLeafTextSpans(w.textSpan)) {
            if (leaf.text == 'inline_code') {
              inlineCodeColors.add(leaf.style?.color);
            }
          }
        }
        for (final RichText w in tester.widgetList<RichText>(
          _findRichTexts(),
        )) {
          for (final TextSpan leaf in _collectLeafTextSpans(w.text)) {
            if (leaf.text == 'inline_code') {
              inlineCodeColors.add(leaf.style?.color);
            }
          }
        }
        expect(inlineCodeColors, contains(inheritTheme.muted));
        expect(inlineCodeColors, contains(const Color(0xFF123456)));
        expect(inlineCodeColors, contains(const Color(0xFF654321)));

        // Streaming canvas parity: fast quote, quoted list, and fenced code.
        final StreamingMarkdownController stream =
            StreamingMarkdownController();
        stream.append(canvasDoc);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MarkdownView.streaming(
                controller: stream,
                theme: inheritTheme,
                selectable: false,
              ),
            ),
          ),
        );
        await tester.pump();
        expect(find.byType(MarkdownStreamingCanvasLeaf), findsOneWidget);
        expect(find.byType(SliverMarkdownDocument), findsNothing);
        final RenderMarkdownStreamingCanvas canvasBox = tester
            .renderObject<RenderMarkdownStreamingCanvas>(
              find.byType(MarkdownStreamingCanvasLeaf),
            );

        Color? canvasFastCodeColor;
        Color? canvasQuotedListCodeColor;
        Color? canvasFencedColor;
        for (final ({
              String plainText,
              InlineSpan? span,
              Offset offset,
              double width,
              int lineCount,
            })
            run
            in canvasBox.debugTextRuns) {
          for (final TextSpan leaf in _collectLeafTextSpans(run.span)) {
            if (leaf.text == 'fast_code') {
              canvasFastCodeColor = leaf.style?.color;
            } else if (leaf.text == 'list_code') {
              canvasQuotedListCodeColor = leaf.style?.color;
            } else if ((leaf.text ?? '').contains('fenced()')) {
              canvasFencedColor = leaf.style?.color;
            }
          }
        }
        expect(canvasFastCodeColor, const Color(0xFF123456));
        expect(canvasQuotedListCodeColor, const Color(0xFF123456));
        expect(canvasFencedColor, const Color(0xFF000000));
      },
    );

    testWidgets(
      'look-footnote-section-muted-gutter applies footnoteForeground, gutter width, TextAlign.end, and nested spacing',
      (WidgetTester tester) async {
        // Mutation that must fail this test: keeping width: 24.0, ignoring
        // footnoteForeground, or hardcoding 0.75 in _buildFootnoteDefinition.
        final String fixture = _readGithubFixture(
          'look-footnote-section-muted-gutter.md',
        );
        const MarkdownThemeData base = MarkdownThemeData.light();
        final MarkdownThemeData theme = base.copyWith(
          footnoteForeground: base.muted,
          blockMetrics: const MarkdownBlockMetrics(
            footnoteGutterWidth: 36.0,
            nestedBlockSpacingFactor: 1.5,
          ),
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MarkdownView(
                '$fixture\n\n    Second paragraph in note 2.\n',
                theme: theme,
                selectable: false,
              ),
            ),
          ),
        );
        await tester.pump();

        final Finder ordinalFinder = find.text('1.');
        final FastMarkdownText ordinal = tester.widget<FastMarkdownText>(
          ordinalFinder,
        );
        expect(ordinal.resolvedTextAlign, TextAlign.end);
        final SizedBox gutterBox = tester.widget<SizedBox>(
          find
              .ancestor(of: ordinalFinder, matching: find.byType(SizedBox))
              .first,
        );
        expect(gutterBox.width, 36.0);

        final TextSpan noteSpan = _findSpanContaining(
          tester,
          'First footnote note text.',
        );
        expect(noteSpan.style?.color, base.muted);

        // Multi-block footnote uses nestedBlockSpacingFactor (12.0 * 1.5 = 18.0).
        final Finder firstParaInNote2 = find.byWidgetPredicate(
          (Widget w) =>
              w is FastMarkdownText &&
              w.plainText.contains('Second footnote note text.'),
        );
        final MarkdownFlowPadding leadingPad = tester
            .widget<MarkdownFlowPadding>(
              find
                  .ancestor(
                    of: firstParaInNote2,
                    matching: find.byType(MarkdownFlowPadding),
                  )
                  .first,
            );
        expect(
          leadingPad.padding,
          EdgeInsets.only(bottom: theme.blockSpacing * 1.5),
        );
      },
    );

    testWidgets(
      'highlightStyle, minColumnWidth, streaming thematic break, and chrome metrics overrides apply',
      (WidgetTester tester) async {
        // Mutation that must fail this test: dropping highlightFill when
        // highlightStyle.inherit == false, ignoring minColumnWidth in
        // _buildTable, hardcoding height: 17.0 in _CanvasThematicBreakLayout,
        // or leaving audited chrome literals hardcoded.
        const MarkdownThemeData base = MarkdownThemeData.light();
        final TextStyle nonInheritingHighlight = base.resolveHighlightStyle(
          base.bodyTextStyle(),
        );
        expect(nonInheritingHighlight.backgroundColor, base.highlightFill);
        final MarkdownThemeData inheritFalseTheme = base.copyWith(
          highlightStyle: const TextStyle(
            inherit: false,
            fontSize: 14.0,
            color: Color(0xFF000000),
          ),
        );
        final TextStyle resolvedInheritFalse = inheritFalseTheme
            .resolveHighlightStyle(inheritFalseTheme.bodyTextStyle());
        expect(resolvedInheritFalse.backgroundColor, base.highlightFill);
        expect(resolvedInheritFalse.color, const Color(0xFF000000));

        final MarkdownThemeData customTheme = base.copyWith(
          tableBorder: const Color(0xFF770099),
          highlightStyle: const TextStyle(
            color: Color(0xFF112233),
            fontWeight: FontWeight.w600,
          ),
          blockMetrics: const MarkdownBlockMetrics(
            thematicBreakVerticalPadding: 20.0,
            thematicBreakThickness: 4.0,
          ),
          tableMetrics: const MarkdownTableMetrics(
            minColumnWidth: 120.0,
            borderWidth: 3.0,
          ),
          chromeMetrics: const MarkdownChromeMetrics(
            cardBorderRadius: 14.0,
            kbdBorderRadius: 9.0,
            detailsChevronWidth: 28.0,
            imagePlaceholderPaddingHorizontal: 22.0,
          ),
        );

        const String doc = '''
==fast mark==

<mark>html mark</mark>

| a | b |
| - | - |
| 1 | 2 |

<kbd>Cmd</kbd>

<details><summary>More</summary>

Body

</details>

![Blocked](https://example.com/blocked.png)
''';

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MarkdownView(
                doc,
                theme: customTheme,
                selectable: false,
                delegates: const MarkdownBuilderDelegates(
                  imagePolicy: MarkdownImagePolicy.block,
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        final TextSpan fastMark = _findSpanContaining(tester, 'fast mark');
        expect(fastMark.style?.color, const Color(0xFF112233));
        expect(fastMark.style?.fontWeight, FontWeight.w600);
        expect(fastMark.style?.backgroundColor, base.highlightFill);

        final TextSpan htmlMark = _findSpanContaining(tester, 'html mark');
        expect(htmlMark.style?.color, const Color(0xFF112233));
        expect(htmlMark.style?.fontWeight, FontWeight.w600);

        // Table minColumnWidth: 120.0 applies to 2-column widget table (>= 240).
        final Size widgetTableSize = tester.getSize(find.byType(MarkdownTable));
        expect(widgetTableSize.width, greaterThanOrEqualTo(240.0));

        // Chrome overrides: details chevron width = 28.0.
        final SizedBox chevronBox = tester.widget<SizedBox>(
          find
              .ancestor(of: find.text('▸'), matching: find.byType(SizedBox))
              .first,
        );
        expect(chevronBox.width, 28.0);

        // Chrome overrides: kbd border radius = 9.0.
        final Container kbdContainer = tester.widget<Container>(
          find
              .ancestor(of: find.text('Cmd'), matching: find.byType(Container))
              .first,
        );
        expect(
          (kbdContainer.decoration! as BoxDecoration).borderRadius,
          BorderRadius.circular(9.0),
        );

        // Chrome overrides: image placeholder horizontal padding = 22.0.
        final Container placeholderContainer = tester.widget<Container>(
          find
              .ancestor(
                of: find.text('Blocked'),
                matching: find.byType(Container),
              )
              .first,
        );
        expect(
          placeholderContainer.padding,
          const EdgeInsets.symmetric(horizontal: 22.0, vertical: 10.0),
        );

        // Streaming canvas: custom thematic break height (20*2 + 4 = 44),
        // custom table minColumnWidth (120 * 2 = 240), and tableBorderStrokePaint.
        final StreamingMarkdownController stream =
            StreamingMarkdownController();
        stream.append(
          '==stream mark==\n\n---\n\n| a | b |\n| - | - |\n| 1 | 2 |\n',
        );
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MarkdownView.streaming(
                controller: stream,
                theme: customTheme,
                selectable: false,
              ),
            ),
          ),
        );
        await tester.pump();
        expect(find.byType(MarkdownStreamingCanvasLeaf), findsOneWidget);
        final RenderMarkdownStreamingCanvas canvasBox = tester
            .renderObject<RenderMarkdownStreamingCanvas>(
              find.byType(MarkdownStreamingCanvasLeaf),
            );
        final _RecordingCanvas rec = _recordRenderBoxPaint(canvasBox);

        // Streaming canvas highlightStyle check.
        final List<TextSpan> streamMarkSpans = _collectLeafTextSpans(
          canvasBox.debugTextRuns.first.span,
        );
        expect(streamMarkSpans.single.style?.color, const Color(0xFF112233));
        expect(streamMarkSpans.single.style?.fontWeight, FontWeight.w600);
        expect(
          streamMarkSpans.single.style?.backgroundColor,
          base.highlightFill,
        );

        // Custom thematic break rect has height == 4.0.
        final Iterable<_RecordedDrawRect> ruleRects = rec.rects.where(
          (_RecordedDrawRect r) =>
              r.style == PaintingStyle.fill &&
              (r.rect.height - 4.0).abs() < 1e-6,
        );
        expect(ruleRects, isNotEmpty);

        // Custom table border stroke uses tableBorder (0xFF770099) at 3.0px
        // and outer width >= 240.0 (2 * 120.0 - 3.0 = 237.0 stroke box).
        final Iterable<_RecordedDrawRect> tableBorderRects = rec.rects.where(
          (_RecordedDrawRect r) =>
              r.style == PaintingStyle.stroke &&
              r.color.toARGB32() == const Color(0xFF770099).toARGB32(),
        );
        expect(tableBorderRects, hasLength(1));
        expect(tableBorderRects.single.strokeWidth, 3.0);
        expect(tableBorderRects.single.rect.width, greaterThanOrEqualTo(237.0));
      },
    );

    test('toCss emits tokens, prefers-color-scheme dark block, logical properties, inheritance, and escapes XSS', () {
      // Mutation that must fail this test: omitting
      // @media (prefers-color-scheme: dark), hardcoding font-weight: 700,
      // failing to escape </style><script> in fontFamily, omitting color on
      // code, emitting foreground instead of inherit for inherited inline
      // code, or writing inherit as the marked text colour.
      const MarkdownThemeData light = MarkdownThemeData.light(
        headingFontWeight: FontWeight.w600,
        inheritInlineCodeForeground: true,
      );
      final MarkdownThemeData dark = const MarkdownThemeData.dark(
        inlineCodeForeground: Color(0xFFFF0000),
      );

      final String singleCss = light.toCss();
      expect(singleCss, contains('color-scheme: light;'));
      expect(singleCss, isNot(contains('@media (prefers-color-scheme: dark)')));
      expect(singleCss, contains('font-weight: 600;'));
      expect(singleCss, contains('--md-inline-code-fg: inherit;'));
      expect(singleCss, contains('--md-highlight-fg: var(--md-fg);'));
      expect(singleCss, contains('color: var(--md-inline-code-fg);'));
      expect(singleCss, contains('color: var(--md-code-fg);'));
      expect(singleCss, contains('border-inline-start:'));
      expect(singleCss, contains('padding-inline-start:'));
      expect(singleCss, contains('margin-inline-start:'));
      expect(singleCss, contains('border-start-end-radius:'));
      expect(
        singleCss,
        contains('th[align="left"], td[align="left"] { text-align: left; }'),
      );
      expect(
        singleCss,
        contains(
          'th[align="center"], td[align="center"] { text-align: center; }',
        ),
      );
      expect(
        singleCss,
        contains('th[align="right"], td[align="right"] { text-align: right; }'),
      );
      expect(singleCss, contains('[align="left"] { text-align: left; }'));
      expect(singleCss, contains('[align="center"] { text-align: center; }'));
      expect(singleCss, contains('[align="right"] { text-align: right; }'));
      expect(
        singleCss.indexOf('th[align="left"], td[align="left"]'),
        greaterThan(singleCss.lastIndexOf('text-align: start;')),
      );
      for (final String kind in const <String>[
        'note',
        'tip',
        'important',
        'warning',
        'caution',
      ]) {
        expect(singleCss, contains('.markdown-alert-$kind'));
        expect(singleCss, contains('--md-alert-$kind-border:'));
      }

      final String dualCss = light.toCss(dark: dark);
      expect(dualCss, contains('color-scheme: light dark;'));
      expect(dualCss, contains('@media (prefers-color-scheme: dark)'));
      expect(dualCss, contains('--md-inline-code-fg: inherit;'));
      expect(dualCss, contains('--md-inline-code-fg: #ff0000;'));

      // XSS & CSS-injection escaping in fontFamily and codeFontFamily.
      const MarkdownThemeData hostile = MarkdownThemeData.light(
        fontFamily: '</style><script>alert(1)</script>"; } body { background: url(javascript:1)',
        codeFontFamily: 'Mono</style>\\"\n\rFont',
      );
      final String safeCss = hostile.toCss();
      expect(safeCss, isNot(contains('</style>')));
      expect(safeCss, isNot(contains('<script>')));
      expect(safeCss, contains(r'\3c /style\3e \3c script\3e '));
      expect(safeCss, contains(r'\"'));
    });

    test('toCss marks text in the root text colour unless highlightStyle '
        'sets one', () {
      // Mutation: keep inherit as the default --md-highlight-fg (red: a mark
      // inside a quote would take the quote's colour in a browser). Mutation:
      // ignore highlightStyle.color (red on the hex case).
      final String lightCss = const MarkdownThemeData.light().toCss();
      expect(lightCss, contains('--md-highlight-fg: var(--md-fg);'));
      expect(lightCss, contains('color: var(--md-highlight-fg);'));
      final String dualCss = const MarkdownThemeData.light().toCss(
        dark: const MarkdownThemeData.dark(),
      );
      expect(
        RegExp(r'--md-highlight-fg: var\(--md-fg\);').allMatches(dualCss),
        hasLength(2),
      );
      final String styledCss = const MarkdownThemeData.light(
        highlightStyle: TextStyle(color: Color(0xFF7C3AED)),
      ).toCss();
      expect(styledCss, contains('--md-highlight-fg: #7c3aed;'));
      expect(styledCss, isNot(contains('--md-highlight-fg: var(--md-fg);')));
    });

    test(
      'toCss writes the values it shares with the view from the same owner',
      () {
        // Mutations that must fail this test: writing the bracket rule on
        // `.footnote-ref a`; writing the inline-code rule as `code {` alone;
        // writing a literal weight for `dt` while the shared constant changes;
        // keeping only the caption's `margin-top` (a caption that leads its
        // figure takes a gap above it and none below).
        const MarkdownThemeData theme = MarkdownThemeData.light(
          listMetrics: MarkdownListMetrics(
            unorderedMarkerWidth: 20.0,
            orderedMarkerMinWidth: 30.0,
            markerGap: 5.0,
          ),
        );
        final String css = theme.toCss();

        final List<String> bracketRules = css
            .split('\n')
            .where((String line) => line.contains('[data-footnote-ref]'))
            .toList();
        expect(bracketRules, <String>[
          '[data-footnote-ref]::before { content: "["; }',
          '[data-footnote-ref]::after { content: "]"; }',
        ]);
        expect(
          RegExp(r'\.footnote-ref[^{]*::(before|after)').hasMatch(css),
          isFalse,
          reason: 'the brackets go on the reference link only',
        );

        expect(_cssSelectorsNaming(css, 'samp'), <String>[
          'code, tt, samp',
        ], reason: '<samp> takes the inline-code rule');
        final List<String> inlineCode = _cssRuleBody(css, 'code, tt, samp');
        expect(
          inlineCode.where((String d) => d.startsWith('font-family: ')),
          hasLength(1),
        );
        expect(inlineCode, contains('color: var(--md-inline-code-fg);'));
        expect(
          inlineCode.where((String d) => d.startsWith('padding')),
          isEmpty,
          reason: 'a run background cannot be padded',
        );

        expect(
          _cssRuleBody(css, 'ul'),
          contains('padding-inline-start: 25px;'),
          reason: 'unorderedMarkerWidth + markerGap',
        );
        expect(
          _cssRuleBody(css, 'ol'),
          contains('padding-inline-start: 35px;'),
          reason: 'orderedMarkerMinWidth + markerGap',
        );
        final MarkdownThemeData base = MarkdownThemeData.fromColorScheme(
          const ColorScheme.light(),
        );
        final String scaledCss = base
            .copyWith(
              fontSize: 32.0,
              blockMetrics: base.blockMetrics.copyWith(floatGap: 7.0),
              listMetrics: base.listMetrics.copyWith(
                scaleWithFontSize: true,
                unorderedMarkerWidth: 18.0,
                orderedMarkerMinWidth: 24.0,
                markerGap: 6.0,
              ),
            )
            .toCss();
        expect(
          _cssRuleBody(scaledCss, 'ul'),
          contains('padding-inline-start: 48px;'),
          reason: 'the bullet box and gap scale with the font, as in the view',
        );
        expect(
          _cssRuleBody(scaledCss, 'ol'),
          contains('padding-inline-start: 60px;'),
          reason: 'the number box and gap scale with the font, as in the view',
        );
        expect(
          scaledCss,
          contains('img[align="right"] { padding-left: 7px; }'),
          reason: 'a floated image keeps the theme\'s own gap',
        );
        expect(
          scaledCss,
          contains('img[align="left"] { padding-right: 7px; }'),
        );
        expect(_cssSelectorsNaming(css, 'ul'), <String>['ul']);
        expect(_cssSelectorsNaming(css, 'ol'), <String>['ol']);

        expect(_cssRuleBody(css, 'dt'), <String>[
          'font-weight: ${definitionTermFontWeight.value};',
        ]);
        expect(
          _cssRuleBody(css, '.footnote-ref'),
          contains('font-weight: ${footnoteRefFontWeight.value};'),
        );
        expect(
          _cssRuleBody(css, '.markdown-alert-title'),
          contains('font-weight: ${alertTitleFontWeight.value};'),
        );
        expect(
          _cssRuleBody(css, 'thead th'),
          contains('font-weight: ${tableHeaderFontWeight.value};'),
        );
        expect(
          _cssRuleBody(css, 'tbody td'),
          contains('font-weight: ${bodyRunFontWeight.value};'),
        );

        // The caption gap sits on each side the caption meets content.
        final String captionCss = const MarkdownThemeData.light(
          chromeMetrics: MarkdownChromeMetrics(figureCaptionTopSpacing: 10.0),
        ).toCss();
        expect(
          _cssRuleBody(captionCss, 'figcaption:not(:first-child)'),
          <String>['margin-top: 10px;'],
        );
        expect(
          _cssRuleBody(captionCss, 'figcaption:not(:last-child)'),
          <String>['margin-bottom: 10px;'],
        );
        expect(
          _cssRuleBody(
            captionCss,
            'figcaption',
          ).where((String d) => d.startsWith('margin')),
          isEmpty,
          reason: 'the caption carries no margin on a side with no content',
        );
      },
    );

    test('toCss emits no max-width on table cells while keeping table overflow rules', () {
      // Mutation that must fail this test: restoring a max-width declaration
      // on `thead th` or `tbody td` in MarkdownThemeData.toCss.
      final List<String> stylesheets = <String>[
        const MarkdownThemeData.light().toCss(),
        const MarkdownThemeData.light().toCss(
          dark: const MarkdownThemeData.dark(),
        ),
      ];

      for (final String css in stylesheets) {
        final List<String> tableRule = _cssRuleBody(css, 'table');
        expect(tableRule, contains('display: block;'));
        expect(tableRule, contains('width: max-content;'));
        expect(tableRule, contains('max-width: 100%;'));
        expect(tableRule, contains('overflow-x: auto;'));

        const List<String> cellSelectors = <String>['thead th', 'tbody td'];
        for (final String cellSelector in cellSelectors) {
          final List<String> cellRule = _cssRuleBody(css, cellSelector);
          expect(cellRule, contains('min-width: 24px;'));
          expect(
            cellRule.where((String d) => d.startsWith('max-width:')),
            isEmpty,
            reason: '$cellSelector must not emit a max-width cap',
          );
        }
      }
    });

    test('toCss emits --md-image-bg in light and dark blocks and img content-box rule', () {
      // Mutations that must fail this test:
      // - omitting --md-image-bg from _writeCssColorVars;
      // - omitting box-sizing: content-box from the img rule;
      // - writing max-height, aspect-ratio, or background on img.
      const MarkdownThemeData lightDefault = MarkdownThemeData.light();
      const MarkdownThemeData darkDefault = MarkdownThemeData.dark();
      final String defaultDualCss = lightDefault.toCss(dark: darkDefault);
      expect(defaultDualCss, contains('  --md-image-bg: #f1f5f9;'));
      expect(defaultDualCss, contains('    --md-image-bg: #1e293b;'));

      const MarkdownThemeData lightCustom = MarkdownThemeData.light(
        imageBackground: Color(0xFF123456),
      );
      const MarkdownThemeData darkCustom = MarkdownThemeData.dark(
        imageBackground: Color(0xFF654321),
      );
      final String customDualCss = lightCustom.toCss(dark: darkCustom);
      expect(customDualCss, contains('  --md-image-bg: #123456;'));
      expect(customDualCss, contains('    --md-image-bg: #654321;'));

      expect(
        customDualCss,
        contains(
          'img { max-width: 100%; height: auto; box-sizing: content-box; }',
        ),
      );
      final List<String> imgRule = _cssRuleBody(customDualCss, 'img');
      expect(imgRule, <String>[
        'max-width: 100%;',
        'height: auto;',
        'box-sizing: content-box;',
      ]);
      expect(
        imgRule.where(
          (String d) =>
              d.startsWith('max-height:') ||
              d.startsWith('aspect-ratio:') ||
              d.startsWith('background'),
        ),
        isEmpty,
      );
    });
  });

  group('float export CSS', () {
    // Mutations: drop `img[align="right"]`, drop `img[align="left"]`, or drop
    // `body::after, .markdown-body::after` / `clear: both;` from `toCss()`.
    test('toCss writes float image padding rules and root clearfix', () {
      expect(defaultFloatGap, 20.0);
      final String css = const MarkdownThemeData.light().toCss();
      expect(css, contains('img[align="right"] { padding-left: 20px; }'));
      expect(css, contains('img[align="left"] { padding-right: 20px; }'));
      expect(
        css,
        contains(
          'body::after, .markdown-body::after {\n'
          '  display: table;\n'
          '  clear: both;\n'
          '  content: "";\n'
          '}',
        ),
      );
    });
  });

  group('blockquote edge CSS', () {
    // Mutation: omit the two `:has` rules from `toCss()` -> neither rule is
    // in the stylesheet.
    test('toCss leaves the padding at an edge to a directly nested first or '
        'last blockquote', () {
      final String css = const MarkdownThemeData.light().toCss();
      expect(
        _cssRuleBody(css, 'blockquote:has(> blockquote:first-child)'),
        <String>['padding-top: 0;'],
      );
      expect(
        _cssRuleBody(css, 'blockquote:has(> blockquote:last-child)'),
        <String>['padding-bottom: 0;'],
      );
    });
  });
}

/// The declarations of the `toCss` rule whose selector is exactly [selector],
/// written on one line (`sel { a; b; }`) or over several.
List<String> _cssRuleBody(String css, String selector) {
  final List<String> lines = css.split('\n');
  for (int i = 0; i < lines.length; i++) {
    final String line = lines[i];
    if (line == '$selector {') {
      return <String>[
        for (int j = i + 1; j < lines.length && lines[j] != '}'; j++)
          lines[j].trim(),
      ];
    }
    final String onePrefix = '$selector { ';
    if (line.startsWith(onePrefix) && line.endsWith(' }')) {
      return <String>[
        for (final String d
            in line
                .substring(onePrefix.length, line.length - 2)
                .split(';')
                .map((String d) => d.trim())
                .where((String d) => d.isNotEmpty))
          '$d;',
      ];
    }
  }
  fail('no "$selector" rule in the stylesheet');
}

/// The selectors of every `toCss` rule whose selector list names [element].
List<String> _cssSelectorsNaming(String css, String element) => <String>[
  for (final String line in css.split('\n'))
    if (line.contains('{') &&
        line
            .substring(0, line.indexOf('{'))
            .split(',')
            .map((String s) => s.trim())
            .contains(element))
      line.substring(0, line.indexOf('{')).trim(),
];
