import Foundation
import SQLite3

struct ArchivedChat: Identifiable {
    let id: String
    let account: String
    let color: String
    let title: String
    let count: Int64
}

private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

private enum BindingValue {
    case text(String)
    case number(Int64)
    case blob(Data)

    func bind(to statement: OpaquePointer, at index: Int32) throws {
        let result: Int32
        switch self {
        case .text(let value):
            result = sqlite3_bind_text(statement, index, value, -1, transient)
        case .number(let value):
            result = sqlite3_bind_int64(statement, index, value)
        case .blob(let value):
            result = value.withUnsafeBytes {
                sqlite3_bind_blob(statement, index, $0.baseAddress, Int32($0.count), transient)
            }
        }
        guard result == SQLITE_OK else { throw StationError.storage }
    }
}

// One connection and one file per pairing, accessed serially by the foreground session.
final class Archive {
    static let pageSize = 30
    private var db: OpaquePointer?

    init(directory: URL) throws {
        let file = directory.appendingPathComponent("archive.sqlite")
        guard sqlite3_open(file.path, &db) == SQLITE_OK else {
            sqlite3_close(db)
            db = nil
            throw StationError.storage
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        try execute("""
            CREATE TABLE IF NOT EXISTS chats (
                key TEXT PRIMARY KEY, account TEXT NOT NULL, color TEXT NOT NULL,
                title TEXT NOT NULL, page INTEGER NOT NULL
            )
            """)
        try execute("""
            CREATE TABLE IF NOT EXISTS messages (
                chat TEXT NOT NULL, id TEXT NOT NULL, time INTEGER NOT NULL,
                body BLOB NOT NULL, PRIMARY KEY(chat, id)
            )
            """)
        try execute("CREATE INDEX IF NOT EXISTS chronology ON messages(chat, time, id)")
    }

    deinit { sqlite3_close(db) }

    private func rows<T>(_ sql: String, _ args: [BindingValue],
                         _ decode: (OpaquePointer) throws -> T) throws -> [T] {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw StationError.storage
        }
        defer { sqlite3_finalize(stmt) }
        for (offset, value) in args.enumerated() { try value.bind(to: stmt, at: Int32(offset + 1)) }
        var result = [T]()
        while true {
            switch sqlite3_step(stmt) {
            case SQLITE_ROW: result.append(try decode(stmt))
            case SQLITE_DONE: return result
            default: throw StationError.storage
            }
        }
    }

    private func execute(_ sql: String, _ args: [BindingValue] = []) throws {
        _ = try rows(sql, args) { _ in () }
    }

    private func message(_ row: OpaquePointer) throws -> Message {
        guard let pointer = sqlite3_column_blob(row, 0) else { throw StationError.storage }
        let bytes = Data(bytes: pointer, count: Int(sqlite3_column_bytes(row, 0)))
        return try JSONDecoder().decode(Message.self, from: bytes)
    }

    func cursor(_ key: String) throws -> Int64 {
        try rows("SELECT page FROM chats WHERE key=?", [.text(key)]) { sqlite3_column_int64($0, 0) }.first ?? 0
    }

    func chats() throws -> [ArchivedChat] {
        try rows("""
            SELECT c.key, c.account, c.color, c.title, COUNT(*)
            FROM chats c JOIN messages m ON m.chat=c.key
            GROUP BY c.key ORDER BY MAX(m.time) DESC, c.key
            """, []) { row in
            ArchivedChat(id: String(cString: sqlite3_column_text(row, 0)),
                         account: String(cString: sqlite3_column_text(row, 1)),
                         color: String(cString: sqlite3_column_text(row, 2)),
                         title: String(cString: sqlite3_column_text(row, 3)),
                         count: sqlite3_column_int64(row, 4))
        }
    }

    func messages(_ key: String, offset: Int = 0) throws -> [Message] {
        try rows("SELECT body FROM messages WHERE chat=? ORDER BY time DESC, id DESC LIMIT ? OFFSET ?",
                 [.text(key), .number(Int64(Self.pageSize)), .number(Int64(offset))], message)
    }

    // Never advance a cursor separately from its message writes.
    func commit(_ page: ArchivePage, number: Int64, account: Account, chat: Conversation) throws {
        let key = chat.key(account: account.id)
        guard page.accountId == account.id, page.conversationId == chat.id,
              number > 0, number <= chat.lastPage, try cursor(key) == number - 1
        else { throw StationError.invalidData }
        try execute("BEGIN IMMEDIATE")
        do {
            for incoming in page.messages {
                try incoming.validate()
                let ids: [BindingValue] = [.text(key), .text(incoming.id)]
                let existing = try rows("SELECT body FROM messages WHERE chat=? AND id=?", ids, message).first
                let merged = try existing?.merging(incoming) ?? incoming
                try execute("INSERT OR REPLACE INTO messages(chat,id,time,body) VALUES(?,?,?,?)",
                            ids + [.number(merged.time), .blob(try JSONEncoder().encode(merged))])
            }
            try execute("INSERT OR REPLACE INTO chats(key,account,color,title,page) VALUES(?,?,?,?,?)",
                        [.text(key), .text(account.name), .text(account.color), .text(chat.title), .number(number)])
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }
}
