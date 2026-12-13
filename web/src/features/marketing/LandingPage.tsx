import { useEffect, useMemo, useRef, useState, type CSSProperties, type KeyboardEvent, type PointerEvent, type ReactNode } from 'react'
import { Link } from 'react-router-dom'
import { appLink } from '../../lib/sites'
import { QRCodeSVG } from 'qrcode.react'
import {
  ArrowDownLeft, ArrowRight, ArrowUpRight, BarChart3, Barcode, Boxes, Building2, Check, CloudUpload, Fingerprint, Landmark, LayoutDashboard,
  Menu, MessageCircle, Minus, Monitor, Package, Plus, ReceiptIndianRupee, RefreshCw, ShieldCheck, Smartphone, Trash2, Undo2, Users, X,
} from 'lucide-react'
import { computeDemoInvoice, PLANS, PLAY_STORE_URL, type DemoLine } from './marketingData'
import './LandingPage.css'

const inr = new Intl.NumberFormat('en-IN', { style: 'currency', currency: 'INR', maximumFractionDigits: 2 })
const money = (paise: number) => inr.format(paise / 100)
const COPYRIGHT_YEAR = new Date().getFullYear()
const prefersReducedMotion = () => typeof window !== 'undefined' && !!window.matchMedia?.('(prefers-reduced-motion: reduce)').matches

export function LandingPage({ signedIn = false }: { signedIn?: boolean }) {
  const [scrolled, setScrolled] = useState(false)
  const [menuOpen, setMenuOpen] = useState(false)
  useReveal()
  useEffect(() => {
    const onScroll = () => setScrolled(window.scrollY > 12)
    onScroll()
    window.addEventListener('scroll', onScroll, { passive: true })
    return () => window.removeEventListener('scroll', onScroll)
  }, [])
  useEffect(() => { document.title = 'Billket — GST billing, inventory & payments for Indian businesses' }, [])

  const appHref = appLink(signedIn ? '/' : '/login')
  const appLabel = signedIn ? 'Open dashboard' : 'Sign in'
  const navItems = [['#features', 'Features'], ['#demo', 'Try GST'], ['#pricing', 'Pricing'], ['#faq', 'FAQ']]

  return <div className="landing">
    <a className="skip-link" href="#main">Skip to content</a>
    <header className={`lp-nav ${scrolled ? 'is-scrolled' : ''} ${menuOpen ? 'is-open' : ''}`}>
      <div className="lp-nav-inner">
        <a href="#top" className="lp-logo" aria-label="Billket home"><img src="/billket-logo.png" alt=""/><span>Bill<em>ket</em></span></a>
        <nav className="lp-nav-links" aria-label="Primary">{navItems.map(([href, label]) => <a key={href} href={href} onClick={() => setMenuOpen(false)}>{label}</a>)}<Link to="/docs" onClick={() => setMenuOpen(false)}>Docs</Link></nav>
        <div className="lp-nav-actions">
          <a href={appHref} className="lp-nav-signin">{appLabel}</a>
          <a href={PLAY_STORE_URL} target="_blank" rel="noopener noreferrer" className="lp-btn lp-btn-dark lp-btn-sm">Get the app</a>
          <button className="lp-menu-toggle" aria-label={menuOpen ? 'Close menu' : 'Open menu'} aria-expanded={menuOpen} onClick={() => setMenuOpen(open => !open)}>{menuOpen ? <X size={20}/> : <Menu size={20}/>}</button>
        </div>
      </div>
    </header>

    <main id="main">
      <Hero appHref={appHref} signedIn={signedIn} />
      <InvoicePaymentStory />
      <Marquee />
      <Stats />
      <GstDemo />
      <FeatureTabs />
      <Bento />
      <SyncSection appHref={appHref} />
      <Pricing signedIn={signedIn} />
      <Faq />
      <FinalCta appHref={appHref} />
    </main>

    <footer className="lp-footer">
      <div className="lp-container lp-footer-inner">
        <div className="lp-footer-brand"><a href="#top" className="lp-logo"><img src="/billket-logo.png" alt=""/><span>Bill<em>ket</em></span></a><p>Business, in balance. GST billing, inventory and payments for Indian businesses — on your phone and on the web.</p></div>
        <div className="lp-footer-cols">
          <div><b>Product</b><a href="#features">Features</a><a href="#demo">GST calculator</a><a href="#pricing">Pricing</a><a href="#faq">FAQ</a></div>
          <div><b>Get Billket</b><a href={PLAY_STORE_URL} target="_blank" rel="noopener noreferrer">Android app</a><span className="lp-muted-link">iPhone app · coming soon</span><a href={appHref}>{signedIn ? 'Web dashboard' : 'Web sign in'}</a></div>
          <div><b>Help</b><Link to="/docs">Billket Docs</Link><Link to="/docs/getting-started/quickstart">Quickstart</Link><Link to="/docs/troubleshooting/connection-problems">Troubleshooting</Link><Link to="/docs/changelog">What's new</Link></div>
          <div><b>Legal</b><Link to="/privacy">Privacy Policy</Link><Link to="/terms">Terms of Service</Link><Link to="/account-deletion">Delete your account</Link></div>
        </div>
      </div>
      <div className="lp-container lp-footer-base"><span>© {COPYRIGHT_YEAR} Billket. Made for Indian businesses.</span><span>Prices in INR, billed annually.</span></div>
    </footer>
  </div>
}

/* ------------------------------------------------------------------ */
/* Hero                                                                */
/* ------------------------------------------------------------------ */
function Hero({ appHref, signedIn }: { appHref: string; signedIn: boolean }) {
  const stage = useRef<HTMLDivElement>(null)
  const onMove = (event: PointerEvent<HTMLElement>) => {
    if (event.pointerType !== 'mouse' || prefersReducedMotion() || !stage.current) return
    const rect = event.currentTarget.getBoundingClientRect()
    const x = (event.clientX - rect.left) / rect.width - 0.5
    const y = (event.clientY - rect.top) / rect.height - 0.5
    stage.current.style.setProperty('--rx', `${(-y * 6).toFixed(2)}deg`)
    stage.current.style.setProperty('--ry', `${(x * 8).toFixed(2)}deg`)
    stage.current.style.setProperty('--px', `${(x * 18).toFixed(1)}px`)
    stage.current.style.setProperty('--py', `${(y * 14).toFixed(1)}px`)
  }
  const onLeave = () => { for (const key of ['--rx', '--ry', '--px', '--py']) stage.current?.style.setProperty(key, '0') }

  return <section id="top" className="lp-hero" onPointerMove={onMove} onPointerLeave={onLeave}>
    <div className="lp-hero-glow" aria-hidden="true"/>
    <div className="lp-container lp-hero-inner">
      <div className="lp-hero-copy">
        <span className="lp-pill lp-hero-pill"><ReceiptIndianRupee size={14}/> GST billing · Inventory · Payments</span>
        <h1>Run your business.<br/><span className="lp-gradient-text">Not your paperwork.</span></h1>
        <p className="lp-lead">Billket brings GST invoices, stock, parties, payments and compliance into one beautifully simple app — on your phone and on the web, always in sync.</p>
        <div className="lp-hero-ctas">
          <a href={appHref} className="lp-btn lp-btn-hero"><Monitor className="lp-btn-hero-icon" size={20} strokeWidth={2.2} aria-hidden="true"/>{signedIn ? 'Open dashboard' : 'Use Billket on the web'} <ArrowRight className="lp-btn-hero-arrow" size={18} aria-hidden="true"/></a>
          <StoreButtons/>
        </div>
      </div>
      <div className="lp-stage" ref={stage} aria-hidden="true">
        <div className="lp-stage-tilt">
          <BrowserMock/>
          <PhoneMock/>
          <div className="lp-float lp-float-a"><span className="lp-float-icon is-green"><ArrowDownLeft size={15}/></span><span><b>Payment received</b><small>₹12,400 · UPI</small></span></div>
          <div className="lp-float lp-float-b"><span className="lp-float-icon is-brand"><ShieldCheck size={15}/></span><span><b>IRN generated</b><small>e-Invoice · INV-0142</small></span></div>
          <div className="lp-float lp-float-c"><span className="lp-float-icon is-amber"><Package size={15}/></span><span><b>Low stock</b><small>3 items need restock</small></span></div>
        </div>
      </div>
    </div>
  </section>
}

/* ------------------------------------------------------------------ */
/* Invoice to payment illustration                                     */
/* ------------------------------------------------------------------ */
function InvoicePaymentStory() {
  return <section className="lp-invoice-story lp-section" aria-labelledby="lp-invoice-story-title">
    <div className="lp-container">
      <div className="lp-invoice-story-head" data-reveal>
        <span className="lp-kicker">From first bill to paid</span>
        <h2 id="lp-invoice-story-title">The whole sale,<br/><span className="lp-gradient-text">beautifully in hand.</span></h2>
        <p className="lp-lead">Create an invoice, share it with your customer, then keep the payment status clear in Billket.</p>
      </div>
      <div className="lp-invoice-flow" aria-label="Illustration showing an invoice being created, shared, and marked paid">
        <article className="lp-flow-step lp-flow-invoice" data-reveal>
          <div className="lp-flow-step-label"><span>01</span><b>Create invoice</b></div>
          <div className="lp-flow-paper">
            <div className="lp-flow-paper-top"><span className="lp-flow-brand-mark"><ReceiptIndianRupee size={16}/></span><span className="lp-flow-status">TAX INVOICE</span></div>
            <b className="lp-flow-invoice-title">Invoice <span>INV-0048</span></b>
            <div className="lp-flow-line"><span>Everyday essentials</span><b>₹7,500</b></div>
            <div className="lp-flow-line"><span>GST</span><b>₹900</b></div>
            <div className="lp-flow-total"><span>Total amount</span><b>₹8,400</b></div>
          </div>
          <p>Make a clear GST bill with the details your customer needs.</p>
        </article>
        <div className="lp-flow-connector" aria-hidden="true"><span/><ArrowRight size={18}/></div>
        <article className="lp-flow-step lp-flow-share" data-reveal>
          <div className="lp-flow-step-label"><span>02</span><b>Share with customer</b></div>
          <div className="lp-flow-share-card">
            <div className="lp-flow-chat-icon"><MessageCircle size={20}/></div>
            <div className="lp-flow-message"><b>Invoice ready to share</b><span>INV-0048 · ₹8,400</span></div>
            <span className="lp-flow-send"><ArrowUpRight size={17}/></span>
          </div>
          <div className="lp-flow-share-caption"><span/><span>Invoice details, ready to send</span></div>
          <p>Send the invoice digitally and keep it connected to the sale.</p>
        </article>
        <div className="lp-flow-connector" aria-hidden="true"><span/><ArrowRight size={18}/></div>
        <article className="lp-flow-step lp-flow-paid" data-reveal>
          <div className="lp-flow-step-label"><span>03</span><b>Track payment</b></div>
          <div className="lp-flow-payment-card">
            <span className="lp-flow-check"><Check size={19}/></span>
            <small>PAYMENT RECORDED</small>
            <b>₹8,400</b>
            <span className="lp-flow-method"><span/> UPI · Full payment</span>
          </div>
          <p>See what’s paid and what’s still due, right beside the invoice.</p>
        </article>
      </div>
    </div>
  </section>
}

function BrowserMock() {
  const bars = [38, 52, 44, 66, 58, 82, 74]
  return <div className="lp-browser">
    <div className="lp-browser-bar"><i/><i/><i/><span>app.billket</span></div>
    <div className="lp-browser-body">
      <div className="lp-mini-side">{[LayoutDashboard, ReceiptIndianRupee, Users, Boxes, Landmark, BarChart3].map((Icon, index) => <span key={index} className={index === 0 ? 'is-active' : ''}><Icon size={13}/></span>)}</div>
      <div className="lp-mini-main">
        <div className="lp-mini-title"><b>Good morning</b><span>Overview</span></div>
        <div className="lp-mini-cards"><div className="is-hero"><small>This month</small><b>₹4,82,350</b></div><div><small>Invoices</small><b>128</b></div><div><small>Products</small><b>342</b></div></div>
        <div className="lp-mini-chart">{bars.map((height, index) => <span key={index} style={{ '--h': `${height}%`, '--d': `${index * 70}ms` } as CSSProperties}/>)}</div>
      </div>
    </div>
  </div>
}

function PhoneMock() {
  const rows = [['Sharma Traders', '₹8,260', 'Paid'], ['Gupta Kirana', '₹3,540', 'Due'], ['Mehta & Sons', '₹14,880', 'Paid']]
  return <div className="lp-phone">
    <div className="lp-phone-notch"/>
    <div className="lp-phone-screen">
      <div className="lp-phone-head"><span>billket</span><i/></div>
      <div className="lp-phone-hero"><small>Today's sales</small><b>₹26,680</b><span><ArrowUpRight size={11}/> 12 invoices</span></div>
      <div className="lp-phone-actions"><span><ReceiptIndianRupee size={13}/>Sale</span><span><ArrowDownLeft size={13}/>Pay in</span><span><Package size={13}/>Item</span></div>
      <div className="lp-phone-list">{rows.map(([name, amount, status]) => <div key={name}><span className="lp-phone-avatar">{name[0]}</span><span><b>{name}</b><small>Tax invoice</small></span><span className="lp-phone-amt"><b>{amount}</b><small className={status === 'Paid' ? 'is-paid' : 'is-due'}>{status}</small></span></div>)}</div>
      <div className="lp-phone-tab"><span/><span/><b><Plus size={14}/></b><span/><span/></div>
    </div>
  </div>
}

/* ------------------------------------------------------------------ */
/* Store buttons                                                       */
/* ------------------------------------------------------------------ */
export function StoreButtons({ tone = 'dark' }: { tone?: 'dark' | 'light' }) {
  return <div className={`lp-stores lp-stores-${tone}`}>
    <a className="lp-store" href={PLAY_STORE_URL} target="_blank" rel="noopener noreferrer" aria-label="Get Billket on Google Play">
      <svg viewBox="0 0 24 26" width="22" height="24" aria-hidden="true"><path fill="#00d7fe" d="M1.1.6C.8.9.6 1.4.6 2v22c0 .6.2 1.1.5 1.4l.1.1L13.5 13.1v-.3L1.2.5z"/><path fill="#ffce00" d="m17.6 17.3-4.1-4.2v-.3l4.1-4.1h.1l4.9 2.8c1.4.8 1.4 2.1 0 2.9l-4.9 2.8z"/><path fill="#ff3a44" d="M17.7 17.2 13.5 13 1.1 25.4c.5.5 1.2.5 2.1.1l14.5-8.3"/><path fill="#00f076" d="M17.7 8.8 3.2.6C2.3.1 1.6.1 1.1.6L13.5 13z"/></svg>
      <span><small>GET IT ON</small><b>Google Play</b></span>
    </a>
    <span className="lp-store is-soon" role="img" aria-label="App Store version coming soon">
      <svg viewBox="0 0 24 24" width="22" height="22" aria-hidden="true"><path fill="currentColor" d="M16.4 12.6c0-2.6 2.1-3.8 2.2-3.9-1.2-1.8-3.1-2-3.7-2-1.6-.2-3.1.9-3.9.9-.8 0-2-.9-3.4-.9-1.7 0-3.3 1-4.2 2.6-1.8 3.1-.5 7.7 1.3 10.2.8 1.2 1.8 2.6 3.1 2.6 1.2 0 1.7-.8 3.2-.8s1.9.8 3.2.8c1.3 0 2.2-1.2 3-2.4.9-1.4 1.3-2.7 1.3-2.8-.1 0-2.6-1-2.6-4.3zM13.9 4.9c.7-.8 1.1-1.9 1-3-1 0-2.1.7-2.8 1.5-.6.7-1.2 1.8-1 2.9 1 .1 2.1-.6 2.8-1.4z"/></svg>
      <span><small>COMING SOON</small><b>App Store</b></span>
    </span>
  </div>
}

/* ------------------------------------------------------------------ */
/* Marquee & stats                                                     */
/* ------------------------------------------------------------------ */
function Marquee() {
  const items = ['GST invoices', 'e-Invoice IRN', 'e-Way bills', 'GSTR-1 & 3B', 'HSN summary', 'Barcode scanning', 'Tally XML export', 'Multi-device sync', 'Staff roles & PIN', 'Cloud backup', 'Recycle bin', 'Payment reminders', 'Delivery challans', 'Purchase orders']
  return <section className="lp-marquee" aria-label="Billket capabilities">
    <div className="lp-marquee-track">{[0, 1].map(copy => <ul key={copy} aria-hidden={copy === 1}>{items.map(item => <li key={item}><span/>{item}</li>)}</ul>)}</div>
  </section>
}

function Stats() {
  const stats = [
    { value: 11, suffix: '', label: 'transaction types', detail: 'Sales to debit notes' },
    { value: 14, suffix: '', label: 'built-in reports', detail: 'P&L to GSTR-3B' },
    { value: 5, suffix: '', label: 'GST slabs handled', detail: '0, 5, 12, 18 & 28%' },
    { value: 12, suffix: 'h', label: 'recycle bin', detail: 'Undo accidental deletes' },
  ]
  return <section className="lp-stats lp-container" data-reveal>
    {stats.map(stat => <div key={stat.label} className="lp-stat"><CountUp value={stat.value} suffix={stat.suffix}/><b>{stat.label}</b><span>{stat.detail}</span></div>)}
  </section>
}

function CountUp({ value, suffix }: { value: number; suffix: string }) {
  const ref = useRef<HTMLSpanElement>(null)
  const [shown, setShown] = useState(() => prefersReducedMotion() ? value : 0)
  useEffect(() => {
    const node = ref.current
    if (!node || prefersReducedMotion() || typeof IntersectionObserver === 'undefined') { setShown(value); return }
    let frame = 0
    const observer = new IntersectionObserver(entries => {
      if (!entries[0]?.isIntersecting) return
      observer.disconnect()
      const start = performance.now()
      const tick = (now: number) => {
        const progress = Math.min(1, (now - start) / 1100)
        setShown(Math.round(value * (1 - Math.pow(1 - progress, 3))))
        if (progress < 1) frame = requestAnimationFrame(tick)
      }
      frame = requestAnimationFrame(tick)
    }, { threshold: 0.6 })
    observer.observe(node)
    return () => { observer.disconnect(); cancelAnimationFrame(frame) }
  }, [value])
  return <span ref={ref} className="lp-stat-value" aria-label={`${value}${suffix}`}>{shown}{suffix}</span>
}

/* ------------------------------------------------------------------ */
/* Interactive GST demo                                                */
/* ------------------------------------------------------------------ */
const GST_RATES = [0, 5, 12, 18, 28]
let demoId = 3

function GstDemo() {
  const [lines, setLines] = useState<DemoLine[]>([
    { id: '1', name: 'Basmati rice 5 kg', qty: '2', rate: '640', gst: 5 },
    { id: '2', name: 'Mixer grinder', qty: '1', rate: '3299', gst: 18 },
  ])
  const [interState, setInterState] = useState(false)
  // "Including GST": the rate already has GST in it, so the bill is just quantity × rate, with no GST shown.
  const [inclusive, setInclusive] = useState(false)
  const totals = useMemo(() => computeDemoInvoice(lines, interState), [lines, interState])
  const lineAmount = (line: DemoLine) => Math.round((Number(line.qty) || 0) * (Number(line.rate) || 0) * 100)
  const inclusiveTotal = lines.reduce((sum, line) => sum + lineAmount(line), 0)
  const update = (id: string, patch: Partial<DemoLine>) => setLines(current => current.map(line => line.id === id ? { ...line, ...patch } : line))

  return <section id="demo" className="lp-section lp-demo">
    <div className="lp-container">
      <SectionHead kicker="Try it" title={<>GST, calculated<br/>as fast as you type.</>} lead="Change a quantity, a price or a tax slab and watch the invoice update. Billket does this on every bill — CGST, SGST and IGST split for you."/>
      <div className="lp-demo-grid" data-reveal>
        <div className="lp-demo-editor">
          <div className="lp-demo-toolbar">
            <span className="lp-demo-label">Rates are</span>
            <div className="lp-segment" role="radiogroup" aria-label="Rates are">
              <button role="radio" aria-checked={!inclusive} className={!inclusive ? 'is-on' : ''} onClick={() => setInclusive(false)}>Excluding GST</button>
              <button role="radio" aria-checked={inclusive} className={inclusive ? 'is-on' : ''} onClick={() => setInclusive(true)}>Including GST</button>
            </div>
          </div>
          {!inclusive && <div className="lp-demo-toolbar">
            <span className="lp-demo-label">Supply type</span>
            <div className="lp-segment" role="radiogroup" aria-label="Supply type">
              <button role="radio" aria-checked={!interState} className={!interState ? 'is-on' : ''} onClick={() => setInterState(false)}>Within state</button>
              <button role="radio" aria-checked={interState} className={interState ? 'is-on' : ''} onClick={() => setInterState(true)}>Other state</button>
            </div>
          </div>}
          {lines.map((line, index) => <fieldset key={line.id} className="lp-demo-line">
            <legend className="sr-only">Item {index + 1}</legend>
            <label className="lp-field lp-field-name"><span>Item</span><input value={line.name} onChange={event => update(line.id, { name: event.target.value })} placeholder="Item name"/></label>
            <label className="lp-field"><span>Qty</span><input inputMode="decimal" value={line.qty} onChange={event => update(line.id, { qty: event.target.value.replace(/[^\d.]/g, '') })}/></label>
            <label className="lp-field"><span>Rate ₹</span><input inputMode="decimal" value={line.rate} onChange={event => update(line.id, { rate: event.target.value.replace(/[^\d.]/g, '') })}/></label>
            {!inclusive && <div className="lp-field lp-field-gst"><span id={`gst-${line.id}`}>GST</span><div className="lp-chips" role="radiogroup" aria-labelledby={`gst-${line.id}`}>{GST_RATES.map(rate => <button key={rate} role="radio" aria-checked={line.gst === rate} className={line.gst === rate ? 'is-on' : ''} onClick={() => update(line.id, { gst: rate })}>{rate}%</button>)}</div></div>}
            {lines.length > 1 && <button className="lp-demo-remove" aria-label={`Remove ${line.name || 'item'}`} onClick={() => setLines(current => current.filter(item => item.id !== line.id))}><Minus size={15}/></button>}
          </fieldset>)}
          {lines.length < 4 && <button className="lp-demo-add" onClick={() => setLines(current => [...current, { id: String(demoId++), name: '', qty: '1', rate: '', gst: 18 }])}><Plus size={15}/> Add item</button>}
        </div>
        <div className="lp-demo-invoice" aria-live="polite">
          <div className="lp-inv-head"><div><span className="lp-inv-brand">billket</span><small>Tax invoice · INV-0001</small></div><span className="lp-inv-badge">{inclusive ? 'GST included' : interState ? 'Inter-state' : 'Intra-state'}</span></div>
          <div className="lp-inv-lines">{lines.map(line => {
            const amount = inclusive ? lineAmount(line) : computeDemoInvoice([line], interState).total
            return <div key={line.id}><span><b>{line.name || 'Untitled item'}</b><small>{Number(line.qty) || 0} × {money(Math.round((Number(line.rate) || 0) * 100))}{inclusive ? '' : ` · GST ${line.gst}%`}</small></span><b>{money(amount)}</b></div>
          })}</div>
          <dl className="lp-inv-totals">
            {inclusive ? null : <><div><dt>Taxable value</dt><dd>{money(totals.taxable)}</dd></div>
            {interState ? <div className="lp-tax-row"><dt>IGST</dt><dd>{money(totals.igst)}</dd></div> : <><div className="lp-tax-row"><dt>CGST</dt><dd>{money(totals.cgst)}</dd></div><div className="lp-tax-row"><dt>SGST</dt><dd>{money(totals.sgst)}</dd></div></>}</>}
            <div className="lp-inv-grand"><dt>Total</dt><dd>{money(inclusive ? inclusiveTotal : totals.total)}</dd></div>
          </dl>
          <p className="lp-inv-note">Illustrative calculator. Real invoices follow your business’s GST settings, discounts and rounding in Billket.</p>
        </div>
      </div>
    </div>
  </section>
}

/* ------------------------------------------------------------------ */
/* Feature tabs                                                        */
/* ------------------------------------------------------------------ */
const FEATURE_TABS = [
  { id: 'sell', label: 'Sell', icon: ReceiptIndianRupee, title: 'Bill in seconds, look professional every time.', points: ['GST and non-GST invoices with your logo and signature', 'Estimates, sales orders and delivery challans that convert to bills', 'Sales returns and credit notes', 'Print, or share on WhatsApp with a payment QR'] },
  { id: 'stock', label: 'Stock', icon: Boxes, title: 'Know what’s on the shelf without counting it.', points: ['Item catalogue with HSN, GST rate and units', 'Barcode scanning with the camera or a USB/Bluetooth scanner', 'Low-stock alerts before you run out', 'Restock and price updates in a single sheet'] },
  { id: 'money', label: 'Money', icon: Landmark, title: 'Every rupee in, every rupee out.', points: ['Payments in and out against invoices', 'Expenses and purchase bills', 'Cash & bank hub with cheque tracking', 'Receivables, payables and payment reminders'] },
  { id: 'comply', label: 'Comply', icon: ShieldCheck, title: 'GST compliance without the late nights.', points: ['e-Invoice IRN generation with signed QR', 'e-Way bills for goods movement', 'GSTR-1, GSTR-3B, GSTR-2B and HSN summaries', 'Tally XML export for your accountant'] },
] as const

function FeatureTabs() {
  const [active, setActive] = useState(0)
  const refs = useRef<(HTMLButtonElement | null)[]>([])
  const onKey = (event: KeyboardEvent<HTMLDivElement>) => {
    if (!['ArrowRight', 'ArrowLeft', 'Home', 'End'].includes(event.key)) return
    event.preventDefault()
    const next = event.key === 'Home' ? 0 : event.key === 'End' ? FEATURE_TABS.length - 1 : (active + (event.key === 'ArrowRight' ? 1 : -1) + FEATURE_TABS.length) % FEATURE_TABS.length
    setActive(next)
    refs.current[next]?.focus()
  }
  const tab = FEATURE_TABS[active]
  return <section id="features" className="lp-section lp-features">
    <div className="lp-container">
      <SectionHead kicker="Features" title={<>Everything your counter needs.<br/><span className="lp-muted-title">Nothing it doesn’t.</span></>}/>
      <div className="lp-tabs" role="tablist" aria-label="Billket features" onKeyDown={onKey} data-reveal>
        {FEATURE_TABS.map((item, index) => <button key={item.id} ref={node => { refs.current[index] = node }} role="tab" id={`tab-${item.id}`} aria-selected={index === active} aria-controls={`panel-${item.id}`} tabIndex={index === active ? 0 : -1} className={index === active ? 'is-on' : ''} onClick={() => setActive(index)}><item.icon size={17}/>{item.label}</button>)}
      </div>
      <div className="lp-tab-panel" role="tabpanel" id={`panel-${tab.id}`} aria-labelledby={`tab-${tab.id}`} key={tab.id}>
        <div className="lp-tab-copy"><h3>{tab.title}</h3><ul>{tab.points.map(point => <li key={point}><span><Check size={14}/></span>{point}</li>)}</ul></div>
        <div className="lp-tab-visual" aria-hidden="true"><FeatureVisual id={tab.id}/></div>
      </div>
    </div>
  </section>
}

function FeatureVisual({ id }: { id: string }) {
  if (id === 'sell') return <div className="fv fv-sell"><div className="fv-doc"><div className="fv-doc-head"><b>Tax invoice</b><span>INV-0142</span></div><div className="fv-doc-row"><span>Bill to</span><b>Sharma Traders</b></div><div className="fv-doc-items">{[['LED bulb 9W', '₹1,180'], ['Extension board', '₹2,360'], ['Copper wire 90m', '₹4,720']].map(([name, amount]) => <div key={name}><span>{name}</span><b>{amount}</b></div>)}</div><div className="fv-doc-total"><span>Total</span><b>₹8,260.00</b></div></div><div className="fv-share"><MessageCircle size={16}/> Shared on WhatsApp</div></div>
  if (id === 'stock') return <div className="fv fv-stock">{[['Basmati rice 5 kg', 42, 'good'], ['Sunflower oil 1 L', 6, 'low'], ['Toor dal 1 kg', 0, 'out'], ['Tea 500 g', 28, 'good']].map(([name, qty, state]) => <div key={String(name)} className="fv-stock-row"><span className="fv-stock-icon"><Package size={15}/></span><span><b>{name}</b><small>HSN 1006 · GST 5%</small></span><span className={`fv-badge is-${state}`}>{state === 'out' ? 'Out' : `${qty} in stock`}</span></div>)}<div className="fv-scan"><Barcode size={18}/> Scan to add</div></div>
  if (id === 'money') return <div className="fv fv-money"><div className="fv-money-cards"><div className="is-in"><ArrowDownLeft size={16}/><small>Money in</small><b>₹2,48,600</b></div><div className="is-out"><ArrowUpRight size={16}/><small>Money out</small><b>₹1,12,450</b></div></div>{[['Gupta Kirana', 'UPI', '+₹3,540', true], ['Electricity bill', 'Bank', '−₹4,200', false], ['Mehta & Sons', 'Cheque', '+₹14,880', true]].map(([name, mode, amount, inward]) => <div key={String(name)} className="fv-money-row"><span className={inward ? 'is-in' : 'is-out'}>{inward ? <ArrowDownLeft size={14}/> : <ArrowUpRight size={14}/>}</span><span><b>{name}</b><small>{mode}</small></span><b className={inward ? 'is-in' : ''}>{amount}</b></div>)}</div>
  return <div className="fv fv-comply"><div className="fv-irn"><div><small>IRN</small><b>a5c9…e71f</b><span><ShieldCheck size={14}/> Signed by NIC</span></div><QRCodeSVG value="Billket e-Invoice preview" size={86} bgColor="transparent" fgColor="#0b1020" /></div><div className="fv-returns">{['GSTR-1', 'GSTR-3B', 'GSTR-2B', 'HSN'].map(name => <span key={name}><Check size={13}/> {name}</span>)}</div><div className="fv-ewb"><b>e-Way bill</b><span>Valid till tomorrow, 11:59 PM</span></div></div>
}

/* ------------------------------------------------------------------ */
/* Bento                                                               */
/* ------------------------------------------------------------------ */
function Bento() {
  return <section className="lp-section lp-bento-section">
    <div className="lp-container">
      <SectionHead kicker="Built for India" title={<>Built for how India<br/>does business.</>}/>
      <div className="lp-bento">
        <article className="lp-tile lp-tile-wide lp-tile-dark" data-reveal><RefreshCw size={22}/><h3>Your books, kept in one place.</h3><p>Every bill, payment and stock change is saved to Billket’s servers as you work, so your phones and the web always show the same figures. Billket needs an internet connection (Wi-Fi or mobile data) to work.</p></article>
        <article className="lp-tile" data-reveal><BarChart3 size={22}/><h3>14 reports, zero spreadsheets</h3><p>P&amp;L, balance sheet, cash flow, day book, party statements and bill-wise profit.</p></article>
        <article className="lp-tile" data-reveal><Users size={22}/><h3>Staff with their own PIN</h3><p>Give your team access with role-based permissions — they see only what they need.</p></article>
        <article className="lp-tile" data-reveal><Fingerprint size={22}/><h3>Locked to you</h3><p>App PIN and biometric unlock keep your books private on a shared phone.</p></article>
        <article className="lp-tile" data-reveal><CloudUpload size={22}/><h3>Backed up to the cloud</h3><p>Back up and restore your business data whenever you need to.</p></article>
        <article className="lp-tile" data-reveal><Undo2 size={22}/><h3>Deleted by mistake?</h3><p>Bills, parties and payments stay in the recycle bin for 12 hours.</p><span className="lp-tile-icon-bg" aria-hidden="true"><Trash2 size={64}/></span></article>
        <article className="lp-tile lp-tile-wide lp-tile-brand" data-reveal><Building2 size={22}/><h3>One login, many businesses.</h3><p>Run more than one shop or company and switch between them in a tap — each with its own GSTIN, invoices and stock.</p></article>
      </div>
    </div>
  </section>
}

/* ------------------------------------------------------------------ */
/* Sync                                                                */
/* ------------------------------------------------------------------ */
function SyncSection({ appHref }: { appHref: string }) {
  return <section className="lp-section lp-sync">
    <div className="lp-container lp-sync-inner">
      <div className="lp-sync-copy" data-reveal>
        <span className="lp-kicker">Phone + web</span>
        <h2>Bill at the counter.<br/>Review at your desk.</h2>
        <p className="lp-lead">Create an invoice on your phone and it appears on the web dashboard moments later. Same account, same business, same numbers — everywhere.</p>
        <ul className="lp-sync-points"><li><Smartphone size={18}/><span><b>Android app</b>Quick billing at the counter</span></li><li><Monitor size={18}/><span><b>Web workspace</b>Big-screen review of sales, stock, parties and GST</span></li><li><RefreshCw size={18}/><span><b>Multi-device sync</b>Changes flow both ways automatically</span></li></ul>
        <a href={appHref} className="lp-btn lp-btn-dark">Open the web workspace <ArrowRight size={16}/></a>
        <p className="lp-fine">Web workspace and multi-device sync are included from the Silver plan.</p>
      </div>
      <div className="lp-sync-visual" aria-hidden="true" data-reveal>
        <div className="lp-sync-device lp-sync-phone"><Smartphone size={26}/><b>INV-0143</b><span>₹6,490 · just now</span></div>
        <div className="lp-sync-line"><span/><span/><span/></div>
        <div className="lp-sync-device lp-sync-web"><Monitor size={26}/><b>INV-0143</b><span>Appeared on web</span></div>
      </div>
    </div>
  </section>
}

/* ------------------------------------------------------------------ */
/* Pricing                                                             */
/* ------------------------------------------------------------------ */
function Pricing({ signedIn }: { signedIn: boolean }) {
  return <section id="pricing" className="lp-section lp-pricing">
    <div className="lp-container">
      <SectionHead kicker="Pricing" title={<>Start free.<br/>Grow when you’re ready.</>} lead="Simple annual plans in rupees, plus 18% GST at payment. Buy or upgrade here on the web or in the app — whatever you paid for your current plan counts towards the next."/>
      <div className="lp-plans">{PLANS.map(plan => <article key={plan.tier} className={`lp-plan ${plan.badge === 'Most popular' ? 'is-featured' : ''}`} data-reveal>
        <header><h3>{plan.name}</h3>{plan.badge && <span className="lp-plan-badge">{plan.badge}</span>}</header>
        <div className="lp-plan-price"><b>{plan.price === 0 ? '₹0' : `₹${plan.price.toLocaleString('en-IN')}`}</b><span>{plan.price === 0 ? '/ year' : '/ year + GST'}</span></div>
        <p className="lp-plan-month">{plan.price === 0 ? 'Free forever' : `About ₹${Math.round(plan.price / 12).toLocaleString('en-IN')} a month`}</p>
        {plan.price === 0
          ? <a className="lp-btn lp-btn-outline" href={PLAY_STORE_URL} target="_blank" rel="noopener noreferrer">Start free in the app</a>
          : <a className={`lp-btn ${plan.badge === 'Most popular' ? 'lp-btn-brand' : 'lp-btn-outline'}`} href={appLink(`${signedIn ? '/subscription' : '/login'}?plan=${plan.tier}`)}>Choose {plan.name}</a>}
        <ul>{plan.features.map(feature => <li key={feature}><Check size={15}/>{feature}</li>)}{plan.web && <li className="is-web"><Monitor size={15}/>Web workspace access</li>}</ul>
      </article>)}</div>
      <p className="lp-plans-hint" aria-hidden="true">Swipe to see all {PLANS.length} plans →</p>
    </div>
  </section>
}

/* ------------------------------------------------------------------ */
/* FAQ                                                                 */
/* ------------------------------------------------------------------ */
const FAQS = [
  ['Is there really a free plan?', 'Yes. The Free plan includes GST and non-GST billing for up to 10 sales invoices and 10 purchases a year, 50 customers, 50 suppliers and 100 items. Upgrade whenever you outgrow it.'],
  ['Does Billket work without the internet?', 'No. Billket is an online service: bills, stock and payments are saved to Billket’s servers as you work, which is what keeps every phone and the web in step. You need a working internet connection, on Wi-Fi or mobile data, on both the app and the web. If the connection drops, Billket tells you straight away and waits for it to come back before you continue.'],
  ['Can I generate e-Invoices and e-Way bills?', 'Yes. Connect your NIC credentials and Billket generates the IRN with a signed QR code, plus e-Way bills for goods movement. These are included from the Silver plan.'],
  ['Can I use Billket on my computer?', 'Yes — sign in to the web workspace from any modern browser on Silver, Gold or Business Pro. There is no separate Windows app.'],
  ['Can my staff use it without seeing everything?', 'Yes. Add staff with their own mobile number and PIN, and choose what each role can see and do. Staff limits depend on your plan.'],
  ['Is there an iPhone app?', 'The iPhone app is coming soon. In the meantime, iPhone users on Silver and above can use the web workspace in Safari.'],
] as const

function Faq() {
  const [open, setOpen] = useState<number | null>(0)
  return <section id="faq" className="lp-section lp-faq">
    <div className="lp-container lp-faq-inner">
      <SectionHead kicker="FAQ" title="Questions, answered." align="left"/>
      <div className="lp-faq-list">{FAQS.map(([question, answer], index) => {
        const isOpen = open === index
        return <div key={question} className={`lp-faq-item ${isOpen ? 'is-open' : ''}`}>
          <h3><button aria-expanded={isOpen} aria-controls={`faq-${index}`} id={`faq-q-${index}`} onClick={() => setOpen(isOpen ? null : index)}>{question}<span className="lp-faq-icon"><Plus size={18}/></span></button></h3>
          <div className="lp-faq-answer" id={`faq-${index}`} role="region" aria-labelledby={`faq-q-${index}`}><div><p>{answer}</p></div></div>
        </div>
      })}</div>
    </div>
  </section>
}

/* ------------------------------------------------------------------ */
/* Final CTA                                                           */
/* ------------------------------------------------------------------ */
function FinalCta({ appHref }: { appHref: string }) {
  return <section className="lp-cta-section">
    <div className="lp-container">
      <div className="lp-cta" data-reveal>
        <div className="lp-cta-copy"><h2>Your next bill could take ten seconds.</h2><p>Download Billket, set up your business with your GSTIN, and send your first invoice today.</p><StoreButtons tone="light"/><a href={appHref} className="lp-cta-web">Or continue on the web <ArrowRight size={15}/></a></div>
        <div className="lp-cta-qr"><div className="lp-qr-card"><QRCodeSVG value={PLAY_STORE_URL} size={132} bgColor="#ffffff" fgColor="#0b1020" level="M" title="QR code to download Billket on Google Play"/></div><span>Scan to download<br/>on Android</span></div>
      </div>
    </div>
  </section>
}

/* ------------------------------------------------------------------ */
/* Helpers                                                             */
/* ------------------------------------------------------------------ */
function SectionHead({ kicker, title, lead, align = 'center' }: { kicker: string; title: ReactNode; lead?: string; align?: 'center' | 'left' }) {
  return <div className={`lp-section-head is-${align}`} data-reveal><span className="lp-kicker">{kicker}</span><h2>{title}</h2>{lead && <p className="lp-lead">{lead}</p>}</div>
}

function useReveal() {
  useEffect(() => {
    const nodes = Array.from(document.querySelectorAll<HTMLElement>('[data-reveal]'))
    if (prefersReducedMotion() || typeof IntersectionObserver === 'undefined') { nodes.forEach(node => node.classList.add('is-visible')); return }
    const observer = new IntersectionObserver(entries => {
      for (const entry of entries) if (entry.isIntersecting) { entry.target.classList.add('is-visible'); observer.unobserve(entry.target) }
    }, { threshold: 0.12, rootMargin: '0px 0px -40px 0px' })
    nodes.forEach(node => observer.observe(node))
    document.documentElement.classList.add('lp-reveal-ready')
    return () => { observer.disconnect(); document.documentElement.classList.remove('lp-reveal-ready') }
  }, [])
}
