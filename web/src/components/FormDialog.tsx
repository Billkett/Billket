import { useEffect, useId, type FormEvent, type ReactNode } from 'react'
import { X } from 'lucide-react'
import './FormDialog.css'

/** Shared modal form: blurred backdrop, sticky header and footer, Escape/backdrop close (blocked while saving). */
export function FormDialog({ title, kicker, icon, width = 560, busy = false, error, submitLabel, busyLabel = 'Saving…', submitDisabled, onClose, onSubmit, children, footerNote, danger }: {
  title: string; kicker?: string; icon?: ReactNode; width?: number; busy?: boolean; error?: string; submitLabel: string; busyLabel?: string; submitDisabled?: boolean
  onClose: () => void; onSubmit: () => void; children: ReactNode; footerNote?: ReactNode; danger?: boolean
}) {
  const titleId = useId()
  useEffect(() => {
    const onKey = (event: KeyboardEvent) => { if (event.key === 'Escape' && !busy) onClose() }
    window.addEventListener('keydown', onKey)
    return () => window.removeEventListener('keydown', onKey)
  }, [busy, onClose])
  const submit = (event: FormEvent) => { event.preventDefault(); if (!busy) onSubmit() }
  return <div className="fd-backdrop" role="presentation" onMouseDown={event => { if (event.target === event.currentTarget && !busy) onClose() }}>
    <form className="fd-dialog" style={{ width: `min(${width}px, 100%)` }} role="dialog" aria-modal="true" aria-labelledby={titleId} onSubmit={submit} noValidate>
      <header className="fd-head">
        <div>{kicker && <span className="fd-kicker">{icon}{kicker}</span>}<h2 id={titleId}>{title}</h2></div>
        <button type="button" className="icon-button" onClick={onClose} disabled={busy} aria-label="Close"><X size={20}/></button>
      </header>
      <div className="fd-body">{children}</div>
      {error && <p className="fd-error" role="alert">{error}</p>}
      <footer className="fd-foot">
        {footerNote ? <span className="fd-note">{footerNote}</span> : <span />}
        <div className="fd-actions"><button type="button" className="secondary-button" onClick={onClose} disabled={busy}>Cancel</button><button type="submit" className={danger ? 'primary-button fd-danger' : 'primary-button'} disabled={busy || submitDisabled}>{busy ? <><span className="spinner"/> {busyLabel}</> : submitLabel}</button></div>
      </footer>
    </form>
  </div>
}

export function Field({ label, hint, optional, error, full, children }: { label: string; hint?: ReactNode; optional?: boolean; error?: string; full?: boolean; children: ReactNode }) {
  return <label className={`fd-field ${full ? 'is-full' : ''} ${error ? 'has-error' : ''}`}><span>{label}{optional && <em>Optional</em>}</span>{children}{error ? <small className="fd-field-error">{error}</small> : hint ? <small>{hint}</small> : null}</label>
}

export function Segmented<T extends string>({ value, options, onChange, label }: { value: T; options: readonly (readonly [T, string])[]; onChange: (value: T) => void; label: string }) {
  return <div className="fd-segment" role="radiogroup" aria-label={label} style={{ gridTemplateColumns: `repeat(${options.length}, minmax(0, 1fr))` }}>{options.map(([option, text]) => <button type="button" role="radio" aria-checked={value === option} key={option} className={value === option ? 'active' : ''} onClick={() => onChange(option)}>{text}</button>)}</div>
}
