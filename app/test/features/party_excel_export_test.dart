import 'package:excel/excel.dart' as xl;
import 'package:flutter_test/flutter_test.dart';

import 'package:billket/core/models.dart';
import 'package:billket/features/customers/party_excel_export.dart';

void main() {
  test('customer list Excel has a header and one row per customer with balance and status', () {
    final bytes = buildPartyListExcel(customers: true, rows: [
      (customer: Customer(name: 'Asha Stores', phone: '9876543210', gstin: '18AAAAA0000A1Z5', state: 'Assam'), supplier: null, balance: 150000),
      (customer: Customer(name: 'Ravi', phone: '9000000001'), supplier: null, balance: -20000),
    ]);
    final book = xl.Excel.decodeBytes(bytes);
    expect(book.tables.keys, contains('Customers'));
    expect(book.getDefaultSheet(), 'Customers', reason: 'opens on the list');
    final rows = book.tables['Customers']!.rows;
    expect(rows.length, 3);
    String cell(int r, int c) => rows[r][c]?.value.toString() ?? '';
    expect(cell(0, 0), 'Name');
    expect(cell(1, 0), 'Asha Stores');
    expect(cell(1, 1), '9876543210');
    expect(cell(1, 4), '18AAAAA0000A1Z5');
    expect(cell(1, 12), '1500.0');
    expect(cell(1, 13), 'To receive');
    expect(cell(2, 13), 'Advance');
  });
}
