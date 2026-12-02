import { useRef, useState } from 'react'
import { useQuery, useQueryClient } from '@tanstack/react-query'
import { useNavigate } from 'react-router-dom'
import { Plus, Search, MapPin, Phone, X, BadgeCheck, Upload, Download, Smartphone, KeyRound, Ban, Pencil, Copy, MessageCircle, Power, ClipboardList, IndianRupee, Trash2, Layers } from 'lucide-react'
import { BarChart, Bar, XAxis, YAxis, CartesianGrid, Tooltip, ResponsiveContainer } from 'recharts'
import { supabase, rpc, errMsg, adminAction } from '../lib/supabase'
import { fmtMoney, todayIST, waUrl, techLabel } from '../lib/format'
import { downloadXlsx, readSheetRows, downloadTemplateWithDropdowns } from '../lib/excel'
import { useTariffs, tariffName, TARIFF_SQL } from '../lib/tariffs'
import { useToast } from '../context/ToastContext'
import { useAuth } from '../context/AuthContext'
import { useTechnicians, useTechStats, usePinResets, resolvePinResets } from '../hooks/useData'
import Modal, { Field } from '../components/Modal'
import TechFinanceModal from '../components/TechFinanceModal'
import { usePasswordConfirm } from '../components/PasswordConfirm'
import { useOnlineTechs, techStatus, STATUS_META, ago } from '../hooks/usePresence'

const EMPTY = { tech_code: '', name: '', mobile: '', city: '', district: '', pincode: '', aadhar: '', tariff_id: '' }
/** Excel TARIFF cell → tariff id: the exact name (any case), or just the number ("2" → Tariff 2) */
const tariffFromCell = (tariffs, v) => {
  const k = String(v || '').trim().toLowerCase()
  if (!k) return undefined
  return tariffs.find((t) => t.name.trim().toLowerCase() === k)?.id
    || tariffs.find((t) => t.name.trim().toLowerCase() === `tariff ${k}`)?.id || null
}
const loginState = (t) => (!t.user_id ? 'off' : t.login?.is_active ? 'on' : 'disabled')
// Technician app link: …/tech/ (a real folder, so iPhone Home Screen icons open HT Jobs)
const appUrl = () => `${window.location.origin}${window.location.pathname.replace(/[^/]*$/, '')}tech/`

function TechForm({ tech, onClose, onSaved }) {
  const { toast } = useToast()
  const { data: tdata } = useTariffs()
  const [f, setF] = useState(tech ? { ...EMPTY, ...Object.fromEntries(Object.keys(EMPTY).map((k) => [k, tech[k] || ''])) } : EMPTY)
  const [busy, setBusy] = useState(false)
  const set = (k) => (e) => setF((p) => ({ ...p, [k]: e.target.value }))
  const save = async (e) => {
    e.preventDefault()
    const row = Object.fromEntries(Object.entries(f).map(([k, v]) => [k, v.trim() || null]))
    if (row.mobile) row.mobile = row.mobile.replace(/\D/g, '').slice(-10)
    if (!tdata?.ready) delete row.tariff_id   // tariff SQL not run yet
    // Technician ID: blank → database gives the next free ID (new) or keeps the current one (edit)
    if (row.tech_code) row.tech_code = row.tech_code.toUpperCase().replace(/\s+/g, '')
    else delete row.tech_code
    if (row.tech_code && !/^[A-Z0-9/-]{1,20}$/.test(row.tech_code)) return toast('Technician ID can only use letters, numbers, - or / (max 20)', 'error')
    if (row.mobile && !/^[6-9]\d{9}$/.test(row.mobile)) return toast('Mobile must be a valid 10-digit number', 'error')
    setBusy(true)
    const { data: saved, error } = tech
      ? await supabase.from('technicians').update(row).eq('id', tech.id).select().maybeSingle()
      : await supabase.from('technicians').insert(row).select().maybeSingle()
    setBusy(false)
    if (error) return toast(errMsg(error), 'error')
    toast(tech ? 'Technician updated' : `Technician added${saved?.tech_code ? ` — ID ${saved.tech_code}` : ''}`, 'success')
    if (tech?.user_id && tech.mobile !== row.mobile) toast('Mobile changed — use "Reset PIN" so the new number works for app login', 'info', 7000)
    onSaved(); onClose()
  }
  return (
    <Modal title={tech ? 'Edit technician' : 'Add technician'} onClose={onClose}>
      <form onSubmit={save} className="grid grid-cols-2 gap-3">
        <Field label="Technician ID" hint={tech ? 'Unique. Leave blank to keep the current ID.' : 'Unique. Leave blank to get the next ID (HT001, HT002…).'}>
          <input className="input font-mono uppercase" placeholder={tech?.tech_code || 'Auto'} maxLength={20} value={f.tech_code} onChange={set('tech_code')} />
        </Field>
        <Field label="Name *"><input className="input" value={f.name} onChange={set('name')} required /></Field>
        <Field label="Mobile (app login)" hint="10 digits, used to log in"><input className="input" inputMode="numeric" value={f.mobile} onChange={set('mobile')} /></Field>
        <Field label="Aadhaar"><input className="input" value={f.aadhar} onChange={set('aadhar')} /></Field>
        <Field label="City / Area"><input className="input" value={f.city} onChange={set('city')} /></Field>
        <Field label="District"><input className="input" value={f.district} onChange={set('district')} /></Field>
        <Field label="Pincode"><input className="input" inputMode="numeric" value={f.pincode} onChange={set('pincode')} /></Field>
        <div className="col-span-2">
          <Field label="Tariff (rate for his jobs)" hint={tdata?.ready ? 'His completed jobs earn this tariff\'s rates (Rate Config). “No tariff” = default tariff by the order\'s pin code.' : `Run ${TARIFF_SQL} in Supabase to use tariffs`}>
            <select className="input" value={f.tariff_id} onChange={set('tariff_id')} disabled={!tdata?.ready}>
              <option value="">No tariff (default by pin code)</option>
              {(tdata?.tariffs || []).map((t) => <option key={t.id} value={t.id}>{t.name}</option>)}
            </select>
          </Field>
        </div>
        <div className="col-span-2 flex justify-end gap-2 pt-2">
          <button type="button" onClick={onClose} className="btn-secondary text-xs">Cancel</button>
          <button disabled={busy} className="btn-primary text-xs">{busy ? 'Saving…' : 'Save'}</button>
        </div>
      </form>
    </Modal>
  )
}

function LoginModal({ tech, onClose, onSaved }) {
  const { toast } = useToast()
  const [pin, setPin] = useState(() => String(Math.floor(100000 + Math.random() * 900000)))
  const [busy, setBusy] = useState(false)
  const [done, setDone] = useState(false)
  const message = `Hitech Services – HT Jobs app\n\n1. Open this link: ${appUrl()}\n   Android: open in Chrome (WhatsApp ⋮ → Open in Chrome)\n   iPhone: open in Safari\n2. Tap "Install app on this phone" and follow the steps\n3. Login\n   Mobile: ${tech.mobile}\n   PIN: ${pin}\n\nYour assigned jobs will appear there. Mark each job Completed with the amount collected.`
  const save = async (e) => {
    e.preventDefault()
    if (pin.length < 6) return toast('PIN must be at least 6 characters', 'error')
    setBusy(true)
    try { await adminAction('set_tech_login', { technician_id: tech.id, password: pin }); await resolvePinResets(tech.id).catch(() => {}); setDone(true); onSaved() }
    catch (err) { toast(err.message, 'error') } finally { setBusy(false) }
  }
  return (
    <Modal title={tech.user_id ? 'Reset app PIN' : 'Enable app login'} subtitle={tech.name} onClose={onClose}>
      {!tech.mobile ? <p className="text-sm text-red-600">Add a 10-digit mobile number to this technician first (Edit).</p> : !done ? (
        <form onSubmit={save} className="space-y-4">
          <Field label="Login mobile"><input className="input bg-slate-50" value={tech.mobile} disabled /></Field>
          <Field label="PIN / password" hint="6–8 digits (easy to type on the phone keypad).">
            <div className="flex gap-2">
              <input className="input font-mono tracking-widest" value={pin} onChange={(e) => setPin(e.target.value.replace(/\D/g, '').slice(0, 8))} />
              <button type="button" className="btn-secondary text-xs" onClick={() => setPin(String(Math.floor(100000 + Math.random() * 900000)))}>New</button>
            </div>
          </Field>
          <div className="flex justify-end gap-2">
            <button type="button" onClick={onClose} className="btn-secondary text-xs">Cancel</button>
            <button disabled={busy} className="btn-primary text-xs"><KeyRound size={13} /> {busy ? 'Saving…' : 'Save login'}</button>
          </div>
        </form>
      ) : (
        <div className="space-y-4">
          <div className="p-3 rounded-xl bg-emerald-50 border border-emerald-200 text-sm text-emerald-800">Login ready. Send these details to {techLabel(tech)}:</div>
          <pre className="text-xs bg-slate-50 border border-slate-200 rounded-xl p-3 whitespace-pre-wrap font-sans">{message}</pre>
          <div className="flex gap-2 justify-end">
            <button className="btn-secondary text-xs" onClick={() => { navigator.clipboard?.writeText(message); toast('Copied', 'success') }}><Copy size={13} /> Copy</button>
            <a className="btn-primary text-xs bg-emerald-600 hover:bg-emerald-700" href={waUrl(tech.mobile, message)} target="_blank" rel="noreferrer"><MessageCircle size={13} /> Send on WhatsApp</a>
          </div>
        </div>
      )}
    </Modal>
  )
}

function TechProfile({ tech, stat, onClose, onEdit, onLogin, refresh }) {
  const { data: tdata } = useTariffs()
  const { isAdmin } = useAuth()
  const { toast } = useToast()
  const navigate = useNavigate()
  const [busy, setBusy] = useState(false)
  const { data: monthly } = useQuery({ queryKey: ['tech-stats', 'monthly', tech.id], queryFn: () => rpc('technician_monthly', { p_tech: tech.id }) })
  const ls = loginState(tech)

  const setLoginActive = async (active) => {
    setBusy(true)
    try { await adminAction('set_active', { user_id: tech.user_id, active }); toast(active ? 'App login enabled' : 'App login disabled', 'success'); refresh() }
    catch (e) { toast(e.message, 'error') } finally { setBusy(false) }
  }
  const setTechActive = async (active) => {
    if (!active && !confirm(`Deactivate ${tech.name}? They will be hidden from assignment and their app login will be disabled.`)) return
    setBusy(true)
    try {
      const { error } = await supabase.from('technicians').update({ is_active: active }).eq('id', tech.id)
      if (error) throw error
      if (!active && ls === 'on') await adminAction('set_active', { user_id: tech.user_id, active: false })
      toast(active ? 'Technician activated' : 'Technician deactivated', 'success'); refresh()
    } catch (e) { toast(errMsg(e), 'error') } finally { setBusy(false) }
  }

  const rate = stat?.total > 0 ? Math.round((stat.completed / stat.total) * 100) : 0
  return (
    <div className="fixed inset-0 bg-ink-950/40 backdrop-blur-md z-40 animate-fade-in" onClick={onClose}>
      <div className="fixed right-0 top-0 h-full w-full max-w-lg bg-white shadow-[0_0_80px_-10px_rgba(11,17,34,.5)] z-50 flex flex-col overflow-y-auto drawer-in" onClick={(e) => e.stopPropagation()}>
        <div className="p-6 border-b border-slate-100 flex items-start gap-4">
          <div className="w-14 h-14 rounded-2xl bg-gradient-to-br from-brand-600 to-sky-500 flex items-center justify-center text-white font-heading font-extrabold text-xl flex-shrink-0 shadow-glow">{tech.name[0]}</div>
          <div className="flex-1 min-w-0">
            <h2 className="text-base font-bold text-slate-900">{tech.name}</h2>
            {tech.tech_code && <p className="text-xs font-mono font-semibold text-brand-700 flex items-center gap-1 mt-0.5"><BadgeCheck size={12} /> ID {tech.tech_code}</p>}
            {tech.mobile && <p className="text-sm text-slate-500 flex items-center gap-1 mt-0.5"><Phone size={12} /> {tech.mobile}</p>}
            {(tech.city || tech.district) && <p className="text-xs text-slate-400 flex items-center gap-1 mt-0.5"><MapPin size={11} /> {[tech.city, tech.district, tech.pincode].filter(Boolean).join(', ')}</p>}
            {tdata?.ready && <p className="text-xs font-semibold text-violet-700 flex items-center gap-1 mt-1"><Layers size={11} /> {tariffName(tdata, tech.tariff_id) || 'No tariff (default by pin code)'}</p>}
          </div>
          <button onClick={onClose} className="p-1.5 rounded-lg hover:bg-slate-100 text-slate-400"><X size={16} /></button>
        </div>

        <div className="p-6 border-b border-slate-100 space-y-3">
          <div className="flex items-center justify-between">
            <p className="text-xs font-bold text-slate-400 uppercase tracking-wider flex items-center gap-1.5"><Smartphone size={13} /> HT Jobs app login</p>
            <span className={`text-[11px] px-2 py-0.5 rounded-full font-semibold ${ls === 'on' ? 'bg-emerald-100 text-emerald-700' : ls === 'disabled' ? 'bg-red-100 text-red-600' : 'bg-slate-100 text-slate-500'}`}>
              {ls === 'on' ? 'Active' : ls === 'disabled' ? 'Disabled' : 'Not set up'}
            </span>
          </div>
          {isAdmin ? (
            <div className="flex flex-wrap gap-2">
              <button onClick={onLogin} disabled={busy || !tech.is_active} className="btn-primary text-xs"><KeyRound size={13} /> {ls === 'off' ? 'Enable app login' : 'Reset PIN & share'}</button>
              {ls === 'on' && <button onClick={() => setLoginActive(false)} disabled={busy} className="btn-danger text-xs"><Ban size={13} /> Disable login</button>}
              {ls === 'disabled' && tech.is_active && <button onClick={() => setLoginActive(true)} disabled={busy} className="btn-secondary text-xs">Re-enable login</button>}
            </div>
          ) : <p className="text-xs text-slate-400">Only an admin can set up app logins.</p>}
          {ls !== 'off' && <p className="text-[11px] text-slate-400">Logs in at <b>{appUrl()}</b> with mobile <b>{tech.mobile}</b></p>}
        </div>

        <div className="p-6 border-b border-slate-100">
          <p className="text-xs font-bold text-slate-400 uppercase tracking-wider mb-3">All-time performance</p>
          <div className="grid grid-cols-4 gap-2">
            {[['Total', stat?.total, 'bg-slate-100 text-slate-700'], ['Done', stat?.completed, 'bg-emerald-100 text-emerald-700'],
              ['Pending', stat?.pending, 'bg-amber-100 text-amber-700'], ['Rate', `${rate}%`, 'bg-brand-100 text-brand-700']].map(([l, v, c]) => (
              <div key={l} className={`rounded-xl p-3 text-center ${c}`}><div className="text-lg font-bold">{v ?? 0}</div><div className="text-[10px] font-semibold uppercase opacity-70">{l}</div></div>
            ))}
          </div>
          <p className="text-xs text-slate-500 mt-3">Collected: <b>{fmtMoney(stat?.amount)}</b> · Today: <b>{stat?.done_today ?? 0}</b> done, <b>{fmtMoney(stat?.amount_today)}</b></p>
          {monthly?.length > 0 && (
            <div className="mt-4">
              <ResponsiveContainer width="100%" height={140}>
                <BarChart data={monthly} barSize={10}>
                  <CartesianGrid strokeDasharray="3 3" stroke="#f1f5f9" vertical={false} />
                  <XAxis dataKey="label" tick={{ fontSize: 10, fill: '#94a3b8' }} axisLine={false} tickLine={false} />
                  <YAxis allowDecimals={false} tick={{ fontSize: 10, fill: '#94a3b8' }} axisLine={false} tickLine={false} />
                  <Tooltip contentStyle={{ borderRadius: 8, fontSize: 11 }} />
                  <Bar dataKey="completed" name="Completed" fill="#10b981" radius={[3, 3, 0, 0]} />
                  <Bar dataKey="pending" name="Pending" fill="#f59e0b" radius={[3, 3, 0, 0]} />
                  <Bar dataKey="rejected" name="Rejected" fill="#ef4444" radius={[3, 3, 0, 0]} />
                </BarChart>
              </ResponsiveContainer>
            </div>
          )}
        </div>

        <div className="p-6 flex flex-wrap gap-2">
          <button onClick={() => navigate(`/orders?tech=${tech.id}`)} className="btn-secondary text-xs"><ClipboardList size={13} /> View jobs</button>
          <button onClick={onEdit} className="btn-secondary text-xs"><Pencil size={13} /> Edit details</button>
          {isAdmin && (tech.is_active
            ? <button onClick={() => setTechActive(false)} disabled={busy} className="btn-danger text-xs"><Power size={13} /> Deactivate</button>
            : <button onClick={() => setTechActive(true)} disabled={busy} className="btn-secondary text-xs"><Power size={13} /> Activate</button>)}
        </div>
      </div>
    </div>
  )
}

export default function TechniciansPage() {
  const qc = useQueryClient()
  const { toast } = useToast()
  const { isAdmin } = useAuth()
  const fileRef = useRef(null)
  const { data: techs = [], isLoading } = useTechnicians()
  const { data: stats = {} } = useTechStats()
  const { data: tdata } = useTariffs()
  const tariffs = tdata?.ready ? tdata.tariffs : []
  const [search, setSearch] = useState('')
  const [view, setView] = useState('active')   // active | working | noapp | inactive
  const [shown, setShown] = useState(24)
  const [profileId, setProfileId] = useState(null)
  const [financeTech, setFinanceTech] = useState(null)   // ₹ Finance popup (admin)
  const [selected, setSelected] = useState(() => new Set())   // admin: technicians ticked for Delete
  const askPassword = usePasswordConfirm()
  const [form, setForm] = useState(null) // null | 'new' | tech
  const [loginFor, setLoginFor] = useState(null)
  const [busy, setBusy] = useState(false)

  const { data: pinResets = [] } = usePinResets(isAdmin)
  const refresh = () => { qc.invalidateQueries({ queryKey: ['technicians'] }); qc.invalidateQueries({ queryKey: ['tech-stats'] }); qc.invalidateQueries({ queryKey: ['pin-resets'] }) }
  const dismissReset = async (techId) => { await resolvePinResets(techId, 'CANCELLED').catch(() => {}); refresh() }
  const ago = (t) => { const m = Math.max(1, Math.round((Date.now() - new Date(t).getTime()) / 60000)); return m < 60 ? `${m} min ago` : m < 1440 ? `${Math.round(m / 60)} h ago` : `${Math.round(m / 1440)} d ago` }
  const q = search.toLowerCase()
  const online = useOnlineTechs()
  const st = (t) => techStatus(t, online)
  const working = (t) => Number(stats[t.id]?.pending || 0) > 0 || Number(stats[t.id]?.done_today || 0) > 0
  const VIEWS = [
    ['active', 'Active', (t) => t.is_active],
    ['online', 'Online now', (t) => t.is_active && st(t) === 'online'],
    ['working', 'Working today', (t) => t.is_active && working(t)],
    ['noapp', 'App not set up', (t) => t.is_active && loginState(t) !== 'on'],
    ['inactive', 'Inactive', (t) => !t.is_active],
  ]
  const inView = VIEWS.find((v) => v[0] === view)[2]
  const list = techs.filter((t) => inView(t) &&
    (!q || t.name.toLowerCase().includes(q) || t.tech_code?.toLowerCase().includes(q) || t.city?.toLowerCase().includes(q) || t.district?.toLowerCase().includes(q) || t.mobile?.includes(q)))
  const visible = list.slice(0, shown)
  const toggle = (id) => setSelected((s) => { const n = new Set(s); n.has(id) ? n.delete(id) : n.add(id); return n })
  const allOn = list.length > 0 && list.every((t) => selected.has(t.id))
  const deleteSelected = async () => {
    const ids = [...selected], names = techs.filter((t) => selected.has(t.id)).map((t) => t.name)
    if (!ids.length) return
    const ok = await askPassword({
      title: `Delete ${ids.length} technician${ids.length > 1 ? 's' : ''}?`,
      message: `${names.slice(0, 5).join(', ')}${names.length > 5 ? ` and ${names.length - 5} more` : ''}\n\nThey will be removed from Technicians and Technician Payout, their HT Jobs login is switched off, and their Pending / Rescheduled jobs become Unassigned. Old completed jobs keep their name.`,
    })
    if (!ok) return
    setBusy(true)
    try {
      const n = await rpc('delete_technicians', { p_ids: ids })
      toast(`${n} technician${n === 1 ? '' : 's'} deleted`, 'success')
      setSelected(new Set()); refresh(); qc.invalidateQueries({ queryKey: ['orders'] }); qc.invalidateQueries({ queryKey: ['payout'] })
    } catch (e) {
      toast(/delete_technicians|schema cache|Could not find the function/i.test(e?.message || '') ? 'Run update-2026-11-delete-technicians.sql in Supabase first' : errMsg(e), 'error')
    } finally { setBusy(false) }
  }
  const profileTech = techs.find((t) => t.id === profileId)

  const importFile = async (e) => {
    const file = e.target.files?.[0]; e.target.value = ''
    if (!file) return
    setBusy(true)
    try {
      const rows = await readSheetRows(file)
      let added = 0, skipped = 0, tariffSet = 0
      const badTariff = new Set()
      const norm = (v) => String(v || '').trim().toLowerCase()
      for (const r of rows) {
        const get = (k) => String(r[k] ?? r[k.toLowerCase()] ?? r[k.charAt(0) + k.slice(1).toLowerCase()] ?? '').trim()
        const name = get('NAME'); if (!name) continue
        const mobile = get('MOBILE').replace(/\D/g, '').slice(-10) || null
        const code = get('ID').toUpperCase().replace(/\s+/g, '')
        // TARIFF column: "Tariff 1" / "1"; blank = no tariff; unknown name = left unchanged
        const tCell = get('TARIFF')
        const tariff_id = tariffs.length ? tariffFromCell(tariffs, tCell) : undefined
        if (tCell && tariffs.length && !tariff_id) badTariff.add(tCell)
        const { error } = await supabase.from('technicians').insert({
          ...(code ? { tech_code: code } : {}), name, mobile: mobile && /^[6-9]\d{9}$/.test(mobile) ? mobile : null,
          city: get('CITY') || null, district: get('DISTRICT') || null, pincode: get('PINCODE') || null, state: get('STATE') || 'Tamil Nadu',
          ...(tariff_id ? { tariff_id } : {}),
        })
        if (!error) { added++; continue }
        // already exists → only set his tariff (match by ID, then mobile, then name)
        const ex = error.code === '23505' && tariff_id && techs.find((t) =>
          (code && t.tech_code === code) || (mobile && t.mobile === mobile) || norm(t.name) === norm(name))
        if (ex) {
          if (ex.tariff_id !== tariff_id) {
            const { error: e2 } = await supabase.from('technicians').update({ tariff_id }).eq('id', ex.id)
            if (!e2) { tariffSet++; continue }
          } else continue
        }
        skipped++
      }
      toast(`Import done: ${added} added${tariffSet ? `, ${tariffSet} tariff updated` : ''}, ${skipped} skipped (already exist or invalid)`, 'success', 6000)
      if (badTariff.size) toast(`Unknown tariff: ${[...badTariff].slice(0, 5).join(', ')} — use a name from Rate Config`, 'error', 8000)
      refresh(); qc.invalidateQueries({ queryKey: ['tariffs'] })
    } catch (err) { toast(errMsg(err), 'error') } finally { setBusy(false) }
  }
  // template: TARIFF column is a dropdown of the current tariffs
  const downloadTemplate = () => {
    const example = { ID: '', NAME: 'Abinesh', MOBILE: '9841100001', CITY: 'Kanchipuram', DISTRICT: 'Kanchipuram', PINCODE: '631502', STATE: 'Tamil Nadu' }
    if (!tariffs.length) return downloadXlsx('technicians-template.xlsx', [{ name: 'Technicians', rows: [example] }])
    downloadTemplateWithDropdowns('technicians-template.xlsx', 'Technicians', [{ ...example, TARIFF: tariffs[0].name }],
      { TARIFF: tariffs.map((t) => t.name) }, [10, 18, 14, 16, 16, 10, 14, 16])
      .catch((e) => toast(errMsg(e), 'error'))
  }

  const exportAll = () => downloadXlsx(`technicians-${todayIST()}.xlsx`, [{ name: 'Technicians', rows: techs.map((t) => {
    const s = stats[t.id] || {}
    return { 'Technician ID': t.tech_code || '', Name: t.name, Mobile: t.mobile || '', City: t.city || '', District: t.district || '', Pincode: t.pincode || '',
      ...(tdata?.ready ? { Tariff: tariffName(tdata, t.tariff_id) || 'No tariff' } : {}),
      Status: t.is_active ? 'Active' : 'Inactive', 'App Login': { on: 'Active', off: 'Not set up', disabled: 'Disabled' }[loginState(t)],
      'Total Orders': Number(s.total || 0), Completed: Number(s.completed || 0), Pending: Number(s.pending || 0), Rejected: Number(s.rejected || 0),
      'Amount Collected': Number(s.amount || 0) }
  }) }])

  return (
    <div className="space-y-4">
      {financeTech && <TechFinanceModal tech={financeTech} onClose={() => setFinanceTech(null)} />}
      {profileTech && <TechProfile tech={profileTech} stat={stats[profileTech.id]} onClose={() => setProfileId(null)}
        onEdit={() => setForm(profileTech)} onLogin={() => setLoginFor(profileTech)} refresh={refresh} />}
      {form && <TechForm tech={form === 'new' ? null : form} onClose={() => setForm(null)} onSaved={refresh} />}
      {loginFor && <LoginModal tech={techs.find((t) => t.id === loginFor.id) || loginFor} onClose={() => setLoginFor(null)} onSaved={refresh} />}
      <input ref={fileRef} type="file" accept=".xlsx,.xls,.csv" className="hidden" onChange={importFile} />

      <div className="flex flex-col sm:flex-row sm:items-center justify-between gap-3">
        <div>
          <h1 className="text-2xl font-heading font-extrabold text-slate-900">Technicians</h1>
          <p className="text-sm text-slate-500 mt-0.5">{techs.filter((t) => t.is_active).length} active · {techs.filter((t) => loginState(t) === 'on').length} using the app</p>
        </div>
        <div className="flex gap-2 flex-wrap">
          <button onClick={downloadTemplate} title={tariffs.length ? 'TARIFF column has a dropdown of your tariffs' : undefined} className="btn-secondary text-xs"><Download size={13} /> Template</button>
          <button onClick={() => fileRef.current?.click()} disabled={busy} className="btn-secondary text-xs"><Upload size={13} /> {busy ? 'Importing…' : 'Import'}</button>
          {isAdmin && <button onClick={exportAll} className="btn-secondary text-xs"><Download size={13} /> Export</button>}
          <button onClick={() => setForm('new')} className="btn-primary text-xs"><Plus size={13} /> Add Technician</button>
        </div>
      </div>

      <div className="grid grid-cols-2 sm:grid-cols-5 gap-2">
        {[['online', 'Online now'], ['loggedin', 'Logged in'], ['loggedout', 'Logged out'], ['noapp', 'App not set up'], ['blocked', 'Blocked']].map(([k, l]) => {
          const n = techs.filter((t) => t.is_active && st(t) === k).length
          return (
            <div key={k} className="card px-4 py-3 flex items-center gap-3">
              <span className={`w-2.5 h-2.5 rounded-full ${STATUS_META[k].dot} ${k === 'online' && n ? 'animate-pulse-dot' : ''}`} />
              <div><p className="text-xl font-heading font-extrabold text-slate-900 leading-none tabular-nums">{n}</p><p className="text-[11px] text-slate-500 mt-1">{l}</p></div>
            </div>)
        })}
      </div>

      {isAdmin && pinResets.length > 0 && (
        <div className="card p-4 border-amber-300/70 bg-amber-50/80">
          <p className="text-sm font-heading font-bold text-amber-900 flex items-center gap-2 mb-3"><KeyRound size={16} /> Forgot PIN requests ({pinResets.length})</p>
          <div className="space-y-2">
            {pinResets.map((r) => {
              const t = techs.find((x) => x.id === r.technician_id)
              return (
                <div key={r.id} className="flex flex-wrap items-center gap-3 bg-white rounded-xl border border-amber-200/70 px-3 py-2.5">
                  <div className="flex-1 min-w-0">
                    <p className="text-sm font-semibold text-slate-900 truncate">{t ? techLabel(t) : 'Technician'} <span className="font-normal text-slate-500">· {r.mobile}</span></p>
                    <p className="text-[11px] text-slate-500">Asked {ago(r.created_at)}</p>
                  </div>
                  {t && <button onClick={() => setLoginFor(t)} className="btn-primary text-xs py-1.5"><KeyRound size={13} /> Reset PIN & send</button>}
                  <button onClick={() => dismissReset(r.technician_id)} className="btn-secondary text-xs py-1.5">Dismiss</button>
                </div>
              )
            })}
          </div>
        </div>
      )}

      <div className="flex gap-3 items-center flex-wrap">
        <div className="relative flex-1 min-w-52">
          <Search size={14} className="absolute left-3 top-1/2 -translate-y-1/2 text-slate-400" />
          <input className="input pl-9 py-2" placeholder="Search ID, name, city or mobile…" value={search} onChange={(e) => { setSearch(e.target.value); setShown(24) }} />
        </div>
        {isAdmin && list.length > 0 && (
          <label className="flex items-center gap-2 text-xs font-semibold text-slate-600 cursor-pointer select-none px-2">
            <input type="checkbox" className="w-4 h-4 accent-brand-600" checked={allOn}
              onChange={() => setSelected(allOn ? new Set() : new Set(list.map((t) => t.id)))} /> Select all ({list.length})
          </label>
        )}
        <div className="flex gap-1 flex-wrap">
          {VIEWS.map(([k, l, fn]) => (
            <button key={k} onClick={() => { setView(k); setShown(24) }} className={`chip ${view === k ? 'chip-on' : 'chip-off'}`}>
              {l} <span className="opacity-70">{techs.filter(fn).length}</span>
            </button>
          ))}
        </div>
      </div>

      {isAdmin && selected.size > 0 && (
        <div className="card p-3 bg-red-50/60 border-red-200 flex flex-wrap items-center gap-3">
          <span className="text-sm font-semibold text-red-700">{selected.size} technician{selected.size > 1 ? 's' : ''} selected</span>
          <button disabled={busy} onClick={deleteSelected} className="btn-danger text-xs py-1.5"><Trash2 size={12} /> Delete</button>
          <button onClick={() => setSelected(new Set())} className="btn-secondary text-xs py-1.5 ml-auto"><X size={13} /></button>
        </div>
      )}

      {isLoading ? (
        <div className="grid grid-cols-1 sm:grid-cols-2 lg:grid-cols-3 gap-4">{Array.from({ length: 6 }).map((_, i) => <div key={i} className="card p-5 h-36 animate-pulse bg-slate-50" />)}</div>
      ) : (
        <div className="stagger grid grid-cols-1 sm:grid-cols-2 xl:grid-cols-3 gap-4">
          {visible.map((t) => {
            const s = stats[t.id] || {}
            const ls = loginState(t)
            const rate = s.total > 0 ? Math.round((s.completed / s.total) * 100) : 0
            return (
              <div key={t.id} onClick={() => setProfileId(t.id)} className={`card p-5 cursor-pointer hover:shadow-md transition-all ${!t.is_active ? 'opacity-60' : ''} ${selected.has(t.id) ? 'ring-2 ring-red-400' : ''}`}>
                <div className="flex items-start justify-between mb-3 gap-2">
                  <div className="flex items-center gap-3 min-w-0">
                    {isAdmin && <input type="checkbox" aria-label={`Select ${t.name}`} className="w-4 h-4 accent-red-600 flex-shrink-0 cursor-pointer" checked={selected.has(t.id)}
                      onClick={(e) => e.stopPropagation()} onChange={() => toggle(t.id)} />}
                    <div className="w-11 h-11 rounded-2xl bg-gradient-to-br from-brand-600 to-sky-500 flex items-center justify-center text-white font-heading font-extrabold flex-shrink-0 shadow-[inset_0_1px_0_rgba(255,255,255,.3),0_8px_16px_-8px_rgba(53,73,232,.7)]">{t.name[0]}</div>
                    <div className="min-w-0">
                      <p className="font-semibold text-sm text-slate-900 truncate">{t.name}{t.tech_code && <span className="ml-1.5 text-[10px] font-mono font-semibold text-brand-700 bg-brand-50 px-1.5 py-0.5 rounded">{t.tech_code}</span>}</p>
                      <p className="text-xs text-slate-400 flex items-center gap-1">{t.mobile ? <><Phone size={10} />{t.mobile}</> : <span className="text-amber-600">No mobile</span>}</p>
                    </div>
                  </div>
                  <div className="flex items-start gap-1.5 flex-shrink-0">
                  {isAdmin && <button onClick={(e) => { e.stopPropagation(); setFinanceTech(t) }} title="Finance: petrol allowance / salary advance"
                    className="w-7 h-7 rounded-lg bg-emerald-50 text-emerald-700 ring-1 ring-inset ring-emerald-600/20 hover:bg-emerald-100 flex items-center justify-center"><IndianRupee size={14} /></button>}
                  {(() => { const k = st(t), m = STATUS_META[k]; return (
                    <span title={`Last login ${ago(t.last_login_at)} · last seen ${ago(t.last_seen_at)}`} className={`text-[10px] px-2 py-0.5 rounded-full font-semibold flex flex-col items-end flex-shrink-0 ring-1 ring-inset ${m.chip}`}>
                      <span className="flex items-center gap-1"><span className={`w-1.5 h-1.5 rounded-full ${m.dot} ${k === 'online' ? 'animate-pulse-dot' : ''}`} />{m.label}</span>
                    </span>) })()}
                  </div>
                </div>
                {t.city && <p className="text-xs text-slate-400 flex items-center gap-1 mb-1"><MapPin size={10} />{[t.city, t.district].filter(Boolean).join(', ')}</p>}
                {tdata?.ready && <p className={`text-[11px] font-semibold flex items-center gap-1 mb-1 ${t.tariff_id ? 'text-violet-700' : 'text-slate-400'}`}><Layers size={10} />{tariffName(tdata, t.tariff_id) || 'No tariff'}</p>}
                {t.user_id && <p className="text-[11px] text-slate-400 mb-3">{st(t) === 'online' ? 'Using HT Jobs now' : st(t) === 'loggedin' ? `Logged in · last seen ${ago(t.last_seen_at)}` : t.last_logout_at ? `Logged out ${ago(t.last_logout_at)}` : 'Not logged in yet'}</p>}
                <div className="grid grid-cols-4 gap-2 mb-3 text-center">
                  {[['Pending', s.pending, 'text-amber-600'], ['Done', s.completed, 'text-emerald-600'], ['Today', s.done_today, 'text-brand-600'], ['Total', s.total, 'text-slate-600']].map(([l, v, c]) => (
                    <div key={l} className="bg-slate-50 rounded-lg p-2"><div className={`text-sm font-bold ${c}`}>{v || 0}</div><div className="text-[9px] text-slate-400 uppercase">{l}</div></div>
                  ))}
                </div>
                <div className="flex justify-between text-[10px] text-slate-400 mb-1"><span>Completion</span><span className="font-semibold">{rate}%</span></div>
                <div className="h-2 bg-slate-100 rounded-full overflow-hidden">
                  <div className="h-full rounded-full transition-[width] duration-700" style={{ width: `${rate}%`, background: rate >= 80 ? 'linear-gradient(90deg,#34d399,#059669)' : rate >= 50 ? 'linear-gradient(90deg,#fbbf24,#f97316)' : 'linear-gradient(90deg,#fb7185,#dc2626)' }} />
                </div>
              </div>
            )
          })}
          {list.length === 0 && <div className="col-span-full card p-12 text-center text-slate-400 text-sm">No technicians found</div>}
          {list.length > shown && (
            <button onClick={() => setShown((n) => n + 48)} className="col-span-full btn-secondary justify-center py-3">
              Showing {shown} of {list.length} · Show more
            </button>
          )}
        </div>
      )}
    </div>
  )
}
