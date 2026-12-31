import CryptoKit
import Foundation

// MARK: - BLE Chunked Framing & Pairing-Token HKDF HMAC-SHA256 Security (design 05)

enum BleSecurityError: Error, Equatable, Sendable {
    case payloadTooLarge
    case invalidHeader
    case chunkMismatch
    case invalidSignature
    case expiredTimestamp
    case replayDetected
    case invalidEnvelope
}

struct BleSignedEnvelope: Codable, Sendable, Equatable {
    var serverName: String
    var timestampMs: Int64
    var nonce: String
    var payloadBase64: String
    var signatureHex: String
}

enum BleFrameCodec {
    static let magic: UInt8 = 0x4C
    static let headerSize = 4
    static let maxPayloadBytes = 65_536

    static func split(_ data: Data, messageId: UInt8, mtuPayload: Int) throws -> [Data] {
        guard data.count <= maxPayloadBytes else { throw BleSecurityError.payloadTooLarge }
        let usableMtu = max(mtuPayload, headerSize + 1)
        let sliceLen = usableMtu - headerSize
        if data.isEmpty {
            return [Data([magic, messageId, 0, 1])]
        }
        let totalChunks = (data.count + sliceLen - 1) / sliceLen
        guard totalChunks <= 255 else { throw BleSecurityError.payloadTooLarge }

        var frames: [Data] = []
        frames.reserveCapacity(totalChunks)
        for idx in 0..<totalChunks {
            let start = idx * sliceLen
            let end = min(start + sliceLen, data.count)
            var frame = Data(capacity: headerSize + (end - start))
            frame.append(magic)
            frame.append(messageId)
            frame.append(UInt8(idx))
            frame.append(UInt8(totalChunks))
            frame.append(data[start..<end])
            frames.append(frame)
        }
        return frames
    }
}

struct BleFrameReassembler: Sendable {
    private var currentMessageId: UInt8?
    private var expectedCount: UInt8 = 0
    private var nextIndex: UInt8 = 0
    private var buffer = Data()

    mutating func reset() {
        currentMessageId = nil
        expectedCount = 0
        nextIndex = 0
        buffer.removeAll(keepingCapacity: false)
    }

    mutating func push(_ chunk: Data) throws -> Data? {
        guard chunk.count >= BleFrameCodec.headerSize else {
            reset()
            throw BleSecurityError.invalidHeader
        }
        let b0 = chunk[chunk.startIndex]
        let msgId = chunk[chunk.startIndex + 1]
        let idx = chunk[chunk.startIndex + 2]
        let count = chunk[chunk.startIndex + 3]

        guard b0 == BleFrameCodec.magic, count >= 1, idx < count else {
            reset()
            throw BleSecurityError.invalidHeader
        }

        if idx == 0 {
            currentMessageId = msgId
            expectedCount = count
            nextIndex = 0
            buffer = Data()
        } else if currentMessageId != msgId || expectedCount != count || idx != nextIndex {
            reset()
            throw BleSecurityError.chunkMismatch
        }

        let payloadSlice = chunk[(chunk.startIndex + BleFrameCodec.headerSize)..<chunk.endIndex]
        if buffer.count + payloadSlice.count > BleFrameCodec.maxPayloadBytes {
            reset()
            throw BleSecurityError.payloadTooLarge
        }
        buffer.append(payloadSlice)
        nextIndex = idx &+ 1

        if nextIndex == expectedCount {
            let complete = buffer
            reset()
            return complete
        }
        return nil
    }
}

struct BleReplayVerifier: Sendable {
    var maxSkewMs: Int64
    var maxRememberedNonces: Int
    private var seenNonces: [String] = []
    private var seenSet: Set<String> = []

    init(maxSkewMs: Int64 = 60_000, maxRememberedNonces: Int = 512) {
        self.maxSkewMs = maxSkewMs
        self.maxRememberedNonces = maxRememberedNonces
    }

    private static func deriveKey(pairingToken: String, certificateDER: Data) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: Data(pairingToken.utf8)),
            salt: certificateDER,
            info: Data("lnx-ble-console-v2".utf8),
            outputByteCount: 32
        )
    }

    private static func signingInput(
        serverName: String,
        timestampMs: Int64,
        nonce: String,
        payloadBase64: String
    ) -> Data {
        Data("\(serverName)\n\(timestampMs)\n\(nonce)\n\(payloadBase64)".utf8)
    }

    private static func hexEncode<D: Sequence>(_ bytes: D) -> String where D.Element == UInt8 {
        bytes.map { String(format: "%02x", $0) }.joined()
    }

    private static func hexDecode(_ hex: String) -> Data? {
        let chars = Array(hex.utf8)
        guard chars.count.isMultiple(of: 2) else { return nil }
        var out = Data(capacity: chars.count / 2)
        for i in stride(from: 0, to: chars.count, by: 2) {
            guard let hi = hexNibble(chars[i]), let lo = hexNibble(chars[i + 1]) else { return nil }
            out.append((hi << 4) | lo)
        }
        return out
    }

    private static func hexNibble(_ ascii: UInt8) -> UInt8? {
        switch ascii {
        case 0x30...0x39: return ascii - 0x30
        case 0x41...0x46: return ascii - 0x41 + 10
        case 0x61...0x66: return ascii - 0x61 + 10
        default: return nil
        }
    }

    static func sign(
        payload: Data,
        serverName: String,
        pairingToken: String,
        certificateDER: Data,
        timestampMs: Int64,
        nonce: String = UUID().uuidString
    ) -> BleSignedEnvelope {
        let payloadBase64 = payload.base64EncodedString()
        let key = deriveKey(pairingToken: pairingToken, certificateDER: certificateDER)
        let mac = HMAC<SHA256>.authenticationCode(
            for: signingInput(
                serverName: serverName,
                timestampMs: timestampMs,
                nonce: nonce,
                payloadBase64: payloadBase64
            ),
            using: key
        )
        return BleSignedEnvelope(
            serverName: serverName,
            timestampMs: timestampMs,
            nonce: nonce,
            payloadBase64: payloadBase64,
            signatureHex: hexEncode(mac)
        )
    }

    mutating func verify(
        _ envelope: BleSignedEnvelope,
        expectedServerName: String,
        pairingToken: String,
        certificateDER: Data,
        nowMs: Int64
    ) throws -> Data {
        guard !pairingToken.isEmpty else {
            throw BleSecurityError.invalidSignature
        }
        guard envelope.serverName == expectedServerName, !envelope.nonce.isEmpty else {
            throw BleSecurityError.invalidEnvelope
        }
        let delta = nowMs >= envelope.timestampMs
            ? (nowMs - envelope.timestampMs)
            : (envelope.timestampMs - nowMs)
        guard delta <= maxSkewMs else {
            throw BleSecurityError.expiredTimestamp
        }
        guard let providedMac = Self.hexDecode(envelope.signatureHex) else {
            throw BleSecurityError.invalidSignature
        }
        let key = Self.deriveKey(pairingToken: pairingToken, certificateDER: certificateDER)
        let input = Self.signingInput(
            serverName: envelope.serverName,
            timestampMs: envelope.timestampMs,
            nonce: envelope.nonce,
            payloadBase64: envelope.payloadBase64
        )
        guard HMAC<SHA256>.isValidAuthenticationCode(providedMac, authenticating: input, using: key) else {
            throw BleSecurityError.invalidSignature
        }
        guard !seenSet.contains(envelope.nonce) else {
            throw BleSecurityError.replayDetected
        }
        guard let decoded = Data(base64Encoded: envelope.payloadBase64) else {
            throw BleSecurityError.invalidEnvelope
        }

        seenSet.insert(envelope.nonce)
        seenNonces.append(envelope.nonce)
        if seenNonces.count > maxRememberedNonces {
            let evicted = seenNonces.removeFirst()
            seenSet.remove(evicted)
        }
        return decoded
    }
}
