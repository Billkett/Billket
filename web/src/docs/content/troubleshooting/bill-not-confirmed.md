---
title: A bill says "not confirmed"
description: What to do when a bill or payment was being saved as the connection dropped, how Billket checks whether it was saved, and how to avoid a duplicate.
order: 2
lastUpdated: 2026-12-10
status: published
platforms: [android, web]
plans: [all]
related: [/docs/getting-started/how-billket-works, /docs/troubleshooting/connection-problems, /docs/billing/invoice-numbering]
keywords: [not confirmed, not saved, duplicate bill, double bill, saving, slow, timeout, uncertain]
---

## The problem

You saved a bill, payment or other record, and Billket says it's **not confirmed yet**, or that it is checking whether it reached the server.

## Why it happens

The connection dropped, or was very slow, while saving. Billket can't yet tell whether the server received the record. It may have arrived, with only the reply lost on the way back.

## What Billket does

- It asks the server whether the record was saved, using the record's one-time reference.
- If it was saved, Billket shows it as saved, with its bill number.
- If it wasn't, Billket tells you it was **not saved**, and you can save it again.
- If a copy of the same record arrives twice, the server keeps only one.

## What to do

:::steps
1. Wait. Don't close Billket or press save again.
2. If you're offline, reconnect. Billket finishes checking once the connection is back.
3. When the result shows:
   - **Saved** — nothing more to do;
   - **Not saved** — save it again.
4. Unsure? Open your bill list (or payments list) and look for it before entering anything again.
:::

## Don't

> [!WARNING]
> Don't make the same bill again while Billket is checking. If both reach the server you'll have two bills, two numbers and the stock taken twice. If that happens, cancel the extra one. See [Edit or cancel a bill](/docs/billing/edit-and-cancel).

## Contact support

If a record stays "not confirmed" for more than an hour while you're online, contact support with the time you saved it and what it was for.

{{support-contact}}
