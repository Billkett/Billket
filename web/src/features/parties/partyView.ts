import type { Party } from '../../lib/api'

export function filterParties(parties: Party[], search: string) {
  const needle = search.trim().toLowerCase()
  return parties.filter(party => `${party.name} ${party.phone ?? ''} ${party.email ?? ''} ${party.gstin ?? ''}`.toLowerCase().includes(needle))
    .sort((a, b) => a.name.localeCompare(b.name))
}

export function toPaise(amount: string) {
  const value = Number(amount)
  return Number.isFinite(value) ? Math.round(value * 100) : 0
}
