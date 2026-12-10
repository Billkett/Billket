# Billket web payments and expenses phase

The `/payments` workspace now provides a read-only view over the selected business's existing `GET /api/v1/payments` and `GET /api/v1/expenses` responses. It supports this-month/all-records filters, activity-type filters, search across party/vendor/reference/notes, India-time date formatting, paise-safe totals, empty and partial-error states, retry, and business-scoped refresh from the existing sync cursor.

Incoming and outgoing payment totals follow the stored `Payment.type` value (`in`/`out`); expenses are summarized separately. Purchase rows represented in the backend as `Expense` records remain visible within expenses.

## Writes intentionally deferred

The API's direct `POST /api/v1/payments` and `POST /api/v1/expenses` create database rows but do not reproduce the Flutter repository's complete ledger/account side effects. The web page therefore has no create, edit, or delete actions. Enable them only after the backend provides an atomic, idempotent mutation that updates the canonical records, ledger and sync stream together, with cross-client tests.

The current collection endpoints return full arrays and staff may be denied access by backend policy. The UI shows partial authorization/API failures and does not bypass those restrictions.

## Verification

- TypeScript check: passed.
- Lint: passed.
- Web tests: 8 files, 18 tests passed.
- Production build: passed.
- No Flutter, backend, production data, or AWS resources were modified.
