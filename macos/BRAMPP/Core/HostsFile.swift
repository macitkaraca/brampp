import Foundation
import CryptoKit

/// `/etc/hosts` için TEK model — ekleme, kontrol ve silme AYNI kuralı kullanır.
///
/// Önceden üç ayrı eşleştirici vardı ve birbirleriyle tutarsızdı: ekleme ve kontrol
/// (awk ile Swift) adı `127.0.0.1` satırının HERHANGİ bir alanında kabul ediyordu,
/// silme (`sed`) ise adın satırın son ve tek alanı olmasını şart koşuyordu. Sonuç:
/// `127.0.0.1 a.test b.test` gibi bir satırda kontrol "var" diyor, silme ise hiçbir şey
/// silmiyordu — silinen alan adının satırı kalıcı oluyordu.
///
/// Dönüşüm burada, SAF olarak yapılır ve birim testinden geçer. Kök yetkiyle çalışan
/// kısım yalnızca hazır içeriği atomik olarak yerine koyar (`replaceScript`).
enum HostsFile {

    /// Her alan adı için yazılan loopback adresleri — İKİSİ DE.
    ///
    /// **`::1` NEDEN ŞART.** macOS çözümleyicisi IPv4 (A) ve IPv6 (AAAA) adresini birlikte
    /// sorar. Dosyada yalnızca `127.0.0.1` varken AAAA sorgusu dosyadan yanıtlanamaz ve
    /// dışarı çıkar: `.local` alan adlarında mDNS'e (RFC 6762) gidip 5 saniyelik zaman
    /// aşımını bekler; `/etc/resolver/test` bulunan makinelerde `.test` sorgusu oradaki
    /// sunucuya gidip 30 saniyeye kadar takılır. Ölçüldü: IPv4 7 ms, IPv6 5009 ms — ve
    /// `::1` satırı olan bir ad için IPv6 3 ms.
    ///
    /// `::1`'e gelen bağlantıyı Apache zaten kabul ediyor (çift yığın dinliyor). nginx
    /// yalnızca IPv4 dinliyor ama loopback'te ret anında geldiğinden istemciler bekleme
    /// olmadan `127.0.0.1`'e geçiyor (ölçüldü: curl < 1 ms, PHP 1 ms).
    static let loopbacks = ["127.0.0.1", "::1"]

    /// Gerçek dosya. `/etc` bir sembolik bağ olduğundan atomik yeniden adlandırma için
    /// aynı dizindeki geçici dosya buradan türetilir.
    static let path = "/private/etc/hosts"

    /// Hiçbir koşulda SİLİNMEYECEK sistem adları — macOS'un stok satırları.
    static let protectedNames: Set<String> = [
        "localhost", "broadcasthost", "localhost.localdomain", "ip6-localhost", "ip6-loopback"
    ]

    // MARK: - Okuma

    /// Satırın ETKİN alanları: `#`'dan sonrası yorumdur ve atılır.
    static func fields(of line: String) -> [String] {
        let active = line.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
            .first.map(String.init) ?? ""
        return active.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\r" })
            .map(String.init)
    }

    /// `name`, `address`e ETKİN bir satırla eşlenmiş mi? Ad, harf duyarsız ve alanın
    /// TAMAMI olarak eşleşmeli — `a.test`, `xa.test` içinde bulunmuş sayılmaz.
    static func hasEntry(_ content: String, name: String, address: String) -> Bool {
        let n = name.lowercased()
        return content.components(separatedBy: "\n").contains { line in
            let f = fields(of: line)
            guard f.first == address else { return false }
            return f.dropFirst().contains { $0.lowercased() == n }
        }
    }

    /// `name` için eksik loopback adresleri — boşsa ad eksiksiz eşlenmiş demektir.
    static func missingAddresses(_ content: String, name: String) -> [String] {
        loopbacks.filter { !hasEntry(content, name: name, address: $0) }
    }

    // MARK: - Dönüşüm

    /// İçeriği, `adding` adları eklenmiş ve `removing` adları çıkarılmış hâliyle döndürür.
    ///
    /// Kurallar:
    /// - Yalnızca LOOPBACK satırlarından ad çıkarılır. `192.168.1.5 foo.test` gibi
    ///   kullanıcının başka bir IP'ye yazdığı satıra dokunulmaz.
    /// - Bir satırda başka adlar da varsa satır KALIR, yalnızca o ad düşer.
    /// - Hiçbir adı değişmeyen satır BAYT BAYT korunur — biçimine, yorumuna dokunulmaz.
    /// - Sistem adları (`localhost`…) asla çıkarılmaz.
    /// - Eklenecek satırdan önce dosya yeni satırla bitmiyorsa bir tane eklenir; yoksa
    ///   yeni satır son satırın kuyruğuna yapışır ve o satırı da bozar.
    static func updating(_ content: String, adding: [String], removing: [String]) -> String {
        let drop = Set(removing.map { $0.lowercased() }).subtracting(protectedNames)

        var out = content
        if !drop.isEmpty {
            out = content.components(separatedBy: "\n").compactMap { line -> String? in
                let f = fields(of: line)
                guard let address = f.first, loopbacks.contains(address) else { return line }
                let hosts = Array(f.dropFirst())
                let kept = hosts.filter { !drop.contains($0.lowercased()) }
                guard kept.count != hosts.count else { return line }   // dokunulmadı
                guard !kept.isEmpty else { return nil }                 // satır tamamen bizimdi
                let comment = line.range(of: "#").map { " " + String(line[$0.lowerBound...]) } ?? ""
                return ([address] + kept).joined(separator: "\t") + comment
            }.joined(separator: "\n")
        }

        var additions: [String] = []
        for name in adding {
            for address in loopbacks where !hasEntry(out, name: name, address: address) {
                let line = "\(address)\t\(name)"
                if !additions.contains(line) { additions.append(line) }
            }
        }
        guard !additions.isEmpty else { return out }
        if !out.isEmpty && !out.hasSuffix("\n") { out += "\n" }
        return out + additions.joined(separator: "\n") + "\n"
    }

    // MARK: - Kök yetkiyle yazma

    /// Betiğin stderr'e yazdığı işaretçiler. osascript, kabuk çıkış kodunu `exitCode`
    /// olarak taşımaz (her zaman 1 döner); durumu bu satırlardan ayırt ederiz.
    static let changedMarker = "BRAMPP_HOSTS_CHANGED"
    static let corruptMarker = "BRAMPP_HOSTS_CORRUPT"

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Kök yetkiyle çalışacak, hosts dosyasını ATOMİK olarak değiştiren betik.
    ///
    /// Dört koruma birlikte:
    /// 1. **Beklerken değişti mi?** Parola penceresi dakikalarca açık kalabilir; o arada
    ///    başka bir araç (VPN, Docker) dosyayı düzenleyebilir. Okunan içeriğin özeti
    ///    tutmuyorsa hiçbir şey yazılmaz — onların değişikliği ezilmez.
    /// 2. **Yazılan, hesaplanan mı?** Yeni içerik `source` dosyasından okunur ve özeti
    ///    KÖKE AİT kopyada doğrulanır. Kaynak, kullanıcının yazabildiği bir dosyadır;
    ///    doğrulama okuma ANINDAN sonra yapıldığından arada değiştirilse bile yerine
    ///    konan şey tam olarak hesaplanan içeriktir. (İçeriği betiğin içinde taşımak
    ///    daha basit görünür ama reklam engelleyici hosts dosyaları birkaç MB'tır ve
    ///    komut satırının 1 MB sınırını aşar — o kullanıcılar hiç alan adı açamazdı.)
    /// 3. **Yarım dosya yok.** Önce aynı dizine geçici dosya yazılır, sonra `mv` ile
    ///    yerine konur. `> /etc/hosts` dosyayı önce boşaltır; arada bir hata, sistemi
    ///    hosts dosyasız bırakırdı.
    /// 4. **Önbellek tazelenir.** mDNSResponder yeni içeriği hemen okusun.
    ///
    /// `path` parametresi testler içindir: betik kök yetkisi olmadan geçici bir dosya
    /// üzerinde AYNEN çalıştırılıp sınanır. Kök değilse `chown` ve `killall` atlanır.
    static func replaceScript(oldHash: String, newHash: String, source: String,
                              path: String = HostsFile.path) -> String {
        let target  = Shell.quote(path)
        let src     = Shell.quote(source)
        let dir     = Shell.quote((path as NSString).deletingLastPathComponent)
        let hashOf  = { (file: String) in "$(/usr/bin/shasum -a 256 < \(file) | /usr/bin/cut -d' ' -f1)" }
        let fail    = "{ /bin/rm -f \"$T\"; exit 74; }"
        return [
            "[ \"\(hashOf(target))\" = \"\(oldHash)\" ] || { echo \(changedMarker) >&2; exit 75; }",
            "T=$(/usr/bin/mktemp \(dir)/.hosts.brampp.XXXXXX) || exit 74",
            "/bin/cat \(src) > \"$T\" || \(fail)",
            "[ \"\(hashOf("\"$T\""))\" = \"\(newHash)\" ] || { /bin/rm -f \"$T\"; echo \(corruptMarker) >&2; exit 76; }",
            "/bin/chmod 644 \"$T\" || \(fail)",
            "if [ \"$(/usr/bin/id -u)\" = 0 ]; then /usr/sbin/chown root:wheel \"$T\" || \(fail); fi",
            "/bin/mv -f \"$T\" \(target) || \(fail)",
            "if [ \"$(/usr/bin/id -u)\" = 0 ]; then /usr/bin/killall -HUP mDNSResponder 2>/dev/null || true; fi",
        ].joined(separator: "; ")
    }
}
