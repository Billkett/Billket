// Billket Docs structure: the categories in the order the sidebar shows them.
// Articles live in src/docs/content/<category>/<slug>.md and are listed automatically.
// Only files inside src/docs/content are ever published (see scripts/docs-build.mjs).

export const DOCS_BASE = '/docs'

/** @type {{ id: string, title: string, description: string }[]} */
export const CATEGORIES = [
  { id: 'getting-started', title: 'Getting started', description: 'Create your account, set up your business and make your first bill.' },
  { id: 'billing', title: 'Bills and invoices', description: 'Make GST bills, take payments, print, share, edit, cancel and return.' },
  { id: 'sales-documents', title: 'Quotations, orders and challans', description: 'Estimates, sales orders, delivery challans and turning them into bills.' },
  { id: 'inventory', title: 'Items and stock', description: 'Products, prices, units, stock levels, barcodes and alerts.' },
  { id: 'parties', title: 'Customers and suppliers', description: 'Parties, balances, statements and payment reminders.' },
  { id: 'purchases', title: 'Purchases', description: 'Purchase bills, purchase orders, returns and paying suppliers.' },
  { id: 'money', title: 'Payments, expenses and banking', description: 'Money in and out, expenses, cash, bank accounts and cheques.' },
  { id: 'reports', title: 'Reports', description: 'What each report shows and how its figures are worked out.' },
  { id: 'gst', title: 'GST', description: 'GST setup, GST reports, e-invoices and e-way bills.' },
  { id: 'team', title: 'Businesses, staff and devices', description: 'Several businesses, staff roles, several phones and the activity log.' },
  { id: 'plans', title: 'Plans and payments', description: 'What each plan includes, paying, upgrading and expiry.' },
  { id: 'account', title: 'Account, security and privacy', description: 'Signing in, app lock, your data, backups and deleting your account.' },
  { id: 'troubleshooting', title: 'Troubleshooting', description: 'Fixes for connection, sign-in, saving, payment and printing problems.' },
]

export const PLATFORMS = { android: 'Android app', web: 'Web app' }
export const PLAN_IDS = ['free', 'starter', 'silver', 'gold', 'business_pro']
export const PLAN_NAMES = { free: 'Free', starter: 'Starter', silver: 'Silver', gold: 'Gold', business_pro: 'Business Pro' }

/** Old article addresses that moved. Visitors and search engines are sent to the new one. */
export const REDIRECTS = {}

/** Pages outside /docs that articles may link to. */
export const EXTERNAL_PAGES = ['/', '/privacy', '/terms', '/account-deletion', '/login']
