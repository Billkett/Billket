import 'session.dart' show UserRole;

/// Everything a staff member can be allowed to do. The owner (and the
/// built-in Admin role) can do all of it. Keys are stored with the staff
/// member and sent to the server, so never rename one.
enum StaffPermission {
  salesCreate('sales_create', 'Make sales bills', 'Create bills and pick customers / items', StaffPermissionGroup.sales),
  salesEdit('sales_edit', 'Edit sales bills', 'Change a bill (cashiers: within 15 minutes)', StaffPermissionGroup.sales),
  salesDelete('sales_delete', 'Cancel / delete bills', 'Cancel sales bills and payments received; delete quotations, orders, challans',
      StaffPermissionGroup.sales),
  estimates('estimates', 'Estimates, orders & challans', 'Quotations, sales orders, delivery challans', StaffPermissionGroup.sales),
  paymentsIn('payments_in', 'Receive payments', 'Record money received from customers', StaffPermissionGroup.sales),
  returns('returns', 'Sales returns', 'Credit notes for goods returned', StaffPermissionGroup.sales),
  purchases('purchases', 'Purchases', 'Purchase bills, purchase orders, payments to suppliers, debit notes',
      StaffPermissionGroup.purchases),
  expenses('expenses', 'Expenses', 'Record shop expenses', StaffPermissionGroup.purchases),
  purchasesDelete('purchases_delete', 'Cancel / delete purchases', 'Cancel purchase bills and payments to suppliers; delete purchase orders',
      StaffPermissionGroup.purchases),
  partiesManage('parties_manage', 'Add & edit customers / suppliers', 'Create and change parties',
      StaffPermissionGroup.parties),
  partiesDelete('parties_delete', 'Delete customers / suppliers', 'Remove parties', StaffPermissionGroup.parties),
  itemsManage('items_manage', 'Add & edit items and stock', 'Item details, prices, stock changes',
      StaffPermissionGroup.parties),
  itemsDelete('items_delete', 'Delete items', 'Remove items from the item list', StaffPermissionGroup.parties),
  viewCosts('view_costs', 'See cost prices & profit', 'Purchase prices, margins, profit on bills',
      StaffPermissionGroup.money),
  reports('reports', 'Sales reports', 'Day book, sales and party reports', StaffPermissionGroup.money),
  financialReports('financial_reports', 'Profit & loss, balance sheet', 'Full accounts and cash flow',
      StaffPermissionGroup.money),
  banking('banking', 'Bank & cash balances', 'Bank accounts, cheques, transfers', StaffPermissionGroup.money),
  exportData('export_data', 'Export & backup', 'Excel / Tally export, backups', StaffPermissionGroup.admin),
  audit('audit', 'Audit trail', 'See who changed what', StaffPermissionGroup.admin),
  settings('settings', 'Business settings', 'Business profile, bill design, GST, app settings',
      StaffPermissionGroup.admin),
  staffManage('staff_manage', 'Manage staff', 'Add staff and change their access', StaffPermissionGroup.admin);

  const StaffPermission(this.key, this.label, this.description, this.group);

  final String key;
  final String label;
  final String description;
  final StaffPermissionGroup group;

  static StaffPermission? fromKey(String key) {
    for (final p in values) {
      if (p.key == key) return p;
    }
    return null;
  }
}

enum StaffPermissionGroup {
  sales('Sales'),
  purchases('Purchases & expenses'),
  parties('Customers, suppliers & items'),
  money('Money & reports'),
  admin('Admin');

  const StaffPermissionGroup(this.label);
  final String label;
}

/// What each role can do unless the owner changes it. Kept in step with the
/// server (STAFF_ROLE_DEFAULTS in backend/src/server.ts).
Set<StaffPermission> defaultPermissionsFor(UserRole role) {
  switch (role) {
    case UserRole.owner:
    case UserRole.admin:
      return StaffPermission.values.toSet();
    case UserRole.cashier:
      return {
        StaffPermission.salesCreate,
        StaffPermission.salesEdit,
        StaffPermission.paymentsIn,
        StaffPermission.returns,
        StaffPermission.partiesManage,
        StaffPermission.reports,
      };
    case UserRole.salesman:
      return {
        StaffPermission.salesCreate,
        StaffPermission.estimates,
        StaffPermission.paymentsIn,
        StaffPermission.partiesManage,
        StaffPermission.reports,
      };
    case UserRole.deliveryBoy:
      return {StaffPermission.estimates, StaffPermission.paymentsIn};
    case UserRole.accountant:
      return {
        StaffPermission.salesEdit,
        StaffPermission.paymentsIn,
        StaffPermission.purchases,
        StaffPermission.expenses,
        StaffPermission.partiesManage,
        StaffPermission.viewCosts,
        StaffPermission.reports,
        StaffPermission.financialReports,
        StaffPermission.banking,
        StaffPermission.exportData,
        StaffPermission.audit,
      };
    case UserRole.custom:
      return {StaffPermission.salesCreate};
  }
}

/// Stored form: a list of keys. Unknown keys (from a newer app) are kept out.
Set<StaffPermission> parsePermissionKeys(Iterable<dynamic> keys) =>
    keys.map((k) => StaffPermission.fromKey(k.toString())).whereType<StaffPermission>().toSet();

List<String> permissionKeys(Set<StaffPermission> perms) =>
    StaffPermission.values.where(perms.contains).map((p) => p.key).toList();

/// Thrown when the signed-in staff member's role does not allow an action.
class StaffPermissionDenied implements Exception {
  StaffPermissionDenied(this.permission);
  final StaffPermission permission;

  @override
  String toString() => 'Your role does not allow: ${permission.label}. Ask the business owner for access.';
}
