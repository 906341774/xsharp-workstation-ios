import Darwin
import Foundation
import Network

private enum LocalNetwork {
    static func check(_ directory: URL) throws {
        guard let host = directory.host?.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        else { throw StationError.address }
        var first: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, nil, &first) == 0, let first else { throw StationError.offline }
        defer { freeaddrinfo(first) }
        var item: UnsafeMutablePointer<addrinfo>? = first
        while let address = item?.pointee {
            guard isLocal(address) else { throw StationError.address }
            item = address.ai_next
        }
    }

    private static func isLocal(_ address: addrinfo) -> Bool {
        guard let raw = address.ai_addr else { return false }
        if address.ai_family == AF_INET {
            let ip = UnsafeRawPointer(raw).load(as: sockaddr_in.self).sin_addr
            return withUnsafeBytes(of: ip) { b in
                b[0] == 10 || b[0] == 127 || (b[0] == 172 && (16...31).contains(b[1])) ||
                (b[0] == 192 && b[1] == 168) || (b[0] == 169 && b[1] == 254)
            }
        }
        if address.ai_family == AF_INET6 {
            let ip = UnsafeRawPointer(raw).load(as: sockaddr_in6.self).sin6_addr
            return withUnsafeBytes(of: ip) { b in
                (b[0] & 0xfe) == 0xfc || (b[0] == 0xfe && (b[1] & 0xc0) == 0x80) ||
                (b[0...14].allSatisfy { $0 == 0 } && b[15] == 1)
            }
        }
        return false
    }
}

private final class DirectoryDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let trust = challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust
        completionHandler(trust ? .performDefaultHandling : .cancelAuthenticationChallenge, nil)
    }
}

struct HTTPSDirectory: DirectoryTransport {
    let directory: URL
    let channel: Channel
    let monitor: NWPathMonitor
    let settings: SettingsStore

    @MainActor
    private func authorize(size: Int, reserve: Bool) throws -> Bool {
        try Task.checkCancellation()
        let path = monitor.currentPath
        guard path.status == .satisfied else { throw StationError.offline }
        let wifi = path.usesInterfaceType(.wifi)
        let policy = settings.value.policy
        if reserve {
            try settings.update { try $0.reserve(size, wifi: wifi) }
        } else {
            try policy.check(wifi: wifi, used: settings.value.used(), bytes: size)
        }
        return policy.wifiOnly
    }

    func get(_ name: String) async throws -> Data {
        try await transfer(name, body: nil, once: false)
    }

    func put(_ name: String, packet: Data, once: Bool) async throws {
        _ = try await transfer(name, body: packet, once: once)
    }

    private func transfer(_ name: String, body: Data?, once: Bool) async throws -> Data {
        guard !name.isEmpty, name != ".", name != "..",
              name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-") })
        else { throw StationError.invalidData }
        let wifiOnly = try await authorize(size: body?.count ?? 1, reserve: false)
        if channel == .lan { try LocalNetwork.check(directory) }

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 30
        config.allowsCellularAccess = !wifiOnly
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        let session = URLSession(configuration: config, delegate: DirectoryDelegate(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        var request = URLRequest(url: directory.appendingPathComponent(name))
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        request.setValue("no-cache, no-store", forHTTPHeaderField: "Cache-Control")
        if let body {
            request.httpMethod = "PUT"
            request.httpBody = body
            request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            if once { request.setValue("*", forHTTPHeaderField: "If-None-Match") }
            _ = try await authorize(size: body.count, reserve: true)
        }
        try Task.checkCancellation()
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw StationError.offline }
        switch http.statusCode {
        case 404: throw StationError.missing
        case 409, 412: throw once ? StationError.invalidCode : StationError.offline
        case 200...204: break
        default: throw StationError.offline
        }
        if body != nil { return Data() }
        guard let length = http.value(forHTTPHeaderField: "Content-Length").flatMap(Int.init),
              (28...2 * mebibyte).contains(length),
              (http.value(forHTTPHeaderField: "Content-Encoding") ?? "identity").lowercased() == "identity"
        else { throw StationError.invalidData }
        // Reserve before consuming the stream. A truncated packet still costs its reservation.
        _ = try await authorize(size: length, reserve: true)
        var packet = Data(capacity: length)
        for try await byte in bytes {
            guard packet.count < length else { throw StationError.invalidData }
            if packet.count % 16_384 == 0 {
                try Task.checkCancellation()
                if wifiOnly && !monitor.currentPath.usesInterfaceType(.wifi) { throw StationError.wifi }
            }
            packet.append(byte)
        }
        guard packet.count == length else { throw StationError.invalidData }
        return packet
    }
}
