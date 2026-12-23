import Foundation

/// MariaDB'yi öbür paketlerden ayıran şey VERİ: yeni sürüm eski veri klasörünün üstünde açılır,
/// geri dönüşü yoktur ve sistem tablolarını kendisi uyarlamaz. Sıra bu yüzden sabittir:
/// yedekle → yükselt → yeniden başlat → `mariadb-upgrade` → veritabanlarını say.
extension BrewUpdatesManager {

    struct MariaDBBackup {
        let folder: String
        let databases: [String]
    }

    private struct Unusable: Error { let reason: String }

    /// Homebrew'un `mariadb` paketinden çalışan sunucu. 3306'da başka biri de yanıt verebilir
    /// (Docker, `mariadb@11.8`): onu yedekleyip paketi yükseltmek, yedeksiz yükseltmek olurdu.
    private static func server() async -> Result<MySQLClient, Unusable> {
        switch await MySQLClient.connect() {
        case .failure(.refused(let reason)): return .failure(Unusable(reason: reason))
        case .failure(.clientMissing):       return .failure(Unusable(reason: "\(Shell.brewPrefix)/opt/mariadb/bin/mariadb"))
        case .success(let client):
            let base = (await client.column("SELECT @@basedir")?.first ?? "?") + "/"
            guard base.contains("/opt/mariadb/") || base.contains("/Cellar/mariadb/") else {
                return .failure(Unusable(reason: String(format: Localizer.shared.t("brewup.otherServer"),
                                                        client.serverVersion, String(base.dropLast()))))
            }
            return .success(client)
        }
    }

    /// Yedek almayı engelleyen durum; bağlanılabiliyorsa `nil`.
    static func mariaDBProblem() async -> String? {
        if case .failure(let problem) = await server() { return problem.reason }
        return nil
    }

    /// Yanıt veren sunucu kurulu sürüm mü? (`brew upgrade` çalışan süreci değiştirmez.)
    static func mariaDBRuns(_ keg: PathConfig.Keg) async -> Bool {
        guard case .success(let client) = await server() else { return false }
        return runs(client, keg)
    }

    /// Her veritabanını ayrı bir `.sql` dosyasına, kullanıcıları da `_users.sql`e döker. Biri bile
    /// alınamazsa `nil` döner ve çağıran HİÇBİR ŞEYE dokunmaz.
    func backUpMariaDB(window: ServiceManager) async -> MariaDBBackup? {
        let text = Localizer.shared
        func fail(_ what: String, _ reason: String) -> MariaDBBackup? {
            window.note("❌ " + String(format: text.t("brewup.run.backupFailed"), what, reason))
            return nil
        }
        let client: MySQLClient
        switch await Self.server() {
        case .success(let found):   client = found
        case .failure(let problem): return fail("MariaDB", problem.reason)
        }
        guard let databases = await client.databases() else { return fail("MariaDB", client.serverVersion) }

        // Döküm metindir, ikili veride asıl boyutu aşabilir. Yarıda dolan bir disk hem yedeği
        // hem çalışan sunucuyu bozardı.
        let data = Int64(await client.column("SELECT COALESCE(SUM(DATA_LENGTH), 0) FROM information_schema.TABLES")?.first ?? "") ?? 0
        let needed = data * 2 + 500_000_000
        let volume = URL(fileURLWithPath: PathConfig.appSupport)
        if let free = try? volume.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage, free < needed {
            window.note("❌ " + String(format: text.t("brewup.run.noSpace"), Self.size(needed), Self.size(free)))
            return nil
        }

        let version = client.serverVersion.components(separatedBy: "-")[0]
        // Damga dakikalıktır; hemen yeniden denenince önceki yedeğin üstüne YAZILMAZ.
        let folder = Self.freePath("\(PathConfig.backups)/mariadb-\(version)-\(MCPServer.backupStamp())", "")
        // Son adını ancak TAMAMLANINCA alır: yarım yedek, yedek yok demekten kötüdür.
        let partial = Self.freePath(folder, ".partial")
        do {
            FileHelper.createDirectory(PathConfig.backups)
            try FileManager.default.createDirectory(atPath: partial, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
        } catch { return fail(partial, error.localizedDescription) }

        window.note("▶ " + String(format: text.t("brewup.run.backup"), folder))
        if let failure = await writeBackup(of: databases, with: client, to: partial, window: window) {
            try? FileManager.default.removeItem(atPath: partial)
            return fail(failure.file, SQLGate.mysqlError(failure.error))
        }
        do { try FileManager.default.moveItem(atPath: partial, toPath: folder) } catch {
            return fail(folder, error.localizedDescription)
        }
        return MariaDBBackup(folder: folder, databases: databases)
    }

    /// Yazılamayan ilk dosya ve nedeni; hepsi yazıldıysa `nil`.
    private func writeBackup(of databases: [String], with client: MySQLClient, to folder: String,
                             window: ServiceManager) async -> (file: String, error: String)? {
        var missesRoutines = false
        let history = await client.canDumpHistory()
        var withoutHistory = history ? [] : await client.column(
            "SELECT CONCAT(TABLE_SCHEMA, '.', TABLE_NAME) FROM information_schema.TABLES WHERE TABLE_TYPE = 'SYSTEM VERSIONED'") ?? []
        for name in databases {
            let file = Self.freePath("\(folder)/\(name.replacingOccurrences(of: "/", with: "%2F"))", ".sql")
            let (result, gaps) = await client.dump(name, to: file, history: history)
            guard result.isSuccess else { return (name, result.error) }
            window.note("  ✓ \(name) (\(Self.size(ofFile: file)))")
            for item in gaps.skipped { window.note("  ⚠️ " + String(format: Localizer.shared.t("brewup.run.backupSkipped"), item)) }
            withoutHistory += gaps.history.map { "\(name).\($0)" }
            missesRoutines = missesRoutines || gaps.routines
        }
        if !withoutHistory.isEmpty {
            window.note("  ⚠️ " + String(format: Localizer.shared.t("brewup.run.backupHistory"), withoutHistory.joined(separator: ", ")))
        }
        if missesRoutines {
            let file = Self.freePath("\(folder)/_routines", ".sql")
            let result = await client.dumpRoutines(to: file)
            guard result.isSuccess else { return ("mysql.proc", result.error) }
            window.note("  ⚠️ " + String(format: Localizer.shared.t("brewup.run.backupRoutines"), (file as NSString).lastPathComponent))
        }
        let result = await client.dumpUsers(to: Self.freePath("\(folder)/_users", ".sql"))
        return result.isSuccess ? nil : ("_users.sql", result.error)
    }

    /// `taban` + `ek`; doluysa `taban-2`, `taban-3`… Bir veritabanının adı da `_users` olabilir.
    private static func freePath(_ base: String, _ suffix: String) -> String {
        var path = base + suffix, n = 2
        while FileHelper.exists(path) { path = "\(base)-\(n)\(suffix)"; n += 1 }
        return path
    }

    /// Yeni sürümü ayağa kaldırır, tabloları uyarlar ve hiçbir veritabanının kaybolmadığını doğrular.
    func finishMariaDB(_ service: Service, keg: PathConfig.Keg, changed: Bool, backup: MariaDBBackup?,
                       window: ServiceManager) async -> Bool {
        let text = Localizer.shared, start = Date()
        // Yalnızca Homebrew'un eki değiştiyse (13.0.2_1 → _2) eski süreç de "kurulu sürüm" gibi görünür.
        let looksCurrent = await Self.mariaDBRuns(keg)
        var client: MySQLClient?
        switch changed || !looksCurrent ? await restart(service, window: window) : .done {
        case .rejected: return false
        case .done:     client = await waitForMariaDB(keg)
        // InnoDB kurtarması uzun sürüyor olabilir: kararı, yanıt verenin sürümü verir.
        case .failed:   client = looksCurrent ? nil : await waitForMariaDB(keg)
        }
        guard let client else {
            window.note("❌ " + String(format: text.t("brewup.run.mariadbDown"), backup?.folder ?? "—"))
            MariaDBFiles(brewPrefix: Shell.brewPrefix).errors(since: start).forEach { window.note("   \($0)") }
            return false
        }

        window.note("▶ " + text.t("brewup.run.tables"))
        let words = [client.tool("mariadb-upgrade")] + client.login
        let r = await window.streamInstallLog(words.map(Shell.quote).joined(separator: " "))
        guard r.isSuccess else {
            window.note("❌ " + String(format: text.t("brewup.run.tablesFailed"), Int(r.exitCode)))
            return false
        }
        if let backup {
            let missing = Set(backup.databases).subtracting(await client.databases() ?? [])
            guard missing.isEmpty else {
                window.note("❌ " + String(format: text.t("brewup.run.missing"), missing.sorted().joined(separator: ", "), backup.folder))
                return false
            }
            window.note("✅ " + String(format: text.t("brewup.run.backupKept"), backup.databases.count, backup.folder))
        }
        return true
    }

    /// Kurulu sürümle yanıt verene kadar bekler. Eski sürüm yanıt veriyorsa durdurulamamıştır;
    /// beklemek bir şeyi değiştirmez.
    private func waitForMariaDB(_ keg: PathConfig.Keg) async -> MySQLClient? {
        let deadline = Date().addingTimeInterval(120)
        repeat {
            if case .success(let client) = await Self.server() { return Self.runs(client, keg) ? client : nil }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        } while Date() < deadline
        return nil
    }

    /// Keg sürümündeki `_1` Homebrew'un kendi ekidir; sunucu onu bilmez.
    private static func runs(_ client: MySQLClient, _ keg: PathConfig.Keg) -> Bool {
        client.serverVersion.components(separatedBy: "-")[0] == keg.version.components(separatedBy: "_")[0]
    }

    private static func size(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }

    private static func size(ofFile path: String) -> String {
        size(((try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? Int64) ?? 0)
    }
}
