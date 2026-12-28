import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'tokens.dart';

/// Mobile reference: luminous ring, with a separate 56 dp touch target.
class CreateButton extends StatelessWidget {
  const CreateButton({super.key, required this.onPressed});
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => Container(
    width: Sz.fab,
    height: Sz.fab,
    padding: const EdgeInsets.all(3),
    decoration: BoxDecoration(
      shape: BoxShape.circle,
      gradient: const SweepGradient(colors: [
        Color(0xFF79A9FF), Color(0xFFB58BFA), Color(0xFF7766CF),
        Color(0xFF79A9FF),
      ]),
      boxShadow: [BoxShadow(color: const Color(0xFF6586FF).withValues(alpha: .28), blurRadius: 16)],
    ),
    child: Material(
      color: context.pal.bg,
      shape: CircleBorder(side: BorderSide(color: const Color(0xFFB6A1FF).withValues(alpha: .4))),
      clipBehavior: Clip.antiAlias,
      child: InkWell(onTap: onPressed, child: Icon(LucideIcons.plus, size: 26, color: context.pal.text)),
    ),
  );
}
