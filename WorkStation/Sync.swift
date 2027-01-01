import CryptoKit
import Foundation

func digest(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

enum Envelope {
    static func derive(code: String, salt: String, context: String) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: Data(code.utf8)),
                               salt: Data(salt.utf8), info: Data(context.utf8), outputByteCount: 32)
    }

    static func seal(_ data: Data, name: String, key: SymmetricKey) throws -> Data {
        let box = try AES.GCM.seal(data, using: key, authenticating: Data(name.utf8))
        guard let packet = box.combined, packet.count <= 2 * mebibyte else { throw StationError.invalidData }
        return packet
    }

    static func open(_ data: Data, name: String, key: SymmetricKey) throws -> Data {
        guard (28...2 * mebibyte).contains(data.count),
              let box = try? AES.GCM.SealedBox(combined: data),
              let plain = try? AES.GCM.open(box, using: key, authenticating: Data(name.utf8))
        else { throw StationError.invalidData }
        return plain
    }
}

struct DeviceLink: Codable {
    let id: String
    let channel: Channel
    let directory: URL
    let secret: Data
    var key: SymmetricKey { SymmetricKey(data: secret) }
}

protocol DirectoryTransport {
    func get(_ name: String) async throws -> Data
    func put(_ name: String, packet: Data, once: Bool) async throws
}

struct SyncChannel {
    let transport: DirectoryTransport

    func read(_ name: String, key: SymmetricKey) async throws -> Data {
        let packet = try await transport.get(name)
        try Task.checkCancellation()
        return try Envelope.open(packet, name: name, key: key)
    }

    func json<T: Decodable>(_ name: String, key: SymmetricKey) async throws -> T {
        let bytes = try await read(name, key: key)
        return try JSONDecoder().decode(T.self, from: bytes)
    }

    func write<T: Encodable>(_ name: String, key: SymmetricKey, payload: T, once: Bool = false) async throws {
        let packet = try Envelope.seal(JSONEncoder().encode(payload), name: name, key: key)
        try await transport.put(name, packet: packet, once: once)
    }

    private struct Registration: Codable {
        let id: String
        let name: String
        let at: Int64
    }

    @MainActor
    func join(code input: String, channel: Channel, directory: URL, settings: SettingsStore) async throws -> DeviceLink {
        let code = try PairingHistory.normalize(input)
        let hash = digest(Data(code.utf8))
        let bootstrap = Envelope.derive(code: code, salt: hash, context: "xclient-pair")
        let offer: Offer
        do {
            offer = try await json(hash + ".offer", key: bootstrap)
        } catch StationError.missing {
            throw StationError.invalidCode
        }

        let id = UUID().uuidString.lowercased()
        let key = Envelope.derive(code: code, salt: id, context: "xclient-device")
        // Persist before the conditional PUT, even when its response may be lost.
        try settings.update { try $0.history.consume(hash, offer: offer, now: milliseconds()) }
        let registration = Registration(id: id, name: "iOS-" + id.prefix(8), at: milliseconds())
        try await write(hash + ".join", key: bootstrap, payload: registration, once: true)
        try offer.check(at: milliseconds())
        return DeviceLink(id: id, channel: channel, directory: directory, secret: key.withUnsafeBytes { Data($0) })
    }

    func revoke(_ link: DeviceLink) async throws {
        struct Revocation: Encodable { let enabled: Bool; let at: Int64 }
        try await write(link.id + ".revoke", key: link.key, payload: Revocation(enabled: false, at: milliseconds()))
    }
}

@MainActor
final class Session {
    let link: DeviceLink
    let folder: URL
    let archive: Archive
    private(set) var snapshot: Snapshot
    private var snapshotFile: URL { folder.appendingPathComponent("snapshot.json") }

    init(link: DeviceLink, root: URL) throws {
        self.link = link
        folder = try LocalFiles.directory(root.appendingPathComponent(link.id, isDirectory: true))
        archive = try Archive(directory: folder)
        snapshot = try LocalFiles.load(folder.appendingPathComponent("snapshot.json"), fallback: Snapshot())
        for file in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        where file.pathExtension == "part" { try FileManager.default.removeItem(at: file) }
    }

    func update(_ edit: (inout Snapshot) throws -> Void) throws {
        var next = snapshot
        try edit(&next)
        try LocalFiles.save(next, to: snapshotFile)
        snapshot = next
    }

    func pull(from channel: SyncChannel, progress: (String) -> Void) async throws {
        let state: DesktopState
        do {
            state = try await channel.json(link.id + ".state", key: link.key)
        } catch StationError.missing where !snapshot.confirmed {
            return
        }
        try update { try $0.receive(state, now: milliseconds()) }
        guard snapshot.confirmed else { return }
        progress("正在同步所选会话")
        for account in snapshot.accounts {
            for chat in account.conversations {
                let key = chat.key(account: account.id)
                guard snapshot.selected.contains(key) else { continue }
                var number = try archive.cursor(key)
                while number < chat.lastPage {
                    try Task.checkCancellation()
                    number += 1
                    progress("\(chat.title) · 第 \(number) / \(chat.lastPage) 页")
                    let page: ArchivePage = try await channel.json("\(link.id).\(key).\(number)", key: link.key)
                    try Task.checkCancellation()
                    try archive.commit(page, number: number, account: account, chat: chat)
                }
            }
        }
        try update { $0.lastSync = Date() }
    }

    func original(_ message: Message, from channel: SyncChannel) async throws -> URL {
        try message.validate()
        guard snapshot.confirmed, let hash = message.original, !hash.isEmpty else { throw StationError.invalidData }
        let target = folder.appendingPathComponent(hash + (message.video == true ? ".mp4" : ".image"))
        if FileManager.default.fileExists(atPath: target.path) { return target }

        let temp = folder.appendingPathComponent(UUID().uuidString + ".part")
        guard FileManager.default.createFile(atPath: temp.path, contents: nil,
                                             attributes: [.posixPermissions: 0o600]) else { throw StationError.storage }
        defer { try? FileManager.default.removeItem(at: temp) }
        let file = try FileHandle(forWritingTo: temp)
        defer { try? file.close() }
        var hasher = SHA256()
        var index = 0
        while true {
            try Task.checkCancellation()
            let chunk = try await channel.read("\(link.id).media.\(hash).\(index)", key: link.key)
            guard chunk.count > 1, let flag = chunk.first, flag <= 1 else { throw StationError.invalidData }
            let data = chunk.dropFirst()
            try file.write(contentsOf: data)
            hasher.update(data: data)
            if flag == 1 { break }
            index += 1
        }
        guard hasher.finalize().map({ String(format: "%02x", $0) }).joined() == hash
        else { throw StationError.invalidData }
        try file.synchronize()
        try file.close()
        try FileManager.default.moveItem(at: temp, to: target)
        return target
    }
}
