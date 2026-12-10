// @vitest-environment jsdom
import { cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { Login } from './Login'
import { api } from '../../lib/api'

vi.mock('../../lib/api', () => ({
  api: {
    baseUrl: 'http://api.test',
    checkHealth: vi.fn().mockResolvedValue(true),
    requestPhoneOtp: vi.fn(),
    verifyPhoneOtp: vi.fn(),
    staffLogin: vi.fn(),
    login: vi.fn(),
    register: vi.fn(),
    loginWithGoogle: vi.fn(),
  },
  apiSetupMessage: '',
  apiUsesInsecureTransport: false,
  apiUsesSafeTransport: true,
  GOOGLE_CLIENT_ID: '',
}))

describe('Flutter-matched login flow', () => {
  afterEach(cleanup)
  beforeEach(() => vi.clearAllMocks())

  it('shows owner phone OTP, requests a code, then verifies it before continuing', async () => {
    const session = { token: 'owner-token', user: { phone: '9876543210' } }
    vi.mocked(api.requestPhoneOtp).mockResolvedValue({ success: true, sessionId: 'otp-session', message: 'Code sent' })
    vi.mocked(api.verifyPhoneOtp).mockResolvedValue(session)
    const onLogin = vi.fn()
    render(<Login onLogin={onLogin} />)

    expect(screen.getByRole('tab', { name: 'Login' }).getAttribute('aria-selected')).toBe('true')
    expect(screen.getByText('Business Owner Login')).toBeTruthy()
    fireEvent.change(screen.getByLabelText('Owner mobile number'), { target: { value: '9876543210' } })
    fireEvent.click(screen.getByRole('button', { name: /get otp/i }))
    await screen.findByLabelText('Enter 6-digit OTP')
    fireEvent.change(screen.getByLabelText('Enter 6-digit OTP'), { target: { value: '123456' } })
    fireEvent.click(screen.getByRole('button', { name: /verify & continue/i }))

    await waitFor(() => expect(api.verifyPhoneOtp).toHaveBeenCalledWith({ phone: '9876543210', otp: '123456', sessionId: 'otp-session', name: undefined }))
    await waitFor(() => expect(onLogin).toHaveBeenCalledWith(session))
  })

  it('uses phone OTP for sign-up and omits email and Google options', async () => {
    render(<Login onLogin={vi.fn()} />)
    const signupTab = screen.getByRole('tab', { name: 'Sign up' })
    fireEvent.click(signupTab)
    expect(signupTab.getAttribute('aria-selected')).toBe('true')
    expect(screen.getByLabelText('Owner mobile number')).toBeTruthy()
    expect(screen.getByText(/created after mobile verification/i)).toBeTruthy()
    expect(screen.queryByLabelText('Email address')).toBeNull()
    expect(screen.queryByText(/google/i)).toBeNull()
    vi.mocked(api.requestPhoneOtp).mockResolvedValue({ success: true, sessionId: 'new-user-session' })
    fireEvent.change(screen.getByLabelText('Owner mobile number'), { target: { value: '9876543210' } })
    fireEvent.click(screen.getByRole('button', { name: /get otp/i }))
    await screen.findByLabelText('Enter 6-digit OTP')
    expect(api.requestPhoneOtp).toHaveBeenCalledWith('9876543210')
  })

  it('refuses to continue when the backend returns a demo OTP', async () => {
    vi.mocked(api.requestPhoneOtp).mockResolvedValue({ success: true, sessionId: 'demo-session', isTestMode: true, message: 'test code' })
    render(<Login onLogin={vi.fn()} />)
    fireEvent.change(screen.getByLabelText('Owner mobile number'), { target: { value: '9876543210' } })
    fireEvent.click(screen.getByRole('button', { name: /get otp/i }))
    expect((await screen.findByRole('alert')).textContent).toMatch(/test mode/i)
    expect(screen.queryByLabelText('Enter 6-digit OTP')).toBeNull()
  })

  it('allows the same fixed reviewer phone and OTP as Flutter', async () => {
    const session = { token: 'reviewer-token', user: { phone: '9999999999' }, businessId: 'reviewer-business' }
    vi.mocked(api.requestPhoneOtp).mockResolvedValue({ success: true, sessionId: 'reviewer-session', isTestMode: true, message: 'Google Play Reviewer OTP: 123456 (or 1234)' })
    vi.mocked(api.verifyPhoneOtp).mockResolvedValue(session)
    const onLogin = vi.fn()
    render(<Login onLogin={onLogin} />)

    fireEvent.change(screen.getByLabelText('Owner mobile number'), { target: { value: '9999999999' } })
    fireEvent.click(screen.getByRole('button', { name: /get otp/i }))
    await screen.findByLabelText('Enter 6-digit OTP')
    expect(screen.getByRole('status').textContent).toContain('123456')
    fireEvent.change(screen.getByLabelText('Enter 6-digit OTP'), { target: { value: '123456' } })
    fireEvent.click(screen.getByRole('button', { name: /verify & continue/i }))

    await waitFor(() => expect(api.verifyPhoneOtp).toHaveBeenCalledWith({ phone: '9999999999', otp: '123456', sessionId: 'reviewer-session' }))
    await waitFor(() => expect(onLogin).toHaveBeenCalledWith(session))
  })

  it('shows the Flutter staff phone step followed by the four-digit PIN step', async () => {
    const session = { token: 'staff-token', user: { role: 'staff' } }
    vi.mocked(api.staffLogin).mockImplementation(async () => session)
    const onLogin = vi.fn()
    render(<Login onLogin={onLogin} />)

    fireEvent.click(screen.getByRole('tab', { name: /Staff \/ Employee/ }))
    fireEvent.change(screen.getByLabelText('Staff mobile number'), { target: { value: '9876543210' } })
    fireEvent.click(screen.getByRole('button', { name: 'Continue' }))
    fireEvent.change(screen.getByLabelText('Enter your 4-digit PIN'), { target: { value: '2468' } })
    fireEvent.click(screen.getByRole('button', { name: 'Login as Staff' }))

    await waitFor(() => expect(api.staffLogin).toHaveBeenCalledWith({ phone: '9876543210', pin: '2468' }))
    await waitFor(() => {
      const error = screen.queryByRole('alert')
      if (error) throw new Error(`Staff login UI error: ${error.textContent}`)
      expect(onLogin).toHaveBeenCalledWith(session)
    })
  })
})
