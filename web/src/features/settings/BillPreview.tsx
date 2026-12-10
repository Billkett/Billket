import { useCallback, useEffect, useLayoutEffect, useMemo, useRef, useState, type CSSProperties, type KeyboardEvent, type PointerEvent, type RefObject } from 'react'
import { Eye, GripHorizontal, Maximize2, Minimize2, X } from 'lucide-react'
import type { Business, Invoice, InvoiceItem, Party } from '../../lib/api'
import { BILL_THEMES, billProfile, lookOf, type BillDesign } from '../../lib/billDesign'
import { useSyncLog } from '../../lib/syncLog'
import { DocumentSheet } from '../../components/print/PrintSheet'
import { invoiceSheet } from '../../components/print/invoiceSheet'
import './BillPreview.css'

// A made-up bill so every option has something to show (discount, HSN, two GST rates).
function sampleLine(name: string, hsn: string, unit: string, quantity: number, price: number, gstRate: number, discount = 0): InvoiceItem {
  const taxable = quantity * price - discount
  return { name, hsn, unit, quantity, price, gstRate, discount, taxable, tax: Math.round(taxable * gstRate / 100) }
}
const SAMPLE_LINES = [
  sampleLine('Basmati Rice 5 kg', '1006', 'bag', 2, 45000, 5),
  sampleLine('Steel Water Bottle 1 L', '7323', 'pc', 3, 29900, 18, 2000),
  sampleLine('A5 Ruled Notebook', '4820', 'pc', 10, 6000, 12),
]
const SAMPLE_PARTY: Party = { id: 'sample', name: 'Sharma Traders', phone: '98450 12345', gstin: '29ABCDE1234F1Z5', billingAddress: '14, 2nd Cross, Jayanagar', city: 'Bengaluru', state: 'Karnataka', pin: '560041', shippingAddress: 'Warehouse 3, Peenya Industrial Area, Bengaluru', openingBalance: 0 }

function sampleInvoice(business: Business): Invoice {
  const taxable = SAMPLE_LINES.reduce((sum, line) => sum + (line.taxable ?? 0), 0)
  const tax = SAMPLE_LINES.reduce((sum, line) => sum + (line.tax ?? 0), 0)
  const exact = taxable + tax
  const total = Math.round(exact / 100) * 100
  const today = new Date()
  const due = new Date(today.getTime() + 15 * 86_400_000)
  return {
    id: 'sample', number: `${business.invoicePrefix || 'INV-'}0042`, customerId: 'sample', customerName: SAMPLE_PARTY.name,
    date: today.toISOString(), dueDate: due.toISOString(), subtotal: taxable + 2000, discount: 2000, taxable, tax, cgst: Math.floor(tax / 2), sgst: tax - Math.floor(tax / 2), igst: 0,
    roundOff: total - exact, total, amountPaid: 100000, paymentMode: 'UPI', placeOfSupply: '29', status: 'Partially paid', notes: null, items: SAMPLE_LINES,
  }
}

type Point = { x: number; y: number }
const POS_KEY = 'billket.billPreview.pos'
const EDGE = 8

function readPos(): Point | null {
  try { const value = JSON.parse(sessionStorage.getItem(POS_KEY) ?? 'null') as Point | null; return value && Number.isFinite(value.x) && Number.isFinite(value.y) ? value : null } catch { return null }
}

/** Keeps the whole card on screen (or at least its title bar, when it is taller than the screen). */
function clampPos(point: Point, width: number, height: number): Point {
  const maxX = Math.max(EDGE, window.innerWidth - width - EDGE)
  const maxY = Math.max(EDGE, window.innerHeight - Math.min(height, window.innerHeight - EDGE * 2) - EDGE)
  return { x: Math.min(Math.max(point.x, EDGE), maxX), y: Math.min(Math.max(point.y, EDGE), maxY) }
}

/**
 * Small floating preview of a bill, bottom-left, while the Bill design card is on screen.
 * It draws the same sheet the invoice screen prints, from the unsaved choices.
 */
export function BillPreview({ business, design, logo, anchor }: { business: Business; design: BillDesign; logo: string | null; anchor: RefObject<HTMLElement | null> }) {
  const log = useSyncLog(business.id)
  const [inView, setInView] = useState(() => typeof IntersectionObserver === 'undefined')
  // On phones the preview starts folded into a button so it does not cover the form.
  const [mode, setMode] = useState<'small' | 'large' | 'hidden'>(() => (typeof window !== 'undefined' && window.innerWidth < 760 ? 'hidden' : 'small'))
  const [height, setHeight] = useState(0)
  const sheetRef = useRef<HTMLDivElement>(null)
  // Where the card was dragged to (top-left corner); null keeps its default corner.
  const floatRef = useRef<HTMLElement>(null)
  const [pos, setPos] = useState<Point | null>(() => (typeof window === 'undefined' ? null : readPos()))
  const drag = useRef<{ id: number; dx: number; dy: number } | null>(null)
  const [dragging, setDragging] = useState(false)

  const place = useCallback((point: Point | null) => {
    const node = floatRef.current
    const next = point && node ? clampPos(point, node.offsetWidth, node.offsetHeight) : point
    setPos(next)
    try { if (next) sessionStorage.setItem(POS_KEY, JSON.stringify(next)); else sessionStorage.removeItem(POS_KEY) } catch { /* storage full or blocked: position just is not remembered */ }
  }, [])

  const startDrag = (event: PointerEvent<HTMLElement>) => {
    if (event.button !== 0 || (event.target as HTMLElement).closest('button:not(.bp-grip)')) return
    const box = floatRef.current?.getBoundingClientRect()
    if (!box) return
    drag.current = { id: event.pointerId, dx: event.clientX - box.left, dy: event.clientY - box.top }
    event.currentTarget.setPointerCapture(event.pointerId)
    setDragging(true)
    event.preventDefault()
  }
  const moveDrag = (event: PointerEvent<HTMLElement>) => {
    const current = drag.current
    if (!current || current.id !== event.pointerId) return
    place({ x: event.clientX - current.dx, y: event.clientY - current.dy })
  }
  const endDrag = (event: PointerEvent<HTMLElement>) => {
    if (drag.current?.id !== event.pointerId) return
    drag.current = null
    setDragging(false)
  }
  const nudge = (event: KeyboardEvent<HTMLButtonElement>) => {
    const step = event.shiftKey ? 48 : 16
    const move: Record<string, Point> = { ArrowLeft: { x: -step, y: 0 }, ArrowRight: { x: step, y: 0 }, ArrowUp: { x: 0, y: -step }, ArrowDown: { x: 0, y: step } }
    if (event.key === 'Escape' || event.key === 'Home') { event.preventDefault(); place(null); return }
    const delta = move[event.key]
    const box = floatRef.current?.getBoundingClientRect()
    if (!delta || !box) return
    event.preventDefault()
    place({ x: box.left + delta.x, y: box.top + delta.y })
  }

  useEffect(() => {
    const node = anchor.current
    if (!node || typeof IntersectionObserver === 'undefined') return
    const observer = new IntersectionObserver(([entry]) => setInView(entry.isIntersecting), { threshold: 0.08 })
    observer.observe(node)
    return () => observer.disconnect()
  }, [anchor])

  // Changing any option replays a short highlight around the preview (a new key restarts the animation).
  const signature = JSON.stringify(design) + (logo ?? '').length

  const doc = useMemo(() => {
    const invoice = sampleInvoice(business)
    return invoiceSheet({ invoice, business, party: SAMPLE_PARTY, design, profile: billProfile(log.data?.records), logo, lines: SAMPLE_LINES })
  }, [business, design, logo, log.data])

  const look = lookOf(design.theme_style)
  const natural = look === 'compact' ? 302 : 794
  const boxWidth = mode === 'large' ? Math.max(260, Math.min(420, window.innerWidth - 52)) : 260
  const scale = Math.min(1, boxWidth / natural)
  const inset = Math.max(0, (boxWidth - natural * scale) / 2)

  useLayoutEffect(() => {
    const node = sheetRef.current
    if (!node) return
    const measure = () => setHeight(node.offsetHeight)
    measure()
    if (typeof ResizeObserver === 'undefined') return
    const observer = new ResizeObserver(measure)
    observer.observe(node)
    return () => observer.disconnect()
  }, [mode, look, inView])

  // A bigger/smaller card or a rotated phone must not leave the card off screen.
  const hasPos = pos !== null
  useLayoutEffect(() => {
    if (!hasPos || mode === 'hidden' || !inView) return
    const keepOnScreen = () => setPos(current => {
      const node = floatRef.current
      if (!current || !node) return current
      const next = clampPos(current, node.offsetWidth, node.offsetHeight)
      return next.x === current.x && next.y === current.y ? current : next
    })
    keepOnScreen()
    window.addEventListener('resize', keepOnScreen)
    return () => window.removeEventListener('resize', keepOnScreen)
  }, [mode, inView, height, hasPos])

  const theme = BILL_THEMES.find(item => item.id === design.theme_style)?.name ?? 'Bill'
  if (!inView) return null
  if (mode === 'hidden') {
    return <button type="button" className="bp-pill" onClick={() => setMode('small')} style={{ '--bp-accent': design.primary_color_hex } as CSSProperties}><Eye size={15}/> Show bill preview</button>
  }
  const placed: CSSProperties = pos ? { left: pos.x, top: pos.y, right: 'auto', bottom: 'auto' } : {}
  return <aside ref={floatRef} className={`bp-float bp-${mode}${dragging ? ' bp-dragging' : ''}${pos ? ' bp-moved' : ''}`} aria-label="Live bill preview" style={{ '--bp-accent': design.primary_color_hex, width: boxWidth + 20, ...placed } as CSSProperties}>
    <header className="bp-head" onPointerDown={startDrag} onPointerMove={moveDrag} onPointerUp={endDrag} onPointerCancel={endDrag} onDoubleClick={() => place(null)}>
      <button type="button" className="bp-grip" onKeyDown={nudge} aria-label="Move preview. Drag, or use the arrow keys; Home puts it back." title="Drag to move · double-click to put back"><GripHorizontal size={15}/></button>
      <span className="bp-live"><i/> Live preview</span>
      <b title={theme}>{theme}</b>
      <button type="button" onClick={() => setMode(mode === 'large' ? 'small' : 'large')} aria-label={mode === 'large' ? 'Make preview smaller' : 'Make preview bigger'} title={mode === 'large' ? 'Smaller' : 'Bigger'}>{mode === 'large' ? <Minimize2 size={14}/> : <Maximize2 size={14}/>}</button>
      <button type="button" onClick={() => setMode('hidden')} aria-label="Hide preview" title="Hide"><X size={15}/></button>
    </header>
    <span key={signature} className="bp-ring" aria-hidden="true" />
    <div className="bp-viewport" style={{ height: Math.min(height * scale, mode === 'large' ? 560 : 340) || undefined }}>
      <div className="bp-scale" style={{ width: natural, marginLeft: inset, transform: `scale(${scale})` }}>
        <div ref={sheetRef} className="bp-paper"><DocumentSheet doc={doc} /></div>
      </div>
    </div>
    <p className="bp-foot">Sample bill · changes show here before you save</p>
  </aside>
}
