import { describe, expect, it } from './expect.js'
import { cashBankBalances, transfersFromLog, type BankAccountRow, type ChequeRow } from '../../src/reportlib/banking.js'
import type { Expense, Payment } from '../../src/reportlib/model.js'
import type { LogRecord } from '../../src/reportlib/logRecords.js'

const hdfc: BankAccountRow = { id: 'acc1', openingBalance: 100000 }
const cheque = (over: Partial<ChequeRow>): ChequeRow => ({ id: 'c', amount: 5000, type: 'inward', status: 'Pending', bankAccountId: 'acc1', ...over })

describe('cash and bank balances (same rules as the app ledger)', () => {
  const payments = [
    { id: 'p1', amount: 20000, mode: 'Cash', date: '2026-12-01', type: 'in' },
    { id: 'p2', amount: 30000, mode: 'UPI', date: '2026-12-01', type: 'in' },
    { id: 'p3', amount: 7000, mode: 'Cash', date: '2026-12-02', type: 'out' },
    { id: 'p4', amount: 9999, mode: 'Credit', date: '2026-12-02', type: 'in' },
  ] as unknown as Payment[]
  const expenses = [
    { id: 'e1', category: 'Rent', amount: 3000, mode: 'Cash', date: '2026-12-02' },
    { id: 'e2', category: 'Purchase', amount: 50000, mode: 'Bank', date: '2026-12-02' },
  ] as Expense[]
  const records = [{ entity: 'txn_transfer', uid: 't1', op: 'create', timestamp: '', data: { kind: 'generic', from_account: 'cash', to_account: 'bank:acc1', to_bank_uid: 'acc1', amount: 4000, date: '2026-12-03' } }] as LogRecord[]

  it('sends cash to cash, other modes to the bank, and moves cleared cheques and transfers', () => {
    const cheques = [cheque({}), cheque({ id: 'c2', status: 'Cleared', amount: 6000 }), cheque({ id: 'c3', type: 'outward', status: 'Cleared', amount: 1000 }), cheque({ id: 'c4', status: 'Bounced', amount: 777 })]
    const result = cashBankBalances({ businessId: 'biz', accounts: [hdfc], cheques, payments, expenses, transfers: transfersFromLog(records) })
    expect(result.cash).toBe(20000 - 7000 - 3000 - 4000)
    expect(result.accounts[0].balance).toBe(100000 + 6000 - 1000 + 4000)
    expect(result.generalBank).toBe(30000)
    expect(result.bankTotal).toBe(109000 + 30000)
    expect(result.total).toBe(result.cash + result.bankTotal)
    expect(result.pendingInward).toBe(5000)
    expect(result.pendingOutward).toBe(0)
  })

  it('leaves an inactive account out of the bank total but still reports its balance', () => {
    const result = cashBankBalances({ businessId: 'biz', accounts: [hdfc, { id: 'old', openingBalance: 500, inactive: true }], cheques: [], payments: [], expenses: [], transfers: [] })
    expect(result.bankTotal).toBe(100000)
    expect(result.accounts[1].balance).toBe(500)
  })

  it('puts a cheque for an unknown account in the general bank', () => {
    const result = cashBankBalances({ businessId: 'biz', accounts: [hdfc], cheques: [cheque({ status: 'Cleared', bankAccountId: 'gone' })], payments: [], expenses: [], transfers: [] })
    expect(result.generalBank).toBe(5000)
  })
})
