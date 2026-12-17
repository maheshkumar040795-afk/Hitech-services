import { useState } from 'react'
import { Fuel, Send, Check, X, Loader2, AlertTriangle, Clock } from 'lucide-react'
import { errMsg } from '../lib/supabase'
import { fmtMoney, fmtDate, fmtDateTime } from '../lib/format'
import { useAuth } from '../context/AuthContext'
import { useToast } from '../context/ToastContext'
import Modal, { Field } from './Modal'
import { useOrderFinance, useFinanceActions, STATUS_CHIP, PETROL_SQL } from '../lib/financeRequests'

/**
 * Orders → ₹ on an order: ask a petrol allowance for the order's technician.
 * Office staff → waits for admin approval. Admin → approved at once; admin can also approve / reject here.
 */
export default function OrderFinanceModal({ order, techName, onClose }) {
  const { isAdmin } = useAuth()
  const { toast } = useToast()
  const { data, isLoading } = useOrderFinance(order.id)
  const { request, decide } = useFinanceActions()
  const [amount, setAmount] = useState('200')
  const [note, setNote] = useState('')
  const [busy, setBusy] = useState(false)
  const [rejecting, setRejecting] = useState(null)
  const [reason, setReason] = useState('')

  const submit = async (e) => {
    e.preventDefault()
    const v = Math.round((parseFloat(amount) || 0) * 100) / 100
    if (v <= 0) return toast('Enter the amount', 'error')
    setBusy(true)
    try {
      const r = await request(order.id, v, note.trim())
      toast(r.status === 'APPROVED' ? `Petrol ${fmtMoney(v)} approved — added to ${techName}'s salary` : `Petrol ${fmtMoney(v)} sent to the admin for approval`, 'success')
      setNote('')
    } catch (err) {
      toast(/finance_request|PGRST202/.test(`${err?.code} ${err?.message}`) ? `Run ${PETROL_SQL} in Supabase → SQL Editor first` : errMsg(err), 'error')
    } finally { setBusy(false) }
  }
  const act = async (r, approve) => {
    if (!approve && !reason.trim()) return toast('Type the reason for rejecting', 'error')
    try { await decide([r.id], approve, reason.trim()); toast(approve ? 'Approved — added to the technician\'s salary' : 'Rejected', 'success'); setRejecting(null); setReason('') }
    catch (err) { toast(errMsg(err), 'error') }
  }
  const rows = data?.rows || []
  return (
    <Modal title={`Petrol allowance · ${order.order_id}`} subtitle={`${order.customer_name || ''}${order.location ? ` · ${order.location}` : ''}`} onClose={onClose}>
      {data && !data.ready ? (
        <p className="text-sm text-amber-900 bg-amber-50 border border-amber-200 rounded-xl p-3 flex gap-2"><AlertTriangle size={16} className="flex-shrink-0 mt-0.5" /> Run <b>{PETROL_SQL}</b> in Supabase → SQL Editor, then reopen.</p>
      ) : !order.technician_id ? (
        <p className="text-sm text-amber-900 bg-amber-50 border border-amber-200 rounded-xl p-3 flex gap-2"><AlertTriangle size={16} className="flex-shrink-0 mt-0.5" /> Assign a technician to this order first.</p>
      ) : (
        <div className="space-y-4">
          <form onSubmit={submit} className="rounded-2xl border border-sky-200 bg-sky-50/50 p-3 space-y-3">
            <p className="text-sm text-slate-700 flex items-center gap-2"><Fuel size={16} className="text-sky-600" /> For technician <b>{techName || '—'}</b></p>
            <div className="grid grid-cols-[140px_1fr] gap-2">
              <Field label="Amount ₹ *"><input type="number" min="1" step="1" className="input" value={amount} onChange={(e) => setAmount(e.target.value)} autoFocus /></Field>
              <Field label="Note"><input className="input" value={note} onChange={(e) => setNote(e.target.value)} placeholder="e.g. Long distance, 2 visits" /></Field>
            </div>
            <button disabled={busy} className="btn-primary w-full justify-center text-sm">
              {busy ? <Loader2 size={14} className="animate-spin" /> : isAdmin ? <Check size={14} /> : <Send size={14} />}
              {isAdmin ? 'Add & approve' : 'Submit for admin approval'}
            </button>
            {!isAdmin && <p className="text-[11px] text-slate-500">The amount reaches the technician's salary (HT Jobs) only after the admin approves it.</p>}
          </form>

          <div>
            <p className="text-xs font-bold text-slate-500 uppercase mb-2">Requests for this order</p>
            <div className="divide-y divide-slate-100 border border-slate-200 rounded-xl max-h-72 overflow-y-auto">
              {isLoading ? <p className="p-4 text-center text-sm text-slate-400">Loading…</p>
                : !rows.length ? <p className="p-4 text-center text-sm text-slate-400">None yet</p>
                : rows.map((r) => {
                  const [label, chip] = STATUS_CHIP[r.status] || STATUS_CHIP.APPROVED
                  return (
                    <div key={r.id} className="px-3 py-2.5">
                      <div className="flex items-center gap-2">
                        <b className="text-sky-700">+ {fmtMoney(r.amount)}</b>
                        <span className={`text-[10px] font-bold px-2 py-0.5 rounded-full ${chip}`}>{r.status === 'PENDING' && <Clock size={10} className="inline -mt-0.5 mr-0.5" />}{label}</span>
                        <span className="text-xs text-slate-400 ml-auto">{fmtDate(r.entry_date)}</span>
                      </div>
                      <p className="text-xs text-slate-500 mt-0.5">{r.note ? `${r.note} · ` : ''}asked by {r.creator?.name || '—'}{r.decided_at ? ` · ${r.status === 'APPROVED' ? 'approved' : 'rejected'} by ${r.decider?.name || 'admin'} ${fmtDateTime(r.decided_at)}` : ''}</p>
                      {r.reject_reason && <p className="text-xs text-red-600">Reason: {r.reject_reason}</p>}
                      {isAdmin && r.status === 'PENDING' && (rejecting === r.id ? (
                        <div className="flex gap-2 mt-2">
                          <input className="input py-1.5 text-xs flex-1" placeholder="Reason for rejecting" value={reason} onChange={(e) => setReason(e.target.value)} autoFocus />
                          <button onClick={() => act(r, false)} className="btn-secondary text-xs py-1.5 text-red-600">Reject</button>
                          <button onClick={() => setRejecting(null)} className="btn-secondary text-xs py-1.5">Cancel</button>
                        </div>
                      ) : (
                        <div className="flex gap-2 mt-2">
                          <button onClick={() => act(r, true)} className="btn-primary text-xs py-1.5"><Check size={12} /> Approve</button>
                          <button onClick={() => { setRejecting(r.id); setReason('') }} className="btn-secondary text-xs py-1.5 text-red-600"><X size={12} /> Reject</button>
                        </div>
                      ))}
                    </div>
                  )
                })}
            </div>
          </div>
        </div>
      )}
    </Modal>
  )
}
