/**
 * Cash and bank balances, worked out the way the app's ledger does it (Repository.getCashAndBankSummary):
 * money taken in cash goes to cash; bank, UPI and card go to the general bank account; cleared cheques
 * move the chosen bank account (a bounce reverses it); transfers move money between cash and accounts.
 */
import type { BankAccount, Cheque, Expense, Payment } from './api'
import type { LogRecord } from './syncLog'
import { refUid } from './sync'

export type Transfer = { uid: string; kind: string; from: string; to: string; fromBankUid: string | null; toBankUid: string | null; amount: number; date: string; note: string }
export type AccountRef = 'cash' | 'bank' | `bank:${string}`

export function transfersFromLog(records: LogRecord[] = []): Transfer[] {
  return records.filter(record => record.entity === 'txn_transfer').map(record => {
    const d = record.data
    return { uid: record.uid, kind: String(d.kind ?? 'generic'), from: String(d.from_account ?? 'cash'), to: String(d.to_account ?? 'cash'), fromBankUid: (d.from_bank_uid as string) ?? null, toBankUid: (d.to_bank_uid as string) ?? null, amount: Number(d.amount) || 0, date: String(d.date ?? '').slice(0, 10), note: String(d.note ?? '') }
  }).sort((a, b) => b.date.localeCompare(a.date))
}

const isInward = (cheque: Cheque) => ['inward', 'in'].includes((cheque.type ?? '').toLowerCase())
const status = (cheque: Cheque) => (cheque.status ?? '').toLowerCase()

export function cashBankBalances(input: { businessId: string; accounts: BankAccount[]; cheques: Cheque[]; payments: Payment[]; expenses: Expense[]; transfers: Transfer[] }) {
  let cash = 0, generalBank = 0
  const byUid = new Map<string, number>()
  const uidOf = (account: BankAccount) => refUid(input.businessId, account)
  for (const account of input.accounts) byUid.set(uidOf(account), account.openingBalance || 0)
  const move = (ref: string, bankUid: string | null, amount: number) => {
    if (ref === 'cash') cash += amount
    else if (ref.startsWith('bank:') && bankUid && byUid.has(bankUid)) byUid.set(bankUid, byUid.get(bankUid)! + amount)
    else generalBank += amount
  }
  const modeAccount = (mode?: string | null) => (mode ?? '').toLowerCase() === 'cash' ? 'cash' : 'bank'
  const skip = (mode?: string | null) => ['credit', 'cheque'].includes((mode ?? '').toLowerCase())
  for (const payment of input.payments) {
    if (payment.type === 'expense' || skip(payment.mode)) continue
    move(modeAccount(payment.mode), null, payment.type === 'out' ? -payment.amount : payment.amount)
  }
  for (const expense of input.expenses) if (expense.category !== 'Purchase' && !skip(expense.mode)) move(modeAccount(expense.mode), null, -expense.amount)
  for (const cheque of input.cheques) {
    const s = status(cheque)
    if (s !== 'cleared') continue // pending: no money yet; bounced after clearing: the reversal cancels the clearing
    const account = input.accounts.find(item => item.id === cheque.bankAccountId || uidOf(item) === cheque.bankAccountId)
    move(account ? 'bank:x' : 'bank', account ? uidOf(account) : null, isInward(cheque) ? cheque.amount : -cheque.amount)
  }
  for (const transfer of input.transfers) { move(transfer.from, transfer.fromBankUid, -transfer.amount); move(transfer.to, transfer.toBankUid, transfer.amount) }
  const accounts = input.accounts.map(account => ({ account, balance: byUid.get(uidOf(account)) ?? 0 }))
  const bankTotal = accounts.filter(item => !item.account.inactive).reduce((sum, item) => sum + item.balance, 0) + generalBank
  const pending = (inward: boolean) => input.cheques.filter(cheque => status(cheque) === 'pending' && isInward(cheque) === inward).reduce((sum, cheque) => sum + cheque.amount, 0)
  return { cash, generalBank, accounts, bankTotal, total: cash + bankTotal, pendingInward: pending(true), pendingOutward: pending(false) }
}

/** The ledger effect phones post when a cheque's status changes (Repository.updateChequeStatus). */
export function chequeLedgerEffect(oldStatus: string, newStatus: string): 'clear' | 'bounce' | null {
  const from = oldStatus.toLowerCase(), to = newStatus.toLowerCase()
  if (from === 'pending' && to === 'cleared') return 'clear'
  if (from === 'cleared' && to === 'bounced') return 'bounce'
  return null
}
