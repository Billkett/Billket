import { useEffect, useMemo, useState, type ReactNode } from 'react'
import { useQuery, useQueryClient } from '@tanstack/react-query'
import { ArrowDownLeft, ArrowLeftRight, ArrowUpRight, Banknote, CalendarDays, CheckCircle2, CircleAlert, Landmark, Pencil, Plus, RefreshCw, Search, Wallet, X, XCircle } from 'lucide-react'
import { api, businessQueryKey, type BankAccount, type Cheque } from '../../lib/api'
import { cashBankBalances, transfersFromLog } from '../../lib/banking'
import { useBusinessLedger } from '../../lib/ledgerData'
import { refreshSyncLog } from '../../lib/syncLog'
import { BankAccountForm, ChequeForm, ChequeStatusForm, TransferForm } from './BankingForms'
import { pullBusinessChanges } from '../../lib/sync'
import { filterCheques, maskAccountNumber, summarizeCheques, type ChequeDirection, type ChequeStatus } from './bankingView'
import { Sk, SkeletonTable, SkeletonTiles } from '../../components/Skeleton'
import './BankingPage.css'

const currency = new Intl.NumberFormat('en-IN', { style: 'currency', currency: 'INR', maximumFractionDigits: 2 })
const date = new Intl.DateTimeFormat('en-IN', { day: '2-digit', month: 'short', year: 'numeric', timeZone: 'Asia/Kolkata' })
const EMPTY_ACCOUNTS: Awaited<ReturnType<typeof api.bankAccounts>> = []
const EMPTY_CHEQUES: Awaited<ReturnType<typeof api.cheques>> = []
const money = (paise: number) => currency.format(paise / 100)

export function BankingPage({ businessId, businessName }: { businessId: string; businessName: string }) {
  const [tab, setTab] = useState<'accounts' | 'cheques'>('accounts')
  const [direction, setDirection] = useState<ChequeDirection>('all')
  const [status, setStatus] = useState<ChequeStatus>('all')
  const [search, setSearch] = useState('')
  const client = useQueryClient()
  const accountsKey = useMemo(() => businessQueryKey(businessId, 'bank-accounts'), [businessId])
  const chequesKey = useMemo(() => businessQueryKey(businessId, 'cheques'), [businessId])
  const accounts = useQuery({ queryKey: accountsKey, queryFn: api.bankAccounts, enabled: !!businessId, staleTime: 20_000 })
  const cheques = useQuery({ queryKey: chequesKey, queryFn: api.cheques, enabled: !!businessId, staleTime: 20_000 })
  const customers = useQuery({ queryKey: businessQueryKey(businessId, 'customers'), queryFn: api.customers, staleTime: 30_000 })
  const suppliers = useQuery({ queryKey: businessQueryKey(businessId, 'suppliers'), queryFn: api.suppliers, staleTime: 30_000 })
  const ledger = useBusinessLedger(businessId)
  const [dialog, setDialog] = useState<null | { kind: 'account'; account?: BankAccount } | { kind: 'cheque' } | { kind: 'status'; cheque: Cheque; action: 'clear' | 'bounce' } | { kind: 'transfer' }>(null)
  const [notice, setNotice] = useState('')

  useEffect(() => {
    let active = true
    const pull = async () => {
      try {
        await pullBusinessChanges(businessId, page => {
          if (!active) return
          const entities = new Set(page.changes.map(change => change.entity.toLowerCase()))
          if (['bank_account', 'bank_accounts'].some(entity => entities.has(entity))) void client.invalidateQueries({ queryKey: accountsKey })
          if (['cheque', 'cheques'].some(entity => entities.has(entity))) void client.invalidateQueries({ queryKey: chequesKey })
        })
      } catch { /* Keep the existing snapshot and retry on the next sync poll. */ }
    }
    void pull()
    const timer = window.setInterval(() => { void pull() }, 45_000)
    return () => { active = false; window.clearInterval(timer) }
  }, [accountsKey, businessId, chequesKey, client])

  const accountRows = accounts.data ?? EMPTY_ACCOUNTS
  const chequeRows = cheques.data ?? EMPTY_CHEQUES
  const activeAccounts = accountRows.filter(account => !account.inactive)
  const chequeSummary = summarizeCheques(chequeRows)
  const transfers = useMemo(() => transfersFromLog(ledger.data?.records), [ledger.data?.records])
  const balances = useMemo(() => cashBankBalances({ businessId, accounts: accountRows, cheques: chequeRows, payments: ledger.data?.payments ?? [], expenses: ledger.data?.expenses ?? [], transfers }), [businessId, accountRows, chequeRows, ledger.data, transfers])
  const balancesLoading = ledger.loading || accounts.isLoading || cheques.isLoading
  const saved = (message: string) => { setDialog(null); setNotice(message); void client.invalidateQueries({ queryKey: accountsKey }); void client.invalidateQueries({ queryKey: chequesKey }); void refreshSyncLog(client, businessId) }
  const accountName = (id?: string | null) => accountRows.find(account => account.id === id)?.bankName
  const visibleCheques = useMemo(() => filterCheques(chequeRows, search, direction, status, accountRows), [accountRows, chequeRows, direction, search, status])
  const fetching = accounts.isFetching || cheques.isFetching
  const hasError = accounts.error || cheques.error
  const retry = () => { void Promise.all([accounts.refetch(), cheques.refetch()]) }

  return <div className="banking-page">
    <div className="banking-heading"><div><div className="banking-eyebrow"><span/> CASH &amp; BANKING</div><h1>Cash &amp; bank hub</h1><p>Linked accounts and cheque records for <b>{businessName}</b>.</p></div><div className="banking-heading-actions"><button className="banking-refresh" onClick={retry} disabled={fetching}><RefreshCw size={15} className={fetching ? 'banking-spin' : ''}/> Refresh</button><button className="secondary-button" onClick={() => setDialog({ kind: 'transfer' })} disabled={balancesLoading}><ArrowLeftRight size={15}/> Move money</button><button className="primary-button" onClick={() => setDialog(tab === 'accounts' ? { kind: 'account' } : { kind: 'cheque' })}><Plus size={16}/> {tab === 'accounts' ? 'Add bank account' : 'Record cheque'}</button></div></div>

    {notice && <div className="banking-notice" role="status"><CheckCircle2 size={17}/><span>{notice}</span><button aria-label="Dismiss" onClick={() => setNotice('')}><X size={15}/></button></div>}
    {hasError && <div className="banking-alert" role="status"><CircleAlert size={17}/><span>Some banking records could not be loaded. Available data is still shown.</span><button onClick={retry}>Retry</button></div>}

    <div className="banking-summary">
      <Summary icon={Wallet} label="Cash in hand" value={balancesLoading ? <Sk w={90} h={24} r={7} /> : money(balances.cash)} helper="Cash sales and payments, less cash spent" tone="accounts" />
      <Summary icon={Landmark} label="Bank balance" value={balancesLoading ? <Sk w={90} h={24} r={7} /> : money(balances.bankTotal)} helper={`${activeAccounts.length} active account${activeAccounts.length === 1 ? '' : 's'}${balances.generalBank ? ` + ${money(balances.generalBank)} not assigned to an account` : ''}`} tone="accounts" />
      <Summary icon={ArrowDownLeft} label="Cheques to collect" value={cheques.isLoading ? <Sk w={78} h={24} r={7} /> : money(chequeSummary.inward)} helper={`${chequeRows.filter(item => item.status.toLowerCase() === 'pending' && ['inward', 'in'].includes(item.type.toLowerCase())).length} pending`} tone="inward" />
      <Summary icon={ArrowUpRight} label="Cheques to pay" value={cheques.isLoading ? <Sk w={78} h={24} r={7} /> : money(chequeSummary.outward)} helper={`${chequeRows.filter(item => item.status.toLowerCase() === 'pending' && ['outward', 'out'].includes(item.type.toLowerCase())).length} pending`} tone="outward" />
    </div>

    <div className="banking-tabs" role="group" aria-label="Banking sections"><button className={tab === 'accounts' ? 'active' : ''} aria-pressed={tab === 'accounts'} onClick={() => setTab('accounts')}><Landmark size={16}/> Accounts</button><button className={tab === 'cheques' ? 'active' : ''} aria-pressed={tab === 'cheques'} onClick={() => setTab('cheques')}><Banknote size={16}/> Cheque register <span>{chequeRows.length}</span></button></div>

    {tab === 'accounts' ? <section className="banking-panel"><header><div><span className="banking-kicker">BUSINESS ACCOUNTS</span><h2>Bank accounts</h2></div><button className="text-button" onClick={() => setDialog({ kind: 'account' })}><Plus size={14}/> Add account</button></header>
      {accounts.isLoading ? <SkeletonTiles label="Loading bank accounts" count={2} /> : accounts.error ? <PanelState text="Bank account records are unavailable." retry={() => void accounts.refetch()} /> : accountRows.length === 0 ? <PanelState text="No bank accounts are linked to this business yet." /> : <div className="bank-account-grid">{accountRows.map(account => <article className={`bank-account-card ${account.inactive ? 'inactive' : ''}`} key={account.id}><div className="bank-account-head"><span className="bank-account-icon"><Landmark size={18}/></span><span className={`bank-account-state ${account.inactive ? 'inactive' : ''}`}>{account.inactive ? 'Inactive' : 'Active'}</span></div><h3>{account.bankName || 'Bank account'}</h3><p>{account.accountName || 'Business account'}</p><div className="bank-account-number">{maskAccountNumber(account.accountNumber)}</div><div className="bank-account-opening"><span>Current balance</span><b>{balancesLoading ? <Sk w={80} h={18} /> : money(balances.accounts.find(item => item.account.id === account.id)?.balance ?? account.openingBalance ?? 0)}</b></div><div className="bank-account-foot"><small>Opening {money(account.openingBalance || 0)}{account.ifsc ? ` · ${account.ifsc}` : ''}</small><button className="text-button" onClick={() => setDialog({ kind: 'account', account })}><Pencil size={13}/> Edit</button></div></article>)}</div>}
      {transfers.length > 0 && <div className="bk-transfers"><h3><ArrowLeftRight size={15}/> Recent transfers</h3>{transfers.slice(0, 6).map(transfer => <div key={transfer.uid}><span>{formatDate(transfer.date)}</span><b>{transfer.from === 'cash' ? 'Cash' : accountRows.find(item => (item.syncUid ?? item.id) === transfer.fromBankUid || item.id.endsWith(transfer.fromBankUid ?? '#'))?.bankName ?? 'Bank'} → {transfer.to === 'cash' ? 'Cash' : accountRows.find(item => (item.syncUid ?? item.id) === transfer.toBankUid || item.id.endsWith(transfer.toBankUid ?? '#'))?.bankName ?? 'Bank'}</b><em>{transfer.note}</em><strong>{money(transfer.amount)}</strong></div>)}</div>}
      <div className="banking-panel-foot"><span>Account numbers are masked in this view.</span><span>Balances include cleared cheques and transfers.</span></div>
    </section> : <section className="banking-panel"><header className="cheque-panel-head"><div><span className="banking-kicker">CHEQUE ACTIVITY</span><h2>Cheque register</h2></div><div className="banking-search"><Search size={15}/><input aria-label="Search cheques" placeholder="Search cheque, bank, party…" value={search} onChange={event => setSearch(event.target.value)}/></div></header>
      <div className="cheque-filters"><div className="cheque-filter-group" role="group" aria-label="Cheque direction">{([['all', 'All'], ['inward', 'Inward'], ['outward', 'Outward']] as const).map(([value, label]) => <button key={value} className={direction === value ? 'active' : ''} aria-pressed={direction === value} onClick={() => setDirection(value)}>{label}</button>)}</div><div className="cheque-filter-group" role="group" aria-label="Cheque status">{([['all', 'Any status'], ['pending', 'Pending'], ['cleared', 'Cleared'], ['bounced', 'Bounced']] as const).map(([value, label]) => <button key={value} className={status === value ? 'active' : ''} aria-pressed={status === value} onClick={() => setStatus(value)}>{label}</button>)}</div></div>
      {cheques.isLoading ? <SkeletonTable label="Loading cheques" rows={4} columns={5} /> : cheques.error ? <PanelState text="Cheque records are unavailable." retry={() => void cheques.refetch()} /> : visibleCheques.length === 0 ? <PanelState text={chequeRows.length ? 'No cheques match these filters.' : 'Cheques recorded in Billket will appear here.'} /> : <div className="cheque-list">{visibleCheques.map(cheque => <article className="cheque-row" key={cheque.id}><span className={`cheque-direction ${cheque.type.toLowerCase().startsWith('out') ? 'outward' : 'inward'}`}>{cheque.type.toLowerCase().startsWith('out') ? <ArrowUpRight size={16}/> : <ArrowDownLeft size={16}/>}</span><div className="cheque-main"><div className="cheque-title-line"><b>Cheque {cheque.chequeNumber || '—'}</b><span className={`cheque-status ${statusClass(cheque.status)}`}>{cheque.status || 'Unknown'}</span></div><p>{cheque.partyName || 'Party not recorded'} · {[cheque.bankName, accountName(cheque.bankAccountId) && `into ${accountName(cheque.bankAccountId)}`].filter(Boolean).join(' · ') || 'Bank not recorded'}</p><div className="cheque-dates"><span><CalendarDays size={12}/> Issued {formatDate(cheque.date)}</span>{cheque.clearingDate && <span>Clearing {formatDate(cheque.clearingDate)}</span>}</div>{cheque.bounceReason && <small className="cheque-bounce">Reason: {cheque.bounceReason}</small>}</div><div className="cheque-side"><b className={`cheque-amount ${cheque.type.toLowerCase().startsWith('out') ? 'outward' : 'inward'}`}>{money(cheque.amount)}</b>{cheque.status.toLowerCase() !== 'bounced' && <div className="cheque-actions">{cheque.status.toLowerCase() === 'pending' && <button className="secondary-button" onClick={() => setDialog({ kind: 'status', cheque, action: 'clear' })}><CheckCircle2 size={14}/> Cleared</button>}<button className="danger-button" onClick={() => setDialog({ kind: 'status', cheque, action: 'bounce' })}><XCircle size={14}/> Bounced</button></div>}</div></article>)}</div>}
      <div className="banking-panel-foot"><span>{visibleCheques.length} cheque record{visibleCheques.length === 1 ? '' : 's'}</span><span>Clearing or bouncing a cheque updates the bank and the party balance on every device.</span></div>
    </section>}
    {dialog?.kind === 'account' && <BankAccountForm businessId={businessId} account={dialog.account} onClose={() => setDialog(null)} onSaved={saved} />}
    {dialog?.kind === 'cheque' && <ChequeForm businessId={businessId} accounts={accountRows} customers={customers.data ?? []} suppliers={suppliers.data ?? []} onClose={() => setDialog(null)} onSaved={saved} />}
    {dialog?.kind === 'status' && <ChequeStatusForm businessId={businessId} cheque={dialog.cheque} action={dialog.action} accounts={accountRows} onClose={() => setDialog(null)} onSaved={saved} />}
    {dialog?.kind === 'transfer' && <TransferForm businessId={businessId} accounts={accountRows} cash={balances.cash} onClose={() => setDialog(null)} onSaved={saved} />}
  </div>
}

function Summary({ icon: Icon, label, value, helper, tone }: { icon: typeof Landmark; label: string; value: ReactNode; helper: string; tone: string }) {
  return <article className="banking-summary-card"><span className={`banking-summary-icon ${tone}`}><Icon size={18}/></span><span className="banking-summary-label">{label}</span><b>{value}</b><small>{helper}</small></article>
}

function PanelState({ text, retry }: { text: string; retry?: () => void }) {
  return <div className="banking-state"><span className="banking-empty-icon"><Landmark size={21}/></span><b>{text}</b>{retry && <button onClick={retry}>Retry</button>}</div>
}

function formatDate(value: string) {
  const parsed = new Date(value)
  return Number.isNaN(parsed.getTime()) ? '—' : date.format(parsed)
}

function statusClass(value: string) {
  const normalized = value.toLowerCase()
  return normalized === 'cleared' ? 'cleared' : normalized === 'bounced' ? 'bounced' : 'pending'
}
