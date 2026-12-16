import 'dart:async';
import 'dart:convert' show utf8;
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';

final Uint8List _transparentPng1x1 = _makeTransparentPng1x1();

// Shared across tests in this isolate so NetworkImage's cached static client
// always routes through the active test's handlers.
final _FakeHttpClient _fakeHttpClient = _FakeHttpClient();

Uint8List _makeTransparentPng1x1() {
  int crc32(List<int> type, List<int> data) {
    int crc = 0xFFFFFFFF;
    for (final int byte in type) {
      crc ^= byte;
      for (int k = 0; k < 8; k++) {
        crc = (crc & 1) != 0 ? (crc >>> 1) ^ 0xEDB88320 : (crc >>> 1);
      }
    }
    for (final int byte in data) {
      crc ^= byte;
      for (int k = 0; k < 8; k++) {
        crc = (crc & 1) != 0 ? (crc >>> 1) ^ 0xEDB88320 : (crc >>> 1);
      }
    }
    return (crc ^ 0xFFFFFFFF) & 0xFFFFFFFF;
  }

  void writeUint32(BytesBuilder out, int value) {
    out.add(<int>[
      (value >> 24) & 0xFF,
      (value >> 16) & 0xFF,
      (value >> 8) & 0xFF,
      value & 0xFF,
    ]);
  }

  void writeChunk(BytesBuilder out, String typeName, List<int> data) {
    final List<int> type = typeName.codeUnits;
    writeUint32(out, data.length);
    out.add(type);
    out.add(data);
    writeUint32(out, crc32(type, data));
  }

  final BytesBuilder out = BytesBuilder(copy: false);
  out.add(const <int>[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
  final ByteData ihdr = ByteData(13)
    ..setUint32(0, 1)
    ..setUint32(4, 1)
    ..setUint8(8, 8)
    ..setUint8(9, 6)
    ..setUint8(10, 0)
    ..setUint8(11, 0)
    ..setUint8(12, 0);
  writeChunk(out, 'IHDR', ihdr.buffer.asUint8List());
  writeChunk(out, 'IDAT', zlib.encode(const <int>[0, 0, 0, 0, 0]));
  writeChunk(out, 'IEND', const <int>[]);
  return out.toBytes();
}

final class _FakeHttpHeaders implements HttpHeaders {
  @override
  void add(String name, Object value, {bool preserveHeaderCase = false}) {}

  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {}

  @override
  String? value(String name) => null;

  @override
  void forEach(void Function(String name, List<String> values) action) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _FakeHttpClientResponse extends Stream<List<int>>
    implements HttpClientResponse {
  _FakeHttpClientResponse.bytes({
    required this.statusCode,
    required List<int> bytes,
  }) : _stream = bytes.isEmpty
           ? const Stream<List<int>>.empty()
           : Stream<List<int>>.value(bytes),
       contentLength = bytes.length;

  _FakeHttpClientResponse.held({
    required this.statusCode,
    required Future<List<int>> futureBytes,
  }) : _stream = Stream<List<int>>.fromFuture(futureBytes),
       contentLength = -1;

  final Stream<List<int>> _stream;
  final _FakeHttpHeaders _headers = _FakeHttpHeaders();

  @override
  final int statusCode;

  @override
  final int contentLength;

  @override
  HttpClientResponseCompressionState get compressionState =>
      HttpClientResponseCompressionState.notCompressed;

  @override
  HttpHeaders get headers => _headers;

  @override
  bool get isRedirect => false;

  @override
  bool get persistentConnection => false;

  @override
  String get reasonPhrase => '';

  @override
  List<RedirectInfo> get redirects => const <RedirectInfo>[];

  @override
  List<Cookie> get cookies => const <Cookie>[];

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    return _stream.listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _FakeHttpClientRequest implements HttpClientRequest {
  _FakeHttpClientRequest(this._response);

  final _FakeHttpClientResponse _response;
  final _FakeHttpHeaders _headers = _FakeHttpHeaders();

  @override
  HttpHeaders get headers => _headers;

  @override
  Future<HttpClientResponse> close() async => _response;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _FakeHttpClient implements HttpClient {
  final Map<String, _FakeHttpClientResponse Function()> handlers =
      <String, _FakeHttpClientResponse Function()>{};
  final List<Uri> requestedUrls = <Uri>[];

  @override
  bool autoUncompress = true;

  void reset() {
    handlers.clear();
    requestedUrls.clear();
  }

  @override
  Future<HttpClientRequest> getUrl(Uri url) async {
    requestedUrls.add(url);
    final _FakeHttpClientResponse Function()? handler =
        handlers[url.toString()];
    final _FakeHttpClientResponse response =
        handler?.call() ??
        _FakeHttpClientResponse.bytes(
          statusCode: HttpStatus.notFound,
          bytes: const <int>[],
        );
    return _FakeHttpClientRequest(response);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> _pumpView(
  WidgetTester tester,
  String source, {
  MarkdownOptions options = const MarkdownOptions(),
  MarkdownBuilderDelegates delegates = const MarkdownBuilderDelegates(),
  bool remoteImagesApproved = false,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: MarkdownView(
          source,
          options: options,
          delegates: delegates,
          remoteImagesApproved: remoteImagesApproved,
          selectable: false,
        ),
      ),
    ),
  );
  await tester.pump();
}

Future<void> _waitForImageStream(
  WidgetTester tester,
  Finder imageFinder, {
  VoidCallback? trigger,
  bool Function()? isDone,
}) async {
  final Element imageElement = imageFinder.evaluate().single;
  final ImageProvider provider = (imageElement.widget as Image).image;
  final ImageConfiguration config = createLocalImageConfiguration(imageElement);
  bool settled = isDone?.call() ?? false;
  final ImageStream stream = provider.resolve(config);
  late final ImageStreamListener listener;
  listener = ImageStreamListener(
    (ImageInfo _, bool _) => settled = true,
    onError: (Object _, StackTrace? _) => settled = true,
  );
  stream.addListener(listener);
  try {
    trigger?.call();
    await tester.pump();
    if (!settled && (isDone?.call() ?? false)) {
      settled = true;
    }
    for (int attempt = 0; attempt < 100 && !settled; attempt++) {
      await tester.runAsync(() async {
        final Completer<void> tick = Completer<void>();
        final ImageStreamListener wake = ImageStreamListener(
          (ImageInfo _, bool _) {
            settled = true;
            if (!tick.isCompleted) {
              tick.complete();
            }
          },
          onError: (Object _, StackTrace? _) {
            settled = true;
            if (!tick.isCompleted) {
              tick.complete();
            }
          },
        );
        stream.addListener(wake);
        try {
          if (!settled) {
            await tick.future.timeout(
              const Duration(milliseconds: 20),
              onTimeout: () {},
            );
          }
        } finally {
          stream.removeListener(wake);
        }
      });
      await tester.pump();
      if (!settled && (isDone?.call() ?? false)) {
        settled = true;
      }
    }
  } finally {
    stream.removeListener(listener);
  }
  expect(settled, isTrue);
  await tester.pump();
}

void main() {
  setUp(() {
    _fakeHttpClient.reset();
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
  });

  tearDown(() {
    _fakeHttpClient.reset();
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
  });

  group('Image source states [difference: image-sources]', () {
    testWidgets('HTTP 200 PNG loads and mounts a decoded image frame', (
      WidgetTester tester,
    ) async {
      await HttpOverrides.runZoned(() async {
        _fakeHttpClient.handlers['https://img.example/ok.png'] = () =>
            _FakeHttpClientResponse.bytes(
              statusCode: HttpStatus.ok,
              bytes: _transparentPng1x1,
            );

        await _pumpView(
          tester,
          '![](https://img.example/ok.png)',
          delegates: const MarkdownBuilderDelegates(
            imagePolicy: MarkdownImagePolicy.load,
          ),
        );
        // Before decode completes, an unsized Image lays out at 0x0, which
        // SliverMultiBoxAdaptorElement.debugVisitOnstageChildren treats as
        // offstage at scrollOffset 0.0; inspect the mounted widget with
        // skipOffstage: false, then verify it is onstage once decoded.
        final Finder mountedImage = find.byType(Image, skipOffstage: false);
        final Finder mountedRawImage = find.byType(
          RawImage,
          skipOffstage: false,
        );
        expect(mountedImage, findsOneWidget);
        bool hasDecodedFrame() =>
            mountedRawImage.evaluate().isNotEmpty &&
            tester.widget<RawImage>(mountedRawImage).image != null;
        if (!hasDecodedFrame()) {
          await _waitForImageStream(
            tester,
            mountedImage,
            isDone: hasDecodedFrame,
          );
        }

        expect(find.byType(Image), findsOneWidget);
        final RawImage raw = tester.widget<RawImage>(find.byType(RawImage));
        expect(raw.image, isNotNull);
        expect(raw.image!.width, equals(1));
        expect(raw.image!.height, equals(1));
        expect(find.text('Image unavailable'), findsNothing);
        expect(find.text('Remote image blocked'), findsNothing);
        expect(
          _fakeHttpClient.requestedUrls,
          equals(<Uri>[Uri.parse('https://img.example/ok.png')]),
        );
      }, createHttpClient: (_) => _fakeHttpClient);
    });

    testWidgets('HTTP 404 renders the network error placeholder card', (
      WidgetTester tester,
    ) async {
      // Mutation: drop errorBuilder from Image.network in _drawImage.
      await HttpOverrides.runZoned(() async {
        _fakeHttpClient.handlers['https://img.example/missing.png'] = () =>
            _FakeHttpClientResponse.bytes(
              statusCode: HttpStatus.notFound,
              bytes: const <int>[],
            );

        await _pumpView(
          tester,
          '![](https://img.example/missing.png)',
          delegates: const MarkdownBuilderDelegates(
            imagePolicy: MarkdownImagePolicy.load,
          ),
        );
        if (find.text('Image unavailable').evaluate().isEmpty) {
          await tester.pump();
        }
        if (find.text('Image unavailable').evaluate().isEmpty) {
          await _waitForImageStream(
            tester,
            find.byType(Image, skipOffstage: false),
            isDone: () => find.text('Image unavailable').evaluate().isNotEmpty,
          );
        }

        expect(tester.takeException(), isNull);
        expect(find.text('Image unavailable'), findsOneWidget);
        expect(find.text('img.example'), findsOneWidget);
        expect(
          _fakeHttpClient.requestedUrls,
          equals(<Uri>[Uri.parse('https://img.example/missing.png')]),
        );
      }, createHttpClient: (_) => _fakeHttpClient);
    });

    testWidgets(
      'held response mounts Image while open and decodes once completed',
      (WidgetTester tester) async {
        await HttpOverrides.runZoned(() async {
          final Completer<List<int>> bytesCompleter = Completer<List<int>>();
          addTearDown(() {
            if (!bytesCompleter.isCompleted) {
              bytesCompleter.complete(_transparentPng1x1);
            }
          });
          _fakeHttpClient.handlers['https://img.example/held.png'] = () =>
              _FakeHttpClientResponse.held(
                statusCode: HttpStatus.ok,
                futureBytes: bytesCompleter.future,
              );

          await _pumpView(
            tester,
            '![](https://img.example/held.png)',
            delegates: const MarkdownBuilderDelegates(
              imagePolicy: MarkdownImagePolicy.load,
            ),
          );

          final Finder mountedImage = find.byType(Image, skipOffstage: false);
          final Finder mountedRawImage = find.byType(
            RawImage,
            skipOffstage: false,
          );
          expect(mountedImage, findsOneWidget);
          expect(mountedRawImage, findsOneWidget);
          expect(tester.widget<RawImage>(mountedRawImage).image, isNull);
          expect(
            find.text('Image unavailable', skipOffstage: false),
            findsNothing,
          );
          expect(find.text('img.example', skipOffstage: false), findsNothing);

          await _waitForImageStream(
            tester,
            mountedImage,
            trigger: () => bytesCompleter.complete(_transparentPng1x1),
            isDone: () =>
                mountedRawImage.evaluate().isNotEmpty &&
                tester.widget<RawImage>(mountedRawImage).image != null,
          );

          expect(find.byType(Image), findsOneWidget);
          final RawImage raw = tester.widget<RawImage>(find.byType(RawImage));
          expect(raw.image, isNotNull);
          expect(raw.image!.width, equals(1));
          expect(raw.image!.height, equals(1));
          expect(find.text('Image unavailable'), findsNothing);
          expect(
            _fakeHttpClient.requestedUrls,
            equals(<Uri>[Uri.parse('https://img.example/held.png')]),
          );
        }, createHttpClient: (_) => _fakeHttpClient);
      },
    );

    testWidgets('disallowed URL reports disallowedUrl refusal and card', (
      WidgetTester tester,
    ) async {
      // Mutation: map MarkdownImageRefusal.disallowedUrl to a blank or loading
      // widget in _drawImage.
      await HttpOverrides.runZoned(() async {
        MarkdownImageRefusal? seenRefusal;
        await _pumpView(
          tester,
          '![bad](javascript:alert(1))',
          delegates: MarkdownBuilderDelegates(
            imageRequestBuilder:
                (BuildContext context, MarkdownImageRequest request) {
                  seenRefusal = request.refusal;
                  return const Text('custom-refusal');
                },
          ),
        );
        expect(seenRefusal, equals(MarkdownImageRefusal.disallowedUrl));
        expect(find.text('custom-refusal'), findsOneWidget);

        await _pumpView(tester, '![bad](javascript:alert(1))');
        expect(find.text('bad'), findsOneWidget);
        expect(find.text('Disallowed URL scheme'), findsOneWidget);
        expect(_fakeHttpClient.requestedUrls, isEmpty);
      }, createHttpClient: (_) => _fakeHttpClient);
    });

    testWidgets(
      'blocked remote image reports remoteBlocked refusal and blocked card',
      (WidgetTester tester) async {
        // Mutation: drop the MarkdownImageRefusal.remoteBlocked case in
        // _drawImage.
        await HttpOverrides.runZoned(() async {
          MarkdownImageRefusal? seenRefusal;
          await _pumpView(
            tester,
            '![](https://img.example/blocked.png)',
            delegates: MarkdownBuilderDelegates(
              imageRequestBuilder:
                  (BuildContext context, MarkdownImageRequest request) {
                    seenRefusal = request.refusal;
                    return const Text('custom-blocked');
                  },
            ),
          );
          expect(seenRefusal, equals(MarkdownImageRefusal.remoteBlocked));
          expect(find.text('custom-blocked'), findsOneWidget);

          await _pumpView(tester, '![](https://img.example/blocked.png)');
          expect(find.text('Remote image blocked'), findsOneWidget);
          expect(find.text('img.example'), findsOneWidget);
          expect(find.text('Load remote images'), findsNothing);
          expect(_fakeHttpClient.requestedUrls, isEmpty);
        }, createHttpClient: (_) => _fakeHttpClient);
      },
    );

    testWidgets(
      'unapproved remote image reports remoteNeedsApproval and approval action',
      (WidgetTester tester) async {
        // Mutation: drop the MarkdownImageRefusal.remoteNeedsApproval case in
        // _drawImage.
        await HttpOverrides.runZoned(() async {
          MarkdownImageRefusal? seenRefusal;
          await _pumpView(
            tester,
            '![ask](https://img.example/ask.png)',
            remoteImagesApproved: false,
            delegates: MarkdownBuilderDelegates(
              imagePolicy: MarkdownImagePolicy.ask,
              imageRequestBuilder:
                  (BuildContext context, MarkdownImageRequest request) {
                    seenRefusal = request.refusal;
                    return const Text('custom-ask');
                  },
            ),
          );
          expect(seenRefusal, equals(MarkdownImageRefusal.remoteNeedsApproval));
          expect(find.text('custom-ask'), findsOneWidget);

          int approveCalls = 0;
          await _pumpView(
            tester,
            '![ask](https://img.example/ask.png)',
            remoteImagesApproved: false,
            delegates: MarkdownBuilderDelegates(
              imagePolicy: MarkdownImagePolicy.ask,
              onLoadRemoteImages: () => approveCalls++,
            ),
          );
          expect(find.text('ask'), findsOneWidget);
          expect(find.text('img.example'), findsOneWidget);
          expect(find.text('Load remote images'), findsOneWidget);
          await tester.tap(find.text('Load remote images'));
          await tester.pump();
          expect(approveCalls, equals(1));
          expect(_fakeHttpClient.requestedUrls, isEmpty);
        }, createHttpClient: (_) => _fakeHttpClient);
      },
    );

    testWidgets(
      'relative path renders Local image card without builder and calls imageBuilder when set',
      (WidgetTester tester) async {
        // Mutation: route relative paths through Image.network in _drawImage.
        await HttpOverrides.runZoned(() async {
          await _pumpView(tester, '![](assets/diagram.png)');
          expect(find.text('Local image'), findsOneWidget);
          expect(find.text('assets/diagram.png'), findsOneWidget);
          expect(_fakeHttpClient.requestedUrls, isEmpty);

          ImageNode? builtNode;
          await _pumpView(
            tester,
            '![loc](assets/diagram.png)',
            delegates: MarkdownBuilderDelegates(
              imageBuilder: (BuildContext context, ImageNode node) {
                builtNode = node;
                return Text('built:${node.destination}');
              },
            ),
          );
          expect(builtNode, isNotNull);
          expect(builtNode!.alt, equals('loc'));
          expect(builtNode!.destination, equals('assets/diagram.png'));
          expect(find.text('built:assets/diagram.png'), findsOneWidget);
          expect(find.text('Local image'), findsNothing);
          expect(_fakeHttpClient.requestedUrls, isEmpty);
        }, createHttpClient: (_) => _fakeHttpClient);
      },
    );

    testWidgets('broken data:image URI renders inline decode error card', (
      WidgetTester tester,
    ) async {
      // Mutation: drop errorBuilder from Image.memory in _drawImage.
      await HttpOverrides.runZoned(() async {
        await _pumpView(
          tester,
          '![broken-data](data:image/png;base64,AAAA)',
          options: const MarkdownOptions(
            urlPolicy: MarkdownUrlPolicy.strict(allowSafeImageDataUrls: true),
          ),
        );
        if (find.text('Unable to decode inline image').evaluate().isEmpty) {
          await tester.pump();
        }
        if (find.text('Unable to decode inline image').evaluate().isEmpty) {
          await _waitForImageStream(
            tester,
            find.byType(Image, skipOffstage: false),
            isDone: () => find
                .text('Unable to decode inline image')
                .evaluate()
                .isNotEmpty,
          );
        }

        expect(tester.takeException(), isNull);
        expect(find.text('broken-data'), findsOneWidget);
        expect(find.text('Unable to decode inline image'), findsOneWidget);
        expect(_fakeHttpClient.requestedUrls, isEmpty);
      }, createHttpClient: (_) => _fakeHttpClient);
    });

    testWidgets(
      'remote SVG answered 200 renders error card after codec decode failure',
      (WidgetTester tester) async {
        // Mutation: drop errorBuilder from Image.network in _drawImage.
        await HttpOverrides.runZoned(() async {
          _fakeHttpClient.handlers['https://img.example/diagram.svg'] = () =>
              _FakeHttpClientResponse.bytes(
                statusCode: HttpStatus.ok,
                bytes: utf8.encode(
                  '<svg xmlns="http://www.w3.org/2000/svg" width="10" height="10"></svg>',
                ),
              );

          await _pumpView(
            tester,
            '![](https://img.example/diagram.svg)',
            delegates: const MarkdownBuilderDelegates(
              imagePolicy: MarkdownImagePolicy.load,
            ),
          );
          if (find.text('Image unavailable').evaluate().isEmpty) {
            await tester.pump();
          }
          if (find.text('Image unavailable').evaluate().isEmpty) {
            await _waitForImageStream(
              tester,
              find.byType(Image, skipOffstage: false),
              isDone: () =>
                  find.text('Image unavailable').evaluate().isNotEmpty,
            );
          }

          expect(tester.takeException(), isNull);
          expect(find.text('Image unavailable'), findsOneWidget);
          expect(find.text('img.example'), findsOneWidget);
          expect(
            _fakeHttpClient.requestedUrls,
            equals(<Uri>[Uri.parse('https://img.example/diagram.svg')]),
          );
        }, createHttpClient: (_) => _fakeHttpClient);
      },
    );
  });
}
