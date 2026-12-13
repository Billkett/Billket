/** Staff roles and permissions, as in app/lib/core/session.dart and staff_permissions.dart. */
import { str, type LogRecord } from './syncLog'

export type Role = 'admin' | 'cashier' | 'salesman' | 'deliveryBoy' | 'accountant' | 'custom'
export const ROLES: [Role, string][] = [['admin', 'Admin'], ['cashier', 'Cashier (Biller)'], ['salesman', 'Salesman'], ['deliveryBoy', 'Delivery Agent'], ['accountant', 'Accountant / CA'], ['custom', 'Custom role']]

export const PERMISSIONS: { key: string; label: string; description: string; group: string }[] = [
  { key: 'sales_create', label: 'Make sales bills', description: 'Create bills and pick customers / items', group: 'Sales' },
  { key: 'sales_edit', label: 'Edit sales bills', description: 'Change a bill (cashiers: within 15 minutes)', group: 'Sales' },
  { key: 'sales_delete', label: 'Cancel / delete bills', description: 'Cancel or delete sales bills', group: 'Sales' },
  { key: 'estimates', label: 'Estimates, orders & challans', description: 'Quotations, sales orders, delivery challans', group: 'Sales' },
  { key: 'payments_in', label: 'Receive payments', description: 'Record money received from customers', group: 'Sales' },
  { key: 'returns', label: 'Sales returns', description: 'Credit notes for goods returned', group: 'Sales' },
  { key: 'purchases', label: 'Purchases', description: 'Purchase bills, purchase orders, payments to suppliers, debit notes', group: 'Purchases & expenses' },
  { key: 'expenses', label: 'Expenses', description: 'Record shop expenses', group: 'Purchases & expenses' },
  { key: 'parties_manage', label: 'Add & edit customers / suppliers', description: 'Create and change parties', group: 'Customers, suppliers & items' },
  { key: 'parties_delete', label: 'Delete customers / suppliers', description: 'Remove parties', group: 'Customers, suppliers & items' },
  { key: 'items_manage', label: 'Add & edit items and stock', description: 'Item details, prices, stock changes', group: 'Customers, suppliers & items' },
  { key: 'view_costs', label: 'See cost prices & profit', description: 'Purchase prices, margins, profit on bills', group: 'Money & reports' },
  { key: 'reports', label: 'Sales reports', description: 'Day book, sales and party reports', group: 'Money & reports' },
  { key: 'financial_reports', label: 'Profit & loss, balance sheet', description: 'Full accounts and cash flow', group: 'Money & reports' },
  { key: 'banking', label: 'Bank & cash balances', description: 'Bank accounts, cheques, transfers', group: 'Money & reports' },
  { key: 'export_data', label: 'Export & backup', description: 'Excel / Tally export, backups', group: 'Admin' },
  { key: 'audit', label: 'Audit trail', description: 'See who changed what', group: 'Admin' },
  { key: 'settings', label: 'Business settings', description: 'Business profile, bill design, GST, app settings', group: 'Admin' },
  { key: 'staff_manage', label: 'Manage staff', description: 'Add staff and change their access', group: 'Admin' },
]

const ALL = PERMISSIONS.map(permission => permission.key)
export function defaultPermissions(role: Role): string[] {
  switch (role) {
    case 'admin': return ALL
    case 'cashier': return ['sales_create', 'sales_edit', 'payments_in', 'returns', 'parties_manage', 'reports']
    case 'salesman': return ['sales_create', 'estimates', 'payments_in', 'parties_manage', 'reports']
    case 'deliveryBoy': return ['estimates', 'payments_in']
    case 'accountant': return ['sales_edit', 'payments_in', 'purchases', 'expenses', 'parties_manage', 'view_costs', 'reports', 'financial_reports', 'banking', 'export_data', 'audit']
    case 'custom': return ['sales_create']
  }
}

export function parseRole(value: string): Role {
  const r = value.toLowerCase().replace(/[^a-z]/g, '')
  if (r.includes('admin')) return 'admin'
  if (r.includes('cashier') || r.includes('biller')) return 'cashier'
  if (r.includes('salesman')) return 'salesman'
  if (r.includes('delivery')) return 'deliveryBoy'
  if (r.includes('accountant') || r === 'ca') return 'accountant'
  if (r === 'custom' || r === 'customrole') return 'custom'
  return 'cashier'
}

/** Users allowed per plan, owner included (SubscriptionService.canAddStaffUser). */
export function userLimit(tier?: string | null) {
  const t = (tier ?? '').toLowerCase()
  if (t.includes('pro') || t.includes('enterprise')) return Infinity
  if (t.includes('gold')) return 5
  if (t.includes('silver')) return 2
  return 1
}

export type StaffMember = { uid: string; name: string; phone: string; email: string | null; role: Role; roleTitle: string | null; pin: string | null; active: boolean; permissions: string[] | null; createdAt: string; raw: Record<string, unknown> }

export function staffFromLog(records: LogRecord[] | undefined): StaffMember[] {
  return (records ?? []).filter(record => ['staff', 'staff_member', 'staff_members'].includes(record.entity)).map(record => {
    const d = record.data
    let permissions: string[] | null = null
    try { const raw = typeof d.permissions === 'string' ? (d.permissions ? JSON.parse(d.permissions) : null) : d.permissions; if (Array.isArray(raw)) permissions = raw.map(String) } catch { /* role defaults */ }
    return { uid: record.uid, name: str(d.name) || 'Staff', phone: str(d.phone), email: str(d.email) || null, role: parseRole(str(d.role)), roleTitle: str(d.role_title ?? d.roleTitle) || null, pin: str(d.pin) || null, active: !(d.is_active === 0 || d.is_active === false || d.isActive === false), permissions, createdAt: str(d.created_at) || record.timestamp, raw: d }
  }).sort((a, b) => a.name.localeCompare(b.name))
}

export const roleLabel = (member: Pick<StaffMember, 'role' | 'roleTitle'>) => member.role === 'custom' && member.roleTitle ? member.roleTitle : ROLES.find(([role]) => role === member.role)?.[1] ?? 'Staff'

/** What a signed-in person may see: owners everything, staff what their role or custom permissions allow (Session.has in the app). */
export function staffCan(staff: { role?: string; permissions?: string[] } | undefined, permission: string) {
  if (!staff) return true
  const role = parseRole(staff.role ?? '')
  if (role === 'admin') return true
  return (staff.permissions ?? defaultPermissions(role)).includes(permission)
}
