import CryptoKit
import Foundation
import XCTest
@testable import WorkStation

final class PolicyTests: XCTestCase {
    func testProfilesAndSelectionAreScopedToAccount() throws {
        let chat = Conversation(id: "same", title: "Chat", lastPage: 1)
        let a = Account(id: "a", name: "A", color: "#334455", conversations: [chat])
        let b = Account(id: "b", name: "B", color: "#112233", conversations: [chat])
        var snapshot = Snapshot()
        try snapshot.receive(DesktopState(confirmed: true, updatedAt: 1, accounts: [a, b]), now: 1)
        let first = try XCTUnwrap(snapshot.profiles[a.id])
        let second = try XCTUnwrap(snapshot.profiles[b.id])
        XCTAssertNotEqual(first, second)
        snapshot.selected.insert(chat.key(account: a.id))
        let data = try JSONEncoder().encode(snapshot)
        var reopened = try JSONDecoder().decode(Snapshot.self, from: data)
        try reopened.receive(DesktopState(confirmed: true, updatedAt: 2, accounts: [b]), now: 2)
        XCTAssertEqual(reopened.profiles, [b.id: second])
        XCTAssertTrue(reopened.selected.isEmpty)
        try reopened.receive(DesktopState(confirmed: true, updatedAt: 3, accounts: [b, a]), now: 3)
        XCTAssertNotEqual(reopened.profiles[a.id], first)
        XCTAssertEqual(reopened.profiles[b.id], second)
    }

    func testBundledLicenseAndNotice() throws {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "LICENSE", withExtension: nil))
        let license = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(license.contains("PolyForm Noncommercial License 1.0.0"))
        XCTAssertTrue(license.contains("Required Notice:"))
        XCTAssertTrue(license.contains("X# - WorkStation"))
    }

    func testCodeWindowAndSingleUse() throws {
        let code = try PairingHistory.normalize(String(repeating: "ab-", count: 16))
        XCTAssertEqual(code, String(repeating: "AB", count: 16))
        XCTAssertThrowsError(try PairingHistory.normalize("123"))
        let offer = Offer(issuedAt: 1000, expiresAt: 601000)
        XCTAssertThrowsError(try offer.check(at: 999))
        XCTAssertThrowsError(try offer.check(at: 601000))
        XCTAssertThrowsError(try Offer(issuedAt: 1000, expiresAt: 601001).check(at: 1000))
        XCTAssertThrowsError(try Offer(issuedAt: 0, expiresAt: 100).check(at: 1))
        var history = PairingHistory()
        let hash = digest(Data(code.utf8))
        try history.consume(hash, offer: offer, now: 1000)
        var restored = try JSONDecoder().decode(PairingHistory.self, from: JSONEncoder().encode(history))
        XCTAssertThrowsError(try restored.consume(hash, offer: offer, now: 600999))
    }

    func testWifiLimitAndRollover() throws {
        var preferences = Preferences()
        let today = Calendar.current.startOfDay(for: Date())
        let tomorrow = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: 1, to: today))
        preferences.policy.dailyMiB = 1
        XCTAssertThrowsError(try preferences.reserve(1, wifi: false, now: today))
        try preferences.reserve(mebibyte - 1, wifi: true, now: today)
        XCTAssertThrowsError(try preferences.reserve(2, wifi: true, now: today))
        try preferences.reserve(1, wifi: true, now: today)
        XCTAssertThrowsError(try preferences.reserve(1, wifi: true, now: today))
        XCTAssertEqual(preferences.used(on: today), mebibyte)
        try preferences.reserve(1, wifi: true, now: tomorrow)
        XCTAssertEqual(preferences.used(on: tomorrow), 1)
        preferences.policy = TransferPolicy(wifiOnly: false, dailyMiB: 0)
        try preferences.reserve(2 * mebibyte, wifi: false, now: tomorrow)
        XCTAssertThrowsError(try preferences.reserve(Int.max, wifi: true, now: tomorrow))
    }

    func testDirectoryRestrictions() throws {
        XCTAssertNoThrow(try Channel.webDAV.directory("https://example.org/dav/"))
        for address in ["http://example.org", "https://user@example.org", "https://example.org/a?b",
                        "https://example.org/#x", "https://example.org/%2E%2E/a", "https://example.org/a%5Cb"] {
            XCTAssertThrowsError(try Channel.lan.directory(address))
        }
    }

    func testConfirmationHeartbeatAndRevocation() throws {
        var snapshot = Snapshot()
        let a = Account(id: "a", name: "A", color: "#103050", conversations: [])
        try snapshot.receive(DesktopState(confirmed: false, updatedAt: 10, accounts: [a]), now: 10)
        XCTAssertTrue(snapshot.accounts.isEmpty)
        try snapshot.receive(DesktopState(confirmed: true, updatedAt: 11, accounts: [a]), now: 11)
        XCTAssertTrue(snapshot.online(at: 300010))
        XCTAssertFalse(snapshot.online(at: 300011))
        XCTAssertThrowsError(try snapshot.receive(DesktopState(confirmed: false, updatedAt: 10, accounts: nil), now: 20)) {
            XCTAssertEqual($0 as? StationError, .stale)
        }
        XCTAssertThrowsError(try snapshot.receive(DesktopState(confirmed: false, updatedAt: 12, accounts: nil), now: 20)) {
            XCTAssertEqual($0 as? StationError, .revoked)
        }
    }

    func testDerivationAndAuthenticatedFileNames() throws {
        // Reference digests computed independently with Node's SHA-256 and hkdfSync.
        let code = String(repeating: "AB", count: 16)
        let pair = Envelope.derive(code: code, salt: digest(Data(code.utf8)), context: "xclient-pair")
        let device = Envelope.derive(code: code, salt: "fixture-id", context: "xclient-device")
        XCTAssertEqual(pair.withUnsafeBytes { digest(Data($0)) },
                       "b6aa097d1b46050145625b4351d66026fa06d63591cf55247762047cbe713acf")
        XCTAssertEqual(device.withUnsafeBytes { digest(Data($0)) },
                       "81cf640e522bc690b12d99fa33b7c79e42f8fca0a23c3a5af3b8f22f08630a9b")
        XCTAssertEqual(Conversation(id: "c", title: "", lastPage: 0).key(account: "a"),
                       "b179f49283f586ae1922b625af4017aecdf77e7ee175c0af675abea14252a666")
        let body = Data("test".utf8)
        let packet = try Envelope.seal(body, name: "file.1", key: device)
        XCTAssertEqual(packet.count, body.count + 28)
        XCTAssertEqual(try Envelope.open(packet, name: "file.1", key: device), body)
        XCTAssertThrowsError(try Envelope.open(packet, name: "file.2", key: device))
        XCTAssertThrowsError(try Envelope.open(packet, name: "file.1", key: pair))
    }
}
