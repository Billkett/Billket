import { describe, expect, it } from 'vitest'
import { cashBankBalances, chequeLedgerEffect, transfersFromLog } from './banking'
import type { BankAccount, Cheque, Expense, Payment } from './api'
import type { LogRecord } from './syncLog'

const hdfc = { id: 'acc1', bankName: 'HDFC', openingBalance: 100000 } as BankAccount
const cheque = (over: Partial<Cheque>) => ({ id: 'c', chequeNumber: '123456', amount: 5000, date: '2026-12-01', type: 'inward', status: 'Pending', bankAccountId: 'acc1', ...over }) as Cheque

describe('cash and bank balances', () => {
  it('follows the app ledger: cash vs bank modes, cleared cheques, transfers', () => {
    const payments = [{ id: 'p1', amount: 20000, mode: 'Cash', date: '2026-12-01', type: 'in' }, { id: 'p2', amount: 30000, mode: 'UPI', date: '2026-12-01', type: 'in' }, { id: 'p3', amount: 7000, mode: 'Cash', date: '2026-12-02', type: 'out' }, { id: 'p4', amount: 9999, mode: 'Credit', date: '2026-12-02', type: 'in' }] as Payment[]
    const expenses = [{ id: 'e1', category: 'Rent', amount: 3000, mode: 'Cash', date: '2026-12-02' }, { id: 'e2', category: 'Purchase', amount: 50000, mode: 'Bank', date: '2026-12-02' }] as Expense[]
    const records = [{ entity: 'txn_transfer', uid: 't1', op: 'create', timestamp: '', data: { kind: 'generic', from_account: 'cash', to_account: 'bank:acc1', to_bank_uid: 'acc1', amount: 4000, date: '2026-12-03' } }] as LogRecord[]
    const result = cashBankBalances({ businessId: 'biz', accounts: [hdfc], cheques: [cheque({}), cheque({ id: 'c2', status: 'Cleared', amount: 6000 }), cheque({ id: 'c3', type: 'outward', status: 'Cleared', amount: 1000 }), cheque({ id: 'c4', status: 'Bounced', amount: 8000 })], payments, expenses, transfers: transfersFromLog(records) })
    expect(result.cash).toBe(20000 - 7000 - 3000 - 4000)
    expect(result.accounts[0].balance).toBe(100000 + 6000 - 1000 + 4000)
    expect(result.generalBank).toBe(30000)
    expect(result.bankTotal).toBe(109000 + 30000)
    expect(result.pendingInward).toBe(5000)
  })
  it('posts a ledger effect only for pending→cleared and cleared→bounced', () => {
    expect([chequeLedgerEffect('Pending', 'Cleared'), chequeLedgerEffect('Cleared', 'Bounced'), chequeLedgerEffect('Pending', 'Bounced')]).toEqual(['clear', 'bounce', null])
  })
})
