/**
 * Cash and bank balances, worked out the way the app's ledger does it (Repository.getCashAndBankSummary):
 * money taken in cash goes to cash; bank, UPI and card go to the general bank account; cleared cheques
 * move the chosen bank account (a bounce reverses it); transfers move money between cash and accounts.
 * All money is integer paise. The web shows exactly what this returns.
 */
import type { Expense, Payment } from './model.js'
import type { LogRecord } from './logRecords.js'
import { refUid } from './ids.js'

export type BankAccountRow = { id: string; syncUid?: string | null; openingBalance: number; inactive?: boolean }
export type ChequeRow = { id: string; amount: number; type?: string | null; status?: string | null; bankAccountId?: string | null }
export type Transfer = { uid: string; from: string; to: string; fromBankUid: string | null; toBankUid: string | null; amount: number }

/** Transfers between cash and accounts, from the change log's txn_transfer records. */
export function transfersFromLog(records: LogRecord[] = []): Transfer[] {
  return records.filter((record) => record.entity === 'txn_transfer').map((record) => {
    const d = record.data
    return {
      uid: record.uid, from: String(d.from_account ?? 'cash'), to: String(d.to_account ?? 'cash'),
      fromBankUid: (d.from_bank_uid as string) ?? null, toBankUid: (d.to_bank_uid as string) ?? null, amount: Number(d.amount) || 0,
    }
  })
}

const isInward = (cheque: ChequeRow) => ['inward', 'in'].includes((cheque.type ?? '').toLowerCase())
const statusOf = (cheque: ChequeRow) => (cheque.status ?? '').toLowerCase()

export function cashBankBalances(input: { businessId: string; accounts: BankAccountRow[]; cheques: ChequeRow[]; payments: Payment[]; expenses: Expense[]; transfers: Transfer[] }) {
  let cash = 0
  let generalBank = 0
  const byUid = new Map<string, number>()
  const uidOf = (account: BankAccountRow) => refUid(input.businessId, account)
  for (const account of input.accounts) byUid.set(uidOf(account), account.openingBalance || 0)
  const move = (ref: string, bankUid: string | null, amount: number) => {
    if (ref === 'cash') cash += amount
    else if (ref.startsWith('bank:') && bankUid && byUid.has(bankUid)) byUid.set(bankUid, byUid.get(bankUid)! + amount)
    else generalBank += amount
  }
  const modeAccount = (mode?: string | null) => ((mode ?? '').toLowerCase() === 'cash' ? 'cash' : 'bank')
  const skip = (mode?: string | null) => ['credit', 'cheque'].includes((mode ?? '').toLowerCase())
  for (const payment of input.payments) {
    if (payment.type === 'expense' || skip(payment.mode)) continue
    move(modeAccount(payment.mode), null, payment.type === 'out' ? -payment.amount : payment.amount)
  }
  for (const expense of input.expenses) if (expense.category !== 'Purchase' && !skip(expense.mode)) move(modeAccount(expense.mode), null, -expense.amount)
  for (const cheque of input.cheques) {
    if (statusOf(cheque) !== 'cleared') continue // pending: no money yet; bounced after clearing: the reversal cancels the clearing
    const account = input.accounts.find((item) => item.id === cheque.bankAccountId || uidOf(item) === cheque.bankAccountId)
    move(account ? 'bank:x' : 'bank', account ? uidOf(account) : null, isInward(cheque) ? cheque.amount : -cheque.amount)
  }
  for (const transfer of input.transfers) { move(transfer.from, transfer.fromBankUid, -transfer.amount); move(transfer.to, transfer.toBankUid, transfer.amount) }
  const accounts = input.accounts.map((account) => ({ id: account.id, inactive: !!account.inactive, balance: byUid.get(uidOf(account)) ?? 0 }))
  const bankTotal = accounts.filter((item) => !item.inactive).reduce((sum, item) => sum + item.balance, 0) + generalBank
  const pending = (inward: boolean) => input.cheques.filter((cheque) => statusOf(cheque) === 'pending' && isInward(cheque) === inward).reduce((sum, cheque) => sum + cheque.amount, 0)
  return { cash, generalBank, accounts, bankTotal, total: cash + bankTotal, pendingInward: pending(true), pendingOutward: pending(false) }
}
export type CashBank = ReturnType<typeof cashBankBalances>
