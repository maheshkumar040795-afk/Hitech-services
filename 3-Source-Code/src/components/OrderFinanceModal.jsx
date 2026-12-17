import { useState } from 'react'
import { Fuel, Send, Check, X, Loader2, AlertTriangle, Clock, Pencil, Trash2, RotateCcw } from 'lucide-react'
import { errMsg } from '../lib/supabase'
import { fmtMoney, fmtDate, fmtDateTime } from '../lib/format'
import { useAuth } from '../context/AuthContext'
import { useToast } from '../context/ToastContext'
import Modal, { Field } from './Modal'
import { useOrderFinance, useFinanceActions, STATUS_CHIP, PETROL_SQL } from '../lib/financeRequests'
import { usePasswordConfirm } from './PasswordConfirm'

/**
 * Orders → ₹ on an order: ask a petrol allowance for the order's technician.
 * Office staff → waits for admin approval. Admin → approved at once; admin can also approve / reject here.
 */
export default function OrderFinanceModal({ order, techName, onClose }) {
  const { isSuperAdmin: isAdmin, user } = useAuth()   // only the Super Admin approves
  const askPassword = usePasswordConfirm()
  const { toast } = useToast()
  const { data, isLoading } = useOrderFinance(order.id)
  const { request, decide, update, remove } = useFinanceActions()
  const [editing, setEditing] = useState(null)   // { id, amount, note }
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
      toast(r.status === 'APPROVED' ? `Petrol ${fmtMoney(v)} approved — added to ${techName}'s salary` : `Petrol ${fmtMoney(v)} sent to the Super Admin for approval`, 'success')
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
  const notSetUp = (err) => /finance_update_request|finance_remove_request|PGRST202/.test(`${err?.code} ${err?.message}`)
  const saveEdit = async () => {
    const v = Math.round((parseFloat(editing.amount) || 0) * 100) / 100
    if (v <= 0) return toast('Enter the amount', 'error')
    try {
      const r = await update(editing.id, v, editing.note.trim())
      toast(r.status === 'APPROVED' ? `Saved — ${fmtMoney(v)} approved` : `${fmtMoney(v)} sent again for Super Admin approval`, 'success'); setEditing(null)
    } catch (err) { toast(notSetUp(err) ? 'Run update-2026-12-petrol-edit.sql in Supabase → SQL Editor first' : errMsg(err), 'error') }
  }
  const removeRow = async (r) => {
    const msg = `${fmtMoney(r.amount)} petrol allowance for this order will be removed${r.status === 'APPROVED' ? ' and taken out of the technician\'s salary' : ''}.`
    const ok = r.status === 'APPROVED' ? await askPassword({ title: 'Remove approved petrol?', message: msg }) : confirm(`Remove this request? ${msg}`)
    if (!ok) return
    try { await remove(r.id); toast('Removed', 'success') } catch (err) { toast(notSetUp(err) ? 'Run update-2026-12-petrol-edit.sql in Supabase → SQL Editor first' : errMsg(err), 'error') }
  }
  const canChange = (r) => isAdmin || (r.created_by === user?.id && r.status !== 'APPROVED')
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
              {isAdmin ? 'Add & approve' : 'Submit for Super Admin approval'}
            </button>
            {!isAdmin && <p className="text-[11px] text-slate-500">The amount reaches the technician's salary (HT Jobs) only after the Super Admin approves it.</p>}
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
                      {editing?.id === r.id ? (
                        <div className="mt-2 rounded-xl bg-slate-50 border border-slate-200 p-2 space-y-2">
                          <div className="grid grid-cols-[110px_1fr] gap-2">
                            <input type="number" min="1" className="input py-1.5 text-sm" value={editing.amount} onChange={(e) => setEditing({ ...editing, amount: e.target.value })} autoFocus />
                            <input className="input py-1.5 text-sm" placeholder="Note" value={editing.note} onChange={(e) => setEditing({ ...editing, note: e.target.value })} />
                          </div>
                          <div className="flex gap-2">
                            <button onClick={saveEdit} className="btn-primary text-xs py-1.5">{isAdmin ? <><Check size={12} /> Save &amp; approve</> : <><RotateCcw size={12} /> Save &amp; resubmit</>}</button>
                            <button onClick={() => setEditing(null)} className="btn-secondary text-xs py-1.5">Cancel</button>
                          </div>
                        </div>
                      ) : canChange(r) && (
                        <div className="flex gap-3 mt-1.5">
                          <button onClick={() => setEditing({ id: r.id, amount: String(Number(r.amount)), note: r.note || '' })} className="text-xs font-semibold text-brand-600 hover:underline flex items-center gap-1"><Pencil size={11} /> {r.status === 'REJECTED' ? 'Edit & resubmit' : 'Edit amount'}</button>
                          <button onClick={() => removeRow(r)} className="text-xs font-semibold text-red-600 hover:underline flex items-center gap-1"><Trash2 size={11} /> Remove</button>
                        </div>
                      )}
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
