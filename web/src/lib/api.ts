import type { DueAlert } from '../../../backend/src/reportlib/dueAlerts.js'
import type { InvoiceItem, Invoice, Party, Product, Payment, Expense } from '../../../backend/src/reportlib/model.js'
export type { InvoiceItem, Invoice, Party, Product, Payment, Expense }
export type Session = { token: string; user: { name?: string; email?: string; id?: string; phone?: string; role?: string; provider?: string }; businessId?: string; business?: Business; staff?: { id: string; name?: string; phone?: string; role?: string; roleTitle?: string; permissions?: string[] } }
export type Business = { id: string; name: string; gstin?: string | null; address?: string | null; city?: string | null; state?: string | null; pinCode?: string | null; phone?: string | null; email?: string | null; taxRegistered?: boolean; invoicePrefix?: string | null; invoiceSequence?: number | null; ownerName?: string | null; pan?: string | null; country?: string | null; website?: string | null; industry?: string | null; compositionScheme?: boolean; allowNegativeStock?: boolean; fyStart?: string | null; subscriptionTier?: string | null; subscriptionStatus?: string | null; subscriptionExpiresAt?: string | null; [key: string]: unknown }
export type CloudBackup = { id: string; filename: string; sizeBytes?: number; sizeFormatted?: string; deviceName?: string | null; notes?: string | null; createdAt: string }
export type SubscriptionStatus = { tier: string; status?: string; isExpired?: boolean; expiresAt?: string | null }
export type BankAccount = { id: string; syncUid?: string | null; ifsc?: string | null; accountType?: string | null; bankName: string; accountName?: string | null; accountNumber?: string | null; openingBalance: number; inactive?: boolean; createdAt?: string }
export type Cheque = { id: string; syncUid?: string | null; chequeNumber: string; bankName?: string | null; bankAccountId?: string | null; partyType?: string | null; partyId?: string | null; partyName?: string | null; amount: number; date: string; clearingDate?: string | null; type: string; status: string; bounceReason?: string | null; notes?: string | null }
export type ServerPlan = { id: string; name: string; tier: string; priceInInr: number; amountInPaise: number; currency: string; billingCycle: string; limits: Record<string, number>; highlights?: string[] }
export type UpgradeQuote = { currentTier: string; targetTier: string; targetPriceInPaise: number; creditInPaise: number; netPayableInPaise: number; validityDays: number; isUpgrade: boolean }
export type SubscriptionOrder = { orderId: string; amount: number; originalAmount: number; creditApplied: number; currency: string; keyId: string; businessName: string; businessEmail: string; businessPhone: string; plan: { id: string; name: string; priceInInr: number } }
export type DashboardSnapshot = { sales: number; salesCount: number; moneyIn: number; moneyInCount: number; expenses: number; expenseCount: number }
export type HomeTrend = { percent: number; formatted: string; negative: boolean; flat: boolean }
export type HomeSnapshot = { sales: number; purchases: number; expenses: number; revenue: number; profit: number; trends: Record<'sales' | 'purchases' | 'expenses' | 'revenue' | 'profit', HomeTrend>; comparisonLabel: string; salesHistory: number[]; profitHistory: number[] }
export type DashboardSummary = { home?: Record<'today' | 'week' | 'month' | 'year', HomeSnapshot>; toCollect?: { total: number; partyCount: number; overdueCount: number; overdueAmount: number }; toPay?: { total: number; partyCount: number }; snapshots: Record<'today' | 'week' | 'month' | 'year', DashboardSnapshot>; months: { key: string; label: string; total: number; count: number }[]; monthInvoices: number; monthTotal: number; activeProducts: number; lowStock: number; latestInvoices: Omit<Invoice, 'items'>[]; latestStock: Product[]; customers: number; suppliers: number; at: string }
export type InvoicePage = { items: Invoice[]; saved: Record<string, { amountPaid: number; status: string }>; total: number; nextOffset: number | null; summary: { count: number; totalValue: number; outstanding: number } }
export type ReminderItem = DueAlert & { invoice?: { number: string; dueDate: string | null; customerName: string }; customer?: { name: string; whatsapp: string | null; phone: string | null } | null }
export type SyncChange = { businessId: string; entity: string; entityId: string; op: 'upsert' | 'delete' | 'create' | 'update'; payload: Record<string, unknown>; idempotencyKey: string }
export type SyncPushRecord = { status?: string; lastError?: string; payload?: string | null }
export type PulledSyncChange = { entity: string; entityId: string; op: string; payload: string; timestamp: string }
export type SyncPullPage = { changes: PulledSyncChange[]; serverTime?: string; hasMore: boolean }

const SESSION_KEY = 'billket.web.session.v1'
const CURSOR_PREFIX = 'billket.web.sync.cursor.v1'
export const API_BASE_URL = (import.meta.env.VITE_API_BASE_URL as string | undefined)?.replace(/\/$/, '') ?? ''
export const ALLOW_INSECURE_HTTP = import.meta.env.VITE_ALLOW_INSECURE_HTTP === 'true'
export const GOOGLE_CLIENT_ID = (import.meta.env.VITE_GOOGLE_CLIENT_ID as string | undefined)?.trim() ?? ''
export function isSafeApiUrl(value: string, allowInsecureHttp = false) {
  if (!value) return false
  try { const url = new URL(value); return url.protocol === 'https:' || (url.protocol === 'http:' && (['localhost','127.0.0.1','::1'].includes(url.hostname) || allowInsecureHttp)) } catch { return false }
}
export const apiUsesSafeTransport = isSafeApiUrl(API_BASE_URL, ALLOW_INSECURE_HTTP)
export const apiUsesInsecureTransport = API_BASE_URL.startsWith('http://') && apiUsesSafeTransport
export const apiSetupMessage = !API_BASE_URL
  ? 'API URL is not configured. Copy web/.env.example to web/.env.local, then restart the dev server.'
  : !apiUsesSafeTransport
    ? 'This API URL is invalid or uses unencrypted remote HTTP. Login is blocked unless temporary HTTP is explicitly enabled for development.'
    : ''
function newLiveClientId() {
  const bytes = new Uint8Array(12)
  globalThis.crypto?.getRandomValues?.(bytes)
  return `web-${Array.from(bytes, b => b.toString(16).padStart(2, '0')).join('')}-${Date.now().toString(36)}`
}

/** This tab's id, sent with every request, so its own saves don't come back to it as live signals. */
export const LIVE_CLIENT_ID = newLiveClientId()

export const PLAN_REQUIRED_CODE = 'DESKTOP_PLAN_REQUIRED'
export const PLAN_REQUIRED_EVENT = 'billket:plan-required'

export class ApiError extends Error {
  readonly status: number
  readonly code?: string
  constructor(message: string, status: number, code?: string) { super(message); this.status = status; this.code = code; this.name = 'ApiError' }
}

function readSession(): Session | null { try { const raw = sessionStorage.getItem(SESSION_KEY); return raw ? JSON.parse(raw) as Session : null } catch { return null } }
function persistSession(session: Session | null) { if (session) sessionStorage.setItem(SESSION_KEY, JSON.stringify(session)); else sessionStorage.removeItem(SESSION_KEY) }

type AuthResponse = { token: string; user?: Session['user']; business?: Business; business_id?: string; business_name?: string }
function saveAuthResponse(data: AuthResponse, fallbackUser: Session['user'], staff?: Session['staff']): Session {
  if (!data.token) throw new ApiError('The login response did not include a session token.', 502)
  const user = data.user ?? fallbackUser
  const session: Session = {
    token: data.token,
    user: { ...fallbackUser, ...user, name: user.name ?? (user as { displayName?: string }).displayName ?? fallbackUser.name },
    businessId: data.business?.id ?? data.business_id,
    business: data.business,
    staff,
  }
  persistSession(session)
  return session
}

/** Auth routes that act on the signed-in account, so they need its token. */
const SIGNED_IN_AUTH_ROUTES = new Set(['/api/v1/auth/logout', '/api/v1/auth/refresh', '/api/v1/auth/account', '/api/v1/auth/account/deletion-preview', '/api/v1/auth/legal', '/api/v1/auth/legal/accept'])

/**
 * Connection state as seen by real requests (Billket is online-only):
 * ok · offline (the browser has no network) · unreachable (network, but Billket does not answer).
 * Components listen for CONNECTION_EVENT; nothing polls while requests succeed.
 */
export type ConnectionState = 'ok' | 'offline' | 'unreachable'
export const CONNECTION_EVENT = 'billket:connection'
let connectionState: ConnectionState = 'ok'
export function currentConnection(): ConnectionState { return connectionState }
export function reportConnection(next: ConnectionState) {
  if (next === connectionState) return
  connectionState = next
  if (typeof window !== 'undefined') window.dispatchEvent(new CustomEvent<ConnectionState>(CONNECTION_EVENT, { detail: next }))
}
const browserOffline = () => typeof navigator !== 'undefined' && navigator.onLine === false
export const OFFLINE_MESSAGE = 'You’re not connected to the internet. Please reconnect to continue.'
export const UNREACHABLE_MESSAGE = 'We’re having trouble connecting to Billket. Please try again.'
const READ_TIMEOUT_MS = 45_000
const WRITE_TIMEOUT_MS = 30_000
const sleep = (ms: number) => new Promise(resolve => setTimeout(resolve, ms))

/** One HTTP attempt, with a time limit and plain-language connection errors. */
async function send(url: string, init: RequestInit, timeoutMs: number): Promise<Response> {
  const controller = new AbortController()
  const timer = setTimeout(() => controller.abort(), timeoutMs)
  try {
    return await fetch(url, { ...init, signal: controller.signal })
  } catch (error) {
    if (browserOffline()) { reportConnection('offline'); throw new ApiError(OFFLINE_MESSAGE, 0, 'OFFLINE') }
    reportConnection('unreachable')
    if ((error as Error)?.name === 'AbortError') throw new ApiError('Billket took too long to answer. Please try again.', 0, 'TIMEOUT')
    throw new ApiError(UNREACHABLE_MESSAGE, 0, 'UNREACHABLE')
  } finally {
    clearTimeout(timer)
  }
}

async function request<T>(path: string, init: RequestInit = {}, retried = false): Promise<T> {
  if (!API_BASE_URL) throw new ApiError('API is not configured. Set VITE_API_BASE_URL in web/.env.local.', 0)
  if (!apiUsesSafeTransport) throw new ApiError('Refusing to send account credentials or business data to an unencrypted remote HTTP API.', 0)
  const session = readSession()
  const headers = new Headers(init.headers)
  headers.set('Accept', 'application/json'); headers.set('Content-Type', 'application/json'); headers.set('X-Client-Platform', 'web'); headers.set('X-Live-Client', LIVE_CLIENT_ID)
  const publicAuthRoute = path.startsWith('/api/v1/auth/') && !SIGNED_IN_AUTH_ROUTES.has(path.split('?')[0])
  if (session?.token && !publicAuthRoute) headers.set('Authorization', `Bearer ${session.token}`)
  if (session?.businessId) headers.set('X-Business-Id', session.businessId)
  const method = (init.method ?? 'GET').toUpperCase()
  const isRead = method === 'GET'
  // Online-only: a change is never sent (or kept for later) without a connection.
  if (!isRead && browserOffline()) { reportConnection('offline'); throw new ApiError(OFFLINE_MESSAGE, 0, 'OFFLINE') }
  let response: Response | null = null
  // Reads are safe to repeat: up to 3 tries with growing, jittered pauses. Writes are sent once;
  // an uncertain write is checked with the server instead (see pushBusinessChanges).
  for (let attempt = 0; ; attempt++) {
    try {
      response = await send(`${API_BASE_URL}${path}`, { ...init, headers, credentials: 'omit' }, isRead ? READ_TIMEOUT_MS : WRITE_TIMEOUT_MS)
      if (!(isRead && [502, 503, 504].includes(response.status) && attempt < 2)) break
    } catch (error) {
      if (!(isRead && attempt < 2 && error instanceof ApiError && error.code !== 'OFFLINE')) throw error
    }
    await sleep(500 * 2 ** attempt + Math.random() * 300)
  }
  if ([502, 503, 504].includes(response.status)) {
    reportConnection('unreachable')
    throw new ApiError('Billket is not available right now. Please try again in a moment.', response.status, 'SERVER_UNAVAILABLE')
  }
  reportConnection('ok')
  if (response.status === 401 && session?.token && !retried && !path.startsWith('/api/v1/auth/')) {
    await api.refresh()
    return request<T>(path, init, true)
  }
  const body = await response.json().catch(() => ({})) as Record<string, unknown>
  if (!response.ok) {
    const code = typeof body.code === 'string' ? body.code : undefined
    // The plan no longer includes the web (ended or downgraded while open): the app shows the upgrade screen.
    if (response.status === 403 && code === PLAN_REQUIRED_CODE) window.dispatchEvent(new Event(PLAN_REQUIRED_EVENT))
    throw new ApiError(typeof body.error === 'string' ? body.error : `Request failed (${response.status})`, response.status, code)
  }
  return body as T
}

export type DeletionProof = { otp?: string; sessionId?: string; googleIdToken?: string; password?: string }
export type DeletionPreview = {
  signInMethod: 'phone' | 'google' | 'password'
  maskedPhone: string | null
  email: string | null
  recentSignIn: boolean
  hasActivePaidPlan: boolean
  businesses: { id: string; name: string; plan: string; paidUntil: string | null; counts: { invoices: number; customers: number; suppliers: number; products: number; staff: number } }[]
}
export type LegalStatus = { termsVersion: string | null; privacyVersion: string | null; published: boolean; acceptedTermsVersion: string | null; acceptedAt: string | null; needsAcceptance: boolean }

/** A phone's last sync report (backend/src/services/deviceStatus.ts). */
export interface SyncDevice {
  deviceId: string
  deviceName: string | null
  platform: string | null
  appVersion: string | null
  pendingCount: number
  failedCount?: number
  lastError?: string | null
  oldestPendingAt: string | null
  lastSyncAt: string | null
  lastSeenAt: string
  /** error: server refused some changes · waiting: has changes to upload · offline: went quiet while open · synced: up to date */
  state: 'error' | 'waiting' | 'offline' | 'synced'
}

export const api = {
  baseUrl: API_BASE_URL,
  session: readSession,
  saveSession: persistSession,
  async checkHealth() {
    if (!API_BASE_URL || !apiUsesSafeTransport) return false
    try { const response = await fetch(`${API_BASE_URL}/health`, { method: 'GET', credentials: 'omit' }); return response.ok } catch { return false }
  },
  async login(email: string, password: string): Promise<Session> {
    const data = await request<AuthResponse>('/api/v1/auth/login', { method: 'POST', body: JSON.stringify({ email, password }) })
    return saveAuthResponse(data, { email })
  },
  async register(input: { name: string; email: string; password: string; businessName?: string }): Promise<Session> {
    const data = await request<AuthResponse>('/api/v1/auth/register', { method: 'POST', body: JSON.stringify(input) })
    return saveAuthResponse(data, { name: input.name, email: input.email, provider: 'emailPassword' })
  },
  async loginWithGoogle(input: { email: string; name: string; avatarUrl?: string; idToken: string }): Promise<Session> {
    const data = await request<AuthResponse>('/api/v1/auth/google', { method: 'POST', body: JSON.stringify(input) })
    return saveAuthResponse(data, { email: input.email, name: input.name, provider: 'google' })
  },
  async requestPhoneOtp(phone: string) {
    return request<{ success: boolean; message?: string; sessionId?: string; isTestMode?: boolean }>('/api/v1/auth/phone/otp', { method: 'POST', body: JSON.stringify({ phone }) })
  },
  async verifyPhoneOtp(input: { phone: string; otp: string; sessionId?: string; name?: string; existingOnly?: boolean }): Promise<Session> {
    const data = await request<AuthResponse>('/api/v1/auth/phone/verify', { method: 'POST', body: JSON.stringify(input) })
    return saveAuthResponse(data, { phone: input.phone, provider: 'phone' })
  },
  async staffLogin(input: { phone: string; pin: string }): Promise<Session> {
    const data = await request<AuthResponse & { staff?: NonNullable<Session['staff']> }>('/api/v1/auth/staff/login', { method: 'POST', body: JSON.stringify(input) })
    if (!data.staff || !data.business) throw new ApiError('The staff login response was incomplete.', 502)
    return saveAuthResponse(data, { name: data.staff.name, phone: data.staff.phone, role: data.staff.role, provider: 'staff' }, data.staff)
  },
  async refresh(): Promise<Session | null> {
    const current = readSession()
    if (!current?.token) return null
    const headers = new Headers({ Accept: 'application/json', 'Content-Type': 'application/json', Authorization: `Bearer ${current.token}`, 'X-Client-Platform': 'web' })
    const response = await fetch(`${API_BASE_URL}/api/v1/auth/refresh`, { method: 'POST', headers, body: JSON.stringify({ token: current.token }), credentials: 'omit' })
    const data = await response.json().catch(() => ({})) as AuthResponse
    if (!response.ok || !data.token) { persistSession(null); window.dispatchEvent(new Event('billket:session-expired')); throw new ApiError('Your session expired. Please sign in again.', response.status) }
    return saveAuthResponse(data, current.user, current.staff)
  },
  async businesses(): Promise<Business[]> { const data = await request<Business[] | { businesses?: Business[] }>('/api/v1/businesses'); return Array.isArray(data) ? data : data.businesses ?? [] },
  async createBusiness(input: { name: string; ownerName?: string; phone?: string; gstin?: string; address?: string; city?: string; state?: string; pinCode?: string; industry?: string; taxRegistered: boolean; invoicePrefix: string }): Promise<Business> {
    return request<Business>('/api/v1/businesses', { method: 'POST', body: JSON.stringify({ ...input, country: 'India', currency: 'INR' }) })
  },
  lookupGstin(gstin: string) { return request<{ gstin: string; valid: boolean; businessName: string; tradeName: string; legalName: string; ownerName: string; state: string; city: string; address: string; pinCode: string; industry: string; isOnlineFetched: boolean }>(`/api/v1/gst/lookup/${encodeURIComponent(gstin)}`) },
  invoices() { return request<Invoice[]>('/api/v1/invoices') },
  complianceCredentials() { return request<{ configured: boolean; username?: string; gstin?: string; hasSession: boolean }>('/api/v1/compliance/credentials') },
  saveComplianceCredentials(input: { username: string; password: string; gstin?: string }) { return request<{ success: boolean; message?: string }>('/api/v1/compliance/credentials', { method: 'POST', body: JSON.stringify(input) }) },
  generateEInvoice(input: Record<string, unknown>) { return request<{ irn: string; ackNo: string; ackDate: string; signedQrCode: string; status: string }>('/api/v1/einvoice/generate', { method: 'POST', body: JSON.stringify(input) }) },
  generateEWayBill(input: Record<string, unknown>) { return request<{ ewbNo: string; ewbDate: string; validUntil: string; status: string; vehicleNo: string; distanceKm: number }>('/api/v1/ewaybill/generate', { method: 'POST', body: JSON.stringify(input) }) },
  cancelEInvoice(input: { irn: string; reason: string; remarks?: string }) { return request<{ success?: boolean }>('/api/v1/einvoice/cancel', { method: 'POST', body: JSON.stringify(input) }) },
  cancelEWayBill(input: { ewbNo: string; reason: string; remarks?: string }) { return request<{ success?: boolean }>('/api/v1/ewaybill/cancel', { method: 'POST', body: JSON.stringify(input) }) },
  verifyEWayBill(ewbNo: string) { return request<{ valid: boolean; isGenuine: boolean; status: string; ewbNo: string; ewbDate?: string; validUntil?: string; vehicleNo?: string; fromGstin?: string; toGstin?: string; fromTrdName?: string; toTrdName?: string; docNo?: string; docDate?: string; distanceKm?: number; verifiedVia?: string; error?: string }>(`/api/v1/ewaybill/verify/${encodeURIComponent(ewbNo)}`) },
  customers() { return request<Party[]>('/api/v1/customers') },
  suppliers() { return request<Party[]>('/api/v1/suppliers') },
  products() { return request<Product[]>('/api/v1/products') },
  payments() { return request<Payment[]>('/api/v1/payments') },
  expenses() { return request<Expense[]>('/api/v1/expenses') },
  bankAccounts() { return request<BankAccount[]>('/api/v1/bank-accounts') },
  cheques() { return request<Cheque[]>('/api/v1/cheques') },
  /** One page (50) of the sales list, searched and totalled on the server. */
  invoicePage(input: { offset: number; q?: string; status?: string; limit?: number }) {
    const params = new URLSearchParams({ offset: String(input.offset), limit: String(input.limit ?? 50), q: input.q ?? '', status: input.status ?? 'all' })
    return request<InvoicePage>(`/api/v1/lists/invoices?${params}`)
  },
  /** Settings records from the change log only (app lock, bill design, business profile). */
  settingsLog() { return request<{ changes: PulledSyncChange[] }>('/api/v1/lists/settings-log') },
  /** Every invoice number (no bill contents), for the next-number suggestion. */
  /** Reserves the next bill number. The server hands numbers out one at a time, so the web and every phone share one series and can never issue the same number. */
  nextInvoiceNumber(prefix?: string | null) { return request<{ number: string; sequence: number }>('/api/v1/invoice-numbers/next', { method: 'POST', body: JSON.stringify({ prefix: prefix ?? null }) }) },
  /** Whether a number typed by hand is free on every device. */
  checkInvoiceNumber(number: string) { return request<{ available: boolean }>(`/api/v1/invoice-numbers/check?number=${encodeURIComponent(number)}`) },
  invoiceNumbers() { return request<{ numbers: { id: string; number: string }[] }>('/api/v1/lists/invoice-numbers').then(data => data.numbers) },
  /** The reminders bell: bills due, expiring stock and stock below zero, worked out on the server. */
  reminders(today: string, expiry: boolean) { return request<{ items: ReminderItem[]; belowZero: { id: string; name: string; stock: number; unit?: string | null }[] }>(`/api/v1/reports/reminders?today=${today}&expiry=${expiry ? 1 : 0}`) },
  /** Home figures added up on the server. */
  dashboard() { return request<DashboardSummary>('/api/v1/reports/dashboard') },
  /** A report built on the server (backend/src/services/reportRoutes.ts). */
  report(id: string, params: URLSearchParams) { return request<unknown>(`/api/v1/reports/${encodeURIComponent(id)}?${params}`) },
  /** Whether a change sent with this key reached the server (after a dropped connection). */
  syncOperation(businessId: string, key: string) {
    return request<{ status: 'saved' | 'refused' | 'in_progress' | 'not_found'; error?: string | null; number?: string | null }>(`/api/v1/sync/operation?businessId=${encodeURIComponent(businessId)}&key=${encodeURIComponent(key)}`)
  },
  /** Cheap reachability check used only while the connection is down. */
  async reachable(): Promise<boolean> {
    if (!API_BASE_URL || browserOffline()) return false
    try { const res = await send(`${API_BASE_URL}/health`, { credentials: 'omit' }, 8000); const ok = res.ok; if (ok) reportConnection('ok'); return ok } catch { return false }
  },
  async pushSyncChange(change: SyncChange) {
    const data = await request<{ accepted: boolean; record?: SyncPushRecord; records?: SyncPushRecord[] }>('/api/v1/sync/push', {
      method: 'POST',
      body: JSON.stringify({ businessId: change.businessId, entity: change.entity, entityId: change.entityId, op: change.op, payload: JSON.stringify(change.payload), idempotencyKey: change.idempotencyKey }),
    })
    const result = data.records?.[0] ?? data.record
    if (result?.status === 'skipped') throw new ApiError('Your account does not have permission to make this change.', 403)
    if (!data.accepted || result?.status === 'failed') throw new ApiError(result?.lastError ?? 'The server did not accept this change.', 422)
    return { ...data, result }
  },
  cloudBackups() { return request<{ backups?: CloudBackup[] }>('/api/v1/backup/list').then(data => data.backups ?? []) },
  downloadCloudBackup(id: string) { return request<{ backup?: CloudBackup & { base64Data?: string } }>(`/api/v1/backup/download/${encodeURIComponent(id)}`).then(data => data.backup ?? {} as CloudBackup & { base64Data?: string }) },
  subscriptionPlans() { return request<{ plans: ServerPlan[] }>('/api/v1/subscription/plans').then(data => data.plans ?? []) },
  subscriptionQuote(tier: string) { return request<UpgradeQuote>(`/api/v1/subscription/quote?tier=${encodeURIComponent(tier)}`) },
  createSubscriptionOrder(businessId: string, tier: string) { return request<SubscriptionOrder>('/api/v1/subscription/create-order', { method: 'POST', body: JSON.stringify({ businessId, tier }) }) },
  verifySubscriptionPayment(input: { businessId: string; orderId: string; paymentId: string; signature: string }) { return request<{ success: boolean; tier: string; expiresAt?: string; planName?: string }>('/api/v1/subscription/verify-payment', { method: 'POST', body: JSON.stringify(input) }) },
  subscriptionStatus(businessId: string) { return request<SubscriptionStatus>(`/api/v1/subscription/status/${encodeURIComponent(businessId)}`) },
  async logout() { const session = readSession(); if (session?.token && API_BASE_URL && !session.staff) await request('/api/v1/auth/logout', { method: 'POST', body: '{}' }); persistSession(null) },
  /** What deleting the signed-in account would remove (owner only). */
  deletionPreview() { return request<DeletionPreview>('/api/v1/auth/account/deletion-preview') },
  /** Permanently deletes the signed-in owner account. A recent sign-in, or a proof, is needed. */
  async deleteAccount(proof: DeletionProof = {}) {
    const result = await request<{ success: boolean; alreadyDeleted?: boolean; businessesDeleted?: number }>('/api/v1/auth/account', { method: 'DELETE', body: JSON.stringify({ confirm: 'DELETE', ...proof }) })
    persistSession(null)
    return result
  },
  legalStatus() { return request<LegalStatus>('/api/v1/auth/legal') },
  acceptTerms(termsVersion: string) { return request<LegalStatus>('/api/v1/auth/legal/accept', { method: 'POST', body: JSON.stringify({ termsVersion }) }) },
  /** Phones of the business and whether each may still hold changes made offline. */
  syncDevices() { return request<{ devices: SyncDevice[]; serverTime: string }>('/api/v1/sync/devices') },
  async pullSync(_businessId: string, cursor?: string, limit = 200): Promise<SyncPullPage> {
    const params = new URLSearchParams({ limit: String(limit) }); if (cursor) params.set('since', cursor)
    return request<SyncPullPage>(`/api/v1/sync/pull?${params}`)
  },
  saveSyncCursor(businessId: string, cursor: string | null) { const key = `${CURSOR_PREFIX}.${businessId}`; if (cursor) sessionStorage.setItem(key, cursor); else sessionStorage.removeItem(key) },
  syncCursor(businessId: string) { return sessionStorage.getItem(`${CURSOR_PREFIX}.${businessId}`) },
}

export function businessQueryKey(businessId: string | undefined, resource: string) { return ['business-data', businessId ?? 'none', resource] as const }
