---
title: Import items and parties
description: Bring products, customers and suppliers into Billket from Excel or Google Sheets using a CSV file, and what each column should contain.
order: 6
lastUpdated: 2026-12-10
status: published
platforms: [android, web]
plans: [all]
related: [/docs/inventory/add-items, /docs/parties/add-parties, /docs/account/backup-and-export]
keywords: [import, csv, excel, spreadsheet, bulk, upload, migrate, tally]
---

If you already keep your items or customers in a spreadsheet, import them instead of typing each one.

## Prepare the file

1. Open your list in Excel or Google Sheets.
2. Keep one item or party per row, with a header row at the top.
3. Save it as CSV: **File → Download** (Google Sheets) or **File → Save as → CSV** (Excel).

The file must be under 5 MB. Split bigger lists into several files.

### Columns for items

Billket can read columns such as name, **Sale price**, **Purchase price**, **HSN / SAC**, GST rate, unit and **Opening stock**. Only the name is required.

### Columns for parties

Billket can read name, phone, GSTIN, address, **Party type** (customer or supplier), **Opening balance** and **Credit limit**. Only the name is required.

## Import

:::tabs
@tab Web app
1. Open **Import & backup** under **Manage**.
2. Under **Import from CSV**, drop the file or click to choose it.
3. Match your columns to Billket's fields. Billket guesses from the column names; check them and **choose which column holds the name**.
4. Check the preview, then import.
@tab Android app
Open **More → Bulk import** (under **Data & backup**), choose the file and follow the same steps.
:::

## After importing

- Check a few items or parties to make sure prices and balances came in correctly.
- Imported items and parties count towards your plan's limits, the same as ones you add by hand. See [Plans and limits](/docs/plans/plans-and-limits).

## Common problems

| Message | What to do |
|---|---|
| **Could not read that file.** | Save it again as CSV (not .xlsx) and try again. |
| **That file is over 5 MB.** | Split it into smaller sheets. |
| Wrong values in a column | Re-check the column matching before importing. |
