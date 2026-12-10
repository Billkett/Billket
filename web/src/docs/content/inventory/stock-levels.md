---
title: How stock is counted
description: How bills, purchases, returns and cancellations change your stock automatically, and how to add, remove or correct stock by hand.
order: 3
lastUpdated: 2026-12-10
status: published
platforms: [android, web]
plans: [all]
related: [/docs/inventory/stock-alerts, /docs/reports/stock-and-party-reports, /docs/troubleshooting/numbers-dont-match]
keywords: [stock, quantity, inventory, adjust stock, stocktake, opening stock, negative stock]
---

Billket keeps a running count of every item. Most changes happen on their own when you bill or buy.

## What changes stock

| You record | Stock |
|---|---|
| A sales bill | Goes down by the quantity sold. |
| A purchase bill | Goes up by the quantity bought. |
| A sales return (credit note) | Goes back up. |
| A purchase return (debit note) | Goes down. |
| Cancelling a bill | Is put back as if the bill never happened. |
| Editing a bill | Changes by the difference only. |
| A purchase order | Doesn't change until you convert it into a purchase. |
| A quotation or sales order | Doesn't change. |

Billket's server applies each change once, so stock stays right even when several phones bill at the same time.

## Add or remove stock by hand

Use this for an opening count, damaged goods or a stocktake.

:::tabs
@tab Android app
Open the item, edit it and use **Add to stock (+ units)** for new stock. For goods you bought from a supplier, record a [purchase](/docs/purchases/record-purchase) instead, so your costs and supplier balance are right.
@tab Web app
Open the item in **Products & inventory** and choose **Adjust stock**. Then choose:
- **Add stock** — for stock received;
- **Reduce stock** — for damage, loss or correction;
- **Set count** — to set the exact quantity after a stocktake.
:::

## Stock below zero

Billket lets you sell more than you have in stock, so a sale isn't blocked when you forgot to record a purchase. The item then shows negative stock and appears under **Stock below zero** in alerts. Record the missing purchase to correct it.

## Basic and advanced stock

Free and Starter include basic stock tracking: quantities going up and down. Silver and above add low-stock alerts, barcode scanning and the stock tools in [Stock alerts and expiry](/docs/inventory/stock-alerts).

## See your stock

The **Items** tab (app) or **Products & inventory** (web) shows current stock for every item. For values and totals, see the [Stock Summary report](/docs/reports/stock-and-party-reports).
