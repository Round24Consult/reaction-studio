import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaction_studio/app/theme.dart';
import 'package:reaction_studio/features/studio/recording_controller.dart';
import 'package:reaction_studio/features/studio/teleprompter.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _channel = MethodChannel('reaction_studio/prompter_voice');
const _script = 'First line\nSecond line\nThird line\nFourth line\nFifth line\nLast line';
const _settings = TeleprompterSettings(script: _script);

Widget _preview(
  RecState state, {
  bool hidden = false,
  bool voice = false,
  Widget? lyrics,
  VoidCallback? toggle,
  double? startPosition,
}) => MaterialApp(
  theme: buildTheme(),
  home: Scaffold(
    body: Center(
      child: SizedBox(
        width: 290,
        height: 515,
        child: Teleprompter(
          settings: _settings.copyWith(voice: voice, startPosition: startPosition),
          state: state,
          hidden: hidden,
          lyrics: lyrics,
          onToggleLyrics: toggle,
        ),
      ),
    ),
  ),
);

double _offset(WidgetTester tester) => tester.state<ScrollableState>(find.byType(Scrollable)).position.pixels;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(_channel, null));

  test('old preferences and new reading options survive another take', () async {
    SharedPreferences.setMockInitialValues({'teleprompter.script': 'Notes', 'teleprompter.speed': .6});
    final prefs = await SharedPreferences.getInstance();
    final old = TeleprompterSettings.read(prefs);
    expect((old.active, old.speed, old.countdown, old.voice), (true, .6, 3, false));
    await old
        .copyWith(
          countdown: 0,
          voice: true,
          opacity: .42,
          font: 2,
          alignment: TextAlign.right,
          size: 29,
          useLyrics: false,
        )
        .write(prefs);
    final saved = TeleprompterSettings.read(prefs);
    expect((saved.script, saved.countdown, saved.voice, saved.opacity), ('Notes', 0, true, .42));
    expect((saved.size, saved.font, saved.alignment, saved.useLyrics), (29, 2, TextAlign.right, true));
    expect(saved.copyWith(script: '   ').active, isFalse);
    expect(saved.copyWith(show: false).active, isFalse);
  });

  testWidgets('the first line starts lower and stays in view as timed playback begins', (tester) async {
    await tester.pumpWidget(_preview(RecState.recording));
    await tester.pump();
    final area = tester.getRect(find.byType(Scrollable));
    final text = find.text(_script);
    final cue = tester.getCenter(find.byIcon(Icons.arrow_right));
    expect(cue.dy, greaterThan(area.center.dy));
    await tester.pump(const Duration(seconds: 1));
    expect(_offset(tester), greaterThan(0));
    expect(tester.getTopLeft(text).dy, greaterThan(area.top));
  });

  testWidgets('moving the cue keeps the first and last lines visible without altering travel', (tester) async {
    final reader = find.byType(Scrollable);
    final text = find.text(_script);
    final cue = find.byIcon(Icons.arrow_right);
    double? travel;
    for (final position in [0.0, .5, 1.0]) {
      await tester.pumpWidget(_preview(RecState.idle, startPosition: position));
      await tester.pumpAndSettle();
      final area = tester.getRect(reader);
      final first = tester.getTopLeft(text).dy;
      final target = tester.getCenter(cue).dy;
      final line = _settings.size * TeleprompterSettings.lineSpacing;
      expect(first, greaterThanOrEqualTo(area.top));
      expect(first + line, lessThanOrEqualTo(area.bottom));
      expect(first + line / 2, closeTo(target, 1));
      if (position == 0) expect(target, lessThan(area.center.dy));
      if (position == .5) expect(target, closeTo(area.center.dy, 1));
      if (position == 1) expect(target, greaterThan(area.center.dy));
      final scroll = tester.state<ScrollableState>(reader).position;
      travel ??= scroll.maxScrollExtent;
      expect(scroll.maxScrollExtent, closeTo(travel, .1));
      scroll.jumpTo(scroll.maxScrollExtent);
      await tester.pumpAndSettle();
      expect(tester.getBottomLeft(text).dy, closeTo(target + line / 2, 1));
      await tester.tap(find.byTooltip('Rewind script'));
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(text).dy, closeTo(first, 1));
    }
  });

  testWidgets('even the smallest panel shows a full line at large system text sizes', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: MediaQuery(
            data: MediaQueryData(textScaler: TextScaler.linear(2)),
            child: SizedBox(
              height: 104,
              width: 300,
              child: Teleprompter(
                settings: TeleprompterSettings(script: 'Test', size: 40, startPosition: 1),
                state: RecState.idle,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final area = tester.getRect(find.byType(Scrollable));
    final line = tester.getRect(find.text('Test'));
    expect(line.top, greaterThanOrEqualTo(area.top));
    expect(line.bottom, lessThanOrEqualTo(area.bottom));
  });

  testWidgets('rehearse, rewind, then start at the first line after the countdown', (tester) async {
    await tester.pumpWidget(_preview(RecState.idle));
    await tester.pumpAndSettle();
    expect(_offset(tester), 0);
    await tester.tap(find.byTooltip('Play script'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(_offset(tester), closeTo(_settings.pointsPerSecond / 2, .1));
    await tester.tap(find.byTooltip('Rewind script'));
    expect(_offset(tester), 0);
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpWidget(_preview(RecState.countdown));
    await tester.pump(const Duration(seconds: 1));
    expect(_offset(tester), 0);
    await tester.pumpWidget(_preview(RecState.recording));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    final first = _offset(tester);
    expect(first, closeTo(_settings.pointsPerSecond, .1));
    await tester.pumpWidget(_preview(RecState.paused));
    await tester.pump(const Duration(seconds: 1));
    expect(_offset(tester), first);
    await tester.pumpWidget(_preview(RecState.recording));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(_offset(tester), closeTo(first * 2, .1));
    await tester.pumpWidget(_preview(RecState.saving));
    await tester.pumpAndSettle();
    expect(_offset(tester), closeTo(first * 2, .1));
  });

  testWidgets('drag the panel independently, hide and resume, hold with a manual scroll', (tester) async {
    await tester.pumpWidget(_preview(RecState.recording));
    await tester.pump();
    final handle = find.byKey(const Key('prompt-handle'));
    final top = tester.getCenter(handle).dy;
    await tester.drag(handle, const Offset(0, 180));
    await tester.pump();
    expect(tester.getCenter(handle).dy, greaterThan(top + 100));
    await tester.pump(const Duration(milliseconds: 500));
    final at = _offset(tester);
    await tester.pumpWidget(_preview(RecState.recording, hidden: true));
    expect(find.text(_script), findsNothing);
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpWidget(_preview(RecState.recording));
    expect(_offset(tester), at);
    await tester.drag(find.byType(Scrollable), const Offset(0, -54));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Play script'), findsOneWidget);
    expect(_offset(tester), greaterThan(at));
    await tester.tap(find.byType(Scrollable));
    await tester.pump();
    expect(find.byTooltip('Pause script'), findsOneWidget);
  });

  testWidgets('a lyric cue uses the existing player and never starts the saved voice script', (tester) async {
    var taps = 0;
    messenger.setMockMethodCallHandler(_channel, (call) async => fail(call.method));
    await tester.pumpWidget(
      _preview(RecState.recording, voice: true, lyrics: const Text('Video cue'), toggle: () => taps++),
    );
    expect(find.text(_script), findsNothing);
    expect(find.byType(Scrollable), findsNothing);
    await tester.tap(find.text('Video cue'));
    expect(taps, 1);
    await tester.pumpAndSettle();
  });

  testWidgets('voice mode reveals an unread paragraph below the lowest cue', (tester) async {
    messenger.setMockMethodCallHandler(_channel, (call) async => true);
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Teleprompter(
            settings: TeleprompterSettings(script: 'Get set.\n\nGo!', startPosition: 1, voice: true),
            state: RecState.recording,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    Future<void> say(String transcript) async {
      await messenger.handlePlatformMessage(
        _channel.name,
        _channel.codec.encodeMethodCall(MethodCall('transcript', transcript)),
        (_) {},
      );
      await tester.pumpAndSettle();
    }

    await say('get');
    expect(_offset(tester), 0);
    await say('get set');
    expect(_offset(tester), greaterThan(50));
    final cue = tester.getCenter(find.byIcon(Icons.arrow_right));
    expect(tester.getBottomLeft(find.text('Get set.\n\nGo!')).dy, closeTo(cue.dy + 15, 1));
    await say('get set go');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('voice mode listens only while recording and switches to timed scrolling if interrupted', (tester) async {
    final calls = <String>[];
    messenger.setMockMethodCallHandler(_channel, (call) async {
      calls.add(call.method);
      return true;
    });
    Future<void> send(String method, String value) async {
      await messenger.handlePlatformMessage(
        _channel.name,
        _channel.codec.encodeMethodCall(MethodCall(method, value)),
        (_) {},
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
    }

    await tester.pumpWidget(_preview(RecState.countdown, voice: true));
    expect(calls, isEmpty);
    await tester.pumpWidget(_preview(RecState.recording, voice: true));
    await tester.pump(const Duration(seconds: 2));
    expect(calls, ['start']);
    expect(_offset(tester), 0);
    await send('transcript', 'first line second line');
    final second = _offset(tester);
    expect(second, greaterThan(10));
    await tester.pumpWidget(_preview(RecState.paused, voice: true));
    expect(calls.last, 'stop');
    await tester.pumpWidget(_preview(RecState.recording, voice: true));
    expect(calls.last, 'start');
    await send('unavailable', 'Interrupted.');
    expect(calls.last, 'stop');
    expect(find.textContaining('Using timed scrolling'), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
    expect(_offset(tester), greaterThan(second));
  });

  testWidgets('script editor fits a phone keyboard and denied voice permission keeps timed mode', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 568);
    addTearDown(tester.view.reset);
    messenger.setMockMethodCallHandler(_channel, (call) async {
      expect(call.method, 'authorize');
      throw PlatformException(code: 'unavailable', message: 'Speech access denied');
    });
    TeleprompterSettings? saved;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async => saved = await editTeleprompter(context, const TeleprompterSettings()),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), _script);
    tester.view.viewInsets = const FakeViewPadding(bottom: 282);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    tester.view.resetViewInsets();
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Follow my voice'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Follow my voice'));
    await tester.pumpAndSettle();
    expect(find.text('Speech access denied'), findsOneWidget);
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    expect(saved?.script, _script);
    expect(saved?.voice, false);
  });
}
