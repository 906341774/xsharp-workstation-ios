import CryptoKit
import Foundation
import XCTest
@testable import WorkStation

private actor TestDirectory: DirectoryTransport {
    private var files = [String: Data]()
    private(set) var reads = [String]()
    private(set) var registrations = 0

    func get(_ name: String) throws -> Data {
        reads.append(name)
        guard let data = files[name] else { throw StationError.missing }
        return data
    }

    func put(_ name: String, packet: Data, once: Bool) throws {
        if once {
            registrations += 1
            if files[name] != nil { throw StationError.invalidCode }
        }
        files[name] = packet
    }
}

final class SyncTests: XCTestCase {
    private func temporaryFolder() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        return try LocalFiles.directory(root)
    }

    private func testLink() throws -> DeviceLink {
        let key = SymmetricKey(size: .bits256)
        return DeviceLink(id: UUID().uuidString.lowercased(), channel: .webDAV,
                          directory: try Channel.webDAV.directory("https://example.org/"),
                          secret: key.withUnsafeBytes { Data($0) })
    }

    func testDuplicateIDsAreScopedAndBadPagesRollBack() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let db = try Archive(directory: folder)
        let chat = Conversation(id: "c", title: "Chat", lastPage: 2)
        let first = Message(id: "m", time: 1, title: "sender", text: "old", original: digest(Data()), video: true)
        let second = Message(id: "m", time: 2, text: "new")
        for id in ["a", "b"] {
            let account = Account(id: id, name: id, color: "#012345", conversations: [chat])
            let page = ArchivePage(accountId: id, conversationId: chat.id, messages: [first, second])
            try db.commit(page, number: 1, account: account, chat: chat)
            let key = chat.key(account: id)
            let rows = try db.messages(key)
            XCTAssertEqual(rows.count, 1)
            XCTAssertEqual(rows.first?.text, "new")
            XCTAssertEqual(rows.first?.title, "sender")
            XCTAssertEqual(rows.first?.video, true)
            let bad = ArchivePage(accountId: id, conversationId: chat.id,
                                  messages: [Message(id: "next", time: 3), Message(id: "", time: 4)])
            XCTAssertThrowsError(try db.commit(bad, number: 2, account: account, chat: chat))
            XCTAssertEqual(try db.cursor(key), 1)
            XCTAssertEqual(try db.messages(key), rows)
        }
        XCTAssertEqual(try db.chats().count, 2)
    }

    @MainActor
    func testConditionalJoinAndReceiptOnDisk() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let dir = TestDirectory()
        let channel = SyncChannel(transport: dir)
        let code = String(repeating: "D", count: 32)
        let hash = digest(Data(code.utf8))
        let bootstrap = Envelope.derive(code: code, salt: hash, context: "xclient-pair")
        let now = milliseconds()
        try await channel.write(hash + ".offer", key: bootstrap, payload: Offer(issuedAt: now, expiresAt: now + 600000))
        let url = try Channel.lan.directory("https://localhost/")
        let link = try await channel.join(code: code, channel: .lan, directory: url, settings: SettingsStore(directory: root))
        struct Join: Decodable { let id: String; let name: String; let at: Int64 }
        let request: Join = try await channel.json(hash + ".join", key: bootstrap)
        XCTAssertEqual(request.id, link.id)
        XCTAssertTrue(request.name.hasPrefix("iOS-"))
        do {
            _ = try await channel.join(code: code, channel: .lan, directory: url, settings: SettingsStore(directory: root))
            XCTFail("Reused a code")
        } catch StationError.invalidCode {}
        let registrations = await dir.registrations
        XCTAssertEqual(registrations, 1)
    }

    @MainActor
    func testIncrementalSyncAfterReopenAndManualMedia() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let link = try testLink()
        let dir = TestDirectory()
        let channel = SyncChannel(transport: dir)
        let session = try Session(link: link, root: root)
        try await session.pull(from: channel) { _ in }
        XCTAssertFalse(session.snapshot.confirmed)
        let chat = Conversation(id: "c", title: "Chosen", lastPage: 2)
        let other = Conversation(id: "other", title: "Other", lastPage: 5)
        let account = Account(id: "a", name: "A", color: "#FF0000", conversations: [chat, other])
        let state = DesktopState(confirmed: true, updatedAt: milliseconds() - 600000, accounts: [account])
        try await channel.write(link.id + ".state", key: link.key, payload: state)
        try await session.pull(from: channel) { _ in }
        XCTAssertFalse(session.snapshot.online(at: milliseconds()))
        XCTAssertTrue(try session.archive.chats().isEmpty)
        let key = chat.key(account: account.id)
        try session.update { $0.selected = [key] }
        let prefix = link.id + "." + key + "."
        let hash = digest(Data([2, 3, 4]))
        let first = Message(id: "m", time: 1, text: "A", original: hash)
        try await channel.write(prefix + "1", key: link.key, payload:
            ArchivePage(accountId: "a", conversationId: "c", messages: [first]))
        do {
            try await session.pull(from: channel) { _ in }
            XCTFail("Missing second page")
        } catch StationError.missing {}
        XCTAssertEqual(try session.archive.cursor(key), 1)
        let reopened = try Session(link: link, root: root)
        let second = Message(id: "m", time: 2, text: "B")
        try await channel.write(prefix + "2", key: link.key, payload:
            ArchivePage(accountId: "a", conversationId: "c", messages: [second, Message(id: "n", time: 3)]))
        try await reopened.pull(from: channel) { _ in }
        try await reopened.pull(from: channel) { _ in }
        XCTAssertEqual(try reopened.archive.cursor(key), 2)
        let rows = try reopened.archive.messages(key)
        XCTAssertEqual(rows.map(\.id), ["n", "m"])
        XCTAssertEqual(rows.last?.text, "B")
        XCTAssertEqual(rows.last?.original, hash)
        let reads = await dir.reads
        XCTAssertEqual(reads.filter { $0 == prefix + "1" }.count, 1)
        XCTAssertFalse(reads.contains { $0.contains(".media.") })

        let media = link.id + ".media." + hash + "."
        func supply(_ i: Int, _ bytes: [UInt8]) async throws {
            let name = media + String(i)
            try await dir.put(name, packet: Envelope.seal(Data(bytes), name: name, key: link.key), once: false)
        }
        try await supply(0, [0, 2, 3])
        try await supply(1, [1, 5])
        do {
            _ = try await reopened.original(first, from: channel)
            XCTFail("Accepted invalid digest")
        } catch StationError.invalidData {}
        try await supply(1, [1, 4])
        let file = try await reopened.original(first, from: channel)
        XCTAssertEqual(try Data(contentsOf: file), Data([2, 3, 4]))
        _ = try await reopened.original(first, from: channel)
        let finalReads = await dir.reads
        XCTAssertEqual(finalReads.filter { $0 == media + "0" }.count, 2)
    }
}
