/**
 * One-off: give staff added before staff sign-in existed their sign-in
 * record, from the sync history. Idempotent. Usage (inside the api container):
 *   node --import tsx src/scripts/backfill-staff-accounts.ts
 */
import { backfillStaffAccounts } from '../services/sync.js';
import { prisma } from '../services/db.js';

const before = await (prisma as any).staffAccount.count();
const result = await backfillStaffAccounts();
const after = await (prisma as any).staffAccount.count();
const active = await (prisma as any).staffAccount.count({ where: { isActive: true } });
console.log(JSON.stringify({ ...result, staffAccountsBefore: before, staffAccountsAfter: after, activeAfter: active }));
await prisma.$disconnect();
