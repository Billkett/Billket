import '../subscription/plan_gate.dart';
import '../../core/staff_permissions.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/dates.dart';
import '../../core/money.dart';
import '../../core/models.dart';
import '../../core/session.dart';
import '../../data/repositories.dart';
import '../../theme/stitch_theme.dart';
import '../../utils/pdf_invoice.dart';
import '../../utils/widgets.dart';
import '../payments/payment_form.dart';
import 'delivery_challan_builder_screen.dart';
import 'delivery_challan_detail_screen.dart';
import 'invoice_builder_screen.dart';
import '../returns/note_builder_screen.dart';
import '../compliance/einvoice_details_sheet.dart';
import '../compliance/ewaybill_sheet.dart';
import '../../core/subscription_service.dart';
import '../subscription/upgrade_paywall_sheet.dart';
import '../../core/billing_engine.dart';

class InvoiceDetailScreen extends StatefulWidget {
  const InvoiceDetailScreen({super.key, required this.invoiceId, this.autoPreview = false, this.autoCancel = false});
  final int invoiceId;
  final bool autoPreview;

  /// Opened from press-and-hold Delete in the bill list: start the cancel step.
  final bool autoCancel;
  @override
  State<InvoiceDetailScreen> createState() => _InvoiceDetailScreenState();
}

class _InvoiceDetailScreenState extends State<InvoiceDetailScreen> {
  Invoice? invoice;
  Business? business;
  Customer? customer;
  List<DeliveryChallan> challans = [];
  bool busy = false;
  bool _hasAutoPreviewed = false;
  bool _hasAutoCancelled = false;

  Future<void> _load() async {
    final session = context.read<Session>();
    final repo = Repository.instance;
    if (session.businessId == null) return;
    final inv = await repo.invoice(session.businessId!, widget.invoiceId);
    final biz = await repo.getBusiness(session.businessId!);
    final cust = (inv != null && inv.customerId != null)
        ? await repo.customer(session.businessId!, inv.customerId!)
        : null;
    final dcs = await repo.deliveryChallansForInvoice(session.businessId!, widget.invoiceId);
    if (!mounted) return;
    setState(() {
      invoice = inv;
      business = biz;
      customer = cust;
      challans = dcs;
    });
    if (widget.autoPreview && !_hasAutoPreviewed && inv != null && biz != null) {
      _hasAutoPreviewed = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _previewPdf();
      });
    }
    if (widget.autoCancel && !_hasAutoCancelled && inv != null && biz != null) {
      _hasAutoCancelled = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _cancelInvoice();
      });
    }
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _share() async {
    final inv = invoice;
    final biz = business;
    if (inv == null || biz == null) return;
    setState(() => busy = true);
    try {
      await shareInvoice(business: biz, invoice: inv, customer: customer);
    } catch (e) {
      if (mounted) showAppMessage(context, 'Share failed: $e', error: true);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _previewPdf() async {
    final inv = invoice;
    final biz = business;
    if (inv == null || biz == null) return;
    setState(() => busy = true);
    try {
      final session = context.read<Session>();
      final repo = Repository.instance;
      final settings = await repo.getInvoiceCustomizationSettings(session.businessId ?? biz.id ?? 1);
      final banks = await repo.bankAccounts(session.businessId ?? biz.id ?? 1);
      final bank = banks.where((b) => !b.inactive).firstOrNull;

      if (!mounted) return;
      await showInvoicePreviewModal(
        context,
        business: biz,
        settings: settings,
        bankAccount: bank,
        title: '${inv.number} - Preview',
        pdfBuilder: () => buildInvoicePdf(
          business: biz,
          invoice: inv,
          customer: customer,
          bankAccount: bank,
          settings: settings,
        ),
      );
    } catch (e) {
      if (mounted) showAppMessage(context, 'Preview failed: $e', error: true);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _showPrintPicker() async {
    final inv = invoice;
    final biz = business;
    if (inv == null || biz == null) return;

    final selected = await showModalBottomSheet<InvoicePaperSize>(
      useSafeArea: true,
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 38,
                  height: 4.5,
                  decoration: BoxDecoration(
                    color: Colors.grey.shade300,
                    borderRadius: BorderRadius.circular(999),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              const Text(
                'Select Print Format',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 4),
              const Text(
                'Choose layout based on your connected printer hardware',
                style: TextStyle(fontSize: 12.5, color: StitchColors.textSecondary),
              ),
              const SizedBox(height: 14),
              ...InvoicePaperSize.values.map(
                (size) => ListTile(
                  contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  leading: Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: StitchColors.primary.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Icon(size.icon, color: StitchColors.primary, size: 22),
                  ),
                  title: Text(size.label, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14)),
                  subtitle: Text(size.description, style: const TextStyle(fontSize: 11.5, color: StitchColors.textSecondary)),
                  trailing: const Icon(Icons.chevron_right_rounded, color: StitchColors.textTertiary),
                  onTap: () => Navigator.pop(ctx, size),
                ),
              ),
            ],
          ),
        ),
      ),
    );

    if (selected != null && mounted) {
      setState(() => busy = true);
      try {
        await printInvoice(business: biz, invoice: inv, customer: customer, paperSize: selected);
      } catch (e) {
        if (mounted) showAppMessage(context, 'Print failed: $e', error: true);
      } finally {
        if (mounted) setState(() => busy = false);
      }
    }
  }

  void _showUpiModal() {
    final inv = invoice;
    final biz = business;
    if (inv == null || biz == null) return;

    final outstanding = inv.outstanding.paise;
    if (outstanding <= 0) {
      showAppMessage(context, 'This invoice is already fully paid.');
      return;
    }

    final amountPaise = outstanding;
    final upiVpa = getBusinessUpiId(biz);
    if (upiVpa == null || upiVpa.isEmpty) {
      showAppMessage(context, 'Please configure your UPI ID in Business Settings to collect payments.', error: true);
      return;
    }

    final upiUri = generateUpiPaymentUri(
      business: biz,
      invoiceNumber: inv.number,
      amountPaise: amountPaise,
    );
    if (upiUri == null) return;

    showModalBottomSheet<void>(
      useSafeArea: true,
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Container(
                width: 38,
                height: 4.5,
                decoration: BoxDecoration(
                  color: Colors.grey.shade300,
                  borderRadius: BorderRadius.circular(999),
                ),
              ),
              const SizedBox(height: 16),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Container(
                    padding: const EdgeInsets.all(6),
                    decoration: BoxDecoration(
                      color: StitchColors.primary.withValues(alpha: 0.1),
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(Icons.qr_code_2_rounded, color: StitchColors.primary, size: 22),
                  ),
                  const SizedBox(width: 8),
                  const Text(
                    'Instant UPI Payment',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                'Scan with any UPI App to pay',
                style: TextStyle(fontSize: 12.5, color: Colors.grey.shade600),
              ),
              const SizedBox(height: 16),

              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(16),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.08),
                      blurRadius: 16,
                      offset: const Offset(0, 4),
                    ),
                  ],
                  border: Border.all(color: Colors.grey.shade200),
                ),
                child: QrImageView(
                  data: upiUri,
                  version: QrVersions.auto,
                  size: 190.0,
                  eyeStyle: const QrEyeStyle(
                    eyeShape: QrEyeShape.square,
                    color: Color(0xFF1E293B),
                  ),
                  dataModuleStyle: const QrDataModuleStyle(
                    dataModuleShape: QrDataModuleShape.square,
                    color: Color(0xFF0F172A),
                  ),
                ),
              ),
              const SizedBox(height: 14),

              Text(
                formatPaise(amountPaise),
                style: const TextStyle(
                  fontSize: 24,
                  fontWeight: FontWeight.w900,
                  color: StitchColors.primary,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                'Pay to: ${biz.name}',
                style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 6),

              InkWell(
                onTap: () {
                  Clipboard.setData(ClipboardData(text: upiVpa));
                  showAppMessage(context, 'UPI ID copied: $upiVpa');
                },
                borderRadius: BorderRadius.circular(8),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: StitchColors.surfaceVariant,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        upiVpa,
                        style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: StitchColors.textSecondary),
                      ),
                      const SizedBox(width: 6),
                      const Icon(Icons.copy_rounded, size: 13, color: StitchColors.primary),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 20),

              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () async {
                        final uri = Uri.parse(upiUri);
                        if (await canLaunchUrl(uri)) {
                          await launchUrl(uri, mode: LaunchMode.externalApplication);
                        } else {
                          if (ctx.mounted) {
                            showAppMessage(ctx, 'No UPI apps found on this device', error: true);
                          }
                        }
                      },
                      icon: const Icon(Icons.open_in_new_rounded, size: 16),
                      label: const Text('Open UPI App'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: FilledButton.icon(
                      style: FilledButton.styleFrom(backgroundColor: StitchColors.success),
                      onPressed: () {
                        Navigator.pop(ctx);
                        _receivePayment();
                      },
                      icon: const Icon(Icons.check_circle_outline_rounded, size: 16),
                      label: const Text('Mark Paid'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _receivePayment() {
    final inv = invoice;
    if (inv == null) return;
    final isWalkIn = inv.customerId == null || inv.customerId == 0;
    final name = (isWalkIn || inv.customerName == null || inv.customerName!.isEmpty)
        ? 'Walk-in customer'
        : inv.customerName;
    final outstanding = inv.outstanding.paise > 0 ? inv.outstanding.paise : inv.total;
    Navigator.of(context)
        .push(MaterialPageRoute(
          builder: (_) => PaymentFormScreen(
            partyType: 'customer',
            partyId: inv.customerId,
            partyName: name,
            initialAmount: outstanding,
            initialInvoiceId: inv.id,
          ),
        ))
        .then((_) => _load());
  }

  /// A bill reported to the GST portal (e-invoice IRN or e-way bill) must not
  /// change on this side only: the portal copy would no longer match.
  bool _blockedByGstFiling(Invoice inv, {required bool cancelling}) {
    final what = inv.hasEInvoice ? 'an e-invoice (IRN)' : inv.hasEWayBill ? 'an e-way bill' : null;
    if (what == null) return false;
    showAppMessage(
      context,
      cancelling
          ? 'This bill has $what. Cancel the ${inv.hasEInvoice ? 'e-invoice' : 'e-way bill'} first in the GST section, then cancel the bill.'
          : 'This bill has $what, so it can no longer be edited. To correct it, issue a credit or debit note, '
              'or cancel the ${inv.hasEInvoice ? 'e-invoice' : 'e-way bill'} and the bill and make a new one.',
      error: true,
    );
    return true;
  }

  Future<void> _editInvoice() async {
    final inv = invoice;
    if (inv == null || inv.id == null) return;
    if (_blockedByGstFiling(inv, cancelling: false)) return;
    final session = context.read<Session>();
    // The 15-minute window starts when the bill was made, not at midnight.
    final madeAt = await Repository.instance.invoiceCreatedAt(inv.businessId ?? session.businessId ?? 0, inv.id!);
    if (!mounted) return;
    if (!session.canEditInvoice(madeAt ?? inv.date)) {
      if (!session.has(StaffPermission.salesEdit)) {
        await showNoPermission(context, StaffPermission.salesEdit);
      } else {
        showAppMessage(
          context,
          'Bill locked: it was made more than 15 minutes ago. Ask the owner to change it.',
          error: true,
        );
      }
      return;
    }
    final updated = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => InvoiceBuilderScreen(existingInvoiceId: inv.id),
      ),
    );
    if (updated == true || mounted) {
      _load();
    }
  }

  Future<void> _cancelInvoice() async {
    final inv = invoice;
    final biz = business;
    if (inv == null || biz == null || inv.id == null) return;
    if (_blockedByGstFiling(inv, cancelling: true)) return;
    final session = context.read<Session>();
    if (!session.has(StaffPermission.salesDelete)) {
      await showNoPermission(context, StaffPermission.salesDelete);
      return;
    }

    final reasonCtrl = TextEditingController();
    final paid = inv.amountPaid;
    final hasCustomer = (inv.customerId ?? 0) != 0;
    // Money already paid is never lost: kept as the customer's advance, or
    // refunded. A walk-in sale has no customer to hold an advance.
    var paidMoney = hasCustomer ? 'advance' : 'refund';
    var refundMode = 'Cash';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setDialog) => AlertDialog(
        scrollable: true,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Row(
          children: [
            const Icon(Icons.warning_amber_rounded, color: StitchColors.error, size: 24),
            const SizedBox(width: 8),
            Text('Cancel Invoice ${inv.number}?'),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Under Ministry of Corporate Affairs (MCA) compliance rules:\n\n'
              '• Invoice will be permanently marked Cancelled\n'
              '• Deducted inventory stock will be restored\n'
              '• The bill amount is removed from the customer\'s balance\n'
              '• An immutable entry will be logged into MCA Audit Trail\n\n'
              'This action cannot be undone.',
              style: TextStyle(fontSize: 12.5, height: 1.35, color: StitchColors.textSecondary),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: reasonCtrl,
              decoration: InputDecoration(
                labelText: 'Cancellation Reason (Optional)',
                hintText: 'e.g. Duplicate bill, client cancelled order',
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
              ),
              maxLines: 2,
            ),
            if (paid > 0) ...[
              const SizedBox(height: 14),
              Text('${formatPaise(paid)} was paid on this bill. What should happen to it?',
                  style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
              if (hasCustomer)
                RadioListTile<String>(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  value: 'advance',
                  groupValue: paidMoney,
                  onChanged: (v) => setDialog(() => paidMoney = v!),
                  title: const Text('Keep as customer advance'),
                  subtitle: const Text('Stays in cash/bank; used against their next bills'),
                ),
              RadioListTile<String>(
                contentPadding: EdgeInsets.zero,
                dense: true,
                value: 'refund',
                groupValue: paidMoney,
                onChanged: (v) => setDialog(() => paidMoney = v!),
                title: const Text('Refund to customer'),
                subtitle: const Text('Records a refund paid out of cash/bank'),
              ),
              if (paidMoney == 'refund')
                Wrap(spacing: 8, children: [
                  for (final m in const ['Cash', 'Bank'])
                    ChoiceChip(
                      label: Text('Refund by $m'),
                      selected: refundMode == m,
                      onSelected: (_) => setDialog(() => refundMode = m),
                    ),
                ]),
            ],
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Keep Invoice'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: StitchColors.error),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Confirm Cancellation'),
          ),
        ],
      )),
    );

    if (confirmed == true && mounted) {
      setState(() => busy = true);
      try {
        await Repository.instance.cancelInvoice(
          biz.id!,
          inv.id!,
          reason: reasonCtrl.text.trim(),
          paidMoney: paidMoney,
          refundMode: refundMode,
        );
        if (mounted) {
          final moneyNote = paid <= 0
              ? ''
              : paidMoney == 'refund'
                  ? ' ${formatPaise(paid)} refunded by $refundMode.'
                  : ' ${formatPaise(paid)} kept as customer advance.';
          showAppMessage(context, 'Invoice ${inv.number} cancelled.$moneyNote');
          _load();
        }
      } catch (e) {
        if (mounted) showAppMessage(context, 'Cancellation failed: $e', error: true);
      } finally {
        if (mounted) setState(() => busy = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final inv = invoice;
    final biz = business;
    final cust = customer;
    final isCancelled = inv?.status.toLowerCase() == 'cancelled';
    final outstanding = isCancelled ? 0 : (inv?.outstanding.paise ?? 0);
    final session = context.watch<Session>();
    // Shown to anyone allowed to edit; the 15-minute rule is checked on tap.
    final canEdit = inv != null && !isCancelled && session.has(StaffPermission.salesEdit);
    final canCancel = inv != null && !isCancelled && session.has(StaffPermission.salesDelete);

    final billAddress = (inv?.billingAddress?.trim().isNotEmpty == true)
        ? inv!.billingAddress!.trim()
        : (cust?.billingAddress?.trim().isNotEmpty == true
            ? cust!.billingAddress!.trim()
            : (cust?.address?.trim().isNotEmpty == true ? cust!.address!.trim() : ''));
    final billPhone = (inv?.customerPhone?.trim().isNotEmpty == true)
        ? inv!.customerPhone!.trim()
        : (cust?.phone?.trim() ?? '');
    final billGstin = (inv?.customerGstin?.trim().isNotEmpty == true)
        ? inv!.customerGstin!.trim()
        : (cust?.gstin?.trim() ?? '');

    final shipName = (inv?.shipToName?.trim().isNotEmpty == true)
        ? inv!.shipToName!.trim()
        : '';
    final shipAddress = (inv?.shipToAddress?.trim().isNotEmpty == true)
        ? inv!.shipToAddress!.trim()
        : (cust?.shippingAddress?.trim().isNotEmpty == true ? cust!.shippingAddress!.trim() : '');
    final shipState = (inv?.shipToState?.trim().isNotEmpty == true)
        ? inv!.shipToState!.trim()
        : (cust?.state?.trim() ?? '');
    final shipPin = (inv?.shipToPincode?.trim().isNotEmpty == true)
        ? inv!.shipToPincode!.trim()
        : (cust?.pin?.trim() ?? '');

    return Scaffold(
      appBar: AppBar(
        title: Text(inv?.number ?? 'Invoice'),
        actions: [
          if (inv != null && inv.id != null && canEdit)
            IconButton(
              tooltip: 'Edit Invoice',
              icon: const Icon(Icons.edit_outlined),
              onPressed: _editInvoice,
            ),
          if (inv != null && inv.total > 0 && !isCancelled)
            IconButton(
              tooltip: 'UPI Payment QR',
              onPressed: _showUpiModal,
              icon: const Icon(Icons.qr_code_rounded),
            ),
          IconButton(
            tooltip: 'Preview PDF',
            onPressed: busy ? null : _previewPdf,
            icon: const Icon(Icons.picture_as_pdf_outlined),
          ),
          IconButton(
            tooltip: 'Share',
            onPressed: busy ? null : _share,
            icon: busy
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.share_rounded),
          ),
          PopupMenuButton<String>(
            icon: const Icon(Icons.more_vert_rounded),
            onSelected: (val) {
              if (val == 'create_challan') {
                if (inv != null) {
                  Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => DeliveryChallanBuilderScreen(fromInvoice: inv),
                    ),
                  ).then((_) => _load());
                }
              } else if (val == 'view_challans') {
                if (challans.isNotEmpty) {
                  Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => DeliveryChallanDetailScreen(challanId: challans.first.id!),
                    ),
                  ).then((_) => _load());
                }
              } else if (val == 'cancel') {
                _cancelInvoice();
              }
            },
            itemBuilder: (ctx) => [
              const PopupMenuItem(
                value: 'create_challan',
                child: Row(
                  children: [
                    Icon(Icons.local_shipping_outlined, color: StitchColors.primary, size: 20),
                    SizedBox(width: 10),
                    Text('Create Delivery Challan', style: TextStyle(fontWeight: FontWeight.w600)),
                  ],
                ),
              ),
              if (challans.isNotEmpty)
                PopupMenuItem(
                  value: 'view_challans',
                  child: Row(
                    children: [
                      const Icon(Icons.receipt_long_rounded, color: Color(0xFF0284C7), size: 20),
                      const SizedBox(width: 10),
                      Text('View Challan (${challans.first.number})', style: const TextStyle(fontWeight: FontWeight.w600)),
                    ],
                  ),
                ),
              if (canCancel)
                const PopupMenuItem(
                  value: 'cancel',
                  child: Row(
                    children: [
                      Icon(Icons.cancel_outlined, color: StitchColors.error, size: 20),
                      SizedBox(width: 10),
                      Text('Cancel Invoice (MCA)', style: TextStyle(color: StitchColors.error, fontWeight: FontWeight.w600)),
                    ],
                  ),
                ),
            ],
          ),
        ],
      ),
      body: inv == null || biz == null
          ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
          : ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 90), children: [
              if (challans.isNotEmpty) ...[
                Container(
                  margin: const EdgeInsets.only(bottom: 10),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: const Color(0xFFEFF6FF),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: const Color(0xFFBFDBFE)),
                  ),
                  child: Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(7),
                        decoration: BoxDecoration(
                          color: const Color(0xFF2563EB).withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: const Icon(Icons.local_shipping_rounded, color: Color(0xFF2563EB), size: 18),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                const Text('Delivery Challan: ', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: Color(0xFF1E40AF))),
                                Text(
                                  challans.first.number,
                                  style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800, color: Color(0xFF1D4ED8)),
                                ),
                              ],
                            ),
                            if (challans.first.vehicleNo != null && challans.first.vehicleNo!.isNotEmpty)
                              Text(
                                'Vehicle: ${challans.first.vehicleNo}',
                                style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: Color(0xFF3B82F6)),
                              ),
                          ],
                        ),
                      ),
                      TextButton(
                        style: TextButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                          visualDensity: VisualDensity.compact,
                        ),
                        onPressed: () {
                          Navigator.of(context).push(
                            MaterialPageRoute(
                              builder: (_) => DeliveryChallanDetailScreen(challanId: challans.first.id!),
                            ),
                          ).then((_) => _load());
                        },
                        child: const Text('View Challan', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
                      ),
                    ],
                  ),
                ),
              ],
              if (isCancelled) ...[
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: const Color(0xFFFEF2F2),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: const Color(0xFFFECACA)),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Icon(Icons.cancel_rounded, color: StitchColors.error, size: 24),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              'Invoice Cancelled & Voided',
                              style: TextStyle(fontWeight: FontWeight.w800, fontSize: 14, color: StitchColors.error),
                            ),
                            const SizedBox(height: 3),
                            Text(
                              'Under MCA compliance, this invoice has been permanently voided. Deducted inventory stock and ledger debit/credit balances have been reverted. Permanent record preserved in MCA Audit Trail.',
                              style: TextStyle(fontSize: 12, color: Colors.red.shade900, height: 1.35),
                            ),
                            if (inv.notes != null && inv.notes!.isNotEmpty) ...[
                              const SizedBox(height: 6),
                              Text(
                                inv.notes!,
                                style: TextStyle(fontSize: 12, fontStyle: FontStyle.italic, color: Colors.red.shade800),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
              ],
              AppCard(
                padding: const EdgeInsets.all(16),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Row(children: [
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(biz.name, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
                        if (biz.formattedAddress.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(top: 2),
                            child: Text(biz.formattedAddress, style: const TextStyle(fontSize: 11.5, color: StitchColors.textSecondary)),
                          ),
                        if (biz.gstin?.isNotEmpty == true)
                          Padding(
                            padding: const EdgeInsets.only(top: 1),
                            child: Text('GSTIN ${biz.gstin}', style: const TextStyle(fontSize: 12, color: StitchColors.textSecondary)),
                          ),
                      ]),
                    ),
                    StitchStatusChip(inv.status),
                  ]),
                  const Divider(height: 22),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          const Text('Bill to', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: StitchColors.textSecondary)),
                          const SizedBox(height: 3),
                          Text(inv.customerName ?? 'Walk-in customer', style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
                          if (billAddress.isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.only(top: 2),
                              child: Text(billAddress, style: const TextStyle(fontSize: 11.5, color: StitchColors.textSecondary)),
                            ),
                          if (billPhone.isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.only(top: 2),
                              child: Text('Phone: $billPhone', style: const TextStyle(fontSize: 11, color: StitchColors.textSecondary)),
                            ),
                          if (billGstin.isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.only(top: 1),
                              child: Text('GSTIN: $billGstin', style: const TextStyle(fontSize: 11, color: StitchColors.textSecondary)),
                            ),
                        ]),
                      ),
                      const SizedBox(width: 12),
                      Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                        Text('Date: ${displayDate(inv.date)}', style: const TextStyle(fontSize: 12)),
                        if (inv.dueDate != null)
                          Text('Due: ${displayDate(inv.dueDate)}', style: const TextStyle(fontSize: 12, color: StitchColors.textSecondary)),
                      ]),
                    ],
                  ),
                  if (shipAddress.isNotEmpty || shipName.isNotEmpty) ...[
                    const Divider(height: 20),
                    Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      const Text('Ship to', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: StitchColors.textSecondary)),
                      const SizedBox(height: 3),
                      if (shipName.isNotEmpty && shipName != (inv.customerName ?? ''))
                        Text(shipName, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                      if (shipAddress.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Text(
                            [
                              shipAddress,
                              if (shipState.isNotEmpty) shipState,
                              if (shipPin.isNotEmpty) shipPin,
                            ].join(', '),
                            style: const TextStyle(fontSize: 11.5, color: StitchColors.textSecondary),
                          ),
                        ),
                    ]),
                  ],
                ]),
              ),
              const SizedBox(height: 12),
              _buildComplianceCard(biz, inv),
              const SizedBox(height: 12),
              if (inv.lines.isNotEmpty) ...[
                AppCard(
                  padding: EdgeInsets.zero,
                  child: Column(children: [
                    ...inv.lines.map(
                    (l) => Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                              child: Row(children: [
                                Expanded(
                                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                    Text(l.name, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                                    const SizedBox(height: 2),
                                    Text('${_qty(l.quantity)} × ${formatPaise(l.price)}  ${l.gstRate > 0 ? '· GST ${gstRateText(l.gstRate)}%' : ''}',
                                        style: const TextStyle(fontSize: 11.5, color: StitchColors.textSecondary)),
                                  ]),
                                ),
                                Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                                  MoneyText(l.taxable + l.tax, fontSize: 12.5),
                                  if (l.discountPercent > 0)
                                    Text('${_qty(l.discountPercent)}% off', style: const TextStyle(fontSize: 10.5, color: StitchColors.success)),
                                ]),
                              ]),
                            )),
                    const Divider(height: 1),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
                      child: _totalsList(inv),
                    ),
                  ]),
                ),
              ] else
                const AppEmptyState(icon: Icons.receipt_outlined, title: 'No line items'),
              const SizedBox(height: 16),
              if (inv.total > 0 && !isCancelled) ...[
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      side: const BorderSide(color: StitchColors.primary, width: 1.3),
                      foregroundColor: StitchColors.primary,
                    ),
                    onPressed: _showUpiModal,
                    icon: const Icon(Icons.qr_code_2_rounded, size: 20),
                    label: Text(
                      outstanding > 0
                          ? 'Collect via UPI QR (${formatPaise(outstanding)})'
                          : 'Show UPI QR Code',
                      style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
              ],
              if (canEdit) ...[
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.tonalIcon(
                    style: FilledButton.styleFrom(
                      backgroundColor: StitchColors.primary.withValues(alpha: 0.12),
                      foregroundColor: StitchColors.primary,
                      padding: const EdgeInsets.symmetric(vertical: 13),
                    ),
                    onPressed: _editInvoice,
                    icon: const Icon(Icons.edit_note_rounded, size: 20),
                    label: const Text('Edit Invoice', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14)),
                  ),
                ),
                const SizedBox(height: 12),
              ],
              Row(children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: busy ? null : _previewPdf,
                    icon: const Icon(Icons.visibility_outlined, size: 18),
                    label: const Text('Preview'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: busy ? null : _showPrintPicker,
                    icon: const Icon(Icons.print_outlined, size: 18),
                    label: const Text('Print'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: FilledButton.icon(
                    onPressed: busy ? null : _share,
                    icon: const Icon(Icons.share_rounded, size: 18),
                    label: const Text('Share'),
                  ),
                ),
              ]),
              if (!isCancelled) ...[
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(foregroundColor: StitchColors.error),
                    onPressed: () {
                      final inv = invoice;
                      if (inv == null) return;
                      if (!SubscriptionService.instance.canAccessReturns) {
                        UpgradePaywallSheet.show(
                          context,
                          featureName: 'Sales Return (Credit Note)',
                          description: 'Credit Notes are available on the Starter plan and above.',
                          requiredTier: SubscriptionTier.starter,
                          bulletPoints: const [
                            'Create Credit Notes & Sales Returns',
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
                          builder: (_) => NoteBuilderScreen(partyType: 'customer', fromInvoice: inv),
                        ),
                      ).then((_) => _load());
                    },
                    icon: const Icon(Icons.assignment_return_outlined, size: 18),
                    label: const Text('Record Sales Return (Credit Note)'),
                  ),
                ),
              ],
              if (outstanding > 0 && !isCancelled) ...[
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    style: FilledButton.styleFrom(backgroundColor: StitchColors.success, foregroundColor: Colors.white),
                    onPressed: _receivePayment,
                    icon: const Icon(Icons.currency_rupee_rounded, size: 18),
                    label: Text('Receive ${formatPaise(outstanding)}'),
                  ),
                ),
              ],
              if (canCancel) ...[
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: StitchColors.error,
                      side: const BorderSide(color: Color(0xFFFECACA)),
                      padding: const EdgeInsets.symmetric(vertical: 12),
                    ),
                    onPressed: _cancelInvoice,
                    icon: const Icon(Icons.cancel_outlined, size: 18),
                    label: const Text('Cancel Invoice (MCA Void)', style: TextStyle(fontWeight: FontWeight.w700)),
                  ),
                ),
              ],
            ]),
    );
  }

  Widget _totalsList(Invoice inv) {
    const style = TextStyle(fontSize: 12.5);
    final rows = <Widget>[
      _row('Subtotal', formatPaise(inv.subtotal), style),
    ];
    if (inv.discount > 0) {
      rows.add(_row('Discount', '-${formatPaise(inv.discount)}', style, valueColor: StitchColors.success));
    }
    rows.add(_row('Taxable', formatPaise(inv.taxable), style));
    if (inv.igst > 0) rows.add(_row('IGST', formatPaise(inv.igst), style));
    if (inv.cgst > 0) rows.add(_row('CGST', formatPaise(inv.cgst), style));
    if (inv.sgst > 0) rows.add(_row('SGST', formatPaise(inv.sgst), style));
    if (inv.roundOff != 0) {
      rows.add(_row('Round off', '${inv.roundOff > 0 ? '+' : '-'}${formatPaise(inv.roundOff.abs())}', style));
    }
    rows.add(const Divider(height: 12));
    rows.add(_row('Total', formatPaise(inv.total), const TextStyle(fontSize: 15, fontWeight: FontWeight.w800)));
    if (inv.amountPaid > 0) {
      rows.add(_row('Paid', '-${formatPaise(inv.amountPaid)}', style, valueColor: StitchColors.success));
      rows.add(_row('Balance due', formatPaise(inv.outstanding.paise), const TextStyle(fontSize: 13, fontWeight: FontWeight.w800), valueColor: StitchColors.warning));
    }
    return Column(children: rows);
  }

  Widget _row(String label, String value, TextStyle style, {Color? valueColor}) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
          Text(label, style: style),
          Text(value, style: valueColor == null ? style : style.copyWith(color: valueColor)),
        ]),
      );

  static String _qty(num q) => q == q.roundToDouble() ? q.round().toString() : q.toStringAsFixed(2);

  Widget _buildComplianceCard(Business biz, Invoice inv) {
    final hasIrn = inv.hasEInvoice;
    final hasEwb = inv.hasEWayBill;
    final isCancelled = inv.status.toLowerCase() == 'cancelled';

    return AppCard(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(6),
                decoration: BoxDecoration(
                  color: StitchColors.primary.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: const Icon(Icons.verified_user_rounded, color: StitchColors.primary, size: 18),
              ),
              const SizedBox(width: 8),
              const Expanded(
                child: Text(
                  'Government Compliance',
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: StitchColors.textPrimary),
                ),
              ),
              Container(
                margin: const EdgeInsets.only(right: 6),
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  gradient: const LinearGradient(colors: [Color(0xFF6366F1), Color(0xFF4F46E5)]),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: const Text('PRO', style: TextStyle(fontSize: 9.5, fontWeight: FontWeight.w900, color: Colors.white)),
              ),
              if (hasIrn || hasEwb)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  decoration: BoxDecoration(
                    color: StitchColors.successSoft,
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: StitchColors.success.withValues(alpha: 0.3)),
                  ),
                  child: const Text(
                    'Active',
                    style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w800, color: StitchColors.success),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 12),

          // E-Invoice Item
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: hasIrn ? const Color(0xFFF0FDF4) : const Color(0xFFF8FAFC),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: hasIrn ? const Color(0xFFBBF7D0) : Colors.grey.shade200),
            ),
            child: Row(
              children: [
                Icon(
                  hasIrn ? Icons.check_circle_rounded : Icons.receipt_long_outlined,
                  color: hasIrn ? StitchColors.success : StitchColors.textSecondary,
                  size: 20,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          const Text('E-Invoice (IRN)', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700)),
                          const SizedBox(width: 6),
                          Text(
                            hasIrn ? 'Generated' : 'Not generated',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: hasIrn ? StitchColors.success : StitchColors.textTertiary,
                            ),
                          ),
                        ],
                      ),
                      if (hasIrn && inv.irn != null && inv.irn!.length >= 16)
                        Text(
                          'IRN: ${inv.irn!.substring(0, 8)}...${inv.irn!.substring(inv.irn!.length - 8)}',
                          style: const TextStyle(fontSize: 10.5, color: StitchColors.textSecondary),
                        ),
                    ],
                  ),
                ),
                OutlinedButton(
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    visualDensity: VisualDensity.compact,
                    foregroundColor: hasIrn ? StitchColors.success : StitchColors.primary,
                    side: BorderSide(color: hasIrn ? StitchColors.success : StitchColors.primary),
                  ),
                  onPressed: isCancelled
                      ? null
                      : () {
                          if (!hasIrn && !SubscriptionService.instance.canAccessEInvoice) {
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
                          EInvoiceDetailsSheet.show(
                            context,
                            business: biz,
                            invoice: inv,
                            customer: customer,
                            onUpdated: _load,
                          );
                        },
                  child: Text(hasIrn ? 'View Details' : 'Generate IRN', style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700)),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),

          // E-Way Bill Item
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: hasEwb ? const Color(0xFFEFF6FF) : const Color(0xFFF8FAFC),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: hasEwb ? const Color(0xFFBFDBFE) : Colors.grey.shade200),
            ),
            child: Row(
              children: [
                Icon(
                  hasEwb ? Icons.local_shipping_rounded : Icons.local_shipping_outlined,
                  color: hasEwb ? const Color(0xFF2563EB) : StitchColors.textSecondary,
                  size: 20,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          const Text('E-Way Bill', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700)),
                          const SizedBox(width: 6),
                          Text(
                            hasEwb ? 'Generated' : 'Not generated',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: hasEwb ? const Color(0xFF2563EB) : StitchColors.textTertiary,
                            ),
                          ),
                        ],
                      ),
                      if (hasEwb && inv.ewayBillNumber != null)
                        Text(
                          'No: ${inv.ewayBillNumber}',
                          style: const TextStyle(fontSize: 10.5, color: StitchColors.textSecondary),
                        ),
                    ],
                  ),
                ),
                OutlinedButton(
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    visualDensity: VisualDensity.compact,
                    foregroundColor: hasEwb ? const Color(0xFF2563EB) : StitchColors.primary,
                    side: BorderSide(color: hasEwb ? const Color(0xFF2563EB) : StitchColors.primary),
                  ),
                  onPressed: isCancelled
                      ? null
                      : () {
                          if (!hasEwb && !SubscriptionService.instance.canAccessEWayBill) {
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
                          EWayBillSheet.show(
                            context,
                            business: biz,
                            invoice: inv,
                            customer: customer,
                            onUpdated: _load,
                          );
                        },
                  child: Text(hasEwb ? 'View Slip' : 'Generate EWB', style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700)),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}