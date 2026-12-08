import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../../data/app_database.dart';
import '../../data/repositories.dart';

class TallyExportFilter {
  final DateTime? startDate;
  final DateTime? endDate;
  final bool includeSales;
  final bool includePurchases;
  final bool includeReceipts;
  final bool includePayments;
  final bool includeMasters;

  const TallyExportFilter({
    this.startDate,
    this.endDate,
    this.includeSales = true,
    this.includePurchases = true,
    this.includeReceipts = true,
    this.includePayments = true,
    this.includeMasters = true,
  });
}

class TallyExportSummary {
  final int salesCount;
  final int purchaseCount;
  final int receiptCount;
  final int paymentCount;
  final int ledgerCount;
  final int totalVouchers;
  /// Transactions file (import second).
  final String xml;
  final File file;
  /// Ledgers file (import first).
  final String mastersXml;
  final File mastersFile;

  const TallyExportSummary({
    required this.salesCount,
    required this.purchaseCount,
    required this.receiptCount,
    required this.paymentCount,
    required this.ledgerCount,
    required this.totalVouchers,
    required this.xml,
    required this.file,
    this.mastersXml = '',
    required this.mastersFile,
  });
}

class TallyExportService {
  TallyExportService._();
  static final TallyExportService instance = TallyExportService._();

  /// Escapes special XML characters
  static String xmlEscape(String input) {
    return input
        .replaceAll('&', '&amp;')
        .replaceAll('<', '&lt;')
        .replaceAll('>', '&gt;')
        .replaceAll('"', '&quot;')
        .replaceAll("'", '&apos;');
  }

  /// Formats ISO date 'YYYY-MM-DD' into Tally 'YYYYMMDD'
  static String formatTallyDate(String isoDate) {
    if (isoDate.isEmpty) return '';
    final cleaned = isoDate.split('T').first.replaceAll('-', '').trim();
    if (cleaned.length >= 8) {
      return cleaned.substring(0, 8);
    }
    return cleaned;
  }

  /// Converts paise to 2-decimal string
  static String formatRupees(int paise) {
    final abs = paise.abs();
    final d = abs / 100.0;
    return d.toStringAsFixed(2);
  }

  /// Generates the complete Tally Prime XML envelope and saves it to a file
  Future<TallyExportSummary> exportTallyXml({
    required int businessId,
    TallyExportFilter filter = const TallyExportFilter(),
    Directory? outputDir,
  }) async {
    final repo = Repository.instance;
    final business = await repo.getBusiness(businessId);
    final companyName = business?.name ?? 'Billket Company';
    final homeState = (business?.state ?? '').trim().toLowerCase();
    bool inRange(String d) => _isDateInRange(d, filter.startDate, filter.endDate);

    // ---- Ledger names. Tally needs every ledger a voucher uses to exist,
    // and a name can belong to only one ledger.
    final ledgers = <String, _Ledger>{};
    String addLedger(String name, String parent, {String? gstin, String? state, String? dutyHead}) {
      var n = name.trim().isEmpty ? parent : name.trim();
      final existing = ledgers[n.toLowerCase()];
      if (existing != null && existing.parent != parent) {
        n = '$n ($parent)'; // same name used by a customer and a supplier
      }
      ledgers.putIfAbsent(n.toLowerCase(), () => _Ledger(n, parent, gstin: gstin, state: state, dutyHead: dutyHead));
      return ledgers[n.toLowerCase()]!.name;
    }

    const sales = 'Sales Account', purchase = 'Purchase Account', cash = 'Cash', bank = 'Bank Account', roundOff = 'Round Off';
    for (final (name, parent) in const [
      (sales, 'Sales Accounts'),
      (purchase, 'Purchase Accounts'),
      (roundOff, 'Indirect Expenses'),
      (cash, 'Cash-in-Hand'),
      (bank, 'Bank Accounts'),
    ]) {
      addLedger(name, parent);
    }
    addLedger('CGST', 'Duties & Taxes', dutyHead: 'Central Tax');
    addLedger('SGST', 'Duties & Taxes', dutyHead: 'State Tax');
    addLedger('IGST', 'Duties & Taxes', dutyHead: 'Integrated Tax');

    final customers = await repo.customers(businessId, includeInactive: true);
    final suppliers = await repo.suppliers(businessId, includeInactive: true);
    final customerLedger = <String, String>{};
    final supplierLedger = <String, String>{};
    for (final c in customers) {
      customerLedger[c.name.trim().toLowerCase()] = addLedger(c.name, 'Sundry Debtors', gstin: c.gstin, state: c.state);
    }
    for (final s in suppliers) {
      supplierLedger[s.name.trim().toLowerCase()] = addLedger(s.name, 'Sundry Creditors', gstin: s.gstin, state: s.state);
    }
    String customerName(String? n) => customerLedger[(n ?? '').trim().toLowerCase()] ??
        addLedger((n ?? '').trim().isEmpty ? 'Cash Customer' : n!, 'Sundry Debtors');
    String supplierName(String? n) => supplierLedger[(n ?? '').trim().toLowerCase()] ??
        addLedger((n ?? '').trim().isEmpty ? 'Cash Supplier' : n!, 'Sundry Creditors');
    String moneyLedger(String? mode) => (mode ?? 'cash').toLowerCase().contains('cash') ? cash : bank;

    // ---- Vouchers (accounting mode: ledger lines only, always balanced).
    final vouchers = StringBuffer();
    var salesCount = 0, purchaseCount = 0, receiptCount = 0, paymentCount = 0, noteCount = 0;

    // Debit = ISDEEMEDPOSITIVE Yes with a negative amount; credit = No, positive.
    void voucher(String type, String date, String number, String party, String narration,
        List<(String ledger, int paise)> lines, {String? billRef, String billType = 'New Ref'}) {
      final total = lines.fold<int>(0, (a, l) => a + l.$2);
      assert(total == 0, 'unbalanced $type $number');
      vouchers
        ..writeln('        <TALLYMESSAGE xmlns:UDF="TallyUDF">')
        ..writeln('          <VOUCHER VCHTYPE="${xmlEscape(type)}" ACTION="Create" OBJVIEW="Accounting Voucher View">')
        ..writeln('            <DATE>${formatTallyDate(date)}</DATE>')
        ..writeln('            <VOUCHERTYPENAME>${xmlEscape(type)}</VOUCHERTYPENAME>')
        ..writeln('            <VOUCHERNUMBER>${xmlEscape(number)}</VOUCHERNUMBER>')
        ..writeln('            <REFERENCE>${xmlEscape(number)}</REFERENCE>')
        ..writeln('            <PARTYLEDGERNAME>${xmlEscape(party)}</PARTYLEDGERNAME>')
        ..writeln('            <PERSISTEDVIEW>Accounting Voucher View</PERSISTEDVIEW>')
        ..writeln('            <NARRATION>${xmlEscape(narration)}</NARRATION>');
      for (final (ledger, paise) in lines) {
        if (paise == 0) continue;
        final debit = paise < 0;
        vouchers
          ..writeln('            <ALLLEDGERENTRIES.LIST>')
          ..writeln('              <LEDGERNAME>${xmlEscape(ledger)}</LEDGERNAME>')
          ..writeln('              <ISDEEMEDPOSITIVE>${debit ? 'Yes' : 'No'}</ISDEEMEDPOSITIVE>')
          ..writeln('              <AMOUNT>${debit ? '-' : ''}${formatRupees(paise)}</AMOUNT>');
        if (ledger == party && billRef != null && billRef.isNotEmpty) {
          vouchers
            ..writeln('              <BILLALLOCATIONS.LIST>')
            ..writeln('                <NAME>${xmlEscape(billRef)}</NAME>')
            ..writeln('                <BILLTYPE>$billType</BILLTYPE>')
            ..writeln('                <AMOUNT>${debit ? '-' : ''}${formatRupees(paise)}</AMOUNT>')
            ..writeln('              </BILLALLOCATIONS.LIST>');
        }
        vouchers.writeln('            </ALLLEDGERENTRIES.LIST>');
      }
      vouchers
        ..writeln('          </VOUCHER>')
        ..writeln('        </TALLYMESSAGE>');
    }

    // Puts any rounding difference into Round Off so every voucher balances.
    List<(String, int)> balanced(List<(String, int)> lines) {
      final diff = lines.fold<int>(0, (a, l) => a + l.$2);
      return diff == 0 ? lines : [...lines, (roundOff, -diff)];
    }

    // Sales invoices (cancelled bills are not sales and are left out).
    if (filter.includeSales) {
      for (final head in await repo.invoices(businessId)) {
        if (!inRange(head.date) || head.status.trim().toLowerCase() == 'cancelled') continue;
        final inv = await repo.invoice(businessId, head.id!) ?? head;
        final party = customerName(inv.customerName);
        voucher('Sales', inv.date, inv.number, party, 'Tax Invoice ${inv.number}', balanced([
          (party, -inv.total),
          (sales, inv.taxable),
          ('CGST', inv.cgst),
          ('SGST', inv.sgst),
          ('IGST', inv.igst),
        ]), billRef: inv.number);
        salesCount++;
      }

      // Credit notes (sales returns).
      for (final r in await repo.returns(businessId)) {
        if (r.partyType != 'customer' || !inRange(r.date) || r.status.toLowerCase() == 'cancelled') continue;
        final party = customerName(r.partyName);
        final inter = await _isInterReturn(businessId, r.invoiceId);
        voucher('Credit Note', r.date, r.number, party, 'Sales return ${r.number}${r.reason == null ? '' : ' - ${r.reason}'}', balanced([
          (party, r.total),
          (sales, -r.taxable),
          if (inter) ('IGST', -r.tax) else ...[('CGST', -(r.tax ~/ 2)), ('SGST', -(r.tax - r.tax ~/ 2))],
        ]), billRef: r.number);
        noteCount++;
      }
    }

    // Purchases: tax from the purchase lines (input tax credit), split by state.
    final allExpenses = await repo.expenses(businessId);
    if (filter.includePurchases) {
      for (final p in allExpenses.where((e) => e.category == 'Purchase' && inRange(e.date))) {
        final party = supplierName(p.vendor);
        final tax = await _purchaseTax(p.id);
        final sup = suppliers.where((s) => s.name.trim().toLowerCase() == (p.vendor ?? '').trim().toLowerCase()).firstOrNull;
        final supState = (sup?.state ?? '').trim().toLowerCase();
        final inter = supState.isNotEmpty && homeState.isNotEmpty && supState != homeState;
        final number = 'PUR-${p.id}';
        voucher('Purchase', p.date, number, party, 'Purchase bill $number${p.description == null ? '' : ' - ${_plain(p.description!)}'}', balanced([
          (party, p.amount),
          (purchase, -(p.amount - tax)),
          if (inter) ('IGST', -tax) else ...[('CGST', -(tax ~/ 2)), ('SGST', -(tax - tax ~/ 2))],
        ]), billRef: number);
        purchaseCount++;
      }
    }

    // Money in and out.
    for (final pay in await repo.payments(businessId)) {
      if (!inRange(pay.date)) continue;
      final money = moneyLedger(pay.mode);
      final ref = pay.invoiceNumber;
      if (pay.partyType == 'customer') {
        if (!filter.includeReceipts) continue;
        final party = customerName(pay.partyName);
        voucher('Receipt', pay.date, pay.reference?.isNotEmpty == true ? pay.reference! : 'RCPT-${pay.id}', party,
            'Received from ${pay.partyName ?? party}${pay.notes == null ? '' : ' - ${pay.notes}'}',
            [(money, -pay.amount), (party, pay.amount)],
            billRef: ref, billType: ref == null || ref.isEmpty ? 'On Account' : 'Agst Ref');
        receiptCount++;
      } else {
        if (!filter.includePayments) continue;
        final party = supplierName(pay.partyName);
        voucher('Payment', pay.date, pay.reference?.isNotEmpty == true ? pay.reference! : 'PAY-${pay.id}', party,
            'Paid to ${pay.partyName ?? party}${pay.notes == null ? '' : ' - ${pay.notes}'}',
            [(party, -pay.amount), (money, pay.amount)],
            billRef: ref, billType: ref == null || ref.isEmpty ? 'On Account' : 'Agst Ref');
        paymentCount++;
      }
    }

    if (filter.includePayments) {
      for (final e in allExpenses.where((e) => e.category != 'Purchase' && inRange(e.date))) {
        final ledger = addLedger(e.category.isEmpty ? 'General Expenses' : e.category, 'Indirect Expenses');
        voucher('Payment', e.date, 'EXP-${e.id}', ledger, 'Expense: ${_plain(e.description ?? ledger)}',
            [(ledger, -e.amount), (moneyLedger(e.mode), e.amount)]);
        paymentCount++;
      }
    }

    // ---- Masters file.
    final masters = StringBuffer();
    if (filter.includeMasters) {
      for (final l in ledgers.values) {
        masters
          ..writeln('        <TALLYMESSAGE xmlns:UDF="TallyUDF">')
          ..writeln('          <LEDGER NAME="${xmlEscape(l.name)}" ACTION="Create">')
          ..writeln('            <NAME.LIST><NAME>${xmlEscape(l.name)}</NAME></NAME.LIST>')
          ..writeln('            <PARENT>${xmlEscape(l.parent)}</PARENT>')
          ..writeln('            <ISBILLWISEON>${l.parent.startsWith('Sundry') ? 'Yes' : 'No'}</ISBILLWISEON>');
        if (l.dutyHead != null) {
          masters
            ..writeln('            <TAXTYPE>GST</TAXTYPE>')
            ..writeln('            <GSTDUTYHEAD>${l.dutyHead}</GSTDUTYHEAD>');
        }
        if (l.parent.startsWith('Sundry')) {
          final gstin = (l.gstin ?? '').trim().toUpperCase();
          masters.writeln('            <COUNTRYNAME>India</COUNTRYNAME>');
          if ((l.state ?? '').trim().isNotEmpty) masters.writeln('            <LEDSTATENAME>${xmlEscape(l.state!.trim())}</LEDSTATENAME>');
          masters.writeln('            <GSTREGISTRATIONTYPE>${gstin.length == 15 ? 'Regular' : 'Unregistered/Consumer'}</GSTREGISTRATIONTYPE>');
          if (gstin.length == 15) masters.writeln('            <PARTYGSTIN>${xmlEscape(gstin)}</PARTYGSTIN>');
        }
        masters
          ..writeln('          </LEDGER>')
          ..writeln('        </TALLYMESSAGE>');
      }
    }

    String envelope(String report, String body) => '''<?xml version="1.0" encoding="UTF-8"?>
<ENVELOPE>
  <HEADER>
    <TALLYREQUEST>Import Data</TALLYREQUEST>
  </HEADER>
  <BODY>
    <IMPORTDATA>
      <REQUESTDESC>
        <REPORTNAME>$report</REPORTNAME>
        <STATICVARIABLES>
          <SVCURRENTCOMPANY>${xmlEscape(companyName)}</SVCURRENTCOMPANY>
        </STATICVARIABLES>
      </REQUESTDESC>
      <REQUESTDATA>
$body      </REQUESTDATA>
    </IMPORTDATA>
  </BODY>
</ENVELOPE>
''';

    final mastersXml = envelope('All Masters', masters.toString());
    final vouchersXml = envelope('Vouchers', vouchers.toString());

    final dir = outputDir ?? await getTemporaryDirectory();
    final safeName = companyName.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
    final stamp = DateTime.now().toIso8601String().substring(0, 10);
    final mastersFile = File('${dir.path}/tally_${safeName}_${stamp}_1_masters.xml');
    final file = File('${dir.path}/tally_${safeName}_${stamp}_2_transactions.xml');
    await mastersFile.writeAsString(mastersXml, flush: true);
    await file.writeAsString(vouchersXml, flush: true);

    return TallyExportSummary(
      salesCount: salesCount + noteCount,
      purchaseCount: purchaseCount,
      receiptCount: receiptCount,
      paymentCount: paymentCount,
      ledgerCount: filter.includeMasters ? ledgers.length : 0,
      totalVouchers: salesCount + noteCount + purchaseCount + receiptCount + paymentCount,
      xml: vouchersXml,
      mastersXml: mastersXml,
      file: file,
      mastersFile: mastersFile,
    );
  }

  /// Total GST on a purchase bill, from its lines.
  static Future<int> _purchaseTax(int? purchaseId) async {
    if (purchaseId == null) return 0;
    final db = await AppDatabase.instance.database;
    final r = await db.rawQuery('SELECT COALESCE(SUM(tax), 0) AS t FROM purchase_items WHERE purchase_id = ?', [purchaseId]);
    return (r.first['t'] as num?)?.toInt() ?? 0;
  }

  /// Whether a credit note's original bill was inter-state (IGST).
  static Future<bool> _isInterReturn(int businessId, int? invoiceId) async {
    if (invoiceId == null) return false;
    final db = await AppDatabase.instance.database;
    final r = await db.query('invoices', columns: ['igst', 'gst_type'], where: 'business_id = ? AND id = ?', whereArgs: [businessId, invoiceId], limit: 1);
    if (r.isEmpty) return false;
    return ((r.first['igst'] as num?)?.toInt() ?? 0) > 0 || r.first['gst_type'] == 'inter';
  }

  /// Purchase descriptions can carry hidden item data; keep the readable part.
  static String _plain(String s) => s.replaceAll(RegExp(r'<!--.*?-->', dotAll: true), '').trim();

  static bool _isDateInRange(String dateStr, DateTime? start, DateTime? end) {
    if (start == null && end == null) return true;
    try {
      final date = DateTime.parse(dateStr.split('T').first);
      if (start != null) {
        final startDay = DateTime(start.year, start.month, start.day);
        if (date.isBefore(startDay)) return false;
      }
      if (end != null) {
        final endDay = DateTime(end.year, end.month, end.day, 23, 59, 59);
        if (date.isAfter(endDay)) return false;
      }
      return true;
    } catch (_) {
      return true;
    }
  }
}

class _Ledger {
  _Ledger(this.name, this.parent, {this.gstin, this.state, this.dutyHead});
  final String name;
  final String parent;
  final String? gstin;
  final String? state;
  final String? dutyHead;
}
