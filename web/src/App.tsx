import { ConnectionGate } from './components/ConnectionGate'
import { lazy, Suspense, useEffect, useMemo, useRef, useState, type ReactNode } from 'react'
import { BrowserRouter, NavLink, Navigate, Route, Routes, useLocation, useNavigate } from 'react-router-dom'
import { QueryClient, QueryClientProvider, useIsFetching, useQuery, useQueryClient } from '@tanstack/react-query'
import { Activity, ArrowDownLeft, DatabaseBackup, History, BarChart3, Boxes, Building2, Check, ChevronDown, ChevronRight, ClipboardList, CornerDownLeft, CreditCard, FileCheck2, FileText, Landmark, LayoutDashboard, LogOut, Menu, ReceiptIndianRupee, Search, Settings2, ShieldCheck, ShoppingCart, Users, Wallet, X } from 'lucide-react'
import './styles.css'
import { api, ApiError, PLAN_REQUIRED_EVENT, type Business, type Session, type SubscriptionStatus } from './lib/api'
import { useLiveUpdates } from './lib/liveUpdates'
import { Login } from './features/auth/Login'
import { BusinessSetup } from './features/auth/BusinessSetup'
import { PageSkeleton, Sk, TopProgress } from './components/Skeleton'
import { AppLock, LockButton } from './components/AppLock'

// Workspace pages load on demand so the landing page and sign-in stay light; a layout-matched skeleton shows meanwhile.
const PrivacyPage = lazy(() => import('./features/legal/PrivacyPage'))
const TermsPage = lazy(() => import('./features/legal/TermsPage'))
const AccountDeletionPage = lazy(() => import('./features/legal/AccountDeletionPage'))
const DocsApp = lazy(() => import('./docs/DocsApp'))
const SalesPage = lazy(() => import('./features/sales/SalesPage').then(module => ({ default: module.SalesPage })))
const PartiesPage = lazy(() => import('./features/parties/PartiesPage').then(module => ({ default: module.PartiesPage })))
const InventoryPage = lazy(() => import('./features/inventory/InventoryPage').then(module => ({ default: module.InventoryPage })))
const DashboardPage = lazy(() => import('./features/dashboard/DashboardPage').then(module => ({ default: module.DashboardPage })))
const PaymentsPage = lazy(() => import('./features/payments/PaymentsPage').then(module => ({ default: module.PaymentsPage })))
const BankingPage = lazy(() => import('./features/banking/BankingPage').then(module => ({ default: module.BankingPage })))
const PurchasesPage = lazy(() => import('./features/purchases/PurchasesPage').then(module => ({ default: module.PurchasesPage })))
const DocumentsPage = lazy(() => import('./features/documents/DocumentsPage').then(module => ({ default: module.DocumentsPage })))
const ReportsPage = lazy(() => import('./features/reports/ReportsPage').then(module => ({ default: module.ReportsPage })))
const StaffPage = lazy(() => import('./features/staff/StaffPage').then(module => ({ default: module.StaffPage })))
const SubscriptionPage = lazy(() => import('./features/subscription/SubscriptionPage').then(module => ({ default: module.SubscriptionPage })))
const SettingsPage = lazy(() => import('./features/settings/SettingsPage').then(module => ({ default: module.SettingsPage })))
const ActivityPage = lazy(() => import('./features/activity/ActivityPage').then(module => ({ default: module.ActivityPage })))
const ImportPage = lazy(() => import('./features/import/ImportPage').then(module => ({ default: module.ImportPage })))
const DeviceSync = lazy(() => import('./components/DeviceSync').then(module => ({ default: module.DeviceSync })))
const PlanGate = lazy(() => import('./features/subscription/PlanGate').then(module => ({ default: module.PlanGate })))
const Reminders = lazy(() => import('./components/Reminders').then(module => ({ default: module.Reminders })))
const CompliancePage = lazy(() => import('./features/compliance/CompliancePage').then(module => ({ default: module.CompliancePage })))
import { LandingPage } from './features/marketing/LandingPage'
import { LEGAL_PATHS } from './features/legal/legalConfig'
import { staffCan } from './lib/staff'
import { isAppPath, onAppAddress, onSiteAddress, siteRedirect, websiteLink } from './lib/sites'
import { NotFoundPage, WorkspaceNotFound } from './components/NotFoundPage'
import { clearPendingPlan, pendingPlan, rememberPlan } from './lib/pendingPlan'
import { setMonitoringUser } from './lib/monitoring'

const queryClient = new QueryClient({ defaultOptions: { queries: { staleTime: 30_000, retry: 1, refetchOnWindowFocus: false } } })

type NavItem = { label: string; path: string; icon: typeof LayoutDashboard; group: string; ready?: boolean }
const links: NavItem[] = [
  { label: 'Overview', path: '/', icon: LayoutDashboard, group: 'Workspace', ready: true },
  { label: 'Sales & invoices', path: '/sales', icon: ReceiptIndianRupee, group: 'Workspace', ready: true },
  { label: 'Purchases', path: '/purchases', icon: ShoppingCart, group: 'Workspace', ready: true },
  { label: 'Parties', path: '/parties', icon: Users, group: 'Workspace', ready: true },
  { label: 'Products & inventory', path: '/inventory', icon: Boxes, group: 'Workspace', ready: true },
  { label: 'Quotations', path: '/quotations', icon: FileText, group: 'Sales tools', ready: true },
  { label: 'Orders', path: '/orders', icon: ClipboardList, group: 'Sales tools', ready: true },
  { label: 'Delivery challans', path: '/delivery', icon: FileCheck2, group: 'Sales tools', ready: true },
  { label: 'Returns', path: '/returns', icon: ArrowDownLeft, group: 'Sales tools', ready: true },
  { label: 'Payments & expenses', path: '/payments', icon: Wallet, group: 'Finance', ready: true },
  { label: 'Cash & banking', path: '/banking', icon: Landmark, group: 'Finance', ready: true },
  { label: 'Reports', path: '/reports', icon: BarChart3, group: 'Finance', ready: true },
  { label: 'GST & compliance', path: '/compliance', icon: ShieldCheck, group: 'Manage', ready: true },
  { label: 'Staff management', path: '/staff', icon: Users, group: 'Manage', ready: true },
  { label: 'Activity & recycle bin', path: '/activity', icon: History, group: 'Manage', ready: true },
  { label: 'Import & backup', path: '/import', icon: DatabaseBackup, group: 'Manage', ready: true },
  { label: 'Subscription', path: '/subscription', icon: CreditCard, group: 'Manage', ready: true },
  { label: 'Business settings', path: '/settings', icon: Settings2, group: 'Manage', ready: true },
]
const groups = ['Workspace', 'Sales tools', 'Finance', 'Manage']

function App() {
  return <QueryClientProvider client={queryClient}><BrowserRouter><Application /></BrowserRouter></QueryClientProvider>
}

function Application() {
  const [session, setSession] = useState<Session | null>(() => api.session())
  const [drawer, setDrawer] = useState(false)
  // Scrolling the side menu never scrolls the page behind it, even at the top or bottom of the menu.
  const sidebarRef = useRef<HTMLElement>(null)
  useEffect(() => {
    const aside = sidebarRef.current
    if (!aside) return
    const onWheel = (event: WheelEvent) => {
      const list = aside.querySelector<HTMLElement>('.nav-list')
      event.preventDefault()
      if (list) list.scrollTop += event.deltaMode === 1 ? event.deltaY * 16 : event.deltaY
    }
    aside.addEventListener('wheel', onWheel, { passive: false })
    return () => aside.removeEventListener('wheel', onWheel)
  })
  // The phone menu covers the page: keep the page still underneath while it is open.
  useEffect(() => {
    if (!drawer) return
    const previous = document.body.style.overflow
    document.body.style.overflow = 'hidden'
    return () => { document.body.style.overflow = previous }
  }, [drawer])
  const [paletteOpen, setPaletteOpen] = useState(false)
  const nav = useNavigate()
  const loc = useLocation()
  useEffect(() => { setMonitoringUser(session?.staff?.id ?? session?.user.id, session?.businessId) }, [session?.staff?.id, session?.user.id, session?.businessId])
  useEffect(() => {
    const onSessionExpired = () => { queryClient.clear(); setSession(null); nav('/login', { replace: true }) }
    window.addEventListener('billket:session-expired', onSessionExpired)
    return () => window.removeEventListener('billket:session-expired', onSessionExpired)
  }, [nav])
  useEffect(() => {
    if (!session) return
    const onKey = (event: KeyboardEvent) => { if (window.location.pathname.startsWith('/docs')) return; if ((event.metaKey || event.ctrlKey) && event.key.toLowerCase() === 'k') { event.preventDefault(); setPaletteOpen(open => !open) } }
    window.addEventListener('keydown', onKey)
    return () => window.removeEventListener('keydown', onKey)
  }, [session])
  useEffect(() => { if (loc.pathname !== '/home' && !LEGAL_PATHS.has(loc.pathname) && !loc.pathname.startsWith('/docs') && (session || loc.pathname !== '/')) document.title = 'Billket — Business, in balance' }, [loc.pathname, session])
  const businesses = useQuery({ queryKey: ['businesses', session?.token], queryFn: api.businesses, enabled: !!session })
  const activeBusiness = businesses.data?.find(b => b.id === session?.businessId) ?? businesses.data?.[0]
  const subscription = useQuery({ queryKey: ['subscription', activeBusiness?.id], queryFn: () => api.subscriptionStatus(activeBusiness!.id), enabled: !!activeBusiness })
  useEffect(() => { if (activeBusiness && session && activeBusiness.id !== session.businessId) api.saveSession({ ...session, businessId: activeBusiness.id }) }, [activeBusiness, session])
  const signOut = async () => { await api.logout().catch(() => undefined); queryClient.clear(); setSession(null); nav('/login') }
  const selectBusiness = (b: Business) => { if (!session) return; const next = { ...session, businessId: b.id }; api.saveSession(next); setSession(next); queryClient.invalidateQueries({ queryKey: ['business-data'] }) }
  const page = links.find(x => x.path === loc.pathname)
  const syncing = useIsFetching({ queryKey: ['business-data'] }) > 0
  const isIncompleteBusiness = !!activeBusiness && !activeBusiness.gstin && (String(activeBusiness.name).includes("'s Business") || String(activeBusiness.name).startsWith('User '))
  const isStaff = !!session && (!!session.staff || session.user.role === 'staff')
  const requiresBusinessSetup = !!session && !isStaff && !businesses.isLoading && !businesses.error && (!activeBusiness || isIncompleteBusiness)
  // A plan picked on the home page survives sign-in and business setup; checkout for it opens next.
  const planParam = new URLSearchParams(loc.search).get('plan')
  useEffect(() => { rememberPlan(planParam) }, [planParam])
  useEffect(() => {
    if (!session || !activeBusiness || requiresBusinessSetup || !subscription.data) return
    const plan = pendingPlan()
    if (!plan) return
    clearPendingPlan()
    if (!isStaff && loc.pathname !== '/subscription') nav(`/subscription?plan=${plan}`, { replace: true })
  }, [session, activeBusiness, requiresBusinessSetup, subscription.data, isStaff, loc.pathname, nav])

  // In-app navigation to a page that lives on the other address (e.g. a docs link inside the app).
  const elsewhere = siteRedirect(window.location.href)
  if (elsewhere) { window.location.replace(elsewhere); return null }
  // Billket Docs is public and static: it never needs sign-in or the Billket server.
  if (loc.pathname === '/docs' || loc.pathname.startsWith('/docs/')) return <Suspense fallback={<PageSkeleton label="Loading Billket Docs" />}><DocsApp /></Suspense>
  // Privacy, Terms and account deletion are public: no sign-in, no business needed.
  if (LEGAL_PATHS.has(loc.pathname)) return <Suspense fallback={<PageSkeleton label="Loading page" />}>
    {loc.pathname === '/privacy' ? <PrivacyPage /> : loc.pathname === '/terms' ? <TermsPage /> : <AccountDeletionPage session={session} onSession={next => { if (!next) queryClient.clear(); setSession(next) }} />}
  </Suspense>
  if (loc.pathname === '/home') return <LandingPage signedIn={!!session} />
  // The website (www) never shows a workspace screen, even after signing in there to delete an account.
  if (onSiteAddress()) return loc.pathname === '/' ? <LandingPage signedIn={!!session} /> : <NotFoundPage path={loc.pathname} />
  if (!session) {
    // app.billket.com starts at sign-in; the marketing home page lives on www.
    if (loc.pathname === '/') return onAppAddress() ? <Navigate to="/login" replace /> : <LandingPage />
    if (loc.pathname !== '/login') return isAppPath(loc.pathname) ? <Navigate to="/login" replace /> : <NotFoundPage path={loc.pathname} />
    return <Login onLogin={s => { api.saveSession(s); setSession(s); nav('/') }} />
  }
  if (loc.pathname === '/login') return <Navigate to="/" replace />
  if (requiresBusinessSetup) return <BusinessSetup session={session} onCreated={business => {
    const next = { ...session, businessId: business.id, business }
    api.saveSession(next); setSession(next)
    queryClient.setQueryData<Business[]>(['businesses', session.token], current => current?.map(item => item.id === business.id ? business : item) ?? [business])
    queryClient.invalidateQueries({ queryKey: ['businesses', session.token] })
    queryClient.invalidateQueries({ queryKey: ['business-data'] })
    nav('/', { replace: true })
  }} />

  const gate = (empty: string, render: (business: Business) => ReactNode) => <WorkspaceGate subscription={subscription.data} loading={subscription.isLoading} error={subscription.error} onRetry={() => subscription.refetch()}>
    {activeBusiness ? render(activeBusiness) : <div className="state-card"><div className="empty-icon"><Building2 size={24}/></div><h3>No business selected</h3><p>{empty}</p></div>}
  </WorkspaceGate>
  const initial = (session.user.name || session.user.email || session.user.phone || 'U').slice(0, 1).toUpperCase()
  const tier = subscription.data?.tier

  // A plan without the web (Free, Starter, Silver, or ended): a full-screen upgrade page, with no menu
  // or workspace around it. Only the plans page, switching business and signing out stay available.
  if (activeBusiness && subscription.data && !canUseWeb(tier, subscription.data.isExpired)) {
    return <div className="gate-frame">
      <header className="gate-bar">
        <a className="gate-brand" href={websiteLink('/')}><img src="/billket-logo.png" alt="" /><b>Bill<em>ket</em></b></a>
        <div className="gate-bar-actions">
          {(businesses.data?.length ?? 0) > 1 && <BusinessSwitcher businesses={businesses.data ?? []} active={activeBusiness} loading={businesses.isLoading} onSelect={selectBusiness} />}
          {loc.pathname === '/subscription' && <NavLink className="gate-link" to="/">Why upgrade</NavLink>}
          <button className="gate-signout" onClick={() => void signOut()}><LogOut size={16}/><span>Sign out</span></button>
        </div>
      </header>
      <ConnectionGate />
      <main className="gate-main"><Suspense fallback={<PageSkeleton label="Loading plans" />}>
        {loc.pathname === '/subscription'
          ? <SubscriptionPage business={activeBusiness} status={subscription.data} loading={subscription.isLoading} />
          : <PlanGate tier={tier ?? 'free'} expired={!!subscription.data.isExpired} />}
      </Suspense></main>
    </div>
  }

  return <div className="app-frame">
    <aside ref={sidebarRef} className={`sidebar ${drawer ? 'sidebar-open' : ''}`} aria-label="Workspace navigation">
      <div className="brand"><img src="/billket-logo.png" alt="Billket" /><div className="brand-copy"><b>Bill<em>ket</em></b><span>Smart Billing. Better Business.</span></div><button className="icon-button close-drawer" aria-label="Close navigation" onClick={() => setDrawer(false)}><X size={18}/></button></div>
      <BusinessSwitcher businesses={businesses.data ?? []} active={activeBusiness} loading={businesses.isLoading} onSelect={selectBusiness} />
      <nav className="nav-list">{groups.map(group => <section className="nav-group" key={group}><p>{group}</p>{links.filter(link => link.group === group).map(link => <NavLink onClick={() => setDrawer(false)} end={link.path === '/'} to={link.path} className={({ isActive }) => `nav-link ${isActive ? 'active' : ''}`} key={link.path}><link.icon size={18} strokeWidth={1.8}/><span>{link.label}</span>{!link.ready && <span className="soon-pill">Soon</span>}</NavLink>)}</section>)}</nav>
      <div className="sidebar-bottom">
        <div className="plan-card"><small>Current plan</small>{tier ? <b>{tier.replace('_', ' ')}</b> : subscription.isLoading ? <Sk className="sk-on-dark" w={96} h={18} r={6} style={{ margin: '4px 0 6px' }} /> : <b>Unknown</b>}<button onClick={() => { setDrawer(false); nav('/subscription') }}>View plans <ChevronRight size={14}/></button></div>
        <div className="profile"><span className="avatar">{initial}</span><span className="profile-meta"><b>{session.user.name || session.staff?.name || 'Your account'}</b><small>{session.user.email || (session.user.phone ? `+91 ${session.user.phone}` : session.staff ? 'Staff account' : '')}</small></span><button className="icon-button" onClick={signOut} aria-label="Log out" title="Log out"><LogOut size={17}/></button></div>
      </div>
    </aside>
    {drawer && <button aria-label="Close menu" className="scrim" onClick={() => setDrawer(false)} />}
    <main className="main-area">
      <header className="topbar">
        <div className="topbar-left"><button className="icon-button menu-button" aria-label="Open navigation" onClick={() => setDrawer(true)}><Menu size={21}/></button><div className="breadcrumb"><span>{page?.group ?? 'Workspace'}</span><ChevronRight size={14}/><b>{page?.label ?? 'Workspace'}</b></div></div>
        <div className="topbar-actions">{activeBusiness && canUseWeb(tier, subscription.data?.isExpired) && <Suspense fallback={null}><Reminders business={activeBusiness} tier={tier} /></Suspense>}{activeBusiness && canUseWeb(tier, subscription.data?.isExpired) && <LockButton business={activeBusiness} />}{activeBusiness && canUseWeb(tier, subscription.data?.isExpired) ? <Suspense fallback={null}><DeviceSync business={activeBusiness} refreshing={syncing} /></Suspense> : null}<button className="command-trigger" onClick={() => setPaletteOpen(true)} aria-label="Jump to a page"><Search size={16}/><span>Jump to…</span><kbd>Ctrl K</kbd></button></div>
        <TopProgress active={syncing} />
      </header>
      {activeBusiness && canUseWeb(tier, subscription.data?.isExpired) && <AppLock business={activeBusiness} onSignOut={() => void signOut()} />}
      <ConnectionGate />
      <div className="content-wrap" key={loc.pathname}><Suspense fallback={<PageSkeleton label="Loading page" />}><Routes>
        <Route path="/" element={<Dashboard business={activeBusiness} isLoading={businesses.isLoading} error={businesses.error} onRetry={() => businesses.refetch()} subscription={subscription.data} subscriptionLoading={subscription.isLoading} subscriptionError={subscription.error} onSubscriptionRetry={() => subscription.refetch()} ownerName={session.user.name || session.staff?.name}  canViewCosts={staffCan(session.staff, 'view_costs')} canViewPL={staffCan(session.staff, 'financial_reports')} />} />
        <Route path="/sales" element={gate('Link a business to view invoices.', business => <SalesPage business={business} businessId={business.id} businessName={business.name} />)} />
        <Route path="/parties" element={gate('Link a business to manage parties.', business => <PartiesPage businessId={business.id} businessName={business.name} />)} />
        <Route path="/inventory" element={gate('Link a business to view products.', business => <InventoryPage businessId={business.id} businessName={business.name} />)} />
        <Route path="/banking" element={gate('Link a business to view cash and banking records.', business => <BankingPage businessId={business.id} businessName={business.name} />)} />
        <Route path="/payments" element={gate('Link a business to view finance records.', business => <PaymentsPage businessId={business.id} businessName={business.name} />)} />
        <Route path="/purchases" element={gate('Link a business to record purchases.', business => <PurchasesPage business={business} />)} />
        <Route path="/quotations" element={gate('Link a business to create estimates.', business => <DocumentsPage key="quotations" business={business} kinds={['quotation']} eyebrow="SALES TOOLS" title="Estimates & quotations" description={`Send estimates and proforma invoices for ${business.name}, then convert them into invoices.`} />)} />
        <Route path="/orders" element={gate('Link a business to manage orders.', business => <DocumentsPage key="orders" business={business} kinds={['sales_order', 'purchase_order']} eyebrow="SALES TOOLS" title="Orders" description="Track orders from customers and orders you place with suppliers." />)} />
        <Route path="/delivery" element={gate('Link a business to create delivery challans.', business => <DocumentsPage key="delivery" business={business} kinds={['challan']} eyebrow="SALES TOOLS" title="Delivery challans" description="Send goods with a challan and bill them later in one tap." />)} />
        <Route path="/returns" element={gate('Link a business to record returns.', business => <DocumentsPage key="returns" business={business} kinds={['credit_note', 'debit_note']} eyebrow="SALES TOOLS" title="Returns & notes" description="Credit notes for goods customers return and debit notes for goods you send back." />)} />
        <Route path="/reports" element={gate('Link a business to see reports.', business => <ReportsPage business={business} />)} />
        <Route path="/staff" element={gate('Link a business to manage staff.', business => <StaffPage business={business} />)} />
        <Route path="/subscription" element={<SubscriptionPage business={activeBusiness} status={subscription.data} loading={subscription.isLoading} />} />
        <Route path="/settings" element={gate('Link a business to change its settings.', business => <SettingsPage business={business} canManageLock={!session.staff && session.user.role !== 'staff'} />)} />
        <Route path="/activity" element={gate('Link a business to see its activity.', business => <ActivityPage business={business} />)} />
        <Route path="/import" element={gate('Link a business to import data.', business => <ImportPage business={business} />)} />
        <Route path="/compliance" element={gate('Link a business to manage compliance documents.', business => <CompliancePage business={business} />)} />
        <Route path="*" element={<WorkspaceNotFound path={loc.pathname} onHome={() => nav('/')} />} />
      </Routes></Suspense></div>
    </main>
    {paletteOpen && <CommandPalette onClose={() => setPaletteOpen(false)} onGo={path => { setPaletteOpen(false); setDrawer(false); nav(path) }} />}
  </div>
}

function BusinessSwitcher({ businesses, active, loading, onSelect }: { businesses: Business[]; active?: Business; loading: boolean; onSelect: (business: Business) => void }) {
  const [open, setOpen] = useState(false)
  const ref = useRef<HTMLDivElement>(null)
  useEffect(() => {
    if (!open) return
    const close = (event: MouseEvent | KeyboardEvent) => { if (event instanceof KeyboardEvent ? event.key === 'Escape' : !ref.current?.contains(event.target as Node)) setOpen(false) }
    document.addEventListener('mousedown', close); document.addEventListener('keydown', close)
    return () => { document.removeEventListener('mousedown', close); document.removeEventListener('keydown', close) }
  }, [open])
  const canSwitch = businesses.length > 1
  return <div className="business-switcher" ref={ref}>
    <button className="business-select" aria-haspopup={canSwitch ? 'listbox' : undefined} aria-expanded={canSwitch ? open : undefined} onClick={() => canSwitch && setOpen(value => !value)}>
      <span className="business-mark">{active?.name?.slice(0, 1).toUpperCase() ?? 'B'}</span><span className="business-meta"><small>Active business</small>{active?.name ? <strong>{active.name}</strong> : loading ? <Sk w={130} h={13} style={{ marginTop: 3 }} /> : <strong>Choose a business</strong>}</span>{canSwitch && <ChevronDown size={16}/>}
    </button>
    {open && <div className="business-menu" role="listbox" aria-label="Switch business">{businesses.map(business => <button key={business.id} role="option" aria-selected={business.id === active?.id} onClick={() => { onSelect(business); setOpen(false) }}><span className="business-mark">{business.name.slice(0, 1).toUpperCase()}</span><span>{business.name}</span>{business.id === active?.id && <Check size={16}/>}</button>)}</div>}
  </div>
}

function CommandPalette({ onClose, onGo }: { onClose: () => void; onGo: (path: string) => void }) {
  const [query, setQuery] = useState('')
  const [index, setIndex] = useState(0)
  const results = useMemo(() => links.filter(link => link.label.toLowerCase().includes(query.trim().toLowerCase()) || link.group.toLowerCase().includes(query.trim().toLowerCase())), [query])
  const choose = (item?: NavItem) => { if (item) onGo(item.path) }
  return <div className="command-backdrop" role="presentation" onMouseDown={event => { if (event.target === event.currentTarget) onClose() }}>
    <div className="command-panel" role="dialog" aria-modal="true" aria-label="Jump to a page">
      <div className="command-input"><Search size={18}/><input autoFocus value={query} placeholder="Jump to a page…" aria-label="Search pages" aria-controls="command-results" aria-activedescendant={results[index] ? `cmd-${results[index].path}` : undefined} onChange={event => { setQuery(event.target.value); setIndex(0) }} onKeyDown={event => {
        if (event.key === 'Escape') onClose()
        else if (event.key === 'ArrowDown') { event.preventDefault(); setIndex(value => Math.min(results.length - 1, value + 1)) }
        else if (event.key === 'ArrowUp') { event.preventDefault(); setIndex(value => Math.max(0, value - 1)) }
        else if (event.key === 'Enter') choose(results[index])
      }}/></div>
      {results.length ? <ul className="command-list" id="command-results" role="listbox">{results.map((item, itemIndex) => <li key={item.path}><button id={`cmd-${item.path}`} role="option" aria-selected={itemIndex === index} data-active={itemIndex === index} onMouseEnter={() => setIndex(itemIndex)} onClick={() => choose(item)}><item.icon size={17}/>{item.label}<small>{item.ready ? item.group : 'Coming soon'}</small></button></li>)}</ul> : <div className="command-empty">No pages match “{query}”.</div>}
      <div className="command-hint"><span><kbd>↑↓</kbd>Navigate</span><span><kbd><CornerDownLeft size={11}/></kbd>Open</span><span><kbd>Esc</kbd>Close</span></div>
    </div>
  </div>
}

function WorkspaceGate({ subscription, loading, error, onRetry, children }: { subscription?: SubscriptionStatus; loading: boolean; error: unknown; onRetry: () => void; children: ReactNode }) {
  // The server refused a request because the plan no longer includes the web (ended or downgraded while
  // this tab was open): switch to the upgrade screen at once and fetch the plan again.
  const [refused, setRefused] = useState(false)
  const queryClient = useQueryClient()
  useEffect(() => {
    const onRefused = () => { setRefused(true); void queryClient.invalidateQueries({ queryKey: ['subscription'] }) }
    window.addEventListener(PLAN_REQUIRED_EVENT, onRefused)
    return () => window.removeEventListener(PLAN_REQUIRED_EVENT, onRefused)
  }, [queryClient])
  if (refused) {
    return <Suspense fallback={<PageSkeleton label="Loading plans" />}><PlanGate tier={subscription?.tier ?? 'free'} expired={!!subscription?.isExpired} /></Suspense>
  }
  if (loading) return <PageSkeleton label="Checking your plan" />
  if (error) return <div className="state-card error-state"><Activity size={26}/><h3>Couldn’t verify your plan</h3><p>Workspace access stays limited until the subscription status can be confirmed.</p><button className="secondary-button" onClick={onRetry}>Try again</button></div>
  if (!canUseWeb(subscription?.tier, subscription?.isExpired)) return <Suspense fallback={<PageSkeleton label="Loading plans" />}><PlanGate tier={subscription?.tier ?? 'free'} expired={!!subscription?.isExpired} /></Suspense>
  return <LiveWorkspace>{children}</LiveWorkspace>
}

/** Open workspace: changes saved on phones or other tabs show up here at once. */
function LiveWorkspace({ children }: { children: ReactNode }) {
  useLiveUpdates(api.session()?.businessId)
  return <>{children}</>
}

function Dashboard({ business, isLoading, error, onRetry, subscription, subscriptionLoading, subscriptionError, onSubscriptionRetry, ownerName, canViewCosts, canViewPL }: { business?: Business; isLoading: boolean; error: unknown; onRetry: () => void; subscription?: SubscriptionStatus; subscriptionLoading: boolean; subscriptionError: unknown; onSubscriptionRetry: () => void; ownerName?: string; canViewCosts: boolean; canViewPL: boolean }) {
  if (isLoading) return <PageSkeleton label="Connecting to your workspace" />
  if (error) return <div className="state-card error-state"><Activity size={26}/><h3>We couldn’t load your businesses</h3><p>{error instanceof ApiError ? error.message : 'Check your API connection and try again.'}</p><button className="secondary-button" onClick={onRetry}>Try again</button></div>
  if (!business) return <div className="state-card"><div className="empty-icon"><Building2 size={24}/></div><h3>No business linked to this account</h3><p>Your account is signed in, but the API did not return a business. Ask an administrator to check your access.</p></div>
  return <WorkspaceGate subscription={subscription} loading={subscriptionLoading} error={subscriptionError} onRetry={onSubscriptionRetry}><DashboardPage business={business} businessId={business.id} ownerName={ownerName} canViewCosts={canViewCosts} canViewPL={canViewPL} /></WorkspaceGate>
}

function canUseWeb(tier?: string, expired?: boolean) { return !expired && ['gold', 'business_pro'].includes((tier ?? '').toLowerCase()) }

export default App
