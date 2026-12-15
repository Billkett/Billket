import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/dates.dart';
import '../../core/money.dart';
import '../../core/models.dart';
import '../../core/session.dart';
import '../../data/repositories.dart';
import '../../theme/stitch_theme.dart';
import '../../utils/pdf_invoice.dart';
import '../../utils/widgets.dart';
import 'purchase_builder_screen.dart';
import '../returns/note_builder_screen.dart';
import '../../core/subscription_service.dart';
import '../subscription/upgrade_paywall_sheet.dart';
import '../../core/staff_permissions.dart';
import '../subscription/plan_gate.dart';
import '../../core/billing_engine.dart';

class PurchaseDetailScreen extends StatefulWidget {
  const PurchaseDetailScreen({super.key, required this.purchaseId, this.autoPreview = false, this.autoCancel = false});

  final int purchaseId;
  final bool autoPreview;

  /// Opened from press-and-hold Delete in the bill list: start the cancel step.
  final bool autoCancel;

  @override
  State<PurchaseDetailScreen> createState() => _PurchaseDetailScreenState();
}

class _PurchaseDetailScreenState extends State<PurchaseDetailScreen> {
  PurchaseBill? purchase;
  Business? business;
  bool _busy = false;
  bool _hasAutoPreviewed = false;
  bool _hasAutoCancelled = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final session = context.read<Session>();
    final bizId = session.businessId;
    if (bizId == null) return;
    final repo = Repository.instance;
    final p = await repo.purchase(bizId, widget.purchaseId);
    final b = await repo.getBusiness(bizId);
    if (!mounted) return;
    setState(() {
      purchase = p;
      business = b;
    });
    if (widget.autoPreview && !_hasAutoPreviewed && p != null && b != null) {
      _hasAutoPreviewed = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _previewPdf();
      });
    }
    if (widget.autoCancel && !_hasAutoCancelled && p != null && b != null) {
      _hasAutoCancelled = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _cancelBill();
      });
    }
  }

  Future<void> _share() async {
    final p = purchase;
    final b = business;
    if (p == null || b == null) return;
    setState(() => _busy = true);
    try {
      await sharePurchaseBill(business: b, purchase: p);
    } catch (e) {
      if (mounted) showAppMessage(context, 'Share failed: $e', error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _print() async {
    final p = purchase;
    final b = business;
    if (p == null || b == null) return;
    setState(() => _busy = true);
    try {
      await printPurchaseBill(business: b, purchase: p);
    } catch (e) {
      if (mounted) showAppMessage(context, 'Print failed: $e', error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _previewPdf() async {
    final p = purchase;
    final b = business;
    if (p == null || b == null) return;
    setState(() => _busy = true);
    try {
      final session = context.read<Session>();
      final repo = Repository.instance;
      final settings = await repo.getInvoiceCustomizationSettings(session.businessId ?? b.id ?? 1);

      if (!mounted) return;
      await showInvoicePreviewModal(
        context,
        business: b,
        settings: settings,
        title: '${p.number} - Preview',
        pdfBuilder: () => buildPurchaseBillPdf(
          business: b,
          purchase: p,
          settings: settings,
        ),
      );
    } catch (e) {
      if (mounted) showAppMessage(context, 'Preview failed: $e', error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _editPurchase() {
    final p = purchase;
    if (p == null) return;
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => PurchaseBuilderScreen(existingPurchaseId: p.id),
      ),
    ).then((_) => _load());
  }

  /// Purchase bills are cancelled, never deleted: the bill stays on record
  /// (for GST and the audit trail) with the reason, and its stock, ledger and
  /// supplier balance effects are reversed.
  Future<void> _cancelBill() async {
    if (!context.read<Session>().has(StaffPermission.purchasesDelete)) {
      await showNoPermission(context, StaffPermission.purchasesDelete);
      return;
    }
    final p = purchase;
    if (p == null || p.id == null || p.isCancelled) return;
    final reasonCtrl = TextEditingController();
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Text('Cancel Purchase ${p.number}?'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              '• The bill is kept on record, marked Cancelled (for GST and audit)\n'
              '• Stock it brought in is taken back out\n'
              '• Its amount is removed from the supplier\'s balance\n'
              '• Money already paid stays as the supplier\'s advance\n\n'
              'This cannot be undone.',
              style: TextStyle(fontSize: 12.5, height: 1.35, color: StitchColors.textSecondary),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: reasonCtrl,
              decoration: InputDecoration(
                labelText: 'Reason (optional)',
                hintText: 'e.g. Wrong supplier, duplicate entry',
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
              ),
              maxLines: 2,
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Keep Bill')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: StitchColors.error),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Cancel Bill'),
          ),
        ],
      ),
    );

    if (confirm != true || !mounted) return;

    setState(() => _busy = true);
    try {
      final bizId = context.read<Session>().businessId!;
      await Repository.instance.cancelPurchase(bizId, p.id!, reason: reasonCtrl.text.trim());
      if (!mounted) return;
      showAppMessage(context, 'Purchase ${p.number} cancelled ✓ (kept on record)');
      await _load();
    } catch (e) {
      if (mounted) showAppMessage(context, 'Cancel failed: $e', error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _recordDebitNote() {
    final p = purchase;
    if (p == null) return;
    if (!SubscriptionService.instance.canAccessReturns) {
      UpgradePaywallSheet.show(
        context,
        featureName: 'Purchase Return (Debit Note)',
        description: 'Debit Notes are available on the Starter plan and above.',
        requiredTier: SubscriptionTier.starter,
        bulletPoints: const [
          'Create Debit Notes & Purchase Returns',
          'Automatic inventory restocking & ledger adjustment',
          'Estimates & Quotations',
          'Unlimited Sales & Purchase Bills',
        ],
      );
      return;
    }
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => NoteBuilderScreen(partyType: 'supplier', fromPurchase: p),
      ),
    ).then((_) => _load());
  }

  @override
  Widget build(BuildContext context) {
    final p = purchase;

    return Scaffold(
      backgroundColor: StitchColors.surface,
      appBar: AppBar(
        title: Text(
          p != null ? p.number : 'Purchase Bill',
          style: const TextStyle(fontWeight: FontWeight.w700),
        ),
        actions: [
          if (p != null) ...[
            if (!p.isCancelled) ...[
              IconButton(
                icon: const Icon(Icons.assignment_returned_outlined),
                tooltip: 'Debit Note / Return',
                onPressed: _busy ? null : _recordDebitNote,
              ),
              IconButton(
                icon: const Icon(Icons.edit_outlined),
                tooltip: 'Edit Purchase',
                onPressed: _busy ? null : _editPurchase,
              ),
            ],
            IconButton(
              icon: const Icon(Icons.picture_as_pdf_outlined),
              tooltip: 'Preview PDF',
              onPressed: _busy ? null : _previewPdf,
            ),
            IconButton(
              icon: const Icon(Icons.print_outlined),
              tooltip: 'Print',
              onPressed: _busy ? null : _print,
            ),
            IconButton(
              icon: const Icon(Icons.share_outlined),
              tooltip: 'Share',
              onPressed: _busy ? null : _share,
            ),
            if (!p.isCancelled)
              IconButton(
                icon: const Icon(Icons.block_rounded, color: StitchColors.error),
                tooltip: 'Cancel Bill',
                onPressed: _busy ? null : _cancelBill,
              ),
          ],
        ],
      ),
      body: p == null
          ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
          : Column(
              children: [
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
                    children: [
                      if (p.isCancelled)
                        Container(
                          margin: const EdgeInsets.only(bottom: 12),
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: const Color(0xFFFEE2E2),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Text(
                            'Cancelled${p.cancelReason != null && p.cancelReason!.isNotEmpty ? ': ${p.cancelReason}' : ''}. '
                            'Kept for GST and audit; it no longer affects stock, cash or the supplier\'s balance.',
                            style: const TextStyle(color: Color(0xFFB91C1C), fontWeight: FontWeight.w700, fontSize: 12.5),
                          ),
                        ),
                      // Header & Status Card
                      AppCard(
                        padding: const EdgeInsets.all(16),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Container(
                              width: 48,
                              height: 48,
                              decoration: BoxDecoration(
                                color: const Color(0xFFE3F2FD),
                                borderRadius: BorderRadius.circular(12),
                              ),
                              child: const Icon(
                                Icons.shopping_bag_outlined,
                                size: 26,
                                color: Color(0xFF1565C0),
                              ),
                            ),
                            const SizedBox(width: 14),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                    children: [
                                      Expanded(
                                        child: Text(
                                          p.number,
                                          style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
                                        ),
                                      ),
                                      _buildStatusBadge(p),
                                    ],
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    displayDate(p.date),
                                    style: const TextStyle(
                                      color: StitchColors.textSecondary,
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                                  if (p.supplierName != null && p.supplierName!.isNotEmpty) ...[
                                    const SizedBox(height: 8),
                                    Row(
                                      children: [
                                        const Icon(Icons.storefront_outlined, size: 15, color: StitchColors.textSecondary),
                                        const SizedBox(width: 6),
                                        Expanded(
                                          child: Text(
                                            p.supplierName!,
                                            style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
                                          ),
                                        ),
                                      ],
                                    ),
                                    if (p.supplierGstin != null && p.supplierGstin!.isNotEmpty) ...[
                                      const SizedBox(height: 2),
                                      Text(
                                        'GSTIN: ${p.supplierGstin}',
                                        style: const TextStyle(fontSize: 11, color: StitchColors.textSecondary),
                                      ),
                                    ],
                                    if (p.supplierPhone != null && p.supplierPhone!.isNotEmpty) ...[
                                      const SizedBox(height: 2),
                                      Text(
                                        'Phone: ${p.supplierPhone}',
                                        style: const TextStyle(fontSize: 11, color: StitchColors.textSecondary),
                                      ),
                                    ],
                                  ],
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 12),

                      // Items Card
                      AppCard(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                const Text(
                                  'PURCHASED ITEMS',
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w800,
                                    color: StitchColors.textSecondary,
                                    letterSpacing: 0.5,
                                  ),
                                ),
                                Text(
                                  '${p.lines.length} items',
                                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: StitchColors.textSecondary),
                                ),
                              ],
                            ),
                            const Divider(height: 20),
                            if (p.lines.isEmpty)
                              const Padding(
                                padding: EdgeInsets.symmetric(vertical: 8),
                                child: Text('No item details recorded', style: TextStyle(color: StitchColors.textSecondary, fontSize: 13)),
                              )
                            else
                              ...p.lines.map((l) {
                                final lineTotal = (l.price * l.quantity).round();
                                final taxAmount = (lineTotal * (l.gstRate / 100)).round();
                                return Padding(
                                  padding: const EdgeInsets.only(bottom: 12),
                                  child: Row(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment: CrossAxisAlignment.start,
                                          children: [
                                            Text(l.name, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
                                            const SizedBox(height: 2),
                                            Text(
                                              '${_qty(l.quantity)} ${l.unit ?? 'pc'} @ ${formatPaise(l.price)}${l.gstRate > 0 ? ' + ${gstRateText(l.gstRate)}% GST' : ''}',
                                              style: const TextStyle(fontSize: 12, color: StitchColors.textSecondary),
                                            ),
                                          ],
                                        ),
                                      ),
                                      Text(
                                        formatPaise(lineTotal + taxAmount),
                                        style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w800),
                                      ),
                                    ],
                                  ),
                                );
                              }),
                          ],
                        ),
                      ),
                      const SizedBox(height: 12),

                      // Totals & Financial Breakdown Card
                      AppCard(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              'FINANCIAL SUMMARY',
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w800,
                                color: StitchColors.textSecondary,
                                letterSpacing: 0.5,
                              ),
                            ),
                            const Divider(height: 20),
                            _buildRow('Bill Total', formatPaise(p.total), isBold: true),
                            const SizedBox(height: 8),
                            _buildRow('Amount Paid (${p.paymentMode})', formatPaise(p.amountPaid), color: StitchColors.success),
                            if (p.outstanding > 0) ...[
                              const SizedBox(height: 8),
                              _buildRow('Balance Payable', formatPaise(p.outstanding), color: const Color(0xFFD97706), isBold: true),
                            ],
                          ],
                        ),
                      ),

                      if (p.notes != null && p.notes!.isNotEmpty) ...[
                        const SizedBox(height: 12),
                        AppCard(
                          padding: const EdgeInsets.all(16),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text('NOTES', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: StitchColors.textSecondary)),
                              const SizedBox(height: 4),
                              Text(p.notes!, style: const TextStyle(fontSize: 13)),
                            ],
                          ),
                        ),
                      ],
                    ],
                  ),
                ),

                // Standardized Sticky Bottom Action Bar
                Container(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.06),
                        blurRadius: 10,
                        offset: const Offset(0, -3),
                      ),
                    ],
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SizedBox(
                        width: double.infinity,
                        child: OutlinedButton.icon(
                          style: OutlinedButton.styleFrom(
                            foregroundColor: const Color(0xFF5E35B1),
                            side: const BorderSide(color: Color(0xFFD1C4E9)),
                            padding: const EdgeInsets.symmetric(vertical: 12),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                          ),
                          onPressed: _busy ? null : _recordDebitNote,
                          icon: const Icon(Icons.assignment_returned_outlined, size: 18),
                          label: const Text('Record Debit Note / Return', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5)),
                        ),
                      ),
                      const SizedBox(height: 8),
                      SizedBox(
                        width: double.infinity,
                        child: FilledButton.tonalIcon(
                          style: FilledButton.styleFrom(
                            backgroundColor: StitchColors.primary.withValues(alpha: 0.12),
                            foregroundColor: StitchColors.primary,
                            padding: const EdgeInsets.symmetric(vertical: 13),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                          ),
                          onPressed: _busy ? null : _editPurchase,
                          icon: const Icon(Icons.edit_note_rounded, size: 20),
                          label: const Text('Edit Purchase', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14)),
                        ),
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed: _busy ? null : _previewPdf,
                              icon: const Icon(Icons.visibility_outlined, size: 18),
                              label: const Text('Preview'),
                              style: OutlinedButton.styleFrom(
                                padding: const EdgeInsets.symmetric(vertical: 12),
                                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed: _busy ? null : _print,
                              icon: const Icon(Icons.print_outlined, size: 18),
                              label: const Text('Print'),
                              style: OutlinedButton.styleFrom(
                                padding: const EdgeInsets.symmetric(vertical: 12),
                                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: FilledButton.icon(
                              onPressed: _busy ? null : _share,
                              icon: const Icon(Icons.share_rounded, size: 18),
                              label: const Text('Share'),
                              style: FilledButton.styleFrom(
                                padding: const EdgeInsets.symmetric(vertical: 12),
                                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
    );
  }

  static String _qty(double q) =>
      q == q.roundToDouble() ? q.round().toString() : q.toStringAsFixed(2);

  Widget _buildRow(String label, String value, {bool isBold = false, Color? color}) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(label, style: TextStyle(fontSize: 13, color: color ?? StitchColors.textSecondary, fontWeight: isBold ? FontWeight.w700 : FontWeight.normal)),
        Text(value, style: TextStyle(fontSize: 14, fontWeight: isBold ? FontWeight.w800 : FontWeight.w600, color: color ?? StitchColors.textPrimary)),
      ],
    );
  }

  Widget _buildStatusBadge(PurchaseBill p) {
    final isPaid = p.outstanding == 0 && p.total > 0;
    final isPartial = p.amountPaid > 0 && p.outstanding > 0;
    final (bg, fg, label) = p.isCancelled
        ? (const Color(0xFFF3F4F6), const Color(0xFF6B7280), 'Cancelled')
        : isPaid
        ? (const Color(0xFFE8F5E9), const Color(0xFF2E7D32), 'Paid')
        : isPartial
            ? (const Color(0xFFFEF3C7), const Color(0xFFB45309), 'Partial')
            : (const Color(0xFFFEE2E2), const Color(0xFFDC2626), 'Unpaid');

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w800,
          color: fg,
        ),
      ),
    );
  }
}
