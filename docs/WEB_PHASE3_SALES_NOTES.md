# Sales and invoices web phase

Implemented the customer-facing, read-only invoice workspace using the existing Fastify `GET /api/v1/invoices` endpoint. It provides business-scoped invoice listing, search, status filters, current-record summary totals, invoice detail, print layout, and remote change polling that invalidates the invoice query when an invoice change appears in the shared sync stream.

The sync polling contract was aligned with the backend implementation: `GET /api/v1/sync/pull?since=<opaque-cursor>&limit=...`, with `X-Business-Id` and `serverTime` used as the next cursor. The cursor remains per business in session storage. The mobile client remains the source for invoice creation at this stage.

## Invoice creation blocker

Creation remains disabled. The direct `POST /api/v1/invoices` endpoint enforces the business reference and quota checks and computes basic invoice totals, but the route does not create the same ledger/inventory side effects or robust idempotent sync event required for cross-device financial consistency. The existing sync upsert accepts caller-supplied totals and item values; it does not calculate or validate the financial breakdown itself. Enabling either path from the browser would risk differing invoice, stock and ledger state.

Before enabling create/edit/payment actions, implement or confirm an atomic server mutation contract that:

- Calculates and validates amounts in integer paise using the canonical Flutter rules, including GST split, discounts, round-off and charges.
- Creates a stable invoice identifier and number with idempotent retry behavior.
- Applies the same stock, payment, ledger, quota and audit effects as the mobile invoice workflow in one transaction.
- Publishes the accepted canonical record through the sync change stream so Flutter and other web sessions converge.
- Has cross-client tests for create, retries, conflict/number collision, payment and stock/balance consistency.

Do not deploy the web app for invoice creation until the above behavior is available and verified. Existing mobile invoice workflows are not modified.
