import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../features/auth/login_screen.dart';
import '../theme/stitch_theme.dart';
import '../utils/widgets.dart';
import 'sync_engine.dart';
import 'sync_progress_screen.dart';

/// Clean, stateful cloud sync badge with 4 reactive states:
/// 🔵 Syncing (Spinning indicator)
/// 🔴 Error (Alert red with retry)
/// 🟡 Pending (Amber with pending count)
/// 🟢 Synced (Green checkmark)
class SyncBadge extends StatelessWidget {
  const SyncBadge({
    super.key,
    this.onTap,
    this.compact = false,
  });

  final VoidCallback? onTap;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final sync = context.watch<SyncEngine>();
    // Online-only: a change is saved to the cloud within a second. The badge
    // shows "Saving…" only while something is on its way up; quiet background
    // checks for other devices' changes do not flicker it.
    final hasPending = sync.pendingCount > 0;
    final isBusy = sync.syncing && hasPending;
    final hasError = sync.lastError != null && sync.lastError!.isNotEmpty &&
        (sync.isAuthError || sync.queueHealth.stuck > 0 || hasPending);

    final Color color;
    final Widget icon;
    final String label;

    if (isBusy) {
      color = StitchColors.primary;
      icon = SizedBox(
        width: 12,
        height: 12,
        child: CircularProgressIndicator(
          strokeWidth: 2,
          valueColor: AlwaysStoppedAnimation<Color>(color),
        ),
      );
      label = 'Saving…';
    } else if (hasError) {
      color = StitchColors.error;
      icon = Icon(sync.isAuthError ? Icons.lock_clock_outlined : Icons.sync_problem_rounded, size: 14, color: color);
      label = sync.isAuthError ? 'Session expired' : 'Not saved';
    } else if (hasPending) {
      color = StitchColors.warning;
      icon = Icon(Icons.cloud_upload_outlined, size: 14, color: color);
      label = 'Saving…';
    } else {
      color = StitchColors.success;
      icon = Icon(Icons.cloud_done_outlined, size: 14, color: color);
      label = 'Saved';
    }

    return Tooltip(
      message: isBusy
          ? 'Saving to Billket Cloud…'
          : hasError
              ? 'Not saved: ${sync.lastError ?? 'tap to try again'}'
              : hasPending
                  ? 'Saving ${sync.pendingCount} ${sync.pendingCount == 1 ? 'change' : 'changes'} to the cloud'
                  : 'Everything is saved in Billket Cloud. Tap to refresh.',
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap ??
              () async {
                if (sync.syncing) {
                  showAppMessage(context, 'Cloud sync is already in progress');
                  return;
                }
                if (sync.isAuthError) {
                  _showAuthExpiredSheet(context);
                  return;
                }
                await SyncProgressScreen.run(context);
              },
          borderRadius: BorderRadius.circular(999),
          child: Container(
            padding: EdgeInsets.symmetric(
              horizontal: compact ? 6 : 8,
              vertical: compact ? 3 : 4,
            ),
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(999),
              border: Border.all(
                color: color.withValues(alpha: 0.25),
                width: 1,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                icon,
                if (!compact) ...[
                  const SizedBox(width: 4),
                  Text(
                    label,
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w700,
                      color: color,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _showAuthExpiredSheet(BuildContext context) {
    showModalBottomSheet(
      showDragHandle: false,
      useSafeArea: true,
      context: context,
      backgroundColor: Colors.transparent,
      builder: (ctx) => Container(
        padding: const EdgeInsets.all(24),
        decoration: const BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        ),
        child: SingleChildScrollView(child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: StitchColors.warning.withValues(alpha: 0.15),
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(Icons.cloud_sync_outlined, color: StitchColors.warning, size: 28),
                ),
                const SizedBox(width: 14),
                const Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Cloud Session Expired',
                        style: TextStyle(fontWeight: FontWeight.w800, fontSize: 17),
                      ),
                      SizedBox(height: 2),
                      Text(
                        'Re-authenticate to keep your invoices synced',
                        style: TextStyle(fontSize: 12, color: StitchColors.textSecondary),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            const Text(
              'Your cloud session token has expired or is invalid. Your local data on this phone is 100% safe. Sign in again to resume automatic cloud backup and sync.',
              style: TextStyle(fontSize: 13, height: 1.4, color: StitchColors.textPrimary),
            ),
            const SizedBox(height: 20),
            ElevatedButton.icon(
              onPressed: () async {
                Navigator.pop(ctx);
                await Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const LoginScreen(isModal: true)),
                );
                await SyncEngine.instance.syncNow(force: true);
              },
              icon: const Icon(Icons.login_rounded, size: 18),
              label: const Text('Sign In / Reconnect Cloud', style: TextStyle(fontWeight: FontWeight.w700)),
              style: ElevatedButton.styleFrom(
                backgroundColor: StitchColors.primary,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(vertical: 12),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
              ),
            ),
            const SizedBox(height: 8),
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Dismiss (Stay Offline)', style: TextStyle(color: StitchColors.textSecondary)),
            ),
          ],
        )),
      ),
    );
  }
}

/// Sync status as a card (More tab): whether every change is saved in
/// Billket Cloud, with a "Sync now" button. Replaces the small "Saved" badge
/// that used to sit in every tab's top bar.
class SyncStatusCard extends StatelessWidget {
  const SyncStatusCard({super.key, this.embedded = false});

  /// Drawn as a plain row inside another card (no border of its own).
  final bool embedded;

  static String _ago(DateTime? at) {
    if (at == null) return 'Not synced yet on this phone';
    final d = DateTime.now().difference(at);
    if (d.inSeconds < 60) return 'Last synced just now';
    if (d.inMinutes < 60) return 'Last synced ${d.inMinutes} min ago';
    if (d.inHours < 24) return 'Last synced ${d.inHours} h ago';
    return 'Last synced ${d.inDays} ${d.inDays == 1 ? 'day' : 'days'} ago';
  }

  @override
  Widget build(BuildContext context) {
    final sync = context.watch<SyncEngine>();
    final hasPending = sync.pendingCount > 0;
    final isBusy = sync.syncing && hasPending;
    final hasError = sync.lastError != null && sync.lastError!.isNotEmpty &&
        (sync.isAuthError || sync.queueHealth.stuck > 0 || hasPending);

    final Color color;
    final IconData icon;
    final String title;
    final String subtitle;
    if (isBusy || (hasPending && !hasError)) {
      color = StitchColors.primary;
      icon = Icons.cloud_upload_outlined;
      title = 'Saving ${sync.pendingCount} ${sync.pendingCount == 1 ? 'change' : 'changes'}…';
      subtitle = 'Keep the app open for a moment';
    } else if (hasError) {
      color = StitchColors.error;
      icon = sync.isAuthError ? Icons.lock_clock_outlined : Icons.sync_problem_rounded;
      title = sync.isAuthError ? 'Session expired' : 'Some changes are not saved';
      subtitle = sync.isAuthError ? 'Sign in again to keep saving' : 'Tap Sync now to try again';
    } else {
      color = StitchColors.success;
      icon = Icons.cloud_done_outlined;
      title = 'All changes saved';
      subtitle = _ago(sync.lastSyncedAt);
    }

    Future<void> syncNow() async {
      if (sync.syncing) {
        showAppMessage(context, 'Sync is already running');
        return;
      }
      if (sync.isAuthError) {
        const SyncBadge()._showAuthExpiredSheet(context);
        return;
      }
      await SyncProgressScreen.run(context);
    }

    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
      decoration: embedded
          ? null
          : BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: StitchColors.outline),
            ),
      child: Row(children: [
        Container(
          width: embedded ? 38 : 40,
          height: embedded ? 38 : 40,
          decoration: BoxDecoration(color: color.withValues(alpha: 0.1), shape: BoxShape.circle),
          child: isBusy
              ? Padding(
                  padding: EdgeInsets.all(embedded ? 10 : 11),
                  child: CircularProgressIndicator(strokeWidth: 2, valueColor: AlwaysStoppedAnimation<Color>(color)),
                )
              : Icon(icon, size: 21, color: color),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
            const SizedBox(height: 2),
            Text(subtitle, style: const TextStyle(fontSize: 12, color: StitchColors.textSecondary)),
          ]),
        ),
        TextButton.icon(
          onPressed: syncNow,
          icon: const Icon(Icons.sync_rounded, size: 18),
          label: const Text('Sync now'),
        ),
      ]),
    );
  }
}
