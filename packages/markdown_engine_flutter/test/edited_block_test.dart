// A block edited between unchanged neighbours keeps its blockId, so its row
// updates in place: a builder's State survives the edit and must take the
// new node in didUpdateWidget, built-in builders show the new content, and a
// selection survives only while the selected characters keep their offsets.
//
// Each test names the mutation that fails it.
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart'
    show
        SelectAllSelectionEvent,
        Selectable,
        SelectionRegistrar,
        SelectionStatus;
import 'package:flutter/services.dart' show MethodCall, SystemChannels;
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show MarkdownParagraphLeaf, RenderMarkdownParagraph;
import 'package:tex_math_flutter/tex_math_flutter.dart' show TexMath;

const IncrementalMarkdownParser _parser = IncrementalMarkdownParser();

/// One incremental key replacing `[at, at + removed)` of [r]'s source.
IncrementalParseResult _key(
  IncrementalParseResult r,
  int at,
  String inserted, {
  int removed = 0,
}) {
  final String src = r.document.source;
  return _parser.parseIncremental(
    src.substring(0, at) + inserted + src.substring(at + removed),
    previousResult: r,
    editStartOffset: at,
    editOldEndOffset: at + removed,
    editNewEndOffset: at + inserted.length,
  );
}

Widget _host(MarkdownDocument doc, {MarkdownBuilderDelegates? delegates}) {
  return MaterialApp(
    home: Scaffold(
      body: SizedBox(
        width: 800,
        height: 600,
        child: MarkdownView.document(
          document: doc,
          delegates: delegates ?? const MarkdownBuilderDelegates(),
        ),
      ),
    ),
  );
}

/// A consumer code builder whose State records its lifecycle. With
/// [reactsInDidUpdate] it shows the code of its current node; without it, it
/// shows the code it read in initState.
final class _CodeProbe extends StatefulWidget {
  const _CodeProbe({required this.node, required this.reactsInDidUpdate});

  final CodeBlockNode node;
  final bool reactsInDidUpdate;

  @override
  State<_CodeProbe> createState() => _CodeProbeState();
}

final class _CodeProbeState extends State<_CodeProbe> {
  static final List<_CodeProbeState> created = <_CodeProbeState>[];
  late String shown;
  final List<String> updates = <String>[];

  @override
  void initState() {
    super.initState();
    created.add(this);
    shown = widget.node.literal.trim();
  }

  @override
  void didUpdateWidget(_CodeProbe oldWidget) {
    super.didUpdateWidget(oldWidget);
    updates.add(widget.node.literal.trim());
    if (widget.reactsInDidUpdate) {
      shown = widget.node.literal.trim();
    }
  }

  @override
  Widget build(BuildContext context) => Text('code:$shown');
}

MarkdownBuilderDelegates _codeDelegates({required bool reacts}) =>
    MarkdownBuilderDelegates(
      codeBlockBuilder: (BuildContext context, CodeBlockNode node) =>
          _CodeProbe(node: node, reactsInDidUpdate: reacts),
    );

String? _copied;

void _mockClipboard() {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(SystemChannels.platform, (
        MethodCall call,
      ) async {
        if (call.method == 'Clipboard.setData') {
          _copied =
              (call.arguments as Map<Object?, Object?>)['text'] as String?;
        }
        return null;
      });
  addTearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
  });
}

Future<String> _copy(WidgetTester tester, FocusNode focus) async {
  _copied = null;
  Actions.invoke(focus.context!, CopySelectionTextIntent.copy);
  await tester.pump();
  return _copied ?? '';
}

/// Drags across the whole text of the paragraph leaf holding [plain].
Future<void> _selectLeaf(WidgetTester tester, String plain) async {
  final Rect rect = tester.getRect(
    find.byWidgetPredicate(
      (Widget w) => w is MarkdownParagraphLeaf && w.plainText == plain,
    ),
  );
  final TestGesture g = await tester.createGesture(
    kind: PointerDeviceKind.mouse,
  );
  await g.down(rect.centerLeft + const Offset(1, 0));
  await tester.pump();
  await g.moveTo(rect.centerRight - const Offset(1, 0));
  await tester.pump();
  await g.up();
  await tester.pump();
}

/// Records the selectables registered with it.
final class _RecordingRegistrar implements SelectionRegistrar {
  final List<Selectable> live = <Selectable>[];

  @override
  void add(Selectable selectable) => live.add(selectable);

  @override
  void remove(Selectable selectable) => live.remove(selectable);
}

void main() {
  setUp(_CodeProbeState.created.clear);

  // Mutation: give the edited block the dirty window's fresh id again
  // (return `rebindBlockIdsWithAllocator(next, allocateId)` for a changed
  // block in `pairSingleWindowBlock`); the row remounts and a new State is
  // created at every key.
  testWidgets('a consumer code builder keeps its State across a key in its '
      'fence and sees the new code in didUpdateWidget', (
    WidgetTester tester,
  ) async {
    const String src = 'intro\n\n```dart\nint a;\n```\n\nafter\n';
    final IncrementalParseResult r0 = _parser.parseIncremental(src);
    await tester.pumpWidget(
      _host(r0.document, delegates: _codeDelegates(reacts: true)),
    );
    expect(_CodeProbeState.created, hasLength(1));
    final _CodeProbeState state = _CodeProbeState.created.single;
    final Element row = tester.element(find.byType(_CodeProbe));

    final IncrementalParseResult r1 = _key(r0, src.indexOf(' a;'), 'b');
    await tester.pumpWidget(
      _host(r1.document, delegates: _codeDelegates(reacts: true)),
    );
    expect(_CodeProbeState.created, hasLength(1));
    expect(identical(tester.state(find.byType(_CodeProbe)), state), isTrue);
    expect(identical(tester.element(find.byType(_CodeProbe)), row), isTrue);
    expect(state.updates.last, 'intb a;');
    expect(find.text('code:intb a;'), findsOneWidget);
  });

  // The failure mode a builder that ignores didUpdateWidget meets, and the
  // fix. Mutation: as above (a remount hides the stale content).
  testWidgets('a builder that reads its node only in initState shows the old '
      'code after a key; one that reacts in didUpdateWidget shows the new', (
    WidgetTester tester,
  ) async {
    const String src = 'intro\n\n```\nold\n```\n\nafter\n';
    for (final bool reacts in <bool>[false, true]) {
      final IncrementalParseResult r0 = _parser.parseIncremental(src);
      await tester.pumpWidget(
        _host(r0.document, delegates: _codeDelegates(reacts: reacts)),
      );
      final IncrementalParseResult r1 = _key(
        r0,
        src.indexOf('old'),
        'new',
        removed: 3,
      );
      await tester.pumpWidget(
        _host(r1.document, delegates: _codeDelegates(reacts: reacts)),
      );
      expect(
        find.text(reacts ? 'code:new' : 'code:old'),
        findsOneWidget,
        reason: 'reacts: $reacts',
      );
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });

  group('built-in builders show the edited content', () {
    // Mutation: build the math block from a value read once per row (cache
    // the TexMath widget by blockId).
    testWidgets('a math block', (WidgetTester tester) async {
      const String src = 'intro\n\n\$\$\nx+1\n\$\$\n\nafter\n';
      final IncrementalParseResult r0 = _parser.parseIncremental(src);
      await tester.pumpWidget(_host(r0.document));
      final IncrementalParseResult r1 = _key(
        r0,
        src.indexOf('1'),
        '2',
        removed: 1,
      );
      expect(r1.document.blocks[1].blockId, r0.document.blocks[1].blockId);
      await tester.pumpWidget(_host(r1.document));
      final TexMath math = tester.widget<TexMath>(find.byType(TexMath));
      expect(math.source, 'x+2');
    });

    // Mutation: drop the `initiallyOpen` comparison from
    // `_MarkdownDetailsBlockState.didUpdateWidget`.
    testWidgets('editing <details> to <details open> opens it', (
      WidgetTester tester,
    ) async {
      const String src =
          'intro\n\n<details>\n<summary>More</summary>\n\nHidden body\n\n'
          '</details>\n\nafter\n';
      final IncrementalParseResult r0 = _parser.parseIncremental(src);
      await tester.pumpWidget(_host(r0.document));
      expect(find.textContaining('Hidden body'), findsNothing);
      final IncrementalParseResult r1 = _key(
        r0,
        src.indexOf('<details>') + '<details'.length,
        ' open',
      );
      expect(r1.document.blocks[1].blockId, r0.document.blocks[1].blockId);
      await tester.pumpWidget(_host(r1.document));
      await tester.pumpAndSettle();
      expect(find.textContaining('Hidden body'), findsOneWidget);
    });
  });

  group('a reading view drops a selection in an edited block; a stream keeps '
      'it', () {
    // MarkdownView resets its selection on every new document, and the
    // edited paragraph's leaf renews its selectable when its block's
    // contentIdentity token changes; either alone clears this selection.
    // Mutation: drop both (remove the `resetSelectionState` call for a new
    // document in `_MarkdownViewState.didUpdateWidget`, and never renew in
    // the `selectionToken` setter), so the clamped selection stays on shifted
    // text.
    testWidgets('an edit before the selection in a reading-view paragraph '
        'clears it', (WidgetTester tester) async {
      _mockClipboard();
      final FocusNode focus = FocusNode();
      addTearDown(focus.dispose);
      const String src = 'intro\n\nalpha beta gamma\n\nafter\n';
      final IncrementalParseResult r0 = _parser.parseIncremental(src);
      Widget host(MarkdownDocument doc) => MaterialApp(
        home: Scaffold(
          body: SelectionArea(
            focusNode: focus,
            child: SizedBox(
              width: 800,
              height: 600,
              child: MarkdownView.document(document: doc),
            ),
          ),
        ),
      );
      Selectable selectableOf(String plain) => tester
          .renderObject<RenderMarkdownParagraph>(
            find.byWidgetPredicate(
              (Widget w) => w is MarkdownParagraphLeaf && w.plainText == plain,
            ),
          )
          .debugSelectable!;
      await tester.pumpWidget(host(r0.document));
      await _selectLeaf(tester, 'alpha beta gamma');
      expect(await _copy(tester, focus), 'alpha beta gamma');
      expect(
        selectableOf('alpha beta gamma').value.status,
        SelectionStatus.uncollapsed,
      );

      final IncrementalParseResult r1 = _key(r0, src.indexOf('alpha'), 'X');
      expect(r1.document.blocks[1].blockId, r0.document.blocks[1].blockId);
      await tester.pumpWidget(host(r1.document));
      expect(
        selectableOf('Xalpha beta gamma').value.status,
        SelectionStatus.none,
      );
      expect(await _copy(tester, focus), '');
    });

    // A standalone sliver keeps its selection across documents, so only the
    // leaf's token drops it. Mutation, one per case: leave out the
    // `selectionToken` argument at that leaf's `buildFastOrRichInlineText`
    // call in block_renderer.dart (the details summary, the figure caption,
    // the definition term, the HTML table caption), so the leaf clamps the
    // old selection onto the edited text.
    group('a summary, caption or term leaf drops its selection when its '
        'block is edited', () {
      final Map<String, String> cases = <String, String>{
        'details summary':
            '<details>\n<summary>alpha beta gamma</summary>\n\nbody\n'
            '</details>',
        'figure caption':
            '<figure>\n\nimg\n\n<figcaption>alpha beta gamma</figcaption>\n'
            '</figure>',
        'definition term': 'alpha beta gamma\n: definition',
        'HTML table caption':
            '<table><caption>alpha beta gamma</caption><tr><td>x</td></tr>'
            '</table>',
      };
      for (final MapEntry<String, String> c in cases.entries) {
        testWidgets(c.key, (WidgetTester tester) async {
          final String src = 'intro\n\n${c.value}\n\nafter\n';
          final IncrementalParseResult r0 = _parser.parseIncremental(src);
          Widget host(MarkdownDocument doc) => MaterialApp(
            home: Scaffold(
              body: SelectionArea(
                child: SizedBox(
                  width: 800,
                  height: 600,
                  child: CustomScrollView(
                    slivers: <Widget>[SliverMarkdownDocument(document: doc)],
                  ),
                ),
              ),
            ),
          );
          Selectable selectableOf(String plain) => tester
              .renderObject<RenderMarkdownParagraph>(
                find.byWidgetPredicate(
                  (Widget w) =>
                      w is MarkdownParagraphLeaf && w.plainText == plain,
                ),
              )
              .debugSelectable!;
          await tester.pumpWidget(host(r0.document));
          final Selectable before = selectableOf('alpha beta gamma');
          before.dispatchSelectionEvent(const SelectAllSelectionEvent());
          expect(before.value.status, SelectionStatus.uncollapsed);

          final IncrementalParseResult r1 = _key(r0, src.indexOf('alpha'), 'X');
          expect(r1.document.blocks[1].blockId, r0.document.blocks[1].blockId);
          await tester.pumpWidget(host(r1.document));
          final Selectable after = selectableOf('Xalpha beta gamma');
          expect(after.value.status, SelectionStatus.none);
          expect(after.getSelectedContent(), isNull);
        });
      }
    });

    // Mutations: never renew in the `selectionToken` setter, so a new token
    // keeps the stale selection; renew whenever the text changes, so a leaf
    // with a fixed token (a stream) drops its selection on an append.
    testWidgets('a leaf keeps its selectable across content changes while its '
        'token stays, and renews it unselected when the token changes', (
      WidgetTester tester,
    ) async {
      final _RecordingRegistrar registrar = _RecordingRegistrar();
      Widget leaf(String text, Object? token) => Directionality(
        textDirection: TextDirection.ltr,
        child: Align(
          alignment: Alignment.topLeft,
          child: MarkdownParagraphLeaf(
            text: TextSpan(text: text, style: const TextStyle(fontSize: 14)),
            plainText: text,
            textAlign: TextAlign.start,
            textDirection: TextDirection.ltr,
            textScaler: TextScaler.noScaling,
            registrar: registrar,
            selectionToken: token,
          ),
        ),
      );
      await tester.pumpWidget(leaf('streamed text', null));
      final Selectable first = registrar.live.single;
      first.dispatchSelectionEvent(const SelectAllSelectionEvent());
      expect(first.getSelectedContent()?.plainText, 'streamed text');

      await tester.pumpWidget(leaf('streamed text grows', null));
      expect(registrar.live.single, same(first));
      expect(first.getSelectedContent()?.plainText, 'streamed text');

      final Object edited = Object();
      await tester.pumpWidget(leaf('Streamed text grows', edited));
      final Selectable renewed = registrar.live.single;
      expect(renewed, isNot(same(first)));
      expect(renewed.value.status, SelectionStatus.none);
      expect(renewed.getSelectedContent(), isNull);
    });
  });
}
