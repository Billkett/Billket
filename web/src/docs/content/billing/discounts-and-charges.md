---
title: Discounts and extra charges
description: Give a discount on an item or on the whole bill, and add delivery, packing or TCS charges, and see how each affects GST.
order: 3
lastUpdated: 2026-12-10
status: published
platforms: [android, web]
plans: [all]
related: [/docs/billing/create-invoice, /docs/billing/gst-on-bills]
keywords: [discount, percentage, charge, tcs, delivery charge, packing, round off]
---

Billket supports discounts on single items and on the whole bill, and extra charges such as delivery or TCS. Discounts are available on every plan.

## Discount on one item

On the bill, open the item line and enter a discount, as a percentage or an amount. GST is worked out on the price after the discount.

Example: 2 items at ₹500 with 10% off, at 18% GST:

| | Amount |
|---|---|
| Price × quantity | ₹1,000.00 |
| Discount 10% | −₹100.00 |
| Taxable value | ₹900.00 |
| GST 18% | ₹162.00 |
| Line total | ₹1,062.00 |

## Discount on the whole bill

Use **Invoice discount** for a discount on everything, for example to round a bill down for a regular customer. It's applied after line discounts.

## Extra charges and TCS

Use **Add Charge / TCS** to add a delivery, packing or other charge, or tax collected at source (TCS, section 206C). Charges appear as separate lines on the bill and are included in the total.

> [!NOTE]
> Whether TCS applies to a sale depends on the law and your turnover. Billket adds it only when you add it.

## Different price lists

From the Starter plan upwards, an item can have a retail price, a wholesale price and a minimum selling price. Pick the right one while billing instead of discounting every line. See [Prices, units and tax](/docs/inventory/prices-and-tax).
