import Foundation
import CoreImage
import Darwin

public struct PairingSession: Sendable {
    public let uri: String
    public let nonce: String
    public let expiresAt: Date

    public init(ip: String, port: UInt16, fingerprint: String, nonce: String = UUID().uuidString.replacingOccurrences(of: "-", with: ""), ttl: TimeInterval = 600) {
        self.nonce = nonce
        self.expiresAt = Date().addingTimeInterval(ttl)
        var components = URLComponents()
        components.scheme = "twoway"
        components.host = "pair"
        components.queryItems = [
            URLQueryItem(name: "ip", value: ip),
            URLQueryItem(name: "port", value: String(port)),
            URLQueryItem(name: "cert_sha256", value: fingerprint),
            URLQueryItem(name: "nonce", value: nonce)
        ]
        self.uri = components.string ?? ""
    }

    public func isNonceValid(_ candidate: String, now: Date = Date()) -> Bool {
        candidate == nonce && now <= expiresAt
    }
}

public enum PairingQR {
    public static func generateQRImage(from string: String, scale: CGFloat = 8.0) -> CGImage? {
        guard let data = string.data(using: .utf8),
              let filter = CIFilter(name: "CIQRCodeGenerator") else {
            return nil
        }
        filter.setValue(data, forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }
        let transformed = output.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let context = CIContext()
        return context.createCGImage(transformed, from: transformed.extent)
    }

    public static func localWiFiIPv4() -> String? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }

        var fallback: String?
        for ptr in sequence(first: firstAddr, next: { $0.pointee.ifa_next }) {
            let flags = Int32(ptr.pointee.ifa_flags)
            let addr = ptr.pointee.ifa_addr.pointee
            if (flags & (IFF_UP | IFF_RUNNING | IFF_LOOPBACK)) == (IFF_UP | IFF_RUNNING),
               addr.sa_family == UInt8(AF_INET) {
                let name = String(cString: ptr.pointee.ifa_name)
                var hostname = [UInt8](repeating: 0, count: Int(NI_MAXHOST))
                let res = hostname.withUnsafeMutableBufferPointer { buf in
                    buf.baseAddress!.withMemoryRebound(to: CChar.self, capacity: Int(NI_MAXHOST)) { cbuf in
                        getnameinfo(ptr.pointee.ifa_addr, socklen_t(addr.sa_len), cbuf, socklen_t(NI_MAXHOST), nil, 0, NI_NUMERICHOST)
                    }
                }
                if res == 0 {
                    let ip = String(decoding: hostname.prefix(while: { $0 != 0 }), as: UTF8.self)
                    if name == "en0" { return ip }
                    if fallback == nil { fallback = ip }
                }
            }
        }
        return fallback
    }

    public static func allReachableIPv4s() -> [(interface: String, ip: String)] {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr else { return [] }
        defer { freeifaddrs(ifaddr) }

        var results: [(String, String)] = []
        for ptr in sequence(first: firstAddr, next: { $0.pointee.ifa_next }) {
            let flags = Int32(ptr.pointee.ifa_flags)
            let addr = ptr.pointee.ifa_addr.pointee
            if (flags & (IFF_UP | IFF_RUNNING | IFF_LOOPBACK)) == (IFF_UP | IFF_RUNNING),
               addr.sa_family == UInt8(AF_INET) {
                let name = String(cString: ptr.pointee.ifa_name)
                var hostname = [UInt8](repeating: 0, count: Int(NI_MAXHOST))
                let res = hostname.withUnsafeMutableBufferPointer { buf in
                    buf.baseAddress!.withMemoryRebound(to: CChar.self, capacity: Int(NI_MAXHOST)) { cbuf in
                        getnameinfo(ptr.pointee.ifa_addr, socklen_t(addr.sa_len), cbuf, socklen_t(NI_MAXHOST), nil, 0, NI_NUMERICHOST)
                    }
                }
                if res == 0 {
                    let ip = String(decoding: hostname.prefix(while: { $0 != 0 }), as: UTF8.self)
                    if !results.contains(where: { $0.1 == ip }) {
                        results.append((name, ip))
                    }
                }
            }
        }
        return results
    }
}
