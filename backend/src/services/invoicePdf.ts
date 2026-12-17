import PDFDocument from 'pdfkit';
import { createRequire } from 'node:module';
import path from 'node:path';
import { existsSync } from 'node:fs';
import { fileURLToPath } from 'node:url';

/**
 * The tax invoice as a PDF (A4, one page), attached to the invoice email.
 * Text is Noto Sans from the @fontsource package (no system fonts needed). The rupee sign lives in a
 * separate "latin-ext" file, so amounts are drawn as the sign plus the digits.
 */

export type PdfSeller = { name: string; gstin: string; address: string; email: string };
export type PdfInvoice = {
  number: string; issuedAt: Date; planName: string; baseInPaise: number; gstInPaise: number; totalInPaise: number;
  gstRatePercent: number; customerName: string; customerEmail: string | null; customerGstin: string | null; paymentId: string | null;
};
export type PdfBuyer = { address?: string | null; city?: string | null; state?: string | null; pinCode?: string | null };

const BRAND = '#0b3fd9', INK = '#1b1f3b', MUTED = '#5b6178', LINE = '#e3e5f0', SOFT = '#f4f5fb';

const logoFile = path.join(path.dirname(fileURLToPath(import.meta.url)), '..', '..', 'public', 'billket-logo.png');

/** The Billket logo as an inline image for the email (shown through cid:billket-logo). Empty if the file is missing. */
export function logoAttachment() {
  return existsSync(logoFile) ? [{ filename: 'billket-logo.png', path: logoFile, cid: 'billket-logo', contentDisposition: 'inline' as const }] : [];
}

const fontDir = path.join(path.dirname(createRequire(import.meta.url).resolve('@fontsource/noto-sans/package.json')), 'files');
const font = (name: string) => path.join(fontDir, `noto-sans-${name}-normal.woff`);
const FONTS = { reg: font('latin-400'), semi: font('latin-600'), bold: font('latin-700'), sign: font('latin-ext-600') };

/** Two-digit GST state code at the start of a GSTIN, or null. */
export const stateCodeOf = (gstin?: string | null) => (gstin && /^\d{2}/.test(gstin.trim()) ? gstin.trim().slice(0, 2) : null);

/** Same state on both GSTINs: central + state GST. Otherwise (or if either is unknown): integrated GST. */
export function gstSplit(gstInPaise: number, ratePercent: number, sellerGstin?: string | null, buyerGstin?: string | null) {
  const a = stateCodeOf(sellerGstin), b = stateCodeOf(buyerGstin);
  if (a && b && a === b) {
    const half = Math.floor(gstInPaise / 2);
    return [
      { label: `CGST ${ratePercent / 2}%`, paise: half },
      { label: `SGST ${ratePercent / 2}%`, paise: gstInPaise - half },
    ];
  }
  return [{ label: `IGST ${ratePercent}%`, paise: gstInPaise }];
}

/** Plans are stored as "Gold Plan"; the invoice says "Billket Gold plan", so drop the trailing word. */
export const planLabel = (name: string) => name.replace(/\s+plan$/i, '').trim() || name;

export const plainAmount = (paise: number) => (paise / 100).toLocaleString('en-IN', { minimumFractionDigits: 2, maximumFractionDigits: 2 });
const dateLabel = (d: Date) => d.toLocaleDateString('en-IN', { day: 'numeric', month: 'long', year: 'numeric', timeZone: 'Asia/Kolkata' });

export function buildInvoicePdf(invoice: PdfInvoice, seller: PdfSeller, buyer: PdfBuyer = {}): Promise<Buffer> {
  return new Promise((resolve, reject) => {
    const doc = new PDFDocument({ size: 'A4', margin: 0, info: { Title: `Invoice ${invoice.number}`, Author: seller.name } });
    const chunks: Buffer[] = [];
    doc.on('data', (c: Buffer) => chunks.push(c));
    doc.on('end', () => resolve(Buffer.concat(chunks)));
    doc.on('error', reject);

    for (const [key, file] of Object.entries(FONTS)) doc.registerFont(key, file);
    const L = 48, R = 595.28 - 48, W = R - L;

    /** Right-aligned rupee amount ending at x. */
    const money = (paise: number, xRight: number, y: number, size: number, weight: 'reg' | 'semi' | 'bold' = 'reg', color = INK) => {
      const digits = plainAmount(paise);
      doc.font(weight).fontSize(size);
      const digitsWidth = doc.widthOfString(digits);
      doc.fillColor(color).text(digits, xRight - digitsWidth, y, { lineBreak: false });
      doc.font('sign').fontSize(size);
      const signWidth = doc.widthOfString('₹ ');
      doc.fillColor(color).text('₹', xRight - digitsWidth - signWidth, y, { lineBreak: false });
    };
    const label = (text: string, x: number, y: number, width?: number, align: 'left' | 'right' = 'left') =>
      doc.font('reg').fontSize(9).fillColor(MUTED).text(text, x, y, { width, align, lineBreak: false });
    const value = (text: string, x: number, y: number, opts: { size?: number; weight?: 'reg' | 'semi' | 'bold'; width?: number; color?: string } = {}) =>
      doc.font(opts.weight ?? 'reg').fontSize(opts.size ?? 9.5).fillColor(opts.color ?? INK).text(text, x, y, { width: opts.width, lineGap: 2 });

    // Top band
    doc.rect(0, 0, 595.28, 6).fill(BRAND);
    const hasLogo = existsSync(logoFile);
    if (hasLogo) doc.image(logoFile, L, 30, { height: 40 });
    doc.font('bold').fontSize(22).fillColor(BRAND).text('Billket', L + (hasLogo ? 50 : 0), 38, { lineBreak: false });
    doc.font('semi').fontSize(10).fillColor(MUTED).text('TAX INVOICE', L, 44, { width: W, align: 'right', lineBreak: false });

    // Title and invoice facts
    doc.font('bold').fontSize(20).fillColor(INK).text('Invoice', L, 100, { lineBreak: false });
    const facts: [string, string][] = [['Invoice number', invoice.number], ['Date of issue', dateLabel(invoice.issuedAt)], ['Status', 'Paid']];
    if (invoice.paymentId) facts.push(['Payment reference', invoice.paymentId]);
    let y = 128;
    for (const [k, v] of facts) { label(k, L, y); value(v, L + 105, y - 1, { weight: 'semi' }); y += 16; }

    // From / Bill to
    y += 18;
    const colB = L + W / 2 + 10;
    label('From', L, y); label('Bill to', colB, y);
    y += 16;
    const fromLines = [seller.name, seller.address, seller.email, seller.gstin ? `GSTIN ${seller.gstin}` : ''].filter(Boolean);
    const cityLine = [buyer.city, buyer.state, buyer.pinCode].filter(Boolean).join(', ');
    const toLines = [invoice.customerName, buyer.address ?? '', cityLine, invoice.customerEmail ?? '', invoice.customerGstin ? `GSTIN ${invoice.customerGstin}` : ''].filter(Boolean);
    const top = y;
    doc.font('reg').fontSize(9.5).fillColor(INK);
    fromLines.forEach((line, i) => { doc.font(i === 0 ? 'bold' : 'reg'); doc.text(line, L, i === 0 ? top : doc.y, { width: W / 2 - 20, lineGap: 2 }); });
    const fromEnd = doc.y;
    doc.y = top;
    toLines.forEach((line, i) => { doc.font(i === 0 ? 'bold' : 'reg'); doc.text(line, colB, i === 0 ? top : doc.y, { width: W / 2 - 10, lineGap: 2 }); });
    y = Math.max(fromEnd, doc.y) + 22;

    // Amount paid banner
    doc.roundedRect(L, y, W, 54, 6).fill(SOFT);
    doc.font('semi').fontSize(11).fillColor(INK).text('Amount paid', L + 18, y + 12, { lineBreak: false });
    label(`on ${dateLabel(invoice.issuedAt)}`, L + 18, y + 30);
    money(invoice.totalInPaise, R - 18, y + 15, 20, 'bold', BRAND);
    y += 54 + 28;

    // Items table
    const cDesc = L, cQty = L + 230, cUnit = R - 150, cTax = R - 80, cAmt = R;
    doc.font('reg').fontSize(9).fillColor(MUTED);
    doc.text('Description', cDesc, y, { lineBreak: false });
    doc.text('Qty', cQty, y, { width: 40, align: 'right', lineBreak: false });
    doc.text('Unit price', cUnit - 70, y, { width: 70, align: 'right', lineBreak: false });
    doc.text('Tax', cTax - 40, y, { width: 40, align: 'right', lineBreak: false });
    doc.text('Amount', cAmt - 70, y, { width: 70, align: 'right', lineBreak: false });
    y += 16;
    doc.moveTo(L, y).lineTo(R, y).lineWidth(1).strokeColor(INK).stroke();
    y += 10;
    const until = new Date(invoice.issuedAt); until.setUTCFullYear(until.getUTCFullYear() + 1); until.setUTCDate(until.getUTCDate() - 1);
    doc.font('semi').fontSize(10).fillColor(INK).text(`Billket ${planLabel(invoice.planName)} plan`, cDesc, y, { width: 270, lineBreak: false });
    doc.font('reg').fontSize(8.5).fillColor(MUTED).text(`${dateLabel(invoice.issuedAt)} to ${dateLabel(until)}`, cDesc, y + 15, { width: 270, lineBreak: false });
    doc.font('reg').fontSize(10).fillColor(INK).text('1', cQty, y, { width: 40, align: 'right', lineBreak: false });
    money(invoice.baseInPaise, cUnit, y, 10);
    doc.font('reg').fontSize(10).fillColor(INK).text(`${invoice.gstRatePercent}%`, cTax - 40, y, { width: 40, align: 'right', lineBreak: false });
    money(invoice.baseInPaise, cAmt, y, 10);
    y += 40;
    doc.moveTo(L, y).lineTo(R, y).lineWidth(0.5).strokeColor(LINE).stroke();
    y += 14;

    // Totals
    const tx = L + W * 0.52;
    const total = (name: string, paise: number, weight: 'reg' | 'bold' = 'reg', ruled = true) => {
      doc.font(weight === 'bold' ? 'bold' : 'reg').fontSize(9.5).fillColor(INK).text(name, tx, y, { lineBreak: false });
      money(paise, R, y, 9.5, weight);
      y += 18;
      if (ruled) { doc.moveTo(tx, y - 5).lineTo(R, y - 5).lineWidth(0.5).strokeColor(LINE).stroke(); }
    };
    total('Subtotal', invoice.baseInPaise);
    for (const part of gstSplit(invoice.gstInPaise, invoice.gstRatePercent, seller.gstin, invoice.customerGstin)) total(part.label, part.paise);
    total('Total', invoice.totalInPaise, 'bold');
    total('Amount paid', invoice.totalInPaise, 'bold', false);

    // Footer
    const fy = 842 - 70;
    doc.moveTo(L, fy).lineTo(R, fy).lineWidth(0.5).strokeColor(LINE).stroke();
    doc.font('reg').fontSize(8).fillColor(MUTED);
    doc.text(`${invoice.number}  ·  Rs ${plainAmount(invoice.totalInPaise)} paid`, L, fy + 10, { lineBreak: false });
    doc.text('Page 1 of 1', L, fy + 10, { width: W, align: 'right', lineBreak: false });
    doc.text(`This is a computer-generated invoice and does not need a signature. Questions? Write to ${seller.email}.`, L, fy + 24, { lineBreak: false });
    doc.end();
  });
}
