---
title: Bill numbers
description: How Billket numbers your bills, why a number is never used twice even on several phones, why gaps can appear, and when to type a number yourself.
order: 4
lastUpdated: 2026-12-10
status: published
platforms: [android, web]
plans: [all]
related: [/docs/getting-started/business-setup, /docs/team/several-phones, /docs/billing/edit-and-cancel]
keywords: [invoice number, series, prefix, duplicate number, sequence, gap, custom number]
---

Every sales bill gets a number such as `INV-0015`. GST rules ask that invoice numbers in a financial year are unique and in order, and Billket is built around that.

## How numbers are given

- The number is given by Billket's server when the bill is saved, not by your phone.
- It is the next number after your last bill: `INV-0014`, then `INV-0015`.
- The letters at the start are your **Invoice prefix**, set in your business details.

Because the server hands out numbers one at a time, two phones (or a phone and the web app) billing at the same moment always get different numbers.

## Bills saved once, even on a bad connection

If the connection drops just as you save, the app may send the same bill again. Billket recognises it as the same bill and keeps one copy with one number. It doesn't use up a second number.

## Why you might see a gap

A number can be skipped if a save is interrupted after the number was handed out, for example if the app is closed in the middle of saving. The skipped number is never used for another bill. A gap like this is normal with server-given numbers. Keep a note if your accountant asks about it.

## Typing a number yourself

On the app, tap the bill number on the bill screen (**Edit Invoice Number**) to enter a custom number, for example when moving over from paper bills. On the web, change **Invoice number** before saving. Billket refuses a number that's already used in your business.

> [!IMPORTANT]
> Custom numbers can break the order of your series. Use them only when you have a reason, and keep the same prefix.

## Older bills ending in "-2"

Before server-given numbers, two phones could pick the same number, and Billket added `-2` to keep them apart (for example `INV-0012-2`). Those bills keep their numbers, because an issued GST invoice number must not be changed. New bills don't get these endings.

## Cancelled bills keep their number

Cancelling a bill doesn't free its number. The cancelled bill stays in your records with its number, as GST rules expect. See [Edit or cancel a bill](/docs/billing/edit-and-cancel).
