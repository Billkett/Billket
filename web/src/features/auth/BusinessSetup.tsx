import { useState, type FormEvent } from 'react'
import { Building2, ChevronRight } from 'lucide-react'
import { api, type Business, type Session } from '../../lib/api'
import './BusinessSetup.css'

const industries = ['Retail', 'Wholesale', 'Distributor', 'Manufacturer', 'Service', 'Restaurant', 'Pharmacy', 'Electronics', 'Clothing', 'Grocery', 'Hardware', 'Jewellery', 'Freelancer', 'Other']

export function BusinessSetup({ session, onCreated }: { session: Session; onCreated: (business: Business) => void }) {
  const [name, setName] = useState('')
  const [ownerName, setOwnerName] = useState(session.user.name ?? '')
  const [gstin, setGstin] = useState('')
  const [address, setAddress] = useState('')
  const [city, setCity] = useState('')
  const [pinCode, setPinCode] = useState('')
  const [state, setState] = useState('')
  const [industry, setIndustry] = useState('')
  const [invoicePrefix, setInvoicePrefix] = useState('INV')
  const [taxRegistered, setTaxRegistered] = useState(true)
  const [gstBusy, setGstBusy] = useState(false)
  const [gstMessage, setGstMessage] = useState('')
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')

  const submit = async (event: FormEvent) => {
    event.preventDefault()
    setBusy(true); setError('')
    try {
      if (gstin && !/^[0-9]{2}[A-Z]{5}[0-9]{4}[A-Z][1-9A-Z]Z[0-9A-Z]$/.test(gstin)) throw new Error('Enter a valid 15-character GSTIN.')
      const business = await api.createBusiness({
        name: name.trim(), ownerName: ownerName.trim() || undefined,
        phone: session.user.phone, gstin: gstin.trim().toUpperCase() || undefined,
        address: address.trim() || undefined, city: city.trim() || undefined,
        pinCode: pinCode.trim() || undefined, state: state.trim() || undefined,
        industry: industry || undefined, taxRegistered, invoicePrefix: invoicePrefix.trim() || 'INV',
      })
      onCreated(business)
    } catch (cause) { setError(cause instanceof Error ? cause.message : 'Could not create your business. Please try again.') }
    finally { setBusy(false) }
  }

  const lookupGstin = async () => {
    if (!/^[0-9]{2}[A-Z]{5}[0-9]{4}[A-Z][1-9A-Z]Z[0-9A-Z]$/.test(gstin)) { setGstMessage('Enter a valid 15-character GSTIN to look up business details.'); return }
    setGstBusy(true); setGstMessage('Looking up GSTIN…')
    try {
      const info = await api.lookupGstin(gstin)
      if (info.state) setState(info.state)
      setTaxRegistered(true)
      if (info.isOnlineFetched) {
        if (info.tradeName || info.businessName || info.legalName) setName(info.tradeName || info.businessName || info.legalName)
        if (info.ownerName) setOwnerName(info.ownerName)
        if (info.city) setCity(info.city)
        if (info.address) setAddress(info.address)
        if (info.pinCode) setPinCode(info.pinCode)
        if (info.industry && industries.includes(info.industry)) setIndustry(info.industry)
        setGstMessage('GSTIN verified. Available business details were filled in.')
      } else setGstMessage('GSTIN format is valid and state was identified. Enter remaining details manually.')
    } catch (cause) { setGstMessage(cause instanceof Error ? cause.message : 'GSTIN lookup failed. You can enter business details manually.') }
    finally { setGstBusy(false) }
  }

  return <main className="business-setup-page"><div className="business-setup-card"><div className="setup-brand"><img src="/billket-logo.png" alt=""/><b>billket</b></div><div className="setup-heading"><span><Building2 size={17}/> BUSINESS SETUP</span><h1>Let’s set up your business</h1><p>Add your business details to finish creating your shared Billket workspace.</p></div>
    <form className="business-setup-form" onSubmit={submit}>
      <section className="setup-gstin"><label htmlFor="setup-gstin">GSTIN <small>Optional</small></label><input id="setup-gstin" value={gstin} onChange={e => { setGstin(e.target.value.toUpperCase().slice(0, 15)); setGstMessage('') }} placeholder="15-character GSTIN" maxLength={15}/><button type="button" className="gst-lookup" onClick={() => void lookupGstin()} disabled={gstBusy}>{gstBusy ? 'Looking up…' : 'Verify & autofill'}</button><small>Enter your GSTIN if your business is registered.</small>{gstMessage && <small className="gst-message" role="status">{gstMessage}</small>}</section>
      <label htmlFor="setup-business-name">Business name <b>*</b><input id="setup-business-name" value={name} onChange={e => setName(e.target.value)} placeholder="e.g. Modern Retail Store" required/></label>
      <label htmlFor="setup-owner-name">Owner / Proprietor name<input id="setup-owner-name" value={ownerName} onChange={e => setOwnerName(e.target.value)} placeholder="Owner name"/></label>
      <label htmlFor="setup-address">Business address<textarea id="setup-address" value={address} onChange={e => setAddress(e.target.value)} placeholder="Shop / Building, Street, Area" rows={2}/></label>
      <div className="setup-grid"><label htmlFor="setup-city">City<input id="setup-city" value={city} onChange={e => setCity(e.target.value)} placeholder="City"/></label><label htmlFor="setup-pin">PIN Code<input id="setup-pin" inputMode="numeric" value={pinCode} onChange={e => setPinCode(e.target.value.replace(/\D/g, '').slice(0, 6))} placeholder="PIN Code" maxLength={6}/></label></div>
      <div className="setup-grid"><label htmlFor="setup-state">State<input id="setup-state" value={state} onChange={e => setState(e.target.value)} placeholder="State"/></label><label htmlFor="setup-industry">Industry / Constitution<select id="setup-industry" value={industry} onChange={e => setIndustry(e.target.value)}><option value="">Select industry</option>{industries.map(item => <option key={item}>{item}</option>)}</select></label></div>
      <label htmlFor="setup-prefix">Invoice prefix<input id="setup-prefix" value={invoicePrefix} onChange={e => setInvoicePrefix(e.target.value.slice(0, 12))} placeholder="INV" maxLength={12}/></label>
      <label className="setup-toggle"><input type="checkbox" checked={taxRegistered} onChange={e => setTaxRegistered(e.target.checked)}/><span><b>GST registered</b><small>Enables CGST / SGST / IGST on bills</small></span></label>
      {error && <div className="setup-error" role="alert">{error}</div>}
      <button className="primary-button setup-submit" disabled={busy}>{busy ? <><span className="spinner"/> Creating business…</> : <>Create business <ChevronRight size={17}/></>}</button>
    </form>
  </div></main>
}
