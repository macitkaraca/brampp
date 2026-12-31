import Foundation

/// Ortam teşhisi — "neden çalışmıyor" sorusunu tahmin ettirmeden yanıtlar.
///
/// BRAMPP zaten port sahipliğini, yapılandırma geçerliliğini ve güven deposunu ayrı ayrı
/// denetliyordu; bu tür bilgiler yalnızca bir işlem başarısız olduğunda, log satırı olarak
/// görünüyordu. Burada aynı denetimler önden ve topluca çalışır.
///
/// Yorumlama saf tutulur (`verdict`, `portConflict`): kabuk çağrılarından ayrı test edilir.
enum Diagnostics {

    enum Level: Int, Comparable {
        case pass, warn, fail
        static func < (a: Level, b: Level) -> Bool { a.rawValue < b.rawValue }

        var icon: String {
            switch self {
            case .pass: return "checkmark.circle.fill"
            case .warn: return "exclamationmark.triangle.fill"
            case .fail: return "xmark.octagon.fill"
            }
        }
    }

    /// Tek bir bulgu.
    struct Finding: Identifiable, Equatable {
        let id: String
        let title: String
        let level: Level
        /// Ne bulunduğu — teknik ve somut, "bir sorun var" değil.
        let detail: String
        /// Kullanıcının atabileceği adım. Yoksa nil.
        let remedy: String?
    }

    // MARK: - Saf yorumlama

    /// Bir portu kimin dinlediğine bakarak karar verir.
    ///
    /// `expected` bizim beklediğimiz süreç adı (httpd, nginx…). Dinleyen başka bir şeyse
    /// bu, "servis başlamıyor" şikâyetlerinin en yaygın sebebi — ve tek başına
    /// "port kullanımda" demek yetmez, KİMİN kullandığı söylenmeli.
    static func portConflict(port: Int,
                             expectedProcess: String,
                             actualProcess: String?,
                             actualPID: Int?) -> Finding {
        let id = "port-\(port)"
        let title = "Port \(port)"
        guard let actual = actualProcess, !actual.isEmpty else {
            return Finding(id: id, title: title, level: .pass,
                           detail: "boşta — \(expectedProcess) başlatıldığında kullanacak",
                           remedy: nil)
        }
        // Süreç adı tam yol olabilir (/opt/homebrew/bin/nginx) — son bileşene bak.
        let name = (actual as NSString).lastPathComponent
        if name.contains(expectedProcess) || expectedProcess.contains(name) {
            return Finding(id: id, title: title, level: .pass,
                           detail: "\(name) dinliyor" + (actualPID.map { " (PID \($0))" } ?? ""),
                           remedy: nil)
        }
        return Finding(
            id: id, title: title, level: .fail,
            detail: "\(name)" + (actualPID.map { " (PID \($0))" } ?? "")
                  + " dinliyor — beklenen \(expectedProcess)",
            remedy: "\(expectedProcess) bu portu alamaz. Ya \(name) sürecini durdurun ya da "
                  + "\(expectedProcess) portunu Ayarlar'dan değiştirin.")
    }

    /// Yapılandırma testi çıktısını yorumlar.
    ///
    /// `apachectl configtest` ve `nginx -t` başarıyı FARKLI yazar ve ikisi de uyarıları
    /// stderr'e döker; çıkış kodu tek başına güvenilir değil.
    static func configVerdict(server: String, output: String, exitOK: Bool) -> Finding {
        let low = output.lowercased()
        // Nginx önce "syntax is ok" yazıp sonra pid ya da log dosyasını açamadığı için düşebilir.
        let ok = exitOK || !low.contains("test failed") && (low.contains("syntax ok") || low.contains("syntax is ok"))
        let id = "config-\(server.lowercased())"
        if ok {
            // Apache uyarıyı MODÜL ETİKETİYLE yazar — `[alias:warn]`, `[core:warn]` —
            // ve "warning" sözcüğü hiç geçmez. Yalnızca "warning" aramak, gerçek
            // uyarıları "sorun yok" diye raporlamamıza yol açıyordu. Nginx ise
            // `nginx: [warn]` biçimini kullanır.
            let warned = low.contains("warning") || low.contains(":warn]") || low.contains("[warn]")
            return Finding(id: id, title: "\(server) yapılandırması",
                           level: warned ? .warn : .pass,
                           detail: warned ? "geçerli, uyarı var" : "geçerli",
                           remedy: warned ? warningLine(in: output) : nil)
        }
        return Finding(id: id, title: "\(server) yapılandırması", level: .fail,
                       detail: firstLine(matching: "error", in: output)
                               ?? output.trimmingCharacters(in: .whitespacesAndNewlines)
                                        .components(separatedBy: "\n").first ?? "geçersiz",
                       remedy: "\(server) bu hâliyle başlamaz. Son eklenen alan adının vhost "
                             + "dosyasını gözden geçirin.")
    }

    /// `configtest` çıktısının tek satırlık ÖZETİ. `nil` → yapılandırma geçerli.
    ///
    /// Apache hatayı İKİ satıra böler ve sebep İKİNCİ satırdadır:
    ///
    ///     AH00526: Syntax error on line 144 of …/extra/httpd-ssl.conf:
    ///     SSLCertificateFile: file '…/server.crt' does not exist or is empty
    ///
    /// Yalnızca "error" geçen ilk satırı göstermek kullanıcıyı NEDEN'siz bırakır —
    /// hangi dosyanın eksik olduğu ikinci satırda yazar. Bu yüzden ikisi birlikte döner.
    static func configTestFailure(output: String, exitOK: Bool) -> String? {
        guard configVerdict(server: "Apache", output: output, exitOK: exitOK).level == .fail else {
            return nil
        }
        // Çıktısı olmayan bir başarısızlık da başarısızlıktır — nil dönmek "geçerli" demek olurdu.
        return failureReason(in: output) ?? "apachectl configtest başarısız (çıktı yok)"
    }

    /// Hata çıktısındaki NEDEN. Apache nedeni ikinci satıra yazar (ilki ":" ile biter), Nginx `[emerg]` satırına, kitaplığı
    /// eksik program dyld satırına. En belirgin işaret önce aranır: "error" bir dosya adında da geçer. İşaret yoksa son satır
    /// alınır, ama yalnızca "denetim başarısız" diyen kapanış satırı değil: neden onun üstündedir.
    static func failureReason(in output: String) -> String? {
        let lines = output.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !lines.isEmpty else { return nil }
        func isClosing(_ line: String) -> Bool { ["configuration check failed", "configuration failed", "test failed"].contains { line.lowercased().hasSuffix($0) } }
        let start = ["library not loaded", "symbol not found", "[emerg]", "error"].lazy
            .compactMap { mark in lines.firstIndex { $0.lowercased().contains(mark) } }.first
            ?? lines.lastIndex { !isClosing($0) } ?? lines.count - 1
        return lines[start...].prefix(lines[start].hasSuffix(":") ? 2 : 1).joined(separator: " ")
    }

    /// Çıktıdaki ilk eşleşen satır — kullanıcıya tüm dökümü değil, ilgili satırı göster.
    static func firstLine(matching needle: String, in output: String) -> String? {
        output.components(separatedBy: .newlines)
            .first { $0.lowercased().contains(needle) }?
            .trimmingCharacters(in: .whitespaces)
    }

    /// Bir Apache SSL yapılandırmasının GÖSTERDİĞİ sertifika yolları.
    ///
    /// Saf metin — dosya sistemine dokunmaz. Yorumlanmış satırlar atlanır: stok
    /// `httpd-ssl.conf` üç `SSLCertificateFile` satırı taşır ve ikisi örnektir.
    ///
    /// Neden gerekli: `brew install httpd` bu dosyayı VERİR ama gösterdiği
    /// `server.crt`/`server.key` çiftini VERMEZ. "Dosya var mı" diye bakıp SSL
    /// include'ını açmak, temiz bir makinede configtest'i düşürüyor ve kurulum
    /// sihirbazı hiç tamamlanamıyordu.
    static func sslCertificatePaths(in content: String) -> [String] {
        var out: [String] = []
        for raw in content.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.hasPrefix("#"),
                  line.hasPrefix("SSLCertificateFile") || line.hasPrefix("SSLCertificateKeyFile")
            else { continue }
            let value = line.drop(while: { !$0.isWhitespace }).trimmingCharacters(in: .whitespaces)
            let path = value.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            if !path.isEmpty { out.append(path) }
        }
        return out
    }

    /// /etc/hosts denetimi — SAF.
    ///
    /// Eskiden yalnızca "dosya okunuyor" deniyordu: satırı silinmiş bir alan adı tarayıcıda
    /// "sunucu bulunamadı" verirken teşhis her şeyin yolunda olduğunu söylüyordu.
    /// - Parameters:
    ///   - missing: iki loopback satırından (`127.0.0.1`, `::1`) en az biri eksik olan
    ///     ETKİN alan adları; `nil` → dosya okunamadı.
    ///   - checked: denetlenen ad sayısı. 0 ise (kayıt yok ya da okunamadı) "hepsi
    ///     kayıtlı" DENMEZ — denetlenmemiş bir şeyi doğrulamış gibi görünürdü.
    ///   - setAside: satırını kullanıcının bilerek yoruma aldığı ya da başka bir adrese
    ///     yazdığı adlar (`HostsFile.setAside`). Eksik SAYILMAZ, yalnızca söylenir.
    static func hostsFinding(missing: [String]?, checked: Int, setAside: [String] = []) -> Finding {
        let aside = setAside.isEmpty ? "" : " · elle başka yere yönlendirilmiş: " + setAside.sorted().joined(separator: ", ")
        guard let missing else {
            return .init(id: "hosts", title: "/etc/hosts", level: .fail,
                         detail: "okunamadı",
                         remedy: "Alan adları bu dosyaya yazılır; okunamıyorsa hiçbiri çözülmez.")
        }
        guard !missing.isEmpty else {
            return .init(id: "hosts", title: "/etc/hosts", level: .pass,
                         detail: checked == 0 ? "okunabilir"
                               : (aside.isEmpty ? "\(checked) etkin alan adının hepsi kayıtlı"
                                                : "\(checked - setAside.count)/\(checked) etkin alan adı kayıtlı" + aside),
                         remedy: nil)
        }
        let shown = missing.sorted()
        return .init(id: "hosts", title: "/etc/hosts", level: .warn,
                     detail: "satırı eksik: " + shown.prefix(6).joined(separator: ", ")
                           + (shown.count > 6 ? " (+\(shown.count - 6))" : "") + aside,
                     remedy: "Satırı olmayan alan adı tarayıcıda açılmaz; yalnızca 127.0.0.1 "
                           + "satırı varsa her açılışta saniyelerce bekler. Satırları /etc/hosts'a elle "
                           + "ekleyin ya da eksik olanlardan birini devre dışı bırakıp yeniden etkinleştirin: "
                           + "hepsinin satırları birlikte yazılır. O alan adının vhost dosyası yeniden "
                           + "üretilir, çalışan uygulaması ve açık paylaşımı durur.")
    }

    /// İlk uyarı satırı — Apache'nin `[modül:warn]` ve Nginx'in `[warn]` biçimlerini
    /// birlikte tarar. Satırın başındaki zaman damgası ve PID atılır; kullanıcıya
    /// yararlı olan kısım mesajın kendisi.
    static func warningLine(in output: String) -> String? {
        guard let raw = output.components(separatedBy: .newlines).first(where: {
            let l = $0.lowercased()
            return l.contains("warning") || l.contains(":warn]") || l.contains("[warn]")
        }) else { return nil }
        // "[Mon Aug 10 …] [alias:warn] [pid 34128] AH00671: mesaj" → "AH00671: mesaj"
        if let last = raw.range(of: "] ", options: .backwards) {
            let tail = String(raw[last.upperBound...]).trimmingCharacters(in: .whitespaces)
            if !tail.isEmpty { return tail }
        }
        return raw.trimmingCharacters(in: .whitespaces)
    }

    /// Bulguların genel özeti — en kötü seviye kazanır.
    static func summary(_ findings: [Finding]) -> Level {
        findings.map(\.level).max() ?? .pass
    }

    /// Gösterim sırası: önce sorunlar. Aynı seviyede özgün sıra korunur (kararlı sıralama).
    static func sorted(_ findings: [Finding]) -> [Finding] {
        findings.enumerated()
            .sorted { a, b in
                a.element.level == b.element.level ? a.offset < b.offset
                                                   : a.element.level > b.element.level
            }
            .map(\.element)
    }
}
