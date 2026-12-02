import 'package:flutter/material.dart';

import '../../core/models/layout_spec.dart';

/// Row of round layout buttons: camera only, left/right, bubble, top/bottom.
class LayoutPicker extends StatelessWidget {
  const LayoutPicker({super.key, required this.value, required this.onChanged});

  final LayoutType value;
  final ValueChanged<LayoutType> onChanged;

  static const _items = <(LayoutType, IconData, String)>[
    (LayoutType.cameraOnly, Icons.account_circle_outlined, 'Camera only'),
    (LayoutType.splitHorizontal, Icons.vertical_split_outlined, 'Left and right'),
    (LayoutType.pip, Icons.picture_in_picture_alt_outlined, 'Bubble'),
    (LayoutType.splitVertical, Icons.view_agenda_outlined, 'Top and bottom'),
  ];

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        for (final (type, icon, label) in _items)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Tooltip(
              message: label,
              child: Semantics(
                button: true,
                selected: value == type,
                label: label,
                child: InkResponse(
                  onTap: () => onChanged(type),
                  radius: 30,
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 150),
                    width: value == type ? 54 : 48,
                    height: value == type ? 54 : 48,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: Colors.white.withValues(alpha: 0.06),
                      border: Border.all(
                        color: value == type ? Colors.white : Colors.white24,
                        width: value == type ? 2.5 : 1,
                      ),
                    ),
                    child: Icon(icon, color: Colors.white, size: value == type ? 26 : 22),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}
