import Foundation
import GRDB

/// Item 数据访问层
final class ItemRepository: @unchecked Sendable {
    /// 仅用于测试注入；正式运行时每次访问都从 DatabaseManager 取当前连接，
    /// 这样切换数据目录后不会继续使用旧目录的数据库。
    private let injectedDB: DatabaseQueue?
    private var db: DatabaseQueue { injectedDB ?? DatabaseManager.shared.db }

    init(db: DatabaseQueue? = nil) {
        self.injectedDB = db
    }

    // MARK: - CRUD

    /// 插入新内容
    func insert(_ item: Item) throws {
        try db.write { db in
            try insertRecord(item, db: db)
        }
    }

    private func insertRecord(_ item: Item, db: Database) throws {
        // 获取当前 last_insert_rowid 用于 FTS

        try db.execute(
            sql: """
            INSERT INTO items (id, title, body, original_url, platform, platform_content_id,
                normalized_url, author, author_id, publish_date, import_date, modify_date,
                content_status, archive_status, media_status, cover_asset_id, folder_id,
                remark, is_starred, version, deleted_at, custom_platform_id)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """,
            arguments: [
                item.id.uuidString, item.title, item.body, item.originalURL,
                item.platform.rawValue, item.platformContentID, item.normalizedURL,
                item.author, item.authorID,
                item.publishDate?.timeIntervalSince1970,
                item.importDate.timeIntervalSince1970,
                item.modifyDate.timeIntervalSince1970,
                item.contentStatus.rawValue, item.archiveStatus.rawValue,
                item.mediaStatus.rawValue,
                item.coverAssetID?.uuidString, item.folderID?.uuidString,
                item.remark, item.isStarred, item.version,
                item.deletedAt?.timeIntervalSince1970,
                item.customPlatformID?.uuidString
            ]
        )

        // 使用显式 rowid 查询来同步 FTS 索引
        if let rowid = try? Int.fetchOne(
            db,
            sql: "SELECT rowid FROM items WHERE id=?",
            arguments: [item.id.uuidString]
        ) {
            try? db.execute(
                sql: "INSERT INTO items_fts (rowid, title, body) VALUES (?, ?, ?)",
                arguments: [rowid, item.title ?? "", item.body ?? ""]
            )
        }
    }

    /// 更新内容
    func update(_ item: Item) throws {
        try db.write { db in
            try db.execute(
                sql: """
                UPDATE items SET title=?, body=?, original_url=?, platform=?,
                    platform_content_id=?, normalized_url=?, author=?, author_id=?,
                    publish_date=?, import_date=?, modify_date=?, content_status=?,
                    archive_status=?, media_status=?, cover_asset_id=?, folder_id=?,
                    remark=?, is_starred=?, version=?, deleted_at=?,
                    custom_platform_id=?
                WHERE id=?
                """,
                arguments: [
                    item.title, item.body, item.originalURL, item.platform.rawValue,
                    item.platformContentID, item.normalizedURL, item.author, item.authorID,
                    item.publishDate?.timeIntervalSince1970,
                    item.importDate.timeIntervalSince1970,
                    item.modifyDate.timeIntervalSince1970,
                    item.contentStatus.rawValue, item.archiveStatus.rawValue,
                    item.mediaStatus.rawValue,
                    item.coverAssetID?.uuidString, item.folderID?.uuidString,
                    item.remark, item.isStarred, item.version,
                    item.deletedAt?.timeIntervalSince1970,
                    item.customPlatformID?.uuidString,
                    item.id.uuidString
                ]
            )

            // 更新 FTS 索引
            guard let rowid = try Int.fetchOne(
                db,
                sql: "SELECT rowid FROM items WHERE id=?",
                arguments: [item.id.uuidString]
            ) else { return }

            // 先删除旧 FTS 记录，再插入新记录
            try? db.execute(
                sql: "DELETE FROM items_fts WHERE rowid=?",
                arguments: [rowid]
            )
            try? db.execute(
                sql: "INSERT INTO items_fts (rowid, title, body) VALUES (?, ?, ?)",
                arguments: [rowid, item.title ?? "", item.body ?? ""]
            )
        }
    }

    /// 根据ID查找
    func find(id: UUID) throws -> Item? {
        try db.read { db in
            try fetchOne(db, sql: "SELECT * FROM items WHERE id=?", arguments: [id.uuidString])
        }
    }

    /// 根据平台和内容ID查找（用于去重；自定义平台入库后 platform 为 custom，需要一起匹配）
    func findByPlatformContentID(platform: Platform, contentID: String) throws -> Item? {
        try db.read { db in
            try fetchOne(
                db,
                sql: "SELECT * FROM items WHERE platform_content_id=? AND (platform=? OR platform='custom') AND deleted_at IS NULL",
                arguments: [contentID, platform.rawValue]
            )
        }
    }

    /// 旧数据兜底去重：早期入库的抖音记录没有 platform_content_id，按标题+作者匹配
    func findDouyinByTitleAuthor(title: String, author: String?) throws -> Item? {
        guard !title.isEmpty else { return nil }
        return try db.read { db in
            try fetchOne(
                db,
                sql: "SELECT * FROM items WHERE deleted_at IS NULL AND title=? AND ifnull(author,'')=? AND original_url LIKE '%douyin%' ORDER BY import_date DESC LIMIT 1",
                arguments: [title, author ?? ""]
            )
        }
    }

    /// 根据标准化链接查找（用于去重）
    func findByNormalizedURL(_ url: String) throws -> Item? {
        try db.read { db in
            try fetchOne(
                db,
                sql: "SELECT * FROM items WHERE normalized_url=? AND deleted_at IS NULL",
                arguments: [url]
            )
        }
    }

    /// 查询所有未删除的内容
    func fetchAll(platform: Platform? = nil, archiveStatus: ArchiveStatus? = nil,
                  folderID: UUID? = nil, limit: Int? = nil, offset: Int = 0) throws -> [Item] {
        try db.read { db in
            var sql = "SELECT * FROM items WHERE deleted_at IS NULL"
            var args: [DatabaseValueConvertible] = []

            if let platform = platform {
                sql += " AND platform=?"
                args.append(platform.rawValue)
            }
            if let status = archiveStatus {
                sql += " AND archive_status=?"
                args.append(status.rawValue)
            }
            if let folderID = folderID {
                sql += " AND folder_id=?"
                args.append(folderID.uuidString)
            }

            sql += " ORDER BY import_date DESC, id DESC"

            if let limit = limit {
                sql += " LIMIT ? OFFSET ?"
                args.append(limit)
                args.append(offset)
            }

            return try fetchAll(db, sql: sql, arguments: StatementArguments(args))
        }
    }

    /// 获取最近7天导入的内容
    func fetchRecent() throws -> [Item] {
        let sevenDaysAgo = Calendar.current.date(byAdding: .day, value: -7, to: Date()) ?? Date()
        return try db.read { db in
            try fetchAll(
                db,
                sql: "SELECT * FROM items WHERE deleted_at IS NULL AND import_date >= ? ORDER BY import_date DESC",
                arguments: [sevenDaysAgo.timeIntervalSince1970]
            )
        }
    }

    /// 软删除
    func softDelete(id: UUID) throws {
        try db.write { db in
            try db.execute(
                sql: "UPDATE items SET deleted_at=?, content_status='trashed' WHERE id=?",
                arguments: [Date().timeIntervalSince1970, id.uuidString]
            )
        }
    }

    /// 恢复
    func restore(id: UUID) throws {
        try db.write { db in
            try db.execute(
                sql: "UPDATE items SET deleted_at=NULL, content_status='normal' WHERE id=?",
                arguments: [id.uuidString]
            )
        }
    }

    /// 彻底删除（同时清理 FTS 索引与媒体记录）
    func permanentDelete(id: UUID) throws {
        try db.write { db in
            if let rowid = try Int.fetchOne(db, sql: "SELECT rowid FROM items WHERE id=?", arguments: [id.uuidString]) {
                try db.execute(sql: "DELETE FROM items_fts WHERE rowid=?", arguments: [rowid])
            }
            try db.execute(sql: "DELETE FROM media_assets WHERE item_id=?", arguments: [id.uuidString])
            try db.execute(sql: "DELETE FROM items WHERE id=?", arguments: [id.uuidString])
        }
    }

    /// 获取回收站内容
    func fetchTrashed() throws -> [Item] {
        try db.read { db in
            try fetchAll(
                db,
                sql: "SELECT * FROM items WHERE deleted_at IS NOT NULL ORDER BY deleted_at DESC"
            )
        }
    }

    /// 按自定义平台ID查询内容（无分页限制）
    func fetchByCustomPlatformID(_ platformID: UUID) throws -> [Item] {
        try db.read { db in
            try fetchAll(
                db,
                sql: "SELECT * FROM items WHERE custom_platform_id=? AND deleted_at IS NULL ORDER BY import_date DESC",
                arguments: [platformID.uuidString]
            )
        }
    }

    /// 查询未分类内容（platform=.custom 且 customPlatformID 为 nil）
    func fetchUncategorizedItems() throws -> [Item] {
        try db.read { db in
            try fetchAll(
                db,
                sql: "SELECT * FROM items WHERE platform=? AND custom_platform_id IS NULL AND deleted_at IS NULL ORDER BY import_date DESC",
                arguments: [Platform.custom.rawValue]
            )
        }
    }

    /// 统计数量
    func count(platform: Platform? = nil, archiveStatus: ArchiveStatus? = nil) throws -> Int {
        try db.read { db in
            var sql = "SELECT COUNT(*) FROM items WHERE deleted_at IS NULL"
            var args: [DatabaseValueConvertible] = []

            if let platform = platform {
                sql += " AND platform=?"
                args.append(platform.rawValue)
            }
            if let status = archiveStatus {
                sql += " AND archive_status=?"
                args.append(status.rawValue)
            }

            return try Int.fetchOne(db, sql: sql, arguments: StatementArguments(args)) ?? 0
        }
    }

    // MARK: - 分页查询

    /// 按自定义平台ID分页查询
    func fetchPageByCustomPlatformID(_ platformID: UUID, limit: Int, offset: Int) throws -> [Item] {
        try db.read { db in
            try fetchAll(
                db,
                sql: "SELECT * FROM items WHERE custom_platform_id=? AND deleted_at IS NULL ORDER BY import_date DESC, id DESC LIMIT ? OFFSET ?",
                arguments: [platformID.uuidString, limit, offset]
            )
        }
    }

    /// 按系统平台分页查询
    func fetchPage(platform: Platform, limit: Int, offset: Int) throws -> [Item] {
        try db.read { db in
            try fetchAll(
                db,
                sql: "SELECT * FROM items WHERE platform=? AND deleted_at IS NULL ORDER BY import_date DESC, id DESC LIMIT ? OFFSET ?",
                arguments: [platform.rawValue, limit, offset]
            )
        }
    }

    /// 统计指定自定义平台的条目数
    func countByCustomPlatform(_ platformID: UUID) throws -> Int {
        try db.read { db in
            try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM items WHERE custom_platform_id=? AND deleted_at IS NULL",
                arguments: [platformID.uuidString]
            ) ?? 0
        }
    }

    // MARK: - Private

    private func fetchOne(_ db: Database, sql: String, arguments: StatementArguments) throws -> Item? {
        guard let row = try Row.fetchOne(db, sql: sql, arguments: arguments) else { return nil }
        return try rowToItem(row)
    }

private func fetchAll(_ db: Database, sql: String, arguments: StatementArguments = StatementArguments()) throws -> [Item] {
        let rows = try Row.fetchAll(db, sql: sql, arguments: arguments)
        return try rows.map { try rowToItem($0) }
    }

    private func rowToItem(_ row: Row) throws -> Item {
        Item(
            id: UUID(uuidString: row["id"])!,
            title: row["title"],
            body: row["body"],
            originalURL: row["original_url"],
            platform: Platform(rawValue: row["platform"])!,
            platformContentID: row["platform_content_id"],
            normalizedURL: row["normalized_url"],
            author: row["author"],
            authorID: row["author_id"],
            publishDate: (row["publish_date"] as Double?).flatMap { Date(timeIntervalSince1970: $0) },
            importDate: Date(timeIntervalSince1970: row["import_date"]),
            contentStatus: ContentStatus(rawValue: row["content_status"])!,
            archiveStatus: ArchiveStatus(rawValue: row["archive_status"])!,
            mediaStatus: MediaStatus(rawValue: row["media_status"])!,
            coverAssetID: (row["cover_asset_id"] as String?).flatMap(UUID.init),
            folderID: (row["folder_id"] as String?).flatMap(UUID.init),
            remark: row["remark"],
            isStarred: row["is_starred"],
            version: row["version"],
            deletedAt: (row["deleted_at"] as Double?).flatMap { Date(timeIntervalSince1970: $0) },
            customPlatformID: (row["custom_platform_id"] as String?).flatMap(UUID.init)
        )
    }
}
