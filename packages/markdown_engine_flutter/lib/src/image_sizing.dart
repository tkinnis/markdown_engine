/// @docImport 'delegates.dart';
library;

import 'dart:math' as math;

import 'package:flutter/rendering.dart' show RenderProxyBox;
import 'package:flutter/widgets.dart';
import 'package:markdown_engine/markdown_engine.dart' show ImageNode;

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

// The image box rule. Every image and image placeholder the engine draws
// sits in the box built by `percentSizedImage`, which reports no min-content
// width, so a table column shrinks it as a browser shrinks an image with a
// percentage `max-width`. When an image's width is a percentage, the image
// takes that share of the width its parent offers, and its pixel height is a
// maximum height, not a fixed one: the box applies both, and the image widget
// inside it takes no pixel width or height of its own, because a pixel width
// would override the share and a pixel height would turn the cap into a
// fixed height. Without a percentage, the pixel width and height go to the
// image widget and the box lays it out as it is.

/// The pixel width the image widget takes for [node]: [ImageNode.width], or
/// `null` when [fraction] is set.
double? imagePixelWidth(double? fraction, ImageNode node) =>
    fraction == null ? node.width?.toDouble() : null;

/// The pixel height the image widget takes for [node]: [ImageNode.height], or
/// `null` when [fraction] is set, where the height is the box's cap.
double? imagePixelHeight(double? fraction, ImageNode node) =>
    fraction == null ? node.height?.toDouble() : null;

/// Wraps [child] in the engine's image box, a [MarkdownPercentSizedImage]: at
/// [fraction] of the width its parent offers with [node]'s pixel height as
/// the cap when [fraction] is set, and laid out as it is otherwise. Either
/// way the box reports no min-content width.
Widget percentSizedImage(double? fraction, ImageNode node, Widget child) =>
    MarkdownPercentSizedImage(
      fraction: fraction,
      maxHeight: fraction == null ? null : node.height?.toDouble(),
      child: child,
    );

/// Sizes [child] as the engine sizes an image it draws for [node], through
/// the same render box the engine uses for its own images.
///
/// The sized child reports no min-content width, so it shrinks to a table
/// column, as a browser shrinks an image with a percentage `max-width`; its
/// max-content width is the child's own.
///
/// When [node]'s `width` is a percentage ([MarkdownImageRequest.widthFraction]
/// is non-null), [child] takes that share of the width its parent offers, with
/// [ImageNode.height] as a maximum height: under an unbounded width the child
/// keeps its natural size, and dry-layout queries answer with the child's
/// own, so the result is safe in table cells. Without a percentage width the
/// box lays [child] out as it is.
///
/// When [node] has a percentage width, [child] takes no pixel width or height
/// of its own, because this function applies [ImageNode.height] as a cap: a
/// child sized from `node.width` or `node.height` overrides the percentage or
/// turns the cap into a fixed height. A 4:1 image at `width="50%" height="60"`
/// in a 400-pixel column is 200x50 here, as the engine draws it, and 200x60 if
/// [child] takes `height: 60`. Without a percentage, [child] takes
/// `node.width` and `node.height` as it likes.
///
/// It sizes only. A standalone image paragraph already places builder output
/// by the image's `align`; wrapping the child in an [Align] as well is not
/// needed. Wrap a child once: two calls nest two boxes, a share of a share.
/// The engine applies a percentage width only to the images it draws, not to
/// its refusal placeholders: a builder that wants the same result wraps only
/// the image it draws ([MarkdownImageRequest.refusal] is `null`).
///
/// ```dart
/// imageRequestBuilder: (BuildContext context, MarkdownImageRequest request) =>
///     request.refusal != null
///         ? null
///         : sizeMarkdownImage(request.node, MyImage(request.destination)),
/// ```
Widget sizeMarkdownImage(ImageNode node, Widget child) =>
    percentSizedImage(markdownPercentFraction(node.widthText), node, child);

/// The engine's image box: it sizes [child] to [fraction] of the width its
/// parent offers, as an HTML `width="50%"` image with `height: auto` does,
/// and caps its height at [maxHeight] when set; with no [fraction] it lays
/// [child] out as it is and [maxHeight] does not apply.
///
/// The box reports no min-content width in either mode, so a table column
/// shrinks it. Under an unbounded width there is no container to take a
/// percentage of, so the child keeps its natural size; the max-content width
/// is the child's natural width for the same reason. The engine applies it
/// only through [percentSizedImage].
@visibleForTesting
final class MarkdownPercentSizedImage extends SingleChildRenderObjectWidget {
  /// Creates a [MarkdownPercentSizedImage].
  const MarkdownPercentSizedImage({
    super.key,
    required this.fraction,
    this.maxHeight,
    required Widget super.child,
  });

  /// Share of the available width, in `(0, 1]`, or `null` to lay the child
  /// out as it is.
  final double? fraction;

  /// Largest height the child may take under a [fraction], or `null` for no
  /// cap.
  final double? maxHeight;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      RenderPercentSizedImage(fraction, maxHeight);

  @override
  void updateRenderObject(
    BuildContext context,
    covariant RenderPercentSizedImage renderObject,
  ) {
    renderObject
      ..fraction = fraction
      ..maxHeight = maxHeight;
  }
}

/// Render object behind [MarkdownPercentSizedImage].
final class RenderPercentSizedImage extends RenderProxyBox {
  RenderPercentSizedImage(this._fraction, this._maxHeight);

  double? _fraction;
  double? _maxHeight;

  set fraction(double? value) {
    if (_fraction != value) {
      _fraction = value;
      markNeedsLayout();
    }
  }

  set maxHeight(double? value) {
    if (_maxHeight != value) {
      _maxHeight = value;
      markNeedsLayout();
    }
  }

  BoxConstraints _childConstraints(BoxConstraints c) {
    final double? fraction = _fraction;
    if (fraction == null) {
      return c;
    }
    final double cap = _maxHeight == null
        ? c.maxHeight
        : math.min(c.maxHeight, _maxHeight!);
    final double minHeight = math.min(c.minHeight, cap);
    if (!c.hasBoundedWidth) {
      return BoxConstraints(
        minWidth: c.minWidth,
        minHeight: minHeight,
        maxHeight: cap,
      );
    }
    final double width = (c.maxWidth * fraction).clamp(c.minWidth, c.maxWidth);
    return BoxConstraints(
      minWidth: width,
      maxWidth: width,
      minHeight: minHeight,
      maxHeight: cap,
    );
  }

  @override
  double computeMinIntrinsicWidth(double height) => 0.0;

  @override
  void performLayout() {
    final RenderBox? child = this.child;
    if (child == null) {
      size = constraints.smallest;
      return;
    }
    child.layout(_childConstraints(constraints), parentUsesSize: true);
    size = constraints.constrain(child.size);
  }

  @override
  Size computeDryLayout(BoxConstraints constraints) {
    final RenderBox? child = this.child;
    if (child == null) {
      return constraints.smallest;
    }
    return constraints.constrain(
      child.getDryLayout(_childConstraints(constraints)),
    );
  }

  @override
  double? computeDryBaseline(
    BoxConstraints constraints,
    TextBaseline baseline,
  ) => child?.getDryBaseline(_childConstraints(constraints), baseline);
}
