// @vitest-environment jsdom
import { cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { BusinessSetup } from './BusinessSetup'
import { api } from '../../lib/api'

vi.mock('../../lib/api', () => ({ api: { createBusiness: vi.fn(), lookupGstin: vi.fn() } }))

describe('Flutter-matched business onboarding', () => {
  afterEach(cleanup)
  beforeEach(() => vi.clearAllMocks())

  it('creates the shared business with Flutter onboarding fields', async () => {
    const business = { id: 'business-1', name: 'Northstar Supplies' }
    vi.mocked(api.createBusiness).mockResolvedValue(business)
    const onCreated = vi.fn()
    render(<BusinessSetup session={{ token: 'session', user: { name: 'Asha', phone: '9876543210', role: 'owner' } }} onCreated={onCreated} />)

    fireEvent.change(screen.getByLabelText(/Business name/), { target: { value: 'Northstar Supplies' } })
    fireEvent.change(screen.getByLabelText('Business address'), { target: { value: '12 Market Road' } })
    fireEvent.change(screen.getByLabelText('City'), { target: { value: 'Pune' } })
    fireEvent.change(screen.getByLabelText('State'), { target: { value: 'Maharashtra' } })
    fireEvent.change(screen.getByLabelText('Industry / Constitution'), { target: { value: 'Retail' } })
    fireEvent.click(screen.getByRole('button', { name: /Create business/ }))

    await waitFor(() => expect(api.createBusiness).toHaveBeenCalledWith(expect.objectContaining({
      name: 'Northstar Supplies', ownerName: 'Asha', phone: '9876543210', address: '12 Market Road',
      city: 'Pune', state: 'Maharashtra', industry: 'Retail', taxRegistered: true, invoicePrefix: 'INV',
    })))
    expect(onCreated).toHaveBeenCalledWith(business)
  })
})
