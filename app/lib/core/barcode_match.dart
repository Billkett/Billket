import 'models.dart';

/// The one place that decides whether two barcodes are the same code.
/// Every scanner, form and lookup uses it, so a code that finds a product in
/// one screen finds the same product everywhere.
///
/// Rules:
/// * surrounding spaces are ignored;
/// * letters are compared without case (`abc-12` = `ABC-12`);
/// * a 12-digit UPC-A is the same as its 13-digit EAN-13 form, which is the
///   same digits with a leading 0 (`012345678905` = `0012345678905`), and a
///   14-digit GTIN-14 with a leading 0 is the same as its EAN-13 form.
class BarcodeMatch {
  BarcodeMatch._();

  static final RegExp _digits = RegExp(r'^\d+$');

  /// Canonical form used for comparing. Empty when there is no code.
  static String normalize(String? raw) {
    final s = (raw ?? '').trim();
    if (s.isEmpty) return '';
    if (_digits.hasMatch(s)) {
      if (s.length == 12) return '0$s'; // UPC-A → EAN-13
      if (s.length == 14 && s.startsWith('0')) return s.substring(1); // GTIN-14 → EAN-13
      return s;
    }
    return s.toUpperCase();
  }

  /// True when [a] and [b] are the same (non-empty) code.
  static bool same(String? a, String? b) {
    final na = normalize(a);
    return na.isNotEmpty && na == normalize(b);
  }

  /// True when [code] is this product's barcode, SKU or item code.
  static bool matchesProduct(Product p, String code) =>
      same(p.barcode, code) || same(p.sku, code) || same(p.itemCode, code);

  /// The product for a scanned / typed [code]. A barcode match wins over a
  /// SKU match, which wins over an item-code match, so one product's SKU can
  /// never shadow another product's barcode. [excludeId] skips a product
  /// (e.g. the one being edited).
  static Product? find(Iterable<Product> products, String code, {int? excludeId}) {
    final target = normalize(code);
    if (target.isEmpty) return null;
    final list = products.where((p) => excludeId == null || p.id != excludeId).toList();
    for (final field in <String? Function(Product)>[(p) => p.barcode, (p) => p.sku, (p) => p.itemCode]) {
      for (final p in list) {
        if (normalize(field(p)) == target) return p;
      }
    }
    return null;
  }
}
