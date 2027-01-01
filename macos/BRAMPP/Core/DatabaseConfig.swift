import Foundation

/// Veritabanı sunucularının BRAMPP'tan değiştirilen ayarları ve dosyaları.
enum DatabaseConfig: Equatable {
    case mariadb, postgresql(String), redis

    /// MariaDB'de ana `my.cnf`e dokunulmaz: ondan sonra okunan kendi dosyamıza yazılır.
    var path: String {
        switch self {
        case .mariadb:                 PathConfig.mariadbOwnConf
        case .postgresql(let version): PathConfig.pgConf(version: version)
        case .redis:                   PathConfig.redisConf
        }
    }

    var fileName: String {
        switch self {
        case .mariadb:    "my.cnf"
        case .postgresql: "postgresql.conf"
        case .redis:      "redis.conf"
        }
    }

    private var defaults: [PGSetting] {
        switch self {
        case .mariadb:    PGSetting.mariadbDefaults
        case .postgresql: PGSetting.defaults
        case .redis:      PGSetting.redisDefaults
        }
    }

    /// Dosyadaki değerler; dosyada yazmayan ayar varsayılanıyla döner.
    func settings(in content: String?) -> [PGSetting] {
        var settings = defaults
        for i in settings.indices {
            if let value = values(of: settings[i].name, in: content ?? "").last { settings[i].value = value }
        }
        return settings
    }

    /// Yalnız `shown`dan farklı olanlar yazılır, öbürleri dosyada nasılsa öyle kalır. Boş değer yazılmaz: sunucu açılmazdı.
    func updated(_ content: String, with settings: [PGSetting], shown: [PGSetting]) -> String {
        var content = content
        if self == .mariadb, !content.contains("[mariadbd]") { content = "# BRAMPP tarafından yönetilir — elle düzenlemeyin.\n[mariadbd]\n" }
        for (setting, old) in zip(settings, shown) {
            let value = setting.value.trimmingCharacters(in: .whitespaces)
            guard !value.isEmpty, value != old.value else { continue }
            let line = self == .redis ? "\(setting.name) \(value)" : "\(setting.name) = \(value)"
            // Aynı ayar birden çok kez yazılmışsa sonuncusu geçerlidir; hiç yoksa yoruma alınmış satırın yerine girer.
            if let range = matches(setting.name, in: content).last ?? matches(setting.name, in: content, commented: true).first {
                content.replaceSubrange(range, with: line)
            } else {
                content += (content.isEmpty || content.hasSuffix("\n") ? "" : "\n") + line + "\n"
            }
        }
        return content
    }

    private func matches(_ name: String, in content: String, commented: Bool = false) -> [Range<String.Index>] {
        let separator = self == .redis ? "[ \\t]+" : "[ \\t]*=[ \\t]*"
        let pattern = "^[ \\t]*\(commented ? "#[ \\t]*" : "")\(NSRegularExpression.escapedPattern(for: name))\(separator)\\S.*$"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .anchorsMatchLines) else { return [] }
        return regex.matches(in: content, range: NSRange(content.startIndex..., in: content)).compactMap { Range($0.range, in: content) }
    }

    private func values(of name: String, in content: String) -> [String] {
        matches(name, in: content).map { range in
            var value = content[range].trimmingCharacters(in: .whitespaces).dropFirst(name.count).trimmingCharacters(in: .whitespaces)
            if self != .redis {
                value = value.dropFirst().trimmingCharacters(in: .whitespaces)      // "="
                value = value.components(separatedBy: "#")[0].trimmingCharacters(in: .whitespaces)
            }
            return value
        }
    }

    /// - Returns: dosya yazıldı mı? Yedeği alınamayan ya da okunamayan dosyaya dokunulmaz.
    func save(_ settings: [PGSetting], shown: [PGSetting]) -> Bool {
        let old = FileHelper.readString(path)
        if let old {
            guard FileHelper.write(old, to: path + ".brampp.bak") else { return false }
        } else {
            guard self == .mariadb, !FileHelper.exists(path) else { return false }
            FileHelper.createDirectory(PathConfig.mariadbConfDir)
        }
        return FileHelper.write(updated(old ?? "", with: settings, shown: shown), to: path)
    }
}
