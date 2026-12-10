import { afterEach, describe, expect, it, vi } from 'vitest'
import { ApiError, api, type SyncChange } from './api'
import { contentKey, NOT_SAVED_MESSAGE, pushBusinessChanges, reconcileChange, UNCONFIRMED_MESSAGE } from './sync'

const change: SyncChange = { businessId: 'b1', entity: 'invoice', entityId: 'u1', op: 'create', payload: { uid: 'u1', number: 'INV-0007' }, idempotencyKey: 'web#invoice#u1#create' }
const lost = () => new ApiError('We’re having trouble connecting to Billket. Please try again.', 0, 'UNREACHABLE')

describe('saving online-only, without duplicates', () => {
  afterEach(() => vi.restoreAllMocks())

  it('a save whose answer was lost is confirmed with the server, not sent again', async () => {
    const push = vi.spyOn(api, 'pushSyncChange').mockRejectedValue(lost())
    const status = vi.spyOn(api, 'syncOperation').mockResolvedValue({ status: 'saved', number: 'INV-0007-2' })
    const result = await pushBusinessChanges([change])
    expect(result.numbers).toEqual(['INV-0007-2'])
    expect(push).toHaveBeenCalledTimes(1)
    expect(status).toHaveBeenCalledWith('b1', 'web#invoice#u1#create')
  }, 10_000)

  it('says "not saved" only when the server confirms it never got it', async () => {
    vi.spyOn(api, 'syncOperation').mockResolvedValue({ status: 'not_found' })
    await expect(reconcileChange(change, [0])).rejects.toMatchObject({ code: 'NOT_SAVED', message: NOT_SAVED_MESSAGE })
  })

  it('stays "unconfirmed" (never a false failure) while the server cannot be asked', async () => {
    vi.spyOn(api, 'syncOperation').mockRejectedValue(lost())
    await expect(reconcileChange(change, [0, 0, 0])).rejects.toMatchObject({ code: 'UNCONFIRMED', message: UNCONFIRMED_MESSAGE })
  })

  it('keeps checking while the server is still saving it', async () => {
    vi.spyOn(api, 'syncOperation').mockResolvedValueOnce({ status: 'in_progress' }).mockResolvedValueOnce({ status: 'saved', number: 'INV-0007' })
    await expect(reconcileChange(change, [0, 0])).resolves.toEqual({ number: 'INV-0007' })
  })

  it('with no internet nothing is sent, checked or kept for later', async () => {
    vi.spyOn(api, 'pushSyncChange').mockRejectedValue(new ApiError('You’re not connected to the internet. Please reconnect to continue.', 0, 'OFFLINE'))
    const status = vi.spyOn(api, 'syncOperation')
    await expect(pushBusinessChanges([change])).rejects.toMatchObject({ code: 'OFFLINE' })
    expect(status).not.toHaveBeenCalled()
  })

  it('a refusal from the server is shown as is', async () => {
    vi.spyOn(api, 'pushSyncChange').mockRejectedValue(new ApiError('This change was already saved with different details.', 409, 'IDEMPOTENCY_KEY_REUSED'))
    await expect(pushBusinessChanges([change])).rejects.toMatchObject({ code: 'IDEMPOTENCY_KEY_REUSED' })
  })
})

describe('contentKey', () => {
  it('is the same for the same details, whatever the send time, and new when details change', () => {
    const a = contentKey('web#party#p1', { uid: 'p1', name: 'Asha', items: [{ q: 1 }], updatedAt: '1' })
    expect(contentKey('web#party#p1', { uid: 'p1', name: 'Asha', items: [{ q: 1 }], updatedAt: '2' })).toBe(a)
    expect(contentKey('web#party#p1', { uid: 'p1', name: 'Asha', items: [{ q: 2 }] })).not.toBe(a)
  })
})
