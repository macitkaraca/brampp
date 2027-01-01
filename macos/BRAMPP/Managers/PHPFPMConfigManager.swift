//
//  PHPFPMConfigManager.swift
//  BRAMPP
//
//  Created by Macit Karaca on 7.03.2026.
//


//
//  PHPFPMConfigManager.swift
//  BRAMPP
//
//  Created by Macit Karaca on 7.03.2026.
//

import Foundation

// MARK: - ConfigFileEditor

/// Var olan bir config dosyasını OKU → DÖNÜŞTÜR → **aynı kodlamayla** geri yaz.
///
/// Neden gerekli: `readString` + `write` ikilisi dosyayı her zaman UTF-8 olarak geri yazar.
/// Latin-1 kodlanmış bir `php.ini` / `httpd.conf` (eski Türkçe editörlerin varsayılanı)
/// böyle yazılınca kullanıcının metni KALICI olarak bozulur. Ayrıca dosya VAR ama
/// okunamıyorsa (ikili/bozuk) üzerine ASLA yazılmaz — aksi halde tüm yapılandırma silinir.
enum ConfigFileEditor {

    enum Result: Equatable {
        /// Dönüştürülüp özgün kodlamayla yazıldı
        case written
        /// Dosya yok — çağıran karar verir (sıfırdan yazmak isteyebilir)
        case missing
        /// Dosya var ama metin olarak çözülemedi — DOKUNULMADI
        case unreadable
        /// Okundu ama yazılamadı (izin/disk)
        case writeFailed
    }

    /// - Parameter transform: mevcut içerikten yeni içeriği üretir
    @discardableResult
    static func patch(_ path: String, transform: (String) -> String) -> Result {
        switch FileHelper.readStringDetailed(path) {
        case .missing:
            return .missing
        case .unreadable:
            return .unreadable
        case .ok(let content, let encoding):
            return FileHelper.write(transform(content), to: path, encoding: encoding)
                ? .written : .writeFailed
        }
    }
}

/// Birlikte değişen ayar dosyaları: sunucu yeni hâli kabul etmezse hepsi eski hâline döner.
final class ConfigEdit {
    private var originals: [String: (text: String, encoding: String.Encoding)] = [:]

    /// Kodlama ve okunamayan dosya kuralı `ConfigFileEditor.patch` ile aynıdır.
    func patch(_ path: String, _ transform: (String) -> String) -> ConfigFileEditor.Result {
        switch FileHelper.readStringDetailed(path) {
        case .missing:    return .missing
        case .unreadable: return .unreadable
        case .ok(let text, let encoding):
            let updated = transform(text)
            guard updated != text else { return .written }
            originals[path] = (text, encoding)
            return FileHelper.write(updated, to: path, encoding: encoding) ? .written : .writeFailed
        }
    }

    func changed(_ path: String) -> Bool { originals[path] != nil }

    func undo() {
        for (path, original) in originals { FileHelper.write(original.text, to: path, encoding: original.encoding) }
    }
}

enum PHPFPMConfigManager {
    static func phpVersion(from serviceID: String) -> String? {
        guard serviceID.hasPrefix("php@") else { return nil }
        return serviceID.replacingOccurrences(of: "php@", with: "")
    }

    /// Ayardaki PHP-FPM portunu yalnız BRAMPP'ın yazdığı yerlerde değiştirir: localhost'un blokları ve bir siteye bağlı olmayan
    /// işleyiciler. Ana dosyaya elle yazılmış başka bir site kendi PHP'sinde kalır.
    static func retarget(_ config: String, to port: Int) -> String {
        let ports = PHPVersion.allCases.map { "\($0.port)" }.joined(separator: "|")
        func replaced(_ text: Substring) -> String {
            text.replacingOccurrences(of: #"(?<=(?:fcgi://|fastcgi_pass\s{1,20})127\.0\.0\.1:)(?:\#(ports))\b"#, with: "\(port)", options: .regularExpression)
        }
        let localhost = #"(?im)(?:^|[{;])\s*(?:ServerName\s+"?localhost\b|server_name\s+localhost\s*;|<VirtualHost\s+_default_)"#
        var result = "", rest = config.startIndex
        while let block = siteBlock(in: config, from: rest) {
            result += replaced(config[rest..<block.lowerBound])
            result += config[block].range(of: localhost, options: .regularExpression) == nil ? String(config[block]) : replaced(config[block])
            rest = block.upperBound
        }
        return result + replaced(config[rest...])
    }

    /// Bir sonraki sitenin bloğu: Apache'de `<VirtualHost>`, Nginx'te iç içe konumlarıyla `server { … }`.
    private static func siteBlock(in config: String, from start: String.Index) -> Range<String.Index>? {
        guard let opening = config.range(of: #"(?im)^[ \t]*(?:<VirtualHost\b|server\s*\{)"#, options: .regularExpression, range: start..<config.endIndex) else { return nil }
        guard config[opening].hasSuffix("{") else {
            let closing = config.range(of: "</VirtualHost>", options: .caseInsensitive, range: opening.upperBound..<config.endIndex)
            return opening.lowerBound..<(closing?.upperBound ?? config.endIndex)
        }
        var depth = 1, end = opening.upperBound
        while depth > 0, end < config.endIndex {
            if config[end] == "{" { depth += 1 } else if config[end] == "}" { depth -= 1 }
            end = config.index(after: end)
        }
        return opening.lowerBound..<end
    }

    @discardableResult
    static func normalize(for version: String) -> Bool {
        let wwwConfPath = PathConfig.phpFpmConf(version: version)

        // Dosyanın ÖZGÜN kodlaması korunur; okunamıyorsa üzerine YAZILMAZ
        // (Latin-1 bir www.conf UTF-8'e çevrilirse kullanıcının metni bozulurdu).
        return ConfigFileEditor.patch(wwwConfPath) { content in
            normalized(content, version: version)
        } == .written
    }

    /// PostgreSQL'e bağlanan PHP alt süreci macOS'ta çöküyor, site 503 veriyordu: libpq Kerberos'a bakıyor, macOS'un ayar sistemi
    /// çatallanmış süreçte çalışmıyor. Yalnız launchd'nin başlattığı PHP'de görülür (ölçüldü: 12/12 yerine ilk istekte çökme).
    static let pgsqlFix = "env[PGGSSENCMODE] = disable"

    /// `www.conf` içeriğini BRAMPP'ın beklediği listen/user/group değerlerine getirir.
    /// Saf metin dönüşümü — dosya sistemine dokunmaz (birim testten çağrılabilir).
    ///
    /// YALNIZCA İLK HAVUZ BÖLÜMÜ yazılır. Eskiden dosyadaki HER `listen =` satırı aynı
    /// değere çevriliyordu: birden çok havuzu olan bir `www.conf`ta ([www] ve [site2])
    /// iki havuz aynı porta bağlanmaya çalışıyor ve php-fpm "Address already in use"
    /// ile HİÇ başlamıyordu. Eksik direktifler de dosyanın sonuna değil, o bölümün
    /// sonuna eklenir — sona eklenmiş bir `listen`, bir SONRAKİ havuza ait olurdu.
    static func normalized(_ input: String, version: String) -> String {
        let want: [(key: String, line: String)] = [
            ("listen",       "listen = 127.0.0.1:\(PathConfig.Ports.phpPort(version: version))"),
            ("user",         "user = _www"),
            ("group",        "group = _www"),
            ("listen.owner", "listen.owner = _www"),
            ("listen.group", "listen.group = _www"),
            ("env[PGGSSENCMODE]", pgsqlFix),
        ]

        var lines = input.components(separatedBy: .newlines)
        // İlk havuz başlığı `[www]` gibi bir satırdır; ondan önce global ayarlar olabilir.
        var start = 0
        var end = lines.count
        var seenHeader = false
        for (i, raw) in lines.enumerated() {
            let l = raw.trimmingCharacters(in: .whitespaces)
            guard l.hasPrefix("["), l.hasSuffix("]") else { continue }
            if !seenHeader { seenHeader = true; start = i + 1 }
            else { end = i; break }          // İKİNCİ havuz başladı — dokunma
        }

        /// Satır bu direktifi mi tanımlıyor? `;` ve boşluk toleranslı, ad TAM eşleşmeli
        /// (`listen` ile `listen.owner` karışmasın).
        func defines(_ line: String, _ key: String) -> Bool {
            var s = line.trimmingCharacters(in: .whitespaces)
            if s.hasPrefix(";") { s = String(s.dropFirst()).trimmingCharacters(in: .whitespaces) }
            guard let eq = s.firstIndex(of: "=") else { return false }
            return s[s.startIndex..<eq].trimmingCharacters(in: .whitespaces) == key
        }

        var found = Set<String>()
        for i in start..<end {
            for w in want where defines(lines[i], w.key) {
                lines[i] = w.line
                found.insert(w.key)
                break
            }
        }

        // Eksikler BÖLÜMÜN sonuna girer, dosyanın değil.
        let missing = want.filter { !found.contains($0.key) }.map(\.line)
        if !missing.isEmpty { lines.insert(contentsOf: missing, at: end) }

        return lines.joined(separator: "\n")
    }

    /// İLK havuzun `listen` portunu okur. Saf metin — dosya sistemine dokunmaz.
    ///
    /// `normalized` ile AYNI bölüm kuralını izler: yalnızca ilk havuz sayılır, çünkü
    /// çok havuzlu bir `www.conf`ta sonraki bölümlerin portu başka bir havuza aittir ve
    /// onu BRAMPP'ın beklediğiyle karşılaştırmak yanlış bir uyuşmazlık raporu üretirdi.
    /// Yorum satırları atlanır: `;listen = 127.0.0.1:9000` bir ayar değil, bir örnektir.
    static func listenPort(in input: String) -> Int? {
        var section = 0
        for raw in input.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix(";") || line.hasPrefix("#") { continue }
            if line.hasPrefix("[") { section += 1; if section > 1 { return nil }; continue }
            guard line.hasPrefix("listen"), let eq = line.firstIndex(of: "=") else { continue }
            // "listen.owner" gibi komşu direktifler `listen` ile başlar ama port taşımaz.
            guard line[..<eq].trimmingCharacters(in: .whitespaces) == "listen" else { continue }
            let value = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            return Int(value.split(separator: ":").last.map(String.init) ?? "")
        }
        return nil
    }

    /// Diskteki `www.conf`un ilk havuz portu — dosya yoksa ya da okunamıyorsa `nil`.
    static func currentListenPort(for version: String) -> Int? {
        FileHelper.readString(PathConfig.phpFpmConf(version: version)).flatMap(listenPort(in:))
    }
}
