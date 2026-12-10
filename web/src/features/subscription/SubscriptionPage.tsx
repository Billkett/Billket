import { useState } from 'react'
import { useSearchParams } from 'react-router-dom'
import { useQuery, useQueryClient } from '@tanstack/react-query'
import { BadgeCheck, CalendarClock, Check, CreditCard, Crown, FileText, Loader2, ShieldCheck, Sparkles, X } from 'lucide-react'
import { api, ApiError, type Business, type SubscriptionStatus, type UpgradeQuote } from '../../lib/api'
import { PLANS } from '../marketing/marketingData'
import { Sk } from '../../components/Skeleton'
import { FormDialog } from '../../components/FormDialog'
import '../sales/SalesPage.css'
import './SubscriptionPage.css'

const ORDER = ['free', 'starter', 'silver', 'gold', 'business_pro']
const normalTier = (tier?: string | null) => { const t = (tier ?? '').toLowerCase().trim().replace('-', '_'); return t === 'pro' ? 'business_pro' : t }
const rank = (tier?: string | null) => ORDER.indexOf(normalTier(tier))
const inr = (rupees: number) => new Intl.NumberFormat('en-IN', { style: 'currency', currency: 'INR', maximumFractionDigits: 0 }).format(rupees)
const longDate = (value?: string | null) => { if (!value) return '—'; const d = new Date(value); return Number.isNaN(d.getTime()) ? value : d.toLocaleDateString('en-IN', { day: 'numeric', month: 'long', year: 'numeric' }) }

type RazorpayResponse = { razorpay_order_id: string; razorpay_payment_id: string; razorpay_signature: string }
type RazorpayInstance = { open: () => void; on: (event: string, handler: (response: { error?: { description?: string } }) => void) => void }
declare global { interface Window { Razorpay?: new (options: Record<string, unknown>) => RazorpayInstance } }

let checkoutScript: Promise<void> | null = null
function loadCheckout() {
  if (window.Razorpay) return Promise.resolve()
  checkoutScript ??= new Promise<void>((resolve, reject) => {
    const script = Object.assign(document.createElement('script'), { src: 'https://checkout.razorpay.com/v1/checkout.js', async: true })
    script.onload = () => resolve()
    script.onerror = () => { checkoutScript = null; reject(new Error('Could not load the payment window. Check your connection and try again.')) }
    document.head.append(script)
  })
  return checkoutScript
}

export function SubscriptionPage({ business, status, loading }: { business?: Business; status?: SubscriptionStatus; loading: boolean }) {
  const client = useQueryClient()
  const plans = useQuery({ queryKey: ['subscription-plans'], queryFn: api.subscriptionPlans, staleTime: 10 * 60_000 })
  const [buying, setBuying] = useState<string | null>(null)
  // ?plan=gold (from the home page, or the web upgrade screen) opens checkout for that plan once the
  // current plan is known; a plan already covered says so instead.
  const [params, setParams] = useSearchParams()
  const requested = normalTier(params.get('plan'))
  const dropRequest = () => setParams(next => { next.delete('plan'); return next }, { replace: true })
  const [done, setDone] = useState('')
  const [now] = useState(() => Date.now())
  const current = normalTier(status?.tier) || 'free'
  const currentRank = rank(current)
  const expired = !!status?.isExpired
  const daysLeft = status?.expiresAt ? Math.ceil((new Date(status.expiresAt).getTime() - now) / 86_400_000) : null
  const currentPlan = PLANS.find(plan => plan.tier === current)
  const canBuy = (tier: string) => rank(tier) > currentRank || (expired && rank(tier) >= currentRank)
  const validRequest = rank(requested) > 0 && !!business && !loading
  const checkoutTier = buying ?? (validRequest && canBuy(requested) ? requested : null)
  const coveredNotice = validRequest && !canBuy(requested) ? `Your ${currentPlan?.name ?? current.replace('_', ' ')} plan already includes everything in ${PLANS.find(plan => plan.tier === requested)?.name ?? requested}.` : ''
  const priceOf = (tier: string) => { const server = plans.data?.find(plan => plan.tier === tier); return server ? server.amountInPaise / 100 : PLANS.find(plan => plan.tier === tier)?.price ?? 0 }

  return <section className="sales-page sub-page">
    <div className="sales-title-row"><div><div className="eyebrow"><span/> MANAGE</div><h1>Subscription</h1><p>Your Billket plan covers the app on every phone and this web workspace. Plans are billed yearly in rupees.</p></div></div>
    {coveredNotice && <div className="sales-notice" role="status"><BadgeCheck size={18}/><span>{coveredNotice}</span><button className="icon-button" aria-label="Dismiss" onClick={dropRequest}><X size={16}/></button></div>}
    {done && <div className="sales-notice" role="status"><BadgeCheck size={18}/><span>{done}</span><button className="icon-button" aria-label="Dismiss" onClick={() => setDone('')}><X size={16}/></button></div>}

    <div className="sub-current">
      <div className="sub-current-main">
        <span className="sub-crown"><Crown size={22}/></span>
        <div><small>Current plan</small>{loading ? <Sk w={160} h={30} r={8} className="sk-on-dark" /> : <h2>{currentPlan?.name ?? current.replace('_', ' ')}</h2>}
          <p>{loading ? <Sk w={220} h={14} className="sk-on-dark" /> : expired ? 'Your plan has expired. Renew to keep using the web workspace and paid features.' : current === 'free' ? 'Free forever, with yearly limits.' : status?.expiresAt ? `Renews on ${longDate(status.expiresAt)}` : 'Active'}</p></div>
      </div>
      {!loading && <div className="sub-current-meta">
        <div><CalendarClock size={16}/><span>{expired ? 'Expired' : daysLeft == null ? 'No expiry' : `${daysLeft} day${daysLeft === 1 ? '' : 's'} left`}</span></div>
        <div><ShieldCheck size={16}/><span>{rank(current) >= 2 && !expired ? 'Web workspace included' : 'Web workspace needs Silver or above'}</span></div>
        <div><CreditCard size={16}/><span>Secure payment by Razorpay · UPI, cards, net banking</span></div>
        <div><FileText size={16}/><span>Paid once a year, no automatic renewal · <a href="/terms#plans" target="_blank" rel="noopener">Terms</a> · <a href="/privacy#payments" target="_blank" rel="noopener">Privacy</a></span></div>
      </div>}
    </div>

    <div className="sub-plans">{PLANS.filter(plan => plan.tier !== 'free').map(plan => {
      const r = rank(plan.tier)
      const isCurrent = plan.tier === current && !expired
      const lower = r < currentRank && !expired
      const price = priceOf(plan.tier)
      return <article key={plan.tier} className={`sub-plan ${isCurrent ? 'is-current' : ''} ${plan.badge === 'Most popular' ? 'is-featured' : ''}`}>
        <header>{plan.badge && <span className="sub-badge"><Sparkles size={12}/> {plan.badge}</span>}{isCurrent && <span className="sub-badge current">Your plan</span>}<h3>{plan.name}</h3>
          <p className="sub-price">{plans.isLoading ? <Sk w={110} h={30} r={8} /> : <><b>{inr(price)}</b><span>/ year + GST</span></>}</p>
          <small>{plan.web ? 'Includes the web workspace' : 'Phone app only'}</small></header>
        <ul>{plan.features.map(feature => <li key={feature}><Check size={15}/>{feature}</li>)}</ul>
        <button className={isCurrent || lower ? 'secondary-button' : 'primary-button'} disabled={!business || isCurrent || lower || loading} onClick={() => setBuying(plan.tier)}>
          {isCurrent ? 'Current plan' : lower ? 'Included in your plan' : expired && plan.tier === current ? 'Renew plan' : `Upgrade to ${plan.name}`}</button>
      </article>
    })}</div>
    <p className="sub-foot">Upgrading counts what you paid for your current plan towards the new one, and gives a full year from the day you upgrade. Prices are before 18% GST, which is added at payment.</p>
    {checkoutTier && business && <Checkout business={business} tier={checkoutTier} name={PLANS.find(plan => plan.tier === checkoutTier)?.name ?? checkoutTier} onClose={() => { setBuying(null); dropRequest() }} onDone={message => { setBuying(null); dropRequest(); setDone(message); void client.invalidateQueries({ queryKey: ['subscription'] }); void client.invalidateQueries({ queryKey: ['businesses'] }) }} />}
  </section>
}

function Checkout({ business, tier, name, onClose, onDone }: { business: Business; tier: string; name: string; onClose: () => void; onDone: (message: string) => void }) {
  const quote = useQuery<UpgradeQuote>({ queryKey: ['subscription-quote', business.id, tier], queryFn: () => api.subscriptionQuote(tier), staleTime: 0, retry: false })
  const [step, setStep] = useState<'idle' | 'paying' | 'verifying'>('idle')
  const [error, setError] = useState('')
  const pay = async () => {
    setError(''); setStep('paying')
    try {
      await loadCheckout()
      const order = await api.createSubscriptionOrder(business.id, tier)
      const response = await new Promise<RazorpayResponse | null>((resolve, reject) => {
        const checkout = new window.Razorpay!({
          key: order.keyId, order_id: order.orderId, amount: order.amount, currency: order.currency, name: 'Billket', description: `${order.plan.name} — 1 year`,
          prefill: { name: order.businessName, email: order.businessEmail, contact: order.businessPhone }, notes: { businessId: business.id, tier },
          theme: { color: '#283593' }, handler: (result: RazorpayResponse) => resolve(result), modal: { ondismiss: () => resolve(null) },
        })
        checkout.on('payment.failed', result => reject(new Error(result.error?.description || 'The payment failed. No money was taken.')))
        checkout.open()
      })
      if (!response) { setStep('idle'); return }
      setStep('verifying')
      const result = await api.verifySubscriptionPayment({ businessId: business.id, orderId: response.razorpay_order_id, paymentId: response.razorpay_payment_id, signature: response.razorpay_signature })
      onDone(`Payment received. ${result.planName ?? name} is active${result.expiresAt ? ` until ${longDate(result.expiresAt)}` : ''}. Your phones pick it up on their next sync.`)
    } catch (caught) {
      setStep('idle')
      setError(caught instanceof ApiError ? caught.message.replace(/_/g, ' ').toLowerCase().replace(/^./, c => c.toUpperCase()) : caught instanceof Error ? caught.message : 'Payment could not be started.')
    }
  }
  const q = quote.data
  const busy = step !== 'idle'
  return <FormDialog title={`Upgrade to ${name}`} kicker="Subscription" icon={<Crown size={14}/>} width={480} busy={busy} busyLabel={step === 'verifying' ? 'Confirming payment…' : 'Opening payment…'} error={error || (quote.error ? 'Could not get the price for this plan. Try again.' : '')}
    submitLabel={q ? `Pay ${inr(q.netPayableInPaise / 100)}` : 'Pay'} submitDisabled={!q || q.netPayableInPaise <= 0} onClose={onClose} onSubmit={() => void pay()} footerNote="You’ll finish payment in Razorpay’s secure window.">
    <div className="fd-full sub-quote">
      {quote.isLoading ? <><Sk w="100%" h={18} /><Sk w="80%" h={18} /><Sk w="60%" h={26} r={8} /></>
        : q ? <>
          <div><span>{name} plan (1 year)</span><b>{inr(q.targetPriceInPaise / 100)}</b></div>
          {q.creditInPaise > 0 && <div className="credit"><span>Credit from your current plan</span><b>− {inr(q.creditInPaise / 100)}</b></div>}
          <div className="total"><span>To pay now</span><b>{inr(q.netPayableInPaise / 100)}</b></div>
          <p>Valid for {q.validityDays} days from today.</p>
        </> : null}
      {step === 'verifying' && <p className="sub-verify"><Loader2 size={15} className="spin-icon"/> Confirming your payment with the server…</p>}
    </div>
  </FormDialog>
}
