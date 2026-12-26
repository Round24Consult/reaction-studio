import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'teleprompter_settings.dart';

/// Keep an exclusive page open while iOS owns the floating player. In
/// particular, don't reopen Studio's camera when PiP is dismissed over Camera.
Future<void> showFloatingPrompter(BuildContext context, TeleprompterSettings settings) async {
  final error = await Navigator.of(context).push<String>(
    PageRouteBuilder(
      fullscreenDialog: true,
      transitionDuration: Duration.zero,
      reverseTransitionDuration: Duration.zero,
      pageBuilder: (_, _, _) => _FloatingPrompter(settings),
    ),
  );
  if (context.mounted && error != null) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(error)));
  }
}

class _FloatingPrompter extends StatefulWidget {
  const _FloatingPrompter(this.settings);
  final TeleprompterSettings settings;

  @override
  State<_FloatingPrompter> createState() => _FloatingPrompterState();
}

class _FloatingPrompterState extends State<_FloatingPrompter> with WidgetsBindingObserver {
  static const _channel = MethodChannel('reaction_studio/floating_prompter');
  bool _started = false;
  bool _stopping = false;
  bool _finished = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'stopped') _finish();
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _start();
    });
  }

  Future<void> _start() async {
    final s = widget.settings;
    try {
      await _channel.invokeMethod<void>('start', {
        'script': s.script.trim(),
        'size': s.size,
        'fontFamily': s.style.fontFamily,
        'alignment': s.alignment.name,
        'pointsPerSecond': s.pointsPerSecond,
        'startPosition': s.startPosition,
        'countdown': s.countdown,
      });
      if (mounted && !_finished) setState(() => _started = true);
    } on PlatformException catch (e) {
      _finish(e.message ?? 'Picture in Picture could not open.');
    } on MissingPluginException {
      _finish('Floating scripts require Picture in Picture on iPhone.');
    }
  }

  Future<void> _stop() async {
    if (!_started || _stopping || _finished) return;
    setState(() => _stopping = true);
    try {
      await _channel.invokeMethod<void>('stop');
      // The native didStop callback fires after the audio session is released.
    } on PlatformException catch (_) {
      if (mounted) setState(() => _stopping = false);
    }
  }

  void _finish([String? error]) {
    if (!mounted || _finished) return;
    _finished = true;
    _error = error;
    if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) Navigator.pop(context, error);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _finished) Navigator.pop(context, _error);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _channel.setMethodCallHandler(null);
    if (!_finished) _channel.invokeMethod<void>('stop');
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _stop();
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(28, 244, 28, 32),
            children: [
              Icon(Icons.picture_in_picture_alt, size: 38, color: Theme.of(context).colorScheme.primary),
              const SizedBox(height: 18),
              Text(
                _started ? 'Open Camera' : 'Opening floating script…',
                style: Theme.of(context).textTheme.headlineSmall,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 12),
              const Text(
                'Switch to Video in Camera. Tap the floating window, then tap Play when you’re ready to read.',
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 12),
              const Text(
                'Drag the window to move it or pinch to resize it. Camera handles recording. The script uses timed scrolling.',
                textAlign: TextAlign.center,
                style: TextStyle(color: Colors.white70),
              ),
              const SizedBox(height: 24),
              Center(
                child: _started && !_stopping
                    ? FilledButton.tonalIcon(
                        icon: const Icon(Icons.close),
                        label: const Text('Stop floating'),
                        onPressed: _stop,
                      )
                    : const CircularProgressIndicator(),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
