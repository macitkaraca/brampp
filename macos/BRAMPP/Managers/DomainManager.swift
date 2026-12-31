import SwiftUI
import Combine
import AppKit

/// Uyarı kutusunu taşıyan model — `Identifiable` sayesinde `.alert(item:)` ile kullanılır.
struct AppAlert: Identifiable {
    let id   = UUID()
    let title:   String
    let message: String
}

/// Alan adı oluşturmanın NEDEN yapılmadığı. Çağıran, kullanıcıya gerçek sebebi söyleyebilsin
/// diye ayrı: MCP eskiden her başarısızlıkta "yönetici izni verilmemiş olabilir" diyordu —
/// ayrılmış bir ad ya da bozuk bir vhost için de.
enum AddDomainFailure: Equatable, Sendable {
    case brewMissing, invalidName, reservedName, duplicateName, invalidDocumentRoot, noFreePort
    /// /etc/hosts girişi yazılamadı ve atlanmadı — HİÇBİR ŞEY oluşturulmadı.
    case hostsNotWritten
    /// Site klasörü ya da vhost yazılamadı — oluşturma geri alındı.
    case siteFolder, vhost
}

/// Domain yönetimi — BaseManager'dan türetilir.
@MainActor
class DomainManager: BaseManager {

    @Published var domains:     [Domain]   = []
    @Published var activeAlert: AppAlert?  = nil
    /// ⌘N başka sekmedeyken basıldığında ContentView bu bayrağı diker; DomainsTabView
    /// görünür olunca tüketip "Yeni Alan Adı" sheet'ini açar (bildirim o an ekranda
    /// olmayan view'a ulaşamazdı).
    @Published var pendingOpenAddSheet: Bool = false

    private var usedPorts: Set<Int> = []
    private let mkcertManager = MkcertManager()
    /// Oluşturulmakta olan adlar (küçük harf). Kayıt artık hosts adımından SONRA
    /// yazıldığı için, parola penceresi açıkken aynı adla gelen ikinci bir istek
    /// (MCP, ikinci pencere) çift kayıt denetimini bu küme olmadan geçerdi.
    private var creatingNames: Set<String> = []
    /// Oluşturulmakta olan alan adlarının portları (kayıt id → port). Port denetimi ile
    /// kaydın eklenmesi arasında artık süresiz bekleyebilen hosts adımı var; bu arada
    /// ikinci bir oluşturma (MCP, yeniden açılan form) aynı boş portu alıp iki uygulamayı
    /// aynı porta bağlardı — ikincisi bağlanamaz ve site 502 verir.
    private var creatingPorts: [UUID: Int] = [:]

    /// AppState kurar (iki yönlü sahiplik olmasın diye `weak`).
    ///
    /// Alan adının vhost'u kaybolduğunda AÇIK KALMIŞ bir tünel tehlikeye dönüşür: tünel
    /// `127.0.0.1`'e bağlanıp `Host` başlığını taşıdığı için, vhost gidince istek artık
    /// hiçbir server bloğuyla eşleşmez ve VARSAYILAN vhost'a düşer. Sonuç, rastgele bir
    /// `*.trycloudflare.com` adresinin kullanıcının localhost kökünü internete açması olur
    /// (phpMyAdmin ve Adminer'i ayrıca `VHostTemplates.localBrowserOnly` korur). Bu yüzden
    /// vhost'a dokunan her yol önce paylaşımı kapatır.
    weak var tunnelManager: TunnelManager?
    /// Her updateDomain çağrısında domain başına artar — arka plandaki doğrulama Task'ı,
    /// kendi neslinden daha yeni bir çağrı başladıysa (kullanıcı tekrar düzenlediyse)
    /// bayat anlık görüntüsünü uygulamadan görevi bırakır.
    private var updateGenerations: [UUID: Int] = [:]
    /// Süren güncellemenin nesli ve vhost'u yazılmış SON kayıt. Arka arkaya iki kayıttan ikincisi geri alınırsa,
    /// hiç uygulanmamış birinciye değil buna dönülür.
    private var writtenRecords: [UUID: (generation: Int, record: Domain)] = [:]
    /// Kapatılan, açılan, adı değişen ya da silinen siteler. Hosts parolası dakikalarca beklenebilir; o sırada aynı
    /// siteye başka bir işlem girerse kapatılan site yayında kalır ya da kaydedilen ayar kaybolur.
    private var changingIDs: Set<UUID> = []
    /// Site meşgulken gelen ayarlar, geliş sırasıyla.
    private var waitingEdits: [UUID: [(edited: Domain, original: Domain)]] = [:]

    /// Süren işlem bitince sitenin GÜNCEL kaydı. Yeni ayar bunun üzerine kurulmalı: bekleyen iki kayıttan ikincisi
    /// eski kayıttan kurulunca birincisini siliyordu.
    func settled(_ id: UUID) async -> Domain? {
        while changingIDs.contains(id) { try? await Task.sleep(for: .milliseconds(50)) }
        return domains.first { $0.id == id }
    }

    /// Sıra gelince siteyi bu işleme ayırır ve GÜNCEL kaydını verir. Çağıran bitince `changingIDs`ten çıkarır.
    private func claim(_ id: UUID) async -> Domain? {
        guard let record = await settled(id) else { return nil }
        changingIDs.insert(id)
        return record
    }

    // MARK: - Dış Değişiklik İzleyici (MCP/CLI köprüsü)

    /// Application Support dizinini izleyen kaynak — domains.json BRAMPP dışından
    /// değiştirildiğinde arayüzün kendiliğinden tazelenmesini sağlar.
    private var dirWatcher: DispatchSourceFileSystemObject?
    /// domains.json'un KENDİSİNİ izleyen kaynak: yerinde yazımlar (truncate+write, touch)
    /// dizin olayı ÜRETMEZ — dizin izleyici yalnızca atomik değişimi (rename) görür.
    private var fileWatcher: DispatchSourceFileSystemObject?
    private var watcherDebounce: Task<Void, Never>?
    /// Diskteki domains.json'un bizim bildiğimiz son hali (kendi yazımımız veya son
    /// yüklediğimiz). İzleyici bununla karşılaştırır: farklı mtime = dış değişiklik.
    /// Not: izleyici uygulama ömrü boyunca yaşar — deinit'te iptal gerekmez (BaseManager'ın
    /// @MainActor deinit'i alt sınıfta nonisolated deinit'e de izin vermez).
    private var knownDomainsMtime: Date?

    /// Bir web sunucusunu (httpd/nginx) çalışır duruma getiren kanca — AppState tarafından
    /// ServiceManager.ensureWebServerRunning'e bağlanır. Domain eklenirken/başlatılırken
    /// bağlı sunucu durmuşsa otomatik başlatılır (yalnızca reload yerine). ServiceID → başarı.
    var ensureServiceRunning: ((String) async -> Bool)?
    /// Apache'yi durdurup başlatır, yanıt verene kadar bekler — AppState bağlar.
    var restartApache: (() async -> Bool)?

    /// Alan adının bağımlılık servislerini (varsa) uygulama başlamadan ÖNCE ayağa kaldırır.
    /// Örn. Node.js uygulaması MariaDB + Redis'e bağlıysa, ikisi çalışmadan uygulamayı
    /// başlatmak anlamsızdır — bağlantı hatalarıyla crash-loop'a girer.
    /// Bir alan adının bağımlılık servislerini SIRALI ve TEKİL olarak üretir.
    /// Saf fonksiyon — yan etkisi yok, doğrudan test edilebilsin diye ayrıldı.
    /// Sıra önemlidir: web sunucusu ilk, kullanıcının seçtiği DB/önbellek servisleri sonra.
    static func dependencyOrder(for domain: Domain, apacheCompanionAvailable: Bool) -> [String] {
        var deps: [String] = [domain.webServer.brewServiceID]
        // Nginx domaini bare URL (80/443) için Apache companion vhost'una da bağlıdır.
        if domain.webServer == .nginx, apacheCompanionAvailable {
            deps.append(WebServer.apache.brewServiceID)
        }
        deps.append(contentsOf: domain.serviceDependencies ?? [])
        // Kullanıcı web sunucusunu bağımlılık olarak da seçmiş olabilir → tekilleştir,
        // aksi halde aynı servis iki kez başlatılmaya çalışılır ve log tekrarlanır.
        var seen = Set<String>()
        return deps.filter { seen.insert($0).inserted }
    }

    func ensureDependencies(for domain: Domain) async {
        // Bağlı web sunucusu da bir bağımlılıktır ve İLK sırada gelir: ASP.NET Core,
        // Node.js ve Python uygulamaları Kestrel/Express/WSGI portunda dinler, dışarıya
        // yalnızca nginx/apache ters vekili üzerinden açılır. Sunucu durmuşsa uygulama
        // "çalışıyor" görünür ama site erişilemez — bu sessiz durum daha önce ancak
        // uygulama BAŞARIYLA ayağa kalktıktan sonra (reloadWebServer) fark ediliyordu.
        let deps = Self.dependencyOrder(
            for: domain,
            apacheCompanionAvailable: FileHelper.exists(PathConfig.httpdConf)
        )
        for dep in deps {
            // ensureServiceRunning sırayı garanti eder: kurulu mu → durum → başlat.
            // Kurulu değilse brew hiç çağrılmaz, net bir uyarı yazılır.
            let ok = await ensureServiceRunning?(dep) ?? false
            if ok {
                log(key: "log.dom.depReady", args: [dep], type: .info)
            } else {
                log(key: "log.dom.depStartFailed", args: [dep], type: .warning)
            }
        }
    }

    // MARK: - Persistence

    func loadDomains() {
        guard let data = FileHelper.readData(PathConfig.domainsJson) else { domains = []; return }
        do {
            let list = try JSONDecoder().decode(DomainList.self, from: data)
            // Ad doğrulaması yalnızca ekleme/yeniden adlandırmada yapılıyordu; dosya elle
            // düzenlenmiş veya eski bir sürümden migrate edilmişse kabuk metakarakteri
            // içeren bir ad buradan sızabilir. Bu adlar root ile çalışan /etc/hosts
            // komutlarına tırnak içinde gömüldüğünden yüklemede de elenmeli.
            // customDocumentRoot da AYNI denetimden geçer: bu değer hem web sunucusu
            // direktiflerinin içine hem de kabuk komutlarına gidiyor. Ekleme/güncelleme
            // sınırında doğrulanıyor ama diskteki dosya elle düzenlenmiş ya da eski bir
            // sürümden gelmiş olabilir — tek denetimsiz yol burasıydı.
            let validDomains = list.domains.filter { d in
                guard Self.isValidDomainName(d.name) else { return false }
                if let dr = d.customDocumentRoot, !dr.isEmpty, !Self.isValidDocumentRoot(dr) {
                    log(key: "log.dom.invalidDocRoot", args: [dr], type: .error)
                    return false
                }
                return true
            }
            let invalidCount = list.domains.count - validDomains.count
            domains = validDomains
            // YEDEK BURADA alınmalı: bir sonraki saveDomains() domains.json'u BUDANMIŞ
            // (bozuk kayıtları düşülmüş) listeyle ezer. Yedek o ezmeden sonra alınırsa
            // atlanan kayıtlar yedekte de bulunmaz — yedek mekanizmasının önlemeye
            // çalıştığı kayıp aynen gerçekleşirdi.
            if list.droppedCount > 0 || invalidCount > 0 {
                let backup = PathConfig.domainsJson + ".corrupt.bak"
                // Mevcut yedeğin ÜZERİNE yazma: o, İLK bozulma anının kopyasıdır.
                // Diskteki dosya bu noktada zaten budanmış olabilir; koşulsuz kopyalamak
                // orijinal (kurtarılabilir) içeriği kalıcı olarak kaybettirirdi.
                // Aynı desen: Core/AppSettings.swift (settings.json.corrupt.bak).
                if !FileHelper.exists(backup) {
                    FileHelper.copy(from: PathConfig.domainsJson, to: backup)
                }
                if list.droppedCount > 0 {
                    log(key: "log.dom.corruptRecordsSkipped", args: ["\(list.droppedCount)", backup], type: .warning)
                }
                if invalidCount > 0 {
                    log(key: "log.dom.invalidNamesSkipped", args: ["\(invalidCount)", backup], type: .warning)
                }
            }
            ensureApacheCompanions()    // Apache sonradan kurulduysa Nginx domainlerine bare URL desteği
            updateUsedPorts()
            // Diskle senkronuz — izleyici bu hali "dış değişiklik" sanmasın
            knownDomainsMtime = Self.mtime(of: PathConfig.domainsJson)
            log(key: "log.dom.loaded", args: ["\(domains.count)"], type: .info)
        } catch {
            // Dosya var ama tamamen çözülemedi — ÜZERİNE YAZMADAN önce yedekle,
            // aksi halde bir sonraki kaydetme tüm domainleri kalıcı olarak kaybettirir.
            let backup = PathConfig.domainsJson + ".corrupt.bak"
            // İlk bozulmanın kopyası korunur — üzerine yazma (yukarıdaki gerekçe)
            if !FileHelper.exists(backup) {
                FileHelper.copy(from: PathConfig.domainsJson, to: backup)
            }
            log(key: "log.dom.loadFailed", args: [error.localizedDescription], type: .error)
            log(key: "log.dom.corruptJsonBackedUp", args: [backup], type: .warning)
            domains = []
            // Bozuk dosyayla da diskle "senkron" sayılırız — aksi halde izleyici, dizine
            // yazan HER dosyada (ör. last-running-services.json) bozuk dosyayı yeniden
            // yükleyip sonsuz uyarı/yedek döngüsüne girerdi.
            knownDomainsMtime = Self.mtime(of: PathConfig.domainsJson)
        }
    }

    func saveDomains() {
        PathConfig.createRequiredDirectories()
        do {
            let data = try JSONEncoder().encode(DomainList(domains: domains))
            FileHelper.write(data, to: PathConfig.domainsJson)
            // Kendi yazımımızı dış değişiklik sanmamak için güncel mtime kaydedilir
            knownDomainsMtime = Self.mtime(of: PathConfig.domainsJson)
        } catch {
            log(key: "log.dom.saveFailed", args: [error.localizedDescription], type: .error)
        }
    }

    private static func mtime(of path: String) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
    }

    /// Application Support dizinini izlemeye başlar; domains.json dışarıdan (MCP aracı,
    /// CLI, elle düzenleme) değişirse listeyi diskten yeniden yükler. Kendi saveDomains
    /// yazımlarımız `knownDomainsMtime` karşılaştırmasıyla elenir.
    func startWatchingExternalChanges() {
        guard dirWatcher == nil else { return }
        PathConfig.createRequiredDirectories()
        let fd = open(PathConfig.appSupport, O_EVTONLY)
        guard fd >= 0 else {
            log(key: "log.dom.watcherStartFailed", args: [PathConfig.appSupport], type: .warning)
            return
        }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: .write, queue: .main)
        source.setEventHandler { [weak self] in
            // Handler ana kuyrukta çalışır ama derleyici bunu bilemez — MainActor'a atla
            Task { @MainActor [weak self] in
                self?.armFileWatcher()   // atomik değişimde eski vnode ölür — yenisine bağlan
                self?.scheduleExternalReloadCheck()
            }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        dirWatcher = source
        armFileWatcher()
    }

    /// domains.json vnode izleyicisini (yeniden) kurar. Dosya atomik yazımla değiştiğinde
    /// eski dosya tanıtıcısı ölü vnode'u gösterir — .delete/.rename olayında ve her dizin
    /// olayında yeniden bağlanmak gerekir. Dosya henüz yoksa sessizce vazgeçilir; ilk
    /// oluşturulma dizin olayı üreteceğinden orada tekrar denenir.
    private func armFileWatcher() {
        fileWatcher?.cancel()
        fileWatcher = nil
        let fd = open(PathConfig.domainsJson, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: [.write, .extend, .attrib, .delete, .rename], queue: .main)
        source.setEventHandler { [weak self] in
            let flags = source.data
            Task { @MainActor [weak self] in
                if flags.contains(.delete) || flags.contains(.rename) {
                    self?.armFileWatcher()
                }
                self?.scheduleExternalReloadCheck()
            }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        fileWatcher = source
    }

    /// Peş peşe gelen dosya olaylarını tek kontrole indirger (0.5 sn debounce).
    private func scheduleExternalReloadCheck() {
        watcherDebounce?.cancel()
        watcherDebounce = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            self?.reloadIfExternallyChanged()
        }
    }

    private func reloadIfExternallyChanged() {
        guard let diskMtime = Self.mtime(of: PathConfig.domainsJson) else { return }
        if let known = knownDomainsMtime, abs(diskMtime.timeIntervalSince(known)) < 0.001 { return }
        loadDomains()   // sonunda knownDomainsMtime'ı da tazeler
        refreshStatus()
        log(key: "log.dom.externallyChanged", type: .info)
    }

    // MARK: - Port

    private func updateUsedPorts() { usedPorts = Set(domains.compactMap { $0.port }) }

    func nextAvailablePort(for platform: Platform) -> Int? {
        let reserved = Set(creatingPorts.values)
        return platform.portRange?.first { !usedPorts.contains($0) && !reserved.contains($0) }
    }

    /// Bu portu BAŞKA bir domain kullanıyor mu? (`excluding`: düzenlenen domainin kendi id'si)
    /// Elle girilen portlar `nextAvailablePort`'tan geçmediğinden çakışma denetlenmezdi:
    /// iki domain aynı portu alırsa ikinci uygulama porta bağlanamaz ve site sessizce 502 verir.
    func isPortInUse(_ port: Int, excluding domainID: UUID? = nil) -> Bool {
        domains.contains { $0.port == port && $0.id != domainID }
            || creatingPorts.contains { $0.value == port && $0.key != domainID }
    }

    // MARK: - CRUD

    /// Geçerli bir host adı mı? — harf/rakam/nokta/tire; boşluk/tırnak/slash yasak.
    /// Geçersiz ad vhost dosyalarını ve root ile çalışan /etc/hosts komutlarını bozar.
    /// Document root olarak KABUL EDİLEBİLİR bir yol mu?
    ///
    /// Bu değer Apache `DocumentRoot "..."` / `<Directory "...">` ve nginx `root "...";`
    /// direktiflerinin İÇİNE çift tırnak arasında gömülüyor. Kaçış yeterli bir çözüm değil:
    /// nginx `$` karakterini config'te değişken olarak yorumlar ve kaçışı yoktur, satır sonu
    /// ise doğrudan yeni direktif enjekte eder. Bu yüzden tehlikeli karakterler SINIRDA
    /// reddedilir (klasör seçici zaten normal yolları üretir).
    static func isValidDocumentRoot(_ path: String) -> Bool {
        let p = path.trimmingCharacters(in: .whitespaces)
        guard !p.isEmpty, p.hasPrefix("/") else { return false }
        // " → direktifi kapatır, $ → nginx değişkeni, \ → kaçış, satır sonu → direktif enjeksiyonu,
        // ; ve { } → nginx blok sözdizimi
        //
        // Bu değer web sunucusu direktiflerinin YANI SIRA kabuk komutlarına da (start.sh,
        // kurulum script'leri) giriyor. Kabuk metakarakterleri de sınırda elenir:
        //   ` → komut ikamesi, | & ( ) → komut zincirleme ve alt kabuk, < > → yönlendirme.
        //
        // TEK TIRNAK BİLEREK SERBEST: gerçek macOS yollarında geçer (/Users/me/O'Brien/site)
        // ve kabuğa giden her yol Shell.quote'tan geçiyor — quote() tek tırnağı '\'' ile
        // doğru kaçırdığından yasaklamak meşru kullanımı kırmaktan başka işe yaramaz.
        let forbidden = CharacterSet(charactersIn: "\"$\\;{}\n\r\t`|&()<>")
        return p.rangeOfCharacter(from: forbidden) == nil
    }

    /// Verilen yolun bulunduğu birim büyük/küçük harfe DUYARLI mı?
    /// Case-only yeniden adlandırma kısayolu yalnızca DUYARSIZ birimlerde güvenlidir.
    static func volumeIsCaseSensitive(_ path: String) -> Bool {
        let url = URL(fileURLWithPath: path)
        let values = try? url.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
        return values?.volumeSupportsCaseSensitiveNames ?? false
    }

    /// BRAMPP'in ASLA yönetmemesi gereken host adları.
    ///
    /// `localhost` ve arkadaşları macOS'un stok /etc/hosts satırlarıdır ve SSL dizini
    /// (`ssl/localhost`) Apache + Nginx tarafından ORTAK kullanılır. Böyle bir domain
    /// eklenip sonra silinseydi: (a) removeFromHosts, root yetkisiyle sistemin
    /// `127.0.0.1 localhost` satırını silerdi, (b) removeDomain paylaşılan localhost SSL
    /// dizinini yok edip her iki sunucunun HTTPS'ini kırardı.
    static let reservedHostNames: Set<String> = [
        "localhost", "localhost.localdomain", "broadcasthost",
        "127.0.0.1", "0.0.0.0", "::1"
    ]

    /// Ad rezerve mi? (büyük/küçük harf duyarsız) — salt IP biçimleri de rezerve sayılır:
    /// bir IP'yi host adı gibi kaydetmek /etc/hosts satırlarını bozar.
    static func isReservedDomainName(_ name: String) -> Bool {
        let n = name.trimmingCharacters(in: .whitespaces).lowercased()
        if reservedHostNames.contains(n) { return true }
        // Salt IPv4 (1.2.3.4) — isValidDomainName deseni bunu "geçerli ad" sayıyor
        if n.range(of: "^[0-9]{1,3}(\\.[0-9]{1,3}){3}$", options: .regularExpression) != nil { return true }
        // Salt IPv6 / kısaltmaları — iki nokta üst üste içeren her şey
        if n.contains(":") { return true }
        return false
    }

    static func isValidDomainName(_ name: String) -> Bool {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty, n.count <= 253, !n.hasPrefix("."), !n.hasSuffix(".") else { return false }
        // Etiketler: harf/rakam ile başlayıp biten, arada tire olabilen; nokta ile ayrılır
        let pattern = "^([a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?)(\\.[a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?)*$"
        return n.range(of: pattern, options: .regularExpression) != nil
    }

    /// Alan adını oluşturur.
    ///
    /// **Önce /etc/hosts.** Ad çözülmüyorsa site tarayıcıda açılmaz; eskiden hosts en
    /// sonda yazılıyor ve parola iptal edilse bile alan adı "oluşturuldu" sayılıyordu.
    /// Artık hosts adımı başka HİÇBİR şeye dokunulmadan önce koşar: yazılamazsa (geçici
    /// sebeplerde — parola iptali, araya giren düzenleme — 3 denemeden sonra; okunamayan
    /// dosya ya da güvensiz dizin gibi kalıcı sebeplerde hemen) `onHostsFailure` sorulur — `true` ("atla ve devam et") oluşturmayı
    /// hosts girişi olmadan sürdürür, `false` ya da kanca yoksa (MCP) hiçbir şey
    /// oluşturulmadan vazgeçilir. Geriye ne kayıt ne dosya kalır.
    ///
    /// Bu sıra arayüzdeki sahte "bu ad zaten mevcut" uyarısını da kaldırır: kayıt
    /// parola penceresinden ÖNCE yazıldığında form, açık dururken kendi kaydını
    /// görüp adı alınmış sanıyordu.
    func addDomainDetailed(_ domain: Domain,
                           onHostsFailure: (@MainActor () async -> Bool)? = nil) async -> AddDomainFailure? {
        guard requireBrew(forKey: "log.op.domainCreate") else { return .brewMissing }

        // Domain adı geçerli mi? — boşluk/tırnak/slash içeren ad tüm vhost'ları ve
        // root ile çalışan /etc/hosts komutlarını bozar
        guard Self.isValidDomainName(domain.name) else {
            log(key: "log.dom.invalidName", args: [domain.name], type: .error)
            activeAlert = AppAlert(title: Localizer.shared.t("dom.alert.invalidName.title"),
                                   message: String(format: Localizer.shared.t("dom.alert.invalidName.msg"), domain.name))
            return .invalidName
        }

        // Sistem adı mı? — 'localhost' gibi bir kayıt silindiğinde macOS'un stok /etc/hosts
        // satırı ve Apache+Nginx'in ORTAK kullandığı localhost SSL dizini yok edilirdi.
        guard !Self.isReservedDomainName(domain.name) else {
            log(key: "log.dom.invalidName", args: [domain.name], type: .error)
            activeAlert = AppAlert(title: Localizer.shared.t("dom.alert.reservedName.title"),
                                   message: String(format: Localizer.shared.t("dom.alert.reservedName.msg"), domain.name))
            return .reservedName
        }

        // Aynı adla domain zaten var mı (ya da şu an oluşturuluyor mu)? — çift kayıt
        // vhost/hosts çakışmasına yol açar
        if domains.contains(where: { $0.name.lowercased() == domain.name.lowercased() })
            || creatingNames.contains(domain.name.lowercased()) {
            log(key: "log.dom.duplicateName", args: [domain.name], type: .error)
            activeAlert = AppAlert(title: Localizer.shared.t("dom.alert.duplicateName.title"),
                                   message: String(format: Localizer.shared.t("dom.alert.duplicateName.msg"), domain.name))
            return .duplicateName
        }

        var domain = domain   // SSL başarısız olursa sslEnabled'ı düşürebilmek için mutable

        // Ayarlar'daki özel Sites klasörü: varsayılandan farklıysa, yol OLUŞTURMA ANINDA
        // domain'e sabitlenir (customDocumentRoot). Böylece ayar sonradan değişse bile
        // mevcut domainlerin klasörleri kaymaz — yalnızca YENİ domainler yeni konuma gider.
        if domain.customDocumentRoot == nil {
            let base = AppSettings.load().sitesPath
            if !base.isEmpty, base != PathConfig.sites {
                domain.customDocumentRoot = "\(base)/\(domain.name)"
            }
        }

        // Document root config direktiflerine gömüldüğünden sınırda doğrulanır
        if let dr = domain.customDocumentRoot, !Self.isValidDocumentRoot(dr) {
            log(key: "log.dom.invalidDocRoot", args: [dr], type: .error)
            isLoading = false
            return .invalidDocumentRoot
        }

        // Port çakışması yedek kontrolü: sheet'ler artık engelliyor ama içe aktarma gibi
        // yollar o doğrulamadan geçmez. İki domain aynı portu alırsa ikinci uygulama porta
        // bağlanamaz ve site sessizce 502 verir — sessiz çakışma yerine boş port ata.
        if let p = domain.port, isPortInUse(p, excluding: domain.id) {
            guard let free = nextAvailablePort(for: domain.platform) else {
                log(key: "log.dom.noFreePort", args: ["\(p)", domain.name], type: .error)
                isLoading = false
                return .noFreePort
            }
            log(key: "log.dom.portReassigned", args: ["\(p)", domain.name, "\(free)"], type: .warning)
            domain.port = free
        }

        isLoading = true
        log(key: "log.dom.creating", args: [domain.name], type: .command)

        let key = domain.name.lowercased()
        let domainID = domain.id
        creatingNames.insert(key)
        changingIDs.insert(domainID)        // kayıt sonda BAŞTAKİ kopyayla yazılır: o arada gelen kapatma ya da ayar ezilirdi
        if let p = domain.port { creatingPorts[domainID] = p }
        defer {
            creatingNames.remove(key)
            changingIDs.remove(domainID)
            creatingPorts[domainID] = nil
        }

        // ── 1) /etc/hosts — HER ŞEYDEN ÖNCE ──
        // Parola penceresi süresiz bekleyebilir; o sırada diskte bu ada ait hiçbir şey
        // yoktur. Çıkılırsa ya da vazgeçilirse geride toplanacak bir şey kalmaz.
        // Önceden hiç satırı yoksa satırları BU çağrı ekliyor demektir — yarıda kalırsa
        // yalnızca o zaman geri alınır. Kullanıcının elle yazdığı satıra dokunulmaz.
        let name = domain.name
        let hadNoHostsLine = await Task.detached(priority: .userInitiated) {
            HostsFile.read().map {
                HostsFile.missingAddresses($0.text, name: name).count == HostsFile.loopbacks.count
            } ?? false
        }.value
        let hostsOK = await addToHosts(domain.name)
        if !hostsOK {
            // Soru YALNIZCA soracak biri varsa günlüğe yazılır — MCP yolunda kimse sorulmaz.
            var skip = false
            if let ask = onHostsFailure {
                log(key: "log.dom.hostsFailedAsk", args: [domain.name], type: .warning)
                skip = await ask()
            }
            guard skip else {
                log(key: "log.dom.createCancelledNoHosts", args: [domain.name], type: .warning)
                isLoading = false
                return .hostsNotWritten
            }
        }

        // ── 2) Kayıt ──
        // Dosyalardan ÖNCE yazılır: arada çıkılırsa BRAMPP'ın hiç bilmediği bir alan
        // adının klasörü, sertifikası ve vhost'u kalırdı. Sıra ayrıca
        // `createVHostConfigLocked`in "kayıt hâlâ duruyor mu" denetimi için ZORUNLU: o
        // denetim silinen bir alan adının vhost'unun geri yazılmasını engelliyor ve kaydı
        // sonda yazmak, oluşturmanın kendi yazımını da engellerdi.
        domains.append(domain)
        updateUsedPorts()
        saveDomains()

        /// Oluşturma yarıda kalırsa kaydı ve BU ÇAĞRININ eklediği hosts satırlarını geri
        /// al — yoksa dosyasız bir kayıt ya da hiçbir alan adına ait olmayan satırlar
        /// kalırdı. Hosts temizliği tek denemedir: başarısızlığın üstüne üç parola
        /// penceresi açmak orantısız; kalan satır zararsızdır (adı 127.0.0.1'e çözer).
        func abandon() async {
            domains.removeAll { $0.id == domain.id }
            updateUsedPorts()
            saveDomains()
            if hostsOK && hadNoHostsLine { await removeFromHosts(domain.name, attempts: 1) }
            isLoading = false
        }

        guard createSiteFolder(for: domain) else { await abandon(); return .siteFolder }

        if domain.sslEnabled {
            if !(await createSSLCertificate(for: domain)) {
                // Sertifika yoksa SSL bloğu Apache/Nginx'i çökertir — domaini SSL'siz yap
                log(key: "log.dom.sslFailedHttpOnly", type: .warning)
                domain.sslEnabled = false
                domain.redirectHTTPToHTTPS = false
            }
        }

        await ensureApacheRules()
        _ = await prepareHTTP2(for: &domain)
        guard await createVHostConfig(for: domain) else { await abandon(); return .vhost }

        // .brampp.json yaz (backend platformlar için)
        writeConfigFiles(for: domain)

        // Bağımlılık servisleri (MariaDB/PostgreSQL/Redis…) — PHP siteleri de dahil:
        // site ilk açılışta DB'ye bağlanamayıp hata sayfası göstermesin.
        await ensureDependencies(for: domain)

        // Bağlı web sunucusu durmuşsa otomatik başlat + reload (yeni domain hemen erişilebilsin)
        await reloadWebServer(for: domain, autoStart: true)

        // Kayıt ZATEN eklendi; burada yalnızca oluşturma sırasında DEĞİŞEN alanlar
        // işlenir — sertifika üretilemediyse `sslEnabled` yukarıda false'a çekiliyor ve
        // kayıt bunu yansıtmazsa arayüz HTTPS varmış gibi gösterirdi.
        if let i = domains.firstIndex(where: { $0.id == domain.id }) {
            domains[i] = domain
            updateUsedPorts()
            saveDomains()
        }

        if hostsOK {
            log(key: "log.dom.created", args: [domain.name], type: .success)
            log(key: "log.dom.url", args: [domain.url], type: .info)
        } else {
            // Kullanıcı "atla ve devam et" dedi — oluşturuldu, hosts girişi eksik.
            // Ayrı bir uyarı kutusu AÇILMAZ: karar az önce verildi.
            log(key: "log.dom.createdNoHosts", args: [domain.name], type: .warning)
            log(key: "log.dom.hostsManualHint", args: [domain.name, domain.name], type: .info)
        }
        isLoading = false
        return nil
    }

    /// `addDomainDetailed`in yalnızca başarıyı soran hâli — arayüz bunu kullanır.
    func addDomain(_ domain: Domain,
                   onHostsFailure: (@MainActor () async -> Bool)? = nil) async -> Bool {
        await addDomainDetailed(domain, onHostsFailure: onHostsFailure) == nil
    }

    /// Alan adının açık paylaşımı varsa kapatır. Vhost DEĞİŞMEDEN ÖNCE çağrılmalı —
    /// aradaki her an, adresin varsayılan siteyi yayınladığı bir penceredir.
    ///
    /// Yeniden adlandırmada ESKİ adla çağrılır: tünel kaydı eski adla saklandığı için
    /// yeni adla arayan (arayüz rozeti dahil) onu bir daha bulamaz ve kullanıcı çalışan
    /// tüneli durduramaz hâle gelir.
    /// - Returns: paylaşım artık KAPALI ise `true`. Açık paylaşım yoksa da `true` —
    ///   çağıran için anlamlı olan "bu adres artık dışarıya açık değil" bilgisidir.
    @discardableResult
    private func stopShareBeforeVHostChange(_ name: String) async -> Bool {
        guard let tunnelManager, tunnelManager.tunnel(for: name) != nil else { return true }
        // SONUÇ YOK SAYILMAZDI ve başarı KOŞULSUZ loglanıyordu: tünel süreci ölmese bile
        // "paylaşım kapatıldı" yazıyordu. `stop` tam da bunu ayırt etmek için Bool döner.
        guard await tunnelManager.stop(domainName: name) else { return false }
        log(key: "log.dom.shareStoppedWithDomain", args: [name], type: .warning)
        return true
    }

    func removeDomain(_ domain: Domain) async {
        guard let domain = await claim(domain.id) else { return }
        defer { changingIDs.remove(domain.id) }
        isLoading = true
        log(key: "log.dom.deleting", args: [domain.name], type: .command)

        // Uçuştaki `updateDomain` görevinin neslini GEÇERSİZ KIL. Aşağıda dört `await`
        // var — `removeFromHosts` yönetici parolası isteyebilir, yani pencere saniyeler
        // sürebilir — ve o süre boyunca eski görev uyanıp silinen alan adının vhost'unu
        // GERİ YAZARDI. `setDomainEnabled` ile `renameDomain` tam bu nedenle aynı
        // korumayı taşıyor; silme yolunda eksikti.
        // PAYLAŞIM ÖNCE KAPANIR, kayıt HENÜZ DÜŞMEDEN.
        //
        // Sıra eskiden tersti ve sonuç da yok sayılıyordu. Tünel kapanmazsa şu oluyordu:
        // kayıt siliniyor, vhost siliniyor, ama cloudflared hâlâ koşuyor — yani herkese
        // açık adres artık bu alan adını değil, VARSAYILAN SİTEYİ yayınlıyor. Üstelik
        // tünel kaydı alan adına bağlı olduğundan kullanıcı onu arayüzden bir daha
        // durduramıyor. Kapatılamayan bir paylaşımın üstüne silme yapılmaz.
        guard await stopShareBeforeVHostChange(domain.name) else {
            log(key: "log.dom.shareStopFailedAbort", args: [domain.name], type: .error)
            isLoading = false
            return
        }

        updateGenerations[domain.id, default: 0] += 1
        // Kayıt da şimdi düşer: `await`ler boyunca domain listede durmaya devam
        // etseydi, o sırada koşan başka bir akış onu hâlâ var sayardı.
        domains.removeAll { $0.id == domain.id }
        updateUsedPorts()
        saveDomains()

        // Çalışan uygulama sürecini durdur (hayalet process kalmasın)
        if [Platform.python, .nodejs, .dotnet].contains(domain.platform) {
            await NativeProcessManager.stop(domain: domain)
            // Application Support/processes/{name}/ — start.sh, app.pid, app.log, .brampp.json
            FileHelper.remove(PathConfig.processDir(domain: domain.name))
        }

        FileHelper.remove(domain.vhostConfigPath)
        // PAYLAŞILAN localhost SSL dizini silinmez: Apache + Nginx varsayılan vhost'ları
        // (ve phpMyAdmin/Adminer) aynı sertifikayı kullanır — silinirse ikisinin de HTTPS'i
        // kırılır. Rezerve adlar artık sınırda reddediliyor; bu, ESKİ kayıtlar için ağ.
        let sslDir = PathConfig.sslDirPath(for: domain.name)
        if !PathConfig.isSharedLocalhostSSLDir(sslDir) {
            FileHelper.remove(sslDir)
        }
        // Nginx domainleri için yazılmış Apache companion vhost'u da temizle
        if domain.webServer == .nginx {
            FileHelper.remove(apacheCompanionPath(for: domain.name))
        }

        // Web sunucusu logları. Vhost'lar bunları alan adı başına yazıyor ama silme
        // yolu hiç dokunmuyordu: her silinen alan adı arkasında iki-dört dosya
        // bırakıyordu ve adı bir daha kullanılmadıkça hiçbir şey onları toplamıyordu.
        // Dördü birden silinir — gerekçesi Domain.allLogPaths'te.
        for path in domain.allLogPaths { FileHelper.remove(path) }

        // Tünel izleri. `TunnelManager.stop` log dosyasını BİLEREK bırakır (paylaşım
        // bitince kullanıcı ne olduğuna bakabilsin diye) ve yalnızca .pid'i siler.
        // Ama alan adının kendisi gidiyorsa o kaydın bakılacağı bir bağlam kalmaz.
        FileHelper.remove(PathConfig.tunnelLog(domain: domain.name))
        FileHelper.remove(PathConfig.tunnelPid(domain: domain.name))

        // SONUÇ YOK SAYILMAZ: başarısızlıkta /etc/hosts'ta bu ada bir satır kalır ve
        // kayıt artık silindiği için hiçbir akış onu bir daha aramaz — sessizce
        // kalıcı olur. En azından kullanıcı bunu görmeli.
        if await removeFromHosts(domain.name) == false {
            log(key: "log.dom.hostsRemoveFailed", args: [domain.name], type: .error)
        }
        // autoStart:false — silmede durmuş sunucuyu ayağa kaldırmaya gerek yok.
        // (nginx dalı companion nedeniyle Apache'yi de yeniler; ayrı çağrı gerekmez.)
        await reloadWebServer(for: domain)

        // Nesil sayacı artık boşuna yer tutuyor. EN SONDA düşer: neslini okuyan her
        // `await` bitmiş olmalı, yoksa uçuştaki bir görev sayacı sıfırdan yeniden
        // yaratıp kendini geçerli sanardı.
        updateGenerations.removeValue(forKey: domain.id)

        log(key: "log.dom.deleted", args: [domain.name], type: .success)
        isLoading = false
    }

    /// - Parameter original: düzenlemenin BAŞLADIĞI kayıt. Verilirse yalnızca ona göre değişen alanlar yazılır; o arada
    ///   başka yoldan yapılan değişiklik yerinde kalır.
    func updateDomain(_ edited: Domain, since original: Domain? = nil) {
        guard let i = domains.firstIndex(where: { $0.id == edited.id }) else { return }
        guard !changingIDs.contains(edited.id) else {
            waitingEdits[edited.id, default: []].append((edited, original ?? domains[i]))
            guard waitingEdits[edited.id]?.count == 1 else { return }       // sırayı ilk gelen bekler, hepsi birlikte uygulanır
            Task {
                let latest = await settled(edited.id), edits = waitingEdits.removeValue(forKey: edited.id) ?? []
                if let latest { updateDomain(edits.reduce(latest) { $1.edited.applyingChanges(since: $1.original, to: $0) }) }
            }
            return
        }
        // Ad ve etkinlik buradan değişmez: Düzenle penceresi açıkken kapatılan site, pencerenin eski kopyasıyla geri dönerdi.
        let record = domains[i]
        let domain = { var d = original.map { edited.applyingChanges(since: $0, to: record) } ?? edited; d.name = record.name; d.isEnabled = record.isEnabled; return d }()
        // Document root VHost direktiflerine tırnak arasında gömülür — addDomain ile aynı
        // sınır doğrulaması burada da yapılmalı (aksi halde config enjeksiyonu/bozulması).
        if let dr = domain.customDocumentRoot, !Self.isValidDocumentRoot(dr) {
            log(key: "log.dom.invalidDocRootUpdate", args: [dr], type: .error)
            return
        }
        // PHP sürümü DEĞİŞTİYSE yeni sürümün FPM servisi çalışmıyor olabilir —
        // vhost yeni porta (:908x) proxy'leyeceğinden site 502'ye düşerdi.
        // Yeni sürümün FPM'ini otomatik başlat (zaten çalışıyorsa hızla geçer).
        // Doğrulama başarısız olursa geri dönülecek anlık görüntü (vhost geri alınırsa
        // modelin de geri alınması gerekir — aksi halde domains.json yeni ayarları iddia
        // ederken sunucu ESKİ config'i servis eder).
        let last = updateGenerations[domain.id] ?? 0
        let previous = writtenRecords[domain.id].flatMap { $0.generation == last ? $0.record : nil } ?? domains[i]
        let oldPHP = previous.phpVersion
        let generation = last + 1
        updateGenerations[domain.id] = generation
        writtenRecords[domain.id] = (generation, previous)
        domains[i] = domain
        // Document root değiştirilmiş olabilir — web sunucusu var olmayan dizinde başlamaz
        FileHelper.createDirectory(domain.sitePath)
        // Config dosyalarını güncelle (start.sh + .brampp.json)
        writeConfigFiles(for: domain)
        // Port değişmiş olabilir — sonraki port önerisinin çakışmaması için güncelle
        updateUsedPorts()
        saveDomains()
        // NOT: "güncellendi" başarı logu buradan KALDIRILDI. VHost doğrulaması aşağıdaki
        // Task'ta yapılıyor; başarı önceden loglanırsa doğrulama config'i geri aldığında
        // kullanıcı "güncellendi" görür ama diskteki vhost ESKİ içerikte kalır.
        // VHost yeniden üretimi (doğrulamalı) + reload @MainActor'ı bloke etmesin — arka planda
        Task {
            // DEVRE DIŞI domainin vhost'u YENİDEN ÜRETİLMEZ. setDomainEnabled(false) onu
            // bilerek kaldırmıştı; burada yeniden yazmak domaini tekrar servis edilir hale
            // getirir ama isEnabled=false kaldığından UI "devre dışı" göstermeye devam eder
            // (üstelik /etc/hosts girişi de yok). Ayarlar yine de kaydedildi; tekrar
            // etkinleştirildiğinde setDomainEnabled(true) vhost'u güncel ayarlarla üretir.
            guard domain.isEnabled else {
                log(key: "log.dom.savedWhileDisabled", args: [domain.name], type: .info)
                return
            }

            // SSL yeni açıldıysa ve sertifika yoksa üret. Üretilemezse addDomain ile aynı
            // davranış: HTTP'ye düş — aksi halde vhost var olmayan sertifikaya işaret eder,
            // doğrulama TÜM güncellemeyi geri alır ve kullanıcının diğer değişiklikleri de
            // sessizce kaybolurdu.
            var current = domain
            if current.sslEnabled, await sslCertNeedsRenewal(current.sslCertPath) {
                if !(await createSSLCertificate(for: current)) {
                    current.sslEnabled = false
                    current.redirectHTTPToHTTPS = false
                    // Sertifika üretimi (mkcert) saniyeler sürebilir — bu sırada kullanıcı
                    // YENİ bir düzenleme kaydetmiş olabilir. Model ve disk yalnızca nesil
                    // hâlâ bizimken düşürülür; aksi halde yeni kaydın SSL tercihi ezilirdi.
                    if updateGenerations[current.id] == generation,
                       let j = domains.firstIndex(where: { $0.id == current.id }) {
                        domains[j].sslEnabled = false
                        domains[j].redirectHTTPToHTTPS = false
                        saveDomains()
                    }
                    log(key: "log.dom.sslFailedUpdateHttp", args: [current.name], type: .warning)
                }
            }

            // Paylaşım eski kapıya bağlıdır: site oradan kalkınca adres varsayılan siteyi yayınlardı.
            // Parola kuralı da site klasörüne bağlıdır.
            let hasPassword = tunnelManager?.tunnel(for: current.name)?.rule != nil
            if previous.sslEnabled != current.sslEnabled || previous.webServer != current.webServer
                || (hasPassword && previous.sitePath != current.sitePath) {
                guard await stopShareBeforeVHostChange(current.name) else {
                    if updateGenerations[current.id] == generation { await rollBack(to: previous) }
                    log(key: "log.dom.shareStopFailedUpdate", args: [current.name], type: .error)
                    return
                }
            }
            // Havuzlar yazılmadan önce: çalışan PHP yeni havuzu hemen yükler.
            if current.platform == .php, let newPHP = current.phpVersion, newPHP != oldPHP {
                _ = await ensureServiceRunning?(newPHP.brewService)
            }

            // Kullanıcı Düzenle'den yeni bir DB/önbellek bağımlılığı eklemiş olabilir → başlat
            await ensureDependencies(for: current)

            if !(await prepareHTTP2(for: &current)), updateGenerations[current.id] == generation,
               let j = domains.firstIndex(where: { $0.id == current.id }) {
                domains[j].http2Enabled = false
                saveDomains()
            }

            // await'ler sırasında domain silinmiş, devre dışı bırakılmış veya YENİDEN
            // düzenlenmiş olabilir — bayat anlık görüntüyle vhost yazmak daha yeni ayarları
            // ezerdi. Nesil değiştiyse daha yeni updateDomain devrede: onun Task'ı uygular.
            guard domains.contains(where: { $0.id == current.id && $0.isEnabled }),
                  updateGenerations[current.id] == generation else { return }

            let vhostResult = await createVHostConfigResult(for: current) { updateGenerations[current.id] == generation }
            if vhostResult != .failed { writtenRecords[current.id]?.record = current }
            // configtest saniyeler sürer — bu sırada daha yeni bir kayıt geldiyse bu Task'ın
            // sonucu artık geçersizdir: ne geri alma ne "güncellendi" logu. Aksi halde geri
            // alma, kullanıcının az önce kaydettiği YENİ düzenlemeyi previous'a ezerdi.
            guard updateGenerations[current.id] == generation else { return }

            if vhostResult == .failed {
                // Doğrulama vhost'u ESKİ içeriğine geri aldı → modeli ve config dosyalarını da geri al.
                await rollBack(to: previous)
                await prunePHPPools()
                log(key: "log.dom.updateRolledBack", args: [current.name], type: .error)
                activeAlert = AppAlert(
                    title:   "Güncelleme Geri Alındı",
                    message: "'\(current.name)' için yeni yapılandırma doğrulanamadı. Önceki ayarlar geri yüklendi; ayrıntılar konsol panelinde."
                )
                return
            }
            writtenRecords[current.id] = nil
            log(key: "log.dom.updated", args: [current.name], type: .success)
            await reloadWebServer(for: current, autoStart: true)

            // Backend uygulaması ÇALIŞIYORSA yeni ayarlarla (port/komut/env) yeniden başlat —
            // aksi halde değişiklikler ancak elle yeniden başlatınca etkili olurdu.
            if [Platform.nodejs, .python, .dotnet].contains(current.platform),
               await NativeProcessManager.isRunning(domain: current) {
                log(key: "log.dom.restartingAfterUpdate", args: [current.name], type: .command)
                if current.platform == .python {
                    await startPythonApp(domain: current)   // ensureEnvironment + start (önce stop)
                } else {
                    await startNativeApp(domain: current)   // .NET proje kontrolü + start (önce stop)
                }
            }
        }
    }

    /// Kaydı ve uygulama dosyalarını diskteki vhost'un hâline döndürür. Alan adı bu arada silinmiş olabilir.
    private func rollBack(to previous: Domain) async {
        let written = writtenRecords.removeValue(forKey: previous.id)?.record ?? previous
        guard let i = domains.firstIndex(where: { $0.id == previous.id }) else { return }
        domains[i] = written
        writeConfigFiles(for: written)
        updateUsedPorts()
        saveDomains()
        // Bir önceki güncelleme vhost'unu yazmış, yükletmeyi buna bırakmış olabilir. Dosya yerinde değilse yükletilmez:
        // web sunucusu değişimi geri alınıyordur ve site, dosyası geri gelene kadar eski ayarla açık kalmalı.
        if FileHelper.exists(written.vhostConfigPath) { await reloadWebServer(for: written) }
    }

    // MARK: - Etkinleştir / Devre Dışı Bırak

    /// Domaini silmeden geçici olarak devre dışı bırakır veya tekrar etkinleştirir.
    /// Devre dışı: çalışan uygulama durdurulur, vhost (+ companion) ve /etc/hosts girişi
    /// KALDIRILIR — ama domains.json kaydı ve site klasörü/dosyaları KORUNUR.
    /// Etkin: vhost + hosts yeniden üretilir (sanki yeni ekleniyormuş gibi).
    ///
    /// - Returns: /etc/hosts satırları istenen hâldeyse `true`. İşlemin KENDİSİNİN
    ///   yapılıp yapılmadığını söylemez — onu kayıttaki `isEnabled` söyler. Hosts hatası
    ///   işlemi geri almaz ama gizlenmez de: satırı olmayan alan adı etkin görünür,
    ///   tarayıcıda açılmaz.
    @discardableResult
    func setDomainEnabled(_ domain: Domain, enabled: Bool) async -> Bool {
        guard let domain = await claim(domain.id) else { return true }
        defer { changingIDs.remove(domain.id) }
        guard domain.isEnabled != enabled else { return true }
        var hostsOK = true

        isLoading = true
        // Devam eden bir updateDomain doğrulaması varsa nesli ilerlet: onun geri alması
        // (previous anlık görüntüsü) buradaki isEnabled değişikliğini geri çevirirdi.
        updateGenerations[domain.id, default: 0] += 1
        var updated = domain
        updated.isEnabled = enabled

        if enabled {
            log(key: "log.dom.enabling", args: [domain.name], type: .command)

            // Sertifika dışarıdan silinmiş ya da mkcert CA sıfırlanmış olabilir. Var olmayan
            // sertifikaya işaret eden bir SSL bloğu Apache/Nginx'i komple başlatmaz — bu yüzden
            // addDomain ile AYNI davranış: önce yeniden üret, olmuyorsa HTTP'ye düş.
            if updated.sslEnabled, await sslCertNeedsRenewal(updated.sslCertPath) {
                if !(await createSSLCertificate(for: updated)) {
                    log(key: "log.dom.sslFailedEnableHttp", type: .warning)
                    updated.sslEnabled = false
                    updated.redirectHTTPToHTTPS = false
                }
            }

            _ = await prepareHTTP2(for: &updated)
            // Vhost yazılamazsa etkinleştirme TAMAMLANMIŞ SAYILMAZ: aksi halde domains.json
            // isEnabled=true derken ortada vhost olmaz ve domain sessizce servis edilmez.
            guard await createVHostConfig(for: updated) else {
                log(key: "log.dom.enableFailed", args: [domain.name], type: .error)
                isLoading = false
                return hostsOK
            }
            // İndeks await'lerden ÖNCE çözülemez — arada domain silinirse bayat pozisyonel
            // indeks YANLIŞ kaydı ezer. Yazımdan hemen önce id ile yeniden çözülür.
            guard let idx = domains.firstIndex(where: { $0.id == domain.id }) else {
                isLoading = false
                return hostsOK
            }
            domains[idx] = updated
            saveDomains()
            await ensureDependencies(for: updated)
            await reloadWebServer(for: updated, autoStart: true)
            // EN SONDA: yönetici parolası dakikalarca beklenebilir, site o süre yüklenmemiş kalmasın.
            hostsOK = await addToHosts(updated.name)
            log(key: "log.dom.enabled", args: [domain.name], type: .success)
            if !hostsOK {
                activeAlert = AppAlert(title: Localizer.shared.t("dom.hostsFailed.title"),
                                       message: String(format: Localizer.shared.t("dom.hostsFailed.enableMsg"), domain.name))
            }
        } else {
            log(key: "log.dom.disabling", args: [domain.name], type: .command)
            // Devre dışı bırakmak da vhost'u siliyor — silmeyle AYNI tehlike, o yüzden
            // AYNI koruma. Sonuç yok sayılıyordu: cloudflared SIGKILL'den sağ çıktığında
            // bile vhost siliniyor, herkese açık adres yayında kalıp varsayılan siteyi
            // (phpMyAdmin ve Adminer dâhil) sunmaya başlıyordu.
            guard await stopShareBeforeVHostChange(domain.name) else {
                log(key: "log.dom.shareStopFailedDisable", args: [domain.name], type: .error)
                isLoading = false
                return hostsOK
            }
            // Çalışan backend'i durdur (arka planda ghost süreç kalmasın)
            if [Platform.nodejs, .python, .dotnet].contains(domain.platform) {
                await NativeProcessManager.stop(domain: domain)
            }
            // SONUÇLAR YOK SAYILMAZ. İkisi de `Bool` döndürüyor ve ikisi de atılıyordu:
            // vhost silinemediyse site YAYINDA KALIYOR ama kayıt "devre dışı" yazılıyor
            // ve arayüz kapalı gösteriyordu. Kullanıcı bir alan adını kapatıyorsa niyeti
            // "artık sunulmasın"dır; kapanmadığını söylememek en kötü sessizlik.
            var teardownOK = FileHelper.remove(domain.vhostConfigPath)
            if domain.webServer == .nginx {
                teardownOK = FileHelper.remove(apacheCompanionPath(for: domain.name)) && teardownOK
            }
            guard teardownOK else {
                log(key: "log.dom.disableVHostRemoveFailed", args: [domain.name], type: .error)
                isLoading = false
                return hostsOK
            }

            // KAYIT DOSYALARDAN SONRA — `addDomain`in TERSİ, ve bilerek.
            //
            // Oradaki tehlike "dosyaları olan ama kaydı olmayan alan adı"ydı. Burada yönler
            // asimetrik: kayıt "etkin" derken vhost yoksa kullanıcı açık sanır ve site 404
            // verir (kafa karıştırıcı); kayıt "devre dışı" derken vhost DURUYORSA kullanıcı
            // kapalı sanır ama site HÂLÂ YAYINDADIR — kapatma sebebi bir şeyi gizlemekse
            // bu çok daha kötüdür. Bu yüzden yıkım gerçekten bitmeden kayıt "kapalı" demez.
            guard let idx = domains.firstIndex(where: { $0.id == domain.id }) else {
                isLoading = false
                return hostsOK
            }
            domains[idx] = updated
            saveDomains()
            // Kaldırılan vhost için web sunucusunu yenile (durmuş sunucuyu ayağa kaldırma)
            await reloadWebServer(for: domain)
            // hosts girişi EN SONDA ve AYRI ele alınır: yönetici parolası beklenirken site yayında kalmasın.
            // Satırın kalması devre dışı bırakmayı ENGELLEMEZ, yalnızca ad 127.0.0.1'e çözülmeye
            // devam eder; ama sessiz de geçilmez — kayıt silindikten sonra o satırı kimse aramaz.
            hostsOK = await removeFromHosts(domain.name)
            if !hostsOK {
                log(key: "log.dom.disabledHostsLeft", args: [domain.name], type: .warning)
            }
            log(key: "log.dom.disabled", args: [domain.name], type: .success)
        }
        refreshStatus()
        isLoading = false
        return hostsOK
    }

    // MARK: - Rename

    /// Domaini yeniden adlandırır: bir domainin sahip olduğu TÜM artefaktları taşır/yeniden üretir.
    ///   1. vhost config (+ Nginx için Apache companion)
    ///   2. SSL sertifikası — mkcert host'a özeldir, YENİDEN ÜRETİLİR (taşınamaz)
    ///   3. /etc/hosts girişi (eski sil, yeni ekle)
    ///   4. process dizini (start.sh/app.log/.brampp.json) — taşınır, start.sh yeniden üretilir
    ///   5. site klasörü — yalnızca VARSAYILAN konumdaysa (özel document root değilse) taşınır
    ///   6. domains.json kaydı (aynı id, yeni ad)
    /// Çalışan backend uygulaması önce durdurulur, sonunda yeni adla yeniden başlatılır.

    /// Rename sonucu — UI (renameSheet) hata mesajını sheet İÇİNDE gösterebilsin diye
    /// mesaj döner (activeAlert modal sheet arkasında kaybolabiliyordu).
    enum RenameResult: Equatable { case success; case failure(String) }

    @discardableResult
    func renameDomain(_ domain: Domain, to rawNewName: String) async -> RenameResult {
        let newName = rawNewName.trimmingCharacters(in: .whitespaces).lowercased()
        guard let domain = await claim(domain.id) else { return .failure("Domain bulunamadı.") }
        defer { changingIDs.remove(domain.id) }
        let oldName = domain.name
        guard newName != oldName else { return .success }   // değişiklik yok

        guard Self.isValidDomainName(newName) else {
            return .failure("'\(newName)' geçerli bir alan adı değil. Yalnızca harf, rakam, nokta ve tire kullanın.")
        }
        // Sistem adına yeniden adlandırma da yasak — addDomain ile aynı gerekçe
        // (stok /etc/hosts satırları ve paylaşılan localhost SSL dizini).
        guard !Self.isReservedDomainName(newName) else {
            return .failure("'\(newName)' sistem tarafından ayrılmış bir addır (localhost, broadcasthost, IP adresleri…). Farklı bir ad seçin.")
        }
        guard !domains.contains(where: { $0.name.lowercased() == newName && $0.id != domain.id }),
              !creatingNames.contains(newName.lowercased()) else {
            return .failure("'\(newName)' adında bir domain zaten kayıtlı.")
        }

        // Doğrulamalar geçtikten SONRA, dosyalara dokunmadan ÖNCE: buradan sonrası
        // artık geri dönülmeyecek bir yeniden adlandırma. Tam bu yüzden paylaşımın
        // kapandığından EMİN olunmadan başlanmaz: yeniden adlandırma vhost'u ESKİ adla
        // siler, tünel ise eski ada bağlıdır — kapanmadıysa hem herkese açık adres
        // varsayılan siteye düşer hem de kullanıcı onu arayüzden bir daha bulamaz.
        guard await stopShareBeforeVHostChange(oldName) else {
            log(key: "log.dom.shareStopFailedRename", args: [oldName], type: .error)
            isLoading = false
            return .failure(Localizer.shared.t("dom.rename.shareStopFailed"))
        }

        // CASE-ONLY rename (Api.local → api.local): macOS varsayılan dosya sistemi
        // büyük/küçük harfe DUYARSIZ olduğundan tüm yollar AYNI dosyaya çözülür.
        // remove+move veya "eskiyi sil" bu durumda VERİ KAYBETTİRİR. Bu yüzden dosya
        // taşıma/silme YAPILMADAN yalnızca vhost/hosts/model güncellenir.
        // ÖNEMLİ: Bu kısayol "aynı dosyaya çözülür" varsayımına dayanır ve bu YALNIZCA
        // büyük/küçük harfe duyarsız birimlerde doğrudur. Duyarlı APFS (geliştiricilerde
        // yaygın) üzerinde 'Api.local.conf' ile 'api.local.conf' AYRI dosyalardır; dosya
        // taşımayı atlamak eskileri yetim bırakır ve yeni ad dosyasız kalırdı.
        let caseOnly = oldName.lowercased() == newName && !Self.volumeIsCaseSensitive(PathConfig.sites)

        isLoading = true
        defer { isLoading = false }
        log(key: "log.dom.renaming", args: [oldName, newName], type: .command)

        // Devam eden bir updateDomain doğrulaması varsa nesli ilerlet: o Task'ın elindeki
        // anlık görüntü ESKİ adı taşır; geri alması bu yeniden adlandırmayı ezerdi.
        updateGenerations[domain.id, default: 0] += 1

        let isBackend = [Platform.nodejs, .python, .dotnet].contains(domain.platform)
        var wasRunning = false
        if isBackend { wasRunning = await NativeProcessManager.isRunning(domain: domain) }
        if isBackend { await NativeProcessManager.stop(domain: domain) }

        var newDomain = domain
        newDomain.name = newName

        // Herhangi bir başarısızlıkta eski durumu kurtar (yarı-taşınmış kalmasın)
        func abort(_ msg: String) async -> RenameResult {
            log(key: "log.dom.renameAborted", args: [msg], type: .error)
            if wasRunning { await startBackend(domain) }   // eski adla geri başlat
            return .failure(msg)
        }

        let usingDefaultSite = (domain.customDocumentRoot ?? "").isEmpty
        let oldSite = "\(PathConfig.sites)/\(oldName)"
        let newSite = "\(PathConfig.sites)/\(newName)"

        // ── 1) Site klasörünü taşı (case-only DEĞİLSE ve varsayılan konumdaysa) ──
        if !caseOnly, usingDefaultSite, FileHelper.exists(oldSite) {
            // Hedef "boş mu": gizli dosyalar DAHİL hiçbir giriş olmamalı (.git/.env silinmesin)
            if FileHelper.exists(newSite), !FileHelper.contentsOfDirectory(newSite).isEmpty {
                return await abort("'\(newSite)' zaten var ve boş değil (gizli dosyalar dahil). Farklı bir ad seçin.")
            }
            FileHelper.remove(newSite)   // yalnızca tamamen boş dizin — güvenli
            guard FileHelper.move(from: oldSite, to: newSite) else {
                return await abort("Site klasörü taşınamadı: \(oldSite) → \(newSite)")
            }
            log(key: "log.dom.siteFolderMoved", args: [newSite], type: .info)
        }

        // ── 2) Process dizinini taşı (case-only DEĞİLSE) ──
        if isBackend, !caseOnly {
            let oldProc = PathConfig.processDir(domain: oldName)
            let newProc = PathConfig.processDir(domain: newName)
            if FileHelper.exists(oldProc) {
                if FileHelper.exists(newProc), !FileHelper.contentsOfDirectory(newProc).isEmpty {
                    // Beklenmedik dolu hedef — üzerine yazma, geri al (site zaten taşındıysa geri taşı)
                    if usingDefaultSite, FileHelper.exists(newSite) { _ = FileHelper.move(from: newSite, to: oldSite) }
                    return await abort("Process klasörü hedefi dolu: \(newProc)")
                }
                FileHelper.remove(newProc)
                guard FileHelper.move(from: oldProc, to: newProc) else {
                    if usingDefaultSite, FileHelper.exists(newSite) { _ = FileHelper.move(from: newSite, to: oldSite) }
                    return await abort("Process klasörü taşınamadı: \(oldProc) → \(newProc)")
                }
                FileHelper.remove(PathConfig.processPid(domain: newName))   // bayat PID
            }
        }
        if isBackend { writeConfigFiles(for: newDomain) }   // start.sh + .brampp.json yeni adla

        // ── 3) YENİ SSL sertifikası üret (ESKİ dizini SİLMEDEN — üretim başarısızsa geri dönülür) ──
        if domain.sslEnabled, !caseOnly {
            if !(await createSSLCertificate(for: newDomain)) {
                log(key: "log.dom.sslFailedRename", type: .warning)
                newDomain.sslEnabled = false
                newDomain.redirectHTTPToHTTPS = false
            }
        }

        // ── 4) YENİ vhost'u yaz + DOĞRULA (createVHostConfig configtest yapar, bozarsa geri alır) ──
        //     Başarısızsa ESKİ vhost/SSL'e DOKUNMADAN geri dön — domain erişilebilir kalır.
        //     Burada .unverified de KABUL EDİLMEZ: aşağıdaki adım eski vhost/SSL'i SİLİYOR.
        //     Config zaten bozuk olduğu için doğrulayamadıysak, silme yaparsak kullanıcı hem
        //     eski hem yeni yapılandırmayı kaybedebilir.
        //     Devre dışı sitenin vhost'u yoktur ve yazılmaz: yazılsaydı site yayına dönerdi.
        let isReady = domain.isEnabled ? await createVHostConfigResult(for: newDomain) == .verified : true
        // Paylaşım yukarıdaki beklemelerde yeniden açılmış olabilir: eski vhost silinince adresi varsayılan siteyi yayınlardı.
        guard isReady, await stopShareBeforeVHostChange(oldName) else {
            // Yeni SSL üretildiyse temizle; taşınan klasörleri geri al
            if !caseOnly {
                FileHelper.remove(PathConfig.sslDirPath(for: newName))
                // Yeni ad için diske yazılmış (ama doğrulanamamış) vhost/companion yetim kalmasın
                FileHelper.remove(newDomain.vhostConfigPath)
                if newDomain.webServer == .nginx { FileHelper.remove(apacheCompanionPath(for: newName)) }
                if isBackend, FileHelper.exists(PathConfig.processDir(domain: newName)) {
                    _ = FileHelper.move(from: PathConfig.processDir(domain: newName),
                                        to: PathConfig.processDir(domain: oldName))
                    writeConfigFiles(for: domain)
                }
                if usingDefaultSite, FileHelper.exists(newSite) { _ = FileHelper.move(from: newSite, to: oldSite) }
            }
            return await abort("Yeni yapılandırma (\(newDomain.webServer.displayName)) doğrulanamadı — eski ad korundu.")
        }

        // ── 5) Yeni vhost DOĞRULANDI → artık ESKİ artefaktları güvenle sil ──
        if !caseOnly {
            FileHelper.remove(domain.vhostConfigPath)                    // eski vhost
            if domain.webServer == .nginx { FileHelper.remove(apacheCompanionPath(for: oldName)) }
            // Eski SSL EN SON — ama paylaşılan localhost dizini asla silinmez (eski adı
            // 'localhost' olan bir kayıt Apache+Nginx sertifikasını götürürdü)
            let oldSSLDir = PathConfig.sslDirPath(for: oldName)
            if domain.sslEnabled, !PathConfig.isSharedLocalhostSSLDir(oldSSLDir) {
                FileHelper.remove(oldSSLDir)
            }
        }

        // ── 6) /etc/hosts + model + reload ──
        // Eski satırların silinmesi ve yenilerin eklenmesi TEK yazımda, tek parolayla:
        // ikisi ayrı adımken ilk parola iptal edildiğinde eski ad kalıyor, ikincisi
        // iptal edildiğinde yeni ad hiç çözülmüyordu.
        log(key: "log.dom.hostsAdding", type: .info)
        let hostsOK = await applyHosts(adding: domain.isEnabled ? [newName] : [], removing: [oldName],
                                       successKey: "log.dom.hostsUpdated", failKey: "log.dom.hostsUpdateFailed")
        // İndeks await'lerden ÖNCE çözülemez: bu arada başka bir domain silinmiş olabilir ve
        // bayat pozisyonel indeks YANLIŞ kaydı ezer (veya sınır dışına çıkar). Yazımdan hemen
        // önce id ile yeniden çözülür — kayıt yoksa (silinmiş) model yazımı atlanır.
        if let idx = domains.firstIndex(where: { $0.id == newDomain.id }) {
            domains[idx] = newDomain
        }
        updateUsedPorts()
        saveDomains()
        if domain.isEnabled { await reloadWebServer(for: newDomain, autoStart: true) }
        if wasRunning { await startBackend(newDomain) }

        if hostsOK {
            log(key: "log.dom.renamed", args: [oldName, newName], type: .success)
            return .success
        } else {
            log(key: "log.dom.renamedNoHosts", args: [newName], type: .warning)
            return .failure(String(format: Localizer.shared.t("dom.rename.hostsFailed"), newName))
        }
    }

    /// Backend platform uygulamasını doğru başlatıcıyla çalıştırır (rename için yardımcı).
    private func startBackend(_ domain: Domain) async {
        if domain.platform == .python { await startPythonApp(domain: domain) }
        else { await startNativeApp(domain: domain) }
    }

    // MARK: - Site Folder

    private func createSiteFolder(for domain: Domain) -> Bool {
        log(key: "log.dom.siteFolderPreparing", type: .info)

        guard FileHelper.createDirectory(domain.sitePath) else {
            log(key: "log.dom.siteFolderCreateFailed", args: [domain.sitePath], type: .error); return false
        }

        // Dolu klasör (manuel document root veya yeniden eklenen domain) — kullanıcı dosyalarının üzerine yazma
        let existingItems = FileHelper.contentsOfDirectory(domain.sitePath).filter { !$0.hasPrefix(".") }
        if !existingItems.isEmpty {
            log(key: "log.dom.siteFolderNotEmpty", args: ["\(existingItems.count)", domain.sitePath], type: .info)
            return true
        }

        do {
            switch domain.platform {
            case .php:
                try VHostTemplates.samplePHP(domain: domain.name, phpVersion: (domain.phpVersion ?? .standard).rawValue)
                    .write(toFile: "\(domain.sitePath)/index.php", atomically: true, encoding: .utf8)
            case .nodejs:
                try VHostTemplates.sampleNodeJS(domain: domain.name, port: domain.port ?? 3001)
                    .write(toFile: "\(domain.sitePath)/app.js", atomically: true, encoding: .utf8)
                try VHostTemplates.samplePackageJSON(domain: domain.name)
                    .write(toFile: "\(domain.sitePath)/package.json", atomically: true, encoding: .utf8)
            case .python:
                try VHostTemplates.samplePython(domain: domain.name, framework: domain.pythonFramework ?? .fastapi)
                    .write(toFile: "\(domain.sitePath)/main.py", atomically: true, encoding: .utf8)
                try VHostTemplates.sampleRequirements(framework: domain.pythonFramework ?? .fastapi)
                    .write(toFile: "\(domain.sitePath)/requirements.txt", atomically: true, encoding: .utf8)
            case .dotnet:
                log(key: "log.dom.dotnetNewHint", type: .info)
            case .static_:
                try VHostTemplates.sampleHTML(domain: domain.name)
                    .write(toFile: "\(domain.sitePath)/index.html", atomically: true, encoding: .utf8)
            }
            log(key: "log.dom.siteFolderCreated", args: [domain.sitePath], type: .success)
            return true
        } catch {
            log(key: "log.dom.sampleFileFailed", args: [error.localizedDescription], type: .error)
            return false
        }
    }

    // MARK: - Config Files

    /// Backend platformlar (Node.js, Python, .NET) için
    /// `start.sh` dosyasını oluşturur — tüm platformlar NativeProcessManager kullanır.
    func writeConfigFiles(for domain: Domain) {
        guard [Platform.nodejs, .python, .dotnet].contains(domain.platform) else { return }

        let stackDir   = NativeProcessManager.dir(for: domain)
        let scriptPath = NativeProcessManager.startScriptPath(for: domain)
        FileHelper.createDirectory(stackDir)
        let script = NativeProcessManager.buildStartScript(for: domain)
        if FileHelper.write(script, to: scriptPath) {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptPath)
            log(key: "log.dom.startScriptCreated", type: .info)
        }

        // .brampp.json — Application Support/processes/{name}/ altında tutulur (site dizini kirletilmez)
        let config = BRAMPPConfig.from(domain)
        if config.write(to: stackDir) {
            log(key: "log.dom.configJsonCreated", type: .info)
        }
    }

    // MARK: - SSL

    func installMkcertCA() async -> Bool {
        await mkcertManager.installCA { [weak self] msg, type in self?.log(msg, type: type) }
    }

    /// Sertifika yok mu, ya da yakında dolacak mı?
    ///
    /// Yenileme kapılarının hepsi yalnızca dosyanın VARLIĞINA bakıyordu. mkcert
    /// yaprakları 2 yıl 3 ay geçerli; süresi dolmuş bir `cert.pem` diskte durduğu için
    /// hiçbir kod yolu yeniden üretimi tetiklemiyor, tarayıcı da
    /// `NET::ERR_CERT_DATE_INVALID` veriyordu — üstelik uygulama sertifikayı "var"
    /// saydığı için kullanıcıya hiçbir şey söylemiyordu.
    ///
    /// BELİRLENEMİYORSA YENİLENMEZ. `openssl` bulunamaz ya da beklenmedik bir çıktı
    /// verirse `false` döner: kararsızlıkta yeniden üretmek, çalışan bir sertifikayı
    /// gereksiz yere değiştirip her düzenlemede Apache'yi yeniden yükletirdi.
    private func sslCertNeedsRenewal(_ path: String) async -> Bool {
        guard FileHelper.exists(path) else { return true }
        // `-checkend N`: sertifika N saniye içinde dolacaksa çıkış kodu 1.
        let r = await Shell.runAsync("/usr/bin/openssl",
                                     arguments: ["x509", "-in", path, "-noout",
                                                 "-checkend", "2592000"],   // 30 gün
                                     timeout: 20)
        // exitCode 0 → hâlâ geçerli · 1 → doluyor · başka her şey → belirlenemedi
        return r.exitCode == 1
    }

    private func createSSLCertificate(for domain: Domain) async -> Bool {
        guard requireBrew(forKey: "log.op.sslCreate") else { return false }

        await mkcertManager.checkStatus()
        if mkcertManager.needsSetup {
            log(key: "log.dom.mkcertCaInstalling", type: .warning)
            if !(await installMkcertCA()) { log(key: "log.dom.mkcertCaFailed", type: .warning) }
        }

        return await mkcertManager.generateCertificate(for: domain.name) { [weak self] msg, type in self?.log(msg, type: type) }
    }

    // MARK: - VHost

    /// Varsayılan localhost vhost'unu (000-localhost.conf) garanti eder.
    ///
    /// Apache, Host başlığı eşleşmeyen istekleri o porttaki İLK vhost'a düşürür.
    /// Bu dosya olmadan `localhost/phpmyadmin` gibi istekler alfabetik ilk domain
    /// vhost'una (ve onun HTTPS yönlendirmesine) gider. Yeni oluşturulduysa Apache
    /// sıcak yeniden yüklenir.
    func ensureApacheDefaultVHost(force: Bool = false) {
        guard Shell.isBrewInstalled, FileHelper.exists(PathConfig.httpdConf) else { return }
        let path = PathConfig.apacheDefaultVHost
        guard force || !FileHelper.exists(path) else { return }

        FileHelper.createDirectory(PathConfig.vhostsDir)
        if FileHelper.write(VHostTemplates.apacheLocalhostDefault(phpPort: PHPVersion.preferred.port), to: path) {
            log(key: "log.dom.defaultVhostCreated", args: [path], type: .info)
            Task { await reloadApache() }
        } else {
            log(key: "log.dom.defaultVhostWriteFailed", args: [path], type: .warning)
        }
    }

    /// 2.06 ve öncesi phpMyAdmin ile Adminer'i dışarıya da açıyordu (`VHostTemplates.localBrowserOnly`):
    /// o sürümlerin yazdığı ayarlar bir kez şablondan yeniden yazılır. Ayar başka bir nedenle bozuksa
    /// dokunulmaz; sonraki açılışta yeniden denenir.
    func restrictDatabaseTools() async {
        func report(_ server: String, _ isRestricted: Bool) {
            log(key: isRestricted ? "log.dom.dbToolsRestricted" : "log.dom.dbToolsStillOpen", args: [server],
                type: isRestricted ? .success : .error)
        }
        let tools = [(PathConfig.phpmyadminConf, VHostTemplates.phpmyadminConfig),
                     (PathConfig.adminerConf, VHostTemplates.adminerApacheConfig)]
            .compactMap { path, config in FileHelper.readString(path).map { (path: path, old: $0, config: config) } }
            .filter { $0.old.contains("<IfModule !mod_authz_core.c>") }
        if !tools.isEmpty, FileHelper.exists("\(Shell.brewPrefix)/bin/apachectl") {
            // Çalışan kapı korunur: varsayılan PHP kurulu olmayabilir.
            func port(in config: String) -> Int {
                config.range(of: #"(?<=fcgi://127\.0\.0\.1:)\d+"#, options: .regularExpression).flatMap { Int(config[$0]) }
                    ?? PHPVersion.preferred.port
            }
            let isWritten = await withConfigWriteLock {
                // Elle eklenmiş satırlar kopyada kalır; httpd.conf iki dosyayı ADIYLA yükler, kopyayı okumaz.
                guard await webServerConfigValid(.apache),
                      tools.allSatisfy({ FileHelper.write($0.old, to: $0.path + ".brampp.bak") }) else { return false }
                if tools.allSatisfy({ FileHelper.write($0.config(port(in: $0.old)), to: $0.path) }),
                   await webServerConfigValid(.apache) { return true }
                tools.forEach { _ = FileHelper.write($0.old, to: $0.path) }
                return false
            }
            report("Apache", await isWritten ? reloadApache() : false)
        }
        if PathConfig.isNginxInstalled, NginxConfigManager.isMainConfigRewritten,
           let config = FileHelper.readString(PathConfig.nginxConf),
           config.contains("location /phpmyadmin"), !config.contains("$brampp_outsider") {
            let isWritten = await webServerConfigValid(.nginx)
                && NginxConfigManager.rewriteMainConfig(sslAvailable: NginxConfigManager.localhostSSLReady)
            report("Nginx", await isWritten ? reloadNginx() : false)
        }
    }

    /// localhost, phpMyAdmin ve Adminer'i `PHPVersion.preferred`e bağlar. Dosyalarda PHP'nin adı değil PORTU yazılıdır: o sürüm
    /// kurulunca, kaldırılınca ya da BRAMPP'ın PHP'si değişince eskide kalırlar. Elle eklenen satırlar ve siteler durur.
    func syncLocalhostPHP() async {
        let php = PHPVersion.preferred
        guard Shell.isBrewInstalled, php.isInstalled else { return }
        PHPSitePools.syncAdminerPlugin()
        switch await withConfigWriteLock({ await PHPSitePools.applyToolLimits(php) }) {
        case .applied:             log(key: "log.dom.toolLimits", type: .success)
        case .refused(let reason): log(key: "log.dom.toolLimitsRefused", args: [php.displayName, reason], type: .warning)
        case .unchanged:           break
        }
        for server in WebServer.allCases {
            let paths: [String]
            switch server {
            case .apache: paths = [PathConfig.httpdConf, PathConfig.httpdSSLConf, PathConfig.apacheDefaultVHost, PathConfig.phpmyadminConf, PathConfig.adminerConf]
            case .nginx:  paths = PathConfig.isNginxInstalled && NginxConfigManager.isMainConfigRewritten ? [PathConfig.nginxConf] : []
            }
            func updated(_ config: String) -> String {
                let config = PHPFPMConfigManager.retarget(config, to: php.port)
                return server == .nginx ? NginxConfigManager.allowingUploads(config) : config
            }
            guard paths.contains(where: { FileHelper.readString($0).map { updated($0) != $0 } ?? false }) else { continue }
            let isServing = await Shell.isProcessAlive(server == .apache ? "httpd" : "nginx")
            // PHP önce: açılamıyorsa dosyalar çalışan eskisini göstermeyi sürdürsün, yoksa localhost 503 verirdi.
            if isServing, await ensureServiceRunning?(php.brewService) != true { continue }
            let isWritten = await withConfigWriteLock {
                guard await webServerConfigValid(server, reports: true) else { return false }
                let edit = ConfigEdit()
                for path in paths { _ = edit.patch(path, updated) }
                if await webServerConfigValid(server) { return true }
                edit.undo()
                return false
            }
            guard isWritten else { continue }
            if isServing, await !load(server) { continue }
            log(key: "log.dom.localhostPHP", args: [server.displayName, php.displayName], type: .success)
        }
    }

    /// Bütün Apache sitelerine geçen kuralları kurar (`VHostTemplates.apacheRules`). İçerik aynıysa dokunmaz.
    func ensureApacheRules() async {
        guard Shell.isBrewInstalled, FileHelper.readString(PathConfig.httpdConf)?.contains("\(PathConfig.vhostsDir)/*.conf") == true,
              FileHelper.readString(PathConfig.apacheRules) != VHostTemplates.apacheRules else { return }
        let isWritten = await withConfigWriteLock {
            let old = FileHelper.readString(PathConfig.apacheRules)
            guard await webServerConfigValid(.apache), FileHelper.write(VHostTemplates.apacheRules, to: PathConfig.apacheRules) else { return false }
            if await webServerConfigValid(.apache) { return true }
            if let old { FileHelper.write(old, to: PathConfig.apacheRules) } else { FileHelper.remove(PathConfig.apacheRules) }
            return false
        }
        log(key: isWritten ? "log.dom.rulesWritten" : "log.dom.rulesFailed", type: isWritten ? .success : .warning)
        if isWritten { await reloadApache() }
    }

    /// Parolayla paylaşılan sitelerin kuralını yazar ve yükletir.
    ///
    /// `rules` ve diskteki dosya KİLİT ALTINDA okunur. Dışarıda okununca, durdurulup hemen yeniden açılan paylaşım
    /// kuralı "zaten yerinde" sanıyor, ardından sırası gelen durdurma onu siliyordu: site parolasız açık kalıyordu.
    /// - Returns: `false`: kural yürürlüğe girmedi, paylaşım açılmamalı.
    func applyShareRules(_ server: WebServer, _ rules: () -> [ShareRule]) async -> Bool {
        let path = PathConfig.shareRules(server)
        func put(_ content: String?) -> Bool { content.map { FileHelper.write($0, to: path) } ?? FileHelper.remove(path) }
        return await withConfigWriteLock {
            let current = rules(), old = FileHelper.readString(path)
            let text = current.isEmpty ? nil : VHostTemplates.shareRules(server, current)
            guard text != old else { return true }
            guard await webServerConfigValid(server, reports: true) else { return false }
            if put(text), await webServerConfigValid(server, reports: true), await load(server) { return true }
            _ = put(old)        // dosya hep yürürlükteki kural olsun: yoksa sonraki çağrı "zaten yerinde" sanır
            return false
        }
    }

    /// Paylaşılacak sitenin diskteki hâli sunucuya yüklenmemişse yükletir: sunucunun bilmediği sitenin adresi varsayılan
    /// siteyi yayınlar. Yüklenmişse dokunmaz, başka bir sitenin dosyası bozukken de paylaşılabilsin.
    /// - Returns: `false`: yüklenemedi, paylaşım açılmamalı.
    func loadSite(_ domain: Domain) async -> Bool {
        await withConfigWriteLock {
            // Sunucu açılırken de yeniden yüklenirken de bütün dosyaları okur.
            let loads = [await Shell.startDate(of: domain.webServer == .apache ? "httpd" : "nginx"), lastLoad(domain.webServer)].compactMap { $0 }
            if let changed = FileHelper.changeDate(domain.vhostConfigPath), loads.contains(where: { changed < $0 }) { return true }
            return await load(domain.webServer)
        }
    }

    /// Son başarılı sıcak yüklemenin BAŞLADIĞI an: sunucu, ondan önce yazılmış her dosyayı okumuştur. Diskte durur, çünkü
    /// BRAMPP kapanıp açılırken sunucu çalışmayı sürdürür.
    private func lastLoad(_ server: WebServer) -> Date? {
        FileHelper.readString(PathConfig.loadMark(server)).flatMap(Double.init).map { Date(timeIntervalSince1970: $0) }
    }

    private func markLoad(_ server: WebServer, _ start: Date) {
        FileHelper.write("\(start.timeIntervalSince1970)", to: PathConfig.loadMark(server))
    }

    /// HTTP/2 isteyen Apache sitesi için Apache'yi hazırlar. Olmuyorsa site HTTP/1.1'de kalır (`false`).
    private func prepareHTTP2(for domain: inout Domain) async -> Bool {
        guard domain.http2Enabled, domain.sslEnabled, domain.webServer == .apache, !(await enableApacheHTTP2()) else { return true }
        domain.http2Enabled = false
        log(key: "log.dom.http2Failed", args: [domain.name], type: .warning)
        activeAlert = AppAlert(title: Localizer.shared.t("dom.http2Failed.title"),
                               message: String(format: Localizer.shared.t("dom.http2Failed.msg"), domain.name))
        return false
    }

    /// Kip sıcak yeniden yüklemeyle DEĞİŞMEZ: `graceful` 0 döner ama ana süreç ölür ve bütün siteler kapanır.
    /// Bu yüzden dosya değişir değişmez, kilit bırakılmadan, Apache durdurulup başlatılır.
    private func enableApacheHTTP2() async -> Bool {
        await withConfigWriteLock {
            guard case .ok(let old, let encoding) = FileHelper.readStringDetailed(PathConfig.httpdConf) else { return false }
            if ApacheConf.servesHTTP2(old) { return true }
            guard await webServerConfigValid(.apache, reports: true),
                  FileHelper.write(old, to: PathConfig.httpdConf + ".brampp.bak", encoding: encoding) else { return false }
            // Süren bir `graceful` yeni kipi görüp Apache'yi öldürür, sonra "kapandı" sanıp ikinci kez başlatırdı.
            return await withoutReloads {
                var isRestarted = false
                if FileHelper.write(ApacheConf.enablingHTTP2(old), to: PathConfig.httpdConf, encoding: encoding),
                   await webServerConfigValid(.apache, reports: true) {     // mod_php bu kipte çalışmaz, burada yakalanır
                    guard await Shell.isProcessAlive("httpd") else { return true }
                    log(key: "log.dom.http2Restarting", type: .command)
                    isRestarted = true
                    if await restartApacheFully() { return true }
                }
                FileHelper.write(old, to: PathConfig.httpdConf, encoding: encoding)
                if isRestarted { _ = await restartApacheFully() }
                return false
            }
        }
    }

    /// Kullanıcının istediği yeniden başlatma. Yarım bir site dosyasıyla sunucu geri gelemezdi; o sırada süren bir `graceful`
    /// ise durdurulan Apache'yi brew'un dışında açardı.
    func whileRestarting(_ restart: () async -> Void) async {
        await withConfigWriteLock { await withoutReloads(restart) }
    }

    /// Süren Apache yüklemesinin bitmesini bekler, yenilerini iş bitene kadar bekletir.
    private func withoutReloads<T>(_ work: () async -> T) async -> T {
        apacheRestarts += 1
        defer { apacheRestarts -= 1 }
        while apacheReloads > 0 { try? await Task.sleep(for: .milliseconds(50)) }
        return await work()
    }

    /// Sunucuların son yüklemede okuduğu havuz soketleri. Kayıt yoksa o sunucu bu oturumda henüz yüklenmedi: neye
    /// baktığı bilinmez, çünkü diskteki dosyayı yükleyememiş olabilir.
    private var loadedSockets: [WebServer: Set<String>] = [:]

    /// Kapalı sunucu hiçbir havuza bakmaz; açılınca diskteki dosyaları okur.
    private func usedSockets(_ server: WebServer) async -> Set<String>? {
        await Shell.isProcessAlive(server == .apache ? "httpd" : "nginx") ? loadedSockets[server] : []
    }

    /// Siteye özel PHP havuzlarını kayıtlarla eşitler. Kilit altında çağrılmalıdır.
    /// - Parameter prune: kullanılmayan havuzları da sil. Diskteki ya da yüklenmiş bir ayar hâlâ ona bakıyorsa kalır:
    ///   silinirse site 503 verir.
    private func syncPHPPools(with domain: Domain? = nil, prune: Bool) async -> Bool {
        let list = domains.map { $0.id == domain?.id ? domain ?? $0 : $0 }
        var inUse: Set<String>?
        if prune, let apache = await usedSockets(.apache), let nginx = await usedSockets(.nginx) {
            inUse = apache.union(nginx).union(PHPSitePools.sockets(in: PathConfig.vhostsDir))
                .union(PHPSitePools.sockets(in: PathConfig.nginxSitesAvailableDir))
        }
        var isOK = true
        for version in PHPVersion.allCases where version.isInstalled {
            guard let problem = await PHPSitePools.sync(list, version, keeping: inUse, restart: { _ = await ensureServiceRunning?(version.brewService) }) else { continue }
            log(key: "log.dom.phpPoolFailed", args: [version.displayName], type: .error)
            if !problem.isEmpty { log("↳ \(problem)", type: .error) }
            isOK = false
        }
        return isOK
    }

    /// Kullanılmayan havuzları siler, php.ini'ye bağlı değerleri tazeler.
    func prunePHPPools() async {
        _ = await withConfigWriteLock {
            if PHPSitePools.hasUnused(domains) {
                if loadedSockets[.apache] == nil { await reloadApache() }
                if loadedSockets[.nginx] == nil { await reloadNginx() }
            }
            return await syncPHPPools(prune: true)
        }
    }

    /// Artık yerinde olmayan siteye bakan paylaşımları kapatır. Tünel başladığı kapıya bağlıdır: site oradan kalktıysa,
    /// kapandıysa ya da adı değiştiyse herkese açık adres VARSAYILAN siteyi yayınlardı. Paylaşım, site değişirken de
    /// başlatılabildiği için sunucular yüklenmeden hemen önce bakılır.
    /// - Returns: `false`: biri kapanmadı. Sunucular eski ayarla çalışmayı sürdürmeli.
    private func stopMisplacedShares() async -> Bool {
        for t in tunnelManager.map({ Array($0.tunnels.values) }) ?? [] where !t.domainName.hasPrefix(":") {
            let d = domains.first { $0.name == t.domainName }
            // Kapatılan sitenin kaydı yönetici parolası beklenirken etkin görünür, vhost dosyası ise çoktan silinmiştir.
            if let d, d.isEnabled, FileHelper.exists(d.vhostConfigPath), TunnelManager.origin(for: d) == t.origin,
               t.rule == nil || t.rule?.domain.sitePath == d.sitePath { continue }        // parola kuralı site klasörüne bağlıdır
            guard await stopShareBeforeVHostChange(t.domainName) else {
                log(key: "log.dom.shareStopFailedUpdate", args: [t.domainName], type: .error)
                return false
            }
        }
        return true
    }

    /// Yedekten dönen siteleri yayına alır: önce baktıkları havuzlar, sonra sunucular, en son temizlik.
    func loadRestoredSites() async {
        guard await stopMisplacedShares() else { return }
        _ = await withConfigWriteLock { await syncPHPPools(prune: false) }
        await reloadApache()
        await reloadNginx()
        await prunePHPPools()
    }

    // MARK: - Config Yazım Serileştirme

    /// Config yaz/doğrula/geri-al akışı await noktaları içerdiğinden, eşzamanlı iki yazım
    /// (örn. updateDomain Task'ı + addDomain) birbirinin doğrulamasını kirletebilir ve
    /// geri-alma MASUM bir domainin dosyasını hedefleyebilirdi. MainActor üzerinde basit
    /// bir bayrak+bekleme ile yazımlar FIFO'ya yakın serileştirilir.
    private var configWriteInProgress = false
    /// /etc/hosts yazımı sürüyor (parola penceresi dâhil) — bkz. `applyHosts`.
    private var hostsWriteInProgress = false
    /// Süren tam yeniden başlatmalar. O sırada gelen `graceful` Apache'yi brew'un dışında açardı, `reloadApache` bekler.
    private var apacheRestarts = 0
    /// Süren `reloadApache` çağrıları. Kip değişimi bunların bitmesini bekler.
    private var apacheReloads = 0

    private func restartApacheFully() async -> Bool {
        apacheRestarts += 1
        defer { apacheRestarts -= 1 }
        return await restartApache?() ?? false
    }

    /// YİNELENEMEZ: kilidi tutan iş içinden yeniden istenirse sonsuza kadar bekler.
    func withConfigWriteLock<T>(_ body: () async -> T) async -> T {
        while configWriteInProgress {
            try? await Task.sleep(nanoseconds: 50_000_000)   // 50ms — nadir yol
        }
        configWriteInProgress = true
        defer { configWriteInProgress = false }
        return await body()
    }

    /// VHost yazımının sonucu.
    /// Eskiden yalnızca `Bool` dönülüyordu ve yazım sonrası doğrulama SADECE config yazımdan
    /// önce geçerliyse yapılıyordu; başka bir vhost zaten bozukken bizim yazdığımız GEÇERSİZ
    /// config de "başarılı" sayılıyordu. Yeniden adlandırma bunu eski dosyaları silmeden önceki
    /// güvence olarak kullandığından, bu sessiz "başarılı" veri kaybına yol açabilirdi.
    enum VHostWriteResult {
        case verified     // yazıldı ve sunucu config'i doğrulandı
        case unverified   // yazıldı; config ZATEN bozuktu → bu yazım doğrulanamadı (bizim hatamız değil)
        case failed       // yazılamadı ya da bu yazım config'i bozdu (geri alındı)
    }

    @discardableResult
    private func createVHostConfig(for domain: Domain) async -> Bool {
        await createVHostConfigResult(for: domain) != .failed
    }

    /// - Parameter isCurrent: yazan işlem hâlâ geçerli mi? Kilit saniyelerce beklenebilir; o arada site kapatılmış ya
    ///   da yeniden kaydedilmiş olabilir. Yazımın HEMEN ÖNÜNDE sorulur, yoksa kapatılan site yayına geri döner.
    private func createVHostConfigResult(for domain: Domain, isCurrent: () -> Bool = { true }) async -> VHostWriteResult {
        await withConfigWriteLock {
            isCurrent() ? await self.createVHostConfigLocked(for: domain) { isCurrent() && self.domains.contains { $0.id == domain.id } } : .failed
        }
    }

    private func createVHostConfigLocked(for domain: Domain, isCurrent: () -> Bool) async -> VHostWriteResult {
        guard requireBrew(forKey: "log.op.vhostCreate") else { return .failed }

        // Apache: domain vhost'undan önce varsayılan localhost vhost'u mevcut olsun
        if domain.webServer == .apache { ensureApacheDefaultVHost() }

        // Not: vhostConfigPath nginx için sites-available kullanır — dizin de onunla tutarlı olmalı
        let configDir = domain.webServer == .nginx ? PathConfig.nginxSitesAvailableDir : PathConfig.vhostsDir
        log(key: "log.dom.vhostCreating", args: [domain.webServer.displayName], type: .info)
        FileHelper.createDirectory(configDir)

        // Yazımdan ÖNCE: mevcut (çalışan) config içeriğini sakla — geri-almada SİLMEK yerine
        // GERİ YÜKLENİR. updateDomain'de silme, çalışan domaini config'siz bırakırdı.
        let previousContent = FileHelper.readString(domain.vhostConfigPath)

        // Yazımdan ÖNCE config zaten geçerli miydi? (Değilse, bozulmayı bize atfetmeyiz.)
        let wasValid = await webServerConfigValid(domain.webServer)

        // Vhost yeni havuza bakacak: havuz ondan ÖNCE hazır olmalı.
        guard await syncPHPPools(with: domain, prune: false) else { return .failed }

        // **KAYIT HÂLÂ DURUYOR MU?** Bu denetim yazımın HEMEN ÖNÜNDE olmak zorunda.
        //
        // Çağıranlar nesli yazımın ETRAFINDA denetliyordu, içinde değil — ve yukarıdaki
        // `await` (apachectl configtest / nginx -t) saniyeler sürebiliyor. O pencerede
        // `removeDomain` baştan sona koşabilir: kaydı düşürür, vhost'u siler, SSL dizinini
        // de siler. Sonra bu yazım düşer ve artık var olmayan bir sertifikayı gösteren
        // ÖKSÜZ bir vhost yaratır. `configtest` kalıcı olarak düşer, Apache hiç başlamaz
        // ve makinedeki BÜTÜN siteler gider. Üstelik çağırandaki yazım-sonrası nesil
        // koruması hata logunu da bastırdığı için sessizce olur.
        guard isCurrent() else {
            log(key: "log.dom.vhostWriteAborted", args: [domain.name], type: .warning)
            return .failed
        }

        guard FileHelper.write(VHostTemplates.generate(for: domain), to: domain.vhostConfigPath) else {
            log(key: "log.dom.vhostWriteFailed", args: [domain.webServer.displayName], type: .error)
            return .failed
        }

        // Yazım sonrası doğrulama HER ZAMAN yapılır (wasValid'den bağımsız). Eskiden bu kontrol
        // yalnızca `wasValid` iken çalıştığından, ortamda zaten bozuk bir vhost varken bizim
        // yazdığımız geçersiz config hiç denetlenmeden "başarılı" dönüyordu.
        let nowValid = await webServerConfigValid(domain.webServer)

        if !nowValid {
            if wasValid {
                // Önceden geçerliydi → bozan BU yazım. Geri al.
                if let old = previousContent, isCurrent() {
                    FileHelper.write(old, to: domain.vhostConfigPath)
                    log(key: "log.dom.vhostSyntaxBrokeRestored", args: [domain.name, domain.webServer.displayName], type: .error)
                } else {
                    FileHelper.remove(domain.vhostConfigPath)
                    log(key: "log.dom.vhostSyntaxBrokeRemoved", args: [domain.name, domain.webServer.displayName], type: .error)
                }
                return .failed
            }
            // Yazımdan ÖNCE de bozuktu: bozulmayı bize atfetmiyoruz, geri de almıyoruz —
            // ama DOĞRULANMIŞ sayamayız. Yeniden adlandırma gibi yıkıcı işlemler bu durumda
            // eski dosyaları SİLMEMELİ.
            log(key: "log.dom.vhostAlreadyInvalid", args: [domain.webServer.displayName], type: .warning)
            await writeApacheCompanionIfNeeded(for: domain, isCurrent)
            return .unverified
        }

        log(key: "log.dom.vhostCreated", args: [domain.webServer.displayName, domain.vhostConfigPath], type: .success)

        // Nginx domainleri için Apache "companion" vhost — bare URL (80/443) de app'e ulaşsın.
        // Aksi halde `https://domain/` Apache'ye (443) gider, orada vhost olmadığından
        // varsayılan localhost PHP sayfası servis edilir.
        await writeApacheCompanionIfNeeded(for: domain, isCurrent)
        return .verified
    }

    /// Apache "companion" vhost yolu (Nginx domainleri için standart port desteği).
    private func apacheCompanionPath(for domain: String) -> String {
        "\(PathConfig.vhostsDir)/\(domain).conf"
    }

    /// Mevcut Nginx domainleri için eksik Apache companion vhost'larını (bare URL desteği)
    /// tek seferlik oluşturur — bu özellikten önce eklenmiş domainler de bare URL'de çalışsın.
    /// Yazılan dosyalar configtest'i bozarsa GERİ ALINIR — bozuk companion diskte bırakılırsa
    /// sonraki TÜM Apache reload/start'ları kalıcı olarak zehirlerdi.
    private func ensureApacheCompanions() {
        guard Shell.isBrewInstalled, FileHelper.exists(PathConfig.httpdConf) else { return }
        // Eksik companion'ı olan domainleri tespit et (yazım kilit ALTINDA yapılacak)
        // Devre dışı domainler companion almaz (vhost'ları kasıtlı kaldırılmış durumda)
        let pending = domains.filter { !changingIDs.contains($0.id) && $0.isEnabled && $0.webServer == .nginx && !FileHelper.exists(apacheCompanionPath(for: $0.name)) }
        guard !pending.isEmpty else { return }

        ensureApacheDefaultVHost()
        Task {
            // Yazım + doğrulama + geri-alma TEK kilit altında olmalı: aksi halde yazımlar
            // kilit dışında yapıldığından, eşzamanlı bir createVHostConfigLocked doğrulaması
            // yarım yazılmış companion setini görüp MASUM kendi domainini geri alabilirdi.
            await withConfigWriteLock {
                // Yazımdan ÖNCE Apache yapılandırması zaten geçerli miydi? Değilse
                // `configtest`in düşmesi companion'ların suçu DEĞİLDİR ve yazdıklarımızı
                // silmek, bozukluğu gidermeden çalışan tek şeyi de götürür.
                // `createVHostConfigLocked` ve `writeApacheCompanionIfNeeded` bu deseni
                // zaten uyguluyor; burada eksikti.
                let wasValid = await self.webServerConfigValid(.apache)
                var writtenPaths: [String] = []
                for d in pending {
                    let path = self.apacheCompanionPath(for: d.name)
                    var apacheCopy = d; apacheCopy.webServer = .apache
                    FileHelper.createDirectory(PathConfig.vhostsDir)
                    if FileHelper.write(VHostTemplates.generate(for: apacheCopy), to: path) {
                        writtenPaths.append(path)
                    }
                }
                guard !writtenPaths.isEmpty else { return }

                if await self.webServerConfigValid(.apache) {
                    self.log(key: "log.dom.companionsCreated", type: .info)
                    await self.reloadApache()
                } else if wasValid {
                    // Yalnızca ÖNCEDEN geçerliyken geri al: o zaman bozukluğu bu tur
                    // getirmiştir. Config baştan bozuksa yazdıklarımızı silmek onu
                    // düzeltmez, yalnızca companion'ları da kaybettirir.
                    for p in writtenPaths { FileHelper.remove(p) }
                    self.log(key: "log.dom.companionsRolledBack", args: ["\(writtenPaths.count)"], type: .warning)
                } else {
                    self.log(key: "log.dom.companionsKeptConfigWasBroken", type: .warning)
                }
            }
        }
    }

    /// Nginx domainleri için Apache reverse-proxy/PHP companion vhost'u yazar — böylece
    /// bare URL (Apache 80/443) domainin app'ine/kök dizinine ulaşır. Apache domaini de
    /// (Nginx'e ek olarak) servis eder; yerel geliştirmede zararsız, bare URL çalışır.
    private func writeApacheCompanionIfNeeded(for domain: Domain, _ isCurrent: () -> Bool) async {
        guard domain.webServer == .nginx else { return }   // Apache domainleri zaten 443'te
        ensureApacheDefaultVHost()
        FileHelper.createDirectory(PathConfig.vhostsDir)

        var apacheCopy = domain
        apacheCopy.webServer = .apache
        let config = VHostTemplates.generate(for: apacheCopy)   // apacheProxy / apachePHP / apacheStatic
        let path   = apacheCompanionPath(for: domain.name)

        let previousContent = FileHelper.readString(path)   // güncelleme ise eskiyi sakla
        let wasValid = await webServerConfigValid(.apache)
        guard isCurrent() else { return }       // silinen sitenin dosyası geri gelirse Apache bir daha açılmaz
        guard FileHelper.write(config, to: path) else {
            log(key: "log.dom.companionWriteFailed", args: [path], type: .warning); return
        }
        // Apache sözdizimini bozduysa geri al (Nginx domaini yine de çalışır) —
        // güncelleme ise ÖNCEKİ çalışan içeriği geri yükle, silme.
        if wasValid, !(await webServerConfigValid(.apache)) {
            if let old = previousContent, isCurrent() {
                FileHelper.write(old, to: path)
                log(key: "log.dom.companionUpdateReverted", type: .warning)
            } else {
                FileHelper.remove(path)
                log(key: "log.dom.companionReverted", type: .warning)
            }
            return
        }
        log(key: "log.dom.companionCreated", args: [domain.name], type: .info)
        await reloadApache()
    }

    /// Web sunucusu config sözdizimi geçerli mi? (apachectl configtest / nginx -t)
    /// - Parameter reports: geçerli değilse nedeni (dosya ve satır) konsola yaz.
    private func webServerConfigValid(_ ws: WebServer, reports: Bool = false) async -> Bool {
        let r: Shell.Result, isValid: Bool
        switch ws {
        case .apache:
            r = await Shell.bashAsync("\(Shell.brewPrefix)/bin/apachectl configtest 2>&1")
            isValid = r.isSuccess || r.output.contains("Syntax OK")
        case .nginx:
            r = await Shell.bashAsync("\(Shell.brewPrefix)/bin/nginx -t 2>&1")
            isValid = r.isSuccess       // "syntax is ok" yetmez: sonra pid ya da log dosyasını açamayıp düşebilir
        }
        if reports, !isValid { log("↳ \(ws.displayName): \(r.output)", type: .error) }
        return isValid
    }

    // MARK: - Web Server Reload

    /// Servis çalışıyorsa config'i sıcak yükler (durdurma/başlatma yok).
    /// Apache: apachectl configtest && apachectl graceful
    /// Nginx:  nginx -s reload
    /// Servis durmuşsa dokunulmaz — zaten başlatılınca yeni config'i okuyacak.
    /// async: apachectl/nginx çağrıları @MainActor'ı bloke etmesin (UI donması önlenir).
    /// Domain'in bağlı web sunucusunu (nginx/apache) yeniden yükler.
    /// - Parameter autoStart: true ise sunucu DURMUŞSA önce otomatik başlatır (domain ekleme/
    ///   güncelleme/başlatma yolları için). Silme yolunda false — durmuş sunucuyu ayağa kaldırmak
    ///   gereksiz. Nginx domainleri Apache companion vhost'una da bağlı olduğundan, autoStart'ta
    ///   Apache da (kuruluysa) çalışır duruma getirilir ki bare URL (80/443) de erişilebilsin.
    private func reloadWebServer(for domain: Domain, autoStart: Bool = false) async {
        guard await stopMisplacedShares() else { return }
        if autoStart {
            _ = await ensureServiceRunning?(domain.webServer.brewServiceID)
            // Nginx domaini: bare URL için Apache companion da çalışmalı (kuruluysa)
            if domain.webServer == .nginx, FileHelper.exists(PathConfig.httpdConf) {
                _ = await ensureServiceRunning?(WebServer.apache.brewServiceID)
            }
        }
        switch domain.webServer {
        case .apache: await reloadApache()
        case .nginx:
            await reloadNginx()
            // Nginx domaini için Apache companion'ı da yenile (bare URL 80/443)
            if FileHelper.exists(PathConfig.httpdConf) { await reloadApache() }
        }
        if domain.platform == .php { await prunePHPPools() }
    }

    /// Süren ve sıradaki Apache yüklemesi. Aynı anda TEK `graceful`: httpd.conf'ta kip elle değiştirilmişse ilki
    /// Apache'yi kapatır, üst üste gelen ikincisi de onu brew'un dışında açardı.
    private var runningReload: Task<Bool, Never>?
    private var queuedReload: Task<Bool, Never>?

    /// `false`: Apache çalışıyor ama yeni ayarı yükleyemedi.
    @discardableResult
    func reloadApache() async -> Bool {
        // Sıradaki henüz başlamadı, çağıranın yazdığını da okur: birçok site birden değişince yüklemeler birleşir.
        if let queuedReload { return await queuedReload.value }
        let task = Task { [previous = runningReload] in
            _ = await previous?.value
            runningReload = queuedReload
            queuedReload = nil
            return await loadApacheConfig()
        }
        queuedReload = task
        return await task.value
    }

    private func load(_ server: WebServer) async -> Bool { await server == .apache ? reloadApache() : reloadNginx() }

    private func loadApacheConfig() async -> Bool {
        let apachectl = "\(Shell.brewPrefix)/bin/apachectl"
        while apacheRestarts > 0 { try? await Task.sleep(for: .milliseconds(50)) }
        apacheReloads += 1
        defer { apacheReloads -= 1 }
        let start = Date(), sockets = PHPSitePools.sockets(in: PathConfig.vhostsDir)
        guard await Shell.isProcessAlive("httpd") else {
            loadedSockets[.apache] = nil
            log(key: "log.dom.apacheNotRunning", type: .info)
            return true
        }
        log(key: "log.dom.apacheReloading", type: .command)
        let test = await Shell.bashAsync("\(apachectl) configtest 2>&1")
        guard test.isSuccess || test.output.contains("Syntax OK") else {
            log(key: "log.dom.apacheConfigError", args: [test.output], type: .error)
            return false
        }
        let port = WebServerPorts.apacheHTTP()
        let wasOpen = await Shell.isPortOpenFast(port)
        let r = await Shell.bashAsync("\(apachectl) graceful 2>&1")
        // httpd.conf'ta kip elle değiştirilmişse `graceful` 0 döner ama Apache kapanır (`enableApacheHTTP2`).
        if wasOpen { try? await Task.sleep(for: .milliseconds(300)) }
        if wasOpen, !(await Shell.isPortOpenFast(port)) {
            log(key: "log.dom.apacheDied", type: .warning)
            return await restartApacheFully()
        }
        if r.isSuccess {
            loadedSockets[.apache] = sockets
            markLoad(.apache, start)
            log(key: "log.dom.apacheReloaded", type: .success)
        } else {
            log(key: "log.dom.apacheReloadFailed", args: [r.output], type: .error)
        }
        return r.isSuccess
    }

    @discardableResult
    private func reloadNginx() async -> Bool {
        let nginx = "\(Shell.brewPrefix)/bin/nginx"
        let start = Date(), sockets = PHPSitePools.sockets(in: PathConfig.nginxSitesAvailableDir)
        guard await Shell.isProcessAlive("nginx") else {
            loadedSockets[.nginx] = nil
            log(key: "log.dom.nginxNotRunning", type: .info)
            return true
        }
        log(key: "log.dom.nginxReloading", type: .command)
        // `-s reload` yalnız sinyal gönderir: ana süreç ayarı açamayıp eskisiyle sürse de komut 0 döner. `-t` bunların çoğunu görür,
        // başka programın tuttuğu portu görmez. Kesin kanıt: ana süreç kabul ettiği her ayar için yeni işçi süreçleri başlatır.
        let workers = await nginxWorkers(), test = await Shell.bashAsync("\(nginx) -t 2>&1")
        let r = test.isSuccess ? await Shell.bashAsync("\(nginx) -s reload 2>&1") : test
        var isLoaded = false
        for _ in 0..<30 where r.isSuccess && !isLoaded {
            try? await Task.sleep(for: .milliseconds(100))
            isLoaded = await !nginxWorkers().isSubset(of: workers)
        }
        if isLoaded {
            loadedSockets[.nginx] = sockets
            markLoad(.nginx, start)
            log(key: "log.dom.nginxReloaded", type: .success)
        } else {
            let errors = Shell.quote("\(PathConfig.nginxLogs)/error.log")
            let reason = r.isSuccess ? await Shell.bashAsync("tail -n 30 \(errors) | grep '\\[emerg\\]' | grep -v 'still could not' | tail -n 1").output : r.output
            log(key: "log.dom.nginxReloadFailed", args: [reason], type: .error)
        }
        return isLoaded
    }

    private func nginxWorkers() async -> Set<String> {
        Set(await Shell.runAsync("/usr/bin/pgrep", arguments: ["-f", "nginx: worker process"]).output.split(separator: "\n").map(String.init))
    }

    // MARK: - Hosts File
    //
    // Okuma, ekleme ve silme TEK modelden geçer: `HostsFile`. Her alan adı İKİ satır alır
    // (`127.0.0.1` ve `::1`) — gerekçesi `HostsFile.loopbacks`ta. Dosya kök yetkisiyle
    // ATOMİK olarak yeniden yazılır; `>>` ile ekleme ve `sed -i` ile silme bırakıldı.

    /// Hosts dosyasını `adding`/`removing` uygulanmış hâline getirir.
    ///
    /// **Değişiklik gerekmiyorsa parola SORULMAZ** ve `true` döner — ad zaten eksiksiz
    /// eşliyse ya da silinecek satır zaten yoksa.
    ///
    /// Her başarısızlıkta (parola iptali, araya giren başka bir düzenleme, yazma hatası)
    /// en fazla `attempts` kez dener. Her denemede dosya YENİDEN okunur: parola
    /// penceresi açıkken başkası dosyayı değiştirdiyse onların değişikliği korunur.
    ///
    /// Dosya zaten yazılacaksa diğer etkin alan adlarının eksik satırları da aynı parolayla
    /// tamamlanır: hosts dosyasını topluca ezen bir araçtan (VPN, reklam engelleyici) sonra
    /// herhangi bir yazım hepsini geri getirir.
    ///
    /// **SIRAYLA.** Parola penceresi dakikalarca açık kalabilir. O arada başlayan ikinci bir
    /// yazım, kapatılan ya da silinen bir alan adını hâlâ "etkin" sayıp satırlarını geri
    /// yazardı; iki pencere birden açıkken hangisinin neyi onayladığı da belli olmazdı. Aynı
    /// sebeple tamamlama listesi her denemede kayıtlardan YENİDEN okunur.
    ///
    /// - Returns: dosya istenen hâldeyse `true`. Çağıran `false` durumunda ne yapacağına
    ///   kendi karar verir (oluşturmada kullanıcıya sorulur, silmede uyarı yazılır).
    @discardableResult
    private func applyHosts(adding: [String], removing: [String],
                            successKey: String, successArgs: [String] = [],
                            failKey: String, attempts: Int = 3) async -> Bool {
        // `/etc/hosts` bir sembolik bağ olabilir (hosts yöneten araçlar böyle kurar).
        // Bağın KENDİSİNİ düz dosyayla ezmemek için gerçek hedef yazılır. Hedefin dizini
        // root'a ait değilse yazılmaz — parola istenmeden önce (`HostsFile.plan`) ve kök
        // betiğinde bir kez daha (`HostsFile.replaceScript`).
        while hostsWriteInProgress { try? await Task.sleep(nanoseconds: 100_000_000) }
        hostsWriteInProgress = true
        defer { hostsWriteInProgress = false }

        let target = HostsFile.resolvedTarget()
        let removing = removing.filter { !Self.isReservedDomainName($0) }
        let attempts = max(1, attempts)

        for attempt in 1...attempts {
            let last = attempt == attempts
            let completing = enabledHostNames
            // Okuma + dönüşüm ana iş parçacığı DIŞINDA: birkaç MB'lık bir dosyada
            // arayüz donmasın.
            let plan = await Task.detached(priority: .userInitiated) {
                HostsFile.plan(path: target, adding: adding, removing: removing, completing: completing)
            }.value

            let oldHash: String, newData: Data, newHash: String, completed: [String]
            switch plan {
            case .unchanged:
                log(key: "log.dom.hostsUnchanged", type: .info)
                return true
            case .unreadable, .unencodable:
                // Tekrar denemek sonucu değiştirmez — parola da sorulmadı.
                log(key: failKey, type: .error)
                log(key: "log.dom.hostsUnreadable", args: [target], type: .error)
                return false
            case .unsafeDir:
                // Kök betiği bunu zaten reddederdi; parolayı boşuna sormadan söyle.
                log(key: failKey, type: .error)
                log(key: "log.dom.hostsUnsafeDir", args: [target], type: .error)
                return false
            case let .write(o, d, n, c):
                (oldHash, newData, newHash, completed) = (o, d, n, c)
            }

            let source = FileManager.default.temporaryDirectory
                .appendingPathComponent("brampp-hosts-\(UUID().uuidString)").path
            guard FileManager.default.createFile(atPath: source, contents: newData,
                                                 attributes: [.posixPermissions: 0o600]) else {
                log(key: failKey, type: .error)
                return false
            }
            let script = HostsFile.replaceScript(oldHash: oldHash, newHash: newHash,
                                                 source: source, path: target)
            let r = await Shell.sudoAuthorized(script)
            try? FileManager.default.removeItem(atPath: source)

            if r.isSuccess {
                log(key: successKey, args: successArgs, type: .success)
                if !completed.isEmpty {
                    log(key: "log.dom.hostsCompleted", args: [completed.joined(separator: ", ")], type: .info)
                }
                return true
            }
            if r.error.contains(HostsFile.unsafeDirMarker) {
                // Kalıcı bir yapılandırma durumu — yeniden denemek yalnızca parola
                // penceresini tekrar açardı.
                log(key: failKey, type: .error)
                log(key: "log.dom.hostsUnsafeDir", args: [target], type: .error)
                return false
            }
            if r.isUserCancelled {
                log(key: last ? "log.dom.hostsCancelled" : "log.dom.hostsRetry",
                    args: last ? [] : ["\(attempt)", "\(attempts)"], type: .warning)
            } else if r.error.contains(HostsFile.changedMarker) {
                log(key: last ? "log.dom.hostsChangedGaveUp" : "log.dom.hostsChangedRetry",
                    args: ["\(attempt)", "\(attempts)"], type: .warning)
            } else {
                log(key: failKey, type: .error)
                // Shell stderr'i ham geçer — çevrilebilir bir metin değildir
                if !r.error.isEmpty { log(r.error, type: .error) }
            }
        }
        return false
    }

    /// Etkin alan adları — sistem adları HARİÇ. Yedek/içe aktarma dosyası elle düzenlenmiş
    /// olabilir: yükleme adın BİÇİMİNİ denetler, sistem adı olup olmadığını değil;
    /// `127.0.0.1 broadcasthost` yazmak o adı bozardı.
    private var enabledHostNames: [String] {
        domains.filter { $0.isEnabled && !Self.isReservedDomainName($0.name) }.map(\.name)
    }

    /// Alan adının satırlarını ekler; hepsi yerindeyse hiçbir şey yapmaz ve parola sormaz.
    @discardableResult
    func addToHosts(_ domain: String) async -> Bool {
        log(key: "log.dom.hostsAdding", type: .info)
        return await applyHosts(adding: [domain], removing: [],
                                successKey: "log.dom.hostsUpdated", failKey: "log.dom.hostsUpdateFailed")
    }

    @discardableResult
    private func removeFromHosts(_ domain: String, attempts: Int = 3) async -> Bool {
        // SAVUNMA: sistem adları ASLA /etc/hosts'tan silinmez — 'localhost' gibi bir ad
        // buraya sızarsa macOS'un stok satırı kalıcı olarak silinir ve sistem genelinde
        // localhost çözümlemesi bozulur. (Sınırda ekleme/yeniden adlandırma zaten
        // reddediliyor; bu, ESKİ kayıtlar ve gelecekteki çağrı yolları için ağ.
        // `applyHosts` ve `HostsFile.updating` aynı ağı bir kez daha gerer.)
        guard !Self.isReservedDomainName(domain) else { return true }
        log(key: "log.dom.hostsRemoving", type: .info)
        return await applyHosts(adding: [], removing: [domain],
                                successKey: "log.dom.hostsUpdated", failKey: "log.dom.hostsUpdateFailed",
                                attempts: attempts)
    }

    /// Etkin alan adlarının /etc/hosts satırlarını TEK yazımda, tek parolayla tamamlar.
    ///
    /// Yedekten geri yükleme ve içe aktarma bunu çağırır: ikisi de kayıtları toplu getirir
    /// ama hosts dosyasına dokunmaz (yedekteki kopyayı üstüne yazmak, o günden sonra
    /// eklenmiş satırları silerdi). Yeni bir Mac'te satırların HİÇBİRİ yoktur; alan adı
    /// başına ayrı yazılsa 20 alan adı 20 parola penceresi demekti.
    ///
    /// Eksik satır yoksa parola sorulmaz — `HostsFile.updating` yalnızca eksiği ekler.
    @discardableResult
    func writeHostsForEnabledDomains() async -> Bool {
        let enabled = enabledHostNames
        // Kullanıcının bilerek ayırdığı adlara dokunulmaz (`setAside`). Okunamayan dosyayı
        // `applyHosts` kendisi bildirir.
        let names = await Task.detached(priority: .userInitiated) {
            let aside = HostsFile.read().map { HostsFile.setAside($0.text, among: enabled) } ?? []
            return enabled.filter { !aside.contains($0.lowercased()) }
        }.value
        guard !names.isEmpty else { return true }
        log(key: "log.dom.hostsAddingAll", args: ["\(names.count)"], type: .command)
        return await applyHosts(adding: names, removing: [],
                                successKey: "log.dom.hostsUpdated", failKey: "log.dom.hostsUpdateFailed")
    }

    // MARK: - Actions

    /// Domaine ait URL'yi domain.webServer'a göre açar.
    func openInBrowser(_ domain: Domain) {
        if let url = URL(string: domain.url) { NSWorkspace.shared.open(url) }
    }

    /// Domain URL'sini panoya kopyalar.
    func copyURL(_ domain: Domain) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(domain.url, forType: .string)
        log(key: "log.dom.urlCopied", args: [domain.url], type: .info)
    }

    /// Domain'e gerçek bir HTTP isteği atarak uçtan uca sağlık testi yapar —
    /// "servis çalışıyor" göstergesinden farklı olarak sitenin GERÇEKTEN yanıt verdiğini doğrular.
    /// Sonuç konsola ve alert olarak raporlanır.
    func healthCheck(_ domain: Domain) {
        Task {
            let url = domain.url
            log(key: "log.dom.healthCheckStart", args: [domain.name, url], type: .command)
            // -k: yerel mkcert sertifikası; -m 6: 6sn zaman aşımı; -L: yönlendirmeleri izle
            let r = await Shell.bashAsync(
                "curl -skL -o /dev/null -m 6 -w '%{http_code}' \(Shell.quote(url)) 2>/dev/null"
            )
            let code = r.output.trimmingCharacters(in: .whitespacesAndNewlines)

            let title: String
            let message: String
            if let c = Int(code), (200..<400).contains(c) {
                log(key: "log.dom.healthOk", args: [domain.name, code], type: .success)
                title = String(format: Localizer.shared.t("dom.health.ok.title"), domain.name)
                message = String(format: Localizer.shared.t("dom.health.ok.msg"), code, url)
            } else if code == "000" || code.isEmpty {
                log(key: "log.dom.healthUnreachable", args: [domain.name], type: .error)
                title = String(format: Localizer.shared.t("dom.health.unreachable.title"), domain.name)
                message = String(format: Localizer.shared.t("dom.health.unreachable.msg"), domain.webServer.displayName)
            } else if code == "502" || code == "503" || code == "504" {
                log(key: "log.dom.healthBackendDown", args: [domain.name, code], type: .warning)
                title = String(format: Localizer.shared.t("dom.health.backendDown.title"), code)
                message = Localizer.shared.t("dom.health.backendDown.msg")
            } else {
                log(key: "log.dom.healthUnexpected", args: [domain.name, code], type: .warning)
                title = String(format: Localizer.shared.t("dom.health.unexpected.title"), domain.name, code)
                message = String(format: Localizer.shared.t("dom.health.unexpected.msg"), code, url)
            }
            activeAlert = AppAlert(title: title, message: message)
        }
    }

    /// Domaine ait URL'yi belirtilen web sunucusu üzerinden açar.
    func openInBrowser(_ domain: Domain, via server: WebServer, httpPort: Int? = nil, httpsPort: Int? = nil) {
        let scheme  = domain.sslEnabled ? "https" : "http"
        let port    = domain.sslEnabled ? (httpsPort ?? server.httpsPort) : (httpPort ?? server.httpPort)
        let isStd   = (domain.sslEnabled && port == 443) || (!domain.sslEnabled && port == 80)
        let portStr = isStd ? "" : ":\(port)"
        if let url = URL(string: "\(scheme)://\(domain.name)\(portStr)") {
            NSWorkspace.shared.open(url)
        }
    }

    func openInFinder(_ domain: Domain) {
        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: domain.sitePath)
    }

    func openStartScript(_ domain: Domain) {
        let path = NativeProcessManager.startScriptPath(for: domain)
        guard FileHelper.exists(path) else {
            log(key: "log.dom.startScriptNotFound", args: [path], type: .warning); return
        }
        NSWorkspace.shared.open(URL(fileURLWithPath: path))
    }

    /// Log dosyası oku — error ve access loglar için ortak metod
    private func readLog(path: String, label: String) -> String {
        guard FileHelper.exists(path) else {
            return "Henüz \(label) oluşmamış.\nYol: \(path)"
        }
        return FileHelper.readString(path) ?? "\(label) okunamadı.\nYol: \(path)"
    }

    func readErrorLog(for domain: Domain) -> String {
        readLog(path: domain.errorLogPath, label: "error log")
    }

    func readAccessLog(for domain: Domain) -> String {
        readLog(path: domain.accessLogPath, label: "access log")
    }

    func openErrorLog(_ domain: Domain) {
        guard FileHelper.exists(domain.errorLogPath) else { log(key: "log.dom.errorLogNotFound", type: .warning); return }
        NSWorkspace.shared.open(URL(fileURLWithPath: domain.errorLogPath))
    }

    func openAccessLog(_ domain: Domain) {
        guard FileHelper.exists(domain.accessLogPath) else { log(key: "log.dom.accessLogNotFound", type: .warning); return }
        NSWorkspace.shared.open(URL(fileURLWithPath: domain.accessLogPath))
    }

    /// Domain çalışma durumlarını günceller.
    ///
    /// - Parameters:
    ///   - apacheRunning: Apache durumu dışarıdan biliniyorsa geçilir (süreç kontrolü atlanır).
    ///     `nil` → kendi içinde `Shell.isProcessAlive("httpd")` ile kontrol eder.
    ///   - nginxRunning: Nginx durumu dışarıdan biliniyorsa geçilir (süreç kontrolü atlanır).
    ///     `nil` → kendi içinde `Shell.isProcessAlive("nginx")` ile kontrol eder.
    func refreshStatus(apacheRunning: Bool? = nil, nginxRunning: Bool? = nil) {
        guard Shell.isBrewInstalled else { return }
        Task {
            // Dışarıdan verilmişse pgrep çalıştırma — ServiceManager zaten nc ile kontrol etti
            let apache = if let a = apacheRunning { a } else {
                await Shell.isProcessAlive("httpd")
            }
            let nginx = if let n = nginxRunning { n } else {
                await Shell.isProcessAlive("nginx")
            }

            // Değer-tipi anlık görüntü üzerinde çalış — await sırasında kullanıcı domain
            // silerse pozisyonel index (domains[i]) sınır dışına çıkıp çökerdi. Durumlar
            // id ile hesaplanıp id ile geri yazılır; silinen domain sessizce atlanır.
            let snapshot = domains
            var statuses: [UUID: Bool] = [:]
            for d in snapshot {
                switch d.platform {
                case .python, .nodejs, .dotnet:
                    statuses[d.id] = await NativeProcessManager.isRunning(domain: d)
                default:
                    // Devre dışı bırakılmış domainin vhost'u ve /etc/hosts girişi
                    // SİLİNMİŞTİR — web sunucusu ayakta olsa da bu site servis
                    // edilmez. Sunucunun durumunu domainin durumu gibi göstermek
                    // satırda yeşil "çalışıyor" noktası çizip kullanıcıyı yanıltıyordu.
                    // App platformları bilerek dışarıda: orada `isRunning` gerçek bir
                    // süreç denetimidir ve Başlat/Durdur düğmesini sürer.
                    statuses[d.id] = d.isEnabled && (d.webServer == .nginx ? nginx : apache)
                }
            }
            for (id, running) in statuses {
                if let idx = domains.firstIndex(where: { $0.id == id }) {
                    domains[idx].isRunning = running
                }
            }
        }
    }

    // MARK: - Build / Run

    /// Build komutunu site klasöründe çalıştırır, çıktıyı akış halinde döndürür.
    func runBuildCommand(for domain: Domain, progress: @escaping (String) -> Void) async -> Bool {
        guard let cmd = domain.buildCommand, !cmd.isEmpty else {
            progress("⚠️ Build komutu tanımlı değil\n"); return false
        }
        log(key: "log.dom.buildStarting", args: [cmd], type: .command)
        progress("$ \(cmd)\n")

        // Komut KULLANICIDAN geliyor. `npm run dev` / `vite` gibi hiç bitmeyen bir komut
        // yazılırsa süresiz beklemek bu task'ı kalıcı olarak asardı (build paneli sonsuza
        // kadar "çalışıyor" kalır). 10 dakika gerçek bir derleme için fazlasıyla yeterli.
        let r = await Shell.streamBash(
            "cd \(Shell.quote(domain.sitePath)) && \(cmd) 2>&1",
            timeout: 600
        ) { line in
            progress(line + "\n")
        }

        if r.isSuccess {
            log(key: "log.dom.buildDone", args: [domain.name], type: .success)
            progress("\n✅ Tamamlandı\n")
        } else {
            log(key: "log.dom.buildFailed", args: [r.error], type: .error)
            progress("\n❌ Hata (kod \(r.exitCode)): \(r.error)\n")
        }
        return r.isSuccess
    }

    /// Node.js: package.json var ama node_modules yoksa bağımlılıkları otomatik kurar.
    /// Python'daki ensureEnvironment / .NET'teki ensureDotnetProject ile simetrik —
    /// ilk başlatmada "Cannot find module" çökmesini önler. node_modules varsa hızla geçer.
    private func ensureNodeModules(domain: Domain) async {
        let site = domain.sitePath
        guard FileHelper.exists("\(site)/package.json"),
              !FileHelper.exists("\(site)/node_modules") else { return }

        log(key: "log.dom.npmInstalling", type: .command)
        // Domain'in Node sürümünün bin dizini önde olsun (doğru npm kullanılsın)
        let nodeBin = domain.nodeVersion?.binDir ?? "\(PathConfig.brewBin)"
        let r = await Shell.bashAsync(
            "cd \(Shell.quote(site)) && PATH=\(Shell.quote(nodeBin)):\"$PATH\" npm install --no-audit --no-fund 2>&1"
        )
        if r.isSuccess {
            log(key: "log.dom.npmInstalled", type: .success)
        } else {
            // Başlatmayı engelleme — npm hatası app.log'da da görünecektir
            let tail = r.output.components(separatedBy: "\n").suffix(4).joined(separator: " | ")
            log(key: "log.dom.npmInstallFailed", args: [tail], type: .warning)
        }
    }

    // MARK: - Python Süreç Yönetimi

    /// Python uygulamasını başlatır.
    /// 1. `ensureEnvironment`: venv yoksa oluşturur, paketleri kurar, Django projesi başlatır.
    /// 2. `NativeProcessManager.start`: `start.sh` ile nohup başlatma.
    func startPythonApp(domain: Domain) async {
        log(key: "log.dom.appStarting", args: [domain.name], type: .command)
        await ensureDependencies(for: domain)

        if PythonProcessManager.detectVenvBin(at: domain.sitePath) == nil {
            log(key: "log.dom.venvMissing", type: .info)
        }

        let ready = await PythonProcessManager.ensureEnvironment(for: domain)
        guard ready else {
            log(key: "log.dom.appStartFailedEnv", args: [domain.name], type: .error)
            refreshStatus()
            return
        }

        let ok = await NativeProcessManager.start(domain: domain)
        if ok {
            log(key: "log.dom.appStarted", args: [domain.name], type: .success)
            // Uygulama ayakta — bağlı web sunucusu (proxy) durmuşsa otomatik başlat + reload
            await reloadWebServer(for: domain, autoStart: true)
        } else {
            log(key: "log.dom.appStartFailed", args: [domain.name], type: .error)
            activeAlert = await buildStartAlert(for: domain)
        }
        refreshStatus()
    }

    /// Çalışan Python uygulamasını durdurur.
    func stopPythonApp(domain: Domain) async {
        log(key: "log.dom.appStopping", args: [domain.name], type: .command)
        await NativeProcessManager.stop(domain: domain)
        log(key: "log.dom.appStopped", args: [domain.name], type: .info)
        refreshStatus()
    }

    // MARK: - .NET Proje Yönetimi

    /// Site dizininde .csproj yoksa `dotnet new webapi` ile yeni proje oluşturur.
    /// Mevcut .csproj yanlış framework hedefliyorsa `<TargetFramework>` satırını düzeltir.
    /// - Returns: `true` → başlatmaya hazır, `false` → oluşturma/düzeltme başarısız
    /// Kurulu .NET SDK'larına göre kullanılabilir (dotnetBin, frameworkMoniker) çözer.
    /// İstenen sürümün SDK'sı yoksa kurulu EN YÜKSEK sürüme düşer — `dotnet new` "net8.0 geçerli
    /// değer değil" hatasıyla patlamak yerine kurulu sürümle proje üretilir.
    /// - Returns: bin/moniker; `installed=false` → hiç SDK yok (kurulum gerekli).
    private func resolveDotnetTarget(for domain: Domain) async -> (bin: String, moniker: String, installed: Bool, fellBack: Bool) {
        let requestedMajor = Int(domain.dotnetVersion?.majorVersion ?? "9") ?? 9

        // 1) İstenen sürümün SDK'sı kurulu mu? (opt/dotnet@X)
        if let v = domain.dotnetVersion, FileHelper.exists(v.versionedBin) {
            return (v.versionedBin, v.frameworkMoniker, true, false)
        }

        // 2) Global/mevcut dotnet — hangi major SDK'lar kurulu?
        let bin = PathConfig.dotnet
        guard FileHelper.exists(bin) else {
            return (bin, "net\(requestedMajor).0", false, false)
        }
        let list = await Shell.bashAsync("\(Shell.quote(bin)) --list-sdks 2>/dev/null")
        let majors = Set(list.output.components(separatedBy: .newlines).compactMap { line -> Int? in
            Int(line.trimmingCharacters(in: .whitespaces).components(separatedBy: ".").first ?? "")
        })
        guard !majors.isEmpty else {
            return (bin, "net\(requestedMajor).0", false, false)
        }
        // İstenen major kuruluysa onu; değilse en yükseği kullan (fallback)
        if majors.contains(requestedMajor) {
            return (bin, "net\(requestedMajor).0", true, false)
        }
        let best = majors.max()!
        return (bin, "net\(best).0", true, true)
    }

    enum DotnetStart { case template, run, refuse }

    /// Kökünde `.csproj` olmayan bir klasör nasıl başlatılır?
    ///
    /// Şablon YALNIZCA boş klasöre kurulur. Eskiden dolu klasöre de `--force` ile kuruluyor,
    /// projesi alt klasörde duran ya da yayımlanmış bir uygulamanın dosyaları eziliyordu.
    static func dotnetStart(files: [String], command: String?) -> DotnetStart {
        if files.allSatisfy({ $0.hasPrefix(".") }) { return .template }
        let isPlainRun = ["", "dotnet run", "dotnet run --no-launch-profile"]
            .contains((command ?? "").trimmingCharacters(in: .whitespaces))
        let hasProject = files.contains { $0.hasSuffix(".fsproj") || $0.hasSuffix(".vbproj") }
        return hasProject || !isPlainRun ? .run : .refuse
    }

    private func ensureDotnetProject(domain: Domain) async -> Bool {
        let sitePath = domain.sitePath

        // Kurulu SDK'ya göre gerçek framework ve binary'yi çöz (net8.0 istenip 9 kuruluysa 9'a düşer)
        let target = await resolveDotnetTarget(for: domain)
        guard target.installed else {
            log(key: "log.dom.dotnetSdkMissing", type: .error)
            activeAlert = AppAlert(title: Localizer.shared.t("dom.alert.dotnetMissing.title"),
                                   message: String(format: Localizer.shared.t("dom.alert.dotnetMissing.msg"), domain.name))
            return false
        }
        let frameworkMoniker = target.moniker
        let dotnetBin        = target.bin
        if target.fellBack {
            log(key: "log.dom.dotnetVersionFallback", args: [domain.dotnetVersion?.rawValue ?? "?", frameworkMoniker], type: .warning)
        }

        // ── .csproj mevcut mu? ────────────────────────────────────────────
        let csprojFind = await Shell.bashAsync(
            "ls \(Shell.quote(sitePath))/*.csproj 2>/dev/null | head -1"
        )
        if csprojFind.hasOutput {
            let csprojPath = csprojFind.output.trimmingCharacters(in: .whitespacesAndNewlines)

            // Doğru framework mi?
            let correct = await Shell.bashAsync(
                "grep -q '<TargetFramework>\(frameworkMoniker)</TargetFramework>' \(Shell.quote(csprojPath)) 2>/dev/null"
            ).isSuccess

            if correct {
                log(key: "log.dom.dotnetProjectExists", args: [frameworkMoniker], type: .info)
                // Mevcut projeye de eksikse kök info sayfası + UTF-8 + reverse-proxy yamalarını
                // uygula (idempotent — zaten varsa dokunmaz). Böylece eski projeler de düzelir.
                patchDotnetProgramCs(at: sitePath, moniker: frameworkMoniker, domain: domain)
                return true
            }

            // Yanlış framework — <TargetFramework> satırını güncelle (kullanıcı koduna dokunma)
            log(key: "log.dom.csprojWrongFramework", args: [frameworkMoniker], type: .warning)
            if var content = FileHelper.readString(csprojPath),
               let range = content.range(
                   of: #"<TargetFramework>net[^<]+</TargetFramework>"#,
                   options: .regularExpression) {
                content.replaceSubrange(
                    range,
                    with: "<TargetFramework>\(frameworkMoniker)</TargetFramework>"
                )
                if FileHelper.write(content, to: csprojPath) {
                    log(key: "log.dom.csprojUpdated", args: [frameworkMoniker], type: .success)
                    // Eski bin/obj artefaktları silinsin — yanlış framework ile derlenmişler
                    _ = await Shell.bashAsync(
                        "rm -rf \(Shell.quote(sitePath + "/bin")) \(Shell.quote(sitePath + "/obj")) 2>/dev/null"
                    )
                    patchDotnetProgramCs(at: sitePath, moniker: frameworkMoniker, domain: domain)
                    writeConfigFiles(for: domain)
                    // Framework değişti — bin/obj silindi; bir kez yeniden derle
                    await buildDotnetProject(sitePath: sitePath, dotnetBin: dotnetBin)
                    return true
                }
            }
            log(key: "log.dom.csprojUpdateFailed", type: .error)
            return false
        }

        // ── Kökte .csproj yok ─────────────────────────────────────────────
        switch Self.dotnetStart(files: FileHelper.contentsOfDirectory(sitePath), command: domain.appCommand) {
        case .template: break
        case .run:      return true
        case .refuse:
            log(key: "log.dom.dotnetNoProject", args: [sitePath], type: .error)
            activeAlert = AppAlert(title: Localizer.shared.t("dom.alert.dotnetNoProject.title"),
                                   message: String(format: Localizer.shared.t("dom.alert.dotnetNoProject.msg"), sitePath))
            return false
        }
        log(key: "log.dom.dotnetProjectCreating", args: [frameworkMoniker], type: .info)

        // Proje adı: domain adından geçerli bir C# identifier üret
        let projectName = domain.name
            .components(separatedBy: CharacterSet.alphanumerics.union(.init(charactersIn: "_")).inverted)
            .filter { !$0.isEmpty }
            .joined(separator: "_")
            .prefix(1).uppercased()
            + domain.name
                .components(separatedBy: CharacterSet.alphanumerics.union(.init(charactersIn: "_")).inverted)
                .filter { !$0.isEmpty }
                .joined(separator: "_")
                .dropFirst()

        let r = await Shell.bashAsync(
            "\(Shell.quote(dotnetBin)) new webapi --name \(Shell.quote(projectName)) --output \(Shell.quote(sitePath)) --framework \(Shell.quote(frameworkMoniker)) 2>&1"
        )

        if r.isSuccess {
            log(key: "log.dom.dotnetProjectCreated", args: [projectName, frameworkMoniker], type: .success)
            // Nginx reverse proxy uyumluluğu + kök info sayfası + UTF-8
            patchDotnetProgramCs(at: sitePath, moniker: frameworkMoniker, domain: domain)
            writeConfigFiles(for: domain)
            // İşlem sırası: kurulum → şablon → BİR KEZ DERLE → (çağıran) başlat
            await buildDotnetProject(sitePath: sitePath, dotnetBin: dotnetBin)
            return true
        } else {
            log(key: "log.dom.dotnetProjectCreateFailed", args: [r.error.isEmpty ? r.output : r.error], type: .error)
            return false
        }
    }

    /// .NET projesini bir kez derler (kurulum/şablon sonrası). `dotnet run` ilk çalıştırmada
    /// zaten derler; burada önden derlemek hataları erken yakalar ve ilk başlatmayı hızlandırır.
    /// Derleme başarısızsa uyarır ama akışı durdurmaz — `dotnet run` hatayı yine gösterecektir.
    private func buildDotnetProject(sitePath: String, dotnetBin: String) async {
        log(key: "log.dom.dotnetBuilding", type: .command)
        let r = await Shell.bashAsync(
            "cd \(Shell.quote(sitePath)) && \(Shell.quote(dotnetBin)) build -c Debug --nologo 2>&1"
        )
        if r.isSuccess {
            log(key: "log.dom.dotnetBuildOk", type: .success)
        } else {
            // Son birkaç anlamlı satırı göster (tüm MSBuild çıktısı konsolu boğmasın)
            let tail = r.output.components(separatedBy: "\n")
                .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                .suffix(6).joined(separator: "\n")
            log(key: "log.dom.dotnetBuildWarned", args: [tail], type: .warning)
        }
    }

    /// `dotnet new` çıktısını yapılandırır (idempotent — her adım zaten varsa atlanır):
    ///   • `using Microsoft.AspNetCore.HttpOverrides;` ekler
    ///   • `app.UseForwardedHeaders(...)` ekler (nginx/Apache X-Forwarded-* başlıkları)
    ///   • `app.UseHttpsRedirection();` kaldırır (HTTPS'i web sunucusu halleder)
    ///   • Statik dosya sunumu ekler → `wwwroot/index.html` kök `/` info sayfası olur
    ///   • Kısa `/info` JSON ucu ekler (çalışma zamanı sürümü)
    ///   • Konsol çıktısına UTF-8 kodlaması ayarlar
    /// Not: Büyük HTML C# ham-string girinti kuralları kırılgan olduğundan info sayfası
    /// ayrı statik dosyaya (wwwroot/index.html) yazılır — kaçış/girinti derdi olmaz.
    private func patchDotnetProgramCs(at sitePath: String, moniker: String, domain: Domain) {
        // İnfo sayfasını statik dosya olarak yaz (Türkçe + UTF-8, tam serbest HTML)
        writeDotnetInfoPage(at: sitePath, moniker: moniker, domain: domain)

        let programPath = "\(sitePath)/Program.cs"
        guard var src = FileHelper.readString(programPath) else { return }

        var changed = false

        // 1. using Microsoft.AspNetCore.HttpOverrides ekle (üste)
        if !src.contains("HttpOverrides") {
            src = "using Microsoft.AspNetCore.HttpOverrides;\n" + src
            changed = true
        }

        // 2. UseHttpsRedirection'ı kaldır (HTTPS yönlendirmesini web sunucusu halleder)
        if src.contains("app.UseHttpsRedirection();") {
            src = src.replacingOccurrences(
                of: "\napp.UseHttpsRedirection();\n",
                with: "\n// HTTPS yönlendirmesi web sunucusu (nginx/Apache) tarafından yapılıyor.\n"
            )
            changed = true
        }

        // 3. UseForwardedHeaders + UTF-8 — app.Build()'dan hemen sonra
        if !src.contains("UseForwardedHeaders") {
            let marker = "var app = builder.Build();"
            let block = """
            \(marker)

            // Türkçe karakterler için konsol çıktısı UTF-8
            System.Console.OutputEncoding = System.Text.Encoding.UTF8;

            // Reverse proxy (nginx/Apache): X-Forwarded-For / X-Forwarded-Proto
            app.UseForwardedHeaders(new ForwardedHeadersOptions
            {
                ForwardedHeaders = ForwardedHeaders.XForwardedFor | ForwardedHeaders.XForwardedProto
            });
            """
            src = src.replacingOccurrences(of: marker, with: block)
            changed = true
        }

        // 3b. Statik dosya sunumu — AYRI adım (eski projelerde UseForwardedHeaders zaten olabilir;
        //     o durumda 3. adım atlanır ama statik sunum yine eklenmeli). Idempotent.
        //     Build() satırından hemen sonra eklenir (deterministik anchor). Statik dosyaların
        //     forwarded-header'lardan önce sunulması işlevsel olarak sorunsuzdur.
        if !src.contains("UseStaticFiles") {
            let anchor = "var app = builder.Build();"
            let insertion = """
            \(anchor)

            // wwwroot/index.html kök "/" adresinde info sayfası olarak sunulur
            app.UseDefaultFiles();
            app.UseStaticFiles();
            """
            if let range = src.range(of: anchor) {
                src.replaceSubrange(range, with: insertion)
                changed = true
            }
        }

        // 4. Kısa /info JSON ucu — app.Run()'dan hemen önce (idempotent)
        if !src.contains("MapGet(\"/info\"") {
            let infoRoute = """
            // Sürüm bilgisi (JSON) — programatik erişim için
            app.MapGet("/info", () => Results.Json(new
            {
                domain = "\(domain.name)",
                runtime = System.Runtime.InteropServices.RuntimeInformation.FrameworkDescription,
                targetFramework = "\(moniker)",
                environment = app.Environment.EnvironmentName
            }));

            app.Run();
            """
            if let range = src.range(of: "app.Run();") {
                src.replaceSubrange(range, with: infoRoute)
                changed = true
            }
        }

        if changed, FileHelper.write(src, to: programPath) {
            log(key: "log.dom.programCsPatched", type: .success)
        }
    }

    /// ASP.NET projesi için `wwwroot/index.html` info sayfasını yazar (idempotent — varsa dokunmaz).
    /// Tam serbest HTML: Türkçe karakterler + UTF-8 + hedef framework bilgisi. Kök `/` adresinde sunulur.
    private func writeDotnetInfoPage(at sitePath: String, moniker: String, domain: Domain) {
        let wwwroot   = "\(sitePath)/wwwroot"
        let indexPath = "\(wwwroot)/index.html"
        guard !FileHelper.exists(indexPath) else { return }   // kullanıcı sayfasını ezme
        FileHelper.createDirectory(wwwroot)
        let html = """
        <!doctype html>
        <html lang="tr">
        <head>
            <meta charset="utf-8">
            <meta name="viewport" content="width=device-width, initial-scale=1">
            <title>\(domain.name) — ASP.NET Core</title>
        </head>
        <body style="font-family:-apple-system,BlinkMacSystemFont,'Segoe UI',Roboto,sans-serif;max-width:680px;margin:8vh auto;padding:0 24px;color:#1d1d1f;line-height:1.6">
            <h1 style="font-size:2em;margin-bottom:4px">🟣 ASP.NET Core Çalışıyor</h1>
            <p style="color:#6e6e73;margin-top:0"><strong>\(domain.name)</strong> hizmeti aktif ve UTF-8 destekli.</p>
            <table style="border-collapse:collapse;margin-top:24px;font-size:15px">
                <tr><td style="padding:6px 16px 6px 0;color:#6e6e73">Hedef Framework</td><td style="padding:6px 0"><code>\(moniker)</code></td></tr>
                <tr><td style="padding:6px 16px 6px 0;color:#6e6e73">Sunucu</td><td style="padding:6px 0"><code>\(domain.webServer.displayName)</code> reverse proxy</td></tr>
                <tr><td style="padding:6px 16px 6px 0;color:#6e6e73">Türkçe Test</td><td style="padding:6px 0">ç ğ ı ö ş ü — İĞÜŞÖÇ ✓</td></tr>
            </table>
            <h2 style="font-size:1.15em;margin-top:32px">Örnek Uç Noktalar</h2>
            <ul>
                <li><a href="/weatherforecast">/weatherforecast</a> — örnek JSON verisi (hava durumu tahmini)</li>
                <li><a href="/info">/info</a> — çalışma zamanı sürüm bilgisi (JSON)</li>
            </ul>
            <p style="color:#a1a1a6;font-size:13px;margin-top:32px">Bu sayfa BRAMPP tarafından otomatik oluşturuldu. <code>wwwroot/index.html</code> dosyasından düzenleyebilirsiniz.</p>
        </body>
        </html>
        """
        if FileHelper.write(html, to: indexPath) {
            log(key: "log.dom.dotnetInfoPageCreated", type: .info)
        }
    }

    // MARK: - Native App (Node.js / .NET)

    /// Node.js / .NET uygulamasını NativeProcessManager ile başlatır (PM2 gerektirmez).
    /// .NET için önce proje varlığı kontrol edilir; yoksa veya yanlış framework ise otomatik düzeltilir.
    func startNativeApp(domain: Domain) async {
        log(key: "log.dom.appStarting", args: [domain.name], type: .command)
        await ensureDependencies(for: domain)

        // .NET: proje yoksa veya yanlış framework'sa düzelt
        if domain.platform == .dotnet {
            let ready = await ensureDotnetProject(domain: domain)
            guard ready else {
                log(key: "log.dom.appStartFailedProject", args: [domain.name], type: .error)
                refreshStatus()
                return
            }
        }

        // Node.js: node_modules yoksa bağımlılıkları OTOMATİK kur (Python venv /
        // .NET build ile simetrik). Aksi halde ilk başlatma MODULE_NOT_FOUND ile çöker
        // ve kullanıcı elle "Derle/Kur" çalıştırmak zorunda kalırdı.
        if domain.platform == .nodejs {
            await ensureNodeModules(domain: domain)
        }

        let ok = await NativeProcessManager.start(domain: domain)
        if ok {
            log(key: "log.dom.appStarted", args: [domain.name], type: .success)
            // Uygulama ayakta — bağlı web sunucusu (proxy) durmuşsa otomatik başlat + reload
            await reloadWebServer(for: domain, autoStart: true)
        } else {
            log(key: "log.dom.appStartFailed", args: [domain.name], type: .error)
            activeAlert = await buildStartAlert(for: domain)
        }
        refreshStatus()
    }

    /// Çalışan Node.js / .NET uygulamasını durdurur.
    func stopNativeApp(domain: Domain) async {
        log(key: "log.dom.appStopping", args: [domain.name], type: .command)
        await NativeProcessManager.stop(domain: domain)
        log(key: "log.dom.appStopped", args: [domain.name], type: .info)
        refreshStatus()
    }

    // MARK: - Başlatma Hatası Analizi

    /// Başlatma sonrası log'u okur; port çakışması veya genel hata için uyarı mesajı oluşturur.
    private func buildStartAlert(for domain: Domain) async -> AppAlert {
        let recent = await NativeProcessManager.readLogs(for: domain, lines: 30)
        let lines  = recent.components(separatedBy: "\n")

        // Port çakışması satırını ara: "Port :8001 zaten kullanımda — PID: 12345 (uvicorn)"
        if let conflict = lines.first(where: { $0.contains("zaten kullanımda") }) {
            // Port numarasını çıkar
            let port = domain.port.map { ":\($0)" } ?? ""
            // PID kısmını çıkar (varsa)
            var detail = conflict
            if let range = conflict.range(of: "❌ ") { detail = String(conflict[range.upperBound...]) }
            return AppAlert(
                title:   "Port\(port) Zaten Kullanımda",
                message: "\(detail)\n\nÖnce portu kullanan süreci durdurun veya domain ayarlarından farklı bir port seçin."
            )
        }

        // Genel başlatma hatası
        let hint = domain.platform == .dotnet
            ? "dotnet build çıktısını ve app.log dosyasını kontrol edin."
            : "app.log dosyasını inceleyerek hatanın kaynağını bulabilirsiniz."
        return AppAlert(
            title:   "\(domain.name) Başlatılamadı",
            message: hint
        )
    }
}
