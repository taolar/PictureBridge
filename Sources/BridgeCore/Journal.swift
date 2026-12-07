import Foundation
import SQLite3

/// All receipts and allocated names live here. The lock also protects synchronous
/// journaling from inside PhotoKit's change block, before it commits a transaction.
public final class Journal: @unchecked Sendable {
    private var db: OpaquePointer?
    private let lock = NSRecursiveLock()
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    public init(url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            throw BridgeError("无法打开导入记录；为避免重复导入，已停止运行。")
        }
        do {
            try exec("PRAGMA journal_mode=WAL; PRAGMA synchronous=FULL; PRAGMA busy_timeout=5000;")
            try exec("""
            CREATE TABLE IF NOT EXISTS settings (id INTEGER PRIMARY KEY CHECK(id=1), data BLOB NOT NULL);
            CREATE TABLE IF NOT EXISTS receipts (
              id INTEGER PRIMARY KEY, identity TEXT NOT NULL, revision TEXT NOT NULL,
              path TEXT NOT NULL, folder TEXT NOT NULL, digest TEXT NOT NULL,
              importName TEXT NOT NULL, capture REAL NOT NULL, dateSource TEXT NOT NULL,
              discovered REAL NOT NULL, state TEXT NOT NULL, assetID TEXT,
              message TEXT NOT NULL DEFAULT '', attempts INTEGER NOT NULL DEFAULT 0,
              UNIQUE(identity, revision)
            );
            CREATE INDEX IF NOT EXISTS receipt_content ON receipts(identity,digest);
            CREATE INDEX IF NOT EXISTS receipt_digest ON receipts(digest);
            CREATE TABLE IF NOT EXISTS names (name TEXT PRIMARY KEY COLLATE NOCASE);

            """)
            try exec("BEGIN IMMEDIATE")
            do {
                let version = try scalar("PRAGMA user_version")
                guard ["0","1","2"].contains(version) else { throw BridgeError("导入记录版本较新，请更新图桥。") }
                if version != "2" {
                    try exec("""
                    CREATE TABLE folder_entries (
                        path TEXT PRIMARY KEY, identity TEXT NOT NULL, receipt INTEGER NOT NULL REFERENCES receipts(id)
                    );
                    INSERT INTO folder_entries(path,identity,receipt)
                    SELECT path,identity,id FROM (
                        SELECT path,identity,id,ROW_NUMBER() OVER (
                            PARTITION BY path ORDER BY CASE state WHEN 'imported' THEN 0
                            WHEN 'committing' THEN 1 WHEN 'uncertain' THEN 2
                            WHEN 'pending' THEN 3 WHEN 'failed' THEN 4 ELSE 5 END,id
                        ) AS priority FROM receipts
                    ) WHERE priority=1;
                    UPDATE receipts SET state='ignored',message='此位置已有一条导入记录。'
                    WHERE state='pending' AND EXISTS (
                        SELECT 1 FROM folder_entries e WHERE e.path=receipts.path AND e.receipt!=receipts.id
                    );
                    PRAGMA user_version=2;
                    """)
                    // Older receipts may use two spellings for the same path (e.g. /var and /private/var).
                    for entry in try folderEntries() {
                        let path = FilePaths.canonical(entry.path)
                        if path != entry.path {
                            try update("INSERT OR IGNORE INTO folder_entries(path,identity,receipt) VALUES(?,?,?)",
                                       [path,entry.identity,entry.receipt])
                            try update("DELETE FROM folder_entries WHERE path=?", [entry.path])
                        }
                    }
                }
                try exec("COMMIT")
            } catch { try? exec("ROLLBACK"); throw error }
            guard try scalar("PRAGMA quick_check") == "ok" else { throw BridgeError("导入记录校验失败；已停止自动导入，请导出诊断。") }
        } catch { sqlite3_close(db); db = nil; throw error }
    }
    deinit { sqlite3_close(db) }
    private func failure() -> BridgeError { BridgeError("保存导入记录失败：" + String(cString: sqlite3_errmsg(db))) }
    private func exec(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw failure() }
    }
    private func statement(_ sql: String, _ values: [Any?] = []) throws -> OpaquePointer {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let s = stmt else { throw failure() }
        for (i, value) in values.enumerated() {
            let n = Int32(i + 1)
            let result: Int32
            switch value {
            case let v as String: result = sqlite3_bind_text(s, n, v, -1, transient)
            case let v as Data: result = v.withUnsafeBytes { sqlite3_bind_blob(s, n, $0.baseAddress, Int32(v.count), transient) }
            case let v as Double: result = sqlite3_bind_double(s, n, v)
            case let v as Int64: result = sqlite3_bind_int64(s, n, v)
            case let v as Int: result = sqlite3_bind_int64(s, n, Int64(v))
            default: result = sqlite3_bind_null(s, n)
            }
            if result != SQLITE_OK { sqlite3_finalize(s); throw failure() }
        }
        return s
    }
    private func update(_ sql: String, _ values: [Any?] = []) throws {
        let s = try statement(sql, values); defer { sqlite3_finalize(s) }
        guard sqlite3_step(s) == SQLITE_DONE else { throw failure() }
    }
    private func scalar(_ sql: String, _ values: [Any?] = []) throws -> String? {
        let s = try statement(sql, values); defer { sqlite3_finalize(s) }
        let result = sqlite3_step(s)
        if result == SQLITE_DONE { return nil }
        guard result == SQLITE_ROW else { throw failure() }
        return sqlite3_column_text(s, 0).map { String(cString: $0) }
    }
    public func loadSettings() throws -> Settings? {
        lock.lock(); defer { lock.unlock() }
        let s = try statement("SELECT data FROM settings WHERE id=1"); defer { sqlite3_finalize(s) }
        let result = sqlite3_step(s)
        if result == SQLITE_DONE { return nil }
        guard result == SQLITE_ROW, let bytes = sqlite3_column_blob(s, 0) else { throw failure() }
        return try JSONDecoder().decode(Settings.self, from: Data(bytes: bytes, count: Int(sqlite3_column_bytes(s, 0))))
    }
    public func saveSettings(_ settings: Settings) throws {
        lock.lock(); defer { lock.unlock() }
        try update("INSERT OR REPLACE INTO settings(id,data) VALUES(1,?)", [try JSONEncoder().encode(settings)])
    }
    struct FolderEntry {
        let path: String
        let identity: String
        let receipt: Int64
        let sourceIdentity: String
        let revision: String
        let sourcePath: String
        let folder: String
        let state: ImportState
    }

    func folderEntries() throws -> [FolderEntry] {
        lock.lock(); defer { lock.unlock() }
        let stmt = try statement("""
            SELECT e.path,e.identity,r.id,r.identity,r.revision,r.path,r.folder,r.state
            FROM folder_entries e JOIN receipts r ON r.id=e.receipt
            """)
        defer { sqlite3_finalize(stmt) }
        func string(_ column: Int32) -> String { String(cString: sqlite3_column_text(stmt, column)) }
        var entries: [FolderEntry] = []
        while true {
            switch sqlite3_step(stmt) {
            case SQLITE_DONE: return entries
            case SQLITE_ROW:
                guard let state = ImportState(rawValue: string(7)) else { throw failure() }
                entries.append(FolderEntry(path: string(0), identity: string(1), receipt: sqlite3_column_int64(stmt, 2),
                                           sourceIdentity: string(3), revision: string(4), sourcePath: string(5),
                                           folder: string(6), state: state))
            default: throw failure()
            }
        }
    }

    private func remember(_ c: Candidate, receipt: Int64) throws {
        try update("""
            INSERT INTO folder_entries(path,identity,receipt) VALUES(?,?,?)
            ON CONFLICT(path) DO UPDATE SET identity=excluded.identity,receipt=excluded.receipt
            """, [c.path,c.identity,receipt])
    }

    // Only an unsubmitted image needs to be read again if it changed while waiting.
    func observe(_ c: Candidate, entry: FolderEntry) throws -> Bool {
        if entry.state == .pending || entry.state == .failed {
            if entry.sourceIdentity != c.identity || entry.revision != c.revision { return false }
        }
        if entry.path == c.path && entry.identity == c.identity &&
            entry.sourcePath == c.path && entry.folder == c.folderID.uuidString { return true }
        lock.lock(); defer { lock.unlock() }
        try exec("BEGIN IMMEDIATE")
        do {
            try remember(c, receipt: entry.receipt)
            try update("UPDATE receipts SET path=?,folder=? WHERE id=?", [c.path,c.folderID.uuidString,entry.receipt])
            try exec("COMMIT")
            return true
        } catch { try? exec("ROLLBACK"); throw error }
    }

    func forgetMissing(_ entries: [FolderEntry]) throws {
        guard !entries.isEmpty else { return }
        lock.lock(); defer { lock.unlock() }
        try exec("BEGIN IMMEDIATE")
        do {
            for entry in entries {
                try update("DELETE FROM folder_entries WHERE path=? AND receipt=?", [entry.path,entry.receipt])
            }
            try exec("COMMIT")
        } catch { try? exec("ROLLBACK"); throw error }
    }

    @discardableResult
    func enqueue(_ c: Candidate, digest: String, capture: Date, source: String, existing: FolderEntry? = nil) throws -> Int64? {
        lock.lock(); defer { lock.unlock() }
        try exec("BEGIN IMMEDIATE")
        do {
            var added: Int64?
            let receipt: Int64
            if let existing {
                receipt = existing.receipt
                // A retry, edit or rename before first import still owns one queue slot.
                try update("""
                    UPDATE receipts SET identity=?,revision=?,path=?,folder=?,digest=?,capture=?,dateSource=?,
                    state='pending',message='' WHERE id=? AND state IN ('pending','failed')
                    """, [c.identity,c.revision,c.path,c.folderID.uuidString,digest,capture.timeIntervalSince1970,source,receipt])
            } else if let previous = try scalar("""
                SELECT id FROM receipts WHERE identity=? ORDER BY CASE state WHEN 'imported' THEN 0
                WHEN 'committing' THEN 1 WHEN 'uncertain' THEN 2 ELSE 3 END,id LIMIT 1
                """, [c.identity]), let id = Int64(previous) {
                // The same physical file returned after a move or a temporarily removed watch.
                receipt = id
                try update("UPDATE receipts SET path=?,folder=? WHERE id=?", [c.path,c.folderID.uuidString,id])
                try update("""
                    UPDATE receipts SET revision=?,digest=?,capture=?,dateSource=? WHERE id=? AND state='pending'
                    """, [c.revision,digest,capture.timeIntervalSince1970,source,id])
            } else {
                let name = try allocateName(URL(fileURLWithPath: c.path).lastPathComponent)
                try update("""
                    INSERT INTO receipts(identity,revision,path,folder,digest,importName,capture,dateSource,discovered,state)
                    VALUES(?,?,?,?,?,?,?,?,?,'pending')
                    """, [c.identity,c.revision,c.path,c.folderID.uuidString,digest,name,capture.timeIntervalSince1970,source,Date().timeIntervalSince1970])
                receipt = sqlite3_last_insert_rowid(db)
                added = receipt
            }
            try remember(c, receipt: receipt)
            try exec("COMMIT")
            return added
        } catch { try? exec("ROLLBACK"); throw error }
    }
    private func allocateName(_ original: String) throws -> String {
        let url = URL(fileURLWithPath: original), ext = url.pathExtension
        let stem = url.deletingPathExtension().lastPathComponent
        var name = original, n = 2
        while try scalar("SELECT name FROM names WHERE name=? COLLATE NOCASE", [name]) != nil {
            name = stem + "_\(n)" + (ext.isEmpty ? "" : "." + ext); n += 1
        }
        try update("INSERT INTO names(name) VALUES(?)", [name]); return name
    }
    public func beginBatch(_ ids:[Int64]) throws {
        lock.lock(); defer {lock.unlock()}
        try exec("BEGIN IMMEDIATE")
        do {
            for id in ids {
                try update("UPDATE receipts SET state='committing',assetID=NULL,attempts=attempts+1,message='' WHERE id=? AND state='pending'",[id])
                guard sqlite3_changes(db)==1 else{throw BridgeError("导入队列已变化，请重新检查")}
            }
            try exec("COMMIT")
        }catch{try? exec("ROLLBACK");throw error}
    }
    public func prepare(id: Int64, assetID: String) throws {
        lock.lock(); defer { lock.unlock() }
        try update("UPDATE receipts SET assetID=?,attempts=attempts+CASE WHEN state='pending' THEN 1 ELSE 0 END,state='committing',message='' WHERE id=? AND state IN ('pending','committing')", [assetID,id])
        guard sqlite3_changes(db) == 1 else { throw BridgeError("导入队列发生变化，已中止本批次。") }
    }
    public func finish(id: Int64, assetID: String) throws {
        lock.lock(); defer { lock.unlock() }
        try update("UPDATE receipts SET state='imported',assetID=?,message='' WHERE id=?", [assetID,id])
    }
    public func mark(id: Int64, state: ImportState, message: String) throws {
        lock.lock(); defer { lock.unlock() }
        try update("UPDATE receipts SET state=?,message=? WHERE id=? AND state!='imported'", [state.rawValue,message,id])
    }
    public func retry(id: Int64) throws {
        lock.lock(); defer { lock.unlock() }
        try update("UPDATE receipts SET state='pending',assetID=NULL,message='' WHERE id=? AND state IN ('failed','uncertain')", [id])
    }
    public func records(states: [ImportState]? = nil, limit: Int = 200) throws -> [ImportRecord] {
        lock.lock(); defer { lock.unlock() }
        let whereClause = states.map { " WHERE state IN (" + $0.map { _ in "?" }.joined(separator: ",") + ")" } ?? ""
        let order = states == nil ? "discovered DESC,id DESC" : "capture ASC,id ASC"
        let s = try statement("SELECT id,identity,revision,path,folder,digest,importName,capture,dateSource,discovered,state,assetID,message,attempts FROM receipts" + whereClause + " ORDER BY " + order + " LIMIT ?", (states?.map { $0.rawValue as Any? } ?? []) + [limit])
        defer { sqlite3_finalize(s) }
        var result: [ImportRecord] = []
        func text(_ n: Int32) -> String { sqlite3_column_text(s,n).map { String(cString:$0) } ?? "" }
        while true {
            let step = sqlite3_step(s)
            if step == SQLITE_DONE { break }
            guard step == SQLITE_ROW else { throw failure() }
            guard let folder = UUID(uuidString:text(4)), let state = ImportState(rawValue:text(10)) else { throw BridgeError("导入记录格式不正确，已停止。") }
            result.append(ImportRecord(id:sqlite3_column_int64(s,0),identity:text(1),revision:text(2),path:text(3),folderID:folder,digest:text(5),importName:text(6),captureDate:Date(timeIntervalSince1970:sqlite3_column_double(s,7)),dateSource:text(8),discovered:Date(timeIntervalSince1970:sqlite3_column_double(s,9)),state:state,assetID:sqlite3_column_type(s,11)==SQLITE_NULL ? nil : text(11),message:text(12),attempts:Int(sqlite3_column_int(s,13))))
        }
        return result
    }
    public func counts() throws -> [ImportState: Int] {
        lock.lock(); defer { lock.unlock() }
        let s = try statement("SELECT state,count(*) FROM receipts GROUP BY state"); defer { sqlite3_finalize(s) }
        var result: [ImportState:Int] = [:]
        while true {
            let step = sqlite3_step(s)
            if step == SQLITE_DONE { break }
            guard step == SQLITE_ROW else { throw failure() }
            if let p = sqlite3_column_text(s,0), let state = ImportState(rawValue:String(cString:p)) { result[state] = Int(sqlite3_column_int(s,1)) }
        }
        return result
    }
}
