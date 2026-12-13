> **Moved.** The Billket website and web app now live in [Billkett/Billket_web](https://github.com/Billkett/Billket_web), which deploys to www.billket.com and app.billket.com on every push to `main`. Make web changes there. This folder is an older copy and is not deployed.

# Billket Web

React + TypeScript + Vite foundation for the customer-facing Billket web application. It connects to the existing Fastify API; it does not create another backend or database.

## Run locally

1. Copy `.env.example` to `.env.local` and set `VITE_API_BASE_URL` to a development API URL you control.
2. Run `npm install` and `npm run dev`.
3. Use `npm run typecheck`, `npm run lint`, `npm test`, and `npm run build` before proposing changes.

The browser client sends `X-Client-Platform: web`, `Authorization: Bearer …`, and `X-Business-Id` to match the Flutter client contract. Authentication tokens are held in `sessionStorage` for the current tab. Production cookie/session hardening and HTTPS/CORS configuration remain deferred; do not use this as a production deployment configuration until those are completed.

The web app now includes a live invoice read/print workspace and customer/supplier/product create/edit flows through the existing sync API. These pages use the selected business in their query keys, and poll the existing sync pull contract to refresh remote changes. Invoice creation, stock adjustment, opening-balance ledger writes, and soft deletion remain deliberately unavailable where server behavior does not match the mobile workflow. Dashboard amounts are not fabricated; planned pages are labeled.

The sync helper stores cursors per business and awaits application of each page before persisting its cursor. Feature owners must add entity validation, conflict handling, cache invalidation, retry policy, and idempotent push workflows before enabling writes.

Google OAuth production configuration, HTTPS/CORS, secure production browser sessions, shared financial calculations, pagination, advanced offline support, and parity gaps are tracked in `../docs/WEB_PRODUCT_API_MAP.md`, `../docs/WEB_PHASE3_SALES_NOTES.md`, and `../docs/WEB_PARTIES_PHASE_NOTES.md`.
