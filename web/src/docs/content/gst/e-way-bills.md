---
title: E-way bills
description: Generate e-way bills for goods you move, from the bill itself, with vehicle and transport details, and print the EWB-01 slip.
order: 5
lastUpdated: 2026-12-10
status: published
platforms: [android, web]
plans: [silver, gold, business_pro]
related: [/docs/gst/e-invoices, /docs/sales-documents/sales-orders-and-challans]
keywords: [e-way bill, eway bill, ewb, transport, vehicle, consignment, ewb-01]
---

An e-way bill is needed to move goods above a certain value. Billket can generate it from a bill.

| Plan | E-way bills a month |
|---|---|
| Free and Starter | Not included |
| Silver | 10 |
| Gold and Business Pro | Unlimited |

E-way bills are counted by the date they're generated.

## Before you begin

E-way bills use the same API access as e-invoices. Set up your **NIC Portal Credentials** first: see [E-invoices](/docs/gst/e-invoices#before-you-begin). On the e-way bill portal (ewaybillgst.gov.in), the API user must be registered for the same GSP.

## Generate an e-way bill

:::steps
1. Open the bill for the goods being moved.
2. Choose **E-Way Bill** in the app, or **Generate e-way bill** in **GST & compliance** on the web.
3. Enter the transport details: transporter, vehicle number, distance and mode of transport.
4. Generate it. The bill then shows the e-way bill number.
:::

Print the **EWB-01** slip to go with the goods.

## Rules to check

Whether you need an e-way bill depends on the value of the goods, where they're going and what they are. The GST rules decide this, not Billket. Check the current rules on the e-way bill portal or with your tax adviser.
