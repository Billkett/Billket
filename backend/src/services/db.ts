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
  : new PrismaClient();
