import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaction_studio/features/studio/recording_controller.dart';
import 'package:reaction_studio/features/studio/teleprompter.dart';

void main() {
  final panel = find.byKey(const Key('prompt-panel'));
  final resize = find.byKey(const Key('prompt-resize'));
  final move = find.byKey(const Key('prompt-handle'));
  final reader = find.byType(Scrollable);
  final script = List.generate(18, (i) => 'Line $i reads like this.').join('\n');
  late TeleprompterSettings settings;
  late List<int?> edits;
  setUp(() {
    edits = [];
    settings = TeleprompterSettings(script: script);
  });
  Future<void> open(WidgetTester tester, {double width = 328, double height = 565, Widget? lyrics}) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: width,
              height: height,
              child: StatefulBuilder(
                builder: (context, update) => Teleprompter(
                  settings: settings,
                  state: RecState.idle,
                  lyrics: lyrics,
                  onEdit: edits.add,
                  onPanelChanged: (v) => update(() => settings = v),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('dragging the corner stretches both axes, dragging the bar moves without resizing', (tester) async {
    await open(tester);
    final initial = tester.getRect(panel);
    final bounds = tester.getRect(find.byType(Teleprompter));
    await tester.drag(resize, const Offset(-60, 96));
    await tester.pumpAndSettle();
    final sized = tester.getRect(panel);
    expect(sized.topLeft, initial.topLeft);
    expect(sized.width, closeTo(initial.width - 60, 1));
    expect(sized.height, closeTo(initial.height + 96, 1));
    expect(settings.panelWidth, lessThan(1));
    expect(settings.panelHeight, greaterThan(0));
    await tester.drag(move, const Offset(35, 65));
    await tester.pumpAndSettle();
    final moved = tester.getRect(panel);
    expect(moved.size, sized.size);
    expect(moved.topLeft, sized.topLeft + const Offset(35, 65));
    await tester.drag(resize, const Offset(700, 700));
    await tester.pumpAndSettle();
    expect(tester.getRect(panel), bounds);
    await tester.drag(resize, const Offset(-700, -700));
    await tester.pumpAndSettle();
    expect(tester.getSize(panel).width, greaterThanOrEqualTo(176));
    expect(tester.getSize(panel).height, greaterThanOrEqualTo(104));
    await tester.tap(find.byTooltip('Edit teleprompter'));
    expect(edits, [null]);
  });

  testWidgets('two fingers resize over the scrolling text without playing or editing', (tester) async {
    await open(tester);
    final initial = tester.getSize(panel);
    final center = tester.getCenter(reader);
    final a = await tester.startGesture(center - const Offset(70, 25), pointer: 11);
    final b = await tester.startGesture(center + const Offset(70, 25), pointer: 12);
    await tester.pump();
    await a.moveTo(center - const Offset(48, 15));
    await b.moveTo(center + const Offset(48, 15));
    await tester.pump();
    await a.up();
    await b.up();
    await tester.pumpAndSettle();
    final size = tester.getSize(panel);
    expect(size.width, lessThan(initial.width - 50));
    expect(size.height, lessThan(initial.height - 30));
    expect(edits, isEmpty);
    expect(find.byTooltip('Play script'), findsOneWidget);
    expect(tester.state<ScrollableState>(reader).position.pixels, 0);
    await tester.drag(reader, const Offset(0, -64));
    await tester.pumpAndSettle();
    expect(tester.state<ScrollableState>(reader).position.pixels, greaterThan(20));
    expect(tester.getSize(panel), size);
  });

  testWidgets('double tap edits the word under the finger, single tap plays', (tester) async {
    await open(tester);
    final text = tester.getTopLeft(find.text(script));
    final point = text + const Offset(45, 12);
    await tester.tapAt(point);
    await tester.pump(const Duration(milliseconds: 85));
    await tester.tapAt(point);
    await tester.pump(const Duration(milliseconds: 400));
    expect(edits.single, inInclusiveRange(1, 6));
    expect(find.byTooltip('Play script'), findsOneWidget);
    await tester.tapAt(point);
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byTooltip('Pause script'), findsOneWidget);
    expect(edits, hasLength(1));
  });

  testWidgets('a narrow viewfinder still fits the handles and lyric settings', (tester) async {
    await open(tester, width: 146, height: 104, lyrics: const Text('Cue'));
    await tester.drag(resize, const Offset(200, 400));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(tester.getSize(panel), const Size(146, 104));
    await tester.tap(find.byTooltip('Edit teleprompter'));
    expect(edits, [null]);
  });
}
