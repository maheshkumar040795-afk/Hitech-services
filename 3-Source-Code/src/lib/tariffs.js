import { useQuery } from '@tanstack/react-query'
import { supabase } from './supabase'

/** Missing table/column → the tariff SQL update has not been run yet */
export const notSetUp = (e) => ['42P01', '42703', 'PGRST205', 'PGRST204'].includes(e?.code) || /tariff/i.test(e?.message || '') && /schema cache|does not exist/i.test(e?.message || '')

export const TARIFF_SQL = 'update-2026-12-tariffs.sql'

/**
 * Tariffs (Tariff 1, Tariff 2 …) with their rates.
 * data: { ready, tariffs: [{id, name, default_region, sort}], rates: [{tariff_id, rate_id, rate}] }
 */
export function useTariffs() {
  return useQuery({
    queryKey: ['tariffs'],
    staleTime: 5 * 60_000,
    queryFn: async () => {
      const [t, r] = await Promise.all([
        supabase.from('tariffs').select('*').order('sort').order('created_at'),
        supabase.from('tariff_rates').select('tariff_id, rate_id, rate'),
      ])
      if (t.error || r.error) {
        if (notSetUp(t.error || r.error)) return { ready: false, tariffs: [], rates: [] }
        throw t.error || r.error
      }
      return { ready: true, tariffs: t.data, rates: r.data }
    },
  })
}

const key = (s) => String(s || '').trim().toLowerCase()

/**
 * Same rule as the database (rate_for_tech): the technician's tariff, else the
 * "Chennai default" / "Outside default" tariff by the order's region.
 * services = Rate Config items (service_rates rows).
 */
export function makeTariffRate(tdata, services) {
  if (!tdata?.ready) return null
  const byItem = new Map(services.map((s) => [`${s.kind || 'INSTALLATION'}|${key(s.service)}`, s.id]))
  const rate = new Map(tdata.rates.map((r) => [`${r.tariff_id}|${r.rate_id}`, r.rate]))
  const def = (region) => tdata.tariffs.find((t) => t.default_region === (region === 'OUTSIDE' ? 'OUTSIDE' : 'CHENNAI'))?.id
  return (tariffId, item, region, kind) => {
    const tid = tariffId || def(region)
    const rid = byItem.get(`${kind === 'REPAIR' ? 'REPAIR' : 'INSTALLATION'}|${key(item)}`)
    if (!tid || !rid) return null
    const v = rate.get(`${tid}|${rid}`)
    return v === null || v === undefined ? null : Number(v)
  }
}

export const tariffName = (tdata, id) => tdata?.tariffs?.find((t) => t.id === id)?.name || ''
export const DEFAULT_LABEL = { CHENNAI: 'Default for Chennai pin codes', OUTSIDE: 'Default for outside Chennai' }
