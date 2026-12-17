import { useState } from 'react'
import { Check, X, Fuel, Clock, History, AlertTriangle, CheckCheck } from 'lucide-react'
import { errMsg } from '../lib/supabase'
import { fmtMoney, fmtDate, fmtDateTime } from '../lib/format'
import { useToast } from '../context/ToastContext'
import Modal, { Field } from '../components/Modal'
import { usePendingFinance, useFinanceHistory, useFinanceActions, STATUS_CHIP } from '../lib/financeRequests'

const ago = (ts) => {
  const h = (Date.now() - Date.parse(ts)) / 36e5
  return h < 1 ? `${Math.max(1, Math.round(h * 60))} min ago` : h < 24 ? `${Math.round(h)} h ago` : `${Math.floor(h / 24)} day${Math.floor(h / 24) === 1 ? '' : 's'} ago`
}

/** Admin: approve / reject petrol allowance asked by office staff on orders */
export default function ApprovalsPage() {
  const { toast } = useToast()
  const { data: pending = [], isLoading } = usePendingFinance(true)
  const { data: history = [] } = useFinanceHistory(true)
  const { decide } = useFinanceActions()
  const [sel, setSel] = useState(new Set())
  const [reject, setReject] = useState(null)   // ids
  const [reason, setReason] = useState('')
  const [busy, setBusy] = useState(false)
  const all = pending.length > 0 && pending.every((r) => sel.has(r.id))
  const toggle = (id) => setSel((s) => { const n = new Set(s); n.has(id) ? n.delete(id) : n.add(id); return n })
  const total = pending.filter((r) => sel.has(r.id)).reduce((a, r) => a + Number(r.amount), 0)

  const run = async (ids, approve, why) => {
    setBusy(true)
    try {
      const n = await decide(ids, approve, why)
      toast(approve ? `${n} approved — added to the technicians' salary` : `${n} rejected`, 'success')
      setSel(new Set()); setReject(null); setReason('')
    } catch (e) { toast(errMsg(e), 'error') } finally { setBusy(false) }
  }

  return (
    <div className="space-y-4">
      {reject && (
        <Modal title={`Reject ${reject.length} request${reject.length === 1 ? '' : 's'}`} subtitle="The person who asked sees the reason on the order" onClose={() => setReject(null)}>
          <Field label="Reason *"><input className="input" value={reason} onChange={(e) => setReason(e.target.value)} placeholder="e.g. Job is inside Chennai, no petrol" autoFocus /></Field>
          <div className="flex justify-end gap-2 mt-4">
            <button onClick={() => setReject(null)} className="btn-secondary text-xs">Cancel</button>
            <button disabled={busy || !reason.trim()} onClick={() => run(reject, false, reason)} className="btn-primary text-xs" style={{ background: 'linear-gradient(135deg,#ef4444,#b91c1c)' }}><X size={13} /> Reject</button>
          </div>
        </Modal>
      )}
      <div>
        <h1 className="text-2xl font-heading font-extrabold text-slate-900 flex items-center gap-2"><Fuel size={22} className="text-sky-600" /> Approvals</h1>
        <p className="text-sm text-slate-500 mt-0.5">Petrol allowance asked by office staff on orders. Approved amounts are added to the technician's net salary (HT Jobs and Technician Payout).</p>
      </div>

      <div className="card p-0 overflow-hidden">
        <div className="px-4 py-3 border-b border-slate-100 flex flex-wrap items-center gap-2">
          <p className="font-heading font-bold text-slate-900 flex items-center gap-2 flex-1"><Clock size={16} className="text-amber-600" /> Waiting for approval <span className="text-xs px-2 py-0.5 rounded-full bg-amber-100 text-amber-800">{pending.length}</span></p>
          {sel.size > 0 && <>
            <span className="text-xs text-slate-500">{sel.size} selected · {fmtMoney(total)}</span>
            <button disabled={busy} onClick={() => run([...sel], true)} className="btn-primary text-xs"><CheckCheck size={13} /> Approve selected</button>
            <button disabled={busy} onClick={() => { setReject([...sel]); setReason('') }} className="btn-secondary text-xs text-red-600"><X size={13} /> Reject selected</button>
          </>}
        </div>
        <div className="overflow-x-auto">
          <table className="w-full">
            <thead><tr>
              <th className="th w-10"><input type="checkbox" checked={all} onChange={() => setSel(all ? new Set() : new Set(pending.map((r) => r.id)))} /></th>
              {['Order', 'Technician', 'Amount', 'Note', 'Asked by', 'When', ''].map((h) => <th key={h} className="th">{h}</th>)}
            </tr></thead>
            <tbody>
              {isLoading ? <tr><td colSpan={8} className="px-4 py-8 text-center text-sm text-slate-400">Loading…</td></tr>
                : !pending.length ? <tr><td colSpan={8} className="px-4 py-10 text-center text-sm text-slate-400"><CheckCheck className="mx-auto text-emerald-500 mb-1" /> Nothing waiting — all done</td></tr>
                : pending.map((r) => {
                  const old = Date.now() - Date.parse(r.created_at) > 24 * 36e5
                  return (
                    <tr key={r.id} className={`table-row ${old ? 'bg-red-50/60' : ''}`}>
                      <td className="td"><input type="checkbox" checked={sel.has(r.id)} onChange={() => toggle(r.id)} /></td>
                      <td className="td"><span className="font-mono text-xs font-semibold text-brand-700">{r.ord?.order_id || '—'}</span><span className="block text-[11px] text-slate-400">{r.ord?.customer_name}{r.ord?.location ? ` · ${r.ord.location}` : ''}</span></td>
                      <td className="td font-semibold text-slate-800">{r.tech?.name}<span className="block text-[11px] font-normal text-slate-400">{r.tech?.tech_code}</span></td>
                      <td className="td font-heading font-extrabold text-sky-700">+ {fmtMoney(r.amount)}</td>
                      <td className="td text-xs text-slate-600 max-w-[220px]">{r.note || '—'}</td>
                      <td className="td text-xs">{r.creator?.name || '—'}</td>
                      <td className="td text-xs whitespace-nowrap">{fmtDateTime(r.created_at)}<span className={`block ${old ? 'text-red-600 font-bold' : 'text-slate-400'}`}>{old && <AlertTriangle size={10} className="inline -mt-0.5 mr-0.5" />}{ago(r.created_at)}</span></td>
                      <td className="td whitespace-nowrap text-right">
                        <button disabled={busy} onClick={() => run([r.id], true)} className="btn-primary text-xs py-1.5"><Check size={12} /> Approve</button>
                        <button disabled={busy} onClick={() => { setReject([r.id]); setReason('') }} className="btn-secondary text-xs py-1.5 ml-1 text-red-600"><X size={12} /> Reject</button>
                      </td>
                    </tr>
                  )
                })}
            </tbody>
          </table>
        </div>
      </div>

      <div className="card p-0 overflow-hidden">
        <p className="px-4 py-3 border-b border-slate-100 font-heading font-bold text-slate-900 flex items-center gap-2"><History size={16} className="text-slate-500" /> Last 30 days</p>
        <div className="overflow-x-auto max-h-[420px]">
          <table className="w-full">
            <thead><tr>{['Order', 'Technician', 'Amount', 'Status', 'Asked by', 'Decided'].map((h) => <th key={h} className="th">{h}</th>)}</tr></thead>
            <tbody>
              {!history.length ? <tr><td colSpan={6} className="px-4 py-6 text-center text-sm text-slate-400">No decisions yet</td></tr>
                : history.map((r) => { const [label, chip] = STATUS_CHIP[r.status]; return (
                  <tr key={r.id} className="table-row">
                    <td className="td font-mono text-xs">{r.ord?.order_id || '—'}</td>
                    <td className="td text-sm">{r.tech?.name}</td>
                    <td className="td font-semibold">{fmtMoney(r.amount)}</td>
                    <td className="td"><span className={`text-[11px] font-bold px-2 py-0.5 rounded-full ${chip}`}>{label}</span>{r.reject_reason && <span className="block text-[11px] text-red-600">{r.reject_reason}</span>}</td>
                    <td className="td text-xs">{r.creator?.name || '—'}</td>
                    <td className="td text-xs whitespace-nowrap">{r.decider?.name || '—'}<span className="block text-slate-400">{r.decided_at ? fmtDateTime(r.decided_at) : ''} · counted {fmtDate(r.entry_date)}</span></td>
                  </tr>) })}
            </tbody>
          </table>
        </div>
      </div>
    </div>
  )
}
