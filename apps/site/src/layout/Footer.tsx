// Action: mem_1CiZRoX7UMJEH7P5ECQffs
import { For } from 'solid-js'
import { lnxPortal } from '../content/lnx'
import { PORTAL_ROUTES } from '../lib/routes'
import { usePortal } from '../state/portal-store'
import { A } from '../ui/RouterLink'

export default function Footer() {
  const { t, locale } = usePortal()

  return (
    <footer class="portal-footer">
      <div class="portal-footer-inner">
        <div class="portal-footer-brand">
          <div class="portal-footer-title-row">
            <img src="/favicon-64.png" alt="" width="20" height="20" class="portal-brand-icon" />
            <strong>{lnxPortal.appName}</strong>
            <span class="portal-footer-sub">({lnxPortal.conceptName})</span>
          </div>
          <p class="portal-footer-copy">
            {locale() === 'ja'
              ? '機器と場をつなぐシグナルハブ。MIT / Apache-2.0 オープンソースコア。'
              : 'Signal hub connecting gear and creative spaces. Open-source core under MIT / Apache-2.0.'}
          </p>
        </div>

        <nav class="portal-footer-links" aria-label="Footer">
          <For each={PORTAL_ROUTES}>
            {(route) => (
              <A href={route.path} class="portal-footer-link">
                {t(route.navLabel)}
              </A>
            )}
          </For>
          <a
            href={lnxPortal.corporateUrl}
            target="_blank"
            rel="noopener noreferrer"
            class="portal-footer-link"
          >
            ANYCREATIVE
          </a>
          <a
            href={lnxPortal.repoUrl}
            target="_blank"
            rel="noopener noreferrer"
            class="portal-footer-link"
          >
            GitHub
          </a>
        </nav>
      </div>

      <div class="portal-footer-legal">
        <span>© {new Date().getFullYear()} {lnxPortal.publisher}</span>
        <span>{lnxPortal.hero.motto}</span>
      </div>
    </footer>
  )
}
