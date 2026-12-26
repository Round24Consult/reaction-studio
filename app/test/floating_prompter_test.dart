import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaction_studio/features/studio/floating_prompter.dart';
import 'package:reaction_studio/features/studio/teleprompter_settings.dart';

void main() {
  const channel = MethodChannel('reaction_studio/floating_prompter');
  final messenger = TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  Future<void> open(WidgetTester tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    const settings = TeleprompterSettings(
      script: '  A few words.  ',
      voice: true,
      startPosition: .9,
      countdown: 4,
      alignment: TextAlign.right,
      font: 1,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) =>
                TextButton(onPressed: () => showFloatingPrompter(context, settings), child: const Text('Float')),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Float'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
  }

  Future<void> stopped() => messenger.handlePlatformMessage(
    channel.name,
    const StandardMethodCodec().encodeMethodCall(const MethodCall('stopped')),
    (_) {},
  );

  testWidgets('hands off a timed script and waits for PiP to release the session', (tester) async {
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return true;
    });
    await open(tester);
    expect(calls.single.method, 'start');
    expect(calls.single.arguments, {
      'script': 'A few words.',
      'pointsPerSecond': 8 + .35 * 72,
      'startPosition': .9,
      'size': 22.0,
      'fontFamily': 'Georgia',
      'alignment': 'right',
      'countdown': 4,
    });
    await tester.ensureVisible(find.text('Stop floating'));
    await tester.tap(find.text('Stop floating'));
    await tester.pump();
    expect(calls.last.method, 'stop');
    expect(find.text('Open Camera'), findsOneWidget);
    await stopped();
    await tester.pumpAndSettle();
    expect(find.text('Float'), findsOneWidget);
    expect(calls, hasLength(2));
  });

  testWidgets('closing PiP in another app defers camera recovery until resumed', (tester) async {
    messenger.setMockMethodCallHandler(channel, (call) async => true);
    await open(tester);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await stopped();
    await tester.pump();
    expect(find.text('Open Camera'), findsOneWidget);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.text('Float'), findsOneWidget);
  });

  testWidgets('iOS failure returns to the previous page with the reason', (tester) async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      throw PlatformException(code: 'floating_unavailable', message: 'Picture in Picture unavailable.');
    });
    await open(tester);
    await tester.pumpAndSettle();
    expect(find.text('Picture in Picture unavailable.'), findsOneWidget);
    expect(find.text('Float'), findsOneWidget);
  });
}
