import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../core/money.dart';
import '../../data/repositories.dart';
import '../../sync/sync_engine.dart';
import '../../theme/stitch_theme.dart';
import '../../utils/widgets.dart';
import '../subscription/plan_gate.dart';

/// Everything deleted in the last 12 hours (bills, parties, staff, payments,
/// purchases), from any phone of the business, with a Restore button.
class RecycleBinScreen extends StatefulWidget {
  const RecycleBinScreen({super.key, required this.businessId});

  final int businessId;

  @override
  State<RecycleBinScreen> createState() => _RecycleBinScreenState();
}

class _RecycleBinScreenState extends State<RecycleBinScreen> {
  List<RecycleBinEntry>? _items;
  int? _busyId;

  @override
  void initState() {
    super.initState();
    _load();
    SyncEngine.instance.remoteDataVersion.addListener(_load);
  }

  @override
  void dispose() {
    SyncEngine.instance.remoteDataVersion.removeListener(_load);
    super.dispose();
  }

  Future<void> _load() async {
    final items = await Repository.instance.recycleBin(widget.businessId);
    if (mounted) setState(() => _items = items);
  }

  IconData _icon(String entity) => switch (entity) {
        'invoice' => Icons.receipt_long_rounded,
        'customer' => Icons.person_rounded,
        'supplier' => Icons.local_shipping_rounded,
        'staff' => Icons.badge_rounded,
        'payment' => Icons.payments_rounded,
        'purchase' => Icons.shopping_bag_rounded,
        'product' => Icons.inventory_2_rounded,
        _ => Icons.delete_outline_rounded,
      };

  String _left(Duration d) {
    if (d.isNegative) return 'Expired';
    if (d.inHours >= 1) return '${d.inHours}h ${d.inMinutes % 60}m left';
    return '${d.inMinutes.clamp(1, 59)}m left';
  }

  Future<void> _restore(RecycleBinEntry e) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        title: Text('Restore ${e.kindLabel.toLowerCase()}?'),
        content: Text(e.entity == 'invoice'
            ? '${e.title} will be added back as an active bill (with its items, stock and payment). '
                'The cancelled copy stays in your records.'
            : '${e.title} will be put back.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Restore')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _busyId = e.id);
    try {
      final msg = await Repository.instance.restoreFromRecycleBin(widget.businessId, e);
      if (mounted) showAppMessage(context, msg);
      SyncEngine.instance.syncNow();
    } catch (err) {
      if (mounted && !showIfQuotaError(context, err)) {
        showAppMessage(context, err is StateError ? err.message : 'Could not restore: $err', error: true);
      }
    } finally {
      if (mounted) setState(() => _busyId = null);
      await _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    final items = _items;
    final now = DateTime.now();
    return Scaffold(
      backgroundColor: StitchColors.surface,
      appBar: AppBar(title: const Text('Recently deleted', style: TextStyle(fontWeight: FontWeight.w800))),
      body: items == null
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: () async {
                await SyncEngine.instance.syncNow(force: true);
                await _load();
              },
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
                children: [
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: StitchColors.primaryContainer.withValues(alpha: 0.6),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: const Row(children: [
                      Icon(Icons.restore_rounded, color: StitchColors.primary),
                      SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          'Anything deleted on any of your phones can be restored for 12 hours.',
                          style: TextStyle(fontSize: 12.5, color: StitchColors.onPrimaryContainer, fontWeight: FontWeight.w600),
                        ),
                      ),
                    ]),
                  ),
                  const SizedBox(height: 14),
                  if (items.isEmpty)
                    const Padding(
                      padding: EdgeInsets.only(top: 60),
                      child: Column(children: [
                        Icon(Icons.delete_sweep_outlined, size: 56, color: StitchColors.textTertiary),
                        SizedBox(height: 10),
                        Text('Nothing deleted in the last 12 hours',
                            style: TextStyle(color: StitchColors.textSecondary, fontWeight: FontWeight.w600)),
                      ]),
                    ),
                  for (final e in items)
                    Container(
                      key: Key('bin_${e.uid}'),
                      margin: const EdgeInsets.only(bottom: 10),
                      padding: const EdgeInsets.fromLTRB(12, 12, 10, 12),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: StitchColors.outline),
                      ),
                      child: Row(children: [
                        Container(
                          width: 42,
                          height: 42,
                          decoration: BoxDecoration(
                            color: (e.restored ? StitchColors.success : StitchColors.error).withValues(alpha: 0.1),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Icon(_icon(e.entity), color: e.restored ? StitchColors.success : StitchColors.error),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Text(e.title, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14)),
                            if (e.subtitle.isNotEmpty)
                              Text(e.subtitle,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(fontSize: 12, color: StitchColors.textSecondary)),
                            const SizedBox(height: 3),
                            Text(
                              [
                                e.kindLabel,
                                if (e.amount > 0) formatPaise(e.amount),
                                'deleted ${DateFormat('d MMM, h:mm a').format(e.deletedAt)}',
                                if (e.deletedBy.isNotEmpty) 'by ${e.deletedBy}',
                              ].join(' · '),
                              style: const TextStyle(fontSize: 11, color: StitchColors.textTertiary),
                            ),
                            if (e.restored)
                              Text(e.restoredAs ?? 'Restored',
                                  style: const TextStyle(fontSize: 11.5, color: StitchColors.success, fontWeight: FontWeight.w700)),
                          ]),
                        ),
                        if (!e.restored)
                          Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                            FilledButton(
                              key: Key('restore_${e.uid}'),
                              onPressed: _busyId != null ? null : () => _restore(e),
                              style: FilledButton.styleFrom(
                                visualDensity: VisualDensity.compact,
                                padding: const EdgeInsets.symmetric(horizontal: 14),
                              ),
                              child: _busyId == e.id
                                  ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                                  : const Text('Restore', style: TextStyle(fontWeight: FontWeight.w800)),
                            ),
                            const SizedBox(height: 2),
                            Text(_left(e.timeLeft(now)), style: const TextStyle(fontSize: 10.5, color: StitchColors.textTertiary)),
                          ]),
                      ]),
                    ),
                ],
              ),
            ),
    );
  }
}
