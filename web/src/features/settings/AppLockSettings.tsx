import { useState } from 'react'
import { useQueryClient } from '@tanstack/react-query'
import { KeyRound, Lock } from 'lucide-react'
import { ApiError, type Business } from '../../lib/api'
import { lockNow, lockedMinutes, markUnlocked, pinHash, recordFailure, recordSuccess, sharedLock } from '../../lib/appLock'
import { pushRecord } from '../../lib/sync'
import { refreshSyncLog, type LogRecord } from '../../lib/syncLog'
import { Field } from '../../components/FormDialog'

/** Settings → App lock, as in the app: set, change or remove the 4-digit PIN shared by every device. */
export function AppLockSettings({ business, records }: { business: Business; records?: LogRecord[] }) {
  const client = useQueryClient()
  const lock = sharedLock(records)
  const hasPin = !!lock.hash
  const [form, setForm] = useState({ current: '', pin: '', confirm: '' })
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')
  const [notice, setNotice] = useState('')
  const digits = (value: string) => value.replace(/\D/g, '').slice(0, 4)
  const save = async (remove = false) => {
    setError(''); setNotice('')
    if (hasPin) {
      const wait = lockedMinutes(business.id)
      if (wait) { setError(`Too many wrong PINs. Try again in ${wait} minutes.`); return }
      if (pinHash(form.current) !== lock.hash) { const left = recordFailure(business.id); setError(left ? `Current PIN is wrong. ${left} attempt${left === 1 ? '' : 's'} left.` : 'Too many wrong PINs. Try again in 30 minutes.'); return }
      recordSuccess(business.id)
    }
    if (!remove) {
      if (form.pin.length !== 4) { setError('PIN must be exactly 4 digits.'); return }
      if (form.pin !== form.confirm) { setError('PINs do not match.'); return }
    }
    setBusy(true)
    const hash = remove ? '' : pinHash(form.pin)
    try {
      await pushRecord(business.id, 'txn_app_lock', lock.uid ?? business.id, { pin_hash: hash, changed_at: new Date().toISOString() }, 'upsert')
      if (hash) markUnlocked(business.id, hash) // the person here just proved who they are
      setForm({ current: '', pin: '', confirm: '' })
      setNotice(remove ? 'App lock turned off on every device.' : hasPin ? 'PIN changed on every device.' : 'App lock is on. Every device asks for this PIN when it starts.')
      await refreshSyncLog(client, business.id)
    } catch (caught) { setError(caught instanceof ApiError ? caught.message : 'Could not save the PIN. Try again.') }
    finally { setBusy(false) }
  }
  return <section className="set-card"><header><span><KeyRound size={18}/></span><div><h2>App lock (PIN)</h2><p>{hasPin ? 'On. The web and the app ask for this PIN when they start.' : 'Off. Set a 4-digit PIN to lock the web and the app on every device.'}</p></div>{hasPin && <button type="button" className="secondary-button set-lock-now" onClick={lockNow}><Lock size={15}/> Lock now</button>}</header>
    <div className="fd-grid three">
      {hasPin && <Field label="Current PIN"><input type="password" inputMode="numeric" autoComplete="off" value={form.current} onChange={event => setForm(value => ({ ...value, current: digits(event.target.value) }))} /></Field>}
      <Field label={hasPin ? 'New PIN' : 'PIN'}><input type="password" inputMode="numeric" autoComplete="new-password" value={form.pin} onChange={event => setForm(value => ({ ...value, pin: digits(event.target.value) }))} placeholder="4 digits" /></Field>
      <Field label="Confirm PIN"><input type="password" inputMode="numeric" autoComplete="new-password" value={form.confirm} onChange={event => setForm(value => ({ ...value, confirm: digits(event.target.value) }))} /></Field>
    </div>
    {error && <p className="set-lock-msg is-error" role="alert">{error}</p>}{notice && <p className="set-lock-msg" role="status">{notice}</p>}
    <div className="set-lock-actions">{hasPin && <button type="button" className="text-button" disabled={busy || !form.current} onClick={() => void save(true)}>Turn off app lock</button>}<button type="button" className="primary-button" disabled={busy || !form.pin} onClick={() => void save()}>{busy ? 'Saving…' : hasPin ? 'Change PIN' : 'Turn on app lock'}</button></div>
  </section>
}
