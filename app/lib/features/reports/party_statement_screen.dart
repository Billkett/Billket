import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/error_reporter.dart';
import '../../core/gst_reports_service.dart';
import '../../core/models.dart';
import '../../core/money.dart';
import '../../core/session.dart';
import '../../data/repositories.dart';
import '../../theme/stitch_theme.dart';

/// Party statement (account ledger) for one customer or supplier:
/// opening balance, every entry in the period with a running balance, and the
/// closing balance. Customer: balance > 0 = they owe you. Supplier: balance
/// > 0 = you owe them.
class PartyStatementScreen extends StatefulWidget {
  const PartyStatementScreen({super.key, required this.partyType, required this.partyId, required this.partyName});

  final String partyType; // 'customer' | 'supplier'
  final int partyId;
  final String partyName;

  @override
  State<PartyStatementScreen> createState() => _PartyStatementScreenState();
}

enum _Range { thisMonth, lastMonth, thisFy, all }

class _PartyStatementScreenState extends State<PartyStatementScreen> {
  List<LedgerEntry>? _all;
  _Range _range = _Range.thisFy;

  bool get _isCustomer => widget.partyType == 'customer';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final bizId = context.read<Session>().businessId;
    if (bizId == null) return;
    try {
      final rows = await Repository.instance.partyLedger(bizId, widget.partyType, widget.partyId);
      if (mounted) setState(() => _all = rows);
    } catch (e, st) {
      ErrorReporter.report(e, stack: st, where: 'Party statement', message: 'Could not load the statement: $e', show: true);
      if (mounted) setState(() => _all = const []);
    }
  }

  (String?, String?) get _bounds {
    final now = DateTime.now();
    String iso(DateTime d) => '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
    switch (_range) {
      case _Range.thisMonth:
        return (iso(DateTime(now.year, now.month, 1)), iso(now));
      case _Range.lastMonth:
        return (iso(DateTime(now.year, now.month - 1, 1)), iso(DateTime(now.year, now.month, 0)));
      case _Range.thisFy:
        final start = now.month >= 4 ? DateTime(now.year, 4, 1) : DateTime(now.year - 1, 4, 1);
        return (iso(start), iso(now));
      case _Range.all:
        return (null, null);
    }
  }

  /// + means the normal direction for this party (owed to you / by you).
  int _signed(LedgerEntry e) => _isCustomer ? e.debit - e.credit : e.credit - e.debit;

  String _describe(LedgerEntry e) {
    final note = (e.note ?? '').trim();
    if (note.isNotEmpty) return note;
    return switch (e.refType) {
      'invoice' => 'Sale bill',
      'payment' => _isCustomer ? 'Payment received' : 'Payment made',
      'return' => _isCustomer ? 'Sales return (credit note)' : 'Purchase return (debit note)',
      'purchase' => 'Purchase bill',
      'opening' => 'Opening balance',
      _ => 'Entry',
    };
  }

  String _date(String iso) {
    final p = iso.split('T').first.split('-');
    return p.length == 3 ? '${p[2]}-${p[1]}-${p[0]}' : iso;
  }

  Future<void> _share(int opening, List<(LedgerEntry, int)> rows, int closing) async {
    final dr = _isCustomer ? 'Debit (bill)' : 'Debit (paid)';
    final cr = _isCustomer ? 'Credit (received)' : 'Credit (bill)';
    String rs(int p) => (p / 100).toStringAsFixed(2);
    final csv = StringBuffer()
      ..writeln('Statement of account,"${widget.partyName.replaceAll('"', "'")}"')
      ..writeln('Date,Particulars,$dr,$cr,Balance')
      ..writeln(',Opening balance,,,${rs(opening)}');
    for (final (e, bal) in rows) {
      csv.writeln('${_date(e.date)},"${_describe(e).replaceAll('"', "'")}",${e.debit > 0 ? rs(e.debit) : ''},${e.credit > 0 ? rs(e.credit) : ''},${rs(bal)}');
    }
    csv.writeln(',Closing balance,,,${rs(closing)}');
    await GstReportsService.shareCsvFile(csv.toString(),
        filename: 'Statement_${widget.partyName.replaceAll(RegExp(r'[^A-Za-z0-9]+'), '_')}.csv',
        subject: 'Statement of account - ${widget.partyName}');
  }

  @override
  Widget build(BuildContext context) {
    final all = _all;
    final (from, to) = _bounds;
    var opening = 0;
    final rows = <(LedgerEntry, int)>[];
    if (all != null) {
      for (final e in all) {
        final d = e.date.split('T').first;
        if (from != null && d.compareTo(from) < 0) {
          opening += _signed(e);
        }
      }
      var bal = opening;
      for (final e in all) {
        final d = e.date.split('T').first;
        if (from != null && d.compareTo(from) < 0) continue;
        if (to != null && d.compareTo(to) > 0) continue;
        bal += _signed(e);
        rows.add((e, bal));
      }
    }
    final closing = rows.isEmpty ? opening : rows.last.$2;
    final totalDr = rows.fold<int>(0, (a, r) => a + r.$1.debit);
    final totalCr = rows.fold<int>(0, (a, r) => a + r.$1.credit);
    String balWord(int b) => b == 0
        ? 'Settled'
        : _isCustomer
            ? (b > 0 ? 'To collect' : 'Advance received')
            : (b > 0 ? 'To pay' : 'Advance paid');

    return Scaffold(
      backgroundColor: const Color(0xFFF8FAFC),
      appBar: AppBar(
        title: Text(widget.partyName, style: const TextStyle(fontWeight: FontWeight.w800)),
        actions: [
          IconButton(
            tooltip: 'Share statement (CSV file)',
            icon: const Icon(Icons.ios_share_rounded),
            onPressed: all == null ? null : () => _share(opening, rows, closing),
          ),
        ],
      ),
      body: all == null
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
              children: [
                Wrap(spacing: 8, children: [
                  for (final (r, label) in const [
                    (_Range.thisMonth, 'This month'),
                    (_Range.lastMonth, 'Last month'),
                    (_Range.thisFy, 'This FY'),
                    (_Range.all, 'All time'),
                  ])
                    ChoiceChip(
                      label: Text(label),
                      selected: _range == r,
                      onSelected: (_) => setState(() => _range = r),
                    ),
                ]),
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: const Color(0xFFE2E8F0)),
                  ),
                  child: Column(children: [
                    _kv('Opening balance', opening, balWord(opening)),
                    const Divider(height: 18),
                    _kv(_isCustomer ? 'Bills (debit)' : 'Paid (debit)', totalDr, null),
                    _kv(_isCustomer ? 'Received (credit)' : 'Bills (credit)', totalCr, null),
                    const Divider(height: 18),
                    _kv('Closing balance', closing, balWord(closing), bold: true),
                  ]),
                ),
                const SizedBox(height: 16),
                Text('Entries (${rows.length})', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
                const SizedBox(height: 8),
                if (rows.isEmpty)
                  const Padding(
                    padding: EdgeInsets.all(24),
                    child: Center(child: Text('No entries in this period', style: TextStyle(color: Color(0xFF64748B)))),
                  )
                else
                  Container(
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: const Color(0xFFE2E8F0)),
                    ),
                    child: Column(children: [
                      for (var i = 0; i < rows.length; i++) ...[
                        if (i > 0) const Divider(height: 1, color: Color(0xFFF1F5F9)),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                          child: Row(children: [
                            Expanded(
                              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                Text(_describe(rows[i].$1),
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5)),
                                const SizedBox(height: 2),
                                Text(_date(rows[i].$1.date), style: const TextStyle(fontSize: 12, color: Color(0xFF64748B))),
                              ]),
                            ),
                            Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                              Text(
                                rows[i].$1.debit > 0 ? 'Dr ${formatPaise(rows[i].$1.debit)}' : 'Cr ${formatPaise(rows[i].$1.credit)}',
                                style: TextStyle(
                                  fontWeight: FontWeight.w800,
                                  fontSize: 14,
                                  color: rows[i].$1.debit > 0 ? const Color(0xFFDC2626) : const Color(0xFF059669),
                                ),
                              ),
                              Text('Bal ${formatPaise(rows[i].$2)}', style: const TextStyle(fontSize: 12, color: Color(0xFF64748B))),
                            ]),
                          ]),
                        ),
                      ],
                    ]),
                  ),
              ],
            ),
    );
  }

  Widget _kv(String k, int paise, String? hint, {bool bold = false}) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(children: [
          Expanded(child: Text(k, style: TextStyle(fontSize: 13.5, fontWeight: bold ? FontWeight.w800 : FontWeight.w500))),
          if (hint != null) Text('$hint  ', style: const TextStyle(fontSize: 11.5, color: Color(0xFF64748B))),
          Text(formatPaise(paise.abs()),
              style: TextStyle(fontSize: bold ? 16 : 14, fontWeight: FontWeight.w800, color: StitchColors.textPrimary)),
        ]),
      );
}
