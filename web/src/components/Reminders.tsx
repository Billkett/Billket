import { useEffect, useRef, useState } from 'react'
import { useQuery } from '@tanstack/react-query'
import { useNavigate } from 'react-router-dom'
import { Bell, CalendarClock, MessageCircle, PackageMinus, PackageX, X } from 'lucide-react'
import { api, businessQueryKey, type Business, type ReminderItem } from '../lib/api'
import { billProfile } from '../lib/billDesign'
import { dueAlertFingerprint } from '../lib/dueAlerts'
import { useSettingsLog } from '../lib/syncLog'
import { indiaToday } from '../lib/sync'
import { Sk } from './Skeleton'
import './Reminders.css'

/**
 * The app's reminders (due_alerts.dart): products expiring and bills with payment due in the next 5 days.
 * Opens by itself once a day, or again when a date or amount changes, like the app's banner.
 */
const NO_ITEMS: ReminderItem[] = []
const NO_PRODUCTS: { id: string; name: string; stock: number; unit?: string | null }[] = []

export function Reminders({ business, tier }: { business: Business; tier?: string }) {
  const navigate = useNavigate()
  const settings = useSettingsLog(business.id)
  const [open, setOpen] = useState(false)
  const box = useRef<HTMLDivElement>(null)
  const expiryAllowed = ['gold', 'business_pro'].includes((tier ?? '').toLowerCase())
  const today = indiaToday()
  // Worked out on the server (backend/src/services/reportRoutes.ts): the bell no longer downloads every bill.
  const reminders = useQuery({ queryKey: [...businessQueryKey(business.id, 'reminders'), today, expiryAllowed], queryFn: () => api.reminders(today, expiryAllowed), staleTime: 30_000, refetchInterval: 120_000 })
  const items = reminders.data?.items ?? NO_ITEMS
  const loading = reminders.isLoading
  // Stock below zero: more was sold than recorded, usually two phones selling the last pieces at the same time, or stock not entered.
  const belowZero = reminders.data?.belowZero ?? NO_PRODUCTS
  const urgent = items.filter(item => item.days <= 0).length + (belowZero.length ? 1 : 0)
  const total = items.length + belowZero.length

  useEffect(() => {
    if (loading || !items.length) return
    const key = `billket.reminders.${business.id}`, stamp = `${today}#${dueAlertFingerprint(items)}`
    if (localStorage.getItem(key) === stamp) return
    localStorage.setItem(key, stamp)
    const timer = window.setTimeout(() => setOpen(true), 800)
    return () => window.clearTimeout(timer)
  }, [loading, items, business.id, today])
  useEffect(() => {
    if (!open) return
    const onKey = (event: KeyboardEvent) => { if (event.key === 'Escape') setOpen(false) }
    const onClick = (event: MouseEvent) => { if (box.current && !box.current.contains(event.target as Node)) setOpen(false) }
    window.addEventListener('keydown', onKey); window.addEventListener('mousedown', onClick)
    return () => { window.removeEventListener('keydown', onKey); window.removeEventListener('mousedown', onClick) }
  }, [open])

  const remind = (item: ReminderItem) => {
    const invoice = item.invoice
    const customer = item.customer
    const upi = billProfile(settings.data?.records).upi
    const lines = [`Dear ${customer?.name ?? invoice?.customerName ?? 'Customer'},`, '', `This is a gentle payment reminder from *${business.name}*.`, `Your balance on invoice #${invoice?.number} is *₹${((item.amount ?? 0) / 100).toLocaleString('en-IN', { minimumFractionDigits: 2 })}*${invoice?.dueDate ? ` (Due: ${invoice.dueDate.slice(0, 10)})` : ''}.`]
    if (upi) lines.push('', 'Kindly clear the payment via UPI:', `UPI ID: ${upi}`, `Pay Link: upi://pay?pa=${upi}&pn=${encodeURIComponent(business.name)}&am=${((item.amount ?? 0) / 100).toFixed(2)}&cu=INR`)
    lines.push('', 'Thank you for your business!')
    const digits = (customer?.whatsapp || customer?.phone || '').replace(/\D/g, '')
    const target = digits ? (digits.length === 10 ? `91${digits}` : digits) : ''
    window.open(`https://wa.me/${target}?text=${encodeURIComponent(lines.join('\n'))}`, '_blank', 'noopener')
  }
  const section = (kind: ReminderItem['kind'], title: string, Icon: typeof Bell) => {
    const rows = items.filter(item => item.kind === kind)
    if (!rows.length) return null
    return <section><h4><Icon size={14}/> {title}<span>{rows.length}</span></h4><ul>{rows.slice(0, 8).map(item => <li key={item.key} className={item.days < 0 ? 'is-past' : item.days === 0 ? 'is-today' : ''}>
      <button className="rem-main" onClick={() => { setOpen(false); navigate(kind === 'expiry' ? '/inventory' : '/sales') }}><b>{item.title}</b><small>{item.detail}</small></button>
      {kind === 'payment' && <button className="rem-wa" onClick={() => remind(item)} aria-label={`Send WhatsApp reminder for ${item.title}`} title="Send WhatsApp reminder"><MessageCircle size={15}/></button>}
    </li>)}</ul>{rows.length > 8 && <p className="rem-more">+{rows.length - 8} more</p>}</section>
  }
  return <div className="rem" ref={box}>
    <button className={`icon-button rem-bell ${urgent ? 'is-urgent' : ''}`} aria-label={`Reminders${total ? `, ${total}` : ''}`} aria-expanded={open} onClick={() => setOpen(value => !value)}>
      <Bell size={18}/>{total > 0 && <span className="rem-badge">{total > 9 ? '9+' : total}</span>}
    </button>
    {open && <div className="rem-panel" role="dialog" aria-label="Reminders">
      <header><div><b>Reminders</b><small>{loading ? 'Checking…' : total ? `${urgent ? `${urgent} need attention today · ` : ''}next ${5} days` : 'Nothing due in the next 5 days'}</small></div><button className="icon-button" aria-label="Close reminders" onClick={() => setOpen(false)}><X size={16}/></button></header>
      <div className="rem-body">
        {loading ? <div className="rem-loading">{[0, 1, 2].map(row => <Sk key={row} h={44} r={10} />)}</div>
          : !total ? <div className="rem-empty"><CalendarClock size={22}/><b>All caught up</b><span>No bills fall due{expiryAllowed ? ' and no stock expires' : ''} in the next 5 days.</span></div>
          : <>{belowZero.length > 0 && <section><h4><PackageMinus size={14}/> Stock below zero<span>{belowZero.length}</span></h4>
              <p className="rem-note">More was sold than recorded, often two phones selling the last pieces at the same time, or stock that was never entered. Count these and adjust the stock.</p>
              <ul>{belowZero.slice(0, 8).map(product => <li key={product.id} className="is-past"><button className="rem-main" onClick={() => { setOpen(false); navigate('/inventory') }}><b>{product.name}</b><small>Stock {product.stock.toLocaleString('en-IN')} {product.unit ?? ''}</small></button></li>)}</ul>
              {belowZero.length > 8 && <p className="rem-more">+{belowZero.length - 8} more</p>}</section>}
            {section('expiry', 'Stock expiring', PackageX)}{section('payment', 'Payment due', CalendarClock)}</>}
      </div>
    </div>}
  </div>
}
