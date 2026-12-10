import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../features/subscription/subscription_plans_screen.dart';
import 'sync_engine.dart';
import 'sync_progress_screen.dart';

/// One line about [d] for the devices list.
String describeOtherDevice(OtherDevice d, {bool showName = false}) {
  final who = showName ? '${d.name}: ' : '';
  if (d.state == 'error') {
    final n = d.failedCount;
    return '$who$n ${n == 1 ? 'change was' : 'changes were'} refused by the server'
        '${d.lastError == null ? '' : ': ${d.lastError}'}. Open Billket on it to fix ${n == 1 ? 'it' : 'them'}.';
  }
  if (d.state == 'waiting') {
    final n = d.pendingCount;
    return '${who}Saving $n ${n == 1 ? 'change' : 'changes'} to the cloud.';
  }
  return '${who}Last used ${d.lastSeenAt == null ? 'a while ago' : whenText(d.lastSeenAt!)}.';
}

/// "10:20 AM today", "yesterday 6:05 PM" or "3 Dec, 6:05 PM".
String whenText(DateTime t, {DateTime? now}) {
  final n = now ?? DateTime.now();
  final time = DateFormat('h:mm a').format(t);
  final day = DateTime(t.year, t.month, t.day);
  final today = DateTime(n.year, n.month, n.day);
  final diff = today.difference(day).inDays;
  if (diff == 0) return '$time today';
  if (diff == 1) return 'yesterday $time';
  return '${DateFormat('d MMM').format(t)}, $time';
}


/// Changes the server refused (for example a bill for a product deleted on
/// another device). Shown on the home screen so nothing is lost unnoticed.
class ThisPhoneSyncBanner extends StatelessWidget {
  const ThisPhoneSyncBanner({super.key});

  @override
  Widget build(BuildContext context) {
    final sync = context.watch<SyncEngine>();
    final h = sync.queueHealth;
    final theme = Theme.of(context);
    if (h.stuck > 0 && SyncEngine.isPlanLimitError(h.lastError)) {
      final n = h.stuck;
      return _box(
        theme,
        icon: Icons.workspace_premium_rounded,
        color: const Color(0xFFB54708),
        background: const Color(0xFFFFFAEB),
        border: const Color(0xFFFEC84B),
        title: "$n ${n == 1 ? 'record is' : 'records are'} over your plan's limit",
        text: 'Your plan has reached its limit, so ${n == 1 ? 'this one is' : 'these are'} only on this phone. '
            'Upgrade and ${n == 1 ? 'it is' : 'they are'} saved to the cloud straight away.',
        action: () => Navigator.of(context).push(
          MaterialPageRoute(builder: (_) => const SubscriptionPlansScreen()),
        ),
        actionLabel: 'See plans',
      );
    }
    if (h.stuck > 0) {
      return _box(
        theme,
        icon: Icons.error_outline_rounded,
        color: const Color(0xFFB42318),
        background: const Color(0xFFFEF3F2),
        border: const Color(0xFFFDA29B),
        title: '${h.stuck} ${h.stuck == 1 ? 'change' : 'changes'} could not be saved to the cloud',
        text: '${h.lastError ?? 'The server did not accept ${h.stuck == 1 ? 'it' : 'them'}.'} '
            'Fix the record if needed, then try again.',
        action: sync.syncing ? null : () => SyncProgressScreen.run(context),
        actionLabel: 'Try again',
      );
    }
    return const SizedBox.shrink();
  }

  Widget _box(
    ThemeData theme, {
    required IconData icon,
    required Color color,
    required Color background,
    required Color border,
    required String title,
    required String text,
    required VoidCallback? action,
    required String actionLabel,
  }) {
    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.fromLTRB(14, 12, 8, 12),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: border),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(padding: const EdgeInsets.only(top: 2), child: Icon(icon, color: color, size: 22)),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700, color: color)),
                const SizedBox(height: 4),
                Text(text, style: theme.textTheme.bodySmall?.copyWith(color: color, height: 1.35)),
              ],
            ),
          ),
          TextButton(onPressed: action, child: Text(actionLabel)),
        ],
      ),
    );
  }
}
