import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../data/repositories.dart';
import '../theme/stitch_theme.dart';
import 'dates.dart';
import 'in_app_notice.dart';
import 'models.dart';
import 'money.dart';
import 'reminder_notifications.dart';
import 'subscription_service.dart';

/// How many days ahead products expiring / bills falling due are flagged.
const int kDueAlertDays = 5;

int? _daysUntil(String? iso, DateTime now) {
  final raw = iso?.trim();
  if (raw == null || raw.isEmpty) return null;
  final d = DateTime.tryParse(raw);
  if (d == null) return null;
  final today = DateTime(now.year, now.month, now.day);
  return DateTime(d.year, d.month, d.day).difference(today).inDays;
}

String _expiryText(int days) {
  if (days < 0) return 'expired ${-days} day${days == -1 ? '' : 's'} ago';
  if (days == 0) return 'expires today';
  return 'expires in $days day${days == 1 ? '' : 's'}';
}

String _dueText(int days) {
  if (days < 0) return 'overdue by ${-days} day${days == -1 ? '' : 's'}';
  if (days == 0) return 'due today';
  return 'due in $days day${days == 1 ? '' : 's'}';
}

enum DueAlertKind { expiry, payment }

/// One reminder: a product near expiry or a customer bill with money due.
class DueAlertItem {
  const DueAlertItem({
    required this.kind,
    required this.key,
    required this.title,
    required this.detail,
    required this.days,
  });

  final DueAlertKind kind;

  /// Identifies the item and its date, so a changed date counts as new.
  final String key;
  final String title;

  /// e.g. "expires in 2 days" or "₹500.00 due tomorrow".
  final String detail;

  /// Days until the date (negative: already past).
  final int days;

  bool get isUrgent => days <= 0;

  /// One plain-text line, used in notifications.
  String get line => '${kind == DueAlertKind.expiry ? '' : 'Bill '}$title: $detail';
}

/// Products expired / expiring and bills due within [kDueAlertDays] days,
/// most urgent first. Pass [withinDays] to look further ahead.
List<DueAlertItem> buildDueAlertItems({
  required List<Product> expiring,
  required List<Invoice> dueBills,
  DateTime? now,
  int withinDays = kDueAlertDays,
}) {
  final n = now ?? DateTime.now();
  final products = <DueAlertItem>[];
  for (final p in expiring) {
    final d = _daysUntil(p.expiryDate, n);
    if (d == null || d > withinDays) continue;
    products.add(DueAlertItem(
      kind: DueAlertKind.expiry,
      key: 'p:${p.id ?? p.name}:${p.expiryDate}',
      title: p.name,
      detail: _expiryText(d),
      days: d,
    ));
  }
  products.sort((a, b) => a.days.compareTo(b.days));

  final bills = <DueAlertItem>[];
  for (final inv in dueBills) {
    final d = _daysUntil(inv.dueDate, n);
    if (d == null || d > withinDays || inv.total <= inv.amountPaid) continue;
    final who = (inv.customerName?.trim().isNotEmpty ?? false) ? ' (${inv.customerName!.trim()})' : '';
    bills.add(DueAlertItem(
      kind: DueAlertKind.payment,
      key: 'i:${inv.id ?? inv.number}:${inv.dueDate}:${inv.total - inv.amountPaid}',
      title: '${inv.number}$who',
      detail: '${formatPaise(inv.total - inv.amountPaid)} ${_dueText(d)}',
      days: d,
    ));
  }
  bills.sort((a, b) => a.days.compareTo(b.days));
  return [...products, ...bills];
}

/// Builds the lines of the reminder popup, or an empty list when nothing is
/// expired / expiring or due within [kDueAlertDays] days.
List<String> buildDueAlertLines({
  required List<Product> expiring,
  required List<Invoice> dueBills,
  DateTime? now,
  int maxPerSection = 5,
}) {
  final items = buildDueAlertItems(expiring: expiring, dueBills: dueBills, now: now);
  final products = items.where((i) => i.kind == DueAlertKind.expiry).toList();
  final bills = items.where((i) => i.kind == DueAlertKind.payment).toList();
  final lines = <String>[];
  for (final p in products.take(maxPerSection)) {
    lines.add('• ${p.title}: ${p.detail}');
  }
  if (products.length > maxPerSection) {
    lines.add('• +${products.length - maxPerSection} more products near expiry');
  }
  for (final b in bills.take(maxPerSection)) {
    lines.add('• Bill ${b.title}: ${b.detail}');
  }
  if (bills.length > maxPerSection) {
    lines.add('• +${bills.length - maxPerSection} more bills with payment due');
  }
  return lines;
}

/// A short fingerprint of what the popup would show. When an expiry date or
/// a due amount changes, the fingerprint changes and the popup shows again
/// (even if it was already shown today).
String dueAlertFingerprint(List<DueAlertItem> items) {
  final keys = items.map((i) => i.key).toList()..sort();
  return keys.join('|').hashCode.toRadixString(16);
}

/// Shows the reminder popup when products are expired / expire within 5 days,
/// or customer bill payments are due within 5 days or overdue. It shows once
/// a day, and again whenever the list changes (e.g. an expiry date edited).
/// Also re-arms the phone notifications that arrive while the app is closed.
/// Never throws: a failure only skips the reminder.
/// One short line for the notification banner, e.g.
/// "2 products expire soon · ₹1,200 due on 1 bill · 3 out of stock".
String dueAlertSummary(List<DueAlertItem> items, {int outOfStock = 0}) {
  final expiry = items.where((i) => i.kind == DueAlertKind.expiry).length;
  final bills = items.where((i) => i.kind == DueAlertKind.payment).length;
  final parts = <String>[
    if (expiry > 0) '$expiry product${expiry == 1 ? '' : 's'} near expiry',
    if (bills > 0) '$bills bill${bills == 1 ? '' : 's'} with payment due',
    if (outOfStock > 0) '$outOfStock out of stock',
  ];
  return parts.join(' · ');
}

Future<void> showDueAlertsIfNeeded(BuildContext context, int businessId,
    {int outOfStock = 0, VoidCallback? onOpenStock}) async {
  try {
    // Keep the closed-app reminders in step with the latest data.
    ReminderNotifications.instance.refresh(businessId);

    final prefs = await SharedPreferences.getInstance();
    final key = 'due_alerts.last_shown.$businessId';

    // As in the plans: near-expiry alerts from Gold, payment reminders from Silver.
    final plan = SubscriptionService.instance;
    final repo = Repository.instance;
    final expiring = plan.canAccessNearExpiryAlert
        ? await repo.nearExpiryProducts(businessId, daysThreshold: kDueAlertDays)
        : <Product>[];
    final bills = plan.canAccessPaymentReminder
        ? await repo.invoicesDueSoon(businessId, days: kDueAlertDays)
        : <Invoice>[];
    final items = buildDueAlertItems(expiring: expiring, dueBills: bills);
    if ((items.isEmpty && outOfStock <= 0) || !context.mounted) return;

    final stamp = '${todayIso()}#${dueAlertFingerprint(items)}#o$outOfStock';
    if (prefs.getString(key) == stamp) return;
    await prefs.setString(key, stamp);
    if (!context.mounted) return;
    // A notification banner, not a popup: it never blocks the screen.
    final urgent = items.where((i) => i.isUrgent).length;
    InAppNotice.show(
      context,
      icon: items.isEmpty ? Icons.inventory_2_rounded : Icons.notifications_active_rounded,
      color: urgent > 0 ? StitchColors.error : StitchColors.primary,
      title: urgent > 0 ? '$urgent reminder${urgent == 1 ? '' : 's'} need attention today' : 'Reminders',
      message: dueAlertSummary(items, outOfStock: outOfStock),
      onAction: () {
        if (items.isEmpty) {
          onOpenStock?.call();
          return;
        }
        if (context.mounted) {
          showDialog<void>(context: context, builder: (ctx) => DueAlertsDialog(items: items));
        }
      },
    );
  } catch (e) {
    debugPrint('[DueAlerts] reminder skipped: $e');
  }
}

/// The reminder popup, in the app's own colours.
class DueAlertsDialog extends StatelessWidget {
  const DueAlertsDialog({super.key, required this.items});

  final List<DueAlertItem> items;

  @override
  Widget build(BuildContext context) {
    final expiry = items.where((i) => i.kind == DueAlertKind.expiry).toList();
    final payments = items.where((i) => i.kind == DueAlertKind.payment).toList();
    final urgent = items.where((i) => i.isUrgent).length;
    final maxHeight = MediaQuery.of(context).size.height * 0.62;

    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: 460, maxHeight: maxHeight + 170),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              padding: const EdgeInsets.fromLTRB(20, 20, 20, 18),
              decoration: const BoxDecoration(
                gradient: LinearGradient(
                  colors: [StitchColors.primary, Color(0xFF4F46E5)],
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                ),
              ),
              child: Row(
                children: [
                  Container(
                    width: 46,
                    height: 46,
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.18),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: const Icon(Icons.notifications_active_rounded, color: Colors.white, size: 26),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Reminders',
                          style: TextStyle(color: Colors.white, fontSize: 19, fontWeight: FontWeight.w800),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          urgent > 0
                              ? '$urgent need attention today · ${items.length} in total'
                              : '${items.length} coming up in the next $kDueAlertDays days',
                          style: TextStyle(color: Colors.white.withValues(alpha: 0.85), fontSize: 13),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
                children: [
                  if (expiry.isNotEmpty) ...[
                    _SectionHeader(
                      icon: Icons.inventory_2_rounded,
                      label: 'Stock near expiry',
                      count: expiry.length,
                    ),
                    for (final i in expiry) _ReminderTile(item: i),
                    const SizedBox(height: 10),
                  ],
                  if (payments.isNotEmpty) ...[
                    _SectionHeader(
                      icon: Icons.account_balance_wallet_rounded,
                      label: 'Payments to collect',
                      count: payments.length,
                    ),
                    for (final i in payments) _ReminderTile(item: i),
                  ],
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
              child: FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: StitchColors.primary,
                  minimumSize: const Size.fromHeight(48),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                ),
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('Got it', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({required this.icon, required this.label, required this.count});

  final IconData icon;
  final String label;
  final int count;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8, left: 2),
      child: Row(
        children: [
          Icon(icon, size: 18, color: StitchColors.primary),
          const SizedBox(width: 8),
          Text(
            label,
            style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800, color: StitchColors.textPrimary),
          ),
          const SizedBox(width: 6),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1),
            decoration: BoxDecoration(
              color: StitchColors.primaryContainer,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Text(
              '$count',
              style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800, color: StitchColors.primary),
            ),
          ),
        ],
      ),
    );
  }
}

class _ReminderTile extends StatelessWidget {
  const _ReminderTile({required this.item});

  final DueAlertItem item;

  @override
  Widget build(BuildContext context) {
    final Color tone;
    final Color soft;
    if (item.days < 0) {
      tone = StitchColors.error;
      soft = StitchColors.errorSoft;
    } else if (item.days <= 1) {
      tone = const Color(0xFFD97706);
      soft = StitchColors.warningSoft;
    } else {
      tone = StitchColors.primary;
      soft = StitchColors.surfaceVariant;
    }
    final badge = item.days < 0
        ? (item.kind == DueAlertKind.expiry ? 'Expired' : 'Overdue')
        : item.days == 0
            ? 'Today'
            : item.days == 1
                ? 'Tomorrow'
                : '${item.days} days';

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.fromLTRB(12, 10, 10, 10),
      decoration: BoxDecoration(
        color: StitchColors.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: StitchColors.outline),
      ),
      child: Row(
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(color: soft, borderRadius: BorderRadius.circular(10)),
            child: Icon(
              item.kind == DueAlertKind.expiry ? Icons.event_busy_rounded : Icons.receipt_long_rounded,
              size: 19,
              color: tone,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  item.kind == DueAlertKind.expiry ? item.title : 'Bill ${item.title}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: StitchColors.textPrimary),
                ),
                const SizedBox(height: 2),
                Text(
                  item.detail,
                  style: const TextStyle(fontSize: 12.5, color: StitchColors.textSecondary),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
            decoration: BoxDecoration(color: soft, borderRadius: BorderRadius.circular(20)),
            child: Text(badge, style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800, color: tone)),
          ),
        ],
      ),
    );
  }
}
