import Foundation
@preconcurrency import Security
import CryptoKit

public struct DeviceIdentity: @unchecked Sendable {
    public let certificateDER: Data
    public let sha256Fingerprint: String
    public let identity: SecIdentity

    public init(certificateDER: Data, sha256Fingerprint: String, identity: SecIdentity) {
        self.certificateDER = certificateDER
        self.sha256Fingerprint = sha256Fingerprint
        self.identity = identity
    }
}

public enum IdentityError: Error, LocalizedError {
    case keyGenerationFailed(String)
    case signingFailed(String)
    case certificateCreationFailed
    case keychainError(OSStatus)

    public var errorDescription: String? {
        switch self {
        case .keyGenerationFailed(let msg): return "Key generation failed: \(msg)"
        case .signingFailed(let msg): return "Signing failed: \(msg)"
        case .certificateCreationFailed: return "Failed to create SecCertificate from DER"
        case .keychainError(let status): return "Keychain error: \(status)"
        }
    }
}

public final class IdentityStore: @unchecked Sendable {
    private let tag: String
    private let ephemeral: Bool
    private var tempKeychain: SecKeychain?
    private var tempKeychainURL: URL?

    public init(tag: String = "com.twoway.identity.p256", ephemeral: Bool = false) {
        self.tag = tag
        self.ephemeral = ephemeral
    }

    public func loadOrCreateIdentity() throws -> DeviceIdentity {
        _ = try ensureKeychain()
        if let existing = try loadExistingIdentity() {
            return existing
        }
        return try generateAndStoreIdentity()
    }

    public func deleteIdentity() {
        if let kc = tempKeychain {
            SecKeychainDelete(kc)
            tempKeychain = nil
        }
        if let url = tempKeychainURL {
            try? FileManager.default.removeItem(at: url)
            tempKeychainURL = nil
        }
        if !ephemeral {
            if let url = try? persistentKeychainURL() {
                try? FileManager.default.removeItem(at: url)
            }
            let certQuery: [String: Any] = [
                kSecClass as String: kSecClassCertificate,
                kSecAttrLabel as String: tag
            ]
            SecItemDelete(certQuery as CFDictionary)

            let keyQuery: [String: Any] = [
                kSecClass as String: kSecClassKey,
                kSecAttrApplicationTag as String: tag.data(using: .utf8)!
            ]
            SecItemDelete(keyQuery as CFDictionary)
        }
    }

    private func persistentKeychainURL() throws -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = appSupport.appendingPathComponent("TwoWay", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let safeTag = tag.replacingOccurrences(of: "/", with: "_")
        return dir.appendingPathComponent("\(safeTag).keychain-db")
    }

    private func ensureKeychain() throws -> SecKeychain {
        if let kc = tempKeychain { return kc }
        let url: URL = if ephemeral {
            FileManager.default.temporaryDirectory.appendingPathComponent("twoway-\(UUID().uuidString).keychain-db")
        } else {
            try persistentKeychainURL()
        }
        let pass = ephemeral ? "test" : "twoway"
        var kc: SecKeychain?
        if !ephemeral && FileManager.default.fileExists(atPath: url.path) {
            if (try? Self.runSecurity(["unlock-keychain", "-p", pass, url.path])) != nil,
               (try? Self.runSecurity(["set-keychain-settings", url.path])) != nil {
                let openStatus = SecKeychainOpen(url.path, &kc)
                if openStatus == errSecSuccess, let opened = kc {
                    self.tempKeychain = opened
                    self.tempKeychainURL = url
                    return opened
                }
            }
            try? FileManager.default.removeItem(at: url)
            kc = nil
        }
        try Self.runSecurity(["create-keychain", "-p", pass, url.path])
        try Self.runSecurity(["set-keychain-settings", url.path])
        try Self.runSecurity(["unlock-keychain", "-p", pass, url.path])
        let openStatus = SecKeychainOpen(url.path, &kc)
        guard openStatus == errSecSuccess, let created = kc else {
            throw IdentityError.keychainError(openStatus)
        }
        self.tempKeychain = created
        self.tempKeychainURL = url
        return created
    }

    private static func runSecurity(_ arguments: [String]) throws {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        proc.arguments = arguments
        try proc.run()
        proc.waitUntilExit()
        if proc.terminationStatus != 0 {
            throw IdentityError.keychainError(errSecIO)
        }
    }

    private func loadExistingIdentity() throws -> DeviceIdentity? {
        var query: [String: Any] = [
            kSecClass as String: kSecClassIdentity,
            kSecReturnRef as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        if let kc = tempKeychain {
            query[kSecMatchSearchList as String] = [kc]
        } else {
            query[kSecAttrLabel as String] = tag
        }
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess, let ref = item else {
            return nil
        }
        let secIdentity = unsafeDowncast(ref, to: SecIdentity.self)
        var certRef: SecCertificate?
        let certStatus = SecIdentityCopyCertificate(secIdentity, &certRef)
        guard certStatus == errSecSuccess, let cert = certRef else {
            return nil
        }
        let der = SecCertificateCopyData(cert) as Data
        return DeviceIdentity(
            certificateDER: der,
            sha256Fingerprint: Self.sha256Hex(der),
            identity: secIdentity
        )
    }

    private func generateAndStoreIdentity() throws -> DeviceIdentity {
        let kc: SecKeychain? = try ensureKeychain()

        let tagData = tag.data(using: .utf8)!
        let privateAttrs: [String: Any] = [
            kSecAttrIsPermanent as String: false,
            kSecAttrApplicationTag as String: tagData,
            kSecAttrLabel as String: tag
        ]
        let keyAttrs: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeySizeInBits as String: 256,
            kSecPrivateKeyAttrs as String: privateAttrs
        ]

        var error: Unmanaged<CFError>?
        guard let privateKey = SecKeyCreateRandomKey(keyAttrs as CFDictionary, &error) else {
            let msg = error?.takeRetainedValue().localizedDescription ?? "unknown"
            throw IdentityError.keyGenerationFailed(msg)
        }

        guard let publicKey = SecKeyCopyPublicKey(privateKey),
              let pubRaw = SecKeyCopyExternalRepresentation(publicKey, &error) as Data? else {
            throw IdentityError.keyGenerationFailed("Could not export public key")
        }

        let certDER = try Self.buildSelfSignedCertDER(
            commonName: Host.current().localizedName ?? "TwoWay Mac",
            publicKeyX963: pubRaw,
            privateKey: privateKey
        )

        if let kc, let kcURL = tempKeychainURL {
            guard let privRaw = SecKeyCopyExternalRepresentation(privateKey, &error) as Data?,
                  privRaw.count == 97 else {
                throw IdentityError.keyGenerationFailed("Could not export private key")
            }
            let d = privRaw.suffix(32)
            let pub = privRaw.prefix(65)
            let sec1DER = Self.derSequence(
                Self.derInteger(Data([0x01])) +
                Self.derTLV(0x04, d) +
                Self.derExplicitTag(0, Self.derOID([1, 2, 840, 10045, 3, 1, 7])) +
                Self.derExplicitTag(1, Self.derBitString(pub))
            )
            let keyPEM = "-----BEGIN EC PRIVATE KEY-----\n" +
                sec1DER.base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed]) +
                "\n-----END EC PRIVATE KEY-----\n"
            let certPEM = "-----BEGIN CERTIFICATE-----\n" +
                certDER.base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed]) +
                "\n-----END CERTIFICATE-----\n"

            let keyFile = FileManager.default.temporaryDirectory.appendingPathComponent("twoway-k-\(UUID().uuidString).pem")
            let certFile = FileManager.default.temporaryDirectory.appendingPathComponent("twoway-c-\(UUID().uuidString).pem")
            defer {
                try? FileManager.default.removeItem(at: keyFile)
                try? FileManager.default.removeItem(at: certFile)
            }
            try keyPEM.write(to: keyFile, atomically: true, encoding: .utf8)
            try certPEM.write(to: certFile, atomically: true, encoding: .utf8)

            try Self.runSecurityImport(file: keyFile.path, keychainPath: kcURL.path)
            try Self.runSecurityImport(file: certFile.path, keychainPath: kcURL.path)
            _ = kc
        } else {
            guard let secCert = SecCertificateCreateWithData(nil, certDER as CFData) else {
                throw IdentityError.certificateCreationFailed
            }

            let addCertQuery: [String: Any] = [
                kSecClass as String: kSecClassCertificate,
                kSecValueRef as String: secCert,
                kSecAttrLabel as String: tag
            ]
            let addStatus = SecItemAdd(addCertQuery as CFDictionary, nil)
            guard addStatus == errSecSuccess || addStatus == errSecDuplicateItem else {
                throw IdentityError.keychainError(addStatus)
            }
        }

        guard let loaded = try loadExistingIdentity() else {
            throw IdentityError.keychainError(errSecItemNotFound)
        }
        return loaded
    }

    private static func runSecurityImport(file: String, keychainPath: String) throws {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        proc.arguments = ["import", file, "-k", keychainPath, "-A"]
        try proc.run()
        proc.waitUntilExit()
        if proc.terminationStatus != 0 {
            throw IdentityError.keychainError(errSecIO)
        }
    }

    public static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Minimal ASN.1 DER Self-Signed X.509 v3 Certificate (ECDSA P-256)

    static func buildSelfSignedCertDER(
        commonName: String,
        publicKeyX963: Data,
        privateKey: SecKey
    ) throws -> Data {
        let now = Date()
        let tenYears = Calendar.current.date(byAdding: .year, value: 10, to: now) ?? now.addingTimeInterval(315_360_000)

        let version = derExplicitTag(0, derInteger(Data([0x02]))) // v3
        var serialBytes = (0..<16).map { _ in UInt8.random(in: 0...255) }
        serialBytes[0] &= 0x7F // Ensure positive integer
        if serialBytes[0] == 0 { serialBytes[0] = 0x01 }
        let serial = derInteger(Data(serialBytes))

        // ecdsa-with-SHA256: 1.2.840.10045.4.3.2
        let sigAlgOID = derOID([1, 2, 840, 10045, 4, 3, 2])
        let sigAlg = derSequence(sigAlgOID)

        // Subject / Issuer: CN=<commonName>
        let cnAttr = derSequence(derOID([2, 5, 4, 3]) + derUTF8String(commonName))
        let name = derSequence(derSet(cnAttr))

        // Validity
        let validity = derSequence(derUTCTime(now) + derUTCTime(tenYears))

        // SubjectPublicKeyInfo: id-ecPublicKey (1.2.840.10045.2.1) + secp256r1 (1.2.840.10045.3.1.7)
        let ecAlg = derSequence(derOID([1, 2, 840, 10045, 2, 1]) + derOID([1, 2, 840, 10045, 3, 1, 7]))
        let spki = derSequence(ecAlg + derBitString(publicKeyX963))

        let tbsCertificate = derSequence(version + serial + sigAlg + name + validity + name + spki)

        var signError: Unmanaged<CFError>?
        guard let signature = SecKeyCreateSignature(
            privateKey,
            .ecdsaSignatureMessageX962SHA256,
            tbsCertificate as CFData,
            &signError
        ) as Data? else {
            let msg = signError?.takeRetainedValue().localizedDescription ?? "unknown"
            throw IdentityError.signingFailed(msg)
        }

        return derSequence(tbsCertificate + sigAlg + derBitString(signature))
    }

    private static func derLength(_ length: Int) -> Data {
        if length < 0x80 {
            return Data([UInt8(length)])
        }
        var len = length
        var bytes: [UInt8] = []
        while len > 0 {
            bytes.insert(UInt8(len & 0xFF), at: 0)
            len >>= 8
        }
        return Data([UInt8(0x80 | bytes.count)] + bytes)
    }

    private static func derTLV(_ tag: UInt8, _ content: Data) -> Data {
        Data([tag]) + derLength(content.count) + content
    }

    private static func derSequence(_ content: Data) -> Data { derTLV(0x30, content) }
    private static func derSet(_ content: Data) -> Data { derTLV(0x31, content) }
    private static func derExplicitTag(_ index: UInt8, _ content: Data) -> Data { derTLV(0xA0 | index, content) }

    private static func derInteger(_ bytes: Data) -> Data {
        var data = bytes
        while data.count > 1 && data.first == 0x00 && (data[data.index(after: data.startIndex)] & 0x80) == 0 {
            data.removeFirst()
        }
        if let first = data.first, (first & 0x80) != 0 {
            data.insert(0x00, at: 0)
        }
        return derTLV(0x02, data)
    }

    private static func derBitString(_ content: Data) -> Data {
        derTLV(0x03, Data([0x00]) + content)
    }

    private static func derUTF8String(_ string: String) -> Data {
        derTLV(0x0C, Data(string.utf8))
    }

    private static func derUTCTime(_ date: Date) -> Data {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.timeZone = TimeZone(secondsFromGMT: 0)
        fmt.dateFormat = "yyMMddHHmmss'Z'"
        return derTLV(0x17, Data(fmt.string(from: date).utf8))
    }

    private static func derOID(_ arcs: [UInt64]) -> Data {
        var bytes: [UInt8] = [UInt8(arcs[0] * 40 + arcs[1])]
        for arc in arcs.dropFirst(2) {
            var val = arc
            var encoded: [UInt8] = [UInt8(val & 0x7F)]
            val >>= 7
            while val > 0 {
                encoded.insert(UInt8((val & 0x7F) | 0x80), at: 0)
                val >>= 7
            }
            bytes.append(contentsOf: encoded)
        }
        return derTLV(0x06, Data(bytes))
    }
}
