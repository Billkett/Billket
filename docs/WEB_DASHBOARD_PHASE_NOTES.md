# Billket web dashboard phase

The dashboard at `/` now reads the active business through the existing API and presents:

- Current India-month invoice count and total, in INR using the API's integer-paise convention.
- Active product count and low/out-of-stock alerts.
- Customer and supplier counts.
- The five most recent invoices and the five products needing the most stock attention.
- Business-scoped links to the invoice, inventory, and party workspaces.

The page reuses `GET /api/v1/invoices`, `/products`, `/customers`, `/suppliers`, and the existing `/api/v1/sync/pull` cursor. TanStack Query keys are scoped by business ID; updates in the shared change stream invalidate only the affected dashboard data. The dashboard is read-only and uses explicit loading, partial-error, retry, and empty states. It does not synthesize sample data or perform financial writes.

## Scope boundaries

- Backend collections currently return complete arrays. Pagination and aggregate endpoints are deferred until supported by the shared API.
- Staff may receive authorization errors for some collection endpoints under the current backend policy. The web client displays unavailable sections and does not bypass staff permissions.
- Invoice creation remains disabled until the API guarantees the same transaction, stock, ledger, quota, and sync effects as Flutter.
- Local development uses a separate SQLite development database. Production API, AWS, and PostgreSQL were not changed.

## Verification

- TypeScript check: passed.
- Lint: passed.
- Web tests: 7 files, 16 tests passed.
- Production build: passed.
