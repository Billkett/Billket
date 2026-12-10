import { useEffect, useRef, useState, type FormEvent } from 'react'
import { Link } from 'react-router-dom'
import { api, ApiError, GOOGLE_CLIENT_ID, type DeletionPreview, type DeletionProof, type Session } from '../../lib/api'
import { DraftNotice, LegalShell } from './LegalLayout'
import { fact, LEGAL_DOCUMENTS, PAYMENT_RECORD_RETENTION } from './legalConfig'

type Props = { session: Session | null; onSession: (session: Session | null) => void }

const F = ({ k }: { k: Parameters<typeof fact>[0] }) => {
  const value = fact(k)
  return value.startsWith('[') ? <span className="legal-placeholder">{value}</span> : <>{value}</>
}

export function AccountDeletionPage({ session, onSession }: Props) {
  const doc = LEGAL_DOCUMENTS['account-deletion']
  return <LegalShell id="account-deletion">
    <main id="legal-main" className="legal-container legal-main deletion-main" tabIndex={-1}>
      <p className="legal-kicker">Account &amp; privacy</p>
      <h1>{doc.title}</h1>
      <div className="legal-summary"><p>You can permanently delete your Billket account and all of your business data yourself, in the Billket app or on this page. You do not need to reinstall the app or contact us.</p></div>
      <dl className="legal-dates"><div><dt>Last updated</dt><dd>{doc.lastUpdated}</dd></div><div><dt>Version</dt><dd>{doc.version}</dd></div></dl>
      <DraftNotice />

      <div className="deletion-grid">
        <section className="deletion-box" aria-labelledby="in-app-h">
          <h2 id="in-app-h">In the Billket app</h2>
          <ol><li>Open Billket and go to <b>More</b>.</li><li>Scroll to <b>Danger zone</b> and tap <b>Delete Account &amp; Data</b>.</li><li>Confirm it is you, then type <b>DELETE</b>.</li></ol>
        </section>
        <section className="deletion-box" aria-labelledby="on-web-h">
          <h2 id="on-web-h">On this website</h2>
          <ol><li>Sign in below with your mobile number and a one-time code.</li><li>Check what will be deleted.</li><li>Type <b>DELETE</b> to confirm.</li></ol>
        </section>
      </div>

      <section className="deletion-panel" aria-labelledby="request-h">
        <h2 id="request-h">Delete my account</h2>
        <DeletionFlow session={session} onSession={onSession} />
      </section>

      <div className="legal-article">
        <section id="deleted" aria-labelledby="deleted-h"><h2 id="deleted-h">What is deleted</h2>
          <ul>
            <li>Your Billket sign-in account. Every phone and browser signed in to it is signed out.</li>
            <li>Every business you own, with all of its records: bills, quotations, orders, challans, returns, purchases, customers, suppliers, items and stock, payments, expenses, cash and bank records, reports, staff sign-ins, phone and sync records, and the GST portal login you saved.</li>
            <li>Your cloud backups.</li>
            <li>The copy of your data on the phone you delete from in the app. On any other phone, sign out of Billket or uninstall the app to remove the copy stored there.</li>
          </ul>
          <p>Deletion happens straight away and <b>cannot be undone</b>. We cannot recover a deleted account.</p>
        </section>
        <section id="kept" aria-labelledby="kept-h"><h2 id="kept-h">What Billket keeps, and why</h2>
          <ul>
            <li><b>Billket's own record of each plan you paid for</b>: order and payment references, plan, amount and dates, plus your GSTIN, business name and state only if you gave a GSTIN. Tax and accounting law requires Billket to keep its own records, so these are kept for {PAYMENT_RECORD_RETENTION}, then deleted. Your phone number and email are not kept with them.</li>
            <li><b>A record that a deletion happened</b>: a one-way reference that cannot be used to identify you, the date and how many businesses were deleted.</li>
            <li><b>Server logs</b> for a short period, as described in the <Link to="/privacy">Privacy Policy</Link>.</li>
          </ul>
        </section>
        <section id="before" aria-labelledby="before-h"><h2 id="before-h">Before you delete</h2>
          <ul>
            <li><b>Export your records.</b> Your business may be legally required to keep its accounts and GST records (for example for 72 months under section 36 of the CGST Act). Download them first: in the app, More → Data Export &amp; Archive; on the web, Import &amp; backup.</li>
            <li><b>Active plan.</b> Billket plans do not renew automatically, so there is nothing to cancel and you will not be charged again. Deleting your account ends any time left on your plan. Refunds: <F k="refundPolicy" /></li>
            <li><b>Staff.</b> Staff lose access to the deleted businesses straight away.</li>
          </ul>
        </section>
        <section id="staff" aria-labelledby="staff-h"><h2 id="staff-h">If you are a staff member</h2>
          <p>Staff sign-ins are created and controlled by the business that added you, and your details are part of that business's records. Signing out of the app removes the business's data from your phone. To have your sign-in and details removed, ask the business owner to remove you in Staff Management; your sign-in PIN is erased when they do. If they do not respond, contact us at <F k="privacyEmail" /> and we will help.</p>
        </section>
        <section id="help" aria-labelledby="help-h"><h2 id="help-h">Can't sign in?</h2>
          <p>If you no longer have the phone number or Google account you signed up with, email <F k="privacyEmail" /> from an address or number linked to your Billket business. We will verify that you own the account before deleting it and reply within 30 days. You can ask us at the same address about the status of a request.</p>
        </section>
      </div>
    </main>
  </LegalShell>
}

function DeletionFlow({ session, onSession }: Props) {
  if (!session) return <>
    <p>Sign in to the account you want to delete. Use the same mobile number you use in the Billket app.</p>
    <QuickSignIn onSession={onSession} />
    {GOOGLE_CLIENT_ID
      ? <p>Signed up with Google in the app? Sign in with the mobile number on your business, or use the Google option when confirming below.</p>
      : <p>Signed up with Google in the app? Google sign-in is not available on the website yet: delete your account in the app, or email <F k="privacyEmail" />.</p>}
  </>
  if (session.staff || session.user.role === 'staff') return <>
    <p>You are signed in as a <b>staff member</b>. Staff sign-ins belong to the business that added you, so only that business can remove them. See “If you are a staff member” below.</p>
    <div className="deletion-actions"><button className="deletion-button is-quiet" onClick={() => { void api.logout().catch(() => undefined); onSession(null) }}>Sign out</button></div>
  </>
  return <OwnerDeletion session={session} onSession={onSession} />
}

/** A small phone-and-code sign-in, just enough to identify the account. */
function QuickSignIn({ onSession }: { onSession: (s: Session | null) => void }) {
  const [phone, setPhone] = useState('')
  const [otpSession, setOtpSession] = useState<string | undefined>()
  const [codeSent, setCodeSent] = useState(false)
  const [otp, setOtp] = useState('')
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')

  const sendCode = async (event?: FormEvent) => {
    event?.preventDefault()
    setBusy(true); setError('')
    try {
      const result = await api.requestPhoneOtp(phone)
      setOtpSession(result.sessionId); setCodeSent(true); setOtp('')
    } catch (e) { setError(e instanceof Error ? e.message : 'Could not send the code.') } finally { setBusy(false) }
  }
  const verify = async (event: FormEvent) => {
    event.preventDefault()
    setBusy(true); setError('')
    try {
      const next = await api.verifyPhoneOtp({ phone, otp: otp.trim(), sessionId: otpSession, existingOnly: true })
      onSession(next)
    } catch (e) { setError(e instanceof Error ? e.message : 'That code did not work.'); setBusy(false) }
  }

  return <form className="deletion-signin" onSubmit={codeSent ? verify : sendCode}>
    {!codeSent ? <div className="deletion-field">
      <label htmlFor="signin-phone">Mobile number</label>
      <div className="deletion-signin-row">
        <span className="deletion-prefix">+91</span>
        <input id="signin-phone" inputMode="numeric" autoComplete="tel-national" placeholder="9876543210" value={phone}
          onChange={e => setPhone(e.target.value.replace(/\D/g, '').slice(0, 10))} maxLength={10} />
        <button className="deletion-button is-quiet" disabled={busy || phone.length !== 10}>{busy ? 'Sending…' : 'Get code'}</button>
      </div>
    </div> : <div className="deletion-field">
      <label htmlFor="signin-otp">Code sent to +91 ******{phone.slice(6)}</label>
      <div className="deletion-signin-row">
        <input id="signin-otp" inputMode="numeric" autoComplete="one-time-code" placeholder="6-digit code" value={otp} autoFocus
          onChange={e => setOtp(e.target.value.replace(/\D/g, '').slice(0, 6))} maxLength={6} />
        <button className="deletion-button is-quiet" disabled={busy || otp.length < 4}>{busy ? 'Checking…' : 'Sign in'}</button>
      </div>
      <div className="deletion-signin-links">
        <button type="button" className="legal-linkish" onClick={() => { setCodeSent(false); setError('') }}>Change number</button>
        <button type="button" className="legal-linkish" disabled={busy} onClick={() => void sendCode()}>Send a new code</button>
      </div>
    </div>}
    {error && <p className="deletion-error" role="alert">{error}</p>}
  </form>
}

function OwnerDeletion({ session, onSession }: { session: Session; onSession: (s: Session | null) => void }) {
  const [preview, setPreview] = useState<DeletionPreview | null>(null)
  const [loadError, setLoadError] = useState('')
  const [needsProof, setNeedsProof] = useState(false)
  const [typed, setTyped] = useState('')
  const [understood, setUnderstood] = useState(false)
  const [phone, setPhone] = useState(session.user.phone?.replace(/\D/g, '').slice(-10) ?? '')
  const [otpSession, setOtpSession] = useState<string | undefined>()
  const [otp, setOtp] = useState('')
  const [password, setPassword] = useState('')
  const [googleToken, setGoogleToken] = useState('')
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')
  const [done, setDone] = useState<number | null>(null)

  const fetchPreview = () => api.deletionPreview()
    .then(p => { setPreview(p); setNeedsProof(!p.recentSignIn) })
    .catch((e: unknown) => setLoadError(e instanceof Error ? e.message : 'Could not load your account.'))
  const load = () => { setLoadError(''); void fetchPreview() }
  // eslint-disable-next-line react-hooks/exhaustive-deps -- load once per signed-in owner
  useEffect(() => { void fetchPreview() }, [])

  if (done !== null) return <div className="deletion-success" role="status">
    <b>Your account has been deleted.</b> {done} business{done === 1 ? '' : 'es'} and all of their records were erased. You can close this page.
  </div>
  if (loadError) return <>
    <p className="deletion-error" role="alert">{loadError}</p>
    <div className="deletion-actions"><button className="deletion-button is-quiet" onClick={load}>Try again</button><button className="deletion-button is-quiet" onClick={() => onSession(null)}>Use a different account</button></div>
  </>
  if (!preview) return <p role="status">Loading your account…</p>

  const sendCode = async () => {
    setError(''); setBusy(true)
    try {
      const result = await api.requestPhoneOtp(phone)
      setOtpSession(result.sessionId)
    } catch (e) { setError(e instanceof Error ? e.message : 'Could not send the code.') } finally { setBusy(false) }
  }

  const proof: DeletionProof = !needsProof ? {} : preview.signInMethod === 'phone'
    ? { otp, sessionId: otpSession } : preview.signInMethod === 'google' ? { googleIdToken: googleToken } : { password }
  const proofReady = !needsProof || (preview.signInMethod === 'phone' ? otp.length >= 4 && !!otpSession : preview.signInMethod === 'google' ? !!googleToken : password.length > 0)
  const canDelete = understood && typed.trim() === 'DELETE' && proofReady && !busy

  const submit = async (event: FormEvent) => {
    event.preventDefault()
    if (!canDelete) return
    setError(''); setBusy(true)
    try {
      const result = await api.deleteAccount(proof)
      setDone(result.businessesDeleted ?? preview.businesses.length)
      onSession(null)
    } catch (e) {
      if (e instanceof ApiError && e.code === 'REAUTH_REQUIRED') setNeedsProof(true)
      setError(e instanceof Error ? e.message : 'Nothing was deleted. Please try again.')
    } finally { setBusy(false) }
  }

  return <form onSubmit={submit} noValidate>
    <p>Signed in as <b>{preview.maskedPhone ? `+91 ${preview.maskedPhone}` : preview.email}</b>. <button type="button" className="auth-switch" onClick={() => { void api.logout().catch(() => undefined); onSession(null) }}>Not you?</button></p>
    <h3>These will be permanently deleted</h3>
    {preview.businesses.length === 0 && <p>Your sign-in account (you have no businesses).</p>}
    {preview.businesses.map(b => <div className="deletion-business" key={b.id}>
      <b>{b.name}</b> · {b.counts.invoices} bills, {b.counts.customers} customers, {b.counts.suppliers} suppliers, {b.counts.products} items, {b.counts.staff} staff
      {b.paidUntil && <div>Paid plan ({b.plan.replace('_', ' ')}) until {new Date(b.paidUntil).toLocaleDateString('en-IN', { day: 'numeric', month: 'short', year: 'numeric' })}: the remaining time ends.</div>}
    </div>)}
    <p>Export anything you need first: in the app, More → Data Export &amp; Archive; on the web, <a href="/import">Import &amp; backup</a>.</p>

    {needsProof && <fieldset className="deletion-box">
      <legend><b>Confirm it is you</b></legend>
      {preview.signInMethod === 'phone' && <>
        {!otpSession ? <>
          <div className="deletion-field"><label htmlFor="del-phone">Your mobile number{preview.maskedPhone ? ` (ending ${preview.maskedPhone.slice(-4)})` : ''}</label>
            <input id="del-phone" inputMode="numeric" autoComplete="tel-national" value={phone} onChange={e => setPhone(e.target.value.replace(/\D/g, '').slice(0, 10))} maxLength={10} /></div>
          <button type="button" className="deletion-button is-quiet" disabled={busy || phone.length !== 10} onClick={() => void sendCode()}>Send code</button>
        </> : <div className="deletion-field"><label htmlFor="del-otp">Code sent to your phone</label>
          <input id="del-otp" inputMode="numeric" autoComplete="one-time-code" value={otp} onChange={e => setOtp(e.target.value.replace(/\D/g, '').slice(0, 6))} maxLength={6} /></div>}
      </>}
      {preview.signInMethod === 'google' && (GOOGLE_CLIENT_ID
        ? <GoogleConfirm onToken={setGoogleToken} confirmed={!!googleToken} />
        : <p>Your account uses Google sign-in, which the website does not support yet. Delete your account in the Billket app, or email <F k="privacyEmail" />.</p>)}
      {preview.signInMethod === 'password' && <div className="deletion-field"><label htmlFor="del-password">Your password</label>
        <input id="del-password" type="password" autoComplete="current-password" value={password} onChange={e => setPassword(e.target.value)} /></div>}
    </fieldset>}

    <label className="deletion-field" style={{ display: 'flex', gap: 10, alignItems: 'flex-start' }}>
      <input type="checkbox" checked={understood} onChange={e => setUnderstood(e.target.checked)} style={{ minHeight: 0, marginTop: 5 }} />
      <span>I understand this permanently deletes my account and all of the businesses and records listed above, and cannot be undone.</span>
    </label>
    <div className="deletion-field"><label htmlFor="del-confirm">Type DELETE to confirm</label>
      <input id="del-confirm" value={typed} onChange={e => setTyped(e.target.value)} autoComplete="off" autoCapitalize="characters" spellCheck={false} /></div>
    {error && <p className="deletion-error" role="alert">{error}</p>}
    <div className="deletion-actions">
      <button type="submit" className="deletion-button is-danger" disabled={!canDelete}>{busy ? 'Deleting…' : 'Delete my account permanently'}</button>
      <Link className="deletion-button is-quiet" to="/">Keep my account</Link>
    </div>
  </form>
}

type GoogleId = { initialize: (o: { client_id: string; callback: (r: { credential?: string }) => void }) => void; renderButton: (el: HTMLElement, o: Record<string, unknown>) => void }

function GoogleConfirm({ onToken, confirmed }: { onToken: (token: string) => void; confirmed: boolean }) {
  const holder = useRef<HTMLDivElement>(null)
  useEffect(() => {
    const id = (window as unknown as { google?: { accounts?: { id?: GoogleId } } }).google?.accounts?.id
    if (!id || !holder.current) return
    id.initialize({ client_id: GOOGLE_CLIENT_ID, callback: r => { if (r.credential) onToken(r.credential) } })
    id.renderButton(holder.current, { text: 'continue_with', theme: 'outline', size: 'large' })
  }, [onToken])
  return confirmed ? <p>Google account confirmed.</p> : <div ref={holder}><p>Sign in with the same Google account you use in the app.</p></div>
}

export default AccountDeletionPage
