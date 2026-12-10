# Decisions and facts only the owner can give

Fill these in `web/src/features/legal/legalConfig.ts` (`LEGAL_OWNER_FACTS`), then have a lawyer review the result. Until every field is set **and** `LEGAL_APPROVED = true`, the pages show "Draft — not yet in force" and are `noindex`.

| # | Item | Why it is needed | Proposed / notes |
|---|---|---|---|
| 1 | Operator legal name | Who the user contracts with (Terms §1, Privacy §1) | — |
| 2 | Entity type (proprietorship / LLP / Pvt Ltd) | Affects record-keeping law (Companies Act s.128) | — |
| 3 | Registered postal address | SPDI rules; Terms notices | — |
| 4 | Support email | Terms §8 and §14 | Use a role address, not a personal one |
| 5 | Privacy contact email | Privacy §15; deletion fallback | e.g. privacy@billket.com |
| 6 | Grievance Officer name and email | SPDI rule 5(9); DPDP s.8(10) | Must reply within one month |
| 7 | Refund policy | Terms §5; consumer law | Decide: none / pro-rata / within N days |
| 8 | Jurisdiction city | Terms §12 | Usually the operator's registered city |
| 9 | Liability cap | Terms §11 | Commonly the fees paid in the last 12 months. Lawyer to confirm |
| 10 | Minimum age | Privacy §12, Terms §3 | **18** is implemented (Contract Act s.11, DPDP s.9). Confirm |
| 11 | Retention of Billket's own payment records | Deletion keeps them | **8 years** after the FY end (set `PAYMENT_RECORD_RETENTION_YEARS`). Confirm with your CA |
| 12 | Server-log retention | CERT-In 180 days; DPDP Rule 6, 1 year (May 2027) | Raise CloudWatch from 30 days to 365 days, then update `SERVER_LOG_RETENTION` |
| 13 | Deletion-log retention | Accountability | Propose 3 years |
| 14 | Database backup policy | Not built yet | Daily snapshots, 35 days, with the deletion-replay rule (architecture §7) |
| 15 | Markets outside India? | GDPR, CCPA applicability | Currently India-only. Confirm |
| 16 | Play billing route | Play Payments policy | Enrol in India alternative billing, or use Play Billing |
| 17 | Lawyer review | All documents are drafts | Required before publishing |
| 18 | Whether to offer a DPA to business customers | They are Data Fiduciaries for their customers' data | Recommended for larger customers |
