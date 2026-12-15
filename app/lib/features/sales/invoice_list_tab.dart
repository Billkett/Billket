import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/dates.dart';
import '../../core/models.dart';
import '../../core/money.dart';
import '../../core/session.dart';
import '../../data/repositories.dart';
import '../../theme/stitch_theme.dart';
import '../../utils/widgets.dart';
import '../../utils/delete_action_sheet.dart';
import '../subscription/plan_gate.dart';
import '../../l10n/app_localizations.dart';
import 'delivery_challan_detail_screen.dart';
import 'invoice_builder_screen.dart';
import 'invoice_detail_screen.dart';
import 'quotation_detail_screen.dart';
import 'sales_order_detail_screen.dart';
import '../purchases/purchase_builder_screen.dart';
import '../purchases/purchase_detail_screen.dart';
import '../purchases/purchase_order_detail_screen.dart';
import '../returns/note_detail_screen.dart';
import '../../core/subscription_service.dart';
import '../../core/staff_permissions.dart';
import '../subscription/upgrade_paywall_sheet.dart';
import '../compliance/ewaybill_sheet.dart';
import '../compliance/einvoice_details_sheet.dart';

/// Unified Transactions Hub displaying Sales, Purchases, Payments In/Out, and Expenses.
class TransactionListTab extends StatefulWidget {
  const TransactionListTab({super.key});

  @override
  State<TransactionListTab> createState() => _TransactionListTabState();
}

/// Backwards compatibility alias
typedef InvoiceListTab = TransactionListTab;

class _TransactionListTabState extends State<TransactionListTab> {
  List<TransactionRecord>? _transactions;
  String _activeFilter = 'All';
  String _query = '';
  final TextEditingController _searchController = TextEditingController();

  DateFilterPreset _selectedPreset = DateFilterPreset.thisMonth;
  DateTime? _customStart;
  DateTime? _customEnd;

  DateFilterRange get _currentRange => calculateDateRange(
        _selectedPreset,
        customStart: _customStart,
        customEnd: _customEnd,
      );

  static const _filterOptions = [
    'All',
    'Sales',
    'Purchases',
    'Credit Notes',
    'Debit Notes',
    'Sell Orders',
    'Purchase Orders',
    'Payment In',
    'Payment Out',
    'Expenses',
  ];

  Future<void> _load() async {
    final businessId = context.read<Session>().businessId;
    if (businessId == null) return;
    final range = _currentRange;
    final all = await Repository.instance.recentTransactions(
      businessId,
      limit: null,
      fromDate: range.startIso,
      toDate: range.endIso,
      includeOrders: true,
    );
    if (!mounted) return;
    setState(() => _transactions = all);
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  List<TransactionRecord> _getFiltered() {
    final all = _transactions ?? const <TransactionRecord>[];
    return all.where((t) {
      // Type Filter
      final matchType = switch (_activeFilter) {
        'Sales' => t.type == TransactionType.sale,
        'Purchases' => t.type == TransactionType.purchase,
        'Credit Notes' => t.type == TransactionType.saleReturn,
        'Debit Notes' => t.type == TransactionType.purchaseReturn,
        'Sell Orders' => t.type == TransactionType.salesOrder,
        'Purchase Orders' => t.type == TransactionType.purchaseOrder,
        'Payment In' => t.type == TransactionType.paymentIn,
        'Payment Out' => t.type == TransactionType.paymentOut,
        'Expenses' => t.type == TransactionType.expense,
        _ => true,
      };

      // Search Query
      final q = _query.trim().toLowerCase();
      final matchQuery = q.isEmpty ||
          t.number.toLowerCase().contains(q) ||
          (t.partyName ?? '').toLowerCase().contains(q) ||
          (t.notes ?? '').toLowerCase().contains(q);

      return matchType && matchQuery;
    }).toList();
  }

  /// Payments are cancelled, never deleted: the record stays with its reason
  /// and its effect on cash / bank, the party and the bill is reversed.
  Future<void> _cancelPayment(TransactionRecord tx) async {
    final reasonCtrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: Text('Cancel payment of ${formatPaise(tx.amount)}?'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          const Text(
            'The payment stays on record, marked Cancelled. It is removed from cash/bank, '
            'the party\'s balance and the bill it paid.',
            style: TextStyle(fontSize: 12.5, height: 1.35, color: StitchColors.textSecondary),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: reasonCtrl,
            decoration: const InputDecoration(labelText: 'Reason (optional)', hintText: 'e.g. Entered twice, cheque bounced'),
          ),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Keep')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: StitchColors.error),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Cancel payment'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    try {
      final bizId = context.read<Session>().businessId!;
      await Repository.instance.cancelPayment(bizId, tx.id, reason: reasonCtrl.text.trim());
      if (!mounted) return;
      showAppMessage(context, 'Payment cancelled ✓ (kept on record)');
      _load();
    } catch (e) {
      if (mounted) showAppMessage(context, 'Cancel failed: $e', error: true);
    }
  }

  /// Press and hold a row. Tax documents (sale and purchase bills, payments)
  /// are cancelled, never erased, so the number stays for GST; quotations,
  /// orders and challans are deleted.
  Future<void> _deleteFromList(TransactionRecord tx) async {
    if (tx.status == 'Cancelled') {
      showAppMessage(context, '${tx.number} is already cancelled');
      return;
    }
    final label = switch (tx.type) {
      TransactionType.sale => 'bill',
      TransactionType.purchase => 'purchase bill',
      TransactionType.paymentIn || TransactionType.paymentOut => 'payment',
      TransactionType.quotation => 'quotation',
      TransactionType.salesOrder => 'sales order',
      TransactionType.purchaseOrder => 'purchase order',
      TransactionType.deliveryChallan => 'delivery challan',
      _ => null,
    };
    final isPayment = tx.type == TransactionType.paymentIn || tx.type == TransactionType.paymentOut;
    // A payment row's refId is the bill it paid; the payment itself is tx.id.
    final int? id = isPayment ? tx.id : tx.refId;
    if (label == null || id == null) {
      showAppMessage(context, 'This entry can\'t be deleted here. Tap it to see its options.');
      return;
    }
    final needed = switch (tx.type) {
      TransactionType.purchase || TransactionType.purchaseOrder || TransactionType.paymentOut =>
        StaffPermission.purchasesDelete,
      _ => StaffPermission.salesDelete,
    };
    if (!context.read<Session>().has(needed)) {
      await showNoPermission(context, needed);
      return;
    }
    final isTaxDoc = tx.type == TransactionType.sale ||
        tx.type == TransactionType.purchase ||
        tx.type == TransactionType.paymentIn ||
        tx.type == TransactionType.paymentOut;
    final who = (tx.partyName ?? '').trim();
    final ok = await showDeleteActionSheet(
      context,
      title: 'Delete $label ${tx.number}?',
      subtitle: [if (who.isNotEmpty) who, formatPaise(tx.amount), tx.date].join('  ·  '),
      icon: switch (tx.type) {
        TransactionType.paymentIn || TransactionType.paymentOut => Icons.payments_outlined,
        TransactionType.purchase || TransactionType.purchaseOrder => Icons.shopping_bag_outlined,
        _ => Icons.receipt_long_outlined,
      },
      deleteLabel: isTaxDoc && tx.type != TransactionType.paymentIn && tx.type != TransactionType.paymentOut
          ? 'Continue to delete'
          : 'Delete $label',
      notes: isTaxDoc
          ? [
              'GST rule: the number is kept and marked Cancelled, never reused.',
              if (tx.type == TransactionType.sale) 'Stock goes back; money already paid is kept as advance or refunded (you choose next).',
              if (tx.type == TransactionType.purchase) 'Stock added by this bill is taken back off.',
              if (tx.type == TransactionType.paymentIn || tx.type == TransactionType.paymentOut)
                'Removed from cash/bank, the party\'s balance and the bill it paid.',
              'Restore within 12 hours from Cloud Backup › Recently deleted.',
            ]
          : const ['Removed from your list on all your phones.', 'Bills already made from it are not changed.'],
    );
    if (!ok || !mounted) return;
    final bizId = context.read<Session>().businessId!;
    try {
      switch (tx.type) {
        case TransactionType.sale:
          await Navigator.of(context).push(MaterialPageRoute(
              builder: (_) => InvoiceDetailScreen(invoiceId: id, autoCancel: true)));
          break;
        case TransactionType.purchase:
          await Navigator.of(context).push(MaterialPageRoute(
              builder: (_) => PurchaseDetailScreen(purchaseId: id, autoCancel: true)));
          break;
        case TransactionType.paymentIn:
        case TransactionType.paymentOut:
          await Repository.instance.cancelPayment(bizId, id, reason: 'Deleted from list');
          if (mounted) showAppMessage(context, 'Payment ${tx.number} cancelled (kept on record)');
          break;
        case TransactionType.quotation:
          await Repository.instance.deleteQuotation(bizId, id);
          if (mounted) showAppMessage(context, 'Quotation ${tx.number} deleted');
          break;
        case TransactionType.salesOrder:
          await Repository.instance.deleteSalesOrder(bizId, id);
          if (mounted) showAppMessage(context, 'Sales order ${tx.number} deleted');
          break;
        case TransactionType.purchaseOrder:
          await Repository.instance.deletePurchaseOrder(bizId, id);
          if (mounted) showAppMessage(context, 'Purchase order ${tx.number} deleted');
          break;
        case TransactionType.deliveryChallan:
          await Repository.instance.deleteDeliveryChallan(bizId, id);
          if (mounted) showAppMessage(context, 'Delivery challan ${tx.number} deleted');
          break;
        default:
          break;
      }
    } catch (e) {
      if (mounted) showAppMessage(context, 'Could not delete: $e', error: true);
    }
    if (mounted) _load();
  }

  void _showDetails(TransactionRecord tx) {
    if (tx.type == TransactionType.sale && tx.refId != null) {
      Navigator.of(context)
          .push(MaterialPageRoute(
              builder: (_) => InvoiceDetailScreen(invoiceId: tx.refId!)))
          .then((_) => _load());
      return;
    }
    if (tx.type == TransactionType.purchase && tx.refId != null) {
      Navigator.of(context)
          .push(MaterialPageRoute(
              builder: (_) => PurchaseDetailScreen(purchaseId: tx.refId!)))
          .then((_) => _load());
      return;
    }
    if (tx.type == TransactionType.deliveryChallan && tx.refId != null) {
      Navigator.of(context)
          .push(MaterialPageRoute(
              builder: (_) => DeliveryChallanDetailScreen(challanId: tx.refId!)))
          .then((_) => _load());
      return;
    }
    if (tx.type == TransactionType.quotation && tx.refId != null) {
      Navigator.of(context)
          .push(MaterialPageRoute(
              builder: (_) => QuotationDetailScreen(quotationId: tx.refId!)))
          .then((_) => _load());
      return;
    }
    if (tx.type == TransactionType.salesOrder && tx.refId != null) {
      Navigator.of(context)
          .push(MaterialPageRoute(
              builder: (_) => SalesOrderDetailScreen(orderId: tx.refId!)))
          .then((_) => _load());
      return;
    }
    if (tx.type == TransactionType.purchaseOrder && tx.refId != null) {
      Navigator.of(context)
          .push(MaterialPageRoute(
              builder: (_) => PurchaseOrderDetailScreen(orderId: tx.refId!)))
          .then((_) => _load());
      return;
    }
    if ((tx.type == TransactionType.saleReturn || tx.type == TransactionType.purchaseReturn) && tx.refId != null) {
      Navigator.of(context)
          .push(MaterialPageRoute(
              builder: (_) => NoteDetailScreen(noteId: tx.refId!)))
          .then((_) => _load());
      return;
    }

    showModalBottomSheet<void>(
      showDragHandle: false,
      useSafeArea: true,
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => Container(
        decoration: const BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        ),
        padding: EdgeInsets.fromLTRB(24, 16, 24, 24 + MediaQuery.of(ctx).padding.bottom),
        child: SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 36,
                  height: 4,
                  margin: const EdgeInsets.only(bottom: 20),
                  decoration: BoxDecoration(
                    color: Colors.grey.shade300,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(
                      color: tx.isInflow
                          ? StitchColors.success.withValues(alpha: 0.12)
                          : StitchColors.error.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      tx.typeLabel.toUpperCase(),
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                        color: tx.isInflow ? StitchColors.success : StitchColors.error,
                      ),
                    ),
                  ),
                  Text(
                    displayDate(tx.date),
                    style: const TextStyle(color: StitchColors.textSecondary, fontSize: 13, fontWeight: FontWeight.w600),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Text(
                tx.number,
                style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w900, color: StitchColors.textPrimary),
              ),
              const SizedBox(height: 16),
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: Colors.grey.shade50,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: Colors.grey.shade200),
                ),
                child: Column(
                  children: [
                    _detailItem('Party / Vendor', tx.partyName ?? 'Direct Vendor'),
                    const Divider(height: 20),
                    _detailItem(tx.type == TransactionType.sale ? 'Bill Total' : 'Amount', formatPaise(tx.amount),
                        valueColor: tx.isInflow ? StitchColors.success : StitchColors.error,
                        isBold: true),
                    if (tx.paidAmount != null && tx.paidAmount! > 0 && tx.paidAmount! < tx.amount) ...[
                      const Divider(height: 20),
                      _detailItem('Received Amount', formatPaise(tx.paidAmount!),
                          valueColor: StitchColors.success, isBold: true),
                      const Divider(height: 20),
                      _detailItem('Balance Due', formatPaise(tx.outstandingAmount ?? (tx.amount - tx.paidAmount!)),
                          valueColor: const Color(0xFFD97706), isBold: true),
                    ],
                    const Divider(height: 20),
                    _detailItem('Payment Mode', tx.paymentMode ?? 'Cash'),
                    const Divider(height: 20),
                    _detailItem('Status', tx.status),
                    if (tx.notes != null && tx.notes!.isNotEmpty) ...[
                      const Divider(height: 20),
                      _detailItem('Notes', tx.notes!),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 20),
              if ((tx.type == TransactionType.paymentIn || tx.type == TransactionType.paymentOut) &&
                  tx.status != 'Cancelled' &&
                  context.read<Session>().has(tx.type == TransactionType.paymentOut
                      ? StaffPermission.purchasesDelete
                      : StaffPermission.salesDelete)) ...[
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(foregroundColor: StitchColors.error),
                    icon: const Icon(Icons.block_rounded, size: 18),
                    label: const Text('Cancel payment'),
                    onPressed: () {
                      Navigator.pop(ctx);
                      _cancelPayment(tx);
                    },
                  ),
                ),
                const SizedBox(height: 12),
              ],
              if (tx.type == TransactionType.sale && tx.refId != null) ...[
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          foregroundColor: const Color(0xFF2563EB),
                          side: const BorderSide(color: Color(0xFF93C5FD)),
                          padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 8),
                        ),
                        onPressed: () async {
                          Navigator.pop(ctx);
                          if (!SubscriptionService.instance.canAccessEWayBill) {
                            if (!mounted) return;
                            UpgradePaywallSheet.show(
                              context,
                              featureName: 'E-Way Bill Automation',
                              description: 'Generate statutory Government E-Way bills with real-time tracking and printable Form EWB-01 slips via Sandbox.co.in.',
                              requiredTier: SubscriptionTier.businessPro,
                              bulletPoints: const [
                                'Direct Sandbox.co.in E-Way Bill Gateway',
                                'Automatic Part A & Part B vehicle updates',
                                'Printable NIC Form EWB-01 slip export',
                                '24-Hour statutory cancellation management',
                              ],
                            );
                            return;
                          }
                          if (!mounted) return;
                          final bizId = context.read<Session>().businessId!;
                          final biz = await Repository.instance.getBusiness(bizId);
                          final inv = await Repository.instance.invoice(bizId, tx.refId!);
                          if (biz != null && inv != null && mounted) {
                            final cust = inv.customerId != null ? await Repository.instance.customer(bizId, inv.customerId!) : null;
                            if (!mounted) return;
                            EWayBillSheet.show(
                              context,
                              business: biz,
                              invoice: inv,
                              customer: cust,
                              onUpdated: _load,
                            );
                          }
                        },
                        icon: const Icon(Icons.local_shipping_outlined, size: 16),
                        label: const Text('E-Way Bill (PRO)', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700)),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          foregroundColor: const Color(0xFF059669),
                          side: const BorderSide(color: Color(0xFF6EE7B7)),
                          padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 8),
                        ),
                        onPressed: () async {
                          Navigator.pop(ctx);
                          if (!SubscriptionService.instance.canAccessEInvoice) {
                            if (!mounted) return;
                            UpgradePaywallSheet.show(
                              context,
                              featureName: 'Government E-Invoice (IRN)',
                              description: 'Generate official B2B E-Invoices with NIC IRN, digital signatures, and verifiable QR codes via Sandbox.co.in.',
                              requiredTier: SubscriptionTier.businessPro,
                              bulletPoints: const [
                                'Direct Sandbox.co.in GSP Integration',
                                'Official 64-char Hash IRN & Ack Receipt',
                                'Statutory Signed B2B QR Code on PDF',
                                '24-Hour Government Portal Cancellation',
                              ],
                            );
                            return;
                          }
                          if (!mounted) return;
                          final bizId = context.read<Session>().businessId!;
                          final biz = await Repository.instance.getBusiness(bizId);
                          final inv = await Repository.instance.invoice(bizId, tx.refId!);
                          if (biz != null && inv != null && mounted) {
                            final cust = inv.customerId != null ? await Repository.instance.customer(bizId, inv.customerId!) : null;
                            if (!mounted) return;
                            EInvoiceDetailsSheet.show(
                              context,
                              business: biz,
                              invoice: inv,
                              customer: cust,
                              onUpdated: _load,
                            );
                          }
                        },
                        icon: const Icon(Icons.receipt_long_outlined, size: 16),
                        label: const Text('E-Invoice (PRO)', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700)),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: () {
                          Navigator.pop(ctx);
                          Navigator.push(
                            context,
                            MaterialPageRoute(
                              builder: (_) => InvoiceBuilderScreen(existingInvoiceId: tx.refId!),
                            ),
                          ).then((_) => _load());
                        },
                        icon: const Icon(Icons.edit_note_rounded, size: 18),
                        label: const Text('Edit Invoice'),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: FilledButton(
                        onPressed: () => Navigator.pop(ctx),
                        child: const Text('Close'),
                      ),
                    ),
                  ],
                ),
              ] else ...[
                SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    onPressed: () => Navigator.pop(ctx),
                    child: const Text('Close'),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _detailItem(String label, String value, {Color? valueColor, bool isBold = false}) => Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label, style: const TextStyle(color: StitchColors.textSecondary, fontSize: 13)),
          Text(
            value,
            style: TextStyle(
              fontSize: 14,
              fontWeight: isBold ? FontWeight.w800 : FontWeight.w600,
              color: valueColor ?? StitchColors.textPrimary,
            ),
          ),
        ],
      );

  void _showDateFilterSheet() {
    showModalBottomSheet<void>(
      showDragHandle: false,
      useSafeArea: true,
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheetCtx) => DraggableScrollableSheet(
        initialChildSize: 0.75,
        minChildSize: 0.45,
        maxChildSize: 0.92,
        expand: false,
        builder: (ctx, scrollController) => Container(
          decoration: const BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
          ),
          child: Column(
            children: [
              Center(
                child: Container(
                  width: 36,
                  height: 4,
                  margin: const EdgeInsets.only(top: 12, bottom: 8),
                  decoration: BoxDecoration(
                    color: Colors.grey.shade300,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 6, 12, 12),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Select Date Range',
                          style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w800,
                            color: StitchColors.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          'Filter transactions by timeframe',
                          style: TextStyle(
                            fontSize: 12,
                            color: Colors.grey.shade600,
                          ),
                        ),
                      ],
                    ),
                    IconButton(
                      icon: const Icon(Icons.close_rounded),
                      onPressed: () => Navigator.pop(sheetCtx),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
              Expanded(
                child: ListView.builder(
                  controller: scrollController,
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                  itemCount: DateFilterPreset.values.length,
                  itemBuilder: (context, index) {
                    final preset = DateFilterPreset.values[index];
                    final isSelected = _selectedPreset == preset;
                    final presetRange = calculateDateRange(
                      preset,
                      customStart: _customStart,
                      customEnd: _customEnd,
                    );

                    final IconData icon = switch (preset) {
                      DateFilterPreset.today => Icons.today_rounded,
                      DateFilterPreset.yesterday => Icons.history_rounded,
                      DateFilterPreset.thisWeek ||
                      DateFilterPreset.lastWeek ||
                      DateFilterPreset.last7Days =>
                        Icons.date_range_rounded,
                      DateFilterPreset.thisMonth ||
                      DateFilterPreset.lastMonth =>
                        Icons.calendar_month_rounded,
                      DateFilterPreset.thisQuarter ||
                      DateFilterPreset.lastQuarter =>
                        Icons.pie_chart_outline_rounded,
                      DateFilterPreset.currentFinancialYear ||
                      DateFilterPreset.previousFinancialYear =>
                        Icons.account_balance_rounded,
                      DateFilterPreset.custom => Icons.edit_calendar_rounded,
                    };

                    return Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: InkWell(
                        onTap: () async {
                          if (preset == DateFilterPreset.custom) {
                            final now = DateTime.now();
                            final initialRange = DateTimeRange(
                              start: _customStart ?? _currentRange.start ?? now,
                              end: _customEnd ?? _currentRange.end ?? now,
                            );
                            Navigator.pop(sheetCtx);
                            final picked = await showDateRangePicker(
                              context: context,
                              firstDate: DateTime(2020),
                              lastDate: DateTime(now.year + 2, 12, 31),
                              initialDateRange: initialRange,
                              builder: (context, child) => Theme(
                                data: Theme.of(context).copyWith(
                                  colorScheme: Theme.of(context).colorScheme.copyWith(
                                        primary: StitchColors.primary,
                                        onPrimary: Colors.white,
                                      ),
                                ),
                                child: child!,
                              ),
                            );
                            if (picked != null && mounted) {
                              setState(() {
                                _customStart = picked.start;
                                _customEnd = picked.end;
                                _selectedPreset = DateFilterPreset.custom;
                              });
                              _load();
                            }
                          } else {
                            Navigator.pop(sheetCtx);
                            setState(() => _selectedPreset = preset);
                            _load();
                          }
                        },
                        borderRadius: BorderRadius.circular(14),
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 150),
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                          decoration: BoxDecoration(
                            color: isSelected
                                ? StitchColors.primary.withValues(alpha: 0.08)
                                : Colors.grey.shade50,
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(
                              color: isSelected
                                  ? StitchColors.primary
                                  : Colors.grey.shade200,
                              width: isSelected ? 1.5 : 1,
                            ),
                          ),
                          child: Row(
                            children: [
                              Container(
                                padding: const EdgeInsets.all(8),
                                decoration: BoxDecoration(
                                  color: isSelected
                                      ? StitchColors.primary.withValues(alpha: 0.15)
                                      : Colors.white,
                                  borderRadius: BorderRadius.circular(10),
                                  border: Border.all(
                                    color: isSelected
                                        ? StitchColors.primary.withValues(alpha: 0.3)
                                        : Colors.grey.shade200,
                                  ),
                                ),
                                child: Icon(
                                  icon,
                                  size: 20,
                                  color: isSelected
                                      ? StitchColors.primary
                                      : StitchColors.textSecondary,
                                ),
                              ),
                              const SizedBox(width: 14),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      preset.label,
                                      style: TextStyle(
                                        fontSize: 14,
                                        fontWeight: isSelected
                                            ? FontWeight.w800
                                            : FontWeight.w600,
                                        color: isSelected
                                            ? StitchColors.primary
                                            : StitchColors.textPrimary,
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      preset == DateFilterPreset.custom && _customStart == null
                                          ? 'Pick custom date range'
                                          : presetRange.formatted,
                                      style: TextStyle(
                                        fontSize: 11,
                                        fontWeight: FontWeight.w500,
                                        color: isSelected
                                            ? StitchColors.primary.withValues(alpha: 0.8)
                                            : StitchColors.textSecondary,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              if (isSelected)
                                const Icon(
                                  Icons.check_circle_rounded,
                                  color: StitchColors.primary,
                                  size: 22,
                                )
                              else
                                Icon(
                                  Icons.radio_button_unchecked_rounded,
                                  color: Colors.grey.shade400,
                                  size: 20,
                                ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final filtered = _getFiltered();

    var inflow = 0;
    var outflow = 0;
    for (final t in filtered) {
      if (_activeFilter == 'All') {
        if (t.type == TransactionType.sale) {
          inflow += t.amount;
        } else if (t.type == TransactionType.paymentIn && t.refId == null) {
          inflow += t.amount;
        } else if (t.type == TransactionType.purchase || t.type == TransactionType.expense) {
          outflow += t.amount;
        } else if (t.type == TransactionType.paymentOut && t.refId == null) {
          outflow += t.amount;
        }
      } else {
        if (t.isInflow) {
          inflow += t.amount;
        } else {
          outflow += t.amount;
        }
      }
    }

    return RefreshIndicator(
      onRefresh: _load,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Search & Filter Bar
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: TextField(
              controller: _searchController,
              onChanged: (v) => setState(() => _query = v),
              decoration: InputDecoration(
                hintText: 'Search transactions, parties, notes...',
                prefixIcon: const Icon(Icons.search_rounded, size: 20),
                suffixIcon: _query.isNotEmpty
                    ? IconButton(
                        icon: const Icon(Icons.clear_rounded, size: 18),
                        onPressed: () {
                          _searchController.clear();
                          setState(() => _query = '');
                        },
                      )
                    : null,
                filled: true,
                fillColor: Colors.grey.shade50,
                contentPadding: const EdgeInsets.symmetric(vertical: 0, horizontal: 16),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(color: Colors.grey.shade300),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(color: Colors.grey.shade300),
                ),
              ),
            ),
          ),

          // Date Filter Button
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
            child: InkWell(
              onTap: _showDateFilterSheet,
              borderRadius: BorderRadius.circular(12),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: StitchColors.primary.withValues(alpha: 0.25)),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.03),
                      blurRadius: 4,
                      offset: const Offset(0, 2),
                    ),
                  ],
                ),
                child: Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(7),
                      decoration: BoxDecoration(
                        color: StitchColors.primary.withValues(alpha: 0.1),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: const Icon(
                        Icons.calendar_month_rounded,
                        size: 18,
                        color: StitchColors.primary,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            _selectedPreset == DateFilterPreset.custom
                                ? 'Custom Range'
                                : _selectedPreset.label,
                            style: const TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                              color: StitchColors.textPrimary,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            _currentRange.formatted,
                            style: const TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w500,
                              color: StitchColors.textSecondary,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ),
                    ),
                    const Icon(
                      Icons.keyboard_arrow_down_rounded,
                      size: 20,
                      color: StitchColors.textSecondary,
                    ),
                  ],
                ),
              ),
            ),
          ),

          // Filter Chips Horizontal Scroll
          SizedBox(
            height: 38,
            child: ListView.separated(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              scrollDirection: Axis.horizontal,
              itemCount: _filterOptions.length,
              separatorBuilder: (_, __) => const SizedBox(width: 8),
              itemBuilder: (context, i) {
                final f = _filterOptions[i];
                final isSel = _activeFilter == f;
                return ChoiceChip(
                  label: Text(f, style: TextStyle(
                    fontSize: 12,
                    fontWeight: isSel ? FontWeight.w700 : FontWeight.w500,
                    color: isSel ? Colors.white : StitchColors.textPrimary,
                  )),
                  selected: isSel,
                  selectedColor: StitchColors.primary,
                  backgroundColor: Colors.grey.shade100,
                  side: BorderSide.none,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
                  showCheckmark: false,
                  onSelected: (selected) {
                    if (selected) setState(() => _activeFilter = f);
                  },
                );
              },
            ),
          ),

          // Financial Summary Strip
          Container(
            margin: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            decoration: BoxDecoration(
              color: StitchColors.primary.withValues(alpha: 0.05),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: StitchColors.primary.withValues(alpha: 0.15)),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('Total Inflow', style: TextStyle(fontSize: 11, color: StitchColors.textSecondary, fontWeight: FontWeight.w500)),
                    const SizedBox(height: 2),
                    Text('+${formatPaise(inflow)}', style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w800, color: StitchColors.success)),
                  ],
                ),
                Container(height: 24, width: 1, color: Colors.grey.shade300),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('Total Outflow', style: TextStyle(fontSize: 11, color: StitchColors.textSecondary, fontWeight: FontWeight.w500)),
                    const SizedBox(height: 2),
                    Text('-${formatPaise(outflow)}', style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w800, color: StitchColors.error)),
                  ],
                ),
                Container(height: 24, width: 1, color: Colors.grey.shade300),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    const Text('Transactions', style: TextStyle(fontSize: 11, color: StitchColors.textSecondary, fontWeight: FontWeight.w500)),
                    const SizedBox(height: 2),
                    Text('${filtered.length}', style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w800, color: StitchColors.primary)),
                  ],
                ),
              ],
            ),
          ),

          // List or Empty State
          Expanded(
            child: _transactions == null
                ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
                : filtered.isEmpty
                    ? ListView(
                        children: [
                          const SizedBox(height: 40),
                          AppEmptyState(
                            icon: Icons.receipt_long_rounded,
                            title: 'No transactions found',
                            subtitle: _query.isNotEmpty
                                ? 'No transactions matching "$_query"'
                                : 'No ${_activeFilter == 'All' ? '' : _activeFilter.toLowerCase()} transactions for ${_selectedPreset.label.toLowerCase()}',
                          ),
                          const SizedBox(height: 20),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              FilledButton.icon(
                                icon: const Icon(Icons.add_shopping_cart_rounded, size: 18),
                                label: const Text('Create Sale'),
                                onPressed: () {
                                  Navigator.push(
                                    context,
                                    MaterialPageRoute(builder: (_) => const InvoiceBuilderScreen()),
                                  ).then((_) => _load());
                                },
                              ),
                              const SizedBox(width: 12),
                              OutlinedButton.icon(
                                icon: const Icon(Icons.shopping_bag_outlined, size: 18),
                                label: const Text('Add Purchase'),
                                onPressed: () {
                                  Navigator.push(
                                    context,
                                    MaterialPageRoute(builder: (_) => const PurchaseBuilderScreen()),
                                  ).then((_) => _load());
                                },
                              ),
                            ],
                          ),
                        ],
                      )
                    : ListView.builder(
                        padding: const EdgeInsets.fromLTRB(16, 4, 16, 90),
                        itemCount: filtered.length,
                        itemBuilder: (context, i) {
                          final item = filtered[i];
                          final (icon, bg, fg) = switch (item.type) {
                            TransactionType.sale => (Icons.shopping_cart_outlined, const Color(0xFFE8F5E9), const Color(0xFF2E7D32)),
                            TransactionType.purchase => (Icons.shopping_bag_outlined, const Color(0xFFE3F2FD), const Color(0xFF1565C0)),
                            TransactionType.saleReturn => (Icons.assignment_return_outlined, const Color(0xFFE0F2F1), const Color(0xFF00897B)),
                            TransactionType.purchaseReturn => (Icons.assignment_returned_outlined, const Color(0xFFEDE7F6), const Color(0xFF5E35B1)),
                            TransactionType.salesOrder => (Icons.assignment_outlined, const Color(0xFFEDE7F6), const Color(0xFF5E35B1)),
                            TransactionType.purchaseOrder => (Icons.inventory_2_outlined, const Color(0xFFE0F7FA), const Color(0xFF00838F)),
                            TransactionType.paymentIn => (Icons.call_received_rounded, const Color(0xFFE0F2F1), const Color(0xFF00695C)),
                            TransactionType.paymentOut => (Icons.call_made_rounded, const Color(0xFFFFF3E0), const Color(0xFFE65100)),
                            TransactionType.expense => (Icons.receipt_long_outlined, const Color(0xFFF3E5F5), const Color(0xFF7B1FA2)),
                            _ => (Icons.description_outlined, const Color(0xFFECEFF1), const Color(0xFF455A64)),
                          };

                          final isPositive = item.isInflow;
                          final prefix = isPositive ? '+' : '-';
                          final amountColor = isPositive ? StitchColors.success : StitchColors.error;

                          return Padding(
                            padding: const EdgeInsets.only(bottom: 8),
                            child: InkWell(
                              onTap: () => _showDetails(item),
                              onLongPress: () => _deleteFromList(item),
                              borderRadius: BorderRadius.circular(14),
                              child: Container(
                                padding: const EdgeInsets.all(12),
                                decoration: BoxDecoration(
                                  color: Colors.white,
                                  borderRadius: BorderRadius.circular(14),
                                  border: Border.all(color: StitchColors.outline.withValues(alpha: 0.5)),
                                  boxShadow: [
                                    BoxShadow(
                                      color: Colors.black.withValues(alpha: 0.02),
                                      blurRadius: 4,
                                      offset: const Offset(0, 2),
                                    ),
                                  ],
                                ),
                                child: Row(
                                  children: [
                                    Container(
                                      width: 42,
                                      height: 42,
                                      decoration: BoxDecoration(color: bg, shape: BoxShape.circle),
                                      alignment: Alignment.center,
                                      child: Icon(icon, color: fg, size: 20),
                                    ),
                                    const SizedBox(width: 12),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Row(
                                            children: [
                                              Flexible(
                                                child: Text(
                                                  item.number,
                                                  style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14, color: StitchColors.textPrimary),
                                                  overflow: TextOverflow.ellipsis,
                                                ),
                                              ),
                                              const SizedBox(width: 6),
                                              Container(
                                                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
                                                decoration: BoxDecoration(
                                                  color: bg,
                                                  borderRadius: BorderRadius.circular(4),
                                                ),
                                                child: Text(
                                                  item.typeLabel,
                                                  style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: fg),
                                                ),
                                              ),
                                            ],
                                          ),
                                          const SizedBox(height: 3),
                                          Text(
                                            '${item.partyName ?? 'Direct'} • ${displayDate(item.date)} • ${item.paymentMode ?? 'Cash'}',
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(fontSize: 12, color: StitchColors.textSecondary),
                                          ),
                                        ],
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    Column(
                                      crossAxisAlignment: CrossAxisAlignment.end,
                                      children: [
                                        Text(
                                          item.status.toLowerCase() == 'cancelled'
                                              ? (item.amount == 0 ? '—' : formatPaise(item.amount))
                                              : '$prefix${formatPaise(item.amount)}',
                                          style: TextStyle(
                                            fontWeight: FontWeight.w800,
                                            fontSize: 14,
                                            color: item.status.toLowerCase() == 'cancelled' ? StitchColors.textSecondary : amountColor,
                                            decoration: item.status.toLowerCase() == 'cancelled' && item.amount != 0
                                                ? TextDecoration.lineThrough
                                                : null,
                                          ),
                                        ),
                                        if (item.status.toLowerCase() == 'cancelled')
                                          const SizedBox.shrink()
                                        else if (item.type == TransactionType.sale &&
                                            item.paidAmount != null &&
                                            item.paidAmount! > 0 &&
                                            item.paidAmount! < item.amount) ...[
                                          const SizedBox(height: 2),
                                          Text(
                                            'Recv: ${formatPaise(item.paidAmount!)}',
                                            style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 11, color: StitchColors.success),
                                          ),
                                          Text(
                                            'Due: ${formatPaise(item.outstandingAmount ?? (item.amount - item.paidAmount!))}',
                                            style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 11, color: Color(0xFFD97706)),
                                          ),
                                        ] else if (item.type == TransactionType.sale &&
                                            (item.status == 'Unpaid' || (item.paidAmount != null && item.paidAmount == 0))) ...[
                                          const SizedBox(height: 2),
                                          Text(
                                            'Due: ${formatPaise(item.amount)}',
                                            style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 11, color: StitchColors.error),
                                          ),
                                        ],
                                        const SizedBox(height: 2),
                                        Container(
                                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                          decoration: BoxDecoration(
                                            color: item.status == 'Partially paid'
                                                ? const Color(0xFFFEF3C7)
                                                : (item.status == 'Paid' || item.status == 'Completed')
                                                    ? const Color(0xFFE8F5E9)
                                                    : item.status == 'Unpaid'
                                                        ? const Color(0xFFFEE2E2)
                                                        : Colors.grey.shade100,
                                            borderRadius: BorderRadius.circular(4),
                                            border: item.status == 'Partially paid'
                                                ? Border.all(color: const Color(0xFFF59E0B).withValues(alpha: 0.3))
                                                : item.status == 'Unpaid'
                                                    ? Border.all(color: const Color(0xFFEF4444).withValues(alpha: 0.2))
                                                    : null,
                                          ),
                                          child: Text(
                                            item.status,
                                            style: TextStyle(
                                              fontSize: 10,
                                              fontWeight: FontWeight.w700,
                                              color: item.status == 'Partially paid'
                                                  ? const Color(0xFFB45309)
                                                  : (item.status == 'Paid' || item.status == 'Completed')
                                                      ? const Color(0xFF2E7D32)
                                                      : item.status == 'Unpaid'
                                                          ? const Color(0xFFDC2626)
                                                          : Colors.grey.shade700,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          );
                        },
                      ),
          ),
        ],
      ),
    );
  }
}

class TransactionListScreen extends StatelessWidget {
  const TransactionListScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.text('transactions')),
      ),
      body: const SafeArea(
        child: TransactionListTab(),
      ),
    );
  }
}
