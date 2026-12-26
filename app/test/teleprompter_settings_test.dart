import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaction_studio/app/theme.dart';
import 'package:reaction_studio/features/studio/teleprompter_settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _panel = TeleprompterSettings(
  script: 'Original notes',
  speed: .6,
  panelWidth: .7,
  panelHeight: .36,
  panelX: .85,
  panelY: .25,
);

(double, double, double, double) _geometry(TeleprompterSettings s) => (s.panelWidth, s.panelHeight, s.panelX, s.panelY);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('panel changes persist independently of the script and reading preferences', () async {
    SharedPreferences.setMockInitialValues({'teleprompter.script': 'Existing script', 'teleprompter.speed': .8});
    final prefs = await SharedPreferences.getInstance();
    expect(_geometry(TeleprompterSettings.read(prefs)), (.84, 0, .5, 0));
    await _panel.writePanel(prefs);
    final saved = TeleprompterSettings.read(prefs);
    expect(_geometry(saved), _geometry(_panel));
    expect((saved.script, saved.speed), ('Existing script', .8));
    final clamped = saved.copyWith(panelWidth: .1, panelHeight: 2, panelX: -1, panelY: 1.5);
    expect(_geometry(clamped), (.45, 1, 0, 1));
  });

  test('existing scripts start lower by default and keep a saved start position across resizes', () async {
    SharedPreferences.setMockInitialValues({'teleprompter.script': 'Existing script'});
    final prefs = await SharedPreferences.getInstance();
    final original = TeleprompterSettings.read(prefs);
    expect(original.startPosition, .65);
    await original.copyWith(startPosition: .95).write(prefs);
    await _panel.writePanel(prefs);
    expect(TeleprompterSettings.read(prefs).startPosition, .95);
    expect(original.copyWith(startPosition: 1.1).startPosition, 1);
    await prefs.setDouble('teleprompter.startPosition', -.2);
    expect(TeleprompterSettings.read(prefs).startPosition, 0);
  });

  Future<BuildContext> mount(WidgetTester tester) async {
    await tester.pumpWidget(MaterialApp(theme: buildTheme(), home: const Scaffold()));
    return tester.element(find.byType(Scaffold));
  }

  testWidgets('reset restores automatic sizing and top centre without changing the script', (tester) async {
    final context = await mount(tester);
    final result = editTeleprompter(context, _panel);
    await tester.pumpAndSettle();
    await tester.dragUntilVisible(find.text('Reset panel'), find.byType(ListView), const Offset(0, -150));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Reset panel'));
    await tester.pump();
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    final next = (await result)!;
    expect(_geometry(next), (.84, 0, .5, 0));
    expect((next.script, next.speed), (_panel.script, _panel.speed));
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await _panel.writePanel(prefs);
    await next.write(prefs);
    expect(_geometry(TeleprompterSettings.read(prefs)), (.84, 0, .5, 0));
  });

  testWidgets('floating mode requires a script and keeps in-app preferences intact', (tester) async {
    final context = await mount(tester);
    final initial = _panel.copyWith(script: '', voice: true, show: false, startPosition: .8);
    final result = editTeleprompter(context, initial, floating: true);
    await tester.pumpAndSettle();
    final action = find.widgetWithText(FilledButton, 'Float');
    expect(tester.widget<FilledButton>(action).onPressed, isNull);
    expect(find.textContaining('Open Camera'), findsOneWidget);
    expect(find.text('Speed'), findsOneWidget);
    expect(find.text('Start line'), findsOneWidget);
    expect(find.text('80%'), findsOneWidget);
    expect(find.text('Countdown'), findsOneWidget);
    for (final title in ['Follow my voice', 'Backup pace', 'Background', 'Reset panel', 'Show on preview']) {
      expect(find.text(title), findsNothing);
    }
    await tester.enterText(find.byType(TextField), ' \n ');
    await tester.pump();
    expect(tester.widget<FilledButton>(action).onPressed, isNull);
    await tester.enterText(find.byType(TextField), 'Script for Camera');
    await tester.pump();
    await tester.tap(action);
    await tester.pumpAndSettle();
    final next = (await result)!;
    expect(next.script, 'Script for Camera');
    expect((next.voice, next.show, next.startPosition), (true, false, .8));
    expect(_geometry(next), _geometry(initial));
  });

  testWidgets('editing a tapped word focuses and reveals its raw offset after leading whitespace', (tester) async {
    final context = await mount(tester);
    final raw = '  \n\t🎥 Intro\n${'Reading line\n' * 24}Target word\n  ';
    editTeleprompter(context, _panel.copyWith(script: raw), characterOffset: raw.trim().indexOf('Target'));
    await tester.pumpAndSettle();
    final editor = tester.widget<EditableText>(find.byType(EditableText));
    expect(editor.focusNode.hasFocus, isTrue);
    expect(editor.controller.text, raw);
    expect(editor.controller.selection, TextSelection.collapsed(offset: raw.indexOf('Target')));
    final scroll = find.descendant(of: find.byType(EditableText), matching: find.byType(Scrollable));
    expect(tester.state<ScrollableState>(scroll).position.pixels, greaterThan(0));
  });

  testWidgets('during a take only voice and countdown controls are locked', (tester) async {
    final context = await mount(tester);
    final result = editTeleprompter(context, _panel, duringTake: true);
    await tester.pumpAndSettle();
    final voice = find.widgetWithText(SwitchListTile, 'Follow my voice');
    expect(tester.widget<SwitchListTile>(voice).onChanged, isNull);
    Slider slider(String title) =>
        tester.widget<Slider>(find.descendant(of: find.widgetWithText(Row, title), matching: find.byType(Slider)));
    expect(slider('Countdown').onChanged, isNull);
    expect(slider('Speed').onChanged, isNotNull);
    expect(slider('Text size').onChanged, isNotNull);
    slider('Start line').onChanged!(.85);
    await tester.pump();
    expect(find.text('85%'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'Edited notes');
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    final next = (await result)!;
    expect((next.script, next.voice, next.countdown), ('Edited notes', false, 3));
    expect(next.startPosition, .85);
    expect(_geometry(next), _geometry(_panel));
  });
}
