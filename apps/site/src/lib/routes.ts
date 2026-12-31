// Action: mem_1CiZRoX7UMJEH7P5ECQffs
import type { Locale, LocalizedText } from '../content/schema'

export type PortalRoutePath = '/' | '/guide' | '/privacy' | '/support'

export interface PortalRouteMeta {
  path: PortalRoutePath
  navLabel: LocalizedText
  pageTitle: LocalizedText
}

export const PORTAL_ROUTES: readonly PortalRouteMeta[] = [
  {
    path: '/',
    navLabel: { ja: '概要', en: 'Overview' },
    pageTitle: {
      ja: 'Lnx Create — 機器と場をつなぐシグナルハブ (lnx)',
      en: 'Lnx Create — Signal Hub & Vision Creative Tool (lnx)',
    },
  },
  {
    path: '/guide',
    navLabel: { ja: '使い方', en: 'Guide' },
    pageTitle: {
      ja: '使い方ガイド — Lnx Create',
      en: 'Quick Start & Guide — Lnx Create',
    },
  },
  {
    path: '/privacy',
    navLabel: { ja: 'プライバシー', en: 'Privacy' },
    pageTitle: {
      ja: 'プライバシーポリシー — Lnx Create',
      en: 'Privacy Policy — Lnx Create',
    },
  },
  {
    path: '/support',
    navLabel: { ja: 'サポート', en: 'Support' },
    pageTitle: {
      ja: 'サポート & FAQ — Lnx Create',
      en: 'Support & FAQ — Lnx Create',
    },
  },
] as const

export function normalizePortalPath(pathname: string): PortalRoutePath | null {
  const trimmed = pathname.trim()
  if (trimmed === '' || trimmed === '/') return '/'
  const withoutTrailing = trimmed.endsWith('/') ? trimmed.slice(0, -1) : trimmed
  const hit = PORTAL_ROUTES.find((r) => r.path === withoutTrailing)
  return hit ? hit.path : null
}

export function pageTitleForPath(pathname: string, locale: Locale): string {
  const normalized = normalizePortalPath(pathname)
  const hit = PORTAL_ROUTES.find((r) => r.path === normalized) ?? PORTAL_ROUTES[0]
  return hit.pageTitle[locale]
}
