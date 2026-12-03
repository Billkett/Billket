import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';

import 'package:billket/core/models.dart';
import 'package:billket/utils/pdf_invoice.dart';

/// Every invoice layout and paper size must build a printable PDF that
/// carries the UPI pay QR and the government-signed e-invoice QR.
/// Set QR_OUT=<folder> to also write the PDFs (used to decode the QR codes
/// from rendered pages, like a phone camera does).
void main() {
  final rnd = Random(7);
  String b64(int n) => base64Url.encode(List.generate(n, (_) => rnd.nextInt(256))).replaceAll('=', '');
  // Same shape and length as a real NIC signed QR (a signed JWT, ~1000 chars).
  final signedQr = '${b64(28)}.${b64(560)}.${b64(256)}';

  final business = Business(
    id: null,
    name: 'Billket Test Traders',
    gstin: '29AAAAA0000A1Z5',
    state: 'Karnataka',
    pinCode: '560001',
    upiId: 'billket@okaxis',
    taxRegistered: true,
  );
  final customer = Customer(id: null, name: 'Apex Electronics', gstin: '27AAPFU0939F1ZV', pin: '400007');
  final invoice = Invoice(
    id: 1,
    number: 'INV-0042',
    date: '2026-12-03',
    customerName: 'Apex Electronics',
    lines: [
      for (var i = 0; i < 6; i++)
        InvoiceLine(name: 'Item number $i with a long description', price: 12500, quantity: 2, gstRate: 18),
    ],
    taxable: 150000,
    igst: 27000,
    total: 177000,
    irn: 'a' * 64,
    customFieldsJson: jsonEncode({'signed_qr_code': signedQr, 'ack_no': '112410000000001', 'ack_date': '2026-12-03'}),
  );
  assert(signedQr.length > 1000);

  final out = Platform.environment['QR_OUT'];
  if (out != null) {
    Directory(out).createSync(recursive: true);
    File('$out/expected.json').writeAsStringSync(jsonEncode({'signed': signedQr}));
  }

  for (final theme in ['classic_grid', 'tally', 'a5_landscape', 'billbook_stylish', 'modern_minimal', 'gst_tax_pro', 'compact_pos']) {
    for (final size in InvoicePaperSize.values) {
      test('prints $theme on ${size.name}', () async {
        final bytes = await buildInvoicePdf(
          business: business,
          invoice: invoice,
          customer: customer,
          paperSize: size,
          settings: InvoiceCustomizationSettings(themeStyle: theme, showUpiQr: true),
        );
        expect(String.fromCharCodes(bytes.take(4)), '%PDF');
        if (out != null) File('$out/${theme}_${size.name}.pdf').writeAsBytesSync(bytes);
      });
    }
  }
}
