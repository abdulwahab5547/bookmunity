import 'package:flutter/material.dart';

import '../../../design/brutal_theme.dart';

/// A small pill: "Plus" on locked options, "Best value" on the yearly plan,
/// and the supporter badge next to a Plus reader's name.
class PlusTag extends StatelessWidget {
  const PlusTag({
    this.label = 'Plus',
    this.color = BrutalColors.yellow,
    this.icon,
    super.key,
  });

  /// The supporter badge shown next to a Plus reader's name.
  const PlusTag.supporter({super.key})
    : label = 'Plus',
      color = BrutalColors.yellow,
      icon = Icons.favorite;

  final String label;
  final Color color;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: icon == null ? label : 'Bookmunity Plus supporter',
      excludeSemantics: true,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
        decoration: BoxDecoration(
          color: color,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: BrutalColors.ink, width: 1.2),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[
              Icon(icon, size: 11, color: BrutalColors.ink),
              const SizedBox(width: 3),
            ],
            Text(
              label,
              style: const TextStyle(
                color: BrutalColors.ink,
                fontSize: 11,
                fontWeight: FontWeight.w700,
                height: 1.3,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
