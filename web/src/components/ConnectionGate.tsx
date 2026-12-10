import { useQueryClient } from '@tanstack/react-query'
import { RefreshCw } from 'lucide-react'
import { useCallback, useEffect, useRef, useState } from 'react'
import { api, CONNECTION_EVENT, currentConnection, reportConnection, type ConnectionState } from '../lib/api'
import { StatusScreen } from './StatusScreen'
import './ConnectionGate.css'

/**
 * Billket is online-only. While there is no connection to Billket this covers the workspace,
 * so nothing new can be entered or saved, and nothing old is shown as if it were current.
 * The page underneath stays mounted, so what was typed is still there afterwards (it has not
 * been saved, and is never kept for later). No polling while the connection is fine: it reacts
 * to the browser's online/offline events and to requests that fail, and while down it checks
 * Billket's health with growing pauses (5 s → 60 s). When the connection is back, every list
 * and figure is reloaded from the server.
 */
export function ConnectionGate() {
  const queryClient = useQueryClient()
  const [state, setState] = useState<ConnectionState>(() => (typeof navigator !== 'undefined' && navigator.onLine === false ? 'offline' : currentConnection()))
  const [checking, setChecking] = useState(false)
  const attempt = useRef(0)
  const timer = useRef<ReturnType<typeof setTimeout> | undefined>(undefined)
  const wasDown = useRef(false)

  const check = useCallback(async () => {
    setChecking(true)
    const ok = await api.reachable()
    setChecking(false)
    if (!ok) reportConnection(navigator.onLine === false ? 'offline' : 'unreachable')
    return ok
  }, [])

  useEffect(() => {
    const onChange = (event: Event) => setState((event as CustomEvent<ConnectionState>).detail)
    const onOffline = () => reportConnection('offline')
    const onOnline = () => { void check() }
    window.addEventListener(CONNECTION_EVENT, onChange)
    window.addEventListener('offline', onOffline)
    window.addEventListener('online', onOnline)
    if (navigator.onLine === false) reportConnection('offline')
    return () => { window.removeEventListener(CONNECTION_EVENT, onChange); window.removeEventListener('offline', onOffline); window.removeEventListener('online', onOnline) }
  }, [check])

  // While down: check again with growing pauses. Back up: reload everything from the server.
  useEffect(() => {
    clearTimeout(timer.current)
    if (state === 'ok') {
      if (attempt.current > 0 || wasDown.current) void queryClient.invalidateQueries()
      attempt.current = 0; wasDown.current = false
      return
    }
    wasDown.current = true
    const schedule = () => {
      const pause = Math.min(60_000, 5_000 * 2 ** attempt.current)
      attempt.current += 1
      timer.current = setTimeout(async () => { if (!(await check())) schedule() }, pause)
    }
    schedule()
    return () => clearTimeout(timer.current)
  }, [state, check, queryClient])

  if (state === 'ok') return null
  const offline = state === 'offline'
  return <div className="conn-gate" role="alertdialog" aria-modal="true" aria-labelledby="conn-title" aria-describedby="conn-desc">
    <div className="conn-card">
      <StatusScreen
        art={offline ? 'offline' : 'unreachable'}
        layout="card"
        titleId="conn-title"
        descriptionId="conn-desc"
        title={offline ? 'You’re not connected to the internet' : 'We’re having trouble connecting to Billket'}
        actions={<button type="button" className="ss-btn conn-retry" onClick={() => { attempt.current = 0; void check() }} disabled={checking}>
          <RefreshCw size={16} className={checking ? 'conn-spin' : undefined} aria-hidden="true" />{checking ? 'Checking…' : 'Try again'}
        </button>}
        footer={<p className="ss-note">Anything you were typing is still on the page, but it has <b>not</b> been saved. Save it again once you’re back online.</p>}
      >
        <p>{offline
          ? 'Billket requires an internet connection. Please reconnect to continue.'
          : 'Your internet seems to be working, but Billket is not answering right now. Please try again in a moment.'}</p>
      </StatusScreen>
    </div>
  </div>
}
