import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/error_reporter.dart';
import '../../core/models.dart';
import '../../core/money.dart';
import '../../core/session.dart';
import '../../data/app_database.dart';
import '../../data/repositories.dart';
import '../../theme/stitch_theme.dart';

/// Day Book: every transaction of one day (bills, credit notes, purchases,
/// payments in and out, expenses), one row each, with the day's totals.
/// Cancelled entries stay listed (struck through) but are not counted.
class DayBookScreen extends StatefulWidget {
  const DayBookScreen({super.key});

  @override
  State<DayBookScreen> createState() => _DayBookScreenState();
}

class _DayBookScreenState extends State<DayBookScreen> {
  DateTime _day = DateTime.now();
  List<TransactionRecord>? _rows;
  int _moneyIn = 0;
  int _moneyOut = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  String get _iso =>
      '${_day.year}-${_day.month.toString().padLeft(2, '0')}-${_day.day.toString().padLeft(2, '0')}';

  Future<void> _load() async {
    final bizId = context.read<Session>().businessId;
    if (bizId == null) return;
    setState(() => _rows = null);
    try {
      final rows = await Repository.instance.recentTransactions(bizId, limit: null, fromDate: _iso, toDate: _iso);
      // Cash and bank movement of the day, from the books (transfers between
      // your own cash and bank accounts are not money in or out).
      final db = await AppDatabase.instance.database;
      final m = await db.rawQuery('''
        SELECT COALESCE(SUM(debit), 0) AS din, COALESCE(SUM(credit), 0) AS dout FROM ledger
        WHERE business_id = ? AND date = ?
          AND (account = 'cash' OR account = 'bank' OR account LIKE 'bank:%')
          AND NOT (COALESCE(note, '') LIKE 'Transfer %')
      ''', [bizId, _iso]);
      if (!mounted) return;
      setState(() {
        _rows = rows;
        _moneyIn = (m.first['din'] as num?)?.toInt() ?? 0;
        _moneyOut = (m.first['dout'] as num?)?.toInt() ?? 0;
      });
    } catch (e, st) {
      ErrorReporter.report(e, stack: st, where: 'Day Book', message: 'Could not load the Day Book: $e', show: true);
      if (mounted) setState(() => _rows = const []);
    }
  }

  void _shift(int days) {
    final next = _day.add(Duration(days: days));
    if (next.isAfter(DateTime.now())) return;
    _day = next;
    _load();
  }

  Future<void> _pick() async {
    final d = await showDatePicker(
      context: context,
      initialDate: _day,
      firstDate: DateTime(2015),
      lastDate: DateTime.now(),
    );
    if (d == null) return;
    _day = d;
    _load();
  }

  bool _cancelled(TransactionRecord r) => r.status.toLowerCase() == 'cancelled';

  int _sum(Iterable<TransactionType> types) => (_rows ?? const <TransactionRecord>[])
      .where((r) => types.contains(r.type) && !_cancelled(r))
      .fold(0, (a, r) => a + r.amount);

  @override
  Widget build(BuildContext context) {
    final rows = _rows;
    final today = DateUtils.isSameDay(_day, DateTime.now());
    const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    const days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
    final label = '${days[_day.weekday - 1]}, ${_day.day} ${months[_day.month - 1]} ${_day.year}';

    return Scaffold(
      backgroundColor: const Color(0xFFF8FAFC),
      appBar: AppBar(title: const Text('Day Book', style: TextStyle(fontWeight: FontWeight.w800))),
      body: RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
          children: [
            // Day selector
            Container(
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: const Color(0xFFE2E8F0)),
              ),
              child: Row(children: [
                IconButton(onPressed: () => _shift(-1), icon: const Icon(Icons.chevron_left_rounded), tooltip: 'Previous day'),
                Expanded(
                  child: InkWell(
                    onTap: _pick,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                        const Icon(Icons.calendar_month_rounded, size: 18, color: StitchColors.primary),
                        const SizedBox(width: 8),
                        Text(today ? 'Today · $label' : label,
                            style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14)),
                      ]),
                    ),
                  ),
                ),
                IconButton(
                  onPressed: today ? null : () => _shift(1),
                  icon: const Icon(Icons.chevron_right_rounded),
                  tooltip: 'Next day',
                ),
              ]),
            ),
            const SizedBox(height: 12),
            // Day totals
            Row(children: [
              _Tile('Money in', _moneyIn, const Color(0xFF059669)),
              const SizedBox(width: 8),
              _Tile('Money out', _moneyOut, const Color(0xFFDC2626)),
            ]),
            const SizedBox(height: 8),
            Row(children: [
              _Tile('Sales', _sum([TransactionType.sale]), StitchColors.primary, small: true),
              const SizedBox(width: 8),
              _Tile('Purchases', _sum([TransactionType.purchase]), const Color(0xFF7C3AED), small: true),
              const SizedBox(width: 8),
              _Tile('Expenses', _sum([TransactionType.expense]), const Color(0xFFD97706), small: true),
            ]),
            const SizedBox(height: 16),
            Text(rows == null ? 'Transactions' : 'Transactions (${rows.length})',
                style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
            const SizedBox(height: 8),
            if (rows == null)
              const Padding(padding: EdgeInsets.all(32), child: Center(child: CircularProgressIndicator()))
            else if (rows.isEmpty)
              Container(
                padding: const EdgeInsets.all(28),
                decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(14)),
                child: const Column(children: [
                  Icon(Icons.event_note_rounded, size: 40, color: Color(0xFF94A3B8)),
                  SizedBox(height: 8),
                  Text('No transactions on this day', style: TextStyle(color: Color(0xFF64748B))),
                ]),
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
                    if (i > 0) const Divider(height: 1, indent: 60, color: Color(0xFFF1F5F9)),
                    _Row(rows[i], cancelled: _cancelled(rows[i])),
                  ],
                ]),
              ),
          ],
        ),
      ),
    );
  }
}

class _Tile extends StatelessWidget {
  const _Tile(this.label, this.paise, this.color, {this.small = false});
  final String label;
  final int paise;
  final Color color;
  final bool small;

  @override
  Widget build(BuildContext context) => Expanded(
        child: Container(
          padding: EdgeInsets.all(small ? 10 : 14),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: const Color(0xFFE2E8F0)),
          ),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(label, style: const TextStyle(fontSize: 11.5, color: Color(0xFF64748B), fontWeight: FontWeight.w600)),
            const SizedBox(height: 4),
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text(formatPaise(paise),
                  style: TextStyle(fontSize: small ? 14 : 18, fontWeight: FontWeight.w800, color: color)),
            ),
          ]),
        ),
      );
}

class _Row extends StatelessWidget {
  const _Row(this.r, {required this.cancelled});
  final TransactionRecord r;
  final bool cancelled;

  (IconData, Color) get _look => switch (r.type) {
        TransactionType.sale => (Icons.receipt_long_rounded, StitchColors.primary),
        TransactionType.saleReturn => (Icons.assignment_return_rounded, const Color(0xFFDC2626)),
        TransactionType.purchase => (Icons.shopping_cart_rounded, const Color(0xFF7C3AED)),
        TransactionType.purchaseReturn => (Icons.assignment_return_outlined, const Color(0xFF7C3AED)),
        TransactionType.paymentIn => (Icons.south_west_rounded, const Color(0xFF059669)),
        TransactionType.paymentOut => (Icons.north_east_rounded, const Color(0xFFDC2626)),
        TransactionType.expense => (Icons.payments_rounded, const Color(0xFFD97706)),
        _ => (Icons.description_rounded, const Color(0xFF64748B)),
      };

  @override
  Widget build(BuildContext context) {
    final (icon, color) = _look;
    final party = (r.partyName ?? '').trim();
    final strike = cancelled ? TextDecoration.lineThrough : null;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      child: Row(children: [
        Container(
          width: 36,
          height: 36,
          decoration: BoxDecoration(color: color.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(10)),
          child: Icon(icon, size: 19, color: color),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(party.isEmpty ? r.typeLabel : party,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14, decoration: strike)),
            const SizedBox(height: 2),
            Text(
              [r.typeLabel, if (r.number.isNotEmpty) r.number, if ((r.paymentMode ?? '').isNotEmpty) r.paymentMode!]
                  .join(' · '),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 12, color: Color(0xFF64748B)),
            ),
          ]),
        ),
        const SizedBox(width: 8),
        Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
          Text(formatPaise(r.amount),
              style: TextStyle(fontWeight: FontWeight.w800, fontSize: 14, color: cancelled ? const Color(0xFF94A3B8) : color, decoration: strike)),
          if (cancelled)
            const Text('Cancelled', style: TextStyle(fontSize: 11, color: Color(0xFFDC2626), fontWeight: FontWeight.w600)),
        ]),
      ]),
    );
  }
}
