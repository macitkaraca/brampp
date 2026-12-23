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
///
/// `nonisolated`: hesaplar ana iş parçacığının DIŞINDA yapılır. Reklam engelleyici hosts
/// dosyaları 100 binlerce satırdır; arayüzü kilitlememeli.
nonisolated enum HostsFile {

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

    /// Yazılacak GERÇEK dosya: bütün sembolik bağlar çözülmüş, `/private` öneki KORUNMUŞ.
    ///
    /// Foundation'ın `resolvingSymlinksInPath`i `/private` önekini SİLER: `/private/tmp/x`
    /// `/tmp/x` olur ve dizin denetimi gerçek, herkese yazılabilir `/private/tmp` yerine
    /// root'a ait `/tmp` BAĞINA bakar — denetim boşa çıkar. `realpath(3)` gerçek yolu verir.
    /// Dosya yoksa (çözülemezse) yol olduğu gibi döner.
    static func resolvedTarget(_ path: String = HostsFile.path) -> String {
        guard let r = realpath(path, nil) else { return path }
        defer { free(r) }
        return String(cString: r)
    }

    /// Hiçbir koşulda SİLİNMEYECEK sistem adları — macOS'un stok satırları.
    static let protectedNames: Set<String> = [
        "localhost", "broadcasthost", "localhost.localdomain", "ip6-localhost", "ip6-loopback"
    ]

    // MARK: - Kodlama

    /// Bayt → metin, KAYIPSIZ. Latin-1 her baytı tek bir karaktere eşler, yani her dosya
    /// okunur ve `encode` ile geri yazıldığında baytlar birebir aynı çıkar.
    ///
    /// UTF-8 ile okumak YANLIŞ olurdu: yorumunda tek bir Latin-1 harfi (`café`) olan
    /// dosya okunamaz ve hosts hiç yazılamazdı — hiçbir alan adı oluşturulamazdı. UTF-8
    /// dosyalar da bozulmaz — çok baytlı karakterler yalnızca yorumlarda olabilir ve
    /// değişmeyen satırlar bayt bayt korunur; ad ve adresler zaten ASCII.
    static func decode(_ data: Data) -> String {
        String(data: data, encoding: .isoLatin1) ?? String(decoding: data, as: UTF8.self)
    }

    /// `decode`un tersi. Yalnızca `decode` çıktısı + ASCII eklemelerden oluşan metinde
    /// başarısız olamaz; yine de `nil` dönerse yazım yapılmamalı.
    static func encode(_ text: String) -> Data? {
        text.data(using: .isoLatin1, allowLossyConversion: false)
    }

    /// Dosyayı okur. Okunamıyorsa `nil`.
    static func read(_ path: String = HostsFile.path) -> (data: Data, text: String)? {
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        return (data, decode(data))
    }

    // MARK: - Okuma

    /// Satırın ETKİN alanları: `#`'dan sonrası yorumdur ve atılır.
    static func fields<S: StringProtocol>(of line: S) -> [S.SubSequence] {
        let active = line.firstIndex(of: "#").map { line[..<$0] } ?? line[...]
        return active.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\r" || $0 == "\r\n" })
            .map { line[$0.startIndex..<$0.endIndex] }
    }

    /// Dosyanın loopback eşlemeleri — BİR KEZ ayrıştırılır, sonra her soru sabit sürede
    /// yanıtlanır. Eskiden her ad × her adres için dosyanın tamamı yeniden bölünüyordu;
    /// 150 bin satırlık bir dosyada 20 alan adı saniyeler sürüyordu.
    struct Index {
        private var pairs: Set<String> = []

        init(_ content: String) {
            // `"\r\n"` Swift'te TEK karakterdir: yalnızca `"\n"`e göre bölmek CRLF bir
            // dosyayı hiç bölmez ve bütün dosya tek "satır" olurdu. Tek başına `"\r"` ise
            // satır sonu SAYILMAZ: macOS'un hosts okuyucuları satırı `"\n"`e kadar okur,
            // `updating` da öyle böler. Burada farklı bölmek, sistemin göremediği bir
            // satırı "var" saydırır ve ad hiç çözülmezken hiçbir şey yazılmazdı.
            for line in content.split(omittingEmptySubsequences: true,
                                      whereSeparator: { $0 == "\n" || $0 == "\r\n" }) {
                let f = HostsFile.fields(of: line)
                guard let first = f.first else { continue }
                let address = String(first)
                guard HostsFile.loopbacks.contains(address) else { continue }
                for name in f.dropFirst() { pairs.insert(Self.key(address, String(name))) }
            }
        }

        private static func key(_ address: String, _ name: String) -> String {
            address + " " + name.lowercased()
        }

        func has(_ name: String, _ address: String) -> Bool {
            pairs.contains(Self.key(address, name))
        }

        func missing(_ name: String) -> [String] {
            HostsFile.loopbacks.filter { !has(name, $0) }
        }

        mutating func insert(_ name: String, _ address: String) {
            pairs.insert(Self.key(address, name))
        }
    }

    /// `name`, `address`e ETKİN bir satırla eşlenmiş mi? Ad, harf duyarsız ve alanın
    /// TAMAMI olarak eşleşmeli — `a.test`, `xa.test` içinde bulunmuş sayılmaz.
    /// Tek soru için; çok sayıda soru varsa `Index` kurun.
    static func hasEntry(_ content: String, name: String, address: String) -> Bool {
        Index(content).has(name, address)
    }

    /// `name` için eksik loopback adresleri — boşsa ad eksiksiz eşlenmiş demektir.
    static func missingAddresses(_ content: String, name: String) -> [String] {
        Index(content).missing(name)
    }

    /// `names` içinden en az bir loopback'i eksik olanlar — dosya bir kez ayrıştırılır.
    static func namesMissingAnyAddress(_ content: String, names: [String]) -> [String] {
        let index = Index(content)
        return names.filter { !index.missing($0).isEmpty }
    }

    /// `names` içinden kullanıcının BİLEREK ayırdıkları: satırı yoruma alınmış
    /// (`#127.0.0.1 a.test` — canlı siteye bakmak için) ya da başka bir adrese yazılmış
    /// (`10.0.0.7 a.test` — sanal makine) olanlar.
    ///
    /// Toplu tamamlama bunlara dokunmaz: kullanıcı canlı siteye baktığını sanırken yerel
    /// kopyayı görürdü. Doğrudan istenen ad (`adding`) ise yine yazılır.
    static func setAside(_ content: String, among names: [String]) -> Set<String> {
        let wanted = Set(names.map { $0.lowercased() })
        var out: Set<String> = []
        for line in content.split(omittingEmptySubsequences: true,
                                  whereSeparator: { $0 == "\n" || $0 == "\r\n" }) {
            let bare = line.drop { $0 == " " || $0 == "\t" }
            let commented = bare.first == "#"
            let f = fields(of: bare.drop { $0 == "#" })
            guard f.count > 1, let address = f.first.map(String.init), isAddress(address),
                  commented || !loopbacks.contains(address) else { continue }
            for name in f.dropFirst() where wanted.contains(name.lowercased()) { out.insert(name.lowercased()) }
        }
        return out
    }

    /// "# a.test için bkz. …" gibi bir AÇIKLAMA, yoruma alınmış bir eşleme değildir.
    private static func isAddress(_ s: String) -> Bool {
        var v4 = in_addr(), v6 = in6_addr()
        return inet_pton(AF_INET, s, &v4) == 1 || inet_pton(AF_INET6, String(s.prefix { $0 != "%" }), &v6) == 1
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
                guard let first = f.first, loopbacks.contains(String(first)) else { return line }
                let hosts = f.dropFirst().map(String.init)
                let kept = hosts.filter { !drop.contains($0.lowercased()) }
                guard kept.count != hosts.count else { return line }   // dokunulmadı
                guard !kept.isEmpty else { return nil }                 // satır tamamen bizimdi
                let comment = line.firstIndex(of: "#").map { " " + String(line[$0...]) } ?? ""
                return ([String(first)] + kept).joined(separator: "\t") + comment
            }.joined(separator: "\n")
        }

        var index = Index(out)
        var additions: [String] = []
        for name in adding {
            for address in loopbacks where !index.has(name, address) {
                additions.append("\(address)\t\(name)")
                index.insert(name, address)
            }
        }
        guard !additions.isEmpty else { return out }
        if !out.isEmpty && !out.hasSuffix("\n") { out += "\n" }
        return out + additions.joined(separator: "\n") + "\n"
    }

    // MARK: - Plan (ana iş parçacığı dışında)

    /// Kök yetkisi istenmeden ÖNCE ne yapılacağı.
    enum Plan: Sendable, Equatable {
        /// Dosya okunamadı — hiçbir şey yazılmaz.
        case unreadable
        /// Dosya zaten istenen hâlde — parola sorulmaz.
        case unchanged
        /// Yeni içerik baytlara çevrilemedi — hiçbir şey yazılmaz (olmaması gerekir).
        case unencodable
        /// Hedefin dizini root'a ait değil ya da başkalarına yazılabilir — kök betiği
        /// zaten reddederdi; parola BOŞUNA sorulmasın diye önceden söylenir.
        case unsafeDir
        /// Yazılacak: okunan baytların özeti, yeni baytlar ve onların özeti. `completed`:
        /// istenenlerin YANINDA satırları tamamlanan adlar — kullanıcıya söylenir.
        case write(oldHash: String, newData: Data, newHash: String, completed: [String])
    }

    /// - Parameter requireRootOwnedDir: kök betiğinin dizin denetimini parola istenmeden
    ///   ÖNCE, kullanıcı olarak da uygular. Yalnızca testler `false` verir (geçici
    ///   dizinler kullanıcıya aittir); betiğin kendi denetimi her durumda yerinde kalır.
    /// - Parameter completing: dosya ZATEN yazılacaksa eksik satırları aynı yazımda
    ///   tamamlanacak adlar. Tek başlarına yazım GEREKTİRMEZLER: `adding`/`removing` bir şey
    ///   değiştirmiyorsa sonuç yine `.unchanged`dır ve parola sorulmaz. Kullanıcının bilerek
    ///   ayırdığı adlar (`setAside`) tamamlanmaz.
    static func plan(path: String, adding: [String], removing: [String],
                     completing: [String] = [], requireRootOwnedDir: Bool = true) -> Plan {
        if requireRootOwnedDir && !isRootOwnedPrivateDir((path as NSString).deletingLastPathComponent) {
            return .unsafeDir
        }
        guard let (data, text) = read(path) else { return .unreadable }
        let asked = updating(text, adding: adding, removing: removing)
        guard asked != text else { return .unchanged }
        // Çıkarılan ad buradan geri gelmesin: kaydı henüz "etkin" olabilir.
        let removed = Set(removing.map { $0.lowercased() })
        let missing = namesMissingAnyAddress(asked, names: completing.filter { !removed.contains($0.lowercased()) })
        let aside   = missing.isEmpty ? [] : setAside(asked, among: missing)
        let extra   = missing.filter { !aside.contains($0.lowercased()) }
        guard let newData = encode(updating(asked, adding: extra, removing: [])) else { return .unencodable }
        return .write(oldHash: sha256(data), newData: newData, newHash: sha256(newData), completed: extra)
    }

    /// Dizin root'a ait ve grup/diğerlerine yazılamaz mı? Kök betiğindeki
    /// `find DIR -maxdepth 0 -user 0 ! -perm +022` ile AYNI ölçüt. Dizin `resolvedTarget`
    /// ile çözülmüş olmalı: ikisi de bir bağın KENDİSİNE bakar, hedefine değil.
    static func isRootOwnedPrivateDir(_ dir: String) -> Bool {
        guard let a = try? FileManager.default.attributesOfItem(atPath: dir),
              let owner = (a[.ownerAccountID] as? NSNumber)?.intValue,
              let perms = (a[.posixPermissions] as? NSNumber)?.intValue else { return false }
        return owner == 0 && perms & 0o022 == 0
    }

    // MARK: - Kök yetkiyle yazma

    /// Betiğin stderr'e yazdığı işaretçiler. osascript, kabuk çıkış kodunu `exitCode`
    /// olarak taşımaz (her zaman 1 döner); durumu bu satırlardan ayırt ederiz.
    static let changedMarker   = "BRAMPP_HOSTS_CHANGED"
    static let corruptMarker   = "BRAMPP_HOSTS_CORRUPT"
    static let unsafeDirMarker = "BRAMPP_HOSTS_UNSAFE_DIR"

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Kök yetkiyle çalışacak, hosts dosyasını ATOMİK olarak değiştiren betik.
    ///
    /// Beş koruma birlikte:
    /// 1. **Dizin güvenli mi?** Geçici dosya hedefin dizininde açılır ve ona yol adıyla
    ///    dokunulur. O dizini root dışında biri yazabiliyorsa (`/etc/hosts` bir dotfiles
    ///    klasörüne bağlanmışsa) aynı kullanıcıyla çalışan bir süreç geçici dosyayı
    ///    adımlar arasında bir sembolik bağla değiştirip root'un yazımını başka bir dosyaya
    ///    yönlendirebilirdi. Root olarak çalışırken dizin root'a ait ve grup/diğerlerine
    ///    yazılamaz değilse HİÇBİR ŞEY yapılmaz.
    /// 2. **Beklerken değişti mi?** Parola penceresi dakikalarca açık kalabilir; o arada
    ///    başka bir araç (VPN, Docker) dosyayı düzenleyebilir. Okunan içeriğin özeti
    ///    tutmuyorsa hiçbir şey yazılmaz — onların değişikliği ezilmez.
    /// 3. **Yazılan, hesaplanan mı?** Yeni içerik `source` dosyasından okunur ve özeti
    ///    KÖKE AİT kopyada doğrulanır. Kaynak, kullanıcının yazabildiği bir dosyadır;
    ///    doğrulama okumadan SONRA yapıldığından arada değiştirilse bile yerine konan şey
    ///    tam olarak hesaplanan içeriktir. (İçeriği betiğin içinde taşımak daha basit
    ///    görünür ama reklam engelleyici hosts dosyaları birkaç MB'tır ve komut
    ///    satırının 1 MB sınırını aşar — o kullanıcılar hiç alan adı açamazdı.)
    /// 4. **Yarım dosya yok.** Önce aynı dizine geçici dosya yazılır, sonra `mv` ile
    ///    yerine konur. `> /etc/hosts` dosyayı önce boşaltır; arada bir hata, sistemi
    ///    hosts dosyasız bırakırdı.
    /// 5. **Önbellek tazelenir.** mDNSResponder yeni içeriği hemen okusun.
    ///
    /// `path` parametresi testler içindir: betik kök yetkisi olmadan geçici bir dosya
    /// üzerinde AYNEN çalıştırılıp sınanır. Kök değilse dizin denetimi, `chown` ve
    /// `killall` atlanır — kök olmayan bir süreç kendi yetkisinden fazlasını yapamaz.
    static func replaceScript(oldHash: String, newHash: String, source: String,
                              path: String = HostsFile.path) -> String {
        let target  = Shell.quote(path)
        let src     = Shell.quote(source)
        let dir     = Shell.quote((path as NSString).deletingLastPathComponent)
        let hashOf  = { (file: String) in "$(/usr/bin/shasum -a 256 < \(file) | /usr/bin/cut -d' ' -f1)" }
        let fail    = "{ /bin/rm -f \"$T\"; exit 74; }"
        let isRoot  = "[ \"$(/usr/bin/id -u)\" = 0 ]"
        return [
            "if \(isRoot); then [ -n \"$(/usr/bin/find \(dir) -maxdepth 0 -user 0 ! -perm +022 2>/dev/null)\" ] || { echo \(unsafeDirMarker) >&2; exit 77; }; fi",
            "[ \"\(hashOf(target))\" = \"\(oldHash)\" ] || { echo \(changedMarker) >&2; exit 75; }",
            "T=$(/usr/bin/mktemp \(dir)/.hosts.brampp.XXXXXX) || exit 74",
            "/bin/cat \(src) > \"$T\" || \(fail)",
            "[ \"\(hashOf("\"$T\""))\" = \"\(newHash)\" ] || { /bin/rm -f \"$T\"; echo \(corruptMarker) >&2; exit 76; }",
            "/bin/chmod 644 \"$T\" || \(fail)",
            "if \(isRoot); then /usr/sbin/chown root:wheel \"$T\" || \(fail); fi",
            "/bin/mv -f \"$T\" \(target) || \(fail)",
            "if \(isRoot); then /usr/bin/killall -HUP mDNSResponder 2>/dev/null || true; fi",
        ].joined(separator: "; ")
    }
}
