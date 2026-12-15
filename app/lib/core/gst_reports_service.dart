import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';

import 'package:excel/excel.dart' as xl;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'package:share_plus/share_plus.dart';

import '../core/dates.dart';
import '../core/gst_service.dart';
import '../core/models.dart';
import '../core/money.dart';
import '../core/subscription_service.dart';
import '../data/repositories.dart';
import '../features/subscription/upgrade_paywall_sheet.dart';
import '../theme/stitch_theme.dart';
import 'error_reporter.dart';

enum GstReturnType {
  gstr1('GSTR-1 (Sales)', 'Outward supplies & sales register', 'GSTR1'),
  gstr2('GSTR-2 (Purchases)', 'Inward supplies & ITC register', 'GSTR2'),
  gstr3b('GSTR-3B (Monthly)', 'Summary return & tax payment computation', 'GSTR3B');

  const GstReturnType(this.title, this.description, this.filePrefix);
  final String title;
  final String description;
  final String filePrefix;
}

enum GstExportFormat {
  pdf('Official PDF Document', 'Ready for print, filing review & audit submission', 'pdf'),
  excel('GST Portal Excel (.xlsx)', 'Formatted strictly to Government GST Offline Tool template', 'xlsx'),
  json('GST Portal JSON (.json)', 'Direct upload to Government GST Portal (gst.gov.in)', 'json'),
  csv('GST Portal CSV (.csv)', 'Official Table 4, 7, 12, 13 sheets for offline tool import', 'csv');

  const GstExportFormat(this.label, this.description, this.extension);
  final String label;
  final String description;
  final String extension;
}

class GstAuditIssue {
  final String title;
  final String description;
  final String? documentNumber;
  final bool isError;

  const GstAuditIssue({
    required this.title,
    required this.description,
    this.documentNumber,
    this.isError = false,
  });
}

class GstReportsService {
  GstReportsService._();
  static final GstReportsService instance = GstReportsService._();

  // --------------------------------------------------------------------------
  // Utility & Conversion Helpers
  // --------------------------------------------------------------------------

  /// Converts paise to Rupees number with 2 decimals (e.g. 100000 -> 1000.00).
  static double toRupees(int paise) => ((paise / 100.0) * 100).round() / 100.0;

  /// Formats currency in Rupees string (e.g. "Rs. 1,000.00").
  static String money(int paise) => formatPaisePdf(paise, prefixRs: true);

  /// Formats ISO date 'YYYY-MM-DD' into GST Portal official standard 'DD-MM-YYYY'.
  static String formatGstDate(String isoDate) {
    try {
      final parts = isoDate.split('-');
      if (parts.length == 3) {
        return '${parts[2].padLeft(2, '0')}-${parts[1].padLeft(2, '0')}-${parts[0]}';
      }
    } catch (e) { ErrorReporter.note(e, where: 'GST date'); }
    return isoDate;
  }

  /// Derives financial period string 'MMYYYY' for GST Portal (e.g. September 2026 -> '092026').
  static String formatFp(DateTime? date) {
    final d = date ?? DateTime.now();
    final mm = d.month.toString().padLeft(2, '0');
    final yyyy = d.year.toString();
    return '$mm$yyyy';
  }

  /// Extracts 2-digit state code from GSTIN or state name.
  static String resolveStateCode({String? gstin, String? stateName, String defaultCode = '29'}) {
    if (gstin != null && gstin.trim().length >= 2) {
      final code = gstin.trim().substring(0, 2);
      if (int.tryParse(code) != null) return code.padLeft(2, '0');
    }
    if (stateName != null && stateName.trim().isNotEmpty) {
      final clean = stateName.trim().toLowerCase().replaceAll('&', 'and').replaceAll(RegExp(r'\s+'), ' ');
      if (int.tryParse(clean) != null) {
        return clean.padLeft(2, '0');
      }
      for (final entry in GstService.stateCodes.entries) {
        final entryVal = entry.value.toLowerCase().replaceAll('&', 'and').replaceAll(RegExp(r'\s+'), ' ');
        if (entryVal == clean || entry.key.toLowerCase() == clean) {
          return entry.key.padLeft(2, '0');
        }
      }
    }
    return defaultCode.padLeft(2, '0');
  }

  /// Audits GSTR-1 dataset and returns list of compliance issues.
  /// GST rates the portal accepts.
  static const List<double> validGstRates = [0, 0.1, 0.25, 1, 1.5, 3, 5, 6, 7.5, 12, 18, 28, 40];

  static double snapGstRate(double r) =>
      validGstRates.reduce((a, b) => (a - r).abs() <= (b - r).abs() ? a : b);

  /// One document (invoice / credit note) split per GST rate, in paise:
  /// [{rt, txval, iamt, camt, samt}]. Uses the item lines when present;
  /// whatever rounding/discount difference remains goes to the last rate so
  /// the totals always equal the document's own taxable and tax amounts.
  static List<Map<String, dynamic>> rateBreakup(Map<String, dynamic> doc) {
    final taxable = (doc['taxable'] as num?)?.toInt() ?? 0;
    final cgst = (doc['cgst'] as num?)?.toInt() ?? 0;
    final sgst = (doc['sgst'] as num?)?.toInt() ?? 0;
    final igst = (doc['igst'] as num?)?.toInt() ?? 0;
    final inter = igst > 0 || (doc['gst_type']?.toString() == 'inter' && cgst == 0 && sgst == 0);
    final raw = (doc['rate_lines'] as List?)?.cast<Map>() ?? const <Map>[];
    final lines = <Map<String, dynamic>>[];
    for (final l in raw) {
      final tx = (l['txval'] as num?)?.toInt() ?? 0;
      final tax = (l['tax'] as num?)?.toInt() ?? 0;
      if (tx == 0 && tax == 0) continue;
      lines.add({'rt': snapGstRate((l['rt'] as num?)?.toDouble() ?? 0), 'txval': tx, 'tax': tax});
    }
    if (lines.isEmpty) {
      final r = taxable > 0 ? (cgst + sgst + igst) * 100.0 / taxable : 0.0;
      lines.add({'rt': snapGstRate(r), 'txval': taxable, 'tax': cgst + sgst + igst});
    }
    // Merge equal rates, then make the totals match the document.
    final merged = <double, Map<String, dynamic>>{};
    for (final l in lines) {
      final m = merged.putIfAbsent(l['rt'] as double, () => {'rt': l['rt'], 'txval': 0, 'tax': 0});
      m['txval'] = (m['txval'] as int) + (l['txval'] as int);
      m['tax'] = (m['tax'] as int) + (l['tax'] as int);
    }
    final out = merged.values.toList();
    final last = out.last;
    last['txval'] = (last['txval'] as int) + taxable - out.fold<int>(0, (a, l) => a + (l['txval'] as int));
    final totalTax = cgst + sgst + igst;
    last['tax'] = (last['tax'] as int) + totalTax - out.fold<int>(0, (a, l) => a + (l['tax'] as int));
    var cLeft = cgst;
    return [
      for (var i = 0; i < out.length; i++)
        () {
          final tax = out[i]['tax'] as int;
          if (inter) return {'rt': out[i]['rt'], 'txval': out[i]['txval'], 'iamt': tax, 'camt': 0, 'samt': 0};
          final c = i == out.length - 1 ? cLeft : tax ~/ 2;
          cLeft -= c;
          return {'rt': out[i]['rt'], 'txval': out[i]['txval'], 'iamt': 0, 'camt': c, 'samt': tax - c};
        }(),
    ];
  }

  static List<Map<String, dynamic>> _itms(Map<String, dynamic> doc, {bool withIntra = true}) {
    final parts = rateBreakup(doc);
    return [
      for (var i = 0; i < parts.length; i++)
        {
          'num': i + 1,
          'itm_det': {
            'rt': parts[i]['rt'],
            'txval': toRupees(parts[i]['txval'] as int),
            'iamt': toRupees(parts[i]['iamt'] as int),
            if (withIntra) 'camt': toRupees(parts[i]['camt'] as int),
            if (withIntra) 'samt': toRupees(parts[i]['samt'] as int),
            'csamt': 0.0,
          }
        }
    ];
  }

  Future<List<GstAuditIssue>> auditGstr1Data({
    required Business business,
    DateTime? from,
    DateTime? to,
  }) async {
    final issues = <GstAuditIssue>[];
    final bizId = business.id ?? Repository.instance.session.businessId ?? 1;
    final sections = await Repository.instance.getGstr1Data(bizId, from: from, to: to);
    final hsnItems = await Repository.instance.getHsnSummary(bizId, from: from, to: to);

    // 0. The business's own GSTIN
    final ownGstin = business.gstin?.trim().toUpperCase() ?? '';
    if (!GstService.isValidGstinFormat(ownGstin)) {
      issues.add(GstAuditIssue(
        title: 'Business GSTIN missing or invalid',
        description: 'Add your 15-character GSTIN in Business details. The GST portal rejects a file without it.',
        isError: true,
      ));
    }

    // 1. Audit B2B Invoices
    final b2bSection = sections.firstWhere((s) => s.code == 'B2B', orElse: () => Gstr1Section(code: 'B2B', title: '', subtitle: '', count: 0, taxableAmount: 0, cgst: 0, sgst: 0, igst: 0, totalTax: 0, totalValue: 0, items: []));
    for (final itm in b2bSection.items) {
      final docNum = itm['number'] as String? ?? 'Invoice';
      final ctin = (itm['customer_gstin'] as String?)?.trim() ?? '';
      if (ctin.isEmpty) {
        issues.add(GstAuditIssue(
          title: '$docNum: Missing Recipient GSTIN',
          description: 'B2B invoice has no GSTIN recorded for customer ${itm['customer_name'] ?? ""}.',
          documentNumber: docNum,
          isError: true,
        ));
      } else if (!GstService.isValidGstinFormat(ctin)) {
        issues.add(GstAuditIssue(
          title: '$docNum: Invalid GSTIN Format',
          description: 'GSTIN "$ctin" does not conform to 15-character standard GSTIN format.',
          documentNumber: docNum,
          isError: true,
        ));
      }

      final pos = itm['place_of_supply'] as String? ?? itm['customer_state'] as String?;
      if (pos == null || pos.trim().isEmpty) {
        issues.add(GstAuditIssue(
          title: '$docNum: Missing Place of Supply',
          description: 'Place of supply (POS) is not defined for this invoice.',
          documentNumber: docNum,
        ));
      }
    }

    // 2. Audit HSN Items
    for (final h in hsnItems) {
      final hsn = h.hsn.trim();
      if (hsn.isEmpty || hsn == 'NA' || hsn == '0000') {
        issues.add(GstAuditIssue(
          title: 'Missing HSN: ${h.description}',
          description: 'Item "${h.description}" has no HSN/SAC code. Add it in the product, then export again.',
          isError: true,
        ));
      } else if (!RegExp(r'^\d{4}(\d{2})?(\d{2})?$').hasMatch(hsn)) {
        issues.add(GstAuditIssue(
          title: 'Invalid HSN: ${h.description}',
          description: 'HSN/SAC "$hsn" must be 4, 6 or 8 digits.',
          isError: true,
        ));
      }
      if (h.uqc.trim().isEmpty || h.uqc.trim() == 'OTH') {
        issues.add(GstAuditIssue(
          title: 'Non-Standard UQC: ${h.description}',
          description: 'Item "${h.description}" has generic or missing Unit Quantity Code.',
        ));
      }
    }

    return issues;
  }

  /// GSTR-2B / GSTR-3B: the business's own GSTIN is the one thing the portal needs.
  List<GstAuditIssue> _businessGstinIssues(Business business) {
    final gstin = business.gstin?.trim().toUpperCase() ?? '';
    if (GstService.isValidGstinFormat(gstin)) return const [];
    return const [
      GstAuditIssue(
        title: 'Business GSTIN missing or invalid',
        description: 'Add your 15-character GSTIN in Business details. Without it the portal will not accept the JSON file.',
        isError: true,
      ),
    ];
  }

  /// Interactive Pre-Export Audit Guard dialog.
  Future<bool> runPreExportAuditGuard(
    BuildContext context, {
    required Business business,
    DateTime? from,
    DateTime? to,
    GstReturnType returnType = GstReturnType.gstr1,
  }) async {
    final issues = returnType == GstReturnType.gstr1
        ? await auditGstr1Data(business: business, from: from, to: to)
        : _businessGstinIssues(business);
    if (issues.isEmpty) return true;
    if (!context.mounted) return false;

    final proceed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: Colors.amber.shade100,
                shape: BoxShape.circle,
              ),
              child: Icon(Icons.warning_amber_rounded, color: Colors.amber.shade900, size: 22),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                '${returnType.title} check before export',
                style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
              ),
            ),
          ],
        ),
        content: SizedBox(
          width: double.maxFinite,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Found ${issues.length} thing${issues.length == 1 ? "" : "s"} to check. The GST portal may reject the file until '
                'these are fixed, but you can still create the report as it is.',
                style: const TextStyle(fontSize: 13, color: StitchColors.textSecondary, height: 1.3),
              ),
              const SizedBox(height: 12),
              Flexible(
                child: Container(
                  constraints: const BoxConstraints(maxHeight: 260),
                  decoration: BoxDecoration(
                    color: const Color(0xFFF8FAFC),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: const Color(0xFFE2E8F0)),
                  ),
                  child: ListView.separated(
                    shrinkWrap: true,
                    padding: const EdgeInsets.all(8),
                    itemCount: issues.length,
                    separatorBuilder: (_, __) => const Divider(height: 12),
                    itemBuilder: (ctx, i) {
                      final iss = issues[i];
                      return Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(
                            iss.isError ? Icons.error_outline_rounded : Icons.info_outline_rounded,
                            size: 16,
                            color: iss.isError ? Colors.red.shade700 : Colors.amber.shade800,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  iss.title,
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w700,
                                    color: iss.isError ? Colors.red.shade800 : StitchColors.textPrimary,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  iss.description,
                                  style: const TextStyle(fontSize: 11, color: StitchColors.textSecondary),
                                ),
                              ],
                            ),
                          ),
                        ],
                      );
                    },
                  ),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            key: const ValueKey('gst-audit-review'),
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Review & Fix', style: TextStyle(fontWeight: FontWeight.w600)),
          ),
          // Always allowed: the report is created exactly as the data is now.
          FilledButton.icon(
            key: const ValueKey('gst-audit-create-anyway'),
            onPressed: () => Navigator.of(ctx).pop(true),
            style: FilledButton.styleFrom(
              backgroundColor: issues.any((i) => i.isError) ? Colors.orange.shade800 : StitchColors.primary,
            ),
            icon: const Icon(Icons.arrow_forward_rounded, size: 18),
            label: const Text('Create anyway'),
          ),
        ],
        actionsAlignment: MainAxisAlignment.spaceBetween,
      ),
    );

    return proceed == true;
  }

  // ==========================================================================
  // 1. GSTR-1 (OUTWARD SUPPLIES / SALES)
  // ==========================================================================

  /// Generates Government GST Portal Direct Upload JSON for GSTR-1.
  /// Compliant with GSTN Offline Tool Schema v1.3.
  Future<String> generateGstr1Json({
    required Business business,
    DateTime? from,
    DateTime? to,
    bool ignoreIssues = false,
  }) async {
    final gstin = business.gstin?.trim().toUpperCase() ?? '';
    if (!ignoreIssues && !GstService.isValidGstinFormat(gstin)) {
      throw Exception('Add your business GSTIN (15 characters) in Business details before exporting GSTR-1.');
    }
    final bizId = business.id ?? Repository.instance.session.businessId ?? 1;
    final sections = await Repository.instance.getGstr1Data(bizId, from: from, to: to);
    final hsnB2b = await Repository.instance.getHsnSummary(bizId, from: from, to: to, recipient: 'b2b');
    final hsnB2c = await Repository.instance.getHsnSummary(bizId, from: from, to: to, recipient: 'b2c');
    final fp = formatFp(from ?? to ?? DateTime.now());
    final homeState = resolveStateCode(gstin: gstin);

    Gstr1Section section(String code) => sections.firstWhere((s) => s.code == code,
        orElse: () => Gstr1Section(code: code, title: '', subtitle: '', count: 0, taxableAmount: 0, cgst: 0, sgst: 0, igst: 0, totalTax: 0, totalValue: 0, items: []));
    String docNo(Map<String, dynamic> itm, [String key = 'number']) => (itm[key] ?? '').toString().trim();
    String docDate(Map<String, dynamic> itm, [String key = 'date']) =>
        formatGstDate((itm[key] ?? isoDate(DateTime.now())).toString().split('T').first);

    // 4A/4B/4C/6B/6C - B2B invoices, grouped by the customer's GSTIN.
    final b2bMap = <String, List<Map<String, dynamic>>>{};
    for (final itm in section('B2B').items) {
      b2bMap.putIfAbsent((itm['customer_gstin'] as String).trim().toUpperCase(), () => []).add(itm);
    }
    final b2bList = [
      for (final e in b2bMap.entries)
        {
          'ctin': e.key,
          'inv': [
            for (final itm in e.value)
              {
                'inum': docNo(itm),
                'idt': docDate(itm),
                'val': toRupees((itm['total'] as num?)?.toInt() ?? 0),
                'pos': resolveStateCode(
                    gstin: e.key,
                    stateName: (itm['place_of_supply'] as String?) ?? (itm['customer_state'] as String?),
                    defaultCode: homeState),
                'rchrg': (itm['reverse_charge'] == 1 || itm['reverse_charge'] == true) ? 'Y' : 'N',
                'inv_typ': 'R',
                'itms': _itms(itm),
              }
          ],
        }
    ];

    // 5 - B2C large: inter-state bills to unregistered buyers above Rs 1 lakh.
    final b2clMap = <String, List<Map<String, dynamic>>>{};
    for (final itm in section('B2CL').items) {
      final posState = (itm['place_of_supply'] as String?) ?? (itm['customer_state'] as String?);
      b2clMap.putIfAbsent(resolveStateCode(stateName: posState, defaultCode: homeState), () => []).add(itm);
    }
    final b2clList = [
      for (final e in b2clMap.entries)
        {
          'pos': e.key,
          'inv': [
            for (final itm in e.value)
              {
                'inum': docNo(itm),
                'idt': docDate(itm),
                'val': toRupees((itm['total'] as num?)?.toInt() ?? 0),
                'itms': _itms(itm, withIntra: false),
              }
          ],
        }
    ];

    // 7 - B2C small: summary per (supply type, place of supply, rate). Credit
    // notes to unregistered buyers reduce these totals.
    final b2csGroups = <String, Map<String, dynamic>>{};
    void addB2cs(Map<String, dynamic> doc, int sign) {
      final posState = (doc['place_of_supply'] as String?) ?? (doc['customer_state'] as String?);
      final pos = resolveStateCode(stateName: posState, defaultCode: homeState);
      final isInter = ((doc['igst'] as num?)?.toInt() ?? 0) > 0;
      for (final part in rateBreakup(doc)) {
        final rate = part['rt'] as double;
        final g = b2csGroups.putIfAbsent('${isInter ? 'INTER' : 'INTRA'}_${pos}_$rate', () => {
              'sply_ty': isInter ? 'INTER' : 'INTRA',
              'pos': pos,
              'typ': 'OE',
              'rt': rate,
              'tx': 0,
              'i': 0,
              'c': 0,
              's': 0,
            });
        g['tx'] = (g['tx'] as int) + sign * (part['txval'] as int);
        g['i'] = (g['i'] as int) + sign * (part['iamt'] as int);
        g['c'] = (g['c'] as int) + sign * (part['camt'] as int);
        g['s'] = (g['s'] as int) + sign * (part['samt'] as int);
      }
    }

    for (final doc in section('B2CS').items) {
      addB2cs(doc, 1);
    }

    // 9B - credit notes: registered buyers -> CDNR; unregistered -> reduce B2CS.
    final cdnrMap = <String, List<Map<String, dynamic>>>{};
    for (final itm in section('CDNR').items) {
      final ctin = (itm['party_gstin'] as String?)?.trim().toUpperCase() ?? '';
      if (GstService.isValidGstinFormat(ctin)) {
        cdnrMap.putIfAbsent(ctin, () => []).add(itm);
      } else {
        addB2cs(itm, -1);
      }
    }
    final cdnrList = [
      for (final e in cdnrMap.entries)
        {
          'ctin': e.key,
          'nt': [
            for (final itm in e.value)
              {
                'ntty': 'C',
                'nt_num': docNo(itm),
                'nt_dt': docDate(itm),
                'val': toRupees((itm['total'] as num?)?.toInt() ?? 0),
                'pos': resolveStateCode(
                    gstin: e.key, stateName: itm['customer_state'] as String?, defaultCode: homeState),
                'rchrg': 'N',
                'inv_typ': 'R',
                'itms': _itms(itm),
              }
          ],
        }
    ];

    final b2csList = [
      for (final g in b2csGroups.values)
        if ((g['tx'] as int) != 0 || (g['i'] as int) != 0 || (g['c'] as int) != 0)
          {
            'sply_ty': g['sply_ty'],
            'pos': g['pos'],
            'typ': 'OE',
            'rt': g['rt'],
            'txval': toRupees(g['tx'] as int),
            if (g['sply_ty'] == 'INTER') 'iamt': toRupees(g['i'] as int),
            if (g['sply_ty'] == 'INTRA') 'camt': toRupees(g['c'] as int),
            if (g['sply_ty'] == 'INTRA') 'samt': toRupees(g['s'] as int),
            'csamt': 0.0,
          }
    ];

    // 6A - exports: with tax paid (WPAY) or under LUT/bond (WOPAY).
    final expByType = <String, List<Map<String, dynamic>>>{};
    for (final itm in section('EXP').items) {
      final paid = ((itm['igst'] as num?)?.toInt() ?? 0) > 0;
      expByType.putIfAbsent(paid ? 'WPAY' : 'WOPAY', () => []).add(itm);
    }
    final expList = [
      for (final e in expByType.entries)
        {
          'exp_typ': e.key,
          'inv': [
            for (final itm in e.value)
              {
                'inum': docNo(itm),
                'idt': docDate(itm),
                'val': toRupees((itm['total'] as num?)?.toInt() ?? 0),
                'itms': [
                  for (final part in rateBreakup(itm))
                    {
                      'txval': toRupees(part['txval'] as int),
                      'rt': part['rt'],
                      'iamt': toRupees(part['iamt'] as int),
                      'csamt': 0.0,
                    }
                ],
              }
          ],
        }
    ];

    // 12 - HSN summary, split into B2B and B2C, one row per HSN + rate + unit.
    List<Map<String, dynamic>> hsnRows(List<HsnTaxSummaryItem> items) {
      var n = 1;
      return [
        for (final h in items)
          if (h.taxableValue != 0)
            {
              'num': n++,
              'hsn_sc': h.hsn,
              'uqc': h.uqc,
              'qty': h.uqc == 'NA' ? 0 : double.parse(h.totalQuantity.toStringAsFixed(2)),
              'rt': snapGstRate(h.gstRate.toDouble()),
              'txval': toRupees(h.taxableValue),
              'iamt': toRupees(h.igst),
              'camt': toRupees(h.cgst),
              'samt': toRupees(h.sgst),
              'csamt': 0.0,
            }
      ];
    }

    final hsnB2bRows = hsnRows(hsnB2b);
    final hsnB2cRows = hsnRows(hsnB2c);

    // 13 - documents issued: one range per number series (each phone has its
    // own series, e.g. INV-0001.. and INV-B-0001..), for invoices and credit notes.
    String seriesOf(String number) => number.replaceFirst(RegExp(r'\d+$'), '');
    int tailNo(String number) => int.tryParse(RegExp(r'(\d+)$').firstMatch(number)?.group(1) ?? '') ?? 0;
    List<Map<String, dynamic>> ranges(List<Map<String, dynamic>> docs, bool Function(Map<String, dynamic>) isCancelled) {
      final bySeries = <String, List<Map<String, dynamic>>>{};
      for (final d in docs) {
        final no = docNo(d);
        if (no.isEmpty) continue;
        bySeries.putIfAbsent(seriesOf(no), () => []).add(d);
      }
      var n = 1;
      final out = <Map<String, dynamic>>[];
      for (final list in bySeries.values) {
        list.sort((a, b) => tailNo(docNo(a)).compareTo(tailNo(docNo(b))));
        final canc = list.where(isCancelled).length;
        out.add({
          'num': n++,
          'from': docNo(list.first),
          'to': docNo(list.last),
          'totnum': list.length,
          'cancel': canc,
          'net_issue': list.length - canc,
        });
      }
      return out;
    }

    final invoiceDocs = [
      for (final c in ['B2B', 'B2CL', 'EXP', 'B2CS']) ...section(c).items,
      ...section('CANC').items.map((m) => {...m, '_cancelled': true}),
    ];
    final docDet = <Map<String, dynamic>>[
      if (invoiceDocs.isNotEmpty)
        {
          'doc_num': 1,
          'doc_typ': 'Invoices for outward supply',
          'docs': ranges(invoiceDocs, (d) => d['_cancelled'] == true),
        },
      if (section('CDNR').items.isNotEmpty)
        {
          'doc_num': 5,
          'doc_typ': 'Credit Note',
          'docs': ranges(section('CDNR').items, (_) => false),
        },
    ];

    // The portal rejects empty lists, so only sections with data are included.
    final payload = <String, dynamic>{
      'gstin': gstin,
      'fp': fp,
      'version': 'GST3.2.2',
      'hash': 'hash',
      if (b2bList.isNotEmpty) 'b2b': b2bList,
      if (b2clList.isNotEmpty) 'b2cl': b2clList,
      if (b2csList.isNotEmpty) 'b2cs': b2csList,
      if (cdnrList.isNotEmpty) 'cdnr': cdnrList,
      if (expList.isNotEmpty) 'exp': expList,
      if (hsnB2bRows.isNotEmpty || hsnB2cRows.isNotEmpty)
        'hsn': {
          if (hsnB2bRows.isNotEmpty) 'hsn_b2b': hsnB2bRows,
          if (hsnB2cRows.isNotEmpty) 'hsn_b2c': hsnB2cRows,
        },
      if (docDet.isNotEmpty) 'doc_issue': {'doc_det': docDet},
    };

    return const JsonEncoder.withIndent('  ').convert(payload);
  }

  /// Generates official Government GST Portal CSV for GSTR-1.
  /// Formatted to official GST Offline Tool specifications (Table 4 B2B, Table 7 B2CS, Table 12 HSN, Table 13 Docs).
  Future<String> generateGstr1Csv({
    required Business business,
    DateTime? from,
    DateTime? to,
    String table = 'all',
  }) async {
    final bizId = business.id ?? Repository.instance.session.businessId ?? 1;
    final sections = await Repository.instance.getGstr1Data(bizId, from: from, to: to);
    final hsnItems = await Repository.instance.getHsnSummary(bizId, from: from, to: to);
    final gstin = business.gstin?.trim().toUpperCase() ?? '';
    if (!GstService.isValidGstinFormat(gstin)) {
      throw Exception('Add your business GSTIN (15 characters) in Business details before exporting.');
    }

    final b2bSection = sections.firstWhere((s) => s.code == 'B2B', orElse: () => Gstr1Section(code: 'B2B', title: '', subtitle: '', count: 0, taxableAmount: 0, cgst: 0, sgst: 0, igst: 0, totalTax: 0, totalValue: 0, items: []));
    final b2clSection = sections.firstWhere((s) => s.code == 'B2CL', orElse: () => Gstr1Section(code: 'B2CL', title: '', subtitle: '', count: 0, taxableAmount: 0, cgst: 0, sgst: 0, igst: 0, totalTax: 0, totalValue: 0, items: []));
    final expSection = sections.firstWhere((s) => s.code == 'EXP', orElse: () => Gstr1Section(code: 'EXP', title: '', subtitle: '', count: 0, taxableAmount: 0, cgst: 0, sgst: 0, igst: 0, totalTax: 0, totalValue: 0, items: []));
    final b2csSection = sections.firstWhere((s) => s.code == 'B2CS', orElse: () => Gstr1Section(code: 'B2CS', title: '', subtitle: '', count: 0, taxableAmount: 0, cgst: 0, sgst: 0, igst: 0, totalTax: 0, totalValue: 0, items: []));
    final cancSection = sections.firstWhere((s) => s.code == 'CANC', orElse: () => Gstr1Section(code: 'CANC', title: '', subtitle: '', count: 0, taxableAmount: 0, cgst: 0, sgst: 0, igst: 0, totalTax: 0, totalValue: 0, items: []));

    final validDocs = [...b2bSection.items, ...b2clSection.items, ...expSection.items, ...b2csSection.items];
    final validDocsCount = validDocs.length;
    final cancDocsCount = cancSection.count;
    final totDocs = validDocsCount + cancDocsCount;

    final allDocs = [...validDocs, ...cancSection.items];
    allDocs.sort((a, b) => (a['number'] ?? '').toString().compareTo((b['number'] ?? '').toString()));
    final minNum = allDocs.isNotEmpty ? allDocs.first['number']?.toString() ?? '1' : '1';
    final maxNum = allDocs.isNotEmpty ? allDocs.last['number']?.toString() ?? '1' : '1';

    String escapeCsv(dynamic val) {
      if (val == null) return '';
      final str = val.toString();
      if (str.contains(',') || str.contains('"') || str.contains('\n')) {
        return '"${str.replaceAll('"', '""')}"';
      }
      return str;
    }

    final sb = StringBuffer();

    // 1. Table 4: B2B Invoices
    if (table == 'all' || table.toLowerCase() == 'b2b') {
      if (table == 'all') sb.writeln('# === GSTR-1 TABLE 4: B2B INVOICES ===');
      sb.writeln('GSTIN/UIN of Recipient,Receiver Name,Invoice Number,Invoice date,Invoice Value,Place Of Supply,Reverse Charge,Applicable % of Tax Rate,Invoice Type,E-Commerce GSTIN,Rate,Taxable Value,Cess Amount');
      for (final itm in b2bSection.items) {
        final ctin = (itm['customer_gstin'] as String?)?.trim().toUpperCase() ?? '';
        final receiverName = (itm['customer_name'] as String?) ?? 'Registered Client';
        final inum = itm['number'] ?? '';
        final idt = formatGstDate(itm['date'] ?? isoDate(DateTime.now()));
        final total = (itm['total'] as num?)?.toInt() ?? 0;
        final pos = resolveStateCode(gstin: ctin, stateName: itm['customer_state'] as String?, defaultCode: resolveStateCode(gstin: gstin));
        final rchrg = (itm['reverse_charge'] == 1 || itm['reverse_charge'] == true) ? 'Y' : 'N';
        for (final part in rateBreakup(itm)) {
          final rate = part['rt'] as double;
          sb.writeln('${escapeCsv(ctin)},${escapeCsv(receiverName)},${escapeCsv(inum)},${escapeCsv(idt)},${toRupees(total).toStringAsFixed(2)},${escapeCsv(pos)},$rchrg,,Regular,,${rate.toStringAsFixed(rate == rate.roundToDouble() ? 1 : 2)},${toRupees(part['txval'] as int).toStringAsFixed(2)},0.00');
        }
      }
      if (table == 'all') sb.writeln();
    }

    // 2. Table 7: B2CS (Small) Supplies
    if (table == 'all' || table.toLowerCase() == 'b2cs') {
      if (table == 'all') sb.writeln('# === GSTR-1 TABLE 7: B2CS (SMALL) SUPPLIES ===');
      sb.writeln('Type,Place Of Supply,Applicable % of Tax Rate,Rate,Taxable Value,Cess Amount,E-Commerce GSTIN');
      final b2csGroups = <String, Map<String, dynamic>>{};
      for (final itm in b2csSection.items) {
        final posState = (itm['place_of_supply'] as String?) ?? (itm['customer_state'] as String?);
        final pos = resolveStateCode(stateName: posState, defaultCode: resolveStateCode(gstin: gstin));
        for (final part in rateBreakup(itm)) {
          final rate = part['rt'] as double;
          final key = '${pos}_$rate';
          final grp = b2csGroups.putIfAbsent(key, () => {'pos': pos, 'rt': rate, 'txval_paise': 0});
          grp['txval_paise'] = (grp['txval_paise'] as int) + (part['txval'] as int);
        }
      }
      for (final g in b2csGroups.values) {
        final pos = g['pos'];
        final rt = (g['rt'] as double).toStringAsFixed(1);
        final txval = toRupees(g['txval_paise'] as int).toStringAsFixed(2);
        sb.writeln('OE,${escapeCsv(pos)},,$rt,$txval,0.00,');
      }
      if (table == 'all') sb.writeln();
    }

    // 3. Table 12: HSN Summary
    if (table == 'all' || table.toLowerCase() == 'hsn') {
      if (table == 'all') sb.writeln('# === GSTR-1 TABLE 12: HSN SUMMARY ===');
      sb.writeln('HSN,Description,UQC,Total Quantity,Total Value,Taxable Value,Integrated Tax Amount,Central Tax Amount,State/UT Tax Amount,Cess Amount');
      for (final h in hsnItems) {
        sb.writeln('${escapeCsv(h.hsn)},${escapeCsv(h.description)},${escapeCsv(h.uqc)},${h.totalQuantity},${toRupees(h.totalValue).toStringAsFixed(2)},${toRupees(h.taxableValue).toStringAsFixed(2)},${toRupees(h.igst).toStringAsFixed(2)},${toRupees(h.cgst).toStringAsFixed(2)},${toRupees(h.sgst).toStringAsFixed(2)},0.00');
      }
      if (table == 'all') sb.writeln();
    }

    // 4. Table 13: Documents Summary
    if (table == 'all' || table.toLowerCase() == 'docs') {
      if (table == 'all') sb.writeln('# === GSTR-1 TABLE 13: DOCUMENTS ISSUED ===');
      sb.writeln('Nature of Document,Sr. No. From,Sr. No. To,Total Number,Cancelled,Net Issued');
      sb.writeln('Invoices for outward supply,${escapeCsv(minNum)},${escapeCsv(maxNum)},$totDocs,$cancDocsCount,$validDocsCount');
    }

    return sb.toString();
  }

  /// Generates Government GST Portal Offline Tool Excel Workbook (.xlsx) for GSTR-1.
  Future<Uint8List> generateGstr1Excel({
    required Business business,
    DateTime? from,
    DateTime? to,
  }) async {
    final bizId = business.id ?? Repository.instance.session.businessId ?? 1;
    final sections = await Repository.instance.getGstr1Data(bizId, from: from, to: to);
    final hsnItems = await Repository.instance.getHsnSummary(bizId, from: from, to: to);
    final myState = resolveStateCode(gstin: business.gstin);

    final excel = xl.Excel.createExcel();

    // 1. Sheet: b2b
    final b2bSheet = excel['b2b'];
    b2bSheet.appendRow([
      'GSTIN/UIN of Recipient',
      'Receiver Name',
      'Invoice Number',
      'Invoice date',
      'Invoice Value',
      'Place Of Supply',
      'Reverse Charge',
      'Applicable % of Tax Rate',
      'Invoice Type',
      'E-Commerce GSTIN',
      'Rate',
      'Taxable Value',
      'Cess Amount',
    ]);

    final b2bSection = sections.firstWhere((s) => s.code == 'B2B', orElse: () => Gstr1Section(code: 'B2B', title: '', subtitle: '', count: 0, taxableAmount: 0, cgst: 0, sgst: 0, igst: 0, totalTax: 0, totalValue: 0, items: []));
    for (final itm in b2bSection.items) {
      for (final part in rateBreakup(itm)) {
      final taxable = part['txval'] as int;
      final rate = part['rt'] as double;
      final ctin = (itm['customer_gstin'] as String?)?.trim() ?? '';
      final posState = (itm['place_of_supply'] as String?) ?? (itm['customer_state'] as String?);
      final pos = resolveStateCode(gstin: ctin, stateName: posState, defaultCode: myState);
      final rchrg = (itm['reverse_charge'] == 1 || itm['reverse_charge'] == true) ? 'Y' : 'N';

      b2bSheet.appendRow([
        ctin,
        itm['customer_name'] ?? itm['party_name'] ?? '',
        itm['number'] ?? '',
        formatGstDate(itm['date'] ?? ''),
        toRupees((itm['total'] as num?)?.toInt() ?? 0),
        '$pos-${GstService.stateCodes[pos] ?? "State"}',
        rchrg,
        '',
        'Regular',
        '',
        rate,
        toRupees(taxable),
        0.0,
      ]);
      }
    }

    // 2. Sheet: b2cl (Inter-state unregistered supplies > 2.5 Lakh)
    final b2clSheet = excel['b2cl'];
    b2clSheet.appendRow([
      'Invoice Number',
      'Invoice date',
      'Invoice Value',
      'Place Of Supply',
      'Applicable % of Tax Rate',
      'Rate',
      'Taxable Value',
      'Cess Amount',
      'E-Commerce GSTIN',
    ]);

    final b2clSection = sections.firstWhere((s) => s.code == 'B2CL', orElse: () => Gstr1Section(code: 'B2CL', title: '', subtitle: '', count: 0, taxableAmount: 0, cgst: 0, sgst: 0, igst: 0, totalTax: 0, totalValue: 0, items: []));
    for (final itm in b2clSection.items) {
      for (final part in rateBreakup(itm)) {
      final taxable = part['txval'] as int;
      final rate = part['rt'] as double;
      final posState = (itm['place_of_supply'] as String?) ?? (itm['customer_state'] as String?);
      final pos = resolveStateCode(stateName: posState, defaultCode: myState);

      b2clSheet.appendRow([
        itm['number'] ?? '',
        formatGstDate(itm['date'] ?? ''),
        toRupees((itm['total'] as num?)?.toInt() ?? 0),
        '$pos-${GstService.stateCodes[pos] ?? "State"}',
        '',
        rate,
        toRupees(taxable),
        0.0,
        '',
      ]);
      }
    }

    // 3. Sheet: b2cs (Small B2C supplies)
    final b2csSheet = excel['b2cs'];
    b2csSheet.appendRow([
      'Type',
      'Place Of Supply',
      'Applicable % of Tax Rate',
      'Rate',
      'Taxable Value',
      'Cess Amount',
      'E-Commerce GSTIN',
    ]);

    final b2csSection = sections.firstWhere((s) => s.code == 'B2CS', orElse: () => Gstr1Section(code: 'B2CS', title: '', subtitle: '', count: 0, taxableAmount: 0, cgst: 0, sgst: 0, igst: 0, totalTax: 0, totalValue: 0, items: []));
    for (final itm in b2csSection.items) {
      for (final part in rateBreakup(itm)) {
      final taxable = part['txval'] as int;
      final rate = part['rt'] as double;
      final posState = (itm['place_of_supply'] as String?) ?? (itm['customer_state'] as String?);
      final pos = resolveStateCode(stateName: posState, defaultCode: myState);

      b2csSheet.appendRow([
        'OE',
        '$pos-${GstService.stateCodes[pos] ?? "State"}',
        '',
        rate,
        toRupees(taxable),
        0.0,
        '',
      ]);
      }
    }

    // 4. Sheet: cdnr (Credit / Debit Notes)
    final cdnrSheet = excel['cdnr'];
    cdnrSheet.appendRow([
      'GSTIN/UIN of Recipient',
      'Receiver Name',
      'Note/Refund Voucher Number',
      'Note/Refund Voucher date',
      'Document Type',
      'Place Of Supply',
      'Note/Refund Voucher Value',
      'Applicable % of Tax Rate',
      'Rate',
      'Taxable Value',
      'Cess Amount',
      'Pre GST',
    ]);

    final cdnrSection = sections.firstWhere((s) => s.code == 'CDNR', orElse: () => Gstr1Section(code: 'CDNR', title: '', subtitle: '', count: 0, taxableAmount: 0, cgst: 0, sgst: 0, igst: 0, totalTax: 0, totalValue: 0, items: []));
    for (final itm in cdnrSection.items) {
      final total = (itm['total'] as num?)?.toInt() ?? 0;
      final ctin = (itm['party_gstin'] as String?)?.trim() ?? '';
      final pos = resolveStateCode(gstin: ctin, defaultCode: myState);
      for (final part in rateBreakup(itm)) {
      final taxable = part['txval'] as int;
      final rate = part['rt'] as double;

      cdnrSheet.appendRow([
        ctin,
        itm['party_name'] ?? '',
        itm['number'] ?? '',
        formatGstDate(itm['date'] ?? ''),
        'C',
        '$pos-${GstService.stateCodes[pos] ?? "State"}',
        toRupees(total),
        '',
        rate,
        toRupees(taxable),
        0.0,
        'N',
      ]);
      }
    }

    // 5. Sheet: hsn
    final hsnSheet = excel['hsn'];
    hsnSheet.appendRow([
      'HSN',
      'Description',
      'UQC',
      'Total Quantity',
      'Total Value',
      'Taxable Value',
      'Integrated Tax Amount',
      'Central Tax Amount',
      'State/UT Tax Amount',
      'Cess Amount',
    ]);

    for (final h in hsnItems) {
      hsnSheet.appendRow([
        h.hsn,
        h.description,
        h.uqc,
        h.totalQuantity,
        toRupees(h.totalValue),
        toRupees(h.taxableValue),
        toRupees(h.igst),
        toRupees(h.cgst),
        toRupees(h.sgst),
        0.0,
      ]);
    }

    // 6. Sheet: docs
    final docsSheet = excel['docs'];
    docsSheet.appendRow([
      'Nature of Document',
      'Sr. No. From',
      'Sr. No. To',
      'Total Number',
      'Cancelled',
    ]);
    final allInv = [...b2bSection.items, ...b2clSection.items, ...b2csSection.items];
    final cancCount = sections.firstWhere((s) => s.code == 'CANC', orElse: () => Gstr1Section(code: 'CANC', title: '', subtitle: '', count: 0, taxableAmount: 0, cgst: 0, sgst: 0, igst: 0, totalTax: 0, totalValue: 0, items: [])).count;
    if (allInv.isNotEmpty) {
      docsSheet.appendRow([
        'Invoices for outward supply',
        allInv.first['number'] ?? '1',
        allInv.last['number'] ?? '1',
        allInv.length,
        cancCount,
      ]);
    }

    final bytes = excel.encode();
    return Uint8List.fromList(bytes ?? []);
  }

  /// Generates Official Government Form GSTR-1 PDF.
  Future<Uint8List> generateGstr1Pdf({
    required Business business,
    DateTime? from,
    DateTime? to,
    String periodLabel = 'Current Period',
  }) async {
    final bizId = business.id!;
    final sections = await Repository.instance.getGstr1Data(bizId, from: from, to: to);
    final hsnItems = await Repository.instance.getHsnSummary(bizId, from: from, to: to);

    final doc = pw.Document();
    final mono = pw.Font.helvetica();
    final bold = pw.Font.helveticaBold();
    const navy = PdfColor.fromInt(0xFF1E3A8A);
    const slateDark = PdfColor.fromInt(0xFF0F172A);
    const slateLight = PdfColor.fromInt(0xFFF8FAFC);
    const borderSlate = PdfColor.fromInt(0xFFCBD5E1);

    doc.addPage(
      pw.MultiPage(
        pageTheme: const pw.PageTheme(
          pageFormat: PdfPageFormat.a4,
          margin: pw.EdgeInsets.all(24),
        ),
        header: (context) => pw.Container(
          padding: const pw.EdgeInsets.only(bottom: 8),
          decoration: const pw.BoxDecoration(
            border: pw.Border(bottom: pw.BorderSide(color: borderSlate, width: 0.8)),
          ),
          child: pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            children: [
              pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
                pw.Text('FORM GSTR-1', style: pw.TextStyle(font: bold, fontSize: 13, color: navy)),
                pw.Text('Statement of Outward Supplies of Goods or Services [See Rule 59(1)]', style: pw.TextStyle(font: mono, fontSize: 8, color: PdfColors.grey700)),
              ]),
              pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.end, children: [
                pw.Text('GSTIN: ${business.gstin ?? "Unregistered"}', style: pw.TextStyle(font: bold, fontSize: 9, color: slateDark)),
                pw.Text('Period: $periodLabel (${formatFp(from ?? to)})', style: pw.TextStyle(font: mono, fontSize: 8)),
              ]),
            ],
          ),
        ),
        footer: (context) => pw.Row(
          mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
          children: [
            pw.Text('Generated via Billket GST Center - Official Form GSTR-1', style: pw.TextStyle(font: mono, fontSize: 7, color: PdfColors.grey600)),
            pw.Text('Page ${context.pageNumber} of ${context.pagesCount}', style: pw.TextStyle(font: mono, fontSize: 7, color: PdfColors.grey600)),
          ],
        ),
        build: (context) => [
          pw.SizedBox(height: 10),
          // Taxpayer Card
          pw.Container(
            padding: const pw.EdgeInsets.all(10),
            decoration: pw.BoxDecoration(
              color: slateLight,
              border: pw.Border.all(color: borderSlate, width: 0.6),
              borderRadius: pw.BorderRadius.circular(4),
            ),
            child: pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              children: [
                pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
                  pw.Text('Legal Name: ${business.name}', style: pw.TextStyle(font: bold, fontSize: 9.5)),
                  if (business.address != null)
                    pw.Text('Principal Place: ${business.address}', style: pw.TextStyle(font: mono, fontSize: 8, color: PdfColors.grey700)),
                ]),
                pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.end, children: [
                  pw.Text('State: ${business.state ?? "India"}', style: pw.TextStyle(font: mono, fontSize: 8.5)),
                  pw.Text('Return Period: $periodLabel', style: pw.TextStyle(font: bold, fontSize: 8.5, color: navy)),
                ]),
              ],
            ),
          ),
          pw.SizedBox(height: 14),

          // Section 4: B2B Invoices Table
          pw.Text('Table 4: Taxable outward supplies made to registered persons (B2B)', style: pw.TextStyle(font: bold, fontSize: 9, color: navy)),
          pw.SizedBox(height: 4),
          _buildGstrTable(
            headers: ['GSTIN', 'Receiver Name', 'Inv No.', 'Date', 'Taxable Val', 'CGST', 'SGST', 'IGST', 'Total'],
            rows: sections
                .firstWhere((s) => s.code == 'B2B', orElse: () => Gstr1Section(code: 'B2B', title: '', subtitle: '', count: 0, taxableAmount: 0, cgst: 0, sgst: 0, igst: 0, totalTax: 0, totalValue: 0, items: []))
                .items
                .map<List<String>>((itm) => [
                      (itm['customer_gstin'] as String?) ?? '-',
                      itm['customer_name']?.toString() ?? '-',
                      itm['number']?.toString() ?? '-',
                      formatGstDate(itm['date']?.toString() ?? ''),
                      money((itm['taxable'] as num?)?.toInt() ?? 0),
                      money((itm['cgst'] as num?)?.toInt() ?? 0),
                      money((itm['sgst'] as num?)?.toInt() ?? 0),
                      money((itm['igst'] as num?)?.toInt() ?? 0),
                      money((itm['total'] as num?)?.toInt() ?? 0),
                    ])
                .toList(),
            bold: bold,
            mono: mono,
          ),

          pw.SizedBox(height: 14),
          // Section 7: B2CS Retail Supplies Table
          pw.Text('Table 7: Taxable supplies to unregistered persons (B2C Small)', style: pw.TextStyle(font: bold, fontSize: 9, color: navy)),
          pw.SizedBox(height: 4),
          _buildGstrTable(
            headers: ['Type', 'Place of Supply', 'Rate', 'Taxable Val', 'CGST', 'SGST', 'IGST', 'Total Value'],
            rows: sections
                .firstWhere((s) => s.code == 'B2CS', orElse: () => Gstr1Section(code: 'B2CS', title: '', subtitle: '', count: 0, taxableAmount: 0, cgst: 0, sgst: 0, igst: 0, totalTax: 0, totalValue: 0, items: []))
                .items
                .take(30)
                .map<List<String>>((itm) => [
                      'OE',
                      itm['customer_state']?.toString() ?? 'Local',
                      '18%',
                      money((itm['taxable'] as num?)?.toInt() ?? 0),
                      money((itm['cgst'] as num?)?.toInt() ?? 0),
                      money((itm['sgst'] as num?)?.toInt() ?? 0),
                      money((itm['igst'] as num?)?.toInt() ?? 0),
                      money((itm['total'] as num?)?.toInt() ?? 0),
                    ])
                .toList(),
            bold: bold,
            mono: mono,
          ),

          pw.SizedBox(height: 14),
          // Section 12: HSN Summary
          pw.Text('Table 12: HSN-wise summary of outward supplies', style: pw.TextStyle(font: bold, fontSize: 9, color: navy)),
          pw.SizedBox(height: 4),
          _buildGstrTable(
            headers: ['HSN/SAC', 'Description', 'UQC', 'Qty', 'Taxable Val', 'CGST', 'SGST', 'IGST', 'Total Val'],
            rows: hsnItems
                .map((h) => [
                      h.hsn,
                      h.description,
                      h.uqc,
                      h.totalQuantity.toString(),
                      money(h.taxableValue),
                      money(h.cgst),
                      money(h.sgst),
                      money(h.igst),
                      money(h.totalValue),
                    ])
                .toList(),
            bold: bold,
            mono: mono,
          ),

          pw.SizedBox(height: 20),
          // Verification
          pw.Align(
            alignment: pw.Alignment.centerRight,
            child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.end, children: [
              pw.Text('For ${business.name}', style: pw.TextStyle(font: bold, fontSize: 9)),
              pw.SizedBox(height: 28),
              pw.Text(business.signatureText.isNotEmpty ? business.signatureText : 'Authorised Signatory', style: pw.TextStyle(font: bold, fontSize: 8)),
            ]),
          ),
        ],
      ),
    );

    return doc.save();
  }

  // ==========================================================================
  // 2. GSTR-2 (INWARD SUPPLIES / PURCHASE REGISTER)
  // ==========================================================================

  /// Generates Government GST Portal Direct Upload JSON for GSTR-2.
  Future<String> generateGstr2Json({
    required Business business,
    DateTime? from,
    DateTime? to,
    bool ignoreIssues = false,
  }) async {
    final bizId = business.id!;
    final entries = await Repository.instance.getGstr2bData(bizId, from: from, to: to);
    final fp = formatFp(from ?? to ?? DateTime.now());
    final gstin = business.gstin?.trim().toUpperCase() ?? '';
    if (!ignoreIssues && !GstService.isValidGstinFormat(gstin)) {
      throw Exception('Add your business GSTIN (15 characters) in Business details before exporting.');
    }

    final b2bMap = <String, List<Gstr2bEntry>>{};
    final b2burList = <Map<String, dynamic>>[];

    for (final e in entries) {
      if (e.supplierGstin.trim().length >= 14) {
        b2bMap.putIfAbsent(e.supplierGstin.toUpperCase(), () => []).add(e);
      } else {
        b2burList.add({
          'inum': e.invoiceNumber,
          'idt': formatGstDate(e.invoiceDate),
          'val': toRupees(e.invoiceValue),
          'pos': resolveStateCode(gstin: gstin),
          'itms': [
            {
              'num': 1,
              'itm_det': {
                'rt': e.taxableValue > 0 ? snapGstRate((e.igst + e.cgst + e.sgst) * 100.0 / e.taxableValue) : 0.0,
                'txval': toRupees(e.taxableValue),
                'iamt': toRupees(e.igst),
                'camt': toRupees(e.cgst),
                'samt': toRupees(e.sgst),
                'csamt': 0.0,
              }
            }
          ]
        });
      }
    }

    final b2bList = <Map<String, dynamic>>[];
    for (final entry in b2bMap.entries) {
      final ctin = entry.key;
      final invoices = <Map<String, dynamic>>[];

      for (final e in entry.value) {
        invoices.add({
          'inum': e.invoiceNumber,
          'idt': formatGstDate(e.invoiceDate),
          'val': toRupees(e.invoiceValue),
          'pos': resolveStateCode(gstin: gstin),
          'rchrg': 'N',
          'inv_typ': 'R',
          'itms': [
            {
              'num': 1,
              'itm_det': {
                'rt': e.taxableValue > 0 ? snapGstRate((e.igst + e.cgst + e.sgst) * 100.0 / e.taxableValue) : 0.0,
                'txval': toRupees(e.taxableValue),
                'iamt': toRupees(e.igst),
                'camt': toRupees(e.cgst),
                'samt': toRupees(e.sgst),
                'csamt': 0.0,
              },
              'itc': {
                'elg': 'T',
                'tx_i': toRupees(e.igst),
                'tx_c': toRupees(e.cgst),
                'tx_s': toRupees(e.sgst),
                'tx_cs': 0.0,
              }
            }
          ]
        });
      }

      b2bList.add({
        'ctin': ctin,
        'cfs': 'Y',
        'inv': invoices,
      });
    }

    final payload = {
      'gstin': gstin,
      'fp': fp,
      'version': 'GSTR2_V1.1',
      'b2b': b2bList,
      'b2bur': b2burList,
      'cdnr': <dynamic>[],
      'hsnsum': {'data': <dynamic>[]},
    };

    return const JsonEncoder.withIndent('  ').convert(payload);
  }

  /// Generates Government GST Portal Inward Supplies / Purchase Register Excel Workbook (.xlsx) for GSTR-2.
  Future<Uint8List> generateGstr2Excel({
    required Business business,
    DateTime? from,
    DateTime? to,
  }) async {
    final bizId = business.id!;
    final entries = await Repository.instance.getGstr2bData(bizId, from: from, to: to);
    final myState = resolveStateCode(gstin: business.gstin);

    final excel = xl.Excel.createExcel();

    // Sheet: b2b
    final b2bSheet = excel['b2b'];
    b2bSheet.appendRow([
      'GSTIN of Supplier',
      'Supplier Name',
      'Invoice Number',
      'Invoice date',
      'Invoice Value',
      'Place Of Supply',
      'Reverse Charge',
      'Invoice Type',
      'Rate',
      'Taxable Value',
      'Integrated Tax Paid',
      'Central Tax Paid',
      'State/UT Tax Paid',
      'Cess Paid',
      'Eligibility For ITC',
      'Availed ITC Integrated Tax',
      'Availed ITC Central Tax',
      'Availed ITC State/UT Tax',
      'Availed ITC Cess',
    ]);

    // Sheet: b2bur
    final b2burSheet = excel['b2bur'];
    b2burSheet.appendRow([
      'Supplier Name',
      'Invoice Number',
      'Invoice date',
      'Invoice Value',
      'Place Of Supply',
      'Rate',
      'Taxable Value',
      'Integrated Tax Paid',
      'Central Tax Paid',
      'State/UT Tax Paid',
      'Cess Paid',
      'Eligibility For ITC',
      'Availed ITC',
    ]);

    for (final e in entries) {
      if (e.supplierGstin.trim().length >= 14) {
        b2bSheet.appendRow([
          e.supplierGstin,
          e.supplierName,
          e.invoiceNumber,
          formatGstDate(e.invoiceDate),
          toRupees(e.invoiceValue),
          '$myState-${GstService.stateCodes[myState] ?? "State"}',
          'N',
          'Regular',
          18.0,
          toRupees(e.taxableValue),
          toRupees(e.igst),
          toRupees(e.cgst),
          toRupees(e.sgst),
          0.0,
          'Inputs',
          toRupees(e.igst),
          toRupees(e.cgst),
          toRupees(e.sgst),
          0.0,
        ]);
      } else {
        b2burSheet.appendRow([
          e.supplierName,
          e.invoiceNumber,
          formatGstDate(e.invoiceDate),
          toRupees(e.invoiceValue),
          '$myState-${GstService.stateCodes[myState] ?? "State"}',
          18.0,
          toRupees(e.taxableValue),
          toRupees(e.igst),
          toRupees(e.cgst),
          toRupees(e.sgst),
          0.0,
          'Inputs',
          toRupees(e.cgst + e.sgst + e.igst),
        ]);
      }
    }

    try {
      if (excel.sheets.containsKey('Sheet1')) {
        excel.delete('Sheet1');
      }
    } catch (e) { ErrorReporter.note(e, where: 'Excel sheet'); }

    final bytes = excel.encode();
    return Uint8List.fromList(bytes ?? []);
  }

  /// Generates Official Government Form GSTR-2 PDF.
  Future<Uint8List> generateGstr2Pdf({
    required Business business,
    DateTime? from,
    DateTime? to,
    String periodLabel = 'Current Period',
  }) async {
    final bizId = business.id!;
    final entries = await Repository.instance.getGstr2bData(bizId, from: from, to: to);

    final doc = pw.Document();
    final mono = pw.Font.helvetica();
    final bold = pw.Font.helveticaBold();
    const navy = PdfColor.fromInt(0xFF1E3A8A);
    const slateDark = PdfColor.fromInt(0xFF0F172A);
    const slateLight = PdfColor.fromInt(0xFFF8FAFC);
    const borderSlate = PdfColor.fromInt(0xFFCBD5E1);

    int totalTaxable = 0;
    int totalTax = 0;
    int totalVal = 0;
    for (final e in entries) {
      totalTaxable += e.taxableValue;
      totalTax += e.cgst + e.sgst + e.igst;
      totalVal += e.invoiceValue;
    }

    doc.addPage(
      pw.MultiPage(
        pageTheme: const pw.PageTheme(
          pageFormat: PdfPageFormat.a4,
          margin: pw.EdgeInsets.all(24),
        ),
        header: (context) => pw.Container(
          padding: const pw.EdgeInsets.only(bottom: 8),
          decoration: const pw.BoxDecoration(
            border: pw.Border(bottom: pw.BorderSide(color: borderSlate, width: 0.8)),
          ),
          child: pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            children: [
              pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
                pw.Text('FORM GSTR-2', style: pw.TextStyle(font: bold, fontSize: 13, color: navy)),
                pw.Text('Details of Inward Supplies of Goods or Services [See Rule 60(1)]', style: pw.TextStyle(font: mono, fontSize: 8, color: PdfColors.grey700)),
              ]),
              pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.end, children: [
                pw.Text('GSTIN: ${business.gstin ?? "Unregistered"}', style: pw.TextStyle(font: bold, fontSize: 9, color: slateDark)),
                pw.Text('Period: $periodLabel (${formatFp(from ?? to)})', style: pw.TextStyle(font: mono, fontSize: 8)),
              ]),
            ],
          ),
        ),
        footer: (context) => pw.Row(
          mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
          children: [
            pw.Text('Generated via Billket GST Center - Official Form GSTR-2', style: pw.TextStyle(font: mono, fontSize: 7, color: PdfColors.grey600)),
            pw.Text('Page ${context.pageNumber} of ${context.pagesCount}', style: pw.TextStyle(font: mono, fontSize: 7, color: PdfColors.grey600)),
          ],
        ),
        build: (context) => [
          pw.SizedBox(height: 10),
          pw.Container(
            padding: const pw.EdgeInsets.all(10),
            decoration: pw.BoxDecoration(
              color: slateLight,
              border: pw.Border.all(color: borderSlate, width: 0.6),
              borderRadius: pw.BorderRadius.circular(4),
            ),
            child: pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              children: [
                pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
                  pw.Text('Taxpayer Name: ${business.name}', style: pw.TextStyle(font: bold, fontSize: 9.5)),
                  pw.Text('Total Inward Supplies: ${entries.length} bills', style: pw.TextStyle(font: mono, fontSize: 8.5)),
                ]),
                pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.end, children: [
                  pw.Text('Total Inward: ${money(totalVal)} (Taxable: ${money(totalTaxable)})', style: pw.TextStyle(font: bold, fontSize: 8.5)),
                  pw.Text('Eligible ITC: ${money(totalTax)}', style: pw.TextStyle(font: bold, fontSize: 8.5, color: const PdfColor.fromInt(0xFF059669))),
                ]),
              ],
            ),
          ),
          pw.SizedBox(height: 14),

          // Inward supplies table
          pw.Text('Table 3: Inward supplies received from registered persons', style: pw.TextStyle(font: bold, fontSize: 9, color: navy)),
          pw.SizedBox(height: 4),
          _buildGstrTable(
            headers: ['Supplier GSTIN', 'Supplier Name', 'Invoice No', 'Date', 'Taxable Val', 'CGST', 'SGST', 'IGST', 'ITC Status'],
            rows: entries
                .map((e) => [
                      e.supplierGstin,
                      e.supplierName,
                      e.invoiceNumber,
                      formatGstDate(e.invoiceDate),
                      money(e.taxableValue),
                      money(e.cgst),
                      money(e.sgst),
                      money(e.igst),
                      e.matchStatus,
                    ])
                .toList(),
            bold: bold,
            mono: mono,
          ),

          pw.SizedBox(height: 20),
          pw.Align(
            alignment: pw.Alignment.centerRight,
            child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.end, children: [
              pw.Text('For ${business.name}', style: pw.TextStyle(font: bold, fontSize: 9)),
              pw.SizedBox(height: 28),
              pw.Text(business.signatureText.isNotEmpty ? business.signatureText : 'Authorised Signatory', style: pw.TextStyle(font: bold, fontSize: 8)),
            ]),
          ),
        ],
      ),
    );

    return doc.save();
  }

  // ==========================================================================
  // 3. GSTR-3B (MONTHLY SUMMARY RETURN & TAX PAYMENT)
  // ==========================================================================

  /// Generates Government GST Portal Direct Upload JSON for GSTR-3B.
  /// Compliant with GST Portal GSTR3B schema.
  Future<String> generateGstr3bJson({
    required Business business,
    String period = 'Current Month',
    DateTime? from,
    DateTime? to,
    bool ignoreIssues = false,
  }) async {
    final gstin = business.gstin?.trim().toUpperCase() ?? '';
    if (!ignoreIssues && !GstService.isValidGstinFormat(gstin)) {
      throw Exception('Add your business GSTIN (15 characters) in Business details before exporting GSTR-3B.');
    }
    final bizId = business.id!;
    final summary = await Repository.instance.getGstr3bData(bizId, period: period, from: from, to: to);
    final fp = formatFp(from ?? to ?? DateTime.now());
    final homeState = resolveStateCode(gstin: gstin);

    // 3.2 - inter-state supplies to unregistered buyers, per place of supply.
    final sections = await Repository.instance.getGstr1Data(bizId, from: from, to: to);
    final unreg = <String, List<int>>{};
    for (final s in sections.where((s) => s.code == 'B2CL' || s.code == 'B2CS')) {
      for (final doc in s.items) {
        final igst = (doc['igst'] as num?)?.toInt() ?? 0;
        if (igst <= 0) continue;
        final pos = resolveStateCode(
            stateName: (doc['place_of_supply'] as String?) ?? (doc['customer_state'] as String?),
            defaultCode: homeState);
        if (pos == homeState) continue;
        final t = unreg.putIfAbsent(pos, () => [0, 0]);
        t[0] += (doc['taxable'] as num?)?.toInt() ?? 0;
        t[1] += igst;
      }
    }

    Map<String, dynamic> tax(int i, int c, int s, int cs) =>
        {'iamt': toRupees(i), 'camt': toRupees(c), 'samt': toRupees(s), 'csamt': toRupees(cs)};
    const zero = {'iamt': 0.0, 'camt': 0.0, 'samt': 0.0, 'csamt': 0.0};

    // Official GSTR-3B JSON layout (as used by GSTN APIs / GST software).
    final payload = {
      'gstin': gstin,
      'ret_period': fp,
      'sup_details': {
        'osup_det': {
          'txval': toRupees(summary.outwardTaxableSupplies),
          ...tax(summary.outwardIgst, summary.outwardCgst, summary.outwardSgst, summary.outwardCess),
        },
        'osup_zero': {'txval': 0.0, 'iamt': 0.0, 'csamt': 0.0},
        'osup_nil_exmp': {'txval': toRupees(summary.exemptSupplies)},
        'isup_rev': {'txval': 0.0, ...zero},
        'osup_nongst': {'txval': 0.0},
      },
      'inter_sup': {
        'unreg_details': [
          for (final e in unreg.entries) {'pos': e.key, 'txval': toRupees(e.value[0]), 'iamt': toRupees(e.value[1])},
        ],
        'comp_details': <dynamic>[],
        'uin_details': <dynamic>[],
      },
      'itc_elg': {
        'itc_avl': [
          {'ty': 'IMPG', ...zero},
          {'ty': 'IMPS', ...zero},
          {'ty': 'ISRC', ...zero},
          {'ty': 'ISD', ...zero},
          {
            'ty': 'OTH',
            ...tax(summary.itcAvailableIgst, summary.itcAvailableCgst, summary.itcAvailableSgst, summary.itcAvailableCess),
          },
        ],
        'itc_rev': [
          {'ty': 'RUL', ...zero},
          {'ty': 'OTH', ...zero},
        ],
        'itc_net': tax(summary.itcAvailableIgst, summary.itcAvailableCgst, summary.itcAvailableSgst, summary.itcAvailableCess),
        'itc_inel': [
          {'ty': 'RUL', ...zero},
          {'ty': 'OTH', ...zero},
        ],
      },
      'inward_sup': {
        'isup_details': [
          {'ty': 'GST', 'inter': 0.0, 'intra': 0.0},
          {'ty': 'NONGST', 'inter': 0.0, 'intra': 0.0},
        ],
      },
      'intr_ltfee': {
        'intr_details': zero,
        'ltfee_details': {'camt': 0.0, 'samt': 0.0},
      },
    };

    return const JsonEncoder.withIndent('  ').convert(payload);
  }

  /// Generates Government GST Portal GSTR-3B Computation Excel Workbook (.xlsx).
  Future<Uint8List> generateGstr3bExcel({
    required Business business,
    String period = 'Current Month',
    DateTime? from,
    DateTime? to,
  }) async {
    final bizId = business.id!;
    final summary = await Repository.instance.getGstr3bData(bizId, period: period, from: from, to: to);

    final excel = xl.Excel.createExcel();

    // Sheet 1: 3.1 Outward Supplies
    final s31 = excel['3.1 Outward Supplies'];
    s31.appendRow([
      'Nature of Supplies',
      'Total Taxable Value',
      'Integrated Tax',
      'Central Tax',
      'State/UT Tax',
      'Cess',
    ]);
    s31.appendRow([
      '(a) Outward taxable supplies (other than zero rated, nil and exempted)',
      toRupees(summary.outwardTaxableSupplies),
      toRupees(summary.outwardIgst),
      toRupees(summary.outwardCgst),
      toRupees(summary.outwardSgst),
      toRupees(summary.outwardCess),
    ]);
    s31.appendRow([
      '(b) Outward taxable supplies (zero rated)',
      0.0,
      0.0,
      0.0,
      0.0,
      0.0,
    ]);
    s31.appendRow([
      '(c) Other outward supplies (Nil rated, exempted)',
      toRupees(summary.exemptSupplies),
      0.0,
      0.0,
      0.0,
      0.0,
    ]);

    // Sheet 2: 4 Eligible ITC
    final s4 = excel['4 Eligible ITC'];
    s4.appendRow([
      'Details',
      'Integrated Tax',
      'Central Tax',
      'State/UT Tax',
      'Cess',
    ]);
    s4.appendRow([
      '(A) Input Tax Credit Available (whether in full or part)',
      toRupees(summary.itcAvailableIgst),
      toRupees(summary.itcAvailableCgst),
      toRupees(summary.itcAvailableSgst),
      toRupees(summary.itcAvailableCess),
    ]);
    s4.appendRow([
      '(C) Net ITC Available (A) - (B)',
      toRupees(summary.itcAvailableIgst),
      toRupees(summary.itcAvailableCgst),
      toRupees(summary.itcAvailableSgst),
      toRupees(summary.itcAvailableCess),
    ]);

    // Sheet 3: 6.1 Payment of Tax
    final s61 = excel['6.1 Payment of Tax'];
    s61.appendRow([
      'Description',
      'Tax Payable',
      'Paid Through ITC',
      'Tax Paid in Cash',
      'Interest Paid',
      'Late Fee Paid',
    ]);
    s61.appendRow([
      'Integrated Tax',
      toRupees(summary.outwardIgst),
      toRupees(summary.itcAvailableIgst),
      toRupees(summary.netTaxPayableIgst),
      0.0,
      0.0,
    ]);
    s61.appendRow([
      'Central Tax',
      toRupees(summary.outwardCgst),
      toRupees(summary.itcAvailableCgst),
      toRupees(summary.netTaxPayableCgst),
      0.0,
      0.0,
    ]);
    s61.appendRow([
      'State/UT Tax',
      toRupees(summary.outwardSgst),
      toRupees(summary.itcAvailableSgst),
      toRupees(summary.netTaxPayableSgst),
      0.0,
      0.0,
    ]);
    s61.appendRow([
      'Total Cash Payable',
      toRupees(summary.outwardIgst + summary.outwardCgst + summary.outwardSgst),
      toRupees(summary.itcAvailableIgst + summary.itcAvailableCgst + summary.itcAvailableSgst),
      toRupees(summary.totalTaxPayableCash),
      0.0,
      0.0,
    ]);

    try {
      if (excel.sheets.containsKey('Sheet1')) {
        excel.delete('Sheet1');
      }
    } catch (e) { ErrorReporter.note(e, where: 'Excel sheet'); }

    final bytes = excel.encode();
    return Uint8List.fromList(bytes ?? []);
  }

  /// Generates Official Government Form GSTR-3B PDF.
  Future<Uint8List> generateGstr3bPdf({
    required Business business,
    String period = 'Current Month',
    DateTime? from,
    DateTime? to,
  }) async {
    final bizId = business.id!;
    final summary = await Repository.instance.getGstr3bData(bizId, period: period, from: from, to: to);

    final doc = pw.Document();
    final mono = pw.Font.helvetica();
    final bold = pw.Font.helveticaBold();
    const navy = PdfColor.fromInt(0xFF1E3A8A);
    const slateDark = PdfColor.fromInt(0xFF0F172A);
    const slateLight = PdfColor.fromInt(0xFFF8FAFC);
    const borderSlate = PdfColor.fromInt(0xFFCBD5E1);

    doc.addPage(
      pw.MultiPage(
        pageTheme: const pw.PageTheme(
          pageFormat: PdfPageFormat.a4,
          margin: pw.EdgeInsets.all(24),
        ),
        header: (context) => pw.Container(
          padding: const pw.EdgeInsets.only(bottom: 8),
          decoration: const pw.BoxDecoration(
            border: pw.Border(bottom: pw.BorderSide(color: borderSlate, width: 0.8)),
          ),
          child: pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            children: [
              pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
                pw.Text('FORM GSTR-3B', style: pw.TextStyle(font: bold, fontSize: 13, color: navy)),
                pw.Text('Monthly Return under Central Goods and Services Tax Rules, 2017 [See Rule 61(5)]', style: pw.TextStyle(font: mono, fontSize: 8, color: PdfColors.grey700)),
              ]),
              pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.end, children: [
                pw.Text('GSTIN: ${business.gstin ?? "Unregistered"}', style: pw.TextStyle(font: bold, fontSize: 9, color: slateDark)),
                pw.Text('Period: ${summary.period}', style: pw.TextStyle(font: mono, fontSize: 8)),
              ]),
            ],
          ),
        ),
        footer: (context) => pw.Row(
          mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
          children: [
            pw.Text('Generated via Billket GST Center - Official Form GSTR-3B', style: pw.TextStyle(font: mono, fontSize: 7, color: PdfColors.grey600)),
            pw.Text('Page ${context.pageNumber} of ${context.pagesCount}', style: pw.TextStyle(font: mono, fontSize: 7, color: PdfColors.grey600)),
          ],
        ),
        build: (context) => [
          pw.SizedBox(height: 10),
          pw.Container(
            padding: const pw.EdgeInsets.all(10),
            decoration: pw.BoxDecoration(
              color: slateLight,
              border: pw.Border.all(color: borderSlate, width: 0.6),
              borderRadius: pw.BorderRadius.circular(4),
            ),
            child: pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              children: [
                pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
                  pw.Text('Legal Name: ${business.name}', style: pw.TextStyle(font: bold, fontSize: 9.5)),
                  pw.Text('State: ${business.state ?? "India"}', style: pw.TextStyle(font: mono, fontSize: 8.5)),
                ]),
                pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.end, children: [
                  pw.Text('Filing Period: ${summary.period}', style: pw.TextStyle(font: bold, fontSize: 8.5, color: navy)),
                  pw.Text('Net Tax in Cash: ${money(summary.totalTaxPayableCash)}', style: pw.TextStyle(font: bold, fontSize: 9, color: const PdfColor.fromInt(0xFFDC2626))),
                ]),
              ],
            ),
          ),
          pw.SizedBox(height: 14),

          // 3.1 Outward supplies
          pw.Text('3.1 Details of Outward Supplies and inward supplies liable to reverse charge', style: pw.TextStyle(font: bold, fontSize: 8.5, color: navy)),
          pw.SizedBox(height: 4),
          _buildGstrTable(
            headers: ['Nature of Supplies', 'Total Taxable Val', 'Integrated Tax', 'Central Tax', 'State/UT Tax', 'Cess'],
            rows: [
              [
                '(a) Outward taxable supplies (other than zero rated, nil and exempted)',
                money(summary.outwardTaxableSupplies),
                money(summary.outwardIgst),
                money(summary.outwardCgst),
                money(summary.outwardSgst),
                money(summary.outwardCess),
              ],
              ['(b) Outward taxable supplies (zero rated)', 'Rs. 0.00', 'Rs. 0.00', 'Rs. 0.00', 'Rs. 0.00', 'Rs. 0.00'],
              ['(c) Other outward supplies (Nil rated, exempted)', money(summary.exemptSupplies), '-', '-', '-', '-'],
              ['(d) Inward supplies (liable to reverse charge)', 'Rs. 0.00', 'Rs. 0.00', 'Rs. 0.00', 'Rs. 0.00', 'Rs. 0.00'],
            ],
            bold: bold,
            mono: mono,
          ),

          pw.SizedBox(height: 14),
          // 4. Eligible ITC
          pw.Text('4. Eligible Input Tax Credit (ITC)', style: pw.TextStyle(font: bold, fontSize: 8.5, color: navy)),
          pw.SizedBox(height: 4),
          _buildGstrTable(
            headers: ['Details', 'Integrated Tax', 'Central Tax', 'State/UT Tax', 'Cess'],
            rows: [
              [
                '(A) ITC Available (whether in full or part)\n(5) All other ITC (Purchases from registered vendors)',
                money(summary.itcAvailableIgst),
                money(summary.itcAvailableCgst),
                money(summary.itcAvailableSgst),
                money(summary.itcAvailableCess),
              ],
              [
                '(C) Net ITC Available (A) - (B)',
                money(summary.itcAvailableIgst),
                money(summary.itcAvailableCgst),
                money(summary.itcAvailableSgst),
                money(summary.itcAvailableCess),
              ],
            ],
            bold: bold,
            mono: mono,
          ),

          pw.SizedBox(height: 14),
          // 6.1 Payment of Tax
          pw.Text('6.1 Payment of Tax (Liability vs Input Credit Setoff)', style: pw.TextStyle(font: bold, fontSize: 8.5, color: navy)),
          pw.SizedBox(height: 4),
          _buildGstrTable(
            headers: ['Description', 'Tax Payable', 'Paid via ITC', 'Tax Paid in Cash', 'Interest', 'Late Fee'],
            rows: [
              ['Integrated Tax', money(summary.outwardIgst), money(summary.itcAvailableIgst), money(summary.netTaxPayableIgst), 'Rs. 0.00', 'Rs. 0.00'],
              ['Central Tax', money(summary.outwardCgst), money(summary.itcAvailableCgst), money(summary.netTaxPayableCgst), 'Rs. 0.00', 'Rs. 0.00'],
              ['State/UT Tax', money(summary.outwardSgst), money(summary.itcAvailableSgst), money(summary.netTaxPayableSgst), 'Rs. 0.00', 'Rs. 0.00'],
              ['TOTAL CASH LIABILITY', '-', '-', money(summary.totalTaxPayableCash), 'Rs. 0.00', 'Rs. 0.00'],
            ],
            bold: bold,
            mono: mono,
          ),

          pw.SizedBox(height: 16),
          pw.Container(
            padding: const pw.EdgeInsets.all(8),
            decoration: pw.BoxDecoration(
              border: pw.Border.all(color: borderSlate, width: 0.5),
              borderRadius: pw.BorderRadius.circular(4),
              color: slateLight,
            ),
            child: pw.Text(
              'Verification: I hereby solemnly affirm and declare that the information given herein above is true and correct to the best of my knowledge and belief and nothing has been concealed there from.',
              style: pw.TextStyle(font: mono, fontSize: 7, color: PdfColors.grey700),
            ),
          ),
          pw.SizedBox(height: 16),
          pw.Align(
            alignment: pw.Alignment.centerRight,
            child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.end, children: [
              pw.Text('For ${business.name}', style: pw.TextStyle(font: bold, fontSize: 9)),
              pw.SizedBox(height: 28),
              pw.Text(business.signatureText.isNotEmpty ? business.signatureText : 'Authorised Signatory', style: pw.TextStyle(font: bold, fontSize: 8)),
            ]),
          ),
        ],
      ),
    );

    return doc.save();
  }

  // ==========================================================================
  // Export & Share Handlers
  // ==========================================================================

  /// Saves bytes/content to disk and shares via system sheet (WhatsApp, Email, Drive).
  static Future<void> shareExportedFile({
    required Uint8List bytes,
    required String filename,
    required String mimeType,
    required String subject,
  }) async {
    final tempDir = await getTemporaryDirectory();
    final file = File('${tempDir.path}/$filename');
    await file.writeAsBytes(bytes);
    await Share.shareXFiles(
      [XFile(file.path, mimeType: mimeType)],
      subject: subject,
    );
  }

  /// Shares a CSV as a real .csv file (opens in Excel / Google Sheets),
  /// never as pasted text.
  static Future<void> shareCsvFile(String csv, {required String filename, required String subject}) async {
    try {
      await shareExportedFile(
        // BOM so Excel reads ₹ and Hindi names correctly.
        bytes: Uint8List.fromList([0xEF, 0xBB, 0xBF, ...utf8.encode(csv)]),
        filename: filename.endsWith('.csv') ? filename : '$filename.csv',
        mimeType: 'text/csv',
        subject: subject,
      );
    } catch (e, st) {
      ErrorReporter.report(e, stack: st, where: 'Export file', message: 'Could not create the file: $e', show: true);
    }
  }

  /// Saves bytes/content to device Downloads / Documents directory and returns the saved file path.
  /// Saves an exported report where the user can find it.
  ///
  /// On Android and iOS this opens the phone's own "Save to…" screen (opens
  /// in Downloads): it works on every Android version without storage
  /// permission. Writing straight into /storage/emulated/0/Download is refused
  /// on Android 10+, which used to drop the file into the app's private folder
  /// where nobody could find it. Returns where it was saved, or null when the
  /// user closes the Save screen.
  static Future<String?> saveExportedFile({
    required Uint8List bytes,
    required String filename,
  }) async {
    if (Platform.isAndroid || Platform.isIOS) {
      try {
        final dot = filename.lastIndexOf('.');
        final ext = dot > 0 ? filename.substring(dot + 1).toLowerCase() : null;
        final saved = await FilePicker.platform.saveFile(
          dialogTitle: 'Save $filename',
          fileName: filename,
          type: ext == null ? FileType.any : FileType.custom,
          allowedExtensions: ext == null ? null : [ext],
          bytes: bytes,
        );
        if (saved == null) return null; // closed without saving
        return saved.startsWith('/') ? saved : 'Downloads / $filename';
      } catch (e, st) {
        ErrorReporter.report(e, stack: st, where: 'GST report: save file');
        // Fall through: keep the file in the app's folder and let the caller share it.
      }
    }

    try {
      final appDir = await getApplicationDocumentsDirectory();
      final file = File('${appDir.path}/$filename');
      await file.writeAsBytes(bytes, flush: true);
      return file.path;
    } catch (_) {
      final tempDir = await getTemporaryDirectory();
      final file = File('${tempDir.path}/$filename');
      await file.writeAsBytes(bytes, flush: true);
      return file.path;
    }
  }

  /// Opens layout print dialog for a generated PDF.
  static Future<void> printPdf(Uint8List bytes, String filename) async {
    await Printing.layoutPdf(
      onLayout: (_) async => bytes,
      name: filename,
    );
  }

  // ==========================================================================
  // Helper Table Builder for PDF
  // ==========================================================================
  static pw.Widget _buildGstrTable({
    required List<String> headers,
    required List<List<String>> rows,
    required pw.Font bold,
    required pw.Font mono,
  }) {
    const navy = PdfColor.fromInt(0xFF1E3A8A);
    const borderSlate = PdfColor.fromInt(0xFFCBD5E1);

    if (rows.isEmpty) {
      rows = [
        List.filled(headers.length, 'Nil / No Transactions Recorded'),
      ];
    }

    return pw.TableHelper.fromTextArray(
      headers: headers,
      data: rows,
      headerStyle: pw.TextStyle(font: bold, fontSize: 7.5, color: PdfColors.white),
      headerDecoration: const pw.BoxDecoration(color: navy),
      cellStyle: pw.TextStyle(font: mono, fontSize: 7),
      cellPadding: const pw.EdgeInsets.symmetric(horizontal: 4, vertical: 3.5),
      headerPadding: const pw.EdgeInsets.symmetric(horizontal: 4, vertical: 4),
      border: pw.TableBorder.all(color: borderSlate, width: 0.5),
      rowDecoration: const pw.BoxDecoration(color: PdfColors.white),
      oddRowDecoration: const pw.BoxDecoration(color: PdfColor.fromInt(0xFFF9FAFB)),
    );
  }
}

/// Opens the unified, comprehensive GST export bottom sheet for PDF, Excel, and JSON.
Future<void> showGstExportModal({
  required BuildContext context,
  required GstReturnType returnType,
  required Business business,
  DateTime? fromDate,
  DateTime? toDate,
  String periodLabel = 'This Month',
}) {
  return showModalBottomSheet(
    showDragHandle: false,
    useSafeArea: true,
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (modalCtx) => _GstExportBottomSheet(
      returnType: returnType,
      business: business,
      fromDate: fromDate,
      toDate: toDate,
      periodLabel: periodLabel,
    ),
  );
}

class _GstExportBottomSheet extends StatefulWidget {
  const _GstExportBottomSheet({
    required this.returnType,
    required this.business,
    this.fromDate,
    this.toDate,
    this.periodLabel = 'This Month',
  });

  final GstReturnType returnType;
  final Business business;
  final DateTime? fromDate;
  final DateTime? toDate;
  final String periodLabel;

  @override
  State<_GstExportBottomSheet> createState() => _GstExportBottomSheetState();
}

class _GstExportBottomSheetState extends State<_GstExportBottomSheet> {
  String? activeExportingFormat;
  String? _lastExportedFilename;
  String? _lastExportedPath;

  String get _fp => GstReportsService.formatFp(widget.fromDate ?? widget.toDate ?? DateTime.now());
  String get _cleanGstin => widget.business.gstin?.trim().toUpperCase() ?? 'UNREGISTERED';

  String _formatDisplayName(String format) {
    switch (format) {
      case 'excel':
        return 'GST Portal Excel (.xlsx)';
      case 'json':
        return 'GST Portal JSON (.json)';
      case 'csv':
        return 'GST Portal CSV (.csv)';
      case 'pdf':
        return 'Official Form PDF';
      default:
        return 'Report';
    }
  }

  void _showExportError(String message) {
    if (!mounted) return;
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Row(
          children: [
            Icon(Icons.error_outline_rounded, color: StitchColors.error, size: 22),
            SizedBox(width: 8),
            Text('Export Failed', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
          ],
        ),
        content: Text(
          message,
          style: const TextStyle(fontSize: 13, color: StitchColors.textSecondary, height: 1.4),
        ),
        actions: [
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: StitchColors.primary,
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
            ),
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('OK'),
          ),
        ],
      ),
    );
  }

  Future<void> _showDownloadSuccessDialog({
    required String formatName,
    required String filename,
    required String savedPath,
    required Uint8List bytes,
    required String mimeType,
    required Color themeColor,
  }) async {
    if (!mounted) return;
    setState(() {
      _lastExportedFilename = filename;
      _lastExportedPath = savedPath;
    });

    await showDialog<void>(
      context: context,
      barrierDismissible: true,
      builder: (dialogCtx) => _GstDownloadSuccessDialog(
        formatName: formatName,
        filename: filename,
        savedPath: savedPath,
        themeColor: themeColor,
        onShare: () async {
          Navigator.of(dialogCtx).pop();
          await GstReportsService.shareExportedFile(
            bytes: bytes,
            filename: filename,
            mimeType: mimeType,
            subject: '${widget.returnType.title} - ${widget.business.name} ($_fp)',
          );
        },
      ),
    );
  }

  Future<void> _handlePdfExport({required bool printDirectly}) async {
    final canProceed = await GstReportsService.instance.runPreExportAuditGuard(
      context,
      business: widget.business,
      from: widget.fromDate,
      to: widget.toDate,
      returnType: widget.returnType,
    );
    if (!canProceed) return;

    setState(() => activeExportingFormat = 'pdf');
    try {
      final filename = '${widget.returnType.filePrefix}_${_cleanGstin}_$_fp.pdf';
      Uint8List bytes;

      switch (widget.returnType) {
        case GstReturnType.gstr1:
          bytes = await GstReportsService.instance.generateGstr1Pdf(
            business: widget.business,
            from: widget.fromDate,
            to: widget.toDate,
            periodLabel: widget.periodLabel,
          );
          break;
        case GstReturnType.gstr2:
          bytes = await GstReportsService.instance.generateGstr2Pdf(
            business: widget.business,
            from: widget.fromDate,
            to: widget.toDate,
            periodLabel: widget.periodLabel,
          );
          break;
        case GstReturnType.gstr3b:
          bytes = await GstReportsService.instance.generateGstr3bPdf(
            business: widget.business,
            period: widget.periodLabel,
            from: widget.fromDate,
            to: widget.toDate,
          );
          break;
      }

      if (!mounted) return;

      if (printDirectly) {
        await GstReportsService.printPdf(bytes, filename);
      } else {
        await GstReportsService.shareExportedFile(
          bytes: bytes,
          filename: filename,
          mimeType: 'application/pdf',
          subject: '${widget.returnType.title} - ${widget.business.name} ($_fp)',
        );
      }
    } catch (e) {
      if (mounted) {
        _showExportError('Failed to generate PDF: $e');
      }
    } finally {
      if (mounted) setState(() => activeExportingFormat = null);
    }
  }

  Future<void> _handleExcelAction({required bool isShare}) async {
    if (!SubscriptionService.instance.canExportExcel) {
      UpgradePaywallSheet.show(
        context,
        featureName: 'GST Offline Tool Excel Export',
        description: 'Export Government GST Portal offline tool Excel (.xlsx) workbooks for GSTR-1, GSTR-2, and GSTR-3B.',
        requiredTier: SubscriptionTier.starter,
        bulletPoints: const [
          'Pre-validated government GST offline tool templates',
          'Formatted B2B, B2CL, B2CS, and HSN summary sheets',
          'Available on Starter, Silver, Gold, and Business Pro plans',
        ],
      );
      return;
    }

    final canProceed = await GstReportsService.instance.runPreExportAuditGuard(
      context,
      business: widget.business,
      from: widget.fromDate,
      to: widget.toDate,
      returnType: widget.returnType,
    );
    if (!canProceed) return;

    setState(() => activeExportingFormat = 'excel');
    try {
      final filename = '${widget.returnType.filePrefix}_${_cleanGstin}_$_fp.xlsx';
      Uint8List bytes;

      switch (widget.returnType) {
        case GstReturnType.gstr1:
          bytes = await GstReportsService.instance.generateGstr1Excel(
            business: widget.business,
            from: widget.fromDate,
            to: widget.toDate,
          );
          break;
        case GstReturnType.gstr2:
          bytes = await GstReportsService.instance.generateGstr2Excel(
            business: widget.business,
            from: widget.fromDate,
            to: widget.toDate,
          );
          break;
        case GstReturnType.gstr3b:
          bytes = await GstReportsService.instance.generateGstr3bExcel(
            business: widget.business,
            period: widget.periodLabel,
            from: widget.fromDate,
            to: widget.toDate,
          );
          break;
      }

      if (!mounted) return;
      if (isShare) {
        await GstReportsService.shareExportedFile(
          bytes: bytes,
          filename: filename,
          mimeType: 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
          subject: '${widget.returnType.title} - ${widget.business.name} ($_fp)',
        );
      } else {
        final savedPath = await GstReportsService.saveExportedFile(
          bytes: bytes,
          filename: filename,
        );
        if (savedPath == null) return; // closed the Save screen
        if (mounted) {
          await _showDownloadSuccessDialog(
            formatName: 'GST Portal Excel (.xlsx)',
            filename: filename,
            savedPath: savedPath,
            bytes: bytes,
            mimeType: 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
            themeColor: const Color(0xFF059669),
          );
        }
      }
    } catch (e) {
      if (mounted) {
        _showExportError('Failed to export Excel: $e');
      }
    } finally {
      if (mounted) setState(() => activeExportingFormat = null);
    }
  }

  Future<void> _handleJsonAction({required bool isShare}) async {
    final canProceed = await GstReportsService.instance.runPreExportAuditGuard(
      context,
      business: widget.business,
      from: widget.fromDate,
      to: widget.toDate,
      returnType: widget.returnType,
    );
    if (!canProceed) return;

    setState(() => activeExportingFormat = 'json');
    try {
      final filename = '${widget.returnType.filePrefix}_${_cleanGstin}_$_fp.json';
      String jsonStr;

      switch (widget.returnType) {
        case GstReturnType.gstr1:
          jsonStr = await GstReportsService.instance.generateGstr1Json(
            business: widget.business,
            from: widget.fromDate,
            to: widget.toDate,
            ignoreIssues: true,
          );
          break;
        case GstReturnType.gstr2:
          jsonStr = await GstReportsService.instance.generateGstr2Json(
            business: widget.business,
            from: widget.fromDate,
            to: widget.toDate,
            ignoreIssues: true,
          );
          break;
        case GstReturnType.gstr3b:
          jsonStr = await GstReportsService.instance.generateGstr3bJson(
            business: widget.business,
            period: widget.periodLabel,
            from: widget.fromDate,
            to: widget.toDate,
            ignoreIssues: true,
          );
          break;
      }

      final bytes = Uint8List.fromList(utf8.encode(jsonStr));
      if (!mounted) return;
      if (isShare) {
        await GstReportsService.shareExportedFile(
          bytes: bytes,
          filename: filename,
          mimeType: 'application/json',
          subject: '${widget.returnType.title} - ${widget.business.name} ($_fp)',
        );
      } else {
        final savedPath = await GstReportsService.saveExportedFile(
          bytes: bytes,
          filename: filename,
        );
        if (savedPath == null) return; // closed the Save screen
        if (mounted) {
          await _showDownloadSuccessDialog(
            formatName: 'GST Portal JSON (.json)',
            filename: filename,
            savedPath: savedPath,
            bytes: bytes,
            mimeType: 'application/json',
            themeColor: const Color(0xFF4338CA),
          );
        }
      }
    } catch (e) {
      if (mounted) {
        _showExportError('Failed to export JSON: $e');
      }
    } finally {
      if (mounted) setState(() => activeExportingFormat = null);
    }
  }

  Future<void> _handleCsvAction({required bool isShare}) async {
    final canProceed = await GstReportsService.instance.runPreExportAuditGuard(
      context,
      business: widget.business,
      from: widget.fromDate,
      to: widget.toDate,
      returnType: widget.returnType,
    );
    if (!canProceed) return;

    setState(() => activeExportingFormat = 'csv');
    try {
      final filename = '${widget.returnType.filePrefix}_${_cleanGstin}_$_fp.csv';
      String csvStr;

      switch (widget.returnType) {
        case GstReturnType.gstr1:
          csvStr = await GstReportsService.instance.generateGstr1Csv(
            business: widget.business,
            from: widget.fromDate,
            to: widget.toDate,
          );
          break;
        case GstReturnType.gstr2:
        case GstReturnType.gstr3b:
          csvStr = 'GSTR Export - ${widget.business.name}\nPeriod,$_fp\n';
          break;
      }

      final bytes = Uint8List.fromList(utf8.encode(csvStr));
      if (!mounted) return;
      if (isShare) {
        await GstReportsService.shareExportedFile(
          bytes: bytes,
          filename: filename,
          mimeType: 'text/csv',
          subject: '${widget.returnType.title} CSV - ${widget.business.name} ($_fp)',
        );
      } else {
        final savedPath = await GstReportsService.saveExportedFile(
          bytes: bytes,
          filename: filename,
        );
        if (savedPath == null) return; // closed the Save screen
        if (mounted) {
          await _showDownloadSuccessDialog(
            formatName: 'GST Portal CSV (.csv)',
            filename: filename,
            savedPath: savedPath,
            bytes: bytes,
            mimeType: 'text/csv',
            themeColor: const Color(0xFF0284C7),
          );
        }
      }
    } catch (e) {
      if (mounted) {
        _showExportError('Failed to export CSV: $e');
      }
    } finally {
      if (mounted) setState(() => activeExportingFormat = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final busy = activeExportingFormat != null;

    return Container(
      decoration: const BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      padding: EdgeInsets.fromLTRB(20, 12, 20, MediaQuery.of(context).viewInsets.bottom + 20),
      child: SafeArea(
        top: false,
        child: SingleChildScrollView(child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Drag handle
            Center(
              child: Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: Colors.grey.shade300,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            const SizedBox(height: 14),

            // Header
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    gradient: const LinearGradient(
                      colors: [StitchColors.primary, Color(0xFF4F46E5)],
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                    ),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: const Icon(Icons.file_download_rounded, color: Colors.white, size: 22),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Export ${widget.returnType.title}',
                        style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w900, color: StitchColors.textPrimary),
                      ),
                      const SizedBox(height: 1),
                      Text(
                        widget.returnType.description,
                        style: const TextStyle(fontSize: 12, color: StitchColors.textSecondary, fontWeight: FontWeight.w500),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.close_rounded, color: StitchColors.textSecondary),
                  onPressed: busy ? null : () => Navigator.of(context).pop(),
                ),
              ],
            ),
            const SizedBox(height: 12),

            // Period & GSTIN Pills
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
              decoration: BoxDecoration(
                color: const Color(0xFFF1F5F9),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                children: [
                  const Icon(Icons.calendar_month_rounded, size: 14, color: StitchColors.primary),
                  const SizedBox(width: 6),
                  Text(
                    'Period: $_fp (${widget.periodLabel})',
                    style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: StitchColors.textPrimary),
                  ),
                  const Spacer(),
                  const Icon(Icons.badge_outlined, size: 14, color: StitchColors.textSecondary),
                  const SizedBox(width: 4),
                  Text(
                    _cleanGstin,
                    style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: StitchColors.textSecondary),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),

            if (activeExportingFormat != null) ...[
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
                decoration: BoxDecoration(
                  color: const Color(0xFFEFF6FF),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: const Color(0xFFBFDBFE)),
                ),
                child: Row(
                  children: [
                    const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2, color: StitchColors.primary),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        'Generating and exporting ${_formatDisplayName(activeExportingFormat!)}...',
                        style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: StitchColors.primary),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
            ] else if (_lastExportedPath != null) ...[
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(
                  color: const Color(0xFFECFDF5),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: const Color(0xFFA7F3D0)),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.check_circle_rounded, color: Color(0xFF059669), size: 20),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Downloaded: $_lastExportedFilename',
                            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: Color(0xFF065F46)),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          const SizedBox(height: 1),
                          Text(
                            'Saved to: $_lastExportedPath',
                            style: const TextStyle(fontSize: 10.5, color: Color(0xFF047857), fontWeight: FontWeight.w500),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
            ],

            // 1. PDF Option Card
            _exportOptionCard(
              context: context,
              badgeColor: const Color(0xFFFFE4E6),
              iconColor: const Color(0xFFE11D48),
              icon: Icons.picture_as_pdf_rounded,
              title: 'Official Form PDF',
              fileTag: '.PDF',
              isLoading: activeExportingFormat == 'pdf',
              busy: busy,
              actionRow: Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: const Color(0xFFE11D48),
                        side: const BorderSide(color: Color(0xFFFDA4AF)),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                        padding: const EdgeInsets.symmetric(vertical: 10),
                      ),
                      onPressed: busy ? null : () => _handlePdfExport(printDirectly: true),
                      icon: const Icon(Icons.print_rounded, size: 16),
                      label: const Text('View / Print', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700)),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFFE11D48),
                        foregroundColor: Colors.white,
                        elevation: 0,
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                        padding: const EdgeInsets.symmetric(vertical: 10),
                      ),
                      onPressed: busy ? null : () => _handlePdfExport(printDirectly: false),
                      icon: const Icon(Icons.share_rounded, size: 16),
                      label: const Text('Share', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700)),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 10),

            // 2. Excel Option Card
            _exportOptionCard(
              context: context,
              badgeColor: const Color(0xFFDCFCE7),
              iconColor: const Color(0xFF059669),
              icon: Icons.table_chart_rounded,
              title: 'GST Portal Excel',
              fileTag: '.XLSX',
              isLoading: activeExportingFormat == 'excel',
              busy: busy,
              actionRow: Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: const Color(0xFF059669),
                        side: const BorderSide(color: Color(0xFFA7F3D0)),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                        padding: const EdgeInsets.symmetric(vertical: 10),
                      ),
                      onPressed: busy ? null : () => _handleExcelAction(isShare: false),
                      icon: const Icon(Icons.download_rounded, size: 16),
                      label: const Text('Export', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700)),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF059669),
                        foregroundColor: Colors.white,
                        elevation: 0,
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                        padding: const EdgeInsets.symmetric(vertical: 10),
                      ),
                      onPressed: busy ? null : () => _handleExcelAction(isShare: true),
                      icon: const Icon(Icons.share_rounded, size: 16),
                      label: const Text('Share', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700)),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 10),

            // 3. JSON Option Card
            _exportOptionCard(
              context: context,
              badgeColor: const Color(0xFFE0E7FF),
              iconColor: const Color(0xFF4338CA),
              icon: Icons.data_object_rounded,
              title: 'GST Portal JSON',
              fileTag: '.JSON',
              isLoading: activeExportingFormat == 'json',
              busy: busy,
              actionRow: Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: const Color(0xFF4338CA),
                        side: const BorderSide(color: Color(0xFFC7D2FE)),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                        padding: const EdgeInsets.symmetric(vertical: 10),
                      ),
                      onPressed: busy ? null : () => _handleJsonAction(isShare: false),
                      icon: const Icon(Icons.download_rounded, size: 16),
                      label: const Text('Export', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700)),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF4338CA),
                        foregroundColor: Colors.white,
                        elevation: 0,
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                        padding: const EdgeInsets.symmetric(vertical: 10),
                      ),
                      onPressed: busy ? null : () => _handleJsonAction(isShare: true),
                      icon: const Icon(Icons.share_rounded, size: 16),
                      label: const Text('Share', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700)),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 10),

            // 4. CSV Option Card
            _exportOptionCard(
              context: context,
              badgeColor: const Color(0xFFE0F2FE),
              iconColor: const Color(0xFF0284C7),
              icon: Icons.receipt_long_rounded,
              title: 'GST Portal CSV',
              fileTag: '.CSV',
              isLoading: activeExportingFormat == 'csv',
              busy: busy,
              actionRow: Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: const Color(0xFF0284C7),
                        side: const BorderSide(color: Color(0xFFBAE6FD)),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                        padding: const EdgeInsets.symmetric(vertical: 10),
                      ),
                      onPressed: busy ? null : () => _handleCsvAction(isShare: false),
                      icon: const Icon(Icons.download_rounded, size: 16),
                      label: const Text('Export', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700)),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF0284C7),
                        foregroundColor: Colors.white,
                        elevation: 0,
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                        padding: const EdgeInsets.symmetric(vertical: 10),
                      ),
                      onPressed: busy ? null : () => _handleCsvAction(isShare: true),
                      icon: const Icon(Icons.share_rounded, size: 16),
                      label: const Text('Share', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700)),
                    ),
                  ),
                ],
              ),
            ),
          ],
        )),
      ),
    );
  }

  Widget _exportOptionCard({
    required BuildContext context,
    required Color badgeColor,
    required Color iconColor,
    required IconData icon,
    required String title,
    required String fileTag,
    required bool isLoading,
    required bool busy,
    required Widget actionRow,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: StitchColors.outline.withValues(alpha: 0.8)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.02),
            blurRadius: 4,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(7),
                decoration: BoxDecoration(
                  color: badgeColor,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Icon(icon, color: iconColor, size: 18),
              ),
              const SizedBox(width: 10),
              Text(
                title,
                style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5, color: StitchColors.textPrimary),
              ),
              const SizedBox(width: 6),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: iconColor.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text(
                  fileTag,
                  style: TextStyle(color: iconColor, fontSize: 10, fontWeight: FontWeight.w900),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          if (isLoading)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2, color: iconColor),
                  ),
                  const SizedBox(width: 10),
                  Text(
                    'Generating $fileTag file...',
                    style: TextStyle(color: iconColor, fontSize: 12, fontWeight: FontWeight.w700),
                  ),
                ],
              ),
            )
          else
            actionRow,
        ],
      ),
    );
  }
}

class _GstDownloadSuccessDialog extends StatefulWidget {
  const _GstDownloadSuccessDialog({
    required this.formatName,
    required this.filename,
    required this.savedPath,
    required this.themeColor,
    required this.onShare,
  });

  final String formatName;
  final String filename;
  final String savedPath;
  final Color themeColor;
  final VoidCallback onShare;

  @override
  State<_GstDownloadSuccessDialog> createState() => _GstDownloadSuccessDialogState();
}

class _GstDownloadSuccessDialogState extends State<_GstDownloadSuccessDialog> {
  bool _copied = false;

  void _copyPath() {
    Clipboard.setData(ClipboardData(text: widget.savedPath));
    setState(() => _copied = true);
    Future.delayed(const Duration(seconds: 2), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
      backgroundColor: Colors.white,
      insetPadding: const EdgeInsets.symmetric(horizontal: 22, vertical: 24),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(22, 26, 22, 22),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Success Icon
            Center(
              child: Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: const Color(0xFFDCFCE7),
                  shape: BoxShape.circle,
                  boxShadow: [
                    BoxShadow(
                      color: const Color(0xFF059669).withValues(alpha: 0.15),
                      blurRadius: 12,
                      offset: const Offset(0, 4),
                    ),
                  ],
                ),
                child: const Icon(Icons.check_circle_rounded, color: Color(0xFF059669), size: 38),
              ),
            ),
            const SizedBox(height: 16),

            // Title
            const Center(
              child: Text(
                'Download Complete!',
                style: TextStyle(fontSize: 19, fontWeight: FontWeight.w900, color: StitchColors.textPrimary),
              ),
            ),
            const SizedBox(height: 4),
            Center(
              child: Text(
                '${widget.formatName} has been saved to your device.',
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 12.5, color: StitchColors.textSecondary, fontWeight: FontWeight.w500),
              ),
            ),
            const SizedBox(height: 18),

            // File Info Box
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: const Color(0xFFF8FAFC),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: StitchColors.outline),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(6),
                        decoration: BoxDecoration(
                          color: widget.themeColor.withValues(alpha: 0.1),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Icon(Icons.insert_drive_file_rounded, color: widget.themeColor, size: 18),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          widget.filename,
                          style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800, color: StitchColors.textPrimary),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  const Divider(height: 1, color: Color(0xFFE2E8F0)),
                  const SizedBox(height: 10),
                  const Row(
                    children: [
                      Icon(Icons.folder_open_rounded, size: 14, color: StitchColors.textSecondary),
                      SizedBox(width: 5),
                      Text(
                        'Saved Location:',
                        style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: StitchColors.textSecondary),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: const Color(0xFFE2E8F0)),
                    ),
                    child: SelectableText(
                      widget.savedPath,
                      style: const TextStyle(fontSize: 11, fontFamily: 'monospace', color: StitchColors.textPrimary),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Align(
                    alignment: Alignment.centerRight,
                    child: InkWell(
                      onTap: _copyPath,
                      borderRadius: BorderRadius.circular(6),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              _copied ? Icons.check_rounded : Icons.copy_rounded,
                              size: 13,
                              color: _copied ? const Color(0xFF059669) : StitchColors.primary,
                            ),
                            const SizedBox(width: 4),
                            Text(
                              _copied ? 'Path Copied!' : 'Copy Path',
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                color: _copied ? const Color(0xFF059669) : StitchColors.primary,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 20),

            // Actions
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: StitchColors.primary,
                      side: const BorderSide(color: Color(0xFFC7D2FE)),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                      padding: const EdgeInsets.symmetric(vertical: 12),
                    ),
                    icon: const Icon(Icons.share_rounded, size: 16),
                    label: const Text('Share File', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                    onPressed: widget.onShare,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: ElevatedButton(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: StitchColors.primary,
                      foregroundColor: Colors.white,
                      elevation: 0,
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                      padding: const EdgeInsets.symmetric(vertical: 12),
                    ),
                    onPressed: () => Navigator.of(context).pop(),
                    child: const Text('Done', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13)),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

