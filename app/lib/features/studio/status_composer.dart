import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../../core/lyric_roll.dart';
import '../../core/models/source_item.dart';
import 'lyric_preview.dart';
import '../../core/providers.dart';
import '../../core/status_card.dart';

/// Turns a status into a library item of [cardSize] pixels.
typedef StatusSaver = Future<SourceItem> Function(StatusSpec spec, Size cardSize);

/// Save a static status as a photo or moving lyrics as a silent movie.
final statusSaverProvider = Provider<StatusSaver>((ref) {
  final importer = ref.watch(importerProvider);
  final composer = ref.watch(composerProvider);
  return (spec, cardSize) async {
    if (spec.scrollSeconds != null) {
      final temp = await Directory.systemTemp.createTemp('lyrics-');
      final roll = LyricRoll(spec, cardSize);
      try {
        final path = p.join(temp.path, 'lyrics.mp4');
        await roll.write(composer, temp, path);
        return await importer.addFile(path, title: spec.title, origin: 'lyrics', move: true);
      } finally {
        roll.dispose();
        await temp.delete(recursive: true).catchError((_) => temp);
      }
    }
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
  var _lyrics = false;
  int? _seconds;
  double _size = .082;
  int _otherColor = 3;

  void _switchMode() {
    if (_saving) return;
    if (_lyrics && _text.text.characters.length > kStatusMaxLength) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('Shorten the text to 700 characters to use a static status.')));
      return;
    }
    setState(() {
      _lyrics = !_lyrics;
      final previous = _spec.color;
      _spec = _spec.copyWith(color: _otherColor);
      _otherColor = previous;
    });
    _focus.requestFocus();
  }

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
    final size = statusCardSize(ref.read(settingsProvider).defaultAspect);
    var spec = _spec.copyWith(text: _spec.text.trim());
    if (_lyrics) {
      _focus.unfocus();
      final choice = await showModalBottomSheet<StatusSpec>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        showDragHandle: true,
        builder: (_) => FractionallySizedBox(
          heightFactor: .94,
          child: LyricPreview(
            spec: spec.copyWith(scrollSeconds: _seconds, lyricSize: _size),
            card: size,
            onAdjust: (seconds, size) {
              _seconds = seconds;
              _size = size;
            },
          ),
        ),
      );
      if (!mounted || choice == null) return;
      spec = choice;
      _seconds = spec.scrollSeconds;
      _size = spec.lyricSize;
    }
    setState(() => _saving = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      final item = await ref.read(statusSaverProvider)(spec, size);
      if (mounted) Navigator.of(context).pop(item);
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('Could not make the status: $e')));
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final card = statusCardSize(ref.watch(settingsProvider).defaultAspect);
    return PopScope(
      canPop: !_saving,
      child: Scaffold(
        backgroundColor: _spec.background,
        floatingActionButton: _spec.text.trim().isEmpty
            ? null
            : FloatingActionButton(
                key: const Key('status-send'),
                tooltip: _lyrics ? 'Preview scrolling lyrics' : 'Use this status',
                backgroundColor: const Color(0xFF25D366),
                foregroundColor: Colors.white,
                shape: const CircleBorder(),
                onPressed: _canSend ? _send : null,
                child: _saving
                    ? const SizedBox.square(
                        dimension: 22,
                        child: CircularProgressIndicator(strokeWidth: 2.5, color: Colors.white),
                      )
                    : Icon(_lyrics ? Icons.play_arrow : Icons.send),
              ),
        body: SafeArea(
          child: AbsorbPointer(
            absorbing: _saving,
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
                      Expanded(
                        child: Center(
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: TextButton.icon(
                              key: const Key('status-lyrics'),
                              onPressed: _saving ? null : _switchMode,
                              style: TextButton.styleFrom(
                                foregroundColor: Colors.white,
                                backgroundColor: Colors.black26,
                              ),
                              icon: Icon(_lyrics ? Icons.check_circle : Icons.vertical_align_top, size: 17),
                              label: const Text('Scroll lyrics'),
                            ),
                          ),
                        ),
                      ),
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
                if (_lyrics)
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
                      child: TextField(
                        key: const Key('status-text'),
                        controller: _text,
                        focusNode: _focus,
                        autofocus: true,
                        enabled: !_saving,
                        expands: true,
                        maxLines: null,
                        maxLength: kLyricMaxLength,
                        keyboardType: TextInputType.multiline,
                        textAlign: TextAlign.center,
                        textAlignVertical: TextAlignVertical.center,
                        style: statusTextStyle(_spec, 23),
                        cursorColor: Colors.white,
                        decoration: const InputDecoration(
                          border: InputBorder.none,
                          hintText: 'Paste lyrics here',
                          hintStyle: TextStyle(color: Colors.white70),
                          counterStyle: TextStyle(color: Colors.white70),
                        ),
                      ),
                    ),
                  )
                else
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
                            final scale = [
                              space.width / card.width,
                              space.height / card.height,
                            ].reduce((a, b) => a < b ? a : b);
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
                if (_lyrics)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(22, 0, 90, 0),
                    child: SizedBox(
                      height: 78,
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: Text(
                          _saving ? 'Preparing your lyrics…' : 'One line per phrase. Tap play to set the pace.',
                          style: const TextStyle(color: Colors.white, fontSize: 14),
                        ),
                      ),
                    ),
                  )
                else
                  const SizedBox(height: 72),
              ],
            ),
          ),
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
