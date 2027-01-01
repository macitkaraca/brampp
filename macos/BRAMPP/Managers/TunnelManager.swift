import SwiftUI
import Combine

/// Cloudflare Quick Tunnel yönetimi — yerel bir alan adını geçici, herkese açık bir
/// `*.trycloudflare.com` adresine bağlar.
///
/// GÜVENLİK NOTU: bu sınıfın açtığı her tünel, geliştirme sitesini internete çıkarır.
/// Geliştirme siteleri çoğu zaman kimlik doğrulaması olmadan, hata ayıklama açık ve
/// yanında phpMyAdmin ile durur. Bu yüzden:
///   • hiçbir tünel kalıcı değildir ve otomatik başlamaz,
///   • uygulama kapanırken hepsi KOŞULSUZ durdurulur (`stopAll`),
///   • başlatma her zaman kullanıcının ya da açıkça izin verilmiş bir MCP çağrısının
///     eylemidir — arka planda kendiliğinden açılmaz.
@MainActor
final class TunnelManager: BaseManager {

    /// Alan adı → tünel. Yalnızca bellekte; diske YAZILMAZ.
    @Published private(set) var tunnels: [String: Tunnel] = [:] { didSet { keepAwake(activeCount > 0) } }

    /// Son başlatma denemesinin engellenme nedeni — arayüz bunu gösterir.
    @Published private(set) var lastBlock: ShareBlock?
    /// Son port paylaşımı denemesinin reddedilme nedeni.
    @Published private(set) var lastPortRefusal: PortRefusal?

    /// Adresin log dosyasında belirmesi için beklenecek süre.
    static let urlTimeout: TimeInterval = 30
    /// `.starting` bundan uzun sürdüyse başlatma akışı bitmiş, kayıt takılı kalmıştır.
    static let startLimit = urlTimeout + 15

    var activeCount: Int { tunnels.values.filter(\.isLive).count }

    /// "Durdurulacak bir şey var mı?" — `activeCount` bu soruyu YANITLAMAZ.
    ///
    /// Adresi henüz gelmemiş bir paylaşım (`.starting`) yarım dakika sürebiliyor ve
    /// o süre boyunca `isLive` false olduğu için "tümünü durdur" düğmesi görünmüyordu:
    /// kullanıcı, tam da beklemekten vazgeçtiği anda iptal edemiyordu. `.failed` kayıtlar
    /// ise sayılmaz — onlarda durdurulacak bir süreç zaten yok.
    var stoppableCount: Int {
        tunnels.values.filter { if case .failed = $0.state { return false }; return true }.count
    }

    func tunnel(for domainName: String) -> Tunnel? { tunnels[domainName] }

    // MARK: - Uyku

    /// Açıkken Mac boşta kaldığı için uyumaz; ekran kararabilir. Uzun uykuda Cloudflare tüneli siler, gönderilen adres bir daha
    /// açılmaz (bkz. `watchLoss`). BRAMPP kapanınca ya da çökünce macOS kendiliğinden bırakır.
    private(set) var awake: NSObjectProtocol?

    private func keepAwake(_ isSharing: Bool) {
        guard isSharing != (awake != nil) else { return }
        if let awake { ProcessInfo.processInfo.endActivity(awake) }
        awake = isSharing ? ProcessInfo.processInfo.beginActivity(options: .idleSystemSleepDisabled, reason: Localizer.shared.t("dom.share.awakeReason")) : nil
    }

    // MARK: - Bu sürecin sahiplendiği PID'ler

    /// BU süreçte başlatılmış cloudflared PID'leri → tünelin dizin anahtarı.
    ///
    /// Neden var: `PathConfig.tunnels` yalnızca `$HOME`'a bağlıdır, yani aynı kullanıcının
    /// çalıştırdığı HER BRAMPP kopyası (kurulu uygulama, Xcode'un Debug derlemesi, XCTest
    /// ana uygulaması) aynı dizini paylaşır. Dizindeki PID'lere sahiplik sormadan sinyal
    /// göndermek — açılışta da ÇIKIŞTA da — canlı bir kopyanın tünelini öldürür.
    /// Bu kayıt, "bu süreç hangi tünelleri açtı" sorusunun TEK doğru yanıtıdır ve hem
    /// açılış toparlamasının atlama ölçütü hem de çıkış kapatmasının HEDEF listesidir.
    ///
    /// Anahtar da saklanır (yalnızca PID değil): çıkışta süreci öldürdükten sonra hangi
    /// `.pid`/`.log` dosyalarının bize ait olduğunu bilmenin başka yolu yok.
    ///
    /// `nonisolated`: kayıt `applicationShouldTerminate` içinden, ana aktörü
    /// bekleyemeyecek bir bağlamda da okunur. Erişim kilitle korunur.
    nonisolated(unsafe) private static var ownedPIDs: [Int: String] = [:]
    nonisolated private static let ownedLock = NSLock()

    nonisolated static func rememberOwned(_ pid: Int, key: String, guardian: Process? = nil) {
        ownedLock.lock(); defer { ownedLock.unlock() }
        ownedPIDs[pid] = key
        guards[pid] = guardian
    }

    nonisolated static func forgetOwned(_ pid: Int) {
        ownedLock.lock(); defer { ownedLock.unlock() }
        ownedPIDs.removeValue(forKey: pid)
        guards.removeValue(forKey: pid)?.terminate()        // tünel hâlâ yaşıyorsa o da kapanır: aynı süreç grubundalar
    }

    /// Tünel PID'i → bekçisi. BRAMPP çökerse ya da zorla kapatılırsa tüneli bekçi kapatır; yoksa site, BRAMPP bir
    /// daha açılana kadar internette kalırdı.
    ///
    /// Bekçi, yazma ucu yalnızca bu süreçte duran bir borudan okur. Süreç nasıl ölürse ölsün çekirdek o ucu kapatır,
    /// okuma biter ve sıra tünele gelir. Zamanlayıcıyla yoklamaz.
    nonisolated(unsafe) private static var guards: [Int: Process] = [:]

    /// Tüneli bekçinin kendisi başlatır: ayrı başlatılsaydı, ikisinin arasında kapanan BRAMPP tüneli bekçisiz bırakırdı.
    /// - `$(…)`: tünel bekçinin alt süreci olmaz. Olsaydı kendiliğinden kapandığında toplanmaz, yaşıyor görünürdü.
    /// - `trap`: BRAMPP bu arada kapandıysa PID'i yazmak bekçiyi öldürmesin.
    /// - Tünel tam doğarken de ölünebilir: kabuk cloudflared'e dönüşene kadar, en çok bir dakika, kimliği yeniden sorulur.
    private static func guardScript(_ command: String) -> String {
        """
        pid=$(nohup \(command) </dev/null >/dev/null 2>&1 & echo $!)
        trap '' PIPE
        echo "$pid"
        exec >/dev/null
        read -r _
        n=300
        while [ $n -gt 0 ] && kill -0 "$pid"; do
          case "$(ps -o comm= -p "$pid")" in *cloudflared*) exec kill -9 "$pid" ;; esac
          sleep 0.2; n=$((n - 1))
        done
        """
    }

    /// Sahiplik kaydını da tutar: açılış toparlaması bu sürece DOKUNMAZ, çıkış kapatması yalnızca bu kayıttakileri hedefler.
    /// - Returns: tünelin PID'i; `nil`: başlamadı.
    static func spawn(_ command: String, key: String) async -> Int? {
        let guardian = Process(), line = Pipe(), output = Pipe()
        guardian.executableURL = URL(fileURLWithPath: "/bin/bash")
        guardian.arguments = ["-c", guardScript(command)]
        guardian.environment = Shell.shellEnv
        guardian.standardInput = line
        guardian.standardOutput = output
        guardian.standardError = FileHandle.nullDevice
        // Başka bir alt süreç yazma ucunu miras alsaydı, o yaşadıkça bekçi uyanmazdı.
        _ = fcntl(line.fileHandleForWriting.fileDescriptor, F_SETFD, FD_CLOEXEC)
        guard (try? guardian.run()) != nil else { return nil }
        let reader = output.fileHandleForReading
        let answer = await withCheckedContinuation { c in
            DispatchQueue.global(qos: .userInitiated).async { c.resume(returning: reader.availableData) }
        }
        guard let pid = Int(String(decoding: answer, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        rememberOwned(pid, key: key, guardian: guardian)
        return pid
    }

    nonisolated static func isOwned(_ pid: Int) -> Bool {
        ownedLock.lock(); defer { ownedLock.unlock() }
        return ownedPIDs[pid] != nil
    }

    /// Kaydın o andaki kopyası — kilidi tutarak dolaşmamak için.
    nonisolated static var ownedSnapshot: [Int: String] {
        ownedLock.lock(); defer { ownedLock.unlock() }
        return ownedPIDs
    }

    /// Yalnızca testler için: süreç genelindeki kayıt testler arasında sızmasın.
    nonisolated static func resetOwnedForTesting() {
        ownedLock.lock(); defer { ownedLock.unlock() }
        ownedPIDs.removeAll()
    }

    // MARK: - Komut kurma

    /// cloudflared'in yerelde hedefleyeceği adres — DOĞRUDAN 127.0.0.1.
    ///
    /// Alan adını hedeflemek her isteğe ad çözümlemesi maliyeti bindiriyordu. `.local`
    /// uzantısı Multicast DNS'e gider; macOS'ta bu **istek başına 5 saniye** zaman
    /// aşımıyla sonuçlanıp ancak sonra `/etc/hosts`'a düşüyor. Aynı sitede ölçüm:
    /// alan adıyla 5,01 sn, doğrudan IP ile 0,012 sn.
    ///
    /// IP'ye bağlanmak tek başına yetmez — vhost eşleşmesi için `Host` başlığı ve
    /// TLS'te SNI de alan adı olmalı. İkisi `buildCommand` içinde ayrıca veriliyor;
    /// yalnızca `Host` verilip SNI atlanırsa sunucu 421 döner.
    static func origin(for domain: Domain) -> String {
        let scheme = domain.sslEnabled ? "https" : "http"
        let port   = domain.sslEnabled ? WebServerPorts.httpsPort(for: domain.webServer)
                                       : WebServerPorts.httpPort(for: domain.webServer)
        return "\(scheme)://127.0.0.1:\(port)"
    }

    /// Kullanıcıya gösterilecek yerel adres — teknik hedef değil, sitenin kendi adresi.
    /// Arayüzde `127.0.0.1:8443` yerine `https://projem.test` görmek daha anlamlı.
    static func displayOrigin(for domain: Domain) -> String {
        let scheme = domain.sslEnabled ? "https" : "http"
        let port   = domain.sslEnabled ? WebServerPorts.httpsPort(for: domain.webServer)
                                       : WebServerPorts.httpPort(for: domain.webServer)
        return "\(scheme)://\(domain.name)\(WebServerPorts.portSuffix(port, https: domain.sslEnabled))"
    }

    /// Alan adının da portun da tüneli buradan kurulur.
    ///
    /// `--config` ŞART: verilmezse cloudflared kullanıcının `~/.cloudflared/config.yml` dosyasını okur. Oradaki `ingress`
    /// kuralları `--url`in önüne geçer: paylaşım seçilen site yerine o kuraldaki siteyi yayınlar.
    static func command(to origin: String, key: String, _ options: [String] = [],
                        cloudflaredPath: String = PathConfig.cloudflared) -> String {
        ([
            Shell.quote(cloudflaredPath), "tunnel",
            "--config", Shell.quote(PathConfig.tunnelConfig),
            "--url", Shell.quote(origin),
        ] + options + [
            "--logfile", Shell.quote(PathConfig.tunnelLog(domain: key)),
            "--loglevel", "info",
            // Ölçüm sunucusu sabit portlara bağlanmaya çalışıyor; birden çok tünelde
            // çakışıyordu. 0 = işletim sistemi boş port versin.
            "--metrics", "127.0.0.1:0",
        ]).joined(separator: " ")
    }

    /// Bir sitenin tüneli.
    ///
    /// `--http-host-header` ŞART: `--url` ile origin tanımlandığında cloudflared'in
    /// `Host` başlığını doğru göndermesinin tek yolu bu bayrak.
    ///
    /// SSL açıkken HTTP hedeflenmez: BRAMPP SSL'li vhost'a HTTP→HTTPS yönlendirmesi
    /// koyar, HTTP hedeflenirse ziyaretçi `https://<ad>` adresine yönlendirilir ve o ad
    /// internette çözülmediği için sayfa açılmaz. HTTPS hedefte `--no-tls-verify`
    /// gerekir (mkcert sertifikası); atlanan doğrulama YALNIZCA loopback bacağındadır,
    /// Cloudflare kenarına giden bağlantı şifreli kalır.
    static func buildCommand(for domain: Domain,
                             cloudflaredPath: String = PathConfig.cloudflared) -> String {
        var options = ["--http-host-header", Shell.quote(domain.name)]
        if domain.sslEnabled {
            // SNI de alan adı olmalı. IP'ye bağlanırken SNI gönderilemez (IP adresi
            // geçerli bir SNI değildir), sunucu varsayılan sertifikayı sunar ve `Host`
            // ile uyuşmayınca 421 döner — ölçtüm. Bu bayrak TLS el sıkışmasındaki adı
            // düzeltir; `--no-tls-verify` ise mkcert sertifikası için.
            options += ["--origin-server-name", Shell.quote(domain.name), "--no-tls-verify"]
        }
        return command(to: origin(for: domain), key: domain.name, options, cloudflaredPath: cloudflaredPath)
    }

    // MARK: - Adres ayrıştırma

    private static let urlPattern = try! NSRegularExpression(
        pattern: "https://[a-z0-9][a-z0-9-]*\\.trycloudflare\\.com")

    /// cloudflared log çıktısından herkese açık adresi çeker.
    ///
    /// Adres bir kutu çiziminin içinde, satır ortasında geçer:
    ///   `... |  https://foo-bar-baz.trycloudflare.com   |`
    /// bu yüzden satır başı/sonu değil, desen araması yapılır. Birden çok eşleşmede
    /// İLKİ alınır — sonrakiler aynı adresin tekrarıdır.
    static func parsePublicURL(from log: String) -> String? {
        let range = NSRange(log.startIndex..., in: log)
        guard let m = urlPattern.firstMatch(in: log, range: range),
              let r = Range(m.range, in: log) else { return nil }
        return String(log[r])
    }

    // MARK: - Önkoşullar

    /// Paylaşımın engellenme nedeni.
    ///
    /// Çalışmayan bir siteyi paylaşmak ziyaretçiye 502/503 gönderir: adres canlıdır ama
    /// içerik yoktur. Bu, paylaşan için sessiz bir hatadır — bağlantıyı gönderdikten
    /// sonra öğrenir. Bu yüzden tünel açılmadan ÖNCE engellenir.
    enum ShareBlock: Equatable {
        /// Alan adı devre dışı — vhost'u yok, hiçbir şey sunulmuyor
        case domainDisabled
        /// Öndeki web sunucusu (Apache/Nginx) kapalı
        case webServerDown(String)
        /// Node.js/Python/.NET arka plan uygulaması çalışmıyor → ters vekil 502 döner
        case appDown
        /// Parola kuralı yürürlüğe girmedi — site parolasız açılacağına hiç açılmaz
        case passwordFailed
        /// Sitenin kendi parola ayarı paylaşım parolasıyla çakışıyor. `asksEveryone`: herkese soruyor, parolasız paylaşılsa
        /// da korunur. Değilse bu Mac'i muaf tutuyordur; tünel de bu Mac'ten bağlandığı için ziyaretçi de muaf olurdu.
        case ownPassword(asksEveryone: Bool)
        /// Aynı klasördeki bu site başka bir ad ya da parolayla paylaşılıyor (`ShareRule.clashes`)
        case folderInUse(String)
        /// Cloudflare adres vermedi (çoğu kez art arda çok paylaşım açıldığı için)
        case noAddress
        /// Web sunucusu sitenin diskteki ayarını bilmiyor: adres varsayılan siteyi yayınlardı
        case notLoaded(String)

        var logKey: String {
            switch self {
            case .domainDisabled: return "log.tunnel.blockDisabled"
            case .webServerDown:  return "log.tunnel.blockWebServer"
            case .appDown:        return "log.tunnel.blockApp"
            case .passwordFailed: return "log.tunnel.blockPassword"
            case .ownPassword:    return "log.tunnel.blockOwnPassword"
            case .folderInUse:    return "log.tunnel.blockFolder"
            case .noAddress:      return "log.tunnel.urlTimeout"
            case .notLoaded:      return "log.tunnel.blockNotLoaded"
            }
        }

        var logArgs: [String] {
            switch self {
            case .webServerDown(let name), .folderInUse(let name), .notLoaded(let name): return [name]
            default: return []
            }
        }
    }

    /// Saf karar — kabuk çağrısı yapmaz, doğrudan test edilir.
    ///
    /// Sıra ÖNEMLİ: en temeldeki eksik önce bildirilir. Web sunucusu kapalıyken
    /// "uygulama çalışmıyor" demek kullanıcıyı yanlış yere bakmaya gönderir.
    static func shareBlockReason(isEnabled: Bool,
                                 webServerRunning: Bool,
                                 webServerName: String,
                                 isAppPlatform: Bool,
                                 appRunning: Bool) -> ShareBlock? {
        if !isEnabled { return .domainDisabled }
        if !webServerRunning { return .webServerDown(webServerName) }
        if isAppPlatform && !appRunning { return .appDown }
        return nil
    }

    /// Node.js/Python/.NET — önünde ters vekil olan, ayrı süreç isteyen platformlar.
    static let appPlatforms: Set<Platform> = [.nodejs, .python, .dotnet]

    /// Paylaşımı REDDEDİLEN portlar — veritabanı ve önbellek servisleri.
    ///
    /// Quick Tunnel yalnızca HTTP konuşur, bu yüzden bir MySQL istemcisi verilen adrese
    /// zaten bağlanamaz. Asıl mesele bu değil: bu servisler geliştirme makinesinde
    /// çoğunlukla parolasız durur (Homebrew Redis'te `requirepass` yok, MariaDB kökü
    /// boş olabilir). Yanlışlıkla açılmış bir tünel, parolasız veritabanını internete
    /// koyar. Teknik olarak işe yaramayacak bir şeyi ayrıca yasaklamak fazladan görünür
    /// — ama port numarası elle girildiği için "yanlış yazdım" hâli gerçek.
    static let refusedPorts: [Int: String] = [
        3306: "MariaDB/MySQL", 5432: "PostgreSQL", 6379: "Redis",
        11211: "Memcached", 27017: "MongoDB",
    ]

    /// Elle girilen bir portun paylaşılabilirliği.
    ///
    /// Saf fonksiyon — kabuk çağırmaz, doğrudan test edilir.
    enum PortRefusal: Equatable {
        case outOfRange
        case reservedService(String)
        case notListening
        /// Port açık ama Cloudflare adres vermedi
        case noAddress
    }

    static func portRefusal(port: Int, isListening: Bool) -> PortRefusal? {
        guard (1...65535).contains(port) else { return .outOfRange }
        if let service = refusedPorts[port] { return .reservedService(service) }
        // Dinlenmeyen portu paylaşmak, alan adı durumunda olduğu gibi, boş adres verir.
        guard isListening else { return .notListening }
        return nil
    }

    /// Gerçek durumu toplayıp kararı verir.
    static func shareBlockReason(for domain: Domain) async -> ShareBlock? {
        let process = domain.webServer == .apache ? "httpd" : "nginx"
        let serverUp = await Shell.isProcessAlive(process)
        let isApp = appPlatforms.contains(domain.platform)
        // Web sunucusu kapalıysa uygulama durumunu sormaya gerek yok — hem gereksiz
        // kabuk çağrısı hem de zaten bildirilmeyecek bir bilgi.
        let appUp = (isApp && serverUp) ? await NativeProcessManager.isRunning(domain: domain) : false
        // Site kapatılırken ya da adı değişirken kayıt etkin görünür ama vhost dosyası çoktan silinmiştir.
        let config = FileHelper.readString(domain.vhostConfigPath)
        let server = domain.webServer.displayName
        return shareBlockReason(isEnabled: domain.isEnabled && config != nil,
                                webServerRunning: serverUp,
                                webServerName: server,
                                isAppPlatform: isApp,
                                appRunning: appUp)
            ?? (servesOrigin(config ?? "", domain) ? nil : .notLoaded(server))
    }

    /// Dosya, tünelin bağlanacağı kapıyı açıyor mu? HTTPS açılınca kayıt hemen değişir, dosya ise sertifika üretilene
    /// kadar eski hâlindedir: o kapıda yalnızca varsayılan site yanıt verir.
    static func servesOrigin(_ config: String, _ domain: Domain) -> Bool {
        let https = domain.webServer == .apache ? #"(?im)^\s*SSLEngine\s+"?on\b"# : #"(?m)^\s*(ssl_certificate\s|listen\s[^;#]*\sssl\b)"#
        return !domain.sslEnabled || config.range(of: https, options: .regularExpression) != nil
    }

    // MARK: - Başlat / Durdur

    /// cloudflared kurulu mu?
    static var isCloudflaredInstalled: Bool { FileHelper.exists(PathConfig.cloudflared) }

    /// Aynı ad için yeni bir başlatma isteği çakışıyor mu? — SAF karar.
    ///
    /// NEDEN: eski kod YALNIZCA `existing.isLive` durumunda kısa devre yapıyordu.
    /// `.starting` bir kayıt canlı SAYILMAZ, dolayısıyla art arda iki `start_share`
    /// çağrısı (MCP aracıyla bir saniye arayla mümkün) İKİ cloudflared süreci
    /// doğuruyordu. İkincisi tabloya yazıldığı an birincisi TAKİPSİZ kalıyor:
    /// arayüzde görünmeyen, `reconcile`in bilmediği, çıkış temizliğinin bulamadığı —
    /// ama internete açık — bir tünel. Bu fiyaskoyu bu düzeltmenin bütün değişmezleri
    /// tek başına bozardı, o yüzden burada kapatılıyor.
    enum StartConflict: Equatable {
        /// Zaten yayında — yapılacak bir şey yok
        case alreadyLive
        /// Başka bir başlatma akışı sürüyor — İKİNCİ süreç doğurulmaz
        case inProgress
        /// `.starting` kaydı `startLimit`i aştı: o akış çoktan
        /// bitmiş, kayıt takılı kalmış. Yeniden denemeden önce eski süreç kapatılır.
        /// Parolalı paylaşım hariç (`deadCandidates` ile aynı neden): süren parola denetiminin yerine geçen çağrı
        /// parola istemiyorsa site parolasız açılırdı.
        case stale
    }

    static func startConflict(existing: Tunnel?, now: Date) -> StartConflict? {
        guard let existing else { return nil }
        if existing.isLive { return .alreadyLive }
        // `.failed` kayıt yeniden denemeyi engellemez — zaten durdurulacak süreci yok.
        guard existing.state == .starting else { return nil }
        return existing.rule == nil && now.timeIntervalSince(existing.startedAt) > startLimit ? .stale : .inProgress
    }

    /// Parola kuralını web sunucusuna yazar — AppState, `DomainManager.applyShareRules`e bağlar.
    var applyShareRules: ((WebServer, () -> [ShareRule]) async -> Bool)?
    /// Sunucunun siteyi bildiğini güvenceye alır — AppState, `DomainManager.loadSite`a bağlar.
    var loadSite: ((Domain) async -> Bool)?

    /// Açık paylaşımların parola kurallarını web sunucusuyla eşitler.
    private func syncShareRules(_ server: WebServer) async -> Bool {
        let rules = { self.tunnels.values.compactMap(\.rule).filter { $0.domain.webServer == server }.sorted { $0.domain.name < $1.domain.name } }
        return await applyShareRules?(server, rules) ?? rules().isEmpty
    }

    /// Açılışta: önceki oturumdan kalan parola kurallarını kaldırır.
    func clearShareRules() async {
        for server in WebServer.allCases { _ = await syncShareRules(server) }
        let used = Set(tunnels.values.compactMap(\.rule?.file))       // açılış sürerken başlamış paylaşım olabilir
        for file in FileHelper.contentsOfDirectory(PathConfig.tunnels).map({ "\(PathConfig.tunnels)/\($0)" })
            where file.hasSuffix(".htpasswd") && !used.contains(file) {
            FileHelper.remove(file)
        }
    }

    /// Parolayı yürürlüğe koyar ve tünelden gelmiş gibi iki isteğin yanıtını GÖRÜR: parolasız olana tarayıcı parolası
    /// sorulmalı, doğru parolayla gelen girebilmeli. Uygulamanın kendi 401'i (`Basic` istemeyen) parola sayılmaz.
    private func protect(_ rule: ShareRule) async -> ShareBlock? {
        // apr1: Apache ile macOS'taki Nginx'in ikisi de okur (bcrypt'i Nginx okuyamaz). Parola argümanla verilmez:
        // süreç listesinde görünürdü.
        let hash = await Shell.runAsync("/usr/bin/openssl", arguments: ["passwd", "-apr1", "-stdin"], timeout: 10,
                                        input: .data(Data((rule.password + "\n").utf8)))
        FileHelper.createDirectory(PathConfig.tunnels)
        guard hash.isSuccess, hash.output.hasPrefix("$apr1$"),
              FileHelper.write("\(rule.user):\(hash.output)\n", to: rule.file),
              await syncShareRules(rule.domain.webServer) else { return .passwordFailed }
        let name = rule.domain.name
        let port = rule.domain.sslEnabled ? WebServerPorts.httpsPort(for: rule.domain.webServer) : WebServerPorts.httpPort(for: rule.domain.webServer)
        func status(_ headers: [String]) async -> String {
            await Shell.runAsync("/usr/bin/curl", arguments: [
                "-sk", "-o", "/dev/null", "-w", "%{http_code} %header{www-authenticate}", "--max-time", "5", "-H", "@-",
                "--connect-to", "::127.0.0.1:\(port)", "\(rule.domain.sslEnabled ? "https" : "http")://\(name):\(port)/"], timeout: 8,
                input: .data(Data(headers.joined(separator: "\n").utf8))).output
        }
        let visitor = "Cf-Ray: brampp", login = Data("\(rule.user):\(rule.password)".utf8).base64EncodedString()
        for _ in 0..<10 {
            if await status([visitor]).hasPrefix("401 Basic") {
                let guest = await status([visitor, "Authorization: Basic \(login)"]), local = await status([])
                if guest.hasPrefix("401 Basic") { return .ownPassword(asksEveryone: local.hasPrefix("401 Basic")) }
                // Yalnız doğru parolayla 500: .htaccess'teki parola dosyası bu Mac'te yok.
                return guest.hasPrefix("500") && !local.hasPrefix("500") ? .ownPassword(asksEveryone: false) : nil
            }
            try? await Task.sleep(for: .milliseconds(300))
        }
        return .passwordFailed
    }

    /// Aynı klasördeki başka bir site, başka bilgilerle paylaşılıyor mu?
    func folderBlock(_ rule: ShareRule) -> ShareBlock? {
        tunnels.values.compactMap(\.rule).first(where: rule.clashes).map { .folderInUse($0.domain.name) }
    }

    /// - Parameters:
    ///   - user: `nil`: "misafir". Parola verilmediyse kullanılmaz.
    ///   - password: `nil`: adresi bilen herkes girer.
    ///   - minutes: adres geldikten bu kadar dakika sonra kendiliğinden kapanır. `0`: süresiz.
    @discardableResult
    func start(domain: Domain, user: String? = nil, password: String? = nil, minutes: Int = 0) async -> Bool {
        lastBlock = nil         // önceki sitenin nedeni bunun nedeni gibi görünmesin
        guard Self.isCloudflaredInstalled else {
            log(key: "log.tunnel.notInstalled", type: .error)
            return false
        }
        await untilStopped(domain.name)
        switch Self.startConflict(existing: tunnels[domain.name], now: Date()) {
        case .alreadyLive:
            log(key: "log.tunnel.already", args: [domain.name], type: .warning)
            if minutes > 0 { limit(domain.name, minutes: minutes) }
            return true
        case .inProgress:
            log(key: "log.tunnel.startInProgress", args: [domain.name], type: .warning)
            return false
        case .stale:
            // Takılı akışın süreci hâlâ yaşıyor olabilir; yenisini doğurmadan önce
            // kapat — yoksa geride sahipsiz, açık bir tünel kalır.
            await stop(domainName: domain.name)
        case .none:
            break
        }

        // Yer tutucu kayıt İLK `await`ten ÖNCE konur. `start` ana aktörde koşsa da her
        // askıya alma noktasında araya ikinci bir çağrı girebilir; kayıt önce yazılırsa
        // ikinci çağrı `.inProgress` görüp çıkar, sonra yazılırsa ikisi de önkoşul
        // denetimini geçip iki cloudflared başlatır.
        //
        // `startedAt` aynı zamanda bu kaydın KUŞAK JETONUDUR (bkz. `markDead`) —
        // aşağıda kayıt yeniden kurulmaz, alanları güncellenir.
        let startedAt = Date()
        tunnels[domain.name] = Tunnel(domainName: domain.name,
                                      origin: Self.origin(for: domain),
                                      publicURL: nil, pid: nil,
                                      startedAt: startedAt, state: .starting)

        // Çalışmayan siteyi paylaşmak ziyaretçiye boş bir adres verir; engelle.
        let reason = await Self.shareBlockReason(for: domain)
        guard isCurrent(domain.name, startedAt) else { return false }       // iptal edildi: kayıt artık başkasının olabilir
        if let block = reason {
            tunnels.removeValue(forKey: domain.name)
            log(key: block.logKey, args: [domain.name] + block.logArgs, type: .error)
            lastBlock = block
            return false
        }

        // Parola tünelden ÖNCE yürürlüğe girer. Parolasız paylaşımda da eşitlenir: eski kural kalmış olabilir.
        let failure: ShareBlock?
        if let password {
            let rule = ShareRule(domain: domain, user: user ?? Localizer.shared.t("share.user"), password: password)
            if let block = folderBlock(rule) {
                failure = block
            } else {
                tunnels[domain.name]?.rule = rule
                failure = await protect(rule)
            }
        } else {
            // Beklerken sitenin dosyası geri alınmış olabilir, yeniden bakılır.
            let isLoaded = await syncShareRules(domain.webServer) ? await loadSite?(domain) ?? true : false
            failure = isLoaded ? await Self.shareBlockReason(for: domain) : .notLoaded(domain.webServer.displayName)
        }
        guard isCurrent(domain.name, startedAt) else {      // iptal edildi: yazdığımız kural geride kalmasın
            if password != nil { await dropRule(domain) }
            return false
        }
        if let failure {
            tunnels.removeValue(forKey: domain.name)
            await dropRule(domain)
            log(key: failure.logKey, args: [domain.name] + failure.logArgs, type: .error)
            lastBlock = failure
            return false
        }
        return await launch(domain.name, startedAt, Self.buildCommand(for: domain), minutes)
    }

    /// Paylaşımı biten sitenin parola kuralını ve dosyasını kaldırır. Önce kural: dosyası silinmiş kural 500 verir. Kural
    /// kalkmadıysa (başka bir vhost bozuk) dosyası da kalır; aynı klasördeki öbür paylaşım onu kullanıyor olabilir.
    /// Site bu arada yeniden parolayla açıldıysa ikisi de onundur, dokunulmaz.
    private func dropRule(_ domain: Domain) async {
        guard await syncShareRules(domain.webServer) else { return }
        if tunnels[domain.name]?.rule == nil { FileHelper.remove(PathConfig.tunnelPassword(domain: domain.name)) }
    }

    /// cloudflared'i başlatır, adresi bekler. DNS beklenmez: onu `watchDNS` izler.
    private func launch(_ key: String, _ startedAt: Date, _ cmd: String, _ minutes: Int) async -> Bool {
        guard isCurrent(key, startedAt) else { return false }
        _ = FileHelper.createDirectory(PathConfig.tunnels)
        // Yazılamazsa cloudflared açılmaz, site yanlış ayarla yayınlanmaz. `{}`: boş dosyayı cloudflared hata diye günlüğe yazar.
        _ = FileHelper.write("{}\n", to: PathConfig.tunnelConfig)
        // Eski log SİLİNİR: bir önceki oturumun adresi dosyada duruyorsa yeni tünelin
        // adresi sanılır ve kullanıcıya ölü bir bağlantı gösterilirdi.
        _ = FileHelper.remove(PathConfig.tunnelLog(domain: key))
        log(key: "log.tunnel.starting", args: [key], type: .command)

        Shell.verboseLogCallback?(cmd)
        guard let pid = await Self.spawn(cmd, key: key) else {
            let rule = tunnels[key]?.rule
            tunnels[key]?.rule = nil
            tunnels[key]?.state = .failed("cloudflared başlatılamadı")
            log(key: "log.tunnel.startFailed", args: [key], type: .error)
            if let rule { await dropRule(rule.domain) }
            return false
        }
        // Kabuk milisaniyeler sonra cloudflared'e dönüşür. Kayda daha önce girseydi o sırada gelen `reconcile` ya da `stop`
        // onu tanımaz, kaydı ve parola kuralını kaldırır, tünel internette sahipsiz ve parolasız açık kalırdı.
        for _ in 0..<250 where NativeProcessManager.isAlive(pid) {
            if await ProcessControl.live.isCloudflared(pid) { break }
            try? await Task.sleep(for: .milliseconds(20))
        }
        // Süreç doğarken iptal edildiyse `stop` onu göremedi: burada kapatılmazsa internete açık kalır.
        guard isCurrent(key, startedAt) else {
            _ = await Self.terminate(pid: pid)
            Self.forgetOwned(pid)
            return false
        }
        _ = FileHelper.write("\(pid)", to: PathConfig.tunnelPid(domain: key))
        tunnels[key]?.pid = pid
        // Ayar kilidi uzun sürdüyse kayıt bu arada ölü sayılmış olabilir; öyle kalırsa durdurma bu süreci görmez.
        tunnels[key]?.state = .starting

        guard let url = await waitForURL(key, startedAt) else {
            guard isCurrent(key, startedAt), !stopping.contains(key) else { return false }   // iptal edildi, hata değil
            await stop(domainName: key)
            log(key: "log.tunnel.urlTimeout", args: [key], type: .error)
            lastBlock = .noAddress
            lastPortRefusal = .noAddress
            return false
        }
        tunnels[key]?.publicURL = url
        tunnels[key]?.state = .active
        // Bu satır KASITLI olarak belirgin: makinenin internete açıldığı, kullanıcı
        // ekrana bakmasa bile konsolda iz bırakmalı.
        log(key: "log.tunnel.live", args: [key, url], type: .success)
        if minutes > 0 { limit(key, minutes: minutes) }
        watchExit(pid, watchLoss(key, pid))
        Task { await watchDNS(key, host: String(url.dropFirst("https://".count)), startedAt) }
        return true
    }

    /// cloudflared kendiliğinden kapanınca kayıt hemen düşer. BRAMPP arka plandayken durumu yoklayan yoktur: menü
    /// çubuğundaki simge, ölmüş paylaşımı saatlerce açık gösterirdi.
    private func watchExit(_ pid: Int, _ loss: DispatchSourceFileSystemObject?) {
        let source = DispatchSource.makeProcessSource(identifier: pid_t(pid), eventMask: .exit, queue: .main)
        source.setEventHandler { [weak self] in
            source.cancel()
            loss?.cancel()
            Task { await self?.reconcile() }
        }
        source.activate()
    }

    /// Süreci yaşarken ölen paylaşımı kapatır; kaydı `watchExit` düşürür.
    ///
    /// Mac uzun süre uyuyunca ya da ağ kesilince Cloudflare hızlı tüneli siler. cloudflared bunu ölüm saymaz, sonsuza dek yeniden
    /// dener: adres bir daha açılmazken paylaşım saatlerce açık görünüyordu. Kısa kopmaya dokunulmaz, aynı adresle geri gelinir.
    private func watchLoss(_ key: String, _ pid: Int) -> DispatchSourceFileSystemObject? {
        let file = open(PathConfig.tunnelLog(domain: key), O_RDONLY | O_CLOEXEC)
        guard file >= 0 else { return nil }
        let log = FileHandle(fileDescriptor: file)
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: file, eventMask: [.write, .extend], queue: .main)
        var loss = TunnelLoss()
        source.setEventHandler { [weak self] in
            guard loss.isCertain(adding: (try? log.readToEnd()) ?? Data()) else { return }
            source.cancel()
            Task { await self?.closeLost(key, pid) }
        }
        source.setCancelHandler { close(file) }
        source.activate()
        return source
    }

    private func closeLost(_ key: String, _ pid: Int) async {
        guard tunnels[key]?.pid == pid, !stopping.contains(key) else { return }
        tunnels[key]?.isLost = true
        _ = await Self.terminate(pid: pid)
    }

    /// cloudflared günlüğünden: Cloudflare tüneli sildi mi? Son bağlantıdan sonraki üç "böyle bir tünel yok" yanıtı yeter.
    /// Hiç bağlanmamış tünelde sayılmaz: yeni tüneli kenar sunucusu henüz tanımıyor olabilir.
    struct TunnelLoss {
        private var rest = Data(), refusals: Int?

        mutating func isCertain(adding data: Data) -> Bool {
            rest.append(data)
            guard let end = rest.lastIndex(of: UInt8(ascii: "\n")) else { return false }
            for line in String(decoding: rest[...end], as: UTF8.self).split(separator: "\n") {
                if line.contains("\"Registered tunnel connection\"") {
                    refusals = 0
                } else if line.contains("\"Register tunnel error"), line.contains("Tunnel not found") {
                    refusals = refusals.map { $0 + 1 }
                }
            }
            rest.removeSubrange(...end)
            return (refusals ?? 0) >= 3
        }
    }

    // MARK: - Süre

    /// Kapanmadan bu kadar önce haber verilir: yeniden açılan paylaşım yeni bir adres alır, gönderilen bağlantı ölür.
    static let endNotice: TimeInterval = 600
    /// Testler kısaltır.
    var minute: TimeInterval = 60

    /// Açık paylaşımın süresini ŞU ANDAN başlatır. `0`: süresiz.
    func limit(_ key: String, minutes: Int) {
        guard let tunnel = tunnels[key], tunnel.isLive, !stopping.contains(key) else { return }
        guard minutes > 0 else {
            tunnels[key]?.endsAt = nil
            return log(key: "log.tunnel.limitOff", args: [key])
        }
        let end = Date().addingTimeInterval(Double(minutes) * minute)
        tunnels[key]?.endsAt = end
        log(key: "log.tunnel.limit", args: [key, "\(minutes)"])
        Task { await watchEnd(key, tunnel.startedAt, end) }
    }

    /// Süresi dolan paylaşımı kapatır. Süre değiştirildiyse ya da paylaşım bittiyse bu bekleyişin işi kalmamıştır.
    private func watchEnd(_ key: String, _ startedAt: Date, _ end: Date) async {
        /// `continuous`: Mac uyurken de işler.
        func wait(until date: Date) async -> Bool {
            try? await Task.sleep(for: .seconds(max(0, date.timeIntervalSinceNow)), clock: .continuous)
            return isWatched(key, startedAt) && tunnels[key]?.endsAt == end
        }
        let loc = Localizer.shared
        if end.timeIntervalSinceNow > 2 * Self.endNotice {
            guard await wait(until: end.addingTimeInterval(-Self.endNotice)) else { return }
            let left = Int((end.timeIntervalSinceNow / 60).rounded())       // Mac uyuyorduysa on dakikadan az kalmıştır
            if left > 1 {
                notify(title: String(format: loc.t("share.ending.title"), "\(left)"), body: String(format: loc.t("share.ending.body"), key), always: true)
            }
        }
        guard await wait(until: end) else { return }
        // Durdurulamayan tünel yayındadır: kapanana kadar denenir.
        while !(await stop(domainName: key)) {
            guard await wait(until: Date().addingTimeInterval(30)) else { return }
        }
        log(key: "log.tunnel.ended", args: [key], type: .warning)
        notify(title: loc.t("share.ended.title"), body: String(format: loc.t("share.ended.body"), key), always: true)
    }

    /// Kayıt hâlâ BU paylaşımın mı? İptal edilmiş ya da yeniden başlatılmış olabilir.
    private func isCurrent(_ key: String, _ startedAt: Date) -> Bool { tunnels[key]?.startedAt == startedAt }

    /// Adresi DNS'te izlenmeye değer mi? cloudflared ölünce kayıt durur ama adres bir daha yayımlanmaz.
    private func isWatched(_ key: String, _ startedAt: Date) -> Bool {
        isCurrent(key, startedAt) && tunnels[key]?.isLive == true
    }

    /// Adres log dosyasında belirene kadar bekler. İptal edilirse ya da cloudflared kapanırsa beklemeyi bırakır.
    private func waitForURL(_ key: String, _ startedAt: Date) async -> String? {
        let deadline = Date().addingTimeInterval(Self.urlTimeout)
        while Date() < deadline, isCurrent(key, startedAt), let pid = tunnels[key]?.pid {
            if let text = FileHelper.readString(PathConfig.tunnelLog(domain: key)),
               let url = Self.parsePublicURL(from: text) {
                return url
            }
            guard NativeProcessManager.isAlive(pid) else { return nil }
            try? await Task.sleep(nanoseconds: 400_000_000)
        }
        return nil
    }

    // MARK: - Rastgele port paylaşımı

    /// Bir tünel kaydının anahtarı olarak kullanılan ad — port paylaşımları için
    /// alan adı yok, bu yüzden ":5173" biçiminde sentetik bir ad üretilir.
    static func portKey(_ port: Int) -> String { ":\(port)" }

    /// BRAMPP'ta alan adı olarak kayıtlı OLMAYAN bir yerel HTTP portunu paylaşır.
    ///
    /// Kullanım hâli: `npm run dev` 5173'te ayakta ama proje henüz bir alan adına
    /// bağlanmamış. Alan adı akışından farkı yalnızca hedefin `127.0.0.1:<port>`
    /// olması; `--http-host-header` verilmez çünkü eşleşecek bir vhost yoktur.
    @discardableResult
    func startPort(_ port: Int, minutes: Int = 0) async -> Bool {
        lastPortRefusal = nil
        guard Self.isCloudflaredInstalled else {
            log(key: "log.tunnel.notInstalled", type: .error)
            return false
        }
        let key = Self.portKey(port)
        await untilStopped(key)
        // Alan adı akışıyla AYNI çakışma kuralı — iki eşzamanlı çağrı iki süreç
        // doğurmamalı (bkz. `startConflict`).
        switch Self.startConflict(existing: tunnels[key], now: Date()) {
        case .alreadyLive:
            log(key: "log.tunnel.already", args: [key], type: .warning)
            if minutes > 0 { limit(key, minutes: minutes) }
            return true
        case .inProgress:
            log(key: "log.tunnel.startInProgress", args: [key], type: .warning)
            return false
        case .stale:
            await stop(domainName: key)
        case .none:
            break
        }
        // Yer tutucu kayıt İLK `await`ten önce (bkz. `start`).
        let startedAt = Date()
        tunnels[key] = Tunnel(domainName: key, origin: "http://127.0.0.1:\(port)",
                              publicURL: nil, pid: nil, startedAt: startedAt, state: .starting)

        let listening = await Shell.isPortOpenFast(port)
        if let refusal = Self.portRefusal(port: port, isListening: listening) {
            tunnels.removeValue(forKey: key)
            switch refusal {
            case .outOfRange:
                log(key: "log.tunnel.portRange", args: ["\(port)"], type: .error)
            case .reservedService(let name):
                log(key: "log.tunnel.portReserved", args: ["\(port)", name], type: .error)
            case .notListening:
                log(key: "log.tunnel.portClosed", args: ["\(port)"], type: .error)
            case .noAddress:
                break       // önkoşul değil, `launch` bildirir
            }
            lastPortRefusal = refusal
            return false
        }
        return await launch(key, startedAt, Self.command(to: "http://127.0.0.1:\(port)", key: key), minutes)
    }

    // MARK: - DNS

    /// `trycloudflare.com`un yetkili sunucusu. Değişirse soruyu geri çevirir (`.unreachable`).
    nonisolated static let authority = "kevin.ns.cloudflare.com"

    enum DNSAnswer { case found, missing, unreachable }

    /// DNS sorgusu ve iki soru arasındaki bekleme — testler sahtesini koyar.
    var lookup: (_ host: String, _ server: String) async -> DNSAnswer = { await TunnelManager.lookup($0, $1) }
    var dnsPause: Duration = .seconds(3)

    /// Cloudflare adresi verdiğinde ad DNS'te henüz YOKTUR; yazması saniyeler, yoğun saatlerde dakikalar
    /// sürer. Adres bu yüzden beklenmeden gösterilir, durumu burada izlenir.
    ///
    /// Önce YALNIZCA yetkili sunucuya sorulur. Ad yokken başka bir DNS'e (bu Mac'inki dâhil) sormak
    /// "yok" yanıtını 60 saniye önbelleğe aldırır: ad yazılsa bile o süre görünmez.
    func watchDNS(_ key: String, host: String, _ startedAt: Date) async {
        var silent = 0
        while isWatched(key, startedAt), silent < 5 {
            switch await lookup(host, Self.authority) {
            case .found:       markPublished(key, startedAt); silent = 5
            case .missing:     silent = 0
            case .unreachable: silent += 1      // engelli ağ: adresi gören ilk DNS haber verir
            }
            if silent < 5 { try? await Task.sleep(for: dnsPause) }
        }
        await withTaskGroup(of: Void.self) { group in
            for server in DNSServer.allCases {
                group.addTask { await self.ask(server, key, host: host, startedAt) }
            }
        }
    }

    /// Bir DNS'e, adresi görene kadar sorar. Adres yayımlandıktan sonra 30 soruda (90 saniye) göremezse
    /// vazgeçer: "yok" yanıtı en çok 60 saniye saklanır.
    private func ask(_ server: DNSServer, _ key: String, host: String, _ startedAt: Date) async {
        var misses = 0
        while isWatched(key, startedAt) {
            if await lookup(host, server.rawValue) == .found {
                guard isWatched(key, startedAt) else { return }
                tunnels[key]?.dns[server] = true
                return markPublished(key, startedAt)
            }
            if tunnels[key]?.isPublished == true { misses += 1 }
            if misses == 30, isWatched(key, startedAt) {
                tunnels[key]?.dns[server] = false
                if server == .thisMac { log(key: "log.tunnel.dnsSlow", args: [host], type: .warning) }
                return
            }
            try? await Task.sleep(for: dnsPause)
        }
    }

    private func markPublished(_ key: String, _ startedAt: Date) {
        guard isWatched(key, startedAt), let t = tunnels[key], !t.isPublished, let url = t.publicURL else { return }
        tunnels[key]?.isPublished = true
        log(key: "log.tunnel.published", args: [key, url], type: .success)
        let loc = Localizer.shared
        notify(title: loc.t("share.ready.title"), body: String(format: loc.t("share.ready.body"), key))
    }

    /// Boş `server`: tarayıcının kullandığı çözümleyici. `dig` ona sormaz, farklı yanıt alabilir.
    nonisolated static func lookup(_ host: String, _ server: String) async -> DNSAnswer {
        guard !server.isEmpty else { return await systemCanResolve(host) ? .found : .missing }
        return answer(in: await Shell.runAsync("/usr/bin/dig", arguments: [
            "+noall", "+comments", "+answer", "+time=2", "+tries=1", "@\(server)", host, "A",
        ], timeout: 6).output)
    }

    /// `dig` çıktısındaki yanıt — SAF. Zaman aşımı ve geri çevrilen soru "yok" DEĞİLDİR.
    nonisolated static func answer(in output: String) -> DNSAnswer {
        if output.range(of: #"\sIN\s+A\s+\d"#, options: .regularExpression) != nil { return .found }
        return output.contains("status: NXDOMAIN") || output.contains("status: NOERROR") ? .missing : .unreachable
    }

    /// `getaddrinfo` — tarayıcı ve curl ile AYNI yol. Ana iş parçacığını bloklamamak
    /// için ayrı bir görevde koşar.
    nonisolated static func systemCanResolve(_ host: String) async -> Bool {
        await Task.detached(priority: .utility) {
            var hints = addrinfo(ai_flags: 0, ai_family: AF_UNSPEC, ai_socktype: SOCK_STREAM,
                                 ai_protocol: 0, ai_addrlen: 0,
                                 ai_canonname: nil, ai_addr: nil, ai_next: nil)
            var result: UnsafeMutablePointer<addrinfo>?
            let status = getaddrinfo(host, nil, &hints, &result)
            if let result { freeaddrinfo(result) }
            return status == 0
        }.value
    }

    // MARK: - Süreç denetimi dikişi

    /// `stop` akışının işletim sistemine dokunan ÜÇ işlemi — testlerde sahtelenebilsin
    /// diye enjekte edilir. Yükseltme mantığının doğruluğu gerçek bir cloudflared
    /// süreci olmadan sınanabilmeli; aksi halde bu kod hiç test edilemezdi.
    struct ProcessControl {
        var isAlive: (Int) -> Bool
        var isCloudflared: (Int) async -> Bool
        var signal: (Int, Int32) -> Void
        /// Bekleme adımı. Testlerde anında dönen bir sahte ile gerçek süre harcanmaz.
        var tick: (TimeInterval) async -> Void

        static let live = ProcessControl(
            isAlive: { NativeProcessManager.isAlive($0) },
            isCloudflared: { pid in
                // PID geri dönüştürülmüş olabilir; doğrulamadan sinyal göndermek
                // BAŞKASININ sürecini öldürürdü.
                let r = await Shell.bashAsync("ps -o comm= -p \(pid) 2>/dev/null")
                return r.output.contains("cloudflared")
            },
            signal: { pid, sig in kill(pid_t(pid), sig) },
            tick: { seconds in
                try? await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
            }
        )
    }

    /// Bir cloudflared sürecini durdurma girişiminin SONUCU.
    enum StopOutcome: Equatable {
        /// Süreç zaten yoktu — ya da o PID artık bizim cloudflared'imiz değil
        case notRunning
        /// SIGTERM yetti
        case terminated
        /// SIGTERM yutuldu, SIGKILL gerekti
        case killed
        /// İkisi de yetmedi — süreç HÂLÂ ayakta ve adres HÂLÂ yayında
        case survived

        /// Süreç gerçekten gitti mi? PID dosyasının silinmesi, sahiplik kaydının
        /// düşürülmesi ve "durduruldu" satırı YALNIZCA bu doğruyken yapılır.
        var isGone: Bool { self != .survived }
    }

    /// SIGTERM → SIGKILL yükseltmesi.
    ///
    /// NEDEN: cloudflared'in varsayılan `--grace-period`'ü **30 saniyedir**; SIGTERM'i
    /// aldıktan sonra açık bağlantıları o kadar süre taşımaya devam edebilir. Eski kod
    /// 0,4 saniye bekliyor, sonucu SORMADAN kaydı tablodan siliyor ve "durduruldu"
    /// satırını yazıyordu. Sonuç: "tüm paylaşımları durdur" düğmesi her paylaşımın
    /// kapandığını bildirirken herkese açık adresler yayında kalıyor, üstelik kayıt
    /// silindiği için `reconcile` de bir daha bulamıyordu.
    ///
    /// Sınırlar KISA (2 sn + 1 sn): kullanıcı "durdur" dediğinde 30 saniye beklemek
    /// kabul edilebilir değil. SIGKILL güvenlidir — cloudflared'in yerelde durumu yok,
    /// yalnızca kendi kenar bağlantısı kopar.
    nonisolated static func terminate(pid: Int,
                                      control: ProcessControl = .live,
                                      graceSeconds: TimeInterval = 2.0,
                                      killSeconds: TimeInterval = 1.0,
                                      step: TimeInterval = 0.05) async -> StopOutcome {
        guard control.isAlive(pid) else { return .notRunning }
        guard await control.isCloudflared(pid) else { return .notRunning }

        control.signal(pid, SIGTERM)
        if await awaitGone(pid, within: graceSeconds, step: step, control: control) {
            return .terminated
        }
        control.signal(pid, SIGKILL)
        if await awaitGone(pid, within: killSeconds, step: step, control: control) {
            return .killed
        }
        return .survived
    }

    /// Sürecin ölmesini bloklamadan bekler — `stop` ana aktörde koşuyor.
    private nonisolated static func awaitGone(_ pid: Int, within: TimeInterval,
                                              step: TimeInterval,
                                              control: ProcessControl) async -> Bool {
        var waited: TimeInterval = 0
        while waited < within {
            if !control.isAlive(pid) { return true }
            await control.tick(step)
            waited += step
        }
        return !control.isAlive(pid)
    }

    /// Kapatılmakta olanlar: süreci ölmüş, kaydı henüz silinmemiş olabilir.
    private var stopping: Set<String> = []

    /// Kapanmakta olan paylaşım yeniden istenince "zaten açık" sayılmasın: birazdan ölecek adres verilirdi.
    private func untilStopped(_ key: String) async {
        while stopping.contains(key) { try? await Task.sleep(for: .milliseconds(50)) }
    }

    /// - Returns: paylaşım GERÇEKTEN kapandıysa `true`. `false`, sürecin sinyalleri
    ///   atlattığı ve adresin hâlâ yayında olduğu anlamına gelir — çağıran, kaydın
    ///   yerine yenisini koymamalıdır (yoksa yayında olan sürecin tutamağı kaybolur).
    @discardableResult
    func stop(domainName: String) async -> Bool {
        stopping.insert(domainName)
        defer { stopping.remove(domainName) }
        let pidFile = PathConfig.tunnelPid(domain: domainName), startedAt = tunnels[domainName]?.startedAt
        var pid = tunnels[domainName]?.pid
        if pid == nil, let raw = FileHelper.readString(pidFile) {
            pid = Int(raw.trimmingCharacters(in: .whitespacesAndNewlines))
        }

        if let pid {
            let outcome = await Self.terminate(pid: pid)
            guard outcome.isGone else {
                // Süreç SIGKILL'e rağmen ayakta. Kayıt SİLİNMEZ ve "durduruldu"
                // YAZILMAZ: kaydı silmek, yayında olan adresi arayüzden de
                // `reconcile`den de görünmez yapar — tutamağı kalmayan, internete
                // açık bir tünel. Başarısızlığı bildirmek, başarı uydurmaktan iyidir.
                // PID iki kez geçilir: kalıp hem tanıyı hem elle çözümü ("kill -9 <pid>")
                // içeriyor ve TR/EN metinlerinde yer tutucu sayısı aynı olmalı.
                log(key: "log.tunnel.stopStuck",
                    args: [domainName, "\(pid)", "\(pid)"], type: .error)
                return false
            }
            Self.forgetOwned(pid)
        }
        // Aynı anda iki kez durdurulduysa ilki bitince site yeniden paylaşılmış olabilir: o kayıt silinirse yeni tünel görünmez.
        guard tunnels[domainName]?.startedAt == startedAt else { return true }
        // PID dosyası ancak süreç GERÇEKTEN gittiğinde silinir. Yükseltme olmadan bu
        // koşul neredeyse hiç tutmuyordu: her normal durdurma arkasında bir `.pid`
        // dosyası bırakıyor, o dosya da `pruneStrandedLogs`a log'u "hâlâ bir tünele
        // ait" diye gösterip sonsuza dek biriktiriyordu.
        _ = FileHelper.remove(pidFile)
        let rule = tunnels.removeValue(forKey: domainName)?.rule
        log(key: "log.tunnel.stopped", args: [domainName], type: .info)
        // BEKLENMEZ: ayar kilidi saniyelerce dolu olabilir. "Tümünü durdur" o sürede öbür adresleri açık bırakır,
        // paylaşım penceresi de yeniden "Paylaşımı başlat" ekranını gösterirdi.
        if let rule { Task { await dropRule(rule.domain) } }
        return true
    }

    /// "Tümünü durdur" hangi kayıtlara dokunur? — SAF karar.
    ///
    /// `.failed` kayıtlarda durdurulacak bir süreç YOKTUR (`markDead` süreci yok diye
    /// işaretledi ya da başlatma hiç tutmadı). Onlar için `stop` çağırmak konsola,
    /// hiç olmamış bir iş için "%@ paylaşımı durduruldu" satırı yazdırıyordu; kullanıcı
    /// da gerçekten neyin kapandığını göremiyordu. Kayıtlar yine tablodan düşer —
    /// sessizce.
    static func stopTargets(in tunnels: [String: Tunnel]) -> (stop: [String], discard: [String]) {
        var stop: [String] = []
        var discard: [String] = []
        for (name, t) in tunnels {
            if case .failed = t.state { discard.append(name) } else { stop.append(name) }
        }
        return (stop.sorted(), discard.sorted())
    }

    /// Tüm tünelleri durdurur.
    func stopAll() async {
        let targets = Self.stopTargets(in: tunnels)
        for name in targets.discard { tunnels.removeValue(forKey: name) }
        for name in targets.stop { await stop(domainName: name) }
    }

    // MARK: - Gerçeklikle eşitleme

    /// Bellekteki tünel tablosunu işletim sisteminin gerçeğiyle karşılaştırır.
    ///
    /// NEDEN GEREKLİ: `tunnels` yalnızca `start`/`stop` ile değişir, yani `.active`
    /// durumundan çıkış yolu YOKTU. cloudflared başka bir yolla ölürse (çökme, elle
    /// `pkill`, ikinci bir BRAMPP kopyasının temizliği, Cloudflare'in Quick Tunnel'ı
    /// kapatması) arayüz ile MCP `list_shares` yeşil bir adres göstermeye devam ediyordu.
    /// Kullanıcı bağlantıyı paylaşıyor, karşı taraf Error 1033 görüyordu.
    ///
    /// MALİYET: yaşayan her kayıt için `kill(pid, 0)` — fork yok, çekirdek çağrısı,
    /// mikrosaniyeler. Ardından hayatta kalanlar için TEK bir `ps` (virgüllü PID listesi),
    /// yani tünel sayısından bağımsız olarak turda bir fork. Otuz saniyelik tazeleme
    /// döngüsüne bu yüzden takılabiliyor.
    ///
    /// LOG DOSYASI CANLILIK ÖLÇÜTÜ DEĞİLDİR — iki yönde de yanlış: cloudflared dosya
    /// tanıtıcısını silinme sonrası da açık tutar, ölen tünelin logunu ise kimse silmez.
    /// Hangi kayıtlar ölü GÖRÜNÜYOR? — SAF karar, kabuk çağırmaz, doğrudan test edilir.
    ///
    /// `isAlive` enjekte edilir (`kill(pid,0)`): karar mantığı gerçek süreçler olmadan
    /// sınanabilmeli.
    static func deadCandidates(in tunnels: [String: Tunnel], now: Date,
                               isAlive: (Int) -> Bool) -> Set<String> {
        var dead: Set<String> = []
        for (name, t) in tunnels {
            if case .failed = t.state { continue }   // zaten ölü işaretli
            guard let pid = t.pid else {
                // Henüz PID yazılmamış `.starting` kaydı: `start` akışı sürüyor olabilir.
                // `startLimit`i aşmışsa o akış çoktan bitmiştir ve kayıt takılı kalmıştır —
                // sonsuza kadar "başlatılıyor" göstermesin.
                // Parolalı paylaşım hariç: parola denetimi daha uzun sürebilir. Ölü sayılırsa kuralı kalkar, süren
                // başlatma da siteyi parolasız açardı.
                if t.rule == nil, now.timeIntervalSince(t.startedAt) > startLimit {
                    dead.insert(name)
                }
                continue
            }
            if !isAlive(pid) { dead.insert(name) }   // `kill(pid,0)` başarısızlığı KESİN
        }
        return dead
    }

    /// `ps -o pid=,comm=` çıktısından cloudflared olduğu DOĞRULANAN PID'ler — SAF.
    nonisolated static func parseCloudflaredPIDs(from psOutput: String) -> Set<Int> {
        var confirmed = Set<Int>()
        for line in psOutput.split(separator: "\n") {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            guard let head = parts.first, let pid = Int(head) else { continue }
            if parts.dropFirst().joined(separator: " ").contains("cloudflared") {
                confirmed.insert(pid)
            }
        }
        return confirmed
    }

    func reconcile() async {
        guard !tunnels.isEmpty else { return }

        // GÖZLEM ANININ kopyası. Aşağıdaki `await` sırasında tablo değişebilir;
        // `markDead` kararı bu kopyaya göre verildiği için uygularken de bu kopyayla
        // kimlik doğrulanır (bkz. `deadRecordStillApplies`).
        let observed = tunnels
        var dead = Self.deadCandidates(in: observed, now: Date(),
                                       isAlive: { NativeProcessManager.isAlive($0) })

        var alive: [Int: [String]] = [:]   // PID → o PID'i gösteren kayıt adları
        for (name, t) in observed where !dead.contains(name) {
            if case .failed = t.state { continue }
            if let pid = t.pid { alive[pid, default: []].append(name) }
        }

        // `kill(pid,0)` "yaşıyor" demesi yetmez: PID geri dönüştürülmüş olabilir ve o
        // numarada artık bambaşka bir süreç oturuyor olabilir. Kimlik doğrulaması
        // `stop`/açılış toparlaması ile aynı ölçüt — comm sütununda "cloudflared".
        if !alive.isEmpty {
            let list = alive.keys.sorted().map(String.init).joined(separator: ",")
            let r = await Shell.runAsync("/bin/ps", arguments: ["-o", "pid=,comm=", "-p", list])
            let out = r.output.trimmingCharacters(in: .whitespacesAndNewlines)
            // Boş çıktı, YAŞADIĞI bilinen PID'ler sorulmuşken imkânsızdır; olmuşsa `ps`
            // çağrısının kendisi başarısız olmuştur. Böyle bir durumda hepsini ölü ilan
            // etmek canlı tünelleri sahte biçimde kapatırdı — bu turu atla.
            if !out.isEmpty {
                let confirmed = Self.parseCloudflaredPIDs(from: out)
                for (pid, names) in alive where !confirmed.contains(pid) {
                    dead.formUnion(names)
                }
            }
        }

        // Kapatılanın sürecini `stop` öldürüyordur: "kendiliğinden kapandı" denmesin.
        for name in dead where !stopping.contains(name) { markDead(name, observed: observed[name]) }
    }

    /// Ölü GÖRÜLEN kayıt hâlâ tablodaki kayıt mı? — SAF kimlik denetimi.
    ///
    /// NEDEN: `reconcile` ölü listesini `ps` beklemesinden ÖNCE hesaplar, uygular ise
    /// SONRA. O pencerede aynı alan adı yeniden paylaşıma açılırsa `markDead` YENİ
    /// kaydı bozuyordu: yeni PID'i unutuyor, YENİ pid dosyasını siliyor, pid'i nil
    /// yapıyordu. Ardından `start` tamamlanıp kaydı `.active` yapıyor — geriye bellekte
    /// pid'i, diskte dosyası olmayan ama internete AÇIK bir tünel kalıyordu: `stop`
    /// öldürecek bir şey bulamaz, uygulama kapandıktan sonra da yaşamayı sürdürür.
    ///
    /// Kuşak jetonu `startedAt`: her `start` çağrısı kaydı yeni bir `Date()` ile kurar,
    /// yani aynı ad için art arda iki paylaşım farklı damga taşır. PID de karşılaştırılır
    /// — kayıt yerinde güncellendiyse (pid yazıldıysa) gözlem eskimiş demektir.
    static func deadRecordStillApplies(observed: Tunnel?, current: Tunnel?) -> Bool {
        guard let observed, let current else { return false }
        return current.startedAt == observed.startedAt && current.pid == observed.pid
    }

    /// Kaydı "yayın bitti" durumuna alır: `isLive` ANINDA false olur, arayüz ile
    /// `list_shares` artık ölü bir adresi canlı göstermez.
    func markDead(_ name: String, observed: Tunnel?) {
        guard Self.deadRecordStillApplies(observed: observed, current: tunnels[name]),
              var t = tunnels[name] else { return }
        if let pid = t.pid { Self.forgetOwned(pid) }
        // PID dosyası artık kimseyi göstermiyor; bırakılırsa sonraki açılış temizliği
        // geri dönüştürülmüş bir numaraya sinyal göndermeye çalışırdı.
        _ = FileHelper.remove(PathConfig.tunnelPid(domain: name))
        // Log dosyası KASITLI olarak bırakılır: tünelin neden öldüğü yalnızca orada yazar.
        let rule = t.rule
        t.pid = nil
        t.publicURL = nil
        t.isPublished = false
        t.rule = nil
        t.endsAt = nil
        t.state = .failed("süreç yok")
        tunnels[name] = t
        log(key: t.isLost ? "log.tunnel.lost" : "log.tunnel.died", args: [name], type: .warning)
        if observed?.isLive == true {
            let body = Localizer.shared.t(t.isLost ? "share.lost.body" : "share.ended.body")
            notify(title: Localizer.shared.t("share.died.title"), body: String(format: body, name), always: true)
        }
        if let rule { Task { await dropRule(rule.domain) } }
    }


    // MARK: - Test kancası

    /// YALNIZCA testler için: tabloyu doğrudan kurar. `tunnels` üretimde `private(set)`
    /// olmalı (dışarıdan yazılan bir tünel tablosu, gerçeklikle bağı olmayan bir
    /// tablodur), ama `reconcile`/`markDead` kararlarını gerçek süreçler olmadan
    /// sınamanın başka yolu yok.
    func setTunnelsForTesting(_ table: [String: Tunnel]) { tunnels = table }

    // MARK: - Süpürme (açılış toparlaması / çıkış kapatması)

    /// AÇILIŞ toparlaması — yalnızca ARTAKALMIŞ tünelleri toplar.
    ///
    /// Uygulama çökerse tüneli bekçisi kapatır (`guardScript`); burası bekçi de öldürülmüşse
    /// geride kalanı toplar. Ama "açılıyorum" ile "bu tünel sahipsiz" aynı şey değil.
    /// `PathConfig.tunnels` `$HOME`'a bağlı olduğundan aynı dizini birden çok BRAMPP
    /// kopyası paylaşır (kurulu uygulama + Xcode Debug derlemesi + XCTest ana
    /// uygulaması). Ayrım bu yüzden "az önce mi başladım" değil, "bu PID benim mi"
    /// sorusuyla yapılır: `ownedPIDs` içindeki süreçlere DOKUNULMAZ.
    ///
    /// Kapı `ProcessRole.mayMutateSharedEnvironment` — açılıştaki BÜTÜN ortak-durum
    /// işleriyle (MCP dinleyicisi, otomatik servis başlatma, durum kalıcılaştırması)
    /// AYNI kapı. Tünellere özel ayrı bir ölçüt yok; tek kavram var.
    ///
    /// - Returns: toparlama gerçekten yapıldıysa `true`.
    @discardableResult
    nonisolated static func reapOrphansAtLaunch() -> Bool {
        guard ProcessRole.mayMutateSharedEnvironment else { return false }
        reapOrphanDirectoryEntries()
        pruneStrandedLogs()
        return true
    }

    /// Açılış toparlamasının SAF kararı: dizindeki her `.pid` kaydına ne yapılmalı?
    ///
    /// - Parameters:
    ///   - entries: dizin anahtarı → dosyadaki PID (okunamayan kayıt `nil`)
    ///   - isAlive: o PID'de yaşayan bir süreç var mı
    ///   - owned: BU sürecin sahiplendiği PID'ler — bunlara ASLA dokunulmaz
    /// - Returns: `kill` = kimliği doğrulandıktan sonra sinyal gönderilecek kayıtlar,
    ///   `discard` = süreci olmayan, yalnızca dosyaları silinecek kayıtlar.
    nonisolated static func reapDecision(entries: [String: Int?],
                             isAlive: (Int) -> Bool,
                             owned: Set<Int>) -> (kill: [String: Int], discard: [String]) {
        var kill: [String: Int] = [:]
        var discard: [String] = []
        for (key, maybePID) in entries {
            guard let pid = maybePID, isAlive(pid) else {
                // Okunamayan/ölü kayıt: temizlediğimiz tünel budur, logu da bizimdir.
                discard.append(key)
                continue
            }
            // Sahiplenilmiş PID canlı bir yayındır — ne öldürülür ne dosyası silinir.
            if owned.contains(pid) { continue }
            kill[key] = pid
        }
        return (kill, discard.sorted())
    }

    /// `reapDecision`ı gerçek dizine uygular.
    ///
    /// SÜRE SINIRI GLOBAL: eskiden PID BAŞINA bir `ps` fork'u ve PID başına 0,4 saniyelik
    /// `usleep` döngüsü vardı; açılışta ana iş parçacığı tünel sayısıyla çarpılan bir
    /// süre boyunca donuyordu. Artık tek `ps` çağrısı ve tek ortak bekleme penceresi var.
    private nonisolated static func reapOrphanDirectoryEntries(budget: TimeInterval = 0.5) {
        var entries: [String: Int?] = [:]
        for file in FileHelper.contentsOfDirectory(PathConfig.tunnels) where file.hasSuffix(".pid") {
            let key = String(file.dropLast(".pid".count))
            let raw = FileHelper.readString(PathConfig.tunnelPid(domain: key))
            entries[key] = Int((raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines))
        }
        guard !entries.isEmpty else { return }

        let decision = reapDecision(entries: entries,
                                    isAlive: { NativeProcessManager.isAlive($0) },
                                    owned: Set(ownedSnapshot.keys))
        for key in decision.discard { discardFiles(for: key) }
        guard !decision.kill.isEmpty else { return }

        // Kimlik doğrulaması: PID geri dönüştürülmüş olabilir, dosya artık bambaşka
        // birinin sürecini gösteriyor olabilir. Doğrulanmayana SİNYAL GÖNDERİLMEZ.
        let confirmed = confirmedCloudflared(pids: Array(decision.kill.values))
        var targets: [Int: String] = [:]
        for (key, pid) in decision.kill {
            if confirmed.contains(pid) { targets[pid] = key } else { discardFiles(for: key) }
        }
        guard !targets.isEmpty else { return }

        for pid in targets.keys { kill(pid_t(pid), SIGTERM) }
        let survivors = waitAllGone(Set(targets.keys), budget: budget)
        // Artakalan tünel zaten sahipsiz: SIGTERM'i yutmasına izin vermek, siteyi
        // internette açık bırakmak demektir.
        for pid in survivors { kill(pid_t(pid), SIGKILL) }
        for (pid, key) in targets { forgetOwned(pid); discardFiles(for: key) }
    }

    /// Çıkış yolunda `await` edilemeyen bağlamlar için eşzamanlı kapatma.
    ///
    /// YALNIZCA BU SÜRECİN AÇTIĞI tüneller kapatılır. Eskiden dizindeki HER `.pid`
    /// dosyasına sinyal gidiyordu; niyet ("kendi tünelimi arkamda bırakmayayım") doğru
    /// olsa da sonuç, aynı `$HOME`'u paylaşan BAŞKA bir canlı kopyanın yayınını
    /// kesmekti — açılışta düzeltilen hatanın çıkış yoluna taşınmış hâli. Xcode'un
    /// Debug derlemesinde ⌘Q'ya basmak, kurulu uygulamanın canlı tünelini öldürüyordu.
    /// `ownedPIDs` kaydı tam bu soruyu yanıtlamak için var: sahiplik listesi hem
    /// hedeftir hem sınırdır.
    ///
    /// - Parameters:
    ///   - waitForExit: `false` ise SIGTERM ve bekleme ATLANIR, doğrudan SIGKILL
    ///     gönderilir. OTURUM KAPATMA / YENİDEN BAŞLATMA yolunda çıkışı geciktirmek
    ///     yasaktır: macOS "BRAMPP oturumu kapatmayı engelledi" deyip tüm işlemi iptal
    ///     eder. SIGKILL yutulamaz, bu yüzden beklemeden de kesin sonuç verir.
    ///   - budget: TOPLAM bekleme sınırı — tünel BAŞINA değil. Eski kod her PID için
    ///     ayrı 0,4 saniye harcıyor ve ana iş parçacığını `applicationShouldTerminate`
    ///     içinde tutuyordu.
    nonisolated static func killAllSynchronously(waitForExit: Bool = true,
                                                 budget: TimeInterval = 1.0) {
        let owned = ownedSnapshot
        guard !owned.isEmpty else { return }

        // Tek `ps` — PID başına fork atmak çıkış yolunu tünel sayısıyla çarpardı.
        let confirmed = confirmedCloudflared(pids: Array(owned.keys))

        for pid in confirmed { kill(pid_t(pid), waitForExit ? SIGTERM : SIGKILL) }
        if waitForExit {
            for pid in waitAllGone(confirmed, budget: budget) { kill(pid_t(pid), SIGKILL) }
        }

        // Sahiplenilmiş her kayıt bu süreçle birlikte gider: süreci öldürüldü (ya da
        // zaten ölüydü), dosyaları da bize aitti. Bekçiler BIRAKILMAZ: o anda doğan tünelin
        // kimliği henüz doğrulanamaz, onu bu süreç ölünce bekçisi kapatır.
        ownedLock.lock(); ownedPIDs.removeAll(); ownedLock.unlock()
        for key in owned.values { discardFiles(for: key) }
    }

    /// Verilen PID'lerin `comm` sütununda "cloudflared" olduğu DOĞRULANANLAR.
    /// Tek `ps` çağrısı — çağıran, listeyi kaç PID içerirse içersin tek fork öder.
    private nonisolated static func confirmedCloudflared(pids: [Int]) -> Set<Int> {
        guard !pids.isEmpty else { return [] }
        let list = pids.sorted().map(String.init).joined(separator: ",")
        let r = Shell.run("/bin/ps", arguments: ["-o", "pid=,comm=", "-p", list])
        return parseCloudflaredPIDs(from: r.output)
    }

    /// PID'lerin hepsinin ölmesini TEK bir süre bütçesiyle bekler; kalanları döner.
    ///
    /// Bloklayan sürüm YALNIZCA çıkış/açılış yollarındaki eşzamanlı süpürme içindir;
    /// oralarda `await` edilemiyor. Bütçe global olduğu için toplam duraklama tünel
    /// sayısından bağımsızdır.
    private nonisolated static func waitAllGone(_ pids: Set<Int>,
                                                budget: TimeInterval) -> Set<Int> {
        guard !pids.isEmpty, budget > 0 else { return pids }
        var remaining = pids
        let deadline = Date().addingTimeInterval(budget)
        while Date() < deadline {
            remaining = remaining.filter { NativeProcessManager.isAlive($0) }
            if remaining.isEmpty { return [] }
            usleep(25_000)
        }
        return remaining.filter { NativeProcessManager.isAlive($0) }
    }

    /// Bir tünelin PID ve log dosyalarını birlikte siler. YALNIZCA gerçekten
    /// temizlenmiş (ölü ya da öldürüldüğü doğrulanmış) tüneller için çağrılır —
    /// eskiden dizindeki TÜM `.log` dosyaları koşulsuz siliniyordu ve bu, ölen bir
    /// tünelin nedenini gösteren tek yerel kanıtı yok ediyordu.
    private nonisolated static func discardFiles(for key: String) {
        _ = FileHelper.remove(PathConfig.tunnelPid(domain: key))
        _ = FileHelper.remove(PathConfig.tunnelLog(domain: key))
    }

    /// PID dosyası olmayan, `retentionDays` günden eski log dosyalarını SEÇER — SAF.
    ///
    /// `stop` log dosyasını silmez (adres ve hata kaydı sorun ararken lazım olur), bu
    /// yüzden sahipsiz loglar birikir. Koşulsuz süpürme yerine yaş sınırı kullanılır —
    /// konsol dosyalarındaki ölçütün aynısı. Bugünkü kanıt durur, geçen haftaki gider.
    ///
    /// Dizin okuması ve mtime sorgusu ENJEKTE edilir: kararın kendisi gerçek dosya
    /// sistemine dokunmadan sınanabilmeli.
    nonisolated static func strandedLogTargets(names: [String], now: Date, retentionDays: Int,
                                   modified: (String) -> Date?) -> [String] {
        let pidKeys = Set(names.filter { $0.hasSuffix(".pid") }.map { String($0.dropLast(4)) })
        let cutoff = now.addingTimeInterval(-Double(retentionDays) * 86_400)

        var targets: [String] = []
        for file in names where file.hasSuffix(".log") {
            let key = String(file.dropLast(".log".count))
            guard !pidKeys.contains(key) else { continue }   // hâlâ bir tünele ait
            guard let date = modified(key) else { continue }
            if date < cutoff { targets.append(key) }
        }
        return targets.sorted()
    }

    /// `strandedLogTargets` kararını gerçek dizine uygular.
    private nonisolated static func pruneStrandedLogs(now: Date = Date(),
                                                      retentionDays: Int = 7) {
        let names = FileHelper.contentsOfDirectory(PathConfig.tunnels)
        let targets = strandedLogTargets(names: names, now: now, retentionDays: retentionDays) { key in
            let path = PathConfig.tunnelLog(domain: key)
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: path) else { return nil }
            return attrs[.modificationDate] as? Date
        }
        for key in targets { _ = FileHelper.remove(PathConfig.tunnelLog(domain: key)) }
    }
}
