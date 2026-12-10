---
title: Edit or cancel a bill
description: Change a saved bill, cancel one that shouldn't count, and handle money already paid on a cancelled bill, with the record GST rules expect.
order: 7
lastUpdated: 2026-12-10
status: published
platforms: [android, web]
plans: [all]
related: [/docs/billing/sales-returns, /docs/team/activity-and-recycle-bin, /docs/billing/invoice-numbering]
keywords: [edit invoice, change bill, cancel invoice, void, delete bill, mistake, wrong bill]
---

Mistakes happen. Billket lets you correct a bill or cancel it, while keeping a record of what changed.

## Edit a bill

:::tabs
@tab Android app
Open the bill and tap **Edit Invoice**. Make your changes and save.
@tab Web app
Open the bill in **Sales & invoices** and choose **Edit invoice**. Make your changes and choose **Update**.
:::

When you save the change, Billket adjusts stock and the customer's balance by the difference. Each change is recorded in the activity log, with who made it and when.

### Who can edit

- The owner, and staff with **Edit sales bills**, can edit bills.
- A **Cashier** can change a bill only within 15 minutes of making it.

See [Staff and roles](/docs/team/staff-and-roles).

## Cancel a bill

Cancel a bill when the sale didn't happen or was entered by mistake.

:::steps
1. Open the bill.
2. Choose **Cancel Invoice** (app) or cancel from the bill's menu (web).
3. Confirm the cancellation.
:::

What happens:

- the bill stays in your records, marked **Cancelled**, with its number;
- the stock sold on it is added back;
- it no longer counts in your sales, balances or GST figures.

> [!IMPORTANT]
> Billket cancels bills rather than deleting them, because GST rules expect every issued invoice number to stay on record. Cancellation can't be undone. If you need the bill again, make a new one.

## Money already paid on a cancelled bill

If the customer had paid something, Billket asks what to do with the money:

- **Keep as customer advance:** the money stays in your cash or bank and is used against their next bills.
- **Refund to customer:** records money paid back out of your cash or bank.

## Returns are different

If the customer returned only some goods, don't cancel the bill. Record a sales return (credit note) instead. See [Sales returns](/docs/billing/sales-returns).

## Who can cancel

The owner, and staff with **Cancel / delete bills**, can cancel bills.
