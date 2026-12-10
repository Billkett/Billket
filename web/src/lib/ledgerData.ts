import { useMemo } from 'react'
import { useQuery } from '@tanstack/react-query'
import { api, businessQueryKey } from './api'
import { docsOf, type DocKind } from './documents'
import { purchaseLinesFromLog, purchasePaidFromLog, purchasesOf } from './purchases'
import { withPaymentsAtBilling } from './reports'
import { useSyncLog, type LogRecord } from './syncLog'

const flagOn = (value: unknown) => value === 1 || value === true || value === '1' || value === 'true'

/**
 * Uids a phone (or this browser) marked inactive — deleted parties and items. The server does not keep the
 * flag from synced records, so the change log is the source, like on a second phone.
 */
export function inactiveUids(records: LogRecord[] | undefined, ...entities: string[]) {
  const wanted = new Set(entities)
  return new Set((records ?? []).filter(record => wanted.has(record.entity) && flagOn(record.data.inactive)).map(record => record.uid))
}

const KINDS: DocKind[] = ['quotation', 'sales_order', 'challan', 'purchase_order', 'credit_note', 'debit_note']

/** Everything the app's ledger is built from, in one place: bills, money in and out, purchases and notes. */
export function useBusinessLedger(businessId: string) {
  const key = (resource: string) => businessQueryKey(businessId, resource)
  const invoices = useQuery({ queryKey: key('invoices'), queryFn: api.invoices, staleTime: 30_000 })
  const payments = useQuery({ queryKey: key('payments'), queryFn: api.payments, staleTime: 30_000 })
  const expenses = useQuery({ queryKey: key('expenses'), queryFn: api.expenses, staleTime: 30_000 })
  const log = useSyncLog(businessId)
  const loading = invoices.isLoading || payments.isLoading || expenses.isLoading || log.isLoading
  const data = useMemo(() => {
    const purchases = purchasesOf(expenses.data ?? [], payments.data ?? [], purchasePaidFromLog(log.data?.records), purchaseLinesFromLog(log.data?.records))
    const allDocs = KINDS.flatMap(kind => docsOf(log.data?.records, kind))
    return {
      invoices: invoices.data ?? [], expenses: expenses.data ?? [], purchases, allDocs,
      payments: withPaymentsAtBilling(invoices.data ?? [], purchases, payments.data ?? []),
      notes: allDocs.filter(doc => doc.kind === 'credit_note' || doc.kind === 'debit_note'),
      records: log.data?.records ?? [],
    }
  }, [invoices.data, payments.data, expenses.data, log.data])
  return { loading, data, log }
}
