import 'dart:math' as math;
import 'dart:typed_data' show Float32List, Float64List, Int32List;
import 'dart:ui'
    as ui
    show
        BlendMode,
        BoxHeightStyle,
        BoxWidthStyle,
        Canvas,
        ClipOp,
        Color,
        Image,
        LineMetrics,
        Offset,
        Paint,
        Paragraph,
        Path,
        Picture,
        PointMode,
        RRect,
        RSTransform,
        RSuperellipse,
        Rect,
        TextBox,
        Vertices;

import 'package:flutter/foundation.dart'
    show immutable, listEquals, visibleForTesting;
import 'package:flutter/painting.dart'
    show TextAffinity, TextPosition, TextScaler, TextSelection;

import 'text_layout.dart' show MarkdownTextLayout, lineIndexForBox;

/// Maximum number of [ShiftedRun] entries per paragraph that receive vertical
/// shift geometry. Runs at index `>= maxShiftedRunsPerParagraph` remain at the
/// baseline with zero geometry work.
const int maxShiftedRunsPerParagraph = 1024;

/// Number of [ShiftedRun] entries processed by [ShiftedRunGeometry.compute] in
/// assert-enabled builds since the last [debugResetShiftedRunGeometryCount]
/// call.
@visibleForTesting
int debugShiftedRunGeometryCount = 0;

/// Resets [debugShiftedRunGeometryCount] to `0`.
@visibleForTesting
void debugResetShiftedRunGeometryCount() {
  debugShiftedRunGeometryCount = 0;
}

/// A disjoint UTF-16 range within a paragraph that paints shifted vertically by
/// `dy = factor * textScaler.scale(baseFontSize)` (plus any nested script terms
/// in [extraTerms]) without altering line layout or line height.
@immutable
final class ShiftedRun {
  /// Creates a [ShiftedRun].
  const ShiftedRun({
    required this.start,
    required this.end,
    required this.factor,
    required this.baseFontSize,
    this.extraTerms,
  }) : assert(start >= 0),
       assert(end >= start);

  /// Inclusive UTF-16 start offset in paragraph layout text.
  final int start;

  /// Exclusive UTF-16 end offset in paragraph layout text.
  final int end;

  /// Vertical shift multiplier applied to `textScaler.scale(baseFontSize)`.
  /// Negative values shift upward (superscripts, footnote references); positive
  /// values shift downward (subscripts).
  final double factor;

  /// Unscaled base font size for the outermost shift level.
  final double baseFontSize;

  /// Additional `(factor, baseFontSize)` terms for nested script levels, or
  /// `null` for an unnested run.
  final List<(double factor, double baseFontSize)>? extraTerms;

  /// Resolves the total vertical shift in logical pixels under [scaler].
  double resolveDy(TextScaler scaler) {
    double dy = factor * scaler.scale(baseFontSize);
    final List<(double factor, double baseFontSize)>? extra = extraTerms;
    if (extra != null) {
      for (final (double termFactor, double termBaseFontSize) in extra) {
        dy += termFactor * scaler.scale(termBaseFontSize);
      }
    }
    return dy;
  }

  /// Resolves the scaled base font size of the innermost shift level under
  /// [scaler], bounding vertical paint inflation for overhangs and
  /// diacritics.
  double resolveScaledBaseFontSize(TextScaler scaler) {
    final List<(double factor, double baseFontSize)>? extra = extraTerms;
    final double innermostBase = (extra != null && extra.isNotEmpty)
        ? extra.last.$2
        : baseFontSize;
    return scaler.scale(innermostBase);
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }
    return other is ShiftedRun &&
        other.start == start &&
        other.end == end &&
        other.factor == factor &&
        other.baseFontSize == baseFontSize &&
        listEquals(other.extraTerms, extraTerms);
  }

  @override
  int get hashCode => Object.hash(
    start,
    end,
    factor,
    baseFontSize,
    extraTerms == null ? null : Object.hashAll(extraTerms!),
  );

  @override
  String toString() =>
      'ShiftedRun($start..$end, factor: $factor, baseFontSize: $baseFontSize'
      '${extraTerms == null ? '' : ', extraTerms: $extraTerms'})';
}

/// One merged shifted paint and hit-test region on a single paragraph line.
@immutable
final class ShiftedRegion {
  /// Creates a [ShiftedRegion].
  const ShiftedRegion({
    required this.lineIndex,
    required this.dy,
    required this.sourceRect,
    required this.shiftedRect,
    required this.tightShiftedRect,
  });

  /// Zero-based line index in `layout.lineMetrics`.
  final int lineIndex;

  /// Vertical translation in logical pixels applied when painting this region.
  final double dy;

  /// Inflated unshifted source rectangle in paragraph-text coordinates.
  final ui.Rect sourceRect;

  /// Paint clip rectangle (`sourceRect.translate(0.0, dy)`) in paragraph-text
  /// coordinates.
  final ui.Rect shiftedRect;

  /// Un-inflated tight glyph rectangle translated by `(0.0, dy)` in
  /// paragraph-text coordinates, used for hit testing and pointer unshifting.
  final ui.Rect tightShiftedRect;
}

/// Post-layout shifted-run paint regions and Pass-1 scissor clips for a
/// paragraph.
@immutable
final class ShiftedRunGeometry {
  const ShiftedRunGeometry._({
    required this.regions,
    required this.unshiftedClips,
  });

  /// Empty geometry with no shifted regions.
  static const ShiftedRunGeometry empty = ShiftedRunGeometry._(
    regions: <ShiftedRegion>[],
    unshiftedClips: <ui.Rect>[],
  );

  /// Merged shifted regions painted in Pass 2.
  final List<ShiftedRegion> regions;

  /// Axis-aligned scissor rectangles covering unshifted text painted in Pass 1.
  final List<ui.Rect> unshiftedClips;

  /// Whether there are no shifted regions to paint or hit-test.
  bool get isEmpty => regions.isEmpty;

  /// Whether at least one shifted region is active.
  bool get isNotEmpty => regions.isNotEmpty;

  /// Computes shifted regions and Pass-1 scissor clips for up to
  /// [maxShiftedRunsPerParagraph] runs in [runs] over [layout].
  factory ShiftedRunGeometry.compute(
    MarkdownTextLayout layout,
    List<ShiftedRun> runs,
  ) {
    if (runs.isEmpty) {
      return empty;
    }
    final List<ui.LineMetrics> lines = layout.lineMetrics;
    if (lines.isEmpty) {
      return empty;
    }
    final int textLength = layout.textLength;
    if (textLength <= 0) {
      return empty;
    }

    final int lineCount = lines.length;
    final List<double> lineTops = List<double>.filled(lineCount, 0.0);
    final List<double> lineBottoms = List<double>.filled(lineCount, 0.0);
    double minLineLeft = 0.0;
    double maxLineRight = 0.0;
    double maxLineHeight = 0.0;
    for (int l = 0; l < lineCount; l++) {
      final ui.LineMetrics lm = lines[l];
      final double top = lm.baseline - lm.ascent;
      final double bottom = top + lm.height;
      lineTops[l] = top;
      lineBottoms[l] = bottom;
      if (lm.left < minLineLeft) {
        minLineLeft = lm.left;
      }
      final double right = lm.left + lm.width;
      if (right > maxLineRight) {
        maxLineRight = right;
      }
      if (lm.height > maxLineHeight) {
        maxLineHeight = lm.height;
      }
    }

    final TextScaler scaler = layout.textScaler;
    final int limit = math.min(runs.length, maxShiftedRunsPerParagraph);
    final List<List<_RawShiftedBox>?> byLine =
        List<List<_RawShiftedBox>?>.filled(lineCount, null);
    bool anyBox = false;

    for (int i = 0; i < limit; i++) {
      assert(() {
        debugShiftedRunGeometryCount++;
        return true;
      }());
      final ShiftedRun run = runs[i];
      final int start = run.start;
      final int end = math.min(run.end, textLength);
      if (start >= end) {
        continue;
      }
      final double dy = run.resolveDy(scaler);
      if (dy == 0.0) {
        continue;
      }
      final List<ui.TextBox> boxes = layout.boxesForRange(
        start,
        end,
        boxHeightStyle: ui.BoxHeightStyle.tight,
      );
      if (boxes.isEmpty) {
        continue;
      }
      final double scaledBaseFont = run.resolveScaledBaseFontSize(scaler);
      for (final ui.TextBox box in boxes) {
        if (box.right <= box.left) {
          continue;
        }
        final int lineIndex = lineIndexForBox(
          lines,
          box,
          lineTops: lineTops,
          lineBottoms: lineBottoms,
        );
        final double boxHeight = box.bottom - box.top;
        final double runScaledFont = boxHeight > 0.0
            ? math.min(boxHeight, scaledBaseFont)
            : scaledBaseFont;
        final double inflate = 0.25 * runScaledFont;
        double srcTop = box.top - inflate;
        double srcBottom = box.bottom + inflate;
        if (lineIndex > 0 && srcTop < lineTops[lineIndex]) {
          srcTop = math.min(box.top, lineTops[lineIndex]);
        }
        if (lineIndex + 1 < lineCount && srcBottom > lineBottoms[lineIndex]) {
          srcBottom = math.max(box.bottom, lineBottoms[lineIndex]);
        }
        final ui.Rect sourceRect = ui.Rect.fromLTRB(
          box.left,
          srcTop,
          box.right,
          srcBottom,
        );
        final ui.Rect tightRect = ui.Rect.fromLTRB(
          box.left,
          box.top,
          box.right,
          box.bottom,
        );
        (byLine[lineIndex] ??= <_RawShiftedBox>[]).add(
          _RawShiftedBox(dy: dy, sourceRect: sourceRect, tightRect: tightRect),
        );
        anyBox = true;
      }
    }

    if (!anyBox) {
      return empty;
    }

    final List<ShiftedRegion> regions = <ShiftedRegion>[];
    final List<List<ShiftedRegion>?> regionsByLine =
        List<List<ShiftedRegion>?>.filled(lineCount, null);

    for (int l = 0; l < lineCount; l++) {
      final List<_RawShiftedBox>? lineBoxes = byLine[l];
      if (lineBoxes == null || lineBoxes.isEmpty) {
        continue;
      }
      lineBoxes.sort((_RawShiftedBox a, _RawShiftedBox b) {
        final int byLeft = a.sourceRect.left.compareTo(b.sourceRect.left);
        return byLeft != 0
            ? byLeft
            : a.sourceRect.right.compareTo(b.sourceRect.right);
      });
      final List<ShiftedRegion> lineRegions = <ShiftedRegion>[];
      double curDy = lineBoxes.first.dy;
      ui.Rect curSource = lineBoxes.first.sourceRect;
      ui.Rect curTight = lineBoxes.first.tightRect;
      for (int k = 1; k < lineBoxes.length; k++) {
        final _RawShiftedBox next = lineBoxes[k];
        if ((next.dy - curDy).abs() <= 1e-4 &&
            next.sourceRect.left <= curSource.right + 0.5) {
          curSource = curSource.expandToInclude(next.sourceRect);
          curTight = curTight.expandToInclude(next.tightRect);
        } else {
          final ShiftedRegion region = ShiftedRegion(
            lineIndex: l,
            dy: curDy,
            sourceRect: curSource,
            shiftedRect: curSource.translate(0.0, curDy),
            tightShiftedRect: curTight.translate(0.0, curDy),
          );
          lineRegions.add(region);
          regions.add(region);
          curDy = next.dy;
          curSource = next.sourceRect;
          curTight = next.tightRect;
        }
      }
      final ShiftedRegion lastRegion = ShiftedRegion(
        lineIndex: l,
        dy: curDy,
        sourceRect: curSource,
        shiftedRect: curSource.translate(0.0, curDy),
        tightShiftedRect: curTight.translate(0.0, curDy),
      );
      lineRegions.add(lastRegion);
      regions.add(lastRegion);
      regionsByLine[l] = lineRegions;
    }

    final double pad = math.max(64.0, maxLineHeight * 2.0);
    final double wideLeft = minLineLeft - pad;
    final double wideRight = maxLineRight + pad;
    final List<double> bandTop = List<double>.filled(lineCount, 0.0);
    final List<double> bandBottom = List<double>.filled(lineCount, 0.0);
    bandTop[0] = math.min(0.0, lineTops[0]) - pad;
    for (int l = 1; l < lineCount; l++) {
      final double mid = (lineBottoms[l - 1] + lineTops[l]) * 0.5;
      bandTop[l] = mid;
      bandBottom[l - 1] = mid;
    }
    bandBottom[lineCount - 1] = lineBottoms[lineCount - 1] + pad;

    final List<ui.Rect> unshiftedClips = <ui.Rect>[];
    int l = 0;
    while (l < lineCount) {
      final List<ShiftedRegion>? lineRegions = regionsByLine[l];
      if (lineRegions == null || lineRegions.isEmpty) {
        int endLine = l;
        while (endLine + 1 < lineCount && regionsByLine[endLine + 1] == null) {
          endLine++;
        }
        unshiftedClips.add(
          ui.Rect.fromLTRB(
            wideLeft,
            bandTop[l],
            wideRight,
            bandBottom[endLine],
          ),
        );
        l = endLine + 1;
        continue;
      }

      // Union overlapping or touching horizontal exclusion intervals on this
      // line so every Pass-1 clip is a clean non-overlapping scissor rect.
      final List<(double, double)> exclusions = <(double, double)>[];
      for (final ShiftedRegion region in lineRegions) {
        final double left = region.sourceRect.left;
        final double right = region.sourceRect.right;
        if (exclusions.isEmpty || left > exclusions.last.$2) {
          exclusions.add((left, right));
        } else if (right > exclusions.last.$2) {
          exclusions[exclusions.length - 1] = (exclusions.last.$1, right);
        }
      }
      final double y0 = bandTop[l];
      final double y1 = bandBottom[l];
      if (exclusions.first.$1 > wideLeft) {
        unshiftedClips.add(
          ui.Rect.fromLTRB(wideLeft, y0, exclusions.first.$1, y1),
        );
      }
      for (int k = 0; k < exclusions.length - 1; k++) {
        if (exclusions[k + 1].$1 > exclusions[k].$2) {
          unshiftedClips.add(
            ui.Rect.fromLTRB(exclusions[k].$2, y0, exclusions[k + 1].$1, y1),
          );
        }
      }
      if (wideRight > exclusions.last.$2) {
        unshiftedClips.add(
          ui.Rect.fromLTRB(exclusions.last.$2, y0, wideRight, y1),
        );
      }
      l++;
    }

    return ShiftedRunGeometry._(
      regions: List<ShiftedRegion>.unmodifiable(regions),
      unshiftedClips: List<ui.Rect>.unmodifiable(unshiftedClips),
    );
  }
}

final class _RawShiftedBox {
  const _RawShiftedBox({
    required this.dy,
    required this.sourceRect,
    required this.tightRect,
  });

  final double dy;
  final ui.Rect sourceRect;
  final ui.Rect tightRect;
}

/// Paints paragraph text using two-pass rectangular scissor clipping and
/// vertical translation when [geometry] contains shifted regions, or invokes
/// [drawText] directly once when [geometry] is `null` or empty.
void paintParagraphText(
  ui.Canvas canvas,
  ui.Offset offset,
  void Function(ui.Canvas canvas, ui.Offset offset) drawText,
  ShiftedRunGeometry? geometry,
) {
  if (geometry == null || geometry.regions.isEmpty) {
    drawText(canvas, offset);
    return;
  }
  for (final ui.Rect clip in geometry.unshiftedClips) {
    if (clip.isEmpty) {
      continue;
    }
    canvas.save();
    canvas.clipRect(clip.shift(offset), doAntiAlias: false);
    drawText(canvas, offset);
    canvas.restore();
  }
  for (final ShiftedRegion region in geometry.regions) {
    if (region.shiftedRect.isEmpty) {
      continue;
    }
    canvas.save();
    canvas.clipRect(region.shiftedRect.shift(offset), doAntiAlias: false);
    drawText(canvas, offset.translate(0.0, region.dy));
    canvas.restore();
  }
}

/// [ui.Canvas] wrapper that forwards every operation unchanged to its inner
/// canvas except [drawParagraph], which routes through [paintParagraphText]
/// using the supplied [ShiftedRunGeometry].
final class ShiftedRunCanvas implements ui.Canvas {
  /// Creates a [ShiftedRunCanvas] wrapping [_inner] with [_geometry].
  ShiftedRunCanvas(this._inner, this._geometry);

  final ui.Canvas _inner;
  final ShiftedRunGeometry _geometry;

  @override
  void save() => _inner.save();

  @override
  void saveLayer(ui.Rect? bounds, ui.Paint paint) =>
      _inner.saveLayer(bounds, paint);

  @override
  void restore() => _inner.restore();

  @override
  void restoreToCount(int count) => _inner.restoreToCount(count);

  @override
  int getSaveCount() => _inner.getSaveCount();

  @override
  void translate(double dx, double dy) => _inner.translate(dx, dy);

  @override
  void scale(double sx, [double? sy]) => _inner.scale(sx, sy);

  @override
  void rotate(double radians) => _inner.rotate(radians);

  @override
  void skew(double sx, double sy) => _inner.skew(sx, sy);

  @override
  void transform(Float64List matrix4) => _inner.transform(matrix4);

  @override
  Float64List getTransform() => _inner.getTransform();

  @override
  void clipRect(
    ui.Rect rect, {
    ui.ClipOp clipOp = ui.ClipOp.intersect,
    bool doAntiAlias = true,
  }) => _inner.clipRect(rect, clipOp: clipOp, doAntiAlias: doAntiAlias);

  @override
  void clipRRect(ui.RRect rrect, {bool doAntiAlias = true}) =>
      _inner.clipRRect(rrect, doAntiAlias: doAntiAlias);

  @override
  void clipRSuperellipse(
    ui.RSuperellipse rsuperellipse, {
    bool doAntiAlias = true,
  }) => _inner.clipRSuperellipse(rsuperellipse, doAntiAlias: doAntiAlias);

  @override
  void clipPath(ui.Path path, {bool doAntiAlias = true}) =>
      _inner.clipPath(path, doAntiAlias: doAntiAlias);

  @override
  ui.Rect getLocalClipBounds() => _inner.getLocalClipBounds();

  @override
  ui.Rect getDestinationClipBounds() => _inner.getDestinationClipBounds();

  @override
  void drawColor(ui.Color color, ui.BlendMode blendMode) =>
      _inner.drawColor(color, blendMode);

  @override
  void drawLine(ui.Offset p1, ui.Offset p2, ui.Paint paint) =>
      _inner.drawLine(p1, p2, paint);

  @override
  void drawPaint(ui.Paint paint) => _inner.drawPaint(paint);

  @override
  void drawRect(ui.Rect rect, ui.Paint paint) => _inner.drawRect(rect, paint);

  @override
  void drawRRect(ui.RRect rrect, ui.Paint paint) =>
      _inner.drawRRect(rrect, paint);

  @override
  void drawDRRect(ui.RRect outer, ui.RRect inner, ui.Paint paint) =>
      _inner.drawDRRect(outer, inner, paint);

  @override
  void drawRSuperellipse(ui.RSuperellipse rsuperellipse, ui.Paint paint) =>
      _inner.drawRSuperellipse(rsuperellipse, paint);

  @override
  void drawOval(ui.Rect rect, ui.Paint paint) => _inner.drawOval(rect, paint);

  @override
  void drawCircle(ui.Offset c, double radius, ui.Paint paint) =>
      _inner.drawCircle(c, radius, paint);

  @override
  void drawArc(
    ui.Rect rect,
    double startAngle,
    double sweepAngle,
    bool useCenter,
    ui.Paint paint,
  ) => _inner.drawArc(rect, startAngle, sweepAngle, useCenter, paint);

  @override
  void drawPath(ui.Path path, ui.Paint paint) => _inner.drawPath(path, paint);

  @override
  void drawImage(ui.Image image, ui.Offset offset, ui.Paint paint) =>
      _inner.drawImage(image, offset, paint);

  @override
  void drawImageRect(
    ui.Image image,
    ui.Rect src,
    ui.Rect dst,
    ui.Paint paint,
  ) => _inner.drawImageRect(image, src, dst, paint);

  @override
  void drawImageNine(
    ui.Image image,
    ui.Rect center,
    ui.Rect dst,
    ui.Paint paint,
  ) => _inner.drawImageNine(image, center, dst, paint);

  @override
  void drawPicture(ui.Picture picture) => _inner.drawPicture(picture);

  @override
  void drawParagraph(ui.Paragraph paragraph, ui.Offset offset) {
    paintParagraphText(
      _inner,
      offset,
      (ui.Canvas c, ui.Offset o) => c.drawParagraph(paragraph, o),
      _geometry,
    );
  }

  @override
  void drawPoints(
    ui.PointMode pointMode,
    List<ui.Offset> points,
    ui.Paint paint,
  ) => _inner.drawPoints(pointMode, points, paint);

  @override
  void drawRawPoints(
    ui.PointMode pointMode,
    Float32List points,
    ui.Paint paint,
  ) => _inner.drawRawPoints(pointMode, points, paint);

  @override
  void drawVertices(
    ui.Vertices vertices,
    ui.BlendMode blendMode,
    ui.Paint paint,
  ) => _inner.drawVertices(vertices, blendMode, paint);

  @override
  void drawAtlas(
    ui.Image atlas,
    List<ui.RSTransform> transforms,
    List<ui.Rect> rects,
    List<ui.Color>? colors,
    ui.BlendMode? blendMode,
    ui.Rect? cullRect,
    ui.Paint paint,
  ) => _inner.drawAtlas(
    atlas,
    transforms,
    rects,
    colors,
    blendMode,
    cullRect,
    paint,
  );

  @override
  void drawRawAtlas(
    ui.Image atlas,
    Float32List rstTransforms,
    Float32List rects,
    Int32List? colors,
    ui.BlendMode? blendMode,
    ui.Rect? cullRect,
    ui.Paint paint,
  ) => _inner.drawRawAtlas(
    atlas,
    rstTransforms,
    rects,
    colors,
    blendMode,
    cullRect,
    paint,
  );

  @override
  void drawShadow(
    ui.Path path,
    ui.Color color,
    double elevation,
    bool transparentOccluder,
  ) => _inner.drawShadow(path, color, elevation, transparentOccluder);
}

/// Returns the active [ShiftedRun] (index `< maxShiftedRunsPerParagraph`)
/// containing UTF-16 [offset], or `null` when [offset] is unshifted.
ShiftedRun? activeShiftedRunAt(List<ShiftedRun> runs, int offset) {
  final int activeCount = math.min(runs.length, maxShiftedRunsPerParagraph);
  if (activeCount == 0) {
    return null;
  }
  int lo = 0;
  int hi = activeCount - 1;
  while (lo <= hi) {
    final int mid = (lo + hi) >> 1;
    final ShiftedRun run = runs[mid];
    if (offset < run.start) {
      hi = mid - 1;
    } else if (offset >= run.end) {
      lo = mid + 1;
    } else {
      return run;
    }
  }
  return null;
}

/// Returns the vertical shift `dy` for a caret at [position], or `0.0` when
/// [position] is not inside an active [ShiftedRun].
double shiftedCaretDy(
  List<ShiftedRun> runs,
  TextPosition position,
  TextScaler textScaler,
) {
  if (runs.isEmpty) {
    return 0.0;
  }
  final int lookup =
      position.affinity == TextAffinity.upstream && position.offset > 0
      ? position.offset - 1
      : position.offset;
  final ShiftedRun? run = activeShiftedRunAt(runs, lookup);
  return run == null ? 0.0 : run.resolveDy(textScaler);
}

/// Splits [selection] at active [ShiftedRun] boundaries so shifted and
/// unshifted segments receive separate [ui.TextBox]es, translating each active
/// shifted segment's boxes vertically by its `dy`.
List<ui.TextBox> queryShiftedBoxes({
  required TextSelection selection,
  required List<ShiftedRun> runs,
  required TextScaler textScaler,
  required List<ui.TextBox> Function(TextSelection range) rawBoxesForSelection,
}) {
  if (!selection.isValid || selection.isCollapsed || runs.isEmpty) {
    return rawBoxesForSelection(selection);
  }
  final int selStart = selection.start;
  final int selEnd = selection.end;
  final int activeCount = math.min(runs.length, maxShiftedRunsPerParagraph);
  final int firstIdx = _lowerBoundRunEnd(runs, activeCount, selStart);
  if (firstIdx >= activeCount || runs[firstIdx].start >= selEnd) {
    return rawBoxesForSelection(selection);
  }

  final List<ui.TextBox> out = <ui.TextBox>[];
  int cursor = selStart;
  for (int i = firstIdx; i < activeCount; i++) {
    final ShiftedRun run = runs[i];
    if (run.start >= selEnd) {
      break;
    }
    final int segStart = math.max(run.start, selStart);
    final int segEnd = math.min(run.end, selEnd);
    if (segStart >= segEnd) {
      continue;
    }
    if (segStart > cursor) {
      out.addAll(
        rawBoxesForSelection(
          TextSelection(baseOffset: cursor, extentOffset: segStart),
        ),
      );
    }
    final double dy = run.resolveDy(textScaler);
    final List<ui.TextBox> segBoxes = rawBoxesForSelection(
      TextSelection(baseOffset: segStart, extentOffset: segEnd),
    );
    if (dy == 0.0) {
      out.addAll(segBoxes);
    } else {
      for (final ui.TextBox box in segBoxes) {
        out.add(
          ui.TextBox.fromLTRBD(
            box.left,
            box.top + dy,
            box.right,
            box.bottom + dy,
            box.direction,
          ),
        );
      }
    }
    cursor = segEnd;
  }
  if (cursor < selEnd) {
    out.addAll(
      rawBoxesForSelection(
        TextSelection(baseOffset: cursor, extentOffset: selEnd),
      ),
    );
  }
  return out;
}

/// Queries [layout] across [selection], splitting at active [ShiftedRun]
/// boundaries and shifting each shifted segment's boxes vertically by `dy`.
List<ui.TextBox> shiftBoxes(
  MarkdownTextLayout layout,
  TextSelection selection,
  List<ShiftedRun> runs, {
  ui.BoxHeightStyle boxHeightStyle = ui.BoxHeightStyle.tight,
  ui.BoxWidthStyle boxWidthStyle = ui.BoxWidthStyle.tight,
}) => queryShiftedBoxes(
  selection: selection,
  runs: runs,
  textScaler: layout.textScaler,
  rawBoxesForSelection: (TextSelection range) => layout.boxesForRange(
    range.start,
    range.end,
    boxHeightStyle: boxHeightStyle,
    boxWidthStyle: boxWidthStyle,
  ),
);

int _lowerBoundRunEnd(List<ShiftedRun> runs, int count, int selStart) {
  int lo = 0;
  int hi = count;
  while (lo < hi) {
    final int mid = (lo + hi) >> 1;
    if (runs[mid].end <= selStart) {
      lo = mid + 1;
    } else {
      hi = mid;
    }
  }
  return lo;
}

/// Returns the topmost [ShiftedRegion] (in reverse paint order) whose
/// [ShiftedRegion.tightShiftedRect] contains [localPoint], or `null` when
/// [localPoint] does not fall inside any shifted run's tight hit box.
ShiftedRegion? shiftedRegionAt(
  ui.Offset localPoint,
  ShiftedRunGeometry? geometry,
) {
  if (geometry == null || geometry.regions.isEmpty) {
    return null;
  }
  final List<ShiftedRegion> regions = geometry.regions;
  for (int i = regions.length - 1; i >= 0; i--) {
    final ShiftedRegion region = regions[i];
    if (region.tightShiftedRect.contains(localPoint)) {
      return region;
    }
  }
  return null;
}

/// Returns whether [localPoint] falls inside any shifted region's inflated
/// paint bounds ([ShiftedRegion.shiftedRect]), accepting pointer hits on
/// shifted overhang pixels outside the paragraph's layout box.
bool hitsShiftedPaintBounds(
  ui.Offset localPoint,
  ShiftedRunGeometry? geometry,
) {
  if (geometry == null || geometry.regions.isEmpty) {
    return false;
  }
  final List<ShiftedRegion> regions = geometry.regions;
  for (int i = regions.length - 1; i >= 0; i--) {
    if (regions[i].shiftedRect.contains(localPoint)) {
      return true;
    }
  }
  return false;
}

/// Maps [localPoint] in paragraph-text display coordinates back to unshifted
/// layout coordinates when [localPoint] falls inside a shifted region's tight
/// hit box, leaving points outside shifted runs (such as on adjacent lines)
/// unchanged.
ui.Offset unshift(ui.Offset localPoint, ShiftedRunGeometry? geometry) {
  final ShiftedRegion? region = shiftedRegionAt(localPoint, geometry);
  if (region == null) {
    return localPoint;
  }
  return localPoint.translate(0.0, -region.dy);
}
