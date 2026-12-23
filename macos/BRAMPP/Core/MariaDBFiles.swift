import Foundation

/// MariaDB'nin diskteki yerleri.
///
/// Homebrew 13.1.2_1'de klasörleri ayırdı: veri `var/mariadb`, ayar `etc/mariadb`. Eski kurulumda
/// `var/mariadb`, `var/mysql`e bağdır; `var/mysql` ile `etc/my.cnf` ise artık MySQL'in ya da
/// `mariadb@11.8`in de olabilir. Yolları elle yazmak yanlış sunucunun verisini silerdi.
struct MariaDBFiles: Equatable {

    /// Verinin durduğu gerçek klasör.
    let dataDir: String
    /// BRAMPP'ın ayar dosyasının yazılacağı, sunucunun GERÇEKTEN okuduğu klasör.
    let settingsDir: String
    /// Yalnızca bu MariaDB'ye ait olan, kaldırırken silinebilecek ayar dosyaları ve bağlar.
    let ownConfig: [String]
    /// Başka bir sunucunun da kullandığı, kaldırırken DOKUNULMAYACAK yollar.
    let shared: [String]

    var ownsData: Bool { !shared.contains(dataDir) }

    init(brewPrefix base: String) {
        let fm = FileManager.default
        let oldData = "\(base)/var/mysql", newData = "\(base)/var/mariadb"
        let oldConf = "\(base)/etc/my.cnf", newConf = "\(base)/etc/mariadb"

        // `mysql.ibd` yalnız MySQL'de vardır; öbür ailelerin hepsi hâlâ var/mysql'i kullanır.
        let hasSibling = fm.fileExists(atPath: "\(oldData)/mysql.ibd")
            || ((try? fm.contentsOfDirectory(atPath: "\(base)/Cellar")) ?? []).contains {
                $0 == "mysql" || $0.hasPrefix("mysql@") || $0.hasPrefix("mariadb@") || $0.hasPrefix("percona-server")
            }

        let isLinked = (try? fm.destinationOfSymbolicLink(atPath: newData)) != nil
        let isSeparate = !isLinked && fm.fileExists(atPath: newData)

        dataDir = isSeparate ? newData : oldData
        // Yükseltilmiş kurulumda `shared.cnf`, eski my.cnf'i (ve my.cnf.d'yi) okutmaya devam eder.
        let readsOldConf = !fm.fileExists(atPath: "\(newConf)/my.cnf") || fm.fileExists(atPath: "\(newConf)/my.cnf.d/shared.cnf")
        settingsDir = readsOldConf ? "\(oldConf).d" : "\(newConf)/my.cnf.d"

        var config: [String] = [], kept: [String] = []
        if isLinked { config.append(newData) }                                   // bağ; silmek veriye dokunmaz
        if fm.fileExists(atPath: newConf) { config.append(newConf) }
        if isSeparate {
            kept = [oldConf, oldData].filter { fm.fileExists(atPath: $0) }
        } else if hasSibling {
            kept = [oldConf, oldData]
        } else {
            config.append(oldConf)
        }
        ownConfig = config
        shared = kept
    }

    /// Sistem tablolarının hangi sürüme ait olduğu — `mariadb-upgrade`in bıraktığı not.
    var tablesVersion: String? {
        ["mariadb_upgrade_info", "mysql_upgrade_info"].lazy
            .compactMap { try? String(contentsOfFile: "\(dataDir)/\($0)", encoding: .utf8) }
            .first?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Sunucunun `date`ten sonra günlüğüne yazdığı son hatalar. Günlük silinmez, aylar öncesinin
    /// hataları da içinde durur.
    func errors(since date: Date, limit: Int = 5) -> [String] {
        let fm = FileManager.default
        let newest = ((try? fm.contentsOfDirectory(atPath: dataDir)) ?? [])
            .filter { $0.hasSuffix(".err") }
            .map { "\(dataDir)/\($0)" }
            .max { modified($0) < modified($1) }
        guard let newest else { return [] }

        // Satır başı "2026-12-23  6:56:51": saat boşlukla doldurulur, metin sırası zaman sırasıdır.
        let c = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let from = String(format: "%04d-%02d-%02d %2d:%02d:%02d", c.year!, c.month!, c.day!, c.hour!, c.minute!, c.second!)
        return FileHelper.readTail(newest, bytes: 32_768).components(separatedBy: "\n")
            .filter { $0.contains("[ERROR]") && $0.prefix(19) >= from[...] }
            .suffix(limit).map { $0 }
    }

    private func modified(_ path: String) -> Date {
        ((try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date) ?? .distantPast
    }
}
