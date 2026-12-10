import { describe, expect, it } from 'vitest'
import type { Party } from '../../lib/api'
import { filterParties, toPaise } from './partyView'

const parties: Party[] = [
  { id: '2', name: 'Mohan Traders', openingBalance: 0, phone: '9876500000' },
  { id: '1', name: 'Asha Stores', openingBalance: 0, gstin: '27ABCDE1234F1Z5' },
]

describe('party view helpers', () => {
  it('searches party name, phone and GSTIN and sorts names', () => {
    expect(filterParties(parties, 'asha').map(p => p.id)).toEqual(['1'])
    expect(filterParties(parties, '98765').map(p => p.id)).toEqual(['2'])
    expect(filterParties(parties, '27ABCDE').map(p => p.id)).toEqual(['1'])
    expect(filterParties(parties, '').map(p => p.name)).toEqual(['Asha Stores', 'Mohan Traders'])
  })

  it('converts rupee inputs to integer paise', () => {
    expect(toPaise('123.45')).toBe(12345)
    expect(toPaise('0.10')).toBe(10)
    expect(toPaise('')).toBe(0)
  })
})
