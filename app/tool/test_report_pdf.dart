// Builds the release test report PDF from a JSON file of results.
// Run: dart run tool/test_report_pdf.dart <results.json> <out.pdf>
import 'dart:convert';
import 'dart:io';

import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

const _ink = PdfColor.fromInt(0xFF0F172A);
const _muted = PdfColor.fromInt(0xFF475569);
const _line = PdfColor.fromInt(0xFFE2E8F0);
const _brand = PdfColor.fromInt(0xFF2563EB);
const _ok = PdfColor.fromInt(0xFF059669);
const _warn = PdfColor.fromInt(0xFFD97706);
const _bad = PdfColor.fromInt(0xFFDC2626);
const _soft = PdfColor.fromInt(0xFFF1F5F9);

Future<void> main(List<String> args) async {
  final data = jsonDecode(await File(args[0]).readAsString()) as Map<String, dynamic>;
  final doc = pw.Document(title: data['title'] as String, author: 'Billket');

  pw.Widget h1(String t) => pw.Padding(
      padding: const pw.EdgeInsets.only(top: 14, bottom: 6),
      child: pw.Text(t, style: pw.TextStyle(fontSize: 15, fontWeight: pw.FontWeight.bold, color: _ink)));
  pw.Widget p(String t) => pw.Padding(
      padding: const pw.EdgeInsets.only(bottom: 4),
      child: pw.Text(t, style: const pw.TextStyle(fontSize: 9.5, color: _muted, lineSpacing: 2)));

  pw.Widget table(List<dynamic> header, List<dynamic> rows, {List<double>? widths}) => pw.TableHelper.fromTextArray(
        headers: header.map((e) => e.toString()).toList(),
        data: rows.map((r) => (r as List).map((c) => c.toString()).toList()).toList(),
        border: const pw.TableBorder(horizontalInside: pw.BorderSide(color: _line, width: 0.5)),
        headerDecoration: const pw.BoxDecoration(color: _soft),
        headerStyle: pw.TextStyle(fontSize: 8.5, fontWeight: pw.FontWeight.bold, color: _ink),
        cellStyle: const pw.TextStyle(fontSize: 8.5, color: _ink),
        cellPadding: const pw.EdgeInsets.symmetric(horizontal: 5, vertical: 3.5),
        columnWidths: widths == null
            ? null
            : {for (var i = 0; i < widths.length; i++) i: pw.FlexColumnWidth(widths[i])},
      );

  pw.Widget stat(String label, String value, PdfColor color) => pw.Expanded(
        child: pw.Container(
          margin: const pw.EdgeInsets.only(right: 6),
          padding: const pw.EdgeInsets.all(8),
          decoration: pw.BoxDecoration(
              border: pw.Border.all(color: _line), borderRadius: const pw.BorderRadius.all(pw.Radius.circular(6))),
          child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
            pw.Text(value, style: pw.TextStyle(fontSize: 16, fontWeight: pw.FontWeight.bold, color: color)),
            pw.SizedBox(height: 2),
            pw.Text(label, style: const pw.TextStyle(fontSize: 8, color: _muted)),
          ]),
        ),
      );

  // Horizontal bars: label, value (ms), shown to scale.
  pw.Widget bars(List<dynamic> items, String unit) {
    final maxV = items.map((e) => (e[1] as num).toDouble()).fold<double>(1, (a, b) => a > b ? a : b);
    return pw.Column(children: [
      for (final e in items)
        pw.Padding(
          padding: const pw.EdgeInsets.symmetric(vertical: 1.5),
          child: pw.Row(children: [
            pw.SizedBox(width: 150, child: pw.Text(e[0].toString(), style: const pw.TextStyle(fontSize: 8, color: _ink))),
            pw.Expanded(
              child: pw.LayoutBuilder(builder: (ctx, c) {
                final w = (c!.maxWidth - 60) * ((e[1] as num).toDouble() / maxV);
                return pw.Row(children: [
                  pw.Container(width: w < 1 ? 1 : w, height: 8, color: _brand),
                  pw.SizedBox(width: 4),
                  pw.Text('${e[1]} $unit', style: const pw.TextStyle(fontSize: 7.5, color: _muted)),
                ]);
              }),
            ),
          ]),
        ),
    ]);
  }

  final summary = (data['summary'] as List).cast<List>();
  doc.addPage(pw.MultiPage(
    pageFormat: PdfPageFormat.a4,
    margin: const pw.EdgeInsets.fromLTRB(36, 36, 36, 40),
    footer: (ctx) => pw.Align(
        alignment: pw.Alignment.centerRight,
        child: pw.Text('Billket ${data['version']} · test report · page ${ctx.pageNumber} of ${ctx.pagesCount}',
            style: const pw.TextStyle(fontSize: 7.5, color: _muted))),
    build: (ctx) => [
      pw.Container(
        padding: const pw.EdgeInsets.all(14),
        decoration: const pw.BoxDecoration(color: _brand, borderRadius: pw.BorderRadius.all(pw.Radius.circular(8))),
        child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
          pw.Text(data['title'] as String,
              style: pw.TextStyle(fontSize: 20, fontWeight: pw.FontWeight.bold, color: PdfColors.white)),
          pw.SizedBox(height: 3),
          pw.Text(data['subtitle'] as String, style: const pw.TextStyle(fontSize: 9.5, color: PdfColors.white)),
        ]),
      ),
      pw.SizedBox(height: 10),
      pw.Row(children: [
        for (final s in summary)
          stat(s[0] as String, s[1] as String, s[2] == 'ok' ? _ok : (s[2] == 'warn' ? _warn : _bad)),
      ]),
      for (final section in (data['sections'] as List).cast<Map<String, dynamic>>()) ...[
        h1(section['heading'] as String),
        for (final para in (section['text'] as List? ?? const [])) p(para as String),
        if (section['table'] != null)
          table(section['table']['header'] as List, section['table']['rows'] as List,
              widths: (section['table']['widths'] as List?)?.map((e) => (e as num).toDouble()).toList()),
        if (section['bars'] != null) ...[
          pw.SizedBox(height: 4),
          bars(section['bars']['items'] as List, section['bars']['unit'] as String),
        ],
        for (final para in (section['after'] as List? ?? const [])) ...[pw.SizedBox(height: 4), p(para as String)],
      ],
    ],
  ));
  await File(args[1]).writeAsBytes(await doc.save());
  stdout.writeln('wrote ${args[1]}');
}
