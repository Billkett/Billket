/**
 * Builds e-invoice and e-way bill requests from the server's own records (business, customer, bill
 * lines) instead of trusting what the phone sent. Older app versions fill gaps with made-up values
 * ("Commercial Premises", "City", HSN 84705000) and send no per-item tax, which the government
 * portal rejects or, worse, accepts as a false legal record. Here a value from the request is used
 * only when the server has none and it is not one of those defaults; anything still missing is
 * listed so the caller can refuse with a clear message instead of filing a guess.
 */
import { gstStateCodes, type EInvoiceGenerateInput, type EInvoiceItemInput, type EWayBillGenerateInput, type EWayBillItem } from './sandboxService.js';

/** Filler text older app versions send when a detail is missing. Never a real value. */
const FILLER_TEXT = new Set(['commercial premises', 'premises', 'city', 'commercial city', 'buyer', 'business entity', 'direct vendor']);
/** HSN codes older app versions send when a product has none. Only refused when the server has no HSN of its own. */
const FILLER_HSN = new Set(['84705000', '84713010', '999999']);

export type RecordBusiness = { name: string; gstin?: string | null; address?: string | null; city?: string | null; pinCode?: string | null; state?: string | null };
export type RecordCustomer = { name: string; gstin?: string | null; billingAddress?: string | null; shippingAddress?: string | null; city?: string | null; pin?: string | null; state?: string | null } | null;
export type RecordInvoice = { number: string; date: Date | string; customerName: string; taxable: number; tax: number; cgst: number; sgst: number; igst: number; cess: number; roundOff: number; total: number };
export type RecordItem = { name: string; hsn?: string | null; productHsn?: string | null; gstRate: number; quantity: number; price: number; discount: number; taxable: number; tax: number; unit?: string | null };

const text = (value: unknown) => (typeof value === 'string' ? value.trim() : value == null ? '' : String(value).trim());
const isFiller = (value: unknown) => FILLER_TEXT.has(text(value).toLowerCase());
/** The first value that is filled in and is not filler text. */
const pick = (...values: unknown[]) => values.map(text).find(value => value !== '' && !isFiller(value)) ?? '';
/** A valid Indian PIN code (6 digits, not starting with 0), or ''. */
export const pin6 = (value: unknown) => {
  const digits = text(value).replace(/\s/g, '');
  return /^[1-9][0-9]{5}$/.test(digits) ? digits : '';
};
const GSTIN = /^[0-9]{2}[A-Z]{5}[0-9]{4}[A-Z][1-9A-Z]Z[0-9A-Z]$/;
export const validGstin = (value: unknown) => GSTIN.test(text(value).toUpperCase());
/** A 4, 6 or 8 digit HSN/SAC code, or ''. */
const hsnCode = (value: unknown) => {
  const digits = text(value).replace(/\s/g, '');
  return /^([0-9]{4}|[0-9]{6}|[0-9]{8})$/.test(digits) ? digits : '';
};
const isoDate = (value: Date | string) => {
  if (value instanceof Date) {
    // Bills are dated in India: take the India calendar day, not the UTC one.
    const india = new Date(value.getTime() + 330 * 60_000);
    return india.toISOString().slice(0, 10);
  }
  return text(value).slice(0, 10);
};

/** A 2-digit GST state code from a code, a state name or a GSTIN; '' when unknown. */
export function stateCode(...values: unknown[]): string {
  for (const raw of values) {
    const value = text(raw);
    if (!value) continue;
    if (/^[0-9]{2}$/.test(value) && gstStateCodes[value]) return value;
    if (validGstin(value)) return value.slice(0, 2);
    const byName = Object.entries(gstStateCodes).find(([, name]) => name.toLowerCase() === value.toLowerCase());
    if (byName) return byName[0];
  }
  return '';
}

/**
 * Splits each line's tax into CGST+SGST or IGST, then nudges the last line so the line totals equal
 * the bill's own CGST, SGST and IGST exactly (the portal checks that they add up).
 */
export function splitLineTax(items: RecordItem[], bill: Pick<RecordInvoice, 'cgst' | 'sgst' | 'igst'>, interState: boolean) {
  const lines = items.map(item => {
    const tax = Math.round(item.tax || 0);
    if (interState) return { igst: tax, cgst: 0, sgst: 0 };
    const cgst = Math.floor(tax / 2);
    return { igst: 0, cgst, sgst: tax - cgst };
  });
  if (lines.length > 0) {
    const sum = (key: 'cgst' | 'sgst' | 'igst') => lines.reduce((total, line) => total + line[key], 0);
    const last = lines[lines.length - 1];
    for (const key of ['cgst', 'sgst', 'igst'] as const) {
      const target = Math.round(bill[key] || 0);
      const diff = target - sum(key);
      // Only small rounding differences are nudged; a big gap means the lines and the bill disagree.
      if (diff !== 0 && Math.abs(diff) <= lines.length) last[key] = Math.max(0, last[key] + diff);
    }
  }
  return lines;
}

/** What must still be filled in before a filing, worded for the shop owner. */
export type Missing = string[];

export function buildEInvoiceInput(input: {
  payload: Partial<EInvoiceGenerateInput> & Record<string, unknown>;
  business: RecordBusiness;
  customer: RecordCustomer;
  invoice: RecordInvoice;
  items: RecordItem[];
}): { request: EInvoiceGenerateInput; missing: Missing } {
  const { payload, business, customer, invoice } = input;
  const missing: Missing = [];

  const sellerGstin = pick(business.gstin, payload.sellerGstin).toUpperCase();
  const buyerGstin = pick(customer?.gstin, payload.buyerGstin).toUpperCase();
  if (!validGstin(sellerGstin)) missing.push("your business's GSTIN");
  if (!validGstin(buyerGstin)) missing.push("the customer's GSTIN (e-invoices are only for registered buyers)");

  const sellerState = stateCode(sellerGstin, business.state, payload.sellerStateCode);
  const buyerState = stateCode(buyerGstin, customer?.state, payload.buyerStateCode);
  const placeOfSupply = stateCode(payload.placeOfSupply, buyerState);

  const sellerAddress = pick(business.address, payload.sellerAddress);
  const sellerCity = pick(business.city, payload.sellerCity);
  const sellerPin = pin6(business.pinCode) || pin6(payload.sellerPincode);
  const buyerAddress = pick(customer?.billingAddress, customer?.shippingAddress, payload.buyerAddress);
  const buyerCity = pick(customer?.city, payload.buyerCity);
  const buyerPin = pin6(customer?.pin) || pin6(payload.buyerPincode);
  if (sellerAddress.length < 3) missing.push("your business's address");
  if (sellerCity.length < 3) missing.push("your business's city");
  if (!sellerPin) missing.push("your business's PIN code");
  if (buyerAddress.length < 3) missing.push("the customer's address");
  if (buyerCity.length < 3) missing.push("the customer's city");
  if (!buyerPin) missing.push("the customer's PIN code");

  // Prefer the server's bill lines; fall back to the request only when the bill has none on the server.
  const fromRecords = input.items.length > 0;
  const rawItems: RecordItem[] = fromRecords ? input.items : (Array.isArray(payload.items) ? payload.items : []).map(item => ({
    name: text(item.productName),
    hsn: FILLER_HSN.has(text(item.hsn)) ? '' : text(item.hsn),
    gstRate: Number(item.gstRate) || 0,
    quantity: Number(item.quantity) || 0,
    price: Number(item.unitPrice) || 0,
    discount: Number(item.discount) || 0,
    taxable: Number(item.taxableAmount) || 0,
    tax: Math.round(((Number(item.taxableAmount) || 0) * (Number(item.gstRate) || 0)) / 100),
    unit: text(item.unit),
  }));
  if (rawItems.length === 0) missing.push('at least one item on the bill');

  const interState = invoice.igst > 0 || (!!sellerState && !!placeOfSupply && sellerState !== placeOfSupply);
  const taxes = splitLineTax(rawItems, invoice, interState);
  const items: EInvoiceItemInput[] = rawItems.map((item, index) => {
    const hsn = hsnCode(item.hsn) || hsnCode(item.productHsn);
    if (!hsn) missing.push(`a 4, 6 or 8 digit HSN/SAC code for "${item.name || `item ${index + 1}`}"`);
    const gross = Math.round(item.price * item.quantity);
    return {
      itemNo: index + 1,
      productName: item.name || `Item ${index + 1}`,
      hsn,
      quantity: item.quantity,
      unit: text(item.unit) || undefined,
      unitPrice: item.price,
      grossAmount: gross,
      discount: Math.max(0, Math.round(item.discount || 0)),
      taxableAmount: Math.round(item.taxable),
      gstRate: item.gstRate,
      cgstAmount: taxes[index].cgst,
      sgstAmount: taxes[index].sgst,
      igstAmount: taxes[index].igst,
      cessAmount: 0,
      totalItemValue: Math.round(item.taxable) + taxes[index].cgst + taxes[index].sgst + taxes[index].igst,
    };
  });

  const sum = (key: keyof EInvoiceItemInput) => items.reduce((total, item) => total + (Number(item[key]) || 0), 0);
  const assessable = sum('taxableAmount');
  const cgst = sum('cgstAmount'), sgst = sum('sgstAmount'), igst = sum('igstAmount');
  const cess = Math.round(invoice.cess || 0);
  const roundOff = Math.round(invoice.roundOff || 0);
  const total = Math.round(invoice.total || 0);
  // Bill-level charges or discounts that are not on any line: the portal needs them to make the total add up.
  const gap = total - (assessable + cgst + sgst + igst + cess + roundOff);

  return {
    missing: [...new Set(missing)],
    request: {
      invoiceNumber: invoice.number,
      invoiceDate: isoDate(invoice.date),
      supplyType: (payload.supplyType as EInvoiceGenerateInput['supplyType']) || 'B2B',
      reverseCharge: payload.reverseCharge === true,
      sellerGstin,
      sellerLegalName: pick(business.name, payload.sellerLegalName),
      sellerTradeName: pick(payload.sellerTradeName, business.name),
      sellerAddress,
      sellerCity,
      sellerStateCode: sellerState,
      sellerPincode: sellerPin,
      buyerGstin,
      buyerLegalName: pick(customer?.name, invoice.customerName, payload.buyerLegalName),
      buyerTradeName: pick(payload.buyerTradeName, customer?.name, invoice.customerName),
      buyerAddress,
      buyerCity,
      buyerStateCode: buyerState,
      buyerPincode: buyerPin,
      placeOfSupply,
      items,
      taxableAmount: assessable,
      cgstAmount: cgst,
      sgstAmount: sgst,
      igstAmount: igst,
      cessAmount: cess,
      roundOff,
      otherCharges: gap > 0 ? gap : 0,
      invoiceDiscount: gap < 0 ? -gap : 0,
      totalInvoiceValue: total,
    },
  };
}

/**
 * Fills an e-way bill request's addresses and goods lines from the server's records. Transport
 * details (vehicle, distance, mode) still come from the request: only the person filing knows them.
 */
export function fillEWayBillInput(input: {
  payload: EWayBillGenerateInput & Record<string, unknown>;
  business: RecordBusiness;
  customer: RecordCustomer;
  invoice: RecordInvoice;
  items: RecordItem[];
}): { request: EWayBillGenerateInput; missing: Missing } {
  const { payload, business, customer, invoice } = input;
  const missing: Missing = [];
  const fromGstin = pick(business.gstin, payload.fromGstin).toUpperCase();
  if (!validGstin(fromGstin)) missing.push("your business's GSTIN");
  const rawTo = pick(customer?.gstin, payload.toGstin).toUpperCase();
  const toGstin = validGstin(rawTo) ? rawTo : 'URP';

  const fromAddress = pick(business.address, payload.fromAddress);
  const fromCity = pick(business.city, payload.fromCity);
  const fromPincode = pin6(business.pinCode) || pin6(payload.fromPincode);
  const toAddress = pick(customer?.shippingAddress, customer?.billingAddress, payload.toAddress);
  const toCity = pick(customer?.city, payload.toCity);
  const toPincode = pin6(payload.toPincode) || pin6(customer?.pin);
  if (fromAddress.length < 3) missing.push("your business's address");
  if (fromCity.length < 3) missing.push("your business's city");
  if (!fromPincode) missing.push("your business's PIN code");
  if (toAddress.length < 3) missing.push("the delivery address");
  if (toCity.length < 3) missing.push("the delivery city");
  if (!toPincode) missing.push("the delivery PIN code");

  const fromStateCode = stateCode(fromGstin, business.state, payload.fromStateCode);
  const toStateCode = stateCode(toGstin !== 'URP' ? toGstin : '', payload.toStateCode, customer?.state, fromStateCode);

  const goods: EWayBillItem[] = input.items.length > 0
    ? input.items.map(item => ({ productName: item.name, hsn: hsnCode(item.hsn) || hsnCode(item.productHsn), quantity: item.quantity, unit: item.unit ?? null, taxableAmount: Math.round(item.taxable), gstRate: item.gstRate }))
    : (payload.items ?? []).map(item => ({ ...item, hsn: FILLER_HSN.has(text(item.hsn)) ? '' : hsnCode(item.hsn) }));
  if (goods.length === 0) missing.push('at least one item on the bill');
  goods.forEach((item, index) => { if (!hsnCode(item.hsn)) missing.push(`a 4, 6 or 8 digit HSN code for "${item.productName || `item ${index + 1}`}"`); });

  return {
    missing: [...new Set(missing)],
    request: {
      ...payload,
      invoiceNumber: invoice.number,
      invoiceDate: isoDate(invoice.date),
      fromGstin,
      fromTradeName: pick(business.name, payload.fromTradeName),
      fromAddress,
      fromCity,
      fromPincode,
      fromStateCode,
      toGstin,
      toTradeName: pick(customer?.name, invoice.customerName, payload.toTradeName),
      toAddress,
      toCity,
      toPincode,
      toStateCode,
      totalValue: Math.round(invoice.taxable),
      cgstValue: Math.round(invoice.cgst),
      sgstValue: Math.round(invoice.sgst),
      igstValue: Math.round(invoice.igst),
      cessValue: Math.round(invoice.cess),
      totInvValue: Math.round(invoice.total),
      items: goods,
    },
  };
}

/** One readable sentence for the shop owner. */
export function missingMessage(kind: 'e-invoice' | 'e-way bill', missing: Missing) {
  return `Add ${missing.join(', ')} before generating the ${kind}. Nothing was sent to the GST portal.`;
}
