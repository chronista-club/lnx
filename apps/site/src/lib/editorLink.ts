// Action: mem_1CiZRoX7UMJEH7P5ECQffs

export interface EditorLinkConfig {
  app: string
  url?: string
}

/**
 * 公開サイト (lnx.anycreative.tech) の閲覧者ブラウザが loopback (:32000) へ
 * WebSocket 接続を試行しないよう、DEV 環境でのみ Editor Link を有効化する。
 */
export function resolveEditorLinkOptions(
  isDev: boolean,
  protocol?: string,
  host?: string,
): EditorLinkConfig | undefined {
  if (!isDev) return undefined
  if (protocol === 'https:' && host) {
    return {
      app: 'lnx-portal',
      url: `wss://${host}/_creo/link`,
    }
  }
  return { app: 'lnx-portal' }
}
