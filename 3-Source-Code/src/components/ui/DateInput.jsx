import { useRef } from 'react'
import { CalendarDays } from 'lucide-react'
import { fmtDate } from '../../lib/format'

/**
 * Date field that always SHOWS DD-MM-YYYY (e.g. 04-12-2026).
 * A plain <input type="date"> shows the browser's own format (mm/dd/yyyy on an English-US
 * Chrome), so the real date input sits invisibly on top and only opens the calendar.
 * value / onChange are the same as a date input ('yyyy-mm-dd').
 */
export default function DateInput({ value, onChange, className = '', placeholder = 'dd-mm-yyyy', disabled, ...rest }) {
  const ref = useRef(null)
  const open = () => {
    const el = ref.current
    if (!el || disabled) return
    try { el.showPicker() } catch { el.focus() }
  }
  return (
    <span onClick={open} className={`relative inline-flex items-center gap-1.5 ${disabled ? 'opacity-60' : 'cursor-pointer'} ${className}`}>
      <span className={`whitespace-nowrap tabular-nums ${value ? '' : 'text-slate-400'}`}>{value ? fmtDate(value) : placeholder}</span>
      <CalendarDays size={13} className="ml-auto text-slate-400 flex-shrink-0" />
      <input ref={ref} type="date" value={value || ''} onChange={onChange} disabled={disabled} {...rest}
        className="absolute inset-0 w-full h-full opacity-0 cursor-pointer [color-scheme:light]" />
    </span>
  )
}
