import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'package:billket/utils/csv_import.dart';

void main() {
  const template = 'Product Name,Sale Price,Purchase Price,Opening Stock,HSN Code,GST Rate,Unit\n'
      'Samsung Galaxy S24 Ultra,129999.00,105000.00,25,8517,18,PCS\n'
      'Sony WH-1000XM5 Headphones,28990.00,21500.00,40,8518,18,PCS\n';

  test('the app\'s own sample template (\\n line endings) imports: header + 2 rows', () {
    final rows = parseCsvText(template);
    expect(rows.length, 3);
    expect(rows[0].first, 'Product Name');
    expect(rows[1], ['Samsung Galaxy S24 Ultra', '129999.00', '105000.00', '25', '8517', '18', 'PCS']);
  });

  test('Excel on Windows: \\r\\n, BOM, quoted commas, blank lines', () {
    final text = '﻿Name,Price\r\n"Rice, Basmati 5kg","1,250.50"\r\n\r\n,\r\nSugar,45\r\n';
    final rows = parseCsvText(text);
    expect(rows, [
      ['Name', 'Price'],
      ['Rice, Basmati 5kg', '1,250.50'],
      ['Sugar', '45'],
    ]);
    expect(csvPaise(rows[1][1]), 125050);
  });

  test('semicolon and tab separated files', () {
    expect(parseCsvText('Name;Price\nTea;120\n')[1], ['Tea', '120']);
    expect(parseCsvText('Name\tPrice\nTea\t120\n')[1], ['Tea', '120']);
  });

  test('old Mac line endings (\\r only)', () {
    expect(parseCsvText('Name,Price\rTea,120\r').length, 2);
  });

  test('Windows ANSI file with ₹-less symbols (not UTF-8) still reads', () {
    final bytes = Uint8List.fromList(latin1.encode('Name,Price\nCafé Mocha,150\n'));
    final rows = parseCsvBytes(bytes);
    expect(rows[1][0], 'Café Mocha');
  });

  test('numbers people type', () {
    expect(csvPaise('₹1,299.99'), 129999);
    expect(csvPaise('Rs. 50'), 5000);
    expect(csvPaise(''), 0);
    expect(csvGstRate('18.0'), 18);
    expect(csvGstRate('5%'), 5);
    expect(csvGstRate('12.00 %'), 12);
    expect(csvQuantity('1,000'), 1000);
  });
}
