---
title: E-invoices (IRN)
description: Connect Billket to the government e-invoice system, generate an IRN and signed QR code for business bills, and print them on the invoice.
order: 4
lastUpdated: 2026-12-10
status: published
platforms: [android, web]
plans: [silver, gold, business_pro]
related: [/docs/gst/e-way-bills, /docs/gst/gst-setup, /docs/billing/print-and-share]
keywords: [e-invoice, einvoice, irn, nic, invoice registration number, signed qr, b2b]
---

E-invoicing means registering business (B2B) invoices with the government's Invoice Registration Portal, which returns an **IRN** (Invoice Reference Number) and a signed QR code. It's required for businesses above the turnover limit set by the GST department. Check whether it applies to you.

E-invoices are included from the Silver plan.

## Before you begin

You need API access to the e-invoice system for your GSTIN. Billket connects through a GST Suvidha Provider (GSP).

:::steps
1. Sign in to the e-invoice portal (einvoice1.gst.gov.in) with your GST credentials.
2. Go to **API Registration**, choose **Through GSP**, and select the GSP named on Billket's setup screen.
3. Create an API username and password.
4. In Billket, enter them under **NIC Portal Credentials**: on the app in **More → E-Invoice & E-Way Bill**, on the web in **GST & compliance**.
:::

Billket stores these credentials encrypted, and uses them only to create the e-invoices and e-way bills you ask for. Only the owner, and staff allowed to change business settings, can enter them.

## Generate an e-invoice

:::steps
1. Make the bill as usual, for a customer with a GSTIN.
2. Open the bill and choose **E-Invoice (IRN)** in the app, or **Generate IRN** in **GST & compliance** on the web.
3. Billket sends the bill to the e-invoice system. When it's accepted, the bill shows its IRN.
:::

The IRN and the signed QR code then print on the bill's PDF.

## If it's rejected

The e-invoice system checks the bill's details. Common reasons for rejection are a wrong or inactive customer GSTIN, a missing HSN code, or a wrong state. Correct the details and try again.

## Cancelling

If you cancel a bill that has an IRN, the e-invoice also needs cancelling on the e-invoice system, and the system only allows that for a limited time after the IRN was generated. Check the current rules on the e-invoice portal.
