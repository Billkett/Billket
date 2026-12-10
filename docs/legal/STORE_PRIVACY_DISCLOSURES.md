# Store privacy disclosures (prepared, not submitted)

Nothing has been changed in Play Console or App Store Connect.

## URLs (live once billket.com hosts the web build)

- Privacy Policy: `https://billket.com/privacy`
- Account deletion: `https://billket.com/account-deletion`
- Terms: `https://billket.com/terms`

## Google Play: Data safety mapping

**Does the app collect or share user data?** Yes. **Encrypted in transit?** Yes (HTTPS only; cleartext is blocked in the manifest). **Can users request deletion?** Yes: in-app, plus the web link above.

| Play data type | Collected | Shared* | Optional? | Purposes |
|---|---|---|---|---|
| Personal info › Name | Yes | No | Required (business name or owner) | App functionality, Account management |
| Personal info › Email address | Yes (Google sign-in; business email) | No | Optional | Account management, App functionality |
| Personal info › Phone number | Yes | No | Required (OTP sign-in) | Account management, Fraud prevention and security |
| Personal info › Address | Yes (business and party addresses) | No | Optional | App functionality |
| Personal info › Other info | Yes (GSTIN, PAN) | No | Optional | App functionality |
| Financial info › Purchase history | Yes (plan orders) | No | Required for paid plans | App functionality, Account management |
| Financial info › Other financial info | Yes (invoices, payments, bank account details entered by the user) | No | Optional | App functionality |
| Photos | Yes (logo or signature the user picks) | No | Optional | App functionality |
| Files and docs | Yes (cloud backups) | No | Optional | App functionality |
| App info and performance › Crash logs / Diagnostics | **No** (kept on the device only) | — | — | — |
| Device or other IDs | Yes (app-generated device id) | No | Required | App functionality |

\*Play counts transfers to service providers that process data on the developer's behalf as **not** "sharing". Our providers (AWS, 2Factor, Razorpay, Sandbox, Google sign-in) fit that, so we declare no sharing.

Not collected: location, contacts, messages, web history, health, advertising ID.

**Account deletion questions:**
- Account creation: yes.
- Deletion URL: as above.
- Partial data deletion: users can delete records and backups individually.
- Retention disclosure: paid-plan records are kept for tax law; see `/account-deletion`.

**Permissions** (from `AndroidManifest.xml`):
- INTERNET and ACCESS_NETWORK_STATE: sync.
- CAMERA: barcode scanning and photos.
- POST_NOTIFICATIONS, SCHEDULE_EXACT_ALARM, RECEIVE_BOOT_COMPLETED and VIBRATE: payment and due reminders. SCHEDULE_EXACT_ALARM may need a Play declaration; check that reminders qualify as "alarm or calendar" use.
- Storage permissions are limited by maxSdk. Location, NFC and media permissions are removed.

**Payments policy:** see release blocker 4 in `LEGAL_COMPLIANCE_REPORT.md`. Razorpay checkout inside the app needs India alternative billing enrolment, or Play Billing.

## Apple (for the future iOS app)

- In-app deletion: reuse `delete_account_flow.dart`. Sign in with Apple is not used, so token revocation does not apply unless it is added.
- App Privacy labels: same data types as above, "Linked to the user", not used for tracking. App Tracking Transparency is not needed (no tracking).
- Subscriptions: digital plans bought in an iOS app must use In-App Purchase unless an exception applies. Decide before the iOS launch.
- Re-check the current App Review Guidelines at that time (not fetched this session).

## Outstanding store tasks

1. Host billket.com, then enter the URLs in Play Console → App content.
2. Update the Data safety form per the table above.
3. Resolve billing (alternative billing or Play Billing).
4. Remove the old in-app text "Complies with Google Account Deletion Policy" from any store screenshots (it is removed from the app).
