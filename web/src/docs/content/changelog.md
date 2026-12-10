---
title: What's new
description: Release notes for Billket — new features, improvements and fixes in each version of the Android app and the Billket service.
order: 1
lastUpdated: 2026-12-10
status: published
platforms: [android, web]
plans: [all]
keywords: [release notes, changelog, updates, new features, version, what's new]
---

New versions of the Android app reach you through Google Play. Changes to the Billket service apply to everyone as soon as they're released.

## 1.0.22 — 8 December 2026

### GST and reports

- GSTR-1 can be prepared in the GST portal's current format, including credit notes, HSN with B2B and B2C split, and documents issued.
- GSTR-3B summary in the official layout.
- HSN summary can be downloaded or shared as a spreadsheet.
- Tally Prime export now includes masters and vouchers.
- Day Book rebuilt; Profit and Loss shows other income; Party Statement works for both customers and suppliers; Stock Summary can be searched by name, SKU, HSN or barcode.

### App

- Cash & Bank shows UPI and card money that isn't linked to a bank account.
- Quick expenses are saved in one step.
- The alerts bell shows the same count on every tab.
- When Billket's service is busy, the app waits and tries again as instructed.

### Security and reliability

- Sign-in: after three wrong codes, sign-in for that number is paused for 30 minutes.
- GST portal passwords are stored encrypted.
- Limits on how often the service can be called, to protect it from misuse.

## 1.0.21 — 7 December 2026

- **Safer saving:** every save is checked, and failed saves are shown instead of being silently lost.
- **Sign-in details and app lock** are kept in encrypted storage on the phone.
- **Stock follows bills and purchases** on the server: edits change stock by the difference, and cancellations put it back. Each change is applied once.
- **Payments update their bills:** a payment marks the bill paid or partly paid.
- **Plan limits** for staff and e-way bills are checked on the server.
- **Bill numbers:** each phone gets its own number range, so two phones don't produce the same number.
- **Cancelling:** paid bills keep the money as an advance or record a refund; purchase bills and payments are cancelled with a reason, never deleted.
- **Barcodes:** one scanner for the whole app; UPC-A and EAN-13 codes match.
- **Purchase orders** add stock only when converted into a purchase.
- **Prices:** Starter ₹799 and Silver ₹1,699 a year, plus 18% GST.
- **Payments for plans:** if confirming a payment fails, Billket checks again automatically.
- Many crash fixes.

## 1.0.20 — 3 December 2026

- Staff sign-in with the owner's number, their own number and a PIN.
- Plans for single-phone use.
- GST and printing improvements, including a payment QR code on printed bills.
- Recycle bin: restore deleted records for 12 hours.
