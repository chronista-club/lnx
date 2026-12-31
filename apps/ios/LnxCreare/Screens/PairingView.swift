import SwiftUI

/// LAN の lnx サーバとのガイド付きペアリング画面。
/// 常に 1st View へ戻る導線を備え、Mac 側の具体的な QR 表示手順とカメラ枠・折りたたみ URL 入力を出す。
struct PairingView: View {
    /// 待っているサーバ（Bonjour のインスタンス名）。nil なら誰でもよい
    let serverName: String?
    /// 初回ペアリング等で別名の Mac を直接読むことを許可するか
    var allowAnyServer: Bool = false
    let onPaired: (PairingCode) -> Void
    /// 導入 1st View へ戻る（再ペアリング取消時は前の pin でつなぎ直す）
    var onCancel: (() -> Void)?

    private var langSettings: LanguageSettings { .shared }
    @State private var text = ""
    @State private var problem: String?
    @State private var showingManualURL: Bool

    private var lang: AppLanguage { langSettings.language }
    private let liveGreen = Color(red: 0.20, green: 0.83, blue: 0.60)

    init(
        serverName: String?,
        allowAnyServer: Bool = false,
        onPaired: @escaping (PairingCode) -> Void,
        onCancel: (() -> Void)? = nil
    ) {
        self.serverName = serverName
        self.allowAnyServer = allowAnyServer
        self.onPaired = onPaired
        self.onCancel = onCancel
        #if os(iOS)
        _showingManualURL = State(initialValue: !QRScannerView.isSupported)
        #else
        _showingManualURL = State(initialValue: true)
        #endif
    }

    var body: some View {
        GeometryReader { geo in
            ScrollView {
                VStack(spacing: 18) {
                    topBar

                    Spacer(minLength: 4)

                    VStack(spacing: 10) {
                        if let serverName {
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(liveGreen)
                                    .frame(width: 7, height: 7)
                                    .accessibilityHidden(true)
                                Text(serverName)
                                    .font(.caption.monospaced().weight(.semibold))
                                    .foregroundStyle(.white.opacity(0.92))
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 5)
                            .background(liveGreen.opacity(0.14), in: Capsule())
                            .overlay(Capsule().stroke(liveGreen.opacity(0.38), lineWidth: 1))
                        }

                        Text(L10n.pairingTitle(lang))
                            .font(.system(size: 26, weight: .bold, design: .rounded))
                            .foregroundStyle(.white)
                            .multilineTextAlignment(.center)
                    }

                    Text(L10n.pairingGuide(serverName: serverName, in: lang))
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.78))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(14)
                        .frame(maxWidth: .infinity)
                        .background(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(Color.white.opacity(0.055))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                                        .stroke(Color.white.opacity(0.10), lineWidth: 1)
                                )
                        )

                    #if os(iOS)
                    if QRScannerView.isSupported {
                        QRScannerView { accept($0) }
                            .frame(width: 320, height: 320)
                            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 20, style: .continuous)
                                    .stroke(Color.accentColor.opacity(0.55), lineWidth: 1.5)
                            )
                    }
                    #endif

                    manualURLSection

                    if let problem {
                        Text(problem)
                            .font(.footnote)
                            .foregroundStyle(.orange)
                            .multilineTextAlignment(.center)
                            .padding(12)
                            .frame(maxWidth: .infinity)
                            .background(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(Color.orange.opacity(0.12))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                                            .stroke(Color.orange.opacity(0.35), lineWidth: 1)
                                    )
                            )
                    }

                    Spacer(minLength: 8)
                }
                .frame(maxWidth: 460)
                .padding(.horizontal, 24)
                .padding(.vertical, 18)
                .frame(maxWidth: .infinity, minHeight: geo.size.height)
            }
        }
    }

    private var topBar: some View {
        HStack {
            if let onCancel {
                Button(action: onCancel) {
                    HStack(spacing: 4) {
                        Icon.view(.caretLeft, size: 15)
                        Text(L10n.backButton(lang))
                            .font(.subheadline.weight(.medium))
                    }
                    .foregroundStyle(.white.opacity(0.92))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.white.opacity(0.09), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("pairing.cancel")
            }
            Spacer()
            LanguageMenuButton()
        }
    }

    private var manualURLSection: some View {
        VStack(spacing: 10) {
            Button {
                withAnimation(.easeInOut(duration: 0.18)) {
                    showingManualURL.toggle()
                }
            } label: {
                HStack(spacing: 6) {
                    Text(
                        L10n.tr(
                            lang,
                            en: "Paste pairing URL manually",
                            ja: "カメラが使えない場合（URL を貼り付け）",
                            de: "Kopplungs-URL manuell einfügen"
                        )
                    )
                    .font(.footnote.weight(.medium))
                    Icon.view(.caretRight, size: 12)
                        .rotationEffect(.degrees(showingManualURL ? 90 : 0))
                }
                .foregroundStyle(.white.opacity(0.72))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("pairing.toggleManualURL")

            if showingManualURL {
                HStack(spacing: 8) {
                    TextField(L10n.pairingPlaceholder(lang), text: $text)
                        .textFieldStyle(.plain)
                        .font(.footnote.monospaced())
                        .foregroundStyle(.white)
                        .autocorrectionDisabled()
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .stroke(Color.white.opacity(0.14), lineWidth: 1)
                        )
                        .onSubmit { accept(text) }
                        .accessibilityIdentifier("pairing.code")
                    Button(L10n.pairingSubmit(lang)) { accept(text) }
                        .buttonStyle(.borderedProminent)
                        .tint(Color.accentColor)
                        .foregroundStyle(Color(red: 0.08, green: 0.06, blue: 0.12))
                        .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("pairing.submit")
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.white.opacity(0.04))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(Color.white.opacity(0.09), lineWidth: 1)
                )
        )
    }

    private func accept(_ scanned: String) {
        let trimmed = scanned.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        LinkLog.note("pairing: 受け取った（\(trimmed.utf8.count) バイト、待っているのは \(serverName ?? "誰でも")）")
        do {
            let expected = allowAnyServer ? nil : serverName
            onPaired(try PairingCode.accept(trimmed, for: expected))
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
        PairingView(serverName: "lnx-mac", onPaired: { _ in }, onCancel: {})
    }
    .preferredColorScheme(.dark)
}
