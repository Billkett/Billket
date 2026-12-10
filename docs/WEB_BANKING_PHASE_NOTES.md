# Billket web cash and banking phase

The `/banking` workspace reads the active business's existing `GET /api/v1/bank-accounts` and `GET /api/v1/cheques` collections. It shows linked bank accounts with account numbers masked to their final four digits, opening balances labelled as opening values, pending inward/outward cheque amounts, and a searchable/filterable cheque register. Business-scoped query keys refresh when matching bank-account or cheque events arrive through the shared sync cursor.

## Limits and safety

- Current account/cash balances are deliberately withheld. Flutter computes them from ledger rows, but the current backend sync path does not guarantee that mobile payment, expense, and bank effects produce a complete shared ledger. The page explains this and never presents opening balances as current balances.
- Bank-account create/edit/archive, cash transfers, and cheque create/clear/bounce actions remain unavailable because current direct API routes do not perform all Flutter ledger effects atomically.
- Account numbers are not displayed in full. The account and cheque collections remain subject to server authorization; the page does not bypass staff permissions.

## Verification

- TypeScript check: passed.
- Lint: passed.
- Web tests: 9 files, 20 tests passed.
- Production build: passed.
- No Flutter, backend, production data, or AWS resources were modified.
