import { useRef, useState } from 'react'
import { useQueryClient } from '@tanstack/react-query'
import { CheckCircle2, KeyRound, Pencil, Plus, RefreshCw, ShieldCheck, UserPlus, Users, X } from 'lucide-react'
import { ApiError, type Business } from '../../lib/api'
import { defaultPermissions, PERMISSIONS, ROLES, roleLabel, staffFromLog, userLimit, type Role, type StaffMember } from '../../lib/staff'
import { newUid, pushRecord } from '../../lib/sync'
import { refreshSyncLog, useSyncLog } from '../../lib/syncLog'
import { putInBin } from '../../lib/recycleBin'
import { Field, FormDialog } from '../../components/FormDialog'
import { SkeletonList } from '../../components/Skeleton'
import '../sales/SalesPage.css'
import '../documents/DocumentsPage.css'
import './StaffPage.css'

/**
 * Staff who sign in on their own phone with mobile number + PIN. Saved as the app's 'staff' record:
 * the server keeps the sign-in account, and each phone applies the role and permissions.
 */
export function StaffPage({ business }: { business: Business }) {
  const client = useQueryClient()
  const log = useSyncLog(business.id)
  const [editing, setEditing] = useState<StaffMember | 'new' | null>(null)
  const [notice, setNotice] = useState('')
  const staff = staffFromLog(log.data?.records)
  const limit = userLimit(business.subscriptionTier)
  const canAdd = staff.filter(member => member.active).length + 1 < limit
  const done = (message: string) => { setEditing(null); setNotice(message); void refreshSyncLog(client, business.id) }

  return <section className="sales-page staff-page">
    <div className="sales-title-row"><div><div className="eyebrow"><span/> MANAGE</div><h1>Staff management</h1><p>Give your team their own sign-in with a mobile number and PIN, and choose what each person can do.</p></div>
      <div className="docs-actions"><button className="secondary-button" onClick={() => void log.refetch()} disabled={log.isFetching}><RefreshCw size={16} className={log.isFetching ? 'spin-icon' : ''}/> Refresh</button><button className="primary-button" onClick={() => setEditing('new')} disabled={log.isLoading || !canAdd} title={canAdd ? undefined : 'Your plan’s user limit is reached'}><UserPlus size={16}/> Add staff</button></div></div>
    {notice && <div className="sales-notice" role="status"><CheckCircle2 size={18}/><span>{notice} Their phone picks it up on the next sync.</span><button className="icon-button" aria-label="Dismiss" onClick={() => setNotice('')}><X size={16}/></button></div>}
    <div className="staff-plan"><ShieldCheck size={18}/><span>{Number.isFinite(limit) ? <>Your plan includes <b>{limit} users</b> (you plus {limit - 1} staff).</> : <>Your plan includes <b>unlimited staff</b>.</>} {!canAdd && 'Upgrade your plan to add more people.'}</span></div>

    <div className="staff-grid">
      <article className="staff-card owner"><span className="staff-avatar">{(business.ownerName || business.name).slice(0, 1).toUpperCase()}</span><div><b>{business.ownerName || 'Owner'}</b><small>{business.phone}</small></div><span className="staff-role">Owner · Full access</span></article>
      {log.isLoading ? <div className="staff-loading"><SkeletonList label="Loading staff" rows={3} /></div>
        : staff.map(member => <article key={member.uid} className={`staff-card ${member.active ? '' : 'inactive'}`}>
          <span className="staff-avatar">{member.name.slice(0, 1).toUpperCase()}</span>
          <div><b>{member.name}</b><small>{member.phone}{member.email ? ` · ${member.email}` : ''}</small></div>
          <span className="staff-role">{roleLabel(member)}{member.active ? '' : ' · No access'}</span>
          <span className="staff-perms">{member.role === 'admin' ? 'All permissions' : `${(member.permissions ?? defaultPermissions(member.role)).length} of ${PERMISSIONS.length} permissions${member.permissions ? ' (customised)' : ''}`}</span>
          <button className="secondary-button" onClick={() => setEditing(member)}><Pencil size={14}/> Edit</button>
        </article>)}
      {!log.isLoading && staff.length === 0 && <div className="staff-empty"><Users size={22}/><b>No staff yet</b><span>Add a cashier, salesman or accountant. They sign in on the web or the Billket app with their mobile number and the PIN you set.</span>{canAdd && <button className="primary-button" onClick={() => setEditing('new')}><Plus size={16}/> Add staff</button>}</div>}
    </div>
    {editing && <StaffForm business={business} member={editing === 'new' ? undefined : editing} others={staff.filter(member => editing === 'new' || member.uid !== editing.uid)} onClose={() => setEditing(null)} onSaved={done} />}
  </section>
}

function StaffForm({ business, member, others, onClose, onSaved }: { business: Business; member?: StaffMember; others: StaffMember[]; onClose: () => void; onSaved: (message: string) => void }) {
  const [name, setName] = useState(member?.name ?? '')
  const [phone, setPhone] = useState(member?.phone ?? '')
  const [email, setEmail] = useState(member?.email ?? '')
  const [role, setRole] = useState<Role>(member?.role ?? 'cashier')
  const [roleTitle, setRoleTitle] = useState(member?.roleTitle ?? '')
  const [pin, setPin] = useState(member?.pin ?? '')
  const [active, setActive] = useState(member?.active ?? true)
  const [customised, setCustomised] = useState(!!member?.permissions)
  const [permissions, setPermissions] = useState<string[]>(member?.permissions ?? defaultPermissions(member?.role ?? 'cashier'))
  const [saving, setSaving] = useState(false)
  const [removing, setRemoving] = useState(false)
  const [attempted, setAttempted] = useState(false)
  const [error, setError] = useState('')
  const uid = useRef(member?.uid ?? newUid())

  const digits = phone.replace(/\D/g, '')
  const errors = {
    name: !name.trim() ? 'Enter the staff member’s name' : '',
    phone: digits.length < 10 ? 'Enter a valid 10-digit mobile' : others.some(other => other.phone.replace(/\D/g, '').slice(-10) === digits.slice(-10)) ? 'Another staff member has this number' : '',
    pin: !/^\d{4}$/.test(pin) ? 'Set a 4-digit PIN (the staff member signs in with it)' : '',
    title: role === 'custom' && !roleTitle.trim() ? 'Name this role' : '',
  }
  const shown = role === 'admin' ? PERMISSIONS.map(p => p.key) : customised ? permissions : defaultPermissions(role)
  const groups = [...new Set(PERMISSIONS.map(p => p.group))]

  const payload = (isActive: boolean) => ({
    ...(member?.raw ?? {}), id: uid.current, name: name.trim(), phone: digits.slice(-10), email: email.trim() || null, role, pin,
    is_active: isActive ? 1 : 0, created_at: member?.createdAt ?? new Date().toISOString(),
    permissions: customised && role !== 'admin' ? JSON.stringify(permissions) : null, role_title: role === 'custom' ? roleTitle.trim() : null,
  })
  const save = async () => {
    setAttempted(true)
    if (Object.values(errors).some(Boolean)) return
    setSaving(true); setError('')
    try { await pushRecord(business.id, 'staff', uid.current, payload(active), member ? 'upsert' : 'create'); onSaved(member ? `${name.trim()}’s access updated.` : `${name.trim()} added as ${role === 'custom' ? roleTitle.trim() : ROLES.find(([r]) => r === role)?.[1]}.`) }
    catch (caught) { setError(caught instanceof ApiError ? caught.message : 'Could not save. Check your connection and try again.'); setSaving(false) }
  }
  const remove = async () => {
    setSaving(true); setError('')
    try { await pushRecord(business.id, 'staff', uid.current, payload(false), 'delete'); await putInBin(business.id, { entity: 'staff', title: member!.name, subtitle: `${roleLabel(member!)} · ${member!.phone}`, snapshot: { ...payload(true), uid: uid.current } }); onSaved(`${member!.name} removed. They are signed out of their phone.`) }
    catch (caught) { setError(caught instanceof ApiError ? caught.message : 'Could not remove. Check your connection and try again.'); setSaving(false) }
  }

  return <FormDialog title={member ? `Edit ${member.name}` : 'Add staff member'} kicker="Staff" icon={<Users size={14}/>} width={720} busy={saving} error={error} submitLabel={member ? 'Save changes' : 'Add staff'} onClose={onClose} onSubmit={() => void save()}
    footerNote={member ? (removing ? <span className="staff-remove">Remove {member.name}? <button type="button" className="doc-delete" onClick={() => void remove()} disabled={saving}>Yes, remove</button><button type="button" className="text-button" onClick={() => setRemoving(false)}>Keep</button></span> : <button type="button" className="doc-delete" onClick={() => setRemoving(true)}>Remove staff member</button>) : 'They sign in on the web or the Billket app with this mobile number and PIN.'}>
    <Field label="Full name" error={attempted ? errors.name : undefined}><input value={name} onChange={event => setName(event.target.value)} autoFocus={!member} /></Field>
    <Field label="Mobile number" error={attempted ? errors.phone : undefined}><input inputMode="tel" value={phone} onChange={event => setPhone(event.target.value)} placeholder="10-digit mobile" /></Field>
    <Field label="Email" optional><input type="email" value={email} onChange={event => setEmail(event.target.value)} /></Field>
    <Field label="Login PIN" error={attempted ? errors.pin : undefined} hint="4 digits · staff sign in with mobile + this PIN"><div className="staff-pin"><KeyRound size={16}/><input inputMode="numeric" maxLength={4} value={pin} onChange={event => setPin(event.target.value.replace(/\D/g, '').slice(0, 4))} placeholder="••••" /></div></Field>
    <Field label="Role"><select value={role} onChange={event => { const next = event.target.value as Role; setRole(next); if (!customised) setPermissions(defaultPermissions(next)) }}>{ROLES.map(([value, label]) => <option key={value} value={value}>{label}</option>)}</select></Field>
    {role === 'custom' ? <Field label="Role name" error={attempted ? errors.title : undefined}><input value={roleTitle} onChange={event => setRoleTitle(event.target.value)} placeholder="e.g. Store manager" /></Field>
      : member ? <Field label="Access"><select value={active ? 'on' : 'off'} onChange={event => setActive(event.target.value === 'on')}><option value="on">Can sign in</option><option value="off">Access paused</option></select></Field> : <span />}
    <div className="fd-full staff-perm-box">
      <div className="staff-perm-head"><b>Permissions · {role === 'admin' ? 'all' : `${shown.length} of ${PERMISSIONS.length}`}</b>{role !== 'admin' && <label className="ni-check"><input type="checkbox" checked={customised} onChange={event => { setCustomised(event.target.checked); if (!event.target.checked) setPermissions(defaultPermissions(role)) }} /> Customise</label>}</div>
      {groups.map(group => <div key={group} className="staff-perm-group"><small>{group}</small>{PERMISSIONS.filter(p => p.group === group).map(p => <label key={p.key} className={`staff-perm ${!customised || role === 'admin' ? 'locked' : ''}`}><input type="checkbox" disabled={!customised || role === 'admin'} checked={shown.includes(p.key)} onChange={event => setPermissions(current => event.target.checked ? [...current, p.key] : current.filter(key => key !== p.key))} /><span><b>{p.label}</b><em>{p.description}</em></span></label>)}</div>)}
    </div>
  </FormDialog>
}
