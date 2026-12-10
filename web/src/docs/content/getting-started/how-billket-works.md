---
title: How Billket works online
description: Why Billket needs an internet connection, what you see when the connection drops, and how Billket makes sure a bill is never saved twice.
order: 6
lastUpdated: 2026-12-10
status: published
platforms: [android, web]
plans: [all]
related: [/docs/troubleshooting/connection-problems, /docs/troubleshooting/bill-not-confirmed, /docs/team/several-phones]
keywords: [internet, online, offline, connection, network, sync, cloud, wifi, data]
---

Billket keeps your business records on its servers. Every bill, payment, stock change and customer is saved there the moment you save it. This page explains what that means day to day.

## Why Billket needs the internet

Because the server holds the one true copy of your records:

- every phone and the web app show the same bills, stock and balances;
- bill numbers are handed out by the server, so two phones can never use the same number;
- if a phone is lost or broken, your records are still there when you sign in on another one.

The other side is that **Billket needs a working internet connection to save anything**. Without one you can't make bills, record payments or change stock.

> [!IMPORTANT]
> Billket doesn't keep unsaved bills to send later. If something wasn't saved, it tells you so, and nothing is sent in the background afterwards.

## When your connection drops

Billket tells you which problem it is:

| What you see | What it means | What to do |
|---|---|---|
| **No internet connection** | Your phone or computer isn't connected to any network. | Turn on mobile data or Wi-Fi. |
| **Can't reach Billket** | You're connected, but Billket's server doesn't answer. Wi-Fi without internet, or a problem on Billket's side, can cause this. | Try another network. If other websites work, wait a few minutes and tap **Try again**. |

While the connection is down, Billket blocks saving so you can't make a bill that isn't really saved. Anything you had typed stays on the screen; it is **not saved** until you save it again after the connection is back.

When the connection returns, Billket reloads your figures from the server.

## If the connection drops while you save

Sometimes a bill reaches the server, but the reply doesn't come back to your phone. Billket handles this safely:

- each bill carries a one-time reference, so if the same bill arrives twice the server keeps only one;
- the app checks with the server whether the bill was saved before it tells you anything;
- while it checks, it shows that the bill is **not confirmed yet** and asks you not to enter it again.

Read [A bill says "not confirmed"](/docs/troubleshooting/bill-not-confirmed) for what to do.

> [!WARNING]
> Never make the same bill again while Billket says it is checking. Wait for the result, or check the bill list first.

## Tips for patchy connections

- Keep mobile data on as a backup when you rely on shop Wi-Fi.
- If a save is slow, let it finish rather than pressing save again.
- Look for the bill in your bill list before you re-enter anything.
