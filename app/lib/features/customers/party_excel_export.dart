import 'dart:typed_data';

import 'package:excel/excel.dart' as xl;
import 'package:flutter/material.dart';

import '../../core/error_reporter.dart';
import '../../core/gst_reports_service.dart';
import '../../core/models.dart';
import '../../theme/stitch_theme.dart';
import '../../utils/widgets.dart';

/// One row of the party list export: the party and its current balance
/// (customers: + to receive, − advance; suppliers: + we owe, − advance paid).
typedef PartyExportRow = ({Customer? customer, Supplier? supplier, int balance});

const _headers = [
  'Name', 'Phone', 'WhatsApp', 'Email', 'GSTIN', 'PAN', 'Address', 'City', 'State', 'PIN',
  'Opening balance (₹)', 'Credit limit (₹)', 'Balance (₹)', 'Balance status', 'Group', 'Notes',
];

double _rupees(int paise) => paise / 100.0;

/// The party list as an .xlsx file: one sheet, a header row, one row per party.
Uint8List buildPartyListExcel({required bool customers, required List<PartyExportRow> rows}) {
  final book = xl.Excel.createExcel();
  final sheetName = customers ? 'Customers' : 'Suppliers';
  // excel 2.1 cannot delete or rename sheets; the file opens on this sheet.
  final sh = book[sheetName];
  sh.appendRow([for (final h in _headers) h]);
  final bold = xl.CellStyle(bold: true);
  for (var c = 0; c < _headers.length; c++) {
    sh.cell(xl.CellIndex.indexByColumnRow(columnIndex: c, rowIndex: 0)).cellStyle = bold;
  }
  String t(String? v) => (v ?? '').trim();
  for (final r in rows) {
    final c = r.customer;
    final s = r.supplier;
    final status = r.balance == 0
        ? 'Clear'
        : customers
            ? (r.balance > 0 ? 'To receive' : 'Advance')
            : (r.balance > 0 ? 'To pay' : 'Advance paid');
    sh.appendRow([
      t(c?.name ?? s?.name),
      t(c?.phone ?? s?.phone),
      t(c?.whatsapp ?? s?.whatsapp),
      t(c?.email ?? s?.email),
      t(c?.gstin ?? s?.gstin),
      t(c?.pan ?? s?.pan),
      t(c?.billingAddress ?? c?.shippingAddress ?? s?.address),
      t(c?.city),
      t(c?.state ?? s?.state),
      t(c?.pin),
      (_rupees(c?.openingBalance ?? s?.openingBalance ?? 0)),
      (_rupees(c?.creditLimit ?? 0)),
      (_rupees(r.balance.abs())),
      t(status),
      t(c?.group ?? s?.group),
      t(c?.notes ?? s?.notes),
    ]);
  }
  book.setDefaultSheet(sheetName);
  return Uint8List.fromList(book.save()!);
}

/// The "Download list" button's sheet: save the Excel file or share it.
Future<void> showPartyExportSheet(BuildContext context,
    {required bool customers, required List<PartyExportRow> rows}) async {
  if (rows.isEmpty) {
    showAppMessage(context, customers ? 'No customers to download yet' : 'No suppliers to download yet');
    return;
  }
  final kind = customers ? 'Customers' : 'Suppliers';
  final d = DateTime.now();
  final filename =
      '${kind}_${d.year}${d.month.toString().padLeft(2, '0')}${d.day.toString().padLeft(2, '0')}.xlsx';
  Future<void> run({required bool share}) async {
    try {
      final bytes = buildPartyListExcel(customers: customers, rows: rows);
      if (share) {
        await GstReportsService.shareExportedFile(
          bytes: bytes,
          filename: filename,
          mimeType: 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
          subject: '$kind list (${rows.length})',
        );
      } else {
        final path = await GstReportsService.saveExportedFile(bytes: bytes, filename: filename);
        if (path == null) return;
        if (context.mounted) showAppMessage(context, '${rows.length} ${kind.toLowerCase()} saved: $path');
      }
    } catch (e, st) {
      ErrorReporter.report(e, stack: st, where: '$kind list export', message: 'Could not create the Excel file: $e', show: true);
    }
  }

  await showModalBottomSheet<void>(
    context: context,
    useSafeArea: true,
    builder: (ctx) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 8, 8, 12),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(
            title: Text('$kind list · ${rows.length}', style: const TextStyle(fontWeight: FontWeight.w800)),
            subtitle: const Text('Excel file with phone, GSTIN, address and balance'),
          ),
          ListTile(
            leading: const Icon(Icons.download_rounded, color: StitchColors.primary),
            title: const Text('Download Excel file'),
            subtitle: const Text('Choose where to save (opens in Downloads)'),
            onTap: () {
              Navigator.pop(ctx);
              run(share: false);
            },
          ),
          ListTile(
            leading: const Icon(Icons.share_rounded, color: StitchColors.primary),
            title: const Text('Share Excel file'),
            subtitle: const Text('WhatsApp, email, Drive…'),
            onTap: () {
              Navigator.pop(ctx);
              run(share: true);
            },
          ),
        ]),
      ),
    ),
  );
}
