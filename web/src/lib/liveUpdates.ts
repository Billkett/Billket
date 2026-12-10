import { useEffect, useState } from 'react'
import { useQueryClient } from '@tanstack/react-query'
import { API_BASE_URL, LIVE_CLIENT_ID, api, apiUsesSafeTransport } from './api'

// Live updates: while the workspace is open, the server says "something changed"
// the moment a phone or another tab saves, and the page fetches the new data at
// once. Only that signal travels on this connection, never business data.

export { LIVE_CLIENT_ID }

export type LiveMessage = { event: string; data: Record<string, unknown> }

/** Splits Server-Sent Events text into messages; returns what is left of an unfinished one. */
export function parseSse(buffer: string): { messages: LiveMessage[]; rest: string } {
  const text = buffer.replace(/\r\n/g, '\n')
  const messages: LiveMessage[] = []
  let rest = text
  for (let end = rest.indexOf('\n\n'); end >= 0; end = rest.indexOf('\n\n')) {
    const block = rest.slice(0, end)
    rest = rest.slice(end + 2)
    let event = 'message'
    let data = ''
    for (const line of block.split('\n')) {
      if (line.startsWith(':')) continue
      if (line.startsWith('event:')) event = line.slice(6).trim()
      if (line.startsWith('data:')) data += line.slice(5).trim()
    }
    if (!data) continue
    try {
      const parsed = JSON.parse(data) as unknown
      if (parsed && typeof parsed === 'object') messages.push({ event, data: parsed as Record<string, unknown> })
    } catch { /* not one of ours */ }
  }
  return { messages, rest }
}

/** True when a "changes" signal came from somewhere other than this tab. */
export function isFromElsewhere(message: LiveMessage, clientId = LIVE_CLIENT_ID) {
  return message.event === 'changes' && message.data.source !== clientId
}

/**
 * Keeps the live connection open for a business and refreshes its data when another
 * device changes it. Returns whether the connection is currently open.
 */
export function useLiveUpdates(businessId: string | undefined, enabled = true) {
  const queryClient = useQueryClient()
  const [connected, setConnected] = useState(false)

  useEffect(() => {
    if (!enabled || !businessId || !API_BASE_URL || !apiUsesSafeTransport || typeof fetch === 'undefined') return
    let stopped = false
    let controller: AbortController | null = null
    let retryTimer: ReturnType<typeof setTimeout> | undefined
    let refreshTimer: ReturnType<typeof setTimeout> | undefined
    let failures = 0
    let everConnected = false

    // Several signals close together become one refresh.
    const refresh = () => {
      if (refreshTimer) return
      refreshTimer = setTimeout(() => {
        refreshTimer = undefined
        void queryClient.invalidateQueries({ queryKey: ['business-data', businessId] })
      }, 300)
    }

    const retry = (seconds: number) => {
      setConnected(false)
      if (stopped) return
      retryTimer = setTimeout(() => { void connect() }, seconds * 1000)
    }

    const connect = async () => {
      if (stopped) return
      const session = api.session()
      if (!session?.token) return retry(30)
      controller = new AbortController()
      try {
        const response = await fetch(`${API_BASE_URL}/api/v1/sync/live`, {
          headers: {
            Accept: 'text/event-stream',
            Authorization: `Bearer ${session.token}`,
            'X-Business-Id': businessId,
            'X-Client-Platform': 'web',
            'X-Live-Client': LIVE_CLIENT_ID,
          },
          credentials: 'omit',
          signal: controller.signal,
        })
        if (response.status === 401) {
          await response.body?.cancel()
          try { await api.refresh() } catch { /* the next normal request signs out if needed */ }
          failures++
          return retry(Math.min(60, 5 * failures))
        }
        if (!response.ok || !response.body) {
          await response.body?.cancel()
          failures++
          // A plan without the web, or a busy server: try again much later.
          return retry(response.status === 403 || response.status === 503 ? 60 : Math.min(30, 2 ** Math.min(failures, 5)))
        }
        const reader = response.body.getReader()
        const decoder = new TextDecoder()
        let buffer = ''
        for (;;) {
          const { value, done } = await reader.read()
          if (done) break
          const parsed = parseSse(buffer + decoder.decode(value, { stream: true }))
          buffer = parsed.rest
          for (const message of parsed.messages) {
            if (message.event === 'ready') {
              failures = 0
              setConnected(true)
              // Back after a break: something may have changed meanwhile.
              if (everConnected) refresh()
              everConnected = true
            } else if (isFromElsewhere(message)) {
              refresh()
            }
          }
        }
        retry(1)
      } catch {
        if (stopped) return
        failures++
        retry(Math.min(30, 2 ** Math.min(failures, 5)))
      }
    }

    void connect()
    return () => {
      stopped = true
      controller?.abort()
      if (retryTimer) clearTimeout(retryTimer)
      if (refreshTimer) clearTimeout(refreshTimer)
      setConnected(false)
    }
  }, [businessId, enabled, queryClient])

  return connected
}
