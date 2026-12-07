/// Picks the cloud business a local business must sync to, or null when that
/// cannot be told for sure. Bills must never land in the wrong business, so
/// this never falls back to "the first business of the account".
///
/// Order: an exact GSTIN match, then an exact phone match, then an exact name
/// match — each only when exactly one cloud business fits. With one business
/// on both the phone and the account, that one is used.
String? pickCloudBusiness({
  required String localName,
  String? localGstin,
  String? localPhone,
  required List<Map<String, dynamic>> cloud,
  required Set<String> linkedToOtherLocal,
  required int localBusinessCount,
  String? previousLink,
}) {
  final free = cloud.where((c) => !linkedToOtherLocal.contains(c['id']?.toString())).toList();
  if (free.isEmpty) return null;

  String norm(Object? v) => (v ?? '').toString().trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
  String digits(Object? v) {
    final d = (v ?? '').toString().replaceAll(RegExp(r'\D'), '');
    return d.length > 10 ? d.substring(d.length - 10) : d;
  }

  String? only(bool Function(Map<String, dynamic>) test) {
    final hits = free.where(test).toList();
    return hits.length == 1 ? hits.single['id']?.toString() : null;
  }

  final gstin = norm(localGstin);
  if (gstin.isNotEmpty) {
    final byGstin = only((c) => norm(c['gstin']) == gstin);
    if (byGstin != null) return byGstin;
  }
  final phone = digits(localPhone);
  if (phone.length == 10) {
    final byPhone = only((c) => digits(c['phone']) == phone);
    if (byPhone != null) return byPhone;
  }
  final name = norm(localName);
  if (name.isNotEmpty) {
    final byName = only((c) => norm(c['name']) == name);
    if (byName != null) return byName;
  }
  // One business on this phone: the link it used before (or the account's only
  // business) is unambiguous.
  if (localBusinessCount == 1) {
    if (previousLink != null && free.any((c) => c['id']?.toString() == previousLink)) return previousLink;
    if (cloud.length == 1 && free.length == 1) return free.single['id']?.toString();
  }
  return null;
}
