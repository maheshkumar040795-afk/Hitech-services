import { useQuery, useQueryClient } from '@tanstack/react-query'
import { supabase, rpc } from './supabase'
import { todayIST } from './format'

export const ATT_SQL = 'update-2026-12-attendance.sql'
export const attNotSetUp = (e) => ['42P01', 'PGRST205', 'PGRST202'].includes(e?.code) || /office_attendance|att_check/.test(e?.message || '')

/** '09:32 AM' in India time */
export const timeIST = (ts) => (ts ? new Date(ts).toLocaleTimeString('en-IN', { hour: '2-digit', minute: '2-digit', hour12: true, timeZone: 'Asia/Kolkata' }).toUpperCase() : '—')
/** 'HH:MM' (24 h, India time) for a time input */
export const hhmmIST = (ts) => (ts ? new Date(ts).toLocaleTimeString('en-GB', { hour: '2-digit', minute: '2-digit', hour12: false, timeZone: 'Asia/Kolkata' }) : '')
/** date 'yyyy-mm-dd' + 'HH:MM' (India time) → ISO timestamp */
export const tsFromIST = (date, hhmm) => (date && hhmm ? new Date(`${date}T${hhmm}:00+05:30`).toISOString() : null)
/** minutes → '7h 05m' */
export const dur = (min) => {
  if (min === null || min === undefined) return '—'
  const m = Math.max(0, Math.round(min))
  return `${Math.floor(m / 60)}h ${String(m % 60).padStart(2, '0')}m`
}

/**
 * Summary of one person's day from its sessions.
 * worked = sum of finished sessions (+ the running one up to `now` when it is today),
 * breakMin = gaps between sessions, open = a session without check-out.
 */
export function daySummary(sessions, isToday, now = Date.now()) {
  const s = [...(sessions || [])].sort((a, b) => a.check_in.localeCompare(b.check_in))
  if (!s.length) return null
  let worked = 0, gaps = 0, open = false
  s.forEach((x, i) => {
    const a = Date.parse(x.check_in)
    const b = x.check_out ? Date.parse(x.check_out) : isToday ? now : null
    if (!x.check_out) open = true
    if (b) worked += (b - a) / 60000
    if (i > 0 && s[i - 1].check_out) gaps += Math.max(0, (a - Date.parse(s[i - 1].check_out)) / 60000)
  })
  const last = s[s.length - 1]
  return {
    sessions: s, first: s[0].check_in, last: last.check_out, open, workedMin: worked, breakMin: gaps,
    missedOut: open && !isToday, byAdmin: s.some((x) => x.by_admin),
  }
}

/** my own attendance between two dates (default: today) */
export function useMyAttendance(userId, from = todayIST(), to = todayIST()) {
  return useQuery({
    queryKey: ['attendance', 'me', userId, from, to],
    enabled: !!userId,
    refetchInterval: 60_000,
    queryFn: async () => {
      const { data, error } = await supabase.from('office_attendance').select('*')
        .eq('user_id', userId).gte('work_date', from).lte('work_date', to).order('check_in')
      if (error) { if (attNotSetUp(error)) return { ready: false, rows: [] }; throw error }
      return { ready: true, rows: data }
    },
  })
}

/** Leave / Holiday marks between two dates: Map day → { kind, note, by_admin } (empty until the SQL is run) */
export function useMyDayStatus(userId, from, to) {
  return useQuery({
    queryKey: ['attendance', 'days', userId, from, to],
    enabled: !!userId,
    queryFn: async () => {
      const { data, error } = await supabase.from('office_day_status').select('*').eq('user_id', userId).gte('day', from).lte('day', to)
      if (error) return new Map()
      return new Map(data.map((d) => [d.day, d]))
    },
  })
}
export const DAY_KIND = {
  LEAVE: { label: 'Leave', chip: 'bg-sky-100 text-sky-700', cell: 'bg-sky-50 border-sky-200' },
  HOLIDAY: { label: 'Holiday', chip: 'bg-violet-100 text-violet-700', cell: 'bg-violet-50 border-violet-200' },
}

export function useAttendanceActions() {
  const qc = useQueryClient()
  const done = () => qc.invalidateQueries({ queryKey: ['attendance'] })
  return {
    checkIn: async () => { const r = await rpc('att_check_in'); done(); return r },
    checkOut: async () => { const r = await rpc('att_check_out'); done(); return r },
    markDay: async (date, kind, note) => { await rpc('att_mark_day', { p_date: date, p_kind: kind, p_note: note || null }); done() },
    adminDay: async (userId, date, kind, note) => { const n = await rpc('att_admin_day', { p_user: userId, p_date: date, p_kind: kind, p_note: note || null }); done(); return n },
    refresh: done,
  }
}
