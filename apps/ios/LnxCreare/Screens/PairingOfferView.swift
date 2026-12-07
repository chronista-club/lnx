import SwiftUI

/// Mac 版: 同じ Mac の LNX からペアリング URL を取り、QR を出す。iPad はこれをカメラで読む
struct PairingOfferView: View {
    var source: any PairingSource = LocalPairingSource()
    let onClose: () -> Void

    private var langSettings: LanguageSettings { .shared }
    @State private var phase: Phase = .loading

    private var lang: AppLanguage { langSettings.language }

    enum Phase {
        case loading
        case ready(PairingOffer, CGImage)
        case failed(String)
    }

    var body: some View {
        VStack(spacing: 18) {
            Text(L10n.pairIPadButton(lang))
                .font(.system(size: 28, weight: .light, design: .rounded))
            switch phase {
            case .loading:
                ProgressView()
                    .frame(width: 460, height: 460)
            case .ready(let offer, let image):
                Image(decorative: image, scale: 1)
                    .interpolation(.none)
                    .resizable()
                    // version 18 前後（約 90 モジュール）なので大きく出す。iPad のカメラが離れていても読める
                    .frame(width: 460, height: 460)
                    .padding(20)
                    .background(.white, in: RoundedRectangle(cornerRadius: 12))
                    .accessibilityIdentifier("pairing.qr")
                Text(L10n.pairingOfferInstruction(serverName: offer.serverName, in: lang))
                    .font(.callout)
                    .multilineTextAlignment(.center)
                    // 窓（メニューバーの「iPad をペアリング」、windowResizability(.contentSize)）では 1 行に詰めて切れるので、縦に伸ばす
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 460)
                Text(offer.url)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                    .frame(maxWidth: 460)
                Button(L10n.copyURLButton(lang)) { copy(offer.url) }
                    .font(.footnote)
            case .failed(let message):
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .multilineTextAlignment(.center)
                    .frame(width: 460, height: 460)
                Button(L10n.retryButton(lang)) { Task { await load() } }
            }
            Button(L10n.closeButton(lang), action: onClose)
                .keyboardShortcut(.cancelAction)
        }
        .padding(28)
        .task { await load() }
    }

    private func copy(_ text: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
    }

    private func load() async {
        phase = .loading
        do {
            let offer = try await PairingOffer.load(from: source)
            guard let image = PairingOffer.qrImage(for: offer.url) else {
                phase = .failed(
                    L10n.tr(lang, en: "Could not generate QR code.", ja: "QR を作れませんでした", de: "QR-Code konnte nicht erzeugt werden.")
                )
                return
            }
            phase = .ready(offer, image)
        } catch let error as PairingCode.ParseError {
            LinkLog.note("pairing offer: URL を読めない \(error)")
            phase = .failed(
                L10n.tr(
                    lang,
                    en: "Could not parse the pairing URL from lnx (\(error)).\nPlease check that server and app versions match.",
                    ja: "lnx から届いたペアリング URL をこのアプリが読めませんでした（\(error)）。\nサーバとアプリの版が合っているか確かめてください",
                    de: "Kopplungs-URL von lnx konnte nicht gelesen werden (\(error)).\nBitte prüfen Sie die Server- und App-Version."
                )
            )
        } catch {
            LinkLog.note("pairing offer: \(error)")
            phase = .failed(
                L10n.tr(
                    lang,
                    en: "Could not fetch pairing info from local lnx ([::1]:\(LnxDefaults.localPort)).\nPlease make sure the lnx server is running.",
                    ja: "この Mac の lnx（手元用 [::1]:\(LnxDefaults.localPort)）からペアリング情報を取れませんでした。\nサーバが新しいコードで動いているか確かめてください",
                    de: "Kopplungsdaten vom lokalen lnx ([::1]:\(LnxDefaults.localPort)) konnten nicht geladen werden.\nBitte prüfen Sie, ob der lnx-Server läuft."
                )
            )
        }
    }
}
