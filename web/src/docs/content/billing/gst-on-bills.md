---
title: GST on your bills
description: How Billket works out CGST, SGST and IGST, when to use tax-inclusive prices, place of supply, B2B bills and reverse charge.
order: 2
lastUpdated: 2026-12-10
status: published
platforms: [android, web]
plans: [all]
related: [/docs/gst/gst-setup, /docs/gst/gst-reports, /docs/inventory/prices-and-tax]
keywords: [cgst, sgst, igst, tax, gst rate, place of supply, reverse charge, rcm, b2b, b2c]
---

If your business is GST-registered, Billket adds GST to every bill using each item's GST rate. This page explains how it decides the tax.

> [!NOTE]
> Billket does the arithmetic from the details you enter. It isn't tax advice. Check GST rates and rules with your tax adviser or the GST portal.

## CGST and SGST, or IGST

Billket compares your business's **State** with the bill's **Place of Supply (POS)**:

| Sale | Tax on the bill |
|---|---|
| Within your state | CGST and SGST, each half of the GST rate. For 18%: 9% CGST + 9% SGST. |
| To another state | IGST at the full rate. For 18%: 18% IGST. |

The place of supply comes from the customer's state, or the shipping address when you ship elsewhere. You can change it on the bill if it's different.

## Prices with or without GST

Each item's price can include GST or not (**Tax-incl.** on the item):

- **Price without GST:** Billket adds GST on top. ₹100 at 18% becomes ₹118.
- **Price including GST:** Billket takes the GST out of the price. ₹118 at 18% is ₹100 plus ₹18 GST.

See [Prices, units and tax](/docs/inventory/prices-and-tax).

## B2B and B2C bills

- A bill to a customer **with a GSTIN** is a business (B2B) sale. The customer's GSTIN appears on the bill and the bill is listed separately in GSTR-1.
- A bill to a customer **without a GSTIN**, or a walk-in customer, is a consumer (B2C) sale.

Add the customer's GSTIN to their party details before billing. See [Add customers and suppliers](/docs/parties/add-parties).

## Reverse charge

Turn on **Reverse Charge (RCM)** on a bill when the customer, not you, must pay the GST under section 9(3) or 9(4) of the CGST Act. The bill then states that tax is payable by the recipient.

## Bills without GST

If your business isn't GST-registered, turn off **GST registered** in your business details. Your bills then show no GST. Non-GST bills are available on every plan.

## HSN and SAC codes

Each item can carry an HSN code (goods) or SAC code (services). Billket prints it on the bill and groups sales by it in the HSN summary. See [GST reports](/docs/gst/gst-reports).
