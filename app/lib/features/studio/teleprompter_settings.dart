import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/status_card.dart';
import 'prompter_voice.dart';

/// Private reading preferences. Never passed to the editor or composer.
class TeleprompterSettings {
  // Start inside the camera picture, leaving room to spread the reader wider.
  static const defaultPanelWidth = .84;
  static const defaultStartPosition = .65;
  static const lineSpacing = 1.35;

  const TeleprompterSettings({
    this.script = '',
    this.speed = .35,
    this.size = 22,
    this.startPosition = defaultStartPosition,
    this.show = true,
    this.countdown = 3,
    this.opacity = .62,
    this.font = 0,
    this.alignment = TextAlign.left,
    this.voice = false,
    this.useLyrics = true,
    this.panelWidth = defaultPanelWidth,
    this.panelHeight = 0,
    this.panelX = .5,
    this.panelY = 0,
  });

  final String script;
  final double speed, size, opacity;
  final int countdown, font;
  final TextAlign alignment;
  final bool show, voice;

  /// Vertical position of the reading cue, from top (0) to bottom (1).
  final double startPosition;

  /// Fractions of the available preview. Zero height fits the initial reading lines.
  final double panelWidth, panelHeight;

  /// Position within the space left after laying out the panel.
  final double panelX, panelY;

  /// Only applies to the current lyrics source. Never changes the saved script.
  final bool useLyrics;

  bool get active => show && script.trim().isNotEmpty;
  double get pointsPerSecond => 8 + speed * 72;
  TextStyle get style => TextStyle(
    fontSize: size,
    height: lineSpacing,
    fontFamily: kStatusFonts[font].family,
    fontWeight: FontWeight.w600,
    color: Colors.white,
    shadows: const [Shadow(blurRadius: 4, color: Colors.black87)],
  );

  TeleprompterSettings copyWith({
    String? script,
    double? speed,
    double? size,
    double? startPosition,
    bool? show,
    int? countdown,
    double? opacity,
    int? font,
    TextAlign? alignment,
    bool? voice,
    bool? useLyrics,
    double? panelWidth,
    double? panelHeight,
    double? panelX,
    double? panelY,
  }) => TeleprompterSettings(
    script: script ?? this.script,
    speed: speed ?? this.speed,
    size: size ?? this.size,
    startPosition: (startPosition ?? this.startPosition).clamp(0.0, 1.0),
    show: show ?? this.show,
    countdown: countdown ?? this.countdown,
    opacity: opacity ?? this.opacity,
    font: font ?? this.font,
    alignment: alignment ?? this.alignment,
    voice: voice ?? this.voice,
    useLyrics: useLyrics ?? this.useLyrics,
    panelWidth: (panelWidth ?? this.panelWidth).clamp(.45, 1.0),
    panelHeight: (panelHeight ?? this.panelHeight).clamp(0.0, 1.0),
    panelX: (panelX ?? this.panelX).clamp(0.0, 1.0),
    panelY: (panelY ?? this.panelY).clamp(0.0, 1.0),
  );

  static const alignments = [TextAlign.left, TextAlign.center, TextAlign.right];

  static TeleprompterSettings read(SharedPreferences prefs) => TeleprompterSettings(
    script: prefs.getString('teleprompter.script') ?? '',
    speed: (prefs.getDouble('teleprompter.speed') ?? .35).clamp(0.0, 1.0),
    size: (prefs.getDouble('teleprompter.size') ?? 22).clamp(16.0, 40.0),
    startPosition: (prefs.getDouble('teleprompter.startPosition') ?? defaultStartPosition).clamp(0.0, 1.0),
    show: prefs.getBool('teleprompter.show') ?? true,
    countdown: (prefs.getInt('teleprompter.countdown') ?? 3).clamp(0, 10),
    opacity: (prefs.getDouble('teleprompter.opacity') ?? .62).clamp(0.0, 1.0),
    font: (prefs.getInt('teleprompter.font') ?? 0).clamp(0, kStatusFonts.length - 1),
    alignment: alignments.firstWhere(
      (a) => a.name == prefs.getString('teleprompter.alignment'),
      orElse: () => TextAlign.left,
    ),
    voice: prefs.getBool('teleprompter.voice') ?? false,
    panelWidth: (prefs.getDouble('teleprompter.panelWidth') ?? defaultPanelWidth).clamp(.45, 1.0),
    panelHeight: (prefs.getDouble('teleprompter.panelHeight') ?? 0.0).clamp(0.0, 1.0),
    panelX: (prefs.getDouble('teleprompter.panelX') ?? .5).clamp(0.0, 1.0),
    panelY: (prefs.getDouble('teleprompter.panelY') ?? 0.0).clamp(0.0, 1.0),
  );

  Future<void> writePanel(SharedPreferences prefs) async {
    await Future.wait([
      prefs.setDouble('teleprompter.panelWidth', panelWidth),
      prefs.setDouble('teleprompter.panelHeight', panelHeight),
      prefs.setDouble('teleprompter.panelX', panelX),
      prefs.setDouble('teleprompter.panelY', panelY),
    ]);
  }

  Future<void> write(SharedPreferences prefs) async {
    await writePanel(prefs);
    await prefs.setString('teleprompter.script', script);
    await prefs.setDouble('teleprompter.speed', speed);
    await prefs.setDouble('teleprompter.size', size);
    await prefs.setDouble('teleprompter.startPosition', startPosition);
    await prefs.setBool('teleprompter.show', show);
    await prefs.setInt('teleprompter.countdown', countdown);
    await prefs.setDouble('teleprompter.opacity', opacity);
    await prefs.setInt('teleprompter.font', font);
    await prefs.setString('teleprompter.alignment', alignment.name);
    await prefs.setBool('teleprompter.voice', voice);
  }
}

Future<TeleprompterSettings?> editTeleprompter(
  BuildContext context,
  TeleprompterSettings current, {
  bool hasLyrics = false,
  int? characterOffset,
  bool duringTake = false,
  bool floating = false,
}) => showModalBottomSheet<TeleprompterSettings>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  showDragHandle: true,
  builder: (_) => _TeleprompterSheet(
    current: current,
    hasLyrics: hasLyrics && !floating,
    characterOffset: characterOffset,
    duringTake: duringTake,
    floating: floating,
  ),
);

class _TeleprompterSheet extends StatefulWidget {
  const _TeleprompterSheet({
    required this.current,
    required this.hasLyrics,
    required this.characterOffset,
    required this.duringTake,
    required this.floating,
  });
  final TeleprompterSettings current;
  final bool hasLyrics;
  final int? characterOffset;
  final bool duringTake;
  final bool floating;

  @override
  State<_TeleprompterSheet> createState() => _TeleprompterSheetState();
}

class _TeleprompterSheetState extends State<_TeleprompterSheet> {
  late final _text = TextEditingController(text: widget.current.script);
  late var _s = widget.current;
  bool _asking = false;
  String? _voiceError;

  @override
  void initState() {
    super.initState();
    final offset = widget.characterOffset;
    if (offset != null) {
      // The reader trims its text. Keep the original whitespace in the editor.
      final raw = _text.text;
      final leading = raw.length - raw.trimLeft().length;
      _text.selection = TextSelection.collapsed(offset: (leading + offset).clamp(0, raw.length));
    }
  }

  void _update(TeleprompterSettings next) => setState(() => _s = next);

  Future<void> _setVoice(bool value) async {
    if (!value) {
      _update(_s.copyWith(voice: false));
      return;
    }
    setState(() => _asking = true);
    final error = await PrompterVoice.authorize();
    if (!mounted) return;
    setState(() {
      _asking = false;
      _voiceError = error;
      _s = _s.copyWith(voice: error == null);
    });
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Widget _slider(
    String title,
    double value,
    String label,
    ValueChanged<double>? change, {
    double min = 0,
    double max = 1,
    int? divisions,
  }) {
    return Row(
      children: [
        SizedBox(width: 90, child: Text(title)),
        Expanded(
          child: Slider(
            value: value,
            min: min,
            max: max,
            divisions: divisions,
            semanticFormatterCallback: (_) => '$title, $label',
            onChanged: change,
          ),
        ),
        SizedBox(width: 48, child: Text(label, textAlign: TextAlign.end)),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final lyrics = widget.hasLyrics && _s.useLyrics;
    final hint = Theme.of(context).textTheme.bodySmall?.copyWith(color: Colors.white70);
    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.fromLTRB(20, 0, 20, 8 + MediaQuery.viewInsetsOf(context).bottom),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Expanded(child: Text('Teleprompter', style: Theme.of(context).textTheme.titleLarge)),
                ValueListenableBuilder(
                  valueListenable: _text,
                  builder: (context, value, _) => FilledButton(
                    onPressed: _asking || (widget.floating && value.text.trim().isEmpty)
                        ? null
                        : () => Navigator.pop(context, _s.copyWith(script: _text.text)),
                    child: Text(widget.floating ? 'Float' : 'Done'),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                children: [
                  if (widget.duringTake)
                    const Padding(
                      padding: EdgeInsets.only(bottom: 10),
                      child: Text('Recording paused. Tap Done, then Resume when you’re ready.'),
                    ),
                  if (widget.hasLyrics) ...[
                    SegmentedButton<bool>(
                      segments: const [
                        ButtonSegment(value: true, label: Text('Lyrics')),
                        ButtonSegment(value: false, label: Text('My script')),
                      ],
                      selected: {lyrics},
                      onSelectionChanged: (v) => _update(_s.copyWith(useLyrics: v.single)),
                    ),
                    const SizedBox(height: 12),
                  ],
                  if (widget.floating)
                    Text(
                      'Open Camera, then tap Play in the floating window. The script scrolls at the speed you set here.',
                      style: hint,
                    )
                  else
                    Text(
                      lyrics
                          ? 'Camera only shows your lyrics as a private guide. Other layouts include the lyrics in the video.'
                          : 'Only you see the script. Tap to pause or play. Double-tap a word to edit there.',
                      style: hint,
                    ),
                  if (!lyrics) ...[
                    const SizedBox(height: 12),
                    TextField(
                      controller: _text,
                      autofocus: widget.characterOffset != null,
                      minLines: 3,
                      maxLines: 6,
                      style: _s.style,
                      textAlign: _s.alignment,
                      textCapitalization: TextCapitalization.sentences,
                      decoration: const InputDecoration(
                        hintText: 'Paste or type your script',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    if (!widget.floating)
                      SwitchListTile.adaptive(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Follow my voice'),
                        subtitle: Text(
                          _voiceError ?? 'Uses on-device speech recognition during recording.',
                          style: hint,
                        ),
                        value: _s.voice,
                        onChanged: _asking || widget.duringTake ? null : _setVoice,
                      ),
                    _slider(
                      _s.voice && !widget.floating ? 'Backup pace' : 'Speed',
                      _s.speed,
                      '${(_s.speed * 100).round()}%',
                      (v) => _update(_s.copyWith(speed: v)),
                    ),
                    _slider(
                      'Text size',
                      _s.size,
                      '${_s.size.round()}',
                      (v) => _update(_s.copyWith(size: v)),
                      min: 16,
                      max: 40,
                      divisions: 24,
                    ),
                    _slider(
                      'Start line',
                      _s.startPosition,
                      '${(_s.startPosition * 100).round()}%',
                      (v) => _update(_s.copyWith(startPosition: v)),
                      divisions: 20,
                    ),
                    Text('Move right to start the first line lower in the panel.', style: hint),
                  ],
                  _slider(
                    'Countdown',
                    _s.countdown.toDouble(),
                    _s.countdown == 0 ? 'Off' : '${_s.countdown}s',
                    widget.duringTake ? null : (v) => _update(_s.copyWith(countdown: v.round())),
                    max: 10,
                    divisions: 10,
                  ),
                  if (!widget.floating) ...[
                    _slider(
                      'Background',
                      _s.opacity,
                      '${(_s.opacity * 100).round()}%',
                      (v) => _update(_s.copyWith(opacity: v)),
                    ),
                    Row(
                      children: [
                        Expanded(
                          child: Text('Pinch or drag the corner to resize. Drag the handle to move.', style: hint),
                        ),
                        TextButton(
                          onPressed: () => _update(
                            _s.copyWith(
                              panelWidth: TeleprompterSettings.defaultPanelWidth,
                              panelHeight: 0,
                              panelX: .5,
                              panelY: 0,
                            ),
                          ),
                          child: const Text('Reset panel'),
                        ),
                      ],
                    ),
                  ],
                  if (!lyrics) ...[
                    const SizedBox(height: 6),
                    SegmentedButton<TextAlign>(
                      showSelectedIcon: false,
                      segments: const [
                        ButtonSegment(
                          value: TextAlign.left,
                          icon: Icon(Icons.format_align_left),
                          tooltip: 'Align left',
                        ),
                        ButtonSegment(
                          value: TextAlign.center,
                          icon: Icon(Icons.format_align_center),
                          tooltip: 'Center',
                        ),
                        ButtonSegment(
                          value: TextAlign.right,
                          icon: Icon(Icons.format_align_right),
                          tooltip: 'Align right',
                        ),
                      ],
                      selected: {_s.alignment},
                      onSelectionChanged: (v) => _update(_s.copyWith(alignment: v.single)),
                    ),
                    const SizedBox(height: 8),
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          for (final (i, font) in kStatusFonts.indexed)
                            Padding(
                              padding: const EdgeInsets.only(right: 8),
                              child: ChoiceChip(
                                label: Text(font.label, style: TextStyle(fontFamily: font.family)),
                                selected: _s.font == i,
                                onSelected: (_) => _update(_s.copyWith(font: i)),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                  if (!widget.floating)
                    SwitchListTile.adaptive(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Show on preview'),
                      value: _s.show,
                      onChanged: (v) => _update(_s.copyWith(show: v)),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
