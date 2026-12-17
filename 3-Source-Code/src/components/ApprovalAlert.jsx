import { useEffect, useState } from 'react'
import { useNavigate } from 'react-router-dom'
import { Fuel, Clock, AlertTriangle } from 'lucide-react'
import { fmtMoney } from '../lib/format'
import Modal from './Modal'

const KEY = 'ht_approval_alert'
const EVERY = 2 * 36e5   // remind again every 2 hours while something is still waiting

/**
 * Admin only: pop-up when petrol allowance requests are waiting.
 * Shows for new requests at once, and again every 2 hours (and on each new login) until they are decided.
 */
export default function ApprovalAlert({ pending }) {
  const navigate = useNavigate()
  const [open, setOpen] = useState(false)
  useEffect(() => {
    if (!pending.length) return
    let seen = {}
    try { seen = JSON.parse(localStorage.getItem(KEY) || '{}') } catch { /* ignore */ }
    const known = new Set(seen.ids || [])
    const fresh = pending.some((r) => !known.has(r.id))
    if (fresh || !seen.at || Date.now() - seen.at > EVERY) {
      const t = setTimeout(() => setOpen(true), 1200)   // after the welcome screen
      return () => clearTimeout(t)
    }
  }, [pending])
  const close = () => {
    try { localStorage.setItem(KEY, JSON.stringify({ ids: pending.map((r) => r.id), at: Date.now() })) } catch { /* ignore */ }
    setOpen(false)
  }
  if (!open || !pending.length) return null
  const total = pending.reduce((a, r) => a + Number(r.amount), 0)
  const oldest = pending.reduce((a, r) => Math.min(a, Date.parse(r.created_at)), Date.now())
  const days = Math.floor((Date.now() - oldest) / 864e5)
  return (
    <Modal title="Approval needed" subtitle="Petrol allowance asked by office staff" onClose={close}>
      <div className="rounded-2xl bg-amber-50 border border-amber-200 p-4 flex items-center gap-3">
        <span className="w-12 h-12 rounded-2xl bg-amber-500 text-white flex items-center justify-center"><Fuel size={22} /></span>
        <div>
          <p className="text-lg font-heading font-extrabold text-amber-900">{pending.length} request{pending.length === 1 ? '' : 's'} · {fmtMoney(total)}</p>
          <p className="text-xs text-amber-800 flex items-center gap-1">{days >= 1 ? <><AlertTriangle size={12} /> Oldest is waiting {days} day{days === 1 ? '' : 's'}</> : <><Clock size={12} /> Waiting for your approval</>}</p>
        </div>
      </div>
      <ul className="mt-3 divide-y divide-slate-100 text-sm">
        {pending.slice(0, 5).map((r) => (
          <li key={r.id} className="py-2 flex items-center gap-2">
            <span className="font-mono text-xs text-brand-700">{r.ord?.order_id || '—'}</span>
            <span className="text-slate-700 truncate flex-1">{r.tech?.name}</span>
            <b className="text-sky-700">+ {fmtMoney(r.amount)}</b>
          </li>
        ))}
        {pending.length > 5 && <li className="py-2 text-xs text-slate-400">+ {pending.length - 5} more</li>}
      </ul>
      <div className="flex justify-end gap-2 mt-4">
        <button onClick={close} className="btn-secondary text-xs">Later</button>
        <button onClick={() => { close(); navigate('/approvals') }} className="btn-primary text-xs">Review now</button>
      </div>
    </Modal>
  )
}
