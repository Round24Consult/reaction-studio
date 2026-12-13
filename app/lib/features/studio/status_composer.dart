import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../../core/models/source_item.dart';
import '../../core/providers.dart';
import '../../core/status_card.dart';

/// Turns a status into a library item of [cardSize] pixels.
typedef StatusSaver = Future<SourceItem> Function(StatusSpec spec, Size cardSize);

/// Draws the card and brings it in like a photo, so the studio, editor and export treat it as one.
final statusSaverProvider = Provider<StatusSaver>((ref) {
  final importer = ref.watch(importerProvider);
  return (spec, cardSize) async {
    final png = await renderStatusCard(spec, cardSize);
    final file = File(p.join(Directory.systemTemp.path, 'status-${DateTime.now().microsecondsSinceEpoch}.png'));
    await file.writeAsBytes(png);
    return importer.addFile(file.path, title: spec.title, origin: 'text', move: true);
  };
});

/// Type a status on a coloured background, like a WhatsApp text status. Pops the new library
/// item, or null when closed.
class StatusComposerScreen extends ConsumerStatefulWidget {
  const StatusComposerScreen({super.key});

  @override
  ConsumerState<StatusComposerScreen> createState() => _StatusComposerScreenState();
}

class _StatusComposerScreenState extends ConsumerState<StatusComposerScreen> {
  final _text = TextEditingController();
  final _focus = FocusNode();
  var _spec = const StatusSpec();
  var _saving = false;

  @override
  void initState() {
    super.initState();
    _text.addListener(() {
      if (_text.text != _spec.text) setState(() => _spec = _spec.copyWith(text: _text.text));
    });
  }

  @override
  void dispose() {
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  bool get _canSend => _spec.text.trim().isNotEmpty && !_saving;

  Future<void> _send() async {
    if (!_canSend) return;
    setState(() => _saving = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      final size = statusCardSize(ref.read(settingsProvider).defaultAspect);
      final item = await ref.read(statusSaverProvider)(_spec.copyWith(text: _spec.text.trim()), size);
      if (mounted) Navigator.of(context).pop(item);
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('Could not make the status: $e')));
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final card = statusCardSize(ref.watch(settingsProvider).defaultAspect);
    return Scaffold(
      backgroundColor: _spec.background,
      floatingActionButton: _spec.text.trim().isEmpty
          ? null
          : FloatingActionButton(
              key: const Key('status-send'),
              tooltip: 'Use this status',
              backgroundColor: const Color(0xFF25D366),
              foregroundColor: Colors.white,
              shape: const CircleBorder(),
              onPressed: _canSend ? _send : null,
              child: _saving
                  ? const SizedBox.square(
                      dimension: 22,
                      child: CircularProgressIndicator(strokeWidth: 2.5, color: Colors.white),
                    )
                  : const Icon(Icons.send),
            ),
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
              child: Row(
                children: [
                  _RoundButton(
                    key: const Key('status-close'),
                    tooltip: 'Close',
                    onPressed: () => Navigator.of(context).maybePop(),
                    child: const Icon(Icons.close),
                  ),
                  const Spacer(),
                  _RoundButton(
                    key: const Key('status-font'),
                    tooltip: 'Font: ${_spec.statusFont.label}',
                    onPressed: () => setState(() => _spec = _spec.nextFont()),
                    child: const Text('Aa', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
                  ),
                  const SizedBox(width: 8),
                  _RoundButton(
                    key: const Key('status-colour'),
                    tooltip: 'Colour',
                    onPressed: () => setState(() => _spec = _spec.nextColor()),
                    child: const Icon(Icons.palette_outlined),
                  ),
                ],
              ),
            ),
            Expanded(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _focus.requestFocus,
                child: Center(
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      // The card's shape, as large as fits, so lines break where they will on
                      // the card.
                      final space = constraints.biggest;
                      final scale = [space.width / card.width, space.height / card.height].reduce(
                        (a, b) => a < b ? a : b,
                      );
                      final box = card * scale;
                      final style = statusTextStyle(_spec, statusFontSize(_spec, box));
                      return SizedBox.fromSize(
                        size: box,
                        child: Center(
                          child: SizedBox(
                            width: box.width * kStatusTextWidth,
                            child: TextField(
                              key: const Key('status-text'),
                              controller: _text,
                              focusNode: _focus,
                              autofocus: true,
                              enabled: !_saving,
                              maxLines: null,
                              maxLength: kStatusMaxLength,
                              buildCounter: (_, {required currentLength, required isFocused, maxLength}) => null,
                              keyboardType: TextInputType.multiline,
                              textCapitalization: TextCapitalization.sentences,
                              textAlign: TextAlign.center,
                              cursorColor: Colors.white,
                              style: style,
                              decoration: InputDecoration(
                                border: InputBorder.none,
                                isCollapsed: true,
                                contentPadding: EdgeInsets.zero,
                                hintText: kStatusHint,
                                hintStyle: style.copyWith(color: Colors.white.withValues(alpha: 0.55)),
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ),
            ),
            // Room for the send button under the text.
            const SizedBox(height: 72),
          ],
        ),
      ),
    );
  }
}

class _RoundButton extends StatelessWidget {
  const _RoundButton({super.key, required this.tooltip, required this.onPressed, required this.child});

  final String tooltip;
  final VoidCallback onPressed;
  final Widget child;

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: tooltip,
    onPressed: onPressed,
    style: IconButton.styleFrom(
      backgroundColor: Colors.black.withValues(alpha: 0.25),
      foregroundColor: Colors.white,
      fixedSize: const Size.square(44),
    ),
    icon: child,
  );
}
