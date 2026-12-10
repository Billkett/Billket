# Web feature parity — parties

The React `/parties` route now provides customer and supplier lists for the active business, name/phone/email/GSTIN search, record details and create/edit forms for fields supported by the Flutter `Customer`/`Supplier` models and backend sync handler. Mutations use `/api/v1/sync/push` with a stable web UID and idempotency key; the screen refreshes its business-scoped queries when customer/supplier changes appear in `/api/v1/sync/pull`. The web UI uses the same currency convention as Flutter (integer paise in API records, rupees in form display).

## Deliberate limits from the current backend contract

- The Flutter customer/supplier create flow also creates an opening-balance ledger entry. The backend sync upsert only persists the party row and does not make that ledger entry. Web-created records therefore begin with zero opening balance; existing opening balances are visible but read-only in edit forms.
- Flutter soft deletion marks a party inactive and syncs that record. The server party upsert handler does not map `inactive`, and its sync delete handler physically deletes only rows with a matching `syncUid`. Web does not expose delete/archive until the backend supports the same safe soft-delete behavior.
- Customer/supplier collection endpoints return full arrays and there is no shared party-balance summary. This screen currently fetches the full collection and shows the stored opening balance only, not a fabricated receivable/payable balance. Pagination and shared balance calculations need server support before large datasets.
- Staff collection reads are denied by the current backend; the page reports the authorization error rather than substituting owner data or bypassing the route. Staff party workflows require a permission-filtered sync/read contract.

No Flutter, backend or production files were modified for this phase.
