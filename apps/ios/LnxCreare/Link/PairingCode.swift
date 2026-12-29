import Foundation
import Security

/// ペアリングの QR の中身。LNX サーバが起動時に出し、アプリが読んで pin する（design 01）。
/// 形: `lnx://pair?v=1&name=<サーバ名>&token=<ペアリングトークン>&cert=<leaf 証明書 DER の base64url、padding なし>`。
/// `token` はサーバに提示する秘密。トークンの無い頃のサーバの QR には無い（ログに出さない）。
/// `name` は Bonjour のインスタンス名と同じで、pin を引くキーになる
struct PairingCode: Equatable, Sendable, CustomStringConvertible {
    var serverName: String
    var certificate: Data
    var token: String?

    enum ParseError: Error, Equatable {
        case notPairingCode
        case unsupportedVersion
        case missingName
        case invalidCertificate
        case invalidToken
        /// 待っていたのと別のサーバの QR
        case otherServer(String)
    }

    /// トークンをログに出さない（QR の文字列が要るときは `string`）
    var description: String { "PairingCode(\(serverName), 証明書 \(certificate.count) バイト, token: \(token == nil ? "なし" : "***"))" }

    init(serverName: String, certificate: Data, token: String? = nil) {
        self.serverName = serverName
        self.certificate = certificate
        self.token = token
    }

    init(parsing text: String) throws(ParseError) {
        guard let components = URLComponents(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              components.scheme == "lnx", components.host == "pair"
        else { throw .notPairingCode }
        let items = components.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        guard value("v") == "1" else { throw .unsupportedVersion }
        guard let name = value("name"), !name.isEmpty else { throw .missingName }
        // 証明書として読めないもの（壊れた / 切れた QR）は pin にしない。pin が合わず回り続けるので
        guard let cert = value("cert").flatMap(Self.decodeBase64URL),
              SecCertificateCreateWithData(nil, cert as CFData) != nil
        else { throw .invalidCertificate }
        // 256 bit の base64url（crates/lnx-server の PairingToken）。あるのに形が違えば、切れた QR
        let token = value("token")
        if let token, Self.decodeBase64URL(token)?.count != 32 { throw .invalidToken }
        self.init(serverName: name, certificate: cert, token: token)
    }

    /// 読んだ上で、待っているサーバのものか確かめる（expected が nil なら誰でもよい）
    static func accept(_ text: String, for expected: String?) throws(ParseError) -> PairingCode {
        let code = try PairingCode(parsing: text)
        if let expected, code.serverName != expected { throw .otherServer(code.serverName) }
        return code
    }

    var string: String {
        var components = URLComponents()
        components.scheme = "lnx"
        components.host = "pair"
        components.queryItems = [
            URLQueryItem(name: "v", value: "1"),
            URLQueryItem(name: "name", value: serverName),
        ] + (token.map { [URLQueryItem(name: "token", value: $0)] } ?? []) + [
            URLQueryItem(name: "cert", value: Self.encodeBase64URL(certificate)),
        ]
        return components.string ?? ""
    }

    private static func decodeBase64URL(_ text: String) -> Data? {
        var base64 = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        return Data(base64Encoded: base64)
    }

    private static func encodeBase64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
