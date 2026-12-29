import 'package:flutter/material.dart';

import 'theme.dart';

/// Paints immediately while local settings and secure storage are loading.
/// A failed startup is retryable without deleting or resetting user data.
class AppStartup extends StatefulWidget {
  const AppStartup({super.key, required this.initialize});

  final Future<Widget> Function() initialize;

  @override
  State<AppStartup> createState() => _AppStartupState();
}

class _AppStartupState extends State<AppStartup> {
  late Future<Widget> _ready;

  @override
  void initState() {
    super.initState();
    _ready = Future.sync(widget.initialize);
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<Widget>(
    future: _ready,
    builder: (context, snapshot) {
      if (snapshot.hasData) return snapshot.requireData;
      return MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: buildTheme(),
        home: Scaffold(
          body: Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text(
                    'Reaction Studio',
                    style: TextStyle(fontSize: 28, fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 24),
                  if (!snapshot.hasError) ...[
                    const CircularProgressIndicator(),
                    const SizedBox(height: 20),
                    const Text('Opening your workspace…'),
                    const SizedBox(height: 8),
                    const Text(
                      'If your device asks for access to saved credentials, complete that prompt.',
                      textAlign: TextAlign.center,
                    ),
                  ] else ...[
                    const Text(
                      'Your workspace could not be opened. Your files have not been reset.',
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 16),
                    FilledButton(
                      onPressed: () => setState(() {
                        _ready = Future.sync(widget.initialize);
                      }),
                      child: const Text('Try again'),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      );
    },
  );
}
