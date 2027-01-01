import SwiftUI
import SQLite3

struct SettingsView: View {
    @Environment(AppState.self) private var appState
    @State private var totalItems = 0
    @State private var dbSize: String = "计算中..."
    @State private var currentPath: String = DataDirectory.currentPath
    @State private var showResetConfirm = false
    @State private var defaultDirectoryItemCount = 0
    @State private var pendingDirectoryURL: URL?
    @State private var pendingDirectoryItemCount = 0
    @State private var showExistingDataAlert = false
    @State private var updateChecker = UpdateChecker.shared
    
    @State private var isBackingUp = false
    @State private var isRestoring = false
    @State private var showRestoreConfirm = false
    @State private var showRestoreComplete = false
    @State private var backupStatus: String?
    @State private var totalStorage: String = "计算中..."
    @State private var mediaSize: String = "计算中..." 
    @State private var restoreMetadata: BackupMetadata?
    @State private var selectedBackupURL: URL?
    @State private var selectedBrowserID: String = BrowserDetector.shared.getSelectedBrowserBundleIdentifier()
    @State private var showInstallConfirm = false
    @State private var showHelp = false
    @State private var pendingInstallDmgPath: URL?
    @State private var pendingInstallVersion: String = "" 
    
    var body: some View {
        Form {
            storageSection
            backupSection
            browserSection
            aboutSection
            disclaimerSection
        }
        .formStyle(.grouped)
        .navigationTitle("设置")
        .onAppear {
            loadStats()
            updateChecker.checkForDownloadedUpdate()
            if case .downloaded(let path, let ver) = updateChecker.status {
                pendingInstallDmgPath = path
                pendingInstallVersion = ver
                showInstallConfirm = true
            }
        }
        .onDisappear { updateChecker.status = .idle; updateChecker.isChecking = false }
        .sheet(isPresented: $showHelp) {
            HelpView()
        }
        .alert("恢复默认目录", isPresented: $showResetConfirm) {
            Button("取消", role: .cancel) {}
            Button("恢复") { applyResetToDefault() }
        } message: {
            if defaultDirectoryItemCount > 0 {
                Text("默认目录中已存在数据库（\(defaultDirectoryItemCount) 条内容），恢复后将使用默认目录中的数据。自定义目录中的数据不会被删除。")
            } else {
                Text("将恢复到默认的 Application Support 目录。自定义目录中的数据不会被删除。")
            }
        }
        .alert("目标目录已有数据", isPresented: $showExistingDataAlert) {
            Button("取消", role: .cancel) { pendingDirectoryURL = nil }
            Button("继续切换") {
                if let url = pendingDirectoryURL { applyDirectorySwitch(to: url) }
                pendingDirectoryURL = nil
            }
        } message: {
            Text("该目录中已存在数据库（\(pendingDirectoryItemCount) 条内容）。\n\n切换后将使用该目录中的数据；当前目录的数据不会被删除。")
        }
        .alert("确认还原", isPresented: $showRestoreConfirm) {
            Button("取消", role: .cancel) { showRestoreConfirm = false }
            Button("还原", role: .destructive) { performRestore() }
        } message: {
            Text("还原将合并备份数据到当前数据中（不会覆盖已有内容）。\n\n还原后需要重新启动应用。")
        }
        .alert("还原完成", isPresented: $showRestoreComplete) {
            Button("确定") {}
        } message: {
            Text("数据已还原成功。请重新启动应用以加载新数据。")
        }
    }
    
    // MARK: - Storage
    
    private var storageSection: some View {
        Section("存储管理") {
            HStack { Text("总内容数"); Spacer(); Text("\(totalItems) 条").foregroundStyle(.secondary) }
            HStack { Text("数据库大小"); Spacer(); Text(dbSize).foregroundStyle(.secondary) }
            HStack { Text("媒体文件"); Spacer(); Text(mediaSize).foregroundStyle(.secondary) }
            HStack { Text("总存储空间"); Spacer(); Text(totalStorage).foregroundStyle(.secondary).fontWeight(.medium) }
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text("数据目录")
                    Spacer()
                    if DataDirectory.isCustom { Text("自定义").font(.caption).foregroundStyle(.orange) }
                }
                Text(currentPath).font(.caption).foregroundStyle(.secondary).textSelection(.enabled).lineLimit(2)
                HStack(spacing: 8) {
                    Button { chooseDirectory() } label: { Label("修改目录", systemImage: "folder") }
                        .buttonStyle(.bordered).controlSize(.small)
                    Button { openCurrentDirectory() } label: { Label("打开目录", systemImage: "folder") }
                        .buttonStyle(.bordered).controlSize(.small)
                    if DataDirectory.isCustom {
                        Button {
                            let defaultDB = DataDirectory.defaultBase.appendingPathComponent("archiver.db")
                            defaultDirectoryItemCount = FileManager.default.fileExists(atPath: defaultDB.path)
                                ? existingItemCount(at: defaultDB) : 0
                            showResetConfirm = true
                        } label: { Label("恢复默认", systemImage: "arrow.counterclockwise") }
                            .buttonStyle(.bordered).controlSize(.small)
                    }
                }
            }
        }
    }
    
    // MARK: - Backup
    
    private var backupSection: some View {
        Section("备份与还原") {
            VStack(alignment: .leading, spacing: 8) {
                HStack { Label("备份数据", systemImage: "externaldrive.badge.checkmark"); Spacer(); if isBackingUp { ProgressView().scaleEffect(0.6) } }
                Text("将数据库、媒体文件和平台 Logo 打包为 zip 文件").font(.caption).foregroundStyle(.secondary)
                Button { performBackup() } label: { Label("导出备份", systemImage: "square.and.arrow.up") }
                    .buttonStyle(.bordered).controlSize(.small).disabled(isBackingUp || isRestoring)
                if let s = backupStatus { Text(s).font(.caption).foregroundStyle(.green) }
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack { Label("还原数据", systemImage: "externaldrive.badge.xmark"); Spacer(); if isRestoring { ProgressView().scaleEffect(0.6) } }
                Text("从备份 zip 文件还原数据，将合并新增到当前数据中").font(.caption).foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    Button { chooseBackupFile() } label: { Label("选择备份文件", systemImage: "doc.badge.plus") }
                        .buttonStyle(.bordered).controlSize(.small).disabled(isBackingUp || isRestoring)
                    if selectedBackupURL != nil {
                        Button { showRestoreConfirm = true } label: { Label("开始还原", systemImage: "arrow.counterclockwise") }
                            .buttonStyle(.borderedProminent).controlSize(.small).tint(.orange).disabled(isBackingUp || isRestoring)
                    }
                }
                if let meta = restoreMetadata {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("备份信息").font(.caption).fontWeight(.medium)
                        Text("版本: \(meta.version)").font(.caption2).foregroundStyle(.secondary)
                        Text("时间: \(meta.backupDate)").font(.caption2).foregroundStyle(.secondary)
                        HStack(spacing: 8) {
                            Label("数据库", systemImage: meta.hasDatabase ? "checkmark.circle.fill" : "xmark.circle").font(.caption2).foregroundStyle(meta.hasDatabase ? .green : .red)
                            Label("媒体", systemImage: meta.hasMedia ? "checkmark.circle.fill" : "xmark.circle").font(.caption2).foregroundStyle(meta.hasMedia ? .green : .red)
                            Label("Logo", systemImage: meta.hasLogos ? "checkmark.circle.fill" : "xmark.circle").font(.caption2).foregroundStyle(meta.hasLogos ? .green : .red)
                        }
                    }
                }
            }
        }
    }
    
    // MARK: - Browser Settings
    
    private var browserSection: some View {
        Section("浏览器设置") {
            VStack(alignment: .leading, spacing: 8) {
                HStack { 
                    Label("默认浏览器", systemImage: "globe"); 
                    Spacer()
                    Picker("", selection: $selectedBrowserID) {
                        Text("系统默认").tag("")
                        ForEach(BrowserDetector.shared.getAvailableBrowsers()) { browser in
                            HStack(spacing: 8) {
                                if let icon = browser.icon {
                                    Image(nsImage: icon)
                                        .resizable()
                                        .frame(width: 16, height: 16)
                                }
                                Text("\(browser.name) (\(browser.version))")
                            }
                            .tag(browser.bundleIdentifier)
                        }
                    }
                    .pickerStyle(.menu)
                    .frame(width: 250)
                    .onChange(of: selectedBrowserID) { _, newValue in
                        BrowserDetector.shared.setSelectedBrowser(newValue)
                    }
                }
            }
            Text("选择用于打开内容原始链接的浏览器").font(.caption).foregroundStyle(.secondary)
        }
    }
    
    // MARK: - About (含更新)
    
    private var aboutSection: some View {
        Section("关于") {
            HStack { Text("版本"); Spacer(); Text(appVersion).foregroundStyle(.secondary) }
            HStack { Text("应用名称"); Spacer(); Text("拾屿 (Archiver)").foregroundStyle(.secondary) }
            HStack { Text("作者"); Spacer(); Text("LinKin").foregroundStyle(.secondary) }
            
            HStack(spacing: 8) {
                Label("检查更新", systemImage: "arrow.triangle.2.circlepath")
                Spacer()
                switch updateChecker.status {
                    case .checking:
                        ProgressView().scaleEffect(0.6)
                    case .updateAvailable(let version, _):
                        Button { startDownload(version: version) } label: {
                            Label("v\(version) · 下载更新", systemImage: "arrow.clockwise")
                        }
                    case .downloading(let progress):
                        VStack(alignment: .trailing, spacing: 4) {
                            ProgressView(value: progress)
                                .frame(width: 120)
                            Text("\(Int(progress * 100))%")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    case .downloaded(_, let version):
                        HStack(spacing: 8) {
                            Button { showInstallConfirm = true } label: {
                                Label("安装", systemImage: "arrow.down.circle")
                            }
                            Button { resetUpdateStatus() } label: {
                                Text("稍后")
                            }
                            .foregroundStyle(.secondary)
                        }
                    case .upToDate:
                        Button { resetUpdateStatus() } label: {
                            Label("已是最新", systemImage: "arrow.clockwise")
                        }
                    case .error:
                        Button { resetUpdateStatus() } label: {
                            Label("检查失败", systemImage: "arrow.clockwise")
                        }
                        .foregroundStyle(.red)
                    default:
                        Button { startCheckForUpdates() } label: {
                            Label("检查", systemImage: "arrow.clockwise")
                        }
                }
            }
            
            HStack(spacing: 8) {
                Button {
                    showHelp = true
                } label: {
                    Label("使用帮助", systemImage: "questionmark.circle")
                }
                Link(destination: URL(string: "https://github.com/V-Linkin/Archiver")!) {
                    Label("GitHub", systemImage: "link")
                }
            }
        }
        .alert("安装新版本", isPresented: $showInstallConfirm) {
            Button("安装") { performInstall() }
            Button("取消", role: .cancel) { }
        } message: {
            Text("新版本 v\(pendingInstallVersion) 将替换当前版本并重启应用。")
        }
    }
    
    // MARK: - Disclaimer
    
    private var disclaimerSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                Label("免责声明", systemImage: "exclamationmark.shield")
                    .font(.headline)
                Text("本应用仅供个人学习和研究使用。保存的内容版权归原作者或平台所有，请遵守各平台的服务条款和相关法律法规。请勿将保存的内容用于商业用途或未经授权的重新分发。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
    
    // MARK: - Actions
    
    private func resetUpdateStatus() {
        updateChecker.status = .idle
    }
    
    private func startCheckForUpdates() {
        Task { await updateChecker.checkForUpdates() }
    }
    
    private func startDownload(version: String) {
        guard let dmgURL = updateChecker.dmgDownloadURL(version: version) else {
            updateChecker.status = .error("下载地址无效")
            return
        }
        Task {
            await updateChecker.downloadUpdate(version: version, dmgURL: dmgURL)
            if case .downloaded(let path, let ver) = updateChecker.status {
                pendingInstallDmgPath = path
                pendingInstallVersion = ver
            }
        }
    }
    
    private func performInstall() {
        guard let dmgPath = pendingInstallDmgPath else { return }
        updateChecker.installUpdate(dmgPath: dmgPath)
    }
    
    private func performBackup() {
        let panel = NSSavePanel()
        panel.title = "导出备份"
        panel.nameFieldStringValue = "Archiver备份_\(formatDate(Date())).zip"
        panel.allowedContentTypes = [.zip]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        
        isBackingUp = true
        backupStatus = nil
        Task {
            do {
                let zipPath = try await BackupService.shared.backup(to: url.deletingLastPathComponent())
                if zipPath != url {
                    try? FileManager.default.removeItem(at: url)
                    try FileManager.default.moveItem(at: zipPath, to: url)
                }
                await MainActor.run {
                    isBackingUp = false
                    backupStatus = "备份成功: \(url.lastPathComponent)"
                    appState.showToast("备份已完成")
                }
            } catch {
                await MainActor.run {
                    isBackingUp = false
                    appState.showToast("备份失败: \(error.localizedDescription)")
                }
            }
        }
    }
    
    private func chooseBackupFile() {
        let panel = NSOpenPanel()
        panel.title = "选择备份文件"
        panel.allowedContentTypes = [.zip]
        panel.allowsMultipleSelection = false
        panel.canChooseFiles = true
        guard panel.runModal() == .OK, let url = panel.urls.first else { return }
        selectedBackupURL = url
        restoreMetadata = nil
        Task {
            let meta = await BackupService.shared.readBackupMetadata(from: url)
            await MainActor.run { restoreMetadata = meta }
        }
    }
    
    private func performRestore() {
        guard let backupURL = selectedBackupURL else { return }
        isRestoring = true
        Task {
            do {
                try await BackupService.shared.restore(from: backupURL)
                await MainActor.run {
                    isRestoring = false
                    showRestoreComplete = true
                    loadStats()
                }
            } catch {
                await MainActor.run {
                    isRestoring = false
                    appState.showToast("还原失败: \(error.localizedDescription)")
                }
            }
        }
    }
    
    // MARK: - Helpers
    
    private var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
    }
    
    private func loadStats() {
        totalItems = (try? appState.itemRepo.count()) ?? 0
        currentPath = DataDirectory.currentPath
        
        // 数据库大小
        let dbPath = DataDirectory.database.path
        let dbSizeBytes: Int64
        if let attrs = try? FileManager.default.attributesOfItem(atPath: dbPath),
           let size = attrs[.size] as? Int64 {
            dbSizeBytes = size
            dbSize = ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
        } else {
            dbSizeBytes = 0
            dbSize = "未知"
        }
        
        // 媒体文件大小
        let mediaDir = DataDirectory.media
        var mediaTotal: Int64 = 0
        if let enumerator = FileManager.default.enumerator(at: mediaDir, includingPropertiesForKeys: [.fileSizeKey]) {
            for case let fileURL as URL in enumerator {
                if let fileSize = try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                    mediaTotal += Int64(fileSize)
                }
            }
        }
        mediaSize = ByteCountFormatter.string(fromByteCount: mediaTotal, countStyle: .file)
        
        // 总存储
        let total = dbSizeBytes + mediaTotal
        totalStorage = ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
    }
    
    private func openCurrentDirectory() {
        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: DataDirectory.base.path)
    }

    private func chooseDirectory() {
        let panel = NSOpenPanel()
        panel.title = "选择数据存储目录"
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        if let u = URL(string: "file://" + currentPath) { panel.directoryURL = u }
        guard panel.runModal() == .OK, let url = panel.urls.first else { return }

        let target = url.standardizedFileURL
        guard target.path != DataDirectory.base.standardizedFileURL.path else {
            appState.showToast("当前已在使用该目录")
            return
        }

        // 目标目录已有数据库时先提示，避免悄悄换成另一份旧数据
        let targetDB = target.appendingPathComponent("archiver.db")
        if FileManager.default.fileExists(atPath: targetDB.path) {
            pendingDirectoryURL = target
            pendingDirectoryItemCount = existingItemCount(at: targetDB)
            showExistingDataAlert = true
            return
        }

        applyDirectorySwitch(to: target)
    }

    /// 切换数据目录：关闭旧连接 → 复制缺失数据 → 更新路径 → 重连新库 → 刷新界面。
    /// 数据库连接必须跟着切换，否则数据库仍写旧目录、媒体却写新目录，重启后内容会“消失”。
    private func applyDirectorySwitch(to newBase: URL) {
        let oldBase = DataDirectory.base
        guard oldBase.standardizedFileURL.path != newBase.standardizedFileURL.path else { return }

        // 先关闭数据库连接，确保数据库文件完整落盘后再搬移
        DatabaseManager.shared.close()

        // 移动数据库、媒体文件和平台 Logo 到新目录（旧目录不再保留一份副本）
        moveDataIfNeeded(from: oldBase.appendingPathComponent("archiver.db"),
                         to: newBase.appendingPathComponent("archiver.db"))
        moveDataIfNeeded(from: oldBase.appendingPathComponent("media"),
                         to: newBase.appendingPathComponent("media"))
        moveDataIfNeeded(from: oldBase.appendingPathComponent("platform_logos"),
                         to: newBase.appendingPathComponent("platform_logos"))

        DataDirectory.setCustom(newBase.path)
        // 丢弃旧目录的数据库连接，按新目录重新打开
        DatabaseManager.shared.reload()
        appState.dataDirectoryDidChange()
        currentPath = DataDirectory.currentPath
        loadStats()
        appState.showToast("数据目录已切换到 \(newBase.lastPathComponent)")
    }

    /// 恢复默认数据目录：同样需要关闭旧连接、必要时补齐数据并重连新库。
    private func applyResetToDefault() {
        let oldBase = DataDirectory.base
        DatabaseManager.shared.close()
        DataDirectory.resetToDefault()
        let newBase = DataDirectory.base

        if oldBase.standardizedFileURL.path != newBase.standardizedFileURL.path {
            moveDataIfNeeded(from: oldBase.appendingPathComponent("archiver.db"),
                             to: newBase.appendingPathComponent("archiver.db"))
            moveDataIfNeeded(from: oldBase.appendingPathComponent("media"),
                             to: newBase.appendingPathComponent("media"))
            moveDataIfNeeded(from: oldBase.appendingPathComponent("platform_logos"),
                             to: newBase.appendingPathComponent("platform_logos"))
        }

        DatabaseManager.shared.reload()
        appState.dataDirectoryDidChange()
        currentPath = DataDirectory.currentPath
        loadStats()
        appState.showToast("已恢复默认数据目录")
    }

    /// 把旧目录的数据搬到新目录：目标已存在则不覆盖；移动失败（如跨卷异常）时退回“复制成功后删除源”
    private func moveDataIfNeeded(from old: URL, to new: URL) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: old.path), !fm.fileExists(atPath: new.path) else { return }
        do {
            try fm.createDirectory(at: new.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.moveItem(at: old, to: new)
        } catch {
            if (try? fm.copyItem(at: old, to: new)) != nil {
                try? fm.removeItem(at: old)
            }
        }
    }

    /// 只读统计某个数据库文件中的内容条数（用于切换目录前的提示）
    private func existingItemCount(at dbURL: URL) -> Int {
        var db: OpaquePointer?
        guard sqlite3_open_v2(dbURL.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            sqlite3_close(db)
            return 0
        }
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM items", -1, &stmt, nil) == SQLITE_OK else { return 0 }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else { return 0 }
        return Int(sqlite3_column_int64(stmt, 0))
    }
    
    private func formatDate(_ date: Date) -> String {
        let f = DateFormatter(); f.dateFormat = "yyyyMMdd_HHmm"; return f.string(from: date)
    }
}
