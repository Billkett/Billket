import { PrismaClient } from '@prisma/client';

const isTestEnvironment = process.env.NODE_ENV === 'test';
const testDatabaseUrl = process.env.TEST_DATABASE_URL;

if (isTestEnvironment) {
  if (
    !testDatabaseUrl ||
    !(
      testDatabaseUrl.startsWith('file:/tmp/') ||
      testDatabaseUrl === 'postgresql://billket_test@postgres-test:5432/billket_payment_test?schema=public'
    )
  ) {
    throw new Error(
      'TEST SAFETY: Set TEST_DATABASE_URL to an isolated SQLite database before running tests.'
    );
  }
}

export const prisma = isTestEnvironment
  ? new PrismaClient({
      datasources: { db: { url: testDatabaseUrl! } },
    })
  : new PrismaClient({ datasources: { db: { url: withPoolSettings(process.env.DATABASE_URL) } } });

/**
 * Connection pool for production. Prisma's default is only (CPUs x 2 + 1)
 * connections (5 on this server), which the load test showed running out
 * under many phones syncing at once. DB_POOL_SIZE (default 20) and
 * DB_POOL_TIMEOUT seconds (default 20) are added unless the URL sets them.
 */
function withPoolSettings(url: string | undefined): string | undefined {
  if (!url || !url.startsWith('postgres')) return url;
  const u = new URL(url);
  if (!u.searchParams.has('connection_limit')) u.searchParams.set('connection_limit', process.env.DB_POOL_SIZE || '20');
  if (!u.searchParams.has('pool_timeout')) u.searchParams.set('pool_timeout', process.env.DB_POOL_TIMEOUT || '20');
  return u.toString();
}
