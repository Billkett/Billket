---
title: Payments on bills
description: Record full, part or later payments against a bill, choose the payment mode, add a UPI QR to bills, and track what customers owe.
order: 5
lastUpdated: 2026-12-10
status: published
platforms: [android, web]
plans: [all]
related: [/docs/money/record-payments, /docs/parties/balances-and-statements, /docs/parties/payment-reminders]
keywords: [paid, unpaid, partial payment, credit sale, balance due, upi, qr code, mark paid, due date]
---

A bill can be paid in full when you make it, in parts, or later. Billket keeps each bill's status and each customer's balance up to date.

## Bill status

| Status | Meaning |
|---|---|
| **Paid** | The full amount has been received. |
| **Partially paid** | Some money has been received; the rest is the **Balance due**. |
| **Unpaid** | Nothing received yet. The bill counts towards the customer's balance. |
| **Cancelled** | The bill was cancelled and no longer counts. |

## Payment when you make the bill

Enter the **Amount paid now** (app) or **Amount received (₹)** (web) and the mode. If it's less than the total, the rest stays on the customer's balance.

## Payment later

:::tabs
@tab Android app
Open the bill and tap **Mark Paid** for the full balance, or record a **Payment In** from the customer for part of it.
@tab Web app
Open **Payments & expenses**, choose **Record payment in**, pick the customer and choose the bills it pays under **Settle bills**. Then **Save payment**.
:::

See [Record payments](/docs/money/record-payments).

## Payment modes

Billket records **Cash**, **UPI**, **Card**, **Bank transfer**, **Cheque**, **Credit** and **Other**. Cash payments go to your cash balance; the others go to the bank account you choose, if you use [Cash and bank](/docs/money/cash-and-bank).

## UPI QR code on bills

Add your UPI ID in your business or bill design settings. Billket then prints a UPI QR code on bills so customers can scan and pay. On the app, an open bill also has **UPI Payment QR** and **Open UPI App**.

Billket doesn't take payments for you or see whether a UPI payment arrived. Check your UPI app, then record the payment in Billket.

## Due dates and overdue bills

A customer's **payment terms** (for example 15 or 30 days) set each bill's due date. Bills past their due date show as overdue on Home and in alerts. See [Payment reminders](/docs/parties/payment-reminders).
