import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/models/export_preset.dart';
import '../../core/providers.dart';
import '../../core/services/download_api.dart';
import '../../core/services/settings_store.dart';
import 'ai_services_section.dart';
import 'social_accounts_section.dart';

class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  late final TextEditingController _url;
  late final TextEditingController _token;
  String? _testResult;
  bool _testOk = false;
  bool _testing = false;

  @override
  void initState() {
    super.initState();
    final s = ref.read(settingsProvider);
    _url = TextEditingController(text: s.serverUrl);
    _token = TextEditingController(text: s.token);
  }

  @override
  void dispose() {
    _url.dispose();
    _token.dispose();
    super.dispose();
  }

  Future<void> _saveServer() async {
    final s = ref.read(settingsProvider);
    await ref.read(settingsProvider.notifier).update(
      s.copyWith(serverUrl: _url.text.trim(), token: _token.text.trim()),
    );
  }

  Future<void> _test() async {
    await _saveServer();
    setState(() {
      _testing = true;
      _testResult = null;
    });
    try {
      final h = await ref.read(downloadApiProvider).testConnection();
      final notes = [
        'yt-dlp ${h.ytDlp}',
        h.ffmpeg ? 'ffmpeg ok' : 'ffmpeg missing',
        h.jsRuntime != null ? 'YouTube runtime: ${h.jsRuntime}' : 'no JS runtime (YouTube may fail)',
      ];
      setState(() {
        _testOk = true;
        _testResult = 'Connected.  ${notes.join('  ·  ')}';
      });
    } on DownloadApiException catch (e) {
      setState(() {
        _testOk = false;
        _testResult = e.message;
      });
    } finally {
      if (mounted) setState(() => _testing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(settingsProvider);
    final notifier = ref.read(settingsProvider.notifier);
    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Text('Downloads', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Download on this iPhone first'),
            subtitle: const Text(
              "Uses your phone's own connection, which works for YouTube and Instagram. "
              'If the phone cannot download a link, the server below is used.',
              style: TextStyle(fontSize: 12),
            ),
            value: s.downloadOnDevice,
            onChanged: (v) => notifier.update(s.copyWith(downloadOnDevice: v)),
          ),
          const SizedBox(height: 8),
          const Text('Download server (backup)', style: TextStyle(fontWeight: FontWeight.w600)),
          const SizedBox(height: 4),
          const Text(
            'Your own server, for example https://react.yourdomain.com, or your Mac running "make run" in the server folder. Enter its address and token.',
            style: TextStyle(color: Colors.white60, fontSize: 13),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _url,
            keyboardType: TextInputType.url,
            autocorrect: false,
            decoration: const InputDecoration(
              labelText: 'Server address',
              hintText: 'http://your-mac.local:8787',
              border: OutlineInputBorder(),
            ),
            onEditingComplete: _saveServer,
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _token,
            autocorrect: false,
            obscureText: true,
            decoration: const InputDecoration(labelText: 'Token', border: OutlineInputBorder()),
            onEditingComplete: _saveServer,
          ),
          const SizedBox(height: 12),
          FilledButton.tonal(
            onPressed: _testing ? null : _test,
            child: Text(_testing ? 'Testing...' : 'Save and test connection'),
          ),
          if (_testResult != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                _testResult!,
                style: TextStyle(color: _testOk ? Colors.greenAccent : Theme.of(context).colorScheme.error),
              ),
            ),
          const Divider(height: 40),
          const SocialAccountsSection(),
          const Divider(height: 40),
          const AiServicesSection(),
          const Divider(height: 40),
          const Text('Recording', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
          const SizedBox(height: 8),
          const Text('Default shape', style: TextStyle(color: Colors.white70)),
          const SizedBox(height: 6),
          SegmentedButton<AspectPreset>(
            segments: [
              for (final a in AspectPreset.values) ButtonSegment(value: a, label: Text(a.label)),
            ],
            selected: {s.defaultAspect},
            onSelectionChanged: (v) => notifier.update(s.copyWith(defaultAspect: v.first)),
          ),
          const SizedBox(height: 16),
          const Text('Camera quality', style: TextStyle(color: Colors.white70)),
          const SizedBox(height: 6),
          SegmentedButton<CameraQuality>(
            segments: const [
              ButtonSegment(value: CameraQuality.hd1080, label: Text('1080p')),
              ButtonSegment(value: CameraQuality.uhd4k, label: Text('4K')),
            ],
            selected: {s.cameraQuality},
            onSelectionChanged: (v) => notifier.update(s.copyWith(cameraQuality: v.first)),
          ),
          const SizedBox(height: 6),
          const Text(
            'Exports are 1080p either way. 4K gives a sharper camera when it is cropped into a window but uses more storage.',
            style: TextStyle(color: Colors.white54, fontSize: 12),
          ),
        ],
      ),
    );
  }
}
