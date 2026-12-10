import { describe, expect, it } from 'vitest'
import { isFromElsewhere, LIVE_CLIENT_ID, parseSse } from './liveUpdates'

describe('live updates stream', () => {
  it('reads messages split across chunks and skips pings', () => {
    const a = parseSse('retry: 5000\nevent: ready\ndata: {"at":"x"')
    expect(a.messages).toEqual([])
    const b = parseSse(a.rest + '}\n\n: ping\n\nevent: changes\ndata: {"source":"phone-1"}\n\n')
    expect(b.messages.map(m => m.event)).toEqual(['ready', 'changes'])
    expect(b.rest).toBe('')
  })

  it('ignores broken data and handles CRLF', () => {
    expect(parseSse('event: changes\r\ndata: nope\r\n\r\n').messages).toEqual([])
    expect(parseSse('event: changes\r\ndata: {"source":null}\r\n\r\n').messages).toHaveLength(1)
  })

  it('this tab ignores its own saves but not other devices', () => {
    expect(LIVE_CLIENT_ID).toMatch(/^web-/)
    expect(isFromElsewhere({ event: 'changes', data: { source: LIVE_CLIENT_ID } })).toBe(false)
    expect(isFromElsewhere({ event: 'changes', data: { source: 'app-phone' } })).toBe(true)
    expect(isFromElsewhere({ event: 'changes', data: { source: null } })).toBe(true)
    expect(isFromElsewhere({ event: 'ready', data: {} })).toBe(false)
  })
})
