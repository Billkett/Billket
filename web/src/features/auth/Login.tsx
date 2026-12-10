import { useEffect, useState, type FormEvent } from 'react'
import { BadgeCheck, Building2, ChevronLeft, ChevronRight, ReceiptIndianRupee, ShieldCheck } from 'lucide-react'
import { api, apiUsesSafeTransport, type Session } from '../../lib/api'
import '../../styles.css'
import './Login.css'
import { websiteLink } from '../../lib/sites'

type Mode = 'owner' | 'staff'
const FLUTTER_REVIEW_PHONE = '9999999999'
export function Login({ onLogin }: { onLogin: (session: Session) => void }) {
  const [mode, setMode] = useState<Mode>('owner')
  const [authTab, setAuthTab] = useState<'login' | 'signup'>('login')
  const [phone, setPhone] = useState('')
  const [otp, setOtp] = useState('')
  const [sessionId, setSessionId] = useState<string>()
  const [resendCountdown, setResendCountdown] = useState(0)
  const [staffPinStep, setStaffPinStep] = useState(false)
  const [pin, setPin] = useState('')
  const [error, setError] = useState('')
  const [notice, setNotice] = useState('')
  const [busy, setBusy] = useState(false)

  useEffect(() => {
    if (resendCountdown <= 0) return
    const timer = setTimeout(() => setResendCountdown(value => Math.max(0, value - 1)), 1000)
    return () => clearTimeout(timer)
  }, [resendCountdown])

  const run = async (action: () => Promise<Session>) => {
    setBusy(true); setError(''); setNotice('')
    try { onLogin(await action()) }
    catch (err) { setError(err instanceof Error ? err.message : 'Unable to sign in. Please try again.') }
    finally { setBusy(false) }
  }

  const requestOtp = async () => {
    setBusy(true); setError(''); setNotice(''); setOtp('')
    try {
      const cleanPhone = phone.replace(/\D/g, '')
      if (cleanPhone.length !== 10) throw new Error('Enter a valid 10-digit Indian mobile number.')
      const result = await api.requestPhoneOtp(cleanPhone)
      if (!result.success) throw new Error(result.message || 'Could not send the verification code.')
      if (result.isTestMode && cleanPhone !== FLUTTER_REVIEW_PHONE) throw new Error('OTP delivery is in test mode. Web sign-in requires a real SMS verification code.')
      setSessionId(result.sessionId); setResendCountdown(30); setNotice(result.message || `Verification code sent to +91 ${phone.replace(/\D/g, '')}.`)
    } catch (err) { setError(err instanceof Error ? err.message : 'Could not send the verification code.') }
    finally { setBusy(false) }
  }
  const sendOtp = (event: FormEvent) => { event.preventDefault(); return void requestOtp() }

  const verifyOtp = (event: FormEvent) => { event.preventDefault(); return void run(() => api.verifyPhoneOtp({ phone: phone.replace(/\D/g, ''), otp: otp.trim(), sessionId })) }
  const submitStaff = (event: FormEvent) => { event.preventDefault(); return void run(() => api.staffLogin({ phone: phone.replace(/\D/g, ''), pin: pin.trim() })) }
  const setAuthMode = (next: Mode) => { setMode(next); if (next === 'staff') setAuthTab('login'); setError(''); setNotice(''); setSessionId(undefined); setResendCountdown(0); setStaffPinStep(false); setOtp(''); setPin('') }
  const setAccountTab = (next: 'login' | 'signup') => {
    setAuthTab(next)
    setError(''); setNotice(''); setSessionId(undefined); setResendCountdown(0); setOtp(''); setPin(''); setStaffPinStep(false)
    setMode('owner')
  }

  const disabled = busy || !api.baseUrl || !apiUsesSafeTransport

  return <div className="login-page">
    <aside className="login-art" aria-hidden="true">
      <a className="brand brand-light" href={websiteLink('/')} tabIndex={-1}><img src="/billket-logo.png" alt=""/><div className="brand-copy"><b>Bill<em>ket</em></b><span>Smart Billing. Better Business.</span></div></a>
      <div className="art-copy"><h1>Good business<br/><em>feels balanced.</em></h1><p>Sales, stock and money in one calm workspace — shared live with the Billket app on your phone.</p></div>
      <div className="art-stage">
        <div className="art-card art-invoice"><div className="art-invoice-head"><span><ReceiptIndianRupee size={16}/></span><div><b>Tax invoice</b><small>INV-0142 · GST</small></div><i>Paid</i></div><div className="art-lines"><span/><span/><span/></div><div className="art-total"><small>Total</small><b>₹ 18,880.00</b></div></div>
        <div className="art-card art-chip art-chip-a"><span className="art-dot"/> Payment received</div>
        <div className="art-card art-chip art-chip-b"><ShieldCheck size={15}/> Synced to your phone</div>
      </div>
      <div className="art-foot"><span><ShieldCheck size={15}/> Your business data stays yours</span></div>
    </aside>
    <div className="login-panel"><a className="login-back" href={websiteLink('/')}><ChevronLeft size={16}/> Home</a><div className="login-mobile-brand"><img src="/billket-logo.png" alt="Billket"/><b>billket</b></div><div className="login-form-wrap">
      <div className="auth-heading"><div className="eyebrow"><span/> Secure sign in</div><div key={`${authTab}-${mode}`} className="auth-heading-copy"><h2>{authTab === 'signup' ? 'Create your account' : mode === 'staff' ? 'Staff sign in' : 'Welcome to Billket'}</h2><p className="login-intro">{authTab === 'signup' ? 'Sign up securely with your mobile number.' : mode === 'staff' ? 'Use the mobile number and PIN set by your business owner.' : 'Smart billing, GST invoices & inventory management for your business.'}</p></div></div>
      <div className={`account-tabs${authTab === 'signup' ? ' signup-selected' : ''}`} role="tablist" aria-label="Login or sign up"><button type="button" role="tab" aria-selected={authTab === 'login'} className={authTab === 'login' ? 'selected' : ''} onClick={() => setAccountTab('login')}>Login</button><button type="button" role="tab" aria-selected={authTab === 'signup'} className={authTab === 'signup' ? 'selected' : ''} onClick={() => setAccountTab('signup')}>Sign up</button></div>
      <div className={`role-tabs-slot${authTab === 'signup' ? ' signup-hidden' : ''}`} aria-hidden={authTab === 'signup'}><div className={`auth-tabs${mode === 'staff' ? ' staff-selected' : ''}`} role="tablist" aria-label="Choose your sign-in type"><button type="button" role="tab" aria-selected={mode === 'owner'} className={mode === 'owner' ? 'selected' : ''} onClick={() => setAuthMode('owner')} tabIndex={authTab === 'login' ? 0 : -1}><Building2 size={16}/> Business Owner</button><button type="button" role="tab" aria-selected={mode === 'staff'} className={mode === 'staff' ? 'selected' : ''} onClick={() => setAuthMode('staff')} tabIndex={authTab === 'login' ? 0 : -1}><BadgeCheck size={16}/> Staff / Employee</button></div></div>
      {mode === 'owner' && <form onSubmit={sessionId ? verifyOtp : sendOtp}><div className="auth-card-heading"><b>{authTab === 'signup' ? 'Create account with phone' : 'Business Owner Login'}</b><span>{authTab === 'signup' ? 'New accounts are created after mobile verification.' : 'Use your mobile number to continue with OTP.'}</span></div><label htmlFor="auth-phone">Owner mobile number</label><div className="phone-input"><span>+91</span><input id="auth-phone" inputMode="numeric" autoComplete="tel-national" value={phone} onChange={e => setPhone(e.target.value.replace(/\D/g, '').slice(0, 10))} placeholder="9876543210" maxLength={10} required disabled={!!sessionId}/></div>{sessionId && <><label htmlFor="auth-otp">Enter 6-digit OTP</label><input className="otp-input" id="auth-otp" inputMode="numeric" autoComplete="one-time-code" value={otp} onChange={e => setOtp(e.target.value.replace(/\D/g, '').slice(0, 6))} placeholder="••••••" minLength={4} maxLength={6} required/><div className="otp-actions"><button className="auth-switch" type="button" onClick={() => { setSessionId(undefined); setOtp(''); setNotice(''); setResendCountdown(0) }}>Change number</button><button className="auth-switch" type="button" disabled={busy || resendCountdown > 0} onClick={() => void requestOtp()}>{resendCountdown > 0 ? `Resend in ${resendCountdown}s` : 'Resend OTP'}</button></div></>}{notice && <p className="auth-notice" role="status">{notice}</p>}{error && <div className="form-error" role="alert">{error}</div>}<button className="primary-button sign-in-button" disabled={disabled || (!sessionId && phone.replace(/\D/g, '').length !== 10) || (!!sessionId && otp.length < 4)}>{busy ? <span className="spinner"/> : sessionId ? 'Verify & continue' : 'Get OTP'}{!busy && <ChevronRight size={17}/>}</button></form>}
      {mode === 'staff' && <><div className="auth-card-heading"><b>Staff / Employee Login</b><span>Login with your owner-assigned phone.</span></div><form onSubmit={staffPinStep ? submitStaff : e => { e.preventDefault(); if (phone.replace(/\D/g, '').length !== 10) { setError('Enter a valid 10-digit mobile number.'); return }; setStaffPinStep(true); setError('') }}><label htmlFor="staff-phone">Staff mobile number</label><div className="phone-input"><span>+91</span><input id="staff-phone" inputMode="numeric" autoComplete="tel-national" value={phone} onChange={e => setPhone(e.target.value.replace(/\D/g, '').slice(0, 10))} placeholder="9876543210" maxLength={10} required disabled={staffPinStep}/></div>{staffPinStep && <><label htmlFor="staff-pin">Enter your 4-digit PIN</label><input id="staff-pin" inputMode="numeric" autoComplete="current-password" type="password" value={pin} onChange={e => setPin(e.target.value.replace(/\D/g, '').slice(0, 4))} placeholder="••••" minLength={4} maxLength={4} required/><button className="auth-switch resend-code" type="button" onClick={() => { setStaffPinStep(false); setPin(''); setError('') }}>Change staff number</button></>}{error && <div className="form-error" role="alert">{error}</div>}<button className="primary-button sign-in-button" disabled={disabled || (staffPinStep ? pin.length !== 4 : phone.replace(/\D/g, '').length !== 10)}>{busy ? <span className="spinner"/> : staffPinStep ? 'Login as Staff' : 'Continue'}{!busy && <ChevronRight size={17}/>}</button></form></>}
      <p className="auth-legal">By continuing you agree to Billket's <a href="/terms" target="_blank" rel="noopener">Terms of Service</a> and confirm you have read the <a href="/privacy" target="_blank" rel="noopener">Privacy Policy</a>. You must be 18 or older.</p>
    </div></div>
  </div>
}
