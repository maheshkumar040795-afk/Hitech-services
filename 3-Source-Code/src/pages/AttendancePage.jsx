import { useEffect, useMemo, useState } from 'react'
import { useQuery } from '@tanstack/react-query'
import { LogIn, LogOut, Clock, Coffee, Lock, ChevronLeft, ChevronRight, Pencil, Plus, Trash2, Users, CalendarDays, AlertTriangle, ShieldCheck, FileDown, Timer, Palmtree, PartyPopper } from 'lucide-react'
import { supabase, rpc, errMsg } from '../lib/supabase'
import { todayIST, fmtDate } from '../lib/format'
import { downloadXlsx } from '../lib/excel'
import { useAuth } from '../context/AuthContext'
import { useToast } from '../context/ToastContext'
import { usePasswordConfirm } from '../components/PasswordConfirm'
import Modal, { Field } from '../components/Modal'
import DateInput from '../components/ui/DateInput'
import { ATT_SQL, attNotSetUp, timeIST, hhmmIST, tsFromIST, dur, daySummary, useMyAttendance, useAttendanceActions, useMyDayStatus, DAY_KIND } from '../lib/attendance'

const WEEK = ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat']
const pad = (n) => String(n).padStart(2, '0')
const monthStart = (iso) => iso.slice(0, 8) + '01'
const monthEnd = (iso) => { const [y, m] = iso.split('-').map(Number); return `${y}-${pad(m)}-${pad(new Date(Date.UTC(y, m, 0)).getUTCDate())}` }
const addMonths = (iso, n) => { const [y, m] = iso.split('-').map(Number); const d = new Date(Date.UTC(y, m - 1 + n, 1)); return `${d.getUTCFullYear()}-${pad(d.getUTCMonth() + 1)}-01` }
const monthTitle = (iso) => new Date(`${iso}T00:00:00Z`).toLocaleDateString('en-IN', { month: 'long', year: 'numeric', timeZone: 'UTC' })
const byDay = (rows) => { const m = new Map(); for (const r of rows) { if (!m.has(r.work_date)) m.set(r.work_date, []); m.get(r.work_date).push(r) } return m }

function useNow(ms = 30_000) {
  const [now, setNow] = useState(Date.now())
  useEffect(() => { const t = setInterval(() => setNow(Date.now()), ms); return () => clearInterval(t) }, [ms])
  return now
}

const notReadyMsg = (e) => (/att_mark_day|att_admin_day|office_day_status|PGRST202/.test(`${e?.code} ${e?.message}`) ? 'Run update-2026-12-attendance-leave.sql in Supabase → SQL Editor first' : errMsg(e))

/** Staff: mark Leave / Holiday for today or a later day, or clear it */
function MarkDayModal({ date: d0, current, onClose }) {
  const { toast } = useToast()
  const { markDay } = useAttendanceActions()
  const [date, setDate] = useState(d0 || todayIST())
  const [kind, setKind] = useState(current?.kind || 'LEAVE')
  const [note, setNote] = useState(current?.note || '')
  const [busy, setBusy] = useState(false)
  const save = async (k) => {
    setBusy(true)
    try { await markDay(date, k, note.trim()); toast(k ? `${fmtDate(date)} marked ${DAY_KIND[k].label}` : `${fmtDate(date)} cleared`, 'success'); onClose() }
    catch (e) { toast(notReadyMsg(e), 'error') } finally { setBusy(false) }
  }
  return (
    <Modal title="Leave / Holiday" subtitle="Today or a later day. Past days can only be changed by the Super Admin." onClose={onClose}>
      <div className="space-y-3">
        <Field label="Date"><DateInput className="input" value={date} min={todayIST()} onChange={(e) => e.target.value && setDate(e.target.value)} /></Field>
        <div className="grid grid-cols-2 gap-2">
          {[['LEAVE', Palmtree, 'border-sky-500 bg-sky-50 text-sky-700'], ['HOLIDAY', PartyPopper, 'border-violet-500 bg-violet-50 text-violet-700']].map(([k, I, on]) => (
            <button key={k} type="button" onClick={() => setKind(k)} className={`py-3 rounded-xl border-2 font-bold flex items-center justify-center gap-2 ${kind === k ? on : 'border-slate-200 text-slate-500'}`}><I size={16} /> {DAY_KIND[k].label}</button>
          ))}
        </div>
        <Field label="Note"><input className="input" value={note} onChange={(e) => setNote(e.target.value)} placeholder={kind === 'LEAVE' ? 'e.g. Family function' : 'e.g. Pongal'} /></Field>
        <div className="flex gap-2 pt-1">
          {current && !current.by_admin && <button disabled={busy} onClick={() => save(null)} className="btn-secondary text-xs text-red-600"><Trash2 size={13} /> Remove</button>}
          <div className="flex-1" />
          <button onClick={onClose} className="btn-secondary text-xs">Cancel</button>
          <button disabled={busy} onClick={() => save(kind)} className="btn-primary text-xs">Save</button>
        </div>
        {current?.by_admin && <p className="text-xs text-violet-700">Set by the Super Admin — ask the Super Admin to change it.</p>}
      </div>
    </Modal>
  )
}

/** Today: big Check in / Check out */
function TodayCard({ rows, dayMark, onMark }) {
  const { toast } = useToast()
  const { checkIn, checkOut } = useAttendanceActions()
  const [busy, setBusy] = useState(false)
  const now = useNow(15_000)
  const sum = daySummary(rows, true, now)
  const working = sum?.open
  const act = async (fn, msg) => {
    setBusy(true)
    try { await fn(); toast(msg, 'success') } catch (e) { toast(errMsg(e), 'error') } finally { setBusy(false) }
  }
  return (
    <div className="card p-5 sm:p-6 relative overflow-hidden">
      <div className={`absolute inset-x-0 top-0 h-1.5 ${working ? 'bg-emerald-500' : sum ? 'bg-slate-300' : 'bg-amber-400'}`} />
      <div className="flex flex-col lg:flex-row lg:items-center gap-5">
        <div className="flex-1">
          <p className="text-xs font-bold text-slate-500 uppercase tracking-[.08em]">Today · {fmtDate(todayIST())}</p>
          <p className="text-4xl font-heading font-extrabold text-slate-900 tabular-nums mt-1">{new Date(now).toLocaleTimeString('en-IN', { hour: '2-digit', minute: '2-digit', hour12: true, timeZone: 'Asia/Kolkata' }).toUpperCase()}</p>
          <p className={`mt-2 inline-flex items-center gap-1.5 px-2.5 py-1 rounded-full text-xs font-bold ${working ? 'bg-emerald-100 text-emerald-700' : sum ? 'bg-slate-100 text-slate-600' : 'bg-amber-100 text-amber-800'}`}>
            <span className={`w-2 h-2 rounded-full ${working ? 'bg-emerald-500 animate-pulse' : sum ? 'bg-slate-400' : 'bg-amber-500'}`} />
            {working ? `Working since ${timeIST(sum.sessions[sum.sessions.length - 1].check_in)}` : sum ? `Checked out at ${timeIST(sum.last)}` : 'Not checked in yet'}
          </p>
        </div>
        <div className="grid grid-cols-3 gap-2 lg:w-[420px]">
          {[['First in', sum ? timeIST(sum.first) : '—', LogIn, 'text-emerald-600'], ['Worked', sum ? dur(sum.workedMin) : '0h 00m', Timer, 'text-brand-600'], ['Break', sum ? dur(sum.breakMin) : '—', Coffee, 'text-amber-600']].map(([l, v, I, c]) => (
            <div key={l} className="rounded-2xl bg-slate-50 border border-slate-100 p-3">
              <p className="text-[10px] font-bold text-slate-500 uppercase flex items-center gap-1"><I size={11} className={c} /> {l}</p>
              <p className="text-lg font-heading font-extrabold text-slate-900 tabular-nums mt-0.5">{v}</p>
            </div>
          ))}
        </div>
        <div className="lg:w-56">
          {dayMark && !sum ? (
            <div className={`rounded-2xl p-4 text-center ${DAY_KIND[dayMark.kind].cell} border`}>
              <p className={`text-lg font-heading font-extrabold ${dayMark.kind === 'LEAVE' ? 'text-sky-700' : 'text-violet-700'}`}>Today: {DAY_KIND[dayMark.kind].label}</p>
              {dayMark.note && <p className="text-xs text-slate-600">{dayMark.note}</p>}
              {!dayMark.by_admin && <button onClick={() => onMark(todayIST(), dayMark)} className="text-xs font-semibold text-brand-700 mt-1 hover:underline">Change / remove</button>}
            </div>
          ) : working
            ? <button disabled={busy} onClick={() => act(checkOut, 'Checked out')} className="w-full py-4 rounded-2xl bg-red-600 hover:bg-red-700 text-white font-heading font-extrabold text-lg flex items-center justify-center gap-2 shadow-lg shadow-red-600/20 active:scale-[.98] disabled:opacity-60"><LogOut size={20} /> Check out</button>
            : <button disabled={busy} onClick={() => act(checkIn, sum ? 'Checked in again' : 'Checked in — have a good day!')} className="w-full py-4 rounded-2xl bg-emerald-600 hover:bg-emerald-700 text-white font-heading font-extrabold text-lg flex items-center justify-center gap-2 shadow-lg shadow-emerald-600/20 active:scale-[.98] disabled:opacity-60"><LogIn size={20} /> {sum ? 'Check in again' : 'Check in'}</button>}
          {!(dayMark && !sum) && <p className="text-[11px] text-slate-400 text-center mt-2">{working ? 'Going for lunch or out? Check out, then check in again.' : 'Only today can be marked. A missed day can be added by the Super Admin.'}</p>}
          {!working && !sum && <button onClick={() => onMark(todayIST(), dayMark)} className="w-full mt-2 btn-secondary text-xs justify-center"><Palmtree size={13} /> Leave / Holiday</button>}
        </div>
      </div>
      {sum?.sessions.length > 0 && (
        <div className="mt-4 flex flex-wrap gap-2">
          {sum.sessions.map((s, i) => (
            <span key={s.id} className="text-xs rounded-lg bg-slate-50 border border-slate-200 px-2.5 py-1 tabular-nums">
              <b className="text-slate-500 mr-1">#{i + 1}</b>{timeIST(s.check_in)} → {s.check_out ? timeIST(s.check_out) : <span className="text-emerald-600 font-semibold">now</span>}
            </span>
          ))}
        </div>
      )}
    </div>
  )
}

/** Month calendar. Past days without attendance are locked (blurred) — only the admin can add them. */
function MonthCalendar({ month, setMonth, rows, marks = new Map(), onDay }) {
  const today = todayIST()
  const days = byDay(rows)
  const end = monthEnd(month)
  const first = new Date(`${month}T00:00:00Z`).getUTCDay()
  const cells = [...Array(first).fill(null), ...Array.from({ length: +end.slice(8) }, (_, i) => `${month.slice(0, 8)}${pad(i + 1)}`)]
  const present = [...days.keys()].filter((d) => d <= today).length
  const leaves = [...marks.values()].filter((m) => m.kind === 'LEAVE').length
  const totalMin = [...days.entries()].reduce((a, [d, s]) => a + (daySummary(s, d === today)?.workedMin || 0), 0)
  return (
    <div className="card p-4 sm:p-5">
      <div className="flex items-center gap-2 mb-4">
        <button onClick={() => setMonth(addMonths(month, -1))} className="p-2 rounded-lg hover:bg-slate-100"><ChevronLeft size={16} /></button>
        <p className="font-heading font-bold text-slate-900 flex-1 text-center sm:text-left">{monthTitle(month)}</p>
        <span className="hidden sm:inline text-xs text-slate-500 mr-2"><b className="text-slate-800">{present}</b> days present · <b className="text-slate-800">{dur(totalMin)}</b> worked · <b className="text-slate-800">{leaves}</b> leave</span>
        <button onClick={() => setMonth(addMonths(month, 1))} disabled={addMonths(month, 1) > today} className="p-2 rounded-lg hover:bg-slate-100 disabled:opacity-30"><ChevronRight size={16} /></button>
      </div>
      <div className="grid grid-cols-7 gap-1.5 text-center">
        {WEEK.map((w) => <p key={w} className={`text-[10px] font-bold uppercase ${w === 'Sun' ? 'text-red-400' : 'text-slate-400'}`}>{w}</p>)}
        {cells.map((d, i) => {
          if (!d) return <div key={`e${i}`} />
          const sum = daySummary(days.get(d), d === today)
          const future = d > today
          const mark = !sum && marks.get(d)
          const missed = !sum && !mark && d < today
          const sunday = new Date(`${d}T00:00:00Z`).getUTCDay() === 0
          return (
            <button key={d} onClick={() => onDay?.(d, mark)} disabled={!onDay || d < today} title={missed ? 'No attendance — locked. Only the Super Admin can add it.' : ''}
              className={`relative min-h-[64px] rounded-xl border p-1.5 text-left transition ${d === today ? 'border-brand-400 ring-2 ring-brand-500/20' : 'border-slate-100'}
                ${future && !mark ? 'opacity-35' : ''} ${mark ? DAY_KIND[mark.kind].cell : sum ? (sum.missedOut ? 'bg-red-50' : 'bg-emerald-50/70') : missed ? (sunday ? 'bg-slate-50' : 'bg-slate-100') : 'bg-white'} ${onDay ? 'hover:border-brand-300' : 'cursor-default'}`}>
              <span className={`text-xs font-bold ${sunday ? 'text-red-500' : 'text-slate-700'}`}>{+d.slice(8)}</span>
              {sum && <>
                <span className="block text-[10px] font-bold text-emerald-700 tabular-nums mt-0.5">{dur(sum.workedMin)}</span>
                <span className="block text-[9px] text-slate-500 tabular-nums truncate">{timeIST(sum.first).replace(' ', '')}–{sum.last && !sum.open ? timeIST(sum.last).replace(' ', '') : sum.missedOut ? '?' : 'now'}</span>
                {sum.missedOut && <span className="block text-[9px] font-bold text-red-600">No check-out</span>}
                {sum.byAdmin && <ShieldCheck size={10} className="absolute top-1.5 right-1.5 text-violet-500" />}
              </>}
              {mark && <span className={`block mt-1 text-[10px] font-bold px-1.5 py-0.5 rounded w-fit ${DAY_KIND[mark.kind].chip}`}>{DAY_KIND[mark.kind].label}</span>}
              {missed && (
                <span className="absolute inset-0 rounded-xl backdrop-blur-[1.5px] flex flex-col items-center justify-center text-slate-400">
                  <Lock size={13} /><span className="text-[9px] font-semibold mt-0.5">{sunday ? 'Sunday' : 'Missed'}</span>
                </span>
              )}
            </button>
          )
        })}
      </div>
      <div className="flex flex-wrap gap-x-4 gap-y-1 mt-3 text-[11px] text-slate-500">
        <span className="flex items-center gap-1"><span className="w-3 h-3 rounded bg-emerald-100" /> Present</span>
        <span className="flex items-center gap-1"><Lock size={11} /> Missed — locked, only Super Admin can add</span>
        <span className="flex items-center gap-1"><span className="w-3 h-3 rounded bg-red-100" /> No check-out</span>
        <span className="flex items-center gap-1"><span className="w-3 h-3 rounded bg-sky-100" /> Leave</span>
        <span className="flex items-center gap-1"><span className="w-3 h-3 rounded bg-violet-100" /> Holiday</span>
        {onDay && <span>· Tap today or a later day to mark Leave / Holiday</span>}
        <span className="flex items-center gap-1"><ShieldCheck size={11} className="text-violet-500" /> Added / changed by Super Admin</span>
      </div>
    </div>
  )
}

/** Admin: add / edit / delete one person's check-ins for one date */
function EditDayModal({ person, date, sessions, mark, onClose }) {
  const { toast } = useToast()
  const askPassword = usePasswordConfirm()
  const { refresh } = useAttendanceActions()
  const [list, setList] = useState(() => (sessions.length ? sessions : mark ? [] : [null]).map((s) => ({ id: s?.id || null, in: s ? hhmmIST(s.check_in) : '09:30', out: s?.check_out ? hhmmIST(s.check_out) : (s ? '' : '18:30'), note: s?.note || '' })))
  const [busy, setBusy] = useState(false)
  const { adminDay } = useAttendanceActions()
  const setMark = async (k) => {
    try { await adminDay(person.id, date, k, null); toast(k ? `${person.name} · ${fmtDate(date)}: ${DAY_KIND[k].label}` : 'Cleared', 'success'); onClose() }
    catch (e) { toast(notReadyMsg(e), 'error') }
  }
  const set = (i, k) => (e) => setList((l) => l.map((x, j) => (j === i ? { ...x, [k]: e.target.value } : x)))
  const save = async () => {
    setBusy(true)
    try {
      for (const s of list) {
        if (!s.in) throw new Error('Enter the check-in time')
        const inTs = tsFromIST(date, s.in)
        let outTs = s.out ? tsFromIST(date, s.out) : null
        if (outTs && outTs <= inTs) throw new Error(`Check-out ${s.out} must be after check-in ${s.in}`)
        await rpc('att_admin_save', { p_id: s.id, p_user: person.id, p_date: date, p_in: inTs, p_out: outTs, p_note: s.note || null })
      }
      toast(`${person.name} · ${fmtDate(date)} saved`, 'success'); refresh(); onClose()
    } catch (e) { toast(errMsg(e), 'error') } finally { setBusy(false) }
  }
  const remove = async (i) => {
    const s = list[i]
    if (!s.id) return setList((l) => l.filter((_, j) => j !== i))
    if (!(await askPassword({ title: 'Delete this check-in?', message: `${person.name} · ${fmtDate(date)} · ${s.in} → ${s.out || 'no check-out'}` }))) return
    try { await rpc('att_admin_delete', { p_id: s.id }); setList((l) => l.filter((_, j) => j !== i)); refresh(); toast('Deleted', 'success') } catch (e) { toast(errMsg(e), 'error') }
  }
  return (
    <Modal title={`${person.name} · ${fmtDate(date)}`} subtitle="Super Admin only — times are India time. Several rows = check-in again after a break." onClose={onClose}>
      <div className="space-y-3">
        <div className="rounded-xl bg-slate-50 border border-slate-200 p-3 flex flex-wrap items-center gap-2">
          <span className="text-xs font-semibold text-slate-600 mr-1">Not working this day:</span>
          <button onClick={() => setMark('LEAVE')} className={`text-xs font-bold px-3 py-1.5 rounded-lg border ${mark?.kind === 'LEAVE' ? 'bg-sky-600 text-white border-sky-600' : 'border-sky-300 text-sky-700 bg-white'}`}><Palmtree size={12} className="inline -mt-0.5" /> Leave</button>
          <button onClick={() => setMark('HOLIDAY')} className={`text-xs font-bold px-3 py-1.5 rounded-lg border ${mark?.kind === 'HOLIDAY' ? 'bg-violet-600 text-white border-violet-600' : 'border-violet-300 text-violet-700 bg-white'}`}><PartyPopper size={12} className="inline -mt-0.5" /> Holiday</button>
          {mark && <button onClick={() => setMark(null)} className="text-xs font-semibold text-red-600 ml-auto">Clear {DAY_KIND[mark.kind].label.toLowerCase()}</button>}
        </div>
        <p className="text-xs font-semibold text-slate-600">Check-in / check-out</p>
        {list.map((s, i) => (
          <div key={i} className="rounded-xl border border-slate-200 p-3 grid grid-cols-[1fr_1fr_auto] gap-2 items-end">
            <Field label={`Check-in ${list.length > 1 ? `#${i + 1}` : ''}`}><input type="time" className="input" value={s.in} onChange={set(i, 'in')} /></Field>
            <Field label="Check-out"><input type="time" className="input" value={s.out} onChange={set(i, 'out')} /></Field>
            <button onClick={() => remove(i)} className="p-2.5 mb-0.5 rounded-lg text-slate-400 hover:text-red-600 hover:bg-red-50" title="Delete"><Trash2 size={15} /></button>
            <input className="input col-span-3 py-1.5 text-xs" placeholder="Note (optional), e.g. forgot to check in" value={s.note} onChange={set(i, 'note')} />
          </div>
        ))}
        <button onClick={() => setList((l) => [...l, { id: null, in: '', out: '', note: '' }])} className="btn-secondary text-xs"><Plus size={13} /> Add another check-in</button>
        <div className="flex justify-end gap-2 pt-2">
          <button onClick={onClose} className="btn-secondary text-xs">Cancel</button>
          <button onClick={save} disabled={busy || !list.length} className="btn-primary text-xs">{busy ? 'Saving…' : 'Save'}</button>
        </div>
      </div>
    </Modal>
  )
}

/** Admin: everyone's attendance for one date + month export */
function TeamView() {
  const { toast } = useToast()
  const [date, setDate] = useState(todayIST())
  const [edit, setEdit] = useState(null)
  const [busy, setBusy] = useState(false)
  const now = useNow(30_000)
  const { data: people = [] } = useQuery({
    queryKey: ['office-people'],
    queryFn: async () => {
      const { data, error } = await supabase.from('profiles').select('id, name, login, role, is_active').in('role', ['ADMIN', 'STAFF']).order('name')   // the Super Admin (founder) is not tracked
      if (error) throw error
      return data.filter((p) => p.is_active)
    },
  })
  const { data: rows = [] } = useQuery({
    queryKey: ['attendance', 'team', date],
    refetchInterval: 60_000,
    queryFn: async () => {
      const { data, error } = await supabase.from('office_attendance').select('*').eq('work_date', date).order('check_in')
      if (error) throw error
      return data
    },
  })
  const { data: marks = new Map() } = useQuery({
    queryKey: ['attendance', 'team-days', date],
    queryFn: async () => {
      const { data, error } = await supabase.from('office_day_status').select('*').eq('day', date)
      return error ? new Map() : new Map(data.map((d) => [d.user_id, d]))
    },
  })
  const { adminDay } = useAttendanceActions()
  const holidayAll = async () => {
    const note = prompt(`Holiday for all office staff on ${fmtDate(date)}? Type the reason (e.g. Pongal):`, '')
    if (note === null) return
    try { const n = await adminDay(null, date, 'HOLIDAY', note); toast(`${fmtDate(date)}: holiday for ${n} staff`, 'success') } catch (e) { toast(notReadyMsg(e), 'error') }
  }
  const per = useMemo(() => { const m = new Map(); for (const r of rows) { if (!m.has(r.user_id)) m.set(r.user_id, []); m.get(r.user_id).push(r) } return m }, [rows])
  const isToday = date === todayIST()
  const present = people.filter((p) => per.has(p.id)).length
  const off = people.filter((p) => !per.has(p.id) && marks.has(p.id)).length

  const exportMonth = async () => {
    setBusy(true)
    try {
      const from = monthStart(date), to = monthEnd(date)
      const { data, error } = await supabase.from('office_attendance').select('*').gte('work_date', from).lte('work_date', to).order('check_in')
      if (error) throw error
      const dm = await supabase.from('office_day_status').select('*').gte('day', from).lte('day', to)
      const markOf = new Map((dm.data || []).map((x) => [`${x.user_id}|${x.day}`, x]))
      const out = []
      for (const p of people) {
        const mine = byDay(data.filter((r) => r.user_id === p.id))
        for (let d = from; d <= to && d <= todayIST(); d = new Date(Date.parse(`${d}T00:00:00Z`) + 864e5).toISOString().slice(0, 10)) {
          const s = daySummary(mine.get(d), d === todayIST())
          out.push({ Name: p.name, Date: fmtDate(d), Day: WEEK[new Date(`${d}T00:00:00Z`).getUTCDay()], Status: s ? (s.missedOut ? 'No check-out' : 'Present') : markOf.get(`${p.id}|${d}`) ? DAY_KIND[markOf.get(`${p.id}|${d}`).kind].label : 'Absent',
            Note: markOf.get(`${p.id}|${d}`)?.note || '',
            'First in': s ? timeIST(s.first) : '', 'Last out': s && s.last && !s.open ? timeIST(s.last) : '', Worked: s ? dur(s.workedMin) : '', 'Worked (hours)': s ? +(s.workedMin / 60).toFixed(2) : 0,
            Break: s ? dur(s.breakMin) : '', 'Check-ins': s ? s.sessions.length : 0, 'By admin': s?.byAdmin ? 'Yes' : '' })
        }
      }
      downloadXlsx(`attendance-${date.slice(0, 7)}.xlsx`, [{ name: 'Attendance', rows: out }])
    } catch (e) { toast(errMsg(e), 'error') } finally { setBusy(false) }
  }

  return (
    <>
    {edit && <EditDayModal {...edit} date={date} onClose={() => setEdit(null)} />}
    <div className="card p-0 overflow-hidden">
      <div className="px-4 py-3 border-b border-slate-100 flex flex-wrap items-center gap-3">
        <p className="font-heading font-bold text-slate-900 flex items-center gap-2 flex-1"><Users size={16} className="text-brand-600" /> Office staff · <span className="text-slate-500 font-medium">{present} of {people.length} present{off ? ` · ${off} on leave / holiday` : ''}</span></p>
        <DateInput className="input w-auto py-2" value={date} max={todayIST()} onChange={(e) => e.target.value && setDate(e.target.value)} />
        <button onClick={holidayAll} className="btn-secondary text-xs text-violet-700"><PartyPopper size={13} /> Holiday for all</button>
        <button onClick={exportMonth} disabled={busy} className="btn-secondary text-xs"><FileDown size={13} /> {monthTitle(monthStart(date))} Excel</button>
      </div>
      <div className="overflow-x-auto">
        <table className="w-full">
          <thead><tr>{['Name', 'Status', 'First in', 'Last out', 'Worked', 'Break', 'Check-ins', ''].map((h) => <th key={h} className="th">{h}</th>)}</tr></thead>
          <tbody>
            {people.map((p) => {
              const s = daySummary(per.get(p.id), isToday, now)
              const mk = !s && marks.get(p.id)
              return (
                <tr key={p.id} className="table-row">
                  <td className="td"><b className="text-slate-800">{p.name}</b><span className="block text-[11px] text-slate-400">{p.role === 'ADMIN' ? 'Admin' : 'Staff'}</span></td>
                  <td className="td">{s ? (s.open && isToday ? <span className="inline-flex px-2 py-0.5 rounded-full text-xs font-semibold bg-emerald-100 text-emerald-700">Working</span> : s.missedOut ? <span className="inline-flex px-2 py-0.5 rounded-full text-xs font-semibold bg-red-100 text-red-700">No check-out</span> : <span className="inline-flex px-2 py-0.5 rounded-full text-xs font-semibold bg-slate-100 text-slate-700">Present</span>)
                    : mk ? <span className={`inline-flex px-2 py-0.5 rounded-full text-xs font-semibold ${DAY_KIND[mk.kind].chip}`}>{DAY_KIND[mk.kind].label}{mk.note ? ` · ${mk.note}` : ''}</span>
                    : <span className="inline-flex px-2 py-0.5 rounded-full text-xs font-semibold bg-amber-100 text-amber-800">{isToday ? 'Not in yet' : 'Absent'}</span>}
                    {s?.byAdmin && <ShieldCheck size={12} className="inline ml-1 text-violet-500" title="Added / changed by Super Admin" />}</td>
                  <td className="td tabular-nums">{s ? timeIST(s.first) : '—'}</td>
                  <td className="td tabular-nums">{s && s.last && !s.open ? timeIST(s.last) : '—'}</td>
                  <td className="td tabular-nums font-semibold">{s ? dur(s.workedMin) : '—'}</td>
                  <td className="td tabular-nums text-slate-500">{s ? dur(s.breakMin) : '—'}</td>
                  <td className="td text-slate-500">{s?.sessions.length || 0}</td>
                  <td className="td text-right"><button onClick={() => setEdit({ person: p, sessions: per.get(p.id) || [], mark: marks.get(p.id) })} className="btn-secondary text-xs py-1.5">{s ? <><Pencil size={12} /> Edit</> : <><Plus size={12} /> Add</>}</button></td>
                </tr>
              )
            })}
            {!people.length && <tr><td colSpan={8} className="px-4 py-8 text-center text-sm text-slate-400">No office users</td></tr>}
          </tbody>
        </table>
      </div>
    </div>
    </>
  )
}

export default function AttendancePage() {
  const { user, isSuperAdmin: isAdmin } = useAuth()   // Super Admin: everyone's attendance; Admin + Staff: their own
  const [month, setMonth] = useState(monthStart(todayIST()))
  const { data, isLoading, error } = useMyAttendance(user?.id, month, monthEnd(month) > todayIST() ? todayIST() : monthEnd(month))
  const { data: today } = useMyAttendance(user?.id)
  const { data: marks = new Map() } = useMyDayStatus(user?.id, month, addMonths(todayIST(), 3))
  const [markDay, setMarkDay] = useState(null)   // { date, current }

  if (isAdmin) {
    return (
      <div className="space-y-4">
        <div>
          <h1 className="text-2xl font-heading font-extrabold text-slate-900 flex items-center gap-2"><Clock size={22} className="text-brand-600" /> Attendance</h1>
          <p className="text-sm text-slate-500 mt-0.5">Office staff check in / check out and mark Leave or Holiday. Only you (Super Admin) can add or change a past day.</p>
        </div>
        {error || data?.ready === false ? <div className="card p-6 text-center text-sm text-slate-500">Run <b>{ATT_SQL}</b> in Supabase → SQL Editor, then reload.</div> : <TeamView />}
      </div>
    )
  }
  if (error || data?.ready === false) {
    return (
      <div className="card p-8 text-center max-w-lg mx-auto">
        <AlertTriangle className="mx-auto text-amber-500" />
        <p className="font-semibold text-slate-800 mt-2">Attendance is not set up on the server yet</p>
        <p className="text-sm text-slate-500 mt-1">{error && !attNotSetUp(error) ? errMsg(error) : <>Run <b>{ATT_SQL}</b> in Supabase → SQL Editor, then reload.</>}</p>
      </div>
    )
  }
  return (
    <div className="space-y-4">
      <div className="flex flex-col sm:flex-row sm:items-center justify-between gap-3">
        <div>
          <h1 className="text-2xl font-heading font-extrabold text-slate-900 flex items-center gap-2"><Clock size={22} className="text-brand-600" /> Attendance</h1>
          <p className="text-sm text-slate-500 mt-0.5">Office staff check in when they arrive and check out when they leave. Only today can be marked.</p>
        </div>
      </div>
      {markDay && <MarkDayModal date={markDay.date} current={markDay.current} onClose={() => setMarkDay(null)} />}
      <TodayCard rows={today?.rows || []} dayMark={marks.get(todayIST())} onMark={(date, current) => setMarkDay({ date, current })} />
      {isLoading ? <div className="card p-8 text-center text-sm text-slate-400">Loading…</div>
        : <MonthCalendar month={month} setMonth={setMonth} rows={data?.rows || []} marks={marks} onDay={(d, mark) => setMarkDay({ date: d, current: mark || marks.get(d) })} />}
    </div>
  )
}
