import 'dart:typed_data' show Float32List, Float64List, Int32List;
import 'dart:ui'
    as ui
    show
        BlendMode,
        Canvas,
        ClipOp,
        Color,
        Image,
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
        Vertices;

/// A [ui.Canvas] that forwards every call unchanged to [inner].
///
/// A canvas that changes how one kind of call draws extends this and
/// overrides only that call (for example [drawParagraph]).
abstract base class ForwardingCanvas implements ui.Canvas {
  /// Creates a [ForwardingCanvas] over [inner].
  ForwardingCanvas(this.inner);

  /// The canvas every call goes to.
  final ui.Canvas inner;

  @override
  void save() => inner.save();

  @override
  void saveLayer(ui.Rect? bounds, ui.Paint paint) =>
      inner.saveLayer(bounds, paint);

  @override
  void restore() => inner.restore();

  @override
  void restoreToCount(int count) => inner.restoreToCount(count);

  @override
  int getSaveCount() => inner.getSaveCount();

  @override
  void translate(double dx, double dy) => inner.translate(dx, dy);

  @override
  void scale(double sx, [double? sy]) => inner.scale(sx, sy);

  @override
  void rotate(double radians) => inner.rotate(radians);

  @override
  void skew(double sx, double sy) => inner.skew(sx, sy);

  @override
  void transform(Float64List matrix4) => inner.transform(matrix4);

  @override
  Float64List getTransform() => inner.getTransform();

  @override
  void clipRect(
    ui.Rect rect, {
    ui.ClipOp clipOp = ui.ClipOp.intersect,
    bool doAntiAlias = true,
  }) => inner.clipRect(rect, clipOp: clipOp, doAntiAlias: doAntiAlias);

  @override
  void clipRRect(ui.RRect rrect, {bool doAntiAlias = true}) =>
      inner.clipRRect(rrect, doAntiAlias: doAntiAlias);

  @override
  void clipRSuperellipse(
    ui.RSuperellipse rsuperellipse, {
    bool doAntiAlias = true,
  }) => inner.clipRSuperellipse(rsuperellipse, doAntiAlias: doAntiAlias);

  @override
  void clipPath(ui.Path path, {bool doAntiAlias = true}) =>
      inner.clipPath(path, doAntiAlias: doAntiAlias);

  @override
  ui.Rect getLocalClipBounds() => inner.getLocalClipBounds();

  @override
  ui.Rect getDestinationClipBounds() => inner.getDestinationClipBounds();

  @override
  void drawColor(ui.Color color, ui.BlendMode blendMode) =>
      inner.drawColor(color, blendMode);

  @override
  void drawLine(ui.Offset p1, ui.Offset p2, ui.Paint paint) =>
      inner.drawLine(p1, p2, paint);

  @override
  void drawPaint(ui.Paint paint) => inner.drawPaint(paint);

  @override
  void drawRect(ui.Rect rect, ui.Paint paint) => inner.drawRect(rect, paint);

  @override
  void drawRRect(ui.RRect rrect, ui.Paint paint) =>
      inner.drawRRect(rrect, paint);

  @override
  void drawDRRect(ui.RRect outer, ui.RRect innerRRect, ui.Paint paint) =>
      inner.drawDRRect(outer, innerRRect, paint);

  @override
  void drawRSuperellipse(ui.RSuperellipse rsuperellipse, ui.Paint paint) =>
      inner.drawRSuperellipse(rsuperellipse, paint);

  @override
  void drawOval(ui.Rect rect, ui.Paint paint) => inner.drawOval(rect, paint);

  @override
  void drawCircle(ui.Offset c, double radius, ui.Paint paint) =>
      inner.drawCircle(c, radius, paint);

  @override
  void drawArc(
    ui.Rect rect,
    double startAngle,
    double sweepAngle,
    bool useCenter,
    ui.Paint paint,
  ) => inner.drawArc(rect, startAngle, sweepAngle, useCenter, paint);

  @override
  void drawPath(ui.Path path, ui.Paint paint) => inner.drawPath(path, paint);

  @override
  void drawImage(ui.Image image, ui.Offset offset, ui.Paint paint) =>
      inner.drawImage(image, offset, paint);

  @override
  void drawImageRect(
    ui.Image image,
    ui.Rect src,
    ui.Rect dst,
    ui.Paint paint,
  ) => inner.drawImageRect(image, src, dst, paint);

  @override
  void drawImageNine(
    ui.Image image,
    ui.Rect center,
    ui.Rect dst,
    ui.Paint paint,
  ) => inner.drawImageNine(image, center, dst, paint);

  @override
  void drawPicture(ui.Picture picture) => inner.drawPicture(picture);

  @override
  void drawParagraph(ui.Paragraph paragraph, ui.Offset offset) =>
      inner.drawParagraph(paragraph, offset);

  @override
  void drawPoints(
    ui.PointMode pointMode,
    List<ui.Offset> points,
    ui.Paint paint,
  ) => inner.drawPoints(pointMode, points, paint);

  @override
  void drawRawPoints(
    ui.PointMode pointMode,
    Float32List points,
    ui.Paint paint,
  ) => inner.drawRawPoints(pointMode, points, paint);

  @override
  void drawVertices(
    ui.Vertices vertices,
    ui.BlendMode blendMode,
    ui.Paint paint,
  ) => inner.drawVertices(vertices, blendMode, paint);

  @override
  void drawAtlas(
    ui.Image atlas,
    List<ui.RSTransform> transforms,
    List<ui.Rect> rects,
    List<ui.Color>? colors,
    ui.BlendMode? blendMode,
    ui.Rect? cullRect,
    ui.Paint paint,
  ) => inner.drawAtlas(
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
  ) => inner.drawRawAtlas(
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
  ) => inner.drawShadow(path, color, elevation, transparentOccluder);
}
