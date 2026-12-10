import type { CSSProperties, ReactNode } from 'react'
import './Skeleton.css'

type Size = number | string

/** A single shimmering placeholder block. Decorative: the surrounding <SkeletonRegion> announces the loading state. */
export function Sk({ w, h = 12, r, className = '', style }: { w?: Size; h?: Size; r?: Size; className?: string; style?: CSSProperties }) {
  return <span aria-hidden="true" className={`sk ${className}`} style={{ width: w, height: h, borderRadius: r, ...style }} />
}

/** Wraps skeleton markup so assistive tech hears one polite "Loading …" message instead of empty shapes. */
export function SkeletonRegion({ label, className = '', style, children }: { label: string; className?: string; style?: CSSProperties; children: ReactNode }) {
  return <div className={`sk-region ${className}`} style={style} role="status" aria-live="polite" aria-busy="true"><span className="sr-only">{label}</span>{children}</div>
}

/** Rows that mimic a data table: optional leading avatar, a two-line primary cell, then value columns. */
export function SkeletonTable({ label, rows = 5, columns = 4, avatar = false }: { label: string; rows?: number; columns?: number; avatar?: boolean }) {
  return <SkeletonRegion label={label} className="sk-table" style={{ '--sk-cols': columns - 1 } as CSSProperties}>
    <div className="sk-table-head">{Array.from({ length: columns }, (_, index) => <Sk key={index} w={index === 0 ? 72 : 56} h={10} />)}</div>
    {Array.from({ length: rows }, (_, row) => <div className="sk-table-row" key={row} style={{ animationDelay: `${row * 60}ms` }}>
      <span className="sk-table-primary">{avatar && <Sk w={40} h={40} r={12} />}<span className="sk-stack"><Sk w={`${62 - (row % 3) * 9}%`} h={13} /><Sk w={`${38 - (row % 2) * 8}%`} h={10} /></span></span>
      {Array.from({ length: columns - 1 }, (_, column) => <Sk key={column} w={column === columns - 2 ? 84 : `${48 + ((row + column) % 3) * 10}%`} h={13} className={column === columns - 2 ? 'sk-end' : ''} />)}
    </div>)}
  </SkeletonRegion>
}

/** A row of metric cards — icon tile, label, big number, hint. */
export function SkeletonMetrics({ label, count = 3, className = '' }: { label: string; count?: number; className?: string }) {
  return <SkeletonRegion label={label} className={`sk-metrics ${className}`}>
    {Array.from({ length: count }, (_, index) => <div className="sk-card sk-metric" key={index}>
      <Sk w={40} h={40} r={12} />
      <span className="sk-stack"><Sk w="46%" h={11} /><Sk w="58%" h={24} r={7} /><Sk w="70%" h={10} /></span>
    </div>)}
  </SkeletonRegion>
}

/** Two-column list of entity cards (parties) or a grid of tiles (bank accounts). */
export function SkeletonList({ label, rows = 6, twoColumn = false }: { label: string; rows?: number; twoColumn?: boolean }) {
  return <SkeletonRegion label={label} className={`sk-list ${twoColumn ? 'is-two-column' : ''}`}>
    {Array.from({ length: rows }, (_, row) => <div className="sk-list-row" key={row}>
      <Sk w={44} h={44} r={14} />
      <span className="sk-stack"><Sk w={`${58 - (row % 3) * 10}%`} h={14} /><Sk w="34%" h={11} /><Sk w="46%" h={10} /></span>
      <span className="sk-stack sk-end-stack"><Sk w={70} h={10} /><Sk w={56} h={14} /></span>
    </div>)}
  </SkeletonRegion>
}

export function SkeletonTiles({ label, count = 3 }: { label: string; count?: number }) {
  return <SkeletonRegion label={label} className="sk-tiles">
    {Array.from({ length: count }, (_, index) => <div className="sk-tile" key={index}>
      <span className="sk-tile-top"><Sk w={36} h={36} r={10} /><Sk w={52} h={20} r={999} /></span>
      <Sk w="62%" h={18} /><Sk w="40%" h={12} /><Sk w="48%" h={14} style={{ marginTop: 14 }} />
      <span className="sk-tile-foot"><Sk w="36%" h={11} /><Sk w="30%" h={16} /></span>
    </div>)}
  </SkeletonRegion>
}

/** Full workspace page placeholder: title block, metric row and one panel. Used while routes, plans or businesses load. */
export function PageSkeleton({ label = 'Loading workspace' }: { label?: string }) {
  return <SkeletonRegion label={label} className="sk-page">
    <div className="sk-page-head"><span className="sk-stack"><Sk w={120} h={11} /><Sk w={280} h={34} r={9} /><Sk w={360} h={14} /></span><Sk w={112} h={42} r={10} /></div>
    <div className="sk-metrics">{Array.from({ length: 3 }, (_, index) => <div className="sk-card sk-metric" key={index}><Sk w={40} h={40} r={12} /><span className="sk-stack"><Sk w="46%" h={11} /><Sk w="58%" h={24} r={7} /><Sk w="70%" h={10} /></span></div>)}</div>
    <div className="sk-card sk-panel">
      <div className="sk-panel-head"><span className="sk-stack"><Sk w={150} h={18} /><Sk w={220} h={12} /></span></div>
      {Array.from({ length: 5 }, (_, row) => <div className="sk-table-row" key={row}><span className="sk-table-primary"><span className="sk-stack"><Sk w={`${60 - (row % 3) * 9}%`} h={13} /><Sk w="34%" h={10} /></span></span><Sk w="52%" h={13} /><Sk w="44%" h={13} /><Sk w={84} h={13} className="sk-end" /></div>)}
    </div>
  </SkeletonRegion>
}

/** Thin indeterminate bar for background refreshes — content stays visible underneath. */
export function TopProgress({ active }: { active: boolean }) {
  return <div className={`top-progress ${active ? 'is-active' : ''}`} role="progressbar" aria-hidden={!active} aria-label="Refreshing data" />
}
