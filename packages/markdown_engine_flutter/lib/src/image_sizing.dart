/// @docImport 'delegates.dart';
/// @docImport 'theme.dart';
library;

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:markdown_engine/markdown_engine.dart' show ImageNode;

import 'theme.dart' show MarkdownThemeData;

const String _unsignedNumberSource = r'(\d+(?:\.\d+)?)';
const String _numberSource = '\\+?$_unsignedNumberSource';
final RegExp _percentPattern = RegExp('^\\s*$_unsignedNumberSource\\s*%\$');
final RegExp _percentDimensionPattern = RegExp('^\\s*$_numberSource\\s*%');
final RegExp _leadingNumberPattern = RegExp('^\\s*$_numberSource');

// Same 2000-pixel clamp limit in int and double forms.
const int _maxImageDimensionInt = 2000;
const double _maxImageDimension = 2000.0;
const String _githubUserAttachmentsAssetsPrefix = '/user-attachments/assets/';

/// Returns the [BoxFit] (`BoxFit.contain`) the engine draws [node] with inside
/// its resolved image box.
BoxFit markdownImageFit(ImageNode node) => BoxFit.contain;

/// Resolved HTML image dimensions and fill-form classification for an
/// [ImageNode], after applying GitHub's 2000-pixel clamp.
@immutable
final class MarkdownImageAttributes {
  /// Creates a [MarkdownImageAttributes] value.
  const MarkdownImageAttributes({
    this.widthFraction,
    this.pixelWidth,
    this.maxHeight,
    this.bothBarePixelSizes = false,
    this.usesFillForm = false,
  });

  /// Percentage width share in `(0, 1]`, or `null` when width is not a
  /// percentage.
  final double? widthFraction;

  /// Resolved pixel width after the 2000-pixel clamp, or `null` when absent or
  /// percentage-driven.
  final double? pixelWidth;

  /// Resolved maximum pixel height after the 2000-pixel clamp, or `null` when
  /// absent or a percentage.
  final double? maxHeight;

  /// Whether both width and height are bare whole-number pixel digit strings
  /// after the 2000-pixel clamp.
  final bool bothBarePixelSizes;

  /// Whether [bothBarePixelSizes] is `true` and the destination satisfies
  /// [isMarkdownFillFormDestination].
  final bool usesFillForm;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MarkdownImageAttributes &&
          widthFraction == other.widthFraction &&
          pixelWidth == other.pixelWidth &&
          maxHeight == other.maxHeight &&
          bothBarePixelSizes == other.bothBarePixelSizes &&
          usesFillForm == other.usesFillForm;

  @override
  int get hashCode => Object.hash(
    widthFraction,
    pixelWidth,
    maxHeight,
    bothBarePixelSizes,
    usesFillForm,
  );

  @override
  String toString() =>
      'MarkdownImageAttributes('
      'widthFraction: $widthFraction, '
      'pixelWidth: $pixelWidth, '
      'maxHeight: $maxHeight, '
      'bothBarePixelSizes: $bothBarePixelSizes, '
      'usesFillForm: $usesFillForm)';
}

int _httpSchemeAuthorityStart(String destination) {
  if (destination.length < 7) {
    return -1;
  }
  final int c0 = destination.codeUnitAt(0) | 0x20;
  final int c1 = destination.codeUnitAt(1) | 0x20;
  final int c2 = destination.codeUnitAt(2) | 0x20;
  final int c3 = destination.codeUnitAt(3) | 0x20;
  if (c0 != 0x68 || c1 != 0x74 || c2 != 0x74 || c3 != 0x70) {
    return -1;
  }
  final int c4 = destination.codeUnitAt(4);
  if (c4 == 0x3A) {
    return destination.codeUnitAt(5) == 0x2F &&
            destination.codeUnitAt(6) == 0x2F
        ? 7
        : -1;
  }
  if ((c4 | 0x20) == 0x73 && destination.length >= 8) {
    return destination.codeUnitAt(5) == 0x3A &&
            destination.codeUnitAt(6) == 0x2F &&
            destination.codeUnitAt(7) == 0x2F
        ? 8
        : -1;
  }
  return -1;
}

/// Reports whether [destination] is in GitHub's fill form: an `http:` or
/// `https:` URL whose literal, non-case-folded host is neither `github.com`
/// nor `gist.github.com`, or whose literal `github.com` path starts with
/// `/user-attachments/assets/` followed by a further segment.
bool isMarkdownFillFormDestination(String destination) {
  final int authorityStart = _httpSchemeAuthorityStart(destination);
  if (authorityStart < 0) {
    return false;
  }
  int authorityEnd = destination.length;
  for (int i = authorityStart; i < destination.length; i++) {
    final int cu = destination.codeUnitAt(i);
    if (cu == 0x2F || cu == 0x5C || cu == 0x3F || cu == 0x23) {
      authorityEnd = i;
      break;
    }
  }
  if (authorityEnd == authorityStart) {
    return false;
  }
  final String authority = destination.substring(authorityStart, authorityEnd);
  final int atIndex = authority.lastIndexOf('@');
  final String hostPort = atIndex >= 0
      ? authority.substring(atIndex + 1)
      : authority;
  if (hostPort.isEmpty) {
    return false;
  }
  final String host;
  if (hostPort.codeUnitAt(0) == 0x5B) {
    final int closeBracket = hostPort.indexOf(']');
    if (closeBracket <= 1) {
      return false;
    }
    final int afterBracket = closeBracket + 1;
    if (afterBracket < hostPort.length &&
        hostPort.codeUnitAt(afterBracket) != 0x3A) {
      return false;
    }
    host = hostPort.substring(0, afterBracket);
  } else {
    final int colonIndex = hostPort.indexOf(':');
    host = colonIndex >= 0 ? hostPort.substring(0, colonIndex) : hostPort;
  }
  if (host.isEmpty) {
    return false;
  }
  if (host == 'gist.github.com') {
    return false;
  }
  if (host == 'github.com') {
    if (authorityEnd >= destination.length ||
        destination.codeUnitAt(authorityEnd) != 0x2F) {
      return false;
    }
    int pathEnd = destination.length;
    for (int i = authorityEnd; i < destination.length; i++) {
      final int cu = destination.codeUnitAt(i);
      if (cu == 0x3F || cu == 0x23) {
        pathEnd = i;
        break;
      }
    }
    final String path = destination.substring(authorityEnd, pathEnd);
    return path.startsWith(_githubUserAttachmentsAssetsPrefix) &&
        path.length > _githubUserAttachmentsAssetsPrefix.length;
  }
  return true;
}

bool _isBareDigits(String text) {
  if (text.isEmpty) {
    return false;
  }
  for (int i = 0; i < text.length; i++) {
    final int cu = text.codeUnitAt(i);
    if (cu < 0x30 || cu > 0x39) {
      return false;
    }
  }
  return true;
}

double? _parseLeadingPositiveNumber(String text) {
  if (_percentDimensionPattern.hasMatch(text)) {
    return null;
  }
  final RegExpMatch? match = _leadingNumberPattern.firstMatch(text);
  if (match == null) {
    return null;
  }
  final double? value = double.tryParse(match.group(1)!);
  if (value == null || value.isNaN || value <= 0) {
    return null;
  }
  return value;
}

String _stripLeadingZeros(String digits) {
  int start = 0;
  while (start < digits.length - 1 && digits.codeUnitAt(start) == 0x30) {
    start++;
  }
  return start == 0 ? digits : digits.substring(start);
}

double _scaleBareBigInt(BigInt smaller, BigInt larger) {
  final BigInt twoNumerator = smaller * BigInt.from(_maxImageDimensionInt * 2);
  final BigInt rounded = (twoNumerator + larger) ~/ (larger * BigInt.two);
  return rounded.toInt().clamp(1, _maxImageDimensionInt).toDouble();
}

(double, double) _scaleOverflowBarePair(String rawW, String rawH) {
  final String wDigits = _stripLeadingZeros(rawW);
  final String hDigits = _stripLeadingZeros(rawH);
  if (wDigits.length > hDigits.length + 4) {
    return (_maxImageDimension, 1.0);
  }
  if (hDigits.length > wDigits.length + 4) {
    return (1.0, _maxImageDimension);
  }
  final int minLen = math.min(wDigits.length, hDigits.length);
  final int drop = minLen > 50 ? minLen - 50 : 0;
  final BigInt w = BigInt.parse(wDigits.substring(0, wDigits.length - drop));
  final BigInt h = BigInt.parse(hDigits.substring(0, hDigits.length - drop));
  if (w >= h) {
    return (_maxImageDimension, _scaleBareBigInt(h, w));
  }
  return (_scaleBareBigInt(w, h), _maxImageDimension);
}

/// Parses and clamps the HTML dimension attributes of [node] under GitHub's
/// 2000-pixel clamp and bare-digit rules.
MarkdownImageAttributes resolveMarkdownImageAttributes(ImageNode node) {
  final String? rawW =
      node.widthText ??
      (node.width != null && node.width! > 0 ? node.width.toString() : null);
  final String? rawH =
      node.heightText ??
      (node.height != null && node.height! > 0 ? node.height.toString() : null);

  final double? widthFraction = markdownPercentFraction(node.widthText);
  final double? rawWNum = widthFraction != null || rawW == null
      ? null
      : _parseLeadingPositiveNumber(rawW);
  final double? rawHNum = rawH == null
      ? null
      : _parseLeadingPositiveNumber(rawH);

  final bool isBareW =
      widthFraction == null &&
      rawW != null &&
      rawWNum != null &&
      _isBareDigits(rawW);
  final bool isBareH = rawH != null && rawHNum != null && _isBareDigits(rawH);

  double? pixelWidth;
  double? maxHeight;
  bool postClampBareW = false;
  bool postClampBareH = false;

  if (isBareW && isBareH) {
    final double w0 = rawWNum;
    final double h0 = rawHNum;
    if (!w0.isFinite || !h0.isFinite) {
      final (double scaledW, double scaledH) = _scaleOverflowBarePair(
        rawW,
        rawH,
      );
      pixelWidth = scaledW;
      maxHeight = scaledH;
    } else if (w0 > _maxImageDimension || h0 > _maxImageDimension) {
      if (w0 >= h0) {
        pixelWidth = _maxImageDimension;
        final double scaledH = h0 <= 1e12
            ? (h0 * _maxImageDimension) / w0
            : h0 * (_maxImageDimension / w0);
        maxHeight = scaledH.round().clamp(1, _maxImageDimensionInt).toDouble();
      } else {
        maxHeight = _maxImageDimension;
        final double scaledW = w0 <= 1e12
            ? (w0 * _maxImageDimension) / h0
            : w0 * (_maxImageDimension / h0);
        pixelWidth = scaledW.round().clamp(1, _maxImageDimensionInt).toDouble();
      }
    } else {
      pixelWidth = w0;
      maxHeight = h0;
    }
    postClampBareW = true;
    postClampBareH = true;
  } else {
    if (rawWNum != null) {
      if (rawWNum > _maxImageDimension) {
        pixelWidth = _maxImageDimension;
        postClampBareW = true;
      } else {
        pixelWidth = rawWNum;
        postClampBareW = isBareW;
      }
    }
    if (rawHNum != null) {
      if (rawHNum > _maxImageDimension) {
        maxHeight = _maxImageDimension;
        postClampBareH = true;
      } else {
        maxHeight = rawHNum;
        postClampBareH = isBareH;
      }
    }
  }

  final bool bothBarePixelSizes = postClampBareW && postClampBareH;
  final bool usesFillForm =
      bothBarePixelSizes && isMarkdownFillFormDestination(node.destination);

  return MarkdownImageAttributes(
    widthFraction: widthFraction,
    pixelWidth: pixelWidth,
    maxHeight: maxHeight,
    bothBarePixelSizes: bothBarePixelSizes,
    usesFillForm: usesFillForm,
  );
}

/// Parses a percentage dimension such as `50%` into a fraction in `(0, 1]`.
///
/// Returns `null` for anything that is not a positive percentage. Values above
/// `100%` clamp to `1.0`.
double? markdownPercentFraction(String? text) {
  if (text == null) {
    return null;
  }
  final RegExpMatch? m = _percentPattern.firstMatch(text);
  if (m == null) {
    return null;
  }
  final double? value = double.tryParse(m.group(1)!);
  if (value == null || value <= 0) {
    return null;
  }
  return value >= 100 ? 1.0 : value / 100;
}

// The image box rule. Every engine image, engine image placeholder, and
// builder child wrapped in `sizeMarkdownImage` sits in the box built by
// `percentSizedImage` (`MarkdownPercentSizedImage` / `RenderPercentSizedImage`),
// which owns GitHub's file-view image box:
// - Pixel attributes are clamped to at most 2000 (bare-integer pairs scaled
//   proportionally, rounded; single or unit sides clamped independently).
// - Fill-form images (`isMarkdownFillFormDestination` with two bare pixel
//   sizes after the clamp) keep their attribute aspect ratio before and after
//   decode, painted on `theme.effectiveImageBackground` under
//   `theme.chromeMetrics.cardBorderRadius` rounded corners with the child
//   clipped to the same rounded rectangle.
// - Non-fill images take the attribute aspect ratio before decode when both
//   pixel sizes are set, and their natural aspect ratio once decoded, with
//   `height` acting as a maximum height (shrinking width proportionally when
//   `height` alone binds).
// - Images always report a min-content width of 0 so table columns shrink
//   them. Engine placeholders wrapped in `MarkdownImagePlaceholderBox` follow
//   the image's `alt`: with empty `alt` and a pixel width they take their
//   clamped pixel size as both min-content and max-content width (uncapped by
//   available width so tables scroll); with non-empty `alt` or without a pixel
//   width they stay compressible (`minIntrinsicWidth == 0`).

/// Package-internal render-object marker wrapping engine image placeholders so
/// an enclosing [RenderPercentSizedImage] distinguishes failed, local, or
/// refused stand-ins from loading or decoded images and relayouts when an
/// async `Image.errorBuilder` swaps a loading image for a placeholder.
final class MarkdownImagePlaceholderBox extends SingleChildRenderObjectWidget {
  /// Creates a [MarkdownImagePlaceholderBox].
  const MarkdownImagePlaceholderBox({super.key, required Widget super.child});

  @override
  RenderMarkdownImagePlaceholder createRenderObject(BuildContext context) =>
      RenderMarkdownImagePlaceholder();
}

/// Render object behind [MarkdownImagePlaceholderBox].
final class RenderMarkdownImagePlaceholder extends RenderProxyBox {
  RenderPercentSizedImage? _enclosingImageBox;

  RenderPercentSizedImage? _findEnclosingImageBox() {
    RenderObject? cursor = parent;
    for (int hops = 0; cursor != null && hops < 16; hops++) {
      if (cursor is RenderPercentSizedImage) {
        return cursor;
      }
      cursor = cursor.parent;
    }
    return null;
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    final RenderPercentSizedImage? box = _findEnclosingImageBox();
    _enclosingImageBox = box;
    box?.markNeedsLayout();
  }

  @override
  void detach() {
    final RenderPercentSizedImage? box = _enclosingImageBox;
    _enclosingImageBox = null;
    super.detach();
    if (box != null && box.attached) {
      box.markNeedsLayout();
    }
  }
}

/// Wraps [child] in the engine's image box, a [MarkdownPercentSizedImage],
/// applying GitHub's file-view image box geometry for [node] and painting
/// [MarkdownThemeData.effectiveImageBackground] under
/// [MarkdownChromeMetrics.cardBorderRadius] corners for fill-form images when
/// [theme] is supplied.
Widget percentSizedImage(
  double? fraction,
  ImageNode node,
  Widget child, {
  Key? key,
  MarkdownThemeData? theme,
}) {
  final MarkdownImageAttributes attrs = resolveMarkdownImageAttributes(node);
  return MarkdownPercentSizedImage(
    key: key,
    fraction: fraction,
    pixelWidth: attrs.pixelWidth,
    maxHeight: attrs.maxHeight,
    usesFillForm: attrs.usesFillForm,
    hasEmptyAlt: node.alt.isEmpty,
    theme: theme,
    child: child,
  );
}

/// Sizes [child] in the whole GitHub file-view image box for [node], through
/// the same render box the engine uses for its own images.
///
/// The box owns every dimension of [node]:
///
/// * Pixel widths and heights above 2000 are scaled down first (two bare
///   whole-number sides scale together, rounded; a single side or a side with
///   units clamps to 2000 independently), and percentage widths take that share
///   of the width the parent offers (clamped to the container).
/// * For an `http:` or `https:` address outside `github.com` and
///   `gist.github.com`, or a `github.com/user-attachments/assets/` file, with
///   both width and height as bare whole-number pixel values after the clamp,
///   the box keeps the attribute aspect ratio before and after decode and, when
///   [theme] is supplied, paints [MarkdownThemeData.effectiveImageBackground]
///   under [MarkdownChromeMetrics.cardBorderRadius] rounded corners and clips
///   [child] to the same rounded rectangle. Without [theme], no fill is drawn.
/// * For any other image, the box takes the attribute ratio before decode when
///   both pixel attributes are set, and the image's natural aspect ratio once
///   decoded; `height` acts as a maximum height rather than a fixed height,
///   shrinking the width to preserve the aspect ratio when `height` alone
///   binds. Under an unbounded width, a percentage width keeps the natural
///   width.
/// * Every image box caps its width at the available width (`max-width: 100%`)
///   and reports a min-content width of `0`, so a table column shrinks it as a
///   browser shrinks an image with a percentage `max-width`; max-content width
///   is the clamped pixel width when set, else the box's unbounded width.
///
/// Pass [child] with no pixel `width` or `height` of its own and with
/// `fit: markdownImageFit(node)`: [child] should size under its incoming
/// constraints like [RenderImage] (`constraints.smallest` until its natural
/// size is known, then
/// [BoxConstraints.constrainSizeAndAttemptToPreserveAspectRatio]).
///
/// This helper sizes only. Builder output for an image whose `align` reads as
/// `left` or `right` floats as the engine's image does; wrapping [child] in an
/// [Align] is not needed.
/// Wrap a child once, and only the image the builder draws
/// ([MarkdownImageRequest.refusal] is `null`) to match the engine's refusal
/// placeholder sizing.
///
/// `MarkdownTheme.of(context)` in a builder reads the `MarkdownTheme` around
/// the view, not the view's own `theme` argument. Give a view with custom
/// colors its theme through a `MarkdownTheme`, or pass [theme] the same
/// [MarkdownThemeData] the view was given.
///
/// ```dart
/// imageRequestBuilder: (BuildContext context, MarkdownImageRequest request) =>
///     request.refusal != null
///         ? null
///         : sizeMarkdownImage(
///             request.node,
///             Image.network(
///               request.destination,
///               fit: markdownImageFit(request.node),
///             ),
///             theme: MarkdownTheme.of(context),
///           ),
/// ```
Widget sizeMarkdownImage(
  ImageNode node,
  Widget child, {
  MarkdownThemeData? theme,
}) {
  final MarkdownImageAttributes attrs = resolveMarkdownImageAttributes(node);
  return MarkdownPercentSizedImage(
    fraction: attrs.widthFraction,
    pixelWidth: attrs.pixelWidth,
    maxHeight: attrs.maxHeight,
    usesFillForm: attrs.usesFillForm,
    hasEmptyAlt: node.alt.isEmpty,
    theme: theme,
    child: child,
  );
}

/// The engine's image box implementing GitHub's file-view image sizing,
/// fill-form background painting, and `alt`-driven placeholder sizing.
@visibleForTesting
final class MarkdownPercentSizedImage extends SingleChildRenderObjectWidget {
  /// Creates a [MarkdownPercentSizedImage].
  const MarkdownPercentSizedImage({
    super.key,
    required this.fraction,
    this.pixelWidth,
    this.maxHeight,
    this.usesFillForm = false,
    this.hasEmptyAlt = false,
    this.theme,
    required Widget super.child,
  });

  /// Share of the available width, in `(0, 1]`, or `null` when width is not
  /// percentage-driven.
  final double? fraction;

  /// Clamped pixel or unit width, or `null` when absent or percentage-driven.
  final double? pixelWidth;

  /// Clamped maximum pixel height, or `null` when absent or a percentage.
  final double? maxHeight;

  /// Whether both pixel sizes are bare whole-number digit strings after the
  /// 2000-pixel clamp and the destination is in GitHub's fill form.
  final bool usesFillForm;

  /// Whether the image node's `alt` attribute is empty (`node.alt.isEmpty`).
  final bool hasEmptyAlt;

  /// Optional theme supplying [MarkdownThemeData.effectiveImageBackground] and
  /// [MarkdownChromeMetrics.cardBorderRadius] for fill-form images.
  final MarkdownThemeData? theme;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      RenderPercentSizedImage(
        fraction,
        maxHeight,
        pixelWidth: pixelWidth,
        usesFillForm: usesFillForm,
        hasEmptyAlt: hasEmptyAlt,
        theme: theme,
      );

  @override
  void updateRenderObject(
    BuildContext context,
    covariant RenderPercentSizedImage renderObject,
  ) {
    renderObject
      ..fraction = fraction
      ..pixelWidth = pixelWidth
      ..maxHeight = maxHeight
      ..usesFillForm = usesFillForm
      ..hasEmptyAlt = hasEmptyAlt
      ..theme = theme;
  }
}

/// Render object behind [MarkdownPercentSizedImage].
final class RenderPercentSizedImage extends RenderProxyBox {
  /// Creates a [RenderPercentSizedImage].
  RenderPercentSizedImage(
    this._fraction,
    this._maxHeight, {
    this._pixelWidth,
    this._usesFillForm = false,
    this._hasEmptyAlt = false,
    this._theme,
  });

  double? _fraction;
  double? _pixelWidth;
  double? _maxHeight;
  bool _usesFillForm;
  bool _hasEmptyAlt;
  MarkdownThemeData? _theme;
  final LayerHandle<ClipRRectLayer> _clipLayer = LayerHandle<ClipRRectLayer>();

  set fraction(double? value) {
    if (_fraction != value) {
      _fraction = value;
      markNeedsLayout();
    }
  }

  set pixelWidth(double? value) {
    if (_pixelWidth != value) {
      _pixelWidth = value;
      markNeedsLayout();
    }
  }

  set maxHeight(double? value) {
    if (_maxHeight != value) {
      _maxHeight = value;
      markNeedsLayout();
    }
  }

  set usesFillForm(bool value) {
    if (_usesFillForm != value) {
      _usesFillForm = value;
      markNeedsLayout();
    }
  }

  set hasEmptyAlt(bool value) {
    if (_hasEmptyAlt != value) {
      _hasEmptyAlt = value;
      markNeedsLayout();
    }
  }

  set theme(MarkdownThemeData? value) {
    if (_theme == value) {
      return;
    }
    _theme = value;
    if (_usesFillForm) {
      markNeedsPaint();
    }
  }

  @override
  void dispose() {
    _clipLayer.layer = null;
    super.dispose();
  }

  ({bool isPlaceholder, RenderImage? renderImage, bool isAspectRatio})
  _inspectChild(RenderBox root) {
    RenderBox? cursor = root;
    for (int hops = 0; cursor != null && hops < 16; hops++) {
      if (cursor is RenderMarkdownImagePlaceholder) {
        return (isPlaceholder: true, renderImage: null, isAspectRatio: false);
      }
      if (cursor is RenderImage) {
        return (
          isPlaceholder: false,
          renderImage: cursor,
          isAspectRatio: false,
        );
      }
      if (cursor is RenderAspectRatio) {
        return (isPlaceholder: false, renderImage: null, isAspectRatio: true);
      }
      if (cursor is RenderProxyBox &&
          cursor is! RenderConstrainedBox &&
          cursor is! RenderLimitedBox &&
          cursor is! RenderFittedBox) {
        cursor = cursor.child;
      } else {
        break;
      }
    }
    return (isPlaceholder: false, renderImage: null, isAspectRatio: false);
  }

  ({double w, double h})? _naturalSize(
    RenderBox child,
    RenderImage? renderImage,
    BoxConstraints c, {
    bool isAspectRatio = false,
  }) {
    if (renderImage != null) {
      final ui.Image? img = renderImage.image;
      if (img != null && img.width > 0 && img.height > 0) {
        final double scale = renderImage.scale > 0.0 ? renderImage.scale : 1.0;
        return (
          w: img.width.toDouble() / scale,
          h: img.height.toDouble() / scale,
        );
      }
      return null;
    }
    if (!isAspectRatio) {
      try {
        final Size unconstrained = child.getDryLayout(const BoxConstraints());
        if (unconstrained.width.isFinite &&
            unconstrained.height.isFinite &&
            unconstrained.width > 0.0 &&
            unconstrained.height > 0.0) {
          return (w: unconstrained.width, h: unconstrained.height);
        }
      } on Object {
        // Child rejects unbounded dry layout; fall through to bounded-width
        // probe below.
      }
    }
    if (c.hasBoundedWidth && c.maxWidth > 0.0) {
      final double probeWidth = c.maxWidth;
      try {
        final Size atWidth = child.getDryLayout(
          BoxConstraints(minWidth: probeWidth, maxWidth: probeWidth),
        );
        if (atWidth.height.isFinite && atWidth.height > 0.0) {
          return (w: probeWidth, h: atWidth.height);
        }
      } on Object {
        return null;
      }
    }
    return null;
  }

  ({BoxConstraints childConstraints, Size? boxSize}) _resolveLayout(
    RenderBox child,
    BoxConstraints c,
  ) {
    final ({bool isPlaceholder, RenderImage? renderImage, bool isAspectRatio})
    info = _inspectChild(child);

    if (info.isPlaceholder) {
      if (_hasEmptyAlt && _pixelWidth != null) {
        final double w = _pixelWidth!;
        final double? h = _maxHeight;
        if (h != null) {
          final Size box = c.constrain(Size(w, h));
          return (childConstraints: BoxConstraints.tight(box), boxSize: box);
        }
        final double boxW = c.constrainWidth(w);
        return (
          childConstraints: BoxConstraints(
            minWidth: boxW,
            maxWidth: boxW,
            minHeight: c.minHeight,
            maxHeight: c.maxHeight,
          ),
          boxSize: null,
        );
      }
      return (childConstraints: c, boxSize: null);
    }

    final double avail = c.maxWidth;
    final RenderImage? renderImage = info.renderImage;

    // Fill-form image with two bare pixel sizes: attribute aspect ratio before
    // and after decode.
    if (_usesFillForm && _pixelWidth != null && _maxHeight != null) {
      final double wAttr = _pixelWidth!;
      final double hAttr = _maxHeight!;
      final double w = c.constrainWidth(
        avail.isFinite ? math.min(wAttr, avail) : wAttr,
      );
      final double h = w * (hAttr / wAttr);
      final Size box = c.constrain(Size(w, h));
      final BoxConstraints childC =
          renderImage != null && renderImage.image == null
          ? BoxConstraints(
              minWidth: box.width,
              maxWidth: box.width,
              minHeight: box.height,
            )
          : BoxConstraints.tight(box);
      return (childConstraints: childC, boxSize: box);
    }

    final ({double w, double h})? nat = _naturalSize(
      child,
      renderImage,
      c,
      isAspectRatio: info.isAspectRatio,
    );

    // Pre-decode (natural size unknown).
    if (nat == null) {
      if (_pixelWidth != null && _maxHeight != null) {
        final double wAttr = _pixelWidth!;
        final double hAttr = _maxHeight!;
        final double w = c.constrainWidth(
          avail.isFinite ? math.min(wAttr, avail) : wAttr,
        );
        final double h = w * (hAttr / wAttr);
        final Size box = c.constrain(Size(w, h));
        // Keep maxHeight unbounded for pre-decode RenderImage so it does not
        // become a tight relayout boundary and notifies this box on decode.
        final BoxConstraints childC = renderImage != null
            ? BoxConstraints(
                minWidth: box.width,
                maxWidth: box.width,
                minHeight: box.height,
              )
            : BoxConstraints.tight(box);
        return (childConstraints: childC, boxSize: box);
      }
      if (_pixelWidth != null) {
        final double w = c.constrainWidth(
          avail.isFinite ? math.min(_pixelWidth!, avail) : _pixelWidth!,
        );
        return (
          childConstraints: BoxConstraints(
            minWidth: w,
            maxWidth: w,
            minHeight: c.minHeight,
            maxHeight: c.maxHeight,
          ),
          boxSize: null,
        );
      }
      if (_fraction != null) {
        final double cap = _maxHeight == null
            ? c.maxHeight
            : math.min(c.maxHeight, math.max(_maxHeight!, c.minHeight));
        final double minH = math.min(c.minHeight, cap);
        if (avail.isFinite) {
          final double w = (avail * _fraction!).clamp(c.minWidth, avail);
          return (
            childConstraints: BoxConstraints(
              minWidth: w,
              maxWidth: w,
              minHeight: minH,
              maxHeight: cap,
            ),
            boxSize: null,
          );
        }
        return (
          childConstraints: BoxConstraints(
            minWidth: c.minWidth,
            maxWidth: c.maxWidth,
            minHeight: minH,
            maxHeight: cap,
          ),
          boxSize: null,
        );
      }
      if (_maxHeight != null) {
        final double cap = math.min(
          c.maxHeight,
          math.max(_maxHeight!, c.minHeight),
        );
        final double minH = math.min(c.minHeight, cap);
        return (
          childConstraints: BoxConstraints(
            minWidth: c.minWidth,
            maxWidth: c.maxWidth,
            minHeight: minH,
            maxHeight: cap,
          ),
          boxSize: null,
        );
      }
      return (childConstraints: c, boxSize: null);
    }

    // Decoded non-fill image with a set width (pixel/unit width, or bounded
    // percentage share).
    final bool hasPixelWidth = _pixelWidth != null;
    final bool hasBoundedFraction = _fraction != null && avail.isFinite;
    if (hasPixelWidth || hasBoundedFraction) {
      final double w = hasPixelWidth
          ? c.constrainWidth(
              avail.isFinite ? math.min(_pixelWidth!, avail) : _pixelWidth!,
            )
          : (avail * _fraction!).clamp(c.minWidth, avail);
      double h = w * (nat.h / nat.w);
      if (_maxHeight != null && h > _maxHeight!) {
        h = _maxHeight!;
      }
      final Size box = c.constrain(Size(w, h));
      if (renderImage == null) {
        return (childConstraints: BoxConstraints.tight(box), boxSize: box);
      }
      final double cap = _maxHeight == null
          ? c.maxHeight
          : math.min(c.maxHeight, math.max(_maxHeight!, c.minHeight));
      final double minH = math.min(c.minHeight, cap);
      return (
        childConstraints: BoxConstraints(
          minWidth: box.width,
          maxWidth: box.width,
          minHeight: minH,
          maxHeight: cap,
        ),
        boxSize: box,
      );
    }

    // Decoded non-fill image with maxHeight alone (or unbounded percentage with
    // maxHeight): shrink width proportionally when maxHeight binds.
    if (_maxHeight != null) {
      final double widthScale = avail.isFinite ? avail / nat.w : 1.0;
      final double heightScale = _maxHeight! / nat.h;
      final double scale = math.min(1.0, math.min(widthScale, heightScale));
      final Size box = c.constrain(Size(nat.w * scale, nat.h * scale));
      if (renderImage == null) {
        return (childConstraints: BoxConstraints.tight(box), boxSize: box);
      }
      final double cap = math.min(
        c.maxHeight,
        math.max(_maxHeight!, c.minHeight),
      );
      final double minH = math.min(c.minHeight, cap);
      return (
        childConstraints: BoxConstraints(
          minWidth: c.minWidth,
          maxWidth: c.maxWidth,
          minHeight: minH,
          maxHeight: cap,
        ),
        boxSize: box,
      );
    }

    // Decoded image with neither width nor height attributes (or unbounded
    // percentage without maxHeight).
    final double scale = avail.isFinite ? math.min(1.0, avail / nat.w) : 1.0;
    final Size box = c.constrain(Size(nat.w * scale, nat.h * scale));
    if (renderImage == null) {
      return (childConstraints: BoxConstraints.tight(box), boxSize: box);
    }
    return (childConstraints: c, boxSize: box);
  }

  @override
  double computeMinIntrinsicWidth(double height) {
    final RenderBox? child = this.child;
    if (child == null) {
      return 0.0;
    }
    final ({bool isPlaceholder, RenderImage? renderImage, bool isAspectRatio})
    info = _inspectChild(child);
    if (info.isPlaceholder && _hasEmptyAlt && _pixelWidth != null) {
      return _pixelWidth!;
    }
    return 0.0;
  }

  @override
  double computeMaxIntrinsicWidth(double height) {
    final RenderBox? child = this.child;
    if (child == null) {
      return 0.0;
    }
    final ({bool isPlaceholder, RenderImage? renderImage, bool isAspectRatio})
    info = _inspectChild(child);
    if (info.isPlaceholder) {
      if (_hasEmptyAlt && _pixelWidth != null) {
        return _pixelWidth!;
      }
      return child.getMaxIntrinsicWidth(height);
    }
    if (_pixelWidth != null) {
      return _pixelWidth!;
    }
    if (_maxHeight != null) {
      final ({double w, double h})? nat = _naturalSize(
        child,
        info.renderImage,
        const BoxConstraints(),
        isAspectRatio: info.isAspectRatio,
      );
      if (nat != null) {
        final double scale = math.min(1.0, _maxHeight! / nat.h);
        return nat.w * scale;
      }
    }
    return child.getMaxIntrinsicWidth(height);
  }

  @override
  double computeMinIntrinsicHeight(double width) {
    final RenderBox? child = this.child;
    if (child == null) {
      return 0.0;
    }
    final ({BoxConstraints childConstraints, Size? boxSize}) resolved =
        _resolveLayout(child, BoxConstraints(maxWidth: width));
    if (resolved.boxSize != null) {
      return resolved.boxSize!.height;
    }
    final double childH = child.getMinIntrinsicHeight(
      resolved.childConstraints.maxWidth,
    );
    return resolved.childConstraints.maxHeight.isFinite
        ? math.min(childH, resolved.childConstraints.maxHeight)
        : childH;
  }

  @override
  double computeMaxIntrinsicHeight(double width) {
    final RenderBox? child = this.child;
    if (child == null) {
      return 0.0;
    }
    final ({BoxConstraints childConstraints, Size? boxSize}) resolved =
        _resolveLayout(child, BoxConstraints(maxWidth: width));
    if (resolved.boxSize != null) {
      return resolved.boxSize!.height;
    }
    final double childH = child.getMaxIntrinsicHeight(
      resolved.childConstraints.maxWidth,
    );
    return resolved.childConstraints.maxHeight.isFinite
        ? math.min(childH, resolved.childConstraints.maxHeight)
        : childH;
  }

  @override
  void performLayout() {
    final RenderBox? child = this.child;
    if (child == null) {
      size = constraints.smallest;
      return;
    }
    final ({BoxConstraints childConstraints, Size? boxSize}) resolved =
        _resolveLayout(child, constraints);
    child.layout(resolved.childConstraints, parentUsesSize: true);
    size = resolved.boxSize ?? constraints.constrain(child.size);
  }

  @override
  Size computeDryLayout(BoxConstraints constraints) {
    final RenderBox? child = this.child;
    if (child == null) {
      return constraints.smallest;
    }
    final ({BoxConstraints childConstraints, Size? boxSize}) resolved =
        _resolveLayout(child, constraints);
    return resolved.boxSize ??
        constraints.constrain(child.getDryLayout(resolved.childConstraints));
  }

  @override
  double? computeDistanceToActualBaseline(TextBaseline baseline) =>
      child?.getDistanceToActualBaseline(baseline);

  @override
  double? computeDryBaseline(
    BoxConstraints constraints,
    TextBaseline baseline,
  ) {
    final RenderBox? child = this.child;
    if (child == null) {
      return null;
    }
    final ({bool isPlaceholder, RenderImage? renderImage, bool isAspectRatio})
    info = _inspectChild(child);
    if (info.renderImage != null) {
      return null;
    }
    final ({BoxConstraints childConstraints, Size? boxSize}) resolved =
        _resolveLayout(child, constraints);
    try {
      return child.getDryBaseline(resolved.childConstraints, baseline);
    } on FlutterError {
      return null;
    }
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final MarkdownThemeData? theme = _theme;
    if (!_usesFillForm || theme == null || size.isEmpty) {
      _clipLayer.layer = null;
      super.paint(context, offset);
      return;
    }
    final double radius = theme.chromeMetrics.cardBorderRadius;
    final Paint fillPaint = Paint()..color = theme.effectiveImageBackground;
    final Rect localRect = Offset.zero & size;
    final Rect paintRect = offset & size;
    if (radius > 0.0) {
      final Radius corner = Radius.circular(radius);
      context.canvas.drawRRect(
        RRect.fromRectAndRadius(paintRect, corner),
        fillPaint,
      );
      _clipLayer.layer = context.pushClipRRect(
        needsCompositing,
        offset,
        localRect,
        RRect.fromRectAndRadius(localRect, corner),
        super.paint,
        oldLayer: _clipLayer.layer,
      );
    } else {
      _clipLayer.layer = null;
      context.canvas.drawRect(paintRect, fillPaint);
      super.paint(context, offset);
    }
  }
}
