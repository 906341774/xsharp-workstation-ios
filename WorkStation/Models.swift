import Foundation

let mebibyte = 1_048_576

func milliseconds() -> Int64 {
    Int64(Date().timeIntervalSince1970 * 1_000)
}

enum StationError: String, LocalizedError {
    case address = "请输入专用 HTTPS 目录。局域网模式只允许本地地址。"
    case invalidCode = "配对码错误、已使用或已过期。请在桌面生成新码。"
    case missing = "桌面文件尚未就绪，请稍后重试。"
    case invalidData = "桌面数据无效或校验失败，已停止同步。"
    case stale = "桌面时间戳异常，请检查两端时钟。"
    case revoked = "桌面已撤销配对。"
    case offline = "无法连接同步目录，请检查网络、地址与证书。"
    case wifi = "等待 Wi-Fi 连接"
    case limit = "已达每日流量上限或剩余额度不足。"
    case storage = "无法访问本机存储，请检查可用空间。"
    case keychain = "无法访问本机钥匙串，请解锁后重试。"
    var errorDescription: String? { rawValue }
}

enum Channel: String, Codable, CaseIterable {
    case lan = "LAN"
    case webDAV = "WEBDAV"
    var title: String { self == .lan ? "局域网直连" : "WebDAV 中转" }

    func directory(_ input: String) throws -> URL {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parts = URLComponents(string: value), parts.scheme == "https",
              let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil,
              parts.query == nil, parts.fragment == nil, (1...65535).contains(parts.port ?? 443),
              !value.contains("\\"), !parts.path.contains("\\"), !parts.path.contains("\0"),
              !parts.path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }),
              !parts.percentEncodedPath.lowercased().contains("%2f"),
              let url = parts.url else { throw StationError.address }
        return url
    }
}

struct Offer: Codable {
    let issuedAt: Int64
    let expiresAt: Int64

    func check(at now: Int64) throws {
        guard issuedAt > 0, issuedAt <= now, now < expiresAt,
              expiresAt - issuedAt <= 600_000 else { throw StationError.invalidCode }
    }
}

struct PairingHistory: Codable {
    private var spent: [String: Int64] = [:]

    static func normalize(_ input: String) throws -> String {
        let code = input.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "-", with: "").uppercased()
        guard code.utf8.count == 32, code.allSatisfy({ $0.isHexDigit && $0.isASCII })
        else { throw StationError.invalidCode }
        return code
    }

    mutating func consume(_ hash: String, offer: Offer, now: Int64) throws {
        try offer.check(at: now)
        spent = spent.filter { $0.value > now }
        guard spent[hash] == nil else { throw StationError.invalidCode }
        spent[hash] = offer.expiresAt
    }
}

struct TransferPolicy: Codable {
    var wifiOnly = true
    var dailyMiB = 100

    func check(wifi: Bool, used: Int, bytes: Int) throws {
        guard wifi || !wifiOnly else { throw StationError.wifi }
        guard used >= 0, bytes >= 0, bytes <= Int.max - used,
              (0...Int.max / mebibyte).contains(dailyMiB),
              dailyMiB == 0 || used + bytes <= dailyMiB * mebibyte else {
            throw StationError.limit
        }
    }
}

struct Preferences: Codable {
    var policy = TransferPolicy()
    var history = PairingHistory()
    private var day: Date?
    private var bytes = 0

    func used(on date: Date = Date()) -> Int {
        day == Calendar.current.startOfDay(for: date) ? bytes : 0
    }

    mutating func reserve(_ size: Int, wifi: Bool, now: Date = Date()) throws {
        let previous = used(on: now)
        try policy.check(wifi: wifi, used: previous, bytes: size)
        day = Calendar.current.startOfDay(for: now)
        bytes = previous + size
    }
}

private func validID(_ value: String) -> Bool {
    value.utf16.count <= 256 && !value.contains("\0") &&
        !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
}

struct Conversation: Codable, Identifiable {
    let id: String
    let title: String
    let lastPage: Int64

    func key(account: String) -> String {
        digest(Data((account + "\0" + id).utf8))
    }
}

struct Account: Codable, Identifiable {
    let id: String
    let name: String
    let color: String
    let conversations: [Conversation]

    func validate() throws {
        guard validID(id), color.first == "#", color.utf8.count == 7,
              color.dropFirst().allSatisfy({ $0.isASCII && $0.isHexDigit }),
              Set(conversations.map(\.id)).count == conversations.count,
              conversations.allSatisfy({ validID($0.id) && $0.lastPage >= 0 })
        else { throw StationError.invalidData }
    }
}

struct DesktopState: Codable {
    let confirmed: Bool
    let updatedAt: Int64
    let accounts: [Account]?
}

struct Snapshot: Codable {
    private(set) var confirmed = false
    private(set) var heartbeat: Int64 = 0
    private(set) var accounts: [Account] = []
    private(set) var profiles: [String: UUID] = [:]
    var selected = Set<String>()
    var lastSync: Date?

    func online(at now: Int64) -> Bool {
        heartbeat > 0 && now - heartbeat < 300_000
    }

    mutating func receive(_ state: DesktopState, now: Int64) throws {
        guard state.updatedAt > 0, state.updatedAt >= heartbeat, state.updatedAt <= now + 60_000
        else { throw StationError.stale }
        if !state.confirmed {
            guard !confirmed else { throw StationError.revoked }
            heartbeat = state.updatedAt
            return
        }
        guard let incoming = state.accounts, Set(incoming.map(\.id)).count == incoming.count
        else { throw StationError.invalidData }
        for account in incoming { try account.validate() }
        var keys = Set<String>()
        var ids = [String: UUID]()
        for account in incoming {
            ids[account.id] = profiles[account.id] ?? UUID()
            for chat in account.conversations { keys.insert(chat.key(account: account.id)) }
        }
        profiles = ids
        accounts = incoming
        selected.formIntersection(keys)
        heartbeat = state.updatedAt
        confirmed = true
    }
}

struct ArchivePage: Codable {
    let accountId: String
    let conversationId: String
    let messages: [Message]
}

struct Message: Codable, Identifiable, Equatable {
    let id: String
    let time: Int64
    var title: String?
    var text: String?
    var thumbnail: String?
    var original: String?
    var video: Bool?

    func validate() throws {
        guard validID(id) else { throw StationError.invalidData }
        if let hash = original, !hash.isEmpty {
            guard hash.utf8.count == 64, hash.allSatisfy({ $0.isASCII && $0.isHexDigit && !$0.isUppercase })
            else { throw StationError.invalidData }
        }
        if let preview = thumbnail, !preview.isEmpty {
            guard preview.utf8.count <= 350_000, Data(base64Encoded: preview) != nil
            else { throw StationError.invalidData }
        }
    }

    // Later desktop pages may contain only part of a previously archived message.
    func merging(_ newer: Message) throws -> Message {
        guard id == newer.id else { throw StationError.invalidData }
        var result = newer
        if (newer.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { result.title = title }
        if (newer.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { result.text = text }
        if (newer.thumbnail ?? "").isEmpty { result.thumbnail = thumbnail }
        if (newer.original ?? "").isEmpty {
            result.original = original
            result.video = video
        }
        return result
    }
}
