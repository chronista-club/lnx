// Action: mem_1CiZRoX7UMJEH7P5ECQffs
import { createMemo, For, Show } from 'solid-js'
import { lnxPortal, resolveDownloads } from '../content/lnx'
import { usePortal } from '../state/portal-store'
import { A } from '../ui/RouterLink'

export default function Home() {
  const { t, locale } = usePortal()
  const downloads = createMemo(() => resolveDownloads())

  return (
    <div class="portal-stack">
      {/* ── Hero Stage ── */}
      <section class="portal-hero">
        <div class="portal-hero-grid">
          <div class="portal-hero-copy">
            <div class="portal-eyebrow-row">
              <span class="creo-badge portal-badge-accent">{t(lnxPortal.hero.eyebrow)}</span>
              <span class="portal-motto-pill">{lnxPortal.hero.motto}</span>
            </div>

            <div class="portal-hero-identity">
              <img
                src="/icon-256.png"
                alt={lnxPortal.appName}
                width="76"
                height="76"
                class="portal-hero-appicon"
              />
              <div>
                <h1 class="portal-hero-title">{lnxPortal.appName}</h1>
                <p class="portal-hero-subtitle">{t(lnxPortal.hero.tagline)}</p>
              </div>
            </div>

            <p class="portal-hero-lead">{t(lnxPortal.hero.lead)}</p>

            <div class="portal-dl-grid">
              <For each={downloads()}>
                {(dl) => (
                  <Show
                    when={dl.available && dl.href}
                    fallback={
                      <div class="portal-dl-card portal-dl-disabled" aria-disabled="true">
                        <div class="portal-dl-top">
                          <span class="portal-dl-label">{t(dl.label)}</span>
                          <Show when={dl.badge}>
                            {(badge) => <span class="portal-coming-badge">{t(badge())}</span>}
                          </Show>
                        </div>
                        <span class="portal-dl-sub">{t(dl.sublabel)}</span>
                      </div>
                    }
                  >
                    <a
                      href={dl.href!}
                      target="_blank"
                      rel="noopener noreferrer"
                      class="portal-dl-card"
                      data-primary={dl.primary ? 'true' : undefined}
                    >
                      <div class="portal-dl-top">
                        <span class="portal-dl-label">{t(dl.label)}</span>
                        <span aria-hidden="true">↗</span>
                      </div>
                      <span class="portal-dl-sub">{t(dl.sublabel)}</span>
                    </a>
                  </Show>
                )}
              </For>
            </div>

            <p class="portal-platforms-note">{t(lnxPortal.hero.platforms)}</p>
          </div>

          {/* ── Signal Topology Visual Card ── */}
          <aside class="creo-card portal-topology-card" aria-label="Signal Routing Overview">
            <div class="portal-topology-header">
              <span class="portal-mono-kicker">SIGNAL TOPOLOGY · {lnxPortal.conceptName}</span>
              <span class="portal-status-dot">
                <span class="portal-live-indicator" aria-hidden="true" />
                QUIC + CoreMIDI
              </span>
            </div>

            <div class="portal-topology-stage">
              <div class="portal-topo-column">
                <span class="portal-topo-heading">
                  {locale() === 'ja' ? '物理コントローラー' : 'Physical Gear'}
                </span>
                <div class="portal-topo-node">ROTO-CONTROL</div>
                <div class="portal-topo-node">AKAI LPD8 mk2</div>
                <div class="portal-topo-node">nanoKONTROL2</div>
                <div class="portal-topo-node">L6max · Keystage</div>
              </div>

              <div class="portal-topo-hub">
                <div class="portal-topo-hub-core">
                  <img src="/favicon-64.png" alt="" width="30" height="30" />
                  <strong>{lnxPortal.conceptName}</strong>
                  <span>
                    {locale() === 'ja'
                      ? 'Plug & Identify\nGear Lease · QUIC'
                      : 'Plug & Identify\nGear Lease · QUIC'}
                  </span>
                </div>
              </div>

              <div class="portal-topo-column">
                <span class="portal-topo-heading">
                  {locale() === 'ja' ? '表現 & 開発空間' : 'Apps & Devices'}
                </span>
                <div class="portal-topo-node portal-topo-node-app">Ladyland · DarkNight</div>
                <div class="portal-topo-node portal-topo-node-app">FloorBurst</div>
                <div class="portal-topo-node portal-topo-node-app">Vantage Point · Inspect</div>
                <div class="portal-topo-node portal-topo-node-app">iPad · AI Agent (MCP)</div>
              </div>
            </div>

            <div class="portal-topology-footer">
              <span>Bonjour `_lnx._udp`</span>
              <span>TLS Pinned `:12730`</span>
              <span>Lean 4 / Quint Verified</span>
            </div>
          </aside>
        </div>
      </section>

      {/* ── 3 Core Pillars ── */}
      <section class="portal-section">
        <div class="portal-section-head">
          <span class="portal-mono-kicker">ARCHITECTURE &amp; EXPERIENCE</span>
          <h2 class="portal-section-title">
            {locale() === 'ja'
              ? '機材とアプリの「取り合い」をなくし、即座に創り始める'
              : 'Eliminate MIDI port conflicts and start creating immediately'}
          </h2>
        </div>

        <div class="portal-pillars-grid">
          <For each={lnxPortal.pillars}>
            {(pillar) => (
              <article class="creo-card portal-pillar-card">
                <span class="portal-mono-kicker">{pillar.eyebrow}</span>
                <h3 class="portal-card-title">{t(pillar.title)}</h3>
                <p class="portal-card-body">{t(pillar.body)}</p>
                <ul class="portal-bullet-list">
                  <For each={pillar.highlights}>
                    {(item) => <li>{t(item)}</li>}
                  </For>
                </ul>
              </article>
            )}
          </For>
        </div>
      </section>

      {/* ── Supported Gear Showcase ── */}
      <section class="portal-section">
        <div class="portal-section-head">
          <span class="portal-mono-kicker">PLUG &amp; IDENTIFY FLEET</span>
          <h2 class="portal-section-title">
            {locale() === 'ja'
              ? '双方向フィードバック・自動識別に対応する機材プロファイル'
              : 'First-class bidirectional profiles for studio & live controllers'}
          </h2>
          <p class="portal-section-desc">
            {locale() === 'ja'
              ? '下記の専用プロファイル機材に加え、標準クラスコンプライアントな USB-MIDI / CoreMIDI コントローラーも接続するだけで自動認識・ルーティングできます。'
              : 'Beyond dedicated bidirectional profiles below, any class-compliant USB-MIDI or CoreMIDI device is automatically detected and routable.'}
          </p>
        </div>

        <div class="portal-gear-grid">
          <For each={lnxPortal.gears}>
            {(gear) => (
              <article class="creo-card portal-gear-card">
                <div class="portal-gear-top">
                  <span class="portal-gear-maker">{gear.maker}</span>
                  <span class="portal-gear-cat">{t(gear.category)}</span>
                </div>
                <h3 class="portal-gear-model">{gear.model}</h3>
                <p class="portal-gear-desc">{t(gear.highlights)}</p>
              </article>
            )}
          </For>
        </div>
      </section>

      {/* ── Connected Unison Ecosystem ── */}
      <section class="portal-section">
        <div class="portal-section-head">
          <span class="portal-mono-kicker">CONNECTED ECOSYSTEM</span>
          <h2 class="portal-section-title">
            {locale() === 'ja'
              ? 'ひとつの機材ラックから、すべての表現ツールへ'
              : 'One physical rack shared across your entire creative suite'}
          </h2>
        </div>

        <div class="portal-eco-grid">
          <For each={lnxPortal.ecosystemApps}>
            {(app) => (
              <article class="creo-card portal-eco-card">
                <div class="portal-eco-head">
                  <div>
                    <h3 class="portal-card-title">{app.name}</h3>
                    <span class="portal-eco-role">{t(app.role)}</span>
                  </div>
                  <Show when={app.href}>
                    {(href) => (
                      <a
                        href={href()}
                        target="_blank"
                        rel="noopener noreferrer"
                        class="portal-inline-link"
                      >
                        {locale() === 'ja' ? '詳細 ↗' : 'Details ↗'}
                      </a>
                    )}
                  </Show>
                </div>
                <p class="portal-card-body">{t(app.summary)}</p>
              </article>
            )}
          </For>
        </div>
      </section>

      {/* ── Bottom CTA Banner ── */}
      <section class="creo-card portal-cta-banner">
        <div>
          <span class="portal-mono-kicker">OPEN AND CREATE</span>
          <h2 class="portal-cta-title">
            {locale() === 'ja'
              ? '3 ステップで Mac と手元の機材をつなぐ'
              : 'Connect your Mac, iPad, and controllers in 3 steps'}
          </h2>
          <p class="portal-card-body">
            {locale() === 'ja'
              ? 'メニューバー常駐の有効化から iPad QR ペアリング、パッチベイ CLI / MCP 連携までをガイドにまとめています。'
              : 'Read the quick start guide for menu bar setup, iPad QR pairing, and Patchbay CLI / MCP automation.'}
          </p>
        </div>
        <div class="portal-cta-actions">
          <A href="/guide" class="portal-btn-primary">
            {locale() === 'ja' ? '使い方ガイドを見る →' : 'Read Quick Start Guide →'}
          </A>
          <A href="/support" class="portal-btn-secondary">
            {locale() === 'ja' ? '動作環境・FAQ' : 'Requirements & FAQ'}
          </A>
        </div>
      </section>
    </div>
  )
}
