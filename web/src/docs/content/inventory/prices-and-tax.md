---
title: Prices, units and tax
description: Set sale, purchase, MRP, wholesale and minimum prices, choose units, and decide whether a price includes GST.
order: 2
lastUpdated: 2026-12-10
status: published
platforms: [android, web]
plans: [all]
related: [/docs/inventory/add-items, /docs/billing/gst-on-bills, /docs/billing/discounts-and-charges]
keywords: [price, wholesale, retail, mrp, minimum price, unit, gst rate, hsn, tax inclusive]
---

Each item has prices, a unit and a GST rate. Getting these right makes billing quick and your GST correct.

## Prices

| Price | Use |
|---|---|
| **Sale price** | The default price on bills. Every plan. |
| **Purchase price** | Your cost, used for profit figures. Every plan. |
| **MRP** | The printed maximum retail price. |
| **Retail price** and **Wholesale price** | Two price lists to pick from while billing. Starter and above. |
| **Min. selling price** | The lowest price staff should sell at. Starter and above. |

You can still change the price on a bill line while billing.

## Price with or without GST

Tick **Tax-incl.** if the price you enter already includes GST:

| Sale price | Tax-incl. | GST 18% | Customer pays |
|---|---|---|---|
| ₹100 | Off | ₹18 added | ₹118 |
| ₹118 | On | ₹18 inside | ₹118 |

Shops that sell at fixed prices to consumers often use prices that include GST. Wholesalers often use prices without it.

## GST rate and HSN code

Choose the item's GST rate (0%, 5%, 12%, 18% or 28%). Enter its HSN code (goods) or SAC code (services). Billket prints the code on bills and uses it for the HSN summary in your GST reports.

> [!NOTE]
> Billket doesn't decide which GST rate applies to your goods. Check the rate and HSN code with your tax adviser.

## Units

Pick the unit you sell in. Billket uses the standard GST unit codes (UQC), such as PCS (pieces), NOS (numbers), KGS (kilograms), LTR (litres), MTR (metres), BOX and DOZ (dozens). Quantities can have decimals, for example 1.5 KGS.

## Changing prices after a purchase

When you record a purchase at a new cost, Billket can show a **New Stock Price & Expiry Review** so you can update the item's prices. See [Record a purchase](/docs/purchases/record-purchase).
