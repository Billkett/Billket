import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme/stitch_theme.dart';

/// The sheet that appears when a row in a list is pressed and held.
///
/// Shows what is about to be removed, short notes on what happens to it, and
/// one clear red Delete button. Returns true only when Delete is tapped.
Future<bool> showDeleteActionSheet(
  BuildContext context, {
  required String title,
  String? subtitle,
  required IconData icon,
  String deleteLabel = 'Delete',
  List<String> notes = const [],
  String? warning,
}) async {
  HapticFeedback.mediumImpact();
  final ok = await showModalBottomSheet<bool>(
    context: context,
    useSafeArea: true,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (ctx) => _DeleteSheet(
      title: title,
      subtitle: subtitle,
      icon: icon,
      deleteLabel: deleteLabel,
      notes: notes,
      warning: warning,
    ),
  );
  return ok == true;
}

class _DeleteSheet extends StatelessWidget {
  const _DeleteSheet({
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.deleteLabel,
    required this.notes,
    required this.warning,
  });

  final String title;
  final String? subtitle;
  final IconData icon;
  final String deleteLabel;
  final List<String> notes;
  final String? warning;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: const BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      padding: EdgeInsets.fromLTRB(20, 10, 20, 16 + MediaQuery.of(context).padding.bottom),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Center(
            child: Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: const Color(0xFFD9DCE3),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
          const SizedBox(height: 18),
          Row(children: [
            Container(
              width: 48,
              height: 48,
              decoration: BoxDecoration(
                color: StitchColors.error.withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(14),
              ),
              child: Icon(icon, color: StitchColors.error, size: 24),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800, height: 1.2)),
                if (subtitle != null && subtitle!.trim().isNotEmpty) ...[
                  const SizedBox(height: 3),
                  Text(subtitle!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 13, color: StitchColors.textSecondary)),
                ],
              ]),
            ),
          ]),
          if (warning != null) ...[
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: const Color(0xFFFFF7E6),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: const Color(0xFFFFE0A3)),
              ),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Icon(Icons.info_outline_rounded, size: 18, color: StitchColors.warning),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(warning!,
                      style: const TextStyle(fontSize: 12.5, height: 1.35, fontWeight: FontWeight.w600)),
                ),
              ]),
            ),
          ],
          if (notes.isNotEmpty) ...[
            const SizedBox(height: 14),
            for (final n in notes)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  const Padding(
                    padding: EdgeInsets.only(top: 2),
                    child: Icon(Icons.check_circle_outline_rounded, size: 15, color: StitchColors.textSecondary),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(n,
                        style: const TextStyle(fontSize: 12.5, height: 1.35, color: StitchColors.textSecondary)),
                  ),
                ]),
              ),
          ],
          const SizedBox(height: 18),
          SizedBox(
            height: 50,
            child: FilledButton.icon(
              key: const ValueKey('delete-sheet-confirm'),
              style: FilledButton.styleFrom(
                backgroundColor: StitchColors.error,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
              ),
              onPressed: () => Navigator.pop(context, true),
              icon: const Icon(Icons.delete_outline_rounded),
              label: Text(deleteLabel),
            ),
          ),
          const SizedBox(height: 6),
          SizedBox(
            height: 46,
            child: TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Keep it',
                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: StitchColors.textPrimary)),
            ),
          ),
        ],
      ),
    );
  }
}
