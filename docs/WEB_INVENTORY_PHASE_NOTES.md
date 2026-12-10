# Web feature parity — products and inventory

The `/inventory` route now reads products from the selected business, searches name/SKU/item code/category/HSN, filters low and out-of-stock records, shows live stock state, and provides product detail. Basic product metadata and sale-price create/edit use the existing idempotent `/api/v1/sync/push` contract; new web products start with zero stock. Product list queries are business-scoped and are invalidated when product changes arrive through `/api/v1/sync/pull`.

The mobile product form creates opening stock moves and stock adjustments in its local stock-movement ledger. The current server sync upsert writes the absolute product stock field but does not create those stock-movement records or apply the mobile `_stockDelta`/`_stockSet` semantics. Web therefore omits stock from write payloads and keeps quantity read-only. Cost, barcode, batch/serial, expiry and inactive/soft-delete flows are also not implemented here; expose them only after their plan/permission checks and cross-client effects match Flutter.

The backend product collection endpoint returns an unpaginated full list and does not enforce unique SKU on write. The UI checks duplicate SKU against loaded business data, but concurrent creation still needs a server-side uniqueness contract. Large catalogues need API pagination/search before production scale.

## Login API configuration finding

The current checkout has no `web/.env.local`; Vite therefore has no API base URL. Nothing is listening on local `localhost:4000`. A read-only health request to the configured production IP responds over HTTP, while the HTTPS hostname `api.billket.in` does not resolve. Since account credentials must not be sent over remote unencrypted HTTP, the client now blocks remote HTTP API requests and shows an actionable local/HTTPS configuration message. To use a local backend, start it with a development database and set `VITE_API_BASE_URL=http://localhost:4000` in ignored `web/.env.local`, then restart Vite. Do not point the browser at production HTTP for login.
