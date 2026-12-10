---
title: Barcodes and scanners
description: Scan barcodes with the phone camera or a hardware scanner to add items to bills quickly, and give items your own barcode values.
order: 5
lastUpdated: 2026-12-10
status: published
platforms: [android, web]
plans: [silver, gold, business_pro]
related: [/docs/billing/create-invoice, /docs/inventory/add-items]
keywords: [barcode, scanner, scan, ean, upc, qr, pos, hardware scanner]
---

From the Silver plan, you can add items to a bill by scanning their barcode.

## Give items a barcode

Open an item and enter its **Barcode value**: the number printed under the barcode on the pack. You can also scan it into the field. Billket treats the usual retail barcode types (EAN-13 and UPC-A) as the same number, so a product scans correctly either way.

## Scan with the phone camera

:::steps
1. Start a bill with the **Sale** button.
2. Tap **Scan Barcode**.
3. Point the camera at the barcode. The item is added to the bill.
4. Scan the next item. Scanning the same item again adds one more.
:::

If a barcode isn't found, Billket tells you so you can add the item.

## Use a hardware scanner

You can connect a USB or Bluetooth barcode scanner to the phone. Set it up in **More → POS Hardware & Scanners** (under **GST & billing**). Scans then go into the screen that's open, such as the bill.

On the web app, a scanner that types like a keyboard works in the product search on the new-sale screen: scan a code and the product is added.

## Tips

- Keep barcode values unique. Two items with the same barcode can't be told apart.
- For loose goods without a barcode, use a short **Item code** you can type quickly instead.
