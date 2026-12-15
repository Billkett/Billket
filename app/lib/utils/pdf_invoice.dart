import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

import '../core/dates.dart';
import '../core/gst_service.dart';
import '../core/models.dart';
import '../core/money.dart';
import '../data/repositories.dart';
import '../core/error_reporter.dart';
import '../core/billing_engine.dart';

enum InvoicePaperSize {
  a4('A4 Standard', 'Standard office / laser printing (210 × 297 mm)', Icons.description_outlined, PdfPageFormat.a4),
  a5('A5 Compact', 'Half-page voucher format (148 × 210 mm)', Icons.receipt_long_outlined, PdfPageFormat.a5),
  roll80mm('80mm Thermal (3-inch)', 'Counter POS continuous thermal receipt roll', Icons.point_of_sale_rounded, PdfPageFormat(80 * PdfPageFormat.mm, double.infinity, marginAll: 4 * PdfPageFormat.mm)),
  roll58mm('58mm Thermal (2-inch)', 'Portable handheld mini thermal receipt roll', Icons.receipt_outlined, PdfPageFormat(58 * PdfPageFormat.mm, double.infinity, marginAll: 2.5 * PdfPageFormat.mm));

  const InvoicePaperSize(this.label, this.description, this.icon, this.format);
  final String label;
  final String description;
  final IconData icon;
  final PdfPageFormat format;
}

/// A UPI ID looks like name@bank. Anything else would make a payment QR that
/// every UPI app rejects, so no QR is drawn for it.
final RegExp kUpiIdPattern = RegExp(r'^[a-zA-Z0-9._-]{2,256}@[a-zA-Z][a-zA-Z0-9.]{1,63}$');

String? getBusinessUpiId(Business business) {
  final id = business.upiId?.trim().replaceAll(' ', '');
  if (id != null && kUpiIdPattern.hasMatch(id)) return id;
  return null;
}

String getEffectiveBusinessName(Business business, [InvoiceCustomizationSettings? customSettings]) {
  final override = customSettings?.businessNameOverride?.trim();
  if (override != null && override.isNotEmpty) {
    return override;
  }
  return business.name;
}

String? generateUpiPaymentUri({
  required Business business,
  required String invoiceNumber,
  required int amountPaise,
  InvoiceCustomizationSettings? customSettings,
}) {
  final vpa = getBusinessUpiId(business);
  if (vpa == null || amountPaise <= 0) {
    return null;
  }
  final payeeName = Uri.encodeComponent(getEffectiveBusinessName(business, customSettings).trim());
  final amount = (amountPaise / 100).toStringAsFixed(2);
  final note = Uri.encodeComponent('Invoice $invoiceNumber');
  return 'upi://pay?pa=$vpa&pn=$payeeName&am=$amount&cu=INR&tn=$note';
}

/// A QR code phones can read off paper: white quiet zone around it, and
/// low error correction for long data (the government-signed e-invoice QR
/// is ~1000 characters) so the squares stay large enough to scan.
/// [size] is in PDF points (72 pt = 1 inch).
pw.Widget scannableQr(String data, double size) {
  final quiet = size * 0.08;
  return pw.Container(
    color: PdfColors.white,
    padding: pw.EdgeInsets.all(quiet),
    child: pw.BarcodeWidget(
      barcode: pw.Barcode.qrCode(
        errorCorrectLevel: data.length > 300 ? pw.BarcodeQRCorrectionLevel.low : pw.BarcodeQRCorrectionLevel.medium,
      ),
      data: data,
      width: size - 2 * quiet,
      height: size - 2 * quiet,
      drawText: false,
    ),
  );
}

PdfColor _parseHexColor(String hexString, {PdfColor defaultColor = const PdfColor.fromInt(0xFF1E3A8A)}) {
  try {
    final hex = hexString.replaceAll('#', '').trim();
    if (hex.length == 6) {
      return PdfColor.fromInt(int.parse('FF$hex', radix: 16));
    } else if (hex.length == 8) {
      return PdfColor.fromInt(int.parse(hex, radix: 16));
    }
  } catch (e) { ErrorReporter.note(e, where: 'PDF colour'); }
  return defaultColor;
}

class _GstBreakupItem {
  final String hsn;
  final double gstRate;
  int taxable = 0;
  int cgst = 0;
  int sgst = 0;
  int igst = 0;

  _GstBreakupItem({
    required this.hsn,
    required this.gstRate,
  });

  int get totalTax => cgst + sgst + igst;
}

Future<Uint8List> buildDocumentPdf({
  required Business business,
  required String title,
  required String number,
  required String date,
  String? dueDate,
  Customer? customer,
  required String? partyName,
  String? partyPhone,
  String? partyAddress,
  String? partyGstin,
  String? partyState,
  required List<InvoiceLine> lines,
  List<InvoiceCharge> charges = const [],
  required int subtotal,
  required int discount,
  required int taxable,
  required int igst,
  required int cgst,
  required int sgst,
  required int roundOff,
  required int total,
  required int outstandingPaise,
  String? notes,
  String? termsText,
  BankAccount? bankAccount,
  PdfPageFormat pageFormat = PdfPageFormat.a4,
  InvoiceCustomizationSettings? settings,
  String? shipToName,
  String? shipToAddress,
  String? shipToState,
  String? shipToPincode,
  String? placeOfSupply,
  String? poNumber,
  String? poDate,
  String? vehicleNumber,
  String? ewayBillNumber,
  String? lrRrNumber,
  bool reverseCharge = false,
  String? customFieldsJson,
  String? irn,
  String? paymentMode,
  String? deliveryDeclaration,
  String? docTypeSubBadge,
}) async {
  final doc = pw.Document();
  final regular = pw.Font.helvetica();
  final bold = pw.Font.helveticaBold();

  final customSettings = settings ?? InvoiceCustomizationSettings();
  final primaryColor = _parseHexColor(customSettings.primaryColorHex);
  final softTint = PdfColor(
    primaryColor.red * 0.10 + 0.90,
    primaryColor.green * 0.10 + 0.90,
    primaryColor.blue * 0.10 + 0.90,
  );
  const slateDark = PdfColor.fromInt(0xFF0F172A);
  const slateMuted = PdfColor.fromInt(0xFF475569);
  const borderGrey = PdfColor.fromInt(0xFF94A3B8);
  const lightGrey = PdfColor.fromInt(0xFFF1F5F9);

  String money(int paise) => formatPaisePdf(paise, prefixRs: true);

  Map<String, dynamic> customData = {};
  try {
    if (customFieldsJson != null && customFieldsJson.isNotEmpty) {
      final decoded = jsonDecode(customFieldsJson);
      if (decoded is Map<String, dynamic>) customData = decoded;
    }
  } catch (e) { ErrorReporter.note(e, where: 'PDF custom fields'); }

  final effectiveIrn = irn;
  final ackNo = customData['ack_no']?.toString();
  final ackDate = customData['ack_date']?.toString();
  final signedQr = customData['signed_qr_code']?.toString();
  final hasEinvoice = effectiveIrn != null && effectiveIrn.trim().isNotEmpty && customData['einvoice_status'] != 'CNL';

  // Pre-load images safely if present
  pw.MemoryImage? logoImage;
  final effectiveLogoPath = business.logoPath;
  if (effectiveLogoPath != null && effectiveLogoPath.isNotEmpty) {
    try {
      final file = File(effectiveLogoPath);
      if (file.existsSync()) {
        logoImage = pw.MemoryImage(file.readAsBytesSync());
      }
    } catch (e) { ErrorReporter.report(e, where: 'PDF: logo image'); }
  }

  pw.MemoryImage? signatureImage;
  final effectiveSigPath = customSettings.signatureImagePath ?? business.signaturePath;
  if (effectiveSigPath != null && effectiveSigPath.isNotEmpty) {
    try {
      final file = File(effectiveSigPath);
      if (file.existsSync()) {
        signatureImage = pw.MemoryImage(file.readAsBytesSync());
      }
    } catch (e) { ErrorReporter.report(e, where: 'PDF: signature image'); }
  }

  final isInterState = igst > 0;
  final cleanTitleUpper = title.trim().toUpperCase();
  final isDeliveryChallan = cleanTitleUpper.contains('CHALLAN');
  final isPurchaseBill = cleanTitleUpper.contains('PURCHASE BILL') || cleanTitleUpper.contains('PURCHASE INVOICE');
  final isPurchaseOrder = cleanTitleUpper.contains('PURCHASE ORDER');
  final isSalesOrder = cleanTitleUpper.contains('SALES ORDER') || cleanTitleUpper.contains('WORK ORDER');
  final isQuotation = cleanTitleUpper.contains('QUOTATION') || cleanTitleUpper.contains('ESTIMATE') || cleanTitleUpper.contains('PROFORMA');
  final isCreditNote = cleanTitleUpper.contains('CREDIT NOTE');
  final isDebitNote = cleanTitleUpper.contains('DEBIT NOTE');
  final isReturnNote = isCreditNote || isDebitNote;
  final isSalesInvoice = !isDeliveryChallan && !isPurchaseBill && !isPurchaseOrder && !isSalesOrder && !isQuotation && !isReturnNote;

  final String effectiveTitle;
  if (isSalesInvoice) {
    if (customSettings.customTitleOverride != null && customSettings.customTitleOverride!.trim().isNotEmpty) {
      effectiveTitle = customSettings.customTitleOverride!.trim().toUpperCase();
    } else if (title.toLowerCase().contains('tax') || business.taxRegistered) {
      effectiveTitle = 'TAX INVOICE';
    } else {
      effectiveTitle = title.trim().toUpperCase();
    }
  } else if (isDeliveryChallan) {
    effectiveTitle = 'DELIVERY CHALLAN';
  } else if (isPurchaseBill) {
    effectiveTitle = 'PURCHASE BILL';
  } else if (isPurchaseOrder) {
    effectiveTitle = 'PURCHASE ORDER';
  } else if (isSalesOrder) {
    effectiveTitle = 'SALES ORDER';
  } else if (isQuotation) {
    effectiveTitle = title.toUpperCase().contains('PROFORMA') ? 'PROFORMA INVOICE' : 'QUOTATION';
  } else if (isCreditNote) {
    effectiveTitle = 'CREDIT NOTE';
  } else if (isDebitNote) {
    effectiveTitle = 'DEBIT NOTE';
  } else {
    effectiveTitle = title.trim().toUpperCase();
  }

  final String subBadgeLabel = docTypeSubBadge ??
      (isDeliveryChallan
          ? 'CHALLAN (NOT FOR SALE)'
          : isPurchaseBill
              ? 'ORIGINAL FOR BUYER'
              : isPurchaseOrder
                  ? 'PURCHASE ORDER'
                  : isSalesOrder
                      ? 'ORDER CONFIRMATION'
                      : isQuotation
                          ? (title.toUpperCase().contains('PROFORMA') ? 'PROFORMA' : 'ESTIMATE / QUOTE')
                          : isCreditNote
                              ? 'CREDIT NOTE'
                              : isDebitNote
                                  ? 'DEBIT NOTE'
                                  : 'ORIGINAL FOR RECIPIENT');

  final String docNoLabel = isDeliveryChallan
      ? 'Challan No'
      : isPurchaseBill
          ? 'Bill No'
          : isPurchaseOrder
              ? 'PO No'
              : isSalesOrder
                  ? 'Order No'
                  : isQuotation
                      ? (title.toUpperCase().contains('PROFORMA') ? 'Proforma No' : 'Quote No')
                      : isReturnNote
                          ? 'Note No'
                          : 'Invoice No';

  final String docDateLabel = isDeliveryChallan
      ? 'Challan Date'
      : isPurchaseBill
          ? 'Bill Date'
          : isPurchaseOrder
              ? 'PO Date'
              : isSalesOrder
                  ? 'Order Date'
                  : isQuotation
                      ? (title.toUpperCase().contains('PROFORMA') ? 'Proforma Date' : 'Quote Date')
                      : isReturnNote
                          ? 'Note Date'
                          : 'Invoice Date';

  final String dueDateLabel = isDeliveryChallan
      ? 'Dispatch Date'
      : isPurchaseOrder
          ? 'Expected Delivery'
          : isSalesOrder
              ? 'Delivery Date'
              : isQuotation
                  ? 'Valid Till'
                  : 'Due Date';

  final cust = customer;
  final effectivePartyName = (partyName != null && partyName.trim().isNotEmpty)
      ? partyName.trim()
      : (cust != null && cust.name.trim().isNotEmpty ? cust.name.trim() : null);

  final cPhone = cust?.phone?.trim();
  final effectivePartyPhone = (partyPhone != null && partyPhone.trim().isNotEmpty)
      ? partyPhone.trim()
      : (cPhone != null && cPhone.isNotEmpty ? cPhone : null);

  final cBilling = cust?.billingAddress?.trim();
  final cAddress = cust?.address?.trim();
  String? resolvedPartyAddress = (partyAddress != null && partyAddress.trim().isNotEmpty)
      ? partyAddress.trim()
      : (cBilling != null && cBilling.isNotEmpty
          ? cBilling
          : (cAddress != null && cAddress.isNotEmpty ? cAddress : null));

  if (resolvedPartyAddress != null && cust != null) {
    final lowerAddr = resolvedPartyAddress.toLowerCase();
    final parts = <String>[resolvedPartyAddress];
    if (cust.city != null && cust.city!.trim().isNotEmpty && !lowerAddr.contains(cust.city!.trim().toLowerCase())) {
      parts.add(cust.city!.trim());
    }
    if (cust.pin != null && cust.pin!.trim().isNotEmpty && !lowerAddr.contains(cust.pin!.trim().toLowerCase())) {
      parts.add('PIN: ${cust.pin!.trim()}');
    }
    resolvedPartyAddress = parts.join(', ');
  }
  final effectivePartyAddress = resolvedPartyAddress;

  final cGstin = cust?.gstin?.trim().toUpperCase();
  final effectivePartyGstin = (partyGstin != null && partyGstin.trim().isNotEmpty)
      ? partyGstin.trim().toUpperCase()
      : (cGstin != null && cGstin.isNotEmpty ? cGstin : null);

  final cPan = cust?.pan?.trim().toUpperCase();
  final effectivePartyPan = (cPan != null && cPan.isNotEmpty)
      ? cPan
      : (effectivePartyGstin != null && effectivePartyGstin.length >= 12
          ? effectivePartyGstin.substring(2, 12)
          : null);

  final cState = cust?.state?.trim();
  final effectivePartyState = (partyState != null && partyState.trim().isNotEmpty)
      ? partyState.trim()
      : (cState != null && cState.isNotEmpty ? cState : null);

  final cEmail = cust?.email?.trim();
  final effectivePartyEmail = (cEmail != null && cEmail.isNotEmpty) ? cEmail : null;

  final effectivePartyDisplayName = (effectivePartyName != null && effectivePartyName.trim().isNotEmpty)
      ? effectivePartyName.trim()
      : 'Walk-in';

  final effectiveShipToName = (shipToName != null && shipToName.trim().isNotEmpty)
      ? shipToName.trim()
      : effectivePartyDisplayName;

  final effectiveShipToAddress = (shipToAddress != null && shipToAddress.trim().isNotEmpty)
      ? shipToAddress.trim()
      : (customSettings.showShipTo ? effectivePartyAddress : null);

  final effectiveShipToState = (shipToState != null && shipToState.trim().isNotEmpty)
      ? shipToState.trim()
      : effectivePartyState;

  final cPin = cust?.pin?.trim();
  final effectiveShipToPincode = (shipToPincode != null && shipToPincode.trim().isNotEmpty)
      ? shipToPincode.trim()
      : (cPin != null && cPin.isNotEmpty ? cPin : null);

  final hasShipTo = customSettings.showShipTo;

  final String partyBoxTitle = (isPurchaseBill || isPurchaseOrder || isDebitNote)
      ? 'SUPPLIER / VENDOR (BILL FROM)'
      : isDeliveryChallan
          ? 'CONSIGNEE / DELIVER TO'
          : isQuotation
              ? 'QUOTATION FOR'
              : isSalesOrder
                  ? 'CUSTOMER / BILL TO'
                  : isCreditNote
                      ? 'CREDIT TO'
                      : 'BILL TO';

  final bool showSecondaryPartyBox = hasShipTo || isPurchaseBill || isPurchaseOrder || isDebitNote || isDeliveryChallan;

  final String secondaryBoxTitle = (isPurchaseBill || isPurchaseOrder || isDebitNote)
      ? 'PURCHASER / BUYER (BILL TO)'
      : isDeliveryChallan
          ? 'DISPATCH & TRANSPORT DETAILS'
          : 'SHIP TO';

  pw.Widget buildSecondaryPartyContent({bool isMinimal = false}) {
    if (hasShipTo) {
      return pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          pw.Text(
            effectiveShipToName,
            style: pw.TextStyle(font: bold, fontSize: 8.5, color: slateDark),
          ),
          if (effectiveShipToAddress != null && effectiveShipToAddress.isNotEmpty)
            pw.Text(effectiveShipToAddress, style: pw.TextStyle(font: regular, fontSize: 7.5, color: isMinimal ? slateMuted : slateDark)),
          if (effectiveShipToState != null || effectiveShipToPincode != null)
            pw.Text(
              [
                if (effectiveShipToState != null && effectiveShipToState.isNotEmpty) 'State: $effectiveShipToState',
                if (effectiveShipToPincode != null && effectiveShipToPincode.isNotEmpty) 'PIN: $effectiveShipToPincode',
              ].join(' | '),
              style: pw.TextStyle(font: regular, fontSize: 7.5, color: isMinimal ? slateMuted : slateDark),
            ),
        ],
      );
    }
    if (isPurchaseBill || isPurchaseOrder || isDebitNote) {
      final bizAddress = [business.address, business.city, business.state, business.pinCode]
          .whereType<String>()
          .where((s) => s.isNotEmpty)
          .join(', ');
      return pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          pw.Text(
            getEffectiveBusinessName(business, customSettings).toUpperCase(),
            style: pw.TextStyle(font: bold, fontSize: 8.5, color: slateDark),
          ),
          if (bizAddress.isNotEmpty)
            pw.Text(bizAddress, style: pw.TextStyle(font: regular, fontSize: 7.5, color: isMinimal ? slateMuted : slateDark)),
          if (business.gstin != null && business.gstin!.isNotEmpty)
            pw.RichText(
              text: pw.TextSpan(children: [
                pw.TextSpan(text: 'GSTIN : ', style: pw.TextStyle(font: bold, fontSize: 7.5, color: slateDark)),
                pw.TextSpan(text: business.gstin!, style: pw.TextStyle(font: bold, fontSize: 7.5, color: primaryColor)),
              ]),
            ),
          if (business.state != null && business.state!.isNotEmpty)
            pw.Text('State : ${business.state!}', style: pw.TextStyle(font: regular, fontSize: 7.5, color: slateDark)),
          if (business.displayInvoicePhone.isNotEmpty)
            pw.Text('Contact : ${business.displayInvoicePhone}', style: pw.TextStyle(font: regular, fontSize: 7.5, color: isMinimal ? slateMuted : slateDark)),
          if (business.displayInvoiceEmail.isNotEmpty)
            pw.Text('Email : ${business.displayInvoiceEmail}', style: pw.TextStyle(font: regular, fontSize: 7.5, color: isMinimal ? slateMuted : slateDark)),
        ],
      );
    }
    if (isDeliveryChallan) {
      final vNo = (vehicleNumber != null && vehicleNumber.trim().isNotEmpty)
          ? vehicleNumber.trim().toUpperCase()
          : 'As per transporter';
      final lrNo = (lrRrNumber != null && lrRrNumber.trim().isNotEmpty)
          ? lrRrNumber.trim()
          : 'Direct Delivery';
      final refInv = (poNumber != null && poNumber.trim().isNotEmpty)
          ? poNumber.trim()
          : 'Separate Sale Invoice';
      final dest = (placeOfSupply != null && placeOfSupply.isNotEmpty)
          ? placeOfSupply
          : (effectivePartyState ?? 'Local');

      return pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          pw.Row(
            children: [
              pw.Text('Vehicle No : ', style: pw.TextStyle(font: bold, fontSize: 7.5, color: slateDark)),
              pw.Text(vNo, style: pw.TextStyle(font: bold, fontSize: 7.5, color: primaryColor)),
            ],
          ),
          pw.Row(
            children: [
              pw.Text('LR / Transporter : ', style: pw.TextStyle(font: regular, fontSize: 7.5, color: slateDark)),
              pw.Text(lrNo, style: pw.TextStyle(font: regular, fontSize: 7.5, color: isMinimal ? slateMuted : slateDark)),
            ],
          ),
          pw.Row(
            children: [
              pw.Text('Ref. Invoice : ', style: pw.TextStyle(font: regular, fontSize: 7.5, color: slateDark)),
              pw.Text(refInv, style: pw.TextStyle(font: regular, fontSize: 7.5, color: isMinimal ? slateMuted : slateDark)),
            ],
          ),
          pw.Row(
            children: [
              pw.Text('Dispatch Date : ', style: pw.TextStyle(font: regular, fontSize: 7.5, color: slateDark)),
              pw.Text(displayDate(date), style: pw.TextStyle(font: regular, fontSize: 7.5, color: isMinimal ? slateMuted : slateDark)),
            ],
          ),
          pw.Row(
            children: [
              pw.Text('Destination : ', style: pw.TextStyle(font: regular, fontSize: 7.5, color: slateDark)),
              pw.Text(dest, style: pw.TextStyle(font: regular, fontSize: 7.5, color: isMinimal ? slateMuted : slateDark)),
            ],
          ),
        ],
      );
    }
    return pw.SizedBox();
  }

  // Ensure lines have valid taxable & tax values computed if price > 0
  for (final l in lines) {
    if (l.taxable == 0 && l.tax == 0 && l.price > 0) {
      final lineSub = (l.price * l.quantity).round();
      final lineDisc = l.discount > 0 ? l.discount : (l.discountPercent > 0 ? (lineSub * l.discountPercent / 100).round() : 0);
      l.taxable = lineSub - lineDisc;
      l.tax = l.gstRate > 0 ? (l.taxable * (l.gstRate / 100)).round() : 0;
    }
  }

  // Separate inventory product lines from charges
  final productLines = lines
      .where((l) =>
          l.productId != null ||
          (!l.name.toLowerCase().contains('tcs') &&
              !l.name.toLowerCase().contains('delivery') &&
              !l.name.toLowerCase().contains('shipping') &&
              !l.name.toLowerCase().contains('packaging') &&
              !l.name.toLowerCase().contains('handling') &&
              !l.name.toLowerCase().contains('extra charge') &&
              !l.name.toLowerCase().contains('custom charge')))
      .toList();

  final effectiveCharges = [
    ...charges,
    if (charges.isEmpty)
      ...lines
          .where((l) =>
              l.productId == null &&
              (l.name.toLowerCase().contains('tcs') ||
                  l.name.toLowerCase().contains('delivery') ||
                  l.name.toLowerCase().contains('shipping') ||
                  l.name.toLowerCase().contains('packaging') ||
                  l.name.toLowerCase().contains('handling') ||
                  l.name.toLowerCase().contains('charge')))
          .map((l) => InvoiceCharge(
                name: l.name,
                amount: l.taxable,
                gstRate: l.gstRate,
                hsn: l.hsn,
                chargeType: l.name.toLowerCase().contains('tcs') ? 'tcs' : 'charge',
              )),
  ];

  // Aggregate HSN breakdown
  final hsnMap = <String, _GstBreakupItem>{};
  for (final l in productLines) {
    final hsnCode = (l.hsn != null && l.hsn!.trim().isNotEmpty) ? l.hsn!.trim() : '-';
    final key = '${hsnCode}_${gstRateText(l.gstRate)}';
    final item = hsnMap.putIfAbsent(key, () => _GstBreakupItem(hsn: hsnCode, gstRate: l.gstRate));
    item.taxable += l.taxable;
    if (isInterState) {
      item.igst += l.tax;
    } else {
      final halfTax = l.tax ~/ 2;
      item.cgst += halfTax;
      item.sgst += (l.tax - halfTax);
    }
  }
  for (final c in effectiveCharges) {
    if (c.gstRate > 0 && !c.isTcs) {
      final sacCode = (c.hsn != null && c.hsn!.trim().isNotEmpty) ? c.hsn!.trim() : 'SAC';
      final key = '${sacCode}_${gstRateText(c.gstRate)}';
      final item = hsnMap.putIfAbsent(key, () => _GstBreakupItem(hsn: sacCode, gstRate: c.gstRate));
      item.taxable += c.amount;
      final cTax = c.taxAmount;
      if (isInterState) {
        item.igst += cTax;
      } else {
        final halfTax = cTax ~/ 2;
        item.cgst += halfTax;
        item.sgst += (cTax - halfTax);
      }
    }
  }
  final hsnBreakupList = hsnMap.values.toList();

  final bool shouldShowUpiQr = customSettings.showUpiQr &&
      !isDeliveryChallan &&
      !isReturnNote &&
      !isPurchaseBill &&
      !isPurchaseOrder &&
      outstandingPaise > 0;

  final upiUri = shouldShowUpiQr
      ? generateUpiPaymentUri(
          business: business,
          invoiceNumber: number,
          amountPaise: outstandingPaise,
          customSettings: customSettings,
        )
      : null;

  // Compute robust table column widths and alignments based on active columns
  int colIdx = 0;
  final Map<int, pw.TableColumnWidth> tableColWidths = {};
  final Map<int, pw.Alignment> tableCellAlignments = {};

  tableColWidths[colIdx] = const pw.FixedColumnWidth(24);
  tableCellAlignments[colIdx] = pw.Alignment.center;
  colIdx++;

  tableColWidths[colIdx] = const pw.FlexColumnWidth(4.5);
  tableCellAlignments[colIdx] = pw.Alignment.centerLeft;
  colIdx++;

  if (customSettings.showHsnColumn) {
    tableColWidths[colIdx] = const pw.FixedColumnWidth(45);
    tableCellAlignments[colIdx] = pw.Alignment.center;
    colIdx++;
  }

  if (customSettings.showUnitColumn) {
    tableColWidths[colIdx] = const pw.FixedColumnWidth(45);
    tableCellAlignments[colIdx] = pw.Alignment.centerRight;
    colIdx++;
  }

  tableColWidths[colIdx] = const pw.FixedColumnWidth(64);
  tableCellAlignments[colIdx] = pw.Alignment.centerRight;
  colIdx++;

  if (customSettings.showDiscountColumn) {
    tableColWidths[colIdx] = const pw.FixedColumnWidth(50);
    tableCellAlignments[colIdx] = pw.Alignment.centerRight;
    colIdx++;
  }

  if (customSettings.showTaxColumn) {
    tableColWidths[colIdx] = const pw.FixedColumnWidth(35);
    tableCellAlignments[colIdx] = pw.Alignment.center;
    colIdx++;
  }

  tableColWidths[colIdx] = const pw.FixedColumnWidth(72);
  tableCellAlignments[colIdx] = pw.Alignment.centerRight;
  colIdx++;

  final themeStyle = (customSettings.themeStyle == 'modern_band')
      ? 'billbook_stylish'
      : (customSettings.themeStyle == 'minimal_clean')
          ? 'modern_minimal'
          : (customSettings.themeStyle == 'retail_pos')
              ? 'compact_pos'
              : customSettings.themeStyle;

  if (themeStyle == 'a5_landscape') {
    return _buildA5LandscapeDocumentPdf(
      doc: doc,
      regular: regular,
      bold: bold,
      business: business,
      title: title,
      effectiveTitle: effectiveTitle,
      number: number,
      date: date,
      dueDate: dueDate,
      customer: customer,
      effectivePartyDisplayName: effectivePartyDisplayName,
      effectivePartyAddress: effectivePartyAddress,
      effectivePartyGstin: effectivePartyGstin,
      effectivePartyState: effectivePartyState,
      effectivePartyPhone: effectivePartyPhone,
      effectivePartyPan: effectivePartyPan,
      effectivePartyEmail: effectivePartyEmail,
      effectiveShipToName: effectiveShipToName,
      effectiveShipToAddress: effectiveShipToAddress,
      effectiveShipToState: effectiveShipToState,
      effectiveShipToPincode: effectiveShipToPincode,
      productLines: productLines,
      charges: charges,
      effectiveCharges: effectiveCharges,
      subtotal: subtotal,
      discount: discount,
      taxable: taxable,
      igst: igst,
      cgst: cgst,
      sgst: sgst,
      roundOff: roundOff,
      total: total,
      outstandingPaise: outstandingPaise,
      notes: notes,
      termsText: termsText,
      bankAccount: bankAccount,
      customSettings: customSettings,
      subBadgeLabel: subBadgeLabel,
      logoImage: logoImage,
      signatureImage: signatureImage,
      money: money,
      hsnBreakupList: hsnBreakupList,
      isInterState: isInterState,
      paymentMode: paymentMode,
      upiUri: upiUri,
      signedQr: signedQr,
    );
  }

  if (themeStyle == 'tally') {
    return _buildTallyDocumentPdf(
      doc: doc,
      regular: regular,
      bold: bold,
      business: business,
      title: title,
      effectiveTitle: effectiveTitle,
      number: number,
      date: date,
      dueDate: dueDate,
      customer: customer,
      effectivePartyName: effectivePartyDisplayName,
      effectivePartyAddress: effectivePartyAddress,
      effectivePartyGstin: effectivePartyGstin,
      effectivePartyState: effectivePartyState,
      effectivePartyPhone: effectivePartyPhone,
      effectivePartyPan: effectivePartyPan,
      effectivePartyEmail: effectivePartyEmail,
      effectiveShipToName: effectiveShipToName,
      effectiveShipToAddress: effectiveShipToAddress,
      effectiveShipToState: effectiveShipToState,
      effectiveShipToPincode: effectiveShipToPincode,
      productLines: productLines,
      charges: charges,
      effectiveCharges: effectiveCharges,
      subtotal: subtotal,
      discount: discount,
      taxable: taxable,
      igst: igst,
      cgst: cgst,
      sgst: sgst,
      roundOff: roundOff,
      total: total,
      outstandingPaise: outstandingPaise,
      notes: notes,
      termsText: termsText,
      bankAccount: bankAccount,
      pageFormat: pageFormat,
      customSettings: customSettings,
      placeOfSupply: placeOfSupply,
      poNumber: poNumber,
      poDate: poDate,
      vehicleNumber: vehicleNumber,
      ewayBillNumber: ewayBillNumber,
      lrRrNumber: lrRrNumber,
      reverseCharge: reverseCharge,
      customData: customData,
      paymentMode: paymentMode,
      hsnBreakupList: hsnBreakupList,
      isInterState: isInterState,
      logoImage: logoImage,
      signatureImage: signatureImage,
      upiUri: upiUri,
      hasEinvoice: hasEinvoice,
      effectiveIrn: effectiveIrn,
      ackNo: ackNo,
      ackDate: ackDate,
      signedQr: signedQr,
    );
  }

  // Setup multi-page with outer bounding border per page
  final isCompactPos = themeStyle == 'compact_pos';
  final effectiveMargin = isCompactPos ? 12.0 : 18.0;
  final effectiveFormat = pageFormat == PdfPageFormat.a4
      ? PdfPageFormat.a4.copyWith(
          marginLeft: effectiveMargin,
          marginRight: effectiveMargin,
          marginTop: effectiveMargin,
          marginBottom: effectiveMargin,
        )
      : pageFormat;

  pw.Widget buildPageBackground(pw.Context context) {
    if (themeStyle == 'modern_minimal') {
      return pw.FullPage(
        ignoreMargins: true,
        child: pw.Container(
          margin: const pw.EdgeInsets.symmetric(horizontal: 10, vertical: 10),
          decoration: const pw.BoxDecoration(),
        ),
      );
    }
    if (themeStyle == 'billbook_stylish') {
      return pw.FullPage(
        ignoreMargins: true,
        child: pw.Container(
          margin: const pw.EdgeInsets.all(10),
          decoration: pw.BoxDecoration(
            border: pw.Border.all(color: borderGrey, width: 0.5),
            borderRadius: const pw.BorderRadius.all(pw.Radius.circular(4)),
          ),
        ),
      );
    }
    if (themeStyle == 'compact_pos') {
      return pw.FullPage(
        ignoreMargins: true,
        child: pw.Container(
          margin: const pw.EdgeInsets.all(6),
          decoration: pw.BoxDecoration(
            border: pw.Border.all(color: borderGrey, width: 0.5),
          ),
        ),
      );
    }
    return pw.FullPage(
      ignoreMargins: true,
      child: pw.Container(
        margin: const pw.EdgeInsets.all(10),
        decoration: pw.BoxDecoration(
          border: pw.Border.all(color: borderGrey, width: 0.8),
        ),
      ),
    );
  }

  doc.addPage(
    pw.MultiPage(
      pageTheme: pw.PageTheme(
        pageFormat: effectiveFormat,
        margin: pw.EdgeInsets.all(effectiveMargin),
        buildBackground: buildPageBackground,
      ),
      footer: (context) => pw.Container(
        padding: const pw.EdgeInsets.only(top: 4),
        child: pw.Row(
          mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
          children: [
            pw.RichText(
              text: pw.TextSpan(
                children: [
                  pw.TextSpan(
                    text: 'Generated by ',
                    style: pw.TextStyle(font: regular, fontSize: 7.5, color: slateMuted),
                  ),
                  pw.TextSpan(
                    text: 'Billket',
                    style: pw.TextStyle(font: bold, fontSize: 9.5, color: slateDark),
                  ),
                ],
              ),
            ),
            pw.Text(
              'Page ${context.pageNumber} of ${context.pagesCount}',
              style: pw.TextStyle(font: regular, fontSize: 7.5, color: slateMuted),
            ),
          ],
        ),
      ),
      build: (context) => [
        if (hasEinvoice) ...[
          pw.Container(
            margin: const pw.EdgeInsets.only(bottom: 6),
            padding: const pw.EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            decoration: pw.BoxDecoration(
              color: PdfColors.grey100,
              border: pw.Border.all(color: borderGrey, width: 0.6),
              borderRadius: const pw.BorderRadius.all(pw.Radius.circular(3)),
            ),
            child: pw.Row(
              children: [
                pw.Expanded(
                  child: pw.Column(
                    crossAxisAlignment: pw.CrossAxisAlignment.start,
                    children: [
                      pw.Row(
                        children: [
                          pw.Text('e-Invoice IRN: ', style: pw.TextStyle(font: bold, fontSize: 7, color: slateDark)),
                          pw.Expanded(
                            child: pw.Text(
                              effectiveIrn,
                              style: pw.TextStyle(font: bold, fontSize: 6.5, color: primaryColor),
                              maxLines: 1,
                            ),
                          ),
                        ],
                      ),
                      pw.SizedBox(height: 2),
                      pw.Row(
                        children: [
                          if (ackNo != null) ...[
                            pw.Text('Ack No: ', style: pw.TextStyle(font: bold, fontSize: 6.5, color: slateDark)),
                            pw.Text(ackNo, style: pw.TextStyle(font: regular, fontSize: 6.5)),
                            pw.SizedBox(width: 8),
                          ],
                          if (ackDate != null) ...[
                            pw.Text('Ack Date: ', style: pw.TextStyle(font: bold, fontSize: 6.5, color: slateDark)),
                            pw.Text(ackDate, style: pw.TextStyle(font: regular, fontSize: 6.5)),
                          ],
                          if (ewayBillNumber != null && ewayBillNumber.isNotEmpty) ...[
                            pw.SizedBox(width: 8),
                            pw.Text('E-Way Bill: ', style: pw.TextStyle(font: bold, fontSize: 6.5, color: slateDark)),
                            pw.Text(ewayBillNumber, style: pw.TextStyle(font: bold, fontSize: 6.5)),
                          ],
                        ],
                      ),
                    ],
                  ),
                ),
                if (signedQr != null && signedQr.isNotEmpty) ...[
                  pw.SizedBox(width: 8),
                  pw.Container(
                    padding: const pw.EdgeInsets.all(2),
                    decoration: pw.BoxDecoration(
                      color: PdfColors.white,
                      border: pw.Border.all(color: borderGrey, width: 0.5),
                      borderRadius: const pw.BorderRadius.all(pw.Radius.circular(2)),
                    ),
                    child: scannableQr(signedQr, 150),
                  ),
                ],
              ],
            ),
          ),
        ],

        // ==========================================
        // 1. TOP HEADER & BRANDING (MULTI-TEMPLATE)
        // ==========================================
        if (themeStyle == 'billbook_stylish') ...[
          // Billbook Modern / Balaji Style Header: Crisp White Background with Brand Color Typography & Badge
          pw.Container(
            decoration: const pw.BoxDecoration(
              border: pw.Border(
                bottom: pw.BorderSide(color: borderGrey, width: 0.8),
              ),
            ),
            padding: const pw.EdgeInsets.fromLTRB(10, 8, 10, 8),
            child: pw.Row(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                if (logoImage != null && customSettings.logoPlacement == 'left') ...[
                  pw.Container(
                    width: 52,
                    height: 52,
                    margin: const pw.EdgeInsets.only(right: 10),
                    child: pw.Image(logoImage, fit: pw.BoxFit.contain),
                  ),
                ],
                pw.Expanded(
                  flex: 3,
                  child: pw.Column(
                    crossAxisAlignment: pw.CrossAxisAlignment.start,
                    children: [
                      pw.Text(
                        getEffectiveBusinessName(business, customSettings).toUpperCase(),
                        style: pw.TextStyle(font: bold, fontSize: 13.5, color: primaryColor),
                      ),
                      if (customSettings.showAddress) ...[
                        if (business.address != null && business.address!.isNotEmpty)
                          pw.Text(
                            business.address!,
                            style: pw.TextStyle(font: regular, fontSize: 7.5, color: slateDark),
                          ),
                        if (business.city != null || business.state != null || business.pinCode != null)
                          pw.Text(
                            [business.city, business.state, business.pinCode].whereType<String>().where((s) => s.isNotEmpty).join(', '),
                            style: pw.TextStyle(font: regular, fontSize: 7.5, color: slateDark),
                          ),
                      ],
                      pw.SizedBox(height: 2),
                      pw.Row(
                        children: [
                          if (customSettings.showGstin && business.gstin != null && business.gstin!.isNotEmpty) ...[
                            pw.Text('GSTIN : ', style: pw.TextStyle(font: bold, fontSize: 7.5, color: slateDark)),
                            pw.Text(business.gstin!, style: pw.TextStyle(font: bold, fontSize: 7.5, color: primaryColor)),
                            pw.SizedBox(width: 8),
                          ],
                          if (customSettings.showPan && business.pan != null && business.pan!.isNotEmpty) ...[
                            pw.Text('PAN : ', style: pw.TextStyle(font: regular, fontSize: 7.5, color: slateDark)),
                            pw.Text(business.pan!, style: pw.TextStyle(font: bold, fontSize: 7.5, color: slateDark)),
                          ],
                        ],
                      ),
                      if ((customSettings.showPhone && business.displayInvoicePhone.isNotEmpty) ||
                          (customSettings.showEmail && business.displayInvoiceEmail.isNotEmpty)) ...[
                        pw.Text(
                          [
                            if (customSettings.showPhone && business.displayInvoicePhone.isNotEmpty) 'Phone: ${business.displayInvoicePhone}',
                            if (customSettings.showEmail && business.displayInvoiceEmail.isNotEmpty) 'Email: ${business.displayInvoiceEmail}',
                          ].join('  |  '),
                          style: pw.TextStyle(font: regular, fontSize: 7.5, color: slateDark),
                        ),
                      ],
                    ],
                  ),
                ),
                if (logoImage != null && (customSettings.logoPlacement == 'center' || customSettings.logoPlacement == 'right')) ...[
                  pw.Container(
                    width: 48,
                    height: 48,
                    margin: const pw.EdgeInsets.symmetric(horizontal: 8),
                    child: pw.Image(logoImage, fit: pw.BoxFit.contain),
                  ),
                ],
                pw.Container(
                  width: 0.8,
                  height: 52,
                  color: borderGrey,
                  margin: const pw.EdgeInsets.symmetric(horizontal: 8),
                ),
                pw.Expanded(
                  flex: 2,
                  child: pw.Column(
                    crossAxisAlignment: pw.CrossAxisAlignment.end,
                    children: [
                      pw.Row(
                        mainAxisAlignment: pw.MainAxisAlignment.end,
                        children: [
                          pw.Text(
                            effectiveTitle,
                            style: pw.TextStyle(font: bold, fontSize: 10, color: slateDark),
                          ),
                          pw.SizedBox(width: 6),
                          pw.Container(
                            padding: const pw.EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
                            decoration: pw.BoxDecoration(
                              border: pw.Border.all(color: borderGrey, width: 0.6),
                              borderRadius: const pw.BorderRadius.all(pw.Radius.circular(2)),
                            ),
                            child: pw.Text(
                              subBadgeLabel,
                              style: pw.TextStyle(font: regular, fontSize: 6, color: slateMuted),
                            ),
                          ),
                        ],
                      ),
                      pw.SizedBox(height: 4),
                      pw.Row(
                        mainAxisAlignment: pw.MainAxisAlignment.end,
                        children: [
                          pw.Text('$docNoLabel : ', style: pw.TextStyle(font: bold, fontSize: 8, color: slateDark)),
                          pw.Text(number, style: pw.TextStyle(font: bold, fontSize: 8, color: slateDark)),
                        ],
                      ),
                      pw.Row(
                        mainAxisAlignment: pw.MainAxisAlignment.end,
                        children: [
                          pw.Text('$docDateLabel : ', style: pw.TextStyle(font: regular, fontSize: 7.5, color: slateDark)),
                          pw.Text(displayDate(date), style: pw.TextStyle(font: regular, fontSize: 7.5, color: slateDark)),
                        ],
                      ),
                      if (dueDate != null && dueDate.isNotEmpty)
                        pw.Row(
                          mainAxisAlignment: pw.MainAxisAlignment.end,
                          children: [
                            pw.Text('$dueDateLabel : ', style: pw.TextStyle(font: regular, fontSize: 7.5, color: slateDark)),
                            pw.Text(displayDate(dueDate), style: pw.TextStyle(font: regular, fontSize: 7.5, color: slateDark)),
                          ],
                        ),
                      if (placeOfSupply != null && placeOfSupply.isNotEmpty)
                        pw.Row(
                          mainAxisAlignment: pw.MainAxisAlignment.end,
                          children: [
                            pw.Text('Place of Supply : ', style: pw.TextStyle(font: regular, fontSize: 7.5, color: slateDark)),
                            pw.Text(placeOfSupply, style: pw.TextStyle(font: regular, fontSize: 7.5, color: slateDark)),
                          ],
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ] else if (themeStyle == 'modern_minimal') ...[
          // Modern Minimal Header: Clean Borderless with Vertical Brand Stripe
          pw.Container(
            margin: const pw.EdgeInsets.only(bottom: 8),
            padding: const pw.EdgeInsets.only(bottom: 8),
            decoration: const pw.BoxDecoration(
              border: pw.Border(bottom: pw.BorderSide(color: lightGrey, width: 1.5)),
            ),
            child: pw.Row(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Container(
                  width: 4,
                  height: 44,
                  margin: const pw.EdgeInsets.only(right: 10, top: 2),
                  decoration: pw.BoxDecoration(
                    color: primaryColor,
                    borderRadius: const pw.BorderRadius.all(pw.Radius.circular(2)),
                  ),
                ),
                if (logoImage != null && customSettings.logoPlacement == 'left') ...[
                  pw.Container(
                    width: 48,
                    height: 48,
                    margin: const pw.EdgeInsets.only(right: 10),
                    child: pw.Image(logoImage, fit: pw.BoxFit.contain),
                  ),
                ],
                pw.Expanded(
                  flex: 3,
                  child: pw.Column(
                    crossAxisAlignment: pw.CrossAxisAlignment.start,
                    children: [
                      pw.Text(
                        getEffectiveBusinessName(business, customSettings).toUpperCase(),
                        style: pw.TextStyle(font: bold, fontSize: 13.5, color: primaryColor),
                      ),
                      if (customSettings.showAddress && (business.address?.isNotEmpty == true || business.city?.isNotEmpty == true))
                        pw.Text(
                          [business.address, business.city, business.state, business.pinCode].whereType<String>().where((s) => s.isNotEmpty).join(', '),
                          style: pw.TextStyle(font: regular, fontSize: 7.5, color: slateMuted),
                        ),
                      if (customSettings.showGstin && business.gstin?.isNotEmpty == true)
                        pw.Text('GSTIN: ${business.gstin}', style: pw.TextStyle(font: bold, fontSize: 7.5, color: slateDark)),
                      if (customSettings.showPhone && business.displayInvoicePhone.isNotEmpty)
                        pw.Text('Ph: ${business.displayInvoicePhone}', style: pw.TextStyle(font: regular, fontSize: 7.5, color: slateMuted)),
                    ],
                  ),
                ),
                pw.Expanded(
                  flex: 2,
                  child: pw.Column(
                    crossAxisAlignment: pw.CrossAxisAlignment.end,
                    children: [
                      pw.Text(
                        effectiveTitle,
                        style: pw.TextStyle(font: bold, fontSize: 12, color: slateDark),
                      ),
                      pw.SizedBox(height: 3),
                      pw.Text('$docNoLabel: $number', style: pw.TextStyle(font: bold, fontSize: 8.5, color: primaryColor)),
                      pw.Text('$docDateLabel: ${displayDate(date)}', style: pw.TextStyle(font: regular, fontSize: 7.5, color: slateMuted)),
                      if (dueDate != null && dueDate.isNotEmpty)
                        pw.Text('$dueDateLabel: ${displayDate(dueDate)}', style: pw.TextStyle(font: regular, fontSize: 7.5, color: slateMuted)),
                      if (placeOfSupply != null && placeOfSupply.isNotEmpty)
                        pw.Text('POS: $placeOfSupply', style: pw.TextStyle(font: regular, fontSize: 7.5, color: slateMuted)),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ] else if (themeStyle == 'compact_pos') ...[
          // Compact POS Slip Header
          pw.Container(
            padding: const pw.EdgeInsets.symmetric(horizontal: 6, vertical: 4),
            decoration: const pw.BoxDecoration(
              border: pw.Border(bottom: pw.BorderSide(color: borderGrey, width: 0.8)),
            ),
            child: pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              children: [
                pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: [
                    pw.Text(getEffectiveBusinessName(business, customSettings).toUpperCase(), style: pw.TextStyle(font: bold, fontSize: 10, color: primaryColor)),
                    if (business.gstin?.isNotEmpty == true && customSettings.showGstin)
                      pw.Text('GSTIN: ${business.gstin}', style: pw.TextStyle(font: bold, fontSize: 7, color: slateDark)),
                    if (business.displayInvoicePhone.isNotEmpty && customSettings.showPhone)
                      pw.Text('Ph: ${business.displayInvoicePhone}', style: pw.TextStyle(font: regular, fontSize: 7, color: slateMuted)),
                  ],
                ),
                pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.end,
                  children: [
                    pw.Text(effectiveTitle, style: pw.TextStyle(font: bold, fontSize: 8.5, color: primaryColor)),
                    pw.Text('$docNoLabel: $number', style: pw.TextStyle(font: bold, fontSize: 7.5)),
                    pw.Text(displayDate(date), style: pw.TextStyle(font: regular, fontSize: 7)),
                  ],
                ),
              ],
            ),
          ),
        ] else ...[
          // Classic Grid & GST Tax Pro Header
          pw.Container(
            decoration: const pw.BoxDecoration(
              border: pw.Border(
                bottom: pw.BorderSide(color: borderGrey, width: 0.8),
              ),
            ),
            padding: const pw.EdgeInsets.fromLTRB(10, 8, 10, 10),
            child: pw.Row(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                if (logoImage != null && customSettings.logoPlacement == 'left') ...[
                  pw.Container(
                    width: 55,
                    height: 55,
                    margin: const pw.EdgeInsets.only(right: 10),
                    child: pw.Image(logoImage, fit: pw.BoxFit.contain),
                  ),
                ],
                pw.Expanded(
                  flex: 3,
                  child: pw.Column(
                    crossAxisAlignment: pw.CrossAxisAlignment.start,
                    children: [
                      pw.Text(
                        getEffectiveBusinessName(business, customSettings).toUpperCase(),
                        style: pw.TextStyle(font: bold, fontSize: 13, color: primaryColor),
                      ),
                      if (customSettings.showAddress) ...[
                        if (business.address != null && business.address!.isNotEmpty)
                          pw.Text(
                            business.address!,
                            style: pw.TextStyle(font: regular, fontSize: 8, color: slateDark),
                          ),
                        if (business.city != null || business.state != null || business.pinCode != null)
                          pw.Text(
                            [business.city, business.state, business.pinCode].whereType<String>().where((s) => s.isNotEmpty).join(', '),
                            style: pw.TextStyle(font: regular, fontSize: 8, color: slateDark),
                          ),
                      ],
                      if (customSettings.showGstin && business.gstin != null && business.gstin!.isNotEmpty)
                        pw.RichText(
                          text: pw.TextSpan(children: [
                            pw.TextSpan(text: 'GSTIN: ', style: pw.TextStyle(font: bold, fontSize: 8, color: slateDark)),
                            pw.TextSpan(text: business.gstin!, style: pw.TextStyle(font: bold, fontSize: 8, color: primaryColor)),
                          ]),
                        ),
                      if (customSettings.showPan && business.pan != null && business.pan!.isNotEmpty)
                        pw.Text('PAN: ${business.pan}', style: pw.TextStyle(font: regular, fontSize: 8, color: slateDark)),
                      if (customSettings.showPhone && business.displayInvoicePhone.isNotEmpty)
                        pw.Text('Phone: ${business.displayInvoicePhone}', style: pw.TextStyle(font: regular, fontSize: 8, color: slateDark)),
                      if (customSettings.showEmail && business.displayInvoiceEmail.isNotEmpty)
                        pw.Text('Email: ${business.displayInvoiceEmail}', style: pw.TextStyle(font: regular, fontSize: 8, color: slateDark)),
                    ],
                  ),
                ),
                if (logoImage != null && customSettings.logoPlacement == 'center') ...[
                  pw.Container(
                    width: 50,
                    height: 50,
                    margin: const pw.EdgeInsets.symmetric(horizontal: 8),
                    child: pw.Image(logoImage, fit: pw.BoxFit.contain),
                  ),
                ],
                if (logoImage != null && customSettings.logoPlacement == 'right') ...[
                  pw.Container(
                    width: 50,
                    height: 50,
                    margin: const pw.EdgeInsets.symmetric(horizontal: 8),
                    child: pw.Image(logoImage, fit: pw.BoxFit.contain),
                  ),
                ],
                pw.Expanded(
                  flex: 2,
                  child: pw.Column(
                    crossAxisAlignment: pw.CrossAxisAlignment.end,
                    children: [
                      pw.Container(
                        padding: const pw.EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                        decoration: pw.BoxDecoration(
                          color: lightGrey,
                          border: pw.Border.all(color: borderGrey, width: 0.6),
                          borderRadius: const pw.BorderRadius.all(pw.Radius.circular(3)),
                        ),
                        child: pw.Text(
                          effectiveTitle,
                          style: pw.TextStyle(font: bold, fontSize: 10, color: primaryColor),
                          textAlign: pw.TextAlign.center,
                        ),
                      ),
                      pw.SizedBox(height: 6),
                      pw.Row(
                        mainAxisAlignment: pw.MainAxisAlignment.end,
                        children: [
                          pw.Text('$docNoLabel: ', style: pw.TextStyle(font: bold, fontSize: 8.5)),
                          pw.Text(number, style: pw.TextStyle(font: bold, fontSize: 8.5, color: slateDark)),
                        ],
                      ),
                      pw.Row(
                        mainAxisAlignment: pw.MainAxisAlignment.end,
                        children: [
                          pw.Text('$docDateLabel: ', style: pw.TextStyle(font: bold, fontSize: 8)),
                          pw.Text(displayDate(date), style: pw.TextStyle(font: regular, fontSize: 8)),
                        ],
                      ),
                      if (dueDate != null && dueDate.isNotEmpty)
                        pw.Row(
                          mainAxisAlignment: pw.MainAxisAlignment.end,
                          children: [
                            pw.Text('$dueDateLabel: ', style: pw.TextStyle(font: bold, fontSize: 8)),
                            pw.Text(displayDate(dueDate), style: pw.TextStyle(font: regular, fontSize: 8)),
                          ],
                        ),
                      if (placeOfSupply != null && placeOfSupply.isNotEmpty)
                        pw.Row(
                          mainAxisAlignment: pw.MainAxisAlignment.end,
                          children: [
                            pw.Text('Place of Supply: ', style: pw.TextStyle(font: bold, fontSize: 8)),
                            pw.Text(placeOfSupply, style: pw.TextStyle(font: regular, fontSize: 8)),
                          ],
                        ),
                      pw.Row(
                        mainAxisAlignment: pw.MainAxisAlignment.end,
                        children: [
                          pw.Text('Reverse Charge: ', style: pw.TextStyle(font: bold, fontSize: 7.5)),
                          pw.Text(reverseCharge ? 'YES' : 'NO', style: pw.TextStyle(font: bold, fontSize: 7.5, color: reverseCharge ? PdfColors.red800 : slateDark)),
                        ],
                      ),
                      if (ewayBillNumber != null && ewayBillNumber.isNotEmpty)
                        pw.Row(
                          mainAxisAlignment: pw.MainAxisAlignment.end,
                          children: [
                            pw.Text('E-Way Bill: ', style: pw.TextStyle(font: bold, fontSize: 7.5)),
                            pw.Text(ewayBillNumber, style: pw.TextStyle(font: bold, fontSize: 7.5, color: primaryColor)),
                          ],
                        ),
                      if (vehicleNumber != null && vehicleNumber.isNotEmpty)
                        pw.Row(
                          mainAxisAlignment: pw.MainAxisAlignment.end,
                          children: [
                            pw.Text('Vehicle No: ', style: pw.TextStyle(font: bold, fontSize: 7.5)),
                            pw.Text(vehicleNumber, style: pw.TextStyle(font: regular, fontSize: 7.5)),
                          ],
                        ),
                    ],
                  ),
                ),
                if (logoImage != null && customSettings.logoPlacement == 'right') ...[
                  pw.Container(
                    width: 55,
                    height: 55,
                    margin: const pw.EdgeInsets.only(left: 10),
                    child: pw.Image(logoImage, fit: pw.BoxFit.contain),
                  ),
                ],
              ],
            ),
          ),
        ],

        // ==========================================
        // 2. PARTIES SECTION (BILL TO & SHIP TO)
        // ==========================================
        if (themeStyle == 'billbook_stylish') ...[
          // Billbook Party Box: Clean Lavender / Soft Pastel Strip Header matching Balaji Enterprises
          pw.Container(
            decoration: const pw.BoxDecoration(
              border: pw.Border(
                bottom: pw.BorderSide(color: borderGrey, width: 0.8),
              ),
            ),
            child: pw.Row(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Expanded(
                  child: pw.Container(
                    decoration: pw.BoxDecoration(
                      border: showSecondaryPartyBox
                          ? const pw.Border(right: pw.BorderSide(color: borderGrey, width: 0.8))
                          : null,
                    ),
                    child: pw.Column(
                      crossAxisAlignment: pw.CrossAxisAlignment.start,
                      children: [
                        pw.Container(
                          width: double.infinity,
                          padding: const pw.EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                          color: softTint,
                          child: pw.Text(partyBoxTitle, style: pw.TextStyle(font: bold, fontSize: 7.5, color: slateDark)),
                        ),
                        pw.Padding(
                          padding: const pw.EdgeInsets.all(6),
                          child: pw.Column(
                            crossAxisAlignment: pw.CrossAxisAlignment.start,
                            children: [
                              pw.Text(
                                effectivePartyDisplayName,
                                style: pw.TextStyle(font: bold, fontSize: 8.5, color: slateDark),
                              ),
                              if (effectivePartyAddress != null && effectivePartyAddress.isNotEmpty)
                                pw.Text(effectivePartyAddress, style: pw.TextStyle(font: regular, fontSize: 7.5, color: slateDark)),
                              if (effectivePartyGstin != null && effectivePartyGstin.isNotEmpty)
                                pw.RichText(
                                  text: pw.TextSpan(children: [
                                    pw.TextSpan(text: 'GSTIN : ', style: pw.TextStyle(font: bold, fontSize: 7.5, color: slateDark)),
                                    pw.TextSpan(text: effectivePartyGstin, style: pw.TextStyle(font: bold, fontSize: 7.5, color: primaryColor)),
                                  ]),
                                ),
                              if (customSettings.showPan && effectivePartyPan != null && effectivePartyPan.isNotEmpty)
                                pw.Text('PAN Number : $effectivePartyPan', style: pw.TextStyle(font: regular, fontSize: 7.5, color: slateDark)),
                              if (placeOfSupply != null && placeOfSupply.isNotEmpty)
                                pw.Text('Place of Supply : $placeOfSupply', style: pw.TextStyle(font: regular, fontSize: 7.5, color: slateDark))
                              else if (effectivePartyState != null && effectivePartyState.isNotEmpty)
                                pw.Text('Place of Supply : $effectivePartyState', style: pw.TextStyle(font: regular, fontSize: 7.5, color: slateDark)),
                              if (customSettings.showPhone && effectivePartyPhone != null && effectivePartyPhone.isNotEmpty)
                                pw.Text('Contact : $effectivePartyPhone', style: pw.TextStyle(font: regular, fontSize: 7.5, color: slateDark)),
                              if (effectivePartyEmail != null && effectivePartyEmail.isNotEmpty)
                                pw.Text('Email : $effectivePartyEmail', style: pw.TextStyle(font: regular, fontSize: 7.5, color: slateDark)),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                if (showSecondaryPartyBox) ...[
                  pw.Expanded(
                    child: pw.Column(
                      crossAxisAlignment: pw.CrossAxisAlignment.start,
                      children: [
                        pw.Container(
                          width: double.infinity,
                          padding: const pw.EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                          color: softTint,
                          child: pw.Text(secondaryBoxTitle, style: pw.TextStyle(font: bold, fontSize: 7.5, color: slateDark)),
                        ),
                        pw.Padding(
                          padding: const pw.EdgeInsets.all(6),
                          child: buildSecondaryPartyContent(),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
        ] else if (themeStyle == 'modern_minimal') ...[
          // Minimalist Party Columns: Borderless Clean
          pw.Container(
            margin: const pw.EdgeInsets.only(bottom: 6),
            padding: const pw.EdgeInsets.symmetric(vertical: 4),
            child: pw.Row(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Expanded(
                  child: pw.Column(
                    crossAxisAlignment: pw.CrossAxisAlignment.start,
                    children: [
                      pw.Text(partyBoxTitle, style: pw.TextStyle(font: bold, fontSize: 7.5, color: primaryColor)),
                      pw.SizedBox(height: 2),
                      pw.Text(
                        effectivePartyDisplayName,
                        style: pw.TextStyle(font: bold, fontSize: 8.5, color: slateDark),
                      ),
                      if (effectivePartyAddress != null && effectivePartyAddress.isNotEmpty)
                        pw.Text(effectivePartyAddress, style: pw.TextStyle(font: regular, fontSize: 7.5, color: slateMuted)),
                      if (effectivePartyGstin != null && effectivePartyGstin.isNotEmpty)
                        pw.Text('GSTIN: $effectivePartyGstin', style: pw.TextStyle(font: bold, fontSize: 7.5, color: slateDark)),
                      if (customSettings.showPan && effectivePartyPan != null && effectivePartyPan.isNotEmpty)
                        pw.Text('PAN: $effectivePartyPan', style: pw.TextStyle(font: regular, fontSize: 7.5, color: slateMuted)),
                      if (customSettings.showPhone && effectivePartyPhone != null && effectivePartyPhone.isNotEmpty)
                        pw.Text('Ph: $effectivePartyPhone', style: pw.TextStyle(font: regular, fontSize: 7.5, color: slateMuted)),
                      if (effectivePartyEmail != null && effectivePartyEmail.isNotEmpty)
                        pw.Text('Email: $effectivePartyEmail', style: pw.TextStyle(font: regular, fontSize: 7.5, color: slateMuted)),
                    ],
                  ),
                ),
                if (showSecondaryPartyBox) ...[
                  pw.Expanded(
                    child: pw.Column(
                      crossAxisAlignment: pw.CrossAxisAlignment.start,
                      children: [
                        pw.Text(secondaryBoxTitle, style: pw.TextStyle(font: bold, fontSize: 7.5, color: primaryColor)),
                        pw.SizedBox(height: 2),
                        buildSecondaryPartyContent(isMinimal: true),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
        ] else if (themeStyle == 'compact_pos') ...[
          // Compact POS Party Info
          pw.Container(
            padding: const pw.EdgeInsets.symmetric(horizontal: 6, vertical: 3),
            child: pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              children: [
                pw.Text(
                  '${isPurchaseBill ? "Vendor: " : (isDeliveryChallan ? "Consignee: " : "Customer: ")}${effectivePartyName ?? "Cash"}',
                  style: pw.TextStyle(font: bold, fontSize: 7.5),
                ),
                if (effectivePartyGstin != null && effectivePartyGstin.isNotEmpty)
                  pw.Text('GSTIN: $effectivePartyGstin', style: pw.TextStyle(font: regular, fontSize: 7)),
              ],
            ),
          ),
        ] else ...[
          // Classic Grid & GST Tax Pro Parties Box
          pw.Container(
            decoration: const pw.BoxDecoration(
              border: pw.Border(
                bottom: pw.BorderSide(color: borderGrey, width: 0.8),
              ),
            ),
            child: pw.Row(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Expanded(
                  child: pw.Container(
                    padding: const pw.EdgeInsets.all(8),
                    decoration: pw.BoxDecoration(
                      border: showSecondaryPartyBox
                          ? const pw.Border(right: pw.BorderSide(color: borderGrey, width: 0.8))
                          : null,
                    ),
                    child: pw.Column(
                      crossAxisAlignment: pw.CrossAxisAlignment.start,
                      children: [
                        pw.Text(
                          '$partyBoxTitle:',
                          style: pw.TextStyle(font: bold, fontSize: 8, color: primaryColor),
                        ),
                        pw.SizedBox(height: 2),
                        pw.Text(
                          effectivePartyDisplayName,
                          style: pw.TextStyle(font: bold, fontSize: 9, color: slateDark),
                        ),
                        if (effectivePartyAddress != null && effectivePartyAddress.isNotEmpty)
                          pw.Text(effectivePartyAddress, style: pw.TextStyle(font: regular, fontSize: 8)),
                        if (effectivePartyState != null && effectivePartyState.isNotEmpty)
                          pw.Text('State: $effectivePartyState', style: pw.TextStyle(font: regular, fontSize: 8)),
                        if (effectivePartyGstin != null && effectivePartyGstin.isNotEmpty)
                          pw.RichText(
                            text: pw.TextSpan(children: [
                              pw.TextSpan(text: 'GSTIN: ', style: pw.TextStyle(font: bold, fontSize: 8)),
                              pw.TextSpan(text: effectivePartyGstin, style: pw.TextStyle(font: bold, fontSize: 8, color: primaryColor)),
                            ]),
                          ),
                        if (customSettings.showPan && effectivePartyPan != null && effectivePartyPan.isNotEmpty)
                          pw.Text('PAN: $effectivePartyPan', style: pw.TextStyle(font: regular, fontSize: 8)),
                        if (customSettings.showPhone && effectivePartyPhone != null && effectivePartyPhone.isNotEmpty)
                          pw.Text('Contact: $effectivePartyPhone', style: pw.TextStyle(font: regular, fontSize: 8)),
                        if (effectivePartyEmail != null && effectivePartyEmail.isNotEmpty)
                          pw.Text('Email: $effectivePartyEmail', style: pw.TextStyle(font: regular, fontSize: 8)),
                      ],
                    ),
                  ),
                ),
                if (showSecondaryPartyBox) ...[
                  pw.Expanded(
                    child: pw.Container(
                      padding: const pw.EdgeInsets.all(8),
                      child: pw.Column(
                        crossAxisAlignment: pw.CrossAxisAlignment.start,
                        children: [
                          pw.Text(
                            '$secondaryBoxTitle:',
                            style: pw.TextStyle(font: bold, fontSize: 8, color: primaryColor),
                          ),
                          pw.SizedBox(height: 2),
                          buildSecondaryPartyContent(),
                        ],
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],

        // ==========================================
        // 3. TRANSPORT & STATUTORY STRIP (CONDITIONAL)
        // ==========================================
        if (!isDeliveryChallan &&
            ((vehicleNumber != null && vehicleNumber.trim().isNotEmpty) ||
            (ewayBillNumber != null && ewayBillNumber.trim().isNotEmpty) ||
            (poNumber != null && poNumber.trim().isNotEmpty) ||
            (lrRrNumber != null && lrRrNumber.trim().isNotEmpty))) ...[
          pw.Container(
            padding: const pw.EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            margin: themeStyle == 'billbook_stylish' ? const pw.EdgeInsets.only(bottom: 6) : pw.EdgeInsets.zero,
            decoration: pw.BoxDecoration(
              color: lightGrey,
              borderRadius: themeStyle == 'billbook_stylish' ? const pw.BorderRadius.all(pw.Radius.circular(3)) : null,
              border: themeStyle == 'billbook_stylish'
                  ? pw.Border.all(color: borderGrey, width: 0.5)
                  : const pw.Border(bottom: pw.BorderSide(color: borderGrey, width: 0.8)),
            ),
            child: pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              children: [
                if (vehicleNumber != null && vehicleNumber.trim().isNotEmpty)
                  pw.Text('Vehicle No: ${vehicleNumber.trim().toUpperCase()}', style: pw.TextStyle(font: bold, fontSize: 7.5)),
                if (ewayBillNumber != null && ewayBillNumber.trim().isNotEmpty)
                  pw.Text('E-Way Bill: ${ewayBillNumber.trim()}', style: pw.TextStyle(font: bold, fontSize: 7.5)),
                if (lrRrNumber != null && lrRrNumber.trim().isNotEmpty)
                  pw.Text('LR/Transport No: ${lrRrNumber.trim()}', style: pw.TextStyle(font: regular, fontSize: 7.5)),
                if (poNumber != null && poNumber.trim().isNotEmpty)
                  pw.Text('PO No: ${poNumber.trim()}${poDate != null && poDate.isNotEmpty ? " (${displayDate(poDate)})" : ""}', style: pw.TextStyle(font: regular, fontSize: 7.5)),
              ],
            ),
          ),
        ],

        // ==========================================
        // 4. LINE ITEMS TABLE (MULTI-PAGE CAPABLE)
        // ==========================================
        if (themeStyle == 'gst_tax_pro') ...[
          // GST Tax Pro: Explicit statutory CGST & SGST / IGST columns per line item
          () {
            int gIdx = 0;
            final Map<int, pw.TableColumnWidth> gstProWidths = {};
            final Map<int, pw.Alignment> gstProAligns = {};

            gstProWidths[gIdx] = const pw.FixedColumnWidth(20);
            gstProAligns[gIdx] = pw.Alignment.center;
            gIdx++;

            gstProWidths[gIdx] = const pw.FlexColumnWidth(3.4);
            gstProAligns[gIdx] = pw.Alignment.centerLeft;
            gIdx++;

            if (customSettings.showHsnColumn) {
              gstProWidths[gIdx] = const pw.FixedColumnWidth(38);
              gstProAligns[gIdx] = pw.Alignment.center;
              gIdx++;
            }
            if (customSettings.showUnitColumn) {
              gstProWidths[gIdx] = const pw.FixedColumnWidth(36);
              gstProAligns[gIdx] = pw.Alignment.centerRight;
              gIdx++;
            }
            gstProWidths[gIdx] = const pw.FixedColumnWidth(54);
            gstProAligns[gIdx] = pw.Alignment.centerRight;
            gIdx++;

            if (customSettings.showDiscountColumn) {
              gstProWidths[gIdx] = const pw.FixedColumnWidth(40);
              gstProAligns[gIdx] = pw.Alignment.centerRight;
              gIdx++;
            }

            gstProWidths[gIdx] = const pw.FixedColumnWidth(56);
            gstProAligns[gIdx] = pw.Alignment.centerRight;
            gIdx++;

            if (!isInterState) {
              gstProWidths[gIdx] = const pw.FixedColumnWidth(28);
              gstProAligns[gIdx] = pw.Alignment.center;
              gIdx++;
              gstProWidths[gIdx] = const pw.FixedColumnWidth(50);
              gstProAligns[gIdx] = pw.Alignment.centerRight;
              gIdx++;
              gstProWidths[gIdx] = const pw.FixedColumnWidth(28);
              gstProAligns[gIdx] = pw.Alignment.center;
              gIdx++;
              gstProWidths[gIdx] = const pw.FixedColumnWidth(50);
              gstProAligns[gIdx] = pw.Alignment.centerRight;
              gIdx++;
            } else {
              gstProWidths[gIdx] = const pw.FixedColumnWidth(32);
              gstProAligns[gIdx] = pw.Alignment.center;
              gIdx++;
              gstProWidths[gIdx] = const pw.FixedColumnWidth(46);
              gstProAligns[gIdx] = pw.Alignment.centerRight;
              gIdx++;
            }

            gstProWidths[gIdx] = const pw.FixedColumnWidth(52);
            gstProAligns[gIdx] = pw.Alignment.centerRight;
            gIdx++;

            final proHeaders = [
              '#',
              'Description',
              if (customSettings.showHsnColumn) 'HSN',
              if (customSettings.showUnitColumn) 'Qty',
              'Rate',
              if (customSettings.showDiscountColumn) 'Disc',
              'Taxable',
              if (!isInterState) ...['CGST %', 'CGST', 'SGST %', 'SGST'],
              if (isInterState) ...['IGST %', 'IGST'],
              'Total',
            ];

            return pw.TableHelper.fromTextArray(
              border: pw.TableBorder.all(color: borderGrey, width: 0.5),
              headerDecoration: const pw.BoxDecoration(color: lightGrey),
              headerHeight: 20,
              headerStyle: pw.TextStyle(font: bold, fontSize: 7, color: slateDark),
              cellStyle: pw.TextStyle(font: regular, fontSize: 7, color: slateDark),
              cellPadding: const pw.EdgeInsets.symmetric(horizontal: 3, vertical: 3.5),
              headers: proHeaders,
              columnWidths: gstProWidths,
              cellAlignments: gstProAligns,
              data: List<List<String>>.generate(productLines.length, (i) {
                final line = productLines[i];
                final qtyStr = _qty(line.quantity);
                final unitSuffix = (line.unit != null && line.unit!.trim().isNotEmpty) ? ' ${line.unit!.trim()}' : '';
                final halfTax = line.tax ~/ 2;
                final cgstAmt = isInterState ? 0 : halfTax;
                final sgstAmt = isInterState ? 0 : (line.tax - halfTax);
                final rateHalf = (line.gstRate / 2).toStringAsFixed(line.gstRate % 2 == 0 ? 0 : 1);

                return [
                  '${i + 1}',
                  line.name +
                      (line.batchNumber != null && line.batchNumber!.isNotEmpty ? ' (B: ${line.batchNumber})' : ''),
                  if (customSettings.showHsnColumn) line.hsn ?? '-',
                  if (customSettings.showUnitColumn) '$qtyStr$unitSuffix',
                  money(line.price),
                  if (customSettings.showDiscountColumn)
                    line.discountPercent > 0
                        ? '${_qty(line.discountPercent)}%'
                        : (line.discount > 0 ? money(line.discount) : '-'),
                  money(line.taxable),
                  if (!isInterState) ...[
                    '$rateHalf%',
                    money(cgstAmt),
                    '$rateHalf%',
                    money(sgstAmt),
                  ],
                  if (isInterState) ...[
                    '${gstRateText(line.gstRate)}%',
                    money(line.tax),
                  ],
                  money(line.taxable + line.tax),
                ];
              }),
            );
          }(),
        ] else if (themeStyle == 'billbook_stylish') ...[
          // Billbook Stylish / Balaji Style Table: Soft Pastel Strip Header with Vertical Grid Lines & Subtotal Row
          pw.TableHelper.fromTextArray(
            border: const pw.TableBorder(
              horizontalInside: pw.BorderSide(color: borderGrey, width: 0.5),
              verticalInside: pw.BorderSide(color: borderGrey, width: 0.5),
              bottom: pw.BorderSide(color: borderGrey, width: 0.8),
            ),
            headerDecoration: pw.BoxDecoration(color: softTint),
            headerHeight: 20,
            headerStyle: pw.TextStyle(font: bold, fontSize: 8, color: slateDark),
            cellStyle: pw.TextStyle(font: regular, fontSize: 8, color: slateDark),
            cellPadding: const pw.EdgeInsets.symmetric(horizontal: 4, vertical: 4),
            headers: [
              'S.NO.',
              'ITEMS',
              if (customSettings.showHsnColumn) 'HSN',
              if (customSettings.showUnitColumn) 'QTY.',
              'RATE',
              if (customSettings.showDiscountColumn) 'DISC.',
              if (customSettings.showTaxColumn) 'TAX',
              'AMOUNT',
            ],
            columnWidths: tableColWidths,
            cellAlignments: tableCellAlignments,
            data: [
              ...List<List<String>>.generate(productLines.length, (i) {
                final line = productLines[i];
                final qtyStr = _qty(line.quantity);
                final unitSuffix = (line.unit != null && line.unit!.trim().isNotEmpty) ? ' ${line.unit!.trim()}' : '';
                return [
                  '${i + 1}',
                  line.name +
                      (line.batchNumber != null && line.batchNumber!.isNotEmpty ? ' (B: ${line.batchNumber})' : '') +
                      (line.serialNumber != null && line.serialNumber!.isNotEmpty ? ' (S: ${line.serialNumber})' : ''),
                  if (customSettings.showHsnColumn) line.hsn ?? '-',
                  if (customSettings.showUnitColumn) '$qtyStr$unitSuffix',
                  money(line.price),
                  if (customSettings.showDiscountColumn)
                    line.discountPercent > 0
                        ? '${_qty(line.discountPercent)}%'
                        : (line.discount > 0 ? money(line.discount) : '-'),
                  if (customSettings.showTaxColumn) '${money(line.tax)}\n(${gstRateText(line.gstRate)}%)',
                  money(line.taxable + line.tax),
                ];
              }),
              [
                '',
                'SUBTOTAL',
                if (customSettings.showHsnColumn) '',
                if (customSettings.showUnitColumn) _qty(productLines.fold(0.0, (sum, l) => sum + l.quantity)),
                '',
                if (customSettings.showDiscountColumn) '',
                if (customSettings.showTaxColumn) money(productLines.fold(0, (sum, l) => sum + l.tax)),
                money(productLines.fold(0, (sum, l) => sum + l.taxable + l.tax)),
              ],
            ],
          ),
        ] else if (themeStyle == 'modern_minimal') ...[
          // Modern Minimal: Clean Borderless Table
          pw.TableHelper.fromTextArray(
            border: const pw.TableBorder(
              top: pw.BorderSide(color: borderGrey, width: 0.8),
              bottom: pw.BorderSide(color: borderGrey, width: 0.8),
              horizontalInside: pw.BorderSide(color: PdfColor.fromInt(0xFFF1F5F9), width: 0.5),
            ),
            headerDecoration: const pw.BoxDecoration(color: PdfColors.white),
            headerHeight: 20,
            headerStyle: pw.TextStyle(font: bold, fontSize: 8, color: slateDark),
            cellStyle: pw.TextStyle(font: regular, fontSize: 8, color: slateDark),
            cellPadding: const pw.EdgeInsets.symmetric(horizontal: 4, vertical: 4),
            headers: [
              'S.N.',
              'Items & Description',
              if (customSettings.showHsnColumn) 'HSN/SAC',
              if (customSettings.showUnitColumn) 'Qty',
              'Rate',
              if (customSettings.showDiscountColumn) 'Disc',
              if (customSettings.showTaxColumn) 'Tax %',
              'Amount',
            ],
            columnWidths: tableColWidths,
            cellAlignments: tableCellAlignments,
            data: List<List<String>>.generate(productLines.length, (i) {
              final line = productLines[i];
              final qtyStr = _qty(line.quantity);
              final unitSuffix = (line.unit != null && line.unit!.trim().isNotEmpty) ? ' ${line.unit!.trim()}' : '';
              return [
                '${i + 1}',
                line.name +
                    (line.batchNumber != null && line.batchNumber!.isNotEmpty ? ' (B: ${line.batchNumber})' : ''),
                if (customSettings.showHsnColumn) line.hsn ?? '-',
                if (customSettings.showUnitColumn) '$qtyStr$unitSuffix',
                money(line.price),
                if (customSettings.showDiscountColumn)
                  line.discountPercent > 0
                      ? '${_qty(line.discountPercent)}%'
                      : (line.discount > 0 ? money(line.discount) : '-'),
                if (customSettings.showTaxColumn) '${gstRateText(line.gstRate)}%',
                money(line.taxable + line.tax),
              ];
            }),
          ),
        ] else ...[
          // Classic Grid & Compact POS Table
          pw.TableHelper.fromTextArray(
            border: pw.TableBorder.all(color: borderGrey, width: 0.5),
            headerDecoration: const pw.BoxDecoration(color: lightGrey),
            headerHeight: isCompactPos ? 18 : 22,
            headerStyle: pw.TextStyle(font: bold, fontSize: isCompactPos ? 7.5 : 8, color: slateDark),
            cellStyle: pw.TextStyle(font: regular, fontSize: isCompactPos ? 7.5 : 8, color: slateDark),
            cellPadding: pw.EdgeInsets.symmetric(horizontal: isCompactPos ? 3 : 4, vertical: isCompactPos ? 2.5 : 4),
            headers: [
              'S.N.',
              'Items & Description',
              if (customSettings.showHsnColumn) 'HSN/SAC',
              if (customSettings.showUnitColumn) 'Qty',
              'Rate',
              if (customSettings.showDiscountColumn) 'Disc',
              if (customSettings.showTaxColumn) 'Tax %',
              'Amount',
            ],
            columnWidths: tableColWidths,
            cellAlignments: tableCellAlignments,
            data: List<List<String>>.generate(productLines.length, (i) {
              final line = productLines[i];
              final qtyStr = _qty(line.quantity);
              final unitSuffix = (line.unit != null && line.unit!.trim().isNotEmpty) ? ' ${line.unit!.trim()}' : '';
              return [
                '${i + 1}',
                line.name +
                    (line.batchNumber != null && line.batchNumber!.isNotEmpty ? ' (B: ${line.batchNumber})' : '') +
                    (line.serialNumber != null && line.serialNumber!.isNotEmpty ? ' (S: ${line.serialNumber})' : ''),
                if (customSettings.showHsnColumn) line.hsn ?? '-',
                if (customSettings.showUnitColumn) '$qtyStr$unitSuffix',
                money(line.price),
                if (customSettings.showDiscountColumn)
                  line.discountPercent > 0
                      ? '${_qty(line.discountPercent)}%'
                      : (line.discount > 0 ? money(line.discount) : '-'),
                if (customSettings.showTaxColumn) '${gstRateText(line.gstRate)}%',
                money(line.taxable + line.tax),
              ];
            }),
          ),
        ],

        // ==========================================
        // 5. HSN/SAC TAX BREAKDOWN TABLE (STATUTORY)
        // Strictly placed immediately following the Line Items Table
        // ==========================================
        if (customSettings.showHsnSummaryTable && hsnBreakupList.isNotEmpty && !isDeliveryChallan) ...[
          pw.SizedBox(height: 6),
          pw.TableHelper.fromTextArray(
            border: pw.TableBorder.all(color: borderGrey, width: 0.5),
            headerDecoration: pw.BoxDecoration(color: softTint),
            headerHeight: 18,
            headerStyle: pw.TextStyle(font: bold, fontSize: 7, color: slateDark),
            cellStyle: pw.TextStyle(font: regular, fontSize: 7),
            cellPadding: const pw.EdgeInsets.symmetric(horizontal: 4, vertical: 2),
            headers: [
              'HSN/SAC',
              'Taxable Value',
              if (!isInterState) 'CGST Rate',
              if (!isInterState) 'CGST Amt',
              if (!isInterState) 'SGST Rate',
              if (!isInterState) 'SGST Amt',
              if (isInterState) 'IGST Rate',
              if (isInterState) 'IGST Amt',
              'Total Tax Amount',
            ],
            cellAlignments: {
              0: pw.Alignment.centerLeft,
              1: pw.Alignment.centerRight,
              if (!isInterState) 2: pw.Alignment.center,
              if (!isInterState) 3: pw.Alignment.centerRight,
              if (!isInterState) 4: pw.Alignment.center,
              if (!isInterState) 5: pw.Alignment.centerRight,
              if (isInterState) 2: pw.Alignment.center,
              if (isInterState) 3: pw.Alignment.centerRight,
              if (!isInterState) 6: pw.Alignment.centerRight,
              if (isInterState) 4: pw.Alignment.centerRight,
            },
            data: [
              ...hsnBreakupList.map((h) => [
                h.hsn,
                money(h.taxable),
                if (!isInterState) '${(h.gstRate / 2).toStringAsFixed(1)}%',
                if (!isInterState) money(h.cgst),
                if (!isInterState) '${(h.gstRate / 2).toStringAsFixed(1)}%',
                if (!isInterState) money(h.sgst),
                if (isInterState) '${gstRateText(h.gstRate)}%',
                if (isInterState) money(h.igst),
                money(h.totalTax),
              ]),
              [
                'Total',
                money(hsnBreakupList.fold(0, (sum, i) => sum + i.taxable)),
                if (!isInterState) '',
                if (!isInterState) money(hsnBreakupList.fold(0, (sum, i) => sum + i.cgst)),
                if (!isInterState) '',
                if (!isInterState) money(hsnBreakupList.fold(0, (sum, i) => sum + i.sgst)),
                if (isInterState) '',
                if (isInterState) money(hsnBreakupList.fold(0, (sum, i) => sum + i.igst)),
                money(hsnBreakupList.fold(0, (sum, i) => sum + i.totalTax)),
              ],
            ],
          ),
        ],

        // ==========================================
        // 6. FINANCIAL SUBTOTALS, CHARGES & AMOUNT IN WORDS
        // ==========================================
        () {
          final pw.Widget calcColumn;
          if (isDeliveryChallan) {
            calcColumn = pw.Column(
              children: [
                _calcRow('Total Items Dispatched', '${productLines.length}', bold, slateDark),
                _calcRow('Total Quantity', _qty(productLines.fold(0.0, (sum, l) => sum + l.quantity)), bold, slateDark),
                if (subtotal > 0) ...[
                  pw.Divider(color: borderGrey, thickness: 0.5),
                  pw.Container(
                    padding: const pw.EdgeInsets.symmetric(vertical: 3.5, horizontal: 6),
                    decoration: pw.BoxDecoration(
                      color: softTint,
                      borderRadius: const pw.BorderRadius.all(pw.Radius.circular(2)),
                    ),
                    child: pw.Row(
                      mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                      children: [
                        pw.Text(
                          'Total Declared Value',
                          style: pw.TextStyle(
                            font: bold,
                            fontSize: 9,
                            color: primaryColor,
                          ),
                        ),
                        pw.Text(
                          money(total),
                          style: pw.TextStyle(
                            font: bold,
                            fontSize: 9,
                            color: primaryColor,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            );
          } else {
            calcColumn = pw.Column(
              children: [
                if (subtotal != taxable)
                  _calcRow('Subtotal', money(subtotal), regular, slateDark),
                if (discount > 0)
                  _calcRow('Total Discount', '- ${money(discount)}', regular, PdfColors.green800),
                _calcRow('Taxable Amount', money(taxable), regular, slateDark),
                if (!isInterState) ...[
                  if (cgst > 0) _calcRow('CGST', money(cgst), regular, slateDark),
                  if (sgst > 0) _calcRow('SGST', money(sgst), regular, slateDark),
                ] else ...[
                  if (igst > 0) _calcRow('IGST', money(igst), regular, slateDark),
                ],
                for (final c in effectiveCharges)
                  _calcRow(
                    c.name + (c.gstRate > 0 ? ' (incl. ${gstRateText(c.gstRate)}% GST)' : ''),
                    money(c.totalAmount),
                    regular,
                    slateDark,
                  ),
                if (roundOff != 0)
                  _calcRow('Round Off', (roundOff > 0 ? '+ ' : '') + money(roundOff), regular, slateMuted),
                pw.Divider(color: borderGrey, thickness: 0.5),
                pw.Container(
                  padding: const pw.EdgeInsets.symmetric(vertical: 3.5, horizontal: 6),
                  decoration: pw.BoxDecoration(
                    color: softTint,
                    borderRadius: const pw.BorderRadius.all(pw.Radius.circular(2)),
                  ),
                  child: pw.Row(
                    mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                    children: [
                      pw.Text(
                        isPurchaseBill ? 'Total Bill Amount' : 'Total Amount',
                        style: pw.TextStyle(
                          font: bold,
                          fontSize: 9.5,
                          color: primaryColor,
                        ),
                      ),
                      pw.Text(
                        money(total),
                        style: pw.TextStyle(
                          font: bold,
                          fontSize: 9.5,
                          color: primaryColor,
                        ),
                      ),
                    ],
                  ),
                ),
                pw.SizedBox(height: 3),
                _calcRow(
                  isPurchaseBill ? 'Amount Paid' : 'Received Amount',
                  money(total - outstandingPaise),
                  regular,
                  PdfColors.green800,
                ),
                if (outstandingPaise > 0)
                  _calcRow('Balance Due', money(outstandingPaise), bold, PdfColors.red800)
                else
                  _calcRow('Payment Status', 'PAID IN FULL', bold, PdfColors.green800),
                if (paymentMode != null && paymentMode.isNotEmpty)
                  _calcRow('Payment Mode', paymentMode.toUpperCase(), regular, slateMuted),
              ],
            );
          }

          final amountInWordsWidget = pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              pw.Text(
                isDeliveryChallan
                    ? 'Total Declared Value (in words)'
                    : (isPurchaseBill ? 'Total Bill Amount (in words)' : 'Total Amount (in words)'),
                style: pw.TextStyle(font: bold, fontSize: 7.5, color: slateDark),
              ),
              pw.SizedBox(height: 2),
              pw.Text(
                _amountInWords(total),
                style: pw.TextStyle(font: bold, fontSize: 8, color: slateDark),
              ),
              if (isDeliveryChallan) ...[
                pw.SizedBox(height: 5),
                pw.Text(
                  'Item Summary : ${productLines.length} item(s) dispatched  |  Total Qty: ${_qty(productLines.fold(0.0, (sum, l) => sum + l.quantity))}',
                  style: pw.TextStyle(font: bold, fontSize: 7, color: slateDark),
                ),
              ],
              if (notes != null && notes.trim().isNotEmpty) ...[
                pw.SizedBox(height: 6),
                pw.Text(
                  isPurchaseBill ? 'Vendor Notes & Ref:' : (isDeliveryChallan ? 'Dispatch Instructions:' : 'Special Notes:'),
                  style: pw.TextStyle(font: bold, fontSize: 7, color: slateMuted),
                ),
                pw.SizedBox(height: 1),
                pw.Text(notes.trim(), style: pw.TextStyle(font: regular, fontSize: 6.5, color: slateMuted)),
              ],
            ],
          );

          return pw.Container(
            decoration: pw.BoxDecoration(
              border: themeStyle == 'modern_minimal'
                  ? const pw.Border(
                      top: pw.BorderSide(color: borderGrey, width: 0.8),
                      bottom: pw.BorderSide(color: borderGrey, width: 0.8),
                    )
                  : const pw.Border(
                      bottom: pw.BorderSide(color: borderGrey, width: 0.8),
                    ),
            ),
            child: pw.Row(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                // LEFT CONTAINER: Total in Words & Notes
                pw.Expanded(
                  flex: 3,
                  child: pw.Container(
                    padding: const pw.EdgeInsets.all(8),
                    decoration: themeStyle == 'modern_minimal'
                        ? null
                        : const pw.BoxDecoration(
                            border: pw.Border(
                              right: pw.BorderSide(color: borderGrey, width: 0.8),
                            ),
                          ),
                    child: amountInWordsWidget,
                  ),
                ),

                // RIGHT CONTAINER: Calculations
                pw.Expanded(
                  flex: 2,
                  child: pw.Container(
                    padding: const pw.EdgeInsets.all(8),
                    child: calcColumn,
                  ),
                ),
              ],
            ),
          );
        }(),

        // ==========================================
        // 7. FINAL BOTTOM CLOSING CONTAINER
        // (Bank Details, UPI QR, Terms & Signatory)
        // Positioned at the very end of the invoice contents
        // ==========================================
        () {
          final hasBank = customSettings.showBankDetails &&
              bankAccount != null &&
              !isDeliveryChallan &&
              !isPurchaseBill &&
              !isDebitNote;
          final hasQr = customSettings.showUpiQr &&
              !isPurchaseBill &&
              !isPurchaseOrder &&
              !isDeliveryChallan &&
              !isDebitNote &&
              upiUri != null;
          final hasBankOrQr = hasBank || hasQr;

          final effectiveChallanTerms = isDeliveryChallan
              ? (termsText != null && termsText.trim().isNotEmpty
                  ? termsText.trim()
                  : 'This Delivery Challan is issued under Rule 55 of CGST Rules, 2017 for goods dispatch (not for sale / commercial invoice issued separately).')
              : termsText?.trim();

          final showT = effectiveChallanTerms != null && effectiveChallanTerms.isNotEmpty;
          final showD = !isDeliveryChallan &&
              customSettings.showDeclaration &&
              customSettings.declarationText.trim().isNotEmpty;
          final hasTermsOrDec = showT || showD;
          final hasSig = customSettings.showSignatureBox;

          // Delivery Challan Special BillBook Layout: Rule 55 Declaration & Dual Signatures (Receiver & Sender)
          if (isDeliveryChallan) {
            return pw.Container(
              margin: const pw.EdgeInsets.only(top: 6),
              decoration: pw.BoxDecoration(
                border: pw.Border.all(color: borderGrey, width: 0.8),
              ),
              child: pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: [
                  if (showT)
                    pw.Container(
                      width: double.infinity,
                      padding: const pw.EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      decoration: const pw.BoxDecoration(
                        color: lightGrey,
                        border: pw.Border(bottom: pw.BorderSide(color: borderGrey, width: 0.6)),
                      ),
                      child: pw.Text(
                        'Statutory Declaration (Rule 55 CGST): $effectiveChallanTerms',
                        style: pw.TextStyle(font: regular, fontSize: 6.5, color: slateDark),
                      ),
                    ),
                  pw.Row(
                    crossAxisAlignment: pw.CrossAxisAlignment.start,
                    children: [
                      pw.Expanded(
                        flex: 3,
                        child: pw.Container(
                          padding: const pw.EdgeInsets.all(8),
                          decoration: const pw.BoxDecoration(
                            border: pw.Border(right: pw.BorderSide(color: borderGrey, width: 0.8)),
                          ),
                          child: pw.Column(
                            crossAxisAlignment: pw.CrossAxisAlignment.start,
                            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                            children: [
                              pw.Text('Receiver\'s Acknowledgment & Stamp',
                                  style: pw.TextStyle(font: bold, fontSize: 8, color: slateDark)),
                              pw.SizedBox(height: 3),
                              pw.Text(
                                'Received the specified goods in sound condition and correct quantity.',
                                style: pw.TextStyle(font: regular, fontSize: 6.5, color: slateMuted),
                              ),
                              pw.SizedBox(height: 24),
                              pw.Row(
                                mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                                children: [
                                  pw.Text('Receiver\'s Signature: ________________',
                                      style: pw.TextStyle(font: regular, fontSize: 7, color: slateDark)),
                                  pw.Text('Date: ____________',
                                      style: pw.TextStyle(font: regular, fontSize: 7, color: slateMuted)),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),
                      pw.Expanded(
                        flex: 2,
                        child: pw.Container(
                          padding: const pw.EdgeInsets.all(8),
                          child: pw.Column(
                            crossAxisAlignment: pw.CrossAxisAlignment.center,
                            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                            children: [
                              pw.Text(
                                'For : ${getEffectiveBusinessName(business, customSettings).toUpperCase()}',
                                style: pw.TextStyle(font: bold, fontSize: 7.5, color: slateDark),
                                textAlign: pw.TextAlign.center,
                              ),
                              pw.SizedBox(height: 6),
                              if (signatureImage != null)
                                pw.Container(
                                  height: 38,
                                  child: pw.Image(signatureImage, fit: pw.BoxFit.contain),
                                )
                              else
                                pw.Container(
                                  height: 28,
                                  margin: const pw.EdgeInsets.symmetric(vertical: 4),
                                ),
                              pw.Text(
                                business.signatureText.isNotEmpty ? business.signatureText : 'Authorized Signatory / Dispatcher',
                                style: pw.TextStyle(font: regular, fontSize: 7.5, color: slateDark),
                                textAlign: pw.TextAlign.center,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            );
          }

          if (!hasBankOrQr && !hasTermsOrDec && !hasSig) return pw.SizedBox();

          // Bank Details & UPI QR Block (matching Mahadev page 3 & Balaji)
          pw.Widget buildBankDetailsBlock() {
            return pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Text('Bank Details', style: pw.TextStyle(font: bold, fontSize: 8, color: slateDark)),
                pw.SizedBox(height: 4),
                pw.Row(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: [
                    if (hasQr) ...[
                      pw.Column(
                        children: [
                          scannableQr(upiUri, 84),
                          pw.SizedBox(height: 2),
                          pw.Container(
                            padding: const pw.EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                            decoration: const pw.BoxDecoration(
                              color: PdfColor.fromInt(0xFF16A34A),
                              borderRadius: pw.BorderRadius.all(pw.Radius.circular(2)),
                            ),
                            child: pw.Text('UPI SCAN TO PAY', style: pw.TextStyle(font: bold, fontSize: 5, color: PdfColors.white)),
                          ),
                        ],
                      ),
                      pw.SizedBox(width: 8),
                    ],
                    if (hasBank)
                      pw.Expanded(
                        child: pw.Column(
                          crossAxisAlignment: pw.CrossAxisAlignment.start,
                          children: [
                            pw.RichText(
                              text: pw.TextSpan(children: [
                                pw.TextSpan(text: 'Name: ', style: pw.TextStyle(font: regular, fontSize: 7, color: slateDark)),
                                pw.TextSpan(text: bankAccount.accountName ?? getEffectiveBusinessName(business, customSettings), style: pw.TextStyle(font: bold, fontSize: 7, color: slateDark)),
                              ]),
                            ),
                            pw.RichText(
                              text: pw.TextSpan(children: [
                                pw.TextSpan(text: 'Bank: ', style: pw.TextStyle(font: regular, fontSize: 7, color: slateDark)),
                                pw.TextSpan(text: bankAccount.bankName, style: pw.TextStyle(font: regular, fontSize: 7, color: slateDark)),
                              ]),
                            ),
                            pw.RichText(
                              text: pw.TextSpan(children: [
                                pw.TextSpan(text: 'Account No: ', style: pw.TextStyle(font: regular, fontSize: 7, color: slateDark)),
                                pw.TextSpan(text: bankAccount.accountNumber, style: pw.TextStyle(font: bold, fontSize: 7, color: slateDark)),
                              ]),
                            ),
                            if (bankAccount.ifsc != null && bankAccount.ifsc!.isNotEmpty)
                              pw.RichText(
                                text: pw.TextSpan(children: [
                                  pw.TextSpan(text: 'IFSC Code: ', style: pw.TextStyle(font: regular, fontSize: 7, color: slateDark)),
                                  pw.TextSpan(text: bankAccount.ifsc!, style: pw.TextStyle(font: bold, fontSize: 7, color: slateDark)),
                                ]),
                              ),
                            if (bankAccount.accountType.isNotEmpty)
                              pw.RichText(
                                text: pw.TextSpan(children: [
                                  pw.TextSpan(text: 'A/C Type: ', style: pw.TextStyle(font: regular, fontSize: 7, color: slateDark)),
                                  pw.TextSpan(text: bankAccount.accountType, style: pw.TextStyle(font: regular, fontSize: 7, color: slateDark)),
                                ]),
                              ),
                          ],
                        ),
                      ),
                  ],
                ),
              ],
            );
          }

          // Terms and Conditions Block
          pw.Widget buildTermsBlock() {
            final termsText = effectiveChallanTerms;
            return pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                if (showT && termsText != null && termsText.isNotEmpty) ...[
                  pw.Text(
                    isPurchaseBill ? 'Purchase Terms & Conditions' : 'Terms and conditions',
                    style: pw.TextStyle(font: bold, fontSize: 8, color: slateDark),
                  ),
                  pw.SizedBox(height: 3),
                  pw.Text(
                    termsText,
                    style: pw.TextStyle(font: regular, fontSize: 6.5, color: slateDark, lineSpacing: 1.1),
                  ),
                  if (showD) pw.SizedBox(height: 4),
                ],
                if (showD) ...[
                  pw.Text('Declaration:', style: pw.TextStyle(font: bold, fontSize: 7, color: slateMuted)),
                  pw.SizedBox(height: 1),
                  pw.Text(
                    customSettings.declarationText.trim(),
                    style: pw.TextStyle(font: regular, fontSize: 6.5, color: slateMuted, lineSpacing: 1.1),
                  ),
                ],
              ],
            );
          }

          // Signatory Block
          pw.Widget buildSignatoryBlock() {
            return pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.center,
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              children: [
                pw.Text(
                  isPurchaseBill
                      ? 'Verified / Authorized Signatory'
                      : 'For : ${getEffectiveBusinessName(business, customSettings).toUpperCase()}',
                  style: pw.TextStyle(font: bold, fontSize: 7.5, color: slateDark),
                  textAlign: pw.TextAlign.center,
                ),
                pw.SizedBox(height: 6),
                if (signatureImage != null)
                  pw.Container(
                    height: 38,
                    child: pw.Image(signatureImage, fit: pw.BoxFit.contain),
                  )
                else
                  pw.Container(
                    height: 28,
                    margin: const pw.EdgeInsets.symmetric(vertical: 4),
                  ),
                pw.Text(
                  isPurchaseBill
                      ? (business.signatureText.isNotEmpty ? business.signatureText : 'Goods Inward / Receiver')
                      : (business.signatureText.isNotEmpty ? business.signatureText : 'Authorized Signatory'),
                  style: pw.TextStyle(font: regular, fontSize: 7.5, color: slateDark),
                  textAlign: pw.TextAlign.center,
                ),
              ],
            );
          }

          final List<pw.Widget> columns = [];

          if (customSettings.bankQrPlacement == 'right' && hasBankOrQr) {
            if (hasTermsOrDec) {
              columns.add(
                pw.Expanded(
                  flex: 3,
                  child: pw.Container(
                    padding: const pw.EdgeInsets.all(8),
                    decoration: const pw.BoxDecoration(
                      border: pw.Border(right: pw.BorderSide(color: borderGrey, width: 0.8)),
                    ),
                    child: buildTermsBlock(),
                  ),
                ),
              );
            }
            if (hasSig) {
              columns.add(
                pw.Expanded(
                  flex: 2,
                  child: pw.Container(
                    padding: const pw.EdgeInsets.all(8),
                    decoration: const pw.BoxDecoration(
                      border: pw.Border(right: pw.BorderSide(color: borderGrey, width: 0.8)),
                    ),
                    child: buildSignatoryBlock(),
                  ),
                ),
              );
            }
            columns.add(
              pw.Expanded(
                flex: 3,
                child: pw.Container(
                  padding: const pw.EdgeInsets.all(8),
                  child: buildBankDetailsBlock(),
                ),
              ),
            );
          } else if (hasBankOrQr) {
            // Default: Bank details & QR on left (as in Balaji & Mahadev Page 3)
            columns.add(
              pw.Expanded(
                flex: 3,
                child: pw.Container(
                  padding: const pw.EdgeInsets.all(8),
                  decoration: (hasTermsOrDec || hasSig)
                      ? const pw.BoxDecoration(
                          border: pw.Border(right: pw.BorderSide(color: borderGrey, width: 0.8)),
                        )
                      : null,
                  child: buildBankDetailsBlock(),
                ),
              ),
            );
            if (hasTermsOrDec) {
              columns.add(
                pw.Expanded(
                  flex: 3,
                  child: pw.Container(
                    padding: const pw.EdgeInsets.all(8),
                    decoration: hasSig
                        ? const pw.BoxDecoration(
                            border: pw.Border(right: pw.BorderSide(color: borderGrey, width: 0.8)),
                          )
                        : null,
                    child: buildTermsBlock(),
                  ),
                ),
              );
            }
            if (hasSig) {
              columns.add(
                pw.Expanded(
                  flex: 2,
                  child: pw.Container(
                    padding: const pw.EdgeInsets.all(8),
                    child: buildSignatoryBlock(),
                  ),
                ),
              );
            }
          } else {
            // Non-banking vouchers (Purchase Bill, PO, Debit Notes): Clean 2-column Terms/Inward and Signature
            if (hasTermsOrDec) {
              columns.add(
                pw.Expanded(
                  flex: 3,
                  child: pw.Container(
                    padding: const pw.EdgeInsets.all(8),
                    decoration: const pw.BoxDecoration(
                      border: pw.Border(right: pw.BorderSide(color: borderGrey, width: 0.8)),
                    ),
                    child: buildTermsBlock(),
                  ),
                ),
              );
            } else {
              columns.add(
                pw.Expanded(
                  flex: 3,
                  child: pw.Container(
                    padding: const pw.EdgeInsets.all(8),
                    decoration: const pw.BoxDecoration(
                      border: pw.Border(right: pw.BorderSide(color: borderGrey, width: 0.8)),
                    ),
                    child: pw.Column(
                      crossAxisAlignment: pw.CrossAxisAlignment.start,
                      children: [
                        pw.Text(
                          isPurchaseBill ? 'Inward Verification' : 'Order Verification',
                          style: pw.TextStyle(font: bold, fontSize: 8, color: slateDark),
                        ),
                        pw.SizedBox(height: 3),
                        pw.Text(
                          isPurchaseBill
                              ? 'All goods listed in this purchase bill have been verified against vendor delivery and entered in stock ledger.'
                              : 'This purchase order is confirmed for delivery as per agreed commercial specifications.',
                          style: pw.TextStyle(font: regular, fontSize: 6.5, color: slateMuted),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            }
            if (hasSig) {
              columns.add(
                pw.Expanded(
                  flex: 2,
                  child: pw.Container(
                    padding: const pw.EdgeInsets.all(8),
                    child: buildSignatoryBlock(),
                  ),
                ),
              );
            }
          }

          return pw.Container(
            margin: const pw.EdgeInsets.only(top: 6),
            decoration: pw.BoxDecoration(
              border: pw.Border.all(color: borderGrey, width: 0.8),
            ),
            child: pw.Row(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: columns,
            ),
          );
        }(),
      ],
    ),
  );

  return doc.save();
}

pw.Widget _calcRow(String label, String value, pw.Font font, PdfColor color) {
  return pw.Padding(
    padding: const pw.EdgeInsets.symmetric(vertical: 1.5),
    child: pw.Row(
      mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
      children: [
        pw.Text(label, style: pw.TextStyle(font: font, fontSize: 7.5, color: color)),
        pw.Text(value, style: pw.TextStyle(font: font, fontSize: 7.5, color: color)),
      ],
    ),
  );
}

/// Builds thermal receipt format for portable POS printers.
Future<Uint8List> buildThermalReceiptPdf({
  required Business business,
  required String title,
  required String number,
  required String date,
  String? dueDate,
  String? partyName,
  String? partyAddress,
  required List<InvoiceLine> lines,
  List<InvoiceCharge> charges = const [],
  required int subtotal,
  required int discount,
  required int taxable,
  required int igst,
  required int cgst,
  required int sgst,
  required int roundOff,
  required int total,
  required int outstandingPaise,
  String? notes,
  InvoicePaperSize paperSize = InvoicePaperSize.roll80mm,
  InvoiceCustomizationSettings? settings,
  String? upiUri,
  String? signedQr,
}) async {
  final doc = pw.Document();
  final mono = pw.Font.courier();
  final monoBold = pw.Font.courierBold();
  final is58 = paperSize == InvoicePaperSize.roll58mm;
  final fontSize = is58 ? 7.5 : 8.5;
  final titleSize = is58 ? 10.5 : 12.0;

  String money(int paise) => formatPaisePdf(paise, prefixRs: true);

  doc.addPage(
    pw.Page(
      pageFormat: paperSize.format,
      build: (context) => pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.stretch,
        children: [
          pw.Center(
            child: pw.Text(
              getEffectiveBusinessName(business, settings).toUpperCase(),
              style: pw.TextStyle(font: monoBold, fontSize: titleSize),
              textAlign: pw.TextAlign.center,
            ),
          ),
          if (business.address != null && business.address!.isNotEmpty)
            pw.Center(
              child: pw.Text(
                business.address!,
                style: pw.TextStyle(font: mono, fontSize: fontSize - 1),
                textAlign: pw.TextAlign.center,
              ),
            ),
          if (business.gstin != null && business.gstin!.isNotEmpty)
            pw.Center(
              child: pw.Text(
                'GSTIN: ${business.gstin!}',
                style: pw.TextStyle(font: mono, fontSize: fontSize - 0.5),
                textAlign: pw.TextAlign.center,
              ),
            ),
          pw.Divider(thickness: 0.5, borderStyle: pw.BorderStyle.dashed),
          pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            children: [
              pw.Text('Bill: $number', style: pw.TextStyle(font: monoBold, fontSize: fontSize)),
              pw.Text(displayDate(date), style: pw.TextStyle(font: mono, fontSize: fontSize)),
            ],
          ),
          if (partyName != null && partyName.isNotEmpty)
            pw.Text('Party: $partyName', style: pw.TextStyle(font: mono, fontSize: fontSize)),
          if (partyAddress != null && partyAddress.isNotEmpty)
            pw.Text('Addr: $partyAddress', style: pw.TextStyle(font: mono, fontSize: fontSize - 1)),
          pw.Divider(thickness: 0.5, borderStyle: pw.BorderStyle.dashed),
          ...lines.map(
            (l) => pw.Padding(
              padding: const pw.EdgeInsets.symmetric(vertical: 1.5),
              child: pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.stretch,
                children: [
                  pw.Text(l.name, style: pw.TextStyle(font: monoBold, fontSize: fontSize)),
                  pw.Row(
                    mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                    children: [
                      pw.Text(
                        '${_qty(l.quantity)} × ${money(l.price)}',
                        style: pw.TextStyle(font: mono, fontSize: fontSize - 0.5),
                      ),
                      pw.Text(money(l.taxable + l.tax), style: pw.TextStyle(font: monoBold, fontSize: fontSize)),
                    ],
                  ),
                ],
              ),
            ),
          ),
          pw.Divider(thickness: 0.5, borderStyle: pw.BorderStyle.dashed),
          pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            children: [
              pw.Text('Taxable', style: pw.TextStyle(font: mono, fontSize: fontSize)),
              pw.Text(money(taxable), style: pw.TextStyle(font: mono, fontSize: fontSize)),
            ],
          ),
          if (cgst > 0)
            pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              children: [
                pw.Text('CGST', style: pw.TextStyle(font: mono, fontSize: fontSize)),
                pw.Text(money(cgst), style: pw.TextStyle(font: mono, fontSize: fontSize)),
              ],
            ),
          if (sgst > 0)
            pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              children: [
                pw.Text('SGST', style: pw.TextStyle(font: mono, fontSize: fontSize)),
                pw.Text(money(sgst), style: pw.TextStyle(font: mono, fontSize: fontSize)),
              ],
            ),
          if (igst > 0)
            pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              children: [
                pw.Text('IGST', style: pw.TextStyle(font: mono, fontSize: fontSize)),
                pw.Text(money(igst), style: pw.TextStyle(font: mono, fontSize: fontSize)),
              ],
            ),
          for (final c in charges)
            pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              children: [
                pw.Text(c.name, style: pw.TextStyle(font: mono, fontSize: fontSize)),
                pw.Text(money(c.totalAmount), style: pw.TextStyle(font: mono, fontSize: fontSize)),
              ],
            ),
          pw.Divider(thickness: 1),
          pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            children: [
              pw.Text('TOTAL', style: pw.TextStyle(font: monoBold, fontSize: fontSize + 2)),
              pw.Text(money(total), style: pw.TextStyle(font: monoBold, fontSize: fontSize + 2)),
            ],
          ),
          if (upiUri != null && upiUri.isNotEmpty) ...[
            pw.SizedBox(height: 8),
            pw.Center(child: scannableQr(upiUri, is58 ? 96 : 116)),
            pw.Center(child: pw.Text('Scan to pay ${money(outstandingPaise)} by UPI',
                style: pw.TextStyle(font: monoBold, fontSize: fontSize))),
          ],
          if (signedQr != null && signedQr.isNotEmpty) ...[
            pw.SizedBox(height: 8),
            pw.Center(child: scannableQr(signedQr, is58 ? 148 : 196)),
            pw.Center(child: pw.Text('e-Invoice QR', style: pw.TextStyle(font: mono, fontSize: fontSize))),
          ],
          pw.SizedBox(height: 6),
          pw.Center(
            child: pw.Text(
              'Thank You! Visit Again.',
              style: pw.TextStyle(font: mono, fontSize: fontSize),
            ),
          ),
        ],
      ),
    ),
  );

  return doc.save();
}

Future<Uint8List> buildInvoicePdf({
  required Business business,
  required Invoice invoice,
  Customer? customer,
  BankAccount? bankAccount,
  InvoicePaperSize paperSize = InvoicePaperSize.a4,
  InvoiceCustomizationSettings? settings,
}) async {
  customer ??= (invoice.customerId != null && business.id != null)
      ? await Repository.instance.customer(business.id!, invoice.customerId!)
      : null;

  bankAccount ??= (business.bankAccountId != null)
      ? await Repository.instance.getBankAccount(business.bankAccountId!)
      : (business.id != null
          ? (await Repository.instance.bankAccounts(business.id!)).where((b) => !b.inactive).firstOrNull
          : null);

  settings ??= business.id != null
      ? await Repository.instance.getInvoiceCustomizationSettings(business.id!)
      : null;

  if (paperSize == InvoicePaperSize.roll58mm || paperSize == InvoicePaperSize.roll80mm) {
    return buildThermalReceiptPdf(
      business: business,
      title: 'Tax Invoice',
      number: invoice.number,
      date: invoice.date,
      dueDate: invoice.dueDate,
      partyName: invoice.customerName ?? customer?.name,
      partyAddress: invoice.billingAddress ?? customer?.billingAddress ?? customer?.address,
      lines: invoice.lines,
      charges: invoice.charges,
      subtotal: invoice.subtotal,
      discount: invoice.discount,
      taxable: invoice.taxable,
      igst: invoice.igst,
      cgst: invoice.cgst,
      sgst: invoice.sgst,
      roundOff: invoice.roundOff,
      total: invoice.total,
      outstandingPaise: invoice.outstanding.paise,
      notes: invoice.notes,
      paperSize: paperSize,
      upiUri: (settings?.showUpiQr ?? true)
          ? generateUpiPaymentUri(
              business: business,
              invoiceNumber: invoice.number,
              amountPaise: invoice.outstanding.paise,
              customSettings: settings,
            )
          : null,
      signedQr: invoice.customFields['signed_qr_code']?.toString(),
    );
  }

  return buildDocumentPdf(
    business: business,
    title: 'Tax Invoice',
    number: invoice.number,
    date: invoice.date,
    dueDate: invoice.dueDate,
    customer: customer,
    partyName: invoice.customerName ?? customer?.name,
    partyPhone: (invoice.customerPhone != null && invoice.customerPhone!.trim().isNotEmpty)
        ? invoice.customerPhone!.trim()
        : customer?.phone,
    partyAddress: (invoice.billingAddress != null && invoice.billingAddress!.trim().isNotEmpty)
        ? invoice.billingAddress!.trim()
        : (customer?.billingAddress ?? customer?.address),
    partyGstin: (invoice.customerGstin != null && invoice.customerGstin!.trim().isNotEmpty)
        ? invoice.customerGstin!.trim()
        : customer?.gstin,
    partyState: customer?.state,
    lines: invoice.lines,
    charges: invoice.charges,
    subtotal: invoice.subtotal,
    discount: invoice.discount,
    taxable: invoice.taxable,
    igst: invoice.igst,
    cgst: invoice.cgst,
    sgst: invoice.sgst,
    roundOff: invoice.roundOff,
    total: invoice.total,
    outstandingPaise: invoice.outstanding.paise,
    notes: invoice.notes,
    termsText: (invoice.notes != null && invoice.notes!.trim().isNotEmpty)
        ? invoice.notes
        : (business.termsSales != null && business.termsSales!.trim().isNotEmpty
            ? business.termsSales
            : null),
    bankAccount: bankAccount,
    pageFormat: paperSize.format,
    settings: settings,
    shipToName: (invoice.shipToName != null && invoice.shipToName!.trim().isNotEmpty)
        ? invoice.shipToName!.trim()
        : (invoice.customerName ?? customer?.name),
    shipToAddress: (invoice.shipToAddress != null && invoice.shipToAddress!.trim().isNotEmpty)
        ? invoice.shipToAddress!.trim()
        : (customer?.shippingAddress ?? invoice.billingAddress ?? customer?.billingAddress ?? customer?.address),
    shipToState: (invoice.shipToState != null && invoice.shipToState!.trim().isNotEmpty)
        ? invoice.shipToState!.trim()
        : customer?.state,
    shipToPincode: (invoice.shipToPincode != null && invoice.shipToPincode!.trim().isNotEmpty)
        ? invoice.shipToPincode!.trim()
        : customer?.pin,
    placeOfSupply: invoice.placeOfSupply,
    poNumber: invoice.poNumber,
    poDate: invoice.poDate,
    vehicleNumber: invoice.vehicleNumber,
    ewayBillNumber: invoice.ewayBillNumber,
    lrRrNumber: invoice.lrRrNumber,
    reverseCharge: invoice.reverseCharge,
    customFieldsJson: invoice.customFieldsJson,
    irn: invoice.irn,
  );
}

Future<void> printInvoice({
  required Business business,
  required Invoice invoice,
  Customer? customer,
  BankAccount? bankAccount,
  InvoicePaperSize paperSize = InvoicePaperSize.a4,
  InvoiceCustomizationSettings? settings,
}) async {
  final bytes = await buildInvoicePdf(
    business: business,
    invoice: invoice,
    customer: customer,
    bankAccount: bankAccount,
    paperSize: paperSize,
    settings: settings,
  );
  await Printing.layoutPdf(
    onLayout: (_) async => bytes,
    name: '${invoice.number}.pdf',
  );
}

Future<void> shareInvoice({
  required Business business,
  required Invoice invoice,
  Customer? customer,
  BankAccount? bankAccount,
  InvoicePaperSize paperSize = InvoicePaperSize.a4,
  InvoiceCustomizationSettings? settings,
}) async {
  final bytes = await buildInvoicePdf(
    business: business,
    invoice: invoice,
    customer: customer,
    bankAccount: bankAccount,
    paperSize: paperSize,
    settings: settings,
  );
  await Printing.sharePdf(bytes: bytes, filename: '${invoice.number}.pdf');
}

/// Generates the canonical commercial sample invoice PDF used for live previews across settings and customization.
Future<Uint8List> generateCommercialSamplePdf({
  required Business business,
  InvoiceCustomizationSettings? settings,
  BankAccount? bankAccount,
}) async {
  final currentSettings = settings ??
      (business.id != null
          ? await Repository.instance.getInvoiceCustomizationSettings(business.id!)
          : InvoiceCustomizationSettings());

  bankAccount ??= (business.bankAccountId != null)
      ? await Repository.instance.getBankAccount(business.bankAccountId!)
      : (business.id != null
          ? (await Repository.instance.bankAccounts(business.id!)).where((b) => !b.inactive).firstOrNull
          : null);

  final sampleLines = [
    InvoiceLine(
      name: 'Premium Ceramic Floor Tiles 600x600',
      hsn: '6907',
      gstRate: 18,
      quantity: 120,
      price: 45000,
      taxable: 4576300,
      tax: 823700,
      unit: 'BOX',
      discount: 250000,
      discountPercent: 5.0,
    ),
    InvoiceLine(
      name: 'Epoxy Grout Adhesive (5 KG)',
      hsn: '3214',
      gstRate: 18,
      quantity: 15,
      price: 65000,
      taxable: 826200,
      tax: 148800,
      unit: 'PAC',
    ),
    InvoiceLine(
      name: 'Waterproof Acrylic Sealer (10 LTR)',
      hsn: '3824',
      gstRate: 18,
      quantity: 5,
      price: 180000,
      taxable: 762700,
      tax: 137300,
      unit: 'CAN',
    ),
  ];

  final effectiveTitle = (currentSettings.customTitleOverride != null && currentSettings.customTitleOverride!.trim().isNotEmpty)
      ? currentSettings.customTitleOverride!.trim()
      : 'TAX INVOICE';

  final effectiveTerms = (business.termsSales != null && business.termsSales!.trim().isNotEmpty)
      ? business.termsSales
      : currentSettings.declarationText;

  return buildDocumentPdf(
    business: business,
    title: effectiveTitle,
    number: '${business.invoicePrefix.isNotEmpty ? business.invoicePrefix : "INV"}-2026-0042',
    date: DateTime.now().toIso8601String().substring(0, 10),
    dueDate: DateTime.now().add(const Duration(days: 15)).toIso8601String().substring(0, 10),
    partyName: 'Balaji Enterprises Pvt Ltd',
    partyAddress: 'Plot 45, Industrial Growth Centre, Phase II',
    partyGstin: '16GPZPD6335F1ZH',
    partyState: 'Tripura',
    partyPhone: '+91 98765 43210',
    lines: sampleLines,
    subtotal: 7300000,
    discount: 250000,
    taxable: 6165200,
    igst: 0,
    cgst: 554900,
    sgst: 554900,
    roundOff: 0,
    total: 7275000,
    outstandingPaise: 2275000,
    notes: 'Payment due within 15 days of invoice date.',
    termsText: effectiveTerms,
    bankAccount: bankAccount,
    settings: currentSettings,
    shipToName: currentSettings.showShipTo ? 'Balaji Logistics Hub - Warehouse 3' : null,
    shipToAddress: currentSettings.showShipTo ? 'NH-44 Bypass Road, Bodhjungnagar' : null,
    shipToState: currentSettings.showShipTo ? 'Tripura' : null,
    shipToPincode: currentSettings.showShipTo ? '799008' : null,
    placeOfSupply: 'Tripura',
    vehicleNumber: currentSettings.showVehicleDetails ? 'TR 01 AA 2026' : null,
    ewayBillNumber: currentSettings.showVehicleDetails ? '241829038472' : null,
    poNumber: currentSettings.showPoDetails ? 'PO-98421' : null,
    poDate: currentSettings.showPoDetails ? DateTime.now().toIso8601String().substring(0, 10) : null,
  );
}

/// Interactive dialog for previewing invoices across screens
Future<void> showInvoicePreviewModal(
  BuildContext context, {
  required Business business,
  InvoiceCustomizationSettings? settings,
  BankAccount? bankAccount,
  Future<Uint8List> Function()? pdfBuilder,
  String title = 'Invoice Preview',
  String? filename,
}) {
  final Future<Uint8List> Function() effectiveBuilder = pdfBuilder ??
      () => generateCommercialSamplePdf(
            business: business,
            settings: settings,
            bankAccount: bankAccount,
          );

  return showDialog<void>(
    context: context,
    builder: (ctx) => Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      clipBehavior: Clip.antiAlias,
      child: Scaffold(
        appBar: AppBar(
          title: Text(title, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
          leading: IconButton(
            icon: const Icon(Icons.close_rounded),
            onPressed: () => Navigator.pop(ctx),
          ),
          actions: [
            IconButton(
              icon: const Icon(Icons.share_outlined),
              tooltip: 'Share',
              onPressed: () async {
                final bytes = await effectiveBuilder();
                final safeFilename = filename ?? '${title.replaceAll(RegExp(r'[^\w\.-]'), '_')}.pdf';
                await Printing.sharePdf(bytes: bytes, filename: safeFilename);
              },
            ),
            IconButton(
              icon: const Icon(Icons.print_outlined),
              tooltip: 'Print',
              onPressed: () async {
                final bytes = await effectiveBuilder();
                final safeName = filename ?? '$title.pdf';
                await Printing.layoutPdf(onLayout: (_) async => bytes, name: safeName);
              },
            ),
          ],
        ),
        body: PdfPreview(
          build: (format) => effectiveBuilder(),
          allowPrinting: true,
          allowSharing: true,
          canChangeOrientation: false,
          canChangePageFormat: false,
          canDebug: false,
          previewPageMargin: const EdgeInsets.all(8),
        ),
      ),
    ),
  );
}

Future<Uint8List> buildQuotationPdf({
  required Business business,
  required Quotation quotation,
  Customer? customer,
  BankAccount? bankAccount,
  InvoicePaperSize paperSize = InvoicePaperSize.a4,
  InvoiceCustomizationSettings? settings,
}) async {
  customer ??= (quotation.customerId != null && business.id != null)
      ? await Repository.instance.customer(business.id!, quotation.customerId!)
      : null;

  bankAccount ??= (business.bankAccountId != null)
      ? await Repository.instance.getBankAccount(business.bankAccountId!)
      : (business.id != null
          ? (await Repository.instance.bankAccounts(business.id!)).where((b) => !b.inactive).firstOrNull
          : null);

  settings ??= business.id != null
      ? await Repository.instance.getInvoiceCustomizationSettings(business.id!)
      : null;

  return buildDocumentPdf(
    business: business,
    title: quotation.isProforma ? 'Proforma Invoice' : 'Quotation',
    number: quotation.number,
    date: quotation.date,
    dueDate: quotation.expiryDate,
    customer: customer,
    partyName: quotation.customerName,
    partyPhone: customer?.phone,
    partyAddress: customer?.billingAddress ?? customer?.address,
    partyGstin: customer?.gstin,
    partyState: customer?.state,
    lines: quotation.lines,
    subtotal: quotation.subtotal,
    discount: quotation.discount,
    taxable: quotation.taxable,
    igst: quotation.igst,
    cgst: quotation.cgst,
    sgst: quotation.sgst,
    roundOff: 0,
    total: quotation.total,
    outstandingPaise: quotation.total,
    notes: quotation.notes,
    termsText: business.termsQuotation,
    bankAccount: bankAccount,
    pageFormat: paperSize.format,
    settings: settings,
  );
}

Future<void> printQuotation({
  required Business business,
  required Quotation quotation,
  Customer? customer,
  BankAccount? bankAccount,
  InvoicePaperSize paperSize = InvoicePaperSize.a4,
  InvoiceCustomizationSettings? settings,
}) async {
  final bytes = await buildQuotationPdf(
    business: business,
    quotation: quotation,
    customer: customer,
    bankAccount: bankAccount,
    paperSize: paperSize,
    settings: settings,
  );
  await Printing.layoutPdf(
    onLayout: (_) async => bytes,
    name: '${quotation.number}.pdf',
  );
}

Future<void> shareQuotation({
  required Business business,
  required Quotation quotation,
  Customer? customer,
  BankAccount? bankAccount,
  InvoicePaperSize paperSize = InvoicePaperSize.a4,
  InvoiceCustomizationSettings? settings,
}) async {
  final bytes = await buildQuotationPdf(
    business: business,
    quotation: quotation,
    customer: customer,
    bankAccount: bankAccount,
    paperSize: paperSize,
    settings: settings,
  );
  await Printing.sharePdf(bytes: bytes, filename: '${quotation.number}.pdf');
}

Future<Uint8List> buildReturnPdf({
  required Business business,
  required TransactionReturn returnInvoice,
  Customer? customer,
  InvoicePaperSize paperSize = InvoicePaperSize.a4,
  InvoiceCustomizationSettings? settings,
}) async {
  Customer? partyAsCustomer = customer;
  if (partyAsCustomer == null && returnInvoice.partyId != null && business.id != null) {
    if (returnInvoice.partyType == 'customer') {
      partyAsCustomer = await Repository.instance.customer(business.id!, returnInvoice.partyId!);
    } else {
      final supp = await Repository.instance.supplier(business.id!, returnInvoice.partyId!);
      if (supp != null) {
        partyAsCustomer = Customer(
          id: supp.id,
          name: supp.name,
          phone: supp.phone,
          address: supp.address,
          state: supp.state,
          gstin: supp.gstin,
        );
      }
    }
  }

  settings ??= business.id != null
      ? await Repository.instance.getInvoiceCustomizationSettings(business.id!)
      : null;

  final isCredit = returnInvoice.partyType == 'customer';
  final title = isCredit ? 'Credit Note' : 'Debit Note';

  final partyState = partyAsCustomer?.state?.trim().toLowerCase();
  final bizState = business.state?.trim().toLowerCase();
  final isInterState = partyState != null &&
      partyState.isNotEmpty &&
      bizState != null &&
      bizState.isNotEmpty &&
      partyState != bizState;
  final igst = isInterState ? returnInvoice.tax : 0;
  final cgst = isInterState ? 0 : returnInvoice.tax ~/ 2;
  final sgst = isInterState ? 0 : returnInvoice.tax - (returnInvoice.tax ~/ 2);

  return buildDocumentPdf(
    business: business,
    title: title,
    number: returnInvoice.number,
    date: returnInvoice.date,
    customer: partyAsCustomer,
    partyName: returnInvoice.partyName,
    partyPhone: partyAsCustomer?.phone,
    partyAddress: partyAsCustomer?.billingAddress ?? partyAsCustomer?.address,
    partyGstin: partyAsCustomer?.gstin,
    partyState: partyAsCustomer?.state,
    lines: returnInvoice.lines,
    subtotal: returnInvoice.subtotal,
    discount: 0,
    taxable: returnInvoice.taxable,
    igst: igst,
    cgst: cgst,
    sgst: sgst,
    roundOff: 0,
    total: returnInvoice.total,
    outstandingPaise: returnInvoice.total,
    notes: returnInvoice.reason,
    pageFormat: paperSize.format,
    settings: settings,
  );
}

Future<void> printReturn({
  required Business business,
  required TransactionReturn returnInvoice,
  Customer? customer,
  InvoicePaperSize paperSize = InvoicePaperSize.a4,
  InvoiceCustomizationSettings? settings,
}) async {
  final bytes = await buildReturnPdf(
    business: business,
    returnInvoice: returnInvoice,
    customer: customer,
    paperSize: paperSize,
    settings: settings,
  );
  await Printing.layoutPdf(
    onLayout: (_) async => bytes,
    name: '${returnInvoice.number}.pdf',
  );
}

Future<void> shareReturn({
  required Business business,
  required TransactionReturn returnInvoice,
  Customer? customer,
  InvoicePaperSize paperSize = InvoicePaperSize.a4,
  InvoiceCustomizationSettings? settings,
}) async {
  final bytes = await buildReturnPdf(
    business: business,
    returnInvoice: returnInvoice,
    customer: customer,
    paperSize: paperSize,
    settings: settings,
  );
  await Printing.sharePdf(bytes: bytes, filename: '${returnInvoice.number}.pdf');
}

Future<Uint8List> buildSalesOrderPdf({
  required Business business,
  required SalesOrder order,
  Customer? customer,
  BankAccount? bankAccount,
  InvoicePaperSize paperSize = InvoicePaperSize.a4,
  InvoiceCustomizationSettings? settings,
}) async {
  customer ??= (order.customerId != null && business.id != null)
      ? await Repository.instance.customer(business.id!, order.customerId!)
      : null;

  bankAccount ??= (business.bankAccountId != null)
      ? await Repository.instance.getBankAccount(business.bankAccountId!)
      : (business.id != null
          ? (await Repository.instance.bankAccounts(business.id!)).where((b) => !b.inactive).firstOrNull
          : null);

  settings ??= business.id != null
      ? await Repository.instance.getInvoiceCustomizationSettings(business.id!)
      : null;

  int subtotal = 0;
  int taxable = 0;
  int tax = 0;
  for (final l in order.lines) {
    if (l.taxable == 0 && l.tax == 0 && l.price > 0) {
      final lineSub = (l.price * l.quantity).round();
      final lineDisc = l.discount > 0 ? l.discount : (l.discountPercent > 0 ? (lineSub * l.discountPercent / 100).round() : 0);
      l.taxable = lineSub - lineDisc;
      l.tax = l.gstRate > 0 ? (l.taxable * (l.gstRate / 100)).round() : 0;
    }
    subtotal += (l.price * l.quantity).round();
    taxable += l.taxable;
    tax += l.tax;
  }

  final partyState = (customer?.state ?? '').trim().toLowerCase();
  final bizState = (business.state ?? '').trim().toLowerCase();
  final isInterState = partyState.isNotEmpty &&
      bizState.isNotEmpty &&
      partyState != bizState;
  final igst = isInterState ? tax : 0;
  final cgst = isInterState ? 0 : tax ~/ 2;
  final sgst = isInterState ? 0 : tax - (tax ~/ 2);

  return buildDocumentPdf(
    business: business,
    title: 'Sales Order',
    number: order.number,
    date: order.date,
    dueDate: order.dueDate,
    customer: customer,
    partyName: order.customerName,
    partyPhone: customer?.phone,
    partyAddress: customer?.billingAddress ?? customer?.address,
    partyGstin: customer?.gstin,
    partyState: customer?.state,
    lines: order.lines,
    subtotal: subtotal,
    discount: 0,
    taxable: taxable,
    igst: igst,
    cgst: cgst,
    sgst: sgst,
    roundOff: 0,
    total: order.total,
    outstandingPaise: order.total,
    notes: order.notes,
    termsText: business.termsSales,
    bankAccount: bankAccount,
    pageFormat: paperSize.format,
    settings: settings,
  );
}

Future<void> printSalesOrder({
  required Business business,
  required SalesOrder order,
  Customer? customer,
  BankAccount? bankAccount,
  InvoicePaperSize paperSize = InvoicePaperSize.a4,
  InvoiceCustomizationSettings? settings,
}) async {
  final bytes = await buildSalesOrderPdf(
    business: business,
    order: order,
    customer: customer,
    bankAccount: bankAccount,
    paperSize: paperSize,
    settings: settings,
  );
  await Printing.layoutPdf(
    onLayout: (_) async => bytes,
    name: '${order.number}.pdf',
  );
}

Future<void> shareSalesOrder({
  required Business business,
  required SalesOrder order,
  Customer? customer,
  BankAccount? bankAccount,
  InvoicePaperSize paperSize = InvoicePaperSize.a4,
  InvoiceCustomizationSettings? settings,
}) async {
  final bytes = await buildSalesOrderPdf(
    business: business,
    order: order,
    customer: customer,
    bankAccount: bankAccount,
    paperSize: paperSize,
    settings: settings,
  );
  await Printing.sharePdf(bytes: bytes, filename: '${order.number}.pdf');
}

Future<Uint8List> buildPurchaseOrderPdf({
  required Business business,
  required PurchaseOrder order,
  Supplier? supplier,
  InvoicePaperSize paperSize = InvoicePaperSize.a4,
  InvoiceCustomizationSettings? settings,
}) async {
  supplier ??= (order.supplierId != null && business.id != null)
      ? await Repository.instance.supplier(business.id!, order.supplierId!)
      : null;

  settings ??= business.id != null
      ? await Repository.instance.getInvoiceCustomizationSettings(business.id!)
      : null;

  Customer? partyAsCustomer;
  if (supplier != null) {
    partyAsCustomer = Customer(
      id: supplier.id,
      name: supplier.name,
      phone: supplier.phone,
      address: supplier.address,
      state: supplier.state,
      gstin: supplier.gstin,
    );
  }

  int subtotal = 0;
  int taxable = 0;
  int tax = 0;
  for (final l in order.lines) {
    if (l.taxable == 0 && l.tax == 0 && l.price > 0) {
      final lineSub = (l.price * l.quantity).round();
      final lineDisc = l.discount > 0 ? l.discount : (l.discountPercent > 0 ? (lineSub * l.discountPercent / 100).round() : 0);
      l.taxable = lineSub - lineDisc;
      l.tax = l.gstRate > 0 ? (l.taxable * (l.gstRate / 100)).round() : 0;
    }
    subtotal += (l.price * l.quantity).round();
    taxable += l.taxable;
    tax += l.tax;
  }

  final partyState = (supplier?.state ?? '').trim().toLowerCase();
  final bizState = (business.state ?? '').trim().toLowerCase();
  final isInterState = partyState.isNotEmpty &&
      bizState.isNotEmpty &&
      partyState != bizState;
  final igst = isInterState ? tax : 0;
  final cgst = isInterState ? 0 : tax ~/ 2;
  final sgst = isInterState ? 0 : tax - (tax ~/ 2);

  return buildDocumentPdf(
    business: business,
    title: 'Purchase Order',
    number: order.number,
    date: order.date,
    dueDate: order.expectedDate,
    customer: partyAsCustomer,
    partyName: order.supplierName ?? supplier?.name,
    partyPhone: supplier?.phone,
    partyAddress: supplier?.address,
    partyGstin: supplier?.gstin,
    partyState: supplier?.state,
    lines: order.lines,
    subtotal: subtotal,
    discount: 0,
    taxable: taxable,
    igst: igst,
    cgst: cgst,
    sgst: sgst,
    roundOff: 0,
    total: order.total,
    outstandingPaise: order.total,
    notes: order.notes,
    termsText: business.termsPurchase,
    pageFormat: paperSize.format,
    settings: settings,
  );
}

Future<void> printPurchaseOrder({
  required Business business,
  required PurchaseOrder order,
  Supplier? supplier,
  InvoicePaperSize paperSize = InvoicePaperSize.a4,
  InvoiceCustomizationSettings? settings,
}) async {
  final bytes = await buildPurchaseOrderPdf(
    business: business,
    order: order,
    supplier: supplier,
    paperSize: paperSize,
    settings: settings,
  );
  await Printing.layoutPdf(
    onLayout: (_) async => bytes,
    name: '${order.number}.pdf',
  );
}

Future<void> sharePurchaseOrder({
  required Business business,
  required PurchaseOrder order,
  Supplier? supplier,
  InvoicePaperSize paperSize = InvoicePaperSize.a4,
  InvoiceCustomizationSettings? settings,
}) async {
  final bytes = await buildPurchaseOrderPdf(
    business: business,
    order: order,
    supplier: supplier,
    paperSize: paperSize,
    settings: settings,
  );
  await Printing.sharePdf(bytes: bytes, filename: '${order.number}.pdf');
}

Future<Uint8List> buildPurchaseBillPdf({
  required Business business,
  required PurchaseBill purchase,
  Supplier? supplier,
  InvoicePaperSize paperSize = InvoicePaperSize.a4,
  InvoiceCustomizationSettings? settings,
}) async {
  supplier ??= (purchase.supplierId != null && business.id != null)
      ? await Repository.instance.supplier(business.id!, purchase.supplierId!)
      : null;

  settings ??= business.id != null
      ? await Repository.instance.getInvoiceCustomizationSettings(business.id!)
      : null;

  final sName = purchase.supplierName ?? supplier?.name ?? 'Vendor';
  final sPhone = purchase.supplierPhone ?? supplier?.phone;
  final sAddress = purchase.supplierAddress ?? supplier?.address;
  final sGstin = purchase.supplierGstin ?? supplier?.gstin;
  final sState = supplier?.state;

  Customer? partyAsCustomer;
  if (supplier != null || sAddress != null || sPhone != null || sGstin != null) {
    partyAsCustomer = Customer(
      id: supplier?.id,
      name: sName,
      phone: sPhone,
      address: sAddress,
      state: sState,
      gstin: sGstin,
    );
  }

  int subtotal = 0;
  int tax = 0;
  for (final l in purchase.lines) {
    if (l.taxable == 0 && l.tax == 0 && l.price > 0) {
      final lineSub = (l.price * l.quantity).round();
      final lineDisc = l.discount > 0 ? l.discount : (l.discountPercent > 0 ? (lineSub * l.discountPercent / 100).round() : 0);
      l.taxable = lineSub - lineDisc;
      l.tax = l.gstRate > 0 ? (l.taxable * (l.gstRate / 100)).round() : 0;
    }
    subtotal += l.taxable;
    tax += l.tax;
  }

  final partyState = (sState ?? '').trim().toLowerCase();
  final bizState = (business.state ?? '').trim().toLowerCase();
  final isInterState = partyState.isNotEmpty &&
      bizState.isNotEmpty &&
      partyState != bizState;
  final igst = isInterState ? tax : 0;
  final cgst = isInterState ? 0 : tax ~/ 2;
  final sgst = isInterState ? 0 : tax - (tax ~/ 2);

  return buildDocumentPdf(
    business: business,
    title: 'Purchase Bill',
    number: purchase.number,
    date: purchase.date,
    customer: partyAsCustomer,
    partyName: sName,
    partyPhone: sPhone,
    partyAddress: sAddress,
    partyGstin: sGstin,
    partyState: sState,
    lines: purchase.lines,
    subtotal: subtotal > 0 ? subtotal : purchase.total,
    discount: 0,
    taxable: subtotal > 0 ? subtotal : purchase.total,
    igst: igst,
    cgst: cgst,
    sgst: sgst,
    roundOff: 0,
    total: purchase.total,
    outstandingPaise: purchase.outstanding,
    paymentMode: purchase.paymentMode,
    notes: purchase.notes,
    termsText: business.termsPurchase,
    pageFormat: paperSize.format,
    settings: settings,
  );
}

Future<void> printPurchaseBill({
  required Business business,
  required PurchaseBill purchase,
  Supplier? supplier,
  InvoicePaperSize paperSize = InvoicePaperSize.a4,
  InvoiceCustomizationSettings? settings,
}) async {
  final bytes = await buildPurchaseBillPdf(
    business: business,
    purchase: purchase,
    supplier: supplier,
    paperSize: paperSize,
    settings: settings,
  );
  await Printing.layoutPdf(
    onLayout: (_) async => bytes,
    name: '${purchase.number}.pdf',
  );
}

Future<void> sharePurchaseBill({
  required Business business,
  required PurchaseBill purchase,
  Supplier? supplier,
  InvoicePaperSize paperSize = InvoicePaperSize.a4,
  InvoiceCustomizationSettings? settings,
}) async {
  final bytes = await buildPurchaseBillPdf(
    business: business,
    purchase: purchase,
    supplier: supplier,
    paperSize: paperSize,
    settings: settings,
  );
  await Printing.sharePdf(bytes: bytes, filename: '${purchase.number}.pdf');
}

Future<Uint8List> buildDeliveryChallanPdf({
  required Business business,
  required DeliveryChallan challan,
  Customer? customer,
  InvoicePaperSize paperSize = InvoicePaperSize.a4,
  InvoiceCustomizationSettings? settings,
}) async {
  customer ??= (challan.customerId != null && business.id != null)
      ? await Repository.instance.customer(business.id!, challan.customerId!)
      : null;

  settings ??= business.id != null
      ? await Repository.instance.getInvoiceCustomizationSettings(business.id!)
      : null;

  int subtotal = 0;
  for (final l in challan.lines) {
    subtotal += l.price * l.quantity.round();
  }

  return buildDocumentPdf(
    business: business,
    title: 'DELIVERY CHALLAN',
    number: challan.number,
    date: challan.date,
    customer: customer,
    partyName: challan.customerName ?? customer?.name,
    partyPhone: customer?.phone,
    partyAddress: challan.address ?? customer?.billingAddress ?? customer?.address,
    partyGstin: customer?.gstin,
    partyState: customer?.state,
    vehicleNumber: challan.vehicleNo,
    lrRrNumber: challan.transportDetails,
    poNumber: challan.invoiceNumber != null && challan.invoiceNumber!.isNotEmpty
        ? 'Ref Invoice: ${challan.invoiceNumber}'
        : null,
    lines: challan.lines,
    subtotal: subtotal,
    discount: 0,
    taxable: subtotal,
    igst: 0,
    cgst: 0,
    sgst: 0,
    roundOff: 0,
    total: subtotal,
    outstandingPaise: 0,
    notes: challan.notes,
    termsText: business.termsChallan,
    pageFormat: paperSize.format,
    settings: settings,
  );
}

Future<void> printDeliveryChallan({
  required Business business,
  required DeliveryChallan challan,
  Customer? customer,
  InvoicePaperSize paperSize = InvoicePaperSize.a4,
  InvoiceCustomizationSettings? settings,
}) async {
  final bytes = await buildDeliveryChallanPdf(
    business: business,
    challan: challan,
    customer: customer,
    paperSize: paperSize,
    settings: settings,
  );
  await Printing.layoutPdf(
    onLayout: (_) async => bytes,
    name: '${challan.number}.pdf',
  );
}

Future<void> shareDeliveryChallan({
  required Business business,
  required DeliveryChallan challan,
  Customer? customer,
  InvoicePaperSize paperSize = InvoicePaperSize.a4,
  InvoiceCustomizationSettings? settings,
}) async {
  final bytes = await buildDeliveryChallanPdf(
    business: business,
    challan: challan,
    customer: customer,
    paperSize: paperSize,
    settings: settings,
  );
  await Printing.sharePdf(bytes: bytes, filename: '${challan.number}.pdf');
}

String _qty(double q) =>
    q == q.roundToDouble() ? q.round().toString() : q.toStringAsFixed(2);

String _amountInWords(int paise) {
  final negative = paise < 0;
  final absPaise = paise.abs();
  final rupees = absPaise ~/ 100;
  final remPaise = absPaise % 100;

  if (rupees == 0 && remPaise == 0) return 'Zero Rupees only';

  const ones = [
    '',
    'One',
    'Two',
    'Three',
    'Four',
    'Five',
    'Six',
    'Seven',
    'Eight',
    'Nine',
    'Ten',
    'Eleven',
    'Twelve',
    'Thirteen',
    'Fourteen',
    'Fifteen',
    'Sixteen',
    'Seventeen',
    'Eighteen',
    'Nineteen'
  ];
  const tens = ['', '', 'Twenty', 'Thirty', 'Forty', 'Fifty', 'Sixty', 'Seventy', 'Eighty', 'Ninety'];

  String two(int n) {
    if (n < 20) return ones[n];
    return '${tens[n ~/ 10]}${n % 10 == 0 ? '' : ' ${ones[n % 10]}'}';
  }

  String three(int n) {
    final h = n ~/ 100;
    final rest = n % 100;
    if (h == 0) return two(rest);
    return '${ones[h]} Hundred${rest > 0 ? ' ${two(rest)}' : ''}';
  }

  final words = <String>[];
  final crore = rupees ~/ 10000000;
  final lakh = (rupees % 10000000) ~/ 100000;
  final thousand = (rupees % 100000) ~/ 1000;
  final hundred = rupees % 1000;
  if (crore > 0) words.add('${two(crore)} Crore');
  if (lakh > 0) words.add('${two(lakh)} Lakh');
  if (thousand > 0) words.add('${two(thousand)} Thousand');
  if (hundred > 0) words.add(three(hundred));

  var result = words.isNotEmpty ? '${words.join(' ')} Rupees' : '';
  if (remPaise > 0) {
    final paiseStr = '${two(remPaise)} Paise';
    if (result.isNotEmpty) {
      result += ' and $paiseStr';
    } else {
      result = paiseStr;
    }
  }
  result = '$result only';
  return negative ? 'Minus $result' : result;
}

Future<Uint8List> _buildA5LandscapeDocumentPdf({
  required pw.Document doc,
  required pw.Font regular,
  required pw.Font bold,
  required Business business,
  required String title,
  required String effectiveTitle,
  required String number,
  required String date,
  String? dueDate,
  Customer? customer,
  required String effectivePartyDisplayName,
  String? effectivePartyAddress,
  String? effectivePartyGstin,
  String? effectivePartyState,
  String? effectivePartyPhone,
  String? effectivePartyPan,
  String? effectivePartyEmail,
  required String effectiveShipToName,
  String? effectiveShipToAddress,
  String? effectiveShipToState,
  String? effectiveShipToPincode,
  required List<InvoiceLine> productLines,
  List<InvoiceCharge> charges = const [],
  required List<InvoiceCharge> effectiveCharges,
  required int subtotal,
  required int discount,
  required int taxable,
  required int igst,
  required int cgst,
  required int sgst,
  required int roundOff,
  required int total,
  required int outstandingPaise,
  String? notes,
  String? termsText,
  BankAccount? bankAccount,
  required InvoiceCustomizationSettings customSettings,
  required String subBadgeLabel,
  pw.MemoryImage? logoImage,
  pw.MemoryImage? signatureImage,
  String? upiUri,
  String? signedQr,
  required String Function(int) money,
  required List<_GstBreakupItem> hsnBreakupList,
  required bool isInterState,
  String? paymentMode,
}) async {
  const a5Format = PdfPageFormat(595.0, 420.0, marginLeft: 16, marginRight: 16, marginTop: 10, marginBottom: 12);
  const royalPurple = PdfColor(0.5176, 0.0431, 0.698); // #840BB2
  const lavenderBg = PdfColor(0.9137, 0.8, 0.9569);   // #E9CCF4
  const slateTag = PdfColor(0.5255, 0.5216, 0.5922);    // #868597

  String formatSlashDate(String? iso) {
    if (iso == null || iso.trim().isEmpty) return '-';
    final parsed = parseIso(iso);
    if (parsed == null) return iso;
    final d = parsed.day.toString().padLeft(2, '0');
    final m = parsed.month.toString().padLeft(2, '0');
    return '$d/$m/${parsed.year}';
  }

  // Calculate table column widths for A5 landscape (usable width ~ 563 pt)
  int colIdx = 0;
  final Map<int, pw.TableColumnWidth> a5ColWidths = {};
  final Map<int, pw.Alignment> a5Aligns = {};

  a5ColWidths[colIdx] = const pw.FixedColumnWidth(30);
  a5Aligns[colIdx] = pw.Alignment.center;
  colIdx++;

  a5ColWidths[colIdx] = const pw.FlexColumnWidth(3.0);
  a5Aligns[colIdx] = pw.Alignment.centerLeft;
  colIdx++;

  if (customSettings.showHsnColumn) {
    a5ColWidths[colIdx] = const pw.FixedColumnWidth(44);
    a5Aligns[colIdx] = pw.Alignment.center;
    colIdx++;
  }

  a5ColWidths[colIdx] = const pw.FixedColumnWidth(42);
  a5Aligns[colIdx] = pw.Alignment.centerRight;
  colIdx++;

  a5ColWidths[colIdx] = const pw.FixedColumnWidth(64);
  a5Aligns[colIdx] = pw.Alignment.centerRight;
  colIdx++;

  if (customSettings.showDiscountColumn) {
    a5ColWidths[colIdx] = const pw.FixedColumnWidth(46);
    a5Aligns[colIdx] = pw.Alignment.centerRight;
    colIdx++;
  }

  if (customSettings.showTaxColumn) {
    a5ColWidths[colIdx] = const pw.FixedColumnWidth(38);
    a5Aligns[colIdx] = pw.Alignment.center;
    colIdx++;
  }

  a5ColWidths[colIdx] = const pw.FixedColumnWidth(65);
  a5Aligns[colIdx] = pw.Alignment.centerRight;
  colIdx++;

  final totalCols = colIdx;

  final a5Headers = [
    'S.NO.',
    'SERVICES',
    if (customSettings.showHsnColumn) 'HSN/SAC',
    'QTY.',
    'RATE',
    if (customSettings.showDiscountColumn) 'DISC.',
    if (customSettings.showTaxColumn) 'TAX',
    'AMOUNT',
  ];

  final List<List<String>> tableData = [];
  for (int i = 0; i < productLines.length; i++) {
    final line = productLines[i];
    final qtyStr = _qty(line.quantity);
    final unitSuffix = (line.unit != null && line.unit!.trim().isNotEmpty) ? ' ${line.unit!.trim()}' : '';
    tableData.add([
      '${i + 1}',
      line.name +
          (line.batchNumber != null && line.batchNumber!.isNotEmpty ? ' (B: ${line.batchNumber})' : '') +
          (line.serialNumber != null && line.serialNumber!.isNotEmpty ? ' (S: ${line.serialNumber})' : ''),
      if (customSettings.showHsnColumn) line.hsn ?? '-',
      '$qtyStr$unitSuffix',
      money(line.price),
      if (customSettings.showDiscountColumn)
        line.discountPercent > 0
            ? '${_qty(line.discountPercent)}%'
            : (line.discount > 0 ? money(line.discount) : '-'),
      if (customSettings.showTaxColumn) '${gstRateText(line.gstRate)}%',
      money(line.taxable + line.tax),
    ]);
  }

  // Extra charges if any
  for (final c in effectiveCharges) {
    final List<String> chargeRow = List.generate(totalCols, (ci) => '');
    chargeRow[1] = c.name + (c.gstRate > 0 ? ' (incl. ${gstRateText(c.gstRate)}% GST)' : '');
    chargeRow[totalCols - 1] = money(c.totalAmount);
    tableData.add(chargeRow);
  }

  // Pre-printed billbook feel: add blank rows if item count is small
  const minBillbookRows = 4;
  final currentRows = productLines.length + effectiveCharges.length;
  final emptyRowCount = (currentRows < minBillbookRows) ? minBillbookRows - currentRows : 0;
  for (int r = 0; r < emptyRowCount; r++) {
    tableData.add(List.generate(totalCols, (ci) => ''));
  }

  // Final subtotal row
  final List<String> totalRow = List.generate(totalCols, (c) => '');
  totalRow[1] = 'TOTAL';
  totalRow[totalCols - 1] = money(total);
  tableData.add(totalRow);
  final totalRowIndex = currentRows + emptyRowCount;

  doc.addPage(
    pw.MultiPage(
      pageTheme: const pw.PageTheme(
        pageFormat: a5Format,
        margin: pw.EdgeInsets.fromLTRB(16, 12, 16, 12),
      ),
      header: (context) => pw.Container(
        margin: const pw.EdgeInsets.only(bottom: 2),
        child: pw.Row(
          mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
          children: [
            pw.Row(
              children: [
                pw.Text(
                  effectiveTitle,
                  style: pw.TextStyle(font: bold, fontSize: 8.5, color: PdfColors.black),
                ),
                pw.SizedBox(width: 8),
                pw.Container(
                  padding: const pw.EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
                  decoration: pw.BoxDecoration(
                    border: pw.Border.all(color: slateTag, width: 0.6),
                    borderRadius: const pw.BorderRadius.all(pw.Radius.circular(2)),
                  ),
                  child: pw.Text(
                    subBadgeLabel,
                    style: pw.TextStyle(font: regular, fontSize: 6.5, color: slateTag),
                  ),
                ),
              ],
            ),
            if (context.pagesCount > 1)
              pw.Text(
                'Page ${context.pageNumber} of ${context.pagesCount}',
                style: pw.TextStyle(font: regular, fontSize: 6.5, color: slateTag),
              )
            else
              pw.SizedBox(),
          ],
        ),
      ),
      build: (context) => [
        // 1. Top Header Box
        pw.Container(
          decoration: const pw.BoxDecoration(
            border: pw.Border(
              top: pw.BorderSide(color: PdfColors.black, width: 0.8),
              left: pw.BorderSide(color: PdfColors.black, width: 0.8),
              right: pw.BorderSide(color: PdfColors.black, width: 0.8),
              bottom: pw.BorderSide(color: PdfColors.black, width: 0.8),
            ),
          ),
          padding: const pw.EdgeInsets.fromLTRB(8, 6, 8, 6),
          child: pw.Row(
            crossAxisAlignment: pw.CrossAxisAlignment.center,
            children: [
              if (logoImage != null)
                pw.Container(
                  width: 44,
                  height: 44,
                  margin: const pw.EdgeInsets.only(right: 8),
                  child: pw.Image(logoImage, fit: pw.BoxFit.contain),
                ),
              pw.Expanded(
                child: pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.center,
                  children: [
                    pw.Text(
                      getEffectiveBusinessName(business, customSettings).toUpperCase(),
                      style: pw.TextStyle(font: bold, fontSize: 13.5, color: royalPurple),
                      textAlign: pw.TextAlign.center,
                    ),
                    if (customSettings.showAddress && (business.address?.isNotEmpty == true || business.city?.isNotEmpty == true))
                      pw.Text(
                        [business.address, business.city, business.state, business.pinCode]
                            .whereType<String>()
                            .where((s) => s.isNotEmpty)
                            .join(', '),
                        style: pw.TextStyle(font: regular, fontSize: 7.5, color: PdfColors.black),
                        textAlign: pw.TextAlign.center,
                      ),
                    pw.Wrap(
                      alignment: pw.WrapAlignment.center,
                      spacing: 8,
                      runSpacing: 2,
                      children: [
                        if (customSettings.showPhone && business.displayInvoicePhone.isNotEmpty)
                          pw.Text('Phone: ${business.displayInvoicePhone}', style: pw.TextStyle(font: regular, fontSize: 7, color: PdfColors.black)),
                        if (customSettings.showEmail && business.displayInvoiceEmail.isNotEmpty)
                          pw.Text('Email: ${business.displayInvoiceEmail}', style: pw.TextStyle(font: regular, fontSize: 7, color: PdfColors.black)),
                        if (customSettings.showGstin && business.gstin?.isNotEmpty == true)
                          pw.Text('GSTIN: ${business.gstin}', style: pw.TextStyle(font: bold, fontSize: 7, color: PdfColors.black)),
                        if (customSettings.showPan && business.pan?.isNotEmpty == true)
                          pw.Text('PAN: ${business.pan}', style: pw.TextStyle(font: regular, fontSize: 7, color: PdfColors.black)),
                      ],
                    ),
                  ],
                ),
              ),
              if (logoImage != null) pw.SizedBox(width: 44),
            ],
          ),
        ),

        // 2. Middle Row: BILL TO & INVOICE DETAILS GRID
        pw.Container(
          decoration: const pw.BoxDecoration(
            border: pw.Border(
              left: pw.BorderSide(color: PdfColors.black, width: 0.8),
              right: pw.BorderSide(color: PdfColors.black, width: 0.8),
              bottom: pw.BorderSide(color: PdfColors.black, width: 0.8),
            ),
          ),
          child: pw.Row(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              // BILL TO Column
              pw.Expanded(
                flex: 3,
                child: pw.Padding(
                  padding: const pw.EdgeInsets.all(6),
                  child: pw.Column(
                    crossAxisAlignment: pw.CrossAxisAlignment.start,
                    children: [
                      pw.Text('BILL TO', style: pw.TextStyle(font: bold, fontSize: 8, color: PdfColors.black)),
                      pw.SizedBox(height: 1),
                      pw.Text(
                        effectivePartyDisplayName,
                        style: pw.TextStyle(font: bold, fontSize: 8.5, color: PdfColors.black),
                      ),
                      if (effectivePartyAddress != null && effectivePartyAddress.isNotEmpty)
                        pw.Text('Address: $effectivePartyAddress', style: pw.TextStyle(font: regular, fontSize: 7, color: PdfColors.black)),
                      pw.Wrap(
                        spacing: 8,
                        runSpacing: 2,
                        children: [
                          if (customSettings.showPhone && effectivePartyPhone != null && effectivePartyPhone.isNotEmpty)
                            pw.Text('Mobile: $effectivePartyPhone', style: pw.TextStyle(font: regular, fontSize: 7, color: PdfColors.black)),
                          if (customSettings.showPan && effectivePartyPan != null && effectivePartyPan.isNotEmpty)
                            pw.Text('PAN: $effectivePartyPan', style: pw.TextStyle(font: regular, fontSize: 7, color: PdfColors.black)),
                          if (customSettings.showGstin && effectivePartyGstin != null && effectivePartyGstin.isNotEmpty)
                            pw.Text('GSTIN: $effectivePartyGstin', style: pw.TextStyle(font: bold, fontSize: 7, color: PdfColors.black)),
                        ],
                      ),
                      if (customSettings.showShipTo && effectiveShipToAddress != null && effectiveShipToAddress != effectivePartyAddress)
                        pw.Text('Ship To: $effectiveShipToName, $effectiveShipToAddress', style: pw.TextStyle(font: regular, fontSize: 6.5, color: PdfColors.black)),
                    ],
                  ),
                ),
              ),
              // INVOICE DETAILS GRID (clean 3-column boxed grid with left border)
              pw.Expanded(
                flex: 2,
                child: pw.Container(
                  decoration: const pw.BoxDecoration(
                    border: pw.Border(
                      left: pw.BorderSide(color: PdfColors.black, width: 0.8),
                    ),
                  ),
                  child: pw.Column(
                    children: [
                      pw.Container(
                        decoration: const pw.BoxDecoration(
                          border: pw.Border(bottom: pw.BorderSide(color: PdfColors.black, width: 0.5)),
                        ),
                        child: pw.Row(
                          children: [
                            pw.Expanded(
                              child: pw.Container(
                                padding: const pw.EdgeInsets.symmetric(vertical: 2.5),
                                alignment: pw.Alignment.center,
                                decoration: const pw.BoxDecoration(
                                  border: pw.Border(right: pw.BorderSide(color: PdfColors.black, width: 0.5)),
                                ),
                                child: pw.Text('Invoice No.', style: pw.TextStyle(font: bold, fontSize: 7, color: PdfColors.black)),
                              ),
                            ),
                            pw.Expanded(
                              child: pw.Container(
                                padding: const pw.EdgeInsets.symmetric(vertical: 2.5),
                                alignment: pw.Alignment.center,
                                decoration: const pw.BoxDecoration(
                                  border: pw.Border(right: pw.BorderSide(color: PdfColors.black, width: 0.5)),
                                ),
                                child: pw.Text('Invoice Date', style: pw.TextStyle(font: bold, fontSize: 7, color: PdfColors.black)),
                              ),
                            ),
                            pw.Expanded(
                              child: pw.Container(
                                padding: const pw.EdgeInsets.symmetric(vertical: 2.5),
                                alignment: pw.Alignment.center,
                                child: pw.Text('Due Date', style: pw.TextStyle(font: bold, fontSize: 7, color: PdfColors.black)),
                              ),
                            ),
                          ],
                        ),
                      ),
                      pw.Row(
                        children: [
                          pw.Expanded(
                            child: pw.Container(
                              padding: const pw.EdgeInsets.symmetric(vertical: 4),
                              alignment: pw.Alignment.center,
                              decoration: const pw.BoxDecoration(
                                border: pw.Border(right: pw.BorderSide(color: PdfColors.black, width: 0.5)),
                              ),
                              child: pw.Text(number, style: pw.TextStyle(font: regular, fontSize: 7.5, color: PdfColors.black)),
                            ),
                          ),
                          pw.Expanded(
                            child: pw.Container(
                              padding: const pw.EdgeInsets.symmetric(vertical: 4),
                              alignment: pw.Alignment.center,
                              decoration: const pw.BoxDecoration(
                                border: pw.Border(right: pw.BorderSide(color: PdfColors.black, width: 0.5)),
                              ),
                              child: pw.Text(formatSlashDate(date), style: pw.TextStyle(font: regular, fontSize: 7.5, color: PdfColors.black)),
                            ),
                          ),
                          pw.Expanded(
                            child: pw.Container(
                              padding: const pw.EdgeInsets.symmetric(vertical: 4),
                              alignment: pw.Alignment.center,
                              child: pw.Text(
                                formatSlashDate(dueDate),
                                style: pw.TextStyle(font: regular, fontSize: 7.5, color: PdfColors.black),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),

        // 3. Line Items Table (Multi-Page Capable)
        pw.TableHelper.fromTextArray(
          border: const pw.TableBorder(
            left: pw.BorderSide(color: PdfColors.black, width: 0.8),
            right: pw.BorderSide(color: PdfColors.black, width: 0.8),
            bottom: pw.BorderSide(color: PdfColors.black, width: 0.8),
            horizontalInside: pw.BorderSide(color: PdfColors.black, width: 0.5),
            verticalInside: pw.BorderSide(color: PdfColors.black, width: 0.5),
          ),
          headerDecoration: const pw.BoxDecoration(color: lavenderBg),
          headerHeight: 18,
          headerStyle: pw.TextStyle(font: bold, fontSize: 7.5, color: PdfColors.black),
          cellStyle: pw.TextStyle(font: regular, fontSize: 7.5, color: PdfColors.black),
          cellPadding: const pw.EdgeInsets.symmetric(horizontal: 4, vertical: 3),
          headers: a5Headers,
          columnWidths: a5ColWidths,
          cellAlignments: a5Aligns,
          data: tableData,
          cellDecoration: (index, data, rowNum) {
            if (rowNum == totalRowIndex) {
              return const pw.BoxDecoration(color: lavenderBg);
            }
            return const pw.BoxDecoration();
          },
        ),

        // 4. Received Amount Row
        pw.Container(
          decoration: const pw.BoxDecoration(
            border: pw.Border(
              left: pw.BorderSide(color: PdfColors.black, width: 0.8),
              right: pw.BorderSide(color: PdfColors.black, width: 0.8),
              bottom: pw.BorderSide(color: PdfColors.black, width: 0.8),
            ),
          ),
          padding: const pw.EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
          child: pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            children: [
              pw.RichText(
                text: pw.TextSpan(
                  children: [
                    pw.TextSpan(
                      text: 'Received Amount:  ',
                      style: pw.TextStyle(font: regular, fontSize: 7.5, color: PdfColors.black),
                    ),
                    pw.TextSpan(
                      text: money(total - outstandingPaise),
                      style: pw.TextStyle(font: bold, fontSize: 7.5, color: PdfColors.black),
                    ),
                    if (outstandingPaise > 0) ...[
                      pw.TextSpan(
                        text: '    Balance Due:  ',
                        style: pw.TextStyle(font: regular, fontSize: 7.5, color: PdfColors.black),
                      ),
                      pw.TextSpan(
                        text: money(outstandingPaise),
                        style: pw.TextStyle(font: bold, fontSize: 7.5, color: PdfColors.red800),
                      ),
                    ],
                  ],
                ),
              ),
              if (paymentMode != null && paymentMode.isNotEmpty)
                pw.Text(
                  'Payment Mode: ${paymentMode.toUpperCase()}',
                  style: pw.TextStyle(font: regular, fontSize: 7, color: PdfColors.black),
                ),
            ],
          ),
        ),

        // 5. Bottom Section: Bank Details & Authorised Signatory
        pw.Container(
          decoration: const pw.BoxDecoration(
            border: pw.Border(
              left: pw.BorderSide(color: PdfColors.black, width: 0.8),
              right: pw.BorderSide(color: PdfColors.black, width: 0.8),
              bottom: pw.BorderSide(color: PdfColors.black, width: 0.8),
            ),
          ),
          child: pw.Row(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              // Bank Details (50% width)
              pw.Expanded(
                flex: 1,
                child: pw.Container(
                  padding: const pw.EdgeInsets.fromLTRB(8, 6, 8, 6),
                  decoration: const pw.BoxDecoration(
                    border: pw.Border(
                      right: pw.BorderSide(color: PdfColors.black, width: 0.8),
                    ),
                  ),
                  child: pw.Column(
                    crossAxisAlignment: pw.CrossAxisAlignment.start,
                    children: [
                      if (bankAccount != null) ...[
                        pw.Text('Bank Details', style: pw.TextStyle(font: bold, fontSize: 8, color: PdfColors.black)),
                        pw.SizedBox(height: 3),
                        pw.Padding(
                          padding: const pw.EdgeInsets.symmetric(vertical: 1),
                          child: pw.Row(
                            children: [
                              pw.SizedBox(
                                width: 62,
                                child: pw.Text('Name:', style: pw.TextStyle(font: regular, fontSize: 7, color: PdfColors.black)),
                              ),
                              pw.Expanded(
                                child: pw.Text(
                                  bankAccount.accountName ?? business.name,
                                  style: pw.TextStyle(font: regular, fontSize: 7, color: PdfColors.black),
                                ),
                              ),
                            ],
                          ),
                        ),
                        pw.Padding(
                          padding: const pw.EdgeInsets.symmetric(vertical: 1),
                          child: pw.Row(
                            children: [
                              pw.SizedBox(
                                width: 62,
                                child: pw.Text('IFSC Code:', style: pw.TextStyle(font: regular, fontSize: 7, color: PdfColors.black)),
                              ),
                              pw.Expanded(
                                child: pw.Text(
                                  bankAccount.ifsc ?? '',
                                  style: pw.TextStyle(font: regular, fontSize: 7, color: PdfColors.black),
                                ),
                              ),
                            ],
                          ),
                        ),
                        pw.Padding(
                          padding: const pw.EdgeInsets.symmetric(vertical: 1),
                          child: pw.Row(
                            children: [
                              pw.SizedBox(
                                width: 62,
                                child: pw.Text('Account No:', style: pw.TextStyle(font: regular, fontSize: 7, color: PdfColors.black)),
                              ),
                              pw.Expanded(
                                child: pw.Text(
                                  bankAccount.accountNumber ?? '',
                                  style: pw.TextStyle(font: regular, fontSize: 7, color: PdfColors.black),
                                ),
                              ),
                            ],
                          ),
                        ),
                        pw.Padding(
                          padding: const pw.EdgeInsets.symmetric(vertical: 1),
                          child: pw.Row(
                            children: [
                              pw.SizedBox(
                                width: 62,
                                child: pw.Text('Bank:', style: pw.TextStyle(font: regular, fontSize: 7, color: PdfColors.black)),
                              ),
                              pw.Expanded(
                                child: pw.Text(
                                  bankAccount.bankName,
                                  style: pw.TextStyle(font: regular, fontSize: 7, color: PdfColors.black),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ] else if (notes != null && notes.isNotEmpty) ...[
                        pw.Text('Notes:', style: pw.TextStyle(font: bold, fontSize: 7.5, color: PdfColors.black)),
                        pw.Text(notes, style: pw.TextStyle(font: regular, fontSize: 7, color: PdfColors.black)),
                      ] else if (termsText != null && termsText.isNotEmpty) ...[
                        pw.Text('Terms & Conditions:', style: pw.TextStyle(font: bold, fontSize: 7.5, color: PdfColors.black)),
                        pw.Text(termsText, style: pw.TextStyle(font: regular, fontSize: 7, color: PdfColors.black)),
                      ],
                      if ((upiUri != null && customSettings.showUpiQr) || (signedQr != null && signedQr.isNotEmpty)) ...[
                        pw.SizedBox(height: 4),
                        pw.Row(
                          crossAxisAlignment: pw.CrossAxisAlignment.end,
                          children: [
                            if (upiUri != null && customSettings.showUpiQr) ...[
                              pw.Column(children: [
                                scannableQr(upiUri, 72),
                                pw.Text('Scan to pay (UPI)', style: pw.TextStyle(font: bold, fontSize: 6.5, color: PdfColors.black)),
                              ]),
                              pw.SizedBox(width: 8),
                            ],
                            if (signedQr != null && signedQr.isNotEmpty)
                              pw.Column(children: [
                                scannableQr(signedQr, 150),
                                pw.Text('e-Invoice QR', style: pw.TextStyle(font: bold, fontSize: 6.5, color: PdfColors.black)),
                              ]),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              // Authorised Signatory (50% width)
              pw.Expanded(
                flex: 1,
                child: pw.Container(
                  padding: const pw.EdgeInsets.fromLTRB(8, 6, 8, 6),
                  child: pw.Column(
                    crossAxisAlignment: pw.CrossAxisAlignment.center,
                    children: [
                      if (signatureImage != null)
                        pw.Container(
                          height: 34,
                          margin: const pw.EdgeInsets.symmetric(vertical: 2),
                          child: pw.Image(signatureImage, fit: pw.BoxFit.contain),
                        )
                      else
                        pw.SizedBox(height: 34),
                      pw.Text('Authorised Signatory For', style: pw.TextStyle(font: regular, fontSize: 7.5, color: PdfColors.black)),
                      pw.Text(
                        getEffectiveBusinessName(business, customSettings).toUpperCase(),
                        style: pw.TextStyle(font: bold, fontSize: 8, color: PdfColors.black),
                        textAlign: pw.TextAlign.center,
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    ),
  );

  return doc.save();
}

String _formatTallyThousands(String digits) {
  if (digits.length <= 3) return digits;
  final last = digits.substring(digits.length - 3);
  var rest = digits.substring(0, digits.length - 3);
  final groups = <String>[];
  while (rest.length > 2) {
    groups.insert(0, rest.substring(rest.length - 2));
    rest = rest.substring(0, rest.length - 2);
  }
  if (rest.isNotEmpty) groups.insert(0, rest);
  return '${groups.join(',')},$last';
}

String _formatTallyAmount(int paise) {
  final negative = paise < 0;
  final abs = paise.abs();
  final whole = abs ~/ 100;
  final fraction = abs % 100;
  final wholeStr = _formatTallyThousands(whole.toString());
  final fracStr = fraction.toString().padLeft(2, '0');
  return '${negative ? '-' : ''}$wholeStr.$fracStr';
}

String _formatTallyQty(double q) {
  final isWhole = q == q.roundToDouble();
  final wholePart = q.truncate().abs();
  final wholeStr = _formatTallyThousands(wholePart.toString());
  if (isWhole) {
    return q < 0 ? '-$wholeStr' : wholeStr;
  }
  final fracStr = (q.abs() - wholePart).toStringAsFixed(2).substring(2);
  final res = '$wholeStr.$fracStr';
  return q < 0 ? '-$res' : res;
}

String _formatTallyDate(String? iso) {
  if (iso == null || iso.trim().isEmpty) return '';
  final parsed = parseIso(iso);
  if (parsed == null) return iso;
  const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  final m = months[parsed.month - 1];
  final y = (parsed.year % 100).toString().padLeft(2, '0');
  return '${parsed.day}-$m-$y';
}

String _formatTallyState(String? state, String? gstin) {
  String? cleanState = (state != null && state.trim().isNotEmpty) ? state.trim() : null;
  String? code;
  if (gstin != null && gstin.length >= 2) {
    final prefix = gstin.substring(0, 2);
    if (int.tryParse(prefix) != null && GstService.stateCodes.containsKey(prefix)) {
      code = prefix;
      cleanState ??= GstService.stateCodes[prefix];
    }
  }
  if (code == null && cleanState != null) {
    for (final entry in GstService.stateCodes.entries) {
      if (entry.value.toLowerCase() == cleanState.toLowerCase()) {
        code = entry.key;
        break;
      }
    }
  }
  cleanState ??= 'Tripura';
  code ??= '16';
  return 'State Name : $cleanState, Code : $code';
}

String _formatTallyWords(int paise) {
  final absPaise = paise.abs();
  final rupees = absPaise ~/ 100;
  final remPaise = absPaise % 100;
  if (rupees == 0 && remPaise == 0) return 'INR Zero Only';

  const ones = [
    '', 'One', 'Two', 'Three', 'Four', 'Five', 'Six', 'Seven', 'Eight', 'Nine',
    'Ten', 'Eleven', 'Twelve', 'Thirteen', 'Fourteen', 'Fifteen', 'Sixteen',
    'Seventeen', 'Eighteen', 'Nineteen'
  ];
  const tens = ['', '', 'Twenty', 'Thirty', 'Forty', 'Fifty', 'Sixty', 'Seventy', 'Eighty', 'Ninety'];

  String two(int n) {
    if (n < 20) return ones[n];
    return '${tens[n ~/ 10]}${n % 10 == 0 ? '' : ' ${ones[n % 10]}'}';
  }

  String three(int n) {
    final h = n ~/ 100;
    final rest = n % 100;
    if (h == 0) return two(rest);
    return '${ones[h]} Hundred${rest > 0 ? ' ${two(rest)}' : ''}';
  }

  final words = <String>[];
  final crore = rupees ~/ 10000000;
  final lakh = (rupees % 10000000) ~/ 100000;
  final thousand = (rupees % 100000) ~/ 1000;
  final hundred = rupees % 1000;
  if (crore > 0) words.add('${two(crore)} Crore');
  if (lakh > 0) words.add('${two(lakh)} Lakh');
  if (thousand > 0) words.add('${two(thousand)} Thousand');
  if (hundred > 0) words.add(three(hundred));

  var result = words.join(' ');
  if (remPaise > 0) {
    result += ' and ${two(remPaise)} Paise';
  }
  return 'INR $result Only';
}

Future<Uint8List> _buildTallyDocumentPdf({
  required pw.Document doc,
  required pw.Font regular,
  required pw.Font bold,
  required Business business,
  required String title,
  required String effectiveTitle,
  required String number,
  required String date,
  String? dueDate,
  Customer? customer,
  String? effectivePartyName,
  String? effectivePartyAddress,
  String? effectivePartyGstin,
  String? effectivePartyState,
  String? effectivePartyPhone,
  String? effectivePartyPan,
  String? effectivePartyEmail,
  required String effectiveShipToName,
  String? effectiveShipToAddress,
  String? effectiveShipToState,
  String? effectiveShipToPincode,
  required List<InvoiceLine> productLines,
  List<InvoiceCharge> charges = const [],
  required List<InvoiceCharge> effectiveCharges,
  required int subtotal,
  required int discount,
  required int taxable,
  required int igst,
  required int cgst,
  required int sgst,
  required int roundOff,
  required int total,
  required int outstandingPaise,
  String? notes,
  String? termsText,
  BankAccount? bankAccount,
  required PdfPageFormat pageFormat,
  required InvoiceCustomizationSettings customSettings,
  String? placeOfSupply,
  String? poNumber,
  String? poDate,
  String? vehicleNumber,
  String? ewayBillNumber,
  String? lrRrNumber,
  bool reverseCharge = false,
  Map<String, dynamic> customData = const {},
  String? paymentMode,
  required List<_GstBreakupItem> hsnBreakupList,
  required bool isInterState,
  pw.MemoryImage? logoImage,
  pw.MemoryImage? signatureImage,
  String? upiUri,
  bool hasEinvoice = false,
  String? effectiveIrn,
  String? ackNo,
  String? ackDate,
  String? signedQr,
}) async {
  final tallyFormat = pageFormat == PdfPageFormat.a4
      ? PdfPageFormat.a4.copyWith(
          marginLeft: 20.0,
          marginRight: 20.0,
          marginTop: 16.0,
          marginBottom: 16.0,
        )
      : pageFormat;

  final docTitle = effectiveTitle.toLowerCase() == 'tax invoice' ? 'Tax Invoice' : effectiveTitle;
  final bizName = getEffectiveBusinessName(business, customSettings).toUpperCase();
  final bizAddressLine = [business.address, business.city, business.state, business.pinCode]
      .whereType<String>()
      .where((s) => s.isNotEmpty)
      .join(', ');
  final bizStateLine = _formatTallyState(business.state, business.gstin);

  final extraBizList = <String>[];
  if (business.pan != null && business.pan!.isNotEmpty) extraBizList.add('PAN: ${business.pan}');
  if (business.displayInvoicePhone.isNotEmpty) extraBizList.add('Ph: ${business.displayInvoicePhone}');
  final extraBizLine = extraBizList.join(' | ');

  final shipName = effectiveShipToName.isNotEmpty
      ? effectiveShipToName
      : (effectivePartyName ?? 'Walk-in');
  final shipAddress = (effectiveShipToAddress != null && effectiveShipToAddress.isNotEmpty)
      ? effectiveShipToAddress
      : (effectivePartyAddress ?? '');
  final shipStateLine = _formatTallyState(effectiveShipToState ?? effectivePartyState, effectivePartyGstin);

  final buyerName = effectivePartyName ?? 'Walk-in';
  final buyerAddress = effectivePartyAddress ?? '';
  final buyerStateLine = _formatTallyState(effectivePartyState, effectivePartyGstin);

  pw.Widget metaCell(String label, String value, {bool isBold = false, String? subLabel}) {
    return pw.Container(
      padding: const pw.EdgeInsets.fromLTRB(4, 2, 4, 2),
      child: pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          pw.Text(label, style: pw.TextStyle(font: regular, fontSize: 6.5, color: PdfColors.black)),
          if (value.isNotEmpty)
            pw.Text(
              value,
              style: pw.TextStyle(font: isBold ? bold : regular, fontSize: 7.5, color: PdfColors.black),
            ),
          if (subLabel != null && subLabel.isNotEmpty)
            pw.Text(
              subLabel,
              style: pw.TextStyle(font: regular, fontSize: 6.5, color: PdfColors.black),
            ),
        ],
      ),
    );
  }

  pw.Widget itemHeaderCell(String text) {
    return pw.Container(
      alignment: pw.Alignment.center,
      padding: const pw.EdgeInsets.symmetric(horizontal: 2, vertical: 3.5),
      child: pw.Text(
        text,
        textAlign: pw.TextAlign.center,
        style: pw.TextStyle(font: bold, fontSize: 7.5, color: PdfColors.black),
      ),
    );
  }

  pw.Widget itemBodyCell(
    String text, {
    pw.Alignment align = pw.Alignment.centerLeft,
    bool isBold = false,
    bool isItalic = false,
    double fontSize = 7.5,
    pw.EdgeInsets padding = const pw.EdgeInsets.fromLTRB(4, 3.5, 4, 3.5),
  }) {
    return pw.Container(
      alignment: align,
      padding: padding,
      child: pw.Text(
        text,
        style: pw.TextStyle(
          font: isBold ? bold : regular,
          fontStyle: isItalic ? pw.FontStyle.italic : pw.FontStyle.normal,
          fontSize: fontSize,
          color: PdfColors.black,
        ),
      ),
    );
  }

  pw.Widget hsnHeaderCell(String text, {pw.Alignment align = pw.Alignment.center}) {
    return pw.Container(
      alignment: align,
      padding: const pw.EdgeInsets.symmetric(horizontal: 2, vertical: 3),
      child: pw.Text(text, style: pw.TextStyle(font: bold, fontSize: 6.8, color: PdfColors.black)),
    );
  }

  pw.Widget hsnBodyCell(String text, {pw.Alignment align = pw.Alignment.centerLeft, bool isBold = false}) {
    return pw.Container(
      alignment: align,
      padding: const pw.EdgeInsets.symmetric(horizontal: 3, vertical: 2),
      child: pw.Text(
        text,
        style: pw.TextStyle(font: isBold ? bold : regular, fontSize: 7, color: PdfColors.black),
      ),
    );
  }

  // 1. Line Items Table Rows
  final List<pw.TableRow> tableRows = [];

  // Table Header
  tableRows.add(
    pw.TableRow(
      repeat: true,
      decoration: const pw.BoxDecoration(
        border: pw.Border(
          bottom: pw.BorderSide(color: PdfColors.black, width: 0.5),
        ),
      ),
      children: [
        itemHeaderCell('Sl\nNo.'),
        itemHeaderCell('Description of Goods'),
        itemHeaderCell('HSN/SAC'),
        itemHeaderCell('Quantity'),
        itemHeaderCell('Rate'),
        itemHeaderCell('per'),
        itemHeaderCell('Amount'),
      ],
    ),
  );

  // Product Items
  for (int i = 0; i < productLines.length; i++) {
    final l = productLines[i];
    final qtyStr = _formatTallyQty(l.quantity);
    final unitStr = (l.unit != null && l.unit!.trim().isNotEmpty) ? l.unit!.trim() : 'Kgs';
    final rateStr = (l.price / 100).toStringAsFixed(2);
    final amtStr = _formatTallyAmount(l.taxable);

    tableRows.add(
      pw.TableRow(
        children: [
          itemBodyCell('${i + 1}', align: pw.Alignment.center),
          itemBodyCell(
            l.name +
                (l.batchNumber != null && l.batchNumber!.isNotEmpty ? ' (B: ${l.batchNumber})' : '') +
                (l.serialNumber != null && l.serialNumber!.isNotEmpty ? ' (S: ${l.serialNumber})' : ''),
            isBold: true,
          ),
          itemBodyCell(l.hsn ?? '', align: pw.Alignment.center),
          itemBodyCell('$qtyStr $unitStr', align: pw.Alignment.centerRight, isBold: true),
          itemBodyCell(rateStr, align: pw.Alignment.centerRight),
          itemBodyCell(unitStr, align: pw.Alignment.center),
          itemBodyCell(amtStr, align: pw.Alignment.centerRight, isBold: true),
        ],
      ),
    );
  }

  // Tax ledger rows under Description of Goods (Exact Tally Demo Format)
  if (!isInterState) {
    if (cgst > 0) {
      final double halfRate = productLines.isNotEmpty ? (productLines.first.gstRate / 2) : 2.5;
      final rateStr = halfRate.toStringAsFixed(halfRate % 1 == 0 ? 0 : 2);
      tableRows.add(
        pw.TableRow(
          children: [
            itemBodyCell(''),
            itemBodyCell('CGST @$rateStr%', align: pw.Alignment.centerRight, isBold: true, isItalic: true),
            itemBodyCell(''),
            itemBodyCell(''),
            itemBodyCell('${halfRate.toStringAsFixed(2)} %', align: pw.Alignment.centerRight, isItalic: true),
            itemBodyCell(''),
            itemBodyCell(_formatTallyAmount(cgst), align: pw.Alignment.centerRight, isBold: true),
          ],
        ),
      );
    }
    if (sgst > 0) {
      final double halfRate = productLines.isNotEmpty ? (productLines.first.gstRate / 2) : 2.5;
      final rateStr = halfRate.toStringAsFixed(halfRate % 1 == 0 ? 0 : 2);
      tableRows.add(
        pw.TableRow(
          children: [
            itemBodyCell(''),
            itemBodyCell('SGST @$rateStr%', align: pw.Alignment.centerRight, isBold: true, isItalic: true),
            itemBodyCell(''),
            itemBodyCell(''),
            itemBodyCell('${halfRate.toStringAsFixed(2)} %', align: pw.Alignment.centerRight, isItalic: true),
            itemBodyCell(''),
            itemBodyCell(_formatTallyAmount(sgst), align: pw.Alignment.centerRight, isBold: true),
          ],
        ),
      );
    }
  } else {
    if (igst > 0) {
      final double igstRate = productLines.isNotEmpty ? productLines.first.gstRate.toDouble() : 5.0;
      final rateStr = igstRate.toStringAsFixed(igstRate % 1 == 0 ? 0 : 2);
      tableRows.add(
        pw.TableRow(
          children: [
            itemBodyCell(''),
            itemBodyCell('IGST @$rateStr%', align: pw.Alignment.centerRight, isBold: true, isItalic: true),
            itemBodyCell(''),
            itemBodyCell(''),
            itemBodyCell('${igstRate.toStringAsFixed(2)} %', align: pw.Alignment.centerRight, isItalic: true),
            itemBodyCell(''),
            itemBodyCell(_formatTallyAmount(igst), align: pw.Alignment.centerRight, isBold: true),
          ],
        ),
      );
    }
  }

  // Charges, Discount, Round Off
  if (discount > 0) {
    tableRows.add(
      pw.TableRow(
        children: [
          itemBodyCell(''),
          itemBodyCell('Less: Discount', align: pw.Alignment.centerRight),
          itemBodyCell(''),
          itemBodyCell(''),
          itemBodyCell(''),
          itemBodyCell(''),
          itemBodyCell('-${_formatTallyAmount(discount)}', align: pw.Alignment.centerRight, isBold: true),
        ],
      ),
    );
  }
  for (final c in effectiveCharges) {
    tableRows.add(
      pw.TableRow(
        children: [
          itemBodyCell(''),
          itemBodyCell(c.name, align: pw.Alignment.centerRight),
          itemBodyCell(c.hsn ?? '', align: pw.Alignment.center),
          itemBodyCell(''),
          itemBodyCell(''),
          itemBodyCell(''),
          itemBodyCell(_formatTallyAmount(c.totalAmount), align: pw.Alignment.centerRight, isBold: true),
        ],
      ),
    );
  }
  if (roundOff != 0) {
    tableRows.add(
      pw.TableRow(
        children: [
          itemBodyCell(''),
          itemBodyCell('Round Off', align: pw.Alignment.centerRight),
          itemBodyCell(''),
          itemBodyCell(''),
          itemBodyCell(''),
          itemBodyCell(''),
          itemBodyCell('${roundOff > 0 ? "+" : ""}${_formatTallyAmount(roundOff)}', align: pw.Alignment.centerRight, isBold: true),
        ],
      ),
    );
  }

  // Tall blank spacer row: extends vertical column divider lines through empty body to Total row
  final contentLines = productLines.length + (!isInterState ? 2 : 1) + effectiveCharges.length + (discount > 0 ? 1 : 0) + (roundOff != 0 ? 1 : 0);
  if (contentLines <= 8) {
    final double spacerHeight = math.max(30.0, 255.0 - (contentLines * 18.0));
    tableRows.add(
      pw.TableRow(
        children: List.generate(
          7,
          (_) => pw.SizedBox(height: spacerHeight),
        ),
      ),
    );
  }

  // Total row (Matches Demo Invoice: Total sits in HSN/SAC column right-aligned next to Quantity)
  final totalQty = productLines.fold(0.0, (sum, l) => sum + l.quantity);
  final firstUnit = productLines.isNotEmpty ? ((productLines.first.unit != null && productLines.first.unit!.trim().isNotEmpty) ? productLines.first.unit!.trim() : 'Kgs') : '';
  final totalQtyStr = '${_formatTallyQty(totalQty)} $firstUnit'.trim();

  tableRows.add(
    pw.TableRow(
      decoration: const pw.BoxDecoration(
        border: pw.Border(
          top: pw.BorderSide(color: PdfColors.black, width: 0.5),
        ),
      ),
      children: [
        itemBodyCell(''),
        itemBodyCell(''),
        itemBodyCell('Total', align: pw.Alignment.centerRight),
        itemBodyCell(totalQtyStr, align: pw.Alignment.centerRight, isBold: true),
        itemBodyCell(''),
        itemBodyCell(''),
        itemBodyCell('Rs. ${_formatTallyAmount(total)}', align: pw.Alignment.centerRight, isBold: true, fontSize: 8.0),
      ],
    ),
  );

  doc.addPage(
    pw.MultiPage(
      pageTheme: pw.PageTheme(
        pageFormat: tallyFormat,
        margin: const pw.EdgeInsets.symmetric(horizontal: 20.0, vertical: 16.0),
      ),
      footer: (context) => (context.pagesCount > 1)
          ? pw.Container(
              padding: const pw.EdgeInsets.only(top: 3),
              alignment: pw.Alignment.centerRight,
              child: pw.Text(
                'Page ${context.pageNumber} of ${context.pagesCount}',
                style: pw.TextStyle(font: regular, fontSize: 6.5, color: PdfColors.grey700),
              ),
            )
          : pw.SizedBox(),
      build: (context) => [
        // 1. Top Centered Document Title
        pw.Container(
          alignment: pw.Alignment.center,
          padding: const pw.EdgeInsets.only(bottom: 4),
          child: pw.Text(
            docTitle,
            style: pw.TextStyle(font: bold, fontSize: 12.0, color: PdfColors.black),
          ),
        ),

        // Optional e-Invoice IRN bar
        if (hasEinvoice && effectiveIrn != null && effectiveIrn.isNotEmpty) ...[
          pw.Container(
            margin: const pw.EdgeInsets.only(bottom: 3),
            padding: const pw.EdgeInsets.symmetric(horizontal: 4, vertical: 2),
            decoration: pw.BoxDecoration(
              border: pw.Border.all(color: PdfColors.black, width: 0.6),
            ),
            child: pw.Row(
              children: [
                pw.Text('e-Invoice IRN: ', style: pw.TextStyle(font: bold, fontSize: 7, color: PdfColors.black)),
                pw.Expanded(
                  child: pw.Text(effectiveIrn, style: pw.TextStyle(font: regular, fontSize: 6.5, color: PdfColors.black), maxLines: 1),
                ),
                if (ackNo != null) ...[
                  pw.SizedBox(width: 8),
                  pw.Text('Ack No: $ackNo', style: pw.TextStyle(font: regular, fontSize: 6.5, color: PdfColors.black)),
                ],
                if (signedQr != null && signedQr.isNotEmpty) ...[
                  pw.SizedBox(width: 6),
                  scannableQr(signedQr, 150),
                ],
              ],
            ),
          ),
        ],

        // 2. Upper Metadata Grid Box (Parties on left, 8 Dispatch/Voucher rows on right)
        pw.Table(
          border: pw.TableBorder.all(color: PdfColors.black, width: 0.8),
          columnWidths: const {
            0: pw.FlexColumnWidth(4.8),
            1: pw.FlexColumnWidth(5.2),
          },
          children: [
            pw.TableRow(
              children: [
                // Left Column: Supplier, Consignee (Ship to), Buyer (Bill to)
                pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: [
                    // Company Box
                    pw.Padding(
                      padding: const pw.EdgeInsets.fromLTRB(5, 4, 5, 4),
                      child: pw.Column(
                        crossAxisAlignment: pw.CrossAxisAlignment.start,
                        children: [
                          pw.Text(bizName, style: pw.TextStyle(font: bold, fontSize: 9.5, color: PdfColors.black)),
                          if (bizAddressLine.isNotEmpty)
                            pw.Text(bizAddressLine, style: pw.TextStyle(font: regular, fontSize: 7.5, color: PdfColors.black)),
                          if (extraBizLine.isNotEmpty)
                            pw.Text(extraBizLine, style: pw.TextStyle(font: regular, fontSize: 7, color: PdfColors.black)),
                          if (business.gstin != null && business.gstin!.isNotEmpty)
                            pw.Text('GSTIN/UIN: ${business.gstin}', style: pw.TextStyle(font: regular, fontSize: 7.5, color: PdfColors.black)),
                          if (bizStateLine.isNotEmpty)
                            pw.Text(bizStateLine, style: pw.TextStyle(font: regular, fontSize: 7.5, color: PdfColors.black)),
                        ],
                      ),
                    ),
                    pw.Divider(color: PdfColors.black, thickness: 0.5, height: 1),
                    // Consignee (Ship to) Box
                    pw.Padding(
                      padding: const pw.EdgeInsets.fromLTRB(5, 4, 5, 4),
                      child: pw.Column(
                        crossAxisAlignment: pw.CrossAxisAlignment.start,
                        children: [
                          pw.Text('Consignee (Ship to)', style: pw.TextStyle(font: regular, fontSize: 7.5, color: PdfColors.black)),
                          pw.Text(shipName, style: pw.TextStyle(font: bold, fontSize: 8.5, color: PdfColors.black)),
                          if (shipAddress.isNotEmpty)
                            pw.Text(shipAddress, style: pw.TextStyle(font: regular, fontSize: 7.5, color: PdfColors.black)),
                          if (effectivePartyGstin != null && effectivePartyGstin.isNotEmpty)
                            pw.Text('GSTIN/UIN: $effectivePartyGstin', style: pw.TextStyle(font: regular, fontSize: 7.5, color: PdfColors.black)),
                          if (shipStateLine.isNotEmpty)
                            pw.Text(shipStateLine, style: pw.TextStyle(font: regular, fontSize: 7.5, color: PdfColors.black)),
                        ],
                      ),
                    ),
                    pw.Divider(color: PdfColors.black, thickness: 0.5, height: 1),
                    // Buyer (Bill to) Box
                    pw.Padding(
                      padding: const pw.EdgeInsets.fromLTRB(5, 4, 5, 4),
                      child: pw.Column(
                        crossAxisAlignment: pw.CrossAxisAlignment.start,
                        children: [
                          pw.Text('Buyer (Bill to)', style: pw.TextStyle(font: regular, fontSize: 7.5, color: PdfColors.black)),
                          pw.Text(buyerName, style: pw.TextStyle(font: bold, fontSize: 8.5, color: PdfColors.black)),
                          if (buyerAddress.isNotEmpty)
                            pw.Text(buyerAddress, style: pw.TextStyle(font: regular, fontSize: 7.5, color: PdfColors.black)),
                          if (effectivePartyGstin != null && effectivePartyGstin.isNotEmpty)
                            pw.Text('GSTIN/UIN: $effectivePartyGstin', style: pw.TextStyle(font: regular, fontSize: 7.5, color: PdfColors.black)),
                          if (buyerStateLine.isNotEmpty)
                            pw.Text(buyerStateLine, style: pw.TextStyle(font: regular, fontSize: 7.5, color: PdfColors.black)),
                        ],
                      ),
                    ),
                  ],
                ),

                // Right Column: 8 Dispatch & Metadata Rows
                pw.Column(
                  children: [
                    pw.Table(
                      border: const pw.TableBorder(
                        horizontalInside: pw.BorderSide(color: PdfColors.black, width: 0.5),
                        verticalInside: pw.BorderSide(color: PdfColors.black, width: 0.5),
                      ),
                      columnWidths: const {
                        0: pw.FlexColumnWidth(1),
                        1: pw.FlexColumnWidth(1),
                      },
                      children: [
                        // Row 1: Invoice No. | Dated
                        pw.TableRow(
                          children: [
                            pw.Container(
                              padding: const pw.EdgeInsets.fromLTRB(4, 2, 4, 2),
                              child: pw.Column(
                                crossAxisAlignment: pw.CrossAxisAlignment.start,
                                children: [
                                  pw.Row(
                                    mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                                    children: [
                                      pw.Text('Invoice No.', style: pw.TextStyle(font: regular, fontSize: 6.5, color: PdfColors.black)),
                                      if (ewayBillNumber != null && ewayBillNumber.isNotEmpty)
                                        pw.Text('e-Way Bill No. $ewayBillNumber', style: pw.TextStyle(font: regular, fontSize: 6.5, color: PdfColors.black))
                                      else
                                        pw.Text('e-Way Bill No.', style: pw.TextStyle(font: regular, fontSize: 6.5, color: PdfColors.black)),
                                    ],
                                  ),
                                  pw.SizedBox(height: 1),
                                  pw.Text(number, style: pw.TextStyle(font: bold, fontSize: 8.5, color: PdfColors.black)),
                                ],
                              ),
                            ),
                            metaCell('Dated', _formatTallyDate(date), isBold: true),
                          ],
                        ),
                        // Row 2: Delivery Note | Mode/Terms of Payment
                        pw.TableRow(
                          children: [
                            metaCell('Delivery Note', customData['delivery_note']?.toString() ?? (vehicleNumber != null && vehicleNumber.isNotEmpty ? 'By Road' : 'By Road'), isBold: true),
                            metaCell('Mode/Terms of Payment', paymentMode?.toUpperCase() ?? customData['payment_terms']?.toString() ?? (outstandingPaise == 0 ? 'Cash' : '')),
                          ],
                        ),
                        // Row 3: Reference No. & Date. | Other References
                        pw.TableRow(
                          children: [
                            metaCell('Reference No. & Date.', customData['reference_no']?.toString() ?? ''),
                            metaCell('Other References', customData['other_references']?.toString() ?? ''),
                          ],
                        ),
                        // Row 4: Buyer's Order No. | Dated
                        pw.TableRow(
                          children: [
                            metaCell('Buyer\'s Order No.', poNumber ?? customData['buyers_order_no']?.toString() ?? '', isBold: true),
                            metaCell('Dated', poDate != null && poDate.isNotEmpty ? _formatTallyDate(poDate) : '', isBold: true),
                          ],
                        ),
                        // Row 5: Dispatch Doc No. | Delivery Note Date
                        pw.TableRow(
                          children: [
                            metaCell('Dispatch Doc No.', customData['dispatch_doc_no']?.toString() ?? ''),
                            metaCell('Delivery Note Date', _formatTallyDate(date), isBold: true),
                          ],
                        ),
                        // Row 6: Dispatched through | Destination
                        pw.TableRow(
                          children: [
                            metaCell('Dispatched through', customData['dispatched_through']?.toString() ?? (vehicleNumber != null && vehicleNumber.isNotEmpty ? 'By Road' : '')),
                            metaCell('Destination', placeOfSupply ?? effectivePartyState ?? customData['destination']?.toString() ?? ''),
                          ],
                        ),
                        // Row 7: Bill of Lading/LR-RR No. | Motor Vehicle No.
                        pw.TableRow(
                          children: [
                            metaCell(
                              'Bill of Lading/LR-RR No.',
                              lrRrNumber != null && lrRrNumber.isNotEmpty
                                  ? '$lrRrNumber dt. ${_formatTallyDate(date)}'
                                  : 'dt. ${_formatTallyDate(date)}',
                              isBold: true,
                            ),
                            metaCell('Motor Vehicle No.', vehicleNumber ?? '', isBold: true),
                          ],
                        ),
                      ],
                    ),
                    pw.Divider(color: PdfColors.black, thickness: 0.5, height: 1),
                    // Row 8: Terms of Delivery
                    pw.Container(
                      width: double.infinity,
                      padding: const pw.EdgeInsets.fromLTRB(4, 2, 4, 3),
                      child: pw.Column(
                        crossAxisAlignment: pw.CrossAxisAlignment.start,
                        children: [
                          pw.Text('Terms of Delivery', style: pw.TextStyle(font: regular, fontSize: 6.5, color: PdfColors.black)),
                          if (termsText != null && termsText.isNotEmpty)
                            pw.Text(termsText, style: pw.TextStyle(font: regular, fontSize: 7.5, color: PdfColors.black)),
                        ],
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ],
        ),

        // 3. Line Items Table (Native pw.Table with repeat TableRow header)
        pw.Table(
          border: const pw.TableBorder(
            left: pw.BorderSide(color: PdfColors.black, width: 0.8),
            right: pw.BorderSide(color: PdfColors.black, width: 0.8),
            top: pw.BorderSide(color: PdfColors.black, width: 0.8),
            bottom: pw.BorderSide(color: PdfColors.black, width: 0.8),
            verticalInside: pw.BorderSide(color: PdfColors.black, width: 0.5),
          ),
          columnWidths: const {
            0: pw.FixedColumnWidth(26), // Sl No.
            1: pw.FlexColumnWidth(3.2), // Description of Goods
            2: pw.FixedColumnWidth(54), // HSN/SAC
            3: pw.FixedColumnWidth(64), // Quantity
            4: pw.FixedColumnWidth(48), // Rate
            5: pw.FixedColumnWidth(26), // per
            6: pw.FixedColumnWidth(76), // Amount
          },
          children: tableRows,
        ),

        // 4. Amount Chargeable in Words & E. & O.E
        pw.Container(
          width: double.infinity,
          decoration: const pw.BoxDecoration(
            border: pw.Border(
              left: pw.BorderSide(color: PdfColors.black, width: 0.8),
              right: pw.BorderSide(color: PdfColors.black, width: 0.8),
              bottom: pw.BorderSide(color: PdfColors.black, width: 0.8),
            ),
          ),
          padding: const pw.EdgeInsets.fromLTRB(5, 3, 5, 3),
          child: pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              pw.Row(
                mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                children: [
                  pw.Text('Amount Chargeable (in words)', style: pw.TextStyle(font: regular, fontSize: 7.5, color: PdfColors.black)),
                  pw.Text('E. & O.E', style: pw.TextStyle(font: bold, fontSize: 7.5, fontStyle: pw.FontStyle.italic, color: PdfColors.black)),
                ],
              ),
              pw.SizedBox(height: 2),
              pw.Text(
                _formatTallyWords(total),
                style: pw.TextStyle(font: bold, fontSize: 8.5, color: PdfColors.black),
              ),
            ],
          ),
        ),

        // 5. Statutory HSN/SAC Summary Table (2-Tier Header matching Demo Invoice)
        pw.Container(
          width: double.infinity,
          decoration: const pw.BoxDecoration(
            border: pw.Border(
              left: pw.BorderSide(color: PdfColors.black, width: 0.8),
              right: pw.BorderSide(color: PdfColors.black, width: 0.8),
              bottom: pw.BorderSide(color: PdfColors.black, width: 0.8),
            ),
          ),
          child: isInterState
              ? pw.Table(
                  border: pw.TableBorder.all(color: PdfColors.black, width: 0.5),
                  columnWidths: const {
                    0: pw.FlexColumnWidth(2.2),
                    1: pw.FlexColumnWidth(2.4),
                    2: pw.FlexColumnWidth(1.2),
                    3: pw.FlexColumnWidth(2.0),
                    4: pw.FlexColumnWidth(2.2),
                  },
                  children: [
                    pw.TableRow(
                      children: [
                        hsnHeaderCell('HSN/SAC'),
                        hsnHeaderCell('Taxable Value'),
                        hsnHeaderCell('IGST Rate'),
                        hsnHeaderCell('IGST Amount'),
                        hsnHeaderCell('Total Tax Amount'),
                      ],
                    ),
                    ...hsnBreakupList.map((h) => pw.TableRow(
                          children: [
                            hsnBodyCell(h.hsn, align: pw.Alignment.center),
                            hsnBodyCell(_formatTallyAmount(h.taxable), align: pw.Alignment.centerRight),
                            hsnBodyCell('${h.gstRate.toStringAsFixed(2)}%', align: pw.Alignment.center),
                            hsnBodyCell(_formatTallyAmount(h.igst), align: pw.Alignment.centerRight),
                            hsnBodyCell(_formatTallyAmount(h.totalTax), align: pw.Alignment.centerRight),
                          ],
                        )),
                    pw.TableRow(
                      children: [
                        hsnBodyCell('Total', align: pw.Alignment.centerRight, isBold: true),
                        hsnBodyCell(_formatTallyAmount(hsnBreakupList.fold(0, (sum, i) => sum + i.taxable)), align: pw.Alignment.centerRight, isBold: true),
                        hsnBodyCell(''),
                        hsnBodyCell(_formatTallyAmount(hsnBreakupList.fold(0, (sum, i) => sum + i.igst)), align: pw.Alignment.centerRight, isBold: true),
                        hsnBodyCell(_formatTallyAmount(hsnBreakupList.fold(0, (sum, i) => sum + i.totalTax)), align: pw.Alignment.centerRight, isBold: true),
                      ],
                    ),
                  ],
                )
              : pw.Table(
                  border: pw.TableBorder.all(color: PdfColors.black, width: 0.5),
                  columnWidths: const {
                    0: pw.FlexColumnWidth(2.2),
                    1: pw.FlexColumnWidth(2.4),
                    2: pw.FlexColumnWidth(3.2),
                    3: pw.FlexColumnWidth(3.2),
                    4: pw.FlexColumnWidth(2.2),
                  },
                  children: [
                    // Header Row with 2-tier CGST & SGST grouping
                    pw.TableRow(
                      children: [
                        pw.Container(
                          alignment: pw.Alignment.center,
                          padding: const pw.EdgeInsets.symmetric(vertical: 8),
                          child: pw.Text('HSN/SAC', style: pw.TextStyle(font: bold, fontSize: 7, color: PdfColors.black)),
                        ),
                        pw.Container(
                          alignment: pw.Alignment.center,
                          padding: const pw.EdgeInsets.symmetric(vertical: 8),
                          child: pw.Text('Taxable Value', style: pw.TextStyle(font: bold, fontSize: 7, color: PdfColors.black)),
                        ),
                        // CGST Group
                        pw.Column(
                          children: [
                            pw.Container(
                              padding: const pw.EdgeInsets.symmetric(vertical: 2),
                              alignment: pw.Alignment.center,
                              child: pw.Text('CGST', style: pw.TextStyle(font: bold, fontSize: 7, color: PdfColors.black)),
                            ),
                            pw.Container(
                              decoration: const pw.BoxDecoration(
                                border: pw.Border(top: pw.BorderSide(color: PdfColors.black, width: 0.5)),
                              ),
                              child: pw.Row(
                                children: [
                                  pw.Expanded(
                                    flex: 1,
                                    child: pw.Container(
                                      padding: const pw.EdgeInsets.symmetric(vertical: 2),
                                      alignment: pw.Alignment.center,
                                      decoration: const pw.BoxDecoration(
                                        border: pw.Border(right: pw.BorderSide(color: PdfColors.black, width: 0.5)),
                                      ),
                                      child: pw.Text('Rate', style: pw.TextStyle(font: bold, fontSize: 6.5, color: PdfColors.black)),
                                    ),
                                  ),
                                  pw.Expanded(
                                    flex: 1,
                                    child: pw.Container(
                                      padding: const pw.EdgeInsets.symmetric(vertical: 2),
                                      alignment: pw.Alignment.center,
                                      child: pw.Text('Amount', style: pw.TextStyle(font: bold, fontSize: 6.5, color: PdfColors.black)),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                        // SGST Group
                        pw.Column(
                          children: [
                            pw.Container(
                              padding: const pw.EdgeInsets.symmetric(vertical: 2),
                              alignment: pw.Alignment.center,
                              child: pw.Text('SGST/UTGST', style: pw.TextStyle(font: bold, fontSize: 7, color: PdfColors.black)),
                            ),
                            pw.Container(
                              decoration: const pw.BoxDecoration(
                                border: pw.Border(top: pw.BorderSide(color: PdfColors.black, width: 0.5)),
                              ),
                              child: pw.Row(
                                children: [
                                  pw.Expanded(
                                    flex: 1,
                                    child: pw.Container(
                                      padding: const pw.EdgeInsets.symmetric(vertical: 2),
                                      alignment: pw.Alignment.center,
                                      decoration: const pw.BoxDecoration(
                                        border: pw.Border(right: pw.BorderSide(color: PdfColors.black, width: 0.5)),
                                      ),
                                      child: pw.Text('Rate', style: pw.TextStyle(font: bold, fontSize: 6.5, color: PdfColors.black)),
                                    ),
                                  ),
                                  pw.Expanded(
                                    flex: 1,
                                    child: pw.Container(
                                      padding: const pw.EdgeInsets.symmetric(vertical: 2),
                                      alignment: pw.Alignment.center,
                                      child: pw.Text('Amount', style: pw.TextStyle(font: bold, fontSize: 6.5, color: PdfColors.black)),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                        pw.Container(
                          alignment: pw.Alignment.center,
                          padding: const pw.EdgeInsets.symmetric(vertical: 8),
                          child: pw.Text('Total Tax Amount', style: pw.TextStyle(font: bold, fontSize: 7, color: PdfColors.black)),
                        ),
                      ],
                    ),
                    // Data Rows per HSN
                    ...hsnBreakupList.map((h) => pw.TableRow(
                          children: [
                            hsnBodyCell(h.hsn, align: pw.Alignment.center),
                            hsnBodyCell(_formatTallyAmount(h.taxable), align: pw.Alignment.centerRight),
                            // CGST Rate & Amount
                            pw.Row(
                              children: [
                                pw.Expanded(
                                  flex: 1,
                                  child: pw.Container(
                                    padding: const pw.EdgeInsets.symmetric(horizontal: 2, vertical: 2),
                                    alignment: pw.Alignment.center,
                                    decoration: const pw.BoxDecoration(
                                      border: pw.Border(right: pw.BorderSide(color: PdfColors.black, width: 0.5)),
                                    ),
                                    child: pw.Text('${(h.gstRate / 2).toStringAsFixed(2)}%', style: pw.TextStyle(font: regular, fontSize: 7, color: PdfColors.black)),
                                  ),
                                ),
                                pw.Expanded(
                                  flex: 1,
                                  child: pw.Container(
                                    padding: const pw.EdgeInsets.symmetric(horizontal: 3, vertical: 2),
                                    alignment: pw.Alignment.centerRight,
                                    child: pw.Text(_formatTallyAmount(h.cgst), style: pw.TextStyle(font: regular, fontSize: 7, color: PdfColors.black)),
                                  ),
                                ),
                              ],
                            ),
                            // SGST Rate & Amount
                            pw.Row(
                              children: [
                                pw.Expanded(
                                  flex: 1,
                                  child: pw.Container(
                                    padding: const pw.EdgeInsets.symmetric(horizontal: 2, vertical: 2),
                                    alignment: pw.Alignment.center,
                                    decoration: const pw.BoxDecoration(
                                      border: pw.Border(right: pw.BorderSide(color: PdfColors.black, width: 0.5)),
                                    ),
                                    child: pw.Text('${(h.gstRate / 2).toStringAsFixed(2)}%', style: pw.TextStyle(font: regular, fontSize: 7, color: PdfColors.black)),
                                  ),
                                ),
                                pw.Expanded(
                                  flex: 1,
                                  child: pw.Container(
                                    padding: const pw.EdgeInsets.symmetric(horizontal: 3, vertical: 2),
                                    alignment: pw.Alignment.centerRight,
                                    child: pw.Text(_formatTallyAmount(h.sgst), style: pw.TextStyle(font: regular, fontSize: 7, color: PdfColors.black)),
                                  ),
                                ),
                              ],
                            ),
                            hsnBodyCell(_formatTallyAmount(h.totalTax), align: pw.Alignment.centerRight),
                          ],
                        )),
                    // Total Row
                    pw.TableRow(
                      children: [
                        hsnBodyCell('Total', align: pw.Alignment.centerRight, isBold: true),
                        hsnBodyCell(_formatTallyAmount(hsnBreakupList.fold(0, (sum, i) => sum + i.taxable)), align: pw.Alignment.centerRight, isBold: true),
                        // Total CGST
                        pw.Row(
                          children: [
                            pw.Expanded(
                              flex: 1,
                              child: pw.Container(
                                padding: const pw.EdgeInsets.symmetric(horizontal: 2, vertical: 2),
                                decoration: const pw.BoxDecoration(
                                  border: pw.Border(right: pw.BorderSide(color: PdfColors.black, width: 0.5)),
                                ),
                                child: pw.Text(' ', style: pw.TextStyle(font: regular, fontSize: 7)),
                              ),
                            ),
                            pw.Expanded(
                              flex: 1,
                              child: pw.Container(
                                padding: const pw.EdgeInsets.symmetric(horizontal: 3, vertical: 2),
                                alignment: pw.Alignment.centerRight,
                                child: pw.Text(
                                  _formatTallyAmount(hsnBreakupList.fold(0, (sum, i) => sum + i.cgst)),
                                  style: pw.TextStyle(font: bold, fontSize: 7, color: PdfColors.black),
                                ),
                              ),
                            ),
                          ],
                        ),
                        // Total SGST
                        pw.Row(
                          children: [
                            pw.Expanded(
                              flex: 1,
                              child: pw.Container(
                                padding: const pw.EdgeInsets.symmetric(horizontal: 2, vertical: 2),
                                decoration: const pw.BoxDecoration(
                                  border: pw.Border(right: pw.BorderSide(color: PdfColors.black, width: 0.5)),
                                ),
                                child: pw.Text(' ', style: pw.TextStyle(font: regular, fontSize: 7)),
                              ),
                            ),
                            pw.Expanded(
                              flex: 1,
                              child: pw.Container(
                                padding: const pw.EdgeInsets.symmetric(horizontal: 3, vertical: 2),
                                alignment: pw.Alignment.centerRight,
                                child: pw.Text(
                                  _formatTallyAmount(hsnBreakupList.fold(0, (sum, i) => sum + i.sgst)),
                                  style: pw.TextStyle(font: bold, fontSize: 7, color: PdfColors.black),
                                ),
                              ),
                            ),
                          ],
                        ),
                        hsnBodyCell(_formatTallyAmount(hsnBreakupList.fold(0, (sum, i) => sum + i.totalTax)), align: pw.Alignment.centerRight, isBold: true),
                      ],
                    ),
                  ],
                ),
        ),

        // 6. Tax Amount in Words Box
        pw.Container(
          width: double.infinity,
          decoration: const pw.BoxDecoration(
            border: pw.Border(
              left: pw.BorderSide(color: PdfColors.black, width: 0.8),
              right: pw.BorderSide(color: PdfColors.black, width: 0.8),
              bottom: pw.BorderSide(color: PdfColors.black, width: 0.8),
            ),
          ),
          padding: const pw.EdgeInsets.fromLTRB(5, 3, 5, 3),
          child: pw.RichText(
            text: pw.TextSpan(
              children: [
                pw.TextSpan(
                  text: 'Tax Amount (in words) : ',
                  style: pw.TextStyle(font: regular, fontSize: 7.5, color: PdfColors.black),
                ),
                pw.TextSpan(
                  text: _formatTallyWords(cgst + sgst + igst),
                  style: pw.TextStyle(font: bold, fontSize: 7.5, color: PdfColors.black),
                ),
              ],
            ),
          ),
        ),

        // 7. Declaration & Signatory Box (Structured as a pw.Table so the dividing line stretches full height)
        pw.Table(
          border: const pw.TableBorder(
            left: pw.BorderSide(color: PdfColors.black, width: 0.8),
            right: pw.BorderSide(color: PdfColors.black, width: 0.8),
            bottom: pw.BorderSide(color: PdfColors.black, width: 0.8),
            verticalInside: pw.BorderSide(color: PdfColors.black, width: 0.5),
          ),
          columnWidths: const {
            0: pw.FlexColumnWidth(5.5),
            1: pw.FlexColumnWidth(4.5),
          },
          children: [
            pw.TableRow(
              children: [
                // Left Cell: Declaration & Bank details
                pw.Container(
                  padding: const pw.EdgeInsets.all(5),
                  child: pw.Column(
                    crossAxisAlignment: pw.CrossAxisAlignment.start,
                    children: [
                      pw.Text(
                        'Declaration',
                        style: pw.TextStyle(
                          font: regular,
                          fontSize: 7.5,
                          decoration: pw.TextDecoration.underline,
                          color: PdfColors.black,
                        ),
                      ),
                      pw.SizedBox(height: 2),
                      pw.Text(
                        customSettings.showDeclaration && customSettings.declarationText.trim().isNotEmpty
                            ? customSettings.declarationText.trim()
                            : 'We declare that this invoice shows the actual price of the goods described and that all particulars are true and correct.',
                        style: pw.TextStyle(font: regular, fontSize: 6.8, color: PdfColors.black, lineSpacing: 1.1),
                      ),
                      if (customSettings.showBankDetails && bankAccount != null) ...[
                        pw.SizedBox(height: 4),
                        pw.Text("Company's Bank Details", style: pw.TextStyle(font: bold, fontSize: 7.5, color: PdfColors.black)),
                        pw.SizedBox(height: 1),
                        pw.Row(
                          crossAxisAlignment: pw.CrossAxisAlignment.start,
                          children: [
                            if (upiUri != null && customSettings.showUpiQr) ...[
                              pw.Container(
                                margin: const pw.EdgeInsets.only(right: 6, top: 2),
                                child: scannableQr(upiUri, 64),
                              ),
                            ],
                            pw.Expanded(
                              child: pw.Column(
                                crossAxisAlignment: pw.CrossAxisAlignment.start,
                                children: [
                                  pw.Text('Bank Name : ${bankAccount.bankName}', style: pw.TextStyle(font: regular, fontSize: 7, color: PdfColors.black)),
                                  pw.Text('A/c No.   : ${bankAccount.accountNumber}', style: pw.TextStyle(font: bold, fontSize: 7, color: PdfColors.black)),
                                  if (bankAccount.ifsc != null && bankAccount.ifsc!.isNotEmpty)
                                    pw.Text('Branch & IFS Code : ${bankAccount.ifsc}', style: pw.TextStyle(font: regular, fontSize: 7, color: PdfColors.black)),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ] else if (upiUri != null && customSettings.showUpiQr) ...[
                        pw.SizedBox(height: 4),
                        pw.Row(
                          crossAxisAlignment: pw.CrossAxisAlignment.center,
                          children: [
                            scannableQr(upiUri, 72),
                            pw.SizedBox(width: 6),
                            pw.Text('Scan to pay by UPI', style: pw.TextStyle(font: bold, fontSize: 7.5, color: PdfColors.black)),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
                // Right Cell: Signatory
                pw.Container(
                  padding: const pw.EdgeInsets.all(5),
                  child: pw.Column(
                    crossAxisAlignment: pw.CrossAxisAlignment.end,
                    mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                    children: [
                      pw.Text(
                        'for $bizName',
                        style: pw.TextStyle(font: bold, fontSize: 7.5, color: PdfColors.black),
                        textAlign: pw.TextAlign.right,
                      ),
                      if (signatureImage != null)
                        pw.Container(
                          height: 38,
                          margin: const pw.EdgeInsets.symmetric(vertical: 2),
                          child: pw.Image(signatureImage, fit: pw.BoxFit.contain),
                        )
                      else
                        pw.SizedBox(height: 38),
                      pw.Container(
                        alignment: pw.Alignment.centerRight,
                        child: pw.Text(
                          'Authorised Signatory',
                          style: pw.TextStyle(font: regular, fontSize: 7.5, color: PdfColors.black),
                          textAlign: pw.TextAlign.right,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ],
        ),

        // 8. Outside Bottom Computer Generated Invoice footer
        pw.Container(
          alignment: pw.Alignment.center,
          padding: const pw.EdgeInsets.only(top: 4),
          child: pw.Text(
            'This is a Computer Generated Invoice',
            style: pw.TextStyle(font: regular, fontSize: 7.5, color: PdfColors.black),
          ),
        ),
      ],
    ),
  );

  return doc.save();
}
