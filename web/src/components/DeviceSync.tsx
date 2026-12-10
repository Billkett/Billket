import { useEffect, useMemo, useRef, useState } from 'react'
import { useQuery } from '@tanstack/react-query'
import { AlertTriangle, Monitor, RefreshCw, Smartphone, X } from 'lucide-react'
import { api, businessQueryKey, type Business, type SyncDevice } from '../lib/api'
import { describeDevice, deviceFingerprint, deviceName, devicesNeedingSync } from '../lib/deviceSync'
import './DeviceSync.css'

const STATE_LABEL: Record<SyncDevice['state'], string> = { error: 'Refused', waiting: 'Not uploaded', offline: 'Offline', synced: 'Up to date' }

/**
 * Sync status in the top bar. Phones save every change to the server as they make it; when a
 * phone may still hold bills that have not reached the cloud, this asks the user to connect it. The
 * prompt opens by itself once per browser session for each new situation; clicking the pill always
 * lists every device of the business with its last sync.
 */
export function DeviceSync({ business, refreshing = false }: { business: Business; refreshing?: boolean }) {
  const query = useQuery({
    queryKey: businessQueryKey(business.id, 'sync-devices'),
    queryFn: api.syncDevices,
    refetchInterval: 120_000,
    refetchOnWindowFocus: true,
    retry: false,
  })
  const devices = useMemo(() => query.data?.devices ?? [], [query.data])
  const waiting = useMemo(() => devicesNeedingSync(devices), [devices])
  const [open, setOpen] = useState(false)
  const box = useRef<HTMLDivElement>(null)

  useEffect(() => {
    if (!waiting.length) return
    const key = `billket.device-sync.${business.id}`, stamp = deviceFingerprint(waiting)
    if (sessionStorage.getItem(key) === stamp) return
    sessionStorage.setItem(key, stamp)
    const timer = window.setTimeout(() => setOpen(true), 1200)
    return () => window.clearTimeout(timer)
  }, [waiting, business.id])
  useEffect(() => {
    if (!open) return
    const onKey = (event: KeyboardEvent) => { if (event.key === 'Escape') setOpen(false) }
    const onClick = (event: MouseEvent) => { if (box.current && !box.current.contains(event.target as Node)) setOpen(false) }
    window.addEventListener('keydown', onKey); window.addEventListener('mousedown', onClick)
    return () => { window.removeEventListener('keydown', onKey); window.removeEventListener('mousedown', onClick) }
  }, [open])

  // Online-only: every device saves to the cloud straight away; only changes the server refused need a look.
  const label = !waiting.length ? 'Live' : `${waiting.length} ${waiting.length === 1 ? 'device needs' : 'devices need'} attention`
  const title = !waiting.length ? 'Your devices' : 'Some changes were not saved'
  const others = devices.filter(device => !waiting.includes(device))

  return <div className="dsync" ref={box}>
    {waiting.length
      ? <button className="dsync-pill is-error" aria-expanded={open} aria-haspopup="dialog" onClick={() => setOpen(value => !value)} title="The server refused some changes from a device">
        <AlertTriangle size={15}/><span>{label}</span>
      </button>
      : <button className={`sync-pill dsync-ok ${refreshing ? 'is-refreshing' : ''}`} aria-expanded={open} aria-haspopup="dialog" aria-live="polite" onClick={() => setOpen(value => !value)} title="Everything is saved in Billket Cloud and shared with your devices live. Click to see your devices.">{refreshing ? <RefreshCw size={13} className="dsync-spin"/> : <span/>} {refreshing ? 'Syncing…' : label}</button>}
    {open && <div className="dsync-panel" role="dialog" aria-label="Devices">
      <header className={waiting.length ? '' : 'is-ok'}>
        <div className="dsync-icon">{waiting.length ? <AlertTriangle size={18}/> : <Smartphone size={18}/>}</div>
        <div><b>{title}</b><small>{waiting.length
          ? 'The server refused some changes from a device. Open Billket on it to fix them.'
          : 'Everything is saved in Billket Cloud. Bills from every device appear here within seconds.'}</small></div>
        <button className="icon-button" aria-label="Close" onClick={() => setOpen(false)}><X size={16}/></button>
      </header>
      {query.isLoading ? <p className="dsync-empty">Checking your devices…</p>
        : !devices.length ? <p className="dsync-empty">No phone has reported yet. Phones on Billket 1.0.22 or later appear here.</p>
        : <ul>{[...waiting, ...others].map(device => <DeviceRow key={device.deviceId} device={device} />)}</ul>}
    </div>}
  </div>
}

function DeviceRow({ device }: { device: SyncDevice }) {
  const computer = /pc|mac|windows|linux/i.test(`${device.deviceName ?? ''} ${device.platform ?? ''}`)
  const Icon = computer ? Monitor : Smartphone
  return <li className={`is-${device.state}`}>
    <Icon size={16}/>
    <div>
      <b>{deviceName(device)}<em>{device.state === 'waiting' ? `${device.pendingCount} waiting` : device.state === 'error' ? `${device.failedCount ?? 0} refused` : STATE_LABEL[device.state]}</em></b>
      <small>{describeDevice(device)}</small>
    </div>
  </li>
}
