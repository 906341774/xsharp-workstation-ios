import Foundation
import Combine
import Network
import WebKit

struct MediaItem: Identifiable {
    let url: URL
    let video: Bool
    var id: URL { url }
}

@MainActor
final class StationModel: ObservableObject {
    @Published private(set) var status = "请先配对桌面"
    @Published private(set) var busy = false
    @Published private(set) var ready = false
    @Published private(set) var chats: [ArchivedChat] = []
    @Published var media: MediaItem?
    @Published var alert: String?

    private let monitor = NWPathMonitor()
    private var operation: Task<Void, Never>?
    private var root: URL?
    private var settings: SettingsStore?
    private var session: Session?
    private var stores = [UUID: WKWebsiteDataStore]()

    var snapshot: Snapshot { session?.snapshot ?? Snapshot() }
    var paired: Bool { session != nil }
    var channel: Channel? { session?.link.channel }
    var preferences: Preferences { settings?.value ?? Preferences() }

    init() {
        monitor.start(queue: DispatchQueue(label: "app.xsharp.workstation.path"))
        load()
    }

    func load() {
        do {
            let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                   appropriateFor: nil, create: true)
            let directory = try LocalFiles.directory(base.appendingPathComponent("Station", isDirectory: true))
            root = directory
            settings = try SettingsStore(directory: directory)
            if let link = try Keychain.load() {
                session = try Session(link: link, root: directory)
                chats = try session?.archive.chats() ?? []
                status = snapshot.confirmed ? "可手动同步" : "等待桌面确认"
            } else {
                status = "请先配对桌面"
            }
            ready = true
        } catch {
            status = (error as? StationError ?? .storage).rawValue
        }
    }

    func dataStore(for id: UUID) -> WKWebsiteDataStore {
        if let existing = stores[id] { return existing }
        let store: WKWebsiteDataStore
        if #available(iOS 17.0, *) {
            store = WKWebsiteDataStore(forIdentifier: id)
        } else {
            store = WKWebsiteDataStore.nonPersistent()
        }
        stores[id] = store
        return store
    }

    private func discardProfiles(_ ids: Set<UUID>) {
        for id in ids {
            stores.removeValue(forKey: id)
            if #available(iOS 17.0, *) {
                WKWebsiteDataStore.remove(forIdentifier: id) { [weak self] error in
                    if error != nil { self?.alert = "WebKit 未能清除旧账号分区，请在系统设置中检查。" }
                }
            }
        }
    }

    private func run(_ work: @escaping @MainActor () async throws -> Void) {
        guard ready, !busy else { return }
        busy = true
        let previous = Set(snapshot.profiles.values)
        operation = Task {
            defer {
                discardProfiles(previous.subtracting(snapshot.profiles.values))
                do { chats = try session?.archive.chats() ?? [] }
                catch { alert = StationError.storage.rawValue }
                busy = false
                operation = nil
            }
            do {
                try await work()
            } catch StationError.revoked {
                do {
                    try forget()
                    status = StationError.revoked.rawValue
                } catch {
                    status = "解绑未完成，请检查本机存储并重试。"
                    alert = status
                }
            } catch {
                if Task.isCancelled || error is CancellationError {
                    status = "操作中止，已提交的存档保留"
                } else {
                    let reason: StationError
                    switch error {
                    case let known as StationError: reason = known
                    case is URLError: reason = .offline
                    case is DecodingError: reason = .invalidData
                    default: reason = .storage
                    }
                    status = reason.rawValue
                    alert = status
                }
            }
        }
    }

    func cancel() { operation?.cancel() }

    private func client(_ channel: Channel, _ directory: URL) throws -> SyncChannel {
        guard let settings else { throw StationError.storage }
        return SyncChannel(transport: HTTPSDirectory(directory: directory, channel: channel,
                                                     monitor: monitor, settings: settings))
    }

    func pair(_ channel: Channel, address: String, code: String) {
        guard !paired, let root, let settings else { return }
        run { [self] in
            status = "正在提交配对请求"
            let directory = try channel.directory(address)
            let transport = try client(channel, directory)
            let link = try await transport.join(code: code, channel: channel, directory: directory, settings: settings)
            let newSession = try Session(link: link, root: root)
            try Keychain.save(link)
            session = newSession
            try await pull(newSession)
        }
    }

    func sync() {
        guard let session else { return }
        run { [self] in try await pull(session) }
    }

    private func pull(_ session: Session) async throws {
        status = "正在读取桌面状态"
        let link = session.link
        try await session.pull(from: client(link.channel, link.directory)) { status = $0 }
        if !snapshot.confirmed {
            status = "等待桌面确认，请确认后再次同步"
        } else {
            status = snapshot.selected.isEmpty ? "配置已接收，请在设置中勾选会话" : "同步完成"
        }
    }

    func unpair() {
        guard let link = session?.link else { return }
        run { [self] in
            try forget()
            status = "已解除本机配对，正在通知桌面"
            do {
                try await client(link.channel, link.directory).revoke(link)
                status = "已解绑"
            } catch {
                status = "本机已解绑，撤销请求未送达，请在桌面移除设备。"
                alert = status
            }
        }
    }

    private func forget() throws {
        let folder = session?.folder
        try Keychain.clear()
        session = nil
        media = nil
        chats = []
        if let folder { try FileManager.default.removeItem(at: folder) }
    }

    func setPolicy(_ policy: TransferPolicy) {
        guard !busy else { return }
        do {
            try settings?.update { $0.policy = policy }
            objectWillChange.send()
        } catch { alert = StationError.storage.rawValue }
    }

    func select(_ key: String, enabled: Bool) {
        guard !busy else { return }
        do {
            try session?.update {
                if enabled { $0.selected.insert(key) } else { $0.selected.remove(key) }
            }
            objectWillChange.send()
        } catch { alert = StationError.storage.rawValue }
    }

    func messages(_ chat: ArchivedChat, offset: Int) -> [Message] {
        do { return try session?.archive.messages(chat.id, offset: offset) ?? [] }
        catch { alert = StationError.storage.rawValue; return [] }
    }

    func open(_ message: Message) {
        guard let session else { return }
        run { [self] in
            status = "正在打开原件"
            let link = session.link
            let url = try await session.original(message, from: client(link.channel, link.directory))
            media = MediaItem(url: url, video: message.video == true)
            status = "原件已保存在本机"
        }
    }
}
