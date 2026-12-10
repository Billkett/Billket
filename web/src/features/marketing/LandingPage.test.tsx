// @vitest-environment jsdom
import { afterEach, describe, expect, it } from 'vitest'
import { cleanup, fireEvent, render, screen, within } from '@testing-library/react'
import { MemoryRouter } from 'react-router-dom'
import { LandingPage } from './LandingPage'
import { PLANS, PLAY_STORE_URL } from './marketingData'

const renderLanding = (signedIn = false) => render(<MemoryRouter><LandingPage signedIn={signedIn} /></MemoryRouter>)

describe('marketing landing page', () => {
  afterEach(cleanup)

  it('links to the real Play Store listing and marks the App Store as coming soon', () => {
    renderLanding()
    const play = screen.getAllByRole('link', { name: 'Get Billket on Google Play' })
    expect(play.length).toBeGreaterThan(0)
    play.forEach(link => expect(link.getAttribute('href')).toBe(PLAY_STORE_URL))
    expect(screen.getAllByRole('img', { name: /App Store version coming soon/i }).length).toBeGreaterThan(0)
    expect(screen.getAllByRole('link', { name: 'Sign in' })[0].getAttribute('href')).toBe('/login')
  })

  it('makes no claims about features Billket does not have', () => {
    const { container } = renderLanding()
    const faqs = screen.getAllByRole('button', { name: /\?$/ })
    faqs.forEach(button => fireEvent.click(button))
    const text = container.textContent ?? ''
    // Billket is online-only; no loyalty programme or Windows app exists.
    expect(text).not.toMatch(/offline-first|works offline|fully offline|without a connection/i)
    expect(text).not.toMatch(/loyalty|rewards/i)
    expect(text).not.toMatch(/windows (desktop|app) (support|included)|windows & desktop/i)
    expect(text).not.toMatch(/daily backup|automatic backup/i)
    expect(text).toMatch(/needs an internet connection/i)
  })

  it('keeps the plan prices unchanged', () => {
    expect(PLANS.map(plan => [plan.tier, plan.price])).toEqual([['free', 0], ['starter', 799], ['silver', 1699], ['gold', 2999], ['business_pro', 4999]])
    const features = PLANS.flatMap(plan => plan.features).join(' | ')
    expect(features).not.toMatch(/loyalty|reward|windows|desktop|offline|daily backup/i)
  })

  it('offers the dashboard instead of sign in when a session exists', () => {
    renderLanding(true)
    expect(screen.getAllByRole('link', { name: 'Open dashboard' })[0].getAttribute('href')).toBe('/')
  })

  it('recalculates the GST demo when switching to inter-state supply', () => {
    renderLanding()
    const invoice = screen.getByText('Tax invoice · INV-0001').closest('.lp-demo-invoice') as HTMLElement
    expect(within(invoice).getByText('CGST')).toBeTruthy()
    fireEvent.click(screen.getByRole('radio', { name: 'Other state' }))
    expect(within(invoice).getByText('IGST')).toBeTruthy()
    expect(within(invoice).queryByText('CGST')).toBeNull()
  })

  it('opens one FAQ answer at a time', () => {
    renderLanding()
    const offline = screen.getByRole('button', { name: /work without the internet/i })
    fireEvent.click(offline)
    expect(offline.getAttribute('aria-expanded')).toBe('true')
    expect(screen.getByRole('button', { name: /really a free plan/i }).getAttribute('aria-expanded')).toBe('false')
  })
})
