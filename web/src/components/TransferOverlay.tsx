import { Cloud, CloudDownload, Monitor } from 'lucide-react'
import './TransferOverlay.css'

/**
 * Animated progress for long transfers (import, restore): documents travel from this computer into
 * Billket Cloud (or down from it), with a live count. Matches the phone app's sync screen.
 */
export function TransferOverlay({ title, detail, done, total, direction = 'up' }: { title: string; detail?: string; done: number; total: number; direction?: 'up' | 'down' }) {
  const pct = total > 0 ? Math.min(100, Math.round((done / total) * 100)) : 0
  return <div className="tx-backdrop" role="alertdialog" aria-modal="true" aria-labelledby="tx-title" aria-describedby="tx-detail">
    <div className="tx-card">
      <div className={`tx-scene ${direction === 'down' ? 'is-down' : ''}`} aria-hidden="true">
        <div className="tx-cloud">{direction === 'down' ? <CloudDownload size={40}/> : <Cloud size={40}/>}</div>
        <div className="tx-lane"><i/><i/><i/></div>
        <div className="tx-device"><Monitor size={30}/></div>
      </div>
      <h3 id="tx-title">{title}</h3>
      <p id="tx-detail">{detail ?? `${done.toLocaleString('en-IN')} of ${total.toLocaleString('en-IN')}`}</p>
      <div className="tx-bar" role="progressbar" aria-valuemin={0} aria-valuemax={100} aria-valuenow={pct}><span style={{ width: `${pct}%` }}/></div>
      <small>Keep this tab open until it finishes.</small>
    </div>
  </div>
}
