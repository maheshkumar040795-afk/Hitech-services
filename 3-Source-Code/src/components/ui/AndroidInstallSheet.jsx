import { useState } from 'react'
import { X, Chrome, MoreVertical, Download, CheckCircle2, Copy } from 'lucide-react'
import Logo from '../Logo'

export const isAndroid = () => /android/i.test(navigator.userAgent || '')
/** Android in-app browsers (WhatsApp, Instagram, Facebook… / any WebView) cannot install apps */
export const isAndroidInApp = () => isAndroid() && /; wv\)|whatsapp|fban|fbav|instagram|line\/|snapchat/i.test(navigator.userAgent || '')

/** Same page, opened in Chrome (works from WhatsApp / other in-app browsers) */
export const chromeIntentUrl = () =>
  `intent://${location.host}${location.pathname}${location.search}#Intent;scheme=https;package=com.android.chrome;S.browser_fallback_url=${encodeURIComponent(location.origin + location.pathname)};end`   // no #… part: Android reads the first # as the start of the intent

const Step = ({ n, children }) => (
  <li className="flex gap-3 items-start">
    <span className="w-7 h-7 rounded-full text-white text-sm font-bold flex items-center justify-center flex-shrink-0" style={{ background: 'var(--grad-brand)' }}>{n}</span>
    <div className="text-[15px] text-slate-700 leading-snug pt-0.5">{children}</div>
  </li>
)

/** Android: when Chrome has not offered its own "Install" popup (opened inside WhatsApp, or Chrome is still deciding) */
export default function AndroidInstallSheet({ appName = 'HT Jobs', onClose, t = (s) => s }) {
  const inApp = isAndroidInApp()
  const [copied, setCopied] = useState(false)
  const copyLink = async () => { try { await navigator.clipboard.writeText(location.href); setCopied(true) } catch { window.prompt(t('Copy this link:'), location.href) } }
  return (
    <div className="fixed inset-0 z-[300] bg-ink-950/60 backdrop-blur-sm flex items-end sm:items-center justify-center animate-fade-in" onClick={onClose}>
      <div className="w-full sm:max-w-sm bg-white rounded-t-[28px] sm:rounded-[28px] p-6 shadow-2xl animate-slide-up" style={{ paddingBottom: 'calc(env(safe-area-inset-bottom) + 2rem)' }} onClick={(e) => e.stopPropagation()}>
        <div className="flex items-center gap-3 mb-5">
          <Logo size={48} />
          <div className="flex-1"><p className="font-heading font-extrabold text-lg text-slate-900 leading-tight">{t('Install')} {appName}</p><p className="text-xs text-slate-500">{t('on your phone home screen')}</p></div>
          <button onClick={onClose} className="p-2 -mr-2 rounded-full text-slate-400 active:bg-slate-100"><X size={20} /></button>
        </div>

        <div className={`mb-5 p-3.5 rounded-2xl border text-[13px] leading-snug ${inApp ? 'bg-amber-50 border-amber-200 text-amber-900' : 'bg-slate-50 border-slate-200 text-slate-700'}`}>
          {inApp ? <b>{t('You opened the link inside WhatsApp. Open it in Chrome to install.')}</b>
            : t('If you opened the link from WhatsApp, open it in Chrome first.')}
          <a href={chromeIntentUrl()} className="mt-2.5 w-full py-2.5 rounded-xl bg-brand-600 text-white font-bold flex items-center justify-center gap-2 active:scale-[.98]">
            <Chrome size={16} /> {t('Open in Chrome')}
          </a>
          <button onClick={copyLink} className="mt-2 w-full py-2 rounded-xl border border-slate-200 bg-white font-semibold text-slate-700 flex items-center justify-center gap-1.5"><Copy size={14} /> {copied ? t('Link copied ✓') : t('Copy link')}</button>
        </div>

        <ol className="space-y-4">
          <Step n={1}>{t('In Chrome, tap the menu')} <span className="inline-flex items-center justify-center w-7 h-7 rounded-lg bg-slate-100 align-middle"><MoreVertical size={15} className="text-slate-700" /></span> {t('(top-right)')}</Step>
          <Step n={2}>{t('Tap')} <b>{t('Install app')}</b> {t('or')} <b>{t('Add to Home screen')}</b> <span className="inline-flex items-center justify-center w-7 h-7 rounded-lg bg-slate-100 align-middle"><Download size={15} className="text-brand-600" /></span></Step>
          <Step n={3}>{t('Tap')} <b>{t('Install')}</b>. {t('Open')} <b>{appName}</b> {t('from your home screen')} <CheckCircle2 size={15} className="inline -mt-0.5 text-emerald-500" /></Step>
        </ol>

        <button onClick={onClose} className="btn-primary w-full justify-center py-3.5 mt-6 rounded-2xl text-[15px]">{t('Got it')}</button>
      </div>
    </div>
  )
}
