import Foundation
@preconcurrency import Security
import AppKit

public enum SdpSigner {
    public static func sign(sdp: String, identity: SecIdentity) throws -> Data {
        var keyRef: SecKey?
        let status = SecIdentityCopyPrivateKey(identity, &keyRef)
        guard status == errSecSuccess, let privateKey = keyRef else {
            throw IdentityError.keychainError(status)
        }
        var err: Unmanaged<CFError>?
        guard let sig = SecKeyCreateSignature(
            privateKey,
            .ecdsaSignatureMessageX962SHA256,
            Data(sdp.utf8) as CFData,
            &err
        ) as Data? else {
            throw IdentityError.signingFailed(err?.takeRetainedValue().localizedDescription ?? "unknown")
        }
        return sig
    }

    public static func verify(sdp: String, signature: Data, peerCertificateDER: Data) -> Bool {
        guard let cert = SecCertificateCreateWithData(nil, peerCertificateDER as CFData),
              let pubKey = SecCertificateCopyKey(cert) else {
            return false
        }
        var err: Unmanaged<CFError>?
        return SecKeyVerifySignature(
            pubKey,
            .ecdsaSignatureMessageX962SHA256,
            Data(sdp.utf8) as CFData,
            signature as CFData,
            &err
        )
    }
}

public enum ConnectionRoute: String, Sendable {
    case lanDirect = "LAN (TLS 1.3)"
    case lastKnownIP = "Last-Known IP"
    case cloudRelay = "Cloud Relay (WebRTC)"
    case offline = "Offline"
}

@MainActor
public final class ConnectionStateMachine: ObservableObject {
    @Published public private(set) var route: ConnectionRoute = .offline
    @Published public private(set) var wakeCount: Int = 0

    nonisolated(unsafe) private var wakeObserver: NSObjectProtocol?

    public init() {}

    public func observeSleepWake(onWake: @escaping @MainActor () -> Void) {
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.wakeCount += 1
                onWake()
            }
        }
    }

    public func selectRoute(lanAvailable: Bool, lastKnownReachable: Bool, isPro: Bool) -> ConnectionRoute {
        if lanAvailable {
            route = .lanDirect
        } else if lastKnownReachable {
            route = .lastKnownIP
        } else if isPro {
            route = .cloudRelay
        } else {
            route = .offline
        }
        return route
    }

    deinit {
        if let obs = wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
        }
    }
}

@MainActor
public final class EntitlementManager: ObservableObject {
    public static let monthlyTurnQuotaBytes: UInt64 = 5 * 1024 * 1024 * 1024
    public static let maxRelayFileBytes: UInt64 = 25 * 1024 * 1024

    @Published public var isPro: Bool = false
    @Published public var turnBytesUsed: UInt64 = 0

    public init(isPro: Bool = false) {
        self.isPro = isPro
    }

    public func canTransferOverRelay(fileSize: UInt64) -> Bool {
        guard isPro else { return false }
        guard fileSize <= Self.maxRelayFileBytes else { return false }
        return turnBytesUsed + fileSize <= Self.monthlyTurnQuotaBytes
    }

    public func stripeCheckoutURL(userId: String) -> URL? {
        URL(string: "https://twoway.app/pro/checkout?uid=\(userId)")
    }
}

@MainActor
public final class UpdaterManager: ObservableObject {
    public static let appcastURL = URL(string: "https://updates.twoway.app/appcast.xml")!
    @Published public private(set) var lastCheckedAt: Date?

    public init() {}

    public func checkForUpdates() {
        // Sparkle SUUpdater.shared().checkForUpdates(nil) hook for signed Developer ID .app builds
        lastCheckedAt = Date()
    }
}
