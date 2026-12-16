import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:reaction_composer/reaction_composer.dart';
import 'package:video_player/video_player.dart';

import '../../core/ai/ai_errors.dart';
import '../../core/ai/ai_providers.dart';
import '../../core/ai/ai_services.dart';
import '../../core/features.dart';
import '../../core/ai/elevenlabs_client.dart';
import '../../core/ai/heygen_client.dart';
import '../../core/auto_cut.dart';
import '../../core/highlights.dart';
import '../../core/models/audio_items.dart';
import '../../core/models/effects.dart';
import '../common/format.dart';
import '../settings/ai_services_section.dart';
import 'tool_panels.dart';

/// A sound that comes with the app (made by tools/make_sounds.py).
class LibrarySound {
  const LibrarySound(this.asset, this.name, this.kind, this.icon);

  /// File name in assets/sounds/.
  final String asset;
  final String name;
  final AudioKind kind;
  final IconData icon;

  String get assetPath => 'assets/sounds/$asset';
}

const kSoundLibrary = [
  LibrarySound('whoosh.m4a', 'Whoosh', AudioKind.effect, Icons.air),
  LibrarySound('swoosh.m4a', 'Swoosh', AudioKind.effect, Icons.air),
  LibrarySound('pop.m4a', 'Pop', AudioKind.effect, Icons.bubble_chart_outlined),
  LibrarySound('bubble.m4a', 'Bubble', AudioKind.effect, Icons.bubble_chart_outlined),
  LibrarySound('ding.m4a', 'Ding', AudioKind.effect, Icons.notifications_none),
  LibrarySound('chime.m4a', 'Success chime', AudioKind.effect, Icons.celebration_outlined),
  LibrarySound('click.m4a', 'Click', AudioKind.effect, Icons.mouse_outlined),
  LibrarySound('shutter.m4a', 'Camera shutter', AudioKind.effect, Icons.camera_outlined),
  LibrarySound('boom.m4a', 'Boom', AudioKind.effect, Icons.flash_on_outlined),
  LibrarySound('riser.m4a', 'Riser', AudioKind.effect, Icons.trending_up),
  LibrarySound('glitch.m4a', 'Glitch', AudioKind.effect, Icons.blur_on),
  LibrarySound('heartbeat.m4a', 'Heartbeat', AudioKind.effect, Icons.favorite_border),
  LibrarySound('sad_trombone.m4a', 'Sad trombone', AudioKind.effect, Icons.sentiment_dissatisfied_outlined),
  LibrarySound('music_lofi.m4a', 'Lo-fi chill', AudioKind.music, Icons.nightlife_outlined),
  LibrarySound('music_upbeat.m4a', 'Upbeat', AudioKind.music, Icons.directions_run),
  LibrarySound('music_ambient.m4a', 'Calm ambient', AudioKind.music, Icons.spa_outlined),
  LibrarySound('music_suspense.m4a', 'Suspense', AudioKind.music, Icons.visibility_outlined),
];

/// What the Sounds menu asked for.
enum SoundAction { effects, music, record, fromVideo, fromFiles, speech, naturalVoice, generateEffect, generateMusic }

/// The Sounds menu: free sounds made on the iPhone, then ElevenLabs tools (marked with a key
/// until its key is added).
class SoundMenu extends ConsumerWidget {
  const SoundMenu({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final hasEleven = ref.watch(aiKeysProvider).value?.containsKey(AiService.elevenLabs) ?? false;
    final elevenOn = ref.watch(featureFlagsProvider).usesAi(AiService.elevenLabs);
    Widget item(SoundAction a, IconData icon, String title, String subtitle, {bool paid = false}) => ListTile(
      leading: Icon(icon),
      title: Text(title),
      subtitle: Text(subtitle, style: const TextStyle(fontSize: 12)),
      trailing: paid && !hasEleven
          ? const Tooltip(message: 'Needs an ElevenLabs key', child: Icon(Icons.key_outlined, size: 18))
          : null,
      onTap: () => Navigator.pop(context, a),
    );
    return SafeArea(
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 0, 16, 4),
              child: Text('Add sound', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
            ),
            item(SoundAction.effects, Icons.auto_awesome_outlined, 'Sound effects', 'Whoosh, pop, ding, boom and more'),
            item(SoundAction.music, Icons.library_music_outlined, 'Music', 'Background beds that loop and duck under your voice'),
            item(SoundAction.record, Icons.mic_none, 'Record voice-over', 'Talk over the video as it plays'),
            item(SoundAction.speech, Icons.record_voice_over_outlined, 'Text to speech', "Your words, read by the iPhone's voices"),
            item(SoundAction.fromVideo, Icons.video_library_outlined, 'From a video', 'Use the sound of a video in Photos'),
            item(SoundAction.fromFiles, Icons.folder_outlined, 'From Files', 'An audio file of your own'),
            if (elevenOn) ...[
              const Padding(
                padding: EdgeInsets.fromLTRB(16, 12, 16, 0),
                child: Text('ElevenLabs (your API key)', style: TextStyle(color: Colors.white60, fontSize: 13)),
              ),
              item(SoundAction.naturalVoice, Icons.graphic_eq, 'Natural voice', 'Lifelike voices read your text', paid: true),
              item(
                SoundAction.generateEffect,
                Icons.bolt_outlined,
                'Sound effect from words',
                'Describe it: "crowd gasps"',
                paid: true,
              ),
              item(SoundAction.generateMusic, Icons.queue_music, 'Music from words', 'Describe it: "chill lo-fi beat"', paid: true),
            ],
          ],
        ),
      ),
    );
  }
}

/// Plays one sound at a time for previews: an app sound, a file or a web address.
class _Previewer {
  VideoPlayerController? _controller;
  String? playing;

  Future<void> play(String id, VideoPlayerController Function() make, VoidCallback changed) async {
    await stop();
    final c = make();
    _controller = c;
    playing = id;
    changed();
    try {
      await c.initialize();
      if (_controller != c) return;
      c.addListener(() {
        if (_controller == c && c.value.isInitialized && !c.value.isPlaying && c.value.position >= c.value.duration) {
          playing = null;
          changed();
        }
      });
      await c.play();
    } catch (_) {
      if (_controller == c) {
        playing = null;
        changed();
      }
    }
  }

  Future<void> stop() async {
    final c = _controller;
    _controller = null;
    playing = null;
    await c?.dispose();
  }
}

/// Picks one of the app's sounds of [kind]; tap the play button to hear it first.
class LibraryPicker extends StatefulWidget {
  const LibraryPicker({super.key, required this.kind});

  final AudioKind kind;

  @override
  State<LibraryPicker> createState() => _LibraryPickerState();
}

class _LibraryPickerState extends State<LibraryPicker> {
  final _preview = _Previewer();

  @override
  void dispose() {
    _preview.stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final sounds = kSoundLibrary.where((s) => s.kind == widget.kind).toList();
    return SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
            child: Text(
              widget.kind == AudioKind.music ? 'Music' : 'Sound effects',
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
            ),
          ),
          Flexible(
            child: ListView(
              shrinkWrap: true,
              children: [
                for (final s in sounds)
                  ListTile(
                    leading: IconButton(
                      tooltip: _preview.playing == s.asset ? 'Stop' : 'Play',
                      icon: Icon(_preview.playing == s.asset ? Icons.stop_circle_outlined : Icons.play_circle_outline),
                      onPressed: () => _preview.playing == s.asset
                          ? _preview.stop().then((_) => setState(() {}))
                          : _preview.play(s.asset, () => VideoPlayerController.asset(s.assetPath), () {
                              if (mounted) setState(() {});
                            }),
                    ),
                    title: Text(s.name),
                    trailing: FilledButton.tonal(onPressed: () => Navigator.pop(context, s), child: const Text('Add')),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Text to speak, with the iPhone's voices: returns (text, voice id, rate).
class SpeechSheet extends ConsumerStatefulWidget {
  const SpeechSheet({super.key, required this.voices});

  final List<VoiceSpec> voices;

  @override
  ConsumerState<SpeechSheet> createState() => _SpeechSheetState();
}

class _SpeechSheetState extends ConsumerState<SpeechSheet> {
  final _text = TextEditingController();
  String? _voice;
  double _rate = 1;

  @override
  void initState() {
    super.initState();
    final lang = WidgetsBinding.instance.platformDispatcher.locale.languageCode;
    final mine = widget.voices.where((v) => v.language.startsWith(lang)).toList();
    _voice = (mine.isNotEmpty ? mine : widget.voices).firstOrNull?.id;
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final lang = WidgetsBinding.instance.platformDispatcher.locale.languageCode;
    final voices = [
      ...widget.voices.where((v) => v.language.startsWith(lang)),
      ...widget.voices.where((v) => !v.language.startsWith(lang)),
    ];
    return Padding(
      padding: EdgeInsets.fromLTRB(20, 0, 20, 16 + MediaQuery.viewInsetsOf(context).bottom),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text('Text to speech', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
          const SizedBox(height: 8),
          TextField(
            controller: _text,
            autofocus: true,
            minLines: 2,
            maxLines: 5,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(hintText: 'What should it say?'),
          ),
          const SizedBox(height: 8),
          DropdownButtonFormField<String>(
            initialValue: _voice,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'Voice'),
            items: [
              for (final v in voices)
                DropdownMenuItem(
                  value: v.id,
                  child: Text(
                    '${v.name} (${v.language})${v.quality >= 2 ? ' ★' : v.quality == 0 ? ' · fun' : ''}',
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
            ],
            onChanged: (v) => setState(() => _voice = v),
          ),
          SliderRow(
            icon: Icons.speed,
            label: 'Speed',
            value: _rate,
            min: 0.5,
            max: 1.5,
            divisions: 10,
            display: '${_rate.toStringAsFixed(1)}×',
            onChanged: (v) => setState(() => _rate = v),
          ),
          const Text(
            '★ voices sound best. Download more in iPhone Settings → Accessibility → Spoken Content → Voices.',
            style: TextStyle(fontSize: 12, color: Colors.white54),
          ),
          const SizedBox(height: 12),
          FilledButton(
            onPressed: () {
              final text = _text.text.trim();
              if (text.isEmpty) return;
              Navigator.pop(context, (text, _voice, _rate));
            },
            child: const Text('Add'),
          ),
        ],
      ),
    );
  }
}

/// Text read by an ElevenLabs voice: returns (text, voice id, voice name).
class NaturalVoiceSheet extends ConsumerStatefulWidget {
  const NaturalVoiceSheet({super.key, required this.apiKey});

  final String apiKey;

  @override
  ConsumerState<NaturalVoiceSheet> createState() => _NaturalVoiceSheetState();
}

class _NaturalVoiceSheetState extends ConsumerState<NaturalVoiceSheet> {
  final _text = TextEditingController();
  final _preview = _Previewer();
  List<ElevenVoice>? _voices;
  String? _error;
  String? _voice;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final voices = await ref.read(elevenLabsProvider).voices(widget.apiKey);
      if (!mounted) return;
      setState(() {
        _voices = voices;
        _voice = voices.firstOrNull?.id;
      });
    } on AiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  @override
  void dispose() {
    _text.dispose();
    _preview.stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final voices = _voices;
    return Padding(
      padding: EdgeInsets.fromLTRB(20, 0, 20, 16 + MediaQuery.viewInsetsOf(context).bottom),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text('Natural voice', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
          const SizedBox(height: 8),
          TextField(
            controller: _text,
            autofocus: true,
            minLines: 2,
            maxLines: 5,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(hintText: 'What should it say?'),
          ),
          const SizedBox(height: 10),
          if (_error != null)
            Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error))
          else if (voices == null)
            const Padding(padding: EdgeInsets.all(12), child: Center(child: CircularProgressIndicator()))
          else
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 220),
              child: ListView(
                shrinkWrap: true,
                children: [
                  for (final v in voices)
                    RadioListTile<String>(
                      value: v.id,
                      // ignore: deprecated_member_use
                      groupValue: _voice,
                      // ignore: deprecated_member_use
                      onChanged: (id) => setState(() => _voice = id),
                      dense: true,
                      title: Text(v.name),
                      subtitle: v.description.isEmpty ? null : Text(v.description, style: const TextStyle(fontSize: 11)),
                      secondary: v.previewUrl == null
                          ? null
                          : IconButton(
                              tooltip: 'Hear it',
                              icon: Icon(_preview.playing == v.id ? Icons.stop_circle_outlined : Icons.play_circle_outline),
                              onPressed: () => _preview.playing == v.id
                                  ? _preview.stop().then((_) => setState(() {}))
                                  : _preview.play(
                                      v.id,
                                      () => VideoPlayerController.networkUrl(Uri.parse(v.previewUrl!)),
                                      () {
                                        if (mounted) setState(() {});
                                      },
                                    ),
                            ),
                    ),
                ],
              ),
            ),
          const SizedBox(height: 12),
          FilledButton(
            onPressed: voices == null || _voice == null
                ? null
                : () {
                    final text = _text.text.trim();
                    if (text.isEmpty) return;
                    final name = voices.firstWhere((v) => v.id == _voice).name;
                    Navigator.pop(context, (text, _voice!, name));
                  },
            child: const Text('Make it'),
          ),
        ],
      ),
    );
  }
}

/// What a PromptSheet asked for.
typedef PromptResult = ({String prompt, double? seconds, String? choice});

/// A description, and optionally a length and one of a few choices, for something generated.
class PromptSheet extends StatefulWidget {
  const PromptSheet({
    super.key,
    required this.title,
    required this.hint,
    required this.suggestions,
    this.lengths = const [],
    this.initialLength,
    this.choices = const [],
    this.initialChoice,
    this.note,
    this.costFor,
  });

  final String title;
  final String hint;
  final List<String> suggestions;

  /// Lengths to choose from, in seconds; null means "let it choose". Empty: no length.
  final List<double?> lengths;
  final double? initialLength;

  /// A few options (shape, where to start...). Empty: none.
  final List<String> choices;
  final String? initialChoice;

  /// A line under the button (what it costs, how long it takes).
  final String? note;

  /// The note for a length, when it depends on it.
  final String Function(double? seconds)? costFor;

  @override
  State<PromptSheet> createState() => _PromptSheetState();
}

class _PromptSheetState extends State<PromptSheet> {
  final _text = TextEditingController();
  late double? _length = widget.initialLength;
  late String? _choice = widget.initialChoice ?? widget.choices.firstOrNull;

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
          Text(widget.title, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
          const SizedBox(height: 8),
          TextField(
            controller: _text,
            autofocus: true,
            minLines: 1,
            maxLines: 3,
            decoration: InputDecoration(hintText: widget.hint),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final s in widget.suggestions)
                ActionChip(label: Text(s, style: const TextStyle(fontSize: 12)), onPressed: () => setState(() => _text.text = s)),
            ],
          ),
          if (widget.choices.isNotEmpty) ...[
            const SizedBox(height: 12),
            Wrap(
              spacing: 6,
              children: [
                for (final c in widget.choices)
                  ChoiceChip(label: Text(c), selected: c == _choice, onSelected: (_) => setState(() => _choice = c)),
              ],
            ),
          ],
          if (widget.lengths.isNotEmpty) ...[
            const SizedBox(height: 12),
            const Text('Length', style: TextStyle(color: Colors.white70)),
            const SizedBox(height: 4),
            Wrap(
              spacing: 6,
              children: [
                for (final l in widget.lengths)
                  ChoiceChip(
                    label: Text(l == null ? 'Auto' : formatDuration(l)),
                    selected: l == _length,
                    onSelected: (_) => setState(() => _length = l),
                  ),
              ],
            ),
          ],
          const SizedBox(height: 14),
          FilledButton(
            onPressed: () {
              final text = _text.text.trim();
              if (text.isEmpty) return;
              Navigator.pop<PromptResult>(context, (prompt: text, seconds: _length, choice: _choice));
            },
            child: const Text('Make it'),
          ),
          if (widget.costFor != null || widget.note != null)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                widget.costFor?.call(_length) ?? widget.note!,
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 12, color: Colors.white54),
              ),
            ),
        ],
      ),
    );
  }
}

/// Settings for the selected added sound.
class SoundPanel extends StatelessWidget {
  const SoundPanel({
    super.key,
    required this.item,
    required this.hasTranscript,
    required this.onChanged,
    required this.onStartHere,
    required this.onEndHere,
    required this.onDelete,
    required this.onFindSpeech,
  });

  final AudioItem item;
  final bool hasTranscript;
  final void Function(AudioItem item, {String? group}) onChanged;
  final VoidCallback onStartHere;
  final VoidCallback onEndHere;
  final VoidCallback onDelete;

  /// Transcribes the take so the sound knows when you talk.
  final VoidCallback onFindSpeech;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          '${item.name} · ${formatDuration(item.duration)}',
          style: const TextStyle(color: Colors.white70, fontSize: 12),
          overflow: TextOverflow.ellipsis,
        ),
        SliderRow(
          icon: Icons.volume_up_outlined,
          label: 'Volume',
          value: item.volume,
          display: '${(item.volume * 100).round()}%',
          onChanged: (v) => onChanged(item.copyWith(volume: v), group: 'soundVolume'),
        ),
        Row(
          children: [
            const Icon(Icons.trending_up, size: 20, color: Colors.white70),
            const SizedBox(width: 8),
            const SizedBox(width: 76, child: Text('Fade in')),
            for (final v in const [0.0, 0.5, 1.5])
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: ChoiceChip(
                  label: Text(v == 0 ? 'Off' : '${v}s'),
                  selected: item.fadeIn == v,
                  onSelected: (_) => onChanged(item.copyWith(fadeIn: v)),
                ),
              ),
          ],
        ),
        Row(
          children: [
            const Icon(Icons.trending_down, size: 20, color: Colors.white70),
            const SizedBox(width: 8),
            const SizedBox(width: 76, child: Text('Fade out')),
            for (final v in const [0.0, 1.0, 3.0])
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: ChoiceChip(
                  label: Text(v == 0 ? 'Off' : '${v}s'),
                  selected: item.fadeOut == v,
                  onSelected: (_) => onChanged(item.copyWith(fadeOut: v)),
                ),
              ),
          ],
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          dense: true,
          title: const Text('Lower it while I talk'),
          subtitle: hasTranscript ? null : const Text('Needs to know when you talk.', style: TextStyle(fontSize: 12)),
          value: item.duck,
          onChanged: (v) => onChanged(item.copyWith(duck: v)),
        ),
        if (item.duck && !hasTranscript)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: onFindSpeech,
              icon: const Icon(Icons.hearing, size: 18),
              label: const Text('Find when I talk'),
            ),
          ),
        if (item.kind == AudioKind.music || item.kind == AudioKind.extracted)
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            title: const Text('Loop'),
            subtitle: const Text('Start again when it runs out.', style: TextStyle(fontSize: 12)),
            value: item.loop,
            onChanged: (v) => onChanged(
              item.copyWith(loop: v, duration: v ? item.duration : item.duration.clamp(AudioItem.minDuration, item.available)),
            ),
          ),
        const SizedBox(height: 4),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            OutlinedButton.icon(onPressed: onStartHere, icon: const Icon(Icons.first_page, size: 18), label: const Text('Start here')),
            OutlinedButton.icon(onPressed: onEndHere, icon: const Icon(Icons.last_page, size: 18), label: const Text('End here')),
            OutlinedButton.icon(
              onPressed: onDelete,
              icon: const Icon(Icons.delete_outline, size: 18),
              label: const Text('Delete'),
            ),
          ],
        ),
      ],
    );
  }
}

/// AutoCut: takes the pauses, "um"s and repeated words out using the words' times.
class AutoCutPanel extends StatelessWidget {
  const AutoCutPanel({
    super.key,
    required this.hasTranscript,
    required this.transcribing,
    required this.options,
    required this.result,
    required this.durationBefore,
    required this.onOptions,
    required this.onTranscribe,
    required this.onApply,
  });

  final bool hasTranscript;
  final bool transcribing;
  final AutoCutOptions options;
  final AutoCutResult? result;
  final double durationBefore;
  final ValueChanged<AutoCutOptions> onOptions;
  final VoidCallback onTranscribe;
  final VoidCallback onApply;

  @override
  Widget build(BuildContext context) {
    if (!hasTranscript) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text(
            'AutoCut listens to your take on this iPhone, then cuts the long pauses, "um"s and '
            'repeated words. Nothing leaves the phone.',
            style: TextStyle(color: Colors.white70),
          ),
          const SizedBox(height: 12),
          FilledButton.icon(
            onPressed: transcribing ? null : onTranscribe,
            icon: transcribing
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.hearing),
            label: Text(transcribing ? 'Listening…' : 'Listen to my take'),
          ),
        ],
      );
    }
    final r = result;
    final after = durationBefore - (r?.secondsSaved ?? 0);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            const SizedBox(width: 92, child: Text('Cut pauses over')),
            for (final v in const [0.3, 0.6, 1.0, 2.0])
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: ChoiceChip(
                  label: Text('${v}s'),
                  selected: options.maxPause == v,
                  onSelected: (_) => onOptions(options.copyWith(maxPause: v)),
                ),
              ),
          ],
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          dense: true,
          title: const Text('Remove "um", "uh" and similar'),
          value: options.fillers,
          onChanged: (v) => onOptions(options.copyWith(fillers: v)),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          dense: true,
          title: const Text('Remove repeated words'),
          subtitle: const Text('"the the best" keeps the last "the".', style: TextStyle(fontSize: 12)),
          value: options.repeats,
          onChanged: (v) => onOptions(options.copyWith(repeats: v)),
        ),
        const SizedBox(height: 6),
        Text(
          r == null || !r.changes
              ? 'Nothing to cut with these settings.'
              : '${r.cuts} cut${r.cuts == 1 ? '' : 's'}'
                    '${r.fillers > 0 ? ' · ${r.fillers} filler${r.fillers == 1 ? '' : 's'}' : ''}'
                    '${r.repeats > 0 ? ' · ${r.repeats} repeat${r.repeats == 1 ? '' : 's'}' : ''}'
                    ' · ${formatDuration(durationBefore)} → ${formatDuration(after)}',
          style: const TextStyle(color: Colors.white70),
        ),
        const SizedBox(height: 8),
        FilledButton.icon(
          onPressed: r != null && r.changes ? onApply : null,
          icon: const Icon(Icons.content_cut),
          label: const Text('Cut them'),
        ),
      ],
    );
  }
}

/// Runs [work] behind a "please wait" overlay with [message], returning its result.
Future<T?> withBusy<T>(BuildContext context, String message, Future<T> Function() work) async {
  final done = Completer<void>();
  unawaited(
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (context) => PopScope(
        canPop: false,
        child: AlertDialog(
          content: Row(
            children: [
              const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2)),
              const SizedBox(width: 16),
              Expanded(child: Text(message)),
            ],
          ),
        ),
      ),
    ).then((_) => done.complete()),
  );
  try {
    return await work();
  } finally {
    if (context.mounted) Navigator.of(context, rootNavigator: true).pop();
    await done.future;
  }
}

/// The key for [service], asking for it if it's missing. Shown with the feature's name.
Future<String?> keyFor(BuildContext context, WidgetRef ref, AiService service, String feature) =>
    requireAiKey(context, ref, service, feature: feature);

/// Effects: add one at the playhead, and choose how every cut moves.
class EffectsPanel extends StatelessWidget {
  const EffectsPanel({
    super.key,
    required this.transition,
    required this.transitionDuration,
    required this.hasCuts,
    required this.onAdd,
    required this.onTransition,
    required this.onTransitionDuration,
  });

  final CutTransition transition;
  final double transitionDuration;
  final bool hasCuts;
  final ValueChanged<EffectKind> onAdd;
  final ValueChanged<CutTransition> onTransition;
  final ValueChanged<double> onTransitionDuration;

  static IconData icon(EffectKind k) => switch (k) {
    EffectKind.flash => Icons.flash_on_outlined,
    EffectKind.shake => Icons.vibration,
    EffectKind.zoomPunch => Icons.zoom_in_map,
    EffectKind.glitch => Icons.blur_linear,
    EffectKind.blur => Icons.blur_on,
    EffectKind.mono => Icons.filter_b_and_w,
    EffectKind.vignette => Icons.vignette_outlined,
    EffectKind.pulse => Icons.graphic_eq,
  };

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text('Add at the playhead', style: TextStyle(color: Colors.white70, fontSize: 13)),
        const SizedBox(height: 6),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final k in EffectKind.values)
              ActionChip(avatar: Icon(icon(k), size: 16), label: Text(k.label), onPressed: () => onAdd(k)),
          ],
        ),
        const SizedBox(height: 14),
        Text(
          hasCuts ? 'At every cut' : 'At every cut (split or AutoCut the take first)',
          style: const TextStyle(color: Colors.white70, fontSize: 13),
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final t in CutTransition.values)
              ChoiceChip(label: Text(t.label), selected: transition == t, onSelected: (_) => onTransition(t)),
          ],
        ),
        if (transition != CutTransition.none) ...[
          const SizedBox(height: 6),
          Row(
            children: [
              const SizedBox(width: 64, child: Text('Length')),
              for (final v in const [0.2, 0.3, 0.5, 0.8])
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: ChoiceChip(
                    label: Text('${v}s'),
                    selected: transitionDuration == v,
                    onSelected: (_) => onTransitionDuration(v),
                  ),
                ),
            ],
          ),
        ],
      ],
    );
  }
}

/// The cover: a frame of the finished video with an optional title.
class CoverPanel extends StatelessWidget {
  const CoverPanel({
    super.key,
    required this.cover,
    required this.preview,
    required this.rendering,
    required this.onUseFrame,
    required this.onTitle,
    required this.onChanged,
    required this.onSave,
    required this.onRemove,
    this.onCarousel,
  });

  /// Saves frames across the video to Photos, for a carousel post.
  final VoidCallback? onCarousel;

  final CoverSettings? cover;

  /// The rendered cover (preview size), or null.
  final String? preview;
  final bool rendering;
  final VoidCallback onUseFrame;
  final VoidCallback onTitle;
  final ValueChanged<CoverSettings> onChanged;
  final VoidCallback onSave;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final c = cover;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: 84,
          height: 150,
          decoration: BoxDecoration(color: Colors.white10, borderRadius: BorderRadius.circular(8)),
          clipBehavior: Clip.antiAlias,
          child: rendering
              ? const Center(child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)))
              : preview == null
              ? const Center(child: Icon(Icons.image_outlined, color: Colors.white38))
              : Image.file(File(preview!), fit: BoxFit.cover, gaplessPlayback: true),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                c == null
                    ? 'Move the playhead to the best moment, then use that frame.'
                    : 'YouTube gets this picture as the thumbnail; Instagram starts the Reel on this frame.',
                style: const TextStyle(fontSize: 12, color: Colors.white60),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  FilledButton.tonalIcon(
                    onPressed: onUseFrame,
                    icon: const Icon(Icons.photo_camera_back_outlined, size: 18),
                    label: Text(c == null ? 'Use this frame' : 'Use this frame instead'),
                  ),
                  if (c != null)
                    OutlinedButton.icon(
                      onPressed: onTitle,
                      icon: const Icon(Icons.title, size: 18),
                      label: Text(c.title.isEmpty ? 'Add title' : 'Edit title'),
                    ),
                ],
              ),
              if (c != null && c.title.isNotEmpty) ...[
                const SizedBox(height: 4),
                Wrap(
                  spacing: 6,
                  children: [
                    ChoiceChip(label: const Text('Outline'), selected: !c.boxed, onSelected: (_) => onChanged(c.copyWith(boxed: false))),
                    ChoiceChip(label: const Text('Box'), selected: c.boxed, onSelected: (_) => onChanged(c.copyWith(boxed: true))),
                  ],
                ),
                ColorRow(
                  colors: const [0xFFFFFF, 0xFFD60A, 0xFF3B30, 0x34C759, 0x0A84FF, 0x000000],
                  value: c.color,
                  onChanged: (v) => onChanged(c.copyWith(color: v)),
                ),
                SliderRow(
                  icon: Icons.height,
                  label: 'Position',
                  value: c.cy,
                  min: 0.08,
                  max: 0.92,
                  display: '${(c.cy * 100).round()}%',
                  onChanged: (v) => onChanged(c.copyWith(cy: v)),
                ),
              ],
              Wrap(
                spacing: 8,
                children: [
                  if (c != null)
                    TextButton.icon(onPressed: onSave, icon: const Icon(Icons.download, size: 18), label: const Text('Save to Photos')),
                  if (onCarousel != null)
                    TextButton.icon(
                      onPressed: onCarousel,
                      icon: const Icon(Icons.view_carousel_outlined, size: 18),
                      label: const Text('Carousel'),
                    ),
                  if (c != null) TextButton(onPressed: onRemove, child: const Text('Remove')),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Settings for the selected effect.
class EffectPanel extends StatelessWidget {
  const EffectPanel({
    super.key,
    required this.item,
    required this.onChanged,
    required this.onStartHere,
    required this.onEndHere,
    required this.onDelete,
  });

  final EffectItem item;
  final void Function(EffectItem item, {String? group}) onChanged;
  final VoidCallback onStartHere;
  final VoidCallback onEndHere;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final k in EffectKind.values)
              ChoiceChip(
                avatar: Icon(EffectsPanel.icon(k), size: 16),
                label: Text(k.label),
                selected: item.kind == k,
                onSelected: (_) => onChanged(item.copyWith(kind: k)),
              ),
          ],
        ),
        SliderRow(
          icon: Icons.tune,
          label: 'Strength',
          value: item.intensity,
          display: '${(item.intensity * 100).round()}%',
          onChanged: (v) => onChanged(item.copyWith(intensity: v), group: 'effectStrength'),
        ),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            OutlinedButton.icon(onPressed: onStartHere, icon: const Icon(Icons.first_page, size: 18), label: const Text('Start here')),
            OutlinedButton.icon(onPressed: onEndHere, icon: const Icon(Icons.last_page, size: 18), label: const Text('End here')),
            OutlinedButton.icon(onPressed: onDelete, icon: const Icon(Icons.delete_outline, size: 18), label: const Text('Delete')),
          ],
        ),
      ],
    );
  }
}

/// AI clipper: finds the best stretches of the take and makes one of them the video.
class ClipperPanel extends StatelessWidget {
  const ClipperPanel({
    super.key,
    required this.length,
    required this.busy,
    required this.picks,
    required this.onLength,
    required this.onFind,
    required this.onPreview,
    required this.onUse,
  });

  final double length;
  final bool busy;

  /// Null before the first search.
  final List<Highlight>? picks;
  final ValueChanged<double> onLength;
  final VoidCallback onFind;
  final ValueChanged<Highlight> onPreview;
  final ValueChanged<Highlight> onUse;

  @override
  Widget build(BuildContext context) {
    final p = picks;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text(
          'Listens for laughing, cheering and loud moments, and what you say, then picks the best part. On the iPhone.',
          style: TextStyle(fontSize: 12, color: Colors.white60),
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            const SizedBox(width: 64, child: Text('Length')),
            for (final v in const [15.0, 30.0, 60.0])
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: ChoiceChip(label: Text('${v.round()}s'), selected: length == v, onSelected: (_) => onLength(v)),
              ),
          ],
        ),
        const SizedBox(height: 6),
        FilledButton.icon(
          onPressed: busy ? null : onFind,
          icon: busy
              ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
              : const Icon(Icons.content_cut),
          label: Text(busy ? 'Listening…' : (p == null ? 'Find the best part' : 'Find again')),
        ),
        if (p != null && p.isEmpty)
          const Padding(
            padding: EdgeInsets.only(top: 8),
            child: Text('Nothing stood out. Try a shorter length.', style: TextStyle(color: Colors.white70)),
          ),
        if (p != null)
          for (final (i, h) in p.indexed)
            ListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              leading: CircleAvatar(radius: 12, child: Text('${i + 1}', style: const TextStyle(fontSize: 12))),
              title: Text('${formatDuration(h.start)} – ${formatDuration(h.end)} of the take'),
              subtitle: Text(h.reason, style: const TextStyle(fontSize: 12)),
              onTap: () => onPreview(h),
              trailing: FilledButton.tonal(onPressed: () => onUse(h), child: const Text('Use it')),
            ),
      ],
    );
  }
}

/// Languages offered for translating captions: code and name.
const kCaptionLanguages = [
  ('en', 'English'),
  ('es', 'Spanish'),
  ('fr', 'French'),
  ('pt', 'Portuguese'),
  ('de', 'German'),
  ('it', 'Italian'),
  ('nl', 'Dutch'),
  ('ar', 'Arabic'),
  ('hi', 'Hindi'),
  ('zh', 'Chinese'),
  ('ja', 'Japanese'),
  ('ko', 'Korean'),
  ('tr', 'Turkish'),
  ('ru', 'Russian'),
  ('yo', 'Yoruba'),
  ('ha', 'Hausa'),
  ('ig', 'Igbo'),
  ('sw', 'Swahili'),
];

/// Picks a HeyGen avatar and the script it says: returns (avatar id, script).
class AvatarSheet extends ConsumerStatefulWidget {
  const AvatarSheet({super.key, required this.apiKey});

  final String apiKey;

  @override
  ConsumerState<AvatarSheet> createState() => _AvatarSheetState();
}

class _AvatarSheetState extends ConsumerState<AvatarSheet> {
  final _script = TextEditingController();
  List<AvatarLook>? _looks;
  String? _error;
  String? _picked;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final looks = await ref.read(heyGenProvider).looks(widget.apiKey);
      if (!mounted) return;
      setState(() {
        _looks = looks;
        _picked = looks.firstOrNull?.id;
      });
    } on AiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  @override
  void dispose() {
    _script.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final looks = _looks;
    return Padding(
      padding: EdgeInsets.fromLTRB(20, 0, 20, 16 + MediaQuery.viewInsetsOf(context).bottom),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text('AI avatar', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
          const SizedBox(height: 8),
          TextField(
            controller: _script,
            minLines: 2,
            maxLines: 5,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(hintText: 'What should the avatar say?'),
          ),
          const SizedBox(height: 10),
          if (_error != null)
            Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error))
          else if (looks == null)
            const Padding(padding: EdgeInsets.all(16), child: Center(child: CircularProgressIndicator()))
          else
            SizedBox(
              height: 150,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: looks.length,
                separatorBuilder: (_, _) => const SizedBox(width: 8),
                itemBuilder: (context, i) {
                  final l = looks[i];
                  final selected = l.id == _picked;
                  return GestureDetector(
                    onTap: () => setState(() => _picked = l.id),
                    child: SizedBox(
                      width: 92,
                      child: Column(
                        children: [
                          Container(
                            width: 92,
                            height: 118,
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(color: selected ? Colors.white : Colors.white12, width: selected ? 2 : 1),
                            ),
                            clipBehavior: Clip.antiAlias,
                            child: l.previewImage == null
                                ? const Icon(Icons.person_outline)
                                : Image.network(l.previewImage!, fit: BoxFit.cover, errorBuilder: (_, _, _) => const Icon(Icons.person_outline)),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            l.mine ? '★ ${l.name}' : l.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 11),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          const SizedBox(height: 12),
          FilledButton(
            onPressed: looks == null || _picked == null
                ? null
                : () {
                    final text = _script.text.trim();
                    if (text.isEmpty) return;
                    Navigator.pop(context, (_picked!, text));
                  },
            child: const Text('Make it'),
          ),
          const Padding(
            padding: EdgeInsets.only(top: 6),
            child: Text(
              'Uses your HeyGen credits. It takes a few minutes; keep editing and it appears on the timeline.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 12, color: Colors.white54),
            ),
          ),
        ],
      ),
    );
  }
}
