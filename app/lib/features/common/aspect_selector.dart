import 'package:flutter/material.dart';

import '../../core/models/export_preset.dart';

/// Pill that opens a sheet to pick the output shape.
class AspectPill extends StatelessWidget {
  const AspectPill({super.key, required this.value, required this.onChanged});

  final AspectPreset value;
  final ValueChanged<AspectPreset> onChanged;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.white.withValues(alpha: 0.12),
      shape: const StadiumBorder(),
      child: InkWell(
        customBorder: const StadiumBorder(),
        onTap: () async {
          final picked = await showAspectSheet(context, value);
          if (picked != null) onChanged(picked);
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(value.label, style: const TextStyle(fontWeight: FontWeight.w600)),
              const SizedBox(width: 4),
              const Icon(Icons.expand_more, size: 18),
            ],
          ),
        ),
      ),
    );
  }
}

Future<AspectPreset?> showAspectSheet(BuildContext context, AspectPreset current) {
  return showModalBottomSheet<AspectPreset>(
    context: context,
    showDragHandle: true,
    builder: (context) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final a in AspectPreset.values)
            ListTile(
              leading: _AspectIcon(a),
              title: Text('${a.label}  ·  ${a.sizeLabel}'),
              subtitle: Text(a.platforms),
              trailing: a == current ? const Icon(Icons.check) : null,
              onTap: () => Navigator.pop(context, a),
            ),
          const SizedBox(height: 8),
        ],
      ),
    ),
  );
}

class _AspectIcon extends StatelessWidget {
  const _AspectIcon(this.aspect);

  final AspectPreset aspect;

  @override
  Widget build(BuildContext context) {
    const box = 28.0;
    final w = aspect.ratio >= 1 ? box : box * aspect.ratio;
    final h = aspect.ratio >= 1 ? box / aspect.ratio : box;
    return SizedBox(
      width: box,
      height: box,
      child: Center(
        child: Container(
          width: w,
          height: h,
          decoration: BoxDecoration(
            border: Border.all(color: Colors.white70, width: 1.5),
            borderRadius: BorderRadius.circular(3),
          ),
        ),
      ),
    );
  }
}

/// Horizontal chips for the export screen.
class AspectChips extends StatelessWidget {
  const AspectChips({super.key, required this.value, required this.onChanged});

  final AspectPreset value;
  final ValueChanged<AspectPreset> onChanged;

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Row(
        children: [
          for (final a in AspectPreset.values)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: ChoiceChip(
                label: Text(a.label),
                selected: a == value,
                onSelected: (_) => onChanged(a),
              ),
            ),
        ],
      ),
    );
  }
}
