import Foundation

#if SWIFT_PACKAGE
import CSQLite
#else
import SQLite3
#endif

/// 可展示给用户的本地历史错误。数据库错误仅携带状态码，避免暴露原文或用户路径。
public enum HistoryStorageError: LocalizedError {
    case database(Int32)
    case invalidData
    case missingContent
    case newerSchema

    public var errorDescription: String? {
        switch self {
        case .database(let code): return L("本地历史数据库操作失败（%@）。请检查磁盘空间和访问权限。", String(describing: code))
        case .invalidData: return L("历史数据损坏或格式无效。原文件已保留，请勿直接清空数据目录。")
        case .missingContent: return L("历史的原始内容文件缺失，无法回放。")
        case .newerSchema: return L("历史由更新版本的 Clip3 创建，请使用更新版本打开。")
        }
    }
}

/// 串行维护 SQLite 元数据和按摘要命名的原件文件。
///
/// 每次保存接收完整的历史快照。调用方负责按照变更顺序提交，并在退出前等待最后一次保存。
/// actor 隔离保证同一实例的文件和数据库操作不会交错，无法协调其他实例或进程的写入。
public actor HistoryRepository {
    /// 使用当前应用标识作为目录名。即使旧版目录仍然存在，也不探测、迁移或清理它。
    /// 这样首次启动使用默认容量时，裁剪和孤立文件清理只会作用于本应用的目录。
    public nonisolated static var defaultDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(Clip3Identity.bundleIdentifier, isDirectory: true)
    }

    private let directory: URL
    private var database: SQLiteHistoryDatabase?
    /// 最近一次成功载入或提交的快照，用于计算下一次事务的增删改。
    private var committed: [UUID: HistoryEntry] = [:]
    /// 写入失败时保留尚未提交的原件，允许调用方仅重提元数据就能重试。
    private var pendingContent: [String: ClipboardContent] = [:]

    /// 指定包含 `History.sqlite` 和 `Contents/` 的根目录。首次载入时才访问磁盘。
    public init(directory: URL) { self.directory = directory }

    // MARK: - 读取与提交

    /// 打开索引，按最近复制在前返回元数据。原件由 ``content(for:)`` 按需读取。
    ///
    /// 已有原件而索引丢失时停止初始化。清理仅在所有元数据解码成功后进行，
    /// 范围限于文件名为合法摘要且索引不再引用的普通内容文件。
    public func load() throws -> [HistoryEntry] {
        // 先枚举原件，再决定能否新建索引。只还原了 Contents，或索引被截断时，
        // 若先创建空表，后续清理会把所有可恢复的原件误判为孤立文件。
        // 每次显式重载都重新打开数据库，失败时不能让 save 沿用上一次的连接。
        database = nil
        let storedIDs = try existingContentIDs()
        let url = directory.appendingPathComponent("History.sqlite")
        let opened = try SQLiteHistoryDatabase(url: url, canInitialize: storedIDs.isEmpty)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        let entries = try opened.load()
        committed = Dictionary(uniqueKeysWithValues: entries.map { ($0.id, $0) })
        database = opened
        // 只有完整解码元数据后，才能确认哪些文件不再被引用。
        for id in storedIDs.subtracting(entries.map(\.contentID)) { removeContentFile(id) }
        return entries
    }

    /// 先原子写入新增原件，再以一次 SQLite 事务提交元数据差异。
    ///
    /// 如果在两步之间退出，重启后可清理多出的孤立文件。已删除条目的原件
    /// 在事务成功后才回收，避免回滚时旧快照指向已删除的文件。
    ///
    /// - Parameters:
    ///   - entries: 全部待保留的条目，每条的 UUID 必须唯一。旧快照中此次缺席的条目将被删除。
    ///   - content: 按 ``ClipboardContent/contentID`` 索引的新增原件。仅修改固定或 OCR 状态时可省略。
    public func save(_ entries: [HistoryEntry], adding content: [String: ClipboardContent] = [:]) throws {
        if database == nil { _ = try load() }
        guard let database else { throw HistoryStorageError.invalidData }
        pendingContent.merge(content) { _, new in new }
        for entry in entries {
            let url = try contentURL(entry.contentID)
            if !FileManager.default.fileExists(atPath: url.path) {
                guard let payload = pendingContent[entry.contentID], payload.contentID == entry.contentID else {
                    throw HistoryStorageError.missingContent
                }
                let encoded = try JSONEncoder().encode(payload)
                try encoded.write(to: url, options: .atomic)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            }
        }
        let next = Dictionary(uniqueKeysWithValues: entries.map { ($0.id, $0) })
        let removed = committed.keys.filter { next[$0] == nil }
        let changed = entries.filter { committed[$0.id] != $0 }
        try database.commit(changed: changed, removed: Array(removed))
        let unused = Set(committed.values.map(\.contentID)).subtracting(entries.map(\.contentID))
        committed = next
        // 清理失败不回滚已提交的历史；下次启动继续清理即可。
        for id in unused { removeContentFile(id) }
        pendingContent.removeAll()
    }

    /// 优先返回待写入的原件。从磁盘读取时重新计算摘要，拒绝内容与文件名不符的记录。
    ///
    /// 这里按摘要寻址，调用方仍需核对条目在异步读取期间是否被删除。
    public func content(for entry: HistoryEntry) throws -> ClipboardContent {
        if let pending = pendingContent[entry.contentID] { return pending }
        let url = try contentURL(entry.contentID)
        guard FileManager.default.fileExists(atPath: url.path) else { throw HistoryStorageError.missingContent }
        let content = try JSONDecoder().decode(ClipboardContent.self, from: Data(contentsOf: url))
        guard content.contentID == entry.contentID else { throw HistoryStorageError.invalidData }
        return content
    }

    // MARK: - 原件目录与回收

    private func existingContentIDs() throws -> Set<String> {
        let folder = directory.appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try FileManager.default.createDirectory(
            at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // 不跟随外部目录链接执行清理。枚举失败时向调用方报告，避免把读失败解释成空目录。
        guard try folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false else {
            throw HistoryStorageError.invalidData
        }
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        var ids = Set<String>()
        for url in files where url.pathExtension == "clip" {
            let id = url.deletingPathExtension().lastPathComponent
            if (try? contentURL(id)) != nil { ids.insert(id) }
        }
        return ids
    }

    /// 文件路径只能来自固定长度十六进制内容摘要，不能把数据库中的任意字符串拼成路径。
    private func contentURL(_ id: String) throws -> URL {
        guard id.count == 64, id.allSatisfy({ "0123456789abcdef".contains($0) }) else {
            throw HistoryStorageError.invalidData
        }
        return directory.appendingPathComponent("Contents", isDirectory: true).appendingPathComponent(id + ".clip")
    }

    /// 清理规则同时用于启动补偿与主动删除。即使目录恰好具有摘要文件名，
    /// 也不能交给会递归删除整个目录的 removeItem。
    private func removeContentFile(_ id: String) {
        guard let url = try? contentURL(id),
            let values = try? url.resourceValues(forKeys: [.fileResourceTypeKey]),
            values.fileResourceType == .regular
        else { return }
        try? FileManager.default.removeItem(at: url)
    }
}

// MARK: - SQLite 索引

/// 仅由 ``HistoryRepository`` 使用的数据库连接。每条语句在作用域结束时释放。
private final class SQLiteHistoryDatabase {
    private var handle: OpaquePointer?
    /// 对应 SQLite 的 SQLITE_TRANSIENT。绑定时立即复制 Swift 暂存的字符串和字节，
    /// 因为执行 sqlite3_step 时，withUnsafeBytes 的指针已经离开有效期。
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(url: URL, canInitialize: Bool) throws {
        guard canInitialize || FileManager.default.fileExists(atPath: url.path) else {
            throw HistoryStorageError.invalidData
        }
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX | (canInitialize ? SQLITE_OPEN_CREATE : 0)
        let result = sqlite3_open_v2(url.path, &handle, flags, nil)
        guard result == SQLITE_OK else {
            sqlite3_close(handle)
            handle = nil
            throw HistoryStorageError.database(result)
        }
        do {
            sqlite3_busy_timeout(handle, 2_000)
            // SQLite 会将空文件视作版本 0 的新库。在切换 WAL 或创建表之前验证，
            // 保证已有原件而索引不可用时，不对索引执行初始化写入。
            let version = try scalar("PRAGMA user_version")
            guard version <= 1 else { throw HistoryStorageError.newerSchema }
            guard version == 1 || (version == 0 && canInitialize) else { throw HistoryStorageError.invalidData }
            try execute("PRAGMA journal_mode=WAL")
            try execute("PRAGMA synchronous=FULL")
            try execute("PRAGMA secure_delete=ON")
            if version == 0 {
                try execute("BEGIN IMMEDIATE")
                do {
                    try execute(
                        "CREATE TABLE entries (id TEXT PRIMARY KEY, copied_at REAL NOT NULL, sort_order INTEGER NOT NULL, metadata BLOB NOT NULL)"
                    )
                    try execute("CREATE INDEX entries_by_order ON entries(sort_order DESC)")
                    try execute("PRAGMA user_version=1")
                    try execute("COMMIT")
                } catch {
                    try? execute("ROLLBACK")
                    throw error
                }
            }
        } catch {
            sqlite3_close(handle)
            handle = nil
            throw error
        }
    }

    deinit { sqlite3_close(handle) }

    func load() throws -> [HistoryEntry] {
        let statement = try prepare(
            "SELECT id,metadata FROM entries ORDER BY sort_order DESC, copied_at DESC, rowid DESC")
        defer { sqlite3_finalize(statement) }
        var result: [HistoryEntry] = []
        while true {
            let status = sqlite3_step(statement)
            if status == SQLITE_DONE { break }
            guard status == SQLITE_ROW else { throw HistoryStorageError.database(status) }
            guard let bytes = sqlite3_column_blob(statement, 1), let storedID = sqlite3_column_text(statement, 0) else {
                throw HistoryStorageError.invalidData
            }
            let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 1)))
            guard let entry = try? JSONDecoder().decode(HistoryEntry.self, from: data),
                entry.id.uuidString == String(cString: storedID), entry.byteCount >= 0,
                entry.contentID.count == 64, entry.contentID.allSatisfy({ "0123456789abcdef".contains($0) })
            else { throw HistoryStorageError.invalidData }
            result.append(entry)
        }
        return result
    }

    /// 只更新变化的记录，不在每次复制时重写整个历史库；删除与新增在同一事务中提交。
    func commit(changed: [HistoryEntry], removed: [UUID]) throws {
        try execute("BEGIN IMMEDIATE")
        do {
            let deleting = try prepare("DELETE FROM entries WHERE id=?")
            defer { sqlite3_finalize(deleting) }
            for id in removed {
                sqlite3_reset(deleting)
                sqlite3_clear_bindings(deleting)
                try check(sqlite3_bind_text(deleting, 1, id.uuidString, -1, transient))
                try step(deleting)
            }
            let inserting = try prepare(
                "INSERT INTO entries(id,copied_at,sort_order,metadata) VALUES(?,?,?,?) ON CONFLICT(id) DO UPDATE SET copied_at=excluded.copied_at,sort_order=excluded.sort_order,metadata=excluded.metadata"
            )
            defer { sqlite3_finalize(inserting) }
            for entry in changed {
                sqlite3_reset(inserting)
                sqlite3_clear_bindings(inserting)
                try check(sqlite3_bind_text(inserting, 1, entry.id.uuidString, -1, transient))
                try check(sqlite3_bind_double(inserting, 2, entry.copiedAt.timeIntervalSince1970))
                try check(sqlite3_bind_int64(inserting, 3, entry.order))
                let data = try JSONEncoder().encode(entry)
                try data.withUnsafeBytes { buffer in
                    try check(sqlite3_bind_blob(inserting, 4, buffer.baseAddress, Int32(buffer.count), transient))
                }
                try step(inserting)
            }
            try execute("COMMIT")
            // 删除后主动截断 WAL，缩短已删除正文在数据库日志中的残留时间；
            // 不宣称 SSD、系统快照或备份中的字节因此被安全擦除。
            if !removed.isEmpty { try? execute("PRAGMA wal_checkpoint(TRUNCATE)") }
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    private func check(_ status: Int32) throws { if status != SQLITE_OK { throw HistoryStorageError.database(status) } }
    private func step(_ statement: OpaquePointer) throws {
        let status = sqlite3_step(statement)
        guard status == SQLITE_DONE else { throw HistoryStorageError.database(status) }
    }
    private func prepare(_ sql: String) throws -> OpaquePointer {
        var statement: OpaquePointer?
        try check(sqlite3_prepare_v2(handle, sql, -1, &statement, nil))
        guard let statement else { throw HistoryStorageError.invalidData }
        return statement
    }
    private func execute(_ sql: String) throws { try check(sqlite3_exec(handle, sql, nil, nil, nil)) }
    private func scalar(_ sql: String) throws -> Int32 {
        let statement = try prepare(sql)
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else { throw HistoryStorageError.invalidData }
        return sqlite3_column_int(statement, 0)
    }
}
