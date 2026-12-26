import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';

import '../common/format.dart';
import 'prompt_panel.dart';
import 'prompter_voice.dart';
import 'recording_controller.dart';
import 'script_follower.dart';
import 'teleprompter_settings.dart';

export 'teleprompter_settings.dart';

/// A private layer over the viewfinder. A lyric movie uses the source player's
/// clock and scrubber. A typed script has its own rehearsal and recording clock.
class Teleprompter extends StatefulWidget {
  const Teleprompter({
    super.key,
    required this.settings,
    required this.state,
    this.hidden = false,
    this.lyrics,
    this.onToggleLyrics,
    this.onEdit,
    this.onPanelChanged,
    this.editing = false,
  });

  final TeleprompterSettings settings;
  final RecState state;
  final bool hidden;
  final Widget? lyrics;
  final VoidCallback? onToggleLyrics;
  final ValueChanged<int?>? onEdit;
  final ValueChanged<TeleprompterSettings>? onPanelChanged;
  final bool editing;

  @override
  State<Teleprompter> createState() => _TeleprompterState();
}

class _TeleprompterState extends State<Teleprompter> with SingleTickerProviderStateMixin {
  final _scroll = ScrollController();
  final _paragraph = GlobalKey();
  final _voice = PrompterVoice();
  late final Ticker _ticker = createTicker(_tick);
  ScriptFollower? _follower;
  Duration _last = Duration.zero;
  Offset? _doubleTap;
  int? _resizeAnchor;
  double _travel = 0;
  bool _rehearsing = false;
  bool _held = false;
  bool _fallback = false;

  bool get _idle => widget.state == RecState.idle;
  bool get _playing =>
      !_held &&
      !widget.hidden &&
      !widget.editing &&
      widget.lyrics == null &&
      (widget.state == RecState.recording || (_idle && _rehearsing));
  bool get _listening => _playing && !_idle && widget.settings.voice && !_fallback;
  String get _script => widget.settings.script.trim();

  @override
  void initState() {
    super.initState();
    _sync();
  }

  @override
  void didUpdateWidget(Teleprompter old) {
    super.didUpdateWidget(old);
    final start = widget.state == RecState.recording && old.state != RecState.recording && old.state != RecState.paused;
    final changed = (widget.lyrics == null) != (old.lyrics == null);
    if (widget.editing) _rehearsing = false;
    if (!changed &&
        !start &&
        (widget.settings.size != old.settings.size ||
            widget.settings.font != old.settings.font ||
            widget.settings.script != old.settings.script ||
            widget.settings.panelWidth != old.settings.panelWidth)) {
      _restoreLine(_resizeAnchor ?? _currentLine());
      _resizeAnchor = null;
    }
    if (start || changed || widget.state == RecState.countdown && old.state == RecState.idle) {
      _rehearsing = _held = _fallback = false;
      _follower = null;
      if (_scroll.hasClients) _scroll.jumpTo(0);
    }
    _sync();
  }

  void _sync() {
    if (_listening) {
      if (_follower == null) {
        _follower = ScriptFollower(_script);
        final text = _renderText;
        if (text != null && _scroll.hasClients) {
          final anchor = text.getPositionForOffset(Offset(0, _scroll.offset + 1));
          _follower!.reset(anchor.offset);
        }
        unawaited(_voice.start(transcript: _follow, unavailable: _useTimer));
      }
    } else {
      _follower = null;
      unawaited(_voice.stop());
    }
    if (_playing && !_listening) {
      if (!_ticker.isActive) {
        _last = Duration.zero;
        _ticker.start();
      }
    } else {
      _ticker.stop();
    }
  }

  RenderParagraph? get _renderText => _paragraph.currentContext?.findRenderObject() as RenderParagraph?;

  int? _currentLine() {
    if (!_scroll.hasClients || _scroll.offset <= 0) return null;
    return _renderText?.getPositionForOffset(Offset(0, _scroll.offset + 1)).offset;
  }

  void _restoreLine(int? offset) {
    if (offset == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      final paragraph = _renderText;
      if (paragraph == null) return;
      final line = offset >= _script.length
          ? 0.0
          : paragraph.getOffsetForCaret(TextPosition(offset: offset), Rect.zero).dy;
      _scroll.jumpTo(line.clamp(0.0, _scroll.position.maxScrollExtent));
    });
  }

  void _follow(String transcript) {
    final text = _renderText;
    if (!mounted || !_listening || text == null || !_scroll.hasClients) return;
    final matched = _follower?.follow(transcript);
    if (matched == null) return;
    // The next line may be entirely below a low cue. Reveal it as soon as
    // the speaker finishes this line, including across paragraph breaks.
    final offset = _follower!.nextWordOffset ?? matched;
    final line = text.getOffsetForCaret(TextPosition(offset: offset), Rect.zero).dy;
    final target = math.min(line, _scroll.position.maxScrollExtent);
    if (target <= _scroll.offset + 1) return;
    _scroll.animateTo(target, duration: const Duration(milliseconds: 200), curve: Curves.easeOut);
  }

  void _useTimer(String message) {
    if (!mounted || !_listening) return;
    setState(() => _fallback = true);
    _sync();
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$message Using timed scrolling.')));
  }

  void _tick(Duration elapsed) {
    final dt = (elapsed - _last).inMicroseconds / 1e6;
    _last = elapsed;
    if (!_scroll.hasClients) return;
    final max = _scroll.position.maxScrollExtent;
    if (_scroll.offset >= max) {
      setState(() => _held = true);
      _sync();
      return;
    }
    _scroll.jumpTo(math.min(max, _scroll.offset + widget.settings.pointsPerSecond * dt));
  }

  void _toggle() {
    if (!_idle && widget.state != RecState.recording) return;
    final play = !_playing;
    if (play && _scroll.hasClients && _scroll.offset >= _scroll.position.maxScrollExtent) _scroll.jumpTo(0);
    setState(() {
      _rehearsing = _idle && play;
      _held = !play;
    });
    _sync();
  }

  void _rewind() {
    if (_scroll.hasClients) _scroll.jumpTo(0);
    _follower?.reset(0);
  }

  @override
  void dispose() {
    unawaited(_voice.stop());
    _ticker.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Widget _reader(double height, double scaledLineHeight) {
    final s = widget.settings;
    // Text lays out in whole logical pixels. Round down the cap so even a
    // resized panel still fits one full line at large system text sizes.
    final line = math.min(height >= 1 ? height.floorToDouble() : height, scaledLineHeight);
    final available = height - line;
    final margin = math.min(line, available) * .25;
    final lead = margin + (available - 2 * margin) * s.startPosition;
    // Keep the total padding constant. The last line stops at the cue and
    // moving the cue never changes the play time or voice-following offsets.
    final tail = available - lead;
    final fade = line * .65;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: _toggle,
      child: Stack(
        children: [
          Positioned(
            top: lead + (line - 16) / 2,
            left: 0,
            child: const Icon(Icons.arrow_right, size: 16, color: Colors.white),
          ),
          Positioned.fill(
            left: 16,
            right: 16,
            child: NotificationListener<ScrollMetricsNotification>(
              onNotification: (n) {
                if (_travel != n.metrics.maxScrollExtent) setState(() => _travel = n.metrics.maxScrollExtent);
                return false;
              },
              child: NotificationListener<ScrollStartNotification>(
                onNotification: (n) {
                  if (n.dragDetails != null && _playing) _toggle();
                  return false;
                },
                child: ShaderMask(
                  blendMode: BlendMode.dstIn,
                  shaderCallback: (rect) => LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: const [Colors.transparent, Colors.white, Colors.white, Colors.transparent],
                    stops: [0, math.min(lead, fade) / height, 1 - math.min(tail, fade) / height, 1],
                  ).createShader(rect),
                  child: SingleChildScrollView(
                    controller: _scroll,
                    physics: const ClampingScrollPhysics(),
                    padding: EdgeInsets.only(top: lead, bottom: tail),
                    child: SizedBox(
                      width: double.infinity,
                      child: Text(
                        _script,
                        key: _paragraph,
                        style: s.style,
                        textAlign: s.alignment,
                        textScaler: line < scaledLineHeight
                            ? TextScaler.linear(line / (s.size * TeleprompterSettings.lineSpacing))
                            : null,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  bool get _canEdit =>
      widget.onEdit != null &&
      !widget.editing &&
      (_idle || widget.state == RecState.recording || widget.state == RecState.paused);

  void _editAtTap() {
    final tap = _doubleTap;
    final paragraph = _renderText;
    final offset = paragraph == null || tap == null
        ? null
        : paragraph.getPositionForOffset(paragraph.globalToLocal(tap)).offset;
    widget.onEdit?.call(offset);
  }

  Widget _controls(double width, Widget move, Widget resize) {
    final script = widget.lyrics == null;
    Widget button(String tooltip, IconData icon, VoidCallback? action) => SizedBox(
      width: 44,
      child: IconButton(tooltip: tooltip, onPressed: action, icon: Icon(icon, size: 20)),
    );
    return Row(
      children: [
        if (widget.onEdit != null && width >= 136)
          button('Edit teleprompter', Icons.edit_outlined, _canEdit ? () => widget.onEdit!(null) : null),
        if (script && _idle && width >= 286)
          Text(
            '~${formatDuration(_travel / widget.settings.pointsPerSecond)}',
            style: const TextStyle(color: Colors.white70, fontSize: 12),
          ),
        if (_listening && width >= 208) const Icon(Icons.graphic_eq, size: 18, color: Colors.white),
        Expanded(child: move),
        if (script && _idle && width >= 224) button('Rewind script', Icons.replay, _rewind),
        if (script && width >= 176)
          button(
            _playing ? 'Pause script' : 'Play script',
            _playing ? Icons.pause : Icons.play_arrow,
            _idle || widget.state == RecState.recording ? _toggle : null,
          ),
        resize,
      ],
    );
  }

  Widget _readingArea(double height, double line) {
    final lyrics = widget.lyrics;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onDoubleTapDown: _canEdit ? (d) => _doubleTap = d.globalPosition : null,
      onDoubleTap: _canEdit ? _editAtTap : null,
      child: lyrics == null
          ? _reader(height, line)
          : GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: widget.onToggleLyrics,
              child: ShaderMask(
                blendMode: BlendMode.dstIn,
                shaderCallback: (rect) => const LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Colors.transparent, Colors.white, Colors.white, Colors.transparent],
                  stops: [0, .16, .84, 1],
                ).createShader(rect),
                child: lyrics,
              ),
            ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final line = MediaQuery.textScalerOf(context).scale(widget.settings.size) * TeleprompterSettings.lineSpacing;
    return Offstage(
      offstage: widget.hidden,
      child: PromptPanel(
        settings: widget.settings,
        autoHeight: (width) => widget.lyrics == null ? line * 3.95 : width * .4,
        controls: _controls,
        reader: (height) => _readingArea(height, line),
        onBegin: () => _resizeAnchor = _currentLine(),
        onChanged: (settings) {
          widget.onPanelChanged?.call(settings);
          if (settings.panelWidth == widget.settings.panelWidth) _resizeAnchor = null;
        },
      ),
    );
  }
}
