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

public struct MacUpdateInfo: Sendable, Equatable {
    public let latestVersion: String
    public let downloadURL: URL
    public let releaseURL: URL
    public let notes: String
    public let publishedAt: String

    public var updateKey: String { "\(latestVersion)_\(publishedAt)" }

    public init(latestVersion: String, downloadURL: URL, releaseURL: URL, notes: String, publishedAt: String = "") {
        self.latestVersion = latestVersion
        self.downloadURL = downloadURL
        self.releaseURL = releaseURL
        self.notes = notes
        self.publishedAt = publishedAt
    }
}

@MainActor
public final class UpdaterManager: ObservableObject {
    nonisolated public static let latestReleaseAPI = URL(string: "https://api.github.com/repos/reveuse12/two-way/releases?per_page=5")!
    nonisolated public static let releasesPageURL = URL(string: "https://github.com/reveuse12/two-way/releases")!
    nonisolated private static let sameTagGraceMs: Int64 = 5 * 60 * 1000

    @Published public private(set) var lastCheckedAt: Date?
    @Published public private(set) var availableUpdate: MacUpdateInfo?
    @Published public private(set) var isChecking: Bool = false
    @Published public private(set) var statusMessage: String?

    private var dismissedUpdateKey: String?

    public init() {}

    public func checkForUpdates(manual: Bool = false) {
        guard !isChecking else { return }
        isChecking = true
        if manual { statusMessage = "Checking for updates..." }

        let currentVersion = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.0.0"
        let buildEpochMs = Int64((Bundle.main.infoDictionary?["TwoWayBuildEpochMs"] as? String) ?? "") ?? 0
        var request = URLRequest(url: Self.latestReleaseAPI)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("TwoWayMac/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 10

        Task {
            defer { isChecking = false }
            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                lastCheckedAt = Date()
                if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                    if manual { statusMessage = "Update check returned HTTP \(http.statusCode)." }
                    return
                }
                if let info = Self.parseLatestRelease(data: data, currentVersion: currentVersion, buildEpochMs: buildEpochMs) {
                    if dismissedUpdateKey != info.updateKey || manual {
                        availableUpdate = info
                    }
                    statusMessage = "Update v\(info.latestVersion) available."
                } else {
                    availableUpdate = nil
                    if manual { statusMessage = "You're up to date (v\(currentVersion))." }
                }
            } catch {
                lastCheckedAt = Date()
                if manual { statusMessage = "Could not check for updates." }
            }
        }
    }

    public func dismissUpdate() {
        if let key = availableUpdate?.updateKey {
            dismissedUpdateKey = key
        }
        availableUpdate = nil
    }

    public nonisolated static func parseLatestRelease(
        data: Data,
        currentVersion: String,
        buildEpochMs: Int64 = 0
    ) -> MacUpdateInfo? {
        guard let parsedJson = try? JSONSerialization.jsonObject(with: data) else { return nil }
        let root: [String: Any]
        if let arr = parsedJson as? [[String: Any]],
           let first = arr.first(where: { ($0["draft"] as? Bool) != true }) {
            root = first
        } else if let obj = parsedJson as? [String: Any] {
            root = obj
        } else {
            return nil
        }
        if (root["draft"] as? Bool) == true { return nil }
        let tagName = (root["tag_name"] as? String) ?? ""
        let latest = normalizeVersion(tagName)
        let current = normalizeVersion(currentVersion)
        guard !latest.isEmpty else { return nil }

        let htmlURLString = (root["html_url"] as? String) ?? releasesPageURL.absoluteString
        let releaseURL = URL(string: htmlURLString) ?? releasesPageURL
        var downloadURL = releaseURL
        var dmgUpdatedAt = ""
        if let assets = root["assets"] as? [[String: Any]] {
            for asset in assets {
                if let name = asset["name"] as? String,
                   name.lowercased().hasSuffix(".dmg"),
                   let dl = asset["browser_download_url"] as? String,
                   let parsed = URL(string: dl) {
                    downloadURL = parsed
                    dmgUpdatedAt = (asset["updated_at"] as? String) ?? ""
                    break
                }
            }
        }
        let publishedAt = dmgUpdatedAt.isEmpty ? ((root["published_at"] as? String) ?? "") : dmgUpdatedAt
        let newerBySemver = isNewerVersion(latest: latest, current: current)
        let assetEpochMs = parseISO8601EpochMs(publishedAt)
        let newerByAssetUpload = buildEpochMs > 0 && assetEpochMs > (buildEpochMs + sameTagGraceMs)
        guard newerBySemver || newerByAssetUpload else { return nil }

        let notes = (root["body"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return MacUpdateInfo(
            latestVersion: latest,
            downloadURL: downloadURL,
            releaseURL: releaseURL,
            notes: notes,
            publishedAt: publishedAt
        )
    }

    private nonisolated static func parseISO8601EpochMs(_ raw: String) -> Int64 {
        guard !raw.isEmpty else { return 0 }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = formatter.date(from: raw) {
            return Int64(d.timeIntervalSince1970 * 1000)
        }
        formatter.formatOptions = [.withInternetDateTime]
        if let d = formatter.date(from: raw) {
            return Int64(d.timeIntervalSince1970 * 1000)
        }
        return 0
    }

    public nonisolated static func normalizeVersion(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
        let base = trimmed.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: true).first.map(String.init) ?? trimmed
        return base
    }

    public nonisolated static func isNewerVersion(latest: String, current: String) -> Bool {
        let lParts = normalizeVersion(latest).split(separator: ".").map { Int($0) ?? 0 }
        let cParts = normalizeVersion(current).split(separator: ".").map { Int($0) ?? 0 }
        let count = max(lParts.count, cParts.count)
        for i in 0..<count {
            let l = i < lParts.count ? lParts[i] : 0
            let c = i < cParts.count ? cParts[i] : 0
            if l != c { return l > c }
        }
        return false
    }
}
