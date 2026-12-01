import { useMemo, useState } from 'react'
import { useQuery, useQueryClient } from '@tanstack/react-query'
import { Plus, Trash2, IndianRupee, RefreshCw, AlertTriangle, Search, Wrench, Hammer, Layers, Pencil, Users, Copy } from 'lucide-react'
import { supabase, rpc, errMsg } from '../lib/supabase'
import { todayIST, fmtMoney } from '../lib/format'
import { useToast } from '../context/ToastContext'
import { useAuth } from '../context/AuthContext'
import { usePasswordConfirm } from '../components/PasswordConfirm'
import Modal, { Field } from '../components/Modal'
import { useTechnicians } from '../hooks/useData'
import { useTariffs, TARIFF_SQL, DEFAULT_LABEL } from '../lib/tariffs'

const key = (s) => String(s || '').trim().toLowerCase()
const KINDS = [
  ['INSTALLATION', 'Installation rates', 'Jobs on Installation Orders', Wrench],
  ['REPAIR', 'Repair rates', 'Jobs on the Repairs screen', Hammer],
]
const kindOf = (r) => r.kind || 'INSTALLATION'
// one-click items for a new setup
const QUICK = {
  INSTALLATION: ['AC', 'Fridge', 'Washing Machine', 'TV 32 inch', 'TV 43 inch', 'TV 50 inch', 'TV 55 inch', 'TV 65 inch'],
  REPAIR: ['AC repair', 'Fridge repair', 'Washing Machine repair', 'TV repair'],
}

/** Add / edit a tariff: name, "default" (technicians without a tariff), copy rates from another tariff */
function TariffModal({ tariff, tariffs, techCount, onClose, onSaved }) {
  const { toast } = useToast()
  const { user } = useAuth()
  const askPassword = usePasswordConfirm()
  const [name, setName] = useState(tariff?.name || `Tariff ${tariffs.length + 1}`)
  const [def, setDef] = useState(tariff?.default_region || '')
  const [copyFrom, setCopyFrom] = useState(tariffs[0]?.id || '')
  const [busy, setBusy] = useState(false)

  const save = async (e) => {
    e.preventDefault()
    const n = name.trim()
    if (!n) return toast('Type a tariff name', 'error')
    setBusy(true)
    try {
      // only one tariff can be the Chennai / Outside default — free it first
      if (def) {
        const other = tariffs.find((t) => t.default_region === def && t.id !== tariff?.id)
        if (other) { const { error } = await supabase.from('tariffs').update({ default_region: null }).eq('id', other.id); if (error) throw error }
      }
      let id = tariff?.id
      if (tariff) {
        const { error } = await supabase.from('tariffs').update({ name: n, default_region: def || null }).eq('id', id)
        if (error) throw error
      } else {
        const sort = Math.max(0, ...tariffs.map((t) => t.sort || 0)) + 1
        const { data, error } = await supabase.from('tariffs').insert({ name: n, default_region: def || null, sort, created_by: user.id }).select().single()
        if (error) throw error
        id = data.id
        if (copyFrom) {
          const { data: src, error: e2 } = await supabase.from('tariff_rates').select('rate_id, rate').eq('tariff_id', copyFrom)
          if (e2) throw e2
          if (src.length) {
            const { error: e3 } = await supabase.from('tariff_rates').insert(src.map((r) => ({ tariff_id: id, rate_id: r.rate_id, rate: r.rate, updated_by: user.id })))
            if (e3) throw e3
          }
        }
      }
      toast(tariff ? 'Tariff saved' : `${n} added — now type its rates`, 'success')
      onSaved(); onClose()
    } catch (err) {
      toast(err?.code === '23505' ? 'A tariff with this name already exists' : errMsg(err), 'error')
    } finally { setBusy(false) }
  }
  const remove = async () => {
    const msg = techCount
      ? `${techCount} technician${techCount === 1 ? ' is' : 's are'} on ${tariff.name}. They will have no tariff and get the default rate by pin code. Jobs already completed keep their saved rate.`
      : `${tariff.name} and its rates will be deleted. Jobs already completed keep their saved rate.`
    if (!(await askPassword({ title: `Delete ${tariff.name}?`, message: msg }))) return
    const { error } = await supabase.from('tariffs').delete().eq('id', tariff.id)
    if (error) return toast(errMsg(error), 'error')
    toast(`${tariff.name} deleted`, 'success'); onSaved(); onClose()
  }
  return (
    <Modal title={tariff ? `Edit ${tariff.name}` : 'Add tariff'} subtitle="Each technician is put on one tariff; his jobs earn that tariff's rates" onClose={onClose}>
      <form onSubmit={save} className="space-y-3">
        <Field label="Tariff name *"><input className="input" value={name} onChange={(e) => setName(e.target.value)} autoFocus maxLength={40} /></Field>
        <Field label="Technicians without a tariff" hint="They get the rate of the tariff marked as default for the order's pin code (600xxx = Chennai). Leave as “Not a default” if not needed.">
          <select className="input" value={def} onChange={(e) => setDef(e.target.value)}>
            <option value="">Not a default</option>
            <option value="CHENNAI">{DEFAULT_LABEL.CHENNAI}</option>
            <option value="OUTSIDE">{DEFAULT_LABEL.OUTSIDE}</option>
          </select>
        </Field>
        {!tariff && tariffs.length > 0 && (
          <Field label="Start with rates from" hint="Copies every rate, then change only what is different">
            <select className="input" value={copyFrom} onChange={(e) => setCopyFrom(e.target.value)}>
              <option value="">Empty — I will type all rates</option>
              {tariffs.map((t) => <option key={t.id} value={t.id}>{t.name}</option>)}
            </select>
          </Field>
        )}
        <div className="flex items-center gap-2 pt-2">
          {tariff && <button type="button" onClick={remove} className="btn-secondary text-xs text-red-600 hover:bg-red-50"><Trash2 size={13} /> Delete</button>}
          <div className="flex-1" />
          <button type="button" onClick={onClose} className="btn-secondary text-xs">Cancel</button>
          <button disabled={busy} className="btn-primary text-xs">{busy ? 'Saving…' : tariff ? 'Save' : 'Add tariff'}</button>
        </div>
      </form>
    </Modal>
  )
}

/** Rate config: items (AC, Fridge, TV 43 inch …) × tariffs (Tariff 1, Tariff 2 …) */
export default function RatesPage() {
  const qc = useQueryClient()
  const { toast } = useToast()
  const { user } = useAuth()
  const askPassword = usePasswordConfirm()
  const [kind, setKind] = useState('INSTALLATION')
  const [q, setQ] = useState('')
  const [newItem, setNewItem] = useState('')
  const [busy, setBusy] = useState(false)
  const [editTariff, setEditTariff] = useState(null)   // tariff | 'new'

  const { data: allRates = [], isLoading, error } = useQuery({
    queryKey: ['service-rates'],
    queryFn: async () => {
      const { data, error } = await supabase.from('service_rates').select('*').order('service')
      if (error) throw error
      return data
    },
  })
  const { data: tdata, isLoading: tLoading } = useTariffs()
  const { data: techs = [] } = useTechnicians()
  const tariffs = tdata?.tariffs || []
  const techCount = useMemo(() => {
    const m = new Map(); for (const t of techs) if (t.tariff_id) m.set(t.tariff_id, (m.get(t.tariff_id) || 0) + 1)
    return m
  }, [techs])
  const noTariff = techs.filter((t) => !t.tariff_id).length
  const rateOf = useMemo(() => new Map((tdata?.rates || []).map((r) => [`${r.tariff_id}|${r.rate_id}`, r.rate])), [tdata])

  // Services that appear in orders, to spot ones without a rate
  const { data: orderServices = [] } = useQuery({
    queryKey: ['order-services', kind],
    staleTime: 10 * 60_000,
    queryFn: async () => {
      const q = () => supabase.from('orders').select('service').eq('is_deleted', false).not('service', 'is', null).order('created_at', { ascending: false }).limit(2000)
      let { data: rows = [], error } = await q().eq('job_type', kind)
      if (error?.code === '42703') { if (kind === 'REPAIR') return []; ({ data: rows = [], error } = await q()) }
      if (error) throw error
      const m = new Map()
      for (const r of rows) { const k = key(r.service); if (k) m.set(k, { name: r.service.trim(), n: (m.get(k)?.n || 0) + 1 }) }
      return [...m.values()].sort((a, b) => b.n - a.n)
    },
  })
  const refresh = () => {
    qc.invalidateQueries({ queryKey: ['service-rates'] }); qc.invalidateQueries({ queryKey: ['service-rates-names'] })
    qc.invalidateQueries({ queryKey: ['tariffs'] }); qc.invalidateQueries({ queryKey: ['technicians'] })
  }
  const items = allRates.filter((r) => kindOf(r) === kind)
  const K = KINDS.find((k) => k[0] === kind)
  const have = new Set(items.map((r) => key(r.service)))
  const missing = orderServices.filter((s) => !have.has(key(s.name)))
  const quick = QUICK[kind].filter((n) => !have.has(key(n)))
  const list = items.filter((r) => !q || key(r.service).includes(key(q)))
  const unset = (tid) => items.filter((r) => rateOf.get(`${tid}|${r.id}`) === undefined || rateOf.get(`${tid}|${r.id}`) === null).length

  const saveRate = async (row, t, value) => {
    const v = value === '' ? null : Math.max(0, parseFloat(value))
    if (v !== null && isNaN(v)) return toast('Enter a number', 'error')
    const cur = rateOf.get(`${t.id}|${row.id}`)
    if (v === (cur === null || cur === undefined ? null : Number(cur))) return
    const { error } = v === null
      ? await supabase.from('tariff_rates').delete().eq('tariff_id', t.id).eq('rate_id', row.id)
      : await supabase.from('tariff_rates').upsert({ tariff_id: t.id, rate_id: row.id, rate: v, updated_by: user.id, updated_at: new Date().toISOString() })
    if (error) return toast(errMsg(error), 'error')
    toast(`${row.service} · ${t.name}: ${v === null ? 'rate cleared' : fmtMoney(v)}`, 'success')
    qc.invalidateQueries({ queryKey: ['tariffs'] })
  }
  const rename = async (row, name) => {
    name = name.trim()
    if (!name || name === row.service) return
    const { error } = await supabase.from('service_rates').update({ service: name, updated_by: user.id, updated_at: new Date().toISOString() }).eq('id', row.id)
    if (error) return toast(error.code === '23505' ? `This name already exists in ${K[1]}` : errMsg(error), 'error')
    refresh()
  }
  const add = async (service) => {
    service = service.trim()
    if (!service) return toast(kind === 'REPAIR' ? 'Type the repair name' : 'Type the item name, e.g. TV 43 inch', 'error')
    const { error } = await supabase.from('service_rates').insert({ service, updated_by: user.id, ...(kind === 'REPAIR' ? { kind } : {}) })
    if (error) return toast(error.code === '23505' ? `${service} is already in ${K[1]}` : errMsg(error), 'error')
    setNewItem(''); refresh()
  }
  const remove = async (row) => {
    if (!(await askPassword({ title: `Delete ${row.service}?`, message: `${row.service} and its rate in every tariff will be removed from ${K[1]}. Past payouts keep their saved rate.` }))) return
    const { error } = await supabase.from('service_rates').delete().eq('id', row.id)
    if (error) return toast(errMsg(error), 'error')
    refresh()
  }
  const applyToCompleted = async () => {
    const from = todayIST().slice(0, 8) + '01'
    if (!confirm(`Apply the current tariff rates to jobs completed this month (from ${from})? Use this after changing rates or a technician's tariff.`)) return
    setBusy(true)
    try { const n = await rpc('apply_rates_to_completed', { p_from: from, p_to: null }); toast(`${n} completed job${n === 1 ? '' : 's'} updated`, 'success'); qc.invalidateQueries({ queryKey: ['payout'] }) }
    catch (e) { toast(errMsg(e), 'error') } finally { setBusy(false) }
  }

  if (error) {
    return (
      <div className="card p-8 text-center max-w-lg mx-auto">
        <AlertTriangle className="mx-auto text-amber-500" />
        <p className="font-semibold text-slate-800 mt-2">Rate config is not set up on the server yet</p>
        <p className="text-sm text-slate-500 mt-1">Run <b>update-2026-11-status-rates-payout.sql</b> in Supabase → SQL Editor, then reload.</p>
      </div>
    )
  }
  if (tdata && !tdata.ready) {
    return (
      <div className="card p-8 text-center max-w-lg mx-auto">
        <Layers className="mx-auto text-brand-500" />
        <p className="font-semibold text-slate-800 mt-2">Tariffs are not set up on the server yet</p>
        <p className="text-sm text-slate-500 mt-1">Run <b>{TARIFF_SQL}</b> in Supabase → SQL Editor, then reload. Your current Within Chennai rates become <b>Tariff 1</b> and Outside Chennai rates become <b>Tariff 2</b>.</p>
      </div>
    )
  }

  return (
    <div className="space-y-4">
      {editTariff && <TariffModal tariff={editTariff === 'new' ? null : editTariff} tariffs={tariffs}
        techCount={editTariff === 'new' ? 0 : techCount.get(editTariff.id) || 0} onClose={() => setEditTariff(null)} onSaved={refresh} />}

      <div className="flex flex-col sm:flex-row sm:items-center justify-between gap-3">
        <div>
          <h1 className="text-2xl font-heading font-extrabold text-slate-900">Rate Config</h1>
          <p className="text-sm text-slate-500 mt-0.5">Technician rate per job, by <b>tariff</b>. Put each technician on a tariff (Technicians → Edit, or the TARIFF column in the import sheet); his completed jobs earn that tariff's rates.</p>
        </div>
        <div className="flex gap-2 flex-wrap">
          <button onClick={() => setEditTariff('new')} className="btn-primary text-xs"><Plus size={13} /> Add tariff</button>
          <button onClick={applyToCompleted} disabled={busy} className="btn-secondary text-xs"><RefreshCw size={13} className={busy ? 'animate-spin' : ''} /> Apply rates to this month's completed jobs</button>
        </div>
      </div>

      <div className="flex gap-1 p-1 bg-slate-100 rounded-2xl w-fit">
        {KINDS.map(([k, l, hint, Icon]) => (
          <button key={k} onClick={() => { setKind(k); setQ('') }} className={`px-4 py-2 rounded-xl text-left transition ${kind === k ? 'bg-white shadow-sm text-slate-900' : 'text-slate-500 hover:text-slate-700'}`}>
            <span className="flex items-center gap-1.5 text-sm font-bold"><Icon size={15} className={kind === k ? (k === 'REPAIR' ? 'text-orange-600' : 'text-brand-600') : ''} /> {l}</span>
            <span className="block text-[10px] font-medium text-slate-400">{hint}</span>
          </button>
        ))}
      </div>

      {noTariff > 0 && tariffs.length > 0 && (
        <div className="card p-3 text-xs text-slate-600 flex items-center gap-2 flex-wrap">
          <Users size={14} className="text-slate-400" />
          <span><b>{noTariff}</b> technician{noTariff === 1 ? ' has' : 's have'} no tariff — they get
            {' '}<b>{tariffs.find((t) => t.default_region === 'CHENNAI')?.name || '—'}</b> for Chennai pin codes and
            {' '}<b>{tariffs.find((t) => t.default_region === 'OUTSIDE')?.name || '—'}</b> outside Chennai.</span>
        </div>
      )}

      <div className="card p-0 overflow-hidden">
        <div className="px-4 py-3 border-b border-slate-100 flex flex-wrap items-center gap-3">
          <p className="text-sm font-heading font-bold text-slate-800 flex-1">{kind === 'REPAIR' ? 'Repair' : 'Installation'} rates <span className="text-slate-400 font-medium">· {items.length} item{items.length === 1 ? '' : 's'} · {tariffs.length} tariff{tariffs.length === 1 ? '' : 's'}</span></p>
          <div className="relative w-full sm:w-64">
            <Search size={14} className="absolute left-3 top-1/2 -translate-y-1/2 text-slate-400" />
            <input className="input pl-9 py-2" placeholder="Search item…" value={q} onChange={(e) => setQ(e.target.value)} />
          </div>
        </div>
        <div className="overflow-x-auto">
          <table className="w-full">
            <thead>
              <tr>
                <th className="th min-w-[220px]">{kind === 'REPAIR' ? 'Repair (technician picks this on HT Jobs)' : 'Item (technician picks this on HT Jobs)'}</th>
                {tariffs.map((t) => (
                  <th key={t.id} className="th min-w-[140px]">
                    <button onClick={() => setEditTariff(t)} className="group text-left w-full" title="Rename, set default or delete">
                      <span className="flex items-center gap-1 text-slate-800 normal-case text-[13px] font-bold">{t.name} <Pencil size={11} className="text-slate-300 group-hover:text-brand-600" /></span>
                      <span className="block normal-case font-medium text-[10px] text-slate-400">
                        {techCount.get(t.id) || 0} tech{(techCount.get(t.id) || 0) === 1 ? '' : 's'}
                        {t.default_region && <span className="ml-1 px-1.5 py-0.5 rounded bg-brand-50 text-brand-700">{t.default_region === 'CHENNAI' ? 'Chennai default' : 'Outside default'}</span>}
                        {unset(t.id) > 0 && <span className="ml-1 text-amber-600">· {unset(t.id)} not set</span>}
                      </span>
                    </button>
                  </th>
                ))}
                <th className="th w-12" />
              </tr>
            </thead>
            <tbody>
              {(isLoading || tLoading) ? <tr><td colSpan={tariffs.length + 2} className="px-4 py-8 text-center text-sm text-slate-400">Loading…</td></tr>
                : list.map((r) => (
                  <tr key={r.id} className="table-row">
                    <td className="td"><input defaultValue={r.service} onBlur={(e) => rename(r, e.target.value)} className="w-full bg-transparent outline-none font-medium text-slate-800 focus:bg-white focus:ring-2 focus:ring-brand-500/20 rounded-lg px-2 py-1 -mx-2" /></td>
                    {tariffs.map((t) => {
                      const v = rateOf.get(`${t.id}|${r.id}`)
                      const empty = v === null || v === undefined
                      return (
                        <td key={t.id} className="td">
                          <div className="relative">
                            <IndianRupee size={12} className="absolute left-2.5 top-1/2 -translate-y-1/2 text-slate-400" />
                            <input key={`${r.id}-${t.id}-${v}`} type="number" min="0" step="1" defaultValue={empty ? '' : v} placeholder="Not set"
                              onBlur={(e) => saveRate(r, t, e.target.value)} onKeyDown={(e) => e.key === 'Enter' && e.currentTarget.blur()}
                              className={`w-full pl-7 pr-2 py-1.5 rounded-lg border text-sm text-right font-semibold ${empty ? 'border-amber-300 bg-amber-50 placeholder:text-amber-500' : 'border-slate-200'}`} />
                          </div>
                        </td>
                      )
                    })}
                    <td className="td w-12"><button onClick={() => remove(r)} title="Delete item" className="p-1.5 rounded-lg text-slate-300 hover:text-red-600 hover:bg-red-50"><Trash2 size={14} /></button></td>
                  </tr>
                ))}
              {!isLoading && !list.length && <tr><td colSpan={tariffs.length + 2} className="px-4 py-8 text-center text-sm text-slate-400">{items.length ? 'Nothing matches' : 'No items yet — add them below (e.g. AC, Fridge, TV 43 inch)'}</td></tr>}
              <tr className="bg-slate-50/60">
                <td className="td" colSpan={tariffs.length + 1}>
                  <div className="flex gap-2">
                    <input className="input py-2 max-w-sm" placeholder={kind === 'REPAIR' ? 'New repair, e.g. TV panel replacement' : 'New item, e.g. TV 43 inch'} value={newItem}
                      onChange={(e) => setNewItem(e.target.value)} onKeyDown={(e) => e.key === 'Enter' && add(newItem)} />
                    <button onClick={() => add(newItem)} className="btn-primary text-xs px-3 py-2"><Plus size={14} /> Add item</button>
                  </div>
                </td>
                <td className="td" />
              </tr>
            </tbody>
          </table>
        </div>
        {!tariffs.length && <p className="px-4 py-3 text-sm text-amber-800 bg-amber-50 border-t border-amber-200 flex items-center gap-2"><AlertTriangle size={14} /> No tariffs yet — click <b>Add tariff</b>.</p>}
      </div>

      {quick.length > 0 && (
        <div className="card p-4">
          <p className="text-sm font-heading font-bold text-slate-800 flex items-center gap-2"><Copy size={14} className="text-brand-600" /> Quick add</p>
          <p className="text-xs text-slate-500 mt-0.5 mb-3">Common items — click to add, then type the rate under each tariff. TV sizes are separate items, so each size can have its own rate.</p>
          <div className="flex flex-wrap gap-2">
            {quick.map((n) => <button key={n} onClick={() => add(n)} className="text-xs bg-white border border-slate-200 rounded-lg px-2.5 py-1.5 hover:border-brand-300 hover:text-brand-700"><Plus size={11} className="inline -mt-0.5" /> {n}</button>)}
          </div>
        </div>
      )}

      {missing.length > 0 && (
        <div className="card p-4 border-amber-300/70 bg-amber-50/70">
          <p className="text-sm font-heading font-bold text-amber-900 flex items-center gap-2"><AlertTriangle size={15} /> {kind === 'REPAIR' ? 'Services in your repairs' : 'Services in your orders'} that are not items yet ({missing.length})</p>
          <p className="text-xs text-amber-800/80 mt-0.5 mb-3">If the technician does not pick an item, the order's service name is used for the rate. Click to add it as an item.</p>
          <div className="flex flex-wrap gap-2">
            {missing.slice(0, 40).map((m) => (
              <button key={m.name} onClick={() => add(m.name)} className="text-xs bg-white border border-amber-200 rounded-lg px-2.5 py-1.5 hover:border-brand-300 hover:text-brand-700">
                <Plus size={11} className="inline -mt-0.5" /> {m.name} <span className="text-slate-400">· {m.n} orders</span>
              </button>
            ))}
          </div>
        </div>
      )}
    </div>
  )
}
