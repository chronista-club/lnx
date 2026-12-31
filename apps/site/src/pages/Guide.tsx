// Action: mem_1CiZRoX7UMJEH7P5ECQffs
import { For, Show } from 'solid-js'
import { lnxPortal } from '../content/lnx'
import { usePortal } from '../state/portal-store'

export default function Guide() {
  const { t, locale } = usePortal()

  return (
    <div class="portal-stack">
      <header class="portal-page-header">
        <span class="portal-mono-kicker">QUICK START &amp; INTEGRATION</span>
        <h1 class="portal-page-title">
          {locale() === 'ja' ? 'Lnx Create 使い方ガイド' : 'Lnx Create Quick Start & Guide'}
        </h1>
        <p class="portal-page-lead">{t(lnxPortal.guide.intro)}</p>
      </header>

      <section class="portal-steps-grid">
        <For each={lnxPortal.guide.quickSteps}>
          {(item) => (
            <article class="creo-card portal-step-card">
              <span class="portal-step-num">STEP {item.step}</span>
              <h2 class="portal-card-title">{t(item.title)}</h2>
              <p class="portal-card-body">{t(item.body)}</p>
              <Show when={item.code}>
                {(code) => (
                  <pre class="portal-code-block">
                    <code>{code()}</code>
                  </pre>
                )}
              </Show>
            </article>
          )}
        </For>
      </section>

      <section class="portal-stack-tight">
        <For each={lnxPortal.guide.sections}>
          {(sec) => (
            <article class="creo-card portal-doc-card">
              <h2 class="portal-card-title">{t(sec.title)}</h2>
              <p class="portal-card-body">{t(sec.body)}</p>
              <ul class="portal-bullet-list">
                <For each={sec.bullets}>{(b) => <li>{t(b)}</li>}</For>
              </ul>
              <Show when={sec.code}>
                {(code) => (
                  <pre class="portal-code-block">
                    <code>{code()}</code>
                  </pre>
                )}
              </Show>
            </article>
          )}
        </For>
      </section>

      <section class="creo-card portal-doc-card">
        <h2 class="portal-card-title">
          {locale() === 'ja'
            ? '仕様書・アーキテクチャ設計・形式検証モデル'
            : 'Specifications, Architecture Docs & Formal Verification'}
        </h2>
        <p class="portal-card-body">
          {locale() === 'ja'
            ? 'プロトコル状態機械、KDL サーフェス仕様、Lean 4 / Quint による排他制御の形式検証、開発環境の詳細は GitHub リポジトリの docs/ ディレクトリで公開しています。'
            : 'Full protocol state machines, KDL surface specs, and Lean 4 / Quint formal verification models are published in the GitHub repository under docs/.'}
        </p>
        <div class="portal-cta-actions">
          <a
            href={`${lnxPortal.repoUrl}/tree/master/docs`}
            target="_blank"
            rel="noopener noreferrer"
            class="portal-btn-secondary"
          >
            {locale() === 'ja' ? 'GitHub docs/ を開く ↗' : 'Browse GitHub docs/ ↗'}
          </a>
        </div>
      </section>
    </div>
  )
}
