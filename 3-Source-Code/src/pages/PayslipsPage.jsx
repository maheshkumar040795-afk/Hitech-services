import { useEffect, useMemo, useRef, useState } from 'react'
import { useQuery, useQueryClient } from '@tanstack/react-query'
import { FileText, ChevronLeft, ChevronRight, Plus, Trash2, Save, Download, Printer, Copy, CalendarCheck, AlertTriangle, Building2, UserRound, CheckCircle2, Loader2 } from 'lucide-react'
import { supabase, errMsg } from '../lib/supabase'
import { todayIST, fmtDate, fmtMoney } from '../lib/format'
import { useAuth } from '../context/AuthContext'
import { useToast } from '../context/ToastContext'
import { usePasswordConfirm } from '../components/PasswordConfirm'
import { Field } from '../components/Modal'
import DateInput from '../components/ui/DateInput'
import { rupeesInWords, DEFAULT_EARNINGS, DEFAULT_DEDUCTIONS, LOP_LABEL, sumLines, round2, daysIn, monthLabel, attendanceCounts, downloadPdf } from '../lib/payslip'

const SQL = 'update-2026-12-payslips.sql'
const pad = (n) => String(n).padStart(2, '0')
const thisMonth = () => todayIST().slice(0, 8) + '01'
const addMonths = (iso, n) => { const [y, m] = iso.split('-').map(Number); const d = new Date(Date.UTC(y, m - 1 + n, 1)); return `${d.getUTCFullYear()}-${pad(d.getUTCMonth() + 1)}-01` }
const monthEnd = (iso) => `${iso.slice(0, 8)}${pad(daysIn(iso))}`
const COMPANY_KEY = 'ht_payslip_company'
const DEFAULT_COMPANY = { name: 'Hitech Services', address: 'Chennai, Tamil Nadu', phone: '+91 733 874 6746', email: '', web: 'www.hitechservices.com' }
const INFO_FIELDS = [['emp_code', 'Employee ID'], ['designation', 'Designation'], ['department', 'Department'], ['joining_date', 'Date of joining'],
  ['pan', 'PAN'], ['uan', 'UAN / PF no.'], ['bank_name', 'Bank'], ['bank_account', 'Account no.'], ['ifsc', 'IFSC']]
const notSetUp = (e) => ['42P01', 'PGRST205'].includes(e?.code) || /office_payslips|office_employee_info/.test(e?.message || '')
const clean = (lines) => (lines || []).map((l) => ({ label: String(l.label || '').trim(), amount: round2(l.amount) })).filter((l) => l.label)

function Lines({ title, lines, setLines, tone }) {
  const set = (i, k, v) => setLines(lines.map((l, j) => (j === i ? { ...l, [k]: v } : l)))
  return (
    <div>
      <p className={`text-xs font-bold uppercase tracking-wide mb-1.5 ${tone}`}>{title}</p>
      <div className="space-y-1.5">
        {lines.map((l, i) => (
          <div key={i} className="grid grid-cols-[minmax(0,1fr)_110px_32px] gap-1.5">
            <input className="input py-1.5 text-sm" value={l.label} onChange={(e) => set(i, 'label', e.target.value)} placeholder="Name" />
            <input className="input py-1.5 text-sm text-right" type="number" min="0" step="1" value={l.amount === 0 ? '' : l.amount} placeholder="0" onChange={(e) => set(i, 'amount', e.target.value === '' ? 0 : Number(e.target.value))} />
            <button onClick={() => setLines(lines.filter((_, j) => j !== i))} className="rounded-lg text-slate-300 hover:text-red-600 hover:bg-red-50 flex items-center justify-center"><Trash2 size={13} /></button>
          </div>
        ))}
      </div>
      <button onClick={() => setLines([...lines, { label: '', amount: 0 }])} className="mt-1.5 text-xs font-semibold text-brand-700 flex items-center gap-1 hover:underline"><Plus size={12} /> Add line</button>
    </div>
  )
}

/** The printed A4 payslip (also used for the PDF) */
function PayslipSheet({ sheetRef, company, slip, signer }) {
  const e = slip.employee || {}
  const rows = Math.max(slip.earnings.length, slip.deductions.length)
  const info = [['Employee name', e.name], ['Employee ID', e.emp_code], ['Designation', e.designation], ['Department', e.department],
    ['Date of joining', e.joining_date ? fmtDate(e.joining_date) : ''], ['PAN', e.pan], ['UAN / PF no.', e.uan], ['Bank', [e.bank_name, e.bank_account].filter(Boolean).join(' · ')], ['IFSC', e.ifsc]].filter(([, v]) => v)
  const cell = 'px-3 py-1.5 text-[12px] border-b border-slate-200'
  return (
    <div ref={sheetRef} className="bg-white text-slate-900 mx-auto" style={{ width: 794, minHeight: 1123, padding: '44px 48px', fontFamily: 'Inter, Arial, sans-serif' }}>
      <div className="flex items-center gap-4 pb-4 border-b-[3px] border-[#1d55e0]">
        <img src="./logo.png" alt="" style={{ width: 72, height: 72, objectFit: 'contain' }} />
        <div className="flex-1">
          <p style={{ fontSize: 24, fontWeight: 800, color: '#0b1a4a', letterSpacing: '.3px' }}>{company.name}</p>
          <p style={{ fontSize: 11.5, color: '#475569' }}>{company.address}</p>
          <p style={{ fontSize: 11.5, color: '#475569' }}>{[company.phone, company.email, company.web].filter(Boolean).join('  ·  ')}</p>
        </div>
        <div className="text-right">
          <p style={{ fontSize: 18, fontWeight: 800, color: '#1d55e0' }}>PAYSLIP</p>
          <p style={{ fontSize: 12, color: '#334155', fontWeight: 600 }}>{monthLabel(slip.month)}</p>
        </div>
      </div>

      <div className="grid grid-cols-2 gap-x-8 gap-y-1 mt-5" style={{ fontSize: 12 }}>
        {info.map(([k, v]) => <div key={k} className="flex"><span style={{ width: 120, color: '#64748b' }}>{k}</span><b className="flex-1">{v}</b></div>)}
      </div>

      <div className="grid grid-cols-4 mt-5 rounded-lg overflow-hidden border border-slate-200 text-center" style={{ fontSize: 11.5 }}>
        {[['Days in month', slip.days_in_month], ['Paid days', slip.paid_days], ['Loss of pay days', slip.lop_days], ['Pay date', slip.pay_date ? fmtDate(slip.pay_date) : '—']].map(([k, v]) => (
          <div key={k} className="py-2 bg-slate-50 border-r last:border-r-0 border-slate-200"><p style={{ color: '#64748b' }}>{k}</p><p style={{ fontWeight: 700, fontSize: 13 }}>{v}</p></div>
        ))}
      </div>

      <table className="w-full mt-5 border border-slate-200" style={{ borderCollapse: 'collapse' }}>
        <thead>
          <tr style={{ background: '#eef3ff', color: '#0b1a4a' }}>
            <th className="px-3 py-2 text-left text-[12px]">Earnings</th><th className="px-3 py-2 text-right text-[12px] border-r border-slate-200">Amount (₹)</th>
            <th className="px-3 py-2 text-left text-[12px]">Deductions</th><th className="px-3 py-2 text-right text-[12px]">Amount (₹)</th>
          </tr>
        </thead>
        <tbody>
          {Array.from({ length: rows }).map((_, i) => {
            const a = slip.earnings[i], d = slip.deductions[i]
            return (
              <tr key={i}>
                <td className={cell}>{a?.label || ''}</td><td className={`${cell} text-right border-r`}>{a ? Number(a.amount).toLocaleString('en-IN', { minimumFractionDigits: 2 }) : ''}</td>
                <td className={cell}>{d?.label || ''}</td><td className={`${cell} text-right`}>{d ? Number(d.amount).toLocaleString('en-IN', { minimumFractionDigits: 2 }) : ''}</td>
              </tr>
            )
          })}
          <tr style={{ background: '#f8fafc', fontWeight: 700 }}>
            <td className="px-3 py-2 text-[12px]">Gross earnings</td><td className="px-3 py-2 text-[12px] text-right border-r border-slate-200">{Number(slip.gross).toLocaleString('en-IN', { minimumFractionDigits: 2 })}</td>
            <td className="px-3 py-2 text-[12px]">Total deductions</td><td className="px-3 py-2 text-[12px] text-right">{Number(slip.total_deductions).toLocaleString('en-IN', { minimumFractionDigits: 2 })}</td>
          </tr>
        </tbody>
      </table>

      <div className="mt-5 rounded-lg p-4 flex items-center justify-between" style={{ background: '#0b1a4a', color: '#fff' }}>
        <div><p style={{ fontSize: 11, opacity: .8 }}>NET PAY</p><p style={{ fontSize: 11.5, opacity: .9, marginTop: 2 }}>{rupeesInWords(slip.net_pay)}</p></div>
        <p style={{ fontSize: 26, fontWeight: 800 }}>₹ {Number(slip.net_pay).toLocaleString('en-IN', { minimumFractionDigits: 2 })}</p>
      </div>
      {slip.note && <p className="mt-3" style={{ fontSize: 11.5, color: '#475569' }}><b>Note:</b> {slip.note}</p>}

      <div className="flex items-end justify-between" style={{ marginTop: 70 }}>
        <div style={{ fontSize: 11.5, color: '#64748b' }}>
          <div style={{ width: 200, borderTop: '1px solid #94a3b8', paddingTop: 6 }}>Employee signature</div>
        </div>
        <div className="text-center">
          <img src="./signature.png" alt="" style={{ height: 52, margin: '0 auto' }} />
          <div style={{ width: 220, borderTop: '1px solid #94a3b8', paddingTop: 6, fontSize: 11.5, color: '#334155' }}>
            <b>{signer || 'Authorised Signatory'}</b><br /><span style={{ color: '#64748b' }}>Authorised Signatory · {company.name}</span>
          </div>
        </div>
      </div>
      <p className="text-center" style={{ marginTop: 40, fontSize: 10, color: '#94a3b8' }}>This is a computer-generated payslip.</p>
    </div>
  )
}

export default function PayslipsPage() {
  const qc = useQueryClient()
  const { user } = useAuth()
  const { toast } = useToast()
  const askPassword = usePasswordConfirm()
  const sheetRef = useRef(null)
  const boxRef = useRef(null)
  const [scale, setScale] = useState(0.8)
  useEffect(() => {
    const el = boxRef.current
    if (!el) return
    const ro = new ResizeObserver(() => setScale(Math.min(1, Math.max(0.3, (el.clientWidth - 24) / 794))))
    ro.observe(el); return () => ro.disconnect()
  })
  const [month, setMonth] = useState(addMonths(thisMonth(), -1))   // usually last month's salary
  const [pick, setPick] = useState(null)
  const [company, setCompany] = useState(() => { try { return { ...DEFAULT_COMPANY, ...JSON.parse(localStorage.getItem(COMPANY_KEY) || '{}') } } catch { return DEFAULT_COMPANY } })
  const [showCompany, setShowCompany] = useState(false)
  const [busy, setBusy] = useState(false)
  useEffect(() => { try { localStorage.setItem(COMPANY_KEY, JSON.stringify(company)) } catch { /* ignore */ } }, [company])

  const { data: people = [] } = useQuery({
    queryKey: ['payslip-people'],
    queryFn: async () => {
      const { data, error } = await supabase.from('profiles').select('id, name, login, role, is_active').in('role', ['ADMIN', 'STAFF']).order('name')
      if (error) throw error
      return data.filter((p) => p.is_active)
    },
  })
  const { data, error } = useQuery({
    queryKey: ['payslips', month],
    queryFn: async () => {
      const [s, i] = await Promise.all([
        supabase.from('office_payslips').select('*').eq('month', month),
        supabase.from('office_employee_info').select('*'),
      ])
      if (s.error || i.error) throw s.error || i.error
      return { slips: new Map(s.data.map((x) => [x.user_id, x])), info: new Map(i.data.map((x) => [x.user_id, x])) }
    },
  })
  const person = people.find((p) => p.id === pick) || null
  const saved = person ? data?.slips.get(person.id) : null
  const info = person ? data?.info.get(person.id) : null

  // attendance of the picked person for the month (to fill paid days / LOP)
  const { data: att } = useQuery({
    queryKey: ['payslip-att', pick, month],
    enabled: !!pick,
    queryFn: async () => {
      const [a, m] = await Promise.all([
        supabase.from('office_attendance').select('work_date').eq('user_id', pick).gte('work_date', month).lte('work_date', monthEnd(month)),
        supabase.from('office_day_status').select('day, kind').eq('user_id', pick).gte('day', month).lte('day', monthEnd(month)),
      ])
      return attendanceCounts(month, a.data || [], m.data || [], todayIST())
    },
  })

  // ── the form ──
  const blank = () => {
    const base = info || {}
    return {
      employee: { name: person?.name, ...Object.fromEntries(INFO_FIELDS.map(([k]) => [k, base[k] || ''])) },
      earnings: base.earnings?.length ? base.earnings : DEFAULT_EARNINGS,
      deductions: base.deductions?.length ? base.deductions : DEFAULT_DEDUCTIONS,
      days_in_month: daysIn(month), paid_days: daysIn(month), lop_days: 0, pay_date: '', note: '',
    }
  }
  const [f, setF] = useState(null)
  useEffect(() => {
    if (!person || !data) { setF(null); return }
    setF(saved ? { employee: { ...saved.employee, name: saved.employee?.name || person.name }, earnings: saved.earnings, deductions: saved.deductions,
      days_in_month: saved.days_in_month, paid_days: Number(saved.paid_days), lop_days: Number(saved.lop_days), pay_date: saved.pay_date || '', note: saved.note || '' } : blank())
  }, [pick, month, data])   // eslint-disable-line react-hooks/exhaustive-deps

  const slip = useMemo(() => {
    if (!f) return null
    const earnings = clean(f.earnings).filter((l) => l.amount)
    const deductions = clean(f.deductions).filter((l) => l.amount)
    const gross = round2(sumLines(earnings)), total = round2(sumLines(deductions))
    return { ...f, month, earnings, deductions, gross, total_deductions: total, net_pay: round2(gross - total) }
  }, [f, month])

  const setEmp = (k) => (e) => setF((p) => ({ ...p, employee: { ...p.employee, [k]: e.target.value } }))
  const useAttendance = () => {
    if (!att) return
    const gross = sumLines(f.earnings.filter((l) => l.label !== LOP_LABEL))
    const lopAmt = round2((gross / att.days) * att.absent)
    const deductions = f.deductions.filter((l) => l.label !== LOP_LABEL)
    setF((p) => ({ ...p, days_in_month: att.days, lop_days: att.absent, paid_days: att.days - att.absent,
      deductions: att.absent ? [...deductions, { label: LOP_LABEL, amount: lopAmt }] : deductions }))
    toast(att.absent ? `${att.absent} absent day${att.absent === 1 ? '' : 's'} → LOP ${fmtMoney(lopAmt)}` : 'No absent days — full pay', 'success')
  }
  const save = async () => {
    if (!slip.gross) return toast('Enter the salary amounts', 'error')
    setBusy(true)
    try {
      const row = { user_id: person.id, month, employee: slip.employee, days_in_month: slip.days_in_month, paid_days: slip.paid_days, lop_days: slip.lop_days,
        earnings: slip.earnings, deductions: slip.deductions, gross: slip.gross, total_deductions: slip.total_deductions, net_pay: slip.net_pay,
        pay_date: slip.pay_date || null, note: slip.note || null, updated_by: user.id, updated_at: new Date().toISOString(), ...(saved ? {} : { created_by: user.id }) }
      const { error: e1 } = await supabase.from('office_payslips').upsert(row, { onConflict: 'user_id,month' })
      if (e1) throw e1
      // remember the employee details + salary lines for next month (LOP is per month, not kept)
      const { error: e2 } = await supabase.from('office_employee_info').upsert({
        user_id: person.id, ...Object.fromEntries(INFO_FIELDS.map(([k]) => [k, slip.employee[k] || null])),
        earnings: slip.earnings, deductions: slip.deductions.filter((l) => l.label !== LOP_LABEL), updated_by: user.id, updated_at: new Date().toISOString(),
      })
      if (e2) throw e2
      toast(`Payslip saved — ${person.name}, ${monthLabel(month)}`, 'success')
      qc.invalidateQueries({ queryKey: ['payslips'] })
    } catch (e) { toast(notSetUp(e) ? `Run ${SQL} in Supabase → SQL Editor first` : errMsg(e), 'error') } finally { setBusy(false) }
  }
  const remove = async () => {
    if (!(await askPassword({ title: 'Delete this payslip?', message: `${person.name} · ${monthLabel(month)} · net ${fmtMoney(saved.net_pay)}` }))) return
    const { error: e } = await supabase.from('office_payslips').delete().eq('id', saved.id)
    if (e) return toast(errMsg(e), 'error')
    toast('Payslip deleted', 'success'); qc.invalidateQueries({ queryKey: ['payslips'] })
  }
  const copyLast = async () => {
    const { data: prev } = await supabase.from('office_payslips').select('*').eq('user_id', person.id).lt('month', month).order('month', { ascending: false }).limit(1).maybeSingle()
    if (!prev) return toast('No earlier payslip for this person', 'error')
    setF((p) => ({ ...p, employee: { ...prev.employee, name: person.name }, earnings: prev.earnings, deductions: prev.deductions.filter((l) => l.label !== LOP_LABEL), lop_days: 0, paid_days: daysIn(month), days_in_month: daysIn(month) }))
    toast(`Copied from ${monthLabel(prev.month)} — check and save`, 'success')
  }
  const pdf = async () => {
    setBusy(true)
    try { await downloadPdf(sheetRef.current, `Payslip_${person.name.replace(/\s+/g, '_')}_${month.slice(0, 7)}.pdf`) } catch (e) { toast(e.message, 'error') } finally { setBusy(false) }
  }
  const print = () => {
    const w = window.open('', '_blank')
    if (!w) return toast('Allow pop-ups to print', 'error')
    const css = [...document.querySelectorAll('style, link[rel="stylesheet"]')].map((n) => n.outerHTML).join('')
    w.document.write(`<!doctype html><html><head><base href="${location.href.split('#')[0].replace(/[^/]*$/, '')}">${css}<style>@page{size:A4;margin:0}body{margin:0}</style></head><body>${sheetRef.current.outerHTML}</body></html>`)
    w.document.close(); setTimeout(() => { w.focus(); w.print() }, 600)
  }

  if (error) {
    return <div className="card p-8 text-center max-w-lg mx-auto"><AlertTriangle className="mx-auto text-amber-500" />
      <p className="font-semibold text-slate-800 mt-2">Payslips are not set up on the server yet</p>
      <p className="text-sm text-slate-500 mt-1">{notSetUp(error) ? <>Run <b>{SQL}</b> in Supabase → SQL Editor, then reload.</> : errMsg(error)}</p></div>
  }

  const done = people.filter((p) => data?.slips.has(p.id)).length
  return (
    <div className="space-y-4">
      <div className="flex flex-col sm:flex-row sm:items-center justify-between gap-3">
        <div>
          <h1 className="text-2xl font-heading font-extrabold text-slate-900 flex items-center gap-2"><FileText size={22} className="text-brand-600" /> Payslips</h1>
          <p className="text-sm text-slate-500 mt-0.5">Monthly payslip for office staff and admins, with the Hitech logo and Reyas's signature. Super Admin only.</p>
        </div>
        <div className="flex items-center gap-2">
          <button onClick={() => setShowCompany((v) => !v)} className="btn-secondary text-xs"><Building2 size={13} /> Company details</button>
          <div className="flex items-center gap-1 card px-1 py-1">
            <button onClick={() => setMonth(addMonths(month, -1))} className="p-2 rounded-lg hover:bg-slate-100"><ChevronLeft size={16} /></button>
            <span className="text-sm font-heading font-bold w-36 text-center">{monthLabel(month)}</span>
            <button onClick={() => setMonth(addMonths(month, 1))} disabled={month >= thisMonth()} className="p-2 rounded-lg hover:bg-slate-100 disabled:opacity-30"><ChevronRight size={16} /></button>
          </div>
        </div>
      </div>

      {showCompany && (
        <div className="card p-4 grid sm:grid-cols-2 lg:grid-cols-5 gap-2">
          {[['name', 'Company name'], ['address', 'Address'], ['phone', 'Phone'], ['email', 'Email'], ['web', 'Website']].map(([k, l]) => (
            <Field key={k} label={l}><input className="input" value={company[k]} onChange={(e) => setCompany((c) => ({ ...c, [k]: e.target.value }))} /></Field>
          ))}
          <p className="text-[11px] text-slate-400 sm:col-span-2 lg:col-span-5">Printed at the top of every payslip. Saved on this computer.</p>
        </div>
      )}

      <div className="grid lg:grid-cols-[260px_1fr] gap-4 items-start">
        <div className="card p-2">
          <p className="px-2 py-1.5 text-xs font-bold text-slate-500 uppercase">{done} of {people.length} done</p>
          {people.map((p) => {
            const s = data?.slips.get(p.id)
            return (
              <button key={p.id} onClick={() => setPick(p.id)} className={`w-full text-left px-3 py-2.5 rounded-xl flex items-center gap-2 ${pick === p.id ? 'bg-brand-50 ring-1 ring-brand-200' : 'hover:bg-slate-50'}`}>
                <UserRound size={16} className="text-slate-400 flex-shrink-0" />
                <span className="flex-1 min-w-0"><span className="block text-sm font-semibold text-slate-800 truncate">{p.name}</span>
                  <span className="block text-[11px] text-slate-400">{p.role === 'ADMIN' ? 'Admin' : 'Office Staff'}</span></span>
                {s ? <span className="text-[11px] font-bold text-emerald-700 flex items-center gap-0.5"><CheckCircle2 size={12} /> {fmtMoney(s.net_pay)}</span>
                  : <span className="text-[11px] text-slate-400">Not made</span>}
              </button>
            )
          })}
          {!people.length && <p className="p-4 text-sm text-slate-400 text-center">No office staff</p>}
        </div>

        {!person || !f || !slip ? (
          <div className="card p-10 text-center text-sm text-slate-400"><FileText className="mx-auto mb-2 text-slate-300" size={32} />Pick a person on the left to make their {monthLabel(month)} payslip.</div>
        ) : (
          <div className="grid min-[1750px]:grid-cols-[minmax(0,1fr)_minmax(0,820px)] gap-4 items-start">
            <div className="card p-4 space-y-4">
              <div className="flex items-center gap-2 flex-wrap">
                <p className="font-heading font-bold text-slate-900 flex-1">{person.name} · {monthLabel(month)} {saved && <span className="ml-1 text-[11px] px-2 py-0.5 rounded-full bg-emerald-100 text-emerald-700">Saved</span>}</p>
                {!saved && <button onClick={copyLast} className="btn-secondary text-xs"><Copy size={13} /> Copy last month</button>}
              </div>

              <div className="grid sm:grid-cols-3 gap-2">
                {INFO_FIELDS.map(([k, l]) => (
                  <Field key={k} label={l}>{k === 'joining_date'
                    ? <DateInput className="input" value={f.employee[k] || ''} max={todayIST()} onChange={setEmp(k)} />
                    : <input className="input py-2" value={f.employee[k] || ''} onChange={setEmp(k)} />}</Field>
                ))}
              </div>

              <div className="rounded-xl border border-slate-200 bg-slate-50/70 p-3">
                <div className="flex items-center gap-2 flex-wrap">
                  <CalendarCheck size={16} className="text-brand-600" />
                  <p className="text-sm font-semibold text-slate-700 flex-1">Attendance {att ? <span className="font-normal text-slate-500">· {att.present} present · {att.leave} leave · {att.holidays} holiday · {att.sundays} Sunday · <b className="text-red-600">{att.absent} absent</b>{!att.complete && ' (month not over)'}</span> : '…'}</p>
                  <button onClick={useAttendance} disabled={!att} className="btn-secondary text-xs">Use attendance for LOP</button>
                </div>
                <div className="grid grid-cols-3 gap-2 mt-2">
                  <Field label="Days in month"><input type="number" className="input py-2" value={f.days_in_month} onChange={(e) => setF((p) => ({ ...p, days_in_month: Number(e.target.value) || 0 }))} /></Field>
                  <Field label="Paid days"><input type="number" step="0.5" className="input py-2" value={f.paid_days} onChange={(e) => setF((p) => ({ ...p, paid_days: Number(e.target.value) || 0 }))} /></Field>
                  <Field label="LOP days"><input type="number" step="0.5" className="input py-2" value={f.lop_days} onChange={(e) => setF((p) => ({ ...p, lop_days: Number(e.target.value) || 0 }))} /></Field>
                </div>
              </div>

              <div className="grid md:grid-cols-2 gap-4">
                <Lines title="Earnings" tone="text-emerald-700" lines={f.earnings} setLines={(l) => setF((p) => ({ ...p, earnings: l }))} />
                <Lines title="Deductions" tone="text-red-600" lines={f.deductions} setLines={(l) => setF((p) => ({ ...p, deductions: l }))} />
              </div>

              <div className="grid sm:grid-cols-2 gap-2">
                <Field label="Pay date"><DateInput className="input" value={f.pay_date} onChange={(e) => setF((p) => ({ ...p, pay_date: e.target.value }))} /></Field>
                <Field label="Note (printed)"><input className="input py-2" value={f.note} onChange={(e) => setF((p) => ({ ...p, note: e.target.value }))} placeholder="e.g. Paid by bank transfer" /></Field>
              </div>

              <div className="rounded-xl bg-[#0b1a4a] text-white p-3 flex items-center justify-between">
                <span className="text-xs opacity-80">Gross {fmtMoney(slip.gross)} − Deductions {fmtMoney(slip.total_deductions)}</span>
                <span className="text-xl font-heading font-extrabold">Net {fmtMoney(slip.net_pay)}</span>
              </div>

              <div className="flex flex-wrap gap-2">
                <button onClick={save} disabled={busy} className="btn-primary text-sm">{busy ? <Loader2 size={14} className="animate-spin" /> : <Save size={14} />} {saved ? 'Save changes' : 'Save payslip'}</button>
                <button onClick={pdf} disabled={busy} className="btn-secondary text-sm"><Download size={14} /> Download PDF</button>
                <button onClick={print} className="btn-secondary text-sm"><Printer size={14} /> Print</button>
                {saved && <button onClick={remove} className="btn-secondary text-sm text-red-600 ml-auto"><Trash2 size={14} /> Delete</button>}
              </div>
              <p className="text-[11px] text-slate-400">Saving also remembers this person's details and salary lines, so next month's payslip starts filled.</p>
            </div>

            <div ref={boxRef} className="card p-3 overflow-hidden bg-slate-100">
              <p className="text-[11px] font-semibold text-slate-500 mb-2">Preview (A4)</p>
              <div style={{ height: 1123 * scale, width: 794 * scale }} className="mx-auto shadow-lg">
                <div style={{ transform: `scale(${scale})`, transformOrigin: 'top left', width: 794 }}>
                  <PayslipSheet company={company} slip={slip} signer={user?.name} />
                </div>
              </div>
              {/* full-size copy, off screen, used for the PDF and Print */}
              <div style={{ position: 'fixed', left: -10000, top: 0 }} aria-hidden="true"><PayslipSheet sheetRef={sheetRef} company={company} slip={slip} signer={user?.name} /></div>
            </div>
          </div>
        )}
      </div>
    </div>
  )
}
