import { NavLink } from 'react-router-dom'
import { ArrowRight, BarChart3, Check, Clock, FileCheck2, LayoutDashboard, Monitor, Printer, Smartphone, Sparkles, Users } from 'lucide-react'
import { PLANS, PLAY_STORE_URL } from '../marketing/marketingData'
import './PlanGate.css'

const WEB_GAINS = [
  { icon: LayoutDashboard, title: 'Your whole business on a big screen', text: 'Sales, stock, parties, banking and GST in one place.' },
  { icon: Printer, title: 'Bill from the counter PC', text: 'Make invoices, purchases and documents with a keyboard and barcode gun.' },
  { icon: BarChart3, title: 'Reports and GST returns', text: 'P&L, balance sheet, day book, GSTR-1, 3B and Tally export.' },
  { icon: Users, title: 'Same data as every phone', text: 'Phones and the web share one secure cloud account, always in sync.' },
]

const tierName = (tier: string) => PLANS.find(plan => plan.tier === tier)?.name ?? tier.replace('_', ' ')

/**
 * Shown on the web to businesses on Free or Starter (or whose plan has ended): the web workspace is part
 * of Silver and above. Explains what the web adds, and goes straight to checkout for the chosen plan.
 */
export function PlanGate({ tier, expired = false }: { tier: string; expired?: boolean }) {
  const webPlans = PLANS.filter(plan => plan.web)
  const current = tier.toLowerCase()
  const renewable = expired && webPlans.some(plan => plan.tier === current)
  return <section className="pg" aria-labelledby="pg-title">
    <div className="pg-hero">
      <div className="pg-hero-copy">
        <span className="pg-chip">{expired ? <><Clock size={13}/> Plan ended</> : <><Monitor size={13}/> Billket for web</>}</span>
        <h1 id="pg-title">{expired ? 'Renew to open your web workspace' : 'Run your business from any computer'}</h1>
        <p>{expired
          ? <>Your <b>{tierName(current)}</b> plan has ended. Your data is safe; renew to keep using the web workspace and paid features.</>
          : <>This business is on the <b>{tierName(current)}</b> plan, which covers the Billket phone app. The web workspace comes with <b>Silver</b>, <b>Gold</b> and <b>Business Pro</b>.</>}</p>
        <div className="pg-actions">
          <NavLink className="pg-cta" to={`/subscription?plan=${renewable ? current : 'silver'}`}>{renewable ? `Renew ${tierName(current)}` : 'Upgrade to Silver'} <ArrowRight size={17}/></NavLink>
          <a className="pg-ghost" href={PLAY_STORE_URL} target="_blank" rel="noopener noreferrer"><Smartphone size={16}/> Keep billing in the app</a>
        </div>
        <small className="pg-note">Prices are before 18% GST, added at payment. What you paid for your current plan counts towards the new one.</small>
      </div>
      <div className="pg-preview" aria-hidden="true">
        <div className="pg-window">
          <div className="pg-window-bar"><span/><span/><span/></div>
          <div className="pg-window-body">
            <div className="pg-kpi"><small>Today’s sales</small><b>₹48,250</b><i style={{ width: '72%' }}/></div>
            <div className="pg-kpi"><small>Money in</small><b>₹36,900</b><i style={{ width: '55%' }}/></div>
            <div className="pg-bars">{[38, 62, 45, 80, 56, 92, 70].map((h, i) => <span key={i} style={{ height: `${Math.round(h * 0.76)}px` }}/>)}</div>
            <div className="pg-rows">{[0, 1, 2].map(i => <div key={i}><span/><span/><span/></div>)}</div>
          </div>
        </div>
      </div>
    </div>

    <div className="pg-gains">{WEB_GAINS.map(gain => <article key={gain.title}><span className="pg-gain-icon"><gain.icon size={18}/></span><b>{gain.title}</b><p>{gain.text}</p></article>)}</div>

    <div className="pg-plans">{webPlans.map(plan => {
      const isCurrent = plan.tier === current
      return <article key={plan.tier} className={`pg-plan ${plan.badge === 'Most popular' ? 'is-featured' : ''}`}>
        <header>
          <h3>{plan.name}</h3>
          {plan.badge && <span className="pg-badge"><Sparkles size={11}/> {plan.badge}</span>}
        </header>
        <p className="pg-price"><b>₹{plan.price.toLocaleString('en-IN')}</b><span>/ year + GST</span></p>
        <p className="pg-month">About ₹{Math.round(plan.price / 12).toLocaleString('en-IN')} a month</p>
        <ul>{plan.features.slice(0, 4).map(feature => <li key={feature}><Check size={14}/>{feature}</li>)}<li className="is-web"><FileCheck2 size={14}/>Web workspace included</li></ul>
        <NavLink className={plan.badge === 'Most popular' ? 'pg-cta' : 'pg-outline'} to={`/subscription?plan=${plan.tier}`}>{isCurrent && expired ? `Renew ${plan.name}` : `Choose ${plan.name}`}</NavLink>
      </article>
    })}</div>
  </section>
}
