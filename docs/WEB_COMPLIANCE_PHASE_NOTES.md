# GST compliance web phase (status checked 2026-12-10)

## Current implementation

The responsive `/compliance` workspace uses the existing authenticated Fastify API and shared Billket business, customer, product, and invoice data. It currently supports:

- NIC credential connection and verification through the backend.
- E-invoice (IRN) generation and e-way bill generation through the configured provider sandbox.
- Invoice detail views, signed e-invoice QR display, e-way bill slip/print view, clipboard actions, and e-way bill verification.
- E-invoice and e-way bill cancellation with a reason and optional remarks.
- Reading and persisting provider references and cancellation status on the shared invoice, for both web and mobile clients.
- Request construction from server-side business/customer/invoice/item records, with checks for missing or implausible GSTIN, address, PIN, HSN, and line details. Transport-specific values remain supplied by the operator.
- Business-scoped query/cache keys so one business's records are not intentionally mixed with another's in the web UI.

Relevant implementation: `web/src/features/compliance/CompliancePage.tsx`, `FilingDialog.tsx`, `EwbSlip.tsx`, `backend/src/services/complianceRecords.ts`, and the compliance routes in `backend/src/server.ts`.

## Remaining parity and correctness work

- Confirm with the client/accountant which GSTINs and transaction categories are eligible for e-invoicing. A Billket business currently has one GSTIN; multiple registrations should remain separate businesses until a GST-registration model is designed.
- Validate cancellation windows, reason mappings, eligibility rules, and provider responses against the authorized Sandbox account and the current government rules. The UI warns about statutory time limits, but does not replace professional tax advice.
- Complete end-to-end provider testing using authorized taxpayer credentials and representative invoices. A successful local build or mocked/unit test is not proof that NIC/Sandbox accepted a real document.
- Review source data and user confirmation carefully before filing: a government document is a legal record. The backend rejects known filler values and reports missing data, but the user remains responsible for source-record accuracy.
- The compliance schema is present in the repository's `0_init` Prisma baseline. Do not separately apply the older `manual-migrations/20261208_add_compliance_status.postgresql.sql` on top of that baseline. Verify production migration history before any release and confirm a recoverable backup first.

## Credential and production controls

- NIC password and session token use AES-256-GCM in `backend/src/lib/field_crypto.ts`; the field key is loaded from AWS Secrets Manager and secret fields are stripped from API responses. The service fails closed for writes when the key is unavailable. Confirm the EC2 role, secret value, and key status before enabling provider credential writes in production.
- Legacy unprefixed credential values remain readable for compatibility and are re-encrypted by the startup migration when the key loads. Verify the production row migration and key backup/rotation plan before release; do not assume every stored row is already encrypted.
- Do not place taxpayer credentials, tokens, or provider secrets in the browser bundle or client logs. Do not use real customer invoices for sandbox testing without authorization.
- Production provider configuration, HTTPS, CORS, access controls, backups, and deployment remain separate release gates. No production service or database change is authorized by this phase note.

## Verification record

The preceding implementation report recorded web build/lint and test results, a backend TypeScript build, and local HTTP 200 checks. Those results are historical and have not been rerun as part of this documentation update. Provider acceptance, production migration, production deployment, and real taxpayer end-to-end behavior are not established by those checks.

## Related project documents

- [Product claims and online reliability report](PRODUCT_CLAIMS_AND_ONLINE_RELIABILITY_REPORT.md) records verified product limitations and owner decisions.
- [Legal implementation report](legal/LEGAL_IMPLEMENTATION_REPORT.md) describes account-deletion/privacy changes and release blockers.
- [Legal owner decisions](legal/LEGAL_OWNER_DECISIONS.md) lists facts only the client/operator can provide; the pages must remain draft/noindex until those are supplied and reviewed by counsel.
- [Architecture](ARCHITECTURE.md) describes the broader web/mobile/backend topology.
