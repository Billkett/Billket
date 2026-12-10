// @vitest-environment jsdom
import { cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react'
import type { ReactElement } from 'react'
import { MemoryRouter } from 'react-router-dom'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { api, type Session } from '../../lib/api'
import { PrivacyPage } from './PrivacyPage'
import { TermsPage } from './TermsPage'
import { AccountDeletionPage } from './AccountDeletionPage'
import { canonicalUrl, isLegalPublished, LEGAL_PATHS, missingOwnerFacts } from './legalConfig'

vi.mock('../../lib/api', () => {
  class ApiError extends Error {
    status: number; code?: string
    constructor(message: string, status: number, code?: string) { super(message); this.status = status; this.code = code }
  }
  return {
    ApiError,
    api: {
      checkHealth: vi.fn().mockResolvedValue(true),
      requestPhoneOtp: vi.fn(),
      verifyPhoneOtp: vi.fn(),
      staffLogin: vi.fn(),
      saveSession: vi.fn(),
      logout: vi.fn().mockResolvedValue(undefined),
      deletionPreview: vi.fn(),
      deleteAccount: vi.fn(),
    },
    apiSetupMessage: '',
    apiUsesInsecureTransport: false,
    apiUsesSafeTransport: true,
    GOOGLE_CLIENT_ID: '',
  }
})

const owner: Session = { token: 't', user: { id: 'u1', name: 'Asha', phone: '9876543210' } } as Session
const preview = {
  signInMethod: 'phone' as const, maskedPhone: '******3210', email: null, recentSignIn: true, hasActivePaidPlan: true,
  businesses: [{ id: 'b1', name: 'Asha Stores', plan: 'silver', paidUntil: '2027-06-01T00:00:00.000Z', counts: { invoices: 12, customers: 4, suppliers: 2, products: 9, staff: 1 } }],
}
const page = (el: ReactElement) => render(<MemoryRouter>{el}</MemoryRouter>)

describe('legal configuration', () => {
  it('serves the three public routes at their permanent addresses', () => {
    expect([...LEGAL_PATHS].sort()).toEqual(['/account-deletion', '/privacy', '/terms'])
    expect(canonicalUrl('privacy')).toBe('https://billket.com/privacy')
  })
  it('stays a draft until the owner supplies every missing fact', () => {
    expect(missingOwnerFacts()).toContain('Operator legal name')
    expect(missingOwnerFacts()).toContain('Refund policy')
    expect(isLegalPublished()).toBe(false)
  })
})

describe('legal pages', () => {
  afterEach(cleanup)

  it('privacy policy: heading, contents, draft notice, unfilled facts marked, not indexed while a draft', () => {
    page(<PrivacyPage />)
    expect(screen.getByRole('heading', { level: 1, name: 'Privacy Policy' })).toBeTruthy()
    expect(screen.getByText(/Draft — not yet in force/)).toBeTruthy()
    expect(screen.getAllByRole('link', { name: /Who we share it with/ }).length).toBeGreaterThan(0)
    expect(screen.getAllByText(/Privacy contact email — to be confirmed/).length).toBeGreaterThan(0)
    expect(screen.getAllByText(/Mumbai, India/).length).toBeGreaterThan(0)
    expect(document.title).toBe('Privacy Policy — Billket')
    expect(document.head.querySelector('link[rel="canonical"]')?.getAttribute('href')).toBe('https://billket.com/privacy')
    expect(document.head.querySelector('meta[name="robots"]')?.getAttribute('content')).toBe('noindex, follow')
  })

  it('terms: states paid plans do not renew automatically and leaves refunds to the owner', () => {
    page(<TermsPage />)
    expect(screen.getByRole('heading', { level: 1, name: 'Terms of Service' })).toBeTruthy()
    expect(screen.getByText(/Plans do not renew automatically/)).toBeTruthy()
    expect(screen.getByText(/Refund policy — to be confirmed/)).toBeTruthy()
  })
})

describe('account deletion page', () => {
  afterEach(cleanup)
  beforeEach(() => vi.clearAllMocks())

  it('works without signing in first: explains deletion and offers sign-in', () => {
    page(<AccountDeletionPage session={null} onSession={vi.fn()} />)
    expect(screen.getByRole('heading', { level: 1, name: 'Delete your Billket account' })).toBeTruthy()
    expect(screen.getByRole('heading', { name: 'What Billket keeps, and why' })).toBeTruthy()
    expect(screen.getByLabelText('Mobile number')).toBeTruthy()
    expect(screen.getByRole('button', { name: 'Get code' })).toBeTruthy()
    // Just the sign-in, not the full app login screen
    expect(screen.queryByText('Business Owner Login')).toBeNull()
  })

  it('signing in here never creates an account, and says so for an unknown number', async () => {
    vi.mocked(api.requestPhoneOtp).mockResolvedValue({ success: true, sessionId: 'otp-1' })
    vi.mocked(api.verifyPhoneOtp).mockRejectedValue(new Error('There is no Billket account for this mobile number, so there is nothing to delete.'))
    page(<AccountDeletionPage session={null} onSession={vi.fn()} />)
    fireEvent.change(screen.getByLabelText('Mobile number'), { target: { value: '9876543210' } })
    fireEvent.click(screen.getByRole('button', { name: 'Get code' }))
    fireEvent.change(await screen.findByLabelText(/Code sent to/), { target: { value: '123456' } })
    fireEvent.click(screen.getByRole('button', { name: 'Sign in' }))
    expect(await screen.findByText(/no Billket account for this mobile number/)).toBeTruthy()
    expect(api.verifyPhoneOtp).toHaveBeenCalledWith({ phone: '9876543210', otp: '123456', sessionId: 'otp-1', existingOnly: true })
  })

  it('staff are told the business controls their sign-in, and cannot delete the owner account', () => {
    page(<AccountDeletionPage session={{ ...owner, staff: { id: 's1', name: 'Ravi' } } as Session} onSession={vi.fn()} />)
    expect(screen.getByText(/signed in as a/)).toBeTruthy()
    expect(screen.queryByRole('button', { name: /Delete my account permanently/ })).toBeNull()
    expect(api.deletionPreview).not.toHaveBeenCalled()
  })

  it('owner: shows what will be deleted, needs the box ticked and DELETE typed, then deletes', async () => {
    vi.mocked(api.deletionPreview).mockResolvedValue(preview)
    vi.mocked(api.deleteAccount).mockResolvedValue({ success: true, businessesDeleted: 1 })
    const onSession = vi.fn()
    page(<AccountDeletionPage session={owner} onSession={onSession} />)
    expect(await screen.findByText('Asha Stores')).toBeTruthy()
    expect(screen.getByText(/the remaining time ends/)).toBeTruthy()
    const button = screen.getByRole('button', { name: 'Delete my account permanently' }) as HTMLButtonElement
    expect(button.disabled).toBe(true)
    fireEvent.click(screen.getByRole('checkbox'))
    fireEvent.change(screen.getByLabelText('Type DELETE to confirm'), { target: { value: 'delete' } })
    expect(button.disabled).toBe(true)
    fireEvent.change(screen.getByLabelText('Type DELETE to confirm'), { target: { value: 'DELETE' } })
    expect(button.disabled).toBe(false)
    fireEvent.click(button)
    await waitFor(() => expect(api.deleteAccount).toHaveBeenCalledWith({}))
    expect(await screen.findByText(/Your account has been deleted/)).toBeTruthy()
    expect(onSession).toHaveBeenCalledWith(null)
  })

  it('an older session must confirm with a code sent to the phone', async () => {
    vi.mocked(api.deletionPreview).mockResolvedValue({ ...preview, recentSignIn: false })
    vi.mocked(api.requestPhoneOtp).mockResolvedValue({ success: true, sessionId: 'otp-1' } as never)
    vi.mocked(api.deleteAccount).mockResolvedValue({ success: true, businessesDeleted: 1 })
    page(<AccountDeletionPage session={owner} onSession={vi.fn()} />)
    fireEvent.click(await screen.findByRole('button', { name: 'Send code' }))
    await waitFor(() => expect(api.requestPhoneOtp).toHaveBeenCalledWith('9876543210'))
    fireEvent.change(await screen.findByLabelText('Code sent to your phone'), { target: { value: '482913' } })
    fireEvent.click(screen.getByRole('checkbox'))
    fireEvent.change(screen.getByLabelText('Type DELETE to confirm'), { target: { value: 'DELETE' } })
    fireEvent.click(screen.getByRole('button', { name: 'Delete my account permanently' }))
    await waitFor(() => expect(api.deleteAccount).toHaveBeenCalledWith({ otp: '482913', sessionId: 'otp-1' }))
  })

  it('a server failure says nothing was deleted and keeps the person signed in', async () => {
    vi.mocked(api.deletionPreview).mockResolvedValue(preview)
    vi.mocked(api.deleteAccount).mockRejectedValue(new Error('Nothing was deleted because of a server problem. Please try again.'))
    const onSession = vi.fn()
    page(<AccountDeletionPage session={owner} onSession={onSession} />)
    await screen.findByText('Asha Stores')
    fireEvent.click(screen.getByRole('checkbox'))
    fireEvent.change(screen.getByLabelText('Type DELETE to confirm'), { target: { value: 'DELETE' } })
    fireEvent.click(screen.getByRole('button', { name: 'Delete my account permanently' }))
    expect((await screen.findByRole('alert')).textContent).toMatch(/Nothing was deleted/)
    expect(onSession).not.toHaveBeenCalled()
  })
})
