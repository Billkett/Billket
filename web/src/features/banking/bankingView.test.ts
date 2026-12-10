import { describe, expect, it } from 'vitest'
import type { BankAccount, Cheque } from '../../lib/api'
import { filterCheques, maskAccountNumber, summarizeCheques } from './bankingView'

const account: BankAccount = { id: 'account-1', bankName: 'State Bank', accountName: 'Current Account', accountNumber: '1234 5678 9012', openingBalance: 250_000 }
const cheque = (id: string, type: string, status: string, date: string, amount: number, partyName = 'Asha Stores'): Cheque => ({ id, chequeNumber: `CH-${id}`, type, status, date, amount, partyName })

describe('cash and banking view helpers', () => {
  const cheques = [
    cheque('in-pending', 'inward', 'Pending', '2026-05-16', 12_000),
    cheque('out-pending', 'outward', 'Pending', '2026-05-15', 4_500, 'Northwind Supply'),
    cheque('cleared', 'inward', 'Cleared', '2026-05-14', 9_000),
    cheque('bounced', 'out', 'Bounced', '2026-05-13', 1_000),
  ]

  it('masks bank numbers and counts only pending cheques in their direction', () => {
    expect(maskAccountNumber(account.accountNumber)).toBe('•••• 9012')
    expect(maskAccountNumber(undefined)).toBe('Account number not added')
    expect(summarizeCheques(cheques)).toEqual({ inward: 12_000, outward: 4_500 })
  })

  it('filters by cheque direction, status and party text, newest first', () => {
    expect(filterCheques(cheques, '', 'inward', 'all', [account]).map(row => row.id)).toEqual(['in-pending', 'cleared'])
    expect(filterCheques(cheques, 'northwind', 'outward', 'pending', [account]).map(row => row.id)).toEqual(['out-pending'])
    expect(filterCheques(cheques, '', 'all', 'bounced', [account]).map(row => row.id)).toEqual(['bounced'])
  })
})
