import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaction_studio/app/startup.dart';

void main() {
  testWidgets('startup paints while pending, then displays the workspace', (
    tester,
  ) async {
    final ready = Completer<Widget>();
    await tester.pumpWidget(AppStartup(initialize: () => ready.future));
    expect(find.text('Opening your workspace…'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    ready.complete(const MaterialApp(home: Text('Workspace ready')));
    await tester.pumpAndSettle();
    expect(find.text('Workspace ready'), findsOneWidget);
  });

  testWidgets('startup error is private and retry uses the same initializer', (
    tester,
  ) async {
    var attempts = 0;
    await tester.pumpWidget(
      AppStartup(
        initialize: () async {
          if (++attempts == 1) throw StateError('sensitive internal detail');
          return const MaterialApp(home: Text('Recovered workspace'));
        },
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('sensitive'), findsNothing);
    expect(find.text('Try again'), findsOneWidget);
    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();
    expect(attempts, 2);
    expect(find.text('Recovered workspace'), findsOneWidget);
  });
}
