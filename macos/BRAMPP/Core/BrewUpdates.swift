import Foundation

// MARK: - Homebrew paket güncellemeleri

/// `brew` çıktısının yorumlanması ve paketlerin BRAMPP'la İLGİSİNE göre ayrılması.
/// Tamamı SAF: kabuk çalıştırmaz, testten geçer.
///
/// Ayırmanın gerekçesi: `brew outdated` makinedeki HER formülü sayar. Bir geliştiricide
/// bu kolayca 49 pakete çıkar ve arasında `cocoapods`, `jadx`, `imagemagick` gibi
/// BRAMPP'ın hiç dokunmadığı şeyler bulunur. Hepsini tek listede göstermek, kullanıcıyı
/// kendi geliştirme ortamıyla ilgisi olmayan bir işe davet eder; asıl önemli olan
/// `httpd`, `php@8.3`, `mariadb` satırları da o gürültünün içinde kaybolur.
enum BrewUpdates {

    struct Package: Identifiable, Equatable {
        var id: String { name }
        /// brew'a verilecek ad; tap formüllerinde önekiyle (`shivammathur/php/php@8.1`).
        let name: String
        /// Kurulu sürüm(ler). `brew` birden fazla kurulu sürüm bildirebilir; yeni gelecek
        /// bir bağımlılıkta boştur.
        let current: String
        let latest: String

        var formula: String { name.components(separatedBy: "/").last ?? name }
    }

    // MARK: brew çıktısı

    /// `brew outdated --formula --json=v2`. Okunamıyorsa `nil` döner: boş liste "her şey
    /// güncel" demek olurdu.
    static func parseOutdated(_ json: String) -> [Package]? {
        struct Answer: Decodable {
            struct Formula: Decodable {
                let name: String
                let installed_versions: [String]
                let current_version: String
                let pinned: Bool
            }
            let formulae: [Formula]
        }
        guard let answer = try? JSONDecoder().decode(Answer.self, from: Data(json.utf8)) else { return nil }
        // Sabitlenen (`brew pin`) paketi kullanıcı bilerek tutuyor; brew de yükseltmez.
        return answer.formulae.filter { !$0.pinned }.map {
            Package(name: $0.name, current: $0.installed_versions.joined(separator: ", "), latest: $0.current_version)
        }
    }

    /// `brew info --json=v2`: Homebrew'un artık kurmadığı (`disabled`) formüller, takma adlarıyla. Okunamıyorsa `nil`.
    static func parseDisabled(_ json: String) -> Set<String>? {
        struct Answer: Decodable {
            struct Formula: Decodable { let name: String; let aliases: [String]; let disabled: Bool }
            let formulae: [Formula]
        }
        guard let answer = try? JSONDecoder().decode(Answer.self, from: Data(json.utf8)) else { return nil }
        return Set(answer.formulae.filter(\.disabled).flatMap { [$0.name] + $0.aliases })
    }

    /// `Error: No available formula with the name "node@18". Did you mean…` → `node@18`
    static func missingFormula(_ error: String) -> String? {
        guard let start = error.range(of: "No available formula with the name \""),
              let end = error[start.upperBound...].firstIndex(of: "\"") else { return nil }
        return String(error[start.upperBound..<end])
    }

    struct Preview: Equatable {
        /// Değişecek HER paket: istenenler, bağımlılıkları ve onlara bağımlı olanlar.
        var packages: [Package] = []
        /// Hazır paketi olmayan, bu Mac'te derlenecek formüller.
        var builtFromSource: [String] = []
        /// İstenenlere bağlı olduğu için yükselecekler. brew bunların KENDİ bağımlılıklarını yazmaz, yükseltirken değiştirir.
        var dependents: [String] = []
    }

    /// `brew upgrade --dry-run` çıktısı: `==> Would upgrade 3 dependencies:` başlığının altında
    /// `xz  5.8.4 -> 5.8.5 (300KB)`, yeni gelecek paketlerde `libfoo 1.2 (300KB)`. Aynı biçimde
    /// başlayan `==> Would run `brew cleanup`…` paket listesi DEĞİLDİR.
    static func parsePreview(_ output: String) -> Preview {
        enum Section { case changes, dependents, source, none }
        var preview = Preview(), section = Section.none
        for line in output.components(separatedBy: .newlines) {
            if line.hasPrefix("==> ") {
                section = line.hasPrefix("==> Would upgrade ") || line.hasPrefix("==> Would install ")
                    ? (line.range(of: #" dependents?\b"#, options: .regularExpression) != nil ? .dependents : .changes)
                    : line.hasSuffix("from source") ? .source : .none
                continue
            }
            let words = line.split(separator: " ").map(String.init)
            guard let name = words.first else { continue }
            switch section {
            case .none: break
            case .source: preview.builtFromSource.append(name)
            case .changes, .dependents:
                if section == .dependents, words.count > 1, !preview.dependents.contains(name) { preview.dependents.append(name) }
                guard words.count > 1, !preview.packages.contains(where: { $0.name == name }) else { continue }
                if let arrow = words.firstIndex(of: "->"), arrow > 1, words.count > arrow + 1 {
                    preview.packages.append(Package(name: name, current: words[1..<arrow].joined(separator: " "),
                                                    latest: words[arrow + 1]))
                } else {
                    preview.packages.append(Package(name: name, current: "", latest: words[1]))
                }
            }
        }
        return preview
    }

    /// `brew deps --union` çıktısı — satır başına bir ad.
    static func parseDeps(_ output: String) -> Set<String> {
        Set(output.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty })
    }

    /// Başarısız bir brew komutunun kullanıcıya gösterilecek tek satırı.
    static func reason(output: String, error: String) -> String {
        let lines = (error + "\n" + output).components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard let line = lines.first(where: { $0.hasPrefix("Error: ") }) ?? lines.last else { return "" }
        return line.hasPrefix("Error: ") ? String(line.dropFirst(7)) : line
    }

    // MARK: Gruplama

    /// BRAMPP'ın YÖNETTİĞİ formül adları — servis kataloğundan türetilir, elle
    /// yazılmaz: katalog büyüdüğünde bu liste kendiliğinden büyür.
    static func managedNames(services: [Service]) -> Set<String> {
        Set(services.map { $0.brewName ?? $0.id })
    }

    /// Paketleri ikiye ayırır.
    ///
    /// `dependencies`, yönetilen formüllerin bağımlılıklarıdır (`brew deps --union`).
    /// Bunlar da "ilgili" sayılır: `apr-util` ya da `harfbuzz` kullanıcıya rastgele
    /// görünür, oysa `httpd`/`php` yükseltilirken zaten onlarla birlikte gelirler.
    /// Ayrı bir grupta göstermek, yükseltmenin neden başka paketlere dokunduğunu
    /// açıklar — gizlemek ise sürprize dönüşürdü.
    static func split(_ packages: [Package],
                      managed: Set<String>,
                      dependencies: Set<String>) -> (managed: [Package],
                                                     related: [Package],
                                                     other: [Package]) {
        var m: [Package] = [], r: [Package] = [], o: [Package] = []
        for p in packages {
            if managed.contains(p.formula) { m.append(p) }
            else if dependencies.contains(p.name) { r.append(p) }
            else { o.append(p) }
        }
        return (m, r, o)
    }

    // MARK: Hizmetler

    typealias Keg = PathConfig.Keg

    /// Hizmetin çalıştığı paketin listedeki satırı. brew önizlemede takma adı da yazabilir.
    static func update(for service: Service, keg: Keg, in packages: [Package]) -> Package? {
        let names = [keg.formula, service.brewName ?? service.id]
        return packages.first { names.contains($0.formula) }
    }

    /// Sürüm, hizmetin çizgisinde mi kalıyor? `php@8.5`, `php`in takma adıyken kurulduysa aynı
    /// paketi yükseltmek onu 8.6 yapar ve 8.5'i ORTADAN KALDIRIR — bu bir güncelleme değildir.
    static func staysOnLine(_ service: Service, version: String) -> Bool {
        let name = service.brewName ?? service.id
        guard let at = name.firstIndex(of: "@") else { return true }
        return version.hasPrefix("\(name[name.index(after: at)...]).")
    }

    /// Bu yükseltmeyle sürüm çizgisini kaybedecek ilk hizmet, engel olarak.
    static func replacement(by packages: [Package], services: [Service], kegs: [String: Keg]) -> Obstacle? {
        for service in services {
            guard let keg = kegs[service.id], let p = update(for: service, keg: keg, in: packages),
                  !staysOnLine(service, version: p.latest) else { continue }
            // Çalışan süreç ESKİ paketin adıyla kayıtlı: yeni paket kurulduktan sonra o adla durdurulamazdı.
            let install = "brew install \(service.brewName ?? service.id)"
            let command = service.type == .brewService ? "brew services stop \(keg.formula) && \(install)" : install
            return .replaces(service: service.name, package: keg.formula, version: p.latest, command: command)
        }
        return nil
    }

    /// Bu kurulumla sürüm çizgisini kaybedecek hizmet, engel olarak. Listedeki en yeni PHP, `php` paketinin takma adıdır:
    /// önceki sürüm o paketten kuruluysa brew yenisini yanına kurmaz, onu yükseltip ortadan kaldırır.
    static func replacement(byInstalling service: Service, services: [Service], kegs: [String: Keg]) -> Obstacle? {
        guard service.category == .php, service.id == services.last(where: { $0.category == .php })?.id,
              let keg = kegs.values.first(where: { $0.formula == "php" }) else { return nil }
        return replacement(by: [Package(name: "php", current: keg.version, latest: "\(service.id.dropFirst("php@".count)).0")], services: services, kegs: kegs)
    }

    /// `mariadb-upgrade` gerekiyor mu? Sunucu tablolarını kendisi uyarlamaz; gereken an, ilk iki
    /// sürüm sayısının değiştiği andır (13.0 → 13.1).
    static func tablesAreOlder(_ tables: String?, than installed: String) -> Bool {
        func line(_ version: String) -> [Int] { version.split(separator: ".").prefix(2).compactMap { Int($0) } }
        guard let tables else { return false }
        let old = line(tables), new = line(installed)
        return old.count == 2 && new.count == 2 && old.lexicographicallyPrecedes(new)
    }

    /// Yeni sürümün ayar dosyasını kabul edip etmediğini, ÇALIŞAN sunucuya dokunmadan söyleyen komut.
    static func configurationCheck(serviceID id: String, brewPrefix base: String) -> [String]? {
        let opt = "\(base)/opt/\(id)"
        switch id {
        case "httpd":                        return ["\(opt)/bin/httpd", "-t"]
        case "nginx":                        return ["\(opt)/bin/nginx", "-t"]
        case "mariadb":                      return ["\(opt)/bin/mariadbd", "--verbose", "--help"]
        case _ where id.hasPrefix("php@"):   return ["\(opt)/sbin/php-fpm", "-t"]
        default:                             return nil
        }
    }

    // MARK: Plan

    /// Yükseltmeden ÖNCE kullanıcıya gösterilen her şey.
    struct Plan: Identifiable {
        let id = UUID()
        /// `brew upgrade`e verilecek adlar. Boşsa paket güncellenmez, yalnızca MariaDB'nin
        /// tabloları kurulu sürüme uyarlanır.
        let names: [String]
        /// Onların ekrandaki karşılığı: `httpd` değil "Apache".
        var displayNames: [String] = []
        var packages: [Package] = []
        var builtFromSource: [String] = []
        /// Önizleme okunamadı: başka paketler de değişebilir.
        var isPartial = false
        /// Yeniden başlatılacak çalışan hizmetlerin adları.
        var restarts: [String] = []
        var includesMariaDB = false
        /// İstenmediği hâlde `names`e eklenenlerin ekrandaki adları: kullandıkları kütüphane değişiyor, yükseltilmezlerse açılmazlar.
        var added: [String] = []
        /// Açılamaz hâle gelecek ama yükseltilemeyenler.
        var casualties: [Casualty] = []
        /// Değişecek kütüphaneleri kullanan ama yeni paket okunamadığı için etkilenip etkilenmeyeceği bilinemeyenler.
        var unverified: [String] = []
        /// Varsa yükseltme BAŞLATILAMAZ.
        var obstacle: Obstacle?
    }

    struct Casualty: Equatable {
        let name: String
        /// Yenisi var ama kullanıcı sabitlemiş (`brew pin`); `false`: yenisi yok.
        let isPinned: Bool
        /// Bu paketi kullandığı için onunla birlikte açılamaz olacak hizmetler.
        var services: [String] = []
    }

    enum Obstacle: Equatable {
        case previewFailed(String)
        /// `service` bu paketten çalışıyor ve sürümü ortadan kalkacak; `command` onu kendi paketine geçirir.
        case replaces(service: String, package: String, version: String, command: String)
        case mariaDBUnreachable(String)
        /// Gereken bir paket sabitlenmiş (`brew pin`). brew onu isteyen paketi yükseltmez ama öbürlerini yükseltir: yarım kalırdı.
        case pinned(String)
    }
}
