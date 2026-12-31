// Action: mem_1CiZRoX7UMJEH7P5ECQffs
import { For } from 'solid-js'
import { lnxPortal } from '../content/lnx'
import { usePortal } from '../state/portal-store'

export default function Privacy() {
  const { t, locale } = usePortal()

  return (
    <div class="portal-stack">
      <header class="portal-page-header">
        <span class="portal-mono-kicker">
          PRIVACY POLICY · UPDATED {lnxPortal.privacy.updatedAt}
        </span>
        <h1 class="portal-page-title">
          {locale() === 'ja' ? 'プライバシーポリシー' : 'Privacy Policy'}
        </h1>
        <p class="portal-page-lead">{t(lnxPortal.privacy.summary)}</p>
      </header>

      <section class="creo-card portal-doc-card">
        <h2 class="portal-card-title">
          {locale() === 'ja' ? '基本方針（ローカル完結の設計）' : 'Core Privacy Principles'}
        </h2>
        <ul class="portal-bullet-list">
          <For each={lnxPortal.privacy.principles}>{(p) => <li>{t(p)}</li>}</For>
        </ul>
      </section>

      <section class="portal-section">
        <div class="portal-section-head">
          <span class="portal-mono-kicker">OS PERMISSIONS &amp; DATA HANDLING</span>
          <h2 class="portal-section-title">
            {locale() === 'ja'
              ? 'OS 権限の利用目的とデータの取り扱い'
              : 'How OS Permissions and Signals Are Used'}
          </h2>
        </div>

        <div class="portal-eco-grid">
          <For each={lnxPortal.privacy.permissions}>
            {(perm) => (
              <article class="creo-card portal-doc-card">
                <h3 class="portal-card-title">{t(perm.title)}</h3>
                <p class="portal-card-body">
                  <strong>{locale() === 'ja' ? '利用目的: ' : 'Purpose: '}</strong>
                  {t(perm.purpose)}
                </p>
                <p class="portal-card-body">{t(perm.detail)}</p>
              </article>
            )}
          </For>
        </div>
      </section>

      <section class="creo-card portal-doc-card">
        <h2 class="portal-card-title">
          {locale() === 'ja' ? '提供元・お問い合わせ窓口' : 'Publisher & Contact'}
        </h2>
        <p class="portal-card-body">{t(lnxPortal.privacy.contactNote)}</p>
        <div class="portal-cta-actions">
          <a
            href={lnxPortal.contactUrl}
            target="_blank"
            rel="noopener noreferrer"
            class="portal-btn-secondary"
          >
            {locale() === 'ja' ? 'お問い合わせフォーム (ANYCREATIVE) ↗' : 'Contact ANYCREATIVE ↗'}
          </a>
        </div>
      </section>
    </div>
  )
}
