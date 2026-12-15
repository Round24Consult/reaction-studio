import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/ai/acrcloud_client.dart';
import '../../core/ai/ai_errors.dart';
import '../../core/ai/ai_providers.dart';
import '../../core/ai/ai_services.dart';
import '../../core/features.dart';

/// Settings: the API keys for paid AI tools. Each tool that needs one stays off until its key
/// is added.
class AiServicesSection extends ConsumerWidget {
  const AiServicesSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final keys = ref.watch(aiKeysProvider).value ?? const {};
    final features = ref.watch(featureFlagsProvider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('AI services', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
        const SizedBox(height: 4),
        const Text(
          'Optional paid tools that use your own API key. Each use is billed to your account '
          'with that service. Keys stay in this iPhone\'s Keychain and go only to their own service.',
          style: TextStyle(color: Colors.white60, fontSize: 13),
        ),
        const SizedBox(height: 6),
        for (final service in AiService.values.where(features.usesAi))
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(_icon(service)),
            title: Text(service.title),
            subtitle: Text(
              keys[service] == null
                  ? service.uses
                  : 'Key added (${keyTail(service == AiService.acrCloud ? (AcrCredentials.parse(keys[service])?.accessKey ?? '') : keys[service]!)})',
              style: const TextStyle(fontSize: 12),
            ),
            isThreeLine: keys[service] == null,
            trailing: keys[service] == null
                ? FilledButton.tonal(
                    onPressed: () => showAiKeySheet(context, ref, service),
                    child: const Text('Add key'),
                  )
                : TextButton(
                    onPressed: () => showAiKeySheet(context, ref, service),
                    child: const Text('Change'),
                  ),
          ),
      ],
    );
  }

  static IconData _icon(AiService s) => switch (s) {
    AiService.elevenLabs => Icons.record_voice_over_outlined,
    AiService.fal => Icons.auto_awesome_outlined,
    AiService.claude => Icons.psychology_outlined,
    AiService.heyGen => Icons.face_retouching_natural_outlined,
    AiService.acrCloud => Icons.copyright_outlined,
  };
}

/// The key of [service], or null after telling you that [feature] needs one and offering to
/// add it there and then.
Future<String?> requireAiKey(
  BuildContext context,
  WidgetRef ref,
  AiService service, {
  required String feature,
}) async {
  if (!ref.read(featureFlagsProvider).usesAi(service)) {
    if (context.mounted) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text('$feature is turned off.')));
    }
    return null;
  }
  final keys = await ref.read(aiKeysProvider.future);
  final existing = keys[service];
  if (existing != null) return existing;
  if (!context.mounted) return null;
  final add = await showModalBottomSheet<bool>(
    context: context,
    showDragHandle: true,
    builder: (context) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Icon(Icons.key_outlined),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    '$feature needs your ${service.title} API key',
                    style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Text(
              "You haven't added one yet, so this tool is off. ${service.title} charges your own "
              'account for each use. Add your key to turn it on; you can change or remove it any '
              'time in Settings → AI services.',
              style: const TextStyle(color: Colors.white70),
            ),
            const SizedBox(height: 16),
            FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Add key')),
            TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Not now')),
          ],
        ),
      ),
    ),
  );
  if (add != true || !context.mounted) return null;
  final saved = await showAiKeySheet(context, ref, service);
  if (!saved) return null;
  return (await ref.read(aiKeysProvider.future))[service];
}

/// Asks for [service]'s key, checks it where the service allows, and saves it. True when a key
/// was saved.
Future<bool> showAiKeySheet(BuildContext context, WidgetRef ref, AiService service) async {
  final saved = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => _KeySheet(service: service),
  );
  return saved ?? false;
}

class _KeySheet extends ConsumerStatefulWidget {
  const _KeySheet({required this.service});

  final AiService service;

  @override
  ConsumerState<_KeySheet> createState() => _KeySheetState();
}

class _KeySheetState extends ConsumerState<_KeySheet> {
  final _controller = TextEditingController();
  // ACRCloud needs three values.
  final _host = TextEditingController();
  final _secret = TextEditingController();
  bool _checking = false;
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    _host.dispose();
    _secret.dispose();
    super.dispose();
  }

  Future<void> _paste() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text?.trim();
    if (text != null && text.isNotEmpty) setState(() => _controller.text = text);
  }

  Future<void> _save() async {
    var key = _controller.text.trim();
    if (widget.service == AiService.acrCloud) {
      final creds = AcrCredentials.parse('${_host.text}|$key|${_secret.text}');
      if (creds == null) {
        setState(() => _error = 'Fill in the host, access key and secret.');
        return;
      }
      key = creds.stored;
    }
    if (key.isEmpty) return;
    setState(() {
      _checking = true;
      _error = null;
    });
    try {
      switch (widget.service) {
        case AiService.elevenLabs:
          await ref.read(elevenLabsProvider).checkKey(key);
        case AiService.claude:
          await ref.read(claudeProvider).checkKey(key);
        case AiService.heyGen:
          await ref.read(heyGenProvider).checkKey(key);
        case AiService.fal || AiService.acrCloud:
          break;
      }
      await ref.read(aiKeysProvider.notifier).save(widget.service, key);
      if (mounted) Navigator.pop(context, true);
    } on AiException catch (e) {
      setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  Future<void> _remove() async {
    await ref.read(aiKeysProvider.notifier).remove(widget.service);
    if (mounted) Navigator.pop(context, false);
  }

  @override
  Widget build(BuildContext context) {
    final service = widget.service;
    final current = ref.watch(aiKeysProvider).value?[service];
    return Padding(
      padding: EdgeInsets.fromLTRB(20, 0, 20, 16 + MediaQuery.viewInsetsOf(context).bottom),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('${service.title} API key', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
          const SizedBox(height: 6),
          Text(service.uses, style: const TextStyle(color: Colors.white70, fontSize: 13)),
          const SizedBox(height: 4),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              style: TextButton.styleFrom(padding: EdgeInsets.zero),
              onPressed: () => launchUrl(Uri.parse(service.keyUrl), mode: LaunchMode.externalApplication),
              icon: const Icon(Icons.open_in_new, size: 16),
              label: Text('Get a key from ${service.title}'),
            ),
          ),
          if (service == AiService.acrCloud) ...[
            TextField(
              controller: _host,
              autocorrect: false,
              enableSuggestions: false,
              keyboardType: TextInputType.url,
              decoration: const InputDecoration(labelText: 'Host', hintText: 'identify-eu-west-1.acrcloud.com'),
            ),
            const SizedBox(height: 6),
          ],
          TextField(
            controller: _controller,
            autocorrect: false,
            enableSuggestions: false,
            obscureText: true,
            decoration: InputDecoration(
              labelText: current == null ? 'Paste your key' : 'New key (now ${keyTail(current)})',
              hintText: service.hint,
              errorText: _error,
              errorMaxLines: 3,
              suffixIcon: IconButton(tooltip: 'Paste', icon: const Icon(Icons.content_paste), onPressed: _paste),
            ),
            onSubmitted: (_) => _save(),
          ),
          if (service == AiService.acrCloud) ...[
            const SizedBox(height: 6),
            TextField(
              controller: _secret,
              autocorrect: false,
              enableSuggestions: false,
              obscureText: true,
              decoration: const InputDecoration(labelText: 'Access secret'),
            ),
          ],
          const SizedBox(height: 14),
          FilledButton(
            onPressed: _checking ? null : _save,
            child: _checking
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : Text(
                    service == AiService.fal || service == AiService.acrCloud ? 'Save' : 'Check and save',
                  ),
          ),
          if (current != null)
            TextButton(
              onPressed: _checking ? null : _remove,
              child: Text('Remove key', style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ),
        ],
      ),
    );
  }
}
