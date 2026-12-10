import '../subscription/plan_gate.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/money.dart';
import '../../core/models.dart';
import '../../data/repositories.dart';
import '../../core/dates.dart';
import '../../finance/simple_invoice_row.dart';
import '../../finance/simple_quotation_row.dart';
import '../../core/session.dart';
import '../../theme/stitch_theme.dart';
import '../../utils/pdf_invoice.dart';
import '../../utils/widgets.dart';
import '../payments/payment_form.dart';
import '../sales/invoice_builder_screen.dart';
import '../sales/invoice_detail_screen.dart';
import '../sales/quotation_builder_screen.dart';
import '../sales/quotation_detail_screen.dart';
import 'customer_form.dart';

class CustomerDetailScreen extends StatefulWidget {
  const CustomerDetailScreen({super.key, required this.customerId});
  final int customerId;
  @override
  State<CustomerDetailScreen> createState() => _CustomerDetailScreenState();
}


class _CustomerDetailScreenState extends State<CustomerDetailScreen> {
  Customer? customer;
  int balance = 0;
  List<LedgerEntry>? ledger;
  List<Invoice>? invoiceList;
  List<Quotation>? quotationList;
  int segment = 0; // 0: Statement (All), 1: Invoices, 2: Estimates

  Future<void> _load() async {
    final businessId = context.read<Session>().businessId;
    if (businessId == null) return;
    final repo = Repository.instance;
    final c = await repo.customer(businessId, widget.customerId);
    final bal = await repo.partyBalance(businessId, 'customer', widget.customerId);
    final l = await repo.partyLedger(businessId, 'customer', widget.customerId);
    final inv = await repo.invoicesForParty(businessId, 'customer', widget.customerId);
    final quotes = await repo.quotationsForParty(businessId, widget.customerId);
    if (!mounted) return;
    setState(() {
      customer = c;
      balance = bal;
      ledger = l;
      invoiceList = inv;
      quotationList = quotes;
    });
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  void _edit() {
    final c = customer;
    if (c == null) return;
    showModalBottomSheet<void>(
      showDragHandle: false,
      useSafeArea: true,
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) => CustomerFormSheet(
        businessId: context.read<Session>().businessId!,
        onSaved: _load,
        customer: c,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = customer;
    final invCount = invoiceList?.length ?? 0;
    final quoteCount = quotationList?.length ?? 0;

    return Scaffold(
      backgroundColor: StitchColors.surface,
      appBar: AppBar(
        title: Text(c?.name ?? 'Customer', style: const TextStyle(fontWeight: FontWeight.w700)),
        actions: [
          IconButton(
            onPressed: _edit,
            icon: const Icon(Icons.edit_outlined),
            tooltip: 'Edit Customer',
          ),
        ],
      ),
      body: c == null
          ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 80),
              children: [
                // Top Customer Summary Card
                AppCard(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          InitialsAvatar(c.name, size: 48),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(c.name, style: const TextStyle(fontSize: 16.5, fontWeight: FontWeight.w800)),
                                const SizedBox(height: 3),
                                Text(
                                  RowString([c.phone, c.gstin, c.state]).join('  •  '),
                                  style: const TextStyle(fontSize: 12, color: StitchColors.textSecondary),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const Divider(height: 22),
                      Row(
                        children: [
                          Expanded(
                            child: _labelValue(
                              'To receive',
                              formatPaise(balance),
                              balance > 0 ? StitchColors.warning : StitchColors.textSecondary,
                            ),
                          ),
                          Expanded(
                            child: _labelValue(
                              'Credit limit',
                              c.creditLimit > 0 ? formatPaise(c.creditLimit) : 'Not set',
                              StitchColors.textSecondary,
                            ),
                          ),
                          Expanded(
                            child: _labelValue(
                              'Payment terms',
                              c.paymentTermsDays == 0 ? 'Spot' : '${c.paymentTermsDays} days',
                              StitchColors.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),

                // Action Buttons Row (BillBook Style: New Sale | + Estimate | Payment In)
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 8),
                          visualDensity: VisualDensity.compact,
                        ),
                        onPressed: () => Navigator.of(context)
                            .push(MaterialPageRoute(builder: (_) => InvoiceBuilderScreen(customerId: c.id)))
                            .then((_) => _load()),
                        icon: const Icon(Icons.receipt_long_rounded, size: 16),
                        label: const Text('New sale', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700)),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          foregroundColor: StitchColors.primary,
                          side: const BorderSide(color: StitchColors.primary, width: 1.2),
                          padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 8),
                          visualDensity: VisualDensity.compact,
                        ),
                        onPressed: () => Navigator.of(context)
                            .push(MaterialPageRoute(builder: (_) => QuotationBuilderScreen(customerId: c.id)))
                            .then((_) => _load()),
                        icon: const Icon(Icons.request_quote_outlined, size: 16),
                        label: const Text('Quotation', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700)),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: FilledButton.icon(
                        style: FilledButton.styleFrom(
                          backgroundColor: StitchColors.success,
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 8),
                          visualDensity: VisualDensity.compact,
                        ),
                        onPressed: () => Navigator.of(context)
                            .push(MaterialPageRoute(
                              builder: (_) => PaymentFormScreen(partyType: 'customer', partyId: c.id, partyName: c.name),
                            ))
                            .then((_) => _load()),
                        icon: const Icon(Icons.currency_rupee_rounded, size: 16),
                        label: const Text('Payment in', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700)),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),

                // Segmented Activity Selector
                SegmentedButton<int>(
                  showSelectedIcon: false,
                  segments: [
                    const ButtonSegment(value: 0, label: Text('Statement')),
                    ButtonSegment(value: 1, label: Text('Invoices ($invCount)')),
                    ButtonSegment(value: 2, label: Text('Quotations ($quoteCount)')),
                  ],
                  selected: {segment},
                  onSelectionChanged: (s) => setState(() => segment = s.first),
                ),
                const SizedBox(height: 12),

                // Selected Tab Section
                if (segment == 0)
                  ..._statementSection()
                else if (segment == 1)
                  ..._invoiceSection()
                else
                  ..._estimateSection(),
              ],
            ),
    );
  }

  /// Account statement: every money movement with this customer, oldest
  /// first, opening balance on top, each bill once (tap to open it), and the
  /// running balance after every row. Quotations are not money, so they live
  /// only in the Quotations tab.
  List<Widget> _statementSection() {
    final invs = invoiceList;
    final led = ledger;

    if (invs == null || led == null) {
      return const [
        Padding(
          padding: EdgeInsets.all(32),
          child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
        ),
      ];
    }
    if (led.isEmpty) {
      return const [
        AppEmptyState(
          icon: Icons.receipt_long_rounded,
          title: 'No transactions yet',
          subtitle: 'Sales, payments and the opening balance for this customer will show here.',
        ),
      ];
    }

    final billsById = {for (final i in invs) if (i.id != null) i.id!: i};
    bool isOpening(LedgerEntry e) =>
        e.refType == null && (e.note ?? '').toLowerCase().startsWith('opening balance');
    final ordered = [...led]..sort((a, b) {
        final oa = isOpening(a) ? 0 : 1;
        final ob = isOpening(b) ? 0 : 1;
        if (oa != ob) return oa - ob;
        final byDate = a.date.compareTo(b.date);
        if (byDate != 0) return byDate;
        return (a.id ?? 0).compareTo(b.id ?? 0);
      });

    var running = 0;
    final rows = <Widget>[];
    for (final e in ordered) {
      running += e.debit - e.credit;
      final bill = (e.refType == 'invoice' || e.refType == 'invoice_cancel') ? billsById[e.refId] : null;
      final String title;
      final String kind;
      if (isOpening(e)) {
        title = (e.note ?? '').toLowerCase().contains('adjustment') ? 'Opening balance adjustment' : 'Opening balance';
        kind = 'Opening';
      } else if (e.refType == 'invoice') {
        title = bill?.number ?? _cleanNote(e.note) ?? 'Sale';
        kind = 'Sale';
      } else if (e.refType == 'invoice_cancel') {
        title = '${bill?.number ?? _cleanNote(e.note) ?? 'Sale'} cancelled';
        kind = 'Cancelled';
      } else if (e.refType == 'payment') {
        title = _cleanNote(e.note) ?? 'Payment received';
        kind = 'Payment';
      } else if (e.refType == 'return') {
        title = _cleanNote(e.note) ?? 'Sales return';
        kind = 'Return';
      } else {
        title = _cleanNote(e.note) ?? 'Adjustment';
        kind = '';
      }
      rows.add(_StatementRow(
        title: title,
        subtitle: kind.isEmpty ? displayDate(e.date) : '$kind • ${displayDate(e.date)}',
        change: e.debit - e.credit,
        balance: running,
        onTap: bill?.id == null
            ? null
            : () => Navigator.of(context)
                .push(MaterialPageRoute(builder: (_) => InvoiceDetailScreen(invoiceId: bill!.id!)))
                .then((_) => _load()),
      ));
    }

    return [
      const Padding(
        padding: EdgeInsets.fromLTRB(4, 0, 4, 8),
        child: Row(children: [
          Expanded(child: Text('Oldest first', style: TextStyle(fontSize: 11.5, color: StitchColors.textSecondary))),
          Text('Balance', style: TextStyle(fontSize: 11.5, color: StitchColors.textSecondary)),
        ]),
      ),
      AppCard(
        padding: EdgeInsets.zero,
        child: Column(children: [
          for (var i = 0; i < rows.length; i++) ...[
            if (i > 0) const Divider(height: 1),
            rows[i],
          ],
        ]),
      ),
    ];
  }

  /// A ledger note without the customer's name ("Payment — Aarav Retail").
  String? _cleanNote(String? note) {
    var n = (note ?? '').trim();
    final name = customer?.name.trim() ?? '';
    if (name.isNotEmpty) {
      n = n.replaceAll(RegExp('\\s*[—-]\\s*${RegExp.escape(name)}\$'), '');
      n = n.replaceAll(RegExp('^${RegExp.escape(name)}\\s*[—-]\\s*'), '');
    }
    return n.isEmpty ? null : n;
  }

  /// Invoices Section
  List<Widget> _invoiceSection() {
    final inv = invoiceList;
    if (inv == null) {
      return const [
        Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator(strokeWidth: 2))),
      ];
    }
    if (inv.isEmpty) {
      return [
        AppEmptyState(
          icon: Icons.receipt_outlined,
          title: 'No invoices yet',
          subtitle: 'Create invoices to record official sales for this customer.',
          action: OutlinedButton(
            onPressed: () => Navigator.of(context)
                .push(MaterialPageRoute(builder: (_) => InvoiceBuilderScreen(customerId: widget.customerId)))
                .then((_) => _load()),
            child: const Text('New Sale'),
          ),
        ),
      ];
    }
    return inv
        .map((i) => Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: SimpleInvoiceRow(
                invoice: i,
                onTap: () => Navigator.of(context)
                    .push(MaterialPageRoute(builder: (_) => InvoiceDetailScreen(invoiceId: i.id!)))
                    .then((_) => _load()),
              ),
            ))
        .toList();
  }

  /// Estimates / Quotations Section (BillBook Style)
  List<Widget> _estimateSection() {
    final quotes = quotationList;
    if (quotes == null) {
      return const [
        Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator(strokeWidth: 2))),
      ];
    }
    if (quotes.isEmpty) {
      return [
        AppEmptyState(
          icon: Icons.request_quote_outlined,
          title: 'No quotations yet',
          subtitle: 'Create quotations to share draft pricing before invoicing.',
          action: FilledButton.icon(
            icon: const Icon(Icons.add, size: 16),
            label: const Text('Create Quotation'),
            onPressed: () => Navigator.of(context)
                .push(MaterialPageRoute(builder: (_) => QuotationBuilderScreen(customerId: widget.customerId)))
                .then((_) => _load()),
          ),
        ),
      ];
    }
    return quotes
        .map((q) => Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: SimpleQuotationRow(
                quotation: q,
                onTap: () => Navigator.of(context)
                    .push(MaterialPageRoute(builder: (_) => QuotationDetailScreen(quotationId: q.id!)))
                    .then((_) => _load()),
                onShare: () async {
                  final biz = await Repository.instance.getBusiness(context.read<Session>().businessId!);
                  if (biz != null) await shareQuotation(business: biz, quotation: q);
                },
                onConvert: q.status.toLowerCase() == 'converted'
                    ? null
                    : () async {
                        try {
                          final invId = await Repository.instance.convertQuotationToInvoice(q.id!);
                          if (!mounted) return;
                          showAppMessage(context, 'Quotation converted to Invoice ✓');
                          _load();
                          Navigator.of(context).push(
                            MaterialPageRoute(builder: (_) => InvoiceDetailScreen(invoiceId: invId)),
                          );
                        } catch (e) {
                          if (mounted && showIfQuotaError(context, e)) { return; }
                          if (mounted) showAppMessage(context, 'Convert failed: $e', error: true);
                        }
                      },
              ),
            ))
        .toList();
  }

  Widget _labelValue(String label, String value, Color color) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: const TextStyle(fontSize: 11, color: StitchColors.textSecondary)),
          const SizedBox(height: 2),
          Text(value, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: color)),
        ],
      );
}

class RowString {
  RowString(this.items);
  final List<String?> items;
  String join(String sep) => items.where((e) => e != null && e.isNotEmpty).join(sep);
}
/// One row of the customer statement: what happened, the amount it changed
/// the balance by, and the balance after it.
class _StatementRow extends StatelessWidget {
  const _StatementRow({
    required this.title,
    required this.subtitle,
    required this.change,
    required this.balance,
    this.onTap,
  });

  final String title;
  final String subtitle;
  /// + = customer owes more (sale), - = owes less (payment, return).
  final int change;
  final int balance;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final owesMore = change > 0;
    final color = change == 0
        ? StitchColors.textSecondary
        : (owesMore ? StitchColors.warning : StitchColors.success);
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
        child: Row(children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Flexible(
                  child: Text(title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
                ),
                if (onTap != null) ...[
                  const SizedBox(width: 2),
                  const Icon(Icons.chevron_right_rounded, size: 16, color: StitchColors.textSecondary),
                ],
              ]),
              const SizedBox(height: 2),
              Text(subtitle, style: const TextStyle(fontSize: 11.5, color: StitchColors.textSecondary)),
            ]),
          ),
          const SizedBox(width: 8),
          Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
            Text(
              change == 0 ? '—' : '${owesMore ? '+' : '−'}${formatPaise(change.abs())}',
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: color),
            ),
            const SizedBox(height: 2),
            Text(
              formatPaise(balance),
              style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: StitchColors.textPrimary),
            ),
          ]),
        ]),
      ),
    );
  }
}
