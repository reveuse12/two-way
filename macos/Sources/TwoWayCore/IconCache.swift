import Foundation

public actor IconCache {
    private var memory: [String: URL] = [:]
    private let cacheDir: URL

    public init(baseDirectory: URL? = nil) {
        let base = baseDirectory ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        self.cacheDir = base.appendingPathComponent("TwoWay/icons", isDirectory: true)
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
    }

    public func url(for iconHash: String) -> URL? {
        guard !iconHash.isEmpty else { return nil }
        if let cached = memory[iconHash], FileManager.default.fileExists(atPath: cached.path) {
            return cached
        }
        let fileURL = cacheDir.appendingPathComponent("\(iconHash).png")
        if FileManager.default.fileExists(atPath: fileURL.path) {
            memory[iconHash] = fileURL
            return fileURL
        }
        return nil
    }

    @discardableResult
    public func store(pngData: Data, for iconHash: String) throws -> URL {
        let fileURL = cacheDir.appendingPathComponent("\(iconHash).png")
        try pngData.write(to: fileURL, options: .atomic)
        memory[iconHash] = fileURL
        return fileURL
    }
}
