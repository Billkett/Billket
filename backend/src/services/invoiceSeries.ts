import { prisma } from './db.js';

/** Series code for the n-th phone of a business: "" (first), B, C, ... Z, BA, BB, ... */
export function seriesCodeFor(index: number): string {
  if (index <= 0) return '';
  const letters = 'BCDEFGHJKLMNPQRSTUVWXYZ'; // no A/I/O: never confused with 4/1/0
  let n = index - 1;
  let code = '';
  do {
    code = letters[n % letters.length] + code;
    n = Math.floor(n / letters.length) - 1;
  } while (n >= 0);
  return code;
}

/**
 * The invoice series of one phone. The same phone always gets the same code;
 * a new phone gets the next free one. Safe when two phones ask at once.
 */
export async function assignInvoiceSeries(businessId: string, deviceId: string, db: any = prisma): Promise<string> {
  const existing = await db.invoiceSeries.findUnique({
    where: { businessId_deviceId: { businessId, deviceId } },
  });
  if (existing) return existing.code;
  for (let attempt = 0; attempt < 8; attempt++) {
    const taken = new Set<string>(
      (await db.invoiceSeries.findMany({ where: { businessId }, select: { code: true } })).map((r: any) => r.code),
    );
    let i = 0;
    while (taken.has(seriesCodeFor(i))) i++;
    try {
      const row = await db.invoiceSeries.create({ data: { businessId, deviceId, code: seriesCodeFor(i) } });
      return row.code;
    } catch {
      // Another phone took this code (or this phone's own request raced): look again.
      const again = await db.invoiceSeries.findUnique({
        where: { businessId_deviceId: { businessId, deviceId } },
      });
      if (again) return again.code;
    }
  }
  throw new Error('Could not assign an invoice series');
}
