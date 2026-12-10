// @vitest-environment jsdom
import { QueryClient, QueryClientProvider } from '@tanstack/react-query'
import { act, cleanup, render, screen } from '@testing-library/react'
import { afterEach, describe, expect, it } from 'vitest'
import { reportConnection } from '../lib/api'
import { ConnectionGate } from './ConnectionGate'

const show = () => render(<QueryClientProvider client={new QueryClient()}><ConnectionGate /><input aria-label="Customer" defaultValue="Asha" /></QueryClientProvider>)

describe('connection screen', () => {
  afterEach(() => { act(() => reportConnection('ok')); cleanup() })

  it('is hidden while Billket is reachable', () => {
    show()
    expect(screen.queryByRole('alertdialog')).toBeNull()
  })

  it('blames the internet only when the device is offline', () => {
    show()
    act(() => reportConnection('offline'))
    expect(screen.getByRole('alertdialog').textContent).toMatch(/not connected to the internet/)
    expect(screen.getByRole('alertdialog').textContent).toMatch(/has not been saved/)
  })

  it('says Billket is unreachable (not "no internet") when the server does not answer', () => {
    show()
    act(() => reportConnection('unreachable'))
    expect(screen.getByRole('alertdialog').textContent).toMatch(/trouble connecting to Billket/)
    expect(screen.getByRole('alertdialog').textContent).not.toMatch(/not connected to the internet/)
  })

  it('keeps what was typed on the page, and goes away when the connection is back', () => {
    show()
    act(() => reportConnection('offline'))
    expect((screen.getByLabelText('Customer') as HTMLInputElement).value).toBe('Asha')
    act(() => reportConnection('ok'))
    expect(screen.queryByRole('alertdialog')).toBeNull()
    expect((screen.getByLabelText('Customer') as HTMLInputElement).value).toBe('Asha')
  })
})
