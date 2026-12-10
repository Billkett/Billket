import { useId } from 'react'

export type StatusArtKind = 'not-found' | 'error' | 'offline' | 'unreachable'

/**
 * Small animated illustrations for full-screen states (page not found, crash, no connection).
 * Pure SVG + CSS (StatusScreen.css): no images to download, sharp at any size, and every
 * animation stops when the device asks for reduced motion. Decorative only (aria-hidden):
 * the heading and text next to it say everything.
 */
export function StatusArt({ kind }: { kind: StatusArtKind }) {
  const id = useId().replace(/:/g, '')
  return <svg className={`sa sa-${kind}`} viewBox="0 0 320 200" aria-hidden="true" focusable="false">
    <defs>
      <linearGradient id={`${id}-brand`} x1="0" y1="0" x2="1" y2="1">
        <stop offset="0" stopColor="#1a237e" /><stop offset="0.55" stopColor="#2e3192" /><stop offset="1" stopColor="#5c6bc0" />
      </linearGradient>
      <linearGradient id={`${id}-coin`} x1="0" y1="0" x2="1" y2="1">
        <stop offset="0" stopColor="#fde68a" /><stop offset="0.5" stopColor="#fbbf24" /><stop offset="1" stopColor="#d97706" />
      </linearGradient>
      <radialGradient id={`${id}-glow`} cx="0.5" cy="0.5" r="0.5">
        <stop offset="0" stopColor="#e0e3ff" /><stop offset="1" stopColor="#e0e3ff" stopOpacity="0" />
      </radialGradient>
    </defs>
    <ellipse className="sa-glow" cx="160" cy="104" rx="150" ry="96" fill={`url(#${id}-glow)`} />
    {kind === 'not-found' && <NotFound id={id} />}
    {kind === 'error' && <Crash id={id} />}
    {(kind === 'offline' || kind === 'unreachable') && <Connection id={id} offline={kind === 'offline'} />}
    <Sparkle x={34} y={44} delay={0} />
    <Sparkle x={292} y={150} delay={1.1} />
    <Sparkle x={118} y={22} delay={2.2} small />
  </svg>
}

function Sparkle({ x, y, delay, small }: { x: number; y: number; delay: number; small?: boolean }) {
  const s = small ? 4 : 6
  return <path className="sa-twinkle" style={{ animationDelay: `${delay}s` }} fill="#818cf8"
    d={`M${x} ${y - s}Q${x} ${y} ${x + s} ${y}Q${x} ${y} ${x} ${y + s}Q${x} ${y} ${x - s} ${y}Q${x} ${y} ${x} ${y - s}Z`} />
}

/** A torn bill drifting about; used by the 404 and crash art. */
function Receipt({ x, y, w, h, className }: { x: number; y: number; w: number; h: number; className?: string }) {
  const teeth = 6
  const step = w / teeth
  let zig = ''
  for (let i = teeth; i > 0; i--) zig += `L${x + (i - 0.5) * step} ${y + h - 5}L${x + (i - 1) * step} ${y + h}`
  return <g className={className}>
    <path d={`M${x + 6} ${y}H${x + w - 6}Q${x + w} ${y} ${x + w} ${y + 6}V${y + h}${zig}V${y + 6}Q${x} ${y} ${x + 6} ${y}Z`}
      fill="#fff" stroke="#c7cdf5" strokeWidth="1.5" strokeLinejoin="round" />
    <rect x={x + 8} y={y + 9} width={w * 0.45} height="4" rx="2" fill="#2e3192" opacity="0.85" />
    {[0, 1, 2].map(i => <g key={i}>
      <rect x={x + 8} y={y + 20 + i * 9} width={w * 0.42} height="3" rx="1.5" fill="#cbd5e1" />
      <rect x={x + w - 8 - w * 0.2} y={y + 20 + i * 9} width={w * 0.2} height="3" rx="1.5" fill="#cbd5e1" />
    </g>)}
    <rect x={x + 8} y={y + h - 16} width={w - 16} height="1.5" fill="#e2e8f0" />
  </g>
}

function NotFound({ id }: { id: string }) {
  return <g>
    <ellipse className="sa-shadow" cx="160" cy="176" rx="34" ry="5" fill="#1e1b4b" opacity="0.12" />
    <text x="74" y="146" textAnchor="middle" className="sa-digit" fill={`url(#${id}-brand)`}>4</text>
    <text x="246" y="146" textAnchor="middle" className="sa-digit" fill={`url(#${id}-brand)`}>4</text>
    <g className="sa-bob">
      <g className="sa-flip">
        <circle cx="160" cy="104" r="40" fill={`url(#${id}-coin)`} />
        <circle cx="160" cy="104" r="40" fill="none" stroke="#b45309" strokeOpacity="0.35" strokeWidth="2" />
        <circle cx="160" cy="104" r="31" fill="none" stroke="#fff" strokeOpacity="0.7" strokeWidth="2" strokeDasharray="2 5" strokeLinecap="round" />
        <text x="160" y="119" textAnchor="middle" className="sa-rupee">₹</text>
        <path d="M134 86a30 30 0 0 1 18-12" stroke="#fff" strokeOpacity="0.8" strokeWidth="4" strokeLinecap="round" fill="none" />
      </g>
    </g>
    <Receipt className="sa-drift" x={250} y={14} w={46} h={58} />
    <g className="sa-search">
      <circle cx="58" cy="168" r="12" fill="#fff" fillOpacity="0.7" stroke="#2e3192" strokeWidth="4" />
      <path d="M67 177l11 11" stroke="#2e3192" strokeWidth="6" strokeLinecap="round" />
    </g>
  </g>
}

function Crash({ id }: { id: string }) {
  return <g>
    <ellipse className="sa-shadow sa-shadow-still" cx="160" cy="180" rx="56" ry="6" fill="#1e1b4b" opacity="0.1" />
    <g className="sa-shake">
      <Receipt x={112} y={26} w={96} h={140} />
      <path className="sa-crack" d="M112 92l22 6-10 12 24 4-8 14 20 2" fill="none" stroke="#dc2626" strokeWidth="3" strokeLinecap="round" strokeLinejoin="round" />
      <circle cx="160" cy="138" r="13" fill="#fee2e2" />
      <path d="M160 131v8M160 144v.5" stroke="#dc2626" strokeWidth="3" strokeLinecap="round" />
    </g>
    <g className="sa-spin">
      <circle cx="238" cy="146" r="17" fill="none" stroke={`url(#${id}-brand)`} strokeWidth="9" strokeDasharray="5.6 4.1" />
      <circle cx="238" cy="146" r="13" fill={`url(#${id}-brand)`} />
      <circle cx="238" cy="146" r="5" fill="#fff" />
    </g>
    <g className="sa-spin-back">
      <circle cx="264" cy="118" r="10" fill="none" stroke="#818cf8" strokeWidth="6" strokeDasharray="3.6 3.25" />
      <circle cx="264" cy="118" r="7.5" fill="#818cf8" />
      <circle cx="264" cy="118" r="3" fill="#fff" />
    </g>
  </g>
}

function Connection({ id, offline }: { id: string; offline: boolean }) {
  return <g>
    <ellipse cx="160" cy="176" rx="120" ry="6" fill="#1e1b4b" opacity="0.07" />
    {/* phone */}
    <g className="sa-bob sa-bob-slow">
      <rect x="44" y="58" width="60" height="104" rx="13" fill={`url(#${id}-brand)`} />
      <rect x="50" y="68" width="48" height="80" rx="6" fill="#fff" />
      <rect x="66" y="62" width="16" height="3" rx="1.5" fill="#fff" opacity="0.5" />
      <rect x="56" y="76" width="22" height="4" rx="2" fill="#2e3192" />
      {[0, 1, 2, 3].map(i => <rect key={i} x="56" y={88 + i * 10} width={i % 2 ? 26 : 36} height="3" rx="1.5" fill="#cbd5e1" />)}
      <rect x="56" y="132" width="36" height="9" rx="4.5" fill="#e0e3ff" />
    </g>
    {/* signal above the phone */}
    <g className={offline ? 'sa-wifi is-off' : 'sa-wifi'} transform="translate(74 30)">
      <path className="sa-arc sa-arc-3" d="M-22 -6a31 31 0 0 1 44 0" />
      <path className="sa-arc sa-arc-2" d="M-14 2a20 20 0 0 1 28 0" />
      <path className="sa-arc sa-arc-1" d="M-6 10a9 9 0 0 1 12 0" />
      <circle cx="0" cy="15" r="3" fill={offline ? '#d97706' : '#2e3192'} />
      {offline && <path d="M-20 -14L20 22" stroke="#d97706" strokeWidth="4" strokeLinecap="round" />}
    </g>
    {/* cloud */}
    <g className="sa-bob" style={{ animationDelay: '-1.2s' }}>
      <path d="M206 128h70a22 22 0 0 0 0-44 32 32 0 0 0-61-6 25 25 0 0 0-9 50z" fill="#fff" stroke="#c7cdf5" strokeWidth="2" strokeLinejoin="round" />
      <text x="236" y="114" textAnchor="middle" className="sa-cloud-b" fill={`url(#${id}-brand)`}>B</text>
      {!offline && <g>
        <circle className="sa-ping" cx="276" cy="82" r="11" fill="#f59e0b" />
        <circle cx="276" cy="82" r="11" fill="#f59e0b" />
        <path d="M276 76v7M276 87.5v.5" stroke="#fff" strokeWidth="3" strokeLinecap="round" />
      </g>}
    </g>
    {/* the line between them */}
    {offline ? <g>
      <path d="M112 112H146" className="sa-wire" />
      <path d="M176 112H200" className="sa-wire" />
      <circle className="sa-packet sa-packet-stop" cx="114" cy="112" r="4.5" fill="#2e3192" />
      <g className="sa-unplug"><circle cx="161" cy="112" r="10" fill="#fff7ed" stroke="#fdba74" strokeWidth="1.5" /><path d="M157 108l8 8M165 108l-8 8" stroke="#d97706" strokeWidth="2.5" strokeLinecap="round" /></g>
    </g> : <g>
      <path d="M112 112H200" className="sa-wire" />
      <circle className="sa-packet sa-packet-bounce" cx="114" cy="112" r="4.5" fill="#2e3192" />
      <circle className="sa-packet sa-packet-bounce" style={{ animationDelay: '0.9s' }} cx="114" cy="112" r="4.5" fill="#818cf8" />
    </g>}
  </g>
}
