import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/social/publication_batch.dart';
import '../../core/social/publishing_queue.dart';
import '../../core/social/queue_ticket.dart';
import '../../core/social/social_models.dart';
import 'queue_cover.dart';

/// TikTok stays manual. Copy only on an explicit tap from the queue.
class CopyTikTokCaption extends StatefulWidget {
  const CopyTikTokCaption(this.caption, {super.key});
  final String caption;

  @override
  State<CopyTikTokCaption> createState() => _CopyTikTokCaptionState();
}

class _CopyTikTokCaptionState extends State<CopyTikTokCaption> {
  Timer? _copied;

  @override
  void dispose() {
    _copied?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: _copied == null ? 'Copy TikTok caption' : 'TikTok caption copied',
    icon: Icon(_copied == null ? Icons.content_copy_outlined : Icons.check),
    onPressed: () async {
      try {
        await Clipboard.setData(ClipboardData(text: widget.caption));
        if (!mounted) return;
        _copied?.cancel();
        setState(() {
          _copied = Timer(
            const Duration(seconds: 2),
            () => setState(() => _copied = null),
          );
        });
      } on PlatformException {
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text(
                'Could not copy. Open tiktok.txt in the video folder.',
              ),
            ),
          );
        }
      }
    },
  );
}

class QueueDeliveryCard extends StatelessWidget {
  const QueueDeliveryCard({
    super.key,
    required this.batch,
    required this.queue,
    required this.initiallyExpanded,
    this.paused = false,
    required this.reveal,
    required this.preview,
  });
  final PublicationBatch batch;
  final PublishingQueue queue;
  final bool initiallyExpanded, paused;
  final VoidCallback reveal, preview;

  Future<void> _act(
    BuildContext context,
    Future<void> Function() action, {
    String? prompt,
    String? button,
  }) async {
    if (prompt != null) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text('Video ${batch.ticket!.video.number}'),
          content: Text(prompt),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Go back'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(button!),
            ),
          ],
        ),
      );
      if (confirmed != true || !context.mounted) return;
    }
    try {
      await action();
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.toString())));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = batch.ticket!;
    final video = t.video;
    final list = batch.deliveries;
    final start = t.at.toLocal();
    final date = MaterialLocalizations.of(context).formatMediumDate(start);
    final time = TimeOfDay.fromDateTime(start).format(context);
    final done = list.where((d) => d.state == DeliveryState.published).length;
    final pending = list
        .where(
          (d) =>
              d.state == DeliveryState.failed ||
              d.state == DeliveryState.waiting,
        )
        .toList();
    final canCancel =
        pending.length == list.length && list.every((d) => d.remoteId == null);
    final needsCover = list
        .where((d) => d.complete && d.hasCover && d.coverSent == false)
        .map((d) => d.platform.label);
    final theme = Theme.of(context);
    final status = switch (t.stage) {
      QueueStage.waiting => t.scheduled ? '$date at $time' : 'Waiting',
      QueueStage.running => 'Publishing',
      QueueStage.review => 'Needs review',
      QueueStage.done => t.archive ? 'Published and archived' : 'Published',
    };
    final primary = theme.colorScheme.primary;
    return Material(
      borderRadius: BorderRadius.circular(14),
      color: const Color(0xff1c1b20),
      clipBehavior: Clip.antiAlias,
      child: ExpansionTile(
        // Expanded state and text scroll offsets must not share the list's key.
        key: PageStorageKey(batch.id),
        initiallyExpanded: initiallyExpanded,
        shape: const Border(),
        childrenPadding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
        leading: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (video.coverPath != null) ...[
              SizedBox(
                width: 27,
                height: 48,
                child: QueueCover(video: video, videoPath: t.videoPath),
              ),
              const SizedBox(width: 12),
            ],
            Text(
              video.number,
              style: theme.textTheme.titleMedium?.copyWith(color: primary),
            ),
          ],
        ),
        title: Text(
          list.firstOrNull?.request.title ?? video.title,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
        subtitle: Text(
          '$status    ·    $done of ${list.length} confirmed    ·    ${list.map((d) => d.platform.label).join(', ')}'
          '${needsCover.isNotEmpty ? '    ·    Check ${needsCover.join(', ')} cover' : ''}',
        ),
        children: [
          if (t.problem != null)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.info_outline),
              title: SelectableText(
                t.problem!,
                key: const PageStorageKey('problem'),
              ),
            ),
          if (list.isNotEmpty && video.platformCopy.isEmpty)
            Align(
              alignment: Alignment.centerLeft,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: SelectableText(
                  list.first.request.caption,
                  key: const PageStorageKey('caption'),
                ),
              ),
            ),
          for (final d in list) ...[
            _destination(context, d),
            if (video.platformCopy.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(36, 0, 8, 12),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: SelectableText(
                    d.request.caption,
                    key: PageStorageKey('caption-${d.platform.name}'),
                  ),
                ),
              ),
          ],
          const Divider(height: 20),
          Row(
            children: [
              TextButton.icon(
                onPressed: preview,
                icon: const Icon(Icons.play_arrow),
                label: const Text('Preview'),
              ),
              TextButton.icon(
                onPressed: reveal,
                icon: const Icon(Icons.folder_open),
                label: const Text('Show in Finder'),
              ),
              if (video.platformCopy[SocialPlatform.tiktok] case final text?)
                CopyTikTokCaption(text),
              const Spacer(),
              if (!t.complete && canCancel)
                TextButton(
                  onPressed: queue.busy
                      ? null
                      : () => _act(
                          context,
                          () => queue.cancel(batch.id),
                          prompt: 'Remove this video from the queue? Its files will stay in Ready to Post.',
                          button: 'Remove from queue',
                        ),
                  child: const Text('Cancel upload'),
                ),
              if (t.stage == QueueStage.review && pending.isNotEmpty)
                FilledButton(
                  onPressed: queue.busy || paused
                      ? null
                      : () => _act(
                          context,
                          () => queue.retry(batch.id),
                          prompt:
                              'Send this video now to ${pending.map((d) => d.label).join(', ')}? Confirmed and unconfirmed posts will be left alone.',
                          button: 'Publish now',
                        ),
                  child: Text(
                    pending.every((d) => d.state == DeliveryState.waiting)
                        ? 'Publish now'
                        : 'Retry failed',
                  ),
                ),
              if (t.stage == QueueStage.review &&
                  pending.isEmpty &&
                  (t.problem != null || done == list.length))
                FilledButton.tonal(
                  onPressed: queue.busy || paused
                      ? null
                      : () => _act(context, () => queue.retry(batch.id)),
                  child: const Text('Save results again'),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _destination(BuildContext context, Delivery d) {
    final (icon, label, color) = switch (d.state) {
      DeliveryState.published => (
        Icons.check_circle_outline,
        'Published',
        const Color(0xff87d9ad),
      ),
      DeliveryState.unknown => (
        Icons.help_outline,
        'Unconfirmed',
        Colors.amber,
      ),
      DeliveryState.failed => (Icons.error_outline, 'Failed', Colors.redAccent),
      DeliveryState.uploading => (
        Icons.cloud_upload_outlined,
        'Uploading ${(d.progress * 100).round()}%',
        Colors.blueAccent,
      ),
      DeliveryState.processing => (
        Icons.hourglass_top,
        'Processing',
        Colors.lightBlueAccent,
      ),
      _ => (Icons.schedule, 'Waiting', Colors.white54),
    };
    final uri = Uri.tryParse(d.url ?? '');
    final details = [
      label,
      if (d.platform == SocialPlatform.youtube) d.request.youtubePrivacy,
      if (d.hasCover && d.state == DeliveryState.waiting) 'Custom cover',
      if (d.hasCover && d.complete && d.coverSent != null)
        d.coverSent! ? 'Cover sent' : 'Cover unconfirmed',
      if (d.note != null) d.note!,
      if (d.error != null) d.error!,
    ];
    Widget? action;
    if (d.state == DeliveryState.published &&
        uri != null &&
        uri.scheme == 'https' &&
        uri.hasAuthority) {
      action = TextButton.icon(
        onPressed: () => launchUrl(uri, mode: LaunchMode.externalApplication),
        label: const Text('View post'),
        icon: const Icon(Icons.open_in_new, size: 17),
      );
    } else if (d.state == DeliveryState.unknown) {
      if (d.hasInstagramContainer) {
        action = TextButton(
          onPressed: queue.busy || paused
              ? null
              : () => _act(
                  context,
                  () => queue.check(
                    batch.id,
                    d.destinationId,
                    finish: d.instagramReady,
                  ),
                  prompt: d.instagramReady
                      ? 'Publish the existing Reel on ${d.label}? This uses the upload Instagram has already processed.'
                      : null,
                  button: 'Finish Reel',
                ),
          child: Text(d.instagramReady ? 'Finish Reel' : 'Check status'),
        );
      } else {
        action = TextButton(
          onPressed: queue.busy || paused
              ? null
              : () => _act(
                  context,
                  () => queue.check(
                    batch.id,
                    d.destinationId,
                    confirmedAbsent: true,
                  ),
                  prompt:
                      'Check ${d.label} first. If the post already exists, retrying could create a duplicate. Only enable a retry after confirming it is absent.',
                  button: 'I checked, enable retry',
                ),
          child: const Text('Check / retry'),
        );
      }
    }
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: Icon(icon, color: color),
      title: Text(d.label),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(details.join(' · ')),
          if (d.canApplyCover &&
              d.coverSent == false &&
              queue.useCovers &&
              queue.enabled(d.platform))
            TextButton.icon(
              onPressed: queue.busy || paused
                  ? null
                  : () => _act(
                      context,
                      () => queue.retryCover(batch.id, d.destinationId),
                      prompt:
                          'Apply the saved cover to the existing ${d.platform.label} post? The video will stay online.',
                      button: 'Apply cover',
                    ),
              icon: const Icon(Icons.image_outlined, size: 18),
              label: const Text('Retry cover'),
            ),
        ],
      ),
      trailing: action,
    );
  }
}
