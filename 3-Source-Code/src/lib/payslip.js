// Helpers for the Payslip generator (Super Admin)

const ONES = ['', 'One', 'Two', 'Three', 'Four', 'Five', 'Six', 'Seven', 'Eight', 'Nine', 'Ten', 'Eleven', 'Twelve',
  'Thirteen', 'Fourteen', 'Fifteen', 'Sixteen', 'Seventeen', 'Eighteen', 'Nineteen']
const TENS = ['', '', 'Twenty', 'Thirty', 'Forty', 'Fifty', 'Sixty', 'Seventy', 'Eighty', 'Ninety']
const two = (n) => (n < 20 ? ONES[n] : `${TENS[Math.floor(n / 10)]}${n % 10 ? ` ${ONES[n % 10]}` : ''}`)
const three = (n) => `${n >= 100 ? `${ONES[Math.floor(n / 100)]} Hundred${n % 100 ? ' ' : ''}` : ''}${n % 100 ? two(n % 100) : ''}`

/** 15250.5 → 'Rupees Fifteen Thousand Two Hundred Fifty and Fifty Paise Only' (Indian numbering: lakh, crore) */
export function rupeesInWords(amount) {
  const v = Math.round(Math.max(0, Number(amount) || 0) * 100)
  let r = Math.floor(v / 100)
  const p = v % 100
  if (!r && !p) return 'Rupees Zero Only'
  const parts = []
  const crore = Math.floor(r / 1e7); r %= 1e7
  const lakh = Math.floor(r / 1e5); r %= 1e5
  const thousand = Math.floor(r / 1e3); r %= 1e3
  if (crore) parts.push(`${three(crore)} Crore`)
  if (lakh) parts.push(`${two(lakh)} Lakh`)
  if (thousand) parts.push(`${two(thousand)} Thousand`)
  if (r) parts.push(three(r))
  return `Rupees ${parts.join(' ') || 'Zero'}${p ? ` and ${two(p)} Paise` : ''} Only`
}

export const DEFAULT_EARNINGS = [
  { label: 'Basic Salary', amount: 0 },
  { label: 'House Rent Allowance (HRA)', amount: 0 },
  { label: 'Conveyance Allowance', amount: 0 },
  { label: 'Special Allowance', amount: 0 },
]
export const DEFAULT_DEDUCTIONS = [
  { label: 'Provident Fund (PF)', amount: 0 },
  { label: 'ESI', amount: 0 },
  { label: 'Professional Tax', amount: 0 },
  { label: 'Salary Advance', amount: 0 },
]
export const LOP_LABEL = 'Loss of Pay (LOP)'

export const sumLines = (lines) => (lines || []).reduce((a, l) => a + (Number(l.amount) || 0), 0)
export const round2 = (n) => Math.round((Number(n) || 0) * 100) / 100

const pad = (n) => String(n).padStart(2, '0')
export const daysIn = (month) => { const [y, m] = month.split('-').map(Number); return new Date(Date.UTC(y, m, 0)).getUTCDate() }
export const monthLabel = (month) => new Date(`${month}T00:00:00Z`).toLocaleDateString('en-IN', { month: 'long', year: 'numeric', timeZone: 'UTC' })

/**
 * Attendance of one person for a month → counts.
 * absent = working days (not Sunday, not Holiday) up to `today` with no check-in and no Leave.
 */
export function attendanceCounts(month, sessions, marks, today) {
  const n = daysIn(month)
  const present = new Set(sessions.map((s) => s.work_date))
  const mark = new Map(marks.map((m) => [m.day, m.kind]))
  let sundays = 0, holidays = 0, leave = 0, absent = 0, counted = 0
  for (let d = 1; d <= n; d++) {
    const day = `${month.slice(0, 8)}${pad(d)}`
    if (day > today) break
    counted++
    const sun = new Date(`${day}T00:00:00Z`).getUTCDay() === 0
    if (present.has(day)) continue
    if (mark.get(day) === 'HOLIDAY') { holidays++; continue }
    if (mark.get(day) === 'LEAVE') { leave++; continue }
    if (sun) { sundays++; continue }
    absent++
  }
  return { days: n, counted, present: present.size, leave, holidays, sundays, absent, complete: counted === n }
}

/** Load html2canvas + jsPDF once (same libraries the ID card generator uses) */
const loaded = {}
const loadScript = (src) => (loaded[src] ||= new Promise((ok, fail) => {
  const s = document.createElement('script'); s.src = src; s.onload = ok; s.onerror = () => { delete loaded[src]; fail(new Error('Could not load the PDF tool — check the internet')) }
  document.head.appendChild(s)
}))
export async function downloadPdf(node, filename) {
  await Promise.all([
    loadScript('https://cdnjs.cloudflare.com/ajax/libs/html2canvas/1.4.1/html2canvas.min.js'),
    loadScript('https://cdnjs.cloudflare.com/ajax/libs/jspdf/2.5.1/jspdf.umd.min.js'),
  ])
  const canvas = await window.html2canvas(node, { scale: 2, backgroundColor: '#ffffff', useCORS: true })
  const pdf = new window.jspdf.jsPDF({ unit: 'mm', format: 'a4' })
  const w = 210, h = (canvas.height * w) / canvas.width
  pdf.addImage(canvas.toDataURL('image/jpeg', 0.95), 'JPEG', 0, 0, w, Math.min(h, 297))
  pdf.save(filename)
}
