import Foundation

/// Siteye özel PHP ayarları. Yalnızca ayarı olan sitenin kendi PHP-FPM havuzu olur, öbürleri ortak havuzda kalır.
///
/// Ayarı istekle göndermek (`PHP_VALUE`) olmaz: değer ortak havuzun işçisinde kalır ve sonraki siteye sızar.
/// Ayrı havuz sızmaz; `ondemand` olduğu için boştayken süreç de tutmaz.
enum PHPSitePools {

    /// Kimliğe bağlıdır: yeniden adlandırma havuzu etkilemez, soket yolu da 103 karakter sınırını aşmaz.
    private static func stem(_ d: Domain) -> String { "brampp-\(d.id.uuidString.prefix(8).lowercased())" }
    private static func version(_ d: Domain) -> PHPVersion { d.phpVersion ?? .v83 }

    /// Sitenin havuzunun soketi — özel ayarı yoksa `nil`. Sürüm adda durur: iki PHP aynı soketi açamaz.
    static func socket(for d: Domain) -> String? {
        d.hasPHPSettings ? "\(PathConfig.brewBase)/var/run/\(stem(d))-\(version(d).rawValue).sock" : nil
    }

    /// - Parameter iniPostMax: php.ini'deki `post_max_size`. Site sınırı onu düşürmemeli: çok dosyalı form boş gelirdi.
    static func config(for d: Domain, iniPostMax: Int? = nil) -> String? {
        guard let socket = socket(for: d) else { return nil }
        // Site adı yazılmaz: yazılsaydı yalnızca adı değişen site PHP'yi yeniden yükletir, süren istekleri keserdi.
        var lines = ["; Ayarlar BRAMPP'ta, Alan Adları sekmesindedir. Bu dosya her kayıtta yeniden yazılır.",
                     "[\(stem(d))]",
                     // Yalnızca root olarak çalışan PHP-FPM'de gerekir
                     "user = _www", "group = _www",
                     "listen = \(socket)", "listen.mode = 0666",
                     "pm = ondemand", "pm.max_children = 5"]
        if let upload = d.maxBodySize.flatMap(Domain.bytes) {
            lines.append("php_admin_value[upload_max_filesize] = \(upload)")
            // Form alanları da sayılır: eşit olursa tam sınırdaki dosya reddedilir. 0 = zaten sınırsız.
            if iniPostMax != 0 { lines.append("php_admin_value[post_max_size] = \(max(upload + (16 << 20), iniPostMax ?? 0))") }
        }
        // `php_value`: uygulama `ini_set` ile değiştirebilsin (WordPress değiştirir).
        if let memory = d.phpMemoryLimit.flatMap(Domain.bytes) { lines.append("php_value[memory_limit] = \(memory == 0 ? -1 : memory)") }
        if let time = d.phpMaxTime { lines.append("php_value[max_execution_time] = \(time)") }
        if let show = d.phpShowErrors { lines.append("php_flag[display_errors] = \(show ? "on" : "off")") }
        return lines.joined(separator: "\n") + "\n"
    }

    private static func folder(_ version: PHPVersion) -> String { "\(PathConfig.phpBase)/\(version.rawValue)/php-fpm.d" }
    private static func files(_ version: PHPVersion) -> [String] {
        FileHelper.contentsOfDirectory(folder(version)).filter { $0.hasPrefix("brampp-") && $0.hasSuffix(".conf") }
    }
    private static func sites(_ domains: [Domain], _ version: PHPVersion) -> [Domain] {
        domains.filter { $0.isEnabled && $0.hasPHPSettings && self.version($0) == version }
    }

    /// Kayıtlarda karşılığı kalmamış bir havuz dosyası var mı?
    static func hasUnused(_ domains: [Domain]) -> Bool {
        PHPVersion.allCases.contains { v in !Set(files(v)).subtracting(sites(domains, v).map { stem($0) + ".conf" }).isEmpty }
    }

    /// Klasördeki `.conf` dosyalarının baktığı havuz soketleri (yalnızca dosya adı).
    static func sockets(in folder: String) -> Set<String> {
        guard let regex = try? NSRegularExpression(pattern: #"brampp-[0-9a-f]{8}-[0-9.]+\.sock"#) else { return [] }
        return Set(FileHelper.contentsOfDirectory(folder).filter { $0.hasSuffix(".conf") }.flatMap { file -> [String] in
            let text = FileHelper.readString("\(folder)/\(file)") ?? ""
            return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { Range($0.range, in: text).map { String(text[$0]) } }
        })
    }

    /// `php-fpm.d`deki BRAMPP havuzlarını kayıtlarla eşitler; PHP-FPM çalışıyorsa yeni hâli yükletir.
    /// - Parameters:
    ///   - keeping: web sunucularının baktığı soketler; kayıtlarda karşılığı olmayan öbür havuzlar silinir. `nil`: hiçbiri silinmez.
    ///   - restart: PHP-FPM yeniden yüklerken kapandıysa çağrılır.
    /// - Returns: `nil`: oldu. Değilse PHP-FPM kabul etmedi, dosyalar eski hâline döndü; metin onun açıklamasıdır (boş olabilir).
    static func sync(_ domains: [Domain], _ version: PHPVersion, keeping inUse: Set<String>?, restart: () async -> Void) async -> String? {
        let folder = folder(version), sites = sites(domains, version), present = files(version).map { "\(folder)/\($0)" }
        guard !sites.isEmpty || !present.isEmpty else { return nil }

        let iniPostMax = PHPExtensionManager.iniValue("post_max_size", in: PHPExtensionManager.iniText(version)).flatMap(Domain.bytes)
        let wanted = Dictionary(sites.map { ("\(folder)/\(stem($0)).conf", config(for: $0, iniPostMax: iniPostMax) ?? "") }, uniquingKeysWith: { $1 })
        let old = Dictionary(present.map { ($0, FileHelper.readString($0) ?? "") }, uniquingKeysWith: { $1 })
        let unused = present.filter { path in
            guard let inUse, wanted[path] == nil else { return false }
            return !inUse.contains("\(path.dropFirst(folder.count + 1).dropLast(".conf".count))-\(version.rawValue).sock")
        }
        let changed = Set(wanted.keys).union(unused).filter { wanted[$0] != old[$0] }
        let sockets = sites.compactMap(socket)
        let master = await masterPID(version)
        guard !changed.isEmpty || (master != nil && !sockets.allSatisfy(FileHelper.exists)) else { return nil }

        func apply(_ files: [String: String]) -> Bool {
            changed.allSatisfy { path in files[path].map { FileHelper.write($0, to: path) } ?? FileHelper.remove(path) }
        }
        FileHelper.createDirectory("\(PathConfig.brewBase)/var/run")
        var isReloaded = false, problem = ""
        // Bozuk tek bir havuz, o PHP sürümündeki BÜTÜN siteleri düşürür: önce denetlenir.
        let test = apply(wanted) ? await Shell.runAsync("\(PathConfig.phpOpt)/php@\(version.rawValue)/sbin/php-fpm", arguments: ["-t"]) : nil
        if let test, !test.isSuccess { problem = test.error.isEmpty ? test.output : test.error }
        if test?.isSuccess == true {
            guard let master else { return nil }        // kapalı: açılışta okur
            isReloaded = kill(master, SIGUSR2) == 0     // root olarak çalışan PHP'ye sinyal gönderilemez
            for _ in 0..<6 where isReloaded {
                try? await Task.sleep(for: .milliseconds(500))
                if await masterPID(version) != nil, sockets.allSatisfy(FileHelper.exists) { return nil }
            }
        }
        _ = apply(old)
        guard master != nil else { return problem }
        if let running = await masterPID(version) { if isReloaded { kill(running, SIGUSR2) } } else { await restart() }
        return problem
    }

    private static func masterPID(_ version: PHPVersion) async -> pid_t? {
        let conf = "\(PathConfig.phpBase)/\(version.rawValue)/php-fpm.conf"
        return await Shell.runAsync("/usr/bin/pgrep", arguments: ["-f", "php-fpm: master process \\(\(conf)\\)"])
            .output.split(separator: "\n").first.flatMap { pid_t($0) }
    }
}
