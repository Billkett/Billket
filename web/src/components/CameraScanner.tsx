import { useEffect, useRef, useState } from 'react'
import { Loader2, X } from 'lucide-react'
import './CameraScanner.css'

import { DetectorApi } from '../lib/scan'

/** Camera barcode scanner, like the app's scan button. Calls onCode once with the first code read. */
export function CameraScanner({ onCode, onClose }: { onCode: (code: string) => void; onClose: () => void }) {
  const video = useRef<HTMLVideoElement>(null)
  const [state, setState] = useState<'starting' | 'scanning' | 'error'>('starting')
  const [message, setMessage] = useState('')
  useEffect(() => {
    let stream: MediaStream | null = null
    let stopped = false
    let timer = 0
    const start = async () => {
      try {
        stream = await navigator.mediaDevices.getUserMedia({ video: { facingMode: 'environment' }, audio: false })
        if (stopped || !video.current || !DetectorApi) return
        video.current.srcObject = stream
        await video.current.play()
        setState('scanning')
        const detector = new DetectorApi({ formats: ['ean_13', 'ean_8', 'upc_a', 'upc_e', 'code_128', 'code_39', 'qr_code'] })
        const tick = async () => {
          if (stopped || !video.current) return
          try {
            const [hit] = await detector.detect(video.current)
            if (hit?.rawValue) { stopped = true; navigator.vibrate?.(60); onCode(hit.rawValue.trim()); return }
          } catch { /* frame not ready */ }
          timer = window.setTimeout(() => void tick(), 180)
        }
        void tick()
      } catch (caught) {
        setState('error')
        setMessage(caught instanceof DOMException && caught.name === 'NotAllowedError' ? 'Camera permission was refused. Allow the camera in your browser’s site settings and try again.' : 'No camera could be opened on this device.')
      }
    }
    void start()
    const escape = (event: KeyboardEvent) => { if (event.key === 'Escape') { event.stopPropagation(); onClose() } }
    window.addEventListener('keydown', escape, true)
    return () => { stopped = true; window.clearTimeout(timer); stream?.getTracks().forEach(track => track.stop()); window.removeEventListener('keydown', escape, true) }
  }, [onCode, onClose])

  return <div className="cam-backdrop" role="presentation" onMouseDown={event => { if (event.target === event.currentTarget) onClose() }}>
    <section className="cam-dialog" role="dialog" aria-modal="true" aria-label="Scan barcode">
      <header><b>Scan barcode</b><button type="button" className="icon-button" aria-label="Close scanner" onClick={onClose}><X size={18}/></button></header>
      <div className="cam-view"><video ref={video} muted playsInline />{state === 'scanning' && <span className="cam-frame" aria-hidden="true" />}
        {state === 'starting' && <div className="cam-overlay"><Loader2 size={22} className="spin-icon"/> Opening camera…</div>}
        {state === 'error' && <div className="cam-overlay is-error">{message}</div>}</div>
      <p>Point the camera at the product’s barcode. It is added as soon as it is read.</p>
    </section>
  </div>
}
