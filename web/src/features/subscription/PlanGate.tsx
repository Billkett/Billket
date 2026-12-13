import { useEffect, useRef, useState, type CSSProperties, type PointerEvent as ReactPointerEvent, type ReactNode, type RefObject } from 'react'
import { NavLink } from 'react-router-dom'
import { ArrowRight, BarChart3, Check, CheckCircle2, Clock, FileCheck2, LayoutDashboard, Monitor, Printer, ReceiptIndianRupee, ShieldCheck, Smartphone, Sparkles, Users, Zap } from 'lucide-react'
import { PLANS, PLAY_STORE_URL } from '../marketing/marketingData'
import './PlanGate.css'

const WEB_GAINS = [
  { icon: LayoutDashboard, title: 'Your whole business on a big screen', text: 'Sales, stock, parties, banking and GST in one place.' },
  { icon: Printer, title: 'Bill from the counter PC', text: 'Make invoices, purchases and documents with a keyboard and barcode gun.' },
  { icon: BarChart3, title: 'Reports and GST returns', text: 'P&L, balance sheet, day book, GSTR-1, 3B and Tally export.' },
  { icon: Users, title: 'Same data as every phone', text: 'Phones and the web share one secure cloud account, always in sync.' },
]

const tierName = (tier: string) => PLANS.find(plan => plan.tier === tier)?.name ?? tier.replace('_', ' ')
const rupees = (value: number) => `₹${Math.round(value).toLocaleString('en-IN')}`
const reducedMotion = () => typeof window !== 'undefined' && !!window.matchMedia?.('(prefers-reduced-motion: reduce)').matches

/**
 * Full-screen upgrade page for a business whose plan has no web access (Free, Starter, Silver, or ended).
 * The web workspace is part of Gold and above. The top shows a live 3D picture of Billket on a computer
 * and a phone, then what the web adds, then the plans that include it, straight to checkout.
 */
export function PlanGate({ tier, expired = false }: { tier: string; expired?: boolean }) {
  const webPlans = PLANS.filter(plan => plan.web)
  const current = tier.toLowerCase()
  const renewable = expired && webPlans.some(plan => plan.tier === current)
  const sceneRef = useRef<HTMLDivElement>(null)

  // The 3D scene leans towards the mouse.
  function onHeroMove(event: ReactPointerEvent<HTMLElement>) {
    if (event.pointerType !== 'mouse' || reducedMotion()) return
    const box = event.currentTarget.getBoundingClientRect()
    sceneRef.current?.style.setProperty('--px', (((event.clientX - box.left) / box.width) * 2 - 1).toFixed(3))
    sceneRef.current?.style.setProperty('--py', (((event.clientY - box.top) / box.height) * 2 - 1).toFixed(3))
  }
  function onHeroLeave() {
    sceneRef.current?.style.setProperty('--px', '0')
    sceneRef.current?.style.setProperty('--py', '0')
  }

  return <section className="pg" aria-labelledby="pg-title">
    <div className="pg-hero" onPointerMove={onHeroMove} onPointerLeave={onHeroLeave}>
      <div className="pg-aurora" aria-hidden="true"><span/><span/><span/></div>
      <div className="pg-floor" aria-hidden="true"/>
      <div className="pg-stars" aria-hidden="true">{Array.from({ length: 14 }, (_, i) => <i key={i} style={{ '--i': i } as CSSProperties}/>)}</div>

      <div className="pg-hero-copy">
        <span className="pg-chip">{expired ? <><Clock size={13}/> Plan ended</> : <><Monitor size={13}/> Billket for web</>}</span>
        <h1 id="pg-title">{expired ? <>Renew to open your <span className="pg-shine">web workspace</span></> : <>Run your business from <span className="pg-shine">any computer</span></>}</h1>
        <p>{expired
          ? <>Your <b>{tierName(current)}</b> plan has ended. Your data is safe; renew to keep using the web workspace and paid features.</>
          : <>This business is on the <b>{tierName(current)}</b> plan, which covers the Billket phone app. The web workspace comes with <b>Gold</b> and <b>Business Pro</b>.</>}</p>
        <div className="pg-actions">
          <NavLink className="pg-cta" to={`/subscription?plan=${renewable ? current : 'gold'}`}><span>{renewable ? `Renew ${tierName(current)}` : 'Upgrade to Gold'}</span> <ArrowRight size={17}/></NavLink>
          <a className="pg-ghost" href={PLAY_STORE_URL} target="_blank" rel="noopener noreferrer"><Smartphone size={16}/> Keep billing in the app</a>
        </div>
        <ul className="pg-trust">
          <li><ShieldCheck size={14}/> Your data stays safe</li>
          <li><Zap size={14}/> Opens straight after payment</li>
        </ul>
        <small className="pg-note">Prices are before 18% GST, added at payment. What you paid for your current plan counts towards the new one.</small>
      </div>

      <Scene sceneRef={sceneRef} />
    </div>

    <div className="pg-gains">{WEB_GAINS.map((gain, index) => <article key={gain.title} style={{ '--n': index } as CSSProperties}>
      <span className="pg-gain-icon"><gain.icon size={19}/></span><b>{gain.title}</b><p>{gain.text}</p>
    </article>)}</div>

    <div className="pg-plans">{webPlans.map((plan, index) => {
      const isCurrent = plan.tier === current
      const featured = plan.tier === 'gold'
      return <TiltCard key={plan.tier} className={`pg-plan ${featured ? 'is-featured' : ''}`} index={index}>
        <header>
          <h3>{plan.name}</h3>
          {plan.badge && <span className="pg-badge"><Sparkles size={11}/> {plan.badge}</span>}
        </header>
        <p className="pg-price"><b>₹{plan.price.toLocaleString('en-IN')}</b><span>/ year + GST</span></p>
        <p className="pg-month">About ₹{Math.round(plan.price / 12).toLocaleString('en-IN')} a month</p>
        <ul>{plan.features.slice(0, 4).map(feature => <li key={feature}><Check size={14}/>{feature}</li>)}<li className="is-web"><FileCheck2 size={14}/>Web workspace included</li></ul>
        <NavLink className={featured ? 'pg-cta' : 'pg-outline'} to={`/subscription?plan=${plan.tier}`}>{isCurrent && expired ? `Renew ${plan.name}` : `Choose ${plan.name}`} <ArrowRight size={16}/></NavLink>
      </TiltCard>
    })}</div>
  </section>
}

/** A plan card that tilts in 3D under the mouse, with a soft light following it. */
function TiltCard({ className, index, children }: { className: string; index: number; children: ReactNode }) {
  const ref = useRef<HTMLElement>(null)
  function move(event: ReactPointerEvent<HTMLElement>) {
    if (event.pointerType !== 'mouse' || reducedMotion() || !ref.current) return
    const box = ref.current.getBoundingClientRect()
    const x = (event.clientX - box.left) / box.width
    const y = (event.clientY - box.top) / box.height
    ref.current.style.setProperty('--rx', `${((0.5 - y) * 9).toFixed(2)}deg`)
    ref.current.style.setProperty('--ry', `${((x - 0.5) * 11).toFixed(2)}deg`)
    ref.current.style.setProperty('--gx', `${(x * 100).toFixed(1)}%`)
    ref.current.style.setProperty('--gy', `${(y * 100).toFixed(1)}%`)
  }
  function leave() {
    ref.current?.style.setProperty('--rx', '0deg')
    ref.current?.style.setProperty('--ry', '0deg')
  }
  return <article ref={ref} className={className} style={{ '--n': index } as CSSProperties} onPointerMove={move} onPointerLeave={leave}>
    <span className="pg-glare" aria-hidden="true"/>
    {children}
  </article>
}

const BILLS = [
  { who: 'Meera Enterprises', amount: 4720, mode: 'UPI' },
  { who: 'Ravi Stores', amount: 1180, mode: 'Cash' },
  { who: 'Northstar Foods', amount: 9440, mode: 'Card' },
  { who: 'Aarav Retail', amount: 2360, mode: 'UPI' },
  { who: 'Bloom Studio', amount: 6195, mode: 'Bank' },
  { who: 'Sai Traders', amount: 3540, mode: 'UPI' },
]

/** Live 3D picture: a laptop with a moving dashboard, a phone syncing to it, a gold coin and bill cards. */
function Scene({ sceneRef }: { sceneRef: RefObject<HTMLDivElement | null> }) {
  const [tick, setTick] = useState(0)
  const [bars, setBars] = useState([38, 62, 45, 80, 56, 92, 70])
  useEffect(() => {
    if (reducedMotion()) return
    const id = window.setInterval(() => {
      setTick(t => t + 1)
      setBars(list => [...list.slice(1), 35 + Math.round(Math.random() * 60)])
    }, 2400)
    return () => window.clearInterval(id)
  }, [])
  const bills = [0, 1, 2].map(i => ({ ...BILLS[(tick + BILLS.length * 4 - i) % BILLS.length], key: tick - i, number: 142 + tick - i }))
  const latest = bills[0]
  // Every new bill adds to today's sales.
  const cycle = BILLS.reduce((sum, bill) => sum + bill.amount, 0)
  let sales = 48250 + Math.floor(tick / BILLS.length) * cycle
  for (let k = tick - (tick % BILLS.length) + 1; k <= tick; k++) sales += BILLS[k % BILLS.length].amount
  const shown = useCountUp(sales)
  const line = bars.map((h, i) => `${(i / (bars.length - 1)) * 100},${40 - (h / 100) * 34}`).join(' ')

  return <div className="pg-scene" ref={sceneRef} aria-hidden="true">
    <div className="pg-rig">
      <div className="pg-laptop">
        <div className="pg-screen">
          <div className="pg-screen-bar"><span/><span/><span/><em>app.billket.com</em></div>
          <div className="pg-screen-body">
            <div className="pg-kpi is-main"><small>Today’s sales</small><b>{rupees(shown)}</b><span className="pg-live"><i/> Live</span></div>
            <div className="pg-kpi"><small>To collect</small><b>₹1,24,300</b><svg viewBox="0 0 100 40" preserveAspectRatio="none"><polyline points={line}/></svg></div>
            <div className="pg-bars">{bars.map((h, i) => <span key={i} style={{ height: `${h}%` }}/>)}</div>
            <div className="pg-feed">{bills.map((bill, i) => <div key={bill.key} className={i === 0 ? 'is-new' : ''}>
              <span className="pg-feed-icon"><ReceiptIndianRupee size={11}/></span>
              <span className="pg-feed-who"><b>INV-0{bill.number}</b><small>{bill.who}</small></span>
              <span className="pg-feed-amt">{rupees(bill.amount)}<small>{bill.mode}</small></span>
            </div>)}</div>
          </div>
          <span className="pg-screen-glare"/>
        </div>
        <div className="pg-base"><span/></div>
      </div>

      <div className="pg-phone">
        <div className="pg-phone-notch"/>
        <div className="pg-phone-body">
          <small>New bill</small>
          <b key={tick}>{rupees(latest.amount)}</b>
          <span className="pg-phone-paid"><CheckCircle2 size={11}/> Paid · {latest.mode}</span>
          <div className="pg-phone-lines"><i/><i/><i/></div>
        </div>
      </div>
      <svg className="pg-beam" viewBox="0 0 200 120">
        <path id="pg-beam-path" d="M18 100 C 70 110, 120 40, 186 26"/>
        {[0, 0.8, 1.6].map(begin => <circle key={begin} r={3.2 - begin}><animateMotion dur="2.4s" begin={`${begin}s`} repeatCount="indefinite"><mpath href="#pg-beam-path"/></animateMotion></circle>)}
      </svg>

      <div className="pg-coin"><div className="pg-coin-spin">
        {Array.from({ length: 12 }, (_, i) => <i key={i} className="pg-coin-edge" style={{ '--i': i / 11 } as CSSProperties}/>)}
        <div className="pg-coin-face is-front"><span>₹</span></div>
        <div className="pg-coin-face is-back"><span>B</span></div>
      </div></div>

      <div className="pg-float is-gst"><span className="pg-float-icon">%</span><span><small>GST split</small><b>CGST + SGST 18%</b></span></div>
      <div className="pg-float is-paid"><CheckCircle2 size={15}/><span><small>Payment in</small><b>{rupees(latest.amount)} · {latest.mode}</b></span></div>
      <div className="pg-float is-gstr"><FileCheck2 size={15}/><span><small>Returns</small><b>GSTR-1 ready</b></span></div>
    </div>
    <div className="pg-shadow"/>
  </div>
}

/** Rolls a number up to its new value, like a live counter. */
function useCountUp(target: number) {
  const [value, setValue] = useState(target)
  const from = useRef(target)
  useEffect(() => {
    const begin = from.current
    if (begin === target) return
    let frame = 0
    const start = performance.now()
    const step = (now: number) => {
      const t = reducedMotion() ? 1 : Math.min(1, (now - start) / 900)
      setValue(begin + (target - begin) * (1 - Math.pow(1 - t, 3)))
      if (t < 1) frame = requestAnimationFrame(step); else from.current = target
    }
    frame = requestAnimationFrame(step)
    return () => cancelAnimationFrame(frame)
  }, [target])
  return value
}
