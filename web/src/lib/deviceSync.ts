import type { SyncDevice } from './api'

/** Phones that may still hold bills or other changes that have not reached the cloud. */
export function devicesNeedingSync(devices: SyncDevice[] | undefined) {
  // Online-only: phones save to the cloud within a second, so only changes the server refused need attention.
  return (devices ?? []).filter(device => device.state === 'error')
}

/** Changes when any of those phones reports something new, so the prompt can show again. */
export function deviceFingerprint(devices: SyncDevice[]) {
  return devices.map(device => `${device.deviceId}:${device.state}:${device.pendingCount}:${device.lastSeenAt}`).sort().join('|')
}

/** "10:20 am today", "yesterday 6:05 pm" or "3 Dec, 6:05 pm" in India time. */
export function whenText(iso: string | null | undefined, now = new Date()) {
  if (!iso) return ''
  const at = new Date(iso)
  if (Number.isNaN(at.getTime())) return ''
  const zone = 'Asia/Kolkata'
  const day = (d: Date) => d.toLocaleDateString('en-CA', { timeZone: zone })
  const time = at.toLocaleTimeString('en-IN', { timeZone: zone, hour: 'numeric', minute: '2-digit' })
  if (day(at) === day(now)) return `${time} today`
  if (day(at) === day(new Date(now.getTime() - 86_400_000))) return `yesterday ${time}`
  return `${at.toLocaleDateString('en-IN', { timeZone: zone, day: 'numeric', month: 'short' })}, ${time}`
}

export function deviceName(device: SyncDevice) {
  return device.deviceName?.trim() || 'Another phone'
}

/** One sentence on why the phone may hold changes that are not here yet. */
export function describeDevice(device: SyncDevice, now = new Date()) {
  if (device.state === 'error') {
    const count = device.failedCount ?? 0
    return `${count} ${count === 1 ? 'change was' : 'changes were'} refused by the server${device.lastError ? `: ${device.lastError}` : ''}. Open Billket on that phone to fix ${count === 1 ? 'it' : 'them'}.`
  }
  if (device.state === 'waiting') {
    const count = device.pendingCount
    return `Saving ${count} ${count === 1 ? 'change' : 'changes'} to the cloud.`
  }
  return `Last used ${whenText(device.lastSeenAt, now) || 'a while ago'}.`
}
