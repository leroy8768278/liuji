import CryptoKit
import Foundation
import Network
import Security

/// Only the public DER leaves the Mac. The key and its exact self-signed
/// certificate are one Keychain item, so two launches cannot mix identities.
struct MobileCertificateAuthority: Sendable {
    private let signer: P256.Signing.PrivateKey
    private let identities = IdentityCache()
    let certificateDER: Data
    let name: String

    var fingerprint: String {
        SHA256.hash(data: certificateDER).map { String(format: "%02X", $0) }.joined(separator: ":")
    }

    private struct Record: Codable {
        let key: Data
        let certificate: Data
    }

    init() throws {
        let signer = P256.Signing.PrivateKey()
        self.signer = signer
        name = Self.name(for: signer.publicKey)
        let subject = X509.commonName(name)
        let keyID = Self.keyID(signer.publicKey)
        certificateDER = try X509.certificate(
            issuer: subject, subject: subject, publicKey: signer.publicKey.derRepresentation,
            extensions: [
                X509.ext(19, X509.sequence(X509.yes, Data([2, 1, 0])), critical: true), // CA, pathLen = 0
                X509.ext(15, X509.bitString(Data([0x06]), unused: 1), critical: true), // keyCertSign, cRLSign
                X509.ext(14, X509.wrap(0x04, keyID))
            ], days: 1_825, signer: signer
        )
    }

    private static func keyID(_ key: P256.Signing.PublicKey) -> Data {
        Data(SHA256.hash(data: key.x963Representation).prefix(20))
    }

    private static func name(for key: P256.Signing.PublicKey) -> String {
        let suffix = keyID(key).prefix(4).map { String(format: "%02X", $0) }.joined()
        return "Liuji Mobile CA " + suffix
    }

    private init(record: Record) throws {
        let signer = try P256.Signing.PrivateKey(rawRepresentation: record.key)
        let name = Self.name(for: signer.publicKey)
        guard let cert = SecCertificateCreateWithData(nil, record.certificate as CFData),
              let key = SecCertificateCopyKey(cert),
              SecKeyCopyExternalRepresentation(key, nil) as Data? == signer.publicKey.x963Representation,
              SecCertificateCopySubjectSummary(cert) as String? == name else {
            throw OwnedHTTPSError("钥匙串中的流迹证书与签名密钥不匹配。")
        }
        self.signer = signer
        self.name = name
        certificateDER = record.certificate
    }

    static func loadOrCreate() throws -> Self {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "local.packetscope.mac.mobile-authority",
            kSecAttrAccount as String: "mobile-https-v1"
        ]
        var lookup = query
        lookup[kSecReturnData as String] = true
        for _ in 0..<2 {
            var value: CFTypeRef?
            let status = SecItemCopyMatching(lookup as CFDictionary, &value)
            if status == errSecSuccess, let data = value as? Data {
                let record = try PropertyListDecoder().decode(Record.self, from: data)
                return try Self(record: record)
            }
            guard status == errSecItemNotFound else { throw keychainError(status) }
            let new = try Self()
            let record = Record(key: new.signer.rawRepresentation, certificate: new.certificateDER)
            var item = query
            item[kSecAttrLabel as String] = "流迹手机调试证书"
            item[kSecValueData as String] = try PropertyListEncoder().encode(record)
            let added = SecItemAdd(item as CFDictionary, nil)
            if added == errSecSuccess { return new }
            guard added == errSecDuplicateItem else { throw keychainError(added) }
        }
        throw OwnedHTTPSError("流迹证书正在更新，请重新生成二维码。")
    }

    private static func keychainError(_ status: OSStatus) -> OwnedHTTPSError {
        let message = SecCopyErrorMessageString(status, nil) as String? ?? String(status)
        return OwnedHTTPSError("无法访问流迹手机调试证书，请检查登录钥匙串。\(message)")
    }

    // Called only after verifying the upstream TLS connection. Use temporary
    // keys for authorized mobile test hosts, never the origin's private key.
    func identity(for route: OwnedHTTPSRoute) throws -> sec_identity_t {
        guard let imported = route.identity else {
            return try identities.cached(host: route.host) {
                let attributes: [String: Any] = [
                    kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
                    kSecAttrKeySizeInBits as String: 256,
                    kSecAttrIsPermanent as String: false
                ]
                guard let key = SecKeyCreateRandomKey(attributes as CFDictionary, nil) else {
                    throw OwnedHTTPSError("无法创建手机 HTTPS 调试的临时密钥。")
                }
                return try signedIdentity(host: route.host, key: key)
            }
        }

        // Preserve the key and leaf pin of a separately imported service
        // identity. Never retain that identity in the temporary-key cache.
        guard let original = sec_identity_copy_ref(imported)?.takeRetainedValue() else {
            throw OwnedHTTPSError("无法读取自有服务的身份。")
        }
        var serverKey: SecKey?
        guard SecIdentityCopyPrivateKey(original, &serverKey) == errSecSuccess, let serverKey else {
            throw OwnedHTTPSError("无法读取自有服务的密钥。")
        }
        return try signedIdentity(host: route.host, key: serverKey)
    }

    private func signedIdentity(host: String, key: SecKey) throws -> sec_identity_t {
        guard let publicKey = SecKeyCopyPublicKey(key) else {
            throw OwnedHTTPSError("无法读取 HTTPS 调试证书的公钥。")
        }
        let san: Data
        if let ip = IPv4Address(host) {
            san = X509.wrap(0x87, ip.rawValue)
        } else {
            san = X509.wrap(0x82, Data(host.utf8))
        }
        let der = try X509.certificate(
            issuer: X509.commonName(name), subject: X509.commonName(String(host.prefix(64))),
            publicKey: try X509.subjectKey(publicKey),
            extensions: [
                X509.ext(19, X509.sequence(), critical: true), // CA = false
                X509.ext(15, X509.bitString(Data([0x80]), unused: 7), critical: true), // digitalSignature
                X509.ext(37, X509.sequence(X509.oid([43, 6, 1, 5, 5, 7, 3, 1]))), // serverAuth
                X509.ext(17, X509.sequence(san)),
                X509.ext(35, X509.sequence(X509.wrap(0x80, Self.keyID(signer.publicKey))))
            ], days: 1, signer: signer
        )
        guard let leaf = SecCertificateCreateWithData(nil, der as CFData),
              let identity = SecIdentityCreate(nil, leaf, key),
              let result = sec_identity_create_with_certificates(identity, [leaf] as CFArray) else {
            throw OwnedHTTPSError("无法载入自有服务的手机调试证书。")
        }
        return result
    }

    // In-memory cache scoped to this CA. Refresh well before the one-day
    // validity ends, and never reuse a leaf if the system clock went back.
    private final class IdentityCache: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [String: (created: Date, identity: sec_identity_t)] = [:]

        func cached(host: String, create: () throws -> sec_identity_t) rethrows -> sec_identity_t {
            lock.lock()
            defer { lock.unlock() }
            let now = Date()
            if let entry = entries[host], (0..<43_200).contains(now.timeIntervalSince(entry.created)) {
                return entry.identity
            }
            let identity = try create()
            if entries[host] == nil, entries.count >= 128,
               let oldest = entries.min(by: { $0.value.created < $1.value.created }) {
                entries.removeValue(forKey: oldest.key)
            }
            entries[host] = (now, identity)
            return identity
        }
    }
}

// Fixed X.509 v3 fields for the mobile root and its server-auth-only leaf.
// Security and CryptoKit handle key operations. No private key files or subprocesses.
private enum X509 {
    static let yes = Data([1, 1, 0xff])
    static let ecdsaSHA256 = sequence(oid([42, 134, 72, 206, 61, 4, 3, 2]))

    static func wrap(_ tag: UInt8, _ bytes: Data) -> Data {
        var result = Data([tag])
        if bytes.count < 128 {
            result.append(UInt8(bytes.count))
        } else {
            var length = bytes.count.bigEndian
            let octets = withUnsafeBytes(of: &length) { Data($0.drop(while: { $0 == 0 })) }
            result.append(0x80 | UInt8(octets.count))
            result.append(octets)
        }
        result.append(bytes)
        return result
    }

    static func oid(_ bytes: [UInt8]) -> Data { wrap(0x06, Data(bytes)) }
    static func sequence(_ items: Data...) -> Data { wrap(0x30, items.reduce(into: Data()) { $0.append($1) }) }
    static func bitString(_ bytes: Data, unused: UInt8 = 0) -> Data { wrap(0x03, Data([unused]) + bytes) }

    static func commonName(_ name: String) -> Data {
        sequence(wrap(0x31, sequence(oid([85, 4, 3]), wrap(0x0c, Data(name.utf8)))))
    }

    static func ext(_ number: UInt8, _ value: Data, critical: Bool = false) -> Data {
        sequence(oid([85, 29, number]), critical ? yes : Data(), wrap(0x04, value))
    }

    static func subjectKey(_ key: SecKey) throws -> Data {
        let attributes = SecKeyCopyAttributes(key) as? [String: Any]
        guard let bits = attributes?[kSecAttrKeySizeInBits as String] as? Int,
              let encoded = SecKeyCopyExternalRepresentation(key, nil) as Data? else {
            throw OwnedHTTPSError("无法读取服务端公钥。")
        }
        let type = attributes?[kSecAttrKeyType as String] as? String
        if type == kSecAttrKeyTypeRSA as String, bits >= 2048 {
            let rsa = sequence(oid([42, 134, 72, 134, 247, 13, 1, 1, 1]), Data([5, 0]))
            return sequence(rsa, bitString(encoded))
        }
        if type == kSecAttrKeyTypeECSECPrimeRandom as String {
            switch bits {
            case 256: return try P256.Signing.PublicKey(x963Representation: encoded).derRepresentation
            case 384: return try P384.Signing.PublicKey(x963Representation: encoded).derRepresentation
            case 521: return try P521.Signing.PublicKey(x963Representation: encoded).derRepresentation
            default: break
            }
        }
        throw OwnedHTTPSError("手机调试需要 RSA 2048 位以上或 P-256、P-384、P-521 公钥。")
    }

    static func certificate(issuer: Data, subject: Data, publicKey: Data, extensions: [Data],
                            days: Int, signer: P256.Signing.PrivateKey) throws -> Data {
        let now = Date()
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        func time(_ date: Date) -> Data {
            let utc = formatter.calendar.component(.year, from: date) < 2050
            formatter.dateFormat = utc ? "yyMMddHHmmss'Z'" : "yyyyMMddHHmmss'Z'"
            return wrap(utc ? 0x17 : 0x18, Data(formatter.string(from: date).utf8))
        }
        let validity = sequence(time(now.addingTimeInterval(-300)), time(now.addingTimeInterval(Double(days) * 86_400)))
        let serial = Data([1]) + withUnsafeBytes(of: UUID().uuid) { Data($0) }
        let version = wrap(0xa0, Data([2, 1, 2]))
        let extensionsBlock = wrap(0xa3, wrap(0x30, extensions.reduce(into: Data()) { $0.append($1) }))
        let tbs = sequence(version, wrap(2, serial), ecdsaSHA256, issuer, validity, subject, publicKey, extensionsBlock)
        let signature = try signer.signature(for: tbs)
        return sequence(tbs, ecdsaSHA256, bitString(signature.derRepresentation))
    }
}
