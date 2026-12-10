---
title: Make a sales bill
description: Create a GST or non-GST bill step by step — pick the customer, add items, apply discounts, take payment and save.
order: 1
lastUpdated: 2026-12-10
status: published
platforms: [android, web]
plans: [all]
related: [/docs/billing/gst-on-bills, /docs/billing/bill-payments, /docs/billing/print-and-share, /docs/billing/invoice-numbering]
keywords: [invoice, new bill, sale, billing, create invoice, tax invoice]
---

A sales bill (invoice) records what you sold, to whom, the GST and how much was paid. Saving a bill also reduces your stock and updates the customer's balance.

## Before you begin

- You need a working internet connection. Billket saves every bill straight to its server.
- Add the items you sell, or be ready to type them in. See [Add items](/docs/inventory/add-items).
- On the Free plan you can make 10 sales bills a year. Paid plans have no yearly bill limit.

## Make a bill

:::tabs
@tab Android app
1. Tap the **Sale** button (it's on every tab).
2. Pick a customer with **Search customer by name or phone**, choose **Walk-in customer** for a counter sale, or tap **Add New Customer**.
3. Tap **Add Product** and pick items, or tap **Scan Barcode** to scan them. Change the quantity and price if needed.
4. Add an **Invoice discount** or **Add Charge / TCS** if needed.
5. Check the **Invoice Date** and the GST shown at the bottom.
6. Enter the **Amount paid now** and the payment mode. Leave it at zero for a credit sale.
7. Save the bill.
@tab Web app
1. Open **Sales & invoices** and choose **New sale**.
2. Choose the customer, or leave it as **Walk-in Customer**.
3. Search for products and add them. Type a product code to add it directly.
4. Set quantities, prices and any **Discount %** or **Invoice discount**.
5. Check the **Invoice date** and **Due date**.
6. Enter the **Amount received (₹)** if the customer paid now.
7. Choose **Create invoice**.
:::

When the bill is saved, Billket gives it the next number in your series and opens it, ready to print or share.

## What each part does

| Part | What it means |
|---|---|
| **Customer** | Who you sold to. A business customer's GSTIN makes it a B2B bill on your GST reports. |
| **Walk-in customer** | A counter sale to someone you don't need to keep a record of. |
| **Items** | Each line has a quantity, a price and a GST rate taken from the item. |
| **Invoice discount** | A discount on the whole bill, on top of any line discounts. See [Discounts and extra charges](/docs/billing/discounts-and-charges). |
| **Place of Supply (POS)** | Where the goods or services go. It decides CGST + SGST or IGST. See [GST on your bills](/docs/billing/gst-on-bills). |
| **Ship to different address** | Use when the goods go to a different address from the billing one. |
| **Transport & PO Details** | Vehicle, transporter or the customer's purchase order number. |
| **Notes (optional)** | A message printed on the bill. |
| **Amount paid now** | What the customer paid at the time of the sale. The rest stays as their balance. |

## Credit limits

If a customer has a credit limit and this bill would take them over it, Billket warns you with **Credit Limit Exceeded**. An owner can choose **Authorize & Proceed** to save it anyway, or **Cancel & Adjust** to change the bill.

## Unfinished bills

If you leave the app's bill screen without saving, Billket offers to **Resume Draft** the next time, or **Discard Draft** to start again. A draft is not a bill: it isn't saved to your records, has no number and doesn't change stock.

## After saving

- [Print or share the bill](/docs/billing/print-and-share).
- [Record a payment later](/docs/billing/bill-payments) if the customer pays afterwards.
- [Edit or cancel the bill](/docs/billing/edit-and-cancel) if something is wrong.

> [!WARNING]
> If saving takes long or your connection drops, don't make the bill again. Check the bill list first. See [A bill says "not confirmed"](/docs/troubleshooting/bill-not-confirmed).
