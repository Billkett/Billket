import 'package:flutter_test/flutter_test.dart';
import 'package:billket/core/models.dart';
import 'package:billket/features/sales/invoice_builder_screen.dart';

void main() {
  ({Product product, int price, double discountPercent, double gstRate, bool taxIncluded, String? unit}) line(
          Product p, int price, {double disc = 0, double gst = 0, bool incl = false, String? unit}) =>
      (product: p, price: price, discountPercent: disc, gstRate: gst, taxIncluded: incl, unit: unit);

  final desktop = Product(id: 1, name: 'Desktop', salePrice: 0, purchasePrice: 100, unit: 'PCS');

  test('a line sold below cost is flagged with both prices', () {
    final r = belowCostLines([line(desktop, 0)]);
    expect(r.length, 1);
    expect(r.first.name, 'Desktop');
    expect(r.first.sellPerUnit, 0);
    expect(r.first.costPerUnit, 100);
  });

  test('price at or above cost, no cost entered, other unit or free-typed lines are not flagged', () {
    expect(belowCostLines([line(desktop, 100)]), isEmpty);
    expect(belowCostLines([line(Product(id: 2, name: 'Pen', salePrice: 5), 1)]), isEmpty);
    expect(belowCostLines([line(desktop, 50, unit: 'BOX')]), isEmpty);
    expect(belowCostLines([line(Product(name: 'Typed', purchasePrice: 100), 1)]), isEmpty);
  });

  test('discount and GST-inclusive prices are compared without tax', () {
    final rice = Product(id: 3, name: 'Rice', purchasePrice: 10000, costAverage: 9000, unit: 'KG');
    // ₹100 incl. 5% GST = ₹95.24 before tax: above the ₹90 average cost.
    expect(belowCostLines([line(rice, 10000, gst: 5, incl: true)]), isEmpty);
    // 20% discount: ₹80 < ₹90 average cost.
    expect(belowCostLines([line(rice, 10000, disc: 20)]).single.sellPerUnit, 8000);
  });
}
