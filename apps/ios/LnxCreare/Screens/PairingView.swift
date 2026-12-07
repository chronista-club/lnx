import SwiftUI

/// LAN の LNX とのペアリング。サーバの出す QR を読む（読めない機械では同じ文字列を貼る）
struct PairingView: View {
    /// 待っているサーバ（Bonjour のインスタンス名）。nil なら誰でもよい
    let serverName: String?
    let onPaired: (PairingCode) -> Void
    /// ペアリングをやめて戻る（前の pin が残っているときだけ渡す）
    var onCancel: (() -> Void)?

    private var langSettings: LanguageSettings { .shared }
    @State private var text = ""
    @State private var problem: String?

    private var lang: AppLanguage { langSettings.language }

    var body: some View {
        VStack(spacing: 20) {
            Text(L10n.pairingTitle(lang))
                .font(.system(size: 34, weight: .light, design: .rounded))
                .foregroundStyle(.white)
            Text(L10n.pairingGuide(serverName: serverName, in: lang))
                .font(.callout)
                .foregroundStyle(.white.opacity(0.7))
                .multilineTextAlignment(.center)
            #if os(iOS)
            if QRScannerView.isSupported {
                QRScannerView { accept($0) }
                    .frame(maxWidth: 420, maxHeight: 320)
                    .clipShape(RoundedRectangle(cornerRadius: 16))
            }
            #endif
            HStack {
                TextField(L10n.pairingPlaceholder(lang), text: $text)
                    .textFieldStyle(.roundedBorder)
                    .font(.footnote.monospaced())
                    .autocorrectionDisabled()
                    .onSubmit { accept(text) }
                    .accessibilityIdentifier("pairing.code")
                Button(L10n.pairingSubmit(lang)) { accept(text) }
                    .disabled(text.isEmpty)
                    .accessibilityIdentifier("pairing.submit")
            }
            .frame(maxWidth: 520)
            if let problem {
                Text(problem)
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
            if let onCancel {
                Button(L10n.backButton(lang), action: onCancel)
                    .font(.footnote)
                    .tint(.white.opacity(0.7))
                    .accessibilityIdentifier("pairing.cancel")
            }
        }
        .padding()
    }

    private func accept(_ scanned: String) {
        LinkLog.note("pairing: 受け取った（\(scanned.utf8.count) バイト、待っているのは \(serverName ?? "誰でも")）")
        do {
            onPaired(try PairingCode.accept(scanned, for: serverName))
        } catch .otherServer(let other) {
            LinkLog.note("pairing: 別のサーバの QR（\(other)）")
            problem = L10n.pairingOtherServerError(other, in: lang)
        } catch {
            LinkLog.note("pairing: 読めない（\(error)）")
            problem = L10n.pairingInvalidQRError(lang)
        }
    }
}

#Preview {
    ZStack {
        Backdrop()
        PairingView(serverName: "lnx-mac", onPaired: { _ in })
    }
    .preferredColorScheme(.dark)
}
