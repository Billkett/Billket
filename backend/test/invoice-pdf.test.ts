import assert from 'node:assert/strict';
import { buildInvoicePdf, gstSplit, stateCodeOf, logoAttachment } from '../src/services/invoicePdf.js';
import { invoiceHtml } from '../src/services/subscriptionInvoice.js';

const invoice = {
  number: 'BLK/2026-27/00007', issuedAt: new Date('2026-12-16T10:00:00Z'), planName: 'Gold', baseInPaise: 84746, gstInPaise: 15254,
  totalInPaise: 100000, gstRatePercent: 18, customerName: 'A & B <Traders>', customerEmail: 'a@b.in', customerGstin: '32ABCDE1234F1Z5', paymentId: 'pay_1',
};
const seller = { name: 'Billket', gstin: '', address: '', email: 'contact@billket.com' };

// Same state: central + state GST, halves add up exactly. Different or unknown state: one integrated line.
assert.equal(stateCodeOf('32ABCDE1234F1Z5'), '32');
assert.deepEqual(gstSplit(15254, 18, '32AAAAA0000A1Z5', '32ABCDE1234F1Z5'), [{ label: 'CGST 9%', paise: 7627 }, { label: 'SGST 9%', paise: 7627 }]);
assert.deepEqual(gstSplit(101, 18, '32AAAAA0000A1Z5', '32ABCDE1234F1Z5').map((p) => p.paise), [50, 51]);
assert.deepEqual(gstSplit(15254, 18, '29AAAAA0000A1Z5', '32ABCDE1234F1Z5'), [{ label: 'IGST 18%', paise: 15254 }]);
assert.deepEqual(gstSplit(15254, 18, '', null), [{ label: 'IGST 18%', paise: 15254 }]);

// The PDF is a real one-page PDF, with or without buyer details and GSTINs.
const pdf = await buildInvoicePdf(invoice, seller, { address: 'Street 1', city: 'Kozhikode', state: 'Kerala', pinCode: '673001' });
assert.equal(pdf.subarray(0, 5).toString(), '%PDF-');
assert.ok(pdf.length > 5000);
assert.equal((await buildInvoicePdf({ ...invoice, customerGstin: null, customerEmail: null }, seller)).subarray(0, 5).toString(), '%PDF-');

// The email body names the invoice, shows the amount, and escapes customer text.
const html = invoiceHtml(invoice);
assert.match(html, /BLK\/2026-27\/00007/);
assert.match(html, /₹1,000\.00/);
assert.match(html, /A &amp; B &lt;Traders&gt;/);
assert.ok(!html.includes('<Traders>'));
// Plans are stored as "Gold Plan": the email must not say "Gold Plan plan".
assert.ok(!/Plan plan/i.test(invoiceHtml({ ...invoice, planName: 'Gold Plan' })));
assert.match(invoiceHtml({ ...invoice, planName: 'Gold Plan' }), /Billket Gold plan/);
assert.equal(logoAttachment().length, 1, 'the logo file ships with the server');
console.log('invoice-pdf tests passed');
