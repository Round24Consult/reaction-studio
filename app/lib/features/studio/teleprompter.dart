import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Your script, its scrolling speed and text size. Kept on the iPhone between takes.
class TeleprompterSettings {
  const TeleprompterSettings({this.script = '', this.speed = 0.35, this.size = 22, this.show = true});

  final String script;

  /// 0..1, slow to fast.
  final double speed;
  final double size;

  /// Shown on the recording screen.
  final bool show;

  bool get active => show && script.trim().isNotEmpty;

  /// Points per second the text moves at [speed].
  double get pointsPerSecond => 8 + speed * 72;

  TeleprompterSettings copyWith({String? script, double? speed, double? size, bool? show}) => TeleprompterSettings(
    script: script ?? this.script,
    speed: speed ?? this.speed,
    size: size ?? this.size,
    show: show ?? this.show,
  );

  static TeleprompterSettings read(SharedPreferences prefs) => TeleprompterSettings(
    script: prefs.getString('teleprompter.script') ?? '',
    speed: prefs.getDouble('teleprompter.speed') ?? 0.35,
    size: prefs.getDouble('teleprompter.size') ?? 22,
    show: prefs.getBool('teleprompter.show') ?? true,
  );

  Future<void> write(SharedPreferences prefs) async {
    await prefs.setString('teleprompter.script', script);
    await prefs.setDouble('teleprompter.speed', speed);
    await prefs.setDouble('teleprompter.size', size);
    await prefs.setBool('teleprompter.show', show);
  }
}

/// Edits the script and how it scrolls.
Future<TeleprompterSettings?> editTeleprompter(BuildContext context, TeleprompterSettings current) =>
    showModalBottomSheet<TeleprompterSettings>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _TeleprompterSheet(current: current),
    );

class _TeleprompterSheet extends StatefulWidget {
  const _TeleprompterSheet({required this.current});

  final TeleprompterSettings current;

  @override
  State<_TeleprompterSheet> createState() => _TeleprompterSheetState();
}

class _TeleprompterSheetState extends State<_TeleprompterSheet> {
  late final _text = TextEditingController(text: widget.current.script);
  late var _settings = widget.current;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.fromLTRB(20, 0, 20, 16 + MediaQuery.viewInsetsOf(context).bottom),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text('Teleprompter', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
          const SizedBox(height: 4),
          const Text(
            'Your script scrolls near the camera while you record. It isn\'t in the video.',
            style: TextStyle(fontSize: 12, color: Colors.white60),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _text,
            minLines: 4,
            maxLines: 10,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(hintText: 'Paste or type your script', border: OutlineInputBorder()),
          ),
          Row(
            children: [
              const SizedBox(width: 56, child: Text('Speed')),
              Expanded(
                child: Slider(value: _settings.speed, onChanged: (v) => setState(() => _settings = _settings.copyWith(speed: v))),
              ),
            ],
          ),
          Row(
            children: [
              const SizedBox(width: 56, child: Text('Size')),
              Expanded(
                child: Slider(
                  value: _settings.size,
                  min: 16,
                  max: 36,
                  onChanged: (v) => setState(() => _settings = _settings.copyWith(size: v)),
                ),
              ),
            ],
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Show while recording'),
            value: _settings.show,
            onChanged: (v) => setState(() => _settings = _settings.copyWith(show: v)),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, _settings.copyWith(script: _text.text)),
            child: const Text('Done'),
          ),
        ],
      ),
    );
  }
}

/// The script on screen: scrolls on its own while [running]; drag to move it, tap to pause it.
class Teleprompter extends StatefulWidget {
  const Teleprompter({super.key, required this.settings, required this.running});

  final TeleprompterSettings settings;
  final bool running;

  @override
  State<Teleprompter> createState() => _TeleprompterState();
}

class _TeleprompterState extends State<Teleprompter> with SingleTickerProviderStateMixin {
  final _scroll = ScrollController();
  late final Ticker _ticker = createTicker(_tick);
  Duration _last = Duration.zero;
  bool _held = false;

  @override
  void initState() {
    super.initState();
    _ticker.start();
  }

  @override
  void didUpdateWidget(Teleprompter old) {
    super.didUpdateWidget(old);
    // A new take starts from the top.
    if (widget.running && !old.running && _scroll.hasClients && _scroll.offset >= _scroll.position.maxScrollExtent) {
      _scroll.jumpTo(0);
    }
  }

  void _tick(Duration elapsed) {
    final dt = (elapsed - _last).inMicroseconds / 1e6;
    _last = elapsed;
    if (!widget.running || _held || !_scroll.hasClients) return;
    final max = _scroll.position.maxScrollExtent;
    if (_scroll.offset >= max) return;
    _scroll.jumpTo((_scroll.offset + widget.settings.pointsPerSecond * dt).clamp(0, max));
  }

  @override
  void dispose() {
    _ticker.dispose();
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.settings;
    return GestureDetector(
      onTap: () => setState(() => _held = !_held),
      child: Container(
        height: s.size * 1.35 * 3.4,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
        decoration: BoxDecoration(color: Colors.black.withValues(alpha: 0.62), borderRadius: BorderRadius.circular(12)),
        child: Stack(
          children: [
            NotificationListener<ScrollStartNotification>(
              onNotification: (n) {
                if (n.dragDetails != null) _held = true;
                return false;
              },
              child: ListView(
                controller: _scroll,
                padding: EdgeInsets.only(bottom: s.size * 2.5),
                children: [
                  Text(
                    s.script.trim(),
                    style: TextStyle(fontSize: s.size, height: 1.35, fontWeight: FontWeight.w600, color: Colors.white),
                  ),
                ],
              ),
            ),
            if (_held)
              const Positioned(
                right: 0,
                top: 0,
                child: Icon(Icons.pause_circle_filled, size: 18, color: Colors.white70),
              ),
          ],
        ),
      ),
    );
  }
}
