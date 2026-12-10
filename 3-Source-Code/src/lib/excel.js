import * as XLSX from 'xlsx'

// Header name (any case / spacing) → field. First match wins.
const FIELD_ALIASES = {
  order_date:    ['DATE', 'ORDERDATE'],
  state:         ['STATE'],
  vendor_name:   ['VENDORNAME', 'VENDOR', 'SELLERNAME', 'SELLER'],
  order_id:      ['SERVICEORDERID', 'SERVICEORDERNO', 'ORDERID', 'ORDERNO', 'ORDERNUMBER'],
  customer_name: ['CUSTOMERNAME', 'CUSTOMER', 'NAME'],
  phone_no:      ['PHONENO', 'PHONE', 'MOBILE', 'MOBILENO', 'CONTACT', 'PHONENUMBER'],
  service:       ['SERVICE', 'PRODUCTNAME', 'PRODUCT'],
  brand:         ['BRAND'],
  product_type:  ['PRODUCTTYPE', 'CATEGORY', 'APPLIANCE', 'APPLIANCETYPE'],
  location:      ['LOCATION', 'CITY', 'AREA'],
  address:       ['ADDRESS', 'FULLADDRESS'],
  location_url:  ['LOCATIONURL', 'GOOGLELOCATION', 'GOOGLELOCATIONURL', 'GOOGLEMAP', 'GOOGLEMAPS', 'GOOGLEMAPLINK', 'MAPLINK', 'MAPURL', 'MAP', 'LOCATIONLINK'],
  pin_code:      ['PINCODE', 'PIN', 'POSTALCODE', 'ZIPCODE'],
  technician:    ['TECHNICIAN', 'TECHNICIANNAME', 'TECH'],
  status:        ['STATUS'],
  comments:      ['COMMENTS', 'COMMENT', 'REMARKS'],
}
const norm = (h) => String(h || '').toUpperCase().replace(/[^A-Z0-9]/g, '')

const pad = (n) => String(n).padStart(2, '0')

/**
 * Excel date cell → 'yyyy-mm-dd' or ''.
 * Text dates are DAY first (DD-MM-YYYY / DD/MM/YYYY, as typed in India): '04/12/2026' = 4 December 2026.
 * Only when the second part cannot be a month (e.g. '12/25/2026') is it read as month first.
 * Real Excel date cells (numbers) are exact and need no guessing.
 */
export function toISODate(v) {
  if (v === null || v === undefined || v === '') return ''
  if (typeof v === 'number') {
    const d = XLSX.SSF.parse_date_code(v)
    return d ? `${d.y}-${pad(d.m)}-${pad(d.d)}` : ''
  }
  if (v instanceof Date && !isNaN(v)) return `${v.getFullYear()}-${pad(v.getMonth() + 1)}-${pad(v.getDate())}`
  const s = String(v).trim()
  let m = s.match(/^(\d{4})[-/.](\d{1,2})[-/.](\d{1,2})/)            // 2026-12-04
  if (m) return `${m[1]}-${pad(m[2])}-${pad(m[3])}`
  const MON = { jan: 1, feb: 2, mar: 3, apr: 4, may: 5, jun: 6, jul: 7, aug: 8, sep: 9, oct: 10, nov: 11, dec: 12 }
  m = s.match(/^(\d{1,2})[-/. ]([a-z]{3})[a-z]*[-/., ]+(\d{2,4})/i)      // 04-Dec-2026, 4 December 2026
  if (m && MON[m[2].toLowerCase()]) {
    const y = +m[3] < 100 ? 2000 + +m[3] : +m[3]
    return `${y}-${pad(MON[m[2].toLowerCase()])}-${pad(m[1])}`
  }
  m = s.match(/^(\d{1,2})[-/.](\d{1,2})[-/.](\d{2,4})(?:\s|$)/)      // 04-12-2026 / 04/12/2026
  if (m) {
    let [, a, b, y] = m
    a = +a; b = +b; y = +y < 100 ? 2000 + +y : +y
    let day = a, month = b
    if (b > 12 && a <= 12) { day = b; month = a }   // 12/25/2026 can only be month first
    if (month < 1 || month > 12 || day < 1 || day > 31) return ''
    return `${y}-${pad(month)}-${pad(day)}`
  }
  return ''
}

/** Read the first sheet of an .xlsx/.xls/.csv file → normalised order rows */
export async function parseOrdersFile(file) {
  return parseOrdersBuffer(await file.arrayBuffer())
}

/** Same as parseOrdersFile, for file bytes that did not come from a file picker (Google Sheet import) */
export function parseOrdersBuffer(buffer) {
  // raw: CSV / Google Sheet dates stay text, so '04/12/2026' is read day-first (SheetJS would read it US month-first)
  const wb = XLSX.read(buffer, { type: 'array', raw: true })
  const ws = wb.Sheets[wb.SheetNames[0]]
  const raw = XLSX.utils.sheet_to_json(ws, { defval: '', raw: true })
  if (!raw.length) throw new Error('The sheet has no data rows')

  const headers = Object.keys(raw[0])
  const colFor = {}
  for (const [field, aliases] of Object.entries(FIELD_ALIASES)) {
    const h = headers.find((x) => aliases.includes(norm(x)))
    if (h) colFor[field] = h
  }
  if (!colFor.order_id || !colFor.customer_name) {
    throw new Error('Could not find the "SERVICE_ORDER_ID" and "CUSTOMER NAME" columns. Download the template to see the format.')
  }

  const rows = raw
    .map((r) => {
      const o = {}
      for (const [field, h] of Object.entries(colFor)) {
        const v = r[h]
        o[field] = field === 'order_date' ? toISODate(v) : String(v ?? '').trim()
      }
      if (o.phone_no) o.phone_no = o.phone_no.replace(/\.0$/, '')
      if (o.pin_code) o.pin_code = o.pin_code.replace(/\.0$/, '')
      return o
    })
    .filter((o) => Object.values(o).some((v) => v)) // drop blank lines

  return { rows, columns: Object.keys(colFor) }
}

export function downloadXlsx(filename, sheets) {
  const wb = XLSX.utils.book_new()
  for (const { name, rows, widths } of sheets) {
    const ws = XLSX.utils.json_to_sheet(rows.length ? rows : [{ Info: 'No data for the selected filters' }])
    const keys = Object.keys(rows[0] || { Info: '' })
    ws['!cols'] = keys.map((k, i) => ({ wch: widths?.[i] || Math.max(k.length + 2, 14) }))
    XLSX.utils.book_append_sheet(wb, ws, name.slice(0, 31))
  }
  XLSX.writeFile(wb, filename)
}

/** Order sheet columns — same order as the Hi-Tech model sheet (upload, template and export) */
export const ORDER_SHEET_COLUMNS = ['DATE', 'STATE', 'VENDOR NAME', 'SERVICE_ORDER_ID', 'CUSTOMER NAME', 'PHONE NUMBER', 'SERVICE', 'BRAND', 'PRODUCT_TYPE', 'LOCATION', 'PIN CODE', 'TECHNICIAN', 'STATUS']

export function downloadOrdersTemplate() {
  const wb = XLSX.utils.book_new()
  const ws = XLSX.utils.aoa_to_sheet([
    ORDER_SHEET_COLUMNS,
    ['04-12-2026', 'Tamil Nadu', 'Amazon', '404-2330510-9169150', 'Suresh', '9585986893', 'TV Installation Service (PP)', 'PHILIPS', 'TELEVISION', 'TIRUNELVELI', '627102', 'Azar', 'NOT_SERVICED'],
    ['04-12-2026', 'Tamil Nadu', 'Amazon', '403-5405966-8456307', 'Sathiyaraj', '9698787620', 'TV Installation Service (PP)', 'PHILIPS', 'TELEVISION', 'ARIYALUR', '612903', 'Karthikeyan J', 'COMPLETED'],
    ['04-12-2026', 'Tamil Nadu', 'Amazon', '171-4273629-9033140', 'Gokulsendrayan', '6380241141', 'TV Installation Service', 'Visio World', 'TELEVISION', 'ERODE', '638504', 'Kavinesh', 'Physically completed'],
  ])
  ws['!cols'] = [12, 14, 18, 22, 18, 14, 30, 14, 14, 16, 10, 16, 20].map((wch) => ({ wch }))
  XLSX.utils.book_append_sheet(wb, ws, 'Orders')
  XLSX.writeFile(wb, 'hitech-orders-template.xlsx')
}

export async function readSheetRows(file) {
  const wb = XLSX.read(await file.arrayBuffer(), { type: 'array' })
  return XLSX.utils.sheet_to_json(wb.Sheets[wb.SheetNames[0]], { defval: '', raw: false })
}

/** Google Sheets link (or bare sheet id) → { id, gid }. null when it is not a Sheets link. */
export function parseSheetLink(input) {
  const s = String(input || '').trim()
  if (!s) return null
  if (/\/spreadsheets\/d\/e\//.test(s)) return { published: true }   // "Publish to web" link — has no sheet id
  const id = (s.match(/\/spreadsheets\/d\/([A-Za-z0-9_-]{20,})/) || [])[1] || (/^[A-Za-z0-9_-]{30,}$/.test(s) ? s : '')
  if (!id) return null
  const gid = (s.match(/[#?&]gid=(\d+)/) || [])[1] || ''
  return { id, gid }
}

const isXlsx = (buf) => { const b = new Uint8Array(buf.slice(0, 2)); return b[0] === 0x50 && b[1] === 0x4b }   // zip "PK"

/**
 * Download a Google Sheet shared as "Anyone with the link" as Excel bytes.
 * Tries the browser first (no setup needed); Google often refuses browsers, so the
 * fetch-sheet Edge Function is the fallback. `viaFunction(id, gid)` must return an ArrayBuffer.
 */
export async function fetchGoogleSheet(link, viaFunction) {
  const ref = parseSheetLink(link)
  if (!ref) throw new Error('Paste the link of a Google Sheet (https://docs.google.com/spreadsheets/d/…)')
  if (ref.published) throw new Error('This is a "Publish to web" link. Paste the normal link from the browser address bar or the Share button instead.')
  try {
    const res = await fetch(`https://docs.google.com/spreadsheets/d/${ref.id}/export?format=xlsx${ref.gid ? `&gid=${ref.gid}` : ''}`, { credentials: 'omit' })
    if (res.ok) { const buf = await res.arrayBuffer(); if (isXlsx(buf)) return buf }
  } catch { /* blocked by the browser → use the Edge Function */ }
  const buf = await viaFunction(ref.id, ref.gid)
  if (!isXlsx(buf)) throw new Error('Google did not return a sheet. Check that it is shared as "Anyone with the link".')
  return buf
}

/**
 * Download a one-sheet template where some columns are DROPDOWNS in Excel / Google Sheets.
 * dropdowns: { 'TARIFF': ['Tariff 1', 'Tariff 2'] } — header name → allowed values.
 * The values live on a second sheet "Lists" (so any number of tariffs works); the cells
 * below the header get an Excel list validation pointing at it.
 */
export async function downloadTemplateWithDropdowns(filename, sheetName, rows, dropdowns, widths) {
  const { unzipSync, zipSync, strToU8, strFromU8 } = await import('fflate')
  const header = Object.keys(rows[0])
  const wb = XLSX.utils.book_new()
  const ws = XLSX.utils.json_to_sheet(rows, { header })
  ws['!cols'] = header.map((k, i) => ({ wch: widths?.[i] || Math.max(k.length + 2, 14) }))
  XLSX.utils.book_append_sheet(wb, ws, sheetName)
  const names = Object.keys(dropdowns)
  const maxLen = Math.max(1, ...names.map((n) => dropdowns[n].length))
  const lists = [names, ...Array.from({ length: maxLen }, (_, r) => names.map((n) => dropdowns[n][r] ?? ''))]
  XLSX.utils.book_append_sheet(wb, XLSX.utils.aoa_to_sheet(lists), 'Lists')

  const files = unzipSync(new Uint8Array(XLSX.write(wb, { type: 'array', bookType: 'xlsx' })))
  const colLetter = (i) => { let s = ''; i += 1; while (i) { const m = (i - 1) % 26; s = String.fromCharCode(65 + m) + s; i = Math.floor((i - 1) / 26) } return s }
  const dv = names.map((n, li) => {
    const col = colLetter(header.indexOf(n)), lc = colLetter(li), count = dropdowns[n].length
    if (header.indexOf(n) < 0 || !count) return ''
    return `<dataValidation type="list" allowBlank="1" showErrorMessage="1" errorTitle="${n}" error="Pick a value from the list" sqref="${col}2:${col}2000"><formula1>Lists!$${lc}$2:$${lc}$${count + 1}</formula1></dataValidation>`
  }).filter(Boolean)
  const path = 'xl/worksheets/sheet1.xml'
  if (dv.length && files[path]) {
    let xml = strFromU8(files[path])
    const block = `<dataValidations count="${dv.length}">${dv.join('')}</dataValidations>`
    // Excel needs dataValidations after sheetData / mergeCells and before hyperlinks, pageMargins, ignoredErrors …
    const m = xml.match(/<(hyperlinks|printOptions|pageMargins|pageSetup|headerFooter|rowBreaks|colBreaks|customProperties|cellWatches|ignoredErrors|smartTags|drawing|legacyDrawing|picture|oleObjects|controls|webPublishItems|tableParts|extLst)[\s>/]/)
    xml = m ? xml.slice(0, m.index) + block + xml.slice(m.index) : xml.replace('</worksheet>', block + '</worksheet>')
    files[path] = strToU8(xml)
  }
  const blob = new Blob([zipSync(files)], { type: 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet' })
  const a = document.createElement('a')
  a.href = URL.createObjectURL(blob); a.download = filename
  document.body.appendChild(a); a.click(); a.remove()
  setTimeout(() => URL.revokeObjectURL(a.href), 4000)
}

// ── FDS (priority orders) ─────────────────────────────────────────────────────
/** FDS template: one column, ORDER ID */
export function downloadFdsTemplate() {
  const wb = XLSX.utils.book_new()
  const ws = XLSX.utils.aoa_to_sheet([['ORDER ID'], ['408-3733139-0901154']])
  ws['!cols'] = [{ wch: 28 }]
  XLSX.utils.book_append_sheet(wb, ws, 'FDS')
  XLSX.writeFile(wb, 'fds-template.xlsx')
}

/**
 * FDS file → list of order IDs. Uses the column named ORDER ID / SERVICE_ORDER_ID / Order… ;
 * if there is no such header, the first column. Works for .xlsx / .xls / .csv.
 */
export async function parseFdsFile(file) {
  const wb = XLSX.read(await file.arrayBuffer(), { type: 'array' })
  const aoa = XLSX.utils.sheet_to_json(wb.Sheets[wb.SheetNames[0]], { header: 1, defval: '', raw: false })
  if (!aoa.length) throw new Error('The file is empty')
  const head = aoa[0].map((h) => String(h).trim().toUpperCase().replace(/[\s_]+/g, ' '))
  let col = head.findIndex((h) => ['ORDER ID', 'SERVICE ORDER ID', 'ORDERID', 'ORDER NO', 'ORDER NUMBER'].includes(h))
  if (col < 0) col = head.findIndex((h) => /ORDER/.test(h))
  const hasHeader = col >= 0 || !/\d/.test(String(aoa[0][0] || ''))
  if (col < 0) col = 0
  const ids = aoa.slice(hasHeader ? 1 : 0).map((r) => String(r[col] ?? '').trim().replace(/\s+/g, '')).filter(Boolean)
  return [...new Set(ids.map((x) => x.toUpperCase()))]
}
