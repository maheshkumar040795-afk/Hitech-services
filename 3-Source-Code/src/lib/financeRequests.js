import { useQuery, useQueryClient } from '@tanstack/react-query'
import { supabase, rpc } from './supabase'

export const PETROL_SQL = 'update-2026-12-petrol-approval.sql'
const FIELDS = '*, tech:technicians(name, tech_code), ord:orders(order_id, customer_name, location), creator:profiles!tech_finance_created_by_fkey(name), decider:profiles!tech_finance_decided_by_fkey(name)'
const notSetUp = (e) => ['42703', 'PGRST200', 'PGRST204'].includes(e?.code) || /status|order_id|decided_by/.test(e?.message || '')

export const STATUS_CHIP = {
  PENDING: ['Waiting for approval', 'bg-amber-100 text-amber-800'],
  APPROVED: ['Approved', 'bg-emerald-100 text-emerald-700'],
  REJECTED: ['Rejected', 'bg-red-100 text-red-700'],
}

/** Requests waiting for the admin (admin only; polls every minute) */
export function usePendingFinance(enabled) {
  return useQuery({
    queryKey: ['finance-requests', 'pending'],
    enabled: !!enabled,
    refetchInterval: 60_000,
    queryFn: async () => {
      const { data, error } = await supabase.from('tech_finance').select(FIELDS).eq('status', 'PENDING').order('created_at')
      if (error) { if (notSetUp(error)) return []; throw error }
      return data
    },
  })
}

/** Decided requests (history) */
export function useFinanceHistory(enabled, days = 30) {
  return useQuery({
    queryKey: ['finance-requests', 'history', days],
    enabled: !!enabled,
    queryFn: async () => {
      const since = new Date(Date.now() - days * 864e5).toISOString()
      const { data, error } = await supabase.from('tech_finance').select(FIELDS).not('order_id', 'is', null)
        .in('status', ['APPROVED', 'REJECTED']).gte('created_at', since).order('decided_at', { ascending: false }).limit(300)
      if (error) { if (notSetUp(error)) return []; throw error }
      return data
    },
  })
}

/** Requests for one order */
export function useOrderFinance(orderId) {
  return useQuery({
    queryKey: ['finance-requests', 'order', orderId],
    enabled: !!orderId,
    queryFn: async () => {
      const { data, error } = await supabase.from('tech_finance').select(FIELDS).eq('order_id', orderId).order('created_at', { ascending: false })
      if (error) { if (notSetUp(error)) return { ready: false, rows: [] }; throw error }
      return { ready: true, rows: data }
    },
  })
}

export function useFinanceActions() {
  const qc = useQueryClient()
  const done = () => ['finance-requests', 'tech-finance', 'payout'].forEach((k) => qc.invalidateQueries({ queryKey: [k] }))
  return {
    request: async (orderId, amount, note) => { const r = await rpc('finance_request', { p_order: orderId, p_amount: amount, p_note: note || null }); done(); return r },
    decide: async (ids, approve, reason) => { const n = await rpc('finance_decide', { p_ids: ids, p_approve: approve, p_reason: reason || null }); done(); return n },
    update: async (id, amount, note) => { const r = await rpc('finance_update_request', { p_id: id, p_amount: amount, p_note: note || null }); done(); return r },
    remove: async (id) => { await rpc('finance_remove_request', { p_id: id }); done() },
  }
}
