import { describe, expect, it } from 'vitest'
import type { SyncDevice } from './api'
import { describeDevice, deviceFingerprint, devicesNeedingSync, whenText } from './deviceSync'

const device = (over: Partial<SyncDevice>): SyncDevice => ({
  deviceId: 'phone-1', deviceName: 'Android phone (bill series B)', platform: 'android', appVersion: null,
  pendingCount: 0, oldestPendingAt: null, lastSyncAt: null, lastSeenAt: '2026-12-08T04:50:00.000Z', state: 'synced', ...over,
})
const now = new Date('2026-12-08T06:00:00.000Z') // 11:30 am in India

describe('device sync prompt', () => {
  it('only refused changes need attention (phones save to the cloud straight away)', () => {
    const list = [device({}), device({ deviceId: 'b', state: 'waiting', pendingCount: 2 }), device({ deviceId: 'c', state: 'offline' }), device({ deviceId: 'd', state: 'error', failedCount: 1 })]
    expect(devicesNeedingSync(list).map(d => d.deviceId)).toEqual(['d'])
    expect(devicesNeedingSync(undefined)).toEqual([])
  })
  it('describes each device in India time', () => {
    expect(describeDevice(device({ state: 'waiting', pendingCount: 3 }), now)).toBe('Saving 3 changes to the cloud.')
    expect(describeDevice(device({ state: 'offline', lastSeenAt: '2026-12-07T12:35:00.000Z' }), now)).toBe('Last used yesterday 6:05 pm.')
    expect(whenText('2026-12-03T12:35:00.000Z', now)).toBe('3 Dec, 6:05 pm')
  })
  it('explains changes the server refused, and lists them', () => {
    const refused = device({ state: 'error', failedCount: 2, lastError: 'Product not found' })
    expect(devicesNeedingSync([refused])).toHaveLength(1)
    expect(describeDevice(refused, now)).toBe('2 changes were refused by the server: Product not found. Open Billket on that phone to fix them.')
    expect(describeDevice(device({}), now)).toBe('Last used 10:20 am today.')
  })
  it('fingerprint changes when a phone reports again', () => {
    const a = deviceFingerprint([device({ state: 'offline' })])
    expect(deviceFingerprint([device({ state: 'offline', lastSeenAt: '2026-12-08T05:00:00.000Z' })])).not.toBe(a)
    expect(deviceFingerprint([device({ state: 'offline' })])).toBe(a)
  })
})
