// Action: mem_1CiZRoX7UMJEH7P5ECQffs
import { describe, expect, test } from 'bun:test'
import { APP_STORE_URL, lnxPortal, resolveDownloads } from '../src/content/lnx'
import { resolveEditorLinkOptions } from '../src/lib/editorLink'
import { pickText, resolveInitialLocale } from '../src/lib/i18n'
import { normalizePortalPath, pageTitleForPath, PORTAL_ROUTES } from '../src/lib/routes'
import { DEFAULT_THEME, isValidTheme, resolveTheme } from '../src/lib/theme'

function collectLocalizedStrings(value: unknown, out: string[] = []): string[] {
  if (typeof value === 'string') {
    out.push(value)
    return out
  }
  if (Array.isArray(value)) {
    for (const item of value) collectLocalizedStrings(item, out)
    return out
  }
  if (value && typeof value === 'object') {
    for (const [key, entry] of Object.entries(value)) {
      // code / cli snippets or external URLs are allowed to contain env vars like LNX_MAC_APPS
      if (key === 'code' || key === 'href' || key === 'url' || key === 'repoUrl') continue
      collectLocalizedStrings(entry, out)
    }
  }
  return out
}

describe('spec 01 naming & content invariants', () => {
  test('uses Lnx Create as display app name and lowercase lnx as concept name without standalone uppercase LNX', () => {
    expect(lnxPortal.appName).toBe('Lnx Create')
    expect(lnxPortal.conceptName).toBe('lnx')

    const allProse = collectLocalizedStrings(lnxPortal)
    expect(allProse.length).toBeGreaterThan(30)
    for (const text of allProse) {
      expect(text).not.toMatch(/\bLNX\b/)
    }
  })

  test('covers all 3 core pillars, supported physical gears, and Unison sibling apps', () => {
    expect(lnxPortal.pillars).toHaveLength(3)
    const gearIds = lnxPortal.gears.map((g) => g.id)
    expect(gearIds).toEqual(
      expect.arrayContaining(['roto', 'lpd8', 'nanokontrol2', 'xtouch', 'keystage', 'l6max', 'minilab']),
    )
    const appIds = lnxPortal.ecosystemApps.map((a) => a.id)
    expect(appIds).toEqual(
      expect.arrayContaining(['ladyland', 'darknight', 'floorburst', 'vantage-point']),
    )
  })

  test('documents Local Network, MIDI/USB, and Microphone permissions in both JA and EN for App Store review', () => {
    expect(lnxPortal.privacy.permissions.length).toBeGreaterThanOrEqual(3)
    const joinedJa = lnxPortal.privacy.permissions.map((p) => `${p.title.ja} ${p.detail.ja}`).join(' ')
    const joinedEn = lnxPortal.privacy.permissions.map((p) => `${p.title.en} ${p.detail.en}`).join(' ')

    expect(joinedJa).toContain('ローカルネットワーク')
    expect(joinedJa).toContain('MIDI')
    expect(joinedJa).toContain('マイク')

    expect(joinedEn).toContain('Local Network')
    expect(joinedEn).toContain('MIDI')
    expect(joinedEn).toContain('Microphone')
  })
})

describe('download CTA single-constant switching', () => {
  test('Mac DMG links to GitHub Releases latest and App Store stays Coming Soon while APP_STORE_URL is null', () => {
    expect(APP_STORE_URL).toBeNull()
    const actions = resolveDownloads(null)
    const mac = actions.find((a) => a.id === 'mac-dmg')
    const store = actions.find((a) => a.id === 'app-store')

    expect(mac?.available).toBe(true)
    expect(mac?.href).toBe('https://github.com/chronista-club/lnx/releases/latest')
    expect(store?.available).toBe(false)
    expect(store?.href).toBeNull()
  })

  test('activating App Store URL enables the store CTA without touching component logic', () => {
    const storeUrl = 'https://apps.apple.com/jp/app/lnx-create/id0000000000'
    const actions = resolveDownloads(storeUrl)
    const store = actions.find((a) => a.id === 'app-store')

    expect(store?.available).toBe(true)
    expect(store?.href).toBe(storeUrl)
  })
})

describe('4-route portal routing, theme, locale, and DEV editor link guard', () => {
  test('normalizes the 4 canonical portal routes and rejects unknown routes', () => {
    expect(PORTAL_ROUTES.map((r) => r.path)).toEqual(['/', '/guide', '/privacy', '/support'])
    expect(normalizePortalPath('')).toBe('/')
    expect(normalizePortalPath('/')).toBe('/')
    expect(normalizePortalPath('/guide/')).toBe('/guide')
    expect(normalizePortalPath('/privacy')).toBe('/privacy')
    expect(normalizePortalPath('/support/')).toBe('/support')
    expect(normalizePortalPath('/unknown')).toBeNull()

    expect(pageTitleForPath('/privacy', 'en')).toContain('Privacy')
    expect(pageTitleForPath('/guide', 'ja')).toContain('Lnx Create')
  })

  test('defaults theme to sora-dark and validates Creo UI 12-theme identifiers', () => {
    expect(DEFAULT_THEME).toBe('sora-dark')
    expect(isValidTheme('sora-dark')).toBe(true)
    expect(isValidTheme('tale-light')).toBe(true)
    expect(isValidTheme('neon-purple')).toBe(false)
    expect(resolveTheme(null)).toBe('sora-dark')
    expect(resolveTheme('invalid')).toBe('sora-dark')
    expect(resolveTheme('mint-dark')).toBe('mint-dark')
  })

  test('resolves JA/EN locale from storage or browser language', () => {
    expect(resolveInitialLocale('en', 'ja-JP')).toBe('en')
    expect(resolveInitialLocale(null, 'en-US')).toBe('en')
    expect(resolveInitialLocale(null, 'ja-JP')).toBe('ja')
    expect(resolveInitialLocale('invalid', undefined)).toBe('ja')
    expect(pickText({ ja: '日本語', en: 'English' }, 'en')).toBe('English')
  })

  test('enables Editor Link only in DEV and never in production builds', () => {
    expect(resolveEditorLinkOptions(false, 'https:', 'lnx.anycreative.tech')).toBeUndefined()
    expect(resolveEditorLinkOptions(true, 'http:', 'localhost:13610')).toEqual({
      app: 'lnx-portal',
    })
    expect(resolveEditorLinkOptions(true, 'https:', 'localhost:13610')).toEqual({
      app: 'lnx-portal',
      url: 'wss://localhost:13610/_creo/link',
    })
  })
})
