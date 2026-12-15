import 'dart:convert';
import 'dart:typed_data';

import 'package:csv/csv.dart';

/// Reads a CSV file the way people actually make them: Excel / Google Sheets /
/// LibreOffice, UTF-8 or Windows (ANSI) encoding, with or without a BOM,
/// Windows (\r\n), Unix (\n) or old Mac (\r) line endings, and comma,
/// semicolon or tab as separator. Returns the rows as trimmed strings with
/// completely empty rows removed.
List<List<String>> parseCsvBytes(Uint8List bytes) => parseCsvText(decodeCsvBytes(bytes));

String decodeCsvBytes(Uint8List bytes) {
  try {
    return utf8.decode(bytes);
  } on FormatException {
    // Windows "ANSI" (cp1252 / latin-1) export.
    return latin1.decode(bytes);
  }
}

List<List<String>> parseCsvText(String raw) {
  var text = raw;
  if (text.startsWith('﻿')) text = text.substring(1);
  text = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  final firstLine = text.split('\n').firstWhere((l) => l.trim().isNotEmpty, orElse: () => '');
  final delimiter = _guessDelimiter(firstLine);
  final rows = CsvToListConverter(
    shouldParseNumbers: false,
    eol: '\n',
    fieldDelimiter: delimiter,
  ).convert(text);
  return rows
      .map((r) => r.map((c) => c.toString().trim()).toList())
      .where((r) => r.any((c) => c.isNotEmpty))
      .toList();
}

String _guessDelimiter(String headerLine) {
  int count(String d) => d.allMatches(headerLine).length;
  final comma = count(',');
  final semi = count(';');
  final tab = count('\t');
  if (tab > comma && tab >= semi) return '\t';
  if (semi > comma) return ';';
  return ',';
}

/// "₹1,250.50", "1250", "1,250" → paise. Blank / not a number → 0.
int csvPaise(String value) {
  final clean = value.replaceAll(RegExp(r'[₹\s,]|Rs\.?|INR', caseSensitive: false), '');
  final d = double.tryParse(clean) ?? 0.0;
  return (d * 100).round();
}

/// "18", "18%", "18.0", "18.00 %" → 18. Blank / not a number → 0.
/// "18", "18%", "0.25" → 18 / 18 / 0.25 (kept to 2 decimals).
double csvGstRate(String value) {
  final clean = value.replaceAll('%', '').trim();
  return ((double.tryParse(clean) ?? 0) * 100).round() / 100;
}

/// "10", "10.0", "1,000" → 10 / 10 / 1000.
double csvQuantity(String value) => double.tryParse(value.replaceAll(',', '').trim()) ?? 0;
