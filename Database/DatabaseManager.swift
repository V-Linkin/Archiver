import Foundation
import GRDB
import os.log

final class DatabaseManager: @unchecked Sendable {
    static let shared = DatabaseManager()

    private let lock = NSLock()
    private var _db: DatabaseQueue?

    private init() {}

    /// 当前数据目录对应的数据库连接。
    /// 数据目录切换后会按新目录重新打开，因此不要在 Repository 里长期缓存它。
    var db: DatabaseQueue {
        lock.lock()
        defer { lock.unlock() }
        if let db = _db { return db }
        let queue = Self.openQueue()
        _db = queue
        return queue
    }

    /// 关闭当前数据库连接（先 checkpoint 再关闭，保证主库文件完整），
    /// 下次访问 `db` 时会按 DataDirectory 当前指向的目录重新打开。
    func close() {
        lock.lock()
        defer { lock.unlock() }
        try? _db?.close()
        _db = nil
    }

    /// 数据目录已切换后调用：丢弃旧连接，按新目录重新打开并执行迁移。
    func reload() {
        close()
        _ = db
    }

    private static func openQueue() -> DatabaseQueue {
        _ = DataDirectory.base
        let dbPath = DataDirectory.database.path
        let logger = Logger(subsystem: "com.archiver.app", category: "Database")
        logger.info("数据库路径: \(dbPath)")

        do {
            let queue = try DatabaseQueue(path: dbPath)
            logger.info("数据库队列创建成功")
            try migrate(queue)
            logger.info("数据库迁移成功")
            return queue
        } catch {
            logger.error("数据库初始化/迁移失败: \(error.localizedDescription)")
            fatalError("数据库初始化失败: \(error)")
        }
    }

    // MARK: - SQL File Loading

    private static func loadSQL(named name: String) throws -> String {
        guard let url = Bundle.main.url(forResource: name, withExtension: "sql", subdirectory: "db/migrations") else {
            fatalError("无法找到 SQL 文件: \(name).sql (db/migrations/)")
        }
        do {
            let content = try String(contentsOf: url, encoding: .utf8)
            return content
        } catch {
            fatalError("读取 SQL 文件失败: \(name).sql — \(error.localizedDescription)")
        }
    }

    // MARK: - Migration

    private static func migrate(_ db: DatabaseQueue) throws {
        var migrator = DatabaseMigrator()

        migrator.registerMigration("v1_createTables") { db in
            let sql = try loadSQL(named: "v1_create_tables")
            try db.execute(sql: sql)
        }

        migrator.registerMigration("v2_fts") { db in
            let sql = try loadSQL(named: "v2_fts")
            try db.execute(sql: sql)
        }

        // v3 和 v4 已经在 v1 中包含，跳过
        // 使用 migrator.registerMigrationWithDeferredMigration 会导致问题
        // 所以我们用 try? 来执行 ALTER TABLE（如果已存在会失败但不影响）

        try migrator.migrate(db)

        // 确保 custom_platform_id 列存在
        try? db.write { db in
            try db.execute(sql: "ALTER TABLE items ADD COLUMN custom_platform_id TEXT")
        }
        try? db.write { db in
            try db.execute(sql: "ALTER TABLE folders ADD COLUMN custom_platform_id TEXT")
        }

        // 确保自定义平台表存在（切换到一个全新的数据目录时也要有）
        try? db.write { db in
            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS custom_platforms (
                    id TEXT PRIMARY KEY,
                    name TEXT NOT NULL,
                    logo_path TEXT,
                    created_at REAL NOT NULL,
                    sort_order INTEGER NOT NULL DEFAULT 0
                )
            """)
        }
    }
}
