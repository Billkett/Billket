// @vitest-environment jsdom
import { cleanup, render, screen } from '@testing-library/react'
import { afterEach, describe, expect, it } from 'vitest'
import { NotFoundPage, WorkspaceNotFound } from './NotFoundPage'
import { StatusScreen } from './StatusScreen'

describe('status screens', () => {
  afterEach(cleanup)

  it('shows a full-screen 404 with the address, ways out, and noindex', () => {
    render(<NotFoundPage path="/old-link" />)
    expect(screen.getByRole('heading', { level: 1 }).textContent).toMatch(/isn’t on the bill/)
    expect(screen.getByText('/old-link')).toBeTruthy()
    expect(screen.getByRole('link', { name: 'Back to home' })).toBeTruthy()
    expect(screen.getByRole('navigation', { name: 'Popular pages' }).querySelectorAll('a').length).toBe(4)
    expect(document.querySelector('meta[name="robots"]')?.getAttribute('content')).toBe('noindex, follow')
  })

  it('keeps the illustration out of screen readers', () => {
    const { container } = render(<StatusScreen art="offline" layout="card" title="Offline">Reconnect</StatusScreen>)
    expect(container.querySelector('svg')?.getAttribute('aria-hidden')).toBe('true')
    expect(screen.getByRole('heading', { level: 2 }).textContent).toBe('Offline')
  })

  it('offers the dashboard inside the workspace', () => {
    render(<WorkspaceNotFound path="/nowhere" onHome={() => undefined} />)
    expect(screen.getByRole('button', { name: 'Go to the dashboard' })).toBeTruthy()
  })
})
