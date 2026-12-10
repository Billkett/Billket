import type { BankAccount, Cheque } from '../../lib/api'

export type ChequeDirection = 'all' | 'inward' | 'outward'
export type ChequeStatus = 'all' | 'pending' | 'cleared' | 'bounced'

export function maskAccountNumber(accountNumber?: string | null) {
  const digits = (accountNumber ?? '').replace(/\D/g, '')
  if (!digits) return 'Account number not added'
  const lastFour = digits.slice(-4)
  return `•••• ${lastFour}`
}

export function summarizeCheques(cheques: Cheque[]) {
  return cheques.reduce((summary, cheque) => {
    if (cheque.status.toLowerCase() !== 'pending') return summary
    const direction = cheque.type.toLowerCase()
    if (direction === 'inward' || direction === 'in') summary.inward += safeAmount(cheque.amount)
    if (direction === 'outward' || direction === 'out') summary.outward += safeAmount(cheque.amount)
    return summary
  }, { inward: 0, outward: 0 })
}

export function filterCheques(cheques: Cheque[], query: string, direction: ChequeDirection, status: ChequeStatus, accounts: BankAccount[]) {
  const normalized = query.trim().toLocaleLowerCase('en-IN')
  const accountNames = new Map(accounts.map(account => [account.id, account.bankName]))
  return [...cheques]
    .filter(cheque => {
      const type = normalizeDirection(cheque.type)
      const chequeStatus = cheque.status.toLowerCase()
      const matchesDirection = direction === 'all' || type === direction
      const matchesStatus = status === 'all' || chequeStatus === status
      const searchText = [cheque.chequeNumber, cheque.bankName, accountNames.get(cheque.bankAccountId ?? ''), cheque.partyName, cheque.partyType, cheque.status, cheque.bounceReason, cheque.notes]
        .filter(Boolean).join(' ').toLocaleLowerCase('en-IN')
      return matchesDirection && matchesStatus && (!normalized || searchText.includes(normalized))
    })
    .sort((a, b) => timestamp(b.date) - timestamp(a.date))
}

export function normalizeDirection(value: string) {
  const normalized = value.toLowerCase()
  if (normalized === 'inward' || normalized === 'in') return 'inward'
  if (normalized === 'outward' || normalized === 'out') return 'outward'
  return 'unknown'
}

function safeAmount(value: number) { return Number.isFinite(value) ? Math.trunc(value) : 0 }
function timestamp(value: string) { const parsed = new Date(value).getTime(); return Number.isFinite(parsed) ? parsed : 0 }
