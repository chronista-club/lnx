import SwiftUI

/// 相手の画面。`kind == "field"` は `club-field` コックピット画面を描き、その他の kind は汎用画面を出す
struct RemoteServerView: View {
    let server: RemoteServer
    var target: LinkTarget? = nil
    let onBack: () -> Void
    private var langSettings: LanguageSettings { .shared }

    var body: some View {
        if server.kind == "field" {
            FieldCockpitView(server: server, target: target, onBack: onBack)
        } else {
            genericPlaceholder
        }
    }

    private var genericPlaceholder: some View {
        VStack(spacing: 16) {
            HStack {
                Button(action: onBack) {
                    Label { Text("lnx") } icon: { Icon.view(.caretLeft, size: 16) }
                        .foregroundStyle(.white.opacity(0.7))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("remote.back")
                Spacer()
            }
            Spacer()
            Text(server.name)
                .accessibilityIdentifier("remote.title")
                .font(.system(size: 40, weight: .light, design: .rounded))
                .foregroundStyle(.white)
            Text(server.kind)
                .font(.title3)
                .foregroundStyle(.white.opacity(0.7))
            Text(server.endpointLabel)
                .font(.footnote.monospaced())
                .foregroundStyle(.white.opacity(0.4))
            Text(L10n.remotePlaceholder(kind: server.kind, in: langSettings.language))
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.4))
                .padding(.top, 24)
            Spacer()
        }
        .padding(32)
    }
}
