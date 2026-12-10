import { useEffect, useRef, useState } from 'react'
import { Delete, Lock, LogOut } from 'lucide-react'
import type { Business } from '../lib/api'
import { isUnlocked, LOCK_EVENT, lockNow, lockedMinutes, markLocked, markUnlocked, pinHash, recordFailure, recordSuccess, sharedLock } from '../lib/appLock'
import { useSettingsLog } from '../lib/syncLog'
import './AppLock.css'

/** The app's PIN lock screen. Shown on a fresh start, and when someone chooses "Lock now", if the business has a PIN. */
export function AppLock({ business, onSignOut }: { business: Business; onSignOut: () => void }) {
  const log = useSettingsLog(business.id)
  const hash = sharedLock(log.data?.records).hash
  const [, setTick] = useState(0)
  const [pin, setPin] = useState('')
  const [message, setMessage] = useState('')
  const locked = !!hash && !isUnlocked(business.id, hash)

  useEffect(() => {
    const onLock = () => { markLocked(business.id); setPin(''); setMessage(''); setTick(value => value + 1) }
    window.addEventListener(LOCK_EVENT, onLock)
    return () => window.removeEventListener(LOCK_EVENT, onLock)
  }, [business.id])

  const submit = (value: string) => {
    const wait = lockedMinutes(business.id)
    if (wait) { setPin(''); setMessage(`Too many wrong PINs. Try again in ${wait} minute${wait === 1 ? '' : 's'}.`); return }
    if (pinHash(value) === hash) { recordSuccess(business.id); markUnlocked(business.id, hash); setPin(''); setMessage(''); setTick(t => t + 1); return }
    const left = recordFailure(business.id)
    setPin('')
    setMessage(left ? `Wrong PIN. ${left} attempt${left === 1 ? '' : 's'} left.` : 'Too many wrong PINs. Try again in 30 minutes.')
  }
  const press = (digit: string) => {
    if (pin.length >= 4) return
    const next = pin + digit
    setPin(next)
    if (next.length === 4) window.setTimeout(() => submit(next), 120)
  }
  // The keyboard listener always calls the latest press().
  const pressRef = useRef(press)
  useEffect(() => { pressRef.current = press })

  useEffect(() => {
    if (!locked) return
    const onKey = (event: KeyboardEvent) => {
      if (/^\d$/.test(event.key)) { event.preventDefault(); pressRef.current(event.key) }
      else if (event.key === 'Backspace') { event.preventDefault(); setPin(current => current.slice(0, -1)) }
    }
    window.addEventListener('keydown', onKey, true)
    return () => window.removeEventListener('keydown', onKey, true)
  }, [locked])

  if (!locked) return null
  return <div className="lock-screen" role="dialog" aria-modal="true" aria-labelledby="lock-title">
    <div className="lock-card">
      <span className="lock-icon"><Lock size={26}/></span>
      <h1 id="lock-title">App locked</h1>
      <p>Enter your 4-digit PIN to open <b>{business.name}</b></p>
      <div className={`lock-dots ${message ? 'is-error' : ''}`} aria-label={`${pin.length} of 4 digits entered`}>{[0, 1, 2, 3].map(index => <span key={index} className={index < pin.length ? 'filled' : ''} />)}</div>
      <p className="lock-message" role="alert">{message}</p>
      <div className="lock-pad">
        {['1', '2', '3', '4', '5', '6', '7', '8', '9'].map(digit => <button key={digit} onClick={() => press(digit)}>{digit}</button>)}
        <span />
        <button onClick={() => press('0')}>0</button>
        <button aria-label="Delete last digit" onClick={() => setPin(current => current.slice(0, -1))}><Delete size={20}/></button>
      </div>
      <button className="text-button lock-out" onClick={onSignOut}><LogOut size={15}/> Sign out instead</button>
    </div>
  </div>
}

/** "Lock now" in the top bar, shown once the business has a PIN. */
export function LockButton({ business }: { business: Business }) {
  const log = useSettingsLog(business.id)
  if (!sharedLock(log.data?.records).hash) return null
  return <button className="icon-button" onClick={lockNow} aria-label="Lock Billket now" title="Lock now"><Lock size={18}/></button>
}
