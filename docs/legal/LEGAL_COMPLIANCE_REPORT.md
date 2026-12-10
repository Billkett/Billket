# Legal compliance report

Prepared 2026-12-10. This report covers engineering and research only. **It is not legal advice and Billket is not certified as compliant with anything.** A lawyer practising Indian data-protection and consumer law must review the Privacy Policy, the Terms and this report before they are published as final.

## 1. What Billket is, for applicability

| Fact | Evidence |
|---|---|
| Billing, GST, inventory and accounting software for Indian businesses | `web/src/features/marketing`, `app/lib/features` |
| Platforms: Android app (Google Play, `com.billket.app`) and web app; the iPhone app is "coming soon" | Play listing, `LandingPage.tsx` |
| Online-only: data lives on Billket's servers, with working copies on phones and browsers | Product decision (memory note); `sync/` |
| Customers are businesses, but the account holders are individuals (owners), and the records hold personal data of customers, suppliers and staff | `prisma/schema.prisma` |
| Prices in INR; Indian GST, GSTIN, NIC portal; Indian phone numbers only for OTP | `subscriptionService.ts`, `twoFactorService.ts` |
| Hosting: AWS Mumbai (ap-south-1) | Server and CloudWatch setup, 2026-12-09 |

## 2. Laws and platform policies

| Requirement | Applies? | Status in Billket | Source (checked 2026-12-10) |
|---|---|---|---|
| **DPDP Act 2023**: notice, consent, purpose limitation, erasure, grievance redressal, Data Principal rights | Yes. Billket is a Data Fiduciary for account and payment data, and a Data Processor for business records | Notice drafted (`/privacy`); erasure built; grievance contact **missing** | [PIB backgrounder](https://pib.gov.in/PressReleasePage.aspx?PRID=2190655) |
| **DPDP Rules 2025**: Rules 1, 2 and 17–21 in force from 13/14 Nov 2025; Rule 4 (consent managers) after 1 year; Rules 3, 5–16, 22 and 23 after 18 months (about 13 May 2027) | Yes, mostly from May 2027 | Prepare now. Rule 6 (security; logs kept at least 1 year) and Rule 7 (breach notice to people and the Board; 72-hour Board report cited) are **not met**: logs are kept 30 days | [PIB](https://pib.gov.in/PressReleasePage.aspx?PRID=2190655), [DSCI brief](https://www.dsci.in/files/content/knowledge-centre/2025/Insight-Brief-on-DPDP-Rules.pdf), [Rule 6 text](https://dpdpa.com/dpdparules/rule6.html), [Rule 7 text](https://dpdpa.com/dpdparules/rule7.html) |
| **IT Act 2000 and SPDI Rules 2011**: rule 4 published privacy policy; rule 5(9) Grievance Officer, name and contact published, complaints resolved within 1 month | Yes, until DPDP fully replaces them (reported to continue for the 18-month transition) | Policy drafted; Grievance Officer **missing** | [IT Rules 2011 (PRS)](https://PRSINDIA.org/files/bills_acts/bills_parliament/2011/IT_Rules_2011.pdf) |
| **CERT-In directions (28 Apr 2022)**: report listed incidents within 6 hours; keep ICT logs for a rolling **180 days**, within India (FAQ 35 adds nuance) | Likely; it covers "body corporate" service providers. Legal to confirm | **Not met**: logs kept 30 days (CloudWatch, Mumbai). No incident runbook (see §5) | [Linklaters](https://www.linklaters.com/en/insights/blogs/digilinks/2022/may/india-new-and-onerous-cyber-security-framework-and-breach-reporting-obligations), [ISOC brief](https://www.internetsociety.org/wp-content/uploads/2022/06/IIB-India-CERT-In-Directions-2022.pdf) |
| **CGST Act s.36**: keep accounts for 72 months from the annual-return due date (longer while disputes run) | Yes, for Billket's own sales of plans; also for each customer business, for its own books | Billket's paid-order records are kept after deletion (8 years, **proposed**). Users are warned to export first | [CBIC flier](https://cbic-gst.gov.in/hindi/pdf/e-version-gst-fliers/eflier-accts-records21062017.pdf), [TaxGuru](https://taxguru.in/goods-and-service-tax/accounts-records-maintained-gst-sec-35-36-rules-56-58-cgst-act.html) |
| Income-tax Rule 6F / Companies Act s.128(5) (8 years, if a company) | Depends on the operator entity | Used to justify the proposed 8 years. **Legal to confirm** | Not checked against primary sources this session |
| **Consumer Protection Act 2019 / E-Commerce Rules 2020** | Possibly (a paid digital service sold online). Rules may require a grievance officer, seller details and refund terms | Refund policy and operator details **missing**. Terms do not exclude statutory consumer rights | **Legal to confirm** |
| **Google Play User Data and account deletion policy**: in-app deletion, a web link where deletion can be requested, deletion of associated data, and the link entered in the Data safety form | Yes | In-app and web deletion built. Web link: `https://billket.com/account-deletion`. **The domain is not live yet** | [Play: account deletion](https://support.google.com/googleplay/android-developer/answer/13327111?hl=en), [User Data](https://support.google.com/googleplay/android-developer/answer/10144311?hl=en), [Data safety](https://support.google.com/googleplay/android-developer/answer/10787469?hl=en) |
| **Google Play Payments policy**: in-app digital subscriptions must use Play Billing; in India an alternative billing system is allowed only through Google's programme (enrolment, reduced service fee, reporting through the APIs) | **Yes. This is a release blocker** | The Android app sells plans through Razorpay inside the app. Not enrolled, as far as the repo shows | [Payments policy](https://support.google.com/googleplay/android-developer/answer/10281818?hl=en), [India billing changes](https://support.google.com/googleplay/android-developer/answer/13306652?hl=en), [User choice billing](https://support.google.com/googleplay/android-developer/answer/13821247?hl=en) |
| **Apple App Store 5.1.1(v)**: in-app account deletion; App Privacy labels | Not yet (no iOS app). Applies at iOS launch | The in-app deletion design carries over. See `STORE_PRIVACY_DISCLOSURES.md` | Apple guidelines not fetched this session. **Re-check at iOS launch** |
| **GDPR / UK GDPR / CCPA** | **Not assessed as applicable**: India-only targeting (INR, GSTIN, +91 OTP, Indian hosting) and below CCPA thresholds | No claims made. Re-assess if Billket markets outside India | — |

## 3. Implemented (and verified by tests)

- Public pages `/privacy`, `/terms` and `/account-deletion`. They need no sign-in and have their own pre-rendered HTML with a title, description, canonical URL and robots tag. They stay `noindex` while in draft.
- Self-service account deletion in the web app and the Android app:
  - a fresh identity check (OTP, Google or password, or a sign-in within the last 15 minutes) and typed `DELETE`;
  - staff can never delete an owner;
  - the deletion is complete, transactional and idempotent;
  - the phone is wiped only after the server succeeds.
- Billket's own paid-order records are kept, reduced to the minimum, and purged automatically after the retention period.
- A minimal deletion log (one-way hash, no PII) and an admin "Privacy Requests" view with "finish failed deletion".
- Terms-acceptance storage (version and time per user). The server refuses acceptance while the Terms are unpublished.
- Legal links:
  - on the web: landing footer, sign-in, plans page and Settings;
  - in the app: sign-in screen and More → Legal & privacy.
- Fixes:
  - a removed staff member's PIN hash is now erased;
  - the in-app claim "Complies with Google Account Deletion Policy" is removed.

## 4. Release blockers (legal and compliance)

1. **Owner facts missing**: operator legal name and type, address, support, privacy and grievance contacts, refund policy, jurisdiction, liability cap (`LEGAL_OWNER_DECISIONS.md`). The pages show these as "to be confirmed" and stay in draft.
2. **Lawyer review** of the Privacy Policy and Terms, then set `LEGAL_APPROVED = true` (web) and `LEGAL_TERMS_VERSION` (server).
3. **billket.com is a parked Hostinger page.** Host the web build (with the SPA fallback) so the three URLs resolve; then enter the Privacy and deletion URLs in Play Console.
4. **Google Play Payments**: enrol in alternative or user-choice billing for India, or switch the in-app plan purchase to Play Billing.
5. **Log retention**: raise CloudWatch retention from 30 days to at least 180 days (CERT-In) and 1 year (DPDP Rule 6, from May 2027). Then update `SERVER_LOG_RETENTION` and the policy.
6. **Database backups**: there are no automated backups. The policy avoids promising any. Once backups exist, document their retention and the "never restore deleted accounts" rule (`ACCOUNT_DELETION_ARCHITECTURE.md` §7).
7. **Google sign-in on the web** is not configured (`VITE_GOOGLE_CLIENT_ID`). Google-account users can delete in the app or by email until it is.
8. **Reviewer bypass** (phone `9999999999` gives Business Pro free; fixed OTP). This is not used by the deletion flow, but it is a separate security blocker from the audit.

## 5. Incident response (operational procedure, draft)

1. Contain: revoke keys or sessions (`tokenVersion` bump) and block the source.
2. Within 6 hours of noticing a listed incident: report to CERT-In (incident@cert-in.org.in, in their format).
3. Assess the personal data affected. Notify the people affected "without delay" and the Data Protection Board as Rule 7 requires (initial notice, then a detailed report; 72 hours is cited, confirm against the gazette).
4. Preserve logs, which requires the longer retention in blocker 5.
5. Write a post-incident record.

Owner to name who does each step.

## 6. Unresolved legal questions

- Is Billket a Data Processor for business records in every flow? GSTIN lookups and NIC filing are done on the business's instruction, so we believe yes.
- Is a Data Processing Agreement needed with each business customer? We recommend adding processor terms to the Terms, or a separate DPA for larger customers.
- Do the E-Commerce Rules apply to the sale of SaaS plans?
- What is the right retention period for Billket's own records (8 years is proposed), and does the 180-day CERT-In log rule apply to Billket?
